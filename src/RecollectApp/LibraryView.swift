import RecollectCore
import SwiftUI

struct LibraryView: View {
    @Bindable var model: LibraryModel
    @Bindable var recorder: ManualRecorder
    @State private var filter = ""

    private var filtered: [Recording] {
        model.recordings.filter {
            filter.isEmpty || $0.title.localizedCaseInsensitiveContains(filter)
                || $0.originalFilename.localizedCaseInsensitiveContains(filter)
        }
    }

    var body: some View {
        NavigationSplitView {
            List(selection: $model.selectedID) {
                Section("Recordings and imports") {
                    ForEach(filtered) { recording in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(recording.title).lineLimit(1)
                            Text(recording.importedAt, format: .dateTime.month().day().hour().minute())
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 4)
                        .tag(recording.id)
                    }
                }
            }
            .navigationTitle("Recollect")
            .navigationSplitViewColumnWidth(min: 230, ideal: 280)
            .searchable(text: $filter, prompt: "Filter by filename")
            .overlay {
                if !model.isBusy && filtered.isEmpty {
                    ContentUnavailableView(
                        filter.isEmpty ? "No recordings yet" : "No matching files",
                        systemImage: filter.isEmpty ? "tray" : "magnifyingglass",
                        description: Text(filter.isEmpty ? "Record microphone audio or import a file to begin." : "Try another filename.")
                    )
                    .allowsHitTesting(false)
                }
            }
        } detail: {
            if let recording = model.recordings.first(where: { $0.id == model.selectedID }) {
                RecordingDetail(recording: recording, model: model)
            } else {
                ContentUnavailableView {
                    Label("Your local library", systemImage: "waveform")
                } description: {
                    Text("Import and review original recordings and files. Nothing is recorded or uploaded automatically.")
                } actions: {
                    Button("Import Files…") { model.chooseFiles() }
                        .disabled(model.isBusy || recorder.isActive)
                }
            }
        }
        .toolbar {
            ToolbarItemGroup {
                Button("Refresh", systemImage: "arrow.clockwise") { Task { await model.refresh() } }
                    .keyboardShortcut("r").disabled(model.isBusy)
                Button("Import Files…", systemImage: "square.and.arrow.down") { model.chooseFiles() }
                    .disabled(model.isBusy || recorder.isActive)
            }
        }
        .safeAreaInset(edge: .bottom) {
            RecorderControls(recorder: recorder, pendingCount: model.pendingCaptures.count)
        }
        .safeAreaInset(edge: .bottom) {
            if model.isBusy {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(model.status.isEmpty ? "Opening library…" : model.status)
                    Spacer()
                    if !model.status.isEmpty { Button("Cancel") { model.cancelImport() } }
                }
                .padding(12).background(.bar)
            } else if !model.issues.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Label("\(model.issues.count) library item(s) need attention", systemImage: "exclamationmark.triangle")
                    DisclosureGroup("Details") {
                        ForEach(model.issues) { issue in Text(issue.message).textSelection(.enabled) }
                    }
                }
                .font(.callout).padding(12).frame(maxWidth: .infinity, alignment: .leading).background(.bar)
            }
        }
        .alert("Recollect could not complete the operation", isPresented: Binding(
            get: { model.errorMessage != nil },
            set: { if !$0 { model.errorMessage = nil } }
        )) {
            Button("OK") { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
        .task { await model.refresh() }
    }
}
