import SwiftUI

extension View {
    /// Apply to a horizontal scroll view's *content* (not the scroll view
    /// itself) so it can be drag-scrolled sideways on macOS.
    /// `ScenePreservingScrollView` already does this for its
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

/// Lets the mouse drag-scroll anywhere in the window: sideways on a
/// horizontal shelf, vertically on the page everywhere else in the
/// content area (press and pull, with momentum on release). A press
/// that starts on a shelf but pulls mostly vertically scrolls the
/// page instead, so no region of the window is drag-dead. Wheel
/// scrolling is left entirely to the system:
/// vertical and side (tilt/thumb) wheel steps dispatch as usual. A press on a
/// shelf is held back until it proves itself: released within a few
/// points it is replayed as an ordinary click on the card, and only once
/// the drag crosses the threshold does the shelf take over, so the card
/// under the pointer never activates (or sticks in its pressed state)
/// after a drag-scroll.
///
/// Place the probe in the shelf's *content* (a background), so its
/// enclosing scroll view is the shelf itself:
/// `content.background(HorizontalWheelProbe())`. It never takes hits.
struct HorizontalWheelProbe: NSViewRepresentable {
    /// True inside a horizontal shelf's content; false inside a
    /// vertical page scroller's content (registers the page for
    /// drag-scrolling and installs the router on shelf-less pages).
    var isHorizontal = true

    func makeNSView(context: Context) -> Probe {
        let view = Probe()
        view.isHorizontal = isHorizontal
        return view
    }

    func updateNSView(_ view: Probe, context: Context) {
        view.isHorizontal = isHorizontal
        view.registerIfNeeded()
    }

    static func dismantleNSView(_ view: Probe, coordinator: Void) {
        HorizontalWheelRouter.shared.unregister(view)
    }

    final class Probe: NSView {
        var isHorizontal = true

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            registerIfNeeded()
        }

        override func viewDidMoveToSuperview() {
            super.viewDidMoveToSuperview()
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
/// before dispatch, so a drag it spends never reaches the page's vertical
/// scroller (or the section host's hover shortcut in `PageSectionStack`,
/// whose frozen-geometry logic only concerns the page moving, not the
/// shelf's own offset, which this changes directly on its clip view).
/// Wheel events are not monitored at all and dispatch as usual.
@MainActor
private final class HorizontalWheelRouter {
    static let shared = HorizontalWheelRouter()

    private let probes = NSHashTable<HorizontalWheelProbe.Probe>.weakObjects()
    private var monitor: Any?

    /// A press on a shelf that may still become a drag-scroll. The
    /// mouse-down is held back (consumed) while the outcome is unknown:
    /// a click replays it on release, a drag never delivers it, so the
    /// card neither activates nor sticks pressed after drag-scrolling.
    /// `dragging` flips once the pointer crosses the threshold.
    private struct DragState {
        /// The scroller being dragged: a shelf (horizontal) or the
        /// page (vertical). A shelf press that pulls mostly
        /// vertically retargets to the page mid-gesture.
        var scroller: NSScrollView
        var isHorizontal: Bool
        weak var window: NSWindow?
        var startLocation: NSPoint
        var startOffset: CGFloat
        /// Clip origin at mouse-down, both axes: replaying the held
        /// press must land on the content that was under the pointer
        /// then, even if momentum scrolled the page a row meanwhile.
        var startClipOrigin: NSPoint
        /// Enclosing page scroller (when the press is on a shelf):
        /// its vertical momentum moves the row too.
        weak var pageScroller: NSScrollView?
        var startPageOrigin: NSPoint = .zero
        var range: ClosedRange<CGFloat>
        let clickCount: Int
        var dragging = false
        /// (timestamp, clip offset) samples for release velocity.
        var samples: [(time: TimeInterval, offset: CGFloat)] = []
    }

    /// Set while replaying a held-back press, in case the synthetic
    /// mouse-down passes through this monitor again.
    private var replayingPress = false

    private var drag: DragState?
    private var inertiaTimer: Timer?
    private weak var inertiaScroller: NSScrollView?
    private var inertiaIsHorizontal = true
    private var inertiaRange: ClosedRange<CGFloat> = 0...0
    private var inertiaVelocity: CGFloat = 0

    func register(_ probe: HorizontalWheelProbe.Probe) {
        probes.add(probe)
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]
        ) { event in
            MainActor.assumeIsolated { HorizontalWheelRouter.shared.handle(event) }
        }
    }

    func unregister(_ probe: HorizontalWheelProbe.Probe) {
        probes.remove(probe)
    }

    /// Returns the event to let it dispatch as usual, or nil once it has
    /// been spent scrolling a shelf sideways.
    private func handle(_ event: NSEvent) -> NSEvent? {
        switch event.type {
        case .leftMouseDown: return handleMouseDown(event)
        case .leftMouseDragged: return handleMouseDragged(event)
        case .leftMouseUp: return handleMouseUp(event)
        default: return event
        }
    }

    // MARK: Drag to scroll

    /// Holds back a press on a shelf until click-vs-drag is decided.
    /// Presses anywhere else (including chrome over the shelf, via
    /// `shelf(under:)`'s exposure check) dispatch untouched.
    private func handleMouseDown(_ event: NSEvent) -> NSEvent? {
        if replayingPress { return event }
        if drag?.dragging == true { NSCursor.pop() }
        drag = nil
        guard (1...2).contains(event.clickCount),
              event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
              let window = event.window
        else { return event }
        // Controls with their own drags keep them: text fields and
        // views, sliders, segmented controls, table headers and the
        // scrollers themselves (scrollbar thumb drags).
        if let hit = window.contentView?.hitTest(event.locationInWindow) {
            var view: NSView? = hit
            while let current = view {
                if current is NSTextField || current is NSTextView || current is NSSlider
                    || current is NSSegmentedControl || current is NSTableHeaderView
                    || current is NSScroller {
                    return event
                }
                view = current.superview
            }
        }
        // A shelf under the pointer drags sideways; anywhere else in
        // the content area drags the page vertically. Chrome with no
        // scroller under it (player bar, toolbar, titlebar) is left
        // untouched, so window dragging keeps its system behaviour.
        let target: (scroller: NSScrollView, isHorizontal: Bool, range: ClosedRange<CGFloat>)?
        if let shelf = shelf(under: event.locationInWindow, in: window),
           let range = scrollableRange(of: shelf, horizontal: true) {
            target = (shelf, true, range)
        } else if let page = pageScroller(under: event.locationInWindow, in: window),
                  let range = scrollableRange(of: page, horizontal: false) {
            target = (page, false, range)
        } else {
            target = nil
        }
        guard let target else { return event }
        // Grabbing a scroller stops its momentum, like touching a
        // scrolling list on iOS.
        if inertiaScroller === target.scroller { stopInertia() }
        let clip = target.scroller.contentView
        drag = DragState(scroller: target.scroller, isHorizontal: target.isHorizontal,
                         window: window, startLocation: event.locationInWindow,
                         startOffset: target.isHorizontal ? clip.bounds.origin.x
                                                          : clip.bounds.origin.y,
                         startClipOrigin: clip.bounds.origin,
                         pageScroller: target.isHorizontal ? enclosingPageScroller(of: target.scroller) : nil,
                         startPageOrigin: (target.isHorizontal ? enclosingPageScroller(of: target.scroller) : nil)?.contentView.bounds.origin ?? .zero,
                         range: target.range, clickCount: event.clickCount)
        return nil
    }

    /// Delivers the held-back press at its original location; the real
    /// mouse-up (or the rest of a mostly-vertical drag) then dispatches
    /// normally, so a click fires exactly as if nothing intervened and
    /// a release outside the card still cancels it.
    private func replayPress(_ state: DragState) {
        // Content that was under the pointer at mouse-down has moved
        // by the clip's scroll delta since (momentum, inertia): shift
        // the replay by the same delta or the click lands on the row
        // above/below the one pointed at.
        let clipOrigin = state.scroller.contentView.bounds.origin
        let pageOrigin = state.pageScroller?.contentView.bounds.origin ?? state.startPageOrigin
        let location = NSPoint(
            x: state.startLocation.x - (clipOrigin.x - state.startClipOrigin.x),
            y: state.startLocation.y - (clipOrigin.y - state.startClipOrigin.y)
                - (pageOrigin.y - state.startPageOrigin.y))
        guard let window = state.window,
              let down = NSEvent.mouseEvent(
                with: .leftMouseDown, location: location, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: state.clickCount, pressure: 1)
        else { return }
        replayingPress = true
        window.sendEvent(down)
        replayingPress = false
    }

    private func handleMouseDragged(_ event: NSEvent) -> NSEvent? {
        guard var state = drag else { return event }
        let dx = event.locationInWindow.x - state.startLocation.x
        let dy = event.locationInWindow.y - state.startLocation.y
        if !state.dragging {
            if state.isHorizontal {
                // A mostly-vertical pull starting on a shelf scrolls
                // the page, so the whole window drags, not just the
                // shelf band. Without a page scroller, hand the press
                // back to whatever the card does.
                if abs(dy) > 10, abs(dy) > abs(dx) * 2 {
                    guard let page = enclosingPageScroller(of: state.scroller),
                          let range = scrollableRange(of: page, horizontal: false)
                    else {
                        drag = nil
                        replayPress(state)
                        return event
                    }
                    if inertiaScroller === page { stopInertia() }
                    state.scroller = page
                    state.isHorizontal = false
                    state.startLocation = event.locationInWindow
                    state.startOffset = page.contentView.bounds.origin.y
                    state.range = range
                    state.dragging = true
                    NSCursor.closedHand.push()
                    drag = state
                    return nil
                }
                // Still undecided: swallow the jitter.
                guard abs(dx) > 4 else { return nil }
            } else {
                // Mostly-horizontal pulls off a shelf belong to the
                // control under the pointer (progress/volume sliders,
                // segmented capsules): hand the press back.
                if abs(dx) > 10, abs(dx) > abs(dy) * 2 {
                    drag = nil
                    replayPress(state)
                    return event
                }
                guard abs(dy) > 4 else { return nil }
            }
            state.dragging = true
            NSCursor.closedHand.push()
        }
        let delta = state.isHorizontal ? event.locationInWindow.x - state.startLocation.x
                                       : event.locationInWindow.y - state.startLocation.y
        // Paginated shelves and lazy pages grow their document as
        // content loads; widen the range live so a drag that started
        // at the old end can keep going instead of sticking.
        if let fresh = scrollableRange(of: state.scroller, horizontal: state.isHorizontal) {
            state.range = min(state.range.lowerBound, fresh.lowerBound)
                ... max(state.range.upperBound, fresh.upperBound)
        }
        // Content follows the pointer: pulling left reveals the end
        // of a shelf; pulling up scrolls the page down-content.
        let rawTarget = state.isHorizontal ? state.startOffset - delta
                                           : state.startOffset + delta
        let target = min(max(rawTarget, state.range.lowerBound), state.range.upperBound)
        let clip = state.scroller.contentView
        let current = state.isHorizontal ? clip.bounds.origin.x : clip.bounds.origin.y
        if abs(current - target) > 0.1 {
            clip.setBoundsOrigin(state.isHorizontal
                ? NSPoint(x: target, y: clip.bounds.origin.y)
                : NSPoint(x: clip.bounds.origin.x, y: target))
            state.scroller.reflectScrolledClipView(clip)
            ScrollActivity.noteScrollEvent()
        }
        state.samples.append((event.timestamp, target))
        state.samples.removeAll { event.timestamp - $0.time > 0.12 }
        drag = state
        return nil
    }

    private func handleMouseUp(_ event: NSEvent) -> NSEvent? {
        guard let state = drag else { return event }
        drag = nil
        // A press that never crossed the threshold is a click: replay
        // the held-back down, then let this up dispatch onto the card.
        // A drag's up is swallowed; the card never saw the press.
        guard state.dragging else {
            replayPress(state)
            return event
        }
        NSCursor.pop()
        startInertia(state, releasedAt: event.timestamp)
        return nil
    }

    /// Momentum after a flick: exponential decay, clamped at the ends.
    private func startInertia(_ state: DragState, releasedAt: TimeInterval) {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              let first = state.samples.first, let last = state.samples.last,
              releasedAt - last.time < 0.08, last.time > first.time
        else { return }
        let velocity = (last.offset - first.offset) / CGFloat(last.time - first.time)
        guard abs(velocity) > 60 else { return }
        stopInertia()
        inertiaScroller = state.scroller
        inertiaIsHorizontal = state.isHorizontal
        inertiaRange = state.range
        inertiaVelocity = velocity
        var lastTick = ProcessInfo.processInfo.systemUptime
        inertiaTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                guard let scroller = self.inertiaScroller else { self.stopInertia(); return }
                let now = ProcessInfo.processInfo.systemUptime
                let dt = min(now - lastTick, 0.05)
                lastTick = now
                let clip = scroller.contentView
                let current = self.inertiaIsHorizontal ? clip.bounds.origin.x
                                                       : clip.bounds.origin.y
                let target = min(max(current + self.inertiaVelocity * CGFloat(dt),
                                     self.inertiaRange.lowerBound),
                                 self.inertiaRange.upperBound)
                let hitEnd = target == self.inertiaRange.lowerBound
                    || target == self.inertiaRange.upperBound
                clip.setBoundsOrigin(self.inertiaIsHorizontal
                    ? NSPoint(x: target, y: clip.bounds.origin.y)
                    : NSPoint(x: clip.bounds.origin.x, y: target))
                scroller.reflectScrolledClipView(clip)
                ScrollActivity.noteScrollEvent()
                self.inertiaVelocity *= pow(0.95, CGFloat(dt * 60))
                if hitEnd || abs(self.inertiaVelocity) < 20 { self.stopInertia() }
            }
        }
    }

    private func stopInertia() {
        inertiaTimer?.invalidate()
        inertiaTimer = nil
        inertiaScroller = nil
        inertiaVelocity = 0
    }

    /// The horizontally scrollable shelf under the pointer, if any.
    private func shelf(under location: NSPoint, in window: NSWindow) -> NSScrollView? {
        var registered: [NSScrollView] = []
        for probe in probes.allObjects {
            guard probe.isHorizontal,
                  probe.window === window, !probe.isHiddenOrHasHiddenAncestor,
                  let shelf = probe.enclosingScrollView,
                  !shelf.isHiddenOrHasHiddenAncestor,
                  // The probe sits in the shelf's content, so its
                  // enclosing scroll view is the shelf; if that ever
                  // resolved to the page's vertical scroller instead,
                  // its document is tall, not wide, and it must not
                  // steal presses meant for the page.
                  hasScrollableRange(shelf, horizontal: true),
                  !registered.contains(where: { $0 === shelf }) else { continue }
            registered.append(shelf)
        }
        guard !registered.isEmpty else { return nil }
        // Hit-test first: it answers with what is actually under the
        // pointer. Geometry alone intermittently missed: the section
        // host freezes `convert` while the page scrolls, so a shelf's
        // window frame can lag its drawing by the scroll delta, and
        // `scrollClipDisabled` shelves draw (and hit) cards outside
        // their frame under the chrome. A hit inside a registered
        // shelf is exposed by definition — chrome covering it would
        // have been hit instead.
        if let hit = window.contentView?.hitTest(location) {
            var view: NSView? = hit
            while let current = view {
                if let shelf = current as? NSScrollView,
                   registered.contains(where: { $0 === shelf }) {
                    return shelf
                }
                view = current.superview
            }
        }
        // Probe-not-ready fallback: a shelf whose probe has not
        // registered yet (section just built/reused, first press
        // before any scroll) is still the innermost horizontally
        // scrollable view in the hit chain. Without this the first
        // drag did nothing and only a wheel scroll — which built /
        // refreshed the section — made dragging work.
        if let hit = window.contentView?.hitTest(location) {
            var view: NSView? = hit
            while let current = view {
                if let scroller = current as? NSScrollView,
                   !scroller.isHiddenOrHasHiddenAncestor,
                   !isRegisteredPage(scroller),
                   let range = scrollableRange(of: scroller, horizontal: true),
                   range.upperBound - range.lowerBound > 40 {
                    return scroller
                }
                view = current.superview
            }
        }
        // Geometry fallback for hits that land on the section host or
        // on transparent gaps: expand horizontally for the overflow
        // band, and keep the exposure check so floating chrome still
        // wins.
        var best: (scrollView: NSScrollView, area: CGFloat)?
        for shelf in registered {
            // Live frame by manual superview walk: `convert` is
            // frozen by the section host during page scroll, which
            // left shelves in the window's lower half with a stale
            // frame above the pointer and no drag at all.
            guard let live = liveWindowRect(of: shelf) else { continue }
            let frame = live.insetBy(dx: -96, dy: -6)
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
    /// presses aimed at that chrome. The hit view must belong to the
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

    /// The vertical page scroller under the pointer, if any: the
    /// innermost vertically scrollable ancestor of the hit view
    /// (covers raw scroll views — sidebar, panels, tables — as well
    /// as section-hosted pages), else a registered page whose live
    /// frame contains the point when the hit lands in a transparent
    /// gap. Chrome floating over the page hits outside every page
    /// scroller and is never stolen.
    private func pageScroller(under location: NSPoint, in window: NSWindow) -> NSScrollView? {
        if let hit = window.contentView?.hitTest(location) {
            var view: NSView? = hit
            while let current = view {
                if let scroller = current as? NSScrollView,
                   !scroller.isHiddenOrHasHiddenAncestor,
                   !isRegisteredShelf(scroller),
                   hasScrollableRange(scroller, horizontal: false) {
                    return scroller
                }
                view = current.superview
            }
            return nil
        }
        var best: (scrollView: NSScrollView, area: CGFloat)?
        for probe in probes.allObjects {
            guard !probe.isHorizontal,
                  probe.window === window, !probe.isHiddenOrHasHiddenAncestor,
                  let page = probe.enclosingScrollView,
                  !page.isHiddenOrHasHiddenAncestor,
                  hasScrollableRange(page, horizontal: false),
                  let frame = liveWindowRect(of: page),
                  frame.contains(location) else { continue }
            let area = frame.width * frame.height
            if best == nil || area < best!.area { best = (page, area) }
        }
        return best?.scrollView
    }

    /// Range check that first forces layout when the document has
    /// not been sized yet — a just-built section's shelf reports a
    /// fitting document until its first layout, which a wheel scroll
    /// used to trigger; the first press must not depend on that.
    private func hasScrollableRange(_ scroller: NSScrollView, horizontal: Bool) -> Bool {
        if scrollableRange(of: scroller, horizontal: horizontal) != nil { return true }
        scroller.layoutSubtreeIfNeeded()
        return scrollableRange(of: scroller, horizontal: horizontal) != nil
    }

    private func isRegisteredPage(_ scroller: NSScrollView) -> Bool {
        probes.allObjects.contains {
            !$0.isHorizontal && $0.enclosingScrollView === scroller
        }
    }

    /// A shelf's document can overflow its clip by a few points
    /// vertically (hover clearance); it must never be mistaken for
    /// the page scroller.
    private func isRegisteredShelf(_ scroller: NSScrollView) -> Bool {
        probes.allObjects.contains {
            $0.isHorizontal && $0.enclosingScrollView === scroller
        }
    }

    /// The page scroller enclosing a shelf, for vertical pulls that
    /// start on the shelf.
    private func enclosingPageScroller(of shelf: NSScrollView) -> NSScrollView? {
        var view = shelf.superview
        while let current = view {
            if let scroller = current as? NSScrollView,
               !isRegisteredShelf(scroller),
               scrollableRange(of: scroller, horizontal: false) != nil {
                return scroller
            }
            view = current.superview
        }
        return nil
    }

    /// A view's rect in window coordinates by manual superview walk,
    /// reading live frames/bounds only. `convert(_:to:)` cannot be
    /// used inside a section: `PageSectionView` freezes its window
    /// origin while the page scrolls, so converted frames lag the
    /// drawing by the scroll delta. Clip views that actually clip
    /// intersect the rect; hidden ancestors yield nil.
    private func liveWindowRect(of view: NSView) -> CGRect? {
        var rect = view.bounds
        var current: NSView? = view
        while let node = current {
            if node.isHidden { return nil }
            let superview = node.superview
            rect = map(rect, from: node, superviewFlipped: superview?.isFlipped ?? false)
            if let clip = superview as? NSClipView, clip.clipsToBounds {
                rect = rect.intersection(clip.bounds)
                if rect.isNull || rect.width <= 0 || rect.height <= 0 { return nil }
            }
            current = superview
        }
        return rect
    }

    private func map(_ rect: CGRect, from view: NSView, superviewFlipped: Bool) -> CGRect {
        let bounds = view.bounds
        let frame = view.frame
        let scaleX = bounds.width > 0 ? frame.width / bounds.width : 1
        let scaleY = bounds.height > 0 ? frame.height / bounds.height : 1
        let x = frame.minX + (rect.minX - bounds.minX) * scaleX
        let y: CGFloat
        if view.isFlipped == superviewFlipped {
            y = frame.minY + (rect.minY - bounds.minY) * scaleY
        } else {
            y = frame.maxY - (rect.maxY - bounds.minY) * scaleY
        }
        return CGRect(x: x, y: y, width: rect.width * scaleX, height: rect.height * scaleY)
    }

    /// Offset range the scroller can scroll through on one axis, or
    /// nil when its content fits the viewport (nothing to drag).
    private func scrollableRange(of scroller: NSScrollView, horizontal: Bool) -> ClosedRange<CGFloat>? {
        guard let document = scroller.documentView else { return nil }
        let insets = scroller.contentInsets
        let clipSize = scroller.contentView.bounds.size
        let minOffset = horizontal ? document.frame.minX - insets.left
                                   : document.frame.minY - insets.top
        let maxOffset = horizontal
            ? document.frame.maxX - clipSize.width + insets.right
            : document.frame.maxY - clipSize.height + insets.bottom
        guard maxOffset > minOffset + 0.5 else { return nil }
        return minOffset...maxOffset
    }
}
#endif
