# Platform limitations to plan for

[Documentation](../index.md) · [Parity matrix](../architecture/swiftui-parity-matrix.md) · [Platform notes](../porting/platform-notes.md)

Use this checklist when deciding what to test first. The matrix tracks individual features, including partial implementations. The [API tracker](../api/implementation-tracker/README.md) answers a separate question about which declarations exist.

| If your screen needs… | Check this behavior | Design and test around it |
|---|---|---|
| A live clock or animation | Among SwiftOpenUI backends, only GTK4 drives scheduled `TimelineView` updates. Win32, Web and Android sample the current entry on parent renders. | Leave the screen idle for two ticks. If it must stay current, drive changes from a tested model update or show the last refresh time. |
| Thousands of rows | Web and Android build every `LazyVStack` row. Win32 virtualizes the stack in a vertical scroll view. | Time the first render with production data. Page or filter results before constructing rows on eager backends. |
| Jumping to a search hit | Android renders `ScrollViewReader` content but ignores `scrollTo`. | Offer a filtered list or open the selected result directly. Test a target well outside the initial viewport. |
| Long Win32 content | A nonvirtual scroll surface can be clipped beyond 65,535 pixels on either axis. | Use a virtualized stack or list for long data. Verify that the final item is reachable at high display scaling. |
| Keyboard submission | Android lacks `.onSubmit` rendering. A multiline editor can consume Return. | Keep an explicit [Save action](forms.md) and exercise it with the keyboard open. |
| Unsaved edits in a sheet | Android lacks `.interactiveDismissDisabled` behavior. | Keep the draft in a surviving owner when it must persist. [Commit only on Save](navigation.md) and test system Back. |

## Before release

Run [the same interaction](testing-and-debugging.md) on every destination. Check the [drawing matrix](../architecture/canvas-parity.md) for custom graphics and the [symbol map](../architecture/icon-symbols.md) for icon-only controls. When a fallback is necessary, keep it [close to the affected control](platform-customization.md).
