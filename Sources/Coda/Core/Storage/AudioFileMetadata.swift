import Foundation

/// The tags a downloaded or imported file carries inside itself: what Coda
/// writes into a finished download, and what it reads back from a local file
/// the user brings in. A nil field means "not known"; the writer leaves a
/// nil field's existing tag untouched, so embedding never erases a value
/// (an ISRC, say) that only the file itself knew.
struct EmbeddedAudioMetadata: Equatable {
    var title: String?
    var artist: String?
    var albumArtist: String?
    var album: String?
    var genre: String?
    var composer: String?
    var lyricist: String?
    var isrc: String?
    var year: Int?
    var trackNumber: Int?
    var trackTotal: Int?
    var discNumber: Int?
    var discTotal: Int?
    /// Synced (LRC) or plain lyrics, as the main lyrics tag holds them.
    var lyrics: String?
    /// Timed romaji lines (LRC), kept apart from the main lyrics.
    var romajiLyrics: String?
    /// Word-timed lyrics in enhanced LRC (`[mm:ss.xx]<mm:ss.xx>word…`),
    /// the form every container here can carry; ID3 also gets a SYLT frame.
    var wordLyrics: String?
    var translatedLyrics: String?
    var comment: String?
    var artwork: Data?
    var artworkMimeType: String?

    var isEmpty: Bool { self == EmbeddedAudioMetadata() }

    /// Fills fields this value does not know from `other` (usually the tags
    /// already in the file), so a rewrite keeps them.
    func fillingGaps(from other: EmbeddedAudioMetadata) -> EmbeddedAudioMetadata {
        var result = self
        if result.title == nil { result.title = other.title }
        if result.artist == nil { result.artist = other.artist }
        if result.albumArtist == nil { result.albumArtist = other.albumArtist }
        if result.album == nil { result.album = other.album }
        if result.genre == nil { result.genre = other.genre }
        if result.composer == nil { result.composer = other.composer }
        if result.lyricist == nil { result.lyricist = other.lyricist }
        if result.isrc == nil { result.isrc = other.isrc }
        if result.year == nil { result.year = other.year }
        if result.trackNumber == nil { result.trackNumber = other.trackNumber }
        if result.trackTotal == nil { result.trackTotal = other.trackTotal }
        if result.discNumber == nil { result.discNumber = other.discNumber }
        if result.discTotal == nil { result.discTotal = other.discTotal }
        if result.lyrics == nil { result.lyrics = other.lyrics }
        if result.romajiLyrics == nil { result.romajiLyrics = other.romajiLyrics }
        if result.wordLyrics == nil { result.wordLyrics = other.wordLyrics }
        if result.translatedLyrics == nil { result.translatedLyrics = other.translatedLyrics }
        if result.comment == nil { result.comment = other.comment }
        if result.artwork == nil {
            result.artwork = other.artwork
            result.artworkMimeType = other.artworkMimeType
        }
        return result
    }

    static func artworkMimeType(for data: Data) -> String {
        if data.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "image/png" }
        if data.starts(with: [0x47, 0x49, 0x46]) { return "image/gif" }
        return "image/jpeg"
    }
}

/// Reads and writes embedded tags without touching the audio payload.
/// Reading is best-effort and never throws: a tag block Coda cannot parse
/// simply yields what could be read. Writing throws rather than risk
/// corrupting a file whose container it does not fully understand, and the
/// caller keeps the original bytes in that case.
enum AudioFileMetadata {
    enum Failure: Error, Equatable {
        case unsupportedContainer
        case malformedContainer
    }

    static func read(data: Data, format: OfflineAudioFormat) -> EmbeddedAudioMetadata {
        let bytes = [UInt8](data)
        switch format {
        case .mp3, .aac:
            if let tag = ID3Tag.parse(bytes) { return tag.metadata }
            return format == .mp3 ? ID3Tag.parseV1(bytes) ?? EmbeddedAudioMetadata() : EmbeddedAudioMetadata()
        case .flac:
            // QQ Music FLAC often carries an ID3 tag in front of the stream;
            // the native comment wins where both exist.
            let native = VorbisComment.readFLAC(bytes)
            if let tag = ID3Tag.parse(bytes) { return native.fillingGaps(from: tag.metadata) }
            return native
        case .m4a:
            return MP4Tags.read(bytes)
        case .ogg:
            return OggTags.read(bytes)
        case .wav:
            return WAVTags.read(bytes)
        }
    }

    static func read(url: URL, format: OfflineAudioFormat) -> EmbeddedAudioMetadata {
        guard let data = try? Data(contentsOf: url) else { return EmbeddedAudioMetadata() }
        return read(data: data, format: format)
    }
}

// MARK: - Byte helpers shared by the readers and writers

enum TagBytes {
    static func u16BE(_ bytes: [UInt8], _ offset: Int) -> Int? {
        guard offset >= 0, offset + 2 <= bytes.count else { return nil }
        return Int(bytes[offset]) << 8 | Int(bytes[offset + 1])
    }
    static func u24BE(_ bytes: [UInt8], _ offset: Int) -> Int? {
        guard offset >= 0, offset + 3 <= bytes.count else { return nil }
        return Int(bytes[offset]) << 16 | Int(bytes[offset + 1]) << 8 | Int(bytes[offset + 2])
    }
    static func u32BE(_ bytes: [UInt8], _ offset: Int) -> Int? {
        guard offset >= 0, offset + 4 <= bytes.count else { return nil }
        return Int(bytes[offset]) << 24 | Int(bytes[offset + 1]) << 16
            | Int(bytes[offset + 2]) << 8 | Int(bytes[offset + 3])
    }
    static func u32LE(_ bytes: [UInt8], _ offset: Int) -> Int? {
        guard offset >= 0, offset + 4 <= bytes.count else { return nil }
        return Int(bytes[offset]) | Int(bytes[offset + 1]) << 8
            | Int(bytes[offset + 2]) << 16 | Int(bytes[offset + 3]) << 24
    }
    static func ascii(_ bytes: [UInt8], _ offset: Int, _ count: Int) -> String? {
        guard offset >= 0, offset + count <= bytes.count else { return nil }
        return String(bytes: bytes[offset..<(offset + count)], encoding: .isoLatin1)
    }
    static func synchsafe(_ bytes: [UInt8], _ offset: Int) -> Int? {
        guard offset >= 0, offset + 4 <= bytes.count else { return nil }
        return Int(bytes[offset] & 0x7F) << 21 | Int(bytes[offset + 1] & 0x7F) << 14
            | Int(bytes[offset + 2] & 0x7F) << 7 | Int(bytes[offset + 3] & 0x7F)
    }

    static func appendU16BE(_ value: Int, to data: inout Data) {
        data.append(UInt8((value >> 8) & 0xFF)); data.append(UInt8(value & 0xFF))
    }
    static func appendU24BE(_ value: Int, to data: inout Data) {
        data.append(UInt8((value >> 16) & 0xFF)); appendU16BE(value, to: &data)
    }
    static func appendU32BE(_ value: Int, to data: inout Data) {
        data.append(UInt8((value >> 24) & 0xFF)); appendU24BE(value, to: &data)
    }
    static func appendU32LE(_ value: Int, to data: inout Data) {
        data.append(UInt8(value & 0xFF)); data.append(UInt8((value >> 8) & 0xFF))
        data.append(UInt8((value >> 16) & 0xFF)); data.append(UInt8((value >> 24) & 0xFF))
    }
    static func appendSynchsafe(_ value: Int, to data: inout Data) {
        data.append(UInt8((value >> 21) & 0x7F)); data.append(UInt8((value >> 14) & 0x7F))
        data.append(UInt8((value >> 7) & 0x7F)); data.append(UInt8(value & 0x7F))
    }

    /// "3", "3/12" and "03" all name a track; a year may carry a full date.
    static func numberPair(_ text: String?) -> (Int?, Int?) {
        guard let text else { return (nil, nil) }
        let parts = text.split(separator: "/", maxSplits: 1)
        func number(_ part: Substring?) -> Int? {
            guard let part else { return nil }
            let digits = part.prefix { $0.isNumber }
            guard let value = Int(digits), value > 0 else { return nil }
            return value
        }
        return (number(parts.first), parts.count > 1 ? number(parts[1]) : nil)
    }
    static func year(_ text: String?) -> Int? {
        guard let text else { return nil }
        let digits = text.prefix { $0.isNumber }
        guard digits.count >= 4, let value = Int(digits.prefix(4)), (1000...2999).contains(value) else { return nil }
        return value
    }
    static func cleaned(_ text: String?) -> String? {
        guard let text else { return nil }
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }
}
