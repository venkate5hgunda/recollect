import AppKit
import Darwin
import Observation
import RecollectCore

@MainActor
@Observable
final class LibraryModel {
    private(set) var savedNotesRevision = UUID()
    private(set) var recordings: [Recording] = []
    private(set) var issues: [LibraryIssue] = []
    private(set) var isBusy = false
    private(set) var status = ""
    private(set) var pendingCaptures: [UUID] = []
    private(set) var pendingScreenVideos: [UUID] = []
    var selectedID: UUID?
    var errorMessage: String?
    var exportMessage: String?
    private var library: RecordingLibrary?
    private var openingLibrary: Task<RecordingLibrary, Error>?
    private let rootOverride: URL?
    private var importTask: Task<Void, Never>?
    @ObservationIgnored private var noteDrafts: [UUID: RecordingNotesDraft] = [:]
    @ObservationIgnored private var correctionDrafts: [UUID: SpeechCorrectionDraft] = [:]
    @ObservationIgnored private var correctionArtifacts: [UUID: SpeechChunkArtifact] = [:]
    @ObservationIgnored private var correctionDeletionMonitor: Task<Void, Never>?
    @ObservationIgnored private var correctionDeletionStore: JobStore?
    private var pendingSelection: UUID?
    var isChoosingImport: Bool { pendingSelection != nil }

    let localProcessing: LocalProcessingPreferences
    let localArchives: LocalArchiveDestinations

    init(root: URL? = nil, localProcessing: LocalProcessingPreferences? = nil, localArchives: LocalArchiveDestinations? = nil) {
        rootOverride = root
        self.localProcessing = localProcessing ?? LocalProcessingPreferences()
        self.localArchives = localArchives ?? LocalArchiveDestinations()
    }

    var hasUnsavedNotes: Bool { noteDrafts.values.contains { $0.isDirty } }
    var hasNoteOperations: Bool { noteDrafts.values.contains { $0.busy } }
    var hasUnsavedCorrections: Bool { correctionDrafts.values.contains { $0.isDirty } }
    var hasCorrectionOperations: Bool { correctionDrafts.values.contains { $0.busy } }
    var unsavedCorrectionsSnapshot: [UUID: String] {
        correctionDrafts.reduce(into: [:]) { result, entry in
            if entry.value.isDirty { result[entry.key] = entry.value.text }
        }
    }
    var unsavedNotesSnapshot: [UUID: String] {
        noteDrafts.reduce(into: [:]) { result, entry in
            if entry.value.isDirty { result[entry.key] = entry.value.text }
        }
    }

    func noteDraft(for id: UUID) -> RecordingNotesDraft {
        if let existing = noteDrafts[id] { return existing }
        let draft = RecordingNotesDraft()
        noteDrafts[id] = draft
        return draft
    }

    /// Keyed by the immutable chunk job ID, not by the current view selection.
    func correctionDraft(for jobID: UUID) -> SpeechCorrectionDraft {
        if let existing = correctionDrafts[jobID], !existing.invalidated || existing.busy { return existing }
        let draft = SpeechCorrectionDraft()
        correctionDrafts[jobID] = draft
        return draft
    }

    /// Never reuse a draft if the artifact behind an existing chunk ID has changed.
    func correctionDraft(for artifact: SpeechChunkArtifact) -> SpeechCorrectionDraft? {
        if let bound = correctionArtifacts[artifact.jobID], bound != artifact { return nil }
        if let old = correctionDrafts[artifact.jobID], old.invalidated && old.busy { return nil }
        correctionArtifacts[artifact.jobID] = artifact
        return correctionDraft(for: artifact.jobID)
    }

    /// Keep an invalidated draft until any pending operation finishes so quit remains guarded.
    /// Caller must also dismiss any view retaining the old draft and enforce deletion policy.
    @discardableResult
    func invalidateCorrectionDraft(for artifact: SpeechChunkArtifact) -> Bool {
        guard correctionArtifacts[artifact.jobID] == artifact, let draft = correctionDrafts[artifact.jobID] else { return false }
        draft.invalidateAfterDeletion()
        return true
    }

    /// Keep checking loaded drafts even after their views disappear. This is a best-effort
    /// process-local observer, not a guarantee of immediate cross-process erasure.
    func startCorrectionDeletionMonitoring(store: JobStore) {
        if correctionDeletionStore === store, correctionDeletionMonitor != nil { return }
        correctionDeletionMonitor?.cancel()
        correctionDeletionStore = store
        correctionDeletionMonitor = Task { [weak self] in
            while !Task.isCancelled {
                await self?.checkCorrectionDeletions(store: store)
                guard self != nil else { return }
                do { try await Task.sleep(for: .seconds(2)) }
                catch { return }
            }
        }
    }

    func stopCorrectionDeletionMonitoring() {
        correctionDeletionMonitor?.cancel()
        correctionDeletionMonitor = nil
        correctionDeletionStore = nil
    }

    private func checkCorrectionDeletions(store: JobStore) async {
        let entries = correctionArtifacts.compactMap { id, artifact in
            correctionDrafts[id].map { (artifact, $0) }
        }
        for (artifact, draft) in entries {
            guard !Task.isCancelled, correctionDeletionStore === store else { return }
            await draft.checkForDeletion {
                try await store.speechCorrectionDeletionGeneration(for: artifact, includeSourceFence: true)
            }
        }
    }

    func saveOrganization(for id: UUID, project: String, tags: [String], expectedRevision: UUID?) async throws {
        guard !isBusy else { throw RecordingOrganizationError.busy }
        isBusy = true
        defer { isBusy = false }
        let store = try await openLibrary()
        let updated = try await store.saveOrganization(for: id, project: project, tags: tags, expectedRevision: expectedRevision)
        if let index = recordings.firstIndex(where: { $0.id == id }) { recordings[index] = updated }
    }

    func refresh() async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            let store = try await openLibrary()
            try await reload(from: store)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func recoverScreenVideos(using coordinator: CaptureProcessingCoordinator) {
        guard !isBusy, !pendingScreenVideos.isEmpty else { return }
        let ids = pendingScreenVideos
        guard coordinator.startProcessing({ await self.recoverScreenVideos(ids) }) else {
            errorMessage = "Wait for the current recording or processing task to finish before recovering screen clips."
            return
        }
        isBusy = true
        status = "Recovering screen clips…"
    }

    private func recoverScreenVideos(_ ids: [UUID]) async {
        defer { isBusy = false; status = "" }
        do {
            let store = try await openLibrary()
            var saved: UUID?
            var failed = 0
            for id in ids {
                guard !Task.isCancelled else { break }
                do { saved = try await store.finishScreenVideoSegment(id, recovered: true).id }
                catch is CancellationError { break }
                catch { failed += 1 }
            }
            try await reload(from: store)
            if let saved, recordings.contains(where: { $0.id == saved }) { selectedID = saved }
            if failed > 0 { errorMessage = "Couldn’t recover \(failed) screen clip(s). Check the library’s PendingScreenVideos folder or try again after other capture operations finish." }
        } catch is CancellationError {
            return
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func chooseFiles() {
        guard let selection = beginImportSelection() else { return }
        let panel = NSOpenPanel()
        panel.title = "Import into Recollect"
        panel.message = "Selected files are copied into your local library. Originals are not changed."
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Import"
        panel.begin { [weak self] response in
            self?.finishImportSelection(selection, urls: response == .OK ? panel.urls : [])
        }
    }

    func chooseFolder() {
        guard let selection = beginImportSelection() else { return }
        let panel = NSOpenPanel()
        panel.title = "Import a Folder into Recollect"
        panel.message = "Regular files are copied into your library. Symbolic links and special files are skipped."
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Import Folder"
        panel.begin { [weak self] response in
            self?.finishImportSelection(selection, urls: response == .OK ? panel.urls : [])
        }
    }

    func chooseSourcePackage() {
        guard let selection = beginImportSelection() else { return }
        let panel = NSOpenPanel()
        panel.title = "Import Source Package"
        panel.message = "Choose a Recollect source package from someone you trust. Checksums detect changes but do not authenticate it. The original, metadata and any checksummed saved notes are restored; other files are ignored. An existing recording or pending capture will not be replaced."
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Import Package"
        panel.begin { [weak self] response in
            guard let self, self.releaseSelection(selection), response == .OK, let url = panel.url else { return }
            self.importSourcePackage(at: url)
        }
    }

    @discardableResult
    func importSourcePackage(at source: URL) -> Bool {
        guard !isBusy, source.isFileURL else { return false }
        isBusy = true
        importTask = Task {
            defer {
                isBusy = false
                status = ""
                importTask = nil
            }
            do {
                let scoped = source.startAccessingSecurityScopedResource()
                defer { if scoped { source.stopAccessingSecurityScopedResource() } }
                let store = try await openLibrary()
                status = "Importing source package…"
                let recording = try await store.importSourcePackage(at: source)
                selectedID = recording.id
                do { try await reload(from: store) }
                catch {
                    // Publication already succeeded; never report it as an ordinary failed import.
                    let recovery = Task.detached { try await store.load() }
                    if let snapshot = try? await recovery.value {
                        apply(snapshot)
                    } else {
                        errorMessage = "The source was restored, but the library could not refresh. Refresh it before trying again."
                    }
                }
            } catch is CancellationError {
                // No ordinary cancellation is reported after publication.
            } catch let error as RecordingLibraryError {
                errorMessage = error.localizedDescription
                if case .commitDurabilityUncertain = error, let library {
                    let recovery = Task.detached { try await library.load() }
                    if let snapshot = try? await recovery.value { apply(snapshot) }
                }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
        return true
    }

    /// Reserve the import slot across an asynchronous picker, including against recording start.
    /// A stale panel completion cannot release or start a newer selection.
    func beginImportSelection() -> UUID? {
        guard !isBusy else { return nil }
        let selection = UUID()
        pendingSelection = selection
        isBusy = true
        return selection
    }

    @discardableResult
    func finishImportSelection(_ selection: UUID, urls: [URL]) -> Bool {
        guard releaseSelection(selection) else { return false }
        return importFiles(urls)
    }

    private func releaseSelection(_ selection: UUID) -> Bool {
        guard pendingSelection == selection else { return false }
        pendingSelection = nil
        isBusy = false
        return true
    }

    func chooseSourceExport(for recording: Recording) {
        guard let selection = beginImportSelection() else { return }
        let panel = NSOpenPanel()
        panel.title = "Export Source Package"
        panel.message = "Creates a new folder with the original, metadata, checksums and any saved notes, including project names, tags, filenames and microphone device identifiers. Unsaved edits are excluded. Older Recollect builds may not read packages with notes or labels. Choose a private folder outside your library. An interruption may leave a hidden partial folder; synced folders may upload its files."
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Export Here"
        panel.begin { [weak self] response in
            guard let self, self.releaseSelection(selection), response == .OK, let url = panel.url else { return }
            self.exportSourcePackage(for: recording.id, to: url)
        }
    }

    @discardableResult
    func exportSourcePackage(for id: UUID, to destination: URL) -> Bool {
        guard destination.isFileURL else { return false }
        return startSourceExport { store in
            let scoped = destination.startAccessingSecurityScopedResource()
            defer { if scoped { destination.stopAccessingSecurityScopedResource() } }
            return (try await store.exportSourcePackage(for: id, to: destination), false)
        }
    }

    func archiveSourcePackage(_ recording: Recording, to target: LocalArchiveDestinations.Destination) {
        guard selectedID == recording.id else { return }
        let input = JobInput(assetID: recording.id, sha256: recording.sha256)
        startSourceExport { store in
            guard self.selectedID == input.assetID, self.localArchives.current(target) else {
                throw LocalArchiveDestinations.Error.changed
            }
            return try await store.mirrorSourcePackage(for: input, to: target.folder)
        }
    }

    @discardableResult
    private func startSourceExport(_ publish: @escaping @MainActor (RecordingLibrary) async throws -> (url: URL, reused: Bool)) -> Bool {
        guard !isBusy else { return false }
        exportMessage = nil
        isBusy = true
        importTask = Task {
            defer {
                isBusy = false
                status = ""
                importTask = nil
            }
            do {
                let store = try await openLibrary()
                status = "Exporting source package…"
                let package = try await publish(store)
                exportMessage = package.reused ? "Verified the existing archive copy at \(package.url.path)."
                    : "Created a new source package at \(package.url.path). It contains the original, metadata, checksums and any saved notes, not a complete report."
            } catch is CancellationError {
                // A published package is reported as success or uncertain, not an ordinary cancellation.
            } catch {
                errorMessage = error.localizedDescription
            }
        }
        return true
    }

    func chooseSavedNoteExport(for id: UUID, revision: UUID) {
        guard let selection = beginImportSelection() else { return }
        let panel = NSOpenPanel()
        panel.title = "Export Saved Note"
        panel.message = "Choose an Obsidian vault or another folder for this saved Markdown revision. An identical export is reused. Edits in the destination are preserved. A synced folder may upload this file."
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Export Here"
        panel.begin { [weak self] response in
            guard let self, self.releaseSelection(selection), response == .OK, let url = panel.url else { return }
            self.exportSavedNote(for: id, revision: revision, to: url)
        }
    }

    private func exportSavedNote(for id: UUID, revision: UUID, to destination: URL) {
        guard !isBusy, destination.isFileURL else { return }
        exportMessage = nil
        isBusy = true
        status = "Exporting saved note…"
        importTask = Task {
            defer {
                isBusy = false
                status = ""
                importTask = nil
            }
            do {
                let scoped = destination.startAccessingSecurityScopedResource()
                defer { if scoped { destination.stopAccessingSecurityScopedResource() } }
                let store = try await openLibrary()
                let result = try await store.exportSavedNote(for: id, revision: revision, to: destination)
                exportMessage = result.reused ? "This saved revision already exists at \(result.url.path)."
                    : "Exported the saved Markdown note to \(result.url.path)."
            } catch is CancellationError {
                return
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    func chooseSessionExport(_ sessionID: LibrarySegment.SessionID) {
        guard let selection = beginImportSelection() else { return }
        let panel = NSOpenPanel()
        switch sessionID.source {
        case .screen: panel.title = "Export Screen Session Sources"
        case .microphone: panel.title = "Export Microphone Session Sources"
        case .audio: panel.title = "Export Audio Session Sources"
        }
        panel.message = "Creates a separate source package for each available saved segment, including project names, tags and saved notes. Notes and labels are read separately for each segment and may reflect different save times. Unsaved notes and pending or damaged segments are excluded. This is not a combined recording or complete report. An interruption can leave some packages or a hidden partial folder; retrying creates additional packages. Synced folders may upload these files."
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Export Here"
        panel.begin { [weak self] response in
            guard let self, self.releaseSelection(selection), response == .OK, let url = panel.url else { return }
            self.exportSessionSources(sessionID, to: url)
        }
    }

    /// Each package is published independently; cancellation or failure leaves prior packages intact.
    @discardableResult
    func exportSessionSources(_ sessionID: LibrarySegment.SessionID, to destination: URL,
                              afterPackage: @escaping @Sendable (Int) async -> Void = { _ in }) -> Bool {
        guard !isBusy, destination.isFileURL else { return false }
        exportMessage = nil
        isBusy = true
        importTask = Task {
            var exported = 0
            defer {
                isBusy = false
                status = ""
                importTask = nil
            }
            do {
                let scoped = destination.startAccessingSecurityScopedResource()
                defer { if scoped { destination.stopAccessingSecurityScopedResource() } }
                let store = try await openLibrary()
                status = "Finding saved session segments…"
                let snapshot = try await store.load()
                let segments = LibraryGroups(snapshot.recordings).sessions.first { $0.id == sessionID }?.recordings ?? []
                guard !segments.isEmpty else {
                    errorMessage = "No available saved segments were found for this session. Refresh the library and check for pending or damaged items."
                    return
                }
                for segment in segments {
                    try Task.checkCancellation()
                    status = "Exporting segment \(exported + 1) of \(segments.count)…"
                    _ = try await store.exportSourcePackage(for: segment.id, to: destination)
                    exported += 1
                    await afterPackage(exported)
                }
                exportMessage = "Exported \(exported) available segment package(s) to \(destination.path). Pending or damaged segments are not included."
            } catch is CancellationError {
                exportMessage = "Export cancelled after \(exported) segment package(s) were created in \(destination.path). Existing packages were kept."
            } catch {
                errorMessage = "Export stopped after \(exported) segment package(s) were created in \(destination.path). Existing packages were kept. \(error.localizedDescription)"
            }
        }
        return true
    }

    @discardableResult
    func importFolder(_ url: URL) -> Bool {
        importFiles([url])
    }

    func cancelImport() {
        importTask?.cancel()
    }

    func verifiedOriginal(for recording: Recording) async throws -> URL {
        try await verifiedOriginal(for: JobInput(assetID: recording.id, sha256: recording.sha256))
    }

    func verifiedOriginal(for input: JobInput) async throws -> URL {
        let store = try await openLibrary()
        return try await store.verifiedOriginalURL(for: input.assetID, expectedSHA256: input.sha256)
    }

    /// Matches are based on recorded import-time hashes, not a fresh integrity check.
    func matchingOriginals(for recording: Recording) -> [Recording] {
        recordings.filter {
            $0.id != recording.id && $0.byteCount == recording.byteCount && $0.sha256 == recording.sha256
        }
    }

    /// Route explicitly captured PNG bytes through the original-file import and hash checks.
    func importScreenStill(_ data: Data) async throws {
        guard !isBusy else { throw RecordingLibraryError.libraryUnavailable }
        isBusy = true
        status = "Saving screen image…"
        defer { isBusy = false; status = "" }

        let library = try await openLibrary()
        try Task.checkCancellation()
        let importing = Task.detached(priority: .utility) {
            try Task.checkCancellation()
            let staging = FileManager.default.temporaryDirectory.appendingPathComponent("RecollectScreen-\(UUID())", isDirectory: true)
            try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            defer { try? FileManager.default.removeItem(at: staging) }
            let file = staging.appendingPathComponent("Screen Image.png")
            try data.write(to: file, options: .withoutOverwriting)
            try Task.checkCancellation()
            return try await library.importFile(at: file)
        }
        let recording = try await withTaskCancellationHandler {
            try await importing.value
        } onCancel: {
            importing.cancel()
        }
        selectedID = recording.id
        // A completed import stays visible even if cancellation arrived during commit.
        let snapshot = try await Task.detached { try await library.load() }.value
        apply(snapshot)
    }

    func saveScreenClip(_ capture: (RecordingLibrary) async throws -> Recording) async throws {
        guard !isBusy else { throw RecordingLibraryError.libraryUnavailable }
        isBusy = true
        defer { isBusy = false }
        let store = try await openLibrary()
        do {
            let recording = try await capture(store)
            apply(try await Task { try await store.load() }.value)
            selectedID = recording.id
        } catch {
            let loading = Task { try await store.load() }
            if let snapshot = try? await loading.value { apply(snapshot) }
            throw error
        }
    }

    @discardableResult
    func importFiles(_ urls: [URL]) -> Bool {
        guard !isBusy, !urls.isEmpty, urls.allSatisfy(\.isFileURL) else { return false }
        isBusy = true
        importTask = Task {
            defer {
                isBusy = false
                status = ""
                importTask = nil
            }
            var failures: [String] = []
            do {
                let store = try await openLibrary()
                for (index, url) in urls.enumerated() {
                    try Task.checkCancellation()
                    status = "Importing item \(index + 1) of \(urls.count)…"
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    do {
                        var metadata = stat()
                        // Inspect without following a link. The core repeats these checks and
                        // opens the selected folder or file with no-follow semantics.
                        let isDirectory = lstat(url.path, &metadata) == 0 && metadata.st_mode & S_IFMT == S_IFDIR
                        if isDirectory {
                            let result = try await store.importFolder(at: url)
                            selectedID = result.recordings.last?.id ?? selectedID
                            failures.append(contentsOf: result.issues)
                            if result.recordings.isEmpty && result.issues.isEmpty {
                                failures.append("\(url.lastPathComponent): No regular files were found.")
                            }
                        } else {
                            let recording = try await store.importFile(at: url)
                            selectedID = recording.id
                        }
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        failures.append("\(url.lastPathComponent): \(error.localizedDescription)")
                    }
                }
                try await reload(from: store)
            } catch is CancellationError {
                // Completed imports remain committed; only the active staged copy is cancelled.
                if let library {
                    do {
                        // The import task is cancelled; reconcile in a fresh task so load can run.
                        let snapshot = try await Task.detached {
                            try await library.load()
                        }.value
                        apply(snapshot)
                    } catch {
                        failures.append(error.localizedDescription)
                    }
                }
            } catch {
                failures.append(error.localizedDescription)
                // Folder traversal may have committed some files before a later failure.
                if let library {
                    do { try await reload(from: library) }
                    catch { failures.append(error.localizedDescription) }
                }
            }
            if !failures.isEmpty { errorMessage = failures.joined(separator: "\n") }
        }
        return true
    }

    func openLibrary() async throws -> RecordingLibrary {
        if let library { return library }
        if let openingLibrary { return try await openingLibrary.value }
        let configuredRoot = rootOverride
        // Directory creation, migrations and catalog recovery must not block the UI executor.
        let opening = Task.detached(priority: .userInitiated) {
            let override = ProcessInfo.processInfo.environment["RECOLLECT_LIBRARY_PATH"]
            let root = try configuredRoot ?? override.map { URL(fileURLWithPath: $0, isDirectory: true) }
                ?? RecordingLibrary.defaultRoot()
            return try RecordingLibrary(root: root)
        }
        openingLibrary = opening
        defer { openingLibrary = nil }
        let opened = try await opening.value
        library = opened
        return opened
    }

    private func reload(from store: RecordingLibrary) async throws {
        apply(try await store.load())
    }

    func invalidateSavedNotesSearch() {
        savedNotesRevision = UUID()
    }

    private func apply(_ snapshot: LibrarySnapshot) {
        invalidateSavedNotesSearch()
        recordings = snapshot.recordings
        issues = snapshot.issues
        pendingCaptures = snapshot.pendingCaptures
        pendingScreenVideos = snapshot.pendingScreenVideos
        if let selectedID, !recordings.contains(where: { $0.id == selectedID }) {
            self.selectedID = nil
        }
    }
}
