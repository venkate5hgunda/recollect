@preconcurrency import AVFoundation
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Vision

/// Local, bounded text recognition from an already verified source snapshot.
public enum LocalVisualText {
    public static let maximumPNGBytes: Int64 = 16 * 1_048_576
    public static let maximumMovieBytes = SnapshotMovieLoader.maximumBytes

    public struct Result: Equatable, Sendable {
        public let lines: [String]
        public let truncated: Bool
        public let frameSeconds: Double?
    }

    enum Failure: Error { case invalidImage, invalidFrame }

    public static func recognizeStill(_ snapshot: JobInputFileSnapshot) throws -> Result {
        guard (1...maximumPNGBytes).contains(snapshot.byteCount) else { throw Failure.invalidImage }
        var bytes = Data()
        var position: Int64 = 0
        while position < snapshot.byteCount {
            let count = Int(min(snapshot.byteCount - position, Int64(JobInputFileSnapshot.maximumReadBytes)))
            bytes.append(try snapshot.read(offset: position, count: count))
            position += Int64(count)
        }
        return try recognizePNG(bytes)
    }

    public static func recognizeMovieFrame(_ snapshot: JobInputFileSnapshot, at seconds: Double) async throws -> Result {
        try Task.checkCancellation()
        guard seconds.isFinite, seconds >= 0, (1...maximumMovieBytes).contains(snapshot.byteCount) else { throw Failure.invalidFrame }
        let loader = SnapshotMovieLoader(snapshot: snapshot)
        let asset = loader.makeAsset()
        defer { withExtendedLifetime(loader) {} }
        let duration = try await asset.load(.duration).seconds
        let protected = try await asset.load(.hasProtectedContent)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        guard !protected, duration.isFinite, duration > 0, duration <= 10, seconds <= duration,
              tracks.count == 1, let track = tracks.first else { throw Failure.invalidFrame }
        let size = try await track.load(.naturalSize)
        guard (1...4_096).contains(size.width), (1...4_096).contains(size.height) else { throw Failure.invalidFrame }
        try Task.checkCancellation()

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 3_072, height: 3_072)
        let target = min(seconds, max(0, duration - 1.0 / 600))
        let (image, actual) = try await generator.image(at: CMTime(seconds: target, preferredTimescale: 600))
        guard actual.seconds.isFinite, actual.seconds >= 0, actual.seconds <= duration else { throw Failure.invalidFrame }
        return try recognizeImage(image, frameSeconds: actual.seconds)
    }

    static func recognizePNG(_ bytes: Data) throws -> Result {
        try Task.checkCancellation()
        guard (1...maximumPNGBytes).contains(Int64(bytes.count)),
              let source = CGImageSourceCreateWithData(bytes as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let type = CGImageSourceGetType(source), type as String == UTType.png.identifier,
              CGImageSourceGetCount(source) == 1,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any],
              let width = properties[kCGImagePropertyPixelWidth as String] as? Int,
              let height = properties[kCGImagePropertyPixelHeight as String] as? Int,
              (1...4_096).contains(width), (1...4_096).contains(height),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw Failure.invalidImage }
        return try recognizeImage(image, frameSeconds: nil)
    }

    private static func recognizeImage(_ image: CGImage, frameSeconds: Double?) throws -> Result {
        try Task.checkCancellation()
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["en-US"]
        request.usesLanguageCorrection = false
        try VNImageRequestHandler(cgImage: image).perform([request])
        try Task.checkCancellation()

        let observations = request.results ?? []
        var truncated = observations.count > 200
        let lines: [String] = observations.prefix(200).compactMap {
            guard let text = $0.topCandidates(1).first?.string, !text.isEmpty else { return nil }
            if text.count > 1_024 { truncated = true }
            return String(text.prefix(1_024))
        }
        return Result(lines: lines, truncated: truncated, frameSeconds: frameSeconds)
    }
}
