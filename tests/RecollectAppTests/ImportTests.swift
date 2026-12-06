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

    @Test func pickerReservesImportUntilItsOwnCompletion() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("RecollectPicker-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let folder = directory.appendingPathComponent("selected")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try Data("original".utf8).write(to: folder.appendingPathComponent("sample.txt"))
        let model = LibraryModel(root: directory.appendingPathComponent("library"))
        let recorder = ManualRecorder(library: model) { false }
        let first = try #require(model.beginImportSelection())
        #expect(model.isBusy && model.isChoosingImport && model.beginImportSelection() == nil)
        #expect(!model.importFolder(folder))
        recorder.start()
        #expect(recorder.phase == .idle)
        #expect(!model.finishImportSelection(UUID(), urls: [folder]))
        #expect(model.isBusy)
        #expect(!model.finishImportSelection(first, urls: []))
        #expect(!model.isBusy && !model.isChoosingImport)
        let second = try #require(model.beginImportSelection())
        #expect(!model.finishImportSelection(first, urls: [folder]))
        #expect(model.isBusy)
        #expect(model.finishImportSelection(second, urls: [folder]))
        #expect(!model.isChoosingImport)
        try await waitForImport(model)
        #expect(model.recordings.count == 1 && model.errorMessage == nil)
    }

    @Test func exportsSourcePackageAndReportsDestination() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("RecollectExportUI-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }
        let destination = directory.appendingPathComponent("destination")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let source = directory.appendingPathComponent("input.txt")
        try Data("source bytes".utf8).write(to: source)
        let model = LibraryModel(root: directory.appendingPathComponent("library"))
        #expect(model.importFiles([source]))
        try await waitForImport(model)
        let recording = try #require(model.recordings.first)
        #expect(model.exportSourcePackage(for: recording.id, to: destination))
        #expect(!model.exportSourcePackage(for: recording.id, to: destination))
        try await waitForImport(model)
        #expect(model.errorMessage == nil && model.exportMessage?.contains("not a complete report") == true)
        let entries = try FileManager.default.contentsOfDirectory(at: destination, includingPropertiesForKeys: nil)
        let package = try #require(entries.first)
        #expect(entries.count == 1 && model.exportMessage?.contains(package.lastPathComponent) == true)
        #expect(try Data(contentsOf: package.appendingPathComponent(recording.storedFilename)) == Data("source bytes".utf8))
        #expect(try Data(contentsOf: source) == Data("source bytes".utf8))
    }

    @Test func importsSourcePackageAsOneRecordingAndReportsConflict() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("RecollectRestoreUI-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }
        let destination = directory.appendingPathComponent("packages")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let source = directory.appendingPathComponent("input.txt")
        let bytes = Data("source bytes".utf8)
        try bytes.write(to: source)
        let sourceModel = LibraryModel(root: directory.appendingPathComponent("source-library"))
        #expect(sourceModel.importFiles([source]))
        try await waitForImport(sourceModel)
        let original = try #require(sourceModel.recordings.first)
        #expect(sourceModel.exportSourcePackage(for: original.id, to: destination))
        try await waitForImport(sourceModel)
        let entries = try FileManager.default.contentsOfDirectory(at: destination, includingPropertiesForKeys: nil)
        let package = try #require(entries.first)
        let target = LibraryModel(root: directory.appendingPathComponent("target-library"))
        let recorder = ManualRecorder(library: target) { false }
        #expect(target.importSourcePackage(at: package))
        #expect(!target.importSourcePackage(at: package))
        recorder.start()
        #expect(recorder.phase == .idle)
        try await waitForImport(target)
        let record = try #require(target.recordings.first)
        #expect(target.recordings.count == 1 && record.id == original.id && record.packageRestore != nil)
        #expect(target.selectedID == original.id && target.errorMessage == nil)
        let restored = try await target.verifiedOriginal(for: record)
        #expect(try Data(contentsOf: restored) == bytes)
        #expect(target.importSourcePackage(at: package))
        try await waitForImport(target)
        #expect(target.errorMessage?.contains("already uses this package's identity") == true)
        #expect(target.recordings == [record])
    }

    @Test func rejectsEmptyAndNonFileDropsWithoutStartingImport() {
        let model = LibraryModel()
        #expect(!model.importFiles([]))
        #expect(!model.importFiles([URL(string: "https://example.com/file")!]))
        #expect(!model.importFiles([URL(fileURLWithPath: "/tmp/example"), URL(string: "https://example.com/file")!]))
        #expect(!model.isBusy)
    }

    @Test func invalidItemDoesNotDiscardOtherFilesInTheSameImport() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("RecollectImport-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("valid.txt")
        let missing = directory.appendingPathComponent("missing.txt")
        try Data("preserve this".utf8).write(to: source)
        let model = LibraryModel(root: directory.appendingPathComponent("library"))

        #expect(model.importFiles([missing, source]))
        try await waitForImport(model)
        #expect(model.recordings.count == 1)
        #expect(model.recordings.first?.originalFilename == "valid.txt")
        #expect(model.errorMessage?.contains("missing.txt") == true)
        #expect(try Data(contentsOf: source) == Data("preserve this".utf8))
        await model.refresh()
        #expect(model.recordings.count == 1)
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
