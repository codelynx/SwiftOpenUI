# Suggested screenshots and diagrams

[Documentation](index.md) · [Contributor guide](contributing.md)

These are requests for future work. No new visuals were captured for this documentation revision.

## Screenshots

| Priority | Destination | Subject and setup | What the reader should see |
|---|---|---|---|
| First | [Getting started](guides/getting-started.md) | Run HelloWorld on macOS, GTK4, Win32, Web and Android. Use the Android session of the same name. | A recognizable successful launch and the native framing on each platform. Label the Apple reference separately. |
| First | [Layout](api/layout.md) | Show DownloadRow at 220 and 140 points on GTK4 and Win32. Repeat with and without fixed sizing. | Which text wraps and whether the percentage remains readable. |
| First | [Porting](porting/from-swiftui.md) | Show NameEditor on macOS and Android with the same saved name and a different draft. | The same interaction across two hosts. Include the visible Save fallback. |
| Later | [Desktop integration](guides/desktop-integration.md) | Open the Monitor tray menu on Windows and a GTK4 desktop with tray support. Also show the fallback window. | How to locate a running utility when the main window closes. |
| Later | [Canvas](architecture/canvas-parity.md) | Draw the same SimplePaint stroke on GTK4, Win32 and Web at matching logical sizes. | Alignment of input and stroke endpoints, caps and clipping. |
| Later | [Symbols](architecture/icon-symbols.md) | Run ParityMaterialSymbols with regular and filled symbols at three scales. | The distinction between a mapped name, a filled variant and a missing symbol. |

## Diagrams

- [Architecture](architecture/overview.md) — trace the same button tap from event to state change and render on native, DOM and JNI paths. Show where the Android callback returns JSON.
- [State](architecture/state-management.md) — show Aki and Bo before and after reversal, with two points attached to Aki. Add a separate case where changing an ID resets the score.
- [Layout](api/layout.md) — illustrate the 200-point calculation before and after capping one child at 50. Label fixed width, flexible width and available space.

Before capturing, check [existing comparisons](archive/index.md) and [DPI evidence](evidence/dpi/README.md). Record the commit, OS, renderer, scale and logical viewport. Use sample data, crop unrelated UI and provide alt text that explains the observable result.
