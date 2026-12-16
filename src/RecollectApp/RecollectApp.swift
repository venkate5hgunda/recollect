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
        Settings {
            TabView {
                LocalProcessingSettings(preferences: library.localProcessing)
                    .tabItem { Label("Processing", systemImage: "waveform") }
                LocalArchiveSettings(model: library)
                    .tabItem { Label("Archives", systemImage: "externaldrive") }
            }
            .frame(width: 560, height: 420)
        }
        MenuBarExtra {
            RecorderMenu(library: library, recorder: recorder)
        } label: {
            let capture = ScreenStillCapture.shared
            if let screenPhase = capture.clipPhase {
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    RecorderMenuLabel(phase: recorder.phase, screenPhase: screenPhase, elapsed: capture.elapsed,
                                      audioWarnings: capture.audioWarnings)
                }
            } else {
                RecorderMenuLabel(phase: recorder.phase, elapsed: recorder.isActive ? .seconds(recorder.elapsed) : nil)
            }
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

    enum NoteQuitReason: Equatable { case operationInProgress, unsavedChanges, changedDuringShutdown, changedDuringPrompt }

    private static func showNoteQuitPrompt(_ reason: NoteQuitReason) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        switch reason {
        case .operationInProgress:
            alert.messageText = "Edits are still being saved or loaded"
            alert.informativeText = "Wait for the operation to finish before quitting."
            alert.addButton(withTitle: "Keep Recollect Open")
            alert.runModal()
            return false
        case .changedDuringPrompt:
            alert.messageText = "Edits changed while quitting"
            alert.informativeText = "Review the newer edits, then quit again when you are ready."
            alert.addButton(withTitle: "Keep Recollect Open")
            alert.runModal()
            return false
        case .unsavedChanges, .changedDuringShutdown:
            alert.messageText = "Quit with unsaved edits?"
            alert.informativeText = reason == .changedDuringShutdown
                ? "Edits changed while quitting; keep Recollect open to review and save them."
                : "Unsaved notes and transcript corrections will be lost. Keep Recollect open to save them."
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
        let approvedDrafts = library?.unsavedNotesSnapshot ?? [:]
        let approvedCorrections = library?.unsavedCorrectionsSnapshot ?? [:]
        guard mayQuitWithNotes(hasOperations: library?.hasNoteOperations == true || library?.hasCorrectionOperations == true,
                               hasUnsavedNotes: library?.hasUnsavedNotes == true || library?.hasUnsavedCorrections == true) else {
            return .terminateCancel
        }
        // A previously scheduled operation may have started while the modal alert was open.
        if library?.hasNoteOperations == true || library?.hasCorrectionOperations == true {
            _ = noteQuitPrompt(.operationInProgress)
            return .terminateCancel
        }
        // A modal quit prompt can allow another window to edit while it is displayed.
        // Require a new quit attempt if the text approved for discard changed.
        guard (library?.unsavedNotesSnapshot ?? [:]) == approvedDrafts,
              (library?.unsavedCorrectionsSnapshot ?? [:]) == approvedCorrections else {
            _ = noteQuitPrompt(.changedDuringPrompt)
            return .terminateCancel
        }
        jobMonitoring?.stop()
        guard let recorder, recorder.isActive || ScreenStillCapture.shared.clipPhase != nil else { return .terminateNow }
        Task {
            await ScreenStillCapture.shared.finishClipForQuit(using: recorder.processingCoordinator)
            await recorder.shutdown()
            // Shutdown can suspend while a user edits or starts saving another note. Do not
            // treat the earlier discard choice as approval for newly changed drafts.
            let shutdownNotes = library?.unsavedNotesSnapshot ?? [:]
            let shutdownCorrections = library?.unsavedCorrectionsSnapshot ?? [:]
            let changedDrafts = shutdownNotes != approvedDrafts || shutdownCorrections != approvedCorrections
            let allowed = mayQuitWithNotes(hasOperations: library?.hasNoteOperations == true || library?.hasCorrectionOperations == true,
                                           hasUnsavedNotes: changedDrafts && (library?.hasUnsavedNotes == true || library?.hasUnsavedCorrections == true),
                                           changedDuringShutdown: true)
            let mayQuit = allowed && library?.hasNoteOperations != true && library?.hasCorrectionOperations != true &&
                (library?.unsavedNotesSnapshot ?? [:]) == shutdownNotes &&
                (library?.unsavedCorrectionsSnapshot ?? [:]) == shutdownCorrections
            if !mayQuit { jobMonitoring?.start() }
            sender.reply(toApplicationShouldTerminate: mayQuit)
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        jobMonitoring?.stop()
        library?.stopCorrectionDeletionMonitoring()
    }
}
