import Foundation
import RecollectCore

/// A point-in-time gate around a correction operation. The caller's check must verify the
/// selected source, current grant and policy, including any source-integrity requirements.
/// The operation itself must still enforce its transactional approval and artifact checks.
@MainActor
enum SpeechCorrectionAccess {
    static func read<Value: Sendable>(check: () async throws -> Bool,
                            operation: () async throws -> Value) async throws -> Value {
        try Task.checkCancellation()
        guard try await check() else { throw SpeechCorrectionError.unavailable }
        try Task.checkCancellation()
        let result = try await operation()
        try Task.checkCancellation()
        guard try await check() else { throw SpeechCorrectionError.unavailable }
        try Task.checkCancellation()
        return result
    }

    static func save(check: () async throws -> Bool,
                     operation: () async throws -> SpeechCorrectionDraft.Snapshot) async throws -> SpeechCorrectionDraft.Snapshot {
        try Task.checkCancellation()
        guard try await check() else { throw SpeechCorrectionError.unavailable }
        try Task.checkCancellation()
        let result = try await operation()
        // The write has returned: cancellation, a changed grant or a failed recheck cannot
        // prove it did not commit. Force a refresh rather than inviting a blind retry.
        do {
            try Task.checkCancellation()
            guard try await check() else { throw SpeechCorrectionError.saveUncertain }
            try Task.checkCancellation()
        } catch {
            throw SpeechCorrectionError.saveUncertain
        }
        return result
    }

    static func delete(before: () async throws -> Bool, after: () async throws -> Bool,
                       operation: () async throws -> Bool) async throws -> Bool {
        try Task.checkCancellation()
        guard try await before() else { throw SpeechCorrectionError.unavailable }
        try Task.checkCancellation()
        let deleted = try await operation()
        guard deleted else { return false }
        do {
            try Task.checkCancellation()
            guard try await after() else { throw SpeechCorrectionError.deletionUncertain }
            try Task.checkCancellation()
        } catch {
            throw SpeechCorrectionError.deletionUncertain
        }
        return true
    }
}
