import Foundation

/// An ID3v2 tag as found at the head of an MP3, an ADTS AAC stream, a FLAC
/// from QQ Music, or inside a WAV `id3` chunk. Frames Coda does not manage
/// are kept raw so a rewrite can put them back untouched.
struct ID3Tag {
    struct Frame {
        let id: String
        let flags: Int
        let body: [UInt8]
    }
    let version: Int
    let frames: [Frame]
    /// Bytes the whole tag occupies, header and footer included.
    let totalLength: Int

    /// Frame IDs the metadata writer owns; anything else survives a rewrite.
    static let managedIDs: Set<String> = [
        "TIT2", "TPE1", "TPE2", "TALB", "TCON", "TCOM", "TEXT", "TSRC",
        "TYER", "TDRC", "TDOR", "TRCK", "TPOS", "USLT", "SYLT", "APIC", "COMM",
    ]
    /// TXXX descriptions the writer owns, matched case-insensitively.
    static let managedDescriptions: Set<String> = [
        "romaji lyrics", "word lyrics", "translated lyrics", "isrc", "lyricist",
    ]

    static func parse(_ bytes: [UInt8], at start: Int = 0) -> ID3Tag? {
        guard TagBytes.ascii(bytes, start, 3) == "ID3",
              start + 10 <= bytes.count else { return nil }
        let version = Int(bytes[start + 3])
        guard [2, 3, 4].contains(version), let size = TagBytes.synchsafe(bytes, start + 6) else { return nil }
        let flags = bytes[start + 5]
        let bodyStart = start + 10
        let bodyEnd = min(bytes.count, bodyStart + size)
        guard bodyEnd > bodyStart else { return nil }
        var body = Array(bytes[bodyStart..<bodyEnd])
        if flags & 0x80 != 0 { body = deunsynchronised(body) }
        var offset = 0
        if flags & 0x40 != 0 {
            // Extended header: v2.3 stores its size plainly, v2.4 synchsafe
            // and including the size field itself.
            if version == 3, let ext = TagBytes.u32BE(body, 0) { offset = 4 + ext }
            if version == 4, let ext = TagBytes.synchsafe(body, 0) { offset = ext }
        }
        var frames: [Frame] = []
        while offset < body.count {
            if version == 2 {
                guard let id = TagBytes.ascii(body, offset, 3), id != "\0\0\0",
                      let length = TagBytes.u24BE(body, offset + 3),
                      offset + 6 + length <= body.count else { break }
                frames.append(Frame(id: Self.v22Names[id] ?? id, flags: 0,
                                    body: Array(body[(offset + 6)..<(offset + 6 + length)])))
                offset += 6 + length
            } else {
                guard let id = TagBytes.ascii(body, offset, 4),
                      id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }),
                      let length = version == 4 ? TagBytes.synchsafe(body, offset + 4)
                                                 : TagBytes.u32BE(body, offset + 4),
                      let frameFlags = TagBytes.u16BE(body, offset + 8),
                      offset + 10 + length <= body.count else { break }
                frames.append(Frame(id: id, flags: frameFlags,
                                    body: Array(body[(offset + 10)..<(offset + 10 + length)])))
                offset += 10 + length
            }
        }
        let footer = flags & 0x10 != 0 ? 10 : 0
        return ID3Tag(version: version, frames: frames, totalLength: 10 + size + footer)
    }

    private static let v22Names = [
        "TT2": "TIT2", "TP1": "TPE1", "TP2": "TPE2", "TAL": "TALB", "TCO": "TCON",
        "TCM": "TCOM", "TXT": "TEXT", "TRC": "TSRC", "TYE": "TYER", "TRK": "TRCK",
        "TPA": "TPOS", "ULT": "USLT", "COM": "COMM",
    ]

    private static func deunsynchronised(_ body: [UInt8]) -> [UInt8] {
        var result: [UInt8] = []
        result.reserveCapacity(body.count)
        var index = 0
        while index < body.count {
            result.append(body[index])
            if body[index] == 0xFF, index + 1 < body.count, body[index + 1] == 0x00 { index += 1 }
            index += 1
        }
        return result
    }

    var metadata: EmbeddedAudioMetadata {
        var result = EmbeddedAudioMetadata()
        for frame in frames {
            switch frame.id {
            case "TIT2": result.title = result.title ?? Self.text(frame.body)
            case "TPE1": result.artist = result.artist ?? Self.text(frame.body)
            case "TPE2": result.albumArtist = result.albumArtist ?? Self.text(frame.body)
            case "TALB": result.album = result.album ?? Self.text(frame.body)
            case "TCON": result.genre = result.genre ?? Self.text(frame.body)
            case "TCOM": result.composer = result.composer ?? Self.text(frame.body)
            case "TEXT": result.lyricist = result.lyricist ?? Self.text(frame.body)
            case "TSRC": result.isrc = result.isrc ?? Self.text(frame.body)
            case "TYER", "TDRC", "TDOR": result.year = result.year ?? TagBytes.year(Self.text(frame.body))
            case "TRCK":
                let pair = TagBytes.numberPair(Self.text(frame.body))
                result.trackNumber = result.trackNumber ?? pair.0
                result.trackTotal = result.trackTotal ?? pair.1
            case "TPOS":
                let pair = TagBytes.numberPair(Self.text(frame.body))
                result.discNumber = result.discNumber ?? pair.0
                result.discTotal = result.discTotal ?? pair.1
            case "USLT": result.lyrics = result.lyrics ?? Self.describedText(frame.body)
            case "COMM": result.comment = result.comment ?? Self.describedText(frame.body)
            case "SYLT": result.wordLyrics = result.wordLyrics ?? Self.syltText(frame.body)
            case "APIC":
                if result.artwork == nil, let picture = Self.picture(frame.body) {
                    result.artwork = picture.data
                    result.artworkMimeType = picture.mimeType
                }
            case "TXXX":
                guard let pair = Self.describedPair(frame.body) else { continue }
                switch pair.description.lowercased() {
                case "romaji lyrics": result.romajiLyrics = result.romajiLyrics ?? pair.value
                case "word lyrics": result.wordLyrics = pair.value
                case "translated lyrics": result.translatedLyrics = result.translatedLyrics ?? pair.value
                case "isrc": result.isrc = result.isrc ?? pair.value
                case "lyricist": result.lyricist = result.lyricist ?? pair.value
                default: break
                }
            default: break
            }
        }
        return result
    }

    /// ID3v1, only when no v2 tag exists: title/artist/album/year/track.
    static func parseV1(_ bytes: [UInt8]) -> EmbeddedAudioMetadata? {
        guard bytes.count >= 128 else { return nil }
        let tag = Array(bytes.suffix(128))
        guard TagBytes.ascii(tag, 0, 3) == "TAG" else { return nil }
        func field(_ offset: Int, _ count: Int) -> String? {
            let raw = Array(tag[offset..<(offset + count)]).prefix { $0 != 0 }
            return TagBytes.cleaned(String(bytes: raw, encoding: .isoLatin1))
        }
        var result = EmbeddedAudioMetadata()
        result.title = field(3, 30)
        result.artist = field(33, 30)
        result.album = field(63, 30)
        result.year = TagBytes.year(field(93, 4))
        result.comment = field(97, 28)
        if tag[125] == 0, tag[126] > 0 { result.trackNumber = Int(tag[126]) }
        return result
    }

    // MARK: Frame body decoding

    /// A text frame: encoding byte, then the string. Several values in one
    /// frame (NUL-separated in v2.4) read as one joined credit.
    static func text(_ body: [UInt8]) -> String? {
        guard let encoding = body.first else { return nil }
        let values = decode(Array(body.dropFirst()), encoding: encoding)
            .split(separator: "\0").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        return values.isEmpty ? nil : values.joined(separator: ", ")
    }

    /// USLT/COMM: encoding, language, description, then the text itself.
    static func describedText(_ body: [UInt8]) -> String? {
        describedPair(body, language: true)?.value
    }

    static func describedPair(_ body: [UInt8], language: Bool = false) -> (description: String, value: String)? {
        guard let encoding = body.first else { return nil }
        var offset = 1 + (language ? 3 : 0)
        guard offset <= body.count,
              let (description, next) = terminated(body, from: offset, encoding: encoding) else { return nil }
        offset = next
        let value = decode(Array(body[offset...]), encoding: encoding)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\0"))
        guard let cleaned = TagBytes.cleaned(value) else { return nil }
        return (description, cleaned)
    }

    static func picture(_ body: [UInt8]) -> (mimeType: String, data: Data)? {
        guard let encoding = body.first,
              let (mime, afterMime) = terminated(body, from: 1, encoding: 0),
              afterMime < body.count,
              let (_, afterDescription) = terminated(body, from: afterMime + 1, encoding: encoding),
              afterDescription < body.count else { return nil }
        let mimeType = mime.isEmpty || mime == "-->" ? "image/jpeg" : mime
        return (mimeType, Data(body[afterDescription...]))
    }

    /// SYLT syllables back into enhanced LRC, so word timing survives a
    /// round trip through any container.
    static func syltText(_ body: [UInt8]) -> String? {
        guard let encoding = body.first, body.count > 6 else { return nil }
        let timestampFormat = body[4]
        guard timestampFormat == 2,
              let (_, start) = terminated(body, from: 6, encoding: encoding) else { return nil }
        var syllables: [(time: TimeInterval, text: String)] = []
        var offset = start
        while offset < body.count,
              let (text, next) = terminated(body, from: offset, encoding: encoding),
              let stamp = TagBytes.u32BE(body, next) {
            syllables.append((TimeInterval(stamp) / 1000, text))
            offset = next + 4
        }
        guard !syllables.isEmpty else { return nil }
        return EnhancedLyrics.text(syllables: syllables)
    }

    /// Reads a NUL-terminated string in an ID3 encoding; returns it and the
    /// offset just past the terminator.
    static func terminated(_ body: [UInt8], from offset: Int, encoding: UInt8) -> (String, Int)? {
        guard offset <= body.count else { return nil }
        if encoding == 1 || encoding == 2 {
            var index = offset
            while index + 1 < body.count {
                if body[index] == 0, body[index + 1] == 0 {
                    return (decode(Array(body[offset..<index]), encoding: encoding), index + 2)
                }
                index += 2
            }
            return (decode(Array(body[offset...]), encoding: encoding), body.count)
        }
        if let end = body[offset...].firstIndex(of: 0) {
            return (decode(Array(body[offset..<end]), encoding: encoding), end + 1)
        }
        return (decode(Array(body[offset...]), encoding: encoding), body.count)
    }

    static func decode(_ bytes: [UInt8], encoding: UInt8) -> String {
        switch encoding {
        case 1:
            if bytes.starts(with: [0xFF, 0xFE]) {
                return String(bytes: bytes.dropFirst(2), encoding: .utf16LittleEndian) ?? ""
            }
            if bytes.starts(with: [0xFE, 0xFF]) {
                return String(bytes: bytes.dropFirst(2), encoding: .utf16BigEndian) ?? ""
            }
            return String(bytes: bytes, encoding: .utf16BigEndian) ?? ""
        case 2:
            return String(bytes: bytes, encoding: .utf16BigEndian) ?? ""
        case 3:
            return String(bytes: bytes, encoding: .utf8) ?? String(bytes: bytes, encoding: .isoLatin1) ?? ""
        default:
            return String(bytes: bytes, encoding: .isoLatin1) ?? ""
        }
    }
}

/// Enhanced LRC (`[mm:ss.xx]<mm:ss.xx>word…`) is the word-timed form Coda
/// embeds everywhere; SYLT frames and YRC responses convert through it.
enum EnhancedLyrics {
    static func stamp(_ time: TimeInterval) -> String {
        let total = max(0, time)
        let minutes = Int(total) / 60
        let seconds = total - TimeInterval(minutes * 60)
        return String(format: "%02d:%05.2f", minutes, seconds)
    }

    /// Syllables in singing order; a newline inside a syllable ends its line.
    static func text(syllables: [(time: TimeInterval, text: String)]) -> String {
        var lines: [String] = []
        var current = ""
        var lineStart: TimeInterval?
        func flush() {
            guard let start = lineStart, !current.isEmpty else { return }
            lines.append("[\(stamp(start))]\(current)")
            current = ""
            lineStart = nil
        }
        for syllable in syllables {
            let parts = syllable.text.components(separatedBy: "\n")
            for (index, part) in parts.enumerated() {
                if index > 0 { flush() }
                if part.isEmpty { continue }
                if lineStart == nil { lineStart = syllable.time }
                current += "<\(stamp(syllable.time))>\(part)"
            }
        }
        flush()
        return lines.joined(separator: "\n")
    }

    /// The syllables an enhanced LRC text names, in order.
    static func syllables(_ text: String) -> [(time: TimeInterval, text: String)] {
        var result: [(TimeInterval, String)] = []
        for line in text.components(separatedBy: .newlines) {
            var rest = Substring(line)
            // A leading line stamp, then word stamps; a line without word
            // stamps contributes its whole text at the line's time.
            var lineTime: TimeInterval?
            if let (time, tail) = stampPrefix(rest, open: "[", close: "]") {
                lineTime = time
                rest = tail
            }
            var foundWord = false
            while let open = rest.firstIndex(of: "<"),
                  let (time, tail) = stampPrefix(rest[open...], open: "<", close: ">") {
                if open > rest.startIndex, let lineTime, !foundWord {
                    let lead = String(rest[..<open])
                    if !lead.isEmpty { result.append((lineTime, lead)) }
                }
                foundWord = true
                let end = tail.firstIndex(of: "<") ?? tail.endIndex
                let word = String(tail[..<end])
                if !word.isEmpty { result.append((time, word)) }
                rest = tail[end...]
            }
            if !foundWord, let lineTime, !rest.isEmpty {
                result.append((lineTime, String(rest)))
            }
        }
        return result
    }

    private static func stampPrefix(_ text: Substring, open: Character, close: Character)
        -> (TimeInterval, Substring)? {
        guard text.first == open, let end = text.firstIndex(of: close) else { return nil }
        let inside = text[text.index(after: text.startIndex)..<end]
        let parts = inside.split(separator: ":")
        guard parts.count == 2, let minutes = Double(parts[0]), let seconds = Double(parts[1]),
              minutes >= 0, seconds >= 0 else { return nil }
        let time = minutes * 60 + seconds
        // An absurd stamp (or "inf") would trap later Int conversions.
        guard time.isFinite, time <= 86_400 else { return nil }
        return (time, text[text.index(after: end)...])
    }
}
