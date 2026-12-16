import Foundation

/// A checksum verification result for a user-selected package. It omits note text,
/// original filenames and other source metadata.
public struct VerifiedSourcePackage: Encodable, Sendable {
    public let recordingID: UUID
    public let manifestSchemaVersion: Int
    public let manifestSHA256: String
    public let originalSHA256: String
    public let originalByteCount: Int64
    public let includesSavedNotes: Bool
}
