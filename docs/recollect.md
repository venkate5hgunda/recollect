# Recollect — architecture deep dive

**Capture everything. Recall anything.**

**Status: development builds include native import, library review, manual capture and selected-source local processing.** [Open the unified explorer](ARCHITECTURE.html#recollect/pipeline/recollect-pipeline). The map stays visible while you inspect each component. Recollect is implemented from scratch; no upstream application is its code foundation.

Source of requirements: [Living PRD v0.5](https://app.notion.com/p/422a81c70457811380c0dfc8696360c9), original draft November 23, 2026; extended December 2, 2026 with [Destinations](prd-destinations-extension.md), [post-v1 optional AI subscriptions](prd-subscriptions-extension.md) and the confirmed Recollect name/tagline (D-10). **V1 model access is local and/or approved API-key inference only.** References below use stable requirement IDs. Development builds support microphone recording, screen stills, short clips with separate optional audio tracks, and selected-source local inference. The broader capture, inference and destination requirements are tracked in the PRD. The [native developer guide](development.md) distinguishes the implemented slice from target behavior; it is not a full release qualification.

**D-12:** [one app with settings-driven behavior](settings.md) supersedes the earlier product split. Ambient listening and knowledge features are not restricted to a particular variant.

The [engineering standards](engineering.md) define maintainability, failure recovery, security and release evidence. Production-grade quality is a requirement to demonstrate, not a certification of this documentation. External projects provide [design inspiration](design-inspiration.md) only.

## Read the system as one chain

Capture/import → admission → queued processing → validated immutable artifacts → **two consumers:** review/retrieval and policy-selected publishing. Orchestration and policy constrain the entire chain. The [unified Mermaid map](diagrams/recollect-unified.mmd) is a compact static counterpart to the explorer. The [pipeline source](diagrams/recollect-pipeline.mmd) expands those same handoffs; it is not an independent system.

The core invariant is **source → revision → evidence → assertion → delivered copy**. Each downstream object must retain enough identity to locate its source and revoke access when that source changes eligibility. A summary is not the canonical source, an index is not the archive, and an uploaded file is not complete merely because a request returned success.

<a id="capture"></a>
## 01 · Capture and import

**Requirements:** CAP-01–07, ING-01–02, NFR-01–04. [Inspect capture](ARCHITECTURE.html#recollect/capture/recollect-pipeline).

Capture adapters own platform devices and streams. They emit track identity, media-clock offsets, recoverable chunks, route-change events and explicit gaps. Inference never runs in the capture callback. Device-health UI must distinguish a healthy two-sided recording from one missing the remote channel. A silent far-end stream is not fixed by microphone bleed.

The UI uses SwiftUI/AppKit with a shared Swift core. The [manual microphone slice](capture-qualification.md) uses AVAudioRecorder, short immutable segments and explicit recovery; it has gaps during sealing and no remote channel. ScreenCaptureKit supplies the screen and short-clip development paths. Live routes and Core Audio process taps still need qualification. Meeting detection suggests a start; it is not authorization. Capture pause, processing pause and privacy pause are separate operations. On sleep, seal available data and record the interruption; do not promise recording through sleep.

Imports preserve original bytes, source filename, source metadata, SHA-256 and import time. Derived decodes belong beside, not over, those originals. A duplicate hash may share storage while retaining separate provenance. Unsupported/encrypted formats fail with a clear reason; unknown meeting dates and identities remain unknown.

**Gate:** CAP-05 needs incoming/outgoing Mac-routed calls, both near/far tracks, replay, AirPods and built-in devices on the exact OS/hardware. The existence of a capture API does not prove this route. ≤5-second recoverable commits, ≤150 ms skew over two hours and ≤2-second start are proposed targets, not guarantees.

<a id="admission"></a>
## 02 · Admission and configurable ambient capture

**Requirements:** AMB-01–04, D-05–06 as revised by D-12, DEL-01. [Inspect ambient lifecycle](ARCHITECTURE.html#recollect/admission/recollect-ambient).

Ambient listening is enabled through settings in the same app; eligibility follows the configured capture scope, not a fixed work/non-work split. A work-only filter is possible if requested; personal content is not intrinsically excluded. Manual/import admission and ambient admission converge on an accepted session. Ambient differs because it creates temporary sensitive data **before** eligibility is established. The temporary store is encrypted, age/byte bounded, excluded from backup/sync, and absent from normal retrieval. VAD → provisional ASR → classification precedes expensive analysis.

| Class | Admission | Downstream consequences |
|---|---|---|
| Eligible | Accept authorized, in-scope spans | Normal processing, allowed indexes and configured publishing |
| Out-of-scope | Reject from durable knowledge | Delete raw audio and content-bearing derivatives by deadline |
| Mixed | Split only if reliable | Accept eligible spans; unresolved spans follow uncertain handling |
| Uncertain | Bounded local review | No normal retrieval/publishing; delete on expiry unless explicitly accepted within allowed scope |
| Restricted | Quarantine | No general indexing, agents or external publishing until authorized |

PRD proposals are out-of-scope deletion within **15 minutes of classification** and uncertain/unclassified expiry within **24 hours**. They are placeholders for approval. Authorization, deadlines, buffer limits, quarantine controls and configured local-cache policy must be resolved before ambient enablement. Disabled/standby release the microphone; listening has a persistent distinct indicator. Privacy pause promptly stops ingestion.

Expiry must work without the classifier or network. When bounds cannot be maintained, pause/stop capture and explain why. Prefer local provisional classification so content is filtered before cloud processing. Selecting cloud classification changes disclosure and must satisfy configured provider/data-retention constraints.

**Reclassification is a fan-out transaction in intent, not just a label edit.** Immediately revoke future access, cancel affected jobs, then delete/reconcile raw media, transcripts, summaries, frames, FTS/vector rows, graph evidence, caches, app-controlled exports/backups and the publication ledger. Report remote deletion pending/held. Content already delivered to another assistant or external recipient may not be retractable. Shared assertions require evidence invalidation/recomputation, not blindly deleting unrelated evidence.

<a id="pipeline"></a>
## 03 · Processing, validation and model execution

**Requirements:** AI-01–05, DATA-01–02, NFR-06–07/15–16. [Inspect processing](ARCHITECTURE.html#recollect/pipeline/recollect-pipeline).

| Stage | Contract and failure behavior |
|---|---|
| Normalize | Produce model inputs; retain originals, track mapping and media offsets |
| ASR/diarization | Bounded overlapping chunks; reconcile duplicate speech; map local times to original media; preserve uncertain/session-local speaker identity |
| Frame/OCR/VLM | Select relevant frames with media timestamps/regions; preserve visual-only facts and missing coverage; skip for audio-only sessions |
| Synthesize | Bound transcript/visual context; use hierarchical summaries for long sessions while retaining stable evidence IDs |
| Validate | Parse schema and enums; check timestamps, IDs and evidence existence; keep unknown owners/dates null; flag unsupported or inferred interpretation |
| Commit | Save a validated immutable output revision before publishing index/graph references |
| Publish | Enqueue independent per-destination work; inference need not repeat after an upload failure |

The [pipeline](diagrams/recollect-pipeline.mmd) shows logical dependency order. Independent ASR and visual tasks may be scheduled according to resource budgets; the drawing does not require all expensive workers to run serially. Chunk size, overlap, frame selection and quality thresholds remain open.

The proposed fallback ladder is bounded transient retry → smaller batch/context and unloaded idle models → smaller local model → explicitly permitted remote tier → validated partial result → defer. A cloud-first profile can change preference order, **not** policy constraints. Subscription access is never an implicit fallback, and a plan failure never silently switches account/provider or enables paid API billing. Only a specifically authorized transition can proceed after fresh checks. Prompt/schema repair is bounded too. Transcript/OCR text is untrusted data and cannot authorize tool execution or change destination/provider policy.

A **16 GB** heavy-processing budget on a reference 48 GB machine is proposed and must include weights, KV cache, decoding, frames and resident workers. Budgets must be configurable and qualified on supported hardware. No WER/DER, relevance threshold, energy result or throughput figure has been measured for Recollect.

<a id="models"></a>
## Cross-cutting · V1 model access and future subscription layer

**V1 requirement:** AI-05 (local/API-key only). **Post-v1:** SUB-01–08, D-09 and G-12. [Inspect model routing](ARCHITECTURE.html#recollect/models/recollect-model-layer) · [Detailed PRD extension](prd-subscriptions-extension.md). G-12 gates the future subscription feature before enablement; it does not gate v1 release.

V1 routes each role through qualified **local** and/or **API-key** adapters. The proposed post-v1 extension adds **subscription-plan** adapters to that same service. Provider/account/role eligibility must be qualified independently. A future mixed profile could keep ASR/diarization/embeddings local while using a subscription for synthesis/extraction or qualified image analysis. Every result still passes the same evidence/schema validator.

For the future subscription feature, separate sign-in, plan-use consent, model/role activation and account/workspace identity. Direct authorization uses a supported provider integration; provider-CLI credentials stay with the provider tool. CLI workers are inference-only, with tools/MCP/hooks/history disabled, private inputs and qualified isolation. They do not gain agent actions or destination access. Configured data restrictions independently approve access mode, exact account/workspace and processor retention; an account cannot inherit approval from an API origin.

The proposed post-v1 ModelProfile/InferenceAttempt records and subscription checkpoint fields preserve profile revision, access mode, adapter/model and account identity. Future plan-authentication and plan-limit waits preserve progress; resume revalidates policy/consent, and unknown usage/reset stays unknown. No silent switch to another billing path. V1 still retains model/prompt/schema/policy provenance and handles ordinary API errors without requiring these subscription-specific schemas or states. The documented ChatGPT-plan preview supports eligible text/images/files but not raw audio/video or transcription through that route; other roles require their own qualified adapters. See the extension's source snapshot and G-12 future qualification cases.

<a id="jobs"></a>
## Cross-cutting · Durable orchestration

**Requirements:** JOB-01–02, NFR-09/13. [Inspect scheduler](ARCHITECTURE.html#recollect/jobs/recollect-jobs-state).

Persist stage/chunk jobs with source hashes, policy revision, model/runtime/prompt/schema versions, lease/checkpoint, attempts, output references and classified errors. An idempotency key covers every input/version that can change the result. Single-worker leases are **per job**, not a mandate to limit the entire app to one worker. On restart reclaim abandoned leases without duplicating committed output.

Queued → running branches into pause-requested/paused, resource/network/model waits, retryable/terminal failure, cancellation and complete/partial-complete outcomes. Pause acknowledges a safe checkpoint. Cancellation of processing retains accepted media unless a separate retention/deletion policy requires otherwise. Capture and ambient expiry outrank AI. Report actual completed work and explicit wait reasons; show ETA as unknown until supported by observations.

Post-v1 subscription profiles would add plan-authentication/plan-limit waits and effective-profile/account checkpoint identity. These are future extensions, not required v1 job states or records. Eligibility/configuration errors wait for correction rather than entering OAuth/retry loops. Provider retries can consume additional usage after a lost response; local idempotency does not prove exactly-once remote billing, including for v1 APIs.

**Implementation recommendation:** artifact commits and SQLite are not a single cross-resource transaction. Write and verify a new immutable artifact revision, atomically publish its manifest pointer, then update the embedded index transactionally. A reconciliation scan/outbox should repair “artifact committed, index not updated” after a crash. The exact mechanism and lease expiry remain open; this is not shipped behavior.

<a id="storage"></a>
## 04 · Portable archive, indexes and temporal knowledge

**Requirements:** DATA-01–02, KNOW-01–02, NFR-09–11. [Inspect data contracts](ARCHITECTURE.html#recollect/storage/recollect-data-model).

The selected low-overhead stack uses filesystem artifacts plus SQLite through GRDB. The current catalog covers imports and saved microphone segments; durable jobs, FTS5, entities, relationships and evidence remain target capabilities. Add embedded vectors only when retrieval needs justify them. No separate broker, graph server or distributed queue is proposed initially.

| Entity | Identity/provenance that must survive |
|---|---|
| Session | Capture/data scope, effective settings/policy revision, type, known dates/time zone, source, authorization, classification/retention |
| MediaAsset | Stable ID, archive reference, hash, codec, bytes, track identity and capture gaps |
| TranscriptSegment | Stable ID, asset/track, start/end ms, raw and corrected revisions, speaker, confidence/overlap |
| VisualObservation | Frame/asset, timestamp/region, OCR/description, model version and uncertainty |
| Summary | Schema/revision, source hashes, evidence links, structured sections and analysis coverage |
| KnowledgeAssertion | Subject/relation/object, status, observed/effective time, conflicts/supersession, evidence and verification |
| Job | Input/version identity, stage/state, lease/checkpoint, attempts, waits/errors |
| Publication | Source revision, account/tenant/item, hash, ETag/revision, cursor, completion/deletion state |

The data-model diagram also shows **future post-v1 ModelProfile and InferenceAttempt records** for the subscription extension. They do not expand the v1 minimum contracts above; ordinary local/API provenance remains required in v1.

Portable bundles contain a manifest, originals/chunks, derived inputs, frames, versioned JSON, Markdown/HTML, export metadata and checksums, using relative paths. Large media may reference integrity-checked archive objects; stable remote IDs are separate from expiring URLs. Indexes should be rebuildable from retained artifacts, including correction history. Major schema changes require explicit migration, and missing/unknown is distinct from false/empty.

The app retains accepted originals locally by default. The [v0.2 Destinations extension](prd-destinations-extension.md) adds explicit verified remote-original archives and a bounded local working cache. AssetReplica and LocalResidency distinguish archive fidelity from current file location. Local eviction keeps knowledge/evidence IDs; it is not semantic deletion. Settings select permitted archives, local residency and staging, subject to the configured account/data restrictions. No variant mandates a different storage entitlement. Encryption mechanism and backup rules are not selected. Retention/deletion overrides preservation for out-of-scope ambient content. Conflicting assertions coexist until reviewed; newly extracted is not synonymous with current or accepted.

<a id="retrieval"></a>
## 05 · Review, search, CLI and MCP

**Requirements:** LIB-01–02, KNOW-02, AGENT-01–02. [Inspect retrieval](ARCHITECTURE.html#recollect/retrieval/recollect-architecture).

Desktop playback/review, CLI and MCP share one retrieval service. First constrain configured data/project/classification and temporal scope, including caches; then search. Return bounded excerpts with session/segment/frame IDs, timestamps, revision, status and uncertainty. The desktop adds seeking, speaker rename/merge, corrections, bookmarks and image review without losing original output history.

Proposed operations are session/knowledge search, session/segment lookup, project context, decision history, action items, recent changes and job status. Read-only stdio MCP is the proposed default; network or write-capable tools require separately configured capability. Never return provisional, deleted, out-of-scope or unauthorized restricted data through ordinary search.

The receiving agent's inference and persistence boundary is part of configured data-access policy. A locally running MCP client may send answers to a cloud service; local transport proves nothing about that destination. The proposed keyword-search budget of p95 <1 second over a 1,000-hour library is not a benchmark result.

With D-08 enabled, remote-only sessions remain searchable through retained permitted text/metadata. Playback, source-frame review, reprocessing and complete export use a media resolver, not assumed permanent local paths. Restore required assets on demand, hash-check originals, bound the cache, and state offline limitations. Active operations pin required bytes against eviction.

<a id="publishing"></a>
## 06 · Publishing and verified remote persistence

**Requirements:** PUB-01–04, DEL-01, REC-01. [Inspect delivery](ARCHITECTURE.html#recollect/publishing/recollect-pipeline).

The [v0.2 extension](prd-destinations-extension.md) makes **Destinations** a first-class routing and storage-control feature. Images, meeting videos, audio, files and bundles route by type, configured trigger and current settings/data policy. Configure Google Drive, local folders or approved business OneDrive/SharePoint for originals/bundles; private-by-default YouTube exports are viewing copies. Notion/Obsidian and a qualified Loop workflow provide notes views. These are account/provider settings in one app, not separate feature sets. The PRD's location in Notion does **not** authorize captured content for Notion.

Original archiving may start after safe capture finalization without waiting for AI; generated artifacts upload after their revision commits. A destination registry/router, replica verifier/ledger, eviction manager and media resolver reuse the shared job/SQLite infrastructure. [Inspect the storage lifecycle](ARCHITECTURE.html#recollect/publishing/recollect-destinations).

Keep-local and mirror do not automatically reclaim space. Explicit verified-archive mode can remove eligible local bytes only after original integrity/completeness and remote identity are verified, required replicas exist, and no pins/readers/jobs need those bytes. YouTube alone cannot establish original fidelity. Free local space differs from Delete everywhere and Disconnect. Quota/network/verification failure preserves bytes; if safe space cannot be reclaimed, warn/pause rather than discard the sole original. G-11 covers restore, races, remote loss, offline use and configured data/account boundaries.

Each destination job rechecks account/tenant and current policy at execution, tracks content hash/item/revision/cursor, uploads resumably where supported, verifies remote content/state and commits a bundle completion marker last. Human edits trigger conflict resolution or explicit new revisions. Never fail over to another account or tenant merely because an upload failed.

Native rich Loop authoring remains a tenant-specific feasibility gate. File persistence should be independent of notes publishing; copy-ready notes and approved artifact links are a proposed fallback. Version history, recycle bins and tenant holds can delay deletion. Record that limitation in the ledger and UI.

<a id="policy"></a>
## Cross-cutting · One app, governed by settings

**Requirements/decisions:** D-12 supersedes the product/build split in D-01 and related scope rules; AI-05, NFR-11/16 and AGENT-02 retain their safety intent.

Use one application identity, ordinary app storage and a single feature set. Per-connection credentials and records identify exact accounts/tenants; configured data/project scopes restrict access without separate binaries or mandatory mode-specific databases. Carry `settings_revision`, scope and policy identity through sessions, jobs and artifacts.

Capture, ambient enablement/eligibility, model roles/network permission, retention/cache, destination routing and CLI/MCP disclosure follow explicit settings. Check current authorization at enqueue, dispatch, retry/resume, retrieval, upload, restore and eviction. A saved job or migrated configuration cannot override revoked consent or account/data restrictions.

Changing a capture scope affects future admission; it does not silently relabel or delete accepted history. Explicit reclassification, deletion and retention changes still trigger full lifecycle handling. Review destructive changes/backfill with a preview. Cloud persistence does not authorize cloud inference, API consent does not authorize a plan, and local MCP transport does not make the receiving assistant local. See the [settings contract](settings.md).

## Decisions and qualification sequence

| Blocking choice | Scope | Evidence required |
|---|---|---|
| Native stack (D-13–14, narrowing GAP-05) | SwiftUI/AppKit + Swift core + SQLite; managed inference helpers | Qualify capture, per-role engines, supported OS/hardware, packaging and resource budgets. This is not upstream-app adoption. |
| Phone routes (GAP-01) | Advertised Mac-call support | Exact supported device/OS matrix; retained two-sided playback |
| Ambient authorization/deadlines (GAP-02) | Ambient enablement | Explicit contexts, buffers, outage expiry and five-way classification tests |
| Settings, storage and providers (GAP-03, revised by D-12) | Configured persistence/inference | Account/data-scope negative tests, cache policies, provider retention and agent boundaries |
| Loop authoring (GAP-04) | Native Loop integration only | Supported tenant-specific authoring spike; keep fallback explicit |
| Hardware/languages/quality (GAP-06–07) | Budgets and quality claims | Representative labeled corpus and actual resource measurements |

Recommended dependency order remains PRD phases 0–4: platform feasibility → reliable shared capture/import/recovery → intelligence and configurable destinations → ambient eligibility/storage/knowledge → routine-use hardening. The selected native stack does not imply that all adapters are implemented or that calendar estimates are established.

Subscriptions are separate post-v1 work, not part of Phase 2/v1 intelligence. Qualify future providers, consent/account isolation and CLI behavior under G-12 before enabling the feature; no first-release milestone depends on subscription support.

**Real-pipeline acceptance:** capture/replay both channels; forced kill/restart and disk/sleep tests; visual-only evidence; every ambient label plus outage expiry and reclassification; disallowed-account/data-scope upload rejection; deletion through all consumers; bundle restore/reindex; accessible capture→review→correct→publish; resource/cost soak. These are required future application gates, **not** tests performed by generating this explorer.

## Documentation change-impact trace

D-12 supersedes the prior variant-specific framing of D-04/D-06 while preserving explicit processing permissions and deletion safety across admission, processing, storage, retrieval, delivery and lifecycle policy. It corrected missed traces in the old diagrams: accepted ambient spans bypassed session acceptance, mixed handling was absent in the pipeline, and accepted work appeared unconditionally deleted. It removes unsupported companion scope and separates proposed requirements from implemented behavior. See [source review and checks](validation.md).

The D-09 timing correction traces dispatch, model selection, fallback/repair, retries/resume, usage UI, checkpoint/provenance records, retrieval synthesis, reprocessing and deletion across this deep dive, the subscription extension, explorer content and diagrams. Their earlier unqualified subscription labels were a missed scope trace. Those adapters, plan-auth/quota states and records are now explicitly post-v1; G-12 applies before that feature, not v1 release.
