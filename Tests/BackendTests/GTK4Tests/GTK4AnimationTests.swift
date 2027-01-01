import XCTest
import SwiftOpenUI
@testable import BackendGTK4
import CGTK
import CGTKBridge

final class GTK4AnimationTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        if gtk_is_initialized() == 0 {
            _ = gtk_init_check()
        }
    }

    // MARK: - Opacity

    func testOpacityViewSetsGtkOpacity() throws {
        try requireGTK()

        let widget = widgetFromOpaque(gtkRenderView(Text("Hi").opacity(0.5)))
        XCTAssertEqual(gtk_widget_get_opacity(widget), 0.5, accuracy: 0.01)
    }

    func testFullOpacityIsDefault() throws {
        try requireGTK()

        let widget = widgetFromOpaque(gtkRenderView(Text("Hi")))
        XCTAssertEqual(gtk_widget_get_opacity(widget), 1.0, accuracy: 0.01)
    }

    // MARK: - Offset widget data

    func testOffsetViewStoresWidgetData() throws {
        try requireGTK()

        let widget = widgetFromOpaque(gtkRenderView(Text("Hi").offset(x: 10, y: 20)))
        XCTAssertEqual(gtkTransforms(of: widget), [.offset(x: 10, y: 20)])
    }

    func testOffsetViewStoresZeroValues() throws {
        try requireGTK()

        let widget = widgetFromOpaque(gtkRenderView(Text("Hi").offset(x: 0, y: 0)))
        XCTAssertEqual(gtkTransforms(of: widget), [.offset(x: 0, y: 0)])
    }

    // MARK: - Scale widget data

    func testScaleEffectViewStoresWidgetData() throws {
        try requireGTK()

        let widget = widgetFromOpaque(gtkRenderView(Text("Hi").scaleEffect(1.5)))
        XCTAssertEqual(gtkTransforms(of: widget), [.scale(x: 1.5, y: 1.5)])
    }

    // MARK: - Rotation widget data

    func testRotationViewStoresWidgetData() throws {
        try requireGTK()

        let widget = widgetFromOpaque(gtkRenderView(Text("Hi").rotationEffect(45.0)))
        XCTAssertEqual(gtkTransforms(of: widget), [.rotation(degrees: 45)])
    }

    // MARK: - Transform CSS

    func testTransformCSS() {
        XCTAssertEqual(gtkTransformCSS([.offset(x: 10, y: -20)]), "transform: translate(10.0px, -20.0px);")
        XCTAssertEqual(gtkTransformCSS([.scale(x: 2, y: 0.5)]), "transform: scale(2.0, 0.5);")
        XCTAssertEqual(gtkTransformCSS([.rotation(degrees: 90)]), "transform: rotate(90.0deg);")
        // The outermost is first.
        XCTAssertEqual(gtkTransformCSS([.offset(x: 5, y: 10), .scale(x: 2, y: 2), .rotation(degrees: 45)]),
                       "transform: rotate(45.0deg) scale(2.0, 2.0) translate(5.0px, 10.0px);")
        // One that changes nothing keeps its position, for an animation.
        XCTAssertEqual(gtkTransformCSS([.offset(x: 0, y: 0), .rotation(degrees: 0), .scale(x: 1, y: 1)]),
                       "transform: scale(1.0, 1.0) rotate(0.0deg) translate(0.0px, 0.0px);")
    }

    func testWhatAnimates() {
        let offset = GTKTransform.offset(x: 1, y: 0), scale = GTKTransform.scale(x: 2, y: 2)
        XCTAssertTrue(gtkAnimates(from: [offset, scale], to: [.offset(x: 9, y: 0), scale]))
        XCTAssertFalse(gtkAnimates(from: [offset, scale], to: [offset, scale]))
        XCTAssertFalse(gtkAnimates(from: [offset], to: [offset, scale]))
        XCTAssertFalse(gtkAnimates(from: [offset, scale], to: [scale, offset]))
        XCTAssertFalse(gtkAnimates(from: [], to: [offset]))
    }

    func testTransformsOfAKindMerge() throws {
        try requireGTK()
        let widget = widgetFromOpaque(gtkRenderView(Text("Hi").offset(x: 5).offset(y: 9).scaleEffect(2).scaleEffect(3)
            .rotationEffect(20).rotationEffect(25).offset(x: 1)))
        XCTAssertEqual(gtkTransforms(of: widget),
                       [.offset(x: 5, y: 9), .scale(x: 6, y: 6), .rotation(degrees: 45), .offset(x: 1, y: 0)])
    }

    // MARK: - Descriptor conformance

    func testOpacityViewDescriptor() throws {
        try requireGTK()

        let view = Text("Hi").opacity(0.7)
        guard let describable = view as? GTKDescribable else {
            return XCTFail("OpacityView should conform to GTKDescribable")
        }
        let node = describable.gtkDescribeNode()
        XCTAssertEqual(node.kind, .opacity)
        XCTAssertEqual(node.typeName, "OpacityView")
        if case .opacity(let desc) = node.props {
            XCTAssertEqual(desc.opacity, 0.7)
        } else {
            XCTFail("Expected .opacity props")
        }
    }

    func testOffsetViewDescriptor() throws {
        try requireGTK()

        let view = Text("Hi").offset(x: 3, y: 4)
        guard let describable = view as? GTKDescribable else {
            return XCTFail("OffsetView should conform to GTKDescribable")
        }
        let node = describable.gtkDescribeNode()
        XCTAssertEqual(node.kind, .offset)
        if case .offset(let desc) = node.props {
            XCTAssertEqual(desc.x, 3)
            XCTAssertEqual(desc.y, 4)
        } else {
            XCTFail("Expected .offset props")
        }
    }

    func testScaleEffectViewDescriptor() throws {
        try requireGTK()

        let view = Text("Hi").scaleEffect(2.0)
        guard let describable = view as? GTKDescribable else {
            return XCTFail("ScaleEffectView should conform to GTKDescribable")
        }
        let node = describable.gtkDescribeNode()
        XCTAssertEqual(node.kind, .scale)
        if case .scale(let desc) = node.props {
            XCTAssertEqual(desc.scaleX, 2.0)
            XCTAssertEqual(desc.scaleY, 2.0)
        } else {
            XCTFail("Expected .scale props")
        }
    }

    func testRotationViewDescriptor() throws {
        try requireGTK()

        let view = Text("Hi").rotationEffect(45.0)
        guard let describable = view as? GTKDescribable else {
            return XCTFail("RotationView should conform to GTKDescribable")
        }
        let node = describable.gtkDescribeNode()
        XCTAssertEqual(node.kind, .rotation)
        if case .rotation(let desc) = node.props {
            XCTAssertEqual(desc.angle, 45.0)
        } else {
            XCTFail("Expected .rotation props")
        }
    }

    func testAnimatedViewDescriptor() throws {
        try requireGTK()

        let view = Text("Hi").animation(.linear)
        guard let describable = view as? GTKDescribable else {
            return XCTFail("AnimatedView should conform to GTKDescribable")
        }
        let node = describable.gtkDescribeNode()
        XCTAssertEqual(node.kind, .animated)
        XCTAssertEqual(node.typeName, "AnimatedView")
        if case .animated(let desc) = node.props {
            XCTAssertEqual(desc.curve, "linear")
            XCTAssertEqual(desc.duration, 0.35)
        } else {
            XCTFail("Expected .animated props for non-nil animation")
        }
    }

    func testAnimatedViewDescriptorNilAnimation() throws {
        try requireGTK()

        let view = Text("Hi").animation(nil)
        guard let describable = view as? GTKDescribable else {
            return XCTFail("AnimatedView should conform to GTKDescribable")
        }
        let node = describable.gtkDescribeNode()
        XCTAssertEqual(node.props, .none)
    }

    func testAnimatedViewDescriptorDistinguishesCurves() throws {
        try requireGTK()

        let linearView = Text("Hi").animation(.linear)
        let easeInView = Text("Hi").animation(.easeIn)
        let linearNode = (linearView as! GTKDescribable).gtkDescribeNode()
        let easeInNode = (easeInView as! GTKDescribable).gtkDescribeNode()
        XCTAssertNotEqual(linearNode.props, easeInNode.props)
    }
}

private func requireGTK(
    file: StaticString = #filePath,
    line: UInt = #line
) throws {
    guard gtk_is_initialized() != 0 else {
        throw XCTSkip("GTK could not initialize in this environment.", file: file, line: line)
    }
}
