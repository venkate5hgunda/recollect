import Dispatch
import Foundation
import Testing
@testable import RecollectCore

@Suite(.serialized)
struct JobInputFileSnapshotTests {
    @Test func snapshotsLargerInputsWithBoundedReadsAndOneLiveCopy() async throws {
        let fixture = try FileSnapshotFixture()
        defer { fixture.remove() }
        let store = try RecordingLibrary(root: fixture.library)
        let bytes = Data(repeating: 0x47, count: RecordingLibrary.maximumJobInputSnapshotBytes + 512)
        let recording = try await store.importFile(at: fixture.source(bytes))
        let input = JobInput(assetID: recording.id, sha256: recording.sha256)
        await #expect(throws: RecordingLibraryError.snapshotTooLarge) { try await store.verifiedJobInput(input) }
        var snapshot: JobInputFileSnapshot? = try await store.verifiedFileJobInputForTesting(input, temporaryRoot: fixture.temporary,
                                                                                             availableSpace: { _ in UInt64.max })
        #expect(snapshot?.byteCount == Int64(bytes.count))
        #expect(try snapshot?.read(offset: 17, count: 32) == Data(repeating: 0x47, count: 32))
        #expect(try snapshot?.read(offset: Int64(bytes.count), count: 0) == Data())
        #expect(throws: RecordingLibraryError.invalidSnapshotRange) { try snapshot?.read(offset: -1, count: 1) }
        #expect(throws: RecordingLibraryError.invalidSnapshotRange) { try snapshot?.read(offset: 0, count: JobInputFileSnapshot.maximumReadBytes + 1) }
        await #expect(throws: RecordingLibraryError.snapshotBusy) {
            try await store.verifiedFileJobInputForTesting(input, temporaryRoot: fixture.temporary, availableSpace: { _ in UInt64.max })
        }
        try Data("changed".utf8).write(to: fixture.original(recording))
        #expect(try snapshot?.read(offset: 0, count: 4) == Data(repeating: 0x47, count: 4))
        snapshot = nil
        let wave = Data([82,73,70,70,40,0,0,0,87,65,86,69,102,109,116,32,16,0,0,0,
                         1,0,1,0,128,62,0,0,0,125,0,0,2,0,16,0,100,97,116,97,4,0,0,0,0,128,0,0])
        let nextRecording = try await store.importFile(at: fixture.source(wave))
        let nextInput = JobInput(assetID: nextRecording.id, sha256: nextRecording.sha256)
        let next = try await store.verifiedFileJobInputForTesting(nextInput, temporaryRoot: fixture.temporary, availableSpace: { _ in UInt64.max })
        let audio = try MonoPCM16(snapshot: next)
        let plan = try PCMChunkPlan(audio: audio, secondsPerChunk: 1)
        let chunk = try plan.chunk(at: 0)
        #expect(try chunk.readFrames(start: 0, count: 2) == [-1, 0])
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.temporary.path).isEmpty)
    }

    @Test func failuresAndCancellationReleaseTheSnapshotSlot() async throws {
        let fixture = try FileSnapshotFixture()
        defer { fixture.remove() }
        let store = try RecordingLibrary(root: fixture.library)
        let bytes = Data(repeating: 0x31, count: 1_048_700)
        let recording = try await store.importFile(at: fixture.source(bytes))
        let input = JobInput(assetID: recording.id, sha256: recording.sha256)
        await #expect(throws: RecordingLibraryError.snapshotStorageUnavailable) {
            try await store.verifiedFileJobInputForTesting(input, temporaryRoot: fixture.temporary, availableSpace: { _ in 0 })
        }
        let cancelled = Task {
            try await store.verifiedFileJobInputForTesting(input, temporaryRoot: fixture.temporary, availableSpace: { _ in UInt64.max },
                                                            afterFirstRead: { withUnsafeCurrentTask { $0?.cancel() } })
        }
        await #expect(throws: CancellationError.self) { try await cancelled.value }
        let snapshot = try await store.verifiedFileJobInputForTesting(input, temporaryRoot: fixture.temporary, availableSpace: { _ in UInt64.max })
        #expect(try snapshot.read(offset: 0, count: 4) == Data(repeating: 0x31, count: 4))
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.temporary.path).isEmpty)
    }

    @Test func rejectsSourceReplacementDuringCopy() async throws {
        let fixture = try FileSnapshotFixture()
        defer { fixture.remove() }
        let store = try RecordingLibrary(root: fixture.library)
        let bytes = Data(repeating: 0x41, count: 1_048_700)
        let recording = try await store.importFile(at: fixture.source(bytes))
        let input = JobInput(assetID: recording.id, sha256: recording.sha256)
        let original = fixture.original(recording)
        await #expect(throws: RecordingLibraryError.integrityCheckFailed) {
            try await store.verifiedFileJobInputForTesting(input, temporaryRoot: fixture.temporary, availableSpace: { _ in UInt64.max }) {
                try? Data(repeating: 0x42, count: bytes.count).write(to: original, options: .atomic)
            }
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.temporary.path).isEmpty)
    }

    @Test func defaultTemporaryStorageHandlesAnEmptyOriginal() async throws {
        let fixture = try FileSnapshotFixture()
        defer { fixture.remove() }
        let store = try RecordingLibrary(root: fixture.library)
        let recording = try await store.importFile(at: fixture.source(Data()))
        let input = JobInput(assetID: recording.id, sha256: recording.sha256)
        let snapshot = try await store.verifiedFileJobInput(input)
        #expect(snapshot.byteCount == 0)
        #expect(try snapshot.read(offset: 0, count: 0).isEmpty)
    }

    @Test func copyingDoesNotHoldTheLibraryActor() async throws {
        let fixture = try FileSnapshotFixture()
        defer { fixture.remove() }
        let store = try RecordingLibrary(root: fixture.library)
        let recording = try await store.importFile(at: fixture.source(Data(repeating: 0x52, count: 1_048_700)))
        let input = JobInput(assetID: recording.id, sha256: recording.sha256)
        let started = AsyncStream<Void>.makeStream(), resume = DispatchSemaphore(value: 0)
        let copy = Task {
            try await store.verifiedFileJobInputForTesting(input, temporaryRoot: fixture.temporary, availableSpace: { _ in UInt64.max }) {
                started.continuation.yield(())
                _ = resume.wait(timeout: .now() + 10)
            }
        }
        let timeout = Task {
            do { try await Task.sleep(for: .seconds(5)); started.continuation.finish() } catch {}
        }
        defer { timeout.cancel(); started.continuation.finish(); resume.signal(); copy.cancel() }
        var iterator = started.stream.makeAsyncIterator()
        let signalled = await iterator.next() != nil
        try #require(signalled)
        let activeDirectories = try FileManager.default.contentsOfDirectory(at: fixture.temporary, includingPropertiesForKeys: nil)
        #expect(activeDirectories.count == 1)
        if let directory = activeDirectories.first {
            #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
        }
        let start = ContinuousClock.now
        let loaded = try await store.load()
        let elapsed = start.duration(to: .now)
        #expect(loaded.recordings.contains { $0.id == recording.id })
        #expect(elapsed < .seconds(3))
        resume.signal()
        let snapshot = try await copy.value
        #expect(snapshot.byteCount == recording.byteCount)
    }
}

private struct FileSnapshotFixture {
    let base: URL
    var library: URL { base.appendingPathComponent("library") }
    var temporary: URL { base.appendingPathComponent("temporary") }
    init() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("RecollectFileInput-\(UUID())")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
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
