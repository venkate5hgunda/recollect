import Testing
@testable import RecollectCore

struct AmbientEnergySegmentationTests {
    @Test func keepsShortInterjectionsAndTrimsTrailingSilence() throws {
        var tracker = try #require(AmbientEnergySegmentation(framesPerWindow: 4, normalizedRMSThreshold: 0.05,
                                                             silenceWindows: 2, maximumWindows: 8))
        let quiet: [Int16] = [0, 0, 0, 0]
        let signal: [Int16] = [0, 9_000, -8_000, 0]
        #expect(try tracker.ingest(quiet, at: 0).isEmpty)
        #expect(try tracker.ingest(signal, at: 4).isEmpty)
        #expect(try tracker.ingest(quiet, at: 8).isEmpty)
        #expect(try tracker.ingest(quiet, at: 12) == [.init(frames: 4..<8, end: .silence)])
        #expect(tracker.finish() == nil)
    }

    @Test func closesAtGapsAndBoundsContinuousSignal() throws {
        var tracker = try #require(AmbientEnergySegmentation(framesPerWindow: 2, normalizedRMSThreshold: 0.05,
                                                             silenceWindows: 1, maximumWindows: 2))
        let signal: [Int16] = [Int16.min, Int16.max]
        #expect(try tracker.ingest(signal, at: 2).isEmpty)
        #expect(try tracker.ingest(signal, at: 10) == [.init(frames: 2..<4, end: .discontinuity)])
        #expect(throws: AmbientEnergySegmentation.Rejection.outOfOrder) { try tracker.ingest(signal, at: 10) }
        #expect(try tracker.ingest(signal, at: 12) == [.init(frames: 10..<14, end: .lengthLimit)])
        #expect(try tracker.ingest(signal, at: 14).isEmpty)
        #expect(tracker.finish() == .init(frames: 14..<16, end: .stopped))
    }
}
