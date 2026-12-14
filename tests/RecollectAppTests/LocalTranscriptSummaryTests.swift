import Testing
@testable import RecollectApp

struct LocalTranscriptSummaryTests {
    @Test func validatesVerbatimEvidenceAndUsesTheReferencedChunkTime() throws {
        let passages = [
            LocalTranscriptSummary.Passage(number: 1, startSeconds: 0, text: "We discussed two options."),
            LocalTranscriptSummary.Passage(number: 2, startSeconds: 9, text: "We will test the second option.")
        ]
        let candidate = LocalTranscriptSummary.Candidate(passage: 2, claim: "Test the second option.",
                                                         quote: "test the second option")
        let findings = try LocalTranscriptSummary.validate([candidate], against: passages)
        #expect(findings == [.init(claim: candidate.claim, quote: candidate.quote, startSeconds: 9)])

        let wrongPassage = LocalTranscriptSummary.Candidate(passage: 1, claim: candidate.claim, quote: candidate.quote)
        #expect(throws: LocalTranscriptSummary.Failure.invalidEvidence) {
            try LocalTranscriptSummary.validate([wrongPassage], against: passages)
        }
        #expect(throws: LocalTranscriptSummary.Failure.invalidEvidence) {
            try LocalTranscriptSummary.validate(Array(repeating: candidate, count: 6), against: passages)
        }
    }
}
