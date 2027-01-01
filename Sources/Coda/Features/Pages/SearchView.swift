import SwiftUI

@MainActor
final class SearchViewModel: ObservableObject {
    enum Tab: String, CaseIterable, Identifiable {
        case all = "综合"
        case songs = "单曲"
        case artists = "歌手"
        case albums = "专辑"
        case playlists = "歌单"

        var id: String { rawValue }
    }

    static func supports(_ tab: Tab, provider: MusicProvider) -> Bool {
        switch tab {
        case .all: return true
        case .songs: return provider.supports(.searchSongs)
        case .artists: return provider.supports(.searchArtists)
        case .albums: return provider.supports(.searchAlbums)
        case .playlists: return provider.supports(.searchPlaylists)
        }
    }

    private func searchSupported(_ keyword: String, _ type: SearchKind, _ limit: Int, _ offset: Int) async throws -> SearchPage {
        let feature: MusicServiceFeature
        switch type { case .songs: feature = .searchSongs; case .artists: feature = .searchArtists; case .albums: feature = .searchAlbums; case .playlists: feature = .searchPlaylists }
        guard supports(feature) else {
            return .init(songs: nil, albums: nil, artists: nil, playlists: nil, songCount: nil, albumCount: nil, artistCount: nil, playlistCount: nil)
        }
        return try await search(keyword, type, limit, offset)
    }

    private struct CardPage {
        var offset: Int
        var hasMore: Bool
    }

    private struct Snapshot {
        let songs: [Track]
        let artists: [ArtistSummary]
        let albums: [AlbumSummary]
        let playlists: [PlaylistSummary]
        let songOffset: Int
        let hasMoreSongs: Bool
        let cardPages: [Tab: CardPage]
    }
    private var snapshots: [Tab: Snapshot] = [:]
    private var generation = UUID()
    @Published var errorMessage: String?
    var query: String
    @Published var tab: Tab = .all
    @Published var songs: [Track] = []
    @Published var artists: [ArtistSummary] = []
    @Published var albums: [AlbumSummary] = []
    @Published var playlists: [PlaylistSummary] = []
    @Published var isLoading = false
    @Published var loadedTabs: Set<Tab> = []

    typealias Loader = (String, SearchKind, Int, Int) async throws -> SearchPage
    @Published private(set) var isLoadingMoreSongs = false
    @Published private(set) var hasMoreSongs = false
    @Published private(set) var songPageError: String?
    private var songOffset = 0
    private var cardPages: [Tab: CardPage] = [:]
    @Published private var loadingCards: Set<Tab> = []
    @Published private var cardErrors: [Tab: String] = [:]
    private let search: Loader
    private let supports: @MainActor (MusicServiceFeature) -> Bool

    init(query: String, supports: @escaping @MainActor (MusicServiceFeature) -> Bool = { MusicProviderContext.shared.current.supports($0) },
         search: @escaping Loader = { try await MusicLibrary.search($0, type: $1, limit: $2, offset: $3) }) {
        self.query = query
        self.supports = supports
        self.search = search
    }

    func setQuery(_ newQuery: String) {
        guard newQuery != query else { return }
        query = newQuery
        reset()
    }

    /// Forgets every result of the current query.
    func reset() {
        generation = UUID()
        isLoading = false
        errorMessage = nil
        isLoadingMoreSongs = false
        hasMoreSongs = false
        songPageError = nil
        songOffset = 0
        cardPages = [:]
        loadingCards = []
        cardErrors = [:]
        loadedTabs.removeAll()
        snapshots = [:]
        songs = []
        artists = []
        albums = []
        playlists = []
    }

    func load(tab: Tab) async {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        isLoadingMoreSongs = false
        songPageError = nil
        loadingCards = []
        cardErrors = [:]
        if let saved = snapshots[tab] {
            generation = UUID(); isLoading = false; errorMessage = nil
            songs = saved.songs; artists = saved.artists
            albums = saved.albums; playlists = saved.playlists
            songOffset = saved.songOffset; hasMoreSongs = saved.hasMoreSongs
            cardPages = saved.cardPages
            return
        }
        let request = UUID()
        generation = request
        isLoading = true
        errorMessage = nil
        defer { if generation == request { isLoading = false } }
        do {
            switch tab {
            case .all:
                async let songsTask = searchSupported(trimmed, .songs, 28, 0)
                async let artistsTask = searchSupported(trimmed, .artists, 10, 0)
                async let albumsTask = searchSupported(trimmed, .albums, 10, 0)
                async let playlistsTask = searchSupported(trimmed, .playlists, 10, 0)
                let result = try await (songsTask, artistsTask, albumsTask, playlistsTask)
                guard !Task.isCancelled, generation == request, query.trimmingCharacters(in: .whitespacesAndNewlines) == trimmed else { return }
                updateSongPage(result.0, limit: 28)
                updateCardPage(.artists, count: result.1.artists?.count ?? 0, total: result.1.artistCount, limit: 10)
                updateCardPage(.albums, count: result.2.albums?.count ?? 0, total: result.2.albumCount, limit: 10)
                updateCardPage(.playlists, count: result.3.playlists?.count ?? 0, total: result.3.playlistCount, limit: 10)
                songs = result.0.songs ?? []; artists = result.1.artists ?? []
                albums = result.2.albums ?? []; playlists = result.3.playlists ?? []
            default:
                let type: SearchKind
                switch tab {
                case .songs: type = .songs
                case .artists: type = .artists
                case .albums: type = .albums
                default: type = .playlists
                }
                let result = try await search(trimmed, type, tab == .songs ? 100 : 50, 0)
                guard !Task.isCancelled, generation == request else { return }
                switch tab {
                case .songs:
                    songs = result.songs ?? []
                    updateSongPage(result, limit: 100)
                case .artists:
                    artists = result.artists ?? []
                    updateCardPage(tab, count: artists.count, total: result.artistCount, limit: 50)
                case .albums:
                    albums = result.albums ?? []
                    updateCardPage(tab, count: albums.count, total: result.albumCount, limit: 50)
                default:
                    playlists = result.playlists ?? []
                    updateCardPage(tab, count: playlists.count, total: result.playlistCount, limit: 50)
                }
            }
            snapshots[tab] = Snapshot(songs: songs, artists: artists, albums: albums, playlists: playlists, songOffset: songOffset, hasMoreSongs: hasMoreSongs, cardPages: cardPages)
            loadedTabs.insert(tab)
        } catch {
            guard !Task.isCancelled, generation == request else { return }
            errorMessage = error.localizedDescription
        }
    }

    private func updateSongPage(_ result: SearchPage, limit: Int) {
        let count = result.songs?.count ?? 0
        songOffset = count
        hasMoreSongs = count == limit && (result.songCount.map { count < $0 } ?? true)
    }

    func loadMoreSongs() async {
        let activeTab = tab
        guard activeTab == .all || activeTab == .songs,
              loadedTabs.contains(activeTab), hasMoreSongs, !isLoading, !isLoadingMoreSongs else { return }
        let request = generation
        let keyword = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let offset = songOffset
        let limit = activeTab == .all ? 28 : 100
        isLoadingMoreSongs = true
        songPageError = nil
        defer { if generation == request { isLoadingMoreSongs = false } }
        do {
            let result = try await search(keyword, .songs, limit, offset)
            guard !Task.isCancelled, generation == request, tab == activeTab else { return }
            let page = result.songs ?? []
            var seen = Set(songs.map(\.id))
            let additions = page.filter { seen.insert($0.id).inserted }
            songs.append(contentsOf: additions)
            songOffset += page.count
            hasMoreSongs = !additions.isEmpty && page.count == limit
                && (result.songCount.map { songOffset < $0 } ?? true)
            snapshots[activeTab] = Snapshot(songs: songs, artists: artists, albums: albums,
                playlists: playlists, songOffset: songOffset, hasMoreSongs: hasMoreSongs, cardPages: cardPages)
        } catch {
            guard !Task.isCancelled, generation == request, tab == activeTab else { return }
            songPageError = error.localizedDescription
        }
    }

    private func updateCardPage(_ kind: Tab, count: Int, total: Int?, limit: Int) {
        cardPages[kind] = CardPage(offset: count,
            hasMore: count == limit && (total.map { count < $0 } ?? true))
    }

    func horizontalLoading(for kind: Tab) -> HorizontalPageLoading {
        .init(hasMore: cardPages[kind]?.hasMore ?? false,
              isLoading: loadingCards.contains(kind), error: cardErrors[kind],
              loadMore: { [weak self] in await self?.loadMoreCards(kind) }, revision: cardPages[kind]?.offset ?? 0)
    }

    func loadMoreCards(_ kind: Tab) async {
        let activeTab = tab
        guard [.artists, .albums, .playlists].contains(kind),
              activeTab == .all || activeTab == kind,
              loadedTabs.contains(activeTab), !isLoading, !loadingCards.contains(kind),
              let page = cardPages[kind], page.hasMore else { return }
        let request = generation
        let limit = activeTab == .all ? 10 : 50
        let type: SearchKind = kind == .artists ? .artists : kind == .albums ? .albums : .playlists
        loadingCards.insert(kind)
        cardErrors[kind] = nil
        defer { if generation == request { loadingCards.remove(kind) } }
        do {
            let result = try await search(query.trimmingCharacters(in: .whitespacesAndNewlines), type, limit, page.offset)
            guard !Task.isCancelled, generation == request, tab == activeTab else { return }
            let count: Int
            let total: Int?
            let added: Int
            switch kind {
            case .artists:
                count = result.artists?.count ?? 0; total = result.artistCount
                added = Self.appendUnique(result.artists ?? [], to: &artists)
            case .albums:
                count = result.albums?.count ?? 0; total = result.albumCount
                added = Self.appendUnique(result.albums ?? [], to: &albums)
            default:
                count = result.playlists?.count ?? 0; total = result.playlistCount
                added = Self.appendUnique(result.playlists ?? [], to: &playlists)
            }
            let offset = page.offset + count
            cardPages[kind] = CardPage(offset: offset,
                hasMore: added > 0 && count == limit && (total.map { offset < $0 } ?? true))
            snapshots[activeTab] = Snapshot(songs: songs, artists: artists, albums: albums,
                playlists: playlists, songOffset: songOffset, hasMoreSongs: hasMoreSongs, cardPages: cardPages)
        } catch {
            guard !Task.isCancelled, generation == request, tab == activeTab else { return }
            cardErrors[kind] = error.localizedDescription
        }
    }

    private static func appendUnique<Item: Identifiable>(_ page: [Item], to items: inout [Item]) -> Int {
        var seen = Set(items.map(\.id))
        let additions = page.filter { seen.insert($0.id).inserted }
        items += additions
        return additions.count
    }

}

/// The models behind the search page: one for the active platform, or one for
/// the merged results and one per platform while aggregating.
@MainActor
final class SearchSession: ObservableObject {
    enum Scope: Hashable {
        case all
        case platform(MusicProvider)

        var title: String {
            switch self {
            case .all: return String(localized: "综合")
            case .platform(let provider): return provider.shortName
            }
        }
    }

    @Published var scope: Scope = .all
    let aggregate = AggregateSearch()
    private let single: SearchViewModel
    private let merged: SearchViewModel
    private var platforms: [MusicProvider: SearchViewModel] = [:]
    private var query: String

    init(query: String) {
        self.query = query
        single = SearchViewModel(query: query)
        let aggregate = aggregate
        merged = SearchViewModel(query: query, supports: { feature in
            AggregateMode.shared.searchProviders.contains { $0.supports(feature) }
        }, search: { try await aggregate.search($0, $1, $2, $3) })
    }

    func model(aggregating: Bool) -> SearchViewModel {
        guard aggregating else { return single }
        guard case .platform(let provider) = scope else { return merged }
        if let model = platforms[provider] { return model }
        let model = SearchViewModel(query: query, supports: { provider.supports($0) }, search: { keyword, type, limit, offset in
            try await AggregateSearch.request(provider, keyword, type, limit, offset)
        })
        platforms[provider] = model
        return model
    }

    func setQuery(_ newQuery: String) {
        query = newQuery
        for model in [single, merged] + platforms.values { model.setQuery(newQuery) }
    }

    /// The platform order changed: every merged result may be out of date.
    func platformsChanged(to providers: [MusicProvider]) {
        if case .platform(let provider) = scope, !providers.contains(provider) { scope = .all }
        platforms = platforms.filter { providers.contains($0.key) }
        retryMerged()
    }

    func retryMerged() {
        aggregate.reset()
        merged.reset()
    }
}

struct SearchView: View {
    private var phoneLayout = PhonePageLayout()
    @StateObject private var session: SearchSession
    @ObservedObject private var mode = AggregateMode.shared
    @EnvironmentObject private var account: AccountStore
    @State private var searchText: String = ""
    /// The query results are shown for. Typing only loads suggestions;
    /// a suggestion tap or Return commits the query and starts the search.
    @State private var committedQuery: String = ""
    @State private var searchKeywords: [String] = []
    /// Past committed searches, newest first (see `SearchHistoryStore`).
    @State private var searchHistory: [String] = []
    @FocusState private var searchFocused: Bool
    @Binding private var focusRequested: Bool
    #if os(iOS)
    @Environment(\.iPadChrome) private var iPadChrome
    @Environment(\.phoneLandscapeChrome) private var phoneLandscapeChrome
    @Environment(\.topCapsuleActive) private var topCapsuleActive
    @Environment(\.pushedDestination) private var pushedDestination
    /// Phone portrait tab root: the 探索/search row sits where the
    /// navigation bar would be, so the bar itself is hidden (below) and
    /// the row lives in the page's own bounds. Lifting the row into the
    /// bar with an offset left it outside the scroll view's frame, where
    /// hit testing never reached it and the transparent system bar sat
    /// above it — taps on the search capsule did nothing and no keyboard
    /// appeared. A pushed search page keeps its bar (and back button)
    /// and puts the row below it instead.
    private var hidesNavigationBarForHeader: Bool {
        phoneLayout.isEnabled && !phoneLandscapeChrome && pushedDestination == nil
    }
    #endif

    init(query: String, focusRequested: Binding<Bool> = .constant(false)) {
        _focusRequested = focusRequested
        _session = StateObject(wrappedValue: SearchSession(query: query))
        _searchText = State(initialValue: query)
        _committedQuery = State(initialValue: query)
        _searchHistory = State(initialValue: SearchHistoryStore().load())
    }

    var body: some View {
        searchPage
        #if os(iOS)
        // See `hidesNavigationBarForHeader`: without this the sticky
        // header row would have to be offset up into the bar's bounds,
        // where taps never reach the search field. Only applied when
        // hiding, so landscape/pushed pages keep the visibility the
        // shared navigation chrome sets.
        .modifier(ExploreRootNavigationBarHidden(hidden: hidesNavigationBarForHeader))
        #endif
        .onSubmit(of: .search) {
            commitSearch(searchText)
            #if os(iOS)
            if UIDevice.current.userInterfaceIdiom == .pad, iPadChrome == .legacy {
                searchFocused = false
            }
            #endif
        }
        .appTabRootNavigationTitle(committedQuery.isEmpty
                                ? String(localized: "探索")
                                : String(localized: "搜索：\(committedQuery)"))
        .onChange(of: mode.searchProviders) { session.platformsChanged(to: $0) }
        .task(id: "\(MusicProviderContext.shared.current.rawValue):keywords:\(searchText)") {
            searchKeywords = []
            let provider = MusicProviderContext.shared.current
            let keyword = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard provider.supports(.searchSuggestions) else { return }
            do {
                try await Task.sleep(for: .milliseconds(250))
                let items = try await SearchKeywords.load(provider: provider, keyword: keyword)
                guard !Task.isCancelled, keyword == searchText.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
                searchKeywords = Array(items.filter { $0 != keyword }.prefix(8))
            } catch { }
        }
    }

    @ViewBuilder
    private var searchPage: some View {
        if phoneLayout.isEnabled {
            // The field scrolls with the page instead of living in the tab bar.
            searchContent
        } else {
            #if os(iOS)
            searchContent
            #else
            VStack(spacing: 0) {
                inlineSearchField
                    .padding(.horizontal, Theme.Layout.contentInset)
                    .pageHeaderTopPadding(8)
                    .padding(.bottom, Theme.Spacing.component)
                searchContent
            }
            #endif
        }
    }

    private var inlineSearchField: some View { searchField(glass: false) }

    /// Liquid-glass capsule variant for the pinned 探索 header row.
    private var glassSearchField: some View { searchField(glass: true) }

    private func searchField(glass: Bool) -> some View {
        HStack(spacing: Theme.Spacing.small) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("搜索歌曲、歌手、专辑、歌单", text: $searchText)
                .textFieldStyle(.plain)
                .focused($searchFocused)
                #if os(iOS)
                .submitLabel(.search)
                .textInputAutocapitalization(.never)
                #endif
                .autocorrectionDisabled()
                .onSubmit { commitSearch(searchText); searchFocused = false }
                .accessibilityLabel("搜索歌曲、歌手、专辑、歌单")
            if !searchText.isEmpty {
                Button {
                    searchText = ""
                    committedQuery = ""
                    session.setQuery("")
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.pressable)
                .accessibilityLabel("清除搜索")
            }
        }
        .padding(.leading, Theme.Spacing.component)
        .padding(.trailing, searchText.isEmpty ? 16 : 4)
        .frame(height: 48)
        .modifier(SearchFieldSurface(glass: glass))
        #if os(iOS)
        // The whole capsule focuses, not just the text field's own
        // intrinsic height in its middle: tapping the magnifier or the
        // capsule's padding must raise the keyboard too.
        .onTapGesture { if glass { searchFocused = true } }
        #endif
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("iPadSearchBar")
        .task(id: focusRequested) {
            guard focusRequested else { return }
            // Only a sidebar click requests focus. Consume it once the field is
            // visible so returning from a pushed destination cannot replay it.
            await Task.yield()
            guard !Task.isCancelled, focusRequested else { return }
            focusRequested = false
            #if os(macOS)
            // On iPad, opening Explore must not raise the keyboard; the field
            // focuses only when tapped.
            searchFocused = true
            #endif
        }
        .onDisappear { searchFocused = false }
    }

    @ViewBuilder
    private var searchContent: some View {
        mixedResults
    }

    @ViewBuilder
    private var mixedResults: some View {
        #if os(iOS)
        if phoneLayout.isEnabled {
            // 探索 title and search share one pinned row: same height,
            // side by side, and the row stays at the top while the page
            // scrolls under it instead of scrolling away.
            ScenePreservingScrollView(tabRoot: pushedDestination == nil ? .search : nil) {
                exploreScrollContent(includeHeader: false)
                    // Root portrait hides the bar, so the scroll view
                    // starts 44pt higher: pad by the bar row plus the
                    // header's top gap to keep content at the same
                    // absolute position as before. A pushed page keeps
                    // its bar and needs room for the whole header row
                    // under it. Landscape keeps the full inset.
                    .padding(.top, phoneLandscapeChrome ? 64
                             : hidesNavigationBarForHeader
                                ? exploreHeaderTopPadding + 48
                                    + AppTabRootTitleHeader.gapBelow - Theme.Spacing.component
                                    + (topCapsuleActive ? 56 : 0)
                                : Theme.Spacing.small + 48 + AppTabRootTitleHeader.gapBelow)
            }
            .overlay(alignment: .top) { exploreStickyHeader }
            // Scrolling the page either way puts the keyboard away
            // at once, instead of leaving it covering the results.
            // (.interactively only follows a downward drag.)
            .scrollDismissesKeyboard(.immediately)
            // The sticky 探索/search row is pinned to the top of this
            // scroll view; keyboard avoidance must not resize the page
            // under it and shift the row. The keyboard simply covers
            // the bottom of the content (suggestions sit at the top,
            // and the swipe above dismisses it).
            .ignoresSafeArea(.keyboard, edges: .bottom)
        } else {
            ScenePreservingScrollView(tabRoot: pushedDestination == nil ? .search : nil) {
                exploreScrollContent(includeHeader: true)
            }
            .scrollDismissesKeyboard(.immediately)
        }
        #else
        ScenePreservingScrollView {
            exploreScrollContent(includeHeader: true)
        }
        #endif
    }

    #if os(iOS)
    /// Top padding that puts the 探索 text itself where the other tab
    /// roots' titles sit. Those titles (`AppTabRootTitleHeader`, lifted
    /// by `barOverlap` into the 44pt bar row) start 8pt below the status
    /// bar; here the text is centered in a 48pt capsule, so the capsule
    /// starts half the height difference higher and the glyphs land on
    /// the same line. Only the root page (bar hidden, row at the page
    /// top) aligns this way; a pushed page keeps the row below its bar
    /// with the plain small gap, as does landscape.
    private var exploreHeaderTopPadding: CGFloat {
        guard hidesNavigationBarForHeader else { return Theme.Spacing.small }
        let titleLineHeight = UIFont.preferredFont(forTextStyle: .largeTitle).lineHeight
        return max(0, Theme.Spacing.small - (48 - titleLineHeight) / 2)
    }

    /// 探索 title and the liquid-glass search capsule share one floating
    /// row pinned over the scrolling content: both 48pt tall, title text
    /// and field text sized to match, content scrolls underneath.
    private var exploreStickyHeader: some View {
        HStack(alignment: .center, spacing: Theme.Spacing.control) {
            // Capsule mode: the floating top capsule carries the title,
            // so the 探索 capsule leaves the layout entirely — keeping it
            // invisible-but-present pushed the search field off-center.
            // The field then spans the full row with symmetric insets.
            if !topCapsuleActive {
            // Tapping 探索 scrolls the page back to the top, like
            // re-tapping a bottom tab. The whole capsule is the target.
            Button {
                searchFocused = false
                TabRootScrollRegistry.shared.scrollToTop(tab: .search)
            } label: {
                Text("探索")
                    .font(Theme.Typography.pageTitle)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, 16)
                    .frame(height: 48)
                    .modifier(FloatingGlassSurface(shape: Capsule(), interactive: true))
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(.isHeader)
            .accessibilityHint("回到页面顶部")
            }
            glassSearchField
                .frame(maxWidth: .infinity)
                .frame(height: 48)
        }
        // The 探索 capsule's leading edge sits the same distance from
        // the screen edge as the search capsule's trailing edge
        // (`contentInset`, 20pt on phone on both sides), so the row is
        // symmetric. The top padding above still lands the 探索 text
        // on the same line as the other tab roots' titles.
        .padding(.horizontal, phoneLayout.contentInset)
        // Capsule mode: the floating top capsule sits above this row, so
        // the search row (and the content padding above) shift down by
        // the capsule's height instead of hiding under it.
        .padding(.top, exploreHeaderTopPadding
                 + (topCapsuleActive && hidesNavigationBarForHeader ? 56 : 0))
        // No upward offset into the navigation bar row: an offset row
        // sits outside the scroll view's bounds, hit testing stops at
        // those bounds, and the transparent system bar above it takes
        // the tap, so the search field never focused. The root page
        // hides the bar instead (see `hidesNavigationBarForHeader`),
        // which puts this row at the same靠顶 position inside the
        // page's own hittable area; a pushed page shows the row below
        // its bar and back button.
        .aboveHorizontalScroller()
        .zIndex(1)
    }
    #endif

    private func exploreScrollContent(includeHeader: Bool) -> some View {
            VStack(alignment: .leading, spacing: Theme.Spacing.section) {
                if includeHeader {
                #if os(iOS)
                AppTabRootTitleHeader(pageGapBelow: Theme.Spacing.section + 8)
                if UIDevice.current.userInterfaceIdiom == .pad || phoneLayout.isEnabled {
                    inlineSearchField
                        .padding(.horizontal, phoneLayout.contentInset)
                        .pageHeaderTopPadding(8)
                        .aboveHorizontalScroller()
                }
                #else
                if phoneLayout.isEnabled {
                    inlineSearchField
                        .padding(.horizontal, phoneLayout.contentInset)
                        .pageHeaderTopPadding(8)
                        .aboveHorizontalScroller()
                }
                #endif
                }
                if showsSearchHistory {
                    // Field focused with nothing new typed: past searches
                    // sit directly under the search field, above the
                    // hot keywords and shelves below.
                    searchHistorySection
                }
                if isEditingQuery {
                    // While typing, only suggestions are listed — no search
                    // runs until one is picked or Return is pressed.
                    suggestionList
                } else if !showsSearchHistory,
                          MusicProviderContext.shared.current.supports(.searchSuggestions),
                          includeHeader || !searchKeywords.isEmpty {
                    // On the phone the sticky 探索/search row is pinned
                    // above this content with a 12pt gap; an empty chips
                    // row (invisible placeholder chip plus the stack's
                    // section spacing on both sides) pushed 排行榜 and
                    // everything below it ~70pt further down. Collapse
                    // it until keywords actually arrive.
                    keywordChips
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("searchKeywordChips")
                        .accessibilityLabel(searchText.isEmpty ? "热搜" : "搜索建议")
                        .accessibilityHidden(searchKeywords.isEmpty)
                }
                if !isEditingQuery, !committedQuery.trimmingCharacters(in: .whitespaces).isEmpty {
                    let aggregating = !mode.searchProviders.isEmpty
                    let model = session.model(aggregating: aggregating)
                    if aggregating { scopePicker } else { SearchTabPicker(model: model) }
                    SearchResultsView(model: model, query: committedQuery,
                                      merged: aggregating && session.scope == .all ? session : nil,
                                      providers: mode.searchProviders,
                                      source: resultsSource(aggregating: aggregating))
                        .id(aggregating ? session.scope.title : "")
                        .contentCrossfade(on: session.scope)
                } else if !isEditingQuery {
                    // 探索 has no separate 精选 page in any layout: browse here.
                    ExploreShelves()
                }
                PlayerClearanceSpacer()
            }
            .padding(.top, includeHeader ? 0 : Theme.Spacing.component)
            .animation(.easeOut(duration: 0.2), value: showsSearchHistory)
            .modifier(ExploreTitleLift(enabled: includeHeader))
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var trimmedSearchText: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The field holds text that has not been committed as a search yet.
    private var isEditingQuery: Bool {
        !trimmedSearchText.isEmpty
            && trimmedSearchText != committedQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func commitSearch(_ query: String) {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        committedQuery = query
        session.setQuery(query)
        if !query.isEmpty {
            searchHistory = SearchHistoryStore().record(query)
        }
    }

    /// History shows while the field is focused and no new query is being
    /// typed; typing swaps it for suggestions, losing focus (including
    /// the iOS scroll-to-dismiss swipe) hides it again.
    private var showsSearchHistory: Bool {
        searchFocused && !isEditingQuery && !searchHistory.isEmpty
    }

    private var historyChipHeight: CGFloat {
        #if os(macOS)
        32
        #else
        44
        #endif
    }

    /// Past searches as wrapping chips under the search field. Chips,
    /// not rows: on iOS scrolling dismisses the keyboard (and with it
    /// this section), so all 20 entries must fit above the keyboard.
    private var searchHistorySection: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.control) {
            HStack(spacing: Theme.Spacing.control) {
                Label("搜索历史", systemImage: "clock")
                    .font(Theme.Typography.secondary.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Button {
                    SearchHistoryStore().clear()
                    searchHistory = []
                } label: {
                    Label("清除", systemImage: "trash")
                        .font(Theme.Typography.secondary)
                        .foregroundStyle(.secondary)
                        .frame(minHeight: historyChipHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.pressable)
                .accessibilityLabel("清除搜索历史")
            }
            SearchHistoryFlowLayout(spacing: Theme.Spacing.small) {
                ForEach(searchHistory, id: \.self) { keyword in
                    Button { applyKeyword(keyword) } label: {
                        Text(keyword)
                            .font(Theme.Typography.body)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .padding(.horizontal, 14)
                            .frame(minHeight: historyChipHeight)
                            .frame(maxWidth: 280)
                            .background(.primary.opacity(0.06), in: Capsule())
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.pressable)
                    .contextMenu {
                        Button(role: .destructive) {
                            searchHistory = SearchHistoryStore().remove(keyword)
                        } label: {
                            Label("删除这条历史", systemImage: "trash")
                        }
                    }
                    .accessibilityLabel("搜索\(keyword)")
                    #if os(macOS)
                    .accessibilityHint("右键可删除这条历史")
                    #else
                    .accessibilityHint("长按可删除这条历史")
                    #endif
                }
            }
        }
        .padding(.horizontal, Theme.Layout.contentInset)
        // The shelves below expand upward on iOS 16 and would swallow
        // taps on the last chip row; stay above them (see AGENTS.md).
        .aboveHorizontalScroller()
        .transition(.opacity.combined(with: .move(edge: .top)))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("searchHistory")
        .accessibilityLabel("搜索历史")
    }

    /// Suggestions as a plain list while typing; picking one searches it.
    private var suggestionList: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(searchKeywords, id: \.self) { keyword in
                Button { applyKeyword(keyword) } label: {
                    HStack(spacing: Theme.Spacing.control) {
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(.secondary)
                        Text(keyword)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                        Image(systemName: "arrow.up.left")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.horizontal, Theme.Layout.contentInset)
                    .frame(minHeight: 48)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Divider().padding(.leading, Theme.Layout.contentInset + 28)
            }
            if searchKeywords.isEmpty {
                Text("输入关键词后按回车搜索")
                    .font(Theme.Typography.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, Theme.Layout.contentInset)
                    .padding(.vertical, Theme.Spacing.small)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("searchSuggestionList")
        .accessibilityLabel("搜索建议")
    }

    /// Shared scrolling gives the row room for a finger's contact radius on
    /// iPadOS 16; the minimum width and spacing keep one finger contact from
    /// also covering the neighbouring chip, which iOS 16 resolves as no tap.
    /// The row always keeps one chip's height, so loading or clearing the
    /// keywords never shifts the content below it.
    private var keywordChips: some View {
        ZStack(alignment: .leading) {
            // An invisible chip sizes the row while no keywords are shown.
            Button("热搜") {}.buttonStyle(.bordered).hidden()
            ScenePreservingScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(searchKeywords, id: \.self) { keyword in
                        Button { applyKeyword(keyword) } label: {
                            Text(keyword).frame(minWidth: 52)
                        }
                        .buttonStyle(.bordered)
                    }
                }
                .padding(.horizontal, Theme.Layout.contentInset)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .animation(.easeOut(duration: 0.2), value: searchKeywords)
    }

    private func resultsSource(aggregating: Bool) -> SearchKindRoute.Source {
        guard aggregating else { return .current }
        if case .platform(let provider) = session.scope { return .platform(provider) }
        return .merged
    }

    /// End text input before replacing the query: an active iPad input
    /// session can otherwise keep its own text and swallow the chip tap.
    private func applyKeyword(_ keyword: String) {
        searchFocused = false
        searchText = keyword
        commitSearch(keyword)
    }

    private var scopePicker: some View {
        LiquidGlassSegmentedControl(
            options: [.init(value: SearchSession.Scope.all, title: Text("综合"))]
                + mode.searchProviders.map {
                    .init(value: SearchSession.Scope.platform($0), title: Text($0.shortName))
                },
            selection: $session.scope
        )
        .padding(.horizontal, Theme.Layout.contentInset)
        .accessibilityIdentifier("searchScopePicker")
    }
}

/// The in-scroll title header lifts into the bar row; the pinned 探索
/// header already sits at the top, so its content must not lift.
private struct ExploreTitleLift: ViewModifier {
    let enabled: Bool
    @ViewBuilder
    func body(content: Content) -> some View {
        if enabled { content.appTabRootTitleLift() } else { content }
    }
}

private struct SearchTabPicker: View {
    @ObservedObject var model: SearchViewModel

    var body: some View {
        LiquidGlassSegmentedControl(
            options: SearchViewModel.Tab.allCases
                .filter { SearchViewModel.supports($0, provider: MusicProviderContext.shared.current) }
                .map { .init(value: $0, title: Text(LocalizedStringKey($0.rawValue))) },
            selection: $model.tab
        )
        .padding(.horizontal, Theme.Layout.contentInset)
    }
}

/// Search-result switcher as a liquid-glass slider: a fully transparent
/// glass track with a glass pill that springs between segments. Tapping a
/// segment selects it; dragging horizontally pulls the pill along with the
/// finger (slightly squashed, liquid-style) and it snaps to the nearest
/// segment on release. Vertical drags are left to the page scroll.
struct LiquidGlassSegmentedControl<Value: Hashable>: View {
    struct Option: Identifiable {
        let value: Value
        let title: Text
        var id: Value { value }
    }

    let options: [Option]
    @Binding var selection: Value
    /// Finger x while sliding, in the track's coordinates.
    @State private var dragX: CGFloat?
    @State private var trackWidth: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    private var trackHeight: CGFloat {
        #if os(macOS)
        36
        #else
        44
        #endif
    }
    private let inset: CGFloat = 4

    private var selectedIndex: Int {
        options.firstIndex { $0.value == selection } ?? 0
    }

    var body: some View {
        GeometryReader { proxy in
            let segmentWidth = max((proxy.size.width - inset * 2) / CGFloat(max(options.count, 1)), 1)
            ZStack(alignment: .leading) {
                indicator(segmentWidth: segmentWidth, trackWidth: proxy.size.width)
                HStack(spacing: 0) {
                    ForEach(options) { option in
                        segment(option, width: segmentWidth)
                    }
                }
                .padding(.horizontal, inset)
            }
        }
        .frame(height: trackHeight)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { trackWidth = $0 }
        .background {
            Color.clear.compatGlass(in: Capsule())
        }
        .contentShape(Capsule())
        .simultaneousGesture(slideGesture)
        // Sits directly above the results shelves; on iOS 16 their
        // expanded hit area would otherwise swallow taps (AGENTS.md).
        .aboveHorizontalScroller()
        .accessibilityElement(children: .contain)
    }

    private func segment(_ option: Option, width: CGFloat) -> some View {
        let isSelected = option.value == selection
        return Button {
            select(option.value)
        } label: {
            option.title
                .font(Theme.Typography.secondary.weight(isSelected ? .semibold : .regular))
                .foregroundStyle(isSelected ? .primary : .secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(width: width, height: trackHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }

    private func indicator(segmentWidth: CGFloat, trackWidth: CGFloat) -> some View {
        let restingX = inset + CGFloat(selectedIndex) * segmentWidth
        let x: CGFloat
        if let dragX {
            // Center the pill under the finger, clamped inside the track.
            x = min(max(dragX - segmentWidth / 2, inset),
                    max(trackWidth - inset - segmentWidth, inset))
        } else {
            x = restingX
        }
        return Capsule()
            .fill(Color.primary.opacity(colorScheme == .dark ? 0.16 : 0.10))
            .frame(width: segmentWidth, height: trackHeight - inset * 2)
            .compatGlass(interactive: true, in: Capsule())
            .overlay {
                Capsule().stroke(
                    LinearGradient(colors: [.white.opacity(colorScheme == .dark ? 0.35 : 0.65),
                                            .white.opacity(0.08)],
                                   startPoint: .top, endPoint: .bottom),
                    lineWidth: 1)
            }
            .shadow(color: .black.opacity(colorScheme == .dark ? 0.25 : 0.10), radius: 6, y: 2)
            .scaleEffect(x: dragX == nil ? 1 : 1.06, y: dragX == nil ? 1 : 0.94)
            .offset(x: x)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .animation(dragX == nil ? settleAnimation : .interactiveSpring(response: 0.18, dampingFraction: 0.8),
                       value: x)
            .animation(settleAnimation, value: dragX == nil)
    }

    private var settleAnimation: Animation? {
        reduceMotion ? nil : .spring(response: 0.38, dampingFraction: 0.78)
    }

    private func select(_ value: Value) {
        guard value != selection else { return }
        withAnimation(settleAnimation) { selection = value }
    }

    private var slideGesture: some Gesture {
        DragGesture(minimumDistance: 12)
            .onChanged { value in
                // Only claim clearly horizontal drags; vertical ones
                // belong to the page scroll (and keyboard dismissal).
                guard abs(value.translation.width) > abs(value.translation.height) else { return }
                dragX = value.location.x
            }
            .onEnded { value in
                guard dragX != nil else { return }
                dragX = nil
                // Snap to the segment under the release point.
                guard !options.isEmpty, trackWidth > inset * 2 else { return }
                let segmentWidth = (trackWidth - inset * 2) / CGFloat(options.count)
                let index = Int((value.location.x - inset) / segmentWidth)
                select(options[min(max(index, 0), options.count - 1)].value)
            }
    }
}

/// One kind of search result in full, pushed from a section title of the
/// mixed results so the back button returns to them.
struct SearchKindRoute: Hashable {
    enum Source: Hashable {
        /// The active platform outside aggregate mode.
        case current
        /// Every searched platform merged.
        case merged
        case platform(MusicProvider)
    }

    let query: String
    let kind: SearchViewModel.Tab
    let source: Source
}

struct SearchKindView: View {
    let route: SearchKindRoute
    @StateObject private var session: SearchSession
    @ObservedObject private var mode = AggregateMode.shared

    init(route: SearchKindRoute) {
        self.route = route
        _session = StateObject(wrappedValue: Self.makeSession(route))
    }

    private static func makeSession(_ route: SearchKindRoute) -> SearchSession {
        let session = SearchSession(query: route.query)
        if case .platform(let provider) = route.source { session.scope = .platform(provider) }
        session.model(aggregating: route.source != .current).tab = route.kind
        return session
    }

    var body: some View {
        ScenePreservingScrollView {
            VStack(alignment: .leading, spacing: 0) {
                SearchResultsView(model: session.model(aggregating: route.source != .current),
                                  query: route.query,
                                  merged: route.source == .merged ? session : nil,
                                  providers: mode.searchProviders,
                                  source: route.source)
                PlayerClearanceSpacer()
            }
            .padding(.top, Theme.Layout.contentInset)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .navigationTitle(LocalizedStringKey(route.kind.rawValue))
    }
}

/// One scope's results: every kind side by side, or one kind in full.
private struct SearchResultsView: View {
    @ObservedObject var model: SearchViewModel
    let query: String
    /// Set for the merged results of every platform.
    let merged: SearchSession?
    let providers: [MusicProvider]
    /// Where a section title's full list loads its results from.
    let source: SearchKindRoute.Source
    private var phoneLayout = PhonePageLayout()
    @ObservedObject private var aggregate: AggregateSearch
    @Environment(\.openDestination) private var openDestination

    init(model: SearchViewModel, query: String, merged: SearchSession?, providers: [MusicProvider],
         source: SearchKindRoute.Source) {
        self.model = model
        self.query = query
        self.merged = merged
        self.providers = providers
        self.source = source
        _aggregate = ObservedObject(wrappedValue: merged?.aggregate ?? Self.unused)
    }

    private static let unused = AggregateSearch()

    private struct LoadKey: Hashable {
        let tab: SearchViewModel.Tab
        let query: String
        let providers: [MusicProvider]
    }

    /// Nothing is known yet: typing and the request itself both show the skeleton.
    private var isPending: Bool {
        currentEmpty && model.errorMessage == nil && (model.isLoading || !model.loadedTabs.contains(model.tab))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: model.tab == .all ? HomeLayout.sectionSpacing : 0) {
            if merged != nil, !aggregate.failedProviders.isEmpty, model.errorMessage == nil { failureNotice }
            if let error = model.errorMessage {
                ErrorStateView(message: error) { Task { await model.load(tab: model.tab) } }
                    .frame(minHeight: 300)
            } else if isPending {
                if model.tab == .all || model.tab == .songs {
                    VStack(alignment: .leading, spacing: HomeLayout.songHeaderSpacing) {
                        if model.tab == .all { songsHeader }
                        MusicLibraryLoadingView(rowsPerColumn: model.tab == .all ? SearchLayout.songRows : 7,
                                                scrollsHorizontally: model.tab == .all, showsHorizontalPanel: false)
                    }
                } else {
                    ProgressView().frame(maxWidth: .infinity, minHeight: 300)
                }
            } else {
                tabContent
            }
        }
        .environment(\.denseTrackRows, model.tab == .all)
        .environment(\.trackVersions, merged == nil ? [:] : aggregate.versions.songs)
        .environment(\.showsTrackPlatformMarks, false)
        .contentCrossfade(on: model.tab)
        .loadingCrossfade(isPending)
        .task(id: LoadKey(tab: model.tab, query: query, providers: merged == nil ? [] : providers)) {
            if !model.loadedTabs.contains(model.tab) {
                do { try await Task.sleep(nanoseconds: 400_000_000) } catch { return }
            }
            await model.load(tab: model.tab)
        }
    }

    private var failureNotice: some View {
        let names = providers.filter(aggregate.failedProviders.contains).map(\.shortName).joined(separator: "、")
        return HStack(spacing: Theme.Spacing.control) {
            Text("\(names)搜索失败").foregroundStyle(.secondary)
            Button("重试") {
                merged?.retryMerged()
                Task { await model.load(tab: model.tab) }
            }
        }
        .font(Theme.Typography.secondary)
        .padding(.horizontal, Theme.Layout.contentInset)
    }

    private var songsHeader: some View {
        SectionHeader(title: "单曲") { showAll(.songs) }
            .frame(minHeight: HomeLayout.songHeaderHeight)
            .padding(.horizontal, Theme.Layout.contentInset)
    }

    /// A section title opens that kind's full list as its own page.
    private func showAll(_ kind: SearchViewModel.Tab) {
        let keyword = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else { return }
        openDestination(.searchKind(SearchKindRoute(query: keyword, kind: kind, source: source)))
    }

    private var currentEmpty: Bool {
        switch model.tab {
        case .all: return model.songs.isEmpty && model.artists.isEmpty && model.albums.isEmpty && model.playlists.isEmpty
        case .songs: return model.songs.isEmpty
        case .artists: return model.artists.isEmpty
        case .albums: return model.albums.isEmpty
        case .playlists: return model.playlists.isEmpty
        }
    }

    @ViewBuilder
    private func songResults(_ tracks: [Track]) -> some View {
        MusicTrackPanel(tracks: tracks, onLastTrackAppear: requestMoreSongs)
    }

    private func requestMoreSongs() {
        guard model.songPageError == nil else { return }
        Task { await model.loadMoreSongs() }
    }

    @ViewBuilder
    private var songPageFooter: some View {
        if model.isLoadingMoreSongs, model.tab == .songs {
            MusicLibraryLoadingView(rowsPerColumn: 2)
        } else if model.songPageError != nil {
            Button("加载更多失败，点击重试") {
                Task { await model.loadMoreSongs() }
            }
            .frame(maxWidth: .infinity)
        }
    }

    @ViewBuilder
    private var tabContent: some View {
        switch model.tab {
        case .all:
            if !model.songs.isEmpty {
                VStack(alignment: .leading, spacing: HomeLayout.songHeaderSpacing) {
                    songsHeader
                    MusicTrackPanel(tracks: model.songs, scrollsHorizontally: true,
                                    horizontalRowLimit: SearchLayout.songRows,
                                    showsHorizontalPanel: false,
                                    horizontalLoading: .init(hasMore: model.hasMoreSongs,
                                        isLoading: model.isLoadingMoreSongs, error: model.songPageError,
                                        loadMore: { await model.loadMoreSongs() }),
                                    showsRowSeparators: false)
                }
            }
            if !model.artists.isEmpty {
                Shelf(title: "歌手", seeAll: { showAll(.artists) },
                      itemCount: model.artists.count, resetKey: model.artists.first?.id,
                      loading: model.horizontalLoading(for: .artists), cornerRadius: Theme.Radius.artist, cardWidth: SearchLayout.artistSize) { visibleCount in
                    artistCards(model.artists.prefix(visibleCount))
                }
            }
            if !model.albums.isEmpty {
                Shelf(title: "专辑", seeAll: { showAll(.albums) },
                      itemCount: model.albums.count, resetKey: model.albums.first?.id,
                      loading: model.horizontalLoading(for: .albums)) { visibleCount in
                    albumCards(model.albums.prefix(visibleCount))
                }
            }
            if !model.playlists.isEmpty {
                Shelf(title: "歌单", seeAll: { showAll(.playlists) },
                      itemCount: model.playlists.count, resetKey: model.playlists.first?.id,
                      loading: model.horizontalLoading(for: .playlists)) { visibleCount in
                    playlistCards(model.playlists.prefix(visibleCount))
                }
            }
            if currentEmpty, !model.isLoading {
                EmptyStateView(icon: "magnifyingglass", title: "没有找到相关结果")
                    .frame(minHeight: 300)
            }
        case .songs:
            songResults(model.songs)
            songPageFooter
        case .artists:
            CardGrid(minWidth: 140, fixedColumnWidth: false) {
                artistCards(model.artists)
            }
            .padding(.horizontal, Theme.Layout.contentInset)
        case .albums:
            CardGrid {
                albumCards(model.albums)
            }
            .padding(.horizontal, Theme.Layout.contentInset)
        case .playlists:
            CardGrid {
                playlistCards(model.playlists)
            }
            .padding(.horizontal, Theme.Layout.contentInset)
        }
    }

    private func artistCards(_ items: some Collection<ArtistSummary>) -> some View {
        ForEach(Array(items)) { artist in
            // Use the shared route so pushed pages receive iPad clearance,
            // the back row, and navigation-path lifecycle handling.
            NavigationLink(value: Destination.artist(artist.id)) {
                SearchArtistCard(artist: artist)
            }
            .buttonStyle(.cardPress)
            .contextMenu { versionMenu(aggregate.versions.artists[artist.id]) { .artist($0.id) } }
        }
    }

    private func albumCards(_ items: some Collection<AlbumSummary>) -> some View {
        ForEach(Array(items)) { album in
            NavigationLink(value: Destination.album(album.id)) {
                CoverCardBody(
                    coverURL: album.picUrl?.resizedImageURL(384),
                    title: album.name,
                    subtitle: album.artistName,
                    hoverZoomsArtwork: true
                )
            }
            .buttonStyle(.cardPress)
            .homeCoverPlayButton(context: .album(id: album.id, name: album.name), title: album.name)
            .contextMenu {
                // Play/open first: the version menu alone is empty for
                // single-platform albums, so long-press showed nothing.
                Button {
                    PlayerService.shared.play(context: .album(id: album.id, name: album.name))
                } label: { Label("播放", systemImage: "play") }
                Button { openDestination(.album(album.id)) } label: {
                    Label("打开专辑", systemImage: "music.note.list")
                }
                versionMenu(aggregate.versions.albums[album.id]) { .album($0.id) }
            }
        }
    }

    private func playlistCards(_ items: some Collection<PlaylistSummary>) -> some View {
        ForEach(Array(items)) { playlist in
            NavigationLink(value: Destination.playlist(playlist.id)) {
                PlaylistCoverCard(playlist: playlist, badge: merged == nil ? nil : PlatformCatalogStore.shared.provider(ofID: playlist.id), hoverZoomsArtwork: true)
            }
            .buttonStyle(.cardPress)
            .homeCoverPlayButton(context: .playlist(id: playlist.id, name: playlist.name), title: playlist.name)
            .coverLongPressMenu(context: .playlist(id: playlist.id, name: playlist.name))
        }
    }

    @ViewBuilder
    private func versionMenu<Item>(_ hits: [AggregateSearch.Hit<Item>]?,
                                   destination: @escaping (Item) -> Destination) -> some View {
        if merged != nil, let hits, hits.count > 1 {
            ForEach(hits, id: \.provider) { hit in
                Button("在\(hit.provider.name)中查看") { openDestination(destination(hit.item)) }
            }
        }
    }
}

/// Circular artist avatar; fills its column inside `CardGrid`, fixed
/// size in a horizontal shelf. Reads the grid's environment itself, as
/// the results view sits outside the grid.
private struct SearchArtistCard: View {
    let artist: ArtistSummary
    @Environment(\.flexibleCardWidth) private var flexibleCardWidth
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovering = false

    var body: some View {
        VStack(spacing: Theme.Spacing.small) {
            avatar
                // macOS: pointer over the card gently enlarges just the
                // avatar (Apple Music style); the name stays put.
                .scaleEffect(isHovering && !reduceMotion ? 1.04 : 1)
                .shadow(color: isHovering ? .black.opacity(0.18) : .clear,
                        radius: isHovering ? 10 : 0,
                        y: isHovering ? 4 : 0)
                .zIndex(isHovering ? 1 : 0)
                .animation(AppAnimation.spring, value: isHovering)
            Text(artist.name)
                .font(Theme.Typography.body.weight(.medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
        }
        .frame(width: flexibleCardWidth ? nil : SearchLayout.artistSize)
        .frame(maxWidth: flexibleCardWidth ? .infinity : nil)
        .contentShape(Rectangle())
        #if os(macOS)
        .scrollAwareHover(pointingHand: true) { isHovering = $0 }
        #endif
    }

    @ViewBuilder
    private var avatar: some View {
        if flexibleCardWidth {
            Color.clear
                .aspectRatio(1, contentMode: .fit)
                .overlay { CachedAsyncImage(url: artist.picUrl?.resizedImageURL(256)) }
                .clipShape(Circle())
        } else {
            CachedAsyncImage(url: artist.picUrl?.resizedImageURL(256))
                .frame(width: SearchLayout.artistSize, height: SearchLayout.artistSize)
                .clipShape(Circle())
        }
    }
}

/// Persisted 探索 search history: newest first, de-duplicated
/// (case-insensitively, keeping the newest spelling), capped at 20.
struct SearchHistoryStore {
    static let limit = 20
    static let defaultsKey = "explore.searchHistory"

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func load() -> [String] {
        Self.sanitized(defaults.stringArray(forKey: Self.defaultsKey) ?? [])
    }

    @discardableResult
    func record(_ query: String) -> [String] {
        save(Self.inserting(query, into: load()))
    }

    @discardableResult
    func remove(_ query: String) -> [String] {
        save(load().filter { $0.lowercased() != query.lowercased() })
    }

    func clear() {
        defaults.removeObject(forKey: Self.defaultsKey)
    }

    private func save(_ entries: [String]) -> [String] {
        defaults.set(entries, forKey: Self.defaultsKey)
        return entries
    }

    static func inserting(_ query: String, into entries: [String]) -> [String] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return sanitized(entries) }
        return sanitized([query] + entries.filter { $0.lowercased() != query.lowercased() })
    }

    static func sanitized(_ entries: [String]) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        for entry in entries {
            let trimmed = entry.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seen.insert(trimmed.lowercased()).inserted else { continue }
            result.append(trimmed)
            if result.count == limit { break }
        }
        return result
    }
}

/// Left-aligned wrapping rows for the search-history chips.
private struct SearchHistoryFlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > maxWidth {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: maxWidth.isFinite ? maxWidth : max(0, x - spacing),
                      height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

private enum SearchLayout {
    static let songRows = 5
    static let artistSize: CGFloat = 128
}


#if os(iOS)
/// Hides the navigation bar only on the phone-portrait 探索 tab root,
/// where the sticky title/search row takes the bar's place. A no-op
/// elsewhere so the shared navigation chrome keeps control there.
private struct ExploreRootNavigationBarHidden: ViewModifier {
    let hidden: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if hidden {
            // The preference is what actually hides the bar: the shared
            // navigation chrome wraps this page from outside and its
            // toolbar visibility overrides the `.hidden` below, which is
            // kept only so the first frame starts hidden too. Without
            // the preference the bar kept its 44pt row and the whole
            // page (sticky row and content) sat a bar height too low.
            content
                .toolbar(.hidden, for: .navigationBar)
                .appNavigationBarHidden(true)
        } else {
            content.appNavigationBarHidden(false)
        }
    }
}
#endif

/// Search field surface: plain tinted rounded rect inline, liquid-glass
/// capsule in the pinned 探索 header.
private struct SearchFieldSurface: ViewModifier {
    let glass: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if glass {
            content
                .modifier(FloatingGlassSurface(shape: Capsule(), interactive: true))
                .contentShape(Capsule())
        } else {
            content
                .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
        }
    }
}
