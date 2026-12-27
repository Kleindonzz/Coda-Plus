import SwiftUI

#if os(iOS)
/// Unified bottom-chrome collapse state for one iOS window.
///
/// Finger-up scrolling in any primary vertical scroll view collapses the
/// bottom navigation to [推荐 icon][mini player]; tapping 推荐 (or
/// scrolling back to the top) restores the full bar. Search fields are
/// not part of this: a page's own search stays inline in its original
/// place and scrolls with the page, and pages without a search show
/// none.
@MainActor
final class IOSChromeCollapseState: ObservableObject {
    @Published private(set) var isCollapsed = false
    /// 0 at the top (top frost fully transparent), 1 once scrolled.
    /// Quantized so scroll reporting does not re-render per frame.
    @Published private(set) var topFrostProgress: CGFloat = 0
    private var upwardAccumulation: CGFloat = 0
    /// Off while the Safari bottom bar is up (iPhone portrait): that bar
    /// never collapses, and a stale collapsed flag would greet the user
    /// when they switch back to the scroll-collapse style. Plain, not
    /// published — the gesture installer re-asserts it on every update.
    private(set) var isCollapseEnabled = true

    func setCollapseEnabled(_ enabled: Bool) {
        guard isCollapseEnabled != enabled else { return }
        isCollapseEnabled = enabled
        if !enabled { expand() }
    }

    static func frostProgress(offsetY: CGFloat) -> CGFloat {
        let raw = min(max(offsetY / 48, 0), 1)
        return (raw / 0.05).rounded() * 0.05
    }

    func reportTopFrost(progress: CGFloat) {
        guard topFrostProgress != progress else { return }
        topFrostProgress = progress
    }

    /// Fed by the primary scroll view probe while the finger (or momentum)
    /// is scrolling. `offsetY` is measured from the top resting position.
    func reportScroll(offsetY: CGFloat, deltaY: CGFloat) {
        guard isCollapseEnabled else { return }
        if offsetY < 24 {
            upwardAccumulation = 0
            setCollapsed(false)
            return
        }
        if deltaY > 0 {
            upwardAccumulation += deltaY
            if upwardAccumulation > 32, offsetY > 90 {
                setCollapsed(true)
            }
        } else if deltaY < -2 {
            upwardAccumulation = 0
        }
    }

    func expand() {
        upwardAccumulation = 0
        setCollapsed(false)
    }

    /// Global window drag observer entry point (see
    /// `ChromeCollapseGestureInstaller`): a vertical finger-up drag
    /// anywhere in the window collapses the bottom bar, whatever scroll
    /// container the page uses.
    func collapseFromGlobalDrag() {
        guard isCollapseEnabled else { return }
        upwardAccumulation = 0
        reportTopFrost(progress: 1)
        setCollapsed(true)
    }

    /// Apple Music-style morph: the mini player sinks from above the tab
    /// bar into the navigation row while the tab icons shrink and fade
    /// out and the 推荐 circle grows in beside it; expanding reverses
    /// the same spring. Every chrome form (iOS 26 native bar + accessory,
    /// legacy `GlassTabBar`, compact iPad, landscape capsules) keys its
    /// transitions off this one animation so the pieces move together.
    static var morphAnimation: Animation {
        UIAccessibility.isReduceMotionEnabled
            ? .easeOut(duration: 0.15)
            : .spring(response: 0.45, dampingFraction: 0.85)
    }

    private func setCollapsed(_ collapsed: Bool) {
        guard isCollapsed != collapsed else { return }
        RunLog.info(.library, "chrome collapse -> \(collapsed)")
        withAnimation(Self.morphAnimation) {
            isCollapsed = collapsed
        }
    }
}

private struct IOSChromeCollapseKey: EnvironmentKey {
    /// Inert fallback for previews/macOS-hosted subtrees; real windows
    /// inject their own instance at the root.
    static let defaultValue: IOSChromeCollapseState = MainActor.assumeIsolated { IOSChromeCollapseState() }
}

extension EnvironmentValues {
    var iosChromeCollapse: IOSChromeCollapseState {
        get { self[IOSChromeCollapseKey.self] }
        set { self[IOSChromeCollapseKey.self] = newValue }
    }
}

/// Observes the collapse state from the environment without making the
/// enclosing (large) view observe it.
struct ChromeCollapseGate<Content: View>: View {
    @Environment(\.iosChromeCollapse) private var state
    @ViewBuilder var content: (IOSChromeCollapseState) -> Content

    var body: some View {
        Observed(state: state, content: content)
    }

    private struct Observed: View {
        @ObservedObject var state: IOSChromeCollapseState
        @ViewBuilder var content: (IOSChromeCollapseState) -> Content
        var body: some View { content(state) }
    }
}

/// Top frost with zero tint: pure blur only, no background-color
/// opacity layer. An alpha-gradient mask over the material makes the
/// blur itself strongest at the very top and thin out downward to
/// zero blur at the band's bottom edge, where content is fully clear.
/// The mask follows a many-stop ease-out curve over a 180pt band:
/// alpha stays near full through the status/navigation area, then
/// decays ever more slowly and approaches zero asymptotically, so
/// the band's bottom edge is invisible — no hard dividing line where
/// the material ends (the earlier 120pt band dropped 0.38 → 0 over
/// its last 30pt, which read as a sharp horizontal edge on device).
/// `progress` (0 at the page top, 1 once scrolled) fades the whole
/// band in; at the top it is invisible. Never takes touches. Shared
/// by every scrollable page (primary vertical scroll views and
/// List/Form pages via `nativeTabBarScrolling()`).
struct TopGradientFrost: View {
    var progress: CGFloat
    var height: CGFloat = 180

    private var fadeMask: LinearGradient {
        // Ease-out decay: slope is steepest mid-band and flattens
        // toward both ends, so neither the top nor the bottom of the
        // band shows a visible boundary.
        LinearGradient(stops: [
            .init(color: .black, location: 0),
            .init(color: .black.opacity(0.99), location: 0.12),
            .init(color: .black.opacity(0.96), location: 0.24),
            .init(color: .black.opacity(0.90), location: 0.36),
            .init(color: .black.opacity(0.80), location: 0.47),
            .init(color: .black.opacity(0.67), location: 0.57),
            .init(color: .black.opacity(0.52), location: 0.66),
            .init(color: .black.opacity(0.38), location: 0.74),
            .init(color: .black.opacity(0.25), location: 0.81),
            .init(color: .black.opacity(0.15), location: 0.87),
            .init(color: .black.opacity(0.08), location: 0.92),
            .init(color: .black.opacity(0.035), location: 0.96),
            .init(color: .black.opacity(0.01), location: 0.985),
            .init(color: .clear, location: 1),
        ], startPoint: .top, endPoint: .bottom)
    }

    var body: some View {
        Rectangle().fill(.regularMaterial)
            .mask(fadeMask)
        .frame(maxWidth: .infinity)
        .frame(height: height)
        .opacity(progress)
        .ignoresSafeArea(.container, edges: .top)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The collapsed bottom bar: 推荐 icon and the mini player sunk into
/// the navigation row.
///
/// Morph, not a swap: the player enters from exactly where the expanded
/// player sat (one tab-bar height + spacing above this row) and springs
/// down into the row, narrowing as the 推荐 circle scales/fades in
/// beside it; the expanded tab bar shrinks and fades under it (see
/// `AnyTransition.chromeTabBarMorph`). Expanding plays every piece in
/// reverse — the player rises back over the returning tab bar.
struct CollapsedChromeBar: View {
    var transitionNamespace: Namespace.ID? = nil
    /// Extra work for the 推荐 circle beyond expanding the bar (scroll
    /// the current tab root to its top when already on 推荐）.
    var onHomeTap: (() -> Void)? = nil
    @Environment(\.iosChromeCollapse) private var state

    /// How far the expanded mini player floats above this row.
    static var playerSinkDistance: CGFloat {
        Theme.Layout.FloatingChrome.tabBarHeight + Theme.Layout.FloatingChrome.barSpacing
    }

    var body: some View {
        HStack(spacing: 10) {
            FloatingGlassCircleButton(
                systemImage: "house",
                label: "推荐",
                diameter: 52,
                iconSize: 21
            ) {
                state.expand()
                onHomeTap?()
            }
            .accessibilityHint("恢复完整导航栏")
            .transition(.scale(scale: 0.55).combined(with: .opacity))

            IOSMiniPlayerBar(presentation: .legacyOverlay, transitionNamespace: transitionNamespace)
                .frame(height: Theme.Layout.FloatingChrome.miniPlayerHeight)
                .frame(maxWidth: .infinity)
                .transition(.offset(y: -Self.playerSinkDistance)
                    .combined(with: .opacity))
        }
        .padding(.horizontal, Theme.Layout.FloatingChrome.horizontalMargin)
        .padding(.bottom, Theme.Layout.FloatingChrome.bottomMargin)
    }
}

/// Global collapse trigger: one passive pan recognizer on the window.
///
/// The previous design fed collapse only from each primary scroll view
/// (`ChromeCollapseScrollReporter` / the UIKit probe in
/// `ScenePreservingScrollView`), and on device it never fired on any page:
/// the reporting chain has too many single points of failure (modifier
/// placement, phase gating, probe ancestor walk, pages that do not use
/// `ScenePreservingScrollView` at all — List/Form/plain ScrollView).
/// Observing the drag at window level covers every page and every scroll
/// container uniformly. The recognizer never cancels or delays touches and
/// recognizes simultaneously with everything, so scrolling, tapping,
/// long-press menus, horizontal shelves, swipe actions and the mini
/// player's own horizontal swipe are untouched; only a vertically dominant
/// finger-up drag collapses. The per-scroll-view reporter stays as the
/// scroll-back-to-top restore path.
struct ChromeCollapseGestureInstaller: UIViewRepresentable {
    let state: IOSChromeCollapseState
    /// False while the Safari bottom bar replaces the collapsing chrome.
    var isEnabled = true

    func makeCoordinator() -> Coordinator { Coordinator(state: state) }

    func makeUIView(context: Context) -> Probe {
        let probe = Probe()
        probe.isUserInteractionEnabled = false
        probe.backgroundColor = .clear
        probe.coordinator = context.coordinator
        return probe
    }

    func updateUIView(_ probe: Probe, context: Context) {
        context.coordinator.state = state
        // Re-asserted here so launch, style switches and rotation all
        // land on the right side without an onChange of their own.
        MainActor.assumeIsolated { state.setCollapseEnabled(isEnabled) }
        probe.coordinator = context.coordinator
        probe.installIfNeeded()
    }

    static func dismantleUIView(_ probe: Probe, coordinator: Coordinator) {
        coordinator.uninstall()
    }

    final class Probe: UIView {
        weak var coordinator: Coordinator?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window == nil {
                coordinator?.uninstall()
            } else {
                installIfNeeded()
            }
        }

        func installIfNeeded() {
            guard let window else { return }
            coordinator?.install(on: window)
        }
    }

    // Not @MainActor: UIGestureRecognizerDelegate requirements are
    // nonisolated. Every entry point here runs on the main thread
    // (representable lifecycle, gesture callbacks); state access goes
    // through assumeIsolated.
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var state: IOSChromeCollapseState
        private weak var window: UIWindow?
        private var pan: PassivePanGestureRecognizer?
        private var startPoint: CGPoint = .zero
        private var directionLockedVertical: Bool?
        private var firedCollapse = false
        private var suppressed = false

        init(state: IOSChromeCollapseState) {
            self.state = state
        }

        func install(on window: UIWindow) {
            if self.window === window, pan != nil { return }
            uninstall()
            let pan = PassivePanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
            pan.cancelsTouchesInView = false
            pan.delaysTouchesBegan = false
            pan.delaysTouchesEnded = false
            pan.maximumNumberOfTouches = 1
            pan.delegate = self
            window.addGestureRecognizer(pan)
            self.window = window
            self.pan = pan
            RunLog.info(.library, "chrome collapse global drag observer installed")
        }

        func uninstall() {
            if let pan { window?.removeGestureRecognizer(pan) }
            pan = nil
            window = nil
        }

        // Passive observer: never block, delay or fail another recognizer.
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRequireFailureOf other: UIGestureRecognizer) -> Bool { false }
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool { false }

        @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
            guard let window else { return }
            switch gesture.state {
            case .began:
                startPoint = gesture.location(in: window)
                directionLockedVertical = nil
                firedCollapse = false
                suppressed = false
            case .changed:
                let translation = gesture.translation(in: window)
                if directionLockedVertical == nil,
                   max(abs(translation.x), abs(translation.y)) > 12 {
                    directionLockedVertical = abs(translation.y) > abs(translation.x) * 1.2
                }
                if directionLockedVertical == true, translation.y < -44 {
                    fireCollapseIfAllowed(in: window)
                }
            case .ended:
                let translation = gesture.translation(in: window)
                let velocity = gesture.velocity(in: window)
                if directionLockedVertical == true, translation.y < -24, velocity.y < -700 {
                    fireCollapseIfAllowed(in: window)
                }
                directionLockedVertical = nil
            case .cancelled, .failed:
                directionLockedVertical = nil
            default:
                break
            }
        }

        private func fireCollapseIfAllowed(in window: UIWindow) {
            guard !firedCollapse, !MainActor.assumeIsolated({ state.isCollapsed }),
                  isAllowed(in: window) else { return }
            firedCollapse = true
            RunLog.info(.library, "chrome collapse global drag fired")
            MainActor.assumeIsolated { state.collapseFromGlobalDrag() }
        }

        /// Drags that start on the bottom chrome itself (tab bar, mini
        /// player horizontal swipe, collapsed row) never collapse. Sheets,
        /// full-screen covers (Now Playing) and alerts
        /// own their scrolling; changing the chrome underneath them is
        /// wrong.
        private func isAllowed(in window: UIWindow) -> Bool {
            if suppressed { return false }
            let chromeZone: CGFloat = window.bounds.height < 500 ? 90 : 150
            guard startPoint.y < window.bounds.height - chromeZone else {
                RunLog.info(.library, "chrome collapse drag ignored: started in bottom chrome")
                suppressed = true
                return false
            }
            guard !Self.hasPresentedController(in: window.rootViewController) else {
                RunLog.info(.library, "chrome collapse drag ignored: modal presented")
                suppressed = true
                return false
            }
            return true
        }

        private static func hasPresentedController(in controller: UIViewController?) -> Bool {
            guard let controller else { return false }
            if controller.presentedViewController != nil { return true }
            return controller.children.contains { hasPresentedController(in: $0) }
        }
    }
}

/// Pan recognizer that can neither prevent nor be prevented by any other
/// recognizer, so scroll views, shelves and buttons always win their own
/// touches while this one merely observes.
private final class PassivePanGestureRecognizer: UIPanGestureRecognizer {
    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }
}
#endif
