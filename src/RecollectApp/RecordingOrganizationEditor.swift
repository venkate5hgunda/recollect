import RecollectCore
import SwiftUI

struct RecordingOrganizationEditor: View {
    let recording: Recording
    let model: LibraryModel
    @Environment(\.dismiss) private var dismiss
    @State private var project: String
    @State private var tags: String
    @State private var saveError: String?
    @State private var saving = false
    @State private var revision: UUID?

    init(recording: Recording, model: LibraryModel) {
        self.recording = recording
        self.model = model
        _project = State(initialValue: recording.organization?.project ?? "")
        _tags = State(initialValue: recording.organization?.tags.joined(separator: ", ") ?? "")
        _revision = State(initialValue: recording.organization?.revision)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Project and Tags").font(.headline)
            TextField("Project", text: $project).disabled(saving)
            TextField("Tags", text: $tags).disabled(saving)
            Text("Separate tags with commas. Leave a field empty to clear it.")
                .font(.caption).foregroundStyle(BrandPalette.secondaryText)
            if let saveError { BrandNotice(text: saveError, kind: .warning) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                    .disabled(saving)
                Button("Save Labels") {
                    saving = true
                    Task {
                        defer { saving = false }
                        do {
                            try await model.saveOrganization(for: recording.id, project: project,
                                tags: tags.components(separatedBy: ","), expectedRevision: revision)
                            dismiss()
                        } catch {
                            saveError = error.localizedDescription
                        }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(saving || model.isBusy)
            }
        }
        .padding(24)
        .frame(minWidth: 360)
        .interactiveDismissDisabled(saving)
    }
}
