import Foundation

/// Runs one local speech request at a time for an authorized temporary span. This path does
/// not publish a transcript or grant admission. It returns text only to the caller that
/// will classify the span while the buffer still permits access.
struct AmbientProvisionalSpeech: Sendable {
    private let buffer: AmbientAudioBuffer
    private let recognize: @Sendable (MonoPCM16, String) async throws -> LocalSpeechTranscript

    init(buffer: AmbientAudioBuffer, recognize: @escaping @Sendable (MonoPCM16, String) async throws -> LocalSpeechTranscript =
        { try await AppleOnDeviceSpeech.recognize($0, localeIdentifier: $1) }) {
        self.buffer = buffer
        self.recognize = recognize
    }

    func transcriptForClassification(_ span: UUID, localeIdentifier: String,
                                     authorizedBy grant: AmbientAudioBuffer.Grant) async throws -> LocalSpeechTranscript? {
        try await buffer.withClassificationAudio(span, authorizedBy: grant) { bytes in
            let pcm = try MonoPCM16(data: bytes)
            try Task.checkCancellation()
            return try await recognize(pcm, localeIdentifier)
        }
    }
}
