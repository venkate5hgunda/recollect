import Foundation

/// User-authored labels on one recording. They do not grant any access permissions.
public struct RecordingOrganization: Codable, Equatable, Sendable {
    public let revision: UUID
    public let project: String?
    public let tags: [String]

    init(project: String, tags: [String]) throws {
        let project = project.trimmingCharacters(in: .whitespacesAndNewlines)
        var unique: Set<String> = []
        self.revision = UUID()
        self.project = project.isEmpty ? nil : project
        self.tags = tags.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && unique.insert(Self.matchKey($0)).inserted }
        guard isValid else { throw RecordingOrganizationError.invalidLabels }
    }

    public static func matchKey(_ label: String) -> String {
        label.folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX"))
            .precomposedStringWithCanonicalMapping
    }

    var isValid: Bool {
        func valid(_ label: String) -> Bool {
            (1...80).contains(label.utf8.count)
                && label == label.trimmingCharacters(in: .whitespacesAndNewlines)
                && label.rangeOfCharacter(from: CharacterSet.controlCharacters.union(.newlines)) == nil
        }
        return tags.count <= 20 && tags.allSatisfy { valid($0) && !$0.contains(",") }
            && Set(tags.map(Self.matchKey)).count == tags.count && (project.map(valid) ?? true)
    }
}

public enum RecordingOrganizationError: LocalizedError {
    case invalidLabels, conflict, busy, unavailable, saveUncertain

    public var errorDescription: String? {
        switch self {
        case .invalidLabels: "Use up to 20 tags and keep each label within 80 UTF-8 bytes on one line."
        case .conflict: "The project or tags changed in another window. Close the editor and refresh the library."
        case .busy: "This recording is busy. Try again shortly."
        case .unavailable: "The project and tags could not be saved."
        case .saveUncertain: "The labels may have been saved. Reload them to verify."
        }
    }
}
