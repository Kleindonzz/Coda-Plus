import Foundation
import Testing
@testable import CodaCore

@Suite("Explore search history")
struct SearchHistoryTests {
    private func makeStore() throws -> (SearchHistoryStore, UserDefaults) {
        let suite = "search-history-tests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        return (SearchHistoryStore(defaults: defaults), defaults)
    }

    @Test func recordsNewestFirstAndPersists() throws {
        let (store, defaults) = try makeStore()
        store.record("周杰伦")
        store.record("林俊杰")
        #expect(store.load() == ["林俊杰", "周杰伦"])
        #expect(SearchHistoryStore(defaults: defaults).load() == ["林俊杰", "周杰伦"])
    }

    @Test func duplicateMovesToFrontWithNewestSpelling() throws {
        let (store, _) = try makeStore()
        store.record("Adele")
        store.record("周杰伦")
        store.record(" adele ")
        #expect(store.load() == ["adele", "周杰伦"])
    }

    @Test func capsAtTwentyEntries() throws {
        let (store, _) = try makeStore()
        for index in 0..<25 { store.record("关键词\(index)") }
        let entries = store.load()
        #expect(entries.count == SearchHistoryStore.limit)
        #expect(entries.first == "关键词24")
        #expect(entries.last == "关键词5")
    }

    @Test func ignoresBlankQueries() throws {
        let (store, _) = try makeStore()
        store.record("   ")
        #expect(store.load().isEmpty)
    }

    @Test func removeAndClear() throws {
        let (store, _) = try makeStore()
        store.record("周杰伦")
        store.record("林俊杰")
        #expect(store.remove("周杰伦") == ["林俊杰"])
        store.clear()
        #expect(store.load().isEmpty)
    }

    @Test func loadSanitizesStoredEntries() throws {
        let (store, defaults) = try makeStore()
        defaults.set([" 周杰伦 ", "", "周杰伦", "林俊杰"], forKey: SearchHistoryStore.defaultsKey)
        #expect(store.load() == ["周杰伦", "林俊杰"])
    }
}
