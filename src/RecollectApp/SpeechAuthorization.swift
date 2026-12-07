import Foundation
@preconcurrency import Speech

/// Cancellation releases the caller even if the system authorization sheet remains open.
/// A late system reply cannot resume the continuation twice or authorize a cancelled task.
enum SpeechAuthorization {
    static func request() async throws -> Bool {
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized: return true
        case .denied, .restricted: return false
        case .notDetermined:
            return try await wait { reply in
                SFSpeechRecognizer.requestAuthorization { status in reply(status == .authorized) }
            }
        @unknown default: return false
        }
    }

    static func wait(start: @escaping @Sendable (@escaping @Sendable (Bool) -> Void) -> Void) async throws -> Bool {
        try Task.checkCancellation()
        let waiter = SpeechAuthorizationWaiter()
        let allowed = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if waiter.install(continuation) { start { waiter.resolve($0) } }
            }
        } onCancel: { waiter.resolve(false) }
        try Task.checkCancellation()
        return allowed
    }
}

private final class SpeechAuthorizationWaiter: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Bool, Never>?
    private var result: Bool?

    func install(_ continuation: CheckedContinuation<Bool, Never>) -> Bool {
        let resolved = lock.withLock { () -> Bool? in
            if let result { return result }
            self.continuation = continuation
            return nil
        }
        if let resolved { continuation.resume(returning: resolved); return false }
        return true
    }

    func resolve(_ allowed: Bool) {
        let pending = lock.withLock { () -> CheckedContinuation<Bool, Never>? in
            guard result == nil else { return nil }
            result = allowed
            let pending = continuation
            continuation = nil
            return pending
        }
        pending?.resume(returning: allowed)
    }
}
