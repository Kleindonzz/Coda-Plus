import AVFoundation
import CryptoKit
import Foundation

enum OfflineAudioValidator {
    /// Read both encoded bytes and decoded frames. An HTTP 200 or a playable
    /// header is insufficient evidence that the complete song arrived.
    static func validate(url: URL, descriptor: OfflineAudioDescriptor) throws {
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize
        guard size.map(Int64.init) == descriptor.byteCount else { throw OfflineAudioError.incomplete }
        if !descriptor.identity.contentMD5.isEmpty {
            guard try contentMD5(url: url) == descriptor.identity.contentMD5.lowercased() else {
                throw OfflineAudioError.checksumMismatch
            }
        }
        try validateDecoded(url: url, duration: descriptor.duration)
    }

    /// The check an edited file must pass to be adopted as the song: it
    /// still decodes whole and still lasts as long as the song does. Size
    /// and checksum say nothing once tags have been rewritten.
    static func validateDecoded(url: URL, duration: TimeInterval) throws {
        do {
            let audio = try AVAudioFile(forReading: url)
            guard let buffer = AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: 16_384),
                  audio.processingFormat.sampleRate > 0 else { throw OfflineAudioError.invalidAudio }
            var frames: Int64 = 0
            while audio.framePosition < audio.length {
                let count = AVAudioFrameCount(min(Int64(buffer.frameCapacity), audio.length - audio.framePosition))
                try audio.read(into: buffer, frameCount: count)
                guard buffer.frameLength > 0 else { throw OfflineAudioError.invalidAudio }
                frames += Int64(buffer.frameLength)
            }
            let decoded = Double(frames) / audio.processingFormat.sampleRate
            guard frames > 0, abs(decoded - duration) <= max(2, duration * 0.03) else {
                throw OfflineAudioError.invalidAudio
            }
        } catch { throw OfflineAudioError.invalidAudio }
    }

    static func contentMD5(url: URL) throws -> String {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var digest = Insecure.MD5()
        while let data = try file.read(upToCount: 256 * 1024), !data.isEmpty { digest.update(data: data) }
        return digest.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func contentMD5(data: Data) -> String {
        Insecure.MD5.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
