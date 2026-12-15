import Foundation
import RecollectCore

/// Saved notes keep bookmark labels readable as Markdown. The hidden marker binds each
/// seek to the recording ID that owns the note and stores the time without locale rounding.
struct MediaNoteBookmark: Equatable, Identifiable {
    static let maximumDisplayed = 50
    let milliseconds: Int64

    var id: Int64 { milliseconds }
    var seconds: Double { Double(milliseconds) / 1_000 }
    var label: String { LocalSpeechTime.label(milliseconds: milliseconds) }

    init?(seconds: Double) {
        let time = (seconds * 1_000).rounded(.down)
        guard time.isFinite, time >= 0, time < Double(Int64.max) else { return nil }
        milliseconds = Int64(time)
    }

    private init(milliseconds: Int64) { self.milliseconds = milliseconds }

    func markdown(for recordingID: UUID) -> String {
        "- Bookmark at \(label) <!-- recollect-bookmark \(recordingID.uuidString) \(milliseconds) -->"
    }

    func isSaved(in library: RecordingLibrary, for recordingID: UUID) async throws -> Bool {
        guard let note = try await library.note(for: recordingID) else { return false }
        return Self.saved(in: note.text, for: recordingID).contains(self)
    }

    static func saved(in text: String, for recordingID: UUID) -> [Self] {
        let prefix = "- Bookmark at "
        let marker = " <!-- recollect-bookmark \(recordingID.uuidString) "
        let suffix = " -->"
        var seen: Set<Int64> = []
        var bookmarks: [Self] = []
        for line in text.split(whereSeparator: \.isNewline) {
            guard line.hasPrefix(prefix), line.hasSuffix(suffix), let start = line.range(of: marker, options: .backwards),
                  let end = line.index(line.endIndex, offsetBy: -suffix.count, limitedBy: start.upperBound),
                  let value = Int64(line[start.upperBound..<end]), value >= 0,
                  seen.insert(value).inserted else { continue }
            bookmarks.append(Self(milliseconds: value))
            if bookmarks.count == maximumDisplayed { break }
        }
        return bookmarks
    }
}
