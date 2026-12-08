import Foundation
import Testing
@testable import RecollectApp

// Opening several durable stores at once can starve the observers on shared runners;
// these tests check lifecycle behavior, not a three-second startup performance target.
@Suite(.serialized)
@MainActor
struct JobMonitoringTests {
    @Test func failuresAreVisibleAndCanBeRetried() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = JobMonitoring(root: root) { _ in throw MonitorFailure() }
        model.start()
        model.start()
        try await eventually { model.failure != nil }
        #expect(!model.isRunning)
        model.start()
        #expect(model.failure == nil && model.isRunning)
        try await eventually { model.failure != nil }
        model.stop()
    }

    @Test func stoppingDoesNotReportCancellationAsFailure() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let probe = MonitorProbe()
        let model = JobMonitoring(root: root) { _ in
            await probe.markStarted()
            try await Task.sleep(for: .seconds(60))
        }
        model.start()
        let deadline = ContinuousClock.now.advanced(by: .seconds(15))
        while !(await probe.started), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        #expect(await probe.started)
        model.stop()
        try await Task.sleep(for: .milliseconds(50))
        #expect(!model.isRunning && model.failure == nil)
    }

    @Test func retryFailureStopsNetworkSiblingAndIsVisible() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let network = MonitorProbe()
        let model = JobMonitoring(root: root, runRetryMonitor: { _ in
            while !(await network.started) { try await Task.sleep(for: .milliseconds(5)) }
            throw MonitorFailure()
        }, runMonitor: { _ in
            await network.markStarted()
            do { try await Task.sleep(for: .seconds(60)) }
            catch { await network.markStopped(); throw error }
        })
        model.start()
        try await eventually { model.failure != nil }
        #expect(!model.isRunning)
        #expect(await network.stopped)
        model.stop()
    }

    @Test func stoppingCancelsBothMonitors() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let network = MonitorProbe(), retry = MonitorProbe()
        let model = JobMonitoring(root: root, runRetryMonitor: { _ in
            await retry.markStarted()
            do { try await Task.sleep(for: .seconds(60)) }
            catch { await retry.markStopped(); throw error }
        }, runMonitor: { _ in
            await network.markStarted()
            do { try await Task.sleep(for: .seconds(60)) }
            catch { await network.markStopped(); throw error }
        })
        model.start()
        let deadline = ContinuousClock.now.advanced(by: .seconds(15))
        while ContinuousClock.now < deadline {
            let networkStarted = await network.started
            let retryStarted = await retry.started
            if networkStarted && retryStarted { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        let networkStarted = await network.started
        let retryStarted = await retry.started
        #expect(networkStarted && retryStarted)
        model.stop()
        let stopDeadline = ContinuousClock.now.advanced(by: .seconds(15))
        while ContinuousClock.now < stopDeadline {
            let networkStopped = await network.stopped
            let retryStopped = await retry.stopped
            if networkStopped && retryStopped { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        let networkStopped = await network.stopped
        let retryStopped = await retry.stopped
        #expect(networkStopped && retryStopped)
        #expect(model.failure == nil && !model.isRunning)
    }

    private func temporaryRoot() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("RecollectJobMonitor-\(UUID())")
    }

    private func eventually(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(15))
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        #expect(condition())
        if !condition() { throw MonitorFailure() }
    }
}
private struct MonitorFailure: Error {}

private actor MonitorProbe {
    private(set) var started = false
    private(set) var stopped = false
    func markStarted() { started = true }
    func markStopped() { stopped = true }
}
