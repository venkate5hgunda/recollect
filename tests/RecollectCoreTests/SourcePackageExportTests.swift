import Darwin
import Foundation
import Testing
@testable import RecollectCore

struct SourcePackageExportTests {
    @Test func exportsChecksummedNotesAndDoesNotSilentlyOmitInvalidNotes() async throws {
        let fixture = try ExportFixture()
        defer { fixture.remove() }
        let library = try RecordingLibrary(root: fixture.library)
        let recording = try await library.importFile(at: fixture.source(Data("original".utf8)))
        _ = try await library.saveNote(for: recording.id, text: "Saved note", expectedRevision: nil)
        let package = try await library.exportSourcePackage(for: recording.id, to: fixture.destination)
        #expect(try fixture.verifyChecksums(package) == 0)
        let note = fixture.library.appendingPathComponent("Sessions").appendingPathComponent(recording.id.uuidString).appendingPathComponent("note.json")
        try Data("invalid".utf8).write(to: note)
        await #expect(throws: RecordingNotesError.invalidNote) {
            try await library.exportSourcePackage(for: recording.id, to: fixture.destination)
        }
        #expect(try fixture.destinationEntries() == [package.lastPathComponent])
    }

    @Test func exportsVerifiedBytesAndRestorableManifestWithoutChangingOriginal() async throws {
        let fixture = try ExportFixture()
        defer { fixture.remove() }
        let bytes = Data(repeating: 0x42, count: 1_048_700)
        let source = try fixture.source(bytes)
        let library = try RecordingLibrary(root: fixture.library)
        let recording = try await library.importFile(at: source)
        let package = try await library.exportSourcePackage(for: recording.id, to: fixture.destination)
        let original = package.appendingPathComponent(recording.storedFilename)
        #expect(try Data(contentsOf: original) == bytes)
        #expect(try Data(contentsOf: source) == bytes)
        #expect(try fixture.verifyChecksums(package) == 0)
        let manifestURL = package.appendingPathComponent("manifest.json")
        let manifestBytes = try Data(contentsOf: manifestURL)
        let manifest = try #require(JSONSerialization.jsonObject(with: manifestBytes) as? [String: Any])
        let exported = try #require(manifest["recording"] as? [String: Any])
        #expect(manifest["schemaVersion"] as? Int == 1)
        #expect(exported["id"] as? String == recording.id.uuidString)
        #expect(exported["sha256"] as? String == recording.sha256)
        let destinationAttributes = try FileManager.default.attributesOfItem(atPath: package.path)
        #expect((destinationAttributes[.posixPermissions] as? NSNumber)?.intValue == 0o700)

        // The source package is not a complete report; its manifest and source can be restored
        // into the current library layout without altering the exported package.
        let restoredRoot = fixture.base.appendingPathComponent("restored")
        let restored = try RecordingLibrary(root: restoredRoot)
        let session = restoredRoot.appendingPathComponent("Sessions").appendingPathComponent(recording.id.uuidString)
        try FileManager.default.copyItem(at: package, to: session)
        let snapshot = try await restored.load()
        #expect(snapshot.recordings == [recording])
        let restoredOriginal = try await restored.verifiedOriginalURL(for: recording.id)
        #expect(try Data(contentsOf: restoredOriginal) == bytes)
        // A valid JSON edit still changes the manifest checksum; source tampering is also detected.
        try (manifestBytes + Data(" ".utf8)).write(to: manifestURL)
        #expect(try fixture.verifyChecksums(package) != 0)
        try manifestBytes.write(to: manifestURL)
        try Data("changed".utf8).write(to: original)
        #expect(try fixture.verifyChecksums(package) != 0)
    }

    @Test func refusesCollisionAndLeavesExistingPackageUntouched() async throws {
        let fixture = try ExportFixture()
        defer { fixture.remove() }
        let library = try RecordingLibrary(root: fixture.library)
        let recording = try await library.importFile(at: fixture.source(Data("original".utf8)))
        let exportID = UUID()
        let package = try await library.exportSourcePackageForTesting(for: recording.id, to: fixture.destination, exportID: exportID)
        let marker = package.appendingPathComponent("human-edit.txt")
        try Data("keep".utf8).write(to: marker)
        await #expect(throws: RecordingLibraryError.exportConflict) {
            try await library.exportSourcePackageForTesting(for: recording.id, to: fixture.destination, exportID: exportID)
        }
        #expect(try Data(contentsOf: marker) == Data("keep".utf8))
        #expect(try fixture.destinationEntries() == [package.lastPathComponent])
    }

    @Test func archiveReusesMatchingBytesAndPreservesConflictingRevisions() async throws {
        let fixture = try ExportFixture()
        defer { fixture.remove() }
        let bytes = Data(repeating: 0x42, count: 1_048_700)
        let library = try RecordingLibrary(root: fixture.library)
        let other = try RecordingLibrary(root: fixture.library)
        let recording = try await library.importFile(at: fixture.source(bytes))
        let input = JobInput(assetID: recording.id, sha256: recording.sha256)
        let folder = try await library.testLocalArchiveFolder(fixture.destination)
        async let firstCopy = library.mirrorSourcePackage(for: input, to: folder)
        async let concurrentCopy = other.mirrorSourcePackage(for: input, to: folder)
        let (first, concurrent) = try await (firstCopy, concurrentCopy)
        #expect(first.url == concurrent.url)
        #expect(first.reused != concurrent.reused)
        #expect(try fixture.destinationEntries() == [first.url.lastPathComponent])

        let unlistedNote = first.url.appendingPathComponent("notes.md")
        try Data("Destination annotation".utf8).write(to: unlistedNote)
        await #expect(throws: RecordingLibraryError.exportConflict) {
            try await library.mirrorSourcePackage(for: input, to: folder)
        }
        #expect(try Data(contentsOf: unlistedNote) == Data("Destination annotation".utf8))

        let note = try await library.saveNote(for: recording.id, text: "Library note", expectedRevision: nil)
        let revision = try await library.mirrorSourcePackage(for: input, to: folder)
        #expect(revision.url != first.url && !revision.reused)
        _ = try await library.saveNote(for: recording.id, text: note.text, expectedRevision: note.revision)
        let identical = try await other.mirrorSourcePackage(for: input, to: folder)
        #expect(identical.url == revision.url && identical.reused)

        let archivedOriginal = revision.url.appendingPathComponent(recording.storedFilename)
        let corrupted = Data(repeating: 0x41, count: bytes.count)
        try corrupted.write(to: archivedOriginal)
        await #expect(throws: RecordingLibraryError.exportConflict) {
            try await library.mirrorSourcePackage(for: input, to: folder)
        }
        #expect(try Data(contentsOf: archivedOriginal) == corrupted)
        #expect(try fixture.destinationEntries().count == 2)
        try bytes.write(to: archivedOriginal)

        let original = try await library.verifiedOriginalURL(for: input.assetID)
        try corrupted.write(to: original)
        await #expect(throws: RecordingLibraryError.integrityCheckFailed) {
            try await other.mirrorSourcePackage(for: input, to: folder)
        }
        #expect(try Data(contentsOf: archivedOriginal) == bytes)
    }

    @Test func rejectsChangedOriginalAndUnsafeDestinations() async throws {
        let fixture = try ExportFixture()
        defer { fixture.remove() }
        let library = try RecordingLibrary(root: fixture.library)
        let recording = try await library.importFile(at: fixture.source(Data("original".utf8)))
        let saved = try await library.verifiedOriginalURL(for: recording.id)
        try Data("tampered".utf8).write(to: saved)
        await #expect(throws: RecordingLibraryError.integrityCheckFailed) {
            try await library.exportSourcePackage(for: recording.id, to: fixture.destination)
        }
        #expect(try fixture.destinationEntries().isEmpty)
        await #expect(throws: RecordingLibraryError.exportDestinationInsideLibrary) {
            try await library.exportSourcePackage(for: recording.id, to: fixture.library)
        }
        let link = fixture.base.appendingPathComponent("destination-link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: fixture.destination)
        await #expect(throws: RecordingLibraryError.exportDestinationUnavailable) {
            try await library.exportSourcePackage(for: recording.id, to: link)
        }
        #expect(chmod(fixture.destination.path, 0o777) == 0)
        await #expect(throws: RecordingLibraryError.exportDestinationUnavailable) {
            try await library.exportSourcePackage(for: recording.id, to: fixture.destination)
        }
    }

    @Test func jobFenceDuringPackageCopyPreventsPublication() async throws {
        let fixture = try ExportFixture()
        defer { fixture.remove() }
        let library = try RecordingLibrary(root: fixture.library)
        let recording = try await library.importFile(at: fixture.source(Data(repeating: 0x41, count: 1_048_700)))
        let input = JobInput(assetID: recording.id, sha256: recording.sha256)
        let jobs = try JobStore(root: fixture.library.appendingPathComponent("Jobs"))
        await #expect(throws: RecordingLibraryError.exportFailed) {
            try await library.exportSourcePackageForTesting(for: recording.id, to: fixture.destination, exportID: UUID(), afterFirstWrite: {
                let committed = DispatchSemaphore(value: 0)
                Task.detached {
                    defer { committed.signal() }
                    _ = try? await jobs.beginSourceDeletionFence(input)
                }
                _ = committed.wait(timeout: .now() + 5)
            })
        }
        #expect(try await jobs.sourceDeletionFences(for: [recording.id]) == [input])
        #expect(try fixture.destinationEntries().isEmpty)
    }

    @Test func stagedDeletionPreventsPackagePublication() async throws {
        let fixture = try ExportFixture()
        defer { fixture.remove() }
        let library = try RecordingLibrary(root: fixture.library)
        let recording = try await library.importFile(at: fixture.source(Data(repeating: 0x41, count: 1_048_700)))
        let marker = fixture.library.appendingPathComponent("Sessions/.source-delete-\(recording.id.uuidString)")
        await #expect(throws: RecordingLibraryError.exportFailed) {
            try await library.exportSourcePackageForTesting(for: recording.id, to: fixture.destination, exportID: UUID(), afterFirstWrite: {
                _ = mkdir(marker.path, 0o700)
            })
        }
        #expect(FileManager.default.fileExists(atPath: marker.path))
        #expect(try fixture.destinationEntries().isEmpty)
    }

    @Test func cancellationAndSourceReplacementLeaveNoPackage() async throws {
        let fixture = try ExportFixture()
        defer { fixture.remove() }
        let bytes = Data(repeating: 0x41, count: 1_048_700)
        let library = try RecordingLibrary(root: fixture.library)
        let recording = try await library.importFile(at: fixture.source(bytes))
        let saved = try await library.verifiedOriginalURL(for: recording.id)
        let cancelled = Task {
            try await library.exportSourcePackageForTesting(for: recording.id, to: fixture.destination, exportID: UUID(), afterFirstWrite: {
                withUnsafeCurrentTask { $0?.cancel() }
            })
        }
        await #expect(throws: CancellationError.self) { try await cancelled.value }
        #expect(try fixture.destinationEntries().isEmpty)
        #expect(try Data(contentsOf: saved) == bytes)
        let replacement = Data("replacement".utf8)
        await #expect(throws: RecordingLibraryError.integrityCheckFailed) {
            try await library.exportSourcePackageForTesting(for: recording.id, to: fixture.destination, exportID: UUID(), afterFirstWrite: {
                try? replacement.write(to: saved, options: .atomic)
            })
        }
        #expect(try Data(contentsOf: saved) == replacement)
        #expect(try fixture.destinationEntries().isEmpty)
    }
}

private struct ExportFixture {
    let base: URL
    var library: URL { base.appendingPathComponent("library") }
    var destination: URL { base.appendingPathComponent("destination") }
    init() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("RecollectExport-\(UUID())")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    }
    func source(_ bytes: Data) throws -> URL {
        let url = base.appendingPathComponent("input.wav")
        try bytes.write(to: url)
        return url
    }
    func destinationEntries() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: destination.path).sorted() }
    func verifyChecksums(_ package: URL) throws -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/shasum")
        process.currentDirectoryURL = package
        process.arguments = ["-a", "256", "-c", "SHA256SUMS.txt"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
    }
    func remove() { try? FileManager.default.removeItem(at: base) }
}
