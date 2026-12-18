import Foundation
import Testing
@testable import LastFM

@MainActor
struct ChartPeriodLoaderTests {
    @Test func emptyPeriodReplacesPreviousResults() async {
        let loader = ChartPeriodLoader<String>()
        await loader.load(period: .overall) { _ in ["All-time favorite"] }.value
        #expect(loader.items == ["All-time favorite"])

        await loader.load(period: .sevenDays) { _ in [] }.value
        #expect(loader.items.isEmpty)
        #expect(!loader.isLoading)
    }

    @Test func latestPeriodWinsWhenEarlierRequestFinishesLast() async {
        let loader = ChartPeriodLoader<String>()
        let oldResponse = DeferredChartResponse()
        let oldRequest = loader.load(period: .overall) { _ in await oldResponse.result() }
        await oldResponse.waitUntilRequested()

        await loader.load(period: .sevenDays) { period in
            period == .sevenDays ? ["This week's favorite"] : ["Wrong period"]
        }.value
        oldResponse.finish(["Old favorite"])
        await oldRequest.value

        #expect(loader.items == ["This week's favorite"])
        #expect(!loader.isLoading)
    }

    @Test func switchingPeriodClearsTheOldListImmediately() async {
        let loader = ChartPeriodLoader<String>()
        await loader.load(period: .overall) { _ in ["Overall"] }.value
        let response = DeferredChartResponse()
        let pending = loader.load(period: .oneMonth) { _ in await response.result() }
        #expect(loader.items.isEmpty, "A month must never briefly show all-time results")
        #expect(loader.isLoading)
        await response.waitUntilRequested()
        response.finish(["Month"])
        await pending.value
        #expect(loader.items == ["Month"])
    }

    @Test func reloadingTheSamePeriodKeepsItemsUntilTheNewResultArrives() async {
        let loader = ChartPeriodLoader<String>()
        await loader.load(period: .overall) { _ in ["Before"] }.value
        let response = DeferredChartResponse()
        let pending = loader.load(period: .overall) { _ in await response.result() }
        #expect(loader.items == ["Before"], "A new play must not blank the list")
        await response.waitUntilRequested()
        response.finish(["After"])
        await pending.value
        #expect(loader.items == ["After"])
        #expect(!loader.isLoading)
    }

    @Test func leavingViewRejectsLateResult() async {
        let loader = ChartPeriodLoader<String>()
        let response = DeferredChartResponse()
        let pending = loader.load(period: .overall) { _ in await response.result() }
        await response.waitUntilRequested()
        loader.cancel()
        response.finish(["Late result"])
        await pending.value

        #expect(loader.items.isEmpty)
        #expect(!loader.isLoading)
    }
}

/// A deliberately non-cancellable stand-in for a slow query, so stale-completion guards
/// are tested even when the underlying operation ignores cancellation.
@MainActor
private final class DeferredChartResponse: Sendable {
    private var continuation: CheckedContinuation<[String], Never>?
    private var started: CheckedContinuation<Void, Never>?

    func result() async -> [String] {
        await withCheckedContinuation { continuation in
            self.continuation = continuation
            started?.resume()
            started = nil
        }
    }

    func waitUntilRequested() async {
        guard continuation == nil else { return }
        await withCheckedContinuation { started = $0 }
    }

    func finish(_ result: [String]) {
        continuation?.resume(returning: result)
        continuation = nil
    }
}
