import Foundation
import RecollectCore

/// Groups only microphone records whose stored provenance names the same session. Ordering
/// follows the library snapshot for sessions and segment indices within each session.
struct LibraryGroups {
    struct Session: Identifiable {
        let id: UUID
        var recordings: [Recording]

        var startedAt: Date {
            recordings.compactMap { $0.capture?.startedAt }.min() ?? .distantPast
        }
    }

    let sessions: [Session]
    let otherRecordings: [Recording]

    init(_ recordings: [Recording]) {
        var positions: [UUID: Int] = [:]
        var grouped: [Session] = []
        var other: [Recording] = []
        for recording in recordings {
            guard let capture = recording.capture else { other.append(recording); continue }
            if let index = positions[capture.sessionID] {
                grouped[index].recordings.append(recording)
            } else {
                positions[capture.sessionID] = grouped.count
                grouped.append(Session(id: capture.sessionID, recordings: [recording]))
            }
        }
        for index in grouped.indices {
            grouped[index].recordings.sort {
                let left = $0.capture?.segmentIndex ?? 0
                let right = $1.capture?.segmentIndex ?? 0
                return left == right ? $0.id.uuidString < $1.id.uuidString : left < right
            }
        }
        sessions = grouped
        otherRecordings = other
    }
}
