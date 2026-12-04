# Native brand implementation

The [final Notion brand guidelines](https://app.notion.com/p/42ba81c704578114b53ade2273a7ef70)
govern this implementation. The current selected logo family supersedes historical explorations
on that page and the older artboard logos. The [native component contract](https://app.notion.com/p/42ba81c704578120a8d6d9d5a85edb86)
supplies the quiet native shell, hierarchy, semantic states and accessibility requirements.
This records implementation coverage, not a second feature backlog or a claim that the atlas's
unimplemented screens exist.

## Applied rules

- Recall Lime `#C7F547` with Ink `#172009` labels emphasizes one principal action per context.
  Light-logo Vivid Lime `#8CC900` stays inside the supplied artwork; it is never the UI accent.
  Selection/navigation remain neutral. Native semantic red/orange are contrast-adjusted for
  recording/errors and warnings; verified state is green; information uses blue-gray. All
  critical states include a symbol and text. No functional gradients, halos or looping motion.
- Porcelain/Graphite canvases and white/dark neutral surfaces follow the system appearance.
  Primary text, accessibility appearances, focus indicators, sheets and menus remain native.
  Metadata uses the published secondary-text references with native increased-contrast overrides. App controls use SF Pro, code/IDs use SF Mono, and elapsed time has tabular digits.
  The official Montserrat Bold wordmark is the kit's actual outlined artwork, never live text.
- Rich horizontal/vertical lockups switch by appearance and available space, retain aspect ratio
  and are padded for clear space. They appear in the library welcome and About context, not as
  repeated toolbar/sidebar decoration or as a recording indicator.

## Existing surface coverage

| Surface | Shared implementation and states |
| --- | --- |
| Library | Native split view/list; neutral selection; compact/regular layout; long filename, empty and filtered-empty states |
| Operations and recovery | Native progress/cancel; visible first library issue; remaining detail disclosed; preserved recovery controls |
| Recording | Idle, preparation, recording, pause, sealing, stopping, pending recovery, route warning; independent microphone meter and explicit absent remote/screen channels |
| Setup and alerts | Scoped native sheet, clear source/storage/authorization limits, one lime Start action, native cancel/default keyboard behavior; system alerts retain platform appearance |
| Source review | Scrolling metadata/provenance, system media/file previews, information/progress, green verified state, red verification failure and retry |
| Menu bar | Dedicated 18-point monochrome template, separate recording/paused/transition state, native actions and open-library command |
| About | Appearance-correct supplied lockup, version, development capability limits, license/third-party credits and links |
| App icon | Native ICNS with ten representations; rich approved Graphite master at large sizes and a dedicated flat small-size rendering |

## Asset fidelity and packaging

[Runtime brand resources](../src/RecollectApp/Resources/Brand/) retain the five imported PNGs
unchanged, their SHA-256 provenance, the source page/kit hash, and the supplied Montserrat OFL.
The halo-free dark treatment is selected for the functional app's restrained expression; the
approved light B artwork is used on light canvases. Neither wordmark is rebuilt or recolored.

The small template preserves all six supplied ribbon paths and all five unequal node ellipses,
including the accepted right curve and negative spaces. Only shading/masks/translucency are
removed for an opaque monochrome template; its framing is cropped without distorting geometry.
The SVG construction and vector PDF are retained together. It does not introduce an R or new edges.
`npm run build` regenerates the PDF from that editable SVG; `npm run check` rejects drift.
The [native icon builder](../scripts/build-brand-icons.swift) uses that template for 16/32-point
representations and the unmodified supplied app-icon PNG for larger representations. ICNS and
SwiftPM resources are assembled before the developer bundle is signed. No font install or
network access is needed at runtime.

## Verification

Native tests decode the actual bundled resources and measure foreground/background contrast in
light, dark and increased-contrast appearances. `BrandVisualTests` renders actual SwiftUI/AppKit
views on the macOS CI runner using synthetic local records only; it never starts a microphone.
CI retains native renders and every icon representation as the `native-brand-verification`
artifact for visual inspection. It covers regular/compact library states, setup, About,
all recorder phases, warnings, recovery, import progress, focus/disabled controls and semantic
notices in both appearances. Opting into renders via `RECOLLECT_SNAPSHOT_DIR` makes the native
check script temporarily set the macOS Increase Contrast preference for separate normal/contrast
test processes and restore its original value on exit. A probe verifies SwiftUI actually receives
each requested appearance; a window appearance alone is insufficient. Ordinary native checks do
not change that preference. Actual outcomes belong in [validation](validation.md).
