# Security and privacy

Recollect is in early development. The native import/library/review slice and offline
architecture explorer work locally; application release security is not yet qualified.
The developer app has no capture, model or upload path. Imported originals/manifests are
private-permission local files, **not application-encrypted storage**. Do not use sensitive
recordings until encryption and release security are qualified. Checksums verify integrity,
not confidentiality. Developer bundles are ad-hoc signed, not sandboxed/notarized releases.

Do not put credentials, private recordings, transcripts, account identifiers or personal paths
in public issues. For sensitive reports, contact the repository owner through their GitHub
profile to arrange a private reporting channel before sharing details. No monitored security
mailbox, private advisory channel or response-time commitment is claimed here.

Only the current `main` development code/tooling is maintained. The offline Mermaid runtime is
pinned with its license notices; its inclusion is not a dependency-security certification.
Use trusted, reviewed diagram sources, not arbitrary untrusted Mermaid input.

Future application work must validate capture consent, temporary-buffer expiry, deletion
cascades, local encryption, remote-processor approval and least-privilege destination access
before enabling those features. See the [architecture and gates](docs/recollect.md).
