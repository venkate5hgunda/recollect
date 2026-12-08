import Foundation
import RecollectCore
import Testing
@testable import RecollectApp

@MainActor
struct JobListModelTests {
    @Test func confirmedCancellationWaitsForRefreshAndFencesTheLease() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("RecollectCancelList-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try JobStore(root: root)
        let job = try await store.enqueue(identity(chunk: "cancel"))
        let candidate = try await store.claim(job.id, duration: 60)
        let lease = try #require(candidate)
        let gate = PageReadGate()
        let model = JobListModel(loadJobs: { store, cursor, limit in
            await gate.waitIfArmed()
            return try await store.registeredJobs(after: cursor, limit: limit)
        })
        await model.refresh(using: store)
        await gate.arm()
        let refresh = Task { await model.refresh(using: store) }
        defer { Task { await gate.release() }; refresh.cancel() }
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while !(await gate.isWaiting), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        let waiting = await gate.isWaiting
        try #require(waiting)
        let cancel = Task { await model.cancel(job.id, using: store) }
        defer { cancel.cancel() }
        try await Task.sleep(for: .milliseconds(100))
        #expect(try await store.registeredJobs().jobs.first?.state == .running)
        await gate.release()
        await refresh.value
        await cancel.value
        #expect(model.jobs.first?.state == .cancelled && model.failure == nil)
        #expect(try await store.renew(lease, duration: 60) == nil)
    }

    @Test func cancellationReportsAJobThatCompletedBeforeConfirmation() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("RecollectCancelCompleted-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try JobStore(root: root)
        let job = try await store.enqueue(identity(chunk: "completed"))
        let candidate = try await store.claim(job.id, duration: 60)
        let lease = try #require(candidate)
        let model = JobListModel()
        await model.refresh(using: store)
        #expect(try await store.completeWithOutput(lease, expectedRevision: 0, format: .text, bytes: Data("result".utf8)))
        await model.cancel(job.id, using: store)
        #expect(model.jobs.first?.state == .completed && model.failure != nil)
    }

    @Test func navigatesBoundedPagesAndRefreshesTheCurrentPage() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("RecollectJobList-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try JobStore(root: root)
        let first = try await store.enqueue(identity(chunk: "first"))
        let second = try await store.enqueue(identity(chunk: "second"))
        let model = JobListModel(pageSize: 1)
        #expect(!model.hasLoaded)
        await model.refresh(using: store)
        #expect(model.hasLoaded && model.jobs.map(\.id) == [first.id] && model.hasMore && !model.hasPrevious)
        await model.next(using: store)
        #expect(model.pageNumber == 2 && model.jobs.map(\.id) == [second.id] && !model.hasMore && model.hasPrevious)
        let secondLease = try await store.claim(second.id, duration: 60)
        #expect(secondLease != nil)
        await model.refresh(using: store)
        #expect(model.jobs.count == 1 && model.jobs.first?.state == .running)
        let third = try await store.enqueue(identity(chunk: "third"))
        await model.refresh(using: store)
        #expect(model.hasMore)
        await model.next(using: store)
        #expect(model.pageNumber == 3 && model.jobs.map(\.id) == [third.id] && !model.hasMore)
        await model.previous(using: store)
        #expect(model.pageNumber == 2 && model.jobs.map(\.id) == [second.id])
        await model.previous(using: store)
        #expect(model.pageNumber == 1 && model.jobs.map(\.id) == [first.id])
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

    @Test func terminalRetryRefreshesPageAndReportsStaleRequests() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("RecollectRetryList-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try JobStore(root: root)
        let job = try await store.enqueue(identity(chunk: "terminal-retry"))
        let candidate = try await store.claim(job.id, duration: 60)
        let lease = try #require(candidate)
        #expect(try await store.recordFailure(lease, disposition: .terminal, expectedRevision: 0) == .failedTerminal)
        let model = JobListModel()
        await model.refresh(using: store)
        let failed = try #require(model.jobs.first)
        await model.retry(failed, using: store)
        #expect(model.jobs.first?.state == .queued && model.jobs.first?.failureCount == 1)
        #expect(model.failure == nil)
        await model.retry(failed, using: store)
        #expect(model.jobs.first?.state == .queued && model.failure != nil)
    }

    @Test func confirmedRetryWaitsForAnInFlightRefresh() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("RecollectRetryRefresh-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try JobStore(root: root)
        let job = try await store.enqueue(identity(chunk: "retry-refresh"))
        let candidate = try await store.claim(job.id, duration: 60)
        let lease = try #require(candidate)
        #expect(try await store.recordFailure(lease, disposition: .terminal, expectedRevision: 0) == .failedTerminal)
        let gate = PageReadGate()
        let model = JobListModel(loadJobs: { store, cursor, limit in
            await gate.waitIfArmed()
            return try await store.registeredJobs(after: cursor, limit: limit)
        })
        await model.refresh(using: store)
        let failed = try #require(model.jobs.first)
        await gate.arm()
        let refresh = Task { await model.refresh(using: store) }
        defer { Task { await gate.release() }; refresh.cancel() }
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while !(await gate.isWaiting), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        let waiting = await gate.isWaiting
        try #require(waiting)
        let retry = Task { await model.retry(failed, using: store) }
        defer { retry.cancel() }
        try await Task.sleep(for: .milliseconds(100))
        #expect(try await store.registeredJobs().jobs.first?.state == .failedTerminal)
        await gate.release()
        await refresh.value
        await retry.value
        #expect(model.jobs.first?.state == .queued && model.jobs.first?.failureCount == 1)
    }

    @Test func observationRefreshesChangesAndStopsOnCancellation() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("RecollectJobObserve-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try JobStore(root: root)
        let job = try await store.enqueue(identity(chunk: "observed"))
        let model = JobListModel(pageSize: 1)
        let observation = Task { await model.observe(using: store, interval: .milliseconds(20)) }
        defer { observation.cancel() }
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while !model.hasLoaded, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        #expect(model.jobs.first?.state == .queued)
        let lease = try await store.claim(job.id, duration: 60)
        #expect(lease != nil)
        while model.jobs.first?.state != .running, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(model.jobs.first?.state == .running)
        observation.cancel()
        await observation.value
        #expect(!model.isBusy)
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

private actor PageReadGate {
    private var armed = false
    private var continuation: CheckedContinuation<Void, Never>?
    var isWaiting: Bool { continuation != nil }

    func arm() { armed = true }
    func waitIfArmed() async {
        guard armed else { return }
        armed = false
        await withCheckedContinuation { continuation = $0 }
    }
    func release() {
        continuation?.resume()
        continuation = nil
    }
}
