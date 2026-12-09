import Foundation
import GRDB
import Testing
@testable import RecollectCore

struct JobControlTests {
    @Test func queuedPauseResumeAndCancellationAreExplicit() async throws {
        let fixture = try ControlFixture()
        defer { fixture.remove() }
        let store = try JobStore(root: fixture.root, clock: { Date(timeIntervalSince1970: 1_000) })
        let job = try await store.enqueue(identity())
        #expect(try await store.requestPause(job.id) == .paused)
        #expect(try await store.requestPause(job.id) == .paused)
        #expect(try await store.claim(job.id, duration: 10) == nil)
        #expect(try await store.resume(job.id) == .queued)
        #expect(try await store.cancel(job.id) == .cancelled)
        #expect(try await store.cancel(job.id) == .cancelled)
        #expect(try await store.resume(job.id) == .cancelled)
        #expect(try await store.claim(job.id, duration: 10) == nil)
        #expect(try await store.enqueue(identity()).state == .cancelled)
        #expect(try await store.requestPause(UUID()) == nil)
    }

    @Test func ownerAcknowledgesPauseOnlyAfterCurrentCheckpoint() async throws {
        let fixture = try ControlFixture()
        defer { fixture.remove() }
        let clock = ControlClock(1_000)
        let store = try JobStore(root: fixture.root, clock: { clock.now() })
        let job = try await store.enqueue(identity())
        let candidate = try await store.claim(job.id, duration: 10)
        let lease = try #require(candidate)
        #expect(!lease.pauseRequested)
        let first = JobCheckpoint(cursor: "one", completedUnits: 1)
        #expect(try await store.saveCheckpoint(first, for: lease, expectedRevision: 0) == 1)
        #expect(try await store.requestPause(job.id) == .pauseRequested)
        #expect(try await store.claim(job.id, duration: 10) == nil)
        #expect(!(try await store.release(lease)))
        let renewal = try await store.renew(lease, duration: 10)
        #expect(renewal?.pauseRequested == true)
        let second = JobCheckpoint(cursor: "two", completedUnits: 2)
        #expect(try await store.saveCheckpoint(second, for: lease, expectedRevision: 1) == 2)
        #expect(!(try await store.acknowledgePause(lease, expectedRevision: 1)))
        #expect(try await store.acknowledgePause(lease, expectedRevision: 2))
        #expect(try await store.saveCheckpoint(second, for: lease, expectedRevision: 2) == nil)
        #expect(try await store.resume(job.id) == .queued)
        let newCandidate = try await store.claim(job.id, duration: 10)
        let newLease = try #require(newCandidate)
        #expect(newLease.generation == lease.generation + 1)
        #expect(!(try await store.acknowledgePause(lease, expectedRevision: 2)))
        let page = try await store.registeredJobs()
        #expect(page.jobs.first?.checkpoint == second && page.jobs.first?.checkpointRevision == 2)
    }

    @Test func cancellingAnActiveJobFencesItsOwnerAndPreservesProgress() async throws {
        let fixture = try ControlFixture()
        defer { fixture.remove() }
        let store = try JobStore(root: fixture.root, clock: { Date(timeIntervalSince1970: 1_000) })
        let job = try await store.enqueue(identity())
        let candidate = try await store.claim(job.id, duration: 10)
        let lease = try #require(candidate)
        let checkpoint = JobCheckpoint(cursor: "saved", completedUnits: 1)
        #expect(try await store.saveCheckpoint(checkpoint, for: lease, expectedRevision: 0) == 1)
        #expect(try await store.cancel(job.id) == .cancelled)
        #expect(try await store.renew(lease, duration: 10) == nil)
        #expect(!(try await store.release(lease)))
        #expect(!(try await store.acknowledgePause(lease, expectedRevision: 1)))
        #expect(try await store.saveCheckpoint(checkpoint, for: lease, expectedRevision: 1) == nil)
        let page = try await store.registeredJobs()
        #expect(page.jobs.first?.state == .cancelled && page.jobs.first?.checkpoint == checkpoint)
    }

    @Test func recoveryIsBoundedAndKeepsInterruptedPausesPaused() async throws {
        let fixture = try ControlFixture()
        defer { fixture.remove() }
        let clock = ControlClock(1_000)
        let store = try JobStore(root: fixture.root, clock: { clock.now() })
        let ordinary = try await store.enqueue(identity(chunk: "ordinary"))
        let pausing = try await store.enqueue(identity(chunk: "pausing"))
        let active = try await store.enqueue(identity(chunk: "active"))
        let ordinaryCandidate = try await store.claim(ordinary.id, duration: 10)
        let ordinaryLease = try #require(ordinaryCandidate)
        let pauseCandidate = try await store.claim(pausing.id, duration: 10)
        let pauseLease = try #require(pauseCandidate)
        #expect(try await store.claim(active.id, duration: 20) != nil)
        let checkpoint = JobCheckpoint(cursor: "saved", completedUnits: 2)
        #expect(try await store.saveCheckpoint(checkpoint, for: pauseLease, expectedRevision: 0) == 1)
        #expect(try await store.requestPause(pausing.id) == .pauseRequested)
        clock.set(1_011)
        #expect(try await store.recoverExpiredLeases(limit: 1) == 1)
        #expect(try await store.recoverExpiredLeases(limit: 1) == 1)
        #expect(try await store.recoverExpiredLeases(limit: 1) == 0)
        await #expect(throws: JobStoreError.invalidQuery) { try await store.recoverExpiredLeases(limit: 0) }
        let jobs = try await store.registeredJobs().jobs
        let byID = Dictionary(uniqueKeysWithValues: jobs.map { ($0.id, $0) })
        #expect(byID[ordinary.id]?.state == .queued)
        #expect(byID[pausing.id]?.state == .paused && byID[pausing.id]?.checkpoint == checkpoint)
        #expect(byID[active.id]?.state == .running)
        #expect(!(try await store.release(ordinaryLease)))
        #expect(!(try await store.acknowledgePause(pauseLease, expectedRevision: 1)))
        #expect(try await store.claim(pausing.id, duration: 10) == nil)
    }

    @Test func concurrentCancellationAndCheckpointNeverPermitALaterStaleWrite() async throws {
        let fixture = try ControlFixture()
        defer { fixture.remove() }
        let clock = ControlClock(1_000)
        let first = try JobStore(root: fixture.root, clock: { clock.now() })
        let second = try JobStore(root: fixture.root, clock: { clock.now() })
        let job = try await first.enqueue(identity())
        let candidate = try await first.claim(job.id, duration: 10)
        let lease = try #require(candidate)
        let checkpoint = JobCheckpoint(cursor: "boundary", completedUnits: 1)
        async let cancelResult = first.cancel(job.id)
        async let saveResult = second.saveCheckpoint(checkpoint, for: lease, expectedRevision: 0)
        let (cancelled, saved) = try await (cancelResult, saveResult)
        #expect(cancelled == .cancelled)
        #expect(saved == nil || saved == 1)
        #expect(try await second.saveCheckpoint(checkpoint, for: lease, expectedRevision: saved ?? 0) == nil)
        let page = try await first.registeredJobs()
        let record = try #require(page.jobs.first)
        #expect(record.state == .cancelled)
        #expect(record.checkpointRevision == (saved ?? 0))
    }

    @Test func migratesVersionThreeWithActiveLeaseAndCheckpoint() async throws {
        let fixture = try ControlFixture()
        defer { fixture.remove() }
        let clock = ControlClock(1_000)
        let store = try JobStore(root: fixture.root, clock: { clock.now() })
        let job = try await store.enqueue(identity())
        let candidate = try await store.claim(job.id, duration: 10)
        let lease = try #require(candidate)
        let checkpoint = JobCheckpoint(cursor: "saved", completedUnits: 1)
        #expect(try await store.saveCheckpoint(checkpoint, for: lease, expectedRevision: 0) == 1)
        // Reconstruct the v3 table/ledger with a live lease and checkpoint.
        let db = try DatabaseQueue(path: fixture.root.appendingPathComponent("jobs.sqlite").path)
        try await db.write { db in
            try db.execute(sql: """
                DROP TABLE IF EXISTS job_output_intents;
                DROP TRIGGER IF EXISTS source_fence_job_insert;
                DROP TRIGGER IF EXISTS source_fence_job_update;
                DROP TRIGGER IF EXISTS source_fence_output_insert;
                DROP TRIGGER IF EXISTS source_fence_approval_insert;
                DROP TRIGGER IF EXISTS source_fence_correction_insert;
                DROP TABLE IF EXISTS source_deletion_fences;
                ALTER TABLE jobs RENAME TO jobs_v4;
                CREATE TABLE jobs (
                    sequence INTEGER PRIMARY KEY AUTOINCREMENT,
                    id TEXT UNIQUE NOT NULL, fingerprint TEXT UNIQUE NOT NULL, identity BLOB NOT NULL,
                    state TEXT NOT NULL CHECK (state IN ('queued', 'running')), createdAt DOUBLE NOT NULL,
                    generation INTEGER NOT NULL DEFAULT 0 CHECK (generation >= 0), leaseToken TEXT, leaseExpiresAt DOUBLE,
                    checkpoint BLOB, checkpointRevision INTEGER NOT NULL DEFAULT 0 CHECK (checkpointRevision >= 0),
                    CHECK ((state = 'queued' AND leaseToken IS NULL AND leaseExpiresAt IS NULL) OR
                           (state = 'running' AND leaseToken IS NOT NULL AND leaseExpiresAt IS NOT NULL AND generation > 0))
                );
                INSERT INTO jobs (sequence, id, fingerprint, identity, state, createdAt, generation,
                                  leaseToken, leaseExpiresAt, checkpoint, checkpointRevision)
                    SELECT sequence, id, fingerprint, identity, state, createdAt, generation,
                           leaseToken, leaseExpiresAt, checkpoint, checkpointRevision FROM jobs_v4;
                DROP TABLE jobs_v4;
                DROP TABLE IF EXISTS job_outputs;
                DROP INDEX IF EXISTS jobs_lease_expiry;
                DROP TABLE IF EXISTS speech_approvals;
                DROP TABLE IF EXISTS speech_correction_heads;
                DROP TABLE IF EXISTS speech_corrections;
                DELETE FROM grdb_migrations WHERE identifier IN ('jobs-v17-output-intent-index', 'jobs-v16-output-intents', 'jobs-v15-source-deletion-fences', 'jobs-v14-correction-deletion-generation', 'jobs-v13-speech-correction-heads', 'jobs-v12-speech-corrections', 'jobs-v11-manual-speech-approvals', 'jobs-v10-lease-expiry-index', 'jobs-v4-controls', 'jobs-v5-waits', 'jobs-v6-wait-index', 'jobs-v7-retries', 'jobs-v8-failure-reason', 'jobs-v9-local-output');
                PRAGMA user_version = 3;
                """)
        }
        let migrated = try JobStore(root: fixture.root, clock: { clock.now() })
        let page = try await migrated.registeredJobs()
        let record = try #require(page.jobs.first)
        #expect(record.id == job.id && record.state == .running)
        #expect(record.checkpoint == checkpoint && record.checkpointRevision == 1)
        #expect(try await migrated.requestPause(job.id) == .pauseRequested)
        #expect(try await migrated.acknowledgePause(lease, expectedRevision: 1))
    }

    @Test func waitSurvivesReopenAndStaleWakeCannotReleaseLaterAttempt() async throws {
        let fixture = try ControlFixture()
        defer { fixture.remove() }
        let store = try JobStore(root: fixture.root, clock: { Date(timeIntervalSince1970: 1_000) })
        let job = try await store.enqueue(identity())
        let candidate = try await store.claim(job.id, duration: 10)
        let lease = try #require(candidate)
        let checkpoint = JobCheckpoint(cursor: "saved", completedUnits: 1)
        #expect(try await store.saveCheckpoint(checkpoint, for: lease, expectedRevision: 0) == 1)
        #expect(!(try await store.wait(lease, reason: .network, expectedRevision: 0)))
        #expect(try await store.wait(lease, reason: .network, expectedRevision: 1))
        #expect(try await store.claim(job.id, duration: 10) == nil)
        #expect(!(try await store.requeueWaiting(job.id, reason: .model, expectedGeneration: lease.generation)))
        let reopened = try JobStore(root: fixture.root, clock: { Date(timeIntervalSince1970: 1_000) })
        let reopenedPage = try await reopened.registeredJobs()
        let saved = try #require(reopenedPage.jobs.first)
        #expect(saved.state == .waitingForNetwork && saved.generation == lease.generation && saved.checkpoint == checkpoint)
        #expect(try await reopened.requeueWaiting(job.id, reason: .network, expectedGeneration: saved.generation))
        let nextCandidate = try await reopened.claim(job.id, duration: 10)
        let next = try #require(nextCandidate)
        #expect(try await reopened.wait(next, reason: .network, expectedRevision: 1))
        #expect(!(try await reopened.requeueWaiting(job.id, reason: .network, expectedGeneration: lease.generation)))
        #expect(try await reopened.requestPause(job.id) == .paused)
        #expect(!(try await reopened.requeueWaiting(job.id, reason: .network, expectedGeneration: next.generation)))
        #expect(try await reopened.resume(job.id) == .queued)
    }

    @Test func reconciliationIsBoundedAndHonorsCurrentState() async throws {
        let fixture = try ControlFixture()
        defer { fixture.remove() }
        let store = try JobStore(root: fixture.root, clock: { Date(timeIntervalSince1970: 1_000) })
        let network = try await store.enqueue(identity(chunk: "network"))
        let model = try await store.enqueue(identity(chunk: "model"))
        let paused = try await store.enqueue(identity(chunk: "paused"))
        for (job, reason) in [(network, JobWaitReason.network), (model, .model), (paused, .network)] {
            let candidate = try await store.claim(job.id, duration: 10)
            let lease = try #require(candidate)
            #expect(try await store.wait(lease, reason: reason, expectedRevision: 0))
        }
        let networkPage = try await store.registeredWaitingJobs(reason: .network, limit: 1)
        #expect(networkPage.jobs.map(\.id) == [network.id] && networkPage.hasMore)
        let nextNetworkPage = try await store.registeredWaitingJobs(reason: .network, after: networkPage.nextCursor, limit: 1)
        #expect(nextNetworkPage.jobs.map(\.id) == [paused.id] && !nextNetworkPage.hasMore)
        let first = try await JobWaitReconciliation.reconcilePage(store: store, limit: 1) { _, reason in
            reason == .network
        }
        #expect(first.requeued == 1 && first.hasMore)
        let second = try await JobWaitReconciliation.reconcilePage(store: store, after: first.nextCursor, limit: 2) { job, reason in
            if job.id == paused.id { _ = try await store.requestPause(job.id) }
            return reason == .network
        }
        #expect(second.requeued == 0 && !second.hasMore)
        let records = try await store.registeredJobs().jobs
        #expect(records.map(\.state) == [.queued, .waitingForModel, .paused])
        // A fresh pass can revisit a condition that was previously false.
        let third = try await JobWaitReconciliation.reconcilePage(store: store) { _, reason in reason == .model }
        #expect(third.requeued == 1)
        #expect(try await store.registeredJobs().jobs.map(\.state) == [.queued, .queued, .paused])
    }

    @Test func networkEventsOnlyRequeueNetworkWaitsWhenPathIsSatisfied() async throws {
        let fixture = try ControlFixture()
        defer { fixture.remove() }
        let store = try JobStore(root: fixture.root, clock: { Date(timeIntervalSince1970: 1_000) })
        let network = try await store.enqueue(identity(chunk: "network-event"))
        let model = try await store.enqueue(identity(chunk: "model-event"))
        for (job, reason) in [(network, JobWaitReason.network), (model, .model)] {
            let candidate = try await store.claim(job.id, duration: 10)
            let lease = try #require(candidate)
            #expect(try await store.wait(lease, reason: reason, expectedRevision: 0))
        }
        let unavailable = AsyncStream<Void> { continuation in
            continuation.yield(())
            continuation.finish()
        }
        try await NetworkWaitMonitor.consume(store: store, events: unavailable, pathIsSatisfied: { false })
        #expect(try await store.registeredJobs().jobs.map(\.state) == [.waitingForNetwork, .waitingForModel])
        let available = AsyncStream<Void> { continuation in
            continuation.yield(())
            continuation.finish()
        }
        try await NetworkWaitMonitor.consume(store: store, events: available, pathIsSatisfied: { true })
        #expect(try await store.registeredJobs().jobs.map(\.state) == [.queued, .waitingForModel])
    }

    @Test func laterNetworkWaitIsReconsideredWithoutAnotherPathChange() async throws {
        let fixture = try ControlFixture()
        defer { fixture.remove() }
        let store = try JobStore(root: fixture.root, clock: { Date(timeIntervalSince1970: 1_000) })
        let signals = AsyncStream<Void>.makeStream()
        let passes = AsyncStream<Void>.makeStream()
        let task = Task {
            defer { passes.continuation.finish() }
            try await NetworkWaitMonitor.consume(store: store, events: signals.stream, pathIsSatisfied: { true },
                                                 afterPass: { _ = passes.continuation.yield(()) })
        }
        defer { signals.continuation.finish(); task.cancel() }
        var iterator = passes.stream.makeAsyncIterator()
        signals.continuation.yield(())
        let firstPass = await iterator.next()
        #expect(firstPass != nil)
        let later = try await store.enqueue(identity(chunk: "later-network-wait"))
        let candidate = try await store.claim(later.id, duration: 10)
        let lease = try #require(candidate)
        #expect(try await store.wait(lease, reason: .network, expectedRevision: 0))
        #expect(try await store.registeredJobs().jobs.first?.state == .waitingForNetwork)
        // A periodic signal, with no change to the satisfied-path snapshot, starts a new pass.
        signals.continuation.yield(())
        let secondPass = await iterator.next()
        #expect(secondPass != nil)
        #expect(try await store.registeredJobs().jobs.first?.state == .queued)
        signals.continuation.finish()
        try await task.value
    }

    @Test func networkMonitorStopsWhenCancelled() async throws {
        let fixture = try ControlFixture()
        defer { fixture.remove() }
        let store = try JobStore(root: fixture.root)
        let task = Task { try await NetworkWaitMonitor.run(store: store) }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test func pauseAndCancelFenceWaitTransitions() async throws {
        let fixture = try ControlFixture()
        defer { fixture.remove() }
        let store = try JobStore(root: fixture.root, clock: { Date(timeIntervalSince1970: 1_000) })
        let job = try await store.enqueue(identity())
        let candidate = try await store.claim(job.id, duration: 10)
        let lease = try #require(candidate)
        #expect(try await store.requestPause(job.id) == .pauseRequested)
        #expect(!(try await store.wait(lease, reason: .resource, expectedRevision: 0)))
        #expect(try await store.acknowledgePause(lease, expectedRevision: 0))
        #expect(try await store.resume(job.id) == .queued)
        let nextCandidate = try await store.claim(job.id, duration: 10)
        let next = try #require(nextCandidate)
        #expect(try await store.wait(next, reason: .model, expectedRevision: 0))
        #expect(try await store.cancel(job.id) == .cancelled)
        #expect(!(try await store.requeueWaiting(job.id, reason: .model, expectedGeneration: next.generation)))
    }

    @Test func classifiedFailureIsRetainedAndReplacedWithoutStaleWrites() async throws {
        let fixture = try ControlFixture()
        defer { fixture.remove() }
        let clock = ControlClock(1_000)
        let store = try JobStore(root: fixture.root, clock: { clock.now() })
        let job = try await store.enqueue(identity(chunk: "classified-failure"))
        let candidate = try await store.claim(job.id, duration: 10)
        let lease = try #require(candidate)
        #expect(try await store.recordFailure(lease, disposition: .transient, reason: .networkUnavailable,
                                              expectedRevision: 0) == .failedRetryable)
        let reopened = try JobStore(root: fixture.root, clock: { clock.now() })
        var page = try await reopened.registeredJobs()
        #expect(page.jobs.first?.failureReason == .networkUnavailable)
        clock.set(1_030)
        #expect(try await reopened.requeueDueRetries() == 1)
        let nextCandidate = try await reopened.claim(job.id, duration: 10)
        let next = try #require(nextCandidate)
        #expect(try await reopened.recordFailure(lease, disposition: .terminal, reason: .storageUnavailable,
                                                 expectedRevision: 0) == nil)
        #expect(try await reopened.recordFailure(next, disposition: .terminal, reason: .authentication,
                                                 expectedRevision: 0) == .failedTerminal)
        page = try await reopened.registeredJobs()
        #expect(page.jobs.first?.failureReason == .authentication && page.jobs.first?.failureCount == 2)
        #expect(try await reopened.retryTerminal(job.id, expectedGeneration: next.generation, expectedFailureCount: 2))
        page = try await reopened.registeredJobs()
        #expect(page.jobs.first?.state == .queued && page.jobs.first?.failureReason == .authentication)
        let lastCandidate = try await reopened.claim(job.id, duration: 10)
        let last = try #require(lastCandidate)
        #expect(try await reopened.recordFailure(last, disposition: .terminal, expectedRevision: 0) == .failedTerminal)
        page = try await reopened.registeredJobs()
        #expect(page.jobs.first?.failureReason == nil && page.jobs.first?.failureCount == 3)
    }

    @Test(arguments: JobFailureReason.allCases)
    func eachFailureCategoryRoundTrips(_ reason: JobFailureReason) async throws {
        let fixture = try ControlFixture()
        defer { fixture.remove() }
        let store = try JobStore(root: fixture.root, clock: { Date(timeIntervalSince1970: 1_000) })
        let job = try await store.enqueue(identity(chunk: "category-roundtrip"))
        let candidate = try await store.claim(job.id, duration: 10)
        let lease = try #require(candidate)
        #expect(try await store.recordFailure(lease, disposition: .terminal, reason: reason,
                                              expectedRevision: 0) == .failedTerminal)
        let reopened = try JobStore(root: fixture.root, clock: { Date(timeIntervalSince1970: 1_000) })
        #expect(try await reopened.registeredJobs().jobs.first?.failureReason == reason)
    }

    @Test func invalidFailureCategoryIsRejectedWithoutReplacingJob() async throws {
        let fixture = try ControlFixture()
        defer { fixture.remove() }
        let store = try JobStore(root: fixture.root, clock: { Date(timeIntervalSince1970: 1_000) })
        let job = try await store.enqueue(identity(chunk: "invalid-category"))
        let candidate = try await store.claim(job.id, duration: 10)
        let lease = try #require(candidate)
        #expect(try await store.recordFailure(lease, disposition: .terminal, reason: .invalidOutput,
                                              expectedRevision: 0) == .failedTerminal)
        let db = try DatabaseQueue(path: fixture.root.appendingPathComponent("jobs.sqlite").path)
        try await db.writeWithoutTransaction { db in
            try db.execute(sql: "PRAGMA ignore_check_constraints = ON")
            try db.execute(sql: "UPDATE jobs SET failureReason = 'unrecognized' WHERE id = ?", arguments: [job.id.uuidString])
            try db.execute(sql: "PRAGMA ignore_check_constraints = OFF")
        }
        await #expect(throws: JobStoreError.invalidRecord) { try await store.registeredJobs() }
        let saved = try await db.read { db in
            try String.fetchOne(db, sql: "SELECT failureReason FROM jobs WHERE id = ?", arguments: [job.id.uuidString])
        }
        #expect(saved == "unrecognized")
    }

    @Test func migratesVersionSevenRetryWithoutInventingFailureReason() async throws {
        let fixture = try ControlFixture()
        defer { fixture.remove() }
        let clock = ControlClock(1_000)
        let store = try JobStore(root: fixture.root, clock: { clock.now() })
        let job = try await store.enqueue(identity(chunk: "v7-retry"))
        let candidate = try await store.claim(job.id, duration: 10)
        let lease = try #require(candidate)
        #expect(try await store.recordFailure(lease, disposition: .transient, expectedRevision: 0) == .failedRetryable)
        let db = try DatabaseQueue(path: fixture.root.appendingPathComponent("jobs.sqlite").path)
        try await db.write { db in
            try db.execute(sql: """
                DROP TABLE IF EXISTS job_output_intents;
                DROP TRIGGER IF EXISTS source_fence_job_insert;
                DROP TRIGGER IF EXISTS source_fence_job_update;
                DROP TRIGGER IF EXISTS source_fence_output_insert;
                DROP TRIGGER IF EXISTS source_fence_approval_insert;
                DROP TRIGGER IF EXISTS source_fence_correction_insert;
                DROP TABLE IF EXISTS source_deletion_fences;
                ALTER TABLE jobs DROP COLUMN failureReason;
                DROP TABLE IF EXISTS job_outputs;
                DROP INDEX IF EXISTS jobs_lease_expiry;
                DROP TABLE IF EXISTS speech_approvals;
                DROP TABLE IF EXISTS speech_correction_heads;
                DROP TABLE IF EXISTS speech_corrections;
                DELETE FROM grdb_migrations WHERE identifier IN ('jobs-v17-output-intent-index', 'jobs-v16-output-intents', 'jobs-v15-source-deletion-fences', 'jobs-v14-correction-deletion-generation', 'jobs-v13-speech-correction-heads', 'jobs-v12-speech-corrections', 'jobs-v11-manual-speech-approvals', 'jobs-v10-lease-expiry-index', 'jobs-v8-failure-reason', 'jobs-v9-local-output');
                PRAGMA user_version = 7;
                """)
        }
        let migrated = try JobStore(root: fixture.root, clock: { clock.now() })
        let page = try await migrated.registeredJobs()
        #expect(page.jobs.first?.state == .failedRetryable && page.jobs.first?.failureCount == 1)
        #expect(page.jobs.first?.failureReason == nil && page.jobs.first?.retryAt?.timeIntervalSince1970 == 1_030)
        clock.set(1_030)
        #expect(try await migrated.requeueDueRetries() == 1)
    }

    @Test func retryBackoffSurvivesReopenAndPauseWithoutExceedingBudget() async throws {
        let fixture = try ControlFixture()
        defer { fixture.remove() }
        let clock = ControlClock(1_000)
        let store = try JobStore(root: fixture.root, clock: { clock.now() })
        let job = try await store.enqueue(identity(chunk: "retry-budget"))
        let delays: [TimeInterval] = [30, 60, 120, 240]
        var now: TimeInterval = 1_000
        for attempt in 1...5 {
            clock.set(now)
            let candidate = try await store.claim(job.id, duration: 10)
            let lease = try #require(candidate)
            let next = try await store.recordFailure(lease, disposition: .transient, expectedRevision: 0)
            #expect(next == (attempt == 5 ? .failedTerminal : .failedRetryable))
            #expect(try await store.recordFailure(lease, disposition: .transient, expectedRevision: 0) == nil)
            let reopened = try JobStore(root: fixture.root, clock: { clock.now() })
            let reopenedPage = try await reopened.registeredJobs()
            let saved = try #require(reopenedPage.jobs.first)
            #expect(saved.failureCount == Int64(attempt))
            if attempt == 5 {
                #expect(saved.retryAt == nil && saved.state == .failedTerminal)
                #expect(try await reopened.requeueDueRetries() == 0)
                #expect(try await reopened.claim(job.id, duration: 10) == nil)
                #expect(try await reopened.retryTerminal(job.id, expectedGeneration: saved.generation, expectedFailureCount: 5))
                let manualCandidate = try await reopened.claim(job.id, duration: 10)
                let manualLease = try #require(manualCandidate)
                #expect(try await reopened.recordFailure(manualLease, disposition: .transient, expectedRevision: 0) == .failedTerminal)
                let manualPage = try await reopened.registeredJobs()
                #expect(manualPage.jobs.first?.failureCount == 6 && manualPage.jobs.first?.retryAt == nil)
                break
            }
            let due = now + delays[attempt - 1]
            #expect(saved.retryAt?.timeIntervalSince1970 == due)
            clock.set(due - 1)
            #expect(try await reopened.requeueDueRetries() == 0)
            if attempt == 1 {
                #expect(try await reopened.requestPause(job.id) == .paused)
                clock.set(due)
                #expect(try await reopened.requeueDueRetries() == 0)
                #expect(try await reopened.resume(job.id) == .failedRetryable)
            }
            clock.set(due)
            #expect(try await reopened.requeueDueRetries() == 1)
            #expect(try await reopened.requeueDueRetries() == 0)
            now = due
        }
    }

    @Test func manualTerminalRetryIsFencedAndPreservesFailureHistory() async throws {
        let fixture = try ControlFixture()
        defer { fixture.remove() }
        let clock = ControlClock(1_000)
        let first = try JobStore(root: fixture.root, clock: { clock.now() })
        let second = try JobStore(root: fixture.root, clock: { clock.now() })
        let job = try await first.enqueue(identity(chunk: "manual-terminal-retry"))
        let candidate = try await first.claim(job.id, duration: 10)
        let lease = try #require(candidate)
        let checkpoint = JobCheckpoint(cursor: "retained", completedUnits: 2)
        #expect(try await first.saveCheckpoint(checkpoint, for: lease, expectedRevision: 0) == 1)
        #expect(try await first.recordFailure(lease, disposition: .terminal, expectedRevision: 1) == .failedTerminal)
        #expect(!(try await first.retryTerminal(job.id, expectedGeneration: lease.generation + 1, expectedFailureCount: 1)))
        #expect(!(try await first.retryTerminal(job.id, expectedGeneration: lease.generation, expectedFailureCount: 2)))
        async let requestA = first.retryTerminal(job.id, expectedGeneration: lease.generation, expectedFailureCount: 1)
        async let requestB = second.retryTerminal(job.id, expectedGeneration: lease.generation, expectedFailureCount: 1)
        let results = try await [requestA, requestB]
        #expect(results.filter { $0 }.count == 1)
        let page = try await first.registeredJobs()
        #expect(page.jobs.first?.state == .queued && page.jobs.first?.failureCount == 1)
        #expect(page.jobs.first?.checkpoint == checkpoint && page.jobs.first?.checkpointRevision == 1)
        let nextCandidate = try await first.claim(job.id, duration: 10)
        let next = try #require(nextCandidate)
        #expect(try await first.recordFailure(next, disposition: .terminal, expectedRevision: 1) == .failedTerminal)
        #expect(!(try await first.retryTerminal(job.id, expectedGeneration: lease.generation, expectedFailureCount: 1)))
        #expect(try await first.cancel(job.id) == .cancelled)
        #expect(!(try await first.retryTerminal(job.id, expectedGeneration: next.generation, expectedFailureCount: 2)))
    }

    @Test func retryFailureRejectsStaleLeasesAndHonorsCancellation() async throws {
        let fixture = try ControlFixture()
        defer { fixture.remove() }
        let clock = ControlClock(1_000)
        let store = try JobStore(root: fixture.root, clock: { clock.now() })
        let paused = try await store.enqueue(identity(chunk: "pause-before-failure"))
        let candidate = try await store.claim(paused.id, duration: 10)
        let lease = try #require(candidate)
        #expect(try await store.requestPause(paused.id) == .pauseRequested)
        #expect(try await store.recordFailure(lease, disposition: .transient, expectedRevision: 0) == nil)
        #expect(try await store.acknowledgePause(lease, expectedRevision: 0))
        #expect(try await store.resume(paused.id) == .queued)
        let nextCandidate = try await store.claim(paused.id, duration: 10)
        let nextLease = try #require(nextCandidate)
        #expect(try await store.recordFailure(lease, disposition: .transient, expectedRevision: 0) == nil)
        let checkpoint = JobCheckpoint(cursor: "retained", completedUnits: 1)
        #expect(try await store.saveCheckpoint(checkpoint, for: nextLease, expectedRevision: 0) == 1)
        #expect(try await store.recordFailure(nextLease, disposition: .terminal, expectedRevision: 0) == nil)
        #expect(try await store.recordFailure(nextLease, disposition: .terminal, expectedRevision: 1) == .failedTerminal)
        let cancelled = try await store.enqueue(identity(chunk: "cancel-retry"))
        let cancelledCandidate = try await store.claim(cancelled.id, duration: 10)
        let cancelledLease = try #require(cancelledCandidate)
        #expect(try await store.recordFailure(cancelledLease, disposition: .transient, expectedRevision: 0) == .failedRetryable)
        #expect(try await store.cancel(cancelled.id) == .cancelled)
        clock.set(1_100)
        #expect(try await store.requeueDueRetries() == 0)
        let page = try await store.registeredJobs()
        #expect(page.jobs.map(\.state) == [.failedTerminal, .cancelled])
        #expect(page.jobs.first?.checkpoint == checkpoint)
        #expect(page.jobs.last?.retryAt == nil)
    }

    @Test func expiredOwnerCannotRecordFailure() async throws {
        let fixture = try ControlFixture()
        defer { fixture.remove() }
        let clock = ControlClock(1_000)
        let store = try JobStore(root: fixture.root, clock: { clock.now() })
        let job = try await store.enqueue(identity(chunk: "expired-retry-owner"))
        let candidate = try await store.claim(job.id, duration: 1)
        let lease = try #require(candidate)
        clock.set(1_001)
        #expect(try await store.recordFailure(lease, disposition: .transient, expectedRevision: 0) == nil)
        #expect(try await store.recoverExpiredLeases() == 1)
        let page = try await store.registeredJobs()
        #expect(page.jobs.first?.state == .queued && page.jobs.first?.failureCount == 0)
    }

    @Test func dueRetryBatchesAreBounded() async throws {
        let fixture = try ControlFixture()
        defer { fixture.remove() }
        let clock = ControlClock(1_000)
        let store = try JobStore(root: fixture.root, clock: { clock.now() })
        for index in 0..<3 {
            let job = try await store.enqueue(identity(chunk: "batch-\(index)"))
            let candidate = try await store.claim(job.id, duration: 10)
            let lease = try #require(candidate)
            #expect(try await store.recordFailure(lease, disposition: .transient, expectedRevision: 0) == .failedRetryable)
        }
        let db = try DatabaseQueue(path: fixture.root.appendingPathComponent("jobs.sqlite").path)
        let plan = try await db.read { db in
            try Row.fetchAll(db, sql: """
                EXPLAIN QUERY PLAN SELECT sequence, id, fingerprint, identity, state, createdAt, generation,
                       leaseToken, leaseExpiresAt, checkpoint, checkpointRevision, failureCount, retryAt, failureReason FROM jobs
                WHERE state = 'failed_retryable' AND retryAt <= ? ORDER BY retryAt, sequence LIMIT ?
                """, arguments: [1_030, 2]).map { try $0.decode(String.self, forColumn: "detail") }
        }
        #expect(plan.contains { $0.contains("jobs_retry_due") })
        clock.set(1_030)
        #expect(try await store.requeueDueRetries(limit: 2) == 2)
        #expect(try await store.requeueDueRetries(limit: 2) == 1)
        #expect(try await store.requeueDueRetries(limit: 2) == 0)
        #expect(try await store.registeredJobs().jobs.allSatisfy { $0.state == .queued && $0.failureCount == 1 })
    }

    @Test func maintenanceRecoversExpiredLeasesInBatchesAfterReopen() async throws {
        let fixture = try ControlFixture()
        defer { fixture.remove() }
        let clock = ControlClock(1_000)
        let original = try JobStore(root: fixture.root, clock: { clock.now() })
        let running = try await original.enqueue(identity(chunk: "maintenance-running"))
        let pausing = try await original.enqueue(identity(chunk: "maintenance-pausing"))
        let active = try await original.enqueue(identity(chunk: "maintenance-active"))
        let oldCandidate = try await original.claim(running.id, duration: 10)
        let oldLease = try #require(oldCandidate)
        let pauseCandidate = try await original.claim(pausing.id, duration: 10)
        let pauseLease = try #require(pauseCandidate)
        #expect(try await original.claim(active.id, duration: 30) != nil)
        #expect(try await original.requestPause(pausing.id) == .pauseRequested)
        let db = try DatabaseQueue(path: fixture.root.appendingPathComponent("jobs.sqlite").path)
        try await db.write { db in
            try db.execute(sql: """
                DROP TABLE IF EXISTS job_output_intents;
                DROP TRIGGER IF EXISTS source_fence_job_insert;
                DROP TRIGGER IF EXISTS source_fence_job_update;
                DROP TRIGGER IF EXISTS source_fence_output_insert;
                DROP TRIGGER IF EXISTS source_fence_approval_insert;
                DROP TRIGGER IF EXISTS source_fence_correction_insert;
                DROP TABLE IF EXISTS source_deletion_fences;
                DROP INDEX jobs_lease_expiry;
                DROP TABLE IF EXISTS speech_approvals;
                DROP TABLE IF EXISTS speech_correction_heads;
                DROP TABLE IF EXISTS speech_corrections;
                DELETE FROM grdb_migrations WHERE identifier IN ('jobs-v17-output-intent-index', 'jobs-v16-output-intents', 'jobs-v15-source-deletion-fences', 'jobs-v14-correction-deletion-generation', 'jobs-v13-speech-correction-heads', 'jobs-v12-speech-corrections', 'jobs-v10-lease-expiry-index', 'jobs-v11-manual-speech-approvals');
                PRAGMA user_version = 9;
                """)
        }
        let store = try JobStore(root: fixture.root, clock: { clock.now() })
        let plan = try await db.read { db in
            try Row.fetchAll(db, sql: """
                EXPLAIN QUERY PLAN SELECT sequence, id, fingerprint, identity, state, createdAt, generation,
                       leaseToken, leaseExpiresAt, checkpoint, checkpointRevision, failureCount, retryAt, failureReason FROM jobs INDEXED BY jobs_lease_expiry
                WHERE state IN ('running', 'pause_requested') AND leaseExpiresAt <= ?
                ORDER BY leaseExpiresAt, sequence LIMIT ?
                """, arguments: [1_011, 1]).map { try $0.decode(String.self, forColumn: "detail") }
        }
        #expect(plan.contains { $0.contains("jobs_lease_expiry") })
        #expect(!plan.contains { $0.contains("TEMP B-TREE") })
        clock.set(1_011)
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await store.recoverExpiredLeases(limit: 1)
        }
        await #expect(throws: CancellationError.self) { try await cancelled.value }
        let beforeRecovery = try await store.registeredJobs().jobs
        #expect(beforeRecovery.first { $0.id == running.id }?.state == .running)
        let signals = AsyncStream<Void>.makeStream()
        let passes = AsyncStream<Int>.makeStream()
        let task = Task {
            defer { passes.continuation.finish() }
            try await RetryWaitMonitor.consume(store: store, events: signals.stream, limit: 1,
                                               afterPass: { _ = passes.continuation.yield($0) })
        }
        defer { signals.continuation.finish(); task.cancel() }
        var iterator = passes.stream.makeAsyncIterator()
        signals.continuation.yield(())
        _ = await iterator.next()
        var jobs = try await store.registeredJobs().jobs
        #expect(jobs.first { $0.id == pausing.id }?.state == .pauseRequested)
        #expect(jobs.first { $0.id == running.id }?.state == .queued)
        signals.continuation.yield(())
        _ = await iterator.next()
        jobs = try await store.registeredJobs().jobs
        #expect(jobs.first { $0.id == running.id }?.state == .queued)
        #expect(jobs.first { $0.id == pausing.id }?.state == .paused)
        #expect(jobs.first { $0.id == active.id }?.state == .running)
        #expect(!(try await original.release(oldLease)))
        #expect(!(try await original.acknowledgePause(pauseLease, expectedRevision: 0)))
        signals.continuation.finish()
        try await task.value
    }

    @Test func retryMonitorProcessesBoundedDueWorkAndRespectsPauseAndCancel() async throws {
        let fixture = try ControlFixture()
        defer { fixture.remove() }
        let clock = ControlClock(1_000)
        let store = try JobStore(root: fixture.root, clock: { clock.now() })
        var jobs: [UUID] = []
        for index in 0..<5 {
            let job = try await store.enqueue(identity(chunk: "monitor-retry-\(index)"))
            jobs.append(job.id)
            let candidate = try await store.claim(job.id, duration: 10)
            let lease = try #require(candidate)
            #expect(try await store.recordFailure(lease, disposition: .transient, expectedRevision: 0) == .failedRetryable)
        }
        #expect(try await store.requestPause(jobs[0]) == .paused)
        #expect(try await store.cancel(jobs[1]) == .cancelled)
        let signals = AsyncStream<Void>.makeStream()
        let passes = AsyncStream<Int>.makeStream()
        let task = Task {
            defer { passes.continuation.finish() }
            try await RetryWaitMonitor.consume(store: store, events: signals.stream, limit: 2,
                                               afterPass: { _ = passes.continuation.yield($0) })
        }
        defer { signals.continuation.finish(); task.cancel() }
        var iterator = passes.stream.makeAsyncIterator()
        signals.continuation.yield(())
        let beforeDue = await iterator.next()
        #expect(beforeDue == 0)
        clock.set(1_030)
        signals.continuation.yield(())
        let firstBatch = await iterator.next()
        #expect(firstBatch == 2)
        signals.continuation.yield(())
        let secondBatch = await iterator.next()
        #expect(secondBatch == 1)
        let page = try await store.registeredJobs()
        #expect(page.jobs.map(\.state) == [.paused, .cancelled, .queued, .queued, .queued])
        #expect(try await store.resume(jobs[0]) == .failedRetryable)
        signals.continuation.yield(())
        let resumed = await iterator.next()
        #expect(resumed == 1)
        #expect(try await store.registeredJobs().jobs.first?.state == .queued)
        signals.continuation.finish()
        try await task.value
    }

    @Test func retryMonitorRunsInitialTimerSignal() async throws {
        let fixture = try ControlFixture()
        defer { fixture.remove() }
        let clock = ControlClock(1_000)
        let store = try JobStore(root: fixture.root, clock: { clock.now() })
        let job = try await store.enqueue(identity(chunk: "real-retry-timer"))
        let candidate = try await store.claim(job.id, duration: 10)
        let lease = try #require(candidate)
        #expect(try await store.recordFailure(lease, disposition: .transient, expectedRevision: 0) == .failedRetryable)
        let abandoned = try await store.enqueue(identity(chunk: "real-recovery-timer"))
        let abandonedCandidate = try await store.claim(abandoned.id, duration: 10)
        let abandonedLease = try #require(abandonedCandidate)
        clock.set(1_030)
        let task = Task { try await RetryWaitMonitor.run(store: store) }
        defer { task.cancel() }
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        var ready = false
        while ContinuousClock.now < deadline {
            let jobs = try await store.registeredJobs().jobs
            ready = jobs.first { $0.id == job.id }?.state == .queued && jobs.first { $0.id == abandoned.id }?.state == .queued
            if ready { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(ready)
        #expect(!(try await store.release(abandonedLease)))
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test func retryMonitorStopsWhenCancelled() async throws {
        let fixture = try ControlFixture()
        defer { fixture.remove() }
        let store = try JobStore(root: fixture.root)
        let task = Task { try await RetryWaitMonitor.run(store: store) }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test func migratesVersionSixWithoutLosingActiveLease() async throws {
        let fixture = try ControlFixture()
        defer { fixture.remove() }
        let clock = ControlClock(1_000)
        let store = try JobStore(root: fixture.root, clock: { clock.now() })
        let job = try await store.enqueue(identity(chunk: "v6-lease"))
        let candidate = try await store.claim(job.id, duration: 10)
        let lease = try #require(candidate)
        let db = try DatabaseQueue(path: fixture.root.appendingPathComponent("jobs.sqlite").path)
        try await db.write { db in
            try db.execute(sql: """
                DROP TABLE IF EXISTS job_output_intents;
                DROP TRIGGER IF EXISTS source_fence_job_insert;
                DROP TRIGGER IF EXISTS source_fence_job_update;
                DROP TRIGGER IF EXISTS source_fence_output_insert;
                DROP TRIGGER IF EXISTS source_fence_approval_insert;
                DROP TRIGGER IF EXISTS source_fence_correction_insert;
                DROP TABLE IF EXISTS source_deletion_fences;
                ALTER TABLE jobs RENAME TO jobs_v7;
                CREATE TABLE jobs (
                    sequence INTEGER PRIMARY KEY AUTOINCREMENT, id TEXT UNIQUE NOT NULL,
                    fingerprint TEXT UNIQUE NOT NULL, identity BLOB NOT NULL,
                    state TEXT NOT NULL CHECK (state IN ('queued', 'running', 'pause_requested', 'paused', 'cancelled',
                        'waiting_for_resource', 'waiting_for_network', 'waiting_for_model')),
                    createdAt DOUBLE NOT NULL, generation INTEGER NOT NULL DEFAULT 0 CHECK (generation >= 0),
                    leaseToken TEXT, leaseExpiresAt DOUBLE, checkpoint BLOB,
                    checkpointRevision INTEGER NOT NULL DEFAULT 0 CHECK (checkpointRevision >= 0),
                    CHECK ((state IN ('queued', 'paused', 'cancelled', 'waiting_for_resource', 'waiting_for_network', 'waiting_for_model')
                               AND leaseToken IS NULL AND leaseExpiresAt IS NULL) OR
                           (state IN ('running', 'pause_requested') AND leaseToken IS NOT NULL AND leaseExpiresAt IS NOT NULL AND generation > 0))
                );
                INSERT INTO jobs (sequence, id, fingerprint, identity, state, createdAt, generation, leaseToken, leaseExpiresAt, checkpoint, checkpointRevision)
                    SELECT sequence, id, fingerprint, identity, state, createdAt, generation, leaseToken, leaseExpiresAt, checkpoint, checkpointRevision FROM jobs_v7;
                DROP TABLE jobs_v7;
                CREATE INDEX jobs_state_sequence ON jobs(state, sequence);
                DROP TABLE IF EXISTS job_outputs;
                DROP INDEX IF EXISTS jobs_lease_expiry;
                DROP TABLE IF EXISTS speech_approvals;
                DROP TABLE IF EXISTS speech_correction_heads;
                DROP TABLE IF EXISTS speech_corrections;
                DELETE FROM grdb_migrations WHERE identifier IN ('jobs-v17-output-intent-index', 'jobs-v16-output-intents', 'jobs-v15-source-deletion-fences', 'jobs-v14-correction-deletion-generation', 'jobs-v13-speech-correction-heads', 'jobs-v12-speech-corrections', 'jobs-v11-manual-speech-approvals', 'jobs-v10-lease-expiry-index', 'jobs-v7-retries', 'jobs-v8-failure-reason', 'jobs-v9-local-output');
                PRAGMA user_version = 6;
                """)
        }
        let reopened = try JobStore(root: fixture.root, clock: { clock.now() })
        let page = try await reopened.registeredJobs()
        #expect(page.jobs.first?.state == .running && page.jobs.first?.failureCount == 0)
        #expect(try await reopened.recordFailure(lease, disposition: .transient, expectedRevision: 0) == .failedRetryable)
    }

    @Test func migratesVersionFiveWaitsAndAddsIndex() async throws {
        let fixture = try ControlFixture()
        defer { fixture.remove() }
        let store = try JobStore(root: fixture.root, clock: { Date(timeIntervalSince1970: 1_000) })
        let job = try await store.enqueue(identity(chunk: "version-five-wait"))
        let candidate = try await store.claim(job.id, duration: 10)
        let lease = try #require(candidate)
        #expect(try await store.wait(lease, reason: .network, expectedRevision: 0))
        let db = try DatabaseQueue(path: fixture.root.appendingPathComponent("jobs.sqlite").path)
        try await db.write { db in
            try db.execute(sql: """
                DROP TABLE IF EXISTS job_output_intents;
                DROP TRIGGER IF EXISTS source_fence_job_insert;
                DROP TRIGGER IF EXISTS source_fence_job_update;
                DROP TRIGGER IF EXISTS source_fence_output_insert;
                DROP TRIGGER IF EXISTS source_fence_approval_insert;
                DROP TRIGGER IF EXISTS source_fence_correction_insert;
                DROP TABLE IF EXISTS source_deletion_fences;
                DROP INDEX jobs_state_sequence;
                DROP TABLE IF EXISTS job_outputs;
                DROP INDEX IF EXISTS jobs_lease_expiry;
                DROP TABLE IF EXISTS speech_approvals;
                DROP TABLE IF EXISTS speech_correction_heads;
                DROP TABLE IF EXISTS speech_corrections;
                DELETE FROM grdb_migrations WHERE identifier IN ('jobs-v17-output-intent-index', 'jobs-v16-output-intents', 'jobs-v15-source-deletion-fences', 'jobs-v14-correction-deletion-generation', 'jobs-v13-speech-correction-heads', 'jobs-v12-speech-corrections', 'jobs-v11-manual-speech-approvals', 'jobs-v10-lease-expiry-index', 'jobs-v6-wait-index', 'jobs-v7-retries', 'jobs-v8-failure-reason', 'jobs-v9-local-output');
                PRAGMA user_version = 5;
                """)
        }
        let migrated = try JobStore(root: fixture.root, clock: { Date(timeIntervalSince1970: 1_000) })
        let page = try await migrated.registeredWaitingJobs(reason: .network)
        #expect(page.jobs.map(\.id) == [job.id])
        #expect(page.jobs.first?.generation == lease.generation)
        let index = try await db.read { db in
            try String.fetchOne(db, sql: "SELECT name FROM sqlite_master WHERE type = 'index' AND name = 'jobs_state_sequence'")
        }
        #expect(index == "jobs_state_sequence")
        let plan = try await db.read { db in
            try Row.fetchAll(db, sql: "EXPLAIN QUERY PLAN SELECT sequence, id, fingerprint, identity, state, createdAt, generation, leaseToken, leaseExpiresAt, checkpoint, checkpointRevision, failureCount, retryAt, failureReason FROM jobs WHERE state = ? AND sequence > ? ORDER BY sequence LIMIT ?",
                             arguments: [JobWaitReason.network.rawValue, 0, 101])
                .map { try $0.decode(String.self, forColumn: "detail") }
        }
        #expect(plan.contains { $0.contains("jobs_state_sequence") })
    }

    @Test func migratesVersionFourWithActiveLeaseAndCheckpoint() async throws {
        let fixture = try ControlFixture()
        defer { fixture.remove() }
        let store = try JobStore(root: fixture.root, clock: { Date(timeIntervalSince1970: 1_000) })
        let job = try await store.enqueue(identity())
        let candidate = try await store.claim(job.id, duration: 10)
        let lease = try #require(candidate)
        let checkpoint = JobCheckpoint(cursor: "saved", completedUnits: 1)
        #expect(try await store.saveCheckpoint(checkpoint, for: lease, expectedRevision: 0) == 1)
        let db = try DatabaseQueue(path: fixture.root.appendingPathComponent("jobs.sqlite").path)
        try await db.write { db in
            try db.execute(sql: """
                DROP TABLE IF EXISTS job_output_intents;
                DROP TRIGGER IF EXISTS source_fence_job_insert;
                DROP TRIGGER IF EXISTS source_fence_job_update;
                DROP TRIGGER IF EXISTS source_fence_output_insert;
                DROP TRIGGER IF EXISTS source_fence_approval_insert;
                DROP TRIGGER IF EXISTS source_fence_correction_insert;
                DROP TABLE IF EXISTS source_deletion_fences;
                ALTER TABLE jobs RENAME TO jobs_v5;
                CREATE TABLE jobs (
                    sequence INTEGER PRIMARY KEY AUTOINCREMENT,
                    id TEXT UNIQUE NOT NULL, fingerprint TEXT UNIQUE NOT NULL, identity BLOB NOT NULL,
                    state TEXT NOT NULL CHECK (state IN ('queued', 'running', 'pause_requested', 'paused', 'cancelled')),
                    createdAt DOUBLE NOT NULL, generation INTEGER NOT NULL DEFAULT 0 CHECK (generation >= 0),
                    leaseToken TEXT, leaseExpiresAt DOUBLE, checkpoint BLOB,
                    checkpointRevision INTEGER NOT NULL DEFAULT 0 CHECK (checkpointRevision >= 0),
                    CHECK ((state IN ('queued', 'paused', 'cancelled') AND leaseToken IS NULL AND leaseExpiresAt IS NULL) OR
                           (state IN ('running', 'pause_requested') AND leaseToken IS NOT NULL AND leaseExpiresAt IS NOT NULL AND generation > 0))
                );
                INSERT INTO jobs (sequence, id, fingerprint, identity, state, createdAt, generation,
                                  leaseToken, leaseExpiresAt, checkpoint, checkpointRevision)
                    SELECT sequence, id, fingerprint, identity, state, createdAt, generation,
                           leaseToken, leaseExpiresAt, checkpoint, checkpointRevision FROM jobs_v5;
                DROP TABLE jobs_v5;
                DROP TABLE IF EXISTS job_outputs;
                DROP INDEX IF EXISTS jobs_lease_expiry;
                DROP TABLE IF EXISTS speech_approvals;
                DROP TABLE IF EXISTS speech_correction_heads;
                DROP TABLE IF EXISTS speech_corrections;
                DELETE FROM grdb_migrations WHERE identifier IN ('jobs-v17-output-intent-index', 'jobs-v16-output-intents', 'jobs-v15-source-deletion-fences', 'jobs-v14-correction-deletion-generation', 'jobs-v13-speech-correction-heads', 'jobs-v12-speech-corrections', 'jobs-v11-manual-speech-approvals', 'jobs-v10-lease-expiry-index', 'jobs-v5-waits', 'jobs-v6-wait-index', 'jobs-v7-retries', 'jobs-v8-failure-reason', 'jobs-v9-local-output');
                PRAGMA user_version = 4;
                """)
        }
        let migrated = try JobStore(root: fixture.root, clock: { Date(timeIntervalSince1970: 1_000) })
        let migratedPage = try await migrated.registeredJobs()
        let saved = try #require(migratedPage.jobs.first)
        #expect(saved.id == job.id && saved.state == .running && saved.checkpoint == checkpoint)
        #expect(try await migrated.wait(lease, reason: .resource, expectedRevision: 1))
    }

    private func identity(chunk: String? = nil) -> JobIdentity {
        JobIdentity(inputs: [JobInput(assetID: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!,
                                      sha256: String(repeating: "0", count: 64))],
                    stage: "transcribe", chunk: chunk, scopeID: "scope", settingsRevision: "settings1",
                    policyRevision: "policy1", authorizationRevision: "authorization1", providerID: "local",
                    accountReference: "account-none", tenantReference: "tenant-none", pipelineVersion: "pipeline1",
                    configurationSHA256: String(repeating: "2", count: 64), runtimeID: "runtime", runtimeVersion: "runtime1",
                    modelID: "model", modelVersion: "model1", promptID: "prompt", promptVersion: "prompt1",
                    outputSchemaID: "schema", outputSchemaVersion: "schema1")
    }
}

private final class ControlClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value: TimeInterval
    init(_ value: TimeInterval) { self.value = value }
    func set(_ value: TimeInterval) { lock.withLock { self.value = value } }
    func now() -> Date { lock.withLock { Date(timeIntervalSince1970: value) } }
}

private struct ControlFixture {
    let base: URL
    var root: URL { base.appendingPathComponent("private-library", isDirectory: true) }
    init() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("RecollectControls-\(UUID())")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
    }
    func remove() { try? FileManager.default.removeItem(at: base) }
}
