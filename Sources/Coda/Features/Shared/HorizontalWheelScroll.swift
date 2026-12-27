import SwiftUI

extension View {
    /// Apply to a horizontal scroll view's *content* (not the scroll view
    /// itself) so a plain mouse wheel hovering over it scrolls it sideways
    /// on macOS. `ScenePreservingScrollView` already does this for its
    /// horizontal shelves; this is for the remaining raw scroll views.
    @ViewBuilder
    func horizontalWheelProbe() -> some View {
        #if os(macOS)
        background(HorizontalWheelProbe())
        #else
        self
        #endif
    }
}

#if os(macOS)
import AppKit
import QuartzCore

/// Lets a plain mouse wheel scroll a horizontal shelf sideways while the
/// pointer hovers over it. Trackpad gestures (`hasPreciseScrollingDeltas`)
/// are never touched: a two-finger swipe already reaches the shelf through
/// AppKit, and a vertical swipe keeps scrolling the page. A wheel step is
/// only redirected while the shelf can still move in that direction; at
/// either end (or when the shelf fits its viewport) the event passes
/// through untouched, so the page resumes scrolling vertically instead of
/// the wheel dying over the shelf.
///
/// Place the probe in the shelf's *content* (a background), so its
/// enclosing scroll view is the shelf itself:
/// `content.background(HorizontalWheelProbe())`. It never takes hits.
struct HorizontalWheelProbe: NSViewRepresentable {
    func makeNSView(context: Context) -> Probe { Probe() }

    func updateNSView(_ view: Probe, context: Context) { view.registerIfNeeded() }

    static func dismantleNSView(_ view: Probe, coordinator: Void) {
        HorizontalWheelRouter.shared.unregister(view)
    }

    final class Probe: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            registerIfNeeded()
        }

        func registerIfNeeded() {
            if window != nil {
                HorizontalWheelRouter.shared.register(self)
            } else {
                HorizontalWheelRouter.shared.unregister(self)
            }
        }
    }
}

/// One local event monitor for every shelf, installed on first use. It runs
/// before dispatch, so a redirected step never reaches the page's vertical
/// scroller (or the section host's hover shortcut in `PageSectionStack`,
/// whose frozen-geometry logic only concerns the page moving, not the
/// shelf's own offset, which this changes directly on its clip view).
@MainActor
private final class HorizontalWheelRouter {
    static let shared = HorizontalWheelRouter()

    private let probes = NSHashTable<HorizontalWheelProbe.Probe>.weakObjects()
    private var monitor: Any?

    func register(_ probe: HorizontalWheelProbe.Probe) {
        probes.add(probe)
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
            MainActor.assumeIsolated { HorizontalWheelRouter.shared.handle(event) }
        }
    }

    func unregister(_ probe: HorizontalWheelProbe.Probe) {
        probes.remove(probe)
    }

    /// Returns the event to let it scroll as usual, or nil once the step
    /// has been spent scrolling a shelf sideways.
    private func handle(_ event: NSEvent) -> NSEvent? {
        // Trackpad (and Magic Mouse) gestures keep their native routing,
        // including momentum; only a notched wheel is redirected.
        guard !event.hasPreciseScrollingDeltas, event.phase.isEmpty,
              event.momentumPhase.isEmpty else { return event }
        // Shift already turns the wheel horizontal in AppKit, and the other
        // modifiers belong to zoom/shortcut handling downstream.
        guard event.modifierFlags.intersection([.shift, .command, .option, .control]).isEmpty
        else { return event }
        let deltaY = event.scrollingDeltaY
        guard deltaY != 0, abs(deltaY) > abs(event.scrollingDeltaX),
              let window = event.window else { return event }

        let location = event.locationInWindow
        var best: (scrollView: NSScrollView, area: CGFloat)?
        for probe in probes.allObjects {
            guard probe.window === window, !probe.isHiddenOrHasHiddenAncestor,
                  let shelf = probe.enclosingScrollView,
                  !shelf.isHiddenOrHasHiddenAncestor else { continue }
            // Real window geometry, recomputed per step: the shelf's frame
            // moves with the page, and the section host's frozen `convert`
            // only answers for the host itself, not for this descendant.
            let frame = shelf.convert(shelf.bounds, to: nil)
            guard frame.width > 0, frame.contains(location) else { continue }
            let area = frame.width * frame.height
            if best == nil || area < best!.area { best = (shelf, area) }
        }
        guard let shelf = best?.scrollView, isExposed(shelf, at: location, in: window)
        else { return event }
        return scroll(shelf, byWheelDeltaY: deltaY) ? nil : event
    }

    /// The shelf extends under the floating sidebar and player bar
    /// (`scrollClipDisabled` overflow), so geometry alone would steal
    /// wheel steps aimed at that chrome. Whatever AppKit hit-tests at the
    /// pointer must be the shelf, inside it, or an ancestor of it (the
    /// section host answers for its whole section while the page glides).
    private func isExposed(_ shelf: NSScrollView, at location: NSPoint, in window: NSWindow) -> Bool {
        guard let hit = window.contentView?.hitTest(location) else { return false }
        var view: NSView? = hit
        while let current = view {
            if current === shelf { return true }
            view = current.superview
        }
        view = shelf
        while let current = view {
            if current === hit { return true }
            view = current.superview
        }
        return false
    }

    /// Scrolls the shelf by one wheel step. False when it cannot move
    /// further that way, leaving the event for the page.
    private func scroll(_ shelf: NSScrollView, byWheelDeltaY deltaY: CGFloat) -> Bool {
        guard let document = shelf.documentView else { return false }
        let clip = shelf.contentView
        let insets = shelf.contentInsets
        let minX = document.frame.minX - insets.left
        let maxX = document.frame.maxX - clip.bounds.width + insets.right
        guard maxX > minX + 0.5 else { return false }

        // Wheel down (negative delta) moves toward the shelf's end, the
        // same direction it would move the page down. `bounds.origin` is
        // the animation's model value, so rapid notches accumulate from
        // the previous target instead of the mid-flight position.
        let lineScroll = shelf.horizontalLineScroll > 0 ? shelf.horizontalLineScroll : 10
        let currentX = clip.bounds.origin.x
        let targetX = min(max(currentX - deltaY * lineScroll * 5, minX), maxX)
        guard abs(targetX - currentX) > 0.5 else { return false }

        // The swallowed step must still count as scrolling, or hover
        // entries fire on every card the shelf slides under the pointer.
        ScrollActivity.noteScrollEvent()
        let origin = NSPoint(x: targetX, y: clip.bounds.origin.y)
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            clip.setBoundsOrigin(origin)
            shelf.reflectScrolledClipView(clip)
        } else {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.16
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                clip.animator().setBoundsOrigin(origin)
            } completionHandler: { [weak shelf, weak clip] in
                guard let shelf, let clip else { return }
                shelf.reflectScrolledClipView(clip)
            }
            shelf.reflectScrolledClipView(clip)
        }
        return true
    }
}
#endif
