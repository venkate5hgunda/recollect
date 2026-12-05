import Foundation
import Testing
@testable import RecollectApp

@MainActor
struct ImportJobIntegrationTests {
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
