import AppKit
import AVFoundation
import Foundation
@testable import RecollectCore
import SwiftUI
import Testing
@testable import RecollectApp

/// Native UI renders, not HTML mockups. Capture is never started; every record is synthetic.
@MainActor
struct BrandVisualTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["RECOLLECT_SNAPSHOT_DIR"] != nil))
    func renderLocalDeletionSurface() async throws {
        let output = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["RECOLLECT_SNAPSHOT_DIR"]), isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("RecollectDeletionQA-\(UUID())")
        defer { try? FileManager.default.removeItem(at: base) }
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: false)
        let source = base.appendingPathComponent("Synthetic recording.txt")
        try Data("Synthetic local deletion verification.".utf8).write(to: source)
        let root = base.appendingPathComponent("library")
        let model = LibraryModel(root: root)
        let library = try await model.openLibrary()
        let recording = try await library.importFile(at: source)
        await model.refresh()
        model.selectedID = recording.id
        let recorder = ManualRecorder(library: model)
        try await capture(LibraryView(model: model, recorder: recorder), name: "local-deletion-available-light",
                          size: NSSize(width: 1050, height: 920), dark: false, output: output)
        let jobs = try JobStore(root: root.appendingPathComponent("Jobs"))
        try #require(try await jobs.beginSourceDeletionFence(JobInput(assetID: recording.id, sha256: recording.sha256)))
        await model.refresh()
        #expect(model.recordings.isEmpty && model.pendingSourceDeletions.count == 1)
        for dark in [false, true] {
            try await capture(LibraryView(model: model, recorder: recorder), name: "local-deletion-pending-\(dark ? "dark" : "light")",
                              size: NSSize(width: 760, height: 600), dark: dark, output: output)
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["RECOLLECT_SNAPSHOT_DIR"] != nil))
    func renderEveryExistingBrandSurfaceAndState() async throws {
        let output = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["RECOLLECT_SNAPSHOT_DIR"]), isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("RecollectBrandQA-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let empty = LibraryModel(root: root.appendingPathComponent("empty"))
        let library = LibraryModel(root: root.appendingPathComponent("populated"))
        await empty.refresh()
        await library.refresh()
        let source = root.appendingPathComponent("Authorized capture qualification — long filename for native truncation and metadata review.txt")
        try Data("Synthetic design verification fixture. No captured personal content.".utf8).write(to: source)
        let store = try await library.openLibrary()
        let recording = try await store.importFile(at: source)
        let matching = try await store.importFile(at: source)
        let captureModel = LibraryModel(root: root.appendingPathComponent("capture-fixture"))
        let captureStore = try await captureModel.openLibrary()
        let sessionID = UUID()
        var captureIDs: [UUID] = []
        for index in 0..<2 {
            let draft = try await captureStore.beginMicrophoneSegment(
                sessionID: sessionID, segmentIndex: index, offsetSeconds: Double(index), inputDeviceUID: "synthetic-input",
                authorization: MicrophoneCaptureAuthorization(userConfirmedAt: Date()))
            let url = try await captureStore.microphoneSegmentURL(for: draft.id)
            try writeSyntheticAudio(url)
            let segment = try await captureStore.finishMicrophoneSegment(draft.id)
            captureIDs.append(segment.id)
        }
        await captureModel.refresh()
        captureModel.selectedID = captureIDs.first
        let packageDirectory = root.appendingPathComponent("packages")
        try FileManager.default.createDirectory(at: packageDirectory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let sourcePackage = try await store.exportSourcePackage(for: recording.id, to: packageDirectory)
        let restoredRoot = root.appendingPathComponent("restored")
        let restoredStore = try RecordingLibrary(root: restoredRoot)
        let restored = try await restoredStore.importSourcePackage(at: sourcePackage)
        let restoredModel = LibraryModel(root: restoredRoot)
        await restoredModel.refresh()
        restoredModel.selectedID = restored.id
        let notesDraft = restoredModel.noteDraft(for: restored.id)
        await notesDraft.load(id: restored.id, model: restoredModel)
        notesDraft.text = "Notes remain unsaved until you select Save Notes."
        let issues = LibraryModel(root: root.appendingPathComponent("issues"))
        await issues.refresh()
        let damaged = root.appendingPathComponent("issues/Sessions/\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: damaged, withIntermediateDirectories: true)
        try Data("{invalid".utf8).write(to: damaged.appendingPathComponent("manifest.json"))
        await issues.refresh()
        await library.refresh()
        #expect(library.matchingOriginals(for: recording).map(\.id) == [matching.id])
        library.selectedID = recording.id
        let jobRoot = root.appendingPathComponent("job-fixture")
        let jobStore = try JobStore(root: jobRoot.appendingPathComponent("Jobs"))
        let registered = try await jobStore.enqueue(jobIdentity())
        let candidate = try await jobStore.claim(registered.id, duration: 60)
        let lease = try #require(candidate)
        #expect(try await jobStore.saveCheckpoint(JobCheckpoint(cursor: "fixture", completedUnits: 3, totalUnits: 8), for: lease, expectedRevision: 0) == 1)
        #expect(try await jobStore.wait(lease, reason: .network, expectedRevision: 1))
        let jobPage = try await jobStore.registeredJobs()
        let job = try #require(jobPage.jobs.first)
        let retryStore = try JobStore(root: root.appendingPathComponent("retry-jobs"))
        let retryRequest = try await retryStore.enqueue(jobIdentity())
        let retryCandidate = try await retryStore.claim(retryRequest.id, duration: 60)
        let retryLease = try #require(retryCandidate)
        #expect(try await retryStore.recordFailure(retryLease, disposition: .transient, reason: .networkUnavailable, expectedRevision: 0) == .failedRetryable)
        let retryPage = try await retryStore.registeredJobs()
        let retryJob = try #require(retryPage.jobs.first)
        let terminalStore = try JobStore(root: root.appendingPathComponent("terminal-jobs"))
        let terminalRequest = try await terminalStore.enqueue(jobIdentity())
        let terminalCandidate = try await terminalStore.claim(terminalRequest.id, duration: 60)
        let terminalLease = try #require(terminalCandidate)
        #expect(try await terminalStore.recordFailure(terminalLease, disposition: .terminal, reason: .authentication, expectedRevision: 0) == .failedTerminal)
        let terminalPage = try await terminalStore.registeredJobs()
        let terminalJob = try #require(terminalPage.jobs.first)
        let completedStore = try JobStore(root: root.appendingPathComponent("completed-jobs"))
        let completedRequest = try await completedStore.enqueue(jobIdentity())
        let completedCandidate = try await completedStore.claim(completedRequest.id, duration: 60)
        let completedLease = try #require(completedCandidate)
        #expect(try await completedStore.completeWithOutput(completedLease, expectedRevision: 0,
                                                            format: .json, bytes: Data("{\"fixture\":true}".utf8)))
        let completedPage = try await completedStore.registeredJobs()
        let completedJob = try #require(completedPage.jobs.first)
        let jobMonitoring = JobMonitoring(root: jobRoot) { _ in try await Task.sleep(for: .seconds(3_600)) }
        jobMonitoring.start()
        defer { jobMonitoring.stop() }
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while jobMonitoring.store == nil, jobMonitoring.failure == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(jobMonitoring.store != nil)
        _ = try #require(jobMonitoring.store)
        let emptyJobs = JobMonitoring(root: root.appendingPathComponent("empty-jobs")) { _ in try await Task.sleep(for: .seconds(3_600)) }
        emptyJobs.start()
        defer { emptyJobs.stop() }
        let emptyDeadline = ContinuousClock.now.advanced(by: .seconds(5))
        while emptyJobs.store == nil, emptyJobs.failure == nil, ContinuousClock.now < emptyDeadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        _ = try #require(emptyJobs.store)
        let speechTranscript = LocalSpeechDisplay(segments: [
            .init(id: UUID(), startSeconds: 0, endSeconds: 30, text: "This is an unreviewed sample transcript.",
                  words: [.init(text: "This", startSeconds: 0.2, durationSeconds: 0.2)]),
            .init(id: UUID(), startSeconds: 30, endSeconds: 42.5, text: "A second chunk starts here.",
                  words: [.init(text: "A", startSeconds: 30.1, durationSeconds: 0.1)])
        ])
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.activate()

        if ProcessInfo.processInfo.environment["RECOLLECT_HIGH_CONTRAST"] == "1" {
            for dark in [false, true] {
                let suffix = dark ? "dark" : "light"
                try await capture(LibraryStatusPanel(isBusy: true, status: "", issues: [], isChoosingImport: true, cancel: {}),
                    name: "library-choosing-\(suffix)-high-contrast", size: NSSize(width: 760, height: 100),
                    dark: dark, highContrast: true, output: output)
                try await capture(JobsView(monitoring: emptyJobs), name: "jobs-empty-\(suffix)-high-contrast",
                    size: NSSize(width: 720, height: 520), dark: dark, highContrast: true, output: output)
                try await capture(JobsView(monitoring: jobMonitoring), name: "jobs-window-\(suffix)-high-contrast",
                    size: NSSize(width: 720, height: 520), dark: dark, highContrast: true, output: output)
                try await capture(JobRow(job: job, disabled: false, pause: {}, resume: {}, retry: {}, cancel: {}),
                    name: "job-row-\(suffix)-high-contrast", size: NSSize(width: 680, height: 110),
                    dark: dark, highContrast: true, output: output)
                try await capture(JobRow(job: retryJob, disabled: false, pause: {}, resume: {}, retry: {}, cancel: {}).padding().background(BrandPalette.canvas),
                    name: "job-retry-\(suffix)-high-contrast", size: NSSize(width: 680, height: 180),
                    dark: dark, highContrast: true, output: output)
                try await capture(JobRow(job: terminalJob, disabled: false, pause: {}, resume: {}, retry: {}, cancel: {}).padding().background(BrandPalette.canvas),
                    name: "job-terminal-\(suffix)-high-contrast", size: NSSize(width: 680, height: 160),
                    dark: dark, highContrast: true, output: output)
                try await capture(JobRow(job: completedJob, disabled: false, pause: {}, resume: {}, retry: {}, cancel: {}).padding().background(BrandPalette.canvas),
                    name: "job-completed-\(suffix)-high-contrast", size: NSSize(width: 680, height: 130),
                    dark: dark, highContrast: true, output: output)
                try await capture(JobMonitoringNotice(text: "Background job monitoring stopped. Retry to resume monitoring.", retry: {}),
                    name: "job-monitor-\(suffix)-high-contrast", size: NSSize(width: 760, height: 100),
                    dark: dark, highContrast: true, output: output)
                try await capture(BrandStateFixture(), name: "components-\(suffix)-high-contrast",
                    size: NSSize(width: 760, height: 460), dark: dark, highContrast: true, output: output)
                try await capture(RecordingNotesEditor(recordingID: restored.id, model: restoredModel, draft: notesDraft).padding().background(BrandPalette.canvas),
                    name: "notes-editor-\(suffix)-high-contrast", size: NSSize(width: 520, height: 300),
                    dark: dark, highContrast: true, output: output)
                try await capture(RecordingSpeechPanel(recording: restored,
                    controller: RecordingSpeechController(model: restoredModel, recorder: ManualRecorder(library: restoredModel)),
                    store: jobMonitoring.store).padding().background(BrandPalette.canvas),
                    name: "speech-panel-\(suffix)-high-contrast", size: NSSize(width: 520, height: 220),
                    dark: dark, highContrast: true, output: output)
                try await capture(LocalSpeechTranscriptView(transcript: speechTranscript, onSeek: { _ in }).padding().background(BrandPalette.canvas),
                    name: "speech-transcript-\(suffix)-high-contrast", size: NSSize(width: 520, height: 240),
                    dark: dark, highContrast: true, output: output)
                try await capture(LibraryView(model: restoredModel, recorder: ManualRecorder(library: restoredModel), jobMonitoring: jobMonitoring),
                    name: "library-restored-\(suffix)-high-contrast", size: NSSize(width: 760, height: 600),
                    dark: dark, highContrast: true, output: output)
                try await capture(LibraryView(model: captureModel, recorder: ManualRecorder(library: captureModel)),
                    name: "library-sessions-\(suffix)-high-contrast", size: NSSize(width: 760, height: 1050),
                    dark: dark, highContrast: true, output: output)
                try await capture(LibraryView(model: library, recorder: ManualRecorder(library: library), jobMonitoring: jobMonitoring),
                    name: "library-selected-\(suffix)-high-contrast", size: NSSize(width: 760, height: 600),
                    dark: dark, highContrast: true, output: output)
                try await capture(expandedMatches(matching), name: "matching-expanded-\(suffix)-high-contrast",
                    size: NSSize(width: 520, height: 260), dark: dark, highContrast: true, output: output)
            }
            return
        }

        for dark in [false, true] {
            let suffix = dark ? "dark" : "light"
            try await capture(expandedMatches(matching), name: "matching-expanded-\(suffix)",
                size: NSSize(width: 520, height: 260), dark: dark, output: output)
            for compact in [false, true] {
                let size = NSSize(width: compact ? 760 : 1050, height: compact ? 600 : 720)
                let density = compact ? "compact" : "regular"
                try await capture(LibraryView(model: empty, recorder: ManualRecorder(library: empty), jobMonitoring: jobMonitoring),
                    name: "library-empty-\(suffix)-\(density)", size: size, dark: dark, output: output)
                try await capture(LibraryView(model: library, recorder: ManualRecorder(library: library), jobMonitoring: jobMonitoring),
                    name: "library-selected-\(suffix)-\(density)", size: size, dark: dark, output: output)
            }
            try await capture(RecordingNotesEditor(recordingID: restored.id, model: restoredModel, draft: notesDraft).padding().background(BrandPalette.canvas),
                name: "notes-editor-\(suffix)", size: NSSize(width: 520, height: 300), dark: dark, output: output)
            try await capture(RecordingSpeechPanel(recording: restored,
                controller: RecordingSpeechController(model: restoredModel, recorder: ManualRecorder(library: restoredModel)),
                store: jobMonitoring.store).padding().background(BrandPalette.canvas),
                name: "speech-panel-\(suffix)", size: NSSize(width: 520, height: 220), dark: dark, output: output)
            try await capture(LocalSpeechTranscriptView(transcript: speechTranscript, onSeek: { _ in }).padding().background(BrandPalette.canvas),
                name: "speech-transcript-\(suffix)", size: NSSize(width: 520, height: 240), dark: dark, output: output)
            try await capture(LibraryView(model: restoredModel, recorder: ManualRecorder(library: restoredModel), jobMonitoring: jobMonitoring),
                name: "library-restored-\(suffix)", size: NSSize(width: 760, height: 600), dark: dark, output: output)
            try await capture(LibraryView(model: captureModel, recorder: ManualRecorder(library: captureModel)),
                name: "library-sessions-\(suffix)", size: NSSize(width: 760, height: 1050), dark: dark, output: output)
            try await capture(JobsView(monitoring: emptyJobs), name: "jobs-empty-\(suffix)",
                size: NSSize(width: 720, height: 520), dark: dark, output: output)
            try await capture(JobsView(monitoring: jobMonitoring), name: "jobs-window-\(suffix)",
                size: NSSize(width: 720, height: 520), dark: dark, output: output)
            try await capture(JobRow(job: job, disabled: false, pause: {}, resume: {}, retry: {}, cancel: {}),
                name: "job-row-\(suffix)", size: NSSize(width: 680, height: 110), dark: dark, output: output)
            try await capture(JobRow(job: retryJob, disabled: false, pause: {}, resume: {}, retry: {}, cancel: {}).padding().background(BrandPalette.canvas),
                name: "job-retry-\(suffix)", size: NSSize(width: 680, height: 180), dark: dark, output: output)
            try await capture(JobRow(job: terminalJob, disabled: false, pause: {}, resume: {}, retry: {}, cancel: {}).padding().background(BrandPalette.canvas),
                name: "job-terminal-\(suffix)", size: NSSize(width: 680, height: 160), dark: dark, output: output)
            try await capture(JobRow(job: completedJob, disabled: false, pause: {}, resume: {}, retry: {}, cancel: {}).padding().background(BrandPalette.canvas),
                name: "job-completed-\(suffix)", size: NSSize(width: 680, height: 130), dark: dark, output: output)
            try await capture(JobMonitoringNotice(text: "Background job monitoring stopped. Retry to resume monitoring.", retry: {}),
                name: "job-monitor-\(suffix)", size: NSSize(width: 760, height: 100), dark: dark, output: output)
            try await capture(CaptureSetupView(cancel: {}, start: {}), name: "capture-setup-\(suffix)",
                size: NSSize(width: 568, height: 440), dark: dark, output: output)
            try await capture(AboutView(), name: "about-\(suffix)",
                size: NSSize(width: 520, height: 720), dark: dark, output: output)
            try await capture(LibraryView(model: issues, recorder: ManualRecorder(library: issues), jobMonitoring: jobMonitoring),
                name: "library-issues-\(suffix)", size: NSSize(width: 760, height: 600), dark: dark, output: output)
            try await capture(LibraryEmptyMessage(isFiltered: true), name: "filter-empty-\(suffix)",
                size: NSSize(width: 360, height: 240), dark: dark, output: output)
            try await capture(LibraryStatusPanel(isBusy: true, status: "", issues: [], isChoosingImport: true, cancel: {}),
                name: "library-choosing-\(suffix)", size: NSSize(width: 760, height: 100), dark: dark, output: output)
            try await capture(LibraryStatusPanel(isBusy: true, status: "Importing file 1 of 2…", issues: [], cancel: {}),
                name: "library-importing-\(suffix)", size: NSSize(width: 760, height: 100), dark: dark, output: output)
            let phases: [(String, ManualRecorder.Phase)] = [
                ("idle", .idle), ("preparing", .preparing), ("recording", .recording),
                ("paused", .paused), ("sealing", .sealing), ("stopping", .stopping)
            ]
            for (name, phase) in phases {
                try await capture(strip(phase), name: "recorder-\(name)-\(suffix)",
                    size: NSSize(width: 760, height: 180), dark: dark, output: output)
            }
            try await capture(strip(.paused, warning: "Input route changed. Check your microphone and resume explicitly."),
                name: "recorder-warning-\(suffix)", size: NSSize(width: 760, height: 210), dark: dark, output: output)
            try await capture(BrandStateFixture(), name: "components-\(suffix)",
                size: NSSize(width: 760, height: 460), dark: dark, output: output)
        }
    }

    private func writeSyntheticAudio(_ url: URL) throws {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 24_000))
        buffer.frameLength = 24_000
        let samples = try #require(buffer.floatChannelData?[0])
        for frame in 0..<24_000 { samples[frame] = Float(sin(Double(frame) * 2 * .pi * 440 / 48_000)) * 0.1 }
        let audio = try AVAudioFile(forWriting: url, settings: format.settings)
        try audio.write(from: buffer)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["RECOLLECT_SNAPSHOT_DIR"] != nil))
    func renderTranscriptionProgress() async throws {
        let output = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["RECOLLECT_SNAPSHOT_DIR"]),
                         isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let progress = SpeechRunProgress(completedChunks: 2, totalChunks: 5, estimatedProcessingSeconds: 18...39)
        let highContrast = ProcessInfo.processInfo.environment["RECOLLECT_HIGH_CONTRAST"] == "1"
        for dark in [false, true] {
            let appearance = dark ? "dark" : "light"
            let suffix = highContrast ? "-high-contrast" : ""
            try await capture(SpeechRunProgressView(progress: progress).padding().background(BrandPalette.canvas),
                              name: "speech-progress-\(appearance)\(suffix)",
                              size: NSSize(width: 460, height: 108), dark: dark, highContrast: highContrast, output: output)
        }
    }

    private func jobIdentity() -> JobIdentity {
        JobIdentity(inputs: [JobInput(assetID: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!, sha256: String(repeating: "0", count: 64))],
                    stage: "Transcribe", chunk: nil, scopeID: "scope", settingsRevision: "settings1",
                    policyRevision: "policy1", authorizationRevision: "authorization1", providerID: "local",
                    accountReference: "account-none", tenantReference: "tenant-none", pipelineVersion: "pipeline1",
                    configurationSHA256: String(repeating: "2", count: 64), runtimeID: "runtime", runtimeVersion: "runtime1",
                    modelID: "model", modelVersion: "model1", promptID: "prompt", promptVersion: "prompt1",
                    outputSchemaID: "schema", outputSchemaVersion: "schema1")
    }

    private func expandedMatches(_ recording: RecollectCore.Recording) -> some View {
        MatchingOriginalsDisclosure(matches: [recording], isExpanded: .constant(true), select: { _ in })
            .padding(24).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(BrandPalette.canvas).tint(BrandPalette.information)
    }

    private func strip(_ phase: ManualRecorder.Phase, warning: String? = nil) -> some View {
        RecorderStrip(phase: phase, elapsed: 3723, level: phase == .recording ? 0.42 : 0,
            savedSegments: 18, deviceName: "Default microphone · qualification fixture",
            pendingCount: 2, warning: warning, start: {}, resume: {}, pause: {}, stop: {}, recover: {})
    }

    private func capture<V: View>(
        _ content: V, name: String, size: NSSize, dark: Bool, highContrast: Bool = false, output: URL
    ) async throws {
        let appearanceName: NSAppearance.Name = highContrast
            ? (dark ? .accessibilityHighContrastDarkAqua : .accessibilityHighContrastAqua)
            : (dark ? .darkAqua : .aqua)
        let appearance = try #require(NSAppearance(named: appearanceName))
        let previousAppearance = NSApplication.shared.appearance
        NSApplication.shared.appearance = appearance
        defer { NSApplication.shared.appearance = previousAppearance }
        let host = NSHostingView(rootView: content
            .overlay { NativeAppearanceProbe(dark: dark, highContrast: highContrast).frame(width: 0, height: 0) }
            .frame(width: size.width, height: size.height)
            .transaction { $0.disablesAnimations = true })
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = appearance
        host.appearance = appearance
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        for _ in 0..<4 {
            try await Task.sleep(for: .milliseconds(80))
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
        }
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        appearance.performAsCurrentDrawingAppearance { host.cacheDisplay(in: host.bounds, to: bitmap) }
        let bytes = try #require(bitmap.representation(using: NSBitmapImageRep.FileType.png, properties: [:]))
        #expect(bytes.count > 1000)
        try bytes.write(to: output.appendingPathComponent(name + ".png"))
    }
}

private struct NativeAppearanceProbe: View {
    let dark: Bool
    let highContrast: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    var body: some View {
        Color.clear.onAppear {
            #expect((colorScheme == .dark) == dark)
            #expect((contrast == .increased) == highContrast)
        }.accessibilityHidden(true)
    }
}

private struct BrandStateFixture: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            Text("Native component states").font(.title2.weight(.semibold))
            HStack(spacing: 24) {
                BrandPrimaryButton(title: "Focused action", requestsInitialFocus: true, action: {})
                BrandPrimaryButton(title: "Disabled action", action: {}).disabled(true)
                Image(nsImage: BrandAssets.menuGlyph).renderingMode(.template)
                Text("Menu template · 18 pt").foregroundStyle(BrandPalette.secondaryText)
            }
            BrandNotice(text: "Original integrity verified", kind: .verified)
            BrandNotice(text: "Verifying original…", kind: .information)
            BrandNotice(text: "The original is unavailable. Retry verification or check the source.", kind: .critical)
            BrandNotice(text: "Source disconnected. Recording paused until you explicitly resume.", kind: .warning)
            HStack { Text("Session ID"); Text("synthetic-session-0042").font(.body.monospaced()) }
        }.padding(32).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(BrandPalette.canvas)
    }
}
