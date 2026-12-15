import Foundation
import Testing
@testable import RecollectCore

// Expiry depends on actor scheduling under parallel load; the window below is a
// stability bound, not a performance target.
@Suite(.serialized)
struct AmbientAudioBufferTests {
    @Test func delayedStagingCannotRestartTheRetentionWindow() async throws {
        let policy = try #require(AmbientAdmissionPolicy(maximumAge: 10, exclusionGrace: 1, maximumBufferBytes: 256))
        let buffer = AmbientAudioBuffer(policy: policy)
        let grant = AmbientAudioBuffer.Grant(authorization: UUID(), scopeRevision: UUID())
        await buffer.setGrant(grant)
        let samples = Data([1, 2, 3])
        let now = Date()
        for timestamp in [now.addingTimeInterval(-60), now.addingTimeInterval(60)] {
            await #expect(throws: AmbientAudioBuffer.Failure.outsideRetentionWindow) {
                try await buffer.stage(samples, capturedAt: timestamp, authorizedBy: grant)
            }
        }
        #expect(await buffer.retainedBytes == 0)
        let span = try await buffer.stage(samples, capturedAt: now, authorizedBy: grant)
        #expect(try await buffer.audioForClassification(span, authorizedBy: grant) == samples)
    }

    @Test func bufferCountsEncryptedBytesAndClearsOnAnAuthorizationChange() async throws {
        let policy = try #require(AmbientAdmissionPolicy(maximumAge: 10, exclusionGrace: 1, maximumBufferBytes: 64))
        let buffer = AmbientAudioBuffer(policy: policy)
        let grant = AmbientAudioBuffer.Grant(authorization: UUID(), scopeRevision: UUID())
        let samples = Data(repeating: 71, count: 20)
        await #expect(throws: AmbientAudioBuffer.Failure.authorizationChanged) {
            try await buffer.stage(samples, capturedAt: Date(), authorizedBy: grant)
        }
        await buffer.setGrant(grant)
        let span = try await buffer.stage(samples, capturedAt: Date(), authorizedBy: grant)
        #expect(try await buffer.audioForClassification(span, authorizedBy: grant) == samples)
        #expect(await buffer.retainedBytes > UInt64(samples.count))
        await #expect(throws: AmbientAudioBuffer.Failure.bufferFull) {
            try await buffer.stage(samples, capturedAt: Date(), authorizedBy: grant)
        }

        let changed = AmbientAudioBuffer.Grant(authorization: grant.authorization, scopeRevision: UUID())
        await buffer.setGrant(changed)
        #expect(await buffer.retainedBytes == 0)
        #expect(try await buffer.audioForClassification(span, authorizedBy: changed) == nil)
        await #expect(throws: AmbientAudioBuffer.Failure.authorizationChanged) {
            try await buffer.audioForClassification(span, authorizedBy: grant)
        }
    }

    @Test func excludedSpanExpiresWhileTheClassifierIsIdle() async throws {
        let policy = try #require(AmbientAdmissionPolicy(maximumAge: 10, exclusionGrace: 0.5, maximumBufferBytes: 256))
        let buffer = AmbientAudioBuffer(policy: policy)
        let grant = AmbientAudioBuffer.Grant(authorization: UUID(), scopeRevision: UUID())
        await buffer.setGrant(grant)
        let span = try await buffer.stage(Data([1, 2, 3]), capturedAt: Date(), authorizedBy: grant)
        let assessment = AmbientClassification(eligibility: .outOfScope, scopeRevision: grant.scopeRevision,
                                               assessedAt: Date(), reviewed: false)
        let decision = try await buffer.assess(span, classification: assessment, authorizedBy: grant)
        guard case .exclude = decision else {
            Issue.record("Expected temporary exclusion before the deadline")
            return
        }
        let waitUntil = ContinuousClock.now + .seconds(15)
        while await buffer.retainedBytes > 0, ContinuousClock.now < waitUntil {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(await buffer.retainedBytes == 0)
    }
}
