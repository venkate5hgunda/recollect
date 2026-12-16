import Foundation
import RecollectCore
import Testing
@testable import RecollectApp

struct MediaFrameLinkTests {
    @Test func frameLinksSurviveSourcePackageRestoreAndMatchTheOriginalDigest() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let exports = base.appendingPathComponent("exports")
        try FileManager.default.createDirectory(at: exports, withIntermediateDirectories: true)
        let fixture = base.appendingPathComponent("original.txt")
        try Data("synthetic source".utf8).write(to: fixture)
        let library = try RecordingLibrary(root: base.appendingPathComponent("library"))
        let recording = try await library.importFile(at: fixture)
        let link = try #require(MediaFrameLink(seconds: 0.1475))
        let line = link.markdown(sha256: recording.sha256)
        #expect(link.milliseconds == 147)
        let bad = "- Screen frame at 00:20.000 <!-- recollect-frame \(recording.sha256) 20000 -->"
        let text = [line, line, bad].joined(separator: "\n")
        _ = try await library.saveNote(for: recording.id, text: text, expectedRevision: nil)

        let package = try await library.exportSourcePackage(for: recording.id, to: exports)
        let restored = try RecordingLibrary(root: base.appendingPathComponent("restored"))
        let copy = try await restored.importSourcePackage(at: package)
        let note = try #require(try await restored.note(for: copy.id))
        #expect(MediaFrameLink.saved(in: note.text, sha256: copy.sha256) == [link])
        #expect(MediaFrameLink.saved(in: note.text, sha256: String(repeating: "0", count: 64)).isEmpty)

        #expect(MediaFrameLink(seconds: .infinity) == nil)
        #expect(MediaFrameLink(seconds: -1) == nil)
    }
}
