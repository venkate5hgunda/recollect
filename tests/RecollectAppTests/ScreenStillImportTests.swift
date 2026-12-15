import Foundation
import Testing
@testable import RecollectApp

@MainActor
struct ScreenStillImportTests {
    @Test func aSavedScreenImageIsSelectedAndVerifiesAsAnOriginal() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("RecollectStill-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let library = LibraryModel(root: root)
        let png = try #require(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aX1sAAAAASUVORK5CYII="))
        try await library.importScreenStill(png)
        let recording = try #require(library.recordings.first)
        #expect(library.selectedID == recording.id)
        #expect(recording.originalFilename == "Screen Image.png")
        let original = try await library.verifiedOriginal(for: recording)
        #expect(try Data(contentsOf: original) == png)
        #expect(!library.isBusy)
    }
}
