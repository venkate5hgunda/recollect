import AudioToolbox
@preconcurrency import AVFoundation
@preconcurrency import ScreenCaptureKit
import Foundation
import RecollectCore

/// Serializes native samples for independent audio tracks and optional screen video.
@available(macOS 15, *)
final class IsolatedScreenMovieWriter: NSObject, SCStreamOutput, @unchecked Sendable {
    enum Failure: LocalizedError {
        case missingTrack, unsupportedFormat, invalidTiming, writeFailed

        var errorDescription: String? {
            switch self {
            case .missingTrack: "The capture did not receive media from every requested track. Check the selected source and microphone."
            case .unsupportedFormat: "One capture source supplied an unsupported media format."
            case .invalidTiming: "The capture sources supplied inconsistent timestamps."
            case .writeFailed: "The separate capture tracks could not be written. Check available storage."
            }
        }
    }

    enum Track: CaseIterable, Hashable {
        case video, outputAudio, microphone
    }

    let sampleQueue = DispatchQueue(label: "recollect.isolated-screen-movie")
    private let url: URL
    private let width: Int
    private let height: Int
    private let tracks: [Track]
    private let outputRole: ScreenVideoOrigin.IsolatedAudioTrack.Role
    private let outputSignal: ScreenAudioSignal?
    private let microphoneSignal: ScreenAudioSignal?
    private let onTracksWriting: @Sendable () -> Void
    private let onFailure: @Sendable () -> Void

    // The native stream and finish operation both use sampleQueue.
    private var first: [Track: (format: CMFormatDescription, time: CMTime)] = [:]
    private var inputs: [Track: AVAssetWriterInput] = [:]
    private var lastTime: [Track: CMTime] = [:]
    private var startTime: CMTime?
    private var writer: AVAssetWriter?
    private var failure: (any Error)?
    private var closed = false

    init(url: URL, width: Int, height: Int, outputRole: ScreenVideoOrigin.IsolatedAudioTrack.Role, includesVideo: Bool = true,
         outputSignal: ScreenAudioSignal? = nil, microphoneSignal: ScreenAudioSignal? = nil,
         onTracksWriting: @escaping @Sendable () -> Void, onFailure: @escaping @Sendable () -> Void) {
        self.url = url
        self.width = width
        self.height = height
        self.outputRole = outputRole
        tracks = includesVideo ? Track.allCases : [.outputAudio, .microphone]
        self.outputSignal = outputSignal
        self.microphoneSignal = microphoneSignal
        self.onTracksWriting = onTracksWriting
        self.onFailure = onFailure
    }

    func attach(to stream: SCStream) throws {
        if tracks.contains(.video) { try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: sampleQueue) }
        try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: sampleQueue)
        try stream.addStreamOutput(self, type: .microphone, sampleHandlerQueue: sampleQueue)
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {
        let track: Track
        switch type {
        case .screen:
            guard let attachments = CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
                  let status = attachments.first?[.status] as? Int, status == SCFrameStatus.complete.rawValue else { return }
            track = .video
        case .audio: track = .outputAudio
        case .microphone: track = .microphone
        @unknown default: return
        }
        receive(buffer, on: track)
    }

    /// The capture adapter supplies complete frames and independent audio on this serial queue.
    func receive(_ buffer: CMSampleBuffer, on track: Track) {
        dispatchPrecondition(condition: .onQueue(sampleQueue))
        guard !closed, failure == nil, tracks.contains(track), CMSampleBufferDataIsReady(buffer),
              CMSampleBufferGetNumSamples(buffer) > 0 else { return }
        switch track {
        case .video: break
        case .outputAudio: outputSignal?.observe(buffer)
        case .microphone: microphoneSignal?.observe(buffer)
        }
        do { try append(buffer, to: track) }
        catch {
            failure = error
            onFailure()
        }
    }

    private func append(_ sample: CMSampleBuffer, to track: Track) throws {
        let timestamp = CMSampleBufferGetPresentationTimeStamp(sample)
        guard timestamp.isNumeric, let format = CMSampleBufferGetFormatDescription(sample) else { throw Failure.invalidTiming }
        if startTime == nil {
            if first[track] == nil { first[track] = (format, timestamp) }
            guard first.count == tracks.count else { return }
            try startWriting()
        }
        guard let startTime, timestamp.epoch == startTime.epoch, let input = inputs[track],
              let sourceFormat = first[track]?.format, CMFormatDescriptionEqual(format, otherFormatDescription: sourceFormat)
        else { throw Failure.invalidTiming }
        if CMTimeCompare(timestamp, startTime) < 0 { return }
        if let previous = lastTime[track], CMTimeCompare(timestamp, previous) <= 0 { throw Failure.invalidTiming }
        guard input.isReadyForMoreMediaData, input.append(sample) else { throw Failure.writeFailed }
        let isFirstWrittenSample = lastTime.updateValue(timestamp, forKey: track) == nil
        if isFirstWrittenSample, lastTime.count == tracks.count {
            onTracksWriting()
        }
    }

    private func startWriting() throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        for track in tracks {
            guard let initial = first[track] else { throw Failure.missingTrack }
            let input = try makeInput(track, format: initial.format)
            input.expectsMediaDataInRealTime = true
            guard writer.canAdd(input) else { throw Failure.unsupportedFormat }
            writer.add(input)
            inputs[track] = input
        }
        let times = first.values.map(\.time)
        guard let epoch = times.first?.epoch, times.allSatisfy({ $0.epoch == epoch }),
              let anchor = times.max(by: { CMTimeCompare($0, $1) < 0 }) else { throw Failure.invalidTiming }
        self.writer = writer
        guard writer.startWriting() else { throw Failure.writeFailed }
        // The recording timeline begins once every requested source has produced a timestamp.
        writer.startSession(atSourceTime: anchor)
        startTime = anchor
    }

    private func makeInput(_ track: Track, format: CMFormatDescription) throws -> AVAssetWriterInput {
        if track == .video {
            return AVAssetWriterInput(mediaType: .video, outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: width,
                AVVideoHeightKey: height
            ], sourceFormatHint: format)
        }
        guard let description = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee,
              description.mFormatID == kAudioFormatLinearPCM,
              (8_000...96_000).contains(description.mSampleRate), (1...2).contains(description.mChannelsPerFrame)
        else { throw Failure.unsupportedFormat }
        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: description.mSampleRate,
            AVNumberOfChannelsKey: Int(description.mChannelsPerFrame),
            AVEncoderBitRateKey: 128_000
        ], sourceFormatHint: format)
        let title = AVMutableMetadataItem()
        title.identifier = .commonIdentifierTitle
        title.value = (track == .microphone ? .microphone : outputRole).rawValue as NSString
        input.metadata = [title]
        return input
    }

    /// Read microphone bounds after close on the stream's original sample clock. The
    /// first callback can precede the movie's encoded start.
    func observedMicrophoneTimes() -> (first: CMTime, last: CMTime)? {
        sampleQueue.sync {
            guard closed, let first = self.first[.microphone]?.time, let last = lastTime[.microphone] else { return nil }
            return (first, last)
        }
    }

    /// Call after stopping the native stream. Keep the pending draft locked until writing closes.
    func finish() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            sampleQueue.async {
                self.closed = true
                let problem: (any Error)? = self.failure ?? (self.lastTime.count == self.tracks.count ? nil : Failure.missingTrack)
                guard let writer = self.writer, writer.status == .writing else {
                    continuation.resume(throwing: problem ?? Failure.writeFailed)
                    return
                }
                for input in self.inputs.values { input.markAsFinished() }
                writer.finishWriting {
                    if let problem { continuation.resume(throwing: problem) }
                    else if writer.status == .completed { continuation.resume() }
                    else { continuation.resume(throwing: Failure.writeFailed) }
                }
            }
        }
    }
}
