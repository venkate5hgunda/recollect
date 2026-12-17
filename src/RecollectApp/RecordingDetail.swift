import AVKit
import QuickLookUI
import RecollectCore
import SwiftUI
import UniformTypeIdentifiers

struct RecordingDetail: View {
    let recording: Recording
    let model: LibraryModel
    let recorder: ManualRecorder
    let jobMonitoring: JobMonitoring?
    let segmentNeighbors: LibraryGroups.SegmentNeighbors?
    @State private var speech: RecordingSpeechController
    @State private var previewURL: URL?
    @State private var player: AVPlayer?
    @State private var audioPlayback: PreparedAudioPlayback?
    @State private var checking = false
    @State private var bookmarkMessage: String?
    @State private var frameLinkMessage: String?
    @State private var linkedFrame = LinkedScreenFrameReview()
    @State private var bookmarkSeekMessage: String?
    @State private var verificationError: String?
    @State private var reviewTask: Task<Void, Never>?
    @State private var editingOrganization = false
    @State private var archiveTarget: LocalArchiveDestinations.Destination?
    @State private var confirmArchive = false
    @State private var confirmLocalDeletion = false
    @State private var localDeletionTarget: Recording?
    @State private var matchesExpanded = false
    @State private var jobInventory: SourceJobInventory?
    @State private var inventoryError: String?
    @State private var inventoryTask: Task<Void, Never>?
    @State private var inventoryRequestID: UUID?

    init(recording: Recording, model: LibraryModel, recorder: ManualRecorder, jobMonitoring: JobMonitoring? = nil,
         segmentNeighbors: LibraryGroups.SegmentNeighbors? = nil) {
        self.recording = recording
        self.model = model
        self.recorder = recorder
        self.jobMonitoring = jobMonitoring
        self.segmentNeighbors = segmentNeighbors
        _speech = State(initialValue: RecordingSpeechController(model: model, recorder: recorder))
    }

    private var isMedia: Bool {
        guard let type = recording.contentType.flatMap({ UTType($0) }) else { return false }
        return type.conforms(to: .audio) || type.conforms(to: .movie)
    }

    private var isAudio: Bool {
        recording.contentType.flatMap { UTType($0) }?.conforms(to: .audio) == true
    }

    private var supportsFrameLinks: Bool {
        guard let video = recording.screenVideo, video.segment.includesVideo else { return false }
        return (1...LocalMovieFrameReview.maximumBytes).contains(recording.byteCount)
            && video.durationSeconds <= LocalMovieFrameReview.maximumDuration
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .top, spacing: 12) {
                    Text(recording.title).font(.title2.weight(.semibold)).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    localDeletionButton
                }
                if let segmentNeighbors {
                    HStack {
                        Button("Previous Saved Segment", systemImage: "chevron.left") {
                            if let previous = segmentNeighbors.previous { model.selectedID = previous }
                        }
                        .disabled(segmentNeighbors.previous == nil)
                        Button("Next Saved Segment", systemImage: "chevron.right") {
                            if let next = segmentNeighbors.next { model.selectedID = next }
                        }
                        .disabled(segmentNeighbors.next == nil)
                    }
                    .buttonStyle(.bordered)
                }
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
                    GridRow { Text("Original file").foregroundStyle(BrandPalette.secondaryText); Text(recording.originalFilename).lineLimit(2).truncationMode(.middle).help(recording.originalFilename) }
                    GridRow { Text(recording.packageRestore == nil ? "Saved locally" : "Originally imported").foregroundStyle(BrandPalette.secondaryText); Text(recording.importedAt, format: .dateTime) }
                    if let restore = recording.packageRestore {
                        GridRow { Text("Restored locally").foregroundStyle(BrandPalette.secondaryText); Text(restore.restoredAt, format: .dateTime) }
                    }
                    GridRow { Text("Size").foregroundStyle(BrandPalette.secondaryText); Text(ByteCountFormatter.string(fromByteCount: recording.byteCount, countStyle: .file)) }
                }
                .textSelection(.enabled)
                if let restore = recording.packageRestore {
                    BrandNotice(text: "Restored from a source package. Its capture and provenance details were supplied by that package and are not authenticated.", kind: .warning)
                    DisclosureGroup("Source package manifest SHA-256") {
                        Text(restore.sourceManifestSHA256).font(.caption.monospaced()).textSelection(.enabled)
                    }
                }
                DisclosureGroup("SHA-256") {
                    Text(recording.sha256).font(.caption.monospaced()).textSelection(.enabled)
                }
                let matches = model.matchingOriginals(for: recording)
                if !matches.isEmpty {
                    MatchingOriginalsDisclosure(matches: matches, isExpanded: $matchesExpanded) { id in
                        model.selectedID = id
                    }
                }
                if let capture = recording.capture {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Microphone only · segment \(capture.segmentIndex + 1)")
                        BrandNotice(text: capture.recovered ? "Recovered source audio. Coverage before interruption is unverified." : "Remote audio and video are absent. Gaps between segments are not captured.")
                        DisclosureGroup("Capture provenance") {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("Prepared \(capture.startedAt.formatted()) · preparation offset \(capture.offsetSeconds, specifier: "%.3f") s · audio \(capture.durationSeconds, specifier: "%.3f") s")
                                Text("Session: \(capture.sessionID.uuidString)").font(.caption.monospaced())
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }.font(.callout).textSelection(.enabled)
                } else if let video = recording.screenVideo {
                    Text("\(video.segment.includesVideo ? "Screen video" : "Audio capture") · segment \(video.segment.segmentIndex + 1) · \(video.segment.source.rawValue.capitalized)")
                        .font(.callout)
                    Text("Prepared \(video.segment.preparedAt.formatted()) · \(video.durationSeconds, specifier: "%.3f") s")
                        .font(.caption).foregroundStyle(BrandPalette.secondaryText)
                    if let confirmation = video.segment.userConfirmedAt {
                        Text("Clip requested \(confirmation.formatted())")
                            .font(.caption).foregroundStyle(BrandPalette.secondaryText)
                    }
                    if let frames = video.observedFrames {
                        Text("Observed screen frames · \(frames.firstOffsetSeconds, specifier: "%.3f")–\(frames.lastOffsetSeconds, specifier: "%.3f") s into the session")
                            .font(.caption).foregroundStyle(BrandPalette.secondaryText)
                    }
                    if let buffers = video.observedAudio {
                        Text("Observed output audio · \(buffers.firstOffsetSeconds, specifier: "%.3f")–\(buffers.lastOffsetSeconds, specifier: "%.3f") s into the session")
                            .font(.caption).foregroundStyle(BrandPalette.secondaryText)
                    }
                    if let microphone = video.observedMicrophone {
                        Text("Observed microphone · \(microphone.firstOffsetSeconds, specifier: "%.3f")–\(microphone.lastOffsetSeconds, specifier: "%.3f") s into the session")
                            .font(.caption).foregroundStyle(BrandPalette.secondaryText)
                    }
                    if let audio = video.audioTrackRange, let app = video.segment.applicationBundleIdentifier {
                        Text("App audio · \(app) · \(audio.durationSeconds, specifier: "%.3f") s")
                            .font(.caption).foregroundStyle(BrandPalette.secondaryText)
                    } else if let audio = video.audioTrackRange {
                        Text("System audio · \(audio.durationSeconds, specifier: "%.3f") s")
                            .font(.caption).foregroundStyle(BrandPalette.secondaryText)
                    }
                    if let microphone = video.isolatedAudioTracks?.first(where: { $0.role == .microphone }),
                       let device = video.segment.microphoneDeviceUID {
                        Text("Microphone · \(device) · \(microphone.range.durationSeconds, specifier: "%.3f") s")
                            .font(.caption).foregroundStyle(BrandPalette.secondaryText)
                    }
                    if video.recovered {
                        BrandNotice(text: "Recovered capture. Coverage before interruption is unverified.")
                    }
                } else {
                    Text("Import time is not the recording date. Original bytes are kept locally.")
                        .font(.callout).foregroundStyle(BrandPalette.secondaryText)
                }
                if let organization = recording.organization {
                    if let project = organization.project { LabeledContent("Project", value: project) }
                    if !organization.tags.isEmpty { LabeledContent("Tags", value: organization.tags.joined(separator: ", ")) }
                }
                Button("Edit Project and Tags…", systemImage: "tag") { editingOrganization = true }
                    .disabled(model.isBusy || recorder.isActive)
                notesEditor
                if supportsFrameLinks { savedFrameLinks }
                if let bookmarkSeekMessage {
                    Text(bookmarkSeekMessage).font(.caption).foregroundStyle(BrandPalette.secondaryText)
                }
                DisclosureGroup("Related local processing data") {
                    VStack(alignment: .leading, spacing: 6) {
                        Button("Check Related Jobs") { checkRelatedJobs() }
                            .disabled(inventoryRequestID != nil || jobMonitoring?.store == nil)
                        if jobMonitoring?.store == nil { Text("The local job store is unavailable.") }
                        if inventoryRequestID != nil { ProgressView("Checking local jobs…") }
                        if let inventoryError { Text(inventoryError).font(.caption) }
                        if let jobInventory {
                            let qualifier = jobInventory.isComplete ? "" : "At least "
                            Text("\(qualifier)\(jobInventory.relatedJobs) related jobs, \(jobInventory.committedOutputs) registered outputs, \(jobInventory.correctionRevisions) correction revisions and \(jobInventory.speechApprovals) stored speech approval records.")
                            let intentQualifier = jobInventory.outputIntentsComplete ? "" : "At least "
                            Text("\(intentQualifier)\(jobInventory.outputIntents) recorded output writes are pending or need review; \(jobInventory.unlinkedOutputIntents) have a missing or different job identity, \(jobInventory.sharedOutputIntents) include other recordings and \(jobInventory.differentDigestOutputIntents) use a different digest for this recording ID.")
                            Text("Intent identities are checked for consistency, not authenticated. The count does not establish whether a writer is active or a file can be removed.")
                            Text("\(jobInventory.sharedInputJobs) jobs also reference other recordings; \(jobInventory.differentDigestJobs) reference a different digest for this recording ID; \(jobInventory.runningJobs) are recorded as running or pausing.")
                            if !jobInventory.isComplete {
                                Text("The job check stopped after \(jobInventory.scannedJobs) jobs; job-related counts are lower bounds and further related data may exist.")
                            }
                            if !jobInventory.outputIntentsComplete {
                                Text("The output-intent check stopped after \(jobInventory.scannedOutputIntents) records; intent counts are lower bounds and further records may exist.")
                            }
                            Text("These counts are a point-in-time database snapshot and can change. They exclude source files, notes, other unlinked or mismatched database records, untracked files, exports, journals, backups and remote copies. This check does not delete anything.")
                        }
                    }.font(.caption).foregroundStyle(BrandPalette.secondaryText).padding(.top, 4)
                }
                RecordingSpeechPanel(recording: recording, controller: speech, store: jobMonitoring?.store,
                                     seekDisabled: checking || model.isBusy || recorder.isActive, onSeek: seekOriginal)
                if recording.contentType == UTType.png.identifier {
                    LocalVisualTextPanel(recording: recording, model: model, recorder: recorder)
                }
                originalReview
                Button("Export Source Package…", systemImage: "square.and.arrow.up") {
                    model.chooseSourceExport(for: recording)
                }
                .buttonStyle(.bordered).disabled(model.isBusy || recorder.isActive || checking)
                let archives = model.localArchives.destinations.filter(\.enabled)
                if !archives.isEmpty {
                    Menu("Copy to Local Archive", systemImage: "externaldrive") {
                        ForEach(archives) { target in
                            Button(target.name) {
                                archiveTarget = target
                                confirmArchive = true
                            }
                        }
                    }
                    .disabled(model.isBusy || recorder.isActive || checking)
                    .confirmationDialog("Mirror this source package?", isPresented: $confirmArchive, titleVisibility: .visible,
                                        presenting: archiveTarget) { target in
                        Button("Copy to Archive") {
                            guard !recorder.isActive else { return }
                            model.archiveSourcePackage(recording, to: target)
                        }
                        Button("Cancel", role: .cancel) {}
                    } message: { target in
                        Text("Copy the original and any saved notes and metadata to \(target.folder.path). An identical archive revision is verified and reused. Synced folders may upload the copy.")
                    }
                }
                if let segment = recording.librarySegment {
                    Button("Export Session Sources…", systemImage: "folder.badge.plus") {
                        model.chooseSessionExport(segment.sessionID)
                    }
                    .buttonStyle(.bordered).disabled(model.isBusy || recorder.isActive || checking)
                }
                Text("Source packages include the original, metadata, checksums and any saved notes, including project names, tags, filenames and microphone device identifiers. Synced folders may upload these files. Checksums detect changes but do not authenticate the package.")
                    .font(.caption).foregroundStyle(BrandPalette.secondaryText)
                Spacer(minLength: 0)
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .background(BrandPalette.canvas).tint(BrandPalette.information)
        .id(recording.id)
        .sheet(isPresented: $editingOrganization) {
            RecordingOrganizationEditor(recording: recording, model: model).id(recording.id)
        }
        .onChange(of: recording.id) { _, _ in
            clearPreview()
            clearJobInventory()
            speech.stopAndClear(resetTrack: true)
            matchesExpanded = false
            editingOrganization = false
            confirmLocalDeletion = false
            localDeletionTarget = nil
        }
        .onChange(of: model.selectedID) { _, id in
            if id != recording.id {
                clearPreview()
                speech.stopAndClear(resetTrack: true)
                clearJobInventory()
                linkedFrame.clear(using: recorder.processingCoordinator)
            }
        }
        .onChange(of: model.noteDraft(for: recording.id).revision) { _, _ in
            linkedFrame.clear(using: recorder.processingCoordinator)
        }
        .onChange(of: recording.sha256) { _, _ in linkedFrame.clear(using: recorder.processingCoordinator) }
        .onChange(of: recorder.isActive) { _, active in
            if active {
                speech.stopAndClear()
                linkedFrame.clear(using: recorder.processingCoordinator)
            }
        }
        .onDisappear {
            clearPreview()
            clearJobInventory()
            speech.stopAndClear(resetTrack: true)
            linkedFrame.clear(using: recorder.processingCoordinator)
        }
    }

    private var localDeletionButton: some View {
        Button(role: .destructive) {
            localDeletionTarget = recording
            confirmLocalDeletion = true
        } label: {
            Label("Delete Local Recording…", systemImage: "trash")
        }
        .buttonStyle(.bordered)
        .disabled(model.isBusy || recorder.isActive || checking || speech.isBusy || model.hasNoteOperations || model.hasCorrectionOperations)
        .confirmationDialog("Permanently delete this local recording?", isPresented: $confirmLocalDeletion,
                            titleVisibility: .visible, presenting: localDeletionTarget) { target in
            Button("Delete Local Recording", role: .destructive) {
                guard !recorder.isActive, !model.isBusy, model.selectedID == target.id, recording.id == target.id else { return }
                clearPreview()
                speech.stopAndClear(resetTrack: true)
                linkedFrame.clear(using: recorder.processingCoordinator)
                model.deleteLocalRecording(target, using: recorder.processingCoordinator)
            }
            Button("Cancel", role: .cancel) {}
        } message: { target in
            Text("Delete \(target.title) from this library, including its original, saved notes, unsaved drafts and associated local processing results. Shared or unresolved job data can block deletion. Source packages, archive copies and other external copies require separate cleanup. A confirmed deletion cannot be undone.")
        }
    }

    private var notesEditor: some View {
        let action: (@MainActor (MediaNoteBookmark) -> Void)?
        if isMedia {
            action = { bookmark in seekBookmark(bookmark) }
        } else {
            action = nil
        }
        return RecordingNotesEditor(recordingID: recording.id, model: model, draft: model.noteDraft(for: recording.id),
                                    seekBookmark: action, seekDisabled: checking || model.isBusy || recorder.isActive)
    }

    @ViewBuilder
    private var savedFrameLinks: some View {
        let draft = model.noteDraft(for: recording.id)
        let links = MediaFrameLink.saved(in: draft.savedText, sha256: recording.sha256)
        if !links.isEmpty {
            DisclosureGroup("Saved screen frames") {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(links) { link in
                        Button("Open frame near \(link.label)") {
                            linkedFrame.open(link, recording: recording, model: model, recorder: recorder)
                        }
                        .buttonStyle(.link)
                        .disabled(linkedFrame.isRunning || draft.busy || checking || model.isBusy || recorder.isActive)
                    }
                    if linkedFrame.isRunning { ProgressView("Verifying original and loading frame…") }
                    if let message = linkedFrame.message { BrandNotice(text: message, kind: .warning) }
                    if let frame = linkedFrame.frame {
                        Text("Screen frame at \(frame.seconds, specifier: "%.3f") seconds")
                            .font(.caption)
                        Image(decorative: frame.image, scale: 1, orientation: .up)
                            .resizable().scaledToFit().frame(maxHeight: 360)
                        Button("Close Frame") { linkedFrame.clear(using: recorder.processingCoordinator) }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var originalReview: some View {
        if checking {
            ProgressView("Verifying original…")
        } else if let verificationError {
            BrandNotice(text: verificationError, kind: .critical)
            Button("Retry verification") { startReview() }.buttonStyle(.bordered).disabled(model.isBusy)
        } else if let audioPlayback {
            Label("Original integrity verified", systemImage: "checkmark.shield")
                .foregroundStyle(BrandPalette.verified)
            AudioReviewControls(playback: audioPlayback)
            bookmarkControl {
                addBookmark(seconds: audioPlayback.currentTime, duration: audioPlayback.duration)
            }
        } else if let previewURL {
            Label("Original integrity verified", systemImage: "checkmark.shield")
                .foregroundStyle(BrandPalette.verified)
            if let player {
                if let item = player.currentItem {
                    MediaTrackStatus(item: item).id(ObjectIdentifier(item))
                    if let tracks = recording.screenVideo?.isolatedAudioTracks {
                        IsolatedAudioPlayback(player: player, item: item, provenance: tracks).id(ObjectIdentifier(item))
                    }
                }
                MediaPreview(player: player).frame(minHeight: 220)
                bookmarkControl {
                    let duration = player.currentItem.flatMap { $0.status == .readyToPlay ? $0.duration.seconds : nil }
                    addBookmark(seconds: player.currentTime().seconds, duration: duration)
                }
                if supportsFrameLinks {
                    let draft = model.noteDraft(for: recording.id)
                    Button("Link Screen Frame at Playhead", systemImage: "photo") { addFrameLink(player) }
                        .disabled(!draft.loaded || draft.busy || model.isBusy || recorder.isActive)
                    if let frameLinkMessage {
                        Text(frameLinkMessage).font(.caption).foregroundStyle(BrandPalette.secondaryText)
                    }
                }
                if recording.screenVideo?.segment.includesVideo == true {
                    LocalVisualTextPanel(recording: recording, model: model, recorder: recorder,
                                         frameTime: { player.currentTime().seconds })
                }
            } else {
                OriginalPreview(url: previewURL).frame(minHeight: 220)
            }
        } else {
            Button("Review Original", systemImage: "play.rectangle") { startReview() }.buttonStyle(.bordered).disabled(model.isBusy)
            Text("Recollect verifies the stored file before opening its native preview.")
                .font(.caption).foregroundStyle(BrandPalette.secondaryText)
        }
    }

    private func bookmarkControl(action: @escaping () -> Void) -> some View {
        let draft = model.noteDraft(for: recording.id)
        return VStack(alignment: .leading, spacing: 6) {
            Button("Bookmark Playhead", systemImage: "bookmark", action: action)
                .disabled(!draft.loaded || draft.busy || model.isBusy || recorder.isActive)
                .help("Add the current media time to the notes draft, then save the note to keep it.")
            if let bookmarkMessage {
                Text(bookmarkMessage).font(.caption).foregroundStyle(BrandPalette.secondaryText)
            }
        }
    }

    @MainActor
    private func checkRelatedJobs() {
        guard inventoryRequestID == nil, let store = jobMonitoring?.store, model.selectedID == recording.id else { return }
        let request = UUID()
        inventoryRequestID = request
        inventoryError = nil
        jobInventory = nil
        let input = JobInput(assetID: recording.id, sha256: recording.sha256)
        inventoryTask = Task {
            defer { if inventoryRequestID == request { inventoryRequestID = nil; inventoryTask = nil } }
            do {
                let result = try await store.sourceJobInventory(for: input)
                try Task.checkCancellation()
                guard inventoryRequestID == request, model.selectedID == recording.id,
                      jobMonitoring?.store === store else { return }
                jobInventory = result
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, inventoryRequestID == request else { return }
                inventoryError = "The local job inventory is unavailable or contains invalid records. No data was changed."
            }
        }
    }

    @MainActor
    private func clearJobInventory() {
        inventoryTask?.cancel()
        inventoryTask = nil
        inventoryRequestID = nil
        inventoryError = nil
        jobInventory = nil
    }

    @MainActor
    private func startReview() {
        reviewTask?.cancel()
        reviewTask = Task { await review() }
    }

    @MainActor
    private func seekOriginal(_ seconds: Double) {
        guard !checking, !model.isBusy, !recorder.isActive, let transcript = speech.session.transcript,
              let source = transcript.source, source.assetID == recording.id, source.sha256 == recording.sha256,
              let duration = transcript.segments.last?.endSeconds else { return }
        reviewTask?.cancel()
        audioPlayback?.pause()
        reviewTask = Task {
            checking = true
            verificationError = nil
            defer { checking = false }
            do {
                if isAudio {
                    guard seconds.isFinite, seconds >= 0, seconds < duration else { return }
                    let next = try await prepareAudioPlayback(for: source)
                    try Task.checkCancellation()
                    guard model.selectedID == source.assetID, !recorder.isActive, !model.isBusy,
                          speech.session.transcript?.id == transcript.id else { return }
                    guard seconds <= next.duration else { throw MediaReviewError.invalidRead }
                    next.seek(to: seconds)
                    audioPlayback = next
                    return
                }
                _ = try await TranscriptSeek.perform(seconds: seconds, sourceDuration: duration,
                    isCurrent: { model.selectedID == source.assetID && !recorder.isActive && speech.session.transcript?.id == transcript.id },
                    verify: { try await model.verifiedOriginal(for: source) }, deliver: { url, target in
                        player?.pause()
                        previewURL = url
                        let mediaPlayer = AVPlayer(url: url)
                        mediaPlayer.allowsExternalPlayback = false
                        player = mediaPlayer
                        mediaPlayer.seek(to: CMTime(seconds: target, preferredTimescale: 1_000))
                    })
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                verificationError = error.localizedDescription
            }
        }
    }

    private func addFrameLink(_ player: AVPlayer) {
        guard model.selectedID == recording.id, supportsFrameLinks, !model.isBusy, !recorder.isActive,
              let item = player.currentItem, item.status == .readyToPlay,
              let link = MediaFrameLink(seconds: player.currentTime().seconds), link.seconds <= item.duration.seconds else {
            frameLinkMessage = "Wait until the original is ready to play."
            return
        }
        let draft = model.noteDraft(for: recording.id)
        let previous = MediaFrameLink.saved(in: draft.text, sha256: recording.sha256)
        guard !previous.contains(link), previous.count < MediaFrameLink.maximumDisplayed else {
            frameLinkMessage = previous.contains(link)
                ? "A frame link already exists at \(link.label)."
                : "This note already contains \(MediaFrameLink.maximumDisplayed) frame links."
            return
        }
        frameLinkMessage = draft.appendExcerpt(link.markdown(sha256: recording.sha256))
            ? "Frame linked in the notes draft. Save Notes to keep it."
            : "There’s no room to add the frame link to this note."
    }

    private func addBookmark(seconds: Double, duration: Double?) {
        bookmarkMessage = nil
        let draft = model.noteDraft(for: recording.id)
        guard model.selectedID == recording.id, !checking, !model.isBusy, !recorder.isActive,
              let duration, let bookmark = MediaNoteBookmark(seconds: seconds),
              bookmark.seconds <= duration else {
            bookmarkMessage = "Wait until the original is ready to play."
            return
        }
        let previous = MediaNoteBookmark.saved(in: draft.text, for: recording.id)
        guard previous.count < MediaNoteBookmark.maximumDisplayed else {
            bookmarkMessage = "This note already contains \(MediaNoteBookmark.maximumDisplayed) bookmarks."
            return
        }
        guard !previous.contains(bookmark) else {
            bookmarkMessage = "A bookmark already exists at \(bookmark.label)."
            return
        }
        bookmarkMessage = draft.appendExcerpt(bookmark.markdown(for: recording.id))
            ? "Bookmark added to the notes draft. Save Notes to keep it."
            : "There’s no room to add the bookmark to this note."
    }

    @MainActor
    private func seekBookmark(_ bookmark: MediaNoteBookmark) {
        guard !checking, !model.isBusy, !recorder.isActive, model.selectedID == recording.id else { return }
        let source = JobInput(assetID: recording.id, sha256: recording.sha256)
        reviewTask?.cancel()
        audioPlayback?.pause()
        checking = true
        verificationError = nil
        bookmarkSeekMessage = nil
        reviewTask = Task {
            defer { checking = false }
            do {
                let nextAudio: PreparedAudioPlayback?
                let asset: AVURLAsset?
                let duration: Double
                if isAudio {
                    let prepared = try await prepareAudioPlayback(for: source)
                    nextAudio = prepared
                    asset = nil
                    duration = prepared.duration
                } else {
                    let url = try await model.verifiedOriginal(for: source)
                    let video = AVURLAsset(url: url, options: [AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue])
                    nextAudio = nil
                    asset = video
                    duration = try await video.load(.duration).seconds
                }
                let library = try await model.openLibrary()
                let isSaved = try await bookmark.isSaved(in: library, for: source.assetID)
                try Task.checkCancellation()
                guard !model.isBusy, !recorder.isActive, model.selectedID == source.assetID,
                      MediaNoteBookmark.saved(in: model.noteDraft(for: source.assetID).savedText, for: source.assetID).contains(bookmark) else { return }
                guard isSaved else {
                    bookmarkSeekMessage = "This bookmark is no longer in the saved note. Reload the note to see the current bookmarks."
                    return
                }
                guard duration.isFinite, duration > 0, bookmark.seconds <= duration else {
                    bookmarkSeekMessage = "This bookmark is outside the original’s playback range."
                    return
                }
                if let nextAudio {
                    nextAudio.seek(to: bookmark.seconds)
                    audioPlayback = nextAudio
                    return
                }
                guard let asset else { return }
                player?.pause()
                let next = AVPlayer(playerItem: AVPlayerItem(asset: asset))
                next.allowsExternalPlayback = false
                previewURL = asset.url
                player = next
                await next.seek(to: CMTime(value: bookmark.milliseconds, timescale: 1_000), toleranceBefore: .zero, toleranceAfter: .zero)
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                bookmarkSeekMessage = error.localizedDescription
            }
        }
    }

    @MainActor
    private func review() async {
        guard !checking else { return }
        let requestedID = recording.id
        checking = true
        verificationError = nil
        defer { checking = false }
        do {
            if isAudio {
                let source = JobInput(assetID: recording.id, sha256: recording.sha256)
                let prepared = try await prepareAudioPlayback(for: source)
                guard !Task.isCancelled, requestedID == model.selectedID, !recorder.isActive else { return }
                audioPlayback = prepared
                return
            }
            let url = try await model.verifiedOriginal(for: recording)
            guard !Task.isCancelled, requestedID == model.selectedID else { return }
            previewURL = url
            if isMedia {
                let mediaPlayer = AVPlayer(url: url)
                mediaPlayer.allowsExternalPlayback = false
                player = mediaPlayer
            }
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            verificationError = error.localizedDescription
        }
    }

    @MainActor
    private func prepareAudioPlayback(for source: JobInput) async throws -> PreparedAudioPlayback {
        let url = try await model.verifiedOriginal(for: source)
        let size = recording.byteCount
        let prepare = Task.detached(priority: .userInitiated) {
            try PreparedAudioReview.prepare(url: url, expectedSize: size, expectedSHA256: source.sha256)
        }
        let input = try await withTaskCancellationHandler {
            try await prepare.value
        } onCancel: {
            prepare.cancel()
        }
        try Task.checkCancellation()
        guard model.selectedID == source.assetID, !recorder.isActive else { throw CancellationError() }
        return try PreparedAudioPlayback(input)
    }

    private func clearPreview() {
        bookmarkMessage = nil
        bookmarkSeekMessage = nil
        reviewTask?.cancel()
        reviewTask = nil
        player?.pause()
        player = nil
        audioPlayback?.pause()
        audioPlayback = nil
        previewURL = nil
        verificationError = nil
    }
}

@MainActor
private struct AudioReviewControls: View {
    let playback: PreparedAudioPlayback
    @State private var playbackFailed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                HStack {
                    Button(playback.isPlaying ? "Pause" : "Play",
                           systemImage: playback.isPlaying ? "pause.fill" : "play.fill") {
                        playbackFailed = !playback.togglePlayback()
                    }
                    Slider(value: Binding(get: { playback.currentTime }, set: { playback.seek(to: $0) }),
                           in: 0...playback.duration) {
                        Text("Playback position")
                    }
                    Text("\(playbackTime(playback.currentTime)) / \(playbackTime(playback.duration))")
                        .monospacedDigit()
                }
            }
            if playbackFailed {
                BrandNotice(text: "Audio playback could not start. Check your audio output and try again.", kind: .warning)
            }
        }
    }

    private func playbackTime(_ seconds: Double) -> String {
        Duration.seconds(seconds).formatted(.time(pattern: .hourMinuteSecond))
    }
}

struct MatchingOriginalsDisclosure: View {
    let matches: [Recording]
    @Binding var isExpanded: Bool
    let select: (UUID) -> Void

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            VStack(alignment: .leading, spacing: 8) {
                Text("These items have the same saved size and SHA-256. Each keeps its own provenance. Verify an original before relying on it.")
                    .font(.caption).foregroundStyle(BrandPalette.secondaryText)
                ForEach(matches) { match in
                    Button { select(match.id) } label: {
                        VStack(alignment: .leading) {
                            Text(match.originalFilename).lineLimit(2)
                            Text(match.importedAt, format: .dateTime).font(.caption)
                            Text("Item \(match.id.uuidString.prefix(8))").font(.caption)
                        }
                    }.buttonStyle(.link)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            Text("\(matches.count) other \(matches.count == 1 ? "item" : "items") with matching saved content")
        }
    }
}

private struct MediaPreview: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .inline
        view.showsSharingServiceButton = false
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        view.player = player
    }

    static func dismantleNSView(_ view: AVPlayerView, coordinator: ()) {
        view.player?.pause()
        view.player = nil
    }
}

private struct OriginalPreview: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> NSView {
        if let preview = QLPreviewView(frame: .zero, style: .normal) { return preview }
        return NSTextField(labelWithString: "A native preview is unavailable for this file.")
    }

    func updateNSView(_ view: NSView, context: Context) {
        (view as? QLPreviewView)?.previewItem = url as NSURL
    }

    static func dismantleNSView(_ view: NSView, coordinator: ()) {
        (view as? QLPreviewView)?.previewItem = nil
        (view as? QLPreviewView)?.close()
    }
}
