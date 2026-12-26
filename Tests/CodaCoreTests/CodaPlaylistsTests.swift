import Foundation
import Testing
@testable import CodaCore

@Suite struct CodaPlaylistsTests {
    private func track(_ id: Int, _ name: String = "晴天", artist: String = "周杰伦",
                       album: String = "叶惠美", durationMS: Int = 269_000) throws -> Track {
        try JSONDecoder().decode(Track.self, from: JSONSerialization.data(withJSONObject: [
            "id": id, "name": name, "dt": durationMS,
            "ar": [["id": 1, "name": artist]],
            "al": ["id": 2, "name": album, "picUrl": "https://a/c.jpg"],
        ]))
    }

    @Test func mergingAppendsOnlyNewSongs() throws {
        let a = try track(1), b = try track(2, "稻香"), c = try track(3, "青花瓷")
        let merged = CodaPlaylist.merging(existing: [a, b], adding: [b, c, c])
        #expect(merged.tracks.map(\.id) == [1, 2, 3])
        #expect(merged.added == 1)
        #expect(CodaPlaylist.deduplicated([a, a, b]).map(\.id) == [1, 2])
    }

    @MainActor
    @Test func storePersistsAcrossInstances() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("coda-playlists-test-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = CodaPlaylistStore(fileURL: url)
        let playlist = store.create(name: "  通勤  ", tracks: [try track(1)])
        #expect(playlist.name == "通勤")
        #expect(store.add([try track(1), try track(2, "稻香")], to: playlist.id) == 1)
        #expect(store.contains(trackID: 2, in: playlist.id))
        store.rename(playlist.id, name: "夜跑")
        #expect(store.remove(trackIDs: [1], from: playlist.id) == 1)

        let reloaded = CodaPlaylistStore(fileURL: url)
        #expect(reloaded.playlists.count == 1)
        #expect(reloaded.playlists[0].name == "夜跑")
        #expect(reloaded.playlists[0].tracks.map(\.id) == [2])

        reloaded.delete(playlist.id)
        #expect(CodaPlaylistStore(fileURL: url).playlists.isEmpty)
    }

    @Test func visibilityRoundTripsAndFilters() {
        let hidden: Set<String> = ["qq:2", "coda:abc"]
        #expect(LibraryPlaylistVisibility.decode(LibraryPlaylistVisibility.encode(hidden)) == hidden)
        let entries = ["netease:1", "qq:2", "coda:abc"]
        #expect(LibraryPlaylistVisibility.visible(entries, hidden: hidden, id: { $0 }) == ["netease:1"])
        // A platform with playlists but none visible shows no shelf/title;
        // one with nothing loaded yet keeps its loading shelf.
        #expect(!LibraryPlaylistVisibility.showsShelf(total: 3, visible: 0))
        #expect(LibraryPlaylistVisibility.showsShelf(total: 3, visible: 1))
        #expect(LibraryPlaylistVisibility.showsShelf(total: 0, visible: 0))
    }

    @Test func likedMergeShowsSameRecordingOnceWithAllVersions() throws {
        // Same song liked on two platforms (different IDs), plus a namesake
        // live version that must stay its own row.
        let netease = [try track(1), try track(2, "稻香", album: "魔杰座")]
        let qq = [try track(101), try track(102, "晴天 (Live)", durationMS: 300_000)]
        let merged = MergedLikedSongs.merge([netease, qq])
        #expect(merged.tracks.map(\.id) == [1, 2, 102])
        #expect(merged.versions[1]?.map(\.id) == [1, 101])
        #expect(merged.tracks.contains { $0.id == 102 })
    }

    @Test func likedMergeKeepsInterleavingAndDropsRepeatedIDs() throws {
        let a = [try track(1, "A", album: "x"), try track(2, "B", album: "x")]
        let b = [try track(3, "C", album: "x"), try track(1, "A", album: "x")]
        let merged = MergedLikedSongs.merge([a, b])
        #expect(merged.tracks.map(\.id) == [1, 3, 2])
    }
}
