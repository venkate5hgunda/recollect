import Foundation

/// Conservative ISO BMFF preflight for one self-contained AAC-LC audio track. Unknown boxes,
/// alternate tracks, external references and unsupported descriptors fail closed.
enum AACM4AGate {
    static func isQualified(_ data: Data) -> Bool { isQualified(ReviewByteReader(data: data)) }
    static func isQualified(_ snapshot: FileBackedReviewSnapshot) -> Bool { isQualified(ReviewByteReader(snapshot: snapshot)) }

    private struct Box {
        let type: String
        let payload: Int
        let end: Int
    }

    private struct Descriptor {
        let tag: UInt8
        let payload: Int
        let end: Int
    }

    private static func isQualified(_ source: ReviewByteReader) -> Bool {
        let length = source.count
        guard length >= 32 else { return false }
        func byte(_ i: Int) -> UInt8 { source.byte(at: i) }
        func u16(_ i: Int) -> UInt16 { (UInt16(byte(i)) << 8) | UInt16(byte(i + 1)) }
        func u32(_ i: Int) -> UInt32 {
            (UInt32(byte(i)) << 24) | (UInt32(byte(i + 1)) << 16) | (UInt32(byte(i + 2)) << 8) | UInt32(byte(i + 3))
        }
        func u64(_ i: Int) -> UInt64 { (UInt64(u32(i)) << 32) | UInt64(u32(i + 4)) }
        func ascii(_ i: Int, _ n: Int) -> String {
            String(bytes: (0..<n).map { byte(i + $0) }, encoding: .ascii) ?? ""
        }
        func box(_ start: Int, _ limit: Int) -> Box? {
            guard start >= 0, start <= limit, limit <= length, limit - start >= 8 else { return nil }
            let rawSize = u32(start)
            var header = 8
            var size = UInt64(rawSize)
            if rawSize == 1 {
                guard limit - start >= 16 else { return nil }
                header = 16
                size = u64(start + 8)
            }
            // Open-ended boxes are deliberately unsupported.
            guard rawSize != 0, size >= UInt64(header), size <= UInt64(limit - start) else { return nil }
            let type = String(bytes: (0..<4).map { byte(start + 4 + $0) }, encoding: .isoLatin1) ?? ""
            guard type.count == 4 else { return nil }
            return Box(type: type, payload: start + header, end: start + Int(size))
        }
        func descriptor(_ start: Int, _ limit: Int) -> Descriptor? {
            guard start < limit else { return nil }
            let tag = byte(start)
            var position = start + 1
            var size = 0
            var done = false
            for _ in 0..<4 {
                guard position < limit else { return nil }
                let b = byte(position)
                position += 1
                size = (size << 7) | Int(b & 0x7f)
                if b & 0x80 == 0 { done = true; break }
            }
            guard done, size <= limit - position else { return nil }
            return Descriptor(tag: tag, payload: position, end: position + size)
        }
        func validESDS(_ item: Box) -> Bool {
            let start = item.payload
            guard item.end - start >= 4, u32(start) == 0,
                  let es = descriptor(start + 4, item.end), es.tag == 3, es.end == item.end,
                  es.end - es.payload >= 3, byte(es.payload + 2) == 0,
                  let config = descriptor(es.payload + 3, es.end), config.tag == 4,
                  config.end - config.payload >= 13, byte(config.payload) == 0x40,
                  byte(config.payload + 1) == 0x15,
                  let specific = descriptor(config.payload + 13, config.end), specific.tag == 5,
                  specific.end == config.end, (2...64).contains(specific.end - specific.payload) else { return false }
            let first = byte(specific.payload)
            let second = byte(specific.payload + 1)
            let audioObject = first >> 3
            let rateIndex = ((first & 7) << 1) | (second >> 7)
            let channels = (second >> 3) & 15
            guard audioObject == 2, rateIndex < 13, (1...7).contains(channels),
                  let sync = descriptor(config.end, es.end), sync.tag == 6,
                  sync.end == es.end, sync.end - sync.payload == 1, byte(sync.payload) == 2 else { return false }
            return true
        }
        func validSampleDescription(_ item: Box) -> Bool {
            let start = item.payload
            guard item.end - start >= 8, u32(start) == 0, u32(start + 4) == 1,
                  let sample = box(start + 8, item.end), sample.type == "mp4a", sample.end == item.end,
                  sample.end - sample.payload >= 28 else { return false }
            // One self-contained data reference and a version-zero audio sample entry.
            guard (0..<6).allSatisfy({ byte(sample.payload + $0) == 0 }),
                  u16(sample.payload + 6) == 1, u16(sample.payload + 8) == 0,
                  (1...8).contains(u16(sample.payload + 16)) else { return false }
            var position = sample.payload + 28
            var sawESDS = false
            while position < sample.end {
                guard let child = box(position, sample.end) else { return false }
                switch child.type {
                case "esds":
                    guard !sawESDS, validESDS(child) else { return false }
                    sawESDS = true
                case "btrt":
                    guard child.end - child.payload == 12 else { return false }
                default: return false
                }
                position = child.end
            }
            return position == sample.end && sawESDS
        }
        func validDataReference(_ item: Box) -> Bool {
            let start = item.payload
            guard item.end - start >= 8, u32(start) == 0, u32(start + 4) == 1,
                  let entry = box(start + 8, item.end), entry.type == "url ", entry.end == item.end,
                  entry.end - entry.payload == 4, u32(entry.payload) == 1 else { return false }
            return true
        }
        func validTextMetadata(_ item: Box) -> Bool {
            guard item.end - item.payload <= 65_560,
                  let value = box(item.payload, item.end), value.type == "data", value.end == item.end,
                  value.end - value.payload > 8 else { return false }
            let type = u32(value.payload)
            guard type == 1 || type == 2 else { return false }
            let start = value.payload + 8 // type and locale
            let bytes = Data((start..<value.end).map { byte($0) })
            guard !source.failed else { return false }
            return String(data: bytes, encoding: type == 1 ? .utf8 : .utf16BigEndian) != nil
        }
        var totalBoxes = 0
        func scan(_ start: Int, _ end: Int, _ parent: String) -> Bool {
            var position = start
            var counts: [String: Int] = [:]
            while position < end {
                totalBoxes += 1
                guard !Task.isCancelled, totalBoxes <= 4_096, let item = box(position, end) else { return false }
                counts[item.type, default: 0] += 1
                let count = counts[item.type] ?? 0
                switch (parent, item.type) {
                case ("root", "ftyp"):
                    guard count == 1, item.end - item.payload >= 8,
                          ["M4A ", "isom", "mp42"].contains(ascii(item.payload, 4)) else { return false }
                case ("root", "mdat"):
                    guard item.end > item.payload else { return false }
                case ("root", "free"), ("root", "skip"):
                    break
                case ("root", "moov"), ("moov", "trak"), ("trak", "mdia"),
                     ("trak", "edts"), ("mdia", "minf"), ("minf", "dinf"),
                     ("minf", "stbl"), ("moov", "udta"):
                    guard count == 1, scan(item.payload, item.end, item.type) else { return false }
                case ("udta", "meta"):
                    guard count == 1, item.end - item.payload >= 4, u32(item.payload) == 0,
                          scan(item.payload + 4, item.end, "meta") else { return false }
                case ("meta", "hdlr"):
                    guard count == 1, item.end - item.payload >= 12, ascii(item.payload + 8, 4) == "mdir" else { return false }
                case ("meta", "ilst"):
                    guard count == 1, item.end - item.payload <= 2 * 1_048_576,
                          scan(item.payload, item.end, "ilst") else { return false }
                case ("ilst", "©nam"), ("ilst", "©ART"), ("ilst", "aART"),
                     ("ilst", "©alb"), ("ilst", "©day"), ("ilst", "©gen"),
                     ("ilst", "©wrt"), ("ilst", "©cmt"), ("ilst", "©too"):
                    guard count == 1, validTextMetadata(item) else { return false }
                case ("mdia", "hdlr"):
                    guard count == 1, item.end - item.payload >= 12, ascii(item.payload + 8, 4) == "soun" else { return false }
                case ("dinf", "dref"):
                    guard count == 1, validDataReference(item) else { return false }
                case ("stbl", "stsd"):
                    guard count == 1, validSampleDescription(item) else { return false }
                case ("stbl", "sgpd"), ("stbl", "sbgp"):
                    // AAC roll recovery grouping only; no encryption or unknown groups.
                    guard count == 1, item.end - item.payload >= 8,
                          item.end - item.payload <= 65_536, ascii(item.payload + 4, 4) == "roll" else { return false }
                case ("moov", "mvhd"), ("trak", "tkhd"), ("edts", "elst"),
                     ("mdia", "mdhd"), ("minf", "smhd"), ("stbl", "stts"),
                     ("stbl", "stsc"), ("stbl", "stsz"), ("stbl", "stco"),
                     ("stbl", "co64"), ("stbl", "ctts"), ("stbl", "stss"):
                    guard count == 1 else { return false }
                default: return false
                }
                position = item.end
            }
            guard position == end else { return false }
            switch parent {
            case "root": return counts["ftyp"] == 1 && counts["moov"] == 1 && (counts["mdat"] ?? 0) > 0
            case "moov": return counts["mvhd"] == 1 && counts["trak"] == 1
            case "trak": return counts["tkhd"] == 1 && counts["mdia"] == 1
            case "edts": return counts["elst"] == 1
            case "mdia": return counts["mdhd"] == 1 && counts["hdlr"] == 1 && counts["minf"] == 1
            case "minf": return counts["smhd"] == 1 && counts["dinf"] == 1 && counts["stbl"] == 1
            case "dinf": return counts["dref"] == 1
            case "stbl": return counts["stsd"] == 1 && counts["stts"] == 1 && counts["stsc"] == 1 &&
                counts["stsz"] == 1 && ((counts["stco"] == 1) != (counts["co64"] == 1))
            case "udta": return counts["meta"] == 1
            case "meta": return counts["hdlr"] == 1 && counts["ilst"] == 1
            case "ilst": return true
            default: return false
            }
        }
        return scan(0, length, "root") && !source.failed
    }
}
