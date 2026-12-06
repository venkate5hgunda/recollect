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
