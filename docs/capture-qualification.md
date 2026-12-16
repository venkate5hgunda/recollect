# Native capture qualification

Updated December 15, 2026. Source requirements: CAP-01–06, NFR-01–04/09/12/13 and Section 9 of the
[canonical PRD](https://app.notion.com/p/422a81c70457811380c0dfc8696360c9).
This is an implementation/evidence record and repeatable test procedure, not another backlog.

## Platform boundary

The current Cloud executor is Linux x86_64, without Swift, Xcode, macOS frameworks, microphones
or Mac-routed calls. It cannot qualify native recording, permissions, device behavior or playback.
The package's macOS 14 minimum is unchanged; it is a deployment target, not a support claim.

Apple documents [AVAudioRecorder](https://developer.apple.com/documentation/avfaudio/avaudiorecorder)
for recording, device-side duration limits and metering. The first adapter uses it for the
system default microphone. The app reads the default input's Core Audio UID and nominal rate;
these describe the observed default route, not independently verified hardware provenance.

[ScreenCaptureKit](https://developer.apple.com/documentation/screencapturekit) provides screen
and audio samples. Apple's [current capture sample](https://developer.apple.com/documentation/screencapturekit/capturing-screen-content-in-macos)
requires macOS 15 and includes microphone output; do not copy its availability assumptions
into a macOS 14 path. [Core Audio process taps](https://developer.apple.com/documentation/CoreAudio/capturing-system-audio-with-core-audio-taps)
provide process/group output capture, with the sample requiring macOS 14.2 and a system-audio
usage description. Neither mechanism proves a particular meeting/browser/phone route works.
The image and short-video adapters use the macOS picker and ScreenCaptureKit. The short-video
flows can record system audio or selected-app audio, with an optional separate microphone.
The Core Audio process-tap and Mac phone-call routes still need implementation and qualification.

## Implemented slice

Explicit Record Microphone → authorization notice → Start → microphone permission if needed →
short local CAF segments → bounded probe/read → existing immutable session bundle/hash commit →
native library review. Each segment is a separate library item with a shared capture session
UUID, index, wall-clock start, monotonic offset, duration, observed default-input UID and recovery flag.
No remote channel is inferred from microphone energy or speaker bleed.
The offset/wall time are sampled during draft preparation before the device starts; they are
approximate timeline references, not first-frame timestamps or qualified synchronization.
Each explicit Start/Resume also creates a user-confirmation reference with time, notice revision
and the exact microphone/local-storage settings revision. Automatic segments retain that reference;
resuming creates a fresh one. These records do not prove participant consent or implement a general
data-scope/organization-policy engine. Unknown settings/notice/draft revisions fail closed on recovery.

- The device stops each segment after four seconds. Sealing/copying/hashing happens with the
  microphone off, then the next segment starts. This deliberately has gaps and is not continuous
  meeting capture. Offsets retain those gaps; review does not concatenate them away.
- Privacy Pause and Stop stop/close the recorder before asynchronous persistence. Pause releases
  the device; Resume explicitly rechecks permission, default input and storage. A pause/stop
  arriving during permission or filesystem work prevents the pending device start.
- The menu bar shows recording status and elapsed time. Its microphone controls remain
  accessible after the main window closes. App menu shortcuts are Command-Shift-P for
  privacy pause and Command-period for stop. Normal quit awaits sealing.
- A 200 ms meter task exists only while recording. Roughly once per second it checks the default
  route/rate, permission and free storage; changes pause rather than silently continuing.
  A 128 MB free-space reserve is an implementation guard, not a qualified retention policy.
  Sleep notification pauses; wake never automatically records. Silence warnings are heuristic.
- Pending capture intent/audio is private and preserved across failures. Recovery is explicit,
  reads bounded audio buffers, rejects invalid/linked sources and imports under the draft's stable
  ID. A retry after publication verifies accepted and pending bytes before cleaning pending data.
  Empty/corrupt pending files remain on disk with an actionable message; no silent deletion.
- A live draft retains an exclusive OS directory lock through finalization. Discovery and recovery
  skip/reject active writers across app instances; process exit releases ownership. Preparation
  failure/cancellation can clean a confirmed empty, unstarted draft, while captured or unknown
  bytes remain. Tests exercise independent service instances against real filesystem locks.
- Schema 1 imports still decode. Schema 2 adds optional capture provenance; the SQLite catalog
  remains rebuildable. No model, account, destination, ambient detection or subscription is invoked.

## Still-image capture

Save Screen Image opens a flow for one system-selected window or display. Source selection and
the Save Image action are separate. The resulting PNG is imported as a private library original.
On a physical Mac, verify picker cancellation, permission denial, window closure after selection,
and replay for each source type. Check that closing the sheet before import discards a late
capture and that microphone recording waits for any active screen operation to return.
Abrupt termination during staging can leave a private temporary PNG.

## Short video and independent audio tracks

On macOS 15 and later, choose system audio explicitly for a display clip or segmented session.
A separate option also records the current microphone. On macOS 15.2 and later, the picker
offers the equivalent options for a single selected application. Segmented sessions have
recording gaps while each file is saved.
During a clip, Recollect checks free space on the draft's volume about once per second.
If free space drops below 128 MiB or capacity becomes unreadable, capture stops, the
writer attempts to finalize the current segment, and any draft remains available for
recovery. Starting again requires an explicit action.
System audio can cover multiple apps. Selected-app audio can cover multiple windows or tabs
within that app. Each paired MOV preserves video, the requested output-audio track, and the
microphone as three independently identifiable tracks. Review can play either audio track
alone, or both together. Local transcription requires an explicit choice of one verified track.
For paired capture, the status stays at Preparing until the writer has accepted a
sample from every requested track. A track sample can contain silence. The capture sheet
and menu bar report the affected audio source when no recent samples arrive or when supported
PCM samples remain quiet. Monitoring reports missing samples after about one second and
quiet PCM after two seconds. A warning icon in the menu bar signals that a source needs
attention. The capture sheet and menu list the affected sources. The warnings clear when
samples resume or signal returns. Capture continues while a warning is visible. Saved
audio still needs independent replay checks. [Apple Core Media sample-buffer API](https://developer.apple.com/documentation/coremedia/cmsamplebuffer)

After selecting an application, use **Capture Audio Without Video** to record a clip or start a
segmented session with independent application and microphone tracks. The saved MOV has no
video track. macOS still requires screen and system audio recording permission to select and
capture the application. Verify both tracks on a physical Mac before qualifying any phone
or meeting route.

The [selected-app integration workflow](https://github.com/venkate5hgunda/recollect/actions/runs/49474817295)
reported 255 native tests, passed both isolated Vision tests and built the app. Its fixture checks
the selected application and microphone identifiers, rejects a system-audio track for the wrong
capture intent, and reopens the archived track roles. The
[forced-exit workflow](https://github.com/venkate5hgunda/recollect/actions/runs/49474547399)
reported 254 native tests. Its fixture kills a separate process holding the capture-directory
lock after that process writes a sealed MOV. Recollect then recovers the exact written bytes.
Forced exit while ScreenCaptureKit is still encoding and abrupt power loss remain untested.

### Independent audio replay

1. Choose a display, then record system audio and the microphone. Use distinguishable test
   patterns on the speaker/system path and on the microphone. Include a repeated simultaneous
   audiovisual marker with an independently recorded reference time.
2. Play only system audio, only microphone, then both. Compare file-relative track start and
   duration against the reference and check each individual track for expected signals and gaps.
   Separate playback cannot remove sound physically picked up by a microphone.
3. Repeat with a single selected app. Play a different test pattern in an unrelated app. Confirm
   that the unrelated signal is excluded from the selected audio track and document same-app
   windows, browser tabs and subprocess behavior. The microphone may still hear room sound.
4. Try permission denial, Stop while permission is pending, an input disappearing during
   recording, privacy pause, sleep, and abrupt termination. Reopen and check accepted or pending
   media, file integrity, and what coverage is lost. Record interruption and sync measurements.
5. Repeat with segmented display and application audio sessions. Measure the gaps during
   saving, confirm both tracks replay across successive segments, and verify that privacy
   pause releases capture until an explicit resume.
6. Repeat with **Capture Audio Without Video** for both a clip and a segmented session.
   Verify that each saved MOV has two playable audio tracks and zero video tracks, then
   export and restore a source package and compare hashes.
7. Keep one audio source active while silencing the other, then restore its signal. Repeat
   for both tracks and a missing source. Inspect the capture sheet and menu bar for the
   named source and verify replay independently of the warnings.
8. Use a disposable library volume to cross the storage reserve after a segment starts.
   Check that capture stops, no new segment begins, and captured bytes and earlier
   accepted segments are preserved. Confirm recovery after freeing space.

## Hardware acceptance procedure

Use a disposable library as described in [native development](development.md#build-and-run).
Record exact macOS/build, chip, app revision, input/output device and sample rate with each result.
Use an authorized, non-sensitive fixture. Results require replay, not just a moving meter.

1. Deny microphone permission: Start fails visibly and no device begins recording. Grant access
   and explicitly start again. Stop during a pending permission prompt; granting later must not start.
2. Record distinguishable phrases, pause with Command-Shift-P, speak a private marker, resume,
   then stop. Review every saved segment: phrases present, private marker absent, offsets show gaps,
   remote channel labeled absent. Repeat privacy pause during preparation and segment sealing.
3. Close the main window while recording. Verify the menu-bar status and elapsed time,
   including VoiceOver, and use its pause and stop controls. Quit during recording and
   during sealing, then reopen and verify committed segments. No microphone may restart on launch.
4. Force-kill during an active segment and after publication. Reopen, explicitly recover pending
   audio, replay it, verify checksums and retry recovery without duplicate items. A readable partial
   CAF does not prove full pre-crash coverage. Active/unflushed audio loss is not qualified.
5. Remove/reconnect USB/Bluetooth/AirPods inputs, switch default input and sample rate, mute,
   revoke permission, and sleep/wake. Confirm a visible limitation/pause and explicit resume;
   verify actual saved audio. The polling interval is not a guaranteed interruption deadline.
6. Exercise low space/write failures on a disposable volume: pause/failure must preserve pending
   and accepted bytes. Measure privacy latency, gaps, resource use and long-session behavior.

## Route evidence

| Route | Evidence in this change | Advertised support |
| --- | --- | --- |
| Default built-in microphone | Adapter implemented; hardware replay unexecuted | Development slice only |
| Wired/USB, Bluetooth/AirPods microphone | Default-route observation implemented; hardware tests unexecuted | Unqualified |
| Window/display still images | Picker and single-frame adapter implemented; synthetic PNG import verified | Development slice only |
| Screen/window/display video | Short-clip adapter and silent segmented sessions; synthetic MOV storage and recovery verified | Development slice only |
| System/application audio with optional microphone | Explicit clips and segmented sessions; synthetic track verification and selection covered | Development slice only |
| Selected application and microphone, audio only | Explicit clips and segmented sessions; separate audio tracks required | Development slice only |
| Zoom/Teams desktop; Meet/Teams/Zoom browsers | No two-sided replay | Unqualified |
| Incoming/outgoing Mac-routed phone and FaceTime audio | No two-sided replay for any device route | Unqualified |

For each future two-sided route, retain independently identifiable near/far source tracks, replay
both speakers, measure alignment, test unrelated app/tab audio and interruptions, and record exact
app/browser/OS/device versions. Never promote an API's existence, mic meter or CI pass to route support.
