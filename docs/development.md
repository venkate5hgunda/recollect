# Native macOS development

## Stack

The app follows the published [native brand implementation](design-language.md), including
appearance-aware kit artwork, native typography, semantic states and packaged icon resources.

Recollect uses SwiftUI/AppKit for native macOS UI and a shared Swift application core.
SQLite through [GRDB](https://github.com/groue/GRDB.swift/tree/v7.12.1) is an embedded,
rebuildable catalog; original bytes and versioned manifests remain in filesystem bundles.
There is no Electron, webview app shell, Python/Node application server or database daemon.
The Node tools in this repository generate documentation only.

The local-LLM direction is a managed, on-demand llama.cpp helper, not a currently installed
runtime. Speech, diarization, vision and embedding engines still require qualification.
Model processes must have bounded inputs, memory, concurrency and idle lifetime. No model,
cloud destination or external-agent server is implemented. A development microphone adapter is
implemented; [capture qualification](capture-qualification.md) states its evidence and limits.
Future subscriptions remain outside v1. Product scope and backlog live in the
[Notion PRD](https://app.notion.com/p/422a81c70457811380c0dfc8696360c9), not source comments.

## Build and run

Development baseline: macOS 14+, Swift 6.1+ and Xcode's macOS SDK. The minimum is a build
target, not a qualified capture/device support matrix. Use the selected Xcode toolchain.
SwiftPM downloads the exact dependency in [Package.swift](../Package.swift); retain the
resolved revision in [Package.resolved](../Package.resolved). No global package installation
is needed. Build/cache output goes under the already ignored `.local/` directory.

```sh
./scripts/check-native.sh
./scripts/build-macos.sh
open .local/app/Recollect.app
```

For an optimized developer build: `./scripts/build-macos.sh release`. The build creates an
ad-hoc-signed local application, **not** a sandboxed, notarized or distribution-ready release.
Do not install it over another app or treat this identity as a registered production bundle ID.

Normal data lives in `~/Library/Application Support/Recollect/`. To isolate a manual test,
launch a fresh process with a disposable library (quit the existing developer app first):

```sh
RECOLLECT_LIBRARY_PATH="$PWD/.local/manual-library" \
  .local/app/Recollect.app/Contents/MacOS/Recollect
```

## First working path

Open a segment from a capture session to use **Previous Saved Segment** and **Next Saved
Segment**. These controls follow saved segment order within the same session and honor the
active source, date, and search filters.

Import Files (⌘O), Import Folder, or drop local files and folders onto the library window → bounded copy/hash → committed session bundle → catalog reconciliation →
library selection → Verify/Review Original → AVKit or Quick Look preview. Imports preserve
the source file and record import time, not an invented meeting/capture date. Reimporting
the same bytes retains separate session provenance. The detail view lists other items with
matching saved size and SHA-256; this is a comparison of recorded hashes, not a fresh integrity
check. Use Review Original to verify bytes before relying on an item. Export Source Package creates a
new folder in an explicitly selected destination containing one original, its versioned manifest and
`SHA256SUMS.txt` for both files. It checks the saved hash and reads the copy and metadata back before
publication. Run `shasum -a 256 -c SHA256SUMS.txt` inside the package to check for later changes.
Checksums are not signatures and do not authenticate the package. Metadata includes filenames and,
for microphone segments, capture provenance including the input device identifier. A synced folder may
upload the package or a hidden partial folder left by interruption. This is not the complete portable
report; destination ACLs, external volumes, concurrent mutation and crash durability still require
qualification. Import Source Package accepts the Recollect source-package format, checks its
manifest, checksum list and original, and restores one recording without replacing an existing ID
or pending capture. Other files are ignored. A restored record stores the restore time and the
source-manifest hash in manifest schema 3, and labels package-supplied provenance as unauthenticated;
checksums are not consent or proof of origin. Previous restore chains are not retained as a complete
provenance history. Filename filtering is not transcript, semantic or knowledge-graph search.

The app starts empty. Selecting a file is the explicit import action; nothing is recorded,
inferred or uploaded automatically. Record Microphone opens a source/authorization notice;
only its Start action can request microphone permission and begin recording. It records only
the default microphone in short segments, with gaps while sealing; remote audio and screen
are absent. Privacy Pause releases the microphone and requires explicit Resume. Pending
audio can be recovered explicitly after failure/restart. See the [qualification procedure](capture-qualification.md).
Review verifies SHA-256 and length before preview. Unsupported preview formats may have
no preview; importing a file never executes it or launches its associated application.

### Verify a source package from the terminal

Build and run the read-only verifier from the repository root.

```sh
swift run --scratch-path .local/swift-build --cache-path .local/swift-cache \
  --config-path .local/swift-config --security-path .local/swift-security \
  recollect-cli verify-package "/path/to/source-package"
```

A valid package returns one JSON object with the recording ID, manifest schema,
manifest and original SHA-256 digests, byte count and saved-note presence. Invalid
packages return a nonzero status and a diagnostic on stderr. The verifier checks
only the selected package's declared members and avoids reading or changing a library.
Checksums describe the files observed during verification. Import verifies again
before publishing a restored recording.

## Storage and recovery

The experimental `JobStore` keeps queued request identities in `jobs.sqlite`, separate from
the rebuildable catalog. Its versioned key covers ordered source IDs/hashes and explicit
scope, policy, authorization, provider/account/tenant and processor identity/version references,
plus a caller-supplied digest of canonical non-secret processing settings. Use short,
non-secret ASCII identifiers; this store is not encrypted. Enqueueing is idempotent and does
not authorize or dispatch work. Bounded pages use a monotonic database sequence. Unknown,
newer, interrupted or malformed stores fail visibly and are not rebuilt automatically. The
store can claim, renew and release per-job leases with token/generation fencing and reclaim an
expired job by ID. These operations only protect database ownership; they do not dispatch work,
enforce policy or fence external writes. A persisted observed-time floor prevents an observed
backward clock change from reviving an expired lease; a forward jump can still expire leases early.
Database controls can request/acknowledge pause, requeue paused work, cancel a job and recover
expired leases in bounded batches. An interrupted pause recovers as paused. These transitions
do not stop a worker, delete sources, reverse external effects, or revalidate authorization;
worker integration must do those things before processing is enabled. A pending pause cannot
be withdrawn through resume until acknowledged or recovered. A cancelled identity stays cancelled. Terminal failures can be explicitly requeued with their
failure count preserved. A bounded retry monitor requeues due transient failures.
Start local transcription from the source recording. General background dispatch and
configurable policy enforcement remain open.
An owner may relinquish its lease into a resource, network or model wait at a checkpoint
boundary. Requeue requires the observed wait reason and lease generation, so an old wake
notification cannot release a later attempt. Pausing a wait changes it to paused; after resume,
the eventual dispatcher must reevaluate both the condition and current policy before work.
Wait records do not stop external work. App-owned observers reconsider network waits and due
retries; they do not establish endpoint reachability or replace dispatch-time policy and condition
checks.
Leased owners can save a bounded, non-secret ASCII cursor and observed unit counts with a
compare-and-swap revision; stale or expired owners cannot overwrite progress. Checkpoints
remain unencrypted metadata and must not contain transcript text, credentials or other sensitive
content. This is not an artifact commit, a policy check, or a guarantee that external effects
occur only once. Progress is nondecreasing within one job identity; callers must use a new job
identity for work that legitimately restarts from zero.

During an explicit local transcription, the recording shows completed and remaining
chunks. Recollect counts earlier committed chunks as it reuses them. After measuring two
newly processed chunks, it shows a range based on the fastest and slowest observed rates
and the remaining audio frames. The range assumes the remaining chunks need recognition
and excludes final transcript validation. Timing stays unknown with fewer observations.

The Background Jobs window shows worker claims and recorded failures separately. A claim
counts each time a worker takes ownership, including after an expired lease. A renewal keeps
the same claim. Review available transcripts from the source recording.
Database path replacement, actual power loss, backup/restore and multi-process hardening
remain unqualified; do not use this foundation for production processing.

- Each UUID session directory contains `manifest.json` and a separately named original.
  Paths inside manifests are relative and validated before resolution.
- Imports use private staging on the library filesystem. Publishing a completed directory
  is atomic, followed by parent-directory synchronization; SQLite is a separate operation.
  If post-publication synchronization fails, the error identifies an uncertain durable commit:
  reload before retrying rather than blindly importing twice. Reconciliation discovers
  committed manifests after an interrupted catalog update. Power-loss behavior is not qualified.
- The catalog is derived data. Invalid/unsupported manifests surface as library issues;
  healthy sessions remain visible. Staging directories are excluded, not blindly deleted.
  This first catalog reconciles all manifests on explicit load/refresh; it is not yet an
  incremental large-library index. A corrupt database produces an actionable failure rather
  than silently deleting it or replacing accepted source data.
- Filesystem permissions restrict the library to its owner. **Application-level encryption
  is not implemented**; permissions and checksums are not encryption. Use only appropriate
  non-sensitive test inputs until encryption and distribution security are qualified.
- Microphone drafts live under private `PendingCaptures/<UUID>/` directories. Valid closed CAF
  segments are probed and committed through the import store with stable IDs. Recovery preserves
  invalid/empty bytes for inspection; full crash/power-loss coverage remains unqualified.
  OS directory locks exclude active writers from recovery across instances. Failed/cancelled
  preparation removes only confirmed empty, unstarted drafts; audio/unknown bytes are preserved.
- No semantic deletion, remote offload, AI output or automatic retention exists yet. Do not
  infer these features from the target architecture.
- Import Folder or a folder drop selects a directory for the experimental folder-import path. It skips symbolic
  links and special files, refuses the app's own library, and limits nesting and entry count.
  Individual files commit independently; omissions are reported and committed imports are
  reconciled after cancellation. Media-format validation, Finder interaction and platform
  qualification remain open.

## Layout and tests

| Path | Responsibility |
|---|---|
| [RecollectApp](../src/RecollectApp/) | Native views, file selection, view state and preview lifetime |
| [RecollectCore](../src/RecollectCore/) | Import, manifest validation, integrity and catalog recovery |
| [RecollectCLI](../src/RecollectCLI/) | Read-only source-package verification |
| [Core tests](../tests/RecollectCoreTests/) | Real temporary-filesystem and SQLite integration tests |
| [App tests](../tests/RecollectAppTests/) | Native controller permission/cancellation and service-lifetime regressions |
| [macOS resources](../resources/macos/) | Bundle metadata and dependency notices |

Run native tests and the documentation checks before publishing changes. Keep file IO and
hashing off the UI executor; do not introduce polling or resident models for library browsing.
Measure idle/capture/inference/index/query workloads separately before claiming resource or
performance targets. Screen/audio capture, model quality, privacy, migrations and packaging
still require their own release evidence in [engineering standards](engineering.md).

Use **Edit Project and Tags** on a recording or saved segment to assign one project and
up to 20 tags. Expand **Projects and tags** above the library to combine these filters
with the source, date and filename or saved-note search. Names match without regard to
letter case. Saving checks the previous label revision; after an edit in another window,
refresh before retrying. Labels travel with the recording in source packages. Packages
with labels use manifest schema 11 and require a version of Recollect that reads it.

In **Settings → Archives**, name and select a local archive folder. Use **Test Folder**
to check that Recollect can open and write there. **Copy to Local Archive** creates a new,
verified source package after confirmation on the selected recording. A moved or replaced
folder requires reconnecting before the next send. Disabling or removing a destination
keeps previously created copies. Copying the same saved revision again verifies and reuses
its package. Changed saved notes or metadata produce a new revision. A changed archive package
causes a conflict and keeps the destination edit. Originals stay in the Recollect library, and
the manual local mirror needs no cloud account. Packages from earlier builds keep their
original names. The first copy of an older revision can create a new package with the
content-based name.

Use **Export Summary JSON** on an unreviewed local summary to save a structured copy.
The report includes the source digest and evidence chunk IDs, exact chunk ranges and
verbatim excerpts. Unknown action owners and due dates are written as JSON null.
Recollect rechecks the original and transcript approvals after the folder is chosen.
An identical retry reuses the existing file, and a conflicting edit in the destination
is preserved. Copies already exported remain in the destination after approval is revoked.

Local per-recording notes are stored in the session as a versioned note file. Saving uses a
revision check to reject edits based on an older saved version; unsaved text stays in memory
when switching recordings. A normal quit warns before discarding them and waits for note
operations to finish. Force quit or a crash can still lose unsaved edits. A source package includes
the original, metadata, checksums and any saved notes. Use **Bookmark Playhead** during verified
media review and save the note to keep the bookmark. Seeking checks the original and reads the
saved note again. Use **Reload Saved Notes** to see changes written from another app instance.
A reload asks for confirmation before discarding unsaved edits.

For a saved screen clip up to 10 seconds and 64 MiB, open **Review Original** and use
**Link Screen Frame at Playhead**. Save the note and expand **Saved screen frames** to reopen
the frame. Recollect checks the current saved note and decodes the frame from a verified copy of
the original. A source package carries the note's timestamp and digest along with the original,
so the frame can be opened after restore without a separate image file. Frame review uses local
media decoding and does not run text recognition.


A draft job-output API accepts one bounded UTF-8 text or JSON file per completed job. It stores
the file privately, verifies its bytes, and records its hash and location in the same database
transaction that fences completion by lease and checkpoint. Reads verify bytes again. This API
does not validate result semantics or enforce capture scope, current policy or authorization; no
worker or UI output consumer is enabled by it. A rejected or interrupted attempt can leave private
files, and ambiguous database commits deliberately preserve them. Cleanup, export, external
volumes, concurrent path replacement and power-loss recovery are not qualified.
