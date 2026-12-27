import SwiftUI
#if os(macOS)
import AppKit

/// Tracks wheel, trackpad and live scroll activity without publishing anything,
/// so hover handlers can consult it without re-rendering the views that read it.
@MainActor
enum ScrollActivity {
    /// Hover entries are ignored for this long after the last scroll event,
    /// which also covers the gaps between momentum events.
    private static let settleInterval: TimeInterval = 0.2
    private static var lastScrollTime: TimeInterval = -.infinity
    private static var liveScrollDepth = 0
    private static var monitor: Any?
    private static var observers: [NSObjectProtocol] = []

    static var isScrolling: Bool {
        installIfNeeded()
        return liveScrollDepth > 0
            || ProcessInfo.processInfo.systemUptime - lastScrollTime < settleInterval
    }

    /// A wheel step redirected into a horizontal shelf is swallowed before
    /// dispatch, so this monitor may never see it; the redirector reports
    /// it here to keep hover suppressed while the shelf slides.
    static func noteScrollEvent() {
        installIfNeeded()
        lastScrollTime = ProcessInfo.processInfo.systemUptime
        HoverRegistry.noteScroll()
    }

    static func installIfNeeded() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
            // Event timestamps share the system uptime clock.
            ScrollActivity.lastScrollTime = event.timestamp
            HoverRegistry.noteScroll(event: event)
            return event
        }
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: NSScrollView.willStartLiveScrollNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { ScrollActivity.liveScrollDepth += 1 }
            },
            center.addObserver(forName: NSScrollView.didEndLiveScrollNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated {
                    ScrollActivity.liveScrollDepth = max(0, ScrollActivity.liveScrollDepth - 1)
                    ScrollActivity.lastScrollTime = ProcessInfo.processInfo.systemUptime
                    HoverRegistry.noteScroll()
                }
            },
        ]
    }
}

/// Level-triggered hover tracking.
///
/// SwiftUI's `onHover` is edge-triggered: it only reports entries and exits,
/// and an exit is occasionally dropped — navigation pushes, context menus,
/// cell reuse and fast scrolls all lose them — leaving the highlight on a
/// row the pointer has already left, with no later event to correct it.
///
/// Instead every hoverable view registers a tracking view here, and on
/// *every* pointer event each registered view re-derives "is the pointer
/// inside my visible rect right now" from live geometry. The highlighted
/// row is therefore always the row under the pointer by construction, not
/// by remembering the last edge event. Entries are still suppressed while
/// content scrolls beneath the pointer (rows crossed mid-scroll must not
/// flash), but the post-scroll re-check also uses live geometry, so only
/// the row actually under the resting pointer lights up.
@MainActor
enum HoverRegistry {
    private static let views = NSHashTable<HoverTrackingView>.weakObjects()
    private static var monitor: Any?
    private static var observers: [NSObjectProtocol] = []
    private static var settleWorkItem: DispatchWorkItem?

    /// Window the pointer was last seen in via a real event, and when.
    /// Geometry alone cannot tell "pointer over this window" from "pointer
    /// over another app's window that happens to overlap it", so non-event
    /// reconciles consult this instead of assuming.
    private(set) static var lastEventWindow: NSWindow?
    private(set) static var lastMouseEventUptime: TimeInterval = -.infinity

    static func register(_ view: HoverTrackingView) {
        installIfNeeded()
        views.add(view)
    }

    static func unregister(_ view: HoverTrackingView) {
        views.remove(view)
    }

    static func noteScroll(event: NSEvent? = nil) {
        if let event, let window = event.window {
            lastEventWindow = window
            lastMouseEventUptime = event.timestamp
        }
        scheduleSettleReconcile()
    }

    /// After scrolling stops, re-derive every hover from the pointer's
    /// actual resting position.
    private static func scheduleSettleReconcile() {
        settleWorkItem?.cancel()
        let workItem = DispatchWorkItem {
            MainActor.assumeIsolated {
                if ScrollActivity.isScrolling {
                    scheduleSettleReconcile()
                } else {
                    settleWorkItem = nil
                    reconcileAll(pointer: NSEvent.mouseLocation, eventWindow: fallbackEventWindow())
                }
            }
        }
        settleWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: workItem)
    }

    private static func fallbackEventWindow() -> NSWindow? {
        if let lastEventWindow { return lastEventWindow }
        let pointer = NSEvent.mouseLocation
        if let key = NSApp.keyWindow, key.frame.contains(pointer) { return key }
        return nil
    }

    static func reconcileAll(pointer: NSPoint, eventWindow: NSWindow?, assumeOwnWindow: Bool = false) {
        for view in views.allObjects {
            view.reconcile(pointer: pointer, eventWindow: eventWindow, assumeOwnWindow: assumeOwnWindow)
        }
    }

    private static func installIfNeeded() {
        guard monitor == nil else { return }
        ScrollActivity.installIfNeeded()
        let types: NSEvent.EventTypeMask = [
            .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged,
            .leftMouseDown, .rightMouseDown, .otherMouseDown,
        ]
        monitor = NSEvent.addLocalMonitorForEvents(matching: types) { event in
            guard let window = event.window else { return event }
            HoverRegistry.lastEventWindow = window
            HoverRegistry.lastMouseEventUptime = event.timestamp
            let pointer = window.convertPoint(toScreen: event.locationInWindow)
            HoverRegistry.reconcileAll(pointer: pointer, eventWindow: window)
            return event
        }
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated {
                    HoverRegistry.lastEventWindow = nil
                    for view in HoverRegistry.views.allObjects { view.forceDeactivate() }
                }
            },
            center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated {
                    HoverRegistry.reconcileAll(
                        pointer: NSEvent.mouseLocation,
                        eventWindow: HoverRegistry.fallbackEventWindow()
                    )
                }
            },
            // Pointer stationary while the window moves/resizes under it:
            // no mouseMoved fires, so re-derive from current geometry.
            center.addObserver(forName: NSWindow.didResizeNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated {
                    HoverRegistry.reconcileAll(pointer: NSEvent.mouseLocation, eventWindow: nil, assumeOwnWindow: true)
                }
            },
            center.addObserver(forName: NSWindow.didMoveNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated {
                    HoverRegistry.reconcileAll(pointer: NSEvent.mouseLocation, eventWindow: nil, assumeOwnWindow: true)
                }
            },
        ]
    }
}

/// Invisible view placed behind the hoverable content. Owns the tracking
/// area and the active/pending state; geometry checks do the rest.
final class HoverTrackingView: NSView {
    var action: ((Bool) -> Void)?
    private(set) var isActive = false
    private var reconcileScheduled = false
    private var scheduledEventWindow: NSWindow?
    private var scheduledAssumeOwnWindow = false
    private var scheduledReemit = false

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        ))
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        MainActor.assumeIsolated {
            if window != nil {
                HoverRegistry.register(self)
                scheduleReconcile(assumeOwnWindow: true)
            } else {
                HoverRegistry.unregister(self)
                deferDeactivate()
            }
        }
    }

    override func viewDidHide() {
        super.viewDidHide()
        MainActor.assumeIsolated { deferDeactivate() }
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        MainActor.assumeIsolated { scheduleReconcile(assumeOwnWindow: true) }
    }

    override func layout() {
        super.layout()
        // Frame moved under a stationary pointer (sidebar collapse,
        // resize, returning from a pushed page): re-derive, coalesced.
        MainActor.assumeIsolated { scheduleReconcile(assumeOwnWindow: true) }
    }

    // Tracking-area callbacks are a second trigger source: they catch the
    // pointer leaving the window/app (no mouseMoved is delivered to us
    // then) and the view sliding under a stationary pointer. The verdict
    // still comes from geometry, never from the edge itself.
    override func mouseEntered(with event: NSEvent) { reconcileFromTrackingArea() }
    override func mouseExited(with event: NSEvent) { reconcileFromTrackingArea() }
    override func mouseMoved(with event: NSEvent) { reconcileFromTrackingArea() }

    private func reconcileFromTrackingArea() {
        MainActor.assumeIsolated {
            reconcile(pointer: NSEvent.mouseLocation, eventWindow: window)
        }
    }

    /// Re-derive hover from live geometry. `eventWindow` is the window the
    /// pointer event actually landed in; `assumeOwnWindow` is for
    /// geometry-only triggers (layout/unhide/resize) where the pointer is
    /// known to be over this window only if it is key or was the last
    /// event window.
    @MainActor
    func reconcile(pointer: NSPoint, eventWindow: NSWindow?, assumeOwnWindow: Bool = false) {
        let inside = isPointerInside(pointer: pointer, eventWindow: eventWindow, assumeOwnWindow: assumeOwnWindow)
        if inside {
            guard !isActive else { return }
            // Suppress the flash while rows slide under the pointer; the
            // settle re-check re-derives from geometry, so a row the
            // pointer has since left never lights up late.
            guard !ScrollActivity.isScrolling else { return }
            isActive = true
            action?(true)
        } else {
            guard isActive else { return }
            isActive = false
            action?(false)
        }
    }

    @MainActor
    private func isPointerInside(pointer: NSPoint, eventWindow: NSWindow?, assumeOwnWindow: Bool) -> Bool {
        guard NSApp.isActive, let window, !isHiddenOrHasHiddenAncestor else { return false }
        if let eventWindow {
            guard eventWindow === window else { return false }
        } else if assumeOwnWindow {
            guard window.isKeyWindow || window === HoverRegistry.lastEventWindow else { return false }
        } else {
            return false
        }
        let windowPoint = window.convertPoint(fromScreen: pointer)
        let viewPoint = convert(windowPoint, from: nil)
        // visibleRect accounts for scroll-view clipping: a row whose frame
        // extends under the toolbar must not light up from there.
        return visibleRect.contains(viewPoint)
    }

    @MainActor
    func forceDeactivate() {
        guard isActive else { return }
        isActive = false
        action?(false)
    }

    /// Lifecycle callbacks (removal, hide, dismantle) run inside SwiftUI
    /// update passes, where writing @State is undefined; defer the exit.
    /// `isActive` flips immediately so a following reconcile re-enters
    /// cleanly, and main-queue FIFO keeps the deferred exit ahead of it.
    @MainActor
    func deferDeactivate() {
        guard isActive else { return }
        isActive = false
        if let action {
            DispatchQueue.main.async { action(false) }
        }
    }

    /// The SwiftUI view re-rendered (possibly rebound to another song by
    /// cell reuse, with a fresh action closure). If the pointer is still
    /// here, the new closure must hear `true` — the old one may have
    /// recorded hover against the previous song. Gated on a recent real
    /// mouse event so a background re-render cannot resurrect hover after
    /// the pointer left the app (tracking-area exit owns that case).
    @MainActor
    func noteSwiftUIUpdate() {
        // Already active: the highlight is on, it just may be recorded
        // against the previous song; re-emitting transfers it. Not active:
        // only a recent real mouse event may create hover, so background
        // re-renders cannot resurrect it after the pointer left the app.
        let recentMouseEvent = ProcessInfo.processInfo.systemUptime - HoverRegistry.lastMouseEventUptime < 0.5
        guard isActive || recentMouseEvent else { return }
        scheduleReconcile(eventWindow: HoverRegistry.lastEventWindow, reemitIfActive: true)
    }

    @MainActor
    private func scheduleReconcile(
        eventWindow: NSWindow? = nil,
        assumeOwnWindow: Bool = false,
        reemitIfActive: Bool = false
    ) {
        // Coalesce, merging flags so a layout-triggered reconcile cannot
        // swallow a pending re-emit (or vice versa).
        if let eventWindow { scheduledEventWindow = eventWindow }
        scheduledAssumeOwnWindow = scheduledAssumeOwnWindow || assumeOwnWindow
        scheduledReemit = scheduledReemit || reemitIfActive
        guard !reconcileScheduled else { return }
        reconcileScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            MainActor.assumeIsolated {
                self.reconcileScheduled = false
                let eventWindow = self.scheduledEventWindow
                let assumeOwnWindow = self.scheduledAssumeOwnWindow
                let reemit = self.scheduledReemit
                self.scheduledEventWindow = nil
                self.scheduledAssumeOwnWindow = false
                self.scheduledReemit = false
                let wasActive = self.isActive
                self.reconcile(
                    pointer: NSEvent.mouseLocation,
                    eventWindow: eventWindow,
                    assumeOwnWindow: assumeOwnWindow
                )
                if reemit, wasActive, self.isActive {
                    self.action?(true)
                }
            }
        }
    }
}

private struct HoverTrackingRepresentable: NSViewRepresentable {
    let action: (Bool) -> Void

    func makeNSView(context: Context) -> HoverTrackingView {
        let view = HoverTrackingView()
        view.action = action
        view.setAccessibilityElement(false)
        return view
    }

    func updateNSView(_ view: HoverTrackingView, context: Context) {
        view.action = action
        MainActor.assumeIsolated { view.noteSwiftUIUpdate() }
    }

    static func dismantleNSView(_ view: HoverTrackingView, coordinator: ()) {
        MainActor.assumeIsolated {
            HoverRegistry.unregister(view)
            view.deferDeactivate()
            view.action = nil
        }
    }
}
#endif

extension View {
    /// Pointer hover that cannot get stuck on the wrong row: on macOS the
    /// highlight is re-derived from the pointer's live position on every
    /// mouse event (see `HoverRegistry`), with entries suppressed while
    /// content scrolls beneath a stationary pointer so crossed rows do
    /// not flash. Exits are never suppressed.
    func scrollAwareHover(perform action: @escaping (Bool) -> Void) -> some View {
        #if os(macOS)
        background { HoverTrackingRepresentable(action: action) }
        #else
        onHover(perform: action)
        #endif
    }
}
