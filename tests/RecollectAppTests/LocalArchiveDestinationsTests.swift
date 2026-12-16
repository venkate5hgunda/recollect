import Foundation
import RecollectCore
import Testing
@testable import RecollectApp

@MainActor
struct LocalArchiveDestinationsTests {
    @Test func confirmedArchiveLocksToTheFolderAndRestoresVerifiedSourceBytes() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("RecollectArchive-\(UUID())")
        let suite = "RecollectArchiveTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            try? FileManager.default.removeItem(at: root)
            defaults.removePersistentDomain(forName: suite)
        }
        let archive = root.appendingPathComponent("archive", isDirectory: true)
        try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: true)
        let libraryRoot = root.appendingPathComponent("library")
        let library = try RecordingLibrary(root: libraryRoot)
        let source = root.appendingPathComponent("original.txt")
        let bytes = Data("synthetic meeting source".utf8)
        try bytes.write(to: source)
        let recording = try await library.importFile(at: source)
        let input = JobInput(assetID: recording.id, sha256: recording.sha256)
        let note = try await library.saveNote(for: recording.id, text: "Synthetic notes", expectedRevision: nil)

        let folder = try await library.testLocalArchiveFolder(archive)
        #expect(try FileManager.default.contentsOfDirectory(atPath: archive.path).isEmpty)
        let preferences = LocalArchiveDestinations(defaults: defaults)
        try preferences.save(name: "Meeting archive", folder: folder, reconnecting: nil)
        let reopened = LocalArchiveDestinations(defaults: defaults)
        let approved = try #require(reopened.destinations.first)
        #expect(reopened.current(approved))
        preferences.setEnabled(false, for: approved)
        #expect(!reopened.current(approved))
        let disabled = try #require(reopened.destinations.first)
        #expect(!reopened.current(disabled))
        preferences.setEnabled(true, for: disabled)
        #expect(!reopened.current(approved))
        let enabled = try #require(reopened.destinations.first)
        #expect(reopened.current(enabled))
        #expect(try await library.testLocalArchiveFolder(archive, expected: enabled.folder) == folder)

        let package = try await library.exportSourcePackage(for: input, to: enabled.folder)
        let receiver = try RecordingLibrary(root: root.appendingPathComponent("restored"))
        let restored = try await receiver.importSourcePackage(at: package)
        let restoredOriginal = try await receiver.verifiedOriginalURL(for: restored.id)
        #expect(try Data(contentsOf: restoredOriginal) == bytes)
        #expect(restored.id == recording.id)
        #expect(try await receiver.note(for: restored.id)?.text == note.text)

        let previousFolder = root.appendingPathComponent("previous")
        try FileManager.default.moveItem(at: archive, to: previousFolder)
        try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: false)
        await #expect(throws: RecordingLibraryError.archiveFolderChanged) {
            try await library.exportSourcePackage(for: input, to: enabled.folder)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: archive.path).isEmpty)
        let replacement = try await library.testLocalArchiveFolder(archive)
        try reopened.save(name: enabled.name, folder: replacement, reconnecting: enabled)
        #expect(!reopened.current(enabled))
        let reconnected = try #require(reopened.destinations.first)
        #expect(reconnected.id == enabled.id)
        let newCopy = try await library.exportSourcePackage(for: input, to: reconnected.folder)
        reopened.remove(reconnected)
        #expect(!preferences.current(reconnected))
        #expect(FileManager.default.fileExists(atPath: newCopy.path))
        #expect(FileManager.default.fileExists(atPath: previousFolder.appendingPathComponent(package.lastPathComponent).path))
        #expect(try await library.verifiedOriginalURL(for: recording.id).isFileURL)
    }
}
