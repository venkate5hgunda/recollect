# D-12 · One app, settings-driven behavior

**Confirmed:** December 2, 2026. Recollect is one application with one feature set.
There are no Personal/Work products, separate binaries or edition-based feature gates.
This supersedes the earlier two-build decision and fixed work-only ambient scope.
The settings contracts and acceptance details below are proposed, not implemented.

Ambient listening, capture/import, knowledge/search, model access, destinations and agent
access are available through the same application, subject to settings, authorization and
feature qualification. V1 still uses local/API model access; subscriptions remain post-v1.
Different accounts or data restrictions do not create another product or feature tier.

## Configuration surface

| Settings area | Behavior controlled |
|---|---|
| Capture | Sources, manual/automatic triggers, ambient enablement, authorized contexts and explicit privacy pause |
| Ambient scope | What content is eligible to keep, exclusions, mixed/uncertain handling, temporary buffer bounds and expiry |
| Models | Per-role local/API choices, network permission, provider/account consent, resource budgets and authorized fallback |
| Storage | Local retention, cache bounds, pins, verified-archive rules, restoration and deletion policies |
| Destinations | Exact accounts/tenants/channels, artifact routing, visibility, upload automation and applicable data restrictions |
| Knowledge/access | Indexing and retrieval options, project/data scope, approved CLI/MCP clients and any external disclosure |

No mandatory named modes, profile framework or separate stores are required to represent
these settings. Storage and network choices are independent: choosing a cloud destination
does not authorize cloud model processing, and local MCP transport does not authorize the
receiving assistant's external processing. Applicable account/organization restrictions and
capture authorization remain constraints, not settings that can silently be bypassed.

## Ambient eligibility, not a global work/non-work rule

Authorized listening → bounded encrypted temporary speech → provisional transcription →
classification against the configured capture scope:

- **Eligible:** accept and process under current settings.
- **Out-of-scope:** exclude from durable knowledge and delete content-bearing material by deadline.
- **Mixed:** accept only reliably separated eligible spans; unresolved spans remain uncertain.
- **Uncertain:** bounded review and expiry unless explicitly accepted within allowed scope.
- **Restricted:** quarantine outside general search, agents and publishing until authorized.

A work-only filter is possible when configured, but personal content is not inherently
ineligible. Classifier confidence never grants recording or disclosure authorization.
Ambient listening has a visible indicator and immediate privacy pause. Expiry must work
without the classifier/network. The earlier 15-minute exclusion and 24-hour uncertain-expiry
values remain proposals requiring approval, not confirmed defaults or measured guarantees.

The internal encrypted staging buffer measures a span's maximum age from its earliest
captured sample. It rejects expired spans before staging, including after a delayed
handoff. Expiry, authorization changes, and eligibility decisions cancel provisional
recognition and fence late results. Live microphone input still needs integration.

## Effective settings and change safety

Use one application identity and ordinary application storage. Each connection retains its
own credential/account/tenant identity; filtering by project or data scope must not rely on
which binary was launched. A separate app ID, database or Keychain namespace per edition
is no longer a requirement.

Carry a non-secret `settings_revision`, capture/data scope and authorization provenance
through sessions, queued jobs, output revisions and delivery records. Revalidate current
permissions and account identity at enqueue, dispatch, retry/resume, retrieval, upload,
restore and eviction. A queued snapshot does not grandfather a revoked permission.
Results retain the settings/model/prompt/schema provenance that produced them.

New settings apply to future operations. Changing a capture filter does not silently relabel
or delete accepted history; bulk reclassification, retention changes, migration/backfill and
other destructive effects need an explicit preview/confirmation. Explicit deletion,
reclassification or consent revocation still immediately restricts future access and fans out
to affected artifacts, jobs, indexes, graph evidence, caches and app-controlled replicas.
Do not revive deleted content when scope broadens. Preserve unaffected evidence and records.

No provider, account, tenant or billing fallback happens merely because another connection
is available. A destination or model route must be both configured and authorized for the
specific data. Missing permission, expired credentials or unmet safety conditions produce
an actionable blocked/wait state, not automatic disclosure or data loss.

## Qualification and impact trace

Test the same binary with ambient disabled/enabled, different permitted capture scopes,
local/API model routing, allowed/disallowed destination accounts, index/MCP restrictions
and storage policies. Change settings while jobs, uploads, reads and eviction are pending;
verify fresh authorization checks, no silent account switching, accurate provenance,
unchanged historical classifications unless explicitly changed, and complete deletion cascades.

D-12 reaches admission/classes, dispatch and checkpoints, model selection, storage residency,
retrieval/cache filtering, destination routing, account credentials, schema fields, acceptance
gates, diagrams and generated documentation. It removes product variants, not privacy,
authorization, source fidelity or recovery requirements. Historical local research remains
unchanged and is not a current product specification.
