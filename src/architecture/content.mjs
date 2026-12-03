// Recollect target architecture. Proposals are not implemented application behavior.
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
    "status": "Planned · PRD v0.3",
    "description": "From-scratch Recollect design: one shared core, Personal and Work builds. V1 uses local and/or approved API inference; subscription access is post-v1.",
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
          "Live capture and imports meet at an accepted session. Imports preserve original bytes; normalization creates derived files rather than changing the original.",
          "Near-end microphone and far-end app audio are independent sources. They do not identify individual remote speakers. Record route changes and known gaps; do not hide missing channels.",
          "Capture has priority over decoding and model inference. Pause of capture releases ingestion; pause of processing preserves accepted media. Sleep seals available chunks and records a gap."
        ],
        "limits": [
          "CAP-05 Mac-routed phone calls remain unqualified. A phone-call preset must capture both sides without requiring screen video.",
          "≤5-second recoverable chunks and ≤150 ms two-hour skew are proposed acceptance targets, not measured guarantees. Platform choices and OS/device support remain open."
        ],
        "sources": [
          {
            "label": "Living PRD v0.3 · requirements and decisions",
            "href": "https://app.notion.com/p/422a81c70457811380c0dfc8696360c9"
          }
        ]
      },
      "admission": {
        "title": "Ambient speech is temporary until accepted",
        "diagrams": [
          "recollect-ambient",
          "recollect-pipeline"
        ],
        "input": "Authorized Work listening → bounded encrypted speech chunks → VAD and provisional ASR.",
        "output": "Accepted work spans join the normal session pipeline; other classes stay outside ordinary knowledge.",
        "body": [
          "Work → accept. Non-work → delete raw audio and content-bearing derivatives by deadline. Mixed → split reliable work spans; unresolved spans follow the uncertain path.",
          "Uncertain → bounded local review and expiry unless explicitly accepted. Restricted → quarantine, without general indexing, agent retrieval, or external publishing until authorized.",
          "Temporary buffers are excluded from backup/sync and normal search. Expiry runs even during model/network outages; reaching byte/age limits pauses capture.",
          "Reclassifying retained work as non-work revokes future retrieval immediately and fans out to media, derivatives, jobs, indexes, graph evidence, caches, exports and the publication ledger."
        ],
        "limits": [
          "15-minute non-work deletion and 24-hour uncertain expiry are PRD proposals awaiting approval.",
          "Ambient authorization, Work local-cache allowance and quarantine rules are unresolved. Local provisional classification is preferred, not a selected engine."
        ],
        "sources": [
          {
            "label": "Living PRD v0.3 · requirements and decisions",
            "href": "https://app.notion.com/p/422a81c70457811380c0dfc8696360c9"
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
        "input": "Accepted session + source hashes + edition/policy identity + chosen processing profile.",
        "output": "Validated immutable transcript, visual observations, summary and provenance revision.",
        "body": [
          "Normalize → chunked ASR/diarization → frame selection/OCR/VLM → hierarchical synthesis → schema/evidence validation → atomic artifact commit.",
          "Chunk-local timestamps must map back to media time; overlap is reconciled. Audio-only sessions skip visual analysis explicitly. Frame observations keep timestamps and source regions.",
          "Decisions, actions and questions cite stable segment/frame IDs. Unknown owners and dates stay null; missing evidence and inferred interpretations stay visible.",
          "V1 uses the role-aware model service for local and/or approved API-key inference only. Future post-v1 subscription adapters enable only qualified roles: text access does not imply ASR, video or embeddings.",
          "Fallback is bounded retry → smaller batches/context → smaller local model → explicitly permitted remote tier → validated partial output → defer. Post-v1 subscription failures likewise cannot silently change provider, account or billing; only an explicitly authorized transition may proceed."
        ],
        "limits": [
          "The platform stack, ASR/diarization engines, VLM and providers remain to be qualified for the from-scratch implementation. The sequential overview describes dependency flow, not a commitment to serialize every independent worker.",
          "16 GB heavy-processing budget on the 48 GB personal machine is proposed. Work budgets depend on unknown hardware."
        ],
        "sources": [
          {
            "label": "Living PRD v0.3 · requirements and decisions",
            "href": "https://app.notion.com/p/422a81c70457811380c0dfc8696360c9"
          },
          {
            "label": "Post-v1 AI subscriptions · SUB-01–08",
            "href": "prd-subscriptions-extension.md"
          }
        ]
      },
      "jobs": {
        "title": "Make slow work durable without blocking capture",
        "diagrams": [
          "recollect-jobs-state",
          "recollect-pipeline"
        ],
        "input": "Stage/chunk task keyed by inputs, policy, model/runtime, prompt and schema versions.",
        "output": "Checkpointed stage outputs, explicit wait/error reasons, or validated partial completion.",
        "body": [
          "Persist jobs in SQLite. A single-worker lease protects each job; it does not imply one worker for the whole application. Recover abandoned leases on restart.",
          "Pause requests reach a safe checkpoint. Wait states distinguish unavailable memory, network and models; bounded retries end in terminal failure when exhausted.",
          "Cancellation stops processing but keeps accepted media. Publication retries use their own jobs and never require re-transcription.",
          "Future post-v1 plan-authentication and plan-limit waits preserve checkpoints. Their profile/account/consent fields are future extensions, not required v1 states or records. Resume rechecks consent, edition, effective profile revision and account identity; unknown quota/reset stays unknown. V1 API credential/rate-limit failures still require explicit handling.",
          "A filesystem commit and SQLite index update are separate operations: commit immutable artifacts first, then reconcile index/graph references after a restart. This reconciliation approach is an implementation recommendation."
        ],
        "limits": [
          "Precise lease expiry, transactional outbox/reconciliation mechanism and resource admission implementation remain open.",
          "ETA is a measured range when there are observations; otherwise show unknown."
        ],
        "sources": [
          {
            "label": "Living PRD v0.3 · requirements and decisions",
            "href": "https://app.notion.com/p/422a81c70457811380c0dfc8696360c9"
          },
          {
            "label": "Post-v1 AI subscriptions · SUB-01–08",
            "href": "prd-subscriptions-extension.md"
          }
        ]
      },
      "models": {
        "title": "V1 local/API access; subscriptions post-v1",
        "diagrams": [
          "recollect-model-layer",
          "recollect-processing"
        ],
        "input": "Role request + bounded evidence + edition/classification + selected model profile and consent.",
        "output": "Normalized complete/partial result with usage, profile provenance and existing schema/evidence validation.",
        "body": [
          "V1 chooses qualified local/API-key adapters per role. The future post-v1 extension adds subscription-plan adapters; a future mixed profile could keep ASR/diarization/embeddings local and use a plan for synthesis or supported image analysis.",
          "Future provider adapters must be qualified independently for each account, model, role and supported integration method. Provider branding or subscription ownership alone does not establish capability or permission.",
          "For future subscription access, sign-in, plan-use approval, selected account/workspace, model and role activation are separate. API consent does not approve a subscription at the same hostname; Work checks exact account/access mode and retention.",
          "Future post-v1 adapters use supported direct authorization or a qualified provider CLI. CLI workers must be inference-only, with tools/MCP/hooks/history disabled, isolated request directories and content over stdin/private files.",
          "Future plan errors never silently enable paid API usage or switch provider/account. Checkpoint and wait for authentication/quota, or use only an exact explicitly authorized policy transition. Proposed post-v1 ModelProfile/InferenceAttempt records carry profile/access mode/account provenance; v1 retains its local/API model/prompt/schema/policy provenance."
        ],
        "limits": [
          "ChatGPT plan preview supports eligible text/image/file requests, not audio/video input or transcription on that route. Capability negotiation must reflect the actual selected adapter/model.",
          "G-12 qualifies provider eligibility, initial adapters, CLI versions, plan limits and Work approvals before enabling the future subscription feature. It is not a v1 release gate. Signing in does not prove zero provider retention."
        ],
        "sources": [
          {
            "label": "Living PRD v0.3 · requirements and decisions",
            "href": "https://app.notion.com/p/422a81c70457811380c0dfc8696360c9"
          },
          {
            "label": "Post-v1 AI subscriptions · SUB-01–08",
            "href": "prd-subscriptions-extension.md"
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
          "SQLite holds session metadata, jobs, FTS5, entities, relationships and evidence. Add an embedded vector index only when needed; no separate graph server or distributed broker is proposed initially.",
          "Knowledge assertions preserve proposed/accepted/rejected/superseded status, observed/effective time, conflicting assertions and source evidence. Corrections are revision overlays, not silent source replacement.",
          "D-08 adds opted-in verified remote original archives and a bounded local cache. Local eviction preserves asset/evidence IDs; playback, frames, reprocessing and export resolve originals through a hash-checking media resolver.",
          "Pins and active jobs/readers prevent eviction. A YouTube viewing copy is not a restorable original; interrupted/incomplete archives cannot justify freeing the last recoverable bytes.",
          "Personal defaults to local retention until a storage policy is enabled. Work may allow a managed local archive or only approved encrypted staging; that entitlement has not been decided."
        ],
        "limits": [
          "Encryption mechanism, migration formats and Work backup/deletion rules are architecture choices still open.",
          "Free local space is not Delete everywhere or Disconnect. Actual deletion includes app-controlled replicas; remote holds/failures must remain visible."
        ],
        "sources": [
          {
            "label": "Living PRD v0.3 · requirements and decisions",
            "href": "https://app.notion.com/p/422a81c70457811380c0dfc8696360c9"
          },
          {
            "label": "Destinations extension · DST-01–10",
            "href": "prd-destinations-extension.md"
          }
        ]
      },
      "retrieval": {
        "title": "One scoped retrieval service for every interface",
        "diagrams": [
          "recollect-data-model",
          "recollect-architecture"
        ],
        "input": "Edition/project/classification scope + phrase, entity, temporal or semantic query.",
        "output": "Bounded excerpts with source IDs, media timestamps, output revision, status and uncertainty.",
        "body": [
          "Desktop review, CLI and MCP call the same retrieval service. Apply scope before searching indexes/caches, not after assembling an answer.",
          "Core supports keyword search; Work adds hybrid retrieval and project/decision history. An assertion is not current merely because it was recently extracted.",
          "Read-only local stdio MCP is proposed by default. Search sessions/knowledge, get source segments, project context, decision history, actions and job status use bounded contracts.",
          "Remote-only sessions retain allowed metadata/text for search. Media reads use the resolver and bounded cache; offline UI distinguishes unavailable originals from readable transcripts. Rehydration checks original hashes.",
          "Temporary ambient, deleted, non-work and unauthorized restricted material must never enter ordinary results. Revocation applies to future requests even when a cache exists."
        ],
        "limits": [
          "A local MCP connection does not prove that the receiving assistant processes or stores data locally. Work client/provider policies must also match.",
          "Search p95 <1 second on a 1,000-hour keyword library is an unmeasured proposal."
        ],
        "sources": [
          {
            "label": "Living PRD v0.3 · requirements and decisions",
            "href": "https://app.notion.com/p/422a81c70457811380c0dfc8696360c9"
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
          "Destinations route images, videos, audio, files and bundles by type, edition and configured trigger. Select originals, exports or both; show the actual account/folder/channel and bytes before enabling automation.",
          "Personal: Google Drive/file destinations preserve original bytes and bundle structure; private-by-default YouTube holds meeting-video viewing exports. Notion/Obsidian remain notes views.",
          "Work: approved business OneDrive/SharePoint files plus a Loop-oriented notes workflow. Failure must never redirect into a personal account or publisher.",
          "Track stable remote IDs, ETags/revisions, resumable uploads and hashes. A multi-file archive completes only after its object set and completion marker verify. Original archiving can start after safe finalization without waiting for AI; later outputs get their own revisions.",
          "Explicitly enabled storage rules may evict verified originals locally into remote-only state, with pins and active readers/jobs protected. Restore on demand and hash-check before use. YouTube success alone never authorizes automatic original eviction.",
          "Detect newer human edits rather than overwrite them. Retry delivery independently of inference; deletion failures and remote retention holds remain visible."
        ],
        "limits": [
          "Rich native Loop authoring is a tenant-specific feasibility gate. Copy-ready notes and Work artifact links are a proposed fallback, not a proven API integration.",
          "Cache limits, required replica counts and verification freshness remain open. Cross-device companion sync is not adopted Recollect scope."
        ],
        "sources": [
          {
            "label": "Living PRD v0.3 · requirements and decisions",
            "href": "https://app.notion.com/p/422a81c70457811380c0dfc8696360c9"
          },
          {
            "label": "Destinations extension · DST-01–10",
            "href": "prd-destinations-extension.md"
          }
        ]
      },
      "policy": {
        "title": "Two editions, one core, enforced at every boundary",
        "diagrams": [
          "recollect-ambient",
          "recollect-architecture"
        ],
        "input": "Build profile + runtime configuration + session classification + user authorization.",
        "output": "Permitted capabilities, provider routes, identity, storage, retention and agent access.",
        "body": [
          "D-04 supersedes the earlier completely offline Work decision. Internet/cloud processing is allowed only through configured Work-permitted providers; persistence remains Work-governed.",
          "Separate app IDs, directories, databases, Keychain namespaces, OAuth accounts and export ledgers. Carry edition/policy identity in every session/job and recheck at execution time.",
          "Work rejects personal publishers and account paths. A migrated config, crafted job or fallback cannot bypass the boundary. Prompt/OCR content is evidence, not authority to invoke tools.",
          "Policy spans capture, admission, inference, artifact storage, indexes, retrieval, publishing, logs, caches and backups. A label change is a lifecycle event, not just a metadata edit."
        ],
        "limits": [
          "Open blockers: platform-stack qualification, phone-call qualification, ambient authorization/deadlines, Work tenant/cache/provider retention.",
          "Post-v1 subscription approval is separate from API-origin approval. A personal plan or unqualified CLI auth context cannot inherit Work permission; see SUB-07.",
          "Keep proposed numerical budgets visibly separate from confirmed requirements and measured results."
        ],
        "sources": [
          {
            "label": "Living PRD v0.3 · requirements and decisions",
            "href": "https://app.notion.com/p/422a81c70457811380c0dfc8696360c9"
          },
          {
            "label": "Post-v1 AI subscriptions · SUB-01–08",
            "href": "prd-subscriptions-extension.md"
          }
        ]
      }
    }
  }
};

export const diagramTitles = {
  "recollect-architecture": "Shared core & edition boundaries",
  "recollect-pipeline": "Capture → evidence → delivery",
  "recollect-processing": "Processing stages",
  "recollect-destinations": "Destinations & storage lifecycle",
  "recollect-model-layer": "Model layer · v1 local/API · post-v1 plans",
  "recollect-jobs-state": "Job lifecycle",
  "recollect-ambient": "Ambient admission & deletion",
  "recollect-data-model": "Evidence & revision contracts",
  "recollect-unified": "Unified responsibility map"
};
