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
        #expect(findings == [.init(claim: candidate.claim, quote: candidate.quote, startSeconds: 9, passageNumber: 2)])

        let wrongPassage = LocalTranscriptSummary.Candidate(passage: 1, claim: candidate.claim, quote: candidate.quote)
        #expect(throws: LocalTranscriptSummary.Failure.invalidEvidence) {
            try LocalTranscriptSummary.validate([wrongPassage], against: passages)
        }
        #expect(throws: LocalTranscriptSummary.Failure.invalidEvidence) {
            try LocalTranscriptSummary.validate(Array(repeating: candidate, count: 6), against: passages)
        }
    }

    @Test func actionFieldsRequireExactQuotedWords() throws {
        let quote = "Alice will send the draft by Friday."
        let passages = [LocalTranscriptSummary.Passage(number: 1, startSeconds: 2, text: quote)]
        let action = LocalTranscriptSummary.Candidate(passage: 1, claim: "Send the draft", quote: quote,
                                                      kind: .action, owner: "Ali", dueDate: "Friday")
        let findings = try LocalTranscriptSummary.validate([action], against: passages)
        #expect(findings.first?.kind == .action)
        #expect(findings.first?.owner == nil)
        #expect(findings.first?.dueDate == "Friday")

        var unsupported = action
        unsupported.owner = "Alice"
        unsupported.dueDate = "Monday"
        let next = try LocalTranscriptSummary.validate([unsupported], against: passages)
        #expect(next.first?.owner == "Alice")
        #expect(next.first?.dueDate == nil)
    }
}
