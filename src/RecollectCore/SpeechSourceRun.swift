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
    /// Only the returned chunks were verified and approved; other planned ranges are absent.
    case partial(PartialSpeechTranscript, approvals: [ManualSpeechApproval])
    case stopped(index: Int64, reason: SpeechSourceStopReason)
}

/// A point-in-time subset of one verified source's planned chunks. Missing chunks are not
/// evidence of silence. This does not attest recognition quality or current disclosure policy.
public struct PartialSpeechTranscript: Sendable {
    public let source: JobInput
    public let chunks: [SpeechChunkArtifact]
    public let totalChunks: Int
    public var missingChunks: Int { totalChunks - chunks.count }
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

    /// Reopen available approved chunks without starting recognition. An incomplete result is
    /// explicitly marked partial; no missing range is treated as silence or as a complete source.
    public static func reviewAvailable(store: JobStore, library: RecordingLibrary, input: JobInput,
        localeIdentifier: String, context: SpeechJobContext, secondsPerChunk: Int = PCMChunkPlan.maximumSeconds,
        sourceAllows: @escaping @Sendable (JobInput) async throws -> Bool,
        policyAllows: @escaping @Sendable (JobIdentity) async throws -> Bool) async throws -> SpeechSourceRunResult {
        try Task.checkCancellation()
        guard try await sourceAllows(input) else { return .stopped(index: 0, reason: .policyDenied) }
        let snapshot = try await library.verifiedFileJobInput(input)
        return try await reviewSaved(store: store, library: library, snapshot: snapshot, localeIdentifier: localeIdentifier,
                                     context: context, secondsPerChunk: secondsPerChunk, includePartial: true,
                                     sourceAllows: sourceAllows, policyAllows: policyAllows)
    }

    static func reviewSaved(store: JobStore, library: RecordingLibrary, snapshot: JobInputFileSnapshot,
        localeIdentifier: String, context: SpeechJobContext, secondsPerChunk: Int = PCMChunkPlan.maximumSeconds,
        includePartial: Bool = false,
        sourceAllows: @escaping @Sendable (JobInput) async throws -> Bool,
        policyAllows: @escaping @Sendable (JobIdentity) async throws -> Bool) async throws -> SpeechSourceRunResult {
        if snapshot.containsSingleCaptureAudioTrack || snapshot.isolatedAudioTracks != nil {
            guard try await library.isCurrentJobInput(snapshot), try await sourceAllows(snapshot.input) else {
                return .stopped(index: 0, reason: .policyDenied)
            }
        }
        let audio = try await MonoPCM16.speechInput(from: snapshot, role: context.capturedAudioRole)
        let plan = try SpeechJobPlan(verifiedAudio: audio, localeIdentifier: localeIdentifier,
                                     context: context, secondsPerChunk: secondsPerChunk)
        var approvals: [ManualSpeechApproval] = []
        var identities: [JobIdentity] = []
        var selectedIndices: [Int64] = []
        for index in 0..<plan.count {
            try Task.checkCancellation()
            let identity = try plan.identity(at: index)
            guard try await library.isCurrentJobInput(snapshot), try await sourceAllows(snapshot.input),
                  try await policyAllows(identity) else { return .stopped(index: index, reason: .policyDenied) }
            identities.append(identity)
            guard let job = try await store.registeredJob(matching: identity), job.state == .completed,
                  let approval = try await store.currentLocalSpeechApproval(for: job.id),
                  approval.localeIdentifier == localeIdentifier else {
                if includePartial { continue }
                return .stopped(index: index, reason: .unavailable)
            }
            approvals.append(approval)
            selectedIndices.append(index)
        }
        guard !approvals.isEmpty else { return .stopped(index: 0, reason: .unavailable) }
        let chunks: [SpeechChunkArtifact]
        let assembly: SpeechTranscriptAssembly?
        if Int64(approvals.count) == plan.count {
            let full = try await store.committedSpeechAssembly(approvals: approvals, verifiedAudio: audio)
            chunks = full.chunks
            assembly = full
        } else {
            var loaded: [SpeechChunkArtifact] = []
            var encodedBytes = 0, textBytes = 0, wordCount = 0
            for (approval, index) in zip(approvals, selectedIndices) {
                try Task.checkCancellation()
                let chunk = try await store.committedSpeechChunk(for: approval.jobID, approval: approval)
                let expected = try plan.chunk(at: index)
                guard chunk.identity == identities[Int(index)], chunk.sampleRate == expected.sampleRate,
                      chunk.startFrame == expected.startFrame, chunk.frameCount == expected.frameCount else {
                    throw JobStoreError.outputUnavailable
                }
                encodedBytes += try chunk.encoded().count
                textBytes += chunk.transcript.text.utf8.count
                wordCount += chunk.transcript.words.count
                guard encodedBytes <= 32 * 1_048_576, textBytes <= SpeechTranscriptAssembly.maximumTextBytes,
                      wordCount <= SpeechTranscriptAssembly.maximumWords else { throw SpeechTranscriptAssemblyError.tooLarge }
                loaded.append(chunk)
            }
            chunks = loaded
            assembly = nil
        }
        for (index, identity) in identities.enumerated() {
            try Task.checkCancellation()
            guard try await library.isCurrentJobInput(snapshot), try await sourceAllows(snapshot.input),
                  try await policyAllows(identity) else { return .stopped(index: Int64(index), reason: .policyDenied) }
        }
        guard try await store.savedSpeechApprovalsCurrent(approvals, chunks: chunks),
              try await library.isCurrentJobInput(snapshot), try await sourceAllows(snapshot.input) else {
            return .stopped(index: 0, reason: .unavailable)
        }
        if let assembly { return .completed(assembly, approvals: approvals) }
        return .partial(PartialSpeechTranscript(source: snapshot.input, chunks: chunks, totalChunks: Int(plan.count)), approvals: approvals)
    }

    /// Revalidate source identity and caller policy while processing. This still requires actual
    /// user confirmation and policy, and cannot prevent changes between checks or recall data.
    public static func runAfterUserConfirmation(store: JobStore, library: RecordingLibrary, input: JobInput,
        localeIdentifier: String, context: SpeechJobContext, secondsPerChunk: Int = PCMChunkPlan.maximumSeconds,
        leaseDuration: TimeInterval, onProgress: @escaping @Sendable (SpeechRunProgress) async -> Void = { _ in },
        sourceAllows: @escaping @Sendable (JobInput) async throws -> Bool,
        policyAllows: @escaping @Sendable (JobIdentity) async throws -> Bool) async throws -> SpeechSourceRunResult {
        try Task.checkCancellation()
        guard try await sourceAllows(input) else { return .stopped(index: 0, reason: .policyDenied) }
        try Task.checkCancellation()
        let snapshot = try await library.verifiedFileJobInput(input)
        return try await runWithRevalidatedInput(store: store, library: library, snapshot: snapshot,
            localeIdentifier: localeIdentifier, context: context, secondsPerChunk: secondsPerChunk,
            leaseDuration: leaseDuration, sourceAllows: sourceAllows, policyAllows: policyAllows, onProgress: onProgress,
            recognize: { audio, locale in try await AppleOnDeviceSpeech.recognize(audio, localeIdentifier: locale) })
    }

    static func runWithRevalidatedInput(store: JobStore, library: RecordingLibrary, snapshot: JobInputFileSnapshot,
        localeIdentifier: String, context: SpeechJobContext, secondsPerChunk: Int = PCMChunkPlan.maximumSeconds,
        leaseDuration: TimeInterval, sourceAllows: @escaping @Sendable (JobInput) async throws -> Bool,
        policyAllows: @escaping @Sendable (JobIdentity) async throws -> Bool,
        onProgress: @escaping @Sendable (SpeechRunProgress) async -> Void = { _ in },
        recognize: @escaping @Sendable (MonoPCM16Chunk, String) async throws -> SpeechChunkRecognition) async throws -> SpeechSourceRunResult {
        try Task.checkCancellation()
        if snapshot.containsSingleCaptureAudioTrack || snapshot.isolatedAudioTracks != nil {
            guard try await library.isCurrentJobInput(snapshot), try await sourceAllows(snapshot.input) else {
                return .stopped(index: 0, reason: .policyDenied)
            }
        }
        let audio = try await MonoPCM16.speechInput(from: snapshot, role: context.capturedAudioRole)
        let result = try await runAfterUserConfirmation(store: store, verifiedAudio: audio, localeIdentifier: localeIdentifier,
            context: context, secondsPerChunk: secondsPerChunk, leaseDuration: leaseDuration, policyAllows: { identity in
                guard try await library.isCurrentJobInput(snapshot), try await sourceAllows(snapshot.input) else { return false }
                return try await policyAllows(identity)
            }, onProgress: onProgress, recognize: recognize)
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
        onProgress: @escaping @Sendable (SpeechRunProgress) async -> Void = { _ in },
        recognize: @escaping @Sendable (MonoPCM16Chunk, String) async throws -> SpeechChunkRecognition) async throws -> SpeechSourceRunResult {
        try Task.checkCancellation()
        guard leaseDuration.isFinite, (1...3_600).contains(leaseDuration) else { throw JobStoreError.invalidLeaseDuration }
        let plan = try SpeechJobPlan(verifiedAudio: verifiedAudio, localeIdentifier: localeIdentifier,
                                     context: context, secondsPerChunk: secondsPerChunk)
        var approvals: [ManualSpeechApproval] = []
        var timing = SpeechRunTiming()
        await onProgress(SpeechRunProgress(completedChunks: 0, totalChunks: plan.count, estimatedProcessingSeconds: nil))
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
            let chunk = try plan.chunk(at: index)
            if job.state != .completed {
                let start = ContinuousClock.now
                let outcome = try await SpeechChunkDispatch.run(store: store, approval: approval, expectedIdentity: identity,
                    expectedRevision: job.checkpointRevision, chunk: chunk, leaseDuration: leaseDuration,
                    policyAllows: { try await policyAllows(identity) }, recognize: recognize)
                switch outcome {
                case .completed:
                    timing.record(frames: chunk.frameCount, elapsed: start.duration(to: .now))
                case .pausedByPolicy: return .stopped(index: index, reason: .policyDenied)
                case .unavailable: return .stopped(index: index, reason: .unavailable)
                case .stale: return .stopped(index: index, reason: .stale)
                }
            }
            try Task.checkCancellation()
            let remainingFrames = verifiedAudio.frameCount - chunk.startFrame - chunk.frameCount
            await onProgress(SpeechRunProgress(completedChunks: index + 1, totalChunks: plan.count,
                estimatedProcessingSeconds: timing.estimate(remainingFrames: remainingFrames)))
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
