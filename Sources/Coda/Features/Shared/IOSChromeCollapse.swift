import SwiftUI

#if os(iOS)
/// Unified bottom-chrome collapse state for one iOS window.
///
/// Finger-up scrolling in any primary vertical scroll view collapses the
/// bottom navigation to [推荐 icon][mini player]; tapping 推荐 (or
/// scrolling back to the top) restores the full bar.
///
/// The search field floats at the top of every page, always: a page with
/// its own search registers it and the capsule binds that search (the
/// inline field hides, so it never shows twice); a page without one gets
/// the global search, whose submit jumps to 探索 and runs the query
/// there. The capsule lives in the root's top safe-area inset, so page
/// content — back button and title included — lays out below it instead
/// of underneath. The player is a full-screen cover above the root, so
/// it never shows the capsule.
@MainActor
final class IOSChromeCollapseState: ObservableObject {
    @Published private(set) var isCollapsed = false
    /// The tab currently shown, fed by the window roots. Registrations
    /// from other (still mounted) tabs never float over this one.
    @Published var currentTab: IOSTab = .home
    /// Global search text, for pages without a search of their own.
    @Published var globalSearchText = ""
    /// A global query waiting for 探索's `SearchView` to run it.
    @Published private(set) var pendingGlobalQuery: PendingGlobalQuery?

    struct PendingGlobalQuery: Equatable {
        let id = UUID()
        let query: String
    }

    /// Set by the active window root: switch to 探索, then deliver the
    /// query through `pendingGlobalQuery`.
    var openGlobalSearch: ((String) -> Void)?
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
        /// The tab this search belongs to, when known.
        var tab: IOSTab?
        /// Whether the inline field's page is horizontally on screen.
        /// Custom tab pages stay mounted off to the side; their search
        /// must not float over the visible page. Vertical position is
        /// ignored: a field scrolled above the top is exactly the one
        /// that should float.
        var isOnScreen = true
    }

    private var registrations: [SearchRegistration] = []
    private var upwardAccumulation: CGFloat = 0

    /// The topmost on-screen page's search in the current tab, if any.
    var activeSearch: SearchRegistration? {
        registrations.last { $0.isOnScreen && ($0.tab == nil || $0.tab == currentTab) }
    }

    /// Search shown in the always-on top capsule: the current page's own
    /// search when it has one, otherwise the global search.
    var floatingSearch: SearchRegistration {
        if let active = activeSearch { return active }
        return SearchRegistration(
            id: Self.globalSearchID,
            placeholder: String(localized: "搜索歌曲、歌手、专辑、歌单"),
            text: Binding(get: { [weak self] in self?.globalSearchText ?? "" },
                          set: { [weak self] in self?.globalSearchText = $0 }),
            onSubmit: { [weak self] in self?.submitGlobalSearch() },
            onCancel: { [weak self] in self?.globalSearchText = "" })
    }

    private static let globalSearchID = UUID()

    func submitGlobalSearch() {
        let query = globalSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return }
        openGlobalSearch?(query)
    }

    /// 探索's root calls this once it is showing, so the pending query
    /// runs there exactly once.
    func deliverGlobalQuery(_ query: String) {
        pendingGlobalQuery = PendingGlobalQuery(query: query)
    }

    func consumePendingGlobalQuery() {
        pendingGlobalQuery = nil
    }

    func registerSearch(_ registration: SearchRegistration) {
        registrations.removeAll { $0.id == registration.id }
        registrations.append(registration)
        searchRegistrationRevision += 1
    }

    func unregisterSearch(id: UUID) {
        registrations.removeAll { $0.id == id }
        searchRegistrationRevision += 1
    }

    func updateSearchVisibility(id: UUID, isOnScreen: Bool) {
        guard let index = registrations.firstIndex(where: { $0.id == id }),
              registrations[index].isOnScreen != isOnScreen else { return }
        registrations[index].isOnScreen = isOnScreen
        searchRegistrationRevision += 1
    }

    /// Fed by the primary scroll view probe while the finger (or momentum)
    /// is scrolling. `offsetY` is measured from the top resting position.
    func reportScroll(offsetY: CGFloat, deltaY: CGFloat) {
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

    /// 取消 in the floating field: clear the search. The capsule itself
    /// always stays.
    func cancelFloatingSearch() {
        floatingSearch.onCancel()
    }
}

private struct IOSChromeCollapseKey: EnvironmentKey {
    /// Inert fallback for previews/macOS-hosted subtrees; real windows
    /// inject their own instance at the root.
    static let defaultValue: IOSChromeCollapseState = MainActor.assumeIsolated { IOSChromeCollapseState() }
}

private struct IOSCurrentTabKey: EnvironmentKey {
    static let defaultValue: IOSTab? = nil
}

extension EnvironmentValues {
    /// The tab a page belongs to, injected by each tab stack so its
    /// search registration can be told apart from other tabs' pages.
    var iosCurrentTab: IOSTab? {
        get { self[IOSCurrentTabKey.self] }
        set { self[IOSCurrentTabKey.self] = newValue }
    }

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

/// Always-on liquid-glass search field at the top of every page. The
/// root places it in the top safe-area inset, so back buttons and titles
/// lay out below it. It does not steal focus; tapping raises the
/// keyboard. `leadingInset` leaves room for chrome that ignores the
/// safe area (the phone-landscape back button).
struct FloatingTopSearchOverlay: View {
    var leadingInset: CGFloat = 0
    @Environment(\.iosChromeCollapse) private var state

    var body: some View {
        ChromeCollapseGate { state in
            FloatingTopSearchField(search: state.floatingSearch)
                .padding(.leading, Theme.Layout.FloatingChrome.horizontalMargin + leadingInset)
                .padding(.trailing, Theme.Layout.FloatingChrome.horizontalMargin)
                .padding(.top, 8)
                .padding(.bottom, 4)
        }
        .animation(.spring(response: 0.38, dampingFraction: 0.85), value: state.floatingSearch.id)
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
        private var fired = false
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
                fired = false
                suppressed = false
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
            guard !fired, !MainActor.assumeIsolated({ state.isCollapsed }),
                  isAllowed(in: window) else { return }
            fired = true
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
