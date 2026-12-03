# Recollect PRD extension — Destinations and local storage control

**Revision:** v0.2 extension · **Added:** 2026-12-02 · **Status:** feature scope confirmed by the user; acceptance details and architecture below are proposed, not implemented or measured. This extends sections 3, 5, 7–8, 11, 13–14 and 16–18 of the [living PRD](https://app.notion.com/p/422a81c70457811380c0dfc8696360c9) with D-12 now replacing edition restrictions with settings-driven scope/account rules in the same app; shared-core and ambient-deletion safety remain.

## 20.1 Purpose and confirmed scope

Add a **Destinations** feature inspired by CaptureMann so Recollect can route images, meeting-recording videos, audio, imported/attached files, generated artifacts and portable session bundles into configured destinations rather than accumulating everything indefinitely on the laptop. The same app can configure Google Drive for files/bundles, YouTube for meeting-video viewing copies, local/external folders, and approved business OneDrive/SharePoint connections. Availability and routing follow settings, provider qualification and data/account permissions—not a product variant. No account is approved merely by connecting another account from the same provider.

**D-08 — Confirmed extension:** destinations must support storage control, not only one-off sharing. Retaining accepted originals remains the default, but retention need not mean permanent local residency: users can choose verified remote original archives with a bounded local working cache. No automatic cleanup is enabled merely by connecting an account. Exact quotas, cache budgets, timing, replica count and default automation are still proposed/open.

This refines D-02/DATA-01/NFR-10 and the earlier local-original wording: practical ownership, byte-preserving originals, portability and restore remain required, while the canonical original may reside in an approved remote archive after explicit opt-in and verification. D-06 as revised by D-12 still requires actual deletion of out-of-scope ambient content; offloading it is not an alternative to deletion.

## 20.2 Design basis

The feature uses Recollect-owned destination, replica and residency contracts. External [design inspiration](design-inspiration.md) informs the settings/routing experience; no upstream implementation is adopted. Archive safety, configured data/account policy and restore behavior require independent Recollect acceptance tests.

## 20.3 Destination model and routing UX

A destination is a named configuration containing provider type, credential reference, explicit account/channel/tenant identity, target folder/container/playlist, configured data-scope allowlist, supported artifact types, archive-versus-viewing capabilities, visibility, enabled state and connection health. Credentials remain in Keychain; the model stores references, not tokens. A successful connection test is not proof that a particular artifact has been persisted.

Routing selects artifact class (original media, extracted image, imported/attached file, derived export, transcript/report or full bundle), destination(s), folder/naming pattern, manual/automatic trigger and post-verification local-residency policy. Show a preview with account, path, artifact scope, privacy and estimated bytes before enabling automation. Rules may be scoped by data scope/project/session type; resolve conflicts deterministically and explain the effective rule. Existing sessions are not bulk moved without an explicit backfill action and preview. Unsupported types fail clearly or use a separately configured compatible destination; no silent provider/account substitution.

Example, not a fixed default: original tracks, extracted images and portable JSON/Markdown go to a chosen Drive archive; a review MP4 goes to a private YouTube playlist; metadata, transcripts and a small thumbnail/proxy cache stay local; completed original-media copies become eligible for local eviction only under the configured verified-archive rule. Drive and YouTube success are tracked independently.

## 20.4 Functional extension requirements

| ID | Scope | Requirement and proposed acceptance behavior |
|---|---|---|
| DST-01 | Core | Create, test, reconnect, disable and remove named destinations. Display actual account/channel/tenant and target location. Disconnect revokes access where supported but does not silently delete remote content. |
| DST-02 | Core | Route images, videos, audio, imported/attached files, exports and portable bundles by artifact class to compatible destinations. Select original bundle, rendered outputs or both. Keep stable artifact-to-source/revision relationships. This does not add a generic image editor or arbitrary file execution. |
| DST-03 | Core | Support explicit manual sends, configured upload-after-safe-finalization, generated-output-on-commit and reviewed backfill. Reuse durable destination jobs, priority/resource control, progress, retry, cancel, resume, hashes and upload ledgers. A raw archive need not wait for AI, but unfinished outputs are not represented as a complete final bundle. |
| DST-04 | Configured destinations | Google Drive stores byte-preserving images/files/original media and portable bundle structures; YouTube stores compatible meeting-video exports as private-by-default viewing copies. Store remote IDs, links and returned visibility; show upload, processing, verification and failure distinctly. Uploading or transcoding is not complete/playable. |
| DST-05 | Core | Per-rule modes include keep-local, mirror and verified-archive-with-bounded-cache. Mirror never implies eviction. Offer manual Free local space plus configurable byte/age limits, pins and low-disk warnings. Defaults keep local copies until an explicit storage policy is enabled. |
| DST-06 | Core | Evict only eligible closed, immutable bytes with a currently verified restorable original replica, required replica policy satisfied, committed manifest/ledger and no active pin/read/processing dependency. Interrupted uploads, partial bundles, playback-only copies, expired identity or unresolved failures block eviction. Never remove the last known recoverable original automatically. |
| DST-07 | Core | Keep remote-only sessions searchable from retained allowed metadata/text. Resolve playback, evidence frames, reprocessing and full export through a media resolver that rehydrates the required bytes into bounded cache and checks source hash before use. Offline UI states which operations remain available and which require a destination. |
| DST-08 | Core | Distinguish Free local space, Delete everywhere and Disconnect. Local eviction preserves logical assets, evidence IDs and remote replicas; it does not emit deletion tombstones. Actual deletion/reclassification still propagates across replicas, indexes, graph evidence, jobs, caches and app-controlled destinations, with remote holds/failures shown. |
| DST-09 | All configured routes | Enforce current settings/data scope/classification/provider/account/tenant policy both when routing and when jobs execute. Never upload provisional/out-of-scope/uncertain/restricted ambient content through generic auto-upload rules. Restores and exports obey the same boundary; destination failure never silently switches account or tenant. |
| DST-10 | Core | Reconcile remote deletion, changed permissions, expired upload sessions, quota, renamed/moved items and identity changes. Mark missing/unverified originals as degraded, stop further eviction, and provide repair from surviving copies. No claim that a revoked or deleted remote archive remains restorable. |

## 20.5 Archive fidelity and safe local eviction

**Byte-preserving archive versus viewing copy:** a Drive/file-provider original must round-trip the original bytes and complete bundle structure. A YouTube video is treated as a viewing replica; a URL, successful playback, or a downloaded/transcoded video does not prove restoration of the original tracks, codec, frames, timestamps, edits or provenance. Therefore YouTube success alone never satisfies DST-06. Keeping only a viewing rendition and permanently losing originals would require a separate explicit destructive-retention choice; it is not the automatic storage-control default introduced here.

**Proposed lifecycle:** local → upload queued/in progress → remote verifying → original archive verified → eviction eligible → local eviction pending → remote-only; restore transitions remote-only → rehydrating → verified cached. Failure, quota, visibility mismatch or lost authorization remains visible and preserves local bytes. Each artifact/replica has its own state; one uploaded video does not mark all session files archived.

Before eviction, verify durable remote identity, correct account/location, required object set/completion marker, byte size and integrity with provider-appropriate checks; where checksums are unavailable, perform a verified download/round-trip rather than assume success. Persist the manifest and original hash locally before freeing bytes. Recheck current policy, replica health and active references at eviction time. Make eviction idempotent and crash-recoverable; temporary upload files and restore buffers count against the cache budget too.

In-flight capture, uploads needing local input, processing checkpoints, open playback/evidence reads, user pins, corrections/reprocessing and pending full export pin their required bytes unless the operation explicitly supports tested remote reads. A cleanup run cannot race a new read or remove a source a retry will need. Never evict unverified data to satisfy a target quota; if safe space cannot be reclaimed, warn and pause/stop ingestion before disk exhaustion. Removable drives/NAS count as archives only when present and verified under the configured replica rule; a destination on the same volume is not an independent backup.

Remote retention is not guaranteed forever. Detect/report missing, altered or inaccessible replicas without inventing recovery. Before further eviction use an appropriate freshness/verification policy; its interval and required replica count remain open. Restored bytes are checked against the retained original hash and preserve stable evidence/time identities. Fetch only required media or assets where practical, expose network/cache cost, and keep pin/unpin/clear-cache controls understandable.

## 20.6 Domain and architecture additions

- **Destination:** ID, provider/capabilities, settings/data scope, credential/account/channel/tenant references, target path/container, visibility, health and configuration revision.
- **RoutingRule:** artifact selector/scope, destination IDs, trigger, naming pattern, required archive replicas, residency mode, pins/cache limits and policy revision.
- **AssetReplica:** stable asset/output revision and original hash, destination/account/item, archive-original versus viewing-export role, provider checksum/size, upload cursor, processing/verification state/time, remote availability and deletion state.
- **LocalResidency:** local/staged/evicted/rehydrating state, local bytes, last access, pin/lease references, eligibility reason, restored checksum and pending cleanup operation.
- **Publication extension:** link existing publication jobs to destination/rule/artifact/replica identities; retain conflict/version/ETag handling and separate viewing publication from original archive verification.

The shared core gains a destination registry/router, provider capability adapters, replica ledger/verifier, storage-budget/eviction manager and media resolver. Reuse existing SQLite, job scheduler and filesystem contracts; no new distributed service is implied. Scheduling branches after safe media acceptance for original archives and after validated output commit for reports/exports; both converge on the same replica ledger. Local eviction is independent of semantic deletion and cannot bypass configured retention. Metadata, transcripts and thumbnails retained for remote-only browsing still follow configured classification and deletion rules.

## 20.7 Acceptance gates and delivery impact

**G-11 — Destinations round trip and storage control (new, unexecuted):**

1. Send an authorized session with image, video, audio, attached file and generated outputs to configured destinations; verify routing, exact account/path/privacy, remote IDs and independent statuses.
2. Interrupt network, force restart, expire credentials, exhaust quota, detach the external destination and change policy mid-job. Resume safely without duplicate logical uploads or local data loss; capture remains higher priority.
3. Restore the complete original bundle to another location, verify original hashes and structure, replay media timestamps/evidence, preserve corrections and rebuild indexes.
4. Upload only a YouTube viewing export, leave a multi-file archive incomplete or inject a checksum mismatch; Free local space must refuse to discard the sole original.
5. Enable a cache limit, pin a session, hold a playback/processing read, race eviction with a new job, and crash during eviction/rehydration. Preserve pins/active inputs, bound cache and recover truthful states.
6. Evict a verified original locally, then test metadata/transcript search, offline limitations, on-demand playback/evidence/reprocessing and full export; rehydrated originals must hash-match.
7. Exercise local eviction versus Delete everywhere versus Disconnect, then remote deletion/permission loss. Verify that only semantic deletion removes knowledge/replicas and missing originals are shown as degraded.
8. Configure a rule that forbids a destination/account for selected data, then attempt that route and generic auto-upload of every ambient class. Verify rejection before disclosure, including after settings change mid-job; allowed routes still resume and obey deletion.

**Decision/dependency trace:** D-08 changes DATA-01/02, NFR-09/10, LIB-01/02, JOB-01/02, PUB-01/03/04, AGENT-01/02 and DEL-01. Trace readers of file paths into the media resolver: playback, frame seeking, ASR/VLM reprocessing, bundle export, search/MCP links, backup/restore, caches, retention and support diagnostics. Offload is not complete if a direct local-path reader breaks after eviction. D-12 supersedes their edition framing; explicit authorization, account boundaries and deletion remain governing constraints.

**Delivery extension:** Phase 0 qualifies Drive archive/restore and YouTube visibility/processing. Phase 2 adds configured destinations and explicit manual space reclamation; automatic eviction follows a passing G-11 with approved cache/replica defaults. Phase 3 broadens qualified provider/data-policy integrations in the same app, not a new variant. Recollect is implemented from scratch; the platform stack and provider SDK choices remain open.

**Remaining choices:** initial external-folder/NAS support envelope, app-owned versus user-owned OAuth registration, exact provider scopes/quotas, cache budget/age, required original-replica count and verification freshness. These are scoped design choices, not invented user decisions. No media was uploaded or deleted, account connected or local app storage changed by this PRD amendment.
