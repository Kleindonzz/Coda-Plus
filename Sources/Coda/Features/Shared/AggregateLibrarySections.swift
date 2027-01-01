import SwiftUI

extension AggregateMode {
    /// 「我喜欢」 leads, then the lists the user made, then the saved ones.
    func orderedPlaylists(of provider: MusicProvider, likedID: Int?) -> [PlaylistSummary] {
        let all = playlists(of: provider)
        let isLiked = { (playlist: PlaylistSummary) in playlist.isLikedSongsList || playlist.id == likedID }
        let rest = all.filter { !isLiked($0) }
        return all.filter(isLiked) + rest.filter { isCreated($0, on: provider) } + rest.filter { !isCreated($0, on: provider) }
    }
}

/// The order the user dragged the library's playlists into, kept on this device.
enum LibraryPlaylistOrder {
    static let storageKey = "libraryPlaylistOrder"

    static func decode(_ stored: String) -> [String] {
        stored.split(separator: "\n").map(String.init)
    }

    static func encode(_ ids: [String]) -> String { ids.joined(separator: "\n") }

    /// Lists the user has not placed yet (new ones, or a platform signed in later)
    /// lead in the default order; the rest follow the saved order.
    static func apply(_ stored: [String], to entries: [LibraryPlaylistEntry]) -> [LibraryPlaylistEntry] {
        guard !stored.isEmpty else { return entries }
        let rank = Dictionary(stored.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        let unplaced = entries.filter { rank[$0.id] == nil }
        let placed = entries.filter { rank[$0.id] != nil }.sorted { rank[$0.id]! < rank[$1.id]! }
        return unplaced + placed
    }
}

/// How the library lays out its playlists; the user picks it on the page.
enum LibraryPlaylistLayout: String, CaseIterable, Identifiable {
    /// Every platform's lists in one grid.
    case merged
    /// One horizontally scrolling row per platform.
    case byPlatform

    static let storageKey = "libraryPlaylistLayout"

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .merged: "合并显示"
        case .byPlatform: "按平台分组"
        }
    }

    var systemImage: String {
        switch self {
        case .merged: "square.grid.2x2"
        case .byPlatform: "rectangle.grid.1x2"
        }
    }
}

/// Every playlist of one platform, as a grid.
struct PlatformPlaylistsView: View {
    let provider: MusicProvider
    @EnvironmentObject private var account: AccountStore
    @ObservedObject private var mode = AggregateMode.shared
    @AppStorage(LibraryPlaylistOrder.storageKey) private var storedOrder = ""
    @AppStorage(LibraryPlaylistVisibility.storageKey) private var storedHidden = ""

    var body: some View {
        let likedID = provider == account.provider ? account.likedSongsPlaylist?.id : nil
        let entries = mode.orderedPlaylists(of: provider, likedID: likedID)
            .map { LibraryPlaylistEntry(playlist: $0, provider: provider) }
        // The order and visibility the user set on the library page, within this platform.
        let ordered = LibraryPlaylistOrder.apply(LibraryPlaylistOrder.decode(storedOrder), to: entries)
        let playlists = LibraryPlaylistVisibility.visible(
            ordered, hidden: LibraryPlaylistVisibility.decode(storedHidden), id: \.id).map(\.playlist)
        ScenePreservingScrollView {
            VStack(spacing: Theme.Spacing.section) {
                if playlists.isEmpty && mode.loadingProviders.contains(provider) {
                    MusicLibraryCardLoadingView()
                } else if let error = mode.libraries[provider]?.error, playlists.isEmpty {
                    ErrorStateView(message: error) { Task { await mode.refresh(force: true) } }
                } else if playlists.isEmpty {
                    EmptyStateView(icon: "music.note.list", title: "暂无歌单")
                        .frame(maxWidth: .infinity, minHeight: 300)
                } else {
                    CardGrid {
                        ForEach(playlists) { playlist in
                            NavigationLink(value: Destination.playlist(playlist.id)) {
                                PlaylistCoverCard(playlist: playlist, badge: provider,
                                                  badgeLabel: String(localized: "\(playlist.trackCount) 首"))
                            }
                            .buttonStyle(.interactiveCard)
                            .homeCoverPlayButton(context: .playlist(id: playlist.id, name: playlist.name), title: playlist.name)
                            .coverLongPressMenu(context: .playlist(id: playlist.id, name: playlist.name))
                        }
                    }
                    .padding(.horizontal, Theme.Layout.contentInset)
                }
                PlayerClearanceSpacer()
            }
            .padding(.top, Theme.Spacing.component)
        }
        .loadingCrossfade(playlists.isEmpty && mode.loadingProviders.contains(provider))
        .navigationTitle(provider.name)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }
}

/// One playlist of the merged library: a platform's, or one of Coda's own.
struct LibraryPlaylistEntry: Identifiable {
    let playlist: PlaylistSummary
    /// Nil for a Coda local playlist.
    let provider: MusicProvider?
    /// Set for a Coda local playlist.
    let codaID: UUID?

    init(playlist: PlaylistSummary, provider: MusicProvider) {
        self.playlist = playlist
        self.provider = provider
        codaID = nil
    }

    init(coda: CodaPlaylist) {
        playlist = coda.summary
        provider = nil
        codaID = coda.id
    }

    var isCoda: Bool { codaID != nil }
    var id: String {
        if let codaID { return "coda:\(codaID.uuidString)" }
        return "\(provider?.rawValue ?? ""):\(playlist.id)"
    }
}

/// iOS cover play button for a library playlist card: platform lists play by
/// context, Coda local lists play their stored tracks by source.
private struct LibraryCardPlayButton: ViewModifier {
    let entry: LibraryPlaylistEntry

    @ViewBuilder
    func body(content: Content) -> some View {
        if let codaID = entry.codaID {
            content.coverPlayButton(title: entry.playlist.name, source: .codaPlaylist(codaID)) {
                guard let playlist = CodaPlaylistStore.shared.playlist(codaID),
                      !playlist.tracks.isEmpty else {
                    ToastCenter.shared.show(String(localized: "暂无可播放歌曲"))
                    return
                }
                PlayerService.shared.play(tracks: playlist.tracks, source: .codaPlaylist(codaID))
            }
        } else {
            content.homeCoverPlayButton(
                context: .playlist(id: entry.playlist.id, name: entry.playlist.name),
                title: entry.playlist.name)
        }
    }
}

/// Every signed-in platform's playlists, in one grid or one shelf per platform as the
/// user chooses, under a row that reorders them and creates a new one on a chosen platform.
struct AggregateLibrarySections: View {
    @EnvironmentObject private var account: AccountStore
    @ObservedObject private var mode = AggregateMode.shared
    @ObservedObject private var collections = AggregateCollections.shared
    @ObservedObject private var coda = CodaPlaylistStore.shared
    @Environment(\.openDestination) private var openDestination
    var sectionSpacing: CGFloat = Theme.Spacing.control
    /// The enclosing List already insets its section contents.
    var insetsHeaders = true
    @AppStorage(LibraryPlaylistOrder.storageKey) private var storedOrder = ""
    @AppStorage(LibraryPlaylistVisibility.storageKey) private var storedHidden = ""
    @AppStorage(LibraryPlaylistLayout.storageKey) private var layout = LibraryPlaylistLayout.merged
    @State private var isReordering = false
    @State private var renaming: LibraryPlaylistEntry?
    @State private var renameText = ""
    @State private var removing: LibraryPlaylistEntry?
    /// "coda" for a local playlist, otherwise the platform's raw value.
    @State private var creatingFor: String?
    @State private var newPlaylistName = ""
    @State private var transferRequest: PlaylistTransferRequest?
    @State private var isLoadingTransfer = false

    private var hiddenIDs: Set<String> { LibraryPlaylistVisibility.decode(storedHidden) }

    private var inset: CGFloat { insetsHeaders ? Theme.Layout.contentInset : 0 }

    var body: some View {
        playlistSection
        if !collections.albums.isEmpty { albumSection }
    }

    // MARK: - Playlists

    private var playlistSection: some View {
        let entries = LibraryPlaylistOrder.apply(LibraryPlaylistOrder.decode(storedOrder), to: defaultEntries)
        let visible = LibraryPlaylistVisibility.visible(entries, hidden: hiddenIDs, id: \.id)
        return VStack(alignment: .leading, spacing: sectionSpacing) {
            controls(count: visible.count, hiddenCount: entries.count - visible.count,
                     totalCount: entries.count)
                .padding(.horizontal, inset)
            Group {
                if layout == .byPlatform {
                    platformShelves(all: entries, visible: visible)
                } else if visible.isEmpty {
                    emptyState(allHidden: !entries.isEmpty)
                } else {
                    CardGrid {
                        ForEach(visible) { entry in
                            playlistCard(entry)
                        }
                    }
                    .padding(.horizontal, inset)
                }
            }
            .alert("重命名歌单", isPresented: Binding(get: { renaming != nil },
                                                 set: { if !$0 { renaming = nil } })) {
                TextField("歌单名称", text: $renameText)
                Button("保存") { if let entry = renaming { rename(entry) } }
                Button("取消", role: .cancel) {}
            }
            .confirmationDialog(removing.map { removalTitle($0) } ?? "",
                                isPresented: Binding(get: { removing != nil },
                                                     set: { if !$0 { removing = nil } }),
                                titleVisibility: .visible,
                                presenting: removing) { entry in
                Button(isOwn(entry) ? "删除歌单" : "取消收藏", role: .destructive) { remove(entry) }
                Button("取消", role: .cancel) {}
            } message: { entry in
                Text(entry.isCoda ? "「\(entry.playlist.name)」将从本机删除，各平台的歌曲不受影响。"
                     : isOwn(entry) ? "「\(entry.playlist.name)」将从\(entry.provider?.name ?? "")账号中删除。"
                                  : "「\(entry.playlist.name)」将从\(entry.provider?.name ?? "")的收藏中移除。")
            }
            // Each platform's shelf says its own failure.
            if layout == .merged { failures }
        }
        .accessibilityElement(children: .contain)
        .alert("新建歌单", isPresented: Binding(get: { creatingFor != nil },
                                             set: { if !$0 { creatingFor = nil } })) {
            TextField("歌单名称", text: $newPlaylistName)
            Button("创建") {
                if creatingFor == "coda" {
                    createCodaPlaylist()
                } else if let provider = creatingFor.flatMap(MusicProvider.init(rawValue:)) {
                    createPlaylist(on: provider)
                }
            }
            Button("取消", role: .cancel) { newPlaylistName = "" }
        } message: {
            Text(creatingFor == "coda" ? String(localized: "Coda 歌单 · 保存在本机")
                 : creatingFor.flatMap(MusicProvider.init(rawValue:))?.name ?? "")
        }
        .sheet(isPresented: $isReordering) {
            LibraryPlaylistOrderSheet(entries: entries, hidden: hiddenIDs,
                                      showsPlatform: showsPlatformBadges) { ordered, hidden in
                if let ordered { storedOrder = LibraryPlaylistOrder.encode(ordered.map(\.id)) }
                storedHidden = LibraryPlaylistVisibility.encode(hidden)
            }
        }
        .sheet(item: $transferRequest) { request in
            PlaylistTransferSheet(request: request)
        }
    }

    private func open(_ entry: LibraryPlaylistEntry) {
        if let codaID = entry.codaID {
            openDestination(.codaPlaylist(codaID))
        } else {
            openDestination(.playlist(entry.playlist.id))
        }
    }

    private func playlistCard(_ entry: LibraryPlaylistEntry) -> some View {
        Button { open(entry) } label: {
            if entry.isCoda {
                // No platform badge, and no cover lookup for a local list.
                CoverCardBody(coverURL: entry.playlist.coverURL?.resizedImageURL(384),
                              playlistID: nil, title: entry.playlist.name,
                              subtitle: String(localized: "\(entry.playlist.trackCount) 首 · Coda 歌单"),
                              reservesTitleSpace: true)
            } else {
                // The platform icon and song count share the cover's corner mark.
                PlaylistCoverCard(playlist: entry.playlist, badge: entry.provider,
                                  badgeLabel: String(localized: "\(entry.playlist.trackCount) 首"))
            }
        }
        .buttonStyle(.interactiveCard)
        .modifier(LibraryCardPlayButton(entry: entry))
        .contextMenu { playlistMenu(entry) }
    }

    // MARK: - By platform

    /// One shelf per signed-in platform, keeping the user's order within each.
    /// A platform whose playlists are all hidden gets no shelf and no title;
    /// Coda's own playlists form a shelf of their own under the same rule.
    private func platformShelves(all: [LibraryPlaylistEntry],
                                 visible: [LibraryPlaylistEntry]) -> some View {
        let providers = mode.providers.filter { provider in
            LibraryPlaylistVisibility.showsShelf(
                total: all.filter { $0.provider == provider }.count,
                visible: visible.filter { $0.provider == provider }.count)
        }
        let codaVisible = visible.filter(\.isCoda)
        let showsCoda = LibraryPlaylistVisibility.showsShelf(
            total: all.filter(\.isCoda).count, visible: codaVisible.count)
            && !all.filter(\.isCoda).isEmpty
        return VStack(alignment: .leading, spacing: Theme.Spacing.section) {
            if providers.isEmpty && !showsCoda {
                emptyState(allHidden: !all.isEmpty)
            }
            ForEach(providers) { provider in
                platformShelf(provider, entries: visible.filter { $0.provider == provider })
            }
            if showsCoda {
                VStack(alignment: .leading, spacing: sectionSpacing) {
                    SectionHeader(title: "Coda 歌单", subtitle: "\(codaVisible.count)")
                        .padding(.horizontal, inset)
                    HomeCoverShelf(items: codaVisible, cardWidth: Theme.Layout.cardSize, rows: 1) { entry in
                        playlistCard(entry)
                    }
                }
                .accessibilityElement(children: .contain)
            }
        }
    }

    private func platformShelf(_ provider: MusicProvider, entries: [LibraryPlaylistEntry]) -> some View {
        let error = mode.libraries[provider]?.error
        return VStack(alignment: .leading, spacing: sectionSpacing) {
            PlatformSectionHeader(provider: provider, count: entries.count) {
                openDestination(.platformPlaylists(provider))
            }
            .padding(.horizontal, inset)
            if entries.isEmpty {
                Group {
                    if mode.loadingProviders.contains(provider) {
                        ProgressView()
                    } else if let error {
                        HStack(spacing: Theme.Spacing.small) {
                            Text(error).lineLimit(2)
                            Button("重试") { Task { await mode.refresh(force: true) } }
                        }
                    } else {
                        Text("暂无歌单")
                    }
                }
                .font(Theme.Typography.secondary)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 120)
            } else {
                HomeCoverShelf(items: entries, cardWidth: Theme.Layout.cardSize, rows: 1) { entry in
                    playlistCard(entry)
                }
                if let error {
                    HStack(spacing: Theme.Spacing.small) {
                        Text(error).lineLimit(2).foregroundStyle(.secondary)
                        Button("重试") { Task { await mode.refresh(force: true) } }
                    }
                    .font(Theme.Typography.secondary)
                    .padding(.horizontal, inset)
                }
            }
        }
        .accessibilityElement(children: .contain)
    }

    /// Marks tell the platforms apart only once there is more than one.
    private var showsPlatformBadges: Bool { mode.providers.count > 1 }

    /// Every platform's 「我喜欢」, then the lists the user made (Coda's own
    /// among them), then the saved ones.
    private var defaultEntries: [LibraryPlaylistEntry] {
        let all = mode.providers.flatMap { provider in
            mode.orderedPlaylists(of: provider, likedID: likedID(of: provider))
                .map { LibraryPlaylistEntry(playlist: $0, provider: provider) }
        } + coda.playlists.map(LibraryPlaylistEntry.init(coda:))
        func rank(_ entry: LibraryPlaylistEntry) -> Int {
            guard let provider = entry.provider else { return 1 }
            if entry.playlist.isLikedSongsList || entry.playlist.id == likedID(of: provider) { return 0 }
            return mode.isCreated(entry.playlist, on: provider) ? 1 : 2
        }
        let ranked = all.map { (entry: $0, rank: rank($0)) }
        return (0...2).flatMap { value in ranked.filter { $0.rank == value }.map(\.entry) }
    }

    private func likedID(of provider: MusicProvider) -> Int? {
        provider == account.provider ? account.likedSongsPlaylist?.id : nil
    }

    // MARK: - Long press

    private func isLiked(_ entry: LibraryPlaylistEntry) -> Bool {
        guard let provider = entry.provider else { return false }
        return entry.playlist.isLikedSongsList || entry.playlist.id == likedID(of: provider)
    }

    private func isOwn(_ entry: LibraryPlaylistEntry) -> Bool {
        if entry.isCoda { return true }
        guard let provider = entry.provider else { return false }
        return mode.isCreated(entry.playlist, on: provider)
    }

    private func canRename(_ entry: LibraryPlaylistEntry) -> Bool {
        if entry.isCoda { return true }
        return isOwn(entry) && !isLiked(entry) && entry.provider?.supportsPlaylistRename == true
    }

    private func canDelete(_ entry: LibraryPlaylistEntry) -> Bool {
        if entry.isCoda { return true }
        return isOwn(entry) && !isLiked(entry) && entry.provider?.supports(.playlistDeletion) == true
    }

    private func canUnsubscribe(_ entry: LibraryPlaylistEntry) -> Bool {
        !entry.isCoda && !isOwn(entry) && entry.provider?.supports(.playlistSubscriptions) == true
    }

    private func removalTitle(_ entry: LibraryPlaylistEntry) -> String {
        isOwn(entry) ? String(localized: "删除歌单？") : String(localized: "取消收藏歌单？")
    }

    private func setHidden(_ entry: LibraryPlaylistEntry, _ hidden: Bool) {
        var ids = hiddenIDs
        if hidden { ids.insert(entry.id) } else { ids.remove(entry.id) }
        storedHidden = LibraryPlaylistVisibility.encode(ids)
    }

    @ViewBuilder
    private func playlistMenu(_ entry: LibraryPlaylistEntry) -> some View {
        Button {
            if let codaID = entry.codaID, let playlist = coda.playlist(codaID) {
                PlayerService.shared.play(tracks: playlist.tracks, source: .codaPlaylist(codaID))
            } else {
                CoverFlowPlayback.shared.play(.playlist(entry.playlist.id, name: entry.playlist.name))
            }
        } label: { Label("播放", systemImage: "play") }
        Button { open(entry) } label: {
            Label("打开歌单", systemImage: "music.note.list")
        }
        Button { beginTransfer(entry) } label: {
            Label("流转歌单…", systemImage: "arrow.left.arrow.right")
        }
        .disabled(isLoadingTransfer)
        Button { setHidden(entry, true) } label: {
            Label("隐藏歌单", systemImage: "eye.slash")
        }
        if canRename(entry) || canDelete(entry) || canUnsubscribe(entry) { Divider() }
        if canRename(entry) {
            Button {
                renameText = entry.playlist.name
                renaming = entry
            } label: { Label("重命名", systemImage: "pencil") }
        }
        if canDelete(entry) {
            Button(role: .destructive) { removing = entry } label: {
                Label("删除歌单", systemImage: "trash")
            }
        } else if canUnsubscribe(entry) {
            Button(role: .destructive) { removing = entry } label: {
                Label("取消收藏", systemImage: "star.slash")
            }
        }
    }

    /// Loads the whole list, then offers it to the transfer sheet (整单流转).
    private func beginTransfer(_ entry: LibraryPlaylistEntry) {
        if let codaID = entry.codaID, let playlist = coda.playlist(codaID) {
            guard !playlist.tracks.isEmpty else {
                ToastCenter.shared.show(String(localized: "歌单暂无歌曲"))
                return
            }
            transferRequest = PlaylistTransferRequest(
                sourceName: playlist.name, tracks: playlist.tracks, excludedCodaID: codaID)
            return
        }
        guard !isLoadingTransfer else { return }
        isLoadingTransfer = true
        Task {
            defer { isLoadingTransfer = false }
            let content = PlaylistContent(playlistID: entry.playlist.id)
            await content.load(summary: entry.playlist)
            guard content.errorMessage == nil, !content.tracks.isEmpty else {
                ToastCenter.shared.show(content.errorMessage ?? String(localized: "歌单暂无歌曲"))
                return
            }
            if content.tracks.count < entry.playlist.trackCount {
                ToastCenter.shared.show(String(localized: "歌单尚未完整载入，请打开歌单后再流转"))
                return
            }
            transferRequest = PlaylistTransferRequest(
                sourceName: entry.playlist.name, tracks: content.tracks,
                excludedPlaylistID: entry.playlist.id)
        }
    }

    private func rename(_ entry: LibraryPlaylistEntry) {
        let name = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != entry.playlist.name else { return }
        if let codaID = entry.codaID {
            coda.rename(codaID, name: name)
            ToastCenter.shared.show(String(localized: "歌单已重命名"))
            return
        }
        guard let provider = entry.provider else { return }
        Task {
            do {
                // The platform API updates the library list itself.
                _ = try await MusicProviderContext.scope(provider) {
                    try await PlatformCatalogStore.shared.renamePlaylist(id: entry.playlist.id, name: name)
                }
                ToastCenter.shared.show(String(localized: "歌单已重命名"))
            } catch is CancellationError {
            } catch {
                ToastCenter.shared.show(error.localizedDescription)
            }
        }
    }

    private func remove(_ entry: LibraryPlaylistEntry) {
        if let codaID = entry.codaID {
            coda.delete(codaID)
            ToastCenter.shared.show(String(localized: "歌单已删除"))
            return
        }
        guard let provider = entry.provider else { return }
        let deleting = isOwn(entry)
        Task {
            do {
                try await MusicProviderContext.scope(provider) {
                    if deleting {
                        try await MusicLibrary.deletePlaylist(id: entry.playlist.id)
                    } else {
                        try await MusicLibrary.subscribePlaylist(id: entry.playlist.id, subscribe: false)
                    }
                }
                ToastCenter.shared.show(deleting ? String(localized: "歌单已删除") : String(localized: "已取消收藏"))
                await reloadLibrary(of: provider)
            } catch is CancellationError {
            } catch {
                ToastCenter.shared.show(error.localizedDescription)
            }
        }
    }

    /// The current platform's lists live on the account; the others on the aggregate.
    private func reloadLibrary(of provider: MusicProvider) async {
        if provider == account.provider {
            await account.refreshLibrary(force: true)
        } else {
            await mode.refresh(force: true)
        }
    }

    // MARK: - Controls

    /// Signed-in platforms a playlist can be created on, in the user's order.
    private var creatableProviders: [MusicProvider] {
        mode.providers.filter { $0.supports(.playlistCreation) }
    }

    private func controls(count: Int, hiddenCount: Int, totalCount: Int) -> some View {
        HStack(spacing: Theme.Spacing.small) {
            sortMenu(count: totalCount)

            Text("\(count) 个歌单")
                .font(Theme.Typography.secondary)
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .accessibilityHidden(true)
            if hiddenCount > 0 {
                Button {
                    isReordering = true
                } label: {
                    Label("\(hiddenCount) 个已隐藏", systemImage: "eye.slash")
                        .font(Theme.Typography.secondary)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .accessibilityLabel("\(hiddenCount) 个歌单已隐藏，点按管理显示")
                .accessibilityIdentifier("hiddenPlaylists")
            }

            Spacer(minLength: 0)

            Menu {
                Section("新建歌单") {
                    Button("Coda 歌单（本机）") {
                        newPlaylistName = ""
                        creatingFor = "coda"
                    }
                    ForEach(creatableProviders) { provider in
                        Button(provider.name) {
                            newPlaylistName = ""
                            creatingFor = provider.rawValue
                        }
                    }
                }
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.primary)
                    .frame(width: 36, height: 36)
                    .libraryGlass(in: Circle(), interactive: true)
                    .contentShape(Circle())
            }
            .modifier(BorderlessMenu())
            .help("新建歌单")
            .accessibilityLabel("新建歌单")
        }
        .aboveHorizontalScroller()
    }

    /// The order of the playlists, and whether they show as one grid or one shelf per platform.
    private func sortMenu(count: Int) -> some View {
        Menu {
            Picker("显示方式", selection: $layout) {
                ForEach(LibraryPlaylistLayout.allCases) { option in
                    Label(option.title, systemImage: option.systemImage).tag(option)
                }
            }
            .pickerStyle(.inline)
            Divider()
            Button { isReordering = true } label: {
                Label("调整顺序与显示…", systemImage: "arrow.up.arrow.down")
            }
            .disabled(count == 0)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "arrow.up.arrow.down")
                    .font(.system(size: 14, weight: .semibold))
                Text("排序")
                    .font(Theme.Typography.secondary.weight(.semibold))
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 14)
            .frame(height: 36)
            .libraryGlass(in: Capsule())
        }
        .modifier(BorderlessMenu())
        .help("排序与显示方式")
        .accessibilityLabel("排序与显示方式")
        .accessibilityValue(Text(layout.title))
    }

    // MARK: - States

    @ViewBuilder
    private func emptyState(allHidden: Bool = false) -> some View {
        Group {
            if allHidden {
                VStack(spacing: Theme.Spacing.small) {
                    Text("歌单已全部隐藏")
                    Button("管理显示") { isReordering = true }
                }
            } else if !mode.loadingProviders.isEmpty {
                ProgressView()
            } else if mode.providers.contains(where: { mode.libraries[$0]?.error != nil }) {
                EmptyView()
            } else {
                Text("暂无歌单")
            }
        }
        .font(Theme.Typography.secondary)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, minHeight: 120)
    }

    /// A platform that failed to load says so under the grid, keeping the others' lists.
    @ViewBuilder
    private var failures: some View {
        let failed = mode.providers.filter { mode.libraries[$0]?.error != nil }
        if !failed.isEmpty {
            VStack(alignment: .leading, spacing: Theme.Spacing.small) {
                ForEach(failed) { provider in
                    HStack(spacing: Theme.Spacing.small) {
                        PlatformMark(provider: provider, size: 16)
                        Text(mode.libraries[provider]?.error ?? "").lineLimit(2).foregroundStyle(.secondary)
                        Button("重试") { Task { await mode.refresh(force: true) } }
                    }
                }
            }
            .font(Theme.Typography.secondary)
            .padding(.horizontal, inset)
        }
    }

    // MARK: - Albums

    /// The latest saves; the header opens the whole wall.
    private var albumSection: some View {
        VStack(alignment: .leading, spacing: sectionSpacing) {
            SectionHeader(title: "收藏的专辑", subtitle: "\(collections.albums.count)") { openDestination(.collections) }
                .padding(.horizontal, inset)
            HomeCoverShelf(items: Array(collections.albums.prefix(24)), cardWidth: Theme.Layout.cardSize, rows: 1) { album in
                Button { openDestination(.album(album.shown.id)) } label: {
                    AlbumWallCard(album: album.shown, providers: album.providers)
                }
                .buttonStyle(.interactiveCard)
                .homeCoverPlayButton(context: .album(id: album.shown.id, name: album.shown.name), title: album.shown.name)
                .coverLongPressMenu(context: .album(id: album.shown.id, name: album.shown.name))
            }
        }
        .accessibilityElement(children: .contain)
    }

    // MARK: - Actions

    private func createCodaPlaylist() {
        let name = newPlaylistName.trimmingCharacters(in: .whitespacesAndNewlines)
        newPlaylistName = ""
        guard !name.isEmpty else { return }
        coda.create(name: name)
        ToastCenter.shared.show(String(localized: "歌单已创建"))
    }

    private func createPlaylist(on provider: MusicProvider) {
        let name = newPlaylistName.trimmingCharacters(in: .whitespacesAndNewlines)
        newPlaylistName = ""
        guard !name.isEmpty else { return }
        Task {
            do {
                _ = try await MusicProviderContext.scope(provider) {
                    try await MusicLibrary.createPlaylist(name: name, isPrivate: false)
                }
                ToastCenter.shared.show(String(localized: "歌单已创建"))
                await reloadLibrary(of: provider)
            } catch is CancellationError {
            } catch {
                ToastCenter.shared.show(error.localizedDescription)
            }
        }
    }
}

/// A platform's name opening its playlists, nudging its chevron on hover like `SectionHeader`.
private struct PlatformSectionHeader: View {
    let provider: MusicProvider
    let count: Int
    let action: () -> Void
    @State private var isHovering = false

    var body: some View {
        HStack(alignment: .center, spacing: Theme.Spacing.small) {
            Button(action: action) {
                HStack(alignment: .center, spacing: Theme.Spacing.small) {
                    PlatformMark(provider: provider, size: 20)
                    HStack(spacing: Theme.Spacing.tight) {
                        Text(provider.name)
                            .font(Theme.Typography.sectionTitle.weight(.semibold))
                            .foregroundStyle(.primary)
                        DisclosureChevron()
                            .offset(x: isHovering ? 2 : 0)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.headerPress)
            .scrollAwareHover(pointingHand: true) { hovering in
                withAnimation(AppAnimation.quick) { isHovering = hovering }
            }
            .accessibilityLabel(provider.name)
            .accessibilityValue(String(localized: "\(count) 个歌单"))
            Text("\(count)")
                .font(Theme.Typography.secondary)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Spacer()
        }
        // iOS 16: the shelf below widens its hit area over this row.
        .aboveHorizontalScroller()
    }
}

/// A menu drawn as its own label, without the platform's button chrome.
private struct BorderlessMenu: ViewModifier {
    func body(content: Content) -> some View {
        content
            .buttonStyle(.plain)
            #if os(macOS)
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .fixedSize()
            #endif
    }
}

/// Drag the library's playlists into the order the page shows them in, and
/// toggle each one's eye to show or hide it in the library.
private struct LibraryPlaylistOrderSheet: View {
    let showsPlatform: Bool
    /// The new order (empty restores the default) and the hidden entry IDs.
    let onSave: ([LibraryPlaylistEntry]?, Set<String>) -> Void
    @State private var entries: [LibraryPlaylistEntry]
    @State private var hidden: Set<String>
    @Environment(\.dismiss) private var dismiss

    init(entries: [LibraryPlaylistEntry], hidden: Set<String>, showsPlatform: Bool,
         onSave: @escaping ([LibraryPlaylistEntry]?, Set<String>) -> Void) {
        _entries = State(initialValue: entries)
        _hidden = State(initialValue: hidden)
        self.showsPlatform = showsPlatform
        self.onSave = onSave
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(entries) { row($0) }
                        .onMove { entries.move(fromOffsets: $0, toOffset: $1) }
                } footer: {
                    Text("拖动歌单调整在音乐库中的顺序，新歌单会排在最前。点眼睛显示或隐藏歌单；某平台的歌单全部隐藏时，该平台在音乐库中不显示。")
                }
                Section {
                    Button("显示全部歌单") { hidden = [] }
                        .disabled(hidden.isEmpty)
                    Button("恢复默认顺序") {
                        onSave([], hidden)
                        dismiss()
                    }
                }
            }
            #if os(iOS)
            .environment(\.editMode, .constant(.active))
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .navigationTitle("调整顺序与显示")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        onSave(entries, hidden)
                        dismiss()
                    }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 520)
        #endif
    }

    private func row(_ entry: LibraryPlaylistEntry) -> some View {
        let isHidden = hidden.contains(entry.id)
        let source = entry.isCoda ? String(localized: "Coda 歌单") : entry.provider?.name
        return HStack(spacing: Theme.Spacing.control) {
            CachedAsyncImage(url: entry.playlist.coverURL?.resizedImageURL(128))
                .frame(width: 44, height: 44)
                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.standard, style: .continuous))
                .opacity(isHidden ? 0.4 : 1)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.playlist.name)
                    .font(Theme.Typography.cardTitle)
                    .foregroundStyle(isHidden ? .secondary : .primary)
                    .lineLimit(1)
                Text((showsPlatform || entry.isCoda) && source != nil
                     ? "\(source!) · \(String(localized: "\(entry.playlist.trackCount) 首歌曲"))"
                     : String(localized: "\(entry.playlist.trackCount) 首歌曲"))
                    .font(Theme.Typography.secondary)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            Button {
                if isHidden { hidden.remove(entry.id) } else { hidden.insert(entry.id) }
            } label: {
                Image(systemName: isHidden ? "eye.slash" : "eye")
                    .font(.system(size: 17))
                    .foregroundStyle(isHidden ? Color.secondary : Theme.accent)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isHidden ? "显示歌单「\(entry.playlist.name)」" : "隐藏歌单「\(entry.playlist.name)」")
            .accessibilityIdentifier("toggle-playlist-visibility-\(entry.id)")
            #if os(macOS)
            Image(systemName: "line.3.horizontal")
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
            #endif
        }
    }
}
