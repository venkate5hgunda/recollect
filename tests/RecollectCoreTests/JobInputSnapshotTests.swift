import Foundation
import Testing
@testable import RecollectCore

struct JobInputSnapshotTests {
    @Test func snapshotMatchesJobIdentityAndRemainsStableAfterSourceChanges() async throws {
        let fixture = try SnapshotFixture()
        defer { fixture.remove() }
        let store = try RecordingLibrary(root: fixture.library)
        let recording = try await store.importFile(at: fixture.source(Data("original".utf8)))
        let input = JobInput(assetID: recording.id, sha256: recording.sha256)
        let snapshot = try await store.verifiedJobInput(input)
        #expect(snapshot == Data("original".utf8))
        let original = fixture.original(recording)
        try Data("modified".utf8).write(to: original)
        #expect(snapshot == Data("original".utf8))
        await #expect(throws: RecordingLibraryError.integrityCheckFailed) { try await store.verifiedJobInput(input) }
        try FileManager.default.removeItem(at: original)
        try FileManager.default.createSymbolicLink(at: original, withDestinationURL: fixture.base.appendingPathComponent("source.wav"))
        await #expect(throws: RecordingLibraryError.originalUnavailable) { try await store.verifiedJobInput(input) }
    }

    @Test func refusesWrongIdentityAndInvalidOrInsufficientLimits() async throws {
        let fixture = try SnapshotFixture()
        defer { fixture.remove() }
        let store = try RecordingLibrary(root: fixture.library)
        let recording = try await store.importFile(at: fixture.source(Data("original".utf8)))
        let input = JobInput(assetID: recording.id, sha256: recording.sha256)
        let incorrect = JobInput(assetID: recording.id, sha256: String(repeating: "0", count: 64))
        await #expect(throws: RecordingLibraryError.integrityCheckFailed) { try await store.verifiedJobInput(incorrect) }
        await #expect(throws: RecordingLibraryError.snapshotTooLarge) { try await store.verifiedJobInput(input, maximumBytes: 7) }
        await #expect(throws: RecordingLibraryError.invalidSnapshotLimit) { try await store.verifiedJobInput(input, maximumBytes: 0) }
        await #expect(throws: RecordingLibraryError.invalidSnapshotLimit) {
            try await store.verifiedJobInput(input, maximumBytes: RecordingLibrary.maximumJobInputSnapshotBytes + 1)
        }
        #expect(try await store.verifiedJobInput(input, maximumBytes: 8) == Data("original".utf8))
        let empty = try await store.importFile(at: fixture.source(Data()))
        let emptyInput = JobInput(assetID: empty.id, sha256: empty.sha256)
        #expect(try await store.verifiedJobInput(emptyInput, maximumBytes: 1).isEmpty)
    }

    @Test func rejectsReplacementOrCancellationDuringRead() async throws {
        let fixture = try SnapshotFixture()
        defer { fixture.remove() }
        let store = try RecordingLibrary(root: fixture.library)
        let bytes = Data(repeating: 0x41, count: 1_048_700)
        let recording = try await store.importFile(at: fixture.source(bytes))
        let input = JobInput(assetID: recording.id, sha256: recording.sha256)
        let original = fixture.original(recording)
        await #expect(throws: RecordingLibraryError.integrityCheckFailed) {
            try await store.verifiedJobInputForTesting(input) {
                try? Data(repeating: 0x42, count: bytes.count).write(to: original, options: .atomic)
            }
        }
        try bytes.write(to: original, options: .atomic)
        let cancelled = Task {
            try await store.verifiedJobInputForTesting(input) { withUnsafeCurrentTask { $0?.cancel() } }
        }
        await #expect(throws: CancellationError.self) { try await cancelled.value }
    }

    @Test func rejectsSessionDirectoryReplacementDuringRead() async throws {
        let fixture = try SnapshotFixture()
        defer { fixture.remove() }
        let store = try RecordingLibrary(root: fixture.library)
        let recording = try await store.importFile(at: fixture.source(Data("original".utf8)))
        let input = JobInput(assetID: recording.id, sha256: recording.sha256)
        let session = fixture.library.appendingPathComponent("Sessions").appendingPathComponent(recording.id.uuidString)
        let moved = fixture.base.appendingPathComponent("moved-session")
        await #expect(throws: RecordingLibraryError.integrityCheckFailed) {
            try await store.verifiedJobInputForTesting(input) {
                try? FileManager.default.moveItem(at: session, to: moved)
                try? FileManager.default.createDirectory(at: session, withIntermediateDirectories: false)
            }
        }
        #expect(FileManager.default.fileExists(atPath: moved.appendingPathComponent(recording.storedFilename).path))
    }
}

private struct SnapshotFixture {
    let base: URL
    var library: URL { base.appendingPathComponent("library") }

    init() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("RecollectInputSnapshot-\(UUID())")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: false)
    }
    func source(_ bytes: Data) throws -> URL {
        let url = base.appendingPathComponent("source.wav")
        try bytes.write(to: url)
        return url
    }
    func original(_ recording: Recording) -> URL {
        library.appendingPathComponent("Sessions").appendingPathComponent(recording.id.uuidString)
            .appendingPathComponent(recording.storedFilename)
    }
    func remove() { try? FileManager.default.removeItem(at: base) }
}
