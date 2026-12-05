import Foundation
import RecollectCore
import Testing
@testable import RecollectApp

@MainActor
struct JobListModelTests {
    @Test func listsPagesAndRequestsPauseAndResume() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("RecollectJobList-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try JobStore(root: root)
        let first = try await store.enqueue(identity(chunk: "first"))
        _ = try await store.enqueue(identity(chunk: "second"))
        let model = JobListModel(pageSize: 1)
        #expect(!model.hasLoaded)
        await model.refresh(using: store)
        #expect(model.hasLoaded && model.jobs.count == 1 && model.hasMore)
        await model.loadMore(using: store)
        #expect(model.jobs.count == 2 && !model.hasMore)
        await model.pause(first.id, using: store)
        #expect(model.jobs.first?.state == .paused && model.hasMore)
        await model.resume(first.id, using: store)
        #expect(model.jobs.first?.state == .queued && model.failure == nil)
        let candidate = try await store.claim(first.id, duration: 60)
        let lease = try #require(candidate)
        await model.pause(first.id, using: store)
        #expect(model.jobs.first?.state == .pauseRequested)
        #expect(try await store.acknowledgePause(lease, expectedRevision: 0))
        await model.refresh(using: store)
        #expect(model.jobs.first?.state == .paused)
    }

    private func identity(chunk: String) -> JobIdentity {
        JobIdentity(inputs: [JobInput(assetID: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!,
                                      sha256: String(repeating: "0", count: 64))],
                    stage: "transcribe", chunk: chunk, scopeID: "scope", settingsRevision: "settings1",
                    policyRevision: "policy1", authorizationRevision: "authorization1", providerID: "local",
                    accountReference: "account-none", tenantReference: "tenant-none", pipelineVersion: "pipeline1",
                    configurationSHA256: String(repeating: "2", count: 64), runtimeID: "runtime", runtimeVersion: "runtime1",
                    modelID: "model", modelVersion: "model1", promptID: "prompt", promptVersion: "prompt1",
                    outputSchemaID: "schema", outputSchemaVersion: "schema1")
    }
}
