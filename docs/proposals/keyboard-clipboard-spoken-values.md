# RFC: Arrow keys, clipboard and spoken values

> **Status: draft 2027-01-02, for the owner's decision.** Only copying text (part 3)
> is implemented, in the core, on the Web and on Android. Follows `canvas-gradients-drag-gesture.md`, part 3.

## Problem

Color Studio is one view on all platforms, but some of it works only on macOS.
`Examples/Showcase/ColorMixer/ColorStudio/StudioPlatform.swift` leaves it out elsewhere:

| On macOS | Elsewhere today |
|---|---|
| Arrow keys change the hue and the brightness | Nothing: a custom view can't take the keyboard |
| A button copies the hex code | The same on the Web and Android; no button on GTK4 and Win32 yet |
| A screen reader says "hue, 206°" and can change it | It gets the name at most, on GTK4 and Win32; no value, and no way to change it |
| The front swatch lets clicks through to the one behind it | It catches them where the two overlap |
| Wrong input beeps | Silence |
| Native controls are dark | They follow the system or the backend |

The first three matter beyond this example. Anything drawn in a `Canvas` (a dial,
a chart, a game) can be used only with a pointer, and not by people who depend on a
keyboard or a screen reader.

## Goal

An app that draws its own control can make it work with the keyboard and a screen
reader, and can copy text, with the same code on macOS, Linux, Windows and the
Web. Where SwiftUI has a name for it, we use that name.

## What we add

### 1. Keyboard for custom views

```swift
Canvas { ... }
    .focusable()
    .onKeyPress(keys: [.leftArrow, .rightArrow]) { press in
        move(press.key)
        return .handled
    }
```

- `.focusable(_:)`: the view takes part in Tab order, and a click focuses it.
- `.onKeyPress(_:action:)` for one key and `.onKeyPress(keys:phases:action:)` for
  several, with `KeyPress` (`key`, `characters`, `modifiers`, `phase`) and its result,
  `.handled` or `.ignored`.
- Holding a key repeats the action.
- An ignored key goes on to the views around it, and then to what it does
  normally, such as scrolling.
- The focused view is visibly focused. `.focusEffectDisabled()` turns that off.
- `.focused(...)` works on such a view as it does on a text field.
- A view keeps the focus when it's rendered again. Otherwise the second arrow key
  would be lost, as the first one changes the color and so redraws the view.

Text fields keep their keys: an arrow key in a field moves the cursor.

### 2. Spoken values

```swift
ChannelTrack(...)
    .accessibilityElement()
    .accessibilityLabel("Hue")
    .accessibilityValue("206°")
    .accessibilityAdjustableAction { direction in ... }
```

- `.accessibilityValue(_:)` and `.accessibilityHint(_:)` with a string.
- `.accessibilityElement()`: the view is one element, and what is in it isn't
  announced. Only this form, without `children:`.
- `.accessibilityAdjustableAction(_:)`: the view is announced as adjustable, and a
  screen reader can raise and lower the value.
- `.accessibilityLabel(_:)` on the Web, where it does nothing today.
- A changed value is announced while the view has focus, without a full rebuild
  for each step of a drag.

### 3. Copying text

SwiftUI has no call for this: on macOS apps use `NSPasteboard`. So this is the one
place where we need a name of our own:

```swift
Clipboard.copy("#50A0DC")
```

- Plain text, and copying only. No reading, as browsers ask the user first, and no
  other kinds of content.
- On macOS, shared code keeps using `NSPasteboard` in a small `#if`, as examples
  there import Apple's SwiftUI.
- `Clipboard.isAvailable` says whether copying works, so that an app can leave out the
  button. A backend makes it work by setting `Clipboard.backendCopy` at the start.
- It returns nothing. A browser reports later whether it worked, and only allows it
  during a click and on a secure page (`https` or `localhost`).

### 4. Letting clicks through

`.allowsHitTesting(false)`: the view and everything in it ignore the pointer, and
the click goes to what is behind it. Keyboard focus isn't affected.

## What we leave out

- **The beep.** SwiftUI has no call for it. The field keeps the wrong text, which
  says enough.
- **`preferredColorScheme`.** Color Studio sets its own colors. What it would add
  is dark native controls, which is a topic of its own on each platform.
- `.onKeyPress(characters:)`, `.onMoveCommand`, `FocusInteractions`, and the other
  accessibility modifiers, until something needs them.
- **Android**, where the modifiers compile and do nothing.

## What each platform needs

From reading the code; nothing was tried.

| | Linux (GTK4) | Windows (Win32) | Web |
|---|---|---|---|
| Keyboard | GTK can focus any widget and has key events | Today keys reach shortcuts and native controls; a drawn view needs a tab stop and key handling. Tab doesn't move between controls yet, which has to come first | Any element can be focused and gets key events |
| Spoken values | GTK has value and description properties. Whether an adjustable action can be offered on the GTK version we support is open | Name and identifier use Dynamic Annotation today. The value may fit in there; an adjustable action probably needs a UI Automation provider, the largest piece here | ARIA has all of it: a `slider` role, value text, arrow keys |
| Copying | GDK clipboard, already used for text selection | Win32 clipboard | `navigator.clipboard` |
| Clicks through | A GTK widget property | Has to be tried: each view is a window of its own | A CSS property |

## To measure in SwiftUI first

As with dragging, the rules come from measurements on macOS, not from memory:

1. Does a click focus a `.focusable()` view, and does it depend on the system's
   keyboard navigation setting?
2. The order when a view and one around it both handle a key, and a shortcut with
   the same key exists.
3. Repeats: what arrives while a key is held, and at its release.
4. What a focused view gets when it's disabled or disappears.
5. What VoiceOver reads for label, value and hint, and in which order.
6. `.allowsHitTesting(false)` on a view around a button, and on one with a tap
   gesture.

## Steps

Each step is useful alone and can go in alone.

| | Step | Who |
|---|---|---|
| 1 | Measurements, core and Web for clicks through and copying | Mac |
| 2 | The same two on GTK4 and Win32 | Linux, Windows |
| 3 | Keyboard: core and Web, then GTK4 and Win32 | Mac, then Linux, Windows |
| 4 | Spoken values: core and Web, then GTK4 and Win32 | Mac, then Linux, Windows |
| 5 | Remove the matching parts of `StudioPlatform.swift` | Mac |

The shared Color Studio doesn't wait for any of this. Gradients and dragging on
Linux and Windows come first.

## Done when

- In Color Studio on Linux, Windows and the Web, the arrow keys change the color, also
  when held down, and the copy button fills the clipboard.
- Orca, Narrator, and VoiceOver in a browser each read a track's name and value, and
  can change it.
- `StudioPlatform.swift` has only the beep, the dark look and the macOS clipboard
  call left.
- The behavior matches the measurements, with tests for each rule on each
  platform.

## Decisions for the owner

1. **`Clipboard.copy(_:)` as our own name.** Recommended: yes. The alternative is to
   leave copying to each app, which then needs code for every platform.
2. **Spoken values on Windows.** Recommended: name, value and hint first, and the
   adjustable action as a separate step after a short trial, as its size is unknown.
3. **Order.** Recommended: the keyboard before spoken values, because a screen
   reader user needs the keyboard focus anyway.
