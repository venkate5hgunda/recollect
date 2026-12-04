import Darwin
import Foundation
import GRDB

/// Authoritative queued-job records, separate from the rebuildable library catalog.
/// This foundation does not dispatch jobs or establish permission to process data.
public actor JobStore {
    private let database: DatabaseQueue

    public init(root: URL) throws {
        guard root.isFileURL else { throw JobStoreError.unavailable }
        do {
            var rootPath = root.path
            while rootPath.count > 1 && rootPath.hasSuffix("/") { rootPath.removeLast() }
            let rootURL = URL(fileURLWithPath: rootPath, isDirectory: true)
            try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            let dir = Darwin.open(rootPath, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard dir >= 0 else { throw JobStoreError.unavailable }
            defer { close(dir) }
            var directory = stat()
            guard fstat(dir, &directory) == 0, directory.st_uid == geteuid(), directory.st_mode & 0o077 == 0 else {
                throw JobStoreError.unavailable
            }
            var newFile = true
            var fd = openat(dir, "jobs.sqlite", O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC, 0o600)
            if fd < 0 && errno == EEXIST {
                newFile = false
                fd = openat(dir, "jobs.sqlite", O_RDWR | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            }
            guard fd >= 0 else { throw JobStoreError.unavailable }
            defer { close(fd) }
            var file = stat()
            guard fstat(fd, &file) == 0, file.st_mode & S_IFMT == S_IFREG,
                  file.st_nlink == 1, file.st_uid == geteuid(), file.st_mode & 0o077 == 0 else {
                throw JobStoreError.unavailable
            }
            for suffix in ["-journal", "-wal", "-shm"] {
                var sidecar = stat()
                let result = fstatat(dir, "jobs.sqlite\(suffix)", &sidecar, AT_SYMLINK_NOFOLLOW)
                // A new database must not adopt a pre-existing journal from another store.
                guard result == 0 ? (!newFile && sidecar.st_mode & S_IFMT == S_IFREG && sidecar.st_nlink == 1 &&
                                      sidecar.st_uid == geteuid() && sidecar.st_mode & 0o077 == 0) : errno == ENOENT else {
                    throw JobStoreError.unavailable
                }
            }
            // Persist the database directory entry before reporting a successful store open.
            guard fsync(dir) == 0 else { throw JobStoreError.unavailable }
            var configuration = Configuration()
            configuration.busyMode = .timeout(5)
            let queue = try DatabaseQueue(path: rootURL.appendingPathComponent("jobs.sqlite").path,
                                          configuration: configuration)
            try queue.writeWithoutTransaction { db in try db.execute(sql: "PRAGMA synchronous = FULL") }
            let versions = try queue.read { db in
                (try Int.fetchOne(db, sql: "PRAGMA application_id"), try Int.fetchOne(db, sql: "PRAGMA user_version"))
            }
            // Unknown or interrupted databases are preserved for inspection, never adopted or reset.
            guard newFile ? (versions.0 == 0 && versions.1 == 0) : (versions.0 == 0x52434A42 && versions.1 == 1) else {
                throw JobStoreError.unavailable
            }
            var migrator = DatabaseMigrator()
            migrator.registerMigration("jobs-v1") { db in
                try db.execute(sql: """
                    PRAGMA application_id = 0x52434A42;
                    PRAGMA user_version = 1;
                    CREATE TABLE jobs (
                        sequence INTEGER PRIMARY KEY AUTOINCREMENT,
                        id TEXT UNIQUE NOT NULL,
                        fingerprint TEXT UNIQUE NOT NULL,
                        identity BLOB NOT NULL,
                        state TEXT NOT NULL CHECK (state = 'queued'),
                        createdAt DOUBLE NOT NULL
                    );
                    """)
            }
            try migrator.migrate(queue)
            database = queue
        } catch {
            throw JobStoreError.unavailable
        }
    }

    /// Persist a request once per complete identity. This does not validate current policy,
    /// acquire a lease, start processing, or authorize a provider or account.
    public func enqueue(_ identity: JobIdentity) throws -> QueuedJob {
        let fingerprint = try identity.fingerprint()
        let encoded = try JSONEncoder().encode(identity)
        guard encoded.count <= 65_536 else { throw JobStoreError.invalidIdentity }
        let id = UUID()
        let createdAt = Date().timeIntervalSince1970
        do {
            return try database.write { db in
                try db.execute(sql: "INSERT OR IGNORE INTO jobs (id, fingerprint, identity, state, createdAt) VALUES (?, ?, ?, 'queued', ?)",
                               arguments: [id.uuidString, fingerprint, encoded, createdAt])
                guard let row = try Row.fetchOne(db, sql: "SELECT sequence, id, fingerprint, identity, state, createdAt FROM jobs WHERE fingerprint = ?",
                                                 arguments: [fingerprint]) else { throw JobStoreError.invalidRecord }
                let job = try Self.decode(row)
                guard job.identity == identity else { throw JobStoreError.invalidRecord }
                return job
            }
        } catch let error as JobStoreError { throw error }
        catch { throw JobStoreError.unavailable }
    }

    /// Read bounded pages in insertion order. Invalid rows fail visibly and are never removed.
    public func queuedJobs(after cursor: Int64 = 0, limit: Int = 100) throws -> QueuedJobsPage {
        guard cursor >= 0, (1...1_000).contains(limit) else { throw JobStoreError.invalidQuery }
        do {
            return try database.read { db in
                let rows = try Row.fetchAll(db, sql: "SELECT sequence, id, fingerprint, identity, state, createdAt FROM jobs WHERE sequence > ? ORDER BY sequence LIMIT ?",
                                            arguments: [cursor, limit + 1])
                let jobs = try rows.prefix(limit).map(Self.decode)
                return QueuedJobsPage(jobs: jobs, nextCursor: jobs.last?.sequence ?? cursor, hasMore: rows.count > limit)
            }
        } catch let error as JobStoreError { throw error }
        catch { throw JobStoreError.unavailable }
    }

    private static func decode(_ row: Row) throws -> QueuedJob {
        do {
            let idText = try row.decode(String.self, forColumn: "id")
            let sequence = try row.decode(Int64.self, forColumn: "sequence")
            let state = try row.decode(String.self, forColumn: "state")
            let fingerprint = try row.decode(String.self, forColumn: "fingerprint")
            let data = try row.decode(Data.self, forColumn: "identity")
            let time = try row.decode(Double.self, forColumn: "createdAt")
            guard let id = UUID(uuidString: idText), sequence > 0, state == "queued", data.count <= 65_536, time.isFinite,
                  let identity = try? JSONDecoder().decode(JobIdentity.self, from: data),
                  (try? identity.fingerprint()) == fingerprint else { throw JobStoreError.invalidRecord }
            return QueuedJob(id: id, sequence: sequence, identity: identity, createdAt: Date(timeIntervalSince1970: time))
        } catch { throw JobStoreError.invalidRecord }
    }
}
