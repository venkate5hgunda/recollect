# Recollect — repository instructions

Recollect is a planned, from-scratch local-first capture and recall application. The current repository
contains specifications, source-backed research and a working offline architecture explorer;
it does not yet contain the recording application. Do not describe proposals as implemented.

## Layout and sources of truth

- `src/architecture/`: explorer content and HTML template, not application runtime code.
- `docs/`: product deep dives, PRD extensions, research, validation and documentation index.
- `docs/diagrams/`: diffable Mermaid sources; use the unified explorer as the entry point.
- `docs/ARCHITECTURE.html`: generated deliverable; never edit directly.
- `docs/images/`: documentation artwork and screenshots.
- `docs/vendor/`: unchanged third-party runtime and license notices.
- `scripts/`: dependency-free documentation build and validation tools.
- `tests/`: executable repository/tooling contracts. Add application tests with implementation.
- `docs/local/`: ignored external-project research and historical diagrams; never publish.
- `.local/`: ignored temporary investigation and captures; never publish.

## Product decisions to preserve

- Product: **Recollect**. Tagline: **Capture everything. Recall anything.**
- Recollect-owned code and documentation use MIT. Preserve third-party licenses and notices;
  MIT does not relicense external applications, model assets or future dependencies.
- The product, repository and local folder are named `recollect` (display name **Recollect**).
- **D-12: one app and feature set, configured through settings—not product/build variants.**
  Ambient listening and knowledge are available under settings and authorization. Preserve
  account/data restrictions without separate binaries, edition fields or fixed work-only scope.
  A work-only capture filter is optional; personal content is not inherently excluded.
  Use settings/policy revisions and recheck current permissions through every consumer.
- **V1 model access is local and/or approved API-key access. AI subscriptions are post-v1.**
  G-12 gates that future feature, not the first release. Preserve separate sign-in, consent,
  model activation, account boundaries and explicit billing transitions in future designs.
- Destinations distinguish original-preserving archives from viewing copies. Never evict the
  last verified original; a YouTube transcode is not a byte-preserving archive.
- Capture eligibility, deletion and source provenance constrain all downstream consumers.
- BKL-01/02 in `docs/feature-backlog.md` record meeting prompts/floating controls and richer
  knowledge-graph access through UI/MCP/CLI/GraphQL. Details and release timing are deferred;
  do not claim implementation, introduce a second backend or silently expand v1 scope.
- From-scratch implementation is confirmed; platform/vendor choices remain open. No upstream
  application adoption, submodules or source copies. Keep attribution brief and outside the map.
- Production-grade quality and low maintenance are targets proved through the engineering
  gates, not claims justified by documentation tests. Prefer narrow contracts, explicit
  recovery, small dependency surfaces and no speculative abstractions.

## Change and verification workflow

Read affected requirements and trace all consumers before editing. Keep changes focused,
preserve upstream attribution, and distinguish evidence, inference and proposed design.
Do not copy upstream application code or import reference clones into this repository.

Run `npm run build` after changing explorer sources or Mermaid, then `npm run check`.
No dependency installation is required. Validate UI changes in an actual browser: every lens
and component, all diagrams, legacy hashes, keyboard/history, narrow layout and offline loading.
Record actual results and remaining gaps in `docs/validation.md`.

Before committing, inspect the complete diff and staged file list for credentials, personal
paths, scratch files, upstream clones and generated-output drift. Never force-push or discard
unrelated edits. Keep identity overrides local; use the configured HTTPS origin and default
Git profile unless the owner explicitly requests another profile. No Copilot co-author trailer.
