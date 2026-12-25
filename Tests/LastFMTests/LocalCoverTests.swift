import Foundation
import Testing
@testable import LastFM

struct LocalCoverTests {
    @Test func trackCoversMatchArtistAndTitleLoosely() {
        #expect(LocalCoverService.cover(artist: " jane  REMOVER ", album: "JR4", title: "push")?.artist == "Jane Remover")
        #expect(LocalCoverService.cover(artist: "Jane Remover", album: "JR4", title: "Psychoboost") == nil)
        #expect(LocalCoverService.cover(artist: "Someone Else", album: "JR4", title: "Push") == nil)
    }

    @Test func albumCoversMatchEveryTrackOnTheRelease() throws {
        let address = try #require(LocalCoverService.url(artist: "LEROY", album: " status  UPDATE music ", title: "...LIKE WATCHING A ZOMBIE TURN"))
        #expect(address == "https://raw.githubusercontent.com/VerbogSidhu/LastFMScrobblerMac/main/Resources/LeroyStatusUpdateMusicCover.jpg")
        #expect(LocalCoverService.url(artist: "leroy", album: "status update music", title: "XO TOUR LLIF3") == address)
        #expect(LocalCoverService.url(artist: "leroy", album: "another album", title: "XO TOUR LLIF3") == nil)
        #expect(LocalCoverService.url(artist: "Someone Else", album: "status update music", title: "XO TOUR LLIF3") == nil)
    }

    @Test func pushCoverAddressIsPublicHttps() throws {
        let address = try #require(LocalCoverService.url(artist: "Jane Remover", album: "JR4", title: "Push"))
        #expect(address == "https://raw.githubusercontent.com/VerbogSidhu/LastFMScrobblerMac/main/Resources/PushCover.jpg")
        #expect(DiscordPresence.artwork(address) == address)
        #expect(LocalCoverService.url(artist: "Jane Remover", album: "JR4", title: "Psychoboost") == nil)
    }

    @Test func everyPublicCoverIsCommittedToThisRepository() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        for cover in LocalCoverService.covers {
            let address = try #require(DiscordPresence.artwork(cover.address))
            #expect(address == cover.address)
            let file = try #require(URL(string: address)?.lastPathComponent)
            #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("Resources/\(file)").path),
                    "Missing resource for \(cover.artist)")
        }
    }
}
