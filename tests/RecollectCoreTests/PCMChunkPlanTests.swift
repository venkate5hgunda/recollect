import Foundation
import Testing
@testable import RecollectCore

struct PCMChunkPlanTests {
    @Test func estimateUsesTwoMeasuredChunksAndScalesByRemainingAudioFrames() {
        var timing = SpeechRunTiming()
        timing.record(frames: 16_000, elapsed: .zero)
        timing.record(frames: 16_000, elapsed: .seconds(2))
        #expect(timing.estimate(remainingFrames: 24_000) == nil)
        timing.record(frames: 8_000, elapsed: .seconds(2))
        #expect(timing.estimate(remainingFrames: 24_000) == 3...6)
        #expect(timing.estimate(remainingFrames: 0) == nil)
    }

    @Test func partitionsEveryFrameWithStableReferencesAndOffsets() throws {
        let audio = try MonoPCM16(data: wave(frameCount: 16_003))
        let plan = try PCMChunkPlan(audio: audio, secondsPerChunk: 1)
        #expect(plan.count == 3)
        let first = try plan.chunk(at: 0), second = try plan.chunk(at: 1), last = try plan.chunk(at: 2)
        #expect(first.startFrame == 0 && first.frameCount == 8_000 && first.startSeconds == 0)
        #expect(second.startFrame == 8_000 && second.frameCount == 8_000 && second.startSeconds == 1)
        #expect(last.startFrame == 16_000 && last.frameCount == 3 && last.startSeconds == 2)
        #expect(first.frameCount + second.frameCount + last.frameCount == audio.frameCount)
        #expect(first.identityReference == "pcm16-v1-8000-0-8000")
        #expect(second.identityReference == "pcm16-v1-8000-8000-8000")
        #expect(try plan.chunk(at: 1).identityReference == second.identityReference)
        #expect(try first.readFrames(start: 7_999, count: 1) == [-1])
        #expect(try second.readFrames(start: 0, count: 1) == [Float(32_767) / 32_768])
        #expect(try last.readFrames(start: 2, count: 1) == [Float(1) / 32_768])
        #expect(try last.readFrames(start: 3, count: 0).isEmpty)
        #expect(throws: MonoPCM16Error.invalidRange) { try first.readFrames(start: 7_999, count: 2) }
        #expect(throws: MonoPCM16Error.invalidRange) { try plan.chunk(at: -1) }
        #expect(throws: MonoPCM16Error.invalidRange) { try plan.chunk(at: 3) }
        #expect(throws: MonoPCM16Error.invalidRange) { try PCMChunkPlan(audio: audio, secondsPerChunk: 0) }
        #expect(throws: MonoPCM16Error.invalidRange) { try PCMChunkPlan(audio: audio, secondsPerChunk: 31) }
    }

    @Test func speechAdapterAcceptsAChunkWithoutAcceptingTheWholeLongSource() async throws {
        let audio = try MonoPCM16(data: wave(frameCount: 8_000 * 30 + 1))
        let plan = try PCMChunkPlan(audio: audio)
        #expect(plan.count == 2)
        await #expect(throws: AppleOnDeviceSpeechError.inputTooLong) {
            try await AppleOnDeviceSpeech.recognize(audio, localeIdentifier: "en-US")
        }
        let chunk = try plan.chunk(at: 0)
        await #expect(throws: AppleOnDeviceSpeechError.localeUnavailable) {
            try await AppleOnDeviceSpeech.recognize(chunk, localeIdentifier: "")
        }
    }

    private func wave(frameCount: Int) -> Data {
        func le16(_ n: UInt16) -> [UInt8] { [UInt8(truncatingIfNeeded: n), UInt8(truncatingIfNeeded: n >> 8)] }
        func le32(_ n: UInt32) -> [UInt8] { le16(UInt16(truncatingIfNeeded: n)) + le16(UInt16(truncatingIfNeeded: n >> 16)) }
        let size = UInt32(frameCount * 2)
        var data = Data("RIFF".utf8)
        data.append(contentsOf: le32(size + 36))
        data.append(contentsOf: Data("WAVEfmt ".utf8))
        data.append(contentsOf: le32(16) + le16(1) + le16(1))
        data.append(contentsOf: le32(8_000) + le32(16_000))
        data.append(contentsOf: le16(2) + le16(16))
        data.append(contentsOf: Data("data".utf8))
        data.append(contentsOf: le32(size))
        data.append(Data(repeating: 0, count: Int(size)))
        if frameCount > 7_999 { data[44 + 7_999 * 2 + 1] = 128 }
        if frameCount > 8_000 { data[44 + 8_000 * 2] = 255; data[44 + 8_000 * 2 + 1] = 127 }
        if frameCount > 16_002 { data[44 + 16_002 * 2] = 1 }
        return data
    }
}
