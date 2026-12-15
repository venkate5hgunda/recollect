import Foundation

/// Searches only an already-presented transcript. Results are source-relative chunk starts,
/// not word-level matches; no corrected text or other recordings are consulted.
struct TranscriptFind {
    struct Match: Identifiable {
        let id: UUID
        let startSeconds: Double
        let excerpt: String
    }
    struct Result {
        let matches: [Match]
        let total: Int
        let queryTooLong: Bool
    }
    static let maximumQueryBytes = 512
    static let maximumResults = 100

    static func search(_ query: String, in segments: [LocalSpeechDisplay.Segment], locale: Locale = .current) -> Result {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return Result(matches: [], total: 0, queryTooLong: false) }
        guard needle.utf8.count <= maximumQueryBytes else { return Result(matches: [], total: 0, queryTooLong: true) }
        var matches: [Match] = []
        var total = 0
        for segment in segments {
            guard let range = segment.text.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive], locale: locale) else { continue }
            total += 1
            guard matches.count < maximumResults else { continue }
            let text = segment.text
            let start = text.index(range.lowerBound, offsetBy: -60, limitedBy: text.startIndex) ?? text.startIndex
            let end = text.index(range.upperBound, offsetBy: 120, limitedBy: text.endIndex) ?? text.endIndex
            let excerpt = (start == text.startIndex ? "" : "…") + String(text[start..<end]) + (end == text.endIndex ? "" : "…")
            matches.append(Match(id: segment.id, startSeconds: segment.startSeconds, excerpt: excerpt))
        }
        return Result(matches: matches, total: total, queryTooLong: false)
    }
}
