import CryptoKit
import Foundation

/// An ordered input and its immutable import-time digest. Verify the source before processing.
public struct JobInput: Codable, Equatable, Sendable {
    public let assetID: UUID
    public let sha256: String

    public init(assetID: UUID, sha256: String) {
        self.assetID = assetID
        self.sha256 = sha256
    }
}

/// All fields that select the result of this first-stage job contract. Values are non-secret
/// ASCII references; adding a new result-affecting input requires a new identity version.
public struct JobIdentity: Codable, Equatable, Sendable {
    public let inputs: [JobInput]
    public let stage: String
    public let chunk: String?
    public let scopeID: String
    public let settingsRevision: String
    public let policyRevision: String
    public let authorizationRevision: String
    public let providerID: String
    public let accountReference: String
    public let tenantReference: String
    public let pipelineVersion: String
    /// Digest of the caller's canonical, non-secret result-affecting settings.
    public let configurationSHA256: String
    public let runtimeID: String
    public let runtimeVersion: String
    public let modelID: String
    public let modelVersion: String
    public let promptID: String
    public let promptVersion: String
    public let outputSchemaID: String
    public let outputSchemaVersion: String

    public init(inputs: [JobInput], stage: String, chunk: String?, scopeID: String,
                settingsRevision: String, policyRevision: String, authorizationRevision: String,
                providerID: String, accountReference: String, tenantReference: String,
                pipelineVersion: String, configurationSHA256: String,
                runtimeID: String, runtimeVersion: String, modelID: String, modelVersion: String,
                promptID: String, promptVersion: String, outputSchemaID: String, outputSchemaVersion: String) {
        self.inputs = inputs
        self.stage = stage
        self.chunk = chunk
        self.scopeID = scopeID
        self.settingsRevision = settingsRevision
        self.policyRevision = policyRevision
        self.authorizationRevision = authorizationRevision
        self.providerID = providerID
        self.accountReference = accountReference
        self.tenantReference = tenantReference
        self.pipelineVersion = pipelineVersion
        self.configurationSHA256 = configurationSHA256
        self.runtimeID = runtimeID
        self.runtimeVersion = runtimeVersion
        self.modelID = modelID
        self.modelVersion = modelVersion
        self.promptID = promptID
        self.promptVersion = promptVersion
        self.outputSchemaID = outputSchemaID
        self.outputSchemaVersion = outputSchemaVersion
    }

    /// Length-prefix UTF-8 fields in a fixed order so boundaries and nil/empty cannot collide.
    /// The marker is versioned independently of JSON encoders and their output formatting.
    func canonicalBytes(includeChunk: Bool = true) throws -> Data {
        guard (1...64).contains(inputs.count), inputs.allSatisfy({ Self.validDigest($0.sha256) }),
              Self.validDigest(configurationSHA256) else {
            throw JobStoreError.invalidIdentity
        }
        let values = [stage, scopeID, settingsRevision, policyRevision, authorizationRevision, providerID, accountReference,
                      tenantReference, pipelineVersion, configurationSHA256, runtimeID, runtimeVersion, modelID, modelVersion, promptID, promptVersion,
                      outputSchemaID, outputSchemaVersion]
        guard values.allSatisfy(Self.validReference), chunk.map(Self.validReference) ?? true else {
            throw JobStoreError.invalidIdentity
        }
        var data = Data("recollect-job-identity-v1".utf8)
        func append(_ text: String) {
            let bytes = Data(text.utf8)
            var size = UInt32(bytes.count).bigEndian
            withUnsafeBytes(of: &size) { data.append(contentsOf: $0) }
            data.append(bytes)
        }
        append(String(inputs.count))
        for input in inputs {
            append(input.assetID.uuidString.lowercased())
            append(input.sha256)
        }
        append(stage)
        append(!includeChunk || chunk == nil ? "0" : "1")
        if includeChunk, let chunk { append(chunk) }
        for value in values.dropFirst() { append(value) }
        return data
    }

    func fingerprint() throws -> String {
        SHA256.hash(data: try canonicalBytes()).map { String(format: "%02x", $0) }.joined()
    }

    private static func validReference(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 256 && value.utf8.allSatisfy { (33...126).contains($0) }
    }

    private static func validDigest(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
}

public enum JobState: String, Equatable, Sendable {
    case queued
    case running
    case pauseRequested = "pause_requested"
    case paused
    case cancelled
    case waitingForResource = "waiting_for_resource"
    case waitingForNetwork = "waiting_for_network"
    case waitingForModel = "waiting_for_model"
    case failedRetryable = "failed_retryable"
    case failedTerminal = "failed_terminal"
    case completed
}

/// The caller classifies failures; no error messages, content, or credentials are stored.
public enum JobFailureDisposition: Equatable, Sendable {
    case transient
    case terminal
}

/// Non-secret, caller-classified categories. No provider messages or captured content are stored.
public enum JobFailureReason: String, Codable, CaseIterable, Equatable, Sendable {
    case networkUnavailable = "network_unavailable"
    case rateLimited = "rate_limited"
    case authentication
    case unsupportedInput = "unsupported_input"
    case invalidOutput = "invalid_output"
    case storageUnavailable = "storage_unavailable"
}

public enum JobWaitReason: String, Sendable {
    case resource = "waiting_for_resource"
    case network = "waiting_for_network"
    case model = "waiting_for_model"
}

public struct RegisteredJob: Equatable, Sendable, Identifiable {
    public let id: UUID
    public let sequence: Int64
    public let identity: JobIdentity
    public let createdAt: Date
    public let state: JobState
    /// Changes on each claim; use it to reject stale wake signals.
    public let generation: Int64
    /// Successful worker claims, including claims after an expired lease or a retry.
    public var workerClaimCount: Int64 { generation }
    public let leaseExpiresAt: Date?
    public let checkpoint: JobCheckpoint?
    public let checkpointRevision: Int64
    /// Number of recorded failed attempts, not an estimate of work or provider requests.
    public let failureCount: Int64
    /// Most recently recorded category, if available; this is not full attempt history.
    public let failureReason: JobFailureReason?
    /// Earliest eligible retry, also retained while a retry is paused.
    public let retryAt: Date?
}

/// A small local output format. Validation checks encoding, not semantic correctness.
public enum JobOutputFormat: String, Equatable, Sendable {
    case text
    case json
}

public struct CommittedJobOutput: Sendable {
    public let format: JobOutputFormat
    public let bytes: Data
    public let sha256: String
}

public struct RegisteredJobsPage: Sendable {
    public let jobs: [RegisteredJob]
    /// Pass this cursor to continue, or retain it to discover later enqueues.
    public let nextCursor: Int64
    public let hasMore: Bool
}

/// A bounded point-in-time list of locales with approved completed job records. This does not
/// verify source or artifact files, completeness, current external policy or future approval.
public struct SavedSpeechLocaleInventory: Sendable {
    public let locales: [String]
    public let scannedJobs: Int
    public let isComplete: Bool
    /// True when more matching locales exist than the bounded list can show.
    public let localesTruncated: Bool
}

/// Point-in-time inventory of registered local job data associated with a recording ID.
/// It excludes untracked files, source media, exports, journals, backups and remote copies.
public struct SourceJobInventory: Sendable {
    public let scannedJobs: Int
    /// Whether the job scan completed; output-intent completeness is reported separately.
    public let isComplete: Bool
    public let relatedJobs: Int
    public let sharedInputJobs: Int
    public let differentDigestJobs: Int
    public let runningJobs: Int
    public let committedOutputs: Int
    /// Records associated by validated stored intent identity, not verified files.
    public let outputIntents: Int
    public let scannedOutputIntents: Int
    /// Whether every output-intent identity was inspected in this snapshot.
    public let outputIntentsComplete: Bool
    /// Intents whose job is missing or has a different identity.
    public let unlinkedOutputIntents: Int
    public let sharedOutputIntents: Int
    public let differentDigestOutputIntents: Int
    public let correctionRevisions: Int
    public let speechApprovals: Int

    var hasExclusiveCompleteAssociations: Bool {
        isComplete && outputIntentsComplete && sharedInputJobs == 0 && differentDigestJobs == 0 &&
        unlinkedOutputIntents == 0 && sharedOutputIntents == 0 && differentDigestOutputIntents == 0
    }
}

/// A local database fencing token, not authorization to read, process, or disclose data.
public struct JobLease: Equatable, Sendable {
    public let jobID: UUID
    public let token: UUID
    public let generation: Int64
    public let expiresAt: Date
    /// A renewal reports whether the user has requested a pause at a safe boundary.
    public let pauseRequested: Bool
}

/// An explicit per-job local speech approval revision. This is not an OS permission,
/// a scope-policy decision, proof of participant consent, or a secret credential.
public struct ManualSpeechApproval: Equatable, Sendable {
    public let jobID: UUID
    public let approvalID: UUID
    public let localeIdentifier: String
    public let approvedAt: Date
}

/// A small, non-secret resume cursor and observed work counts. This is not an output artifact.
public struct JobCheckpoint: Codable, Equatable, Sendable {
    public let cursor: String
    public let completedUnits: Int64
    public let totalUnits: Int64?

    public init(cursor: String, completedUnits: Int64, totalUnits: Int64? = nil) {
        self.cursor = cursor
        self.completedUnits = completedUnits
        self.totalUnits = totalUnits
    }

    var isValid: Bool {
        !cursor.isEmpty && cursor.utf8.count <= 512 && cursor.utf8.allSatisfy { (33...126).contains($0) } &&
        completedUnits >= 0 && (totalUnits.map { $0 >= completedUnits } ?? true)
    }
}

public enum JobStoreError: Error, LocalizedError, Equatable, Sendable {
    case invalidIdentity
    case unavailable
    case invalidRecord
    case invalidQuery
    case invalidLeaseDuration
    case invalidCheckpoint
    case invalidOutput
    case outputUnavailable
    case outputCommitUncertain
    case storeChanged

    public var errorDescription: String? {
        switch self {
        case .invalidIdentity: "The job is missing valid source or version information."
        case .unavailable: "The job store could not be opened or updated. Existing data was preserved."
        case .invalidRecord: "A saved job has invalid metadata. The job store was preserved."
        case .invalidQuery: "The job page cursor or limit is invalid."
        case .invalidLeaseDuration: "The lease duration must be between one second and one hour."
        case .invalidCheckpoint: "The checkpoint is invalid or would move completed work backward."
        case .invalidOutput: "The output must be nonempty UTF-8 text or valid JSON and no larger than 1 MiB."
        case .outputUnavailable: "The saved output is missing, invalid or does not match its checksum."
        case .outputCommitUncertain: "The output may have been committed, but its save could not be confirmed. Reopen the job store before retrying."
        case .storeChanged: "The job store location changed. Reopen the library before continuing."
        }
    }
}
