import Foundation

public enum SpeechSourceStopReason: Equatable, Sendable {
    case policyDenied
    case jobState(JobState)
    case unavailable
    case stale
}

public enum SpeechSourceRunResult: Sendable {
    /// The observed approvals match the assembled chunks at the final read. They may later be
    /// revoked, so consumers must pass them back to the store and enforce current policy.
    case completed(SpeechTranscriptAssembly, approvals: [ManualSpeechApproval])
    case stopped(index: Int64, reason: SpeechSourceStopReason)
}

/// An explicitly initiated sequential run over one verified PCM source. The caller must obtain
/// informed user confirmation for the source and locale before invoking this API, and supply
/// current scope, deletion, OS permission and resource policy. This API cannot prove consent,
/// does not provide a general background scheduler.
public enum SpeechSourceRun {
    /// Reopen a complete, already approved transcript without creating jobs, renewing approval,
    /// requesting a speech service, or dispatching inference. Callers must authorize this source
    /// and current disclosure policy. Missing, revoked or incomplete chunks fail closed.
    public static func reviewSaved(store: JobStore, library: RecordingLibrary, input: JobInput,
        localeIdentifier: String, context: SpeechJobContext, secondsPerChunk: Int = PCMChunkPlan.maximumSeconds,
        sourceAllows: @escaping @Sendable (JobInput) async throws -> Bool,
        policyAllows: @escaping @Sendable (JobIdentity) async throws -> Bool) async throws -> SpeechSourceRunResult {
        try Task.checkCancellation()
        guard try await sourceAllows(input) else { return .stopped(index: 0, reason: .policyDenied) }
        let snapshot = try await library.verifiedFileJobInput(input)
        return try await reviewSaved(store: store, library: library, snapshot: snapshot, localeIdentifier: localeIdentifier,
                                     context: context, secondsPerChunk: secondsPerChunk,
                                     sourceAllows: sourceAllows, policyAllows: policyAllows)
    }

    static func reviewSaved(store: JobStore, library: RecordingLibrary, snapshot: JobInputFileSnapshot,
        localeIdentifier: String, context: SpeechJobContext, secondsPerChunk: Int = PCMChunkPlan.maximumSeconds,
        sourceAllows: @escaping @Sendable (JobInput) async throws -> Bool,
        policyAllows: @escaping @Sendable (JobIdentity) async throws -> Bool) async throws -> SpeechSourceRunResult {
        let audio = try MonoPCM16(snapshot: snapshot)
        let plan = try SpeechJobPlan(verifiedAudio: audio, localeIdentifier: localeIdentifier,
                                     context: context, secondsPerChunk: secondsPerChunk)
        var approvals: [ManualSpeechApproval] = []
        var identities: [JobIdentity] = []
        for index in 0..<plan.count {
            try Task.checkCancellation()
            let identity = try plan.identity(at: index)
            guard try await library.isCurrentJobInput(snapshot), try await sourceAllows(snapshot.input),
                  try await policyAllows(identity) else { return .stopped(index: index, reason: .policyDenied) }
            guard let job = try await store.registeredJob(matching: identity), job.state == .completed,
                  let approval = try await store.currentLocalSpeechApproval(for: job.id),
                  approval.localeIdentifier == localeIdentifier else { return .stopped(index: index, reason: .unavailable) }
            approvals.append(approval)
            identities.append(identity)
        }
        let assembly = try await store.committedSpeechAssembly(approvals: approvals, verifiedAudio: audio)
        for (index, identity) in identities.enumerated() {
            try Task.checkCancellation()
            guard try await library.isCurrentJobInput(snapshot), try await sourceAllows(snapshot.input),
                  try await policyAllows(identity) else { return .stopped(index: Int64(index), reason: .policyDenied) }
        }
        guard try await store.savedSpeechApprovalsCurrent(approvals, chunks: assembly.chunks),
              try await library.isCurrentJobInput(snapshot), try await sourceAllows(snapshot.input) else {
            return .stopped(index: 0, reason: .unavailable)
        }
        return .completed(assembly, approvals: approvals)
    }

    /// Revalidate source identity and caller policy while processing. This still requires actual
    /// user confirmation and policy, and cannot prevent changes between checks or recall data.
    public static func runAfterUserConfirmation(store: JobStore, library: RecordingLibrary, input: JobInput,
        localeIdentifier: String, context: SpeechJobContext, secondsPerChunk: Int = PCMChunkPlan.maximumSeconds,
        leaseDuration: TimeInterval, sourceAllows: @escaping @Sendable (JobInput) async throws -> Bool,
        policyAllows: @escaping @Sendable (JobIdentity) async throws -> Bool) async throws -> SpeechSourceRunResult {
        try Task.checkCancellation()
        guard try await sourceAllows(input) else { return .stopped(index: 0, reason: .policyDenied) }
        try Task.checkCancellation()
        let snapshot = try await library.verifiedFileJobInput(input)
        return try await runWithRevalidatedInput(store: store, library: library, snapshot: snapshot,
            localeIdentifier: localeIdentifier, context: context, secondsPerChunk: secondsPerChunk,
            leaseDuration: leaseDuration, sourceAllows: sourceAllows, policyAllows: policyAllows,
            recognize: { audio, locale in try await AppleOnDeviceSpeech.recognize(audio, localeIdentifier: locale) })
    }

    static func runWithRevalidatedInput(store: JobStore, library: RecordingLibrary, snapshot: JobInputFileSnapshot,
        localeIdentifier: String, context: SpeechJobContext, secondsPerChunk: Int = PCMChunkPlan.maximumSeconds,
        leaseDuration: TimeInterval, sourceAllows: @escaping @Sendable (JobInput) async throws -> Bool,
        policyAllows: @escaping @Sendable (JobIdentity) async throws -> Bool,
        recognize: @escaping @Sendable (MonoPCM16Chunk, String) async throws -> SpeechChunkRecognition) async throws -> SpeechSourceRunResult {
        try Task.checkCancellation()
        let audio = try MonoPCM16(snapshot: snapshot)
        let result = try await runAfterUserConfirmation(store: store, verifiedAudio: audio, localeIdentifier: localeIdentifier,
            context: context, secondsPerChunk: secondsPerChunk, leaseDuration: leaseDuration, policyAllows: { identity in
                guard try await library.isCurrentJobInput(snapshot), try await sourceAllows(snapshot.input) else { return false }
                return try await policyAllows(identity)
            }, recognize: recognize)
        try Task.checkCancellation()
        if case .completed = result {
            guard try await library.isCurrentJobInput(snapshot), try await sourceAllows(snapshot.input) else {
                return .stopped(index: 0, reason: .policyDenied)
            }
        }
        return result
    }

    public static func runAfterUserConfirmation(store: JobStore, verifiedAudio: MonoPCM16,
        localeIdentifier: String, context: SpeechJobContext, secondsPerChunk: Int = PCMChunkPlan.maximumSeconds,
        leaseDuration: TimeInterval, policyAllows: @escaping @Sendable (JobIdentity) async throws -> Bool) async throws -> SpeechSourceRunResult {
        try await runAfterUserConfirmation(store: store, verifiedAudio: verifiedAudio, localeIdentifier: localeIdentifier,
            context: context, secondsPerChunk: secondsPerChunk, leaseDuration: leaseDuration, policyAllows: policyAllows,
            recognize: { audio, locale in try await AppleOnDeviceSpeech.recognize(audio, localeIdentifier: locale) })
    }

    static func runAfterUserConfirmation(store: JobStore, verifiedAudio: MonoPCM16,
        localeIdentifier: String, context: SpeechJobContext, secondsPerChunk: Int = PCMChunkPlan.maximumSeconds,
        leaseDuration: TimeInterval, policyAllows: @escaping @Sendable (JobIdentity) async throws -> Bool,
        recognize: @escaping @Sendable (MonoPCM16Chunk, String) async throws -> SpeechChunkRecognition) async throws -> SpeechSourceRunResult {
        try Task.checkCancellation()
        guard leaseDuration.isFinite, (1...3_600).contains(leaseDuration) else { throw JobStoreError.invalidLeaseDuration }
        let plan = try SpeechJobPlan(verifiedAudio: verifiedAudio, localeIdentifier: localeIdentifier,
                                     context: context, secondsPerChunk: secondsPerChunk)
        var approvals: [ManualSpeechApproval] = []
        for index in 0..<plan.count {
            try Task.checkCancellation()
            let identity = try plan.identity(at: index)
            guard try await policyAllows(identity) else { return .stopped(index: index, reason: .policyDenied) }
            try Task.checkCancellation()
            let job = try await plan.enqueue(at: index, in: store)
            guard job.state == .queued || job.state == .completed else {
                return .stopped(index: index, reason: .jobState(job.state))
            }
            guard let approval = try await store.approveLocalSpeech(job.id, expectedIdentity: identity,
                                                                     localeIdentifier: localeIdentifier) else {
                return .stopped(index: index, reason: .unavailable)
            }
            approvals.append(approval)
            if job.state == .completed { continue }
            let chunk = try plan.chunk(at: index)
            let outcome = try await SpeechChunkDispatch.run(store: store, approval: approval, expectedIdentity: identity,
                expectedRevision: job.checkpointRevision, chunk: chunk, leaseDuration: leaseDuration,
                policyAllows: { try await policyAllows(identity) }, recognize: recognize)
            switch outcome {
            case .completed: break
            case .pausedByPolicy: return .stopped(index: index, reason: .policyDenied)
            case .unavailable: return .stopped(index: index, reason: .unavailable)
            case .stale: return .stopped(index: index, reason: .stale)
            }
        }
        // Completed chunks may have been produced earlier; recheck every current policy before
        // reconstructing them. The store then rechecks all approvals in one read snapshot.
        for index in 0..<plan.count {
            try Task.checkCancellation()
            guard try await policyAllows(plan.identity(at: index)) else { return .stopped(index: index, reason: .policyDenied) }
        }
        try Task.checkCancellation()
        let transcript = try await store.committedSpeechAssembly(approvals: approvals, verifiedAudio: verifiedAudio)
        return .completed(transcript, approvals: approvals)
    }
}
