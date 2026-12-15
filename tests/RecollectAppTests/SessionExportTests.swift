import AVFoundation
import Foundation
import RecollectCore
import Testing
@testable import RecollectApp

@MainActor
struct SessionExportTests {
    @Test func aScreenSessionDoesNotExportMicrophoneSegmentsWithTheSameID() async throws {
        let fixture = try SessionExportFixture()
        defer { fixture.remove() }
        let model = LibraryModel(root: fixture.library)
        let store = try await model.openLibrary()
        let session = UUID()
        _ = try await fixture.segment(store: store, session: session, index: 0)

        #expect(model.exportSessionSources(.init(source: .screen, value: session), to: fixture.destination))
        try await waitForExport(model)
        #expect(model.errorMessage?.contains("No available saved segments") == true)
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.destination.path).isEmpty)
    }

    @Test func exportsOnlySelectedSessionWithSavedNotes() async throws {
        let fixture = try SessionExportFixture()
        defer { fixture.remove() }
        let model = LibraryModel(root: fixture.library)
        let store = try await model.openLibrary()
        let session = UUID()
        let first = try await fixture.segment(store: store, session: session, index: 0)
        let second = try await fixture.segment(store: store, session: session, index: 1)
        _ = try await fixture.segment(store: store, session: UUID(), index: 0)
        _ = try await store.saveNote(for: first.id, text: "Saved", expectedRevision: nil)
        #expect(model.exportSessionSources(.init(source: .microphone, value: session), to: fixture.destination))
        try await waitForExport(model)
        #expect(model.errorMessage == nil)
        #expect(model.exportMessage?.contains("2 available segment") == true)
        let packages = try FileManager.default.contentsOfDirectory(at: fixture.destination, includingPropertiesForKeys: nil)
        #expect(packages.count == 2)
        let firstPackage = try #require(packages.first { $0.lastPathComponent.contains(first.id.uuidString) })
        #expect(try String(contentsOf: firstPackage.appendingPathComponent("notes.md"), encoding: .utf8) == "Saved")
        #expect(packages.contains { $0.lastPathComponent.contains(second.id.uuidString) })
    }

    @Test func failureKeepsEarlierPackagesAndReportsPartialResult() async throws {
        let fixture = try SessionExportFixture()
        defer { fixture.remove() }
        let model = LibraryModel(root: fixture.library)
        let store = try await model.openLibrary()
        let session = UUID()
        let first = try await fixture.segment(store: store, session: session, index: 0)
        let second = try await fixture.segment(store: store, session: session, index: 1)
        let original = fixture.library.appendingPathComponent("Sessions").appendingPathComponent(second.id.uuidString)
            .appendingPathComponent(second.storedFilename)
        try Data("changed".utf8).write(to: original)
        #expect(model.exportSessionSources(.init(source: .microphone, value: session), to: fixture.destination))
        try await waitForExport(model)
        #expect(model.errorMessage?.contains("after 1 segment") == true)
        let packages = try FileManager.default.contentsOfDirectory(atPath: fixture.destination.path)
        #expect(packages.count == 1 && packages[0].contains(first.id.uuidString))
    }

    @Test func cancellationKeepsAndReportsCompletedPackages() async throws {
        let fixture = try SessionExportFixture()
        defer { fixture.remove() }
        let model = LibraryModel(root: fixture.library)
        let store = try await model.openLibrary()
        let session = UUID()
        let first = try await fixture.segment(store: store, session: session, index: 0)
        _ = try await fixture.segment(store: store, session: session, index: 1)
        let started = model.exportSessionSources(.init(source: .microphone, value: session), to: fixture.destination, afterPackage: { count in
            if count == 1 { withUnsafeCurrentTask { $0?.cancel() } }
        })
        #expect(started)
        try await waitForExport(model)
        #expect(model.errorMessage == nil && model.exportMessage?.contains("cancelled after 1") == true)
        let packages = try FileManager.default.contentsOfDirectory(atPath: fixture.destination.path)
        #expect(packages.count == 1 && packages[0].contains(first.id.uuidString))
    }

    private func waitForExport(_ model: LibraryModel) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(15))
        while model.isBusy && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        try #require(!model.isBusy)
    }
}

private struct SessionExportFixture {
    let base: URL
    var library: URL { base.appendingPathComponent("library") }
    var destination: URL { base.appendingPathComponent("destination") }

    init() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("RecollectSessionExport-\(UUID())")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    }

    func segment(store: RecordingLibrary, session: UUID, index: Int) async throws -> Recording {
        let draft = try await store.beginMicrophoneSegment(sessionID: session, segmentIndex: index,
            offsetSeconds: Double(index), inputDeviceUID: "fixture", authorization: .init(userConfirmedAt: Date()))
        let url = try await store.microphoneSegmentURL(for: draft.id)
        try writeAudio(url)
        return try await store.finishMicrophoneSegment(draft.id)
    }

    private func writeAudio(_ url: URL) throws {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 24_000))
        buffer.frameLength = 24_000
        let samples = try #require(buffer.floatChannelData?[0])
        for frame in 0..<24_000 { samples[frame] = Float(sin(Double(frame) * 2 * .pi * 440 / 48_000)) * 0.1 }
        let audio = try AVAudioFile(forWriting: url, settings: format.settings)
        try audio.write(from: buffer)
    }

    func remove() { try? FileManager.default.removeItem(at: base) }
}
