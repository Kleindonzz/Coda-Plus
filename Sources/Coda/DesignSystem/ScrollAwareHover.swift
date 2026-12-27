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
    }

    static func installIfNeeded() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
            // Event timestamps share the system uptime clock.
            ScrollActivity.lastScrollTime = event.timestamp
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
                }
            },
        ]
    }
}

private struct ScrollAwareHoverModifier: ViewModifier {
    let action: (Bool) -> Void
    @State private var tracker = HoverTracker()

    private final class HoverTracker {
        var isInside = false
        var isActive = false
        var pendingEntry: DispatchWorkItem?
    }

    init(action: @escaping (Bool) -> Void) {
        self.action = action
        ScrollActivity.installIfNeeded()
    }

    func body(content: Content) -> some View {
        content.onHover { hovering in
            if hovering {
                tracker.isInside = true
                guard !tracker.isActive else { return }
                if ScrollActivity.isScrolling {
                    // Rows crossed mid-scroll must not flash, but the row
                    // the pointer finally rests on must light up even if
                    // the pointer never moves again: re-check after the
                    // scroll settles instead of dropping the entry.
                    schedulePendingEntry()
                } else {
                    tracker.pendingEntry?.cancel()
                    tracker.pendingEntry = nil
                    tracker.isActive = true
                    action(true)
                }
            } else {
                tracker.isInside = false
                tracker.pendingEntry?.cancel()
                tracker.pendingEntry = nil
                // Ignore exits for views whose entry was suppressed during scroll,
                // avoiding redundant state writes and animations on every crossed row.
                guard tracker.isActive else { return }
                tracker.isActive = false
                action(false)
            }
        }
        .onDisappear {
            // Covering or removing the view (navigation push, context menu
            // opening a destination) does not deliver a hover exit, so the
            // highlight would still be on when the view reappears with the
            // pointer elsewhere, and the stale `isActive` would swallow the
            // next real entry. Reset here so reappearance starts unhovered.
            tracker.isInside = false
            tracker.pendingEntry?.cancel()
            tracker.pendingEntry = nil
            guard tracker.isActive else { return }
            tracker.isActive = false
            action(false)
        }
    }

    private func schedulePendingEntry() {
        tracker.pendingEntry?.cancel()
        let tracker = tracker
        let action = action
        var workItem: DispatchWorkItem?
        workItem = DispatchWorkItem {
            guard tracker.isInside, !tracker.isActive else { return }
            if ScrollActivity.isScrolling {
                // Still settling; check again shortly. Only the row under
                // the resting pointer survives to activation.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: workItem!)
            } else {
                tracker.pendingEntry = nil
                tracker.isActive = true
                action(true)
            }
        }
        tracker.pendingEntry = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.22, execute: workItem!)
    }
}
#endif

extension View {
    /// `onHover` that ignores pointer entries while content scrolls beneath a
    /// stationary pointer. Otherwise every card and row crossed during a
    /// scroll starts its own hover animation and shadow pass. Exits still
    /// arrive for previously hovered views, so nothing stays highlighted.
    func scrollAwareHover(perform action: @escaping (Bool) -> Void) -> some View {
        #if os(macOS)
        modifier(ScrollAwareHoverModifier(action: action))
        #else
        onHover(perform: action)
        #endif
    }
}
