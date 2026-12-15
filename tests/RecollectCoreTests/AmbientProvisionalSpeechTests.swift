import Foundation
import os
import Testing
@testable import RecollectCore

struct AmbientProvisionalSpeechTests {
    @Test func authorizationChangeWhileRecognizingPreventsProvisionalTextDelivery() async throws {
        let buffer = try makeBuffer()
        let grant = AmbientAudioBuffer.Grant(authorization: UUID(), scopeRevision: UUID())
        await buffer.setGrant(grant)
        let span = try await buffer.stage(wave, capturedAt: Date(), authorizedBy: grant)
        let worker = AmbientProvisionalSpeech(buffer: buffer) { pcm, locale in
            #expect(pcm.frameCount == 8 && locale == "en-US")
            await buffer.setGrant(nil)
            #expect(Task.isCancelled)
            return try AppleOnDeviceSpeech.validate(localeIdentifier: locale, text: "fixture", words: [.init(text: "fixture", startSeconds: 0, durationSeconds: 0, confidence: 1)],
                                                    duration: Double(pcm.frameCount) / Double(pcm.sampleRate))
        }
        await #expect(throws: AmbientAudioBuffer.Failure.authorizationChanged) {
            try await worker.transcriptForClassification(span, localeIdentifier: "en-US", authorizedBy: grant)
        }
        #expect(await buffer.retainedBytes == 0)
    }

    @Test(.timeLimit(.minutes(1))) func expiryCancelsRunningRecognitionAndDiscardsItsResult() async throws {
        let policy = try #require(AmbientAdmissionPolicy(maximumAge: 5, exclusionGrace: 1, maximumBufferBytes: 256))
        let now = OSAllocatedUnfairLock(initialState: ContinuousClock.now)
        let deadlines = AsyncStream<ContinuousClock.Instant>.makeStream()
        let advance = AsyncStream<Void>.makeStream()
        defer {
            deadlines.continuation.finish()
            advance.continuation.finish()
        }
        let buffer = AmbientAudioBuffer(policy: policy, monotonicNow: { now.withLock { $0 } }) { deadline in
            deadlines.continuation.yield(deadline)
            var signal = advance.stream.makeAsyncIterator()
            guard await signal.next() != nil else { throw CancellationError() }
            try Task.checkCancellation()
        }
        let grant = AmbientAudioBuffer.Grant(authorization: UUID(), scopeRevision: UUID())
        await buffer.setGrant(grant)
        let span = try await buffer.stage(wave, capturedAt: Date(), authorizedBy: grant)
        let cancellationObserved = OSAllocatedUnfairLock(initialState: false)
        let worker = AmbientProvisionalSpeech(buffer: buffer) { pcm, locale in
            var timer = deadlines.stream.makeAsyncIterator()
            let deadline = try #require(await timer.next())
            now.withLock { $0 = deadline }
            advance.continuation.yield(())
            do {
                try await Task.sleep(for: .seconds(30))
            } catch is CancellationError {
                #expect(Task.isCancelled)
                cancellationObserved.withLock { $0 = true }
            }
            // Even if an adapter returns a result after cancellation, expiry must fence it.
            return try AppleOnDeviceSpeech.validate(localeIdentifier: locale, text: "fixture", words: [.init(text: "fixture", startSeconds: 0, durationSeconds: 0, confidence: 1)],
                                                    duration: Double(pcm.frameCount) / Double(pcm.sampleRate))
        }
        #expect(try await worker.transcriptForClassification(span, localeIdentifier: "en-US", authorizedBy: grant) == nil)
        #expect(cancellationObserved.withLock { $0 })
        #expect(await buffer.retainedBytes == 0)
    }

    @Test func currentSpanCanReturnLocalTextWithoutStoringAJobOrPromotingTheSpan() async throws {
        let buffer = try makeBuffer()
        let grant = AmbientAudioBuffer.Grant(authorization: UUID(), scopeRevision: UUID())
        await buffer.setGrant(grant)
        let span = try await buffer.stage(wave, capturedAt: Date(), authorizedBy: grant)
        let worker = AmbientProvisionalSpeech(buffer: buffer) { pcm, locale in
            try AppleOnDeviceSpeech.validate(localeIdentifier: locale, text: "fixture", words: [.init(text: "fixture", startSeconds: 0, durationSeconds: 0, confidence: 1)],
                                             duration: Double(pcm.frameCount) / Double(pcm.sampleRate))
        }
        let result = try await worker.transcriptForClassification(span, localeIdentifier: "en-US", authorizedBy: grant)
        #expect(result?.text == "fixture")
        #expect(try await buffer.canClassify(span, authorizedBy: grant))
        #expect(try await worker.transcriptForClassification(UUID(), localeIdentifier: "en-US", authorizedBy: grant) == nil)
    }

    private func makeBuffer() throws -> AmbientAudioBuffer {
        let policy = try #require(AmbientAdmissionPolicy(maximumAge: 10, exclusionGrace: 1, maximumBufferBytes: 256))
        return AmbientAudioBuffer(policy: policy)
    }

    // Eight mono PCM16 frames at 8 kHz.
    private let wave = Data([
        82, 73, 70, 70, 52, 0, 0, 0, 87, 65, 86, 69,
        102, 109, 116, 32, 16, 0, 0, 0, 1, 0, 1, 0, 64, 31, 0, 0, 128, 62, 0, 0, 2, 0, 16, 0,
        100, 97, 116, 97, 16, 0, 0, 0, 1, 0, 2, 0, 3, 0, 4, 0, 5, 0, 6, 0, 7, 0, 8, 0
    ])
}
