import SwiftUI
import AppKit

@main
struct RecollectApp: App {
    @NSApplicationDelegateAdaptor(RecordingAppDelegate.self) private var delegate
    @State private var library: LibraryModel
    @State private var recorder: ManualRecorder

    init() {
        let model = LibraryModel()
        _library = State(initialValue: model)
        _recorder = State(initialValue: ManualRecorder(library: model))
    }

    var body: some Scene {
        WindowGroup {
            LibraryView(model: library, recorder: recorder)
                .frame(minWidth: 760, minHeight: 480)
                .onAppear { delegate.recorder = recorder }
        }
        .defaultSize(width: 1050, height: 700)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Import Files…") { library.chooseFiles() }
                    .keyboardShortcut("o")
                    .disabled(library.isBusy || recorder.isActive)
            }
            CommandMenu("Recording") {
                Button("Record Microphone…") { recorder.showSetup = true }
                    .disabled(recorder.isActive || library.isBusy)
                Button("Privacy Pause") { recorder.pause() }
                    .keyboardShortcut("p", modifiers: [.command, .shift]).disabled(!recorder.isActive)
                Button("Resume Microphone") { recorder.resume() }.disabled(recorder.phase != .paused)
                Button("Stop Recording") { recorder.stop() }
                    .keyboardShortcut(".", modifiers: [.command]).disabled(!recorder.isActive)
            }
        }
        MenuBarExtra {
            Text(recorder.stateLabel)
            Text("Remote audio absent · screen off")
            Button("Privacy Pause") { recorder.pause() }.disabled(!recorder.isActive)
            Button("Resume Microphone") { recorder.resume() }.disabled(recorder.phase != .paused)
            Button("Stop Recording") { recorder.stop() }.disabled(!recorder.isActive)
        } label: {
            Label(recorder.stateLabel, systemImage: recorder.phase == .recording ? "record.circle.fill" : "mic.slash")
        }
    }
}

@MainActor
final class RecordingAppDelegate: NSObject, NSApplicationDelegate {
    var recorder: ManualRecorder?
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let recorder, recorder.isActive else { return .terminateNow }
        Task {
            await recorder.stopAndWait()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
