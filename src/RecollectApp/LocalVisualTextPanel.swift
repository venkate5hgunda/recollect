import Foundation
import Observation
import RecollectCore
import SwiftUI

@MainActor
@Observable
private final class LocalVisualTextReview {
    private(set) var result: LocalVisualText.Result?
    private(set) var message: String?
    private(set) var addedToNotes = false
    private var operationID: UUID?
    private var requestID: UUID?

    var isRunning: Bool { operationID != nil }

    func recognize(_ recording: Recording, frameSeconds: Double?, model: LibraryModel, coordinator: CaptureProcessingCoordinator) {
        let input = JobInput(assetID: recording.id, sha256: recording.sha256)
        let maximumBytes = frameSeconds == nil ? LocalVisualText.maximumPNGBytes : LocalVisualText.maximumMovieBytes
        guard let revision = model.localProcessing.enabledRevision(for: .visualText), !isRunning, !model.isBusy, (1...maximumBytes).contains(recording.byteCount),
              isSelected(input, in: model) else { return }
        let request = UUID()
        guard let operation = coordinator.startOwnedProcessing({ [weak self] in
            await self?.run(input, frameSeconds: frameSeconds, request: request, revision: revision, model: model)
        }) else {
            message = "Wait for current recording or processing to finish."
            return
        }
        operationID = operation
        requestID = request
        result = nil
        addedToNotes = false
        message = nil
    }

    func clear(using coordinator: CaptureProcessingCoordinator) {
        if let operationID { coordinator.cancelProcessing(operationID) }
        operationID = nil
        requestID = nil
        result = nil
        addedToNotes = false
        message = nil
    }

    func addToNotes(_ recording: Recording, model: LibraryModel) {
        let input = JobInput(assetID: recording.id, sha256: recording.sha256)
        guard model.localProcessing.enabledRevision(for: .visualText) != nil, let result, !result.lines.isEmpty, !addedToNotes, isSelected(input, in: model) else { return }
        let title = result.frameSeconds.map { "Unreviewed text from video at \(String(format: "%.3f", $0)) seconds" }
            ?? "Unreviewed text from the original PNG"
        let lines = result.lines.flatMap { $0.components(separatedBy: .newlines) }.map { "> \($0)" }
        let excerpt = ([title + (result.truncated ? " (excerpt)" : "")] + lines).joined(separator: "\n")
        let draft = model.noteDraft(for: recording.id)
        guard draft.appendExcerpt(excerpt) else {
            message = "Couldn’t add the text. Check that notes are loaded and have room for the excerpt."
            return
        }
        addedToNotes = true
        message = nil
    }

    private func run(_ input: JobInput, frameSeconds: Double?, request: UUID, revision: UUID, model: LibraryModel) async {
        defer {
            if requestID == request {
                operationID = nil
                requestID = nil
            }
        }
        func isCurrent() -> Bool {
            requestID == request && model.localProcessing.enabledRevision(for: .visualText) == revision && isSelected(input, in: model)
        }
        do {
            try Task.checkCancellation()
            guard isCurrent() else { return }
            let library = try await model.openLibrary()
            guard isCurrent() else { return }
            let snapshot = try await library.verifiedFileJobInput(input)
            guard try await library.isCurrentJobInput(snapshot), isCurrent() else { return }
            try Task.checkCancellation()
            let work = Task.detached(priority: .utility) {
                if let frameSeconds { return try await LocalVisualText.recognizeMovieFrame(snapshot, at: frameSeconds) }
                return try LocalVisualText.recognizeStill(snapshot)
            }
            let recognized = try await withTaskCancellationHandler {
                try await work.value
            } onCancel: {
                work.cancel()
            }
            guard try await library.isCurrentJobInput(snapshot), isCurrent() else {
                if requestID == request { message = "The selected source changed. Choose it and try again." }
                return
            }
            try Task.checkCancellation()
            result = recognized
        } catch is CancellationError {
            return
        } catch {
            if requestID == request { message = "Couldn’t verify the source or recognize text." }
        }
    }

    private func isSelected(_ input: JobInput, in model: LibraryModel) -> Bool {
        model.selectedID == input.assetID && model.recordings.contains { $0.id == input.assetID && $0.sha256 == input.sha256 }
    }
}

@MainActor
struct LocalVisualTextPanel: View {
    let recording: Recording
    let model: LibraryModel
    let recorder: ManualRecorder
    var frameTime: (() -> Double)? = nil
    @State private var review = LocalVisualTextReview()

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            let maximumBytes = frameTime == nil ? LocalVisualText.maximumPNGBytes : LocalVisualText.maximumMovieBytes
            if model.localProcessing.enabledRevision(for: .visualText) == nil {
                Text("Local text recognition is off in Recollect Settings.")
                    .font(.caption).foregroundStyle(BrandPalette.secondaryText)
            } else if recording.byteCount > maximumBytes {
                Text(frameTime == nil ? "Local text recognition supports PNG files up to 16 MB." : "This clip exceeds the 64 MB limit for frame text recognition.")
                    .font(.caption).foregroundStyle(BrandPalette.secondaryText)
            } else if review.isRunning {
                ProgressView("Recognizing image text locally…")
                Button("Stop") { review.clear(using: recorder.processingCoordinator) }
            } else {
                Button(frameTime == nil ? "Recognize Text Locally" : "Recognize Text at Playhead", systemImage: "text.viewfinder") {
                    review.recognize(recording, frameSeconds: frameTime?(), model: model, coordinator: recorder.processingCoordinator)
                }
                .disabled(model.isBusy || recorder.isActive || model.selectedID != recording.id)
            }
            if let message = review.message { BrandNotice(text: message, kind: .warning) }
            if model.localProcessing.enabledRevision(for: .visualText) != nil, let result = review.result {
                if let time = result.frameSeconds {
                    Text("Frame at \(time, specifier: "%.3f") seconds").font(.caption).foregroundStyle(BrandPalette.secondaryText)
                }
                if result.lines.isEmpty {
                    Text("No text was recognized.")
                } else {
                    Text("Unreviewed image text").font(.subheadline.weight(.semibold))
                    Text(result.lines.joined(separator: "\n")).textSelection(.enabled)
                    if result.truncated { Text("Some recognized text was omitted because the result reached its size limit.").font(.caption) }
                    if review.addedToNotes {
                        Text("Added to the notes draft.").font(.caption).foregroundStyle(BrandPalette.secondaryText)
                    } else {
                        let draft = model.noteDraft(for: recording.id)
                        Button("Add to Notes Draft") { review.addToNotes(recording, model: model) }
                            .disabled(!draft.loaded || draft.busy || model.selectedID != recording.id)
                    }
                }
            }
        }
        .onChange(of: model.localProcessing.enabledRevision(for: .visualText)) { _, _ in
            review.clear(using: recorder.processingCoordinator)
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
