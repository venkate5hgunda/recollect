import Foundation

/// The payload and the bytes preflighted for decoding are the same immutable snapshot.
enum PreparedAudioReview: Sendable {
    case memory(Data)
    case file(FileBackedReviewSnapshot)
    case unqualified

    static func prepare(url: URL, expectedSize: Int64, expectedSHA256: String) throws -> PreparedAudioReview {
        try Task.checkCancellation()
        if expectedSize <= MediaReviewSnapshot.maximumBytes {
            let bytes = try MediaReviewSnapshot.load(url: url, expectedSize: expectedSize, expectedSHA256: expectedSHA256)
            try Task.checkCancellation()
            guard MediaContainerGate.isQualifiedPCMWave(bytes) || MediaContainerGate.isSimplePCMCAF(bytes) ||
                  MPEG3Gate.isQualified(bytes) || AACM4AGate.isQualified(bytes) else {
                try Task.checkCancellation()
                return .unqualified
            }
            return .memory(bytes)
        }
        let snapshot = try FileBackedReviewSnapshot.create(source: url, expectedSize: expectedSize,
                                                           expectedSHA256: expectedSHA256)
        try Task.checkCancellation()
        guard MediaContainerGate.isQualifiedPCMWave(snapshot) || MediaContainerGate.isSimplePCMCAF(snapshot) ||
              MPEG3Gate.isQualified(snapshot) || AACM4AGate.isQualified(snapshot) else {
            try Task.checkCancellation()
            return .unqualified
        }
        try Task.checkCancellation()
        return .file(snapshot)
    }
}
