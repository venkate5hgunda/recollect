import Foundation
import Testing
import RecollectCore
@testable import RecollectApp

@MainActor
struct SpeechCorrectionDraftTests {
    @Test func conflictRefreshAndExplicitRetryPreserveDraft() async {
        let draft = SpeechCorrectionDraft()
        await draft.load { .init(revision: 0, text: "original") }
        draft.text = "my correction"
        await draft.save { _, _ in throw SpeechCorrectionError.conflict }
        #expect(draft.text == "my correction" && draft.needsRefresh && draft.isDirty)
        var writes = 0
        await draft.save { revision, text in writes += 1; return .init(revision: revision + 1, text: text) }
        #expect(writes == 0)
        await draft.load(preservingDraft: true) { .init(revision: 1, text: "other correction") }
        #expect(draft.text == "my correction" && draft.savedText == "other correction" && !draft.needsRefresh)
        await draft.save { revision, text in .init(revision: revision + 1, text: text) }
        #expect(draft.revision == 2 && !draft.isDirty && draft.text == "my correction")
    }

    @Test func uncertainSaveAndFailedRefreshNeverDiscardText() async {
        let draft = SpeechCorrectionDraft()
        await draft.load { .init(revision: 0, text: "original") }
        draft.text = "keep this"
        await draft.save { _, _ in throw SpeechCorrectionError.saveUncertain }
        await draft.load(preservingDraft: true) { throw SpeechCorrectionError.unavailable }
        #expect(draft.text == "keep this" && draft.needsRefresh && draft.isDirty)
        await draft.load(preservingDraft: true) { .init(revision: 1, text: "keep this") }
        #expect(!draft.needsRefresh && !draft.isDirty && draft.revision == 1)
    }

    @Test func failedRefreshBlocksSavingAnOlderRevision() async {
        let draft = SpeechCorrectionDraft()
        await draft.load { .init(revision: 1, text: "saved") }
        draft.text = "my edit"
        await draft.load(preservingDraft: true) { throw SpeechCorrectionError.unavailable }
        #expect(draft.needsRefresh && draft.text == "my edit")
        var calls = 0
        await draft.save { revision, text in calls += 1; return .init(revision: revision + 1, text: text) }
        #expect(calls == 0)
    }

    @Test func saveCompletionDoesNotEraseNewerTyping() async {
        let draft = SpeechCorrectionDraft()
        await draft.load { .init(revision: 0, text: "original") }
        draft.text = "submitted"
        await draft.save { revision, text in
            draft.text = "typed while saving"
            return .init(revision: revision + 1, text: text)
        }
        #expect(draft.savedText == "submitted" && draft.text == "typed while saving" && draft.isDirty)
    }

    @Test func replacingAnEarlierRevisionNeverOverwritesNewerTyping() async {
        let draft = SpeechCorrectionDraft()
        await draft.load { .init(revision: 1, text: "saved") }
        draft.text = "first draft"
        let observed = draft.text
        draft.text = "newer draft"
        #expect(!draft.replaceText("old revision", ifUnchanged: observed))
        #expect(draft.text == "newer draft")
        #expect(draft.replaceText("old revision", ifUnchanged: draft.text))
        #expect(draft.text == "old revision" && draft.isDirty)
    }

    @Test func invalidationCannotBeUndoneByALateSaveReply() async {
        let model = LibraryModel()
        let jobID = UUID()
        let draft = model.correctionDraft(for: jobID)
        await draft.load { .init(revision: 1, text: "saved") }
        draft.text = "to delete"
        let release = AsyncStream<Void>.makeStream()
        let saving = Task {
            await draft.save { revision, text in
                for await _ in release.stream { break }
                return .init(revision: revision + 1, text: text)
            }
        }
        let deadline = ContinuousClock.now.advanced(by: .seconds(15))
        while !draft.busy, ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(draft.busy)
        guard draft.busy else { release.continuation.finish(); await saving.value; return }
        draft.invalidateAfterDeletion()
        #expect(model.hasCorrectionOperations && model.correctionDraft(for: jobID) === draft)
        #expect(draft.invalidated && draft.text.isEmpty && draft.savedText.isEmpty && draft.revision == nil)
        draft.text = "must not return"
        #expect(draft.text.isEmpty && !draft.replaceText("old", ifUnchanged: ""))
        release.continuation.yield(())
        release.continuation.finish()
        await saving.value
        #expect(!model.hasCorrectionOperations && draft.text.isEmpty && draft.revision == nil)
        #expect(model.correctionDraft(for: jobID) !== draft)
    }

    @Test func invalidationCannotBeUndoneByALateLoadReply() async {
        let draft = SpeechCorrectionDraft()
        let release = AsyncStream<Void>.makeStream()
        let loading = Task {
            await draft.load {
                for await _ in release.stream { break }
                return .init(revision: 1, text: "deleted text")
            }
        }
        let deadline = ContinuousClock.now.advanced(by: .seconds(15))
        while !draft.busy, ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(draft.busy)
        guard draft.busy else { release.continuation.finish(); await loading.value; return }
        draft.invalidateAfterDeletion()
        release.continuation.yield(())
        release.continuation.finish()
        await loading.value
        #expect(draft.invalidated && draft.text.isEmpty && draft.savedText.isEmpty && draft.revision == nil)
    }
}
