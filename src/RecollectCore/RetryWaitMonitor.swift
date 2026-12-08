import Dispatch
import Foundation

/// Recovers expired leases and requeues due retry records in bounded batches. It never dispatches
/// work or authorizes another attempt. A forward clock jump may expire a lease early.
public enum RetryWaitMonitor {
    /// Runs until cancelled. The owner must surface errors and cancel the task on shutdown.
    public static func run(store: JobStore) async throws {
        let source = RetrySignalSource()
        defer { source.stop() }
        try await consume(store: store, events: source.events)
    }

    /// Internal injection allows deterministic tests without waiting for the system timer.
    static func consume(store: JobStore, events: AsyncStream<Void>, limit: Int = 100,
                        afterPass: @escaping @Sendable (Int) async -> Void = { _ in }) async throws {
        for await _ in events {
            try Task.checkCancellation()
            _ = try await store.recoverExpiredLeases(limit: limit)
            try Task.checkCancellation()
            let count = try await store.requeueDueRetries(limit: limit)
            await afterPass(count)
        }
        try Task.checkCancellation()
    }
}

/// A coalesced signal bounds queued work if a previous pass takes longer than one interval.
private final class RetrySignalSource {
    private let timer: DispatchSourceTimer
    private let continuation: AsyncStream<Void>.Continuation
    let events: AsyncStream<Void>

    init() {
        let pair = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        events = pair.stream
        continuation = pair.continuation
        let queue = DispatchQueue(label: "com.recollect.retry-wait-monitor", qos: .utility)
        timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: .seconds(30), leeway: .seconds(5))
        timer.setEventHandler { [continuation] in _ = continuation.yield(()) }
        timer.resume()
    }

    func stop() {
        timer.cancel()
        continuation.finish()
    }
}
