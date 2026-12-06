import SwiftUI
import AppKit

@main
struct RecollectApp: App {
    @NSApplicationDelegateAdaptor(RecordingAppDelegate.self) private var delegate
    @State private var library: LibraryModel
    @State private var recorder: ManualRecorder
    @State private var jobMonitoring: JobMonitoring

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
        _jobMonitoring = State(initialValue: JobMonitoring())
    }

    var body: some Scene {
        WindowGroup(id: "library") {
            LibraryView(model: library, recorder: recorder, jobMonitoring: jobMonitoring)
                .frame(minWidth: 760, minHeight: 520)
                .onAppear {
                    delegate.library = library
                    delegate.recorder = recorder
                    delegate.jobMonitoring = jobMonitoring
                    jobMonitoring.start()
                }
        }
        .defaultSize(width: 1050, height: 700)
        .commands { ApplicationCommands(library: library, recorder: recorder) }
        Window("Background Jobs", id: "jobs") {
            JobsView(monitoring: jobMonitoring).onAppear { jobMonitoring.start() }
        }.defaultSize(width: 720, height: 520)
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
    var library: LibraryModel?
    var jobMonitoring: JobMonitoring?
    // Injected in tests so termination decisions can be exercised without a modal dialog.
    var noteQuitPrompt: @MainActor (NoteQuitReason) -> Bool = RecordingAppDelegate.showNoteQuitPrompt

    enum NoteQuitReason: Equatable { case operationInProgress, unsavedChanges, changedDuringShutdown }

    private static func showNoteQuitPrompt(_ reason: NoteQuitReason) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        switch reason {
        case .operationInProgress:
            alert.messageText = "Notes are still being saved or loaded"
            alert.informativeText = "Wait for the note operation to finish before quitting."
            alert.addButton(withTitle: "Keep Recollect Open")
            alert.runModal()
            return false
        case .unsavedChanges, .changedDuringShutdown:
            alert.messageText = "Quit with unsaved notes?"
            alert.informativeText = reason == .changedDuringShutdown
                ? "Recording has stopped. Notes changed while it was stopping; keep Recollect open to save them."
                : "Unsaved note edits will be lost. Keep Recollect open to save them."
            alert.addButton(withTitle: "Keep Editing")
            alert.addButton(withTitle: "Discard and Quit")
            return alert.runModal() == .alertSecondButtonReturn
        }
    }

    func mayQuitWithNotes(hasOperations: Bool, hasUnsavedNotes: Bool,
                          changedDuringShutdown: Bool = false) -> Bool {
        if hasOperations {
            _ = noteQuitPrompt(.operationInProgress)
            return false
        }
        return !hasUnsavedNotes || noteQuitPrompt(changedDuringShutdown ? .changedDuringShutdown : .unsavedChanges)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard mayQuitWithNotes(hasOperations: library?.hasNoteOperations == true,
                               hasUnsavedNotes: library?.hasUnsavedNotes == true) else {
            return .terminateCancel
        }
        // A previously scheduled operation may have started while the modal alert was open.
        if library?.hasNoteOperations == true {
            _ = noteQuitPrompt(.operationInProgress)
            return .terminateCancel
        }
        let approvedDrafts = library?.unsavedNotesSnapshot ?? [:]
        jobMonitoring?.stop()
        guard let recorder, recorder.isActive else { return .terminateNow }
        Task {
            await recorder.shutdown()
            // Shutdown can suspend while a user edits or starts saving another note. Do not
            // treat the earlier discard choice as approval for newly changed drafts.
            let changedDrafts = (library?.unsavedNotesSnapshot ?? [:]) != approvedDrafts
            let mayQuit = mayQuitWithNotes(hasOperations: library?.hasNoteOperations == true,
                                           hasUnsavedNotes: changedDrafts && library?.hasUnsavedNotes == true,
                                           changedDuringShutdown: true)
            if !mayQuit { jobMonitoring?.start() }
            sender.reply(toApplicationShouldTerminate: mayQuit)
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) { jobMonitoring?.stop() }
}
