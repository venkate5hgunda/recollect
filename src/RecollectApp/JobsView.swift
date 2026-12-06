import RecollectCore
import SwiftUI

struct JobsView: View {
    let monitoring: JobMonitoring
    @State private var model = JobListModel()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Background Jobs").font(.title2.bold())
                Spacer()
                Button("Refresh") {
                    if let store = monitoring.store { Task { await model.refresh(using: store) } }
                }.disabled(monitoring.store == nil || model.isBusy)
            }
            Text("The current page refreshes while this window is open. Processing is not yet available; estimated completion is unknown. Running jobs pause only after their worker acknowledges the request.")
                .font(.callout).foregroundStyle(.secondary)
            if let failure = monitoring.failure {
                JobMonitoringNotice(text: failure) { monitoring.start() }
            }
            if let failure = model.failure { BrandNotice(text: failure, kind: .warning) }
            if (monitoring.store == nil || !model.hasLoaded) && monitoring.failure == nil && model.failure == nil {
                ProgressView("Opening background jobs…")
                Spacer()
            } else if monitoring.store != nil && model.hasLoaded && model.jobs.isEmpty && model.failure == nil {
                ContentUnavailableView("No background jobs", systemImage: "tray", description: Text("Jobs will appear here when processing is available."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(model.jobs) { job in
                        JobRow(job: job, disabled: model.isBusy || monitoring.store == nil,
                               pause: { if let store = monitoring.store { Task { await model.pause(job.id, using: store) } } },
                               resume: { if let store = monitoring.store { Task { await model.resume(job.id, using: store) } } })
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

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(job.identity.stage).font(.headline).lineLimit(1)
                Text(status).font(.callout)
                if job.failureCount > 0 { Text("Failed attempts: \(job.failureCount)") }
                if let retryAt = job.retryAt { Text("Earliest retry: \(retryAt.formatted())") }
                if let checkpoint = job.checkpoint {
                    if let total = checkpoint.totalUnits {
                        Text("Completed \(checkpoint.completedUnits) of \(total) units · \(total - checkpoint.completedUnits) remaining")
                    } else {
                        Text("Completed \(checkpoint.completedUnits) units · total unknown")
                    }
                } else { Text("Progress unknown") }
            }
            Spacer()
            if canPause { Button("Pause", action: pause).disabled(disabled) }
            if job.state == .paused { Button("Resume", action: resume).disabled(disabled) }
        }
        .padding(.vertical, 6)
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
        case .failedRetryable: "Retry pending · automatic scheduling unavailable"
        case .failedTerminal: "Failed · review required"
        }
    }
}
