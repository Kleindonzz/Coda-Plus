import CryptoKit
import Foundation

/// Builds the tags a finished download should carry inside its file, from
/// the track record, the lyrics and artwork kept beside it, and the album's
/// release data. Fields no source knows stay nil, which the writer reads
/// as "leave the file's own tag alone" — an ISRC the source file carried,
/// for instance, survives because Coda has no ISRC source of its own.
enum DownloadMetadataEmbedding {
    /// Bumped when the embedded set or its encoding changes, so downloads
    /// embedded by an older build are written again once.
    static let version = 1

    static func metadata(track: Track, album: AlbumDetail?, lyrics: LyricResponse?,
                         artwork: Data?, existing: EmbeddedAudioMetadata) -> EmbeddedAudioMetadata {
        var result = EmbeddedAudioMetadata()
        result.title = TagBytes.cleaned(track.name)
        result.artist = TagBytes.cleaned(track.artists.map(\.name).filter { !$0.isEmpty }
                                            .joined(separator: ", "))
        result.albumArtist = result.artist
        result.album = TagBytes.cleaned(track.album.name)
        result.trackNumber = track.trackNo > 0 ? track.trackNo : nil
        result.discNumber = track.disc.flatMap { TagBytes.numberPair($0).0 }
        if let album {
            if album.publishTime > 0 {
                let date = Date(timeIntervalSince1970: TimeInterval(album.publishTime) / 1000)
                result.year = Calendar.current.component(.year, from: date)
            }
            if album.size > 0 { result.trackTotal = album.size }
            if result.album == nil { result.album = TagBytes.cleaned(album.name) }
        }
        if let lyrics {
            let parsed = lyrics.yrc?.lyric.map { LyricsParser.parseYRC($0) } ?? []
            result.lyrics = TagBytes.cleaned(lyrics.lrc?.lyric)
                ?? (parsed.isEmpty ? nil : parsed.map {
                    "[\(EnhancedLyrics.stamp($0.time))]\($0.text)"
                }.joined(separator: "\n"))
            result.romajiLyrics = TagBytes.cleaned(lyrics.romalrc?.lyric)
                ?? romajiLines(parsed)
            result.wordLyrics = wordLyrics(parsed)
            result.translatedLyrics = TagBytes.cleaned(lyrics.tlyric?.lyric)
            let credits = credits(in: [lyrics.lrc?.lyric, lyrics.yrc?.lyric].compactMap { $0 })
            result.composer = credits.composer
            result.lyricist = credits.lyricist
        }
        if let artwork, !artwork.isEmpty {
            result.artwork = artwork
            result.artworkMimeType = EmbeddedAudioMetadata.artworkMimeType(for: artwork)
        }
        return result.fillingGaps(from: existing)
    }

    /// Identifies one exact tag set, artwork included, so a download is
    /// rewritten only when what should be embedded actually changes —
    /// never merely because the user edited the file's tags afterwards.
    static func fingerprint(_ metadata: EmbeddedAudioMetadata) -> String {
        var fields = [
            metadata.title, metadata.artist, metadata.albumArtist, metadata.album,
            metadata.genre, metadata.composer, metadata.lyricist, metadata.isrc,
            metadata.year.map(String.init), metadata.trackNumber.map(String.init),
            metadata.trackTotal.map(String.init), metadata.discNumber.map(String.init),
            metadata.discTotal.map(String.init), metadata.lyrics, metadata.romajiLyrics,
            metadata.wordLyrics, metadata.translatedLyrics, metadata.comment,
        ].map { $0 ?? "" }
        fields.append(metadata.artwork.map {
            SHA256.hash(data: $0).map { String(format: "%02x", $0) }.joined()
        } ?? "")
        let joined = fields.map { "\($0.utf8.count):\($0)" }.joined()
        let digest = SHA256.hash(data: Data(joined.utf8)).map { String(format: "%02x", $0) }.joined()
        return "v\(version):\(digest)"
    }

    private static func romajiLines(_ lines: [LyricLine]) -> String? {
        let romaji = lines.compactMap { line -> String? in
            guard let text = TagBytes.cleaned(line.romaji) else { return nil }
            return "[\(EnhancedLyrics.stamp(line.time))]\(text)"
        }
        return romaji.isEmpty ? nil : romaji.joined(separator: "\n")
    }

    private static func wordLyrics(_ lines: [LyricLine]) -> String? {
        var syllables: [(time: TimeInterval, text: String)] = []
        for line in lines {
            guard let words = line.words, !words.isEmpty else { continue }
            for word in words { syllables.append((word.start, word.text)) }
            syllables.append((line.words?.last?.end ?? line.time, "\n"))
        }
        guard syllables.count > 1 else { return nil }
        let text = EnhancedLyrics.text(syllables: syllables)
        return text.isEmpty ? nil : text
    }

    /// 作词/作曲 credits live in the lyric text itself; no catalog field
    /// carries them. Only the opening credit block is read, so a sung line
    /// naming a role later in the song cannot pose as a credit.
    static func credits(in texts: [String]) -> (composer: String?, lyricist: String?) {
        var composer: String?
        var lyricist: String?
        for text in texts {
            for rawLine in text.components(separatedBy: .newlines).prefix(40) {
                let line = lyricText(rawLine)
                guard let colon = line.firstIndex(where: { $0 == ":" || $0 == "：" }) else { continue }
                let label = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                    .filter { !$0.isWhitespace }
                let value = TagBytes.cleaned(String(line[line.index(after: colon)...]))
                guard let value else { continue }
                switch label {
                case "作词", "填词", "词", "lyrics", "lyricist", "words":
                    lyricist = lyricist ?? value
                case "作曲", "曲", "music", "composer", "composedby":
                    composer = composer ?? value
                case "词曲", "作词作曲", "作曲作词":
                    lyricist = lyricist ?? value
                    composer = composer ?? value
                default:
                    if label.hasPrefix("作词") { lyricist = lyricist ?? value }
                    if label.hasPrefix("作曲") { composer = composer ?? value }
                }
            }
            if composer != nil, lyricist != nil { break }
        }
        return (composer, lyricist)
    }

    /// A lyric line without its timing: LRC stamps, YRC line headers and
    /// word stamps, and the JSON credit lines YRC opens with.
    private static func lyricText(_ raw: String) -> String {
        var line = raw.trimmingCharacters(in: .whitespaces)
        if line.hasPrefix("{"), let data = line.data(using: .utf8),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let parts = object["c"] as? [[String: Any]] {
            return parts.compactMap { $0["tx"] as? String }.joined()
        }
        while line.hasPrefix("["), let close = line.firstIndex(of: "]") {
            line = String(line[line.index(after: close)...])
        }
        // YRC word stamps: (start,duration,0) before each word.
        var result = ""
        var rest = Substring(line)
        while let open = rest.firstIndex(of: "(") {
            result += rest[..<open]
            guard let close = rest[open...].firstIndex(of: ")") else {
                result += rest[open...]
                rest = ""
                break
            }
            rest = rest[rest.index(after: close)...]
        }
        result += rest
        return result.trimmingCharacters(in: .whitespaces)
    }
}
