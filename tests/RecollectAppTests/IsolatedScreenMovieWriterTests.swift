@preconcurrency import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import os
import RecollectCore
import Testing
@testable import RecollectApp

struct IsolatedScreenMovieWriterTests {
    @Test(arguments: [true, false])
    func nativeWriterSealsTimedAudioWithOptionalVideo(includesVideo: Bool) async throws {
        guard #available(macOS 15, *) else { return }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("RecollectNativeMovie-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let library = try RecordingLibrary(root: root)
        let audioSource: ScreenVideoAudioSource = includesVideo ? .systemAndMicrophone : .applicationAndMicrophone
        let outputRole = try #require(audioSource.isolatedOutputRole)
        let draft = try await library.beginScreenVideoSegment(sessionID: UUID(), segmentIndex: 0,
            source: includesVideo ? .display : .application, offsetSeconds: 0, audioSource: audioSource, userConfirmedAt: Date(),
            applicationBundleIdentifier: includesVideo ? nil : "com.example.synthetic", microphoneDeviceUID: "synthetic",
            audioOnly: !includesVideo)
        let url = try await library.screenVideoSegmentURL(for: draft.id)
        let startNotifications = OSAllocatedUnfairLock(initialState: 0)
        let writer = IsolatedScreenMovieWriter(url: url, width: 64, height: 64, outputRole: outputRole, includesVideo: includesVideo) {
            startNotifications.withLock { $0 += 1 }
        } onFailure: {
            Issue.record("Writer rejected a synthetic sample")
        }
        let format = try #require(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 48_000,
                                                channels: 1, interleaved: true))
        for index in 0..<10 {
            let time = CMTime(value: CMTimeValue(30 + index), timescale: 30)
            let frame = includesVideo ? try video(at: time) : nil
            let system = try audio(at: time, format: format, amplitude: Int16(2_000))
            let microphoneTime = CMTimeAdd(time, CMTime(value: 1, timescale: 120))
            let microphone = try audio(at: microphoneTime, format: format, amplitude: Int16(-2_000))
            writer.sampleQueue.sync {
                if let frame { writer.receive(frame, on: .video) }
                writer.receive(system, on: .outputAudio)
                writer.receive(microphone, on: .microphone)
            }
            if index == 0 {
                #expect(startNotifications.withLock { $0 } == 0)
            }
            try await Task.sleep(for: .milliseconds(35))
        }
        try await writer.finish()
        #expect(startNotifications.withLock { $0 } == 1)
        let written = try Data(contentsOf: url)
        let recording = try await library.finishScreenVideoSegment(draft.id)
        let origin = try #require(recording.screenVideo)
        let tracks = try #require(origin.isolatedAudioTracks)
        #expect(origin.segment.includesVideo == includesVideo)
        #expect((origin.trackRange != nil) == includesVideo)
        #expect(Set(tracks.map(\.role)) == [outputRole, .microphone])
        #expect(Set(tracks.map(\.trackID)).count == 2)
        #expect(tracks.allSatisfy { $0.range.durationSeconds > 0.2 })
        let original = try await library.verifiedOriginalURL(for: recording.id)
        #expect(try Data(contentsOf: original) == written)
    }

    @Test func sourceWarningsDistinguishMissingSamplesSilenceAndRecovery() throws {
        let mono = try #require(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 48_000,
                                             channels: 1, interleaved: true))
        let stereo = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000,
                                               channels: 2, interleaved: true))
        let mic = ScreenAudioSignal()
        let output = ScreenAudioSignal()
        let start = ContinuousClock.now
        #expect(mic.warning(since: start, now: start) == nil)
        #expect(mic.warning(since: start, now: start + .seconds(1)) == .noSamples)

        for index in 0...60 {
            let stamp = CMTime(value: Int64(index), timescale: 30)
            let arrival = start + .milliseconds(33 * index)
            try mic.observe(audio(at: stamp, format: mono, amplitude: Int16.zero), now: arrival)
            try output.observe(audio(at: stamp, format: stereo, amplitude: Float(0.2)), now: arrival)
        }
        let now = start + .seconds(2)
        #expect(mic.warning(since: start, now: now) == .quiet)
        #expect(output.warning(since: start, now: now) == nil)
        #expect(mic.warning(since: start, now: now + .seconds(1)) == .noSamples)

        let later = now + .seconds(1)
        let separated = CMTime(value: 3, timescale: 1)
        try mic.observe(audio(at: separated, format: mono, amplitude: Int16.zero), now: later)
        #expect(mic.warning(since: start, now: later) == nil)

        try output.observe(audio(at: separated, format: stereo, amplitude: Float.nan), now: later)
        #expect(output.warning(since: start, now: later) == .levelUnavailable)
        try output.observe(audio(at: separated, format: stereo, amplitude: Float(0.2)), now: later)
        #expect(output.warning(since: start, now: later) == nil)
    }

    @Test func planarPCMChecksTheRightChannelIndependently() throws {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        let pcm = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1_600))
        pcm.frameLength = pcm.frameCapacity
        let channels = try #require(pcm.floatChannelData)
        channels[0].initialize(repeating: .nan, count: Int(pcm.frameLength))
        channels[1].initialize(repeating: 0.2, count: Int(pcm.frameLength))
        let signal = ScreenAudioSignal()
        let start = ContinuousClock.now
        func observe(at stamp: CMTime) throws {
            var buffer: CMSampleBuffer?
            try #require(CMAudioSampleBufferCreateWithPacketDescriptions(allocator: kCFAllocatorDefault, dataBuffer: nil,
                dataReady: false, makeDataReadyCallback: nil, refcon: nil, formatDescription: format.formatDescription,
                sampleCount: Int(pcm.frameLength), presentationTimeStamp: stamp, packetDescriptions: nil,
                sampleBufferOut: &buffer) == noErr)
            let sample = try #require(buffer)
            try #require(CMSampleBufferSetDataBufferFromAudioBufferList(sample,
                blockBufferAllocator: kCFAllocatorDefault, blockBufferMemoryAllocator: kCFAllocatorDefault,
                flags: 0, bufferList: pcm.audioBufferList) == noErr)
            try #require(CMSampleBufferSetDataReady(sample) == noErr)
            signal.observe(sample, now: start)
        }
        try observe(at: .zero)
        #expect(signal.warning(since: start, now: start) == .levelUnavailable)
        channels[0].update(repeating: 0, count: Int(pcm.frameLength))
        for index in 1...61 {
            try observe(at: CMTime(value: Int64(index), timescale: 30))
        }
        #expect(signal.warning(since: start, now: start) == nil)
    }

    private func video(at time: CMTime) throws -> CMSampleBuffer {
        var pixel: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey as String: [String: Int]()] as CFDictionary
        try #require(CVPixelBufferCreate(kCFAllocatorDefault, 64, 64, kCVPixelFormatType_32BGRA, attributes, &pixel) == kCVReturnSuccess)
        let image = try #require(pixel)
        try #require(CVPixelBufferLockBaseAddress(image, []) == kCVReturnSuccess)
        if let bytes = CVPixelBufferGetBaseAddress(image) { memset(bytes, 96, CVPixelBufferGetDataSize(image)) }
        CVPixelBufferUnlockBaseAddress(image, [])
        var description: CMVideoFormatDescription?
        try #require(CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault,
                                                                  imageBuffer: image, formatDescriptionOut: &description) == noErr)
        let format = try #require(description)
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 30), presentationTimeStamp: time,
                                        decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        try #require(CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: image,
            formatDescription: format, sampleTiming: &timing, sampleBufferOut: &sample) == noErr)
        return try #require(sample)
    }

    private func audio<T>(at time: CMTime, format: AVAudioFormat, amplitude: T) throws -> CMSampleBuffer {
        let frames = 1_600
        let samples = Array(repeating: amplitude, count: frames * Int(format.channelCount))
        let bytes = samples.count * MemoryLayout<T>.stride
        var block: CMBlockBuffer?
        try #require(CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: bytes,
            blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0, dataLength: bytes,
            flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block) == noErr)
        let data = try #require(block)
        try samples.withUnsafeBytes { raw in
            let source = try #require(raw.baseAddress)
            try #require(CMBlockBufferReplaceDataBytes(with: source, blockBuffer: data, offsetIntoDestination: 0,
                                                       dataLength: bytes) == noErr)
        }
        var sample: CMSampleBuffer?
        try #require(CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: kCFAllocatorDefault,
            dataBuffer: data, formatDescription: format.formatDescription, sampleCount: frames, presentationTimeStamp: time,
            packetDescriptions: nil, sampleBufferOut: &sample) == noErr)
        return try #require(sample)
    }
}
