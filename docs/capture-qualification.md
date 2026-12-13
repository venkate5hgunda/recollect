# Native capture qualification

December 3, 2026. Source requirements: CAP-01–06, NFR-01–04/09/12/13 and Section 9 of the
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
The still-image adapter uses the macOS picker and ScreenCaptureKit. Video streaming,
system-audio and process-tap adapters remain open.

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
- A menu-bar status/control remains accessible after the main window closes. App menu shortcuts
  are Command-Shift-P for privacy pause and Command-period for stop. Normal quit awaits sealing.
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

## Hardware acceptance procedure

Use a disposable library as described in [native development](development.md#build-and-run).
Record exact macOS/build, chip, app revision, input/output device and sample rate with each result.
Use an authorized, non-sensitive fixture. Results require replay, not just a moving meter.

1. Deny microphone permission: Start fails visibly and no device begins recording. Grant access
   and explicitly start again. Stop during a pending permission prompt; granting later must not start.
2. Record distinguishable phrases, pause with Command-Shift-P, speak a private marker, resume,
   then stop. Review every saved segment: phrases present, private marker absent, offsets show gaps,
   remote channel labeled absent. Repeat privacy pause during preparation and segment sealing.
3. Close the main window while recording; use menu-bar pause/stop. Quit during recording and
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
| Screen/window/display video | API documentation reviewed; streaming adapter absent | Unavailable |
| System/application remote audio | API documentation reviewed; adapter absent | Unavailable |
| Zoom/Teams desktop; Meet/Teams/Zoom browsers | No two-sided replay | Unqualified |
| Incoming/outgoing Mac-routed phone and FaceTime audio | No two-sided replay for any device route | Unqualified |

For each future two-sided route, retain independently identifiable near/far source tracks, replay
both speakers, measure alignment, test unrelated app/tab audio and interruptions, and record exact
app/browser/OS/device versions. Never promote an API's existence, mic meter or CI pass to route support.
