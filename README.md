<div align="center">

# Recollect
**Capture everything. Recall anything.**

A from-scratch, local-first application for turning authorized recordings into searchable, evidence-backed knowledge.

**[🚀 Build the native app](docs/development.md#build-and-run)** · **[🗺️ Architecture](docs/ARCHITECTURE.html)** · **[📚 Documentation](docs/README.md)**

[![Repository checks](https://github.com/venkate5hgunda/recollect/actions/workflows/checks.yml/badge.svg)](https://github.com/venkate5hgunda/recollect/actions/workflows/checks.yml)

![Recollect unified architecture overview](docs/images/architecture.svg)

</div>

> **Early development:** native file and folder import (picker or drop), a persistent local library and integrity-checked
> review are implemented, with matching saved content surfaced without merging imports. Development builds offer manual microphone recording and screen stills. macOS 15 and later offer display clips and segmented sessions with optional system audio and a separate microphone track. macOS 15.2 and later add the same audio choices for one selected app, plus clips and segmented sessions that save app audio and microphone in separate tracks without video. Live capture qualification is open.
> Selected-source tools request Apple on-device speech recognition for mono PCM16 WAV/CAF and audio from supported short screen clips. Local OCR reads saved screen images and selected clip frames. On macOS 26 with Apple Intelligence available, the app can draft an evidence-linked summary of an approved short transcript. Real recognition, generation quality, permissions and interactive review still need qualification. Two-sided meeting and phone capture, configurable scope and retention, and integrations remain open for v1.

**Review Original** plays supported PCM WAV, PCM CAF, MP3, and AAC-LC M4A audio from
a private snapshot verified against the saved checksum.
Capture session details provide **Previous Saved Segment** and **Next Saved Segment**
controls for segments visible in the library.

An experimental core job registry can record requests, fence leases, save bounded progress,
and track pause, resume and cancellation state. The app can show job status and request pause
or resume jobs. It does not provide a general worker dispatcher or grant authorization; the
separate explicitly confirmed local-speech action can produce and retain local outputs.

## ✨ Product direction

- Capture/import → validated, cited records → review, search and policy-selected destinations.
- One app with settings for ambient listening, capture, models, destinations and access.
- Verified original archives and controlled local storage; viewing copies are not backups.
- V1 local/API inference; optional AI-subscription access is **post-v1**.
- Independent implementation with simple boundaries, explicit recovery and maintainability gates.

## 🚀 Quick start

```sh
git clone https://github.com/venkate5hgunda/recollect.git
cd recollect
# macOS 14+, Xcode and Swift 6.1+
./scripts/check-native.sh
./scripts/build-macos.sh
open .local/app/Recollect.app
```

The [developer guide](docs/development.md) covers data locations, isolated test libraries and
implementation boundaries. For docs only, use Node.js 20+ and `npm run check` (no npm install).
Open [the architecture explorer](docs/ARCHITECTURE.html) offline; rebuild it with `npm run build`.

## 🧭 Repository guide

| Location | Contents |
|---|---|
| [src/RecollectApp/](src/RecollectApp/) | Native SwiftUI/AppKit application |
| [src/RecollectCore/](src/RecollectCore/) | Shared import, integrity and SQLite catalog |
| [src/architecture/](src/architecture/) | Explorer source content and template |
| [docs/](docs/) | Recollect architecture, PRD extensions and engineering standards |
| [docs/diagrams/](docs/diagrams/) | Mermaid drilldowns behind the unified map |
| [docs/images/](docs/images/) | Documentation assets |
| [scripts/](scripts/) · [tests/](tests/) | Build, validation and regression checks |

See [contributing](CONTRIBUTING.md), [agent instructions](AGENTS.md),
[security](SECURITY.md) and [third-party notices](NOTICE).
Recollect-owned code and documentation are [AGPL-3.0-only licensed](LICENSE).
Commercial use is allowed subject to the license's source-sharing obligations; this is not a
noncommercial license. See [licensing notes](CONTRIBUTING.md#licensing).
Third-party material retains its own notices. No upstream application source or submodules are included.
