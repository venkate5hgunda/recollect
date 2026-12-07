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
    }

    var text = ""
    private(set) var savedText = ""
    private(set) var revision: Int64?
    private(set) var busy = false
    private(set) var needsRefresh = false
    private(set) var message: String?

    var isDirty: Bool { revision != nil && text != savedText }

    /// Replace only the exact draft the user saw when they chose to replace it.
    @discardableResult
    func replaceText(_ replacement: String, ifUnchanged expected: String) -> Bool {
        guard !busy, text == expected else { return false }
        text = replacement
        return true
    }

    /// Refresh preserves the user's text. The refreshed savedText is available for comparison;
    /// a later save is an explicit retry against that observed revision.
    func load(preservingDraft: Bool = false, read: () async throws -> Snapshot) async {
        guard !busy, revision == nil || preservingDraft else { return }
        busy = true
        defer { busy = false }
        do {
            let snapshot = try await read()
            guard (0...100).contains(snapshot.revision) else { throw SpeechCorrectionError.unavailable }
            if !preservingDraft { text = snapshot.text }
            savedText = snapshot.text
            revision = snapshot.revision
            needsRefresh = false
            message = nil
        } catch {
            if revision != nil { needsRefresh = true }
            message = "Could not load the saved correction. Your draft is still here."
        }
    }

    /// The write closure must verify current authority and return the actual saved revision.
    /// A failed or unexpected response may have committed, so it requires a fresh read.
    func save(write: (Int64, String) async throws -> Snapshot) async {
        guard !busy, !needsRefresh, let revision, isDirty else { return }
        busy = true
        defer { busy = false }
        let submitted = text
        do {
            let saved = try await write(revision, submitted)
            guard saved.revision == revision + 1, saved.text == submitted else {
                needsRefresh = true
                message = "The save result is uncertain. Reload the saved correction before retrying."
                return
            }
            self.revision = saved.revision
            savedText = submitted
            message = "Saved locally."
        } catch SpeechCorrectionError.tooLarge {
            message = "The correction exceeds the 64 KiB text limit."
        } catch SpeechCorrectionError.revisionLimit {
            message = "This chunk has reached the correction revision limit."
        } catch {
            needsRefresh = true
            message = "The correction changed or the save result is uncertain. Reload before retrying."
        }
    }
}
