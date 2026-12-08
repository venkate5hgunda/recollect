import Foundation
import RecollectCore
import Testing
@testable import RecollectApp

@MainActor
struct TranscriptSeekTests {
    @Test func selectionChangeAndCancellationDiscardPendingVerification() async throws {
        let gate = SeekVerificationGate()
        let first = Task {
            try await TranscriptSeek.perform(seconds: 1.25, sourceDuration: 2, isCurrent: { gate.current },
                verify: { await gate.verify() }, deliver: { gate.deliver($0, $1) })
        }
        try await eventually { gate.isWaiting }
        gate.current = false
        gate.finish()
        #expect(!(try await first.value))
        #expect(gate.delivered.isEmpty)

        gate.current = true
        let cancelled = Task {
            try await TranscriptSeek.perform(seconds: 1, sourceDuration: 2, isCurrent: { gate.current },
                verify: { await gate.verify() }, deliver: { gate.deliver($0, $1) })
        }
        try await eventually { gate.isWaiting }
        cancelled.cancel()
        gate.finish()
        await #expect(throws: CancellationError.self) { try await cancelled.value }
        #expect(gate.delivered.isEmpty)
        let invalid = try await TranscriptSeek.perform(seconds: .nan, sourceDuration: 2, isCurrent: { true },
            verify: { Issue.record("Invalid time must not verify"); return URL(fileURLWithPath: "/unused") },
            deliver: { _, _ in Issue.record("Invalid time must not seek") })
        #expect(!invalid)
    }

    @Test func changedOriginalIsNotDeliveredToPlayer() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("RecollectSeek-\(UUID())")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: base) }
        let source = base.appendingPathComponent("source.wav")
        try Data("original".utf8).write(to: source)
        let root = base.appendingPathComponent("library")
        let library = try RecordingLibrary(root: root)
        let recording = try await library.importFile(at: source)
        let gate = SeekVerificationGate()
        let delivered = try await TranscriptSeek.perform(seconds: 0.5, sourceDuration: 2, isCurrent: { true },
            verify: { try await library.verifiedOriginalURL(for: recording.id, expectedSHA256: recording.sha256) }, deliver: { gate.deliver($0, $1) })
        #expect(delivered && gate.delivered == [0.5])
        let original = root.appendingPathComponent("Sessions").appendingPathComponent(recording.id.uuidString)
            .appendingPathComponent(recording.storedFilename)
        try Data("modified".utf8).write(to: original)
        await #expect(throws: RecordingLibraryError.integrityCheckFailed) {
            try await TranscriptSeek.perform(seconds: 0.5, sourceDuration: 2, isCurrent: { true },
                verify: { try await library.verifiedOriginalURL(for: recording.id, expectedSHA256: recording.sha256) }, deliver: { gate.deliver($0, $1) })
        }
        #expect(gate.delivered == [0.5])
    }

    private func eventually(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        #expect(condition())
        if !condition() { throw SeekTimeout() }
    }
}

private struct SeekTimeout: Error {}

@MainActor
private final class SeekVerificationGate {
    var current = true
    var delivered: [Double] = []
    private var continuation: CheckedContinuation<URL, Never>?
    var isWaiting: Bool { continuation != nil }
    func verify() async -> URL { await withCheckedContinuation { continuation = $0 } }
    func finish() { continuation?.resume(returning: URL(fileURLWithPath: "/verified")); continuation = nil }
    func deliver(_ url: URL, _ time: Double) { delivered.append(time) }
}
