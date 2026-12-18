# System Headroom token spine

System Headroom uses native SwiftUI semantic styles for platform behavior and a small custom layer for its default Porcelain Native appearance. Raw values live in `SystemHeadroom/UI/PorcelainPalette.swift`; views consume semantic roles rather than introducing local colors or spacing.

## Primitive tokens

### Color

Standard-contrast values meet WCAG AA (≥ 4.5:1 text, ≥ 3.0:1 non-text indicator bars). macOS Increase Contrast (`colorSchemeContrast == .increased`) deepens borders, text, and the accent role.

| Token | Light | Dark | Purpose |
| --- | --- | --- | --- |
| Porcelain 50 | `#FBF8F2` | — | Warm canvas |
| Porcelain 100 | `#F6F1E9` | — | Raised icon well and surface |
| Graphite 950 | `#1F2022` | `#171718` | Strong text and dark canvas |
| Graphite 600 | `#5E6163` | `#B2ADA3` | Secondary text |
| Amber AA | `#A34F00` | `#ED9E47` | Single brand accent (≥ 4.5:1 on canvas and selected tab) |
| Amber High Contrast | `#7A3800` | `#FAB861` | Accent when Increase Contrast is enabled |

### Spacing

`PorcelainSpacing` defines `4` (`xs`), `8` (`sm`), `16` (`md`), and `20` (`lg`) points. Dense list rows may use 2-point internal gaps while retaining the 4-point base rhythm.

### Type

Porcelain uses Dynamic Type text styles so typography scales with macOS accessibility settings:

- Display metric: system rounded, `@ScaledMetric` (`54` pt relative to `.largeTitle`, `%` at `30` pt relative to `.title`), regular, monospaced digits.
- Header title: `.title2`.
- Row title and value: `.title3` (semibold on the top consumer or accented stat row; monospaced digits on values).
- Row subtitle, usage detail, picker tab, port row name: `.body`.
- Section label and memory pressure badge: `.subheadline`.
- Child process row and footer timestamp: `.caption` (monospaced digits on values/timestamp).
- Disclosure chevron: `.caption2`, semibold.

### Radii

- Selected tab and icon well: `8` points.
- Segmented tab track: `11` points.
- Popover: supplied by the system window.
- Indicator bars and header notch: full capsule radius.

### Shadows

- Light icon well and selected tab: ambient `0 2 4 black/7%` plus direct `0 1 1 black/5%`.
- Dark mode: no drop shadows (`Color.clear`); rely on subtle `white/12%` border rings (stronger when Increase Contrast is enabled).

### Motion

- Mode/content and disclosure change: `150` ms ease-in-out.
- Value, list, and indicator bar change: `200` ms ease-in-out.
- Reduced Motion: disable animations (`nil`) and switch the headline `.contentTransition` to `.identity`.

### Z-order

The popover has only base content and native overlays. No custom numeric z-index scale is needed.

## Semantic tokens

| Role | Light | Dark |
| --- | --- | --- |
| Canvas | Porcelain 50 | Graphite 950 |
| Raised surface | Porcelain 100 | White at 7% |
| Text primary | Graphite 950 | `#FAF5EB` |
| Text secondary | Graphite 600 | Warm gray (`#B2ADA3`) |
| Border subtle | Black at 8% | White at 10% |
| Accent | Amber AA (`#A34F00`) | Amber AA (`#ED9E47`) |
| Indicator track | Black at 8% | White at 12% |
| Indicator fill | Black at 48% | White at 48% |
| Control track | Black at 4% | White at 5% |
| Control selected | White at 80% | White at 11% |
| Focus ring | `Color.accentColor` | `Color.accentColor` |

## Component tokens

- Porcelain popover width: `460` points (Classic compact: `340` points).
- Porcelain header and list horizontal padding: `20` points.
- Porcelain list height: fixed at `468` points, independent of content; header height scales via `@ScaledMetric` from `222` points.
- App icon: `32` points in a softly bordered optical well (`PorcelainIconWell`).
- Indicator: `3` points high; amber is limited to the header notch, selected metric, highest-ranked row, `Quit?` confirmation, and SSD health warnings.
- Footer controls: native buttons with `28×28`-point desktop hit targets, tooltips, and accessible labels.
