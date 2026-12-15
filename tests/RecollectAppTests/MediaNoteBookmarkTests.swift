import Foundation
import Testing
@testable import RecollectApp

struct MediaNoteBookmarkTests {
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
