import AVFoundation
import Combine
import QuickLookUI
import RecollectCore
import SwiftUI
import UniformTypeIdentifiers

struct RecordingDetail: View {
    let recording: Recording
    let model: LibraryModel
    @State private var previewURL: URL?
    @State private var player: AVAudioPlayer?
    @State private var reviewBytes: Data?
    @State private var fileSnapshot: FileBackedReviewSnapshot?
    @State private var mediaInspection: MediaInspection?
    @State private var checking = false
    @State private var verificationError: String?
    @State private var reviewTask: Task<Void, Never>?
    @State private var reviewGeneration = UUID()
    @State private var matchesExpanded = false

    private var isMedia: Bool {
        guard let type = recording.contentType.flatMap({ UTType($0) }) else { return false }
        return type.conforms(to: .audio) || type.conforms(to: .movie)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(recording.title).font(.title2.weight(.semibold)).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
                    GridRow { Text("Original file").foregroundStyle(BrandPalette.secondaryText); Text(recording.originalFilename).lineLimit(2).truncationMode(.middle).help(recording.originalFilename) }
                    GridRow { Text("Saved locally").foregroundStyle(BrandPalette.secondaryText); Text(recording.importedAt, format: .dateTime) }
                    GridRow { Text("Size").foregroundStyle(BrandPalette.secondaryText); Text(ByteCountFormatter.string(fromByteCount: recording.byteCount, countStyle: .file)) }
                }
                .textSelection(.enabled)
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
                } else {
                    Text("Import time is not the recording date. Original bytes are kept locally; no transcription or upload has run.")
                        .font(.callout).foregroundStyle(BrandPalette.secondaryText)
                }
                if checking {
                    ProgressView("Verifying original…")
                } else if let verificationError {
                    BrandNotice(text: verificationError, kind: .critical)
                    Button("Retry verification") { startReview() }.buttonStyle(.bordered)
                } else if let previewURL {
                    Label("Original integrity verified", systemImage: "checkmark.shield")
                        .foregroundStyle(BrandPalette.verified)
                    if let mediaInspection {
                        MediaInspectionSummary(inspection: mediaInspection)
                        if let player { AudioPreview(player: player) }
                    } else {
                        OriginalPreview(url: previewURL).frame(minHeight: 220)
                    }
                } else {
                    Button("Review Original", systemImage: "play.rectangle") { startReview() }.buttonStyle(.bordered)
                    Text("Recollect verifies the stored file before opening its native preview.")
                        .font(.caption).foregroundStyle(BrandPalette.secondaryText)
                    if isMedia && recording.byteCount > MediaReviewSnapshot.maximumBytes {
                        LargeAudioReviewNotice()
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .background(BrandPalette.canvas).tint(BrandPalette.information)
        .id(recording.id)
        .onChange(of: recording.id) { _, _ in
            clearPreview()
            matchesExpanded = false
        }
        .onDisappear { clearPreview() }
    }

    @MainActor
    private func startReview() {
        guard !checking else { return }
        reviewTask?.cancel()
        let generation = UUID()
        reviewGeneration = generation
        checking = true
        verificationError = nil
        reviewTask = Task { await review(generation: generation) }
    }

    @MainActor
    private func review(generation: UUID) async {
        let requestedID = recording.id
        defer { if reviewGeneration == generation { checking = false } }
        do {
            if isMedia && recording.byteCount > FileBackedReviewSnapshot.maximumBytes {
                throw MediaReviewError.fileBackedTooLarge
            }
            let url = try await model.verifiedOriginal(for: recording)
            guard !Task.isCancelled, reviewGeneration == generation, requestedID == model.selectedID else { return }
            if isMedia {
                let expectedSize = recording.byteCount
                let expectedHash = recording.sha256
                // Review copying is lower priority than capture; this is not a measured guarantee.
                let task = Task.detached(priority: .utility) {
                    try PreparedAudioReview.prepare(url: url, expectedSize: expectedSize, expectedSHA256: expectedHash)
                }
                let prepared = try await withTaskCancellationHandler {
                    try await task.value
                } onCancel: {
                    task.cancel()
                }
                guard !Task.isCancelled, reviewGeneration == generation, requestedID == model.selectedID else { return }
                switch prepared {
                case .memory(let bytes):
                    let (inspection, audioPlayer) = MediaInspector.inspect(bytes)
                    mediaInspection = inspection
                    player = audioPlayer
                    if audioPlayer != nil { reviewBytes = bytes }
                case .file(let snapshot):
                    let (inspection, audioPlayer) = MediaInspector.inspectQualified(snapshot)
                    mediaInspection = inspection
                    player = audioPlayer
                    if audioPlayer != nil { fileSnapshot = snapshot }
                case .unqualified:
                    mediaInspection = .unqualifiedContainer
                }
            }
            previewURL = url
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, reviewGeneration == generation, requestedID == model.selectedID else { return }
            verificationError = error.localizedDescription
        }
    }

    private func clearPreview() {
        reviewGeneration = UUID()
        checking = false
        reviewTask?.cancel()
        reviewTask = nil
        player?.stop()
        player = nil
        reviewBytes = nil
        fileSnapshot = nil
        mediaInspection = nil
        previewURL = nil
        verificationError = nil
    }
}

struct LargeAudioReviewNotice: View {
    var body: some View {
        Text("Large audio review uses private temporary disk space.")
            .font(.caption).foregroundStyle(BrandPalette.secondaryText)
    }
}

struct MediaInspectionSummary: View {
    let inspection: MediaInspection

    var body: some View {
        switch inspection {
        case let .playable(audio, video, duration):
            VStack(alignment: .leading, spacing: 4) {
                Text("Media tracks: \(audio) audio, \(video) video")
                if let duration {
                    Text("Duration: \(duration, specifier: "%.1f") seconds")
                } else {
                    Text("Duration unavailable")
                }
                Text("Track availability does not verify that the full file decodes or that all speakers are present.")
                    .font(.caption).foregroundStyle(BrandPalette.secondaryText)
            }.font(.callout)
        case .protected:
            BrandNotice(text: "macOS reports protected media. Playback is unavailable here; the original remains in your library.")
        case .unplayable:
            BrandNotice(text: "macOS cannot play this media or found no audio or video tracks. The original remains in your library.")
        case .unavailable:
            BrandNotice(text: "macOS could not inspect this media. Its format or condition is unknown; the original remains in your library.")
        case .unqualifiedContainer:
            BrandNotice(text: "For now, media review supports uncompressed WAV, simple PCM CAF, and some MP3 and M4A files. This original remains in your library.")
        }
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

struct AudioPreview: View {
    let player: AVAudioPlayer
    @State private var position = 0.0
    @State private var playing = false
    @State private var playbackError = false
    private let timer = Timer.publish(every: 0.25, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button(playing ? "Pause" : "Play", systemImage: playing ? "pause.fill" : "play.fill") {
                    if player.isPlaying {
                        player.pause()
                    } else {
                        playbackError = !player.play()
                    }
                    playing = player.isPlaying
                }.buttonStyle(.bordered)
                Text("\(Int(position)) / \(Int(player.duration)) seconds").monospacedDigit()
            }
            Slider(value: Binding(get: { position }, set: { value in
                position = value
                player.currentTime = value
            }), in: 0...max(player.duration, 0.001))
            .accessibilityLabel("Playback position")
            if playbackError { BrandNotice(text: "Audio could not start. Check your output device and try again.", kind: .warning) }
        }
        .onReceive(timer) { _ in
            position = min(max(player.currentTime, 0), max(player.duration, 0.001))
            playing = player.isPlaying
        }
        .onDisappear { player.stop() }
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
