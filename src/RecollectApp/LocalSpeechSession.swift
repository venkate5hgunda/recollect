import Foundation
import Observation
import RecollectCore
@preconcurrency import Speech

/// The invoking UI must obtain informed confirmation and supply real current policy checks.
/// This request does not itself authenticate consent, model identity or scope.
struct LocalSpeechRequest: Sendable {
    let store: JobStore
    let library: RecordingLibrary
    let input: JobInput
    let localeIdentifier: String
    let context: SpeechJobContext
    let sourceAllows: @Sendable (JobInput) async throws -> Bool
    let policyAllows: @Sendable (JobIdentity) async throws -> Bool
    var onProgress: @Sendable (SpeechRunProgress) async -> Void = { _ in }
}

@MainActor
@Observable
final class LocalSpeechSession {
    enum State: Equatable { case idle, requestingPermission, processing, reviewing, stopping, completed, denied, interrupted, unavailable, savedUnavailable }
    private(set) var state: State = .idle
    private(set) var transcript: LocalSpeechDisplay?
    private(set) var progress: SpeechRunProgress?
    private var owner: UUID?
    private let coordinator: CaptureProcessingCoordinator
    private let requestAuthorization: @Sendable () async throws -> Bool
    private let runSource: @Sendable (LocalSpeechRequest) async throws -> LocalSpeechDisplay
    private let reviewSource: @Sendable (LocalSpeechRequest) async throws -> LocalSpeechDisplay
    var isActive: Bool { owner != nil }

    init(coordinator: CaptureProcessingCoordinator,
         requestAuthorization: @escaping @Sendable () async throws -> Bool = SpeechAuthorization.request,
         runSource: @escaping @Sendable (LocalSpeechRequest) async throws -> LocalSpeechDisplay = LocalSpeechSession.runSource,
         reviewSource: @escaping @Sendable (LocalSpeechRequest) async throws -> LocalSpeechDisplay = LocalSpeechSession.reviewSource) {
        self.coordinator = coordinator
        self.requestAuthorization = requestAuthorization
        self.runSource = runSource
        self.reviewSource = reviewSource
    }

    /// Only call after the user confirms this source, locale and local processing. The caller
    /// must keep the supplied source and policy checks current for the full operation.
    @discardableResult
    func startAfterConfirmation(_ request: LocalSpeechRequest) -> Bool {
        guard owner == nil else { return false }
        transcript = nil
        state = .requestingPermission
        guard let token = coordinator.startOwnedProcessing({ [weak self] in
            await self?.execute(request)
        }) else {
            state = .unavailable
            return false
        }
        owner = token
        return true
    }

    /// Explicitly review only existing approved output; never requests speech permission or
    /// dispatches inference. Capture still preempts this potentially expensive source check.
    @discardableResult
    func reviewSaved(_ request: LocalSpeechRequest) -> Bool {
        guard owner == nil else { return false }
        transcript = nil
        state = .reviewing
        guard let token = coordinator.startOwnedProcessing({ [weak self] in
            await self?.executeSavedReview(request)
        }) else {
            state = .savedUnavailable
            return false
        }
        owner = token
        return true
    }

    private func executeSavedReview(_ request: LocalSpeechRequest) async {
        defer { owner = nil }
        do {
            try Task.checkCancellation()
            let result = try await reviewSource(request)
            try Task.checkCancellation()
            transcript = result
            state = .completed
        } catch is CancellationError {
            state = .interrupted
        } catch {
            state = .savedUnavailable
        }
    }

    func cancel() {
        guard let owner else { return }
        state = .stopping
        coordinator.cancelProcessing(owner)
    }

    func clear() {
        transcript = nil
        if owner != nil { cancel() } else { state = .idle }
    }

    private func execute(_ request: LocalSpeechRequest) async {
        defer { progress = nil; owner = nil }
        do {
            try Task.checkCancellation()
            guard try await requestAuthorization() else { state = .denied; return }
            try Task.checkCancellation()
            state = .processing
            var observed = request
            let token = owner
            observed.onProgress = { [weak self] update in
                await self?.receiveProgress(update, owner: token)
            }
            let result = try await runSource(observed)
            try Task.checkCancellation()
            transcript = result
            state = .completed
        } catch is CancellationError {
            state = .interrupted
        } catch {
            // Do not display raw provider errors, which may contain captured content.
            state = .unavailable
        }
    }

    private func receiveProgress(_ update: SpeechRunProgress, owner token: UUID?) {
        guard let token, owner == token, state == .processing, !Task.isCancelled else { return }
        progress = update
    }

    private nonisolated static func reviewSource(_ request: LocalSpeechRequest) async throws -> LocalSpeechDisplay {
        let result = try await SpeechSourceRun.reviewAvailable(store: request.store, library: request.library,
            input: request.input, localeIdentifier: request.localeIdentifier, context: request.context,
            sourceAllows: request.sourceAllows, policyAllows: request.policyAllows)
        switch result {
        case .completed(let assembly, let approvals): return LocalSpeechDisplay(assembly: assembly, approvals: approvals)
        case .partial(let partial, let approvals): return LocalSpeechDisplay(partial: partial, approvals: approvals)
        case .stopped: throw LocalSpeechStopped()
        }
    }

    private nonisolated static func runSource(_ request: LocalSpeechRequest) async throws -> LocalSpeechDisplay {
        let result = try await SpeechSourceRun.runAfterUserConfirmation(store: request.store, library: request.library,
            input: request.input, localeIdentifier: request.localeIdentifier, context: request.context, leaseDuration: 180,
            onProgress: request.onProgress, sourceAllows: { input in
                guard SFSpeechRecognizer.authorizationStatus() == .authorized else { return false }
                return try await request.sourceAllows(input)
            }, policyAllows: { identity in
                guard SFSpeechRecognizer.authorizationStatus() == .authorized else { return false }
                return try await request.policyAllows(identity)
            })
        guard case .completed(let assembly, let approvals) = result else { throw LocalSpeechStopped() }
        return LocalSpeechDisplay(assembly: assembly, approvals: approvals)
    }
}

private struct LocalSpeechStopped: Error {}
