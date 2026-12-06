import RecollectCore
import SwiftUI

struct LibraryView: View {
    @Bindable var model: LibraryModel
    @Bindable var recorder: ManualRecorder
    var jobMonitoring: JobMonitoring? = nil
    @State private var filter = ""
    @State private var isDropTargeted = false
    @Environment(\.openWindow) private var openWindow

    private var filtered: [Recording] {
        model.recordings.filter {
            filter.isEmpty || $0.title.localizedCaseInsensitiveContains(filter)
                || $0.originalFilename.localizedCaseInsensitiveContains(filter)
        }
    }

    var body: some View {
        NavigationSplitView {
            List(selection: $model.selectedID) {
                Section {
                    ForEach(filtered) { recording in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(recording.title).lineLimit(1).foregroundStyle(.primary)
                            Text(recording.importedAt, format: .dateTime.month().day().hour().minute())
                                .font(.caption).foregroundStyle(BrandPalette.secondaryText)
                        }
                        .padding(.vertical, 4)
                        .listRowBackground(model.selectedID == recording.id ? BrandPalette.selection : Color.clear)
                        .tag(recording.id)
                    }
                } header: {
                    Text("Recordings and imports").font(.caption.weight(.semibold))
                        .foregroundStyle(BrandPalette.secondaryText)
                }
            }
            .listStyle(.sidebar).tint(.gray)
            .scrollContentBackground(.hidden).background(BrandPalette.sidebar)
            .navigationTitle("Recollect")
            .navigationSplitViewColumnWidth(min: 230, ideal: 260, max: 320)
            .frame(minWidth: 230, idealWidth: 260, maxWidth: 320)
            .searchable(text: $filter, prompt: "Filter by filename")
            .overlay {
                if !model.isBusy && filtered.isEmpty {
                    LibraryEmptyMessage(isFiltered: !filter.isEmpty)
                        .allowsHitTesting(false)
                }
            }
        } detail: {
            if let recording = model.recordings.first(where: { $0.id == model.selectedID }) {
                RecordingDetail(recording: recording, model: model, recorder: recorder)
            } else {
                LibraryWelcome { model.chooseFiles() }.disabled(model.isBusy || recorder.isActive)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard !recorder.isActive else { return false }
            return model.importFiles(urls)
        } isTargeted: { targeted in
            isDropTargeted = targeted && !model.isBusy && !recorder.isActive
        }
        .overlay {
            if isDropTargeted && !model.isBusy && !recorder.isActive {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(BrandPalette.information, style: StrokeStyle(lineWidth: 3, dash: [8, 5]))
                    .padding(4).allowsHitTesting(false).accessibilityHidden(true)
            }
        }
        .toolbar {
            ToolbarItemGroup {
                if jobMonitoring != nil { Button("Jobs", systemImage: "list.bullet.rectangle") { openWindow(id: "jobs") } }
                Button("Refresh", systemImage: "arrow.clockwise") { Task { await model.refresh() } }
                    .keyboardShortcut("r").disabled(model.isBusy)
                Menu("Import", systemImage: "square.and.arrow.down") {
                    Button("Files…") { model.chooseFiles() }
                    Button("Folder…") { model.chooseFolder() }
                    Button("Source Package…") { model.chooseSourcePackage() }
                }.disabled(model.isBusy || recorder.isActive)
            }
        }
        .safeAreaInset(edge: .bottom) {
            if let jobMonitoring, let failure = jobMonitoring.failure {
                JobMonitoringNotice(text: failure) { jobMonitoring.start() }
            }
        }
        .safeAreaInset(edge: .bottom) {
            RecorderControls(recorder: recorder, pendingCount: model.pendingCaptures.count)
        }
        .safeAreaInset(edge: .bottom) {
            LibraryStatusPanel(isBusy: model.isBusy, status: model.status, issues: model.issues,
                               isChoosingImport: model.isChoosingImport, cancel: { model.cancelImport() })
        }
        .alert(model.errorMessage != nil ? "Recollect could not complete the operation" : "Source package exported", isPresented: Binding(
            get: { model.errorMessage != nil || model.exportMessage != nil },
            set: { if !$0 { model.errorMessage = nil; model.exportMessage = nil } }
        )) {
            Button("OK") { model.errorMessage = nil; model.exportMessage = nil }
        } message: {
            Text(model.errorMessage ?? model.exportMessage ?? "")
        }
        .task { await model.refresh() }
        .background(BrandPalette.canvas).tint(BrandPalette.information)
    }
}

struct JobMonitoringNotice: View {
    let text: String
    let retry: () -> Void

    var body: some View {
        HStack {
            BrandNotice(text: text, kind: .warning)
            Spacer()
            Button("Retry", action: retry)
        }
        .padding(16).background(BrandPalette.surface)
    }
}
