import Foundation
@testable import RecollectCore
import Testing
@testable import RecollectApp

@MainActor
struct RecordingNotesDraftTests {
    @Test func confirmedLibraryDeletionAndPendingRetryUseExactSelectedSources() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let external = base.appendingPathComponent("source.txt")
        let bytes = Data("source".utf8)
        try bytes.write(to: external)
        let root = base.appendingPathComponent("library")
        let model = LibraryModel(root: root)
        let library = try await model.openLibrary()
        let first = try await library.importFile(at: external)
        let second = try await library.importFile(at: external)
        await model.refresh()
        let draft = model.noteDraft(for: first.id)
        await draft.load(id: first.id, model: model)
        draft.text = "Private edit"
        let unrelated = model.noteDraft(for: second.id)
        await unrelated.load(id: second.id, model: model)
        unrelated.text = "Keep until the next confirmation"
        let coordinator = CaptureProcessingCoordinator()
        model.selectedID = second.id
        #expect(!model.deleteLocalRecording(first, using: coordinator))
        model.selectedID = first.id
        let pending = root.appendingPathComponent("PendingCaptures/\(first.id.uuidString)")
        try FileManager.default.createDirectory(at: pending, withIntermediateDirectories: true)
        #expect(model.deleteLocalRecording(first, using: coordinator))
        let blockedDeadline = ContinuousClock.now.advanced(by: .seconds(10))
        while model.isBusy, ContinuousClock.now < blockedDeadline { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.errorMessage != nil && model.selectedID == first.id && draft.isDirty)
        #expect(model.recordings.count == 2)
        try FileManager.default.removeItem(at: pending)
        model.errorMessage = nil
        #expect(model.deleteLocalRecording(first, using: coordinator))
        #expect(model.selectedID == nil)
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while model.isBusy, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        #expect(!model.isBusy && model.errorMessage == nil && model.deletionMessage != nil)
        #expect(model.selectedID == nil && model.recordings.map(\.id) == [second.id])
        #expect(draft.invalidated && draft.text.isEmpty)
        #expect(unrelated.isDirty)
        #expect(try Data(contentsOf: external) == bytes)
        #expect(try await library.load().pendingSourceDeletions.isEmpty)

        let secondInput = JobInput(assetID: second.id, sha256: second.sha256)
        await #expect(throws: CancellationError.self) {
            try await library.requestLocalSourceDeletion(secondInput, afterFence: { throw CancellationError() })
        }
        let reopened = LibraryModel(root: root)
        await reopened.refresh()
        #expect(reopened.recordings.isEmpty && reopened.pendingSourceDeletions == [secondInput])
        #expect(!reopened.resumePendingLocalDeletions([JobInput(assetID: first.id, sha256: first.sha256)], using: coordinator))
        reopened.errorMessage = nil
        #expect(reopened.resumePendingLocalDeletions([secondInput], using: coordinator))
        let retryDeadline = ContinuousClock.now.advanced(by: .seconds(10))
        while reopened.isBusy, ContinuousClock.now < retryDeadline { try await Task.sleep(for: .milliseconds(10)) }
        #expect(!reopened.isBusy && reopened.errorMessage == nil && reopened.deletionMessage != nil)
        #expect(reopened.pendingSourceDeletions.isEmpty && reopened.recordings.isEmpty)
        #expect(try Data(contentsOf: external) == bytes)
    }

    @Test func refreshHidesSelectedSourceWhenDeletionStateCannotBeVerified() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let source = base.appendingPathComponent("source.txt")
        try Data("source".utf8).write(to: source)
        let root = base.appendingPathComponent("library")
        let model = LibraryModel(root: root)
        let library = try await model.openLibrary()
        let recording = try await library.importFile(at: source)
        await model.refresh()
        model.selectedID = recording.id
        let draft = model.noteDraft(for: recording.id)
        await draft.load(id: recording.id, model: model)
        draft.text = "Unsaved edit"
        let jobs = root.appendingPathComponent("Jobs")
        try FileManager.default.createDirectory(at: jobs, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        try Data("unrecognized database".utf8).write(to: jobs.appendingPathComponent("jobs.sqlite"))
        await model.refresh()
        #expect(model.selectedID == nil && model.recordings.isEmpty)
        #expect(model.errorMessage == RecordingLibraryError.sourceDeletionStateUnavailable.localizedDescription)
        #expect(draft.isDirty && draft.text == "Unsaved edit")
        await #expect(throws: RecordingLibraryError.sourceDeletionStateUnavailable) { try await model.verifiedOriginal(for: recording) }
    }

    @Test func sourceFenceClearsSelectedAndHiddenDraftsAndSurvivesRefresh() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let source = base.appendingPathComponent("source.txt")
        try Data("source".utf8).write(to: source)
        let root = base.appendingPathComponent("library")
        let model = LibraryModel(root: root)
        let library = try await model.openLibrary()
        let affected = try await library.importFile(at: source)
        let unrelated = try await library.importFile(at: source)
        let input = JobInput(assetID: affected.id, sha256: affected.sha256)
        _ = try await library.saveNote(for: affected.id, text: "Saved private note", expectedRevision: nil)
        await model.refresh()
        let draft = model.noteDraft(for: affected.id)
        await draft.load(id: affected.id, model: model)
        draft.text = "Unsaved private note"
        let other = model.noteDraft(for: unrelated.id)
        await other.load(id: unrelated.id, model: model)
        other.text = "Keep this note"
        model.selectedID = affected.id

        let observer = try JobStore(root: root.appendingPathComponent("Jobs"))
        let writer = try JobStore(root: root.appendingPathComponent("Jobs"))
        model.startDeletionMonitoring(store: observer)
        defer { model.stopDeletionMonitoring() }
        #expect(try await writer.beginSourceDeletionFence(input))
        let deadline = ContinuousClock.now.advanced(by: .seconds(8))
        while !draft.invalidated, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        #expect(draft.invalidated && draft.text.isEmpty && draft.savedText.isEmpty)
        #expect(model.selectedID == nil)
        #expect(model.recordings.map(\.id) == [unrelated.id])
        #expect(model.pendingSourceDeletions == [input])
        #expect(other.text == "Keep this note" && other.isDirty)
        draft.text = "stale editor"
        await draft.load(id: affected.id, model: model, discardEdits: true)
        await draft.save(id: affected.id, model: model)
        #expect(draft.text.isEmpty && !draft.isDirty)
        await model.refresh()
        #expect(model.recordings.map(\.id) == [unrelated.id])
        await #expect(throws: RecordingLibraryError.recordingNotFound) { try await model.verifiedOriginal(for: affected) }
        #expect(!model.exportSourcePackage(for: affected.id, to: base))

        try await library.purgeFencedLocalSource(input)
        await model.refresh()
        #expect(model.pendingSourceDeletions.isEmpty)
        #expect(model.recordings.map(\.id) == [unrelated.id])
    }

    @Test func draftsSurviveSelectionAndConflictsPreserveText() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let source = base.appendingPathComponent("source.txt")
        try Data("source".utf8).write(to: source)
        let model = LibraryModel(root: base.appendingPathComponent("library"))
        let store = try await model.openLibrary()
        let first = try await store.importFile(at: source)
        let second = try await store.importFile(at: source)
        let draft = model.noteDraft(for: first.id)
        await draft.load(id: first.id, model: model)
        draft.text = "My unsaved notes"
        #expect(draft.appendExcerpt("Unreviewed text from video at 0.500 seconds\n> Observed text"))
        #expect(!draft.appendExcerpt(String(repeating: "x", count: RecordingNote.maximumTextBytes)))
        let combined = "My unsaved notes\n\nUnreviewed text from video at 0.500 seconds\n> Observed text"
        #expect(try await store.note(for: first.id) == nil)
        model.selectedID = second.id
        #expect(model.noteDraft(for: first.id).text == combined)
        await draft.save(id: first.id, model: model)
        #expect(!draft.isDirty)
        let saved = try await store.note(for: first.id)
        #expect(saved?.text == combined)
        _ = try await store.saveNote(for: first.id, text: "Other editor", expectedRevision: saved?.revision)
        draft.text = "Keep my draft"
        await draft.save(id: first.id, model: model)
        #expect(draft.isDirty)
        #expect(draft.text == "Keep my draft")
        #expect(draft.message != nil)
        #expect(try await store.note(for: first.id)?.text == "Other editor")
    }
}
