import Foundation

public enum SpeechChunkDispatchResult: Equatable, Sendable {
    case completed
    case pausedByPolicy
    case unavailable
    case stale
}

public enum SpeechChunkDispatchError: Error, Equatable, Sendable {
    /// Cleanup could not reach the job store. The lease may remain until recovery.
    case cleanupFailed
}

/// Runs one user-selected job; it is not a scheduler or a source of policy. The caller owns
/// source eligibility, OS permission, resource coordination and retry decisions. A lease can
/// expire during inference; no heartbeat is supplied, and stale output is never committed.
public enum SpeechChunkDispatch {
    public static func run(store: JobStore, approval: ManualSpeechApproval, expectedIdentity: JobIdentity,
                           expectedRevision: Int64, chunk: MonoPCM16Chunk, leaseDuration: TimeInterval,
                           policyAllows: @escaping @Sendable () async throws -> Bool) async throws -> SpeechChunkDispatchResult {
        try await run(store: store, approval: approval, expectedIdentity: expectedIdentity, expectedRevision: expectedRevision,
                      chunk: chunk, leaseDuration: leaseDuration, policyAllows: policyAllows,
                      recognize: { audio, locale in try await AppleOnDeviceSpeech.recognize(audio, localeIdentifier: locale) })
    }

    static func run(store: JobStore, approval: ManualSpeechApproval, expectedIdentity: JobIdentity,
                    expectedRevision: Int64, chunk: MonoPCM16Chunk, leaseDuration: TimeInterval,
                    policyAllows: @escaping @Sendable () async throws -> Bool,
                    recognize: @escaping @Sendable (MonoPCM16Chunk, String) async throws -> SpeechChunkRecognition) async throws -> SpeechChunkDispatchResult {
        try Task.checkCancellation()
        try SpeechChunkArtifact.validateApprovalIdentity(expectedIdentity, localeIdentifier: approval.localeIdentifier)
        guard expectedRevision >= 0, let source = chunk.sourceInput, expectedIdentity.inputs == [source],
              expectedIdentity.chunk == chunk.identityReference else { throw SpeechChunkArtifactError.invalid }
        guard let lease = try await store.claimApprovedSpeech(approval, duration: leaseDuration,
                                                               expectedIdentity: expectedIdentity,
                                                               expectedRevision: expectedRevision) else { return .unavailable }
        do {
            let outcome = try await SpeechChunkAttempt.run(store: store, lease: lease, approval: approval,
                expectedIdentity: expectedIdentity, expectedRevision: expectedRevision, chunk: chunk,
                policyAllows: policyAllows, recognize: recognize)
            switch outcome {
            case .completed: return .completed
            case .policyDenied:
                return try await store.pauseOwned(lease, expectedRevision: expectedRevision) ? .pausedByPolicy : .stale
            case .stale:
                _ = try await store.pauseOwned(lease, expectedRevision: expectedRevision)
                return .stale
            }
        } catch {
            let original = error
            do { _ = try await store.pauseOwned(lease, expectedRevision: expectedRevision) }
            catch { throw SpeechChunkDispatchError.cleanupFailed }
            throw original
        }
    }
}
