// AVAssetTrack lacks Sendable annotations in the macOS 15 SDK. Tracks stay on the main actor.
@preconcurrency import AVFoundation
import Foundation

/// A best-effort inspection by the current macOS media frameworks, not a decoding or integrity audit.
enum MediaInspection: Equatable {
    case playable(audioTracks: Int, videoTracks: Int, durationSeconds: Double?)
    case protected
    case unplayable
    case unavailable
    case unqualifiedContainer
}

@MainActor
enum MediaInspector {
    /// AVFoundation's reference restriction is defense in depth, not a proven boundary.
    static func restrictedAsset(_ url: URL) -> AVURLAsset {
        AVURLAsset(url: url, options: [AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue])
    }

    static func inspect(_ url: URL) async -> MediaInspection {
        let allowed = await Task.detached(priority: .userInitiated) {
            MediaContainerGate.isCanonicalPCMWave(url) || MediaContainerGate.isSimplePCMCAF(url)
        }.value
        guard allowed, !Task.isCancelled else { return .unqualifiedContainer }
        let asset = restrictedAsset(url)
        do {
            if try await asset.load(.hasProtectedContent) { return .protected }
            guard try await asset.load(.isPlayable) else { return .unplayable }
            let tracks = try await asset.load(.tracks)
            let audio = tracks.filter { $0.mediaType == .audio }.count
            let video = tracks.filter { $0.mediaType == .video }.count
            guard audio + video > 0 else { return .unplayable }
            let time = try? await asset.load(.duration)
            let seconds = time.map { CMTimeGetSeconds($0) }
            let duration = seconds.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
            return .playable(audioTracks: audio, videoTracks: video, durationSeconds: duration)
        } catch {
            // An error is not proof of encryption or an unsupported format.
            return .unavailable
        }
    }
}
