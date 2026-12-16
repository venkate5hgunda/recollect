@preconcurrency import AVFoundation
import Foundation

/// Bounded frame review from a verified local snapshot.
public enum LocalMovieFrameReview {
    public static let maximumBytes = SnapshotMovieLoader.maximumBytes
    public static let maximumDuration: Double = 10

    public struct Frame: Sendable {
        public let image: CGImage
        public let seconds: Double
    }

    struct InvalidFrame: Error {}

    public static func frame(from snapshot: JobInputFileSnapshot, at seconds: Double, exactTime: Bool = false) async throws -> Frame {
        try Task.checkCancellation()
        guard seconds.isFinite, seconds >= 0, (1...maximumBytes).contains(snapshot.byteCount) else { throw InvalidFrame() }
        let loader = SnapshotMovieLoader(snapshot: snapshot)
        let asset = loader.makeAsset()
        defer { loader.close() }
        let duration = try await asset.load(.duration).seconds
        let protected = try await asset.load(.hasProtectedContent)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        guard !protected, duration.isFinite, duration > 0, duration <= maximumDuration, seconds <= duration,
              tracks.count == 1, let track = tracks.first else { throw InvalidFrame() }
        let size = try await track.load(.naturalSize)
        guard (1...4_096).contains(size.width), (1...4_096).contains(size.height) else { throw InvalidFrame() }
        try Task.checkCancellation()

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 3_072, height: 3_072)
        if exactTime {
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = .zero
        }
        let target = min(seconds, max(0, duration - 1.0 / 600))
        let (image, actual) = try await generator.image(at: CMTime(seconds: target, preferredTimescale: 600))
        guard actual.seconds.isFinite, actual.seconds >= 0, actual.seconds <= duration else { throw InvalidFrame() }
        try Task.checkCancellation()
        return Frame(image: image, seconds: actual.seconds)
    }
}
