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

## Imported media inspection · 2026-12-04

After verifying an original, the review screen asks macOS to inspect audio/video files for
protected content, playability, track counts and duration. Inspection and playback configure
AVFoundation to forbid references outside the container. A synthetic reference-movie test
[failed](https://github.com/venkate5hgunda/recollect/actions/runs/47475598854): the
restricted asset returned bytes inconsistent with the reference container's altered media,
even when tested before a permissive load. The permissive reader returned the separate
silent target's bytes. Do not rely on the restriction or ship this change until the behavior is resolved or
safely limited. An unavailable inspection is not labeled as encryption; neither a
track count nor playability proves a full decode or speaker coverage. A native test imports a
synthetic PCM WAV and invalid WAV bytes, checks the observed result and verifies the unreadable
original remains intact. [macOS CI](https://github.com/venkate5hgunda/recollect/actions/runs/47474434575)
passed 34 native tests, the contrast pass, app build and documentation checks at `3a6e265`.
Playable light, protected dark and unknown dark high-contrast component captures from the
[preceding run](https://github.com/venkate5hgunda/recollect/actions/runs/47474346311) were
inspected and legible. Actual keyboard/VoiceOver interaction, protected files, diverse formats
and external-reference behavior remain unqualified.

An interim preflight now permits AVFoundation review only for a canonical PCM WAV with a
direct data chunk and validated sizes; other media remains stored but cannot yet be reviewed
through the player. A synthetic external-reference MOV is rejected before AVFoundation is
invoked, while a deliberately permissive reader recovers the separate source's bytes.
[macOS CI](https://github.com/venkate5hgunda/recollect/actions/runs/47515486005) passed
36 native tests, the contrast pass, app build and documentation checks at `1da053a`.
File replacement or mutation between the gate and playback is not fenced; this remains a
do-not-merge finding. At `1da053a`, the narrow WAV gate also blocked media formats and
microphone CAF segments previously offered for preview, so it was
not v1-complete and should not ship as a silent feature reduction.

The draft additionally admits simple linear-PCM CAF containers. Synthetic files generated
by macOS AVAudioFile using both standard and recorder-equivalent PCM settings passed
inspection, and an added unknown chunk was rejected. The files' nonzero edit counters are
accepted. [macOS CI](https://github.com/venkate5hgunda/recollect/actions/runs/47516874909)
passed 37 native tests, the contrast pass, app build and documentation checks at `1af1a52`.
Actual AVAudioRecorder output and microphone devices have not been qualified. File mutation
between preflight and playback remains unfenced, and other media formats remain unavailable
in this draft. The unqualified-format notice was inspected in light and dark high-contrast
component captures from that run; actual keyboard and VoiceOver interaction remains unqualified.

A subsequent draft replaces path-based audio playback with a maximum 32 MiB in-memory snapshot.
The snapshot is opened without following a final symbolic link, checked against the saved byte
count and SHA-256, validated as a simple PCM WAV or CAF, and passed to an audio player as those
same bytes. It creates no review copy on disk. [macOS CI](https://github.com/venkate5hgunda/recollect/actions/runs/47551179173)
passed 38 native tests, including mutation after capture, checksum mismatch, size limit,
symbolic links and the external-reference fixture, plus the contrast pass, app build and
documentation checks at `ae66713`. The
playback controls were inspected in light, dark and both high-contrast appearances. The limit
is per review window; concurrent-window memory, cancellation timing, real playback devices,
keyboard and VoiceOver controls, long-file streaming, and non-audio formats remain unqualified.
Non-media Quick Look still uses the existing path-based flow and is not covered by this mitigation.

A follow-up expands the in-memory PCM WAV preflight to allow bounded JUNK/PAD padding and a
small allowlist of INFO metadata chunks. Unknown chunks, malformed sizes and unsupported
encodings remain rejected. [macOS CI](https://github.com/venkate5hgunda/recollect/actions/runs/47551796572)
passed 39 native tests, the contrast pass, app build and documentation checks at `7864dde`.
Broader WAV variants, other formats, long-file streaming and real-device playback remain
unqualified.

A further draft adds bounded IEEE-float and extensible PCM WAV headers, validates their exact
subformat identifiers and frame counts, and rejects unsupported subtypes and malformed
extensions. [macOS CI](https://github.com/venkate5hgunda/recollect/actions/runs/47552448965)
passed 40 native tests, the contrast pass, app build and documentation checks at `7bea68d`.
[Follow-up CI](https://github.com/venkate5hgunda/recollect/actions/runs/47552804062) passed
41 native tests and the build at `ce3cfe9`, including integer extensible PCM and ordinary
WAVEFORMATEX fixtures. Compressed WAV, broader media formats, long-file streaming, and
real-device playback remain unqualified.

A further draft admits bounded, structurally valid MPEG Layer III audio with no ID3v2 tag or
with a small allowlist of unmodified text-only ID3v2.3/v2.4 fields. Unknown metadata and
malformed frames are rejected before the in-memory decoder. A synthetic tone fixture and
negative cases passed in [macOS CI](https://github.com/venkate5hgunda/recollect/actions/runs/47553410626):
42 native tests, the contrast pass, app build and documentation checks passed at `408c97a`.
MP3 compatibility beyond this subset, gapless timing, audible playback, large files and other
media formats remain unqualified.

A further draft accepts bounded, embedded PNG/JPEG ID3 artwork with recognized signatures
and rejects external artwork URLs, mismatched signatures and unknown ID3 frame types.
[macOS CI](https://github.com/venkate5hgunda/recollect/actions/runs/47554160200) passed
43 native tests, the contrast pass, app build and documentation checks at `1d38df1`, including
synthetic PNG/JPEG artwork and link cases. Artwork rendering, broader ID3 variants, audible
playback and large files remain unqualified.

A synthetic macOS experiment checks whether AVAudioPlayer can initialize from an already
unlinked PCM WAV while its read-only file descriptor remains open. [MacOS CI](https://github.com/venkate5hgunda/recollect/actions/runs/47554754626)
passed 44 native tests and the build at `37f3e7d`. It is not integrated into the app and does
not establish audible playback, bounded resource use, source-race handling or support for other
formats.

A subsequent draft introduces an unintegrated file-backed snapshot primitive with a 4 GiB
per-file bound and a 512 MiB free-space reserve. It creates a private file, unlinks it before
writing media bytes, copies in bounded chunks, verifies the source size and SHA-256, and keeps
only a descriptor until release. The first test exposed a shared descriptor-offset interaction
after player initialization; a follow-up uses bounded positional reads. Synthetic tests for
descriptor playback initialization, post-copy source mutation, hash mismatch, symlinks,
cancellation and cleanup passed in [macOS CI](https://github.com/venkate5hgunda/recollect/actions/runs/47555575886):
46 native tests, the contrast pass, app build and documentation checks at `5644965`.
This is not yet wired into review: disk pressure races, concurrent snapshot budgets,
actual output, large-file performance, crash behavior and broader format preflight remain
unqualified.

The draft adds bounded, cached positional reads so the existing WAV, CAF and MP3 preflights
can inspect a held file-backed snapshot without loading its whole contents into memory. New
synthetic tests compare memory and file-backed checks across cache boundaries and preserve the
snapshot after source mutation. [MacOS CI](https://github.com/venkate5hgunda/recollect/actions/runs/47556069986)
passed 47 native tests and the app build at `dee4231`. Large-file performance and cancellation
during preflight remain unqualified.

The draft now serializes file-backed snapshot copying within one process and rechecks its
512 MiB free-space reserve during and after the copy. Synthetic tests for a concurrent copy
and a simulated free-space drop passed in [macOS CI](https://github.com/venkate5hgunda/recollect/actions/runs/47556789559):
49 native tests and the app build at `22cb2f1`. This is not a cross-process or system-wide disk
reservation; other writers can still consume space between checks.

The current candidate connects files above 32 MiB to the file-backed preparation and keeps
the unlinked descriptor alive while the audio player is open. A synthetic WAV just above the
threshold, unsupported input and snapshot independence passed in
[macOS CI](https://github.com/venkate5hgunda/recollect/actions/runs/47557169005): 51 native
tests, the contrast pass, app build and documentation checks at `a7df8c5`. The temporary-space
notice was inspected in light and high-contrast dark component captures. A follow-up schedules
preparation at utility priority; [macOS CI](https://github.com/venkate5hgunda/recollect/actions/runs/47557546916)
passed 51 native tests, the contrast pass and app build at `b071b14`. Priority is a scheduling
hint, not measured capture protection. Other media formats,
files above 4 GiB, actual audio devices, extended runs, crash behavior, memory and disk-pressure
races, and interactive accessibility remain unqualified.

A further draft adds a strict preflight for a single self-contained AAC-LC M4A track. It
rejects external data references, URL-bearing elementary-stream descriptors, encrypted sample
entries, video handlers, unknown boxes and malformed/truncated structures. Synthetic AAC and
negative cases, in-memory and file-backed preflight, and decoder initialization passed in
[macOS CI](https://github.com/venkate5hgunda/recollect/actions/runs/47562218788): 52 native
tests, the contrast pass, app build and documentation checks at `1e711ad`. [Follow-up CI](https://github.com/venkate5hgunda/recollect/actions/runs/47562627145)
passed 52 native tests and the build at `15fb004`; it confirms that a deliberately permissive
reader reaches the separate target in the synthetic external-reference fixture while review
preparation rejects it. The unqualified-format notice was inspected in light and high-contrast
dark component captures. Multiple tracks, other codecs, audible output and real-world M4A
compatibility remain unqualified.

A follow-up draft permits a bounded allowlist of UTF-8/UTF-16 text-only M4A metadata values.
Unknown metadata item types, unsupported data encodings and malformed text remain rejected.
Synthetic title/artist and negative cases passed in [macOS CI](https://github.com/venkate5hgunda/recollect/actions/runs/47563124360)
at `1c13204`: 53 native tests, the contrast pass, app build and documentation checks. The first
attempt failed to upload its screenshot artifact due to DNS resolution; the failed-job retry
succeeded. External references, alternate tracks and unqualified codecs remain rejected; artwork
and broader metadata remain unqualified.
