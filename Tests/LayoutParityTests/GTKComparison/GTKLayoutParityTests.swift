/// GTK layout parity tests.
///
/// Renders the same layout scenarios using SwiftOpenUI + GTK backend,
/// captures widget tree positions, and compares against macOS reference fixtures.
///
/// Run on Linux:
///   swift test --filter GTKLayoutParityTests

#if os(Linux)
import XCTest
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge
import LayoutParityShared

final class GTKLayoutParityTests: XCTestCase {

    private var fixturesDir: URL {
        let thisFile = URL(fileURLWithPath: #filePath)
        let parityDir = thisFile
            .deletingLastPathComponent()  // GTKComparison/
            .deletingLastPathComponent()  // LayoutParityTests/
        return parityDir.appendingPathComponent("Fixtures")
    }

    override class func setUp() {
        super.setUp()
        if gtk_is_initialized() == 0 {
            _ = gtk_init_check()
        }
    }

    // MARK: - Compare All Scenarios

    /// Scenarios with a known residual that the per-pair text-metric rule in
    /// `compareLeaves` cannot absorb, where the drift is nevertheless a pure
    /// font-metric cascade rather than a layout bug. Tracked so failures on
    /// genuinely new scenarios still fail the suite loudly. An entry may
    /// also pass, depending on the machine's fonts; that is reported, not
    /// failed (#99).
    ///
    /// - `sidebar-detail-split`: a 5-item VStack is vertically centered next
    ///   to a detail pane. GTK's 18pt Pango line height (vs macOS 16pt)
    ///   cumulates across the sidebar, shifting the centered origin by ~5pt
    ///   while the adjacent Detail leaf adds its own 2pt height delta. The
    ///   resulting 7pt gap drift is pure text metric but is not explainable
    ///   from the two adjacent leaves alone. Broadening the rule to a
    ///   cumulative-snapshot allowance was rejected in review as too easy to
    ///   abuse. Left as a known residual to either fix via font matching or
    ///   re-score under a future column-scoped rule.
    ///
    /// - `scrollview-vertical-hstack-sibling`: the vertical ScrollView hugs
    ///   its `Text("Row")`, as on macOS, so the Color sibling starts where the
    ///   text ends. "Row" is 26pt wide in SF but ~30pt in common Linux fonts
    ///   (Ubuntu Sans), so the sibling's x and width are off by that text
    ///   width alone (26/374 vs 30/370). A real split bug shows as 200/200.
    ///
    /// - `scrollview-vertical-fixed-frame`: a vertical ScrollView of one
    ///   Text, hugging it inside a 120pt frame. Its background leaf is as
    ///   wide as the text: ~30pt in common Linux fonts (Ubuntu Sans) against
    ///   SF's 26pt. A ScrollView that wrongly filled the frame shows as 120.
    static let knownStructuralResiduals: Set<String> = [
        "sidebar-detail-split",
        "scrollview-vertical-hstack-sibling",
        "scrollview-vertical-fixed-frame",
        // Default spacing between kinds of views: every gap matches macOS
        // (0 between text-like neighbors in a VStack, 8 otherwise,
        // `defaultStackSpacing`). What differs is how the views are
        // recorded or sized:
        // - a native Button or Toggle, which macOS records as several
        //   layers and GTK as a control whose leaf is its inner label (a
        //   Button's label 5 px inside it), or icon and label;
        "spacing-text-button",
        "spacing-text-toggle",
        "spacing-hstack-text-button",
        // - a `.background(Color)` on a Text, recorded by macOS as a layer
        //   of its own and by GTK as the Text's own CSS background;
        "spacing-text-background-text",
        // - the Linux font's 36 pt "Label" against SF's 33, moving the
        //   Color after it 3 pt right (the 8 pt gap matches).
        "spacing-hstack-text-color",
    ]

    func testCompareAllScenariosAgainstReference() throws {
        try requireGTK()

        var passed: [(String, LeafComparisonResult)] = []
        var failed: [(String, LeafComparisonResult)] = []
        var knownResiduals: [(String, LeafComparisonResult)] = []
        var skipped: [String] = []
        var errors: [(String, Error)] = []

        for (name, view) in allLayoutScenarios {
            let fixtureURL = fixturesDir.appendingPathComponent("\(name).json")
            guard FileManager.default.fileExists(atPath: fixtureURL.path) else {
                skipped.append(name)
                continue
            }

            do {
                let reference = try readSnapshot(from: fixtureURL)
                let actual = try captureGTKLayout(
                    scenario: name,
                    view: view,
                    width: parityRootWidth,
                    height: parityRootHeight
                )

                let result = compareLeaves(
                    reference: reference,
                    actual: actual,
                    tolerances: ParityTolerances()
                )

                if result.passed {
                    passed.append((name, result))
                } else if Self.knownStructuralResiduals.contains(name) {
                    knownResiduals.append((name, result))
                } else {
                    failed.append((name, result))
                }

                // Print normalized leaves for comparison
                let refLeaves = sortLeaves(normalizeLeaves(
                    sortLeaves(extractLeaves(from: reference.root))
                ))
                let actLeaves = sortLeaves(normalizeLeaves(
                    sortLeaves(extractLeaves(from: actual.root))
                ))

                print("=== \(name) ===")
                print("macOS (normalized):")
                for leaf in refLeaves { print("  \(leaf)") }
                print("GTK (normalized):")
                for leaf in actLeaves { print("  \(leaf)") }
                if !result.passed {
                    print(result)
                } else {
                    print("PASS")
                }
                print()
            } catch {
                errors.append((name, error))
            }
        }

        // Collect text-metric diffs from ALL scenarios (passed + failed + known residuals)
        let allResults = passed + failed + knownResiduals
        let totalStructuralFailures = failed.flatMap { $0.1.structuralDiffs }.count
        let totalTextMetricInfo = allResults.flatMap { $0.1.textMetricDiffs }.count

        print("\n=== PARITY SUMMARY ===")
        print("Passed:         \(passed.count) (no structural failures)")
        print("Failed:         \(failed.count) (structural layout bugs)")
        print("Known residual: \(knownResiduals.count) (tracked, non-fatal)")
        print("Skipped:        \(skipped.count) (no reference fixture)")
        print("Errors:         \(errors.count)")
        print("")
        print("Structural failures: \(totalStructuralFailures) diffs across \(failed.count) scenarios")
        print("Text-metric info:    \(totalTextMetricInfo) diffs across \(allResults.count) scenarios (expected, not bugs)")

        for (name, result) in failed {
            print("\nFAILED: \(name)")
            print(result)
        }
        for (name, result) in knownResiduals {
            print("\nKNOWN RESIDUAL: \(name)")
            print(result)
        }
        for (name, err) in errors {
            print("\nERROR: \(name): \(err)")
        }

        // A residual that passes is reported, not failed. Whether it passes
        // depends on the machine's fonts: with GTK's 18pt line height it
        // drifts, with a font closer to macOS's 16pt it doesn't (#99). The set
        // lists scenarios that MAY drift; remove an entry once it passes on
        // every machine the suite runs on.
        let unexpectedlyPassing = passed
            .map { $0.0 }
            .filter { Self.knownStructuralResiduals.contains($0) }
        for name in unexpectedlyPassing {
            print("NOTE: \(name) is listed as knownStructuralResiduals but passes on this machine's fonts.")
        }

        // Hard-fail the test on structural failures or errors
        for (name, result) in failed {
            XCTFail("\(name): \(result.structuralDiffs.count) structural layout failure(s)")
        }
        for (name, err) in errors {
            XCTFail("\(name): capture error: \(err)")
        }
    }

    // MARK: - Individual Scenario Tests

    func testGTKCapture_vstackDefault() throws {
        try requireGTK()
        let snapshot = try captureGTKLayout(
            scenario: "vstack-default",
            view: AnyView(scenario_vstackDefault),
            width: parityRootWidth,
            height: parityRootHeight
        )
        print(snapshot.root)
        XCTAssertGreaterThan(snapshot.root.children.count, 0)
    }

    func testGTKCapture_hstackWithSpacer() throws {
        try requireGTK()
        let snapshot = try captureGTKLayout(
            scenario: "hstack-with-spacer",
            view: AnyView(scenario_hstackWithSpacer),
            width: parityRootWidth,
            height: parityRootHeight
        )
        print(snapshot.root)
        XCTAssertGreaterThan(snapshot.root.children.count, 0)
    }

    func testGTKCapture_complexNested() throws {
        try requireGTK()
        let snapshot = try captureGTKLayout(
            scenario: "complex-nested",
            view: AnyView(scenario_complexNested),
            width: parityRootWidth,
            height: parityRootHeight
        )
        print(snapshot.root)
        XCTAssertGreaterThan(snapshot.root.children.count, 0)
    }

    // MARK: - Dump All (gated, not run by default)

    /// Dumps all GTK snapshots to the fixtures directory for manual inspection.
    /// Skipped unless DUMP_PARITY_SNAPSHOTS=1 is set — avoids dirtying the
    /// working tree during normal test runs.
    ///
    /// Usage: DUMP_PARITY_SNAPSHOTS=1 swift test --filter testDumpAllGTKSnapshots
    func testDumpAllGTKSnapshots() throws {
        try requireGTK()
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["DUMP_PARITY_SNAPSHOTS"] == "1",
            "Set DUMP_PARITY_SNAPSHOTS=1 to run snapshot dumps"
        )

        for (name, view) in allLayoutScenarios {
            do {
                let snapshot = try captureGTKLayout(
                    scenario: name,
                    view: view,
                    width: parityRootWidth,
                    height: parityRootHeight
                )
                print("=== GTK: \(name) ===")
                print(snapshot.root)
                print()

                let url = fixturesDir.appendingPathComponent("gtk-\(name).json")
                try writeSnapshot(snapshot, to: url)
            } catch {
                print("=== GTK: \(name) ERROR: \(error) ===\n")
            }
        }
    }
}

// MARK: - GTK Layout Capture Engine

func captureGTKLayout(
    scenario: String,
    view: AnyView,
    width: Double,
    height: Double
) throws -> LayoutSnapshot {
    // Render the SwiftOpenUI view to a GTK widget tree
    let widget = widgetFromOpaque(gtkRenderView(view))

    // Force the widget to realize at the target size
    // Create a temporary offscreen window to host the widget
    let window = gtk_window_new()!
    gtk_window_set_default_size(
        windowPointer(window),
        Int32(width),
        Int32(height)
    )
    gtk_window_set_child(windowPointer(window), widget)

    // Match GTK4Backend root behavior: non-expanding content gets centered,
    // expanding content fills. This mirrors GTK4Backend.swift lines 99-109.
    if gtk_widget_get_hexpand(widget) == 0 {
        gtk_widget_set_halign(widget, GTK_ALIGN_CENTER)
        gtk_widget_set_hexpand(widget, 1)
    } else {
        gtk_widget_set_halign(widget, GTK_ALIGN_FILL)
    }
    if gtk_widget_get_vexpand(widget) == 0 {
        gtk_widget_set_valign(widget, GTK_ALIGN_CENTER)
        gtk_widget_set_vexpand(widget, 1)
    } else {
        gtk_widget_set_valign(widget, GTK_ALIGN_FILL)
    }

    // Allocate at the target size
    gtk_widget_allocate(widget, Int32(width), Int32(height), -1, nil)

    // Walk the widget tree
    let rootNode = captureGTKWidgetTree(
        widget: widget,
        rootWidget: widget
    )

    // Clean up
    gtk_window_set_child(windowPointer(window), nil)
    gtk_window_destroy(windowPointer(window))

    let formatter = ISO8601DateFormatter()
    return LayoutSnapshot(
        scenario: scenario,
        rootWidth: width,
        rootHeight: height,
        root: rootNode,
        platform: "Linux-GTK4",
        capturedAt: formatter.string(from: Date())
    )
}

/// Recursively walk GTK widget tree, converting to LayoutNode.
func captureGTKWidgetTree(
    widget: UnsafeMutablePointer<GtkWidget>,
    rootWidget: UnsafeMutablePointer<GtkWidget>
) -> LayoutNode {
    // Get position relative to root
    let origin: ViewPoint
    if widget == rootWidget {
        origin = .zero
    } else {
        var srcPt = graphene_point_t()
        graphene_point_init(&srcPt, 0, 0)
        var dstPt = graphene_point_t()
        _ = gtk_widget_compute_point(widget, rootWidget, &srcPt, &dstPt)
        origin = ViewPoint(x: Double(dstPt.x), y: Double(dstPt.y))
    }

    let size = ViewSize(
        width: Double(gtk_widget_get_width(widget)),
        height: Double(gtk_widget_get_height(widget))
    )

    // Walk children
    var children: [LayoutNode] = []
    var child = gtk_widget_get_first_child(widget)
    while let c = child {
        let childGObject = UnsafeMutableRawPointer(c).assumingMemoryBound(to: GObject.self)
        if g_object_get_data(childGObject, gtkSwiftLayoutHelperMarker) == nil {
            children.append(captureGTKWidgetTree(widget: c, rootWidget: rootWidget))
        }
        child = gtk_widget_get_next_sibling(c)
    }

    // A solid `.background(Color)` is CSS `background-color` on the content
    // widget itself, so it has no widget of its own. Record the fill as a
    // color leaf covering the widget, inserted first, as the macOS capture
    // records its fill layer (and as the Win32 capture does).
    let gobjectForMarkers = UnsafeMutableRawPointer(widget).assumingMemoryBound(to: GObject.self)
    let solidBackground: LayoutNode? =
        g_object_get_data(gobjectForMarkers, gtkSwiftSolidBackgroundMarker) == nil ? nil
        : LayoutNode(tag: "color:background", viewType: "Color",
                     x: origin.x, y: origin.y, width: size.width, height: size.height)
    if let solidBackground { children.insert(solidBackground, at: 0) }

    let typeName = String(cString: g_type_name(gtk_swift_get_widget_type(widget)))
    if typeName == "GtkScrolledWindow",
       let clippedLabel = gtkSingleLabelDescendant(in: widget) {
        let tag = gtkIdentifyWidget(clippedLabel, typeName: "GtkLabel")
        let label = LayoutNode(
            tag: tag,
            viewType: "GtkLabel",
            x: origin.x,
            y: origin.y,
            width: size.width,
            height: size.height,
            children: []
        )
        guard let solidBackground else { return label }
        // Keep the clipped label as a leaf, beside the background's.
        return LayoutNode(
            tag: gtkIdentifyWidget(widget, typeName: typeName),
            viewType: typeName,
            x: origin.x,
            y: origin.y,
            width: size.width,
            height: size.height,
            children: [solidBackground, label]
        )
    }
    let tag = gtkIdentifyWidget(widget, typeName: typeName)

    // Map hosted node kinds to semantic view types for leaf extraction
    let gobject = UnsafeMutableRawPointer(widget).assumingMemoryBound(to: GObject.self)
    let isSpacer = g_object_get_data(gobject, "gtk-swift-spacer") != nil
    let hostedKind = gtkHostedNodeKind(of: widget)
    let effectiveViewType: String
    if isSpacer {
        effectiveViewType = "Spacer"
    } else if hostedKind == .color {
        effectiveViewType = "Color"
    } else {
        effectiveViewType = typeName
    }

    return LayoutNode(
        tag: tag,
        viewType: effectiveViewType,
        x: origin.x,
        y: origin.y,
        width: size.width,
        height: size.height,
        children: children
    )
}

private func gtkSingleLabelDescendant(
    in widget: UnsafeMutablePointer<GtkWidget>
) -> UnsafeMutablePointer<GtkWidget>? {
    var labels: [UnsafeMutablePointer<GtkWidget>] = []
    gtkCollectLabelDescendants(in: widget, into: &labels)
    return labels.count == 1 ? labels[0] : nil
}

private func gtkCollectLabelDescendants(
    in widget: UnsafeMutablePointer<GtkWidget>,
    into labels: inout [UnsafeMutablePointer<GtkWidget>]
) {
    let typeName = String(cString: g_type_name(gtk_swift_get_widget_type(widget)))
    if typeName == "GtkLabel" {
        labels.append(widget)
        return
    }
    var child = gtk_widget_get_first_child(widget)
    while let c = child {
        gtkCollectLabelDescendants(in: c, into: &labels)
        child = gtk_widget_get_next_sibling(c)
    }
}

/// Identify a GTK widget with a human-readable tag.
private func gtkIdentifyWidget(
    _ widget: UnsafeMutablePointer<GtkWidget>,
    typeName: String
) -> String {
    // Check for widget name set via gtk_widget_set_name
    if let namePtr = gtk_widget_get_name(widget) {
        let name = String(cString: namePtr)
        if !name.isEmpty && name != typeName {
            return name
        }
    }

    // Check if it's a GtkLabel — extract text
    if typeName == "GtkLabel" {
        if let textPtr = gtk_label_get_text(OpaquePointer(widget)) {
            let text = String(cString: textPtr)
            if !text.isEmpty {
                return "text:\(String(text.prefix(40)))"
            }
        }
    }

    return typeName
}

// MARK: - GTK Helpers

private func requireGTK() throws {
    guard gtk_is_initialized() != 0 else {
        throw XCTSkip("GTK not available")
    }
}

#endif // os(Linux)
