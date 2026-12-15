import Foundation
import RecollectCore
import Testing
@testable import RecollectApp

@MainActor
struct ScreenClipRecoveryTests {
    @Test func cleanupRemovesOnlyUnstartedDraftsWithoutMedia() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("RecollectUnusedClip-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try RecordingLibrary(root: root)
        let session = UUID()
        let unused = try await store.beginScreenVideoSegment(sessionID: session, segmentIndex: 0, source: .window, offsetSeconds: 0)
        let unusedPath = try await store.screenVideoSegmentURL(for: unused.id)
        let pending = try await store.beginScreenVideoSegment(sessionID: session, segmentIndex: 1, source: .window, offsetSeconds: 1)
        let pendingPath = try await store.screenVideoSegmentURL(for: pending.id)
        try Data([0x00, 0x01]).write(to: pendingPath)

        await store.releaseScreenVideoSegment(unused.id, discardUnused: true)
        await store.releaseScreenVideoSegment(pending.id, discardUnused: true)
        #expect(!FileManager.default.fileExists(atPath: unusedPath.deletingLastPathComponent().path))
        #expect(try Data(contentsOf: pendingPath) == Data([0x00, 0x01]))
        #expect(try await store.load().pendingScreenVideos == [pending.id])
    }

    @Test func theLibraryOffersOnlyReleasedClipsAndKeepsUnreadableOriginalBytes() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("RecollectClipRecovery-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let model = LibraryModel(root: root)
        let coordinator = CaptureProcessingCoordinator()
        let store = try await model.openLibrary()
        let draft = try await store.beginScreenVideoSegment(sessionID: UUID(), segmentIndex: 0, source: .window, offsetSeconds: 0)
        let source = try await store.screenVideoSegmentURL(for: draft.id)
        let incompleteMovie = Data([0, 0, 0, 20, 0x6d, 0x64, 0x61, 0x74, 0xcc])
        try incompleteMovie.write(to: source)

        await model.refresh()
        #expect(model.pendingScreenVideos.isEmpty)
        await store.releaseScreenVideoSegment(draft.id)
        await model.refresh()
        #expect(model.pendingScreenVideos == [draft.id])

        model.recoverScreenVideos(using: coordinator)
        let deadline = ContinuousClock.now + .seconds(5)
        while model.isBusy, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(!model.isBusy)
        #expect(model.errorMessage?.contains("Couldn’t recover 1 screen clip") == true)
        #expect(model.pendingScreenVideos == [draft.id])
        #expect(model.recordings.isEmpty)
        #expect(try Data(contentsOf: source) == incompleteMovie)
    }
}
