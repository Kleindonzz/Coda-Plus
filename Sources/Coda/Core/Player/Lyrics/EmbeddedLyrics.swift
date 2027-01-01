import Foundation

/// Lyrics carried by the song's own file: the ones embedded in a downloaded
/// or cached copy (a cloud-disk song included, once a copy is on the device),
/// and a `.lrc` file the listener placed beside a download.
///
/// A sidecar file, and embedded lyrics changed after the download's lyrics
/// were kept, are the listener's own edit: automatic selection takes them
/// first and never replaces them (see `LyricsMatching` and
/// `OfflineMetadataStore.saveLyrics`). Unedited embedded lyrics are one more
/// candidate automatic selection compares by quality.
enum EmbeddedLyrics {
    struct Found: Equatable {
        let text: String
        var wordText: String?
        var translation: String?
        var romaji: String?
        let userEdited: Bool
    }

    /// The lyric tags a file may carry apart: the main (line-timed) text,
    /// word timing in enhanced LRC, and translation/romaji lines.
    struct Texts: Equatable {
        var main: String?
        var word: String?
        var translation: String?
        var romaji: String?
    }

    /// The embedded/sidecar candidate for the track, if a local copy carries
    /// synchronized lyrics. Identity is certain — it is the song's own file —
    /// so the candidate is `matchedByID`; quality still decides against a
    /// word-timed online hit.
    static func candidate(for track: Track) async -> LyricsCandidate? {
        guard let found = await found(for: track),
              let response = response(from: found),
              LyricsMatching.qualityScore(response, duration: track.duration, track: track) != nil else {
            return nil
        }
        return LyricsCandidate(
            source: .embedded, id: "embedded:\(track.id)", title: track.name,
            artists: track.artists.map(\.name), album: track.album.name,
            duration: track.duration, response: response, matchedByID: true,
            userEdited: found.userEdited)
    }

    /// Only the listener's own edit, for automatic selection's first look:
    /// it wins without asking any provider.
    static func userEditedCandidate(for track: Track) async -> LyricsCandidate? {
        guard let candidate = await candidate(for: track), candidate.userEdited else { return nil }
        return candidate
    }

    static func found(for track: Track) async -> Found? {
        let downloads = (try? await OfflineStore.shared.playableCopies(
            accountScope: DownloadManager.scope, trackID: track.id))?.map(\.url) ?? []
        let cached = (try? await AudioCache.shared.storedEntry(for: track.id))?.fileURL
        guard !downloads.isEmpty || cached != nil else { return nil }

        let stored = await OfflineMetadataStore.shared.lyrics(
            trackID: track.id, scope: DownloadManager.scope)
        var best: Found?
        func consider(_ found: Found?) {
            guard let found else { return }
            if found.userEdited { best = found; return }
            if best?.userEdited != true, best == nil { best = found }
        }

        for url in downloads {
            // A `.lrc` beside the download is the listener's own file.
            let sidecar = url.deletingPathExtension().appendingPathExtension("lrc")
            if let text = readText(sidecar) {
                consider(Found(text: text, userEdited: true))
                if best?.userEdited == true { return best }
            }
            if let texts = embeddedTexts(in: url), let main = texts.main ?? texts.word {
                consider(Found(text: main, wordText: texts.word,
                               translation: texts.translation, romaji: texts.romaji,
                               userEdited: isUserEdit(main, file: url, stored: stored)))
                if best?.userEdited == true { return best }
            }
        }
        if let cached, let texts = embeddedTexts(in: cached), let main = texts.main ?? texts.word {
            // The cache is not user-visible, so its embedded lyrics are the
            // file's own, never an edit.
            consider(Found(text: main, wordText: texts.word,
                           translation: texts.translation, romaji: texts.romaji,
                           userEdited: false))
        }
        return best
    }

    /// Embedded lyrics count as the listener's edit when the file changed
    /// after the download's lyrics were kept and what it now carries differs
    /// from what was kept — or when what was kept already was that edit.
    static func isUserEdit(_ text: String, file: URL, stored: OfflineLyrics?) -> Bool {
        guard let stored, let kept = stored.response else { return false }
        // Compare sung lines, not raw tag text: the app embedding the kept
        // lyrics into the download rewrites the file (and its format), and
        // that must not read as the listener's edit.
        let embeddedLines = lineSignature(LyricsParser.parseLRC(strippingEnhancedTags(text))
            .map { ($0.time, $0.text) })
        let keptLines = lineSignature(LyricsParser.parse(kept).lines.map { ($0.time, $0.text) })
        if !embeddedLines.isEmpty, embeddedLines == keptLines {
            return stored.userEdited == true
        }
        let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?
            .contentModificationDate
        guard let modified else { return false }
        return modified > stored.savedAt.addingTimeInterval(2)
    }

    private static func lineSignature(_ lines: [(time: TimeInterval, text: String)]) -> [String] {
        lines.map { line in
            var text = line.text.trimmingCharacters(in: .whitespaces)
            // Duet labels are stripped by the parser on one side only.
            if let colon = text.firstIndex(where: { $0 == ":" || $0 == "：" }),
               text.distance(from: text.startIndex, to: colon) <= 6,
               !text[..<colon].contains(where: \.isWhitespace) {
                text = String(text[text.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            }
            return "\(Int((line.time * 10).rounded()))|\(text)"
        }
    }

    private static func readText(_ url: URL) -> String? {
        guard let data = try? Data(contentsOf: url), data.count <= 1_048_576 else { return nil }
        let text = String(decoding: data, as: UTF8.self)
        return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text
    }

    /// Tags sit at the head of MP3/FLAC files; an MP4 `moov` atom may sit at
    /// the tail instead, so both ends are read (bounded, never the whole song).
    static func embeddedTexts(in url: URL) -> Texts? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        let limit = 8 * 1024 * 1024
        let head = (try? handle.read(upToCount: limit)) ?? Data()
        if let texts = parseTexts(head) { return texts }
        let size = (try? handle.seekToEnd()) ?? 0
        guard size > UInt64(limit) else { return nil }
        try? handle.seek(toOffset: size - UInt64(limit))
        let tail = (try? handle.read(upToCount: limit)) ?? Data()
        return parseTexts(tail)
    }

    /// A response in the shape the parser and quality scoring already speak:
    /// TTML, word-timed YRC, or line-timed LRC. Plain unsynchronized text is
    /// not usable by the synced column and returns nil via quality scoring.
    static func response(from text: String) -> LyricResponse? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.contains("<tt"), trimmed.contains("xmlns") {
            var response = LyricResponse(lrc: nil, tlyric: nil, romalrc: nil, yrc: nil,
                                         ytlrc: nil, yromalrc: nil, lyricUser: nil,
                                         transUser: nil, nolyric: nil, uncollected: nil)
            response.ttml = .init(lyric: trimmed)
            return response
        }
        if let enhanced = enhancedYRC(trimmed) {
            return try? AlternativeLyricsAPI.response(lrc: enhanced.lrc, yrc: enhanced.yrc)
        }
        let isYRC = trimmed.range(of: #"(?m)^\[\d+,\d+\]"#, options: .regularExpression) != nil
        if isYRC {
            let lines = LyricsParser.parseYRC(trimmed)
            guard lines.contains(where: { $0.words?.isEmpty == false }) else { return nil }
            let lrc = lines.map { line in
                let ms = Int((line.time * 1000).rounded())
                return String(format: "[%02d:%02d.%03d]%@", ms / 60_000, ms / 1000 % 60, ms % 1000, line.text)
            }.joined(separator: "\n")
            return try? AlternativeLyricsAPI.response(lrc: lrc, yrc: trimmed)
        }
        if let synced = try? AlternativeLyricsAPI.response(lrc: strippingEnhancedTags(trimmed)) {
            return synced
        }
        // Plain unsynchronized text: still a response, quality scoring
        // rejects it for the synced column.
        return LyricResponse(lrc: .init(lyric: trimmed), tlyric: nil, romalrc: nil,
                             yrc: nil, ytlrc: nil, yromalrc: nil, lyricUser: nil,
                             transUser: nil, nolyric: nil, uncollected: nil)
    }

    /// The separated tags combined: word timing upgrades the main text,
    /// translation and romaji ride along as their own LRC tracks.
    static func response(from found: Found) -> LyricResponse? {
        var parsed = response(from: found.wordText ?? found.text)
        if parsed?.yrc == nil, let main = response(from: found.text) {
            parsed = main
        }
        guard var result = parsed else { return nil }
        if let translation = found.translation {
            result.tlyric = .init(lyric: strippingEnhancedTags(translation))
        }
        if let romaji = found.romaji {
            var withRomaji = LyricResponse(
                lrc: result.lrc, tlyric: result.tlyric,
                romalrc: .init(lyric: strippingEnhancedTags(romaji)),
                yrc: result.yrc, ytlrc: result.ytlrc, yromalrc: result.yromalrc,
                lyricUser: result.lyricUser, transUser: result.transUser,
                nolyric: result.nolyric, uncollected: result.uncollected)
            withRomaji.pureMusic = result.pureMusic
            withRomaji.ttml = result.ttml
            result = withRomaji
        }
        return result
    }

    /// Enhanced LRC (`[mm:ss.xx]<mm:ss.xx>word…`), the word-timing form tags
    /// can carry, as line LRC plus YRC. A word ends where the next begins;
    /// a line's last word is capped, since its true end is not written.
    static func enhancedYRC(_ text: String) -> (lrc: String, yrc: String)? {
        guard text.contains("<"), text.range(
            of: #"<\d+:\d+(?:[.:]\d+)?>"#, options: .regularExpression) != nil else { return nil }
        struct Word { let start: TimeInterval; let text: String }
        var lines: [(start: TimeInterval, words: [Word])] = []
        for rawLine in text.components(separatedBy: .newlines) {
            var rest = Substring(rawLine)
            var lineStart: TimeInterval?
            if let stamp = stampPrefix(rest, open: "[", close: "]") {
                lineStart = stamp.time
                rest = stamp.rest
            }
            var words: [Word] = []
            while let open = rest.firstIndex(of: "<"),
                  let stamp = stampPrefix(rest[open...], open: "<", close: ">") {
                if words.isEmpty, open > rest.startIndex, let lineStart {
                    let lead = String(rest[..<open])
                    if !lead.isEmpty { words.append(Word(start: lineStart, text: lead)) }
                }
                let end = stamp.rest.firstIndex(of: "<") ?? stamp.rest.endIndex
                let word = String(stamp.rest[..<end])
                if !word.isEmpty { words.append(Word(start: stamp.time, text: word)) }
                rest = stamp.rest[end...]
            }
            guard let start = lineStart ?? words.first?.start, !words.isEmpty else { continue }
            lines.append((start, words))
        }
        guard lines.contains(where: { $0.words.count > 1 }) else { return nil }
        var lrc: [String] = []
        var yrc: [String] = []
        for (index, line) in lines.enumerated() {
            let nextStart = index + 1 < lines.count ? lines[index + 1].start : line.start + 5
            var timed: [String] = []
            var lineEnd = line.start
            for (wordIndex, word) in line.words.enumerated() {
                let end = wordIndex + 1 < line.words.count
                    ? line.words[wordIndex + 1].start
                    : min(nextStart, word.start + 2.5)
                let duration = max(0.05, end - word.start)
                lineEnd = max(lineEnd, word.start + duration)
                timed.append("(\(Int((word.start * 1000).rounded())),\(Int((duration * 1000).rounded())),0)\(word.text)")
            }
            let startMS = Int((line.start * 1000).rounded())
            lrc.append(String(format: "[%02d:%02d.%03d]%@",
                              startMS / 60_000, startMS / 1000 % 60, startMS % 1000,
                              line.words.map(\.text).joined()))
            yrc.append("[\(startMS),\(Int(((lineEnd - line.start) * 1000).rounded()))]\(timed.joined())")
        }
        return (lrc.joined(separator: "\n"), yrc.joined(separator: "\n"))
    }

    static func strippingEnhancedTags(_ text: String) -> String {
        text.replacingOccurrences(of: #"<\d+:\d+(?:[.:]\d+)?>"#, with: "",
                                  options: .regularExpression)
    }

    private static func stampPrefix(_ text: Substring, open: Character, close: Character)
        -> (time: TimeInterval, rest: Substring)? {
        guard text.first == open, let end = text.firstIndex(of: close) else { return nil }
        let stamp = text[text.index(after: text.startIndex)..<end]
        let parts = stamp.split(separator: ":")
        guard parts.count == 2, let minutes = Double(parts[0]),
              let seconds = Double(parts[1].replacingOccurrences(of: ":", with: ".")),
              minutes >= 0, seconds >= 0 else { return nil }
        let time = minutes * 60 + seconds
        // An absurd stamp (or "inf") would trap later Int conversions.
        guard time.isFinite, time <= 86_400 else { return nil }
        return (time, text[text.index(after: end)...])
    }

    // MARK: - Tag parsing

    /// Synchronized lyrics from a file's tag bytes, whichever container
    /// announced itself. Prefers a timed text over a plain one.
    static func parse(_ data: Data) -> String? {
        parseTexts(data)?.main
    }

    static func parseTexts(_ data: Data) -> Texts? {
        let bytes = [UInt8](data)
        for texts in [id3Texts(bytes), flacTexts(bytes),
                      mp4Lyrics(bytes).map { Texts(main: $0) }].compactMap({ $0 }) {
            if let main = texts.main, isSynchronized(main) || texts.word != nil { return texts }
        }
        return [id3Texts(bytes), flacTexts(bytes),
                mp4Lyrics(bytes).map { Texts(main: $0) }].compactMap { $0 }.first
    }

    static func isSynchronized(_ text: String) -> Bool {
        text.range(of: #"\[\d+:\d+(?:[.:]\d+)?\]"#, options: .regularExpression) != nil
            || text.range(of: #"(?m)^\[\d+,\d+\]"#, options: .regularExpression) != nil
            || text.contains("<tt")
    }

    // ID3v2 USLT/SYLT, plus TXXX frames a tagger labelled as lyrics.
    private static func id3Texts(_ bytes: [UInt8]) -> Texts? {
        guard bytes.count > 10, Array(bytes[0..<3]) == Array("ID3".utf8) else { return nil }
        let major = bytes[3]
        guard major == 3 || major == 4 else { return nil }
        let tagSize = synchsafe(bytes, at: 6)
        var offset = 10
        // An extended header (flag 0x40) precedes the frames.
        if bytes[5] & 0x40 != 0 {
            guard bytes.count > offset + 4 else { return nil }
            offset += major == 4 ? synchsafe(bytes, at: offset) : 4 + Int(uint32BE(bytes, at: offset))
        }
        let end = min(bytes.count, 10 + tagSize)
        var texts = Texts()
        while offset + 10 <= end {
            let id = String(decoding: bytes[offset..<(offset + 4)], as: UTF8.self)
            guard id.allSatisfy({ $0.isLetter || $0.isNumber }) else { break }
            let size = major == 4 ? synchsafe(bytes, at: offset + 4)
                : Int(uint32BE(bytes, at: offset + 4))
            let body = offset + 10
            guard size >= 0, body + size <= end else { break }
            let frame = Array(bytes[body..<(body + size)])
            switch id {
            case "SYLT":
                // Line-timed; the word timing lives in its own tag.
                if texts.main == nil || !isSynchronized(texts.main ?? "") {
                    texts.main = syltText(frame) ?? texts.main
                }
            case "USLT":
                if let text = describedText(frame),
                   texts.main == nil || (isSynchronized(text) && !isSynchronized(texts.main ?? "")) {
                    texts.main = text
                }
            case "TXXX":
                if let pair = describedPair(frame) {
                    switch pair.0.lowercased() {
                    case "lyrics", "unsyncedlyrics", "syncedlyrics":
                        if texts.main == nil
                            || (isSynchronized(pair.1) && !isSynchronized(texts.main ?? "")) {
                            texts.main = pair.1
                        }
                    case "word lyrics", "word_lyrics":
                        texts.word = texts.word ?? pair.1
                    case "translated lyrics", "translated_lyrics":
                        texts.translation = texts.translation ?? pair.1
                    case "romaji lyrics", "romaji_lyrics":
                        texts.romaji = texts.romaji ?? pair.1
                    default:
                        break
                    }
                }
            default:
                break
            }
            offset = body + size
        }
        return texts.main == nil && texts.word == nil ? nil : texts
    }

    /// Encoding byte, language, descriptor, then the text.
    private static func describedText(_ frame: [UInt8]) -> String? {
        guard frame.count > 4 else { return nil }
        let encoding = frame[0]
        guard let split = descriptorEnd(frame, from: 4, encoding: encoding) else { return nil }
        return decode(Array(frame[split...]), encoding: encoding)
    }

    private static func describedPair(_ frame: [UInt8]) -> (String, String)? {
        guard let encoding = frame.first,
              let split = descriptorEnd(frame, from: 1, encoding: encoding),
              let name = decode(Array(frame[1..<split]), encoding: encoding),
              let value = decode(Array(frame[split...]), encoding: encoding) else { return nil }
        return (name, value)
    }

    /// SYLT entries are text + a 4-byte timestamp; only millisecond stamps
    /// (format 2) can become LRC lines.
    private static func syltText(_ frame: [UInt8]) -> String? {
        guard frame.count > 6, frame[4] == 2 else { return nil }
        let encoding = frame[0]
        guard var offset = descriptorEnd(frame, from: 6, encoding: encoding) else { return nil }
        var lines: [String] = []
        while offset < frame.count {
            guard let split = descriptorEnd(frame, from: offset, encoding: encoding),
                  split + 4 <= frame.count else { break }
            let text = decode(Array(frame[offset..<split]), encoding: encoding) ?? ""
            let ms = Int(uint32BE(frame, at: split))
            if !text.trimmingCharacters(in: .whitespaces).isEmpty {
                lines.append(String(format: "[%02d:%02d.%03d]%@",
                                    ms / 60_000, ms / 1000 % 60, ms % 1000, text))
            }
            offset = split + 4
        }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    /// The index just past a null-terminated descriptor, terminator included.
    private static func descriptorEnd(_ bytes: [UInt8], from start: Int, encoding: UInt8) -> Int? {
        if encoding == 1 || encoding == 2 {
            var index = start
            while index + 1 < bytes.count {
                if bytes[index] == 0, bytes[index + 1] == 0 { return index + 2 }
                index += 2
            }
            return nil
        }
        guard let zero = bytes[start...].firstIndex(of: 0) else { return nil }
        return zero + 1
    }

    private static func decode(_ bytes: [UInt8], encoding: UInt8) -> String? {
        var bytes = bytes
        while bytes.last == 0 { bytes.removeLast() }
        guard !bytes.isEmpty else { return nil }
        let text: String?
        switch encoding {
        case 0: text = String(bytes: bytes, encoding: .isoLatin1)
        case 1: text = String(bytes: bytes, encoding: .utf16)
        case 2: text = String(bytes: bytes, encoding: .utf16BigEndian)
        default: text = String(bytes: bytes, encoding: .utf8)
        }
        let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed?.isEmpty == false ? trimmed : nil
    }

    // FLAC Vorbis comment block (type 4).
    private static func flacTexts(_ bytes: [UInt8]) -> Texts? {
        guard bytes.count > 8, Array(bytes[0..<4]) == Array("fLaC".utf8) else { return nil }
        var offset = 4
        while offset + 4 <= bytes.count {
            let last = bytes[offset] & 0x80 != 0
            let type = bytes[offset] & 0x7F
            let length = Int(bytes[offset + 1]) << 16 | Int(bytes[offset + 2]) << 8 | Int(bytes[offset + 3])
            let body = offset + 4
            guard body + length <= bytes.count else { return nil }
            if type == 4 {
                return vorbisTexts(Array(bytes[body..<(body + length)]))
            }
            if last { break }
            offset = body + length
        }
        return nil
    }

    private static func vorbisTexts(_ bytes: [UInt8]) -> Texts? {
        var offset = 0
        func take32() -> Int? {
            guard offset + 4 <= bytes.count else { return nil }
            defer { offset += 4 }
            return Int(bytes[offset]) | Int(bytes[offset + 1]) << 8
                | Int(bytes[offset + 2]) << 16 | Int(bytes[offset + 3]) << 24
        }
        guard let vendor = take32(), offset + vendor <= bytes.count else { return nil }
        offset += vendor
        guard let count = take32() else { return nil }
        var texts = Texts()
        for _ in 0..<count {
            guard let length = take32(), offset + length <= bytes.count else { break }
            let entry = String(decoding: bytes[offset..<(offset + length)], as: UTF8.self)
            offset += length
            guard let equals = entry.firstIndex(of: "=") else { continue }
            let key = entry[..<equals].uppercased()
            let value = String(entry[entry.index(after: equals)...])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty else { continue }
            switch key {
            case "LYRICS", "UNSYNCEDLYRICS", "SYNCEDLYRICS":
                if texts.main == nil
                    || (isSynchronized(value) && !isSynchronized(texts.main ?? "")) {
                    texts.main = value
                }
            case "WORD_LYRICS":
                texts.word = texts.word ?? value
            case "TRANSLATED_LYRICS":
                texts.translation = texts.translation ?? value
            case "ROMAJI_LYRICS":
                texts.romaji = texts.romaji ?? value
            default:
                continue
            }
        }
        return texts.main == nil && texts.word == nil ? nil : texts
    }

    // MP4/M4A `moov/udta/meta/ilst/©lyr/data`.
    private static func mp4Lyrics(_ bytes: [UInt8]) -> String? {
        func atoms(in range: Range<Int>) -> [(type: [UInt8], body: Range<Int>)] {
            var result: [(type: [UInt8], body: Range<Int>)] = []
            var offset = range.lowerBound
            while offset + 8 <= range.upperBound {
                var size = Int(uint32BE(bytes, at: offset))
                let type = Array(bytes[(offset + 4)..<(offset + 8)])
                var header = 8
                if size == 1, offset + 16 <= range.upperBound {
                    size = Int(uint32BE(bytes, at: offset + 8)) << 32 | Int(uint32BE(bytes, at: offset + 12))
                    header = 16
                } else if size == 0 {
                    size = range.upperBound - offset
                }
                guard size >= header, offset + size <= range.upperBound else { break }
                result.append((type, (offset + header)..<(offset + size)))
                offset += size
            }
            return result
        }
        func child(_ type: String, in range: Range<Int>) -> Range<Int>? {
            atoms(in: range).first { $0.type == Array(type.utf8) }?.body
        }
        // A tail window may start mid-`mdat`; scan for a plausible `moov`.
        func scannedMoov() -> Range<Int>? {
            guard bytes.count > 8 else { return nil }
            for offset in 0...(bytes.count - 8) where Array(bytes[(offset + 4)..<(offset + 8)]) == Array("moov".utf8) {
                let size = Int(uint32BE(bytes, at: offset))
                if size >= 8, offset + size <= bytes.count {
                    return (offset + 8)..<(offset + size)
                }
            }
            return nil
        }
        guard let moov = child("moov", in: 0..<bytes.count) ?? scannedMoov(),
              let udta = child("udta", in: moov),
              let meta = child("meta", in: udta), meta.count > 4,
              let ilst = child("ilst", in: (meta.lowerBound + 4)..<meta.upperBound) else { return nil }
        for atom in atoms(in: ilst) where atom.type == [0xA9] + Array("lyr".utf8) {
            guard let data = child("data", in: atom.body), data.count > 8 else { continue }
            // data atom: 4 bytes type flags (1 = UTF-8, 2 = UTF-16), 4 locale.
            let encoding: UInt8 = uint32BE(bytes, at: data.lowerBound) == 2 ? 1 : 3
            return decode(Array(bytes[(data.lowerBound + 8)..<data.upperBound]), encoding: encoding)
        }
        return nil
    }

    private static func synchsafe(_ bytes: [UInt8], at offset: Int) -> Int {
        guard offset + 4 <= bytes.count else { return 0 }
        return Int(bytes[offset] & 0x7F) << 21 | Int(bytes[offset + 1] & 0x7F) << 14
            | Int(bytes[offset + 2] & 0x7F) << 7 | Int(bytes[offset + 3] & 0x7F)
    }

    private static func uint32BE(_ bytes: [UInt8], at offset: Int) -> UInt32 {
        guard offset + 4 <= bytes.count else { return 0 }
        return UInt32(bytes[offset]) << 24 | UInt32(bytes[offset + 1]) << 16
            | UInt32(bytes[offset + 2]) << 8 | UInt32(bytes[offset + 3])
    }
}
