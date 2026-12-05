import Foundation

/// A deliberately narrow interim gate for simple, self-contained PCM WAV and CAF files;
/// all other media stays preserved but unavailable for AVFoundation review until qualified.
/// Call only with the immutable bytes that will be passed to playback.
enum MediaContainerGate {
    static func isCanonicalPCMWave(_ data: Data) -> Bool {
            let length = UInt64(data.count)
            guard length >= 44, length <= UInt64(UInt32.max) + 8 else { return false }
            let b = [UInt8](data.prefix(44))
            func tag(_ start: Int, _ value: String) -> Bool {
                Array(b[start..<(start + 4)]) == Array(value.utf8)
            }
            func le16(_ i: Int) -> UInt16 { UInt16(b[i]) | (UInt16(b[i + 1]) << 8) }
            func le32(_ i: Int) -> UInt32 {
                UInt32(b[i]) | (UInt32(b[i + 1]) << 8) | (UInt32(b[i + 2]) << 16) | (UInt32(b[i + 3]) << 24)
            }
            guard tag(0, "RIFF"), tag(8, "WAVE"), tag(12, "fmt "), tag(36, "data"),
                  UInt64(le32(4)) == length - 8, le32(16) == 16, le16(20) == 1,
                  (1...8).contains(le16(22)), (8_000...384_000).contains(le32(24)),
                  [8, 16, 24, 32].contains(le16(34)) else { return false }
            let frameSize = UInt32(le16(22)) * UInt32(le16(34) / 8)
            let byteRate = UInt64(le32(24)) * UInt64(frameSize)
            let dataSize = le32(40)
            return UInt32(le16(32)) == frameSize && UInt64(le32(28)) == byteRate &&
                dataSize > 0 && dataSize % frameSize == 0 && dataSize % 2 == 0 &&
                UInt64(dataSize) == length - 44
    }

    static func isSimplePCMCAF(_ data: Data) -> Bool {
            let length = UInt64(data.count)
            guard length >= 64 else { return false }
            func read(_ offset: UInt64, _ size: Int) -> [UInt8] {
                guard offset <= length, UInt64(size) <= length - offset else { return [] }
                let start = data.index(data.startIndex, offsetBy: Int(offset))
                return [UInt8](data[start..<data.index(start, offsetBy: size)])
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
                guard chunks <= 128 else { return false }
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
            return foundDescription && foundData && offset == length
    }

}
