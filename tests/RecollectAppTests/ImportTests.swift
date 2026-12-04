import Foundation
import Testing
@testable import RecollectApp

@MainActor
struct ImportTests {
    @Test func importAcceptsLocalFilesAndPreservesTheirBytes() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("RecollectImport-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("example.txt")
        let bytes = Data("An imported original".utf8)
        try bytes.write(to: source)
        let model = LibraryModel(root: directory.appendingPathComponent("library"))

        #expect(model.importFiles([source]))
        #expect(!model.importFiles([source])) // No overlapping import while the first is active.
        try await waitForImport(model)
        #expect(model.errorMessage == nil)
        let recording = try #require(model.recordings.first)
        #expect(model.recordings.count == 1)
        #expect(try Data(contentsOf: source) == bytes)
        let original = try await model.verifiedOriginal(for: recording)
        #expect(try Data(contentsOf: original) == bytes)
    }

    @Test func rejectsEmptyAndNonFileDropsWithoutStartingImport() {
        let model = LibraryModel()
        #expect(!model.importFiles([]))
        #expect(!model.importFiles([URL(string: "https://example.com/file")!]))
        #expect(!model.importFiles([URL(fileURLWithPath: "/tmp/example"), URL(string: "https://example.com/file")!]))
        #expect(!model.isBusy)
    }

    private func waitForImport(_ model: LibraryModel) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while model.isBusy && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        guard !model.isBusy else { throw ImportTimeout() }
    }
}

private struct ImportTimeout: Error {}
