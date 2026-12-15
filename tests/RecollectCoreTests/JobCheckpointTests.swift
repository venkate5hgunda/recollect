import Foundation
import GRDB
import Testing
@testable import RecollectCore

struct JobCheckpointTests {
    @Test func checkpointPersistsAndRejectsStaleRevisionOrBackwardProgress() async throws {
        let fixture = try CheckpointFixture()
        defer { fixture.remove() }
        let clock = CheckpointClock(1_000)
        let store = try JobStore(root: fixture.root, clock: { clock.now() })
        let job = try await store.enqueue(identity())
        let candidate = try await store.claim(job.id, duration: 10)
        let lease = try #require(candidate)
        let first = JobCheckpoint(cursor: "chunk-1", completedUnits: 3, totalUnits: 10)
        #expect(try await store.saveCheckpoint(first, for: lease, expectedRevision: 0) == 1)
        #expect(try await store.saveCheckpoint(first, for: lease, expectedRevision: 0) == nil)
        let backwards = JobCheckpoint(cursor: "old", completedUnits: 2, totalUnits: 10)
        await #expect(throws: JobStoreError.invalidCheckpoint) {
            try await store.saveCheckpoint(backwards, for: lease, expectedRevision: 1)
        }
        let next = JobCheckpoint(cursor: "chunk-2", completedUnits: 5, totalUnits: 12)
        #expect(try await store.saveCheckpoint(next, for: lease, expectedRevision: 1) == 2)
        let reopened = try JobStore(root: fixture.root, clock: { clock.now() })
        let page = try await reopened.registeredJobs()
        let saved = try #require(page.jobs.first)
        #expect(saved.checkpoint == next && saved.checkpointRevision == 2)
    }

    @Test func expiredOwnerCannotOverwriteCheckpointAfterReclaim() async throws {
        let fixture = try CheckpointFixture()
        defer { fixture.remove() }
        let clock = CheckpointClock(1_000)
        let first = try JobStore(root: fixture.root, clock: { clock.now() })
        let second = try JobStore(root: fixture.root, clock: { clock.now() })
        let job = try await first.enqueue(identity())
        let oldCandidate = try await first.claim(job.id, duration: 10)
        let old = try #require(oldCandidate)
        let initial = JobCheckpoint(cursor: "one", completedUnits: 1)
        #expect(try await first.saveCheckpoint(initial, for: old, expectedRevision: 0) == 1)
        clock.set(1_010)
        #expect(try await first.saveCheckpoint(JobCheckpoint(cursor: "expired", completedUnits: 2),
                                               for: old, expectedRevision: 1) == nil)
        let currentCandidate = try await second.claim(job.id, duration: 10)
        let current = try #require(currentCandidate)
        let next = JobCheckpoint(cursor: "two", completedUnits: 2)
        #expect(try await first.saveCheckpoint(next, for: old, expectedRevision: 1) == nil)
        #expect(try await second.saveCheckpoint(next, for: current, expectedRevision: 1) == 2)
        #expect(try await second.release(current))
        let page = try await first.registeredJobs()
        let saved = try #require(page.jobs.first)
        #expect(saved.state == .queued && saved.checkpoint == next && saved.checkpointRevision == 2)
    }

    @Test func concurrentCheckpointWritesWithOneRevisionHaveOneWinner() async throws {
        let fixture = try CheckpointFixture()
        defer { fixture.remove() }
        let clock = CheckpointClock(1_000)
        let first = try JobStore(root: fixture.root, clock: { clock.now() })
        let second = try JobStore(root: fixture.root, clock: { clock.now() })
        let job = try await first.enqueue(identity())
        let candidate = try await first.claim(job.id, duration: 10)
        let lease = try #require(candidate)
        let a = JobCheckpoint(cursor: "a", completedUnits: 1)
        let b = JobCheckpoint(cursor: "b", completedUnits: 1)
        async let resultA = first.saveCheckpoint(a, for: lease, expectedRevision: 0)
        async let resultB = second.saveCheckpoint(b, for: lease, expectedRevision: 0)
        let (one, two) = try await (resultA, resultB)
        #expect([one, two].compactMap { $0 } == [1])
        let page = try await first.registeredJobs()
        let saved = try #require(page.jobs.first)
        #expect(saved.checkpointRevision == 1 && (saved.checkpoint == a || saved.checkpoint == b))
    }

    @Test func invalidCheckpointAndMalformedStoredDataFailWithoutDeletion() async throws {
        let fixture = try CheckpointFixture()
        defer { fixture.remove() }
        let store = try JobStore(root: fixture.root, clock: { Date(timeIntervalSince1970: 1_000) })
        let job = try await store.enqueue(identity())
        let candidate = try await store.claim(job.id, duration: 10)
        let lease = try #require(candidate)
        for invalid in [JobCheckpoint(cursor: "", completedUnits: 0),
                        JobCheckpoint(cursor: "has space", completedUnits: 0),
                        JobCheckpoint(cursor: "é", completedUnits: 0),
                        JobCheckpoint(cursor: String(repeating: "a", count: 513), completedUnits: 0),
                        JobCheckpoint(cursor: "a", completedUnits: -1),
                        JobCheckpoint(cursor: "a", completedUnits: 2, totalUnits: 1)] {
            await #expect(throws: JobStoreError.invalidCheckpoint) {
                try await store.saveCheckpoint(invalid, for: lease, expectedRevision: 0)
            }
        }
        await #expect(throws: JobStoreError.invalidQuery) {
            try await store.saveCheckpoint(JobCheckpoint(cursor: "a", completedUnits: 0), for: lease, expectedRevision: -1)
        }
        let db = try DatabaseQueue(path: fixture.root.appendingPathComponent("jobs.sqlite").path)
        try await db.write { db in try db.execute(sql: "UPDATE jobs SET checkpoint = X'7B', checkpointRevision = 1") }
        await #expect(throws: JobStoreError.invalidRecord) { try await store.registeredJobs() }
        let future = Data(#"{"version":2,"checkpoint":{"cursor":"a","completedUnits":0}}"#.utf8)
        try await db.write { db in try db.execute(sql: "UPDATE jobs SET checkpoint = ?", arguments: [future]) }
        await #expect(throws: JobStoreError.invalidRecord) { try await store.registeredJobs() }
        let count = try await db.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM jobs") }
        #expect(count == 1)
    }

    @Test func migratesVersionTwoWithoutLosingAnActiveLease() async throws {
        let fixture = try CheckpointFixture()
        defer { fixture.remove() }
        let clock = CheckpointClock(1_000)
        let original = try JobStore(root: fixture.root, clock: { clock.now() })
        let job = try await original.enqueue(identity())
        let candidate = try await original.claim(job.id, duration: 10)
        let lease = try #require(candidate)
        // Reconstruct the exact v2 table/ledger while preserving the live v2 lease.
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
                    CHECK ((state = 'queued' AND leaseToken IS NULL AND leaseExpiresAt IS NULL) OR
                           (state = 'running' AND leaseToken IS NOT NULL AND leaseExpiresAt IS NOT NULL AND generation > 0))
                );
                INSERT INTO jobs (sequence, id, fingerprint, identity, state, createdAt, generation, leaseToken, leaseExpiresAt)
                    SELECT sequence, id, fingerprint, identity, state, createdAt, generation, leaseToken, leaseExpiresAt FROM jobs_v4;
                DROP TABLE jobs_v4;
                DROP TABLE IF EXISTS job_outputs;
                DROP TABLE IF EXISTS speech_correction_heads;
                DROP TABLE IF EXISTS speech_corrections;
                DELETE FROM grdb_migrations WHERE identifier IN ('jobs-v17-output-intent-index', 'jobs-v16-output-intents', 'jobs-v15-source-deletion-fences', 'jobs-v14-correction-deletion-generation', 'jobs-v13-speech-correction-heads', 'jobs-v12-speech-corrections', 'jobs-v3-checkpoints', 'jobs-v4-controls', 'jobs-v5-waits', 'jobs-v6-wait-index', 'jobs-v7-retries', 'jobs-v8-failure-reason', 'jobs-v9-local-output');
                PRAGMA user_version = 2;
                """)
        }
        let migrated = try JobStore(root: fixture.root, clock: { clock.now() })
        let page = try await migrated.registeredJobs()
        let saved = try #require(page.jobs.first)
        #expect(saved.id == job.id && saved.state == .running)
        #expect(saved.checkpoint == nil && saved.checkpointRevision == 0)
        #expect(try await migrated.saveCheckpoint(JobCheckpoint(cursor: "resume", completedUnits: 1),
                                                 for: lease, expectedRevision: 0) == 1)
    }

    private func identity() -> JobIdentity {
        JobIdentity(inputs: [JobInput(assetID: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!,
                                      sha256: String(repeating: "0", count: 64))],
                    stage: "transcribe", chunk: nil, scopeID: "scope", settingsRevision: "settings1",
                    policyRevision: "policy1", authorizationRevision: "authorization1", providerID: "local",
                    accountReference: "account-none", tenantReference: "tenant-none", pipelineVersion: "pipeline1",
                    configurationSHA256: String(repeating: "2", count: 64), runtimeID: "runtime", runtimeVersion: "runtime1",
                    modelID: "model", modelVersion: "model1", promptID: "prompt", promptVersion: "prompt1",
                    outputSchemaID: "schema", outputSchemaVersion: "schema1")
    }
}

private final class CheckpointClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value: TimeInterval
    init(_ value: TimeInterval) { self.value = value }
    func set(_ value: TimeInterval) { lock.withLock { self.value = value } }
    func now() -> Date { lock.withLock { Date(timeIntervalSince1970: value) } }
}

private struct CheckpointFixture {
    let base: URL
    var root: URL { base.appendingPathComponent("private-library", isDirectory: true) }
    init() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("RecollectCheckpoints-\(UUID())")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
    }
    func remove() { try? FileManager.default.removeItem(at: base) }
}
