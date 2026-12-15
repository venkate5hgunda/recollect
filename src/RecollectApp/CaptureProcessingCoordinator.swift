import Foundation

/// Coordinates one cooperative background task and one capture session in this app process.
/// It cannot control other processes or force a non-cooperative task to stop.
@MainActor
final class CaptureProcessingCoordinator {
    private var active: (id: UUID, task: Task<Void, Never>)?
    private var capture: UUID?
    var isProcessing: Bool { active != nil }

    /// Starts only when neither capture nor another registered operation owns the slot.
    @discardableResult
    func startProcessing(_ work: @escaping @Sendable () async -> Void) -> Bool {
        startOwnedProcessing(work) != nil
    }

    func startOwnedProcessing(_ work: @escaping @Sendable () async -> Void) -> UUID? {
        guard capture == nil, active == nil else { return nil }
        let id = UUID()
        let task = Task { [weak self] in
            await work()
            self?.finishProcessing(id)
        }
        active = (id, task)
        return id
    }

    func cancelProcessing(_ id: UUID) {
        if active?.id == id { active?.task.cancel() }
    }

    func waitForProcessing(_ id: UUID) async {
        guard active?.id == id else { return }
        await active?.task.value
    }

    /// Reserve capture synchronously and request cancellation before any suspension.
    func beginCapture() -> UUID? {
        guard capture == nil else { return nil }
        let id = UUID()
        capture = id
        active?.task.cancel()
        return id
    }

    /// A caller must not open the microphone until the registered task has actually returned.
    func waitForProcessing(toStopFor id: UUID) async -> Bool {
        guard capture == id else { return false }
        let task = active?.task
        await task?.value
        return capture == id && active == nil
    }

    func endCapture(_ id: UUID) {
        if capture == id { capture = nil }
    }

    private func finishProcessing(_ id: UUID) {
        if active?.id == id { active = nil }
    }
}
