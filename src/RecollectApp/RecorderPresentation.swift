import SwiftUI

/// Shared by actual controls and synthetic native snapshots. No device access for visual QA.
struct RecorderStrip: View {
    let phase: ManualRecorder.Phase
    let elapsed: Double
    let level: Double
    let savedSegments: Int
    let deviceName: String
    let pendingCount: Int
    let warning: String?
    let start: () -> Void
    let resume: () -> Void
    let pause: () -> Void
    let stop: () -> Void
    let recover: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 16) { status; Spacer(minLength: 8); actions }
                VStack(alignment: .leading, spacing: 12) { status; actions }
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 16) { microphone; capabilityLimit }
                VStack(alignment: .leading, spacing: 8) { microphone; capabilityLimit }
            }
            if let warning { BrandNotice(text: warning, kind: .warning) }
        }
        .padding(16).frame(maxWidth: .infinity, alignment: .leading)
        .background(BrandPalette.surface).overlay(alignment: .top) { Divider() }
    }

    private var status: some View {
        HStack(spacing: 12) {
            Label(stateText, systemImage: stateSymbol)
                .font(.body.weight(.semibold)).foregroundStyle(stateColor)
                .fixedSize(horizontal: false, vertical: true)
            if phase != .idle {
                Text(Duration.seconds(elapsed), format: .time(pattern: .hourMinuteSecond))
                    .monospacedDigit().accessibilityLabel("Session elapsed time").layoutPriority(1)
                Text("\(savedSegments) saved").foregroundStyle(.secondary)
            }
        }.accessibilityElement(children: .combine)
    }

    private var actions: some View {
        HStack(spacing: 8) {
            if phase == .idle {
                if pendingCount > 0 {
                    Button("Recover \(pendingCount) Pending", action: recover)
                        .help("Recover abandoned microphone segments. Active writers are excluded.")
                }
                BrandPrimaryButton(title: "Record Microphone…", symbol: "record.circle", action: start)
            } else {
                if phase == .paused {
                    BrandPrimaryButton(title: "Resume", symbol: "play.fill", action: resume)
                } else {
                    Button("Privacy Pause", systemImage: "pause.fill", action: pause)
                        .keyboardShortcut("p", modifiers: [.command, .shift])
                        .disabled(phase == .stopping)
                }
                Button("Stop", systemImage: "stop.fill", action: stop)
                    .tint(.red).keyboardShortcut(".", modifiers: [.command])
                    .disabled(phase == .stopping)
            }
        }
        .buttonStyle(.bordered).controlSize(.regular)
        .fixedSize(horizontal: true, vertical: false)
    }

    private var microphone: some View {
        HStack(spacing: 8) {
            Image(systemName: "mic").foregroundStyle(.secondary).accessibilityHidden(true)
            ProgressView(value: level).tint(BrandPalette.information).frame(width: 96)
                .accessibilityLabel("Microphone signal level")
                .accessibilityValue("\(Int(level * 100)) percent")
            Text(deviceName).lineLimit(1).truncationMode(.middle)
                .foregroundStyle(.secondary).help(deviceName)
        }.font(.callout)
    }

    private var capabilityLimit: some View {
        Label("Remote audio absent · Screen off", systemImage: "speaker.slash")
            .font(.callout).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var stateText: String {
        switch phase {
        case .idle: "Microphone idle"
        case .preparing: "Preparing microphone"
        case .recording: "Recording microphone only"
        case .sealing: "Saving segment · microphone off"
        case .paused: "Paused · microphone off"
        case .stopping: "Stopping · microphone off"
        }
    }
    private var stateSymbol: String {
        switch phase {
        case .recording: "record.circle.fill"
        case .paused: "pause.circle"
        case .preparing, .sealing, .stopping: "clock"
        case .idle: "mic.slash"
        }
    }
    private var stateColor: Color {
        switch phase {
        case .recording: BrandPalette.recording
        case .paused: BrandPalette.warning
        case .preparing, .sealing, .stopping: BrandPalette.information
        case .idle: .secondary
        }
    }
}

struct CaptureSetupView: View {
    let cancel: () -> Void
    let start: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Record microphone audio").font(.title2.weight(.semibold))
                Text("Record only when you are authorized to capture the conversation.").foregroundStyle(.secondary)
            }
            Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 12) {
                GridRow { Label("Source", systemImage: "mic"); Text("Mac’s default microphone") }
                GridRow { Label("Storage", systemImage: "internaldrive"); Text("Your local library") }
                GridRow { Label("Remote audio", systemImage: "speaker.slash"); Text("Absent") }
                GridRow { Label("Screen video", systemImage: "video.slash"); Text("Off") }
            }.font(.body)
            Divider()
            BrandNotice(text: "This slice does not capture both sides of meetings or phone calls. Microphone routes require qualification on your Mac.", kind: .warning)
            Text("Audio is saved in short segments with gaps while files are sealed. Privacy Pause releases the microphone. Resume is explicit.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 12) {
                Spacer()
                Button("Cancel", role: .cancel, action: cancel).keyboardShortcut(.cancelAction)
                BrandPrimaryButton(title: "Start Recording", symbol: "record.circle", requestsInitialFocus: true, action: start)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24).frame(width: 520).background(BrandPalette.canvas).tint(BrandPalette.information)
    }
}
