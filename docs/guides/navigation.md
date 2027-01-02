# Navigation and presentation

[Documentation](../index.md) · [Navigation example](../../Examples/Parity/Navigation/main.swift) · [Backend support](../architecture/swiftui-parity-matrix.md#navigation)

Use a stack when Back should return to a previous screen. Use a sheet for a temporary task. Use an alert for a short decision that needs an explicit answer. Start with the [standalone app](standalone-app.md) and replace `CounterScreen()` in the window with `LibraryScreen()`. Keep the existing platform imports.

## Push a value, then edit in a sheet

```swift
struct LibraryScreen: View {
    @State private var path = NavigationPath()

    var body: some View {
        NavigationStack(path: $path) {
            VStack(spacing: 12) {
                NavigationLink("Open book 1", value: 1)
                Button("Open book 2") { path.append(2) }
            }
            .navigationTitle("Books")
            .navigationDestination(for: Int.self) { number in
                BookScreen(number: number)
            }
        }
    }
}

struct BookScreen: View {
    let number: Int
    @State private var showingNote = false
    @State private var draft = ""
    @State private var saved = ""

    var body: some View {
        VStack(spacing: 12) {
            Text("Note: \(saved)")
            Button("Edit note") {
                draft = saved
                showingNote = true
            }
        }
        .navigationTitle("Book \(number)")
        .sheet(isPresented: $showingNote) {
            VStack {
                TextField("Note", text: $draft)
                Button("Save") {
                    saved = draft
                    showingNote = false
                }
                Button("Cancel") { showingNote = false }
            }
            .padding()
        }
    }
}
```

Both controls push an `Int`. The destination registration belongs inside the stack, on content available before navigation. Match the registered type to the appended value. A `String` containing “2” needs a different destination.

Open book 1 and save a note. Reopen the sheet, change the draft and cancel. The previous note should remain visible. Navigate back and open book 2. Its note starts empty. The detail owns the edit, so popping the detail can discard it. To keep notes across visits, store them by book ID above the stack.

## Decide what dismissal means

Commit data only in Save. Closing the sheet through Cancel, Escape or an outside gesture should leave the committed value intact. Reset the draft on entry, as above. If you must prevent interactive dismissal, check `.interactiveDismissDisabled` support first. Android currently lacks that behavior. Provide explicit actions in the content.

For a destructive action, put the mutation in the destructive button's action. See [dialog button behavior](desktop-integration.md#confirm-destructive-actions). Alert builders extract supported button labels and text. Use a sheet when the task needs an editable field.

## Debug a missing destination

- If the stack stays on the root, check that the link is inside the same stack as the destination registration.
- For programmatic Back, call `path.removeLast()` only when `!path.isEmpty`.
- Give each destination a title. Android can otherwise show the path value. Use the [platform notes](../porting/platform-notes.md) before choosing a split view.
