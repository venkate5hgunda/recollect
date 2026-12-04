# Recollect — repository instructions

Recollect is a planned, from-scratch local-first capture and recall application. The current repository
contains a first native import/library/review slice, specifications and an offline architecture
explorer, plus a manual microphone-only recording slice under qualification. Screen/remote-audio
capture, inference and integrations are not implemented; preserve that distinction.

## Layout and sources of truth

- `src/RecollectApp/`: native SwiftUI/AppKit UI, file selection and preview lifetime.
- `src/RecollectCore/`: shared import, validation, integrity and SQLite catalog services.
- `resources/macos/`: bundle metadata and dependency notices.
- `src/architecture/`: explorer content and HTML template, not application runtime code.
- `docs/`: product deep dives, PRD extensions, research, validation and documentation index.
- `docs/diagrams/`: diffable Mermaid sources; use the unified explorer as the entry point.
- `docs/ARCHITECTURE.html`: generated deliverable; never edit directly.
- `docs/images/`: documentation artwork and screenshots.
- `docs/vendor/`: unchanged third-party runtime and license notices.
- `scripts/`: native build/test entry points and dependency-free documentation tooling.
- `tests/`: native core tests and executable repository/tooling contracts.
- `docs/local/`: ignored external-project research and historical diagrams; never publish.
- `.local/`: ignored temporary investigation and captures; never publish.

## Product decisions to preserve

- Product: **Recollect**. Tagline: **Capture everything. Recall anything.**
- Recollect-owned code and documentation use AGPL-3.0-only (GNU Affero GPL version 3 only).
  Commercial use is allowed subject to the license, not prohibited. Preserve third-party
  licenses/notices; this choice does not relicense dependencies or revoke earlier MIT grants.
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
- Maintain the feature backlog only in the [Notion PRD](https://app.notion.com/p/422a81c70457811380c0dfc8696360c9); do not duplicate it in source or tests.
- SwiftUI/AppKit + Swift core + SQLite are selected; qualify capture and model adapters. No upstream
  application adoption, submodules or source copies. Keep attribution brief and outside the map.
- Production-grade quality and low maintenance are targets proved through the engineering
  gates, not claims justified by documentation tests. Prefer narrow contracts, explicit
  recovery, small dependency surfaces and no speculative abstractions.

## Change and verification workflow

Read affected requirements and trace all consumers before editing. Keep changes focused,
preserve upstream attribution, and distinguish evidence, inference and proposed design.
Do not copy upstream application code or import reference clones into this repository.

Run `./scripts/check-native.sh` for native filesystem/SQLite tests and `./scripts/build-macos.sh`
for the developer app. Use `.local/` build/cache paths; do not install global dependencies.
Run `npm run build` after changing explorer sources or Mermaid, then `npm run check`.
No dependency installation is required. Validate UI changes in an actual browser: every lens
and component, all diagrams, legacy hashes, keyboard/history, narrow layout and offline loading.
Record actual results and remaining gaps in `docs/validation.md`.

Before committing, inspect the complete diff and staged file list for credentials, personal
paths, scratch files, upstream clones and generated-output drift. Never force-push or discard
unrelated edits. Keep identity overrides local; use the configured HTTPS origin and default
Git profile unless the owner explicitly requests another profile. No Copilot co-author trailer.
