import Foundation

/// Conservative, bounded MPEG Layer III framing and text-only ID3 preflight. This does not
/// decode audio or establish that every MP3 variant is supported by the system decoder.
enum MPEG3Gate {
    static func isQualified(_ data: Data) -> Bool {
        let count = data.count
        guard count >= 8 else { return false }
        func byte(_ i: Int) -> UInt8 { data[data.index(data.startIndex, offsetBy: i)] }
        func tag(_ i: Int, _ value: String) -> Bool {
            guard i >= 0, value.utf8.count <= count - i else { return false }
            return Array((0..<value.utf8.count).map { byte(i + $0) }) == Array(value.utf8)
        }
        func syncSafe(_ i: Int) -> Int? {
            let b = (0..<4).map { byte(i + $0) }
            guard b.allSatisfy({ $0 & 0x80 == 0 }) else { return nil }
            return b.reduce(0) { ($0 << 7) | Int($1) }
        }
        func bigEndian(_ i: Int) -> Int {
            (0..<4).reduce(0) { ($0 << 8) | Int(byte(i + $1)) }
        }
        var position = 0
        if tag(0, "ID3") {
            guard count >= 10, (byte(3) == 3 || byte(3) == 4), byte(4) == 0,
                  byte(5) == 0, let size = syncSafe(6), size <= 65_536,
                  size <= count - 10 else { return false }
            let version = byte(3)
            let end = 10 + size
            let allowed: Set<String> = ["TIT2", "TPE1", "TALB", "TRCK", "TDRC", "TYER", "TCON", "TSSE", "TENC"]
            var fields = 0
            position = 10
            while position < end {
                if byte(position) == 0 {
                    guard (position..<end).allSatisfy({ byte($0) == 0 }) else { return false }
                    position = end
                    break
                }
                fields += 1
                guard fields <= 64, end - position >= 10 else { return false }
                let name = String(bytes: (0..<4).map { byte(position + $0) }, encoding: .ascii) ?? ""
                let fieldSize = version == 4 ? syncSafe(position + 4) : bigEndian(position + 4)
                guard allowed.contains(name), let fieldSize, fieldSize > 0,
                      byte(position + 8) == 0, byte(position + 9) == 0,
                      fieldSize <= end - position - 10,
                      byte(position + 10) <= (version == 3 ? 1 : 3) else { return false }
                position += 10 + fieldSize
            }
            guard position == end else { return false }
        }
        var end = count
        if end - position >= 128 && tag(end - 128, "TAG") { end -= 128 }
        var frames = 0
        var streamVersion: UInt8?
        var streamRate: Int?
        let rates = [44_100, 48_000, 32_000]
        let mpeg1Rates = [32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320]
        let mpeg2Rates = [8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160]
        while position < end {
            guard end - position >= 4, byte(position) == 0xff,
                  byte(position + 1) & 0xe0 == 0xe0 else { return false }
            let h1 = byte(position + 1)
            let h2 = byte(position + 2)
            let h3 = byte(position + 3)
            let version = (h1 >> 3) & 3
            let layer = (h1 >> 1) & 3
            let bitIndex = Int(h2 >> 4)
            let rateIndex = Int((h2 >> 2) & 3)
            guard version != 1, layer == 1, (1...14).contains(bitIndex), rateIndex < 3,
                  h3 & 3 != 2 else { return false }
            let divisor = version == 3 ? 1 : (version == 2 ? 2 : 4)
            let rate = rates[rateIndex] / divisor
            guard streamVersion == nil || streamVersion == version,
                  streamRate == nil || streamRate == rate else { return false }
            streamVersion = version
            streamRate = rate
            let bitrate = (version == 3 ? mpeg1Rates : mpeg2Rates)[bitIndex - 1]
            let length = (version == 3 ? 144_000 : 72_000) * bitrate / rate + Int((h2 >> 1) & 1)
            let minimum = h1 & 1 == 0 ? 6 : 4
            guard length >= minimum, length <= end - position else { return false }
            frames += 1
            guard frames <= 200_000 else { return false }
            position += length
        }
        return position == end && frames >= 2
    }
}
