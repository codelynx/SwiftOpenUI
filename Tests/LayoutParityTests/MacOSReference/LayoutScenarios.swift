/// Layout test scenarios shared across platforms.
///
/// Each scenario defines a SwiftOpenUI view tree and the root size to render at.
/// macOS tests render these with real SwiftUI; GTK tests render with SwiftOpenUI+GTK.
///
/// IMPORTANT: On macOS, `import SwiftUI` is used. On Linux, `import SwiftOpenUI`.
/// The view code must compile under both. This file uses `#if os(macOS)` guards where needed.

#if os(macOS)
import SwiftUI
#else
import SwiftOpenUI
#endif

// MARK: - Scenario Registry

/// Standard root size for all layout parity tests (logical points).
let parityRootWidth: Double = 400
let parityRootHeight: Double = 600

/// All scenarios, keyed by name.
let allLayoutScenarios: [(name: String, view: AnyView)] = [
    // === Basic Views ===
    ("text-single", AnyView(scenario_textSingle)),
    ("text-long-wrap", AnyView(scenario_textLongWrap)),
    ("color-fill", AnyView(scenario_colorFill)),
    ("spacer-vertical", AnyView(scenario_spacerVertical)),

    // === VStack ===
    ("vstack-default", AnyView(scenario_vstackDefault)),
    ("vstack-leading", AnyView(scenario_vstackLeading)),
    ("vstack-trailing", AnyView(scenario_vstackTrailing)),
    ("vstack-spacing-20", AnyView(scenario_vstackSpacing20)),
    ("vstack-with-spacer", AnyView(scenario_vstackWithSpacer)),
    ("vstack-nested", AnyView(scenario_vstackNested)),

    // === HStack ===
    ("hstack-default", AnyView(scenario_hstackDefault)),
    ("hstack-top", AnyView(scenario_hstackTop)),
    ("hstack-bottom", AnyView(scenario_hstackBottom)),
    ("hstack-spacing-20", AnyView(scenario_hstackSpacing20)),
    ("hstack-with-spacer", AnyView(scenario_hstackWithSpacer)),

    // === ZStack ===
    ("zstack-default", AnyView(scenario_zstackDefault)),
    ("zstack-top-leading", AnyView(scenario_zstackTopLeading)),
    ("zstack-bottom-trailing", AnyView(scenario_zstackBottomTrailing)),

    // === Frame ===
    ("frame-fixed", AnyView(scenario_frameFixed)),
    ("frame-min-max", AnyView(scenario_frameMinMax)),
    ("frame-maxwidth-infinity", AnyView(scenario_frameMaxWidthInfinity)),
    ("frame-alignment-top-leading", AnyView(scenario_frameAlignmentTopLeading)),
    ("frame-alignment-bottom-trailing", AnyView(scenario_frameAlignmentBottomTrailing)),
    ("frame-alignment-center", AnyView(scenario_frameAlignmentCenter)),

    // === Padding ===
    ("padding-default", AnyView(scenario_paddingDefault)),
    ("padding-custom", AnyView(scenario_paddingCustom)),
    ("padding-horizontal", AnyView(scenario_paddingHorizontal)),
    ("padding-nested", AnyView(scenario_paddingNested)),

    // === Combined Layouts ===
    ("vstack-frame-padding", AnyView(scenario_vstackFramePadding)),
    ("hstack-in-vstack", AnyView(scenario_hstackInVstack)),
    ("complex-nested", AnyView(scenario_complexNested)),
    ("spacer-between-texts", AnyView(scenario_spacerBetweenTexts)),
    ("two-column-hstack", AnyView(scenario_twoColumnHstack)),

    // === Edge Cases ===
    ("empty-vstack", AnyView(scenario_emptyVstack)),
    ("single-child-vstack", AnyView(scenario_singleChildVstack)),
    ("deeply-nested-frames", AnyView(scenario_deeplyNestedFrames)),

    // === App Patterns (composition) ===
    ("app-header-content-footer", AnyView(scenario_appHeaderContentFooter)),
    ("sidebar-detail-split", AnyView(scenario_sidebarDetailSplit)),
    ("toolbar-content-layout", AnyView(scenario_toolbarContentLayout)),

    // === Modifier Composition ===
    ("frame-inside-padding", AnyView(scenario_frameInsidePadding)),
    ("padding-inside-frame", AnyView(scenario_paddingInsideFrame)),
    ("nested-alignment-override", AnyView(scenario_nestedAlignmentOverride)),
    ("stacked-frames-with-alignment", AnyView(scenario_stackedFramesWithAlignment)),

    // === Flex Distribution ===
    ("unequal-flex-spacers", AnyView(scenario_unequalFlexSpacers)),
    ("mixed-fixed-flexible-hstack", AnyView(scenario_mixedFixedFlexibleHstack)),
    // #131: a Spacer keeps its minLength; "E" marks where the Spacer ends.
    ("flex-two-colors-spacer", AnyView(scenario_flexTwoColorsSpacer)),
    ("flex-spacer-min-length", AnyView(scenario_flexSpacerMinLength)),
    ("flex-capped-color-spacer", AnyView(scenario_flexCappedColorSpacer)),
    ("flex-spacer-default-spacing", AnyView(scenario_flexSpacerDefaultSpacing)),
    ("flex-two-colors-spacer-vstack", AnyView(scenario_flexTwoColorsSpacerVStack)),
    ("flex-layout-priority", AnyView(scenario_flexLayoutPriority)),

    // === Edge Cases (new) ===
    ("zero-spacing-vstack", AnyView(scenario_zeroSpacingVstack)),
    ("deeply-nested-padding-frame", AnyView(scenario_deeplyNestedPaddingFrame)),

    // === Regression guards for 2026-04-15 GTK layout fixes ===
    ("frame-minheight-centers-content", AnyView(scenario_frameMinHeightCentersContent)),
    ("frame-maxwidth-infinity-with-minheight", AnyView(scenario_frameMaxWidthInfinityMinHeight)),
    ("text-middle-truncation-narrow-parent", AnyView(scenario_textMiddleTruncationNarrow)),

    // === ScrollView sizing (macOS fixtures pending; skipped until recorded) ===
    ("scrollview-vertical-leading-vstack", AnyView(scenario_scrollViewVerticalLeadingVStack)),
    ("scrollview-vertical-hstack-sibling", AnyView(scenario_scrollViewVerticalHStackSibling)),
    ("scrollview-both-axes-hstack-sibling", AnyView(scenario_scrollViewBothAxesHStackSibling)),
    ("scrollview-vertical-fixed-frame", AnyView(scenario_scrollViewVerticalFixedFrame)),

    // === Default stack spacing between kinds of views (no spacing: argument) ===
    ("spacing-text-title-text", AnyView(scenario_spacingTextTitleText)),
    ("spacing-text-headline-caption", AnyView(scenario_spacingTextHeadlineCaption)),
    ("spacing-text-button", AnyView(scenario_spacingTextButton)),
    ("spacing-text-color", AnyView(scenario_spacingTextColor)),
    ("spacing-color-color", AnyView(scenario_spacingColorColor)),
    ("spacing-text-padded-text", AnyView(scenario_spacingTextPaddedText)),
    ("spacing-text-background-text", AnyView(scenario_spacingTextBackgroundText)),
    ("spacing-text-toggle", AnyView(scenario_spacingTextToggle)),
    ("spacing-text-image", AnyView(scenario_spacingTextImage)),
    ("spacing-nested-vstacks", AnyView(scenario_spacingNestedVStacks)),
    ("spacing-hstack-text-button", AnyView(scenario_spacingHStackTextButton)),
    ("spacing-hstack-text-color", AnyView(scenario_spacingHStackTextColor)),
]

// MARK: - Basic Views

var scenario_textSingle: some View {
    Text("Hello")
}

var scenario_textLongWrap: some View {
    Text("This is a longer piece of text that should wrap across multiple lines in the given width")
}

var scenario_colorFill: some View {
    Color.red
}

var scenario_spacerVertical: some View {
    VStack {
        Spacer()
    }
}

// MARK: - VStack Scenarios

var scenario_vstackDefault: some View {
    VStack {
        Text("First")
        Text("Second")
        Text("Third")
    }
}

var scenario_vstackLeading: some View {
    VStack(alignment: .leading) {
        Text("Short")
        Text("A longer text")
        Text("Mid")
    }
}

var scenario_vstackTrailing: some View {
    VStack(alignment: .trailing) {
        Text("Short")
        Text("A longer text")
        Text("Mid")
    }
}

var scenario_vstackSpacing20: some View {
    VStack(spacing: 20) {
        Text("First")
        Text("Second")
        Text("Third")
    }
}

var scenario_vstackWithSpacer: some View {
    VStack {
        Text("Top")
        Spacer()
        Text("Bottom")
    }
}

var scenario_vstackNested: some View {
    VStack(spacing: 10) {
        VStack(spacing: 4) {
            Text("Group 1 - A")
            Text("Group 1 - B")
        }
        VStack(spacing: 4) {
            Text("Group 2 - A")
            Text("Group 2 - B")
        }
    }
}

// MARK: - HStack Scenarios

var scenario_hstackDefault: some View {
    HStack {
        Text("Left")
        Text("Right")
    }
}

var scenario_hstackTop: some View {
    HStack(alignment: .top) {
        Text("Short")
        Text("Tall\nMultiline\nText")
    }
}

var scenario_hstackBottom: some View {
    HStack(alignment: .bottom) {
        Text("Short")
        Text("Tall\nMultiline\nText")
    }
}

var scenario_hstackSpacing20: some View {
    HStack(spacing: 20) {
        Text("Left")
        Text("Right")
    }
}

var scenario_hstackWithSpacer: some View {
    HStack {
        Text("Left")
        Spacer()
        Text("Right")
    }
}

// MARK: - ZStack Scenarios

var scenario_zstackDefault: some View {
    ZStack {
        Color.blue
            .frame(width: 200, height: 200)
        Text("Centered")
    }
}

var scenario_zstackTopLeading: some View {
    ZStack(alignment: .topLeading) {
        Color.blue
            .frame(width: 200, height: 200)
        Text("TopLeading")
    }
}

var scenario_zstackBottomTrailing: some View {
    ZStack(alignment: .bottomTrailing) {
        Color.blue
            .frame(width: 200, height: 200)
        Text("BottomTrailing")
    }
}

// MARK: - Frame Scenarios

var scenario_frameFixed: some View {
    Text("Framed")
        .frame(width: 200, height: 100)
}

var scenario_frameMinMax: some View {
    Text("Constrained")
        .frame(minWidth: 100, maxWidth: 300, minHeight: 50, maxHeight: 150)
}

var scenario_frameMaxWidthInfinity: some View {
    Text("Full Width")
        .frame(maxWidth: .infinity)
}

var scenario_frameAlignmentTopLeading: some View {
    Text("TL")
        .frame(width: 200, height: 200, alignment: .topLeading)
}

var scenario_frameAlignmentBottomTrailing: some View {
    Text("BR")
        .frame(width: 200, height: 200, alignment: .bottomTrailing)
}

var scenario_frameAlignmentCenter: some View {
    Text("C")
        .frame(width: 200, height: 200, alignment: .center)
}

// MARK: - Padding Scenarios

var scenario_paddingDefault: some View {
    Text("Padded")
        .padding()
}

var scenario_paddingCustom: some View {
    Text("Custom Pad")
        .padding(20)
}

var scenario_paddingHorizontal: some View {
    Text("H-Padded")
        .padding(.horizontal, 24)
}

var scenario_paddingNested: some View {
    Text("Double Padded")
        .padding(8)
        .padding(16)
}

// MARK: - Combined Layout Scenarios

var scenario_vstackFramePadding: some View {
    VStack(spacing: 8) {
        Text("Title")
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
        Text("Subtitle")
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
    }
    .padding(.vertical, 12)
}

var scenario_hstackInVstack: some View {
    VStack(spacing: 12) {
        HStack {
            Text("Label")
            Spacer()
            Text("Value")
        }
        .padding(.horizontal, 16)
        HStack {
            Text("Another")
            Spacer()
            Text("Data")
        }
        .padding(.horizontal, 16)
    }
}

var scenario_complexNested: some View {
    VStack(spacing: 16) {
        HStack(spacing: 12) {
            Color.red
                .frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: 4) {
                Text("Title")
                Text("Subtitle")
            }
            Spacer()
        }
        .padding(.horizontal, 16)

        Divider()

        HStack(spacing: 12) {
            Color.green
                .frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: 4) {
                Text("Item 2")
                Text("Description")
            }
            Spacer()
        }
        .padding(.horizontal, 16)
    }
}

var scenario_spacerBetweenTexts: some View {
    VStack {
        Text("Header")
        Spacer()
        Text("Content")
        Spacer()
        Text("Footer")
    }
}

var scenario_twoColumnHstack: some View {
    HStack(spacing: 0) {
        Color.blue
            .frame(width: 120)
        VStack(alignment: .leading, spacing: 8) {
            Text("Main content")
            Text("Second line")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
    }
}

// MARK: - Edge Cases

var scenario_emptyVstack: some View {
    VStack {
        // empty
    }
}

var scenario_singleChildVstack: some View {
    VStack {
        Text("Only child")
    }
}

var scenario_deeplyNestedFrames: some View {
    Text("Deep")
        .frame(width: 100, height: 40)
        .frame(width: 200, height: 100)
        .frame(width: 300, height: 200)
}

// MARK: - App Pattern Scenarios

var scenario_appHeaderContentFooter: some View {
    VStack(spacing: 0) {
        Text("Header")
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        Spacer()
        HStack {
            Text("Status")
            Spacer()
            Text("v1.0")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 4)
    }
}

var scenario_sidebarDetailSplit: some View {
    HStack(spacing: 0) {
        VStack(alignment: .leading, spacing: 4) {
            Text("Item 1")
            Text("Item 2")
            Text("Item 3")
            Text("Item 4")
            Text("Item 5")
        }
        .frame(width: 120)
        .padding(.vertical, 8)

        Color.gray
            .frame(width: 1)

        VStack(alignment: .leading) {
            Text("Detail")
            Spacer()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
    }
}

var scenario_toolbarContentLayout: some View {
    VStack(spacing: 0) {
        HStack {
            Text("Back")
            Spacer()
            Text("Title")
            Spacer()
            Text("Done")
        }
        .padding(8)
        .frame(maxWidth: .infinity)

        Color.gray
            .frame(height: 1)

        Spacer()
    }
}

// MARK: - Modifier Composition Scenarios

var scenario_frameInsidePadding: some View {
    Text("X")
        .frame(width: 100, height: 50)
        .padding(20)
}

var scenario_paddingInsideFrame: some View {
    Text("X")
        .padding(20)
        .frame(width: 200, height: 100)
}

var scenario_nestedAlignmentOverride: some View {
    VStack(alignment: .leading) {
        HStack {
            Text("A")
            Spacer()
        }
        .frame(maxWidth: .infinity)

        Text("B")
            .frame(maxWidth: .infinity, alignment: .trailing)
    }
}

var scenario_stackedFramesWithAlignment: some View {
    Text("Z")
        .frame(width: 50, height: 30, alignment: .bottomTrailing)
        .frame(width: 150, height: 80, alignment: .topLeading)
}

// MARK: - Flex Distribution Scenarios

var scenario_unequalFlexSpacers: some View {
    VStack {
        Text("Top")
        Spacer()
        Text("Mid")
        Spacer()
        Spacer()
        Text("Bottom")
    }
}

var scenario_mixedFixedFlexibleHstack: some View {
    HStack(spacing: 0) {
        Text("Fixed")
            .frame(width: 80)
        Color.blue
        Spacer()
        Text("End")
            .frame(width: 60)
    }
}

// MARK: - Stack space distribution (#131)
//
// A Spacer draws nothing, so each scenario ends with a fixed-size "E": the
// Spacer's length is the gap before it. Expected sizes are from SwiftUI.

/// #131 case 2: two Colors share what the Spacer's 8pt leaves (176 each).
var scenario_flexTwoColorsSpacer: some View {
    HStack(spacing: 0) {
        Color.red
        Color.blue
        Spacer()
        Text("E")
            .frame(width: 40)
    }
}

/// #131 case 4: a Spacer keeps its own minLength (Color 310).
var scenario_flexSpacerMinLength: some View {
    HStack(spacing: 0) {
        Color.blue
        Spacer(minLength: 50)
        Text("E")
            .frame(width: 40)
    }
}

/// #131 case 6: a capped Color leaves the rest to the Spacer (Color 100).
var scenario_flexCappedColorSpacer: some View {
    HStack(spacing: 0) {
        Color.blue
            .frame(maxWidth: 100)
        Spacer()
        Text("E")
            .frame(width: 40)
    }
}

/// #131 case 9: default spacing adds no gap beside the Spacer (Color 352).
var scenario_flexSpacerDefaultSpacing: some View {
    HStack {
        Color.blue
        Spacer()
        Text("E")
            .frame(width: 40)
    }
}

/// #131 case 11: case 2 as a VStack (276 each).
var scenario_flexTwoColorsSpacerVStack: some View {
    VStack(spacing: 0) {
        Color.red
        Color.blue
        Spacer()
        Text("E")
            .frame(height: 40)
    }
}

/// #138: the higher layoutPriority takes what it can first (red 250, blue 102).
/// Without priority they'd split evenly (176 each).
var scenario_flexLayoutPriority: some View {
    HStack(spacing: 0) {
        Color.red
            .frame(maxWidth: 250)
            .layoutPriority(1)
        Color.blue
        Spacer()
        Text("E")
            .frame(width: 40)
    }
}

// MARK: - Edge Cases (new)

var scenario_zeroSpacingVstack: some View {
    VStack(spacing: 0) {
        Text("A")
        Text("B")
        Text("C")
    }
}

var scenario_deeplyNestedPaddingFrame: some View {
    Text("X")
        .padding(4)
        .frame(width: 80, height: 40)
        .padding(8)
        .frame(width: 150, height: 80)
        .padding(12)
}

// MARK: - Regression guards (2026-04-15)

/// A single short Text wrapped in `.frame(maxWidth: .infinity, minHeight: 180)`
/// should render vertically centered within the 180-tall frame on GTK —
/// i.e. the Text's y-origin should be roughly `(180 - textHeight) / 2`
/// rather than `0` (top-aligned). Pre-fix, GTK's `FrameView` used
/// default GtkBox packing here (`gtk_box_append` only), which pins the
/// child to the top of the packing axis. The fix inserts `vexpand`
/// spacers around the child when alignment is `.center` (the default).
/// Mirrors the macOS SwiftUI behavior where `.frame(minHeight:)` with a
/// default-center alignment centers content vertically.
var scenario_frameMinHeightCentersContent: some View {
    Text("Centered")
        .frame(maxWidth: .infinity, minHeight: 180)
}

/// The combined "width can grow via `maxWidth: .infinity`, height has a
/// hard minimum" case that Synca's `FolderDropZone` relies on. Hits the
/// `widthMayGrowWithParent && !heightMayGrowWithParent` branch of
/// `gtkFrameParentFlexibleAxes`. Tight-coupled to the vertical
/// centering fix — if the else-branch of that function goes back to
/// raw `gtk_box_append`, this scenario's rendered output would shift
/// the inner VStack to the top of the frame.
var scenario_frameMaxWidthInfinityMinHeight: some View {
    VStack {
        Text("Top")
        Text("Bottom")
    }
    .frame(maxWidth: .infinity, minHeight: 180)
}

/// A Text with a long content, `.lineLimit(1)`, and
/// `.truncationMode(.middle)` placed in a parent narrower than the
/// natural text width. On GTK, pre-workaround, this degenerated to
/// rendering just "…" because Pango's ellipsize minimum was the
/// ellipsis glyph width and the parent allocation chain only delivered
/// that minimum. The current workaround (`gtk_label_set_width_chars
/// (..., 40)` in `LineLimitView`) keeps Pango's natural-width request
/// at ~40 chars so middle-truncation produces readable start/end
/// fragments. If this scenario's rendered leaf ever shows a label
/// width close to 0 / a single ellipsis, the workaround has
/// regressed or the underlying hexpand-chain bug re-surfaced.
var scenario_textMiddleTruncationNarrow: some View {
    Text("/home/kyoshikawa/Documents/projects/synca-test/synca-test/source")
        .lineLimit(1)
        .truncationMode(.middle)
        .frame(width: 200)
}

// MARK: - ScrollView sizing
//
// Backends disagree on how wide a vertical ScrollView is when its content
// is narrower than the offered width: the macOS and Web screenshots of
// ParityViewsContainers hug the content, GTK4 and Win32 fill the width.
// These scenarios pin it down against real SwiftUI. A ScrollView isn't a
// leaf itself, so each one exposes its size through leaf positions.

/// Mirrors ParityViewsContainers. The rows' x shows whether the ScrollView
/// hugs its content (x ~ 0) or fills the width and centers it.
var scenario_scrollViewVerticalLeadingVStack: some View {
    VStack(alignment: .leading, spacing: 0) {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                Text("Scroll item 0")
                Text("Scroll item 1")
            }
        }
        .frame(height: 80)
    }
}

/// A flexible Color beside a vertical ScrollView with narrow content. The
/// Color's x is the ScrollView's width: ~ the text width if it hugs, ~ half
/// the row if both are flexible.
var scenario_scrollViewVerticalHStackSibling: some View {
    HStack(spacing: 0) {
        ScrollView {
            Text("Row")
        }
        .frame(height: 80)
        Color.red
            .frame(height: 20)
    }
}

/// Same as above with a 2-axis ScrollView (as used by SimplePaint), whose
/// macOS screenshot fills its column.
var scenario_scrollViewBothAxesHStackSibling: some View {
    HStack(spacing: 0) {
        ScrollView([.horizontal, .vertical]) {
            Color.blue
                .frame(width: 100, height: 50)
        }
        .frame(height: 80)
        Color.red
            .frame(height: 20)
    }
}

/// A vertical ScrollView inside a fixed-width frame hugs its content's
/// width and is centered in the frame (macOS 27.2.1: 26pt, ~47pt in).
/// The yellow background makes the ScrollView's own frame a leaf.
var scenario_scrollViewVerticalFixedFrame: some View {
    ScrollView {
        Text("Row")
    }
    .background(Color.yellow)
    .frame(width: 120, height: 60)
}

// MARK: - Default stack spacing between kinds of views
//
// SwiftUI picks the default gap per pair of neighbors; these record the
// gaps for pairs other than Text/Text (vstack-default: 0, hstack-default: 8).

var scenario_spacingTextTitleText: some View {
    VStack {
        Text("Title").font(.title)
        Text("Body")
    }
}

var scenario_spacingTextHeadlineCaption: some View {
    VStack {
        Text("Head").font(.headline)
        Text("Cap").font(.caption)
    }
}

var scenario_spacingTextButton: some View {
    VStack {
        Text("Label")
        Button("Tap") {}
    }
}

var scenario_spacingTextColor: some View {
    VStack {
        Text("Label")
        Color.blue.frame(width: 40, height: 20)
    }
}

var scenario_spacingColorColor: some View {
    VStack {
        Color.red.frame(width: 40, height: 20)
        Color.blue.frame(width: 40, height: 20)
    }
}

var scenario_spacingTextPaddedText: some View {
    VStack {
        Text("A")
        Text("B").padding(4)
    }
}

var scenario_spacingTextBackgroundText: some View {
    VStack {
        Text("A")
        Text("B").background(Color.yellow)
    }
}

var scenario_spacingTextToggle: some View {
    VStack {
        Text("Label")
        Toggle("On", isOn: .constant(true))
    }
}

var scenario_spacingTextImage: some View {
    VStack {
        Text("Label")
        Image(systemName: "star.fill")
    }
}

var scenario_spacingNestedVStacks: some View {
    VStack {
        VStack {
            Text("A")
            Text("B")
        }
        VStack {
            Text("C")
            Text("D")
        }
    }
}

var scenario_spacingHStackTextButton: some View {
    HStack {
        Text("Label")
        Button("Tap") {}
    }
}

var scenario_spacingHStackTextColor: some View {
    HStack {
        Text("Label")
        Color.blue.frame(width: 40, height: 20)
    }
}
