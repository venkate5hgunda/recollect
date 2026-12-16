import RecollectCore
import SwiftUI
import UniformTypeIdentifiers

struct LocalArchiveSettings: View {
    let model: LibraryModel
    @State private var name = ""
    @State private var selectingFolder = false
    @State private var reconnecting: LocalArchiveDestinations.Destination?
    @State private var isChecking = false
    @State private var status: String?
    @State private var failure: String?

    var body: some View {
        Form {
            Section("Local archives") {
                Text("Choose a local folder for manual copies of source packages. The original stays in Recollect. A synced folder may upload the copies.")
                    .font(.caption).foregroundStyle(BrandPalette.secondaryText)
                ForEach(model.localArchives.destinations) { target in
                    VStack(alignment: .leading, spacing: 8) {
                        Toggle(target.name, isOn: Binding(get: { target.enabled }, set: {
                            model.localArchives.setEnabled($0, for: target)
                        }))
                        Text(target.folder.path).font(.caption).textSelection(.enabled)
                        HStack {
                            Button("Test Folder") { test(target) }
                            Button("Reconnect…") {
                                reconnecting = target
                                selectingFolder = true
                            }
                            Button("Remove") {
                                model.localArchives.remove(target)
                                status = "Removed \(target.name) from Recollect’s archive destinations."
                                failure = nil
                            }
                        }
                    }
                    .disabled(isChecking || model.isBusy)
                }
                TextField("New archive name", text: $name).disabled(isChecking || model.isBusy)
                Button("Choose Archive Folder…") {
                    reconnecting = nil
                    selectingFolder = true
                }.disabled(isChecking || model.isBusy || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if isChecking { ProgressView("Checking archive folder…") }
                if let status { Text(status).font(.caption) }
                if let failure { BrandNotice(text: failure, kind: .warning) }
            }
        }
        .formStyle(.grouped)
        .fileImporter(isPresented: $selectingFolder, allowedContentTypes: [.folder]) { result in
            switch result {
            case .success(let url): connect(url, previous: reconnecting)
            case .failure(let error): if (error as? CocoaError)?.code != .userCancelled { failure = error.localizedDescription }
            }
        }
        .onAppear { model.localArchives.refresh() }
    }

    private func connect(_ url: URL, previous: LocalArchiveDestinations.Destination?) {
        let label = previous?.name ?? name
        check {
            let opened = url.startAccessingSecurityScopedResource()
            defer { if opened { url.stopAccessingSecurityScopedResource() } }
            let library = try await model.openLibrary()
            let folder = try await library.testLocalArchiveFolder(url)
            try model.localArchives.save(name: label, folder: folder, reconnecting: previous)
            if previous == nil { name = "" }
            return "Archive folder ready."
        }
    }

    private func test(_ target: LocalArchiveDestinations.Destination) {
        check {
            let library = try await model.openLibrary()
            guard model.localArchives.current(target, requiresEnabled: false) else { throw LocalArchiveDestinations.Error.changed }
            let url = URL(fileURLWithPath: target.folder.path, isDirectory: true)
            _ = try await library.testLocalArchiveFolder(url, expected: target.folder)
            return "\(target.name) is writable."
        }
    }

    private func check(_ work: @escaping @MainActor () async throws -> String) {
        guard !isChecking, !model.isBusy else { return }
        isChecking = true
        status = nil
        failure = nil
        Task {
            defer { isChecking = false }
            do { status = try await work() }
            catch { failure = error.localizedDescription }
        }
    }
}
