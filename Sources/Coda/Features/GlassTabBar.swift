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

    /// The shared re-tap behavior. A pushed page pops to the root first
    /// (the long-standing tab re-tap); at the root, scroll to the top,
    /// or refresh when already there. 探索 has no refresh: its top
    /// 探索 capsule and a bottom re-tap both just scroll to the top.
    func handleReselect(tab: IOSTab, pathIsEmpty: Bool, popToRoot: () -> Void) {
        guard pathIsEmpty else { return popToRoot() }
        if isAtTop(tab: tab) == false {
            scrollToTop(tab: tab)
        } else if tab != .search, let refresh = refreshActions[tab] {
            performRefresh(tab: tab, action: refresh.action)
        } else {
            scrollToTop(tab: tab)
        }
    }

    /// Second tap while already at the top, pull-to-refresh style: the
    /// page slides down and holds there with the refresh indicator
    /// spinning while the forced refresh runs; only when the refresh
    /// finishes does it spring back to the top.
    private func performRefresh(tab: IOSTab, action: @escaping () async -> Void) {
        guard !refreshingTabs.contains(tab) else { return }
        refreshingTabs.insert(tab)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        Task { @MainActor in
            defer { refreshingTabs.remove(tab) }
            guard let scroll = scrollViews[tab]?.value, scroll.window != nil else {
                await action()
                return
            }
            let topY = -scroll.adjustedContentInset.top
            let pulledY = topY - 64
            let reduceMotion = UIAccessibility.isReduceMotionEnabled
            // Reuse the page's own refresh control (from `.refreshable`)
            // so the indicator matches a manual pull; create a temporary
            // one only when the page has none.
            let existingControl = scroll.refreshControl
            let control = existingControl ?? UIRefreshControl()
            if existingControl == nil { scroll.refreshControl = control }
            control.beginRefreshing()
            // Refresh runs concurrently with the slide-down.
            let refreshTask = Task { await action() }
            if reduceMotion {
                scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: pulledY), animated: false)
            } else {
                await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                    UIView.animate(withDuration: 0.28, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {
                        scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: pulledY), animated: false)
                    } completion: { _ in continuation.resume() }
                }
            }
            // Hold the pulled-down state until the refresh succeeds /
            // finishes. 20s safety cap: the page returns even if the
            // refresh hangs; the refresh itself keeps running.
            _ = await withTaskGroup(of: Bool.self) { group in
                group.addTask { await refreshTask.value; return true }
                group.addTask {
                    try? await Task.sleep(nanoseconds: 20_000_000_000)
                    return false
                }
                let first = await group.next() ?? true
                group.cancelAll()
                return first
            }
            control.endRefreshing()
            if existingControl == nil { scroll.refreshControl = nil }
            // Don't fight the user if they grabbed the page meanwhile.
            guard scroll.window != nil, !scroll.isTracking, !scroll.isDragging else { return }
            if reduceMotion {
                scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: topY), animated: false)
            } else {
                UIView.animate(withDuration: 0.55, delay: 0,
                               usingSpringWithDamping: 0.72, initialSpringVelocity: 0,
                               options: [.allowUserInteraction]) {
                    scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: topY), animated: false)
                }
            }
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
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var colorScheme
    /// Finger down: the selection pill is grown into the lens.
    @State private var lensActive = false
    /// Lens centre (content space) while the finger is down.
    @State private var lensCenter: CGFloat?
    @State private var dragStartCenter: CGFloat = 0
    @State private var maxDragDistance: CGFloat = 0
    @State private var dragVelocity: CGFloat = 0
    @State private var lastDragLocationX: CGFloat?
    @State private var lastDragTime: Date?
    @State private var velocityGeneration = 0
    @State private var dragVisitedOther = false
    /// Content width, read once per layout so the gesture can map
    /// finger x to segments without a GeometryReader in the label tree.
    @State private var contentWidth: CGFloat = 0

    private let innerInset: CGFloat = 4
    private let contentHeight: CGFloat = 56

    private var cellWidth: CGFloat {
        max(contentWidth, 1) / CGFloat(max(items.count, 1))
    }
    private var selectedIndex: Int {
        items.firstIndex { $0.tab == selection } ?? 0
    }
    private func segmentCenter(_ index: Int) -> CGFloat {
        cellWidth * (CGFloat(index) + 0.5)
    }
    private func index(for x: CGFloat) -> Int {
        min(max(Int(x / max(cellWidth, 1)), 0), max(items.count - 1, 0))
    }
    private var effectiveCenter: CGFloat {
        lensCenter.map { displayedCenter(raw: $0) }
            ?? segmentCenter(selectedIndex)
    }
    private var previewIndex: Int { index(for: effectiveCenter) }
    private var lensStretch: CGFloat {
        guard lensActive, !reduceMotion else { return 0 }
        let speed = abs(dragVelocity)
        return 0.16 * speed / (speed + 700)
    }

    /// Magnetic pull toward segment centres plus an end rubber band,
    /// matching the top capsule's lens feel.
    private func displayedCenter(raw: CGFloat) -> CGFloat {
        let lo = segmentCenter(0)
        let hi = segmentCenter(max(items.count - 1, 0))
        guard !reduceMotion else { return min(max(raw, lo), hi) }
        if raw < lo { return lo - min((lo - raw) * 0.18, 12) }
        if raw > hi { return hi + min((raw - hi) * 0.18, 12) }
        let nearest = segmentCenter(index(for: raw))
        let offset = raw - nearest
        let pull = 0.32 * exp(-pow(Double(offset) / 18, 2))
        return nearest + offset * CGFloat(1 - pull)
    }

    // Same motion vocabulary as the top capsule (press/morph/release),
    // all state-bound outside the glass container.
    private var settleSpring: Animation {
        if reduceMotion { return .easeOut(duration: 0.15) }
        return lensActive
            ? .spring(response: 0.32, dampingFraction: 0.62)
            : .spring(response: 0.38, dampingFraction: 0.72)
    }
    private var morphSpring: Animation {
        reduceMotion ? .easeOut(duration: 0.15)
                     : .spring(response: 0.34, dampingFraction: 0.78)
    }
    /// Dragging tracks the finger 1:1 (the magnetic pull in
    /// `displayedCenter` supplies the feel); a state-bound spring on
    /// the centre fought every onChanged and the lens visibly stayed
    /// put while the selection still switched on release. Springs
    /// only fly the lens on press and snap it home on release.
    private var centerAnimation: Animation? {
        if reduceMotion { return .easeOut(duration: 0.15) }
        if lensActive && maxDragDistance > 2 { return nil }
        return lensActive ? morphSpring
                          : .spring(response: 0.38, dampingFraction: 0.72)
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            rail
            HStack(spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    segment(item, index: index)
                }
            }
            .padding(innerInset)
            // One lens surface above the labels, positioned by offset:
            // clear glass over the label is what bends its edges, and
            // a single surface follows the finger continuously instead
            // of morphing cell to cell inside a glass container.
            lens
        }
        .frame(height: contentHeight + innerInset * 2)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
            contentWidth = max(0, width - innerInset * 2)
        }
        .animation(settleSpring, value: lensActive)
        .animation(morphSpring, value: selection)
        .animation(centerAnimation, value: effectiveCenter)
        .contentShape(Capsule())
        .gesture(lensGesture)
        .blocksTouchPassThrough(in: Capsule())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("页面切换")
        .accessibilityValue(items[selectedIndex].title)
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment:
                selection = items[min(selectedIndex + 1, items.count - 1)].tab
            case .decrement:
                selection = items[max(selectedIndex - 1, 0)].tab
            @unknown default:
                break
            }
        }
    }

    /// Outer rail: fully transparent, NOT material. A material
    /// rail blurs the page first, leaving the lens nothing sharp to
    /// refract — on device the pressed lens showed no distortion at
    /// all. No fill at all (user direction: fully transparent liquid
    /// glass); the rim and shadow carry the edge. Reduce
    /// Transparency turns it opaque.
    private var rail: some View {
        Group {
            if reduceTransparency {
                Capsule().fill(Platform.windowBackgroundColor)
            } else {
                Capsule().fill(.clear)
            }
        }
        .overlay {
            Capsule().stroke(
                LinearGradient(colors: [.white.opacity(0.55), .white.opacity(0.08),
                                        .white.opacity(0.3)],
                               startPoint: .topLeading, endPoint: .bottomTrailing),
                lineWidth: 1)
                .allowsHitTesting(false)
        }
        .shadow(color: .black.opacity(0.14), radius: 12, y: 4)
        .allowsHitTesting(false)
    }

    private func segment(_ item: Item, index: Int) -> some View {
        let isPreview = index == previewIndex
        let emphasized = lensActive && isPreview
        return TabBarItemLabel(title: Text(item.title), icon: item.icon,
                               isSelected: isPreview)
            .frame(maxWidth: .infinity)
            .frame(height: contentHeight)
            .scaleEffect(reduceMotion ? 1
                         : emphasized ? 1.14
                         : lensActive ? 0.95 : 1)
            .opacity(lensActive && !isPreview ? 0.75 : 1)
            .animation(reduceMotion ? .easeOut(duration: 0.15)
                                    : .spring(response: 0.38, dampingFraction: 0.66)
                                        .delay(0.03),
                       value: lensActive)
            .animation(reduceMotion ? .easeOut(duration: 0.15)
                                    : .spring(response: 0.38, dampingFraction: 0.66)
                                        .delay(0.03),
                       value: previewIndex)
            .accessibilityHidden(true)
    }

    /// The selection pill / pressed lens: one untinted glass surface
    /// above the labels, grown past the bar on press and offset after
    /// the finger while dragging. Hit testing stays on so the glass
    /// receives the touch its `.interactive()` deformation tracks;
    /// the container drag gesture still owns the movement.
    private var lens: some View {
        let grown = lensActive && !reduceMotion
        let width = grown ? cellWidth + 30 : max(cellWidth - 8, 1)
        let height = grown ? contentHeight + 14 : contentHeight
        return Capsule()
            .fill(.clear)
            .frame(width: width, height: height)
            .modifier(LensGlassSurface(lensActive: lensActive))
            .overlay {
                Capsule().stroke(
                    LinearGradient(colors: [.white.opacity(0.95), .white.opacity(0.2),
                                            .white.opacity(0.6)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing),
                    lineWidth: grown ? 1.6 : 1.2)
                    .allowsHitTesting(false)
            }
            .shadow(color: .black.opacity(grown ? 0.25 : 0.16),
                    radius: grown ? 14 : 6,
                    y: grown ? 6 : 2)
            .scaleEffect(x: 1 + lensStretch, y: 1 - lensStretch * 0.35)
            .offset(x: innerInset + effectiveCenter - width / 2,
                    y: (contentHeight + innerInset * 2 - height) / 2)
            .opacity(contentWidth > 0 ? 1 : 0)
    }

    private var lensGesture: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .onChanged { value in
                guard contentWidth > 0, !items.isEmpty else { return }
                // Content space excludes the rail inset.
                let x = value.location.x - innerInset
                if !lensActive {
                    let pressed = index(for: value.startLocation.x - innerInset)
                    dragStartCenter = segmentCenter(pressed)
                    maxDragDistance = 0
                    dragVisitedOther = pressed != selectedIndex
                    lastDragLocationX = x
                    lastDragTime = value.time
                    dragVelocity = pressed == selectedIndex || reduceMotion
                        ? 0
                        : (pressed > selectedIndex ? 950 : -950)
                    lensActive = true
                    scheduleVelocityDecay()
                } else if let lastX = lastDragLocationX,
                          let lastTime = lastDragTime {
                    let dt = value.time.timeIntervalSince(lastTime)
                    if dt > 0.001 {
                        let instant = min(max((x - lastX) / CGFloat(dt),
                                              -2500), 2500)
                        dragVelocity += (instant - dragVelocity) * 0.4
                    }
                    lastDragLocationX = x
                    lastDragTime = value.time
                    scheduleVelocityDecay()
                }
                maxDragDistance = max(maxDragDistance,
                                      abs(value.translation.width))
                lensCenter = dragStartCenter + value.translation.width
                if previewIndex != selectedIndex { dragVisitedOther = true }
            }
            .onEnded { _ in
                guard lensActive, !items.isEmpty else { return }
                let wasTap = maxDragDistance < 10
                var target = previewIndex
                if !wasTap, !reduceMotion,
                   !(dragVisitedOther && target == selectedIndex) {
                    let projected = effectiveCenter
                        + min(max(dragVelocity * 0.06, -cellWidth / 2),
                              cellWidth / 2)
                    target = index(for: projected)
                }
                velocityGeneration += 1
                dragVisitedOther = false
                dragVelocity = 0
                lastDragLocationX = nil
                lastDragTime = nil
                lensActive = false
                lensCenter = nil
                if items[target].tab != selection {
                    selection = items[target].tab
                } else if wasTap {
                    onReselect(selection)
                }
            }
    }

    private func scheduleVelocityDecay() {
        guard !reduceMotion else { return }
        velocityGeneration += 1
        let generation = velocityGeneration
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 90_000_000)
            guard generation == velocityGeneration, lensActive,
                  dragVelocity != 0 else { return }
            withAnimation(.spring(response: 0.32, dampingFraction: 0.70)) {
                dragVelocity = 0
            }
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

/// One tab bar item: icon over title, full-strength when selected.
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
    @Environment(\.colorScheme) private var colorScheme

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
                    .font(.system(size: metrics.titleSize,
                                  weight: isSelected ? .bold : .medium))
                    .lineLimit(1)
            }
        }
        // Selected label near-black, matching the top capsule
        // (near white in dark mode); unselected secondary.
        .foregroundStyle(isSelected
                         ? AnyShapeStyle(colorScheme == .dark
                                         ? Color(white: 0.92)
                                         : Color(white: 0.08))
                         : AnyShapeStyle(Color.secondary))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
    }
}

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
        /// a compact play-pause / next cluster (no previous button; swipe
        /// right for previous). Skipping is also the horizontal swipe,
        /// 探索 the swipe up (`onSwipeUp`), the player page a tap.
        case safariCapsule
        /// Fixed at the bottom of the queue panel, over the player's
        /// backdrop: the Safari capsule's size and cover, with the full
        /// previous / play-pause / next cluster. A tap returns to the
        /// artwork page (`onTapOverride`) instead of opening the player.
        case queueCapsule

        var isInline: Bool { self == .inlineAccessory || self == .compactOverlay }
        var drawsBackground: Bool {
            self == .legacyOverlay || self == .compactOverlay
                || self == .safariCapsule || self == .queueCapsule
        }
        /// The full-height capsules with the large cover.
        var isTallCapsule: Bool { self == .safariCapsule || self == .queueCapsule }
        var showsSkipButtons: Bool { !isInline }
    }

    @EnvironmentObject private var player: PlayerService
    /// Set by the swipe-to-skip drag so its release does not also tap
    /// through to the player page (see TrackSwipeBarModifier).
    @State private var suppressBarTap = false
    /// Generation guard for clearing `suppressBarTap` after a swipe up,
    /// as in TrackSwipeBarModifier.
    @State private var suppressGeneration = 0
    let presentation: Presentation
    /// Safari capsule only: a swipe up on the capsule opens 探索.
    var onSwipeUp: (() -> Void)? = nil
    /// Marks the bar as the Now Playing zoom source (bars that draw their own glass).
    var transitionNamespace: Namespace.ID? = nil
    /// Type and control color; nil follows the surrounding color scheme.
    var ink: Color? = nil
    /// Replaces the tap-to-open-player action (the queue capsule is
    /// already inside the player; its tap returns to the artwork).
    var onTapOverride: (() -> Void)? = nil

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
        // macOS: right-click; iOS: long-press. The menu hangs on the whole
        // capsule, not just the cover/title button: iOS lifts the menu's
        // source view as its preview, so a button-only source previewed
        // the cover and title alone, shifted out of the glass capsule
        // that stayed behind. Whole-capsule source previews the capsule
        // in place, cover, title and controls together.
        .contextMenu {
            if let track = player.currentTrack {
                NowPlayingTrackMoreMenuContents(track: track, usesPortraitStyle: false)
            }
        }
    }

    // Cover, type, control sizes and spacing follow MeloX's iOS mini player.
    private var content: some View {
        // Safari capsule sits between the two circles, so its transport
        // cluster and spacing run tighter to leave the title room.
        HStack(spacing: presentation.isInline ? 8 : presentation.isTallCapsule ? 2 : 10) {
            Button(action: openNowPlayingFromTap) {
                trackSummary
            }
            .buttonStyle(.plain)
            .accessibilityLabel(nowPlayingAccessibilityLabel)
            .accessibilityHint(onTapOverride == nil ? "打开正在播放" : "返回播放页")

            if presentation.showsSkipButtons && presentation != .safariCapsule {
                PlayerTransportButton(icon: "backward.fill", label: "上一首", size: skipIconSize,
                                      width: skipControlSize, tint: ink ?? PlayerControlAppearance.barTint, height: controlHeight, disabled: player.isFMMode,
                                      action: player.previous)
                    .transition(presentation.drawsBackground ? .identity : .opacity)
            }

            PlayerPlayPauseButton(isPlaying: player.isPlaying, isLoading: player.showsPlaybackLoading,
                                  size: controlIconSize, width: controlSize, tint: ink ?? PlayerControlAppearance.barTint,
                                  height: controlHeight, action: player.togglePlayPause)

            if presentation.showsSkipButtons {
                PlayerTransportButton(icon: "forward.fill", label: "下一首", size: skipIconSize,
                                      width: skipControlSize, tint: ink ?? PlayerControlAppearance.barTint, height: controlHeight, action: player.next)
                    .transition(presentation.drawsBackground ? .identity : .opacity)
            }
        }
        // Safari capsule: extra trailing room so play/next sit left of
        // the capsule's right edge instead of hugging it.
        .padding(.leading, presentation.isInline || presentation.isTallCapsule ? 8 : 12)
        .padding(.trailing, presentation == .safariCapsule ? 22 : presentation == .queueCapsule ? 16 : presentation.isInline ? 8 : 12)
        .padding(.vertical, presentation.isInline ? 3 : 6)
        .frame(maxWidth: .infinity)
        // The Safari capsule is the bottom row's main surface: give its
        // glass the full capsule height, not just the content's.
        .frame(height: presentation.isTallCapsule
               ? Theme.Layout.FloatingChrome.safariCapsuleHeight : nil)
        #if os(iOS)
        // Swipe left/right on the bar to skip tracks; tap and long-press
        // menu are unaffected (see TrackSwipeBarModifier).
        .modifier(TrackSwipeBarModifier(
            isEnabled: player.hasCurrentTrack,
            canGoPrevious: player.canGoPrevious,
            suppressTap: $suppressBarTap,
            // Safari capsule: the swipe only skips; cover and text stay
            // put instead of following the finger.
            followsFinger: !presentation.isTallCapsule,
            onPrevious: player.previous,
            onNext: player.next
        ))
        #endif
    }

    private var trackSummary: some View {
        HStack(spacing: presentation.isInline || presentation.isTallCapsule ? 8 : 10) {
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
        // Shift cover + title right; transport buttons stay put. The
        // Safari capsule shifts further (16 + the content's 8 leading
        // padding = 24pt total) so the cover clears the left edge.
        .padding(.leading, presentation.isInline ? 4 : presentation.isTallCapsule ? 16 : 6)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var artworkSize: CGFloat {
        // Safari capsule: 44pt cover, near the 60pt capsule's max.
        presentation.isInline ? 27 : presentation.isTallCapsule ? 44 : 36
    }

    /// 36pt hit area with a `.title3`-sized (20pt) symbol. The Safari
    /// capsule's play/pause narrows to 34pt so next fits beside
    /// it without squeezing the title; height stays 40pt for the tap.
    private var controlSize: CGFloat { presentation.isTallCapsule ? 34 : 36 }
    private var controlIconSize: CGFloat { 20 }
    private var controlHeight: CGFloat { presentation.isTallCapsule ? 40 : 36 }
    /// Previous/next: full-size elsewhere, compact in the Safari capsule
    /// (26pt wide, 15pt symbol, same 40pt-tall hit area as play/pause).
    private var skipControlSize: CGFloat { presentation.isTallCapsule ? 26 : controlSize }
    private var skipIconSize: CGFloat { presentation.isTallCapsule ? 15 : controlIconSize }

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
        if let onTapOverride {
            onTapOverride()
        } else {
            showNowPlaying()
        }
    }

    private func showNowPlaying() {
        // The bar stays visible while idle; there is no player page to open yet.
        guard player.hasCurrentTrack else { return }
        #if os(iOS)
        // CoverZoomMotion drives the open; no SwiftUI animation here.
        player.showNowPlaying = true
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

/// The single selection lens surface shared by the top capsule and the
/// bottom bar. No tint at all: an accent tint covered the pill in red
/// on device and killed the refraction. It is untinted `.clear`
/// glass at rest and while pressed alike, so
/// the labels and page content under it stay sharp in the middle and
/// distort at the rim — the magnifying-lens look of the system tab
/// bar. `.regular` frosts everything under it, which read as no
/// lens at all, so the pill is `.clear` at rest and pressed alike
/// (user direction: fully transparent liquid glass); only Reduce
/// Transparency falls back to `.regular`. Before OS 26 there is no
/// refraction to be had, so the surface is transparent plus the rim
/// the caller draws; it sits above the labels, so a material here
/// would blur the text.
private struct LensGlassSurface: ViewModifier {
    /// Finger down or at rest: clear glass either way.
    let lensActive: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @ViewBuilder
    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, macOS 26.0, *) {
            content.glassEffect(
                reduceTransparency
                    ? .regular.interactive()
                    : .clear.interactive(),
                in: Capsule())
        } else {
            legacy(content)
        }
        #else
        legacy(content)
        #endif
    }

    private func legacy(_ content: Content) -> some View {
        content.background {
            Capsule().fill(reduceTransparency
                           ? Platform.windowBackgroundColor
                           : Color.clear)
        }
    }
}

#if os(iOS)
/// Floating liquid-glass top capsule switching 推荐/探索/音乐库, replacing
/// the tab roots' large titles when 顶部样式 is 悬浮顶栏胶囊.
///
/// Modelled on the system tab bar's Liquid Glass lens: at rest the
/// selected segment is a light glass pill; pressing grows it into a
/// magnifying lens taller and wider than the capsule itself, the
/// segment under it swells under the clear lens, dragging
/// carries the lens across segments with a fluid lag and a live
/// preview, and releasing springs it shut onto the segment it covers.
/// A quick tap flies the lens to the tapped segment and settles the
/// same way, so the pill stretches instead of teleporting. Each phase
/// has its own spring: press overshoots elastically, the label swells
/// a beat behind the glass, dragging stretches the lens with finger
/// velocity and lightly magnetises to segment centres, and release
/// projects the flick momentum before rebounding onto its segment.
struct FloatingTopCapsule: View {
    let selection: IOSTab
    let onSelect: (IOSTab) -> Void
    let onReselect: (IOSTab) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var colorScheme
    /// Finger down: the pill is grown into the lens.
    @State private var lensActive = false
    /// Lens centre while the finger is down; nil rests on the selection.
    @State private var lensCenter: CGFloat?
    @State private var dragStartCenter: CGFloat = 0
    @State private var maxDragDistance: CGFloat = 0
    /// Smoothed finger velocity (pt/s) while the lens is down; drives
    /// the velocity stretch and the release momentum projection. A tap
    /// on another segment seeds it synthetically so the flying lens
    /// stretches too, then the idle decay relaxes it.
    @State private var dragVelocity: CGFloat = 0
    @State private var lastDragLocationX: CGFloat?
    @State private var lastDragTime: Date?
    /// Invalidates a pending velocity-decay task when newer input lands.
    @State private var velocityGeneration = 0
    /// The drag has covered a segment other than the selection; a
    /// release back on the selection then rebounds without the
    /// momentum projection carrying it past home.
    @State private var dragVisitedOther = false

    private static let segmentWidth: CGFloat = 88
    /// Same height as the toolbar's circular settings button
    /// (44 on iOS), so the capsule and the gear share one row:
    /// equal height, equal vertical centre (user direction).
    private static let height: CGFloat = FloatingGlassCircleButton.defaultDiameter
    private static let inset: CGFloat = 4
    /// The grown lens overflows the capsule on every side, like the
    /// system tab bar's, so its rim and refraction read over the page.
    private static let lensWidth: CGFloat = 124
    private static let lensHeight: CGFloat = 62

    private var tabs: [IOSTab] { IOSTab.barItems.map(\.tab) }
    private var selectedIndex: Int { tabs.firstIndex(of: selection) ?? 0 }
    private var capsuleWidth: CGFloat {
        Self.segmentWidth * CGFloat(tabs.count) + Self.inset * 2
    }
    private func segmentCenter(_ index: Int) -> CGFloat {
        Self.inset + CGFloat(index) * Self.segmentWidth + Self.segmentWidth / 2
    }
    private var effectiveCenter: CGFloat {
        lensCenter.map { displayedCenter(raw: $0) } ?? segmentCenter(selectedIndex)
    }

    /// Where the lens actually sits for a raw finger centre: a light
    /// magnetic pull toward the nearest segment centre (strongest at
    /// the centre, gone at the boundary, so the preview flip point
    /// does not move) and a rubber band past either end instead of a
    /// hard stop. Reduce Motion tracks 1:1 with a plain clamp.
    private func displayedCenter(raw: CGFloat) -> CGFloat {
        let lo = segmentCenter(0)
        let hi = segmentCenter(tabs.count - 1)
        guard !reduceMotion else { return min(max(raw, lo), hi) }
        if raw < lo { return lo - min((lo - raw) * 0.18, 12) }
        if raw > hi { return hi + min((raw - hi) * 0.18, 12) }
        let nearest = segmentCenter(index(for: raw))
        let offset = raw - nearest
        let pull = 0.32 * exp(-pow(Double(offset) / 18, 2))
        return nearest + offset * CGFloat(1 - pull)
    }

    private func index(for x: CGFloat) -> Int {
        let raw = Int(((x - Self.inset) / Self.segmentWidth).rounded(.down))
        return min(max(raw, 0), tabs.count - 1)
    }

    /// Velocity stretch: the lens elongates along its travel and
    /// thins slightly, saturating instead of growing without bound.
    private var lensStretch: CGFloat {
        guard lensActive, !reduceMotion else { return 0 }
        let speed = abs(dragVelocity)
        return 0.18 * speed / (speed + 700)
    }
    /// Segment the lens currently covers; the selection at rest.
    private var previewIndex: Int {
        let raw = Int(((effectiveCenter - Self.inset) / Self.segmentWidth).rounded(.down))
        return min(max(raw, 0), tabs.count - 1)
    }
    private var sliderWidth: CGFloat {
        lensActive && !reduceMotion ? Self.lensWidth : Self.segmentWidth
    }
    private var sliderHeight: CGFloat {
        lensActive && !reduceMotion
            ? Self.lensHeight
            : Self.height - Self.inset * 2
    }
    // Motion vocabulary (apple-motion-feel: bounce is earned by
    // momentum, response stays in 0.3–0.4s). One spring per phase
    // instead of one settle for everything, all state-bound below so
    // rapid input retargets mid-flight instead of queueing.
    /// Press: the lens grows with a small elastic overshoot past its
    /// grown size, then settles — never a linear swell.
    private var pressSpring: Animation {
        .spring(response: 0.32, dampingFraction: 0.62)
    }
    /// Release: momentum-driven, so it may overshoot — the lens lands
    /// past the segment centre and rebounds while it shrinks shut.
    private var releaseSpring: Animation {
        .spring(response: 0.38, dampingFraction: 0.72)
    }
    /// Grow on the way down, snap-and-shrink on the way up.
    private var settleSpring: Animation {
        if reduceMotion { return .easeOut(duration: 0.15) }
        return lensActive ? pressSpring : releaseSpring
    }
    /// Preview/selection morph between cells: nearer critically
    /// damped, since a tap or a boundary crossing threw nothing.
    private var morphSpring: Animation {
        reduceMotion ? .easeOut(duration: 0.15)
                     : .spring(response: 0.34, dampingFraction: 0.78)
    }
    /// Labels follow the lens a beat behind it (30ms stagger, slightly
    /// softer spring), so icon and title swell after the glass does.
    private var labelSpring: Animation {
        reduceMotion ? .easeOut(duration: 0.15)
                     : .spring(response: 0.38, dampingFraction: 0.66)
                        .delay(0.03)
    }
    /// Dragging tracks the finger 1:1 — a state-bound spring on the
    /// centre fought every onChanged and the lens visibly stayed put
    /// while the selection still switched on release. The magnetic
    /// pull in `displayedCenter` supplies the fluid feel; springs
    /// only fly the lens on press and snap it home on release.
    private var centerAnimation: Animation? {
        if reduceMotion { return .easeOut(duration: 0.15) }
        if lensActive && maxDragDistance > 2 { return nil }
        return lensActive ? morphSpring : releaseSpring
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            rail
            HStack(spacing: 0) {
                ForEach(Array(IOSTab.barItems.enumerated()), id: \.element.tab) { index, item in
                    segment(item, index: index)
                }
            }
            .padding(Self.inset)
            // One lens surface above the labels, positioned by offset:
            // clear glass over the label is what bends its edges, and
            // a single surface follows the finger continuously instead
            // of morphing cell to cell inside a glass container (the
            // container morph quantized the drag to segment centres
            // on device — the lens stayed put, release still switched).
            lens
        }
        .frame(width: capsuleWidth, height: Self.height)
        // State-bound animation outside the glass container: wrapping
        // the tap/drag mutations in withAnimation captures stale state
        // on rapid input and desyncs the morph.
        .animation(settleSpring, value: lensActive)
        .animation(morphSpring, value: selection)
        .animation(centerAnimation, value: effectiveCenter)
        .contentShape(Capsule())
        .gesture(lensGesture)
        .blocksTouchPassThrough(in: Capsule())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("页面切换")
        .accessibilityValue(IOSTab.barItems[selectedIndex].title)
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment:
                onSelect(tabs[min(selectedIndex + 1, tabs.count - 1)])
            case .decrement:
                onSelect(tabs[max(selectedIndex - 1, 0)])
            @unknown default:
                break
            }
        }
    }

    /// Outer rail: fully transparent, NOT material and NOT glass.
    /// The km pattern's material rail blurred the page first,
    /// leaving the lens nothing sharp to refract — on device the
    /// pressed lens showed no distortion at all, and a glass rail
    /// would mute the lens the same way. No fill at all (user
    /// direction: fully transparent liquid glass); rim and shadow
    /// carry the edge. Reduce Transparency turns it opaque.
    private var rail: some View {
        Group {
            if reduceTransparency {
                Capsule().fill(Platform.windowBackgroundColor)
            } else {
                Capsule().fill(.clear)
            }
        }
        .frame(width: capsuleWidth, height: Self.height)
        .overlay {
            // Bright rim so the edge reads over flat page backgrounds.
            Capsule().stroke(
                LinearGradient(colors: [.white.opacity(0.65), .white.opacity(0.1),
                                        .white.opacity(0.35)],
                               startPoint: .topLeading, endPoint: .bottomTrailing),
                lineWidth: 1)
                .allowsHitTesting(false)
        }
        .shadow(color: .black.opacity(0.12), radius: 10, y: 4)
        .allowsHitTesting(false)
    }

    /// The selection pill / pressed lens: one untinted glass surface
    /// above the labels, grown past the capsule on press and offset
    /// after the finger while dragging. Hit testing stays on so the
    /// glass receives the touch its `.interactive()` deformation
    /// tracks; the container drag gesture still owns the movement.
    /// No painted fill over the glass and no tint: both flattened the
    /// refraction on device (milky pill, then red cover).
    private var lens: some View {
        Capsule()
            .fill(.clear)
            .frame(width: sliderWidth, height: sliderHeight)
            .modifier(LensGlassSurface(lensActive: lensActive))
            .overlay {
                Capsule().stroke(
                    LinearGradient(colors: [.white.opacity(0.95), .white.opacity(0.2),
                                            .white.opacity(0.6)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing),
                    lineWidth: lensActive ? 1.6 : 1.2)
                    .allowsHitTesting(false)
            }
            .shadow(color: .black.opacity(lensActive ? 0.25 : 0.18),
                    radius: lensActive ? 14 : 6,
                    y: lensActive ? 6 : 2)
            // Transform, not frame: the stretch interpolates exactly
            // and never forces layout while the finger is moving.
            .scaleEffect(x: 1 + lensStretch, y: 1 - lensStretch * 0.35)
            .offset(x: effectiveCenter - sliderWidth / 2,
                    y: (Self.height - sliderHeight) / 2)
    }

    private func segment(_ item: GlassTabBar.Item, index: Int) -> some View {
        let isPreview = index == previewIndex
        // Under the lens the covered segment magnifies, as in the
        // system tab bar; the rest recede.
        let emphasized = lensActive && isPreview
        return HStack(spacing: 5) {
            Image(systemName: item.icon)
                .font(.system(size: 14,
                              weight: isPreview ? .bold : .semibold))
            Text(item.title)
                .font(.system(size: 15,
                              weight: isPreview ? .bold : .medium))
                .lineLimit(1)
        }
        // Selected label near-black bold per user direction (near
        // white in dark mode so it stays readable); unselected
        // secondary. The glass is fully transparent, so the label
        // contrast carries the selection.
        .foregroundStyle(isPreview
                         ? AnyShapeStyle(colorScheme == .dark
                                         ? Color(white: 0.92)
                                         : Color(white: 0.08))
                         : AnyShapeStyle(Color.secondary))
        .frame(width: Self.segmentWidth, height: Self.height - Self.inset * 2)
        .scaleEffect(reduceMotion ? 1
                     : emphasized ? 1.18
                     : lensActive ? 0.94 : 1)
        .opacity(lensActive && !isPreview ? 0.75 : 1)
        // The label's own staggered spring; the lens above it keeps
        // the container-level phase/centre animations.
        .animation(labelSpring, value: lensActive)
        .animation(labelSpring, value: previewIndex)
        .accessibilityHidden(true)
    }

    private var lensGesture: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .onChanged { value in
                if !lensActive {
                    // The lens forms over the pressed segment, so a
                    // press on another page previews it before release.
                    let pressed = index(for: value.startLocation.x)
                    dragStartCenter = segmentCenter(pressed)
                    maxDragDistance = 0
                    dragVisitedOther = pressed != selectedIndex
                    lastDragLocationX = value.location.x
                    lastDragTime = value.time
                    // A press away from the selection flies the lens
                    // there; seed the stretch so the flight elongates
                    // and relaxes on arrival, like a fast drag does.
                    dragVelocity = pressed == selectedIndex || reduceMotion
                        ? 0
                        : (pressed > selectedIndex ? 950 : -950)
                    lensActive = true
                    scheduleVelocityDecay()
                } else if let lastX = lastDragLocationX,
                          let lastTime = lastDragTime {
                    // Manual velocity (DragGesture.Value.velocity is
                    // iOS 17+; deployment is iOS 16), exponentially
                    // smoothed so one jittery sample cannot spike the
                    // stretch.
                    let dt = value.time.timeIntervalSince(lastTime)
                    if dt > 0.001 {
                        let instant = min(max(
                            (value.location.x - lastX) / CGFloat(dt),
                            -2500), 2500)
                        dragVelocity += (instant - dragVelocity) * 0.4
                    }
                    lastDragLocationX = value.location.x
                    lastDragTime = value.time
                    scheduleVelocityDecay()
                }
                maxDragDistance = max(maxDragDistance,
                                      abs(value.translation.width))
                // Raw centre, unclamped: displayedCenter adds the
                // magnetic pull and the end rubber band.
                lensCenter = dragStartCenter + value.translation.width
                if previewIndex != selectedIndex { dragVisitedOther = true }
            }
            .onEnded { _ in
                let wasTap = maxDragDistance < 10
                var target = previewIndex
                if !wasTap, !reduceMotion,
                   !(dragVisitedOther && target == selectedIndex) {
                    // Momentum projection: a flick released short of
                    // the boundary still carries into the next
                    // segment; capped at half a segment so it can
                    // never skip one. Dragging back onto the current
                    // segment projects within it, so the release just
                    // rebounds home without switching or re-selecting.
                    let projected = effectiveCenter
                        + min(max(dragVelocity * 0.06,
                                  -Self.segmentWidth / 2),
                              Self.segmentWidth / 2)
                    target = index(for: projected)
                }
                velocityGeneration += 1
                dragVisitedOther = false
                dragVelocity = 0
                lastDragLocationX = nil
                lastDragTime = nil
                lensActive = false
                lensCenter = nil
                if tabs[target] != selection {
                    onSelect(tabs[target])
                } else if wasTap {
                    onReselect(selection)
                }
            }
    }

    /// No onChanged fires while the finger holds still, so without
    /// this a fast drag stopped mid-press would freeze the lens in
    /// its stretched shape. After ~90ms without movement the stretch
    /// springs back to round; newer input invalidates the task.
    private func scheduleVelocityDecay() {
        guard !reduceMotion else { return }
        velocityGeneration += 1
        let generation = velocityGeneration
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 90_000_000)
            guard generation == velocityGeneration, lensActive,
                  dragVelocity != 0 else { return }
            withAnimation(reduceMotion ? .easeOut(duration: 0.15)
                                       : .spring(response: 0.32,
                                                 dampingFraction: 0.70)) {
                dragVelocity = 0
            }
        }
    }
}

#endif
