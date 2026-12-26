import Foundation
import Testing
@testable import CodaCore

@Suite("Embedded audio metadata")
struct AudioFileMetadataTests {
    private var sample: EmbeddedAudioMetadata {
        var metadata = EmbeddedAudioMetadata()
        metadata.title = "Test Title 歌"
        metadata.artist = "Artist A"
        metadata.albumArtist = "Artist A"
        metadata.album = "Album B"
        metadata.composer = "Composer C"
        metadata.lyricist = "Lyricist D"
        metadata.isrc = "JPXX12345678"
        metadata.year = 2024
        metadata.trackNumber = 3
        metadata.trackTotal = 12
        metadata.discNumber = 1
        metadata.discTotal = 2
        metadata.lyrics = "[00:01.00]hello\n[00:02.00]world"
        metadata.romajiLyrics = "[00:01.00]konnichiwa"
        metadata.wordLyrics = "[00:01.00]<00:01.00>hel<00:01.20>lo\n[00:02.00]<00:02.00>world"
        metadata.translatedLyrics = "[00:01.00]你好"
        metadata.artwork = Data([0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3, 4])
        metadata.artworkMimeType = "image/jpeg"
        return metadata
    }

    private func fixture(_ format: OfflineAudioFormat) throws -> Data {
        let url = Bundle.module.url(forResource: "offline", withExtension: format.rawValue,
                                    subdirectory: "Fixtures")!
        return try Data(contentsOf: url)
    }

    @Test(arguments: [OfflineAudioFormat.mp3, .aac, .flac, .m4a, .wav])
    func embeddingRoundTripsEveryField(format: OfflineAudioFormat) throws {
        let embedded = try AudioFileMetadata.embed(sample, in: fixture(format), format: format)
        let read = AudioFileMetadata.read(data: embedded, format: format)
        #expect(read.title == sample.title)
        #expect(read.artist == sample.artist)
        #expect(read.albumArtist == sample.albumArtist)
        #expect(read.album == sample.album)
        #expect(read.composer == sample.composer)
        #expect(read.lyricist == sample.lyricist)
        #expect(read.isrc == sample.isrc)
        #expect(read.year == sample.year)
        #expect(read.trackNumber == sample.trackNumber)
        #expect(read.trackTotal == sample.trackTotal)
        #expect(read.discNumber == sample.discNumber)
        #expect(read.lyrics == sample.lyrics)
        #expect(read.romajiLyrics == sample.romajiLyrics)
        #expect(read.wordLyrics == sample.wordLyrics)
        #expect(read.translatedLyrics == sample.translatedLyrics)
        #expect(read.artwork == sample.artwork)
    }

    @Test func embeddingKeepsUnknownTagsAndExistingISRC() throws {
        var first = sample
        first.title = "First"
        let tagged = try AudioFileMetadata.embed(first, in: fixture(.mp3), format: .mp3)
        var second = EmbeddedAudioMetadata()
        second.title = "Second"
        let retagged = try AudioFileMetadata.embed(second, in: tagged, format: .mp3)
        let read = AudioFileMetadata.read(data: retagged, format: .mp3)
        #expect(read.title == "Second")
        // A nil field leaves the file's own tag alone.
        #expect(read.isrc == sample.isrc)
        #expect(read.lyrics == sample.lyrics)
    }

    @Test func oggCommentRoundTripsAndPagesStayValid() throws {
        // A synthetic Vorbis stream: identification, comment and setup
        // header packets, then audio packets with granules.
        let identification = [UInt8]("\u{01}vorbis".utf8) + [UInt8](repeating: 0, count: 23)
        let comment = [UInt8]("\u{03}vorbis".utf8)
            + [UInt8](VorbisComment.serialize(.init(vendor: "test", entries: [("TITLE", "Old")])))
        let setup = [UInt8]("\u{05}vorbis".utf8) + [UInt8](repeating: 7, count: 600)
        let audio = [UInt8](repeating: 9, count: 1000)
        let packets: [(data: [UInt8], granule: UInt64)] = [
            (identification, 0), (comment, 0), (setup, 0), (audio, 44100), (audio, 88200),
        ]
        let original = oggData(packets: packets, serial: 42)
        let embedded = try AudioFileMetadata.embed(sample, in: original, format: .ogg)
        let read = AudioFileMetadata.read(data: embedded, format: .ogg)
        #expect(read.title == sample.title)
        #expect(read.isrc == sample.isrc)
        #expect(read.romajiLyrics == sample.romajiLyrics)
        #expect(read.artwork == sample.artwork)
        // Every page's CRC checks out and the audio packets survive whole.
        let bytes = [UInt8](embedded)
        let pages = try #require(OggTags.pages(bytes))
        for page in pages {
            var pageBytes = Array(bytes[(page.bodyStart - 27 - page.segments.count)..<page.end])
            pageBytes[22] = 0; pageBytes[23] = 0; pageBytes[24] = 0; pageBytes[25] = 0
            let stored = TagBytes.u32LE(bytes, page.bodyStart - 5 - page.segments.count)
            #expect(stored == Int(OggTags.crc(pageBytes)))
        }
        let roundTripped = try #require(OggTags.packets(bytes, pages: pages))
        #expect(roundTripped.count == packets.count)
        #expect(roundTripped[3].data == audio)
        #expect(roundTripped[4].granule == 88200)
    }

    private func oggData(packets: [(data: [UInt8], granule: UInt64)], serial: UInt32) -> Data {
        // One packet per page, through the same CRC the writer uses.
        var result = Data()
        for (index, packet) in packets.enumerated() {
            var segments: [UInt8] = []
            var remaining = packet.data.count
            while remaining >= 255 { segments.append(255); remaining -= 255 }
            segments.append(UInt8(remaining))
            var page = Data("OggS".utf8)
            page.append(0)
            page.append(index == 0 ? 2 : (index == packets.count - 1 ? 4 : 0))
            for shift in 0..<8 { page.append(UInt8((packet.granule >> UInt64(shift * 8)) & 0xFF)) }
            TagBytes.appendU32LE(Int(serial), to: &page)
            TagBytes.appendU32LE(index, to: &page)
            TagBytes.appendU32LE(0, to: &page)
            page.append(UInt8(segments.count))
            page.append(Data(segments))
            page.append(Data(packet.data))
            let crc = OggTags.crc([UInt8](page))
            for shift in 0..<4 { page[22 + shift] = UInt8((crc >> UInt32(shift * 8)) & 0xFF) }
            result.append(page)
        }
        return result
    }

    @Test func syltWordTimingReadsBackAsEnhancedLyrics() throws {
        var metadata = EmbeddedAudioMetadata()
        metadata.wordLyrics = "[00:01.00]<00:01.00>hel<00:01.20>lo"
        let embedded = try AudioFileMetadata.embed(metadata, in: fixture(.mp3), format: .mp3)
        // The TXXX copy is preferred, but SYLT alone must also decode.
        let tag = try #require(ID3Tag.parse([UInt8](embedded)))
        let sylt = try #require(tag.frames.first { $0.id == "SYLT" })
        #expect(ID3Tag.syltText(sylt.body) == metadata.wordLyrics)
    }

    @Test func creditsComeFromTheLyricBlock() {
        let credits = DownloadMetadataEmbedding.credits(in: [
            "[00:00.00] 作词 : 梁博\n[00:01.00] 作曲 : 梁博\n[00:05.00]唱一句",
            "{\"t\":0,\"c\":[{\"tx\":\"作词：作者甲\"}]}\n[1000,1000](1000,500,0)词曲：不该读到",
        ])
        #expect(credits.lyricist == "梁博")
        #expect(credits.composer == "梁博")
        let both = DownloadMetadataEmbedding.credits(in: ["[00:00.00]词曲：同一个人\n[00:02.00]歌"])
        #expect(both.lyricist == "同一个人")
        #expect(both.composer == "同一个人")
    }

    @Test func downloadMetadataCarriesRomajiWordTimingAndYear() throws {
        let track = try JSONDecoder().decode(Track.self, from: Data(
            "{\"id\":1,\"name\":\"歌\",\"dt\":3000,\"no\":3,\"cd\":\"1\",\"ar\":[{\"id\":9,\"name\":\"歌手\"}],\"al\":{\"id\":7,\"name\":\"专辑\"}}".utf8))
        let album = try JSONDecoder().decode(AlbumDetail.self, from: Data(
            "{\"id\":7,\"name\":\"专辑\",\"publishTime\":1717200000000,\"size\":12}".utf8))
        let lyrics = LyricResponse(
            lrc: .init(lyric: "[00:00.00]作词：甲\n[00:01.00]你好世界"),
            tlyric: .init(lyric: "[00:01.00]hello world"),
            romalrc: .init(lyric: "[00:01.00]ni hao"),
            yrc: .init(lyric: "[1000,1000](1000,500,0)你好(1500,500,0)世界"),
            ytlrc: nil, yromalrc: nil, lyricUser: nil, transUser: nil,
            nolyric: nil, uncollected: nil)
        var existing = EmbeddedAudioMetadata()
        existing.isrc = "JPXX12345678"
        let built = DownloadMetadataEmbedding.metadata(
            track: track, album: album, lyrics: lyrics,
            artwork: Data([0xFF, 0xD8, 1]), existing: existing)
        #expect(built.title == "歌")
        #expect(built.trackNumber == 3)
        #expect(built.trackTotal == 12)
        #expect(built.discNumber == 1)
        #expect(built.year == 2024)
        #expect(built.lyricist == "甲")
        #expect(built.romajiLyrics == "[00:01.00]ni hao")
        #expect(built.wordLyrics?.contains("<00:01.00>你好") == true)
        #expect(built.wordLyrics?.contains("<00:01.50>世界") == true)
        #expect(built.isrc == "JPXX12345678")
        #expect(built.artwork != nil)
    }
}
