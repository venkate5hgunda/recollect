import CryptoKit
import Foundation

/// Encrypted process-memory staging for temporary ambient audio. No files, backup copies or
/// library entries are created. Dropping the process therefore ends all pending review.
actor AmbientAudioBuffer {
    struct Grant: Equatable, Sendable {
        let authorization: UUID
        let scopeRevision: UUID
    }

    enum Failure: Error, Equatable {
        case authorizationChanged, outsideRetentionWindow, bufferFull, encryptionFailed, recognitionBusy
    }

    private struct Span {
        let capturedAt: Date
        let encrypted: Data
        var expires: ContinuousClock.Instant
        var decision: AmbientAdmissionDecision
    }

    private let policy: AmbientAdmissionPolicy
    private let monotonicNow: @Sendable () -> ContinuousClock.Instant
    private let sleepUntil: @Sendable (ContinuousClock.Instant) async throws -> Void
    private var key = SymmetricKey(size: .bits256)
    private var grant: Grant?
    private var spans: [UUID: Span] = [:]
    private var scheduledExpiry: ContinuousClock.Instant?
    private var expiryTask: Task<Void, Never>?
    private var activeRecognition: (id: UUID, cancel: @Sendable () -> Void)?
    private(set) var retainedBytes: UInt64 = 0

    init(policy: AmbientAdmissionPolicy,
         monotonicNow: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now },
         sleepUntil: @escaping @Sendable (ContinuousClock.Instant) async throws -> Void = { deadline in
             try await ContinuousClock().sleep(until: deadline)
         }) {
        self.policy = policy
        self.monotonicNow = monotonicNow
        self.sleepUntil = sleepUntil
    }

    deinit { expiryTask?.cancel() }

    /// Pause or a scope or authorization revision change also drops the old encryption key.
    func setGrant(_ next: Grant?) {
        guard next != grant else { return }
        grant = next
        activeRecognition?.cancel()
        key = SymmetricKey(size: .bits256)
        spans.removeAll()
        retainedBytes = 0
        scheduleExpiry()
    }

    /// Use the capture time of the earliest sample, including for spans staged after a delay.
    func stage(_ audio: Data, capturedAt: Date, authorizedBy expected: Grant) throws -> UUID {
        try Task.checkCancellation()
        guard grant == expected else { throw Failure.authorizationChanged }
        expireSpans()
        let now = Date()
        let decision = policy.evaluate(capturedAt: capturedAt, at: now, captureAuthorization: expected.authorization,
            currentAuthorization: grant?.authorization, scopeRevision: expected.scopeRevision, classification: nil)
        guard let deadline = decision.deadline, let expires = monotonicDeadline(for: deadline, at: now) else {
            throw Failure.outsideRetentionWindow
        }
        guard policy.canBuffer(UInt64(audio.count), whileHolding: retainedBytes) else { throw Failure.bufferFull }
        let id = UUID()
        let associated = Data(id.uuidString.utf8)
        guard let encrypted = try AES.GCM.seal(audio, using: key, authenticating: associated).combined else {
            throw Failure.encryptionFailed
        }
        guard policy.canBuffer(UInt64(encrypted.count), whileHolding: retainedBytes) else { throw Failure.bufferFull }

        try Task.checkCancellation()
        guard expires > monotonicNow() else { throw Failure.outsideRetentionWindow }
        spans[id] = Span(capturedAt: capturedAt, encrypted: encrypted, expires: expires, decision: decision)
        retainedBytes += UInt64(encrypted.count)
        scheduleExpiry()
        return id
    }

    func audioForClassification(_ id: UUID, authorizedBy expected: Grant) throws -> Data? {
        guard let span = try classificationSpan(id, authorizedBy: expected) else { return nil }
        let box = try AES.GCM.SealedBox(combined: span.encrypted)
        return try AES.GCM.open(box, using: key, authenticating: Data(id.uuidString.utf8))
    }

    func canClassify(_ id: UUID, authorizedBy expected: Grant) throws -> Bool {
        try classificationSpan(id, authorizedBy: expected) != nil
    }

    /// Keep the recognition slot until the adapter returns, including after cancellation.
    func withClassificationAudio<Output: Sendable>(
        _ id: UUID, authorizedBy expected: Grant,
        recognize: @escaping @Sendable (Data) async throws -> Output
    ) async throws -> Output? {
        try Task.checkCancellation()
        guard activeRecognition == nil else { throw Failure.recognitionBusy }
        guard let audio = try audioForClassification(id, authorizedBy: expected) else { return nil }
        let work = Task {
            try Task.checkCancellation()
            return try await recognize(audio)
        }
        activeRecognition = (id, { work.cancel() })
        defer { activeRecognition = nil }
        let result = await withTaskCancellationHandler {
            await work.result
        } onCancel: {
            work.cancel()
        }
        guard try canClassify(id, authorizedBy: expected) else { return nil }
        return try result.get()
    }

    private func classificationSpan(_ id: UUID, authorizedBy expected: Grant) throws -> Span? {
        try Task.checkCancellation()
        guard grant == expected else { throw Failure.authorizationChanged }
        expireSpans()
        guard let span = spans[id], case .awaitClassification = span.decision else { return nil }
        return span
    }

    func assess(_ id: UUID, classification: AmbientClassification, authorizedBy expected: Grant) throws -> AmbientAdmissionDecision? {
        try Task.checkCancellation()
        guard grant == expected else { throw Failure.authorizationChanged }
        expireSpans()
        guard var span = spans[id] else { return nil }
        let now = Date()
        let decision = policy.evaluate(capturedAt: span.capturedAt, at: now, captureAuthorization: expected.authorization,
            currentAuthorization: grant?.authorization, scopeRevision: expected.scopeRevision, classification: classification,
            previous: span.decision)
        cancelRecognition(for: id)
        switch decision {
        case .discard:
            remove(id)
        case .admit:
            span.decision = decision
            spans[id] = span
        default:
            if let deadline = decision.deadline, let expires = monotonicDeadline(for: deadline, at: now) {
                span.expires = min(span.expires, expires)
                span.decision = decision
                spans[id] = span
            } else {
                remove(id)
            }
        }
        scheduleExpiry()
        return decision
    }

    private func monotonicDeadline(for deadline: Date, at now: Date) -> ContinuousClock.Instant? {
        let remaining = deadline.timeIntervalSince(now)
        guard remaining > 0, remaining < Double(Int64.max) else { return nil }
        return monotonicNow().advanced(by: .seconds(remaining))
    }

    private func remove(_ id: UUID) {
        if let span = spans.removeValue(forKey: id) {
            retainedBytes -= UInt64(span.encrypted.count)
            cancelRecognition(for: id)
        }
    }

    private func cancelRecognition(for id: UUID) {
        if activeRecognition?.id == id { activeRecognition?.cancel() }
    }

    private func expireSpans() {
        let now = monotonicNow()
        let expired = spans.compactMap { id, span in span.expires <= now ? id : nil }
        for id in expired { remove(id) }
        scheduleExpiry()
    }

    private func scheduleExpiry() {
        let next = spans.values.map(\.expires).min()
        guard next != scheduledExpiry else { return }
        expiryTask?.cancel()
        scheduledExpiry = next
        guard let next else {
            expiryTask = nil
            return
        }
        expiryTask = Task { [weak self, sleepUntil] in
            do { try await sleepUntil(next) }
            catch { return }
            await self?.expiryReached(next)
        }
    }

    private func expiryReached(_ deadline: ContinuousClock.Instant) {
        guard scheduledExpiry == deadline else { return }
        scheduledExpiry = nil
        expiryTask = nil
        expireSpans()
    }
}
