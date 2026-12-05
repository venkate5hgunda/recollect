import Foundation

/// A deliberately narrow interim gate. It accepts only canonical, self-contained PCM WAV;
/// all other media stays preserved but unavailable for AVFoundation review until qualified.
/// This is not a defense against the file changing after the check.
enum MediaContainerGate {
    static func isCanonicalPCMWave(_ url: URL) -> Bool {
        do {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            let length = try handle.seekToEnd()
            guard length >= 44, length <= UInt64(UInt32.max) + 8 else { return false }
            try handle.seek(toOffset: 0)
            guard let header = try handle.read(upToCount: 44), header.count == 44 else { return false }
            let b = [UInt8](header)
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
        } catch {
            return false
        }
    }
}
