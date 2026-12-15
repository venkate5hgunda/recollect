import Foundation

public enum SpeechJobPlanError: Error, Equatable, Sendable {
    case unverifiedSource
    case tooManyChunks
}

/// Non-secret references supplied by the caller. They record selected provenance; they are
/// not authenticated model versions, current policy decisions or permission to process.
public struct SpeechJobContext: Sendable {
    public typealias AudioRole = ScreenVideoOrigin.IsolatedAudioTrack.Role
    public let scopeID: String
    public let settingsRevision: String
    public let policyRevision: String
    public let authorizationRevision: String
    public let pipelineVersion: String
    public let runtimeID: String
    public let runtimeVersion: String
    public let modelID: String
    public let modelVersion: String
    public let capturedAudioRole: AudioRole?

    public init(scopeID: String, settingsRevision: String, policyRevision: String, authorizationRevision: String,
                pipelineVersion: String, runtimeID: String, runtimeVersion: String, modelID: String, modelVersion: String,
                capturedAudioRole: AudioRole? = nil) {
        self.scopeID = scopeID
        self.settingsRevision = settingsRevision
        self.policyRevision = policyRevision
        self.authorizationRevision = authorizationRevision
        switch capturedAudioRole {
        case nil: self.pipelineVersion = pipelineVersion
        case .system: self.pipelineVersion = pipelineVersion + ".system-audio"
        case .application: self.pipelineVersion = pipelineVersion + ".application-audio"
        case .microphone: self.pipelineVersion = pipelineVersion + ".microphone"
        }
        self.runtimeID = runtimeID
        self.runtimeVersion = runtimeVersion
        self.modelID = modelID
        self.modelVersion = modelVersion
        self.capturedAudioRole = capturedAudioRole
    }
}

/// A deterministic plan for one verified PCM source. It retains the snapshot; callers must
/// release it promptly and recheck current source eligibility and policy before use.
public struct SpeechJobPlan: Sendable {
    public let source: JobInput
    public let localeIdentifier: String
    public let count: Int64
    private let chunks: PCMChunkPlan
    private let context: SpeechJobContext
    private let configuration: String

    public init(verifiedAudio: MonoPCM16, localeIdentifier: String, context: SpeechJobContext,
                secondsPerChunk: Int = PCMChunkPlan.maximumSeconds) throws {
        try Task.checkCancellation()
        guard let source = verifiedAudio.sourceInput, verifiedAudio.capturedAudioRole == context.capturedAudioRole else {
            throw SpeechJobPlanError.unverifiedSource
        }
        let chunks = try PCMChunkPlan(audio: verifiedAudio, secondsPerChunk: secondsPerChunk)
        guard chunks.count <= Int64(SpeechTranscriptAssembly.maximumChunks) else { throw SpeechJobPlanError.tooManyChunks }
        self.source = source
        self.localeIdentifier = localeIdentifier
        self.count = chunks.count
        self.chunks = chunks
        self.context = context
        self.configuration = try SpeechChunkArtifact.configurationSHA256(localeIdentifier: localeIdentifier)
        // Validate every caller-provided reference before exposing a plan.
        _ = try identity(at: 0).fingerprint()
    }

    public func chunk(at index: Int64) throws -> MonoPCM16Chunk {
        try chunks.chunk(at: index)
    }

    public func identity(at index: Int64) throws -> JobIdentity {
        let chunk = try chunks.chunk(at: index)
        return JobIdentity(inputs: [source], stage: SpeechChunkArtifact.stage, chunk: chunk.identityReference,
            scopeID: context.scopeID, settingsRevision: context.settingsRevision, policyRevision: context.policyRevision,
            authorizationRevision: context.authorizationRevision, providerID: SpeechChunkArtifact.provider,
            accountReference: "local", tenantReference: "local", pipelineVersion: context.pipelineVersion,
            configurationSHA256: configuration, runtimeID: context.runtimeID, runtimeVersion: context.runtimeVersion,
            modelID: context.modelID, modelVersion: context.modelVersion, promptID: "none", promptVersion: "none",
            outputSchemaID: SpeechChunkArtifact.schemaID, outputSchemaVersion: SpeechChunkArtifact.schemaVersion)
    }

    /// Register one chunk at a time. Repeating an index returns the same job; interruption may
    /// leave earlier jobs registered. Registration does not approve, claim or run any job.
    public func enqueue(at index: Int64, in store: JobStore) async throws -> RegisteredJob {
        try Task.checkCancellation()
        return try await store.enqueue(identity(at: index))
    }
}
