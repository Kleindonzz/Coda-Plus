import SwiftUI

/// Recommendations of every enabled platform on one page.
struct AggregateHomeView: View {
    private var phoneLayout = PhonePageLayout()
    @ObservedObject private var mode = AggregateMode.shared
    @StateObject private var model = AggregateHomeModel.shared
    @ObservedObject private var accounts = MusicAccountManager.shared

    private var providerKey: String {
        mode.browsingProviders.map { "\($0.rawValue):\(mode.userID(of: $0) ?? "")" }.joined(separator: "|")
    }

    /// The liked library arrives after the page; similar songs wait for it.
    private var likedKey: String {
        mode.browsingProviders.map { "\($0.rawValue):\(mode.likedIDs(of: $0).isEmpty)" }.joined(separator: "|")
    }

    var body: some View {
        let slots = model.featureSlots
        let featured = Set(slots.compactMap { $0.feature?.playlistID })
        ScenePreservingScrollView(tabRoot: .home) {
            // The title stays outside the lazy stack: once unloaded it could no
            // longer report that it has scrolled away.
            VStack(alignment: .leading, spacing: HomeLayout.sectionSpacing) {
                AppTabRootTitleHeader(pageGapBelow: HomeLayout.sectionSpacing + 8)
                PageSectionStack(spacing: HomeLayout.sectionSpacing) {
                    if mode.browsingProviders.isEmpty {
                        emptyPage
                    } else {
                        AggregateFeaturedRow(slots: slots, resetKey: providerKey)
                            .equatable()
                            .pageSection(kind: "home-featured", estimatedHeight: 380)
                            .pageHeaderTopPadding(8)
                        // One flat list, one view per section: platforms that expand into a
                        // changing number of rows make the lazy stack lose track of its rows.
                        ForEach(AggregateSection.all(in: model.homes, featured: featured)) { section in
                            AggregateSectionView(section: section)
                                .equatable()
                                .pageSection(kind: section.kind, estimatedHeight: 260)
                        }
                    }
                    PlayerClearanceSpacer()
                }
            }
            .pageHeaderTopPadding(phoneLayout.contentInset - 8)
            .appTabRootTitleLift(pageTopPadding: phoneLayout.contentInset - 8)
            .padding(.bottom, phoneLayout.contentInset - 8)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .environment(\.denseTrackRows, true)
        .background(PageBaseBackground())
        .appTabRootNavigationTitle(String(localized: "推荐"))
        .task(id: likedKey) {
            for home in model.homes { await home.loadSuggestions(force: false) }
        }
        .onChange(of: mode.browsingProviders) { _ in model.sync() }
        .panelRefresh(key: "aggregate-home:\(providerKey)") { force in
            async let library: Void = mode.refresh(force: force)
            await model.load(force: force)
            await library
        }
        #if os(iOS)
        // Bottom 推荐 re-tap while already at the top: the same forced
        // refresh the panel would run, bypassing its freshness gate.
        .tabRootRefresh(.home) {
            async let library: Void = mode.refresh(force: true)
            await model.load(force: true)
            await library
        }
        #endif
    }

    private var emptyPage: some View {
        Text("无内容")
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, minHeight: 360)
    }
}

/// 「专属精选推荐」: one row of tall cards across all platforms.
private struct AggregateFeaturedRow: View, Equatable {
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.slots == rhs.slots && lhs.resetKey == rhs.resetKey
    }

    private let slots: [AggregateFeatureSlot]
    private let resetKey: String
    private var phoneLayout = PhonePageLayout()

    /// Before the first platform's page exists, the row is all placeholders.
    init(slots: [AggregateFeatureSlot], resetKey: String) {
        self.slots = slots.isEmpty ? (0..<5).map { .placeholder(id: "initial\($0)") } : slots
        self.resetKey = resetKey
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.control) {
            Text("专属精选推荐")
                .font(Theme.Typography.sectionTitle.bold())
                .accessibilityAddTraits(.isHeader)
                .padding(.horizontal, phoneLayout.contentInset)
            HorizontalPagingScrollView(itemCount: slots.count, resetKey: resetKey,
                                       pageSize: 10, horizontalInset: phoneLayout.contentInset,
                                       spacing: Theme.Spacing.control,
                                       paginatesLocally: false) { visibleCount in
                LazyHStack(spacing: Theme.Spacing.control) {
                    ForEach(slots.prefix(visibleCount)) { slot in
                        if let feature = slot.feature {
                            #if os(iOS)
                            // Not equatable: the card observes the player so
                            // its play button can switch to pause.
                            AggregateFeatureCard(feature: feature)
                            #else
                            AggregateFeatureCard(feature: feature)
                                .equatable()
                            #endif
                        } else {
                            SkeletonView(cornerRadius: Theme.Radius.cover)
                                .frame(width: FeaturedCard.width, height: FeaturedCard.height)
                                .accessibilityElement(children: .ignore)
                                .accessibilityLabel("正在加载推荐卡片")
                        }
                    }
                }
                .frame(height: FeaturedCard.height)
            } placeholder: {
                EmptyView()
            }
            .compatScrollClipDisabled()
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("aggregateFeaturedRow")
    }
}

private struct AggregateFeatureCard: View, Equatable {
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.feature == rhs.feature }

    let feature: AggregateFeature
    @Environment(\.openDestination) private var openDestination
    @State private var isHovering = false
    @State private var hoverExit: Task<Void, Never>?
    // Observed so the play button can switch to pause while playing.
    @ObservedObject private var player = PlayerService.shared

    init(feature: AggregateFeature) { self.feature = feature }

    /// Whether this card is what the player is currently playing, so its
    /// button offers pause instead of restarting the card.
    private var isCurrent: Bool {
        switch feature.action {
        case .fm(let provider):
            return player.isFMMode && player.qqFMSceneID == nil
                && player.currentTrack?.provider == provider
        case .qqScene:
            return player.isFMMode && player.qqFMSceneID != nil
        case .qishuiScene:
            return player.source.qishuiFeed != nil
        case .open:
            return feature.playSource != .none && player.source == feature.playSource
        }
    }

    private var showsPause: Bool { isCurrent && player.isPlaying }

    var body: some View {
        Button(action: open) {
            #if os(iOS)
            // The play button sits in the bottom-trailing corner, clear
            // of the platform mark; labels reserve space for it.
            FeaturedCard(provider: feature.provider, coverURL: feature.coverURL, headline: feature.headline,
                         caption: feature.caption, detail: feature.detail,
                         reservesPlayButtonSpace: true)
            #else
            FeaturedCard(provider: feature.provider, coverURL: feature.coverURL, headline: feature.headline,
                         caption: feature.caption, detail: feature.detail,
                         reservesPlayButtonSpace: true)
                // Inside the label, so the button scales with its card;
                // bottom-trailing, clear of the mark and the labels.
                .overlay(alignment: .bottomTrailing) { playButton }
            #endif
        }
        // FeaturedCard already carries its own shared cached shadow.
        .buttonStyle(InteractiveCardStyle(showShadow: false))
        #if os(iOS)
        // On iOS a button inside another's label may lose its taps.
        .overlay(alignment: .bottomTrailing) { playButton }
        #endif
        .scrollAwareHover(perform: hover)
        .onDisappear {
            hoverExit?.cancel()
            isHovering = false
        }
        .contextMenu { Button("播放", systemImage: "play.fill", action: play) }
        .accessibilityAction(named: "播放", play)
    }

    @ViewBuilder
    private var playButton: some View {
        #if os(iOS)
        // No hover on touch: the play button is always on the cover.
        FeaturedCardPlayButton(provider: feature.provider, visible: true, showsPause: showsPause) {
            if isCurrent { player.togglePlayPause() } else { play() }
        }
        #else
        ZStack {
            if isHovering {
                FeaturedCardPlayButton(provider: feature.provider, visible: true, showsPause: showsPause) {
                    if isCurrent { player.togglePlayPause() } else { play() }
                }
                .transition(.opacity.combined(with: .scale(scale: 0.7)))
            }
        }
        .animation(AppAnimation.spring, value: isHovering)
        #endif
    }

    private func hover(_ hovering: Bool) {
        hoverExit?.cancel()
        #if os(iOS)
        // Pencil hovering ends as the tip touches down; the button must outlive
        // that tap instead of letting it fall through to the card.
        if !hovering {
            hoverExit = Task {
                try? await Task.sleep(nanoseconds: 400_000_000)
                if !Task.isCancelled { isHovering = false }
            }
            return
        }
        #endif
        isHovering = hovering
    }

    private func open() {
        if case .open(let destination) = feature.action { openDestination(destination) } else { play() }
    }

    private func play() {
        switch feature.action {
        case .fm(let provider): player.startFM(provider: provider)
        case .qqScene: player.startFM(provider: .qq, qqScene: .guessYouLike)
        case .qishuiScene: player.playQishuiScene(.defaultRecommendation)
        case .open:
            if !feature.tracks.isEmpty {
                player.play(tracks: feature.tracks, source: feature.playSource)
            } else if let id = feature.playlistID {
                player.play(context: .playlist(id: id, name: feature.headline))
            }
        }
    }
}

extension View {
    /// A floating play button on a cover card's bottom-trailing corner:
    /// always visible on iOS, hover-only on macOS (featured-card style).
    /// It overlays the card link
    /// from outside — a button inside another's label may lose its taps.
    /// The cover is square and as wide as the card, so the card's width
    /// locates the corner on both the fixed-size shelves and the flexible
    /// see-all grid; the button sits on the cover, clear of the title
    /// text below it.
    @ViewBuilder
    func homeCoverPlayButton(context: PlayContext, title: String) -> some View {
        coverPlayButton(title: title,
                        isCurrent: { $0.currentContext == context },
                        play: { PlayerService.shared.play(context: context) })
    }

    /// Same button for covers with no PlayContext (Coda local playlists):
    /// current-ness is judged by play source, playback is the caller's.
    @ViewBuilder
    func coverPlayButton(title: String, source: PlaySource, play: @escaping () -> Void) -> some View {
        coverPlayButton(title: title, isCurrent: { $0.source == source }, play: play)
    }

    @ViewBuilder
    private func coverPlayButton(title: String,
                                 isCurrent: @escaping (PlayerService) -> Bool,
                                 play: @escaping () -> Void) -> some View {
        modifier(CoverPlayButtonOverlay(title: title, isCurrent: isCurrent, play: play))
    }

    /// Long-press menu for a playlist/album cover: play it, or open it.
    /// Recommend/explore cover cards carried no context menu at all, so
    /// long-pressing them did nothing; cards that already have their
    /// own menu (library rename/delete, search versions) keep theirs
    /// and do not use this.
    func coverLongPressMenu(context: PlayContext) -> some View {
        modifier(CoverLongPressMenu(context: context))
    }
}

/// The cover play button, overlaid on the cover's bottom-trailing
/// corner. The card width is measured in the background and the
/// overlay itself is only the button: the previous full-card
/// GeometryReader overlay absorbed touches across the whole card,
/// which swallowed the long-press context menu (and fought the
/// card's own tap) everywhere the button was added.
private struct CoverPlayButtonOverlay: ViewModifier {
    let title: String
    let isCurrent: (PlayerService) -> Bool
    let play: () -> Void
    @State private var cardWidth: CGFloat = 0
    @State private var isHovering = false

    func body(content: Content) -> some View {
        #if os(macOS)
        card(content).scrollAwareHover { isHovering = $0 }
        #else
        card(content)
        #endif
    }

    private func card(_ content: Content) -> some View {
        content
            .background {
                GeometryReader { geometry in
                    Color.clear
                        .preference(key: CoverCardWidthKey.self,
                                    value: geometry.size.width)
                }
                .allowsHitTesting(false)
            }
            .onPreferenceChange(CoverCardWidthKey.self) { cardWidth = $0 }
            .overlay(alignment: .topTrailing) {
                // Cover is square and as wide as the card; the button's
                // 44pt hit area centres 30pt from the cover's corner.
                #if os(macOS)
                // Featured-card style: only under the pointer. The
                // button is not rendered at all while unhovered —
                // hundreds of opacity-0 liquid-glass circles (each
                // also observing the player) kept the render server
                // and layout busy on every home page.
                if cardWidth > 0 && isHovering {
                    HomeCoverPlayButton(title: title, isCurrent: isCurrent, play: play)
                        .padding(.top, max(cardWidth - 52, 0))
                        .padding(.trailing, 8)
                        .transition(.scale(scale: 0.7).combined(with: .opacity))
                }
                #else
                HomeCoverPlayButton(title: title, isCurrent: isCurrent, play: play)
                    .padding(.top, max(cardWidth - 52, 0))
                    .padding(.trailing, 8)
                    .opacity(cardWidth > 0 ? 1 : 0)
                #endif
            }
            #if os(macOS)
            .animation(AppAnimation.spring, value: isHovering)
            #endif
    }
}

private struct CoverCardWidthKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct CoverLongPressMenu: ViewModifier {
    let context: PlayContext
    @Environment(\.openDestination) private var openDestination

    func body(content: Content) -> some View {
        content.contextMenu {
            Button {
                PlayerService.shared.play(context: context)
            } label: { Label("播放", systemImage: "play") }
            Button {
                switch context.kind {
                case .album: openDestination(.album(context.id))
                case .artist: openDestination(.artist(context.id))
                default: openDestination(.playlist(context.id))
                }
            } label: {
                Label(context.kind == .album ? "打开专辑" : "打开歌单",
                      systemImage: "music.note.list")
            }
        }
    }
}

/// Plays a playlist or album straight from its cover, reusing the same
/// context playback as the detail pages (queue, source, recents). When this
/// card is the current context the button toggles pause instead.
struct HomeCoverPlayButton: View {
    let title: String
    let isCurrent: (PlayerService) -> Bool
    let play: () -> Void
    @ObservedObject private var player = PlayerService.shared

    private var current: Bool { isCurrent(player) }
    private var showsPause: Bool { current && player.isPlaying }

    var body: some View {
        Button {
            if current { player.togglePlayPause() } else { play() }
        } label: {
            Image(systemName: showsPause ? "pause.fill" : "play.fill")
                .font(.system(size: 15, weight: .bold))
                #if os(macOS)
                // Same floating white circle as the featured-card button.
                .foregroundStyle(Theme.accent)
                #else
                .foregroundStyle(.white)
                #endif
                .offset(x: showsPause ? 0 : 1)
                .frame(width: 36, height: 36)
                #if os(macOS)
                .background(.white.opacity(0.92), in: Circle())
                #else
                .background(.black.opacity(0.35), in: Circle())
                #endif
                .compatGlass(interactive: true, in: Circle())
                .shadow(color: .black.opacity(0.25), radius: 6, y: 2)
                .contentShape(Circle())
                // 44pt hit area around the 36pt circle.
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
        .accessibilityLabel(showsPause ? String(localized: "暂停 \(title)") : String(localized: "播放 \(title)"))
    }
}

/// One section of one platform, as data.
private struct AggregateSection: Identifiable, Equatable {
    enum Content: Equatable {
        case failure(title: String, message: String)
        case loading(title: String)
        case songs([Track], title: String, page: AggregatePage)
        case scenes([QishuiListeningScene], isLoading: Bool)
        case playlists([PlaylistSummary], slot: HomeDiscoverySlot)
        case albums([AlbumSummary])
        case artists([ArtistSummary])
    }

    let id: String
    let home: AggregateProviderHome
    let content: Content

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id && lhs.home === rhs.home && lhs.content == rhs.content
    }

    /// Qishui's listening modes, every platform's songs, then playlists, then albums and artists.
    /// `featured` playlists already have a card in the first row.
    @MainActor
    static func all(in homes: [AggregateProviderHome], featured: Set<Int>) -> [AggregateSection] {
        let sections = homes.flatMap { modules(of: $0, featured: featured) }
        return (0...4).flatMap { group in sections.filter { $0.group == group } }
    }

    /// Sections of one kind are equally tall.
    var kind: String {
        switch content {
        case .failure: return "home-failure"
        case .loading, .songs: return "home-songs"
        case .scenes: return "home-scenes"
        case .playlists: return "home-playlists"
        case .albums: return "home-albums"
        case .artists: return "home-artists"
        }
    }

    private var group: Int {
        switch content {
        case .scenes: return 0
        case .failure, .loading, .songs: return 1
        case .playlists: return 2
        case .albums: return 3
        case .artists: return 4
        }
    }

    @MainActor
    private static func modules(of home: AggregateProviderHome, featured: Set<Int>) -> [AggregateSection] {
        let discovery = home.discovery
        let songSlots = Set(home.songSlots)
        let shelves = Dictionary(home.playlistShelves(excluding: featured).map { ($0.slot, $0.playlists) },
                                 uniquingKeysWith: { first, _ in first })
        var result: [AggregateSection] = []
        // Daily songs live in their featured card; only a failure needs a row here.
        if home.daily.isEmpty, !home.isLoadingDaily, let error = home.dailyError {
            result.append(.init(id: "daily:\(home.id)", home: home,
                                content: .failure(title: home.dailyTitle, message: error)))
        }
        for module in home.provider.homeModules {
            let content: Content?
            switch module {
            case .similar:
                let tracks = home.suggestions.likedTracks
                content = tracks.isEmpty ? nil : .songs(tracks, title: String(localized: "根据你喜爱的歌曲推荐"),
                                                        page: .liked(home.provider))
            case .scenes:
                content = .scenes(home.scenes, isLoading: home.isLoadingScenes)
            case .albums:
                content = home.albums.isEmpty ? nil : .albums(home.albums)
            case .artists:
                content = home.artists.isEmpty ? nil : .artists(home.artists)
            case .discovery(let slot) where home.provider.showsSongRows(slot):
                if !songSlots.contains(slot) {
                    content = nil
                } else if case .songs(let tracks) = discovery.contents[slot], !tracks.isEmpty {
                    content = .songs(tracks, title: home.provider.homeTitle(for: slot), page: .discovery(home.provider, slot))
                } else {
                    content = discovery.loadingSlots.contains(slot) && discovery.isLoading ? .loading(title: home.provider.homeTitle(for: slot)) : nil
                }
            case .discovery(let slot):
                content = shelves[slot].map { .playlists($0, slot: slot) }
            }
            if let content { result.append(.init(id: "\(module.id):\(home.id)", home: home, content: content)) }
        }
        if !discovery.failedSlots.isEmpty, !discovery.isLoading, discovery.contents.isEmpty {
            result.append(.init(id: "failed:\(home.id)", home: home,
                                content: .failure(title: String(localized: "推荐"),
                                                  message: String(localized: "推荐加载失败，请重试"))))
        }
        return result
    }
}

private struct AggregateSectionView: View, Equatable {
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.section == rhs.section }

    let section: AggregateSection
    @Environment(\.openDestination) private var openDestination

    private var home: AggregateProviderHome { section.home }
    private var provider: MusicProvider { home.provider }

    var body: some View {
        // The container keeps every section exactly one row of the lazy stack.
        VStack(alignment: .leading, spacing: 0) {
            switch section.content {
            case .scenes(let scenes, let isLoading): sceneShelf(scenes, isLoading: isLoading)
            case .failure(let title, let message): failure(title, message: message)
            case .loading(let title): loading(title)
            case .songs(let tracks, let title, let page): songs(tracks, title: title, page: page)
            case .playlists(let playlists, let slot): playlistShelf(playlists, slot: slot)
            case .albums(let albums): albumShelf(albums)
            case .artists(let artists): artistShelf(artists)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private func sceneShelf(_ scenes: [QishuiListeningScene], isLoading: Bool) -> some View {
        VStack(alignment: .leading, spacing: HomeLayout.headerSpacing) {
            AggregateSectionHeader(provider: provider, title: String(localized: "听歌模式"))
            QishuiScenesModule(scenes: scenes, isLoading: isLoading)
        }
    }

    private func playlistShelf(_ playlists: [PlaylistSummary], slot: HomeDiscoverySlot) -> some View {
        VStack(alignment: .leading, spacing: HomeLayout.headerSpacing) {
            AggregateSectionHeader(provider: provider, title: provider.homeTitle(for: slot)) {
                openDestination(.aggregate(.discovery(provider, slot)))
            }
            HomeCoverShelf(items: playlists, cardWidth: HomeLayout.coverSize) { playlist in
                NavigationLink(value: Destination.playlist(playlist.id)) {
                    PlaylistCoverCard(playlist: playlist,
                                      subtitle: slot == .radios ? playlist.copywriter ?? playlist.creator?.nickname : nil,
                                      size: HomeLayout.coverSize, cornerRadius: HomeLayout.coverCornerRadius)
                }
                .buttonStyle(.interactiveCard)
                .homeCoverPlayButton(context: .playlist(id: playlist.id, name: playlist.name), title: playlist.name)
                .coverLongPressMenu(context: .playlist(id: playlist.id, name: playlist.name))
            }
        }
    }

    private func albumShelf(_ albums: [AlbumSummary]) -> some View {
        VStack(alignment: .leading, spacing: HomeLayout.headerSpacing) {
            AggregateSectionHeader(provider: provider, title: String(localized: "新碟上架")) {
                openDestination(.aggregate(.albums(provider)))
            }
            HomeCoverShelf(items: albums, cardWidth: HomeLayout.coverSize) { album in
                NavigationLink(value: Destination.album(album.id)) {
                    CoverCardBody(coverURL: album.picUrl?.resizedImageURL(384), title: album.name,
                                  subtitle: album.artistName, size: HomeLayout.coverSize,
                                  cornerRadius: HomeLayout.coverCornerRadius, reservesTitleSpace: true)
                }
                .buttonStyle(.interactiveCard)
                .homeCoverPlayButton(context: .album(id: album.id, name: album.name), title: album.name)
                .coverLongPressMenu(context: .album(id: album.id, name: album.name))
            }
        }
    }

    private func artistShelf(_ artists: [ArtistSummary]) -> some View {
        VStack(alignment: .leading, spacing: HomeLayout.headerSpacing) {
            AggregateSectionHeader(provider: provider, title: String(localized: "推荐歌手")) {
                openDestination(.aggregate(.artists(provider)))
            }
            ProfileDetailCoverShelf(itemCount: artists.count, resetKey: artists.first?.id,
                                    artistCards: true) { visibleCount in
                ForEach(artists.prefix(visibleCount)) { artist in
                    NavigationLink(value: Destination.artist(artist.id)) {
                        ProfileDetailArtistCardBody(artist: artist)
                    }
                    .buttonStyle(.interactiveCard)
                }
            }
            .compatScrollClipDisabled()
        }
    }

    private func songs(_ tracks: [Track], title: String, page: AggregatePage) -> some View {
        VStack(alignment: .leading, spacing: HomeLayout.songHeaderSpacing) {
            AggregateSectionHeader(provider: provider, title: title) { openDestination(.aggregate(page)) }
            MusicTrackPanel(tracks: tracks, scrollsHorizontally: true,
                            horizontalRowLimit: 3, horizontalInset: Theme.Layout.trackListInset,
                            showsHorizontalPanel: false, source: page.playSource, showsRowSeparators: false)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private func loading(_ title: String) -> some View {
        VStack(alignment: .leading, spacing: HomeLayout.songHeaderSpacing) {
            AggregateSectionHeader(provider: provider, title: title)
            MusicLibraryLoadingView(rowsPerColumn: 3, scrollsHorizontally: true, showsHorizontalPanel: false,
                                    horizontalInset: Theme.Layout.trackListInset)
        }
    }

    private func failure(_ title: String, message: String) -> some View {
        VStack(alignment: .leading, spacing: HomeLayout.songHeaderSpacing) {
            AggregateSectionHeader(provider: provider, title: title)
            HStack(spacing: Theme.Spacing.control) {
                Text(message).foregroundStyle(.secondary).lineLimit(2)
                Button("重试") { Task { await home.load(force: true) } }
            }
            .font(Theme.Typography.secondary)
            .frame(maxWidth: .infinity, minHeight: 64)
            .padding(.horizontal, Theme.Layout.contentInset)
        }
    }
}

/// The platform's mark before the usual section header.
struct AggregateSectionHeader: View {
    let provider: MusicProvider
    let title: String
    var action: (() -> Void)?

    var body: some View {
        HStack(spacing: Theme.Spacing.small) {
            PlatformMark(provider: provider, size: 24)
            SectionHeader(title: LocalizedStringKey(title), action: action)
        }
        .frame(maxWidth: .infinity, minHeight: HomeLayout.songHeaderHeight, alignment: .leading)
        .padding(.horizontal, Theme.Layout.contentInset)
        .aboveHorizontalScroller()
    }
}

enum AggregatePage: Hashable {
    case daily(MusicProvider), liked(MusicProvider)
    case discovery(MusicProvider, HomeDiscoverySlot)
    case albums(MusicProvider), artists(MusicProvider)

    var provider: MusicProvider {
        switch self {
        case .daily(let provider), .liked(let provider), .discovery(let provider, _),
             .albums(let provider), .artists(let provider): return provider
        }
    }

    var title: String {
        switch self {
        case .daily(let provider): return AggregateProviderHome.dailyTitle(of: provider)
        case .liked: return String(localized: "根据你喜爱的歌曲推荐")
        case .discovery(let provider, let slot): return provider.homeTitle(for: slot)
        case .albums: return String(localized: "新碟上架")
        case .artists: return String(localized: "推荐歌手")
        }
    }

    /// Recorded as the queue's source so the player menus can offer
    /// 前往来源歌单 back to this recommended list.
    var playSource: PlaySource {
        switch self {
        case .daily(let provider): return .aggregate(provider: provider, page: "daily")
        case .liked(let provider): return .aggregate(provider: provider, page: "liked")
        case .discovery(let provider, let slot):
            return .aggregate(provider: provider, page: "discovery:\(slot.rawValue)")
        case .albums, .artists: return .none
        }
    }

    init?(provider: MusicProvider, playSourcePage page: String) {
        switch page {
        case "daily": self = .daily(provider)
        case "liked": self = .liked(provider)
        default:
            guard page.hasPrefix("discovery:") else { return nil }
            self = .discovery(provider, HomeDiscoverySlot(String(page.dropFirst("discovery:".count))))
        }
    }
}

/// The full content of one section of the aggregated home page: songs as a
/// playlist page, anything else as a grid.
struct AggregatePageView: View {
    let page: AggregatePage
    @ObservedObject private var model = AggregateHomeModel.shared

    private var home: AggregateProviderHome? { model.home(of: page.provider) }

    private var songs: [Track]? {
        switch page {
        case .daily: return home?.daily ?? []
        case .liked: return home?.suggestions.likedTracks ?? []
        case .discovery(let provider, let slot):
            guard provider.showsSongRows(slot) else { return nil }
            if case .songs(let tracks) = home?.discovery.contents[slot] { return tracks }
            return []
        case .albums, .artists: return nil
        }
    }

    var body: some View {
        Group {
            if let songs {
                AggregateSongsPage(page: page, home: home, tracks: songs)
            } else {
                grid
            }
        }
        .panelRefresh(key: "aggregate-page:\(page):\(home?.id ?? "")") { force in
            model.sync()
            await home?.load(force: force)
        }
    }

    private var grid: some View {
        ScenePreservingScrollView {
            VStack(alignment: .leading, spacing: Theme.Spacing.component) {
                HStack(spacing: Theme.Spacing.control) {
                    PlatformMark(provider: page.provider, size: 32)
                    Text(page.title).font(Theme.Typography.detailTitle).lineLimit(1)
                }
                CardGrid { cards }
                PlayerClearanceSpacer()
            }
            .padding(.horizontal, Theme.Layout.contentInset)
            .padding(.top, Theme.Layout.contentInset)
        }
        .navigationTitle(page.title)
    }

    @ViewBuilder
    private var cards: some View {
        switch page {
        case .albums:
            ForEach(home?.albums ?? []) { album in
                NavigationLink(value: Destination.album(album.id)) {
                    CoverCardBody(coverURL: album.picUrl?.resizedImageURL(384), title: album.name, subtitle: album.artistName)
                }
                .buttonStyle(.cardPress)
                .homeCoverPlayButton(context: .album(id: album.id, name: album.name), title: album.name)
                .coverLongPressMenu(context: .album(id: album.id, name: album.name))
            }
        case .artists:
            ForEach(home?.artists ?? []) { artist in
                NavigationLink(value: Destination.artist(artist.id)) { ProfileDetailArtistCardBody(artist: artist) }
                    .buttonStyle(.cardPress)
            }
        case .discovery(_, let slot):
            ForEach(home?.playlists(in: slot) ?? []) { playlist in
                NavigationLink(value: Destination.playlist(playlist.id)) {
                    PlaylistCoverCard(playlist: playlist, subtitle: playlist.copywriter ?? playlist.creator?.nickname)
                }
                .buttonStyle(.cardPress)
                .homeCoverPlayButton(context: .playlist(id: playlist.id, name: playlist.name), title: playlist.name)
                .coverLongPressMenu(context: .playlist(id: playlist.id, name: playlist.name))
            }
        case .daily, .liked:
            EmptyView()
        }
    }
}

/// A recommended song list, laid out exactly like a playlist.
private struct AggregateSongsPage: View {
    let page: AggregatePage
    let home: AggregateProviderHome?
    let tracks: [Track]
    @State private var filter = ""
    @State private var sort: MusicLibrarySort = .original
    @State private var searchFocused = false
    private let player = PlayerService.shared

    init(page: AggregatePage, home: AggregateProviderHome?, tracks: [Track]) {
        self.page = page
        self.home = home
        self.tracks = tracks
    }

    private var isDaily: Bool { if case .daily = page { return true } else { return false } }

    private var isLoading: Bool {
        guard tracks.isEmpty, let home else { return false }
        switch page {
        case .daily: return home.isLoadingDaily
        case .liked: return home.suggestions.isLoading
        default: return home.discovery.isLoading
        }
    }

    private var error: String? {
        switch page {
        case .daily: return home?.dailyError
        case .liked: return home?.suggestions.likedError
        case .discovery(_, let slot):
            return home?.discovery.failedSlots.contains(slot) == true ? String(localized: "推荐加载失败，请重试") : nil
        case .albums, .artists: return nil
        }
    }

    var body: some View {
        let displayed = sort.tracks(tracks, matching: filter)
        SongCollectionSplitPage {
            if isLoading {
                MusicLibraryHeaderSkeleton(showsSaveButton: false)
            } else {
                header(displayed)
            }
        } content: {
            if isLoading {
                MusicLibraryLoadingView()
            } else if tracks.isEmpty, let error {
                ErrorStateView(message: error) { Task { await home?.load(force: true) } }
                    .frame(minHeight: 300)
            } else if tracks.isEmpty {
                EmptyStateView(icon: "music.note.list", title: "暂无推荐歌曲").frame(minHeight: 300)
            } else if displayed.isEmpty {
                EmptyStateView(icon: "magnifyingglass", title: "没有匹配的歌曲",
                               subtitle: "试试其他歌名、歌手或专辑")
                    .frame(minHeight: 180)
            } else {
                MusicTrackPanel(
                    tracks: displayed,
                    source: page.playSource,
                    showsLikeButton: true,
                    recommendationContext: isDaily && page.provider.supports(.recommendationFeedback) ? .daily : nil,
                    onRecommendationReduced: { home?.replaceDaily($0, with: $1) }
                )
            }
        }
        .loadingCrossfade(isLoading)
        .phoneCoverFlow(title: page.title, tracks: tracks, isLoading: isLoading && error == nil, cover: nil, source: page.playSource, context: nil)
        .modifier(DetailArtworkBackground(artworkURL: tracks.first?.album.picUrl))
        .musicLibraryNavigationTitle(page.title, enabled: true)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .scrollDismissesKeyboard(.immediately)
        #endif
    }

    private func header(_ displayed: [Track]) -> some View {
        PlaylistHeader(
            artworkURL: tracks.first?.album.picUrl,
            title: page.title,
            subtitle: page.provider.name,
            avatarURL: nil,
            metadataText: [String(localized: "\(tracks.count) 首歌曲"), isDaily ? page.provider.descriptor.dailySongsRefreshNote : nil]
                .compactMap { $0 }.joined(separator: " · "),
            filter: $filter, searchFocused: $searchFocused,
            searchPlaceholder: String(localized: "在推荐中搜索"),
            searchInNavigationBar: true
        ) {
            PlaylistPrimaryActions(
                isSaved: false, canSave: false, canPlay: !displayed.isEmpty, isSaving: false,
                onToggleSaved: {},
                onPlayAll: { player.play(tracks: displayed, source: page.playSource) },
                showsSaveButton: false
            ) {
                Menu {
                    Menu {
                        Picker("排序方式", selection: $sort) {
                            ForEach(MusicLibrarySort.allCases, id: \.self) { order in
                                Text(LocalizedStringKey(order.rawValue)).tag(order)
                            }
                        }
                        .pickerStyle(.inline)
                        .labelsHidden()
                    } label: { Label("排序方式", systemImage: "arrow.up.arrow.down") }
                    DownloadCollectionButton(tracks: tracks, owner: "aggregate:\(page):\(SidebarResources.dailyPeriod())",
                                             name: page.title, enabled: !tracks.isEmpty, menuPresentation: true)
                } label: { PlaylistMoreLabel() }
                .accessibilityLabel("更多操作")
            }
        }
    }
}
