import Foundation
@testable import RecollectCore
import Testing
@testable import RecollectApp

// Opening several durable stores per test can starve the MainActor on shared
// runners; these tests check session lifecycle, not a three-second timing target.
@Suite(.serialized)
@MainActor
struct LocalSpeechSessionTests {
    @Test func timestampsUseSourceRelativeTimeAndRejectInvalidValues() {
        #expect(LocalSpeechTime.label(0) == "00:00.000")
        #expect(LocalSpeechTime.label(61.25) == "01:01.250")
        #expect(LocalSpeechTime.label(3_661.5) == "1:01:01.500")
        #expect(LocalSpeechTime.label(-1) == "—")
        #expect(LocalSpeechTime.label(.infinity) == "—")
    }

    @Test func presentationPreservesChunkAndWordOffsets() throws {
        let input = JobInput(assetID: UUID(), sha256: String(repeating: "0", count: 64))
        func artifact(start: Int64) throws -> SpeechChunkArtifact {
            let identity = JobIdentity(inputs: [input], stage: SpeechChunkArtifact.stage, chunk: "pcm16-v1-8000-\(start)-8000",
                scopeID: "scope", settingsRevision: "settings1", policyRevision: "policy1", authorizationRevision: "auth1",
                providerID: SpeechChunkArtifact.provider, accountReference: "local", tenantReference: "local", pipelineVersion: "one",
                configurationSHA256: try SpeechChunkArtifact.configurationSHA256(localeIdentifier: "en-US"),
                runtimeID: "apple-speech", runtimeVersion: "unreported", modelID: "system", modelVersion: "unreported",
                promptID: "none", promptVersion: "none", outputSchemaID: SpeechChunkArtifact.schemaID,
                outputSchemaVersion: SpeechChunkArtifact.schemaVersion)
            let word = LocalSpeechWord(text: "word", startSeconds: 0.25, durationSeconds: 0.1, confidence: 0.5)
            let transcript = LocalSpeechTranscript(localeIdentifier: "en-US", text: "word", words: [word])
            return SpeechChunkArtifact(version: 1, jobID: UUID(), generation: 1, checkpointRevision: 0, identity: identity,
                sampleRate: 8_000, startFrame: start, frameCount: 8_000, transcript: transcript)
        }
        let assembly = try SpeechTranscriptAssembly(chunks: [artifact(start: 8_000), artifact(start: 0)], frameCount: 16_000)
        let display = LocalSpeechDisplay(assembly: assembly)
        #expect(display.source == input)
        #expect(display.id != LocalSpeechDisplay(assembly: assembly).id)
        #expect(display.segments.count == 2)
        #expect(display.segments[1].startSeconds == 1 && display.segments[1].endSeconds == 2)
        #expect(display.segments[1].words.first?.startSeconds == 1.25)
        #expect(display.segments[1].words.first?.durationSeconds == 0.1)
        #expect(display.segments[1].artifact == assembly.chunks[1])
        #expect(display.segments.allSatisfy { $0.approval == nil })
        let partial = PartialSpeechTranscript(source: input, chunks: [assembly.chunks[1]], totalChunks: 2)
        let approval = ManualSpeechApproval(jobID: assembly.chunks[1].jobID, approvalID: UUID(),
                                            localeIdentifier: "en-US", approvedAt: Date())
        let partialDisplay = LocalSpeechDisplay(partial: partial, approvals: [approval])
        #expect(partialDisplay.source == input && partialDisplay.missingChunkCount == 1)
        #expect(partialDisplay.segments.first?.startSeconds == 1)
        #expect(partialDisplay.segments.first?.approval == approval)
        let model = LibraryModel()
        let original = assembly.chunks[1]
        let retainedDraft = try #require(model.correctionDraft(for: original))
        let changed = SpeechChunkArtifact(version: original.version, jobID: original.jobID, generation: original.generation,
            checkpointRevision: original.checkpointRevision, identity: original.identity, sampleRate: original.sampleRate,
            startFrame: original.startFrame, frameCount: original.frameCount,
            transcript: LocalSpeechTranscript(localeIdentifier: "en-US", text: "changed", words: []))
        #expect(model.correctionDraft(for: changed) == nil)
        #expect(model.correctionDraft(for: original) === retainedDraft)
        #expect(!model.invalidateCorrectionDraft(for: changed))
        #expect(model.invalidateCorrectionDraft(for: original) && retainedDraft.invalidated)
        #expect(model.correctionDraft(for: original) !== retainedDraft)
    }

    @Test func correctionReviewUsesCurrentSelectionAndReviewedChunk() async throws {
        let fixture = try SpeechSessionFixture()
        defer { fixture.remove() }
        let wave = Data([82,73,70,70,40,0,0,0,87,65,86,69,102,109,116,32,16,0,0,0,
                         1,0,1,0,128,62,0,0,0,125,0,0,2,0,16,0,100,97,116,97,4,0,0,0,0,128,0,0])
        let source = fixture.base.appendingPathComponent("source.wav")
        try wave.write(to: source)
        let model = LibraryModel(root: fixture.base.appendingPathComponent("review-library"))
        let library = try await model.openLibrary()
        let recording = try await library.importFile(at: source)
        await model.refresh()
        model.selectedID = recording.id
        let input = JobInput(assetID: recording.id, sha256: recording.sha256)
        let identity = JobIdentity(inputs: [input], stage: SpeechChunkArtifact.stage, chunk: "pcm16-v1-16000-0-2",
            scopeID: "manual-selected-local-v1", settingsRevision: "local-only-v1", policyRevision: "selected-source-v1",
            authorizationRevision: "explicit-confirmation-v1", providerID: SpeechChunkArtifact.provider,
            accountReference: "local", tenantReference: "local", pipelineVersion: "apple-speech-chunk-v1",
            configurationSHA256: try SpeechChunkArtifact.configurationSHA256(localeIdentifier: "en-US"),
            runtimeID: "apple-speech", runtimeVersion: "unreported", modelID: "system", modelVersion: "unreported",
            promptID: "none", promptVersion: "none", outputSchemaID: SpeechChunkArtifact.schemaID,
            outputSchemaVersion: SpeechChunkArtifact.schemaVersion)
        let jobs = fixture.request.store
        let job = try await jobs.enqueue(identity)
        let approvalCandidate = try await jobs.approveLocalSpeech(job.id, expectedIdentity: identity, localeIdentifier: "en-US")
        let approval = try #require(approvalCandidate)
        let leaseCandidate = try await jobs.claimApprovedSpeech(approval, duration: 60)
        let lease = try #require(leaseCandidate)
        let word = LocalSpeechWord(text: "original", startSeconds: 0, durationSeconds: 0, confidence: 0.5)
        let recognized = try AppleOnDeviceSpeech.validate(localeIdentifier: "en-US", text: "original", words: [word], duration: 2.0 / 16_000)
        // Synthetic artifact: this test exercises review rather than real recognition.
        let synthetic = SpeechChunkArtifact(version: 1, jobID: job.id, generation: lease.generation,
            checkpointRevision: 0, identity: identity, sampleRate: 16_000, startFrame: 0, frameCount: 2, transcript: recognized)
        #expect(try await jobs.completeWithOutput(lease, expectedRevision: 0, format: .json, bytes: synthetic.encoded()))
        let artifact = try await jobs.committedSpeechChunk(for: job.id, approval: approval)
        let display = LocalSpeechDisplay(assembly: try SpeechTranscriptAssembly(chunks: [artifact], frameCount: 2), approvals: [approval])
        #expect(display.segments.first?.approval == approval)
        let coordinator = CaptureProcessingCoordinator()
        let recorder = ManualRecorder(library: model, processingCoordinator: coordinator) { false }
        let session = LocalSpeechSession(coordinator: coordinator, requestAuthorization: { true }, runSource: { _ in display })
        let controller = RecordingSpeechController(model: model, recorder: recorder, session: session)
        controller.localeIdentifier = "en-US"
        controller.startAfterConfirmation(recording, store: jobs)
        try await eventually { session.transcript != nil }
        let initial = try await controller.readCorrection(for: artifact, presentationID: display.id, store: jobs)
        #expect(initial.revision == 0 && initial.text == "original")
        let saved = try await controller.saveCorrection(for: artifact, presentationID: display.id, store: jobs,
                                                         revision: 0, text: "corrected")
        #expect(saved.revision == 1 && saved.text == "corrected")
        let history = try await controller.correctionHistory(for: artifact, presentationID: display.id, store: jobs)
        #expect(history.corrections.count == 1 && history.corrections.first?.text == "corrected")
        #expect(try await jobs.committedSpeechChunk(for: job.id, approval: approval) == artifact)
        let draft = try #require(controller.correctionDraft(for: artifact))
        await draft.load { .init(revision: 1, text: "corrected") }
        draft.text = "unsaved"
        // A second model and store connection continue monitoring even without a visible editor.
        let otherModel = LibraryModel()
        let otherStore = try JobStore(root: fixture.base.appendingPathComponent("jobs"))
        let otherDraft = try #require(otherModel.correctionDraft(for: artifact))
        await otherDraft.load { .init(revision: 1, text: "corrected", deletionGeneration: history.deletionGeneration) }
        otherDraft.text = "another unsaved edit"
        otherModel.startCorrectionDeletionMonitoring(store: otherStore)
        defer { otherModel.stopCorrectionDeletionMonitoring(); model.stopCorrectionDeletionMonitoring() }
        let deletion = await draft.deleteConfirmed(expectedText: "unsaved", expectedRevision: 1) {
            try await controller.deleteCorrections(for: artifact, presentationID: display.id, store: jobs, revision: 1)
        }
        #expect(deletion == .deleted && draft.invalidated && draft.text.isEmpty)
        let deadline = ContinuousClock.now.advanced(by: .seconds(15))
        while !otherDraft.invalidated, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        #expect(otherDraft.invalidated && otherDraft.text.isEmpty && otherDraft.savedText.isEmpty)
        let newApproval = try await jobs.approveLocalSpeech(job.id, expectedIdentity: identity, localeIdentifier: "en-US")
        let refreshedApproval = try #require(newApproval)
        #expect(refreshedApproval.approvalID != approval.approvalID)
        let refreshedHistory = try await jobs.speechCorrections(for: job.id, approval: refreshedApproval, expectedArtifact: artifact)
        #expect(refreshedHistory.corrections.isEmpty && refreshedHistory.headRevision == 2)
        // A different window's reapproval must not authorize this older presentation.
        await #expect(throws: SpeechCorrectionError.unavailable) {
            try await controller.readCorrection(for: artifact, presentationID: display.id, store: jobs)
        }
        await #expect(throws: SpeechCorrectionError.unavailable) {
            try await controller.saveCorrection(for: artifact, presentationID: display.id, store: jobs,
                                                revision: 1, text: "stale edit")
        }
        await #expect(throws: SpeechCorrectionError.unavailable) {
            try await controller.readCorrection(for: artifact, presentationID: UUID(), store: jobs)
        }
        model.selectedID = nil
        await #expect(throws: SpeechCorrectionError.unavailable) {
            try await controller.correctionHistory(for: artifact, presentationID: display.id, store: jobs)
        }
        await #expect(throws: SpeechCorrectionError.unavailable) {
            try await controller.saveCorrection(for: artifact, presentationID: display.id, store: jobs,
                                                revision: 1, text: "must not save")
        }
        // Exercise the observer against a real process using the v13 deletion transaction.
        // This qualifies SQLite/process interaction, not a second running app binary.
        let later = try await jobs.saveSpeechCorrection(for: job.id, approval: refreshedApproval,
            expectedArtifact: artifact, expectedRevision: 2, text: "saved after deletion")
        let processDraft = try #require(otherModel.correctionDraft(for: artifact))
        await processDraft.load { .init(revision: later.revision, text: later.text,
                                        deletionGeneration: refreshedHistory.deletionGeneration) }
        processDraft.text = "another process will delete this"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        process.arguments = ["-batch", fixture.base.appendingPathComponent("jobs/jobs.sqlite").path, """
            PRAGMA busy_timeout = 5000;
            BEGIN IMMEDIATE;
            DELETE FROM speech_corrections WHERE jobID = '\(job.id.uuidString)';
            UPDATE speech_correction_heads SET lastRevision = 4, baseRevision = 4 WHERE jobID = '\(job.id.uuidString)';
            DELETE FROM speech_approvals WHERE jobID = '\(job.id.uuidString)' AND approvalID = '\(refreshedApproval.approvalID.uuidString)';
            COMMIT;
            """]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        try #require(process.terminationStatus == 0)
        let processDeadline = ContinuousClock.now.advanced(by: .seconds(15))
        while !processDraft.invalidated, ContinuousClock.now < processDeadline { try await Task.sleep(for: .milliseconds(20)) }
        #expect(processDraft.invalidated && processDraft.text.isEmpty && processDraft.savedText.isEmpty)
        #expect(try await jobs.speechCorrectionDeletionGeneration(for: artifact) == refreshedHistory.deletionGeneration + 1)
        controller.finishCorrectionDeletion(for: artifact, presentationID: display.id, uncertain: false)
        #expect(session.transcript == nil && draft.invalidated)

        // A permanent source fence must also clear an unsaved draft, even when the
        // output disappears before the next monitoring pass.
        let sourceDraft = try #require(otherModel.correctionDraft(for: artifact))
        let generation = try await jobs.speechCorrectionDeletionGeneration(for: artifact)
        await sourceDraft.load { .init(revision: 4, text: "original", deletionGeneration: generation) }
        sourceDraft.text = "unsaved source draft"
        try #require(try await jobs.beginSourceDeletionFence(input))
        #expect(try await jobs.purgeFencedSourceCorrections(input) == 0)
        #expect(try await jobs.purgeFencedCommittedOutput(for: job.id, source: input) == .removed)
        try await eventually { sourceDraft.invalidated }
        #expect(sourceDraft.text.isEmpty && sourceDraft.savedText.isEmpty)
    }

    @Test func confirmedSelectionGrantEndsWhenSelectionChanges() async throws {
        let fixture = try SpeechSessionFixture()
        defer { fixture.remove() }
        let source = fixture.base.appendingPathComponent("source.wav")
        try Data("source".utf8).write(to: source)
        let model = LibraryModel(root: fixture.base.appendingPathComponent("library"))
        let library = try await model.openLibrary()
        let recording = try await library.importFile(at: source)
        await model.refresh()
        model.selectedID = recording.id
        let coordinator = CaptureProcessingCoordinator()
        let recorder = ManualRecorder(library: model, processingCoordinator: coordinator) { false }
        let pending = PendingPolicyRun()
        let session = LocalSpeechSession(coordinator: coordinator, requestAuthorization: { true }, runSource: { request in
            await pending.run(request)
        })
        let controller = RecordingSpeechController(model: model, recorder: recorder, session: session)
        controller.localeIdentifier = "en-US"
        #expect(controller.canStart(recording, store: fixture.request.store))
        #expect(!pending.isWaiting && !coordinator.isProcessing)
        controller.startAfterConfirmation(recording, store: fixture.request.store)
        try await eventually { pending.isWaiting }
        let request = try #require(pending.request)
        #expect(try await request.sourceAllows(request.input))
        let identity = JobIdentity(inputs: [request.input], stage: SpeechChunkArtifact.stage, chunk: "pcm16-v1-16000-0-2",
            scopeID: request.context.scopeID, settingsRevision: request.context.settingsRevision,
            policyRevision: request.context.policyRevision, authorizationRevision: request.context.authorizationRevision,
            providerID: SpeechChunkArtifact.provider, accountReference: "local", tenantReference: "local",
            pipelineVersion: request.context.pipelineVersion,
            configurationSHA256: try SpeechChunkArtifact.configurationSHA256(localeIdentifier: request.localeIdentifier),
            runtimeID: request.context.runtimeID, runtimeVersion: request.context.runtimeVersion,
            modelID: request.context.modelID, modelVersion: request.context.modelVersion,
            promptID: "none", promptVersion: "none", outputSchemaID: SpeechChunkArtifact.schemaID,
            outputSchemaVersion: SpeechChunkArtifact.schemaVersion)
        #expect(try await request.policyAllows(identity))
        model.selectedID = nil
        #expect(!(try await request.sourceAllows(request.input)))
        #expect(!(try await request.policyAllows(identity)))
        controller.stopAndClear()
        pending.finish()
        try await eventually { !controller.isBusy && !coordinator.isProcessing }
        #expect(session.transcript == nil)
    }

    @Test func permissionCancellationIgnoresLateSystemReply() async throws {
        let reply = DeferredSpeechReply()
        let task = Task { try await SpeechAuthorization.wait { callback in reply.install(callback) } }
        try await eventually { reply.isWaiting }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        reply.answer(true)
        reply.answer(false)
    }

    @Test func captureCancelsRegisteredSpeechBeforeMicrophoneCanProceed() async throws {
        let fixture = try SpeechSessionFixture()
        defer { fixture.remove() }
        let coordinator = CaptureProcessingCoordinator()
        let pending = PendingSpeechRun()
        let session = LocalSpeechSession(coordinator: coordinator, requestAuthorization: { true }, runSource: { _ in
            await pending.run()
        })
        #expect(session.startAfterConfirmation(fixture.request))
        try await eventually { pending.isWaiting }
        let reservation = try #require(coordinator.beginCapture())
        #expect(coordinator.isProcessing)
        pending.finish()
        #expect(await coordinator.waitForProcessing(toStopFor: reservation))
        #expect(pending.wasCancelled)
        #expect(session.state == .interrupted)
        #expect(session.transcript == nil)
        coordinator.endCapture(reservation)
    }

    @Test func capturePreemptsSavedReviewBeforeMicrophoneCanProceed() async throws {
        let fixture = try SpeechSessionFixture()
        defer { fixture.remove() }
        let coordinator = CaptureProcessingCoordinator()
        let pending = PendingSpeechRun()
        let session = LocalSpeechSession(coordinator: coordinator, reviewSource: { _ in await pending.run() })
        #expect(session.reviewSaved(fixture.request))
        try await eventually { pending.isWaiting }
        let reservation = try #require(coordinator.beginCapture())
        pending.finish()
        #expect(await coordinator.waitForProcessing(toStopFor: reservation))
        #expect(pending.wasCancelled && session.state == .interrupted)
        #expect(session.transcript == nil)
        coordinator.endCapture(reservation)
    }

    @Test func approvalMonitorClosesRevokedTranscriptAndRetainsDraft() async throws {
        let fixture = try SpeechSessionFixture()
        defer { fixture.remove() }
        let source = fixture.base.appendingPathComponent("monitor-source.wav")
        try Data("source".utf8).write(to: source)
        let model = LibraryModel(root: fixture.base.appendingPathComponent("monitor-library"))
        let library = try await model.openLibrary()
        let recording = try await library.importFile(at: source)
        await model.refresh()
        model.selectedID = recording.id
        let input = JobInput(assetID: recording.id, sha256: recording.sha256)
        let identity = JobIdentity(inputs: [input], stage: SpeechChunkArtifact.stage, chunk: "pcm16-v1-16000-0-2",
            scopeID: "manual-selected-local-v1", settingsRevision: "local-only-v1", policyRevision: "selected-source-v1",
            authorizationRevision: "explicit-confirmation-v1", providerID: SpeechChunkArtifact.provider,
            accountReference: "local", tenantReference: "local", pipelineVersion: "apple-speech-chunk-v1",
            configurationSHA256: try SpeechChunkArtifact.configurationSHA256(localeIdentifier: "en-US"),
            runtimeID: "apple-speech", runtimeVersion: "unreported", modelID: "system", modelVersion: "unreported",
            promptID: "none", promptVersion: "none", outputSchemaID: SpeechChunkArtifact.schemaID,
            outputSchemaVersion: SpeechChunkArtifact.schemaVersion)
        let store = fixture.request.store
        let job = try await store.enqueue(identity)
        let candidate = try await store.approveLocalSpeech(job.id, expectedIdentity: identity, localeIdentifier: "en-US")
        let approval = try #require(candidate)
        let claimed = try await store.claimApprovedSpeech(approval, duration: 60)
        let lease = try #require(claimed)
        let word = LocalSpeechWord(text: "original", startSeconds: 0, durationSeconds: 0, confidence: 0.5)
        let recognized = try AppleOnDeviceSpeech.validate(localeIdentifier: "en-US", text: "original", words: [word], duration: 2.0 / 16_000)
        let artifact = SpeechChunkArtifact(version: 1, jobID: job.id, generation: lease.generation,
            checkpointRevision: 0, identity: identity, sampleRate: 16_000, startFrame: 0, frameCount: 2, transcript: recognized)
        #expect(try await store.completeWithOutput(lease, expectedRevision: 0, format: .json, bytes: artifact.encoded()))
        let display = LocalSpeechDisplay(assembly: try SpeechTranscriptAssembly(chunks: [artifact], frameCount: 2), approvals: [approval])
        let passages = try #require(LocalTranscriptSummary.passages(from: display))
        let findings = try LocalTranscriptSummary.validate([
            .init(passage: 1, claim: "A draft action", quote: "original", kind: .action)
        ], against: passages)
        let report = try LocalSummaryReport(id: UUID(), generatedAt: Date(timeIntervalSince1970: 1),
                                            template: .meeting, transcript: display, capturedAudioRole: nil, findings: findings)
        let destination = fixture.base.appendingPathComponent("reports", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
        let exported = try #require(try await report.export(to: destination, library: library, store: store,
                                                           transcript: display, isCurrent: { true }))
        #expect(!exported.reused)
        let json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: exported.url)) as? [String: Any])
        #expect(json["reviewStatus"] as? String == "unreviewed")
        let rows = try #require(json["findings"] as? [[String: Any]])
        let row = try #require(rows.first)
        let evidence = try #require(row["evidence"] as? [String: Any])
        #expect(row["owner"] is NSNull && row["dueDate"] is NSNull)
        #expect(evidence["chunkJobID"] as? String == job.id.uuidString)
        #expect(evidence["quote"] as? String == "original")
        #expect(evidence["startSeconds"] as? Double == 0 && evidence["endSeconds"] as? Double == 2.0 / 16_000)
        #expect(try await report.export(to: destination, library: library, store: store,
                                       transcript: display, isCurrent: { true })?.reused == true)
        let edited = Data("{\"edited\":true}".utf8)
        try edited.write(to: exported.url)
        await #expect(throws: RecordingLibraryError.exportConflict) {
            try await report.export(to: destination, library: library, store: store, transcript: display, isCurrent: { true })
        }
        let coordinator = CaptureProcessingCoordinator()
        let recorder = ManualRecorder(library: model, processingCoordinator: coordinator) { false }
        let session = LocalSpeechSession(coordinator: coordinator, requestAuthorization: { true }, runSource: { _ in display })
        let controller = RecordingSpeechController(model: model, recorder: recorder, session: session)
        controller.localeIdentifier = "en-US"
        controller.startAfterConfirmation(recording, store: store)
        try await eventually { session.transcript != nil }
        let draft = try #require(controller.correctionDraft(for: artifact))
        await draft.load { .init(revision: 0, text: "original") }
        draft.text = "unsaved edit"
        // A late failed check from an older grant must not clear a reopened presentation,
        // even when the synthetic display uses the same presentation ID.
        try await eventually { !coordinator.isProcessing }
        let delayed = PendingApprovalCheck()
        let oldMonitor = Task {
            await controller.monitorPresentedTranscript(store: store, interval: .milliseconds(20), verify: { _, _, _ in
                await delayed.run()
            })
        }
        defer { oldMonitor.cancel(); delayed.finish(false) }
        try await eventually { delayed.isWaiting }
        controller.stopAndClear()
        controller.startAfterConfirmation(recording, store: store)
        try await eventually { session.transcript != nil && !coordinator.isProcessing }
        delayed.finish(false)
        await oldMonitor.value
        #expect(session.transcript != nil && draft.isDirty)
        await controller.monitorPresentedTranscript(store: nil, interval: .milliseconds(20))
        #expect(session.transcript == nil && draft.isDirty)
        controller.startAfterConfirmation(recording, store: store)
        try await eventually { session.transcript != nil && !coordinator.isProcessing }
        let other = try JobStore(root: fixture.base.appendingPathComponent("jobs"))
        #expect(try await store.savedSpeechApprovalsCurrent([approval], chunks: [artifact]))
        let monitor = Task { await controller.monitorPresentedTranscript(store: store, interval: .milliseconds(20)) }
        defer { monitor.cancel() }
        await Task.yield()
        #expect(try await other.revokeLocalSpeech(approval))
        let afterRevocation = fixture.base.appendingPathComponent("revoked-reports", isDirectory: true)
        try FileManager.default.createDirectory(at: afterRevocation, withIntermediateDirectories: false)
        #expect(try await report.export(to: afterRevocation, library: library, store: store,
                                       transcript: display, isCurrent: { true }) == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: afterRevocation.path).isEmpty)
        #expect(try Data(contentsOf: exported.url) == edited)
        try await eventually { session.transcript == nil }
        #expect(draft.isDirty && draft.text == "unsaved edit")
        #expect(controller.message?.contains("approval") == true)
    }

    @Test func localeDiscoveryRequiresTheSelectedSource() async throws {
        let fixture = try SpeechSessionFixture()
        defer { fixture.remove() }
        let source = fixture.base.appendingPathComponent("locale-source.wav")
        try Data("source".utf8).write(to: source)
        let model = LibraryModel(root: fixture.base.appendingPathComponent("locale-library"))
        let library = try await model.openLibrary()
        let recording = try await library.importFile(at: source)
        await model.refresh()
        let recorder = ManualRecorder(library: model) { false }
        let controller = RecordingSpeechController(model: model, recorder: recorder)
        model.selectedID = nil
        #expect(!controller.canFindSavedLocales(recording, store: fixture.request.store))
        model.selectedID = recording.id
        #expect(controller.canFindSavedLocales(recording, store: fixture.request.store))
        controller.findSavedLocales(recording, store: fixture.request.store)
        try await eventually { !controller.isFindingLocales }
        #expect(controller.savedLocales?.locales == [])
        model.selectedID = nil
        controller.stopAndClear()
        #expect(controller.savedLocales == nil)
    }

    @Test func savedReviewDoesNotRequestSpeechPermissionOrStartRecognition() async throws {
        let fixture = try SpeechSessionFixture()
        defer { fixture.remove() }
        let coordinator = CaptureProcessingCoordinator()
        let session = LocalSpeechSession(coordinator: coordinator, requestAuthorization: {
            Issue.record("Saved review must not request speech permission")
            return false
        }, runSource: { _ in
            Issue.record("Saved review must not start recognition")
            return stubTranscript("unexpected")
        }, reviewSource: { _ in stubTranscript("saved") })
        #expect(session.reviewSaved(fixture.request))
        try await eventually { session.state == .completed && !coordinator.isProcessing }
        #expect(session.transcript?.segments.first?.text == "saved")
    }

    @Test func deniedPermissionDoesNotRunAndCompletedTextIsRetained() async throws {
        let fixture = try SpeechSessionFixture()
        defer { fixture.remove() }
        let coordinator = CaptureProcessingCoordinator()
        let denied = LocalSpeechSession(coordinator: coordinator, requestAuthorization: { false }, runSource: { _ in
            Issue.record("Recognition must not run without permission")
            return stubTranscript("unexpected")
        })
        #expect(denied.startAfterConfirmation(fixture.request))
        try await eventually { denied.state == .denied && !coordinator.isProcessing }
        #expect(denied.transcript == nil)
        let session = LocalSpeechSession(coordinator: coordinator, requestAuthorization: { true }, runSource: { _ in stubTranscript("unreviewed text") })
        #expect(session.startAfterConfirmation(fixture.request))
        try await eventually { session.state == .completed && !coordinator.isProcessing }
        #expect(session.transcript?.segments.first?.text == "unreviewed text")
    }

    private func eventually(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(15))
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        #expect(condition())
        if !condition() { throw SpeechSessionTimeout() }
    }
}

private struct SpeechSessionTimeout: Error {}

@MainActor
private final class PendingApprovalCheck {
    private var continuation: CheckedContinuation<Bool, Never>?
    var isWaiting: Bool { continuation != nil }
    func run() async -> Bool { await withCheckedContinuation { continuation = $0 } }
    func finish(_ value: Bool) { continuation?.resume(returning: value); continuation = nil }
}

@MainActor
private final class PendingPolicyRun {
    private var continuation: CheckedContinuation<Void, Never>?
    private(set) var request: LocalSpeechRequest?
    var isWaiting: Bool { continuation != nil }
    func run(_ request: LocalSpeechRequest) async -> LocalSpeechDisplay {
        self.request = request
        await withCheckedContinuation { continuation = $0 }
        return stubTranscript("must not be displayed")
    }
    func finish() { continuation?.resume(); continuation = nil }
}

@MainActor
private final class PendingSpeechRun {
    private var continuation: CheckedContinuation<Void, Never>?
    private(set) var wasCancelled = false
    var isWaiting: Bool { continuation != nil }
    func run() async -> LocalSpeechDisplay {
        await withCheckedContinuation { continuation = $0 }
        wasCancelled = Task.isCancelled
        return stubTranscript("must not be displayed")
    }
    func finish() { continuation?.resume(); continuation = nil }
}

private func stubTranscript(_ text: String) -> LocalSpeechDisplay {
    LocalSpeechDisplay(segments: [.init(id: UUID(), startSeconds: 0, endSeconds: 1, text: text, words: [])])
}

private final class DeferredSpeechReply: @unchecked Sendable {
    private let lock = NSLock()
    private var callback: (@Sendable (Bool) -> Void)?
    var isWaiting: Bool { lock.withLock { callback != nil } }
    func install(_ callback: @escaping @Sendable (Bool) -> Void) { lock.withLock { self.callback = callback } }
    func answer(_ value: Bool) { lock.withLock { callback }?(value) }
}

private struct SpeechSessionFixture {
    let base: URL
    let request: LocalSpeechRequest
    init() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("RecollectSpeechSession-\(UUID())")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        self.base = base
        request = LocalSpeechRequest(store: try JobStore(root: base.appendingPathComponent("jobs")),
            library: try RecordingLibrary(root: base.appendingPathComponent("library")),
            input: JobInput(assetID: UUID(), sha256: String(repeating: "0", count: 64)), localeIdentifier: "en-US",
            context: SpeechJobContext(scopeID: "scope", settingsRevision: "settings1", policyRevision: "policy1",
                authorizationRevision: "auth1", pipelineVersion: "one", runtimeID: "apple-speech",
                runtimeVersion: "unreported", modelID: "system", modelVersion: "unreported"),
            sourceAllows: { _ in true }, policyAllows: { _ in true })
    }
    func remove() { try? FileManager.default.removeItem(at: base) }
}
