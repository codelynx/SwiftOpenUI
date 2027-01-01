# Icons and symbols across backends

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
| GTK4 (Linux) | Material Symbols Rounded, bundled via `SwiftOpenUISymbols` target | Yes, regular and filled |
| Win32 (Windows) | Same as GTK4; registered process-locally with `AddFontResourceExW(FR_PRIVATE)` | Yes |
| Web (Wasm) | Same; `web/build-wasm.sh` serves the font in `fonts/` beside the pages, registered with `FontFace` (#164) | Yes (downloaded when a page first draws a symbol) |
| Android | Same; the fonts are assets of the app (`assets.srcDir` in `build.gradle.kts`), drawn with `Typeface.createFromAsset` | Yes |

Native Apple SwiftUI draws system symbols directly. Other renderers use bundled Material Symbols so their available names remain consistent.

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
    ├── MaterialSymbolsRounded-Regular-Filled.ttf
    ├── LICENSES/
    │   └── Material-Symbols-Apache-2.0.txt
    └── README.md                    ← upstream provenance & regen steps
```

### Packaging

[Package.swift](../../Package.swift) declares the resource target outside platform guards. Apple SwiftUI uses native symbols. GTK4 and Win32 use the packaged fonts, Web stages them beside the generated pages and Android includes the fonts as Gradle assets.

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

The outlined TTF is not the upstream variable font (~14.8 MB); it's a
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


## Choosing a name

Use `Image(systemName: "star.fill")` for shared code. The [compatibility map](../../Sources/SwiftOpenUISymbols/SFSymbolCompatibility.swift) selects a Material name and the filled family where supported. An unmapped SF name uses the placeholder. For a Material ligature directly, use `Image(material: "star")` in the SwiftOpenUI branch. The Apple reference app needs its own equivalent.

The reference sizes for small, medium and large are 16, 20 and 26. A symbol follows font size. An image's own scale takes precedence over the environment. Compare both families in [ParityMaterialSymbols](../../Examples/Parity/MaterialSymbols/main.swift).

See the [original milestones and mapping rationale](../archive/snapshots/icon-symbols.md) for historical design decisions.
