// CodaWidgetAppGlue.swift — app-target only. Bridges CodaCore's playback
// state into the App Group snapshot the widget reads, and routes widget
// commands back into the player. Activated once from the app delegate.

import CodaCore
import Foundation
import UIKit
import WidgetKit

@MainActor
enum CodaWidgetAppGlue {
    private static var lastPublished: CodaWidgetSnapshot?
    private static var artworkTask: Task<Void, Never>?
    private static var artworkKey: String?
    private static var darwinObserverInstalled = false
    private static let lastConsumedCommandKey = "coda.widget.lastConsumedCommandID"
    /// A queued command older than this is dropped instead of surprising the
    /// user with playback when they open the app much later.
    private static let commandFreshness: TimeInterval = 120

    static func activate() {
        CodaWidgetIntentHandler.handler = { action in
            perform(action)
        }
        installDarwinObserver()
        consumePendingCommand()
        CodaWidgetPlaybackBridge.activate { state in
            publish(state)
        }
    }

    static func openNowPlaying() {
        CodaWidgetPlaybackBridge.showNowPlaying()
    }

    // MARK: Commands

    private static func perform(_ action: CodaWidgetCommandAction) {
        switch action {
        case .togglePlayPause: CodaWidgetPlaybackBridge.perform(.togglePlayPause)
        case .next: CodaWidgetPlaybackBridge.perform(.next)
        case .previous: CodaWidgetPlaybackBridge.perform(.previous)
        }
    }

    private static func consumePendingCommand() {
        guard let record = CodaWidgetStore.pendingCommand() else { return }
        let consumedID = UserDefaults.standard.string(forKey: lastConsumedCommandKey)
        guard record.id.uuidString != consumedID else {
            CodaWidgetStore.clearCommand(id: record.id)
            return
        }
        UserDefaults.standard.set(record.id.uuidString, forKey: lastConsumedCommandKey)
        CodaWidgetStore.clearCommand(id: record.id)
        guard Date().timeIntervalSince(record.issuedAt) <= commandFreshness,
              let action = CodaWidgetCommandAction(rawValue: record.action) else { return }
        perform(action)
    }

    private static func installDarwinObserver() {
        guard !darwinObserverInstalled else { return }
        darwinObserverInstalled = true
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            nil,
            { _, _, _, _, _ in
                Task { @MainActor in CodaWidgetAppGlue.consumePendingCommand() }
            },
            CodaWidgetStore.commandNotification as CFString,
            nil,
            .deliverImmediately
        )
    }

    // MARK: Publishing state

    private static func publish(_ state: CodaWidgetPlaybackState) {
        var snapshot = CodaWidgetSnapshot(
            trackID: state.trackID,
            title: state.title,
            artist: state.artist,
            album: state.album,
            artworkURLString: state.artworkURL?.absoluteString,
            artworkFileName: nil,
            isPlaying: state.isPlaying,
            elapsed: state.elapsed,
            duration: state.duration,
            updatedAt: Date(),
            accentRed: nil, accentGreen: nil, accentBlue: nil
        )
        // Carry the cover file / accent colour over while the track is the
        // same, so a pause/play flip does not blank the widget background.
        if let previous = lastPublished, previous.trackID == snapshot.trackID {
            snapshot.artworkFileName = previous.artworkFileName
            snapshot.accentRed = previous.accentRed
            snapshot.accentGreen = previous.accentGreen
            snapshot.accentBlue = previous.accentBlue
        }

        let meaningfulChange = lastPublished.map {
            $0.trackID != snapshot.trackID || $0.title != snapshot.title
                || $0.artist != snapshot.artist || $0.isPlaying != snapshot.isPlaying
        } ?? true
        lastPublished = snapshot
        CodaWidgetStore.saveSnapshot(snapshot)
        if meaningfulChange {
            WidgetCenter.shared.reloadAllTimelines()
        }

        fetchArtworkIfNeeded(for: state)
    }

    /// Downloads the cover once per track, caches a downscaled copy in the
    /// App Group container and extracts the tint colour. When the container
    /// is unavailable (stripped entitlement) the accent colour is still
    /// stored and the widget fetches the cover from its URL itself.
    private static func fetchArtworkIfNeeded(for state: CodaWidgetPlaybackState) {
        guard let trackID = state.trackID, let url = state.artworkURL else { return }
        let key = "\(trackID)|\(url.absoluteString)"
        guard key != artworkKey else { return }
        artworkKey = key
        artworkTask?.cancel()
        artworkTask = Task {
            guard let (data, _) = try? await URLSession.shared.data(from: url),
                  let image = UIImage(data: data),
                  !Task.isCancelled else { return }
            let fileName = "coda-widget-artwork-\(trackID).jpg"
            let savedFile = CodaWidgetArtwork.jpegData(from: image)
                .map { CodaWidgetStore.saveArtwork($0, fileName: fileName) } ?? false
            let accent = CodaWidgetArtwork.averageColor(of: image)

            guard var snapshot = lastPublished, snapshot.trackID == trackID else { return }
            if savedFile { snapshot.artworkFileName = fileName }
            if let accent {
                snapshot.accentRed = accent.red
                snapshot.accentGreen = accent.green
                snapshot.accentBlue = accent.blue
            }
            lastPublished = snapshot
            CodaWidgetStore.saveSnapshot(snapshot)
            WidgetCenter.shared.reloadAllTimelines()
        }
    }
}
