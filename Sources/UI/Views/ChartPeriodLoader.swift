import Combine
import Foundation

/// Runs a local query for the selected period off the main thread and keeps the list tied to the
/// most recently requested period: a slow older query can never overwrite a newer one.
/// Empty results are a valid result, never a reason to display another period.
@MainActor
final class ChartPeriodLoader<Item: Sendable>: ObservableObject {
    @Published private(set) var items: [Item] = []
    @Published private(set) var isLoading = false

    private var requestID = UUID()
    private var loadedPeriod: StatsPeriod?
    private var task: Task<Void, Never>?

    deinit { task?.cancel() }

    /// Switching periods clears the old list at once; reloading the same period (the stored
    /// plays changed) keeps it on screen until the new result arrives.
    @discardableResult
    func load(period: StatsPeriod, fetch: @escaping @Sendable (StatsPeriod) async -> [Item]) -> Task<Void, Never> {
        cancel()
        let request = requestID
        if loadedPeriod != period { items = [] }
        loadedPeriod = period
        isLoading = true

        let pending = Task { [weak self] in
            let fetched = await Task.detached(priority: .userInitiated) { await fetch(period) }.value
            guard let self, !Task.isCancelled, request == self.requestID else { return }
            self.items = fetched
            self.isLoading = false
        }
        task = pending
        return pending
    }

    /// Rejects any result that is still on its way (the view went away).
    func cancel() {
        requestID = UUID()
        task?.cancel()
        task = nil
        isLoading = false
    }
}
