import Foundation

/// A deterministic frame partition of one source. It does not infer speech boundaries,
/// insert overlap or account for gaps between separately captured source segments.
public struct PCMChunkPlan: Sendable {
    public static let maximumSeconds = 30
    public let count: Int64
    private let audio: MonoPCM16
    private let framesPerChunk: Int64

    public init(audio: MonoPCM16, secondsPerChunk: Int = PCMChunkPlan.maximumSeconds) throws {
        guard (1...Self.maximumSeconds).contains(secondsPerChunk), audio.frameCount > 0 else {
            throw MonoPCM16Error.invalidRange
        }
        self.audio = audio
        framesPerChunk = Int64(audio.sampleRate) * Int64(secondsPerChunk)
        count = (audio.frameCount - 1) / framesPerChunk + 1
    }

    public func chunk(at index: Int64) throws -> MonoPCM16Chunk {
        guard index >= 0, index < count else { throw MonoPCM16Error.invalidRange }
        let start = index * framesPerChunk
        return MonoPCM16Chunk(audio: audio, startFrame: start,
                              frameCount: min(framesPerChunk, audio.frameCount - start))
    }
}

/// A view of source frames. Holding it retains the underlying snapshot; no audio is copied
/// until a bounded read. The caller must preserve source identity and recheck current policy.
public struct MonoPCM16Chunk: Sendable {
    private let audio: MonoPCM16
    public let startFrame: Int64
    public let frameCount: Int64
    public var sampleRate: Int { audio.sampleRate }
    public var sourceInput: JobInput? { audio.sourceInput }
    public var startSeconds: Double { Double(startFrame) / Double(sampleRate) }
    public var durationSeconds: Double { Double(frameCount) / Double(sampleRate) }
    /// Stable for the same source sample rate and frame range; source and model identity
    /// must also be included in the job identity.
    public var identityReference: String { "pcm16-v1-\(sampleRate)-\(startFrame)-\(frameCount)" }

    fileprivate init(audio: MonoPCM16, startFrame: Int64, frameCount: Int64) {
        self.audio = audio
        self.startFrame = startFrame
        self.frameCount = frameCount
    }

    public func readFrames(start: Int64, count: Int) throws -> [Float] {
        try Task.checkCancellation()
        guard start >= 0, count >= 0, count <= MonoPCM16.maximumFramesPerRead,
              start <= frameCount, Int64(count) <= frameCount - start else { throw MonoPCM16Error.invalidRange }
        return try audio.readFrames(start: startFrame + start, count: count)
    }
}
