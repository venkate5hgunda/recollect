import Foundation

public enum MonoPCM16Error: Error, Equatable, Sendable {
    case unsupportedOrInvalid
    case invalidRange
}

/// A narrow decoder for self-contained mono signed 16-bit PCM WAV and CAF. It never follows
/// container references. Callers must verify the source and authorize processing separately.
public struct MonoPCM16: Sendable {
    public static let maximumFramesPerRead = 8_192
    public let sampleRate: Int
    public let frameCount: Int64
    /// Present only when the bytes come from a verified file-backed job snapshot.
    public let sourceInput: JobInput?
    let capturedAudioRole: SpeechJobContext.AudioRole?
    private let source: Source
    private let audioOffset: Int64
    private let littleEndian: Bool

    public init(data: Data) throws {
        try self.init(source: .memory(data), sourceInput: nil)
    }

    public init(snapshot: JobInputFileSnapshot) throws {
        try self.init(source: .file(snapshot), sourceInput: snapshot.input)
    }

    static func speechInput(from snapshot: JobInputFileSnapshot, role: SpeechJobContext.AudioRole? = nil) async throws -> Self {
        if snapshot.containsSingleCaptureAudioTrack || snapshot.isolatedAudioTracks != nil || role != nil {
            let wave = try await CapturedMovieAudio.decode(snapshot, role: role)
            return try Self(source: .memory(wave), sourceInput: snapshot.input, capturedAudioRole: role)
        }
        return try Self(snapshot: snapshot)
    }

    private init(source: Source, sourceInput: JobInput?, capturedAudioRole: SpeechJobContext.AudioRole? = nil) throws {
        let header = try source.read(offset: 0, count: 12)
        let descriptor: Descriptor
        if Array(header.prefix(4)) == Array("RIFF".utf8) {
            descriptor = try Self.wave(source, header: header)
        } else if Array(header.prefix(4)) == Array("caff".utf8) {
            descriptor = try Self.caf(source, header: header)
        } else { throw MonoPCM16Error.unsupportedOrInvalid }
        self.source = source
        self.sourceInput = sourceInput
        self.capturedAudioRole = capturedAudioRole
        sampleRate = descriptor.sampleRate
        frameCount = descriptor.frameCount
        audioOffset = descriptor.audioOffset
        littleEndian = descriptor.littleEndian
    }

    /// Samples are normalized to [-1, 1). The original remains unchanged.
    public func readFrames(start: Int64, count: Int) throws -> [Float] {
        try Task.checkCancellation()
        guard start >= 0, count >= 0, count <= Self.maximumFramesPerRead,
              start <= frameCount, Int64(count) <= frameCount - start else { throw MonoPCM16Error.invalidRange }
        let bytes = [UInt8](try source.read(offset: audioOffset + start * 2, count: count * 2))
        var output = [Float]()
        output.reserveCapacity(count)
        for i in 0..<count {
            let first = UInt16(bytes[i * 2]), second = UInt16(bytes[i * 2 + 1])
            let value = littleEndian ? first | (second << 8) : (first << 8) | second
            output.append(Float(Int16(bitPattern: value)) / 32_768)
        }
        return output
    }

    private struct Descriptor {
        let sampleRate: Int
        let frameCount: Int64
        let audioOffset: Int64
        let littleEndian: Bool
    }

    private static func wave(_ source: Source, header: Data) throws -> Descriptor {
        let head = [UInt8](header)
        guard tag(head, 8) == "WAVE", Int64(le32(head, 4)) == source.count - 8 else {
            throw MonoPCM16Error.unsupportedOrInvalid
        }
        var position: Int64 = 12
        var chunks = 0
        var rate: Int?
        var audio: (Int64, Int64)?
        while position < source.count {
            try Task.checkCancellation()
            chunks += 1
            guard chunks <= 256, source.count - position >= 8 else { throw MonoPCM16Error.unsupportedOrInvalid }
            let chunk = [UInt8](try source.read(offset: position, count: 8))
            let size = Int64(le32(chunk, 4)), start = position + 8
            let padded = size + size % 2
            guard padded <= source.count - start else { throw MonoPCM16Error.unsupportedOrInvalid }
            switch tag(chunk, 0) {
            case "fmt ":
                guard rate == nil, audio == nil, size == 16 || size == 18 else { throw MonoPCM16Error.unsupportedOrInvalid }
                let format = [UInt8](try source.read(offset: start, count: Int(size)))
                let hz = Int(le32(format, 4))
                guard le16(format, 0) == 1, le16(format, 2) == 1, (8_000...96_000).contains(hz),
                      le16(format, 12) == 2, le16(format, 14) == 16,
                      UInt64(le32(format, 8)) == UInt64(hz) * 2,
                      size == 16 || le16(format, 16) == 0 else { throw MonoPCM16Error.unsupportedOrInvalid }
                rate = hz
            case "data":
                guard rate != nil, audio == nil, size > 0, size % 2 == 0 else { throw MonoPCM16Error.unsupportedOrInvalid }
                audio = (start, size / 2)
            default: break
            }
            position = start + padded
        }
        guard position == source.count, let rate, let audio else { throw MonoPCM16Error.unsupportedOrInvalid }
        return Descriptor(sampleRate: rate, frameCount: audio.1, audioOffset: audio.0, littleEndian: true)
    }

    private static func caf(_ source: Source, header: Data) throws -> Descriptor {
        let head = [UInt8](header)
        guard Array(head[0..<8]) == [99, 97, 102, 102, 0, 1, 0, 0] else { throw MonoPCM16Error.unsupportedOrInvalid }
        var position: Int64 = 8
        var chunks = 0
        var rate: Int?
        var littleEndian = false
        var audio: (Int64, Int64)?
        while position < source.count {
            try Task.checkCancellation()
            chunks += 1
            guard chunks <= 128, source.count - position >= 12 else { throw MonoPCM16Error.unsupportedOrInvalid }
            let chunk = [UInt8](try source.read(offset: position, count: 12))
            let name = tag(chunk, 0), rawSize = be64(chunk, 4), start = position + 12
            let size: Int64
            if rawSize == UInt64.max && name == "data" { size = source.count - start }
            else {
                guard rawSize <= UInt64(source.count - start) else { throw MonoPCM16Error.unsupportedOrInvalid }
                size = Int64(rawSize)
            }
            switch name {
            case "desc":
                guard rate == nil, audio == nil, size == 32 else { throw MonoPCM16Error.unsupportedOrInvalid }
                let desc = [UInt8](try source.read(offset: start, count: 32))
                let hz = Double(bitPattern: be64(desc, 0)), flags = be32(desc, 12)
                guard tag(desc, 8) == "lpcm", hz.isFinite, hz.rounded() == hz, (8_000...96_000).contains(hz),
                      flags & ~UInt32(2) == 0, be32(desc, 16) == 2, be32(desc, 20) == 1,
                      be32(desc, 24) == 1, be32(desc, 28) == 16 else { throw MonoPCM16Error.unsupportedOrInvalid }
                rate = Int(hz)
                littleEndian = flags & 2 != 0
            case "data":
                guard rate != nil, audio == nil, size > 4, (size - 4) % 2 == 0 else { throw MonoPCM16Error.unsupportedOrInvalid }
                audio = (start + 4, (size - 4) / 2)
            default: break
            }
            position = start + size
        }
        guard position == source.count, let rate, let audio else { throw MonoPCM16Error.unsupportedOrInvalid }
        return Descriptor(sampleRate: rate, frameCount: audio.1, audioOffset: audio.0, littleEndian: littleEndian)
    }

    private static func tag(_ b: [UInt8], _ i: Int) -> String { String(bytes: b[i..<(i + 4)], encoding: .ascii) ?? "" }
    private static func le16(_ b: [UInt8], _ i: Int) -> UInt16 { UInt16(b[i]) | UInt16(b[i + 1]) << 8 }
    private static func le32(_ b: [UInt8], _ i: Int) -> UInt32 { UInt32(le16(b, i)) | UInt32(le16(b, i + 2)) << 16 }
    private static func be32(_ b: [UInt8], _ i: Int) -> UInt32 {
        UInt32(b[i]) << 24 | UInt32(b[i + 1]) << 16 | UInt32(b[i + 2]) << 8 | UInt32(b[i + 3])
    }
    private static func be64(_ b: [UInt8], _ i: Int) -> UInt64 { UInt64(be32(b, i)) << 32 | UInt64(be32(b, i + 4)) }

    private enum Source: Sendable {
        case memory(Data)
        case file(JobInputFileSnapshot)

        var count: Int64 {
            switch self { case .memory(let bytes): Int64(bytes.count); case .file(let file): file.byteCount }
        }

        func read(offset: Int64, count: Int) throws -> Data {
            guard offset >= 0, count >= 0, offset <= self.count, Int64(count) <= self.count - offset else {
                throw MonoPCM16Error.unsupportedOrInvalid
            }
            switch self {
            case .memory(let bytes):
                let start = bytes.startIndex + Int(offset)
                return bytes.subdata(in: start..<(start + count))
            case .file(let file):
                return try file.read(offset: offset, count: count)
            }
        }
    }
}
