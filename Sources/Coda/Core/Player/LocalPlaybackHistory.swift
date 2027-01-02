import Combine
import Foundation
import os.log

/// Songs played on this device, from every platform, newest first. Independent of
/// the platforms' own histories: it needs no account and no network.
/// One played song and where it was played from, so the queue's history
/// can offer to switch back to that playlist (or list) later, even after
/// other playlists have been played in between.
struct PlaybackHistoryEntry: Identifiable, Equatable {
    let track: Track
    let playedAt: Date
    /// The queue the song came from; nil for entries saved before sources
    /// were recorded, and for ad-hoc plays with no list behind them.
    let source: PlaySource?
    /// The place's name/context when the play carried one (playlist title,
    /// 每日推荐, …), for the switch prompt and reloading fixed entry points.
    let context: PlayContext?

    var id: String { "\(track.id)-\(Int64(playedAt.timeIntervalSince1970 * 1_000))" }

    /// Same song from the same list is one history row; the same song
    /// played from a different playlist is a row of its own.
    var identity: String {
        let origin: String
        switch source {
        case .playlist(let id): origin = "playlist:\(id)"
        case .codaPlaylist(let id): origin = "coda:\(id.uuidString)"
        case .album(let id): origin = "album:\(id)"
        case .artist(let id): origin = "artist:\(id)"
        case .daily: origin = "daily"
        case .aggregate(let provider, let page): origin = "aggregate:\(provider.rawValue):\(page)"
        case .cloud: origin = "cloud"
        case .qishuiFeed(_, let playlistID): origin = "qishui:\(playlistID ?? 0)"
        case .some(.none), nil:
            origin = context.map { "context:\($0.kind.rawValue):\($0.id)" } ?? "none"
        }
        return "\(track.id)|\(origin)"
    }
}

@MainActor
final class LocalPlaybackHistory: ObservableObject {
    static let shared = LocalPlaybackHistory(file: CodaPaths.applicationSupport.appendingPathComponent("playback-history.json"))
    nonisolated static let limit = 500

    private struct Entry: Codable {
        let track: Track
        let playedAt: Date
        // Optional so history files saved before sources were recorded
        // still decode; those entries simply have no playlist to return to.
        var source: PlaySource? = nil
        var context: PlayContext? = nil
    }

    private enum Operation {
        case play(PlaybackHistoryEntry)
        case remove(String)
        case clear
    }

    private nonisolated static let log = Logger(subsystem: "wow.caicai.coda", category: "local-history")

    /// Newest first, across every playlist and platform played on this device.
    @Published private(set) var entries: [PlaybackHistoryEntry] = []
    var records: [RecentSongPlayRecord] {
        entries.map { RecentSongPlayRecord(song: $0.track, playedAt: $0.playedAt) }
    }
    @Published private(set) var isLoaded = false
    private let file: URL
    /// Changes made before the saved history could be read.
    private var pending: [Operation] = []
    private var loading: Task<Void, Never>?
    private var writing: Task<Void, Never>?

    init(file: URL) { self.file = file }

    var tracks: [Track] { records.map(\.song) }

    /// A file that exists but cannot be read yet (a locked device) is retried later,
    /// never replaced.
    func load() async {
        if isLoaded { return }
        if let loading { return await loading.value }
        let task = Task { [file] in
            let saved = await Task.detached(priority: .userInitiated) { Self.read(file) }.value
            guard let saved else { return }
            saved.forEach { PlatformCatalogStore.shared.restore($0.track) }
            var result = saved
            for operation in pending {
                switch operation {
                case .play(let entry): result = Self.inserting(entry, into: result)
                case .remove(let identity): result.removeAll { $0.identity == identity }
                case .clear: result = []
                }
            }
            let changed = !pending.isEmpty
            pending = []
            entries = result
            isLoaded = true
            if changed { save() }
        }
        loading = task
        await task.value
        loading = nil
    }

    func record(_ track: Track, source: PlaySource? = nil,
                context: PlayContext? = nil, at date: Date = .now) {
        let entry = PlaybackHistoryEntry(track: track, playedAt: date,
                                         source: source, context: context)
        if isLoaded {
            entries = Self.inserting(entry, into: entries)
            save()
        } else {
            pending.append(.play(entry))
            Task { await load() }
        }
    }

    func remove(_ entry: PlaybackHistoryEntry) {
        if isLoaded {
            entries.removeAll { $0.identity == entry.identity }
            save()
        } else {
            pending.append(.remove(entry.identity))
            Task { await load() }
        }
    }

    func clear() {
        if isLoaded {
            entries = []
            save()
        } else {
            pending = [.clear]
            Task { await load() }
        }
    }

    func waitForPendingWrites() async { await writing?.value }

    /// A song keeps only its latest play from each list it was played
    /// from, so history spans playlists instead of collapsing to one row
    /// per song. IDs never repeat across platforms.
    nonisolated static func inserting(_ entry: PlaybackHistoryEntry,
                                      into entries: [PlaybackHistoryEntry]) -> [PlaybackHistoryEntry] {
        Array(([entry] + entries.filter { $0.identity != entry.identity }).prefix(limit))
    }

    private nonisolated static func read(_ file: URL) -> [PlaybackHistoryEntry]? {
        let data: Data
        do { data = try Data(contentsOf: file) }
        catch CocoaError.fileReadNoSuchFile { return [] }
        catch { return nil }
        guard let entries = try? JSONDecoder().decode([Entry].self, from: data) else {
            log.error("The saved local history is damaged; starting over")
            return []
        }
        return entries.map {
            PlaybackHistoryEntry(track: $0.track, playedAt: $0.playedAt,
                                 source: $0.source, context: $0.context)
        }
    }

    private func save() {
        let entries = entries.map {
            Entry(track: $0.track, playedAt: $0.playedAt, source: $0.source, context: $0.context)
        }
        let previous = writing
        writing = Task.detached(priority: .utility) { [file] in
            await previous?.value
            do {
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try JSONEncoder().encode(entries).write(to: file, options: .atomic)
                try DownloadFileProtection.protect(file)
            } catch {
                Self.log.error("Local history was not saved: \(error.localizedDescription, privacy: .public)")
            }
        }
    }
}

/// Adds a song to the local history once the engine has played audible audio,
/// whichever platform, account or source it came from, and logs how long each
/// play was heard for the listening report.
@MainActor
final class LocalHistoryRecorder {
    /// Listening logged while a song plays, so a killed app loses little.
    static let logInterval: TimeInterval = 30

    private let history: LocalPlaybackHistory
    private let log: ListeningLog
    private let clock: () -> TimeInterval
    private let now: () -> Date
    private var track: Track?
    private var source: PlaySource?
    private var context: PlayContext?
    private var listening = PlaybackListeningAccumulator()
    private var recorded = false
    private var event: ListeningEvent?
    private var loggedSeconds: TimeInterval = 0

    init(history: LocalPlaybackHistory? = nil, log: ListeningLog? = nil,
         clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
         now: @escaping () -> Date = { .now }) {
        self.history = history ?? .shared
        self.log = log ?? .shared
        self.clock = clock
        self.now = now
    }

    func begin(_ track: Track, source: PlaySource? = nil, context: PlayContext? = nil) {
        guard self.track?.id != track.id else {
            // Same song continuing (or replayed) from a new list: the
            // history row should point at the list it is playing from now.
            self.source = source
            self.context = context
            return
        }
        finish()
        self.track = track
        self.source = source
        self.context = context
        listening = PlaybackListeningAccumulator()
        recorded = false
        event = nil
        loggedSeconds = 0
    }

    func sample(position: TimeInterval, advancing: Bool) {
        guard let track else { return }
        listening.sample(position: position, advancing: advancing, uptime: clock())
        guard listening.seconds >= 0.25 else { return }
        if event == nil {
            event = ListeningEvent(id: UUID(), trackID: track.id, startedAt: now(), seconds: 0, duration: track.duration)
        }
        if !recorded {
            recorded = true
            history.record(track, source: source, context: context)
        }
        if listening.seconds - loggedSeconds >= Self.logInterval { logListening() }
    }

    func discontinuity() { listening.discontinuity() }

    /// Saves the listening so far without ending the play, before the app may be suspended.
    func checkpoint() { logListening() }

    func finish() {
        logListening()
        track = nil
        source = nil
        context = nil
        event = nil
    }

    private func logListening() {
        guard let track, var event, listening.seconds > loggedSeconds else { return }
        event.seconds = listening.seconds
        self.event = event
        loggedSeconds = listening.seconds
        log.record(event, track: track)
    }
}
