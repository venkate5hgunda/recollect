import Dispatch
import Foundation
@preconcurrency import Network

/// Monitors network path changes and periodically reconsiders persisted network waits while
/// a path remains satisfied. A path does not prove endpoint reachability or authorize a request.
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
                        pathIsSatisfied: @escaping @Sendable () -> Bool,
                        afterPass: @escaping @Sendable () async -> Void = {}) async throws {
        for await _ in events {
            try Task.checkCancellation()
            guard pathIsSatisfied() else { continue }
            var cursor: Int64 = 0
            while pathIsSatisfied() {
                try Task.checkCancellation()
                let page = try await JobWaitReconciliation.reconcilePage(store: store, after: cursor, reason: .network) { _, reason in
                    reason == .network && pathIsSatisfied()
                }
                guard page.hasMore else { break }
                cursor = page.nextCursor
            }
            await afterPass()
        }
        try Task.checkCancellation()
    }
}

/// A serial OS callback updates a locked snapshot before emitting a coalesced signal.
/// The initial snapshot is unavailable until Network.framework supplies its first path.
private final class NetworkPathSource: @unchecked Sendable {
    private let monitor = NWPathMonitor()
    private let timer: DispatchSourceTimer
    private let lock = NSLock()
    private var satisfied = false
    private let continuation: AsyncStream<Void>.Continuation
    let events: AsyncStream<Void>

    var isSatisfied: Bool { lock.withLock { satisfied } }

    init() {
        let pair = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        events = pair.stream
        continuation = pair.continuation
        let queue = DispatchQueue(label: "com.recollect.network-path-monitor", qos: .utility)
        timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + .seconds(60), repeating: .seconds(60), leeway: .seconds(10))
        timer.setEventHandler { [weak self] in
            guard let self, self.isSatisfied else { return }
            self.continuation.yield(())
        }
        timer.resume()
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            self.lock.withLock { self.satisfied = path.status == .satisfied }
            self.continuation.yield(())
        }
        monitor.start(queue: queue)
    }

    func stop() {
        monitor.cancel()
        timer.cancel()
        continuation.finish()
    }
}
