import Foundation
import Testing
@testable import RecollectApp

@MainActor
struct DuplicateImportTests {
    @Test func matchingHashesRetainSeparateItemsAcrossReload() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("RecollectDuplicates-\(UUID())")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let firstFile = base.appendingPathComponent("first.txt")
        let secondFile = base.appendingPathComponent("second.txt")
        let otherFile = base.appendingPathComponent("different.txt")
        try Data("same".utf8).write(to: firstFile)
        try Data("same".utf8).write(to: secondFile)
        try Data("else".utf8).write(to: otherFile)
        let model = LibraryModel(root: base.appendingPathComponent("library"))
        let library = try await model.openLibrary()
        let first = try await library.importFile(at: firstFile)
        let second = try await library.importFile(at: secondFile)
        let other = try await library.importFile(at: otherFile)

        await model.refresh()
        #expect(model.matchingOriginals(for: first).map(\.id) == [second.id])
        #expect(model.matchingOriginals(for: second).map(\.id) == [first.id])
        #expect(model.matchingOriginals(for: other).isEmpty)
        #expect(model.recordings.count == 3)
        #expect(first.id != second.id)
        #expect(first.originalFilename != second.originalFilename)
        let firstOriginal = try await model.verifiedOriginal(for: first)
        let secondOriginal = try await model.verifiedOriginal(for: second)
        #expect(firstOriginal != secondOriginal)
        let reopened = LibraryModel(root: base.appendingPathComponent("library"))
        await reopened.refresh()
        #expect(reopened.matchingOriginals(for: first).map(\.id) == [second.id])
    }
}
