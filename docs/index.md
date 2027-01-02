# SwiftOpenUI documentation

SwiftOpenUI lets you share SwiftUI-style views across Linux, Windows, the browser and Android. The examples use Apple's SwiftUI on macOS as a reference. Start with one screen on the platform you intend to ship.

| I want to… | Start here | Then try |
|---|---|---|
| Run an app | [Getting started](guides/getting-started.md) | [Example catalog and commands](guides/running-examples.md) |
| Bring over a SwiftUI screen | [Porting walkthrough](porting/from-swiftui.md) | [Platform differences](porting/platform-notes.md) |
| Check an API | [Views](api/views.md) · [Modifiers](api/modifiers.md) · [State](api/state.md) · [Layout](api/layout.md) | [API tracker](api/implementation-tracker/README.md) |
| Compare behavior | [Backend parity matrix](architecture/swiftui-parity-matrix.md) | [Drawing capabilities](architecture/canvas-parity.md) |
| Build for a browser or phone | [Web setup](guides/web-setup.md) · [Android setup](guides/android-setup.md) | [How rendering works](architecture/overview.md) |
| Ship a desktop app | [Windows, menus and input](guides/desktop-integration.md) | [Packaging](guides/app-bundle-packaging.md) · [Bundle format](architecture/app-bundle-format.md) |
| Fix a bug or add a feature | [Contributor guide](contributing.md) | [Engineering records](engineering.md) · [Roadmap](roadmap.md) |

## Build your first screen

1. Create [PocketCounter in its own package](guides/standalone-app.md) and verify the counter.
2. Replace the window content with one example at a time. Try [forms and keyboard focus](guides/forms.md), [sharing an observable model](guides/observation.md) or [navigation and sheets](guides/navigation.md).
3. Review [platform limitations](guides/limitations.md), then [adapt a control](guides/platform-customization.md) and [test on each destination](guides/testing-and-debugging.md).

## How to read support claims

The **API tracker** compares names and overload families in the core library with two dated SwiftUI catalogs. The **parity matrix** describes behavior for selected features on each backend. An app can compile while a feature has limited behavior. For example, GTK4 drives [TimelineView schedules](api/views.md#scheduled-content) while Win32, Web and Android display a static entry until a parent rebuild. Android also renders a `ScrollViewReader` without moving to a requested target.

For an existing app, check the API, read the relevant backend note, then run a small example on the destination. A successful macOS run exercises Apple's implementation.

## Explore the framework

- [Project goals](mission.md) and [architecture](architecture/overview.md)
- [State and identity](architecture/state-management.md) and [rendering backends](architecture/rendering-backends.md)
- [Logical coordinates and display scaling](architecture/logical-coordinates.md) and [icon symbols](architecture/icon-symbols.md)
- [Shared changes](cross-platform-changelog.md) and [project history](archive/index.md)
