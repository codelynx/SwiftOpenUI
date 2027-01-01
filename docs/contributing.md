# Contributing to SwiftOpenUI

[Documentation](index.md) · [Engineering records](engineering.md)

## Choose the scope

Read [AGENTS.md](../AGENTS.md) for ownership, task coordination, base verification and handoffs. See also the [agent project notes](../CLAUDE.md). Check the [shared changelog](cross-platform-changelog.md) for recent API changes. The [task board prompts](guides/agent-task-board.md) support sessions using that workflow. Old worker prompts in the archive refer to completed batches.

| Change | Start with | Verify |
|---|---|---|
| Shared API or semantics | [Multi-platform playbook](guides/multi-platform-feature-playbook.md) | Core contract, representative example and affected renderers |
| A backend or primitive | [Adding a backend](guides/adding-a-backend.md) | Initial render, rebuild, environment and event handling |
| Layout or rendering | [Layout](api/layout.md) and [coordinate contract](architecture/logical-coordinates.md) | Narrow and wide sizes, scale changes, text wrapping and clipping |
| State and input | [Identity and lifetime](architecture/state-management.md) | Insert, reorder, remove, restore focus and check cancellation |

Use [running examples](guides/running-examples.md) to choose a small reproduction. Run `swift test` in your own checkout for the host suites. Distinguish a core test, renderer test and device observation in the handoff. The [GTK4 runtime checklist](testing/gtk4-runtime-checklist.md) needs the external Synca application. [Windows layout debugging](guides/debugging-win32-layout.md) covers native geometry.

## Maintain the documentation

1. Put the user task in a guide and the underlying mechanism in architecture. Link from [the documentation index](index.md) or [engineering records](engineering.md).
2. Record public API behavior in the [matrix](architecture/swiftui-parity-matrix.md). Separate core availability from UI behavior. For a limited implementation name the observable limit. Keep repeated rows consistent.
3. Count only Y entries within each section for the summary. Leave platform columns empty where there are no platform observations. Never sum overlapping sections into a global SwiftUI percentage.
4. After matrix or core changes, the coordinator runs `python3 tools/build_feature_tracker.py` from the repository root. Review the generated diff. [Tracker CI](../.github/workflows/docs-tracker.yml) checks reproducibility. The [curated catalog](api/swiftui-reference-2025-clade.md) and [SDK scan](api/swiftui-reference-2025-codex.md) are dated inputs.
5. For shared-surface changes, add the changelog entry required by the project workflow. Preserve historical observations with their test revision. When a decision supersedes a previous conclusion, put the outcome first.

Use the [visual checklist](visuals.md) to plan future captures. Preserve dates and platform details with evidence.

## API tracker by topic

The generated catalog separates [views](api/implementation-tracker/views.md), [additional SDK views](api/implementation-tracker/views-generated-only.md) and [adjacent APIs](api/implementation-tracker/adjacent-apis.md). Use the topic links below to look up modifiers.

- [Layout Modifiers](api/implementation-tracker/modifiers-01-layout.md)
- [Appearance Modifiers](api/implementation-tracker/modifiers-02-appearance.md)
- [Text and Symbol Modifiers](api/implementation-tracker/modifiers-03-text-symbol.md)
- [Style Modifiers](api/implementation-tracker/modifiers-04-style.md)
- [Graphics and Rendering Modifiers](api/implementation-tracker/modifiers-05-graphics-rendering.md)
- [Navigation and Auxiliary Modifiers](api/implementation-tracker/modifiers-06-navigation-auxiliary.md)
- [Presentation Modifiers](api/implementation-tracker/modifiers-07-presentation.md)
- [Input and Event Modifiers](api/implementation-tracker/modifiers-08-input-events.md)
- [Search Modifiers](api/implementation-tracker/modifiers-09-search.md)
- [Accessibility Modifiers](api/implementation-tracker/modifiers-10-accessibility.md)
- [State, Environment, and Deprecated Modifiers](api/implementation-tracker/modifiers-11-state-environment.md)
- [Generated-Only Modifiers (A-G)](api/implementation-tracker/modifiers-generated-a-g.md)
- [Generated-Only Modifiers (H-P)](api/implementation-tracker/modifiers-generated-h-p.md)
- [Generated-Only Modifiers (Q-Z)](api/implementation-tracker/modifiers-generated-q-z.md)
