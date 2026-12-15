import CryptoKit
import Darwin
import Dispatch
import Foundation
import GRDB
import Testing
@testable import RecollectCore

@Suite(.serialized)
struct JobOutputTests {
    @Test func stagedOutputHasDurableSourceIdentityUntilPublication() async throws {
        let fixture = try OutputFixture()
        defer { fixture.remove() }
        let store = try JobStore(root: fixture.root, clock: { Date(timeIntervalSince1970: 1_000) })
        let jobIdentity = identity()
        let job = try await store.enqueue(jobIdentity)
        let candidate = try await store.claim(job.id, duration: 10)
        let lease = try #require(candidate)
        let gate = OutputGate()
        let write = Task {
            try await store.completeWithOutputForTesting(lease, expectedRevision: 0, format: .text,
                                                          bytes: Data("staged".utf8), afterWrite: { gate.pause() })
        }
        defer { gate.release(); write.cancel() }
        let reached = await gate.waitForPause()
        try #require(reached)
        let db = try DatabaseQueue(path: fixture.root.appendingPathComponent("jobs.sqlite").path)
        let intent = try await db.read { db in
            guard let row = try Row.fetchOne(db, sql: "SELECT fileName, jobID, identity, fingerprint, byteCount, sha256, device, inode FROM job_output_intents") else {
                return nil as (String, String, Data, String, Int, String, String, String)?
            }
            return (try row.decode(String.self, forColumn: "fileName"),
                    try row.decode(String.self, forColumn: "jobID"),
                    try row.decode(Data.self, forColumn: "identity"),
                    try row.decode(String.self, forColumn: "fingerprint"),
                    try row.decode(Int.self, forColumn: "byteCount"),
                    try row.decode(String.self, forColumn: "sha256"),
                    try row.decode(String.self, forColumn: "device"),
                    try row.decode(String.self, forColumn: "inode"))
        }
        let observed = try #require(intent)
        #expect(observed.1 == job.id.uuidString)
        #expect(try JSONDecoder().decode(JobIdentity.self, from: observed.2) == jobIdentity)
        #expect(try observed.3 == jobIdentity.fingerprint())
        #expect(observed.4 == 6)
        #expect(observed.5 == SHA256.hash(data: Data("staged".utf8)).map { String(format: "%02x", $0) }.joined())
        #expect(try fixture.artifactNames() == [observed.0])
        let descriptor = Darwin.open(fixture.artifacts.appendingPathComponent(observed.0).path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        #expect(descriptor >= 0)
        guard descriptor >= 0 else { return }
        defer { close(descriptor) }
        var fileStatus = stat()
        #expect(fstat(descriptor, &fileStatus) == 0)
        #expect(observed.6 == String(fileStatus.st_dev) && observed.7 == String(fileStatus.st_ino))
        #expect(flock(descriptor, LOCK_EX | LOCK_NB) != 0)
        gate.release()
        #expect(try await write.value)
        let remaining = try await db.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM job_output_intents") }
        #expect(remaining == 0)
        #expect(try await store.committedOutput(for: job.id).bytes == Data("staged".utf8))
    }

    @Test func corruptIntentCannotBePublishedOrDiscarded() async throws {
        let fixture = try OutputFixture()
        defer { fixture.remove() }
        let store = try JobStore(root: fixture.root, clock: { Date(timeIntervalSince1970: 1_000) })
        let job = try await store.enqueue(identity())
        let candidate = try await store.claim(job.id, duration: 10)
        let lease = try #require(candidate)
        let gate = OutputGate()
        let write = Task {
            try await store.completeWithOutputForTesting(lease, expectedRevision: 0, format: .text,
                                                          bytes: Data("staged".utf8), afterWrite: { gate.pause() })
        }
        defer { gate.release(); write.cancel() }
        let reached = await gate.waitForPause()
        try #require(reached)
        let db = try DatabaseQueue(path: fixture.root.appendingPathComponent("jobs.sqlite").path)
        try await db.write { db in try db.execute(sql: "UPDATE job_output_intents SET identity = X'7B'") }
        gate.release()
        await #expect(throws: JobStoreError.outputCommitUncertain) { try await write.value }
        let counts = try await db.read { db in
            (try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM job_outputs"),
             try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM job_output_intents"))
        }
        #expect(counts.0 == 0 && counts.1 == 1)
        #expect(try fixture.artifactNames().count == 1)
    }

    @Test func replacedStagedFileWithSameBytesIsPreservedAndNotPublished() async throws {
        let fixture = try OutputFixture()
        defer { fixture.remove() }
        let store = try JobStore(root: fixture.root, clock: { Date(timeIntervalSince1970: 1_000) })
        let job = try await store.enqueue(identity())
        let candidate = try await store.claim(job.id, duration: 10)
        let lease = try #require(candidate)
        let gate = OutputGate()
        let bytes = Data("staged".utf8)
        let write = Task {
            try await store.completeWithOutputForTesting(lease, expectedRevision: 0, format: .text,
                                                          bytes: bytes, afterWrite: { gate.pause() })
        }
        defer { gate.release(); write.cancel() }
        let reached = await gate.waitForPause()
        try #require(reached)
        let name = try #require(try fixture.artifactNames().first)
        let path = fixture.artifacts.appendingPathComponent(name)
        let displaced = fixture.base.appendingPathComponent("displaced-output")
        try FileManager.default.moveItem(at: path, to: displaced)
        try bytes.write(to: path)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path.path)
        gate.release()
        await #expect(throws: JobStoreError.outputUnavailable) { try await write.value }
        #expect(try Data(contentsOf: path) == bytes)
        #expect(try Data(contentsOf: displaced) == bytes)
        let db = try DatabaseQueue(path: fixture.root.appendingPathComponent("jobs.sqlite").path)
        let counts = try await db.read { db in
            (try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM job_outputs"),
             try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM job_output_intents"))
        }
        #expect(counts.0 == 0 && counts.1 == 1)
    }

    @Test(arguments: [JobOutputFormat.text, .json])
    func committedOutputSurvivesReopenAndCannotBeReclaimed(_ format: JobOutputFormat) async throws {
        let fixture = try OutputFixture()
        defer { fixture.remove() }
        let clock = OutputClock(1_000)
        let store = try JobStore(root: fixture.root, clock: { clock.now() })
        let job = try await store.enqueue(identity())
        let candidate = try await store.claim(job.id, duration: 10)
        let lease = try #require(candidate)
        let checkpoint = JobCheckpoint(cursor: "finish", completedUnits: 3, totalUnits: 3)
        #expect(try await store.saveCheckpoint(checkpoint, for: lease, expectedRevision: 0) == 1)
        let bytes = Data((format == .text ? "hello output" : "{\"text\":\"hello\"}").utf8)
        #expect(try await store.completeWithOutput(lease, expectedRevision: 1, format: format, bytes: bytes))
        let reopened = try JobStore(root: fixture.root, clock: { clock.now() })
        let page = try await reopened.registeredJobs()
        #expect(page.jobs.first?.state == .completed && page.jobs.first?.checkpoint == checkpoint)
        #expect(try await reopened.claim(job.id, duration: 10) == nil)
        #expect(try await reopened.requestPause(job.id) == .completed)
        #expect(try await reopened.cancel(job.id) == .completed)
        #expect(!(try await reopened.completeWithOutput(lease, expectedRevision: 1, format: format, bytes: bytes)))
        let saved = try await reopened.committedOutput(for: job.id)
        #expect(saved.format == format && saved.bytes == bytes)
        #expect(saved.sha256 == SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined())
        #expect(try fixture.artifactNames().count == 1)
    }

    @Test func stalePausedCancelledAndExpiredOwnersCannotComplete() async throws {
        let fixture = try OutputFixture()
        defer { fixture.remove() }
        let clock = OutputClock(1_000)
        let store = try JobStore(root: fixture.root, clock: { clock.now() })
        let job = try await store.enqueue(identity())
        let candidate = try await store.claim(job.id, duration: 10)
        let lease = try #require(candidate)
        let bytes = Data("result".utf8)
        #expect(!(try await store.completeWithOutput(lease, expectedRevision: 1, format: .text, bytes: bytes)))
        #expect(try await store.requestPause(job.id) == .pauseRequested)
        #expect(!(try await store.completeWithOutput(lease, expectedRevision: 0, format: .text, bytes: bytes)))
        #expect(try await store.acknowledgePause(lease, expectedRevision: 0))
        #expect(try await store.resume(job.id) == .queued)
        let nextCandidate = try await store.claim(job.id, duration: 10)
        let next = try #require(nextCandidate)
        #expect(!(try await store.completeWithOutput(lease, expectedRevision: 0, format: .text, bytes: bytes)))
        clock.set(1_010)
        #expect(!(try await store.completeWithOutput(next, expectedRevision: 0, format: .text, bytes: bytes)))
        #expect(try await store.recoverExpiredLeases() == 1)
        let lastCandidate = try await store.claim(job.id, duration: 10)
        let last = try #require(lastCandidate)
        #expect(try await store.cancel(job.id) == .cancelled)
        #expect(!(try await store.completeWithOutput(last, expectedRevision: 0, format: .text, bytes: bytes)))
        await #expect(throws: JobStoreError.outputUnavailable) { try await store.committedOutput(for: job.id) }
        #expect(try fixture.artifactNames().isEmpty)
    }

    @Test func cancellationDuringStagingPreventsPublication() async throws {
        let fixture = try OutputFixture()
        defer { fixture.remove() }
        let first = try JobStore(root: fixture.root, clock: { Date(timeIntervalSince1970: 1_000) })
        let second = try JobStore(root: fixture.root, clock: { Date(timeIntervalSince1970: 1_000) })
        let job = try await first.enqueue(identity())
        let candidate = try await first.claim(job.id, duration: 10)
        let lease = try #require(candidate)
        let gate = OutputGate()
        let task = Task {
            try await first.completeWithOutputForTesting(lease, expectedRevision: 0, format: .text,
                                                         bytes: Data("staged".utf8), afterWrite: { gate.pause() })
        }
        defer { gate.release(); task.cancel() }
        let reached = await gate.waitForPause()
        try #require(reached)
        #expect(try await second.cancel(job.id) == .cancelled)
        gate.release()
        #expect(!(try await task.value))
        #expect(try fixture.artifactNames().isEmpty)
        let db = try DatabaseQueue(path: fixture.root.appendingPathComponent("jobs.sqlite").path)
        let intents = try await db.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM job_output_intents") }
        #expect(intents == 0)
        await #expect(throws: JobStoreError.outputUnavailable) { try await second.committedOutput(for: job.id) }
    }

    @Test func reclaimedLeaseRejectsTheOldStagedOutput() async throws {
        let fixture = try OutputFixture()
        defer { fixture.remove() }
        let clock = OutputClock(1_000)
        let first = try JobStore(root: fixture.root, clock: { clock.now() })
        let second = try JobStore(root: fixture.root, clock: { clock.now() })
        let job = try await first.enqueue(identity())
        let candidate = try await first.claim(job.id, duration: 10)
        let oldLease = try #require(candidate)
        let gate = OutputGate()
        let task = Task {
            try await first.completeWithOutputForTesting(oldLease, expectedRevision: 0, format: .text,
                                                         bytes: Data("stale".utf8), afterWrite: { gate.pause() })
        }
        defer { gate.release(); task.cancel() }
        let reached = await gate.waitForPause()
        try #require(reached)
        clock.set(1_010)
        let newCandidate = try await second.claim(job.id, duration: 10)
        let newLease = try #require(newCandidate)
        #expect(newLease.generation > oldLease.generation)
        gate.release()
        #expect(!(try await task.value))
        #expect(try await second.completeWithOutput(newLease, expectedRevision: 0, format: .text, bytes: Data("current".utf8)))
        #expect(try await second.committedOutput(for: job.id).bytes == Data("current".utf8))
        #expect(try fixture.artifactNames().count == 1)
    }

    @Test func replacedArtifactDirectoryDoesNotAcceptOutput() async throws {
        let fixture = try OutputFixture()
        defer { fixture.remove() }
        let store = try JobStore(root: fixture.root, clock: { Date(timeIntervalSince1970: 1_000) })
        let job = try await store.enqueue(identity())
        let candidate = try await store.claim(job.id, duration: 10)
        let lease = try #require(candidate)
        let gate = OutputGate()
        let task = Task {
            try await store.completeWithOutputForTesting(lease, expectedRevision: 0, format: .text,
                                                         bytes: Data("staged".utf8), afterWrite: { gate.pause() })
        }
        defer { gate.release(); task.cancel() }
        let reached = await gate.waitForPause()
        try #require(reached)
        let moved = fixture.base.appendingPathComponent("detached-artifacts", isDirectory: true)
        try FileManager.default.moveItem(at: fixture.artifacts, to: moved)
        try FileManager.default.createDirectory(at: fixture.artifacts, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        gate.release()
        await #expect(throws: JobStoreError.outputUnavailable) { try await task.value }
        #expect(try await store.registeredJobs().jobs.first?.state == .running)
        #expect(try fixture.artifactNames().isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: moved.path).isEmpty)
    }

    @Test func replacedDatabaseDuringStagingDoesNotPublish() async throws {
        let fixture = try OutputFixture()
        defer { fixture.remove() }
        let store = try JobStore(root: fixture.root, clock: { Date(timeIntervalSince1970: 1_000) })
        let job = try await store.enqueue(identity())
        let candidate = try await store.claim(job.id, duration: 10)
        let lease = try #require(candidate)
        let gate = OutputGate()
        let task = Task {
            try await store.completeWithOutputForTesting(lease, expectedRevision: 0, format: .text,
                                                         bytes: Data("staged".utf8), afterWrite: { gate.pause() })
        }
        defer { gate.release(); task.cancel() }
        let reached = await gate.waitForPause()
        try #require(reached)
        let database = fixture.root.appendingPathComponent("jobs.sqlite")
        let moved = fixture.base.appendingPathComponent("old-jobs.sqlite")
        try FileManager.default.moveItem(at: database, to: moved)
        let sentinel = Data("replacement".utf8)
        try sentinel.write(to: database)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: database.path)
        gate.release()
        await #expect(throws: JobStoreError.storeChanged) { try await task.value }
        #expect(try Data(contentsOf: database) == sentinel)
        #expect(try fixture.artifactNames().isEmpty)
        try FileManager.default.removeItem(at: database)
        try FileManager.default.moveItem(at: moved, to: database)
        await #expect(throws: JobStoreError.storeChanged) { try await store.registeredJobs() }
        let reopened = try JobStore(root: fixture.root, clock: { Date(timeIntervalSince1970: 1_000) })
        #expect(try await reopened.registeredJobs().jobs.first?.state == .running)
    }

    @Test func replacedStoreRootDuringStagingDoesNotPublish() async throws {
        let fixture = try OutputFixture()
        defer { fixture.remove() }
        let store = try JobStore(root: fixture.root, clock: { Date(timeIntervalSince1970: 1_000) })
        let job = try await store.enqueue(identity())
        let candidate = try await store.claim(job.id, duration: 10)
        let lease = try #require(candidate)
        let gate = OutputGate()
        let task = Task {
            try await store.completeWithOutputForTesting(lease, expectedRevision: 0, format: .text,
                                                         bytes: Data("staged".utf8), afterWrite: { gate.pause() })
        }
        defer { gate.release(); task.cancel() }
        let reached = await gate.waitForPause()
        try #require(reached)
        let moved = fixture.base.appendingPathComponent("old-jobs", isDirectory: true)
        try FileManager.default.moveItem(at: fixture.root, to: moved)
        try FileManager.default.createDirectory(at: fixture.root, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        let sentinel = fixture.root.appendingPathComponent("sentinel")
        try Data("keep".utf8).write(to: sentinel)
        gate.release()
        await #expect(throws: JobStoreError.storeChanged) { try await task.value }
        #expect(try Data(contentsOf: sentinel) == Data("keep".utf8))
        #expect(!FileManager.default.fileExists(atPath: fixture.artifacts.path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: moved.appendingPathComponent("Artifacts").path).isEmpty)
        try FileManager.default.removeItem(at: fixture.root)
        try FileManager.default.moveItem(at: moved, to: fixture.root)
        await #expect(throws: JobStoreError.storeChanged) { try await store.registeredJobs() }
        let reopened = try JobStore(root: fixture.root, clock: { Date(timeIntervalSince1970: 1_000) })
        #expect(try await reopened.registeredJobs().jobs.first?.state == .running)
    }

    @Test func databaseReplacementAfterCommitReportsUncertaintyAndPreservesOutput() async throws {
        let fixture = try OutputFixture()
        defer { fixture.remove() }
        let store = try JobStore(root: fixture.root, clock: { Date(timeIntervalSince1970: 1_000) })
        let job = try await store.enqueue(identity())
        let candidate = try await store.claim(job.id, duration: 10)
        let lease = try #require(candidate)
        let gate = OutputGate()
        let task = Task {
            try await store.completeWithOutputForTesting(lease, expectedRevision: 0, format: .text,
                                                         bytes: Data("committed".utf8), afterWrite: {},
                                                         afterCommit: { gate.pause() })
        }
        defer { gate.release(); task.cancel() }
        let reached = await gate.waitForPause()
        try #require(reached)
        let database = fixture.root.appendingPathComponent("jobs.sqlite")
        let moved = fixture.base.appendingPathComponent("old-jobs.sqlite")
        try FileManager.default.moveItem(at: database, to: moved)
        let sentinel = Data("replacement".utf8)
        try sentinel.write(to: database)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: database.path)
        gate.release()
        await #expect(throws: JobStoreError.outputCommitUncertain) { try await task.value }
        #expect(try Data(contentsOf: database) == sentinel)
        #expect(try fixture.artifactNames().count == 1)
        try FileManager.default.removeItem(at: database)
        try FileManager.default.moveItem(at: moved, to: database)
        await #expect(throws: JobStoreError.storeChanged) { try await store.registeredJobs() }
        let reopened = try JobStore(root: fixture.root, clock: { Date(timeIntervalSince1970: 1_000) })
        #expect(try await reopened.registeredJobs().jobs.first?.state == .completed)
        #expect(try await reopened.committedOutput(for: job.id).bytes == Data("committed".utf8))
    }

    @Test func committedOutputRejectsReplacedDatabaseUntilRestored() async throws {
        let fixture = try OutputFixture()
        defer { fixture.remove() }
        let store = try JobStore(root: fixture.root, clock: { Date(timeIntervalSince1970: 1_000) })
        let job = try await store.enqueue(identity())
        let candidate = try await store.claim(job.id, duration: 10)
        let lease = try #require(candidate)
        #expect(try await store.completeWithOutput(lease, expectedRevision: 0, format: .text, bytes: Data("saved".utf8)))
        let database = fixture.root.appendingPathComponent("jobs.sqlite")
        let moved = fixture.base.appendingPathComponent("old-jobs.sqlite")
        try FileManager.default.moveItem(at: database, to: moved)
        let sentinel = Data("replacement".utf8)
        try sentinel.write(to: database)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: database.path)
        await #expect(throws: JobStoreError.storeChanged) { try await store.committedOutput(for: job.id) }
        #expect(try Data(contentsOf: database) == sentinel)
        try FileManager.default.removeItem(at: database)
        try FileManager.default.moveItem(at: moved, to: database)
        await #expect(throws: JobStoreError.storeChanged) { try await store.committedOutput(for: job.id) }
        let reopened = try JobStore(root: fixture.root, clock: { Date(timeIntervalSince1970: 1_000) })
        #expect(try await reopened.committedOutput(for: job.id).bytes == Data("saved".utf8))
    }

    @Test func modifiedStagedOutputIsNotAccepted() async throws {
        let fixture = try OutputFixture()
        defer { fixture.remove() }
        let store = try JobStore(root: fixture.root, clock: { Date(timeIntervalSince1970: 1_000) })
        let job = try await store.enqueue(identity())
        let candidate = try await store.claim(job.id, duration: 10)
        let lease = try #require(candidate)
        let gate = OutputGate()
        let task = Task {
            try await store.completeWithOutputForTesting(lease, expectedRevision: 0, format: .text,
                                                         bytes: Data("original".utf8), afterWrite: { gate.pause() })
        }
        defer { gate.release(); task.cancel() }
        let reached = await gate.waitForPause()
        try #require(reached)
        let name = try #require(try fixture.artifactNames().first)
        let staged = try FileHandle(forWritingTo: fixture.artifacts.appendingPathComponent(name))
        try staged.truncate(atOffset: 0)
        try staged.write(contentsOf: Data("modified".utf8))
        try staged.close()
        gate.release()
        await #expect(throws: JobStoreError.outputUnavailable) { try await task.value }
        let page = try await store.registeredJobs()
        #expect(page.jobs.first?.state == .running)
        #expect(try fixture.artifactNames().isEmpty)
    }

    @Test func competingCompletionsAcceptOnlyOneOutput() async throws {
        let fixture = try OutputFixture()
        defer { fixture.remove() }
        let first = try JobStore(root: fixture.root, clock: { Date(timeIntervalSince1970: 1_000) })
        let second = try JobStore(root: fixture.root, clock: { Date(timeIntervalSince1970: 1_000) })
        let job = try await first.enqueue(identity())
        let candidate = try await first.claim(job.id, duration: 10)
        let lease = try #require(candidate)
        async let a = first.completeWithOutput(lease, expectedRevision: 0, format: .text, bytes: Data("first".utf8))
        async let b = second.completeWithOutput(lease, expectedRevision: 0, format: .text, bytes: Data("second".utf8))
        let results = try await [a, b]
        #expect(results.filter { $0 }.count == 1)
        let output = try await first.committedOutput(for: job.id)
        #expect(output.bytes == Data((results[0] ? "first" : "second").utf8))
        #expect(try fixture.artifactNames().count == 1)
    }

    @Test func invalidPayloadsAreRejectedWithoutChangingJob() async throws {
        let fixture = try OutputFixture()
        defer { fixture.remove() }
        let store = try JobStore(root: fixture.root, clock: { Date(timeIntervalSince1970: 1_000) })
        let job = try await store.enqueue(identity())
        let candidate = try await store.claim(job.id, duration: 10)
        let lease = try #require(candidate)
        for (format, bytes) in [(JobOutputFormat.text, Data()), (.text, Data([0xff])),
                                (.text, Data(repeating: 65, count: 1_048_577)), (.json, Data("{".utf8))] {
            await #expect(throws: JobStoreError.invalidOutput) {
                try await store.completeWithOutput(lease, expectedRevision: 0, format: format, bytes: bytes)
            }
        }
        let page = try await store.registeredJobs()
        #expect(page.jobs.first?.state == .running)
        #expect(!FileManager.default.fileExists(atPath: fixture.artifacts.path))
    }

    @Test(arguments: [true, false])
    func linkedOrNonPrivateArtifactDirectoriesAreRejected(_ linked: Bool) async throws {
        let fixture = try OutputFixture()
        defer { fixture.remove() }
        let store = try JobStore(root: fixture.root, clock: { Date(timeIntervalSince1970: 1_000) })
        let job = try await store.enqueue(identity())
        let candidate = try await store.claim(job.id, duration: 10)
        let lease = try #require(candidate)
        let outside = fixture.base.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: false)
        let sentinel = outside.appendingPathComponent("sentinel")
        try Data("keep".utf8).write(to: sentinel)
        if linked {
            try FileManager.default.createSymbolicLink(at: fixture.artifacts, withDestinationURL: outside)
        } else {
            try FileManager.default.createDirectory(at: fixture.artifacts, withIntermediateDirectories: false)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fixture.artifacts.path)
        }
        await #expect(throws: JobStoreError.outputUnavailable) {
            try await store.completeWithOutput(lease, expectedRevision: 0, format: .text, bytes: Data("output".utf8))
        }
        #expect(try Data(contentsOf: sentinel) == Data("keep".utf8))
        #expect(try await store.registeredJobs().jobs.first?.state == .running)
    }

    @Test func failedDatabasePublicationRetainsUncertainFile() async throws {
        let fixture = try OutputFixture()
        defer { fixture.remove() }
        let store = try JobStore(root: fixture.root, clock: { Date(timeIntervalSince1970: 1_000) })
        let job = try await store.enqueue(identity())
        let candidate = try await store.claim(job.id, duration: 10)
        let lease = try #require(candidate)
        let db = try DatabaseQueue(path: fixture.root.appendingPathComponent("jobs.sqlite").path)
        try await db.write { db in
            try db.execute(sql: "CREATE TRIGGER reject_test_output BEFORE INSERT ON job_outputs BEGIN SELECT RAISE(ABORT, 'test'); END")
        }
        await #expect(throws: JobStoreError.outputCommitUncertain) {
            try await store.completeWithOutput(lease, expectedRevision: 0, format: .text, bytes: Data("retained".utf8))
        }
        #expect(try await store.registeredJobs().jobs.first?.state == .running)
        #expect(try fixture.artifactNames().count == 1)
        await #expect(throws: JobStoreError.outputUnavailable) { try await store.committedOutput(for: job.id) }
    }

    @Test func tamperedOrLinkedOutputIsNotReturned() async throws {
        let fixture = try OutputFixture()
        defer { fixture.remove() }
        let store = try JobStore(root: fixture.root, clock: { Date(timeIntervalSince1970: 1_000) })
        let job = try await store.enqueue(identity())
        let candidate = try await store.claim(job.id, duration: 10)
        let lease = try #require(candidate)
        #expect(try await store.completeWithOutput(lease, expectedRevision: 0, format: .text, bytes: Data("original".utf8)))
        let name = try #require(try fixture.artifactNames().first)
        let file = fixture.artifacts.appendingPathComponent(name)
        try Data("modified".utf8).write(to: file)
        await #expect(throws: JobStoreError.outputUnavailable) { try await store.committedOutput(for: job.id) }
        let sentinel = fixture.base.appendingPathComponent("sentinel")
        try Data("original".utf8).write(to: sentinel)
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: sentinel)
        await #expect(throws: JobStoreError.outputUnavailable) { try await store.committedOutput(for: job.id) }
        #expect(try Data(contentsOf: sentinel) == Data("original".utf8))
        #expect(try await store.registeredJobs().jobs.first?.state == .completed)
    }

    @Test func migratesVersionEightWithPendingRetryAndActiveLease() async throws {
        let fixture = try OutputFixture()
        defer { fixture.remove() }
        let clock = OutputClock(1_000)
        let store = try JobStore(root: fixture.root, clock: { clock.now() })
        let waiting = try await store.enqueue(identity(chunk: "prior-retry"))
        let waitingCandidate = try await store.claim(waiting.id, duration: 10)
        let waitingLease = try #require(waitingCandidate)
        #expect(try await store.recordFailure(waitingLease, disposition: .transient, reason: .networkUnavailable,
                                              expectedRevision: 0) == .failedRetryable)
        let running = try await store.enqueue(identity(chunk: "prior-running"))
        let runningCandidate = try await store.claim(running.id, duration: 10)
        let runningLease = try #require(runningCandidate)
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
                ALTER TABLE jobs RENAME TO jobs_v9;
                CREATE TABLE jobs (
                    sequence INTEGER PRIMARY KEY AUTOINCREMENT,
                    id TEXT UNIQUE NOT NULL, fingerprint TEXT UNIQUE NOT NULL, identity BLOB NOT NULL,
                    state TEXT NOT NULL CHECK (state IN ('queued', 'running', 'pause_requested', 'paused',
                        'cancelled', 'waiting_for_resource', 'waiting_for_network', 'waiting_for_model',
                        'failed_retryable', 'failed_terminal')),
                    createdAt DOUBLE NOT NULL, generation INTEGER NOT NULL DEFAULT 0 CHECK (generation >= 0),
                    leaseToken TEXT, leaseExpiresAt DOUBLE, checkpoint BLOB,
                    checkpointRevision INTEGER NOT NULL DEFAULT 0 CHECK (checkpointRevision >= 0),
                    failureCount INTEGER NOT NULL DEFAULT 0 CHECK (failureCount >= 0), retryAt DOUBLE,
                    failureReason TEXT CHECK (failureReason IS NULL OR (failureCount > 0 AND failureReason IN
                        ('network_unavailable', 'rate_limited', 'authentication', 'unsupported_input',
                         'invalid_output', 'storage_unavailable'))),
                    CHECK ((state IN ('queued', 'paused', 'cancelled', 'waiting_for_resource', 'waiting_for_network',
                                       'waiting_for_model', 'failed_retryable', 'failed_terminal')
                            AND leaseToken IS NULL AND leaseExpiresAt IS NULL) OR
                           (state IN ('running', 'pause_requested') AND leaseToken IS NOT NULL AND
                            leaseExpiresAt IS NOT NULL AND generation > 0)),
                    CHECK ((state = 'failed_retryable' AND retryAt IS NOT NULL AND failureCount > 0) OR
                           (state = 'paused' AND (retryAt IS NULL OR failureCount > 0)) OR
                           (state NOT IN ('failed_retryable', 'paused') AND retryAt IS NULL)),
                    CHECK (state != 'failed_terminal' OR failureCount > 0)
                );
                INSERT INTO jobs (sequence, id, fingerprint, identity, state, createdAt, generation,
                                  leaseToken, leaseExpiresAt, checkpoint, checkpointRevision, failureCount, retryAt, failureReason)
                    SELECT sequence, id, fingerprint, identity, state, createdAt, generation,
                           leaseToken, leaseExpiresAt, checkpoint, checkpointRevision, failureCount, retryAt, failureReason FROM jobs_v9;
                DROP TABLE jobs_v9;
                CREATE INDEX jobs_state_sequence ON jobs(state, sequence);
                CREATE INDEX jobs_retry_due ON jobs(state, retryAt, sequence);
                DROP TABLE job_outputs;
                DROP INDEX IF EXISTS jobs_lease_expiry;
                DROP TABLE IF EXISTS speech_approvals;
                DROP TABLE IF EXISTS speech_correction_heads;
                DROP TABLE IF EXISTS speech_corrections;
                DELETE FROM grdb_migrations WHERE identifier IN ('jobs-v17-output-intent-index', 'jobs-v16-output-intents', 'jobs-v15-source-deletion-fences', 'jobs-v14-correction-deletion-generation', 'jobs-v13-speech-correction-heads', 'jobs-v12-speech-corrections', 'jobs-v11-manual-speech-approvals', 'jobs-v9-local-output', 'jobs-v10-lease-expiry-index');
                PRAGMA user_version = 8;
                """)
        }
        let migrated = try JobStore(root: fixture.root, clock: { clock.now() })
        let page = try await migrated.registeredJobs()
        #expect(page.jobs.map(\.state) == [.failedRetryable, .running])
        #expect(page.jobs.first?.failureReason == .networkUnavailable && page.jobs.first?.failureCount == 1)
        #expect(try await migrated.completeWithOutput(runningLease, expectedRevision: 0, format: .text, bytes: Data("done".utf8)))
        #expect(try await migrated.committedOutput(for: running.id).bytes == Data("done".utf8))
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

private final class OutputClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value: TimeInterval
    init(_ value: TimeInterval) { self.value = value }
    func set(_ value: TimeInterval) { lock.withLock { self.value = value } }
    func now() -> Date { lock.withLock { Date(timeIntervalSince1970: value) } }
}

private struct OutputFixture {
    let base: URL
    var root: URL { base.appendingPathComponent("jobs", isDirectory: true) }
    var artifacts: URL { root.appendingPathComponent("Artifacts", isDirectory: true) }
    init() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("RecollectOutput-\(UUID())")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
    }
    func artifactNames() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: artifacts.path)
    }
    func remove() { try? FileManager.default.removeItem(at: base) }
}

private final class OutputGate: @unchecked Sendable {
    private let lock = NSLock()
    private let proceed = DispatchSemaphore(value: 0)
    private var reached = false
    func pause() {
        lock.withLock { reached = true }
        _ = proceed.wait(timeout: .now() + .seconds(10))
    }
    func waitForPause() async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while ContinuousClock.now < deadline {
            if lock.withLock({ reached }) { return true }
            do { try await Task.sleep(for: .milliseconds(10)) }
            catch { return false }
        }
        return lock.withLock { reached }
    }
    func release() { proceed.signal() }
}
