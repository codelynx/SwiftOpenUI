# Native-control fonts at 200% (PR #95)

- `parity-ViewsContainers.png`: ParityViewsContainers with the fix. Compare the Toggle with `../parity-ViewsContainers.png`.
- `controls-before.png` / `controls-after.png`: a temporary, uncommitted example with each affected control (Toggle, Stepper, DisclosureGroup, TabView, searchable scopes, Label, Picker, DatePicker), on `develop` @ 8cd96bc and with the fix.

The labels in "before" are the native controls' default font: about 1× size and top-aligned. In "after" they use the DPI-scaled body font they were measured with.
