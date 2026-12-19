import Testing
#if canImport(LastFM)
@testable import LastFM
#endif

@MainActor
struct LyricsCardVisibilityTests {
    @Test func testCardHidesWhenThereAreNoLyrics() {
        #expect(LyricsController.Status.noLyrics.hidesCardWithoutLyrics)
        #expect(LyricsController.Status.instrumental.hidesCardWithoutLyrics)
        #expect(LyricsController.Status.searching.hidesCardWithoutLyrics)
    }
    @Test func testCardStaysForLyricsAndProblems() {
        #expect(!LyricsController.Status.synced.hidesCardWithoutLyrics)
        #expect(!LyricsController.Status.estimated.hidesCardWithoutLyrics)
        #expect(!LyricsController.Status.offline.hidesCardWithoutLyrics)
        #expect(!LyricsController.Status.idle.hidesCardWithoutLyrics)
    }
}
