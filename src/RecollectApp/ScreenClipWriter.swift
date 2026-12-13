import CoreMedia
import Foundation
import RecollectCore
@preconcurrency import ScreenCaptureKit

/// A single video-only output. Keep the stream alive until it stops and the movie writer closes.
@available(macOS 15, *)
@MainActor
final class ScreenClipWriter: NSObject, SCStreamDelegate, SCRecordingOutputDelegate {
    enum Failure: Error { case unsupportedSource, unsupportedOutput, invalidSize, insufficientSpace, interrupted }

    private var stopping = false
    private var stopRequest: CheckedContinuation<Void, Never>?
    private var streamStopped = false
    private var outputSucceeded: Bool?
    private var outputClosed: CheckedContinuation<Bool, Never>?

    static func source(for filter: SCContentFilter) throws -> ScreenVideoSource {
        switch filter.style {
        case .window: .window
        case .display: .display
        default: throw Failure.unsupportedSource
        }
    }

    func requestStop() {
        stopping = true
        stopRequest?.resume()
        stopRequest = nil
    }

    func record(filter: SCContentFilter, at url: URL, didStart: () -> Void, didStop: () -> Void) async throws {
        guard !stopping else { throw CancellationError() }
        let directory = url.deletingLastPathComponent()
        let attributes = try FileManager.default.attributesOfFileSystem(forPath: directory.path)
        guard let bytes = attributes[.systemFreeSize] as? NSNumber, bytes.int64Value >= 128 * 1_048_576 else {
            throw Failure.insufficientSpace
        }
        let size = filter.contentRect.size
        let width = Double(size.width) * Double(filter.pointPixelScale)
        let height = Double(size.height) * Double(filter.pointPixelScale)
        guard width.isFinite, height.isFinite, width >= 2, height >= 2 else { throw Failure.invalidSize }
        let scale = min(1, 1920 / max(width, height))
        let configuration = SCStreamConfiguration()
        configuration.width = max(2, Int(width * scale) / 2 * 2)
        configuration.height = max(2, Int(height * scale) / 2 * 2)
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 24)
        configuration.showsCursor = false
        configuration.capturesAudio = false
        configuration.captureMicrophone = false

        let movie = SCRecordingOutputConfiguration()
        guard movie.availableOutputFileTypes.contains(.mov), movie.availableVideoCodecTypes.contains(.h264) else {
            throw Failure.unsupportedOutput
        }
        movie.outputURL = url
        movie.outputFileType = .mov
        movie.videoCodecType = .h264
        let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
        let output = SCRecordingOutput(configuration: movie, delegate: self)
        try stream.addRecordingOutput(output)
        try await stream.startCapture()
        if !stopping { didStart() }
        let deadline = Task {
            do { try await Task.sleep(for: .seconds(4)) }
            catch { return }
            requestStop()
        }
        if !stopping { await withCheckedContinuation { stopRequest = $0 } }
        deadline.cancel()
        didStop()

        // A failed stop call does not establish that capture ended. Keep ownership and
        // retry until the stream stops or the system confirms it already stopped.
        while !streamStopped {
            do {
                try await stream.stopCapture()
                streamStopped = true
            } catch {
                if !streamStopped { try? await Task.sleep(for: .seconds(1)) }
            }
        }
        let succeeded: Bool
        if let outputSucceeded { succeeded = outputSucceeded }
        else { succeeded = await withCheckedContinuation { outputClosed = $0 } }
        guard succeeded else { throw Failure.interrupted }
    }

    private func finishOutput(success: Bool) {
        guard outputSucceeded == nil else { return }
        outputSucceeded = success
        outputClosed?.resume(returning: success)
        outputClosed = nil
        requestStop()
    }

    nonisolated func recordingOutputDidFinishRecording(_ recordingOutput: SCRecordingOutput) {
        Task { @MainActor in finishOutput(success: true) }
    }

    nonisolated func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: any Error) {
        Task { @MainActor in finishOutput(success: false) }
    }

    nonisolated func stream(_ stream: SCStream, didStopWithError error: any Error) {
        Task { @MainActor in
            streamStopped = true
            requestStop()
        }
    }
}
