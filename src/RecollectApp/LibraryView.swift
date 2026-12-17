import Combine
import RecollectCore
import SwiftUI

struct LibraryView: View {
    @Bindable var model: LibraryModel
    @Bindable var recorder: ManualRecorder
    var jobMonitoring: JobMonitoring? = nil
    @State private var screenStillID: UUID?
    @State private var confirmPendingDeletion = false
    @State private var pendingDeletionTargets: [JobInput] = []
    @State private var filter = LibraryFilter()
    @State private var searchSavedNotes = false
    @State private var completedNotesSearch: NotesSearchResponse?
    @State private var filterTime = Date()
    @State private var isDropTargeted = false
    @State private var expandedSessions: Set<LibrarySegment.SessionID> = []
    @Environment(\.openWindow) private var openWindow

    private struct NotesSearchRequest: Equatable {
        let query: String
        let candidates: [UUID]
        let revision: UUID
    }

    private struct NotesSearchResponse {
        let request: NotesSearchRequest
        let matches: SavedNoteMatches?
        let error: String?
    }

    private var notesRequest: NotesSearchRequest? {
        guard searchSavedNotes else { return nil }
        let trimmed = filter.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let candidates = model.recordings.lazy.filter { filter.matchesMetadata($0, now: filterTime) }
            .prefix(SavedNoteMatches.maximumCandidates + 1).map(\.id)
        return NotesSearchRequest(query: trimmed, candidates: Array(candidates), revision: model.savedNotesRevision)
    }

    private func filtered(request: NotesSearchRequest?) -> [Recording] {
        if let request {
            guard let response = completedNotesSearch, response.request == request,
                  let matches = response.matches else { return [] }
            return model.recordings.filter { matches.recordingIDs.contains($0.id) }
        }
        if searchSavedNotes { return model.recordings.filter { filter.matchesMetadata($0, now: filterTime) } }
        return model.recordings.filter { filter.matches($0, now: filterTime) }
    }

    private func search(_ request: NotesSearchRequest?) async {
        guard !Task.isCancelled, notesRequest == request else { return }
        completedNotesSearch = nil
        guard let request else { return }
        do {
            try await Task.sleep(for: .milliseconds(200))
            let library = try await model.openLibrary()
            let matches = try await library.searchSavedNotes(request.query, in: request.candidates)
            try Task.checkCancellation()
            guard notesRequest == request else { return }
            completedNotesSearch = NotesSearchResponse(request: request, matches: matches, error: nil)
            expandedSessions.formUnion(filtered(request: request).compactMap { $0.librarySegment?.sessionID })
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, notesRequest == request else { return }
            completedNotesSearch = NotesSearchResponse(request: request, matches: nil, error: error.localizedDescription)
        }
    }

    private func labelPicker(_ title: String, all: String, options: [String], selection: Binding<String?>) -> some View {
        let names = Dictionary(options.map { (RecordingOrganization.matchKey($0), $0) },
                               uniquingKeysWith: { first, _ in first })
        return Picker(title, selection: selection) {
            Text(all).tag(nil as String?)
            if let current = selection.wrappedValue, names[current] == nil {
                Text("Unavailable label").tag(Optional(current))
            }
            ForEach(names.keys.sorted(), id: \.self) { key in
                Text(names[key] ?? key).tag(Optional(key))
            }
        }
    }

    var body: some View {
        let request = notesRequest
        let results = filtered(request: request)
        let groups = LibraryGroups(results)
        let response = completedNotesSearch?.request == request ? completedNotesSearch : nil
        return NavigationSplitView {
            List(selection: $model.selectedID) {
                if !groups.sessions.isEmpty {
                    Section("Capture sessions") {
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
                                    Text(session.id.source.sessionTitle).foregroundStyle(.primary)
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
            .searchable(text: $filter.text, prompt: searchSavedNotes ? "Search saved notes" : "Filter by filename")
            .safeAreaInset(edge: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Picker("Search in", selection: $searchSavedNotes) {
                        Text("Filename").tag(false)
                        Text("Saved notes").tag(true)
                    }
                    Picker("Source", selection: $filter.kind) {
                        ForEach(LibraryFilter.Kind.allCases) { Text($0.rawValue).tag($0) }
                    }
                    Picker("Date", selection: $filter.period) {
                        ForEach(LibraryFilter.Period.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .help("Filters by capture date or file import date.")
                    DisclosureGroup("Projects and tags") {
                        labelPicker("Project", all: "All projects",
                                    options: model.recordings.compactMap { $0.organization?.project }, selection: $filter.project)
                        labelPicker("Tag", all: "All tags",
                                    options: model.recordings.flatMap { $0.organization?.tags ?? [] }, selection: $filter.tag)
                    }
                    if let matches = response?.matches {
                        if matches.limited {
                            Text("Searched the first \(SavedNoteMatches.maximumCandidates) matching sources. Narrow the date or source filter to search others.")
                                .font(.caption)
                        }
                        if matches.unreadableCount > 0 {
                            Text("Couldn’t read saved notes for \(matches.unreadableCount) sources. Refresh to try again.")
                                .font(.caption)
                        }
                    }
                }
                .pickerStyle(.menu).controlSize(.small)
                .padding(.horizontal, 8).padding(.vertical, 6)
                .background(BrandPalette.sidebar)
            }
            .overlay {
                if let error = response?.error {
                    Text(error).font(.callout).padding()
                } else if request != nil && response == nil {
                    ProgressView("Searching saved notes…")
                } else if !model.isBusy && results.isEmpty {
                    LibraryEmptyMessage(isFiltered: filter.isActive, hasPendingDeletion: !model.pendingSourceDeletions.isEmpty)
                        .allowsHitTesting(false)
                }
            }
        } detail: {
            if let recording = model.recordings.first(where: { $0.id == model.selectedID }) {
                RecordingDetail(recording: recording, model: model, recorder: recorder,
                                jobMonitoring: jobMonitoring, segmentNeighbors: groups.neighbors(of: recording))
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
                Button("Capture Screen…", systemImage: "camera.viewfinder") {
                    screenStillID = ScreenStillCapture.shared.begin()
                }.disabled(model.isBusy || recorder.isActive || !ScreenStillCapture.shared.canOpen)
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
            if !model.pendingSourceDeletions.isEmpty {
                HStack {
                    BrandNotice(text: "Pending local deletions (\(model.pendingSourceDeletions.count)). Affected recordings are hidden.", kind: .warning)
                    Spacer(minLength: 8)
                    Button("Retry Deletions…") {
                        pendingDeletionTargets = model.pendingSourceDeletions
                        confirmPendingDeletion = true
                    }
                        .disabled(model.isBusy || recorder.isActive || model.hasNoteOperations || model.hasCorrectionOperations)
                        .confirmationDialog("Resume pending local deletions?", isPresented: $confirmPendingDeletion, titleVisibility: .visible) {
                            Button("Resume Deletions", role: .destructive) {
                                guard !recorder.isActive else { return }
                                model.resumePendingLocalDeletions(pendingDeletionTargets, using: recorder.processingCoordinator)
                            }
                            Button("Cancel", role: .cancel) {}
                        } message: {
                            Text("Retry cleanup for \(pendingDeletionTargets.count) previously confirmed local recording(s). External copies require separate cleanup.")
                        }
                }.padding(.horizontal, 16).padding(.vertical, 8).background(BrandPalette.surface)
            }
        }
        .safeAreaInset(edge: .bottom) {
            let pendingIDs = Set(model.pendingSourceDeletions.map { $0.assetID.uuidString })
            let otherIssues = model.issues.filter { !(pendingIDs.contains($0.id) && $0.message == LibraryIssue.pendingSourceDeletionMessage) }
            LibraryStatusPanel(isBusy: model.isBusy, status: model.status, issues: otherIssues,
                               isChoosingImport: model.isChoosingImport, cancel: { model.cancelCurrentOperation() })
        }
        .alert(model.errorMessage != nil ? "Recollect could not complete the operation" : (model.deletionMessage != nil ? "Local deletion status" : "Export status"), isPresented: Binding(
            get: { model.errorMessage != nil || model.exportMessage != nil || model.deletionMessage != nil },
            set: { if !$0 { model.errorMessage = nil; model.exportMessage = nil; model.deletionMessage = nil } }
        )) {
            Button("OK") { model.errorMessage = nil; model.exportMessage = nil; model.deletionMessage = nil }
        } message: {
            Text(model.errorMessage ?? model.deletionMessage ?? model.exportMessage ?? "")
        }
        .task { await model.refresh() }
        .onChange(of: jobMonitoring?.store.map(ObjectIdentifier.init), initial: true) { _, _ in
            if let store = jobMonitoring?.store { model.startDeletionMonitoring(store: store) }
            else { model.stopDeletionMonitoring() }
        }
        .task(id: request) { await search(request) }
        .onChange(of: model.selectedID, initial: true) { _, id in
            if let sessionID = model.recordings.first(where: { $0.id == id })?.librarySegment?.sessionID {
                expandedSessions.insert(sessionID)
            }
        }
        .onChange(of: filter) { _, value in
            if value.isActive {
                expandedSessions.formUnion(filtered(request: notesRequest).compactMap { $0.librarySegment?.sessionID })
            }
        }
        .onReceive(Timer.publish(every: 60, on: .main, in: .common).autoconnect()) { date in
            let changedDay = !Calendar.current.isDate(date, inSameDayAs: filterTime)
            filterTime = date
            if changedDay && filter.isActive {
                expandedSessions.formUnion(filtered(request: notesRequest).compactMap { $0.librarySegment?.sessionID })
            }
        }
        .background(BrandPalette.canvas).tint(BrandPalette.information)
    }

    private func recordingRow(_ recording: Recording) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if let segment = recording.librarySegment {
                Text("Segment \(segment.index + 1)").foregroundStyle(.primary)
            } else {
                Text(recording.title).lineLimit(1).foregroundStyle(.primary)
            }
            Text(recording.librarySegment?.preparedAt ?? recording.importedAt, format: .dateTime.month().day().hour().minute())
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
