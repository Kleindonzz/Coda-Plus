import Combine
import Foundation

/// A playlist that lives in Coda itself, not on any music platform. Its songs
/// keep the platform each came from, so one list can mix every platform and
/// survives signing out of all of them.
struct CodaPlaylist: Codable, Hashable, Identifiable {
    let id: UUID
    var name: String
    var tracks: [Track]
    let createdAt: Date
    var updatedAt: Date

    init(id: UUID = UUID(), name: String, tracks: [Track] = [],
         createdAt: Date = .now, updatedAt: Date = .now) {
        self.id = id
        self.name = name
        self.tracks = Self.deduplicated(tracks)
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    var coverURL: String? { tracks.first?.album.picUrl }

    /// The card the library grid shows for this list.
    var summary: PlaylistSummary {
        PlaylistSummary(id: 0, name: name, coverURL: coverURL, trackCount: tracks.count)
    }

    func contains(_ trackID: Int) -> Bool { tracks.contains { $0.id == trackID } }

    /// First copy wins; a song already in the list is never added twice.
    static func deduplicated(_ tracks: [Track]) -> [Track] {
        var seen: Set<Int> = []
        return tracks.filter { seen.insert($0.id).inserted }
    }

    /// `existing` with the new songs of `adding` appended, and how many were new.
    static func merging(existing: [Track], adding: [Track]) -> (tracks: [Track], added: Int) {
        let merged = deduplicated(existing + adding)
        return (merged, merged.count - deduplicated(existing).count)
    }
}

/// Coda's own playlists, kept as one JSON file beside the playlist snapshots.
/// The file is user data: it stays in backups, unlike the audio cache.
@MainActor
final class CodaPlaylistStore: ObservableObject {
    static let shared = CodaPlaylistStore(
        fileURL: CodaPaths.applicationSupport.appendingPathComponent("coda-playlists.json"))

    @Published private(set) var playlists: [CodaPlaylist] = []
    private let fileURL: URL

    init(fileURL: URL) {
        self.fileURL = fileURL
        if let data = try? Data(contentsOf: fileURL),
           let saved = try? JSONDecoder().decode([CodaPlaylist].self, from: data) {
            playlists = saved
        }
    }

    func playlist(_ id: UUID) -> CodaPlaylist? { playlists.first { $0.id == id } }

    @discardableResult
    func create(name: String, tracks: [Track] = []) -> CodaPlaylist {
        let playlist = CodaPlaylist(name: Self.cleaned(name), tracks: tracks)
        playlists.insert(playlist, at: 0)
        save()
        return playlist
    }

    func rename(_ id: UUID, name: String) {
        let name = Self.cleaned(name)
        guard !name.isEmpty, let index = playlists.firstIndex(where: { $0.id == id }),
              playlists[index].name != name else { return }
        playlists[index].name = name
        playlists[index].updatedAt = .now
        save()
    }

    func delete(_ id: UUID) {
        guard playlists.contains(where: { $0.id == id }) else { return }
        playlists.removeAll { $0.id == id }
        save()
    }

    /// Adds the songs the list does not have yet; returns how many were new.
    @discardableResult
    func add(_ tracks: [Track], to id: UUID) -> Int {
        guard let index = playlists.firstIndex(where: { $0.id == id }) else { return 0 }
        let merged = CodaPlaylist.merging(existing: playlists[index].tracks, adding: tracks)
        guard merged.added > 0 else { return 0 }
        playlists[index].tracks = merged.tracks
        playlists[index].updatedAt = .now
        save()
        return merged.added
    }

    /// Removes songs by ID; returns how many were taken out.
    @discardableResult
    func remove(trackIDs: Set<Int>, from id: UUID) -> Int {
        guard let index = playlists.firstIndex(where: { $0.id == id }) else { return 0 }
        let before = playlists[index].tracks.count
        playlists[index].tracks.removeAll { trackIDs.contains($0.id) }
        let removed = before - playlists[index].tracks.count
        guard removed > 0 else { return 0 }
        playlists[index].updatedAt = .now
        save()
        return removed
    }

    func contains(trackID: Int, in id: UUID) -> Bool {
        playlist(id)?.contains(trackID) ?? false
    }

    private static func cleaned(_ name: String) -> String {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? String(localized: "未命名歌单") : name
    }

    private func save() {
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(playlists).write(to: fileURL, options: .atomic)
        } catch {
            ToastCenter.shared.show(String(localized: "Coda 歌单保存失败：\(error.localizedDescription)"))
        }
    }
}

/// Which library playlists the user hid with the eye toggle, kept on this
/// device next to the saved order. IDs are the library entries' own
/// (`provider:playlistID`, `coda:uuid`), so hiding survives reordering.
enum LibraryPlaylistVisibility {
    static let storageKey = "libraryHiddenPlaylists"

    static func decode(_ stored: String) -> Set<String> {
        Set(stored.split(separator: "\n").map(String.init))
    }

    static func encode(_ ids: Set<String>) -> String {
        ids.sorted().joined(separator: "\n")
    }

    /// The entries still shown, in their given order.
    static func visible<Entry>(_ entries: [Entry], hidden: Set<String>,
                               id: (Entry) -> String) -> [Entry] {
        guard !hidden.isEmpty else { return entries }
        return entries.filter { !hidden.contains(id($0)) }
    }

    /// A platform whose playlists are all hidden shows no shelf or title;
    /// a platform with nothing loaded yet keeps its (loading/error) shelf.
    static func showsShelf(total: Int, visible: Int) -> Bool {
        total == 0 || visible > 0
    }
}

/// Every platform's 「我喜欢」 as one list: interleaved by recency (each
/// platform lists its latest likes first), with the same recording liked on
/// several platforms shown once and its other versions kept alongside.
enum MergedLikedSongs {
    struct Merged {
        var tracks: [Track] = []
        /// Every platform's copy of a shown song, the shown one first.
        var versions: [Int: [Track]] = [:]
    }

    static func merge(_ lists: [[Track]]) -> Merged {
        var result = Merged()
        var identities: [SearchIdentity?] = []
        var buckets: [String: [Int]] = [:]
        var seenIDs: Set<Int> = []
        for rank in 0..<(lists.map(\.count).max() ?? 0) {
            for list in lists where rank < list.count {
                let track = list[rank]
                guard seenIDs.insert(track.id).inserted else { continue }
                let identity = SearchIdentity.song(track)
                // Compared with the shown copy only, so small differences
                // cannot chain two different recordings into one row.
                let candidates = identity.map { Array(Set($0.buckets.flatMap { buckets[$0] ?? [] })).sorted() } ?? []
                if let identity,
                   let match = candidates.first(where: { identities[$0]?.matches(identity) == true }) {
                    let shown = result.tracks[match]
                    if !(result.versions[shown.id] ?? [shown]).contains(where: { $0.provider == track.provider }) {
                        result.versions[shown.id, default: [shown]].append(track)
                    }
                } else {
                    if let identity {
                        for key in identity.buckets { buckets[key, default: []].append(identities.count) }
                    }
                    identities.append(identity)
                    result.tracks.append(track)
                    result.versions[track.id] = [track]
                }
            }
        }
        return result
    }
}

/// Moving songs between playlists — Coda's own, a platform's, or a platform's
/// 「我喜欢」. Songs crossing platforms are matched to the destination's own
/// copy by the same strict search the 收藏 sheet uses; songs with no match
/// are reported, never guessed.
@MainActor
enum PlaylistTransfer {
    enum Destination {
        case coda(UUID)
        case newCoda(name: String)
        case platform(MusicProvider, playlistID: Int, name: String)
        case newPlatform(MusicProvider, name: String)
        case liked(MusicProvider)
    }

    struct Result {
        var added = 0
        /// Already in the destination, so left as they were.
        var alreadyPresent = 0
        /// No acceptable copy on the destination platform.
        var unmatched = 0
        /// Matched, but the destination refused them.
        var failed = 0
        var destinationName = ""

        var summary: String {
            var parts = [String(localized: "已流转 \(added) 首到「\(destinationName)」")]
            if alreadyPresent > 0 { parts.append(String(localized: "\(alreadyPresent) 首已在歌单中")) }
            if unmatched > 0 { parts.append(String(localized: "\(unmatched) 首未找到对应歌曲")) }
            if failed > 0 { parts.append(String(localized: "\(failed) 首失败")) }
            return parts.joined(separator: String(localized: "，"))
        }
    }

    static func transfer(_ tracks: [Track], to destination: Destination,
                         store: CodaPlaylistStore = .shared) async throws -> Result {
        let tracks = CodaPlaylist.deduplicated(tracks)
        switch destination {
        case .coda(let id):
            guard let playlist = store.playlist(id) else { throw MusicProviderError.missingTrack }
            let added = store.add(tracks, to: id)
            return Result(added: added, alreadyPresent: tracks.count - added,
                          destinationName: playlist.name)
        case .newCoda(let name):
            let playlist = store.create(name: name, tracks: tracks)
            return Result(added: playlist.tracks.count, destinationName: playlist.name)
        case .platform(let provider, let playlistID, let name):
            return try await transfer(tracks, toPlaylist: playlistID, name: name, on: provider)
        case .newPlatform(let provider, let name):
            let created = try await MusicProviderContext.scope(provider) {
                try await MusicLibrary.createPlaylist(name: name, isPrivate: false)
            }
            guard let created else { throw MusicProviderError.unsupported }
            return try await transfer(tracks, toPlaylist: created, name: name, on: provider)
        case .liked(let provider):
            return try await transferToLiked(tracks, on: provider)
        }
    }

    private static func transfer(_ tracks: [Track], toPlaylist playlistID: Int,
                                 name: String, on provider: MusicProvider) async throws -> Result {
        var result = Result(destinationName: name)
        // What is already there is skipped rather than re-added; a failed
        // read just means the platform itself decides.
        let existing = Set((try? await MusicLibrary.playlistDetail(id: playlistID).playlist.trackIds.map(\.id)) ?? [])
        let matched = await matchedIDs(tracks, on: provider)
        result.unmatched = matched.unmatched
        let fresh = matched.ids.filter { !existing.contains($0) }
        result.alreadyPresent = matched.ids.count - fresh.count
        for chunk in stride(from: 0, to: fresh.count, by: 100)
            .map({ Array(fresh.dropFirst($0).prefix(100)) }) {
            do {
                try await MusicProviderContext.scope(provider) {
                    try await MusicLibrary.playlistTracks(op: "add", playlistID: playlistID, trackIDs: chunk)
                }
                result.added += chunk.count
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                result.failed += chunk.count
            }
        }
        if result.added > 0 { await AccountStore.shared.refreshLibrary() }
        return result
    }

    private static func transferToLiked(_ tracks: [Track], on provider: MusicProvider) async throws -> Result {
        var result = Result(destinationName: AggregateMode.shared.likedPlaylist(of: provider)?.name
            ?? String(localized: "我喜欢的音乐"))
        let matched = await matchedIDs(tracks, on: provider)
        result.unmatched = matched.unmatched
        for id in matched.ids {
            if AccountStore.shared.isLiked(id) {
                result.alreadyPresent += 1
                continue
            }
            do {
                try await MusicProviderContext.scope(provider) {
                    try await MusicLibrary.likeTrack(id: id, like: true)
                }
                result.added += 1
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                result.failed += 1
            }
        }
        if result.added > 0 { await AccountStore.shared.refreshLibrary() }
        return result
    }

    /// The destination platform's ID for each song: its own ID when it already
    /// belongs there, otherwise the strict search match. One search at a time,
    /// so a long list never bursts against a platform.
    static func matchedIDs(_ tracks: [Track], on provider: MusicProvider) async -> (ids: [Int], unmatched: Int) {
        var ids: [Int] = []
        var seen: Set<Int> = []
        var unmatched = 0
        for track in tracks {
            if Task.isCancelled { break }
            let id: Int?
            if track.provider == provider {
                id = track.id
            } else {
                id = await match(track, on: provider)?.id
            }
            guard let id else {
                unmatched += 1
                continue
            }
            if seen.insert(id).inserted { ids.append(id) }
        }
        return (ids, unmatched)
    }

    private static func match(_ track: Track, on provider: MusicProvider) async -> Track? {
        let query = AudioSourceQuery(track: track)
        let songs = try? await MusicProviderContext.scope(provider) {
            try await MusicLibrary.search(query.keyword, type: .songs,
                                          limit: AudioSourceTrackMatcher.candidateLimit).songs
        }
        return AudioSourceTrackMatcher.best(query, in: (songs ?? []).map {
            AudioSourceCandidate(title: $0.name, artist: $0.artistNames, album: $0.album.name,
                                 durationMS: $0.durationMS, payload: $0)
        })
    }
}
