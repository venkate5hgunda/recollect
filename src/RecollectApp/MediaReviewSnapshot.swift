import CryptoKit
import Darwin
import Foundation

/// Bounded, hash-verified bytes for one review. No file is created and the caller owns the bytes.
enum MediaReviewSnapshot {
    static let maximumBytes: Int64 = 32 * 1_048_576

    static func load(url: URL, expectedSize: Int64, expectedSHA256: String) throws -> Data {
        guard url.isFileURL, expectedSize > 0 else { throw MediaReviewError.unavailable }
        guard expectedSize <= maximumBytes else { throw MediaReviewError.tooLarge }
        let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw MediaReviewError.unavailable }
        defer { close(fd) }
        var status = stat()
        guard fstat(fd, &status) == 0, status.st_mode & S_IFMT == S_IFREG,
              status.st_size == expectedSize else { throw MediaReviewError.changed }
        var bytes = Data()
        bytes.reserveCapacity(Int(expectedSize))
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while bytes.count < Int(expectedSize) {
            try Task.checkCancellation()
            let want = min(buffer.count, Int(expectedSize) - bytes.count)
            let n = buffer.withUnsafeMutableBytes { raw in Darwin.read(fd, raw.baseAddress, want) }
            if n < 0 && errno == EINTR { continue }
            guard n > 0 else { throw MediaReviewError.changed }
            bytes.append(contentsOf: buffer.prefix(n))
        }
        try Task.checkCancellation()
        var finalStatus = stat()
        guard fstat(fd, &finalStatus) == 0, finalStatus.st_size == expectedSize,
              finalStatus.st_dev == status.st_dev, finalStatus.st_ino == status.st_ino else {
            throw MediaReviewError.changed
        }
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        guard digest == expectedSHA256 else { throw MediaReviewError.changed }
        return bytes
    }
}

enum MediaReviewError: Error, LocalizedError, Equatable {
    case tooLarge
    case unavailable
    case changed
    case fileBackedTooLarge
    case temporaryStorageUnavailable
    case temporaryStorageBusy
    case invalidRead
    case unqualifiedContainer

    var errorDescription: String? {
        switch self {
        case .tooLarge: "This file is too large for the current review limit of 32 MiB. The original remains in your library."
        case .unavailable: "The original could not be opened for review. The original remains in your library."
        case .changed: "The original changed or no longer matches its saved checksum. Review was stopped."
        case .fileBackedTooLarge: "This file exceeds the current 4 GiB review limit. The original remains in your library."
        case .temporaryStorageUnavailable: "Private temporary storage for review is unavailable or insufficient. The original remains in your library."
        case .temporaryStorageBusy: "Another large review is being prepared. Try again when it finishes."
        case .invalidRead: "The requested review data is unavailable. The original remains in your library."
        case .unqualifiedContainer: "Playback requires a supported self-contained PCM WAV, PCM CAF, MP3, or AAC-LC M4A file. The original remains in your library."
        }
    }
}
