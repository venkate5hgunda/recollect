import AppKit
import Observation
import RecollectCore

@MainActor
@Observable
final class LibraryModel {
    private(set) var recordings: [Recording] = []
    private(set) var issues: [LibraryIssue] = []
    private(set) var isBusy = false
    private(set) var status = ""
    private(set) var pendingCaptures: [UUID] = []
    var selectedID: UUID?
    var errorMessage: String?
    private var library: RecordingLibrary?
    private var openingLibrary: Task<RecordingLibrary, Error>?
    private let rootOverride: URL?
    private var importTask: Task<Void, Never>?

    init(root: URL? = nil) { rootOverride = root }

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

    func chooseFiles() {
        guard !isBusy else { return }
        let panel = NSOpenPanel()
        panel.title = "Import into Recollect"
        panel.message = "Selected files are copied into your local library. Originals are not changed."
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Import"
        panel.begin { [weak self] response in
            guard response == .OK else { return }
            self?.importFiles(panel.urls)
        }
    }

    func chooseFolder() {
        guard !isBusy else { return }
        // Reserve the import slot while the panel is open, including against recording start.
        isBusy = true
        let panel = NSOpenPanel()
        panel.title = "Import a Folder into Recollect"
        panel.message = "Regular files are copied into your library. Symbolic links and special files are skipped."
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Import Folder"
        panel.begin { [weak self] response in
            guard let self else { return }
            self.isBusy = false
            guard response == .OK, let url = panel.url else { return }
            self.importFolder(url)
        }
    }

    @discardableResult
    func importFolder(_ url: URL) -> Bool {
        guard !isBusy, url.isFileURL else { return false }
        isBusy = true
        status = "Importing folder…"
        importTask = Task {
            defer {
                isBusy = false
                status = ""
                importTask = nil
            }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            var failures: [String] = []
            do {
                let store = try await openLibrary()
                let result = try await store.importFolder(at: url)
                selectedID = result.recordings.last?.id ?? selectedID
                failures.append(contentsOf: result.issues)
                try await reload(from: store)
            } catch is CancellationError {
                // Already committed files survive cancellation; reconcile without the cancelled task.
                if let library {
                    do {
                        let snapshot = try await Task.detached { try await library.load() }.value
                        apply(snapshot)
                    } catch { failures.append(error.localizedDescription) }
                }
            } catch {
                failures.append(error.localizedDescription)
                // A failed traversal can still have committed earlier files.
                if let library {
                    do { try await reload(from: library) }
                    catch { failures.append(error.localizedDescription) }
                }
            }
            if !failures.isEmpty { errorMessage = failures.joined(separator: "\n") }
        }
        return true
    }

    func cancelImport() {
        importTask?.cancel()
    }

    func verifiedOriginal(for recording: Recording) async throws -> URL {
        let store = try await openLibrary()
        return try await store.verifiedOriginalURL(for: recording.id)
    }

    private func importFiles(_ urls: [URL]) {
        guard !isBusy, !urls.isEmpty else { return }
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
                    status = "Importing file \(index + 1) of \(urls.count)…"
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    do {
                        let recording = try await store.importFile(at: url)
                        selectedID = recording.id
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
            }
            if !failures.isEmpty { errorMessage = failures.joined(separator: "\n") }
        }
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

    private func apply(_ snapshot: LibrarySnapshot) {
        recordings = snapshot.recordings
        issues = snapshot.issues
        pendingCaptures = snapshot.pendingCaptures
        if let selectedID, !recordings.contains(where: { $0.id == selectedID }) {
            self.selectedID = nil
        }
    }
}
