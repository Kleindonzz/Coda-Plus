import Foundation

/// Vorbis comments, the tag block FLAC and Ogg share: a vendor string and
/// `KEY=value` entries, plus a FLAC picture block for artwork.
enum VorbisComment {
    /// Keys the metadata writer owns, uppercased for comparison.
    static let managedKeys: Set<String> = [
        "TITLE", "ARTIST", "ALBUMARTIST", "ALBUM ARTIST", "ALBUM", "GENRE",
        "COMPOSER", "LYRICIST", "ISRC", "DATE", "YEAR", "TRACKNUMBER",
        "TRACKTOTAL", "TOTALTRACKS", "DISCNUMBER", "DISCTOTAL", "TOTALDISCS",
        "LYRICS", "ROMAJI_LYRICS", "WORD_LYRICS", "TRANSLATED_LYRICS",
        "COMMENT", "DESCRIPTION", "METADATA_BLOCK_PICTURE",
    ]

    struct Block {
        var vendor: String
        var entries: [(key: String, value: String)]
    }

    static func parse(_ bytes: [UInt8], at start: Int = 0) -> Block? {
        var offset = start
        guard let vendorLength = TagBytes.u32LE(bytes, offset),
              offset + 4 + vendorLength <= bytes.count else { return nil }
        let vendor = String(bytes: bytes[(offset + 4)..<(offset + 4 + vendorLength)], encoding: .utf8) ?? ""
        offset += 4 + vendorLength
        guard let count = TagBytes.u32LE(bytes, offset), count <= 100_000 else { return nil }
        offset += 4
        var entries: [(String, String)] = []
        for _ in 0..<count {
            guard let length = TagBytes.u32LE(bytes, offset),
                  offset + 4 + length <= bytes.count,
                  let entry = String(bytes: bytes[(offset + 4)..<(offset + 4 + length)], encoding: .utf8)
            else { return nil }
            offset += 4 + length
            if let equals = entry.firstIndex(of: "=") {
                entries.append((String(entry[..<equals]), String(entry[entry.index(after: equals)...])))
            }
        }
        return Block(vendor: vendor, entries: entries)
    }

    static func serialize(_ block: Block) -> Data {
        var data = Data()
        let vendor = Data(block.vendor.utf8)
        TagBytes.appendU32LE(vendor.count, to: &data)
        data.append(vendor)
        TagBytes.appendU32LE(block.entries.count, to: &data)
        for entry in block.entries {
            let bytes = Data("\(entry.key)=\(entry.value)".utf8)
            TagBytes.appendU32LE(bytes.count, to: &data)
            data.append(bytes)
        }
        return data
    }

    static func metadata(entries: [(key: String, value: String)]) -> EmbeddedAudioMetadata {
        var result = EmbeddedAudioMetadata()
        for entry in entries {
            let value = TagBytes.cleaned(entry.value)
            switch entry.key.uppercased() {
            case "TITLE": result.title = result.title ?? value
            case "ARTIST":
                result.artist = [result.artist, value].compactMap { $0 }.joined(separator: ", ")
                if result.artist?.isEmpty == true { result.artist = nil }
            case "ALBUMARTIST", "ALBUM ARTIST": result.albumArtist = result.albumArtist ?? value
            case "ALBUM": result.album = result.album ?? value
            case "GENRE": result.genre = result.genre ?? value
            case "COMPOSER": result.composer = result.composer ?? value
            case "LYRICIST": result.lyricist = result.lyricist ?? value
            case "ISRC": result.isrc = result.isrc ?? value
            case "DATE", "YEAR": result.year = result.year ?? TagBytes.year(value)
            case "TRACKNUMBER":
                let pair = TagBytes.numberPair(value)
                result.trackNumber = result.trackNumber ?? pair.0
                result.trackTotal = result.trackTotal ?? pair.1
            case "TRACKTOTAL", "TOTALTRACKS":
                result.trackTotal = result.trackTotal ?? TagBytes.numberPair(value).0
            case "DISCNUMBER":
                let pair = TagBytes.numberPair(value)
                result.discNumber = result.discNumber ?? pair.0
                result.discTotal = result.discTotal ?? pair.1
            case "DISCTOTAL", "TOTALDISCS":
                result.discTotal = result.discTotal ?? TagBytes.numberPair(value).0
            case "LYRICS": result.lyrics = result.lyrics ?? value
            case "ROMAJI_LYRICS": result.romajiLyrics = result.romajiLyrics ?? value
            case "WORD_LYRICS": result.wordLyrics = result.wordLyrics ?? value
            case "TRANSLATED_LYRICS": result.translatedLyrics = result.translatedLyrics ?? value
            case "COMMENT", "DESCRIPTION": result.comment = result.comment ?? value
            case "METADATA_BLOCK_PICTURE":
                if result.artwork == nil,
                   let raw = Data(base64Encoded: entry.value),
                   let picture = FLACPicture.parse([UInt8](raw)) {
                    result.artwork = picture.data
                    result.artworkMimeType = picture.mimeType
                }
            default: break
            }
        }
        return result
    }

    /// The managed entries for a metadata value, in a stable order. Fields
    /// left nil produce no entry, so the caller can keep what the file had.
    static func entries(for metadata: EmbeddedAudioMetadata, includePicture: Bool) -> [(String, String)] {
        var entries: [(String, String)] = []
        func add(_ key: String, _ value: String?) {
            if let value, !value.isEmpty { entries.append((key, value)) }
        }
        add("TITLE", metadata.title)
        add("ARTIST", metadata.artist)
        add("ALBUMARTIST", metadata.albumArtist)
        add("ALBUM", metadata.album)
        add("GENRE", metadata.genre)
        add("COMPOSER", metadata.composer)
        add("LYRICIST", metadata.lyricist)
        add("ISRC", metadata.isrc)
        add("DATE", metadata.year.map(String.init))
        add("TRACKNUMBER", metadata.trackNumber.map { number in
            metadata.trackTotal.map { "\(number)/\($0)" } ?? String(number)
        })
        add("DISCNUMBER", metadata.discNumber.map { number in
            metadata.discTotal.map { "\(number)/\($0)" } ?? String(number)
        })
        add("LYRICS", metadata.lyrics)
        add("ROMAJI_LYRICS", metadata.romajiLyrics)
        add("WORD_LYRICS", metadata.wordLyrics)
        add("TRANSLATED_LYRICS", metadata.translatedLyrics)
        add("COMMENT", metadata.comment)
        if includePicture, let artwork = metadata.artwork {
            let picture = FLACPicture.serialize(mimeType: metadata.artworkMimeType
                                                    ?? EmbeddedAudioMetadata.artworkMimeType(for: artwork),
                                                data: artwork)
            entries.append(("METADATA_BLOCK_PICTURE", picture.base64EncodedString()))
        }
        return entries
    }

    /// FLAC metadata blocks after the `fLaC` marker (an ID3 tag in front of
    /// the stream is stepped over).
    struct FLACBlocks {
        var streamStart: Int
        var blocks: [(type: Int, body: [UInt8])]
        var audioStart: Int
    }

    static func flacBlocks(_ bytes: [UInt8]) -> FLACBlocks? {
        var offset = 0
        if let tag = ID3Tag.parse(bytes) { offset = tag.totalLength }
        guard TagBytes.ascii(bytes, offset, 4) == "fLaC" else { return nil }
        let streamStart = offset
        offset += 4
        var blocks: [(Int, [UInt8])] = []
        while offset + 4 <= bytes.count {
            let header = bytes[offset]
            let isLast = header & 0x80 != 0
            let type = Int(header & 0x7F)
            guard let length = TagBytes.u24BE(bytes, offset + 1),
                  offset + 4 + length <= bytes.count else { return nil }
            blocks.append((type, Array(bytes[(offset + 4)..<(offset + 4 + length)])))
            offset += 4 + length
            if isLast { break }
        }
        guard blocks.first?.0 == 0 else { return nil }
        return FLACBlocks(streamStart: streamStart, blocks: blocks, audioStart: offset)
    }

    static func readFLAC(_ bytes: [UInt8]) -> EmbeddedAudioMetadata {
        guard let flac = flacBlocks(bytes) else { return EmbeddedAudioMetadata() }
        var result = EmbeddedAudioMetadata()
        for block in flac.blocks {
            if block.type == 4, let comment = parse(block.body) {
                result = metadata(entries: comment.entries).fillingGaps(from: result)
            }
            if block.type == 6, result.artwork == nil, let picture = FLACPicture.parse(block.body) {
                result.artwork = picture.data
                result.artworkMimeType = picture.mimeType
            }
        }
        return result
    }
}

enum FLACPicture {
    static func parse(_ bytes: [UInt8]) -> (mimeType: String, data: Data)? {
        var offset = 4 // picture type
        guard let mimeLength = TagBytes.u32BE(bytes, offset) else { return nil }
        offset += 4
        guard offset + mimeLength <= bytes.count else { return nil }
        let mime = String(bytes: bytes[offset..<(offset + mimeLength)], encoding: .isoLatin1) ?? "image/jpeg"
        offset += mimeLength
        guard let descriptionLength = TagBytes.u32BE(bytes, offset) else { return nil }
        offset += 4 + descriptionLength + 16 // description, width, height, depth, colours
        guard let dataLength = TagBytes.u32BE(bytes, offset) else { return nil }
        offset += 4
        guard offset + dataLength <= bytes.count, dataLength > 0 else { return nil }
        return (mime.isEmpty ? "image/jpeg" : mime, Data(bytes[offset..<(offset + dataLength)]))
    }

    static func serialize(mimeType: String, data: Data) -> Data {
        var result = Data()
        TagBytes.appendU32BE(3, to: &result) // front cover
        let mime = Data(mimeType.utf8)
        TagBytes.appendU32BE(mime.count, to: &result)
        result.append(mime)
        TagBytes.appendU32BE(0, to: &result) // description
        for _ in 0..<4 { TagBytes.appendU32BE(0, to: &result) } // size/depth/colours unknown
        TagBytes.appendU32BE(data.count, to: &result)
        result.append(data)
        return result
    }
}

/// MP4/M4A `moov/udta/meta/ilst` items.
enum MP4Tags {
    struct Box {
        let type: String
        let start: Int
        let headerLength: Int
        let length: Int
        var bodyStart: Int { start + headerLength }
        var end: Int { start + length }
    }

    static func boxes(_ bytes: [UInt8], from start: Int, to end: Int) -> [Box]? {
        var result: [Box] = []
        var offset = start
        while offset + 8 <= end {
            guard let size = TagBytes.u32BE(bytes, offset),
                  let type = TagBytes.ascii(bytes, offset + 4, 4) else { return nil }
            var length = size
            var header = 8
            if size == 1 {
                guard let high = TagBytes.u32BE(bytes, offset + 8),
                      let low = TagBytes.u32BE(bytes, offset + 12), high == 0 else { return nil }
                length = low
                header = 16
            } else if size == 0 {
                length = end - offset
            }
            guard length >= header, offset + length <= end else { return nil }
            result.append(Box(type: type, start: offset, headerLength: header, length: length))
            offset += length
        }
        return offset == end ? result : nil
    }

    static func child(_ bytes: [UInt8], _ box: Box, _ type: String, fullBox: Bool = false) -> Box? {
        boxes(bytes, from: box.bodyStart + (fullBox ? 4 : 0), to: box.end)?.first { $0.type == type }
    }

    static func read(_ bytes: [UInt8]) -> EmbeddedAudioMetadata {
        var result = EmbeddedAudioMetadata()
        guard let top = boxes(bytes, from: 0, to: bytes.count),
              let moov = top.first(where: { $0.type == "moov" }),
              let udta = child(bytes, moov, "udta"),
              let meta = child(bytes, udta, "meta"),
              let ilst = child(bytes, meta, "ilst", fullBox: true),
              let items = boxes(bytes, from: ilst.bodyStart, to: ilst.end) else { return result }
        for item in items {
            if item.type == "----" {
                guard let name = freeformName(bytes, item),
                      let value = dataText(bytes, item) else { continue }
                switch name.lowercased() {
                case "isrc": result.isrc = result.isrc ?? value
                case "lyricist": result.lyricist = result.lyricist ?? value
                case "romaji lyrics": result.romajiLyrics = result.romajiLyrics ?? value
                case "word lyrics": result.wordLyrics = result.wordLyrics ?? value
                case "translated lyrics": result.translatedLyrics = result.translatedLyrics ?? value
                default: break
                }
                continue
            }
            switch item.type {
            case "\u{00A9}nam": result.title = result.title ?? dataText(bytes, item)
            case "\u{00A9}ART", "aART":
                if item.type == "aART" { result.albumArtist = result.albumArtist ?? dataText(bytes, item) }
                else { result.artist = result.artist ?? dataText(bytes, item) }
            case "\u{00A9}alb": result.album = result.album ?? dataText(bytes, item)
            case "\u{00A9}gen": result.genre = result.genre ?? dataText(bytes, item)
            case "\u{00A9}wrt": result.composer = result.composer ?? dataText(bytes, item)
            case "\u{00A9}day": result.year = result.year ?? TagBytes.year(dataText(bytes, item))
            case "\u{00A9}lyr": result.lyrics = result.lyrics ?? dataText(bytes, item)
            case "\u{00A9}cmt": result.comment = result.comment ?? dataText(bytes, item)
            case "trkn":
                let pair = numberPair(bytes, item)
                result.trackNumber = result.trackNumber ?? pair.0
                result.trackTotal = result.trackTotal ?? pair.1
            case "disk":
                let pair = numberPair(bytes, item)
                result.discNumber = result.discNumber ?? pair.0
                result.discTotal = result.discTotal ?? pair.1
            case "covr":
                if result.artwork == nil, let data = dataPayload(bytes, item) {
                    result.artwork = data.payload
                    result.artworkMimeType = data.type == 14 ? "image/png" : "image/jpeg"
                }
            default: break
            }
        }
        return result
    }

    static func dataPayload(_ bytes: [UInt8], _ item: Box) -> (type: Int, payload: Data)? {
        guard let data = child(bytes, item, "data"),
              let type = TagBytes.u32BE(bytes, data.bodyStart),
              data.bodyStart + 8 <= data.end else { return nil }
        return (type, Data(bytes[(data.bodyStart + 8)..<data.end]))
    }

    static func dataText(_ bytes: [UInt8], _ item: Box) -> String? {
        guard let payload = dataPayload(bytes, item)?.payload else { return nil }
        return TagBytes.cleaned(String(data: payload, encoding: .utf8)
                                    ?? String(data: payload, encoding: .utf16BigEndian))
    }

    static func numberPair(_ bytes: [UInt8], _ item: Box) -> (Int?, Int?) {
        guard let payload = dataPayload(bytes, item)?.payload, payload.count >= 6 else { return (nil, nil) }
        let raw = [UInt8](payload)
        let number = TagBytes.u16BE(raw, 2)
        let total = TagBytes.u16BE(raw, 4)
        return (number.flatMap { $0 > 0 ? $0 : nil }, total.flatMap { $0 > 0 ? $0 : nil })
    }

    static func freeformName(_ bytes: [UInt8], _ item: Box) -> String? {
        guard let name = child(bytes, item, "name"), name.bodyStart + 4 <= name.end else { return nil }
        return String(bytes: bytes[(name.bodyStart + 4)..<name.end], encoding: .utf8)
    }
}

/// Ogg pages and the Vorbis/Opus comment packet they carry.
enum OggTags {
    struct Page {
        let headerType: UInt8
        let granule: UInt64
        let serial: UInt32
        let sequence: UInt32
        let segments: [UInt8]
        let bodyStart: Int
        var bodyLength: Int { segments.reduce(0) { $0 + Int($1) } }
        var end: Int { bodyStart + bodyLength }
    }

    static func pages(_ bytes: [UInt8]) -> [Page]? {
        var result: [Page] = []
        var offset = 0
        while offset < bytes.count {
            guard TagBytes.ascii(bytes, offset, 4) == "OggS", offset + 27 <= bytes.count else { return nil }
            let segmentCount = Int(bytes[offset + 26])
            guard offset + 27 + segmentCount <= bytes.count else { return nil }
            let segments = Array(bytes[(offset + 27)..<(offset + 27 + segmentCount)])
            func u64LE(_ at: Int) -> UInt64 {
                (0..<8).reduce(UInt64(0)) { $0 | UInt64(bytes[at + $1]) << UInt64($1 * 8) }
            }
            let page = Page(headerType: bytes[offset + 5], granule: u64LE(offset + 6),
                            serial: UInt32(TagBytes.u32LE(bytes, offset + 14) ?? 0),
                            sequence: UInt32(TagBytes.u32LE(bytes, offset + 18) ?? 0),
                            segments: segments, bodyStart: offset + 27 + segmentCount)
            guard page.end <= bytes.count else { return nil }
            result.append(page)
            offset = page.end
        }
        return result.isEmpty ? nil : result
    }

    /// Packets in order, each with the granule of the page it completes on.
    static func packets(_ bytes: [UInt8], pages: [Page]) -> [(data: [UInt8], granule: UInt64)]? {
        var result: [(data: [UInt8], granule: UInt64)] = []
        var current: [UInt8] = []
        for page in pages {
            var offset = page.bodyStart
            for segment in page.segments {
                let length = Int(segment)
                current.append(contentsOf: bytes[offset..<(offset + length)])
                offset += length
                if length < 255 {
                    result.append((current, page.granule))
                    current = []
                }
            }
        }
        return current.isEmpty ? result : nil
    }

    static func read(_ bytes: [UInt8]) -> EmbeddedAudioMetadata {
        guard let pages = pages(bytes), let packets = packets(bytes, pages: pages),
              packets.count >= 2 else { return EmbeddedAudioMetadata() }
        let comment: [UInt8]?
        if packets[0].data.starts(with: [UInt8]("\u{01}vorbis".utf8)),
           packets[1].data.starts(with: [UInt8]("\u{03}vorbis".utf8)) {
            comment = Array(packets[1].data.dropFirst(7))
        } else if packets[0].data.starts(with: [UInt8]("OpusHead".utf8)),
                  packets[1].data.starts(with: [UInt8]("OpusTags".utf8)) {
            comment = Array(packets[1].data.dropFirst(8))
        } else {
            comment = nil
        }
        guard let comment, let block = VorbisComment.parse(comment) else { return EmbeddedAudioMetadata() }
        return VorbisComment.metadata(entries: block.entries)
    }

    private static let crcTable: [UInt32] = (0..<256).map { value in
        var crc = UInt32(value) << 24
        for _ in 0..<8 {
            crc = crc & 0x8000_0000 != 0 ? (crc << 1) ^ 0x04C1_1DB7 : crc << 1
        }
        return crc
    }

    static func crc(_ bytes: [UInt8]) -> UInt32 {
        var crc: UInt32 = 0
        for byte in bytes {
            crc = (crc << 8) ^ crcTable[Int(((crc >> 24) ^ UInt32(byte)) & 0xFF)]
        }
        return crc
    }
}

/// WAV RIFF chunks: an `id3` chunk when present, `LIST INFO` otherwise.
enum WAVTags {
    struct Chunk {
        let id: String
        let bodyStart: Int
        let length: Int
        var end: Int { bodyStart + length + (length % 2) }
    }

    static func chunks(_ bytes: [UInt8]) -> [Chunk]? {
        guard TagBytes.ascii(bytes, 0, 4) == "RIFF",
              TagBytes.ascii(bytes, 8, 4) == "WAVE" else { return nil }
        var result: [Chunk] = []
        var offset = 12
        while offset + 8 <= bytes.count {
            guard let id = TagBytes.ascii(bytes, offset, 4),
                  let length = TagBytes.u32LE(bytes, offset + 4),
                  offset + 8 + length <= bytes.count else { return nil }
            result.append(Chunk(id: id, bodyStart: offset + 8, length: length))
            offset += 8 + length + (length % 2)
        }
        return result
    }

    static func read(_ bytes: [UInt8]) -> EmbeddedAudioMetadata {
        guard let chunks = chunks(bytes) else { return EmbeddedAudioMetadata() }
        var result = EmbeddedAudioMetadata()
        for chunk in chunks {
            let body = Array(bytes[chunk.bodyStart..<(chunk.bodyStart + chunk.length)])
            if chunk.id.lowercased() == "id3 ", let tag = ID3Tag.parse(body) {
                result = tag.metadata.fillingGaps(from: result)
            } else if chunk.id == "LIST", TagBytes.ascii(body, 0, 4) == "INFO" {
                var offset = 4
                while offset + 8 <= body.count,
                      let id = TagBytes.ascii(body, offset, 4),
                      let length = TagBytes.u32LE(body, offset + 4),
                      offset + 8 + length <= body.count {
                    let raw = Array(body[(offset + 8)..<(offset + 8 + length)]).prefix { $0 != 0 }
                    let value = TagBytes.cleaned(String(bytes: raw, encoding: .utf8)
                                                     ?? String(bytes: raw, encoding: .isoLatin1))
                    switch id {
                    case "INAM": result.title = result.title ?? value
                    case "IART": result.artist = result.artist ?? value
                    case "IPRD": result.album = result.album ?? value
                    case "IGNR": result.genre = result.genre ?? value
                    case "ICMT": result.comment = result.comment ?? value
                    case "ITRK": result.trackNumber = result.trackNumber ?? TagBytes.numberPair(value).0
                    case "ICRD", "IYER": result.year = result.year ?? TagBytes.year(value)
                    default: break
                    }
                    offset += 8 + length + (length % 2)
                }
            }
        }
        return result
    }
}
