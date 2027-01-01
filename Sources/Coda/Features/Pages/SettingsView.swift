import SwiftUI

/// A second-level settings page. Pushed as `Destination.settings(_:)` on every
/// platform: the main column's stack on Mac and iPad, the sheet's own on iPhone.
enum SettingsPage: Hashable {
    /// Theme and device behavior on iOS; theme and desktop lyrics on Mac.
    case general
    #if os(macOS)
    case shortcuts
    #endif
    case autoMix
    case lyrics
    case customSources
    case plugins
    case storage
    case sync
    case runLog
    case about
    case licenses
}

/// Opens a second-level settings page from a root row. Rows are plain
/// buttons driving this action: a value NavigationLink with a simultaneous
/// tap gesture (frosted-backdrop capture) stopped answering taps in the
/// grouped form, first on the label text, then on the whole row.
private struct OpenSettingsPageKey: EnvironmentKey {
    static let defaultValue: (SettingsPage) -> Void = { _ in }
}

extension EnvironmentValues {
    var openSettingsPage: (SettingsPage) -> Void {
        get { self[OpenSettingsPageKey.self] }
        set { self[OpenSettingsPageKey.self] = newValue }
    }
}

/// The settings root: account management in place, everything else one level down.
struct SettingsView: View {
    @StateObject private var accountsPresentation = MusicAccountsPresentation()
    @State private var pushedPage: SettingsPage?
    #if os(iOS)
    /// Edit mode for the Form, read by the account cards.
    @State private var editMode: EditMode = .inactive
    #endif

    var body: some View {
        // The login sheet hangs off this plain container, not the Form: a sheet on
        // the Form is rebuilt when iOS snapshots the app on the way to the
        // background, which reset a QR login the user was scanning elsewhere.
        VStack(spacing: 0) {
            settingsForm
                .accessibilityIdentifier("settingsForm")
        }
        .settingsPageBackground()
        .environment(\.openSettingsPage) { page in
            // Capture before the push covers this page: the pushed
            // page's frosted backdrop blurs it.
            FrostedBackdropStore.shared.captureNested()
            pushedPage = page
        }
        // isPresented, not item: the deployment target is iOS 16, where
        // navigationDestination(item:) does not exist yet.
        .navigationDestination(isPresented: Binding(
            get: { pushedPage != nil },
            set: { if !$0 { pushedPage = nil } }
        )) {
            SettingsPageView(page: pushedPage ?? .general)
        }
        .modifier(MusicAccountsPresenter(presentation: accountsPresentation))
    }

    private var settingsForm: some View {
        SettingsPageForm {
            MusicAccountsSection(presentation: accountsPresentation)

            Section {
                #if os(macOS)
                SettingsPageLink(page: .general, title: "外观", systemImage: "paintbrush")
                SettingsPageLink(page: .shortcuts, title: "快捷键", systemImage: "keyboard")
                #else
                SettingsPageLink(page: .general, title: "通用", systemImage: "gearshape")
                #endif
                SettingsPageLink(page: .lyrics, title: "歌词", systemImage: "quote.bubble")
                AutoMixSettingsLink()
            }

            Section {
                SettingsPageLink(page: .customSources, title: "自定义源管理", systemImage: "waveform.badge.plus")
                PluginsSettingsLink()
            }

            Section {
                SettingsPageLink(page: .storage, title: "存储空间", systemImage: "internaldrive")
                SyncSettingsLink()
            }

            Section {
                SettingsPageLink(page: .runLog, title: "运行日志", systemImage: "list.bullet.rectangle")
                SettingsPageLink(page: .about, title: "关于", systemImage: "info.circle")
            }
        }
        #if os(iOS)
        .environment(\.editMode, $editMode)
        #endif
        // Leaving settings ends any reordering.
        .onDisappear { SettingsReordering.shared.target = nil }
    }
}

/// The page behind `Destination.settings(_:)`.
struct SettingsPageView: View {
    let page: SettingsPage

    var body: some View {
        Group {
            pageContent
        }
        .settingsPageBackground(nested: true)
    }

    @ViewBuilder
    private var pageContent: some View {
        switch page {
        case .general: GeneralSettingsPage()
        #if os(macOS)
        case .shortcuts: ShortcutSettingsView()
        #endif
        case .autoMix: AutoMixSettingsPage()
        case .lyrics: LyricsSettingsPage()
        case .customSources: CustomSourcesSettingsPage()
        case .plugins: PluginsView()
        case .storage: StorageSettingsPage()
        case .sync: SyncSettingsPage()
        case .runLog: RunLogView()
        case .about: AboutSettingsPage()
        case .licenses: OpenSourceLicensesView()
        }
    }
}

// MARK: - Root rows

/// A root row that opens a settings page, with an optional state on the trailing side.
struct SettingsPageLink<Status: View>: View {
    let page: SettingsPage
    let title: LocalizedStringKey
    let systemImage: String
    @ViewBuilder var status: Status
    @Environment(\.openSettingsPage) private var openSettingsPage

    var body: some View {
        Button {
            openSettingsPage(page)
        } label: {
            HStack {
                Label(title, systemImage: systemImage)
                Spacer()
                status.foregroundStyle(.secondary)
                #if os(iOS)
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.tertiary)
                #endif
            }
            .foregroundStyle(.primary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pageFormNavigationRow()
    }
}

extension SettingsPageLink where Status == EmptyView {
    init(page: SettingsPage, title: LocalizedStringKey, systemImage: String) {
        self.init(page: page, title: title, systemImage: systemImage) { EmptyView() }
    }
}

private struct AutoMixSettingsLink: View {
    @EnvironmentObject private var settings: SettingsManager

    var body: some View {
        SettingsPageLink(page: .autoMix, title: "AutoMix", systemImage: "point.topleft.down.to.point.bottomright.curvepath") {
            Text(settings.automixEnabled ? "已开启" : "已关闭")
        }
    }
}

/// Flags a sync problem, or plugins waiting for approval, that only the page itself can resolve.
private struct SyncSettingsLink: View {
    @ObservedObject private var sync = SyncService.shared
    @ObservedObject private var plugins = PluginManager.shared

    var body: some View {
        SettingsPageLink(page: .sync, title: "iCloud 同步", systemImage: "icloud") {
            if sync.errorMessage != nil || (sync.connected && !plugins.pluginsAwaitingApproval.isEmpty) {
                Image(systemName: "exclamationmark.circle.fill")
                    .foregroundStyle(.orange)
                    .accessibilityLabel("需要处理")
            }
            Text(sync.enabled ? "已开启" : "已关闭")
        }
    }
}

// MARK: - Pages

/// The grouped form shared by the settings root and its pages.
private struct SettingsPageForm<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        Form {
            Group { content }
                .pageFormRows()
        }
        .pageFormStyle()
        .nativeTabBarScrolling()
    }
}

/// Names a page above its first section on Mac, where the window hides the
/// navigation title; iOS already shows it in the navigation bar.
struct SettingsPageHeader: View {
    let title: LocalizedStringKey

    init(_ title: LocalizedStringKey) { self.title = title }

    var body: some View {
        #if os(macOS)
        Text(title)
        #endif
    }
}

private extension View {
    func settingsPageTitle(_ title: LocalizedStringKey) -> some View {
        navigationTitle(title)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
    }
}

private struct GeneralSettingsPage: View {
    @EnvironmentObject private var settings: SettingsManager

    var body: some View {
        #if os(macOS)
        SettingsPageForm {
            Section("外观") {
                themePicker
            }
            Section {
                FrostedPageSettingsSection()
            } header: {
                Text("页面毛玻璃")
            } footer: {
                Text("控制推入页面透出上一级页面的模糊程度与不透明度，拖动立即生效；系统开启「降低透明度」时页面保持不透明。")
            }
            Section {
                Toggle("系统歌曲播放通知栏", isOn: $settings.systemNowPlayingEnabled)
                Toggle("相似推荐续播", isOn: $settings.similarAutoPlayEnabled)
                autoPlayPicker
            } header: {
                Text("播放")
            } footer: {
                Text("开启后，系统通知中心与控制中心会显示正在播放的歌曲封面、歌名和歌手，并提供上一首、播放/暂停、下一首按钮。\n\(autoPlayFooter)")
            }
            Section {
                Toggle("动态封面", isOn: $settings.motionCoverEnabled)
                if settings.motionCoverEnabled {
                    motionCoverNetworkPicker
                }
            } header: {
                Text("实验性功能")
            } footer: {
                Text("用歌手与专辑名在 Apple Music 网页匹配动态封面，封面流居中的封面会自动播放。每张专辑的视频约 10 MB，仅下载一次，低数据模式下不下载。匹配不到时显示静态封面。")
            }
        }
        .settingsPageTitle("外观")
        #else
        SettingsPageForm {
            Section { themePicker }
            if UIDevice.current.userInterfaceIdiom == .phone {
                Section {
                    Picker("底栏样式", selection: $settings.bottomBarStyle) {
                        ForEach(BottomBarStyle.allCases) { style in
                            Text(style.displayName).tag(style)
                        }
                    }
                    Picker("顶部样式", selection: $settings.topBarStyle) {
                        ForEach(TopBarStyle.allCases) { style in
                            Text(style.displayName).tag(style)
                        }
                    }
                } footer: {
                    Text("滚动收缩：滚动时底栏收起为推荐与播放条。Safari：左推荐、右音乐库，中间播放胶囊上划进探索、左右滑切歌、点按进播放页。顶部样式选「悬浮顶栏胶囊」时，推荐/探索/音乐库顶部改为悬浮液态玻璃胶囊切换，可点按或拖动。仅竖屏生效。")
                }
            }
            Section {
                FrostedPageSettingsSection()
            } header: {
                Text("页面毛玻璃")
            } footer: {
                Text("控制推入页面透出上一级页面的模糊程度与不透明度，拖动立即生效；系统开启「降低透明度」时页面保持不透明。")
            }
            Section {
                CustomBackgroundSettingsSection()
            } header: {
                Text("自定义背景")
            } footer: {
                Text("竖屏时作为页面背景，横屏恢复系统底色；浅色与深色共用同一张图片，设置页保持不透明。")
            }
            Section {
                toggle("相似推荐续播", detail: "待播清单没有下一首时，自动添加与当前歌曲相似的推荐继续播放", isOn: $settings.similarAutoPlayEnabled)
                autoPlayPicker
            } header: {
                Text("播放")
            } footer: {
                Text(autoPlayFooter)
            }
            Section {
                toggle("播放页常亮", detail: "停留在播放页时屏幕不会自动锁定", isOn: $settings.keepNowPlayingAwake)
                toggle("允许与其他应用同时播放", detail: "锁屏、控制中心与车载将不显示播放的歌曲", isOn: $settings.mixWithOtherApps)
                if UIDevice.current.userInterfaceIdiom == .phone {
                    toggle("摇一摇切换横竖屏", detail: "开启系统竖排方向锁定时也可切换", isOn: $settings.shakeToRotate)
                }
            }
            Section {
                toggle("动态封面", detail: "用歌手与专辑名在 Apple Music 网页匹配动态封面，在播放页大封面与封面流居中封面中自动播放", isOn: $settings.motionCoverEnabled)
                if settings.motionCoverEnabled {
                    motionCoverNetworkPicker
                }
            } header: {
                Text("实验性功能")
            } footer: {
                Text("每张专辑的视频约 10 MB，仅下载一次，低数据模式下不下载。已下载的动态封面不受网络选项影响。匹配不到时显示静态封面。")
            }
        }
        .settingsPageTitle("通用")
        #endif
    }

    private var autoPlayPicker: some View {
        Picker("自动播放", selection: $settings.autoPlayMode) {
            ForEach(AutoPlayMode.allCases) { mode in
                Text(mode.displayName).tag(mode)
            }
        }
        .accessibilityIdentifier("autoPlayMode")
    }

    private var autoPlayFooter: String {
        String(localized: "打开应用时自动继续播放上次暂停的歌曲：「首次进入」只在应用启动后第一次进入时触发，「每次打开」在每次回到应用时都会触发。正在播放或没有歌曲时不会触发，播放失败会自动重试。")
    }

    private var motionCoverNetworkPicker: some View {
        Picker("动态封面使用网络", selection: $settings.motionCoverNetwork) {
            ForEach(MotionCoverNetwork.allCases) { network in
                Text(network.displayName).tag(network)
            }
        }
    }

    private var themePicker: some View {
        Picker("主题", selection: $settings.appearance) {
            ForEach(AppAppearance.allCases) { appearance in
                Text(appearance.displayName).tag(appearance)
            }
        }
    }

    #if os(iOS)
    private func toggle(_ title: LocalizedStringKey, detail: LocalizedStringKey, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            VStack(alignment: .leading, spacing: Theme.Spacing.tight) {
                Text(title)
                Text(detail)
                    .font(Theme.Typography.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityLabel(title)
        .accessibilityHint(detail)
    }
    #endif
}

/// All lyrics options in one place: the iOS auto-fullscreen switch, what
/// the lyrics page shows, and the bottom-bar / desktop lyric lines.
private struct LyricsSettingsPage: View {
    @EnvironmentObject private var settings: SettingsManager

    var body: some View {
        SettingsPageForm {
            #if os(iOS)
            Section {
                toggle("歌词自动全屏", detail: "歌词页播放中无操作 3 秒后自动收起播放控件，歌词占满全屏；关掉后控件常显", isOn: $settings.lyricsAutoFullscreen)
            } header: {
                Text("歌词页")
            } footer: {
                Text("关掉后仍可点按歌词空白处或滑动浏览歌词手动收起控件，再点按恢复。")
            }
            #endif
            Section {
                toggle("歌词翻译", detail: "在歌词行下方显示翻译（歌词带翻译时）", isOn: $settings.showLyricsTranslation)
                Picker("日语歌词注音", selection: $settings.lyricsAnnotation) {
                    Text(LyricsAnnotation.off.displayName).tag(LyricsAnnotation.off)
                    Text(LyricsAnnotation.romaji.displayName).tag(LyricsAnnotation.romaji)
                }
            } header: {
                Text("显示")
            }
            Section {
                toggle("底栏歌词", detail: "在底部播放条的歌手名位置显示当前歌词行", isOn: $settings.showBottomBarLyrics)
                #if os(macOS)
                Toggle("桌面歌词", isOn: $settings.showDesktopLyrics)
                if settings.showDesktopLyrics {
                    Toggle("桌面歌词水平居中", isOn: $settings.desktopLyricsCentered)
                }
                #endif
            } header: {
                Text("其他位置")
            } footer: {
                #if os(macOS)
                Text("桌面歌词在屏幕上悬浮显示当前歌词，可拖动调整位置。")
                #endif
            }
        }
        .settingsPageTitle("歌词")
    }

    private func toggle(_ title: LocalizedStringKey, detail: LocalizedStringKey, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            VStack(alignment: .leading, spacing: Theme.Spacing.tight) {
                Text(title)
                Text(detail)
                    .font(Theme.Typography.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityLabel(title)
        .accessibilityHint(detail)
    }
}

private struct AutoMixSettingsPage: View {
    var body: some View {
        SettingsPageForm { AutoMixSettingsSection() }
            .settingsPageTitle("AutoMix")
    }
}

private struct CustomSourcesSettingsPage: View {
    @StateObject private var presentation = CustomSourcesPresentation()
    @StateObject private var fileImporter = FilePicker()

    var body: some View {
        // Alerts hang off the container, not the Form, so they survive List updates.
        VStack(spacing: 0) {
            SettingsPageForm { CustomSourcesSection(presentation: presentation) }
                .filePickerHost(fileImporter)
        }
        .modifier(CustomSourcesPresenter(presentation: presentation))
        .settingsPageTitle("自定义源管理")
    }
}

private struct StorageSettingsPage: View {
    @StateObject private var model = StorageSpaceModel()
    @State private var pendingDeletion: StorageItem?
    @State private var automaticLimitMB: Int?
    @Environment(\.openDestination) private var openDestination

    var body: some View {
        SettingsPageForm {
            // On iPhone the sheet's openDestination closes settings first.
            StorageSpaceSections(model: model, pendingDeletion: $pendingDeletion,
                                 automaticLimitMB: automaticLimitMB) {
                openDestination(.downloaded)
            }
        }
        .storageSpaceHost(model: model, pendingDeletion: $pendingDeletion, automaticLimitMB: $automaticLimitMB)
        .settingsPageTitle("存储空间")
    }
}

private struct SyncSettingsPage: View {
    @StateObject private var fileImporter = FilePicker()

    var body: some View {
        SettingsPageForm { SyncSettingsSection() }
            .filePickerHost(fileImporter)
            .settingsPageTitle("iCloud 同步")
    }
}

private struct AboutSettingsPage: View {
    @State private var showsDisclaimer = false

    var body: some View {
        SettingsPageForm { AboutSections(showsDisclaimer: $showsDisclaimer) }
            .sheet(isPresented: $showsDisclaimer) { DisclaimerView() }
            .settingsPageTitle("关于")
    }
}
