# Engineering direction and quality gates

## D-11 · Decision: independent implementation

Recollect will be designed and implemented **from scratch**, not forked from or assembled
from AutoDoc, LokalBot or CaptureMann. Their public features may inform product ideas;
the [short attribution page](design-inspiration.md) records that distinction.
No upstream application source or submodules belong in Recollect's build.
This replaces the earlier upstream-foundation evaluation. The [selected native stack](development.md)
uses SwiftUI/AppKit, shared Swift services and SQLite. Capture and per-role model/provider
choices still require focused feasibility evidence.

**Production-grade quality and low maintenance are requirements, not achieved status.**
The repository implements a first native local import/library/review slice and documentation
tooling, plus a microphone-only development recorder. Capture/device qualification, provider
adapters and complete application release qualification remain open.

## Smallest architecture that meets the contracts

- Start with a modular application/shared core, not independently deployed microservices.
  Use filesystem artifacts and SQLite jobs/metadata; add infrastructure only for a measured
  need. Do not invent a plugin framework for hypothetical integrations.
- Separate capture/admission, processing, storage, retrieval, destinations and policy.
  UI, CLI and MCP call the same governed services rather than reimplementing rules.
- Put platform devices, model execution and remote providers behind narrow typed contracts.
  Secrets and SDK-specific payloads must not leak into domain schemas or portable artifacts.
- D-12 specifies one application and feature set, with [settings-driven behavior](settings.md).
  Isolate per-connection credentials and enforce configured data/account restrictions; do not
  reintroduce build variants or hard-coded feature tiers through named modes.
- Bound queues, buffers, caches, retries, concurrency and timeouts. Capture health and
  privacy expiry must not wait for AI or successful remote delivery.
- Use stable IDs, explicit units/time bases, versioned schemas and classified errors.
  Unknown, partial, unavailable and deleted are distinct states, not empty success values.

## Reliability and data safety

Accepted originals are immutable unless an explicit deletion/retention rule applies.
Derived revisions retain source hashes and evidence IDs. Publish durable artifacts before
index references, reconcile interrupted commits, and make recovery/retry idempotent.
Migrations need fixture tests, compatibility rules and an explicit recovery path; do not
promise rollback after an irreversible migration without evidence.

Verify complete restorable originals before eviction. Active readers, jobs and user pins
protect required bytes. Rehydration checks hashes. Remote loss and retention holds remain
visible; an upload acknowledgment or viewing transcode is not proof of recoverability.

## Security and privacy by construction

Validate authorization, current settings/data scope, classification, account and destination both when enqueueing
and executing work. Fail closed when policy cannot be established. Reclassification/deletion
must reach originals, derivatives, jobs, indexes, graph evidence, caches and remote replicas.
Expiry must run during network/model outages. Provider processing permission is separate
from storage permission and permission to deliver context to an external assistant.

Keep credentials in platform-approved secret storage. Diagnostics report safe identifiers,
stage, duration, byte counts and classified failures—not transcript content, tokens or prompts.
Treat imported media, OCR/transcript text and remote responses as untrusted input.

## Evidence required before release

| Area | Required evidence |
|---|---|
| Contracts | Policy, evidence, routing, state-machine and explicit unknown/partial unit tests |
| Persistence | Real filesystem/SQLite integration, migration fixtures, crash reconciliation and restore/reindex tests |
| Capture | Supported OS/device matrix, near/far replay, route changes, sleep, permission loss and interrupted writes |
| Recovery | Kill/restart, low disk, corrupt input, resource pressure, network loss, expired credentials and bounded retries |
| Destinations | Correct account/visibility, interrupted uploads, hash round trip, eviction/read races and remote loss |
| Privacy | Negative tenant/classification tests, outage expiry and deletion through every dependent consumer |
| UX/accessibility | Keyboard, focus, screen-reader semantics and capture → review → correction → delivery flows |
| Operations | Measured resource/quality budgets, safe diagnostics, reproducible packaging, signing/update and recovery checks |

V1 covers qualified local/API model access. Subscription consent, plan-auth and quota recovery
are **post-v1**, behind [G-12](prd-subscriptions-extension.md#216-acceptance-gate-and-dependency-trace).
Passing documentation checks does not satisfy these application release gates.

## Keep maintenance proportional

Prefer supported platform APIs and a small dependency surface. Pin and review third-party
runtime versions, preserve notices, and define an update/security-review path. Automation
checks drift and regressions; it must not silently adopt unqualified upstream code.
Record consequential choices in ADRs, not every detail. Keep public docs about Recollect;
retain research locally and summarize only the decision it supports.

Trace changes through callers/consumers, serialized contracts, defaults, documentation and
tests. Review the complete diff, test the real pipeline, and report remaining blockers
separately from optional follow-up work. Complexity needs a concrete benefit.
