import CoreGraphics
import Foundation
import ImageIO
import Observation
import RecollectCore
@preconcurrency import ScreenCaptureKit
import SwiftUI
import UniformTypeIdentifiers

/// Owns the app-wide system picker. A filter stays in memory only for the current sheet.
@MainActor
@Observable
final class ScreenStillCapture: NSObject, SCContentSharingPickerObserver {
    static let shared = ScreenStillCapture()

    private(set) var choosing = false
    private(set) var saving = false
    private(set) var message: String?
    private(set) var clipPhase: ClipPhase?
    private(set) var savedClips = 0
    private(set) var isContinuous = false
    private var filter: SCContentFilter?
    private var session: UUID?
    private var processingID: UUID?
    private var clipRunID: UUID?
    @ObservationIgnored private var stopVideo: (() -> Void)?

    enum ClipPhase: String {
        case preparing = "Preparing screen clip…"
        case recording = "Recording screen only"
        case recordingSystemAudio = "Recording screen and system audio"
        case recordingApplicationAudio = "Recording the selected app and its audio"
        case sealing = "Saving screen segment…"
        case stopping = "Stopping screen clip…"

        var isRecording: Bool {
            switch self {
            case .recording, .recordingSystemAudio, .recordingApplicationAudio: true
            case .preparing, .sealing, .stopping: false
            }
        }
    }

    var sourceDescription: String? {
        guard let filter else { return nil }
        switch filter.style {
        case .window:
            if #available(macOS 15.2, *), let title = filter.includedWindows.first?.title, !title.isEmpty {
                return "Window · \(title)"
            }
            return "Window selected"
        case .display:
            return "Display selected"
        case .application:
            return selectedApplication.map { $0.applicationName.isEmpty ? $0.bundleIdentifier : $0.applicationName }
        default:
            return nil
        }
    }

    var isBusy: Bool { saving || clipPhase != nil }
    var canOpen: Bool { session == nil && !choosing && !isBusy }
    var hasDisplaySource: Bool { filter?.style == .display }
    var hasApplicationSource: Bool { selectedApplication != nil }

    private var selectedApplication: SCRunningApplication? {
        guard #available(macOS 15.2, *), let filter, filter.style == .application else { return nil }
        let applications = filter.includedApplications
        guard applications.count == 1, let application = applications.first, !application.bundleIdentifier.isEmpty,
              application.bundleIdentifier != Bundle.main.bundleIdentifier else { return nil }
        return application
    }

    func begin() -> UUID? {
        guard canOpen else { return nil }
        let id = UUID()
        session = id
        message = nil
        return id
    }

    func selectSource(for id: UUID) {
        guard session == id, !choosing, !isBusy else { return }
        filter = nil
        message = nil
        choosing = true
        let picker = SCContentSharingPicker.shared
        var config = SCContentSharingPickerConfiguration()
        config.allowedPickerModes = [.singleWindow, .singleDisplay]
        if #available(macOS 15.2, *) { config.allowedPickerModes.insert(.singleApplication) }
        config.allowsChangingSelectedContent = false
        picker.defaultConfiguration = config
        picker.add(self)
        picker.isActive = true
        picker.present()
    }

    func end(_ id: UUID, coordinator: CaptureProcessingCoordinator) {
        guard session == id else { return }
        session = nil
        filter = nil
        if clipPhase != nil { stopClip() }
        else if let processingID { coordinator.cancelProcessing(processingID) }
        // A pending picker owns its observer until the system sends a terminal callback.
        // Disabling and immediately reopening it could mix callbacks from two requests.
    }

    func save(for id: UUID, library: LibraryModel, recorder: ManualRecorder) {
        guard session == id, let filter, !choosing, !isBusy, !recorder.isActive, !library.isBusy else { return }
        guard filter.style == .window || filter.style == .display else { return }
        let coordinator = recorder.processingCoordinator
        let task = coordinator.startOwnedProcessing { [weak self] in
            await self?.capture(id: id, filter: filter, library: library)
        }
        guard let task else {
            message = "Wait for the current recording or processing task to finish."
            return
        }
        processingID = task
        saving = true
        message = nil
    }

    @available(macOS 15, *)
    func recordClip(for id: UUID, library: LibraryModel, recorder: ManualRecorder,
                    audioSource: ScreenVideoAudioSource? = nil, continuous: Bool = false) {
        guard session == id, let filter, !choosing, !isBusy, !recorder.isActive, !library.isBusy else { return }
        let applicationBundleIdentifier = selectedApplication?.bundleIdentifier
        switch (filter.style, audioSource) {
        case (.window, nil), (.display, nil), (.display, .system): break
        case (.application, .application) where applicationBundleIdentifier != nil: break
        default: return
        }
        let runID = UUID()
        let confirmedAt = Date()
        let confirmedInstant = ContinuousClock.now
        guard let task = recorder.processingCoordinator.startOwnedProcessing({ [weak self] in
            guard let self else { return }
            let cancelled = Task.isCancelled
            let work = Task { @MainActor in
                if cancelled { self.stopClip() }
                await self.captureClips(runID: runID, filter: filter, library: library, audioSource: audioSource,
                                        applicationBundleIdentifier: applicationBundleIdentifier,
                                        continuous: continuous, confirmedAt: confirmedAt, confirmedInstant: confirmedInstant)
            }
            await withTaskCancellationHandler {
                await work.value
            } onCancel: {
                Task { @MainActor in
                    if self.clipRunID == runID { self.stopClip() }
                }
            }
        }) else {
            message = "Wait for the current recording or processing task to finish."
            return
        }
        processingID = task
        clipRunID = runID
        self.filter = nil
        clipPhase = .preparing
        savedClips = 0
        isContinuous = continuous
        message = nil
    }

    func stopClip() {
        guard clipPhase != nil else { return }
        clipPhase = .stopping
        stopVideo?()
    }

    func finishClipForQuit(using coordinator: CaptureProcessingCoordinator) async {
        guard clipPhase != nil, let processingID else { return }
        stopClip()
        await coordinator.waitForProcessing(processingID)
    }

    @available(macOS 15, *)
    private func captureClips(runID: UUID, filter: SCContentFilter, library: LibraryModel,
                              audioSource: ScreenVideoAudioSource?, applicationBundleIdentifier: String?, continuous: Bool,
                              confirmedAt: Date, confirmedInstant: ContinuousClock.Instant) async {
        defer {
            processingID = nil
            clipRunID = nil
            clipPhase = nil
            stopVideo = nil
            isContinuous = false
        }
        do {
            let source = try ScreenClipWriter.source(for: filter)
            repeat {
                guard clipPhase != .stopping else { throw CancellationError() }
                let writer = ScreenClipWriter()
                stopVideo = { writer.requestStop() }
                clipPhase = .preparing
                try await library.saveScreenClip { store in
                    guard self.clipPhase == .preparing else { throw CancellationError() }
                    let elapsed = confirmedInstant.duration(to: .now).components
                    let offset = Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
                    let draft = try await store.beginScreenVideoSegment(sessionID: runID, segmentIndex: self.savedClips,
                                                                        source: source, offsetSeconds: offset,
                                                                        audioSource: audioSource, userConfirmedAt: confirmedAt,
                                                                        applicationBundleIdentifier: applicationBundleIdentifier)
                    do {
                        let url = try await store.screenVideoSegmentURL(for: draft.id)
                        try await writer.record(filter: filter, at: url, audioSource: audioSource, didStart: {
                            switch audioSource {
                            case nil: self.clipPhase = .recording
                            case .system: self.clipPhase = .recordingSystemAudio
                            case .application: self.clipPhase = .recordingApplicationAudio
                            }
                        }, didStop: {
                            if self.clipPhase != .stopping { self.clipPhase = .sealing }
                        })
                        return try await store.finishScreenVideoSegment(draft.id)
                    } catch {
                        await store.releaseScreenVideoSegment(draft.id, discardUnused: !writer.requestedNativeCapture)
                        throw error
                    }
                }
                savedClips += 1
                if writer.interrupted {
                    message = "Screen capture was interrupted. Saved segments are available in the library."
                    return
                }
            } while continuous && clipPhase != .stopping
            message = savedMessage
        } catch is CancellationError {
            message = savedClips == 0 ? "Screen capture stopped before a clip could be saved." : savedMessage
        } catch {
            let failure = (error as? ScreenClipWriter.Failure)?.localizedDescription
                ?? "Couldn’t save the screen clip. Check Screen Recording permission, library storage, and pending clips."
            if session != nil { message = failure }
            else { library.errorMessage = failure }
        }
    }

    private var savedMessage: String {
        savedClips == 1 ? "Screen clip saved to the library." : "Saved \(savedClips) screen segments to the library."
    }

    private func capture(id: UUID, filter: SCContentFilter, library: LibraryModel) async {
        defer { processingID = nil; saving = false }
        do {
            try Task.checkCancellation()
            guard session == id else { return }
            let config = SCStreamConfiguration()
            config.showsCursor = false
            config.capturesAudio = false
            let size = filter.contentRect.size
            let pixelScale = Double(filter.pointPixelScale)
            let width = Double(size.width) * pixelScale
            let height = Double(size.height) * pixelScale
            guard width.isFinite, height.isFinite, width > 0, height > 0 else { throw StillCaptureError.invalidSize }
            let scale = min(1, 4096 / max(width, height))
            config.width = max(1, Int(width * scale))
            config.height = max(1, Int(height * scale))
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            try Task.checkCancellation()
            guard session == id else { return }
            let data = try await Task.detached(priority: .utility) { try Self.encode(image) }.value
            try Task.checkCancellation()
            guard session == id else { return }
            try await library.importScreenStill(data)
            guard session == id else { return }
            self.filter = nil
            message = "Screen image saved to the library."
        } catch is CancellationError {
            if session == id { message = "Screen capture was interrupted." }
        } catch {
            if session == id { message = "Couldn’t save the screen image. Check Screen Recording permission and library storage." }
        }
    }

    private nonisolated static func encode(_ image: CGImage) throws -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            throw StillCaptureError.encoding
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw StillCaptureError.encoding }
        return data as Data
    }

    private func finishPicker(_ selection: SCContentFilter?, error: String? = nil) {
        guard choosing else { return }
        let picker = SCContentSharingPicker.shared
        picker.remove(self)
        picker.isActive = false
        choosing = false
        guard session != nil else { return }
        filter = selection
        message = error
        if selection != nil, sourceDescription == nil {
            filter = nil
            message = "Choose an available window, display, or supported application."
        }
    }

    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didUpdateWith filter: SCContentFilter, for stream: SCStream?) {
        guard stream == nil else { return }
        Task { @MainActor [weak self] in self?.finishPicker(filter) }
    }

    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) {
        guard stream == nil else { return }
        Task { @MainActor [weak self] in self?.finishPicker(nil) }
    }

    nonisolated func contentSharingPickerStartDidFailWithError(_ error: any Error) {
        Task { @MainActor [weak self] in self?.finishPicker(nil, error: "The macOS source picker could not open.") }
    }

    private enum StillCaptureError: Error { case invalidSize, encoding }
}

struct ScreenStillSheet: View {
    let capture: ScreenStillCapture
    let session: UUID
    let library: LibraryModel
    let recorder: ManualRecorder
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Capture a screen source").font(.headline)
            if #available(macOS 15.2, *) {
                Text("Choose a window, display, or app to capture.")
            } else if #available(macOS 15, *) {
                Text("Choose a window or display. Save one image or record a short clip.")
            } else {
                Text("Choose a window or display to save one image to your local library.")
            }
            if capture.choosing { ProgressView("Waiting for macOS source selection…") }
            if capture.saving { ProgressView("Saving screen image…") }
            if let phase = capture.clipPhase {
                Label(phase.rawValue, systemImage: "record.circle")
                if capture.savedClips > 0 { Text("Saved segments: \(capture.savedClips)") }
            }
            if let source = capture.sourceDescription { Text(source).lineLimit(2) }
            if let message = capture.message { Text(message) }
            HStack {
                Button("Choose Source…") { capture.selectSource(for: session) }
                    .disabled(capture.choosing || capture.isBusy || recorder.isActive)
                if !capture.hasApplicationSource {
                    Button("Save Image") { capture.save(for: session, library: library, recorder: recorder) }
                        .disabled(!canCapture)
                }
                if #available(macOS 15, *) {
                    if let phase = capture.clipPhase {
                        Button(capture.isContinuous ? "Stop Session" : "Stop Clip") { capture.stopClip() }
                            .disabled(phase == .stopping)
                    } else if !capture.hasApplicationSource {
                        Button("Record Silent Clip") { capture.recordClip(for: session, library: library, recorder: recorder) }
                            .disabled(!canCapture)
                    }
                }
                Spacer()
                Button("Close", action: close).keyboardShortcut(.cancelAction)
            }
            if #available(macOS 15, *), canCapture, !capture.hasApplicationSource {
                VStack(alignment: .leading, spacing: 6) {
                    Text("A screen session saves silent segments with gaps between them.")
                    Button("Start Screen Session") {
                        capture.recordClip(for: session, library: library, recorder: recorder, continuous: true)
                    }
                }
            }
            if #available(macOS 15, *), capture.hasDisplaySource {
                VStack(alignment: .leading, spacing: 6) {
                    Text("System audio may include other apps across displays. The microphone stays off.")
                    Button("Record Display and System Audio") {
                        capture.recordClip(for: session, library: library, recorder: recorder, audioSource: .system)
                    }.disabled(!canCapture)
                }
            }
            if #available(macOS 15.2, *), capture.hasApplicationSource {
                VStack(alignment: .leading, spacing: 6) {
                    Text("App audio can include other windows and tabs in the selected app. The microphone stays off.")
                    Button("Record App and Its Audio") {
                        capture.recordClip(for: session, library: library, recorder: recorder, audioSource: .application)
                    }.disabled(!canCapture)
                }
            }
        }
        .padding(20)
        .frame(width: 490)
        .onDisappear { capture.end(session, coordinator: recorder.processingCoordinator) }
    }

    private var canCapture: Bool {
        capture.sourceDescription != nil && !capture.choosing && !capture.isBusy && !recorder.isActive && !library.isBusy
    }
}
