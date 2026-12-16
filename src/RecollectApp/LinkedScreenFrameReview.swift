import Observation
import RecollectCore
import SwiftUI

@MainActor @Observable
final class LinkedScreenFrameReview {
    private(set) var frame: LocalMovieFrameReview.Frame?
    private(set) var message: String?
    private var operationID: UUID?
    private var requestID: UUID?

    var isRunning: Bool { requestID != nil }

    func open(_ link: MediaFrameLink, recording: Recording, model: LibraryModel, recorder: ManualRecorder) {
        guard !isRunning, !model.isBusy, !recorder.isActive, model.selectedID == recording.id else { return }
        frame = nil
        message = nil
        let request = UUID()
        guard let operation = recorder.processingCoordinator.startOwnedProcessing({ [weak self] in
            await self?.load(link, recording: recording, model: model, recorder: recorder, request: request)
        }) else {
            message = "Wait for current recording or processing to finish."
            return
        }
        requestID = request
        operationID = operation
    }

    func clear(using coordinator: CaptureProcessingCoordinator) {
        if let operationID { coordinator.cancelProcessing(operationID) }
        operationID = nil
        requestID = nil
        frame = nil
        message = nil
    }

    private func load(_ link: MediaFrameLink, recording: Recording, model: LibraryModel,
                      recorder: ManualRecorder, request: UUID) async {
        defer {
            if requestID == request {
                requestID = nil
                operationID = nil
            }
        }
        let input = JobInput(assetID: recording.id, sha256: recording.sha256)
        do {
            let library = try await model.openLibrary()
            guard try await isSaved(link, recording: recording, library: library) else {
                if requestID == request { message = "This link was removed from the saved note. Reload Saved Notes." }
                return
            }
            let snapshot = try await library.verifiedFileJobInput(input)
            let decoded = try await LocalMovieFrameReview.frame(from: snapshot, at: link.seconds, exactTime: true)
            let current = try await library.isCurrentJobInput(snapshot)
            let saved = try await isSaved(link, recording: recording, library: library)
            try Task.checkCancellation()
            guard requestID == request, model.selectedID == recording.id, !model.isBusy, !recorder.isActive else { return }
            guard current, saved else {
                message = "The source or saved note changed. Reload the note and try again."
                return
            }
            frame = decoded
        } catch let error as RecordingLibraryError {
            if requestID == request, !Task.isCancelled { message = error.localizedDescription }
        } catch {
            if requestID == request, !Task.isCancelled { message = "Couldn’t open the linked frame." }
        }
    }

    private func isSaved(_ link: MediaFrameLink, recording: Recording, library: RecordingLibrary) async throws -> Bool {
        let note = try await library.note(for: recording.id)
        return note.map { MediaFrameLink.saved(in: $0.text, sha256: recording.sha256).contains(link) } ?? false
    }
}
