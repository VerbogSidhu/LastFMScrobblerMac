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
    @Test func testApproximateTimingIsRecognised() {
        #expect(LyricsController.Status.estimated.hasApproximateTiming)
        #expect(!LyricsController.Status.synced.hasApproximateTiming)
        #expect(!LyricsController.Status.noLyrics.hasApproximateTiming)
        #expect(!LyricsController.Status.instrumental.hasApproximateTiming)
        #expect(!LyricsController.Status.searching.hasApproximateTiming)
        #expect(!LyricsController.Status.offline.hasApproximateTiming)
        #expect(!LyricsController.Status.idle.hasApproximateTiming)
    }
}
