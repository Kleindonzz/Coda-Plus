import SwiftUI

/// The active page supplies the same color to its system bar and window safe areas.
struct AppPageBackgroundKey: PreferenceKey {
    static var defaultValue: Color?
    static func reduce(value: inout Color?, nextValue: () -> Color?) {
        value = nextValue() ?? value
    }
}

/// A page asking the shared navigation chrome to hide its bar entirely
/// (the 探索 tab root, whose sticky title/search row replaces the bar).
/// This has to travel up as a preference: `AppNavigationBarBackground`
/// wraps every page from outside and sets the bar's toolbar visibility
/// there, and that outer setting wins over a `.toolbar(.hidden)` the
/// page applies to itself — the bar kept occupying its 44pt row and the
/// 探索 row sat a full bar height below the status bar.
struct AppNavigationBarHiddenKey: PreferenceKey {
    static var defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        value = value || nextValue()
    }
}

extension View {
    func appNavigationBarHidden(_ hidden: Bool) -> some View {
        preference(key: AppNavigationBarHiddenKey.self, value: hidden)
    }
}

private struct AppMainTitleBoundsKey: PreferenceKey {
    static var defaultValue: Anchor<CGRect>?
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

private struct AppMainTitleHiddenKey: PreferenceKey {
    static var defaultValue: Bool?
    static func reduce(value: inout Bool?, nextValue: () -> Bool?) {
        value = nextValue() ?? value
    }
}

private struct AppMainTitleHiddenEnvironmentKey: EnvironmentKey {
    static let defaultValue = false
}

/// A tab root's in-page title. Its page lays out below the navigation bar,
/// so the bar's bottom edge is the page's own top edge.
private struct AppTabRootTitleBoundsKey: PreferenceKey {
    static var defaultValue: Anchor<CGRect>?
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

private struct AppTabRootTitleKey: EnvironmentKey {
    static let defaultValue: String? = nil
}

private struct TopCapsuleActiveKey: EnvironmentKey {
    static let defaultValue = false
}

private struct PhoneLandscapeChromeKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// A turned iPhone: pages drop their navigation bar for `LandscapeChromeBar`.
    var phoneLandscapeChrome: Bool {
        get { self[PhoneLandscapeChromeKey.self] }
        set { self[PhoneLandscapeChromeKey.self] = newValue }
    }

    /// The floating top capsule replaces the tab roots' large titles.
    var topCapsuleActive: Bool {
        get { self[TopCapsuleActiveKey.self] }
        set { self[TopCapsuleActiveKey.self] = newValue }
    }

    var appMainTitleHidden: Bool {
        get { self[AppMainTitleHiddenEnvironmentKey.self] }
        set { self[AppMainTitleHiddenEnvironmentKey.self] = newValue }
    }

    /// Set on a phone tab root; `AppTabRootTitleHeader` draws it.
    var appTabRootTitle: String? {
        get { self[AppTabRootTitleKey.self] }
        set { self[AppTabRootTitleKey.self] = newValue }
    }
}

/// The large title of a phone tab root, placed first in its scrolling content.
/// UIKit's large title always sits below a full empty bar row; this one
/// starts inside that row so the gap under the status bar is smaller, and
/// the bar shows the inline title once it scrolls away, as UIKit's does.
/// Renders nothing where the system large title is used.
/// The stack holding it lifts itself with `appTabRootTitleLift`; the header
/// can't, since a view's laid-out height can't go below zero.
struct AppTabRootTitleHeader: View {
    /// Space the page already puts between the title and the next row.
    var pageGapBelow: CGFloat = 0
    @Environment(\.appTabRootTitle) private var title
    @Environment(\.topCapsuleActive) private var topCapsuleActive
    private var phoneLayout = PhonePageLayout()

    init(pageGapBelow: CGFloat = 0) {
        self.pageGapBelow = pageGapBelow
    }

    /// How far the title reaches up into the 44pt bar row.
    static let barOverlap: CGFloat = 36
    /// Every tab keeps the same gap under its title.
    static let gapBelow: CGFloat = 12

    var body: some View {
        if let title {
            Text(title)
                .font(Theme.Typography.pageTitle)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .accessibilityAddTraits(.isHeader)
                .anchorPreference(key: AppTabRootTitleBoundsKey.self, value: .bounds) { $0 }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, phoneLayout.contentInset)
                // Capsule mode: the 48pt floating capsule is taller than
                // the title line it replaces; reserve the difference so
                // the first content row clears it at rest, while scrolled
                // content still passes under the glass.
                .padding(.top, topCapsuleActive ? 14 : 0)
                .padding(.bottom, Self.gapBelow - pageGapBelow)
                .allowsHitTesting(false)
                // Capsule mode: keep the layout space, hide the title
                // itself; the floating capsule sits in its place.
                .opacity(topCapsuleActive ? 0 : 1)
                .accessibilityHidden(topCapsuleActive)
        }
    }
}

/// Lifts the stack whose first row is `AppTabRootTitleHeader` so the title
/// starts inside the navigation bar row.
private struct AppTabRootTitleLift: ViewModifier {
    let pageTopPadding: CGFloat
    @Environment(\.appTabRootTitle) private var title

    func body(content: Content) -> some View {
        content.padding(.top, title == nil ? 0 : -(AppTabRootTitleHeader.barOverlap + pageTopPadding))
    }
}

extension View {
    /// Apply outside the stack's own top padding, passed as `pageTopPadding`.
    func appTabRootTitleLift(pageTopPadding: CGFloat = 0) -> some View {
        modifier(AppTabRootTitleLift(pageTopPadding: pageTopPadding))
    }
}

extension View {
    /// Every main tab shares title sizing and the same native toolbar host.
    func appRootNavigationTitle(_ title: String) -> some View {
        modifier(AppRootNavigationTitle(title: title, tabRoot: false))
    }

    /// A tab's first page. On the phone its large title is drawn by
    /// `AppTabRootTitleHeader`, which the page puts first in its content.
    func appTabRootNavigationTitle(_ title: String) -> some View {
        modifier(AppRootNavigationTitle(title: title, tabRoot: true))
    }

    /// Mark the title itself, rather than the cover or the entire header, so
    /// wrapping, Dynamic Type and different header layouts share one boundary.
    func appMainTitle() -> some View {
        anchorPreference(key: AppMainTitleBoundsKey.self, value: .bounds) { $0 }
    }

    @ViewBuilder
    func appNavigationBarBackground() -> some View {
        modifier(AppNavigationBarBackground())
    }
}

private struct AppRootNavigationTitle: ViewModifier {
    let title: String
    let tabRoot: Bool
    #if os(iOS)
    var phoneLayout = PhonePageLayout()
    @Environment(\.phoneLandscapeChrome) private var phoneLandscapeChrome
    @Environment(\.topCapsuleActive) private var topCapsuleActive
    @Environment(\.appMainTitleHidden) private var mainTitleHidden
    private var drawsTitle: Bool { tabRoot && phoneLayout.isEnabled && !phoneLandscapeChrome }
    #endif
    #if os(macOS)
    @ObservedObject private var player = PlayerChromeState.shared
    #endif
    @Environment(\.compactWindowLayout) private var compactWindowLayout

    func body(content: Content) -> some View {
        content
            #if os(iOS)
            // Still named for pushed pages' back buttons.
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(drawsTitle ? .inline : .large)
            .environment(\.appTabRootTitle, drawsTitle ? title : nil)
            .toolbar {
                if drawsTitle {
                    ToolbarItem(placement: .principal) {
                        // Capsule mode: the floating capsule already names
                        // the page, so the inline title that normally
                        // fades in once the large title scrolls away must
                        // never appear — it landed under the capsule and
                        // doubled its label. The (invisible) principal
                        // item stays so the system title doesn't take
                        // its place; navigationTitle itself is kept for
                        // pushed pages' back buttons.
                        Text(title)
                            .font(.headline)
                            .opacity(mainTitleHidden && !topCapsuleActive ? 1 : 0)
                            .animation(.easeInOut(duration: 0.2), value: mainTitleHidden)
                            .accessibilityHidden(topCapsuleActive || !mainTitleHidden)
                    }
                }
            }
            // The bar itself stays transparent: once scrolled, the page's
            // gradient top frost (pure blur, zero tint, fading downward) shows
            // through instead of the system's flat material.
            // Hidden on every phone page, not just tab roots: an
            // automatic background on pushed pages would draw the
            // system's flat material + bottom separator line over
            // the gradient frost.
            .compatNavigationBarBackgroundHidden(phoneLayout.isEnabled && !phoneLandscapeChrome)
            #else
            .navigationTitle(compactWindowLayout ? "" : title)
            .toolbar {
                // AppKit's editor-style title moves leading when actions appear.
                // Use the standard principal item for every compact root tab.
                if compactWindowLayout && !player.showNowPlaying {
                    ToolbarItem(placement: .principal) {
                        Text(title)
                            .font(.headline)
                            .accessibilityAddTraits(.isHeader)
                    }
                }
            }
            #endif
    }
}

private struct AppNavigationBarBackground: ViewModifier {
    @State private var mainTitleHidden: Bool?
    @State private var pageBackground: Color?
    @State private var navigationBarHidden = false
    var phoneLayout = PhonePageLayout()
    @Environment(\.phoneLandscapeChrome) private var phoneLandscapeChrome
    #if os(macOS)
    @ObservedObject private var player = PlayerChromeState.shared
    #endif
    func body(content: Content) -> some View {
        titleTracking(content)
            #if os(iOS)
            .toolbarRole(.navigationStack)
            // This modifier wraps every page from outside, so its toolbar
            // visibility wins over anything the page sets on itself: a
            // forced `.visible` (and later `.automatic`) here overrode the
            // 探索 tab root's own `.hidden`, the bar kept occupying its
            // 44pt row, and the sticky 探索/search row sat a full bar
            // height below the status bar. The page therefore asks via
            // `AppNavigationBarHiddenKey` and the hiding happens here;
            // landscape hides the bar outright as before.
            .toolbar(phoneLayout.isEnabled && !phoneLandscapeChrome && !navigationBarHidden
                     ? .automatic : .hidden, for: .navigationBar)
            .compatNavigationBarBackgroundHidden(phoneLayout.isEnabled && !phoneLandscapeChrome)
            .modifier(PhoneNavigationGlass(backgroundColor: pageBackground))
            #else
            // MainWindowConfigurator controls NSToolbar visibility. Hiding the
            // SwiftUI window toolbar also removes the native window buttons
            // from a hidden-titlebar window on current macOS releases.
            .toolbar {
                if phoneLayout.isEnabled && player.showNowPlaying {
                    ToolbarItem(placement: .principal) {
                        Color.clear
                            .frame(width: 1, height: 1)
                            .accessibilityHidden(true)
                    }
                }
            }
            #endif
            .onPreferenceChange(AppPageBackgroundKey.self) { pageBackground = $0 }
    }

    private func titleTracking(_ content: Content) -> some View {
        content
            .environment(\.appMainTitleHidden, mainTitleHidden ?? false)
            .backgroundPreferenceValue(AppMainTitleBoundsKey.self) { anchor in
                GeometryReader { viewport in
                    Color.clear.preference(key: AppMainTitleHiddenKey.self,
                        value: anchor.map { viewport[$0].maxY <= viewport.safeAreaInsets.top })
                }
            }
            .backgroundPreferenceValue(AppTabRootTitleBoundsKey.self) { anchor in
                GeometryReader { viewport in
                    Color.clear.preference(key: AppMainTitleHiddenKey.self,
                        value: anchor.map { viewport[$0].maxY <= 0 })
                }
            }
            .onPreferenceChange(AppMainTitleHiddenKey.self) { mainTitleHidden = $0 }
            .onPreferenceChange(AppNavigationBarHiddenKey.self) { navigationBarHidden = $0 }
            // A retained parent page must not consume a pushed page's title,
            // nor inherit its bar-hiding request (or vice versa).
            .transformPreference(AppNavigationBarHiddenKey.self) { $0 = false }
            .transformPreference(AppMainTitleBoundsKey.self) { $0 = nil }
            .transformPreference(AppTabRootTitleBoundsKey.self) { $0 = nil }
            .transformPreference(AppMainTitleHiddenKey.self) { $0 = nil }
    }
}

#if os(iOS)
/// Decorate the system bar on every release, iOS 26 included: SwiftUI's
/// toolbar-background preference alone did not stop the system bar from
/// drawing its material and bottom separator line there, so the bar is
/// also made fully transparent in UIKit. UIKit still owns layout,
/// titles, buttons and the back gesture.
private struct PhoneNavigationGlass: ViewModifier {
    let backgroundColor: Color?
    var phoneLayout = PhonePageLayout()
    @ViewBuilder
    func body(content: Content) -> some View {
        if phoneLayout.isEnabled {
            content.background(LegacyPhoneNavigationGlass(backgroundColor: backgroundColor))
        } else { content }
    }
}

/// Style the existing navigation bar, including its status-bar extension, so
/// large titles and pushed pages keep UIKit's sizing and back gestures.
private struct LegacyPhoneNavigationGlass: UIViewControllerRepresentable {
    let backgroundColor: Color?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func makeUIViewController(context: Context) -> NavigationGlassController {
        NavigationGlassController()
    }

    func updateUIViewController(_ controller: NavigationGlassController, context: Context) {
        controller.pageBackground = backgroundColor.map { UIColor($0) }
        controller.dark = colorScheme == .dark
        controller.reduceTransparency = reduceTransparency
        controller.applyAppearance()
    }
}

private final class NavigationGlassController: UIViewController {
    var pageBackground: UIColor?
    var dark = false
    var reduceTransparency = false

    override func loadView() {
        view = UIView()
        view.isUserInteractionEnabled = false
        view.accessibilityElementsHidden = true
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        applyAppearance()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        applyAppearance()
    }

    func applyAppearance() {
        // Updates can arrive while a retained tab is off screen. Its next
        // appearance will apply its own environment without recoloring another tab.
        guard isViewLoaded, view.window != nil,
              let bar = navigationController?.navigationBar else { return }
        // Transparent in every state: the gradient top frost drawn by
        // the page (pure blur, zero tint, fading downward, invisible at the
        // top) replaces the flat ultra-thin material this used to set.
        let appearance = UINavigationBarAppearance()
        appearance.configureWithTransparentBackground()
        appearance.backgroundColor = .clear
        appearance.backgroundEffect = nil
        appearance.shadowColor = .clear
        appearance.shadowImage = UIImage()
        bar.standardAppearance = appearance
        bar.scrollEdgeAppearance = appearance
        bar.compactAppearance = appearance
        bar.compactScrollEdgeAppearance = appearance
        // Legacy properties too: a leftover shadow/background image is
        // the other way the bar draws a separator line at its bottom.
        bar.shadowImage = UIImage()
        bar.setBackgroundImage(UIImage(), for: .default)
        bar.backgroundColor = .clear
        bar.isTranslucent = true
    }
}

#endif
