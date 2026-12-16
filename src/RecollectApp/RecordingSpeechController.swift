import Foundation
import Observation
import RecollectCore

/// A temporary, one-source local grant created only after the UI's explicit confirmation.
/// It is not a general configured data-scope, retention or participant-consent policy.
@MainActor
@Observable
final class RecordingSpeechController {
    var localeIdentifier = Locale.current.identifier.replacingOccurrences(of: "_", with: "-")
    private(set) var preparing = false
    private(set) var reviewingSaved = false
    private(set) var revokingTranscriptAccess = false
    private(set) var message: String?
    private(set) var savedLocales: SavedSpeechLocaleInventory?
    private(set) var localeSearchMessage: String?
    private(set) var summary: [LocalTranscriptSummary.Finding]?
    private(set) var summaryMessage: String?
    private(set) var summaryReport: LocalSummaryReport?
    private(set) var isExportingSummary = false
    private(set) var summaryExportMessage: String?
    let session: LocalSpeechSession
    private let model: LibraryModel
    private let recorder: ManualRecorder
    private var grant: UUID?
    private var speechGrantRevision: UUID?
    private var preparation: Task<Void, Never>?
    private var preparationID: UUID?
    private var localeSearchTask: Task<Void, Never>?
    private var localeSearchID: UUID?
    private var summaryID: UUID?
    private var summaryOperation: UUID?
    private var selectedAudioSourceID: UUID?
    private var audioRole: SpeechJobContext.AudioRole?

    private static func localContext(for role: SpeechJobContext.AudioRole?) -> SpeechJobContext {
        SpeechJobContext(scopeID: "manual-selected-local-v1", settingsRevision: "local-only-v1",
        policyRevision: "selected-source-v1", authorizationRevision: "explicit-confirmation-v1",
        pipelineVersion: "apple-speech-chunk-v1", runtimeID: "apple-speech", runtimeVersion: "unreported",
        modelID: "system", modelVersion: "unreported", capturedAudioRole: role)
    }

    init(model: LibraryModel, recorder: ManualRecorder, session: LocalSpeechSession? = nil) {
        self.model = model
        self.recorder = recorder
        self.session = session ?? LocalSpeechSession(coordinator: recorder.processingCoordinator)
    }

    var speechRevision: UUID? { model.localProcessing.enabledRevision(for: .speech) }
    var summaryRevision: UUID? { model.localProcessing.enabledRevision(for: .transcriptSummaries) }

    var isFindingLocales: Bool { localeSearchID != nil }
    var isSummarizing: Bool { summaryOperation != nil }
    var isBusy: Bool { preparing || session.isActive || isFindingLocales || isSummarizing || revokingTranscriptAccess }

    func canStart(_ recording: Recording, store: JobStore?) -> Bool {
        speechRevision != nil && store != nil && canContainSpeech(recording) && !isBusy && !model.isBusy && !recorder.isActive && model.selectedID == recording.id &&
        !localeIdentifier.isEmpty && localeIdentifier.utf8.count <= 64 &&
        localeIdentifier.utf8.allSatisfy { (33...126).contains($0) }
    }

    func canFindSavedLocales(_ recording: Recording, store: JobStore?) -> Bool {
        speechRevision != nil && store != nil && canContainSpeech(recording) && !isBusy && !model.isBusy && !recorder.isActive && model.selectedID == recording.id &&
        model.recordings.contains { $0.id == recording.id && $0.sha256 == recording.sha256 }
    }

    private func canContainSpeech(_ recording: Recording) -> Bool {
        guard let video = recording.screenVideo else { return true }
        return video.hasSingleAudioTrack || selectedAudioRole(for: recording) != nil
    }

    func selectedAudioRole(for recording: Recording) -> SpeechJobContext.AudioRole? {
        selectedAudioSourceID == recording.id ? audioRole : nil
    }

    func selectAudioRole(_ role: SpeechJobContext.AudioRole?, for recording: Recording) {
        guard !isBusy, model.selectedID == recording.id,
              let tracks = recording.screenVideo?.isolatedAudioTracks,
              role == nil || tracks.contains(where: { $0.role == role }),
              selectedAudioRole(for: recording) != role else { return }
        stopAndClear()
        selectedAudioSourceID = recording.id
        audioRole = role
    }

    /// Explicitly inspect locale metadata for the selected source. The list is not authorization
    /// to read artifacts and may be stale by the time the user chooses a locale.
    func findSavedLocales(_ recording: Recording, store: JobStore?) {
        guard canFindSavedLocales(recording, store: store), let store, let revision = speechRevision else { return }
        let token = UUID()
        let input = JobInput(assetID: recording.id, sha256: recording.sha256)
        let context = Self.localContext(for: selectedAudioRole(for: recording))
        localeSearchID = token
        savedLocales = nil
        localeSearchMessage = nil
        localeSearchTask = Task { [weak self] in
            guard let self else { return }
            defer { if localeSearchID == token { localeSearchID = nil; localeSearchTask = nil } }
            do {
                let result = try await store.savedSpeechLocales(for: input, context: context)
                try Task.checkCancellation()
                guard localeSearchID == token, speechRevision == revision, !recorder.isActive, !model.isBusy, model.selectedID == input.assetID,
                      model.recordings.contains(where: { $0.id == input.assetID && $0.sha256 == input.sha256 }) else { return }
                savedLocales = result
            } catch is CancellationError {
                return
            } catch {
                guard localeSearchID == token else { return }
                localeSearchMessage = "Saved locales could not be checked. Try again."
            }
        }
    }

    func cancelLocaleSearch() {
        localeSearchTask?.cancel()
        localeSearchTask = nil
        localeSearchID = nil
    }

    /// The caller must present the confirmation before this method is called.
    func startAfterConfirmation(_ recording: Recording, store: JobStore?) {
        prepare(recording, store: store, reviewOnly: false)
    }

    /// User explicitly requests a read of currently approved saved output for this source.
    func reviewSaved(_ recording: Recording, store: JobStore?) {
        prepare(recording, store: store, reviewOnly: true)
    }

    private func prepare(_ recording: Recording, store: JobStore?, reviewOnly: Bool) {
        guard canStart(recording, store: store), let store, let revision = speechRevision else { return }
        clearSummary()
        let token = UUID()
        let input = JobInput(assetID: recording.id, sha256: recording.sha256)
        let locale = localeIdentifier
        let context = Self.localContext(for: selectedAudioRole(for: recording))
        grant = token
        speechGrantRevision = revision
        reviewingSaved = reviewOnly
        preparationID = token
        preparing = true
        message = nil
        preparation = Task { [weak self] in
            guard let self else { return }
            defer { if preparationID == token { preparing = false; preparation = nil; preparationID = nil } }
            do {
                let library = try await model.openLibrary()
                try Task.checkCancellation()
                guard allows(input, token: token), localeIdentifier == locale else {
                    grant = nil
                    message = reviewOnly ? "The selected source or recording state changed. Choose the source and try again." : "The selected source or recording state changed. Confirm again to transcribe."
                    return
                }
                let request = LocalSpeechRequest(store: store, library: library, input: input, localeIdentifier: locale,
                    context: context, sourceAllows: { [weak self] candidate in
                        try Task.checkCancellation()
                        guard candidate == input else { return false }
                        return await self?.allows(input, token: token) ?? false
                    }, policyAllows: { [weak self] identity in
                        try Task.checkCancellation()
                        guard identity.inputs == [input], identity.stage == SpeechChunkArtifact.stage,
                              identity.providerID == SpeechChunkArtifact.provider,
                              identity.accountReference == "local", identity.tenantReference == "local",
                              identity.scopeID == "manual-selected-local-v1", identity.settingsRevision == "local-only-v1",
                              identity.policyRevision == "selected-source-v1",
                              identity.authorizationRevision == "explicit-confirmation-v1",
                              identity.pipelineVersion == context.pipelineVersion,
                              identity.outputSchemaID == SpeechChunkArtifact.schemaID,
                              identity.outputSchemaVersion == SpeechChunkArtifact.schemaVersion,
                              identity.configurationSHA256 == (try SpeechChunkArtifact.configurationSHA256(localeIdentifier: locale)) else { return false }
                        return await self?.allows(input, token: token) ?? false
                    })
                let started = reviewOnly ? session.reviewSaved(request) : session.startAfterConfirmation(request)
                guard started else {
                    grant = nil
                    message = "Recording or another background operation is active. Try again when it stops."
                    return
                }
            } catch is CancellationError {
                return
            } catch {
                grant = nil
                message = "The local library could not be opened. Refresh and try again."
            }
        }
    }

    func stopAndClear(resetTrack: Bool = false) {
        if resetTrack {
            selectedAudioSourceID = nil
            audioRole = nil
        }
        clearSummary()
        cancelLocaleSearch()
        savedLocales = nil
        localeSearchMessage = nil
        grant = nil
        speechGrantRevision = nil
        preparation?.cancel()
        preparation = nil
        preparationID = nil
        preparing = false
        reviewingSaved = false
        message = nil
        session.clear()
    }

    func generateSummary(template: LocalTranscriptSummary.Template, store: JobStore?) {
        guard !isBusy, LocalTranscriptSummary.isAvailable, let revision = summaryRevision,
              let store, let token = grant,
              let transcript = session.transcript, let source = transcript.source,
              let passages = LocalTranscriptSummary.passages(from: transcript), allows(source, token: token) else { return }
        let request = UUID()
        guard let operation = recorder.processingCoordinator.startOwnedProcessing({ [weak self] in
            await self?.runSummary(request: request, transcript: transcript, passages: passages, template: template, source: source,
                                   token: token, revision: revision, store: store)
        }) else {
            summaryMessage = "Wait for current recording or processing to finish."
            return
        }
        summaryID = request
        summaryOperation = operation
        summary = nil
        summaryReport = nil
        summaryMessage = nil
        summaryExportMessage = nil
    }

    func revokePresentedAccess(presentationID: UUID, store: JobStore?) async {
        guard !isBusy, let store, let token = grant, let transcript = session.transcript,
              transcript.id == presentationID, let source = transcript.source, allows(source, token: token) else { return }
        let approvals = transcript.segments.compactMap(\.approval)
        guard !approvals.isEmpty, approvals.count == transcript.segments.count else { return }
        revokingTranscriptAccess = true
        defer { revokingTranscriptAccess = false }
        let result: String
        do {
            result = try await store.revokeLocalSpeech(approvals)
                ? "Access to the displayed transcript chunks was revoked."
                : "Approval changed before access could be revoked. Reopen the transcript to see its current state."
        } catch {
            result = "Recollect couldn’t verify whether access was revoked. Reopen the transcript to check."
        }
        guard grant == token, session.transcript?.id == presentationID else { return }
        stopAndClear()
        message = result
    }

    func clearSummary() {
        if let summaryOperation { recorder.processingCoordinator.cancelProcessing(summaryOperation) }
        summaryID = nil
        summaryOperation = nil
        isExportingSummary = false
        summary = nil
        summaryReport = nil
        summaryMessage = nil
        summaryExportMessage = nil
    }

    private func runSummary(request: UUID, transcript: LocalSpeechDisplay,
                            passages: [LocalTranscriptSummary.Passage], template: LocalTranscriptSummary.Template,
                            source: JobInput, token: UUID, revision: UUID, store: JobStore) async {
        defer {
            if summaryID == request {
                summaryID = nil
                summaryOperation = nil
            }
        }
        let chunks = transcript.segments.compactMap(\.artifact)
        let approvals = transcript.segments.compactMap(\.approval)
        func isCurrent() -> Bool {
            summaryRevision == revision && summaryID == request && session.transcript?.id == transcript.id && !model.isBusy && allows(source, token: token)
        }
        do {
            guard chunks.count == transcript.segments.count, approvals.count == chunks.count, isCurrent() else { return }
            _ = try await model.verifiedOriginal(for: source)
            guard try await store.savedSpeechApprovalsCurrent(approvals, chunks: chunks), isCurrent() else { return }
            try Task.checkCancellation()
            let findings = try await LocalTranscriptSummary.generate(from: passages, template: template)
            try Task.checkCancellation()
            guard isCurrent() else { return }
            _ = try await model.verifiedOriginal(for: source)
            guard try await store.savedSpeechApprovalsCurrent(approvals, chunks: chunks), isCurrent() else { return }
            try Task.checkCancellation()
            summaryReport = try LocalSummaryReport(id: request, generatedAt: Date(), template: template,
                                                   transcript: transcript, capturedAudioRole: audioRole, findings: findings)
            summary = findings
        } catch is CancellationError {
            return
        } catch {
            if isCurrent() { summaryMessage = "Couldn’t produce a local summary with verifiable transcript excerpts." }
        }
    }

    func exportSummary(_ reportID: UUID, to destination: URL, store: JobStore?) {
        guard !isBusy, !model.isBusy, let store, let token = grant, let revision = summaryRevision,
              let transcript = session.transcript, let report = summaryReport, report.id == reportID,
              transcript.source == report.source, allows(report.source, token: token) else { return }
        summaryMessage = nil
        summaryExportMessage = nil
        guard let operation = recorder.processingCoordinator.startOwnedProcessing({ [weak self] in
            await self?.writeSummaryExport(report, transcript: transcript, destination: destination,
                                           store: store, token: token, revision: revision)
        }) else {
            summaryMessage = "Wait for current recording or processing to finish."
            return
        }
        summaryID = reportID
        summaryOperation = operation
        isExportingSummary = true
    }

    private func writeSummaryExport(_ report: LocalSummaryReport, transcript: LocalSpeechDisplay, destination: URL,
                                    store: JobStore, token: UUID, revision: UUID) async {
        defer {
            if summaryID == report.id {
                summaryID = nil
                summaryOperation = nil
                isExportingSummary = false
            }
        }
        func current() -> Bool {
            summaryID == report.id && summaryReport?.id == report.id && summaryRevision == revision
                && session.transcript?.id == transcript.id && allows(report.source, token: token) && !model.isBusy
        }
        let scoped = destination.startAccessingSecurityScopedResource()
        defer { if scoped { destination.stopAccessingSecurityScopedResource() } }
        do {
            guard current() else { return }
            let library = try await model.openLibrary()
            guard let exported = try await report.export(to: destination, library: library, store: store,
                                                          transcript: transcript, isCurrent: current) else {
                if current() { summaryMessage = "Transcript approval has changed. Reopen the transcript before exporting." }
                return
            }
            guard current() else { return }
            summaryExportMessage = exported.reused ? "This summary already exists in the selected folder."
                : "Exported the summary to \(exported.url.lastPathComponent)."
        } catch is CancellationError {
            return
        } catch let error as RecordingLibraryError {
            if current() { summaryMessage = error.localizedDescription }
        } catch {
            if current() { summaryMessage = "Couldn’t verify the source or transcript approval for export." }
        }
    }

    /// Best-effort monitoring while the transcript panel is mounted. Never clear a newer
    /// presentation after an await, and retain unsaved correction drafts if access is lost.
    func monitorPresentedTranscript(store: JobStore?, interval: Duration = .seconds(2),
        verify: (@Sendable (JobStore, [ManualSpeechApproval], [SpeechChunkArtifact]) async throws -> Bool)? = nil) async {
        guard let transcript = session.transcript, let token = grant else { return }
        let presentationID = transcript.id
        func stillPresented() -> Bool {
            session.transcript?.id == presentationID && grant == token
        }
        func closePresentation() {
            guard !Task.isCancelled, stillPresented() else { return }
            stopAndClear()
            message = "Transcript closed because its approval or job store could not be verified. Unsaved correction drafts remain in the app."
        }
        guard let store, let source = transcript.source, !transcript.segments.isEmpty else {
            closePresentation()
            return
        }
        let chunks = transcript.segments.compactMap(\.artifact)
        let approvals = transcript.segments.compactMap(\.approval)
        guard chunks.count == transcript.segments.count, approvals.count == chunks.count else {
            closePresentation()
            return
        }
        while !Task.isCancelled && stillPresented() {
            guard allows(source, token: token) else { closePresentation(); return }
            do {
                let current: Bool
                if let verify { current = try await verify(store, approvals, chunks) }
                else { current = try await store.savedSpeechApprovalsCurrent(approvals, chunks: chunks) }
                try Task.checkCancellation()
                guard stillPresented() else { return }
                guard current && allows(source, token: token) else { closePresentation(); return }
                try await Task.sleep(for: interval)
            } catch is CancellationError {
                return
            } catch {
                closePresentation()
                return
            }
        }
    }

    func correctionDraft(for artifact: SpeechChunkArtifact) -> SpeechCorrectionDraft? {
        model.correctionDraft(for: artifact)
    }

    func readCorrection(for artifact: SpeechChunkArtifact, presentationID: UUID,
                        store: JobStore) async throws -> SpeechCorrectionDraft.Snapshot {
        model.startCorrectionDeletionMonitoring(store: store)
        let page = try await correctionHistory(for: artifact, presentationID: presentationID, store: store)
        return .init(revision: page.headRevision,
                     text: page.corrections.last?.text ?? artifact.transcript.text,
                     deletionGeneration: page.deletionGeneration)
    }

    func correctionHistory(for artifact: SpeechChunkArtifact, presentationID: UUID,
                           store: JobStore) async throws -> SpeechCorrectionPage {
        guard let token = grant, let approval = presentedApproval(for: artifact, presentationID: presentationID) else {
            throw SpeechCorrectionError.unavailable
        }
        return try await SpeechCorrectionAccess.read(check: {
            try await self.correctionAllowed(artifact, approval: approval, presentationID: presentationID, token: token, store: store)
        }, operation: {
            let page = try await store.speechCorrections(for: artifact.jobID, approval: approval,
                                                         expectedArtifact: artifact, limit: 100)
            guard !page.hasMore else { throw SpeechCorrectionError.unavailable }
            return page
        })
    }

    func saveCorrection(for artifact: SpeechChunkArtifact, presentationID: UUID, store: JobStore,
                        revision: Int64, text: String) async throws -> SpeechCorrectionDraft.Snapshot {
        guard let token = grant, let approval = presentedApproval(for: artifact, presentationID: presentationID) else {
            throw SpeechCorrectionError.unavailable
        }
        return try await SpeechCorrectionAccess.save(check: {
            try await self.correctionAllowed(artifact, approval: approval, presentationID: presentationID, token: token, store: store)
        }, operation: {
            let saved = try await store.saveSpeechCorrection(for: artifact.jobID, approval: approval,
                expectedArtifact: artifact, expectedRevision: revision, text: text)
            return .init(revision: saved.revision, text: saved.text)
        })
    }

    func deleteCorrections(for artifact: SpeechChunkArtifact, presentationID: UUID, store: JobStore,
                           revision: Int64) async throws -> Bool {
        guard let token = grant, let approval = presentedApproval(for: artifact, presentationID: presentationID) else {
            throw SpeechCorrectionError.unavailable
        }
        return try await SpeechCorrectionAccess.delete(before: {
            try await self.correctionAllowed(artifact, approval: approval, presentationID: presentationID, token: token, store: store)
        }, after: {
            try await self.correctionSourceAllowed(artifact, approval: approval, presentationID: presentationID, token: token)
        }, operation: {
            try await store.deleteSpeechCorrections(for: artifact.jobID, approval: approval,
                                                    expectedArtifact: artifact, expectedRevision: revision)
        })
    }

    /// Never clear a newer presentation if selection changed while deletion was running.
    func finishCorrectionDeletion(for artifact: SpeechChunkArtifact, presentationID: UUID, uncertain: Bool) {
        _ = model.invalidateCorrectionDraft(for: artifact)
        guard session.transcript?.id == presentationID else { return }
        stopAndClear()
        message = uncertain
            ? "Deletion may have completed. Confirm transcription again to reload the current state."
            : "Correction revisions were deleted locally. Confirm transcription again to review this source."
    }

    /// This is the same narrow selected-source grant used for local speech, not a configured
    /// retention or data-scope policy. Recheck it after hashing the original as well as before.
    private func correctionAllowed(_ artifact: SpeechChunkArtifact, approval: ManualSpeechApproval,
                                   presentationID: UUID, token: UUID, store: JobStore) async throws -> Bool {
        guard try await correctionSourceAllowed(artifact, approval: approval, presentationID: presentationID, token: token),
              try await store.currentLocalSpeechApproval(for: artifact.jobID) == approval else { return false }
        guard let source = artifact.identity.inputs.first else { return false }
        return correctionContextMatches(artifact, approval: approval, source: source, presentationID: presentationID, token: token)
    }

    private func correctionSourceAllowed(_ artifact: SpeechChunkArtifact, approval: ManualSpeechApproval,
                                         presentationID: UUID, token: UUID) async throws -> Bool {
        guard artifact.identity.inputs.count == 1, let source = artifact.identity.inputs.first,
              correctionContextMatches(artifact, approval: approval, source: source, presentationID: presentationID, token: token) else { return false }
        _ = try await model.verifiedOriginal(for: source)
        try Task.checkCancellation()
        return correctionContextMatches(artifact, approval: approval, source: source, presentationID: presentationID, token: token)
    }

    private func presentedApproval(for artifact: SpeechChunkArtifact, presentationID: UUID) -> ManualSpeechApproval? {
        guard let transcript = session.transcript, transcript.id == presentationID else { return nil }
        return transcript.segments.first { $0.artifact == artifact }?.approval
    }

    private func correctionContextMatches(_ artifact: SpeechChunkArtifact, approval: ManualSpeechApproval, source: JobInput,
                                          presentationID: UUID, token: UUID) -> Bool {
        guard !model.isBusy, allows(source, token: token), let transcript = session.transcript,
              transcript.id == presentationID, transcript.source == source else { return false }
        return transcript.segments.contains { $0.artifact == artifact && $0.approval == approval }
    }

    private func allows(_ input: JobInput, token: UUID) -> Bool {
        grant == token && speechRevision != nil && speechRevision == speechGrantRevision && !recorder.isActive && model.selectedID == input.assetID &&
        model.recordings.contains { $0.id == input.assetID && $0.sha256 == input.sha256 }
    }
}
