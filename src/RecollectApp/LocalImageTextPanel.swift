import Observation
import RecollectCore
import SwiftUI

@MainActor
@Observable
private final class LocalImageTextReview {
    private(set) var result: LocalPNGText.Result?
    private(set) var message: String?
    private var operationID: UUID?
    private var requestID: UUID?

    var isRunning: Bool { operationID != nil }

    func recognize(_ recording: Recording, model: LibraryModel, coordinator: CaptureProcessingCoordinator) {
        let input = JobInput(assetID: recording.id, sha256: recording.sha256)
        guard !isRunning, !model.isBusy, (1...LocalPNGText.maximumBytes).contains(recording.byteCount),
              isSelected(input, in: model) else { return }
        let request = UUID()
        guard let operation = coordinator.startOwnedProcessing({ [weak self] in
            await self?.run(input, request: request, model: model)
        }) else {
            message = "Wait for current recording or processing to finish."
            return
        }
        operationID = operation
        requestID = request
        result = nil
        message = nil
    }

    func clear(using coordinator: CaptureProcessingCoordinator) {
        if let operationID { coordinator.cancelProcessing(operationID) }
        operationID = nil
        requestID = nil
        result = nil
        message = nil
    }

    private func run(_ input: JobInput, request: UUID, model: LibraryModel) async {
        defer {
            if requestID == request {
                operationID = nil
                requestID = nil
            }
        }
        do {
            try Task.checkCancellation()
            guard requestID == request, isSelected(input, in: model) else { return }
            let library = try await model.openLibrary()
            guard requestID == request, isSelected(input, in: model) else { return }
            let snapshot = try await library.verifiedFileJobInput(input)
            guard try await library.isCurrentJobInput(snapshot), requestID == request, isSelected(input, in: model) else { return }
            try Task.checkCancellation()
            let work = Task.detached(priority: .utility) { try LocalPNGText.recognize(snapshot) }
            let recognized = try await withTaskCancellationHandler {
                try await work.value
            } onCancel: {
                work.cancel()
            }
            guard try await library.isCurrentJobInput(snapshot), requestID == request, isSelected(input, in: model) else {
                if requestID == request { message = "The selected image changed. Choose it and try again." }
                return
            }
            try Task.checkCancellation()
            result = recognized
        } catch is CancellationError {
            return
        } catch {
            if requestID == request { message = "Couldn’t verify or recognize text in this PNG image." }
        }
    }

    private func isSelected(_ input: JobInput, in model: LibraryModel) -> Bool {
        model.selectedID == input.assetID && model.recordings.contains { $0.id == input.assetID && $0.sha256 == input.sha256 }
    }
}

@MainActor
struct LocalImageTextPanel: View {
    let recording: Recording
    let model: LibraryModel
    let recorder: ManualRecorder
    @State private var review = LocalImageTextReview()

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if recording.byteCount > LocalPNGText.maximumBytes {
                Text("Local image text recognition supports PNG files up to 16 MB.")
                    .font(.caption).foregroundStyle(BrandPalette.secondaryText)
            } else if review.isRunning {
                ProgressView("Recognizing image text locally…")
                Button("Stop") { review.clear(using: recorder.processingCoordinator) }
            } else {
                Button("Recognize Text Locally", systemImage: "text.viewfinder") {
                    review.recognize(recording, model: model, coordinator: recorder.processingCoordinator)
                }
                .disabled(model.isBusy || recorder.isActive || model.selectedID != recording.id)
            }
            if let message = review.message { BrandNotice(text: message, kind: .warning) }
            if let result = review.result {
                if result.lines.isEmpty {
                    Text("No text was recognized.")
                } else {
                    Text("Unreviewed image text").font(.subheadline.weight(.semibold))
                    Text(result.lines.joined(separator: "\n")).textSelection(.enabled)
                    if result.truncated { Text("Some recognized text was omitted because the result reached its size limit.").font(.caption) }
                }
            }
        }
        .onChange(of: model.selectedID) { _, id in
            if id != recording.id { review.clear(using: recorder.processingCoordinator) }
        }
        .onChange(of: recording.sha256) { _, _ in review.clear(using: recorder.processingCoordinator) }
        .onChange(of: recorder.isActive) { _, active in
            if active { review.clear(using: recorder.processingCoordinator) }
        }
        .onDisappear { review.clear(using: recorder.processingCoordinator) }
    }
}
