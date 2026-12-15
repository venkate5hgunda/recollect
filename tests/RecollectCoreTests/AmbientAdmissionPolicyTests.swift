import Foundation
import Testing
@testable import RecollectCore

struct AmbientAdmissionPolicyTests {
    private let captured = Date(timeIntervalSince1970: 10_000)
    private let authorization = UUID()
    private let scope = UUID()

    @Test func unclassifiedAudioExpiresWithoutInferenceAndBufferCapacityNeverWraps() throws {
        let policy = try #require(AmbientAdmissionPolicy(maximumAge: 100, exclusionGrace: 10, maximumBufferBytes: 100))
        func evaluate(at elapsed: Double) -> AmbientAdmissionDecision {
            policy.evaluate(capturedAt: captured, at: captured.addingTimeInterval(elapsed),
                captureAuthorization: authorization, currentAuthorization: authorization, scopeRevision: scope, classification: nil)
        }

        #expect(evaluate(at: 5) == .awaitClassification(until: captured.addingTimeInterval(100)))
        #expect(evaluate(at: 100) == .discard)
        #expect(policy.canBuffer(1, whileHolding: 99))
        #expect(!policy.canBuffer(2, whileHolding: 99))
        #expect(!policy.canBuffer(UInt64.max, whileHolding: 1))
        #expect(!policy.canBuffer(1, whileHolding: UInt64.max))
        #expect(AmbientAdmissionPolicy(maximumAge: .infinity, exclusionGrace: 10, maximumBufferBytes: 100) == nil)
    }

    @Test func classificationsCannotOutliveCaptureAuthorizationOrTheScopeTheyUsed() throws {
        let policy = try #require(AmbientAdmissionPolicy(maximumAge: 100, exclusionGrace: 10, maximumBufferBytes: 100))
        let later = captured.addingTimeInterval(10)
        let eligible = AmbientClassification(eligibility: .eligible, scopeRevision: scope, assessedAt: later, reviewed: false)
        #expect(policy.evaluate(capturedAt: captured, at: later, captureAuthorization: authorization,
            currentAuthorization: authorization, scopeRevision: scope, classification: eligible) == .admit)
        #expect(policy.evaluate(capturedAt: captured, at: later, captureAuthorization: authorization,
            currentAuthorization: nil, scopeRevision: scope, classification: eligible) == .discard)
        #expect(policy.evaluate(capturedAt: captured, at: later, captureAuthorization: authorization,
            currentAuthorization: authorization, scopeRevision: UUID(), classification: eligible) == .review(until: captured.addingTimeInterval(100)))
    }

    @Test func exclusionAndQuarantineCannotBePromotedByAClassifier() throws {
        let policy = try #require(AmbientAdmissionPolicy(maximumAge: 100, exclusionGrace: 10, maximumBufferBytes: 100))
        let assessed = captured.addingTimeInterval(5)
        func evaluate(_ eligibility: AmbientClassification.Eligibility, elapsed: Double,
                      reviewed: Bool = false, previous: AmbientAdmissionDecision? = nil) -> AmbientAdmissionDecision {
            policy.evaluate(capturedAt: captured, at: captured.addingTimeInterval(elapsed),
                captureAuthorization: authorization, currentAuthorization: authorization, scopeRevision: scope,
                classification: AmbientClassification(eligibility: eligibility, scopeRevision: scope,
                                                      assessedAt: assessed, reviewed: reviewed), previous: previous)
        }

        let exclusion = evaluate(.outOfScope, elapsed: 5)
        #expect(exclusion == .exclude(deleteBy: captured.addingTimeInterval(15)))
        #expect(evaluate(.eligible, elapsed: 14, reviewed: true, previous: exclusion) == exclusion)
        #expect(evaluate(.eligible, elapsed: 15, previous: exclusion) == .discard)

        let quarantine = evaluate(.restricted, elapsed: 5)
        #expect(quarantine == .quarantine(until: captured.addingTimeInterval(100)))
        #expect(evaluate(.eligible, elapsed: 8, reviewed: true, previous: quarantine) == quarantine)

        let mixed = evaluate(.mixed, elapsed: 5)
        let uncertain = evaluate(.uncertain, elapsed: 5)
        #expect(mixed == .review(until: captured.addingTimeInterval(100)))
        #expect(uncertain == mixed)
        #expect(evaluate(.eligible, elapsed: 8, previous: mixed) == mixed)
        #expect(evaluate(.eligible, elapsed: 8, reviewed: true, previous: mixed) == .admit)
    }
}
