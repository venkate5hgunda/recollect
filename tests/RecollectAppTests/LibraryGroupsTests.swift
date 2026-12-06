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
        #expect(result.sessions.map(\.id) == [firstSession, secondSession])
        #expect(result.sessions[0].recordings.map(\.id) == [earlier.id, later.id])
        #expect(result.sessions[1].recordings.map(\.id) == [second.id])
        #expect(result.otherRecordings.map(\.id) == [imported.id])
        let filtered = LibraryGroups([later])
        #expect(filtered.sessions.first?.recordings.map(\.id) == [later.id])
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
}
