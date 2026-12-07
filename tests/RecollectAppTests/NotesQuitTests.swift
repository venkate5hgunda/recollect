import AppKit
import Foundation
import Testing
@testable import RecollectApp

@MainActor
struct NotesQuitTests {
    @Test func correctionDraftSurvivesSelectionAndChangesDuringQuitAreNotDiscarded() async {
        let library = LibraryModel()
        let jobID = UUID()
        let draft = library.correctionDraft(for: jobID)
        await draft.load { .init(revision: 0, text: "original") }
        draft.text = "first edit"
        library.selectedID = UUID()
        #expect(library.correctionDraft(for: jobID).text == "first edit")
        #expect(library.hasUnsavedCorrections && library.unsavedCorrectionsSnapshot[jobID] == "first edit")
        let delegate = RecordingAppDelegate()
        delegate.library = library
        var warnedAboutChangedText = false
        delegate.noteQuitPrompt = { reason in
            if reason == .unsavedChanges { draft.text = "changed during prompt"; return true }
            if reason == .changedDuringPrompt { warnedAboutChangedText = true }
            return false
        }
        #expect(delegate.applicationShouldTerminate(NSApplication.shared) == .terminateCancel)
        #expect(warnedAboutChangedText && draft.text == "changed during prompt" && draft.isDirty)
        delegate.noteQuitPrompt = { _ in true }
        #expect(delegate.applicationShouldTerminate(NSApplication.shared) == .terminateNow)
        #expect(draft.text == "changed during prompt")
    }

    @Test func normalQuitPreservesDraftUntilUserChoosesDiscard() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let source = base.appendingPathComponent("source.txt")
        try Data("source".utf8).write(to: source)
        let library = LibraryModel(root: base.appendingPathComponent("library"))
        let store = try await library.openLibrary()
        let first = try await store.importFile(at: source)
        let second = try await store.importFile(at: source)
        let firstDraft = library.noteDraft(for: first.id)
        let secondDraft = library.noteDraft(for: second.id)
        await firstDraft.load(id: first.id, model: library)
        await secondDraft.load(id: second.id, model: library)
        firstDraft.text = "Unsaved first note"
        secondDraft.text = "Unsaved second note"
        await secondDraft.save(id: second.id, model: library)
        #expect(library.hasUnsavedNotes)
        #expect(library.unsavedNotesSnapshot == [first.id: "Unsaved first note"])
        let earlierDrafts = library.unsavedNotesSnapshot
        firstDraft.text = "Edited during shutdown"
        #expect(library.unsavedNotesSnapshot != earlierDrafts)
        firstDraft.text = "Unsaved first note"
        let delegate = RecordingAppDelegate()
        delegate.library = library
        var prompts = 0
        delegate.noteQuitPrompt = { reason in
            if case .unsavedChanges = reason { prompts += 1 }
            return false
        }
        #expect(delegate.applicationShouldTerminate(NSApplication.shared) == .terminateCancel)
        #expect(prompts == 1)
        #expect(firstDraft.text == "Unsaved first note")
        delegate.noteQuitPrompt = { _ in true }
        #expect(delegate.applicationShouldTerminate(NSApplication.shared) == .terminateNow)
        #expect(firstDraft.text == "Unsaved first note")
        await firstDraft.save(id: first.id, model: library)
        #expect(!library.hasUnsavedNotes)
        delegate.noteQuitPrompt = { _ in Issue.record("A clean quit should not prompt"); return false }
        #expect(delegate.applicationShouldTerminate(NSApplication.shared) == .terminateNow)
    }

    @Test func noteOperationBlocksQuitEvenIfPromptWouldAllowIt() {
        let delegate = RecordingAppDelegate()
        var operations = 0
        delegate.noteQuitPrompt = { reason in
            if case .operationInProgress = reason { operations += 1 }
            return true
        }
        #expect(!delegate.mayQuitWithNotes(hasOperations: true, hasUnsavedNotes: true))
        #expect(operations == 1)
        #expect(delegate.mayQuitWithNotes(hasOperations: false, hasUnsavedNotes: true))
        #expect(delegate.mayQuitWithNotes(hasOperations: false, hasUnsavedNotes: false))
        var shutdownPrompt = false
        delegate.noteQuitPrompt = { reason in
            if case .changedDuringShutdown = reason { shutdownPrompt = true }
            return false
        }
        #expect(!delegate.mayQuitWithNotes(hasOperations: false, hasUnsavedNotes: true, changedDuringShutdown: true))
        #expect(shutdownPrompt)
    }
}
