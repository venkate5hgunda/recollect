import Foundation
import RecollectCore

struct LibrarySegment {
    enum Source: Hashable {
        case microphone
        case screen
        case audio

        var sessionTitle: String {
            switch self {
            case .microphone: "Microphone session"
            case .screen: "Screen session"
            case .audio: "Audio session"
            }
        }
    }

    struct SessionID: Hashable {
        let source: Source
        let value: UUID
    }

    let sessionID: SessionID
    let index: Int
    let preparedAt: Date
}

extension Recording {
    var librarySegment: LibrarySegment? {
        if let capture {
            return LibrarySegment(sessionID: .init(source: .microphone, value: capture.sessionID),
                                  index: capture.segmentIndex, preparedAt: capture.startedAt)
        }
        if let video = screenVideo?.segment {
            return LibrarySegment(sessionID: .init(source: video.includesVideo ? .screen : .audio, value: video.sessionID),
                                  index: video.segmentIndex, preparedAt: video.preparedAt)
        }
        return nil
    }
}

/// Capture provenance determines grouping. The library order determines the order of sessions.
struct LibraryGroups {
    struct Session: Identifiable {
        let id: LibrarySegment.SessionID
        var recordings: [Recording]

        var startedAt: Date {
            recordings.compactMap { $0.librarySegment?.preparedAt }.min() ?? .distantPast
        }
    }

    let sessions: [Session]
    let otherRecordings: [Recording]

    init(_ recordings: [Recording]) {
        var positions: [LibrarySegment.SessionID: Int] = [:]
        var grouped: [Session] = []
        var other: [Recording] = []
        for recording in recordings {
            guard let segment = recording.librarySegment else { other.append(recording); continue }
            if let index = positions[segment.sessionID] {
                grouped[index].recordings.append(recording)
            } else {
                positions[segment.sessionID] = grouped.count
                grouped.append(Session(id: segment.sessionID, recordings: [recording]))
            }
        }
        for index in grouped.indices {
            grouped[index].recordings.sort {
                let left = $0.librarySegment?.index ?? 0
                let right = $1.librarySegment?.index ?? 0
                return left == right ? $0.id.uuidString < $1.id.uuidString : left < right
            }
        }
        sessions = grouped
        otherRecordings = other
    }
}
