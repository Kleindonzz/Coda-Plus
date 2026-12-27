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
/// pointer hovers over it, and keeps the mouse's side (tilt/thumb) wheel
/// working over shelves. Trackpad gestures are identified by their
/// phase/momentum lifecycle, not by `hasPreciseScrollingDeltas`: smooth
/// wheel mice (free-spin wheels, vendor drivers, scroll utilities) also
/// send precise deltas, but without phases, and a precise-only gate
/// silently disabled the redirect for them. A wheel step is only
/// redirected while the shelf can still move in that direction; at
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
        // Command/Option/Control belong to zoom/shortcut handling
        // downstream. Shift is fine: AppKit has already turned it into a
        // horizontal delta, which the side-wheel path below handles.
        guard event.modifierFlags.intersection([.command, .option, .control]).isEmpty,
              let window = event.window else { return event }
        let deltaX = event.scrollingDeltaX
        let deltaY = event.scrollingDeltaY
        // A trackpad gesture carries a phase/momentum lifecycle; a wheel
        // (notched, free-spin, or smoothed by a driver) does not, even
        // when its deltas are precise.
        let isGesture = !event.phase.isEmpty || !event.momentumPhase.isEmpty

        if deltaX != 0, abs(deltaX) >= abs(deltaY) {
            // Side (tilt/thumb) wheel. Native dispatch hit-tests first,
            // and over a shelf that search can land on the section host
            // or on nothing (transparent gaps between cards, the host's
            // frozen geometry), leaving the sideways delta with the
            // page's vertical scroller, which drops it. Deliver pure
            // sideways steps to the shelf under the pointer directly.
            // A diagonal trackpad swipe keeps its native routing.
            guard !isGesture || deltaY == 0,
                  let shelf = shelf(under: event.locationInWindow, in: window)
            else { return event }
            return scrollSideways(shelf, event: event) ? nil : event
        }

        // Vertical wheel over a shelf scrolls the shelf sideways.
        // Trackpad swipes keep scrolling the page.
        guard deltaY != 0, !isGesture,
              let shelf = shelf(under: event.locationInWindow, in: window)
        else { return event }
        return scrollVertically(shelf, event: event) ? nil : event
    }

    /// The horizontally scrollable shelf under the pointer, if any.
    private func shelf(under location: NSPoint, in window: NSWindow) -> NSScrollView? {
        var best: (scrollView: NSScrollView, area: CGFloat)?
        for probe in probes.allObjects {
            guard probe.window === window, !probe.isHiddenOrHasHiddenAncestor,
                  let shelf = probe.enclosingScrollView,
                  !shelf.isHiddenOrHasHiddenAncestor,
                  // The probe sits in the shelf's content, so its
                  // enclosing scroll view is the shelf; if that ever
                  // resolved to the page's vertical scroller instead,
                  // its document is tall, not wide, and it must not
                  // steal steps meant for the page.
                  scrollableRange(of: shelf) != nil else { continue }
            // Real window geometry, recomputed per step: the shelf's frame
            // moves with the page, and the section host's frozen `convert`
            // only answers for the host itself, not for this descendant.
            let frame = shelf.convert(shelf.bounds, to: nil)
            guard frame.width > 0, frame.contains(location) else { continue }
            let area = frame.width * frame.height
            if best == nil || area < best!.area { best = (shelf, area) }
        }
        guard let shelf = best?.scrollView, isExposed(shelf, at: location, in: window)
        else { return nil }
        return shelf
    }

    /// The shelf extends under the floating sidebar and player bar
    /// (`scrollClipDisabled` overflow), so geometry alone would steal
    /// wheel steps aimed at that chrome. The hit view must belong to the
    /// page the shelf lives on: the shelf itself, inside it, an ancestor
    /// of it (the section host answers for its whole section while the
    /// page glides), or anything else inside the page's scroll view.
    /// A nil hit — transparent gaps between cards, frozen section
    /// geometry — is still the shelf's band, not chrome.
    private func isExposed(_ shelf: NSScrollView, at location: NSPoint, in window: NSWindow) -> Bool {
        guard let hit = window.contentView?.hitTest(location) else { return true }
        var view: NSView? = hit
        while let current = view {
            if current === shelf { return true }
            view = current.superview
        }
        // Chrome floats outside the page's scroll view; page content,
        // including gaps beside the shelf, is inside it.
        var ancestor = shelf.superview
        while let current = ancestor {
            if current === hit { return true }
            if let page = current as? NSScrollView {
                view = hit
                while let hitAncestor = view {
                    if hitAncestor === page { return true }
                    view = hitAncestor.superview
                }
                return false
            }
            ancestor = current.superview
        }
        return true
    }

    /// Offset range the shelf can scroll through, or nil when its
    /// content fits the viewport (nothing to redirect into).
    private func scrollableRange(of shelf: NSScrollView) -> ClosedRange<CGFloat>? {
        guard let document = shelf.documentView else { return nil }
        let insets = shelf.contentInsets
        let minX = document.frame.minX - insets.left
        let maxX = document.frame.maxX - shelf.contentView.bounds.width + insets.right
        guard maxX > minX + 0.5 else { return nil }
        return minX...maxX
    }

    /// Side-wheel step: hand the original event to the shelf so precise
    /// deltas and any phase lifecycle keep their native feel. False when
    /// the shelf is already at that end, leaving the event untouched.
    private func scrollSideways(_ shelf: NSScrollView, event: NSEvent) -> Bool {
        guard let range = scrollableRange(of: shelf) else { return false }
        let clip = shelf.contentView
        let before = clip.bounds.origin.x
        // Delta sign: tilting right reports negative deltaX and moves
        // toward the shelf's end (offset grows).
        let step = pixelStep(for: event.scrollingDeltaX, event: event, shelf: shelf)
        guard canMove(from: before, by: -step, in: range) else { return false }
        ScrollActivity.noteScrollEvent()
        shelf.scrollWheel(with: event)
        if abs(clip.bounds.origin.x - before) <= 0.5 {
            // SwiftUI's scroll view ignored the direct delivery; move
            // the clip ourselves.
            move(shelf, by: -step, in: range)
        }
        return true
    }

    /// Vertical wheel step redirected sideways. A synthetic horizontal
    /// wheel event goes through the shelf's own `scrollWheel`, the path
    /// SwiftUI observes; direct clip manipulation is only the fallback,
    /// since SwiftUI can snap a clip offset it did not set back.
    private func scrollVertically(_ shelf: NSScrollView, event: NSEvent) -> Bool {
        guard let range = scrollableRange(of: shelf) else { return false }
        let clip = shelf.contentView
        let before = clip.bounds.origin.x
        // Wheel down (negative delta) moves toward the shelf's end, the
        // same direction it would move the page down.
        let step = pixelStep(for: event.scrollingDeltaY, event: event, shelf: shelf)
        guard canMove(from: before, by: -step, in: range) else { return false }
        ScrollActivity.noteScrollEvent()
        if let synthetic = syntheticHorizontalEvent(deltaXPixels: step, like: event) {
            shelf.scrollWheel(with: synthetic)
        }
        if abs(clip.bounds.origin.x - before) <= 0.5 {
            move(shelf, by: -step, in: range)
        }
        return true
    }

    /// Wheel delta in points: precise deltas already are; a notched
    /// wheel reports lines, scaled to a comfortable shelf step.
    private func pixelStep(for delta: CGFloat, event: NSEvent, shelf: NSScrollView) -> CGFloat {
        guard !event.hasPreciseScrollingDeltas else { return delta }
        let lineScroll = shelf.horizontalLineScroll > 0 ? shelf.horizontalLineScroll : 10
        return delta * lineScroll * 5
    }

    private func canMove(from currentX: CGFloat, by offset: CGFloat,
                         in range: ClosedRange<CGFloat>) -> Bool {
        let targetX = min(max(currentX + offset, range.lowerBound), range.upperBound)
        return abs(targetX - currentX) > 0.5
    }

    private func syntheticHorizontalEvent(deltaXPixels: CGFloat, like event: NSEvent) -> NSEvent? {
        let wheel2 = Int32(max(-10_000, min(10_000, deltaXPixels.rounded())))
        guard wheel2 != 0,
              let cgEvent = CGEvent(scrollWheelEvent2Source: nil, units: .pixel,
                                    wheelCount: 2, wheel1: 0, wheel2: wheel2, wheel3: 0)
        else { return nil }
        // CGEvent locations are screen coordinates.
        if let window = event.window {
            cgEvent.location = window.convertPoint(toScreen: event.locationInWindow)
        }
        return NSEvent(cgEvent: cgEvent)
    }

    /// Moves the shelf's clip by `offset` points (positive toward the
    /// end), clamped to its scrollable range. `bounds.origin` is the
    /// animation's model value, so rapid notches accumulate from the
    /// previous target instead of the mid-flight position.
    private func move(_ shelf: NSScrollView, by offset: CGFloat, in range: ClosedRange<CGFloat>) {
        let clip = shelf.contentView
        let targetX = min(max(clip.bounds.origin.x + offset, range.lowerBound), range.upperBound)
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
    }
}
#endif
