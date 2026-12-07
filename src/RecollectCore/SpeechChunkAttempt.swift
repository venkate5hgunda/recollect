import Foundation

public enum SpeechChunkAttemptResult: Equatable, Sendable {
    case completed
    case policyDenied
    case stale
}

/// Runs one explicitly claimed local speech chunk. It does not claim, schedule, retry, release,
/// or renew leases. Callers own resource coordination, source deletion and policy checks, and
/// must handle errors or a denied/stale result. This is not wired to the application.
public enum SpeechChunkAttempt {
    public static func run(store: JobStore, lease: JobLease, approval: ManualSpeechApproval,
                           expectedIdentity: JobIdentity, expectedRevision: Int64, chunk: MonoPCM16Chunk,
                           policyAllows: @escaping @Sendable () async throws -> Bool) async throws -> SpeechChunkAttemptResult {
        try await run(store: store, lease: lease, approval: approval, expectedIdentity: expectedIdentity,
                      expectedRevision: expectedRevision, chunk: chunk, policyAllows: policyAllows,
                      recognize: { audio, locale in try await AppleOnDeviceSpeech.recognize(audio, localeIdentifier: locale) })
    }

    static func run(store: JobStore, lease: JobLease, approval: ManualSpeechApproval,
                    expectedIdentity: JobIdentity, expectedRevision: Int64, chunk: MonoPCM16Chunk,
                    policyAllows: @escaping @Sendable () async throws -> Bool,
                    recognize: @escaping @Sendable (MonoPCM16Chunk, String) async throws -> SpeechChunkRecognition,
                    afterCommit: @escaping @Sendable () async -> Void = {}) async throws -> SpeechChunkAttemptResult {
        try Task.checkCancellation()
        try SpeechChunkArtifact.validateApprovalIdentity(expectedIdentity, localeIdentifier: approval.localeIdentifier)
        guard lease.jobID == approval.jobID, expectedRevision >= 0,
              let source = chunk.sourceInput, expectedIdentity.inputs == [source],
              expectedIdentity.chunk == chunk.identityReference else { throw SpeechChunkArtifactError.invalid }
        guard try await store.isSpeechLeaseApproved(lease, approval: approval, expectedIdentity: expectedIdentity,
                                                     expectedRevision: expectedRevision) else { return .stale }
        guard try await policyAllows() else { return .policyDenied }
        try Task.checkCancellation()
        guard try await store.isSpeechLeaseApproved(lease, approval: approval, expectedIdentity: expectedIdentity,
                                                     expectedRevision: expectedRevision) else { return .stale }
        let recognition = try await recognize(chunk, approval.localeIdentifier)
        try Task.checkCancellation()
        guard try await policyAllows() else { return .policyDenied }
        try Task.checkCancellation()
        guard try await store.isSpeechLeaseApproved(lease, approval: approval, expectedIdentity: expectedIdentity,
                                                     expectedRevision: expectedRevision) else { return .stale }
        guard try await store.completeSpeechChunk(lease, approval: approval, expectedRevision: expectedRevision,
                                                   identity: expectedIdentity, recognition: recognition) else { return .stale }
        await afterCommit()
        return .completed
    }
}
