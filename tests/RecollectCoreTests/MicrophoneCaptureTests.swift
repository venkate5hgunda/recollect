import AVFoundation
import Foundation
import Testing
@testable import RecollectCore

struct MicrophoneCaptureTests {
    @Test func sealedAudioSurvivesRestartWithTimelineAndIntegrity() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let library = try RecordingLibrary(root: root)
        let session = UUID()
        let authorization = MicrophoneCaptureAuthorization(userConfirmedAt: Date())
        let draft = try await library.beginMicrophoneSegment(
            sessionID: session, segmentIndex: 2, offsetSeconds: 12.125, inputDeviceUID: "test-input",
            authorization: authorization
        )
        let url = try await library.microphoneSegmentURL(for: draft.id)
        try writeAudio(url)
        let originalBytes = try Data(contentsOf: url)
        #expect(try await library.load().pendingCaptures.isEmpty)
        let recording = try await library.finishMicrophoneSegment(draft.id)
        #expect(recording.id == draft.id)
        #expect(recording.capture?.sessionID == session)
        #expect(recording.capture?.segmentIndex == 2)
        #expect(recording.capture?.offsetSeconds == 12.125)
        #expect(recording.capture?.durationSeconds == 0.5)
        #expect(recording.capture?.recovered == false)
        #expect(recording.capture?.authorization == authorization)
        let reopened = try RecordingLibrary(root: root)
        let snapshot = try await reopened.load()
        #expect(snapshot.recordings == [recording])
        #expect(snapshot.pendingCaptures.isEmpty && snapshot.issues.isEmpty)
        let verified = try await reopened.verifiedOriginalURL(for: draft.id)
        #expect(try Data(contentsOf: verified) == originalBytes)
        #expect(!FileManager.default.fileExists(atPath: url.path))
        let attrs = try FileManager.default.attributesOfItem(atPath: verified.path)
        #expect((attrs[.posixPermissions] as? NSNumber)?.intValue == 0o600)
    }

    @Test func exportedMicrophonePackagePreservesCaptureProvenance() async throws {
        let root = temporaryRoot()
        let destination = root.deletingLastPathComponent().appendingPathComponent("RecollectExportCapture-\(UUID())")
        let restoredRoot = root.deletingLastPathComponent().appendingPathComponent("RecollectRestoredCapture-\(UUID())")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: destination)
            try? FileManager.default.removeItem(at: restoredRoot)
        }
        let library = try RecordingLibrary(root: root)
        let authorization = MicrophoneCaptureAuthorization(userConfirmedAt: Date())
        let draft = try await library.beginMicrophoneSegment(sessionID: UUID(), segmentIndex: 1, offsetSeconds: 2.5,
                                                             inputDeviceUID: "test-input", authorization: authorization)
        let pending = try await library.microphoneSegmentURL(for: draft.id)
        try writeAudio(pending)
        let bytes = try Data(contentsOf: pending)
        let recording = try await library.finishMicrophoneSegment(draft.id)
        let package = try await library.exportSourcePackage(for: recording.id, to: destination)
        #expect(try Data(contentsOf: package.appendingPathComponent(recording.storedFilename)) == bytes)
        let manifest = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: package.appendingPathComponent("manifest.json"))) as? [String: Any])
        let exported = try #require(manifest["recording"] as? [String: Any])
        let capture = try #require(exported["capture"] as? [String: Any])
        #expect(manifest["schemaVersion"] as? Int == 2)
        #expect(capture["inputDeviceUID"] as? String == "test-input")
        #expect(capture["segmentIndex"] as? Int == 1)
        let restoredLibrary = try RecordingLibrary(root: restoredRoot)
        let restored = try await restoredLibrary.importSourcePackage(at: package)
        #expect(restored.capture == recording.capture && restored.packageRestore != nil)
        let verified = try await restoredLibrary.verifiedOriginalURL(for: restored.id)
        #expect(try Data(contentsOf: verified) == bytes)
        let repackaged = try await restoredLibrary.exportSourcePackage(for: restored.id, to: destination)
        let repackagedManifest = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: repackaged.appendingPathComponent("manifest.json"))) as? [String: Any])
        #expect(repackagedManifest["schemaVersion"] as? Int == 3)
    }

    @Test func releasedCaptureOwnershipCanBeReacquiredImmediately() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let writer = try RecordingLibrary(root: root)
        let recovery = try RecordingLibrary(root: root)
        let session = UUID()
        for index in 0..<12 {
            let draft = try await writer.beginMicrophoneSegment(
                sessionID: session, segmentIndex: index, offsetSeconds: Double(index), inputDeviceUID: "test",
                authorization: .init(userConfirmedAt: Date()))
            let url = try await writer.microphoneSegmentURL(for: draft.id)
            try writeAudio(url)
            await #expect(throws: RecordingLibraryError.captureInUse) {
                try await recovery.finishMicrophoneSegment(draft.id, recovered: true)
            }
            try await writer.abandonMicrophoneSegment(draft.id)
            let recovered = try await recovery.finishMicrophoneSegment(draft.id, recovered: true)
            #expect(recovered.id == draft.id)
        }
    }

    @Test func recoversClosedSegmentsAndDoesNotDuplicateAfterInterruptedCleanup() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let library = try RecordingLibrary(root: root)
        let draft = try await library.beginMicrophoneSegment(
            sessionID: UUID(), segmentIndex: 0, offsetSeconds: 0, inputDeviceUID: "test-input", authorization: .init(userConfirmedAt: Date())
        )
        let url = try await library.microphoneSegmentURL(for: draft.id)
        try writeAudio(url)
        let metadata = try Data(contentsOf: url.deletingLastPathComponent().appendingPathComponent("capture.json"))
        let audio = try Data(contentsOf: url)
        // A terminated writer releases its OS ownership lock. Retain audio, then reopen.
        try await library.abandonMicrophoneSegment(draft.id)
        let reopened = try RecordingLibrary(root: root)
        let recovered = try await reopened.finishMicrophoneSegment(draft.id, recovered: true)
        #expect(recovered.capture?.recovered == true)
        // Simulate publication succeeding while pending-directory cleanup was interrupted.
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try metadata.write(to: url.deletingLastPathComponent().appendingPathComponent("capture.json"))
        try audio.write(to: url)
        let retried = try await reopened.finishMicrophoneSegment(draft.id, recovered: true)
        #expect(retried == recovered)
        #expect(try await reopened.load().recordings.count == 1)
        #expect(try await reopened.load().pendingCaptures.isEmpty)
    }

    @Test func invalidAndLinkedPendingAudioIsPreservedWithoutPublication() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let library = try RecordingLibrary(root: root)
        let draft = try await library.beginMicrophoneSegment(
            sessionID: UUID(), segmentIndex: 0, offsetSeconds: 0, inputDeviceUID: "test-input", authorization: .init(userConfirmedAt: Date())
        )
        let url = try await library.microphoneSegmentURL(for: draft.id)
        let invalid = Data("not audio".utf8)
        try invalid.write(to: url)
        try await library.abandonMicrophoneSegment(draft.id)
        await #expect(throws: (any Error).self) { try await library.finishMicrophoneSegment(draft.id, recovered: true) }
        #expect(try Data(contentsOf: url) == invalid)
        #expect(try await library.load().recordings.isEmpty)
        let target = root.appendingPathComponent("target.caf")
        try writeAudio(target)
        try FileManager.default.removeItem(at: url)
        try FileManager.default.createSymbolicLink(at: url, withDestinationURL: target)
        await #expect(throws: RecordingLibraryError.invalidSource) {
            try await library.finishMicrophoneSegment(draft.id, recovered: true)
        }
        #expect(try await library.load().pendingCaptures == [draft.id])
    }

    @Test func publicationRetryRejectsDifferentPendingBytesAndPreservesAcceptedOriginal() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let library = try RecordingLibrary(root: root)
        let draft = try await library.beginMicrophoneSegment(
            sessionID: UUID(), segmentIndex: 0, offsetSeconds: 0, inputDeviceUID: "test-input", authorization: .init(userConfirmedAt: Date())
        )
        let url = try await library.microphoneSegmentURL(for: draft.id)
        try writeAudio(url)
        let metadataURL = url.deletingLastPathComponent().appendingPathComponent("capture.json")
        let metadata = try Data(contentsOf: metadataURL)
        let saved = try await library.finishMicrophoneSegment(draft.id)
        let verified = try await library.verifiedOriginalURL(for: saved.id)
        let acceptedBytes = try Data(contentsOf: verified)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try metadata.write(to: metadataURL)
        var changedBytes = acceptedBytes
        changedBytes[changedBytes.count - 1] ^= 1
        try changedBytes.write(to: url)
        await #expect(throws: RecordingLibraryError.integrityCheckFailed) {
            try await library.finishMicrophoneSegment(draft.id, recovered: true)
        }
        #expect(try Data(contentsOf: url) == changedBytes)
        #expect(try Data(contentsOf: verified) == acceptedBytes)
        #expect(try await library.load().recordings == [saved])
    }

    @Test func unreadablePendingAreaDoesNotHideAcceptedImports() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let library = try RecordingLibrary(root: root)
        let source = root.appendingPathComponent("ordinary.txt")
        try Data("source".utf8).write(to: source)
        let imported = try await library.importFile(at: source)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("PendingCaptures"), withDestinationURL: root)
        let snapshot = try await library.load()
        #expect(snapshot.recordings == [imported])
        #expect(snapshot.issues.count == 1 && snapshot.pendingCaptures.isEmpty)
        await #expect(throws: (any Error).self) {
            try await library.beginMicrophoneSegment(sessionID: UUID(), segmentIndex: 0, offsetSeconds: 0, inputDeviceUID: "test", authorization: .init(userConfirmedAt: Date()))
        }
        _ = try await library.verifiedOriginalURL(for: imported.id)
    }

    @Test func rejectsInvalidTimelineAndCorruptCaptureMetadataBesideImports() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let library = try RecordingLibrary(root: root)
        await #expect(throws: RecordingLibraryError.invalidManifest) {
            try await library.beginMicrophoneSegment(sessionID: UUID(), segmentIndex: 0, offsetSeconds: -.infinity, inputDeviceUID: "test", authorization: .init(userConfirmedAt: Date()))
        }
        let draft = try await library.beginMicrophoneSegment(
            sessionID: UUID(), segmentIndex: 0, offsetSeconds: 0, inputDeviceUID: "test-input", authorization: .init(userConfirmedAt: Date())
        )
        let url = try await library.microphoneSegmentURL(for: draft.id)
        try Data("broken".utf8).write(to: url.deletingLastPathComponent().appendingPathComponent("capture.json"))
        try await library.abandonMicrophoneSegment(draft.id)
        let source = root.appendingPathComponent("ordinary.txt")
        try Data("source".utf8).write(to: source)
        let imported = try await library.importFile(at: source)
        let snapshot = try await library.load()
        #expect(snapshot.recordings == [imported])
        #expect(imported.capture == nil)
        #expect(snapshot.issues.count == 1 && snapshot.pendingCaptures.isEmpty)
    }

    @Test(arguments: ["settingsRevision", "noticeRevision", "schemaVersion"])
    func rejectsUnknownCaptureSettingsAndDraftVersions(field: String) async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let library = try RecordingLibrary(root: root)
        let draft = try await library.beginMicrophoneSegment(
            sessionID: UUID(), segmentIndex: 0, offsetSeconds: 0, inputDeviceUID: "test-input",
            authorization: .init(userConfirmedAt: Date())
        )
        let url = try await library.microphoneSegmentURL(for: draft.id)
        try writeAudio(url)
        let bytes = try Data(contentsOf: url)
        let metadata = url.deletingLastPathComponent().appendingPathComponent("capture.json")
        var json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: metadata)) as? [String: Any])
        if field == "schemaVersion" {
            json[field] = 99
        } else {
            var authorization = try #require(json["authorization"] as? [String: Any])
            authorization[field] = field == "settingsRevision" ? "unknown" : 99
            json["authorization"] = authorization
        }
        try JSONSerialization.data(withJSONObject: json).write(to: metadata)
        try await library.abandonMicrophoneSegment(draft.id)
        await #expect(throws: RecordingLibraryError.invalidManifest) {
            try await library.finishMicrophoneSegment(draft.id, recovered: true)
        }
        #expect(try Data(contentsOf: url) == bytes)
        #expect(try await library.load().recordings.isEmpty)
    }

    @Test func recoveryCannotFinalizeOrRemoveAnActiveWritersAudio() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let writer = try RecordingLibrary(root: root)
        let recovery = try RecordingLibrary(root: root)
        let draft = try await writer.beginMicrophoneSegment(
            sessionID: UUID(), segmentIndex: 0, offsetSeconds: 0, inputDeviceUID: "test",
            authorization: .init(userConfirmedAt: Date())
        )
        let source = try await writer.microphoneSegmentURL(for: draft.id)
        try writeAudio(source)
        let bytes = try Data(contentsOf: source)
        #expect(try await recovery.load().pendingCaptures.isEmpty)
        await #expect(throws: RecordingLibraryError.captureInUse) {
            try await recovery.finishMicrophoneSegment(draft.id, recovered: true)
        }
        await #expect(throws: RecordingLibraryError.captureInUse) {
            try await writer.finishMicrophoneSegment(draft.id, recovered: true)
        }
        #expect(try Data(contentsOf: source) == bytes)
        try await writer.abandonMicrophoneSegment(draft.id)
        #expect(try await recovery.load().pendingCaptures == [draft.id])
        let saved = try await recovery.finishMicrophoneSegment(draft.id, recovered: true)
        #expect(try await writer.load().recordings == [saved])
    }

    @Test func abandoningPreparationRemovesEmptyDraftButPreservesCapturedOrUnknownBytes() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let library = try RecordingLibrary(root: root)
        for kind in ["empty", "prepared", "audio", "unknown"] {
            let draft = try await library.beginMicrophoneSegment(
                sessionID: UUID(), segmentIndex: 0, offsetSeconds: 0, inputDeviceUID: "test",
                authorization: .init(userConfirmedAt: Date())
            )
            let source = try await library.microphoneSegmentURL(for: draft.id)
            switch kind {
            case "prepared":
                let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
                _ = try AVAudioFile(forWriting: source, settings: format.settings)
            case "audio": try writeAudio(source)
            case "unknown": try Data("unknown audio bytes".utf8).write(to: source)
            default: break
            }
            let bytes = try Data(contentsOf: source)
            try await library.abandonMicrophoneSegment(draft.id, discardUnstarted: true)
            if kind == "empty" || kind == "prepared" {
                #expect(!FileManager.default.fileExists(atPath: source.deletingLastPathComponent().path))
            } else {
                #expect(try Data(contentsOf: source) == bytes)
                #expect(try await library.load().pendingCaptures.contains(draft.id))
            }
        }
    }

    @Test(arguments: [-1, Int.max])
    func rejectsSegmentIndicesThatCannotBeDisplayedOrIncremented(index: Int) async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let library = try RecordingLibrary(root: root)
        await #expect(throws: RecordingLibraryError.invalidManifest) {
            try await library.beginMicrophoneSegment(
                sessionID: UUID(), segmentIndex: index, offsetSeconds: 0, inputDeviceUID: "test",
                authorization: .init(userConfirmedAt: Date())
            )
        }
    }

    @Test func oversizedDecodedSegmentIndexFailsWithoutPublication() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let library = try RecordingLibrary(root: root)
        let draft = try await library.beginMicrophoneSegment(
            sessionID: UUID(), segmentIndex: 0, offsetSeconds: 0, inputDeviceUID: "test",
            authorization: .init(userConfirmedAt: Date())
        )
        let source = try await library.microphoneSegmentURL(for: draft.id)
        try writeAudio(source)
        let metadata = source.deletingLastPathComponent().appendingPathComponent("capture.json")
        var json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: metadata)) as? [String: Any])
        json["segmentIndex"] = Int.max
        try JSONSerialization.data(withJSONObject: json).write(to: metadata)
        await #expect(throws: RecordingLibraryError.invalidManifest) { try await library.finishMicrophoneSegment(draft.id) }
        #expect(try await library.load().recordings.isEmpty)
        #expect(FileManager.default.fileExists(atPath: source.path))
    }

    private func temporaryRoot() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("RecollectCaptureTests-\(UUID().uuidString)")
    }

    private func writeAudio(_ url: URL) throws {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 24_000))
        buffer.frameLength = 24_000
        let samples = try #require(buffer.floatChannelData?[0])
        for frame in 0..<24_000 { samples[frame] = Float(sin(Double(frame) * 2 * .pi * 440 / 48_000)) * 0.1 }
        // Deinitialization closes the source before the caller asks the library to seal it.
        let audio = try AVAudioFile(forWriting: url, settings: format.settings)
        try audio.write(from: buffer)
    }
}
