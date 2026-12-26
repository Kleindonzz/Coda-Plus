import AVFoundation
import CryptoKit
import Foundation

/// A local audio file the user brought in — picked in the downloaded page,
/// chosen as a folder on the Mac, or dropped into the downloads folder.
/// Its embedded tags name it; the file itself is never rewritten.
struct LocalMusicCandidate {
    let url: URL
    let format: OfflineAudioFormat
    let metadata: EmbeddedAudioMetadata
    let duration: TimeInterval
    let byteCount: Int64
    let contentMD5: String
    let track: Track

    /// The offline-store identity for this exact file content. The track ID
    /// derives from the content hash, so importing the same file twice —
    /// or finding it again in the downloads folder — is one song, and it
    /// can never collide with a platform track's positive ID.
    func descriptor(scope: String, quality: String) -> OfflineAudioDescriptor {
        OfflineAudioDescriptor(
            identity: OfflineAudioIdentity(accountScope: scope, trackID: track.id,
                                           source: OfflineAudioIdentity.localSource,
                                           quality: quality, format: format,
                                           contentMD5: contentMD5),
            byteCount: byteCount, duration: duration)
    }
}

enum LocalMusicImporter {
    static let audioExtensions: Set<String> = ["mp3", "m4a", "flac", "aac", "ogg", "wav", "opus"]

    /// Reads a file's container, embedded tags, cover, lyrics and duration.
    /// Throws when the bytes are not audio this device can decode.
    static func probe(url: URL) throws -> LocalMusicCandidate {
        // Judge the size before reading: a multi-gigabyte file must be
        // refused without first loading it whole into memory.
        let fileSize = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize
        guard let fileSize, fileSize > 0, fileSize <= 2_000_000_000 else {
            throw OfflineAudioError.invalidResource
        }
        let data = try Data(contentsOf: url)
        guard !data.isEmpty, data.count <= 2_000_000_000 else { throw OfflineAudioError.invalidResource }
        guard let container = AudioContainer.sniff(data.prefix(64 * 1024)),
              let format = OfflineAudioFormat(rawValue: container.rawValue) else {
            throw OfflineAudioError.invalidAudio
        }
        let duration = try decodedDuration(url: url)
        let metadata = AudioFileMetadata.read(data: data, format: format)
        let md5 = Insecure.MD5.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let track = track(url: url, metadata: metadata, duration: duration, contentMD5: md5)
        return LocalMusicCandidate(url: url, format: format, metadata: metadata,
                                   duration: duration, byteCount: Int64(data.count),
                                   contentMD5: md5, track: track)
    }

    static func trackID(contentMD5: String) -> Int {
        let digest = SHA256.hash(data: Data("local:track:\(contentMD5)".utf8))
        let number = digest.prefix(7).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        return -Int(number + 1)
    }

    private static func creditID(kind: String, name: String) -> Int {
        let digest = SHA256.hash(data: Data("local:\(kind):\(name.lowercased())".utf8))
        let number = digest.prefix(7).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        return -Int(number + 1)
    }

    /// Where the embedded cover is kept in the offline artwork store. The
    /// host never resolves; ImageCache finds the kept bytes first and a
    /// failed fetch falls back to them.
    static func artworkURL(trackID: Int) -> URL {
        URL(string: "https://local.coda.invalid/artwork/\(trackID)")!
    }

    private static func track(url: URL, metadata: EmbeddedAudioMetadata,
                              duration: TimeInterval, contentMD5: String) -> Track {
        let fileName = url.deletingPathExtension().lastPathComponent
        var title = metadata.title
        var artist = metadata.artist
        if title == nil || artist == nil {
            // "歌手 - 歌名" is how untagged files usually name themselves.
            let parts = fileName.components(separatedBy: " - ")
            if parts.count >= 2 {
                artist = artist ?? TagBytes.cleaned(parts[0])
                title = title ?? TagBytes.cleaned(parts.dropFirst().joined(separator: " - "))
            }
        }
        let id = trackID(contentMD5: contentMD5)
        let artistNames = (artist ?? String(localized: "未知歌手"))
            .components(separatedBy: ", ").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        let albumName = metadata.album ?? String(localized: "未知专辑")
        return Track(
            localID: id,
            name: title ?? fileName,
            artists: artistNames.map { ArtistRef(id: creditID(kind: "artist", name: $0), name: $0) },
            album: AlbumRef(id: creditID(kind: "album", name: "\(artistNames.first ?? ""):\(albumName)"),
                            name: albumName,
                            picUrl: metadata.artwork == nil ? nil : artworkURL(trackID: id).absoluteString),
            durationMS: Int((duration * 1000).rounded()),
            trackNo: metadata.trackNumber ?? 0,
            disc: metadata.discNumber.map(String.init))
    }

    /// The lyrics response kept beside the import, from its embedded tags:
    /// main lyrics, romaji, translation, and word timing converted to the
    /// YRC shape the player parses. Nil when the file carries none.
    static func lyricResponse(metadata: EmbeddedAudioMetadata) -> LyricResponse? {
        guard metadata.lyrics != nil || metadata.wordLyrics != nil else { return nil }
        return LyricResponse(
            lrc: metadata.lyrics.map { LyricResponse.LyricBody(lyric: $0) },
            tlyric: metadata.translatedLyrics.map { LyricResponse.LyricBody(lyric: $0) },
            romalrc: metadata.romajiLyrics.map { LyricResponse.LyricBody(lyric: $0) },
            yrc: metadata.wordLyrics.flatMap { yrcText(enhanced: $0) }
                .map { LyricResponse.LyricBody(lyric: $0) },
            ytlrc: nil, yromalrc: nil, lyricUser: nil, transUser: nil,
            nolyric: nil, uncollected: nil)
    }

    /// Enhanced LRC syllables as YRC lines: `[start,duration](start,duration,0)word…`.
    static func yrcText(enhanced: String) -> String? {
        let syllables = EnhancedLyrics.syllables(enhanced)
        guard !syllables.isEmpty else { return nil }
        var lines: [String] = []
        var current: [(time: TimeInterval, text: String)] = []
        // A stamp past a day (or not finite at all) must not trap the
        // Int conversion; clamp into the same range the parsers allow.
        func milliseconds(_ time: TimeInterval) -> Int {
            time.isFinite ? Int((min(max(time, 0), 86_400) * 1000).rounded()) : 0
        }
        func flush() {
            guard let first = current.first else { return }
            let startMS = milliseconds(first.time)
            let endMS = milliseconds(current.last?.time ?? first.time) + 500
            let words = current.map {
                "(\(milliseconds($0.time)),500,0)\($0.text)"
            }.joined()
            lines.append("[\(startMS),\(max(500, endMS - startMS))]\(words)")
            current = []
        }
        var previous: TimeInterval = -1
        for syllable in syllables {
            // A long gap or a backwards jump starts the next line; the
            // enhanced form's own line breaks are already lost by here.
            if !current.isEmpty, syllable.time < previous || syllable.time - previous > 4 {
                flush()
            }
            current.append(syllable)
            previous = syllable.time
        }
        flush()
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    private static func decodedDuration(url: URL) throws -> TimeInterval {
        do {
            let audio = try AVAudioFile(forReading: url)
            guard audio.processingFormat.sampleRate > 0, audio.length > 0 else {
                throw OfflineAudioError.invalidAudio
            }
            return Double(audio.length) / audio.processingFormat.sampleRate
        } catch let error as OfflineAudioError {
            throw error
        } catch {
            throw OfflineAudioError.invalidAudio
        }
    }
}
