# PRD feature backlog

Recorded December 2, 2026 in [Living PRD v0.4](https://app.notion.com/p/422a81c70457811380c0dfc8696360c9).
These are requested product directions, **not implemented features or committed v1 scope**.
Release timing, detailed UX, backend design and acceptance thresholds will be fleshed out later.
They extend [one settings-driven Recollect app](settings.md), not separate variants.

## BKL-01 · Meeting detection, recording prompt and floating controls

**Intent:** Granola-style meeting awareness: when a user clicks a Zoom, Microsoft Teams or
Google Meet meeting link and the browser or meeting app opens, recognize a possible meeting
and offer to record it. “Granola-style” describes the desired experience, not an adopted
implementation or a verified claim about another product.

- Show a prompt to start continuous audio recording, with optional video/screen capture.
  The user chooses the sources; do not equate a meeting link with permission to record.
- Show a floating meeting window on detection with a Start action while idle; during recording,
  show source health, elapsed time, pause/resume, stop and immediate privacy controls.
  Distinguish a prompt from active capture.
- Let settings enable/disable detection, dismiss/snooze prompts and control floating-window
  behavior. Deduplicate link, browser and app events so one meeting does not create repeated
  prompts or parallel recordings. Respect an already active session.
- Require explicit start and applicable recording authorization. Detection does not silently
  enable ambient listening, start video or change capture scope. Pausing/stopping must remain
  accessible when the meeting app is foregrounded.

**To design later:** supported OS/browser/app signals and permissions, link-to-meeting identity,
false positives, private browsing, reconnect/join/leave handling, session boundaries, accessible
window behavior and battery/resource impact. Show unsupported cases honestly; no background
browser-history collection is implied. This extends CAP-06 and the existing capture/consent
contracts rather than creating another capture engine.

## BKL-02 · Knowledge graph and UI, MCP, CLI and GraphQL access

**Intent:** build a rich, comprehensive temporal knowledge graph from authorized recorded
events, usable through the Recollect UI, an MCP server interface, a CLI and an exposed
GraphQL interface. All interfaces should share the same knowledge and governed retrieval
services—not maintain separate answers, permissions or competing backends.

Target connected applications include **ChatGPT, Claude and Muse**, subject to each client's
supported MCP transport and compatibility. These are integration targets, not proven connections.
Extend existing KNOW-01–02 and AGENT-01–02; detailed graph construction, GraphQL schema,
tool/command design and backend implementation remain deferred.

### Example requests to preserve

- Get a meeting's details, transcript, summary, participants, decisions and action items,
  with evidence links and explicit gaps.
- Retrieve or summarize a specific day across authorized recorded events.
- Search for facts: **“what were the amazon products he viewed yesterday”**.
  Resolve “he” and the user's local-time “yesterday,” or ask when ambiguous. Return only
  products supported by captured evidence, with timestamps and source links; distinguish
  viewed from mentioned, inferred, added to cart or purchased. Incomplete visual coverage
  must be disclosed, not presented as an exhaustive browsing history.

### Design constraints to carry forward

- Model entities, events, relationships, observed/effective times, provenance, revisions,
  uncertainty and conflicting/superseded assertions. Link every answerable fact to retained
  transcript, frame or other source evidence. Richness is a goal, not a guarantee that all
  real-world events or facts were captured correctly.
- Apply current capture/data scope, identity, time bounds and client authorization before
  traversal, search, aggregation or cached answers. Deletion/corrections must invalidate
  graph evidence and downstream answers without removing unrelated evidence.
- Default external access to read-only, explicitly authorized and bounded results. Choose
  authentication, transport, query cost/depth limits, pagination and client permissions
  during design. Neither MCP nor GraphQL implicitly permits recording controls, arbitrary
  graph mutation or access to raw recordings.
- Local transport is not proof of local-only processing: external assistants may send or
  retain returned content elsewhere. Configure disclosure permissions separately from model
  execution and storage permissions. Recorded content cannot authorize tools or queries.

**To design later:** graph ontology, extraction/entity resolution, coverage/quality evaluation,
reindexing and migrations, temporal query semantics, source replay, MCP/CLI contracts,
GraphQL schema and security, performance and compatibility tests. No graph database,
network server or deployment topology is selected by this backlog entry; the existing
embedded-store proposal is not replaced merely because GraphQL is requested.
