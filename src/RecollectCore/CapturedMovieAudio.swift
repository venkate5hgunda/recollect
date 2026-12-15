import AudioToolbox
@preconcurrency import AVFoundation
import Foundation
import UniformTypeIdentifiers

/// Decode the single audio track of a short verified screen clip into in-memory mono PCM.
enum CapturedMovieAudio {
    private static let maximumSeconds = 10
    private static let invalid = MonoPCM16Error.unsupportedOrInvalid

    static func decode(_ snapshot: JobInputFileSnapshot, role: SpeechJobContext.AudioRole?) async throws -> Data {
        let selected = role.flatMap { role in snapshot.isolatedAudioTracks?.first { $0.role == role } }
        guard (role == nil && snapshot.containsSingleCaptureAudioTrack) || selected != nil,
              (1...SnapshotMovieLoader.maximumBytes).contains(snapshot.byteCount) else { throw invalid }
        let loader = SnapshotMovieLoader(snapshot: snapshot)
        let asset = loader.makeAsset()
        defer { loader.close() }

        let duration = try await asset.load(.duration)
        let protected = try await asset.load(.hasProtectedContent)
        guard duration.seconds.isFinite, duration.seconds > 0, duration.seconds <= Double(maximumSeconds), !protected else { throw invalid }
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        let track: AVAssetTrack
        if let selected {
            guard tracks.count == 2, let isolated = tracks.first(where: { $0.trackID == selected.trackID }) else { throw invalid }
            track = isolated
        } else {
            guard tracks.count == 1, let single = tracks.first else { throw invalid }
            track = single
        }

        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw invalid }
        reader.add(output)
        reader.timeRange = CMTimeRange(start: .zero, duration: duration)
        try Task.checkCancellation()
        guard reader.startReading() else { throw reader.error ?? invalid }
        defer { if reader.status == .reading { reader.cancelReading() } }

        var pcm = Data()
        var rate: Int?
        while let sample = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            try append(sample, to: &pcm, sampleRate: &rate)
        }
        try Task.checkCancellation()
        guard reader.status == .completed, let rate, !pcm.isEmpty else { throw reader.error ?? invalid }
        return wave(pcm, sampleRate: rate)
    }

    private static func append(_ sample: CMSampleBuffer, to pcm: inout Data, sampleRate: inout Int?) throws {
        guard let format = CMSampleBufferGetFormatDescription(sample),
              let description = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee,
              description.mFormatID == kAudioFormatLinearPCM, description.mBitsPerChannel == 16,
              description.mFormatFlags & kAudioFormatFlagIsSignedInteger != 0,
              description.mFormatFlags & (kAudioFormatFlagIsFloat | kAudioFormatFlagIsBigEndian | kAudioFormatFlagIsNonInterleaved) == 0,
              (1...8).contains(description.mChannelsPerFrame), description.mBytesPerFrame == description.mChannelsPerFrame * 2,
              (8_000...96_000).contains(description.mSampleRate), description.mSampleRate.rounded() == description.mSampleRate,
              let block = CMSampleBufferGetDataBuffer(sample) else { throw invalid }
        let rate = Int(description.mSampleRate)
        guard sampleRate == nil || sampleRate == rate else { throw invalid }
        sampleRate = rate
        let channels = Int(description.mChannelsPerFrame)
        let frames = CMSampleBufferGetNumSamples(sample)
        let time = CMSampleBufferGetPresentationTimeStamp(sample).seconds
        let maxFrames = rate * maximumSeconds
        guard frames > 0, frames <= maxFrames, time.isFinite, time >= -1 / Double(rate), time <= Double(maximumSeconds)
        else { throw invalid }
        let firstFrame = max(0, Int((time * Double(rate)).rounded()))
        let existingFrames = pcm.count / 2
        guard firstFrame >= existingFrames - 1, firstFrame + frames <= maxFrames else { throw invalid }

        // Preserve the movie timeline across track starts and gaps between decoded buffers.
        if firstFrame > existingFrames { pcm.append(Data(repeating: 0, count: (firstFrame - existingFrames) * 2)) }
        let skip = max(0, existingFrames - firstFrame)
        let size = frames * channels * 2
        guard CMBlockBufferGetDataLength(block) == size else { throw invalid }
        var bytes = [UInt8](repeating: 0, count: size)
        let status = bytes.withUnsafeMutableBytes { raw in
            CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: size, destination: raw.baseAddress!)
        }
        guard status == noErr else { throw invalid }
        for frame in skip..<frames {
            var sum: Int32 = 0
            for channel in 0..<channels {
                let index = (frame * channels + channel) * 2
                let bits = UInt16(bytes[index]) | UInt16(bytes[index + 1]) << 8
                sum += Int32(Int16(bitPattern: bits))
            }
            pcm.appendLittleEndian(Int16(sum / Int32(channels)))
        }
    }

    private static func wave(_ pcm: Data, sampleRate: Int) -> Data {
        var wave = Data("RIFF".utf8)
        wave.appendLittleEndian(UInt32(pcm.count + 36))
        wave.append(contentsOf: "WAVEfmt ".utf8)
        wave.appendLittleEndian(UInt32(16))
        wave.appendLittleEndian(UInt16(1))
        wave.appendLittleEndian(UInt16(1))
        wave.appendLittleEndian(UInt32(sampleRate))
        wave.appendLittleEndian(UInt32(sampleRate * 2))
        wave.appendLittleEndian(UInt16(2))
        wave.appendLittleEndian(UInt16(16))
        wave.append(contentsOf: "data".utf8)
        wave.appendLittleEndian(UInt32(pcm.count))
        wave.append(pcm)
        return wave
    }
}

private extension Data {
    mutating func appendLittleEndian<T: FixedWidthInteger>(_ value: T) {
        var encoded = value.littleEndian
        Swift.withUnsafeBytes(of: &encoded) { append(contentsOf: $0) }
    }
}

/// AVFoundation reads the exact unlinked snapshot through bounded ranges. No named cache
/// or asset reference can cause the decoder to reopen the mutable library original.
final class SnapshotMovieLoader: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    static let maximumBytes: Int64 = 64 * 1_048_576
    private let queue = DispatchQueue(label: "recollect.snapshot-movie")
    private let url: URL
    // The delegate and close operation access this on queue.
    private var snapshot: JobInputFileSnapshot?

    init(snapshot: JobInputFileSnapshot) {
        self.snapshot = snapshot
        url = URL(string: "recollect-media://snapshot/\(UUID().uuidString).mov")!
    }

    func makeAsset() -> AVURLAsset {
        let asset = AVURLAsset(url: url, options: [
            AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue
        ])
        asset.resourceLoader.setDelegate(self, queue: queue)
        return asset
    }

    func close() {
        queue.sync { snapshot = nil }
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader,
                        shouldWaitForLoadingOfRequestedResource request: AVAssetResourceLoadingRequest) -> Bool {
        guard request.request.url == url, let snapshot else { return false }
        if let info = request.contentInformationRequest {
            info.contentType = UTType.quickTimeMovie.identifier
            info.contentLength = snapshot.byteCount
            info.isByteRangeAccessSupported = true
        }
        do {
            if let data = request.dataRequest {
                let requested = data.requestedOffset
                var position = max(data.currentOffset, requested)
                guard requested >= 0, requested <= snapshot.byteCount,
                      position <= snapshot.byteCount, data.requestedLength >= 0 else {
                    throw RecordingLibraryError.invalidSnapshotRange
                }
                let end = data.requestsAllDataToEndOfResource ? snapshot.byteCount
                    : requested + min(Int64(data.requestedLength), snapshot.byteCount - requested)
                while position < end, !request.isCancelled {
                    let count = Int(min(Int64(JobInputFileSnapshot.maximumReadBytes), end - position))
                    data.respond(with: try snapshot.read(offset: position, count: count))
                    position += Int64(count)
                }
            }
            if !request.isCancelled { request.finishLoading() }
        } catch {
            if !request.isCancelled { request.finishLoading(with: error) }
        }
        return true
    }
}
