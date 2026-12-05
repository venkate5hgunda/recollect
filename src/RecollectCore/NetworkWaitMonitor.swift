import Dispatch
import Foundation
@preconcurrency import Network

/// Monitors local network path changes and reconsiders persisted network waits. A satisfied
/// path does not prove that a particular endpoint is reachable or authorize any request.
public enum NetworkWaitMonitor {
    /// Runs until cancelled or the monitor ends. The owner must retain and cancel the task at
    /// shutdown. Errors stop monitoring and must be surfaced or retried by the owner.
    public static func run(store: JobStore) async throws {
        let source = NetworkPathSource()
        defer { source.stop() }
        try await consume(store: store, events: source.events, pathIsSatisfied: { source.isSatisfied })
    }

    /// Internal injection permits deterministic tests without changing the machine's network.
    static func consume(store: JobStore, events: AsyncStream<Void>,
                        pathIsSatisfied: @escaping @Sendable () -> Bool) async throws {
        for await _ in events {
            try Task.checkCancellation()
            guard pathIsSatisfied() else { continue }
            var cursor: Int64 = 0
            while pathIsSatisfied() {
                try Task.checkCancellation()
                let page = try await JobWaitReconciliation.reconcilePage(store: store, after: cursor) { _, reason in
                    reason == .network && pathIsSatisfied()
                }
                guard page.hasMore else { break }
                cursor = page.nextCursor
            }
        }
        try Task.checkCancellation()
    }
}

/// A serial OS callback updates a locked snapshot before emitting a coalesced signal.
/// The initial snapshot is unavailable until Network.framework supplies its first path.
private final class NetworkPathSource: @unchecked Sendable {
    private let monitor = NWPathMonitor()
    private let lock = NSLock()
    private var satisfied = false
    private let continuation: AsyncStream<Void>.Continuation
    let events: AsyncStream<Void>

    var isSatisfied: Bool { lock.withLock { satisfied } }

    init() {
        let pair = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        events = pair.stream
        continuation = pair.continuation
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            self.lock.withLock { self.satisfied = path.status == .satisfied }
            self.continuation.yield(())
        }
        monitor.start(queue: DispatchQueue(label: "com.recollect.network-path-monitor"))
    }

    func stop() {
        monitor.cancel()
        continuation.finish()
    }
}
