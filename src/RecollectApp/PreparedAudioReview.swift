import AVFoundation
import Foundation

/// The payload and the bytes preflighted for decoding are the same immutable snapshot.
enum PreparedAudioReview: Sendable {
    case memory(Data)
    case file(FileBackedReviewSnapshot)
    case unqualified

    static func prepare(url: URL, expectedSize: Int64, expectedSHA256: String) throws -> PreparedAudioReview {
        try Task.checkCancellation()
        if expectedSize <= MediaReviewSnapshot.maximumBytes {
            let bytes = try MediaReviewSnapshot.load(url: url, expectedSize: expectedSize, expectedSHA256: expectedSHA256)
            try Task.checkCancellation()
            guard MediaContainerGate.isQualifiedPCMWave(bytes) || MediaContainerGate.isSimplePCMCAF(bytes) ||
                  MPEG3Gate.isQualified(bytes) || AACM4AGate.isQualified(bytes) else {
                try Task.checkCancellation()
                return .unqualified
            }
            return .memory(bytes)
        }
        let snapshot = try FileBackedReviewSnapshot.create(source: url, expectedSize: expectedSize,
                                                           expectedSHA256: expectedSHA256)
        try Task.checkCancellation()
        guard MediaContainerGate.isQualifiedPCMWave(snapshot) || MediaContainerGate.isSimplePCMCAF(snapshot) ||
              MPEG3Gate.isQualified(snapshot) || AACM4AGate.isQualified(snapshot) else {
            try Task.checkCancellation()
            return .unqualified
        }
        try Task.checkCancellation()
        return .file(snapshot)
    }
}

/// Retains the verified input for as long as AVAudioPlayer may read it.
@MainActor
final class PreparedAudioPlayback {
    private let input: PreparedAudioReview
    private let player: AVAudioPlayer

    init(_ input: PreparedAudioReview) throws {
        let player: AVAudioPlayer?
        switch input {
        case .memory(let bytes): player = MediaInspector.inspect(bytes).1
        case .file(let snapshot): player = MediaInspector.inspectQualified(snapshot).1
        case .unqualified: throw MediaReviewError.unqualifiedContainer
        }
        guard let player else { throw MediaReviewError.unavailable }
        self.input = input
        self.player = player
    }

    var duration: Double { player.duration }
    var currentTime: Double { player.currentTime }
    var isPlaying: Bool { player.isPlaying }

    func togglePlayback() -> Bool {
        if player.isPlaying {
            player.pause()
            return true
        }
        return player.play()
    }

    func pause() { player.pause() }

    func seek(to seconds: Double) {
        guard seconds.isFinite, (0...duration).contains(seconds) else { return }
        player.currentTime = seconds
    }
}
