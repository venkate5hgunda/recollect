import Foundation
import Observation
import RecollectCore

@MainActor
@Observable
final class JobListModel {
    private(set) var jobs: [RegisteredJob] = []
    private(set) var hasLoaded = false
    private(set) var hasMore = false
    private(set) var isBusy = false
    private(set) var failure: String?
    private var cursor: Int64 = 0
    private let pageSize: Int

    init(pageSize: Int = 100) { self.pageSize = pageSize }

    /// Poll only while the owning window is visible. Cancellation ends the observation.
    func observe(using store: JobStore, interval: Duration = .seconds(5)) async {
        while !Task.isCancelled {
            await refresh(using: store)
            do { try await Task.sleep(for: interval) }
            catch { return }
        }
    }

    func refresh(using store: JobStore) async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        await loadVisible(using: store)
    }

    func loadMore(using store: JobStore) async {
        guard !isBusy, hasMore else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            let page = try await store.registeredJobs(after: cursor, limit: pageSize)
            jobs.append(contentsOf: page.jobs)
            cursor = page.nextCursor
            hasMore = page.hasMore
            failure = nil
        } catch { failure = "Could not load background jobs. Try again." }
    }

    func pause(_ id: UUID, using store: JobStore) async { await change(id, using: store, pause: true) }
    func resume(_ id: UUID, using store: JobStore) async { await change(id, using: store, pause: false) }

    private func change(_ id: UUID, using store: JobStore, pause: Bool) async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            let result: JobState?
            if pause { result = try await store.requestPause(id) }
            else { result = try await store.resume(id) }
            guard result != nil else { failure = "The job is no longer available. Refresh the list."; return }
            await loadVisible(using: store)
        } catch { failure = "Could not update the job. Try again." }
    }

    /// Refresh the pages already requested, publishing only after the whole read succeeds.
    /// Pages are separate database reads, so this is not an atomic snapshot across pages.
    private func loadVisible(using store: JobStore) async {
        do {
            let targetCount = max(pageSize, jobs.count)
            var refreshed: [RegisteredJob] = []
            var nextCursor: Int64 = 0
            var more = false
            repeat {
                try Task.checkCancellation()
                let page = try await store.registeredJobs(after: nextCursor, limit: pageSize)
                refreshed.append(contentsOf: page.jobs)
                nextCursor = page.nextCursor
                more = page.hasMore
            } while more && refreshed.count < targetCount
            try Task.checkCancellation()
            jobs = refreshed
            hasLoaded = true
            cursor = nextCursor
            hasMore = more
            failure = nil
        } catch is CancellationError {
            // Leave the last complete view intact when the window closes.
        } catch { failure = "Could not load background jobs. Try again." }
    }
}
