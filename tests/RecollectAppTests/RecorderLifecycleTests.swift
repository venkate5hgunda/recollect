import Foundation
import Testing
@testable import RecollectApp

@MainActor
struct RecorderLifecycleTests {
    @Test func captureCancelsBackgroundAndWaitsForItBeforePermission() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let coordinator = CaptureProcessingCoordinator()
        let background = BlockedBackgroundWork()
        let permission = PermissionPrompt()
        #expect(coordinator.startProcessing { await background.run() })
        try await eventually { background.isWaiting }
        let recorder = ManualRecorder(library: LibraryModel(root: root), processingCoordinator: coordinator) {
            await permission.request()
        }
        recorder.start()
        #expect(recorder.phase == .preparing)
        #expect(recorder.warning?.contains("Waiting for background") == true)
        #expect(!permission.isWaiting)
        #expect(!coordinator.startProcessing {})
        background.finish()
        try await eventually { permission.isWaiting }
        #expect(background.wasCancelled)
        permission.answer(false)
        try await eventually { recorder.phase == .idle }
        #expect(coordinator.startProcessing {})
        try await eventually { !coordinator.isProcessing }
    }

    @Test func stoppingWhileBackgroundIsDrainingDoesNotStartCaptureLater() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let coordinator = CaptureProcessingCoordinator()
        let background = BlockedBackgroundWork()
        let permission = PermissionPrompt()
        #expect(coordinator.startProcessing { await background.run() })
        try await eventually { background.isWaiting }
        let recorder = ManualRecorder(library: LibraryModel(root: root), processingCoordinator: coordinator) {
            await permission.request()
        }
        recorder.start()
        #expect(recorder.phase == .preparing)
        recorder.stop()
        #expect(recorder.phase == .idle)
        #expect(!coordinator.startProcessing {})
        background.finish()
        try await eventually { !coordinator.isProcessing }
        #expect(background.wasCancelled)
        #expect(!permission.isWaiting)
        #expect(!FileManager.default.fileExists(atPath: root.path))
        #expect(coordinator.startProcessing {})
        try await eventually { !coordinator.isProcessing }
    }

    @Test func concurrentLibraryOpenUsesOneServiceInstance() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let library = LibraryModel(root: root)
        async let first = library.openLibrary()
        async let second = library.openLibrary()
        let (a, b) = try await (first, second)
        #expect(a === b)
        #expect(try await library.openLibrary() === a)
    }

    @Test(arguments: [false, true], [false, true])
    func privacyActionDuringPermissionPromptCannotStartCapture(stop: Bool, allowed: Bool) async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let permission = PermissionPrompt()
        let recorder = ManualRecorder(library: LibraryModel(root: root)) { await permission.request() }
        recorder.start()
        try await eventually { permission.isWaiting }
        #expect(recorder.phase == .preparing)
        if stop {
            // Quit/Stop must return without waiting for an unanswered system prompt.
            await recorder.shutdown()
        } else {
            recorder.pause()
        }
        permission.answer(allowed)
        try await eventually { recorder.phase == (stop ? .idle : .paused) }
        #expect(!FileManager.default.fileExists(atPath: root.path))
        #expect(recorder.errorMessage == nil)
        #expect(recorder.savedSegments == 0)
        if stop {
            recorder.start()
            #expect(recorder.phase == .idle)
            #expect(!permission.isWaiting)
        }
        recorder.stop()
    }

    @Test func deniedPermissionLeavesNoCaptureDraftOrActiveRecorder() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let recorder = ManualRecorder(library: LibraryModel(root: root)) { false }
        recorder.start()
        try await eventually { recorder.phase == .idle }
        await recorder.shutdown()
        #expect(recorder.errorMessage?.contains("Microphone permission") == true)
        // Refresh may create the empty library after reporting the error, but never a source.
        let pending = root.appendingPathComponent("PendingCaptures")
        #expect(!FileManager.default.fileExists(atPath: pending.path))
        #expect(recorder.savedSegments == 0)
    }

    private func temporaryRoot() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("RecollectLifecycle-\(UUID().uuidString)")
    }

    private func eventually(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while !condition(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(condition())
        if !condition() { throw LifecycleTimeout() }
    }
}

private struct LifecycleTimeout: Error {}

@MainActor
private final class BlockedBackgroundWork {
    private var continuation: CheckedContinuation<Void, Never>?
    private(set) var wasCancelled = false
    var isWaiting: Bool { continuation != nil }
    func run() async {
        await withCheckedContinuation { continuation = $0 }
        wasCancelled = Task.isCancelled
    }
    func finish() { continuation?.resume(); continuation = nil }
}

@MainActor
private final class PermissionPrompt {
    private var continuation: CheckedContinuation<Bool, Never>?
    var isWaiting: Bool { continuation != nil }
    func request() async -> Bool {
        await withCheckedContinuation { continuation = $0 }
    }
    func answer(_ allowed: Bool) {
        continuation?.resume(returning: allowed)
        continuation = nil
    }
}
