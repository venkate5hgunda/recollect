import AVFoundation
import Foundation
import Testing
@testable import RecollectCore

@Suite(.serialized)
struct MonoPCM16Tests {
    @Test func readsWaveSamplesAndBounds() throws {
        let audio = try MonoPCM16(data: wave(samples: [.min, -1, 0, .max], padding: 3))
        #expect(audio.sampleRate == 16_000 && audio.frameCount == 4)
        #expect(try audio.readFrames(start: 0, count: 4) == expectedSamples)
        #expect(try audio.readFrames(start: 4, count: 0).isEmpty)
        #expect(throws: MonoPCM16Error.invalidRange) { try audio.readFrames(start: -1, count: 1) }
        #expect(throws: MonoPCM16Error.invalidRange) { try audio.readFrames(start: 3, count: 2) }
        #expect(throws: MonoPCM16Error.invalidRange) { try audio.readFrames(start: 0, count: MonoPCM16.maximumFramesPerRead + 1) }
    }

    @Test(arguments: [false, true])
    func readsBothCAFByteOrders(_ littleEndian: Bool) throws {
        let audio = try MonoPCM16(data: caf(samples: [.min, -1, 0, .max], littleEndian: littleEndian))
        #expect(audio.sampleRate == 48_000 && audio.frameCount == 4)
        #expect(try audio.readFrames(start: 0, count: 4) == expectedSamples)
    }

    @Test func rejectsMalformedOrUnsupportedInput() throws {
        let valid = wave(samples: [1, 2])
        for size in 0..<valid.count {
            #expect(throws: MonoPCM16Error.unsupportedOrInvalid) { try MonoPCM16(data: Data(valid.prefix(size))) }
        }
        var stereo = valid
        stereo[22] = 2
        #expect(throws: MonoPCM16Error.unsupportedOrInvalid) { try MonoPCM16(data: stereo) }
        var floatCAF = caf(samples: [1, 2], littleEndian: true)
        floatCAF[35] = 3
        #expect(throws: MonoPCM16Error.unsupportedOrInvalid) { try MonoPCM16(data: floatCAF) }
        var oddData = valid
        oddData[40] = 3
        #expect(throws: MonoPCM16Error.unsupportedOrInvalid) { try MonoPCM16(data: oddData) }
    }

    @Test func handlesDeterministicMalformedHeadersWithoutOutOfBoundsReads() throws {
        let valid = wave(samples: [.min, 0, .max])
        let validCAF = caf(samples: [.min, 0, .max], littleEndian: true)
        var state: UInt64 = 0x4d595df4d0f33173
        func random() -> UInt64 {
            state = state &* 6_364_136_223_846_793_005 &+ 1
            return state
        }
        for iteration in 0..<1_000 {
            var bytes: Data
            if iteration % 2 == 0 {
                bytes = iteration % 4 == 0 ? valid : validCAF
                for _ in 0..<3 {
                    let index = Int(random() % UInt64(bytes.count))
                    bytes[index] = UInt8(truncatingIfNeeded: random() >> 32)
                }
            } else {
                let length = Int(random() % 256)
                bytes = Data((0..<length).map { _ in UInt8(truncatingIfNeeded: random() >> 32) })
            }
            if let audio = try? MonoPCM16(data: bytes) {
                let count = Int(min(audio.frameCount, 16))
                #expect(try audio.readFrames(start: 0, count: count).count == count)
            }
        }
    }

    @Test func readsRecorderEquivalentCAF() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("RecollectPCMFixture-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("microphone.caf")
        try writeRecorderEquivalentCAF(url)
        let bytes = try Data(contentsOf: url)
        print("Synthetic recorder CAF header: \(bytes.prefix(52).map { String(format: "%02x", $0) }.joined())")
        let audio = try MonoPCM16(data: bytes)
        #expect(audio.sampleRate == 48_000 && audio.frameCount == 4)
        #expect(try audio.readFrames(start: 0, count: 4) == expectedSamples)
    }

    private var expectedSamples: [Float] { [-1, Float(-1) / 32_768, 0, Float(32_767) / 32_768] }

    private func wave(samples: [Int16], padding: Int = 0) -> Data {
        var body = Data("WAVEfmt ".utf8)
        body.append(contentsOf: le32(16))
        body.append(contentsOf: le16(1) + le16(1))
        body.append(contentsOf: le32(16_000) + le32(32_000))
        body.append(contentsOf: le16(2) + le16(16))
        if padding > 0 {
            body.append(contentsOf: Data("JUNK".utf8))
            body.append(contentsOf: le32(UInt32(padding)))
            body.append(Data(repeating: 0, count: padding + padding % 2))
        }
        body.append(contentsOf: Data("data".utf8))
        body.append(contentsOf: le32(UInt32(samples.count * 2)))
        for sample in samples { body.append(contentsOf: le16(UInt16(bitPattern: sample))) }
        var result = Data("RIFF".utf8)
        result.append(contentsOf: le32(UInt32(body.count)))
        result.append(body)
        return result
    }

    private func caf(samples: [Int16], littleEndian: Bool) -> Data {
        var result = Data([99, 97, 102, 102, 0, 1, 0, 0])
        result.append(contentsOf: Data("desc".utf8) + Data(be64(32)))
        result.append(contentsOf: be64(Double(48_000).bitPattern))
        result.append(contentsOf: Array("lpcm".utf8))
        result.append(contentsOf: be32(littleEndian ? 2 : 0))
        result.append(contentsOf: be32(2) + be32(1))
        result.append(contentsOf: be32(1) + be32(16))
        result.append(contentsOf: Data("data".utf8) + Data(be64(UInt64(4 + samples.count * 2))) + Data(be32(0)))
        for sample in samples {
            let value = UInt16(bitPattern: sample)
            result.append(contentsOf: littleEndian ? le16(value) : Array(le16(value).reversed()))
        }
        return result
    }

    private func writeRecorderEquivalentCAF(_ url: URL) throws {
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000.0,
            AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false]
        let format = try #require(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 48_000, channels: 1, interleaved: true))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4))
        buffer.frameLength = 4
        let samples = try #require(buffer.int16ChannelData?[0])
        for (index, sample) in [Int16.min, -1, 0, Int16.max].enumerated() { samples[index] = sample }
        let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatInt16, interleaved: true)
        try file.write(from: buffer)
    }

    private func le16(_ n: UInt16) -> [UInt8] { [UInt8(truncatingIfNeeded: n), UInt8(truncatingIfNeeded: n >> 8)] }
    private func le32(_ n: UInt32) -> [UInt8] { le16(UInt16(truncatingIfNeeded: n)) + le16(UInt16(truncatingIfNeeded: n >> 16)) }
    private func be32(_ n: UInt32) -> [UInt8] { Array(le32(n).reversed()) }
    private func be64(_ n: UInt64) -> [UInt8] { be32(UInt32(truncatingIfNeeded: n >> 32)) + be32(UInt32(truncatingIfNeeded: n)) }
}
