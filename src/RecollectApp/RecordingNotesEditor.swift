import Observation
import RecollectCore
import SwiftUI

/// Drafts live for the lifetime of the library model, including while another recording is selected.
@MainActor @Observable
final class RecordingNotesDraft {
    private var storedText = ""
    var text: String {
        get { storedText }
        set { if !invalidated { storedText = newValue } }
    }
    private(set) var invalidated = false
    private(set) var savedText = ""
    private(set) var revision: UUID?
    private(set) var loaded = false
    private(set) var busy = false
    private(set) var message: String?

    var isDirty: Bool { loaded && text != savedText }

    @discardableResult
    func appendExcerpt(_ excerpt: String) -> Bool {
        guard !invalidated, loaded, !busy, !excerpt.isEmpty else { return false }
        let separator = text.isEmpty ? "" : "\n\n"
        guard text.utf8.count + separator.utf8.count + excerpt.utf8.count <= RecordingNote.maximumTextBytes else { return false }
        text += separator + excerpt
        return true
    }

    func load(id: UUID, model: LibraryModel, discardEdits: Bool = false) async {
        guard !invalidated, !busy, !loaded || discardEdits else { return }
        let textAtRequest = text
        busy = true
        defer { busy = false }
        do {
            let store = try await model.openLibrary()
            guard !invalidated else { return }
            let note = try await store.note(for: id)
            guard !invalidated else { return }
            guard text == textAtRequest else {
                message = "Notes changed while reloading. Reload again to replace these edits."
                return
            }
            text = note?.text ?? ""
            savedText = text
            revision = note?.revision
            loaded = true
            message = nil
        } catch {
            guard !invalidated else { return }
            message = error.localizedDescription
        }
    }

    func save(id: UUID, model: LibraryModel) async {
        guard !invalidated, loaded, !busy, isDirty else { return }
        busy = true
        defer { busy = false }
        let submitted = text
        do {
            let store = try await model.openLibrary()
            guard !invalidated else { return }
            let note = try await store.saveNote(for: id, text: submitted, expectedRevision: revision)
            guard !invalidated else { return }
            revision = note.revision
            savedText = submitted
            message = "Saved locally."
            model.invalidateSavedNotesSearch()
        } catch {
            guard !invalidated else { return }
            message = error.localizedDescription
            model.invalidateSavedNotesSearch()
        }
    }

    func invalidateAfterDeletion() {
        storedText = ""
        savedText = ""
        revision = nil
        loaded = false
        invalidated = true
        message = "This recording has been marked for deletion."
    }
}

struct RecordingNotesEditor: View {
    let recordingID: UUID
    let model: LibraryModel
    @Bindable var draft: RecordingNotesDraft
    var seekBookmark: (@MainActor (MediaNoteBookmark) -> Void)? = nil
    var seekDisabled = false
    @State private var confirmDiscard = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Notes").font(.headline)
            if draft.loaded {
                TextEditor(text: $draft.text)
                    .font(.body).frame(minHeight: 100)
                    .border(BrandPalette.secondaryText.opacity(0.35))
                    .accessibilityLabel("Notes")
                HStack {
                    Button("Save Notes") { Task { await draft.save(id: recordingID, model: model) } }
                        .disabled(draft.busy || !draft.isDirty)
                    if let revision = draft.revision {
                        Button("Export Saved Markdown…") {
                            model.chooseSavedNoteExport(for: recordingID, revision: revision)
                        }
                        .disabled(model.isBusy || draft.busy || draft.savedText.isEmpty)
                    }
                    if draft.isDirty { Text("Unsaved changes").font(.caption) }
                    if draft.busy { ProgressView().controlSize(.small) }
                }
                if draft.isDirty {
                    Text("Unsaved edits remain while the app is open. You will be asked before quitting.")
                        .font(.caption).foregroundStyle(BrandPalette.secondaryText)
                }
                Button(draft.isDirty ? "Reload Saved Notes…" : "Reload Saved Notes") {
                    Task {
                        if draft.isDirty { confirmDiscard = true }
                        else { await draft.load(id: recordingID, model: model, discardEdits: true) }
                    }
                }
                .disabled(draft.busy)
                .buttonStyle(.link)
            } else if draft.busy {
                ProgressView("Loading notes…")
            } else if draft.message != nil {
                Button("Retry Loading Notes") { Task { await draft.load(id: recordingID, model: model) } }
            }
            if let seekBookmark {
                let savedBookmarks = MediaNoteBookmark.saved(in: draft.savedText, for: recordingID)
                if !savedBookmarks.isEmpty {
                    DisclosureGroup("Saved bookmarks") {
                        ForEach(savedBookmarks) { bookmark in
                            Button("Go to \(bookmark.label)") { seekBookmark(bookmark) }
                                .buttonStyle(.link)
                        }
                        if savedBookmarks.count == MediaNoteBookmark.maximumDisplayed {
                            Text("Showing the first \(MediaNoteBookmark.maximumDisplayed) bookmarks.")
                                .font(.caption)
                        }
                    }
                    .disabled(seekDisabled || draft.busy)
                }
            }
            if let message = draft.message { Text(message).font(.caption) }
            Text("Saved notes are included in source packages; unsaved edits are not.")
                .font(.caption).foregroundStyle(BrandPalette.secondaryText)
        }
        .task { await draft.load(id: recordingID, model: model) }
        .confirmationDialog("Reload saved notes and discard unsaved edits?", isPresented: $confirmDiscard) {
            Button("Discard Edits and Reload", role: .destructive) {
                Task { await draft.load(id: recordingID, model: model, discardEdits: true) }
            }
        }
    }
}
