import Foundation

public struct Recording: Codable, Equatable, Sendable, Identifiable {
    public let id: UUID
    public let title: String
    public let importedAt: Date
    public let originalFilename: String
    public let storedFilename: String
    public let byteCount: Int64
    public let sha256: String
    public let contentType: String?
    public let capture: MicrophoneCaptureOrigin?
    /// Present when this record was restored from a source package. Package-supplied
    /// provenance is not authenticated by its checksums.
    public let packageRestore: PackageRestoreOrigin?
    public let screenVideo: ScreenVideoOrigin?
    public internal(set) var organization: RecordingOrganization?

    init(id: UUID, title: String, importedAt: Date, originalFilename: String, storedFilename: String,
         byteCount: Int64, sha256: String, contentType: String?, capture: MicrophoneCaptureOrigin?,
         packageRestore: PackageRestoreOrigin?, screenVideo: ScreenVideoOrigin? = nil,
         organization: RecordingOrganization? = nil) {
        self.id = id
        self.title = title
        self.importedAt = importedAt
        self.originalFilename = originalFilename
        self.storedFilename = storedFilename
        self.byteCount = byteCount
        self.sha256 = sha256
        self.contentType = contentType
        self.capture = capture
        self.packageRestore = packageRestore
        self.screenVideo = screenVideo
        self.organization = organization
    }
}

public struct PackageRestoreOrigin: Codable, Equatable, Sendable {
    public let restoredAt: Date
    public let sourceManifestSHA256: String

    var isValid: Bool {
        restoredAt.timeIntervalSince1970.isFinite && sourceManifestSHA256.utf8.count == 64 &&
        sourceManifestSHA256.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
}

/// One immutable source segment. Offset measures draft preparation on the session's
/// monotonic timeline, not the first audio frame; synchronization remains unqualified.
public struct MicrophoneCaptureOrigin: Codable, Equatable, Sendable {
    public let sessionID: UUID
    public let segmentIndex: Int
    public let startedAt: Date
    public let offsetSeconds: Double
    public let durationSeconds: Double
    public let inputDeviceUID: String
    public let recovered: Bool
    public let authorization: MicrophoneCaptureAuthorization

    var isValid: Bool {
        segmentIndex >= 0 && segmentIndex < Int.max && startedAt.timeIntervalSince1970.isFinite &&
        offsetSeconds.isFinite && offsetSeconds >= 0 && durationSeconds.isFinite &&
        durationSeconds > 0 && durationSeconds <= 10 && !inputDeviceUID.isEmpty && authorization.isValid
    }
}

/// Records the user's explicit start/resume confirmation for this adapter's disclosed source
/// and storage settings. This is not proof of other participants' permission or a policy grant.
public struct MicrophoneCaptureAuthorization: Codable, Equatable, Sendable {
    public let id: UUID
    public let userConfirmedAt: Date
    public let settingsRevision: String
    public let noticeRevision: Int

    public init(userConfirmedAt: Date) {
        id = UUID()
        self.userConfirmedAt = Date(timeIntervalSince1970: floor(userConfirmedAt.timeIntervalSince1970))
        settingsRevision = "manual-microphone-local-segments-v1"
        noticeRevision = 1
    }

    var isValid: Bool {
        userConfirmedAt.timeIntervalSince1970.isFinite &&
        settingsRevision == "manual-microphone-local-segments-v1" && noticeRevision == 1
    }
}

public struct MicrophoneSegmentDraft: Codable, Sendable {
    public let schemaVersion: Int
    public let id: UUID
    public let sessionID: UUID
    public let segmentIndex: Int
    public let startedAt: Date
    public let offsetSeconds: Double
    public let inputDeviceUID: String
    public let authorization: MicrophoneCaptureAuthorization
}

/// The kind selected in the system picker. The library records no window title.
public enum ScreenVideoSource: String, Codable, Sendable {
    case window
    case display
    case application
}

public enum ScreenVideoAudioSource: String, Codable, Sendable {
    case system
    case application
    case systemAndMicrophone
    case applicationAndMicrophone

    public var isolatedOutputRole: ScreenVideoOrigin.IsolatedAudioTrack.Role? {
        switch self {
        case .systemAndMicrophone: .system
        case .applicationAndMicrophone: .application
        case .system, .application: nil
        }
    }

    var draftVersion: Int {
        switch self {
        case .system: 2
        case .application: 3
        case .systemAndMicrophone: 4
        case .applicationAndMicrophone: 5
        }
    }
}

public struct ScreenVideoSegmentDraft: Codable, Equatable, Sendable {
    let version: Int
    public let id: UUID
    public let sessionID: UUID
    public let segmentIndex: Int
    public let source: ScreenVideoSource
    public let preparedAt: Date
    public let offsetSeconds: Double
    public let audioSource: ScreenVideoAudioSource?
    public let applicationBundleIdentifier: String?
    public let microphoneDeviceUID: String?
    /// Older drafts omit this field and always include video.
    private let audioOnly: Bool?
    public var includesVideo: Bool { audioOnly != true }
    /// The local Record Clip action. Earlier drafts may omit this timestamp.
    public let userConfirmedAt: Date?

    init(version: Int, id: UUID, sessionID: UUID, segmentIndex: Int, source: ScreenVideoSource,
         preparedAt: Date, offsetSeconds: Double, audioSource: ScreenVideoAudioSource?, userConfirmedAt: Date?,
         applicationBundleIdentifier: String? = nil, microphoneDeviceUID: String? = nil, audioOnly: Bool = false) {
        self.version = version
        self.id = id
        self.sessionID = sessionID
        self.segmentIndex = segmentIndex
        self.source = source
        self.preparedAt = preparedAt
        self.offsetSeconds = offsetSeconds
        self.audioSource = audioSource
        self.userConfirmedAt = userConfirmedAt
        self.applicationBundleIdentifier = applicationBundleIdentifier
        self.microphoneDeviceUID = microphoneDeviceUID
        self.audioOnly = audioOnly ? true : nil
    }

    var isValid: Bool {
        let expectedVersion = includesVideo ? audioSource?.draftVersion ?? 1 : 6
        guard version == expectedVersion, (0..<Int.max).contains(segmentIndex),
              includesVideo || audioSource?.isolatedOutputRole != nil,
              preparedAt.timeIntervalSince1970.isFinite, offsetSeconds.isFinite, offsetSeconds >= 0,
              audioSource?.isolatedOutputRole != nil || microphoneDeviceUID == nil,
              userConfirmedAt?.timeIntervalSince1970.isFinite ?? true else { return false }
        switch (source, audioSource) {
        case (.window, nil), (.display, nil): return applicationBundleIdentifier == nil
        case (.display, .system): return userConfirmedAt != nil && applicationBundleIdentifier == nil
        case (.application, .application), (.application, .applicationAndMicrophone):
            guard userConfirmedAt != nil, let identifier = applicationBundleIdentifier,
                  (1...255).contains(identifier.utf8.count),
                  audioSource == .application || hasValidMicrophoneUID else { return false }
            return identifier.utf8.allSatisfy {
                (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [45, 46, 95].contains($0)
            }
        case (.display, .systemAndMicrophone):
            return userConfirmedAt != nil && applicationBundleIdentifier == nil && hasValidMicrophoneUID
        default: return false
        }
    }
    private var hasValidMicrophoneUID: Bool {
        microphoneDeviceUID.map { (1...1_024).contains($0.utf8.count) } ?? false
    }
}

/// Preparation timing identifies a saved segment within a capture session. It does not
/// describe first-frame timing or synchronization with any audio.
public struct ScreenVideoOrigin: Codable, Equatable, Sendable {
    private static let maximumDuration = 10.0

    /// A track's presentation range on the movie timeline.
    public struct TrackRange: Codable, Equatable, Sendable {
        public let startSeconds: Double
        public let durationSeconds: Double

        var isValid: Bool {
            startSeconds.isFinite && startSeconds >= 0 && durationSeconds.isFinite && durationSeconds > 0 &&
                startSeconds + durationSeconds <= ScreenVideoOrigin.maximumDuration
        }
    }

    /// Bounds of the samples seen by a capture observer on the session's host clock.
    public struct ObservedFrames: Codable, Equatable, Sendable {
        public let firstOffsetSeconds: Double
        public let lastOffsetSeconds: Double

        public init?(firstOffsetSeconds: Double, lastOffsetSeconds: Double) {
            self.firstOffsetSeconds = firstOffsetSeconds
            self.lastOffsetSeconds = lastOffsetSeconds
            guard isValid else { return nil }
        }

        var isValid: Bool {
            firstOffsetSeconds.isFinite && firstOffsetSeconds >= 0 && lastOffsetSeconds.isFinite &&
                lastOffsetSeconds >= firstOffsetSeconds && lastOffsetSeconds - firstOffsetSeconds <= ScreenVideoOrigin.maximumDuration
        }
    }

    public struct IsolatedAudioTrack: Codable, Equatable, Sendable {
        /// Writer-assigned track titles identify the separately recorded sources.
        public enum Role: String, Codable, Hashable, Sendable {
            case system = "Recollect System Audio"
            case application = "Recollect Application Audio"
            case microphone = "Recollect Microphone"
        }

        public let role: Role
        public let trackID: Int32
        public let range: TrackRange
    }

    public let segment: ScreenVideoSegmentDraft
    public let durationSeconds: Double
    public let recovered: Bool
    public let trackRange: TrackRange?
    public let audioTrackRange: TrackRange?
    public internal(set) var observedFrames: ObservedFrames? = nil
    public internal(set) var observedAudio: ObservedFrames? = nil
    public internal(set) var observedMicrophone: ObservedFrames? = nil
    public internal(set) var isolatedAudioTracks: [IsolatedAudioTrack]? = nil

    public var hasSingleAudioTrack: Bool { audioTrackRange != nil && isolatedAudioTracks == nil }

    var isValid: Bool {
        guard hasValidIsolatedTracks, segment.includesVideo || (trackRange == nil && observedFrames == nil) else { return false }
        return segment.isValid && durationSeconds.isFinite && durationSeconds > 0 && durationSeconds <= Self.maximumDuration &&
            (trackRange?.isValid ?? true) &&
            (observedFrames.map { $0.isValid && $0.firstOffsetSeconds >= segment.offsetSeconds } ?? true) &&
            (observedAudio.map { $0.isValid && segment.audioSource != nil && $0.firstOffsetSeconds >= segment.offsetSeconds } ?? true) &&
            (observedMicrophone.map { $0.isValid && segment.audioSource?.isolatedOutputRole != nil &&
                $0.firstOffsetSeconds >= segment.offsetSeconds } ?? true) &&
            (segment.audioSource == nil ? audioTrackRange == nil : audioTrackRange?.isValid == true)
    }

    private var hasValidIsolatedTracks: Bool {
        guard let isolatedOutputRole = segment.audioSource?.isolatedOutputRole else { return isolatedAudioTracks == nil }
        guard let tracks = isolatedAudioTracks, tracks.count == 2,
              tracks.allSatisfy({ $0.trackID > 0 && $0.range.isValid }),
              tracks[0].trackID != tracks[1].trackID,
              let output = tracks.first(where: { $0.role == isolatedOutputRole }),
              tracks.contains(where: { $0.role == .microphone }) else { return false }
        return output.range == audioTrackRange
    }
}

public struct LibrarySnapshot: Sendable {
    public let recordings: [Recording]
    public let issues: [LibraryIssue]
    public let pendingCaptures: [UUID]
    public let pendingScreenVideos: [UUID]
    public let deletedSourceIDs: Set<UUID>
    public let pendingSourceDeletions: [JobInput]
}

/// A folder import can succeed for some files while reporting others that could not be copied.
public struct FolderImportResult: Sendable {
    public internal(set) var recordings: [Recording] = []
    public internal(set) var issues: [String] = []
}

public struct LibraryIssue: Sendable, Identifiable {
    public static let pendingSourceDeletionMessage = "Local source deletion is pending. Its recording identity remains reserved."
    public let id: String
    public let message: String
}

public enum RecordingLibraryError: Error, LocalizedError, Equatable, Sendable {
    case invalidSource
    case librarySource
    case sourceUnavailable
    case sourceChanged
    case libraryUnavailable
    case importFailed
    case commitDurabilityUncertain(UUID)
    case invalidManifest
    case unsupportedManifestVersion(Int)
    case recordingNotFound
    case originalUnavailable
    case integrityCheckFailed
    case invalidSnapshotLimit
    case snapshotTooLarge
    case fileSnapshotTooLarge
    case snapshotStorageUnavailable
    case snapshotBusy
    case invalidSnapshotRange
    case catalogUnavailable
    case captureInUse
    case exportDestinationUnavailable
    case archiveFolderChanged
    case archiveFolderNotLocal
    case exportDestinationInsideLibrary
    case exportConflict
    case exportFailed
    case exportDurabilityUncertain(URL)
    case invalidSourcePackage
    case sourcePackageConflict
    case sourceDeletionBlocked
    case sourceDeletionStateUnavailable
    case sourceDeletionNeedsReview
    case sourceDeletionPendingCapture

    public var errorDescription: String? {
        switch self {
        case .invalidSource: "Choose a regular file. Folders, symbolic links, and special files cannot be imported."
        case .librarySource: "The Recollect library and its contents cannot be imported into themselves."
        case .sourceUnavailable: "The selected file could not be read. Check its availability and permissions."
        case .sourceChanged: "The selected file changed during import. Wait for it to finish saving and try again."
        case .libraryUnavailable: "The recording library could not be opened. Check its availability and permissions."
        case .importFailed: "The recording could not be saved. Check available storage and library permissions."
        case .commitDurabilityUncertain: "The recording was imported, but its save could not be fully confirmed. Reload the library before trying to import it again."
        case .invalidManifest: "A recording has invalid metadata and could not be loaded. Its files have been preserved."
        case .unsupportedManifestVersion: "A recording uses an unsupported metadata version. Its files have been preserved."
        case .recordingNotFound: "This recording is no longer in the library. Reload the library and try again."
        case .originalUnavailable: "The original file is missing or unreadable. Its recording metadata has been preserved."
        case .integrityCheckFailed: "The original file does not match its saved checksum or size. It cannot be opened as a verified original."
        case .invalidSnapshotLimit: "The requested input snapshot limit is invalid."
        case .snapshotTooLarge: "The original exceeds the current in-memory input limit. Its source remains in the library."
        case .fileSnapshotTooLarge: "The original exceeds the current file-backed input limit. Its source remains in the library."
        case .snapshotStorageUnavailable: "Private temporary storage is unavailable or insufficient for the input snapshot."
        case .snapshotBusy: "Another file-backed input snapshot is in use. Try again when it is released."
        case .invalidSnapshotRange: "The requested input range is invalid or too large."
        case .catalogUnavailable: "The recording catalog could not be updated. Original files and manifests have been preserved."
        case .captureInUse: "This capture segment is still owned by a recorder or recovery operation. Stop that operation before recovering it."
        case .exportDestinationUnavailable: "The export folder is unavailable or does not have suitable private write permissions."
        case .archiveFolderChanged: "The archive folder was replaced or its volume changed. Reconnect it in Settings."
        case .archiveFolderNotLocal: "Choose a folder on a local volume for this archive destination."
        case .exportDestinationInsideLibrary: "Choose a folder outside the Recollect library for the export."
        case .exportConflict: "An export with this name already exists. No existing item was changed."
        case .exportFailed: "The file or package could not be exported. Check the destination and available storage."
        case .exportDurabilityUncertain(let url): "An export may have been created at \(url.path), but its location or save could not be fully confirmed. Check the destination before exporting again."
        case .invalidSourcePackage: "The source package is incomplete, unsupported, or does not match its checksums. No recording was imported."
        case .sourceDeletionPendingCapture: "A pending capture with this recording identity needs reconciliation before local deletion can finish."
        case .sourceDeletionNeedsReview: "Shared, incomplete or mismatched processing records prevent local deletion. Review related local processing data before trying again."
        case .sourceDeletionStateUnavailable: "The library cannot verify recording deletion status. Check the local job store and refresh the library."
        case .sourceDeletionBlocked: "Local source deletion could not be safely completed. Retry after checking the library and active operations."
        case .sourcePackageConflict: "A saved recording or pending capture already uses this package's identity. Neither was replaced."
        }
    }
}

/// A locally authored note revision. A nil revision means no note has been saved yet.
public struct RecordingNote: Codable, Equatable, Sendable {
    public static let maximumTextBytes = 65_536
    public let recordingID: UUID
    public let revision: UUID
    public let text: String
}

public struct SavedNoteExport: Sendable {
    public let url: URL
    public let reused: Bool
}

public struct SavedNoteMatches: Sendable {
    public static let maximumQueryBytes = 1_024
    public static let maximumCandidates = 500

    public let recordingIDs: Set<UUID>
    public let unreadableCount: Int
    public let limited: Bool
}

public enum RecordingNotesError: Error, LocalizedError, Equatable, Sendable {
    case unavailable, invalidNote, tooLarge, searchTooLong, conflict, busy, saveUncertain, exportRevisionChanged

    public var errorDescription: String? {
        switch self {
        case .unavailable: "The note could not be opened or saved. Existing files were preserved."
        case .invalidNote: "The saved note is invalid or uses an unsupported version. It was preserved."
        case .searchTooLong: "Enter a shorter saved-notes search."
        case .tooLarge: "The note exceeds the 64 KiB text limit."
        case .conflict: "The note changed elsewhere. Your edit was not saved; copy it before reloading."
        case .busy: "Another note operation is in progress. Try again."
        case .exportRevisionChanged: "The saved note changed. Reload it before exporting."
        case .saveUncertain: "The note may have been saved, but its location or durability could not be confirmed. Reload before saving again."
        }
    }
}
