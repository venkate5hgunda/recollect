import Foundation

/// Random access for the existing format gates, with a bounded cache for file snapshots.
/// The reader is confined to one preflight; all reads from a snapshot are positional.
final class ReviewByteReader {
    private enum Storage {
        case memory(Data)
        case file(FileBackedReviewSnapshot)
    }

    let count: Int
    private let storage: Storage
    private(set) var failed = false
    private var cacheStart = -1
    private var cache: [UInt8] = []
    private static let cacheSize = 64 * 1_024

    init(data: Data) {
        self.count = data.count
        self.storage = .memory(data)
    }

    init(snapshot: FileBackedReviewSnapshot) {
        self.count = Int(snapshot.byteCount)
        self.storage = .file(snapshot)
    }

    func byte(at index: Int) -> UInt8 {
        guard index >= 0, index < count, !failed else { failed = true; return 0 }
        switch storage {
        case .memory(let data):
            return data[data.index(data.startIndex, offsetBy: index)]
        case .file(let snapshot):
            if cacheStart < 0 || index < cacheStart || index - cacheStart >= cache.count {
                let start = index - index % Self.cacheSize
                let size = min(Self.cacheSize, count - start)
                guard let bytes = try? snapshot.read(offset: Int64(start), count: size), bytes.count == size else {
                    failed = true
                    return 0
                }
                cache = [UInt8](bytes)
                cacheStart = start
            }
            return cache[index - cacheStart]
        }
    }
}
