# Engineering records

[Documentation](index.md) · [Contributor guide](contributing.md) · [Historical material](archive/index.md)

Use [the matrix](architecture/swiftui-parity-matrix.md) to check current behavior. Design documents preserve the problem as observed when written. An accepted proposal can still have unfinished backend work. An issue reproduction can remain useful after the problem is fixed.

## Implementation notes

- [Rendering dispatch](architecture/rendering-backends.md) and [Android JSON rendering](architecture/android-backend-design.md)
- [Invalidation across backends](architecture/cross-backend-invalidation-notes.md) and [environment capture](architecture/deferred-callback-environment-binding.md)
- Animation details for [GTK4](architecture/gtk4-animation-pipeline.md), [Windows](architecture/win32-animation-channels.md) and [Web](architecture/web-animation-two-phase-rebuild.md)
- [Drawing](architecture/canvas-parity.md), [logical coordinates](architecture/logical-coordinates.md) and [symbol resources](architecture/icon-symbols.md)

## Design decisions and proposals

### Identity and composition

- [Preserve child `@State` across parent rebuilds](proposals/child-state-reconciliation.md)
- [Restore focus by view identity after a rebuild (#291)](proposals/focus-restore-by-identity.md)
- [Modifiers on Multi-View Content Apply to Each Child](proposals/modifier-distribution.md)
- [A View Contributes Every View in Its Body](proposals/multi-view-bodies.md)
- [Design note: `onAppear` and expansion across rebuilds (#173, #175)](proposals/rebuild-appearance-and-expansion.md)
- [Restorable Widget State Across Rebuilds](proposals/restorable-widget-state.md)

### Layout and drawing

- [Logical-Coordinate Contract and DPI Scaling](proposals/dpi-scaling.md)
- [A GridRow Outside a Grid Acts Like a Group](proposals/gridrow-outside-grid.md)
- [Canvas gradients and DragGesture](proposals/canvas-gradients-drag-gesture.md)
- [Arrow keys, clipboard and spoken values](proposals/keyboard-clipboard-spoken-values.md)
- [GTK4 flexible HStack equal-division layout](proposals/gtk4-flexible-hstack-layout.md)
- [GTK4 Layout Combination Tests](proposals/layout-combination-tests.md)
- [Sections in lazy stacks, and pinned headers and footers (#287)](proposals/lazy-sections-pinned-views.md)
- [Portable Graphics Context for SwiftOpenUI](proposals/unified-canvas-api.md)
- [Win32: virtualized lazy containers (#287)](proposals/win32-lazy-virtualization.md)
- [Win32: effects on native controls](proposals/win32-native-control-effects.md)
- [Text wrapping on Win32 (#342)](proposals/win32-text-wrapping.md)
- [Win32: drawing outside the layout slot](proposals/win32-visual-overflow.md)

### Controls and updates

- [When GTK4 may update widgets in place](proposals/gtk4-narrow-path-contract.md)
- [What should Stepper show?](proposals/stepper-value-display.md)
- [TimelineView](proposals/timeline-view.md)
- [When Win32 may update controls in place](proposals/win32-narrow-path-contract.md)

## Implementation plans and test records

- [Plan: DPI / Logical-Coordinate Contract — work breakdown](plans/dpi-scaling-breakdown.md)
- [Input-State Preservation — Phase 2 Item 4](plans/input-state-preservation.md)
- [Phase 9b: Assessment — Button and Gesture View Describability](plans/phase9b-button-gesture-assessment.md)
- [Shared Layout Foundation Plan](plans/shared-layout-foundation.md)
- [Web parity](plans/web-parity-plan.md)
- [Window Sizing API](plans/window-sizing-api.md)

## Issue investigations

Use the status and revision inside each report. Verify open work against the current [issue list](https://github.com/codelynx/SwiftOpenUI/issues) before scheduling a fix.

- [Android JSON node ID precision](issues/android-json-int64-precision.md)
- [Android package layout and state wiring](issues/android-package-split-regression.md)
- [GTK4 content-sized windows](issues/gtk-window-resizability-content-size-gap.md)
- [GTK4 background sizing](issues/gtk4-background-fallback-sizes-to-background-not-content.md)
- [GTK4 shortcuts without a visible button](issues/gtk4-hidden-keyboardshortcut-button.md)
- [GTK4 flexible HStack allocation](issues/gtk4-hstack-maxwidth-infinity-not-equal.md)
- [GTK4 List and OutlineGroup virtualization](issues/gtk4-list-not-virtualized.md)
- [GTK4 and Win32 Escape handling](issues/gtk4-onexitcommand-esc-handling.md)
- [GTK4 modifier reconciliation](issues/gtk4-passthrough-modifier-reconcile-safety.md)
- [Accessible names on GTK4 and Win32](issues/gtk4-win32-accessibilitylabel.md)
- [Cosmetic modifiers on GTK4 and Win32](issues/gtk4-win32-cosmetic-view-modifier-noops.md)
- [Menus and styles on GTK4 and Win32](issues/gtk4-win32-menu-menustyle.md)
- [Selectable text on GTK4 and Win32](issues/gtk4-win32-textselection-modifier.md)
- [ObservableObject namespace conflicts](issues/observable-namespace-conflict.md)
- [Web flexible HStack allocation](issues/web-hstack-maxwidth-infinity-not-flexible.md)
- [Win32 ColorMixer live dragging](issues/win32-colormixer-swatch-not-live-during-slider-drag.md)
- [Win32 conditional rebuilds](issues/win32-conditional-view-rebuild.md)
- [Win32 narrow updates](issues/win32-narrow-path-checks-from-gtk4.md)
- [Win32 outline and dropdown follow-ups](issues/win32-outlinegroup-dropdown-followups.md)
