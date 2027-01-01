# Icons and symbols across backends

> **Historical record.** See [current documentation](../../architecture/icon-symbols.md).

SwiftUI's `Image(systemName:)` references SF Symbols — Apple's icon font
that's shipped as part of every Apple platform. Non-Apple backends need
an equivalent story: a way to render small, crisp, semantically-named
icons (folder, search, arrow.left, …) consistently across platforms.

This document describes how SwiftOpenUI handles that on each backend,
and what's shipped vs. deferred.

## Design summary

| Backend | Icon source | Bundled? |
|---------|-------------|----------|
| macOS (native SwiftUI) | SF Symbols, provided by the OS | No bundle needed |
| GTK4 (Linux) | Material Symbols Rounded, bundled via `SwiftOpenUISymbols` target | Yes (~1.7 MB static) |
| Win32 (Windows) | Same as GTK4; registered process-locally with `AddFontResourceExW(FR_PRIVATE)` | Yes |
| Web (Wasm) | Same; `web/build-wasm.sh` serves the font in `fonts/` beside the pages, registered with `FontFace` (#164) | Yes (downloaded when a page first draws a symbol) |
| Android | Same; the fonts are assets of the app (`assets.srcDir` in `build.gradle.kts`), drawn with `Typeface.createFromAsset` | Yes |

macOS builds carry zero icon-font weight: SF Symbols are provided by the
OS and the native SwiftUI path draws them directly. Non-Apple backends
bundle Material Symbols because there's no system-provided equivalent
they can rely on universally.

## Why Material Symbols

Google's [Material Symbols][1] is the closest open-source peer to SF
Symbols: ~3,000 named icons under Apache License 2.0, shipped as TTF
fonts that render via OpenType ligature substitution (text "home" →
home-icon glyph). Works in any text-rendering stack that handles
ligatures (Pango, DirectWrite, HarfBuzz).

Alternatives considered:

- **Lucide / Feather / Heroicons** — fewer icons (~1,400 or less),
  different design language. Less SwiftUI-parity when app authors need
  a SwiftUI-concept-equivalent icon.
- **Bootstrap Icons, Phosphor** — similar constraints.
- **GNOME icon themes (Adwaita, etc.)** — system-provided but theme-
  dependent and inconsistent across distros; also not cross-platform.

Material Symbols covers roughly the same semantic space as SF Symbols
for common UI verbs and nouns, ships a single font file, and has no
licensing friction.

[1]: https://github.com/google/material-design-icons

## The `SwiftOpenUISymbols` target

The font ships inside a dedicated SwiftPM target named
`SwiftOpenUISymbols`, under `Sources/SwiftOpenUISymbols/`. Layout:

```
Sources/SwiftOpenUISymbols/
├── MaterialSymbolsResources.swift   ← public Bundle.module accessors
└── Resources/
    ├── MaterialSymbolsRounded-Regular.ttf   (~1.7 MB static font)
    ├── LICENSES/
    │   └── Material-Symbols-Apache-2.0.txt
    └── README.md                    ← upstream provenance & regen steps
```

### Platform gating

The target is declared inside `#if os(Linux)` in `Package.swift` —
meaning macOS and Windows package resolutions **don't see the target at
all**. This is deliberate: SwiftPM resource declarations are not
platform-conditional within a single target, so to guarantee zero icon-
font weight in macOS app bundles, the target has to be absent rather
than conditionally-bundled. Other backends (Win32, Web, Android) will
adopt the target in follow-up milestones, each gated to its own
platform.

### Consumption

Backends that need the font import `SwiftOpenUISymbols` and ask for a
file URL:

```swift
import SwiftOpenUISymbols
let fontURL = MaterialSymbolsResources.roundedRegularFontURL
```

The backend then registers the file with its platform-local font
registry **process-locally** — never installed to the user's system
fonts directory. Process-local registration means the font is visible
only to the running Swift process, disappears on process exit, and
doesn't collide with any system or user-installed Material Symbols
fonts the user may already have.

Platform-specific registration APIs:

| Platform | API | Flag |
|----------|-----|------|
| Linux (FontConfig) | `FcConfigAppFontAddFile(FcConfigGetCurrent(), path)` | App-scope by default |
| Win32 | `AddFontResourceExW(path, FR_PRIVATE, NULL)` | `FR_PRIVATE` |
| Web | `new FontFace(name, url)` + `document.fonts.add(...)` | Per-document |
| Android | `Typeface.createFromAsset(assetManager, "...")` | Per-process |

GTK4's `GTK4Backend.run()` performs this registration once at process
startup before constructing the `GtkApplication`:

```swift
public func run<A: App>(_ appType: A.Type) {
    gtkRegisterBundledIconFont()
    let gtkApp = gtk_application_new(...)
    ...
}
```

## Upstream provenance

The committed TTF is not the upstream variable font (~14.8 MB); it's a
static single-instance derived from it via `fontTools.varLib.instancer`
at axes `wght=400, FILL=0, GRAD=0, opsz=24`. This drops size to
~1.7 MB while keeping all ~3,000 glyphs at Regular weight, outlined
(non-filled) variant.

Regeneration is automated by `Scripts/update-material-symbols.sh`.
The script pins a specific upstream commit SHA (documented in
`Sources/SwiftOpenUISymbols/Resources/README.md`) so re-runs produce
byte-identical output until a maintainer explicitly bumps the SHA.

### License

Apache License 2.0 (upstream's license, unchanged). Bundled in two
places for discoverability:

- `Sources/SwiftOpenUISymbols/Resources/LICENSES/Material-Symbols-Apache-2.0.txt`
  — ships inside the resource bundle so any app can surface it at
  runtime (in an About / Credits dialog, say) by reading it via
  `Bundle.module`.
- `LICENSES/Material-Symbols-Apache-2.0.txt` at the repo root —
  standard third-party-license discoverability for code reviewers and
  automated license scanners.

Apache 2.0 compliance: we retain the license text and Google's
copyright, preserve the NOTICE file (none needed — upstream doesn't
ship one), and state our modification (the instancer axes) in the
`Resources/README.md` provenance block.

## `Image(systemName:)` compatibility — phased roadmap

Bundling the font and rendering its glyphs is **packaging**. Providing
SwiftUI's `Image(systemName: "magnifyingglass")` API on non-Apple
backends so a shared SwiftUI codebase "just works" is **compatibility**
— a strictly larger problem, because SF Symbol names aren't 1:1 with
Material Symbol names.

To avoid overclaiming, SwiftOpenUI splits the work into four phases:

### M-Symbols-1 — Packaging and rendering (current milestone)

Scope: font is bundled, loads process-locally on Linux, Pango renders
glyphs when the family name is selected. Acceptance: a parity example
renders three named glyphs (home, search, folder_open). **No
`Image(systemName:)` compatibility promised yet.**

Delivered in this milestone.

### M-Symbols-2 — Direct Material-name API on non-macOS

Scope: a non-SF API for rendering Material glyphs cross-platform —
`Image(material: "search")`, parallel to `Image(systemName:)`. Apps
that want icons today use `#if os(macOS)` to pick SF names vs. this
new API; no pretense of SF compatibility yet.

**Status: API shipped, GTK4 renders glyphs.**  The `Image(material:)`
initializer and the `.materialSymbol(String)` source case on `Image`
live in `Sources/SwiftOpenUI/Views/Image.swift`. The GTK4 backend
renders them via Pango markup against the `SwiftOpenUISymbols`-
bundled font; Win32 renders them with the same font (registered with
`AddFontResourceExW(FR_PRIVATE)`), and Web draws them through the font's
ligatures after registering it with `FontFace` (#164), as Android does
from its assets. macOS renders a placeholder
since the font is deliberately absent from macOS bundles — macOS
consumers should write `Image(systemName:)` with SF names and wait
for M-Symbols-3 for cross-platform portability.

### M-Symbols-3 — Curated SF Symbols compatibility map

Scope: `Image(systemName: "magnifyingglass")` resolves on non-macOS
via a curated translation table covering the most common ~150–200 SF
symbols (built from Apple's sample-code usage and Synca's observed
usage). After M-Symbols-3, the same `Image(systemName:)` source
compiles and renders for the supported mapped names on every
backend — macOS renders SF natively, non-macOS looks up the
Material equivalent and renders via the existing `Image(material:)`
path. Unsupported names fall through to a visible "symbol not
found" placeholder rather than silent failure.

**Problem it solves.** `Image(systemName:)` already exists in
SwiftOpenUI and compiles fine on non-macOS — the GTK4 backend
currently maps it to `gtk_image_new_from_icon_name` against the
GTK icon theme. The issue is rendering semantics: Adwaita / Yaru /
Breeze icons differ in name coverage, style, and availability from
SF Symbols, so a SwiftUI app written with `Image(systemName: "magnifyingglass")`
gets a different (or missing) icon on each Linux distro. M-Symbols-3
routes that call through Material Symbols instead for uniform
rendering across distros and platforms.

**Payoff for app authors.** Synca's `#if os(macOS) / #elseif os(Linux)`
branches *around icon references* collapse to a single shared-code
path. Broader shared-code cleanup (removing the rest of
`#elseif os(Linux)` view duplication) still depends on the other
SwiftOpenUI API gaps tracked in `next_steps_shared_codebase.md` —
this milestone doesn't solve those.

**Design decisions** (reviewed 2026-04-14):

1. **`.fill` variants deferred.** SwiftUI distinguishes `folder` vs
   `folder.fill`. Material Symbols handles the same distinction via
   the font's FILL axis (0 = outlined, 1 = filled). Shipping both
   variants requires either a second committed static font (~1.7 MB
   more, total ~3.4 MB of bundled font) or switching to the full
   variable font (~14.8 MB). For V1 of M-Symbols-3, both variants
   map to the same outlined glyph — `folder` and `folder.fill`
   resolve to the same Material `folder`. This is a known visual
   gap vs macOS; acceptance criterion is "doesn't crash or render
   blank," not "pixel-perfect fill/outline contrast." A follow-up
   (call it M-Symbols-3b) adds the filled-companion static if the
   gap becomes practically annoying. **Superseded 2026-12-11:**
   M-Symbols-3b shipped; see below.

2. **Swift source file for the map, not JSON.** The mapping lives
   in `Sources/SwiftOpenUISymbols/SFSymbolCompatibility.swift` as a
   `public enum SFSymbolCompatibility { public static let map: [String: String] = [...] }`.
   Compile-time checks catch duplicate keys and obvious typos, the
   grep/edit workflow is trivial, and no runtime parsing cost. JSON
   was considered and rejected — the map is static data, zero
   value from runtime malleability.

3. **Visible glyph-box placeholder for unmapped names.** Names not
   in the compatibility map render a dedicated "missing icon"
   Material glyph (candidates: `help_outline` circle, `block`,
   `question_mark` inside a boxed frame) so the result reads as
   "icon is missing" rather than as stray text content. Explicitly
   *not* a literal text `"?"` — that gets mistaken for UI copy.
   Debug builds (`#if DEBUG`) additionally emit a one-line warning
   naming the unmapped SF name so app developers notice.

**Implementation sketch.**

```swift
// Sources/SwiftOpenUISymbols/SFSymbolCompatibility.swift
public enum SFSymbolCompatibility {
    public static let map: [String: String] = [
        // File / folder family
        "folder":             "folder",
        "folder.fill":        "folder",           // .fill merged — see note above
        "folder.badge.plus":  "create_new_folder",
        "doc":                "description",
        ...
        // Navigation
        "chevron.right":      "chevron_right",
        "chevron.down":       "expand_more",
        ...
    ]
}
```

```swift
// Sources/Backend/GTK4/Rendering/GTKRenderer.swift (.systemName case)
case .systemName(let sfName):
    if let materialName = SFSymbolCompatibility.map[sfName] {
        return renderMaterialGlyph(materialName, scale: scale)
    }
    #if DEBUG
    print("[SwiftOpenUI] Image(systemName: \(sfName)) not in Material map — rendering placeholder")
    #endif
    return renderMaterialGlyph("help_outline", scale: scale)  // or whichever placeholder
```

**Documented output.** A new `docs/reference/supported-sf-symbols.md`
lists each SF name the map supports, the Material equivalent, and
any fidelity notes (e.g. `"folder.fill" rendered as outlined`).

### M-Symbols-3b — Filled variant support

Shipped 2026-12-11, after the three-way layout comparison showed
`star.fill` / `heart.fill` drawn outlined on every non-macOS backend.

- `MaterialSymbolsRounded-Regular-Filled.ttf` (~1.8 MB, `FILL=1`) ships
  beside the outlined static, under its own family name,
  `Material Symbols Rounded Filled`
  (`MaterialSymbolsResources.roundedFilledFontURL` /
  `roundedFilledFamilyName` / `familyName(filled:)`), so a backend
  registers both. Total bundled font: ~3.5 MB.
- No per-entry flag in the map: `SFSymbolCompatibility.isFilled(_:)`
  says an SF name is filled when one of its dot-separated parts is
  `fill` (`heart.fill`, `person.crop.circle.fill`), which is how SF
  names its fill variants. A `.fill` name maps to the same Material
  glyph as its outlined counterpart and is drawn in the filled family.
- Backends: Win32 (#419), GTK4 (#420) and Web (#421) register both
  fonts and draw a mapped `.fill` name filled; an unmapped name's
  placeholder stays outlined. A symbol resized by `.font()` stays
  filled on all three (GTK4 sizing: #424, fixing #422). Android draws them filled too.
- `Image(material:)` names stay outlined; there's no fill option on that
  API yet.

### M-Symbols-4 — Expanding coverage

Scope: respond to real-world demand. Add mappings as apps request
them. No hard acceptance bar; ongoing track. Each added mapping is
a tiny product decision (is Material's `edit_square` really the
best match for SF's `square.and.pencil`? etc.), handled one by one.

## Why phased (rather than all at once)

The SF → Material name translation is a product/compatibility policy
problem, not a mechanical one. Many SF Symbols have no clean Material
equivalent (e.g. Apple-specific glyphs, symbols where Material's
design semantics differ). Shipping an incomplete map inside M-Symbols-1
would promise more compatibility than we've actually earned. Separating
the packaging milestone (objectively shippable once the glyph renders)
from the compatibility milestones (where each added name is a small
product decision) keeps both tracks honest.

## Non-goals

- **System-wide font installation.** Process-local only. Users or
  distro packagers may install `fonts-google-material-symbols` system-
  wide if they prefer; apps won't depend on it.
- **Runtime variable-font axis control.** The bundled static fonts fix
  `wght=400, GRAD=0, opsz=24`, one at `FILL=0` and one at `FILL=1`
  (M-Symbols-3b). SF's `foo.fill` names draw with the `FILL=1` static;
  other weights, grades and optical sizes would need the full variable
  font (~14.8 MB) and aren't planned.
- **Multiple Material styles (Outlined, Rounded, Sharp).** Only Rounded
  ships, chosen for the closest visual match to SF Symbols. Additional
  styles could be added later if demand exists.
- **Per-app subsetting.** Every non-macOS app currently ships the full
  ~1.7 MB font. A future build plugin could subset based on the app's
  actual icon usage (SwiftUI-calls-analysis) to shrink to ~50 KB, but
  that's its own milestone.
