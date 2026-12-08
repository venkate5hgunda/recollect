import Testing
import RecollectCore
@testable import RecollectApp

@MainActor
struct SpeechCorrectionAccessTests {
    @Test func currentGrantReturnsResultAndPreservesStoreConflict() async throws {
        let snapshot: SpeechCorrectionDraft.Snapshot = try await SpeechCorrectionAccess.read(check: { true }, operation: {
            .init(revision: 2, text: "saved")
        })
        #expect(snapshot.revision == 2 && snapshot.text == "saved")
        await #expect(throws: SpeechCorrectionError.conflict) {
            try await SpeechCorrectionAccess.save(check: { true }, operation: { throw SpeechCorrectionError.conflict })
        }
    }

    @Test func deniesBeforeReadOrWriteWhenGrantIsGone() async {
        var calls = 0
        await #expect(throws: SpeechCorrectionError.unavailable) {
            try await SpeechCorrectionAccess.read(check: { false }, operation: {
                calls += 1
                return SpeechCorrectionDraft.Snapshot(revision: 0, text: "original")
            })
        }
        await #expect(throws: SpeechCorrectionError.unavailable) {
            try await SpeechCorrectionAccess.save(check: { false }, operation: {
                calls += 1
                return .init(revision: 1, text: "correction")
            })
        }
        #expect(calls == 0)
    }

    @Test func changedGrantSuppressesReadAndMakesCompletedSaveUncertain() async {
        var allowed = true
        await #expect(throws: SpeechCorrectionError.unavailable) {
            try await SpeechCorrectionAccess.read(check: { allowed }, operation: {
                allowed = false
                return SpeechCorrectionDraft.Snapshot(revision: 0, text: "original")
            })
        }
        allowed = true
        var saved = false
        await #expect(throws: SpeechCorrectionError.saveUncertain) {
            try await SpeechCorrectionAccess.save(check: { allowed }, operation: {
                saved = true
                allowed = false
                return .init(revision: 1, text: "correction")
            })
        }
        #expect(saved)
    }

    @Test func failedRecheckAfterSaveRequiresRefresh() async {
        var checks = 0
        await #expect(throws: SpeechCorrectionError.saveUncertain) {
            try await SpeechCorrectionAccess.save(check: {
                checks += 1
                if checks == 2 { throw SpeechCorrectionError.unavailable }
                return true
            }, operation: { .init(revision: 1, text: "correction") })
        }
    }

    @Test func changedAccessAfterDeletionIsUncertain() async {
        var allowed = true
        var deleted = false
        await #expect(throws: SpeechCorrectionError.deletionUncertain) {
            try await SpeechCorrectionAccess.delete(before: { allowed }, after: { allowed }, operation: {
                deleted = true
                allowed = false
                return true
            })
        }
        #expect(deleted)
    }
}
