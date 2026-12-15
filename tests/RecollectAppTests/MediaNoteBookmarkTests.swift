import Foundation
import RecollectCore
import Testing
@testable import RecollectApp

struct MediaNoteBookmarkTests {
    @Test func restoredBookmarksFollowTheCurrentSavedNote() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let exports = base.appendingPathComponent("exports")
        try FileManager.default.createDirectory(at: exports, withIntermediateDirectories: true)
        let input = base.appendingPathComponent("original.txt")
        try Data("synthetic original".utf8).write(to: input)
        let library = try RecordingLibrary(root: base.appendingPathComponent("library"))
        let recording = try await library.importFile(at: input)
        let bookmark = try #require(MediaNoteBookmark(seconds: 42.5674))
        #expect(try await bookmark.isSaved(in: library, for: recording.id) == false)

        _ = try await library.saveNote(for: recording.id, text: bookmark.markdown(for: recording.id), expectedRevision: nil)
        let package = try await library.exportSourcePackage(for: recording.id, to: exports)
        let restoredRoot = base.appendingPathComponent("restored")
        let restored = try RecordingLibrary(root: restoredRoot)
        let copy = try await restored.importSourcePackage(at: package)
        #expect(copy.id == recording.id)
        #expect(try await bookmark.isSaved(in: restored, for: copy.id))

        let otherWindow = try RecordingLibrary(root: restoredRoot)
        let revision = try #require(try await otherWindow.note(for: copy.id)).revision
        _ = try await otherWindow.saveNote(for: copy.id, text: "Bookmark removed", expectedRevision: revision)
        #expect(try await bookmark.isSaved(in: restored, for: copy.id) == false)
    }

    @Test func bookmarksKeepPreciseTimestampsAndBelongToTheirOriginalRecording() throws {
        let recording = UUID()
        let first = try #require(MediaNoteBookmark(seconds: 7.0011))
        let second = try #require(MediaNoteBookmark(seconds: 42.5674))
        #expect(first.milliseconds == 7_001 && first.label == "00:07.001")
        #expect(second.milliseconds == 42_567 && second.label == "00:42.567")
        let markdown = [
            first.markdown(for: recording), first.markdown(for: recording),
            second.markdown(for: UUID()), second.markdown(for: recording),
            "- Bookmark at 00:00.123 <!-- recollect-bookmark \(recording.uuidString) invalid -->",
            "Ordinary note text"
        ].joined(separator: "\r\n")
        #expect(MediaNoteBookmark.saved(in: markdown, for: recording) == [first, second])
        #expect(MediaNoteBookmark.saved(in: markdown, for: UUID()).isEmpty)
        #expect(MediaNoteBookmark(seconds: .infinity) == nil)
        #expect(MediaNoteBookmark(seconds: -1) == nil)
    }
}
