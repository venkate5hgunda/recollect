import Foundation

/// One immutable user-authored revision of a single speech chunk. It does not alter the
/// original model output or assert that the correction is accurate.
public struct SpeechCorrection: Equatable, Sendable {
    public let jobID: UUID
    public let revision: Int64
    public let artifactSHA256: String
    public let text: String
    public let createdAt: Date
}

public struct SpeechCorrectionPage: Sendable {
    public let corrections: [SpeechCorrection]
    /// The optimistic revision, including deletion fences even when history is empty.
    public let headRevision: Int64
    /// Monotonic deletion marker, including deletions at the revision limit.
    public let deletionGeneration: Int64
    public let nextRevision: Int64
    public let hasMore: Bool
}

public enum SpeechCorrectionError: Error, LocalizedError, Equatable, Sendable {
    case conflict, tooLarge, revisionLimit, unavailable, saveUncertain, deletionUncertain

    public var errorDescription: String? {
        switch self {
        case .conflict: "Correction history changed elsewhere. Reload before continuing."
        case .tooLarge: "The correction exceeds the 64 KiB text limit."
        case .revisionLimit: "This chunk has reached the correction revision limit."
        case .unavailable: "Correction history is unavailable or invalid. Existing data was preserved."
        case .saveUncertain: "The correction may have been saved. Reload its history before retrying."
        case .deletionUncertain: "Correction history may have been deleted. Reload its approval and history before retrying."
        }
    }
}
