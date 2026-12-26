import Foundation

/// What a motion cover is matched by: a song when there is one, else the
/// album alone (Cover Flow's album cards have no song to verify with).
struct MotionCoverLookup: Equatable, Hashable, Sendable {
    let title: String?
    let artists: [String]
    let album: String
    let duration: TimeInterval
    var aliases: [String] = []
    var artistAliases: [Set<String>] = []

    var artist: String { artists.first ?? "" }

    init(track: Track) {
        title = track.name
        artists = track.artists.map(\.name)
        album = track.album.name
        duration = track.duration
        aliases = track.alias + track.transNames
        artistAliases = RecordingArtistAliases.shared.keys(for: track)
    }

    init(album: String, artist: String) {
        title = nil
        artists = [artist]
        self.album = album
        duration = 0
    }

    var target: RecordingTarget {
        RecordingTarget(title: title ?? album, artists: artists, album: album,
                        duration: duration, aliases: aliases, artistAliases: artistAliases)
    }
}

/// Finds the Apple Music release a song belongs to. Motion artwork is made for
/// one release, so the release has to match, not just the song: the wrong
/// moving cover is worse than the right still one.
struct MotionCoverMatcher: Sendable {
    enum Outcome: Equatable, Sendable {
        case video(albumID: String, playlist: URL)
        /// The release was found and has no motion artwork.
        case noVideo
        case unmatched
    }

    /// Album pages opened per song at most.
    static let pageLimit = 4

    /// The search page for a term, and the page of an album. Both throw when
    /// the network fails, which must not be remembered as "no such album".
    let searchPage: @Sendable (String) async throws -> String
    let albumPage: @Sendable (String) async throws -> String

    func find(_ track: Track) async throws -> Outcome {
        try await find(MotionCoverLookup(track: track))
    }

    func find(_ lookup: MotionCoverLookup) async throws -> Outcome {
        let target = lookup.target
        let artist = lookup.artist
        guard !target.album.isEmpty, !artist.isEmpty else { return .unmatched }
        var opened = Set<String>()
        var matched = false

        func open(_ ids: [String]) async throws -> Outcome? {
            for id in ids where opened.count < Self.pageLimit && opened.insert(id).inserted {
                try Task.checkCancellation()
                guard let album = AppleMusicPage.album(try await albumPage(id)),
                      Self.accepts(album, lookup: lookup, target: target) else { continue }
                matched = true
                if let playlist = album.tallVideo ?? album.squareVideo { return .video(albumID: album.id, playlist: playlist) }
            }
            return nil
        }

        // By album first: its own page settles both questions at once.
        if let hits = AppleMusicPage.search(try await searchPage("\(lookup.album) \(artist)")) {
            let albums = hits.albums.filter {
                Self.sameRelease($0.title, lookup.album) && RecordingMatcher.creditsMainArtist($0.artists, target: target)
            }
            // "Midnights" before "Midnights (3am Edition)", whose cover differs.
            let exact = albums.filter { Self.exactTitle($0.title, lookup.album) }
            if let found = try await open((exact.isEmpty ? albums : exact).map(\.id)) { return found }
        }
        if matched { return .noVideo }
        // Compilations and albums filed under another artist: by the song.
        guard lookup.title != nil else { return .unmatched }
        if let hits = AppleMusicPage.search(try await searchPage(RecordingTitle.searchKeyword(
            title: lookup.title ?? "", artist: artist))) {
            let songs = hits.songs.filter {
                RecordingMatcher.titleMatch($0.title, target: target) != nil
                    && RecordingMatcher.creditsMainArtist($0.artists, target: target)
            }
            if let found = try await open(songs.map(\.albumID)) { return found }
        }
        return matched ? .noVideo : .unmatched
    }

    /// The same release, and the song is on it at the same length. An
    /// album-only lookup has no song to check; the release and its artist
    /// (already matched by the caller) are the identity.
    static func accepts(_ album: AppleMusicPage.Album, lookup: MotionCoverLookup, target: RecordingTarget) -> Bool {
        guard sameRelease(album.title, lookup.album) else { return false }
        guard lookup.title != nil, lookup.duration > 0 else { return true }
        return album.tracks.contains {
            RecordingMatcher.score(title: $0.title, artists: [$0.artist] + album.artists, album: album.title,
                                   duration: $0.duration, target: target, policy: .playback) != nil
        }
    }

    static func sameRelease(_ lhs: String, _ rhs: String) -> Bool {
        let lhs = RecordingTitle(plainAlbum(lhs)), rhs = RecordingTitle(plainAlbum(rhs))
        return !lhs.base.isEmpty && lhs.base == rhs.base && lhs.versions == rhs.versions
    }

    private static func exactTitle(_ lhs: String, _ rhs: String) -> Bool {
        RecordingMatcher.normalized(plainAlbum(lhs)) == RecordingMatcher.normalized(plainAlbum(rhs))
    }

    /// Apple files singles as "稻香 - Single"; other catalogs use the bare title.
    private static func plainAlbum(_ title: String) -> String {
        title.replacingOccurrences(of: #"\s+-\s+(single|ep)$"#, with: "", options: [.regularExpression, .caseInsensitive])
    }
}
