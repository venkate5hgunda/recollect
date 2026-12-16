import Foundation
import RecollectCore

struct MediaFrameLink: Equatable, Identifiable {
    static let maximumDisplayed = 50
    let milliseconds: Int64

    var id: Int64 { milliseconds }
    var seconds: Double { Double(milliseconds) / 1_000 }
    var label: String { LocalSpeechTime.label(milliseconds: milliseconds) }

    init?(seconds: Double) {
        guard seconds.isFinite, (0...LocalMovieFrameReview.maximumDuration).contains(seconds) else { return nil }
        milliseconds = Int64((seconds * 1_000).rounded(.down))
    }

    private init(milliseconds: Int64) { self.milliseconds = milliseconds }

    // Bind links to exact original bytes, including after a package restore.
    func markdown(sha256: String) -> String {
        "- Screen frame at \(label) <!-- recollect-frame \(sha256) \(milliseconds) -->"
    }

    static func saved(in text: String, sha256: String) -> [Self] {
        let marker = " <!-- recollect-frame \(sha256) "
        let suffix = " -->"
        var links: [Self] = []
        var seen: Set<Int64> = []
        for line in text.split(whereSeparator: \.isNewline) {
            guard line.hasPrefix("- Screen frame at "), line.hasSuffix(suffix),
                  let start = line.range(of: marker, options: .backwards),
                  let end = line.index(line.endIndex, offsetBy: -suffix.count, limitedBy: start.upperBound),
                  let value = Int64(line[start.upperBound..<end]),
                  (0...Int64(LocalMovieFrameReview.maximumDuration * 1_000)).contains(value),
                  seen.insert(value).inserted else { continue }
            links.append(Self(milliseconds: value))
            if links.count == maximumDisplayed { break }
        }
        return links
    }
}
