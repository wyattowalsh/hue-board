# Rendered web evidence · December 5, 2026

These are **React/Scriptable web checks using synthetic fixtures**, not native SwiftUI screenshots or physical iPhone results. The production offline pages ran in isolated Chromium **158.0.8127.88** with Python 3.11.2. No real Hue Bridge was contacted.

| Suite | Checks passed | Report |
| --- | ---: | --- |
| Animation UI | 98 | [regression-ui-results.json](regression-ui-results.json) |
| Everyday UI | 62 | [everyday-ui-results.json](everyday-ui-results.json) |
| Animation controller | 8 | [animation-e2e.json](animation-e2e.json) |
| Everyday controller | 26 | [everyday-controller-e2e.json](everyday-controller-e2e.json) |
| Touch gestures | 6 | [touch-ui-results.json](touch-ui-results.json) |
| **Total** | **200** | |

The UI scripts exercise widths of 320, 390 and 1024 CSS pixels, light/dark appearance, keyboard navigation, reduced motion, long text, empty/error states and offline assets. The new touch checks use actual Chromium CDP touch gestures to verify marker dragging, preserved fixture settings, zero lighting commands and scrolling from empty map space. The controller checks use the repository's Node mock hosts.

## Rendered samples

The three screenshots were visually inspected at 390 pixels. Text, primary controls and both themes remain readable without horizontal overflow. Native safe areas, VoiceOver, Dynamic Type and iPhone Safari behavior require separate Apple-device verification.

![Everyday lights, light appearance, synthetic fixtures](home-light-390.png)

![Everyday lights, dark appearance, synthetic fixtures](home-dark-390.png)

![Room layout with synthetic fixtures](room-light-390.png)

## Reproduction and provenance

The standard entry points are `pnpm test:ui`, `pnpm test:ui:everyday`, `pnpm test:e2e` and `pnpm test:e2e:everyday`. `HUE_BOARD_BROWSER` can select an installed Chromium executable. These commands rebuild development assets; they do not publish a Scriptable release.

Local browser startup was blocked by the execution environment's socket restrictions. The final runs therefore used [browser_remote_adapter.py](../../../tests/browser_remote_adapter.py) with an existing isolated browser. It replaces process startup and the asynchronous entry point, and matches Playwright's main-world evaluation semantics when the host uses Patchright. Test assertions and fixture contents remain unchanged.

The [input manifest](remote-input-manifest.json) records SHA-256 hashes of all 14 transferred fixture, test, adapter and mock-controller files. The hashes were verified against the final local inputs before restoring the frozen published distribution. Retrieved evidence archive SHA-256: `c54e31a2d72ea346b0957353705517c9ac0c24e156fc5c356ece67dbf80571b0`.

See the [reliability review](../reliability-review-2026-12-05.md) for changes, native validation and outstanding device gates.
