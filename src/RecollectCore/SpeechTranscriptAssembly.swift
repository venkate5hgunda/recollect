import Foundation

public enum SpeechTranscriptAssemblyError: Error, Equatable, Sendable {
    case invalidCoverage
    case inconsistentIdentity
    case tooLarge
}

/// Ordered, unreviewed chunks covering the caller-declared source frame range. The source
/// extent and each artifact must be obtained from currently authorized, verified storage.
/// This value does not attest recognition quality, source eligibility or human consent.
public struct SpeechTranscriptAssembly: Sendable {
    public static let maximumChunks = 4_096
    public static let maximumTextBytes = 8 * 1_048_576
    public static let maximumWords = 250_000

    public let chunks: [SpeechChunkArtifact]
    public let sampleRate: Int
    public let frameCount: Int64

    /// Requires exactly one non-overlapping chunk for every frame from zero to `frameCount`.
    /// Chunks may arrive out of order. All identity fields except the range must agree.
    public init(chunks: [SpeechChunkArtifact], frameCount: Int64) throws {
        guard !chunks.isEmpty, frameCount > 0 else { throw SpeechTranscriptAssemblyError.invalidCoverage }
        guard chunks.count <= Self.maximumChunks else { throw SpeechTranscriptAssemblyError.tooLarge }
        let ordered = chunks.sorted { $0.startFrame < $1.startFrame }
        let first = ordered[0]
        try first.validate()
        let identity = try first.identity.canonicalBytes(includeChunk: false)
        var nextFrame: Int64 = 0
        var textBytes = 0
        var words = 0
        var jobIDs = Set<UUID>()
        for chunk in ordered {
            try Task.checkCancellation()
            try chunk.validate()
            guard chunk.sampleRate == first.sampleRate,
                  try chunk.identity.canonicalBytes(includeChunk: false) == identity,
                  chunk.transcript.localeIdentifier == first.transcript.localeIdentifier else {
                throw SpeechTranscriptAssemblyError.inconsistentIdentity
            }
            guard chunk.startFrame == nextFrame, chunk.frameCount <= frameCount - nextFrame,
                  jobIDs.insert(chunk.jobID).inserted else { throw SpeechTranscriptAssemblyError.invalidCoverage }
            nextFrame += chunk.frameCount
            textBytes += chunk.transcript.text.utf8.count
            words += chunk.transcript.words.count
            guard textBytes <= Self.maximumTextBytes, words <= Self.maximumWords else {
                throw SpeechTranscriptAssemblyError.tooLarge
            }
        }
        guard nextFrame == frameCount else { throw SpeechTranscriptAssemblyError.invalidCoverage }
        self.chunks = ordered
        self.sampleRate = first.sampleRate
        self.frameCount = frameCount
    }

    /// Source-relative start for a chunk; word times in that chunk remain relative to it.
    public func sourceStartSeconds(forChunkAt index: Int) -> Double? {
        guard chunks.indices.contains(index) else { return nil }
        return Double(chunks[index].startFrame) / Double(sampleRate)
    }
}
