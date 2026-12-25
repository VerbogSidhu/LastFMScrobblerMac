import Testing
import Foundation
@testable import LastFM

struct ArtworkMatchTests {
    private func row(artist: String, album: String, track: String = "Intro", cover: String) -> [String: Any] {
        ["artist": ["name": artist], "title": track, "album": ["title": album, "cover_xl": cover]]
    }
    @Test func sameTitleFromAnotherArtistCannotProvideCover() {
        let rows = [row(artist: "Wrong Artist", album: "Album", cover: "https://image.invalid/wrong.jpg")]
        #expect(ArtistImageService.matchingCover(in: rows, artist: "Right Artist", album: "Album", track: "Intro") == nil)
    }
    @Test func exactAlbumIsSelectedRatherThanFirstSearchResult() {
        let rows = [row(artist: "Artist", album: "Compilation", cover: "https://image.invalid/wrong.jpg"),
                    row(artist: "Artist", album: "Album", cover: "https://image.invalid/right.jpg")]
        #expect(ArtistImageService.matchingCover(in: rows, artist: "Artist", album: "Album", track: "Intro") == "https://image.invalid/right.jpg")
    }
    @Test func missingAlbumDoesNotGuessBetweenDifferentReleases() {
        let rows = [row(artist: "Artist", album: "Compilation", cover: "https://image.invalid/a.jpg"),
                    row(artist: "Artist", album: "Album", cover: "https://image.invalid/b.jpg")]
        #expect(ArtistImageService.matchingCover(in: rows, artist: "Artist", album: "", track: "Intro") == nil)
    }
    @Test(arguments: ["Album - Single", "Album - EP"])
    func appleMusicReleaseSuffixMatchesThePlainTitle(album: String) {
        let rows = [row(artist: "Artist", album: "Album", cover: "https://image.invalid/right.jpg"),
                    row(artist: "Artist", album: "Album (Deluxe)", cover: "https://image.invalid/wrong.jpg")]
        #expect(ArtistImageService.matchingCover(in: rows, artist: "Artist", album: album, track: "Intro") == "https://image.invalid/right.jpg")
    }
    @Test func songTitleSeparatesReleasesWithTheSameName() {
        let rows = [row(artist: "Artist", album: "Misplace", track: "Misplace ★", cover: "https://image.invalid/star.jpg"),
                    row(artist: "Artist", album: "Misplace", track: "misplace", cover: "https://image.invalid/plain.jpg")]
        func cover(_ track: String) -> String? {
            ArtistImageService.matchingCover(in: rows, artist: "Artist", album: "Misplace - Single", track: track)
        }
        #expect(cover("Misplace ★") == "https://image.invalid/star.jpg")
        #expect(cover("Other") == nil)
        #expect(cover("") == nil)
    }
    @Test func suffixIsOnlyRemovedFromTheEnd() {
        #expect(ArtistImageService.withoutReleaseSuffix("Single") == "Single")
        #expect(ArtistImageService.withoutReleaseSuffix("My - Single Life") == "My - Single Life")
    }
}
