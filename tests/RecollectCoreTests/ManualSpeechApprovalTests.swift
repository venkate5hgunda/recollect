import Foundation
import GRDB
import Testing
@testable import RecollectCore

struct ManualSpeechApprovalTests {
    @Test func approvalSurvivesReopenAndRevocationFencesTheLease() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let first = try JobStore(root: root)
        let identity = try speechIdentity()
        let job = try await first.enqueue(identity)
        #expect(try await first.currentLocalSpeechApproval(for: job.id) == nil)
        let other = try speechIdentity(scope: "other")
        #expect(try await first.approveLocalSpeech(job.id, expectedIdentity: other, localeIdentifier: "en-US") == nil)
        let candidate = try await first.approveLocalSpeech(job.id, expectedIdentity: identity, localeIdentifier: "en-US")
        let approval = try #require(candidate)
        #expect(try await first.approveLocalSpeech(job.id, expectedIdentity: identity, localeIdentifier: "en-US") == approval)
        let reopened = try JobStore(root: root)
        #expect(try await reopened.currentLocalSpeechApproval(for: job.id) == approval)
        let leaseCandidate = try await reopened.claimApprovedSpeech(approval, duration: 60)
        let lease = try #require(leaseCandidate)
        #expect(try await first.isSpeechLeaseApproved(lease, approval: approval))
        #expect(try await first.renewApprovedSpeech(lease, approval: approval, duration: 60,
                                                     expectedIdentity: identity, expectedRevision: 1) == nil)
        #expect(try await first.renewApprovedSpeech(lease, approval: approval, duration: 60,
                                                     expectedIdentity: identity, expectedRevision: 0) != nil)
        #expect(try await first.revokeLocalSpeech(approval))
        #expect(try await reopened.renewApprovedSpeech(lease, approval: approval, duration: 60,
                                                        expectedIdentity: identity, expectedRevision: 0) == nil)
        #expect(!(try await reopened.isSpeechLeaseApproved(lease, approval: approval)))
        #expect(try await reopened.renew(lease, duration: 60) == nil)
        #expect(try await reopened.currentLocalSpeechApproval(for: job.id) == nil)
        #expect(try await reopened.claimApprovedSpeech(approval, duration: 60) == nil)
        #expect(try await reopened.registeredJobs().jobs.first?.state == .paused)
        let nextCandidate = try await reopened.approveLocalSpeech(job.id, expectedIdentity: identity, localeIdentifier: "en-US")
        let next = try #require(nextCandidate)
        #expect(next.approvalID != approval.approvalID)
        #expect(!(try await first.revokeLocalSpeech(approval)))
        #expect(try await first.currentLocalSpeechApproval(for: job.id) == next)
        #expect(try await first.resume(job.id) == .queued)
        let nextLease = try await first.claimApprovedSpeech(next, duration: 60)
        #expect(nextLease != nil)
        #expect(try await first.cancel(job.id) == .cancelled)
        #expect(try await first.currentLocalSpeechApproval(for: job.id) == nil)
    }

    @Test func rejectsNonlocalOrMismatchedConfigurations() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try JobStore(root: root)
        let identity = try speechIdentity()
        let job = try await store.enqueue(identity)
        await #expect(throws: SpeechChunkArtifactError.invalid) {
            try await store.approveLocalSpeech(job.id, expectedIdentity: identity, localeIdentifier: "fr-FR")
        }
        for invalid in [try speechIdentity(provider: "external"), try speechIdentity(account: "other"),
                        try speechIdentity(chunk: "pcm16-v1-8000-00-8000"), try speechIdentity(chunk: "pcm16-v1-8000-0-240001")] {
            let candidate = try await store.enqueue(invalid)
            await #expect(throws: SpeechChunkArtifactError.invalid) {
                try await store.approveLocalSpeech(candidate.id, expectedIdentity: invalid, localeIdentifier: "en-US")
            }
        }
        #expect(try await store.currentLocalSpeechApproval(for: job.id) == nil)
    }

    @Test func claimAndRevocationRaceCannotLeaveAnApprovedLease() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let first = try JobStore(root: root), second = try JobStore(root: root)
        let identity = try speechIdentity()
        let job = try await first.enqueue(identity)
        let candidate = try await first.approveLocalSpeech(job.id, expectedIdentity: identity, localeIdentifier: "en-US")
        let approval = try #require(candidate)
        async let claimed = first.claimApprovedSpeech(approval, duration: 60)
        async let revoked = second.revokeLocalSpeech(approval)
        let (lease, removed) = try await (claimed, revoked)
        #expect(removed)
        #expect(try await first.currentLocalSpeechApproval(for: job.id) == nil)
        #expect(try await second.claimApprovedSpeech(approval, duration: 60) == nil)
        if let lease {
            #expect(!(try await first.isSpeechLeaseApproved(lease, approval: approval)))
            #expect(try await first.renew(lease, duration: 60) == nil)
        }
        #expect(try await first.registeredJobs().jobs.first?.state == .paused)
    }

    @Test func migratesVersionTenWithoutInventingAnApproval() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try JobStore(root: root)
        let job = try await store.enqueue(speechIdentity())
        let db = try DatabaseQueue(path: root.appendingPathComponent("jobs.sqlite").path)
        try await db.write { db in
            try db.execute(sql: """
                DROP TABLE IF EXISTS job_output_intents;
                DROP TRIGGER IF EXISTS source_fence_job_insert;
                DROP TRIGGER IF EXISTS source_fence_job_update;
                DROP TRIGGER IF EXISTS source_fence_output_insert;
                DROP TRIGGER IF EXISTS source_fence_approval_insert;
                DROP TRIGGER IF EXISTS source_fence_correction_insert;
                DROP TABLE IF EXISTS source_deletion_fences;
                DROP TABLE speech_approvals;
                DROP TABLE IF EXISTS speech_correction_heads;
                DROP TABLE IF EXISTS speech_corrections;
                DELETE FROM grdb_migrations WHERE identifier IN ('jobs-v17-output-intent-index', 'jobs-v16-output-intents', 'jobs-v15-source-deletion-fences', 'jobs-v14-correction-deletion-generation', 'jobs-v13-speech-correction-heads', 'jobs-v11-manual-speech-approvals', 'jobs-v12-speech-corrections');
                PRAGMA user_version = 10;
                """)
        }
        let migrated = try JobStore(root: root)
        #expect(try await migrated.registeredJobs().jobs.map(\.id) == [job.id])
        #expect(try await migrated.currentLocalSpeechApproval(for: job.id) == nil)
    }

    private func temporaryRoot() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("RecollectSpeechApproval-\(UUID())")
    }

    private func speechIdentity(scope: String = "scope", provider: String = SpeechChunkArtifact.provider,
                                account: String = "local", chunk: String = "pcm16-v1-8000-0-8000") throws -> JobIdentity {
        JobIdentity(inputs: [JobInput(assetID: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!, sha256: String(repeating: "0", count: 64))],
                    stage: SpeechChunkArtifact.stage, chunk: chunk, scopeID: scope,
                    settingsRevision: "settings1", policyRevision: "policy1", authorizationRevision: "auth1",
                    providerID: provider, accountReference: account, tenantReference: "local", pipelineVersion: "one",
                    configurationSHA256: try SpeechChunkArtifact.configurationSHA256(localeIdentifier: "en-US"),
                    runtimeID: "apple-speech", runtimeVersion: "unreported", modelID: "system", modelVersion: "unreported",
                    promptID: "none", promptVersion: "none", outputSchemaID: SpeechChunkArtifact.schemaID,
                    outputSchemaVersion: SpeechChunkArtifact.schemaVersion)
    }
}
