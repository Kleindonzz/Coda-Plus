// CodaWidgetShared.swift — code compiled into BOTH the app target and the
// CodaWidget extension target (see ios/project.yml). It must stay free of
// CodaCore imports: the extension deliberately does not link the whole core
// library. Everything the two processes exchange goes through the App Group
// container / shared defaults defined here.

import Foundation
import UIKit

/// Snapshot of the now-playing state, written by the app, read by the widget.
struct CodaWidgetSnapshot: Codable, Equatable {
    var trackID: Int?
    var title: String
    var artist: String
    var album: String
    /// Remote cover address. The widget downloads it itself when the shared
    /// container (and therefore the cached file below) is unavailable, e.g.
    /// after a re-signing tool stripped the App Group entitlement.
    var artworkURLString: String?
    /// File name inside the App Group container holding a downscaled cover
    /// the app already fetched, so the widget usually needs no network.
    var artworkFileName: String?
    var isPlaying: Bool
    /// Position at `updatedAt`; the widget extrapolates while playing.
    var elapsed: TimeInterval
    var duration: TimeInterval
    var updatedAt: Date
    /// Average cover colour (0...1 components) for the tinted background.
    var accentRed: Double?
    var accentGreen: Double?
    var accentBlue: Double?

    var hasTrack: Bool { trackID != nil && !title.isEmpty }

    func elapsed(at date: Date) -> TimeInterval {
        guard duration > 0 else { return max(elapsed, 0) }
        let projected = isPlaying ? elapsed + date.timeIntervalSince(updatedAt) : elapsed
        return min(max(projected, 0), duration)
    }

    static let empty = CodaWidgetSnapshot(
        trackID: nil, title: "", artist: "", album: "",
        artworkURLString: nil, artworkFileName: nil,
        isPlaying: false, elapsed: 0, duration: 0, updatedAt: Date(timeIntervalSince1970: 0),
        accentRed: nil, accentGreen: nil, accentBlue: nil
    )

    static let placeholder = CodaWidgetSnapshot(
        trackID: -1, title: "Coda", artist: "正在播放", album: "",
        artworkURLString: nil, artworkFileName: nil,
        isPlaying: true, elapsed: 42, duration: 214, updatedAt: Date(),
        accentRed: 0.35, accentGreen: 0.25, accentBlue: 0.55
    )
}

/// A playback command queued through the shared defaults. This is the
/// fallback path for when an intent runs outside the app process; the
/// primary path (AudioPlaybackIntent, iOS 17+) executes in the app directly.
struct CodaWidgetCommandRecord: Codable, Equatable {
    var action: String
    var issuedAt: Date
    var id: UUID
}

enum CodaWidgetStore {
    static let snapshotKey = "coda.widget.snapshot.v1"
    static let commandKey = "coda.widget.command.v1"
    static let commandNotification = "wow.caicai.coda.widget.command"

    /// App Group identifier candidates, most authoritative first.
    ///
    /// The build injects `CodaAppGroupIdentifier` (= group.$(CODA_BUNDLE_IDENTIFIER))
    /// into both Info.plists, matching the entitlements. The bundle-derived
    /// candidate covers re-signing tools that rewrite bundle identifiers and
    /// entitlements but not that plist key. When neither yields a container
    /// (entitlement stripped), callers degrade to placeholder content instead
    /// of crashing — the widget still installs and opens the app on tap.
    static var groupIdentifiers: [String] {
        var candidates: [String] = []
        if let declared = Bundle.main.object(forInfoDictionaryKey: "CodaAppGroupIdentifier") as? String,
           !declared.isEmpty, !declared.contains("$(") {
            candidates.append(declared)
        }
        if var bundleID = Bundle.main.bundleIdentifier {
            if bundleID.hasSuffix(".widget") { bundleID = String(bundleID.dropLast(".widget".count)) }
            let derived = "group.\(bundleID)"
            if !candidates.contains(derived) { candidates.append(derived) }
        }
        return candidates
    }

    /// The first candidate the system actually grants us a container for.
    static var activeGroupIdentifier: String? {
        groupIdentifiers.first {
            FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0) != nil
        }
    }

    static var sharedDefaults: UserDefaults? {
        activeGroupIdentifier.flatMap { UserDefaults(suiteName: $0) }
    }

    static var containerURL: URL? {
        activeGroupIdentifier.flatMap {
            FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0)
        }
    }

    // MARK: Snapshot

    static func loadSnapshot() -> CodaWidgetSnapshot? {
        guard let data = sharedDefaults?.data(forKey: snapshotKey) else { return nil }
        return try? JSONDecoder().decode(CodaWidgetSnapshot.self, from: data)
    }

    @discardableResult
    static func saveSnapshot(_ snapshot: CodaWidgetSnapshot) -> Bool {
        guard let defaults = sharedDefaults,
              let data = try? JSONEncoder().encode(snapshot) else { return false }
        defaults.set(data, forKey: snapshotKey)
        return true
    }

    // MARK: Artwork file

    static func artworkFileURL(fileName: String) -> URL? {
        containerURL?.appendingPathComponent(fileName)
    }

    @discardableResult
    static func saveArtwork(_ data: Data, fileName: String) -> Bool {
        guard let url = artworkFileURL(fileName: fileName) else { return false }
        do {
            try data.write(to: url, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    static func loadArtwork(fileName: String) -> Data? {
        artworkFileURL(fileName: fileName).flatMap { try? Data(contentsOf: $0) }
    }

    // MARK: Command queue (fallback path)

    static func enqueueCommand(action: String) {
        let record = CodaWidgetCommandRecord(action: action, issuedAt: Date(), id: UUID())
        if let defaults = sharedDefaults, let data = try? JSONEncoder().encode(record) {
            defaults.set(data, forKey: commandKey)
        }
        // Wake the app if it is alive in the background (the usual case while
        // music is playing). If it is not, the record is consumed on launch
        // while still fresh.
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName(commandNotification as CFString),
            nil, nil, true
        )
    }

    static func pendingCommand() -> CodaWidgetCommandRecord? {
        guard let data = sharedDefaults?.data(forKey: commandKey) else { return nil }
        return try? JSONDecoder().decode(CodaWidgetCommandRecord.self, from: data)
    }

    static func clearCommand(id: UUID) {
        guard pendingCommand()?.id == id else { return }
        sharedDefaults?.removeObject(forKey: commandKey)
    }
}

// MARK: - Cover colour / image helpers (extension-safe UIKit only)

enum CodaWidgetArtwork {
    /// Average colour of the image, as 0...1 RGB components.
    static func averageColor(of image: UIImage) -> (red: Double, green: Double, blue: Double)? {
        guard let cgImage = image.cgImage else { return nil }
        var pixel: [UInt8] = [0, 0, 0, 0]
        guard let context = CGContext(
            data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return (Double(pixel[0]) / 255, Double(pixel[1]) / 255, Double(pixel[2]) / 255)
    }

    /// Downscales to at most `maxDimension` on the long edge and encodes as
    /// JPEG, keeping the shared-container file (and widget memory) small.
    static func jpegData(from image: UIImage, maxDimension: CGFloat = 512) -> Data? {
        let size = image.size
        guard size.width > 0, size.height > 0 else { return nil }
        let scale = min(1, maxDimension / max(size.width, size.height))
        if scale >= 1 { return image.jpegData(compressionQuality: 0.82) }
        let target = CGSize(width: (size.width * scale).rounded(),
                            height: (size.height * scale).rounded())
        let renderer = UIGraphicsImageRenderer(size: target)
        let resized = renderer.image { _ in image.draw(in: CGRect(origin: .zero, size: target)) }
        return resized.jpegData(compressionQuality: 0.82)
    }
}
