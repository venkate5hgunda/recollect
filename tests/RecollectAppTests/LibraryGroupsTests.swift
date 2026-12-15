import Foundation
import Testing
@testable import RecollectCore
@testable import RecollectApp

struct LibraryGroupsTests {
    @Test func preservesSessionOrderAndSortsSegmentsWithoutCombiningImports() {
        let firstSession = UUID(), secondSession = UUID()
        let later = recording(session: firstSession, index: 4)
        let imported = recording(session: nil, index: 0)
        let second = recording(session: secondSession, index: 1)
        let earlier = recording(session: firstSession, index: 0)
        let result = LibraryGroups([later, imported, second, earlier])
        #expect(result.sessions.map(\.id.value) == [firstSession, secondSession])
        #expect(result.sessions[0].recordings.map(\.id) == [earlier.id, later.id])
        #expect(result.sessions[1].recordings.map(\.id) == [second.id])
        #expect(result.otherRecordings.map(\.id) == [imported.id])
        #expect(result.neighbors(of: earlier)?.previous == nil)
        #expect(result.neighbors(of: earlier)?.next == later.id)
        #expect(result.neighbors(of: later)?.previous == earlier.id)
        #expect(result.neighbors(of: later)?.next == nil)
        #expect(result.neighbors(of: second) == nil)
        #expect(result.neighbors(of: imported) == nil)
        let filtered = LibraryGroups([later])
        #expect(filtered.sessions.first?.recordings.map(\.id) == [later.id])
        #expect(filtered.neighbors(of: earlier) == nil)
        #expect(filtered.neighbors(of: later) == nil)
    }

    @Test func screenSegmentsSortWithinTheirOwnSessionAndFilterByPreparationDate() {
        let session = UUID()
        let prior = Date(timeIntervalSince1970: 1_700_000_000)
        let today = prior.addingTimeInterval(7 * 86_400)
        let microphone = recording(session: session, index: 0)
        let later = screen(session: session, index: 2, preparedAt: prior.addingTimeInterval(8), importedAt: today)
        let earlier = screen(session: session, index: 0, preparedAt: prior, importedAt: today)
        let groups = LibraryGroups([later, microphone, earlier])

        #expect(groups.sessions.map(\.id.source) == [.screen, .microphone])
        #expect(groups.sessions.first?.recordings.map(\.id) == [earlier.id, later.id])
        #expect(groups.sessions.first?.startedAt == prior)
        #expect(groups.sessions.last?.recordings.map(\.id) == [microphone.id])
        #expect(groups.otherRecordings.isEmpty)
        #expect(groups.neighbors(of: earlier)?.next == later.id)
        #expect(groups.neighbors(of: microphone) == nil)

        var filter = LibraryFilter()
        filter.kind = .screen
        #expect(filter.matches(earlier, now: today))
        #expect(!filter.matches(microphone, now: today))
        filter.period = .today
        #expect(!filter.matches(earlier, now: today))
    }

    private func recording(session: UUID?, index: Int) -> Recording {
        let origin = session.map {
            MicrophoneCaptureOrigin(sessionID: $0, segmentIndex: index, startedAt: Date(timeIntervalSince1970: Double(index)),
                                    offsetSeconds: Double(index), durationSeconds: 1, inputDeviceUID: "fixture",
                                    recovered: false, authorization: MicrophoneCaptureAuthorization(userConfirmedAt: Date()))
        }
        return Recording(id: UUID(), title: "Fixture", importedAt: Date(), originalFilename: "fixture.wav",
                         storedFilename: "original.wav", byteCount: 1, sha256: String(repeating: "0", count: 64),
                         contentType: nil, capture: origin, packageRestore: nil)
    }

    private func screen(session: UUID, index: Int, preparedAt: Date, importedAt: Date) -> Recording {
        let id = UUID()
        let segment = ScreenVideoSegmentDraft(version: 1, id: id, sessionID: session, segmentIndex: index,
                                              source: .window, preparedAt: preparedAt, offsetSeconds: Double(index),
                                              audioSource: nil, userConfirmedAt: preparedAt)
        let video = ScreenVideoOrigin(segment: segment, durationSeconds: 1, recovered: false,
                                      trackRange: nil, audioTrackRange: nil)
        return Recording(id: id, title: "Fixture", importedAt: importedAt, originalFilename: "fixture.mov",
                         storedFilename: "original.mov", byteCount: 1, sha256: String(repeating: "0", count: 64),
                         contentType: nil, capture: nil, packageRestore: nil, screenVideo: video)
    }
}
