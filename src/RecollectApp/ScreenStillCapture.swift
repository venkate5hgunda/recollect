import CoreGraphics
import Foundation
import ImageIO
import Observation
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
    private var filter: SCContentFilter?
    private var session: UUID?
    private var processingID: UUID?

    var hasSource: Bool { filter != nil }

    func begin() -> UUID? {
        guard session == nil, !choosing, !saving else { return nil }
        let id = UUID()
        session = id
        message = nil
        return id
    }

    func selectSource(for id: UUID) {
        guard session == id, !choosing, !saving else { return }
        filter = nil
        message = nil
        choosing = true
        let picker = SCContentSharingPicker.shared
        var config = SCContentSharingPickerConfiguration()
        config.allowedPickerModes = [.singleWindow, .singleDisplay]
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
        if let processingID { coordinator.cancelProcessing(processingID) }
        // A pending picker owns its observer until the system sends a terminal callback.
        // Disabling and immediately reopening it could mix callbacks from two requests.
    }

    func save(for id: UUID, library: LibraryModel, recorder: ManualRecorder) {
        guard session == id, let filter, !choosing, !saving, !recorder.isActive, !library.isBusy else { return }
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
            Text("Save a screen image").font(.headline)
            Text("Choose an authorized window or display. Saving captures one image and adds it to your local library.")
            if capture.choosing { ProgressView("Waiting for macOS source selection…") }
            if capture.saving { ProgressView("Saving screen image…") }
            if capture.hasSource { Text("Screen source selected") }
            if let message = capture.message { Text(message) }
            HStack {
                Button("Choose Source…") { capture.selectSource(for: session) }
                    .disabled(capture.choosing || capture.saving || recorder.isActive)
                Button("Save Image") { capture.save(for: session, library: library, recorder: recorder) }
                    .disabled(!capture.hasSource || capture.choosing || capture.saving || recorder.isActive || library.isBusy)
                Spacer()
                Button("Close", action: close).keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 490)
        .onDisappear { capture.end(session, coordinator: recorder.processingCoordinator) }
    }
}
