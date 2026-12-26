import Foundation
import Testing
@testable import CodaCore

@Suite struct LyricsCoverDomainTests {
    private func track() throws -> Track {
        try JSONDecoder().decode(Track.self, from: Data(
            #"{"id":1,"name":"晴天","ar":[{"id":2,"name":"周杰伦"}],"al":{"id":3,"name":"叶惠美"},"dt":269000}"#.utf8))
    }

    // MARK: - Embedded lyrics

    private func id3(frame: String, body: [UInt8]) -> Data {
        var frameBytes = Array(frame.utf8)
        let size = body.count
        frameBytes += [UInt8(size >> 24 & 0xFF), UInt8(size >> 16 & 0xFF),
                       UInt8(size >> 8 & 0xFF), UInt8(size & 0xFF), 0, 0]
        frameBytes += body
        let tagSize = frameBytes.count
        var header = Array("ID3".utf8) + [3, 0, 0]
        header += [UInt8(tagSize >> 21 & 0x7F), UInt8(tagSize >> 14 & 0x7F),
                   UInt8(tagSize >> 7 & 0x7F), UInt8(tagSize & 0x7F)]
        return Data(header + frameBytes)
    }

    @Test func readsSyncedUSLTAndSYLT() {
        let lrc = "[00:01.00]第一句\n[00:05.00]第二句"
        let uslt = id3(frame: "USLT", body: [3] + Array("eng".utf8) + [0] + Array(lrc.utf8))
        #expect(EmbeddedLyrics.parse(uslt) == lrc)

        var syltBody: [UInt8] = [3] + Array("eng".utf8) + [2, 1, 0]
        syltBody += Array("第一句".utf8) + [0, 0, 0, 0x03, 0xE8]
        syltBody += Array("第二句".utf8) + [0, 0, 0, 0x13, 0x88]
        #expect(EmbeddedLyrics.parse(id3(frame: "SYLT", body: syltBody))
            == "[00:01.000]第一句\n[00:05.000]第二句")
    }

    @Test func readsFLACAndMP4Lyrics() {
        let lrc = "[00:01.00]第一句\n[00:05.00]第二句"
        let entry = Array("LYRICS=\(lrc)".utf8)
        var comment: [UInt8] = [0, 0, 0, 0, 1, 0, 0, 0]
        comment += [UInt8(entry.count & 0xFF), 0, 0, 0] + entry
        var flac = Array("fLaC".utf8) + [0x84, 0, 0, UInt8(comment.count)] + comment
        flac += [0x81, 0, 0, 0]
        #expect(EmbeddedLyrics.parse(Data(flac)) == lrc)

        func atom(_ type: [UInt8], _ body: [UInt8]) -> [UInt8] {
            let size = body.count + 8
            return [UInt8(size >> 24 & 0xFF), UInt8(size >> 16 & 0xFF),
                    UInt8(size >> 8 & 0xFF), UInt8(size & 0xFF)] + type + body
        }
        let data = atom(Array("data".utf8), [0, 0, 0, 1, 0, 0, 0, 0] + Array(lrc.utf8))
        let lyr = atom([0xA9] + Array("lyr".utf8), data)
        let ilst = atom(Array("ilst".utf8), lyr)
        let meta = atom(Array("meta".utf8), [0, 0, 0, 0] + ilst)
        let udta = atom(Array("udta".utf8), meta)
        let moov = atom(Array("moov".utf8), udta)
        #expect(EmbeddedLyrics.parse(Data(moov)) == lrc)
    }

    @Test func enhancedLRCBecomesWordTiming() throws {
        let enhanced = "[00:01.00]<00:01.00>第一<00:02.00>句\n[00:05.00]<00:05.00>第二<00:06.00>句"
        let response = try #require(EmbeddedLyrics.response(from: enhanced))
        let lyrics = LyricsParser.parse(response)
        #expect(lyrics.lines.map(\.text) == ["第一句", "第二句"])
        #expect(lyrics.lines[0].words?.map(\.start) == [1, 2])
        #expect(lyrics.lines[0].words?.map(\.duration) == [1, 2.5])

        // The separated word/translation tags combine with the main text.
        let found = EmbeddedLyrics.Found(
            text: "[00:01.00]第一句\n[00:05.00]第二句", wordText: enhanced,
            translation: "[00:01.00]First line\n[00:05.00]Second line",
            romaji: nil, userEdited: false)
        let combined = LyricsParser.parse(try #require(EmbeddedLyrics.response(from: found)))
        #expect(combined.lines[0].words?.count == 2)
        #expect(combined.lines.map(\.translation) == ["First line", "Second line"])
    }

    @Test func plainEmbeddedTextIsNotUsableSyncedLyrics() throws {
        let response = try #require(EmbeddedLyrics.response(from: "第一句\n第二句"))
        #expect(LyricsMatching.qualityScore(response, duration: 269, track: try track()) == nil)
    }

    @Test func automaticComparesEmbeddedAndUserEditWins() throws {
        let track = try track()
        let lineOnly = try AlternativeLyricsAPI.response(lrc: "[00:01.00]第一句\n[00:05.00]第二句")
        let wordTimed = try AlternativeLyricsAPI.response(
            lrc: "[00:01.00]第一句\n[00:05.00]第二句",
            yrc: "[1000,2000](1000,1000,0)第一(2000,1000,0)句\n[5000,2000](5000,1000,0)第二(6000,1000,0)句")
        func candidate(_ source: LyricsSource, _ response: LyricResponse,
                       userEdited: Bool = false) -> LyricsCandidate {
            LyricsCandidate(source: source, id: source.rawValue, title: track.name,
                            artists: ["周杰伦"], album: "叶惠美", duration: 269,
                            response: response, matchedByID: true, userEdited: userEdited)
        }
        // Unedited embedded lyrics are compared by quality: word timing wins.
        let compared = LyricsMatching.best(
            [candidate(.embedded, lineOnly), candidate(.netease, wordTimed)], for: track)
        #expect(compared?.source == .netease)
        // The listener's edit is not a quality contest.
        let edited = LyricsMatching.best(
            [candidate(.embedded, lineOnly, userEdited: true), candidate(.netease, wordTimed)],
            for: track)
        #expect(edited?.source == .embedded)
        #expect(edited?.userEdited == true)
    }

    @Test func embeddedChangedAfterDownloadCountsAsUserEdit() throws {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("coda-embedded-\(UUID().uuidString).mp3")
        try Data([0]).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let kept = try AlternativeLyricsAPI.response(lrc: "[00:01.00]原句")
        let stored = OfflineLyrics(
            requested: .automatic,
            selection: LyricsSelection(source: .netease, response: kept),
            checks: [:], savedAt: Date(timeIntervalSinceNow: -3600))
        #expect(EmbeddedLyrics.isUserEdit("[00:01.00]改过的句子", file: file, stored: stored))
        #expect(!EmbeddedLyrics.isUserEdit("[00:01.00]原句", file: file, stored: stored))
        #expect(!EmbeddedLyrics.isUserEdit("[00:01.00]改过的句子", file: file, stored: nil))
    }

    // MARK: - Duet sides

    @Test func duetLabelsTakeSidesFirstAndChorusLeft() throws {
        let response = try AlternativeLyricsAPI.response(lrc: """
            [00:01.00]男：第一句
            [00:05.00]女：第二句
            [00:09.00]合：一起唱
            [00:13.00]男：又一句
            """)
        let lyrics = LyricsParser.parse(response)
        #expect(lyrics.hasDuetAgents)
        #expect(lyrics.lines.map(\.text) == ["第一句", "第二句", "一起唱", "又一句"])
        #expect(lyrics.lines.map { $0.agent?.alignment } == [.normal, .flipped, .normal, .normal])
        #expect(lyrics.lines.map { $0.agent?.kind } == [.person, .person, .group, .person])
    }

    @Test func unannotatedAndSingleSingerLyricsTakeNoSides() throws {
        let plain = LyricsParser.parse(try AlternativeLyricsAPI.response(
            lrc: "[00:01.00]第一句\n[00:05.00]第二句"))
        #expect(!plain.hasDuetAgents)
        #expect(plain.lines.allSatisfy { $0.agent == nil })

        let single = LyricsParser.parse(try AlternativeLyricsAPI.response(
            lrc: "[00:01.00]男：第一句\n[00:05.00]男：第二句"))
        #expect(!single.hasDuetAgents)
    }

    // MARK: - Interlude dots

    @Test func introAndInterludeDotsLightInTurn() {
        let lines = [
            LyricLine(id: 0, time: 10, text: "第一句",
                      words: [LyricWord(text: "第一句", start: 10, duration: 2)]),
            LyricLine(id: 1, time: 20, text: "第二句",
                      words: [LyricWord(text: "第二句", start: 20, duration: 2)]),
            LyricLine(id: 2, time: 24, text: "第三句"),
        ]
        let gaps = LyricInterludes.gaps(lines: lines, timeline: nil)
        #expect(gaps[0]?.end == 10)
        #expect(gaps[1]?.start == 12)
        #expect(gaps[1]?.end == 20)
        #expect(gaps[2] == nil)

        let interlude = gaps[1]!
        #expect(interlude.dotFill(0, at: 12) == 0)
        #expect(abs(interlude.dotFill(0, at: 12 + 8.0 / 3) - 1) < 0.001)
        #expect(interlude.dotFill(1, at: 12 + 8.0 / 3) == 0)
        #expect(interlude.dotFill(2, at: 20) == 1)
    }

    @Test func lineTimedGapsEarnNoDots() {
        let lines = [
            LyricLine(id: 0, time: 1, text: "第一句"),
            LyricLine(id: 1, time: 30, text: "第二句"),
        ]
        #expect(LyricInterludes.gaps(lines: lines, timeline: nil).isEmpty)
    }

    // MARK: - Glow and motion cover

    @MainActor @Test func glowRoomScalesWithFontSize() {
        #expect(KaraokeGlyphRenderer.glowInset(for: 48) > KaraokeGlyphRenderer.glowInset(for: 24))
        #expect(KaraokeGlyphRenderer.glowInset(for: 36) >= 24)
    }

    @MainActor @Test func motionCoverNetworkAndAlbumLookup() throws {
        #expect(!MotionCoverNetwork.wifiOnly.allowsMetered)
        #expect(MotionCoverNetwork.anyNetwork.allowsMetered)
        let byTrack = MotionCoverLookup(track: try track())
        let byAlbum = MotionCoverLookup(album: "叶惠美", artist: "周杰伦")
        #expect(MotionCoverStore.albumKey(byTrack) == MotionCoverStore.albumKey(byAlbum))
    }
}
