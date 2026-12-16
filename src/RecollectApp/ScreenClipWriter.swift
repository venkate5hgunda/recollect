import AVFoundation
import CoreMedia
import Foundation
import RecollectCore
@preconcurrency import ScreenCaptureKit

/// Owns one bounded capture and keeps its stream alive until the native writer closes.
@available(macOS 15, *)
@MainActor
final class ScreenClipWriter: NSObject, SCStreamDelegate, SCRecordingOutputDelegate {
    enum Failure: LocalizedError, Equatable {
        case unsupportedSource, unsupportedOutput, invalidSize, insufficientSpace, storageUnavailable
        case interrupted, microphonePermission
        case microphoneRouteChanged, microphoneMuted

        var errorDescription: String? {
            switch self {
            case .unsupportedSource: "Choose an available window, display, or application to record a clip."
            case .unsupportedOutput: "ScreenCaptureKit did not provide H.264 movie recording on this Mac."
            case .invalidSize: "The selected screen source has no usable image dimensions."
            case .insufficientSpace: "Capture stopped because the library volume has less than 128 MiB free. Free space and check Pending Screen Clips before starting again."
            case .storageUnavailable: "Capture stopped because free space on the library volume could not be checked. Check the library location and Pending Screen Clips before starting again."
            case .interrupted: "Screen recording was interrupted. Check the selected source and pending clips."
            case .microphonePermission: "Microphone permission is required to record both audio sources."
            case .microphoneRouteChanged: "The microphone input changed or disconnected. Choose the source again. Captured bytes may be available in Pending Screen Clips."
            case .microphoneMuted: "The selected microphone is muted. Unmute it and choose the source again. Captured bytes may be available in Pending Screen Clips."
            }
        }
    }

    private var stopping = false
    private var stopRequest: CheckedContinuation<Void, Never>?
    private var streamStopped = false
    private var outputSucceeded: Bool?
    private var outputClosed: CheckedContinuation<Bool, Never>?
    private var outputStarted: (() -> Void)?
    private var isolatedStreamStarted = false
    private var isolatedTracksWriting = false
    private(set) var interrupted = false
    private(set) var requestedNativeCapture = false

    static func source(for filter: SCContentFilter) throws -> ScreenVideoSource {
        switch filter.style {
        case .window: .window
        case .display: .display
        case .application: .application
        default: throw Failure.unsupportedSource
        }
    }

    func requestStop() {
        stopping = true
        stopRequest?.resume()
        stopRequest = nil
    }

    static func requireMicrophone(_ selected: InputRoute, authorized: Bool, current: InputRoute?, muted: Bool) throws {
        guard authorized else { throw Failure.microphonePermission }
        guard current == selected else { throw Failure.microphoneRouteChanged }
        guard !muted else { throw Failure.microphoneMuted }
    }

    private func checkMicrophone(_ selected: InputRoute) throws {
        let authorized = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        let current = try? InputRoute.current()
        try Self.requireMicrophone(selected, authorized: authorized, current: current, muted: current?.isMuted == true)
    }

    static func storageFailure(freeBytes: Int64?) -> Failure? {
        guard let freeBytes else { return .storageUnavailable }
        return freeBytes >= 128 * 1_048_576 ? nil : .insufficientSpace
    }

    private static func storageFailure(at directory: URL) -> Failure? {
        let attributes = try? FileManager.default.attributesOfFileSystem(forPath: directory.path)
        let freeBytes = (attributes?[.systemFreeSize] as? NSNumber)?.int64Value
        return storageFailure(freeBytes: freeBytes)
    }

    func record(filter: SCContentFilter, at url: URL, audioSource: ScreenVideoAudioSource?, microphoneRoute: InputRoute? = nil, audioOnly: Bool = false, hostStart: CMTime,
                didStart: @escaping () -> Void, onAudioWarnings: @escaping ([String]) -> Void, didStop: () -> Void) async throws
        -> (video: ScreenVideoOrigin.ObservedFrames?, audio: ScreenVideoOrigin.ObservedFrames?,
            microphone: ScreenVideoOrigin.ObservedFrames?) {
        guard !stopping else { throw CancellationError() }
        let outputRole = audioSource?.isolatedOutputRole
        guard !audioOnly || audioSource == .applicationAndMicrophone else { throw Failure.unsupportedOutput }
        guard (outputRole != nil) == (microphoneRoute != nil) else { throw Failure.unsupportedOutput }
        if let microphoneRoute { try checkMicrophone(microphoneRoute) }
        let directory = url.deletingLastPathComponent()
        if let failure = Self.storageFailure(at: directory) { throw failure }
        let size = filter.contentRect.size
        let width = audioOnly ? 2 : Double(size.width) * Double(filter.pointPixelScale)
        let height = audioOnly ? 2 : Double(size.height) * Double(filter.pointPixelScale)
        guard width.isFinite, height.isFinite, width >= 2, height >= 2 else { throw Failure.invalidSize }
        let scale = min(1, 1920 / max(width, height))
        let configuration = SCStreamConfiguration()
        configuration.width = max(2, Int(width * scale) / 2 * 2)
        configuration.height = max(2, Int(height * scale) / 2 * 2)
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 24)
        configuration.showsCursor = false
        configuration.capturesAudio = audioSource != nil
        configuration.excludesCurrentProcessAudio = true
        configuration.captureMicrophone = microphoneRoute != nil
        configuration.microphoneCaptureDeviceID = microphoneRoute?.uid

        let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
        let outputSignal = audioSource.map { _ in ScreenAudioSignal() }
        let microphoneSignal = microphoneRoute.map { _ in ScreenAudioSignal() }
        let isolated: IsolatedScreenMovieWriter?
        let recordingOutput: SCRecordingOutput?
        if let outputRole {
            let writer = IsolatedScreenMovieWriter(url: url, width: configuration.width, height: configuration.height, outputRole: outputRole,
                                                   includesVideo: !audioOnly, outputSignal: outputSignal,
                                                   microphoneSignal: microphoneSignal) { [weak self] in
                Task { @MainActor in self?.isolatedTracksDidStartWriting() }
            } onFailure: { [weak self] in
                Task { @MainActor in self?.requestStop() }
            }
            try writer.attach(to: stream)
            isolated = writer
            recordingOutput = nil
        } else {
            recordingOutput = try addRecordingOutput(to: stream, at: url)
            isolated = nil
        }
        defer { withExtendedLifetime(recordingOutput) {} }
        let frames = audioOnly ? nil : ScreenSampleObserver()
        let audio = audioSource.map { _ in ScreenSampleObserver(signal: isolated == nil ? outputSignal : nil) }
        // Playback and recovery can still use the original movie if timing observation is unavailable.
        if let frames { try? stream.addStreamOutput(frames, type: .screen, sampleHandlerQueue: frames.queue) }
        var outputObservationAvailable = true
        if let audio {
            do { try stream.addStreamOutput(audio, type: .audio, sampleHandlerQueue: audio.queue) }
            catch { outputObservationAvailable = isolated != nil }
        }
        outputStarted = didStart
        let deadline = Task {
            do { try await Task.sleep(for: .seconds(4)) }
            catch { return }
            requestStop()
        }
        defer {
            deadline.cancel()
            outputStarted = nil
        }
        requestedNativeCapture = true
        do { try await stream.startCapture() }
        catch {
            if let isolated { try? await isolated.finish() }
            throw error
        }
        var captureFailure: (any Error)?
        let storageMonitor = Task {
            while !stopping {
                if let failure = Self.storageFailure(at: directory) {
                    captureFailure = failure
                    requestStop()
                    return
                }
                do { try await Task.sleep(for: .seconds(1)) }
                catch { return }
            }
        }
        var routeMonitor: Task<Void, Never>?
        if let microphoneRoute, !stopping {
            do {
                try checkMicrophone(microphoneRoute)
                routeMonitor = Task {
                    while !stopping {
                        do {
                            try await Task.sleep(for: .milliseconds(250))
                            guard !stopping else { return }
                            try checkMicrophone(microphoneRoute)
                        } catch is CancellationError {
                            return
                        } catch {
                            captureFailure = error
                            requestStop()
                            return
                        }
                    }
                }
            } catch {
                captureFailure = error
                requestStop()
            }
        }
        let sourceClock = stream.synchronizationClock
        if isolated != nil {
            isolatedStreamStarted = true
            if isolatedTracksWriting { publishOutputStarted() }
        }
        let started = ContinuousClock.now
        let signalTask = outputSignal.map { outputSignal in
            Task {
                let outputName = audioSource == .application || audioSource == .applicationAndMicrophone
                    ? "app audio" : "system audio"
                while !stopping, !Task.isCancelled {
                    let outputWarning = outputObservationAvailable
                        ? outputSignal.warning(since: started) : .levelUnavailable
                    let warnings = [outputWarning?.message(for: outputName),
                                    microphoneSignal?.warning(since: started)?.message(for: "microphone audio")]
                    onAudioWarnings(warnings.compactMap { $0 })
                    do { try await Task.sleep(for: .milliseconds(250)) }
                    catch { return }
                }
            }
        }
        if !stopping { await withCheckedContinuation { stopRequest = $0 } }
        signalTask?.cancel()
        onAudioWarnings([])
        deadline.cancel()
        storageMonitor.cancel()
        routeMonitor?.cancel()
        if let microphoneRoute, captureFailure == nil {
            do { try checkMicrophone(microphoneRoute) }
            catch { captureFailure = error }
        }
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
        if let isolated {
            do { try await isolated.finish() }
            catch { throw captureFailure ?? error }
        } else {
            let succeeded: Bool
            if let outputSucceeded { succeeded = outputSucceeded }
            else { succeeded = await withCheckedContinuation { outputClosed = $0 } }
            guard succeeded else { throw captureFailure ?? Failure.interrupted }
        }
        if let captureFailure { throw captureFailure }
        guard let sourceClock else { return (nil, nil, nil) }
        let microphoneTimes = isolated?.observedMicrophoneTimes()
        let microphone = microphoneTimes.flatMap { times in
            ScreenSampleObserver.range(times, relativeTo: hostStart, sourceClock: sourceClock)
        }
        return (frames?.range(relativeTo: hostStart, sourceClock: sourceClock),
                audio?.range(relativeTo: hostStart, sourceClock: sourceClock), microphone)
    }

    private func addRecordingOutput(to stream: SCStream, at url: URL) throws -> SCRecordingOutput {
        let movie = SCRecordingOutputConfiguration()
        guard movie.availableOutputFileTypes.contains(.mov), movie.availableVideoCodecTypes.contains(.h264) else {
            throw Failure.unsupportedOutput
        }
        movie.outputURL = url
        movie.outputFileType = .mov
        movie.videoCodecType = .h264
        let output = SCRecordingOutput(configuration: movie, delegate: self)
        try stream.addRecordingOutput(output)
        return output
    }

    nonisolated func recordingOutputDidStartRecording(_ recordingOutput: SCRecordingOutput) {
        Task { @MainActor in publishOutputStarted() }
    }

    private func isolatedTracksDidStartWriting() {
        isolatedTracksWriting = true
        if isolatedStreamStarted { publishOutputStarted() }
    }

    private func publishOutputStarted() {
        guard !stopping, let notify = outputStarted else { return }
        outputStarted = nil
        notify()
    }

    private func finishOutput(success: Bool) {
        guard outputSucceeded == nil else { return }
        if !stopping { interrupted = true }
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
            interrupted = true
            streamStopped = true
            requestStop()
        }
    }
}

/// Observe timing and optional live audio levels without retaining sample buffers.
@available(macOS 15, *)
private final class ScreenSampleObserver: NSObject, SCStreamOutput, @unchecked Sendable {
    let queue = DispatchQueue(label: "recollect.screen-sample-observer")
    private let lock = NSLock()
    private let signal: ScreenAudioSignal?
    private var times: (first: CMTime, last: CMTime)?

    init(signal: ScreenAudioSignal? = nil) {
        self.signal = signal
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {
        switch type {
        case .screen:
            guard let attachments = CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
                  let status = attachments.first?[.status] as? Int, status == SCFrameStatus.complete.rawValue else { return }
        case .audio:
            guard CMSampleBufferGetNumSamples(buffer) > 0 else { return }
            signal?.observe(buffer)
        default: return
        }
        let timestamp = buffer.presentationTimeStamp
        guard timestamp.isNumeric else { return }
        lock.withLock {
            guard let prior = times else { times = (timestamp, timestamp); return }
            times = (CMTimeMinimum(prior.first, timestamp), CMTimeMaximum(prior.last, timestamp))
        }
    }

    func range(relativeTo hostStart: CMTime, sourceClock: CMClock) -> ScreenVideoOrigin.ObservedFrames? {
        guard let times = lock.withLock({ self.times }) else { return nil }
        return Self.range(times, relativeTo: hostStart, sourceClock: sourceClock)
    }

    static func range(_ times: (first: CMTime, last: CMTime), relativeTo hostStart: CMTime,
                      sourceClock: CMClock) -> ScreenVideoOrigin.ObservedFrames? {
        let host = CMClockGetHostTimeClock()
        let first = CMTimeSubtract(CMSyncConvertTime(times.first, from: sourceClock, to: host), hostStart).seconds
        let last = CMTimeSubtract(CMSyncConvertTime(times.last, from: sourceClock, to: host), hostStart).seconds
        let elapsed = CMTimeSubtract(CMClockGetTime(host), hostStart).seconds
        guard last <= elapsed else { return nil }
        return ScreenVideoOrigin.ObservedFrames(firstOffsetSeconds: first, lastOffsetSeconds: last)
    }
}
