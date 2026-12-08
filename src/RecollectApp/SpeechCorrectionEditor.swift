import RecollectCore
import SwiftUI

/// Edits one chunk. The recognized text remains visible above this control and is never changed.
struct SpeechCorrectionEditor: View {
    let artifact: SpeechChunkArtifact
    let presentationID: UUID
    let controller: RecordingSpeechController
    let store: JobStore
    @Bindable var draft: SpeechCorrectionDraft
    @State private var history: [SpeechCorrection]?
    @State private var historyLoading = false
    @State private var historyMessage: String?
    @State private var historyTask: Task<Void, Never>?
    @State private var historyRequestID: UUID?
    @State private var pendingText: String?
    @State private var pendingDraft: String?
    @State private var confirmReplace = false

    var body: some View {
        DisclosureGroup("Correct this chunk") {
            VStack(alignment: .leading, spacing: 8) {
                if draft.revision != nil {
                    TextEditor(text: $draft.text)
                        .frame(minHeight: 100)
                        .border(BrandPalette.secondaryText.opacity(0.35))
                        .accessibilityLabel("Correction for chunk at \(LocalSpeechTime.label(Double(artifact.startFrame) / Double(artifact.sampleRate)))")
                    HStack {
                        Button("Save Correction") {
                            history = nil
                            Task {
                                await draft.save { revision, text in
                                    try await controller.saveCorrection(for: artifact, presentationID: presentationID,
                                                                        store: store, revision: revision, text: text)
                                }
                            }
                        }.disabled(draft.busy || historyLoading || !draft.isDirty || draft.needsRefresh)
                        if draft.isDirty { Text("Unsaved changes").font(.caption) }
                        if draft.busy { ProgressView().controlSize(.small) }
                    }
                    if draft.needsRefresh {
                        Button("Reload Saved Correction") { Task { await load(preservingDraft: true) } }
                            .disabled(draft.busy)
                        Text("Reload preserves your draft. Compare it with the saved text before saving again.")
                            .font(.caption).foregroundStyle(BrandPalette.secondaryText)
                    }
                    if draft.isDirty {
                        DisclosureGroup("Current saved text") {
                            Text(draft.savedText).textSelection(.enabled)
                        }.font(.caption)
                    }
                    Button("Use Original Recognition") { selectText(artifact.transcript.text) }
                        .disabled(draft.busy || historyLoading)
                    Button("Load Correction History") { loadHistory() }
                        .disabled(draft.busy || historyLoading)
                    if historyLoading { ProgressView("Loading history…") }
                    if let historyMessage { Text(historyMessage).font(.caption) }
                    if let history {
                        if history.isEmpty {
                            Text("No saved correction revisions.").font(.caption)
                        } else {
                            ForEach(history.reversed(), id: \.revision) { correction in
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack {
                                        Text("Revision \(correction.revision)").font(.caption.weight(.semibold))
                                        Text(correction.createdAt, format: .dateTime).font(.caption)
                                    }
                                    Text(correction.text).textSelection(.enabled)
                                    Button("Use Revision \(correction.revision) Text") { selectText(correction.text) }
                                        .disabled(draft.busy)
                                }.frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                } else if draft.busy {
                    ProgressView("Loading correction…")
                } else {
                    Button("Load Correction") { Task { await load(preservingDraft: false) } }
                }
                if let message = draft.message { Text(message).font(.caption) }
                Text("Corrections are saved locally as revisions and are not included in source packages. Unsaved edits remain only while the app is open; stopping or changing the source requires confirming transcription again to review them.")
                    .font(.caption).foregroundStyle(BrandPalette.secondaryText)
            }
            .padding(.top, 4)
            .task(id: presentationID) { await load(preservingDraft: draft.revision != nil) }
            .onDisappear {
                historyTask?.cancel(); historyTask = nil; historyRequestID = nil; history = nil; historyLoading = false
                pendingText = nil; pendingDraft = nil; confirmReplace = false
            }
            .confirmationDialog("Replace your unsaved correction?", isPresented: $confirmReplace) {
                Button("Replace Draft", role: .destructive) {
                    let replaced = if let pendingText, let pendingDraft {
                        draft.replaceText(pendingText, ifUnchanged: pendingDraft)
                    } else { false }
                    if !replaced {
                        historyMessage = "Your draft changed while the confirmation was open. Review it and try again."
                    }
                    pendingText = nil
                    pendingDraft = nil
                }
                Button("Keep Draft", role: .cancel) { pendingText = nil; pendingDraft = nil }
            } message: {
                Text("Your current unsaved text will be replaced. Saved revisions will remain available.")
            }
        }
    }

    private func load(preservingDraft: Bool) async {
        await draft.load(preservingDraft: preservingDraft) {
            try await controller.readCorrection(for: artifact, presentationID: presentationID, store: store)
        }
    }

    private func selectText(_ selected: String) {
        guard selected != draft.text else { return }
        if draft.isDirty {
            pendingText = selected
            pendingDraft = draft.text
            confirmReplace = true
        } else {
            draft.text = selected
        }
    }

    private func loadHistory() {
        historyTask?.cancel()
        historyLoading = true
        historyMessage = nil
        history = nil
        let requestID = UUID()
        historyRequestID = requestID
        historyTask = Task {
            defer {
                if historyRequestID == requestID { historyLoading = false; historyTask = nil; historyRequestID = nil }
            }
            do {
                let page = try await controller.correctionHistory(for: artifact, presentationID: presentationID, store: store)
                try Task.checkCancellation()
                guard historyRequestID == requestID else { return }
                history = page.corrections
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, historyRequestID == requestID else { return }
                historyMessage = "Correction history is unavailable. Check the selected source and try again."
            }
        }
    }
}
