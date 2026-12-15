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
/// source eligibility, OS permission, resource coordination and retry decisions. Monitoring
/// requests cancellation when approval, policy or ownership changes; it cannot guarantee that
/// a recognizer has stopped immediately. Checks are point-in-time, not an authorization grant.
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
                    recognize: @escaping @Sendable (MonoPCM16Chunk, String) async throws -> SpeechChunkRecognition,
                    afterCommit: @escaping @Sendable () async -> Void = {}) async throws -> SpeechChunkDispatchResult {
        try Task.checkCancellation()
        try SpeechChunkArtifact.validateApprovalIdentity(expectedIdentity, localeIdentifier: approval.localeIdentifier)
        guard expectedRevision >= 0, let source = chunk.sourceInput, expectedIdentity.inputs == [source],
              expectedIdentity.chunk == chunk.identityReference else { throw SpeechChunkArtifactError.invalid }
        guard let lease = try await store.claimApprovedSpeech(approval, duration: leaseDuration,
                                                               expectedIdentity: expectedIdentity,
                                                               expectedRevision: expectedRevision) else { return .unavailable }
        do {
            let outcome: SpeechChunkAttemptResult = try await withThrowingTaskGroup(of: SpeechChunkAttemptResult.self) { group in
                group.addTask {
                    try await SpeechChunkAttempt.run(store: store, lease: lease, approval: approval,
                        expectedIdentity: expectedIdentity, expectedRevision: expectedRevision, chunk: chunk,
                        policyAllows: policyAllows, recognize: recognize, afterCommit: afterCommit)
                }
                group.addTask {
                    let interval = min(10.0, leaseDuration / 3.0)
                    while true {
                        try await Task.sleep(for: .seconds(interval))
                        try Task.checkCancellation()
                        guard try await policyAllows() else { return .policyDenied }
                        try Task.checkCancellation()
                        guard try await store.renewApprovedSpeech(lease, approval: approval, duration: leaseDuration,
                                                                  expectedIdentity: expectedIdentity,
                                                                  expectedRevision: expectedRevision) != nil else { return .stale }
                    }
                }
                defer { group.cancelAll() }
                guard let first = try await group.next() else { throw CancellationError() }
                // A monitor can observe the completed job just after its commit, before the
                // attempt task returns. Preserve a known successful commit in that race.
                if first != .completed {
                    group.cancelAll()
                    do {
                        while let remaining = try await group.next() {
                            if remaining == .completed { return SpeechChunkAttemptResult.completed }
                        }
                    } catch { /* Cancellation of the other task is expected. */ }
                }
                return first
            }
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
