import Foundation
@preconcurrency import Speech
import Testing
@testable import RecollectCore

struct AppleOnDeviceSpeechTests {
    @Test func onDeviceRequirementNeverFallsBack() throws {
        let request = AppleOnDeviceSpeech.makeOnDeviceRequest()
        #expect(request.requiresOnDeviceRecognition && !request.shouldReportPartialResults)
        try AppleOnDeviceSpeech.requireOnDevice(available: true, supported: true)
        for (available, supported) in [(false, false), (false, true), (true, false)] {
            #expect(throws: AppleOnDeviceSpeechError.onDeviceUnavailable) {
                try AppleOnDeviceSpeech.requireOnDevice(available: available, supported: supported)
            }
        }
    }

    @Test func finalCallbackMustFollowTheWholeFeedAndOnlyCompleteOnce() {
        let premature = SpeechFeedGate()
        if case .premature = premature.finalResult() {} else { Issue.record("Expected premature result") }
        #expect(premature.failure == .prematureResult && !premature.markFed() && !premature.fail())
        if case .ignored = premature.finalResult() {} else { Issue.record("Expected duplicate callback to be ignored") }
        let complete = SpeechFeedGate()
        #expect(complete.markFed())
        if case .accepted = complete.finalResult() {} else { Issue.record("Expected final result") }
        #expect(!complete.fail())
        let failed = SpeechFeedGate()
        #expect(failed.fail() && failed.failure == .recognizerFailed && !failed.markFed())
    }

    @Test func validatesBoundedTimestampedUnreviewedWords() throws {
        let words = [word("hello", start: 0.2, duration: 0.3, confidence: 0.8),
                     word("world", start: 0.7, duration: 0.2, confidence: 0.9)]
        let transcript = try AppleOnDeviceSpeech.validate(localeIdentifier: "en-US", text: "hello world", words: words, duration: 1)
        #expect(transcript.localeIdentifier == "en-US" && transcript.text == "hello world" && transcript.words == words)
        let invalid: [[LocalSpeechWord]] = [
            [], [word("", start: 0, duration: 0, confidence: 1)],
            [word("x", start: .nan, duration: 0, confidence: 1)],
            [word("x", start: 0, duration: -1, confidence: 1)],
            [word("x", start: 0, duration: 2, confidence: 1)],
            [word("x", start: 0, duration: 0, confidence: 1.1)],
            [word("x", start: 0.8, duration: 0, confidence: 1), word("y", start: 0.1, duration: 0, confidence: 1)]
        ]
        for words in invalid {
            #expect(throws: AppleOnDeviceSpeechError.invalidResult) {
                try AppleOnDeviceSpeech.validate(localeIdentifier: "en-US", text: "text", words: words, duration: 1)
            }
        }
        #expect(throws: AppleOnDeviceSpeechError.invalidResult) {
            try AppleOnDeviceSpeech.validate(localeIdentifier: "en-US", text: String(repeating: "x", count: 65_537), words: words, duration: 1)
        }
    }

    @Test func rejectsLongOrUnspecifiedInputsBeforeRequestingSpeechAccess() async throws {
        let short = try MonoPCM16(data: wave(frameCount: 1))
        await #expect(throws: AppleOnDeviceSpeechError.localeUnavailable) {
            try await AppleOnDeviceSpeech.recognize(short, localeIdentifier: "")
        }
        let long = try MonoPCM16(data: wave(frameCount: 8_000 * 30 + 1))
        await #expect(throws: AppleOnDeviceSpeechError.inputTooLong) {
            try await AppleOnDeviceSpeech.recognize(long, localeIdentifier: "en-US")
        }
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await AppleOnDeviceSpeech.recognize(short, localeIdentifier: "en-US")
        }
        await #expect(throws: CancellationError.self) { try await cancelled.value }
    }

    private func word(_ text: String, start: Double, duration: Double, confidence: Float) -> LocalSpeechWord {
        LocalSpeechWord(text: text, startSeconds: start, durationSeconds: duration, confidence: confidence)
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
        return data
    }
}
