import Foundation
import Testing
@testable import RecollectCore

struct ScreenVideoStorageTests {
    @Test func anotherLibraryRecoversAClosedVideoOnceAndPreservesProvenanceThroughExport() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("RecollectVideo-\(UUID())")
        defer { try? FileManager.default.removeItem(at: base) }
        let root = base.appendingPathComponent("library")
        let writer = try RecordingLibrary(root: root)
        let reopened = try RecordingLibrary(root: root)
        let confirmation = Date(timeIntervalSince1970: 1_700_000_000)
        let draft = try await writer.beginScreenVideoSegment(sessionID: UUID(), segmentIndex: 2, source: .window,
                                                               offsetSeconds: 12, userConfirmedAt: confirmation)
        let url = try await writer.screenVideoSegmentURL(for: draft.id)
        let fixture = try #require(Data(base64Encoded: Self.movie, options: .ignoreUnknownCharacters))
        try fixture.write(to: url)
        #expect(try await reopened.load().pendingScreenVideos.isEmpty)
        await #expect(throws: RecordingLibraryError.captureInUse) {
            try await reopened.finishScreenVideoSegment(draft.id, recovered: true)
        }

        await writer.releaseScreenVideoSegment(draft.id)
        #expect(try await reopened.load().pendingScreenVideos == [draft.id])
        let saved = try await reopened.finishScreenVideoSegment(draft.id, recovered: true)
        #expect(saved.screenVideo?.segment == draft)
        #expect(saved.screenVideo?.segment.userConfirmedAt == confirmation)
        #expect(saved.screenVideo?.recovered == true)
        #expect(saved.screenVideo?.trackRange == .init(startSeconds: 0, durationSeconds: 1))
        #expect(saved.capture == nil)
        #expect(try await reopened.finishScreenVideoSegment(draft.id, recovered: true) == saved)
        let snapshot = try await reopened.load()
        #expect(snapshot.pendingScreenVideos.isEmpty)
        #expect(snapshot.recordings.map(\.id) == [draft.id])
        let original = try await reopened.verifiedOriginalURL(for: saved.id)
        #expect(try Data(contentsOf: original) == fixture)

        let destination = base.appendingPathComponent("export")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
        let package = try await reopened.exportSourcePackage(for: saved.id, to: destination)
        let restored = try RecordingLibrary(root: base.appendingPathComponent("restored"))
        let restoredRecording = try await restored.importSourcePackage(at: package)
        #expect(restoredRecording.screenVideo == saved.screenVideo)
        #expect(try await restored.load().recordings == [restoredRecording])

        let origin = try #require(saved.screenVideo)
        let encodedOrigin = try JSONEncoder().encode(origin)
        var legacyFields = try #require(JSONSerialization.jsonObject(with: encodedOrigin) as? [String: Any])
        legacyFields.removeValue(forKey: "trackRange")
        let legacyOrigin = try JSONDecoder().decode(ScreenVideoOrigin.self, from: JSONSerialization.data(withJSONObject: legacyFields))
        #expect(legacyOrigin.isValid)
        #expect(legacyOrigin.trackRange == nil)
    }

    @Test func invalidMovieRemainsPendingAndPublishesNothing() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("RecollectVideoInvalid-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let library = try RecordingLibrary(root: root)
        let draft = try await library.beginScreenVideoSegment(sessionID: UUID(), segmentIndex: 0, source: .display, offsetSeconds: 0)
        let url = try await library.screenVideoSegmentURL(for: draft.id)
        let bytes = Data("unfinished".utf8)
        try bytes.write(to: url)
        await #expect(throws: (any Error).self) {
            try await library.finishScreenVideoSegment(draft.id)
        }
        let snapshot = try await library.load()
        #expect(snapshot.pendingScreenVideos == [draft.id])
        #expect(snapshot.recordings.isEmpty)
        #expect(try Data(contentsOf: url) == bytes)
    }

    // Two 32×32 blue frames in a one-second self-contained MOV, generated for this test.
    private static let movie = """
    AAAAFGZ0eXBxdCAgAAACAHF0ICAAAAAId2lkZQAAAdRtZGF0/9j/4AAQSkZJRgABAgAAAQABAAD//gAQTGF2YzYxLjE5LjEwMQD/
    2wBDAAgEBAQEBAUFBQUFBQYGBgYGBgYGBgYGBgYHBwcICAgHBwcGBgcHCAgICAkJCQgICAgJCQoKCgwMCwsODg4RERT/xABNAAEB
    AAAAAAAAAAAAAAAAAAAABwEBAQEAAAAAAAAAAAAAAAAAAAUHEAEAAAAAAAAAAAAAAAAAAAAAEQEAAAAAAAAAAAAAAAAAAAAA/8AA
    EQgAIAAgAwEiAAIRAAMRAP/aAAwDAQACEQMRAD8AjgDf0sAAAAAB/9n/2P/gABBKRklGAAECAAABAAEAAP/+ABBMYXZjNjEuMTku
    MTAxAP/bAEMACAQEBAQEBQUFBQUFBgYGBgYGBgYGBgYGBgcHBwgICAcHBwYGBwcICAgICQkJCAgICAkJCgoKDAwLCw4ODhERFP/E
    AE0AAQEAAAAAAAAAAAAAAAAAAAAHAQEBAQAAAAAAAAAAAAAAAAAABQcQAQAAAAAAAAAAAAAAAAAAAAARAQAAAAAAAAAAAAAAAAAA
    AAD/wAARCAAgACADASIAAhEAAxEA/9oADAMBAAIRAxEAPwCOAN/SwAAAAAH/2QAAAsFtb292AAAAbG12aGQAAAAAAAAAAAAAAAAA
    AAPoAAAD6AABAAABAAAAAAAAAAAAAAAAAQAAAAAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAAAAAAAAA
    AAAAAAAAAAAAAAACAAACLXRyYWsAAABcdGtoZAAAAAMAAAAAAAAAAAAAAAEAAAAAAAAD6AAAAAAAAAAAAAAAAAAAAAAAAQAAAAAA
    AAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAEAAAAAAIAAAACAAAAAAACRlZHRzAAAAHGVsc3QAAAAAAAAAAQAAA+gAAAAAAAEAAAAA
    AaVtZGlhAAAAIG1kaGQAAAAAAAAAAAAAAAAAAEAAAABAAH//AAAAAAAtaGRscgAAAABtaGxydmlkZQAAAAAAAAAAAAAAAAxWaWRl
    b0hhbmRsZXIAAAFQbWluZgAAABR2bWhkAAAAAQAAAAAAAAAAAAAALGhkbHIAAAAAZGhscnVybCAAAAAAAAAAAAAAAAALRGF0YUhh
    bmRsZXIAAAAkZGluZgAAABxkcmVmAAAAAAAAAAEAAAAMdXJsIAAAAAEAAADkc3RibAAAAIBzdHNkAAAAAAAAAAEAAABwanBlZwAA
    AAAAAAABAAAAAEZGTVAAAAIAAAACAAAgACAASAAAAEgAAAAAAAAAARNMYXZjNjEuMTkuMTAxIG1qcGVnAAAAAAAAAAAAAAAAABj/
    /wAAAApmaWVsAQAAAAAQcGFzcAAAAAEAAAABAAAAGHN0dHMAAAAAAAAAAQAAAAIAACAAAAAAHHN0c2MAAAAAAAAAAQAAAAEAAAAC
    AAAAAQAAABRzdHN6AAAAAAAAAOYAAAACAAAAFHN0Y28AAAAAAAAAAQAAACQAAAAgdWR0YQAAABipc3dyAAxVxExhdmY2MS43LjEw
    Mw==
    """
}
