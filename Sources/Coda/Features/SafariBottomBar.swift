import SwiftUI

#if os(iOS)
/// The Safari-style bottom bar for iPhone portrait, chosen in Settings
/// （底栏样式） in place of the scroll-collapsing tab bar:
///
///     [推荐]  [ cover  title / artist   play next      ]  [音乐库]
///
/// The circles go to 推荐 / 音乐库 (tapping the current one pops it to its
/// root, as re-tapping a tab does). The center capsule is the mini player:
/// tap opens the player page, swipe left/right skips tracks (next also
/// has a button; previous is swipe-only), and swipe up opens 探索 — the one tab with no circle of
/// its own. It never collapses
/// on scroll; landscape keeps `LandscapeChromeBar` and iPad its own chrome.
struct SafariBottomBar: View {
    /// The tab on show, so its circle can carry the selected tint. 探索
    /// selects neither circle.
    let selection: IOSTab
    var transitionNamespace: Namespace.ID? = nil
    let onSelect: (IOSTab) -> Void
    let onReselect: (IOSTab) -> Void

    /// The capsule stands taller than the mini player; the circles keep
    /// the mini player's height (and diameter), so the extra row height
    /// and the tighter spacing both go to the capsule's width.
    static var height: CGFloat { Theme.Layout.FloatingChrome.safariCapsuleHeight }
    private static var circleDiameter: CGFloat { Theme.Layout.FloatingChrome.miniPlayerHeight }

    var body: some View {
        HStack(spacing: 8) {
            circle(tab: .home, label: "推荐") {
                Image(systemName: "house")
                    .font(.system(size: 21, weight: .semibold))
                    .symbolVariant(.fill)
            }

            IOSMiniPlayerBar(
                presentation: .safariCapsule,
                onSwipeUp: { select(.search) },
                transitionNamespace: transitionNamespace
            )
            .frame(height: Self.height)
            .frame(maxWidth: .infinity)

            circle(tab: .library, label: "音乐库") {
                LibraryStackIcon()
                    .frame(width: 26, height: 26)
            }
        }
        .padding(.horizontal, Theme.Layout.FloatingChrome.horizontalMargin)
        .padding(.bottom, Theme.Layout.FloatingChrome.bottomMargin)
    }

    private func select(_ tab: IOSTab) {
        if selection == tab { onReselect(tab) } else { onSelect(tab) }
    }

    /// One floating glass circle. The explicit circular hit shape keeps
    /// the whole disc tappable on iOS 16, where the legacy glass ignores
    /// hits and a plain button would only answer on the glyph strokes.
    private func circle<Icon: View>(
        tab: IOSTab,
        label: LocalizedStringKey,
        @ViewBuilder icon: () -> Icon
    ) -> some View {
        Button {
            select(tab)
        } label: {
            icon()
                .foregroundStyle(selection == tab
                                 ? AnyShapeStyle(Theme.accent)
                                 : AnyShapeStyle(Color.primary.opacity(0.8)))
                .frame(width: Self.circleDiameter, height: Self.circleDiameter)
                .modifier(FloatingGlassSurface(shape: Circle(), interactive: true))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(selection == tab ? .isSelected : [])
    }
}
#endif
