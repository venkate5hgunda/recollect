import Foundation

/// A deliberately narrow interim gate for bounded, self-contained PCM WAV and simple CAF files;
/// all other media stays preserved but unavailable for AVFoundation review until qualified.
/// Call only with the immutable bytes that will be passed to playback.
enum MediaContainerGate {
    static func isQualifiedPCMWave(_ data: Data) -> Bool {
        isQualifiedPCMWave(ReviewByteReader(data: data))
    }

    static func isQualifiedPCMWave(_ snapshot: FileBackedReviewSnapshot) -> Bool {
        isQualifiedPCMWave(ReviewByteReader(snapshot: snapshot))
    }

    private static func isQualifiedPCMWave(_ source: ReviewByteReader) -> Bool {
        let length = source.count
        guard length >= 44, UInt64(length) <= UInt64(UInt32.max) + 8 else { return false }
        func byte(_ i: Int) -> UInt8 { source.byte(at: i) }
        func tag(_ i: Int, _ value: String) -> Bool {
            Array((0..<4).map { byte(i + $0) }) == Array(value.utf8)
        }
        func le16(_ i: Int) -> UInt16 { UInt16(byte(i)) | (UInt16(byte(i + 1)) << 8) }
        func le32(_ i: Int) -> UInt32 {
            UInt32(byte(i)) | (UInt32(byte(i + 1)) << 8) | (UInt32(byte(i + 2)) << 16) | (UInt32(byte(i + 3)) << 24)
        }
        guard tag(0, "RIFF"), tag(8, "WAVE"), UInt64(le32(4)) == UInt64(length - 8) else { return false }
        let allowedInfo: Set<String> = ["IART", "ICMT", "ICOP", "ICRD", "IGNR", "INAM", "IPRD", "ISFT", "ITRK"]
        func validInfo(_ start: Int, _ size: Int) -> Bool {
            guard size >= 4, size <= 65_536, tag(start, "INFO") else { return false }
            var position = start + 4
            let end = start + size
            while position < end {
                guard end - position >= 8 else { return false }
                let name = String(bytes: (0..<4).map { byte(position + $0) }, encoding: .ascii) ?? ""
                let count = Int(le32(position + 4))
                guard allowedInfo.contains(name), count <= end - position - 8 else { return false }
                let padded = count + (count & 1)
                guard padded <= end - position - 8 else { return false }
                position += 8 + padded
            }
            return position == end
        }
        var position = 12
        var chunks = 0
        var frameSize: UInt32 = 0
        var foundData = false
        var isFloat = false
        var factFrames: UInt32?
        var dataFrames: UInt64 = 0
        while position < length {
            chunks += 1
            guard !Task.isCancelled, chunks <= 256, length - position >= 8 else { return false }
            let name = String(bytes: (0..<4).map { byte(position + $0) }, encoding: .ascii) ?? ""
            let size = Int(le32(position + 4))
            let start = position + 8
            guard size <= length - start else { return false }
            let padded = size + (size & 1)
            guard padded <= length - start else { return false }
            switch name {
            case "fmt ":
                guard frameSize == 0, !foundData, size >= 16,
                      (1...8).contains(le16(start + 2)), (8_000...384_000).contains(le32(start + 4)) else { return false }
                let format = le16(start)
                let bits = le16(start + 14)
                let encoding: UInt16
                if format == 1 || format == 3 {
                    guard size == 16 || (size == 18 && le16(start + 16) == 0) else { return false }
                    encoding = format
                } else if format == 0xfffe {
                    guard size == 40, le16(start + 16) == 22,
                          le16(start + 18) > 0, le16(start + 18) <= bits else { return false }
                    // KSDATAFORMAT_SUBTYPE_PCM and IEEE_FLOAT, serialized as little-endian GUIDs.
                    let suffix: [UInt8] = [0, 0, 0, 0, 0, 0x10, 0, 0x80, 0, 0, 0xaa, 0, 0x38, 0x9b, 0x71]
                    guard Array((1..<16).map { byte(start + 24 + $0) }) == suffix else { return false }
                    encoding = UInt16(byte(start + 24))
                    guard encoding == 1 || encoding == 3,
                          encoding != 3 || le16(start + 18) == bits else { return false }
                } else { return false }
                guard encoding == 1 ? [8, 16, 24, 32].contains(bits) : [32, 64].contains(bits) else { return false }
                let frame = UInt32(le16(start + 2)) * UInt32(bits / 8)
                let byteRate = UInt64(le32(start + 4)) * UInt64(frame)
                guard UInt32(le16(start + 12)) == frame, UInt64(le32(start + 8)) == byteRate else { return false }
                isFloat = encoding == 3
                frameSize = frame
            case "fact":
                guard frameSize > 0, !foundData, factFrames == nil, size == 4 else { return false }
                factFrames = le32(start)
            case "data":
                guard frameSize > 0, !foundData, size > 0, UInt64(size) % UInt64(frameSize) == 0 else { return false }
                dataFrames = UInt64(size) / UInt64(frameSize)
                foundData = true
            case "JUNK", "PAD ":
                guard size <= 1_048_576 else { return false }
            case "LIST":
                guard validInfo(start, size) else { return false }
            default: return false
            }
            position = start + padded
        }
        guard !source.failed, position == length, frameSize > 0, foundData, !isFloat || factFrames != nil else { return false }
        return factFrames.map { UInt64($0) == dataFrames } ?? true
    }

    static func isSimplePCMCAF(_ data: Data) -> Bool {
        isSimplePCMCAF(ReviewByteReader(data: data))
    }

    static func isSimplePCMCAF(_ snapshot: FileBackedReviewSnapshot) -> Bool {
        isSimplePCMCAF(ReviewByteReader(snapshot: snapshot))
    }

    private static func isSimplePCMCAF(_ source: ReviewByteReader) -> Bool {
            let length = UInt64(source.count)
            guard length >= 64 else { return false }
            func read(_ offset: UInt64, _ size: Int) -> [UInt8] {
                guard offset <= length, UInt64(size) <= length - offset else { return [] }
                return (0..<size).map { source.byte(at: Int(offset) + $0) }
            }
            func be32(_ b: [UInt8], _ i: Int) -> UInt32 {
                (UInt32(b[i]) << 24) | (UInt32(b[i + 1]) << 16) | (UInt32(b[i + 2]) << 8) | UInt32(b[i + 3])
            }
            func be64(_ b: [UInt8], _ i: Int) -> UInt64 {
                (UInt64(be32(b, i)) << 32) | UInt64(be32(b, i + 4))
            }
            let header = read(0, 8)
            guard header == [99, 97, 102, 102, 0, 1, 0, 0] else { return false }
            var offset: UInt64 = 8
            var foundDescription = false
            var foundData = false
            var packetBytes: UInt32 = 0
            var chunks = 0
            while offset < length {
                chunks += 1
                guard !Task.isCancelled, chunks <= 128 else { return false }
                let chunk = read(offset, 12)
                guard chunk.count == 12 else { return false }
                let tag = String(bytes: chunk[0..<4], encoding: .ascii) ?? ""
                let rawSize = be64(chunk, 4)
                offset += 12
                let size = rawSize == UInt64.max && tag == "data" ? length - offset : rawSize
                guard size <= length - offset else { return false }
                switch tag {
                case "desc":
                    guard !foundDescription, !foundData, size == 32 else { return false }
                    let desc = read(offset, 32)
                    guard desc.count == 32, String(bytes: desc[8..<12], encoding: .ascii) == "lpcm" else { return false }
                    let rate = Double(bitPattern: be64(desc, 0))
                    let bytesPerPacket = be32(desc, 16)
                    let framesPerPacket = be32(desc, 20)
                    let channels = be32(desc, 24)
                    let bits = be32(desc, 28)
                    guard rate.isFinite, (8_000...384_000).contains(rate), (1...8).contains(channels),
                          [8, 16, 24, 32, 64].contains(bits), framesPerPacket == 1,
                          bytesPerPacket > 0, bytesPerPacket <= channels * (bits / 8),
                          bytesPerPacket % (bits / 8) == 0 else { return false }
                    packetBytes = bytesPerPacket
                    foundDescription = true
                case "data":
                    guard foundDescription, !foundData, size > 4,
                          (size - 4) % UInt64(packetBytes) == 0 else { return false }
                    let edits = read(offset, 4)
                    // The CAF edit count is a revision counter, not an external reference.
                    guard edits.count == 4 else { return false }
                    foundData = true
                case "chan", "info":
                    guard foundDescription, size <= 65_536 else { return false }
                case "free": break
                default: return false
                }
                offset += size
            }
            return !source.failed && foundDescription && foundData && offset == length
    }

}
