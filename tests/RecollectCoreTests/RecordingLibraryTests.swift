import CryptoKit
import Darwin
import Foundation
import Testing
@testable import RecollectCore

struct RecordingLibraryTests {
    @Test func confirmedLocalDeletionVerifiesIdentityAndResumesFromFence() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let media = try fixture.source("private.txt", bytes: Data("private".utf8))
        let library = try RecordingLibrary(root: fixture.root)
        let first = try await library.importFile(at: media)
        let duplicate = try await library.importFile(at: media)
        let input = JobInput(assetID: first.id, sha256: first.sha256)
        let wrong = JobInput(assetID: first.id, sha256: String(repeating: "0", count: 64))
        let jobs = try JobStore(root: fixture.root.appendingPathComponent("Jobs"))
        await #expect(throws: RecordingLibraryError.sourceDeletionBlocked) { try await library.requestLocalSourceDeletion(wrong) }
        #expect(try await jobs.sourceDeletionFences(for: [first.id]).isEmpty)
        #expect(try await library.load().recordings.count == 2)
        // A crashed capture can leave a second local bundle at the same source identity.
        let pending = fixture.root.appendingPathComponent("PendingCaptures/\(first.id.uuidString)")
        try FileManager.default.createDirectory(at: pending, withIntermediateDirectories: true)
        let pendingMedia = pending.appendingPathComponent("microphone.caf")
        try Data("unresolved capture bytes".utf8).write(to: pendingMedia)
        await #expect(throws: RecordingLibraryError.sourceDeletionPendingCapture) { try await library.requestLocalSourceDeletion(input) }
        #expect(try await jobs.sourceDeletionFences(for: [first.id]).isEmpty)
        #expect(try Data(contentsOf: pendingMedia) == Data("unresolved capture bytes".utf8))
        try FileManager.default.removeItem(at: pending)
        await #expect(throws: CancellationError.self) {
            try await library.requestLocalSourceDeletion(input, afterFence: { throw CancellationError() })
        }
        let reopened = try RecordingLibrary(root: fixture.root)
        #expect(FileManager.default.fileExists(atPath: fixture.manifest(first.id).path))
        #expect(try await reopened.load().pendingSourceDeletions == [input])
        #expect(try await reopened.load().recordings.map(\.id) == [duplicate.id])
        try FileManager.default.createDirectory(at: pending, withIntermediateDirectories: true)
        try Data("unresolved capture bytes".utf8).write(to: pendingMedia)
        await #expect(throws: RecordingLibraryError.sourceDeletionPendingCapture) { try await reopened.resumeLocalSourceDeletion(input) }
        #expect(try await reopened.load().pendingSourceDeletions == [input])
        #expect(try Data(contentsOf: pendingMedia) == Data("unresolved capture bytes".utf8))
        try FileManager.default.removeItem(at: pending)
        try await reopened.requestLocalSourceDeletion(input)
        try await reopened.requestLocalSourceDeletion(input)
        #expect(try await reopened.load().pendingSourceDeletions.isEmpty)
        #expect(try await reopened.load().recordings.map(\.id) == [duplicate.id])
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.session(first.id).path) == ["deleted-source.json"])
    }

    @Test func jobOnlyDeletionFenceBlocksIndependentLibraryConsumersAndRestore() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let bytes = Data("private".utf8)
        let original = try fixture.source("private.txt", bytes: bytes)
        let library = try RecordingLibrary(root: fixture.root)
        let recording = try await library.importFile(at: original)
        let duplicate = try await library.importFile(at: original)
        let source = JobInput(assetID: recording.id, sha256: recording.sha256)
        let note = try await library.saveNote(for: recording.id, text: "private note", expectedRevision: nil)
        let exports = fixture.base.appendingPathComponent("exports")
        try FileManager.default.createDirectory(at: exports, withIntermediateDirectories: false)
        let package = try await library.exportSourcePackage(for: recording.id, to: exports)
        let jobRoot = fixture.root.appendingPathComponent("Jobs")
        #expect(!FileManager.default.fileExists(atPath: jobRoot.path))
        let independent = try RecordingLibrary(root: fixture.root)
        #expect(try await independent.verifiedJobInput(source) == bytes)
        let jobs = try JobStore(root: jobRoot)
        #expect(try await jobs.beginSourceDeletionFence(source))

        let hidden = try await independent.load()
        #expect(hidden.recordings.map(\.id) == [duplicate.id])
        #expect(hidden.deletedSourceIDs == [recording.id])
        #expect(hidden.pendingSourceDeletions == [source])
        #expect(try Data(contentsOf: fixture.session(recording.id).appendingPathComponent(recording.storedFilename)) == bytes)
        await #expect(throws: RecordingLibraryError.recordingNotFound) { try await independent.verifiedOriginalURL(for: recording.id) }
        await #expect(throws: RecordingLibraryError.recordingNotFound) { try await independent.verifiedJobInput(source) }
        await #expect(throws: RecordingLibraryError.integrityCheckFailed) { try await independent.verifiedFileJobInput(source) }
        await #expect(throws: RecordingNotesError.unavailable) { try await independent.note(for: recording.id) }
        await #expect(throws: RecordingNotesError.unavailable) {
            try await independent.saveNote(for: recording.id, text: "stale edit", expectedRevision: note.revision)
        }
        await #expect(throws: RecordingOrganizationError.unavailable) {
            try await independent.saveOrganization(for: recording.id, project: "private", tags: [], expectedRevision: nil)
        }
        await #expect(throws: RecordingNotesError.unavailable) {
            try await independent.exportSourcePackage(for: recording.id, to: exports)
        }
        await #expect(throws: RecordingNotesError.unavailable) {
            try await independent.exportSavedNote(for: recording.id, revision: note.revision, to: exports)
        }
        await #expect(throws: RecordingNotesError.unavailable) {
            try await independent.exportLocalSummary(for: source, revision: UUID(), json: Data("{}".utf8), to: exports)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: exports.path).count == 1)
        #expect(try await independent.verifiedJobInput(JobInput(assetID: duplicate.id, sha256: duplicate.sha256)) == bytes)

        // Even if the source directory is unavailable, its fence reserves the identity and
        // remains visible to recovery rather than permitting a package to resurrect it.
        let detached = fixture.base.appendingPathComponent("detached")
        try FileManager.default.moveItem(at: fixture.session(recording.id), to: detached)
        #expect(try await independent.load().pendingSourceDeletions == [source])
        await #expect(throws: RecordingLibraryError.sourcePackageConflict) { try await independent.importSourcePackage(at: package) }
        #expect(!FileManager.default.fileExists(atPath: fixture.session(recording.id).path))
        #expect(try Data(contentsOf: detached.appendingPathComponent(recording.storedFilename)) == bytes)
    }

    @Test func unrecognizedJobStorePreventsAccessWithoutChangingItsFiles() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let library = try RecordingLibrary(root: fixture.root)
        let source = try await library.importFile(at: fixture.source("private.txt", bytes: Data("private".utf8)))
        let jobs = fixture.root.appendingPathComponent("Jobs")
        try FileManager.default.createDirectory(at: jobs, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let database = jobs.appendingPathComponent("jobs.sqlite")
        let invalid = Data("unrecognized database".utf8)
        try invalid.write(to: database)
        #expect(chmod(database.path, 0o600) == 0)
        await #expect(throws: RecordingLibraryError.sourceDeletionStateUnavailable) { try await library.load() }
        await #expect(throws: RecordingLibraryError.sourceDeletionStateUnavailable) { try await library.verifiedOriginalURL(for: source.id) }
        #expect(try Data(contentsOf: database) == invalid)
        #expect(try FileManager.default.contentsOfDirectory(atPath: jobs.path) == ["jobs.sqlite"])
        #expect(FileManager.default.fileExists(atPath: fixture.manifest(source.id).path))
    }

    @Test func fencedSourceDeletionResumesAfterQuarantineAndReservesIdentity() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let original = try fixture.source("private.txt", bytes: Data("private".utf8))
        let library = try RecordingLibrary(root: fixture.root)
        let recording = try await library.importFile(at: original)
        let duplicate = try await library.importFile(at: original)
        let source = JobInput(assetID: recording.id, sha256: recording.sha256)
        _ = try await library.saveNote(for: recording.id, text: "private note", expectedRevision: nil)
        let exports = fixture.base.appendingPathComponent("exports")
        try FileManager.default.createDirectory(at: exports, withIntermediateDirectories: false)
        let package = try await library.exportSourcePackage(for: recording.id, to: exports)
        let jobs = try JobStore(root: fixture.root.appendingPathComponent("Jobs"))

        await #expect(throws: JobStoreError.invalidQuery) { try await library.purgeFencedLocalSource(source) }
        #expect(try await library.load().recordings.count == 2)
        #expect(try await jobs.beginSourceDeletionFence(source))
        await #expect(throws: CancellationError.self) {
            try await library.purgeFencedLocalSource(source, afterQuarantine: { throw CancellationError() })
        }

        let reopened = try RecordingLibrary(root: fixture.root)
        let quarantined = fixture.sessions.appendingPathComponent(".source-delete-\(recording.id.uuidString)")
        let hidden = try await reopened.load()
        #expect(hidden.recordings.map(\.id) == [duplicate.id])
        #expect(hidden.issues.contains { $0.id == recording.id.uuidString })
        #expect(hidden.deletedSourceIDs == [recording.id])
        #expect(hidden.pendingSourceDeletions == [source])
        #expect(FileManager.default.fileExists(atPath: quarantined.appendingPathComponent(recording.storedFilename).path))
        await #expect(throws: RecordingLibraryError.sourcePackageConflict) {
            try await reopened.importSourcePackage(at: package)
        }
        await #expect(throws: RecordingLibraryError.invalidManifest) {
            _ = try await reopened.verifiedOriginalURL(for: recording.id)
        }
        // Simulate a durable staged marker with the original still at its canonical path.
        #expect(renameatx_np(AT_FDCWD, fixture.session(recording.id).path, AT_FDCWD, quarantined.path,
                             UInt32(RENAME_SWAP)) == 0)
        let staged = try await reopened.load()
        #expect(staged.recordings.map(\.id) == [duplicate.id])
        #expect(staged.pendingSourceDeletions == [source])
        await #expect(throws: RecordingLibraryError.recordingNotFound) {
            _ = try await reopened.verifiedOriginalURL(for: recording.id)
        }
        await #expect(throws: RecordingNotesError.unavailable) {
            _ = try await reopened.note(for: recording.id)
        }
        await #expect(throws: CancellationError.self) {
            try await reopened.purgeFencedLocalSource(source, afterQuarantine: { throw CancellationError() })
        }
        // Simulate an interruption after the original was unlinked but before the manifest.
        try FileManager.default.removeItem(at: quarantined.appendingPathComponent(recording.storedFilename))
        try await reopened.purgeFencedLocalSource(source)
        try await reopened.purgeFencedLocalSource(source)
        #expect(!FileManager.default.fileExists(atPath: quarantined.path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.session(recording.id).path) == ["deleted-source.json"])
        #expect(try await reopened.load().issues.isEmpty)
        #expect(try await reopened.load().pendingSourceDeletions.isEmpty)
        #expect(try await reopened.verifiedOriginalURL(for: duplicate.id).isFileURL)
        #expect(try Data(contentsOf: original) == Data("private".utf8))
        await #expect(throws: RecordingLibraryError.sourcePackageConflict) {
            try await reopened.importSourcePackage(at: package)
        }
    }

    @Test func fencedSourceDeletionPreservesUnexpectedMembersAndChangedOriginal() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let library = try RecordingLibrary(root: fixture.root)
        let recording = try await library.importFile(at: fixture.source("private.txt", bytes: Data("private".utf8)))
        let source = JobInput(assetID: recording.id, sha256: recording.sha256)
        let jobs = try JobStore(root: fixture.root.appendingPathComponent("Jobs"))
        #expect(try await jobs.beginSourceDeletionFence(source))
        let unexpected = fixture.session(recording.id).appendingPathComponent("unexpected.txt")
        try Data("keep".utf8).write(to: unexpected)
        await #expect(throws: RecordingLibraryError.sourceDeletionBlocked) { try await library.purgeFencedLocalSource(source) }
        #expect(try Data(contentsOf: unexpected) == Data("keep".utf8))
        try FileManager.default.removeItem(at: unexpected)
        let media = fixture.session(recording.id).appendingPathComponent(recording.storedFilename)
        try Data("changed".utf8).write(to: media)
        await #expect(throws: RecordingLibraryError.integrityCheckFailed) { try await library.purgeFencedLocalSource(source) }
        #expect(try Data(contentsOf: media) == Data("changed".utf8))
        #expect(FileManager.default.fileExists(atPath: fixture.manifest(recording.id).path))
    }

    @Test func folderImportCopiesNestedFilesAndReportsLinksAndSpecialFiles() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let folder = fixture.base.appendingPathComponent("selected")
        let nested = folder.appendingPathComponent("nested")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        let first = folder.appendingPathComponent("one.txt")
        let second = nested.appendingPathComponent("two.txt")
        try Data("first".utf8).write(to: first)
        try Data("second".utf8).write(to: second)
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("link"), withDestinationURL: second)
        let outside = fixture.base.appendingPathComponent("outside")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try Data("outside".utf8).write(to: outside.appendingPathComponent("outside.txt"))
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("outside-link"), withDestinationURL: outside)
        #expect(mkfifo(folder.appendingPathComponent("pipe").path, 0o600) == 0)
        let library = try RecordingLibrary(root: fixture.root)

        for link in [folder.appendingPathComponent("outside-link"),
                     URL(fileURLWithPath: folder.appendingPathComponent("outside-link").path + "/", isDirectory: true)] {
            await #expect(throws: RecordingLibraryError.invalidSource) {
                try await library.importFolder(at: link)
            }
        }

        let result = try await library.importFolder(at: folder)
        #expect(Set(result.recordings.map(\.originalFilename)) == ["one.txt", "two.txt"])
        #expect(result.issues.count == 3)
        #expect(result.issues.contains { $0.contains("link") })
        #expect(result.issues.contains { $0.contains("outside-link") })
        #expect(result.issues.contains { $0.contains("pipe") })
        for recording in result.recordings {
            let original = try await library.verifiedOriginalURL(for: recording.id)
            let expected = recording.originalFilename == "one.txt" ? "first" : "second"
            #expect(try Data(contentsOf: original) == Data(expected.utf8))
        }
        #expect(try Data(contentsOf: first) == Data("first".utf8))
        #expect(try await library.load().recordings.count == 2)
    }

    @Test func folderImportLimitsDepthAndRetainsDuplicateProvenance() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let folder = fixture.base.appendingPathComponent("selected")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("same".utf8).write(to: folder.appendingPathComponent("one.txt"))
        var deep = folder
        for _ in 0..<34 { deep.appendPathComponent("d") }
        try FileManager.default.createDirectory(at: deep, withIntermediateDirectories: true)
        try Data("too deep".utf8).write(to: deep.appendingPathComponent("deep.txt"))
        let library = try RecordingLibrary(root: fixture.root)

        let first = try await library.importFolder(at: folder)
        let second = try await library.importFolder(at: folder)
        #expect(first.recordings.count == 1 && second.recordings.count == 1)
        #expect(first.recordings.first?.id != second.recordings.first?.id)
        #expect(first.recordings.first?.sha256 == second.recordings.first?.sha256)
        #expect(first.issues.contains { $0.contains("nesting") })
        #expect(second.issues.contains { $0.contains("nesting") })
        #expect(try await library.load().recordings.count == 2)
    }

    @Test func folderImportIdentifiesSkippedItemsByRelativePath() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let folder = fixture.base.appendingPathComponent("selected")
        for name in ["first", "second"] {
            let nested = folder.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(atPath: nested.appendingPathComponent("link").path,
                                                       withDestinationPath: "missing")
        }
        let library = try RecordingLibrary(root: fixture.root)
        let result = try await library.importFolder(at: folder)
        #expect(result.recordings.isEmpty)
        #expect(result.issues.count == 2)
        #expect(result.issues.contains { $0.hasPrefix("first/link:") })
        #expect(result.issues.contains { $0.hasPrefix("second/link:") })
        #expect(result.issues.allSatisfy { !$0.contains(fixture.base.path) })
    }

    @Test(arguments: [true, false])
    func replacingAFolderFileDoesNotPublishEitherVersion(beforeOpen: Bool) async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let folder = fixture.base.appendingPathComponent("selected")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let source = folder.appendingPathComponent("original.bin")
        try Data("original".utf8).write(to: source)
        let library = try RecordingLibrary(root: fixture.root)
        let moved = fixture.base.appendingPathComponent("original.bin")
        let mutation = FolderMutation(source: source, moved: moved)
        let operation = Task {
            if beforeOpen {
                return try await library.importFolderForTesting(at: folder, beforeOpen: { mutation.replace($0) })
            } else {
                return try await library.importFolderForTesting(at: folder, afterOpen: { mutation.replace($0) })
            }
        }
        let result = try await operation.value
        #expect(mutation.error == nil)
        #expect(result.recordings.isEmpty)
        #expect(result.issues.contains { $0.contains(RecordingLibraryError.sourceChanged.localizedDescription) })
        #expect(try await library.load().recordings.isEmpty)
        #expect(try Data(contentsOf: source) == Data("replacement".utf8))
    }

    @Test func cancellingFolderImportPreservesAlreadyCommittedFiles() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let folder = fixture.base.appendingPathComponent("selected")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("completed".utf8).write(to: folder.appendingPathComponent("a.txt"))
        try Data("in progress".utf8).write(to: folder.appendingPathComponent("b.bin"))
        let library = try RecordingLibrary(root: fixture.root)
        let operation = Task {
            try await library.importFolderForTesting(at: folder, afterOpen: { name in
                if name == "b.bin" { withUnsafeCurrentTask { $0?.cancel() } }
            })
        }
        await #expect(throws: CancellationError.self) { try await operation.value }
        let snapshot = try await library.load()
        #expect(snapshot.recordings.count == 1)
        let recording = try #require(snapshot.recordings.first)
        #expect(recording.originalFilename == "a.txt")
        let original = try await library.verifiedOriginalURL(for: recording.id)
        #expect(try Data(contentsOf: original) == Data("completed".utf8))
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.root.path).allSatisfy {
            !$0.hasPrefix(".import-")
        })
    }

    @Test func folderImportRefusesLibraryAndSkipsItWhenNestedInSelection() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let library = try RecordingLibrary(root: fixture.root)
        let source = try fixture.source("source.txt", bytes: Data("original".utf8))
        _ = try await library.importFile(at: source)
        for excluded in [fixture.root, fixture.sessions] {
            await #expect(throws: RecordingLibraryError.librarySource) {
                try await library.importFolder(at: excluded)
            }
        }
        let result = try await library.importFolder(at: fixture.base)
        #expect(result.recordings.count == 1)
        #expect(result.recordings.first?.originalFilename == "source.txt")
        #expect(result.issues.contains { $0.contains("library") })
        #expect(try await library.load().recordings.count == 2)
    }

    @Test func importsExactBytesMetadataAndPrivatePermissions() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        // Cross several copy chunks, including a short final chunk and non-text bytes.
        let bytes = Data((0..<(2_097_152 + 137)).map { UInt8(truncatingIfNeeded: $0) })
        let source = try fixture.source("Team meeting.WAV", bytes: bytes)
        let before = Date().addingTimeInterval(-1)
        let library = try RecordingLibrary(root: fixture.root)
        let recording = try await library.importFile(at: source)
        #expect(recording.title == "Team meeting")
        #expect(recording.originalFilename == "Team meeting.WAV")
        #expect(recording.storedFilename == "original.wav")
        #expect(recording.byteCount == Int64(bytes.count))
        #expect(recording.sha256 == SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined())
        #expect(recording.contentType == "com.microsoft.waveform-audio")
        #expect(recording.importedAt >= before && recording.importedAt <= Date())
        let original = try await library.verifiedOriginalURL(for: recording.id)
        #expect(try Data(contentsOf: original) == bytes)
        #expect(try Data(contentsOf: source) == bytes)
        #expect(try fixture.permissions(original) == 0o600)
        #expect(try fixture.permissions(fixture.root) == 0o700)
        #expect(try fixture.permissions(fixture.sessions) == 0o700)
        #expect(try fixture.permissions(fixture.session(recording.id)) == 0o700)
        #expect(try fixture.permissions(fixture.manifest(recording.id)) == 0o600)
        let snapshot = try await library.load()
        #expect(snapshot.recordings == [recording])
        #expect(snapshot.issues.isEmpty)
        #expect(try fixture.permissions(fixture.root.appendingPathComponent("catalog.sqlite")) == 0o600)
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.root.path).allSatisfy {
            !$0.hasPrefix(".import-")
        })
    }

    @Test func reopensCanonicalManifestAndAllowsDuplicateProvenance() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let source = try fixture.source("clip.mp4", bytes: Data("abc".utf8))
        let library = try RecordingLibrary(root: fixture.root)
        let first = try await library.importFile(at: source)
        let second = try await library.importFile(at: source)
        #expect(first.id != second.id)
        #expect(first.sha256 == second.sha256)
        #expect(first.sha256 == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        let reopened = try RecordingLibrary(root: fixture.root)
        let snapshot = try await reopened.load()
        #expect(Set(snapshot.recordings.map(\.id)) == [first.id, second.id])
        #expect(snapshot.recordings.contains(first) && snapshot.recordings.contains(second))
        #expect(snapshot.issues.isEmpty)
        let firstURL = try await reopened.verifiedOriginalURL(for: first.id)
        let secondURL = try await reopened.verifiedOriginalURL(for: second.id)
        #expect(firstURL != secondURL)
    }

    @Test func acceptsZeroBytesAndSanitizesUnsafeExtension() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let library = try RecordingLibrary(root: fixture.root)
        let source = try fixture.source("empty.💾", bytes: Data())
        let recording = try await library.importFile(at: source)
        #expect(recording.byteCount == 0)
        #expect(recording.sha256 == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        #expect(recording.originalFilename == "empty.💾")
        #expect(recording.storedFilename == "original")
        let original = try await library.verifiedOriginalURL(for: recording.id)
        #expect(try Data(contentsOf: original).isEmpty)
    }

    @Test func rejectsDirectorySymbolicLinkAndFIFOWithoutStaging() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let library = try RecordingLibrary(root: fixture.root)
        let source = try fixture.source("source.wav", bytes: Data([1]))
        let link = fixture.base.appendingPathComponent("link.wav")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: source)
        let fifo = fixture.base.appendingPathComponent("pipe.wav")
        #expect(mkfifo(fifo.path, 0o600) == 0)
        for invalid in [fixture.base, link, fifo] {
            await #expect(throws: RecordingLibraryError.invalidSource) {
                try await library.importFile(at: invalid)
            }
        }
        let snapshot = try await library.load()
        #expect(snapshot.recordings.isEmpty && snapshot.issues.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.root.path).allSatisfy {
            !$0.hasPrefix(".import-")
        })
    }

    @Test func corruptAndUnsupportedManifestsAreVisibleBesideHealthyRecording() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let library = try RecordingLibrary(root: fixture.root)
        let source = try fixture.source("source.wav", bytes: Data([1, 2, 3]))
        let healthy = try await library.importFile(at: source)
        let corrupt = try await library.importFile(at: source)
        let future = try await library.importFile(at: source)
        try Data("{broken".utf8).write(to: fixture.manifest(corrupt.id))
        // A future version may have no fields understood by this build.
        try Data("{\"schemaVersion\":99}".utf8).write(to: fixture.manifest(future.id))
        let snapshot = try await library.load()
        #expect(snapshot.recordings == [healthy])
        #expect(Set(snapshot.issues.map(\.id)) == [corrupt.id.uuidString, future.id.uuidString])
        #expect(snapshot.issues.contains { $0.message == RecordingLibraryError.unsupportedManifestVersion(99).localizedDescription })
        #expect(try String(contentsOf: fixture.manifest(corrupt.id), encoding: .utf8) == "{broken")
        await #expect(throws: RecordingLibraryError.unsupportedManifestVersion(99)) {
            try await library.verifiedOriginalURL(for: future.id)
        }
    }

    @Test(arguments: ["../outside.wav", "/tmp/outside.wav", "original/other", "original..wav", "original.WAV", "original."])
    func rejectsManifestStoredPathTraversal(filename: String) async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let library = try RecordingLibrary(root: fixture.root)
        let recording = try await library.importFile(at: fixture.source("source.wav", bytes: Data([1])))
        try fixture.changeManifest(recording.id) { $0["storedFilename"] = filename }
        let snapshot = try await library.load()
        #expect(snapshot.recordings.isEmpty && snapshot.issues.count == 1)
        await #expect(throws: RecordingLibraryError.invalidManifest) {
            try await library.verifiedOriginalURL(for: recording.id)
        }
    }

    @Test(arguments: ["id", "byteCount", "sha256"])
    func rejectsInvalidManifestIdentityAndIntegrityFields(field: String) async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let library = try RecordingLibrary(root: fixture.root)
        let recording = try await library.importFile(at: fixture.source("source.wav", bytes: Data([1])))
        try fixture.changeManifest(recording.id) { record in
            switch field {
            case "id": record[field] = UUID().uuidString
            case "byteCount": record[field] = -1
            default: record[field] = String(repeating: "z", count: 64)
            }
        }
        #expect(try await library.load().issues.count == 1)
        await #expect(throws: RecordingLibraryError.invalidManifest) {
            try await library.verifiedOriginalURL(for: recording.id)
        }
    }

    @Test func expectedDigestRejectsAReplacedOriginalAndMatchingManifest() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let library = try RecordingLibrary(root: fixture.root)
        let recording = try await library.importFile(at: fixture.source("source.wav", bytes: Data("abc".utf8)))
        let original = try await library.verifiedOriginalURL(for: recording.id, expectedSHA256: recording.sha256)
        let replacement = Data("xyz".utf8)
        try replacement.write(to: original)
        let replacementHash = SHA256.hash(data: replacement).map { String(format: "%02x", $0) }.joined()
        try fixture.changeManifest(recording.id) { $0["sha256"] = replacementHash }
        #expect(try await library.verifiedOriginalURL(for: recording.id) == original)
        #expect(try await library.verifiedOriginalURL(for: recording.id, expectedSHA256: replacementHash) == original)
        await #expect(throws: RecordingLibraryError.integrityCheckFailed) {
            try await library.verifiedOriginalURL(for: recording.id, expectedSHA256: recording.sha256)
        }
    }

    @Test func verifiesFullHashAndRejectsMissingOrLinkedOriginals() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let library = try RecordingLibrary(root: fixture.root)
        let source = try fixture.source("source.wav", bytes: Data("abc".utf8))
        let recording = try await library.importFile(at: source)
        let original = try await library.verifiedOriginalURL(for: recording.id)
        try Data("abd".utf8).write(to: original)
        await #expect(throws: RecordingLibraryError.integrityCheckFailed) {
            try await library.verifiedOriginalURL(for: recording.id)
        }
        try Data("different size".utf8).write(to: original)
        #expect(try await library.load().issues.count == 1)
        await #expect(throws: RecordingLibraryError.integrityCheckFailed) {
            try await library.verifiedOriginalURL(for: recording.id)
        }
        try FileManager.default.removeItem(at: original)
        let missing = try await library.load()
        #expect(missing.recordings == [recording] && missing.issues.count == 1)
        await #expect(throws: RecordingLibraryError.originalUnavailable) {
            try await library.verifiedOriginalURL(for: recording.id)
        }
        try FileManager.default.createSymbolicLink(at: original, withDestinationURL: source)
        await #expect(throws: RecordingLibraryError.originalUnavailable) {
            try await library.verifiedOriginalURL(for: recording.id)
        }
    }

    @Test func ignoresStagingAndPreservesOtherImports() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let library = try RecordingLibrary(root: fixture.root)
        let stage = fixture.root.appendingPathComponent(".import-other", isDirectory: true)
        try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: false)
        let marker = stage.appendingPathComponent("in-progress")
        try Data([8]).write(to: marker)
        let source = try fixture.source("source.wav", bytes: Data([1]))
        let recording = try await library.importFile(at: source)
        let snapshot = try await library.load()
        #expect(snapshot.recordings == [recording] && snapshot.issues.isEmpty)
        #expect(try Data(contentsOf: marker) == Data([8]))
    }

    @Test func rebuildsCatalogAfterDeletionAndReconcilesMissedCommitAndRemovedSession() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let library = try RecordingLibrary(root: fixture.root)
        let source = try fixture.source("source.wav", bytes: Data([1]))
        let first = try await library.importFile(at: source)
        _ = try await library.load()
        let second = try await library.importFile(at: source)
        let catalog = fixture.root.appendingPathComponent("catalog.sqlite")
        try FileManager.default.removeItem(at: catalog)
        // Rebuild also works on the same actor, which holds no stale database connection.
        let rebuilt = try await library.load()
        #expect(Set(rebuilt.recordings.map(\.id)) == [first.id, second.id])
        #expect(FileManager.default.fileExists(atPath: catalog.path))
        try FileManager.default.removeItem(at: fixture.session(first.id))
        let reopened = try RecordingLibrary(root: fixture.root)
        let reconciled = try await reopened.load()
        #expect(reconciled.recordings == [second] && reconciled.issues.isEmpty)
    }

    @Test func catalogMigrationReopensAndSortsByCanonicalImportDate() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let library = try RecordingLibrary(root: fixture.root)
        let source = try fixture.source("source.wav", bytes: Data([1]))
        let old = try await library.importFile(at: source)
        let recent = try await library.importFile(at: source)
        try fixture.changeManifest(old.id) { $0["importedAt"] = "2020-01-01T00:00:00Z" }
        try fixture.changeManifest(recent.id) { $0["importedAt"] = "2021-01-01T00:00:00Z" }
        #expect(try await library.load().recordings.map(\.id) == [recent.id, old.id])
        let reopened = try RecordingLibrary(root: fixture.root)
        #expect(try await reopened.load().recordings.map(\.id) == [recent.id, old.id])
    }

    @Test func rejectsSymlinkedLibraryAndSessionAndManifest() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let linkedRoot = fixture.base.appendingPathComponent("linked-library")
        try FileManager.default.createDirectory(at: fixture.root, withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(at: linkedRoot, withDestinationURL: fixture.root)
        #expect(throws: RecordingLibraryError.libraryUnavailable) { try RecordingLibrary(root: linkedRoot) }
        let library = try RecordingLibrary(root: fixture.root)
        let source = try fixture.source("source.wav", bytes: Data([1]))
        let recording = try await library.importFile(at: source)
        let linkedSession = UUID()
        try FileManager.default.createSymbolicLink(at: fixture.session(linkedSession), withDestinationURL: fixture.session(recording.id))
        #expect(try await library.load().issues.count == 1)
        try FileManager.default.removeItem(at: fixture.manifest(recording.id))
        try FileManager.default.createSymbolicLink(at: fixture.manifest(recording.id), withDestinationURL: source)
        await #expect(throws: RecordingLibraryError.invalidManifest) {
            try await library.verifiedOriginalURL(for: recording.id)
        }
    }

    @Test func failsWhenLibraryDisappearsInsteadOfReturningEmpty() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let library = try RecordingLibrary(root: fixture.root)
        try FileManager.default.removeItem(at: fixture.root)
        await #expect(throws: RecordingLibraryError.libraryUnavailable) { try await library.load() }
    }

    @Test func freshReconciliationRetainsCommittedImportsAfterCancellation() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let library = try RecordingLibrary(root: fixture.root)
        let source = try fixture.source("completed.txt", bytes: Data("complete".utf8))
        let recording = try await library.importFile(at: source)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            await #expect(throws: CancellationError.self) { try await library.load() }
            // Match the UI's post-cancellation reconciliation, without inheriting cancellation.
            return try await Task.detached { try await library.load() }.value
        }
        #expect(try await task.value.recordings == [recording])
        #expect(try Data(contentsOf: await library.verifiedOriginalURL(for: recording.id)) == Data("complete".utf8))
    }

    @Test func cancelledImportDoesNotPublishOrRemoveOtherStage() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let library = try RecordingLibrary(root: fixture.root)
        let source = try fixture.source("source.wav", bytes: Data([1]))
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await library.importFile(at: source)
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(try await library.load().recordings.isEmpty)
    }
}

private final class FolderMutation: @unchecked Sendable {
    private let source: URL
    private let moved: URL
    private let lock = NSLock()
    private var failure: String?
    init(source: URL, moved: URL) { self.source = source; self.moved = moved }
    var error: String? { lock.withLock { failure } }
    func replace(_ filename: String) {
        guard filename == source.lastPathComponent else { return }
        do {
            try FileManager.default.moveItem(at: source, to: moved)
            try Data("replacement".utf8).write(to: source)
        } catch {
            lock.withLock { failure = error.localizedDescription }
        }
    }
}

private struct Fixture {
    let base: URL
    var root: URL { base.appendingPathComponent("Library", isDirectory: true) }
    var sessions: URL { root.appendingPathComponent("Sessions", isDirectory: true) }

    init() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("RecollectTests-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    }

    func remove() { try? FileManager.default.removeItem(at: base) }

    func source(_ name: String, bytes: Data) throws -> URL {
        let url = base.appendingPathComponent(name)
        try bytes.write(to: url)
        return url
    }

    func session(_ id: UUID) -> URL { sessions.appendingPathComponent(id.uuidString, isDirectory: true) }
    func manifest(_ id: UUID) -> URL { session(id).appendingPathComponent("manifest.json") }

    func changeManifest(_ id: UUID, change: (inout [String: Any]) -> Void) throws {
        var envelope = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: manifest(id))) as? [String: Any])
        var recording = try #require(envelope["recording"] as? [String: Any])
        change(&recording)
        envelope["recording"] = recording
        try JSONSerialization.data(withJSONObject: envelope).write(to: manifest(id))
    }

    func permissions(_ url: URL) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return try #require(attributes[.posixPermissions] as? NSNumber).intValue
    }
}
