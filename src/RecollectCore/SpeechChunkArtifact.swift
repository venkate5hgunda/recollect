import CryptoKit
import Foundation

public enum SpeechChunkArtifactError: Error, Equatable, Sendable {
    case invalid
    case tooLarge
}

/// A versioned, unreviewed output for one job and one source-frame range. Job identity
/// retains source digests and caller-supplied runtime, model, scope and policy references;
/// those references and the recognition text are not independently authenticated.
public struct SpeechChunkArtifact: Codable, Equatable, Sendable {
    public static let stage = "transcribe"
    public static let provider = "apple-speech-on-device"
    public static let schemaID = "recollect-speech-chunk"
    public static let schemaVersion = "1"
    public let version: Int
    public let jobID: UUID
    public let generation: Int64
    public let checkpointRevision: Int64
    public let identity: JobIdentity
    public let sampleRate: Int
    public let startFrame: Int64
    public let frameCount: Int64
    public let transcript: LocalSpeechTranscript

    /// The digest binds the explicitly selected locale and fixed request semantics. It is not
    /// a credential, a policy grant or evidence of an installed model version.
    public static func configurationSHA256(localeIdentifier: String) throws -> String {
        guard !localeIdentifier.isEmpty, localeIdentifier.utf8.count <= 64,
              localeIdentifier.utf8.allSatisfy({ (33...126).contains($0) }) else { throw SpeechChunkArtifactError.invalid }
        let bytes = Data(("recollect-apple-speech-config-v1\u{0}" + localeIdentifier).utf8)
        return SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }

    static func validateApprovalIdentity(_ identity: JobIdentity, localeIdentifier: String) throws {
        guard identity.inputs.count == 1, identity.stage == stage, identity.providerID == provider,
              identity.accountReference == "local", identity.tenantReference == "local",
              identity.outputSchemaID == schemaID, identity.outputSchemaVersion == schemaVersion,
              identity.configurationSHA256 == (try configurationSHA256(localeIdentifier: localeIdentifier)),
              let reference = identity.chunk else { throw SpeechChunkArtifactError.invalid }
        let parts = reference.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 5, parts[0] == "pcm16", parts[1] == "v1",
              let rate = Int(parts[2]), let start = Int64(parts[3]), let frames = Int64(parts[4]),
              (8_000...96_000).contains(rate), start >= 0, frames > 0,
              frames <= Int64(rate) * Int64(AppleOnDeviceSpeech.maximumSeconds), start <= Int64.max - frames,
              reference == "pcm16-v1-\(rate)-\(start)-\(frames)" else { throw SpeechChunkArtifactError.invalid }
        do { _ = try identity.fingerprint() }
        catch { throw SpeechChunkArtifactError.invalid }
    }

    static func make(lease: JobLease, expectedRevision: Int64, identity: JobIdentity,
                     recognition: SpeechChunkRecognition) throws -> SpeechChunkArtifact {
        guard identity.inputs.count == 1, recognition.sourceInput == identity.inputs.first else {
            throw SpeechChunkArtifactError.invalid
        }
        let artifact = SpeechChunkArtifact(version: 1, jobID: lease.jobID, generation: lease.generation, checkpointRevision: expectedRevision,
                                           identity: identity, sampleRate: recognition.sampleRate,
                                           startFrame: recognition.startFrame, frameCount: recognition.frameCount,
                                           transcript: recognition.transcript)
        try artifact.validate()
        return artifact
    }

    func validate() throws {
        try Self.validateApprovalIdentity(identity, localeIdentifier: transcript.localeIdentifier)
        guard version == 1, generation > 0, checkpointRevision >= 0, identity.inputs.count == 1,
              identity.stage == Self.stage, identity.providerID == Self.provider,
              identity.outputSchemaID == Self.schemaID, identity.outputSchemaVersion == Self.schemaVersion,
              (8_000...96_000).contains(sampleRate), startFrame >= 0, frameCount > 0,
              frameCount <= Int64(sampleRate) * Int64(AppleOnDeviceSpeech.maximumSeconds),
              startFrame <= Int64.max - frameCount,
              identity.chunk == "pcm16-v1-\(sampleRate)-\(startFrame)-\(frameCount)",
              identity.configurationSHA256 == (try Self.configurationSHA256(localeIdentifier: transcript.localeIdentifier)) else {
            throw SpeechChunkArtifactError.invalid
        }
        do {
            _ = try identity.fingerprint()
            _ = try AppleOnDeviceSpeech.validate(localeIdentifier: transcript.localeIdentifier, text: transcript.text,
                                                  words: transcript.words, duration: Double(frameCount) / Double(sampleRate))
        } catch { throw SpeechChunkArtifactError.invalid }
    }

    func encoded() throws -> Data {
        try validate()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let bytes = try encoder.encode(self)
        guard bytes.count <= 1_048_576 else { throw SpeechChunkArtifactError.tooLarge }
        return bytes
    }
}
