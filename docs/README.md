# Recollect documentation

**Capture everything. Recall anything.**

## 🗺️ Start with the architecture

**[Open the unified architecture explorer](ARCHITECTURE.html)** in a browser.
One persistent Recollect map connects nine component drilldowns: capture, admission,
processing, storage, retrieval, destinations, jobs, model access and policy.

The explorer runs offline with the adjacent [Mermaid runtime](vendor/README.md).
Inspect contracts, focused diagrams, requirements and open gates. Keyboard navigation,
deep links, browser history, zoom and SVG export keep the map navigable.

## 📚 Reading guide

| Document | Purpose |
|---|---|
| [Native developer guide](development.md) | Build/run, selected stack, storage contracts and implementation boundaries |
| [Architecture deep dive](recollect.md) | End-to-end responsibilities, durable contracts, policy and qualification gates |
| [One app and settings](settings.md) | D-12 decision, capture scope, account restrictions and change safety |
| [Engineering standards](engineering.md) | From-scratch direction, maintainability, quality gates and release evidence |
| [Destinations extension](prd-destinations-extension.md) | Routing, original archives, viewing copies, safe offload and restore |
| [Post-v1 subscriptions extension](prd-subscriptions-extension.md) | Future optional subscription model access; excluded from v1 |
| [Validation](validation.md) | Actual checks and remaining limitations |
| [Design inspiration](design-inspiration.md) | Brief attribution, not application dependencies |
| [Living PRD and feature backlog](https://app.notion.com/p/422a81c70457811380c0dfc8696360c9) | Canonical product requirements, decision history and feature backlog |

**Status**
Native import, library review, manual microphone recording, screen stills and short video-only
clips are available in development builds. Live capture qualification, models and integrations
remain open. See [Capture and device qualification](capture-qualification.md).
V1 uses local and/or approved API inference; subscription access and G-12 are post-v1.

## 🛠️ Maintain

Edit [content](../src/architecture/content.mjs), [template](../src/architecture/template.html)
or [Mermaid sources](diagrams/), then run from the repository root with Node.js 20+:

```sh
npm run build
npm run check
```

The [generator](../scripts/build-architecture.mjs) embeds local diagram sources into
[the generated page](ARCHITECTURE.html). Do not edit generated HTML directly.
No package installation or research checkout is required.

Permalinks use `#recollect/component/diagram`. Legacy product-name hashes resolve to the
corresponding Recollect view. Old reference-app hashes fall back to Recollect; those apps
are not public explorer lenses. Retained research lives only in gitignored `docs/local/`;
published docs, builds, tests and CI must not depend on it.
