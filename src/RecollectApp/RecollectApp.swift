import SwiftUI
import AppKit

@main
struct RecollectApp: App {
    @Environment(\.openWindow) private var openWindow
    @NSApplicationDelegateAdaptor(RecordingAppDelegate.self) private var delegate
    @State private var library: LibraryModel
    @State private var recorder: ManualRecorder

    init() {
        if CommandLine.arguments.contains("--verify-brand-resources") {
            precondition(BrandAssets.bundle.bundleURL.path.hasPrefix(Bundle.main.bundleURL.path + "/"), "Brand resources must come from the packaged app")
            for name in ["LockupLight", "LockupDark", "VerticalLight", "VerticalDark", "AppIconMaster"] {
                precondition(BrandAssets.image(name).isValid)
            }
            precondition(BrandAssets.menuGlyph.isValid)
            guard let icon = Bundle.main.url(forResource: "Recollect", withExtension: "icns"),
                  NSImage(contentsOf: icon)?.isValid == true else { preconditionFailure("Missing native app icon") }
            print("Verified packaged brand resources and native app icon")
            exit(0)
        }
        let model = LibraryModel()
        _library = State(initialValue: model)
        _recorder = State(initialValue: ManualRecorder(library: model))
    }

    var body: some Scene {
        WindowGroup(id: "library") {
            LibraryView(model: library, recorder: recorder)
                .frame(minWidth: 760, minHeight: 520)
                .onAppear { delegate.recorder = recorder }
        }
        .defaultSize(width: 1050, height: 700)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("About Recollect") { openWindow(id: "about") }
            }
            CommandGroup(replacing: .newItem) {
                Button("Import Files…") { library.chooseFiles() }
                    .keyboardShortcut("o")
                    .disabled(library.isBusy || recorder.isActive)
            }
            CommandMenu("Recording") {
                Button("Record Microphone…") { recorder.showSetup = true }
                    .keyboardShortcut("r", modifiers: [.command, .shift])
                    .disabled(recorder.isActive || library.isBusy)
                Button("Privacy Pause") { recorder.pause() }
                    .keyboardShortcut("p", modifiers: [.command, .shift]).disabled(!recorder.isActive)
                Button("Resume Microphone") { recorder.resume() }.disabled(recorder.phase != .paused)
                Button("Stop Recording") { recorder.stop() }
                    .keyboardShortcut(".", modifiers: [.command]).disabled(!recorder.isActive)
            }
        }
        Window("About Recollect", id: "about") {
            AboutView()
        }.defaultSize(width: 520, height: 660)
        MenuBarExtra {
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
        } label: {
            HStack(spacing: 4) {
                Image(nsImage: BrandAssets.menuGlyph).renderingMode(.template)
                if recorder.isActive {
                    Image(systemName: menuStateSymbol)
                        .foregroundStyle(recorder.phase == .recording ? Color.red : .primary)
                }
            }.accessibilityLabel("Recollect · \(recorder.stateLabel)")
        }
    }

    private var menuStateSymbol: String {
        switch recorder.phase {
        case .recording: "record.circle.fill"
        case .paused: "pause.circle"
        case .preparing, .sealing, .stopping: "clock"
        case .idle: "mic.slash"
        }
    }
}

@MainActor
final class RecordingAppDelegate: NSObject, NSApplicationDelegate {
    var recorder: ManualRecorder?
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let recorder, recorder.isActive else { return .terminateNow }
        Task {
            await recorder.shutdown()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
