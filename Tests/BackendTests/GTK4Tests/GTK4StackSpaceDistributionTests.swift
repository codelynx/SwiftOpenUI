import XCTest
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

/// #131: GTK stacks split their length as SwiftUI does (core's
/// `distributeStackSpace`). Cases are numbered as in core's
/// StackSpaceDistributionTests; each stack is allocated on real widgets,
/// 400 wide (600 tall for the VStack), and the children's frames are read
/// back from GTK.
final class GTK4StackSpaceDistributionTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        if gtk_is_initialized() == 0 { _ = gtk_init_check() }
    }

    /// 1: F80, Color, Spacer, F60: the Spacer keeps its 8.
    func testFixedColorSpacerFixed() throws {
        let widths = try lengths(HStack(spacing: 0) {
            Text("F").frame(width: 80)
            Color.blue
            Spacer()
            Text("F").frame(width: 60)
        })
        XCTAssertEqual(widths, [80, 252, 8, 60])
    }

    /// 2: two Colors split what the Spacer's 8 leaves.
    func testTwoColorsAndSpacer() throws {
        let widths = try lengths(HStack(spacing: 0) { Color.red; Color.blue; Spacer() })
        XCTAssertEqual(widths, [196, 196, 8])
    }

    /// 4: a Spacer keeps its own minLength.
    func testSpacerMinLength50() throws {
        let widths = try lengths(HStack(spacing: 0) { Color.blue; Spacer(minLength: 50) })
        XCTAssertEqual(widths, [350, 50])
    }

    /// 6: a capped Color leaves the rest to the Spacer.
    func testCappedColorLeavesRestToSpacer() throws {
        let widths = try lengths(HStack(spacing: 0) { Color.blue.frame(maxWidth: 100); Spacer() })
        XCTAssertEqual(widths, [100, 300])
    }

    /// 9: default spacing adds no gap beside a Spacer.
    func testDefaultSpacingNoGapBesideSpacer() throws {
        let widths = try lengths(HStack { Color.blue; Spacer() })
        XCTAssertEqual(widths, [392, 8])
    }

    /// 10: the higher layoutPriority takes everything first.
    func testLayoutPriority() throws {
        let widths = try lengths(HStack(spacing: 0) {
            Color.red.layoutPriority(1)
            Color.blue
            Spacer()
        })
        XCTAssertEqual(widths, [392, 0, 8])
    }

    /// Two prioritized flexible children, no Spacer: the higher one is
    /// served first, up to its cap; the rest goes to the lower one.
    func testLayoutPriorityWithoutSpacer() throws {
        let widths = try lengths(HStack(spacing: 0) {
            Color.red
            Color.blue.frame(maxWidth: 150).layoutPriority(1)
        })
        XCTAssertEqual(widths, [250, 150])
    }

    /// #142: a modifier outside `.layoutPriority` doesn't hide it, or the
    /// cap of the frame inside it, from the stack.
    func testLayoutPrioritySurvivesOuterPadding() throws {
        let widths = try lengths(HStack(spacing: 0) {
            Color.red.frame(maxWidth: 250).layoutPriority(1).padding(0)
            Color.blue
            Spacer()
            Text("E").frame(width: 40)
        })
        XCTAssertEqual(widths, [250, 102, 8, 40])
    }

    /// Padding adds to the cap it passes through.
    func testCapThroughPaddingAddsInsets() throws {
        let widths = try lengths(HStack(spacing: 0) {
            Color.red.frame(maxWidth: 100).padding(10)
            Spacer()
        })
        XCTAssertEqual(widths, [120, 280])
    }

    /// A custom view's priority reaches the stack through its host.
    func testLayoutPriorityThroughCustomView() throws {
        let widths = try lengths(HStack(spacing: 0) {
            PrioritizedColor()
            Color.blue
            Spacer()
        })
        XCTAssertEqual(widths, [392, 0, 8])
    }

    /// A priority on a view that isn't flexible leaves the split unchanged.
    func testLayoutPriorityOnFixedChildChangesNothing() throws {
        let with = try lengths(HStack(spacing: 0) {
            Text("A").layoutPriority(1).padding(0); Color.red; Color.blue; Spacer()
        })
        let without = try lengths(HStack(spacing: 0) {
            Text("A").padding(0); Color.red; Color.blue; Spacer()
        })
        XCTAssertEqual(with, without)
    }

    /// A stack is not a wrapper: a priority inside a nested stack stays there.
    func testLayoutPriorityDoesNotLeakOutOfNestedStack() throws {
        let widths = try lengths(HStack(spacing: 0) {
            HStack { Color.red.layoutPriority(1) }.padding(0)
            Color.blue
            Spacer()
        })
        XCTAssertEqual(widths, [196, 196, 8])
    }

    /// 11: case 2 as a VStack, 600 tall.
    func testTwoColorsAndSpacerVertical() throws {
        let heights = try lengths(VStack(spacing: 0) { Color.red; Color.blue; Spacer() },
                                  width: 400, height: 600, horizontal: false)
        XCTAssertEqual(heights, [296, 296, 8])
    }

    /// The spacing still applies between two children that aren't Spacers.
    func testSpacingKeptBetweenNonSpacers() throws {
        let frames = try childFrames(HStack(spacing: 10) { Color.red; Color.blue; Spacer() },
                                     width: 400, height: 100)
        // 400 - 10 between the Colors - 8 for the Spacer = 382, split.
        XCTAssertEqual(frames.map(\.width), [191, 191, 8])
        XCTAssertEqual(frames.map(\.x), [0, 201, 392])
    }

    /// A Spacer's minLength counts in the stack's own natural width, with
    /// no spacing beside it.
    func testNaturalWidthCountsSpacerMinLength() throws {
        let root = try render(HStack { Text("A").frame(width: 30); Spacer(minLength: 20); Text("B").frame(width: 30) })
        defer { g_object_unref(gpointer(root)) }
        var natural: gint = 0
        gtk_widget_measure(root, GTK_ORIENTATION_HORIZONTAL, -1, nil, &natural, nil, nil)
        XCTAssertEqual(natural, 80)
    }

    /// Changing minLength isn't reused in place: the planner sees new props.
    func testMinLengthChangeIsNotReused() {
        let old = gtkRetainDescriptorTree(gtkIdentifyDescriptorTree(
            gtkDescribeView(HStack { Color.blue; Spacer() })))
        let plan = gtkPlanDescriptorTree(
            old: old, new: gtkIdentifyDescriptorTree(gtkDescribeView(HStack { Color.blue; Spacer(minLength: 50) })))
        XCTAssertFalse(gtkCanApplyTextColorHostMutation(plan: plan))
    }

    /// A changed priority isn't reused in place; an unchanged one doesn't
    /// stop the content's own narrow update.
    func testLayoutPriorityPlanning() {
        func plan<A: View, B: View>(_ a: A, _ b: B) -> GTK4DescriptorPlan {
            gtkPlanDescriptorTree(
                old: gtkRetainDescriptorTree(gtkIdentifyDescriptorTree(gtkDescribeView(a))),
                new: gtkIdentifyDescriptorTree(gtkDescribeView(b)))
        }
        XCTAssertFalse(gtkCanApplyTextColorHostMutation(plan: plan(
            HStack { Text("a").layoutPriority(1); Spacer() },
            HStack { Text("a").layoutPriority(2); Spacer() })))
        XCTAssertTrue(gtkCanApplyTextColorHostMutation(plan: plan(
            HStack { Text("a").layoutPriority(1); Spacer() },
            HStack { Text("b").layoutPriority(1); Spacer() })))
        // The same with the priority behind padding (#142).
        XCTAssertFalse(gtkCanApplyTextColorHostMutation(plan: plan(
            HStack { Text("a").layoutPriority(1).padding(4); Spacer() },
            HStack { Text("a").layoutPriority(2).padding(4); Spacer() })))
        XCTAssertTrue(gtkCanApplyTextColorHostMutation(plan: plan(
            HStack { Text("a").layoutPriority(1).padding(4); Spacer() },
            HStack { Text("b").layoutPriority(1).padding(4); Spacer() })))
    }

    // MARK: - Helpers

    private func render<V: View>(_ view: V) throws -> UnsafeMutablePointer<GtkWidget> {
        guard gtk_is_initialized() != 0 else {
            throw XCTSkip("GTK could not initialize in this environment.")
        }
        let widget = widgetFromOpaque(gtkRenderView(view))
        g_object_ref_sink(gpointer(widget))
        return widget
    }

    private func lengths<V: View>(_ view: V, width: Int = 400, height: Int = 100,
                                  horizontal: Bool = true) throws -> [Int] {
        try childFrames(view, width: width, height: height)
            .map { horizontal ? $0.width : $0.height }
    }

    /// Allocate the stack at `width` x `height` and read back its children's
    /// frames, relative to the stack.
    private func childFrames<V: View>(_ view: V, width: Int, height: Int) throws
        -> [(x: Int, y: Int, width: Int, height: Int)] {
        let root = try render(view)
        defer { g_object_unref(gpointer(root)) }
        var mw: gint = 0, mh: gint = 0
        gtk_widget_measure(root, GTK_ORIENTATION_HORIZONTAL, -1, &mw, nil, nil, nil)
        gtk_widget_measure(root, GTK_ORIENTATION_VERTICAL, gint(width), &mh, nil, nil, nil)
        gtk_widget_allocate(root, gint(width), gint(height), -1, nil)

        // The stack is the first widget with more than one child.
        var stack = root
        while let only = gtk_widget_get_first_child(stack), gtk_widget_get_next_sibling(only) == nil {
            stack = only
        }
        var frames: [(x: Int, y: Int, width: Int, height: Int)] = []
        var child = gtk_widget_get_first_child(stack)
        while let c = child {
            var b = graphene_rect_t()
            XCTAssertNotEqual(gtk_widget_compute_bounds(c, stack, &b), 0)
            frames.append((Int(b.origin.x.rounded()), Int(b.origin.y.rounded()),
                           Int(b.size.width.rounded()), Int(b.size.height.rounded())))
            child = gtk_widget_get_next_sibling(c)
        }
        return frames
    }
}

private struct PrioritizedColor: View {
    var body: some View { Color.red.layoutPriority(1) }
}
