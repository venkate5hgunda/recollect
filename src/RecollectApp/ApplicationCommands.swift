import SwiftUI

struct ApplicationCommands: Commands {
    @Bindable var library: LibraryModel
    @Bindable var recorder: ManualRecorder
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button("About Recollect") { openWindow(id: "about") }
        }
        CommandGroup(replacing: .newItem) {
            Button("Import Files…") {
                openWindow(id: "library")
                library.chooseFiles()
            }.keyboardShortcut("o").disabled(library.isBusy || recorder.isActive)
            Button("Import Folder…") {
                openWindow(id: "library")
                library.chooseFolder()
            }.disabled(library.isBusy || recorder.isActive)
            Button("Import Source Package…") {
                openWindow(id: "library")
                library.chooseSourcePackage()
            }.disabled(library.isBusy || recorder.isActive)
        }
        CommandMenu("Recording") {
            Button("Record Microphone…") {
                openWindow(id: "library")
                recorder.showSetup = true
            }.keyboardShortcut("r", modifiers: [.command, .shift]).disabled(recorder.isActive || library.isBusy)
            Button("Privacy Pause") {
                ScreenStillCapture.shared.privacyPauseClip()
                recorder.pause()
            }
                .keyboardShortcut("p", modifiers: [.command, .shift])
                .disabled(!recorder.isActive && ScreenStillCapture.shared.clipPhase == nil)
            Button("Resume Microphone") { recorder.resume() }.disabled(recorder.phase != .paused)
            Button("Resume Screen Session") { ScreenStillCapture.shared.resumeSession() }
                .disabled(ScreenStillCapture.shared.clipPhase != .paused)
            Button("Stop Recording") { ScreenStillCapture.shared.stopClip(); recorder.stop() }
                .keyboardShortcut(".", modifiers: [.command])
                .disabled(!recorder.isActive && ScreenStillCapture.shared.clipPhase == nil)
        }
    }
}

struct RecorderMenu: View {
    @Bindable var library: LibraryModel
    @Bindable var recorder: ManualRecorder
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Text(ScreenStillCapture.shared.clipPhase?.rawValue ?? recorder.stateLabel)
        if let source = ScreenStillCapture.shared.activeSourceDescription { Text(source) }
        ForEach(ScreenStillCapture.shared.audioWarnings, id: \.self) { Text($0) }
        if ScreenStillCapture.shared.clipPhase == nil { Text("Remote audio absent") }
        Divider()
        Button("Open Recollect") { openWindow(id: "library") }
        Button("Record Microphone…") {
            openWindow(id: "library")
            recorder.showSetup = true
        }.disabled(recorder.isActive || library.isBusy)
        Button("Privacy Pause") {
            ScreenStillCapture.shared.privacyPauseClip()
            recorder.pause()
        }
            .disabled(!recorder.isActive && ScreenStillCapture.shared.clipPhase == nil)
        Button("Resume Microphone") { recorder.resume() }.disabled(recorder.phase != .paused)
        if ScreenStillCapture.shared.clipPhase == .paused {
            Button("Resume Screen Session") { ScreenStillCapture.shared.resumeSession() }
        }
        Button("Stop Recording") { ScreenStillCapture.shared.stopClip(); recorder.stop() }
            .disabled(!recorder.isActive && ScreenStillCapture.shared.clipPhase == nil)
    }
}

struct RecorderMenuLabel: View {
    let phase: ManualRecorder.Phase
    var screenPhase: ScreenStillCapture.ClipPhase? = nil
    var elapsed: Duration? = nil
    var audioWarnings: [String] = []

    var body: some View {
        HStack(spacing: 4) {
            Image(nsImage: BrandAssets.menuGlyph).renderingMode(.template)
            if let screenPhase {
                Image(systemName: screenPhase.isRecording ? "record.circle.fill" : screenPhase == .paused ? "pause.circle" : "clock")
                    .foregroundStyle(screenPhase.isRecording ? Color.red : .primary)
            } else if phase != .idle {
                Image(systemName: phase.stateSymbol)
                    .foregroundStyle(phase == .recording ? Color.red : .primary)
            }
            if !audioWarnings.isEmpty { Image(systemName: "exclamationmark.triangle") }
            if let elapsed {
                Text(elapsed, format: .time(pattern: .hourMinuteSecond))
                    .monospacedDigit()
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Recollect · \(screenPhase?.rawValue ?? phase.statusLabel)")
        .accessibilityValue(([elapsed?.formatted(.time(pattern: .hourMinuteSecond))].compactMap { $0 } + audioWarnings)
            .joined(separator: " "))
    }
}

extension ManualRecorder.Phase {
    var statusLabel: String {
        switch self {
        case .idle: "Microphone idle"
        case .preparing: "Preparing microphone"
        case .recording: "Recording microphone only"
        case .sealing: "Saving segment · microphone off"
        case .paused: "Paused · microphone off"
        case .stopping: "Stopping · microphone off"
        }
    }
    var stateSymbol: String {
        switch self {
        case .recording: "record.circle.fill"
        case .paused: "pause.circle"
        case .preparing, .sealing, .stopping: "clock"
        case .idle: "mic.slash"
        }
    }
}
