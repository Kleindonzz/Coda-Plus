import SwiftUI

#if os(iOS)
/// Unified bottom-chrome collapse state for one iOS window.
///
/// Finger-up scrolling in any primary vertical scroll view collapses the
/// bottom navigation to [推荐 icon][mini player][magnifier]; the page's own
/// search field shrinks into that magnifier. Tapping 推荐 (or scrolling back
/// to the top) restores the full bar. Tapping the magnifier presents a
/// floating liquid-glass search field at the top, focused, bound to the
/// current page's search (playlist filter etc.) or the global 探索 search.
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
    }

    private var registrations: [SearchRegistration] = []
    private var upwardAccumulation: CGFloat = 0
    /// Set by the window root: switch to the 探索 tab.
    var openGlobalSearch: (() -> Void)?
    private var pendingGlobalSearch = false

    var activeSearch: SearchRegistration? { registrations.last }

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
        searchPresented = false
    }
}

private struct IOSChromeCollapseKey: EnvironmentKey {
    /// Inert fallback for previews/macOS-hosted subtrees; real windows
    /// inject their own instance at the root.
    static let defaultValue = IOSChromeCollapseState()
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
            if state.searchPresented, let search = state.activeSearch {
                FloatingTopSearchField(search: search)
                    .padding(.horizontal, Theme.Layout.FloatingChrome.horizontalMargin)
                    .padding(.top, 8)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .zIndex(3)
            }
        }
        .animation(.spring(response: 0.38, dampingFraction: 0.85), value: state.searchPresented)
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
            DispatchQueue.main.async { focused = true }
        }
    }
}
#endif
