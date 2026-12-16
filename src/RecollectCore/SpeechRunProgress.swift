import Foundation

/// Progress in the current explicit run, including completed chunks reused from earlier runs.
public struct SpeechRunProgress: Equatable, Sendable {
    public let completedChunks: Int64
    public let totalChunks: Int64
    /// Seconds at the observed processing rates, assuming all remaining audio needs recognition.
    /// Decoding before the run and final transcript validation are excluded.
    public let estimatedProcessingSeconds: ClosedRange<Int>?
}

struct SpeechRunTiming {
    private var observations = 0
    private var fastest = Double.infinity
    private var slowest = 0.0

    mutating func record(frames: Int64, elapsed: Duration) {
        let components = elapsed.components
        let seconds = Double(components.seconds) + Double(components.attoseconds) / 1e18
        guard seconds.isFinite, seconds > 0, frames > 0 else { return }
        let secondsPerFrame = seconds / Double(frames)
        fastest = min(fastest, secondsPerFrame)
        slowest = max(slowest, secondsPerFrame)
        observations += 1
    }

    func estimate(remainingFrames: Int64) -> ClosedRange<Int>? {
        guard observations >= 2, remainingFrames > 0 else { return nil }
        let lower = (Double(remainingFrames) * fastest).rounded(.down)
        let upper = (Double(remainingFrames) * slowest).rounded(.up)
        guard upper.isFinite, upper < Double(Int.max) else { return nil }
        return Int(lower)...Int(upper)
    }
}
