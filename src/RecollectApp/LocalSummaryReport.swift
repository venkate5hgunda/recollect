import Foundation
import RecollectCore

/// A user-requested portable copy of a point-in-time, unreviewed model draft.
struct LocalSummaryReport: Encodable, Sendable {
    struct Entry: Encodable {
        struct Evidence: Encodable {
            let chunkJobID: UUID
            let chunkGeneration: Int64
            let checkpointRevision: Int64
            let startSeconds: Double
            let endSeconds: Double
            let quote: String
        }

        let kind: LocalTranscriptSummary.Kind
        let claim: String
        let owner: String?
        let dueDate: String?
        let evidence: Evidence

        enum CodingKeys: String, CodingKey { case kind, claim, owner, dueDate, evidence }

        func encode(to encoder: Encoder) throws {
            var box = encoder.container(keyedBy: CodingKeys.self)
            try box.encode(kind, forKey: .kind)
            try box.encode(claim, forKey: .claim)
            try box.encode(owner, forKey: .owner)
            try box.encode(dueDate, forKey: .dueDate)
            try box.encode(evidence, forKey: .evidence)
        }
    }

    let schemaVersion = 1
    let reviewStatus = "unreviewed"
    let model = "Apple on-device system language model"
    let modelVersion = "unreported"
    let promptVersion = "local-transcript-summary-v1"
    let id: UUID
    let generatedAt: Date
    let source: JobInput
    let template: LocalTranscriptSummary.Template
    let locale: String
    let capturedAudioRole: SpeechJobContext.AudioRole?
    let findings: [Entry]

    init(id: UUID, generatedAt: Date, template: LocalTranscriptSummary.Template,
         transcript: LocalSpeechDisplay, capturedAudioRole: SpeechJobContext.AudioRole?,
         findings: [LocalTranscriptSummary.Finding]) throws {
        guard let source = transcript.source, transcript.missingChunkCount == 0,
              let first = transcript.segments.first?.artifact,
              (1...5).contains(findings.count) else { throw LocalTranscriptSummary.Failure.invalidEvidence }
        self.id = id
        self.generatedAt = generatedAt
        self.source = source
        self.template = template
        locale = first.transcript.localeIdentifier
        self.capturedAudioRole = capturedAudioRole
        self.findings = try findings.map { finding in
            guard (1...transcript.segments.count).contains(finding.passageNumber) else {
                throw LocalTranscriptSummary.Failure.invalidEvidence
            }
            let segment = transcript.segments[finding.passageNumber - 1]
            guard let artifact = segment.artifact, artifact.identity.inputs == [source],
                  artifact.transcript.localeIdentifier == first.transcript.localeIdentifier,
                  segment.startSeconds == finding.startSeconds,
                  segment.text.range(of: finding.quote, options: .literal) != nil else {
                throw LocalTranscriptSummary.Failure.invalidEvidence
            }
            return Entry(kind: finding.kind, claim: finding.claim, owner: finding.owner, dueDate: finding.dueDate,
                         evidence: .init(chunkJobID: segment.id, chunkGeneration: artifact.generation,
                                         checkpointRevision: artifact.checkpointRevision, startSeconds: segment.startSeconds,
                                         endSeconds: segment.endSeconds, quote: finding.quote))
        }
    }

    @MainActor
    func export(to destination: URL, library: RecordingLibrary, store: JobStore,
                transcript: LocalSpeechDisplay, isCurrent: () -> Bool) async throws -> (url: URL, reused: Bool)? {
        let chunks = transcript.segments.compactMap(\.artifact)
        let approvals = transcript.segments.compactMap(\.approval)
        guard isCurrent(), transcript.source == source, transcript.missingChunkCount == 0,
              !chunks.isEmpty, chunks.count == transcript.segments.count, approvals.count == chunks.count else { return nil }
        _ = try await library.verifiedOriginalURL(for: source.assetID, expectedSHA256: source.sha256)
        let bytes = try encoded()
        guard try await store.savedSpeechApprovalsCurrent(approvals, chunks: chunks), isCurrent() else { return nil }
        try Task.checkCancellation()
        return try await library.exportLocalSummary(for: source, revision: id, json: bytes, to: destination)
    }

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(self)
    }
}
