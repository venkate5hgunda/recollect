# Offline diagram runtime

The [explorer](../ARCHITECTURE.html) loads the adjacent [Mermaid bundle](mermaid.min.js) locally. No CDN or network request is needed to open the generated documentation.

- Package: Mermaid **10.9.1**, downloaded in the preceding session from `https://cdn.jsdelivr.net/npm/mermaid@10.9.1/dist/mermaid.min.js`.
- Upstream: [Mermaid v10.9.1](https://github.com/mermaid-js/mermaid/tree/v10.9.1).
- License: [local MIT notice](mermaid.LICENSE), checked against the [upstream version](https://github.com/mermaid-js/mermaid/blob/v10.9.1/LICENSE); bundled dependency notices remain in the distributed bundle.
- The downloaded bundle is kept unchanged. This documentation is not a dependency-security audit.
- Distribution SHA-256: `61b335a46df05a7ce1c98378f60e5f3e77a7fb608a1056997e8a649304a936d6`.

To update, pin a version, obtain the exact distribution and license notices, review its license/dependency notices, then rerun every diagram-render and navigation check in [validation](../validation.md). The package is an offline documentation renderer, not a Recollect application dependency.
