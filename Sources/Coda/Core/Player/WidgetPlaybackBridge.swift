import Combine
import Foundation

/// Playback state handed to the iOS widget extension.
///
/// The widget lives in its own process and cannot link CodaCore, so the app
/// target observes this bridge and republishes the state into the shared
/// App Group container (see `ios/CodaWidgetShared`). Only plain values cross
/// this boundary; nothing here knows about WidgetKit.
public struct CodaWidgetPlaybackState: Equatable, Sendable {
    public let trackID: Int?
    public let title: String
    public let artist: String
    public let album: String
    public let artworkURL: URL?
    public let isPlaying: Bool
    /// Playback position at the moment this state was emitted. The widget
    /// extrapolates from here while `isPlaying` instead of the app having to
    /// republish (and reload widget timelines) every second.
    public let elapsed: TimeInterval
    public let duration: TimeInterval

    public init(trackID: Int?, title: String, artist: String, album: String,
                artworkURL: URL?, isPlaying: Bool,
                elapsed: TimeInterval, duration: TimeInterval) {
        self.trackID = trackID
        self.title = title
        self.artist = artist
        self.album = album
        self.artworkURL = artworkURL
        self.isPlaying = isPlaying
        self.elapsed = elapsed
        self.duration = duration
    }
}

public enum CodaWidgetPlaybackCommand: String, Sendable {
    case togglePlayPause
    case next
    case previous
}

/// Thin public facade over `PlayerService` for the widget glue in the app
/// target. `PlayerService` itself stays internal to CodaCore.
@MainActor
public enum CodaWidgetPlaybackBridge {
    private static var cancellables: Set<AnyCancellable> = []
    private static var lastTrackID: Int??

    /// Starts (or replaces) state observation. Emits the current state
    /// immediately, then on track / play-pause / duration changes. Position
    /// ticks are deliberately not emitted; see `elapsed` above.
    public static func activate(
        onChange: @escaping @MainActor (CodaWidgetPlaybackState) -> Void
    ) {
        cancellables.removeAll()
        lastTrackID = nil

        let player = PlayerService.shared
        onChange(state(track: player.currentTrack,
                       isPlaying: player.isPlaying,
                       duration: player.duration))

        // @Published emits the incoming value before storage, so build the
        // state from the emitted values rather than re-reading the player.
        // The short debounce coalesces the burst of changes a track switch
        // produces (track, then duration, then isPlaying) into one publish.
        Publishers.CombineLatest3(player.$currentTrack, player.$isPlaying, player.$duration)
            .debounce(for: .milliseconds(200), scheduler: RunLoop.main)
            .sink { track, isPlaying, duration in
                Task { @MainActor in
                    onChange(state(track: track, isPlaying: isPlaying, duration: duration))
                }
            }
            .store(in: &cancellables)
    }

    public static func perform(_ command: CodaWidgetPlaybackCommand) {
        let player = PlayerService.shared
        switch command {
        case .togglePlayPause: player.togglePlayPause()
        case .next: player.next()
        case .previous: player.previous()
        }
    }

    /// Widget tap target (`coda://now-playing`).
    public static func showNowPlaying() {
        guard PlayerService.shared.currentTrack != nil else { return }
        PlayerService.shared.showNowPlaying = true
    }

    private static func state(track: Track?, isPlaying: Bool,
                              duration: TimeInterval) -> CodaWidgetPlaybackState {
        let player = PlayerService.shared
        // On a track switch the clock may still hold the previous song's
        // position; report 0 until the next state change. The very first
        // emission keeps the real position (resumed session).
        let trackChanged = lastTrackID != nil && lastTrackID! != track?.id
        lastTrackID = track?.id
        let total = duration > 0 ? duration : (track?.duration ?? 0)
        return CodaWidgetPlaybackState(
            trackID: track?.id,
            title: track?.name ?? "",
            artist: track?.artistNames ?? "",
            album: track?.album.name ?? "",
            artworkURL: track?.album.picUrl?.resizedImageURL(512),
            isPlaying: isPlaying && track != nil,
            elapsed: trackChanged ? 0 : min(max(player.progress, 0), total > 0 ? total : player.progress),
            duration: total
        )
    }
}
