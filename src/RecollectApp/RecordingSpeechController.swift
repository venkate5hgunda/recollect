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
    private(set) var message: String?
    let session: LocalSpeechSession
    private let model: LibraryModel
    private let recorder: ManualRecorder
    private var grant: UUID?
    private var preparation: Task<Void, Never>?
    private var preparationID: UUID?

    init(model: LibraryModel, recorder: ManualRecorder, session: LocalSpeechSession? = nil) {
        self.model = model
        self.recorder = recorder
        self.session = session ?? LocalSpeechSession(coordinator: recorder.processingCoordinator)
    }

    var isBusy: Bool { preparing || session.isActive }

    func canStart(_ recording: Recording, store: JobStore?) -> Bool {
        store != nil && !isBusy && !model.isBusy && !recorder.isActive && model.selectedID == recording.id &&
        !localeIdentifier.isEmpty && localeIdentifier.utf8.count <= 64 &&
        localeIdentifier.utf8.allSatisfy { (33...126).contains($0) }
    }

    /// The caller must present the confirmation before this method is called.
    func startAfterConfirmation(_ recording: Recording, store: JobStore?) {
        guard canStart(recording, store: store), let store else { return }
        let token = UUID()
        let input = JobInput(assetID: recording.id, sha256: recording.sha256)
        let locale = localeIdentifier
        grant = token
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
                    message = "The selected source or recording state changed. Confirm again to transcribe."
                    return
                }
                let context = SpeechJobContext(scopeID: "manual-selected-local-v1", settingsRevision: "local-only-v1",
                    policyRevision: "selected-source-v1", authorizationRevision: "explicit-confirmation-v1",
                    pipelineVersion: "apple-speech-chunk-v1", runtimeID: "apple-speech", runtimeVersion: "unreported",
                    modelID: "system", modelVersion: "unreported")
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
                              identity.outputSchemaID == SpeechChunkArtifact.schemaID,
                              identity.outputSchemaVersion == SpeechChunkArtifact.schemaVersion,
                              identity.configurationSHA256 == (try SpeechChunkArtifact.configurationSHA256(localeIdentifier: locale)) else { return false }
                        return await self?.allows(input, token: token) ?? false
                    })
                guard session.startAfterConfirmation(request) else {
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

    func stopAndClear() {
        grant = nil
        preparation?.cancel()
        preparation = nil
        preparationID = nil
        preparing = false
        message = nil
        session.clear()
    }

    private func allows(_ input: JobInput, token: UUID) -> Bool {
        grant == token && !recorder.isActive && model.selectedID == input.assetID &&
        model.recordings.contains { $0.id == input.assetID && $0.sha256 == input.sha256 }
    }
}
