import WinSDK
import CWin32
import CWin32Bridge
import SwiftOpenUI
import Foundation

// MARK: - D2D surface rendering
//
// Renders a fully-D2D-renderable view subtree onto a single HWND
// with a Direct2D render target. Supports opacity and scale transforms.
//
// Only works for views that can be measured and drawn without native
// HWND controls: Text, Color, Divider, and simple modifiers wrapping them.

/// Check if a view can be rendered entirely via D2D (no native HWND controls needed).
func isD2DRenderable<V: View>(_ view: V) -> Bool {
    if view is Text { return true }
    if view is Color { return true }
    if view is Divider { return true }
    if view is Spacer { return false } // layout-only, not drawable
    if view is EmptyView { return true }

    // Modifiers wrapping D2D-renderable content
    if let v = view as? any _D2DContentAccess {
        return v._isContentD2DRenderable
    }

    return false
}

/// Internal protocol for checking if a modifier's content is D2D-renderable.
/// Avoids exposing generic content types.
protocol _D2DContentAccess {
    var _isContentD2DRenderable: Bool { get }
}

extension ForegroundColorView: _D2DContentAccess {
    var _isContentD2DRenderable: Bool { isD2DRenderable(content) }
}

extension FontModifiedView: _D2DContentAccess {
    var _isContentD2DRenderable: Bool { isD2DRenderable(content) }
}

extension PaddedView: _D2DContentAccess {
    var _isContentD2DRenderable: Bool { isD2DRenderable(content) }
}

extension BackgroundView: _D2DContentAccess {
    var _isContentD2DRenderable: Bool { isD2DRenderable(content) && isD2DRenderable(background) }
}

extension ScaleEffectView: _D2DContentAccess {
    var _isContentD2DRenderable: Bool { isD2DRenderable(content) }
}

extension OpacityView: _D2DContentAccess {
    var _isContentD2DRenderable: Bool { isD2DRenderable(content) }
}

extension RotationView: _D2DContentAccess {
    var _isContentD2DRenderable: Bool { isD2DRenderable(content) }
}

// MARK: - Drawing state

/// A 2D affine transform in Direct2D's layout (row vectors: a point maps
/// to (x*a + y*c + dx, x*b + y*d + dy)).
struct D2DMatrix: Equatable {
    var a: Float = 1, b: Float = 0, c: Float = 0, d: Float = 1, dx: Float = 0, dy: Float = 0

    static let identity = D2DMatrix()

    static func translation(_ x: Float, _ y: Float) -> D2DMatrix { D2DMatrix(dx: x, dy: y) }

    /// Scales by `s` about (`cx`, `cy`).
    static func scale(_ s: Float, aboutX cx: Float, y cy: Float) -> D2DMatrix {
        D2DMatrix(a: s, d: s, dx: cx - cx * s, dy: cy - cy * s)
    }

    /// Rotates by `radians` about (`cx`, `cy`).
    static func rotation(_ radians: Float, aboutX cx: Float, y cy: Float) -> D2DMatrix {
        let cosA = cos(radians), sinA = sin(radians)
        return D2DMatrix(a: cosA, b: sinA, c: -sinA, d: cosA,
                         dx: cx - cx * cosA + cy * sinA, dy: cy - cx * sinA - cy * cosA)
    }

    /// This transform, then `outer`.
    func then(_ outer: D2DMatrix) -> D2DMatrix {
        D2DMatrix(a: a * outer.a + b * outer.c, b: a * outer.b + b * outer.d,
                  c: c * outer.a + d * outer.c, d: c * outer.b + d * outer.d,
                  dx: dx * outer.a + dy * outer.c + outer.dx, dy: dx * outer.b + dy * outer.d + outer.dy)
    }
}

/// What modifiers pass down to the content they wrap while a surface
/// measures or draws, as the environment does for native views. Surfaces
/// draw on the UI thread, one at a time.
struct D2DDrawState {
    var foreground: Color?
    var font: Font?
    var opacity: Float = 1
    var transform = D2DMatrix.identity
}

var d2dState = D2DDrawState()

/// Runs `body` with the drawing state changed by `change`, then restores it.
func withD2DState<T>(_ change: (inout D2DDrawState) -> Void, _ body: () -> T) -> T {
    let saved = d2dState
    change(&d2dState)
    defer { d2dState = saved }
    return body()
}

/// Runs `body` with `transform` applied inside the current one.
func d2dWithTransform(_ target: D2DRenderTarget, _ transform: D2DMatrix, _ body: () -> Void) {
    let saved = d2dState.transform
    d2dState.transform = transform.then(saved)
    applyD2DTransform(target, d2dState.transform)
    body()
    d2dState.transform = saved
    applyD2DTransform(target, saved)
}

private func applyD2DTransform(_ target: D2DRenderTarget, _ m: D2DMatrix) {
    d2d1_RenderTarget_SetTransform(target, m.a, m.b, m.c, m.d, m.dx, m.dy)
}

/// Sets the brush's color, faded by the current opacity.
private func d2dSetColor(_ brush: D2DBrush, _ r: Float, _ g: Float, _ b: Float, _ a: Float) {
    d2d1_SolidColorBrush_SetColor(brush, r, g, b, a * d2dState.opacity)
}

private func d2dSetColor(_ brush: D2DBrush, _ color: Color) {
    d2dSetColor(brush, Float(color.red), Float(color.green), Float(color.blue), Float(color.alpha))
}

/// The text format for the current font (body by default).
private func d2dTextFormat(dpiScale: Float) -> DWriteTextFormat? {
    guard let font = d2dState.font else {
        return D2DRenderer.shared.textFormat(fontSize: Float(defaultBodyFontSize) * dpiScale)
    }
    let (fontSize, bold, italic) = fontParametersForD2D(font)
    return D2DRenderer.shared.textFormat(fontSize: fontSize * dpiScale, bold: bold, italic: italic)
}

// MARK: - Measuring and drawing

/// Measure a D2D-renderable view's size.
func d2dMeasure<V: View>(_ view: V, dpiScale: Float) -> (width: Float, height: Float) {
    if let text = view as? Text {
        guard let fmt = d2dTextFormat(dpiScale: dpiScale) else { return (0, 0) }
        let (w, h) = D2DRenderer.shared.measureText(text.content, format: fmt)
        return (w + 4 * dpiScale, h + 2 * dpiScale)
    }
    if view is Color {
        return (20, 20) // natural size, will expand in container
    }
    if view is Divider {
        return (100, 2)
    }
    if view is EmptyView {
        return (0, 0)
    }
    // Walk through wrapper modifiers
    if let v = view as? any _D2DMeasurable {
        return v._d2dMeasureContent(dpiScale: dpiScale)
    }
    return (0, 0)
}

/// Draw a D2D-renderable view onto a render target.
func d2dDraw<V: View>(_ view: V, target: D2DRenderTarget, brush: D2DBrush,
                       x: Float, y: Float, width: Float, height: Float, dpiScale: Float) {
    if let text = view as? Text {
        guard let fmt = d2dTextFormat(dpiScale: dpiScale) else { return }
        d2dSetColor(brush, d2dState.foreground ?? Color(red: 0, green: 0, blue: 0))
        D2DRenderer.shared.drawText(text.content, target: target, format: fmt,
                                     brush: brush, x: x, y: y, width: width, height: height)
        return
    }
    if let color = view as? Color {
        d2dSetColor(brush, color)
        d2d1_RenderTarget_FillRectangle(target, brush, x, y, width, height)
        return
    }
    if view is Divider {
        d2dSetColor(brush, 210.0/255, 210.0/255, 215.0/255, 1)
        let lineY = y + height / 2
        d2d1_RenderTarget_FillRectangle(target, brush, x, lineY, width, 1)
        return
    }
    if let v = view as? any _D2DDrawable {
        v._d2dDrawContent(target: target, brush: brush, x: x, y: y, width: width, height: height, dpiScale: dpiScale)
        return
    }
}

/// Internal protocol for measuring through wrapper modifiers.
protocol _D2DMeasurable {
    func _d2dMeasureContent(dpiScale: Float) -> (width: Float, height: Float)
}

/// Internal protocol for drawing through wrapper modifiers.
protocol _D2DDrawable {
    func _d2dDrawContent(target: D2DRenderTarget, brush: D2DBrush,
                         x: Float, y: Float, width: Float, height: Float, dpiScale: Float)
}

/// A fixed `.frame(width:height:)` (both set, no min/max, centered) over
/// Direct2D content draws in Direct2D too, so `.blur`, `.opacity` and
/// `.scaleEffect` reach it: the frame is its size, a Color fills it, and
/// other content is centered in it.
extension FrameView: _D2DContentAccess, _D2DMeasurable, _D2DDrawable {
    private var isFixedCentered: Bool {
        width != nil && height != nil && minWidth == nil && minHeight == nil
            && maxWidth == nil && maxHeight == nil && alignment == .center
    }

    var _isContentD2DRenderable: Bool { isFixedCentered && isD2DRenderable(content) }

    func _d2dMeasureContent(dpiScale: Float) -> (width: Float, height: Float) {
        (Float(width ?? 0) * dpiScale, Float(height ?? 0) * dpiScale)
    }

    func _d2dDrawContent(target: D2DRenderTarget, brush: D2DBrush,
                         x: Float, y: Float, width: Float, height: Float, dpiScale: Float) {
        if content is Color {
            d2dDraw(content, target: target, brush: brush, x: x, y: y,
                    width: width, height: height, dpiScale: dpiScale)
            return
        }
        let inner = d2dMeasure(content, dpiScale: dpiScale)
        let w = min(inner.width, width), h = min(inner.height, height)
        d2dDraw(content, target: target, brush: brush, x: x + (width - w) / 2, y: y + (height - h) / 2,
                width: w, height: h, dpiScale: dpiScale)
    }
}

/// `.foregroundColor` colors the text inside it.
extension ForegroundColorView: _D2DMeasurable, _D2DDrawable {
    func _d2dMeasureContent(dpiScale: Float) -> (width: Float, height: Float) {
        d2dMeasure(content, dpiScale: dpiScale)
    }

    func _d2dDrawContent(target: D2DRenderTarget, brush: D2DBrush,
                         x: Float, y: Float, width: Float, height: Float, dpiScale: Float) {
        withD2DState({ $0.foreground = color }) {
            d2dDraw(content, target: target, brush: brush, x: x, y: y, width: width, height: height, dpiScale: dpiScale)
        }
    }
}

/// `.font` sets the font of the text inside it.
extension FontModifiedView: _D2DMeasurable, _D2DDrawable {
    func _d2dMeasureContent(dpiScale: Float) -> (width: Float, height: Float) {
        withD2DState({ $0.font = font }) { d2dMeasure(content, dpiScale: dpiScale) }
    }

    func _d2dDrawContent(target: D2DRenderTarget, brush: D2DBrush,
                         x: Float, y: Float, width: Float, height: Float, dpiScale: Float) {
        withD2DState({ $0.font = font }) {
            d2dDraw(content, target: target, brush: brush, x: x, y: y, width: width, height: height, dpiScale: dpiScale)
        }
    }
}

/// `.padding` insets its content; insets are logical points.
extension PaddedView: _D2DMeasurable, _D2DDrawable {
    func _d2dMeasureContent(dpiScale: Float) -> (width: Float, height: Float) {
        let inner = d2dMeasure(content, dpiScale: dpiScale)
        return (inner.width + Float(leading + trailing) * dpiScale,
                inner.height + Float(top + bottom) * dpiScale)
    }

    func _d2dDrawContent(target: D2DRenderTarget, brush: D2DBrush,
                         x: Float, y: Float, width: Float, height: Float, dpiScale: Float) {
        d2dDraw(content, target: target, brush: brush,
                x: x + Float(leading) * dpiScale, y: y + Float(top) * dpiScale,
                width: width - Float(leading + trailing) * dpiScale,
                height: height - Float(top + bottom) * dpiScale, dpiScale: dpiScale)
    }
}

/// `.background` fills the content's bounds behind it.
extension BackgroundView: _D2DMeasurable, _D2DDrawable {
    func _d2dMeasureContent(dpiScale: Float) -> (width: Float, height: Float) {
        d2dMeasure(content, dpiScale: dpiScale)
    }

    func _d2dDrawContent(target: D2DRenderTarget, brush: D2DBrush,
                         x: Float, y: Float, width: Float, height: Float, dpiScale: Float) {
        // The background doesn't take the content's foreground color.
        withD2DState({ $0.foreground = nil }) {
            d2dDraw(background, target: target, brush: brush, x: x, y: y, width: width, height: height, dpiScale: dpiScale)
        }
        d2dDraw(content, target: target, brush: brush, x: x, y: y, width: width, height: height, dpiScale: dpiScale)
    }
}

/// `.scaleEffect` keeps the content's size in layout, as in SwiftUI, and
/// draws it scaled about the center.
extension ScaleEffectView: _D2DMeasurable, _D2DDrawable {
    func _d2dMeasureContent(dpiScale: Float) -> (width: Float, height: Float) {
        d2dMeasure(content, dpiScale: dpiScale)
    }

    func _d2dDrawContent(target: D2DRenderTarget, brush: D2DBrush,
                         x: Float, y: Float, width: Float, height: Float, dpiScale: Float) {
        let scale = Float(max(scaleX, scaleY))
        d2dWithTransform(target, .scale(scale, aboutX: x + width / 2, y: y + height / 2)) {
            d2dDraw(content, target: target, brush: brush, x: x, y: y, width: width, height: height, dpiScale: dpiScale)
        }
    }
}

/// `.opacity` fades everything inside it.
extension OpacityView: _D2DMeasurable, _D2DDrawable {
    func _d2dMeasureContent(dpiScale: Float) -> (width: Float, height: Float) {
        d2dMeasure(content, dpiScale: dpiScale)
    }

    func _d2dDrawContent(target: D2DRenderTarget, brush: D2DBrush,
                         x: Float, y: Float, width: Float, height: Float, dpiScale: Float) {
        withD2DState({ $0.opacity *= Float(opacity) }) {
            d2dDraw(content, target: target, brush: brush, x: x, y: y, width: width, height: height, dpiScale: dpiScale)
        }
    }
}

/// `.rotationEffect` measures as its rotated bounding box (the lifted
/// layer's room; the slot uses the content's size) and draws the content
/// rotated about the center.
extension RotationView: _D2DMeasurable, _D2DDrawable {
    func _d2dMeasureContent(dpiScale: Float) -> (width: Float, height: Float) {
        let inner = d2dMeasure(content, dpiScale: dpiScale)
        let rad = Float(angle) * .pi / 180.0
        let cosA = abs(cos(rad)), sinA = abs(sin(rad))
        return (inner.width * cosA + inner.height * sinA, inner.width * sinA + inner.height * cosA)
    }

    func _d2dDrawContent(target: D2DRenderTarget, brush: D2DBrush,
                         x: Float, y: Float, width: Float, height: Float, dpiScale: Float) {
        let cx = x + width / 2, cy = y + height / 2
        // The content at its natural size, centered, turned about the center.
        let inner = d2dMeasure(content, dpiScale: dpiScale)
        d2dWithTransform(target, .rotation(Float(angle) * .pi / 180.0, aboutX: cx, y: cy)) {
            d2dDraw(content, target: target, brush: brush,
                    x: cx - inner.width / 2, y: cy - inner.height / 2,
                    width: inner.width, height: inner.height, dpiScale: dpiScale)
        }
    }
}

/// Extract font parameters for D2D text format.
private func fontParametersForD2D(_ font: Font) -> (fontSize: Float, bold: Bool, italic: Bool) {
    switch font {
    case .largeTitle:  return (28, false, false)
    case .title:       return (24, false, false)
    case .title2:      return (20, false, false)
    case .title3:      return (18, false, false)
    case .headline:    return (14, true, false)
    case .subheadline: return (12, false, false)
    case .body:        return (14, false, false)
    case .callout:     return (12, false, false)
    case .footnote:    return (10, false, false)
    case .caption:     return (12, false, false)
    case .caption2:    return (10, false, false)
    case .custom(let size, let w, _):
        let bold = w == .bold || w == .semibold || w == .heavy || w == .black
        return (Float(size), bold, false)
    }
}

// MARK: - D2D Surface Host HWND

private let d2dAnimTimerID: UINT_PTR = 9500
private let d2dAnimFrameMs: UInt32 = 16  // ~60 fps

/// The values a Direct2D surface draws its content with, which it animates
/// together: opacity, scale, rotation (degrees) and `.blur` radius (logical
/// points).
struct D2DEffectValues: Equatable {
    var opacity: Float = 1
    var scale: Float = 1
    var angle: Float = 0
    var blur: Float = 0

    func interpolated(to target: D2DEffectValues, _ t: Float) -> D2DEffectValues {
        func mix(_ a: Float, _ b: Float) -> Float { a + (b - a) * t }
        return D2DEffectValues(opacity: mix(opacity, target.opacity), scale: mix(scale, target.scale),
                               angle: mix(angle, target.angle), blur: mix(blur, target.blur))
    }
}

/// State for a D2D surface HWND that renders a view with optional transforms.
class D2DSurfaceState {
    let hwnd: HWND
    var renderTarget: D2DRenderTarget?
    var brush: D2DBrush?
    /// (target, brush, width, height, values)
    let drawContent: (D2DRenderTarget, D2DBrush, Float, Float, D2DEffectValues) -> Void

    // Animation state
    let start: D2DEffectValues
    let target: D2DEffectValues
    var current: D2DEffectValues
    var animationProgress: Float = 1.0  // 0→1, 1.0 = done
    var animationDuration: Float = 0
    var animationCurve: Animation.Curve = .easeInOut
    var animationStartTime: UInt32 = 0
    /// Pixels per logical point, which turns the blur radius into a
    /// Gaussian sigma in pixels.
    var dpiScale: Float = 1
    /// Logical points between the surface's edges and its content, which
    /// the blur's spread fills: set when the surface is a lifted layer's
    /// whole window (docs/proposals/win32-visual-overflow.md).
    var contentInset: Double = 0
    /// Logical points of blur spread drawn into the lifted layer's halo
    /// instead of this window: the blurred content is pushed there with
    /// its alpha, so the views around it show through
    /// (docs/proposals/win32-native-control-effects.md, phase 2). The
    /// window itself isn't shown, so it pushes on creation, on each
    /// animation tick and on resize (`refreshHalo`), not on paint.
    var haloSpread: Double = 0
    /// What the halo shows, so it is pushed only when something drawn
    /// changed.
    private var haloDrawn: (values: D2DEffectValues, width: Int, height: Int, halo: HWND)?
    /// The background behind the surface (an ancestor's `.background`, or
    /// the window color), which it clears to so it doesn't show a box.
    var backgroundCache = InheritedBackgroundCache()

    var currentOpacity: Float { current.opacity }
    var startOpacity: Float { start.opacity }
    var targetOpacity: Float { target.opacity }
    var currentScale: Float { current.scale }
    var startScale: Float { start.scale }
    var targetScale: Float { target.scale }
    /// The blur's Gaussian sigma in pixels now; 0 draws directly.
    var blurSigma: Float { current.blur * dpiScale }

    /// Animates from `from` (the values the view had in the last pass) when
    /// they differ and an animation is in effect; otherwise starts at the
    /// target. A view appearing for the first time doesn't animate.
    init(hwnd: HWND, values: D2DEffectValues, animation: Animation?, from: D2DEffectValues? = nil,
         drawContent: @escaping (D2DRenderTarget, D2DBrush, Float, Float, D2DEffectValues) -> Void) {
        self.hwnd = hwnd
        self.target = values
        self.drawContent = drawContent

        if let anim = animation, anim.duration > 0, let from, from != values {
            self.start = from
            self.current = from
            self.animationDuration = Float(anim.duration)
            self.animationCurve = anim.curve
            self.animationProgress = 0
        } else {
            self.start = values
            self.current = values
        }
    }

    func startAnimation() {
        guard animationProgress < 1.0 else { return }
        animationStartTime = GetTickCount()
        SetTimer(hwnd, d2dAnimTimerID, d2dAnimFrameMs, nil)
    }

    func tick() {
        guard animationDuration > 0 else { return }
        let elapsed = Float(GetTickCount() - animationStartTime) / 1000.0
        let rawProgress = min(elapsed / animationDuration, 1.0)
        animationProgress = applyEasing(rawProgress, curve: animationCurve)
        current = start.interpolated(to: target, animationProgress)

        InvalidateRect(hwnd, nil, false)

        if rawProgress >= 1.0 {
            KillTimer(hwnd, d2dAnimTimerID)
            current = target
        }
        if haloSpread > 0 { refreshHalo() }
    }

    func ensureTarget(width: UInt32, height: UInt32) {
        if renderTarget == nil && width > 0 && height > 0 {
            renderTarget = D2DRenderer.shared.createRenderTarget(for: hwnd, width: width, height: height)
            if let rt = renderTarget {
                brush = D2DRenderer.shared.createBrush(rt, r: 0, g: 0, b: 0)
            }
        }
    }

    func resize(width: UInt32, height: UInt32) {
        if let rt = renderTarget, width > 0, height > 0 {
            D2DRenderer.shared.resize(rt, width: width, height: height)
        }
    }

    func paint() {
        if renderTarget == nil {
            var r = RECT()
            GetClientRect(hwnd, &r)
            ensureTarget(width: UInt32(r.right), height: UInt32(r.bottom))
        }
        guard let rt = renderTarget, let brush = brush else { return }

        var rect = RECT()
        GetClientRect(hwnd, &rect)
        let w = Float(rect.right - rect.left)
        let h = Float(rect.bottom - rect.top)
        guard w > 0, h > 0 else { return }
        // A blur, or room for one that is animating to 0, draws through a
        // bitmap the blur runs over.
        if haloSpread > 0 {
            refreshHalo()
            return
        }
        if blurSigma > 0 || contentInset > 0 {
            paintBlurred(width: Int(w), height: Int(h))
            return
        }

        d2d1_RenderTarget_BeginDraw(rt)
        // Clear to the background behind the surface
        let bg = backgroundCache.color(for: hwnd)
        d2d1_RenderTarget_Clear(rt, bg.r, bg.g, bg.b, 1.0)
        // Draw with the current (possibly animated) values.
        drawContent(rt, brush, w, h, current)

        let hr = d2d1_RenderTarget_EndDraw(rt)
        if hr < 0 { cleanup() }
    }

    /// Draws the content into a 32-bit DIB through a DC render target,
    /// blurs its pixels and copies them to the window: Direct2D 1.0 has no
    /// blur effect.
    ///
    /// The DIB has a margin of background around the content, so its edges
    /// fade into the background as SwiftUI's do, instead of repeating the
    /// border pixels (a solid fill would stay unchanged). Only the view's
    /// own bounds are shown: layout reads window sizes, so the window can't
    /// grow to show the fade outside them.
    private func paintBlurred(width: Int, height: Int) {
        // With an inset the surface already has room for the spread and
        // shows all of it; otherwise it adds a margin and shows the middle.
        let inset = contentInset > 0 ? Int(px(contentInset, for: hwnd)) : 0
        let margin = inset > 0 ? 0 : Int((3 * blurSigma).rounded(.up))
        let fullWidth = width + 2 * margin, fullHeight = height + 2 * margin
        let contentWidth = width - 2 * inset, contentHeight = height - 2 * inset
        guard contentWidth > 0, contentHeight > 0 else { return }
        guard let factory = D2DRenderer.shared.d2dFactory else { return }
        var target: D2DRenderTarget?
        guard d2d1_Factory_CreateDCRenderTarget(factory, &target) >= 0, let target else { return }
        defer { d2d1_DCRenderTarget_Release(target) }

        let screen = GetDC(hwnd)
        defer { ReleaseDC(hwnd, screen) }
        guard let memory = CreateCompatibleDC(screen) else { return }
        defer { DeleteDC(memory) }
        var info = BITMAPINFO()
        info.bmiHeader.biSize = DWORD(MemoryLayout<BITMAPINFOHEADER>.size)
        info.bmiHeader.biWidth = LONG(fullWidth)
        info.bmiHeader.biHeight = -LONG(fullHeight)  // top-down rows
        info.bmiHeader.biPlanes = 1
        info.bmiHeader.biBitCount = 32
        info.bmiHeader.biCompression = DWORD(BI_RGB)
        var bits: UnsafeMutableRawPointer?
        guard let dib = CreateDIBSection(memory, &info, UINT(DIB_RGB_COLORS), &bits, nil, 0),
              let bits else { return }
        defer { DeleteObject(dib) }
        let previous = SelectObject(memory, dib)
        defer { SelectObject(memory, previous) }

        guard d2d1_DCRenderTarget_BindDC(target, memory, Int32(fullWidth), Int32(fullHeight)) >= 0,
              let brush = D2DRenderer.shared.createBrush(target, r: 0, g: 0, b: 0) else { return }
        defer { D2DRenderer.shared.releaseBrush(brush) }
        d2d1_RenderTarget_BeginDraw(target)
        let bg = backgroundCache.color(for: hwnd)
        d2d1_RenderTarget_Clear(target, bg.r, bg.g, bg.b, 1.0)
        d2dWithTransform(target, .translation(Float(margin + inset), Float(margin + inset))) {
            drawContent(target, brush, Float(contentWidth), Float(contentHeight), current)
        }
        guard d2d1_RenderTarget_EndDraw(target) >= 0 else { return }

        GdiFlush()
        let count = fullWidth * fullHeight
        let pixels = bits.bindMemory(to: UInt32.self, capacity: count)
        win32GaussianBlur(UnsafeMutableBufferPointer(start: pixels, count: count),
                          width: fullWidth, height: fullHeight, sigma: blurSigma)
        BitBlt(screen, 0, 0, Int32(width), Int32(height), memory, Int32(margin), Int32(margin), DWORD(SRCCOPY))
    }

    /// Draws the content with its alpha into a bitmap `haloSpread` larger
    /// on every side, blurs it and pushes it to the lifted layer's halo,
    /// if something drawn changed.
    func refreshHalo() {
        var rect = RECT()
        GetClientRect(hwnd, &rect)
        let width = Int(rect.right - rect.left), height = Int(rect.bottom - rect.top)
        guard width > 0, height > 0 else { return }
        guard let lifted = GetParent(hwnd), let halo = win32LiftedLayer(lifted: lifted)?.halo else { return }
        if let drawn = haloDrawn, drawn.values == current, drawn.width == width, drawn.height == height,
           drawn.halo == halo.hwnd { return }
        haloDrawn = (current, width, height, halo.hwnd)
        let margin = Int(px(haloSpread, for: hwnd))
        let fullWidth = width + 2 * margin, fullHeight = height + 2 * margin
        guard let factory = D2DRenderer.shared.d2dFactory else { return }
        var target: D2DRenderTarget?
        guard d2d1_Factory_CreateDCRenderTarget(factory, &target) >= 0, let target else { return }
        defer { d2d1_DCRenderTarget_Release(target) }
        let screen = GetDC(nil)
        defer { ReleaseDC(nil, screen) }
        guard let memory = CreateCompatibleDC(screen) else { return }
        defer { DeleteDC(memory) }
        var info = BITMAPINFO()
        info.bmiHeader.biSize = DWORD(MemoryLayout<BITMAPINFOHEADER>.size)
        info.bmiHeader.biWidth = LONG(fullWidth)
        info.bmiHeader.biHeight = -LONG(fullHeight)  // top-down rows
        info.bmiHeader.biPlanes = 1
        info.bmiHeader.biBitCount = 32
        info.bmiHeader.biCompression = DWORD(BI_RGB)
        var bits: UnsafeMutableRawPointer?
        guard let dib = CreateDIBSection(memory, &info, UINT(DIB_RGB_COLORS), &bits, nil, 0),
              let bits else { return }
        defer { DeleteObject(dib) }
        let previous = SelectObject(memory, dib)
        defer { SelectObject(memory, previous) }
        guard d2d1_DCRenderTarget_BindDC(target, memory, Int32(fullWidth), Int32(fullHeight)) >= 0,
              let brush = D2DRenderer.shared.createBrush(target, r: 0, g: 0, b: 0) else { return }
        defer { D2DRenderer.shared.releaseBrush(brush) }
        d2d1_RenderTarget_BeginDraw(target)
        d2d1_RenderTarget_Clear(target, 0, 0, 0, 0)  // see-through
        d2dWithTransform(target, .translation(Float(margin), Float(margin))) {
            drawContent(target, brush, Float(width), Float(height), current)
        }
        guard d2d1_RenderTarget_EndDraw(target) >= 0 else { return }
        GdiFlush()
        let count = fullWidth * fullHeight
        let pixels = UnsafeMutableBufferPointer(start: bits.bindMemory(to: UInt32.self, capacity: count), count: count)
        // Premultiplied pixels blur correctly channel by channel.
        win32GaussianBlur(pixels, width: fullWidth, height: fullHeight, sigma: blurSigma)
        win32PushHalo(halo, pixels: Array(pixels), width: fullWidth, height: fullHeight)
    }

    /// Draws the content into `hdc` for WM_PRINTCLIENT, unblurred.
    func print(_ hdc: HDC) {
        var rect = RECT()
        GetClientRect(hwnd, &rect)
        let w = Float(rect.right), h = Float(rect.bottom)
        win32DrawIntoDC(hdc, width: Int(rect.right), height: Int(rect.bottom)) { rt, brush in
            let bg = backgroundCache.color(for: hwnd)
            d2d1_RenderTarget_Clear(rt, bg.r, bg.g, bg.b, 1.0)
            drawContent(rt, brush, w, h, current)
        }
    }

    func cleanup() {
        if let b = brush { D2DRenderer.shared.releaseBrush(b); brush = nil }
        if let rt = renderTarget { D2DRenderer.shared.releaseRenderTarget(rt); renderTarget = nil }
    }

    deinit { cleanup() }
}

/// Draws with Direct2D into `hdc` (a printing DC, as for WM_PRINTCLIENT)
/// through a DC render target bound at the DC's viewport origin, where
/// the printing parent placed this window.
func win32DrawIntoDC(_ hdc: HDC, width: Int, height: Int,
                     _ body: (D2DRenderTarget, D2DBrush) -> Void) {
    win32WithPrintTarget(hdc, width: width, height: height) { target, brush in
        d2d1_RenderTarget_BeginDraw(target)
        body(target, brush)
        _ = d2d1_RenderTarget_EndDraw(target)
        return true
    }
}

/// DC render targets standing in for an HWND target while a window prints.
nonisolated(unsafe) var win32PrintingTargets: Set<UnsafeRawPointer> = []

/// A window drawn with Direct2D through its own HWND render target.
protocol Win32D2DPrintable: AnyObject {
    var renderTarget: D2DRenderTarget? { get set }
    var brush: D2DBrush? { get set }
}

/// Answers WM_PRINTCLIENT for a window that draws through its own HWND
/// render target, which a printing DC can't read: swaps in a DC target
/// bound to `hdc` and runs the window's own `paint`, then puts its
/// target back. A snapshot of a native subtree needs this
/// (Win32NativeEffect.swift).
func win32PrintSwappingTarget(_ state: Win32D2DPrintable, hwnd: HWND, hdc: HDC, paint: () -> Void) {
    var rect = RECT()
    GetClientRect(hwnd, &rect)
    win32WithPrintTarget(hdc, width: Int(rect.right), height: Int(rect.bottom)) { target, brush in
        let saved = (state.renderTarget, state.brush)
        state.renderTarget = target
        state.brush = brush
        win32PrintingTargets.insert(UnsafeRawPointer(target))
        paint()
        win32PrintingTargets.remove(UnsafeRawPointer(target))
        // A failed draw may have released the target (cleanup): then it
        // is gone already.
        let stillOurs = state.renderTarget == target
        state.renderTarget = saved.0
        state.brush = saved.1
        return stillOurs
    }
}

/// Runs `body` with a DC render target and brush bound to `hdc` at its
/// viewport origin; `body` returns whether the target is still to be
/// released here.
private func win32WithPrintTarget(_ hdc: HDC, width: Int, height: Int,
                                  _ body: (D2DRenderTarget, D2DBrush) -> Bool) {
    guard width > 0, height > 0, let factory = D2DRenderer.shared.d2dFactory else { return }
    var target: D2DRenderTarget?
    guard d2d1_Factory_CreateDCRenderTarget(factory, &target) >= 0, let target else { return }
    var origin = POINT()
    GetViewportOrgEx(hdc, &origin)
    // BindDC takes device coordinates; draw at the origin, then put it back.
    SetViewportOrgEx(hdc, 0, 0, nil)
    defer { SetViewportOrgEx(hdc, origin.x, origin.y, nil) }
    var rect = RECT(left: origin.x, top: origin.y, right: origin.x + Int32(width), bottom: origin.y + Int32(height))
    guard d2d1_DCRenderTarget_BindDCRect(target, hdc, &rect) >= 0,
          let brush = D2DRenderer.shared.createBrush(target, r: 0, g: 0, b: 0) else {
        d2d1_DCRenderTarget_Release(target)
        return
    }
    if body(target, brush) {
        D2DRenderer.shared.releaseBrush(brush)
        d2d1_DCRenderTarget_Release(target)
    }
}

/// Create a D2D surface HWND for rendering a view with opacity, scale,
/// rotation and blur. If an animation is active (`.animation`,
/// `withAnimation`) and `from` (the values of the last pass) differs, the
/// surface animates from it to the target over the animation's duration.
///
/// With `centerScaled`, the content keeps its natural size in the middle
/// of the surface and is scaled and rotated about the center: the surface
/// is then a lifted layer larger than the slot.
func createD2DSurface<V: View>(
    view: V, opacity: Float = 1.0, scale: Float = 1.0, angle: Float = 0, blurRadius: Double = 0,
    contentInset: Double = 0, haloSpread: Double = 0, slotSize: (width: Float, height: Float)? = nil,
    centerScaled: Bool = false, from: D2DEffectValues? = nil, context: RenderContext
) -> HWND? {
    // Prefer scoped animation from .animation() wrapper (survives the
    // full subtree), then fall back to deferred withAnimation() token
    // (single-consumer, cleared on first use).
    let animation = getCurrentAnimation() ?? consumePendingAnimation()
    registerD2DSurfaceClassIfNeeded(hInstance: context.hInstance)

    let dpiScale = Float(dpiScaleFactor(for: context.parent))
    let measured = d2dMeasure(view, dpiScale: dpiScale)
    // A lifted surface starts at its slot's size; the layer then grows it.
    let w = max(Int32(slotSize?.width ?? measured.width * scale), 1)
    let h = max(Int32(slotSize?.height ?? measured.height * scale), 1)

    let container = CreateWindowExW(
        0, d2dSurfaceClassName, nil,
        DWORD(WS_CHILD | WS_VISIBLE),
        0, 0, w, h,
        context.parent, nil, context.hInstance, nil
    )

    guard let container = container else { return nil }

    let values = D2DEffectValues(opacity: opacity, scale: scale, angle: angle, blur: Float(blurRadius))
    let state = D2DSurfaceState(hwnd: container, values: values, animation: animation, from: from) { rt, brush, width, height, now in
        // Fresh state, but kept where the caller placed the drawing (the
        // margin of a halo's bitmap).
        withD2DState({ let placed = $0.transform; $0 = D2DDrawState(); $0.transform = placed
                       $0.opacity = now.opacity }) {
            if centerScaled {
                // The content at its natural size in the middle of the
                // surface (larger than the slot by the growth), scaled and
                // turned about the center by the (possibly animated) values.
                let x = (width - measured.width) / 2, y = (height - measured.height) / 2
                let cx = width / 2, cy = height / 2
                let transform = D2DMatrix.scale(now.scale, aboutX: cx, y: cy)
                    .then(.rotation(now.angle * .pi / 180, aboutX: cx, y: cy))
                d2dWithTransform(rt, transform) {
                    d2dDraw(view, target: rt, brush: brush, x: x, y: y,
                            width: measured.width, height: measured.height, dpiScale: dpiScale)
                }
            } else {
                d2dDraw(view, target: rt, brush: brush, x: 0, y: 0, width: width, height: height, dpiScale: dpiScale)
            }
        }
    }

    state.dpiScale = dpiScale
    state.contentInset = contentInset
    state.haloSpread = haloSpread
    let ptr = Unmanaged.passRetained(state).toOpaque()
    SetWindowSubclass(container, d2dSurfaceProc, 80, DWORD_PTR(UInt(bitPattern: ptr)))
    // The clock starts now, in the rebuild that made the change, as a
    // lifted `.offset`'s does: waiting for the first paint (after the
    // rebuild) started a fade or scale a few frames after the offset
    // beside it in the same withAnimation.
    state.startAnimation()

    return container
}

/// The drawing and animation state of a surface created by
/// `createD2DSurface`.
func win32D2DSurfaceState(_ hwnd: HWND) -> D2DSurfaceState? {
    var ref: DWORD_PTR = 0
    guard GetWindowSubclass(hwnd, d2dSurfaceProc, 80, &ref), ref != 0,
          let pointer = UnsafeMutableRawPointer(bitPattern: UInt(ref)) else { return nil }
    return Unmanaged<D2DSurfaceState>.fromOpaque(pointer).takeUnretainedValue()
}

// MARK: - Window class

let d2dSurfaceClassName: UnsafePointer<WCHAR> = {
    "SwiftUID2DSurface".withCString(encodedAs: UTF16.self) { ptr in
        let len = wcslen(ptr) + 1
        let buf = UnsafeMutablePointer<WCHAR>.allocate(capacity: len)
        buf.initialize(from: ptr, count: len)
        return UnsafePointer(buf)
    }
}()

private var d2dSurfaceClassRegistered = false

func registerD2DSurfaceClassIfNeeded(hInstance: HINSTANCE) {
    guard !d2dSurfaceClassRegistered else { return }
    d2dSurfaceClassRegistered = true

    var wc = WNDCLASSEXW()
    wc.cbSize = UINT(MemoryLayout<WNDCLASSEXW>.size)
    wc.style = UINT(CS_HREDRAW | CS_VREDRAW)
    wc.lpfnWndProc = DefWindowProcW
    wc.hInstance = hInstance
    wc.hbrBackground = nil
    wc.lpszClassName = d2dSurfaceClassName
    RegisterClassExW(&wc)
}

private let d2dSurfaceProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, uIdSubclass, dwRefData) in
    guard dwRefData != 0 else { return DefSubclassProc(hwnd, uMsg, wParam, lParam) }

    let state = Unmanaged<D2DSurfaceState>.fromOpaque(
        UnsafeMutableRawPointer(bitPattern: UInt(dwRefData))!
    ).takeUnretainedValue()

    switch uMsg {
    case UINT(WM_NCHITTEST):
        // The inset is a blur's spread: clicks there go to what's beneath.
        if state.contentInset > 0, let lifted = GetParent(hwnd),
           let layer = win32LiftedLayer(lifted: lifted), !win32PointIsOverSlot(layer, lParam: lParam) {
            return LRESULT(HTTRANSPARENT)
        }
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)
    case UINT(WM_SIZE):
        var rect = RECT()
        GetClientRect(hwnd, &rect)
        state.ensureTarget(width: UInt32(rect.right), height: UInt32(rect.bottom))
        state.resize(width: UInt32(rect.right), height: UInt32(rect.bottom))
        if state.haloSpread > 0 { state.refreshHalo() }
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)
    case UINT(WM_PRINTCLIENT):
        // A snapshot of a native subtree (Win32NativeEffect.swift).
        if let hdc = HDC(bitPattern: UInt(wParam)) { state.print(hdc) }
        return 0
    case UINT(WM_PAINT):
        // BeginPaint/EndPaint, not just ValidateRect: under a nearly
        // invisible layered window (a native effect around a stack, #665)
        // only they end the paint, or WM_PAINT comes again without end.
        var ps = PAINTSTRUCT()
        BeginPaint(hwnd, &ps)
        state.paint()
        EndPaint(hwnd, &ps)
        // Started at creation; this catches a surface whose clock didn't.
        if state.animationProgress < 1.0 && state.animationStartTime == 0 {
            state.startAnimation()
        }
        return 0
    case UINT(WM_TIMER):
        if UINT_PTR(wParam) == d2dAnimTimerID {
            state.tick()
            return 0
        }
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)
    case UINT(WM_ERASEBKGND):
        return 1
    case UINT(WM_NCDESTROY):
        KillTimer(hwnd, d2dAnimTimerID)
        Unmanaged<D2DSurfaceState>.fromOpaque(
            UnsafeMutableRawPointer(bitPattern: UInt(dwRefData))!
        ).release()
        RemoveWindowSubclass(hwnd, d2dSurfaceProc, uIdSubclass)
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)
    default:
        return DefSubclassProc(hwnd, uMsg, wParam, lParam)
    }
}

// MARK: - Easing functions

/// Apply an easing curve to a linear progress value (0→1).
func applyEasing(_ t: Float, curve: Animation.Curve) -> Float {
    switch curve {
    case .linear:
        return t
    case .easeIn:
        return t * t
    case .easeOut:
        return 1 - (1 - t) * (1 - t)
    case .easeInOut:
        return t < 0.5 ? 2 * t * t : 1 - (-2 * t + 2) * (-2 * t + 2) / 2
    case .spring:
        // Approximation: overshoot then settle
        let d: Float = 0.8
        return 1 - expf(-6 * t) * cosf(4 * .pi * t) * d + (1 - d) * (1 - expf(-6 * t))
    }
}

// MARK: - Blur

/// Blurs 32-bit pixels in place with three box blurs, which approximate a
/// Gaussian of `sigma` pixels. Each channel is blurred; edges repeat the
/// border pixel.
func win32GaussianBlur(_ pixels: UnsafeMutableBufferPointer<UInt32>, width: Int, height: Int, sigma: Float) {
    guard sigma > 0, width > 0, height > 0, pixels.count >= width * height else { return }
    // Box widths for 3 passes (Kovesi): mixes two odd widths.
    let n: Float = 3
    let ideal = (12 * sigma * sigma / n + 1).squareRoot()
    var lower = Int(ideal.rounded(.down))
    if lower % 2 == 0 { lower -= 1 }
    let upper = lower + 2
    let m = ((12 * sigma * sigma - n * Float(lower * lower) - 4 * n * Float(lower) - 3 * n)
             / (-4 * Float(lower) - 4)).rounded()
    let radii = (0..<3).map { ($0 < Int(m) ? lower : upper) / 2 }

    var scratch = [UInt32](repeating: 0, count: width * height)
    scratch.withUnsafeMutableBufferPointer { tmp in
        for r in radii where r > 0 {
            win32BoxBlurPass(from: pixels, to: tmp, count: width, lines: height, step: 1, stride: width, radius: r)
            win32BoxBlurPass(from: tmp, to: pixels, count: height, lines: width, step: width, stride: 1, radius: r)
        }
    }
}

/// One box-blur pass along lines of `count` pixels `step` apart; lines
/// start `stride` apart.
private func win32BoxBlurPass(from source: UnsafeMutableBufferPointer<UInt32>,
                              to destination: UnsafeMutableBufferPointer<UInt32>,
                              count: Int, lines: Int, step: Int, stride: Int, radius: Int) {
    let window = 2 * radius + 1
    for line in 0..<lines {
        let base = line * stride
        func pixel(_ i: Int) -> UInt32 { source[base + min(max(i, 0), count - 1) * step] }
        var sums = (0, 0, 0, 0)
        for i in -radius...radius {
            let p = pixel(i)
            sums.0 += Int(p & 0xFF); sums.1 += Int((p >> 8) & 0xFF)
            sums.2 += Int((p >> 16) & 0xFF); sums.3 += Int(p >> 24)
        }
        for i in 0..<count {
            let b = UInt32(sums.0 / window), g = UInt32(sums.1 / window)
            let r = UInt32(sums.2 / window), a = UInt32(sums.3 / window)
            destination[base + i * step] = b | (g << 8) | (r << 16) | (a << 24)
            let added = pixel(i + radius + 1), removed = pixel(i - radius)
            sums.0 += Int(added & 0xFF) - Int(removed & 0xFF)
            sums.1 += Int((added >> 8) & 0xFF) - Int((removed >> 8) & 0xFF)
            sums.2 += Int((added >> 16) & 0xFF) - Int((removed >> 16) & 0xFF)
            sums.3 += Int(added >> 24) - Int(removed >> 24)
        }
    }
}


