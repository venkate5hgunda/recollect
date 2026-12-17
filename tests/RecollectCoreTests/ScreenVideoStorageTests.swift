@preconcurrency import AVFoundation
import Darwin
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

        let source = JobInput(assetID: saved.id, sha256: saved.sha256)
        let jobs = try JobStore(root: root.appendingPathComponent("Jobs"))
        #expect(try await jobs.beginSourceDeletionFence(source))
        let session = original.deletingLastPathComponent()
        #expect(FileManager.default.fileExists(atPath: session.appendingPathComponent("capture.json").path))
        try await reopened.purgeFencedLocalSource(source)
        #expect(try await reopened.load().recordings.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: session.path) == ["deleted-source.json"])
        #expect(try await restored.load().recordings == [restoredRecording])
    }

    @Test func killingAWriterProcessReleasesItsCaptureLockAndPreservesMovieBytes() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("RecollectWriterKill-\(UUID())")
        defer { try? FileManager.default.removeItem(at: base) }
        let libraryRoot = base.appendingPathComponent("library")
        let library = try RecordingLibrary(root: libraryRoot)
        let draft = try await library.beginScreenVideoSegment(sessionID: UUID(), segmentIndex: 0,
                                                               source: .display, offsetSeconds: 0)
        let pending = try await library.screenVideoSegmentURL(for: draft.id)
        await library.releaseScreenVideoSegment(draft.id)

        let bytes = try #require(Data(base64Encoded: Self.movie, options: .ignoreUnknownCharacters))
        let fixture = base.appendingPathComponent("sealed-fixture.mov")
        try bytes.write(to: fixture)
        let ready = base.appendingPathComponent("writer-ready")
        let writer = Process()
        writer.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        writer.arguments = ["-e", """
            use strict;
            use warnings;
            use Fcntl qw(LOCK_EX O_RDONLY);
            use File::Copy qw(copy);
            umask 0077;
            my ($folder, $source, $output, $ready) = @ARGV;
            sysopen(my $lock, $folder, O_RDONLY) or die "open draft directory: $!";
            flock($lock, LOCK_EX) or die "lock draft directory: $!";
            copy($source, $output) or die "write movie: $!";
            open(my $signal, '>', $ready) or die "signal writer readiness: $!";
            close($signal) or die "seal readiness signal: $!";
            sleep 30 while 1;
            """, pending.deletingLastPathComponent().path, fixture.path, pending.path, ready.path]
        try writer.run()
        defer {
            if writer.isRunning {
                _ = kill(writer.processIdentifier, SIGKILL)
                writer.waitUntilExit()
            }
        }
        let deadline = ContinuousClock.now + .seconds(5)
        while !FileManager.default.fileExists(atPath: ready.path), writer.isRunning, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(writer.isRunning && FileManager.default.fileExists(atPath: ready.path))

        let observer = try RecordingLibrary(root: libraryRoot)
        #expect(try await observer.load().pendingScreenVideos.isEmpty)
        await #expect(throws: RecordingLibraryError.captureInUse) {
            try await observer.finishScreenVideoSegment(draft.id, recovered: true)
        }
        try #require(kill(writer.processIdentifier, SIGKILL) == 0)
        writer.waitUntilExit()
        #expect(writer.terminationReason == .uncaughtSignal && writer.terminationStatus == SIGKILL)
        #expect(try await observer.load().pendingScreenVideos == [draft.id])
        let saved = try await observer.finishScreenVideoSegment(draft.id, recovered: true)
        #expect(saved.screenVideo?.recovered == true)
        let restored = try await observer.verifiedOriginalURL(for: saved.id)
        #expect(try Data(contentsOf: restored) == bytes)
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

    @Test func explicitSystemAudioExpectedTrackSurvivesRestoringTheOriginal() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("RecollectSystemAudio-\(UUID())")
        defer { try? FileManager.default.removeItem(at: base) }
        let library = try RecordingLibrary(root: base.appendingPathComponent("library"))
        let fixture = try #require(Data(base64Encoded: Self.movieWithAudio, options: .ignoreUnknownCharacters))
        let confirmedAt = Date(timeIntervalSince1970: 1_700_000_000)

        await #expect(throws: RecordingLibraryError.invalidManifest) {
            try await library.beginScreenVideoSegment(sessionID: UUID(), segmentIndex: 0, source: .window,
                                                      offsetSeconds: 0, audioSource: .system, userConfirmedAt: confirmedAt)
        }
        await #expect(throws: RecordingLibraryError.invalidManifest) {
            try await library.beginScreenVideoSegment(sessionID: UUID(), segmentIndex: 0, source: .display,
                                                      offsetSeconds: 0, audioSource: .system)
        }
        let videoOnly = try await library.beginScreenVideoSegment(sessionID: UUID(), segmentIndex: 0, source: .display,
                                                                   offsetSeconds: 0)
        let unexpectedAudio = try await library.screenVideoSegmentURL(for: videoOnly.id)
        try fixture.write(to: unexpectedAudio)
        await #expect(throws: RecordingLibraryError.invalidSource) {
            try await library.finishScreenVideoSegment(videoOnly.id)
        }
        let missingAudio = try await library.beginScreenVideoSegment(sessionID: UUID(), segmentIndex: 0, source: .display,
                                                                   offsetSeconds: 0, audioSource: .system, userConfirmedAt: confirmedAt)
        let missingURL = try await library.screenVideoSegmentURL(for: missingAudio.id)
        let videoFixture = try #require(Data(base64Encoded: Self.movie, options: .ignoreUnknownCharacters))
        try videoFixture.write(to: missingURL)
        await #expect(throws: RecordingLibraryError.invalidSource) {
            try await library.finishScreenVideoSegment(missingAudio.id)
        }

        let withAudio = try await library.beginScreenVideoSegment(sessionID: UUID(), segmentIndex: 0, source: .display,
                                                                 offsetSeconds: 0, audioSource: .system, userConfirmedAt: confirmedAt)
        let url = try await library.screenVideoSegmentURL(for: withAudio.id)
        try fixture.write(to: url)
        let observations = try #require(ScreenVideoOrigin.ObservedFrames(firstOffsetSeconds: 0.125, lastOffsetSeconds: 0.875))
        let audioObservation = try #require(ScreenVideoOrigin.ObservedFrames(firstOffsetSeconds: 0.150, lastOffsetSeconds: 0.325))
        let saved = try await library.finishScreenVideoSegment(withAudio.id, observedFrames: observations, observedAudio: audioObservation)
        #expect(saved.screenVideo?.segment.audioSource == .system)
        #expect(saved.screenVideo?.observedFrames == observations)
        #expect(saved.screenVideo?.observedAudio == audioObservation)
        let audio = try #require(saved.screenVideo?.audioTrackRange)
        #expect(abs(audio.durationSeconds - 0.25) < 0.01)
        #expect(Set(try await library.load().pendingScreenVideos) == [videoOnly.id, missingAudio.id])

        let destination = base.appendingPathComponent("export")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
        let package = try await library.exportSourcePackage(for: saved.id, to: destination)
        let restoredLibrary = try RecordingLibrary(root: base.appendingPathComponent("restored"))
        let restored = try await restoredLibrary.importSourcePackage(at: package)
        #expect(restored.screenVideo == saved.screenVideo)
        let restoredURL = try await restoredLibrary.verifiedOriginalURL(for: restored.id)
        #expect(try Data(contentsOf: restoredURL) == fixture)
    }

    @Test func appAudioRequiresAnExplicitApplicationAndRetainsItsIdentifier() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("RecollectAppAudio-\(UUID())")
        defer { try? FileManager.default.removeItem(at: base) }
        let library = try RecordingLibrary(root: base)
        let session = UUID()
        let confirmation = Date(timeIntervalSince1970: 1_700_000_000)
        await #expect(throws: RecordingLibraryError.invalidManifest) {
            try await library.beginScreenVideoSegment(sessionID: session, segmentIndex: 0, source: .application,
                                                      offsetSeconds: 0, audioSource: .application, userConfirmedAt: confirmation)
        }
        await #expect(throws: RecordingLibraryError.invalidManifest) {
            try await library.beginScreenVideoSegment(sessionID: session, segmentIndex: 0, source: .display,
                                                      offsetSeconds: 0, audioSource: .application, userConfirmedAt: confirmation,
                                                      applicationBundleIdentifier: "com.example.fixture")
        }
        let draft = try await library.beginScreenVideoSegment(sessionID: session, segmentIndex: 0, source: .application,
                                                              offsetSeconds: 0, audioSource: .application, userConfirmedAt: confirmation,
                                                              applicationBundleIdentifier: "com.example.fixture")
        let url = try await library.screenVideoSegmentURL(for: draft.id)
        let fixture = try #require(Data(base64Encoded: Self.movieWithAudio, options: .ignoreUnknownCharacters))
        try fixture.write(to: url)
        let saved = try await library.finishScreenVideoSegment(draft.id)
        let reopened = try RecordingLibrary(root: base)
        #expect(try await reopened.load().recordings == [saved])
        #expect(saved.screenVideo?.segment.applicationBundleIdentifier == "com.example.fixture")
        #expect(saved.screenVideo?.segment.audioSource == .application)
        #expect(saved.screenVideo?.audioTrackRange != nil)
    }

    @Test func isolatedTracksNeedDistinctRolesAndSurvivePackageRestore() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("RecollectIsolatedAudio-\(UUID())")
        defer { try? FileManager.default.removeItem(at: base) }
        let library = try RecordingLibrary(root: base.appendingPathComponent("library"))
        let fixture = base.appendingPathComponent("fixture.mov")
        let bytes = try #require(Data(base64Encoded: Self.movieWithAudio, options: .ignoreUnknownCharacters))
        try bytes.write(to: fixture)
        let roles: [ScreenVideoOrigin.IsolatedAudioTrack.Role] = [.system, .microphone]
        for secondRole in roles {
            let draft = try await library.beginScreenVideoSegment(sessionID: UUID(), segmentIndex: 0, source: .display,
                                                                  offsetSeconds: 0, audioSource: .systemAndMicrophone,
                                                                  userConfirmedAt: Date(), microphoneDeviceUID: "synthetic-device")
            let movie = try await library.screenVideoSegmentURL(for: draft.id)
            try await Self.writeTwoAudioTracks(from: fixture, to: movie, secondRole: secondRole)
            if secondRole == .system {
                await #expect(throws: RecordingLibraryError.invalidSource) {
                    try await library.finishScreenVideoSegment(draft.id)
                }
                #expect(try await library.load().pendingScreenVideos.contains(draft.id))
                continue
            }
            let original = try Data(contentsOf: movie)
            let recording = try await library.finishScreenVideoSegment(draft.id)
            let origin = try #require(recording.screenVideo)
            let tracks = try #require(origin.isolatedAudioTracks)
            #expect(Set(tracks.map(\.role)) == [.system, .microphone])
            #expect(Set(tracks.map(\.trackID)).count == 2)
            #expect(origin.segment.microphoneDeviceUID == "synthetic-device")
            #expect(!origin.hasSingleAudioTrack)

            let destination = base.appendingPathComponent("export")
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
            let package = try await library.exportSourcePackage(for: recording.id, to: destination)
            let restored = try RecordingLibrary(root: base.appendingPathComponent("restored"))
            let copy = try await restored.importSourcePackage(at: package)
            #expect(copy.screenVideo == origin)
            let restoredURL = try await restored.verifiedOriginalURL(for: copy.id)
            #expect(try Data(contentsOf: restoredURL) == original)
        }
    }

    @Test func appAndMicrophoneCaptureRequiresMatchingAppAudioAndPreservesBothSources() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("RecollectAppMicrophone-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let library = try RecordingLibrary(root: root)
        let fixture = root.appendingPathComponent("fixture.mov")
        let original = try #require(Data(base64Encoded: Self.movieWithAudio, options: .ignoreUnknownCharacters))
        try original.write(to: fixture)

        await #expect(throws: RecordingLibraryError.invalidManifest) {
            try await library.beginScreenVideoSegment(sessionID: UUID(), segmentIndex: 0, source: .application,
                offsetSeconds: 0, audioSource: .applicationAndMicrophone, userConfirmedAt: Date(),
                applicationBundleIdentifier: "com.example.meeting")
        }
        let roles: [ScreenVideoOrigin.IsolatedAudioTrack.Role] = [.system, .application]
        for role in roles {
            let draft = try await library.beginScreenVideoSegment(sessionID: UUID(), segmentIndex: 0, source: .application,
                offsetSeconds: 0, audioSource: .applicationAndMicrophone, userConfirmedAt: Date(),
                applicationBundleIdentifier: "com.example.meeting", microphoneDeviceUID: "fixture-mic")
            let movie = try await library.screenVideoSegmentURL(for: draft.id)
            try await Self.writeTwoAudioTracks(from: fixture, to: movie, firstRole: role, secondRole: .microphone)
            if role == .system {
                await #expect(throws: RecordingLibraryError.invalidSource) {
                    try await library.finishScreenVideoSegment(draft.id)
                }
            } else {
                let saved = try await library.finishScreenVideoSegment(draft.id)
                let reopened = try RecordingLibrary(root: root)
                let origin = try #require(saved.screenVideo)
                let tracks = try #require(origin.isolatedAudioTracks)
                #expect(Set(tracks.map(\.role)) == [.application, .microphone])
                #expect(origin.segment.applicationBundleIdentifier == "com.example.meeting")
                #expect(origin.segment.microphoneDeviceUID == "fixture-mic")
                #expect(try await reopened.load().recordings == [saved])
            }
        }
    }

    @Test func audioOnlyCaptureRejectsVideoAndRestoresIndependentAppAndMicrophoneTracks() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("RecollectAudioOnly-\(UUID())")
        defer { try? FileManager.default.removeItem(at: base) }
        let library = try RecordingLibrary(root: base.appendingPathComponent("library"))
        let fixture = base.appendingPathComponent("fixture.mov")
        let bytes = try #require(Data(base64Encoded: Self.movieWithAudio, options: .ignoreUnknownCharacters))
        try bytes.write(to: fixture)
        await #expect(throws: RecordingLibraryError.invalidManifest) {
            try await library.beginScreenVideoSegment(sessionID: UUID(), segmentIndex: 0, source: .display,
                offsetSeconds: 0, audioSource: .system, userConfirmedAt: Date(), audioOnly: true)
        }

        for includesVideo in [true, false] {
            let draft = try await library.beginScreenVideoSegment(sessionID: UUID(), segmentIndex: 0, source: .application,
                offsetSeconds: 0, audioSource: .applicationAndMicrophone, userConfirmedAt: Date(),
                applicationBundleIdentifier: "com.example.fixture", microphoneDeviceUID: "fixture", audioOnly: true)
            let pending = try await library.screenVideoSegmentURL(for: draft.id)
            try await Self.writeTwoAudioTracks(from: fixture, to: pending, firstRole: .application, secondRole: .microphone,
                                               includesVideo: includesVideo)
            if includesVideo {
                await #expect(throws: RecordingLibraryError.invalidSource) {
                    try await library.finishScreenVideoSegment(draft.id)
                }
                continue
            }

            let written = try Data(contentsOf: pending)
            let microphone = try #require(ScreenVideoOrigin.ObservedFrames(firstOffsetSeconds: 0.05, lastOffsetSeconds: 0.3))
            let saved = try await library.finishScreenVideoSegment(draft.id, observedMicrophone: microphone)
            let origin = try #require(saved.screenVideo)
            #expect(!origin.segment.includesVideo)
            #expect(origin.trackRange == nil && origin.observedFrames == nil)
            #expect(origin.observedMicrophone == microphone)
            let tracks = try #require(origin.isolatedAudioTracks)
            #expect(Set(tracks.map(\.role)) == [.application, .microphone])

            let exports = base.appendingPathComponent("exports")
            try FileManager.default.createDirectory(at: exports, withIntermediateDirectories: false)
            let package = try await library.exportSourcePackage(for: saved.id, to: exports)
            let restored = try RecordingLibrary(root: base.appendingPathComponent("restored"))
            let copy = try await restored.importSourcePackage(at: package)
            #expect(copy.screenVideo == origin)
            let original = try await restored.verifiedOriginalURL(for: copy.id)
            #expect(try Data(contentsOf: original) == written)
        }
    }

    fileprivate static func writeTwoAudioTracks(from source: URL, to url: URL,
                                            firstRole: ScreenVideoOrigin.IsolatedAudioTrack.Role = .system,
                                            secondRole: ScreenVideoOrigin.IsolatedAudioTrack.Role,
                                            includesVideo: Bool = true) async throws {
        let asset = AVURLAsset(url: source)
        let video = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let audio = try #require(try await asset.loadTracks(withMediaType: .audio).first)
        let videoFormat = try #require(try await video.load(.formatDescriptions).first)
        let audioFormat = try #require(try await audio.load(.formatDescriptions).first)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let reader = try AVAssetReader(asset: asset)
        let videoOutput = AVAssetReaderTrackOutput(track: video, outputSettings: nil)
        let audioOutput = AVAssetReaderTrackOutput(track: audio, outputSettings: nil)
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: videoFormat)
        let audioInputs = [firstRole, secondRole].map { role in
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: audioFormat)
            let title = AVMutableMetadataItem()
            title.identifier = .commonIdentifierTitle
            title.value = role.rawValue as NSString
            input.metadata = [title]
            return input
        }
        let videoInputs = includesVideo ? [videoInput] : []
        if includesVideo { reader.add(videoOutput) }
        reader.add(audioOutput)
        for input in videoInputs + audioInputs { writer.add(input) }
        try #require(reader.startReading())
        try #require(writer.startWriting())
        writer.startSession(atSourceTime: .zero)

        let paths = includesVideo ? [(videoOutput, videoInputs), (audioOutput, audioInputs)] : [(audioOutput, audioInputs)]
        for (output, inputs) in paths {
            while let sample = output.copyNextSampleBuffer() {
                let deadline = ContinuousClock.now + .seconds(3)
                while !inputs.allSatisfy(\.isReadyForMoreMediaData), writer.status == .writing, ContinuousClock.now < deadline {
                    try await Task.sleep(for: .milliseconds(5))
                }
                for input in inputs { try #require(input.isReadyForMoreMediaData && input.append(sample)) }
            }
            for input in inputs { input.markAsFinished() }
        }
        try #require(reader.status == .completed)
        await writer.finishWriting()
        try #require(writer.status == .completed)
    }

    // Two 32×32 blue frames in a one-second self-contained MOV, generated for this test.
    fileprivate static let movie = """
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

    // The same synthetic video with a quarter second of synthetic AAC audio.
    fileprivate static let movieWithAudio = """
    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
    """
}

extension LocalVisualTextTests {
    @Test func restoredLabeledClipCanDecodeItsLinkedFrameWithoutRecognition() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("RecollectFrameReview-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let library = try RecordingLibrary(root: root.appendingPathComponent("source"))
        let draft = try await library.beginScreenVideoSegment(sessionID: UUID(), segmentIndex: 0, source: .window, offsetSeconds: 0)
        let output = try await library.screenVideoSegmentURL(for: draft.id)
        try #require(Data(base64Encoded: ScreenVideoStorageTests.movie, options: .ignoreUnknownCharacters)).write(to: output)
        let recording = try await library.finishScreenVideoSegment(draft.id)
        let labeled = try await library.saveOrganization(for: recording.id, project: "Atlas", tags: ["demo"], expectedRevision: nil)
        let note = "- Screen frame at 00:00.147 <!-- recollect-frame \(recording.sha256) 147 -->"
        _ = try await library.saveNote(for: recording.id, text: note, expectedRevision: nil)

        let exports = root.appendingPathComponent("exports", isDirectory: true)
        try FileManager.default.createDirectory(at: exports, withIntermediateDirectories: false)
        let package = try await library.exportSourcePackage(for: recording.id, to: exports)
        let receiver = try RecordingLibrary(root: root.appendingPathComponent("receiver"))
        let restored = try await receiver.importSourcePackage(at: package)
        #expect(restored.organization == labeled.organization)
        #expect(restored.screenVideo == recording.screenVideo)
        #expect(try await receiver.note(for: restored.id)?.text == note)

        let input = JobInput(assetID: restored.id, sha256: recording.sha256)
        let snapshot = try await receiver.verifiedFileJobInput(input)
        let frame = try await LocalMovieFrameReview.frame(from: snapshot, at: 0.147, exactTime: true)
        #expect(frame.image.width == 32 && frame.image.height == 32)
        #expect((0...1).contains(frame.seconds))
        await #expect(throws: LocalMovieFrameReview.InvalidFrame.self) {
            try await LocalMovieFrameReview.frame(from: snapshot, at: 2, exactTime: true)
        }
    }

    @Test func aVerifiedScreenClipSuppliesTheActualFrameTimeForLocalTextReview() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("RecollectMovieText-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let library = try RecordingLibrary(root: root)
        let draft = try await library.beginScreenVideoSegment(sessionID: UUID(), segmentIndex: 0, source: .window, offsetSeconds: 0)
        let destination = try await library.screenVideoSegmentURL(for: draft.id)
        let fixture = try #require(Data(base64Encoded: ScreenVideoStorageTests.movie, options: .ignoreUnknownCharacters))
        try fixture.write(to: destination)
        let recording = try await library.finishScreenVideoSegment(draft.id)
        let input = JobInput(assetID: recording.id, sha256: recording.sha256)
        let snapshot = try await library.verifiedFileJobInput(input)

        let frame = try await LocalVisualText.recognizeMovieFrame(snapshot, at: 0.1)
        let time = try #require(frame.frameSeconds)
        #expect((0...1).contains(time))
        #expect(frame.lines.isEmpty)
        await #expect(throws: LocalMovieFrameReview.InvalidFrame.self) {
            try await LocalVisualText.recognizeMovieFrame(snapshot, at: 2)
        }
    }
}

extension JobInputFileSnapshotTests {
    @Test func verifiedSpeechUsesAnExplicitRoleAndSeparateJobIdentityForEachTrack() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("RecollectIsolatedSpeech-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let library = try RecordingLibrary(root: root)
        let fixture = root.appendingPathComponent("fixture.mov")
        let original = try #require(Data(base64Encoded: ScreenVideoStorageTests.movieWithAudio, options: .ignoreUnknownCharacters))
        try original.write(to: fixture)
        let draft = try await library.beginScreenVideoSegment(sessionID: UUID(), segmentIndex: 0, source: .display,
            offsetSeconds: 0, audioSource: .systemAndMicrophone, userConfirmedAt: Date(), microphoneDeviceUID: "fixture")
        let url = try await library.screenVideoSegmentURL(for: draft.id)
        try await ScreenVideoStorageTests.writeTwoAudioTracks(from: fixture, to: url, secondRole: .microphone)
        let recording = try await library.finishScreenVideoSegment(draft.id)
        let input = JobInput(assetID: recording.id, sha256: recording.sha256)
        var snapshot: JobInputFileSnapshot? = try await library.verifiedFileJobInput(input)
        await #expect(throws: MonoPCM16Error.unsupportedOrInvalid) {
            try await MonoPCM16.speechInput(from: #require(snapshot))
        }

        func context(_ role: SpeechJobContext.AudioRole) -> SpeechJobContext {
            SpeechJobContext(scopeID: "scope", settingsRevision: "settings", policyRevision: "policy",
                authorizationRevision: "auth", pipelineVersion: "movie-speech", runtimeID: "apple-speech",
                runtimeVersion: "unreported", modelID: "system", modelVersion: "unreported", capturedAudioRole: role)
        }
        let system = try await MonoPCM16.speechInput(from: #require(snapshot), role: .system)
        let microphone = try await MonoPCM16.speechInput(from: #require(snapshot), role: .microphone)
        #expect(system.sourceInput == input && microphone.sourceInput == input)
        #expect(system.frameCount > 0 && microphone.frameCount > 0)
        let systemPlan = try SpeechJobPlan(verifiedAudio: system, localeIdentifier: "en-US", context: context(.system))
        let micPlan = try SpeechJobPlan(verifiedAudio: microphone, localeIdentifier: "en-US", context: context(.microphone))
        #expect(try systemPlan.identity(at: 0).fingerprint() != micPlan.identity(at: 0).fingerprint())
        #expect(throws: SpeechJobPlanError.unverifiedSource) {
            try SpeechJobPlan(verifiedAudio: system, localeIdentifier: "en-US", context: context(.microphone))
        }
        snapshot = nil
        let next = try await library.verifiedFileJobInput(input)
        #expect(next.input == input)
    }

    @Test func aCapturedMovieSuppliesLocalSpeechSamplesFromItsVerifiedSnapshot() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("RecollectMovieSpeech-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let library = try RecordingLibrary(root: root)
        let draft = try await library.beginScreenVideoSegment(sessionID: UUID(), segmentIndex: 0, source: .display,
                                                              offsetSeconds: 0, audioSource: .system, userConfirmedAt: Date())
        let destination = try await library.screenVideoSegmentURL(for: draft.id)
        let original = try #require(Data(base64Encoded: ScreenVideoStorageTests.movieWithAudio, options: .ignoreUnknownCharacters))
        try original.write(to: destination)
        let recording = try await library.finishScreenVideoSegment(draft.id)
        let input = JobInput(assetID: recording.id, sha256: recording.sha256)
        let snapshot = try await library.verifiedFileJobInput(input)

        let audio = try await MonoPCM16.speechInput(from: snapshot)
        #expect(audio.sourceInput == input)
        let duration = Double(audio.frameCount) / Double(audio.sampleRate)
        #expect((0.15...0.40).contains(duration))
        let samples = try audio.readFrames(start: 0, count: min(Int(audio.frameCount), 8_192))
        #expect(samples.contains { abs($0) > 0.001 })
        let jobs = try JobStore(root: root.appendingPathComponent("jobs"))
        let context = SpeechJobContext(scopeID: "scope", settingsRevision: "settings1", policyRevision: "policy1",
            authorizationRevision: "auth1", pipelineVersion: "movie-speech", runtimeID: "apple-speech", runtimeVersion: "unreported",
            modelID: "system", modelVersion: "unreported")
        let denied = try await SpeechSourceRun.runWithRevalidatedInput(store: jobs, library: library, snapshot: snapshot,
            localeIdentifier: "en-US", context: context, leaseDuration: 60, sourceAllows: { _ in false },
            policyAllows: { _ in true }, recognize: { _, _ in
                Issue.record("A denied screen clip must not reach recognition")
                throw MonoPCM16Error.unsupportedOrInvalid
            })
        guard case .stopped(index: 0, reason: .policyDenied) = denied else {
            Issue.record("Expected the source policy to stop the clip")
            return
        }
        #expect(try await jobs.registeredJobs().jobs.isEmpty)

        let approved = try await SpeechSourceRun.runWithRevalidatedInput(store: jobs, library: library, snapshot: snapshot,
            localeIdentifier: "en-US", context: context, leaseDuration: 60, sourceAllows: { $0 == input },
            policyAllows: { $0.inputs == [input] }, recognize: { chunk, locale in
                #expect(chunk.sourceInput == input)
                let word = LocalSpeechWord(text: "fixture", startSeconds: 0, durationSeconds: 0, confidence: 0.5)
                let transcript = try AppleOnDeviceSpeech.validate(localeIdentifier: locale, text: "fixture", words: [word], duration: chunk.durationSeconds)
                return SpeechChunkRecognition(chunk: chunk, transcript: transcript)
            })
        guard case .completed(let transcript, let approvals) = approved else {
            Issue.record("Expected an approved transcript for the screen clip")
            return
        }
        #expect(transcript.chunks.count == 1 && approvals.count == 1)
        let reviewed = try await SpeechSourceRun.reviewSaved(store: jobs, library: library, snapshot: snapshot,
            localeIdentifier: "en-US", context: context, sourceAllows: { $0 == input }, policyAllows: { $0.inputs == [input] })
        guard case .completed(let saved, let savedApprovals) = reviewed else {
            Issue.record("Expected the approved transcript to reopen")
            return
        }
        #expect(saved.chunks == transcript.chunks && savedApprovals == approvals)
        let reopened = try await library.verifiedOriginalURL(for: recording.id)
        #expect(try Data(contentsOf: reopened) == original)
    }
}
