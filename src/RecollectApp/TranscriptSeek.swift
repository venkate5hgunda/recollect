import Foundation

/// Verify before delivering a seek target, and discard it if selection changes or the task is
/// cancelled while verification is in progress. The verified URL is not a lock on the file.
@MainActor
enum TranscriptSeek {
    static func perform(seconds: Double, sourceDuration: Double, isCurrent: () -> Bool,
                        verify: () async throws -> URL, deliver: (URL, Double) -> Void) async throws -> Bool {
        try Task.checkCancellation()
        guard seconds.isFinite, sourceDuration.isFinite, seconds >= 0, sourceDuration > 0,
              seconds < sourceDuration, isCurrent() else { return false }
        let url = try await verify()
        try Task.checkCancellation()
        guard isCurrent() else { return false }
        deliver(url, seconds)
        return true
    }
}
