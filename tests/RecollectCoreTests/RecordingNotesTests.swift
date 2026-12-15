import Foundation
import Testing
@testable import RecollectCore

struct RecordingNotesTests {
    @Test func savedNoteSearchUsesCanonicalRevisionsAndReportsUnreadableCandidates() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let source = base.appendingPathComponent("input.txt")
        try Data("term in original only".utf8).write(to: source)
        let root = base.appendingPathComponent("library")
        let library = try RecordingLibrary(root: root)
        let recording = try await library.importFile(at: source)
        let initial = try await library.searchSavedNotes("term", in: [recording.id])
        #expect(initial.recordingIDs.isEmpty && initial.unreadableCount == 0)
        let first = try await library.saveNote(for: recording.id, text: "Review project MINT", expectedRevision: nil)
        let reopened = try RecordingLibrary(root: root)
        let matched = try await reopened.searchSavedNotes("  project mint  ", in: [UUID(), recording.id])
        #expect(matched.recordingIDs == [recording.id])
        #expect(matched.unreadableCount == 1 && !matched.limited)
        _ = try await library.saveNote(for: recording.id, text: "Review project Cedar", expectedRevision: first.revision)
        #expect(try await reopened.searchSavedNotes("mint", in: [recording.id]).recordingIDs.isEmpty)
        let tooLong = String(repeating: "x", count: SavedNoteMatches.maximumQueryBytes + 1)
        await #expect(throws: RecordingNotesError.searchTooLong) {
            try await library.searchSavedNotes(tooLong, in: [recording.id])
        }
    }

    @Test func revisionsPersistAndRejectStaleEdits() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let source = base.appendingPathComponent("input.txt")
        try Data("original".utf8).write(to: source)
        let root = base.appendingPathComponent("library")
        let first = try RecordingLibrary(root: root)
        let recording = try await first.importFile(at: source)
        let second = try RecordingLibrary(root: root)
        #expect(try await first.note(for: recording.id) == nil)
        let saved = try await first.saveNote(for: recording.id, text: "First\nline", expectedRevision: nil)
        #expect(try await second.note(for: recording.id) == saved)
        let updated = try await second.saveNote(for: recording.id, text: "Updated", expectedRevision: saved.revision)
        await #expect(throws: RecordingNotesError.conflict) {
            try await first.saveNote(for: recording.id, text: "Stale", expectedRevision: saved.revision)
        }
        #expect(try await first.note(for: recording.id) == updated)
        #expect(try Data(contentsOf: source) == Data("original".utf8))
        let reopened = try RecordingLibrary(root: root)
        #expect(try await reopened.note(for: recording.id) == updated)
    }

    @Test func invalidOrOversizedNotesDoNotOverwriteExistingData() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let source = base.appendingPathComponent("input.txt")
        try Data("original".utf8).write(to: source)
        let root = base.appendingPathComponent("library")
        let library = try RecordingLibrary(root: root)
        let recording = try await library.importFile(at: source)
        let saved = try await library.saveNote(for: recording.id, text: "keep", expectedRevision: nil)
        await #expect(throws: RecordingNotesError.tooLarge) {
            try await library.saveNote(for: recording.id, text: String(repeating: "x", count: 65_537), expectedRevision: saved.revision)
        }
        #expect(try await library.note(for: recording.id) == saved)
        let noteURL = root.appendingPathComponent("Sessions").appendingPathComponent(recording.id.uuidString).appendingPathComponent("note.json")
        let invalid = Data("{invalid".utf8)
        try invalid.write(to: noteURL)
        await #expect(throws: RecordingNotesError.invalidNote) { try await library.note(for: recording.id) }
        await #expect(throws: RecordingNotesError.invalidNote) {
            try await library.saveNote(for: recording.id, text: "replacement", expectedRevision: saved.revision)
        }
        #expect(try Data(contentsOf: noteURL) == invalid)
    }
    @Test func markdownExportReusesIdenticalBytesAndPreservesDestinationEdits() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let source = base.appendingPathComponent("meeting.txt")
        try Data("local original".utf8).write(to: source)
        let libraryRoot = base.appendingPathComponent("library")
        let vault = base.appendingPathComponent("vault")
        try FileManager.default.createDirectory(at: vault, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let library = try RecordingLibrary(root: libraryRoot)
        let recording = try await library.importFile(at: source)
        let markdown = "# Follow-up\n- Send the summary.\n"
        let first = try await library.saveNote(for: recording.id, text: markdown, expectedRevision: nil)

        let saved = try await library.exportSavedNote(for: recording.id, revision: first.revision, to: vault)
        #expect(!saved.reused)
        #expect(try Data(contentsOf: saved.url) == Data(markdown.utf8))
        let retry = try await library.exportSavedNote(for: recording.id, revision: first.revision, to: vault)
        #expect(retry.reused && retry.url == saved.url)
        let edited = Data("# Edited in Obsidian\n".utf8)
        try edited.write(to: saved.url)
        await #expect(throws: RecordingLibraryError.exportConflict) {
            try await library.exportSavedNote(for: recording.id, revision: first.revision, to: vault)
        }
        #expect(try Data(contentsOf: saved.url) == edited)
        #expect(try FileManager.default.contentsOfDirectory(atPath: vault.path) == [saved.url.lastPathComponent])

        let second = try await library.saveNote(for: recording.id, text: "# Revised", expectedRevision: first.revision)
        await #expect(throws: RecordingNotesError.exportRevisionChanged) {
            try await library.exportSavedNote(for: recording.id, revision: first.revision, to: vault)
        }
        await #expect(throws: RecordingLibraryError.exportDestinationInsideLibrary) {
            try await library.exportSavedNote(for: recording.id, revision: second.revision, to: libraryRoot)
        }
        let revised = try await library.exportSavedNote(for: recording.id, revision: second.revision, to: vault)
        #expect(revised.url != saved.url && !revised.reused)
        #expect(try Data(contentsOf: revised.url) == Data("# Revised".utf8))
        #expect(try Data(contentsOf: saved.url) == edited)
    }

}
