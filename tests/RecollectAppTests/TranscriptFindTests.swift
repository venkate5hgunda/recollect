import Foundation
import Testing
@testable import RecollectApp

struct TranscriptFindTests {
    @Test func findsOriginalChunksWithBoundedExcerptsAndResults() {
        let first = LocalSpeechDisplay.Segment(id: UUID(), startSeconds: 12, endSeconds: 15,
            text: String(repeating: "a", count: 80) + " Café Meeting " + String(repeating: "b", count: 140), words: [])
        let second = LocalSpeechDisplay.Segment(id: UUID(), startSeconds: 15, endSeconds: 17, text: "meeting next", words: [])
        let result = TranscriptFind.search(" CAFE ", in: [first, second], locale: Locale(identifier: "en_US"))
        #expect(result.total == 1 && result.matches.first?.id == first.id)
        #expect(result.matches.first?.startSeconds == 12)
        #expect(result.matches.first?.excerpt.hasPrefix("…") == true)
        #expect(result.matches.first?.excerpt.hasSuffix("…") == true)
        #expect(TranscriptFind.search("MEETING", in: [first, second]).total == 2)
        // Matches cannot cross chunk boundaries.
        #expect(TranscriptFind.search("meeting meeting", in: [first, second]).total == 0)
        #expect(TranscriptFind.search(" \n ", in: [first]).matches.isEmpty)
        #expect(TranscriptFind.search(String(repeating: "x", count: 513), in: [first]).queryTooLong)
        let many = (0..<105).map { index in
            LocalSpeechDisplay.Segment(id: UUID(), startSeconds: Double(index), endSeconds: Double(index + 1), text: "match", words: [])
        }
        let limited = TranscriptFind.search("match", in: many)
        #expect(limited.total == 105 && limited.matches.count == 100)
        #expect(limited.matches.map(\.id) == many.prefix(100).map(\.id))
    }
}
