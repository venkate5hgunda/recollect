import Foundation
import Observation
import RecollectCore

/// Owns the network-wait observer for the lifetime of the application. This service does not
/// dispatch jobs; requeued work still requires current policy and condition checks at dispatch.
@MainActor
@Observable
final class JobMonitoring {
    private(set) var failure: String?
    private(set) var isRunning = false
    private(set) var store: JobStore?
    private var task: Task<Void, Never>?
    private var generation = UUID()
    private let rootOverride: URL?
    private let runMonitor: @Sendable (JobStore) async throws -> Void

    init(root: URL? = nil,
         runMonitor: @escaping @Sendable (JobStore) async throws -> Void = NetworkWaitMonitor.run) {
        rootOverride = root
        self.runMonitor = runMonitor
    }

    func start() {
        guard task == nil else { return }
        let token = UUID()
        generation = token
        failure = nil
        isRunning = true
        let root = rootOverride
        let run = runMonitor
        task = Task { [weak self] in
            do {
                let store = try await Task.detached(priority: .utility) {
                    let override = ProcessInfo.processInfo.environment["RECOLLECT_LIBRARY_PATH"]
                    let libraryRoot = try root ?? override.map { URL(fileURLWithPath: $0, isDirectory: true) }
                        ?? RecordingLibrary.defaultRoot()
                    return try JobStore(root: libraryRoot.appendingPathComponent("Jobs", isDirectory: true))
                }.value
                try Task.checkCancellation()
                guard self?.generation == token else { return }
                self?.store = store
                try await run(store)
                try Task.checkCancellation()
                self?.finish(token: token, failed: true)
            } catch is CancellationError {
                self?.finish(token: token, failed: false)
            } catch {
                self?.finish(token: token, failed: true)
            }
        }
    }

    func stop() {
        generation = UUID()
        task?.cancel()
        task = nil
        store = nil
        isRunning = false
    }

    private func finish(token: UUID, failed: Bool) {
        guard generation == token else { return }
        task = nil
        isRunning = false
        if failed { failure = "Background job monitoring stopped. Retry to resume monitoring." }
    }
}
