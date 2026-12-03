# Documentation validation

## Scope

Checked December 2, 2026 against PRD v0.4 and the confirmed from-scratch direction.
This validates the documentation tooling and offline explorer, **not** a recording
application, native capture route, provider integration or production readiness.

## Checks performed

| Check | Result |
|---|---|
| Deterministic generation | Build completes; `--check` matches content, template and Mermaid sources |
| Public architecture | One Recollect model, nine component drilldowns and nine Mermaid sources; no upstream-app lenses or comparison |
| Filesystem links | All relative public Markdown/HTML links and Markdown anchors resolve |
| Regression suite | Seven Node tests pass, including clean export, stale output rejection/rebuild, missing diagrams, broken anchors, research isolation, license consistency and single-app settings |
| Local research boundary | `docs/local/` and `.local/` are Git-ignored; link validation excludes local research and rejects public links into it |
| Actual rendering | All nine diagrams render in the pinned Mermaid 10.9.1 browser runtime |
| Navigation | All nine component controls reach the expected title, selected control and primary diagram |
| History/keyboard | Space activates a map control; Back/Forward restores selection; skip link focuses the detail title |
| Legacy links | Former product-name hash resolves to the canonical Recollect component permalink |
| Diagram controls | Zoom changes SVG dimensions; serialized SVG parses as valid standalone XML |
| Responsive layout | At emulated widths 1440, 768 and 390 px: no document overflow; all six flow controls stay within the viewport |
| Offline/theme | Reload requests only local HTML/runtime; no HTTP(S). Dark theme, light diagram surface and reduced-motion preference checked |
| Diagnostics | Editor reports no errors in source, scripts or tests |

Reproduce with Node.js 20+ (no dependencies or installation required):

```sh
npm run build
npm run check
```

Local checks used the editor's bundled Node 24 runtime because a regular Node executable
was not on PATH. CI is configured separately; a local pass is not a claim that a remote
workflow has already passed. No upstream application was built or modified.

The first remote run failed during checkout, before tests ran: the old checkout action
initialized SHA-1 while this repository uses SHA-256. This was a missed repository-format
dependency trace. The workflow now pins the official SHA-256-aware checkout and current
Node setup action; credentials are not persisted and no dependency cache is needed.

## Change-impact review

The from-scratch decision was traced through agent/contributor instructions, the architecture
model, template, source links, diagrams, generated HTML, README, assets and clean-export tests.
Detailed external studies moved to ignored local research; only brief attribution remains
public. No source clone, submodule or public build dependency on that research remains.

The post-v1 subscription scope was traced through routing, fallback, jobs, model selection,
account/consent records and qualification. V1 uses local/API inference; future subscription
states and records are labeled explicitly. G-12 gates future subscription enablement, not v1.

Review also corrected missed dependency traces in earlier diagrams: ambient admission must
precede processing/archiving, mixed spans require reliable acceptance, accepted work is not
unconditionally deleted, and publishing branches from committed artifacts rather than waiting
for the retrieval index. The full architecture now shows admission explicitly; processing
shows independent speech/visual inputs to synthesis rather than an accidental serial dependency.

## Remaining limitations

- The integrated browser did not confirm a final filesystem download for Save SVG.
  Serialization is valid; the UI accurately says the browser handles saving. Verify that
  handoff in the reader's normal browser before relying on this convenience control.
- Layout checks at larger widths use browser geometry; screenshot capture in the embedded
  browser is clipped. The README uses an authored SVG overview, not a claimed desktop screenshot.
- No application implementation exists yet. Platform stack, Mac phone-call support, ambient
  authorization/deadlines, configured account/cache/retention policy, Loop support and measured
  resource/quality baselines remain open. See [engineering gates](engineering.md) and
  [architecture decisions](recollect.md#decisions-and-qualification-sequence).

## D-12 settings impact trace

One app replaces the prior build/feature split. Active app identity, ambient eligibility,
provider/account rules, schema fields, storage, retrieval, destination routing, instructions,
prose, diagrams, artwork and generated HTML were traced. The five-way ambient classification
now follows configured scope: eligible, out-of-scope, mixed, uncertain and restricted. Fixed
work-only admission and edition-based data rejection are no longer current requirements.
Current permissions and deletion safety remain enforced; changing a filter alone does not
silently rewrite history. Historical ignored research is deliberately unchanged.

BKL-01/02 were recorded in the PRD backlog and linked from capture, storage and retrieval
drilldowns. Meeting prompts/floating controls and richer UI/MCP/CLI/GraphQL knowledge access
remain requested directions with release timing and detailed backend design deferred.
Regression checks verify their visibility and deferred status in the generated explorer;
they do not validate meeting detection, graph extraction or client connectivity.

## License consistency

Recollect-owned code and documentation use [MIT](../LICENSE), matching package metadata,
the README and repository instructions. The permissive-license choice does not change
third-party notices or grant rights to external applications or model assets. The existing
vendored-runtime integrity check remains unchanged; a regression test covers the owned
license declaration and its public documentation.
