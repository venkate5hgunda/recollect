import Combine
import RecollectCore
import SwiftUI

struct LibraryView: View {
    @Bindable var model: LibraryModel
    @Bindable var recorder: ManualRecorder
    var jobMonitoring: JobMonitoring? = nil
    @State private var screenStillID: UUID?
    @State private var filter = LibraryFilter()
    @State private var filterTime = Date()
    @State private var isDropTargeted = false
    @State private var expandedSessions: Set<UUID> = []
    @Environment(\.openWindow) private var openWindow

    private var filtered: [Recording] {
        model.recordings.filter { filter.matches($0, now: filterTime) }
    }

    var body: some View {
        NavigationSplitView {
            List(selection: $model.selectedID) {
                let groups = LibraryGroups(filtered)
                if !groups.sessions.isEmpty {
                    Section("Microphone sessions") {
                        ForEach(groups.sessions) { session in
                            DisclosureGroup(isExpanded: Binding(
                                get: { expandedSessions.contains(session.id) },
                                set: { if $0 { expandedSessions.insert(session.id) } else { expandedSessions.remove(session.id) } }
                            )) {
                                ForEach(session.recordings) { recording in
                                    recordingRow(recording)
                                }
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("Microphone session").foregroundStyle(.primary)
                                    Text("\(session.recordings.count) \(session.recordings.count == 1 ? "segment" : "segments") · \(session.startedAt.formatted(date: .abbreviated, time: .shortened))")
                                        .font(.caption).foregroundStyle(BrandPalette.secondaryText)
                                }.padding(.vertical, 4)
                            }
                        }
                    }
                }
                if !groups.otherRecordings.isEmpty {
                    Section("Recordings and imports") {
                        ForEach(groups.otherRecordings) { recording in recordingRow(recording) }
                    }
                }
            }
            .listStyle(.sidebar).tint(.gray)
            .scrollContentBackground(.hidden).background(BrandPalette.sidebar)
            .navigationTitle("Recollect")
            .navigationSplitViewColumnWidth(min: 230, ideal: 260, max: 320)
            .frame(minWidth: 230, idealWidth: 260, maxWidth: 320)
            .searchable(text: $filter.text, prompt: "Filter by filename")
            .safeAreaInset(edge: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Picker("Source", selection: $filter.kind) {
                        ForEach(LibraryFilter.Kind.allCases) { Text($0.rawValue).tag($0) }
                    }
                    Picker("Date", selection: $filter.period) {
                        ForEach(LibraryFilter.Period.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .help("Filters by microphone recording date or import date for other recordings.")
                }
                .pickerStyle(.menu).controlSize(.small)
                .padding(.horizontal, 8).padding(.vertical, 6)
                .background(BrandPalette.sidebar)
            }
            .overlay {
                if !model.isBusy && filtered.isEmpty {
                    LibraryEmptyMessage(isFiltered: filter.isActive)
                        .allowsHitTesting(false)
                }
            }
        } detail: {
            if let recording = model.recordings.first(where: { $0.id == model.selectedID }) {
                RecordingDetail(recording: recording, model: model, recorder: recorder, jobMonitoring: jobMonitoring)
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
                Button("Save Screen Image…", systemImage: "camera.viewfinder") {
                    screenStillID = ScreenStillCapture.shared.begin()
                }.disabled(model.isBusy || recorder.isActive || ScreenStillCapture.shared.choosing || ScreenStillCapture.shared.saving)
                Menu("Import", systemImage: "square.and.arrow.down") {
                    Button("Files…") { model.chooseFiles() }
                    Button("Folder…") { model.chooseFolder() }
                    Button("Source Package…") { model.chooseSourcePackage() }
                }.disabled(model.isBusy || recorder.isActive)
            }
        }
        .sheet(isPresented: Binding(
            get: { screenStillID != nil },
            set: { presented in
                if !presented, let id = screenStillID {
                    ScreenStillCapture.shared.end(id, coordinator: recorder.processingCoordinator)
                    screenStillID = nil
                }
            }
        )) {
            if let id = screenStillID {
                ScreenStillSheet(capture: .shared, session: id, library: model, recorder: recorder) {
                    ScreenStillCapture.shared.end(id, coordinator: recorder.processingCoordinator)
                    screenStillID = nil
                }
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
            if !model.pendingScreenVideos.isEmpty {
                HStack {
                    Text("Pending screen clips (\(model.pendingScreenVideos.count))")
                    Spacer()
                    Button("Recover Screen Clips") { model.recoverScreenVideos(using: recorder.processingCoordinator) }
                        .disabled(model.isBusy || recorder.isActive)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(BrandPalette.sidebar)
            }
        }
        .safeAreaInset(edge: .bottom) {
            LibraryStatusPanel(isBusy: model.isBusy, status: model.status, issues: model.issues,
                               isChoosingImport: model.isChoosingImport, cancel: { model.cancelImport() })
        }
        .alert(model.errorMessage != nil ? "Recollect could not complete the operation" : "Export status", isPresented: Binding(
            get: { model.errorMessage != nil || model.exportMessage != nil },
            set: { if !$0 { model.errorMessage = nil; model.exportMessage = nil } }
        )) {
            Button("OK") { model.errorMessage = nil; model.exportMessage = nil }
        } message: {
            Text(model.errorMessage ?? model.exportMessage ?? "")
        }
        .task { await model.refresh() }
        .onChange(of: model.selectedID, initial: true) { _, id in
            if let sessionID = model.recordings.first(where: { $0.id == id })?.capture?.sessionID {
                expandedSessions.insert(sessionID)
            }
        }
        .onChange(of: filter) { _, value in
            if value.isActive {
                expandedSessions.formUnion(filtered.compactMap { $0.capture?.sessionID })
            }
        }
        .onReceive(Timer.publish(every: 60, on: .main, in: .common).autoconnect()) { date in
            let changedDay = !Calendar.current.isDate(date, inSameDayAs: filterTime)
            filterTime = date
            if changedDay && filter.isActive {
                expandedSessions.formUnion(filtered.compactMap { $0.capture?.sessionID })
            }
        }
        .background(BrandPalette.canvas).tint(BrandPalette.information)
    }

    private func recordingRow(_ recording: Recording) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if let capture = recording.capture {
                Text("Segment \(capture.segmentIndex + 1)").foregroundStyle(.primary)
            } else {
                Text(recording.title).lineLimit(1).foregroundStyle(.primary)
            }
            Text(recording.capture?.startedAt ?? recording.importedAt, format: .dateTime.month().day().hour().minute())
                .font(.caption).foregroundStyle(BrandPalette.secondaryText)
        }
        .padding(.vertical, 4)
        .listRowBackground(model.selectedID == recording.id ? BrandPalette.selection : Color.clear)
        .tag(recording.id)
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
