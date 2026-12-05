import AVFoundation
import Foundation

/// A best-effort inspection, not a full decoding or integrity audit.
enum MediaInspection: Equatable {
    case playable(audioTracks: Int, videoTracks: Int, durationSeconds: Double?)
    case protected
    case unplayable
    case unavailable
    case unqualifiedContainer
}

@MainActor
enum MediaInspector {
    /// Only qualified, immutable bytes reach the audio decoder. No URL is passed to it.
    static func inspect(_ data: Data) -> (MediaInspection, AVAudioPlayer?) {
        guard MediaContainerGate.isQualifiedPCMWave(data) || MediaContainerGate.isSimplePCMCAF(data) || MPEG3Gate.isQualified(data) || AACM4AGate.isQualified(data) else {
            return (.unqualifiedContainer, nil)
        }
        do {
            let player = try AVAudioPlayer(data: data)
            guard player.duration.isFinite, player.duration > 0 else { return (.unavailable, nil) }
            return (.playable(audioTracks: 1, videoTracks: 0, durationSeconds: player.duration), player)
        } catch {
            return (.unavailable, nil)
        }
    }
    /// The descriptor must have passed the format gate and remain held while the player is active.
    static func inspectQualified(_ snapshot: FileBackedReviewSnapshot) -> (MediaInspection, AVAudioPlayer?) {
        do {
            let player = try AVAudioPlayer(contentsOf: snapshot.descriptorURL)
            guard player.duration.isFinite, player.duration > 0 else { return (.unavailable, nil) }
            return (.playable(audioTracks: 1, videoTracks: 0, durationSeconds: player.duration), player)
        } catch {
            return (.unavailable, nil)
        }
    }

}
