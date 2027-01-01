import Foundation

extension AudioFileMetadata {
    /// The file's bytes with `metadata` embedded. Fields left nil keep
    /// whatever tag the file already had; unknown frames, comment entries
    /// and ilst items survive. The audio payload is copied byte for byte.
    static func embed(_ metadata: EmbeddedAudioMetadata, in data: Data,
                      format: OfflineAudioFormat) throws -> Data {
        let metadata = metadata.fillingGaps(from: read(data: data, format: format))
        let bytes = [UInt8](data)
        switch format {
        case .mp3, .aac:
            return try embedID3(metadata, in: bytes, stripV1: format == .mp3)
        case .flac:
            return try embedFLAC(metadata, in: bytes)
        case .m4a:
            return try embedMP4(metadata, in: bytes)
        case .ogg:
            return try embedOgg(metadata, in: bytes)
        case .wav:
            return try embedWAV(metadata, in: bytes)
        }
    }

    // MARK: ID3 (MP3, ADTS AAC)

    private static func embedID3(_ metadata: EmbeddedAudioMetadata, in bytes: [UInt8],
                                 stripV1: Bool) throws -> Data {
        var payload = bytes
        var preserved: [ID3Tag.Frame] = []
        if let tag = ID3Tag.parse(bytes) {
            preserved = tag.frames.filter { frame in
                if ID3Tag.managedIDs.contains(frame.id) { return false }
                if frame.id == "TXXX", let pair = ID3Tag.describedPair(frame.body),
                   ID3Tag.managedDescriptions.contains(pair.description.lowercased()) { return false }
                return true
            }
            payload = Array(bytes.dropFirst(min(tag.totalLength, bytes.count)))
        }
        if stripV1, payload.count >= 128,
           TagBytes.ascii(payload, payload.count - 128, 3) == "TAG" {
            payload = Array(payload.dropLast(128))
        }
        guard !payload.isEmpty else { throw Failure.malformedContainer }
        return id3Tag(metadata, preserved: preserved) + Data(payload)
    }

    /// A v2.4 tag: UTF-8 text frames, USLT lyrics, SYLT word timing plus
    /// TXXX fields for romaji/word/translation, APIC cover, then padding
    /// so other taggers can edit in place.
    static func id3Tag(_ metadata: EmbeddedAudioMetadata, preserved: [ID3Tag.Frame] = []) -> Data {
        var frames = Data()
        func frame(_ id: String, _ body: Data) {
            frames.append(Data(id.utf8))
            TagBytes.appendSynchsafe(body.count, to: &frames)
            TagBytes.appendU16BE(0, to: &frames)
            frames.append(body)
        }
        func text(_ id: String, _ value: String?) {
            guard let value, !value.isEmpty else { return }
            frame(id, Data([3]) + Data(value.utf8))
        }
        func described(_ id: String, description: String, value: String?, language: Bool) {
            guard let value, !value.isEmpty else { return }
            var body = Data([3])
            if language { body.append(Data("eng".utf8)) }
            body.append(Data(description.utf8)); body.append(0)
            body.append(Data(value.utf8))
            frame(id, body)
        }
        text("TIT2", metadata.title)
        text("TPE1", metadata.artist)
        text("TPE2", metadata.albumArtist)
        text("TALB", metadata.album)
        text("TCON", metadata.genre)
        text("TCOM", metadata.composer)
        text("TEXT", metadata.lyricist)
        text("TSRC", metadata.isrc)
        text("TDRC", metadata.year.map(String.init))
        text("TRCK", metadata.trackNumber.map { number in
            metadata.trackTotal.map { "\(number)/\($0)" } ?? String(number)
        })
        text("TPOS", metadata.discNumber.map { number in
            metadata.discTotal.map { "\(number)/\($0)" } ?? String(number)
        })
        described("USLT", description: "", value: metadata.lyrics, language: true)
        described("COMM", description: "", value: metadata.comment, language: true)
        described("TXXX", description: "ROMAJI LYRICS", value: metadata.romajiLyrics, language: false)
        described("TXXX", description: "WORD LYRICS", value: metadata.wordLyrics, language: false)
        described("TXXX", description: "TRANSLATED LYRICS", value: metadata.translatedLyrics, language: false)
        if let wordLyrics = metadata.wordLyrics {
            let syllables = EnhancedLyrics.syllables(wordLyrics)
            if !syllables.isEmpty {
                var body = Data([3])
                body.append(Data("eng".utf8))
                body.append(2) // timestamps in milliseconds
                body.append(1) // content type: lyrics
                body.append(0) // empty description
                for syllable in syllables {
                    body.append(Data(syllable.text.utf8)); body.append(0)
                    // A stamp past a day (or not finite at all) must not
                    // trap the Int conversion; clamp into SYLT's range.
                    let seconds = syllable.time.isFinite
                        ? min(max(syllable.time, 0), 86_400) : 0
                    TagBytes.appendU32BE(Int((seconds * 1000).rounded()), to: &body)
                }
                frame("SYLT", body)
            }
        }
        if let artwork = metadata.artwork {
            var body = Data([3])
            body.append(Data((metadata.artworkMimeType
                                ?? EmbeddedAudioMetadata.artworkMimeType(for: artwork)).utf8))
            body.append(0)
            body.append(3) // front cover
            body.append(0) // empty description
            body.append(artwork)
            frame("APIC", body)
        }
        for kept in preserved where kept.id.count == 4 {
            frame(kept.id, Data(kept.body))
        }
        frames.append(Data(count: 2048))
        var tag = Data("ID3".utf8)
        tag.append(contentsOf: [4, 0, 0])
        TagBytes.appendSynchsafe(frames.count, to: &tag)
        tag.append(frames)
        return tag
    }

    // MARK: FLAC

    private static func embedFLAC(_ metadata: EmbeddedAudioMetadata, in bytes: [UInt8]) throws -> Data {
        guard let flac = VorbisComment.flacBlocks(bytes) else { throw Failure.malformedContainer }
        var vendor = "Coda"
        var keptEntries: [(String, String)] = []
        var keptPicture: [UInt8]?
        var otherBlocks: [(type: Int, body: [UInt8])] = []
        for block in flac.blocks.dropFirst() {
            switch block.type {
            case 4:
                if let comment = VorbisComment.parse(block.body) {
                    vendor = comment.vendor
                    keptEntries = comment.entries.filter {
                        !VorbisComment.managedKeys.contains($0.key.uppercased())
                    }
                }
            case 6:
                if metadata.artwork == nil { keptPicture = block.body }
            case 1:
                break // padding is rewritten below
            default:
                otherBlocks.append(block)
            }
        }
        let comment = VorbisComment.Block(
            vendor: vendor,
            entries: VorbisComment.entries(for: metadata, includePicture: false) + keptEntries)
        var blocks: [(type: Int, body: Data)] = [(0, Data(flac.blocks[0].body)),
                                                 (4, VorbisComment.serialize(comment))]
        if let artwork = metadata.artwork {
            blocks.append((6, FLACPicture.serialize(
                mimeType: metadata.artworkMimeType ?? EmbeddedAudioMetadata.artworkMimeType(for: artwork),
                data: artwork)))
        } else if let keptPicture {
            blocks.append((6, Data(keptPicture)))
        }
        blocks.append(contentsOf: otherBlocks.map { ($0.type, Data($0.body)) })
        blocks.append((1, Data(count: 4096)))
        var result = Data("fLaC".utf8)
        for (index, block) in blocks.enumerated() {
            result.append(UInt8(block.type) | (index == blocks.count - 1 ? 0x80 : 0))
            TagBytes.appendU24BE(block.body.count, to: &result)
            result.append(block.body)
        }
        result.append(Data(bytes[flac.audioStart...]))
        return result
    }

    // MARK: MP4 / M4A

    private static func embedMP4(_ metadata: EmbeddedAudioMetadata, in bytes: [UInt8]) throws -> Data {
        guard let top = MP4Tags.boxes(bytes, from: 0, to: bytes.count),
              let moovIndex = top.firstIndex(where: { $0.type == "moov" }) else {
            throw Failure.malformedContainer
        }
        let moov = top[moovIndex]
        guard moov.headerLength == 8 else { throw Failure.unsupportedContainer }
        let moovChildren = try mp4Children(bytes, moov)
        let udtaIndex = moovChildren.firstIndex { $0.type == "udta" }
        var udtaChildren: [MP4Tags.Box] = []
        if let udtaIndex { udtaChildren = try mp4Children(bytes, moovChildren[udtaIndex]) }
        let metaIndex = udtaChildren.firstIndex { $0.type == "meta" }
        var metaChildren: [MP4Tags.Box] = []
        if let metaIndex {
            guard let children = MP4Tags.boxes(bytes, from: udtaChildren[metaIndex].bodyStart + 4,
                                               to: udtaChildren[metaIndex].end) else {
                throw Failure.malformedContainer
            }
            metaChildren = children
        }
        let ilstIndex = metaChildren.firstIndex { $0.type == "ilst" }
        var keptItems: [Data] = []
        if let ilstIndex {
            guard let items = MP4Tags.boxes(bytes, from: metaChildren[ilstIndex].bodyStart,
                                            to: metaChildren[ilstIndex].end) else {
                throw Failure.malformedContainer
            }
            keptItems = items.filter { item in
                if mp4ManagedTypes.contains(item.type) { return false }
                if item.type == "----", let name = MP4Tags.freeformName(bytes, item),
                   ID3Tag.managedDescriptions.contains(name.lowercased()) { return false }
                return true
            }.map { Data(bytes[$0.start..<$0.end]) }
        }

        let ilst = mp4Box("ilst", body: mp4Items(metadata) + keptItems.reduce(Data(), +))
        var metaBody = Data(count: 4) // full-box version/flags
        var wroteIlst = false
        var wroteHdlr = false
        for child in metaChildren {
            if child.type == "ilst" {
                metaBody.append(ilst); wroteIlst = true
            } else {
                if child.type == "hdlr" { wroteHdlr = true }
                metaBody.append(Data(bytes[child.start..<child.end]))
            }
        }
        if !wroteHdlr {
            var hdlr = Data(count: 4)
            TagBytes.appendU32BE(0, to: &hdlr)
            hdlr.append(Data("mdir".utf8))
            hdlr.append(Data(count: 12))
            hdlr.append(0)
            metaBody.append(mp4Box("hdlr", body: hdlr))
        }
        if !wroteIlst { metaBody.append(ilst) }
        let meta = mp4Box("meta", body: metaBody)

        var udtaBody = Data()
        var wroteMeta = false
        for child in udtaChildren {
            if child.type == "meta" { udtaBody.append(meta); wroteMeta = true }
            else { udtaBody.append(Data(bytes[child.start..<child.end])) }
        }
        if !wroteMeta { udtaBody.append(meta) }
        let udta = mp4Box("udta", body: udtaBody)

        var moovBody = Data()
        var wroteUdta = false
        for child in moovChildren {
            if child.type == "udta" { moovBody.append(udta); wroteUdta = true }
            else { moovBody.append(Data(bytes[child.start..<child.end])) }
        }
        if !wroteUdta { moovBody.append(udta) }
        var newMoov = mp4Box("moov", body: moovBody)

        // Chunk offsets are absolute; when moov sits before mdat and grew,
        // every stco/co64 entry moves by the same delta.
        let delta = newMoov.count - moov.length
        let mdatAfterMoov = top.contains { $0.type == "mdat" && $0.start > moov.start }
        if delta != 0, mdatAfterMoov {
            var moovBytes = [UInt8](newMoov)
            adjustChunkOffsets(&moovBytes, delta: delta)
            newMoov = Data(moovBytes)
        }
        var result = Data()
        for (index, box) in top.enumerated() {
            result.append(index == moovIndex ? newMoov : Data(bytes[box.start..<box.end]))
        }
        if top.last?.end != bytes.count {
            result.append(Data(bytes[(top.last?.end ?? 0)...]))
        }
        return result
    }

    private static let mp4ManagedTypes: Set<String> = [
        "\u{00A9}nam", "\u{00A9}ART", "aART", "\u{00A9}alb", "\u{00A9}gen",
        "\u{00A9}wrt", "\u{00A9}day", "\u{00A9}lyr", "\u{00A9}cmt",
        "trkn", "disk", "covr",
    ]

    private static func mp4Children(_ bytes: [UInt8], _ box: MP4Tags.Box) throws -> [MP4Tags.Box] {
        guard let children = MP4Tags.boxes(bytes, from: box.bodyStart, to: box.end) else {
            throw Failure.malformedContainer
        }
        return children
    }

    private static func mp4Box(_ type: String, body: Data) -> Data {
        var box = Data()
        TagBytes.appendU32BE(body.count + 8, to: &box)
        // Box types are four bytes; © is one byte in Latin-1, two in UTF-8.
        box.append(type.data(using: .isoLatin1) ?? Data(type.utf8))
        box.append(body)
        return box
    }

    private static func mp4Data(type: Int, payload: Data) -> Data {
        var body = Data()
        TagBytes.appendU32BE(type, to: &body)
        TagBytes.appendU32BE(0, to: &body) // locale
        body.append(payload)
        return mp4Box("data", body: body)
    }

    private static func mp4Items(_ metadata: EmbeddedAudioMetadata) -> Data {
        var items = Data()
        func text(_ type: String, _ value: String?) {
            guard let value, !value.isEmpty else { return }
            items.append(mp4Box(type, body: mp4Data(type: 1, payload: Data(value.utf8))))
        }
        func freeform(_ name: String, _ value: String?) {
            guard let value, !value.isEmpty else { return }
            var body = Data()
            body.append(mp4Box("mean", body: Data(count: 4) + Data("com.apple.iTunes".utf8)))
            body.append(mp4Box("name", body: Data(count: 4) + Data(name.utf8)))
            body.append(mp4Data(type: 1, payload: Data(value.utf8)))
            items.append(mp4Box("----", body: body))
        }
        func pair(_ type: String, _ number: Int?, _ total: Int?) {
            guard let number else { return }
            var payload = Data(count: 2)
            TagBytes.appendU16BE(number, to: &payload)
            TagBytes.appendU16BE(total ?? 0, to: &payload)
            payload.append(Data(count: 2))
            items.append(mp4Box(type, body: mp4Data(type: 0, payload: payload)))
        }
        text("\u{00A9}nam", metadata.title)
        text("\u{00A9}ART", metadata.artist)
        text("aART", metadata.albumArtist)
        text("\u{00A9}alb", metadata.album)
        text("\u{00A9}gen", metadata.genre)
        text("\u{00A9}wrt", metadata.composer)
        text("\u{00A9}day", metadata.year.map(String.init))
        text("\u{00A9}lyr", metadata.lyrics)
        text("\u{00A9}cmt", metadata.comment)
        pair("trkn", metadata.trackNumber, metadata.trackTotal)
        pair("disk", metadata.discNumber, metadata.discTotal)
        freeform("ISRC", metadata.isrc)
        freeform("LYRICIST", metadata.lyricist)
        freeform("ROMAJI LYRICS", metadata.romajiLyrics)
        freeform("WORD LYRICS", metadata.wordLyrics)
        freeform("TRANSLATED LYRICS", metadata.translatedLyrics)
        if let artwork = metadata.artwork {
            let mime = metadata.artworkMimeType ?? EmbeddedAudioMetadata.artworkMimeType(for: artwork)
            items.append(mp4Box("covr", body: mp4Data(type: mime == "image/png" ? 14 : 13,
                                                      payload: artwork)))
        }
        return items
    }

    /// Walks a rebuilt moov adjusting stco/co64 entries in place; the box
    /// layout does not change, only the offset values inside it.
    private static func adjustChunkOffsets(_ bytes: inout [UInt8], delta: Int) {
        func walk(from start: Int, to end: Int, depth: Int = 0) {
            // A crafted moov nesting containers without end must not
            // recurse until the stack gives out.
            guard depth <= 64,
                  let boxes = MP4Tags.boxes(bytes, from: start, to: end) else { return }
            for box in boxes {
                if box.type == "stco" || box.type == "co64" {
                    guard let declared = TagBytes.u32BE(bytes, box.bodyStart + 4) else { continue }
                    let entrySize = box.type == "stco" ? 4 : 8
                    // The declared entry count is untrusted: never read or
                    // write past the end of this box.
                    let fits = max(0, (box.end - (box.bodyStart + 8)) / entrySize)
                    let count = min(declared, fits)
                    for index in 0..<count {
                        let at = box.bodyStart + 8 + index * entrySize
                        if entrySize == 4, let value = TagBytes.u32BE(bytes, at) {
                            let adjusted = value + delta
                            for shift in 0..<4 {
                                bytes[at + shift] = UInt8((adjusted >> (24 - shift * 8)) & 0xFF)
                            }
                        } else if entrySize == 8, let high = TagBytes.u32BE(bytes, at),
                                  let low = TagBytes.u32BE(bytes, at + 4) {
                            var value = (Int64(high) << 32 | Int64(low)) + Int64(delta)
                            for shift in 0..<8 {
                                bytes[at + 7 - shift] = UInt8(value & 0xFF)
                                value >>= 8
                            }
                        }
                    }
                } else if ["moov", "trak", "mdia", "minf", "stbl", "edts", "dinf"].contains(box.type) {
                    walk(from: box.bodyStart, to: box.end, depth: depth + 1)
                }
            }
        }
        walk(from: 0, to: bytes.count)
    }

    // MARK: Ogg (Vorbis / Opus)

    private static func embedOgg(_ metadata: EmbeddedAudioMetadata, in bytes: [UInt8]) throws -> Data {
        guard let pages = OggTags.pages(bytes), let packets = OggTags.packets(bytes, pages: pages),
              packets.count >= 2, Set(pages.map(\.serial)).count == 1 else {
            throw Failure.malformedContainer
        }
        let isVorbis = packets[0].data.starts(with: [UInt8]("\u{01}vorbis".utf8))
            && packets[1].data.starts(with: [UInt8]("\u{03}vorbis".utf8))
        let isOpus = packets[0].data.starts(with: [UInt8]("OpusHead".utf8))
            && packets[1].data.starts(with: [UInt8]("OpusTags".utf8))
        guard isVorbis || isOpus else { throw Failure.unsupportedContainer }
        let prefixLength = isVorbis ? 7 : 8
        guard let existing = VorbisComment.parse(Array(packets[1].data.dropFirst(prefixLength))) else {
            throw Failure.malformedContainer
        }
        let kept = existing.entries.filter { !VorbisComment.managedKeys.contains($0.key.uppercased()) }
        var entries = VorbisComment.entries(for: metadata, includePicture: true) + kept
        if metadata.artwork == nil,
           let picture = existing.entries.first(where: { $0.key.uppercased() == "METADATA_BLOCK_PICTURE" }) {
            entries.append(picture)
        }
        let comment = VorbisComment.serialize(
            VorbisComment.Block(vendor: existing.vendor, entries: entries))
        var newPackets = packets
        newPackets[1] = (data: Array(packets[1].data.prefix(prefixLength)) + [UInt8](comment),
                         granule: packets[1].granule)
        return oggPages(packets: newPackets, serial: pages[0].serial)
    }

    /// Repaginates every packet, preserving each packet's end granule; a
    /// page's granule is that of the last packet completing on it, or -1
    /// when none does, as the container requires.
    private static func oggPages(packets: [(data: [UInt8], granule: UInt64)], serial: UInt32) -> Data {
        var result = Data()
        var sequence: UInt32 = 0
        var packetIndex = 0
        var segmentOffset = 0 // bytes of the current packet already paged
        while packetIndex < packets.count {
            var segments: [UInt8] = []
            var body = Data()
            var granule: UInt64 = UInt64.max
            let continued = segmentOffset > 0
            while segments.count < 255, packetIndex < packets.count {
                let packet = packets[packetIndex]
                let remaining = packet.data.count - segmentOffset
                let take = min(remaining, 255)
                segments.append(UInt8(take))
                body.append(Data(packet.data[segmentOffset..<(segmentOffset + take)]))
                segmentOffset += take
                if take < 255 {
                    granule = packet.granule
                    packetIndex += 1
                    segmentOffset = 0
                    // The identification header must end its page.
                    if packetIndex == 1 { break }
                } else if segmentOffset == packet.data.count {
                    // A packet ending exactly on a segment boundary needs a
                    // zero-length segment to terminate it, on the next page
                    // if this one is full.
                    if segments.count < 255 {
                        segments.append(0)
                        granule = packet.granule
                        packetIndex += 1
                        segmentOffset = 0
                        if packetIndex == 1 { break }
                    } else {
                        break
                    }
                }
            }
            let isFirst = sequence == 0
            let isLast = packetIndex >= packets.count
            var page = Data("OggS".utf8)
            page.append(0) // stream structure version
            page.append((continued ? 1 : 0) | (isFirst ? 2 : 0) | (isLast ? 4 : 0))
            for shift in 0..<8 { page.append(UInt8((granule >> UInt64(shift * 8)) & 0xFF)) }
            TagBytes.appendU32LE(Int(serial), to: &page)
            TagBytes.appendU32LE(Int(sequence), to: &page)
            TagBytes.appendU32LE(0, to: &page) // CRC placeholder
            page.append(UInt8(segments.count))
            page.append(Data(segments))
            page.append(body)
            let crc = OggTags.crc([UInt8](page))
            for shift in 0..<4 {
                page[22 + shift] = UInt8((crc >> UInt32(shift * 8)) & 0xFF)
            }
            result.append(page)
            sequence += 1
        }
        return result
    }

    // MARK: WAV

    private static func embedWAV(_ metadata: EmbeddedAudioMetadata, in bytes: [UInt8]) throws -> Data {
        guard let chunks = WAVTags.chunks(bytes) else { throw Failure.malformedContainer }
        var preserved: [ID3Tag.Frame] = []
        for chunk in chunks where chunk.id.lowercased() == "id3 " {
            let body = Array(bytes[chunk.bodyStart..<(chunk.bodyStart + chunk.length)])
            if let tag = ID3Tag.parse(body) {
                preserved = tag.frames.filter { frame in
                    if ID3Tag.managedIDs.contains(frame.id) { return false }
                    if frame.id == "TXXX", let pair = ID3Tag.describedPair(frame.body),
                       ID3Tag.managedDescriptions.contains(pair.description.lowercased()) { return false }
                    return true
                }
            }
        }
        let tag = id3Tag(metadata, preserved: preserved)
        var body = Data("WAVE".utf8)
        var wroteTag = false
        for chunk in chunks {
            let isInfo = chunk.id == "LIST"
                && TagBytes.ascii(bytes, chunk.bodyStart, 4) == "INFO"
            if chunk.id.lowercased() == "id3 " || isInfo { continue }
            if chunk.id == "data", !wroteTag {
                appendWAVChunk("id3 ", tag, to: &body)
                wroteTag = true
            }
            // A final odd-sized chunk may lack its pad byte, leaving
            // chunk.end one past the file; copy only what is there.
            body.append(Data(bytes[(chunk.bodyStart - 8)..<min(chunk.end, bytes.count)]))
        }
        if !wroteTag { appendWAVChunk("id3 ", tag, to: &body) }
        var result = Data("RIFF".utf8)
        TagBytes.appendU32LE(body.count, to: &result)
        result.append(body)
        return result
    }

    private static func appendWAVChunk(_ id: String, _ payload: Data, to data: inout Data) {
        data.append(Data(id.utf8))
        TagBytes.appendU32LE(payload.count, to: &data)
        data.append(payload)
        if payload.count % 2 == 1 { data.append(0) }
    }
}
