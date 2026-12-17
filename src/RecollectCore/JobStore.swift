import CryptoKit
import Darwin
import Foundation
import GRDB

/// Authoritative job records, separate from the rebuildable library catalog.
/// A lease only fences database ownership; it does not dispatch or authorize processing.
public actor JobStore {
    private let database: DatabaseQueue
    private let root: URL
    private let binding: JobStoreBinding
    private var bindingInvalidated = false
    private let clock: @Sendable () -> Date

    public init(root: URL) throws {
        let opened = try Self.open(root: root)
        self.root = root.standardizedFileURL
        database = opened.database
        binding = opened.binding
        clock = { Date() }
    }

    /// Internal injection keeps expiration tests deterministic without exposing clock control to callers.
    init(root: URL, clock: @escaping @Sendable () -> Date) throws {
        let opened = try Self.open(root: root)
        self.root = root.standardizedFileURL
        database = opened.database
        binding = opened.binding
        self.clock = clock
    }

    private static let openingLocks = JobStoreOpenLocks()

    private static func open(root: URL) throws -> (database: DatabaseQueue, binding: JobStoreBinding) {
        guard root.isFileURL else { throw JobStoreError.unavailable }
        // Serialize opens of the same path until creation and migration finish. Existing files
        // are inspected without opening and closing an unrelated database descriptor.
        return try openingLocks.withLock(for: root.standardizedFileURL.path) { try openLocked(root: root) }
    }

    private static func openLocked(root: URL) throws -> (database: DatabaseQueue, binding: JobStoreBinding) {
        guard root.isFileURL else { throw JobStoreError.unavailable }
        do {
            var rootPath = root.path
            while rootPath.count > 1 && rootPath.hasSuffix("/") { rootPath.removeLast() }
            let rootURL = URL(fileURLWithPath: rootPath, isDirectory: true)
            try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            let dir = Darwin.open(rootPath, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard dir >= 0 else { throw JobStoreError.unavailable }
            let heldDirectory = JobArtifactDescriptor(dir)
            var directory = stat()
            guard fstat(dir, &directory) == 0, directory.st_uid == geteuid(), directory.st_mode & 0o077 == 0 else {
                throw JobStoreError.unavailable
            }
            let inspected = try inspectOrCreateDatabase(in: dir)
            let newFile = inspected.newFile
            let file = inspected.status
            guard file.st_mode & S_IFMT == S_IFREG, file.st_nlink == 1,
                  file.st_uid == geteuid(), file.st_mode & 0o077 == 0 else {
                throw JobStoreError.unavailable
            }
            let binding = JobStoreBinding(directory: heldDirectory, databaseDevice: file.st_dev, databaseInode: file.st_ino)
            guard bindingMatches(rootPath: rootPath, binding: binding) else { throw JobStoreError.unavailable }
            try validateDatabaseSidecars(in: dir, allowExisting: !newFile)
            // Persist the database directory entry before reporting a successful store open.
            guard fsync(dir) == 0 else { throw JobStoreError.unavailable }
            var configuration = Configuration()
            configuration.busyMode = .timeout(5)
            let queue = try DatabaseQueue(path: rootURL.appendingPathComponent("jobs.sqlite").path,
                                          configuration: configuration)
            try queue.writeWithoutTransaction { db in try db.execute(sql: "PRAGMA synchronous = FULL") }
            guard bindingMatches(rootPath: rootPath, binding: binding) else { throw JobStoreError.unavailable }
            let versions = try queue.read { db in
                (try Int.fetchOne(db, sql: "PRAGMA application_id"), try Int.fetchOne(db, sql: "PRAGMA user_version"))
            }
            // Unknown or interrupted databases are preserved for inspection, never adopted or reset.
            guard newFile ? (versions.0 == 0 && versions.1 == 0) : (versions.0 == 0x52434A42 && [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17].contains(versions.1 ?? -1)) else {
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
            migrator.registerMigration("jobs-v2-leases") { db in
                try db.execute(sql: """
                    ALTER TABLE jobs RENAME TO jobs_v1;
                    CREATE TABLE jobs (
                        sequence INTEGER PRIMARY KEY AUTOINCREMENT,
                        id TEXT UNIQUE NOT NULL,
                        fingerprint TEXT UNIQUE NOT NULL,
                        identity BLOB NOT NULL,
                        state TEXT NOT NULL CHECK (state IN ('queued', 'running')),
                        createdAt DOUBLE NOT NULL,
                        generation INTEGER NOT NULL DEFAULT 0 CHECK (generation >= 0),
                        leaseToken TEXT,
                        leaseExpiresAt DOUBLE,
                        CHECK ((state = 'queued' AND leaseToken IS NULL AND leaseExpiresAt IS NULL) OR
                               (state = 'running' AND leaseToken IS NOT NULL AND leaseExpiresAt IS NOT NULL AND generation > 0))
                    );
                    INSERT INTO jobs (sequence, id, fingerprint, identity, state, createdAt, generation)
                        SELECT sequence, id, fingerprint, identity, state, createdAt, 0 FROM jobs_v1;
                    DROP TABLE jobs_v1;
                    CREATE TABLE lease_clock (
                        singleton INTEGER PRIMARY KEY CHECK (singleton = 1),
                        lastObserved DOUBLE NOT NULL
                    );
                    PRAGMA user_version = 2;
                    """)
            }
            migrator.registerMigration("jobs-v3-checkpoints") { db in
                try db.execute(sql: """
                    ALTER TABLE jobs ADD COLUMN checkpoint BLOB;
                    ALTER TABLE jobs ADD COLUMN checkpointRevision INTEGER NOT NULL DEFAULT 0 CHECK (checkpointRevision >= 0);
                    PRAGMA user_version = 3;
                    """)
            }
            migrator.registerMigration("jobs-v4-controls") { db in
                try db.execute(sql: """
                    ALTER TABLE jobs RENAME TO jobs_v3;
                    CREATE TABLE jobs (
                        sequence INTEGER PRIMARY KEY AUTOINCREMENT,
                        id TEXT UNIQUE NOT NULL,
                        fingerprint TEXT UNIQUE NOT NULL,
                        identity BLOB NOT NULL,
                        state TEXT NOT NULL CHECK (state IN ('queued', 'running', 'pause_requested', 'paused', 'cancelled')),
                        createdAt DOUBLE NOT NULL,
                        generation INTEGER NOT NULL DEFAULT 0 CHECK (generation >= 0),
                        leaseToken TEXT,
                        leaseExpiresAt DOUBLE,
                        checkpoint BLOB,
                        checkpointRevision INTEGER NOT NULL DEFAULT 0 CHECK (checkpointRevision >= 0),
                        CHECK ((state IN ('queued', 'paused', 'cancelled') AND leaseToken IS NULL AND leaseExpiresAt IS NULL) OR
                               (state IN ('running', 'pause_requested') AND leaseToken IS NOT NULL AND leaseExpiresAt IS NOT NULL AND generation > 0))
                    );
                    INSERT INTO jobs (sequence, id, fingerprint, identity, state, createdAt, generation,
                                      leaseToken, leaseExpiresAt, checkpoint, checkpointRevision)
                        SELECT sequence, id, fingerprint, identity, state, createdAt, generation,
                               leaseToken, leaseExpiresAt, checkpoint, checkpointRevision FROM jobs_v3;
                    DROP TABLE jobs_v3;
                    PRAGMA user_version = 4;
                    """)
            }
            migrator.registerMigration("jobs-v5-waits") { db in
                try db.execute(sql: """
                    ALTER TABLE jobs RENAME TO jobs_v4;
                    CREATE TABLE jobs (
                        sequence INTEGER PRIMARY KEY AUTOINCREMENT,
                        id TEXT UNIQUE NOT NULL,
                        fingerprint TEXT UNIQUE NOT NULL,
                        identity BLOB NOT NULL,
                        state TEXT NOT NULL CHECK (state IN ('queued', 'running', 'pause_requested', 'paused', 'cancelled',
                            'waiting_for_resource', 'waiting_for_network', 'waiting_for_model')),
                        createdAt DOUBLE NOT NULL,
                        generation INTEGER NOT NULL DEFAULT 0 CHECK (generation >= 0),
                        leaseToken TEXT,
                        leaseExpiresAt DOUBLE,
                        checkpoint BLOB,
                        checkpointRevision INTEGER NOT NULL DEFAULT 0 CHECK (checkpointRevision >= 0),
                        CHECK ((state IN ('queued', 'paused', 'cancelled', 'waiting_for_resource', 'waiting_for_network', 'waiting_for_model')
                                  AND leaseToken IS NULL AND leaseExpiresAt IS NULL) OR
                               (state IN ('running', 'pause_requested') AND leaseToken IS NOT NULL AND leaseExpiresAt IS NOT NULL AND generation > 0))
                    );
                    INSERT INTO jobs (sequence, id, fingerprint, identity, state, createdAt, generation,
                                      leaseToken, leaseExpiresAt, checkpoint, checkpointRevision)
                        SELECT sequence, id, fingerprint, identity, state, createdAt, generation,
                               leaseToken, leaseExpiresAt, checkpoint, checkpointRevision FROM jobs_v4;
                    DROP TABLE jobs_v4;
                    PRAGMA user_version = 5;
                    """)
            }
            migrator.registerMigration("jobs-v6-wait-index") { db in
                try db.execute(sql: """
                    CREATE INDEX jobs_state_sequence ON jobs(state, sequence);
                    PRAGMA user_version = 6;
                    """)
            }
            migrator.registerMigration("jobs-v7-retries") { db in
                try db.execute(sql: """
                    ALTER TABLE jobs RENAME TO jobs_v6;
                    CREATE TABLE jobs (
                        sequence INTEGER PRIMARY KEY AUTOINCREMENT,
                        id TEXT UNIQUE NOT NULL, fingerprint TEXT UNIQUE NOT NULL,
                        identity BLOB NOT NULL,
                        state TEXT NOT NULL CHECK (state IN ('queued', 'running', 'pause_requested', 'paused',
                            'cancelled', 'waiting_for_resource', 'waiting_for_network', 'waiting_for_model',
                            'failed_retryable', 'failed_terminal')),
                        createdAt DOUBLE NOT NULL,
                        generation INTEGER NOT NULL DEFAULT 0 CHECK (generation >= 0),
                        leaseToken TEXT, leaseExpiresAt DOUBLE,
                        checkpoint BLOB, checkpointRevision INTEGER NOT NULL DEFAULT 0 CHECK (checkpointRevision >= 0),
                        failureCount INTEGER NOT NULL DEFAULT 0 CHECK (failureCount >= 0),
                        retryAt DOUBLE,
                        CHECK ((state IN ('queued', 'paused', 'cancelled', 'waiting_for_resource', 'waiting_for_network',
                                           'waiting_for_model', 'failed_retryable', 'failed_terminal')
                                AND leaseToken IS NULL AND leaseExpiresAt IS NULL) OR
                               (state IN ('running', 'pause_requested') AND leaseToken IS NOT NULL AND
                                leaseExpiresAt IS NOT NULL AND generation > 0)),
                        CHECK ((state = 'failed_retryable' AND retryAt IS NOT NULL AND failureCount > 0) OR
                               (state = 'paused' AND (retryAt IS NULL OR failureCount > 0)) OR
                               (state NOT IN ('failed_retryable', 'paused') AND retryAt IS NULL)),
                        CHECK (state != 'failed_terminal' OR failureCount > 0)
                    );
                    INSERT INTO jobs (sequence, id, fingerprint, identity, state, createdAt, generation,
                                      leaseToken, leaseExpiresAt, checkpoint, checkpointRevision)
                        SELECT sequence, id, fingerprint, identity, state, createdAt, generation,
                               leaseToken, leaseExpiresAt, checkpoint, checkpointRevision FROM jobs_v6;
                    DROP TABLE jobs_v6;
                    CREATE INDEX jobs_state_sequence ON jobs(state, sequence);
                    CREATE INDEX jobs_retry_due ON jobs(state, retryAt, sequence);
                    PRAGMA user_version = 7;
                    """)
            }
            migrator.registerMigration("jobs-v8-failure-reason") { db in
                try db.execute(sql: """
                    ALTER TABLE jobs ADD COLUMN failureReason TEXT CHECK (
                        failureReason IS NULL OR (failureCount > 0 AND failureReason IN
                            ('network_unavailable', 'rate_limited', 'authentication', 'unsupported_input',
                             'invalid_output', 'storage_unavailable')));
                    PRAGMA user_version = 8;
                    """)
            }
            migrator.registerMigration("jobs-v9-local-output") { db in
                try db.execute(sql: """
                    ALTER TABLE jobs RENAME TO jobs_v8;
                    CREATE TABLE jobs (
                        sequence INTEGER PRIMARY KEY AUTOINCREMENT,
                        id TEXT UNIQUE NOT NULL, fingerprint TEXT UNIQUE NOT NULL, identity BLOB NOT NULL,
                        state TEXT NOT NULL CHECK (state IN ('queued', 'running', 'pause_requested', 'paused',
                            'cancelled', 'waiting_for_resource', 'waiting_for_network', 'waiting_for_model',
                            'failed_retryable', 'failed_terminal', 'completed')),
                        createdAt DOUBLE NOT NULL, generation INTEGER NOT NULL DEFAULT 0 CHECK (generation >= 0),
                        leaseToken TEXT, leaseExpiresAt DOUBLE, checkpoint BLOB,
                        checkpointRevision INTEGER NOT NULL DEFAULT 0 CHECK (checkpointRevision >= 0),
                        failureCount INTEGER NOT NULL DEFAULT 0 CHECK (failureCount >= 0), retryAt DOUBLE,
                        failureReason TEXT CHECK (failureReason IS NULL OR (failureCount > 0 AND failureReason IN
                            ('network_unavailable', 'rate_limited', 'authentication', 'unsupported_input',
                             'invalid_output', 'storage_unavailable'))),
                        CHECK ((state IN ('queued', 'paused', 'cancelled', 'waiting_for_resource', 'waiting_for_network',
                                           'waiting_for_model', 'failed_retryable', 'failed_terminal', 'completed')
                                AND leaseToken IS NULL AND leaseExpiresAt IS NULL) OR
                               (state IN ('running', 'pause_requested') AND leaseToken IS NOT NULL AND
                                leaseExpiresAt IS NOT NULL AND generation > 0)),
                        CHECK ((state = 'failed_retryable' AND retryAt IS NOT NULL AND failureCount > 0) OR
                               (state = 'paused' AND (retryAt IS NULL OR failureCount > 0)) OR
                               (state NOT IN ('failed_retryable', 'paused') AND retryAt IS NULL)),
                        CHECK (state != 'failed_terminal' OR failureCount > 0),
                        CHECK (state != 'completed' OR generation > 0)
                    );
                    INSERT INTO jobs (sequence, id, fingerprint, identity, state, createdAt, generation,
                                      leaseToken, leaseExpiresAt, checkpoint, checkpointRevision, failureCount, retryAt, failureReason)
                        SELECT sequence, id, fingerprint, identity, state, createdAt, generation,
                               leaseToken, leaseExpiresAt, checkpoint, checkpointRevision, failureCount, retryAt, failureReason FROM jobs_v8;
                    DROP TABLE jobs_v8;
                    CREATE INDEX jobs_state_sequence ON jobs(state, sequence);
                    CREATE INDEX jobs_retry_due ON jobs(state, retryAt, sequence);
                    CREATE TABLE job_outputs (
                        jobID TEXT PRIMARY KEY NOT NULL, generation INTEGER NOT NULL CHECK (generation > 0),
                        fileName TEXT UNIQUE NOT NULL, format TEXT NOT NULL CHECK (format IN ('text', 'json')),
                        byteCount INTEGER NOT NULL CHECK (byteCount > 0 AND byteCount <= 1048576),
                        sha256 TEXT NOT NULL
                    );
                    PRAGMA user_version = 9;
                    """)
            }
            migrator.registerMigration("jobs-v10-lease-expiry-index") { db in
                try db.execute(sql: """
                    CREATE INDEX jobs_lease_expiry ON jobs(leaseExpiresAt, sequence)
                        WHERE state IN ('running', 'pause_requested');
                    PRAGMA user_version = 10;
                    """)
            }
            migrator.registerMigration("jobs-v11-manual-speech-approvals") { db in
                try db.execute(sql: """
                    CREATE TABLE speech_approvals (
                        jobID TEXT PRIMARY KEY NOT NULL, fingerprint TEXT NOT NULL,
                        approvalID TEXT UNIQUE NOT NULL, localeIdentifier TEXT NOT NULL,
                        approvedAt DOUBLE NOT NULL
                    );
                    PRAGMA user_version = 11;
                    """)
            }
            migrator.registerMigration("jobs-v12-speech-corrections") { db in
                try db.execute(sql: """
                    CREATE TABLE speech_corrections (
                        jobID TEXT NOT NULL, revision INTEGER NOT NULL CHECK (revision BETWEEN 1 AND 100),
                        artifactSHA256 TEXT NOT NULL, text BLOB NOT NULL, createdAt DOUBLE NOT NULL,
                        PRIMARY KEY (jobID, revision)
                    );
                    PRAGMA user_version = 12;
                    """)
            }
            migrator.registerMigration("jobs-v13-speech-correction-heads") { db in
                try db.execute(sql: """
                    CREATE TABLE speech_correction_heads (
                        jobID TEXT PRIMARY KEY NOT NULL,
                        lastRevision INTEGER NOT NULL CHECK (lastRevision BETWEEN 0 AND 100),
                        baseRevision INTEGER NOT NULL CHECK (baseRevision BETWEEN 0 AND lastRevision)
                    );
                    INSERT INTO speech_correction_heads(jobID, lastRevision, baseRevision)
                    SELECT jobID, MAX(revision), 0 FROM speech_corrections GROUP BY jobID;
                    PRAGMA user_version = 13;
                    """)
            }
            migrator.registerMigration("jobs-v14-correction-deletion-generation") { db in
                try db.execute(sql: """
                    ALTER TABLE speech_correction_heads ADD COLUMN deletionGeneration INTEGER NOT NULL DEFAULT 0
                        CHECK (typeof(deletionGeneration) = 'integer' AND deletionGeneration >= 0);
                    CREATE TRIGGER correction_deletion_generation AFTER UPDATE OF baseRevision ON speech_correction_heads
                    WHEN NEW.baseRevision > OLD.baseRevision BEGIN
                        UPDATE speech_correction_heads SET deletionGeneration = deletionGeneration + 1 WHERE jobID = NEW.jobID;
                    END;
                    PRAGMA user_version = 14;
                    """)
            }
            migrator.registerMigration("jobs-v15-source-deletion-fences") { db in
                // Triggers also apply to an older process with this database already open.
                // They do not stop inference already underway or protect reads by old binaries.
                let newJobMatches = """
                    EXISTS (SELECT 1 FROM source_deletion_fences AS f,
                            json_each(CAST(NEW.identity AS TEXT), '$.inputs') AS i
                            WHERE lower(json_extract(i.value, '$.assetID')) = f.assetID)
                    """
                let referencedJobMatches = """
                    EXISTS (SELECT 1 FROM jobs AS j, source_deletion_fences AS f,
                            json_each(CAST(j.identity AS TEXT), '$.inputs') AS i
                            WHERE j.id = NEW.jobID AND lower(json_extract(i.value, '$.assetID')) = f.assetID)
                    """
                try db.execute(sql: """
                    CREATE TABLE source_deletion_fences (
                        assetID TEXT PRIMARY KEY NOT NULL CHECK (length(assetID) = 36 AND assetID = lower(assetID)),
                        sha256 TEXT NOT NULL CHECK (length(sha256) = 64 AND sha256 NOT GLOB '*[^0-9a-f]*'),
                        createdAt DOUBLE NOT NULL
                    );
                    CREATE TRIGGER source_fence_job_insert BEFORE INSERT ON jobs
                    WHEN CASE WHEN EXISTS (SELECT 1 FROM source_deletion_fences) THEN \(newJobMatches) ELSE 0 END
                    BEGIN SELECT RAISE(ABORT, 'source fenced'); END;
                    CREATE TRIGGER source_fence_job_update BEFORE UPDATE ON jobs
                    WHEN CASE WHEN NEW.state IN ('running', 'pause_requested', 'completed') AND
                                   EXISTS (SELECT 1 FROM source_deletion_fences) THEN \(newJobMatches) ELSE 0 END
                    BEGIN SELECT RAISE(ABORT, 'source fenced'); END;
                    CREATE TRIGGER source_fence_output_insert BEFORE INSERT ON job_outputs
                    WHEN CASE WHEN EXISTS (SELECT 1 FROM source_deletion_fences) THEN \(referencedJobMatches) ELSE 0 END
                    BEGIN SELECT RAISE(ABORT, 'source fenced'); END;
                    CREATE TRIGGER source_fence_approval_insert BEFORE INSERT ON speech_approvals
                    WHEN CASE WHEN EXISTS (SELECT 1 FROM source_deletion_fences) THEN \(referencedJobMatches) ELSE 0 END
                    BEGIN SELECT RAISE(ABORT, 'source fenced'); END;
                    CREATE TRIGGER source_fence_correction_insert BEFORE INSERT ON speech_corrections
                    WHEN CASE WHEN EXISTS (SELECT 1 FROM source_deletion_fences) THEN \(referencedJobMatches) ELSE 0 END
                    BEGIN SELECT RAISE(ABORT, 'source fenced'); END;
                    PRAGMA user_version = 15;
                    """)
            }
            migrator.registerMigration("jobs-v16-output-intents") { db in
                try db.execute(sql: """
                    CREATE TABLE job_output_intents (
                        fileName TEXT PRIMARY KEY NOT NULL,
                        jobID TEXT NOT NULL, generation INTEGER NOT NULL CHECK (generation > 0),
                        identity BLOB NOT NULL, fingerprint TEXT NOT NULL,
                        device TEXT NOT NULL, inode TEXT NOT NULL,
                        format TEXT NOT NULL CHECK (format IN ('text', 'json')),
                        byteCount INTEGER NOT NULL CHECK (byteCount BETWEEN 1 AND 1048576),
                        sha256 TEXT NOT NULL
                    );
                    PRAGMA user_version = 16;
                    """)
            }
            migrator.registerMigration("jobs-v17-output-intent-index") { db in
                try db.execute(sql: """
                    CREATE INDEX job_output_intents_job_id ON job_output_intents(jobID);
                    PRAGMA user_version = 17;
                    """)
            }
            try migrator.migrate(queue)
            guard bindingMatches(rootPath: rootPath, binding: binding) else { throw JobStoreError.unavailable }
            return (queue, binding)
        } catch {
            throw JobStoreError.unavailable
        }
    }

    private static func validateDatabaseSidecars(in directory: Int32, allowExisting: Bool) throws {
        for suffix in ["-journal", "-wal", "-shm"] {
            var sidecar = stat()
            let result = fstatat(directory, "jobs.sqlite\(suffix)", &sidecar, AT_SYMLINK_NOFOLLOW)
            // A new database must not adopt a pre-existing journal from another store.
            guard result == 0 ? (allowExisting && sidecar.st_mode & S_IFMT == S_IFREG && sidecar.st_nlink == 1 &&
                                  sidecar.st_uid == geteuid() && sidecar.st_mode & 0o077 == 0) : errno == ENOENT else {
                throw JobStoreError.unavailable
            }
        }
    }

    /// Independent library readers can observe fences without creating or migrating a job database.
    /// An absent Jobs directory is a library that has never opened its job store. An existing but
    /// unreadable or unrecognized store cannot establish that a recording is safe to access.
    static func readSourceDeletionFences(at root: URL, for assetIDs: Set<UUID>? = nil) throws -> [JobInput] {
        try openingLocks.withLock(for: root.standardizedFileURL.path) {
            try readSourceDeletionFencesFromExistingStore(at: root, for: assetIDs)
        }
    }

    private static func readSourceDeletionFencesFromExistingStore(at root: URL, for assetIDs: Set<UUID>?) throws -> [JobInput] {
        try Task.checkCancellation()
        var path = root.standardizedFileURL.path
        while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
        let dir = Darwin.open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        if dir < 0, errno == ENOENT { return [] }
        guard dir >= 0 else { throw JobStoreError.unavailable }
        let heldDirectory = JobArtifactDescriptor(dir)
        var file = stat()
        guard fstatat(dir, "jobs.sqlite", &file, AT_SYMLINK_NOFOLLOW) == 0 else { throw JobStoreError.unavailable }
        let binding = JobStoreBinding(directory: heldDirectory, databaseDevice: file.st_dev, databaseInode: file.st_ino)
        guard bindingMatches(rootPath: path, binding: binding) else { throw JobStoreError.unavailable }
        try validateDatabaseSidecars(in: dir, allowExisting: true)
        var configuration = Configuration()
        configuration.readonly = true
        configuration.busyMode = .timeout(5)
        let queue = try DatabaseQueue(path: root.appendingPathComponent("jobs.sqlite").path, configuration: configuration)
        guard bindingMatches(rootPath: path, binding: binding) else { throw JobStoreError.storeChanged }
        let fences = try queue.read { db in
            let applicationID = try Int.fetchOne(db, sql: "PRAGMA application_id")
            let version = try Int.fetchOne(db, sql: "PRAGMA user_version") ?? -1
            guard applicationID == 0x52434A42, (1...17).contains(version) else { throw JobStoreError.unavailable }
            if version < 15 {
                guard try !db.tableExists("source_deletion_fences") else { throw JobStoreError.invalidRecord }
                return [JobInput]()
            }
            return try readSourceDeletionFences(in: db, for: assetIDs)
        }
        try Task.checkCancellation()
        guard bindingMatches(rootPath: path, binding: binding) else { throw JobStoreError.storeChanged }
        return fences
    }

    private static func readSourceDeletionFences(in db: Database, for assetIDs: Set<UUID>?) throws -> [JobInput] {
        var fences: [JobInput] = []
        func append(id: UUID, digest: String) throws {
            guard digest.utf8.count == 64,
                  digest.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
                throw JobStoreError.invalidRecord
            }
            fences.append(JobInput(assetID: id, sha256: digest))
        }
        if let assetIDs {
            let statement = try db.cachedStatement(sql: "SELECT sha256 FROM source_deletion_fences WHERE assetID = ?")
            for id in assetIDs {
                try Task.checkCancellation()
                if let digest = try String.fetchOne(statement, arguments: [id.uuidString.lowercased()]) {
                    try append(id: id, digest: digest)
                }
            }
        } else {
            let rows = try Row.fetchCursor(db, sql: "SELECT assetID, sha256 FROM source_deletion_fences ORDER BY assetID")
            while let row = try rows.next() {
                try Task.checkCancellation()
                let name: String = row["assetID"]
                guard let id = UUID(uuidString: name), id.uuidString.lowercased() == name else { throw JobStoreError.invalidRecord }
                try append(id: id, digest: row["sha256"])
            }
        }
        return fences
    }

    /// Inspect existing paths without opening and closing the database inode, since closing an
    /// unrelated descriptor can release this process's SQLite POSIX locks. New files require an
    /// exclusive creation descriptor, which closes before SQLite is opened by another JobStore.
    private static func inspectOrCreateDatabase(in directory: Int32) throws -> (newFile: Bool, status: stat) {
        var status = stat()
        if fstatat(directory, "jobs.sqlite", &status, AT_SYMLINK_NOFOLLOW) == 0 {
            return (false, status)
        }
        guard errno == ENOENT else { throw JobStoreError.unavailable }
        let fd = openat(directory, "jobs.sqlite", O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC, 0o600)
        if fd < 0 {
            guard errno == EEXIST,
                  fstatat(directory, "jobs.sqlite", &status, AT_SYMLINK_NOFOLLOW) == 0 else {
                throw JobStoreError.unavailable
            }
            return (false, status)
        }
        defer { close(fd) }
        guard fstat(fd, &status) == 0 else { throw JobStoreError.unavailable }
        return (true, status)
    }

    /// Persist a request once per complete identity. This does not validate current policy,
    /// acquire a lease, start processing, or authorize a provider or account.
    public func enqueue(_ identity: JobIdentity) throws -> RegisteredJob {
        try requireCurrentBinding()
        let fingerprint = try identity.fingerprint()
        let encoded = try JSONEncoder().encode(identity)
        guard encoded.count <= 65_536 else { throw JobStoreError.invalidIdentity }
        let id = UUID()
        let createdAt = Date().timeIntervalSince1970
        do {
            return try database.write { db in
                try db.execute(sql: "INSERT OR IGNORE INTO jobs (id, fingerprint, identity, state, createdAt) VALUES (?, ?, ?, 'queued', ?)",
                               arguments: [id.uuidString, fingerprint, encoded, createdAt])
                guard let row = try Row.fetchOne(db, sql: "SELECT sequence, id, fingerprint, identity, state, createdAt, generation, leaseToken, leaseExpiresAt, checkpoint, checkpointRevision, failureCount, retryAt, failureReason FROM jobs WHERE fingerprint = ?",
                                                 arguments: [fingerprint]) else { throw JobStoreError.invalidRecord }
                let job = try Self.decode(row)
                guard job.identity == identity else { throw JobStoreError.invalidRecord }
                return job
            }
        } catch let error as JobStoreError { throw error }
        catch { throw JobStoreError.unavailable }
    }

    /// Read the exact registered identity without creating or approving a job. Callers must
    /// independently enforce current scope and disclosure policy before using its metadata.
    func registeredJob(matching identity: JobIdentity) throws -> RegisteredJob? {
        try requireCurrentBinding()
        try Task.checkCancellation()
        let fingerprint = try identity.fingerprint()
        do {
            let job: RegisteredJob? = try database.read { db in
                guard let row = try Row.fetchOne(db, sql: """
                    SELECT sequence, id, fingerprint, identity, state, createdAt, generation, leaseToken,
                           leaseExpiresAt, checkpoint, checkpointRevision, failureCount, retryAt, failureReason
                    FROM jobs WHERE fingerprint = ?
                    """, arguments: [fingerprint]) else { return nil }
                let job = try Self.decode(row)
                guard job.identity == identity else { throw JobStoreError.invalidRecord }
                guard try !Self.hasFencedSource(db, identity: job.identity) else { return nil }
                return job
            }
            try Task.checkCancellation()
            try requireCurrentBinding()
            return job
        } catch let error as JobStoreError { throw error }
        catch is CancellationError { throw CancellationError() }
        catch { throw JobStoreError.unavailable }
    }

    /// Discover locale metadata for approved completed chunks belonging to one exact source and
    /// context. This is a bounded snapshot of database records, not permission to read output or
    /// proof that a file, source, full transcript or current policy remains available.
    public func savedSpeechLocales(for source: JobInput, context: SpeechJobContext) throws -> SavedSpeechLocaleInventory {
        try savedSpeechLocales(for: source, context: context, maximumScannedJobs: 10_000)
    }

    func savedSpeechLocales(for source: JobInput, context: SpeechJobContext,
                            maximumScannedJobs: Int, maximumLocales: Int = 100) throws -> SavedSpeechLocaleInventory {
        guard (1...10_000).contains(maximumScannedJobs), (1...100).contains(maximumLocales), source.sha256.utf8.count == 64,
              source.sha256.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
            throw JobStoreError.invalidQuery
        }
        try requireCurrentBinding()
        try Task.checkCancellation()
        do {
            let inventory = try database.read { db in
                let rows = try Row.fetchCursor(db, sql: """
                    SELECT sequence, id, fingerprint, identity, state, createdAt, generation, leaseToken,
                           leaseExpiresAt, checkpoint, checkpointRevision, failureCount, retryAt, failureReason
                    FROM jobs ORDER BY sequence LIMIT ?
                    """, arguments: [maximumScannedJobs + 1])
                var scanned = 0, complete = true
                var locales = Set<String>()
                while let row = try rows.next() {
                    try Task.checkCancellation()
                    if scanned == maximumScannedJobs { complete = false; break }
                    scanned += 1
                    let job = try Self.decode(row)
                    let identity = job.identity
                    guard job.state == .completed, identity.inputs == [source],
                          identity.stage == SpeechChunkArtifact.stage, identity.providerID == SpeechChunkArtifact.provider,
                          identity.accountReference == "local", identity.tenantReference == "local",
                          identity.scopeID == context.scopeID, identity.settingsRevision == context.settingsRevision,
                          identity.policyRevision == context.policyRevision, identity.authorizationRevision == context.authorizationRevision,
                          identity.pipelineVersion == context.pipelineVersion, identity.runtimeID == context.runtimeID,
                          identity.runtimeVersion == context.runtimeVersion, identity.modelID == context.modelID,
                          identity.modelVersion == context.modelVersion, identity.promptID == "none", identity.promptVersion == "none",
                          identity.outputSchemaID == SpeechChunkArtifact.schemaID, identity.outputSchemaVersion == SpeechChunkArtifact.schemaVersion,
                          try !Self.hasFencedSource(db, identity: identity),
                          let approval = try Self.speechApproval(db, job: job),
                          try Int.fetchOne(db, sql: "SELECT 1 FROM job_outputs WHERE jobID = ? AND generation = ?",
                                           arguments: [job.id.uuidString, job.generation]) != nil else { continue }
                    locales.insert(approval.localeIdentifier)
                }
                let ordered = locales.sorted()
                return SavedSpeechLocaleInventory(locales: Array(ordered.prefix(maximumLocales)), scannedJobs: scanned,
                                                  isComplete: complete, localesTruncated: ordered.count > maximumLocales)
            }
            try Task.checkCancellation()
            try requireCurrentBinding()
            return inventory
        } catch let error as JobStoreError { throw error }
        catch is CancellationError { throw CancellationError() }
        catch { throw JobStoreError.unavailable }
    }

    /// Read bounded pages of all registered states in insertion order. Invalid rows fail visibly
    /// when encountered; they are never removed or replaced.
    public func registeredJobs(after cursor: Int64 = 0, limit: Int = 100) throws -> RegisteredJobsPage {
        try requireCurrentBinding()
        guard cursor >= 0, (1...1_000).contains(limit) else { throw JobStoreError.invalidQuery }
        do {
            return try database.read { db in
                let rows = try Row.fetchAll(db, sql: "SELECT sequence, id, fingerprint, identity, state, createdAt, generation, leaseToken, leaseExpiresAt, checkpoint, checkpointRevision, failureCount, retryAt, failureReason FROM jobs WHERE sequence > ? ORDER BY sequence LIMIT ?",
                                            arguments: [cursor, limit + 1])
                let jobs = try rows.prefix(limit).map(Self.decode)
                return RegisteredJobsPage(jobs: jobs, nextCursor: jobs.last?.sequence ?? cursor, hasMore: rows.count > limit)
            }
        } catch let error as JobStoreError { throw error }
        catch { throw JobStoreError.unavailable }
    }

    /// Read a bounded, coherent database snapshot for an impact preview. Association uses the
    /// recording ID even if a saved digest differs, and shared-input jobs are called out. Intents
    /// are scanned independently with their own completeness flag. Counts cover database rows
    /// only: they do not authenticate records, authorize deletion or enumerate untracked copies.
    public func sourceJobInventory(for source: JobInput) throws -> SourceJobInventory {
        try sourceJobInventory(for: source, maximumScannedJobs: 10_000)
    }

    /// An observation only: neither an available lock nor matching metadata proves that a
    /// directory entry is safe to remove. The result can become stale immediately.
    enum OutputIntentObservation: Equatable {
        case unresolved, writerActive, matchesRecordedBytes
    }

    /// Inspect one explicitly named intent for a fenced source. This does not mutate files or
    /// records and must not be used as a deletion authorization or an inventory of all files.
    func inspectOutputIntent(_ name: String, for source: JobInput) throws -> OutputIntentObservation {
        try requireCurrentBinding()
        let metadata: (String, String, JobOutputFormat, Int, String)?
        do {
            metadata = try database.read { db in
                try Self.fencedIntentMetadata(db, name: name, source: source)
            }
        } catch { throw JobStoreError.unavailable }
        guard let metadata else { return .unresolved }
        let locations: JobArtifactLocations
        do { locations = try outputDirectories(create: false) }
        catch { return .unresolved }
        let raw = openat(locations.artifacts.raw, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard raw >= 0 else { return .unresolved }
        let file = JobArtifactDescriptor(raw)
        var held = stat(), entry = stat()
        guard fstat(raw, &held) == 0, fstatat(locations.artifacts.raw, name, &entry, AT_SYMLINK_NOFOLLOW) == 0,
              Self.sameFile(held, entry), held.st_mode & S_IFMT == S_IFREG, held.st_uid == geteuid(),
              held.st_mode & 0o077 == 0, held.st_nlink == 1,
              String(held.st_dev) == metadata.0, String(held.st_ino) == metadata.1 else { return .unresolved }
        guard flock(raw, LOCK_EX | LOCK_NB) == 0 else {
            return errno == EWOULDBLOCK || errno == EAGAIN ? .writerActive : .unresolved
        }
        defer { _ = flock(raw, LOCK_UN) }
        do {
            let bytes = try Self.readOutput(name: name, from: locations.artifacts, count: metadata.3, hash: metadata.4)
            try Self.validateOutput(bytes, format: metadata.2)
            var after = stat(), afterEntry = stat()
            guard fstat(raw, &after) == 0, fstatat(locations.artifacts.raw, name, &afterEntry, AT_SYMLINK_NOFOLLOW) == 0,
                  Self.unchangedFile(held, after), Self.unchangedFile(after, afterEntry),
                  try outputDirectoriesMatch(locations) else { return .unresolved }
            return .matchesRecordedBytes
        } catch is CancellationError { throw CancellationError() }
        catch { return .unresolved }
    }

    private static func fencedIntentMetadata(_ db: Database, name: String, source: JobInput) throws
        -> (device: String, inode: String, format: JobOutputFormat, count: Int, hash: String)? {
        guard try String.fetchOne(db, sql: "SELECT sha256 FROM source_deletion_fences WHERE assetID = ?",
                                  arguments: [source.assetID.uuidString.lowercased()]) == source.sha256,
              let row = try Row.fetchOne(db, sql: "SELECT * FROM job_output_intents WHERE fileName = ?", arguments: [name]) else { return nil }
        let idText = try row.decode(String.self, forColumn: "jobID")
        let data = try row.decode(Data.self, forColumn: "identity")
        guard let id = UUID(uuidString: idText), id.uuidString == idText, data.count <= 65_536,
              let identity = try? JSONDecoder().decode(JobIdentity.self, from: data),
              try identity.fingerprint() == row.decode(String.self, forColumn: "fingerprint"),
              identity.inputs == [source],
              let jobRow = try Self.jobRow(db, id: id) else { return nil }
        let job = try Self.decode(jobRow)
        let generation = try row.decode(Int64.self, forColumn: "generation")
        guard job.identity == identity, generation > 0, job.generation == generation,
              try Int.fetchOne(db, sql: "SELECT 1 FROM job_outputs WHERE fileName = ? OR jobID = ? LIMIT 1", arguments: [name, idText]) == nil,
              let format = JobOutputFormat(rawValue: try row.decode(String.self, forColumn: "format")),
              Self.validOutputName(name, format: format) else { return nil }
        let count = try row.decode(Int.self, forColumn: "byteCount")
        let hash = try row.decode(String.self, forColumn: "sha256")
        let device = try row.decode(String.self, forColumn: "device")
        let inode = try row.decode(String.self, forColumn: "inode")
        guard let deviceNumber = Int32(device), String(deviceNumber) == device,
              let inodeNumber = UInt64(inode), inodeNumber > 0, String(inodeNumber) == inode,
              (1...1_048_576).contains(count), hash.utf8.count == 64,
              hash.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return nil }
        return (device, inode, format, count, hash)
    }

    /// Remove a verified interrupted output belonging exclusively to a permanently fenced
    /// source. Keep the intent until the directory removal is durable. Incomplete or changed
    /// bytes and writer-owned files remain available for reconciliation.
    func purgeFencedOutputIntent(_ name: String, for source: JobInput,
                                 afterQuarantine: (@Sendable () -> Void)? = nil) throws -> FencedOutputCleanup {
        try requireCurrentBinding()
        try Task.checkCancellation()
        let result: FencedOutputCleanup
        do {
            result = try database.write { db in
                guard try String.fetchOne(db, sql: "SELECT sha256 FROM source_deletion_fences WHERE assetID = ?",
                                          arguments: [source.assetID.uuidString.lowercased()]) == source.sha256 else {
                    throw JobStoreError.invalidQuery
                }
                guard try Int.fetchOne(db, sql: "SELECT 1 FROM job_output_intents WHERE fileName = ?",
                                       arguments: [name]) != nil else { return .alreadyAbsent }
                guard let intent = try Self.fencedIntentMetadata(db, name: name, source: source) else {
                    throw JobStoreError.outputUnavailable
                }
                let output = JobOutputMetadata(name: name, format: intent.format, count: intent.count, hash: intent.hash)
                let removed = try removeFencedArtifact(output, expectedFile: (intent.device, intent.inode),
                                                       afterQuarantine: afterQuarantine)
                try db.execute(sql: "DELETE FROM job_output_intents WHERE fileName = ?", arguments: [name])
                guard db.changesCount == 1 else { throw JobStoreError.invalidRecord }
                return removed
            }
        } catch let error as JobStoreError { throw error }
        catch is CancellationError { throw CancellationError() }
        catch { throw JobStoreError.outputCommitUncertain }
        try requireCurrentBinding()
        return result
    }

    /// Read durable source fences by recording identity. A matching digest is required for
    /// cleanup, while any fence for an ID blocks consumers of that ID.
    public func sourceDeletionFences(for assetIDs: Set<UUID>) throws -> [JobInput] {
        try requireCurrentBinding()
        let result: [JobInput]
        do {
            result = try database.read { db in try Self.readSourceDeletionFences(in: db, for: assetIDs) }
        } catch let error as JobStoreError { throw error }
        catch is CancellationError { throw CancellationError() }
        catch { throw JobStoreError.unavailable }
        try requireCurrentBinding()
        return result
    }

    /// Internal building block only: no caller may expose this until source cleanup, live-view
    /// invalidation, all reads, recovery and user confirmation are implemented. A fence is permanent
    /// here; the record does not imply that any data has been deleted. A failed call can have an
    /// uncertain commit outcome and must be reconciled before a future caller retries or proceeds.
    func beginSourceDeletionFence(_ source: JobInput, maximumScannedJobs: Int = 10_000,
                                  requireExclusiveAssociations: Bool = false) throws -> Bool {
        guard (1...10_000).contains(maximumScannedJobs), source.sha256.utf8.count == 64,
              source.sha256.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
            throw JobStoreError.invalidQuery
        }
        try requireCurrentBinding()
        try Task.checkCancellation()
        let created: Bool
        do {
            created = try database.write { db in
                let assetID = source.assetID.uuidString.lowercased()
                if let existing = try String.fetchOne(db, sql: "SELECT sha256 FROM source_deletion_fences WHERE assetID = ?", arguments: [assetID]) {
                    guard existing == source.sha256 else { throw JobStoreError.invalidRecord }
                    return false
                }
                if requireExclusiveAssociations {
                    let inventory = try Self.sourceJobInventory(in: db, source: source, maximumScannedJobs: maximumScannedJobs)
                    guard inventory.hasExclusiveCompleteAssociations else { throw JobStoreError.invalidQuery }
                }
                var affected: [UUID] = []
                try Self.scanJobsReferencingSource(db, source: source, limit: maximumScannedJobs) { job in
                    if requireExclusiveAssociations, job.identity.inputs != [source] { throw JobStoreError.invalidQuery }
                    affected.append(job.id)
                }
                try db.execute(sql: "INSERT INTO source_deletion_fences(assetID, sha256, createdAt) VALUES (?, ?, ?)",
                               arguments: [assetID, source.sha256, Date().timeIntervalSince1970])
                for id in affected {
                    try Task.checkCancellation()
                    try db.execute(sql: "DELETE FROM speech_approvals WHERE jobID = ?", arguments: [id.uuidString])
                }
                try Task.checkCancellation()
                return true
            }
        } catch let error as JobStoreError { throw error }
        catch is CancellationError { throw CancellationError() }
        catch { throw JobStoreError.unavailable }
        try requireCurrentBinding()
        return created
    }

    private static func scanJobsReferencingSource(_ db: Database, source: JobInput, limit: Int,
                                                   visit: (RegisteredJob) throws -> Void) throws {
        let rows = try Row.fetchCursor(db, sql: """
            SELECT sequence, id, fingerprint, identity, state, createdAt, generation, leaseToken,
                   leaseExpiresAt, checkpoint, checkpointRevision, failureCount, retryAt, failureReason
            FROM jobs ORDER BY sequence LIMIT ?
            """, arguments: [limit + 1])
        var scanned = 0
        while let row = try rows.next() {
            try Task.checkCancellation()
            scanned += 1
            guard scanned <= limit else { throw JobStoreError.invalidQuery }
            let job = try Self.decode(row)
            let matches = job.identity.inputs.filter { $0.assetID == source.assetID }
            guard matches.allSatisfy({ $0.sha256 == source.sha256 }) else { throw JobStoreError.invalidRecord }
            if !matches.isEmpty { try visit(job) }
        }
    }

    /// Remove committed correction revisions as part of an already authorized, fenced source
    /// deletion. This must precede removal of speech outputs so draft deletion markers remain
    /// observable while the transcript closes. The caller owns UI confirmation and draft
    /// invalidation. Other derivatives and storage-layer erasure are outside this operation.
    func purgeFencedSourceCorrections(_ source: JobInput, maximumScannedJobs: Int = 10_000) throws -> Int {
        guard (1...10_000).contains(maximumScannedJobs) else { throw JobStoreError.invalidQuery }
        try requireCurrentBinding()
        try Task.checkCancellation()
        let removed: Int
        do {
            removed = try database.write { db in
                guard try String.fetchOne(db, sql: "SELECT sha256 FROM source_deletion_fences WHERE assetID = ?",
                                          arguments: [source.assetID.uuidString.lowercased()]) == source.sha256 else {
                    throw JobStoreError.invalidQuery
                }
                var removed = 0
                try Self.scanJobsReferencingSource(db, source: source, limit: maximumScannedJobs) { job in
                    let id = job.id.uuidString
                    let count = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM speech_corrections WHERE jobID = ?", arguments: [id]) ?? 0
                    guard count > 0 else { return }
                    guard job.state == .completed, job.identity.inputs == [source],
                          job.identity.stage == SpeechChunkArtifact.stage,
                          let output = try Row.fetchOne(db, sql: "SELECT sha256, generation FROM job_outputs WHERE jobID = ?", arguments: [id]),
                          try output.decode(Int64.self, forColumn: "generation") == job.generation else {
                        throw JobStoreError.invalidRecord
                    }
                    let digest = try output.decode(String.self, forColumn: "sha256")
                    guard digest.utf8.count == 64, digest.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
                        throw JobStoreError.invalidRecord
                    }
                    let state = try Self.correctionState(db, jobID: job.id, digest: digest)
                    try Self.removeCorrectionRows(db, jobID: job.id, latest: state.latest, base: state.base)
                    removed += count
                }
                try Task.checkCancellation()
                return removed
            }
        } catch let error as JobStoreError { throw error }
        catch let error as SpeechCorrectionError { throw error }
        catch is CancellationError { throw CancellationError() }
        catch { throw SpeechCorrectionError.deletionUncertain }
        do { try requireCurrentBinding() }
        catch { throw SpeechCorrectionError.deletionUncertain }
        return removed
    }

    func sourceJobInventory(for source: JobInput, maximumScannedJobs: Int) throws -> SourceJobInventory {
        guard (1...10_000).contains(maximumScannedJobs), source.sha256.utf8.count == 64,
              source.sha256.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
            throw JobStoreError.invalidQuery
        }
        try requireCurrentBinding()
        try Task.checkCancellation()
        let inventory: SourceJobInventory
        do {
            inventory = try database.read { db in
                try Self.sourceJobInventory(in: db, source: source, maximumScannedJobs: maximumScannedJobs)
            }
        } catch let error as JobStoreError { throw error }
        catch is CancellationError { throw CancellationError() }
        catch { throw JobStoreError.unavailable }
        try Task.checkCancellation()
        try requireCurrentBinding()
        return inventory
    }

    private static func sourceJobInventory(in db: Database, source: JobInput,
                                           maximumScannedJobs: Int) throws -> SourceJobInventory {
        let rows = try Row.fetchCursor(db, sql: """
            SELECT sequence, id, fingerprint, identity, state, createdAt, generation, leaseToken,
                   leaseExpiresAt, checkpoint, checkpointRevision, failureCount, retryAt, failureReason
            FROM jobs ORDER BY sequence LIMIT ?
            """, arguments: [maximumScannedJobs + 1])
        var scanned = 0, related = 0, shared = 0, mismatched = 0, running = 0
        var outputs = 0, corrections = 0, approvals = 0
        var complete = true
        while let row = try rows.next() {
            try Task.checkCancellation()
            if scanned == maximumScannedJobs { complete = false; break }
            scanned += 1
            let job = try Self.decode(row)
            let selectedInputs = job.identity.inputs.filter { $0.assetID == source.assetID }
            guard !selectedInputs.isEmpty else { continue }
            related += 1
            if job.identity.inputs.contains(where: { $0.assetID != source.assetID }) { shared += 1 }
            if selectedInputs.contains(where: { $0.sha256 != source.sha256 }) { mismatched += 1 }
            if job.state == .running || job.state == .pauseRequested { running += 1 }
            let id = job.id.uuidString
            outputs += try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM job_outputs WHERE jobID = ?", arguments: [id]) ?? 0
            corrections += try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM speech_corrections WHERE jobID = ?", arguments: [id]) ?? 0
            approvals += try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM speech_approvals WHERE jobID = ?", arguments: [id]) ?? 0
        }
        // Scan intent identities independently of jobs: an intent can outlive its job
        // or disagree with it. Invalid identity anywhere makes the result unavailable,
        // because it could otherwise hide an association with the selected source.
        let intentRows = try Row.fetchCursor(db, sql: """
            SELECT jobID, identity, fingerprint FROM job_output_intents ORDER BY fileName LIMIT ?
            """, arguments: [maximumScannedJobs + 1])
        var scannedIntents = 0, intents = 0, unlinked = 0, sharedIntents = 0, mismatchedIntents = 0
        var intentsComplete = true
        while let row = try intentRows.next() {
            try Task.checkCancellation()
            if scannedIntents == maximumScannedJobs { intentsComplete = false; break }
            scannedIntents += 1
            let idText = try row.decode(String.self, forColumn: "jobID")
            let data = try row.decode(Data.self, forColumn: "identity")
            let fingerprint = try row.decode(String.self, forColumn: "fingerprint")
            guard let id = UUID(uuidString: idText), id.uuidString == idText, data.count <= 65_536,
                  let identity = try? JSONDecoder().decode(JobIdentity.self, from: data),
                  (try? identity.fingerprint()) == fingerprint else { throw JobStoreError.invalidRecord }
            let selectedInputs = identity.inputs.filter { $0.assetID == source.assetID }
            guard !selectedInputs.isEmpty else { continue }
            intents += 1
            if identity.inputs.contains(where: { $0.assetID != source.assetID }) { sharedIntents += 1 }
            if selectedInputs.contains(where: { $0.sha256 != source.sha256 }) { mismatchedIntents += 1 }
            if let jobRow = try Self.jobRow(db, id: id) {
                if try Self.decode(jobRow).identity != identity { unlinked += 1 }
            } else { unlinked += 1 }
        }
        return SourceJobInventory(scannedJobs: scanned, isComplete: complete, relatedJobs: related,
            sharedInputJobs: shared, differentDigestJobs: mismatched, runningJobs: running,
            committedOutputs: outputs, outputIntents: intents, scannedOutputIntents: scannedIntents,
            outputIntentsComplete: intentsComplete, unlinkedOutputIntents: unlinked,
            sharedOutputIntents: sharedIntents, differentDigestOutputIntents: mismatchedIntents,
            correctionRevisions: corrections, speechApprovals: approvals)
    }

    /// Page only one wait state, using the state/sequence index instead of scanning all jobs.
    public func registeredWaitingJobs(reason: JobWaitReason, after cursor: Int64 = 0,
                                      limit: Int = 100) throws -> RegisteredJobsPage {
        try requireCurrentBinding()
        guard cursor >= 0, (1...1_000).contains(limit) else { throw JobStoreError.invalidQuery }
        do {
            return try database.read { db in
                let rows = try Row.fetchAll(db, sql: "SELECT sequence, id, fingerprint, identity, state, createdAt, generation, leaseToken, leaseExpiresAt, checkpoint, checkpointRevision, failureCount, retryAt, failureReason FROM jobs WHERE state = ? AND sequence > ? ORDER BY sequence LIMIT ?",
                                            arguments: [reason.rawValue, cursor, limit + 1])
                let jobs = try rows.prefix(limit).map(Self.decode)
                return RegisteredJobsPage(jobs: jobs, nextCursor: jobs.last?.sequence ?? cursor, hasMore: rows.count > limit)
            }
        } catch let error as JobStoreError { throw error }
        catch { throw JobStoreError.unavailable }
    }

    /// Record a user's explicit approval for the exact local-speech job after the caller has
    /// presented its source and settings. This is not proof of consent or a scope-policy grant.
    public func approveLocalSpeech(_ id: UUID, expectedIdentity: JobIdentity,
                                   localeIdentifier: String) throws -> ManualSpeechApproval? {
        try requireCurrentBinding()
        try Task.checkCancellation()
        try SpeechChunkArtifact.validateApprovalIdentity(expectedIdentity, localeIdentifier: localeIdentifier)
        let clock = clock
        do {
            return try database.write { db in
                guard let row = try Self.jobRow(db, id: id) else { return nil }
                let job = try Self.decode(row)
                guard job.identity == expectedIdentity, job.state != .cancelled else { return nil }
                if let existing = try Self.speechApproval(db, job: job) { return existing }
                guard job.state != .running && job.state != .pauseRequested else { return nil }
                let now = try Self.observedTime(db, clock: clock)
                let approval = ManualSpeechApproval(jobID: id, approvalID: UUID(), localeIdentifier: localeIdentifier,
                                                    approvedAt: Date(timeIntervalSince1970: now))
                try db.execute(sql: """
                    INSERT INTO speech_approvals(jobID, fingerprint, approvalID, localeIdentifier, approvedAt)
                    VALUES (?, ?, ?, ?, ?)
                    """, arguments: [id.uuidString, try expectedIdentity.fingerprint(), approval.approvalID.uuidString,
                                     localeIdentifier, now])
                try Task.checkCancellation()
                return approval
            }
        } catch let error as JobStoreError { throw error }
        catch is CancellationError { throw CancellationError() }
        catch { throw JobStoreError.unavailable }
    }

    /// Returns the current approval revision; it does not establish current external policy.
    public func currentLocalSpeechApproval(for id: UUID) throws -> ManualSpeechApproval? {
        try Task.checkCancellation()
        try requireCurrentBinding()
        do {
            return try database.read { db in
                guard let row = try Self.jobRow(db, id: id) else { return nil }
                return try Self.speechApproval(db, job: Self.decode(row))
            }
        } catch let error as JobStoreError { throw error }
        catch { throw JobStoreError.unavailable }
    }

    /// Check observed approvals, job identities and source fences in one database snapshot.
    /// This does not verify files or authorize disclosure; callers must enforce current scope
    /// and policy. A successful result is point-in-time and can change immediately afterward.
    public func savedSpeechApprovalsCurrent(_ approvals: [ManualSpeechApproval], chunks: [SpeechChunkArtifact]) throws -> Bool {
        guard !approvals.isEmpty, approvals.count == chunks.count,
              approvals.count <= SpeechTranscriptAssembly.maximumChunks else { throw JobStoreError.invalidQuery }
        try requireCurrentBinding()
        try Task.checkCancellation()
        do {
            let current = try database.read { db in
                for (approval, chunk) in zip(approvals, chunks) {
                    try Task.checkCancellation()
                    guard approval.jobID == chunk.jobID, let row = try Self.jobRow(db, id: approval.jobID) else { return false }
                    let job = try Self.decode(row)
                    guard job.state == .completed, job.identity == chunk.identity,
                          job.generation == chunk.generation, job.checkpointRevision == chunk.checkpointRevision,
                          try !Self.hasFencedSource(db, identity: chunk.identity),
                          try Self.speechApproval(db, job: job) == approval else { return false }
                }
                return true
            }
            try requireCurrentBinding()
            return current
        } catch let error as JobStoreError { throw error }
        catch is CancellationError { throw CancellationError() }
        catch { throw JobStoreError.unavailable }
    }

    /// Revoke only the observed approval and fence any active lease. Already disclosed data or
    /// local inference in progress cannot be recalled; callers must stop their workers separately.
    public func revokeLocalSpeech(_ approval: ManualSpeechApproval) throws -> Bool {
        try revokeLocalSpeech([approval])
    }

    /// Revoke all of the observed approvals in one transaction. A changed or missing approval
    /// leaves the entire batch alone so a stale presentation cannot revoke a newer grant.
    public func revokeLocalSpeech(_ approvals: [ManualSpeechApproval]) throws -> Bool {
        guard !approvals.isEmpty, approvals.count <= SpeechTranscriptAssembly.maximumChunks,
              Set(approvals.map(\.jobID)).count == approvals.count else { throw JobStoreError.invalidQuery }
        try requireCurrentBinding()
        try Task.checkCancellation()
        do {
            let revoked = try database.write { db in
                var jobs: [RegisteredJob] = []
                for approval in approvals {
                    try Task.checkCancellation()
                    guard let row = try Self.jobRow(db, id: approval.jobID) else { return false }
                    let job = try Self.decode(row)
                    guard try Self.speechApproval(db, job: job) == approval else { return false }
                    jobs.append(job)
                }
                for (job, approval) in zip(jobs, approvals) {
                    try db.execute(sql: "DELETE FROM speech_approvals WHERE jobID = ? AND approvalID = ?",
                                   arguments: [job.id.uuidString, approval.approvalID.uuidString])
                    guard db.changesCount == 1 else { throw JobStoreError.invalidRecord }
                    switch job.state {
                    case .queued, .running, .pauseRequested, .waitingForResource, .waitingForNetwork, .waitingForModel, .failedRetryable:
                        try db.execute(sql: "UPDATE jobs SET state = 'paused', leaseToken = NULL, leaseExpiresAt = NULL WHERE id = ?",
                                       arguments: [job.id.uuidString])
                        guard db.changesCount == 1 else { throw JobStoreError.invalidRecord }
                    case .paused, .cancelled, .failedTerminal, .completed: break
                    }
                }
                try Task.checkCancellation()
                return true
            }
            try requireCurrentBinding()
            return revoked
        } catch let error as JobStoreError { throw error }
        catch is CancellationError { throw CancellationError() }
        catch { throw JobStoreError.unavailable }
    }

    /// Claim a queued or expired job. This only fences database transitions; callers must
    /// recheck policy and must not use it as permission to run or disclose information.
    public func claim(_ id: UUID, duration: TimeInterval) throws -> JobLease? {
        try claim(id, duration: duration, approval: nil, expectedIdentity: nil, expectedRevision: nil)
    }

    /// Atomically requires the observed manual approval, but still requires current scope,
    /// settings, OS permission and resource checks before any processing.
    public func claimApprovedSpeech(_ approval: ManualSpeechApproval, duration: TimeInterval) throws -> JobLease? {
        try claim(approval.jobID, duration: duration, approval: approval, expectedIdentity: nil, expectedRevision: nil)
    }

    /// Claim only the approved identity and checkpoint the caller observed.
    public func claimApprovedSpeech(_ approval: ManualSpeechApproval, duration: TimeInterval,
                                    expectedIdentity: JobIdentity, expectedRevision: Int64) throws -> JobLease? {
        guard expectedRevision >= 0 else { throw JobStoreError.invalidQuery }
        return try claim(approval.jobID, duration: duration, approval: approval,
                         expectedIdentity: expectedIdentity, expectedRevision: expectedRevision)
    }

    /// Recheck the current approval and lease before each processing boundary. A true result is
    /// point-in-time only and does not replace scope, OS permission or resource checks.
    public func isSpeechLeaseApproved(_ lease: JobLease, approval: ManualSpeechApproval) throws -> Bool {
        try isSpeechLeaseApproved(lease, approval: approval, expectedIdentity: nil, expectedRevision: nil)
    }

    /// Also requires the exact job identity and checkpoint expected by a processing attempt.
    public func isSpeechLeaseApproved(_ lease: JobLease, approval: ManualSpeechApproval,
                                      expectedIdentity: JobIdentity, expectedRevision: Int64) throws -> Bool {
        guard expectedRevision >= 0 else { throw JobStoreError.invalidQuery }
        return try isSpeechLeaseApproved(lease, approval: approval, expectedIdentity: Optional(expectedIdentity),
                                         expectedRevision: Optional(expectedRevision))
    }

    private func isSpeechLeaseApproved(_ lease: JobLease, approval: ManualSpeechApproval,
                                       expectedIdentity: JobIdentity?, expectedRevision: Int64?) throws -> Bool {
        try Task.checkCancellation()
        try requireCurrentBinding()
        guard lease.jobID == approval.jobID else { return false }
        let currentClock = clock
        do {
            return try database.write { db in
                let now = try Self.observedTime(db, clock: currentClock)
                guard let row = try Self.jobRow(db, id: lease.jobID) else { return false }
                let job = try Self.decode(row)
                let token = try row.decode(String?.self, forColumn: "leaseToken")
                let expiry = try row.decode(Double?.self, forColumn: "leaseExpiresAt")
                guard job.state == .running, job.generation == lease.generation,
                      expectedIdentity == nil || job.identity == expectedIdentity,
                      expectedRevision == nil || job.checkpointRevision == expectedRevision,
                      token == lease.token.uuidString, let expiry, expiry > now else { return false }
                return try Self.speechApproval(db, job: job) == approval
            }
        } catch let error as JobStoreError { throw error }
        catch { throw JobStoreError.unavailable }
    }

    private func claim(_ id: UUID, duration: TimeInterval, approval: ManualSpeechApproval?,
                       expectedIdentity: JobIdentity?, expectedRevision: Int64?) throws -> JobLease? {
        try Task.checkCancellation()
        try requireCurrentBinding()
        try Self.validate(duration: duration)
        let currentClock = clock
        do {
            return try database.write { db in
                let now = try Self.observedTime(db, clock: currentClock)
                guard let row = try Self.jobRow(db, id: id) else { return nil }
                let job = try Self.decode(row)
                guard expectedIdentity == nil || job.identity == expectedIdentity,
                      expectedRevision == nil || job.checkpointRevision == expectedRevision else { return nil }
                if let approval, try Self.speechApproval(db, job: job) != approval { return nil }
                let storedExpiry = try row.decode(Double?.self, forColumn: "leaseExpiresAt")
                switch job.state {
                case .queued: break
                case .running:
                    guard let storedExpiry, storedExpiry <= now else { return nil }
                case .pauseRequested, .paused, .cancelled, .waitingForResource, .waitingForNetwork, .waitingForModel,
                     .failedRetryable, .failedTerminal, .completed: return nil
                }
                let generation = try row.decode(Int64.self, forColumn: "generation")
                guard generation < Int64.max, (now + duration).isFinite, now + duration > now else {
                    throw JobStoreError.invalidRecord
                }
                let token = UUID()
                let deadline = now + duration
                try Task.checkCancellation()
                try db.execute(sql: "UPDATE jobs SET state = 'running', generation = ?, leaseToken = ?, leaseExpiresAt = ? WHERE id = ?",
                               arguments: [generation + 1, token.uuidString, deadline, id.uuidString])
                guard db.changesCount == 1 else { throw JobStoreError.invalidRecord }
                return JobLease(jobID: id, token: token, generation: generation + 1,
                                expiresAt: Date(timeIntervalSince1970: deadline), pauseRequested: false)
            }
        } catch let error as JobStoreError { throw error }
        catch is CancellationError { throw CancellationError() }
        catch { throw JobStoreError.unavailable }
    }

    /// Renew only the current, unexpired token. An older lease value with the same token
    /// remains valid; the database deadline is authoritative.
    public func renew(_ lease: JobLease, duration: TimeInterval) throws -> JobLease? {
        try requireCurrentBinding()
        try Self.validate(duration: duration)
        let currentClock = clock
        do {
            return try database.write { db in
                let now = try Self.observedTime(db, clock: currentClock)
                guard let row = try Self.jobRow(db, id: lease.jobID) else { return nil }
                let job = try Self.decode(row)
                guard (now + duration).isFinite, now + duration > now else { throw JobStoreError.invalidRecord }
                // Renewal never shortens a current lease; the guarded update below still
                // rejects a different token or one whose database deadline has elapsed.
                let storedExpiry = try row.decode(Double?.self, forColumn: "leaseExpiresAt")
                let deadline = max(now + duration, storedExpiry ?? now)
                try db.execute(sql: """
                    UPDATE jobs SET leaseExpiresAt = ?
                    WHERE id = ? AND state IN ('running', 'pause_requested') AND generation = ? AND leaseToken = ? AND leaseExpiresAt > ?
                    """, arguments: [deadline, lease.jobID.uuidString, lease.generation, lease.token.uuidString, now])
                guard db.changesCount == 1 else { return nil }
                return JobLease(jobID: lease.jobID, token: lease.token, generation: lease.generation,
                                expiresAt: Date(timeIntervalSince1970: deadline), pauseRequested: job.state == .pauseRequested)
            }
        } catch let error as JobStoreError { throw error }
        catch { throw JobStoreError.unavailable }
    }

    /// Renew only while the exact speech approval, job identity and checkpoint remain current.
    /// A pause request is not renewed. This does not authorize inference or check external policy.
    public func renewApprovedSpeech(_ lease: JobLease, approval: ManualSpeechApproval, duration: TimeInterval,
                                    expectedIdentity: JobIdentity, expectedRevision: Int64) throws -> JobLease? {
        try Task.checkCancellation()
        try requireCurrentBinding()
        try Self.validate(duration: duration)
        guard expectedRevision >= 0 else { throw JobStoreError.invalidQuery }
        guard lease.jobID == approval.jobID else { return nil }
        let currentClock = clock
        do {
            return try database.write { db in
                let now = try Self.observedTime(db, clock: currentClock)
                guard let row = try Self.jobRow(db, id: lease.jobID) else { return nil }
                let job = try Self.decode(row)
                let token = try row.decode(String?.self, forColumn: "leaseToken")
                let expiry = try row.decode(Double?.self, forColumn: "leaseExpiresAt")
                guard job.state == .running, job.generation == lease.generation, token == lease.token.uuidString,
                      let expiry, expiry > now, job.identity == expectedIdentity,
                      job.checkpointRevision == expectedRevision,
                      try Self.speechApproval(db, job: job) == approval else { return nil }
                guard (now + duration).isFinite, now + duration > now else { throw JobStoreError.invalidRecord }
                let deadline = max(expiry, now + duration)
                try Task.checkCancellation()
                try db.execute(sql: "UPDATE jobs SET leaseExpiresAt = ? WHERE id = ? AND state = 'running' AND generation = ? AND leaseToken = ?",
                               arguments: [deadline, lease.jobID.uuidString, lease.generation, lease.token.uuidString])
                guard db.changesCount == 1 else { throw JobStoreError.invalidRecord }
                return JobLease(jobID: lease.jobID, token: lease.token, generation: lease.generation,
                                expiresAt: Date(timeIntervalSince1970: deadline), pauseRequested: false)
            }
        } catch let error as JobStoreError { throw error }
        catch is CancellationError { throw CancellationError() }
        catch { throw JobStoreError.unavailable }
    }

    /// Return an unexpired owned job to the queue. This does not commit output or checkpoint work.
    public func release(_ lease: JobLease) throws -> Bool {
        try requireCurrentBinding()
        let currentClock = clock
        do {
            return try database.write { db in
                let now = try Self.observedTime(db, clock: currentClock)
                guard let row = try Self.jobRow(db, id: lease.jobID) else { return false }
                _ = try Self.decode(row)
                try db.execute(sql: """
                    UPDATE jobs SET state = 'queued', leaseToken = NULL, leaseExpiresAt = NULL
                    WHERE id = ? AND state = 'running' AND generation = ? AND leaseToken = ? AND leaseExpiresAt > ?
                    """, arguments: [lease.jobID.uuidString, lease.generation, lease.token.uuidString, now])
                return db.changesCount == 1
            }
        } catch let error as JobStoreError { throw error }
        catch { throw JobStoreError.unavailable }
    }

    /// Persist non-secret progress only if the lease and expected revision are still current.
    /// A nil result means the owner, deadline or revision is stale; callers must reload.
    /// This does not authorize processing or commit an output artifact.
    public func saveCheckpoint(_ checkpoint: JobCheckpoint, for lease: JobLease, expectedRevision: Int64) throws -> Int64? {
        try requireCurrentBinding()
        guard checkpoint.isValid else { throw JobStoreError.invalidCheckpoint }
        guard expectedRevision >= 0 else { throw JobStoreError.invalidQuery }
        let encoded = try JSONEncoder().encode(CheckpointEnvelope(version: 1, checkpoint: checkpoint))
        guard encoded.count <= 2_048 else { throw JobStoreError.invalidCheckpoint }
        let currentClock = clock
        do {
            return try database.write { db in
                let now = try Self.observedTime(db, clock: currentClock)
                guard let row = try Self.jobRow(db, id: lease.jobID) else { return nil }
                let job = try Self.decode(row)
                let token = try row.decode(String?.self, forColumn: "leaseToken")
                let generation = try row.decode(Int64.self, forColumn: "generation")
                let expiry = try row.decode(Double?.self, forColumn: "leaseExpiresAt")
                guard (job.state == .running || job.state == .pauseRequested), token == lease.token.uuidString, generation == lease.generation,
                      let expiry, expiry > now, job.checkpointRevision == expectedRevision else { return nil }
                guard checkpoint.completedUnits >= (job.checkpoint?.completedUnits ?? 0) else {
                    throw JobStoreError.invalidCheckpoint
                }
                guard expectedRevision < Int64.max else { throw JobStoreError.invalidRecord }
                let nextRevision = expectedRevision + 1
                try db.execute(sql: """
                    UPDATE jobs SET checkpoint = ?, checkpointRevision = ?
                    WHERE id = ? AND state IN ('running', 'pause_requested') AND generation = ? AND leaseToken = ?
                          AND leaseExpiresAt > ? AND checkpointRevision = ?
                    """, arguments: [encoded, nextRevision, lease.jobID.uuidString, lease.generation,
                                     lease.token.uuidString, now, expectedRevision])
                guard db.changesCount == 1 else { return nil }
                return nextRevision
            }
        } catch let error as JobStoreError { throw error }
        catch { throw JobStoreError.unavailable }
    }

    /// Relinquish a current lease after reaching a safe boundary, preserving its checkpoint.
    /// Pause or cancellation wins if requested first. This does not stop external work.
    public func wait(_ lease: JobLease, reason: JobWaitReason, expectedRevision: Int64) throws -> Bool {
        try requireCurrentBinding()
        guard expectedRevision >= 0 else { throw JobStoreError.invalidQuery }
        let currentClock = clock
        do {
            return try database.write { db in
                let now = try Self.observedTime(db, clock: currentClock)
                guard let row = try Self.jobRow(db, id: lease.jobID) else { return false }
                _ = try Self.decode(row)
                try db.execute(sql: """
                    UPDATE jobs SET state = ?, leaseToken = NULL, leaseExpiresAt = NULL
                    WHERE id = ? AND state = 'running' AND generation = ? AND leaseToken = ?
                          AND leaseExpiresAt > ? AND checkpointRevision = ?
                    """, arguments: [reason.rawValue, lease.jobID.uuidString, lease.generation,
                                     lease.token.uuidString, now, expectedRevision])
                return db.changesCount == 1
            }
        } catch let error as JobStoreError { throw error }
        catch { throw JobStoreError.unavailable }
    }

    /// Requeue only the observed wait; stale notifications cannot wake a later attempt.
    /// Dispatch must independently recheck the condition and current policy.
    public func requeueWaiting(_ id: UUID, reason: JobWaitReason, expectedGeneration: Int64) throws -> Bool {
        try requireCurrentBinding()
        guard expectedGeneration > 0 else { throw JobStoreError.invalidQuery }
        do {
            return try database.write { db in
                guard let row = try Self.jobRow(db, id: id) else { return false }
                _ = try Self.decode(row)
                try db.execute(sql: "UPDATE jobs SET state = 'queued' WHERE id = ? AND state = ? AND generation = ?",
                               arguments: [id.uuidString, reason.rawValue, expectedGeneration])
                return db.changesCount == 1
            }
        } catch let error as JobStoreError { throw error }
        catch { throw JobStoreError.unavailable }
    }

    /// Record a classified failure from the current lease. Transient failures get a bounded
    /// exponential delay (30, 60, 120, 240 seconds); the fifth failure is terminal. The caller
    /// must classify failures correctly. This does not authorize another attempt or commit output.
    public func recordFailure(_ lease: JobLease, disposition: JobFailureDisposition,
                              reason: JobFailureReason? = nil, expectedRevision: Int64) throws -> JobState? {
        try requireCurrentBinding()
        guard expectedRevision >= 0 else { throw JobStoreError.invalidQuery }
        let currentClock = clock
        do {
            return try database.write { db in
                let now = try Self.observedTime(db, clock: currentClock)
                guard let row = try Self.jobRow(db, id: lease.jobID) else { return nil }
                let job = try Self.decode(row)
                let token = try row.decode(String?.self, forColumn: "leaseToken")
                let expiry = try row.decode(Double?.self, forColumn: "leaseExpiresAt")
                guard job.state == .running, job.generation == lease.generation,
                      token == lease.token.uuidString, let expiry, expiry > now,
                      job.checkpointRevision == expectedRevision else { return nil }
                guard job.failureCount < Int64.max else { throw JobStoreError.invalidRecord }
                let failures = job.failureCount + 1
                let retryable = disposition == .transient && failures < 5
                let next: JobState = retryable ? .failedRetryable : .failedTerminal
                let delay = retryable ? Double(30 * (1 << Int(failures - 1))) : 0
                let deadline: Double? = retryable ? now + delay : nil
                guard deadline?.isFinite ?? true else { throw JobStoreError.invalidRecord }
                try db.execute(sql: """
                    UPDATE jobs SET state = ?, leaseToken = NULL, leaseExpiresAt = NULL,
                                    failureCount = ?, retryAt = ?, failureReason = ?
                    WHERE id = ? AND state = 'running' AND generation = ? AND leaseToken = ?
                          AND leaseExpiresAt > ? AND checkpointRevision = ?
                    """, arguments: [next.rawValue, failures, deadline, reason?.rawValue, lease.jobID.uuidString,
                                     lease.generation, lease.token.uuidString, now, expectedRevision])
                guard db.changesCount == 1 else { return nil }
                return next
            }
        } catch let error as JobStoreError { throw error }
        catch { throw JobStoreError.unavailable }
    }

    /// Requeue a bounded batch of due retries. Dispatch must recheck policy and resources.
    /// A forward wall-clock jump can make retries due early; this is not a real-time guarantee.
    public func requeueDueRetries(limit: Int = 100) throws -> Int {
        try requireCurrentBinding()
        guard (1...1_000).contains(limit) else { throw JobStoreError.invalidQuery }
        try Task.checkCancellation()
        let currentClock = clock
        do {
            return try database.write { db in
                let now = try Self.observedTime(db, clock: currentClock)
                let rows = try Row.fetchAll(db, sql: """
                    SELECT sequence, id, fingerprint, identity, state, createdAt, generation, leaseToken,
                           leaseExpiresAt, checkpoint, checkpointRevision, failureCount, retryAt, failureReason FROM jobs
                    WHERE state = 'failed_retryable' AND retryAt <= ? ORDER BY retryAt, sequence LIMIT ?
                    """, arguments: [now, limit])
                for row in rows {
                    try Task.checkCancellation()
                    let job = try Self.decode(row)
                    guard job.retryAt != nil else { throw JobStoreError.invalidRecord }
                    let deadline = try row.decode(Double.self, forColumn: "retryAt")
                    try db.execute(sql: """
                        UPDATE jobs SET state = 'queued', retryAt = NULL
                        WHERE id = ? AND state = 'failed_retryable' AND generation = ? AND retryAt = ? AND retryAt <= ?
                        """, arguments: [job.id.uuidString, job.generation, deadline, now])
                    guard db.changesCount == 1 else { throw JobStoreError.invalidRecord }
                }
                try Task.checkCancellation()
                return rows.count
            }
        } catch let error as JobStoreError { throw error }
        catch is CancellationError { throw CancellationError() }
        catch { throw JobStoreError.unavailable }
    }

    /// Commit one bounded local text/JSON output. The file is private and verified before a
    /// transaction accepts it under the current lease. This does not validate semantic output,
    /// authorize processing, or fence effects outside this store. Ambiguous commits retain files.
    public func completeWithOutput(_ lease: JobLease, expectedRevision: Int64,
                                   format: JobOutputFormat, bytes: Data) throws -> Bool {
        try completeWithOutput(lease, expectedRevision: expectedRevision, format: format, bytes: bytes,
                               expectedIdentity: nil, expectedApproval: nil, afterWrite: nil, afterCommit: nil)
    }

    func completeWithOutputForTesting(_ lease: JobLease, expectedRevision: Int64, format: JobOutputFormat,
                                      bytes: Data, afterWrite: @escaping @Sendable () -> Void,
                                      afterCommit: (@Sendable () -> Void)? = nil) throws -> Bool {
        try completeWithOutput(lease, expectedRevision: expectedRevision, format: format, bytes: bytes,
                               expectedIdentity: nil, expectedApproval: nil, afterWrite: afterWrite, afterCommit: afterCommit)
    }

    private func completeWithOutput(_ lease: JobLease, expectedRevision: Int64, format: JobOutputFormat,
                                    bytes: Data, expectedIdentity: JobIdentity?, expectedApproval: ManualSpeechApproval?,
                                    afterWrite: (@Sendable () -> Void)?,
                                    afterCommit: (@Sendable () -> Void)?) throws -> Bool {
        guard expectedRevision >= 0 else { throw JobStoreError.invalidQuery }
        try Self.validateOutput(bytes, format: format)
        try Task.checkCancellation()
        // Avoid creating an unattributed file when the source is already fenced. This is only
        // a preflight: a concurrent fence can still arrive after it, so the transaction below
        // and its database triggers remain authoritative.
        try requireCurrentBinding()
        let allowed: Bool
        do {
            allowed = try database.read { db in
                guard let row = try Self.jobRow(db, id: lease.jobID) else { return false }
                return try !Self.hasFencedSource(db, identity: Self.decode(row).identity)
            }
        } catch let error as JobStoreError { throw error }
        catch { throw JobStoreError.unavailable }
        guard allowed else { return false }
        try Task.checkCancellation()
        let locations = try outputDirectories(create: true)
        let name = "\(UUID().uuidString).\(format == .text ? "txt" : "json")"
        let raw = openat(locations.artifacts.raw, name, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard raw >= 0 else { throw JobStoreError.outputUnavailable }
        let file = JobArtifactDescriptor(raw)
        var preserve = false
        var intentRecorded = false
        var locked = false
        defer {
            if !preserve && locked {
                // Only remove our still-identical entry; never clean other attempts' files.
                var held = stat(), entry = stat()
                if fstat(file.raw, &held) == 0,
                   fstatat(locations.artifacts.raw, name, &entry, AT_SYMLINK_NOFOLLOW) == 0,
                   Self.sameFile(held, entry), unlinkat(locations.artifacts.raw, name, 0) == 0,
                   fsync(locations.artifacts.raw) == 0, intentRecorded,
                   (try? outputDirectoriesMatch(locations)) == true {
                    // If this cleanup fails, retain the intent for future reconciliation.
                    try? database.write { db in
                        try db.execute(sql: "DELETE FROM job_output_intents WHERE fileName = ? AND jobID = ? AND generation = ?",
                                       arguments: [name, lease.jobID.uuidString, lease.generation])
                    }
                }
            }
            if locked { _ = flock(file.raw, LOCK_UN) }
        }
        guard flock(file.raw, LOCK_EX | LOCK_NB) == 0 else { throw JobStoreError.outputUnavailable }
        locked = true
        guard fchmod(file.raw, 0o600) == 0 else { throw JobStoreError.outputUnavailable }
        // Only an empty file exists until its source identity is durably associated with it.
        guard fsync(file.raw) == 0, fsync(locations.artifacts.raw) == 0,
              try outputDirectoriesMatch(locations) else { throw JobStoreError.outputUnavailable }
        var held = stat(), entry = stat()
        guard fstat(file.raw, &held) == 0,
              fstatat(locations.artifacts.raw, name, &entry, AT_SYMLINK_NOFOLLOW) == 0,
              Self.sameFile(held, entry), held.st_mode & S_IFMT == S_IFREG, held.st_uid == geteuid(),
              held.st_nlink == 1, held.st_size == 0 else { throw JobStoreError.outputUnavailable }
        let device = String(held.st_dev), inode = String(held.st_ino)
        let hash = Self.outputHash(bytes)
        let currentClock = clock
        do {
            let registered = try database.write { db in
                let now = try Self.observedTime(db, clock: currentClock)
                guard let row = try Self.jobRow(db, id: lease.jobID) else { return false }
                let job = try Self.decode(row)
                let token = try row.decode(String?.self, forColumn: "leaseToken")
                let expiry = try row.decode(Double?.self, forColumn: "leaseExpiresAt")
                guard job.state == .running, job.generation == lease.generation,
                      token == lease.token.uuidString, let expiry, expiry > now,
                      job.checkpointRevision == expectedRevision,
                      expectedIdentity == nil || job.identity == expectedIdentity,
                      try !Self.hasFencedSource(db, identity: job.identity) else { return false }
                if let expectedApproval, try Self.speechApproval(db, job: job) != expectedApproval { return false }
                let identity = try JSONEncoder().encode(job.identity)
                guard identity.count <= 65_536 else { throw JobStoreError.invalidRecord }
                try Task.checkCancellation()
                try db.execute(sql: """
                    INSERT INTO job_output_intents(fileName, jobID, generation, identity, fingerprint, device, inode, format, byteCount, sha256)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """, arguments: [name, job.id.uuidString, job.generation, identity,
                                      try job.identity.fingerprint(), device, inode, format.rawValue, bytes.count, hash])
                try Task.checkCancellation()
                return true
            }
            guard registered else { return false }
            intentRecorded = true
        } catch {
            // The intent transaction may have committed. Keep the empty file and any intent.
            preserve = true
            throw JobStoreError.outputCommitUncertain
        }
        try Task.checkCancellation()
        guard try outputDirectoriesMatch(locations) else { throw JobStoreError.outputUnavailable }
        try Self.writeOutput(bytes, file: file)
        guard fsync(file.raw) == 0, fsync(locations.artifacts.raw) == 0 else { throw JobStoreError.outputUnavailable }
        let verified = try Self.readOutput(name: name, from: locations.artifacts, count: bytes.count, hash: hash)
        guard verified == bytes, try outputDirectoriesMatch(locations) else { throw JobStoreError.outputUnavailable }
        afterWrite?()
        try Task.checkCancellation()
        let currentBytes = try Self.readOutput(name: name, from: locations.artifacts, count: bytes.count, hash: hash)
        var current = stat(), currentEntry = stat()
        guard currentBytes == bytes, fstat(file.raw, &current) == 0,
              fstatat(locations.artifacts.raw, name, &currentEntry, AT_SYMLINK_NOFOLLOW) == 0,
              Self.sameFile(held, current), Self.sameFile(current, currentEntry),
              try outputDirectoriesMatch(locations) else { throw JobStoreError.outputUnavailable }
        do {
            let accepted = try database.write { db in
                let now = try Self.observedTime(db, clock: currentClock)
                guard let row = try Self.jobRow(db, id: lease.jobID) else { return false }
                let job = try Self.decode(row)
                let token = try row.decode(String?.self, forColumn: "leaseToken")
                let expiry = try row.decode(Double?.self, forColumn: "leaseExpiresAt")
                guard job.state == .running, job.generation == lease.generation,
                      token == lease.token.uuidString, let expiry, expiry > now,
                      job.checkpointRevision == expectedRevision,
                      expectedIdentity == nil || job.identity == expectedIdentity else { return false }
                if let expectedApproval, try Self.speechApproval(db, job: job) != expectedApproval { return false }
                guard let intent = try Row.fetchOne(db, sql: """
                    SELECT jobID, generation, identity, fingerprint, device, inode, format, byteCount, sha256
                    FROM job_output_intents WHERE fileName = ?
                    """, arguments: [name]),
                      try intent.decode(String.self, forColumn: "jobID") == job.id.uuidString,
                      try intent.decode(Int64.self, forColumn: "generation") == job.generation,
                      let storedIdentity = try? JSONDecoder().decode(JobIdentity.self, from: intent.decode(Data.self, forColumn: "identity")),
                      storedIdentity == job.identity,
                      try intent.decode(String.self, forColumn: "fingerprint") == job.identity.fingerprint(),
                      try intent.decode(String.self, forColumn: "device") == device,
                      try intent.decode(String.self, forColumn: "inode") == inode,
                      try intent.decode(String.self, forColumn: "format") == format.rawValue,
                      try intent.decode(Int.self, forColumn: "byteCount") == bytes.count,
                      try intent.decode(String.self, forColumn: "sha256") == hash else {
                    throw JobStoreError.invalidRecord
                }
                try Task.checkCancellation()
                try db.execute(sql: """
                    INSERT INTO job_outputs (jobID, generation, fileName, format, byteCount, sha256)
                    VALUES (?, ?, ?, ?, ?, ?)
                    """, arguments: [lease.jobID.uuidString, lease.generation, name, format.rawValue, bytes.count, hash])
                try db.execute(sql: """
                    UPDATE jobs SET state = 'completed', leaseToken = NULL, leaseExpiresAt = NULL
                    WHERE id = ? AND state = 'running' AND generation = ? AND leaseToken = ?
                          AND leaseExpiresAt > ? AND checkpointRevision = ?
                    """, arguments: [lease.jobID.uuidString, lease.generation, lease.token.uuidString, now, expectedRevision])
                guard db.changesCount == 1 else { throw JobStoreError.invalidRecord }
                try db.execute(sql: "DELETE FROM job_output_intents WHERE fileName = ? AND jobID = ? AND generation = ?",
                               arguments: [name, lease.jobID.uuidString, lease.generation])
                guard db.changesCount == 1 else { throw JobStoreError.invalidRecord }
                return true
            }
            guard accepted else { return false }
            preserve = true
            afterCommit?()
            guard (try? outputDirectoriesMatch(locations)) == true else { throw JobStoreError.outputCommitUncertain }
            return true
        } catch {
            // A failed database commit can be ambiguous. Never remove the file in that case.
            preserve = true
            throw JobStoreError.outputCommitUncertain
        }
    }

    /// Persist a validated, source-bound speech chunk only under the matching current lease and
    /// exact job identity. This does not authorize processing or attest recognition accuracy.
    public func completeSpeechChunk(_ lease: JobLease, approval: ManualSpeechApproval, expectedRevision: Int64, identity: JobIdentity,
                                    recognition: SpeechChunkRecognition) throws -> Bool {
        try Task.checkCancellation()
        guard approval.jobID == lease.jobID, approval.localeIdentifier == recognition.transcript.localeIdentifier else {
            throw SpeechChunkArtifactError.invalid
        }
        let artifact = try SpeechChunkArtifact.make(lease: lease, expectedRevision: expectedRevision,
                                                    identity: identity, recognition: recognition)
        return try completeWithOutput(lease, expectedRevision: expectedRevision, format: .json,
                                      bytes: artifact.encoded(), expectedIdentity: identity,
                                      expectedApproval: approval,
                                      afterWrite: nil, afterCommit: nil)
    }

    /// The caller must check current scope and policy before reading. The digest and schema
    /// checks detect corruption, not forged provenance or incorrect recognition.
    public func committedSpeechChunk(for id: UUID, approval: ManualSpeechApproval) throws -> SpeechChunkArtifact {
        try speechChunkAndDigest(for: id, approval: approval).artifact
    }

    private func speechChunkAndDigest(for id: UUID, approval: ManualSpeechApproval) throws -> (artifact: SpeechChunkArtifact, digest: String) {
        try Task.checkCancellation()
        try requireCurrentBinding()
        guard approval.jobID == id else { throw JobStoreError.outputUnavailable }
        let job: RegisteredJob
        do {
            job = try database.read { db in
                guard let row = try Self.jobRow(db, id: id) else { throw JobStoreError.outputUnavailable }
                let job = try Self.decode(row)
                guard try Self.speechApproval(db, job: job) == approval else { throw JobStoreError.outputUnavailable }
                return job
            }
        } catch let error as JobStoreError { throw error }
        catch { throw JobStoreError.outputUnavailable }
        let output = try committedOutput(for: id)
        guard output.format == .json,
              let artifact = try? JSONDecoder().decode(SpeechChunkArtifact.self, from: output.bytes),
              artifact.jobID == job.id, artifact.generation == job.generation,
              artifact.checkpointRevision == job.checkpointRevision,
              artifact.identity == job.identity else { throw JobStoreError.outputUnavailable }
        do { try artifact.validate() }
        catch { throw JobStoreError.outputUnavailable }
        try requireCurrentBinding()
        let stillApproved: Bool
        do {
            stillApproved = try database.read { db in
                guard let row = try Self.jobRow(db, id: id) else { return false }
                let current = try Self.decode(row)
                guard current == job else { return false }
                return try Self.speechApproval(db, job: current) == approval
            }
        } catch { throw JobStoreError.outputUnavailable }
        guard stillApproved else { throw JobStoreError.outputUnavailable }
        return (artifact, output.sha256)
    }

    /// Save a new immutable correction for a verified, currently approved chunk. The caller
    /// must independently check current scope and disclosure policy. Revision zero means no
    /// prior correction; the original recognition artifact is never modified. The expected
    /// artifact must be the exact chunk the user reviewed, not a newly fetched replacement.
    public func saveSpeechCorrection(for id: UUID, approval: ManualSpeechApproval,
                                     expectedArtifact: SpeechChunkArtifact, expectedRevision: Int64, text: String) throws -> SpeechCorrection {
        guard (0...100).contains(expectedRevision) else { throw JobStoreError.invalidQuery }
        let bytes = Data(text.utf8)
        guard bytes.count <= 65_536 else { throw SpeechCorrectionError.tooLarge }
        try Task.checkCancellation()
        let target = try speechChunkAndDigest(for: id, approval: approval)
        guard target.artifact == expectedArtifact else { throw SpeechCorrectionError.unavailable }
        let currentClock = clock
        let saved: SpeechCorrection
        do {
            saved = try database.write { db in
                guard try Self.correctionTargetMatches(db, artifact: target.artifact, digest: target.digest, approval: approval) else {
                    throw SpeechCorrectionError.unavailable
                }
                let state = try Self.correctionState(db, jobID: id, digest: target.digest)
                let latest = state.latest
                guard latest == expectedRevision else { throw SpeechCorrectionError.conflict }
                guard latest < 100 else { throw SpeechCorrectionError.revisionLimit }
                let now = try Self.observedTime(db, clock: currentClock)
                try Task.checkCancellation()
                try db.execute(sql: """
                    INSERT INTO speech_corrections(jobID, revision, artifactSHA256, text, createdAt)
                    VALUES (?, ?, ?, ?, ?)
                    """, arguments: [id.uuidString, latest + 1, target.digest, bytes, now])
                try db.execute(sql: """
                    INSERT INTO speech_correction_heads(jobID, lastRevision, baseRevision) VALUES (?, ?, 0)
                    ON CONFLICT(jobID) DO UPDATE SET lastRevision = excluded.lastRevision
                    """, arguments: [id.uuidString, latest + 1])
                try Task.checkCancellation()
                return SpeechCorrection(jobID: id, revision: latest + 1, artifactSHA256: target.digest,
                                        text: text, createdAt: Date(timeIntervalSince1970: now))
            }
        } catch let error as SpeechCorrectionError { throw error }
        catch is CancellationError { throw CancellationError() }
        catch { throw SpeechCorrectionError.saveUncertain }
        do { try requireCurrentBinding() }
        catch { throw SpeechCorrectionError.saveUncertain }
        return saved
    }

    /// Read bounded revision history only while the original chunk and observed approval remain
    /// current and match the chunk the caller displayed. This point-in-time result does not
    /// replace current policy checks.
    public func speechCorrections(for id: UUID, approval: ManualSpeechApproval,
                                  expectedArtifact: SpeechChunkArtifact,
                                  after revision: Int64 = 0, limit: Int = 25) throws -> SpeechCorrectionPage {
        guard (0...100).contains(revision), (1...100).contains(limit) else { throw JobStoreError.invalidQuery }
        try Task.checkCancellation()
        let target = try speechChunkAndDigest(for: id, approval: approval)
        guard target.artifact == expectedArtifact else { throw SpeechCorrectionError.unavailable }
        let page: SpeechCorrectionPage
        do {
            page = try database.read { db in
                guard try Self.correctionTargetMatches(db, artifact: target.artifact, digest: target.digest, approval: approval) else {
                    throw SpeechCorrectionError.unavailable
                }
                let state = try Self.correctionState(db, jobID: id, digest: target.digest)
                let rows = try Row.fetchAll(db, sql: """
                    SELECT revision, artifactSHA256, text, createdAt FROM speech_corrections
                    WHERE jobID = ? AND revision > ? ORDER BY revision LIMIT ?
                    """, arguments: [id.uuidString, revision, limit + 1])
                var corrections: [SpeechCorrection] = []
                for row in rows {
                    try Task.checkCancellation()
                    let number = try row.decode(Int64.self, forColumn: "revision")
                    let hash = try row.decode(String.self, forColumn: "artifactSHA256")
                    let bytes = try row.decode(Data.self, forColumn: "text")
                    let time = try row.decode(Double.self, forColumn: "createdAt")
                    guard (1...100).contains(number), hash == target.digest, bytes.count <= 65_536,
                          let text = String(data: bytes, encoding: .utf8), time.isFinite else { throw SpeechCorrectionError.unavailable }
                    corrections.append(SpeechCorrection(jobID: id, revision: number, artifactSHA256: hash,
                                                        text: text, createdAt: Date(timeIntervalSince1970: time)))
                }
                let selected = Array(corrections.prefix(limit))
                return SpeechCorrectionPage(corrections: selected, headRevision: state.latest, deletionGeneration: state.deletionGeneration,
                                            nextRevision: selected.last?.revision ?? revision,
                                            hasMore: corrections.count > limit)
            }
        } catch let error as SpeechCorrectionError { throw error }
        catch is CancellationError { throw CancellationError() }
        catch { throw SpeechCorrectionError.unavailable }
        try requireCurrentBinding()
        return page
    }

    private static func correctionTargetMatches(_ db: Database, artifact: SpeechChunkArtifact, digest: String,
                                                approval: ManualSpeechApproval) throws -> Bool {
        guard artifact.jobID == approval.jobID, let row = try jobRow(db, id: artifact.jobID) else { return false }
        let job = try decode(row)
        guard job.state == .completed, job.identity == artifact.identity, job.generation == artifact.generation,
              job.checkpointRevision == artifact.checkpointRevision,
              try speechApproval(db, job: job) == approval,
              let output = try Row.fetchOne(db, sql: "SELECT generation, sha256 FROM job_outputs WHERE jobID = ?",
                                            arguments: [job.id.uuidString]) else { return false }
        let generation = try output.decode(Int64.self, forColumn: "generation")
        let storedDigest = try output.decode(String.self, forColumn: "sha256")
        return generation == artifact.generation && storedDigest == digest
    }

    /// Return only the deletion marker for the exact committed artifact, without exposing text.
    /// A caller can compare this with a marker obtained while authorized. It must still apply
    /// its own presentation and scope checks; a successful observation is point-in-time only.
    /// A draft observer can also request the permanent source fence marker. It stays
    /// observable after the output row has been removed.
    public func speechCorrectionDeletionGeneration(for artifact: SpeechChunkArtifact,
                                                   includeSourceFence: Bool = false) throws -> Int64 {
        try Task.checkCancellation()
        let digest: String
        do { digest = Self.outputHash(try artifact.encoded()) }
        catch { throw SpeechCorrectionError.unavailable }
        try requireCurrentBinding()
        let generation: Int64
        do {
            generation = try database.read { db in
                guard let row = try Self.jobRow(db, id: artifact.jobID) else { throw SpeechCorrectionError.unavailable }
                let job = try Self.decode(row)
                guard job.state == .completed, job.identity == artifact.identity,
                      job.generation == artifact.generation, job.checkpointRevision == artifact.checkpointRevision else {
                    throw SpeechCorrectionError.unavailable
                }
                if includeSourceFence, try Self.hasFencedSource(db, identity: job.identity) { return Int64.max }
                guard let output = try Row.fetchOne(db, sql: "SELECT generation, sha256 FROM job_outputs WHERE jobID = ?",
                                                    arguments: [job.id.uuidString]),
                      try output.decode(Int64.self, forColumn: "generation") == artifact.generation,
                      try output.decode(String.self, forColumn: "sha256") == digest else {
                    throw SpeechCorrectionError.unavailable
                }
                return try Self.correctionState(db, jobID: artifact.jobID, digest: digest).deletionGeneration
            }
        } catch is CancellationError { throw CancellationError() }
        catch { throw SpeechCorrectionError.unavailable }
        try Task.checkCancellation()
        try requireCurrentBinding()
        return generation
    }

    private static func correctionState(_ db: Database, jobID: UUID, digest: String) throws -> (latest: Int64, base: Int64, deletionGeneration: Int64) {
        let head = try Row.fetchOne(db, sql: "SELECT lastRevision, baseRevision, deletionGeneration FROM speech_correction_heads WHERE jobID = ?",
                                    arguments: [jobID.uuidString])
        let latest = try head?.decode(Int64.self, forColumn: "lastRevision") ?? 0
        let base = try head?.decode(Int64.self, forColumn: "baseRevision") ?? 0
        let deletionGeneration = try head?.decode(Int64.self, forColumn: "deletionGeneration") ?? 0
        guard let row = try Row.fetchOne(db, sql: """
            SELECT COUNT(*) AS count, COALESCE(MIN(revision), 0) AS first,
                   COALESCE(MAX(revision), 0) AS last,
                   COALESCE(SUM(CASE WHEN artifactSHA256 != ? THEN 1 ELSE 0 END), 0) AS mismatches
            FROM speech_corrections WHERE jobID = ?
            """, arguments: [digest, jobID.uuidString]) else { throw SpeechCorrectionError.unavailable }
        let count = try row.decode(Int64.self, forColumn: "count")
        let first = try row.decode(Int64.self, forColumn: "first")
        let last = try row.decode(Int64.self, forColumn: "last")
        let mismatches = try row.decode(Int64.self, forColumn: "mismatches")
        guard (0...100).contains(latest), (0...latest).contains(base), deletionGeneration >= 0, count == latest - base,
              mismatches == 0, (count == 0 ? (first == 0 && last == 0) : (first == base + 1 && last == latest)) else {
            throw SpeechCorrectionError.unavailable
        }
        return (latest, base, deletionGeneration)
    }

    private static func removeCorrectionRows(_ db: Database, jobID: UUID, latest: Int64, base: Int64) throws {
        let fence = min(latest + 1, 100)
        try db.execute(sql: "DELETE FROM speech_corrections WHERE jobID = ?", arguments: [jobID.uuidString])
        guard Int64(db.changesCount) == latest - base else { throw SpeechCorrectionError.unavailable }
        try db.execute(sql: "UPDATE speech_correction_heads SET lastRevision = ?, baseRevision = ? WHERE jobID = ?",
                       arguments: [fence, fence, jobID.uuidString])
        guard db.changesCount == 1 else { throw SpeechCorrectionError.unavailable }
    }

    /// Remove this chunk's correction rows and revoke the observed approval in one transaction.
    /// A durable head advances so an old expected revision cannot recreate deleted text after
    /// reapproval. The caller must obtain explicit confirmation, enforce current policy and
    /// invalidate in-memory drafts. This does not remove the original output, other derived
    /// data, exports, SQLite journals or backups, and does not claim secure erasure.
    public func deleteSpeechCorrections(for id: UUID, approval: ManualSpeechApproval,
                                        expectedArtifact: SpeechChunkArtifact, expectedRevision: Int64) throws -> Bool {
        guard (0...100).contains(expectedRevision) else { throw JobStoreError.invalidQuery }
        try Task.checkCancellation()
        let target = try speechChunkAndDigest(for: id, approval: approval)
        guard target.artifact == expectedArtifact else { throw SpeechCorrectionError.unavailable }
        let deleted: Bool
        do {
            deleted = try database.write { db in
                guard try Self.correctionTargetMatches(db, artifact: target.artifact, digest: target.digest, approval: approval) else {
                    throw SpeechCorrectionError.unavailable
                }
                let state = try Self.correctionState(db, jobID: id, digest: target.digest)
                guard state.latest == expectedRevision else { throw SpeechCorrectionError.conflict }
                guard state.latest > state.base else { return false }
                try Self.removeCorrectionRows(db, jobID: id, latest: state.latest, base: state.base)
                try db.execute(sql: "DELETE FROM speech_approvals WHERE jobID = ? AND approvalID = ?",
                               arguments: [id.uuidString, approval.approvalID.uuidString])
                guard db.changesCount == 1 else { throw SpeechCorrectionError.unavailable }
                try Task.checkCancellation()
                return true
            }
        } catch let error as SpeechCorrectionError { throw error }
        catch is CancellationError { throw CancellationError() }
        catch { throw SpeechCorrectionError.deletionUncertain }
        do { try requireCurrentBinding() }
        catch { throw SpeechCorrectionError.deletionUncertain }
        return deleted
    }

    /// Load and assemble the committed chunks for one verified source. Each approval is
    /// rechecked in one database snapshot after the reads. This is a point-in-time check:
    /// callers must separately enforce current scope, deletion and disclosure policy.
    public func committedSpeechAssembly(approvals: [ManualSpeechApproval],
                                        verifiedAudio: MonoPCM16) throws -> SpeechTranscriptAssembly {
        try committedSpeechAssembly(approvals: approvals, verifiedAudio: verifiedAudio, afterRead: nil)
    }

    func committedSpeechAssemblyForTesting(approvals: [ManualSpeechApproval], verifiedAudio: MonoPCM16,
                                            afterRead: @escaping @Sendable () -> Void) throws -> SpeechTranscriptAssembly {
        try committedSpeechAssembly(approvals: approvals, verifiedAudio: verifiedAudio, afterRead: afterRead)
    }

    private func committedSpeechAssembly(approvals: [ManualSpeechApproval], verifiedAudio: MonoPCM16,
                                         afterRead: (@Sendable () -> Void)?) throws -> SpeechTranscriptAssembly {
        try Task.checkCancellation()
        try requireCurrentBinding()
        guard verifiedAudio.sourceInput != nil else { throw SpeechTranscriptAssemblyError.unverifiedSource }
        guard !approvals.isEmpty, approvals.count <= SpeechTranscriptAssembly.maximumChunks,
              Set(approvals.map(\.jobID)).count == approvals.count else { throw JobStoreError.invalidQuery }
        var chunks: [SpeechChunkArtifact] = []
        var totalBytes = 0
        for approval in approvals {
            try Task.checkCancellation()
            let chunk = try committedSpeechChunk(for: approval.jobID, approval: approval)
            totalBytes += try chunk.encoded().count
            guard totalBytes <= 32 * 1_048_576 else { throw SpeechTranscriptAssemblyError.tooLarge }
            chunks.append(chunk)
            afterRead?()
        }
        let assembly = try SpeechTranscriptAssembly(chunks: chunks, verifiedAudio: verifiedAudio)
        let loadedChunks = chunks
        try Task.checkCancellation()
        try requireCurrentBinding()
        do {
            try database.read { db in
                for (approval, chunk) in zip(approvals, loadedChunks) {
                    guard let row = try Self.jobRow(db, id: approval.jobID) else { throw JobStoreError.outputUnavailable }
                    let job = try Self.decode(row)
                    guard job.state == .completed, job.identity == chunk.identity,
                          job.generation == chunk.generation, job.checkpointRevision == chunk.checkpointRevision,
                          try Self.speechApproval(db, job: job) == approval else { throw JobStoreError.outputUnavailable }
                }
                try Task.checkCancellation()
            }
        } catch is CancellationError { throw CancellationError() }
        catch { throw JobStoreError.outputUnavailable }
        return assembly
    }

    /// Read a committed output only after a consumer has checked current policy and scope.
    /// A digest detects changes; it does not authenticate or semantically validate the result.
    public func committedOutput(for id: UUID) throws -> CommittedJobOutput {
        try Task.checkCancellation()
        try requireCurrentBinding()
        let observed: (job: RegisteredJob, output: JobOutputMetadata)
        do {
            observed = try database.read { db in
                guard let jobRow = try Self.jobRow(db, id: id) else { throw JobStoreError.outputUnavailable }
                let job = try Self.decode(jobRow)
                guard job.state == .completed, try !Self.hasFencedSource(db, identity: job.identity),
                      let output = try Self.outputMetadata(db, job: job) else { throw JobStoreError.outputUnavailable }
                return (job, output)
            }
        } catch let error as JobStoreError { throw error }
        catch { throw JobStoreError.outputUnavailable }
        let metadata = observed.output
        let locations = try outputDirectories(create: false)
        let bytes = try Self.readOutput(name: metadata.name, from: locations.artifacts, count: metadata.count, hash: metadata.hash)
        do { try Self.validateOutput(bytes, format: metadata.format) }
        catch { throw JobStoreError.outputUnavailable }
        guard try outputDirectoriesMatch(locations) else { throw JobStoreError.outputUnavailable }
        do {
            let allowed = try database.read { db in
                guard let row = try Self.jobRow(db, id: id) else { return false }
                let current = try Self.decode(row)
                guard current == observed.job else { return false }
                return try !Self.hasFencedSource(db, identity: current.identity)
            }
            guard allowed else { throw JobStoreError.outputUnavailable }
        } catch { throw JobStoreError.outputUnavailable }
        try Task.checkCancellation()
        try requireCurrentBinding()
        return CommittedJobOutput(format: metadata.format, bytes: bytes, sha256: metadata.hash)
    }

    private static func outputMetadata(_ db: Database, job: RegisteredJob) throws -> JobOutputMetadata? {
        guard let row = try Row.fetchOne(db, sql: "SELECT generation, fileName, format, byteCount, sha256 FROM job_outputs WHERE jobID = ?",
                                         arguments: [job.id.uuidString]) else { return nil }
        let generation = try row.decode(Int64.self, forColumn: "generation")
        let name = try row.decode(String.self, forColumn: "fileName")
        let formatText = try row.decode(String.self, forColumn: "format")
        let count = try row.decode(Int.self, forColumn: "byteCount")
        let hash = try row.decode(String.self, forColumn: "sha256")
        guard generation == job.generation, let format = JobOutputFormat(rawValue: formatText),
              validOutputName(name, format: format), (1...1_048_576).contains(count),
              hash.utf8.count == 64, hash.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
            throw JobStoreError.outputUnavailable
        }
        return JobOutputMetadata(name: name, format: format, count: count, hash: hash)
    }

    enum FencedOutputCleanup: Equatable {
        case removed, alreadyAbsent
    }

    /// Finish one committed output in an authorized source deletion. The source fence and
    /// correction cleanup must already be in place. Shared jobs and unfinished writes require
    /// their own handling. This does not authorize a user-facing deletion action or erase backups.
    func purgeFencedCommittedOutput(for id: UUID, source: JobInput,
                                    afterQuarantine: (@Sendable () -> Void)? = nil) throws -> FencedOutputCleanup {
        try requireCurrentBinding()
        try Task.checkCancellation()
        let result: FencedOutputCleanup
        do {
            // Serialize cooperating cleanup attempts and keep the recorded checksum until
            // the artifact directory confirms that both names are absent.
            result = try database.write { db in
                guard try String.fetchOne(db, sql: "SELECT sha256 FROM source_deletion_fences WHERE assetID = ?",
                                          arguments: [source.assetID.uuidString.lowercased()]) == source.sha256 else {
                    throw JobStoreError.invalidQuery
                }
                guard let row = try Self.jobRow(db, id: id) else { throw JobStoreError.invalidRecord }
                let job = try Self.decode(row)
                guard job.state == .completed, job.identity.inputs == [source],
                      try Int.fetchOne(db, sql: "SELECT 1 FROM speech_corrections WHERE jobID = ? LIMIT 1",
                                       arguments: [id.uuidString]) == nil else { throw JobStoreError.invalidRecord }
                guard let output = try Self.outputMetadata(db, job: job) else { return .alreadyAbsent }
                guard try Int.fetchOne(db, sql: "SELECT 1 FROM job_output_intents WHERE jobID = ? OR fileName = ? LIMIT 1",
                                       arguments: [id.uuidString, output.name]) == nil else { throw JobStoreError.outputUnavailable }
                let removed = try removeFencedArtifact(output, afterQuarantine: afterQuarantine)
                try db.execute(sql: "DELETE FROM job_outputs WHERE jobID = ?", arguments: [id.uuidString])
                guard db.changesCount == 1 else { throw JobStoreError.invalidRecord }
                return removed
            }
        } catch let error as JobStoreError { throw error }
        catch is CancellationError { throw CancellationError() }
        catch { throw JobStoreError.outputCommitUncertain }
        try requireCurrentBinding()
        return result
    }

    /// Resume cleanup of the derived records and files of one fenced source. An incomplete
    /// inventory or an ambiguous association blocks the operation before any file changes.
    /// Each verified file is removed independently, so interruption permits a later retry.
    func purgeFencedSourceJobArtifacts(_ source: JobInput, maximumScannedJobs: Int = 10_000) throws -> SourceJobInventory {
        let inventory = try sourceJobInventory(for: source, maximumScannedJobs: maximumScannedJobs)
        guard inventory.hasExclusiveCompleteAssociations else { throw JobStoreError.invalidQuery }
        let candidates: (jobs: [UUID], intents: [String])
        do {
            candidates = try database.read { db in
                var jobs: [UUID] = []
                try Self.scanJobsReferencingSource(db, source: source, limit: maximumScannedJobs) { job in
                    if try Self.outputMetadata(db, job: job) != nil {
                        guard job.state == .completed, job.identity.inputs == [source] else { throw JobStoreError.invalidRecord }
                        jobs.append(job.id)
                    }
                }
                let names = try String.fetchAll(db, sql: """
                    SELECT fileName FROM job_output_intents AS i
                    WHERE EXISTS (SELECT 1 FROM json_each(CAST(i.identity AS TEXT), '$.inputs') AS input
                                  WHERE lower(json_extract(input.value, '$.assetID')) = ?)
                    ORDER BY fileName LIMIT ?
                    """, arguments: [source.assetID.uuidString.lowercased(), maximumScannedJobs + 1])
                guard names.count <= maximumScannedJobs else { throw JobStoreError.invalidQuery }
                for name in names {
                    guard try Self.fencedIntentMetadata(db, name: name, source: source) != nil else {
                        throw JobStoreError.invalidRecord
                    }
                }
                return (jobs, names)
            }
        } catch let error as JobStoreError { throw error }
        catch is CancellationError { throw CancellationError() }
        catch { throw JobStoreError.unavailable }
        _ = try purgeFencedSourceCorrections(source, maximumScannedJobs: maximumScannedJobs)
        for id in candidates.jobs {
            try Task.checkCancellation()
            _ = try purgeFencedCommittedOutput(for: id, source: source)
        }
        for name in candidates.intents {
            try Task.checkCancellation()
            _ = try purgeFencedOutputIntent(name, for: source)
        }
        return try sourceJobInventory(for: source, maximumScannedJobs: maximumScannedJobs)
    }

    private func removeFencedArtifact(_ output: JobOutputMetadata,
                                      expectedFile: (device: String, inode: String)? = nil,
                                      afterQuarantine: (@Sendable () -> Void)?) throws -> FencedOutputCleanup {
        let locations = try outputDirectories(create: false)
        let directory = locations.artifacts.raw
        // The recorded row stays in SQLite across a crash after this rename. A retry can
        // locate and reverify the same bytes before unlinking the quarantined name.
        let quarantined = ".source-delete-\(output.name)"
        let original = try Self.artifactStatus(in: directory, name: output.name)
        let staged = try Self.artifactStatus(in: directory, name: quarantined)
        guard original == nil || staged == nil else { throw JobStoreError.outputUnavailable }
        guard let before = original ?? staged else {
            guard try outputDirectoriesMatch(locations), fsync(directory) == 0 else { throw JobStoreError.outputCommitUncertain }
            return .alreadyAbsent
        }

        if let expectedFile {
            guard String(before.st_dev) == expectedFile.device, String(before.st_ino) == expectedFile.inode else {
                throw JobStoreError.outputUnavailable
            }
        }
        let currentName = staged == nil ? output.name : quarantined
        let raw = openat(directory, currentName, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard raw >= 0 else { throw JobStoreError.outputUnavailable }
        let held = JobArtifactDescriptor(raw)
        guard flock(held.raw, LOCK_EX | LOCK_NB) == 0 else { throw JobStoreError.outputUnavailable }
        defer { _ = flock(held.raw, LOCK_UN) }
        var opened = stat()
        guard fstat(held.raw, &opened) == 0, Self.unchangedFile(before, opened) else { throw JobStoreError.outputUnavailable }
        let bytes = try Self.readOutput(name: currentName, from: locations.artifacts, count: output.count, hash: output.hash)
        try Self.validateOutput(bytes, format: output.format)
        try Task.checkCancellation()
        guard let checked = try Self.artifactStatus(in: directory, name: currentName),
              Self.unchangedFile(opened, checked), try outputDirectoriesMatch(locations) else { throw JobStoreError.outputUnavailable }
        if staged == nil {
            guard renameatx_np(directory, currentName, directory, quarantined, UInt32(RENAME_EXCL)) == 0,
                  fsync(directory) == 0 else { throw JobStoreError.outputCommitUncertain }
            afterQuarantine?()
        }
        try Task.checkCancellation()
        // Rename may change ctime. Check the held inode again and verify the quarantine
        // bytes before unlinking, even if another writer changed the entry during rename.
        var moved = stat()
        guard fstat(held.raw, &moved) == 0, Self.sameFile(opened, moved) else { throw JobStoreError.outputUnavailable }
        _ = try Self.readOutput(name: quarantined, from: locations.artifacts, count: output.count, hash: output.hash)
        guard try Self.artifactStatus(in: directory, name: output.name) == nil,
              let final = try Self.artifactStatus(in: directory, name: quarantined),
              Self.unchangedFile(moved, final), try outputDirectoriesMatch(locations),
              unlinkat(directory, quarantined, 0) == 0, fsync(directory) == 0,
              try outputDirectoriesMatch(locations) else { throw JobStoreError.outputCommitUncertain }
        return .removed
    }

    private static func artifactStatus(in directory: Int32, name: String) throws -> stat? {
        var metadata = stat()
        if fstatat(directory, name, &metadata, AT_SYMLINK_NOFOLLOW) == 0 { return metadata }
        guard errno == ENOENT else { throw JobStoreError.outputUnavailable }
        return nil
    }

    /// Queue one explicitly requested attempt of the observed terminal failure. Preserve the
    /// failure count and checkpoint; once the automatic budget is exhausted, later failures
    /// remain terminal. A stale request, changed state, or cancellation returns false.
    /// Dispatch must still revalidate authorization, provider and resource conditions.
    public func retryTerminal(_ id: UUID, expectedGeneration: Int64, expectedFailureCount: Int64) throws -> Bool {
        try requireCurrentBinding()
        guard expectedGeneration > 0, expectedFailureCount > 0 else { throw JobStoreError.invalidQuery }
        do {
            return try database.write { db in
                guard let row = try Self.jobRow(db, id: id) else { return false }
                _ = try Self.decode(row)
                try db.execute(sql: """
                    UPDATE jobs SET state = 'queued'
                    WHERE id = ? AND state = 'failed_terminal' AND generation = ? AND failureCount = ?
                    """, arguments: [id.uuidString, expectedGeneration, expectedFailureCount])
                return db.changesCount == 1
            }
        } catch let error as JobStoreError { throw error }
        catch { throw JobStoreError.unavailable }
    }

    /// Pause queued work immediately, or ask the current owner to pause at a safe boundary.
    /// This changes database state only; it cannot stop a worker or external effect.
    public func requestPause(_ id: UUID) throws -> JobState? {
        try requireCurrentBinding()
        do {
            return try database.write { db in
                guard let row = try Self.jobRow(db, id: id) else { return nil }
                let state = try Self.decode(row).state
                let next: JobState
                switch state {
                case .queued, .waitingForResource, .waitingForNetwork, .waitingForModel, .failedRetryable: next = .paused
                case .running: next = .pauseRequested
                case .pauseRequested, .paused, .cancelled, .failedTerminal, .completed: return state
                }
                try db.execute(sql: "UPDATE jobs SET state = ? WHERE id = ? AND state = ?",
                               arguments: [next.rawValue, id.uuidString, state.rawValue])
                guard db.changesCount == 1 else { throw JobStoreError.invalidRecord }
                return next
            }
        } catch let error as JobStoreError { throw error }
        catch { throw JobStoreError.unavailable }
    }

    /// A current owner acknowledges a pause after stopping work and saving any checkpoint.
    /// The expected revision prevents an acknowledgement against unseen newer progress.
    public func acknowledgePause(_ lease: JobLease, expectedRevision: Int64) throws -> Bool {
        try requireCurrentBinding()
        guard expectedRevision >= 0 else { throw JobStoreError.invalidQuery }
        let currentClock = clock
        do {
            return try database.write { db in
                let now = try Self.observedTime(db, clock: currentClock)
                guard let row = try Self.jobRow(db, id: lease.jobID) else { return false }
                _ = try Self.decode(row)
                try db.execute(sql: """
                    UPDATE jobs SET state = 'paused', leaseToken = NULL, leaseExpiresAt = NULL
                    WHERE id = ? AND state = 'pause_requested' AND generation = ? AND leaseToken = ?
                          AND leaseExpiresAt > ? AND checkpointRevision = ?
                    """, arguments: [lease.jobID.uuidString, lease.generation, lease.token.uuidString, now, expectedRevision])
                return db.changesCount == 1
            }
        } catch let error as JobStoreError { throw error }
        catch { throw JobStoreError.unavailable }
    }

    /// Stop an owned attempt at a safe boundary, without changing a newer owner's state.
    /// An expired lease, newer checkpoint, cancellation or completion wins over this request.
    public func pauseOwned(_ lease: JobLease, expectedRevision: Int64) throws -> Bool {
        try requireCurrentBinding()
        guard expectedRevision >= 0 else { throw JobStoreError.invalidQuery }
        let currentClock = clock
        do {
            return try database.write { db in
                let now = try Self.observedTime(db, clock: currentClock)
                guard let row = try Self.jobRow(db, id: lease.jobID) else { return false }
                _ = try Self.decode(row)
                try db.execute(sql: """
                    UPDATE jobs SET state = 'paused', leaseToken = NULL, leaseExpiresAt = NULL
                    WHERE id = ? AND state IN ('running', 'pause_requested') AND generation = ?
                          AND leaseToken = ? AND leaseExpiresAt > ? AND checkpointRevision = ?
                    """, arguments: [lease.jobID.uuidString, lease.generation, lease.token.uuidString, now, expectedRevision])
                return db.changesCount == 1
            }
        } catch let error as JobStoreError { throw error }
        catch { throw JobStoreError.unavailable }
    }

    /// Queue a paused job. A future dispatcher must revalidate current policy before claiming it.
    public func resume(_ id: UUID) throws -> JobState? {
        try requireCurrentBinding()
        do {
            return try database.write { db in
                guard let row = try Self.jobRow(db, id: id) else { return nil }
                let job = try Self.decode(row)
                guard job.state == .paused else { return job.state }
                let next: JobState = job.retryAt == nil ? .queued : .failedRetryable
                try db.execute(sql: "UPDATE jobs SET state = ? WHERE id = ? AND state = 'paused'",
                               arguments: [next.rawValue, id.uuidString])
                guard db.changesCount == 1 else { throw JobStoreError.invalidRecord }
                return next
            }
        } catch let error as JobStoreError { throw error }
        catch { throw JobStoreError.unavailable }
    }

    /// Invalidate ownership and mark a job cancelled. This does not terminate a worker,
    /// remove sources or outputs, or reverse an external effect.
    public func cancel(_ id: UUID) throws -> JobState? {
        try requireCurrentBinding()
        do {
            return try database.write { db in
                guard let row = try Self.jobRow(db, id: id) else { return nil }
                let state = try Self.decode(row).state
                if state == .completed { return state }
                if state == .cancelled {
                    try db.execute(sql: "DELETE FROM speech_approvals WHERE jobID = ?", arguments: [id.uuidString])
                    return state
                }
                try db.execute(sql: "UPDATE jobs SET state = 'cancelled', leaseToken = NULL, leaseExpiresAt = NULL, retryAt = NULL WHERE id = ? AND state = ?",
                               arguments: [id.uuidString, state.rawValue])
                guard db.changesCount == 1 else { throw JobStoreError.invalidRecord }
                try db.execute(sql: "DELETE FROM speech_approvals WHERE jobID = ?", arguments: [id.uuidString])
                return .cancelled
            }
        } catch let error as JobStoreError { throw error }
        catch { throw JobStoreError.unavailable }
    }

    /// Recover at most `limit` expired leases. An interrupted pause stays paused; other
    /// expired jobs return to the queue. Call again when the returned count equals the limit.
    public func recoverExpiredLeases(limit: Int = 100) throws -> Int {
        try requireCurrentBinding()
        guard (1...1_000).contains(limit) else { throw JobStoreError.invalidQuery }
        try Task.checkCancellation()
        let currentClock = clock
        do {
            return try database.write { db in
                let now = try Self.observedTime(db, clock: currentClock)
                let rows = try Row.fetchAll(db, sql: """
                    SELECT sequence, id, fingerprint, identity, state, createdAt, generation, leaseToken,
                           leaseExpiresAt, checkpoint, checkpointRevision, failureCount, retryAt, failureReason FROM jobs INDEXED BY jobs_lease_expiry
                    WHERE state IN ('running', 'pause_requested') AND leaseExpiresAt <= ?
                    ORDER BY leaseExpiresAt, sequence LIMIT ?
                    """, arguments: [now, limit])
                for row in rows {
                    try Task.checkCancellation()
                    let job = try Self.decode(row)
                    let generation = try row.decode(Int64.self, forColumn: "generation")
                    let token = try row.decode(String.self, forColumn: "leaseToken")
                    let next: JobState = job.state == .pauseRequested ? .paused : .queued
                    try db.execute(sql: """
                        UPDATE jobs SET state = ?, leaseToken = NULL, leaseExpiresAt = NULL
                        WHERE id = ? AND state = ? AND generation = ? AND leaseToken = ? AND leaseExpiresAt <= ?
                        """, arguments: [next.rawValue, job.id.uuidString, job.state.rawValue, generation, token, now])
                    guard db.changesCount == 1 else { throw JobStoreError.invalidRecord }
                }
                try Task.checkCancellation()
                return rows.count
            }
        } catch let error as JobStoreError { throw error }
        catch is CancellationError { throw CancellationError() }
        catch { throw JobStoreError.unavailable }
    }

    private static func jobRow(_ db: Database, id: UUID) throws -> Row? {
        try Row.fetchOne(db, sql: "SELECT sequence, id, fingerprint, identity, state, createdAt, generation, leaseToken, leaseExpiresAt, checkpoint, checkpointRevision, failureCount, retryAt, failureReason FROM jobs WHERE id = ?",
                         arguments: [id.uuidString])
    }

    private static func hasFencedSource(_ db: Database, identity: JobIdentity) throws -> Bool {
        for input in identity.inputs {
            if try Int.fetchOne(db, sql: "SELECT 1 FROM source_deletion_fences WHERE assetID = ?",
                                arguments: [input.assetID.uuidString.lowercased()]) != nil { return true }
        }
        return false
    }

    private static func speechApproval(_ db: Database, job: RegisteredJob) throws -> ManualSpeechApproval? {
        guard let row = try Row.fetchOne(db, sql: "SELECT fingerprint, approvalID, localeIdentifier, approvedAt FROM speech_approvals WHERE jobID = ?",
                                         arguments: [job.id.uuidString]) else { return nil }
        do {
            let fingerprint = try row.decode(String.self, forColumn: "fingerprint")
            let approvalID = try row.decode(String.self, forColumn: "approvalID")
            let locale = try row.decode(String.self, forColumn: "localeIdentifier")
            let time = try row.decode(Double.self, forColumn: "approvedAt")
            guard let id = UUID(uuidString: approvalID), id.uuidString == approvalID, time.isFinite,
                  try job.identity.fingerprint() == fingerprint else { throw JobStoreError.invalidRecord }
            try SpeechChunkArtifact.validateApprovalIdentity(job.identity, localeIdentifier: locale)
            return ManualSpeechApproval(jobID: job.id, approvalID: id, localeIdentifier: locale,
                                        approvedAt: Date(timeIntervalSince1970: time))
        } catch { throw JobStoreError.invalidRecord }
    }

    private func outputDirectories(create: Bool) throws -> JobArtifactLocations {
        try requireCurrentBinding()
        // Work relative to the directory opened with the store, never a replacement path.
        let directory = binding.directory
        var rootStatus = stat()
        guard fstat(directory.raw, &rootStatus) == 0, Self.privateDirectory(rootStatus) else {
            throw JobStoreError.outputUnavailable
        }
        if create {
            if mkdirat(directory.raw, "Artifacts", 0o700) != 0 && errno != EEXIST { throw JobStoreError.outputUnavailable }
            guard fsync(directory.raw) == 0 else { throw JobStoreError.outputUnavailable }
        }
        let artifactRaw = openat(directory.raw, "Artifacts", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard artifactRaw >= 0 else { throw JobStoreError.outputUnavailable }
        let artifacts = JobArtifactDescriptor(artifactRaw)
        var artifactStatus = stat()
        guard fstat(artifacts.raw, &artifactStatus) == 0, Self.privateDirectory(artifactStatus) else {
            throw JobStoreError.outputUnavailable
        }
        let result = JobArtifactLocations(root: directory, artifacts: artifacts)
        guard try outputDirectoriesMatch(result) else { throw JobStoreError.outputUnavailable }
        return result
    }

    private func outputDirectoriesMatch(_ locations: JobArtifactLocations) throws -> Bool {
        try requireCurrentBinding()
        var rootHeld = stat(), rootEntry = stat(), artifactsHeld = stat(), artifactsEntry = stat()
        guard fstat(locations.root.raw, &rootHeld) == 0, lstat(root.path, &rootEntry) == 0,
              fstat(locations.artifacts.raw, &artifactsHeld) == 0,
              fstatat(locations.root.raw, "Artifacts", &artifactsEntry, AT_SYMLINK_NOFOLLOW) == 0 else { return false }
        var originallyOpened = stat()
        guard fstat(binding.directory.raw, &originallyOpened) == 0 else { return false }
        return Self.privateDirectory(rootHeld) && Self.privateDirectory(artifactsHeld) &&
            Self.sameFile(rootHeld, originallyOpened) && Self.sameFile(rootHeld, rootEntry) &&
            Self.sameFile(artifactsHeld, artifactsEntry)
    }

    /// Once the binding changes, discard this store instance even if the path later returns.
    private func requireCurrentBinding() throws {
        guard !bindingInvalidated else { throw JobStoreError.storeChanged }
        guard Self.bindingMatches(rootPath: root.path, binding: binding) else {
            bindingInvalidated = true
            throw JobStoreError.storeChanged
        }
    }

    /// Check the observed path against the directory held open at store creation and the
    /// database inode opened then. This is a point-in-time check, not an atomic path lock.
    private static func bindingMatches(rootPath: String, binding: JobStoreBinding) -> Bool {
        var heldRoot = stat(), rootEntry = stat(), databaseEntry = stat()
        guard fstat(binding.directory.raw, &heldRoot) == 0, lstat(rootPath, &rootEntry) == 0,
              fstatat(binding.directory.raw, "jobs.sqlite", &databaseEntry, AT_SYMLINK_NOFOLLOW) == 0 else { return false }
        return privateDirectory(heldRoot) && privateDirectory(rootEntry) && sameFile(heldRoot, rootEntry) &&
            databaseEntry.st_mode & S_IFMT == S_IFREG && databaseEntry.st_uid == geteuid() &&
            databaseEntry.st_mode & 0o077 == 0 && databaseEntry.st_nlink == 1 &&
            databaseEntry.st_dev == binding.databaseDevice && databaseEntry.st_ino == binding.databaseInode
    }

    private static func privateDirectory(_ status: stat) -> Bool {
        status.st_mode & S_IFMT == S_IFDIR && status.st_uid == geteuid() && status.st_mode & 0o077 == 0
    }

    private static func sameFile(_ lhs: stat, _ rhs: stat) -> Bool {
        lhs.st_dev == rhs.st_dev && lhs.st_ino == rhs.st_ino && lhs.st_mode & S_IFMT == rhs.st_mode & S_IFMT
    }

    private static func unchangedFile(_ lhs: stat, _ rhs: stat) -> Bool {
        sameFile(lhs, rhs) && lhs.st_size == rhs.st_size && lhs.st_nlink == rhs.st_nlink &&
            lhs.st_mtimespec.tv_sec == rhs.st_mtimespec.tv_sec && lhs.st_mtimespec.tv_nsec == rhs.st_mtimespec.tv_nsec &&
            lhs.st_ctimespec.tv_sec == rhs.st_ctimespec.tv_sec && lhs.st_ctimespec.tv_nsec == rhs.st_ctimespec.tv_nsec
    }

    private static func validOutputName(_ name: String, format: JobOutputFormat) -> Bool {
        let ext = format == .text ? "txt" : "json"
        let suffix = ".\(ext)"
        guard name.hasSuffix(suffix) else { return false }
        let prefix = String(name.dropLast(suffix.count))
        guard let id = UUID(uuidString: prefix) else { return false }
        return name == "\(id.uuidString)\(suffix)"
    }

    private static func validateOutput(_ bytes: Data, format: JobOutputFormat) throws {
        guard !bytes.isEmpty, bytes.count <= 1_048_576, String(data: bytes, encoding: .utf8) != nil else {
            throw JobStoreError.invalidOutput
        }
        if format == .json {
            do { _ = try JSONSerialization.jsonObject(with: bytes, options: [.fragmentsAllowed]) }
            catch { throw JobStoreError.invalidOutput }
        }
    }

    private static func outputHash(_ bytes: Data) -> String {
        SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }

    private static func writeOutput(_ bytes: Data, file: JobArtifactDescriptor) throws {
        try bytes.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                try Task.checkCancellation()
                let count = Darwin.write(file.raw, buffer.baseAddress!.advanced(by: offset), buffer.count - offset)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { throw JobStoreError.outputUnavailable }
                offset += count
            }
        }
    }

    private static func readOutput(name: String, from directory: JobArtifactDescriptor,
                                   count: Int, hash: String) throws -> Data {
        let raw = openat(directory.raw, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard raw >= 0 else { throw JobStoreError.outputUnavailable }
        let file = JobArtifactDescriptor(raw)
        var before = stat()
        guard fstat(file.raw, &before) == 0, before.st_mode & S_IFMT == S_IFREG,
              before.st_uid == geteuid(), before.st_mode & 0o077 == 0, before.st_nlink == 1,
              before.st_size == Int64(count) else { throw JobStoreError.outputUnavailable }
        var bytes = Data(), buffer = [UInt8](repeating: 0, count: 16_384)
        while true {
            try Task.checkCancellation()
            let readCount = buffer.withUnsafeMutableBytes { Darwin.read(file.raw, $0.baseAddress, $0.count) }
            if readCount < 0 && errno == EINTR { continue }
            guard readCount >= 0 else { throw JobStoreError.outputUnavailable }
            if readCount == 0 { break }
            guard bytes.count + readCount <= count else { throw JobStoreError.outputUnavailable }
            bytes.append(contentsOf: buffer.prefix(readCount))
        }
        var after = stat(), entry = stat()
        guard fstat(file.raw, &after) == 0,
              fstatat(directory.raw, name, &entry, AT_SYMLINK_NOFOLLOW) == 0,
              unchangedFile(before, after), unchangedFile(after, entry), bytes.count == count,
              outputHash(bytes) == hash else { throw JobStoreError.outputUnavailable }
        return bytes
    }

    private static func validate(duration: TimeInterval) throws {
        guard duration.isFinite, (1...3_600).contains(duration) else { throw JobStoreError.invalidLeaseDuration }
    }

    /// A persisted floor prevents an observed backward wall-clock change from reviving a lease.
    /// A forward jump can still expire leases early; fencing does not make external effects safe.
    private static func observedTime(_ db: Database, clock: @Sendable () -> Date) throws -> Double {
        let current = clock().timeIntervalSince1970
        guard current.isFinite else { throw JobStoreError.invalidRecord }
        let previous = try Double.fetchOne(db, sql: "SELECT lastObserved FROM lease_clock WHERE singleton = 1")
        guard previous?.isFinite ?? true else { throw JobStoreError.invalidRecord }
        let now = max(current, previous ?? current)
        try db.execute(sql: "INSERT INTO lease_clock (singleton, lastObserved) VALUES (1, ?) ON CONFLICT(singleton) DO UPDATE SET lastObserved = excluded.lastObserved",
                       arguments: [now])
        return now
    }

    private static func decode(_ row: Row) throws -> RegisteredJob {
        do {
            let idText = try row.decode(String.self, forColumn: "id")
            let sequence = try row.decode(Int64.self, forColumn: "sequence")
            let state = try row.decode(String.self, forColumn: "state")
            let generation = try row.decode(Int64.self, forColumn: "generation")
            let token = try row.decode(String?.self, forColumn: "leaseToken")
            let expires = try row.decode(Double?.self, forColumn: "leaseExpiresAt")
            let checkpointData = try row.decode(Data?.self, forColumn: "checkpoint")
            let checkpointRevision = try row.decode(Int64.self, forColumn: "checkpointRevision")
            let failureCount = try row.decode(Int64.self, forColumn: "failureCount")
            let retryAt = try row.decode(Double?.self, forColumn: "retryAt")
            let failureReasonText = try row.decode(String?.self, forColumn: "failureReason")
            let failureReason = failureReasonText.flatMap(JobFailureReason.init(rawValue:))
            let fingerprint = try row.decode(String.self, forColumn: "fingerprint")
            let data = try row.decode(Data.self, forColumn: "identity")
            let time = try row.decode(Double.self, forColumn: "createdAt")
            guard let id = UUID(uuidString: idText), let jobState = JobState(rawValue: state), sequence > 0,
                  generation >= 0, failureCount >= 0, (retryAt?.isFinite ?? true),
                  (failureReasonText == nil || (failureReason != nil && failureCount > 0)),
                  data.count <= 65_536, time.isFinite,
                  let identity = try? JSONDecoder().decode(JobIdentity.self, from: data),
                  (try? identity.fingerprint()) == fingerprint else { throw JobStoreError.invalidRecord }
            switch jobState {
            case .queued, .cancelled:
                guard token == nil, expires == nil, retryAt == nil else { throw JobStoreError.invalidRecord }
            case .completed:
                guard generation > 0, token == nil, expires == nil, retryAt == nil else { throw JobStoreError.invalidRecord }
            case .paused:
                guard token == nil, expires == nil, retryAt == nil || failureCount > 0 else { throw JobStoreError.invalidRecord }
            case .waitingForResource, .waitingForNetwork, .waitingForModel:
                guard generation > 0, token == nil, expires == nil, retryAt == nil else { throw JobStoreError.invalidRecord }
            case .failedRetryable:
                guard generation > 0, token == nil, expires == nil, retryAt != nil, failureCount > 0 else { throw JobStoreError.invalidRecord }
            case .failedTerminal:
                guard generation > 0, token == nil, expires == nil, retryAt == nil, failureCount > 0 else { throw JobStoreError.invalidRecord }
            case .running, .pauseRequested:
                guard generation > 0, retryAt == nil, let token, UUID(uuidString: token) != nil,
                      let expires, expires.isFinite else { throw JobStoreError.invalidRecord }
            }
            let checkpoint: JobCheckpoint?
            if let checkpointData {
                guard checkpointRevision > 0, checkpointData.count <= 2_048,
                      let envelope = try? JSONDecoder().decode(CheckpointEnvelope.self, from: checkpointData),
                      envelope.version == 1, envelope.checkpoint.isValid else { throw JobStoreError.invalidRecord }
                checkpoint = envelope.checkpoint
            } else {
                guard checkpointRevision == 0 else { throw JobStoreError.invalidRecord }
                checkpoint = nil
            }
            return RegisteredJob(id: id, sequence: sequence, identity: identity,
                                 createdAt: Date(timeIntervalSince1970: time), state: jobState, generation: generation,
                                 leaseExpiresAt: expires.map { Date(timeIntervalSince1970: $0) },
                                 checkpoint: checkpoint, checkpointRevision: checkpointRevision,
                                 failureCount: failureCount, failureReason: failureReason,
                                 retryAt: retryAt.map(Date.init(timeIntervalSince1970:)))
        } catch { throw JobStoreError.invalidRecord }
    }

    private struct CheckpointEnvelope: Codable {
        let version: Int
        let checkpoint: JobCheckpoint
    }
}

private final class JobArtifactDescriptor {
    let raw: Int32
    init(_ raw: Int32) { self.raw = raw }
    deinit { close(raw) }
}

private struct JobArtifactLocations {
    let root: JobArtifactDescriptor
    let artifacts: JobArtifactDescriptor
}

private struct JobOutputMetadata {
    let name: String
    let format: JobOutputFormat
    let count: Int
    let hash: String
}

private struct JobStoreBinding {
    // Keep the directory open; record the database identity without retaining another
    // database descriptor for the lifetime of the store.
    let directory: JobArtifactDescriptor
    let databaseDevice: dev_t
    let databaseInode: ino_t
}

/// Reference counts include waiters, so a lock is not replaced while an open is pending.
private final class JobStoreOpenLocks: @unchecked Sendable {
    private final class Entry {
        let lock = NSLock()
        var users = 0
    }
    private let registry = NSLock()
    private var entries: [String: Entry] = [:]

    func withLock<T>(for path: String, _ body: () throws -> T) rethrows -> T {
        let entry = registry.withLock {
            let value = entries[path] ?? Entry()
            value.users += 1
            entries[path] = value
            return value
        }
        defer {
            registry.withLock {
                entry.users -= 1
                if entry.users == 0 { entries.removeValue(forKey: path) }
            }
        }
        return try entry.lock.withLock(body)
    }
}
