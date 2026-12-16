import Foundation
import ImageIO
import UniformTypeIdentifiers
import Vision

/// Local, bounded text recognition from an already verified source snapshot.
public enum LocalVisualText {
    public static let maximumPNGBytes: Int64 = 16 * 1_048_576
    public static let maximumMovieBytes = LocalMovieFrameReview.maximumBytes

    public struct Result: Equatable, Sendable {
        public let lines: [String]
        public let truncated: Bool
        public let frameSeconds: Double?
    }

    enum Failure: Error { case invalidImage }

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
        let frame = try await LocalMovieFrameReview.frame(from: snapshot, at: seconds)
        return try recognizeImage(frame.image, frameSeconds: frame.seconds)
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
