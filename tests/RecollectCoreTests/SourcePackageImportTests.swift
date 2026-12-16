import CryptoKit
import Foundation
import Testing
@testable import RecollectCore

struct SourcePackageImportTests {
    @Test(arguments: ["", "# Notes\nCafé ☕\n"])
    func savedNotesRoundTripAndTamperingIsRejected(_ text: String) async throws {
        let fixture = try RestoreFixture()
        defer { fixture.remove() }
        let source = try RecordingLibrary(root: fixture.sourceLibrary)
        let original = try await source.importFile(at: fixture.source(Data("original".utf8)))
        let saved = try await source.saveNote(for: original.id, text: text, expectedRevision: nil)
        let package = try await source.exportSourcePackage(for: original.id, to: fixture.packages)
        let verified = try RecordingLibrary.verifySourcePackage(at: package)
        #expect(verified.recordingID == original.id)
        #expect(verified.originalSHA256 == original.sha256)
        #expect(verified.originalByteCount == original.byteCount)
        #expect(verified.includesSavedNotes)
        #expect(!FileManager.default.fileExists(atPath: fixture.targetLibrary.path))
        let noteURL = package.appendingPathComponent("notes.md")
        #expect(try Data(contentsOf: noteURL) == Data(text.utf8))
        let target = try RecordingLibrary(root: fixture.targetLibrary)
        try Data("tampered".utf8).write(to: noteURL)
        #expect(throws: RecordingLibraryError.invalidSourcePackage) { try RecordingLibrary.verifySourcePackage(at: package) }
        await #expect(throws: RecordingLibraryError.invalidSourcePackage) { try await target.importSourcePackage(at: package) }
        #expect(try await target.load().recordings.isEmpty)
        let outside = fixture.base.appendingPathComponent("outside-note")
        try Data(text.utf8).write(to: outside)
        try FileManager.default.removeItem(at: noteURL)
        try FileManager.default.createSymbolicLink(at: noteURL, withDestinationURL: outside)
        #expect(throws: RecordingLibraryError.invalidSourcePackage) { try RecordingLibrary.verifySourcePackage(at: package) }
        await #expect(throws: RecordingLibraryError.invalidSourcePackage) { try await target.importSourcePackage(at: package) }
        try FileManager.default.removeItem(at: noteURL)
        try Data(text.utf8).write(to: noteURL)
        let restored = try await target.importSourcePackage(at: package)
        let restoredNote = try await target.note(for: restored.id)
        #expect(restoredNote?.text == text && restoredNote?.revision != saved.revision)
        #expect(try fixture.noRestoreStages())
    }

    @Test func projectAndTagsSurviveRestoreAndRejectStaleEdits() async throws {
        let fixture = try RestoreFixture()
        defer { fixture.remove() }
        let source = try RecordingLibrary(root: fixture.sourceLibrary)
        let other = try RecordingLibrary(root: fixture.sourceLibrary)
        let bytes = Data("portable labeled source".utf8)
        let original = try await source.importFile(at: fixture.source(bytes))
        #expect(original.organization == nil)
        let labeled = try await source.saveOrganization(for: original.id, project: "  Atlas  ",
                                                       tags: ["Research", " research ", "Café"], expectedRevision: nil)
        let labels = try #require(labeled.organization)
        #expect(labels.project == "Atlas")
        #expect(labels.tags == ["Research", "Café"])
        await #expect(throws: RecordingOrganizationError.conflict) {
            try await other.saveOrganization(for: original.id, project: "Stale", tags: [], expectedRevision: nil)
        }
        await #expect(throws: RecordingOrganizationError.invalidLabels) {
            try await other.saveOrganization(for: original.id, project: "Atlas", tags: ["two\nlines"], expectedRevision: labels.revision)
        }
        #expect(try await other.load().recordings == [labeled])
        let package = try await source.exportSourcePackage(for: original.id, to: fixture.packages)
        let target = try RecordingLibrary(root: fixture.targetLibrary)
        let restored = try await target.importSourcePackage(at: package)
        #expect(restored.organization == labels)
        #expect(restored.id == original.id && restored.sha256 == original.sha256)
        let originalURL = try await target.verifiedOriginalURL(for: restored.id)
        #expect(try Data(contentsOf: originalURL) == bytes)
        let cleared = try await target.saveOrganization(for: restored.id, project: "", tags: [], expectedRevision: labels.revision)
        #expect(cleared.organization?.project == nil && cleared.organization?.tags == [])
        #expect(cleared.organization?.revision != labels.revision)
        #expect(try await target.load().recordings == [cleared])
    }

    @Test func restoresOneSourceAndRefusesAnExistingIdentity() async throws {
        let fixture = try RestoreFixture()
        defer { fixture.remove() }
        let bytes = Data(repeating: 0x51, count: 1_048_700)
        let sourceLibrary = try RecordingLibrary(root: fixture.sourceLibrary)
        let original = try await sourceLibrary.importFile(at: fixture.source(bytes))
        let package = try await sourceLibrary.exportSourcePackage(for: original.id, to: fixture.packages)
        let target = try RecordingLibrary(root: fixture.targetLibrary)
        let sourceManifest = try Data(contentsOf: package.appendingPathComponent("manifest.json"))
        let sourceManifestHash = SHA256.hash(data: sourceManifest).map { String(format: "%02x", $0) }.joined()
        let restored = try await target.importSourcePackage(at: package)
        #expect(restored.id == original.id && restored.sha256 == original.sha256 && restored.originalFilename == original.originalFilename)
        #expect(restored.packageRestore?.sourceManifestSHA256 == sourceManifestHash)
        let localManifest = fixture.targetLibrary.appendingPathComponent("Sessions").appendingPathComponent(original.id.uuidString).appendingPathComponent("manifest.json")
        let localEnvelope = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: localManifest)) as? [String: Any])
        #expect(localEnvelope["schemaVersion"] as? Int == 3)
        #expect(try await target.load().recordings == [restored])
        let copied = try await target.verifiedOriginalURL(for: restored.id)
        #expect(try Data(contentsOf: copied) == bytes)
        #expect(try Data(contentsOf: package.appendingPathComponent(original.storedFilename)) == bytes)
        let secondPackage = try await target.exportSourcePackage(for: restored.id, to: fixture.packages)
        let secondManifest = try Data(contentsOf: secondPackage.appendingPathComponent("manifest.json"))
        let secondHash = SHA256.hash(data: secondManifest).map { String(format: "%02x", $0) }.joined()
        let thirdLibrary = try RecordingLibrary(root: fixture.base.appendingPathComponent("third-library"))
        let restoredAgain = try await thirdLibrary.importSourcePackage(at: secondPackage)
        #expect(restoredAgain.id == original.id && restoredAgain.sha256 == original.sha256)
        #expect(restoredAgain.packageRestore?.sourceManifestSHA256 == secondHash)
        let copiedAgain = try await thirdLibrary.verifiedOriginalURL(for: restoredAgain.id)
        #expect(try Data(contentsOf: copiedAgain) == bytes)
        await #expect(throws: RecordingLibraryError.sourcePackageConflict) {
            try await target.importSourcePackage(at: package)
        }
        #expect(try await target.load().recordings == [restored])
        #expect(try Data(contentsOf: copied) == bytes)
        await #expect(throws: RecordingLibraryError.librarySource) {
            try await target.importSourcePackage(at: fixture.targetLibrary)
        }
        #expect(try fixture.noRestoreStages())
    }

    @Test func rejectsTamperingAndLinkedMembersWithoutPublishing() async throws {
        let fixture = try RestoreFixture()
        defer { fixture.remove() }
        let sourceLibrary = try RecordingLibrary(root: fixture.sourceLibrary)
        let original = try await sourceLibrary.importFile(at: fixture.source(Data("source".utf8)))
        let package = try await sourceLibrary.exportSourcePackage(for: original.id, to: fixture.packages)
        let target = try RecordingLibrary(root: fixture.targetLibrary)
        let manifestURL = package.appendingPathComponent("manifest.json")
        let manifest = try Data(contentsOf: manifestURL)
        try (manifest + Data(" ".utf8)).write(to: manifestURL)
        #expect(throws: RecordingLibraryError.invalidSourcePackage) { try RecordingLibrary.verifySourcePackage(at: package) }
        await #expect(throws: RecordingLibraryError.invalidSourcePackage) { try await target.importSourcePackage(at: package) }
        try manifest.write(to: manifestURL)
        let originalURL = package.appendingPathComponent(original.storedFilename)
        try Data("forged".utf8).write(to: originalURL)
        #expect(throws: RecordingLibraryError.invalidSourcePackage) { try RecordingLibrary.verifySourcePackage(at: package) }
        await #expect(throws: RecordingLibraryError.invalidSourcePackage) { try await target.importSourcePackage(at: package) }
        try Data("source".utf8).write(to: originalURL)
        let checksumsURL = package.appendingPathComponent("SHA256SUMS.txt")
        let checksums = try Data(contentsOf: checksumsURL)
        try Data("invalid".utf8).write(to: checksumsURL)
        await #expect(throws: RecordingLibraryError.invalidSourcePackage) { try await target.importSourcePackage(at: package) }
        try checksums.write(to: checksumsURL)
        let outside = try fixture.source(Data("source".utf8))
        try FileManager.default.removeItem(at: originalURL)
        try FileManager.default.createSymbolicLink(at: originalURL, withDestinationURL: outside)
        await #expect(throws: RecordingLibraryError.invalidSourcePackage) { try await target.importSourcePackage(at: package) }
        let link = fixture.base.appendingPathComponent("package-link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: package)
        #expect(throws: RecordingLibraryError.invalidSourcePackage) { try RecordingLibrary.verifySourcePackage(at: link) }
        await #expect(throws: RecordingLibraryError.invalidSourcePackage) { try await target.importSourcePackage(at: link) }
        #expect(try await target.load().recordings.isEmpty)
        #expect(try fixture.noRestoreStages())
        #expect(try Data(contentsOf: outside) == Data("source".utf8))
    }

    @Test func cancellationAndSourceReplacementDoNotPublish() async throws {
        let fixture = try RestoreFixture()
        defer { fixture.remove() }
        let bytes = Data(repeating: 0x41, count: 1_048_700)
        let sourceLibrary = try RecordingLibrary(root: fixture.sourceLibrary)
        let original = try await sourceLibrary.importFile(at: fixture.source(bytes))
        let package = try await sourceLibrary.exportSourcePackage(for: original.id, to: fixture.packages)
        let target = try RecordingLibrary(root: fixture.targetLibrary)
        let cancelled = Task {
            try await target.importSourcePackageForTesting(at: package, afterFirstWrite: {
                withUnsafeCurrentTask { $0?.cancel() }
            })
        }
        await #expect(throws: CancellationError.self) { try await cancelled.value }
        #expect(try fixture.noRestoreStages())
        let member = package.appendingPathComponent(original.storedFilename)
        let replacement = Data("replacement".utf8)
        await #expect(throws: RecordingLibraryError.invalidSourcePackage) {
            try await target.importSourcePackageForTesting(at: package, afterFirstWrite: {
                try? replacement.write(to: member, options: .atomic)
            })
        }
        #expect(try Data(contentsOf: member) == replacement)
        #expect(try await target.load().recordings.isEmpty)
        #expect(try fixture.noRestoreStages())
    }

    @Test func replacedSessionsDirectoryDoesNotPublishIntoDetachedLocation() async throws {
        let fixture = try RestoreFixture()
        defer { fixture.remove() }
        let sourceLibrary = try RecordingLibrary(root: fixture.sourceLibrary)
        let original = try await sourceLibrary.importFile(at: fixture.source(Data(repeating: 0x41, count: 1_048_700)))
        let package = try await sourceLibrary.exportSourcePackage(for: original.id, to: fixture.packages)
        let target = try RecordingLibrary(root: fixture.targetLibrary)
        let sessions = fixture.targetLibrary.appendingPathComponent("Sessions")
        let moved = fixture.targetLibrary.appendingPathComponent("Sessions-moved")
        await #expect(throws: RecordingLibraryError.importFailed) {
            try await target.importSourcePackageForTesting(at: package, afterFirstWrite: {
                try? FileManager.default.moveItem(at: sessions, to: moved)
                try? FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: false)
            })
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: moved.path).isEmpty)
        #expect(try await target.load().recordings.isEmpty)
        #expect(try fixture.noRestoreStages())
        #expect(FileManager.default.fileExists(atPath: package.appendingPathComponent(original.storedFilename).path))
    }

    @Test func publicationRaceDoesNotReplaceExistingSession() async throws {
        let fixture = try RestoreFixture()
        defer { fixture.remove() }
        let sourceLibrary = try RecordingLibrary(root: fixture.sourceLibrary)
        let original = try await sourceLibrary.importFile(at: fixture.source(Data(repeating: 0x41, count: 1_048_700)))
        let package = try await sourceLibrary.exportSourcePackage(for: original.id, to: fixture.packages)
        let target = try RecordingLibrary(root: fixture.targetLibrary)
        let existing = fixture.targetLibrary.appendingPathComponent("Sessions").appendingPathComponent(original.id.uuidString)
        let marker = existing.appendingPathComponent("keep.txt")
        await #expect(throws: RecordingLibraryError.sourcePackageConflict) {
            try await target.importSourcePackageForTesting(at: package, afterFirstWrite: {
                try? FileManager.default.createDirectory(at: existing, withIntermediateDirectories: false)
                try? Data("keep".utf8).write(to: marker)
            })
        }
        #expect(try Data(contentsOf: marker) == Data("keep".utf8))
        #expect(try fixture.noRestoreStages())
    }

    @Test func refusesIdentityOfPendingMicrophoneSegment() async throws {
        let fixture = try RestoreFixture()
        defer { fixture.remove() }
        let sourceLibrary = try RecordingLibrary(root: fixture.sourceLibrary)
        let original = try await sourceLibrary.importFile(at: fixture.source(Data("source".utf8)))
        let package = try await sourceLibrary.exportSourcePackage(for: original.id, to: fixture.packages)
        let target = try RecordingLibrary(root: fixture.targetLibrary)
        let draft = try await target.beginMicrophoneSegment(sessionID: UUID(), segmentIndex: 0, offsetSeconds: 0,
                                                           inputDeviceUID: "test-input", authorization: .init(userConfirmedAt: Date()))
        let manifestURL = package.appendingPathComponent("manifest.json")
        var manifest = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: manifestURL)) as? [String: Any])
        var recording = try #require(manifest["recording"] as? [String: Any])
        recording["id"] = draft.id.uuidString
        manifest["recording"] = recording
        let bytes = try JSONSerialization.data(withJSONObject: manifest, options: [.sortedKeys])
        try bytes.write(to: manifestURL)
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        let checksums = "\(original.sha256)  \(original.storedFilename)\n\(digest)  manifest.json\n"
        try Data(checksums.utf8).write(to: package.appendingPathComponent("SHA256SUMS.txt"))
        await #expect(throws: RecordingLibraryError.sourcePackageConflict) { try await target.importSourcePackage(at: package) }
        #expect(try await target.load().recordings.isEmpty)
        let pending = try await target.microphoneSegmentURL(for: draft.id)
        #expect(FileManager.default.fileExists(atPath: pending.deletingLastPathComponent().path))
        try await target.abandonMicrophoneSegment(draft.id)
        #expect(try fixture.noRestoreStages())
    }
}

private struct RestoreFixture {
    let base: URL
    var sourceLibrary: URL { base.appendingPathComponent("source-library") }
    var targetLibrary: URL { base.appendingPathComponent("target-library") }
    var packages: URL { base.appendingPathComponent("packages") }
    init() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("RecollectRestore-\(UUID())")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        try FileManager.default.createDirectory(at: packages, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    }
    func source(_ bytes: Data) throws -> URL {
        let url = base.appendingPathComponent("source.wav")
        try bytes.write(to: url)
        return url
    }
    func noRestoreStages() throws -> Bool {
        try FileManager.default.contentsOfDirectory(atPath: targetLibrary.path).allSatisfy { !$0.hasPrefix(".restore-") }
    }
    func remove() { try? FileManager.default.removeItem(at: base) }
}
