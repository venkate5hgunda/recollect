import RecollectCore
import SwiftUI

/// Edits one chunk. The recognized text remains visible above this control and is never changed.
struct SpeechCorrectionEditor: View {
    let artifact: SpeechChunkArtifact
    let presentationID: UUID
    let controller: RecordingSpeechController
    let store: JobStore
    @Bindable var draft: SpeechCorrectionDraft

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
                            Task {
                                await draft.save { revision, text in
                                    try await controller.saveCorrection(for: artifact, presentationID: presentationID,
                                                                        store: store, revision: revision, text: text)
                                }
                            }
                        }.disabled(draft.busy || !draft.isDirty || draft.needsRefresh)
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
        }
    }

    private func load(preservingDraft: Bool) async {
        await draft.load(preservingDraft: preservingDraft) {
            try await controller.readCorrection(for: artifact, presentationID: presentationID, store: store)
        }
    }
}
