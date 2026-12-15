import Foundation

/// A low-cost gate for provisional ambient audio. Energy is only a signal to consider a
/// span for transcription. It cannot distinguish speech from noise or determine eligibility.
struct AmbientEnergySegmentation: Sendable {
    enum Rejection: Error, Equatable {
        case invalidWindow, outOfOrder
    }

    struct Span: Equatable, Sendable {
        enum End: Equatable, Sendable { case silence, lengthLimit, discontinuity, stopped }

        let frames: Range<Int64>
        let end: End
    }

    let framesPerWindow: Int
    private let powerThreshold: Double
    private let silenceFrames: Int64
    private let maximumSpanFrames: Int64
    private var expectedStart: Int64?
    private var active: Range<Int64>?

    init?(framesPerWindow: Int, normalizedRMSThreshold: Double, silenceWindows: Int64, maximumWindows: Int64) {
        guard (1...MonoPCM16.maximumFramesPerRead).contains(framesPerWindow),
              normalizedRMSThreshold.isFinite, normalizedRMSThreshold > 0, normalizedRMSThreshold <= 1,
              silenceWindows > 0, maximumWindows >= silenceWindows else { return nil }
        let (maximum, overflow) = Int64(framesPerWindow).multipliedReportingOverflow(by: maximumWindows)
        guard !overflow else { return nil }
        self.framesPerWindow = framesPerWindow
        powerThreshold = normalizedRMSThreshold * normalizedRMSThreshold
        silenceFrames = silenceWindows * Int64(framesPerWindow)
        maximumSpanFrames = maximum
    }

    /// Input windows are contiguous mono PCM on the original sample clock. A missing
    /// window closes the span so later samples cannot imply continuous coverage.
    mutating func ingest(_ monoPCM: [Int16], at startFrame: Int64) throws -> [Span] {
        guard monoPCM.count == framesPerWindow, (0...(Int64.max - Int64(framesPerWindow))).contains(startFrame) else {
            throw Rejection.invalidWindow
        }
        if let expectedStart, startFrame < expectedStart { throw Rejection.outOfOrder }
        var closed: [Span] = []
        if let expectedStart, startFrame > expectedStart, let span = close(.discontinuity) {
            closed.append(span)
        }
        let endFrame = startFrame + Int64(framesPerWindow)
        expectedStart = endFrame

        let normalizedPower = monoPCM.reduce(0.0) { total, sample in
            let normalized = Double(sample) / 32_768
            return total + normalized * normalized
        } / Double(framesPerWindow)
        if normalizedPower >= powerThreshold {
            active = (active?.lowerBound ?? startFrame)..<endFrame
        }
        if let active {
            if endFrame - active.upperBound >= silenceFrames, let span = close(.silence) {
                closed.append(span)
            } else if endFrame - active.lowerBound >= maximumSpanFrames, let span = close(.lengthLimit) {
                closed.append(span)
            }
        }
        return closed
    }

    mutating func finish() -> Span? {
        expectedStart = nil
        return close(.stopped)
    }

    private mutating func close(_ reason: Span.End) -> Span? {
        guard let active else { return nil }
        self.active = nil
        return Span(frames: active, end: reason)
    }
}
