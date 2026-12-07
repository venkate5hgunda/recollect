import Foundation
import RecollectCore
import Testing
@testable import RecollectApp

@MainActor
struct LocalSpeechSessionTests {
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

    @Test func deniedPermissionDoesNotRunAndCompletedTextIsRetained() async throws {
        let fixture = try SpeechSessionFixture()
        defer { fixture.remove() }
        let coordinator = CaptureProcessingCoordinator()
        let denied = LocalSpeechSession(coordinator: coordinator, requestAuthorization: { false }, runSource: { _ in
            Issue.record("Recognition must not run without permission")
            return "unexpected"
        })
        #expect(denied.startAfterConfirmation(fixture.request))
        try await eventually { denied.state == .denied && !coordinator.isProcessing }
        #expect(denied.transcript == nil)
        let session = LocalSpeechSession(coordinator: coordinator, requestAuthorization: { true }, runSource: { _ in "unreviewed text" })
        #expect(session.startAfterConfirmation(fixture.request))
        try await eventually { session.state == .completed && !coordinator.isProcessing }
        #expect(session.transcript == "unreviewed text")
    }

    private func eventually(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        #expect(condition())
        if !condition() { throw SpeechSessionTimeout() }
    }
}

private struct SpeechSessionTimeout: Error {}

@MainActor
private final class PendingPolicyRun {
    private var continuation: CheckedContinuation<Void, Never>?
    private(set) var request: LocalSpeechRequest?
    var isWaiting: Bool { continuation != nil }
    func run(_ request: LocalSpeechRequest) async -> String {
        self.request = request
        await withCheckedContinuation { continuation = $0 }
        return "must not be displayed"
    }
    func finish() { continuation?.resume(); continuation = nil }
}

@MainActor
private final class PendingSpeechRun {
    private var continuation: CheckedContinuation<Void, Never>?
    private(set) var wasCancelled = false
    var isWaiting: Bool { continuation != nil }
    func run() async -> String {
        await withCheckedContinuation { continuation = $0 }
        wasCancelled = Task.isCancelled
        return "must not be displayed"
    }
    func finish() { continuation?.resume(); continuation = nil }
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
