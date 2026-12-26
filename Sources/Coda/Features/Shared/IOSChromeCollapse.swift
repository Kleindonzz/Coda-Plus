import SwiftUI

#if os(iOS)
/// Unified bottom-chrome collapse state for one iOS window.
///
/// Finger-up scrolling in any primary vertical scroll view collapses the
/// bottom navigation to [推荐 icon][mini player]; tapping 推荐 (or
/// scrolling back to the top) restores the full bar. A page with its own
/// search keeps that field floating at the top while scrolled: the inline
/// field hides and the same search reappears as a liquid-glass capsule
/// pinned above the content, so it never scrolls away and never shows
/// twice. Pages without a search show no capsule.
@MainActor
final class IOSChromeCollapseState: ObservableObject {
    @Published private(set) var isCollapsed = false
    /// The current page's search is pinned at the top because the page is
    /// scrolled. Independent of `isCollapsed`: the field floats as soon as
    /// scrolling starts, before the bottom bar collapses.
    @Published private(set) var isSearchFloating = false
    /// Bumped when registrations change so the top overlay can re-evaluate
    /// which page's search (if any) is currently on screen.
    @Published private(set) var searchRegistrationRevision = 0

    /// One page's search, registered while the page is mounted. The most
    /// recently registered (topmost pushed page) wins.
    struct SearchRegistration {
        let id: UUID
        let placeholder: String
        let text: Binding<String>
        var onSubmit: () -> Void = {}
        /// 取消 in the floating field; page-local filters clear themselves.
        var onCancel: () -> Void = {}
        /// The inline field scrolls with the page, so while scrolled this
        /// search stays floating at the top instead. False for fields
        /// already pinned outside the scroll view (wide-window sidebar
        /// header), which must not duplicate at the top.
        var floatsWhenCollapsed = true
        /// Whether the inline field's page is horizontally on screen.
        /// Custom tab pages stay mounted off to the side; their search
        /// must not float over the visible page. Vertical position is
        /// ignored: a field scrolled above the top is exactly the one
        /// that should float.
        var isOnScreen = true
    }

    private var registrations: [SearchRegistration] = []
    private var upwardAccumulation: CGFloat = 0
    /// The registration the floating capsule is bound to; if the active
    /// search changes underneath it (push, tab switch, page leave), the
    /// capsule clears instead of showing the previous page's search.
    private var floatingSearchID: UUID?

    /// The topmost on-screen page's search, if any.
    var activeSearch: SearchRegistration? {
        registrations.last { $0.isOnScreen }
    }

    /// Search shown in the top floating capsule while scrolled, if the
    /// current page has one that floats.
    var floatingSearch: SearchRegistration? {
        guard isSearchFloating, let active = activeSearch,
              active.floatsWhenCollapsed, active.id == floatingSearchID else { return nil }
        return active
    }

    func registerSearch(_ registration: SearchRegistration) {
        registrations.removeAll { $0.id == registration.id }
        registrations.append(registration)
        searchRegistrationRevision += 1
        reconcileFloatingSearch()
    }

    func unregisterSearch(id: UUID) {
        registrations.removeAll { $0.id == id }
        searchRegistrationRevision += 1
        reconcileFloatingSearch()
    }

    func updateSearchVisibility(id: UUID, isOnScreen: Bool) {
        guard let index = registrations.firstIndex(where: { $0.id == id }),
              registrations[index].isOnScreen != isOnScreen else { return }
        registrations[index].isOnScreen = isOnScreen
        searchRegistrationRevision += 1
        reconcileFloatingSearch()
    }

    private func reconcileFloatingSearch() {
        guard isSearchFloating else { return }
        if activeSearch?.id != floatingSearchID {
            setSearchFloating(false)
        }
    }

    /// Fed by the primary scroll view probe while the finger (or momentum)
    /// is scrolling. `offsetY` is measured from the top resting position.
    func reportScroll(offsetY: CGFloat, deltaY: CGFloat) {
        if offsetY < 24 {
            upwardAccumulation = 0
            setSearchFloating(false)
            setCollapsed(false)
            return
        }
        setSearchFloating(true)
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
        setSearchFloating(false)
        setCollapsed(false)
    }

    /// Global window drag observer entry points (see
    /// `ChromeCollapseGestureInstaller`): a vertical finger-up drag
    /// anywhere in the window floats the current page's search at the top
    /// almost immediately and collapses the bottom bar a little later,
    /// whatever scroll container the page uses.
    func floatSearchFromGlobalDrag() {
        setSearchFloating(true)
    }

    func collapseFromGlobalDrag() {
        upwardAccumulation = 0
        setSearchFloating(true)
        setCollapsed(true)
    }

    private func setSearchFloating(_ floating: Bool) {
        if floating {
            guard let active = activeSearch, active.floatsWhenCollapsed else { return }
            floatingSearchID = active.id
        } else {
            floatingSearchID = nil
        }
        guard isSearchFloating != floating else { return }
        withAnimation(.spring(response: 0.38, dampingFraction: 0.85)) {
            isSearchFloating = floating
        }
    }

    private func setCollapsed(_ collapsed: Bool) {
        guard isCollapsed != collapsed else { return }
        RunLog.info(.library, "chrome collapse -> \(collapsed)")
        withAnimation(.spring(response: 0.38, dampingFraction: 0.85)) {
            isCollapsed = collapsed
        }
    }

    /// 取消 in the floating field: clear the search and restore the full
    /// chrome with the inline field.
    func cancelFloatingSearch() {
        floatingSearch?.onCancel()
        expand()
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

/// The collapsed bottom bar: 推荐 icon and the mini player sunk into
/// the navigation row.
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
        }
        .padding(.horizontal, Theme.Layout.FloatingChrome.horizontalMargin)
        .padding(.bottom, Theme.Layout.FloatingChrome.bottomMargin)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}

/// Liquid-glass search field pinned at the top while the current page
/// is scrolled. Shown only when that page has a search of its own; it
/// does not steal focus, tapping raises the keyboard. `leadingInset`
/// leaves room for chrome that ignores the safe area (the
/// phone-landscape back button).
struct FloatingTopSearchOverlay: View {
    var leadingInset: CGFloat = 0
    @Environment(\.iosChromeCollapse) private var state

    var body: some View {
        ChromeCollapseGate { state in
            if let search = state.floatingSearch {
                FloatingTopSearchField(search: search)
                    .padding(.leading, Theme.Layout.FloatingChrome.horizontalMargin + leadingInset)
                    .padding(.trailing, Theme.Layout.FloatingChrome.horizontalMargin)
                    .padding(.top, 8)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.38, dampingFraction: 0.85), value: state.floatingSearch?.id)
    }
}

private struct FloatingTopSearchField: View {
    let search: IOSChromeCollapseState.SearchRegistration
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
                    focused = false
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
                focused = false
                state.cancelFloatingSearch()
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
        private var firedSearchFloat = false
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
                firedSearchFloat = false
                firedCollapse = false
                suppressed = false
            case .changed:
                let translation = gesture.translation(in: window)
                if directionLockedVertical == nil,
                   max(abs(translation.x), abs(translation.y)) > 12 {
                    directionLockedVertical = abs(translation.y) > abs(translation.x) * 1.2
                }
                if directionLockedVertical == true, translation.y < -20 {
                    fireSearchFloatIfAllowed(in: window)
                }
                if directionLockedVertical == true, translation.y < -44 {
                    fireCollapseIfAllowed(in: window)
                }
            case .ended:
                let translation = gesture.translation(in: window)
                let velocity = gesture.velocity(in: window)
                if directionLockedVertical == true, translation.y < -24, velocity.y < -700 {
                    fireSearchFloatIfAllowed(in: window)
                    fireCollapseIfAllowed(in: window)
                }
                directionLockedVertical = nil
            case .cancelled, .failed:
                directionLockedVertical = nil
            default:
                break
            }
        }

        private func fireSearchFloatIfAllowed(in window: UIWindow) {
            guard !firedSearchFloat, isAllowed(in: window) else { return }
            firedSearchFloat = true
            MainActor.assumeIsolated { state.floatSearchFromGlobalDrag() }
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
