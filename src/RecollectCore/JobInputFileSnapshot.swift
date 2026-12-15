import CryptoKit
import Darwin
import Dispatch
import Foundation

/// A private, unlinked temporary copy. The caller owns its lifetime and must recheck policy
/// before use. No path or writable descriptor is exposed; reads are bounded and positional.
public final class JobInputFileSnapshot: @unchecked Sendable {
    public static let maximumBytes: Int64 = 4 * 1_073_741_824
    public static let maximumReadBytes = 1_048_576
    private static let reserve: UInt64 = 512 * 1_048_576
    private static let copyGate = DispatchSemaphore(value: 1)
    private let descriptor: Int32
    public let byteCount: Int64
    public let input: JobInput
    let containsSingleCaptureAudioTrack: Bool
    let isolatedAudioTracks: [ScreenVideoOrigin.IsolatedAudioTrack]?
    let origin: JobInputOrigin

    private init(descriptor: Int32, byteCount: Int64, input: JobInput, origin: JobInputOrigin,
                 containsSingleCaptureAudioTrack: Bool, isolatedAudioTracks: [ScreenVideoOrigin.IsolatedAudioTrack]?) {
        self.descriptor = descriptor
        self.byteCount = byteCount
        self.input = input
        self.origin = origin
        self.containsSingleCaptureAudioTrack = containsSingleCaptureAudioTrack
        self.isolatedAudioTracks = isolatedAudioTracks
    }

    deinit {
        close(descriptor)
        Self.copyGate.signal()
    }

    public func read(offset: Int64, count: Int) throws -> Data {
        try Task.checkCancellation()
        guard offset >= 0, count >= 0, count <= Self.maximumReadBytes, offset <= byteCount,
              Int64(count) <= byteCount - offset else { throw RecordingLibraryError.invalidSnapshotRange }
        var buffer = [UInt8](repeating: 0, count: count)
        var received = 0
        while received < count {
            try Task.checkCancellation()
            let n = buffer.withUnsafeMutableBytes { raw in
                Darwin.pread(descriptor, raw.baseAddress!.advanced(by: received), count - received, offset + Int64(received))
            }
            if n < 0 && errno == EINTR { continue }
            guard n > 0 else { throw RecordingLibraryError.snapshotStorageUnavailable }
            received += n
        }
        return Data(buffer)
    }

    /// One live file-backed snapshot per process bounds this adapter's own temporary storage.
    /// Other processes and consumers still need a shared resource policy.
    static func create(source: JobInputSnapshotSource, temporaryRoot: URL,
                       availableSpace: @Sendable (Int32) -> UInt64?,
                       afterFirstRead: (@Sendable () -> Void)?) throws -> JobInputFileSnapshot {
        try Task.checkCancellation()
        guard temporaryRoot.isFileURL else { throw RecordingLibraryError.snapshotStorageUnavailable }
        guard copyGate.wait(timeout: .now()) == .success else { throw RecordingLibraryError.snapshotBusy }
        var transferred = false
        defer { if !transferred { copyGate.signal() } }
        let directory = temporaryRoot.appendingPathComponent("RecollectJobInput-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
        } catch { throw RecordingLibraryError.snapshotStorageUnavailable }
        defer { _ = rmdir(directory.path) }
        let dir = Darwin.open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard dir >= 0 else { throw RecordingLibraryError.snapshotStorageUnavailable }
        defer { close(dir) }
        var info = stat()
        guard fstat(dir, &info) == 0, info.st_uid == geteuid(), info.st_mode & 0o077 == 0,
              let available = availableSpace(dir), available >= UInt64(source.byteCount) + reserve else {
            throw RecordingLibraryError.snapshotStorageUnavailable
        }
        let output = openat(dir, "snapshot", O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard output >= 0 else { throw RecordingLibraryError.snapshotStorageUnavailable }
        defer { if !transferred { close(output) } }
        // Source bytes are never written to a named temporary file.
        guard unlinkat(dir, "snapshot", 0) == 0 else { throw RecordingLibraryError.snapshotStorageUnavailable }
        var unlinked = stat()
        guard fstat(output, &unlinked) == 0, unlinked.st_mode & S_IFMT == S_IFREG,
              unlinked.st_uid == geteuid(), unlinked.st_nlink == 0, fchmod(output, 0o600) == 0 else {
            throw RecordingLibraryError.snapshotStorageUnavailable
        }
        var buffer = [UInt8](repeating: 0, count: 256 * 1_024)
        var copied: Int64 = 0
        var nextSpaceCheck: Int64 = 4 * 1_048_576
        var sourceHash = SHA256()
        while copied < source.byteCount {
            try Task.checkCancellation()
            let wanted = min(buffer.count, Int(source.byteCount - copied))
            let n = buffer.withUnsafeMutableBytes { Darwin.pread(source.descriptor, $0.baseAddress, wanted, copied) }
            if n < 0 && errno == EINTR { continue }
            guard n > 0 else { throw RecordingLibraryError.integrityCheckFailed }
            sourceHash.update(data: Data(buffer.prefix(n)))
            if copied == 0 { afterFirstRead?() }
            var written = 0
            while written < n {
                try Task.checkCancellation()
                let amount = buffer.withUnsafeBytes { raw in
                    Darwin.write(output, raw.baseAddress!.advanced(by: written), n - written)
                }
                if amount < 0 && errno == EINTR { continue }
                guard amount > 0 else { throw RecordingLibraryError.snapshotStorageUnavailable }
                written += amount
            }
            copied += Int64(n)
            if copied >= nextSpaceCheck {
                guard let free = availableSpace(dir), free >= reserve else { throw RecordingLibraryError.snapshotStorageUnavailable }
                nextSpaceCheck = copied + 4 * 1_048_576
            }
        }
        guard Self.hex(sourceHash.finalize()) == source.sha256 else { throw RecordingLibraryError.integrityCheckFailed }
        guard let free = availableSpace(dir), free >= reserve else { throw RecordingLibraryError.snapshotStorageUnavailable }
        var copyHash = SHA256()
        var checked: Int64 = 0
        while checked < copied {
            try Task.checkCancellation()
            let wanted = min(buffer.count, Int(copied - checked))
            let n = buffer.withUnsafeMutableBytes { Darwin.pread(output, $0.baseAddress, wanted, checked) }
            if n < 0 && errno == EINTR { continue }
            guard n > 0 else { throw RecordingLibraryError.snapshotStorageUnavailable }
            copyHash.update(data: Data(buffer.prefix(n)))
            checked += Int64(n)
        }
        var outputStatus = stat()
        guard fstat(output, &outputStatus) == 0, outputStatus.st_nlink == 0, outputStatus.st_size == copied,
              Self.hex(copyHash.finalize()) == source.sha256, fchmod(output, 0o400) == 0 else {
            throw RecordingLibraryError.snapshotStorageUnavailable
        }
        try Task.checkCancellation()
        transferred = true
        return JobInputFileSnapshot(descriptor: output, byteCount: copied, input: source.input, origin: source.origin,
                                    containsSingleCaptureAudioTrack: source.containsSingleCaptureAudioTrack,
                                    isolatedAudioTracks: source.isolatedAudioTracks)
    }

    static func filesystemAvailableBytes(_ directory: Int32) -> UInt64? {
        var filesystem = statfs()
        guard fstatfs(directory, &filesystem) == 0,
              let blocks = UInt64(exactly: filesystem.f_bavail), let size = UInt64(exactly: filesystem.f_bsize) else { return nil }
        let (available, overflow) = blocks.multipliedReportingOverflow(by: size)
        return overflow ? nil : available
    }

    private static func hex(_ digest: SHA256.Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }
}

/// The descriptor belongs exclusively to a single copy task. Positional reads never mutate
/// the original's offset; the actor retains a separate descriptor for the final identity check.
final class JobInputSnapshotSource: @unchecked Sendable {
    let descriptor: Int32
    let byteCount: Int64
    let input: JobInput
    let origin: JobInputOrigin
    let containsSingleCaptureAudioTrack: Bool
    let isolatedAudioTracks: [ScreenVideoOrigin.IsolatedAudioTrack]?
    var sha256: String { input.sha256 }

    init(descriptor: Int32, byteCount: Int64, input: JobInput, origin: JobInputOrigin,
         containsSingleCaptureAudioTrack: Bool, isolatedAudioTracks: [ScreenVideoOrigin.IsolatedAudioTrack]?) {
        self.descriptor = descriptor
        self.byteCount = byteCount
        self.input = input
        self.origin = origin
        self.containsSingleCaptureAudioTrack = containsSingleCaptureAudioTrack
        self.isolatedAudioTracks = isolatedAudioTracks
    }
    deinit { close(descriptor) }
}

/// Filesystem identity at snapshot time; it is not a cryptographic or policy attestation.
struct JobInputOrigin {
    let library: stat
    let sessions: stat
    let session: stat
    let original: stat
}
