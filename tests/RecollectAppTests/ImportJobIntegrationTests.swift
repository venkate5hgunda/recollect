import Foundation
import Testing
@testable import RecollectApp

@MainActor
struct ImportJobIntegrationTests {
    @Test func folderDuplicatesKeepSeparateProvenanceWithJobStoreOpen() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("RecollectDuplicateIntegration-\(UUID())")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: base) }
        let folder = base.appendingPathComponent("selected")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try Data("same".utf8).write(to: folder.appendingPathComponent("first.txt"))
        try Data("same".utf8).write(to: folder.appendingPathComponent("second.txt"))
        try Data("else".utf8).write(to: folder.appendingPathComponent("different.txt"))
        let root = base.appendingPathComponent("library")
        let monitor = JobMonitoring(root: root) { _ in try await Task.sleep(for: .seconds(3_600)) }
        monitor.start()
        defer { monitor.stop() }
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while monitor.store == nil, monitor.failure == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        _ = try #require(monitor.store)
        let library = LibraryModel(root: root)
        #expect(library.importFolder(folder))
        while library.isBusy, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        #expect(!library.isBusy && library.errorMessage == nil)
        #expect(library.recordings.count == 3)
        let first = try #require(library.recordings.first { $0.originalFilename == "first.txt" })
        let second = try #require(library.recordings.first { $0.originalFilename == "second.txt" })
        let different = try #require(library.recordings.first { $0.originalFilename == "different.txt" })
        #expect(first.id != second.id)
        #expect(library.matchingOriginals(for: first).map(\.id) == [second.id])
        #expect(library.matchingOriginals(for: different).isEmpty)
        let reopened = LibraryModel(root: root)
        await reopened.refresh()
        #expect(reopened.matchingOriginals(for: first).map(\.id) == [second.id])
        let firstOriginal = try await reopened.verifiedOriginal(for: first)
        let secondOriginal = try await reopened.verifiedOriginal(for: second)
        #expect(firstOriginal != secondOriginal)
        #expect(try Data(contentsOf: firstOriginal) == Data("same".utf8))
        #expect(try Data(contentsOf: secondOriginal) == Data("same".utf8))
    }

    @Test func folderImportSkipsLibraryWhileJobStoreIsOpen() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("RecollectIntegration-\(UUID())")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: base) }
        let root = base.appendingPathComponent("library")
        try Data("source original".utf8).write(to: base.appendingPathComponent("source.txt"))
        let monitor = JobMonitoring(root: root) { _ in try await Task.sleep(for: .seconds(3_600)) }
        monitor.start()
        defer { monitor.stop() }
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while monitor.store == nil, monitor.failure == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        _ = try #require(monitor.store)
        let library = LibraryModel(root: root)
        #expect(library.importFolder(base))
        while library.isBusy, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        #expect(!library.isBusy)
        #expect(library.recordings.map(\.originalFilename) == ["source.txt"])
        #expect(library.errorMessage?.contains("library cannot be imported into itself") == true)
        #expect(try Data(contentsOf: base.appendingPathComponent("source.txt")) == Data("source original".utf8))
    }
}
