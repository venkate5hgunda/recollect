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
            let system = try audio(at: time, format: format, amplitude: 2_000)
            let microphoneTime = CMTimeAdd(time, CMTime(value: 1, timescale: 120))
            let microphone = try audio(at: microphoneTime, format: format, amplitude: -2_000)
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

    private func audio(at time: CMTime, format: AVAudioFormat, amplitude: Int16) throws -> CMSampleBuffer {
        let frames = 1_600
        let samples = Array(repeating: amplitude, count: frames)
        let bytes = samples.count * MemoryLayout<Int16>.stride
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
