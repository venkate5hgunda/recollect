import RecollectCore
import SwiftUI

struct JobsView: View {
    let monitoring: JobMonitoring
    @State private var model = JobListModel()
    @State private var retryCandidate: RegisteredJob?
    @State private var cancelCandidate: RegisteredJob?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Background Jobs").font(.title2.bold())
                Spacer()
                Button("Refresh") {
                    if let store = monitoring.store { Task { await model.refresh(using: store) } }
                }.disabled(monitoring.store == nil || model.isBusy)
            }
            Text("The current page refreshes while this window is open. Running jobs pause after their worker acknowledges the request.")
                .font(.callout).foregroundStyle(.secondary)
            if let failure = monitoring.failure {
                JobMonitoringNotice(text: failure) { monitoring.start() }
            }
            if let failure = model.failure { BrandNotice(text: failure, kind: .warning) }
            if (monitoring.store == nil || !model.hasLoaded) && monitoring.failure == nil && model.failure == nil {
                ProgressView("Opening background jobs…")
                Spacer()
            } else if monitoring.store != nil && model.hasLoaded && model.jobs.isEmpty && model.failure == nil {
                ContentUnavailableView("No background jobs", systemImage: "tray", description: Text("Transcription jobs appear here after they are queued."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(model.jobs) { job in
                        JobRow(job: job, disabled: model.isBusy || monitoring.store == nil,
                               pause: { if let store = monitoring.store { Task { await model.pause(job.id, using: store) } } },
                               resume: { if let store = monitoring.store { Task { await model.resume(job.id, using: store) } } },
                               retry: { retryCandidate = job }, cancel: { cancelCandidate = job })
                    }
                }
            }
            if model.hasLoaded {
                HStack {
                    Button("Previous") { if let store = monitoring.store { Task { await model.previous(using: store) } } }
                        .disabled(monitoring.store == nil || model.isBusy || !model.hasPrevious)
                    Text("Page \(model.pageNumber)").accessibilityLabel("Page \(model.pageNumber)")
                    Button("Next") { if let store = monitoring.store { Task { await model.next(using: store) } } }
                        .disabled(monitoring.store == nil || model.isBusy || !model.hasMore)
                }
            }
        }
        .padding(20).frame(minWidth: 600, maxWidth: .infinity, minHeight: 420, maxHeight: .infinity, alignment: .topLeading)
        .background(BrandPalette.canvas)
        .alert("Retry failed job?", isPresented: Binding(
            get: { retryCandidate != nil }, set: { if !$0 { retryCandidate = nil } }
        ), presenting: retryCandidate) { job in
            Button("Queue Retry") {
                if let store = monitoring.store { Task { await model.retry(job, using: store) } }
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("This queues the same job for another worker claim and keeps its recorded failures.")
        }
        .alert("Cancel job?", isPresented: Binding(
            get: { cancelCandidate != nil }, set: { if !$0 { cancelCandidate = nil } }
        ), presenting: cancelCandidate) { job in
            Button("Cancel Job", role: .destructive) {
                if let store = monitoring.store { Task { await model.cancel(job.id, using: store) } }
            }
            Button("Keep Job", role: .cancel) {}
        } message: { _ in
            Text("This marks the job cancelled. It does not delete the source or output, stop a running worker immediately, or undo work already performed.")
        }
        .task(id: monitoring.store != nil, priority: .utility) {
            if let store = monitoring.store { await model.observe(using: store) }
        }
    }
}

struct JobRow: View {
    let job: RegisteredJob
    let disabled: Bool
    let pause: () -> Void
    let resume: () -> Void
    let retry: () -> Void
    let cancel: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(job.identity.stage == SpeechChunkArtifact.stage ? "Transcription" : job.identity.stage)
                    .font(.headline).lineLimit(1)
                Text(status).font(.callout)
                if job.state == .completed, job.identity.stage == SpeechChunkArtifact.stage {
                    Text("Open the source recording to review available transcripts.")
                }
                Text(job.workerClaimCount == 1 ? "1 worker claim" : "\(job.workerClaimCount) worker claims")
                    .help("Counts each time a worker takes the job, including after a retry or an expired claim.")
                if job.failureCount > 0 {
                    Text(job.failureReason.map { "Last failure: \(failureLabel($0))" } ?? "Failure details are not recorded.")
                    Text("Failed attempts: \(job.failureCount)")
                }
                if let retryAt = job.retryAt { Text("Earliest retry: \(retryAt.formatted())") }
                if let checkpoint = job.checkpoint {
                    if let total = checkpoint.totalUnits {
                        Text("Completed \(checkpoint.completedUnits) of \(total) units · \(total - checkpoint.completedUnits) remaining")
                    } else {
                        Text("Completed \(checkpoint.completedUnits) units · total unknown")
                    }
                } else if job.identity.stage == SpeechChunkArtifact.stage {
                    Text(job.state == .completed ? "1 of 1 chunks complete" : "0 of 1 chunks complete")
                } else { Text("Progress unknown") }
                if job.state != .completed, job.state != .failedTerminal, job.state != .cancelled {
                    Text("Estimated completion is unknown.")
                }
            }
            Spacer()
            if canPause { Button("Pause", action: pause).disabled(disabled) }
            if job.state == .paused { Button("Resume", action: resume).disabled(disabled) }
            if job.state == .failedTerminal { Button("Retry…", action: retry).disabled(disabled) }
            if job.state != .cancelled && job.state != .completed {
                Button("Cancel…", action: cancel).disabled(disabled)
            }
        }
        .padding(.vertical, 6)
    }

    private func failureLabel(_ reason: JobFailureReason) -> String {
        switch reason {
        case .networkUnavailable: "Network unavailable"
        case .rateLimited: "Service rate limit"
        case .authentication: "Authentication failed"
        case .unsupportedInput: "Unsupported input"
        case .invalidOutput: "Output validation failed"
        case .storageUnavailable: "Storage unavailable"
        }
    }

    private var canPause: Bool {
        switch job.state {
        case .queued, .running, .waitingForResource, .waitingForNetwork, .waitingForModel, .failedRetryable: true
        default: false
        }
    }
    private var status: String {
        switch job.state {
        case .queued: "Queued"
        case .running: "Running"
        case .pauseRequested: "Pause requested · waiting for worker"
        case .paused: "Paused"
        case .cancelled: "Cancelled"
        case .waitingForResource: "Waiting for resources"
        case .waitingForNetwork: "Waiting for network"
        case .waitingForModel: "Waiting for model"
        case .failedRetryable: "Retry pending"
        case .failedTerminal: "Failed · review required"
        case .completed: "Completed"
        }
    }
}
