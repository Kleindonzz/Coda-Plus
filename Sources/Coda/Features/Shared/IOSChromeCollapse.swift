import SwiftUI

#if os(iOS)
/// Unified bottom-chrome collapse state for one iOS window.
///
/// Finger-up scrolling in any primary vertical scroll view collapses the
/// bottom navigation to [推荐 icon][mini player][magnifier]. A page with a
/// search field keeps that field floating at the top while scrolled: the
/// inline field hides and the same search reappears as a liquid-glass
/// capsule pinned above the content, so it never scrolls away and never
/// shows twice. Tapping 推荐 (or scrolling back to the top) restores the
/// full bar and the inline field. Tapping the magnifier focuses the
/// floating field (or presents it, on pages without a floating one),
/// bound to the current page's search or the global 探索 search.
@MainActor
final class IOSChromeCollapseState: ObservableObject {
    @Published private(set) var isCollapsed = false
    @Published private(set) var searchPresented = false

    /// One page's search, registered while the page is mounted. The most
    /// recently registered (topmost pushed page) wins.
    struct SearchRegistration {
        let id: UUID
        let placeholder: String
        let text: Binding<String>
        /// The global 探索 search: presenting it first switches to that tab.
        var isGlobal = false
        var onSubmit: () -> Void = {}
        /// 取消 in the floating field; page-local filters clear themselves.
        var onCancel: () -> Void = {}
        /// The inline field scrolls with the page, so while the chrome is
        /// collapsed this search stays floating at the top instead. False
        /// for fields already pinned outside the scroll view (wide-window
        /// sidebar header), which must not duplicate at the top.
        var floatsWhenCollapsed = true
    }

    private var registrations: [SearchRegistration] = []
    private var upwardAccumulation: CGFloat = 0
    /// Set by the window root: switch to the 探索 tab.
    var openGlobalSearch: (() -> Void)?
    private var pendingGlobalSearch = false

    var activeSearch: SearchRegistration? { registrations.last }

    /// Search shown in the top floating capsule: explicitly presented via
    /// the magnifier, or — while scrolled/collapsed — the current page's
    /// own search, which stays floating instead of scrolling away.
    var floatingSearch: SearchRegistration? {
        guard let active = activeSearch else { return nil }
        if searchPresented { return active }
        return isCollapsed && active.floatsWhenCollapsed ? active : nil
    }

    func registerSearch(_ registration: SearchRegistration) {
        registrations.removeAll { $0.id == registration.id }
        registrations.append(registration)
        if registration.isGlobal, pendingGlobalSearch {
            pendingGlobalSearch = false
            // Let the tab switch settle before raising the keyboard.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                self?.searchPresented = true
            }
        }
    }

    func unregisterSearch(id: UUID) {
        registrations.removeAll { $0.id == id }
        if registrations.isEmpty { searchPresented = false }
    }

    /// Fed by the primary scroll view probe while the finger (or momentum)
    /// is scrolling. `offsetY` is measured from the top resting position.
    func reportScroll(offsetY: CGFloat, deltaY: CGFloat) {
        guard !searchPresented else { return }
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
    /// `ChromeCollapseGestureInstaller`): a vertical finger-up drag anywhere
    /// in the window collapses, whatever scroll container the page uses.
    func collapseFromGlobalDrag() {
        guard !searchPresented else { return }
        upwardAccumulation = 0
        setCollapsed(true)
    }

    private func setCollapsed(_ collapsed: Bool) {
        guard isCollapsed != collapsed else { return }
        RunLog.info(.library, "chrome collapse -> \(collapsed)")
        withAnimation(.spring(response: 0.38, dampingFraction: 0.85)) {
            isCollapsed = collapsed
        }
    }

    /// Magnifier tap: page-local search presents in place; global search
    /// switches to 探索 first, then presents once that page registers.
    func requestSearch() {
        if let active = activeSearch, !active.isGlobal {
            searchPresented = true
        } else if activeSearch?.isGlobal == true, openGlobalSearch == nil {
            searchPresented = true
        } else {
            pendingGlobalSearch = true
            openGlobalSearch?()
            // The 探索 page is usually already mounted and registered;
            // present after the switch animation either way.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                guard let self, self.pendingGlobalSearch else { return }
                self.pendingGlobalSearch = false
                if self.activeSearch != nil { self.searchPresented = true }
            }
        }
    }

    func dismissSearch(cancelled: Bool) {
        if cancelled { activeSearch?.onCancel() }
        let wasPresented = searchPresented
        searchPresented = false
        // Cancelling a field that is only floating because the page is
        // scrolled restores the full chrome (and the inline field);
        // otherwise the capsule would stay with no way to dismiss it.
        if cancelled, !wasPresented, isCollapsed { expand() }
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

/// The collapsed bottom bar: 推荐 icon, the mini player sunk into the
/// navigation row, and the search magnifier at the bottom-right.
struct CollapsedChromeBar: View {
    var transitionNamespace: Namespace.ID? = nil
    @Environment(\.iosChromeCollapse) private var state

    var body: some View {
        HStack(spacing: 10) {
            FloatingGlassCircleButton(
                systemImage: "house",
                label: "推荐",
                diameter: 52,
                iconSize: 21
            ) {
                state.expand()
            }
            .accessibilityHint("恢复完整导航栏")

            IOSMiniPlayerBar(presentation: .legacyOverlay, transitionNamespace: transitionNamespace)
                .frame(height: Theme.Layout.FloatingChrome.miniPlayerHeight)
                .frame(maxWidth: .infinity)

            FloatingGlassCircleButton(
                systemImage: "magnifyingglass",
                label: "搜索",
                diameter: 52,
                iconSize: 21
            ) {
                state.requestSearch()
            }
            .accessibilityHint("打开搜索")
        }
        .padding(.horizontal, Theme.Layout.FloatingChrome.horizontalMargin)
        .padding(.bottom, Theme.Layout.FloatingChrome.bottomMargin)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}

/// Floating liquid-glass search field pinned to the top while presented;
/// auto-focuses so the keyboard rises with it.
struct FloatingTopSearchOverlay: View {
    @Environment(\.iosChromeCollapse) private var state

    var body: some View {
        ChromeCollapseGate { state in
            if let search = state.floatingSearch {
                FloatingTopSearchField(search: search, autoFocus: state.searchPresented)
                    .padding(.horizontal, Theme.Layout.FloatingChrome.horizontalMargin)
                    .padding(.top, 8)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .zIndex(3)
            }
        }
        .animation(.spring(response: 0.38, dampingFraction: 0.85), value: state.floatingSearch?.id)
        .animation(.spring(response: 0.38, dampingFraction: 0.85), value: state.isCollapsed)
    }
}

private struct FloatingTopSearchField: View {
    let search: IOSChromeCollapseState.SearchRegistration
    /// True when opened from the magnifier: raise the keyboard. A field
    /// that merely floats while scrolling must not steal focus.
    var autoFocus = false
    @Environment(\.iosChromeCollapse) private var state
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: Theme.Spacing.small) {
            Image(systemName: "magnifyingglass")
                .font(.title3)
                .foregroundStyle(.secondary)
            TextField(search.placeholder, text: search.text)
                .textFieldStyle(.plain)
                .focused($focused)
                .submitLabel(.search)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .onSubmit {
                    search.onSubmit()
                    state.dismissSearch(cancelled: false)
                }
                .accessibilityLabel(search.placeholder)
            if !search.text.wrappedValue.isEmpty {
                Button {
                    search.text.wrappedValue = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                        .frame(width: 36, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清空搜索")
            }
            Button("取消") {
                state.dismissSearch(cancelled: true)
            }
            .buttonStyle(.plain)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .padding(.horizontal, Theme.Spacing.component)
        .frame(height: 52)
        .modifier(FloatingGlassSurface(shape: Capsule(), interactive: true))
        .contentShape(Capsule())
        .aboveHorizontalScroller()
        .onAppear {
            if autoFocus { DispatchQueue.main.async { focused = true } }
        }
        // Magnifier tapped while the field already floats (scrolled page):
        // focus it in place. Dismissing drops the keyboard but, while
        // still scrolled, keeps the capsule floating.
        .onChange(of: state.searchPresented) { presented in
            if presented {
                DispatchQueue.main.async { focused = true }
            } else {
                focused = false
            }
        }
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
        private var fired = false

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
                fired = false
            case .changed:
                let translation = gesture.translation(in: window)
                if directionLockedVertical == nil,
                   max(abs(translation.x), abs(translation.y)) > 12 {
                    directionLockedVertical = abs(translation.y) > abs(translation.x) * 1.2
                }
                if directionLockedVertical == true, translation.y < -44 {
                    fireIfAllowed(in: window)
                }
            case .ended:
                let translation = gesture.translation(in: window)
                let velocity = gesture.velocity(in: window)
                if directionLockedVertical == true, translation.y < -24, velocity.y < -700 {
                    fireIfAllowed(in: window)
                }
                directionLockedVertical = nil
            case .cancelled, .failed:
                directionLockedVertical = nil
            default:
                break
            }
        }

        private func fireIfAllowed(in window: UIWindow) {
            guard !fired, !MainActor.assumeIsolated({ state.isCollapsed }) else { return }
            // Drags that start on the bottom chrome itself (tab bar, mini
            // player horizontal swipe, collapsed row) never collapse.
            let chromeZone: CGFloat = window.bounds.height < 500 ? 90 : 150
            guard startPoint.y < window.bounds.height - chromeZone else {
                RunLog.info(.library, "chrome collapse drag ignored: started in bottom chrome")
                fired = true
                return
            }
            // Sheets, full-screen covers (Now Playing) and alerts own their
            // scrolling; collapsing the bar underneath them is wrong.
            guard !Self.hasPresentedController(in: window.rootViewController) else {
                RunLog.info(.library, "chrome collapse drag ignored: modal presented")
                fired = true
                return
            }
            fired = true
            RunLog.info(.library, "chrome collapse global drag fired")
            MainActor.assumeIsolated { state.collapseFromGlobalDrag() }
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
