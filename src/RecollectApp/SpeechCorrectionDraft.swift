import Foundation
import Observation
import RecollectCore

/// In-memory editor state for one already-authorized speech chunk. Callers must enforce
/// source, selection and policy checks around every read and write; this type grants no access.
@MainActor @Observable
final class SpeechCorrectionDraft {
    struct Snapshot: Equatable, Sendable {
        let revision: Int64
        let text: String
        let deletionGeneration: Int64

        init(revision: Int64, text: String, deletionGeneration: Int64 = 0) {
            self.revision = revision
            self.text = text
            self.deletionGeneration = deletionGeneration
        }
    }

    private var storedText = ""
    var text: String {
        get { storedText }
        set { if !invalidated && !deleting { storedText = newValue } }
    }
    private(set) var savedText = ""
    private(set) var revision: Int64?
    private(set) var busy = false
    private(set) var deleting = false
    private(set) var needsRefresh = false
    private(set) var message: String?
    private(set) var invalidated = false
    private(set) var deletionGeneration: Int64?
    private(set) var deletionCheckUnavailable = false

    var isDirty: Bool { revision != nil && text != savedText }

    /// Replace only the exact draft the user saw when they chose to replace it.
    @discardableResult
    func replaceText(_ replacement: String, ifUnchanged expected: String) -> Bool {
        guard !invalidated, !busy, text == expected else { return false }
        text = replacement
        return true
    }

    /// Refresh preserves the user's text. The refreshed savedText is available for comparison;
    /// a later save is an explicit retry against that observed revision.
    func load(preservingDraft: Bool = false, read: () async throws -> Snapshot) async {
        guard !invalidated, !busy, revision == nil || preservingDraft else { return }
        busy = true
        defer { busy = false }
        do {
            let snapshot = try await read()
            guard !invalidated else { return }
            guard (0...100).contains(snapshot.revision), snapshot.deletionGeneration >= 0 else { throw SpeechCorrectionError.unavailable }
            if let deletionGeneration {
                guard snapshot.deletionGeneration >= deletionGeneration else { throw SpeechCorrectionError.unavailable }
                if snapshot.deletionGeneration > deletionGeneration {
                    invalidateAfterDeletion()
                    return
                }
            }
            if !preservingDraft { text = snapshot.text }
            savedText = snapshot.text
            revision = snapshot.revision
            deletionGeneration = snapshot.deletionGeneration
            needsRefresh = false
            message = nil
        } catch {
            guard !invalidated else { return }
            if revision != nil { needsRefresh = true }
            message = "Could not load the saved correction. Your draft is still here."
        }
    }

    /// The write closure must verify current authority and return the actual saved revision.
    /// A failed or unexpected response may have committed, so it requires a fresh read.
    func save(write: (Int64, String) async throws -> Snapshot) async {
        guard !invalidated, !busy, !needsRefresh, let revision, isDirty else { return }
        busy = true
        defer { busy = false }
        let submitted = text
        do {
            let saved = try await write(revision, submitted)
            guard !invalidated else { return }
            guard saved.revision == revision + 1, saved.text == submitted else {
                needsRefresh = true
                message = "The save result is uncertain. Reload the saved correction before retrying."
                return
            }
            self.revision = saved.revision
            savedText = submitted
            message = "Saved locally."
        } catch SpeechCorrectionError.tooLarge {
            guard !invalidated else { return }
            message = "The correction exceeds the 64 KiB text limit."
        } catch SpeechCorrectionError.revisionLimit {
            guard !invalidated else { return }
            message = "This chunk has reached the correction revision limit."
        } catch {
            guard !invalidated else { return }
            needsRefresh = true
            message = "The correction changed or the save result is uncertain. Reload before retrying."
        }
    }

    /// Only after a user-confirmed deletion or an uncertain deletion outcome. Any in-flight
    /// operation must still be fenced at the store; this prevents its late reply restoring text.
    func invalidateAfterDeletion() {
        invalidated = true
        storedText = ""
        savedText = ""
        revision = nil
        deletionGeneration = nil
        deletionCheckUnavailable = false
        needsRefresh = true
        message = nil
    }

    /// A late observation applies only to the exact baseline it checked. Failed checks retain
    /// text and are surfaced to the user; they cannot prove that another process deleted it.
    func checkForDeletion(read: () async throws -> Int64) async {
        guard !invalidated, let expected = deletionGeneration else { return }
        do {
            let observed = try await read()
            guard !Task.isCancelled, !invalidated, deletionGeneration == expected else { return }
            guard observed >= expected else { deletionCheckUnavailable = true; return }
            deletionCheckUnavailable = false
            if observed > expected { invalidateAfterDeletion() }
        } catch {
            guard !Task.isCancelled, !invalidated, deletionGeneration == expected else { return }
            deletionCheckUnavailable = true
        }
    }

    enum DeletionResult: Equatable, Sendable { case deleted, noHistory, uncertain, notDeleted }

    /// Called only after explicit confirmation. The confirmed text and revision must still match.
    func deleteConfirmed(expectedText: String, expectedRevision: Int64,
                         operation: () async throws -> Bool) async -> DeletionResult {
        guard !invalidated, !busy, !needsRefresh, text == expectedText, revision == expectedRevision else {
            message = "Your draft changed. Review it and confirm deletion again."
            return .notDeleted
        }
        busy = true
        deleting = true
        defer { deleting = false; busy = false }
        do {
            guard try await operation() else {
                message = "There are no saved correction revisions to delete. Your draft was retained."
                return .noHistory
            }
            invalidateAfterDeletion()
            return .deleted
        } catch SpeechCorrectionError.deletionUncertain {
            invalidateAfterDeletion()
            return .uncertain
        } catch SpeechCorrectionError.conflict {
            needsRefresh = true
            message = "Correction history changed. Reload before deleting. Your draft was retained."
            return .notDeleted
        } catch {
            message = "Correction history could not be deleted. Your draft was retained."
            return .notDeleted
        }
    }
}
