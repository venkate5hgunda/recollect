import Foundation
import Testing
@testable import RecollectApp

@MainActor
struct FolderImportTests {
    @Test func mixedFilesAndFoldersUseTheSameImportFlow() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("RecollectFolder-\(UUID())")
        let folder = base.appendingPathComponent("selected")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let direct = base.appendingPathComponent("direct.txt")
        try Data("direct".utf8).write(to: direct)
        try Data("nested".utf8).write(to: folder.appendingPathComponent("nested.txt"))
        let model = LibraryModel(root: base.appendingPathComponent("library"))

        #expect(model.importFiles([direct, folder]))
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while model.isBusy && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        guard !model.isBusy else { throw FolderImportTimeout() }
        #expect(Set(model.recordings.map(\.originalFilename)) == ["direct.txt", "nested.txt"])
        #expect(model.errorMessage == nil)
    }

    @Test func folderImportReportsOmissionsAndShowsCommittedFiles() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("RecollectFolder-\(UUID())")
        let folder = base.appendingPathComponent("selected")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let source = folder.appendingPathComponent("file.txt")
        try Data("source".utf8).write(to: source)
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("link"), withDestinationURL: source)
        let model = LibraryModel(root: base.appendingPathComponent("library"))

        #expect(model.importFolder(folder))
        #expect(!model.importFolder(folder))
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while model.isBusy && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        guard !model.isBusy else { throw FolderImportTimeout() }
        #expect(model.recordings.count == 1)
        #expect(model.recordings.first?.originalFilename == "file.txt")
        #expect(model.errorMessage?.contains("link") == true)
        #expect(try Data(contentsOf: source) == Data("source".utf8))
        #expect(!model.importFolder(URL(string: "https://example.com")!))
    }
}

private struct FolderImportTimeout: Error {}
