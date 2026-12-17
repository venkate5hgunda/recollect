# Documentation validation

## PR #4 review corrections

Review identified a cross-instance recovery race: pending capture discovery did not distinguish
an abandoned file from a source still owned by a live recorder. Each new draft now retains an
exclusive OS directory lock through writing and finalization; discovery skips owned drafts,
and competing recovery fails before reading, publishing or removing audio. Locks release on
close/process exit without an expiry heuristic or accumulating lock sidecars.

Preparation cancellation/failure now releases ownership and removes only a demonstrably empty,
unstarted draft. Captured and unknown bytes remain available for recovery. The importer checks
that source identity/size/timestamps still match the probed audio, and bounds retry hashing by
the accepted size. Malformed maximum segment indices fail validation before display/increment.

The app now shares one in-flight library-open operation, waits through failure cleanup during
shutdown, and unregisters its sleep observer with the recorder's lifetime. New native regressions
exercise competing store instances, cleanup preservation, invalid indices, concurrent library
opening, denied permission, and pause/stop while a permission prompt remains pending. These are
filesystem/controller tests; device replay and the qualification limits below remain separate.
Shutdown also closes admission so a new Start/Resume cannot race delayed finalization or a
permission response during application termination.
The existing macOS CI workflow runs the core tests, app lifecycle tests and developer build.

Review validation: [macOS CI at `c72e431`](https://github.com/venkate5hgunda/recollect/actions/runs/47255494568)
passed all 29 native tests, all seven documentation tests and the ad-hoc-signed developer app
build with no compiler warnings. The checked source includes the ownership, cleanup, input
validation, shutdown-admission and lifecycle fixes described above. No hardware-support or
production-readiness claim follows from these results.

## Manual microphone slice — December 3, 2026

Implemented a native explicit-start microphone adapter, pause/stop controls and menu-bar state,
short immutable CAF segments with shared session/timeline provenance, and explicit pending-audio
recovery. [Capture qualification](capture-qualification.md) records platform API evidence, exact
limitations and the hardware procedure. No macOS route is qualified by this implementation.

On the Linux Cloud executor, `npm run check` passes all seven documentation tests. Both native
entry points were attempted and stop at `swift: not found`; this executor has no Xcode/macOS SDK.
The [macOS CI run](https://github.com/venkate5hgunda/recollect/actions/runs/47069176804)
at commit `2a4afa3` passed 22 native tests (15 existing and seven new filesystem/CAF tests),
all seven documentation tests and the ad-hoc-signed developer bundle build under Apple Swift 6.1.2,
with no compiler warnings. Coverage includes mismatched pending bytes, an unreadable pending area,
start/resume confirmation and settings/notice revision provenance, and unknown-revision rejection.
Review fixed quit during a permission prompt and Core Audio CF-string ownership. Final pre-start
and between-segment default-route checks are also submitted to the same macOS CI workflow.
Native UI/device replay,
permission/route/sleep/low-disk/kill tests and timing/resource budgets remain unexecuted.

The older evidence below describes the import foundation and documentation explorer, not
verification of the new capture adapter.

The unified explorer's implementation notes were regenerated from source. Headless Chromium
checked all nine components and nine Mermaid sources, selection, keyboard activation, history,
legacy links, skip-link focus, zoom, serialized SVG and overflow at 1440/768/390 px. A reload
with HTTPS blocked requested only the local documentation server; no external requests occurred.
The Cloud browser could not open the workspace `file:` URL, so direct-file offline loading
was not independently repeated for this amendment. No diagram structure or UI template changed.

## Scope

Checked December 2, 2026 against PRD v0.5 and the confirmed native, from-scratch direction.
Documentation checks validate the tooling/explorer; the native checks below validate the
initial import/library/review slice. Neither qualifies capture, providers or production readiness.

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
- The native import/library/review slice does not implement capture or AI. Mac phone-call support, ambient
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

## License consistency

Recollect-owned code and documentation use [AGPL-3.0-only](../LICENSE), superseding the
earlier MIT choice for the current distribution. Commercial use remains allowed under its
terms; earlier published MIT grants are not revoked. Package metadata, public notices,
repository instructions and native bundle metadata agree on version 3 only. The native About
credits state redistribution/modification rights, no warranty, and source/license links.
The actual native About panel was opened and these notices and links were visible; the
rebuilt app's license, notices and credits were compared byte-for-byte with repository inputs.
Third-party notices and the vendored-runtime integrity check remain unchanged. Regression
checks cover the full license, declarations and bundled notices; see [licensing notes](../CONTRIBUTING.md#licensing).

## Native implementation checks

- Swift 6.4.2/macOS 27.2.1: developer app builds, is ad-hoc signed and passes strict signature
  verification. The package targets macOS 14; other OS/toolchain combinations are not locally qualified.
- Fifteen Swift Testing tests exercise real filesystem/SQLite import, exact bytes/hashes,
  private permissions, restart, duplicate provenance, zero bytes, unsafe paths/symlinks/FIFO,
  invalid/future manifests, corrupt/missing originals, staging isolation, cancellation,
  post-cancellation reconciliation, catalog rebuild and migration reopen. Parent-directory synchronization runs on the tested path;
  its failure branch and actual power interruption remain unqualified.
- In the actual native app, a synthetic text file was selected through NSOpenPanel, copied
  into an isolated local library, displayed with import metadata, filtered, refreshed and
  verified before Quick Look displayed its exact text. No microphone/screen/account permission
  was requested. This is a functional baseline, not the final reference-image-driven UI.
- Reopening the isolated library retained both the text file and synthetic silent WAV. Native
  AVKit playback reached the WAV's one-second duration and stopped. The first media test exposed
  a missed framework-link trace: SwiftUI's video overlay failed to load its AVPlayerView base.
  The app now links AVKit explicitly and hosts AVPlayerView directly; the repeated playback
  test passed. Preview does not enable external playback or a sharing-service action.
- The bundle carries the pinned GRDB resource bundle, dependency notice and license.
  Native CI builds/tests separately from documentation CI. Local passes do not imply a CI pass.

Before shipping: encryption, sandbox/entitlements, signing/notarization, qualified OS/device
support, large-library indexing and crash/power-loss/low-disk testing remain release work.
Capture, models, destinations and external-agent interfaces have not been implemented.
See [native development](development.md) for reproducible commands and storage limitations.

## Native brand integration · 2026-12-03

The [published brand contract](design-language.md) now covers every existing app surface;
it does not expand the implemented feature set. The five runtime PNGs compare byte-for-byte
with the selected Notion kit's recorded SHA-256 hashes. The small monochrome derivative retains
all six original ribbon paths and five unequal node ellipses. Its PDF regenerates deterministically
from the retained SVG without a font install or new dependency.

[macOS CI qualification](https://github.com/venkate5hgunda/recollect/actions/runs/47263048115)
on arm64/macOS 15 with Swift 6.1.2 passed all 32 native tests, an additional increased-contrast
visual-test process, seven documentation tests, and the developer app build/signature/resource
checks. The packaged executable decoded its own copied resource bundle and ICNS; the absolute
SwiftPM development-resource fallback was not accepted as packaging evidence.

The retained artifact contains 38 actual SwiftUI/AppKit renders and ten native icon
representations, using synthetic local data. Inspection covered compact/regular light/dark
library layouts, neutral selection, long filenames, setup, About, recorder phases, pending
recovery, warnings, issues, import progress and empty states, plus focus/disabled/template
components. Review exposed and corrected compressed sidebar/empty-state wrapping, faint
selection/metadata text and an absent custom-button focus ring. Supplied logo geometry,
wordmarks, appearance variants, clear space and small-icon legibility were inspected.

Increased-contrast evidence comes from separate processes with the real macOS Increase Contrast
preference enabled, followed by restoration of its original value. A probe asserts the contrast
and color-scheme values SwiftUI actually receives. Setting only a window's appearance failed this
probe and was corrected; those earlier renders are not contrast evidence. Final contrast renders
show native neutral surfaces and stronger text/control boundaries in both light and dark modes.
Tests account for foreground opacity and require at least 4.5:1 for primary/secondary text on
canvas, panels, sidebar and selection, 4.5:1 for state foregrounds on panels and action labels,
and 3:1 for the action boundary.

This is native appearance/layout and packaging evidence on the tested runner, not renewed
microphone/device qualification or an end-to-end VoiceOver audit. System-owned file/permission
dialogs and media previews retain platform styling. The existing capture/release gates remain
separate; this change does not claim future atlas screens or capabilities are implemented.

## Folder import core · 2026-12-04

[macOS CI](https://github.com/venkate5hgunda/recollect/actions/runs/47388475817) passed
35 native tests, the increased-contrast pass, the app build and documentation checks for the
folder-import core before picker integration. The core tests cover nested files, file and
directory links, special files, self-import, bounded depth and duplicate provenance.
The later picker integration, actual Finder interactions, cancellation under load and
concurrent filesystem mutation require separate qualification.

## Local-file drop import · 2026-12-04

[macOS CI](https://github.com/venkate5hgunda/recollect/actions/runs/47386159606) passed
34 native tests, the additional increased-contrast pass, the developer app build and the
documentation checks. New tests exercise the shared import path with real local bytes,
overlapping requests and non-file URLs. The drop target uses that same path and is disabled
while recording or importing. An actual Finder drag into the window has not been tested;
folder import and broader media-format handling are also not established by this evidence.

A draft follow-up reserves the import slot while either file or folder picker is open. A
model test exercises overlapping imports, blocked recording start, cancellation, stale picker
completion and a successful folder selection; the busy panel now describes the pending selection.
`npm run check` passed on Linux. [macOS CI](https://github.com/venkate5hgunda/recollect/actions/runs/47567065293) passed 44 native tests, the contrast pass, app build and documentation checks at `05008a6`. The selection status was inspected in light and high-contrast dark component captures. Actual Finder drag/drop and picker interaction, concurrent filesystem changes and media qualification remain open.
## Queued job registry foundation · 2026-12-04

[macOS CI](https://github.com/venkate5hgunda/recollect/actions/runs/47396686986) passed
40 native tests, the increased-contrast pass, the developer app build and documentation
checks. The new tests cover stable versioned keys, invalid input, concurrent idempotent
enqueue, pagination/reopen, malformed rows, unknown/newer databases, private permissions,
links and orphaned journals. A separate Linux SQLite check exercised the version markers,
transaction and insertion-order deduplication. These are enqueue-only checks. Worker leases,
policy enforcement and processing are not implemented; crash/power-loss behavior, backup/restore
and adversarial path replacement remain unqualified.

## Per-job lease fencing · 2026-12-04

[macOS CI](https://github.com/venkate5hgunda/recollect/actions/runs/47433210758) passed
45 native tests, the increased-contrast pass, the developer app build and documentation
checks. New tests cover competing claims across connections, independent jobs, renewal,
expired/stale tokens, observed clock rollback, invalid durations and migration of v1 queued
records. A separate Linux SQLite check exercised the migration and guarded update.
These checks cover database ownership only. They do not establish authorization, worker or
output-commit safety, external-effect fencing, actual crashes or power-loss behavior.

## Fenced job progress checkpoints · 2026-12-04

[macOS CI](https://github.com/venkate5hgunda/recollect/actions/runs/47435000283) passed
50 native tests, the increased-contrast pass, the developer app build and documentation
checks. New tests cover checkpoint persistence, stale revisions, lease expiry and reclaim,
concurrent writes, invalid/malformed records, and v1/v2 schema migration. A supplemental
Linux SQLite check exercised the v3 migration and guarded compare-and-swap. These checks
cover progress metadata only; they do not qualify worker execution, output commits, external
effects, authorization, actual crashes or power-loss behavior.

## Durable job control states · 2026-12-04

[macOS CI](https://github.com/venkate5hgunda/recollect/actions/runs/47436551721) passed
56 native tests, the increased-contrast pass, the developer app build and documentation
checks. New tests cover queued and active pauses, checkpoint acknowledgement, cancellation
fencing, concurrent cancellation/checkpoint writes, bounded expired-lease recovery and v3
migration with an active lease and checkpoint. A supplemental Linux SQLite check exercised
the v4 migration and guarded pause transition. These are database-only checks: no worker is
stopped or authorized, and output commits, external effects, real crashes, power loss and
multi-process recovery remain unqualified.

## Durable job wait states · 2026-12-04

The database wait transition records resource, network or model deferral only for a current
unexpired lease and checkpoint revision. Requeue requires the observed reason and lease
generation; pause and cancellation fence it. Added tests cover reopening, stale notifications,
pause/cancel interactions and v4 migration. [macOS CI](https://github.com/venkate5hgunda/recollect/actions/runs/47438717619)
passed 59 native tests, the contrast pass, the app build and documentation checks at `0f01313`.
A supplemental Linux SQLite check exercised migrations and guarded wait/wake transitions.
No worker, condition monitor, retry scheduler or policy revalidation is implemented by these
database transitions; actual power loss and multi-process recovery remain unqualified.

The draft wait-reconciliation slice evaluates one bounded page of persisted waits and uses the
existing generation fence to requeue only the observed wait. A test covers pagination, a condition
that remains false, a pause during evaluation and a later fresh pass. `npm run check` passed on
Linux. [macOS CI](https://github.com/venkate5hgunda/recollect/actions/runs/47564144325) passed 60 native tests, the contrast pass, the app build and documentation checks at `adc4230`. This is not a condition monitor or worker dispatcher: a caller must
provide current condition checks, revisit earlier pages, and independently revalidate conditions,
settings and authorization before dispatch. Network reachability, retry timing, resource/model
readiness and crash/power-loss behavior remain unqualified.

A draft network-path monitor consumes macOS Network.framework path changes and reconsiders
persisted network waits using the bounded reconciliation and generation fence. An injected-event
test covers unavailable and available paths and confirms model waits remain untouched; another
checks cancellation of the real monitor.
`npm run check` passed on Linux. [macOS CI](https://github.com/venkate5hgunda/recollect/actions/runs/47564638710) passed 62 native tests, the contrast pass, app build and documentation checks at `0b0de5f`. This component is not yet started by the
app or connected to a worker. A satisfied path is not an endpoint reachability test, authorization
or a retry schedule; a wait entered while the path is already satisfied needs a separate retry or
reconciliation trigger. Dispatch must recheck current path, policy, settings and authorization.
Real network transitions, resource/model conditions and crash/power-loss behavior remain unqualified.

A draft app lifecycle owns the network-wait monitor after the library window appears, opens its
private job store away from the UI executor, stops observation on termination and offers a retry
notice on startup or monitoring failure. Injected tests cover failure/retry and cancellation;
component captures include the notice in light, dark and increased-contrast appearances.
`npm run check` passed on Linux. [macOS CI](https://github.com/venkate5hgunda/recollect/actions/runs/47565115192) passed 64 native tests, the contrast pass, app build and documentation checks at `a479a53`. The notice was inspected in light and high-contrast dark component captures. This starts no
worker and authorizes no dispatch. Real network changes, interactive accessibility, retry timing,
policy revalidation and power-loss qualification remain open.

A draft background-jobs window reads bounded pages from the same durable store, shows stage,
state, checkpoint units and unknown totals/ETA, and supports pause/resume requests. It does not
expose cancellation because the current store cannot stop an external worker; a running job's pause
requires worker acknowledgement. A model test covers paging and state changes, and synthetic job
rows and the populated window are captured in light, dark and high-contrast appearances.
`npm run check` passed on Linux. [macOS CI](https://github.com/venkate5hgunda/recollect/actions/runs/47566464417) passed 65 native tests, the contrast pass, app build and documentation checks at `3a99577`. The prior `0d06ca9` light and high-contrast dark window captures were inspected after correcting background and button contrast. Job creation, actual processing, attempts, automatic refresh, interactive accessibility and dispatch-time revalidation remain open.

The import and job-status drafts are combined in an integration candidate. A cross-flow test
opens the job store, then imports an ancestor folder and checks that the library and job database
are skipped while the selected source is preserved. `npm run check` passed on Linux. [Combined
macOS CI](https://github.com/venkate5hgunda/recollect/actions/runs/47567573589) passed 78 native
tests, the contrast pass, app build and documentation checks at `8ff7e90`. Light and high-contrast
dark library-content captures were inspected; the test host did not render the window toolbar, so
the combined toolbar requires an interactive Mac check. This is not a v1 release and does not
qualify Finder interactions, actual job dispatch, media-review changes, accessibility or device/crash
behavior.
## Matching saved content · 2026-12-04

[macOS CI](https://github.com/venkate5hgunda/recollect/actions/runs/47393686786) passed
33 native tests, the increased-contrast pass, the app build and documentation checks for the
duplicate-content implementation. The light and dark compact captures show the collapsed
disclosure beside two synthetic items with matching saved hashes. Inspection identified an
awkward singular label, corrected afterward. Matching saved hashes is not a fresh integrity check.

[Follow-up macOS CI](https://github.com/venkate5hgunda/recollect/actions/runs/47437546114)
passed the native tests, increased-contrast pass, app build and documentation checks at
`430c3b4`. Its expanded-disclosure fixtures were inspected in light and dark appearances,
with standard and increased contrast. The long synthetic filename wraps and the saved-content
explanation and item metadata remain visible in all four captures. These static fixtures do
not qualify keyboard or VoiceOver interaction, or verify the original files' current contents.

The duplicate-content draft is combined with folder import and the job-status candidate. A
cross-flow test imports matching and distinct files from a folder while the job store is open,
reopens the library, and verifies that matching originals retain separate provenance and bytes.
`npm run check` passed on Linux. [Combined macOS CI](https://github.com/venkate5hgunda/recollect/actions/runs/47568063108) passed 80 native tests, the contrast pass, app build and documentation checks at `f700261`. The collapsed light library view and expanded high-contrast dark disclosure were inspected. These matches compare recorded hashes; they are not a fresh integrity check. Finder/picker interaction, keyboard and VoiceOver, actual processing and media-review qualification remain open.

A draft job-window follow-up refreshes visible pages at utility priority while the window is open.
A test checks updates to an already loaded later page and another checks observation and cancellation.
Pages are independent database reads, not one atomic cross-page snapshot. The window also shows
remaining units when a total is known. `npm run check` passed on Linux. [macOS CI](https://github.com/venkate5hgunda/recollect/actions/runs/47568719203) passed 81 native tests, the contrast pass, app build and documentation checks at `4b7cae9`; light and high-contrast dark window captures were inspected. Actual workers, progress sources, retry scheduling, capture-performance measurement and interactive accessibility remain open.

A draft follow-up replaces the accumulating job list with Previous/Next pages. Automatic and
manual refresh read only the current page (100 jobs plus one lookahead row by default), and
pause/resume leaves the user on that page. A model test covers navigation, newly appended jobs,
page-local refresh and worker-acknowledged pause. Empty and populated windows are captured for
appearance review. `npm run check` passed on Linux. [macOS CI](https://github.com/venkate5hgunda/recollect/actions/runs/47592318922) passed 81 native tests, the contrast pass, app build and documentation checks at `2dc10eb`; empty light and populated high-contrast dark captures were inspected. The bound does not establish capture-performance isolation, real worker behavior, retry policy or interactive accessibility; those qualifications remain open.

A draft source-package export creates a new local folder with one verified original and its
versioned manifest. It streams from the held source descriptor, checks the saved size and hash,
reads the destination back, avoids replacing an existing package and reports an uncertain commit
separately. Tests cover restored bytes/metadata, collision, tampering, source replacement,
cancellation and rejected destinations; an app-model test covers overlap rejection and success reporting.
`npm run check` passed on Linux. [macOS CI](https://github.com/venkate5hgunda/recollect/actions/runs/47593410319) passed 87 native tests, the contrast pass, app build and documentation checks at `7dfdf89`; compact light and high-contrast dark library captures were inspected. Earlier runs exposed a literal temporary-path comparison in a test, corrected to check the created package name and selected directory. This is not the full portable report/bundle: no transcript, notes, image artifacts or external destination integration are included. Actual picker interaction, destination ACL and multi-process races, external volumes, power-loss durability, policy enforcement and interactive accessibility remain unqualified.

A draft source-package follow-up adds `SHA256SUMS.txt` for the original and manifest and reads
both metadata files back before publication. A test invokes macOS `shasum` on the package, then
changes the manifest and original separately to check that each mismatch is detected.
`npm run check` passed on Linux. [macOS CI](https://github.com/venkate5hgunda/recollect/actions/runs/47594029550) passed 87 native tests, the contrast pass, app build and documentation checks at `fc9a8b2`; compact light and high-contrast dark library captures were inspected. Checksums are not signatures. Destination ACLs and concurrent writers, external volumes, actual picker interaction, power-loss durability and the full portable report remain unqualified.

A draft source-package import checks the bounded manifest and checksum list, copies and verifies the
original, and publishes one recording without replacing an existing session or pending capture. It
records a restore timestamp and source-manifest hash in schema 3 and labels package-supplied
provenance as unauthenticated. Tests cover round trip, collisions including a pending capture and a
publication race, tampering, links, cancellation and source replacement. `npm run check` passed on
Linux. [macOS CI](https://github.com/venkate5hgunda/recollect/actions/runs/47595279406) passed 94 native tests, the contrast pass, app build and documentation checks at `85722aa`, including a test for replacement of the Sessions directory during copying. Restored-record light and high-contrast dark captures were inspected; the actual picker and toolbar were not captured. The import accepts the Recollect
source-package format only and ignores extra files; checksums do not authenticate a package. Prior
restore chains, policy enforcement, actual picker interaction, multi-process races, power-loss
qualification and the full portable report remain open. Before any worker is enabled, dispatch must
revalidate restored provenance and current authorization for jobs that refer to a restored ID.

A draft basic-notes slice adds an explicit local text editor and per-recording note storage.
Tests exercise persistence across reopening, stale-edit conflicts, size limits, corrupt-file
preservation and retention of unsaved drafts across selection changes. `npm run check` passed on
Linux. [macOS CI](https://github.com/venkate5hgunda/recollect/actions/runs/47596280304) passed 97
native tests, the contrast pass, app build and documentation checks at `e343926`. Light and
high-contrast dark editor captures from `328f3b8` were inspected; the follow-up changed draft
observation. Unsaved text is held in memory, source packages omit notes, and
interactive accessibility, arbitrary external writers, crash/power-loss durability, note
history and complete portable reports remain open.

A draft follow-up warns before a normal quit discards unsaved note drafts and blocks quitting
while a note save or load is in progress. Tests cover the quit decision with multiple drafts and
preserve explicit user choice, including drafts changed while recorder shutdown is pending.
`npm run check` passed on Linux. [macOS CI](https://github.com/venkate5hgunda/recollect/actions/runs/47617165816)
passed 99 native tests, the contrast pass, app build and documentation checks at `83312ea`.
The editor notice was inspected in light and high-contrast dark captures; the system alerts and
actual interactive quit behavior were not exercised. This does not provide crash recovery or
protect unsaved edits from force quit or power loss.

A draft network-wait follow-up schedules a coalesced utility-queue recheck every 60 seconds
with leeway while the last observed path is satisfied. An injected-signal test covers a job
entering network wait after an earlier pass without a new path change. A version 6 migration
indexes wait state and sequence so network passes page only network waits; migration and paging
tests cover preserved work and the query plan. `npm run check` passed on Linux.
[macOS CI](https://github.com/venkate5hgunda/recollect/actions/runs/47617979107) passed 101
native tests, the contrast pass, app build and documentation checks at `4d88252`. Actual timer
cadence and real network transitions remain unqualified. Scheduling is best effort, not a deadline;
a satisfied path does not establish endpoint reachability. Large wait-set scan cost, backoff for
repeated failures, policy checks, actual worker dispatch, resource impact and crash/power-loss
behavior remain open.

A draft retry-state foundation records classified failures with lease and checkpoint fencing,
a four-delay exponential schedule, a fifth-failure terminal budget, and bounded due-retry
requeue. Pausing retains the retry deadline. Tests cover reopening, delays, stale owners,
checkpoint preservation, cancellation, bounded batches and a schema 6 migration. Automatic
requeue, terminal retry UI, real worker classification, policy checks, jitter, external effects,
power-loss qualification and runtime resource limits remain open. The budget counts recorded
failures, not crashes or expired leases. Forward wall-clock changes can make a retry due early.
`npm run check` passed on Linux. [macOS CI](https://github.com/venkate5hgunda/recollect/actions/runs/47618834911)
passed 106 native tests, the contrast pass, app build and documentation checks at `8d044cd`,
including the due-retry query plan. Light and high-contrast dark retry-row captures from `b71b2dd`
were inspected; the follow-up only added a query-plan test.

A draft retry-monitor follow-up performs one bounded due-retry batch when started and on
coalesced 30-second utility-queue signals. Tests inject signals to cover not-yet-due jobs,
multiple batches, pause/resume and cancellation, exercise monitor failure and shutdown, and
check the initial timer signal. `npm run check` passed on Linux. [macOS CI](https://github.com/venkate5hgunda/recollect/actions/runs/47619370616)
passed 111 native tests, the contrast pass, app build and documentation checks at `ce05905`;
light and high-contrast dark retry-row captures were inspected. Recurring timer timing and
actual worker integration remain open. A signal is best effort; queueing does not authorize dispatch. Crash/expired-lease
budgets, clock jumps, power-loss durability and load during active capture remain unqualified.

A draft terminal-retry follow-up adds an explicit confirmation and queues only the observed
terminal generation and failure count. It preserves the checkpoint and recorded failures; once
the automatic budget is exhausted, each later failed attempt remains terminal. Tests cover
concurrent requests, stale observations, cancellation, retained progress and exhausted-budget
behavior, plus a confirmed request waiting for an in-flight page read. `npm run check` passed on
Linux. [macOS CI](https://github.com/venkate5hgunda/recollect/actions/runs/47620168543) passed
114 native tests, the contrast pass, app build and documentation checks at `f1ebdb3`. Light and
high-contrast dark terminal-row captures at `e4bf484` were inspected; later changes cover refresh
coordination. Interactive confirmation remains unqualified. Automatic retries may still occur if
the prior failure count is below the budget. Actual workers, current policy checks, detailed failure
history and power-loss qualification remain open.

A draft failure-category follow-up stores only an optional fixed, non-secret category for the
most recent classified failure and displays it in the job row. It preserves unspecified legacy
failures as unknown and rejects unrecognized stored categories without replacing the job. Tests
cover migration, stale writes, replacement and preservation across retries, and all six category
values. `npm run check` passed on Linux. [macOS CI](https://github.com/venkate5hgunda/recollect/actions/runs/47620823076)
passed 118 native tests, the contrast pass, app build and documentation checks at `602327b`.
Terminal light and retry high-contrast dark row captures from `bdd797d` were inspected; the
follow-up added category round-trip tests. Worker classification, provider-specific recovery
guidance, complete attempt history, interactive accessibility and power-loss qualification remain open.

A draft local-output foundation writes and verifies one bounded UTF-8 text or JSON file before
a lease/checkpoint-fenced database transaction records its completion. Reads check the stored
size and SHA-256. Tests cover reopen, stale, paused, expired and cancelled owners, competing commits, lease
reclamation, directory replacement, staged and saved tampering, invalid output, unsafe directories,
uncertain database publication and schema migration. An earlier run exposed blocking test gates
that starved unrelated tests; the race suite now runs serially with asynchronous observation.
`npm run check` passed on Linux. [macOS CI](https://github.com/venkate5hgunda/recollect/actions/runs/47667785837)
passed 130 native tests, the contrast pass, app build and documentation checks at `f1b3a7e`.
Completed-row light and high-contrast dark captures at `a4b9631` were inspected; later changes
add a staged-file recheck and tests. The output is not semantically validated or authorized by
this API. Ambiguous commits retain their files, and interrupted attempts may leave private
orphans; no automatic cleanup exists. Real workers, source/policy revalidation, complete reports,
database/path races, external volumes and power-loss qualification remain open.

A draft output-binding follow-up retains the job-store directory descriptor and records the
database inode opened with it. It checks those identities before job operations and after output
publication. Once a mismatch is seen, the instance must be reopened even if the path returns.
Tests replace the store root or database during staging, replace the database after commit, and
verify that a replaced database is not used for reads. An initial run showed that an already-open
SQLite connection did not reliably resume after the database path was restored; the follow-up
requires a fresh store instance. `npm run check` passed on Linux. [macOS CI](https://github.com/venkate5hgunda/recollect/actions/runs/47669048937)
passed 134 native tests, the contrast pass, app build and documentation checks at `2e39571`.
These are point-in-time checks, not an atomic path lock. Hostile swaps between checks, SQLite
sidecars, the interaction of the existing validation descriptor close with process-scoped SQLite
locks, policy, external volumes, performance and power-loss qualification remain open.

A draft store-open follow-up inspects existing database paths without opening an unrelated file
descriptor. Creation uses an exclusive descriptor closed before another app-owned store opens
SQLite, with same-path initialization serialized within the process. A two-process test checks that opening a
second store preserves an active SQLite read lock, and a separate probe reports platform behavior
for a raw unrelated descriptor close. A disposable Linux probe observed its read lock released;
the first macOS store-open test passed on the earlier implementation. The direct descriptor-close probe did not reproduce the release on the macOS runner. [macOS CI](https://github.com/venkate5hgunda/recollect/actions/runs/47670197948) passed 137 native tests, the contrast pass, app build and documentation checks at `43446ce`. An intermediate run failed to compile a test assertion; the assertion was corrected. Linux documentation checks passed. Other SQLite consumers, path aliases, hostile path swaps, sidecars, multi-process creation, filesystem variants and power-loss remain open.

The draft jobs-window cancellation control invokes the durable cancel transition after confirmation.
A model test covers a confirmation overlapping a refresh and verifies that the cancelled lease cannot
renew; another covers a job that finishes before confirmation. `npm run check` passed on Linux.
[macOS CI](https://github.com/venkate5hgunda/recollect/actions/runs/47670814441) passed 139 native
tests, the contrast pass, app build and documentation checks at `71e2b64`. The captured light job row
and high-contrast dark terminal-failure row were inspected for control placement. Interactive alert,
keyboard and VoiceOver behavior remain unverified. Cancellation invalidates store ownership but does
not stop a real worker immediately or undo external effects; real workers and their cancellation
behavior remain unimplemented.

The draft source-package extension exports a cooperative snapshot of saved notes as `notes.md`
with a checksum and restores it as a new local revision. Unsaved editor text is excluded; old
source-only packages remain readable, while older app builds may reject the extended checksum list.
Checksums detect changes but do not authenticate package contents. `npm run check` passed on Linux.
[macOS CI](https://github.com/venkate5hgunda/recollect/actions/runs/47671636490) passed 141 native
tests, the contrast pass, app build and documentation checks at `a705490`, including empty and
Unicode note round trips, changed and linked note rejection, system checksum verification and refusal
to omit an invalid local note. Light and high-contrast dark notes-editor captures from the earlier
identical UI revision were inspected. Picker interaction, concurrent non-cooperating writers,
external volumes, power-loss behavior, policy enforcement, interactive accessibility and the complete
portable bundle remain unqualified.

The draft library grouping presents microphone segments under their stored session identifier,
orders them by segment index and leaves each segment independently selectable. Imports remain
separate, and filtering expands matching groups. Grouping reflects stored provenance, which is
not authenticated for restored packages; it does not supply synchronized or gapless playback.
`npm run check` passed on Linux. [macOS CI](https://github.com/venkate5hgunda/recollect/actions/runs/47672271030)
passed 142 native tests, the contrast pass, app build and documentation checks at `13cb974`.
The light and high-contrast dark grouped-library captures with two synthetic segments were
inspected. Interactive disclosure, filtering, selection, keyboard and VoiceOver behavior, very
large libraries, physical capture routes and synchronized session playback remain unqualified.

The draft session export creates separate source packages for the saved microphone segments
found in a library snapshot. Each package uses the existing source and saved-note checks; a failure
or cancellation reports the completed count and retains those packages. Pending or damaged items
may be absent, each note is read independently, and retrying creates additional packages. This is
not a combined recording or complete portable bundle. `npm run check` passed on Linux.
[macOS CI](https://github.com/venkate5hgunda/recollect/actions/runs/47673306150) passed 145 native
tests, the contrast pass, app build and documentation checks at `945452b`, including successful,
partial-failure and between-package cancellation cases. An intermediate run failed to compile a
Swift Testing assertion with a sendable closure; the assertion was corrected. Light and
high-contrast dark session-detail captures were inspected. Picker interaction, interrupted process
or power-loss behavior, non-cooperating concurrent changes, external volumes, policy enforcement,
interactive accessibility and complete portable bundles remain unqualified.

The draft job maintenance loop now recovers at most 100 expired leases on its initial signal and
per 30-second periodic signal, before requeuing a bounded batch of retries. It processes oldest
expiry first; expired pause requests remain paused. [macOS CI](https://github.com/venkate5hgunda/recollect/actions/runs/47711258603)
passed 146 native tests, the contrast pass, app build and documentation checks at `228f035`;
`npm run check` passed on Linux. Tests cover migration from a v9 store, indexed query planning,
bounded recovery across signals, cancellation before recovery, stale lease fencing and the real
initial timer signal. The first macOS run showed SQLite selecting another index and a temporary
sort; the follow-up requires the partial expiry index. The schema upgrade is not readable by older
builds. This is database recovery only: wall-clock jumps can expire a lease early, large backlogs
need multiple intervals, and recovery cannot stop an old worker or reverse external effects. Real
workers, policy revalidation, resource measurements, process crashes and power-loss qualification
remain open.

The draft job-input snapshot API copies up to 16 MiB into memory and verifies the bytes against
both the saved recording and the job input digest, checking source and session-directory identity
after the read. The returned value remains unchanged if the path changes later. `npm run check`
passed on Linux. [macOS CI](https://github.com/venkate5hgunda/recollect/actions/runs/47711956402)
passed 150 native tests, the contrast pass, app build and documentation checks at `7af8278`.
Tests cover digest and size mismatches, empty originals, symbolic links, file and session-directory
replacement, cancellation and a later source edit. No worker uses this API yet. It does not
authorize access, validate media or bound aggregate concurrent memory; larger files, hostile swaps
between checks, scope and policy revalidation, worker execution and capture-performance
qualification remain open.

The draft file-backed job-input snapshot copies and readback-verifies a source into an unlinked
private temporary file, then permits bounded positional reads. The copy runs at utility priority
outside the library actor, checks a free-space reserve, and holds one in-process snapshot slot
until release. It supports up to 4 GiB but does not provide a path, authorize access or validate
media. `npm run check` passed on Linux. [macOS CI](https://github.com/venkate5hgunda/recollect/actions/runs/47712942839)
passed 155 native tests, the contrast pass, app build and documentation checks at `6355ccc`.
Tests exercised a 16 MiB-plus source, empty data, bounded reads, low-space rejection, source
replacement, cancellation, slot release and library-actor responsiveness while a copy was paused.
An intermediate run failed to compile a blocking semaphore wait in an async test; the signal was
changed to an async stream. No worker uses this API. Full-limit and concurrent-process budgets,
filesystem/ACL variants, physical disk failures, interruption and power-loss, source-policy checks,
media adapters and capture-performance isolation remain unqualified.

The draft mono PCM adapter reads bounded normalized frames from in-memory or file-backed job
inputs without handing container references to a media framework. It accepts only mono signed
16-bit PCM WAV/CAF at 8–96 kHz; unsupported and malformed formats are rejected. `npm run check`
passed on Linux. [macOS CI](https://github.com/venkate5hgunda/recollect/actions/runs/47714833961)
passed 160 native tests, the contrast pass, app build and documentation checks at `b15a03a`.
Tests include sample values and byte orders, a synthetic CAF written with recorder-equivalent
settings, bounded ranges, truncated and deterministically mutated headers, and a file-backed input.
The first run failed to compile test numeric and array expressions; the fixtures were simplified.
This adapter does not authorize or run transcription, identify speakers or qualify real devices.
Compressed and multichannel media, broader PCM variants, extensive malformed-file testing,
performance during capture, policy enforcement and speech-model integration remain open.

A draft Apple Speech candidate accepts at most 30 seconds of the mono PCM adapter, requires
existing system speech authorization and an available on-device recognizer, sets the on-device
request flag, and validates bounded final text and relative word times. It does not request
permission or choose a network fallback. Apple documents the [on-device request flag](https://developer.apple.com/documentation/speech/sfspeechrecognitionrequest/requiresondevicerecognition)
and its dependency on [recognizer support](https://developer.apple.com/documentation/speech/sfspeechrecognizer/supportsondevicerecognition).
`npm run check` passed on Linux. [macOS CI](https://github.com/venkate5hgunda/recollect/actions/runs/47715762066)
passed 164 native tests, the contrast pass, app build and documentation checks at `378f28e`.
Tests cover request flags, unavailable states, bounded inputs, cancellation before setup, callback
ordering and result validation. They did not request speech permission, run a recognition session,
or verify network behavior. The 60-second timeout applies after audio feeding, not to blocking I/O.
The candidate is not connected to the app or jobs; real hardware and language availability,
recognition quality, concurrency and capture performance, cancellation during recognition, current
policy, speaker identification, long-form chunking and output persistence remain unqualified.

A draft capture handoff change explicitly unlocks microphone segment directories when ownership
is abandoned, sealing finishes, or a pending scan ends. [macOS CI](https://github.com/venkate5hgunda/recollect/actions/runs/47716842843)
passed 165 native tests, the contrast pass, app build and documentation checks at `f73cb3f`;
`npm run check` passed on Linux. A repeated test confirmed that a second library instance cannot
recover active audio and can reacquire it immediately after release. An earlier unrelated run
reported `captureInUse` in a recovery test and passed on retry; delayed descriptor release is a
possible cause, not proven. Cross-process races, real device interruptions, crashes and power-loss
remain unqualified.

The draft PCM chunk plan partitions a source into bounded frame ranges without copying audio,
provides stable range references and source-relative offsets, and lets the on-device speech
candidate consume one range. `npm run check` passed on Linux. [macOS CI](https://github.com/venkate5hgunda/recollect/actions/runs/47717231328)
passed 167 native tests, the contrast pass, app build and documentation checks at `8a2ab98`.
Tests cover frame coverage and boundary samples, invalid ranges, stable references, file-backed
input and rejecting a whole source above the speech candidate's limit. An earlier run reported
an intermittent capture lock failure and passed on retry; the combined revision includes the
explicit handoff change described above. Fixed boundaries may split words; overlap, transcription
stitching, source synchronization, policy, real speech recognition, worker dispatch and capture
performance remain unqualified.

The draft speech-chunk artifact binds an in-process recognition result to a verified file-backed
job input and source-frame range, locale configuration, job identity, lease generation and
checkpoint revision. The identity is compared inside the output commit transaction; reads check
the artifact against the stored job and schema. `npm run check` passed on Linux. [macOS CI](https://github.com/venkate5hgunda/recollect/actions/runs/47746392831)
passed 168 native tests, the contrast pass, app build and documentation checks at `8681b62`.
A synthetic result exercised round-trip storage, source and locale mismatch, changed identity,
stale checkpoint, cancelled lease and forged generation. No real recognition ran. In-memory
unbound PCM cannot produce this artifact. Checksums and in-process binding do not authenticate
model behavior or caller-supplied runtime references; generic job-output APIs remain available.
Policy and scope enforcement, worker dispatch, transcript review and stitching, source deletion,
real devices, external writers, process crash and power-loss qualification remain open.

A draft manual approval record is bound to an exact local speech job and locale. Revocation
fences the lease and the typed artifact commit and read paths; cancellation removes the record.
`npm run check` passed on Linux. [macOS CI](https://github.com/venkate5hgunda/recollect/actions/runs/47747582902)
passed 172 native tests, the contrast pass, app build and documentation checks at `18b62c3`.
Tests cover persistence, migration without invented approvals, invalid configurations and races
between revocation and claim or output commit. This record is not proof of human consent or scope
authorization: generic job APIs remain available, and revocation cannot stop inference already in
progress or recall disclosed output. User confirmation, policy and OS permission checks, worker
dispatch and real speech recognition remain unimplemented or unqualified.

Draft transcript assembly orders validated speech chunks and requires exact, contiguous coverage
of a caller-declared frame extent with matching source, scope, settings, policy and model identity.
It preserves each artifact and exposes source-relative chunk offsets. `npm run check` passed on
Linux. [macOS CI](https://github.com/venkate5hgunda/recollect/actions/runs/47748242963) passed
175 native tests, the contrast pass, app build and documentation checks at `7553ac2`. Synthetic
tests cover ordering, gaps, overlaps, duplicated jobs, changed identity and malformed artifacts.
The caller must verify source extent and current authorization; the assembly does not establish
source eligibility, model accuracy or word-boundary continuity. Real recognition, overlap,
transcript review, persistent assembled output and user-facing integration remain open.

The draft source-bound assembly path derives the source identity, frame extent and sample rate
from a verified file-backed audio snapshot instead of a caller-declared extent. `npm run check`
passed on Linux. [macOS CI](https://github.com/venkate5hgunda/recollect/actions/runs/47748843244)
passed 175 native tests, the contrast pass, app build and documentation checks at `e0865a3`.
The synthetic storage test exercises valid assembly and rejects unverified in-memory audio,
different source identity, incomplete coverage and a different sample rate. The caller-declared
initializer still exists; neither path revalidates current policy, source deletion or consent,
or establishes recognition accuracy. Real recognition and application integration remain open.

The draft approved transcript reader loads committed chunk artifacts and assembles them against
verified file-backed audio, then rechecks all job revisions and approval records in one database
snapshot. `npm run check` passed on Linux. [macOS CI](https://github.com/venkate5hgunda/recollect/actions/runs/47749539342)
passed 176 native tests, the contrast pass, app build and documentation checks at `e64ebdc`.
Synthetic tests cover two stored chunks, duplicate approvals, revocation, and revocation during
an assembly read. The approval check is point-in-time; generic job APIs remain available and
returned data cannot be recalled. Current scope, deletion and disclosure policy, real recognition,
worker dispatch, persistent assembled output and application integration remain open.

A draft single-chunk attempt connects an explicitly claimed and approved source-bound job to
the on-device speech adapter and typed commit. It checks identity, checkpoint, approval and
lease around recognition and invokes caller-supplied policy checks before and after inference.
`npm run check` passed on Linux. [macOS CI](https://github.com/venkate5hgunda/recollect/actions/runs/47750245182)
passed 177 native tests, the contrast pass, app build and documentation checks at `1f022c5`.
Synthetic recognition exercised stale identity and checkpoint, denied or changed policy,
successful commit and revocation during recognition; no real speech model ran. Policy checks
are point-in-time and changes cannot stop an already-running inference. The caller must provide
actual policy, source-deletion handling, resource coordination and lease/error/retry management;
the app does not schedule or invoke the attempt. Real device/model qualification remains open.

A draft caller-invoked speech dispatch claims only the observed approved identity and checkpoint,
and pauses its own lease after policy denial, cancellation or failure. The owner pause requires
the current generation, token, unexpired deadline and checkpoint. `npm run check` passed on Linux.
[macOS CI](https://github.com/venkate5hgunda/recollect/actions/runs/47750982217) passed 179
native tests, the contrast pass, app build and documentation checks at `0e24088`. Synthetic tests
cover denial, failure, cancellation, explicit resume, successful commit, changed checkpoints and
stale owners. This is not an automatic scheduler or policy implementation. It does not renew
leases; failed cleanup or expired ownership can require recovery. Real recognition, resource and
capture coordination, deletion policy, failure classification and application integration remain open.

The draft speech dispatch now periodically checks caller-supplied policy and renews a lease only
while its approval, identity, checkpoint and owner remain current. It requests cancellation on
lost policy or ownership. `npm run check` passed on Linux. [macOS CI](https://github.com/venkate5hgunda/recollect/actions/runs/47751849840)
passed 180 native tests, the contrast pass, app build and documentation checks at `c3a3502`.
An initial run failed to compile due to ambiguous Swift result-type inference; the revised run
passed. Synthetic tests cover approval-bound renewal and cancellation after revocation during
recognition. Policy is checked periodically and cannot be atomic with inference or commit;
non-cooperative recognition may delay cancellation. Long-running renewal, commit/monitor races,
real models, capture-resource coordination, policy implementation and application use remain unqualified.

A draft qualification change exercises renewal past the original lease deadline with a controlled
clock and forces a monitor-versus-commit race using an internal post-commit test hook. `npm run check`
passed on Linux. [macOS CI](https://github.com/venkate5hgunda/recollect/actions/runs/47752489345)
passed 181 native tests, the contrast pass, app build and documentation checks at `34098a2`;
the combined renewal and forced-race test passed. These are synthetic, in-process scenarios, not
proof of real-time scheduling, non-cooperative cancellation or behavior during process failure.
Real models and devices, capture-resource coordination, current policy and app integration remain open.

A draft local speech job plan derives bounded chunk identities from verified PCM and explicit
caller-supplied locale, scope, policy and runtime references, then registers individual chunks
idempotently without approving or running them. `npm run check` passed on Linux. [macOS CI](https://github.com/venkate5hgunda/recollect/actions/runs/47753121054)
passed 181 native tests, the contrast pass, app build and documentation checks at `26f0b52`.
The synthetic two-chunk test covers identity equivalence, invalid inputs, scope separation,
unapproved registration and reopening/deduplication. References are not authenticated policy
or model identity; interrupted plans can leave earlier jobs registered. User confirmation,
current policy, resource coordination, real models and application integration remain open.

A draft caller-invoked source run composes verified-audio planning, per-chunk approval, guarded
dispatch and approved reconstruction. It stops on denied policy or an unavailable job and can
reuse already-completed chunks on a later confirmed run. `npm run check` passed on Linux.
[macOS CI](https://github.com/venkate5hgunda/recollect/actions/runs/47753859606) passed 182 native
tests, the contrast pass, app build and documentation checks at `ffb00cd`. A synthetic two-chunk
test covers a policy stop, later completion, reopening and no repeated recognition. This API does
not prove the caller obtained confirmation or enforce actual scope, deletion, OS and resource
policy; it is not wired to the app. Real speech recognition, capture contention, process failure,
user-facing confirmation and transcript review remain unqualified or unimplemented.

A draft source-run path binds its verified snapshot to the original library, session and file
identities and rechecks them alongside caller policy while processing and before returning results.
`npm run check` passed on Linux. [macOS CI](https://github.com/venkate5hgunda/recollect/actions/runs/47754997858)
passed 183 native tests, the contrast pass, app build and documentation checks at `b8a3f6b`.
Synthetic tests cover identical-byte source replacement, removal during recognition and denial
before source access. An earlier run failed a Swift actor-isolation compilation check; the revised
run passed. Revalidation checks metadata, not a fresh hash, and cannot prevent changes immediately
after a check or recall an existing snapshot. Hostile writers, real recognition, actual scope and
deletion policy, resource coordination and application integration remain unqualified or open.

A draft app-process coordinator reserves capture, requests cancellation of registered background
work, and waits for it to return before requesting microphone permission. Stop or privacy pause
can abandon that pending start. `npm run check` passed on Linux. [macOS CI](https://github.com/venkate5hgunda/recollect/actions/runs/47766904932)
passed 185 native tests, the contrast pass, app build and documentation checks at `343ad03`.
Tests exercised cooperative cancellation, a deliberately blocked task, and stopping during the
wait without a later permission request. No real speech task is registered yet. A non-cooperative
task can delay capture; other processes, actual devices, responsiveness and interactive waiting
notice accessibility remain unqualified. This does not establish capture performance or complete v1.

A draft app-owned local speech session registers its task with the capture coordinator, requests
speech authorization, and uses caller-supplied current policy for a revalidated source run.
Cancellation releases a pending permission wait and ignores late replies. `npm run check` passed
on Linux. [macOS CI](https://github.com/venkate5hgunda/recollect/actions/runs/47767937933) passed
188 native tests, the contrast pass, app build and documentation checks at `fa4cf21`. Injected
tests cover late permission replies, denial, capture cancellation and successful in-memory text.
No user-facing action invokes this session; actual user confirmation, scope policy, system sheets,
real recognition, device contention and transcript review remain unimplemented or unqualified.

A draft recording-detail action requests explicit confirmation to transcribe one selected source
with a chosen language using the candidate on-device adapter. It shows progress, Stop and an
unreviewed transcript, and invalidates its temporary grant on selection change, recording start
or view dismissal. `npm run check` passed on Linux. [macOS CI](https://github.com/venkate5hgunda/recollect/actions/runs/47769797243)
passed 189 native tests, the contrast pass, app build and documentation checks at `e369919`.
The selection-grant test passed with an injected runner; light and high-contrast dark panel captures
were inspected. A missing visible language label in the first capture was added before this run.
Only mono PCM16 WAV/CAF is supported, no diarization is provided, and partial/completed outputs
remain local. Configurable scope and retention policy are not implemented; the confirmation asks
the user to choose only an eligible source. Actual confirmation and permission interactions,
real recognition and network behavior, device contention, deletion, accessibility and transcript
review remain unqualified. This draft is not a v1 release.

A draft transcript view preserves source-relative chunk ranges and word times from the validated
speech assembly, with word timing available per chunk. `npm run check` passed on Linux. [macOS CI](https://github.com/venkate5hgunda/recollect/actions/runs/47770701679)
passed 191 native tests, the contrast pass, app build and documentation checks at `3848c1f`.
Synthetic tests cover source offset conversion and timestamp formatting; collapsed light and
high-contrast dark captures were inspected. These times are relative to the selected source,
not a synchronized session. Accuracy, expanded disclosure interaction, playback seeking, real
recognition, speaker identification, corrections, policy and accessibility remain unqualified.

A draft transcript seek control re-verifies the selected original for each source-relative seek,
rejects invalid times, and discards pending verification when selection changes or the task is
cancelled. It positions a paused player; playback remains a separate user action. `npm run check`
passed on Linux. [macOS CI](https://github.com/venkate5hgunda/recollect/actions/runs/47771751631)
passed 193 native tests, the contrast pass, app build and documentation checks at `9f1c3d3`.
Tests cover changed bytes, invalid times, selection changes and cancellation during verification;
collapsed light and high-contrast dark seek captures were inspected. Verification returns a URL
and does not lock it against later changes. Actual playback, exact seek accuracy, external media
references, expanded word controls, accessibility, real recognition and device behavior remain unqualified.

A draft seek hardening change binds verification to the input digest that produced the displayed
transcript, rejects a replaced manifest selecting another digest, checks library/session directory
bindings, and discards a pending seek if the displayed transcript changes. `npm run check` passed
on Linux. [macOS CI](https://github.com/venkate5hgunda/recollect/actions/runs/47772737715) passed
194 native tests, the contrast pass, app build and documentation checks at `fbf310f`. A synthetic
test replaces both original bytes and the manifest hash and confirms that the expected digest is
rejected. The returned URL remains a point-in-time check, not a file lock. Actual playback,
external references, accessibility, real recognition and policy enforcement remain unqualified.

A draft correction store keeps bounded revisions separately from the recognition artifact and
checks current approval and the artifact digest before reads and writes. `npm run check` passed
on Linux. An [alternate macOS 26 run](https://github.com/venkate5hgunda/recollect/actions/runs/47867636368)
passed 194 native tests, a separate contrast test and the app build at `5987546`; that temporary
validation commit differs from `eefd2a0` only in its workflow runner and branch trigger. The
draft's macOS 15 job remains queued. The
test scenario covers migration from version 11, stale revisions, pagination, revocation,
reapproval and a mismatched history digest using synthetic speech output. A user-facing editor,
scope and retention integration, deletion behavior, and real crash or power-loss qualification
remain open. Correction text is retained in the local job database.

A draft in-memory correction editor model preserves typed text across conflict, uncertain save,
failed refresh and edits made during a save. It requires a fresh read before an explicit retry.
`npm run check` passed on Linux. An [alternate macOS 26 run](https://github.com/venkate5hgunda/recollect/actions/runs/47869750108)
passed 198 native tests, the separate contrast test and the app build at `f514fe8`; that run
also includes the subsequent draft-lifetime change. The macOS 15 job remains queued. This model is not yet connected to
the user interface, the correction store, current scope checks or quit handling.

A draft lifetime change retains correction drafts by chunk while selection changes and adds
them to quit checks. It also rechecks notes and corrections after a modal quit prompt and after
recording shutdown so a discard decision does not cover newer text. `npm run check` passed on
Linux; the [macOS 26 combined run](https://github.com/venkate5hgunda/recollect/actions/runs/47869750108)
passed 198 native tests, a separate contrast test and the app build at `f514fe8`. The macOS 15
job is queued, and interactive quit behavior is unqualified. The correction editor remains
unconnected, and forced termination cannot preserve unsaved in-memory edits.

A draft correction-store change requires the exact speech artifact the caller reviewed for
every correction read and write, and rejects a different source or changed transcript. The
transaction still rechecks the current output digest and approval. `npm run check` passed on
Linux; an [alternate macOS 26 run](https://github.com/venkate5hgunda/recollect/actions/runs/47871332805)
passed 198 native tests, a separate contrast test and the app build at `b01db6f`. macOS 15 remains
queued. Callers must still check current source selection, scope and
policy; the editor is not connected, and a digest is not proof of authenticity.

A draft app access gate checks caller-supplied source and policy before and after correction
operations. It withholds a read if access changes and reports an uncertain save after a write
if a later check fails. `npm run check` passed on Linux. An [Intel macOS 15 run](https://github.com/venkate5hgunda/recollect/actions/runs/47874122916)
passed 204 native tests, a separate contrast test and the app build at `55d3283`; this run also
includes the subsequent editor. This gate cannot
make policy checks atomic with a database write.

A draft selected-source transcript review control lets the user edit a chunk while keeping
its recognized text visible. It uses the current temporary manual grant, re-verifies the
original, checks the displayed artifact and current approval, and preserves drafts across
conflict and selection changes. `npm run check` passed on Linux. An [Intel macOS 15 run](https://github.com/venkate5hgunda/recollect/actions/runs/47874122916)
passed 204 native tests, a separate contrast test and the app build at `55d3283`; this temporary
validation branch differs from the tested editor code in its workflow runner and trigger. The
integration test uses synthetic speech. Configured scope, retention and deletion are not
implemented; real recognition, interactive editing, accessibility, forced termination and
crash/power-loss behavior remain unqualified. Saved correction revisions stay in the local job
database and are not included in source packages.

The early-development README now describes the experimental selected-source speech and
correction controls and their qualification limits. `npm run check` passed on Linux. This
documentation update does not qualify recognition, editing or the broader v1 workflow.

A draft correction-history view loads saved revisions through the current selected-source and
artifact checks. Selecting earlier or original text requires confirmation before replacing an
unsaved draft, and rechecks that the draft has not changed during the prompt. `npm run check`
passed on Linux. The first Intel macOS 15 run failed to compile because a generic result lacked
a Sendable constraint; the constraint was added. An [alternate macOS 26 run](https://github.com/venkate5hgunda/recollect/actions/runs/47877759975)
then passed 205 native tests, a separate contrast test and the app build at `3d45d34`. An Intel
rerun failed three existing monitor tests at their short startup deadlines under load; a retry
again timed out two of those tests. With the test-stabilization draft, an [Intel macOS 15 run](https://github.com/venkate5hgunda/recollect/actions/runs/47974164400)
passed 205 native tests, a separate contrast test and the app build at `5eaeab4`.
Interactive history controls and accessibility remain unqualified.
History remains local and follows the existing unimplemented retention and deletion limitations.

A draft test-only change serializes the monitor lifecycle suite and allows up to 15 seconds for
startup or cancellation after an Intel runner exceeded its prior three-second deadlines under
load. `npm run check` passed on Linux, and the [Intel macOS 15 run](https://github.com/venkate5hgunda/recollect/actions/runs/47974164400)
passed 205 native tests, a separate contrast test and the app build at `5eaeab4`. This is not an
application startup performance measurement.

A draft core deletion primitive removes a chunk's correction rows, advances a durable revision
head and revokes the observed approval in one SQLite transaction. Synthetic tests cover migration,
stale retries after reapproval, save-versus-delete races and the revision cap. `npm run check`
passed on Linux. An [alternate macOS 26 run](https://github.com/venkate5hgunda/recollect/actions/runs/47975620063)
passed 205 native tests, a separate contrast test and the app build at `e048072`. An [Intel macOS 15 run](https://github.com/venkate5hgunda/recollect/actions/runs/47975620035)
passed the same checks at `051aeac`. This primitive is not connected to a deletion UI or
in-memory draft invalidation. It does not delete the original, derived results, exports, SQLite
journals or backups, and does not claim secure erasure or complete lifecycle deletion.

A draft in-memory invalidation mechanism clears an artifact-bound correction draft after a
user-confirmed or uncertain deletion, ignores late load/save replies, and keeps pending work in
quit checks. `npm run check` passed on Linux. An [alternate macOS 26 run](https://github.com/venkate5hgunda/recollect/actions/runs/47976789226)
passed 206 native tests, a separate contrast test and the app build at `62da6f3`; a later run
passed the same checks at `6de527b` with a bounded test wait. With the late-load test, [macOS 26](https://github.com/venkate5hgunda/recollect/actions/runs/47977543577)
and [Intel macOS 15](https://github.com/venkate5hgunda/recollect/actions/runs/47977544578) passed
207 native tests, a separate contrast test and the app build at `f25ebf8` and `0104251` respectively.
The mechanism is not yet connected to a deletion control
and does not guarantee secure memory erasure.

A draft approval-binding change carries each observed speech approval into its transcript
presentation, and correction operations use that approval rather than a later one. Synthetic
coverage checks that reapproval cannot authorize an older presentation. `npm run check` passed
on Linux. [macOS 26](https://github.com/venkate5hgunda/recollect/actions/runs/47978948329) passed
207 native tests, a separate contrast test and the app build at `e319228`; [Intel macOS 15](https://github.com/venkate5hgunda/recollect/actions/runs/47978948421)
passed the same checks at `85543c3`. This does not implement a deletion control or complete
cross-process lifecycle invalidation.

A draft correction control requires confirmation before deleting one chunk's saved revisions
and its confirmed unsaved draft. It freezes the draft during deletion, invalidates shared state
on success or an uncertain outcome, and does not clear a newer presentation. Synthetic tests
cover deletion, changed drafts, conflicts and uncertainty. `npm run check` passed on Linux.
[macOS 26](https://github.com/venkate5hgunda/recollect/actions/runs/48017186135) and [Intel macOS 15](https://github.com/venkate5hgunda/recollect/actions/runs/48017186217)
each passed 211 native tests, a separate contrast test and the app build at `d31955f` and `628f12b`
respectively.
Original media, recognition, exports, SQLite journals and backups
remain, and the control does not claim secure erasure. Interactive behavior, accessibility and
cross-process invalidation remain unqualified.

A follow-up draft adds a durable per-chunk deletion generation, including at the 100-revision
limit, and a metadata-only observation API for the exact committed artifact. A database trigger
also covers the v13 deletion statements issued by an already-running process. Migration,
cross-connection and simulated older-process tests are included. `npm run check` passed on Linux.
[macOS 26](https://github.com/venkate5hgunda/recollect/actions/runs/48020911482) and
[Intel macOS 15](https://github.com/venkate5hgunda/recollect/actions/runs/48020911290) each passed
211 native tests, a separate contrast test and the app build at `bf560b6` and `ee366ec` respectively.
Earlier native runs exposed an inconsistent error for invalid artifacts; the corrected runs passed.
No UI currently observes the marker, so this does not yet invalidate another process's cached
text or drafts. Actual mixed-version processes remain unqualified.

A subsequent draft polls deletion generations for loaded correction drafts, including drafts
whose editors are no longer visible. A confirmed higher generation clears the shared draft and
its visible history; failed checks preserve the text and report that checking is unavailable.
Synthetic tests cover unavailable checks, stale replies, refresh and two store connections.
`npm run check` passed on Linux. [macOS 26](https://github.com/venkate5hgunda/recollect/actions/runs/48023709334)
and [Intel macOS 15](https://github.com/venkate5hgunda/recollect/actions/runs/48023708042)
each passed 214 native tests, a separate contrast test and the app build at `f2c30fb` and
`17527ac` respectively. Polling is not immediate and cannot clear another process while
its store is inaccessible, suspended or stopped; actual separate-process behavior remains
unqualified.

A subsequent draft exercises the observer after a separate `/usr/bin/sqlite3` process commits
the version 13 deletion statements to a real job store. The test checks that the trigger advances
the marker and the other model clears its cached draft. `npm run check` passed on Linux.
[macOS 26](https://github.com/venkate5hgunda/recollect/actions/runs/48025584210) and
[Intel macOS 15](https://github.com/venkate5hgunda/recollect/actions/runs/48025584382) each
passed 214 native tests, a separate contrast test and the app build at `e246500` and `5031438`
respectively. This does not run a second Recollect binary, qualify interactive behavior, or
establish secure erasure.

A draft local job inventory reads a bounded database snapshot for one recording ID, including
shared-input jobs, different digests, running jobs, registered outputs, correction rows and
approval rows. A scan beyond 10,000 jobs is explicitly incomplete. Synthetic tests cover
association, truncation, corrupt rows and a committed output. `npm run check` passed on Linux.
[macOS 26](https://github.com/venkate5hgunda/recollect/actions/runs/48028144136) and
[Intel macOS 15](https://github.com/venkate5hgunda/recollect/actions/runs/48028143794) each
passed 215 native tests, a separate contrast test and the app build at `85e9f97` and `98b0469`
respectively.
The UI presents this as a point-in-time inspection, not a deletion operation or complete list of
source files, unlinked rows, orphan files, exports, backups, journals or remote copies. Interactive
and accessibility behavior and races with actual deletion remain unqualified.

A draft internal source-fence mechanism adds a durable job-store record and revokes matching
speech approvals in one transaction. SQLite triggers block matching job insertion, running-job
updates and publication of output, approval and correction rows, including statements from an
already-open older process. Current committed-output reads check the fence before and after the
file read. Synthetic tests cover shared and unrelated jobs, mismatched digests, reopening, a
separate SQLite process, an incomplete scan and a fence racing an output write. `npm run check`
passed on Linux. [macOS 26](https://github.com/venkate5hgunda/recollect/actions/runs/48031713203)
and [Intel macOS 15](https://github.com/venkate5hgunda/recollect/actions/runs/48031713826) each
passed 219 native tests, a separate contrast test and the app build at `cd99a82` and `7acdf27`
respectively.
The mechanism is not exposed as a deletion action: it does not remove source files or outputs,
stop inference already underway, protect reads from older binaries, invalidate every cache, or
reconcile ambiguous commits. Rejected output publication may leave an orphan file. Source
cleanup, recovery, interactive qualification and secure erasure remain open. A v14 binary
started after migration rejects the newer schema; mixed-version application behavior has not
been qualified.

A follow-up draft checks for an existing source fence before creating a job output file. A
synthetic test verifies that an already-fenced attempt creates no additional artifact; the
existing paused-writer race test continues to cover a fence arriving after the check. `npm run check`
passed on Linux. [macOS 26](https://github.com/venkate5hgunda/recollect/actions/runs/48217613824)
and [Intel macOS 15](https://github.com/venkate5hgunda/recollect/actions/runs/48217614168) each
passed 219 native tests, a separate contrast test and the app build at `b14ac47` and `098b912`
respectively. This does not associate older orphan files with sources or recover files
from interrupted writes, and it does not provide source deletion.

A draft output-intent change records the exact job identity, file name, device, inode, format,
size and digest before writing output bytes, and holds an exclusive file lock while the writer
is active.
Successful publication removes the intent in the publication transaction; failed cleanup or
uncertain publication retains it. Synthetic tests cover a live staged file, normal publication,
cancellation, schema migration, a replaced file, a corrupt intent and a source fence racing an
output. `npm run check` passed on Linux. [macOS 26](https://github.com/venkate5hgunda/recollect/actions/runs/48221531047)
and [Intel macOS 15](https://github.com/venkate5hgunda/recollect/actions/runs/48221530682) each
passed 223 native tests, a separate contrast test and the app build at `248eeba` and `b0f6f81`
respectively.
No recovery or deletion consumes these intents yet. Files from older binaries and an empty file
left before intent registration can remain unattributed; actual crash, power-loss, mixed-version
and filesystem-lock qualification remain open. Device and inode are observations, not proof
that an existing path is safe to delete. An older binary started after migration rejects the
newer job-store schema.

A draft extends the source job inventory to count related output-intent records and adds an
index for bounded per-job counts. Synthetic tests cover an intent retained after a fenced write,
an unrelated source and migration from the previous schema. `npm run check` passed on Linux.
[macOS 26](https://github.com/venkate5hgunda/recollect/actions/runs/48223209552) and
[Intel macOS 15](https://github.com/venkate5hgunda/recollect/actions/runs/48223208822) each
passed 224 native tests, a separate contrast test and the app build at `6feeaaa` and `0c0e14a`
respectively. The count is a point-in-time record count; it does not determine whether a writer
is active or a file is safe to remove. Intent identities and files are not verified; unlinked or mismatched
intent rows and unattributed files remain outside this inventory.
Interactive and accessibility behavior and large-store performance remain unqualified. An older
binary started after migration rejects the newer job-store schema.

A subsequent draft inventories output intents independently of job links, validates their
stored identity and fingerprint, and reports missing or different job identities, shared inputs,
digest mismatches and truncated intent scans. A malformed intent identity makes the check fail
rather than silently omit an unknown association. Synthetic tests cover these cases; `npm run check`
passed on Linux. [macOS 26](https://github.com/venkate5hgunda/recollect/actions/runs/48333641366)
and [Intel macOS 15](https://github.com/venkate5hgunda/recollect/actions/runs/48333640800) each
passed 225 native tests, a separate contrast test and the app build at `6e99291` and `0d2a329`
respectively. This remains a point-in-time record inspection: fingerprints do not
authenticate records, file contents and locks are not checked, and no cleanup is performed.

An internal, read-only inspection checks one output intent for an exactly fenced, single-input
source. It checks the job association, recorded metadata, advisory writer lock, private file and
recorded bytes; uncertain cases remain unresolved. Synthetic tests cover an unfenced source,
locked writer, matching bytes, changed content, corrupt fingerprint and missing file. `npm run
check` passed on Linux. [macOS 26](https://github.com/venkate5hgunda/recollect/actions/runs/48336931944)
passed 226 native tests, a separate contrast test and the app build at `597d670`, before the
corrupt-fingerprint and missing-file assertions were added. [Intel macOS 15](https://github.com/venkate5hgunda/recollect/actions/runs/48337615219)
passed the expanded 226 native tests, the separate contrast test and the app build at `74fc9d6`.
The expanded macOS 26 run and the PR's own native run were queued at this writing. Observations
can become stale immediately; advisory locks, fingerprints and inode values do not authorize
file deletion. This does not implement recovery, source deletion, or real crash/power-loss testing.

The library now combines filename search with source and local-calendar-day filters. Microphone
segments use their recorded start date; other recordings use their import date. A synthetic test
covers combined filters and a daylight-saving boundary. `npm run check` passed on Linux.
[macOS 26](https://github.com/venkate5hgunda/recollect/actions/runs/48341476673) and
[Intel macOS 15](https://github.com/venkate5hgunda/recollect/actions/runs/48341477473) each
passed 227 native tests, a separate contrast test and the app build at `4cf82ed` and `d70f333`
respectively. These checks do not qualify interactive layout, VoiceOver, keyboard behavior or
large-library performance. The filter does not search transcript content.

An in-view find control searches the currently presented original speech chunks and offers
bounded excerpts and chunk-start seeking. It does not hide correction editors, search correction
revisions or cross chunk boundaries, or provide library-wide search. A synthetic test covers
case/accent matching, chunk boundaries, query size and result limits. `npm run check` passed on
Linux. [Intel macOS 15](https://github.com/venkate5hgunda/recollect/actions/runs/48344488598)
passed 228 native tests, a separate contrast test and the app build at `6b5b4bb`. The macOS 26
and PR-specific native runs were queued at this writing. Interactive layout, keyboard and
VoiceOver use, and responsiveness with large transcripts remain unqualified.

A saved-review path reopens a complete, currently approved local speech transcript without
creating jobs or invoking speech recognition. It revalidates the source, exact planned identities,
policy and approvals, and lets capture cancel the review. Synthetic tests cover incomplete
output, a different locale, policy denial, revoked approval during review, capture preemption,
and reopening through the public path after releasing the earlier snapshot. An earlier test run
failed with `snapshotBusy` because the test retained the process's only file-backed snapshot;
the test was corrected to release it before reopening. `npm run check` passed on Linux.
[macOS 26](https://github.com/venkate5hgunda/recollect/actions/runs/48402061051) and
[Intel macOS 15](https://github.com/venkate5hgunda/recollect/actions/runs/48402059306) each
passed 231 native tests, a separate contrast test and the app build at `14ad38a` and `f838fc4`.
This does not reopen incomplete transcripts, discover previous locales, implement general
scope/retention policy or prove immediate revocation of displayed text. Checks are point-in-time;
interactive accessibility, large-source performance, real capture and crash qualification remain open.

Saved transcript review can now show the currently approved, verified chunks of an incomplete
source. The presentation reports unavailable planned chunks and does not treat missing ranges as
silence. The complete-only review API still requires every chunk. Synthetic tests cover partial
coverage, policy denial, a revoked approval and approval binding in the presentation. `npm run
check` passed on Linux. [macOS 26](https://github.com/venkate5hgunda/recollect/actions/runs/48404922842)
and [Intel macOS 15](https://github.com/venkate5hgunda/recollect/actions/runs/48404934598) each
passed 231 native tests, a separate contrast test and the app build at `3b2b5ef` and `2d73ac4`.
The checks are point-in-time, not immediate revocation of already displayed text. General scope
and retention policy, interactive accessibility, large-source performance, real capture routes
and crash qualification remain open.

Saved-locale discovery scans a bounded snapshot of job metadata for the selected source and
current local speech context. It reports approved completed records, limits the displayed list,
and labels both scan and list truncation. The selected locale is separately reviewed through the
existing source and approval checks. Synthetic tests cover scope, source digest, revocation,
corrupt approval, queued jobs, limits and selected-source access. `npm run check` passed on Linux.
[macOS 26](https://github.com/venkate5hgunda/recollect/actions/runs/49001258349) and
[Intel macOS 15](https://github.com/venkate5hgunda/recollect/actions/runs/49001258468) each
passed 233 native tests, a separate contrast test and the app build at `66674ab` and `a0b5e49`.
The list does not verify source or artifact files, transcript completeness, other processing
contexts or future approval. Interactive accessibility, large-library performance and real
cross-process qualification remain open.

The transcript panel checks displayed chunk approvals, job identities and source fences while
open. It closes the presentation on approval loss or an unavailable store and retains unsaved
correction drafts. Synthetic tests cover revocation through a second database connection,
an unavailable store and an old check returning after a new presentation opens.
[macOS 26](https://github.com/venkate5hgunda/recollect/actions/runs/49003213482) and
[Intel macOS 15](https://github.com/venkate5hgunda/recollect/actions/runs/49003213361) each passed
234 native tests, the contrast test and app build. The
[PR workflow](https://github.com/venkate5hgunda/recollect/actions/runs/49003207413) passed.
Polling allows a delay before the panel closes. Large transcripts, interactive accessibility
and concurrent app binaries still need qualification.

Microphone capture now checks the volume containing the pending segment before initializing the
recorder. Low or unreadable capacity pauses capture and invokes the existing cleanup for unused
drafts. The [Apple Silicon macOS 15 PR workflow](https://github.com/venkate5hgunda/recollect/actions/runs/49032765916)
passed 234 native tests, the contrast test and the app build at `a65d37f`. Linux repository checks
passed. The native suite ran without exercising a physical microphone or a low-space volume.

Verified original media review shows the audio and video track counts reported by AVFoundation,
with separate messages for protected content, unsupported playback and unavailable metadata.
The [macOS PR workflow](https://github.com/venkate5hgunda/recollect/actions/runs/49142506134)
passed 235 native tests, the contrast test and the app build at `3c0edc6`. The new synthetic
WAV test reported one audio track and zero video tracks. Interactive playback, protected-media
behavior and qualification of physical capture routes remain open.

The library toolbar now offers an explicit still-image capture. The macOS picker restricts
selection to a single window or display, and a separate Save Image action captures one PNG
for the verified original import. A synthetic PNG test checks selection and byte-preserving
reopen. The [Apple Silicon macOS PR workflow](https://github.com/venkate5hgunda/recollect/actions/runs/49144050552)
passed 236 native tests, the contrast test and the app build at `9110e0c`. The
[macOS 26 workflow](https://github.com/venkate5hgunda/recollect/actions/runs/49144092289)
also passed. Linux repository checks passed. The physical picker and permission flows,
window versus display replay, and cleanup after interruption need hardware verification.

Screen video storage reserves a private draft under a filesystem lock, checks a finalized
single-track MOV, and publishes the hashed original with its manifest in one directory rename.
Tests cover discovery and recovery through an independent library instance, retry with the same
ID, export and restore, and preserving an invalid movie. The
[Apple Silicon macOS PR workflow](https://github.com/venkate5hgunda/recollect/actions/runs/49145815097)
passed 238 native tests, the contrast test and the app build at `98bbeef`. Linux repository
checks passed. The native writer and recovery controls still need integration. Real process
termination, power loss, and screen and audio hardware remain to be qualified. Screen video
manifests use version 4 and require a build that supports it.

The library now shows pending screen clips and offers explicit recovery under the same
processing reservation used by microphone capture. The recovery action refreshes the library
and reports clips that could not be read. The [macOS PR workflow](https://github.com/venkate5hgunda/recollect/actions/runs/49146668705)
passed 238 native tests, the contrast test and the app build at `ec98aef`.

On macOS 15 and later, the source picker also offers a short screen-only clip. The writer
targets a four-second stop and waits for ScreenCaptureKit to close its output before publishing
the verified movie. The [Apple Silicon PR workflow](https://github.com/venkate5hgunda/recollect/actions/runs/49147378945)
passed 238 native tests, the contrast test and the app build at `bc76414`. The
[post-merge workflow](https://github.com/venkate5hgunda/recollect/actions/runs/49147706098)
also passed. Live capture, permission changes, interruption timing and replay need an interactive
macOS session. The clip contains video only. Microphone and remote audio alignment remains open.

The screen clip recovery integration test checks that the library hides a locked draft and
preserves its exact MOV bytes when recovery fails after the writer releases the lock. The
[Apple Silicon PR workflow](https://github.com/venkate5hgunda/recollect/actions/runs/49147480062)
passed 239 native tests, the contrast test and the app build at `ad98c13`.

Verified playback shows file-relative start and duration for audio and video tracks. The WAV
test checks a one-second audio track starting at zero. The [macOS 15 PR workflow](https://github.com/venkate5hgunda/recollect/actions/runs/49147397741)
passed 238 native tests, the contrast test and the app build at `7e7a72a`. The
[macOS 26](https://github.com/venkate5hgunda/recollect/actions/runs/49147580705) and
[Intel macOS 15](https://github.com/venkate5hgunda/recollect/actions/runs/49147581169) combined
workflows each passed 239 tests, the contrast test and the app build with the screen writer,
timing review and recovery regression test. A file-relative range can include gaps and does
not establish sync.

Microphone metering reports explicit input mute where Core Audio exposes it and pauses active
capture when the default input reports disconnection. Devices that omit mute metadata still
use the sustained signal check. The [macOS 15 PR workflow](https://github.com/venkate5hgunda/recollect/actions/runs/49147791585)
passed 238 native tests, the contrast test and the app build at `1223756`. Physical input mute,
disconnect and Bluetooth transitions remain to be tested.

Display clips can include system audio through a separate opt-in action. Storage verifies one
video and one audio track, rejects missing or unexpected audio, and preserves the exact MOV on
restore. The [storage workflow](https://github.com/venkate5hgunda/recollect/actions/runs/49149557079)
and [capture action workflow](https://github.com/venkate5hgunda/recollect/actions/runs/49149663867)
each passed 240 tests, the contrast test and the app build. The action keeps the microphone off.
Interactive checks still need to exercise audibility, unrelated app sounds and device routing.

The library groups screen segments by their stored session ID and allows a screen session to
export an ordered set of individual source packages. Native checks cover segment ordering,
capture-date filtering, and distinct grouping and export when screen and microphone sessions
share a UUID. A manually started silent screen session records bounded segments under one ID
and discloses gaps while saving. The [grouping workflow](https://github.com/venkate5hgunda/recollect/actions/runs/49192787287),
[session recording workflow](https://github.com/venkate5hgunda/recollect/actions/runs/49192623316),
and [export workflow](https://github.com/venkate5hgunda/recollect/actions/runs/49192882658) passed
241, 240 and 242 native tests respectively, along with the contrast test and app build. Repeated
stream acquisition, source interruption and actual inter-segment timing require live checks.

On macOS 15.2 and later, the app offers a clip from one application identified by the system
picker. It records the app's bundle identifier and checks for a distinct audio track before
publishing. The [selected-app workflow](https://github.com/venkate5hgunda/recollect/actions/runs/49193095587)
passed 241 native tests, the contrast test and the app build at `5e08c38`, including app
identifier and track checks on a synthetic MOV. Real isolation between apps, browser and
child-process behavior, and audio quality remain open.

## Capture and local inference · December 15, 2026

Screen capture records observations of the first and last complete video frames and system
audio on a common host clock. The stored observations refer to delivery relative to the
Record action. File-relative playback ranges remain available separately. Manually started
silent screen sessions can pause for privacy and explicitly resume with a new consent
timestamp under the same session ID. Sleep or quit ends a paused session.

A verified short screen clip can supply decoded audio for local speech recognition.
The decoder checks the selected file through a private, unlinked verified snapshot and
limits the decoded PCM to ten seconds. A synthetic AAC sample exercised decoding,
source-policy denial, mock recognition and reopening an approved saved transcript. The
[macOS speech workflow](https://github.com/venkate5hgunda/recollect/actions/runs/49471162516)
also covers local notes, corrections and approved transcript review.

Local Vision OCR reads a verified captured PNG or the selected frame of a verified short
screen clip. The result shows the actual decoded frame time. Users can explicitly copy the
excerpt into a notes draft and save it separately. The isolated Vision run recognized
English text in a synthetic PNG and tested frame decode, timestamp and bounds with a
synthetic MOV. CI runs both Vision cases separately so first-use model loading can complete
without competing with timing-sensitive tests.

macOS 26 can request a local Apple Intelligence summary of an approved, complete short
transcript when the system model is available. The experimental meeting, recruiter and
interview templates produce temporary drafts. Each finding requires a verbatim excerpt
from a known transcript passage. Owners and dates require explicit text in that excerpt.
The [summary integration workflow](https://github.com/venkate5hgunda/recollect/actions/runs/49471153094)
reported 248 native tests and passed the isolated Vision run and the developer build.
The [template integration workflow](https://github.com/venkate5hgunda/recollect/actions/runs/49471162516)
reported 249 native tests and passed the isolated Vision run and the developer build.
These runs exercised evidence validation. Actual on-device generation quality still needs
a supported Mac with the system model enabled.

Screen storage validates a three-track MOV when the capture intent explicitly requests
system audio and a specified microphone. A synthetic recording exercised verification of
distinct audio roles and per-track ranges, rejection of duplicate roles and byte-for-byte
source package restoration. The [storage integration workflow](https://github.com/venkate5hgunda/recollect/actions/runs/49472168410)
reported 250 native tests and passed the isolated Vision cases, documentation checks and
developer app build. This evidence covers the archive format. Live alignment, route and
permission changes, recoverable interruptions, and power-loss behavior need interactive
hardware qualification.

## Segmented capture and playback bookmarks · December 15, 2026

- Recollect can bookmark the playhead of a verified original and store the precise
  time in the recording's saved notes. The bookmark stays bound to the recording ID.
  The post-merge macOS 15 test suite and app build passed at `f560160`.
  [Post-merge workflow](https://github.com/venkate5hgunda/recollect/actions/runs/49579697616)
- Display and selected-app sessions can save successive segments with output audio and
  an optional microphone track. Each segment can be recovered independently. The macOS 15
  native suite and app build passed on the branch merged as `4e509f7`.
  [Segmented capture workflow](https://github.com/venkate5hgunda/recollect/actions/runs/49579769901)
- Selected-app audio and microphone clips can also be saved without video. The integrated
  macOS 15 workflow passed the native writer and storage fixtures, including separate
  audio tracks, the absence of a video track in the audio-only route, and byte-preserving
  source-package restore. The tested source tree matches `3cfab0a` on `main`.
  [Audio-only capture workflow](https://github.com/venkate5hgunda/recollect/actions/runs/49580019395)

Physical devices are still needed to test permission and route changes, actual app and
phone audio isolation, timing across segment boundaries, built-in and Bluetooth inputs,
and keyboard and VoiceOver review. The [capture qualification guide](capture-qualification.md)
lists the live procedures and the observations to record.

### Capture and review follow-ups

The Intel macOS 15 integration run passed 274 native tests, the separate contrast test,
both isolated Vision tests, the developer app build and the documentation checks. The
combined source tree matches `afba3b2` on `main` except for the validation documentation.
The integration branch used the same native test and build commands with an Intel runner
because several Apple Silicon jobs timed out before a runner picked them up.
[Combined workflow](https://github.com/venkate5hgunda/recollect/actions/runs/49583113079)

- The screen capture fixture verifies microphone timing metadata survives a package round
  trip. Live testing must still measure synchronization and verify behavior while free
  space crosses the reserve. The storage check now distinguishes low and unreadable capacity.
  [Microphone timing](https://github.com/venkate5hgunda/recollect/pull/149) · [Storage pressure](https://github.com/venkate5hgunda/recollect/pull/150)
- A saved playback bookmark survives source-package restore. The test verifies that a
  second library instance can remove the marker from the saved note before another seek.
  [Saved bookmarks](https://github.com/venkate5hgunda/recollect/pull/151)
- The internal ambient buffer rejects audio outside its retention window from the first
  sample timestamp. Live microphone input, end-to-end classification and outage testing
  remain open. [Ambient retention](https://github.com/venkate5hgunda/recollect/pull/152)
- The menu-bar elapsed timer compiled in the developer app. Its layout and VoiceOver
  behavior still need an interactive Mac. [Menu-bar timer](https://github.com/venkate5hgunda/recollect/pull/153)
- Paired capture stays in Preparing until the writer has accepted a sample from every
  requested track. The Apple Silicon macOS 15 workflow passed 274 native tests, including
  both two-track audio-only and three-track video readiness fixtures, plus the contrast
  test, two isolated Vision tests and the developer app build. Audibility and live
  startup timing still require a physical Mac. [Paired-track workflow](https://github.com/venkate5hgunda/recollect/actions/runs/49586491346)

## Imported media inspection · December 15, 2026

The media-inspection draft adds format gates and bounded review snapshots
(`MediaContainerGate`, `MPEG3Gate`, `AACM4AGate`, `MediaReviewSnapshot`,
`FileBackedReviewSnapshot`, `ReviewByteReader`, `PreparedAudioReview`,
`MediaInspection`) with a 20-test suite covering qualified PCM WAV, simple
PCM CAF, MPEG Layer III and self-contained AAC-LC M4A bytes, bounded text
metadata, external-reference and encrypted-entry rejection, size and
SHA-256 binding, and file-backed preflight. The suite passed locally on
this machine after merging current `main` into the branch.

During that integration the branch's older `RecordingDetail`, validation log
and brand visual tests were superseded by `main`, which evolved the review
flow across 36 commits (playback bookmarks, job inventory, speech controller,
screen-video capture display). The inspection sources and tests entered
`main` before the review screen integration. The remaining qualification
work covers files above 4 GiB, other audio/video formats, real-world AAC
compatibility, disk-pressure races, cross-process budgets, crash behavior,
actual audio output, microphone devices, cancellation timing, keyboard and
VoiceOver controls, and long-file performance.

Review Original, playback bookmarks, and transcript seeking use the checked
snapshot for standalone audio. The Intel macOS 15 run passed 295 native
tests, the contrast and Vision checks, and the developer build. The media
fixtures exercised player initialization and seeking from memory and
file-backed snapshots, source mutation after preparation, and rejection of
unsupported audio. The
large-file fixture opens one player per snapshot, matching the app's review
path. [Audio review CI](https://github.com/venkate5hgunda/recollect/actions/runs/49644194591)

## Shared-runner stability fixes · December 15, 2026

Two failures surfaced during the PR-triage sweep after the ambient-expiry work merged:

- The `SQLiteOpenLockTests` probe failed on this machine while the same suite passed on the
  `macos-15` runner. Reproduced with sqlite3 3.54.0: under a held read lock the probe's
  `BEGIN EXCLUSIVE; ROLLBACK;` script exits with "cannot rollback - no transaction is active"
  instead of "database is locked", because the failed exclusive begin leaves no active
  transaction for the trailing rollback to report. The probe now omits the rollback; the
  exclusive begin alone reports "database is locked" under contention and exits 0 when the
  database is free, which is the classification the tests require.
- `LocalSpeechSessionTests` and `AmbientAudioBufferTests` failed on the shared runner with
  three-second `eventually` deadlines expiring while each suite opened durable stores and
  actors in parallel with every other suite. The same code passes in well under a second on
  an idle machine, and `JobMonitoringTests` already documents and guards against this exact
  starvation with `@Suite(.serialized)` and a fifteen-second deadline. Both suites now follow
  that precedent.

Verification on Apple Silicon macOS (sqlite3 3.54.0): the full `./scripts/check-native.sh`
run passed, including the three SQLite lock tests, all eleven `LocalSpeechSessionTests`,
the three `AmbientAudioBufferTests`, the isolated Vision tests and the contrast suite.
These changes alter test scheduling only; no product behavior changed.

## Capture session navigation

The recording detail can select the previous or next saved segment within the
filtered capture session. The Intel macOS 15 run passed the grouping assertions
for gaps in saved segment indexes, filtered selections, and matching session IDs
across capture types. It also passed all 295 native tests, the contrast and Vision
checks, and the developer build. Interactive keyboard and VoiceOver checks
remain open. [Capture session CI](https://github.com/venkate5hgunda/recollect/actions/runs/49646470199)

## Background job worker claims

The Intel macOS 15 run passed 295 native tests, the contrast and Vision checks,
and the developer build. The lease suite verified claims under competing
workers, renewal, expiry and reclaim, reopening, and migration. The rendered
Jobs snapshots were generated. Interactive keyboard and VoiceOver checks remain
open. [Intel macOS CI](https://github.com/venkate5hgunda/recollect/actions/runs/49648575927)

The first Apple Silicon run passed the lease suite and failed an existing
ambient-recognition deadline assertion. That same ambient test passed on Intel.
[Apple Silicon CI](https://github.com/venkate5hgunda/recollect/actions/runs/49648549980)

## Deterministic ambient expiry test

The ambient expiry regression no longer depends on two real timer wakeups racing
under load. `AmbientAudioBuffer` accepts injectable monotonic-clock and sleep
hooks; the test advances a controlled clock once provisional recognition has
started, releases the expiry timer at the scheduled deadline, and then requires
that recognition observed cancellation, that any late result is fenced, and that
retained audio was cleared. The app keeps the existing `ContinuousClock`
defaults.

Verification on Apple Silicon macOS: the full `./scripts/check-native.sh` run
passed, including the eleven `LocalSpeechSessionTests`, the ambient suites, the
isolated Vision tests and the contrast suite, and `./scripts/build-macos.sh`
built the developer app. The first Apple Silicon CI run for this change was
cancelled by runner capacity before executing any test step; the Intel run for
the same head passed all native tests, the contrast and Vision checks, and the
developer build. Interactive listen-through and VoiceOver checks remain open.

## Linked screen frames in saved notes

The developer app on Apple Silicon macOS opened a synthetic screen clip, linked the
playhead in the notes draft, saved it, and displayed the decoded frame under **Saved
screen frames**. The native checks passed 297 core and app tests plus three isolated
frame and Vision tests. The package regression carried a frame link through export
and restore, rejected a mismatched digest, and covered duplicate and out-of-range
entries. The decoding regression opened a frame from a verified screen clip without
invoking Vision. The developer app build and documentation checks passed.

Review is limited to short saved screen clips within the local decoder's size limit.
Live capture through review across supported routes and keyboard/VoiceOver use
still require qualification.

## Live audio warnings for screen and app capture

The CAP-06 change checks output audio and microphone PCM independently. Synthetic Core
Media buffers exercised absent samples, low signal, a timing gap, signal recovery,
unreadable levels, and signal present only on the right channel of planar stereo.
The existing paired MOV tests still completed with and without a video track. The
Apple Silicon macOS 27.3 run passed 297 core and app tests, two isolated Vision tests,
the developer build and the documentation checks.

The tests exercise the PCM checks and native writer with fixtures. The live capture
sheet and menu-bar warnings still need listen-through and VoiceOver checks across
physical devices and meeting routes.

## Library projects and tags

In a disposable library on Apple Silicon macOS, the native editor saved a project
and two tags. Both appeared in the recording detail and filter menus. The combined
filters kept the labeled recording visible and excluded the unrelated recording.
Native regressions covered case-insensitive label matching, composition with existing
filters, stale edits from another library instance, invalid labels, clearing labels,
and source-package export and restore with the original bytes and identity intact.

The full native check passed 297 core and app tests plus two isolated Vision tests.
The developer build and documentation checks passed. Labels are per recording,
including each saved capture segment. Manifest schema 11 requires a compatible
Recollect build. VoiceOver and large-library filter performance remain unqualified.

## Local transcription progress

On Apple Silicon macOS, the source-run fixture stopped at a denied chunk, then
resumed and counted the saved first chunk without dispatching it again. The
timing test required two measured chunks, scaled their observed rates by
remaining frames, and left timing unknown after processing finished. Native
light and dark renders showed the completed and remaining count, progress bar
and conditional processing range. An end-to-end run with the on-device
recognizer and a VoiceOver walkthrough remain open.

## Combined v1 development build

The integration branch combines linked screen frames, capture audio warnings,
library projects and tags, and local transcription progress. On Apple Silicon
macOS it passed 303 core and app tests, three isolated media and Vision tests,
seven documentation tests, and the macOS developer build. The combined
source-package fixture restored a labeled screen clip with its capture
provenance and saved frame link, then decoded the frame from the verified
restored bytes. Live hardware, provider and accessibility qualification still
require their respective PRD gate evidence.

## Structured local summary export

A synthetic approved transcript exercised summary validation, JSON export and
approval revocation through the local job store and filesystem. The report
retained the source digest, chunk revision, exact chunk range, verbatim
excerpt and explicit null action fields. An identical retry reused the file,
a destination edit survived a conflict, and a revoked approval prevented a
new file from being created. The previously exported copy remained available
at the user-selected destination. The native suite, developer build and
documentation checks passed. Live Apple Intelligence generation through the
export dialog and VoiceOver remain unqualified.

## Named local archive destinations

The Apple Silicon macOS developer build added and tested a named local archive
in Settings, then copied a synthetic recording through the library confirmation.
The resulting package matched the retained library original and included its
project metadata. Removing the temporary destination left that package in the
archive folder.

The native regression reopened the destination settings, invalidated an old
selection after enablement changed, refused a replacement directory at the same
path, and restored the original bytes and saved note from a verified package.
The combined run passed 304 core and app tests plus three isolated media and
Vision tests. The developer build and seven documentation tests also passed.
This evidence covers manual copies to a local directory. Cloud destinations,
automatic routing, safe eviction and VoiceOver still need qualification.

## Verified local archive retries

The local archive fixture used two independent library instances to mirror one
revision concurrently. One published the package and the other verified and reused
it. Saving a changed note created a separate package. Resaving identical note
content reused the same revision. An unlisted destination note and corrupted
archived media each blocked reuse, and their bytes remained intact. Corrupting the
library original also blocked reuse of the intact archived copy.

The Apple Silicon macOS run passed 305 core and app tests, three isolated media
and Vision tests, the developer build and seven documentation tests. The focused
export and destination suites passed again after adding directory synchronization
to the reuse path. The Mac was locked during the interactive attempt, so the
updated reuse message remains unverified in the running app.

## Read-only source package verification

The macOS command-line verifier checked a package previously exported by the
native app. Its JSON matched the archive's recording ID, schema, byte count
and SHA-256 digests. With a scratch library path configured, it neither
created a library nor changed the package. A missing argument returned a
usage error. Same-length corruption and an unsupported manifest schema
returned nonzero status with empty stdout. The core restore fixtures also
rejected changed notes, linked notes and package-directory symlinks through
the shared validator.

The combined run passed 305 core and app tests, three isolated media and
Vision tests, the developer build and seven documentation tests. This
qualifies local package verification. It does not cover remote restore or
transcript, search index and correction-history portability.

## Correction cleanup for fenced sources

The internal cleanup step requires a source-deletion fence for the exact
recording ID and SHA-256. It validates each matching correction history
against its committed speech artifact, removes those revisions in one SQLite
transaction, and advances the deletion markers used by open correction drafts.
The fixture verified rollback on an incomplete scan or a mismatched artifact
digest, retry after reopening the database, and preserved corrections on a
different recording with identical original bytes.

This is a prerequisite for source deletion. It leaves the original recording,
speech output files and other derivatives in place. There is no user-facing
source deletion action, and SQLite journal or backup erasure remains outside
this check.

## Committed output cleanup for fenced sources

The internal cleanup operation checks the exact fenced source and committed
job, verifies the output's checksum, and retains its database record until
the original and quarantine entries are absent. A synthetic interruption
after the quarantine rename was recovered by reopening the store and
retrying. Already absent files were reconciled, and a locked output or
changed bytes, including changes after quarantine, blocked removal.
Shared job outputs and outputs belonging to unrelated recordings survived.
The app's correction-draft observer also cleared an unsaved draft after
the source fence and committed output removal.

The Apple Silicon macOS run passed 307 core and app tests, three isolated
media and Vision tests, the developer build and seven documentation tests.
The focused cleanup and app observer regressions passed again with the
extended draft-invalidation fixture. User-facing source deletion, unfinished
output-intent cleanup, retained originals, remote replicas and secure
erasure remain open.

## Interrupted output and source job cleanup

A real output-writing fixture produced an interrupted job intent when a
second store connection fenced the source. Cleanup rejected the active
writer, partial bytes and an identical replacement file with a different
inode. It retained the intent after interruption at the quarantine step,
then removed the verified quarantined file and reconciled its intent on
reopen. The source-wide cleanup entry point checks the bounded inventory
and refuses shared or ambiguous associations before deleting files.
It can resume correction, committed-output and interrupted-output cleanup
and return a fresh inventory of the remaining records.

The Apple Silicon macOS suite passed 307 core and app tests, three isolated
media and Vision tests, seven documentation tests and the developer build.
All 38 job-store and output tests passed again after the final preflight
checks. Unverifiable partial writes, shared derivatives, original media,
remote replicas and secure erasure still require further work.

## Recoverable fenced local recording deletion

The internal library operation first completes the exact source's fenced job
artifact cleanup. It exclusively locks the canonical session and verifies
its immutable source digest and regular, singly linked bundle members. An
atomic directory swap publishes a small identity marker at the canonical
UUID while moving the verified bundle to a sibling quarantine. The marker
retains the ID and digest, and the existing exclusive import, restore and
capture commits cannot replace it. The manifest stays in quarantine until
all other known members have been durably unlinked. A retry checks the
marker and remaining members before completing the deletion. Library load
excludes the deleted source, rebuilds the catalog, and reports an unfinished
quarantine as an issue.

The fixtures exercised cancellation after the swap, reopening, partial
removal, repeat cleanup, refusal of a restore package with the same UUID,
and preservation of an unrelated recording with identical bytes. They also
rejected an unfenced source, an unexpected bundle member and changed
original bytes. A screen capture fixture verified removal of its capture
metadata and preservation of a separately restored package.

On Apple Silicon macOS, 309 core and app tests, three isolated Vision tests,
seven documentation tests and the developer build passed. The three focused
recording and screen-capture regressions passed again after the final
recovery sync change. The operation remains internal pending deletion
confirmation, coordinated cancellation and live-view invalidation, replica
handling and recovery presentation. The tests establish logical file and
catalog removal in the selected library. Physical storage erasure, deletion
from exports, journals or backups, and revocation of already opened media
handles remain unverified.

## Pending deletion visibility and active library invalidation

The local cleanup order now validates the durable job fence, publishes the
recording tombstone, reconciles job artifacts and finally removes the
quarantined recording. A blocked shared job leaves both its output and the
quarantined original available for authorized recovery while the recording
is excluded from the library. A staged deletion marker before the atomic
swap also blocks canonical note access, verified media reads, source
snapshots, organization writes and package publication. Source packages
reacquire the session lock and check its canonical identity at publication;
summary and note exports use the same shared lock and identity check.

Library snapshots expose pending source identities and completed tombstones.
The app observes job-store fences for its loaded recordings and drafts,
clears affected selection, previews, note and correction drafts, cancels
related source exports and prevents their restart after observation. Refresh
retains observed fences. The source observer polls every two seconds, so
inaccessible stores and the interval before observation remain limitations.
The pending status is visible in the library.

The Apple Silicon macOS suite passed 312 core and app tests, three isolated
Vision tests, the developer app build and seven documentation tests. Fixtures
covered a staged marker, interruption before and after the swap, blocked
shared-artifact cleanup, a package copy interrupted by a deletion marker,
and cross-connection draft invalidation and refresh. The focused tests also
verified that unrelated identical-byte recordings and shared job files were
preserved. The publication check addresses a missed dependency trace in the
previous source cleanup change.

Deletion initiation and recovery confirmation controls, immediate enforcement
of a job-only fence by independent library consumers, active recognition
cancellation across processes, external replica handling, actual power-loss
qualification and interactive native UI validation remain open.

## Confirmed local source deletion and independent readers

A library reader now consults the durable source-deletion fences in the
existing local job database using a read-only connection. A fresh library
without a job store remains readable. A recognized pre-fence schema is read
without migration; an inaccessible or unrecognized existing store prevents
source access. Library load reconciles all observed fences with filesystem
tombstones before publishing the catalog, including job-only fences whose
canonical session is missing. Original verification, byte and file-backed
snapshots, note and organization operations, package and report publication,
and fixed-identity restore and capture publication all recheck deletion
state. A source snapshot verified before a fence is no longer current.

The manual local deletion entry point verifies the original and its known
bundle members under the session lock before creating a fence. It checks
complete, exclusive job and intent associations inside the same database
transaction as fence publication. A separate retry accepts only the exact
previously committed fence. A same-ID pending capture bundle blocks the
manual request or the unfinished cleanup until its bytes are reconciled;
this covers the capture-copy path missed by the earlier source cleanup
trace. Unknown or shared bytes are preserved for review.

The developer app exposes **Delete Local Recording…** and **Retry
Deletions…** controls with explicit, identity-bound confirmation. It closes
the selected preview before deletion, reserves the cooperative processing
slot, restores the selection and draft after a rejected request, and reloads
from a fresh task after cancellation or failure. Already confirmed pending
IDs remain hidden and can be retried after restart. The confirmation and
completion status describe local cleanup and the separate handling required
for source packages, archive copies and other external copies.

Apple Silicon macOS validation reported 205 core and 115 app tests in the
normal native suite, including the opt-in cases skipped in that run. Three
Vision tests passed in the isolated run, and the focused native visual
fixture rendered the available action and the compact pending state in
light and dark appearances. The developer app build and seven documentation
tests passed. The final focused v14 migration and app deletion tests passed
again, including refusal of a pending-capture conflict, restoration of the
selection, and successful confirmed deletion and recovery. Additional
fixtures covered a job-only fence across independent readers, an already
verified file snapshot, a fence during export, prevention of restore with a
missing session, and an unavailable job store without modifying it. The
native renders prompted moving the delete action beside the selected title
and consolidating duplicate pending notices.

Release qualification remains open for actual process death and power-loss
at the cross-store boundaries, independently held media handles and active
recognition, safe reconciliation of unresolved pending capture duplicates,
app-controlled archive/remote replica deletion and retention reporting,
physical storage erasure, and interactive confirmation/accessibility testing.
DEL-01 across app-controlled external replicas remains open.
