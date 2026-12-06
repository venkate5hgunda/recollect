import Darwin
import Foundation
import GRDB

/// Authoritative job records, separate from the rebuildable library catalog.
/// A lease only fences database ownership; it does not dispatch or authorize processing.
public actor JobStore {
    private let database: DatabaseQueue
    private let clock: @Sendable () -> Date

    public init(root: URL) throws {
        database = try Self.open(root: root)
        clock = { Date() }
    }

    /// Internal injection keeps expiration tests deterministic without exposing clock control to callers.
    init(root: URL, clock: @escaping @Sendable () -> Date) throws {
        database = try Self.open(root: root)
        self.clock = clock
    }

    private static func open(root: URL) throws -> DatabaseQueue {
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
            guard newFile ? (versions.0 == 0 && versions.1 == 0) : (versions.0 == 0x52434A42 && [1, 2, 3, 4, 5, 6, 7, 8].contains(versions.1 ?? -1)) else {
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
            try migrator.migrate(queue)
            return queue
        } catch {
            throw JobStoreError.unavailable
        }
    }

    /// Persist a request once per complete identity. This does not validate current policy,
    /// acquire a lease, start processing, or authorize a provider or account.
    public func enqueue(_ identity: JobIdentity) throws -> RegisteredJob {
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

    /// Read bounded pages of all registered states in insertion order. Invalid rows fail visibly
    /// when encountered; they are never removed or replaced.
    public func registeredJobs(after cursor: Int64 = 0, limit: Int = 100) throws -> RegisteredJobsPage {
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

    /// Page only one wait state, using the state/sequence index instead of scanning all jobs.
    public func registeredWaitingJobs(reason: JobWaitReason, after cursor: Int64 = 0,
                                      limit: Int = 100) throws -> RegisteredJobsPage {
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

    /// Claim a queued or expired job. This only fences database transitions; callers must
    /// recheck policy and must not use it as permission to run or disclose information.
    public func claim(_ id: UUID, duration: TimeInterval) throws -> JobLease? {
        try Self.validate(duration: duration)
        let currentClock = clock
        do {
            return try database.write { db in
                let now = try Self.observedTime(db, clock: currentClock)
                guard let row = try Self.jobRow(db, id: id) else { return nil }
                let job = try Self.decode(row)
                let storedExpiry = try row.decode(Double?.self, forColumn: "leaseExpiresAt")
                switch job.state {
                case .queued: break
                case .running:
                    guard let storedExpiry, storedExpiry <= now else { return nil }
                case .pauseRequested, .paused, .cancelled, .waitingForResource, .waitingForNetwork, .waitingForModel,
                     .failedRetryable, .failedTerminal: return nil
                }
                let generation = try row.decode(Int64.self, forColumn: "generation")
                guard generation < Int64.max, (now + duration).isFinite, now + duration > now else {
                    throw JobStoreError.invalidRecord
                }
                let token = UUID()
                let deadline = now + duration
                try db.execute(sql: "UPDATE jobs SET state = 'running', generation = ?, leaseToken = ?, leaseExpiresAt = ? WHERE id = ?",
                               arguments: [generation + 1, token.uuidString, deadline, id.uuidString])
                guard db.changesCount == 1 else { throw JobStoreError.invalidRecord }
                return JobLease(jobID: id, token: token, generation: generation + 1,
                                expiresAt: Date(timeIntervalSince1970: deadline), pauseRequested: false)
            }
        } catch let error as JobStoreError { throw error }
        catch { throw JobStoreError.unavailable }
    }

    /// Renew only the current, unexpired token. An older lease value with the same token
    /// remains valid; the database deadline is authoritative.
    public func renew(_ lease: JobLease, duration: TimeInterval) throws -> JobLease? {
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

    /// Return an unexpired owned job to the queue. This does not commit output or checkpoint work.
    public func release(_ lease: JobLease) throws -> Bool {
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

    /// Queue one explicitly requested attempt of the observed terminal failure. Preserve the
    /// failure count and checkpoint; once the automatic budget is exhausted, later failures
    /// remain terminal. A stale request, changed state, or cancellation returns false.
    /// Dispatch must still revalidate authorization, provider and resource conditions.
    public func retryTerminal(_ id: UUID, expectedGeneration: Int64, expectedFailureCount: Int64) throws -> Bool {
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
        do {
            return try database.write { db in
                guard let row = try Self.jobRow(db, id: id) else { return nil }
                let state = try Self.decode(row).state
                let next: JobState
                switch state {
                case .queued, .waitingForResource, .waitingForNetwork, .waitingForModel, .failedRetryable: next = .paused
                case .running: next = .pauseRequested
                case .pauseRequested, .paused, .cancelled, .failedTerminal: return state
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

    /// Queue a paused job. A future dispatcher must revalidate current policy before claiming it.
    public func resume(_ id: UUID) throws -> JobState? {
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
        do {
            return try database.write { db in
                guard let row = try Self.jobRow(db, id: id) else { return nil }
                let state = try Self.decode(row).state
                guard state != .cancelled else { return state }
                try db.execute(sql: "UPDATE jobs SET state = 'cancelled', leaseToken = NULL, leaseExpiresAt = NULL, retryAt = NULL WHERE id = ? AND state = ?",
                               arguments: [id.uuidString, state.rawValue])
                guard db.changesCount == 1 else { throw JobStoreError.invalidRecord }
                return .cancelled
            }
        } catch let error as JobStoreError { throw error }
        catch { throw JobStoreError.unavailable }
    }

    /// Recover at most `limit` expired leases. An interrupted pause stays paused; other
    /// expired jobs return to the queue. Call again when the returned count equals the limit.
    public func recoverExpiredLeases(limit: Int = 100) throws -> Int {
        guard (1...1_000).contains(limit) else { throw JobStoreError.invalidQuery }
        let currentClock = clock
        do {
            return try database.write { db in
                let now = try Self.observedTime(db, clock: currentClock)
                let rows = try Row.fetchAll(db, sql: """
                    SELECT sequence, id, fingerprint, identity, state, createdAt, generation, leaseToken,
                           leaseExpiresAt, checkpoint, checkpointRevision, failureCount, retryAt, failureReason FROM jobs
                    WHERE state IN ('running', 'pause_requested') AND leaseExpiresAt <= ?
                    ORDER BY sequence LIMIT ?
                    """, arguments: [now, limit])
                for row in rows {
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
                return rows.count
            }
        } catch let error as JobStoreError { throw error }
        catch { throw JobStoreError.unavailable }
    }

    private static func jobRow(_ db: Database, id: UUID) throws -> Row? {
        try Row.fetchOne(db, sql: "SELECT sequence, id, fingerprint, identity, state, createdAt, generation, leaseToken, leaseExpiresAt, checkpoint, checkpointRevision, failureCount, retryAt, failureReason FROM jobs WHERE id = ?",
                         arguments: [id.uuidString])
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
