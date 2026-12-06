import Foundation

/// Evaluates one bounded page of persisted waits. A successful evaluation only requeues a job;
/// it does not authorize dispatch or prove that the condition remains true afterward.
public enum JobWaitReconciliation {
    public struct Page: Sendable {
        public let nextCursor: Int64
        public let hasMore: Bool
        public let requeued: Int
    }

    /// Callers must restart at cursor zero on subsequent condition changes or periodic checks,
    /// since an older job may enter a wait after an earlier page has been read. An unavailable
    /// or unknown condition must evaluate to false. A thrown error stops this page visibly.
    public static func reconcilePage(
        store: JobStore,
        after cursor: Int64 = 0,
        limit: Int = 100,
        reason filter: JobWaitReason? = nil,
        conditionIsSatisfied: @Sendable (RegisteredJob, JobWaitReason) async throws -> Bool
    ) async throws -> Page {
        try Task.checkCancellation()
        let page: RegisteredJobsPage
        if let filter {
            page = try await store.registeredWaitingJobs(reason: filter, after: cursor, limit: limit)
        } else {
            page = try await store.registeredJobs(after: cursor, limit: limit)
        }
        var requeued = 0
        for job in page.jobs {
            try Task.checkCancellation()
            let reason: JobWaitReason
            switch job.state {
            case .waitingForResource: reason = .resource
            case .waitingForNetwork: reason = .network
            case .waitingForModel: reason = .model
            default: continue
            }
            let satisfied = try await conditionIsSatisfied(job, reason)
            try Task.checkCancellation()
            if satisfied {
                let changed = try await store.requeueWaiting(job.id, reason: reason, expectedGeneration: job.generation)
                if changed { requeued += 1 }
            }
        }
        return Page(nextCursor: page.nextCursor, hasMore: page.hasMore, requeued: requeued)
    }
}
