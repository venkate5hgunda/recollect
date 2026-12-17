@preconcurrency import AVFoundation
import CryptoKit
import Darwin
import Foundation
import GRDB
import UniformTypeIdentifiers

/// Session bundles are canonical. SQLite is reconciled from them whenever the library is loaded.
public actor RecordingLibrary {
    private let root: URL
    // Directory locks live as long as their descriptors. The OS releases them after a crash;
    // no expiring lease can mistake a slow but live recorder for abandoned audio.
    private var microphoneLeases: [UUID: FileDescriptor] = [:]
    private var screenVideoLeases: [UUID: FileDescriptor] = [:]
    private var finishingScreenVideos: Set<UUID> = []
    private static let chunkSize = 1_048_576
    public static let maximumJobInputSnapshotBytes = 16 * 1_048_576
    private static let maximumManifestSize = 65_536
    private static let maximumFolderEntries = 10_000
    private static let maximumFolderDepth = 32

    public init(root: URL) throws {
        guard root.isFileURL else { throw RecordingLibraryError.libraryUnavailable }
        self.root = root.standardizedFileURL
        do {
            try FileManager.default.createDirectory(
                at: self.root, withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            let directory = try Self.openDirectory(self.root)
            guard fchmod(directory.raw, 0o700) == 0 else { throw FileFailure() }
            if mkdirat(directory.raw, "Sessions", 0o700) != 0, errno != EEXIST {
                throw FileFailure()
            }
            let sessions = try Self.openDirectory("Sessions", inside: directory)
            guard fchmod(sessions.raw, 0o700) == 0 else { throw FileFailure() }
        } catch {
            throw RecordingLibraryError.libraryUnavailable
        }
    }

    public static func defaultRoot() throws -> URL {
        guard let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            throw RecordingLibraryError.libraryUnavailable
        }
        return support.appendingPathComponent("Recollect", isDirectory: true)
    }

    public func importFile(at source: URL) throws -> Recording {
        try importFile(at: source, id: UUID(), capture: nil)
    }

    /// Import regular files below a selected directory without following directory or file links.
    /// Each accepted file retains its own provenance and commit; errors do not roll back earlier files.
    public func importFolder(at source: URL) throws -> FolderImportResult {
        try importFolder(at: source, beforeOpen: nil, afterOpen: nil)
    }

    // Lets filesystem tests pause at the open boundary without relying on timing or large files.
    func importFolderForTesting(
        at source: URL, beforeOpen: (@Sendable (String) -> Void)? = nil, afterOpen: (@Sendable (String) -> Void)? = nil
    ) throws -> FolderImportResult {
        try importFolder(at: source, beforeOpen: beforeOpen, afterOpen: afterOpen)
    }

    private func importFolder(
        at source: URL, beforeOpen: (@Sendable (String) -> Void)?, afterOpen: (@Sendable (String) -> Void)?
    ) throws -> FolderImportResult {
        try Task.checkCancellation()
        guard source.isFileURL else { throw RecordingLibraryError.invalidSource }
        // A trailing slash can cause POSIX lookup to follow a final directory symlink
        // before O_NOFOLLOW is applied. Inspect and open the same slash-free path.
        var sourcePath = source.path
        while sourcePath.count > 1 && sourcePath.hasSuffix("/") { sourcePath.removeLast() }
        var before = stat()
        guard lstat(sourcePath, &before) == 0 else { throw RecordingLibraryError.sourceUnavailable }
        guard before.st_mode & S_IFMT == S_IFDIR else { throw RecordingLibraryError.invalidSource }
        let raw = Darwin.open(sourcePath, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard raw >= 0 else { throw RecordingLibraryError.sourceUnavailable }
        let directory = FileDescriptor(raw)
        let opened = try Self.status(directory, error: .sourceUnavailable)
        guard Self.sameIdentity(before, opened) else { throw RecordingLibraryError.sourceChanged }
        let library = try libraryDirectory()
        let libraryStatus = try Self.status(library, error: .libraryUnavailable)
        guard try !Self.isWithinLibrary(directory, libraryStatus: libraryStatus) else {
            throw RecordingLibraryError.librarySource
        }
        var result = FolderImportResult()
        var visited = 0
        try importFolderContents(directory, url: source, depth: 0, visited: &visited,
                                 relativePath: "", libraryStatus: libraryStatus, result: &result,
                                 beforeOpen: beforeOpen, afterOpen: afterOpen)
        return result
    }

    private func importFolderContents(
        _ directory: FileDescriptor, url: URL, depth: Int, visited: inout Int,
        relativePath: String, libraryStatus: stat, result: inout FolderImportResult,
        beforeOpen: (@Sendable (String) -> Void)?, afterOpen: (@Sendable (String) -> Void)?
    ) throws {
        try Task.checkCancellation()
        let directoryStatus = try Self.status(directory, error: .sourceUnavailable)
        if Self.sameIdentity(directoryStatus, libraryStatus) {
            result.issues.append("\(relativePath): The Recollect library cannot be imported into itself.")
            return
        }
        guard depth <= Self.maximumFolderDepth else {
            result.issues.append("\(relativePath): Folder nesting exceeds the import limit.")
            return
        }
        let remaining = Self.maximumFolderEntries - visited
        guard remaining > 0 else {
            result.issues.append("Folder import stopped at the entry limit; remaining files were not imported.")
            return
        }
        let (names, truncated) = try Self.boundedDirectoryEntries(directory, limit: remaining)
        for name in names.sorted() {
            try Task.checkCancellation()
            guard visited < Self.maximumFolderEntries else {
                result.issues.append("Folder import stopped at the entry limit; remaining files were not imported.")
                return
            }
            visited += 1
            let child = url.appendingPathComponent(name)
            let childPath = relativePath.isEmpty ? name : "\(relativePath)/\(name)"
            do {
                var metadata = stat()
                guard fstatat(directory.raw, name, &metadata, AT_SYMLINK_NOFOLLOW) == 0 else {
                    throw RecordingLibraryError.sourceUnavailable
                }
                switch metadata.st_mode & S_IFMT {
                case S_IFDIR:
                    let nested = try Self.openDirectory(name, inside: directory, error: .sourceUnavailable)
                    let opened = try Self.status(nested, error: .sourceUnavailable)
                    guard Self.sameIdentity(metadata, opened) else { throw RecordingLibraryError.sourceChanged }
                    try importFolderContents(nested, url: child, depth: depth + 1, visited: &visited,
                                             relativePath: childPath, libraryStatus: libraryStatus, result: &result,
                                             beforeOpen: beforeOpen, afterOpen: afterOpen)
                case S_IFREG:
                    // The entry must still be the file observed during enumeration; opening
                    // an attacker-replaced regular file is not equivalent provenance.
                    beforeOpen?(name)
                    try Task.checkCancellation()
                    let recording = try importFile(at: child, id: UUID(), capture: nil,
                                                   expectedSource: metadata, parent: directory, afterOpen: afterOpen)
                    result.recordings.append(recording)
                default:
                    result.issues.append("\(childPath): Symbolic links and special files are not imported.")
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                result.issues.append("\(childPath): \(error.localizedDescription)")
            }
        }
        if truncated {
            result.issues.append("Folder import stopped at the entry limit; remaining files were not imported.")
        }
    }

    private func importFile(
        at source: URL, id: UUID, capture: MicrophoneCaptureOrigin?, expectedSource: stat? = nil,
        parent: FileDescriptor? = nil, afterOpen: (@Sendable (String) -> Void)? = nil
    ) throws -> Recording {
        try Task.checkCancellation()
        guard source.isFileURL else { throw RecordingLibraryError.invalidSource }
        let input = try parent.map { try Self.openSource(source.lastPathComponent, inside: $0) } ?? Self.openSource(source)
        let before = try Self.status(input, error: .sourceUnavailable)
        if let expectedSource, !Self.unchanged(expectedSource, before) {
            throw RecordingLibraryError.sourceChanged
        }
        afterOpen?(source.lastPathComponent)
        try Task.checkCancellation()
        let directory = try libraryDirectory()
        let sessions = try Self.openDirectory("Sessions", inside: directory, error: .libraryUnavailable)
        let stageName = ".import-\(UUID().uuidString)"
        guard mkdirat(directory.raw, stageName, 0o700) == 0 else { throw RecordingLibraryError.importFailed }
        let stageURL = root.appendingPathComponent(stageName, isDirectory: true)
        // Only this invocation's staging directory is cleaned up; another importer may still be writing.
        defer { try? FileManager.default.removeItem(at: stageURL) }

        do {
            let stage = try Self.openDirectory(stageName, inside: directory)
            let filename = Self.storedFilename(for: source)
            let output = try Self.createFile(filename, inside: stage)
            var hasher = SHA256()
            var total: Int64 = 0
            var buffer = [UInt8](repeating: 0, count: Self.chunkSize)
            while true {
                try Task.checkCancellation()
                let count = try Self.read(input, into: &buffer, error: .sourceUnavailable)
                if count == 0 { break }
                let bytes = Data(buffer.prefix(count))
                try Self.write(bytes, to: output)
                // Hash only bytes whose writes completed, including any partial-write retries.
                hasher.update(data: bytes)
                total += Int64(count)
                guard total <= before.st_size else { throw RecordingLibraryError.sourceChanged }
            }
            let after = try Self.status(input, error: .sourceUnavailable)
            var current = stat()
            let currentStatus = parent.map { fstatat($0.raw, source.lastPathComponent, &current, AT_SYMLINK_NOFOLLOW) }
                ?? lstat(source.path, &current)
            guard currentStatus == 0,
                  Self.unchanged(before, after), Self.unchanged(after, current), total == before.st_size else {
                throw RecordingLibraryError.sourceChanged
            }
            guard fsync(output.raw) == 0 else { throw FileFailure() }
            let title = source.deletingPathExtension().lastPathComponent
            let recording = Recording(
                id: id, title: capture.map { "Microphone · \($0.sessionID.uuidString.prefix(8)) · segment \($0.segmentIndex + 1)" }
                    ?? (title.isEmpty ? source.lastPathComponent : title),
                importedAt: Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970)),
                originalFilename: source.lastPathComponent, storedFilename: filename, byteCount: total,
                sha256: Self.hex(hasher.finalize()),
                contentType: UTType(filenameExtension: source.pathExtension)?.identifier,
                capture: capture, packageRestore: nil
            )
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
            let manifest = try Self.createFile("manifest.json", inside: stage)
            try Self.write(try encoder.encode(Manifest(schemaVersion: capture == nil ? 1 : 2, recording: recording)), to: manifest)
            guard fsync(manifest.raw) == 0, fsync(stage.raw) == 0 else { throw FileFailure() }
            try Task.checkCancellation()
            if capture != nil { try requireUnfencedSource(id) }
            // One same-volume rename publishes metadata and bytes together, without replacing a session.
            guard renameatx_np(directory.raw, stageName, sessions.raw, id.uuidString, UInt32(RENAME_EXCL)) == 0 else {
                throw FileFailure()
            }
            // Sync both parents of the cross-directory rename. Publication has already happened:
            // a failed barrier must not tell the caller that this is an ordinary failed import.
            guard fsync(sessions.raw) == 0, fsync(directory.raw) == 0 else {
                throw RecordingLibraryError.commitDurabilityUncertain(id)
            }
            // The catalog is updated on load, so a catalog failure cannot turn a committed import into a retry.
            return recording
        } catch let error as RecordingLibraryError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw RecordingLibraryError.importFailed
        }
    }

    private func jobSourceFences(for assetIDs: Set<UUID>? = nil) throws -> [JobInput] {
        do {
            return try JobStore.readSourceDeletionFences(at: root.appendingPathComponent("Jobs", isDirectory: true), for: assetIDs)
        } catch is CancellationError { throw CancellationError() }
        catch { throw RecordingLibraryError.sourceDeletionStateUnavailable }
    }

    private func requireUnfencedSource(_ id: UUID) throws {
        guard try jobSourceFences(for: [id]).isEmpty else { throw RecordingLibraryError.recordingNotFound }
    }

    private func hasPendingCaptureBundle(_ id: UUID, in directory: FileDescriptor) throws -> Bool {
        for folder in ["PendingCaptures", Self.pendingScreenDirectory] {
            guard let pending = try Self.deletionDirectory(folder, inside: directory) else { continue }
            var entry = stat()
            if fstatat(pending.raw, id.uuidString, &entry, AT_SYMLINK_NOFOLLOW) == 0 { return true }
            guard errno == ENOENT else { throw RecordingLibraryError.sourceDeletionBlocked }
        }
        return false
    }

    private func requireNoPendingCaptureBundle(_ id: UUID, in directory: FileDescriptor) throws {
        guard try !hasPendingCaptureBundle(id, in: directory) else { throw RecordingLibraryError.sourceDeletionPendingCapture }
    }

    private static let deletionMarkerName = "deleted-source.json"

    private struct DeletedSource: Codable {
        let schemaVersion: Int
        let source: JobInput
    }

    /// The caller must obtain explicit confirmation for permanent local source deletion.
    public func deleteLocalSource(_ source: JobInput) async throws {
        try await requestLocalSourceDeletion(source)
    }

    /// Resume cleanup only after an exact, previously committed deletion fence.
    public func resumeLocalSourceDeletion(_ source: JobInput) async throws {
        try await purgeFencedLocalSource(source)
    }

    /// Start or resume the local part of an explicitly confirmed source deletion. A new
    /// manual request verifies the exact original and checks exclusive job associations
    /// before publishing a permanent fence. The caller owns confirmation and replica handling.
    func requestLocalSourceDeletion(_ source: JobInput, afterFence: (@Sendable () throws -> Void)? = nil) async throws {
        let jobs = try JobStore(root: root.appendingPathComponent("Jobs", isDirectory: true))
        let existing = try await jobs.sourceDeletionFences(for: [source.assetID])
        if existing.isEmpty {
            try await fenceVerifiedSource(source, jobs: jobs)
        } else if existing != [source] {
            throw RecordingLibraryError.sourceDeletionBlocked
        }
        try afterFence?()
        try await purgeFencedLocalSource(source)
    }

    private func fenceVerifiedSource(_ source: JobInput, jobs: JobStore) async throws {
        let directory = try libraryDirectory()
        let sessions = try Self.openDirectory("Sessions", inside: directory)
        let canonical = try Self.openDirectory(source.assetID.uuidString, inside: sessions, error: .recordingNotFound)
        guard flock(canonical.raw, LOCK_EX | LOCK_NB) == 0 else { throw RecordingLibraryError.sourceDeletionBlocked }
        defer { flock(canonical.raw, LOCK_UN) }
        guard try sessionDirectoriesMatch(directory: directory, sessions: sessions, session: canonical,
                                          id: source.assetID) else { throw RecordingLibraryError.sourceDeletionBlocked }
        try requireNoPendingCaptureBundle(source.assetID, in: directory)
        _ = try Self.deletionMembers(in: canonical, source: source, allowMissingOriginal: false)
        // Holding the session lock prevents a co-operating export or edit from publishing
        // during the fence transaction. The database checks associations within that transaction.
        do { _ = try await jobs.beginSourceDeletionFence(source, requireExclusiveAssociations: true) }
        catch JobStoreError.invalidQuery { throw RecordingLibraryError.sourceDeletionNeedsReview }
    }

    /// Resume an explicitly authorized local deletion. Publish the tombstone before
    /// potentially slow or blocked artifact cleanup, retaining the quarantined original
    /// until all associated job artifacts have been reconciled.
    func purgeFencedLocalSource(_ source: JobInput, afterQuarantine: (@Sendable () throws -> Void)? = nil) async throws {
        let jobs = try JobStore(root: root.appendingPathComponent("Jobs", isDirectory: true))
        guard try await jobs.sourceDeletionFences(for: [source.assetID]) == [source] else {
            throw JobStoreError.invalidQuery
        }
        try quarantineSourceBundle(source)
        try afterQuarantine?()
        let remaining = try await jobs.purgeFencedSourceJobArtifacts(source)
        guard remaining.isComplete, remaining.outputIntentsComplete,
              remaining.committedOutputs == 0, remaining.outputIntents == 0,
              remaining.correctionRevisions == 0, remaining.speechApprovals == 0 else {
            throw RecordingLibraryError.sourceDeletionBlocked
        }
        try purgeQuarantinedSourceBundle(source)
        _ = try load()
    }

    private func quarantineSourceBundle(_ source: JobInput) throws {
        let directory = try libraryDirectory()
        let sessions = try Self.openDirectory("Sessions", inside: directory)
        let name = source.assetID.uuidString
        let quarantine = ".source-delete-\(name)"
        let canonical = try Self.openDirectory(name, inside: sessions)
        guard flock(canonical.raw, LOCK_EX | LOCK_NB) == 0 else {
            throw RecordingLibraryError.sourceDeletionBlocked
        }
        defer { flock(canonical.raw, LOCK_UN) }
        guard try sessionDirectoriesMatch(directory: directory, sessions: sessions, session: canonical,
                                          id: source.assetID, allowDeletion: true) else { throw RecordingLibraryError.sourceDeletionBlocked }
        try requireNoPendingCaptureBundle(source.assetID, in: directory)
        if let marker = try Self.deletedSource(in: canonical, name: name) {
            guard marker == source, fsync(sessions.raw) == 0 else { throw RecordingLibraryError.sourceDeletionBlocked }
            return
        }
        _ = try Self.deletionMembers(in: canonical, source: source, allowMissingOriginal: false)
        let marker = try Self.makeDeletionMarker(source, quarantine: quarantine, sessions: sessions)
        guard flock(marker.raw, LOCK_EX | LOCK_NB) == 0 else { throw RecordingLibraryError.sourceDeletionBlocked }
        defer { flock(marker.raw, LOCK_UN) }
        guard try sessionDirectoriesMatch(directory: directory, sessions: sessions, session: canonical,
                                          id: source.assetID, allowDeletion: true) else { throw RecordingLibraryError.sourceDeletionBlocked }
        try Self.requireScreenDirectory(named: quarantine, in: sessions, matches: marker)
        // The UUID remains occupied throughout publication. Import, restore and capture
        // commits all use exclusive renames into this namespace.
        guard renameatx_np(sessions.raw, name, sessions.raw, quarantine, UInt32(RENAME_SWAP)) == 0,
              fsync(sessions.raw) == 0 else { throw RecordingLibraryError.sourceDeletionBlocked }
    }

    private func purgeQuarantinedSourceBundle(_ source: JobInput) throws {
        let directory = try libraryDirectory()
        let sessions = try Self.openDirectory("Sessions", inside: directory)
        let name = source.assetID.uuidString
        let quarantine = ".source-delete-\(name)"
        let canonical = try Self.openDirectory(name, inside: sessions)
        guard flock(canonical.raw, LOCK_EX | LOCK_NB) == 0 else { throw RecordingLibraryError.sourceDeletionBlocked }
        defer { flock(canonical.raw, LOCK_UN) }
        guard try sessionDirectoriesMatch(directory: directory, sessions: sessions, session: canonical,
                                          id: source.assetID, allowDeletion: true),
              try Self.deletedSource(in: canonical, name: name) == source else {
            throw RecordingLibraryError.sourceDeletionBlocked
        }
        try requireNoPendingCaptureBundle(source.assetID, in: directory)
        if let detached = try Self.deletionDirectory(quarantine, inside: sessions) {
            guard flock(detached.raw, LOCK_EX | LOCK_NB) == 0 else { throw RecordingLibraryError.sourceDeletionBlocked }
            defer { flock(detached.raw, LOCK_UN) }
            let members = try Self.deletionMembers(in: detached, source: source, allowMissingOriginal: true)
            // A previous swap may have been interrupted before its directory sync.
            guard fsync(sessions.raw) == 0 else { throw RecordingLibraryError.sourceDeletionBlocked }
            try Self.removeQuarantinedBundle(detached, members: members, name: quarantine, sessions: sessions)
        }
        guard fsync(sessions.raw) == 0 else { throw RecordingLibraryError.sourceDeletionBlocked }
    }

    private static func deletionDirectory(_ name: String, inside sessions: FileDescriptor) throws -> FileDescriptor? {
        var entry = stat()
        if fstatat(sessions.raw, name, &entry, AT_SYMLINK_NOFOLLOW) != 0 {
            guard errno == ENOENT else { throw RecordingLibraryError.sourceDeletionBlocked }
            return nil
        }
        let opened = try openDirectory(name, inside: sessions)
        try requireScreenDirectory(named: name, in: sessions, matches: opened)
        return opened
    }

    private static func deletedSource(in session: FileDescriptor, name: String) throws -> JobInput? {
        var entry = stat()
        if fstatat(session.raw, deletionMarkerName, &entry, AT_SYMLINK_NOFOLLOW) != 0 {
            guard errno == ENOENT else { throw RecordingLibraryError.invalidManifest }
            return nil
        }
        let data = try readPackageFile(deletionMarkerName, inside: session, limit: 1024)
        guard let marker = try? JSONDecoder().decode(DeletedSource.self, from: data),
              marker.schemaVersion == 1, marker.source.assetID.uuidString == name,
              marker.source.sha256.utf8.count == 64,
              marker.source.sha256.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              entry.st_nlink == 1, try deletionNames(in: session) == [deletionMarkerName] else {
            throw RecordingLibraryError.invalidManifest
        }
        return marker.source
    }

    private static func deletionNames(in session: FileDescriptor) throws -> Set<String> {
        // Reopen the directory to avoid reusing a descriptor's previous enumeration offset.
        let reader = try openDirectory(".", inside: session)
        let (names, truncated) = try boundedDirectoryEntries(reader, limit: 4)
        guard !truncated else { throw RecordingLibraryError.sourceDeletionBlocked }
        return Set(names)
    }

    private static func makeDeletionMarker(_ source: JobInput, quarantine: String,
                                           sessions: FileDescriptor) throws -> FileDescriptor {
        if let staged = try deletionDirectory(quarantine, inside: sessions) {
            guard try deletedSource(in: staged, name: source.assetID.uuidString) == source else {
                throw RecordingLibraryError.sourceDeletionBlocked
            }
            return staged
        }
        let stage = ".deletion-marker-\(UUID())"
        guard mkdirat(sessions.raw, stage, 0o700) == 0 else { throw RecordingLibraryError.sourceDeletionBlocked }
        let staged = try openDirectory(stage, inside: sessions)
        defer {
            // After successful publication, stage no longer names this directory.
            if (try? requireScreenDirectory(named: stage, in: sessions, matches: staged)) != nil {
                _ = unlinkat(staged.raw, deletionMarkerName, 0)
                _ = unlinkat(sessions.raw, stage, AT_REMOVEDIR)
            }
        }
        let file = try createFile(deletionMarkerName, inside: staged)
        try write(try JSONEncoder().encode(DeletedSource(schemaVersion: 1, source: source)), to: file)
        guard fsync(file.raw) == 0, fsync(staged.raw) == 0,
              renameatx_np(sessions.raw, stage, sessions.raw, quarantine, UInt32(RENAME_EXCL)) == 0,
              fsync(sessions.raw) == 0 else { throw RecordingLibraryError.sourceDeletionBlocked }
        return staged
    }

    private static func deletionMembers(in session: FileDescriptor, source: JobInput,
                                        allowMissingOriginal: Bool) throws -> [(String, stat)] {
        let names = try deletionNames(in: session)
        if names.isEmpty, allowMissingOriginal { return [] }
        let recording = try readManifest(in: session, sessionName: source.assetID.uuidString)
        var allowed = Set(["manifest.json", "note.json", recording.storedFilename])
        if recording.screenVideo != nil { allowed.insert("capture.json") }
        guard recording.sha256 == source.sha256, names.isSubset(of: allowed),
              allowMissingOriginal || names.contains(recording.storedFilename) else {
            throw RecordingLibraryError.sourceDeletionBlocked
        }
        var members: [(String, stat)] = []
        // Keep the manifest until every other member has been durably removed, for recovery.
        for name in names.sorted().filter({ $0 != "manifest.json" }) + ["manifest.json"] {
            var entry = stat()
            guard fstatat(session.raw, name, &entry, AT_SYMLINK_NOFOLLOW) == 0,
                  entry.st_mode & S_IFMT == S_IFREG, entry.st_nlink == 1 else {
                throw RecordingLibraryError.sourceDeletionBlocked
            }
            if name == recording.storedFilename {
                let verified: stat
                do { verified = try verifyPackagedOriginal(recording, inside: session) }
                catch is CancellationError { throw CancellationError() }
                catch { throw RecordingLibraryError.integrityCheckFailed }
                guard unchanged(entry, verified), verified.st_nlink == 1 else {
                    throw RecordingLibraryError.sourceDeletionBlocked
                }
            }
            members.append((name, entry))
        }
        return members
    }

    private static func removeQuarantinedBundle(_ session: FileDescriptor, members: [(String, stat)],
                                                name: String, sessions: FileDescriptor) throws {
        for (member, expected) in members {
            try Task.checkCancellation()
            try requireScreenDirectory(named: name, in: sessions, matches: session)
            var current = stat()
            guard fstatat(session.raw, member, &current, AT_SYMLINK_NOFOLLOW) == 0,
                  unchanged(expected, current), current.st_nlink == 1,
                  unlinkat(session.raw, member, 0) == 0, fsync(session.raw) == 0 else {
                throw RecordingLibraryError.sourceDeletionBlocked
            }
        }
        try requireScreenDirectory(named: name, in: sessions, matches: session)
        guard unlinkat(sessions.raw, name, AT_REMOVEDIR) == 0 else { throw RecordingLibraryError.sourceDeletionBlocked }
    }

    public func load() throws -> LibrarySnapshot {
        try Task.checkCancellation()
        let directory = try libraryDirectory()
        let sessions = try Self.openDirectory("Sessions", inside: directory, error: .libraryUnavailable)
        let names = try Self.directoryEntries(sessions)
        var recordings: [Recording] = []
        var issues: [LibraryIssue] = []
        var deletedSourceIDs: Set<UUID> = []
        var pendingSourceDeletions: [JobInput] = []
        var markerSources: [UUID: JobInput] = [:]
        let sessionNames = Set(names)
        for name in names.sorted() where !name.hasPrefix(".") {
            try Task.checkCancellation()
            do {
                let session = try Self.openDirectory(name, inside: sessions, error: .invalidManifest)
                if let marker = try Self.deletedSource(in: session, name: name) {
                    deletedSourceIDs.insert(marker.assetID)
                    markerSources[marker.assetID] = marker
                    if sessionNames.contains(".source-delete-\(marker.assetID.uuidString)") ||
                        ((try? hasPendingCaptureBundle(marker.assetID, in: directory)) != false) {
                        pendingSourceDeletions.append(marker)
                        issues.append(LibraryIssue(id: name, message: LibraryIssue.pendingSourceDeletionMessage))
                    }
                    continue
                }
                let recording = try Self.readManifest(in: session, sessionName: name)
                if let staged = try Self.deletionDirectory(".source-delete-\(name)", inside: sessions) {
                    guard try Self.deletedSource(in: staged, name: name) == JobInput(assetID: recording.id, sha256: recording.sha256) else {
                        throw RecordingLibraryError.sourceDeletionBlocked
                    }
                    deletedSourceIDs.insert(recording.id)
                    pendingSourceDeletions.append(JobInput(assetID: recording.id, sha256: recording.sha256))
                    issues.append(LibraryIssue(id: name, message: LibraryIssue.pendingSourceDeletionMessage))
                    continue
                }
                // Load applies the database fences together just before rebuilding the catalog.
                guard try sessionDirectoriesMatch(directory: directory, sessions: sessions, session: session,
                                                  id: recording.id, checkJobFence: false) else { continue }
                recordings.append(recording)
                do {
                    let original = try Self.openOriginal(recording, inside: session)
                    guard try Self.status(original, error: .originalUnavailable).st_size == recording.byteCount else {
                        throw RecordingLibraryError.integrityCheckFailed
                    }
                } catch let error as RecordingLibraryError {
                    issues.append(LibraryIssue(id: name, message: error.localizedDescription))
                }
            } catch let error as RecordingLibraryError {
                issues.append(LibraryIssue(id: name, message: error.localizedDescription))
            }
        }
        var pendingIDs: [UUID] = []
        do {
            let pending = try pendingMicrophoneSegments()
            pendingIDs = pending.ids
            issues.append(contentsOf: pending.issues)
        } catch {
            issues.append(LibraryIssue(id: "PendingCaptures", message: "Pending microphone captures could not be opened. Saved recordings are available; pending files have been preserved."))
        }
        var pendingScreenVideos: [UUID] = []
        do {
            let pending = try pendingScreenVideoSegments()
            pendingScreenVideos = pending.ids
            issues.append(contentsOf: pending.issues)
        } catch {
            issues.append(LibraryIssue(id: "PendingScreenVideos", message: "Pending screen videos could not be opened. Their files remain in the library."))
        }
        // A job-only fence may survive interruption before the filesystem marker is published.
        // Include even fences whose source directory is missing, so recovery stays discoverable.
        let fences = try jobSourceFences()
        var pendingByID = Dictionary(uniqueKeysWithValues: pendingSourceDeletions.map { ($0.assetID, $0) })
        for fence in fences {
            deletedSourceIDs.insert(fence.assetID)
            if markerSources[fence.assetID] == fence, pendingByID[fence.assetID] == nil { continue }
            if pendingByID[fence.assetID] == nil {
                issues.append(LibraryIssue(id: fence.assetID.uuidString, message: LibraryIssue.pendingSourceDeletionMessage))
            }
            pendingByID[fence.assetID] = fence
        }
        pendingSourceDeletions = pendingByID.values.sorted { $0.assetID.uuidString < $1.assetID.uuidString }
        recordings.removeAll { deletedSourceIDs.contains($0.id) }
        pendingIDs.removeAll { deletedSourceIDs.contains($0) }
        pendingScreenVideos.removeAll { deletedSourceIDs.contains($0) }
        let sorted = try reconcileCatalog(recordings, directory: directory)
        return LibrarySnapshot(recordings: sorted, issues: issues, pendingCaptures: pendingIDs, pendingScreenVideos: pendingScreenVideos,
                               deletedSourceIDs: deletedSourceIDs, pendingSourceDeletions: pendingSourceDeletions)
    }

    /// Notes are independent user-authored content, stored beside the canonical session.
    /// Revisions detect concurrent cooperative edits.
    public func note(for id: UUID) throws -> RecordingNote? {
        let (directory, sessions, session) = try noteDirectories(id)
        guard flock(session.raw, LOCK_SH | LOCK_NB) == 0 else { throw RecordingNotesError.busy }
        defer { flock(session.raw, LOCK_UN) }
        guard try sessionDirectoriesMatch(directory: directory, sessions: sessions, session: session, id: id) else {
            throw RecordingNotesError.unavailable
        }
        return try Self.readNote(in: session, id: id)
    }

    /// Find matches in canonical saved notes without storing an extra copy of the text.
    /// The caller supplies candidate IDs in the order it wants them examined.
    public func searchSavedNotes(_ query: String, in candidates: [UUID]) async throws -> SavedNoteMatches {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard term.utf8.count <= SavedNoteMatches.maximumQueryBytes else { throw RecordingNotesError.searchTooLong }
        guard !term.isEmpty else { return SavedNoteMatches(recordingIDs: [], unreadableCount: 0, limited: false) }
        var found: Set<UUID> = []
        var unreadable = 0
        for (index, id) in candidates.prefix(SavedNoteMatches.maximumCandidates).enumerated() {
            if index.isMultiple(of: 16) { await Task.yield() }
            try Task.checkCancellation()
            do {
                if let saved = try note(for: id), saved.text.localizedCaseInsensitiveContains(term) {
                    found.insert(id)
                }
            } catch {
                unreadable += 1
            }
        }
        try Task.checkCancellation()
        return SavedNoteMatches(recordingIDs: found, unreadableCount: unreadable, limited: candidates.count > SavedNoteMatches.maximumCandidates)
    }

    public func saveNote(for id: UUID, text: String, expectedRevision: UUID?) throws -> RecordingNote {
        guard text.utf8.count <= RecordingNote.maximumTextBytes else { throw RecordingNotesError.tooLarge }
        try Task.checkCancellation()
        let (directory, sessions, session) = try noteDirectories(id)
        guard flock(session.raw, LOCK_EX | LOCK_NB) == 0 else { throw RecordingNotesError.busy }
        defer { flock(session.raw, LOCK_UN) }
        let existing = try Self.readNote(in: session, id: id)
        guard existing?.revision == expectedRevision else { throw RecordingNotesError.conflict }
        let note = RecordingNote(recordingID: id, revision: UUID(), text: text)
        let bytes: Data
        do { bytes = try JSONEncoder().encode(NoteFile(schemaVersion: 1, note: note)) }
        catch { throw RecordingNotesError.unavailable }
        let temporary = ".note-\(UUID().uuidString)"
        var ownsTemporary = false
        defer { if ownsTemporary { _ = unlinkat(session.raw, temporary, 0) } }
        do {
            let output = try Self.createFile(temporary, inside: session)
            ownsTemporary = true
            try Self.write(bytes, to: output)
            guard fsync(output.raw) == 0 else { throw RecordingNotesError.unavailable }
            let reread = try Self.readNoteFile(temporary, in: session, id: id)
            guard reread == note else { throw RecordingNotesError.unavailable }
            try Task.checkCancellation()
            guard try sessionDirectoriesMatch(directory: directory, sessions: sessions, session: session, id: id) else {
                throw RecordingNotesError.unavailable
            }
            guard renameat(session.raw, temporary, session.raw, "note.json") == 0 else { throw RecordingNotesError.unavailable }
            guard fsync(session.raw) == 0,
                  (try? sessionDirectoriesMatch(directory: directory, sessions: sessions, session: session, id: id)) == true else {
                throw RecordingNotesError.saveUncertain
            }
            return note
        } catch let error as RecordingNotesError { throw error }
        catch is CancellationError { throw CancellationError() }
        catch { throw RecordingNotesError.unavailable }
    }

    /// Compare with the last loaded revision under the session lock before publishing labels.
    public func saveOrganization(for id: UUID, project: String, tags: [String], expectedRevision: UUID?) throws -> Recording {
        let organization = try RecordingOrganization(project: project, tags: tags)
        try Task.checkCancellation()
        do {
            let directory = try libraryDirectory()
            let sessions = try Self.openDirectory("Sessions", inside: directory)
            let session = try Self.openDirectory(id.uuidString, inside: sessions)
            guard flock(session.raw, LOCK_EX | LOCK_NB) == 0 else { throw RecordingOrganizationError.busy }
            defer { flock(session.raw, LOCK_UN) }
            var recording = try Self.readManifest(in: session, sessionName: id.uuidString)
            guard recording.organization?.revision == expectedRevision else { throw RecordingOrganizationError.conflict }
            recording.organization = organization
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
            let bytes = try encoder.encode(Manifest(schemaVersion: Self.manifestVersion(for: recording), recording: recording))
            guard bytes.count <= Self.maximumManifestSize else { throw RecordingOrganizationError.unavailable }
            let temporary = ".manifest-\(UUID().uuidString)"
            let output = try Self.createFile(temporary, inside: session)
            defer { _ = unlinkat(session.raw, temporary, 0) }
            try Self.write(bytes, to: output)
            guard fsync(output.raw) == 0 else { throw RecordingOrganizationError.unavailable }
            try Self.verifySmallExportFile(temporary, inside: session, expected: bytes)
            try Task.checkCancellation()
            guard try sessionDirectoriesMatch(directory: directory, sessions: sessions, session: session, id: id),
                  renameat(session.raw, temporary, session.raw, "manifest.json") == 0 else {
                throw RecordingOrganizationError.unavailable
            }
            guard fsync(session.raw) == 0,
                  (try? sessionDirectoriesMatch(directory: directory, sessions: sessions, session: session, id: id)) == true else {
                throw RecordingOrganizationError.saveUncertain
            }
            return recording
        } catch let error as RecordingOrganizationError { throw error }
        catch is CancellationError { throw CancellationError() }
        catch { throw RecordingOrganizationError.unavailable }
    }

    private struct NoteFile: Codable {
        let schemaVersion: Int
        let note: RecordingNote
    }

    private func noteDirectories(_ id: UUID) throws -> (FileDescriptor, FileDescriptor, FileDescriptor) {
        do {
            let directory = try libraryDirectory()
            let sessions = try Self.openDirectory("Sessions", inside: directory)
            let session = try Self.openDirectory(id.uuidString, inside: sessions)
            _ = try Self.readManifest(in: session, sessionName: id.uuidString)
            guard try sessionDirectoriesMatch(directory: directory, sessions: sessions, session: session, id: id) else {
                throw RecordingNotesError.unavailable
            }
            return (directory, sessions, session)
        } catch { throw RecordingNotesError.unavailable }
    }

    private func sessionDirectoriesMatch(directory: FileDescriptor, sessions: FileDescriptor,
                                      session: FileDescriptor, id: UUID, allowDeletion: Bool = false,
                                      checkJobFence: Bool = true) throws -> Bool {
        if !allowDeletion {
            var deletionEntry = stat()
            guard fstatat(sessions.raw, ".source-delete-\(id.uuidString)", &deletionEntry, AT_SYMLINK_NOFOLLOW) != 0,
                  errno == ENOENT else { return false }
            if checkJobFence, try !jobSourceFences(for: [id]).isEmpty { return false }
        }
        var rootPath = stat(), sessionsPath = stat(), sessionPath = stat()
        return try lstat(root.path, &rootPath) == 0 &&
            fstatat(directory.raw, "Sessions", &sessionsPath, AT_SYMLINK_NOFOLLOW) == 0 &&
            fstatat(sessions.raw, id.uuidString, &sessionPath, AT_SYMLINK_NOFOLLOW) == 0 &&
            Self.sameIdentity(rootPath, Self.status(directory, error: .libraryUnavailable)) &&
            Self.sameIdentity(sessionsPath, Self.status(sessions, error: .libraryUnavailable)) &&
            Self.sameIdentity(sessionPath, Self.status(session, error: .libraryUnavailable))
    }

    private static func readNote(in session: FileDescriptor, id: UUID) throws -> RecordingNote? {
        var metadata = stat()
        if fstatat(session.raw, "note.json", &metadata, AT_SYMLINK_NOFOLLOW) != 0 {
            if errno == ENOENT { return nil }
            throw RecordingNotesError.unavailable
        }
        return try readNoteFile("note.json", in: session, id: id)
    }

    private static func readNoteFile(_ name: String, in session: FileDescriptor, id: UUID) throws -> RecordingNote {
        let raw = openat(session.raw, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard raw >= 0 else { throw RecordingNotesError.invalidNote }
        let file = FileDescriptor(raw)
        do {
            let before = try status(file, error: .libraryUnavailable)
            guard before.st_mode & S_IFMT == S_IFREG, before.st_nlink == 1,
                  before.st_size > 0, before.st_size <= 524_288 else { throw RecordingNotesError.invalidNote }
            var bytes = Data(), buffer = [UInt8](repeating: 0, count: 4096)
            while true {
                let count = try read(file, into: &buffer, error: .libraryUnavailable)
                if count == 0 { break }
                guard bytes.count + count <= 524_288 else { throw RecordingNotesError.invalidNote }
                bytes.append(contentsOf: buffer.prefix(count))
            }
            let after = try status(file, error: .libraryUnavailable)
            var current = stat()
            guard fstatat(session.raw, name, &current, AT_SYMLINK_NOFOLLOW) == 0,
                  unchanged(before, after), unchanged(after, current) else { throw RecordingNotesError.invalidNote }
            let decoded = try JSONDecoder().decode(NoteFile.self, from: bytes)
            guard decoded.schemaVersion == 1, decoded.note.recordingID == id,
                  decoded.note.text.utf8.count <= RecordingNote.maximumTextBytes else { throw RecordingNotesError.invalidNote }
            return decoded.note
        } catch let error as RecordingNotesError { throw error }
        catch { throw RecordingNotesError.invalidNote }
    }

    /// Checks the original's complete bytes before handing its location to a reader. When an
    /// expected digest is supplied, a replaced manifest cannot select a different source.
    /// The URL is a point-in-time verification, not a lock against later external changes.
    public func verifiedOriginalURL(for id: UUID, expectedSHA256: String? = nil) throws -> URL {
        try Task.checkCancellation()
        let directory = try libraryDirectory()
        let sessions = try Self.openDirectory("Sessions", inside: directory, error: .libraryUnavailable)
        let session = try Self.openDirectory(id.uuidString, inside: sessions, error: .recordingNotFound)
        let recording = try Self.readManifest(in: session, sessionName: id.uuidString)
        guard expectedSHA256 == nil || recording.sha256 == expectedSHA256 else {
            throw RecordingLibraryError.integrityCheckFailed
        }
        try requireUnfencedSource(id)
        let original = try Self.openOriginal(recording, inside: session)
        let before = try Self.status(original, error: .originalUnavailable)
        var hasher = SHA256()
        var total: Int64 = 0
        var buffer = [UInt8](repeating: 0, count: Self.chunkSize)
        while true {
            try Task.checkCancellation()
            let count = try Self.read(original, into: &buffer, error: .originalUnavailable)
            if count == 0 { break }
            total += Int64(count)
            guard total <= recording.byteCount else { throw RecordingLibraryError.integrityCheckFailed }
            hasher.update(data: Data(buffer.prefix(count)))
        }
        let after = try Self.status(original, error: .originalUnavailable)
        var current = stat()
        guard fstatat(session.raw, recording.storedFilename, &current, AT_SYMLINK_NOFOLLOW) == 0,
              Self.unchanged(before, after), Self.unchanged(after, current),
              total == recording.byteCount, Self.hex(hasher.finalize()) == recording.sha256,
              try sessionDirectoriesMatch(directory: directory, sessions: sessions, session: session, id: id) else {
            throw RecordingLibraryError.integrityCheckFailed
        }
        return root.appendingPathComponent("Sessions", isDirectory: true)
            .appendingPathComponent(id.uuidString, isDirectory: true)
            .appendingPathComponent(recording.storedFilename)
    }

    /// Return bounded bytes matching the exact job input, rather than a path that may change
    /// after verification. This does not authorize the caller or validate the media format.
    /// Callers must bound concurrent snapshots and recheck policy before every use.
    public func verifiedJobInput(_ input: JobInput, maximumBytes: Int = RecordingLibrary.maximumJobInputSnapshotBytes) throws -> Data {
        try verifiedJobInput(input, maximumBytes: maximumBytes, afterFirstRead: nil)
    }

    func verifiedJobInputForTesting(_ input: JobInput, maximumBytes: Int = RecordingLibrary.maximumJobInputSnapshotBytes,
                                    afterFirstRead: @escaping @Sendable () -> Void) throws -> Data {
        try verifiedJobInput(input, maximumBytes: maximumBytes, afterFirstRead: afterFirstRead)
    }

    private func verifiedJobInput(_ input: JobInput, maximumBytes: Int,
                                  afterFirstRead: (@Sendable () -> Void)?) throws -> Data {
        guard (1...Self.maximumJobInputSnapshotBytes).contains(maximumBytes) else {
            throw RecordingLibraryError.invalidSnapshotLimit
        }
        try Task.checkCancellation()
        let directory = try libraryDirectory()
        let sessions = try Self.openDirectory("Sessions", inside: directory, error: .libraryUnavailable)
        let session = try Self.openDirectory(input.assetID.uuidString, inside: sessions, error: .recordingNotFound)
        let recording = try Self.readManifest(in: session, sessionName: input.assetID.uuidString)
        guard input.sha256 == recording.sha256 else { throw RecordingLibraryError.integrityCheckFailed }
        guard recording.byteCount <= Int64(maximumBytes) else { throw RecordingLibraryError.snapshotTooLarge }
        try requireUnfencedSource(input.assetID)
        let original = try Self.openOriginal(recording, inside: session)
        let before = try Self.status(original, error: .originalUnavailable)
        guard before.st_size == recording.byteCount else { throw RecordingLibraryError.integrityCheckFailed }
        var bytes = Data()
        bytes.reserveCapacity(Int(recording.byteCount))
        var hash = SHA256()
        var buffer = [UInt8](repeating: 0, count: min(Self.chunkSize, maximumBytes))
        var firstRead = true
        while true {
            try Task.checkCancellation()
            let count = try Self.read(original, into: &buffer, error: .originalUnavailable)
            if count == 0 { break }
            guard count <= maximumBytes - bytes.count, Int64(count) <= recording.byteCount - Int64(bytes.count) else {
                throw RecordingLibraryError.integrityCheckFailed
            }
            let chunk = Data(buffer.prefix(count))
            bytes.append(chunk)
            hash.update(data: chunk)
            if firstRead { firstRead = false; afterFirstRead?() }
        }
        try Task.checkCancellation()
        let after = try Self.status(original, error: .originalUnavailable)
        var current = stat()
        guard fstatat(session.raw, recording.storedFilename, &current, AT_SYMLINK_NOFOLLOW) == 0,
              Self.unchanged(before, after), Self.unchanged(after, current),
              Int64(bytes.count) == recording.byteCount, Self.hex(hash.finalize()) == input.sha256,
              try sessionDirectoriesMatch(directory: directory, sessions: sessions, session: session, id: input.assetID) else {
            throw RecordingLibraryError.integrityCheckFailed
        }
        return bytes
    }

    /// Create a bounded-memory copy for a large job input. The caller must retain the result,
    /// recheck current policy before use, and release it promptly. This is not media validation.
    public func verifiedFileJobInput(_ input: JobInput) async throws -> JobInputFileSnapshot {
        try await verifiedFileJobInput(input, temporaryRoot: FileManager.default.temporaryDirectory,
                                       availableSpace: JobInputFileSnapshot.filesystemAvailableBytes, afterFirstRead: nil)
    }

    func verifiedFileJobInputForTesting(_ input: JobInput, temporaryRoot: URL,
                                        availableSpace: @escaping @Sendable (Int32) -> UInt64?,
                                        afterFirstRead: (@Sendable () -> Void)? = nil) async throws -> JobInputFileSnapshot {
        try await verifiedFileJobInput(input, temporaryRoot: temporaryRoot,
                                       availableSpace: availableSpace, afterFirstRead: afterFirstRead)
    }

    private func verifiedFileJobInput(_ input: JobInput, temporaryRoot: URL,
                                      availableSpace: @escaping @Sendable (Int32) -> UInt64?,
                                      afterFirstRead: (@Sendable () -> Void)?) async throws -> JobInputFileSnapshot {
        try Task.checkCancellation()
        let directory = try libraryDirectory()
        let sessions = try Self.openDirectory("Sessions", inside: directory, error: .libraryUnavailable)
        let session = try Self.openDirectory(input.assetID.uuidString, inside: sessions, error: .recordingNotFound)
        let recording = try Self.readManifest(in: session, sessionName: input.assetID.uuidString)
        guard input.sha256 == recording.sha256 else { throw RecordingLibraryError.integrityCheckFailed }
        guard recording.byteCount <= JobInputFileSnapshot.maximumBytes else { throw RecordingLibraryError.fileSnapshotTooLarge }
        let original = try Self.openOriginal(recording, inside: session)
        let before = try Self.status(original, error: .originalUnavailable)
        guard before.st_size == recording.byteCount,
              try sessionDirectoriesMatch(directory: directory, sessions: sessions, session: session, id: input.assetID) else {
            throw RecordingLibraryError.integrityCheckFailed
        }
        let origin = JobInputOrigin(library: try Self.status(directory, error: .libraryUnavailable),
                                    sessions: try Self.status(sessions, error: .libraryUnavailable),
                                    session: try Self.status(session, error: .recordingNotFound), original: before)
        let duplicate = fcntl(original.raw, F_DUPFD_CLOEXEC, 0)
        guard duplicate >= 0 else { throw RecordingLibraryError.originalUnavailable }
        let source = JobInputSnapshotSource(descriptor: duplicate, byteCount: recording.byteCount, input: input, origin: origin,
                                           containsSingleCaptureAudioTrack: recording.screenVideo?.hasSingleAudioTrack == true,
                                           isolatedAudioTracks: recording.screenVideo?.isolatedAudioTracks)
        let task = Task.detached(priority: .utility) {
            try JobInputFileSnapshot.create(source: source, temporaryRoot: temporaryRoot,
                                            availableSpace: availableSpace, afterFirstRead: afterFirstRead)
        }
        let snapshot = try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
        try Task.checkCancellation()
        let after = try Self.status(original, error: .originalUnavailable)
        var current = stat()
        guard fstatat(session.raw, recording.storedFilename, &current, AT_SYMLINK_NOFOLLOW) == 0,
              Self.unchanged(before, after), Self.unchanged(after, current),
              try sessionDirectoriesMatch(directory: directory, sessions: sessions, session: session, id: input.assetID) else {
            throw RecordingLibraryError.integrityCheckFailed
        }
        return snapshot
    }

    /// Check that the same source and library entries remain present since verification. This
    /// checks filesystem identity and metadata, not a fresh digest or current scope policy.
    /// False includes missing, changed, inaccessible or invalid entries; the result is only
    /// point-in-time and cannot prevent a change immediately after this check.
    public func isCurrentJobInput(_ snapshot: JobInputFileSnapshot) throws -> Bool {
        try Task.checkCancellation()
        do {
            let input = snapshot.input
            let directory = try libraryDirectory()
            let sessions = try Self.openDirectory("Sessions", inside: directory, error: .libraryUnavailable)
            let session = try Self.openDirectory(input.assetID.uuidString, inside: sessions, error: .recordingNotFound)
            let recording = try Self.readManifest(in: session, sessionName: input.assetID.uuidString)
            guard recording.sha256 == input.sha256, recording.byteCount == snapshot.byteCount else { return false }
            guard (recording.screenVideo?.hasSingleAudioTrack == true) == snapshot.containsSingleCaptureAudioTrack,
                  recording.screenVideo?.isolatedAudioTracks == snapshot.isolatedAudioTracks else { return false }
            let original = try Self.openOriginal(recording, inside: session)
            let status = try Self.status(original, error: .originalUnavailable)
            var current = stat()
            let binding = snapshot.origin
            guard try Self.sameIdentity(binding.library, Self.status(directory, error: .libraryUnavailable)),
                  try Self.sameIdentity(binding.sessions, Self.status(sessions, error: .libraryUnavailable)),
                  try Self.sameIdentity(binding.session, Self.status(session, error: .recordingNotFound)),
                  Self.unchanged(binding.original, status),
                  fstatat(session.raw, recording.storedFilename, &current, AT_SYMLINK_NOFOLLOW) == 0,
                  Self.unchanged(status, current) else { return false }
            let matches = try sessionDirectoriesMatch(directory: directory, sessions: sessions, session: session, id: input.assetID)
            try Task.checkCancellation()
            return matches
        } catch is CancellationError { throw CancellationError() }
        catch { return false }
    }

    /// Create a new local source package containing the verified original, its versioned
    /// manifest, any saved note snapshot and checksums. This is not the complete portable report/bundle
    /// and never replaces a destination. Older versions may reject packages containing notes.
    private func exportDirectory(_ destination: URL, library: FileDescriptor) throws
        -> (url: URL, descriptor: FileDescriptor, metadata: stat) {
        guard destination.isFileURL else { throw RecordingLibraryError.exportDestinationUnavailable }
        var destinationPath = destination.path
        while destinationPath.count > 1 && destinationPath.hasSuffix("/") { destinationPath.removeLast() }
        var beforeDestination = stat()
        guard lstat(destinationPath, &beforeDestination) == 0, beforeDestination.st_mode & S_IFMT == S_IFDIR,
              beforeDestination.st_uid == geteuid(), beforeDestination.st_mode & 0o022 == 0 else {
            throw RecordingLibraryError.exportDestinationUnavailable
        }
        let destinationURL = URL(fileURLWithPath: destinationPath, isDirectory: true)
        let parent = try Self.openDirectory(destinationURL, error: .exportDestinationUnavailable)
        let openedDestination = try Self.status(parent, error: .exportDestinationUnavailable)
        guard Self.sameIdentity(beforeDestination, openedDestination), openedDestination.st_uid == geteuid(),
              openedDestination.st_mode & 0o022 == 0 else { throw RecordingLibraryError.exportDestinationUnavailable }
        let libraryStatus = try Self.status(library, error: .libraryUnavailable)
        do {
            guard try !Self.isWithinLibrary(parent, libraryStatus: libraryStatus) else {
                throw RecordingLibraryError.exportDestinationInsideLibrary
            }
        } catch let error as RecordingLibraryError where error == .exportDestinationInsideLibrary { throw error }
        catch { throw RecordingLibraryError.exportDestinationUnavailable }
        return (destinationURL, parent, openedDestination)
    }

    /// Write a saved note revision as Markdown into a user-selected folder. A retry of the
    /// same revision reuses an identical copy. Existing edits are treated as a conflict.
    public func exportSavedNote(for id: UUID, revision: UUID, to destination: URL) throws -> SavedNoteExport {
        try Task.checkCancellation()
        let (library, sessions, session) = try noteDirectories(id)
        let (directoryURL, directory, directoryStatus) = try exportDirectory(destination, library: library)
        guard flock(session.raw, LOCK_SH | LOCK_NB) == 0 else { throw RecordingNotesError.busy }
        defer { flock(session.raw, LOCK_UN) }
        let recording = try Self.readManifest(in: session, sessionName: id.uuidString)
        guard let note = try Self.readNote(in: session, id: id), note.revision == revision else {
            throw RecordingNotesError.exportRevisionChanged
        }

        let name = "\(Self.exportTitle(recording.title))-\(revision.uuidString).md"
        let result = try publishReviewExport(Data(note.text.utf8), name: name, destination: (directoryURL, directory, directoryStatus),
                                             source: (library, sessions, session), id: id)
        return SavedNoteExport(url: result.url, reused: result.reused)
    }

    /// Publish an explicitly selected summary revision. The caller must verify the original
    /// bytes and current source/approval policy before calling; the manifest digest is checked again.
    public func exportLocalSummary(for input: JobInput, revision: UUID, json: Data, to destination: URL) throws -> (url: URL, reused: Bool) {
        try Task.checkCancellation()
        guard (1...Self.maximumManifestSize).contains(json.count),
              (try? JSONSerialization.jsonObject(with: json)) is [String: Any] else {
            throw RecordingLibraryError.exportFailed
        }
        let source = try noteDirectories(input.assetID)
        guard flock(source.2.raw, LOCK_SH | LOCK_NB) == 0 else { throw RecordingNotesError.busy }
        defer { flock(source.2.raw, LOCK_UN) }
        let recording = try Self.readManifest(in: source.2, sessionName: input.assetID.uuidString)
        guard recording.sha256 == input.sha256 else { throw RecordingLibraryError.integrityCheckFailed }
        let name = "\(Self.exportTitle(recording.title))-summary-\(revision.uuidString).json"
        let parent = try exportDirectory(destination, library: source.0)
        return try publishReviewExport(json, name: name, destination: parent, source: source, id: input.assetID)
    }

    private static func exportTitle(_ title: String) -> String {
        String(decoding: title.utf8.prefix(64).map { byte in
            switch byte {
            case 48...57, 65...90, 97...122, 32, 45, 95: byte
            default: 95
            }
        }, as: UTF8.self)
    }

    private func publishReviewExport(_ bytes: Data, name: String, destination: (URL, FileDescriptor, stat),
                                     source: (FileDescriptor, FileDescriptor, FileDescriptor), id: UUID) throws -> (url: URL, reused: Bool) {
        let (directoryURL, directory, directoryStatus) = destination
        let (library, sessions, session) = source
        let target = directoryURL.appendingPathComponent(name)
        let stage = ".recollect-review-\(UUID().uuidString)"
        let temporary: FileDescriptor
        do { temporary = try Self.createFile(stage, inside: directory) }
        catch { throw RecordingLibraryError.exportFailed }
        let temporaryStatus = try Self.status(temporary, error: .exportFailed)
        var published = false
        defer {
            var current = stat()
            if !published, fstatat(directory.raw, stage, &current, AT_SYMLINK_NOFOLLOW) == 0,
               Self.sameIdentity(temporaryStatus, current) {
                _ = unlinkat(directory.raw, stage, 0)
            }
        }
        do {
            try Self.write(bytes, to: temporary)
            guard fsync(temporary.raw) == 0 else { throw RecordingLibraryError.exportFailed }
            try Self.verifySmallExportFile(stage, inside: directory, expected: bytes)
            try Task.checkCancellation()
            var current = stat()
            var parent = stat()
            guard fstatat(directory.raw, stage, &current, AT_SYMLINK_NOFOLLOW) == 0, Self.sameIdentity(temporaryStatus, current),
                  lstat(directoryURL.path, &parent) == 0, Self.sameIdentity(directoryStatus, parent),
                  try sessionDirectoriesMatch(directory: library, sessions: sessions, session: session, id: id) else {
                throw RecordingLibraryError.exportFailed
            }
            if renameatx_np(directory.raw, stage, directory.raw, name, UInt32(RENAME_EXCL)) != 0 {
                guard errno == EEXIST else { throw RecordingLibraryError.exportFailed }
                do { try Self.verifySmallExportFile(name, inside: directory, expected: bytes) }
                catch is CancellationError { throw CancellationError() }
                catch { throw RecordingLibraryError.exportConflict }
                guard lstat(directoryURL.path, &parent) == 0, Self.sameIdentity(directoryStatus, parent),
                      fsync(directory.raw) == 0 else { throw RecordingLibraryError.exportDurabilityUncertain(target) }
                return (target, true)
            }
            published = true
            guard fstatat(directory.raw, name, &current, AT_SYMLINK_NOFOLLOW) == 0, Self.sameIdentity(temporaryStatus, current),
                  lstat(directoryURL.path, &parent) == 0, Self.sameIdentity(directoryStatus, parent),
                  fsync(directory.raw) == 0 else { throw RecordingLibraryError.exportDurabilityUncertain(target) }
            return (target, false)
        } catch let error as RecordingLibraryError { throw error }
        catch is CancellationError { throw CancellationError() }
        catch { throw RecordingLibraryError.exportFailed }
    }

    public func testLocalArchiveFolder(_ url: URL, expected: LocalArchiveFolder? = nil) throws -> LocalArchiveFolder {
        try Task.checkCancellation()
        let library = try libraryDirectory()
        let (destination, folder, status) = try exportDirectory(url, library: library)
        let identity = try Self.localArchiveIdentity(url: destination, folder: folder, status: status)
        guard expected == nil || expected == identity else { throw RecordingLibraryError.archiveFolderChanged }
        let name = ".recollect-archive-test-\(UUID().uuidString)"
        let probe: FileDescriptor
        do { probe = try Self.createFile(name, inside: folder) }
        catch { throw RecordingLibraryError.exportDestinationUnavailable }
        let opened = try Self.status(probe, error: .exportDestinationUnavailable)
        var entry = stat()
        guard fstatat(folder.raw, name, &entry, AT_SYMLINK_NOFOLLOW) == 0, Self.sameIdentity(opened, entry),
              unlinkat(folder.raw, name, 0) == 0, fsync(folder.raw) == 0,
              lstat(destination.path, &entry) == 0, Self.sameIdentity(status, entry) else {
            throw RecordingLibraryError.exportDestinationUnavailable
        }
        return identity
    }

    private static func localArchiveIdentity(url: URL, folder: FileDescriptor, status: stat) throws -> LocalArchiveFolder {
        var filesystem = statfs()
        guard fstatfs(folder.raw, &filesystem) == 0, filesystem.f_flags & UInt32(MNT_LOCAL) != 0 else {
            throw RecordingLibraryError.archiveFolderNotLocal
        }
        return LocalArchiveFolder(path: url.path, device: status.st_dev, inode: status.st_ino)
    }

    public func exportSourcePackage(for input: JobInput, to archive: LocalArchiveFolder) throws -> URL {
        try mirrorSourcePackage(for: input, to: archive).url
    }

    public func mirrorSourcePackage(for input: JobInput, to archive: LocalArchiveFolder) throws -> (url: URL, reused: Bool) {
        try exportSourcePackage(for: input.assetID, to: URL(fileURLWithPath: archive.path, isDirectory: true),
                                exportID: UUID(), archive: archive, expectedDigest: input.sha256,
                                afterSourceOpen: nil, afterFirstWrite: nil)
    }

    public func exportSourcePackage(for id: UUID, to destination: URL) throws -> URL {
        try exportSourcePackage(for: id, to: destination, exportID: UUID(), afterSourceOpen: nil, afterFirstWrite: nil).url
    }

    // Controlled hooks make collision, cancellation and source mutation tests deterministic.
    func exportSourcePackageForTesting(for id: UUID, to destination: URL, exportID: UUID,
                                       afterSourceOpen: (@Sendable () -> Void)? = nil,
                                       afterFirstWrite: (@Sendable () -> Void)? = nil) throws -> URL {
        try exportSourcePackage(for: id, to: destination, exportID: exportID,
                                afterSourceOpen: afterSourceOpen, afterFirstWrite: afterFirstWrite).url
    }

    private func exportSourcePackage(for id: UUID, to destination: URL, exportID: UUID,
                                     archive: LocalArchiveFolder? = nil, expectedDigest: String? = nil,
                                     afterSourceOpen: (@Sendable () -> Void)?,
                                     afterFirstWrite: (@Sendable () -> Void)?) throws -> (url: URL, reused: Bool) {
        try Task.checkCancellation()
        let library = try libraryDirectory()
        let (destinationURL, parent, openedDestination) = try exportDirectory(destination, library: library)
        if let archive, try Self.localArchiveIdentity(url: destinationURL, folder: parent, status: openedDestination) != archive {
            throw RecordingLibraryError.archiveFolderChanged
        }
        let destinationPath = destinationURL.path
        let sessions = try Self.openDirectory("Sessions", inside: library, error: .libraryUnavailable)
        let session = try Self.openDirectory(id.uuidString, inside: sessions, error: .recordingNotFound)
        let recording: Recording
        // Take one cooperative snapshot; an unsaved editor draft is intentionally excluded.
        guard flock(session.raw, LOCK_SH | LOCK_NB) == 0 else { throw RecordingNotesError.busy }
        let note: RecordingNote?
        do {
            recording = try Self.readManifest(in: session, sessionName: id.uuidString)
            guard expectedDigest == nil || expectedDigest == recording.sha256 else {
                throw RecordingLibraryError.integrityCheckFailed
            }
            note = try Self.readNote(in: session, id: id)
            guard try sessionDirectoriesMatch(directory: library, sessions: sessions, session: session, id: id) else {
                throw RecordingNotesError.unavailable
            }
            flock(session.raw, LOCK_UN)
        } catch {
            flock(session.raw, LOCK_UN)
            throw error
        }
        let metadata = try Self.exportPackageMetadata(recording: recording, note: note)
        let suffix = archive == nil ? exportID.uuidString : "archive-v1-\(metadata.revision)"
        let finalName = "Recollect-\(id.uuidString)-\(suffix)"
        let resultURL = destinationURL.appendingPathComponent(finalName, isDirectory: true)
        if archive != nil, try reuseArchivePackage(at: resultURL, in: parent, destination: openedDestination,
                                                   recording: recording, metadata: metadata) {
            guard flock(session.raw, LOCK_SH | LOCK_NB) == 0 else { throw RecordingNotesError.busy }
            defer { flock(session.raw, LOCK_UN) }
            guard try sessionDirectoriesMatch(directory: library, sessions: sessions, session: session, id: id) else {
                throw RecordingLibraryError.exportFailed
            }
            return (resultURL, true)
        }
        let original = try Self.openOriginal(recording, inside: session)
        let before = try Self.status(original, error: .originalUnavailable)
        afterSourceOpen?()
        try Task.checkCancellation()

        let stageName = ".recollect-export-\(UUID().uuidString)"
        guard mkdirat(parent.raw, stageName, 0o700) == 0 else { throw RecordingLibraryError.exportFailed }
        let stage: FileDescriptor
        do { stage = try Self.openDirectory(stageName, inside: parent, error: .exportFailed) }
        catch {
            _ = unlinkat(parent.raw, stageName, AT_REMOVEDIR)
            throw RecordingLibraryError.exportFailed
        }
        var published = false
        defer {
            if !published {
                _ = unlinkat(stage.raw, recording.storedFilename, 0)
                _ = unlinkat(stage.raw, "manifest.json", 0)
                _ = unlinkat(stage.raw, "SHA256SUMS.txt", 0)
                _ = unlinkat(stage.raw, "notes.md", 0)
                var entry = stat()
                if fstatat(parent.raw, stageName, &entry, AT_SYMLINK_NOFOLLOW) == 0,
                   let opened = try? Self.status(stage, error: .exportFailed), Self.sameIdentity(opened, entry) {
                    _ = unlinkat(parent.raw, stageName, AT_REMOVEDIR)
                }
            }
        }
        do {
            let stageStatus = try Self.status(stage, error: .exportFailed)
            guard stageStatus.st_uid == geteuid(), stageStatus.st_mode & 0o077 == 0,
                  fchmod(stage.raw, 0o700) == 0 else { throw RecordingLibraryError.exportFailed }
            let output = try Self.createFile(recording.storedFilename, inside: stage)
            var sourceHash = SHA256()
            var total: Int64 = 0
            var wroteFirstChunk = false
            var buffer = [UInt8](repeating: 0, count: Self.chunkSize)
            while true {
                try Task.checkCancellation()
                let count = try Self.read(original, into: &buffer, error: .originalUnavailable)
                if count == 0 { break }
                guard Int64(count) <= recording.byteCount - total else { throw RecordingLibraryError.integrityCheckFailed }
                total += Int64(count)
                let bytes = Data(buffer.prefix(count))
                try Self.write(bytes, to: output)
                sourceHash.update(data: bytes)
                if !wroteFirstChunk {
                    wroteFirstChunk = true
                    afterFirstWrite?()
                }
            }
            let after = try Self.status(original, error: .originalUnavailable)
            var current = stat()
            guard fstatat(session.raw, recording.storedFilename, &current, AT_SYMLINK_NOFOLLOW) == 0,
                  Self.unchanged(before, after), Self.unchanged(after, current),
                  total == recording.byteCount, Self.hex(sourceHash.finalize()) == recording.sha256 else {
                throw RecordingLibraryError.integrityCheckFailed
            }
            guard fsync(output.raw) == 0 else { throw RecordingLibraryError.exportFailed }
            // Read back the destination bytes instead of assuming that successful writes match.
            try Self.verifyPackagedOriginal(recording, inside: stage)
            for (name, bytes) in metadata.files {
                let file = try Self.createFile(name, inside: stage)
                try Self.write(bytes, to: file)
                guard fsync(file.raw) == 0 else { throw RecordingLibraryError.exportFailed }
                try Self.verifySmallExportFile(name, inside: stage, expected: bytes)
            }
            guard fsync(stage.raw) == 0 else { throw RecordingLibraryError.exportFailed }
            try Task.checkCancellation()
            // A deletion can quarantine the source while the package is copied. Reacquire
            // its lock and revalidate the canonical UUID before publishing the staged copy.
            guard flock(session.raw, LOCK_SH | LOCK_NB) == 0 else { throw RecordingNotesError.busy }
            defer { flock(session.raw, LOCK_UN) }
            var stageCurrent = stat()
            guard fstatat(parent.raw, stageName, &stageCurrent, AT_SYMLINK_NOFOLLOW) == 0,
                  Self.sameIdentity(stageStatus, stageCurrent),
                  try sessionDirectoriesMatch(directory: library, sessions: sessions, session: session, id: id) else {
                throw RecordingLibraryError.exportFailed
            }
            guard renameatx_np(parent.raw, stageName, parent.raw, finalName, UInt32(RENAME_EXCL)) == 0 else {
                if errno == EEXIST {
                    if archive != nil, try reuseArchivePackage(at: resultURL, in: parent, destination: openedDestination,
                                                              recording: recording, metadata: metadata) {
                        return (resultURL, true)
                    }
                    throw RecordingLibraryError.exportConflict
                }
                throw RecordingLibraryError.exportFailed
            }
            published = true
            var finalEntry = stat()
            var finalParent = stat()
            guard fstatat(parent.raw, finalName, &finalEntry, AT_SYMLINK_NOFOLLOW) == 0,
                  Self.sameIdentity(stageStatus, finalEntry), lstat(destinationPath, &finalParent) == 0,
                  Self.sameIdentity(openedDestination, finalParent), fsync(parent.raw) == 0 else {
                throw RecordingLibraryError.exportDurabilityUncertain(resultURL)
            }
            return (resultURL, false)
        } catch let error as RecordingLibraryError { throw error }
        catch is CancellationError { throw CancellationError() }
        catch { throw RecordingLibraryError.exportFailed }
    }

    private struct SourcePackageMetadata {
        let files: [(String, Data)]
        let revision: String
    }

    private static func exportPackageMetadata(recording: Recording, note: RecordingNote?) throws -> SourcePackageMetadata {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        let manifest = try encoder.encode(Manifest(schemaVersion: manifestVersion(for: recording), recording: recording))
        guard manifest.count <= maximumManifestSize else { throw RecordingLibraryError.invalidManifest }
        var files = [("manifest.json", manifest)]
        var checksums = "\(recording.sha256)  \(recording.storedFilename)\n\(hex(SHA256.hash(data: manifest)))  manifest.json\n"
        if let note {
            let bytes = Data(note.text.utf8)
            files.append(("notes.md", bytes))
            checksums += "\(hex(SHA256.hash(data: bytes)))  notes.md\n"
        }
        let manifestAndContentDigests = Data(checksums.utf8)
        files.append(("SHA256SUMS.txt", manifestAndContentDigests))
        return SourcePackageMetadata(files: files, revision: hex(SHA256.hash(data: manifestAndContentDigests)))
    }

    private func reuseArchivePackage(at url: URL, in parent: FileDescriptor, destination: stat, recording: Recording,
                                     metadata: SourcePackageMetadata) throws -> Bool {
        let name = url.lastPathComponent
        var entry = stat()
        if fstatat(parent.raw, name, &entry, AT_SYMLINK_NOFOLLOW) != 0 {
            guard errno == ENOENT else { throw RecordingLibraryError.exportConflict }
            return false
        }

        // A retry is a new verification of both the library source and the destination copy.
        _ = try verifiedOriginalURL(for: recording.id, expectedSHA256: recording.sha256)
        do {
            let directory = try Self.openDirectory(name, inside: parent, error: .exportConflict)
            let opened = try Self.status(directory, error: .exportConflict)
            guard Self.sameIdentity(entry, opened), opened.st_uid == geteuid(), opened.st_mode & 0o077 == 0 else {
                throw RecordingLibraryError.exportConflict
            }
            let members = [recording.storedFilename] + metadata.files.map(\.0)
            let observed = try members.map { member in
                var status = stat()
                guard fstatat(directory.raw, member, &status, AT_SYMLINK_NOFOLLOW) == 0,
                      status.st_mode & S_IFMT == S_IFREG, status.st_uid == geteuid(), status.st_nlink == 1,
                      status.st_mode & 0o077 == 0 else { throw RecordingLibraryError.exportConflict }
                return status
            }
            for (member, bytes) in metadata.files {
                try Self.verifySmallExportFile(member, inside: directory, expected: bytes)
            }
            if !metadata.files.contains(where: { $0.0 == "notes.md" }) {
                var note = stat()
                guard fstatat(directory.raw, "notes.md", &note, AT_SYMLINK_NOFOLLOW) != 0, errno == ENOENT else {
                    throw RecordingLibraryError.exportConflict
                }
            }
            try Self.verifyPackagedOriginal(recording, inside: directory)
            try Task.checkCancellation()
            for (member, before) in zip(members, observed) {
                var current = stat()
                guard fstatat(directory.raw, member, &current, AT_SYMLINK_NOFOLLOW) == 0,
                      Self.unchanged(before, current) else { throw RecordingLibraryError.exportConflict }
            }
            var final = stat(), parentPath = stat()
            let parentURL = url.deletingLastPathComponent()
            guard fstatat(parent.raw, name, &final, AT_SYMLINK_NOFOLLOW) == 0, Self.unchanged(opened, final),
                  lstat(parentURL.path, &parentPath) == 0, Self.sameIdentity(destination, parentPath) else {
                throw RecordingLibraryError.exportConflict
            }
            guard fsync(directory.raw) == 0, fsync(parent.raw) == 0 else {
                throw RecordingLibraryError.exportDurabilityUncertain(url)
            }
            return true
        } catch let error as RecordingLibraryError {
            if case .exportDurabilityUncertain = error { throw error }
            throw RecordingLibraryError.exportConflict
        } catch is CancellationError { throw CancellationError() }
        catch { throw RecordingLibraryError.exportConflict }
    }

    @discardableResult
    private static func verifyPackagedOriginal(_ recording: Recording, inside directory: FileDescriptor) throws -> stat {
        let original = try openOriginal(recording, inside: directory)
        let before = try status(original, error: .exportFailed)
        guard before.st_size == recording.byteCount else { throw RecordingLibraryError.exportFailed }
        var hash = SHA256()
        var total: Int64 = 0
        var buffer = [UInt8](repeating: 0, count: chunkSize)
        while true {
            try Task.checkCancellation()
            let count = try read(original, into: &buffer, error: .exportFailed)
            if count == 0 { break }
            guard Int64(count) <= recording.byteCount - total else { throw RecordingLibraryError.exportFailed }
            total += Int64(count)
            hash.update(data: Data(buffer.prefix(count)))
        }
        let after = try status(original, error: .exportFailed)
        var entry = stat()
        guard fstatat(directory.raw, recording.storedFilename, &entry, AT_SYMLINK_NOFOLLOW) == 0,
              unchanged(before, after), unchanged(after, entry), total == recording.byteCount,
              hex(hash.finalize()) == recording.sha256 else { throw RecordingLibraryError.exportFailed }
        return after
    }

    /// Verify the exact package selected by the caller without opening or writing a library.
    /// Success describes a point-in-time checksum check, with no provenance authentication.
    public static func verifySourcePackage(at source: URL) throws -> VerifiedSourcePackage {
        let (path, directory, opened) = try openSourcePackage(source)
        let (recording, manifestHash, note) = try readSourcePackage(in: directory)
        let verifiedOriginal: stat
        do { verifiedOriginal = try verifyPackagedOriginal(recording, inside: directory) }
        catch is CancellationError { throw CancellationError() }
        catch { throw RecordingLibraryError.invalidSourcePackage }
        // Recheck the small members after the potentially long media read.
        let (current, currentManifestHash, currentNote) = try readSourcePackage(in: directory)
        var entry = stat(), originalEntry = stat()
        guard current == recording, currentManifestHash == manifestHash, currentNote == note,
              fstatat(directory.raw, recording.storedFilename, &originalEntry, AT_SYMLINK_NOFOLLOW) == 0,
              unchanged(verifiedOriginal, originalEntry), lstat(path, &entry) == 0, unchanged(opened, entry) else {
            throw RecordingLibraryError.invalidSourcePackage
        }
        return VerifiedSourcePackage(recordingID: recording.id, manifestSchemaVersion: manifestVersion(for: recording),
                                     manifestSHA256: manifestHash, originalSHA256: recording.sha256,
                                     originalByteCount: recording.byteCount, includesSavedNotes: note != nil)
    }

    private static func openSourcePackage(_ source: URL) throws -> (path: String, directory: FileDescriptor, metadata: stat) {
        try Task.checkCancellation()
        guard source.isFileURL else { throw RecordingLibraryError.invalidSourcePackage }
        var sourcePath = source.path
        while sourcePath.count > 1 && sourcePath.hasSuffix("/") { sourcePath.removeLast() }
        var beforeDirectory = stat()
        guard lstat(sourcePath, &beforeDirectory) == 0, beforeDirectory.st_mode & S_IFMT == S_IFDIR else {
            throw RecordingLibraryError.invalidSourcePackage
        }
        let directory = try Self.openDirectory(URL(fileURLWithPath: sourcePath, isDirectory: true), error: .invalidSourcePackage)
        let openedDirectory = try Self.status(directory, error: .invalidSourcePackage)
        guard Self.sameIdentity(beforeDirectory, openedDirectory) else { throw RecordingLibraryError.invalidSourcePackage }
        return (sourcePath, directory, openedDirectory)
    }

    private static func readSourcePackage(in directory: FileDescriptor) throws -> (Recording, String, String?) {
        let manifestBytes = try Self.readPackageFile("manifest.json", inside: directory, limit: Self.maximumManifestSize)
        let recording: Recording
        do { recording = try Self.decodeManifest(manifestBytes, sessionName: nil) }
        catch let error as RecordingLibraryError {
            if case .unsupportedManifestVersion = error { throw error }
            throw RecordingLibraryError.invalidSourcePackage
        }
        let checksumBytes = try Self.readPackageFile("SHA256SUMS.txt", inside: directory, limit: 512)
        let manifestHash = Self.hex(SHA256.hash(data: manifestBytes))
        let baseChecksums = "\(recording.sha256)  \(recording.storedFilename)\n\(manifestHash)  manifest.json\n"
        let noteText: String?
        if checksumBytes == Data(baseChecksums.utf8) {
            noteText = nil
        } else {
            let noteBytes = try Self.readPackageFile("notes.md", inside: directory, limit: RecordingNote.maximumTextBytes, allowEmpty: true)
            guard let text = String(data: noteBytes, encoding: .utf8),
                  checksumBytes == Data((baseChecksums + "\(Self.hex(SHA256.hash(data: noteBytes)))  notes.md\n").utf8) else {
                throw RecordingLibraryError.invalidSourcePackage
            }
            noteText = text
        }
        return (recording, manifestHash, noteText)
    }

    /// Restore one source package produced by Recollect. Checksums detect changes but do not
    /// authenticate provenance. The original identity is preserved and an existing item is never replaced.
    public func importSourcePackage(at source: URL) throws -> Recording {
        try importSourcePackage(at: source, afterFirstWrite: nil)
    }

    func importSourcePackageForTesting(at source: URL, afterFirstWrite: (@Sendable () -> Void)?) throws -> Recording {
        try importSourcePackage(at: source, afterFirstWrite: afterFirstWrite)
    }

    private func importSourcePackage(at source: URL, afterFirstWrite: (@Sendable () -> Void)?) throws -> Recording {
        let directory = try Self.openSourcePackage(source).directory
        let library = try libraryDirectory()
        let libraryStatus = try Self.status(library, error: .libraryUnavailable)
        do {
            guard try !Self.isWithinLibrary(directory, libraryStatus: libraryStatus) else {
                throw RecordingLibraryError.librarySource
            }
        } catch let error as RecordingLibraryError where error == .librarySource { throw error }
        catch { throw RecordingLibraryError.invalidSourcePackage }
        let (recording, manifestHash, noteText) = try Self.readSourcePackage(in: directory)
        guard try jobSourceFences(for: [recording.id]).isEmpty else { throw RecordingLibraryError.sourcePackageConflict }
        let original: FileDescriptor
        do { original = try Self.openOriginal(recording, inside: directory) }
        catch { throw RecordingLibraryError.invalidSourcePackage }
        let before = try Self.status(original, error: .invalidSourcePackage)
        guard before.st_size == recording.byteCount else { throw RecordingLibraryError.invalidSourcePackage }
        let sessions = try Self.openDirectory("Sessions", inside: library, error: .libraryUnavailable)
        let sessionsStatus = try Self.status(sessions, error: .libraryUnavailable)
        var existing = stat()
        let existingResult = fstatat(sessions.raw, recording.id.uuidString, &existing, AT_SYMLINK_NOFOLLOW)
        let existingError = errno
        if existingResult == 0 { throw RecordingLibraryError.sourcePackageConflict }
        guard existingError == ENOENT else { throw RecordingLibraryError.libraryUnavailable }
        var pendingStatus = stat()
        let pendingResult = fstatat(library.raw, "PendingCaptures", &pendingStatus, AT_SYMLINK_NOFOLLOW)
        let pendingError = errno
        if pendingResult == 0 {
            guard pendingStatus.st_mode & S_IFMT == S_IFDIR else { throw RecordingLibraryError.libraryUnavailable }
            let pending = try Self.openDirectory("PendingCaptures", inside: library, error: .libraryUnavailable)
            let pendingOpened = try Self.status(pending, error: .libraryUnavailable)
            guard Self.sameIdentity(pendingStatus, pendingOpened) else { throw RecordingLibraryError.libraryUnavailable }
            let pendingEntry = fstatat(pending.raw, recording.id.uuidString, &existing, AT_SYMLINK_NOFOLLOW)
            let pendingEntryError = errno
            if pendingEntry == 0 { throw RecordingLibraryError.sourcePackageConflict }
            guard pendingEntryError == ENOENT else { throw RecordingLibraryError.libraryUnavailable }
        } else if pendingError != ENOENT { throw RecordingLibraryError.libraryUnavailable }
        let stageName = ".restore-\(UUID().uuidString)"
        guard mkdirat(library.raw, stageName, 0o700) == 0 else { throw RecordingLibraryError.importFailed }
        let stage: FileDescriptor
        do { stage = try Self.openDirectory(stageName, inside: library, error: .importFailed) }
        catch {
            _ = unlinkat(library.raw, stageName, AT_REMOVEDIR)
            throw RecordingLibraryError.importFailed
        }
        var published = false
        defer {
            if !published {
                _ = unlinkat(stage.raw, recording.storedFilename, 0)
                _ = unlinkat(stage.raw, "manifest.json", 0)
                _ = unlinkat(stage.raw, "note.json", 0)
                var entry = stat()
                if fstatat(library.raw, stageName, &entry, AT_SYMLINK_NOFOLLOW) == 0,
                   let opened = try? Self.status(stage, error: .importFailed), Self.sameIdentity(opened, entry) {
                    _ = unlinkat(library.raw, stageName, AT_REMOVEDIR)
                }
            }
        }
        do {
            let stageStatus = try Self.status(stage, error: .importFailed)
            guard stageStatus.st_uid == geteuid(), stageStatus.st_mode & 0o077 == 0,
                  fchmod(stage.raw, 0o700) == 0 else { throw RecordingLibraryError.importFailed }
            let output = try Self.createFile(recording.storedFilename, inside: stage)
            var hash = SHA256()
            var total: Int64 = 0
            var wroteFirstChunk = false
            var buffer = [UInt8](repeating: 0, count: Self.chunkSize)
            while true {
                try Task.checkCancellation()
                let count = try Self.read(original, into: &buffer, error: .invalidSourcePackage)
                if count == 0 { break }
                guard Int64(count) <= recording.byteCount - total else { throw RecordingLibraryError.invalidSourcePackage }
                total += Int64(count)
                let bytes = Data(buffer.prefix(count))
                try Self.write(bytes, to: output)
                hash.update(data: bytes)
                if !wroteFirstChunk { wroteFirstChunk = true; afterFirstWrite?() }
            }
            let after = try Self.status(original, error: .invalidSourcePackage)
            var current = stat()
            guard fstatat(directory.raw, recording.storedFilename, &current, AT_SYMLINK_NOFOLLOW) == 0,
                  Self.unchanged(before, after), Self.unchanged(after, current),
                  total == recording.byteCount, Self.hex(hash.finalize()) == recording.sha256 else {
                throw RecordingLibraryError.invalidSourcePackage
            }
            guard fsync(output.raw) == 0 else { throw RecordingLibraryError.importFailed }
            let copy: FileDescriptor
            do { copy = try Self.openOriginal(recording, inside: stage) }
            catch { throw RecordingLibraryError.importFailed }
            let copyBefore = try Self.status(copy, error: .importFailed)
            var copyHash = SHA256()
            var copied: Int64 = 0
            while true {
                try Task.checkCancellation()
                let count = try Self.read(copy, into: &buffer, error: .importFailed)
                if count == 0 { break }
                guard Int64(count) <= recording.byteCount - copied else { throw RecordingLibraryError.importFailed }
                copied += Int64(count)
                copyHash.update(data: Data(buffer.prefix(count)))
            }
            let copyAfter = try Self.status(copy, error: .importFailed)
            var copyCurrent = stat()
            guard fstatat(stage.raw, recording.storedFilename, &copyCurrent, AT_SYMLINK_NOFOLLOW) == 0,
                  Self.unchanged(copyBefore, copyAfter), Self.unchanged(copyAfter, copyCurrent),
                  copied == recording.byteCount, Self.hex(copyHash.finalize()) == recording.sha256 else {
                throw RecordingLibraryError.importFailed
            }
            let restored = Recording(id: recording.id, title: recording.title, importedAt: recording.importedAt,
                                     originalFilename: recording.originalFilename, storedFilename: recording.storedFilename,
                                     byteCount: recording.byteCount, sha256: recording.sha256, contentType: recording.contentType,
                                     capture: recording.capture,
                                     packageRestore: PackageRestoreOrigin(restoredAt: Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970)),
                                                                         sourceManifestSHA256: manifestHash), screenVideo: recording.screenVideo,
                                     organization: recording.organization)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
            let restoredManifest = try encoder.encode(Manifest(schemaVersion: Self.manifestVersion(for: restored), recording: restored))
            guard restoredManifest.count <= Self.maximumManifestSize else { throw RecordingLibraryError.invalidSourcePackage }
            let metadata = try Self.createFile("manifest.json", inside: stage)
            try Self.write(restoredManifest, to: metadata)
            guard fsync(metadata.raw) == 0 else { throw RecordingLibraryError.importFailed }
            do { try Self.verifySmallExportFile("manifest.json", inside: stage, expected: restoredManifest) }
            catch is CancellationError { throw CancellationError() }
            catch { throw RecordingLibraryError.importFailed }
            if let noteText {
                let note = RecordingNote(recordingID: recording.id, revision: UUID(), text: noteText)
                let noteBytes = try JSONEncoder().encode(NoteFile(schemaVersion: 1, note: note))
                let noteFile = try Self.createFile("note.json", inside: stage)
                try Self.write(noteBytes, to: noteFile)
                guard fsync(noteFile.raw) == 0, try Self.readNoteFile("note.json", in: stage, id: recording.id) == note else {
                    throw RecordingLibraryError.importFailed
                }
            }
            guard fsync(stage.raw) == 0 else { throw RecordingLibraryError.importFailed }
            try Task.checkCancellation()
            var stageCurrent = stat()
            var sessionsCurrent = stat()
            var libraryCurrent = stat()
            guard fstatat(library.raw, stageName, &stageCurrent, AT_SYMLINK_NOFOLLOW) == 0,
                  Self.sameIdentity(stageStatus, stageCurrent),
                  fstatat(library.raw, "Sessions", &sessionsCurrent, AT_SYMLINK_NOFOLLOW) == 0,
                  Self.sameIdentity(sessionsStatus, sessionsCurrent), lstat(root.path, &libraryCurrent) == 0,
                  Self.sameIdentity(libraryStatus, libraryCurrent) else { throw RecordingLibraryError.importFailed }
            guard try jobSourceFences(for: [recording.id]).isEmpty else { throw RecordingLibraryError.sourcePackageConflict }
            guard renameatx_np(library.raw, stageName, sessions.raw, recording.id.uuidString, UInt32(RENAME_EXCL)) == 0 else {
                if errno == EEXIST || errno == ENOTEMPTY { throw RecordingLibraryError.sourcePackageConflict }
                throw RecordingLibraryError.importFailed
            }
            published = true
            guard fstatat(library.raw, "Sessions", &sessionsCurrent, AT_SYMLINK_NOFOLLOW) == 0,
                  Self.sameIdentity(sessionsStatus, sessionsCurrent), lstat(root.path, &libraryCurrent) == 0,
                  Self.sameIdentity(libraryStatus, libraryCurrent), fsync(sessions.raw) == 0, fsync(library.raw) == 0 else {
                throw RecordingLibraryError.commitDurabilityUncertain(recording.id)
            }
            return restored
        } catch let error as RecordingLibraryError { throw error }
        catch is CancellationError { throw CancellationError() }
        catch { throw RecordingLibraryError.importFailed }
    }

    /// Read a small package member without following links and reject changes during the read.
    private static func readPackageFile(_ name: String, inside directory: FileDescriptor, limit: Int, allowEmpty: Bool = false) throws -> Data {
        let raw = openat(directory.raw, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard raw >= 0 else { throw RecordingLibraryError.invalidSourcePackage }
        let file = FileDescriptor(raw)
        let before = try status(file, error: .invalidSourcePackage)
        guard before.st_mode & S_IFMT == S_IFREG, (allowEmpty || before.st_size > 0), before.st_size <= Int64(limit) else {
            throw RecordingLibraryError.invalidSourcePackage
        }
        var bytes = Data()
        var buffer = [UInt8](repeating: 0, count: 4_096)
        while true {
            try Task.checkCancellation()
            let count = try read(file, into: &buffer, error: .invalidSourcePackage)
            if count == 0 { break }
            guard count <= limit - bytes.count else { throw RecordingLibraryError.invalidSourcePackage }
            bytes.append(contentsOf: buffer.prefix(count))
        }
        let after = try status(file, error: .invalidSourcePackage)
        var current = stat()
        guard fstatat(directory.raw, name, &current, AT_SYMLINK_NOFOLLOW) == 0,
              unchanged(before, after), unchanged(after, current), Int64(bytes.count) == before.st_size else {
            throw RecordingLibraryError.invalidSourcePackage
        }
        return bytes
    }

    /// Persist intent before opening the microphone. No device access happens in this service.
    public func beginMicrophoneSegment(
        sessionID: UUID, segmentIndex: Int, offsetSeconds: Double, inputDeviceUID: String,
        authorization: MicrophoneCaptureAuthorization
    ) throws -> MicrophoneSegmentDraft {
        guard segmentIndex >= 0, segmentIndex < Int.max, offsetSeconds.isFinite, offsetSeconds >= 0, !inputDeviceUID.isEmpty,
              authorization.isValid else {
            throw RecordingLibraryError.invalidManifest
        }
        let directory = try libraryDirectory()
        if mkdirat(directory.raw, "PendingCaptures", 0o700) != 0, errno != EEXIST { throw FileFailure() }
        let pending = try Self.openDirectory("PendingCaptures", inside: directory)
        guard fchmod(pending.raw, 0o700) == 0 else { throw FileFailure() }
        let draft = MicrophoneSegmentDraft(
            schemaVersion: 1, id: UUID(), sessionID: sessionID, segmentIndex: segmentIndex,
            startedAt: Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970)),
            offsetSeconds: offsetSeconds, inputDeviceUID: inputDeviceUID, authorization: authorization
        )
        guard mkdirat(pending.raw, draft.id.uuidString, 0o700) == 0 else { throw FileFailure() }
        let segment = try Self.openDirectory(draft.id.uuidString, inside: pending)
        var prepared = false
        defer {
            // No device has received this directory yet, so failure cannot discard captured audio.
            if !prepared { try? FileManager.default.removeItem(at: pendingURL(draft.id)) }
        }
        guard flock(segment.raw, LOCK_EX) == 0 else { throw RecordingLibraryError.captureInUse }
        let metadata = try Self.createFile("capture.json", inside: segment)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        try Self.write(try encoder.encode(draft), to: metadata)
        // Precreate privately so AVAudioRecorder never creates a world-readable source.
        let audio = try Self.createFile("microphone.caf", inside: segment)
        guard fsync(audio.raw) == 0, fsync(metadata.raw) == 0, fsync(segment.raw) == 0,
              fsync(pending.raw) == 0, fsync(directory.raw) == 0 else { throw FileFailure() }
        microphoneLeases[draft.id] = segment
        prepared = true
        return draft
    }

    /// The caller must stop/release its device first. Remove only demonstrably empty drafts;
    /// readable audio and corrupt/unknown bytes remain available for explicit recovery.
    public func abandonMicrophoneSegment(_ id: UUID, discardUnstarted: Bool = false) throws {
        guard let lease = microphoneLeases.removeValue(forKey: id) else { return }
        defer { Self.unlockCaptureDirectory(lease) }
        guard discardUnstarted else { return }
        let source = pendingURL(id).appendingPathComponent("microphone.caf")
        let input = try Self.openSource(source)
        let size = try Self.status(input, error: .sourceUnavailable).st_size
        let isEmpty: Bool
        if size == 0 {
            isEmpty = true
        } else if size <= 16 * 1_048_576, let audio = try? AVAudioFile(forReading: source) {
            isEmpty = audio.length == 0
        } else {
            isEmpty = false
        }
        if isEmpty {
            try FileManager.default.removeItem(at: pendingURL(id))
        }
    }

    public func microphoneSegmentURL(for id: UUID) throws -> URL {
        if microphoneLeases[id] == nil { try requireUnfencedSource(id) }
        _ = try readMicrophoneDraft(id)
        return pendingURL(id).appendingPathComponent("microphone.caf")
    }

    /// Call only after the device has stopped and closed the source. Pending bytes survive failures.
    /// The recording ID equals the draft ID so recovery after publication cannot import twice.
    public func finishMicrophoneSegment(_ id: UUID, recovered: Bool = false) throws -> Recording {
        if recovered, microphoneLeases[id] != nil { throw RecordingLibraryError.captureInUse }
        let lease = try microphoneLeases[id] ?? lockMicrophoneDirectory(id)
        defer {
            microphoneLeases.removeValue(forKey: id)
            Self.unlockCaptureDirectory(lease)
        }
        let draft = try readMicrophoneDraft(id)
        let source = pendingURL(id).appendingPathComponent("microphone.caf")
        let input = try Self.openSource(source)
        let beforeProbe = try Self.status(input, error: .sourceUnavailable)
        let size = beforeProbe.st_size
        guard size > 0, size <= 16 * 1_048_576 else { throw RecordingLibraryError.invalidSource }
        let directory = try libraryDirectory()
        let sessions = try Self.openDirectory("Sessions", inside: directory)
        // A previous attempt may have published before crashing or failing its durability barrier.
        var existing = stat()
        if fstatat(sessions.raw, id.uuidString, &existing, AT_SYMLINK_NOFOLLOW) == 0 {
            let session = try Self.openDirectory(id.uuidString, inside: sessions)
            let recording = try Self.readManifest(in: session, sessionName: id.uuidString)
            guard let capture = recording.capture, capture.sessionID == draft.sessionID,
                  capture.segmentIndex == draft.segmentIndex, capture.startedAt == draft.startedAt,
                  capture.offsetSeconds == draft.offsetSeconds, capture.inputDeviceUID == draft.inputDeviceUID,
                  capture.authorization == draft.authorization else {
                throw RecordingLibraryError.invalidManifest
            }
            _ = try verifiedOriginalURL(for: id)
            // Compare the pending bytes as well before removing anything on an idempotent retry.
            var hash = SHA256()
            var total: Int64 = 0
            var buffer = [UInt8](repeating: 0, count: Self.chunkSize)
            while true {
                let count = try Self.read(input, into: &buffer, error: .sourceUnavailable)
                if count == 0 { break }
                total += Int64(count)
                guard total <= recording.byteCount else { throw RecordingLibraryError.integrityCheckFailed }
                hash.update(data: Data(buffer.prefix(count)))
            }
            let after = try Self.status(input, error: .sourceUnavailable)
            var current = stat()
            guard lstat(source.path, &current) == 0, Self.unchanged(beforeProbe, after), Self.unchanged(after, current),
                  size == recording.byteCount, total == recording.byteCount, Self.hex(hash.finalize()) == recording.sha256 else {
                throw RecordingLibraryError.integrityCheckFailed
            }
            guard fsync(sessions.raw) == 0, fsync(directory.raw) == 0 else {
                throw RecordingLibraryError.commitDurabilityUncertain(id)
            }
            try? FileManager.default.removeItem(at: pendingURL(id))
            return recording
        }
        guard errno == ENOENT else { throw RecordingLibraryError.libraryUnavailable }
        // Probe and read the whole short CAF through bounded buffers; extension alone isn't evidence.
        let audio = try AVAudioFile(forReading: source)
        let format = audio.processingFormat
        guard format.sampleRate.isFinite, format.sampleRate > 0, format.channelCount > 0,
              format.channelCount <= 8, audio.length > 0,
              Double(audio.length) / format.sampleRate <= 10,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096) else {
            throw RecordingLibraryError.invalidSource
        }
        var frames: AVAudioFramePosition = 0
        while frames < audio.length {
            try Task.checkCancellation()
            try audio.read(into: buffer)
            guard buffer.frameLength > 0 else { throw RecordingLibraryError.invalidSource }
            frames += AVAudioFramePosition(buffer.frameLength)
        }
        let origin = MicrophoneCaptureOrigin(
            sessionID: draft.sessionID, segmentIndex: draft.segmentIndex, startedAt: draft.startedAt,
            offsetSeconds: draft.offsetSeconds, durationSeconds: Double(frames) / format.sampleRate,
            inputDeviceUID: draft.inputDeviceUID, recovered: recovered, authorization: draft.authorization
        )
        guard origin.isValid else { throw RecordingLibraryError.invalidManifest }
        let afterProbe = try Self.status(input, error: .sourceUnavailable)
        var current = stat()
        guard lstat(source.path, &current) == 0, Self.unchanged(beforeProbe, afterProbe),
              Self.unchanged(afterProbe, current) else { throw RecordingLibraryError.sourceChanged }
        let recording = try importFile(at: source, id: id, capture: origin, expectedSource: afterProbe)
        // Accepted originals are already durable; cleanup failure is harmless and retryable.
        try? FileManager.default.removeItem(at: pendingURL(id))
        return recording
    }

    private func pendingURL(_ id: UUID) -> URL {
        root.appendingPathComponent("PendingCaptures", isDirectory: true)
            .appendingPathComponent(id.uuidString, isDirectory: true)
    }

    private func lockMicrophoneDirectory(_ id: UUID) throws -> FileDescriptor {
        let directory = try libraryDirectory()
        let pending = try Self.openDirectory("PendingCaptures", inside: directory)
        let segment = try Self.openDirectory(id.uuidString, inside: pending)
        guard flock(segment.raw, LOCK_EX | LOCK_NB) == 0 else {
            throw RecordingLibraryError.captureInUse
        }
        return segment
    }

    /// Release ownership before returning to another actor. ARC may keep the descriptor alive
    /// past the async caller's resumption, so descriptor deallocation alone is not a handoff.
    private static func unlockCaptureDirectory(_ lease: FileDescriptor) {
        while flock(lease.raw, LOCK_UN) != 0 && errno == EINTR {}
        withExtendedLifetime(lease) {}
    }

    private func readMicrophoneDraft(_ id: UUID) throws -> MicrophoneSegmentDraft {
        let directory = try libraryDirectory()
        let pending = try Self.openDirectory("PendingCaptures", inside: directory)
        let segment = try Self.openDirectory(id.uuidString, inside: pending)
        let raw = openat(segment.raw, "capture.json", O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard raw >= 0 else { throw RecordingLibraryError.invalidManifest }
        let file = FileDescriptor(raw)
        let metadata = try Self.status(file, error: .invalidManifest)
        guard metadata.st_mode & S_IFMT == S_IFREG, metadata.st_size > 0,
              metadata.st_size <= Self.maximumManifestSize else { throw RecordingLibraryError.invalidManifest }
        var bytes = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = try Self.read(file, into: &buffer, error: .invalidManifest)
            if count == 0 { break }
            bytes.append(contentsOf: buffer.prefix(count))
            guard bytes.count <= Self.maximumManifestSize else { throw RecordingLibraryError.invalidManifest }
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let draft = try decoder.decode(MicrophoneSegmentDraft.self, from: bytes)
        guard draft.schemaVersion == 1, draft.id == id, draft.segmentIndex >= 0, draft.segmentIndex < Int.max, draft.offsetSeconds.isFinite,
              draft.offsetSeconds >= 0, draft.startedAt.timeIntervalSince1970.isFinite,
              !draft.inputDeviceUID.isEmpty, draft.authorization.isValid else { throw RecordingLibraryError.invalidManifest }
        return draft
    }

    private func pendingMicrophoneSegments() throws -> (ids: [UUID], issues: [LibraryIssue]) {
        let directory = try libraryDirectory()
        var metadata = stat()
        if fstatat(directory.raw, "PendingCaptures", &metadata, AT_SYMLINK_NOFOLLOW) != 0 {
            guard errno == ENOENT else { throw RecordingLibraryError.libraryUnavailable }
            return ([], [])
        }
        let pending = try Self.openDirectory("PendingCaptures", inside: directory)
        var ids: [UUID] = []
        var issues: [LibraryIssue] = []
        for name in try Self.directoryEntries(pending).sorted() where !name.hasPrefix(".") {
            do {
                guard let id = UUID(uuidString: name), id.uuidString == name else {
                    throw RecordingLibraryError.invalidManifest
                }
                if microphoneLeases[id] != nil { continue }
                let lease = try lockMicrophoneDirectory(id)
                defer { Self.unlockCaptureDirectory(lease) }
                _ = try readMicrophoneDraft(id)
                ids.append(id)
            } catch RecordingLibraryError.captureInUse {
                // An active recording is neither abandoned nor a library error.
                continue
            } catch {
                issues.append(LibraryIssue(id: "pending-\(name)", message: "Pending microphone metadata could not be read. Files have been preserved."))
            }
        }
        return (ids, issues)
    }

    private func libraryDirectory() throws -> FileDescriptor {
        try Self.openDirectory(root, error: .libraryUnavailable)
    }

    private func reconcileCatalog(_ recordings: [Recording], directory: FileDescriptor) throws -> [Recording] {
        do {
            // Precreate with private permissions and reject links before SQLite opens its path.
            let file = openat(directory.raw, "catalog.sqlite", O_RDWR | O_CREAT | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC, 0o600)
            guard file >= 0 else { throw FileFailure() }
            let descriptor = FileDescriptor(file)
            guard try Self.status(descriptor, error: .catalogUnavailable).st_mode & S_IFMT == S_IFREG,
                  fchmod(file, 0o600) == 0 else { throw FileFailure() }
            for suffix in ["-journal", "-wal", "-shm"] {
                var metadata = stat()
                let result = fstatat(directory.raw, "catalog.sqlite\(suffix)", &metadata, AT_SYMLINK_NOFOLLOW)
                guard result == 0 ? metadata.st_mode & S_IFMT == S_IFREG : errno == ENOENT else {
                    throw FileFailure()
                }
            }
            // A short-lived connection also permits rebuilding a deleted catalog on the next load.
            let catalog = try DatabaseQueue(path: root.appendingPathComponent("catalog.sqlite").path)
            var migrator = DatabaseMigrator()
            migrator.registerMigration("v1") { db in
                try db.execute(sql: """
                    CREATE TABLE recordings (
                        id TEXT PRIMARY KEY NOT NULL,
                        title TEXT NOT NULL,
                        importedAt DOUBLE NOT NULL,
                        manifestPath TEXT NOT NULL
                    );
                    CREATE INDEX recordings_importedAt ON recordings(importedAt DESC, id);
                    """)
            }
            try migrator.migrate(catalog)
            let byID = Dictionary(uniqueKeysWithValues: recordings.map { ($0.id.uuidString, $0) })
            return try catalog.write { db in
                // Replacing this derived index also removes stale rows for removed or invalid manifests.
                try db.execute(sql: "DELETE FROM recordings")
                for recording in recordings {
                    try db.execute(
                        sql: "INSERT INTO recordings (id, title, importedAt, manifestPath) VALUES (?, ?, ?, ?)",
                        arguments: [recording.id.uuidString, recording.title,
                                    recording.importedAt.timeIntervalSince1970,
                                    "Sessions/\(recording.id.uuidString)/manifest.json"]
                    )
                }
                let ids = try String.fetchAll(db, sql: "SELECT id FROM recordings ORDER BY importedAt DESC, id ASC")
                return try ids.map { id in
                    guard let recording = byID[id] else { throw FileFailure() }
                    return recording
                }
            }
        } catch {
            throw RecordingLibraryError.catalogUnavailable
        }
    }

    private struct Manifest: Codable {
        let schemaVersion: Int
        let recording: Recording
    }

    private static func readManifest(in session: FileDescriptor, sessionName: String) throws -> Recording {
        do {
            let raw = openat(session.raw, "manifest.json", O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard raw >= 0 else { throw FileFailure() }
            let file = FileDescriptor(raw)
            let metadata = try status(file, error: .invalidManifest)
            guard metadata.st_mode & S_IFMT == S_IFREG,
                  metadata.st_size > 0, metadata.st_size <= maximumManifestSize else { throw FileFailure() }
            var bytes = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while true {
                let count = try read(file, into: &buffer, error: .invalidManifest)
                if count == 0 { break }
                guard bytes.count + count <= maximumManifestSize else { throw FileFailure() }
                bytes.append(contentsOf: buffer.prefix(count))
            }
            return try decodeManifest(bytes, sessionName: sessionName)
        } catch let error as RecordingLibraryError { throw error }
        catch { throw RecordingLibraryError.invalidManifest }
    }

    private static func manifestVersion(for recording: Recording) -> Int {
        if recording.organization != nil { return 11 }
        if recording.screenVideo?.observedMicrophone != nil { return 10 }
        if recording.screenVideo?.segment.includesVideo == false { return 9 }
        if recording.screenVideo?.segment.audioSource == .applicationAndMicrophone { return 8 }
        if recording.screenVideo?.segment.audioSource == .systemAndMicrophone { return 7 }
        if recording.screenVideo?.segment.audioSource == .application { return 6 }
        if recording.screenVideo?.segment.audioSource != nil { return 5 }
        if recording.screenVideo != nil { return 4 }
        if recording.packageRestore != nil { return 3 }
        return recording.capture == nil ? 1 : 2
    }

    private static func decodeManifest(_ bytes: Data, sessionName: String?) throws -> Recording {
        do {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            // Read the version before decoding fields that may have changed in a newer schema.
            struct Version: Decodable { let schemaVersion: Int }
            let version = try decoder.decode(Version.self, from: bytes).schemaVersion
            guard (1...11).contains(version) else { throw RecordingLibraryError.unsupportedManifestVersion(version) }
            let recording = try decoder.decode(Manifest.self, from: bytes).recording
            guard (sessionName.map { $0 == recording.id.uuidString } ?? true),
                  recording.byteCount >= 0, recording.importedAt.timeIntervalSince1970.isFinite,
                  !recording.title.isEmpty, !recording.originalFilename.isEmpty,
                  validStoredFilename(recording.storedFilename),
                  recording.sha256.utf8.count == 64,
                  recording.sha256.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
                  manifestVersion(for: recording) == version,
                  recording.capture?.isValid ?? true, recording.packageRestore?.isValid ?? true,
                  recording.organization?.isValid ?? true else {
                throw FileFailure()
            }
            if let screenVideo = recording.screenVideo {
                guard recording.capture == nil, screenVideo.isValid, screenVideo.segment.id == recording.id,
                      recording.storedFilename == "original.mov", recording.contentType == UTType.quickTimeMovie.identifier,
                      (1...maximumScreenVideoBytes).contains(recording.byteCount) else { throw FileFailure() }
            }
            return recording
        } catch let error as RecordingLibraryError { throw error }
        catch { throw RecordingLibraryError.invalidManifest }
    }

    private static func storedFilename(for source: URL) -> String {
        let ext = source.pathExtension.lowercased()
        return validExtension(ext) ? "original.\(ext)" : "original"
    }

    private static func validStoredFilename(_ name: String) -> Bool {
        name == "original" || (name.hasPrefix("original.") && validExtension(String(name.dropFirst(9))))
    }

    private static func validExtension(_ ext: String) -> Bool {
        !ext.isEmpty && ext.utf8.count <= 16 && ext.utf8.allSatisfy {
            (48...57).contains($0) || (97...122).contains($0)
        }
    }

    private static func openOriginal(_ recording: Recording, inside session: FileDescriptor) throws -> FileDescriptor {
        let raw = openat(session.raw, recording.storedFilename, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard raw >= 0 else { throw RecordingLibraryError.originalUnavailable }
        let file = FileDescriptor(raw)
        guard try status(file, error: .originalUnavailable).st_mode & S_IFMT == S_IFREG else {
            throw RecordingLibraryError.originalUnavailable
        }
        return file
    }

    private static func openSource(_ url: URL) throws -> FileDescriptor {
        var metadata = stat()
        guard lstat(url.path, &metadata) == 0 else { throw RecordingLibraryError.sourceUnavailable }
        guard metadata.st_mode & S_IFMT == S_IFREG else { throw RecordingLibraryError.invalidSource }
        let raw = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard raw >= 0 else { throw RecordingLibraryError.sourceUnavailable }
        let file = FileDescriptor(raw)
        let opened = try status(file, error: .sourceUnavailable)
        guard opened.st_mode & S_IFMT == S_IFREG else { throw RecordingLibraryError.invalidSource }
        guard unchanged(metadata, opened) else { throw RecordingLibraryError.sourceChanged }
        return file
    }

    private static func openSource(_ name: String, inside parent: FileDescriptor) throws -> FileDescriptor {
        var metadata = stat()
        guard fstatat(parent.raw, name, &metadata, AT_SYMLINK_NOFOLLOW) == 0 else {
            throw RecordingLibraryError.sourceUnavailable
        }
        guard metadata.st_mode & S_IFMT == S_IFREG else { throw RecordingLibraryError.invalidSource }
        let raw = openat(parent.raw, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard raw >= 0 else { throw RecordingLibraryError.sourceUnavailable }
        let file = FileDescriptor(raw)
        let opened = try status(file, error: .sourceUnavailable)
        guard opened.st_mode & S_IFMT == S_IFREG else { throw RecordingLibraryError.invalidSource }
        guard unchanged(metadata, opened) else { throw RecordingLibraryError.sourceChanged }
        return file
    }

    private static func openDirectory(
        _ url: URL, error: RecordingLibraryError = .importFailed
    ) throws -> FileDescriptor {
        let raw = Darwin.open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard raw >= 0 else { throw error }
        return FileDescriptor(raw)
    }

    private static func openDirectory(
        _ name: String, inside parent: FileDescriptor, error: RecordingLibraryError = .importFailed
    ) throws -> FileDescriptor {
        let raw = openat(parent.raw, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard raw >= 0 else { throw error }
        return FileDescriptor(raw)
    }

    private static func createFile(_ name: String, inside parent: FileDescriptor) throws -> FileDescriptor {
        let raw = openat(parent.raw, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard raw >= 0 else { throw FileFailure() }
        let file = FileDescriptor(raw)
        guard fchmod(raw, 0o600) == 0 else { throw FileFailure() }
        return file
    }

    private static func directoryEntries(_ directory: FileDescriptor) throws -> [String] {
        let duplicate = dup(directory.raw)
        guard duplicate >= 0 else { throw RecordingLibraryError.libraryUnavailable }
        guard let stream = fdopendir(duplicate) else {
            close(duplicate)
            throw RecordingLibraryError.libraryUnavailable
        }
        defer { closedir(stream) }
        var names: [String] = []
        while true {
            errno = 0
            guard let entry = readdir(stream) else {
                guard errno == 0 else { throw RecordingLibraryError.libraryUnavailable }
                return names
            }
            let name = withUnsafePointer(to: &entry.pointee.d_name) { pointer in
                pointer.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) {
                    String(cString: $0)
                }
            }
            names.append(name)
        }
    }

    private static func boundedDirectoryEntries(_ directory: FileDescriptor, limit: Int) throws -> ([String], Bool) {
        let duplicate = dup(directory.raw)
        guard duplicate >= 0 else { throw RecordingLibraryError.sourceUnavailable }
        guard let stream = fdopendir(duplicate) else {
            close(duplicate)
            throw RecordingLibraryError.sourceUnavailable
        }
        defer { closedir(stream) }
        var names: [String] = []
        while true {
            try Task.checkCancellation()
            errno = 0
            guard let entry = readdir(stream) else {
                guard errno == 0 else { throw RecordingLibraryError.sourceUnavailable }
                return (names, false)
            }
            let name = withUnsafePointer(to: &entry.pointee.d_name) { pointer in
                pointer.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) {
                    String(cString: $0)
                }
            }
            if name == "." || name == ".." { continue }
            guard names.count < limit else { return (names, true) }
            names.append(name)
        }
    }

    private static func status(_ file: FileDescriptor, error: RecordingLibraryError) throws -> stat {
        var metadata = stat()
        guard fstat(file.raw, &metadata) == 0 else { throw error }
        return metadata
    }

    private static func unchanged(_ lhs: stat, _ rhs: stat) -> Bool {
        lhs.st_dev == rhs.st_dev && lhs.st_ino == rhs.st_ino && lhs.st_size == rhs.st_size &&
        lhs.st_mode & S_IFMT == rhs.st_mode & S_IFMT &&
        lhs.st_mtimespec.tv_sec == rhs.st_mtimespec.tv_sec &&
        lhs.st_mtimespec.tv_nsec == rhs.st_mtimespec.tv_nsec &&
        lhs.st_ctimespec.tv_sec == rhs.st_ctimespec.tv_sec &&
        lhs.st_ctimespec.tv_nsec == rhs.st_ctimespec.tv_nsec
    }

    private static func sameIdentity(_ lhs: stat, _ rhs: stat) -> Bool {
        lhs.st_dev == rhs.st_dev && lhs.st_ino == rhs.st_ino && lhs.st_mode & S_IFMT == rhs.st_mode & S_IFMT
    }

    private static func isWithinLibrary(_ directory: FileDescriptor, libraryStatus: stat) throws -> Bool {
        var current = directory
        for _ in 0..<256 {
            let metadata = try status(current, error: .sourceUnavailable)
            if sameIdentity(metadata, libraryStatus) { return true }
            let parent = try openDirectory("..", inside: current, error: .sourceUnavailable)
            let parentMetadata = try status(parent, error: .sourceUnavailable)
            if sameIdentity(metadata, parentMetadata) { return false }
            current = parent
        }
        // An unexpectedly deep or changing ancestry is not safe to scan.
        throw RecordingLibraryError.sourceUnavailable
    }

    private static func read(
        _ file: FileDescriptor, into buffer: inout [UInt8], error: RecordingLibraryError
    ) throws -> Int {
        while true {
            let count = buffer.withUnsafeMutableBytes { Darwin.read(file.raw, $0.baseAddress, $0.count) }
            if count >= 0 { return count }
            guard errno == EINTR else { throw error }
        }
    }

    /// Read back bounded metadata files and verify both their bytes and path identity.
    private static func verifySmallExportFile(_ name: String, inside directory: FileDescriptor, expected: Data) throws {
        guard expected.count <= maximumManifestSize else { throw RecordingLibraryError.exportFailed }
        let raw = openat(directory.raw, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard raw >= 0 else { throw RecordingLibraryError.exportFailed }
        let file = FileDescriptor(raw)
        let before = try status(file, error: .exportFailed)
        guard before.st_mode & S_IFMT == S_IFREG, before.st_size == Int64(expected.count) else {
            throw RecordingLibraryError.exportFailed
        }
        var actual = Data()
        var buffer = [UInt8](repeating: 0, count: 4_096)
        while true {
            try Task.checkCancellation()
            let count = try read(file, into: &buffer, error: .exportFailed)
            if count == 0 { break }
            guard count <= expected.count - actual.count else { throw RecordingLibraryError.exportFailed }
            actual.append(contentsOf: buffer.prefix(count))
        }
        let after = try status(file, error: .exportFailed)
        var current = stat()
        guard fstatat(directory.raw, name, &current, AT_SYMLINK_NOFOLLOW) == 0,
              unchanged(before, after), unchanged(after, current), actual == expected else {
            throw RecordingLibraryError.exportFailed
        }
    }

    private static func write(_ bytes: Data, to file: FileDescriptor) throws {
        try bytes.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let count = Darwin.write(file.raw, buffer.baseAddress!.advanced(by: offset), buffer.count - offset)
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { throw FileFailure() }
                offset += count
            }
        }
    }

    private static func hex(_ digest: SHA256.Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }
}

private struct FileFailure: Error {}

private final class FileDescriptor {
    let raw: Int32
    init(_ raw: Int32) { self.raw = raw }
    deinit { close(raw) }
}
extension RecordingLibrary {
    private static let maximumScreenVideoBytes: Int64 = 64 * 1_048_576
    private static let pendingScreenDirectory = "PendingScreenVideos"
    private static let screenVideoFilename = "original.mov"

    /// Reserve private storage before handing the path to a movie writer. The writer must
    /// create the movie, stop, and close it before completing or releasing this draft.
    public func beginScreenVideoSegment(sessionID: UUID, segmentIndex: Int, source: ScreenVideoSource,
                                        offsetSeconds: Double, audioSource: ScreenVideoAudioSource? = nil,
                                        userConfirmedAt: Date? = nil,
                                        applicationBundleIdentifier: String? = nil,
                                        microphoneDeviceUID: String? = nil, audioOnly: Bool = false) throws -> ScreenVideoSegmentDraft {
        try Task.checkCancellation()
        let draft = ScreenVideoSegmentDraft(version: audioOnly ? 6 : audioSource?.draftVersion ?? 1, id: UUID(), sessionID: sessionID,
            segmentIndex: segmentIndex, source: source, preparedAt: Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970)),
            offsetSeconds: offsetSeconds, audioSource: audioSource,
            userConfirmedAt: userConfirmedAt.map { Date(timeIntervalSince1970: floor($0.timeIntervalSince1970)) },
            applicationBundleIdentifier: applicationBundleIdentifier, microphoneDeviceUID: microphoneDeviceUID, audioOnly: audioOnly)
        guard draft.isValid else { throw RecordingLibraryError.invalidManifest }
        let directory = try libraryDirectory()
        let pendingName = Self.pendingScreenDirectory
        guard mkdirat(directory.raw, pendingName, 0o700) == 0 || errno == EEXIST else { throw FileFailure() }
        let pending = try Self.openDirectory(pendingName, inside: directory)
        guard fchmod(pending.raw, 0o700) == 0 else { throw FileFailure() }

        let name = draft.id.uuidString
        guard mkdirat(pending.raw, name, 0o700) == 0 else { throw FileFailure() }
        let segment = try Self.openDirectory(name, inside: pending)
        guard flock(segment.raw, LOCK_EX | LOCK_NB) == 0 else { throw RecordingLibraryError.captureInUse }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let metadata = try Self.createFile("capture.json", inside: segment)
        try Self.write(try encoder.encode(draft), to: metadata)
        guard fsync(metadata.raw) == 0, fsync(segment.raw) == 0, fsync(pending.raw) == 0,
              fsync(directory.raw) == 0 else { throw FileFailure() }
        screenVideoLeases[draft.id] = segment
        return draft
    }

    public func screenVideoSegmentURL(for id: UUID) throws -> URL {
        guard let segment = screenVideoLeases[id], !finishingScreenVideos.contains(id) else {
            throw RecordingLibraryError.captureInUse
        }
        let library = try libraryDirectory()
        let pending = try Self.openDirectory(Self.pendingScreenDirectory, inside: library)
        try Self.requireScreenDirectory(named: id.uuidString, in: pending, matches: segment)
        return root.appendingPathComponent(Self.pendingScreenDirectory, isDirectory: true)
            .appendingPathComponent(id.uuidString, isDirectory: true).appendingPathComponent(Self.screenVideoFilename)
    }

    /// Release the writer's lock after stopping its output. A caller that never started the
    /// native recorder can ask to remove a draft that contains only its generated metadata.
    public func releaseScreenVideoSegment(_ id: UUID, discardUnused: Bool = false) {
        guard !finishingScreenVideos.contains(id), let lease = screenVideoLeases.removeValue(forKey: id) else { return }
        defer { Self.unlockCaptureDirectory(lease) }
        if discardUnused { try? removeUnusedScreenVideoSegment(id, lease: lease) }
    }

    private func removeUnusedScreenVideoSegment(_ id: UUID, lease: FileDescriptor) throws {
        let directory = try libraryDirectory()
        let pending = try Self.openDirectory(Self.pendingScreenDirectory, inside: directory)
        let contents = try Self.openDirectory(".", inside: lease)
        let (entries, truncated) = try Self.boundedDirectoryEntries(contents, limit: 1)
        guard !truncated, entries == ["capture.json"] else { return }
        let name = id.uuidString
        try Self.requireScreenDirectory(named: Self.pendingScreenDirectory, in: directory, matches: pending)
        try Self.requireScreenDirectory(named: name, in: pending, matches: lease)
        guard unlinkat(lease.raw, "capture.json", 0) == 0 else { return }
        if unlinkat(pending.raw, name, AT_REMOVEDIR) == 0 { _ = fsync(pending.raw) }
    }

    /// Publish a finalized movie by moving the complete locked directory into Sessions. An
    /// unfinished or invalid movie stays pending for inspection. A repeat reads the accepted
    /// original and verifies its digest without publishing a duplicate.
    public func finishScreenVideoSegment(_ id: UUID, recovered: Bool = false,
                                         observedFrames: ScreenVideoOrigin.ObservedFrames? = nil,
                                         observedAudio: ScreenVideoOrigin.ObservedFrames? = nil,
                                         observedMicrophone: ScreenVideoOrigin.ObservedFrames? = nil) async throws -> Recording {
        guard !finishingScreenVideos.contains(id), !recovered || screenVideoLeases[id] == nil else {
            throw RecordingLibraryError.captureInUse
        }
        try Task.checkCancellation()
        let directory = try libraryDirectory()
        let sessions = try Self.openDirectory("Sessions", inside: directory)
        let name = id.uuidString
        var existing = stat()
        if fstatat(sessions.raw, name, &existing, AT_SYMLINK_NOFOLLOW) == 0 {
            let session = try Self.openDirectory(name, inside: sessions)
            let recording = try Self.readManifest(in: session, sessionName: name)
            guard recording.screenVideo != nil else { throw RecordingLibraryError.invalidManifest }
            _ = try verifiedOriginalURL(for: id, expectedSHA256: recording.sha256)
            guard fsync(sessions.raw) == 0, fsync(directory.raw) == 0 else {
                throw RecordingLibraryError.commitDurabilityUncertain(id)
            }
            return recording
        }
        guard errno == ENOENT else { throw RecordingLibraryError.libraryUnavailable }
        let pending = try Self.openDirectory(Self.pendingScreenDirectory, inside: directory)
        let segment: FileDescriptor
        if let lease = screenVideoLeases[id] {
            segment = lease
        } else {
            guard recovered else { throw RecordingLibraryError.captureInUse }
            segment = try Self.lockScreenDirectory(named: name, in: pending)
        }
        finishingScreenVideos.insert(id)
        defer {
            finishingScreenVideos.remove(id)
            screenVideoLeases.removeValue(forKey: id)
            Self.unlockCaptureDirectory(segment)
        }

        try Self.requireScreenDirectory(named: name, in: pending, matches: segment)
        let draft = try Self.readScreenDraft(id, in: segment)
        let filename = Self.screenVideoFilename
        let raw = openat(segment.raw, filename, O_RDWR | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard raw >= 0 else { throw RecordingLibraryError.sourceUnavailable }
        let movie = FileDescriptor(raw)
        let observed = try Self.status(movie, error: .sourceUnavailable)
        guard observed.st_mode & S_IFMT == S_IFREG, (1...Self.maximumScreenVideoBytes).contains(observed.st_size),
              observed.st_nlink == 1, observed.st_uid == geteuid(),
              fchmod(movie.raw, 0o600) == 0 else { throw RecordingLibraryError.invalidSource }
        let before = try Self.status(movie, error: .sourceUnavailable)
        let url = root.appendingPathComponent(Self.pendingScreenDirectory, isDirectory: true)
            .appendingPathComponent(name, isDirectory: true).appendingPathComponent(filename)

        var pathEntry = stat()
        guard lstat(url.path, &pathEntry) == 0, Self.unchanged(before, pathEntry) else { throw RecordingLibraryError.sourceChanged }
        let asset = AVURLAsset(url: url, options: [AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue])
        let duration = try await asset.load(.duration).seconds
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        let allTracks = try await asset.load(.tracks)
        let playable = try await asset.load(.isPlayable)
        let protected = try await asset.load(.hasProtectedContent)
        let expectedVideoTracks = draft.includesVideo ? 1 : 0
        guard videoTracks.count == expectedVideoTracks, playable, !protected else {
            throw RecordingLibraryError.invalidSource
        }
        let audioTrackRange: ScreenVideoOrigin.TrackRange?
        var isolatedAudioTracks: [ScreenVideoOrigin.IsolatedAudioTrack]?
        switch draft.audioSource {
        case nil:
            guard allTracks.count == 1 else { throw RecordingLibraryError.invalidSource }
            audioTrackRange = nil
        case .system, .application:
            let audio = try await asset.loadTracks(withMediaType: .audio)
            guard let systemTrack = audio.first, audio.count == 1, allTracks.count == 2 else {
                throw RecordingLibraryError.invalidSource
            }
            audioTrackRange = try await screenVideoTrackRange(systemTrack)
        case .systemAndMicrophone, .applicationAndMicrophone:
            let audio = try await asset.loadTracks(withMediaType: .audio)
            guard audio.count == 2, allTracks.count == expectedVideoTracks + 2 else { throw RecordingLibraryError.invalidSource }
            let videoID = videoTracks.first?.trackID
            var sources: [ScreenVideoOrigin.IsolatedAudioTrack] = []
            for item in audio {
                let identified = try await isolatedScreenAudioTrack(item)
                guard identified.trackID != videoID else { throw RecordingLibraryError.invalidSource }
                sources.append(identified)
            }
            isolatedAudioTracks = sources
            audioTrackRange = sources.first(where: { $0.role == draft.audioSource?.isolatedOutputRole })?.range
        }
        let trackRange: ScreenVideoOrigin.TrackRange?
        if let track = videoTracks.first {
            trackRange = try? await screenVideoTrackRange(track)
        } else {
            trackRange = nil
        }
        guard lstat(url.path, &pathEntry) == 0, Self.unchanged(before, pathEntry) else { throw RecordingLibraryError.sourceChanged }
        let videoTiming = draft.includesVideo ? observedFrames.flatMap { $0.firstOffsetSeconds >= draft.offsetSeconds ? $0 : nil } : nil
        let audioTiming = observedAudio.flatMap { draft.audioSource != nil && $0.firstOffsetSeconds >= draft.offsetSeconds ? $0 : nil }
        let microphoneTiming = observedMicrophone.flatMap {
            draft.audioSource?.isolatedOutputRole != nil && $0.firstOffsetSeconds >= draft.offsetSeconds ? $0 : nil
        }
        let origin = ScreenVideoOrigin(segment: draft, durationSeconds: duration, recovered: recovered,
                                       trackRange: trackRange, audioTrackRange: audioTrackRange,
                                       observedFrames: videoTiming, observedAudio: audioTiming, observedMicrophone: microphoneTiming,
                                       isolatedAudioTracks: isolatedAudioTracks)
        guard origin.isValid else { throw RecordingLibraryError.invalidSource }

        let ownedPath = try Self.openSource(filename, inside: segment)
        guard try Self.unchanged(before, Self.status(ownedPath, error: .sourceChanged)) else {
            throw RecordingLibraryError.sourceChanged
        }
        var hash = SHA256()
        var total: Int64 = 0
        var buffer = [UInt8](repeating: 0, count: Self.chunkSize)
        while true {
            try Task.checkCancellation()
            let count = try Self.read(movie, into: &buffer, error: .sourceUnavailable)
            if count == 0 { break }
            total += Int64(count)
            guard total <= before.st_size else { throw RecordingLibraryError.sourceChanged }
            hash.update(data: Data(buffer.prefix(count)))
        }
        let after = try Self.status(movie, error: .sourceUnavailable)
        var entry = stat()
        guard total == before.st_size, Self.unchanged(before, after),
              fstatat(segment.raw, filename, &entry, AT_SYMLINK_NOFOLLOW) == 0,
              Self.unchanged(after, entry), fsync(movie.raw) == 0 else { throw RecordingLibraryError.sourceChanged }

        let captureName = draft.includesVideo ? "Screen video" : "Audio capture"
        let recording = Recording(id: id, title: "\(captureName) · \(draft.sessionID.uuidString.prefix(8)) · segment \(draft.segmentIndex + 1)",
            importedAt: Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970)), originalFilename: "\(captureName.capitalized).mov",
            storedFilename: filename, byteCount: total, sha256: Self.hex(hash.finalize()),
            contentType: UTType.quickTimeMovie.identifier, capture: nil, packageRestore: nil, screenVideo: origin)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let staging = ".manifest-\(UUID())"
        let manifest = try Self.createFile(staging, inside: segment)
        defer { _ = unlinkat(segment.raw, staging, 0) }
        try Self.write(try encoder.encode(Manifest(schemaVersion: Self.manifestVersion(for: recording), recording: recording)), to: manifest)
        guard fsync(manifest.raw) == 0, renameat(segment.raw, staging, segment.raw, "manifest.json") == 0,
              fsync(segment.raw) == 0 else { throw FileFailure() }
        try Task.checkCancellation()
        try Self.requireScreenDirectory(named: name, in: pending, matches: segment)
        try Self.requireScreenDirectory(named: Self.pendingScreenDirectory, in: directory, matches: pending)
        try Self.requireScreenDirectory(named: "Sessions", in: directory, matches: sessions)
        let currentRoot = try libraryDirectory()
        guard try Self.sameIdentity(Self.status(directory, error: .libraryUnavailable), Self.status(currentRoot, error: .libraryUnavailable)),
              fstatat(segment.raw, filename, &entry, AT_SYMLINK_NOFOLLOW) == 0,
              Self.unchanged(after, entry) else { throw RecordingLibraryError.sourceChanged }
        try requireUnfencedSource(id)
        guard renameatx_np(pending.raw, name, sessions.raw, name, UInt32(RENAME_EXCL)) == 0 else { throw FileFailure() }
        guard fsync(sessions.raw) == 0, fsync(pending.raw) == 0, fsync(directory.raw) == 0 else {
            throw RecordingLibraryError.commitDurabilityUncertain(id)
        }
        return recording
    }

    private func screenVideoTrackRange(_ track: AVAssetTrack) async throws -> ScreenVideoOrigin.TrackRange {
        let timeRange = try await track.load(.timeRange)
        let range = ScreenVideoOrigin.TrackRange(startSeconds: timeRange.start.seconds,
                                                 durationSeconds: timeRange.duration.seconds)
        guard range.isValid else { throw RecordingLibraryError.invalidSource }
        return range
    }

    private func isolatedScreenAudioTrack(_ track: AVAssetTrack) async throws -> ScreenVideoOrigin.IsolatedAudioTrack {
        let metadata = try await track.load(.commonMetadata)
        let titles = AVMetadataItem.metadataItems(from: metadata, filteredByIdentifier: .commonIdentifierTitle)
        guard titles.count == 1, let title = titles.first, let name = try await title.load(.stringValue),
              let role = ScreenVideoOrigin.IsolatedAudioTrack.Role(rawValue: name) else { throw RecordingLibraryError.invalidSource }
        let range = try await screenVideoTrackRange(track)
        return .init(role: role, trackID: track.trackID, range: range)
    }

    private static func requireScreenDirectory(named name: String, in parent: FileDescriptor, matches opened: FileDescriptor) throws {
        let held = try status(opened, error: .sourceChanged)
        var current = stat()
        guard fstatat(parent.raw, name, &current, AT_SYMLINK_NOFOLLOW) == 0,
              sameIdentity(held, current) else { throw RecordingLibraryError.sourceChanged }
    }

    private static func lockScreenDirectory(named name: String, in pending: FileDescriptor) throws -> FileDescriptor {
        let segment = try openDirectory(name, inside: pending)
        guard flock(segment.raw, LOCK_EX | LOCK_NB) == 0 else { throw RecordingLibraryError.captureInUse }
        return segment
    }

    private static func readScreenDraft(_ id: UUID, in segment: FileDescriptor) throws -> ScreenVideoSegmentDraft {
        let file = try openSource("capture.json", inside: segment)
        let size = try status(file, error: .invalidManifest).st_size
        guard size > 0, size <= Int64(maximumManifestSize) else { throw RecordingLibraryError.invalidManifest }
        var bytes = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = try read(file, into: &buffer, error: .invalidManifest)
            if n == 0 { break }
            guard bytes.count + n <= maximumManifestSize else { throw RecordingLibraryError.invalidManifest }
            bytes.append(contentsOf: buffer.prefix(n))
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let draft = try decoder.decode(ScreenVideoSegmentDraft.self, from: bytes)
        guard draft.id == id, draft.isValid else { throw RecordingLibraryError.invalidManifest }
        return draft
    }

    private func pendingScreenVideoSegments() throws -> (ids: [UUID], issues: [LibraryIssue]) {
        let directory = try libraryDirectory()
        var entry = stat()
        let pendingName = Self.pendingScreenDirectory
        if fstatat(directory.raw, pendingName, &entry, AT_SYMLINK_NOFOLLOW) != 0 {
            guard errno == ENOENT else { throw RecordingLibraryError.libraryUnavailable }
            return ([], [])
        }
        let pending = try Self.openDirectory(pendingName, inside: directory)
        var ids: [UUID] = []
        var issues: [LibraryIssue] = []
        for name in try Self.directoryEntries(pending).sorted() where !name.hasPrefix(".") {
            try Task.checkCancellation()
            do {
                guard let id = UUID(uuidString: name), id.uuidString == name else {
                    throw RecordingLibraryError.invalidManifest
                }
                guard screenVideoLeases[id] == nil, !finishingScreenVideos.contains(id) else { continue }
                let segment = try Self.lockScreenDirectory(named: name, in: pending)
                defer { Self.unlockCaptureDirectory(segment) }
                _ = try Self.readScreenDraft(id, in: segment)
                ids.append(id)
            } catch RecordingLibraryError.captureInUse {
                continue
            } catch {
                issues.append(LibraryIssue(id: "pending-screen-\(name)", message: "A pending screen video's metadata could not be read. Its files remain in the library."))
            }
        }
        return (ids, issues)
    }
}
