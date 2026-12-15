import Foundation

/// Runs one local speech request at a time for an authorized temporary span. This path does
/// not publish a transcript or grant admission. It returns text only to the caller that
/// will classify the span, and drops the result if the span expires while recognition runs.
actor AmbientProvisionalSpeech {
    enum Failure: Error, Equatable { case busy }

    private let buffer: AmbientAudioBuffer
    private let recognize: @Sendable (MonoPCM16, String) async throws -> LocalSpeechTranscript
    private var working = false

    init(buffer: AmbientAudioBuffer, recognize: @escaping @Sendable (MonoPCM16, String) async throws -> LocalSpeechTranscript =
        { try await AppleOnDeviceSpeech.recognize($0, localeIdentifier: $1) }) {
        self.buffer = buffer
        self.recognize = recognize
    }

    func transcriptForClassification(_ span: UUID, localeIdentifier: String,
                                     authorizedBy grant: AmbientAudioBuffer.Grant) async throws -> LocalSpeechTranscript? {
        guard !working else { throw Failure.busy }
        working = true
        defer { working = false }
        guard let bytes = try await buffer.audioForClassification(span, authorizedBy: grant) else { return nil }
        let pcm = try MonoPCM16(data: bytes)
        guard try await buffer.canClassify(span, authorizedBy: grant) else { return nil }
        let draft = try await recognize(pcm, localeIdentifier)
        guard try await buffer.canClassify(span, authorizedBy: grant) else { return nil }
        try Task.checkCancellation()
        return draft
    }
}
