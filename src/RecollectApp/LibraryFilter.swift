import Foundation
import RecollectCore

/// The date of a microphone segment is its recorded start; for other items it is the import date.
/// Date filters use whole local calendar days and exclude future calendar days from the selected range.
struct LibraryFilter: Equatable {
    enum Kind: String, CaseIterable, Identifiable {
        case all = "All sources"
        case microphone = "Microphone segments"
        case other = "Other recordings"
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
    var isActive: Bool { !text.isEmpty || kind != .all || period != .all }

    func matches(_ recording: Recording, now: Date = Date(), calendar: Calendar = .current) -> Bool {
        guard text.isEmpty || recording.title.localizedCaseInsensitiveContains(text) ||
                recording.originalFilename.localizedCaseInsensitiveContains(text) else { return false }
        switch kind {
        case .all: break
        case .microphone: guard recording.capture != nil else { return false }
        case .other: guard recording.capture == nil else { return false }
        }
        guard let days = period.days else { return true }
        let today = calendar.startOfDay(for: now)
        guard let firstDay = calendar.date(byAdding: .day, value: 1 - days, to: today),
              let tomorrow = calendar.date(byAdding: .day, value: 1, to: today) else { return false }
        let date = recording.capture?.startedAt ?? recording.importedAt
        return date >= firstDay && date < tomorrow
    }
}
