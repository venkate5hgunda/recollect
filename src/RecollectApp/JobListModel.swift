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

    func refresh(using store: JobStore) async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        await loadFirst(using: store)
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
            await loadFirst(using: store)
        } catch { failure = "Could not update the job. Try again." }
    }

    private func loadFirst(using store: JobStore) async {
        do {
            let page = try await store.registeredJobs(limit: pageSize)
            jobs = page.jobs
            hasLoaded = true
            cursor = page.nextCursor
            hasMore = page.hasMore
            failure = nil
        } catch { failure = "Could not load background jobs. Try again." }
    }
}
