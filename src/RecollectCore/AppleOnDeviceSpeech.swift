import AVFoundation
import Foundation
@preconcurrency import Speech

public enum AppleOnDeviceSpeechError: Error, Equatable, Sendable {
    case authorizationRequired
    case localeUnavailable
    case onDeviceUnavailable
    case inputTooLong
    case recognizerFailed
    case prematureResult
    case invalidResult
    case timedOut
}

public struct LocalSpeechWord: Codable, Equatable, Sendable {
    public let text: String
    public let startSeconds: Double
    public let durationSeconds: Double
    public let confidence: Float
}

/// Unreviewed recognition for one source chunk. Times are relative to that chunk; no speaker
/// identity, source synchronization or semantic correctness is implied.
public struct LocalSpeechTranscript: Codable, Equatable, Sendable {
    public let localeIdentifier: String
    public let text: String
    public let words: [LocalSpeechWord]
}

/// A candidate recognition result tied to the source range passed to the recognizer. The
/// association is made in-process and is not a cryptographic attestation of model behavior.
public struct SpeechChunkRecognition: Sendable {
    public let sourceInput: JobInput?
    public let sampleRate: Int
    public let startFrame: Int64
    public let frameCount: Int64
    public let transcript: LocalSpeechTranscript

    init(chunk: MonoPCM16Chunk, transcript: LocalSpeechTranscript) {
        sourceInput = chunk.sourceInput
        sampleRate = chunk.sampleRate
        startFrame = chunk.startFrame
        frameCount = chunk.frameCount
        self.transcript = transcript
    }
}

/// Candidate local ASR adapter. It never requests authorization and never intentionally falls
/// back to a network recognizer. The caller must separately authorize the source and scope,
/// control concurrency and capture resources, and retain provenance for the resulting text.
public enum AppleOnDeviceSpeech {
    public static let maximumSeconds = PCMChunkPlan.maximumSeconds

    public static func recognize(_ audio: MonoPCM16, localeIdentifier: String) async throws -> LocalSpeechTranscript {
        try Task.checkCancellation()
        let plan = try PCMChunkPlan(audio: audio)
        guard plan.count == 1 else { throw AppleOnDeviceSpeechError.inputTooLong }
        let recognition = try await recognize(plan.chunk(at: 0), localeIdentifier: localeIdentifier)
        return recognition.transcript
    }

    public static func recognize(_ audio: MonoPCM16Chunk, localeIdentifier: String) async throws -> SpeechChunkRecognition {
        try Task.checkCancellation()
        guard audio.frameCount > 0, audio.frameCount <= Int64(audio.sampleRate) * Int64(maximumSeconds) else {
            throw AppleOnDeviceSpeechError.inputTooLong
        }
        guard !localeIdentifier.isEmpty, localeIdentifier.utf8.count <= 64,
              localeIdentifier.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw AppleOnDeviceSpeechError.localeUnavailable
        }
        guard SFSpeechRecognizer.authorizationStatus() == .authorized else {
            throw AppleOnDeviceSpeechError.authorizationRequired
        }
        let locale = Locale(identifier: localeIdentifier)
        guard SFSpeechRecognizer.supportedLocales().contains(locale), let recognizer = SFSpeechRecognizer(locale: locale) else {
            throw AppleOnDeviceSpeechError.localeUnavailable
        }
        try requireOnDevice(available: recognizer.isAvailable, supported: recognizer.supportsOnDeviceRecognition)
        guard let format = AVAudioFormat(standardFormatWithSampleRate: Double(audio.sampleRate), channels: 1) else {
            throw AppleOnDeviceSpeechError.recognizerFailed
        }
        let request = makeOnDeviceRequest()
        let events = AsyncThrowingStream<LocalSpeechTranscript, Error>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let gate = SpeechFeedGate()
        let duration = Double(audio.frameCount) / Double(audio.sampleRate)
        let task = recognizer.recognitionTask(with: request) { result, error in
            if error != nil {
                if gate.fail() { events.continuation.finish(throwing: AppleOnDeviceSpeechError.recognizerFailed) }
                return
            }
            guard let result, result.isFinal else { return }
            switch gate.finalResult() {
            case .ignored: return
            case .premature: events.continuation.finish(throwing: AppleOnDeviceSpeechError.prematureResult)
            case .accepted:
                do {
                    let transcript = try validated(result: result, localeIdentifier: localeIdentifier, duration: duration)
                    events.continuation.yield(transcript)
                    events.continuation.finish()
                } catch { events.continuation.finish(throwing: error) }
            }
        }
        defer { task.cancel(); events.continuation.finish() }
        var cursor: Int64 = 0
        while cursor < audio.frameCount {
            try Task.checkCancellation()
            if let failure = gate.failure { throw failure }
            let count = Int(min(Int64(MonoPCM16.maximumFramesPerRead), audio.frameCount - cursor))
            let samples = try audio.readFrames(start: cursor, count: count)
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)),
                  let destination = buffer.floatChannelData?[0] else { throw AppleOnDeviceSpeechError.recognizerFailed }
            buffer.frameLength = AVAudioFrameCount(count)
            samples.withUnsafeBufferPointer { source in
                if let base = source.baseAddress { destination.update(from: base, count: count) }
            }
            request.append(buffer)
            cursor += Int64(count)
        }
        try Task.checkCancellation()
        guard gate.markFed() else { throw gate.failure ?? AppleOnDeviceSpeechError.recognizerFailed }
        request.endAudio()
        do {
            let result = try await withThrowingTaskGroup(of: LocalSpeechTranscript.self) { group in
                group.addTask {
                    var iterator = events.stream.makeAsyncIterator()
                    guard let result = try await iterator.next() else { throw AppleOnDeviceSpeechError.recognizerFailed }
                    return result
                }
                group.addTask {
                    try await Task.sleep(for: .seconds(60))
                    throw AppleOnDeviceSpeechError.timedOut
                }
                defer { group.cancelAll() }
                guard let result = try await group.next() else { throw AppleOnDeviceSpeechError.recognizerFailed }
                return result
            }
            try Task.checkCancellation()
            return SpeechChunkRecognition(chunk: audio, transcript: result)
        } catch {
            try Task.checkCancellation()
            throw error
        }
    }

    static func requireOnDevice(available: Bool, supported: Bool) throws {
        guard available, supported else { throw AppleOnDeviceSpeechError.onDeviceUnavailable }
    }

    static func makeOnDeviceRequest() -> SFSpeechAudioBufferRecognitionRequest {
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = false
        return request
    }

    private static func validated(result: SFSpeechRecognitionResult, localeIdentifier: String,
                                  duration: Double) throws -> LocalSpeechTranscript {
        let transcription = result.bestTranscription
        guard transcription.segments.count <= 4_096 else { throw AppleOnDeviceSpeechError.invalidResult }
        let words = transcription.segments.map {
            LocalSpeechWord(text: $0.substring, startSeconds: $0.timestamp,
                            durationSeconds: $0.duration, confidence: $0.confidence)
        }
        return try validate(localeIdentifier: localeIdentifier, text: transcription.formattedString,
                            words: words, duration: duration)
    }

    static func validate(localeIdentifier: String, text: String, words: [LocalSpeechWord],
                         duration: Double) throws -> LocalSpeechTranscript {
        guard duration.isFinite, duration > 0, !text.isEmpty, text.utf8.count <= 65_536,
              !words.isEmpty, words.count <= 4_096 else { throw AppleOnDeviceSpeechError.invalidResult }
        var previous: Double = 0
        for word in words {
            guard !word.text.isEmpty, word.text.utf8.count <= 4_096,
                  word.startSeconds.isFinite, word.durationSeconds.isFinite,
                  word.startSeconds >= previous, word.durationSeconds >= 0,
                  word.startSeconds + word.durationSeconds <= duration + 0.5,
                  word.confidence.isFinite, (0...1).contains(word.confidence) else {
                throw AppleOnDeviceSpeechError.invalidResult
            }
            previous = word.startSeconds
        }
        return LocalSpeechTranscript(localeIdentifier: localeIdentifier, text: text, words: words)
    }
}

/// The framework may invoke callbacks on another thread or before feeding finishes.
final class SpeechFeedGate: @unchecked Sendable {
    enum Final { case accepted, premature, ignored }
    private let lock = NSLock()
    private var fed = false
    private var finished = false
    private var storedFailure: AppleOnDeviceSpeechError?
    var failure: AppleOnDeviceSpeechError? { lock.withLock { storedFailure } }
    func markFed() -> Bool { lock.withLock { if finished { return false }; fed = true; return true } }
    func fail() -> Bool { lock.withLock { if finished { return false }; finished = true; storedFailure = .recognizerFailed; return true } }
    func finalResult() -> Final {
        lock.withLock {
            if finished { return .ignored }
            finished = true
            if !fed { storedFailure = .prematureResult }
            return fed ? .accepted : .premature
        }
    }
}
