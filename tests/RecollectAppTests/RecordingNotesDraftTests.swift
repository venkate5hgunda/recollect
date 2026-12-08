import Foundation
import Testing
@testable import RecollectApp

@MainActor
struct RecordingNotesDraftTests {
    @Test func draftsSurviveSelectionAndConflictsPreserveText() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let source = base.appendingPathComponent("source.txt")
        try Data("source".utf8).write(to: source)
        let model = LibraryModel(root: base.appendingPathComponent("library"))
        let store = try await model.openLibrary()
        let first = try await store.importFile(at: source)
        let second = try await store.importFile(at: source)
        let draft = model.noteDraft(for: first.id)
        await draft.load(id: first.id, model: model)
        draft.text = "My unsaved notes"
        model.selectedID = second.id
        #expect(model.noteDraft(for: first.id).text == "My unsaved notes")
        await draft.save(id: first.id, model: model)
        #expect(!draft.isDirty)
        let saved = try await store.note(for: first.id)
        #expect(saved?.text == "My unsaved notes")
        _ = try await store.saveNote(for: first.id, text: "Other editor", expectedRevision: saved?.revision)
        draft.text = "Keep my draft"
        await draft.save(id: first.id, model: model)
        #expect(draft.isDirty)
        #expect(draft.text == "Keep my draft")
        #expect(draft.message != nil)
        #expect(try await store.note(for: first.id)?.text == "Other editor")
    }
}
