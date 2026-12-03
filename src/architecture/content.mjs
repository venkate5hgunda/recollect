// Recollect target architecture and explicit implementation boundaries.
export const components = [
  {
    "id": "capture",
    "label": "Capture & import",
    "short": "Screen · microphone · remote audio",
    "number": "01",
    "color": "blue"
  },
  {
    "id": "admission",
    "label": "Admission & ambient",
    "short": "Accept only eligible evidence",
    "number": "02",
    "color": "cyan"
  },
  {
    "id": "pipeline",
    "label": "Process & validate",
    "short": "Speech + vision → cited records",
    "number": "03",
    "color": "green"
  },
  {
    "id": "storage",
    "label": "Archive & knowledge",
    "short": "Media · revisions · indexes",
    "number": "04",
    "color": "purple"
  },
  {
    "id": "retrieval",
    "label": "Review & retrieve",
    "short": "Desktop · CLI · MCP",
    "number": "05",
    "color": "amber"
  },
  {
    "id": "publishing",
    "label": "Destinations & publish",
    "short": "Archive · viewing copy · offload",
    "number": "06",
    "color": "rose"
  },
  {
    "id": "jobs",
    "label": "Durable orchestration",
    "short": "Leases · checkpoints · recovery",
    "number": "↳",
    "color": "green"
  },
  {
    "id": "models",
    "label": "Model layer",
    "short": "V1 local/API · plans post-v1",
    "number": "↳",
    "color": "cyan"
  },
  {
    "id": "policy",
    "label": "Policy & lifecycle",
    "short": "Identity · providers · retention",
    "number": "↳",
    "color": "purple"
  }
];

export const lenses = {
  "recollect": {
    "label": "Recollect",
    "status": "Target architecture · PRD v0.5",
    "description": "One Recollect app, native on macOS: SwiftUI/AppKit, shared Swift services and SQLite. Local import/library/review and a microphone-only manual recorder are implemented; device qualification, screen/remote audio, inference and integrations remain open. Subscriptions remain post-v1.",
    "overview": "recollect-architecture",
    "page": "recollect.md",
    "topics": {
      "capture": {
        "title": "Preserve the source before spending intelligence",
        "diagrams": [
          "recollect-pipeline"
        ],
        "input": "Selected window/display, microphone, system/app audio, or imported media.",
        "output": "Recoverable chunks, track identity, monotonic/media timestamps, source hashes and capture-health events.",
        "body": [
          "The native development slice imports/reviews originals and records microphone-only CAF segments with explicit start/pause/stop and pending-audio recovery. Sealing introduces gaps; offsets describe preparation time, not qualified synchronization. Screen/remote audio and two-sided meeting/call routes remain unavailable or unqualified. Imports preserve original bytes; normalization must create derived files.",
          "Near-end microphone and far-end app audio are independent sources. They do not identify individual remote speakers. Record route changes and known gaps; do not hide missing channels.",
          "Capture has priority over decoding and model inference. Pause of capture releases ingestion; pause of processing preserves accepted media. Sleep seals available chunks and records a gap."
        ],
        "limits": [
          "CAP-05 Mac-routed phone calls remain unqualified. A phone-call preset must capture both sides without requiring screen video.",
          "≤5-second recoverable chunks and ≤150 ms two-hour skew are proposed acceptance targets, not measured guarantees. Platform choices and OS/device support remain open."
        ],
        "sources": [
          {
            "label": "Living PRD v0.5 · requirements and decisions",
            "href": "https://app.notion.com/p/422a81c70457811380c0dfc8696360c9"
          },
          {
            "label": "One app · settings and behavior · D-12",
            "href": "settings.md"
          },
          {
            "label": "Native stack and developer guide",
            "href": "development.md"
          }
        ]
      },
      "admission": {
        "title": "Ambient capture follows configured scope",
        "diagrams": [
          "recollect-ambient",
          "recollect-pipeline"
        ],
        "input": "Enabled, authorized ambient listening → bounded encrypted speech chunks → VAD and provisional ASR.",
        "output": "Eligible spans join the normal session pipeline; excluded, uncertain and restricted content stays outside ordinary knowledge.",
        "body": [
          "One app exposes ambient enablement and capture-scope settings. Authorization and a visible listening indicator are required; no product variant enables this feature.",
          "Eligible → accept. Out-of-scope → delete raw audio and content-bearing derivatives by deadline. Mixed → split reliable eligible spans; unresolved spans follow the uncertain path.",
          "Uncertain → bounded local review and expiry unless explicitly accepted within allowed scope. Restricted → quarantine, without general indexing, agent retrieval or external publishing until authorized.",
          "Temporary buffers are excluded from backup/sync and normal search. Expiry runs even during model/network outages; reaching byte/age limits pauses capture.",
          "Explicit reclassification to out-of-scope revokes future retrieval and fans out to media, derivatives, jobs, indexes, graph evidence, caches, exports and the publication ledger. Changing a filter alone does not silently rewrite history."
        ],
        "limits": [
          "15-minute out-of-scope deletion and 24-hour uncertain expiry are proposals awaiting approval, not confirmed defaults.",
          "Listening authorization, scope definitions, buffer bounds, quarantine controls and local-cache policies must be qualified. Local provisional classification is preferred, not a selected engine."
        ],
        "sources": [
          {
            "label": "Living PRD v0.5 · requirements and decisions",
            "href": "https://app.notion.com/p/422a81c70457811380c0dfc8696360c9"
          },
          {
            "label": "One app · settings and behavior · D-12",
            "href": "settings.md"
          },
          {
            "label": "Native stack and developer guide",
            "href": "development.md"
          }
        ]
      },
      "pipeline": {
        "title": "Turn media into verifiable, revisioned records",
        "diagrams": [
          "recollect-processing",
          "recollect-model-layer",
          "recollect-pipeline"
        ],
        "input": "Accepted session + source hashes + effective settings/policy revision + chosen processing configuration.",
        "output": "Validated immutable transcript, visual observations, summary and provenance revision.",
        "body": [
          "Normalize → chunked ASR/diarization → frame selection/OCR/VLM → hierarchical synthesis → schema/evidence validation → atomic artifact commit.",
          "Chunk-local timestamps must map back to media time; overlap is reconciled. Audio-only sessions skip visual analysis explicitly. Frame observations keep timestamps and source regions.",
          "Decisions, actions and questions cite stable segment/frame IDs. Unknown owners and dates stay null; missing evidence and inferred interpretations stay visible.",
          "V1 uses the role-aware model service for local and/or approved API-key inference only. Future post-v1 subscription adapters enable only qualified roles: text access does not imply ASR, video or embeddings.",
          "Fallback is bounded retry → smaller batches/context → smaller local model → explicitly permitted remote tier → validated partial output → defer. Post-v1 subscription failures likewise cannot silently change provider, account or billing; only an explicitly authorized transition may proceed."
        ],
        "limits": [
          "SwiftUI/AppKit and a shared Swift core are selected. ASR/diarization, vision, provider adapters and capture support remain to be qualified. The sequential overview describes dependency flow, not a commitment to serialize every independent worker.",
          "A 16 GB heavy-processing budget on a reference 48 GB machine is proposed; resource limits must be configurable and measured on supported hardware."
        ],
        "sources": [
          {
            "label": "Living PRD v0.5 · requirements and decisions",
            "href": "https://app.notion.com/p/422a81c70457811380c0dfc8696360c9"
          },
          {
            "label": "Post-v1 AI subscriptions · SUB-01–08",
            "href": "prd-subscriptions-extension.md"
          },
          {
            "label": "One app · settings and behavior · D-12",
            "href": "settings.md"
          },
          {
            "label": "Native stack and developer guide",
            "href": "development.md"
          }
        ]
      },
      "jobs": {
        "title": "Make slow work durable without blocking capture",
        "diagrams": [
          "recollect-jobs-state",
          "recollect-pipeline"
        ],
        "input": "Stage/chunk task keyed by inputs, effective settings/policy, model/runtime, prompt and schema versions.",
        "output": "Checkpointed stage outputs, explicit wait/error reasons, or validated partial completion.",
        "body": [
          "Persist jobs in SQLite. A single-worker lease protects each job; it does not imply one worker for the whole application. Recover abandoned leases on restart.",
          "Pause requests reach a safe checkpoint. Wait states distinguish unavailable memory, network and models; bounded retries end in terminal failure when exhausted.",
          "Cancellation stops processing but keeps accepted media. Publication retries use their own jobs and never require re-transcription.",
          "Future post-v1 plan-authentication and plan-limit waits preserve checkpoints. Their profile/account/consent fields are future extensions, not required v1 states or records. Resume rechecks consent, configured data scope, effective settings/profile revision and account identity; unknown quota/reset stays unknown. V1 API credential/rate-limit failures still require explicit handling.",
          "A filesystem commit and SQLite index update are separate operations: commit immutable artifacts first, then reconcile index/graph references after a restart. This reconciliation approach is an implementation recommendation.",
          "Queued work rechecks current settings and permissions on dispatch/resume; a saved configuration snapshot cannot override a later revocation. Settings changes do not silently reclassify accepted history."
        ],
        "limits": [
          "Precise lease expiry, transactional outbox/reconciliation mechanism and resource admission implementation remain open.",
          "ETA is a measured range when there are observations; otherwise show unknown."
        ],
        "sources": [
          {
            "label": "Living PRD v0.5 · requirements and decisions",
            "href": "https://app.notion.com/p/422a81c70457811380c0dfc8696360c9"
          },
          {
            "label": "Post-v1 AI subscriptions · SUB-01–08",
            "href": "prd-subscriptions-extension.md"
          },
          {
            "label": "One app · settings and behavior · D-12",
            "href": "settings.md"
          },
          {
            "label": "Native stack and developer guide",
            "href": "development.md"
          }
        ]
      },
      "models": {
        "title": "V1 local/API access; subscriptions post-v1",
        "diagrams": [
          "recollect-model-layer",
          "recollect-processing"
        ],
        "input": "Role request + bounded evidence + allowed data scope/classification + effective settings and selected model consent.",
        "output": "Normalized complete/partial result with usage, profile provenance and existing schema/evidence validation.",
        "body": [
          "V1 will route roles through local/API-key adapters. The initial local-LLM direction is an on-demand llama.cpp helper with memory limits and idle unloading; no model runtime is implemented yet. Speech, vision and embedding adapters need separate qualification. Subscription adapters remain post-v1.",
          "Future provider adapters must be qualified independently for each account, model, role and supported integration method. Provider branding or subscription ownership alone does not establish capability or permission.",
          "For future subscription access, sign-in, plan-use approval, selected account/workspace, model and role activation are separate. API consent does not approve a subscription at the same hostname; configured data restrictions check the exact account/access mode and processor retention.",
          "Future post-v1 adapters use supported direct authorization or a qualified provider CLI. CLI workers must be inference-only, with tools/MCP/hooks/history disabled, isolated request directories and content over stdin/private files.",
          "Future plan errors never silently enable paid API usage or switch provider/account. Checkpoint and wait for authentication/quota, or use only an exact explicitly authorized policy transition. Proposed post-v1 ModelProfile/InferenceAttempt records carry profile/access mode/account provenance; v1 retains its local/API model/prompt/schema/policy provenance."
        ],
        "limits": [
          "ChatGPT plan preview supports eligible text/image/file requests, not audio/video input or transcription on that route. Capability negotiation must reflect the actual selected adapter/model.",
          "G-12 qualifies provider eligibility, initial adapters, CLI versions, plan limits and configured data/account approvals before enabling the future subscription feature. It is not a v1 release gate. Signing in does not prove zero provider retention."
        ],
        "sources": [
          {
            "label": "Living PRD v0.5 · requirements and decisions",
            "href": "https://app.notion.com/p/422a81c70457811380c0dfc8696360c9"
          },
          {
            "label": "Post-v1 AI subscriptions · SUB-01–08",
            "href": "prd-subscriptions-extension.md"
          },
          {
            "label": "One app · settings and behavior · D-12",
            "href": "settings.md"
          },
          {
            "label": "Native stack and developer guide",
            "href": "development.md"
          }
        ]
      },
      "storage": {
        "title": "Keep portable truth separate from local residency",
        "diagrams": [
          "recollect-data-model",
          "recollect-destinations",
          "recollect-architecture"
        ],
        "input": "Immutable accepted media and validated output revisions with source and policy identity.",
        "output": "Portable session bundle + embedded metadata/jobs/search/evidence store.",
        "body": [
          "Filesystem artifacts hold originals/chunks, frames, transcript and summary revisions, JSON, Markdown/HTML and checksums. Relative paths and stable evidence IDs make bundles movable.",
          "SQLite through GRDB catalogs imported sessions in the first implementation. The target adds jobs, FTS5, entities, relationships and evidence. Embedded vector indexing follows a qualified need; no separate graph server or distributed broker is proposed initially.",
          "Knowledge assertions preserve proposed/accepted/rejected/superseded status, observed/effective time, conflicting assertions and source evidence. Corrections are revision overlays, not silent source replacement.",
          "D-08 adds opted-in verified remote original archives and a bounded local cache. Local eviction preserves asset/evidence IDs; playback, frames, reprocessing and export resolve originals through a hash-checking media resolver.",
          "Pins and active jobs/readers prevent eviction. A YouTube viewing copy is not a restorable original; interrupted/incomplete archives cannot justify freeing the last recoverable bytes.",
          "Accepted originals default to local retention until an explicit storage policy is enabled. Settings govern verified archives, encrypted staging, cache bounds and applicable account/data restrictions in the same app."
        ],
        "limits": [
          "Encryption mechanism, migration formats and backup/deletion controls remain to be qualified against configured requirements.",
          "Free local space is not Delete everywhere or Disconnect. Actual deletion includes app-controlled replicas; remote holds/failures must remain visible."
        ],
        "sources": [
          {
            "label": "Living PRD v0.5 · requirements and decisions",
            "href": "https://app.notion.com/p/422a81c70457811380c0dfc8696360c9"
          },
          {
            "label": "Destinations extension · DST-01–10",
            "href": "prd-destinations-extension.md"
          },
          {
            "label": "One app · settings and behavior · D-12",
            "href": "settings.md"
          },
          {
            "label": "Native stack and developer guide",
            "href": "development.md"
          }
        ]
      },
      "retrieval": {
        "title": "One scoped retrieval service for every interface",
        "diagrams": [
          "recollect-data-model",
          "recollect-architecture"
        ],
        "input": "Allowed project/data/classification scope + phrase, entity, temporal or semantic query.",
        "output": "Bounded excerpts with source IDs, media timestamps, output revision, status and uncertainty.",
        "body": [
          "The native SwiftUI/AppKit library currently imports, filters filenames and reviews integrity-checked originals. Target desktop review, CLI and MCP share governed retrieval services; current project/data/classification restrictions must precede index/cache access.",
          "Keyword and hybrid retrieval, project context and decision history belong to the same application; settings control their use. An assertion is not current merely because it was recently extracted.",
          "Read-only local stdio MCP is proposed by default. Search sessions/knowledge, get source segments, project context, decision history, actions and job status use bounded contracts.",
          "Remote-only sessions retain allowed metadata/text for search. Media reads use the resolver and bounded cache; offline UI distinguishes unavailable originals from readable transcripts. Rehydration checks original hashes.",
          "Temporary ambient, deleted, out-of-scope and unauthorized restricted material must never enter ordinary results. Revocation applies to future requests even when a cache exists."
        ],
        "limits": [
          "A local MCP connection does not prove that the receiving assistant processes or stores data locally. Configured client/provider permissions and data-disclosure restrictions must also match.",
          "Search p95 <1 second on a 1,000-hour keyword library is an unmeasured proposal."
        ],
        "sources": [
          {
            "label": "Living PRD v0.5 · requirements and decisions",
            "href": "https://app.notion.com/p/422a81c70457811380c0dfc8696360c9"
          },
          {
            "label": "One app · settings and behavior · D-12",
            "href": "settings.md"
          },
          {
            "label": "Native stack and developer guide",
            "href": "development.md"
          }
        ]
      },
      "publishing": {
        "title": "Route artifacts, verify archives, control local space",
        "diagrams": [
          "recollect-destinations",
          "recollect-pipeline",
          "recollect-architecture"
        ],
        "input": "Closed accepted originals or validated output revision + approved identity + destination policy.",
        "output": "Per-artifact replicas, verified original archives, viewing links and optional eligible local eviction.",
        "body": [
          "Destinations route images, videos, audio, files and bundles by artifact type, configured scope and trigger. Select originals, exports or both; show the actual account/folder/channel and bytes before enabling automation.",
          "Configure Google Drive, local/file or approved business OneDrive/SharePoint archives; use private-by-default YouTube for meeting-video viewing exports. Provider/account availability follows settings and qualification, not app variants.",
          "Notion/Obsidian and a qualified Loop workflow provide notes views. Data/account rules may restrict any destination; failure never redirects into a different account, tenant or publisher without explicit authorization.",
          "Track stable remote IDs, ETags/revisions, resumable uploads and hashes. A multi-file archive completes only after its object set and completion marker verify. Original archiving can start after safe finalization without waiting for AI; later outputs get their own revisions.",
          "Explicitly enabled storage rules may evict verified originals locally into remote-only state, with pins and active readers/jobs protected. Restore on demand and hash-check before use. YouTube success alone never authorizes automatic original eviction.",
          "Detect newer human edits rather than overwrite them. Retry delivery independently of inference; deletion failures and remote retention holds remain visible."
        ],
        "limits": [
          "Rich native Loop authoring is a tenant-specific feasibility gate. Copy-ready notes and approved artifact links are a proposed fallback, not a proven API integration.",
          "Cache limits, required replica counts and verification freshness remain open. Cross-device companion sync is not adopted Recollect scope."
        ],
        "sources": [
          {
            "label": "Living PRD v0.5 · requirements and decisions",
            "href": "https://app.notion.com/p/422a81c70457811380c0dfc8696360c9"
          },
          {
            "label": "Destinations extension · DST-01–10",
            "href": "prd-destinations-extension.md"
          },
          {
            "label": "One app · settings and behavior · D-12",
            "href": "settings.md"
          },
          {
            "label": "Native stack and developer guide",
            "href": "development.md"
          }
        ]
      },
      "policy": {
        "title": "One app, settings enforced at every boundary",
        "diagrams": [
          "recollect-ambient",
          "recollect-architecture"
        ],
        "input": "Current settings revision + configured capture/data scope + classification + account permissions + authorization.",
        "output": "Permitted capture, model routes, account/destination access, retention, local residency and retrieval behavior.",
        "body": [
          "D-12 supersedes the separate-build and feature-split decisions. One application identity and feature set use settings for ambient listening, models, destinations, knowledge, storage and agent access.",
          "Use one application identity and ordinary app storage. Credential and destination records still identify the exact account/tenant; carry settings/policy revision and data scope through sessions, jobs and artifacts.",
          "Configure local-only or approved remote processing independently of storage routes. Cloud storage does not approve cloud inference; API-origin consent does not approve subscription access.",
          "Enforce current settings and authorization at enqueue, execution, retry/resume, retrieval, publishing, restore and eviction. Crafted jobs, migrated configuration or a fallback cannot bypass data/account restrictions.",
          "Explicit reclassification/deletion fans out across every consumer. A capture-scope change alone does not silently reclassify history. Prompt/OCR content is evidence, not authority to change settings or invoke tools."
        ],
        "limits": [
          "Open blockers: capture/device support including phone calls, ambient authorization and expiry, account/provider retention, encryption, distribution security and storage-policy safety.",
          "Post-v1 subscription access needs independent account, data-scope and CLI approval under SUB-07; no connection inherits authorization merely because the provider is already configured.",
          "One feature set does not imply that every provider is implemented, all permissions are granted, or subscriptions move into v1. Proposed budgets remain separate from measured results."
        ],
        "sources": [
          {
            "label": "Living PRD v0.5 · requirements and decisions",
            "href": "https://app.notion.com/p/422a81c70457811380c0dfc8696360c9"
          },
          {
            "label": "Post-v1 AI subscriptions · SUB-01–08",
            "href": "prd-subscriptions-extension.md"
          },
          {
            "label": "One app · settings and behavior · D-12",
            "href": "settings.md"
          },
          {
            "label": "Native stack and developer guide",
            "href": "development.md"
          }
        ]
      }
    }
  }
};

export const diagramTitles = {
  "recollect-architecture": "Application core & settings boundaries",
  "recollect-pipeline": "Capture → evidence → delivery",
  "recollect-processing": "Processing stages",
  "recollect-destinations": "Destinations & storage lifecycle",
  "recollect-model-layer": "Model layer · v1 local/API · post-v1 plans",
  "recollect-jobs-state": "Job lifecycle",
  "recollect-ambient": "Ambient admission & deletion",
  "recollect-data-model": "Evidence & revision contracts",
  "recollect-unified": "Unified responsibility map"
};
