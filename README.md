<div align="center">

# Recollect
**Capture everything. Recall anything.**

A from-scratch, local-first application for turning authorized recordings into searchable, evidence-backed knowledge.

**[🗺️ Explore the architecture](docs/ARCHITECTURE.html)** · **[📚 Documentation](docs/README.md)**

[![Documentation checks](https://github.com/venkate5hgunda/recollect/actions/workflows/checks.yml/badge.svg)](https://github.com/venkate5hgunda/recollect/actions/workflows/checks.yml)

![Recollect unified architecture overview](docs/images/architecture.svg)

</div>

> **Design stage:** the offline architecture explorer works today; the recording application
> is not implemented yet. Production-grade quality is a release requirement, not a current claim.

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
# Node.js 20+; no dependencies or install step
npm run check
```

Open `docs/ARCHITECTURE.html` directly in a browser; it works offline with the included
Mermaid runtime. To change the explorer, edit its source and run `npm run build`.

## 🧭 Repository guide

| Location | Contents |
|---|---|
| [src/architecture/](src/architecture/) | Explorer source content and template |
| [docs/](docs/) | Recollect architecture, PRD extensions and engineering standards |
| [docs/diagrams/](docs/diagrams/) | Mermaid drilldowns behind the unified map |
| [docs/images/](docs/images/) | Documentation assets |
| [scripts/](scripts/) · [tests/](tests/) | Build, validation and regression checks |

See [contributing](CONTRIBUTING.md), [agent instructions](AGENTS.md),
[security](SECURITY.md) and [third-party notices](NOTICE).
Recollect-owned code and documentation are [MIT licensed](LICENSE). Included third-party
material retains its own notices. No upstream application source or submodules are included.
