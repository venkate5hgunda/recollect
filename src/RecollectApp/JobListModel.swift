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
    private(set) var pageIndex = 0
    private var pageStarts: [Int64] = [0]
    private var nextCursor: Int64 = 0
    private let pageSize: Int
    private let loadJobs: @Sendable (JobStore, Int64, Int) async throws -> RegisteredJobsPage

    var pageNumber: Int { pageIndex + 1 }
    var hasPrevious: Bool { pageIndex > 0 }

    init(pageSize: Int = 100,
         loadJobs: @escaping @Sendable (JobStore, Int64, Int) async throws -> RegisteredJobsPage = { store, cursor, limit in
             try await store.registeredJobs(after: cursor, limit: limit)
         }) {
        self.pageSize = pageSize
        self.loadJobs = loadJobs
    }

    /// Poll only the page being viewed while the owning window is visible.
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
        _ = await loadPage(after: pageStarts[pageIndex], using: store)
    }

    func next(using store: JobStore) async {
        guard !isBusy, hasMore else { return }
        isBusy = true
        defer { isBusy = false }
        let start = nextCursor
        guard await loadPage(after: start, using: store) else { return }
        pageIndex += 1
        if pageIndex < pageStarts.count {
            pageStarts[pageIndex] = start
            pageStarts.removeSubrange((pageIndex + 1)..<pageStarts.count)
        } else {
            pageStarts.append(start)
        }
    }

    func previous(using store: JobStore) async {
        guard !isBusy, hasPrevious else { return }
        isBusy = true
        defer { isBusy = false }
        let target = pageIndex - 1
        guard await loadPage(after: pageStarts[target], using: store) else { return }
        pageIndex = target
    }

    func pause(_ id: UUID, using store: JobStore) async { await change(id, using: store, pause: true) }
    func resume(_ id: UUID, using store: JobStore) async { await change(id, using: store, pause: false) }

    func cancel(_ id: UUID, using store: JobStore) async {
        // A refresh may be in flight while the user confirms the request.
        while isBusy {
            do { try await Task.sleep(for: .milliseconds(50)) }
            catch { return }
        }
        guard !Task.isCancelled else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            let result = try await store.cancel(id)
            let loaded = await loadPage(after: pageStarts[pageIndex], using: store)
            if result != .cancelled && loaded {
                failure = "The job could not be cancelled because it changed or is no longer available."
            }
        } catch { failure = "Could not cancel the job. Try again." }
    }

    func retry(_ job: RegisteredJob, using store: JobStore) async {
        guard job.state == .failedTerminal else { return }
        // A page refresh can start while the confirmation is open. Preserve the confirmed
        // request until that read finishes; the store will reject any stale observation.
        while isBusy {
            do { try await Task.sleep(for: .milliseconds(50)) }
            catch { return }
        }
        guard !Task.isCancelled else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            let changed = try await store.retryTerminal(job.id, expectedGeneration: job.generation,
                                                        expectedFailureCount: job.failureCount)
            let loaded = await loadPage(after: pageStarts[pageIndex], using: store)
            if !changed && loaded { failure = "The job changed before the retry was queued. Review its current state." }
        } catch { failure = "Could not queue the retry. Try again." }
    }

    private func change(_ id: UUID, using store: JobStore, pause: Bool) async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            let result: JobState?
            if pause { result = try await store.requestPause(id) }
            else { result = try await store.resume(id) }
            guard result != nil else { failure = "The job is no longer available. Refresh the list."; return }
            _ = await loadPage(after: pageStarts[pageIndex], using: store)
        } catch { failure = "Could not update the job. Try again." }
    }

    /// A failed or cancelled read leaves the current page and navigation unchanged.
    private func loadPage(after start: Int64, using store: JobStore) async -> Bool {
        do {
            try Task.checkCancellation()
            let page = try await loadJobs(store, start, pageSize)
            try Task.checkCancellation()
            jobs = page.jobs
            hasLoaded = true
            nextCursor = page.nextCursor
            hasMore = page.hasMore
            failure = nil
            return true
        } catch is CancellationError {
            return false
        } catch {
            failure = "Could not load background jobs. Try again."
            return false
        }
    }
}
