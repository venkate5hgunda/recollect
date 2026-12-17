import Dispatch
import Foundation
import GRDB
import Testing
@testable import RecollectCore

@Suite(.serialized)
struct JobInputFileSnapshotTests {
    @Test func jobOnlyFenceInvalidatesPreviouslyVerifiedFileSnapshot() async throws {
        let fixture = try FileSnapshotFixture()
        defer { fixture.remove() }
        let library = try RecordingLibrary(root: fixture.library)
        let original = try await library.importFile(at: fixture.source(Data("private".utf8)))
        let input = JobInput(assetID: original.id, sha256: original.sha256)
        let snapshot = try await library.verifiedFileJobInputForTesting(input, temporaryRoot: fixture.temporary,
                                                                       availableSpace: { _ in UInt64.max })
        let independent = try RecordingLibrary(root: fixture.library)
        #expect(try await independent.isCurrentJobInput(snapshot))
        let jobs = try JobStore(root: fixture.library.appendingPathComponent("Jobs"))
        #expect(try await jobs.beginSourceDeletionFence(input))
        #expect(!(try await independent.isCurrentJobInput(snapshot)))
        await #expect(throws: RecordingLibraryError.integrityCheckFailed) { try await independent.verifiedFileJobInput(input) }
    }

    @Test func snapshotsLargerInputsWithBoundedReadsAndOneLiveCopy() async throws {
        let fixture = try FileSnapshotFixture()
        defer { fixture.remove() }
        let store = try RecordingLibrary(root: fixture.library)
        let bytes = Data(repeating: 0x47, count: RecordingLibrary.maximumJobInputSnapshotBytes + 512)
        let recording = try await store.importFile(at: fixture.source(bytes))
        let input = JobInput(assetID: recording.id, sha256: recording.sha256)
        await #expect(throws: RecordingLibraryError.snapshotTooLarge) { try await store.verifiedJobInput(input) }
        var snapshot: JobInputFileSnapshot? = try await store.verifiedFileJobInputForTesting(input, temporaryRoot: fixture.temporary,
                                                                                             availableSpace: { _ in UInt64.max })
        #expect(snapshot?.byteCount == Int64(bytes.count))
        #expect(try snapshot?.read(offset: 17, count: 32) == Data(repeating: 0x47, count: 32))
        #expect(try snapshot?.read(offset: Int64(bytes.count), count: 0) == Data())
        if let current = snapshot { #expect(try await store.isCurrentJobInput(current)) }
        #expect(throws: RecordingLibraryError.invalidSnapshotRange) { try snapshot?.read(offset: -1, count: 1) }
        #expect(throws: RecordingLibraryError.invalidSnapshotRange) { try snapshot?.read(offset: 0, count: JobInputFileSnapshot.maximumReadBytes + 1) }
        await #expect(throws: RecordingLibraryError.snapshotBusy) {
            try await store.verifiedFileJobInputForTesting(input, temporaryRoot: fixture.temporary, availableSpace: { _ in UInt64.max })
        }
        // Even identical bytes under a replacement inode are not the verified source entry.
        try bytes.write(to: fixture.original(recording), options: .atomic)
        if let current = snapshot { #expect(!(try await store.isCurrentJobInput(current))) }
        #expect(try snapshot?.read(offset: 0, count: 4) == Data(repeating: 0x47, count: 4))
        snapshot = nil
        let wave = Data([82,73,70,70,40,0,0,0,87,65,86,69,102,109,116,32,16,0,0,0,
                         1,0,1,0,128,62,0,0,0,125,0,0,2,0,16,0,100,97,116,97,4,0,0,0,0,128,0,0])
        let nextRecording = try await store.importFile(at: fixture.source(wave))
        let nextInput = JobInput(assetID: nextRecording.id, sha256: nextRecording.sha256)
        let next = try await store.verifiedFileJobInputForTesting(nextInput, temporaryRoot: fixture.temporary, availableSpace: { _ in UInt64.max })
        let audio = try MonoPCM16(snapshot: next)
        let plan = try PCMChunkPlan(audio: audio, secondsPerChunk: 1)
        let chunk = try plan.chunk(at: 0)
        #expect(try chunk.readFrames(start: 0, count: 2) == [-1, 0])
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.temporary.path).isEmpty)
    }

    @Test func failuresAndCancellationReleaseTheSnapshotSlot() async throws {
        let fixture = try FileSnapshotFixture()
        defer { fixture.remove() }
        let store = try RecordingLibrary(root: fixture.library)
        let bytes = Data(repeating: 0x31, count: 1_048_700)
        let recording = try await store.importFile(at: fixture.source(bytes))
        let input = JobInput(assetID: recording.id, sha256: recording.sha256)
        await #expect(throws: RecordingLibraryError.snapshotStorageUnavailable) {
            try await store.verifiedFileJobInputForTesting(input, temporaryRoot: fixture.temporary, availableSpace: { _ in 0 })
        }
        let cancelled = Task {
            try await store.verifiedFileJobInputForTesting(input, temporaryRoot: fixture.temporary, availableSpace: { _ in UInt64.max },
                                                            afterFirstRead: { withUnsafeCurrentTask { $0?.cancel() } })
        }
        await #expect(throws: CancellationError.self) { try await cancelled.value }
        let snapshot = try await store.verifiedFileJobInputForTesting(input, temporaryRoot: fixture.temporary, availableSpace: { _ in UInt64.max })
        #expect(try snapshot.read(offset: 0, count: 4) == Data(repeating: 0x31, count: 4))
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.temporary.path).isEmpty)
    }

    @Test func rejectsSourceReplacementDuringCopy() async throws {
        let fixture = try FileSnapshotFixture()
        defer { fixture.remove() }
        let store = try RecordingLibrary(root: fixture.library)
        let bytes = Data(repeating: 0x41, count: 1_048_700)
        let recording = try await store.importFile(at: fixture.source(bytes))
        let input = JobInput(assetID: recording.id, sha256: recording.sha256)
        let original = fixture.original(recording)
        await #expect(throws: RecordingLibraryError.integrityCheckFailed) {
            try await store.verifiedFileJobInputForTesting(input, temporaryRoot: fixture.temporary, availableSpace: { _ in UInt64.max }) {
                try? Data(repeating: 0x42, count: bytes.count).write(to: original, options: .atomic)
            }
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.temporary.path).isEmpty)
    }

    @Test func defaultTemporaryStorageHandlesAnEmptyOriginal() async throws {
        let fixture = try FileSnapshotFixture()
        defer { fixture.remove() }
        let store = try RecordingLibrary(root: fixture.library)
        let recording = try await store.importFile(at: fixture.source(Data()))
        let input = JobInput(assetID: recording.id, sha256: recording.sha256)
        let snapshot = try await store.verifiedFileJobInput(input)
        #expect(snapshot.byteCount == 0)
        #expect(try snapshot.read(offset: 0, count: 0).isEmpty)
    }

    @Test func copyingDoesNotHoldTheLibraryActor() async throws {
        let fixture = try FileSnapshotFixture()
        defer { fixture.remove() }
        let store = try RecordingLibrary(root: fixture.library)
        let recording = try await store.importFile(at: fixture.source(Data(repeating: 0x52, count: 1_048_700)))
        let input = JobInput(assetID: recording.id, sha256: recording.sha256)
        let started = AsyncStream<Void>.makeStream(), resume = DispatchSemaphore(value: 0)
        let copy = Task {
            try await store.verifiedFileJobInputForTesting(input, temporaryRoot: fixture.temporary, availableSpace: { _ in UInt64.max }) {
                started.continuation.yield(())
                _ = resume.wait(timeout: .now() + 10)
            }
        }
        let timeout = Task {
            do { try await Task.sleep(for: .seconds(5)); started.continuation.finish() } catch {}
        }
        defer { timeout.cancel(); started.continuation.finish(); resume.signal(); copy.cancel() }
        var iterator = started.stream.makeAsyncIterator()
        let signalled = await iterator.next() != nil
        try #require(signalled)
        let activeDirectories = try FileManager.default.contentsOfDirectory(at: fixture.temporary, includingPropertiesForKeys: nil)
        #expect(activeDirectories.count == 1)
        if let directory = activeDirectories.first {
            #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
        }
        let start = ContinuousClock.now
        let loaded = try await store.load()
        let elapsed = start.duration(to: .now)
        #expect(loaded.recordings.contains { $0.id == recording.id })
        #expect(elapsed < .seconds(3))
        resume.signal()
        let snapshot = try await copy.value
        #expect(snapshot.byteCount == recording.byteCount)
    }

    @Test func speechArtifactsBindVerifiedSourceIdentityAndCurrentLease() async throws {
        let fixture = try FileSnapshotFixture()
        defer { fixture.remove() }
        let library = try RecordingLibrary(root: fixture.library)
        let wave = Data([82,73,70,70,40,0,0,0,87,65,86,69,102,109,116,32,16,0,0,0,
                         1,0,1,0,128,62,0,0,0,125,0,0,2,0,16,0,100,97,116,97,4,0,0,0,0,128,0,0])
        let recording = try await library.importFile(at: fixture.source(wave))
        let input = JobInput(assetID: recording.id, sha256: recording.sha256)
        let snapshot = try await library.verifiedFileJobInputForTesting(input, temporaryRoot: fixture.temporary, availableSpace: { _ in UInt64.max })
        let audio = try MonoPCM16(snapshot: snapshot)
        let chunk = try PCMChunkPlan(audio: audio).chunk(at: 0)
        #expect(chunk.sourceInput == input)
        let word = LocalSpeechWord(text: "hello", startSeconds: 0, durationSeconds: 0, confidence: 0.5)
        let transcript = try AppleOnDeviceSpeech.validate(localeIdentifier: "en-US", text: "hello", words: [word], duration: chunk.durationSeconds)
        // Synthetic recognition exercises storage; no real speech model runs in this test.
        let recognition = SpeechChunkRecognition(chunk: chunk, transcript: transcript)
        let identity = try speechIdentity(input: input, chunk: chunk, scope: "scope", pipeline: "one")
        let jobs = try JobStore(root: fixture.base.appendingPathComponent("jobs"))
        let job = try await jobs.enqueue(identity)
        let approvalCandidate = try await jobs.approveLocalSpeech(job.id, expectedIdentity: identity, localeIdentifier: "en-US")
        let approval = try #require(approvalCandidate)
        let candidate = try await jobs.claimApprovedSpeech(approval, duration: 60)
        let lease = try #require(candidate)
        let wrongInput = JobInput(assetID: UUID(), sha256: input.sha256)
        let mismatchedSource = try speechIdentity(input: wrongInput, chunk: chunk, scope: "scope", pipeline: "one")
        await #expect(throws: SpeechChunkArtifactError.invalid) {
            try await jobs.completeSpeechChunk(lease, approval: approval, expectedRevision: 0, identity: mismatchedSource, recognition: recognition)
        }
        let unbound = try PCMChunkPlan(audio: MonoPCM16(data: wave)).chunk(at: 0)
        await #expect(throws: SpeechChunkArtifactError.invalid) {
            try await jobs.completeSpeechChunk(lease, approval: approval, expectedRevision: 0, identity: identity,
                                               recognition: SpeechChunkRecognition(chunk: unbound, transcript: transcript))
        }
        let wrongLocale = try AppleOnDeviceSpeech.validate(localeIdentifier: "fr-FR", text: "hello", words: [word], duration: chunk.durationSeconds)
        await #expect(throws: SpeechChunkArtifactError.invalid) {
            try await jobs.completeSpeechChunk(lease, approval: approval, expectedRevision: 0, identity: identity,
                                               recognition: SpeechChunkRecognition(chunk: chunk, transcript: wrongLocale))
        }
        let wrongScope = try speechIdentity(input: input, chunk: chunk, scope: "other", pipeline: "one")
        #expect(!(try await jobs.completeSpeechChunk(lease, approval: approval, expectedRevision: 0, identity: wrongScope, recognition: recognition)))
        #expect(!(try await jobs.completeSpeechChunk(lease, approval: approval, expectedRevision: 1, identity: identity, recognition: recognition)))
        #expect(try await jobs.completeSpeechChunk(lease, approval: approval, expectedRevision: 0, identity: identity, recognition: recognition))
        // Recreate the version 11 schema and verify migration preserves the committed output.
        let database = try DatabaseQueue(path: fixture.base.appendingPathComponent("jobs/jobs.sqlite").path)
        try await database.write { db in
            try db.execute(sql: """
                DROP TABLE IF EXISTS job_output_intents;
                DROP TRIGGER IF EXISTS source_fence_job_insert;
                DROP TRIGGER IF EXISTS source_fence_job_update;
                DROP TRIGGER IF EXISTS source_fence_output_insert;
                DROP TRIGGER IF EXISTS source_fence_approval_insert;
                DROP TRIGGER IF EXISTS source_fence_correction_insert;
                DROP TABLE IF EXISTS source_deletion_fences;
                DROP TABLE IF EXISTS speech_correction_heads;
                DROP TABLE speech_corrections;
                DELETE FROM grdb_migrations WHERE identifier IN ('jobs-v17-output-intent-index', 'jobs-v16-output-intents', 'jobs-v15-source-deletion-fences', 'jobs-v14-correction-deletion-generation', 'jobs-v12-speech-corrections', 'jobs-v13-speech-correction-heads');
                PRAGMA user_version = 11;
                """)
        }
        let reopened = try JobStore(root: fixture.base.appendingPathComponent("jobs"))
        let result = try await reopened.committedSpeechChunk(for: job.id, approval: approval)
        #expect(result.jobID == job.id && result.generation == lease.generation && result.checkpointRevision == 0 && result.identity == identity)
        #expect(result.startFrame == chunk.startFrame && result.frameCount == chunk.frameCount && result.transcript == transcript)
        #expect(try await jobs.speechCorrections(for: job.id, approval: approval, expectedArtifact: result).corrections.isEmpty)
        let firstCorrection = try await jobs.saveSpeechCorrection(for: job.id, approval: approval, expectedArtifact: result, expectedRevision: 0, text: "corrected")
        let secondCorrection = try await reopened.saveSpeechCorrection(for: job.id, approval: approval, expectedArtifact: result, expectedRevision: 1, text: "revised")
        #expect(firstCorrection.revision == 1 && secondCorrection.revision == 2)
        #expect(firstCorrection.artifactSHA256 == secondCorrection.artifactSHA256)
        // Upgrade a version 12 database containing real correction rows.
        try await database.write { db in
            try db.execute(sql: """
                DROP TABLE IF EXISTS job_output_intents;
                DROP TRIGGER IF EXISTS source_fence_job_insert;
                DROP TRIGGER IF EXISTS source_fence_job_update;
                DROP TRIGGER IF EXISTS source_fence_output_insert;
                DROP TRIGGER IF EXISTS source_fence_approval_insert;
                DROP TRIGGER IF EXISTS source_fence_correction_insert;
                DROP TABLE IF EXISTS source_deletion_fences;
                DROP TABLE speech_correction_heads;
                DELETE FROM grdb_migrations WHERE identifier IN ('jobs-v17-output-intent-index', 'jobs-v16-output-intents', 'jobs-v15-source-deletion-fences', 'jobs-v13-speech-correction-heads', 'jobs-v14-correction-deletion-generation');
                PRAGMA user_version = 12;
                """)
        }
        let migrated = try JobStore(root: fixture.base.appendingPathComponent("jobs"))
        let migratedHistory = try await migrated.speechCorrections(for: job.id, approval: approval, expectedArtifact: result)
        #expect(migratedHistory.headRevision == 2 && migratedHistory.deletionGeneration == 0 && migratedHistory.corrections == [firstCorrection, secondCorrection])
        #expect(try await reopened.speechCorrectionDeletionGeneration(for: result) == 0)
        // A version 13 head migrates without losing existing correction history.
        try await database.write { db in
            try db.execute(sql: """
                DROP TABLE IF EXISTS job_output_intents;
                DROP TRIGGER IF EXISTS source_fence_job_insert;
                DROP TRIGGER IF EXISTS source_fence_job_update;
                DROP TRIGGER IF EXISTS source_fence_output_insert;
                DROP TRIGGER IF EXISTS source_fence_approval_insert;
                DROP TRIGGER IF EXISTS source_fence_correction_insert;
                DROP TABLE IF EXISTS source_deletion_fences;
                DROP TRIGGER correction_deletion_generation;
                ALTER TABLE speech_correction_heads DROP COLUMN deletionGeneration;
                DELETE FROM grdb_migrations WHERE identifier IN ('jobs-v17-output-intent-index', 'jobs-v16-output-intents', 'jobs-v14-correction-deletion-generation', 'jobs-v15-source-deletion-fences');
                PRAGMA user_version = 13;
                """)
        }
        let migratedV13 = try JobStore(root: fixture.base.appendingPathComponent("jobs"))
        let v13History = try await migratedV13.speechCorrections(for: job.id, approval: approval, expectedArtifact: result)
        #expect(v13History.deletionGeneration == 0 && v13History.corrections == [firstCorrection, secondCorrection])
        let firstPage = try await jobs.speechCorrections(for: job.id, approval: approval, expectedArtifact: result, limit: 1)
        #expect(firstPage.corrections == [firstCorrection] && firstPage.hasMore && firstPage.nextRevision == 1)
        let secondPage = try await reopened.speechCorrections(for: job.id, approval: approval, expectedArtifact: result, after: firstPage.nextRevision, limit: 1)
        #expect(secondPage.corrections == [secondCorrection] && !secondPage.hasMore)
        await #expect(throws: SpeechCorrectionError.conflict) {
            try await jobs.saveSpeechCorrection(for: job.id, approval: approval, expectedArtifact: result, expectedRevision: 1, text: "stale")
        }
        await #expect(throws: SpeechCorrectionError.tooLarge) {
            try await jobs.saveSpeechCorrection(for: job.id, approval: approval, expectedArtifact: result, expectedRevision: 2, text: String(repeating: "x", count: 65_537))
        }
        #expect(try await jobs.committedSpeechChunk(for: job.id, approval: approval) == result)
        let assembly = try SpeechTranscriptAssembly(chunks: [result], verifiedAudio: audio)
        #expect(assembly.frameCount == audio.frameCount && assembly.sampleRate == audio.sampleRate)
        #expect(assembly.chunks == [result])
        let storedAssembly = try await reopened.committedSpeechAssembly(approvals: [approval], verifiedAudio: audio)
        #expect(storedAssembly.chunks == [result])
        await #expect(throws: JobStoreError.invalidQuery) {
            try await reopened.committedSpeechAssembly(approvals: [approval, approval], verifiedAudio: audio)
        }
        let memoryAudio = try MonoPCM16(data: wave)
        #expect(throws: SpeechTranscriptAssemblyError.unverifiedSource) {
            try SpeechTranscriptAssembly(chunks: [result], verifiedAudio: memoryAudio)
        }
        let foreign = SpeechChunkArtifact(version: result.version, jobID: result.jobID, generation: result.generation,
                                          checkpointRevision: result.checkpointRevision, identity: mismatchedSource,
                                          sampleRate: result.sampleRate, startFrame: result.startFrame,
                                          frameCount: result.frameCount, transcript: result.transcript)
        await #expect(throws: SpeechCorrectionError.unavailable) {
            try await jobs.speechCorrections(for: job.id, approval: approval, expectedArtifact: foreign)
        }
        await #expect(throws: SpeechCorrectionError.unavailable) {
            try await jobs.saveSpeechCorrection(for: job.id, approval: approval, expectedArtifact: foreign,
                                                expectedRevision: 2, text: "wrong source")
        }
        let changedOutput = SpeechChunkArtifact(version: result.version, jobID: result.jobID, generation: result.generation,
                                                checkpointRevision: result.checkpointRevision, identity: result.identity,
                                                sampleRate: result.sampleRate, startFrame: result.startFrame,
                                                frameCount: result.frameCount, transcript: wrongLocale)
        await #expect(throws: SpeechCorrectionError.unavailable) {
            try await jobs.speechCorrections(for: job.id, approval: approval, expectedArtifact: changedOutput)
        }
        await #expect(throws: SpeechCorrectionError.unavailable) {
            try await jobs.speechCorrectionDeletionGeneration(for: changedOutput)
        }
        await #expect(throws: SpeechCorrectionError.unavailable) {
            try await jobs.saveSpeechCorrection(for: job.id, approval: approval, expectedArtifact: changedOutput,
                                                expectedRevision: 2, text: "wrong output")
        }
        #expect(try await jobs.speechCorrections(for: job.id, approval: approval, expectedArtifact: result).corrections == [firstCorrection, secondCorrection])
        #expect(throws: SpeechTranscriptAssemblyError.inconsistentIdentity) {
            try SpeechTranscriptAssembly(chunks: [foreign], verifiedAudio: audio)
        }
        var shortWave = wave
        shortWave[4] = 38
        shortWave[40] = 2
        shortWave.removeLast(2)
        let shortChunk = try PCMChunkPlan(audio: MonoPCM16(data: shortWave)).chunk(at: 0)
        let partialIdentity = try speechIdentity(input: input, chunk: shortChunk, scope: "scope", pipeline: "one")
        let partial = SpeechChunkArtifact(version: 1, jobID: result.jobID, generation: result.generation,
                                          checkpointRevision: result.checkpointRevision, identity: partialIdentity,
                                          sampleRate: shortChunk.sampleRate, startFrame: shortChunk.startFrame,
                                          frameCount: shortChunk.frameCount, transcript: transcript)
        #expect(throws: SpeechTranscriptAssemblyError.invalidCoverage) {
            try SpeechTranscriptAssembly(chunks: [partial], verifiedAudio: audio)
        }
        var slowerWave = wave
        slowerWave[24] = 0x40; slowerWave[25] = 0x1f
        slowerWave[28] = 0x80; slowerWave[29] = 0x3e
        let slowerChunk = try PCMChunkPlan(audio: MonoPCM16(data: slowerWave)).chunk(at: 0)
        let slowerIdentity = try speechIdentity(input: input, chunk: slowerChunk, scope: "scope", pipeline: "one")
        let slower = SpeechChunkArtifact(version: 1, jobID: result.jobID, generation: result.generation,
                                         checkpointRevision: result.checkpointRevision, identity: slowerIdentity,
                                         sampleRate: slowerChunk.sampleRate, startFrame: slowerChunk.startFrame,
                                         frameCount: slowerChunk.frameCount, transcript: transcript)
        #expect(throws: SpeechTranscriptAssemblyError.inconsistentIdentity) {
            try SpeechTranscriptAssembly(chunks: [slower], verifiedAudio: audio)
        }
        let started = AsyncStream<Void>.makeStream(), resume = DispatchSemaphore(value: 0)
        let reading = Task.detached {
            try await reopened.committedSpeechAssemblyForTesting(approvals: [approval], verifiedAudio: audio) {
                started.continuation.yield(())
                _ = resume.wait(timeout: .now() + 10)
            }
        }
        let timeout = Task {
            do { try await Task.sleep(for: .seconds(5)); started.continuation.finish() } catch {}
        }
        defer { timeout.cancel(); started.continuation.finish(); resume.signal(); reading.cancel() }
        var iterator = started.stream.makeAsyncIterator()
        let signalled = await iterator.next() != nil
        try #require(signalled)
        #expect(try await jobs.revokeLocalSpeech(approval))
        #expect(try await reopened.speechCorrectionDeletionGeneration(for: result) == 0)
        resume.signal()
        await #expect(throws: JobStoreError.outputUnavailable) { try await reading.value }
        await #expect(throws: JobStoreError.outputUnavailable) { try await jobs.committedSpeechChunk(for: job.id, approval: approval) }
        await #expect(throws: JobStoreError.outputUnavailable) { try await jobs.speechCorrections(for: job.id, approval: approval, expectedArtifact: result) }
        await #expect(throws: JobStoreError.outputUnavailable) {
            try await jobs.saveSpeechCorrection(for: job.id, approval: approval, expectedArtifact: result, expectedRevision: 2, text: "revoked")
        }
        let renewedCandidate = try await jobs.approveLocalSpeech(job.id, expectedIdentity: identity, localeIdentifier: "en-US")
        let renewedApproval = try #require(renewedCandidate)
        #expect(try await jobs.speechCorrections(for: job.id, approval: renewedApproval, expectedArtifact: result).corrections == [firstCorrection, secondCorrection])
        await #expect(throws: SpeechCorrectionError.conflict) {
            try await jobs.deleteSpeechCorrections(for: job.id, approval: renewedApproval, expectedArtifact: result, expectedRevision: 1)
        }
        // An already-running v13 process uses these original deletion statements. The v14
        // database trigger must still advance the marker in that same transaction.
        try await database.write { db in
            try db.execute(sql: "DELETE FROM speech_corrections WHERE jobID = ?", arguments: [job.id.uuidString])
            try db.execute(sql: "UPDATE speech_correction_heads SET lastRevision = 3, baseRevision = 3 WHERE jobID = ?", arguments: [job.id.uuidString])
            try db.execute(sql: "DELETE FROM speech_approvals WHERE jobID = ? AND approvalID = ?", arguments: [job.id.uuidString, renewedApproval.approvalID.uuidString])
        }
        #expect(try await reopened.speechCorrectionDeletionGeneration(for: result) == 1)
        #expect(try await jobs.currentLocalSpeechApproval(for: job.id) == nil)
        await #expect(throws: JobStoreError.outputUnavailable) {
            try await reopened.saveSpeechCorrection(for: job.id, approval: renewedApproval, expectedArtifact: result, expectedRevision: 2, text: "stale")
        }
        let afterDeletion = try JobStore(root: fixture.base.appendingPathComponent("jobs"))
        let reapprovalCandidate = try await afterDeletion.approveLocalSpeech(job.id, expectedIdentity: identity, localeIdentifier: "en-US")
        let reapproval = try #require(reapprovalCandidate)
        let emptyHistory = try await afterDeletion.speechCorrections(for: job.id, approval: reapproval, expectedArtifact: result)
        #expect(emptyHistory.corrections.isEmpty && emptyHistory.headRevision == 3 && emptyHistory.deletionGeneration == 1)
        #expect(!(try await afterDeletion.deleteSpeechCorrections(for: job.id, approval: reapproval, expectedArtifact: result, expectedRevision: 3)))
        #expect(try await afterDeletion.currentLocalSpeechApproval(for: job.id) == reapproval)
        await #expect(throws: SpeechCorrectionError.conflict) {
            try await jobs.saveSpeechCorrection(for: job.id, approval: reapproval, expectedArtifact: result, expectedRevision: 2, text: "must not resurrect")
        }
        let laterCorrection = try await jobs.saveSpeechCorrection(for: job.id, approval: reapproval, expectedArtifact: result,
                                                                  expectedRevision: 3, text: "new correction")
        #expect(laterCorrection.revision == 4)
        let deleting = Task {
            do {
                return try await jobs.deleteSpeechCorrections(for: job.id, approval: reapproval, expectedArtifact: result,
                                                               expectedRevision: 4) ? "deleted" : "empty"
            } catch SpeechCorrectionError.conflict { return "conflict" }
            catch { return "unexpected" }
        }
        let saving = Task {
            do {
                let saved = try await afterDeletion.saveSpeechCorrection(for: job.id, approval: reapproval, expectedArtifact: result,
                                                                          expectedRevision: 4, text: "concurrent edit")
                return saved.revision == 5 ? "saved" : "unexpected"
            } catch JobStoreError.outputUnavailable { return "blocked" }
            catch SpeechCorrectionError.unavailable { return "blocked" }
            catch { return "unexpected" }
        }
        let deletionResult = await deleting.value
        let saveResult = await saving.value
        #expect((deletionResult == "deleted" && saveResult == "blocked") ||
                (deletionResult == "conflict" && saveResult == "saved"))
        let auditApproval: ManualSpeechApproval
        let auditRevision: Int64
        if deletionResult == "deleted" {
            let candidate = try await jobs.approveLocalSpeech(job.id, expectedIdentity: identity, localeIdentifier: "en-US")
            auditApproval = try #require(candidate)
            let page = try await jobs.speechCorrections(for: job.id, approval: auditApproval, expectedArtifact: result)
            #expect(page.corrections.isEmpty && page.headRevision == 5)
            let saved = try await jobs.saveSpeechCorrection(for: job.id, approval: auditApproval, expectedArtifact: result,
                                                             expectedRevision: 5, text: "after race")
            auditRevision = saved.revision
        } else {
            auditApproval = reapproval
            auditRevision = 5
        }
        try await database.write { db in
            try db.execute(sql: "UPDATE speech_corrections SET artifactSHA256 = ? WHERE jobID = ? AND revision = ?",
                           arguments: [String(repeating: "0", count: 64), job.id.uuidString, auditRevision])
        }
        await #expect(throws: SpeechCorrectionError.unavailable) {
            try await jobs.speechCorrections(for: job.id, approval: auditApproval, expectedArtifact: result)
        }
        await #expect(throws: SpeechCorrectionError.unavailable) {
            try await jobs.saveSpeechCorrection(for: job.id, approval: auditApproval, expectedArtifact: result,
                                                expectedRevision: auditRevision, text: "must not save")
        }
        #expect(try await jobs.committedSpeechChunk(for: job.id, approval: auditApproval) == result)
        // At the revision cap, deletion remains possible, but no future write can reuse it.
        try await database.write { db in
            try db.execute(sql: "DELETE FROM speech_corrections WHERE jobID = ?", arguments: [job.id.uuidString])
            for number in 1...100 {
                try db.execute(sql: "INSERT INTO speech_corrections(jobID, revision, artifactSHA256, text, createdAt) VALUES (?, ?, ?, ?, ?)",
                               arguments: [job.id.uuidString, number, firstCorrection.artifactSHA256, Data("x".utf8), 1.0])
            }
            try db.execute(sql: "UPDATE speech_correction_heads SET lastRevision = 100, baseRevision = 0 WHERE jobID = ?",
                           arguments: [job.id.uuidString])
        }
        let generationBeforeCapDeletion = try await reopened.speechCorrectionDeletionGeneration(for: result)
        #expect(try await jobs.deleteSpeechCorrections(for: job.id, approval: auditApproval, expectedArtifact: result, expectedRevision: 100))
        #expect(try await reopened.speechCorrectionDeletionGeneration(for: result) == generationBeforeCapDeletion + 1)
        let capCandidate = try await jobs.approveLocalSpeech(job.id, expectedIdentity: identity, localeIdentifier: "en-US")
        let capApproval = try #require(capCandidate)
        let capHistory = try await jobs.speechCorrections(for: job.id, approval: capApproval, expectedArtifact: result)
        #expect(capHistory.corrections.isEmpty && capHistory.headRevision == 100 && capHistory.deletionGeneration == generationBeforeCapDeletion + 1)
        await #expect(throws: SpeechCorrectionError.revisionLimit) {
            try await jobs.saveSpeechCorrection(for: job.id, approval: capApproval, expectedArtifact: result,
                                                expectedRevision: 100, text: "cannot reuse")
        }
        await #expect(throws: JobStoreError.outputUnavailable) {
            try await jobs.committedSpeechAssembly(approvals: [approval], verifiedAudio: audio)
        }

        let nextIdentity = try speechIdentity(input: input, chunk: chunk, scope: "scope", pipeline: "two")
        let next = try await jobs.enqueue(nextIdentity)
        let nextApprovalCandidate = try await jobs.approveLocalSpeech(next.id, expectedIdentity: nextIdentity, localeIdentifier: "en-US")
        let nextApproval = try #require(nextApprovalCandidate)
        let nextCandidate = try await jobs.claimApprovedSpeech(nextApproval, duration: 60)
        let nextLease = try #require(nextCandidate)
        let valid = try SpeechChunkArtifact.make(lease: nextLease, expectedRevision: 0, identity: nextIdentity, recognition: recognition)
        var forged = try #require(JSONSerialization.jsonObject(with: valid.encoded()) as? [String: Any])
        forged["generation"] = nextLease.generation + 1
        let bytes = try JSONSerialization.data(withJSONObject: forged)
        #expect(try await jobs.completeWithOutput(nextLease, expectedRevision: 0, format: .json, bytes: bytes))
        await #expect(throws: JobStoreError.outputUnavailable) { try await jobs.committedSpeechChunk(for: next.id, approval: nextApproval) }

        let lastIdentity = try speechIdentity(input: input, chunk: chunk, scope: "scope", pipeline: "three")
        let last = try await jobs.enqueue(lastIdentity)
        let lastApprovalCandidate = try await jobs.approveLocalSpeech(last.id, expectedIdentity: lastIdentity, localeIdentifier: "en-US")
        let lastApproval = try #require(lastApprovalCandidate)
        let lastCandidate = try await jobs.claimApprovedSpeech(lastApproval, duration: 60)
        let lastLease = try #require(lastCandidate)
        #expect(try await jobs.cancel(last.id) == .cancelled)
        #expect(!(try await jobs.completeSpeechChunk(lastLease, approval: lastApproval, expectedRevision: 0, identity: lastIdentity, recognition: recognition)))
        await #expect(throws: JobStoreError.outputUnavailable) { try await jobs.committedSpeechChunk(for: last.id, approval: lastApproval) }

        let raceIdentity = try speechIdentity(input: input, chunk: chunk, scope: "scope", pipeline: "four")
        let race = try await jobs.enqueue(raceIdentity)
        let raceApprovalCandidate = try await jobs.approveLocalSpeech(race.id, expectedIdentity: raceIdentity, localeIdentifier: "en-US")
        let raceApproval = try #require(raceApprovalCandidate)
        let raceLeaseCandidate = try await jobs.claimApprovedSpeech(raceApproval, duration: 60)
        let raceLease = try #require(raceLeaseCandidate)
        async let committed = jobs.completeSpeechChunk(raceLease, approval: raceApproval, expectedRevision: 0,
                                                       identity: raceIdentity, recognition: recognition)
        async let revoked = reopened.revokeLocalSpeech(raceApproval)
        let (accepted, removed) = try await (committed, revoked)
        #expect(removed)
        #expect(try await jobs.currentLocalSpeechApproval(for: race.id) == nil)
        await #expect(throws: JobStoreError.outputUnavailable) { try await jobs.committedSpeechChunk(for: race.id, approval: raceApproval) }
        let final = try await jobs.registeredJobs().jobs.first { $0.id == race.id }
        #expect(final?.state == (accepted ? .completed : .paused))
    }

    @Test func assemblesStoredChunksAndRequiresEveryApproval() async throws {
        let fixture = try FileSnapshotFixture()
        defer { fixture.remove() }
        let library = try RecordingLibrary(root: fixture.library)
        let frames = 16_001
        var wave = Data([82,73,70,70,0,0,0,0,87,65,86,69,102,109,116,32,16,0,0,0,
                         1,0,1,0,128,62,0,0,0,125,0,0,2,0,16,0,100,97,116,97,0,0,0,0])
        func littleEndian(_ n: Int) -> [UInt8] {
            (0..<4).map { UInt8((n >> ($0 * 8)) & 255) }
        }
        wave.replaceSubrange(4..<8, with: littleEndian(36 + frames * 2))
        wave.replaceSubrange(40..<44, with: littleEndian(frames * 2))
        wave.append(Data(repeating: 0, count: frames * 2))
        let recording = try await library.importFile(at: fixture.source(wave))
        let input = JobInput(assetID: recording.id, sha256: recording.sha256)
        let snapshot = try await library.verifiedFileJobInputForTesting(input, temporaryRoot: fixture.temporary,
                                                                       availableSpace: { _ in UInt64.max })
        let audio = try MonoPCM16(snapshot: snapshot)
        let plan = try PCMChunkPlan(audio: audio, secondsPerChunk: 1)
        #expect(plan.count == 2)
        let jobs = try JobStore(root: fixture.base.appendingPathComponent("jobs"))
        let context = SpeechJobContext(scopeID: "scope", settingsRevision: "settings1", policyRevision: "policy1",
            authorizationRevision: "auth1", pipelineVersion: "one", runtimeID: "apple-speech", runtimeVersion: "unreported",
            modelID: "system", modelVersion: "unreported")
        let jobPlan = try SpeechJobPlan(verifiedAudio: audio, localeIdentifier: "en-US", context: context, secondsPerChunk: 1)
        #expect(jobPlan.count == 2 && jobPlan.source == input)
        #expect(try jobPlan.identity(at: 0) == speechIdentity(input: input, chunk: plan.chunk(at: 0), scope: "scope", pipeline: "one"))
        #expect(throws: MonoPCM16Error.invalidRange) { try jobPlan.identity(at: 2) }
        let memoryAudio = try MonoPCM16(data: wave)
        #expect(throws: SpeechJobPlanError.unverifiedSource) {
            try SpeechJobPlan(verifiedAudio: memoryAudio, localeIdentifier: "en-US", context: context)
        }
        let invalidContext = SpeechJobContext(scopeID: "invalid scope", settingsRevision: "settings1", policyRevision: "policy1",
            authorizationRevision: "auth1", pipelineVersion: "one", runtimeID: "apple-speech", runtimeVersion: "unreported",
            modelID: "system", modelVersion: "unreported")
        #expect(throws: JobStoreError.invalidIdentity) {
            try SpeechJobPlan(verifiedAudio: audio, localeIdentifier: "en-US", context: invalidContext)
        }
        let changedContext = SpeechJobContext(scopeID: "other", settingsRevision: "settings1", policyRevision: "policy1",
            authorizationRevision: "auth1", pipelineVersion: "one", runtimeID: "apple-speech", runtimeVersion: "unreported",
            modelID: "system", modelVersion: "unreported")
        let changed = try SpeechJobPlan(verifiedAudio: audio, localeIdentifier: "en-US", context: changedContext, secondsPerChunk: 1)
        #expect(try jobPlan.identity(at: 0) != changed.identity(at: 0))
        let prepared = try await jobPlan.enqueue(at: 0, in: jobs)
        #expect(try await jobs.currentLocalSpeechApproval(for: prepared.id) == nil)
        let reopened = try JobStore(root: fixture.base.appendingPathComponent("jobs"))
        #expect(try await jobPlan.enqueue(at: 0, in: reopened).id == prepared.id)
        var approvals: [ManualSpeechApproval] = []
        for index in 0..<plan.count {
            let chunk = try plan.chunk(at: index)
            let identity = try jobPlan.identity(at: index)
            let job = try await jobPlan.enqueue(at: index, in: jobs)
            let candidate = try await jobs.approveLocalSpeech(job.id, expectedIdentity: identity, localeIdentifier: "en-US")
            let approval = try #require(candidate)
            let leaseCandidate = try await jobs.claimApprovedSpeech(approval, duration: 60)
            let lease = try #require(leaseCandidate)
            let word = LocalSpeechWord(text: "word", startSeconds: 0, durationSeconds: 0, confidence: 0.5)
            let transcript = try AppleOnDeviceSpeech.validate(localeIdentifier: "en-US", text: "word",
                                                                words: [word], duration: chunk.durationSeconds)
            let recognition = SpeechChunkRecognition(chunk: chunk, transcript: transcript)
            #expect(try await jobs.completeSpeechChunk(lease, approval: approval, expectedRevision: 0,
                                                        identity: identity, recognition: recognition))
            approvals.append(approval)
        }
        let assembly = try await jobs.committedSpeechAssembly(approvals: Array(approvals.reversed()), verifiedAudio: audio)
        #expect(assembly.chunks.map(\.jobID) == approvals.map(\.jobID))
        #expect(assembly.frameCount == Int64(frames))
        #expect(try await jobs.revokeLocalSpeech(approvals[0]))
        let recordedApprovals = approvals
        await #expect(throws: JobStoreError.outputUnavailable) {
            try await jobs.committedSpeechAssembly(approvals: recordedApprovals, verifiedAudio: audio)
        }
    }

    @Test func guardedSpeechAttemptRechecksIdentityPolicyAndRevocation() async throws {
        let fixture = try FileSnapshotFixture()
        defer { fixture.remove() }
        let library = try RecordingLibrary(root: fixture.library)
        let wave = Data([82,73,70,70,40,0,0,0,87,65,86,69,102,109,116,32,16,0,0,0,
                         1,0,1,0,128,62,0,0,0,125,0,0,2,0,16,0,100,97,116,97,4,0,0,0,0,128,0,0])
        let recording = try await library.importFile(at: fixture.source(wave))
        let input = JobInput(assetID: recording.id, sha256: recording.sha256)
        let snapshot = try await library.verifiedFileJobInputForTesting(input, temporaryRoot: fixture.temporary,
                                                                       availableSpace: { _ in UInt64.max })
        let chunk = try PCMChunkPlan(audio: MonoPCM16(snapshot: snapshot)).chunk(at: 0)
        let jobs = try JobStore(root: fixture.base.appendingPathComponent("jobs"))
        let identity = try speechIdentity(input: input, chunk: chunk, scope: "scope", pipeline: "one")
        let job = try await jobs.enqueue(identity)
        let candidate = try await jobs.approveLocalSpeech(job.id, expectedIdentity: identity, localeIdentifier: "en-US")
        let approval = try #require(candidate)
        let leaseCandidate = try await jobs.claimApprovedSpeech(approval, duration: 60)
        let lease = try #require(leaseCandidate)
        let word = LocalSpeechWord(text: "hello", startSeconds: 0, durationSeconds: 0, confidence: 0.5)
        let transcript = try AppleOnDeviceSpeech.validate(localeIdentifier: "en-US", text: "hello", words: [word], duration: chunk.durationSeconds)
        let probe = SpeechAttemptProbe()
        let recognize: @Sendable (MonoPCM16Chunk, String) async throws -> SpeechChunkRecognition = { audio, _ in
            await probe.record()
            return SpeechChunkRecognition(chunk: audio, transcript: transcript)
        }
        let other = try speechIdentity(input: input, chunk: chunk, scope: "scope", pipeline: "other")
        #expect(try await SpeechChunkAttempt.run(store: jobs, lease: lease, approval: approval, expectedIdentity: other,
                                                 expectedRevision: 0, chunk: chunk, policyAllows: { true }, recognize: recognize) == .stale)
        #expect(try await SpeechChunkAttempt.run(store: jobs, lease: lease, approval: approval, expectedIdentity: identity,
                                                 expectedRevision: 1, chunk: chunk, policyAllows: { true }, recognize: recognize) == .stale)
        #expect(try await SpeechChunkAttempt.run(store: jobs, lease: lease, approval: approval, expectedIdentity: identity,
                                                 expectedRevision: 0, chunk: chunk, policyAllows: { false }, recognize: recognize) == .policyDenied)
        #expect(await probe.count() == 0)
        #expect(try await SpeechChunkAttempt.run(store: jobs, lease: lease, approval: approval, expectedIdentity: identity,
                                                 expectedRevision: 0, chunk: chunk, policyAllows: { await probe.allowed() },
                                                 recognize: { audio, _ in
            await probe.deny()
            return SpeechChunkRecognition(chunk: audio, transcript: transcript)
        }) == .policyDenied)
        await probe.allow()
        #expect(try await SpeechChunkAttempt.run(store: jobs, lease: lease, approval: approval, expectedIdentity: identity,
                                                 expectedRevision: 0, chunk: chunk, policyAllows: { await probe.allowed() }, recognize: recognize) == .completed)
        #expect(try await jobs.committedSpeechChunk(for: job.id, approval: approval).transcript == transcript)
        let secondIdentity = try speechIdentity(input: input, chunk: chunk, scope: "scope", pipeline: "two")
        let second = try await jobs.enqueue(secondIdentity)
        let secondCandidate = try await jobs.approveLocalSpeech(second.id, expectedIdentity: secondIdentity, localeIdentifier: "en-US")
        let secondApproval = try #require(secondCandidate)
        let secondLeaseCandidate = try await jobs.claimApprovedSpeech(secondApproval, duration: 60)
        let secondLease = try #require(secondLeaseCandidate)
        #expect(try await SpeechChunkAttempt.run(store: jobs, lease: secondLease, approval: secondApproval,
                                                 expectedIdentity: secondIdentity, expectedRevision: 0, chunk: chunk,
                                                 policyAllows: { true }, recognize: { audio, _ in
            _ = try await jobs.revokeLocalSpeech(secondApproval)
            return SpeechChunkRecognition(chunk: audio, transcript: transcript)
        }) == .stale)
        await #expect(throws: JobStoreError.outputUnavailable) {
            try await jobs.committedSpeechChunk(for: second.id, approval: secondApproval)
        }
    }

    @Test func dispatchPausesDeniedFailedAndCancelledAttemptsBeforeExplicitResume() async throws {
        let fixture = try FileSnapshotFixture()
        defer { fixture.remove() }
        let library = try RecordingLibrary(root: fixture.library)
        let wave = Data([82,73,70,70,40,0,0,0,87,65,86,69,102,109,116,32,16,0,0,0,
                         1,0,1,0,128,62,0,0,0,125,0,0,2,0,16,0,100,97,116,97,4,0,0,0,0,128,0,0])
        let recording = try await library.importFile(at: fixture.source(wave))
        let input = JobInput(assetID: recording.id, sha256: recording.sha256)
        let snapshot = try await library.verifiedFileJobInputForTesting(input, temporaryRoot: fixture.temporary,
                                                                       availableSpace: { _ in UInt64.max })
        let chunk = try PCMChunkPlan(audio: MonoPCM16(snapshot: snapshot)).chunk(at: 0)
        let identity = try speechIdentity(input: input, chunk: chunk, scope: "scope", pipeline: "dispatch")
        let jobs = try JobStore(root: fixture.base.appendingPathComponent("jobs"))
        let job = try await jobs.enqueue(identity)
        let candidate = try await jobs.approveLocalSpeech(job.id, expectedIdentity: identity, localeIdentifier: "en-US")
        let approval = try #require(candidate)
        let word = LocalSpeechWord(text: "hello", startSeconds: 0, durationSeconds: 0, confidence: 0.5)
        let transcript = try AppleOnDeviceSpeech.validate(localeIdentifier: "en-US", text: "hello", words: [word], duration: chunk.durationSeconds)
        let recognize: @Sendable (MonoPCM16Chunk, String) async throws -> SpeechChunkRecognition = { audio, _ in
            SpeechChunkRecognition(chunk: audio, transcript: transcript)
        }
        let otherIdentity = try speechIdentity(input: input, chunk: chunk, scope: "scope", pipeline: "different")
        #expect(try await SpeechChunkDispatch.run(store: jobs, approval: approval, expectedIdentity: otherIdentity, expectedRevision: 0,
                                                  chunk: chunk, leaseDuration: 60, policyAllows: { true }, recognize: recognize) == .unavailable)
        #expect(try await SpeechChunkDispatch.run(store: jobs, approval: approval, expectedIdentity: identity, expectedRevision: 1,
                                                  chunk: chunk, leaseDuration: 60, policyAllows: { true }, recognize: recognize) == .unavailable)
        #expect(try await jobs.enqueue(identity).state == .queued)
        #expect(try await SpeechChunkDispatch.run(store: jobs, approval: approval, expectedIdentity: identity, expectedRevision: 0,
                                                  chunk: chunk, leaseDuration: 60, policyAllows: { false }, recognize: recognize) == .pausedByPolicy)
        #expect(try await jobs.enqueue(identity).state == .paused)
        #expect(try await jobs.resume(job.id) == .queued)
        await #expect(throws: TestSpeechFailure.failed) {
            try await SpeechChunkDispatch.run(store: jobs, approval: approval, expectedIdentity: identity, expectedRevision: 0,
                                               chunk: chunk, leaseDuration: 60, policyAllows: { true }, recognize: { _, _ in throw TestSpeechFailure.failed })
        }
        #expect(try await jobs.enqueue(identity).state == .paused)
        #expect(try await jobs.resume(job.id) == .queued)
        let cancelled = Task {
            try await SpeechChunkDispatch.run(store: jobs, approval: approval, expectedIdentity: identity, expectedRevision: 0,
                                              chunk: chunk, leaseDuration: 60, policyAllows: {
                withUnsafeCurrentTask { $0?.cancel() }
                return true
            }, recognize: recognize)
        }
        await #expect(throws: CancellationError.self) { try await cancelled.value }
        #expect(try await jobs.enqueue(identity).state == .paused)
        #expect(try await jobs.resume(job.id) == .queued)
        #expect(try await SpeechChunkDispatch.run(store: jobs, approval: approval, expectedIdentity: identity, expectedRevision: 0,
                                                  chunk: chunk, leaseDuration: 60, policyAllows: { true }, recognize: recognize) == .completed)
        #expect(try await SpeechChunkDispatch.run(store: jobs, approval: approval, expectedIdentity: identity, expectedRevision: 0,
                                                  chunk: chunk, leaseDuration: 60, policyAllows: { true }, recognize: recognize) == .unavailable)
    }

    @Test func dispatchCancelsRecognitionWhenApprovalIsRevoked() async throws {
        let fixture = try FileSnapshotFixture()
        defer { fixture.remove() }
        let library = try RecordingLibrary(root: fixture.library)
        let wave = Data([82,73,70,70,40,0,0,0,87,65,86,69,102,109,116,32,16,0,0,0,
                         1,0,1,0,128,62,0,0,0,125,0,0,2,0,16,0,100,97,116,97,4,0,0,0,0,128,0,0])
        let recording = try await library.importFile(at: fixture.source(wave))
        let input = JobInput(assetID: recording.id, sha256: recording.sha256)
        let snapshot = try await library.verifiedFileJobInputForTesting(input, temporaryRoot: fixture.temporary,
                                                                       availableSpace: { _ in UInt64.max })
        let chunk = try PCMChunkPlan(audio: MonoPCM16(snapshot: snapshot)).chunk(at: 0)
        let identity = try speechIdentity(input: input, chunk: chunk, scope: "scope", pipeline: "monitor")
        let jobs = try JobStore(root: fixture.base.appendingPathComponent("jobs"))
        let job = try await jobs.enqueue(identity)
        let candidate = try await jobs.approveLocalSpeech(job.id, expectedIdentity: identity, localeIdentifier: "en-US")
        let approval = try #require(candidate)
        let started = AsyncStream<Void>.makeStream()
        let probe = SpeechAttemptProbe()
        let attempt = Task {
            try await SpeechChunkDispatch.run(store: jobs, approval: approval, expectedIdentity: identity, expectedRevision: 0,
                                               chunk: chunk, leaseDuration: 3, policyAllows: { true }, recognize: { _, _ in
                started.continuation.yield(())
                do { try await Task.sleep(for: .seconds(10)) }
                catch { await probe.record(); throw error }
                throw TestSpeechFailure.failed
            })
        }
        let timeout = Task {
            do { try await Task.sleep(for: .seconds(5)); started.continuation.finish() } catch {}
        }
        defer { timeout.cancel(); started.continuation.finish(); attempt.cancel() }
        var iterator = started.stream.makeAsyncIterator()
        let signalled = await iterator.next() != nil
        try #require(signalled)
        #expect(try await jobs.revokeLocalSpeech(approval))
        #expect(try await attempt.value == .stale)
        #expect(await probe.count() == 1)
        #expect(try await jobs.enqueue(identity).state == .paused)
    }

    @Test func monitoredDispatchRenewsPastOriginalDeadlineAndPreservesCommitRace() async throws {
        let fixture = try FileSnapshotFixture()
        defer { fixture.remove() }
        let library = try RecordingLibrary(root: fixture.library)
        let wave = Data([82,73,70,70,40,0,0,0,87,65,86,69,102,109,116,32,16,0,0,0,
                         1,0,1,0,128,62,0,0,0,125,0,0,2,0,16,0,100,97,116,97,4,0,0,0,0,128,0,0])
        let recording = try await library.importFile(at: fixture.source(wave))
        let input = JobInput(assetID: recording.id, sha256: recording.sha256)
        let snapshot = try await library.verifiedFileJobInputForTesting(input, temporaryRoot: fixture.temporary,
                                                                       availableSpace: { _ in UInt64.max })
        let chunk = try PCMChunkPlan(audio: MonoPCM16(snapshot: snapshot)).chunk(at: 0)
        let clock = SpeechTestClock(1_000)
        let jobs = try JobStore(root: fixture.base.appendingPathComponent("jobs"), clock: { clock.now() })
        let identity = try speechIdentity(input: input, chunk: chunk, scope: "scope", pipeline: "renew")
        let job = try await jobs.enqueue(identity)
        let candidate = try await jobs.approveLocalSpeech(job.id, expectedIdentity: identity, localeIdentifier: "en-US")
        let approval = try #require(candidate)
        let word = LocalSpeechWord(text: "hello", startSeconds: 0, durationSeconds: 0, confidence: 0.5)
        let transcript = try AppleOnDeviceSpeech.validate(localeIdentifier: "en-US", text: "hello", words: [word], duration: chunk.durationSeconds)
        let progression = AsyncStream<Void>.makeStream()
        let progress = SpeechRenewalProbe(clock: clock, signal: progression.continuation)
        let timeout = Task {
            do { try await Task.sleep(for: .seconds(8)); progression.continuation.finish() } catch {}
        }
        defer { timeout.cancel(); progression.continuation.finish() }
        let renewed = try await SpeechChunkDispatch.run(store: jobs, approval: approval, expectedIdentity: identity,
            expectedRevision: 0, chunk: chunk, leaseDuration: 3, policyAllows: { await progress.check() }, recognize: { audio, _ in
                await progress.started()
                var iterator = progression.stream.makeAsyncIterator()
                guard await iterator.next() != nil else { throw TestSpeechFailure.failed }
                return SpeechChunkRecognition(chunk: audio, transcript: transcript)
            })
        #expect(renewed == .completed)
        #expect(clock.now().timeIntervalSince1970 == 1_004)
        #expect(try await jobs.committedSpeechChunk(for: job.id, approval: approval).transcript == transcript)

        let raceIdentity = try speechIdentity(input: input, chunk: chunk, scope: "scope", pipeline: "commit-race")
        let raceJob = try await jobs.enqueue(raceIdentity)
        let raceCandidate = try await jobs.approveLocalSpeech(raceJob.id, expectedIdentity: raceIdentity, localeIdentifier: "en-US")
        let raceApproval = try #require(raceCandidate)
        let probe = SpeechAttemptProbe()
        let race = try await SpeechChunkDispatch.run(store: jobs, approval: raceApproval, expectedIdentity: raceIdentity,
            expectedRevision: 0, chunk: chunk, leaseDuration: 3, policyAllows: { true },
            recognize: { audio, _ in SpeechChunkRecognition(chunk: audio, transcript: transcript) }, afterCommit: {
                await probe.record()
                do { try await Task.sleep(for: .seconds(5)) }
                catch { await probe.deny() }
            })
        #expect(race == .completed)
        #expect(await probe.count() == 1)
        #expect(!(await probe.allowed()))
        #expect(try await jobs.committedSpeechChunk(for: raceJob.id, approval: raceApproval).transcript == transcript)
    }

    @Test func confirmedSourceRunStopsAtPolicyAndResumesWithoutRepeatingCompletedChunks() async throws {
        let fixture = try FileSnapshotFixture()
        defer { fixture.remove() }
        let library = try RecordingLibrary(root: fixture.library)
        let frames = 16_001
        var wave = Data([82,73,70,70,0,0,0,0,87,65,86,69,102,109,116,32,16,0,0,0,
                         1,0,1,0,128,62,0,0,0,125,0,0,2,0,16,0,100,97,116,97,0,0,0,0])
        func littleEndian(_ n: Int) -> [UInt8] { (0..<4).map { UInt8((n >> ($0 * 8)) & 255) } }
        wave.replaceSubrange(4..<8, with: littleEndian(36 + frames * 2))
        wave.replaceSubrange(40..<44, with: littleEndian(frames * 2))
        wave.append(Data(repeating: 0, count: frames * 2))
        let recording = try await library.importFile(at: fixture.source(wave))
        let input = JobInput(assetID: recording.id, sha256: recording.sha256)
        let snapshot = try await library.verifiedFileJobInputForTesting(input, temporaryRoot: fixture.temporary,
                                                                       availableSpace: { _ in UInt64.max })
        let audio = try MonoPCM16(snapshot: snapshot)
        let context = SpeechJobContext(scopeID: "scope", settingsRevision: "settings1", policyRevision: "policy1",
            authorizationRevision: "auth1", pipelineVersion: "one", runtimeID: "apple-speech", runtimeVersion: "unreported",
            modelID: "system", modelVersion: "unreported")
        let plan = try SpeechJobPlan(verifiedAudio: audio, localeIdentifier: "en-US", context: context, secondsPerChunk: 1)
        let firstIdentity = try plan.identity(at: 0)
        let jobs = try JobStore(root: fixture.base.appendingPathComponent("jobs"))
        let probe = SpeechAttemptProbe()
        let recognize: @Sendable (MonoPCM16Chunk, String) async throws -> SpeechChunkRecognition = { chunk, locale in
            await probe.record()
            let word = LocalSpeechWord(text: "word", startSeconds: 0, durationSeconds: 0, confidence: 0.5)
            let transcript = try AppleOnDeviceSpeech.validate(localeIdentifier: locale, text: "word", words: [word], duration: chunk.durationSeconds)
            return SpeechChunkRecognition(chunk: chunk, transcript: transcript)
        }
        let stoppedProgress = SpeechProgressProbe()
        let stopped = try await SpeechSourceRun.runAfterUserConfirmation(store: jobs, verifiedAudio: audio, localeIdentifier: "en-US",
            context: context, secondsPerChunk: 1, leaseDuration: 60, policyAllows: { $0 == firstIdentity },
            onProgress: { await stoppedProgress.append($0) }, recognize: recognize)
        #expect(await stoppedProgress.progress == [
            SpeechRunProgress(completedChunks: 0, totalChunks: 2, estimatedProcessingSeconds: nil),
            SpeechRunProgress(completedChunks: 1, totalChunks: 2, estimatedProcessingSeconds: nil)
        ])
        guard case .stopped(let index, let reason) = stopped else { Issue.record("Expected a policy stop"); return }
        #expect(index == 1 && reason == .policyDenied)
        #expect(await probe.count() == 1)
        #expect(try await jobs.registeredJobs().jobs.count == 1)
        let incomplete = try await SpeechSourceRun.reviewSaved(store: jobs, library: library, snapshot: snapshot,
            localeIdentifier: "en-US", context: context, secondsPerChunk: 1,
            sourceAllows: { _ in true }, policyAllows: { _ in true })
        guard case .stopped(let missingIndex, .unavailable) = incomplete else { Issue.record("Expected incomplete review to stop"); return }
        #expect(missingIndex == 1)
        #expect(try await jobs.registeredJobs().jobs.count == 1)
        let partial = try await SpeechSourceRun.reviewSaved(store: jobs, library: library, snapshot: snapshot,
            localeIdentifier: "en-US", context: context, secondsPerChunk: 1, includePartial: true,
            sourceAllows: { _ in true }, policyAllows: { _ in true })
        guard case .partial(let firstOnly, let firstApprovals) = partial else { Issue.record("Expected a partial review"); return }
        #expect(firstOnly.source == input && firstOnly.totalChunks == 2 && firstOnly.missingChunks == 1)
        #expect(firstOnly.chunks.count == 1 && firstOnly.chunks[0].startFrame == 0 && firstApprovals.count == 1)
        let policyStopped = try await SpeechSourceRun.reviewSaved(store: jobs, library: library, snapshot: snapshot,
            localeIdentifier: "en-US", context: context, secondsPerChunk: 1, includePartial: true,
            sourceAllows: { _ in true }, policyAllows: { $0 == firstIdentity })
        guard case .stopped(1, .policyDenied) = policyStopped else { Issue.record("Expected missing-range policy denial"); return }
        #expect(await probe.count() == 1)
        let resumedProgress = SpeechProgressProbe()
        let resumed = try await SpeechSourceRun.runAfterUserConfirmation(store: jobs, verifiedAudio: audio, localeIdentifier: "en-US",
            context: context, secondsPerChunk: 1, leaseDuration: 60, policyAllows: { _ in true },
            onProgress: { await resumedProgress.append($0) }, recognize: recognize)
        #expect(await resumedProgress.progress == [
            SpeechRunProgress(completedChunks: 0, totalChunks: 2, estimatedProcessingSeconds: nil),
            SpeechRunProgress(completedChunks: 1, totalChunks: 2, estimatedProcessingSeconds: nil),
            SpeechRunProgress(completedChunks: 2, totalChunks: 2, estimatedProcessingSeconds: nil)
        ])
        guard case .completed(let assembly, let approvals) = resumed else { Issue.record("Expected a complete source"); return }
        #expect(assembly.chunks.count == 2 && assembly.frameCount == Int64(frames))
        #expect(Set(approvals.map(\.jobID)) == Set(assembly.chunks.map(\.jobID)))
        #expect(await probe.count() == 2)
        let reopened = try JobStore(root: fixture.base.appendingPathComponent("jobs"))
        let repeated = try await SpeechSourceRun.runAfterUserConfirmation(store: reopened, verifiedAudio: audio, localeIdentifier: "en-US",
            context: context, secondsPerChunk: 1, leaseDuration: 60, policyAllows: { _ in true }, recognize: recognize)
        guard case .completed(let saved, let repeatedApprovals) = repeated else { Issue.record("Expected stored chunks"); return }
        #expect(saved.chunks.map(\.jobID) == assembly.chunks.map(\.jobID))
        #expect(repeatedApprovals == approvals)
        #expect(await probe.count() == 2)
        let reviewed = try await SpeechSourceRun.reviewSaved(store: reopened, library: library, snapshot: snapshot,
            localeIdentifier: "en-US", context: context, secondsPerChunk: 1,
            sourceAllows: { _ in true }, policyAllows: { _ in true })
        guard case .completed(let reviewedAssembly, let reviewedApprovals) = reviewed else { Issue.record("Expected saved review"); return }
        #expect(reviewedAssembly.chunks.map(\.jobID) == assembly.chunks.map(\.jobID))
        #expect(reviewedApprovals == approvals)
        #expect(await probe.count() == 2)
        let differentLocale = try await SpeechSourceRun.reviewSaved(store: reopened, library: library, snapshot: snapshot,
            localeIdentifier: "fr-FR", context: context, secondsPerChunk: 1,
            sourceAllows: { _ in true }, policyAllows: { _ in true })
        guard case .stopped(_, .unavailable) = differentLocale else { Issue.record("Expected locale mismatch to stop"); return }
        #expect(try await reopened.registeredJobs().jobs.count == 2)
        let denied = try await SpeechSourceRun.reviewSaved(store: reopened, library: library, snapshot: snapshot,
            localeIdentifier: "en-US", context: context, secondsPerChunk: 1,
            sourceAllows: { _ in false }, policyAllows: { _ in true })
        guard case .stopped(_, .policyDenied) = denied else { Issue.record("Expected source denial"); return }
        let reviewProbe = SpeechAttemptProbe()
        let revoked = try await SpeechSourceRun.reviewSaved(store: reopened, library: library, snapshot: snapshot,
            localeIdentifier: "en-US", context: context, secondsPerChunk: 1,
            sourceAllows: { _ in true }, policyAllows: { _ in
                await reviewProbe.record()
                if await reviewProbe.count() == 3 { _ = try await reopened.revokeLocalSpeech(approvals[0]) }
                return true
            })
        guard case .stopped(_, .unavailable) = revoked else { Issue.record("Expected revoked review to stop"); return }
        #expect(try await reopened.currentLocalSpeechApproval(for: approvals[0].jobID) == nil)
        let remaining = try await SpeechSourceRun.reviewSaved(store: reopened, library: library, snapshot: snapshot,
            localeIdentifier: "en-US", context: context, secondsPerChunk: 1, includePartial: true,
            sourceAllows: { _ in true }, policyAllows: { _ in true })
        guard case .partial(let lastOnly, let remainingApprovals) = remaining else { Issue.record("Expected only the approved chunk"); return }
        #expect(lastOnly.missingChunks == 1 && lastOnly.chunks.count == 1 && lastOnly.chunks[0].startFrame == 16_000)
        #expect(remainingApprovals == [approvals[1]])
        #expect(await probe.count() == 2)
    }

    @Test func publicSavedReviewReopensAfterSnapshotIsReleased() async throws {
        let fixture = try FileSnapshotFixture()
        defer { fixture.remove() }
        let library = try RecordingLibrary(root: fixture.library)
        let wave = Data([82,73,70,70,40,0,0,0,87,65,86,69,102,109,116,32,16,0,0,0,
                         1,0,1,0,128,62,0,0,0,125,0,0,2,0,16,0,100,97,116,97,4,0,0,0,0,128,0,0])
        let recording = try await library.importFile(at: fixture.source(wave))
        let input = JobInput(assetID: recording.id, sha256: recording.sha256)
        let context = SpeechJobContext(scopeID: "scope", settingsRevision: "settings1", policyRevision: "policy1",
            authorizationRevision: "auth1", pipelineVersion: "one", runtimeID: "apple-speech", runtimeVersion: "unreported",
            modelID: "system", modelVersion: "unreported")
        let jobs = try JobStore(root: fixture.base.appendingPathComponent("jobs"))
        // Confine all holders of the first file-backed snapshot to this function, so the public
        // review can acquire the single process-wide snapshot slot after it returns.
        func prepareSavedOutput() async throws -> UUID {
            let snapshot = try await library.verifiedFileJobInputForTesting(input, temporaryRoot: fixture.temporary,
                                                                           availableSpace: { _ in UInt64.max })
            let audio = try MonoPCM16(snapshot: snapshot)
            let plan = try SpeechJobPlan(verifiedAudio: audio, localeIdentifier: "en-US", context: context, secondsPerChunk: 1)
            let identity = try plan.identity(at: 0)
            let job = try await jobs.enqueue(identity)
            let approvalCandidate = try await jobs.approveLocalSpeech(job.id, expectedIdentity: identity, localeIdentifier: "en-US")
            let approval = try #require(approvalCandidate)
            let leaseCandidate = try await jobs.claimApprovedSpeech(approval, duration: 60)
            let lease = try #require(leaseCandidate)
            let chunk = try plan.chunk(at: 0)
            let word = LocalSpeechWord(text: "saved", startSeconds: 0, durationSeconds: 0, confidence: 0.5)
            let transcript = try AppleOnDeviceSpeech.validate(localeIdentifier: "en-US", text: "saved", words: [word], duration: chunk.durationSeconds)
            let recognition = SpeechChunkRecognition(chunk: chunk, transcript: transcript)
            #expect(try await jobs.completeSpeechChunk(lease, approval: approval, expectedRevision: 0, identity: identity, recognition: recognition))
            return job.id
        }
        let id = try await prepareSavedOutput()
        let result = try await SpeechSourceRun.reviewSaved(store: jobs, library: library, input: input,
            localeIdentifier: "en-US", context: context, secondsPerChunk: 1,
            sourceAllows: { _ in true }, policyAllows: { _ in true })
        guard case .completed(let assembly, _) = result else { Issue.record("Expected public saved review"); return }
        #expect(assembly.chunks.map(\.jobID) == [id])
        #expect(assembly.chunks.first?.transcript.text == "saved")
    }

    @Test func revalidatedSourceRunStopsWhenOriginalIsRemovedDuringRecognition() async throws {
        let fixture = try FileSnapshotFixture()
        defer { fixture.remove() }
        let library = try RecordingLibrary(root: fixture.library)
        let wave = Data([82,73,70,70,40,0,0,0,87,65,86,69,102,109,116,32,16,0,0,0,
                         1,0,1,0,128,62,0,0,0,125,0,0,2,0,16,0,100,97,116,97,4,0,0,0,0,128,0,0])
        let recording = try await library.importFile(at: fixture.source(wave))
        let input = JobInput(assetID: recording.id, sha256: recording.sha256)
        let snapshot = try await library.verifiedFileJobInputForTesting(input, temporaryRoot: fixture.temporary,
                                                                       availableSpace: { _ in UInt64.max })
        #expect(try await library.isCurrentJobInput(snapshot))
        let jobs = try JobStore(root: fixture.base.appendingPathComponent("jobs"))
        let context = SpeechJobContext(scopeID: "scope", settingsRevision: "settings1", policyRevision: "policy1",
            authorizationRevision: "auth1", pipelineVersion: "one", runtimeID: "apple-speech", runtimeVersion: "unreported",
            modelID: "system", modelVersion: "unreported")
        let original = fixture.original(recording)
        let outcome = try await SpeechSourceRun.runWithRevalidatedInput(store: jobs, library: library, snapshot: snapshot,
            localeIdentifier: "en-US", context: context, leaseDuration: 60, sourceAllows: { _ in true },
            policyAllows: { _ in true }, recognize: { chunk, locale in
                try FileManager.default.removeItem(at: original)
                let word = LocalSpeechWord(text: "word", startSeconds: 0, durationSeconds: 0, confidence: 0.5)
                let transcript = try AppleOnDeviceSpeech.validate(localeIdentifier: locale, text: "word", words: [word], duration: chunk.durationSeconds)
                return SpeechChunkRecognition(chunk: chunk, transcript: transcript)
            })
        guard case .stopped(let index, let reason) = outcome else { Issue.record("Expected source removal to stop the run"); return }
        #expect(index == 0 && reason == .policyDenied)
        #expect(!(try await library.isCurrentJobInput(snapshot)))
        let stored = try await jobs.registeredJobs().jobs
        #expect(stored.count == 1 && stored.first?.state == .paused)
        let denied = try await SpeechSourceRun.runAfterUserConfirmation(store: jobs, library: library, input: input,
            localeIdentifier: "en-US", context: context, leaseDuration: 60,
            sourceAllows: { _ in false }, policyAllows: { _ in true })
        guard case .stopped(let deniedIndex, let deniedReason) = denied else { Issue.record("Expected source denial"); return }
        #expect(deniedIndex == 0 && deniedReason == .policyDenied)
    }

    private func speechIdentity(input: JobInput, chunk: MonoPCM16Chunk, scope: String, pipeline: String) throws -> JobIdentity {
        JobIdentity(inputs: [input], stage: SpeechChunkArtifact.stage, chunk: chunk.identityReference,
                    scopeID: scope, settingsRevision: "settings1", policyRevision: "policy1", authorizationRevision: "auth1",
                    providerID: SpeechChunkArtifact.provider, accountReference: "local", tenantReference: "local",
                    pipelineVersion: pipeline, configurationSHA256: try SpeechChunkArtifact.configurationSHA256(localeIdentifier: "en-US"),
                    runtimeID: "apple-speech", runtimeVersion: "unreported", modelID: "system", modelVersion: "unreported",
                    promptID: "none", promptVersion: "none", outputSchemaID: SpeechChunkArtifact.schemaID,
                    outputSchemaVersion: SpeechChunkArtifact.schemaVersion)
    }
}

private enum TestSpeechFailure: Error, Equatable { case failed }

private final class SpeechTestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value: TimeInterval
    init(_ value: TimeInterval) { self.value = value }
    func set(_ value: TimeInterval) { lock.withLock { self.value = value } }
    func now() -> Date { lock.withLock { Date(timeIntervalSince1970: value) } }
}

private actor SpeechRenewalProbe {
    private let clock: SpeechTestClock
    private let signal: AsyncStream<Void>.Continuation
    private var running = false
    private var ticks = 0
    init(clock: SpeechTestClock, signal: AsyncStream<Void>.Continuation) { self.clock = clock; self.signal = signal }
    func started() { running = true }
    func check() -> Bool {
        if running {
            ticks += 1
            if ticks == 1 { clock.set(1_002) }
            if ticks == 2 { clock.set(1_004); signal.yield(()) }
        }
        return true
    }
}

private actor SpeechAttemptProbe {
    private var calls = 0
    private var permitted = true
    func record() { calls += 1 }
    func count() -> Int { calls }
    func deny() { permitted = false }
    func allow() { permitted = true }
    func allowed() -> Bool { permitted }
}

private struct FileSnapshotFixture {
    let base: URL
    var library: URL { base.appendingPathComponent("library") }
    var temporary: URL { base.appendingPathComponent("temporary") }
    init() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("RecollectFileInput-\(UUID())")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    }
    func source(_ bytes: Data) throws -> URL {
        let url = base.appendingPathComponent("source.wav")
        try bytes.write(to: url)
        return url
    }
    func original(_ recording: Recording) -> URL {
        library.appendingPathComponent("Sessions").appendingPathComponent(recording.id.uuidString)
            .appendingPathComponent(recording.storedFilename)
    }
    func remove() { try? FileManager.default.removeItem(at: base) }
}

private actor SpeechProgressProbe {
    private(set) var progress: [SpeechRunProgress] = []

    func append(_ update: SpeechRunProgress) {
        progress.append(update)
    }
}
