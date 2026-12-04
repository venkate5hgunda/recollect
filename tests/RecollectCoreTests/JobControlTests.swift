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
                DELETE FROM grdb_migrations WHERE identifier = 'jobs-v4-controls';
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
