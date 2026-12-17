import CryptoKit
import Darwin
import Dispatch
import Foundation
import GRDB
import Testing
@testable import RecollectCore

struct JobStoreTests {
    @Test func fencedIntentInspectionPreservesFilesAndDistinguishesLiveAndChangedWrites() async throws {
        let fixture = try JobFixture()
        defer { fixture.remove() }
        let store = try JobStore(root: fixture.root)
        let jobIdentity = identity()
        let source = try #require(jobIdentity.inputs.first)
        let job = try await store.enqueue(jobIdentity)
        let lease = try #require(try await store.claim(job.id, duration: 60))
        let artifacts = fixture.root.appendingPathComponent("Artifacts", isDirectory: true)
        try FileManager.default.createDirectory(at: artifacts, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        let name = "\(UUID().uuidString).txt"
        let file = artifacts.appendingPathComponent(name)
        let bytes = Data("recorded bytes".utf8)
        try bytes.write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        var info = stat()
        #expect(lstat(file.path, &info) == 0)
        let hash = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        let db = try DatabaseQueue(path: fixture.database.path)
        let encoded = try JSONEncoder().encode(jobIdentity)
        let fingerprint = try jobIdentity.fingerprint()
        let device = String(info.st_dev), inode = String(info.st_ino)
        try await db.write { db in
            try db.execute(sql: """
                INSERT INTO job_output_intents(fileName, jobID, generation, identity, fingerprint, device, inode, format, byteCount, sha256)
                VALUES (?, ?, ?, ?, ?, ?, ?, 'text', ?, ?)
                """, arguments: [name, job.id.uuidString, lease.generation, encoded, fingerprint, device, inode, bytes.count, hash])
        }
        #expect(try await store.inspectOutputIntent(name, for: source) == .unresolved)
        #expect(try await store.beginSourceDeletionFence(source))
        let fd = open(file.path, O_RDONLY | O_CLOEXEC)
        #expect(fd >= 0)
        defer { close(fd) }
        #expect(flock(fd, LOCK_EX | LOCK_NB) == 0)
        #expect(try await store.inspectOutputIntent(name, for: source) == .writerActive)
        #expect(flock(fd, LOCK_UN) == 0)
        #expect(try await store.inspectOutputIntent(name, for: source) == .matchesRecordedBytes)
        try Data("changed bytes!".utf8).write(to: file)
        #expect(try await store.inspectOutputIntent(name, for: source) == .unresolved)
        #expect(try Data(contentsOf: file) == Data("changed bytes!".utf8))
        try bytes.write(to: file)
        try await db.write { db in
            try db.execute(sql: "UPDATE job_output_intents SET fingerprint = 'invalid' WHERE fileName = ?", arguments: [name])
        }
        #expect(try await store.inspectOutputIntent(name, for: source) == .unresolved)
        try await db.write { db in
            try db.execute(sql: "UPDATE job_output_intents SET fingerprint = ? WHERE fileName = ?", arguments: [fingerprint, name])
        }
        try FileManager.default.removeItem(at: file)
        #expect(try await store.inspectOutputIntent(name, for: source) == .unresolved)
        let count = try await db.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM job_output_intents") }
        #expect(count == 1)
    }

    @Test func intentInventoryFindsUnlinkedSharedAndMismatchedRecords() async throws {
        let fixture = try JobFixture()
        defer { fixture.remove() }
        let store = try JobStore(root: fixture.root)
        let source = JobInput(assetID: UUID(), sha256: String(repeating: "0", count: 64))
        let other = JobInput(assetID: UUID(), sha256: String(repeating: "1", count: 64))
        let changed = JobInput(assetID: source.assetID, sha256: other.sha256)
        let otherIdentity = identity(chunk: "other", inputs: [other])
        let sharedIdentity = identity(chunk: "shared", inputs: [source, other])
        let otherJob = try await store.enqueue(otherIdentity)
        let sharedJob = try await store.enqueue(sharedIdentity)
        let values: [(UUID, JobIdentity)] = [
            (UUID(), identity(chunk: "unlinked", inputs: [source])),
            (otherJob.id, identity(chunk: "mismatched-job", inputs: [source])),
            (sharedJob.id, sharedIdentity),
            (UUID(), identity(chunk: "different-digest", inputs: [changed])),
            (otherJob.id, otherIdentity)
        ]
        let records = try values.map { id, item in
            (id, try JSONEncoder().encode(item), try item.fingerprint(), "\(UUID().uuidString).txt")
        }
        let db = try DatabaseQueue(path: fixture.database.path)
        try await db.write { db in
            for (id, data, fingerprint, name) in records {
                try db.execute(sql: """
                    INSERT INTO job_output_intents(fileName, jobID, generation, identity, fingerprint, device, inode, format, byteCount, sha256)
                    VALUES (?, ?, 1, ?, ?, '1', '1', 'text', 1, ?)
                    """, arguments: [name, id.uuidString, data, fingerprint, source.sha256])
            }
        }
        let inventory = try await store.sourceJobInventory(for: source)
        #expect(inventory.outputIntentsComplete && inventory.scannedOutputIntents == 5 && inventory.outputIntents == 4)
        #expect(inventory.unlinkedOutputIntents == 3 && inventory.sharedOutputIntents == 1 && inventory.differentDigestOutputIntents == 1)
        let partial = try await store.sourceJobInventory(for: source, maximumScannedJobs: 3)
        #expect(partial.isComplete && !partial.outputIntentsComplete && partial.scannedOutputIntents == 3)
        let unrelatedName = try #require(records.last?.3)
        try await db.write { db in
            try db.execute(sql: "UPDATE job_output_intents SET identity = X'7B' WHERE fileName = ?", arguments: [unrelatedName])
        }
        await #expect(throws: JobStoreError.invalidRecord) { try await store.sourceJobInventory(for: source) }
    }

    @Test func versionSixteenStoreMigratesAndRetainsOutputIntents() async throws {
        let fixture = try JobFixture()
        defer { fixture.remove() }
        let original = try JobStore(root: fixture.root)
        let jobIdentity = identity()
        let job = try await original.enqueue(jobIdentity)
        let db = try DatabaseQueue(path: fixture.database.path)
        let encoded = try JSONEncoder().encode(jobIdentity)
        let fingerprint = try jobIdentity.fingerprint()
        try await db.write { db in
            try db.execute(sql: """
                INSERT INTO job_output_intents(fileName, jobID, generation, identity, fingerprint, device, inode, format, byteCount, sha256)
                VALUES (?, ?, 1, ?, ?, '1', '1', 'text', 1, ?)
                """, arguments: ["\(UUID().uuidString).txt", job.id.uuidString, encoded, fingerprint, String(repeating: "0", count: 64)])
            try db.execute(sql: """
                DROP INDEX job_output_intents_job_id;
                DELETE FROM grdb_migrations WHERE identifier = 'jobs-v17-output-intent-index';
                PRAGMA user_version = 16;
                """)
        }
        let migrated = try JobStore(root: fixture.root)
        let source = try #require(jobIdentity.inputs.first)
        let inventory = try await migrated.sourceJobInventory(for: source)
        #expect(inventory.isComplete && inventory.relatedJobs == 1 && inventory.outputIntents == 1)
    }

    @Test func versionFifteenStoreMigratesWithoutLosingJobs() async throws {
        let fixture = try JobFixture()
        defer { fixture.remove() }
        let original = try JobStore(root: fixture.root)
        let job = try await original.enqueue(identity())
        let db = try DatabaseQueue(path: fixture.database.path)
        try await db.write { db in
            try db.execute(sql: """
                DROP TABLE job_output_intents;
                DELETE FROM grdb_migrations WHERE identifier IN ('jobs-v16-output-intents', 'jobs-v17-output-intent-index');
                PRAGMA user_version = 15;
                """)
        }
        let migrated = try JobStore(root: fixture.root)
        #expect(try await migrated.registeredJobs().jobs == [job])
        let candidate = try await migrated.claim(job.id, duration: 60)
        let lease = try #require(candidate)
        #expect(try await migrated.completeWithOutput(lease, expectedRevision: 0, format: .text, bytes: Data("saved".utf8)))
        #expect(try await migrated.committedOutput(for: job.id).bytes == Data("saved".utf8))
    }

    @Test func sourceFenceBlocksWritesAndReadsWithoutDeletingSharedJobs() async throws {
        let fixture = try JobFixture()
        defer { fixture.remove() }
        let store = try JobStore(root: fixture.root)
        let otherStore = try JobStore(root: fixture.root)
        let source = JobInput(assetID: UUID(), sha256: String(repeating: "0", count: 64))
        let other = JobInput(assetID: UUID(), sha256: String(repeating: "1", count: 64))
        let completed = try await store.enqueue(identity(inputs: [source]))
        let completedCandidate = try await store.claim(completed.id, duration: 60)
        let completedLease = try #require(completedCandidate)
        #expect(try await store.completeWithOutput(completedLease, expectedRevision: 0, format: .text, bytes: Data("retained".utf8)))
        let shared = try await store.enqueue(identity(chunk: "shared", inputs: [source, other]))
        let sharedCandidate = try await store.claim(shared.id, duration: 60)
        let sharedLease = try #require(sharedCandidate)
        let unrelated = try await store.enqueue(identity(chunk: "unrelated", inputs: [other]))
        let db = try DatabaseQueue(path: fixture.database.path)
        try await db.write { db in
            try db.execute(sql: "INSERT INTO speech_approvals(jobID, fingerprint, approvalID, localeIdentifier, approvedAt) VALUES (?, ?, ?, 'en-US', 1)",
                           arguments: [shared.id.uuidString, "synthetic", UUID().uuidString])
            try db.execute(sql: """
                DROP TABLE IF EXISTS job_output_intents;
                DROP TRIGGER source_fence_job_insert;
                DROP TRIGGER source_fence_job_update;
                DROP TRIGGER source_fence_output_insert;
                DROP TRIGGER source_fence_approval_insert;
                DROP TRIGGER source_fence_correction_insert;
                DROP TABLE source_deletion_fences;
                DELETE FROM grdb_migrations WHERE identifier IN ('jobs-v17-output-intent-index', 'jobs-v15-source-deletion-fences', 'jobs-v16-output-intents');
                PRAGMA user_version = 14;
                """)
        }
        #expect(try JobStore.readSourceDeletionFences(at: fixture.root).isEmpty)
        #expect(try await db.read { db in try Int.fetchOne(db, sql: "PRAGMA user_version") } == 14)
        let migrated = try JobStore(root: fixture.root)
        #expect(try await migrated.committedOutput(for: completed.id).bytes == Data("retained".utf8))
        #expect(try await migrated.beginSourceDeletionFence(source))
        #expect(!(try await otherStore.beginSourceDeletionFence(source)))
        let approvalCount = try await db.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM speech_approvals WHERE jobID = ?", arguments: [shared.id.uuidString]) }
        #expect(approvalCount == 0)
        await #expect(throws: JobStoreError.outputUnavailable) { try await otherStore.committedOutput(for: completed.id) }
        await #expect(throws: JobStoreError.unavailable) { try await otherStore.enqueue(identity(chunk: "new", inputs: [source])) }
        let changedDigest = JobInput(assetID: source.assetID, sha256: other.sha256)
        await #expect(throws: JobStoreError.unavailable) { try await otherStore.enqueue(identity(chunk: "changed", inputs: [changedDigest])) }
        await #expect(throws: JobStoreError.unavailable) { try await otherStore.renew(sharedLease, duration: 60) }
        let artifacts = fixture.root.appendingPathComponent("Artifacts")
        let before = Set(try FileManager.default.contentsOfDirectory(atPath: artifacts.path))
        #expect(!(try await otherStore.completeWithOutput(sharedLease, expectedRevision: 0, format: .text, bytes: Data("must not publish".utf8))))
        let after = Set(try FileManager.default.contentsOfDirectory(atPath: artifacts.path))
        #expect(after == before)
        let published = try await db.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM job_outputs WHERE jobID = ?", arguments: [shared.id.uuidString]) }
        #expect(published == 0)
        var approvalBlocked = false
        do {
            try await db.write { db in
                try db.execute(sql: "INSERT INTO speech_approvals(jobID, fingerprint, approvalID, localeIdentifier, approvedAt) VALUES (?, ?, ?, 'en-US', 1)",
                               arguments: [shared.id.uuidString, "synthetic", UUID().uuidString])
            }
        } catch { approvalBlocked = true }
        #expect(approvalBlocked)
        var correctionBlocked = false
        do {
            try await db.write { db in
                try db.execute(sql: "INSERT INTO speech_corrections(jobID, revision, artifactSHA256, text, createdAt) VALUES (?, 1, ?, ?, 1)",
                               arguments: [shared.id.uuidString, source.sha256, Data("blocked".utf8)])
            }
        } catch { correctionBlocked = true }
        #expect(correctionBlocked)
        let unrelatedCandidate = try await otherStore.claim(unrelated.id, duration: 60)
        let unrelatedLease = try #require(unrelatedCandidate)
        #expect(try await otherStore.completeWithOutput(unrelatedLease, expectedRevision: 0, format: .text, bytes: Data("unrelated".utf8)))
        #expect(try await otherStore.committedOutput(for: unrelated.id).bytes == Data("unrelated".utf8))
        let jobs = try await otherStore.registeredJobs()
        #expect(jobs.jobs.count == 3 && jobs.jobs.contains { $0.id == shared.id })
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        process.arguments = ["-batch", fixture.database.path,
                             "UPDATE jobs SET leaseExpiresAt = leaseExpiresAt + 1 WHERE id = '\(shared.id.uuidString)';"]
        process.standardOutput = FileHandle.nullDevice
        let errors = Pipe()
        process.standardError = errors
        try process.run()
        process.waitUntilExit()
        let message = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        #expect(process.terminationStatus != 0 && message.contains("source fenced"))
        let reopened = try JobStore(root: fixture.root)
        await #expect(throws: JobStoreError.outputUnavailable) { try await reopened.committedOutput(for: completed.id) }
    }

    @Test func fencedCorrectionCleanupIsAtomicScopedAndSafeToRetry() async throws {
        let fixture = try JobFixture()
        defer { fixture.remove() }
        let store = try JobStore(root: fixture.root)
        let source = JobInput(assetID: UUID(), sha256: String(repeating: "0", count: 64))
        let unrelated = JobInput(assetID: UUID(), sha256: source.sha256)
        let locale = "en-US"
        let configuration = try SpeechChunkArtifact.configurationSHA256(localeIdentifier: locale)
        func corrected(_ input: JobInput, start: Int64) async throws -> (SpeechChunkArtifact, ManualSpeechApproval, SpeechCorrection) {
            let identity = JobIdentity(inputs: [input], stage: SpeechChunkArtifact.stage,
                chunk: "pcm16-v1-8000-\(start)-8000", scopeID: "scope", settingsRevision: "settings",
                policyRevision: "policy", authorizationRevision: "approval", providerID: SpeechChunkArtifact.provider,
                accountReference: "local", tenantReference: "local", pipelineVersion: "v1",
                configurationSHA256: configuration, runtimeID: "speech", runtimeVersion: "unknown",
                modelID: "system", modelVersion: "unknown", promptID: "none", promptVersion: "none",
                outputSchemaID: SpeechChunkArtifact.schemaID, outputSchemaVersion: SpeechChunkArtifact.schemaVersion)
            let job = try await store.enqueue(identity)
            let approval = try #require(try await store.approveLocalSpeech(job.id, expectedIdentity: identity, localeIdentifier: locale))
            let lease = try #require(try await store.claimApprovedSpeech(approval, duration: 60))
            let word = LocalSpeechWord(text: "sample", startSeconds: 0, durationSeconds: 0.5, confidence: 0.5)
            let recognized = try AppleOnDeviceSpeech.validate(localeIdentifier: locale, text: "sample", words: [word], duration: 1)
            let artifact = SpeechChunkArtifact(version: 1, jobID: job.id, generation: lease.generation,
                checkpointRevision: 0, identity: identity, sampleRate: 8_000, startFrame: start, frameCount: 8_000, transcript: recognized)
            try #require(try await store.completeWithOutput(lease, expectedRevision: 0, format: .json, bytes: artifact.encoded()))
            let saved = try await store.saveSpeechCorrection(for: job.id, approval: approval, expectedArtifact: artifact,
                                                            expectedRevision: 0, text: "sample correction")
            return (artifact, approval, saved)
        }
        let (first, firstApproval, _) = try await corrected(source, start: 0)
        let (second, _, secondCorrection) = try await corrected(source, start: 8_000)
        let (other, otherApproval, otherCorrection) = try await corrected(unrelated, start: 0)
        await #expect(throws: JobStoreError.invalidQuery) { try await store.purgeFencedSourceCorrections(source) }
        #expect(try await store.sourceJobInventory(for: source).correctionRevisions == 2)
        #expect(try await store.beginSourceDeletionFence(source))
        await #expect(throws: JobStoreError.invalidQuery) {
            try await store.purgeFencedSourceCorrections(JobInput(assetID: source.assetID, sha256: String(repeating: "2", count: 64)))
        }
        await #expect(throws: JobStoreError.invalidQuery) {
            try await store.purgeFencedSourceCorrections(source, maximumScannedJobs: 2)
        }

        let database = try DatabaseQueue(path: fixture.database.path)
        try await database.write { db in
            try db.execute(sql: "UPDATE speech_corrections SET artifactSHA256 = ? WHERE jobID = ?",
                           arguments: [String(repeating: "f", count: 64), second.jobID.uuidString])
        }
        await #expect(throws: SpeechCorrectionError.unavailable) { try await store.purgeFencedSourceCorrections(source) }
        #expect(try await store.sourceJobInventory(for: source).correctionRevisions == 2)
        #expect(try await store.speechCorrectionDeletionGeneration(for: first) == 0)
        try await database.write { db in
            try db.execute(sql: "UPDATE speech_corrections SET artifactSHA256 = ? WHERE jobID = ?",
                           arguments: [secondCorrection.artifactSHA256, second.jobID.uuidString])
        }

        let reopened = try JobStore(root: fixture.root)
        #expect(try await reopened.purgeFencedSourceCorrections(source) == 2)
        #expect(try await store.speechCorrectionDeletionGeneration(for: first) == 1)
        #expect(try await store.speechCorrectionDeletionGeneration(for: second) == 1)
        #expect(try await store.purgeFencedSourceCorrections(source) == 0)
        #expect(try await store.speechCorrectionDeletionGeneration(for: first) == 1)
        let inventory = try await store.sourceJobInventory(for: source)
        #expect(inventory.correctionRevisions == 0 && inventory.committedOutputs == 2)
        #expect(try await store.currentLocalSpeechApproval(for: firstApproval.jobID) == nil)
        #expect(try await store.speechCorrections(for: other.jobID, approval: otherApproval,
                                                 expectedArtifact: other).corrections == [otherCorrection])
        #expect(try await store.speechCorrectionDeletionGeneration(for: first, includeSourceFence: true) == Int64.max)
        #expect(try await reopened.purgeFencedCommittedOutput(for: first.jobID, source: source) == .removed)
        #expect(try await store.speechCorrectionDeletionGeneration(for: first, includeSourceFence: true) == Int64.max)
        #expect(try await store.speechCorrectionDeletionGeneration(for: other, includeSourceFence: true) == 0)
        let clean = try await reopened.purgeFencedSourceJobArtifacts(source)
        #expect(clean.correctionRevisions == 0 && clean.committedOutputs == 0 && clean.outputIntents == 0)
        #expect(try await store.speechCorrectionDeletionGeneration(for: second, includeSourceFence: true) == Int64.max)
        #expect(try await store.sourceJobInventory(for: unrelated).committedOutputs == 1)
    }

    @Test func blockedSharedArtifactCleanupLeavesSourceQuarantinedAndRecoverable() async throws {
        let fixture = try JobFixture()
        defer { fixture.remove() }
        let media = fixture.base.appendingPathComponent("recording.txt")
        let bytes = Data("private source".utf8)
        try bytes.write(to: media)
        let library = try RecordingLibrary(root: fixture.root)
        let first = try await library.importFile(at: media)
        let second = try await library.importFile(at: media)
        let source = JobInput(assetID: first.id, sha256: first.sha256)
        let other = JobInput(assetID: second.id, sha256: second.sha256)
        let jobs = try JobStore(root: fixture.root.appendingPathComponent("Jobs"))
        let shared = try await jobs.enqueue(identity(inputs: [source, other]))
        let lease = try #require(try await jobs.claim(shared.id, duration: 60))
        #expect(try await jobs.completeWithOutput(lease, expectedRevision: 0, format: .text, bytes: Data("shared result".utf8)))
        await #expect(throws: RecordingLibraryError.sourceDeletionNeedsReview) { try await library.requestLocalSourceDeletion(source) }
        #expect(try await jobs.sourceDeletionFences(for: [first.id]).isEmpty)
        #expect(try await library.load().recordings.count == 2)
        #expect(try await jobs.beginSourceDeletionFence(source))
        await #expect(throws: JobStoreError.invalidQuery) { try await library.purgeFencedLocalSource(source) }
        let reopened = try RecordingLibrary(root: fixture.root)
        let snapshot = try await reopened.load()
        #expect(snapshot.recordings.map(\.id) == [second.id])
        #expect(snapshot.pendingSourceDeletions == [source])
        let quarantine = fixture.root.appendingPathComponent("Sessions/.source-delete-\(first.id.uuidString)")
        #expect(try Data(contentsOf: quarantine.appendingPathComponent(first.storedFilename)) == bytes)
        #expect(try await jobs.sourceJobInventory(for: source).committedOutputs == 1)
        #expect(try await jobs.sourceJobInventory(for: other).committedOutputs == 1)
        #expect(try await jobs.sourceDeletionFences(for: [first.id, second.id]) == [source])
        await #expect(throws: JobStoreError.invalidQuery) { try await reopened.purgeFencedLocalSource(source) }
        #expect(try await reopened.load().pendingSourceDeletions == [source])
    }

    @Test func fencedCommittedOutputCleanupRecoversQuarantineAndPreservesChangedFiles() async throws {
        let fixture = try JobFixture()
        defer { fixture.remove() }
        let store = try JobStore(root: fixture.root)
        let source = JobInput(assetID: UUID(), sha256: String(repeating: "0", count: 64))
        let other = JobInput(assetID: UUID(), sha256: source.sha256)
        let artifacts = fixture.root.appendingPathComponent("Artifacts")
        func publish(_ key: String, inputs: [JobInput]) async throws -> (UUID, URL) {
            let job = try await store.enqueue(identity(chunk: key, inputs: inputs))
            let lease = try #require(try await store.claim(job.id, duration: 60))
            try #require(try await store.completeWithOutput(lease, expectedRevision: 0, format: .text, bytes: Data(key.utf8)))
            let database = try DatabaseQueue(path: fixture.database.path)
            let name = try await database.read { db in
                try String.fetchOne(db, sql: "SELECT fileName FROM job_outputs WHERE jobID = ?", arguments: [job.id.uuidString])
            }
            return (job.id, artifacts.appendingPathComponent(try #require(name)))
        }
        let (interrupted, live) = try await publish("interrupted", inputs: [source])
        let (missing, missingURL) = try await publish("missing", inputs: [source])
        let (changed, changedURL) = try await publish("changed", inputs: [source])
        let (shared, sharedURL) = try await publish("shared", inputs: [source, other])
        let (unrelated, unrelatedURL) = try await publish("unrelated", inputs: [other])
        await #expect(throws: JobStoreError.invalidQuery) {
            try await store.purgeFencedCommittedOutput(for: interrupted, source: source)
        }
        try #require(try await store.beginSourceDeletionFence(source))
        await #expect(throws: JobStoreError.invalidQuery) {
            try await store.purgeFencedSourceJobArtifacts(source)
        }
        #expect(try await store.sourceJobInventory(for: source).committedOutputs == 4)
        await #expect(throws: JobStoreError.invalidRecord) {
            try await store.purgeFencedCommittedOutput(for: shared, source: source)
        }
        await #expect(throws: JobStoreError.invalidRecord) {
            try await store.purgeFencedCommittedOutput(for: unrelated, source: source)
        }

        let writer = open(live.path, O_RDONLY | O_NOFOLLOW)
        try #require(writer >= 0)
        do {
            defer { close(writer) }
            try #require(flock(writer, LOCK_EX | LOCK_NB) == 0)
            await #expect(throws: JobStoreError.outputUnavailable) {
                try await store.purgeFencedCommittedOutput(for: interrupted, source: source)
            }
        }
        let work = Task {
            try await store.purgeFencedCommittedOutput(for: interrupted, source: source, afterQuarantine: {
                withUnsafeCurrentTask { $0?.cancel() }
            })
        }
        await #expect(throws: CancellationError.self) { try await work.value }
        let quarantined = artifacts.appendingPathComponent(".source-delete-\(live.lastPathComponent)")
        #expect(!FileManager.default.fileExists(atPath: live.path))
        #expect(try Data(contentsOf: quarantined) == Data("interrupted".utf8))
        #expect(try await store.sourceJobInventory(for: source).committedOutputs == 4)

        let reopened = try JobStore(root: fixture.root)
        #expect(try await reopened.purgeFencedCommittedOutput(for: interrupted, source: source) == .removed)
        #expect(!FileManager.default.fileExists(atPath: quarantined.path))
        #expect(try await reopened.purgeFencedCommittedOutput(for: interrupted, source: source) == .alreadyAbsent)
        try FileManager.default.removeItem(at: missingURL)
        #expect(try await reopened.purgeFencedCommittedOutput(for: missing, source: source) == .alreadyAbsent)
        let replacement = Data("CHANGED".utf8)
        try replacement.write(to: changedURL)
        await #expect(throws: JobStoreError.outputUnavailable) {
            try await reopened.purgeFencedCommittedOutput(for: changed, source: source)
        }
        #expect(try Data(contentsOf: changedURL) == replacement)
        try Data("changed".utf8).write(to: changedURL)
        let changedQuarantine = artifacts.appendingPathComponent(".source-delete-\(changedURL.lastPathComponent)")
        await #expect(throws: JobStoreError.outputUnavailable) {
            try await reopened.purgeFencedCommittedOutput(for: changed, source: source, afterQuarantine: {
                try? replacement.write(to: changedQuarantine)
            })
        }
        #expect(try Data(contentsOf: changedQuarantine) == replacement)
        await #expect(throws: JobStoreError.outputUnavailable) {
            try await reopened.purgeFencedCommittedOutput(for: changed, source: source)
        }
        #expect(try Data(contentsOf: sharedURL) == Data("shared".utf8))
        #expect(try Data(contentsOf: unrelatedURL) == Data("unrelated".utf8))
        #expect(try await reopened.sourceJobInventory(for: source).committedOutputs == 2)
    }

    @Test func sourceFenceRejectsMismatchedDigestWithoutChangingStore() async throws {
        let fixture = try JobFixture()
        defer { fixture.remove() }
        let store = try JobStore(root: fixture.root)
        let asset = UUID()
        let original = JobInput(assetID: asset, sha256: String(repeating: "0", count: 64))
        let changed = JobInput(assetID: asset, sha256: String(repeating: "1", count: 64))
        _ = try await store.enqueue(identity(inputs: [changed]))
        await #expect(throws: JobStoreError.invalidRecord) { try await store.beginSourceDeletionFence(original) }
        let db = try DatabaseQueue(path: fixture.database.path)
        let count = try await db.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM source_deletion_fences") }
        #expect(count == 0)
        #expect(try await store.enqueue(identity(chunk: "still-available", inputs: [original])).state == .queued)
    }

    @Test func sourceFenceDoesNotCommitAfterAnIncompleteScan() async throws {
        let fixture = try JobFixture()
        defer { fixture.remove() }
        let store = try JobStore(root: fixture.root)
        let source = JobInput(assetID: UUID(), sha256: String(repeating: "0", count: 64))
        for chunk in ["one", "two", "three"] {
            _ = try await store.enqueue(identity(chunk: chunk, inputs: [source]))
        }
        await #expect(throws: JobStoreError.invalidQuery) {
            try await store.beginSourceDeletionFence(source, maximumScannedJobs: 2)
        }
        let db = try DatabaseQueue(path: fixture.database.path)
        let count = try await db.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM source_deletion_fences") }
        #expect(count == 0)
        #expect(try await store.enqueue(identity(chunk: "still-available", inputs: [source])).state == .queued)
    }

    @Test func sourceFenceWinsAgainstAnOutputAlreadyWrittenToDisk() async throws {
        let fixture = try JobFixture()
        defer { fixture.remove() }
        let writer = try JobStore(root: fixture.root)
        let fenceStore = try JobStore(root: fixture.root)
        let source = JobInput(assetID: UUID(), sha256: String(repeating: "0", count: 64))
        let job = try await writer.enqueue(identity(inputs: [source]))
        let candidate = try await writer.claim(job.id, duration: 60)
        let lease = try #require(candidate)
        let ready = AsyncStream<Void>.makeStream()
        let resume = DispatchSemaphore(value: 0)
        let write = Task.detached {
            try await writer.completeWithOutputForTesting(lease, expectedRevision: 0, format: .text,
                bytes: Data("unpublished".utf8), afterWrite: {
                    ready.continuation.yield(())
                    _ = resume.wait(timeout: .now() + 15)
                })
        }
        let timeout = Task {
            do { try await Task.sleep(for: .seconds(15)); ready.continuation.finish() } catch {}
        }
        defer { timeout.cancel(); ready.continuation.finish(); resume.signal(); write.cancel() }
        var iterator = ready.stream.makeAsyncIterator()
        let prepared = await iterator.next() != nil
        try #require(prepared)
        #expect(try await fenceStore.beginSourceDeletionFence(source))
        let cleanupDB = try DatabaseQueue(path: fixture.database.path)
        let name = try #require(try await cleanupDB.read { db in
            try String.fetchOne(db, sql: "SELECT fileName FROM job_output_intents WHERE jobID = ?", arguments: [job.id.uuidString])
        })
        #expect(try await fenceStore.inspectOutputIntent(name, for: source) == .writerActive)
        await #expect(throws: JobStoreError.outputUnavailable) {
            try await fenceStore.purgeFencedOutputIntent(name, for: source)
        }
        resume.signal()
        await #expect(throws: JobStoreError.outputCommitUncertain) { try await write.value }
        let db = try DatabaseQueue(path: fixture.database.path)
        let count = try await db.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM job_outputs WHERE jobID = ?", arguments: [job.id.uuidString]) }
        #expect(count == 0)
        let intent = try await db.read { db in
            try Data.fetchOne(db, sql: "SELECT identity FROM job_output_intents WHERE jobID = ?", arguments: [job.id.uuidString])
        }
        let observed = try #require(intent)
        let storedIdentity = try JSONDecoder().decode(JobIdentity.self, from: observed)
        #expect(storedIdentity.inputs == [source])
        let inventory = try await fenceStore.sourceJobInventory(for: source)
        #expect(inventory.isComplete && inventory.relatedJobs == 1 && inventory.outputIntents == 1)
        let unrelated = JobInput(assetID: UUID(), sha256: source.sha256)
        #expect(try await fenceStore.sourceJobInventory(for: unrelated).outputIntents == 0)

        let artifacts = fixture.root.appendingPathComponent("Artifacts")
        let file = artifacts.appendingPathComponent(name)
        let saved = artifacts.appendingPathComponent("saved-intent-inode")
        let original = Data("unpublished".utf8)
        #expect(try Data(contentsOf: file) == original)
        try Data("partial".utf8).write(to: file)
        await #expect(throws: JobStoreError.outputUnavailable) {
            try await fenceStore.purgeFencedOutputIntent(name, for: source)
        }
        try original.write(to: file)
        try FileManager.default.moveItem(at: file, to: saved)
        try original.write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        await #expect(throws: JobStoreError.outputUnavailable) {
            try await fenceStore.purgeFencedOutputIntent(name, for: source)
        }
        #expect(try Data(contentsOf: file) == original)
        try FileManager.default.removeItem(at: file)
        try FileManager.default.moveItem(at: saved, to: file)

        let cleanup = Task {
            try await fenceStore.purgeFencedOutputIntent(name, for: source, afterQuarantine: {
                withUnsafeCurrentTask { $0?.cancel() }
            })
        }
        await #expect(throws: CancellationError.self) { try await cleanup.value }
        let quarantine = artifacts.appendingPathComponent(".source-delete-\(name)")
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(try Data(contentsOf: quarantine) == original)
        #expect(try await fenceStore.sourceJobInventory(for: source).outputIntents == 1)

        let reopened = try JobStore(root: fixture.root)
        let clean = try await reopened.purgeFencedSourceJobArtifacts(source)
        #expect(clean.outputIntents == 0 && clean.committedOutputs == 0)
        #expect(!FileManager.default.fileExists(atPath: quarantine.path))
        #expect(try await reopened.purgeFencedOutputIntent(name, for: source) == .alreadyAbsent)
        #expect(try await reopened.sourceJobInventory(for: source).outputIntents == 0)
    }

    @Test func sourceInventoryIncludesSharedAndMismatchedJobsAndReportsTruncation() async throws {
        let fixture = try JobFixture()
        defer { fixture.remove() }
        let store = try JobStore(root: fixture.root)
        let source = JobInput(assetID: UUID(), sha256: String(repeating: "0", count: 64))
        let other = JobInput(assetID: UUID(), sha256: String(repeating: "1", count: 64))
        let first = try await store.enqueue(identity(inputs: [source]))
        let candidate = try await store.claim(first.id, duration: 60)
        let lease = try #require(candidate)
        #expect(try await store.completeWithOutput(lease, expectedRevision: 0, format: .text, bytes: Data("output".utf8)))
        let shared = try await store.enqueue(identity(chunk: "shared", inputs: [source, other]))
        #expect(try await store.claim(shared.id, duration: 60) != nil)
        _ = try await store.enqueue(identity(chunk: "other-digest", inputs: [.init(assetID: source.assetID, sha256: other.sha256)]))
        _ = try await store.enqueue(identity(chunk: "unrelated", inputs: [other]))
        let db = try DatabaseQueue(path: fixture.database.path)
        try await db.write { db in
            try db.execute(sql: "INSERT INTO speech_corrections(jobID, revision, artifactSHA256, text, createdAt) VALUES (?, 1, ?, ?, 1)",
                           arguments: [first.id.uuidString, source.sha256, Data("correction".utf8)])
            try db.execute(sql: "INSERT INTO speech_approvals(jobID, fingerprint, approvalID, localeIdentifier, approvedAt) VALUES (?, ?, ?, 'en-US', 1)",
                           arguments: [shared.id.uuidString, "synthetic", UUID().uuidString])
        }
        let inventory = try await store.sourceJobInventory(for: source)
        #expect(inventory.isComplete && inventory.scannedJobs == 4 && inventory.relatedJobs == 3)
        #expect(inventory.sharedInputJobs == 1 && inventory.differentDigestJobs == 1 && inventory.runningJobs == 1)
        #expect(inventory.committedOutputs == 1 && inventory.correctionRevisions == 1 && inventory.speechApprovals == 1)
        let partial = try await store.sourceJobInventory(for: source, maximumScannedJobs: 2)
        #expect(!partial.isComplete && partial.scannedJobs == 2 && partial.relatedJobs == 2)
        await #expect(throws: JobStoreError.invalidQuery) {
            try await store.sourceJobInventory(for: .init(assetID: source.assetID, sha256: "bad"))
        }
        try await db.write { db in try db.execute(sql: "UPDATE jobs SET identity = X'7B' WHERE id = ?", arguments: [shared.id.uuidString]) }
        await #expect(throws: JobStoreError.invalidRecord) { try await store.sourceJobInventory(for: source) }
    }

    @Test func identityHasStableUnambiguousFingerprint() throws {
        let original = identity()
        let originalFingerprint = try original.fingerprint()
        #expect(originalFingerprint == "089300345d5b83c669ecd9487a855ce8cd85d4251825a329549b51a01855e9bf")
        let variants = [identity(stage: "translate"), identity(chunk: "0"), identity(scope: "other"),
                        identity(settings: "settings2"), identity(policy: "policy2"),
                        identity(authorization: "authorization2"), identity(provider: "remote"),
                        identity(account: "account2"), identity(tenant: "tenant2"),
                        identity(pipeline: "pipeline2"), identity(configuration: String(repeating: "3", count: 64)),
                        identity(runtimeID: "runtime-other"), identity(runtime: "runtime2"),
                        identity(modelID: "model-other"), identity(model: "model2"),
                        identity(promptID: "prompt-other"), identity(prompt: "prompt2"),
                        identity(schemaID: "schema-other"), identity(schema: "schema2"),
                        identity(digest: String(repeating: "1", count: 64)),
                        identity(asset: UUID(uuidString: "00000000-0000-0000-0000-000000000002")!)]
        let fingerprints = try variants.map { try $0.fingerprint() }
        #expect(Set(fingerprints).count == variants.count)
        #expect(!fingerprints.contains(originalFingerprint))
        let left = try identity(stage: "a", scope: "bc").fingerprint()
        let right = try identity(stage: "ab", scope: "c").fingerprint()
        #expect(left != right)
        let firstInput = JobInput(assetID: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!, sha256: String(repeating: "0", count: 64))
        let secondInput = JobInput(assetID: UUID(uuidString: "00000000-0000-0000-0000-000000000002")!, sha256: String(repeating: "1", count: 64))
        let forward = try identity(inputs: [firstInput, secondInput]).fingerprint()
        let reverse = try identity(inputs: [secondInput, firstInput]).fingerprint()
        #expect(forward != reverse)
    }

    @Test func invalidInputsFailBeforeAnyJobIsWritten() async throws {
        let fixture = try JobFixture()
        defer { fixture.remove() }
        let store = try JobStore(root: fixture.root)
        for invalid in [identity(digest: "BAD"), identity(scope: ""), identity(scope: "has space"),
                        identity(scope: "é"), identity(inputs: []), identity(configuration: "bad"),
                        identity(stage: String(repeating: "a", count: 257))] {
            await #expect(throws: JobStoreError.invalidIdentity) { try await store.enqueue(invalid) }
        }
        #expect(try await store.registeredJobs().jobs.isEmpty)
    }

    @Test func enqueueIsIdempotentAcrossConnectionsAndReopening() async throws {
        let fixture = try JobFixture()
        defer { fixture.remove() }
        let first = try JobStore(root: fixture.root)
        let second = try JobStore(root: fixture.root)
        async let a = first.enqueue(identity())
        async let b = second.enqueue(identity())
        let (one, two) = try await (a, b)
        #expect(one == two)
        let other = try await first.enqueue(identity(chunk: "part-1"))
        #expect(one.id != other.id)
        let reopened = try JobStore(root: fixture.root)
        let firstPage = try await reopened.registeredJobs(limit: 1)
        #expect(firstPage.jobs.map(\.id) == [one.id])
        #expect(firstPage.hasMore)
        let secondPage = try await reopened.registeredJobs(after: firstPage.nextCursor, limit: 1)
        #expect(secondPage.jobs.map(\.id) == [other.id])
        #expect(!secondPage.hasMore)
        let emptyPage = try await reopened.registeredJobs(after: secondPage.nextCursor)
        #expect(emptyPage.jobs.isEmpty && emptyPage.nextCursor == secondPage.nextCursor)
        let later = try await reopened.enqueue(identity(chunk: "part-2"))
        #expect(try await reopened.registeredJobs(after: emptyPage.nextCursor).jobs.map(\.id) == [later.id])
        await #expect(throws: JobStoreError.invalidQuery) { try await reopened.registeredJobs(after: -1) }
        await #expect(throws: JobStoreError.invalidQuery) { try await reopened.registeredJobs(limit: 0) }
        await #expect(throws: JobStoreError.invalidQuery) { try await reopened.registeredJobs(limit: 1_001) }
        #expect(try await reopened.enqueue(identity()) == one)
        let permissions = try FileManager.default.attributesOfItem(atPath: fixture.database.path)[.posixPermissions] as? NSNumber
        #expect(permissions?.intValue == 0o600)
    }

    @Test func malformedRowsFailWithoutBeingDeleted() async throws {
        let fixture = try JobFixture()
        defer { fixture.remove() }
        let store = try JobStore(root: fixture.root)
        _ = try await store.enqueue(identity())
        let db = try DatabaseQueue(path: fixture.database.path)
        try await db.write { db in try db.execute(sql: "UPDATE jobs SET identity = X'7B'") }
        await #expect(throws: JobStoreError.invalidRecord) { try await store.registeredJobs() }
        await #expect(throws: JobStoreError.invalidRecord) { try await store.enqueue(identity()) }
        let count = try await db.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM jobs") }
        #expect(count == 1)
    }

    @Test func refusesUnknownDatabaseAndSymbolicLinkWithoutReplacingThem() throws {
        let fixture = try JobFixture()
        defer { fixture.remove() }
        try FileManager.default.createDirectory(at: fixture.root, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let unknown = try DatabaseQueue(path: fixture.database.path)
        try unknown.write { db in try db.execute(sql: "CREATE TABLE sentinel(value TEXT); INSERT INTO sentinel VALUES ('keep')") }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fixture.database.path)
        #expect(throws: JobStoreError.unavailable) { try JobStore(root: fixture.root) }
        #expect(try unknown.read { db in try String.fetchOne(db, sql: "SELECT value FROM sentinel") } == "keep")
        let linkedRoot = fixture.base.appendingPathComponent("linked")
        try FileManager.default.createSymbolicLink(at: linkedRoot, withDestinationURL: fixture.root)
        #expect(throws: JobStoreError.unavailable) { try JobStore(root: linkedRoot) }
    }

    @Test func refusesNewerSchemaWithoutDiscardingJobs() async throws {
        let fixture = try JobFixture()
        defer { fixture.remove() }
        let store = try JobStore(root: fixture.root)
        _ = try await store.enqueue(identity())
        let db = try DatabaseQueue(path: fixture.database.path)
        try await db.writeWithoutTransaction { db in try db.execute(sql: "PRAGMA user_version = 18") }
        #expect(throws: JobStoreError.unavailable) { try JobStore(root: fixture.root) }
        let count = try await db.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM jobs") }
        #expect(count == 1)
    }

    @Test func refusesLinkedDatabaseAndNonPrivateDirectoryWithoutChangingThem() throws {
        let fixture = try JobFixture()
        defer { fixture.remove() }
        try FileManager.default.createDirectory(at: fixture.root, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let target = fixture.base.appendingPathComponent("target")
        try Data("keep".utf8).write(to: target)
        try FileManager.default.createSymbolicLink(at: fixture.database, withDestinationURL: target)
        #expect(throws: JobStoreError.unavailable) { try JobStore(root: fixture.root) }
        #expect(try Data(contentsOf: target) == Data("keep".utf8))
        try FileManager.default.removeItem(at: fixture.database)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fixture.root.path)
        #expect(throws: JobStoreError.unavailable) { try JobStore(root: fixture.root) }
        let permissions = try FileManager.default.attributesOfItem(atPath: fixture.root.path)[.posixPermissions] as? NSNumber
        #expect(permissions?.intValue == 0o755)
    }

    @Test func doesNotAdoptAnOrphanedJournalForANewDatabase() throws {
        let fixture = try JobFixture()
        defer { fixture.remove() }
        try FileManager.default.createDirectory(at: fixture.root, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let orphan = fixture.root.appendingPathComponent("jobs.sqlite-journal")
        let bytes = Data("preserve orphan".utf8)
        try bytes.write(to: orphan)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: orphan.path)
        #expect(throws: JobStoreError.unavailable) { try JobStore(root: fixture.root) }
        #expect(try Data(contentsOf: orphan) == bytes)
    }

    private func identity(
        stage: String = "transcribe", chunk: String? = nil, scope: String = "scope",
        settings: String = "settings1", policy: String = "policy1", authorization: String = "authorization1",
        provider: String = "local", account: String = "account-none", tenant: String = "tenant-none",
        pipeline: String = "pipeline1", configuration: String = String(repeating: "2", count: 64),
        runtimeID: String = "runtime", runtime: String = "runtime1", modelID: String = "model", model: String = "model1",
        promptID: String = "prompt", prompt: String = "prompt1", schemaID: String = "schema", schema: String = "schema1",
        digest: String = String(repeating: "0", count: 64),
        asset: UUID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!, inputs: [JobInput]? = nil
    ) -> JobIdentity {
        JobIdentity(inputs: inputs ?? [JobInput(assetID: asset, sha256: digest)], stage: stage, chunk: chunk,
                    scopeID: scope, settingsRevision: settings, policyRevision: policy,
                    authorizationRevision: authorization, providerID: provider, accountReference: account,
                    tenantReference: tenant, pipelineVersion: pipeline, configurationSHA256: configuration,
                    runtimeID: runtimeID, runtimeVersion: runtime, modelID: modelID,
                    modelVersion: model, promptID: promptID, promptVersion: prompt,
                    outputSchemaID: schemaID, outputSchemaVersion: schema)
    }
}

private struct JobFixture {
    let base: URL
    var root: URL { base.appendingPathComponent("private-library", isDirectory: true) }
    var database: URL { root.appendingPathComponent("jobs.sqlite") }

    init() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("RecollectJobs-\(UUID())")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
    }
    func remove() { try? FileManager.default.removeItem(at: base) }
}
