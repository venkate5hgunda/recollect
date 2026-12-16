import RecollectCore
import SwiftUI
import UniformTypeIdentifiers

struct RecordingSpeechPanel: View {
    let recording: Recording
    @Bindable var controller: RecordingSpeechController
    let store: JobStore?
    var seekDisabled = false
    var onSeek: ((Double) -> Void)? = nil
    @State private var confirm = false
    @State private var confirmSummary = false
    @State private var revokePresentation: UUID?
    @State private var confirmRevocation = false
    @State private var summaryExportID: UUID?
    @State private var confirmSummaryExport = false
    @State private var chooseSummaryFolder = false
    @State private var summaryTemplate: LocalTranscriptSummary.Template = .meeting

    private struct MonitorKey: Hashable {
        let presentationID: UUID?
        let storeID: ObjectIdentifier?
    }

    private var selectedRole: SpeechJobContext.AudioRole? { controller.selectedAudioRole(for: recording) }

    private func label(for role: SpeechJobContext.AudioRole) -> String {
        switch role {
        case .system: "System audio"
        case .application: "App audio"
        case .microphone: "Microphone"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Local transcript").font(.headline)
            if controller.speechRevision == nil {
                Text("Local speech and transcript review are off in Recollect Settings.")
                    .font(.caption).foregroundStyle(BrandPalette.secondaryText)
            } else {
                speechTools
            }
        }
        .onChange(of: controller.speechRevision) { _, _ in
            confirm = false
            confirmSummary = false
            controller.stopAndClear()
        }
        .onChange(of: controller.summaryRevision) { _, _ in
            confirmSummary = false
            controller.clearSummary()
        }
    }

    private var speechTools: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let tracks = recording.screenVideo?.isolatedAudioTracks {
                Picker("Transcription track", selection: Binding(get: { selectedRole }, set: { role in
                    controller.selectAudioRole(role, for: recording)
                })) {
                    Text("Choose a track").tag(Optional<SpeechJobContext.AudioRole>.none)
                    ForEach(tracks, id: \.role) { track in
                        Text(label(for: track.role)).tag(Optional(track.role))
                    }
                }
                .pickerStyle(.menu).disabled(controller.isBusy || confirm)
            } else if let clip = recording.screenVideo, !clip.hasSingleAudioTrack {
                Text("This screen clip was recorded without audio.")
                    .font(.caption).foregroundStyle(BrandPalette.secondaryText)
            } else {
                Text("Selected source only · 16-bit mono PCM WAV or CAF, or audio from a saved screen clip · no speaker identification")
                .font(.caption).foregroundStyle(BrandPalette.secondaryText)
            }
            HStack {
                Text("Language locale")
                TextField("Language locale", text: $controller.localeIdentifier)
                    .textFieldStyle(.roundedBorder).frame(maxWidth: 180)
                    .disabled(controller.isBusy)
            }
            HStack {
                Button("Transcribe…") { confirm = true }
                    .disabled(!controller.canStart(recording, store: store))
                Button("Review Saved") { controller.reviewSaved(recording, store: store) }
                    .disabled(!controller.canStart(recording, store: store))
                    .help("Open available, currently approved transcript chunks for this source and locale without running speech recognition.")
                if controller.isBusy && !controller.revokingTranscriptAccess {
                    Button("Stop") {
                        if controller.isFindingLocales { controller.cancelLocaleSearch() }
                        else if controller.isSummarizing { controller.clearSummary() }
                        else { controller.stopAndClear() }
                    }
                }
            }
            Button("Find Saved Locales") { controller.findSavedLocales(recording, store: store) }
                .disabled(!controller.canFindSavedLocales(recording, store: store))
            if controller.isFindingLocales { ProgressView("Checking saved locale records…") }
            if let localeSearchMessage = controller.localeSearchMessage {
                Text(localeSearchMessage).font(.caption).foregroundStyle(BrandPalette.secondaryText)
            }
            if let inventory = controller.savedLocales {
                VStack(alignment: .leading, spacing: 4) {
                    Text(inventory.locales.isEmpty ? "No matching saved locale records found." : "Choose a saved locale, then select Review Saved:")
                    ForEach(inventory.locales, id: \.self) { locale in
                        Button(locale) { controller.localeIdentifier = locale }.buttonStyle(.link)
                            .disabled(controller.isBusy)
                    }
                    if !inventory.isComplete {
                        Text("Only the first \(inventory.scannedJobs) job records were checked; other locales may exist.")
                    }
                    if inventory.localesTruncated {
                        Text("Only the first \(inventory.locales.count) matching locales are shown.")
                    }
                    Text("This point-in-time list covers approved completed records for this source and the current local processing configuration. It does not prove the source or transcript is readable; Review Saved checks again.")
                }.font(.caption).foregroundStyle(BrandPalette.secondaryText)
            }
            if store == nil {
                Text("Background job storage is unavailable. Open Jobs or retry monitoring.")
                    .font(.caption).foregroundStyle(BrandPalette.secondaryText)
            }
            if controller.revokingTranscriptAccess { ProgressView("Revoking transcript access…") }
            if controller.preparing { ProgressView(controller.reviewingSaved ? "Preparing saved transcript…" : "Preparing local transcription…") }
            switch controller.session.state {
            case .requestingPermission: ProgressView("Waiting for speech permission…")
            case .processing: SpeechRunProgressView(progress: controller.session.progress)
            case .reviewing: ProgressView("Opening saved transcript…")
            case .stopping: ProgressView("Stopping transcription…")
            case .denied: BrandNotice(text: "Speech permission is unavailable. Check Privacy & Security in System Settings.", kind: .warning)
            case .interrupted: BrandNotice(text: "Transcription stopped. Completed chunks may remain stored locally.")
            case .unavailable: BrandNotice(text: "Transcription could not finish. Check the source format, language, local model availability and job status.", kind: .warning)
            case .savedUnavailable: BrandNotice(text: "No currently approved saved transcript chunks could be opened for this source and locale. Review the source and locale, or transcribe after confirming.", kind: .warning)
            case .idle, .completed: EmptyView()
            }
            if let message = controller.message { BrandNotice(text: message, kind: .warning) }
            if let transcript = controller.session.transcript {
                Text(selectedRole.map { "Unreviewed transcript · \(label(for: $0))" } ?? "Unreviewed transcript")
                    .font(.subheadline.weight(.semibold))
                if let locale = transcript.segments.first?.artifact?.transcript.localeIdentifier {
                    Text("Transcript locale: \(locale)").font(.caption).foregroundStyle(BrandPalette.secondaryText)
                }
                if transcript.missingChunkCount > 0 {
                    BrandNotice(text: "Partial transcript: \(transcript.segments.count) saved chunks shown; \(transcript.missingChunkCount) planned chunks are unavailable. Missing ranges are not silence. This snapshot may change.", kind: .warning)
                }
                Text("Times are relative to the original. Select a time to seek, then press Play.")
                    .font(.caption).foregroundStyle(BrandPalette.secondaryText)
                LocalSpeechTranscriptView(transcript: transcript, seekDisabled: seekDisabled, onSeek: onSeek,
                                          correctionController: controller, correctionStore: store)
                Button("Revoke Saved Transcript Access…") {
                    revokePresentation = transcript.id
                    confirmRevocation = true
                }
                .disabled(controller.isBusy || store == nil)
                .confirmationDialog("Revoke access to the displayed transcript?", isPresented: $confirmRevocation,
                                    titleVisibility: .visible, presenting: revokePresentation) { presentationID in
                    Button("Revoke Access", role: .destructive) {
                        Task { await controller.revokePresentedAccess(presentationID: presentationID, store: store) }
                    }
                    Button("Cancel", role: .cancel) {}
                } message: { _ in
                    Text("This closes the displayed transcript and removes approval for its saved chunks. The original recording, stored transcript, and corrections stay on disk. Confirm transcription again to grant access.")
                }
                Text("Recognition and timing may be wrong or split words at chunk boundaries. No speaker identities are inferred.")
                    .font(.caption).foregroundStyle(BrandPalette.secondaryText)
                if LocalTranscriptSummary.passages(from: transcript) != nil {
                    if controller.summaryRevision == nil {
                        Text("Local summaries are off in Recollect Settings.")
                            .font(.caption).foregroundStyle(BrandPalette.secondaryText)
                    } else if LocalTranscriptSummary.isAvailable {
                        Picker("Summary template", selection: $summaryTemplate) {
                            ForEach(LocalTranscriptSummary.Template.allCases) { template in
                                Text(template.rawValue).tag(template)
                            }
                        }
                        .pickerStyle(.menu).disabled(controller.isSummarizing)
                        Button("Summarize Locally…") { confirmSummary = true }
                            .disabled(controller.isBusy || store == nil)
                            .confirmationDialog("Summarize this transcript locally?", isPresented: $confirmSummary, titleVisibility: .visible) {
                                Button("Summarize This Transcript") { controller.generateSummary(template: summaryTemplate, store: store) }
                                Button("Cancel", role: .cancel) {}
                            } message: {
                                Text("Use Apple’s on-device model to summarize the currently approved transcript. Review the draft against the linked excerpts.")
                            }
                    } else {
                        Text("Local summaries require an available Apple Intelligence model on macOS 26 or later.")
                            .font(.caption).foregroundStyle(BrandPalette.secondaryText)
                    }
                }
                if controller.isExportingSummary {
                    ProgressView("Verifying and exporting summary…")
                } else if controller.isSummarizing {
                    ProgressView("Summarizing the approved transcript…")
                }
                if let exported = controller.summaryExportMessage { Text(exported).font(.caption) }
                if let message = controller.summaryMessage { BrandNotice(text: message, kind: .warning) }
                if controller.summaryRevision != nil, let summary = controller.summary {
                    Text("Unreviewed summary").font(.subheadline.weight(.semibold))
                    ForEach(Array(summary.enumerated()), id: \.offset) { _, finding in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(finding.kind.title).font(.caption.weight(.semibold))
                            Text(finding.claim).textSelection(.enabled)
                            if let owner = finding.owner { Text("Owner · \(owner)").font(.caption) }
                            if let date = finding.dueDate { Text("Due · \(date)").font(.caption) }
                            Text("“\(finding.quote)”").font(.caption).textSelection(.enabled)
                            if let onSeek {
                                Button("Play from \(LocalSpeechTime.label(finding.startSeconds))") { onSeek(finding.startSeconds) }
                                    .buttonStyle(.link).disabled(seekDisabled)
                            }
                        }
                    }
                    if let report = controller.summaryReport {
                        Button("Export Summary JSON…", systemImage: "square.and.arrow.up") {
                            summaryExportID = report.id
                            confirmSummaryExport = true
                        }
                        .disabled(controller.isBusy || seekDisabled || store == nil)
                        .confirmationDialog("Export this unreviewed summary?", isPresented: $confirmSummaryExport, titleVisibility: .visible) {
                            Button("Choose Folder…") { chooseSummaryFolder = true }
                            Button("Cancel", role: .cancel) { summaryExportID = nil }
                        } message: {
                            Text("The JSON includes transcript excerpts and source references. A synced folder may upload the file. Exported copies remain after you revoke transcript access.")
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: MonitorKey(presentationID: controller.session.transcript?.id,
                             storeID: store.map { ObjectIdentifier($0) })) {
            await controller.monitorPresentedTranscript(store: store)
        }
        .fileImporter(isPresented: $chooseSummaryFolder, allowedContentTypes: [.folder]) { result in
            defer { summaryExportID = nil }
            if let id = summaryExportID, case .success(let folder) = result {
                controller.exportSummary(id, to: folder, store: store)
            }
        }
        .confirmationDialog(selectedRole.map { "Transcribe \(label(for: $0).lowercased()) locally?" } ?? "Transcribe this source locally?", isPresented: $confirm, titleVisibility: .visible) {
            Button("Transcribe This Source") { controller.startAfterConfirmation(recording, store: store) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Only continue if you are authorized to process this source and everyone recorded. Recollect requests Apple on-device speech recognition for \(controller.localeIdentifier), with no network fallback. The model may be unavailable or inaccurate. Partial and completed transcripts and job records remain stored locally even if stopped. Configurable scope and retention rules are not yet implemented; use only an eligible source.")
        }
    }
}

struct SpeechRunProgressView: View {
    let progress: SpeechRunProgress?

    var body: some View {
        if let progress {
            if progress.completedChunks == progress.totalChunks {
                ProgressView("Verifying the assembled transcript…")
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    ProgressView(value: Double(progress.completedChunks), total: Double(progress.totalChunks)) {
                        let remaining = progress.totalChunks - progress.completedChunks
                        Text("Transcribing · \(progress.completedChunks) of \(progress.totalChunks) chunks complete · \(remaining) remaining")
                    }
                    if let estimate = progress.estimatedProcessingSeconds {
                        let style = Duration.UnitsFormatStyle(allowedUnits: [.hours, .minutes, .seconds], width: .abbreviated)
                        let lower = Duration.seconds(estimate.lowerBound).formatted(style)
                        let upper = Duration.seconds(estimate.upperBound).formatted(style)
                        Text("Estimated processing time is \(lower) to \(upper) if all remaining chunks need recognition.")
                            .font(.caption).foregroundStyle(BrandPalette.secondaryText)
                    } else {
                        Text("Estimated processing time is unknown.")
                            .font(.caption).foregroundStyle(BrandPalette.secondaryText)
                    }
                }
            }
        } else {
            ProgressView("Preparing transcription chunks…")
        }
    }
}
