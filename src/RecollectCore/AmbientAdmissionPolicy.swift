import Foundation

/// Decisions for one temporary audio span. The caller must persist the decision and enforce
/// its deadline independently of the classifier. Only `admit` is eligible for normal use.
enum AmbientAdmissionDecision: Codable, Equatable, Sendable {
    case awaitClassification(until: Date)
    case review(until: Date)
    case quarantine(until: Date)
    case exclude(deleteBy: Date)
    case discard
    case admit

    var deadline: Date? {
        switch self {
        case .awaitClassification(let expiry), .review(let expiry), .quarantine(let expiry), .exclude(let expiry): expiry
        case .discard, .admit: nil
        }
    }
}

struct AmbientClassification: Equatable, Sendable {
    enum Eligibility: Equatable, Sendable {
        case eligible, outOfScope, mixed, uncertain, restricted
    }

    let eligibility: Eligibility
    let scopeRevision: UUID
    let assessedAt: Date
    /// True only when a currently authorized user explicitly reviewed this span.
    let reviewed: Bool
}

/// Explicit retention limits for temporary ambient data. This policy has no default duration
/// and does not open a device, classify audio, or grant capture or disclosure authorization.
struct AmbientAdmissionPolicy: Sendable {
    let maximumAge: TimeInterval
    let exclusionGrace: TimeInterval
    let maximumBufferBytes: UInt64

    init?(maximumAge: TimeInterval, exclusionGrace: TimeInterval, maximumBufferBytes: UInt64) {
        guard maximumAge.isFinite, maximumAge > 0, exclusionGrace.isFinite, exclusionGrace >= 0,
              maximumBufferBytes > 0 else { return nil }
        self.maximumAge = maximumAge
        self.exclusionGrace = exclusionGrace
        self.maximumBufferBytes = maximumBufferBytes
    }

    func canBuffer(_ bytes: UInt64, whileHolding bufferedBytes: UInt64) -> Bool {
        guard bufferedBytes <= maximumBufferBytes, bytes > 0 else { return false }
        return bytes <= maximumBufferBytes - bufferedBytes
    }

    func evaluate(capturedAt: Date, at now: Date, captureAuthorization: UUID,
                  currentAuthorization: UUID?, scopeRevision: UUID,
                  classification: AmbientClassification?, previous: AmbientAdmissionDecision? = nil) -> AmbientAdmissionDecision {
        guard captureAuthorization == currentAuthorization, capturedAt.timeIntervalSince1970.isFinite,
              now.timeIntervalSince1970.isFinite, capturedAt <= now, previous != .discard else { return .discard }
        let configuredExpiry = capturedAt.addingTimeInterval(maximumAge)
        let expiry = min(previous?.deadline ?? configuredExpiry, configuredExpiry)
        guard expiry.timeIntervalSince1970.isFinite, expiry > now else { return .discard }

        // Once excluded, a later result or broader scope cannot make these bytes eligible.
        if case .exclude = previous { return .exclude(deleteBy: expiry) }
        if case .quarantine = previous { return .quarantine(until: expiry) }

        guard let classification else {
            return previousIsReview(previous) ? .review(until: expiry) : .awaitClassification(until: expiry)
        }
        guard classification.scopeRevision == scopeRevision,
              classification.assessedAt >= capturedAt, classification.assessedAt <= now else {
            return .review(until: expiry)
        }

        switch classification.eligibility {
        case .eligible:
            return previousIsReview(previous) && !classification.reviewed ? .review(until: expiry) : .admit
        case .outOfScope:
            let exclusionExpiry = min(expiry, classification.assessedAt.addingTimeInterval(exclusionGrace))
            return exclusionExpiry > now ? .exclude(deleteBy: exclusionExpiry) : .discard
        case .mixed, .uncertain:
            return .review(until: expiry)
        case .restricted:
            return .quarantine(until: expiry)
        }
    }

    private func previousIsReview(_ decision: AmbientAdmissionDecision?) -> Bool {
        if case .review = decision { return true }
        return false
    }
}
