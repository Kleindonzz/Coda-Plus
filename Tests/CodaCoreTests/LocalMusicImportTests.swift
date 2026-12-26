import Foundation
import Testing
@testable import CodaCore

@Suite("Local music import and file recovery")
struct LocalMusicImportTests {
    private func fixtureData(_ format: OfflineAudioFormat = .mp3) throws -> Data {
        let url = Bundle.module.url(forResource: "offline", withExtension: format.rawValue,
                                    subdirectory: "Fixtures")!
        return try Data(contentsOf: url)
    }

    private func makeStore() -> (OfflineStore, URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("coda-local-test-\(UUID())")
        let store = OfflineStore(directory: root.appendingPathComponent("Offline"),
                                 publicDirectory: root.appendingPathComponent("Documents/下载"),
                                 minimumFreeBytes: 0)
        return (store, root)
    }

    @Test func probeReadsEmbeddedTagsCoverAndLyrics() throws {
        var metadata = EmbeddedAudioMetadata()
        metadata.title = "本地歌"
        metadata.artist = "本地歌手"
        metadata.album = "本地专辑"
        metadata.trackNumber = 2
        metadata.lyrics = "[00:01.00]歌词一句"
        metadata.romajiLyrics = "[00:01.00]kashi"
        metadata.wordLyrics = "[00:01.00]<00:01.00>歌<00:01.50>词"
        metadata.artwork = Data([0xFF, 0xD8, 0xFF, 0xE0, 9, 9])
        let tagged = try AudioFileMetadata.embed(metadata, in: fixtureData(), format: .mp3)
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("coda-probe-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("whatever.mp3")
        try tagged.write(to: file)
        let candidate = try LocalMusicImporter.probe(url: file)
        #expect(candidate.track.name == "本地歌")
        #expect(candidate.track.artists.map(\.name) == ["本地歌手"])
        #expect(candidate.track.album.name == "本地专辑")
        #expect(candidate.track.trackNo == 2)
        #expect(candidate.track.id < 0)
        #expect(candidate.track.album.picUrl != nil)
        #expect(candidate.duration > 2 && candidate.duration < 4)
        let response = try #require(LocalMusicImporter.lyricResponse(metadata: candidate.metadata))
        #expect(response.lrc?.lyric == "[00:01.00]歌词一句")
        #expect(response.romalrc?.lyric == "[00:01.00]kashi")
        #expect(response.yrc?.lyric?.contains("(1000,500,0)歌") == true)
        // The same content always names the same local track.
        #expect(try LocalMusicImporter.probe(url: file).track.id == candidate.track.id)
    }

    @Test func untaggedFileFallsBackToItsName() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("coda-probe-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("周杰伦 - 发如雪.mp3")
        try fixtureData().write(to: file)
        let candidate = try LocalMusicImporter.probe(url: file)
        #expect(candidate.track.name == "发如雪")
        #expect(candidate.track.artists.map(\.name) == ["周杰伦"])
    }

    @Test func editedDownloadIsAdoptedNotDeleted() async throws {
        let fixture = try OfflineAudioFixture()
        let (store, root) = makeStore()
        defer { try? FileManager.default.removeItem(at: root) }
        try await store.importFixture(fixture.data, descriptor: fixture.descriptor, name: "Artist - Title")
        try await store.retain(id: fixture.descriptor.identity.id, owner: "download:1")
        let folder = try #require(store.publicDirectory)
        let file = folder.appendingPathComponent("Artist - Title.mp3")
        // The user retags the file in another app: size and checksum change.
        var metadata = EmbeddedAudioMetadata()
        metadata.title = "Retagged"
        metadata.lyrics = "[00:01.00]new lyrics"
        let edited = try AudioFileMetadata.embed(metadata, in: fixture.data, format: .mp3)
        try edited.write(to: file)
        let lease = try #require(try await store.acquire(
            accountScope: "test-account", trackID: 1, preferredQuality: "exhigh"))
        #expect(try Data(contentsOf: lease.url) == edited)
        try await store.release(lease)
        #expect(try await store.record(id: fixture.descriptor.identity.id)?.state == .complete)
        #expect(FileManager.default.fileExists(atPath: file.path))
    }

    @Test func unretainedEditedFileSurvivesCleanup() async throws {
        let fixture = try OfflineAudioFixture()
        let (store, root) = makeStore()
        defer { try? FileManager.default.removeItem(at: root) }
        try await store.importFixture(fixture.data, descriptor: fixture.descriptor, name: "Artist - Title")
        let folder = try #require(store.publicDirectory)
        let file = folder.appendingPathComponent("Artist - Title.mp3")
        var metadata = EmbeddedAudioMetadata()
        metadata.title = "Retagged"
        try AudioFileMetadata.embed(metadata, in: fixture.data, format: .mp3).write(to: file)
        // Adopt the edit, then run the automatic cleanup with no owners.
        _ = try await store.availableRecords(accountScope: "test-account")
        try await store.removeUnretained()
        #expect(FileManager.default.fileExists(atPath: file.path))
        #expect(try await store.record(id: fixture.descriptor.identity.id) != nil)
    }

    @Test func movedAwayAndBackRecovers() async throws {
        let fixture = try OfflineAudioFixture()
        let (store, root) = makeStore()
        defer { try? FileManager.default.removeItem(at: root) }
        try await store.importFixture(fixture.data, descriptor: fixture.descriptor, name: "Artist - Title")
        try await store.retain(id: fixture.descriptor.identity.id, owner: "download:1")
        let folder = try #require(store.publicDirectory)
        let file = folder.appendingPathComponent("Artist - Title.mp3")
        let away = root.appendingPathComponent("away.mp3")
        try FileManager.default.moveItem(at: file, to: away)
        #expect(try await store.availableRecords(accountScope: "test-account").isEmpty)
        #expect(try await store.record(id: fixture.descriptor.identity.id)?.state == .missing)
        try FileManager.default.moveItem(at: away, to: file)
        let recovered = try await store.availableRecords(accountScope: "test-account")
        #expect(recovered.count == 1)
        #expect(try await store.record(id: fixture.descriptor.identity.id)?.state == .complete)
        let lease = try #require(try await store.acquire(
            accountScope: "test-account", trackID: 1, preferredQuality: "exhigh"))
        try await store.release(lease)
    }

    @Test func renamedFileRelinksByContent() async throws {
        let fixture = try OfflineAudioFixture()
        let (store, root) = makeStore()
        defer { try? FileManager.default.removeItem(at: root) }
        try await store.importFixture(fixture.data, descriptor: fixture.descriptor, name: "Artist - Title")
        try await store.retain(id: fixture.descriptor.identity.id, owner: "download:1")
        let folder = try #require(store.publicDirectory)
        try FileManager.default.moveItem(
            at: folder.appendingPathComponent("Artist - Title.mp3"),
            to: folder.appendingPathComponent("Renamed By User.mp3"))
        #expect(try await store.publicFolderUnknownFiles() == ["Renamed By User.mp3"])
        let record = try #require(try await store.record(contentMD5: fixture.descriptor.identity.contentMD5))
        #expect(try await store.relinkPublicFile(relativePath: "Renamed By User.mp3", id: record.id))
        #expect(try await store.record(id: record.id)?.fileName == "Renamed By User.mp3")
        #expect(try await store.availableRecords(accountScope: "test-account").count == 1)
        #expect(try await store.publicFolderUnknownFiles().isEmpty)
    }

    @Test func failedVerificationKeepsTheEditedFileAndCanRetry() async throws {
        let fixture = try OfflineAudioFixture()
        let (store, root) = makeStore()
        defer { try? FileManager.default.removeItem(at: root) }
        try await store.importFixture(fixture.data, descriptor: fixture.descriptor, name: "Artist - Title")
        try await store.retain(id: fixture.descriptor.identity.id, owner: "download:1")
        let folder = try #require(store.publicDirectory)
        let file = folder.appendingPathComponent("Artist - Title.mp3")
        var metadata = EmbeddedAudioMetadata()
        metadata.title = "Edited"
        let edited = try AudioFileMetadata.embed(metadata, in: fixture.data, format: .mp3)
        try edited.write(to: file)
        _ = try await store.availableRecords(accountScope: "test-account")
        // A re-download lands corrupt: verification fails, the edited file
        // stays, and the record is back where it stood.
        var corrupt = fixture.data
        corrupt[corrupt.count - 1] ^= 1
        await #expect(throws: OfflineAudioError.checksumMismatch) {
            try await store.importFixture(corrupt, descriptor: fixture.descriptor, name: "Artist - Title")
        }
        #expect(try Data(contentsOf: file) == edited)
        #expect(try await store.availableRecords(accountScope: "test-account").count == 1)
        // And a good re-download still works afterwards.
        try await store.importFixture(fixture.data, descriptor: fixture.descriptor, name: "Artist - Title")
        #expect(try await store.record(id: fixture.descriptor.identity.id)?.state == .complete)
    }

    @Test func redownloadWithDifferentRepresentationReplacesMissing() async throws {
        let low = try OfflineAudioFixture()
        let high = try OfflineAudioFixture(.flac)
        let (store, root) = makeStore()
        defer { try? FileManager.default.removeItem(at: root) }
        try await store.importFixture(low.data, descriptor: low.descriptor, name: "Artist - Title")
        try await store.retain(id: low.descriptor.identity.id, owner: "download:1")
        let folder = try #require(store.publicDirectory)
        try FileManager.default.removeItem(at: folder.appendingPathComponent("Artist - Title.mp3"))
        _ = try await store.availableRecords(accountScope: "test-account")
        #expect(try await store.record(id: low.descriptor.identity.id)?.state == .missing)
        // The source now serves FLAC instead: a different asset entirely.
        let lossless = OfflineAudioDescriptor(
            identity: .init(accountScope: "test-account", trackID: 1, source: "netease",
                            quality: "lossless", format: .flac,
                            contentMD5: high.descriptor.identity.contentMD5),
            byteCount: high.descriptor.byteCount, duration: 3)
        try await store.importFixture(high.data, descriptor: lossless, name: "Artist - Title")
        #expect(try await store.record(id: lossless.identity.id)?.state == .complete)
        let lease = try #require(try await store.acquire(
            accountScope: "test-account", trackID: 1, preferredQuality: "lossless"))
        #expect(lease.descriptor.identity.format == .flac)
        try await store.release(lease)
    }

    @Test func droppedFileAdoptsInPlace() async throws {
        let (store, root) = makeStore()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = try #require(store.publicDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var metadata = EmbeddedAudioMetadata()
        metadata.title = "Dropped"
        metadata.artist = "Someone"
        let tagged = try AudioFileMetadata.embed(metadata, in: fixtureData(), format: .mp3)
        let file = folder.appendingPathComponent("dropped.mp3")
        try tagged.write(to: file)
        #expect(try await store.publicFolderUnknownFiles() == ["dropped.mp3"])
        let candidate = try LocalMusicImporter.probe(url: file)
        let descriptor = candidate.descriptor(scope: "device", quality: "exhigh")
        try await store.adoptPublicFile(relativePath: "dropped.mp3", descriptor: descriptor,
                                        owner: "download:local")
        #expect(try Data(contentsOf: file) == tagged)
        let lease = try #require(try await store.acquire(
            accountScope: "device", trackID: candidate.track.id, preferredQuality: "exhigh"))
        #expect(lease.url.standardizedFileURL == file.standardizedFileURL)
        try await store.release(lease)
        #expect(try await store.publicFolderUnknownFiles().isEmpty)
    }
}
