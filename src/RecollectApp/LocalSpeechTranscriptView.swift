import Foundation
import RecollectCore
import SwiftUI

/// Presentation preserves each validated chunk and its relative word times. It is unreviewed;
/// offsets refer only to the selected source, not a synchronized session timeline.
struct LocalSpeechDisplay: Sendable {
    struct Word: Sendable {
        let text: String
        let startSeconds: Double
        let durationSeconds: Double
    }
    struct Segment: Identifiable, Sendable {
        let id: UUID
        let startSeconds: Double
        let endSeconds: Double
        let text: String
        let words: [Word]
        let artifact: SpeechChunkArtifact?
        let approval: ManualSpeechApproval?

        init(id: UUID, startSeconds: Double, endSeconds: Double, text: String, words: [Word],
             artifact: SpeechChunkArtifact? = nil, approval: ManualSpeechApproval? = nil) {
            self.id = id
            self.startSeconds = startSeconds
            self.endSeconds = endSeconds
            self.text = text
            self.words = words
            self.artifact = artifact
            self.approval = approval
        }
    }
    let segments: [Segment]
    /// The verified input that produced these chunks, when constructed from saved output.
    let source: JobInput?
    /// Number of planned ranges not present in this point-in-time presentation.
    let missingChunkCount: Int
    /// Distinguishes separate presentations of the same source during an asynchronous seek.
    let id: UUID

    init(assembly: SpeechTranscriptAssembly, approvals: [ManualSpeechApproval] = []) {
        self.init(chunks: assembly.chunks, source: assembly.chunks.first?.identity.inputs.first,
                  approvals: approvals, missingChunkCount: 0)
    }

    init(partial: PartialSpeechTranscript, approvals: [ManualSpeechApproval]) {
        self.init(chunks: partial.chunks, source: partial.source, approvals: approvals,
                  missingChunkCount: partial.missingChunks)
    }

    private init(chunks: [SpeechChunkArtifact], source: JobInput?, approvals: [ManualSpeechApproval], missingChunkCount: Int) {
        id = UUID()
        self.source = source
        self.missingChunkCount = missingChunkCount
        let approvedIDs = approvals.map(\.jobID)
        let validApprovals = approvals.count == chunks.count && Set(approvedIDs).count == approvals.count &&
            Set(approvedIDs) == Set(chunks.map(\.jobID))
        let byJob = validApprovals ? Dictionary(uniqueKeysWithValues: approvals.map { ($0.jobID, $0) }) : [:]
        segments = chunks.map { chunk in
            let start = Double(chunk.startFrame) / Double(chunk.sampleRate)
            let end = Double(chunk.startFrame + chunk.frameCount) / Double(chunk.sampleRate)
            return Segment(id: chunk.jobID, startSeconds: start, endSeconds: end, text: chunk.transcript.text,
                           words: chunk.transcript.words.map {
                               Word(text: $0.text, startSeconds: start + $0.startSeconds, durationSeconds: $0.durationSeconds)
                           }, artifact: chunk, approval: byJob[chunk.jobID])
        }
    }

    init(segments: [Segment], source: JobInput? = nil) {
        self.segments = segments
        self.source = source
        missingChunkCount = 0
        id = UUID()
    }
}

enum LocalSpeechTime {
    static func label(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0, seconds < Double(Int64.max / 1_000) else { return "—" }
        return label(milliseconds: Int64((seconds * 1_000).rounded(.down)))
    }

    static func label(milliseconds: Int64) -> String {
        let hours = milliseconds / 3_600_000
        let minutes = (milliseconds / 60_000) % 60
        let wholeSeconds = (milliseconds / 1_000) % 60
        let fraction = milliseconds % 1_000
        if hours > 0 { return String(format: "%lld:%02lld:%02lld.%03lld", hours, minutes, wholeSeconds, fraction) }
        return String(format: "%02lld:%02lld.%03lld", minutes, wholeSeconds, fraction)
    }
}

struct LocalSpeechTranscriptView: View {
    let transcript: LocalSpeechDisplay
    var seekDisabled = false
    var onSeek: ((Double) -> Void)? = nil
    var correctionController: RecordingSpeechController? = nil
    var correctionStore: JobStore? = nil
    @State private var findText = ""

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 12) {
            DisclosureGroup("Find in original recognition") {
                let result = TranscriptFind.search(findText, in: transcript.segments)
                VStack(alignment: .leading, spacing: 8) {
                    Text("Searches this source's original recognition by chunk. Corrections and phrases spanning chunks are not searched.")
                        .font(.caption).foregroundStyle(BrandPalette.secondaryText)
                    TextField("Find in original recognition", text: $findText)
                        .textFieldStyle(.roundedBorder)
                    if result.queryTooLong {
                        Text("Search text must be at most 512 UTF-8 bytes.")
                    } else if !findText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        if result.total == 0 {
                            Text("No matching chunks.")
                        } else {
                            Text(result.total > result.matches.count ? "Showing first \(result.matches.count) of \(result.total) matching chunks" : "\(result.total) matching \(result.total == 1 ? "chunk" : "chunks")")
                            ForEach(result.matches) { match in
                                VStack(alignment: .leading, spacing: 2) {
                                    if let onSeek {
                                        Button("Seek to chunk at \(LocalSpeechTime.label(match.startSeconds))") { onSeek(match.startSeconds) }
                                            .buttonStyle(.link).disabled(seekDisabled)
                                    } else {
                                        Text("Chunk starts at \(LocalSpeechTime.label(match.startSeconds))")
                                    }
                                    Text(match.excerpt).textSelection(.enabled)
                                }
                            }
                        }
                    }
                }.font(.caption).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 4)
            }
            ForEach(transcript.segments) { segment in
                VStack(alignment: .leading, spacing: 4) {
                    if let onSeek {
                        Button("Seek to \(LocalSpeechTime.label(segment.startSeconds))") { onSeek(segment.startSeconds) }
                            .buttonStyle(.link).font(.caption.monospacedDigit()).disabled(seekDisabled)
                        Text("Chunk ends at \(LocalSpeechTime.label(segment.endSeconds))")
                            .font(.caption.monospacedDigit()).foregroundStyle(BrandPalette.secondaryText)
                    } else {
                        Text("\(LocalSpeechTime.label(segment.startSeconds)) – \(LocalSpeechTime.label(segment.endSeconds))")
                            .font(.caption.monospacedDigit()).foregroundStyle(BrandPalette.secondaryText)
                    }
                    Text(segment.text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    if let artifact = segment.artifact, segment.approval != nil,
                       let controller = correctionController, let store = correctionStore {
                        if let draft = controller.correctionDraft(for: artifact) {
                            SpeechCorrectionEditor(artifact: artifact, presentationID: transcript.id,
                                                   controller: controller, store: store, draft: draft)
                        } else {
                            Text("Correction editing is unavailable because the reviewed chunk changed. Existing draft text is retained while the app is open.")
                                .font(.caption).foregroundStyle(BrandPalette.secondaryText)
                        }
                    }
                    DisclosureGroup("Word timings") {
                        LazyVStack(alignment: .leading, spacing: 4) {
                            ForEach(segment.words.indices, id: \.self) { index in
                                let word = segment.words[index]
                                HStack(alignment: .firstTextBaseline) {
                                    if let onSeek {
                                        Button("Seek to \(LocalSpeechTime.label(word.startSeconds))") { onSeek(word.startSeconds) }
                                            .buttonStyle(.link).font(.caption.monospacedDigit())
                                            .disabled(seekDisabled || word.startSeconds >= segment.endSeconds)
                                        Text("– \(LocalSpeechTime.label(word.startSeconds + word.durationSeconds))")
                                            .font(.caption.monospacedDigit()).foregroundStyle(BrandPalette.secondaryText)
                                    } else {
                                        Text("\(LocalSpeechTime.label(word.startSeconds)) – \(LocalSpeechTime.label(word.startSeconds + word.durationSeconds))")
                                            .font(.caption.monospacedDigit())
                                            .foregroundStyle(BrandPalette.secondaryText)
                                    }
                                    Text(word.text).textSelection(.enabled)
                                }
                            }
                        }.padding(.top, 4)
                    }.font(.caption)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .onChange(of: transcript.id) { _, _ in findText = "" }
    }
}
