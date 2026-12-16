import Foundation
import RecollectCore

/// Captures use their preparation date. Imports use the date they entered the library.
/// Date filters use whole local calendar days and exclude future calendar days from the selected range.
struct LibraryFilter: Equatable {
    enum Kind: String, CaseIterable, Identifiable {
        case all = "All sources"
        case microphone = "Microphone segments"
        case screen = "Screen segments"
        case audio = "Audio-only segments"
        case other = "Imported recordings"
        var id: Self { self }
    }

    enum Period: String, CaseIterable, Identifiable {
        case all = "Any date"
        case today = "Today"
        case sevenDays = "Last 7 days"
        case thirtyDays = "Last 30 days"
        var id: Self { self }

        var days: Int? {
            switch self {
            case .all: nil
            case .today: 1
            case .sevenDays: 7
            case .thirtyDays: 30
            }
        }
    }

    var text = ""
    var kind: Kind = .all
    var period: Period = .all
    var project: String?
    var tag: String?
    var isActive: Bool { !text.isEmpty || kind != .all || period != .all || project != nil || tag != nil }

    func matches(_ recording: Recording, now: Date = Date(), calendar: Calendar = .current) -> Bool {
        guard text.isEmpty || recording.title.localizedCaseInsensitiveContains(text) ||
                recording.originalFilename.localizedCaseInsensitiveContains(text) else { return false }
        return matchesMetadata(recording, now: now, calendar: calendar)
    }

    func matchesMetadata(_ recording: Recording, now: Date, calendar: Calendar = .current) -> Bool {
        switch kind {
        case .all: break
        case .microphone: guard recording.capture != nil else { return false }
        case .screen: guard recording.screenVideo?.segment.includesVideo == true else { return false }
        case .audio: guard recording.screenVideo?.segment.includesVideo == false else { return false }
        case .other: guard recording.librarySegment == nil else { return false }
        }
        if let project {
            guard let name = recording.organization?.project, RecordingOrganization.matchKey(name) == project else { return false }
        }
        if let tag {
            guard recording.organization?.tags.contains(where: { RecordingOrganization.matchKey($0) == tag }) == true else { return false }
        }
        guard let days = period.days else { return true }
        let today = calendar.startOfDay(for: now)
        guard let firstDay = calendar.date(byAdding: .day, value: 1 - days, to: today),
              let tomorrow = calendar.date(byAdding: .day, value: 1, to: today) else { return false }
        let date = recording.librarySegment?.preparedAt ?? recording.importedAt
        return date >= firstDay && date < tomorrow
    }
}
