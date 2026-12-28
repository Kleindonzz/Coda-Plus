import Foundation
import Testing
@testable import CodaCore

@Suite("Navigation destination tests")
struct NavigationDestinationTests {
    @Test func doesNotAppendTheCurrentDestination() {
        var destinations: [Destination] = [.artist(42)]

        destinations.appendIfNotCurrent(.artist(42))

        #expect(destinations == [.artist(42)])
    }

    @Test func appendsADifferentDestination() {
        var destinations: [Destination] = [.album(7)]

        destinations.appendIfNotCurrent(.artist(42))

        #expect(destinations == [.album(7), .artist(42)])
    }

    @Test func onlyExplicitSidebarRoutesReplaceTheRoot() {
        let items: [SidebarItem] = [.home, .account, .downloaded, .recents,
                                    .cloud, .collections, .daily, .playlist(42), .likedSongs]
        for item in items {
            #expect(Destination.sidebar(item).sidebarRoot == item)
        }
    }

    @Test func detailPagesFadeInAndOut() {
        // Entering a playlist, album or artist page fades, from any page.
        #expect(Destination.isDetailFadeTransition(from: [], to: [.playlist(7)]))
        #expect(Destination.isDetailFadeTransition(from: [.search("x")], to: [.search("x"), .album(7)]))
        #expect(Destination.isDetailFadeTransition(from: [.album(7)], to: [.album(7), .artist(9)]))
        #expect(Destination.isDetailFadeTransition(from: [], to: [.codaPlaylist(UUID())]))
        #expect(Destination.isDetailFadeTransition(from: [], to: [.radarPlaylist(7)]))
        #expect(Destination.isDetailFadeTransition(from: [], to: [.sidebar(.playlist(7))]))
        #expect(Destination.isDetailFadeTransition(from: [], to: [.sidebar(.codaPlaylist(UUID()))]))
        // Returning from one fades back out, including popping to the root.
        #expect(Destination.isDetailFadeTransition(from: [.playlist(7)], to: []))
        #expect(Destination.isDetailFadeTransition(from: [.album(7), .artist(9)], to: [.album(7)]))
        // Same-depth swap of the top page involving a detail fades.
        #expect(Destination.isDetailFadeTransition(from: [.album(7)], to: [.artist(9)]))
    }

    @Test func otherNavigationKeepsSliding() {
        #expect(!Destination.isDetailFadeTransition(from: [], to: [.daily]))
        #expect(!Destination.isDetailFadeTransition(from: [.daily], to: []))
        #expect(!Destination.isDetailFadeTransition(from: [.playlist(7)], to: [.playlist(7), .daily]))
        #expect(!Destination.isDetailFadeTransition(from: [.daily], to: [.collections]))
        #expect(!Destination.isDetailFadeTransition(from: [.album(7)], to: [.album(7)]))
    }

    @Test func pageLinksKeepTheirBackHistory() {
        let destinations: [Destination] = [
            .downloaded, .recents, .cloud, .collections, .daily, .playlist(7),
            .album(7), .artist(7), .downloadTasks, .playRanking,
            .librarySection(.createdPlaylists), .librarySection(.albums)
        ]
        for destination in destinations {
            #expect(destination.sidebarRoot == nil)
        }
    }
}
