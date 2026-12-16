import Foundation
import Testing
@testable import RecollectCore
@testable import RecollectApp

struct LibraryFilterTests {
    @Test func filtersCombineFilenameSourceAndCalendarDays() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 12) throws -> Date {
            try #require(calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour)))
        }
        // The seven calendar days include a daylight-saving transition.
        let now = try date(2026, 3, 10)
        let capture = try recording(title: "Meeting", filename: "Mic.WAV", importedAt: date(2026, 3, 10), capturedAt: date(2026, 3, 4, 0))
        let olderCapture = try recording(title: "Meeting", filename: "mic.wav", importedAt: date(2026, 3, 10), capturedAt: date(2026, 3, 3))
        let imported = try recording(title: "Notes", filename: "Meeting.m4a", importedAt: date(2026, 3, 9), capturedAt: nil)
        let future = try recording(title: "Meeting", filename: "future.wav", importedAt: date(2026, 3, 11), capturedAt: nil)
        var filter = LibraryFilter(text: "MEETING", kind: .all, period: .sevenDays)
        #expect(filter.matches(capture, now: now, calendar: calendar))
        #expect(!filter.matches(olderCapture, now: now, calendar: calendar))
        #expect(filter.matches(imported, now: now, calendar: calendar))
        #expect(!filter.matches(future, now: now, calendar: calendar))
        filter.kind = .microphone
        #expect(filter.matches(capture, now: now, calendar: calendar))
        #expect(!filter.matches(imported, now: now, calendar: calendar))
        filter.kind = .other
        #expect(!filter.matches(capture, now: now, calendar: calendar))
        #expect(filter.matches(imported, now: now, calendar: calendar))
        filter.period = .today
        #expect(!filter.matches(imported, now: now, calendar: calendar))
        filter.period = .all
        #expect(filter.matches(future, now: now, calendar: calendar))
        filter.text = "not present"
        #expect(!filter.matches(imported, now: now, calendar: calendar))
    }

    @Test func projectAndTagFiltersCombineWithOtherLibraryFilters() throws {
        let now = Date()
        var labeled = recording(title: "Planning", filename: "notes.m4a", importedAt: now, capturedAt: nil)
        let unlabeled = labeled
        labeled.organization = try RecordingOrganization(project: "Atlas", tags: ["Café", "Research"])
        var filter = LibraryFilter(text: "planning", kind: .other, period: .today,
                                   project: RecordingOrganization.matchKey("ATLAS"), tag: RecordingOrganization.matchKey("CAFE\u{301}"))
        #expect(filter.matches(labeled, now: now))
        #expect(!filter.matches(unlabeled, now: now))
        filter.text = "missing"
        #expect(!filter.matches(labeled, now: now))
        // Saved notes search applies the same metadata filter before reading notes.
        #expect(filter.matchesMetadata(labeled, now: now))
        filter.tag = RecordingOrganization.matchKey("unknown")
        #expect(!filter.matchesMetadata(labeled, now: now))
    }

    private func recording(title: String, filename: String, importedAt: Date, capturedAt: Date?) -> Recording {
        let origin = capturedAt.map {
            MicrophoneCaptureOrigin(sessionID: UUID(), segmentIndex: 0, startedAt: $0,
                                    offsetSeconds: 0, durationSeconds: 1, inputDeviceUID: "fixture",
                                    recovered: false, authorization: MicrophoneCaptureAuthorization(userConfirmedAt: $0))
        }
        return Recording(id: UUID(), title: title, importedAt: importedAt, originalFilename: filename,
                         storedFilename: "original", byteCount: 1, sha256: String(repeating: "0", count: 64),
                         contentType: nil, capture: origin, packageRestore: nil)
    }
}
