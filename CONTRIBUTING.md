# Contributing

This repository contains an early native macOS application and its technical documentation, not a shipping recorder.
Start with the [documentation index](docs/README.md) and [repository instructions](AGENTS.md).

## Local workflow

Native work uses Swift 6.1+, Xcode and macOS 14+. Follow the [developer guide](docs/development.md).
Use the local build/cache paths in the scripts; retain the resolved GRDB dependency and notices.

```sh
./scripts/check-native.sh
./scripts/build-macos.sh
```

Documentation tooling uses Node.js 20 or later with no npm dependencies or install step.

```sh
npm run build
npm run check
```

Open [the offline atlas](docs/ARCHITECTURE.html) directly in a browser. Keep its adjacent
[vendored runtime](docs/vendor/README.md). Source UI/content lives in `src/architecture/`;
edit that and the Mermaid sources rather than the generated HTML.

Keep application implementation under `src/` as it is introduced, tests under `tests/`,
documentation under `docs/`, and related artwork under `docs/images/`. Do not add placeholder
application modules just to fill a directory. Retained external-project research belongs in
ignored `docs/local/`; temporary investigation belongs in `.local/`. Source clones stay outside
this repository. Keep public attribution brief; no submodules or upstream application code.
Implementation is from scratch; follow the [engineering gates](docs/engineering.md).
UI is native SwiftUI/AppKit. Keep domain/storage services separate from views, perform file IO
off the UI executor and test through real temporary filesystem/SQLite paths. Product tracking
belongs in Notion, not implementation comments or tests.

## Reviews

- Link the requirement or decision; identify behavior and scope changes.
- Preserve eligibility, deletion, privacy, account and evidence boundaries end to end.
- Mark unqualified platform/vendor claims as such; never call a design target a benchmark.
- Update related source mappings, diagrams, prose and tests together.
- Run checks, inspect generated output, and browser-test changed interactions.
- Keep credentials, recordings, transcripts and personal paths out of commits and issues.
- Preserve third-party licenses and notices. Do not copy reference application code without
  an explicit licensing decision and compatibility review.

Use focused commits and pull requests. Changes to release scope, licensing or data disclosure
require owner confirmation. Do not create external tickets on someone else's behalf.
