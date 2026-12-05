import CryptoKit
import Darwin
import Dispatch
import Foundation

/// An unlinked, private review copy. Only the owning process holds its descriptor, and
/// closing it releases the copy. This primitive is not yet wired to the review UI.
final class FileBackedReviewSnapshot: @unchecked Sendable {
    static let maximumBytes: Int64 = 4 * 1_024 * 1_024 * 1_024
    private static let freeSpaceReserve: UInt64 = 512 * 1_048_576
    private static let spaceCheckInterval: Int64 = 4 * 1_048_576
    private static let copyGate = DispatchSemaphore(value: 1)
    private let descriptor: Int32
    let byteCount: Int64

    private init(descriptor: Int32, byteCount: Int64) {
        self.descriptor = descriptor
        self.byteCount = byteCount
    }

    deinit { close(descriptor) }

    /// Keep this object alive for the lifetime of any reader using this URL.
    var descriptorURL: URL { URL(fileURLWithPath: "/dev/fd/\(descriptor)") }

    /// Read a bounded range without changing the descriptor offset used by the player.
    func read(offset: Int64, count: Int) throws -> Data {
        guard offset >= 0, count >= 0, count <= 1_048_576, offset <= byteCount,
              Int64(count) <= byteCount - offset else { throw MediaReviewError.invalidRead }
        var buffer = [UInt8](repeating: 0, count: count)
        var received = 0
        while received < count {
            try Task.checkCancellation()
            let n = buffer.withUnsafeMutableBytes { raw in
                Darwin.pread(descriptor, raw.baseAddress!.advanced(by: received), count - received, offset + Int64(received))
            }
            if n < 0 && errno == EINTR { continue }
            guard n > 0 else { throw MediaReviewError.temporaryStorageUnavailable }
            received += n
        }
        return Data(buffer)
    }

    static func create(source: URL, expectedSize: Int64, expectedSHA256: String,
                       temporaryRoot: URL = FileManager.default.temporaryDirectory,
                       availableSpace: @Sendable (Int32) -> UInt64? = filesystemAvailableBytes) throws -> FileBackedReviewSnapshot {
        try Task.checkCancellation()
        guard source.isFileURL, temporaryRoot.isFileURL, expectedSize > 0 else { throw MediaReviewError.unavailable }
        guard expectedSize <= maximumBytes else { throw MediaReviewError.fileBackedTooLarge }
        guard copyGate.wait(timeout: .now()) == .success else { throw MediaReviewError.temporaryStorageBusy }
        defer { copyGate.signal() }
        let input = Darwin.open(source.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard input >= 0 else { throw MediaReviewError.unavailable }
        defer { close(input) }
        var sourceStatus = stat()
        guard fstat(input, &sourceStatus) == 0, sourceStatus.st_mode & S_IFMT == S_IFREG,
              sourceStatus.st_size == expectedSize else { throw MediaReviewError.changed }

        let directory = temporaryRoot.appendingPathComponent("RecollectReview-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
        } catch { throw MediaReviewError.temporaryStorageUnavailable }
        // Remove only an empty directory; never recursively delete unexpected contents.
        defer { _ = rmdir(directory.path) }
        let dir = Darwin.open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard dir >= 0 else { throw MediaReviewError.temporaryStorageUnavailable }
        defer { close(dir) }
        var directoryStatus = stat()
        guard fstat(dir, &directoryStatus) == 0, directoryStatus.st_uid == geteuid(),
              directoryStatus.st_mode & 0o077 == 0 else { throw MediaReviewError.temporaryStorageUnavailable }
        guard let available = availableSpace(dir), available >= UInt64(expectedSize) + freeSpaceReserve else {
            throw MediaReviewError.temporaryStorageUnavailable
        }
        let output = openat(dir, "snapshot", O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard output >= 0 else { throw MediaReviewError.temporaryStorageUnavailable }
        var transferred = false
        defer { if !transferred { close(output) } }
        // No source bytes are written while the file still has a name.
        guard unlinkat(dir, "snapshot", 0) == 0 else { throw MediaReviewError.temporaryStorageUnavailable }
        var hasher = SHA256()
        var copied: Int64 = 0
        var nextSpaceCheck = spaceCheckInterval
        var buffer = [UInt8](repeating: 0, count: 256 * 1_024)
        while copied < expectedSize {
            try Task.checkCancellation()
            let wanted = min(buffer.count, Int(expectedSize - copied))
            let readCount = buffer.withUnsafeMutableBytes { raw in Darwin.read(input, raw.baseAddress, wanted) }
            if readCount < 0 && errno == EINTR { continue }
            guard readCount > 0 else { throw MediaReviewError.changed }
            hasher.update(data: Data(buffer.prefix(readCount)))
            var written = 0
            while written < readCount {
                try Task.checkCancellation()
                let n = buffer.withUnsafeBytes { raw in
                    Darwin.write(output, raw.baseAddress!.advanced(by: written), readCount - written)
                }
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { throw MediaReviewError.temporaryStorageUnavailable }
                written += n
            }
            copied += Int64(readCount)
            if copied >= nextSpaceCheck {
                guard let free = availableSpace(dir), free >= freeSpaceReserve else {
                    throw MediaReviewError.temporaryStorageUnavailable
                }
                nextSpaceCheck = copied + spaceCheckInterval
            }
        }
        guard let remaining = availableSpace(dir), remaining >= freeSpaceReserve else {
            throw MediaReviewError.temporaryStorageUnavailable
        }
        var finalSource = stat()
        guard fstat(input, &finalSource) == 0, finalSource.st_size == expectedSize,
              finalSource.st_dev == sourceStatus.st_dev, finalSource.st_ino == sourceStatus.st_ino else {
            throw MediaReviewError.changed
        }
        let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        guard digest == expectedSHA256 else { throw MediaReviewError.changed }
        try Task.checkCancellation()
        guard fchmod(output, 0o400) == 0, lseek(output, 0, SEEK_SET) == 0 else {
            throw MediaReviewError.temporaryStorageUnavailable
        }
        transferred = true
        return FileBackedReviewSnapshot(descriptor: output, byteCount: copied)
    }

    static func filesystemAvailableBytes(_ directory: Int32) -> UInt64? {
        var filesystem = statfs()
        guard fstatfs(directory, &filesystem) == 0 else { return nil }
        let (available, overflow) = UInt64(filesystem.f_bavail).multipliedReportingOverflow(by: UInt64(filesystem.f_bsize))
        return overflow ? nil : available
    }

}
