import Foundation
import GRDB
import Testing
@testable import RecollectCore

struct JobLeaseTests {
    @Test func ownerPauseRejectsExpiredTokensAndChangedCheckpoints() async throws {
        let fixture = try LeaseFixture()
        defer { fixture.remove() }
        let clock = LeaseClock(1_000)
        let first = try JobStore(root: fixture.root, clock: { clock.now() })
        let second = try JobStore(root: fixture.root, clock: { clock.now() })
        let job = try await first.enqueue(identity())
        let oldCandidate = try await first.claim(job.id, duration: 10)
        let old = try #require(oldCandidate)
        clock.set(1_010)
        let currentCandidate = try await second.claim(job.id, duration: 10)
        let current = try #require(currentCandidate)
        #expect(!(try await first.pauseOwned(old, expectedRevision: 0)))
        #expect(try await second.saveCheckpoint(JobCheckpoint(cursor: "one", completedUnits: 1), for: current, expectedRevision: 0) == 1)
        #expect(!(try await first.pauseOwned(current, expectedRevision: 0)))
        #expect(try await first.requestPause(job.id) == .pauseRequested)
        #expect(try await second.pauseOwned(current, expectedRevision: 1))
        #expect(try await first.enqueue(identity()).state == .paused)
        #expect(!(try await second.pauseOwned(current, expectedRevision: 1)))
    }

    @Test func onlyOneOwnerCanClaimAndOtherJobsRemainIndependent() async throws {
        let fixture = try LeaseFixture()
        defer { fixture.remove() }
        let clock = LeaseClock(1_000)
        let first = try JobStore(root: fixture.root, clock: { clock.now() })
        let second = try JobStore(root: fixture.root, clock: { clock.now() })
        let job = try await first.enqueue(identity())
        let other = try await first.enqueue(identity(chunk: "second"))
        #expect(job.workerClaimCount == 0)
        async let a = first.claim(job.id, duration: 10)
        async let b = second.claim(job.id, duration: 10)
        let (claimA, claimB) = try await (a, b)
        let claims = [claimA, claimB].compactMap { $0 }
        #expect(claims.count == 1)
        let lease = try #require(claims.first)
        #expect(lease.generation == 1)
        #expect(try await second.claim(other.id, duration: 10) != nil)
        let existing = try await first.enqueue(identity())
        #expect(existing.id == job.id && existing.state == .running)
        #expect(existing.workerClaimCount == 1 && existing.failureCount == 0)
        #expect(try await first.registeredJobs().jobs.count == 2)
        #expect(try await first.release(lease))
        #expect(!(try await first.release(lease)))
        #expect(try await first.enqueue(identity()).state == .queued)
    }

    @Test func expiredOwnerCannotRenewOrReleaseAfterReclaim() async throws {
        let fixture = try LeaseFixture()
        defer { fixture.remove() }
        let clock = LeaseClock(1_000)
        let first = try JobStore(root: fixture.root, clock: { clock.now() })
        let second = try JobStore(root: fixture.root, clock: { clock.now() })
        let job = try await first.enqueue(identity())
        let oldCandidate = try await first.claim(job.id, duration: 10)
        let old = try #require(oldCandidate)
        clock.set(1_001)
        let renewedCandidate = try await first.renew(old, duration: 1)
        let renewed = try #require(renewedCandidate)
        #expect(renewed.expiresAt == old.expiresAt) // A renewal never shortens a lease.
        #expect(try await first.registeredJobs().jobs.first?.workerClaimCount == 1)
        clock.set(1_010)
        #expect(try await first.renew(renewed, duration: 10) == nil)
        let currentCandidate = try await second.claim(job.id, duration: 10)
        let current = try #require(currentCandidate)
        #expect(current.generation == old.generation + 1 && current.token != old.token)
        #expect(!(try await first.release(old)))
        #expect(try await first.renew(old, duration: 10) == nil)
        #expect(try await second.release(current))
        let reopened = try JobStore(root: fixture.root, clock: { clock.now() })
        let saved = try #require(try await reopened.registeredJobs().jobs.first)
        #expect(saved.workerClaimCount == 2 && saved.failureCount == 0)
    }

    @Test func observedClockRollbackCannotReviveAnExpiredLease() async throws {
        let fixture = try LeaseFixture()
        defer { fixture.remove() }
        let clock = LeaseClock(1_000)
        let store = try JobStore(root: fixture.root, clock: { clock.now() })
        let job = try await store.enqueue(identity())
        let expiredCandidate = try await store.claim(job.id, duration: 10)
        let expired = try #require(expiredCandidate)
        clock.set(1_011)
        #expect(try await store.renew(expired, duration: 10) == nil)
        clock.set(900)
        #expect(!(try await store.release(expired)))
        let reopened = try JobStore(root: fixture.root, clock: { clock.now() })
        #expect(try await reopened.renew(expired, duration: 10) == nil)
        let replacementCandidate = try await reopened.claim(job.id, duration: 10)
        let replacement = try #require(replacementCandidate)
        #expect(replacement.generation == 2)
        #expect(replacement.expiresAt.timeIntervalSince1970 == 1_021)
    }

    @Test func invalidLeaseDurationsDoNotChangeTheJob() async throws {
        let fixture = try LeaseFixture()
        defer { fixture.remove() }
        let store = try JobStore(root: fixture.root, clock: { Date(timeIntervalSince1970: 1_000) })
        let job = try await store.enqueue(identity())
        for duration in [0.0, 0.5, 3_601, .infinity, .nan] {
            await #expect(throws: JobStoreError.invalidLeaseDuration) { try await store.claim(job.id, duration: duration) }
        }
        #expect(try await store.enqueue(identity()).state == .queued)
    }

    @Test func migratesVersionOneWithoutLosingQueuedRequests() async throws {
        let fixture = try LeaseFixture()
        defer { fixture.remove() }
        let originalID = UUID()
        let original = identity()
        try createVersionOneStore(root: fixture.root, id: originalID, identity: original)
        let store = try JobStore(root: fixture.root, clock: { Date(timeIntervalSince1970: 1_000) })
        let jobs = try await store.registeredJobs().jobs
        #expect(jobs.count == 1 && jobs.first?.id == originalID)
        #expect(jobs.first?.identity == original && jobs.first?.state == .queued)
        #expect(jobs.first?.checkpoint == nil && jobs.first?.checkpointRevision == 0)
        #expect(jobs.first?.workerClaimCount == 0)
        #expect(try await store.enqueue(original).id == originalID)
        #expect(try await store.claim(originalID, duration: 10)?.generation == 1)
        let reopened = try JobStore(root: fixture.root)
        #expect(try await reopened.registeredJobs().jobs.first?.state == .running)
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

    private func createVersionOneStore(root: URL, id: UUID, identity: JobIdentity) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let path = root.appendingPathComponent("jobs.sqlite").path
        let db = try DatabaseQueue(path: path)
        var migrator = DatabaseMigrator()
        migrator.registerMigration("jobs-v1") { db in
            try db.execute(sql: """
                PRAGMA application_id = 0x52434A42;
                PRAGMA user_version = 1;
                CREATE TABLE jobs (
                    sequence INTEGER PRIMARY KEY AUTOINCREMENT,
                    id TEXT UNIQUE NOT NULL, fingerprint TEXT UNIQUE NOT NULL,
                    identity BLOB NOT NULL, state TEXT NOT NULL CHECK (state = 'queued'),
                    createdAt DOUBLE NOT NULL
                );
                """)
        }
        try migrator.migrate(db)
        let encoded = try JSONEncoder().encode(identity)
        let fingerprint = try identity.fingerprint()
        try db.write { db in
            try db.execute(sql: "INSERT INTO jobs (id, fingerprint, identity, state, createdAt) VALUES (?, ?, ?, 'queued', ?)",
                           arguments: [id.uuidString, fingerprint, encoded, 123.0])
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
    }
}

private final class LeaseClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value: TimeInterval
    init(_ value: TimeInterval) { self.value = value }
    func set(_ value: TimeInterval) { lock.withLock { self.value = value } }
    func now() -> Date { lock.withLock { Date(timeIntervalSince1970: value) } }
}

private struct LeaseFixture {
    let base: URL
    var root: URL { base.appendingPathComponent("private-library", isDirectory: true) }
    init() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("RecollectLeases-\(UUID())")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
    }
    func remove() { try? FileManager.default.removeItem(at: base) }
}
