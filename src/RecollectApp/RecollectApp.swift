import SwiftUI
import AppKit

@main
struct RecollectApp: App {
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
        .commands { ApplicationCommands(library: library, recorder: recorder) }
        Window("About Recollect", id: "about") {
            AboutView()
        }.defaultSize(width: 520, height: 660)
        MenuBarExtra {
            RecorderMenu(library: library, recorder: recorder)
        } label: {
            RecorderMenuLabel(phase: recorder.phase)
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
