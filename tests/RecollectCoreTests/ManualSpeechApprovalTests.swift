import Foundation
import GRDB
import Testing
@testable import RecollectCore

struct ManualSpeechApprovalTests {
    @Test func savedLocaleDiscoveryIsBoundedScopedAndTracksRevocation() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try JobStore(root: root)
        let context = SpeechJobContext(scopeID: "scope", settingsRevision: "settings1", policyRevision: "policy1",
            authorizationRevision: "auth1", pipelineVersion: "one", runtimeID: "apple-speech", runtimeVersion: "unreported",
            modelID: "system", modelVersion: "unreported")
        func completed(_ identity: JobIdentity, locale: String) async throws -> ManualSpeechApproval {
            let job = try await store.enqueue(identity)
            let candidate = try await store.approveLocalSpeech(job.id, expectedIdentity: identity, localeIdentifier: locale)
            let approval = try #require(candidate)
            let claimed = try await store.claimApprovedSpeech(approval, duration: 60)
            let lease = try #require(claimed)
            #expect(try await store.completeWithOutput(lease, expectedRevision: 0, format: .json, bytes: Data("{}".utf8)))
            return approval
        }
        let english = try speechIdentity(locale: "en-US")
        let source = try #require(english.inputs.first)
        let englishApproval = try await completed(english, locale: "en-US")
        let secondEnglish = try await completed(speechIdentity(chunk: "pcm16-v1-8000-8000-8000", locale: "en-US"), locale: "en-US")
        let frenchApproval = try await completed(speechIdentity(locale: "fr-FR"), locale: "fr-FR")
        _ = try await completed(speechIdentity(scope: "other", locale: "de-DE"), locale: "de-DE")
        _ = try await completed(speechIdentity(locale: "es-ES", digest: String(repeating: "1", count: 64), asset: UUID()), locale: "es-ES")
        let queuedIdentity = try speechIdentity(locale: "it-IT")
        let queued = try await store.enqueue(queuedIdentity)
        #expect(try await store.approveLocalSpeech(queued.id, expectedIdentity: queuedIdentity, localeIdentifier: "it-IT") != nil)
        let limited = try await store.savedSpeechLocales(for: source, context: context, maximumScannedJobs: 1)
        #expect(limited.locales == ["en-US"] && limited.scannedJobs == 1 && !limited.isComplete)
        let found = try await store.savedSpeechLocales(for: source, context: context)
        #expect(found.locales == ["en-US", "fr-FR"] && found.isComplete && found.scannedJobs == 6 && !found.localesTruncated)
        let capped = try await store.savedSpeechLocales(for: source, context: context, maximumScannedJobs: 100, maximumLocales: 1)
        #expect(capped.locales == ["en-US"] && capped.isComplete && capped.localesTruncated)
        let otherDigest = JobInput(assetID: source.assetID, sha256: String(repeating: "1", count: 64))
        #expect(try await store.savedSpeechLocales(for: otherDigest, context: context).locales.isEmpty)
        #expect(try await store.revokeLocalSpeech(frenchApproval))
        #expect(try await store.savedSpeechLocales(for: source, context: context).locales == ["en-US"])
        #expect(try await store.revokeLocalSpeech(englishApproval))
        // The second English chunk still has a current approval.
        #expect(try await store.savedSpeechLocales(for: source, context: context).locales == ["en-US"])
        let database = try DatabaseQueue(path: root.appendingPathComponent("jobs.sqlite").path)
        try await database.write { db in
            try db.execute(sql: "UPDATE speech_approvals SET fingerprint = ? WHERE jobID = ?",
                           arguments: [String(repeating: "f", count: 64), secondEnglish.jobID.uuidString])
        }
        await #expect(throws: JobStoreError.invalidRecord) { try await store.savedSpeechLocales(for: source, context: context) }
        #expect(try await store.beginSourceDeletionFence(source))
        #expect(try await store.savedSpeechLocales(for: source, context: context).locales.isEmpty)
    }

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

    @Test func revokingDisplayedApprovalsIsAtomicAcrossStoreInstances() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try JobStore(root: root)
        let reopened = try JobStore(root: root)
        let firstIdentity = try speechIdentity()
        let secondIdentity = try speechIdentity(chunk: "pcm16-v1-8000-8000-8000")
        let unrelatedIdentity = try speechIdentity(locale: "fr-FR")
        func approve(_ identity: JobIdentity, locale: String) async throws -> ManualSpeechApproval {
            let job = try await store.enqueue(identity)
            return try #require(try await store.approveLocalSpeech(job.id, expectedIdentity: identity, localeIdentifier: locale))
        }
        let first = try await approve(firstIdentity, locale: "en-US")
        let stale = try await approve(secondIdentity, locale: "en-US")
        let unrelated = try await approve(unrelatedIdentity, locale: "fr-FR")
        let lease = try #require(try await reopened.claimApprovedSpeech(first, duration: 60))
        #expect(try await reopened.revokeLocalSpeech(stale))
        let second = try await approve(secondIdentity, locale: "en-US")

        #expect(try await store.revokeLocalSpeech([first, stale]) == false)
        #expect(try await reopened.isSpeechLeaseApproved(lease, approval: first))
        #expect(try await reopened.currentLocalSpeechApproval(for: second.jobID) == second)
        #expect(try await store.revokeLocalSpeech([first, second]))
        #expect(try await reopened.renew(lease, duration: 60) == nil)
        #expect(try await reopened.currentLocalSpeechApproval(for: first.jobID) == nil)
        #expect(try await reopened.currentLocalSpeechApproval(for: second.jobID) == nil)
        #expect(try await reopened.currentLocalSpeechApproval(for: unrelated.jobID) == unrelated)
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
                                account: String = "local", chunk: String = "pcm16-v1-8000-0-8000",
                                locale: String = "en-US", digest: String = String(repeating: "0", count: 64),
                                asset: UUID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!) throws -> JobIdentity {
        JobIdentity(inputs: [JobInput(assetID: asset, sha256: digest)],
                    stage: SpeechChunkArtifact.stage, chunk: chunk, scopeID: scope,
                    settingsRevision: "settings1", policyRevision: "policy1", authorizationRevision: "auth1",
                    providerID: provider, accountReference: account, tenantReference: "local", pipelineVersion: "one",
                    configurationSHA256: try SpeechChunkArtifact.configurationSHA256(localeIdentifier: locale),
                    runtimeID: "apple-speech", runtimeVersion: "unreported", modelID: "system", modelVersion: "unreported",
                    promptID: "none", promptVersion: "none", outputSchemaID: SpeechChunkArtifact.schemaID,
                    outputSchemaVersion: SpeechChunkArtifact.schemaVersion)
    }
}
