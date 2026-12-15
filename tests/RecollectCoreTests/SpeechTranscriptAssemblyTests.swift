import Foundation
import Testing
@testable import RecollectCore

struct SpeechTranscriptAssemblyTests {
    @Test func ordersChunksAndPreservesSourceOffsets() throws {
        let a = try artifact(start: 0, frames: 8_000, text: "first")
        let b = try artifact(start: 8_000, frames: 4_000, text: "second")
        let assembly = try SpeechTranscriptAssembly(chunks: [b, a], frameCount: 12_000)
        #expect(assembly.chunks.map(\.jobID) == [a.jobID, b.jobID])
        #expect(assembly.chunks.map(\.transcript.text) == ["first", "second"])
        #expect(assembly.sourceStartSeconds(forChunkAt: 1) == 1)
        #expect(assembly.sourceStartSeconds(forChunkAt: -1) == nil)
        #expect(assembly.sourceStartSeconds(forChunkAt: 2) == nil)
    }

    @Test func rejectsMissingOverlappingDuplicateAndOutOfRangeChunks() throws {
        let a = try artifact(start: 0, frames: 8_000)
        let gap = try artifact(start: 8_001, frames: 3_999)
        let overlap = try artifact(start: 7_999, frames: 4_001)
        let b = try artifact(start: 8_000, frames: 4_000)
        let duplicateID = try artifact(start: 8_000, frames: 4_000, jobID: a.jobID)
        for chunks in [[a], [a, gap], [a, overlap], [a, duplicateID], [a, a], [a, b]] {
            let extent: Int64 = chunks.count == 2 && chunks.last?.jobID == b.jobID ? 11_999 : 12_000
            #expect(throws: SpeechTranscriptAssemblyError.invalidCoverage) {
                try SpeechTranscriptAssembly(chunks: chunks, frameCount: extent)
            }
        }
        #expect(throws: SpeechTranscriptAssemblyError.invalidCoverage) {
            try SpeechTranscriptAssembly(chunks: [], frameCount: 12_000)
        }
    }

    @Test func rejectsMixedSourceAndPolicyIdentityAndInvalidArtifacts() throws {
        let a = try artifact(start: 0, frames: 8_000)
        let otherSource = try artifact(start: 8_000, frames: 4_000, assetID: UUID())
        let otherPolicy = try artifact(start: 8_000, frames: 4_000, policy: "policy2")
        for other in [otherSource, otherPolicy] {
            #expect(throws: SpeechTranscriptAssemblyError.inconsistentIdentity) {
                try SpeechTranscriptAssembly(chunks: [a, other], frameCount: 12_000)
            }
        }
        let invalid = try artifact(start: 8_000, frames: 4_000, generation: 0)
        #expect(throws: SpeechChunkArtifactError.invalid) {
            try SpeechTranscriptAssembly(chunks: [a, invalid], frameCount: 12_000)
        }
    }

    private func artifact(start: Int64, frames: Int64, text: String = "word", jobID: UUID = UUID(),
                          assetID: UUID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!,
                          policy: String = "policy1", generation: Int64 = 1) throws -> SpeechChunkArtifact {
        let identity = JobIdentity(inputs: [JobInput(assetID: assetID, sha256: String(repeating: "0", count: 64))],
            stage: SpeechChunkArtifact.stage, chunk: "pcm16-v1-8000-\(start)-\(frames)", scopeID: "scope",
            settingsRevision: "settings1", policyRevision: policy, authorizationRevision: "auth1",
            providerID: SpeechChunkArtifact.provider, accountReference: "local", tenantReference: "local",
            pipelineVersion: "one", configurationSHA256: try SpeechChunkArtifact.configurationSHA256(localeIdentifier: "en-US"),
            runtimeID: "apple-speech", runtimeVersion: "unreported", modelID: "system", modelVersion: "unreported",
            promptID: "none", promptVersion: "none", outputSchemaID: SpeechChunkArtifact.schemaID,
            outputSchemaVersion: SpeechChunkArtifact.schemaVersion)
        let word = LocalSpeechWord(text: text, startSeconds: 0, durationSeconds: 0.1, confidence: 0.5)
        let transcript = LocalSpeechTranscript(localeIdentifier: "en-US", text: text, words: [word])
        return SpeechChunkArtifact(version: 1, jobID: jobID, generation: generation, checkpointRevision: 0,
            identity: identity, sampleRate: 8_000, startFrame: start, frameCount: frames, transcript: transcript)
    }
}
