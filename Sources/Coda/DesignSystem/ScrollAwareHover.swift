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

/// Hover state for one hoverable view, driven by two independent channels
/// so an exit can never get stuck:
///
/// 1. SwiftUI `onHover` — exact content frame, immediate enter/exit.
/// 2. A geometry watchdog — the view's SwiftUI-measured global frame is
///    re-checked against the pointer's live position on every mouse
///    event, on scroll settle, and whenever the frame itself moves
///    (scrolling content under a stationary pointer). This corrects any
///    `onHover` exit that navigation pushes, context menus or cell reuse
///    occasionally drop.
///
/// The previous implementation derived geometry from the frame of an
/// invisible `NSViewRepresentable` placed in `.background`. That frame is
/// not the content's frame — representables without an intrinsic size can
/// be stretched well beyond the view they decorate — so every row/card
/// judged the pointer "inside" at once: all hover frames lit together,
/// artwork stayed zoomed after the pointer left, and everything only
/// cleared when the pointer left the window. It also re-emitted `true`
/// on every SwiftUI update while active, and writing the same `@State`
/// value re-rendered the view, which re-emitted again — a self-sustaining
/// update loop for as long as the pointer hovered. Both are gone: the
/// frame now comes from `GeometryReader`, and the action only fires on
/// an actual active/inactive transition.
///
/// Entries are still suppressed while content scrolls beneath the
/// pointer (rows crossed mid-scroll must not flash); the suppressed
/// entry is remembered and the post-scroll settle check activates the
/// view actually under the resting pointer. Exits are never suppressed.
@MainActor
final class HoverEntry {
    var action: ((Bool) -> Void)?
    weak var window: NSWindow?
    /// The anchor NSView sized exactly to the content. Its AppKit window
    /// rect is the only frame that stays true inside a nested hosting
    /// view (`PageSectionHost` sections, scroll-isolated shelves, native
    /// table cells): SwiftUI's `.global` space there is the hosting
    /// view's own space, offset from the window by the section's place
    /// on the page and the scroll position, so converting it as if it
    /// were window space lit the hover frame on a row away from the
    /// pointer (frame and cursor visibly separated).
    weak var anchorView: NSView?
    var wantsPointingHand = false
    private var cursorPushed = false
    private(set) var isActive = false
    /// SwiftUI global frame of the decorated content, kept current by
    /// the modifier's `GeometryReader` (scrolling moves it).
    private var frame: CGRect = .zero
    /// Entered while scrolling; activate on settle if still inside.
    private var pendingEntry = false

    nonisolated init() {}

    /// Channel 1: SwiftUI `onHover`.
    func handleHover(_ hovering: Bool) {
        if hovering {
            if ScrollActivity.isScrolling {
                pendingEntry = true
            } else {
                activate()
            }
        } else {
            pendingEntry = false
            deactivate()
        }
    }

    /// The content moved (scroll, resize, navigation return). Re-derive
    /// against the stationary pointer: a row that slid away from the
    /// pointer deactivates even though no mouse event fired.
    func frameChanged(_ newFrame: CGRect) {
        guard newFrame != frame else { return }
        let isFirstFrame = frame == .zero
        frame = newFrame
        // First frame: the view may have appeared under a stationary
        // pointer (returning from a pushed page), so check entry too.
        // Later moves only need to clear/confirm an existing hover.
        guard window != nil, isActive || pendingEntry || isFirstFrame else { return }
        reconcile(
            pointer: NSEvent.mouseLocation,
            eventWindow: HoverRegistry.lastEventWindow,
            assumeOwnWindow: true
        )
    }

    /// Channel 2: geometry watchdog.
    func reconcile(pointer: NSPoint, eventWindow: NSWindow?, assumeOwnWindow: Bool = false) {
        if isPointerInside(pointer: pointer, eventWindow: eventWindow, assumeOwnWindow: assumeOwnWindow) {
            if ScrollActivity.isScrolling {
                if !isActive { pendingEntry = true }
            } else {
                activate()
            }
        } else {
            pendingEntry = false
            deactivate()
        }
    }

    private func isPointerInside(pointer: NSPoint, eventWindow: NSWindow?, assumeOwnWindow: Bool) -> Bool {
        guard NSApp.isActive, let window, let contentView = window.contentView,
              frame.width > 0, frame.height > 0 else { return false }
        if let eventWindow {
            guard eventWindow === window else { return false }
        } else if assumeOwnWindow {
            guard window.isKeyWindow || window === HoverRegistry.lastEventWindow else { return false }
        } else {
            return false
        }
        // Prefer the anchor's live AppKit rect: it already includes
        // every hosting-view offset and the current scroll position.
        // The SwiftUI global frame is only a fallback for the brief
        // moment before the anchor is in a window, and is exact only
        // at the window's root hosting view.
        let windowRect: CGRect
        if let anchorView, anchorView.window === window,
           anchorView.bounds.width > 0, anchorView.bounds.height > 0 {
            windowRect = anchorView.convert(anchorView.bounds, to: nil)
        } else {
            windowRect = CGRect(
                x: contentView.frame.minX + frame.minX,
                y: contentView.frame.maxY - frame.maxY,
                width: frame.width,
                height: frame.height
            )
        }
        let windowPoint = window.convertPoint(fromScreen: pointer)
        return windowRect.contains(windowPoint)
    }

    private func activate() {
        pendingEntry = false
        guard !isActive else { return }
        isActive = true
        if wantsPointingHand, !cursorPushed {
            NSCursor.pointingHand.push()
            cursorPushed = true
        }
        action?(true)
    }

    private func deactivate() {
        guard isActive else { return }
        isActive = false
        popCursorIfNeeded()
        action?(false)
    }

    private func popCursorIfNeeded() {
        guard cursorPushed else { return }
        cursorPushed = false
        NSCursor.pop()
    }

    func forceDeactivate() {
        pendingEntry = false
        deactivate()
    }

    /// Lifecycle callbacks (removal, hide, dismantle) run inside SwiftUI
    /// update passes, where writing @State is undefined; defer the exit.
    /// `isActive` flips immediately so a following entry re-enters
    /// cleanly, and main-queue FIFO keeps the deferred exit ahead of it.
    func deferDeactivate() {
        pendingEntry = false
        guard isActive else { return }
        isActive = false
        popCursorIfNeeded()
        if let action {
            DispatchQueue.main.async { action(false) }
        }
    }
}

/// Registry of live hover entries plus the global mouse-event watchdog.
@MainActor
enum HoverRegistry {
    private static let entries = NSHashTable<HoverEntry>.weakObjects()
    private static var monitor: Any?
    private static var observers: [NSObjectProtocol] = []
    private static var settleWorkItem: DispatchWorkItem?

    /// Window the pointer was last seen in via a real event. Geometry
    /// alone cannot tell "pointer over this window" from "pointer over
    /// another app's window that happens to overlap it", so non-event
    /// reconciles consult this instead of assuming.
    private(set) static var lastEventWindow: NSWindow?

    static func register(_ entry: HoverEntry) {
        installIfNeeded()
        entries.add(entry)
    }

    static func unregister(_ entry: HoverEntry) {
        entries.remove(entry)
    }

    static func noteScroll(event: NSEvent? = nil) {
        if let event, let window = event.window {
            lastEventWindow = window
        }
        scheduleSettleReconcile()
    }

    /// After scrolling stops, activate the entry actually under the
    /// resting pointer and clear everything else.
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
        for entry in entries.allObjects {
            entry.reconcile(pointer: pointer, eventWindow: eventWindow, assumeOwnWindow: assumeOwnWindow)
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
            let pointer = window.convertPoint(toScreen: event.locationInWindow)
            HoverRegistry.reconcileAll(pointer: pointer, eventWindow: window)
            return event
        }
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated {
                    HoverRegistry.lastEventWindow = nil
                    for entry in HoverRegistry.entries.allObjects { entry.forceDeactivate() }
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

/// Invisible anchor whose only jobs are to learn which window the
/// content lives in and to report lifecycle (hide/remove). Its own
/// frame is never used for hit geometry — see `HoverEntry`.
private final class HoverAnchorView: NSView {
    var entry: HoverEntry?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        MainActor.assumeIsolated {
            guard let entry else { return }
            if let window {
                entry.window = window
                // The watchdog's local monitor only sees mouseMoved
                // events the window actually generates.
                window.acceptsMouseMovedEvents = true
                HoverRegistry.register(entry)
                entry.reconcile(
                    pointer: NSEvent.mouseLocation,
                    eventWindow: HoverRegistry.lastEventWindow,
                    assumeOwnWindow: true
                )
            } else {
                HoverRegistry.unregister(entry)
                entry.window = nil
                entry.deferDeactivate()
            }
        }
    }

    override func viewDidHide() {
        super.viewDidHide()
        MainActor.assumeIsolated { entry?.deferDeactivate() }
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        MainActor.assumeIsolated {
            entry?.reconcile(
                pointer: NSEvent.mouseLocation,
                eventWindow: HoverRegistry.lastEventWindow,
                assumeOwnWindow: true
            )
        }
    }
}

private struct HoverAnchorRepresentable: NSViewRepresentable {
    let entry: HoverEntry
    let action: (Bool) -> Void

    func makeNSView(context: Context) -> HoverAnchorView {
        let view = HoverAnchorView()
        view.entry = entry
        view.setAccessibilityElement(false)
        MainActor.assumeIsolated {
            entry.action = action
            entry.anchorView = view
        }
        return view
    }

    /// Take exactly the proposed size (the content's size, from the
    /// modifier's GeometryReader) so the anchor's window rect is the
    /// content's rect, never a stretched background.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: HoverAnchorView,
                      context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }

    func updateNSView(_ view: HoverAnchorView, context: Context) {
        // Refresh the closure only. Deliberately no re-emit/reconcile
        // here: emitting on every update fed back into @State writes
        // and re-rendered the hovered view in a loop.
        MainActor.assumeIsolated {
            entry.action = action
            entry.anchorView = view
        }
    }

    static func dismantleNSView(_ view: HoverAnchorView, coordinator: ()) {
        MainActor.assumeIsolated {
            guard let entry = view.entry else { return }
            HoverRegistry.unregister(entry)
            entry.deferDeactivate()
            entry.action = nil
            if entry.anchorView === view { entry.anchorView = nil }
            view.entry = nil
        }
    }
}

private struct ScrollAwareHoverModifier: ViewModifier {
    let pointingHand: Bool
    let action: (Bool) -> Void
    @State private var entry = HoverEntry()

    func body(content: Content) -> some View {
        content
            .background {
                GeometryReader { geo in
                    // The anchor is sized to the content so its AppKit
                    // window rect can drive the watchdog (see HoverEntry).
                    HoverAnchorRepresentable(entry: entry, action: action)
                        .frame(width: geo.size.width, height: geo.size.height)
                        .onAppear {
                            entry.wantsPointingHand = pointingHand
                            entry.frameChanged(geo.frame(in: .global))
                        }
                        .onChange(of: geo.frame(in: .global)) { _, newFrame in
                            entry.frameChanged(newFrame)
                        }
                }
            }
            .onHover { entry.handleHover($0) }
    }
}
#endif

extension View {
    /// Pointer hover that cannot get stuck on: on macOS, SwiftUI
    /// `onHover` drives enter/exit against the exact content frame,
    /// backed by a geometry watchdog (measured frame vs. live pointer
    /// position) that clears any exit the system drops. Entries are
    /// suppressed while content scrolls beneath a stationary pointer
    /// so crossed rows do not flash; exits are never suppressed.
    func scrollAwareHover(pointingHand: Bool = false,
                          perform action: @escaping (Bool) -> Void) -> some View {
        #if os(macOS)
        modifier(ScrollAwareHoverModifier(pointingHand: pointingHand, action: action))
        #else
        onHover(perform: action)
        #endif
    }
}
