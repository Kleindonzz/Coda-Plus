import QuartzCore
import SwiftUI

enum IOSTab: Hashable {
    case home, search, library
}

extension IOSTab {
    /// Bottom navigation order shared by iPhone and compact windows.
    static let barItems: [GlassTabBar.Item] = [
        .init(tab: .home, title: "推荐", icon: "house"),
        .init(tab: .search, title: "探索", icon: "safari"),
        .init(tab: .library, title: "音乐库", icon: NavigationSymbol.library),
    ]
}

#if os(iOS)
/// Re-tapping the current bottom tab （推荐 / 音乐库）: first tap scrolls
/// the tab root back to the top, a tap while already at the top refreshes
/// it. The root pages register their primary scroll view (through
/// `ScenePreservingScrollView(tabRoot:)`) and their forced-refresh action
/// (through `tabRootRefresh`) here; every bottom-bar form — Safari
/// circles, the glass tab bar, the iOS 26 native bar, the landscape
/// capsules and the collapsed 推荐 circle — funnels its re-tap into
/// `handleReselect` so the behavior is the same in all of them.
@MainActor
final class TabRootScrollRegistry {
    static let shared = TabRootScrollRegistry()

    private final class WeakScrollView {
        weak var value: UIScrollView?
        init(_ value: UIScrollView) { self.value = value }
    }

    private var scrollViews: [IOSTab: WeakScrollView] = [:]
    private var refreshActions: [IOSTab: (token: UUID, action: () async -> Void)] = [:]
    private var refreshingTabs: Set<IOSTab> = []

    func register(tab: IOSTab, scrollView: UIScrollView) {
        scrollViews[tab] = WeakScrollView(scrollView)
    }

    func unregister(tab: IOSTab, scrollView: UIScrollView) {
        if scrollViews[tab]?.value === scrollView { scrollViews[tab] = nil }
    }

    func setRefresh(tab: IOSTab, token: UUID, action: (() async -> Void)?) {
        if let action {
            refreshActions[tab] = (token, action)
        } else if refreshActions[tab]?.token == token {
            refreshActions[tab] = nil
        }
    }

    /// Whether the tab root rests at its top. Nil when no scroll view is
    /// registered (page not mounted), so callers can fall back.
    func isAtTop(tab: IOSTab) -> Bool? {
        guard let scroll = scrollViews[tab]?.value, scroll.window != nil else { return nil }
        return scroll.contentOffset.y + scroll.adjustedContentInset.top <= 1
    }

    @discardableResult
    func scrollToTop(tab: IOSTab) -> Bool {
        guard let scroll = scrollViews[tab]?.value, scroll.window != nil else { return false }
        let top = CGPoint(x: scroll.contentOffset.x, y: -scroll.adjustedContentInset.top)
        guard scroll.contentOffset != top else { return true }
        scroll.setContentOffset(top, animated: !UIAccessibility.isReduceMotionEnabled)
        return true
    }

    /// Pull-to-refresh feedback for a refresh re-tap, matching a manual
    /// pull: the page slides down past the top and stays there with the
    /// refresh indicator spinning while the refresh runs, then springs
    /// back only once the refresh has finished — not after a fixed delay.
    private func performRefresh(tab: IOSTab, action: @escaping () async -> Void) async {
        guard !refreshingTabs.contains(tab) else { return }
        refreshingTabs.insert(tab)
        defer { refreshingTabs.remove(tab) }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()

        guard let scroll = scrollViews[tab]?.value, scroll.window != nil,
              !scroll.isTracking, !scroll.isDragging else {
            await action()
            return
        }
        let reduceMotion = UIAccessibility.isReduceMotionEnabled
        let top = CGPoint(x: scroll.contentOffset.x, y: -scroll.adjustedContentInset.top)
        let pulled = CGPoint(x: top.x, y: top.y - 64)

        // The pages' `.refreshable` already installs a refresh control;
        // spin that one so the indicator matches a manual pull. Programmatic
        // `beginRefreshing` does not fire the refresh action itself.
        let indicator: UIRefreshControl
        if let existing = scroll.refreshControl {
            indicator = existing
        } else {
            indicator = UIRefreshControl()
            scroll.refreshControl = indicator
        }
        indicator.beginRefreshing()

        // Slide down and hold. The refresh runs concurrently; the bounce
        // back waits for both the slide and the refresh to finish, so a
        // fast refresh still reads as a pull and a slow one holds the
        // page down with the indicator until it completes.
        async let slide: Void = withCheckedContinuation { continuation in
            if reduceMotion {
                scroll.contentOffset = pulled
                continuation.resume()
            } else {
                UIView.animate(
                    withDuration: 0.28, delay: 0,
                    options: [.curveEaseOut, .allowUserInteraction]
                ) {
                    scroll.contentOffset = pulled
                } completion: { _ in
                    continuation.resume()
                }
            }
        }
        // Safety cap: a hung refresh must not leave the page pulled down
        // forever; after this the page returns while work continues.
        let workTask = Task { @MainActor in await action() }
        async let work: Void = withTaskGroup(of: Void.self) { group in
            group.addTask { await workTask.value }
            group.addTask { try? await Task.sleep(nanoseconds: 20_000_000_000) }
            await group.next()
            group.cancelAll()
        }
        await slide
        await work

        indicator.endRefreshing()
        // Only spring back if the page is still held near the pulled
        // position; if the user grabbed it and scrolled away meanwhile,
        // leave their scroll position alone.
        guard scroll.window != nil, !scroll.isTracking, !scroll.isDragging,
              scroll.contentOffset.y <= top.y + 1 else { return }
        if reduceMotion {
            scroll.contentOffset = top
        } else {
            UIView.animate(
                withDuration: 0.55, delay: 0,
                usingSpringWithDamping: 0.72, initialSpringVelocity: 0.4,
                options: [.allowUserInteraction]
            ) {
                scroll.contentOffset = top
            }
        }
    }

    /// The shared re-tap behavior. A pushed page pops to the root first
    /// (the long-standing tab re-tap); at the root, scroll to the top,
    /// or refresh when already there. 探索 has no refresh: its top
    /// 探索 capsule and a bottom re-tap both just scroll to the top.
    func handleReselect(tab: IOSTab, pathIsEmpty: Bool, popToRoot: () -> Void) {
        guard pathIsEmpty else { return popToRoot() }
        if isAtTop(tab: tab) == false {
            scrollToTop(tab: tab)
        } else if tab != .search, let refresh = refreshActions[tab] {
            let action = refresh.action
            Task { @MainActor in await performRefresh(tab: tab, action: action) }
        } else {
            scrollToTop(tab: tab)
        }
    }
}

private struct TabRootRefreshModifier: ViewModifier {
    let tab: IOSTab
    let action: () async -> Void
    @State private var token = UUID()

    func body(content: Content) -> some View {
        content
            .onAppear { TabRootScrollRegistry.shared.setRefresh(tab: tab, token: token, action: action) }
            .onDisappear { TabRootScrollRegistry.shared.setRefresh(tab: tab, token: token, action: nil) }
    }
}

extension View {
    /// Registers this tab root's forced refresh for a bottom-bar re-tap
    /// while already at the top (see `TabRootScrollRegistry`).
    func tabRootRefresh(_ tab: IOSTab, action: @escaping () async -> Void) -> some View {
        modifier(TabRootRefreshModifier(tab: tab, action: action))
    }
}
#endif

private struct CompactWindowLayoutKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var compactWindowLayout: Bool {
        get { self[CompactWindowLayoutKey.self] }
        set { self[CompactWindowLayoutKey.self] = newValue }
    }
}

/// The phone presentation is shared by iPhone and every compact app window.
struct PhonePageLayout: DynamicProperty {
    var contentInset: CGFloat { isEnabled ? Theme.Spacing.phonePage : Theme.Layout.contentInset }
    @Environment(\.compactWindowLayout) private var compactWindowLayout
    var isEnabled: Bool {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .phone || compactWindowLayout
        #else
        compactWindowLayout
        #endif
    }
}

enum WindowLayout {
    static let compactWidth: CGFloat = 760
    /// Hysteresis band around `compactWidth` to prevent rapid layout flipping during window drag.
    static let compactHysteresis: CGFloat = 16
    /// Width at which the center player capsule expands to full desktop/iPad controls.
    static let expandedChromeWidth: CGFloat = 1080
    /// Maximum width of the floating three-segment landscape bar on very wide screens.
    static let landscapeBarMaxWidth: CGFloat = 1360
    #if os(macOS)
    // Playback needs more room for two columns than browsing with a sidebar.
    static let singleColumnPlayerWidth: CGFloat = 1180
    #endif
    static let minimumWidth: CGFloat = 360

    static func resolveCompact(width: CGFloat, current: Bool) -> Bool {
        guard width > 0 else { return current }
        if current {
            return width < compactWidth + compactHysteresis
        } else {
            return width < compactWidth - compactHysteresis
        }
    }
}


/// The navigation capsule stays fully expanded; every tab, search included,
/// is a regular item in it.
struct GlassTabBar: View {
    struct Item: Identifiable {
        let tab: IOSTab
        let title: LocalizedStringKey
        let icon: String
        var id: IOSTab { tab }
    }

    let items: [Item]
    @Binding var selection: IOSTab
    var onReselect: (IOSTab) -> Void = { _ in }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Finger x (in content space) while actively dragging the pill; nil at rest.
    @State private var dragX: CGFloat?
    @State private var isDragging = false

    private let innerInset: CGFloat = 4
    private let contentHeight: CGFloat = 56
    private var settle: Animation {
        reduceMotion ? .easeOut(duration: 0.15) : .spring(response: 0.35, dampingFraction: 0.82)
    }

    var body: some View {
        GeometryReader { geo in
            let count = max(items.count, 1)
            let cellW = max(geo.size.width, 1) / CGFloat(count)
            let selectedIndex = items.firstIndex { $0.tab == selection } ?? 0
            let restX = cellW * (CGFloat(selectedIndex) + 0.5)
            let pillX = isDragging
                ? min(max(dragX ?? restX, cellW / 2), geo.size.width - cellW / 2)
                : restX

            ZStack(alignment: .leading) {
                selectionPill
                    .frame(width: cellW - 8, height: contentHeight)
                    .position(x: pillX, y: geo.size.height / 2)

                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    Button {
                        if selection == item.tab { onReselect(item.tab) }
                        else { withAnimation(settle) { selection = item.tab } }
                    } label: {
                        itemLabel(item)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selection == item.tab ? .isSelected : [])
                    .frame(width: cellW, height: contentHeight)
                    .position(x: cellW * (CGFloat(index) + 0.5), y: contentHeight / 2)
                }
            }
            .contentShape(Rectangle())
            .simultaneousGesture(dragGesture(cellW: cellW, count: count))
        }
        .frame(height: contentHeight)
        .padding(innerInset)
        .blocksTouchPassThrough(in: Capsule())
        .modifier(LegacyTabSurface())
    }

    private func itemLabel(_ item: GlassTabBar.Item) -> some View {
        TabBarItemLabel(title: Text(item.title), icon: item.icon, isSelected: selection == item.tab)
    }

    private var selectionPill: some View { TabSelectionPill() }

    private func index(for x: CGFloat, cellW: CGFloat, count: Int) -> Int {
        min(max(Int(x / cellW), 0), count - 1)
    }

    private func dragGesture(cellW: CGFloat, count: Int) -> some Gesture {
        DragGesture(minimumDistance: 8)
            .onChanged { value in
                // Wait for a clear horizontal intent before "lifting" the pill,
                // so a plain tap slides rather than teleporting to the finger.
                guard abs(value.translation.width) > abs(value.translation.height), !items.isEmpty else { return }
                if !isDragging && abs(value.translation.width) < 8 { return }
                isDragging = true
                dragX = value.location.x
                let tab = items[index(for: value.location.x, cellW: cellW, count: count)].tab
                if tab != selection { selection = tab }   // live switch, pill tracks finger
            }
            .onEnded { value in
                guard isDragging, !items.isEmpty else { return }
                let tab = items[index(for: value.location.x, cellW: cellW, count: count)].tab
                withAnimation(settle) { selection = tab; dragX = nil; isDragging = false }
            }
    }
}

/// Bottom-chrome collapse morph pieces, shared by every chrome form and
/// driven by `IOSChromeCollapseState.morphAnimation`
/// (spring response 0.45, damping 0.85). The tab bar does not slide off
/// or hard-cut: it shrinks toward its bottom edge and fades while the
/// mini player sinks past it into the navigation row, and the reverse
/// plays on expand.
extension AnyTransition {
    /// Expanded tab bar leaving / returning under the sinking player.
    static var chromeTabBarMorph: AnyTransition {
        .scale(scale: 0.88, anchor: .bottom)
            .combined(with: .offset(y: 14))
            .combined(with: .opacity)
    }

    /// Expanded mini player sinking into the collapsed row (and rising
    /// back out of it on expand): it travels the tab-bar height it used
    /// to float above, cross-fading with the collapsed row's player,
    /// which enters from this same spot.
    static var chromePlayerSink: AnyTransition {
        .offset(y: Theme.Layout.FloatingChrome.tabBarHeight
                + Theme.Layout.FloatingChrome.barSpacing)
            .combined(with: .opacity)
    }

    /// Landscape shortcut capsule collapsing into / out of the row.
    static func chromeCapsuleMorph(anchor: UnitPoint) -> AnyTransition {
        .scale(scale: 0.7, anchor: anchor).combined(with: .opacity)
    }
}

/// One tab bar item: icon over title, tinted when selected.
struct TabBarItemLabel: View {
    struct Metrics {
        var iconSize: CGFloat = 23
        var libraryIconSize: CGFloat = 26
        var titleSize: CGFloat = 10
        var spacing: CGFloat = 3

        static let regular = Metrics()
    }

    /// Nil shows the icon alone; give the item an accessibility label then.
    let title: Text?
    let icon: String
    let isSelected: Bool
    var metrics: Metrics = .regular

    var body: some View {
        VStack(spacing: metrics.spacing) {
            Group {
                if icon == NavigationSymbol.library {
                    LibraryStackIcon().frame(width: metrics.libraryIconSize, height: metrics.libraryIconSize)
                } else {
                    Image(systemName: icon)
                        .font(.system(size: metrics.iconSize, weight: .semibold))
                        .symbolVariant(.fill)
                }
            }
            if let title {
                title
                    .font(.system(size: metrics.titleSize, weight: .semibold))
                    .lineLimit(1)
            }
        }
        .foregroundStyle(isSelected
                         ? AnyShapeStyle(Theme.accent)
                         : AnyShapeStyle(Color.primary.opacity(0.8)))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
    }
}

/// The sliding indicator — a bar-height capsule with Telegram's faint tint.
struct TabSelectionPill: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Capsule(style: .continuous)
            .fill(colorScheme == .dark
                  ? Color.white.opacity(0.10)
                  : Color.black.opacity(0.075))
    }
}

/// Shared floating glass material for the tab capsule.
struct LegacyTabSurface: ViewModifier {
    func body(content: Content) -> some View {
        content.modifier(FloatingGlassSurface(shape: Capsule(), interactive: true))
    }
}

#if os(iOS)
/// Long-press menu for the iOS player capsule, presented by
/// `PlayerCapsuleMenuPresentation` at the window root instead of the
/// system context menu: the system preview lifts and repositions the
/// capsule to make room for its menu, while here the capsule stays
/// exactly where it is, scaled up around its own center, with a frosted
/// layer under both it and the popup. One shared presenter, like
/// `AddToPlaylistPresenter`, so every capsule form presents the same way.
/// Animation curves matched to the system context menu (track rows):
/// a soft spring grows the preview in place while holding, the menu
/// springs out from the preview's edge over a fading frost, and
/// dismissal reverses slightly faster with almost no bounce.
enum PlayerCapsuleMenuAnimation {
    /// Stage-one preparatory growth, like the system preview lift.
    static let press = Animation.spring(response: 0.4, dampingFraction: 0.86)
    /// Menu + frost + replica presentation.
    static let present = Animation.spring(response: 0.38, dampingFraction: 0.86)
    /// Dismissal settles back into the capsule.
    static let dismiss = Animation.spring(response: 0.3, dampingFraction: 0.92)
}

@MainActor
final class PlayerCapsuleMenuPresenter: ObservableObject {
    static let shared = PlayerCapsuleMenuPresenter()

    struct Item: Identifiable {
        let id = UUID()
        let track: Track
        /// The capsule's frame in global coordinates at long-press time;
        /// the replica is drawn over it, center unmoved.
        let sourceFrame: CGRect
        /// Builds the capsule replica (mini player or adaptive capsule)
        /// without its zoom source; hit testing is disabled on it.
        let replica: () -> AnyView
        /// Whether the replica draws its own glass; accessory forms rely
        /// on the system tab bar's, so the overlay adds a material.
        let replicaDrawsBackground: Bool
    }

    @Published var item: Item?

    func present(track: Track, sourceFrame: CGRect,
                 replicaDrawsBackground: Bool,
                 replica: @escaping () -> AnyView) {
        withAnimation(PlayerCapsuleMenuAnimation.present) {
            item = Item(track: track, sourceFrame: sourceFrame,
                        replica: replica,
                        replicaDrawsBackground: replicaDrawsBackground)
        }
    }

    func dismiss() {
        guard item != nil else { return }
        withAnimation(PlayerCapsuleMenuAnimation.dismiss) {
            item = nil
        }
    }
}

/// Mounted once on the iOS window root; draws the frost, the scaled
/// capsule replica and the popup above every page (below modal covers).
struct PlayerCapsuleMenuPresentation: ViewModifier {
    @ObservedObject private var presenter = PlayerCapsuleMenuPresenter.shared
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content
            .overlay {
                if let item = presenter.item {
                    PlayerCapsuleMenuOverlay(item: item) { presenter.dismiss() }
                        .transition(.opacity)
                }
            }
            .onChange(of: scenePhase) { phase in
                if phase != .active { presenter.dismiss() }
            }
    }
}

private struct PlayerCapsuleMenuOverlay: View {
    let item: PlayerCapsuleMenuPresenter.Item
    let dismiss: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    /// Measured menu height, so the popup hugs its rows instead of
    /// stretching between the spacers; capped by the room above the
    /// capsule, beyond which the rows scroll.
    @State private var popupContentHeight: CGFloat = 0

    var body: some View {
        GeometryReader { geo in
            let origin = geo.frame(in: .global).origin
            let source = item.sourceFrame.offsetBy(dx: -origin.x, dy: -origin.y)
            let popupWidth = min(300, geo.size.width - 32)
            // Keep the popup on screen horizontally; its bottom sits just
            // above the scaled capsule, which itself does not move.
            let popupCenterX = min(max(source.midX, popupWidth / 2 + 16),
                                   geo.size.width - popupWidth / 2 - 16)
            let scaledTop = source.midY - source.height * 1.05 / 2
            let bottomGap = max(geo.size.height - (scaledTop - 12), 0)

            ZStack {
                backdrop

                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    popup(width: popupWidth, maxHeight: max(240, scaledTop - 28))
                        .offset(x: popupCenterX - geo.size.width / 2)
                    Spacer().frame(height: bottomGap)
                }

                capsuleReplica(source: source)
            }
            .frame(width: geo.size.width, height: geo.size.height)
            // Rotation / resize invalidates the captured capsule frame.
            .onChange(of: geo.size) { _ in dismiss() }
        }
        .ignoresSafeArea()
    }

    /// Frosted layer under capsule and popup alike; tapping it closes.
    private var backdrop: some View {
        Group {
            if reduceTransparency {
                Color(.systemBackground).opacity(0.94)
            } else {
                ZStack {
                    // Light frost only: keep the page behind clearly
                    // readable, just slightly blurred.
                    Rectangle().fill(.ultraThinMaterial).opacity(0.4)
                    Color.black.opacity(0.02)
                }
            }
        }
        .ignoresSafeArea()
        .contentShape(Rectangle())
        .onTapGesture { dismiss() }
        .accessibilityLabel("关闭菜单")
        .accessibilityAddTraits(.isButton)
        .transition(.opacity)
    }

    /// The capsule again, sharp above the frost, scaled 1.05 around its
    /// own center and not shifted up. The entry/exit transition scales
    /// by 1/1.05 so it grows from, and settles back to, the real
    /// capsule's size in place.
    private func capsuleReplica(source: CGRect) -> some View {
        item.replica()
            .frame(width: source.width, height: source.height)
            .background {
                if !item.replicaDrawsBackground {
                    Capsule().fill(.regularMaterial)
                }
            }
            .scaleEffect(reduceMotion ? 1 : 1.05)
            .position(x: source.midX, y: source.midY)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            // Insertion scales from the stage-one size (1.04) to the
            // presented size (1.05), continuing the press growth like
            // the system preview; removal scales back down into the
            // real capsule.
            .transition(reduceMotion
                        ? .opacity
                        : .asymmetric(
                            insertion: .scale(scale: 1.04 / 1.05),
                            removal: .scale(scale: 1 / 1.05)
                                .combined(with: .opacity)))
    }

    private func popup(width: CGFloat, maxHeight: CGFloat) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                NowPlayingTrackMoreMenuContents(
                    track: item.track,
                    usesPortraitStyle: false,
                    onMenuAction: dismiss,
                    usesCustomPopupStyle: true
                )
            }
            .padding(.vertical, 6)
            .background {
                GeometryReader { proxy in
                    Color.clear.preference(key: PlayerCapsulePopupHeightKey.self,
                                           value: proxy.size.height)
                }
            }
        }
        .onPreferenceChange(PlayerCapsulePopupHeightKey.self) {
            popupContentHeight = $0
        }
        .frame(width: width,
               height: min(popupContentHeight > 0 ? popupContentHeight : 380,
                           maxHeight))
        .buttonStyle(PlayerCapsuleMenuRowStyle())
        .labelStyle(PlayerCapsuleMenuLabelStyle())
        .font(.system(size: 17))
        .foregroundStyle(.primary)
        .tint(Theme.accent)
        .modifier(FloatingGlassSurface(
            shape: RoundedRectangle(cornerRadius: 28, style: .continuous)))
        .contentShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
        // Taps on the popup's empty areas must not fall to the backdrop.
        .onTapGesture {}
        // Grows out of the capsule's top edge, like the system menu
        // springing from its preview; removal shrinks back toward it.
        .transition(reduceMotion
                    ? .opacity
                    : .asymmetric(
                        insertion: .scale(scale: 0.9, anchor: .bottom)
                            .combined(with: .opacity),
                        removal: .scale(scale: 0.96, anchor: .bottom)
                            .combined(with: .opacity)))
    }
}

/// Full-width menu row, like the system menu's: 52pt tall, pressed state
/// shaded, disabled rows dimmed.
private struct PlayerCapsuleMenuRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Row(configuration: configuration)
    }

    private struct Row: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20)
                .frame(minHeight: 52)
                .contentShape(Rectangle())
                .background(configuration.isPressed
                            ? Color.primary.opacity(0.08) : Color.clear)
                .opacity(isEnabled ? 1 : 0.4)
        }
    }
}

/// Accent icon column + primary title, matching the system menu rows.
private struct PlayerCapsuleMenuLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 14) {
            configuration.icon
                .font(.system(size: 19))
                .frame(width: 24)
                .foregroundStyle(Theme.accent)
            configuration.title
                .foregroundStyle(.primary)
                .lineLimit(1)
        }
    }
}

private struct PlayerCapsulePopupHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}


/// Two-stage press for the player capsule. Stage one, from touch-down:
/// the capsule grows around its own center (preparatory state, no menu,
/// no frost). Holding for 0.5s — the same system long-press duration as
/// a track row's context menu, which sets no custom duration — is stage
/// two: `onPresent` opens the menu popup over frost. Releasing during
/// stage one retracts the capsule and presents nothing; a deliberate
/// hold released early also swallows
/// the tap underneath, while a quick tap stays a tap. Moving past the
/// threshold hands the touch to the swipe-to-skip drag and retracts.
struct CapsuleTwoStagePressModifier: ViewModifier {
    @Binding var suppressTap: Bool
    /// Mirrors stage one so a capsule whose press area is only part of
    /// it (the adaptive bar's center) can scale as a whole.
    @Binding var isPressing: Bool
    /// Whether this modifier scales the view it is attached to.
    var appliesScale = true
    let onPresent: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var presentedForTouch = false
    @State private var cancelledByMovement = false
    @State private var pressStart: Date?
    @State private var presentTask: Task<Void, Never>?
    @State private var suppressGeneration = 0

    func body(content: Content) -> some View {
        content
            .scaleEffect(appliesScale && isPressing && !reduceMotion ? 1.04 : 1)
            .animation(PlayerCapsuleMenuAnimation.press, value: isPressing)
            .simultaneousGesture(pressGesture)
    }

    private var pressGesture: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                if pressStart == nil {
                    // Stage one: grow in place right away, with a light
                    // haptic tick. Stage two's firmer impact fires when
                    // the menu presents (presentCapsuleMenu), matching
                    // the system context menu's long-press feedback.
                    UIImpactFeedbackGenerator(style: .light)
                        .impactOccurred(intensity: 0.6)
                    pressStart = value.time
                    cancelledByMovement = false
                    presentedForTouch = false
                    isPressing = true
                    presentTask?.cancel()
                    presentTask = Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 500_000_000)
                        guard !Task.isCancelled, pressStart != nil,
                              !cancelledByMovement, !presentedForTouch
                        else { return }
                        // Stage two: menu popup + frost.
                        presentedForTouch = true
                        suppressTap = true
                        onPresent()
                    }
                }
                if !presentedForTouch, !cancelledByMovement,
                   hypot(value.translation.width,
                         value.translation.height) > 12 {
                    cancelledByMovement = true
                    presentTask?.cancel()
                    isPressing = false
                }
            }
            .onEnded { value in
                presentTask?.cancel()
                presentTask = nil
                let held = pressStart.map { value.time.timeIntervalSince($0) } ?? 0
                let wasPresented = presentedForTouch
                pressStart = nil
                presentedForTouch = false
                cancelledByMovement = false
                isPressing = false
                // Quick tap stays a tap; releasing a deliberate stage-one
                // hold (or the touch that opened the menu) must not also
                // fire the button underneath.
                if wasPresented || held >= 0.25 {
                    suppressTap = true
                    suppressGeneration += 1
                    let generation = suppressGeneration
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 300_000_000)
                        if suppressGeneration == generation {
                            suppressTap = false
                        }
                    }
                }
            }
    }
}

/// Reports the capsule's global frame for the long-press popup replica.
struct PlayerCapsuleFrameKey: PreferenceKey {
    static let defaultValue = CGRect.zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let next = nextValue()
        if next != .zero { value = next }
    }
}
#endif

/// Renders mini-player content inside either a system-owned tab accessory or
/// the material-backed compatibility overlay used before iOS 26.
///
/// Do not add a background for `bottomAccessory` or `inlineAccessory`: the
/// tab view owns their Liquid Glass surface and adding another material creates
/// a visibly nested card.
struct IOSMiniPlayerBar: View {
    enum Presentation {
        case bottomAccessory
        case inlineAccessory
        case legacyOverlay
        case compactOverlay
        /// The Safari bottom bar's center capsule: cover, title, artist and
        /// a compact play-pause / next cluster (no previous button; the
        /// horizontal swipe still skips both ways), 探索 the swipe up
        /// (`onSwipeUp`), the player page a tap.
        case safariCapsule

        var isInline: Bool { self == .inlineAccessory || self == .compactOverlay }
        var drawsBackground: Bool {
            self == .legacyOverlay || self == .compactOverlay || self == .safariCapsule
        }
        var showsSkipButtons: Bool { !isInline }
        /// Safari capsule drops the previous button; play/next sit left
        /// of the capsule's trailing edge with clear space after them.
        var showsPreviousButton: Bool { showsSkipButtons && self != .safariCapsule }
    }

    @EnvironmentObject private var player: PlayerService
    /// Set by the swipe-to-skip drag so its release does not also tap
    /// through to the player page (see TrackSwipeBarModifier).
    @State private var suppressBarTap = false
    /// Generation guard for clearing `suppressBarTap` after a swipe up,
    /// as in TrackSwipeBarModifier.
    @State private var suppressGeneration = 0
    #if os(iOS)
    /// Global frame of the capsule surface, for the long-press popup's
    /// in-place scaled replica.
    @State private var capsuleFrame = CGRect.zero
    /// Stage one of the two-stage press: capsule grown in place.
    @State private var capsulePressing = false
    #endif
    let presentation: Presentation
    /// Safari capsule only: a swipe up on the capsule opens 探索.
    var onSwipeUp: (() -> Void)? = nil
    /// Marks the bar as the Now Playing zoom source (bars that draw their own glass).
    var transitionNamespace: Namespace.ID? = nil
    /// Type and control color; nil follows the surrounding color scheme.
    var ink: Color? = nil

    var body: some View {
        #if os(iOS)
        if onSwipeUp != nil {
            // Safari capsule: swipe up opens 探索. Vertically dominant
            // only, so a diagonal swipe-to-skip stays a skip, and the
            // tap under the same touch is suppressed on release.
            playerBarSurface
                .simultaneousGesture(swipeUpGesture)
                .accessibilityAction(named: "探索") { onSwipeUp?() }
        } else {
            // Tap only: no swipe-up-to-expand, so a diagonal swipe-to-skip
            // can never be read as an expand and open the player page.
            playerBarSurface
        }
        #else
        playerBarSurface
            .simultaneousGesture(expandGesture)
        #endif
    }

    private var playerBarSurface: some View {
        Group {
            if presentation.drawsBackground {
                // The zoom source wraps the glass, so the surface travels with the content. Keep
                // this out of a GlassEffectContainer: that lifts the glass into the container's
                // own views, and the zoom then flies a bare bar on an opaque white backing.
                content
                    .blocksTouchPassThrough(in: Capsule())
                    .modifier(FloatingGlassSurface(shape: Capsule(), interactive: true, isZoomSource: transitionNamespace != nil))
                    .modifier(MiniPlayerZoomSource(namespace: transitionNamespace))
            } else {
                content
            }
        }
        #if os(iOS)
        // Two-stage press: stage one grows the capsule in place,
        // holding to 0.5s presents the custom popup over frost (see
        // CapsuleTwoStagePressModifier / PlayerCapsuleMenuPresenter).
        // The system context menu lifted and shifted the capsule.
        .background {
            GeometryReader { proxy in
                Color.clear.preference(key: PlayerCapsuleFrameKey.self,
                                       value: proxy.frame(in: .global))
            }
        }
        .onPreferenceChange(PlayerCapsuleFrameKey.self) { capsuleFrame = $0 }
        .modifier(CapsuleTwoStagePressModifier(
            suppressTap: $suppressBarTap,
            isPressing: $capsulePressing
        ) { presentCapsuleMenu() })
        .accessibilityAction(named: "更多操作") { presentCapsuleMenu(fromTouch: false) }
        #else
        // macOS: right-click menu on the whole capsule.
        .contextMenu {
            if let track = player.currentTrack {
                NowPlayingTrackMoreMenuContents(track: track, usesPortraitStyle: false)
            }
        }
        #endif
    }

    #if os(iOS)
    private func presentCapsuleMenu(fromTouch: Bool = true) {
        guard let track = player.currentTrack,
              capsuleFrame != .zero else { return }
        if fromTouch { suppressBarTap = true }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        let presentation = presentation
        let ink = ink
        PlayerCapsuleMenuPresenter.shared.present(
            track: track, sourceFrame: capsuleFrame,
            replicaDrawsBackground: presentation.drawsBackground
        ) {
            AnyView(IOSMiniPlayerBar(presentation: presentation, ink: ink))
        }
    }
    #endif

    // Cover, type, control sizes and spacing follow MeloX's iOS mini player.
    private var content: some View {
        // Safari capsule sits between the two circles, so its transport
        // cluster and spacing run tighter to leave the title room.
        HStack(spacing: presentation.isInline ? 8 : presentation == .safariCapsule ? 4 : 10) {
            Button(action: openNowPlayingFromTap) {
                trackSummary
            }
            .buttonStyle(.plain)
            .accessibilityLabel(nowPlayingAccessibilityLabel)
            .accessibilityHint("打开正在播放")

            if presentation.showsPreviousButton {
                PlayerTransportButton(icon: "backward.fill", label: "上一首", size: skipIconSize,
                                      width: skipControlSize, tint: ink ?? PlayerControlAppearance.barTint, height: controlHeight, disabled: player.isFMMode,
                                      action: { guard !suppressBarTap else { return }; player.previous() })
                    .transition(presentation.drawsBackground ? .identity : .opacity)
            }

            PlayerPlayPauseButton(isPlaying: player.isPlaying, isLoading: player.showsPlaybackLoading,
                                  size: controlIconSize, width: controlSize, tint: ink ?? PlayerControlAppearance.barTint,
                                  height: controlHeight,
                                  action: { guard !suppressBarTap else { return }; player.togglePlayPause() })

            if presentation.showsSkipButtons {
                PlayerTransportButton(icon: "forward.fill", label: "下一首", size: skipIconSize,
                                      width: skipControlSize, tint: ink ?? PlayerControlAppearance.barTint, height: controlHeight,
                                      action: { guard !suppressBarTap else { return }; player.next() })
                    .transition(presentation.drawsBackground ? .identity : .opacity)
            }
        }
        .padding(.leading, presentation.isInline || presentation == .safariCapsule ? 8 : 12)
        // Safari capsule: play/next end well short of the trailing edge.
        .padding(.trailing, presentation == .safariCapsule ? 22
                 : presentation.isInline ? 8 : 12)
        .padding(.vertical, presentation.isInline ? 3 : 6)
        .frame(maxWidth: .infinity)
        // The Safari capsule is the bottom row's main surface: give its
        // glass the full capsule height, not just the content's.
        .frame(height: presentation == .safariCapsule
               ? Theme.Layout.FloatingChrome.safariCapsuleHeight : nil)
        #if os(iOS)
        // Swipe left/right on the bar to skip tracks; tap and long-press
        // menu are unaffected (see TrackSwipeBarModifier).
        .modifier(TrackSwipeBarModifier(
            isEnabled: player.hasCurrentTrack,
            canGoPrevious: PlaybackAdvancePlan.previousIndex(
                queueCount: player.activeQueue.count, currentIndex: player.currentIndex,
                isFM: player.isFMMode, repeatMode: player.repeatMode) != nil,
            suppressTap: $suppressBarTap,
            // Safari capsule: the swipe only skips; cover and text stay
            // put instead of following the finger.
            followsFinger: presentation != .safariCapsule,
            onPrevious: player.previous,
            onNext: player.next
        ))
        #endif
    }

    private var trackSummary: some View {
        HStack(spacing: presentation.isInline || presentation == .safariCapsule ? 8 : 10) {
            CachedAsyncImage(url: player.currentTrack?.album.picUrl?.resizedImageURL(128))
                .frame(
                    width: artworkSize,
                    height: artworkSize
                )
                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.small, style: .continuous))
                .shadow(color: .black.opacity(0.15), radius: 4, y: 1)

            VStack(alignment: .leading, spacing: 1) {
                Text(player.currentTrack?.name ?? String(localized: "未在播放"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(ink ?? .primary)
                    .lineLimit(1)

                // The compact inline accessory has room for the title only.
                if !presentation.isInline {
                    PlayerBarLyricSubtitle(
                        fallback: player.currentTrack?.artistNames ?? "Coda",
                        font: .caption,
                        fallbackColor: ink.map { $0.opacity(0.6) } ?? .secondary,
                        lyricColor: ink.map { $0.opacity(0.9) } ?? .primary.opacity(0.85),
                        height: 16
                    )
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .contentShape(Rectangle())
        // Shift cover + title right a touch; transport buttons stay put.
        // Safari capsule shifts further (16pt on top of the content's
        // 8pt leading padding) so the cover clears the capsule's left
        // edge with real whitespace.
        .padding(.leading, presentation.isInline ? 4
                 : presentation == .safariCapsule ? 16 : 6)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var artworkSize: CGFloat {
        // Safari capsule: 44pt cover, near the 60pt capsule's max.
        presentation.isInline ? 27 : presentation == .safariCapsule ? 44 : 36
    }

    /// 36pt hit area with a `.title3`-sized (20pt) symbol. The Safari
    /// capsule's play/pause narrows to 34pt so next fits beside it
    /// without squeezing the title; height stays 40pt for the tap.
    private var controlSize: CGFloat { presentation == .safariCapsule ? 34 : 36 }
    private var controlIconSize: CGFloat { 20 }
    private var controlHeight: CGFloat { presentation == .safariCapsule ? 40 : 36 }
    /// Skip buttons: full-size elsewhere; the Safari capsule's next is
    /// compact (26pt wide, 15pt symbol, same 40pt-tall hit area).
    private var skipControlSize: CGFloat { presentation == .safariCapsule ? 26 : controlSize }
    private var skipIconSize: CGFloat { presentation == .safariCapsule ? 15 : controlIconSize }

    private var nowPlayingAccessibilityLabel: String {
        let title = player.currentTrack?.name ?? String(localized: "正在播放")
        guard let artist = player.currentTrack?.artistNames, !artist.isEmpty else {
            return title
        }
        return "\(title)，\(artist)"
    }

    #if os(macOS)
    private var expandGesture: some Gesture {
        DragGesture(minimumDistance: 8)
            .onEnded { value in
                guard value.translation.height < -24 || value.predictedEndTranslation.height < -60 else { return }
                showNowPlaying()
            }
    }
    #endif

    #if os(iOS)
    /// Safari capsule swipe up to 探索: vertically dominant, committed by
    /// distance or a fast flick, mirroring TrackSwipeBarModifier's
    /// thresholds. A mostly-horizontal drag is left to swipe-to-skip.
    private var swipeUpGesture: some Gesture {
        DragGesture(minimumDistance: 16)
            .onChanged { value in
                let dx = value.translation.width
                let dy = value.translation.height
                guard dy < -12, abs(dy) > abs(dx) * 1.5 else { return }
                if !suppressBarTap { suppressBarTap = true }
            }
            .onEnded { value in
                let dx = value.translation.width
                let dy = value.translation.height
                guard dy < 0, abs(dy) > abs(dx) * 1.5 else { return }
                // Keep suppressing past touch-up, as TrackSwipeBarModifier
                // does: the tap under this touch fires on release, in no
                // guaranteed order against this handler.
                suppressBarTap = true
                suppressGeneration += 1
                let generation = suppressGeneration
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    if suppressGeneration == generation { suppressBarTap = false }
                }
                let predicted = value.predictedEndTranslation.height
                guard dy <= -36 || (dy <= -20 && predicted <= -90) else { return }
                onSwipeUp?()
            }
    }
    #endif

    /// Tap entry point: a horizontal swipe-to-skip ends with the touch
    /// still inside this button, so swallow that release instead of
    /// opening the player page.
    private func openNowPlayingFromTap() {
        #if os(iOS)
        if suppressBarTap {
            suppressBarTap = false
            return
        }
        #endif
        showNowPlaying()
    }

    private func showNowPlaying() {
        // The bar stays visible while idle; there is no player page to open yet.
        guard player.hasCurrentTrack else { return }
        #if os(iOS)
        if #available(iOS 18.0, *) {
            player.showNowPlaying = true
        } else {
            withAnimation(NowPlayingPresentationMetrics.presentationAnimation) {
                player.showNowPlaying = true
            }
        }
        #else
        withAnimation(AppAnimation.smooth) { player.showNowPlaying = true }
        #endif
    }
}

/// Where the round buttons beside the mini player lead.
enum LandscapeShortcut: Hashable {
    case tab(IOSTab)
    case library(Destination)

    static let leading: [LandscapeShortcut] = [.tab(.home), .tab(.search), .tab(.library)]
    static let trailing: [LandscapeShortcut] = [.library(.cloud), .library(.recents), .library(.downloaded), .library(.collections)]

    var icon: String {
        switch self {
        case .tab(.home): return "house"
        case .tab(.search): return "safari"
        case .tab(.library): return NavigationSymbol.library
        case .library(.cloud): return "icloud"
        case .library(.recents): return "clock"
        case .library(.downloaded): return "arrow.down"
        default: return "star"
        }
    }

    var title: String {
        switch self {
        case .tab(.home): return String(localized: "推荐")
        case .tab(.search): return String(localized: "探索")
        case .tab(.library): return String(localized: "音乐库")
        case .library(.cloud): return String(localized: "云盘")
        case .library(.recents): return String(localized: "最近")
        case .library(.downloaded): return String(localized: "下载")
        default: return String(localized: "收藏")
        }
    }
}


/// The iPhone's landscape chrome: the shortcuts gathered into two tab-bar capsules on
/// either side of the mini player, in place of the tab bar. Laid out against the whole
/// screen, so it sits the same over Cover Flow and over ordinary pages.
struct LandscapeChromeBar: View {
    static let height: CGFloat = 52
    static let bottomInset: CGFloat = 12
    /// Clears the notch and the rounded corners on either side; a square screen
    /// (iPhone SE, no home indicator) needs only an ordinary margin.
    @MainActor static var sideInset: CGFloat {
        #if os(iOS)
        let window = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first { $0.isKeyWindow }
        return (window?.safeAreaInsets.bottom ?? 0) > 0 ? 52 : 16
        #else
        return 52
        #endif
    }
    private static let spacing: CGFloat = 10
    /// The share of the bar's width the two capsules take; the mini player has the rest.
    private static let shortcutShare: CGFloat = 0.58
    private static let shortcutCount = LandscapeShortcut.leading.count + LandscapeShortcut.trailing.count

    /// One shortcut's width, grown with the screen: about 48pt on an iPhone SE,
    /// 60pt on a 6.3" Pro and 67pt on a Pro Max. Adaptive wide mode keeps side
    /// capsules slightly slimmer so the center Apple Music player pill has room.
    static func cellWidth(forBarWidth width: CGFloat, adaptivePlayer: Bool = false) -> CGFloat {
        let available = width - spacing * 2
        let insets = LandscapeShortcutGroup.innerInset * 4
        let share: CGFloat = adaptivePlayer ? 0.46 : shortcutShare
        let maxCell: CGFloat = adaptivePlayer ? 56 : 68
        let cell = (available * share - insets) / CGFloat(shortcutCount)
        return min(max(cell.rounded(), 46), maxCell)
    }
    /// What pages keep clear above the screen's bottom edge.
    static let clearance: CGFloat = height + bottomInset

    /// The item shown as selected, in whichever capsule holds it.
    var current: LandscapeShortcut?
    var transitionNamespace: Namespace.ID? = nil
    /// Mac & iPad wide screens use the adaptive capsule player so desktop/iPad controls expand with width.
    var usesAdaptivePlayer = false
    /// Horizontal margin from the window edges; iPhone defaults to `Self.sideInset` to clear the notch.
    var horizontalInset: CGFloat? = nil
    /// Bottom margin from the window edge; defaults to `Self.bottomInset`.
    var verticalBottomInset: CGFloat = LandscapeChromeBar.bottomInset
    /// Optional width cap for very wide desktop/iPad screens, centered horizontally.
    var maxWidth: CGFloat? = nil
    let onSelect: (LandscapeShortcut) -> Void
    /// Extra work for the collapsed 推荐 circle beyond expanding the bar
    /// (scroll the current tab root to its top when already on 推荐）.
    var onCollapsedHomeTap: (() -> Void)? = nil

    /// The item just chosen, marked at once. The page itself may follow later and
    /// without animation: a Cover Flow row (every shortcut on the right) changes the
    /// page in a still transaction once its picture is held, which left the right
    /// capsule's pill jumping late while the left one slid.
    @State private var chosen: LandscapeShortcut?
    @StateObject private var leadingEngine = LiquidGlassTabBarEngine()
    @StateObject private var trailingEngine = LiquidGlassTabBarEngine()
    /// The scheme each capsule's glass currently gives its content.
    @State private var leadingGlassScheme: ColorScheme?
    @State private var trailingGlassScheme: ColorScheme?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var shown: LandscapeShortcut? { chosen ?? current }
    private var resolvedSideInset: CGFloat { horizontalInset ?? Self.sideInset }

    var body: some View {
        #if os(iOS)
        ChromeCollapseGate { state in
            chromeRow(collapsed: state.isCollapsed) { state.expand() }
        }
        #else
        chromeRow(collapsed: false) {}
        #endif
    }

    /// One persistent row in both states, so collapsing is a true morph:
    /// the mini player never swaps identity — the shortcut capsules
    /// shrink/fade out, the 推荐 circle scales in, and the player springs
    /// wider into the freed space (and back on expand), all on
    /// `IOSChromeCollapseState.morphAnimation`.
    private func chromeRow(collapsed: Bool, expand: @escaping () -> Void) -> some View {
        GeometryReader { proxy in
            let effectiveWidth = maxWidth.map { min(proxy.size.width, $0) } ?? proxy.size.width
            let cell = Self.cellWidth(forBarWidth: effectiveWidth, adaptivePlayer: usesAdaptivePlayer)
            ZStack {
                // Layer 1: Liquid Glass surfaces & touch targets. Each capsule keeps its own glass:
                // a shared container would take it from the player, the Now Playing zoom source.
                HStack(spacing: Self.spacing) {
                    if collapsed {
                        FloatingGlassCircleButton(systemImage: "house", label: "推荐",
                                                  diameter: Self.height, iconSize: 21) {
                            expand()
                            onCollapsedHomeTap?()
                        }
                        .accessibilityHint("恢复完整导航栏")
                        .transition(.scale(scale: 0.55).combined(with: .opacity))
                    } else {
                        LandscapeShortcutCapsule(
                            items: LandscapeShortcut.leading,
                            selection: shown,
                            cellWidth: cell,
                            engine: leadingEngine,
                            glassScheme: $leadingGlassScheme,
                            onSelect: choose
                        )
                        .transition(.chromeCapsuleMorph(anchor: .leading))
                    }
                    if usesAdaptivePlayer {
                        AdaptiveCapsulePlayerBar(transitionNamespace: transitionNamespace)
                            .frame(maxWidth: .infinity)
                    } else {
                        IOSMiniPlayerBar(presentation: .legacyOverlay, transitionNamespace: transitionNamespace)
                            .frame(maxWidth: .infinity)
                    }
                    if !collapsed {
                        LandscapeShortcutCapsule(
                            items: LandscapeShortcut.trailing,
                            selection: shown,
                            cellWidth: cell,
                            engine: trailingEngine,
                            glassScheme: $trailingGlassScheme,
                            onSelect: choose
                        )
                        .transition(.chromeCapsuleMorph(anchor: .trailing))
                    }
                }

                // Layer 2: Unclipped Metal icons & lifted refractive magnifier lenses, placed
                // strictly outside the glass so OS 26 never blurs or refracts the MTKView
                // layers beneath its backdrop pass. Fades with its capsules.
                if !collapsed {
                    HStack(spacing: Self.spacing) {
                        LandscapeShortcutMetalOverlay(
                            items: LandscapeShortcut.leading,
                            cellWidth: cell,
                            engine: leadingEngine,
                            glassScheme: leadingGlassScheme
                        )
                        Spacer(minLength: 0)
                        LandscapeShortcutMetalOverlay(
                            items: LandscapeShortcut.trailing,
                            cellWidth: cell,
                            engine: trailingEngine,
                            glassScheme: trailingGlassScheme
                        )
                    }
                    .allowsHitTesting(false)
                    .zIndex(1)
                    .transition(.opacity)
                }
            }
            .frame(width: effectiveWidth)
            .frame(maxWidth: .infinity)
        }
        .frame(height: Self.height)
        .padding(.horizontal, resolvedSideInset)
        .padding(.bottom, verticalBottomInset)
        .onChange(of: current) { _ in chosen = nil }
    }

    private func choose(_ item: LandscapeShortcut) {
        chosen = item
        // A turn later, so the pill's first frames are committed before the page work.
        DispatchQueue.main.async { onSelect(item) }
        // A choice that opens nothing (云盘 asking for a login first) hands back to the page.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            if chosen == item { chosen = nil }
        }
    }

}

private enum LandscapeShortcutGroup {
    static let innerInset: CGFloat = 4

    static func metrics(for cellWidth: CGFloat) -> TabBarItemLabel.Metrics {
        let icon = min(max((cellWidth * 0.37).rounded(), 19), 23)
        return .init(iconSize: icon, libraryIconSize: icon + 3, titleSize: 0, spacing: 0)
    }
}

/// Glass capsule backdrop + native touch/mouse target for one wide-screen shortcut group.
/// Its Metal icons & refractive magnifier lens render in `LandscapeShortcutMetalOverlay`
/// above the glass so OS 26 never blurs them.
private struct LandscapeShortcutCapsule: View {
    let items: [LandscapeShortcut]
    let selection: LandscapeShortcut?
    let cellWidth: CGFloat
    let engine: LiquidGlassTabBarEngine
    @Binding var glassScheme: ColorScheme?
    let onSelect: (LandscapeShortcut) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var innerInset: CGFloat { LandscapeShortcutGroup.innerInset }
    private var selectedIndex: Int? {
        selection.flatMap { items.firstIndex(of: $0) }
    }

    var body: some View {
        let barWidth = cellWidth * CGFloat(items.count) + innerInset * 2
        let barHeight = LandscapeChromeBar.height

        LiquidGlassTabBarTouchSurface(
            engine: engine,
            itemTitles: items.map(\.title),
            selectedIndex: selectedIndex,
            innerInset: innerInset,
            cellWidth: cellWidth
        ) { index, didDrag in
            guard items.indices.contains(index) else { return }
            let item = items[index]
            if !didDrag || item != selection {
                onSelect(item)
            }
        }
        .frame(width: barWidth, height: barHeight)
        // Inside the glass, so it reads the scheme the glass hands its content.
        .background { GlassSchemeReader(scheme: $glassScheme) }
        .modifier(FloatingGlassSurface(shape: Capsule(), interactive: false))
        .accessibilityRepresentation {
            HStack(spacing: 0) {
                ForEach(items, id: \.self) { item in
                    Button(item.title) { onSelect(item) }
                        .accessibilityAddTraits(item == selection ? .isSelected : [])
                }
            }
        }
        .onAppear {
            engine.configure(itemCount: items.count, selectedIndex: selectedIndex, reduceMotion: reduceMotion)
        }
        .onChange(of: selectedIndex) { next in
            engine.syncSelection(next)
        }
        .onChange(of: reduceMotion) { next in
            engine.reduceMotion = next
            engine.wake()
        }
    }
}

/// Liquid Glass (OS 26) samples what lies beneath it and switches its content
/// between light and dark, as the system tab bar does. Artwork drawn outside the
/// glass misses that switch; this reports it from within. Older glass never
/// switches, so there it reports the app's own scheme.
private struct GlassSchemeReader: View {
    @Binding var scheme: ColorScheme?
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Color.clear
            .onAppear { scheme = colorScheme }
            .onChange(of: colorScheme) { scheme = $0 }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// Unclipped Metal overlay rendering the capsule's resting pill, crisp icons, and lifted
/// refractive magnifier lens strictly in front of the glass.
private struct LandscapeShortcutMetalOverlay: View {
    let items: [LandscapeShortcut]
    let cellWidth: CGFloat
    let engine: LiquidGlassTabBarEngine
    /// From the capsule's glass; nil until it has reported.
    let glassScheme: ColorScheme?

    @Environment(\.colorScheme) private var colorScheme

    private var innerInset: CGFloat { LandscapeShortcutGroup.innerInset }

    var body: some View {
        let barWidth = cellWidth * CGFloat(items.count) + innerInset * 2
        let barHeight = LandscapeChromeBar.height
        let barSize = CGSize(width: barWidth, height: barHeight)
        let metrics = LandscapeShortcutGroup.metrics(for: cellWidth)

        Color.clear
            .frame(width: barWidth, height: barHeight)
            .overlay(alignment: .topLeading) {
                LiquidGlassTabBarOverlay(
                    engine: engine,
                    icons: items.map(\.icon),
                    barSize: barSize,
                    innerInset: innerInset,
                    cellWidth: cellWidth,
                    iconSize: metrics.iconSize,
                    libraryIconSize: metrics.libraryIconSize,
                    isDark: (glassScheme ?? colorScheme) == .dark
                )
                .frame(
                    width: barWidth + LiquidGlassTabBarOverlay.bleedX * 2,
                    height: barHeight + LiquidGlassTabBarOverlay.bleedTop + LiquidGlassTabBarOverlay.bleedBottom
                )
                .offset(x: -LiquidGlassTabBarOverlay.bleedX, y: -LiquidGlassTabBarOverlay.bleedTop)
                .allowsHitTesting(false)
            }
            .allowsHitTesting(false)
    }
}

/// Floating top chrome for Mac and iPad wide windows:
/// - Leading: back button on pushed pages, or the platform/account switcher pill on root pages.
/// - Trailing: Cover Flow ↔ standard style toggle (when the current page supports Cover Flow)
///   and the Settings button, grouped inside `CompatGlassGroup` for OS 26 Liquid Glass morphing.
/// The center remains empty and hit-test transparent so macOS titlebar dragging and double-click
/// zoom continue to work naturally, and Cover Flow's centered title sits cleanly in between.
struct WideTopChromeLeading: View {
    let canGoBack: Bool
    let onBack: () -> Void

    @Namespace private var glassNamespace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        CompatGlassGroup(spacing: 8) {
            HStack(spacing: 8) {
                if canGoBack {
                    FloatingGlassCircleButton(
                        systemImage: "chevron.backward",
                        label: "返回",
                        accessibilityID: "wideTopBackButton",
                        action: onBack
                    )
                    .blocksTouchPassThrough(in: Circle())
                    .compatGlassEffectID("top-back", in: glassNamespace)
                    .transition(.opacity.combined(with: .scale(scale: 0.9)))
                } else {
                    AccountSwitcherGlassPill()
                        .compatGlassEffectID("top-account", in: glassNamespace)
                        .transition(.opacity.combined(with: .scale(scale: 0.95)))
                }
            }
        }
        .animation(reduceMotion ? nil : AppAnimation.snappy, value: canGoBack)
    }
}

struct WideTopChromeTrailing: View {
    let canToggleCoverFlow: Bool
    let isCoverFlowEnabled: Bool
    let isSongListPage: Bool
    let showsSettingsButton: Bool
    var showsSearchButton = true
    let onToggleCoverFlow: () -> Void
    let onOpenSettings: () -> Void
    var onOpenSearch: () -> Void = {}

    @Namespace private var glassNamespace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var standardStyleIcon: String {
        isSongListPage ? "list.bullet" : "square.grid.2x2"
    }

    var body: some View {
        CompatGlassGroup(spacing: 8) {
            HStack(spacing: 8) {
                if showsSearchButton {
                    FloatingGlassCircleButton(
                        systemImage: "magnifyingglass",
                        label: "搜索",
                        accessibilityID: "wideSearchButton",
                        action: onOpenSearch
                    )
                    .blocksTouchPassThrough(in: Circle())
                    .compatGlassEffectID("top-search", in: glassNamespace)
                    .transition(.opacity.combined(with: .scale(scale: 0.9)))
                }

                if canToggleCoverFlow {
                    FloatingGlassCircleButton(
                        systemImage: isCoverFlowEnabled ? standardStyleIcon : "rectangle.stack",
                        label: isCoverFlowEnabled ? "切换到一般样式" : "切换到封面流",
                        accessibilityID: "wideCoverFlowToggle",
                        action: onToggleCoverFlow
                    )
                    .blocksTouchPassThrough(in: Circle())
                    .compatGlassEffectID("top-coverflow", in: glassNamespace)
                    .transition(.opacity.combined(with: .scale(scale: 0.9)))
                }

                if showsSettingsButton {
                    FloatingGlassCircleButton(
                        systemImage: "gearshape",
                        label: "设置",
                        accessibilityID: "wideSettingsButton",
                        action: onOpenSettings
                    )
                    .blocksTouchPassThrough(in: Circle())
                    .compatGlassEffectID("top-settings", in: glassNamespace)
                    .transition(.opacity.combined(with: .scale(scale: 0.9)))
                }
            }
        }
        .animation(reduceMotion ? nil : AppAnimation.snappy, value: canToggleCoverFlow)
        .animation(reduceMotion ? nil : AppAnimation.snappy, value: isCoverFlowEnabled)
        .animation(reduceMotion ? nil : AppAnimation.snappy, value: showsSettingsButton)
    }
}

struct WideTopChromeBar: View {
    let canGoBack: Bool
    let canToggleCoverFlow: Bool
    let isCoverFlowEnabled: Bool
    /// Whether the current Cover Flow page is a list of songs (vs playlist/album grid).
    let isSongListPage: Bool
    let showsSettingsButton: Bool
    let topInset: CGFloat
    let leadingInset: CGFloat
    let trailingInset: CGFloat
    let onBack: () -> Void
    let onToggleCoverFlow: () -> Void
    let onOpenSettings: () -> Void
    var onOpenSearch: () -> Void = {}

    var body: some View {
        HStack(spacing: 10) {
            WideTopChromeLeading(canGoBack: canGoBack, onBack: onBack)
            Spacer(minLength: 0)
            WideTopChromeTrailing(
                canToggleCoverFlow: canToggleCoverFlow,
                isCoverFlowEnabled: isCoverFlowEnabled,
                isSongListPage: isSongListPage,
                showsSettingsButton: showsSettingsButton,
                onToggleCoverFlow: onToggleCoverFlow,
                onOpenSettings: onOpenSettings,
                onOpenSearch: onOpenSearch
            )
        }
        .padding(.leading, leadingInset)
        .padding(.trailing, trailingInset)
        .padding(.top, topInset)
    }
}

private struct MiniPlayerZoomSource: ViewModifier {
    let namespace: Namespace.ID?
    func body(content: Content) -> some View {
        #if os(iOS)
        if let namespace { content.nowPlayingTransitionSource(in: namespace) } else { content }
        #else
        content
        #endif
    }
}
