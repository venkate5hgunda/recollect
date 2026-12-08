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
            Button("Privacy Pause") { recorder.pause() }
                .keyboardShortcut("p", modifiers: [.command, .shift]).disabled(!recorder.isActive)
            Button("Resume Microphone") { recorder.resume() }.disabled(recorder.phase != .paused)
            Button("Stop Recording") { recorder.stop() }
                .keyboardShortcut(".", modifiers: [.command]).disabled(!recorder.isActive)
        }
    }
}

struct RecorderMenu: View {
    @Bindable var library: LibraryModel
    @Bindable var recorder: ManualRecorder
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Text(recorder.stateLabel)
        Text("Remote audio absent · screen off")
        Divider()
        Button("Open Recollect") { openWindow(id: "library") }
        Button("Record Microphone…") {
            openWindow(id: "library")
            recorder.showSetup = true
        }.disabled(recorder.isActive || library.isBusy)
        Button("Privacy Pause") { recorder.pause() }.disabled(!recorder.isActive)
        Button("Resume Microphone") { recorder.resume() }.disabled(recorder.phase != .paused)
        Button("Stop Recording") { recorder.stop() }.disabled(!recorder.isActive)
    }
}

struct RecorderMenuLabel: View {
    let phase: ManualRecorder.Phase
    var body: some View {
        HStack(spacing: 4) {
            Image(nsImage: BrandAssets.menuGlyph).renderingMode(.template)
            if phase != .idle {
                Image(systemName: phase.stateSymbol)
                    .foregroundStyle(phase == .recording ? Color.red : .primary)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Recollect · \(phase.statusLabel)")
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
