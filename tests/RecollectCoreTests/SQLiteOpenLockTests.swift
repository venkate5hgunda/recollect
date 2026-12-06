import Darwin
import Foundation
import GRDB
import Testing
@testable import RecollectCore

struct SQLiteOpenLockTests {
    @Test func openingAnotherStorePreservesAnExistingSQLiteReadLock() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("RecollectSQLiteLock-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let first = try JobStore(root: root)
        let databaseURL = root.appendingPathComponent("jobs.sqlite")
        let reader = try DatabaseQueue(path: databaseURL.path)
        try reader.writeWithoutTransaction { db in
            try db.execute(sql: "PRAGMA journal_mode = DELETE")
            try db.execute(sql: "BEGIN DEFERRED")
            defer { try? db.execute(sql: "ROLLBACK") }
            _ = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM jobs")
            #expect(!(try canAcquireExclusiveLock(at: databaseURL)))
            let second = try JobStore(root: root)
            #expect(!(try canAcquireExclusiveLock(at: databaseURL)))
            withExtendedLifetime(second) {}
        }
        withExtendedLifetime(first) {}
    }

    @Test func observeDirectDescriptorCloseBehavior() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("RecollectSQLiteProbe-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try JobStore(root: root)
        let databaseURL = root.appendingPathComponent("jobs.sqlite")
        let reader = try DatabaseQueue(path: databaseURL.path)
        try reader.writeWithoutTransaction { db in
            try db.execute(sql: "PRAGMA journal_mode = DELETE")
            try db.execute(sql: "BEGIN DEFERRED")
            defer { try? db.execute(sql: "ROLLBACK") }
            _ = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM jobs")
            let initiallyUnlocked = try canAcquireExclusiveLock(at: databaseURL)
            guard !initiallyUnlocked else { throw SQLiteLockProbeError.unexpectedFailure }
            let descriptor = Darwin.open(databaseURL.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
            guard descriptor >= 0 else { throw SQLiteLockProbeError.unexpectedFailure }
            close(descriptor)
            let released = try canAcquireExclusiveLock(at: databaseURL)
            print("SQLite read lock released by unrelated descriptor close: \(released)")
        }
        withExtendedLifetime(store) {}
    }

    @Test func simultaneousFirstOpenUsesOnePrivateDatabase() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("RecollectSQLiteCreate-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        async let first = Task.detached { try JobStore(root: root) }.value
        async let second = Task.detached { try JobStore(root: root) }.value
        let stores = try await [first, second]
        #expect(try await stores[0].registeredJobs().jobs.isEmpty)
        #expect(try await stores[1].registeredJobs().jobs.isEmpty)
        let attributes = try FileManager.default.attributesOfItem(atPath: root.appendingPathComponent("jobs.sqlite").path)
        let permissions = try #require(attributes[.posixPermissions] as? NSNumber)
        #expect(permissions.intValue & 0o077 == 0)
    }

    private func canAcquireExclusiveLock(at database: URL) throws -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        process.arguments = ["-batch", database.path, "PRAGMA busy_timeout = 0; BEGIN EXCLUSIVE; ROLLBACK;"]
        process.standardOutput = FileHandle.nullDevice
        let errors = Pipe()
        process.standardError = errors
        try process.run()
        process.waitUntilExit()
        let message = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        if process.terminationStatus == 0 { return true }
        guard message.localizedCaseInsensitiveContains("locked") || message.localizedCaseInsensitiveContains("busy") else {
            throw SQLiteLockProbeError.unexpectedFailure
        }
        return false
    }
}

private enum SQLiteLockProbeError: Error { case unexpectedFailure }
