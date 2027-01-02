import CGTK
import CGTKBridge
import SwiftOpenUI

// MARK: - Of two text settings the inner one wins (#644)
//
// A text modifier sets up widgets that exist already, so an outer one comes
// last. Each widget therefore keeps which settings a modifier has decided, and
// one further out leaves those alone. What CSS inheritance decides wrongly for
// fonts is decided by the font and weight around, in the environment.
//
// A widget that is built later gets the settings around it from there too
// (#686): `gtkApplyTextSettingsAround`.

/// The text settings of a widget that are decided.
struct GTKTextSettings: OptionSet {
    let rawValue: Int
    static let fontSize = Self(rawValue: 1 << 0)
    static let fontWeight = Self(rawValue: 1 << 1)
    static let lineLimit = Self(rawValue: 1 << 2)
    /// The one line of a button's title: a limit of 1 may still cut it.
    static let titleLine = Self(rawValue: 1 << 3)
    static let lineSpacing = Self(rawValue: 1 << 4)
    static let truncation = Self(rawValue: 1 << 5)
    static let alignment = Self(rawValue: 1 << 6)
    static let textCase = Self(rawValue: 1 << 7)
    static let underline = Self(rawValue: 1 << 8)
    static let strikethrough = Self(rawValue: 1 << 9)
    static let selection = Self(rawValue: 1 << 10)

    private static let key = "swiftopenui-text-settings"

    static func of(_ widget: UnsafeMutablePointer<GtkWidget>) -> Self {
        let object = UnsafeMutableRawPointer(widget).assumingMemoryBound(to: GObject.self)
        return Self(rawValue: Int(bitPattern: g_object_get_data(object, key)))
    }

    /// Decide these settings of `widget`. False if one of them, or of
    /// `others`, is decided already; then nothing changes.
    func decide(on widget: UnsafeMutablePointer<GtkWidget>, unless others: Self = []) -> Bool {
        let decided = Self.of(widget)
        guard decided.isDisjoint(with: union(others)) else { return false }
        let object = UnsafeMutableRawPointer(widget).assumingMemoryBound(to: GObject.self)
        g_object_set_data(object, Self.key, gpointer(bitPattern: decided.union(self).rawValue))
        return true
    }
}

/// A text modifier, for all labels in a widget that no such modifier further in
/// has decided.
enum GTKTextSetting: Equatable {
    case lineLimit(Int?)
    /// The title of a Button or NavigationLink keeps its one line: only a
    /// `.lineLimit` in the title gives it more (#638).
    case titleLine
    case truncation(TruncationMode)
    case lineSpacing(Double)
    case alignment(TextAlignment)
    case textCase(TextCaseType?)
    case underline(Bool)
    case strikethrough(Bool)
    case selectable(Bool)
    /// Symbols take their size from the font too (#422). Their markup fixes
    /// the size, which CSS can't override.
    case symbolSize(Double)

    func apply(to widget: UnsafeMutablePointer<GtkWidget>) {
        if case .symbolSize(let size) = self { return gtkSizeSymbols(in: widget, fontSize: size) }
        for label in findAllGtkLabels(in: widget) { apply(toLabel: label) }
        if case .alignment(let alignment) = self { gtkAlignFields(in: widget, alignment) }
    }

    private func apply(toLabel label: UnsafeMutablePointer<GtkWidget>) {
        let labelOp = OpaquePointer(label)
        switch self {
        case .symbolSize: break
        case .titleLine: _ = GTKTextSettings.titleLine.decide(on: label, unless: .lineLimit)
        case .lineLimit(let lineLimit):
            guard GTKTextSettings.lineLimit.decide(on: label, unless: lineLimit == 1 ? [] : .titleLine) else { return }
            gtkSetLineLimit(lineLimit, of: label)
        case .truncation(let mode):
            guard GTKTextSettings.truncation.decide(on: label) else { return }
            switch mode {
            case .head:   gtk_label_set_ellipsize(labelOp, PANGO_ELLIPSIZE_START)
            case .tail:   gtk_label_set_ellipsize(labelOp, PANGO_ELLIPSIZE_END)
            case .middle: gtk_label_set_ellipsize(labelOp, PANGO_ELLIPSIZE_MIDDLE)
            }
            // It says where the "…" goes, not that there is only one line.
            if gtk_label_get_wrap(labelOp) != 0, gtk_label_get_lines(labelOp) < 0 {
                gtk_label_set_lines(labelOp, gtkAnyNumberOfLines)
            }
        case .lineSpacing(let spacing):
            guard GTKTextSettings.lineSpacing.decide(on: label) else { return }
            applyCSSToWidget(label, properties: "line-height: calc(1em + \(String(format: "%.1f", spacing))px);")
        case .alignment(let alignment):
            guard GTKTextSettings.alignment.decide(on: label) else { return }
            let (justify, x): (GtkJustification, Float) = switch alignment {
            case .leading: (GTK_JUSTIFY_LEFT, 0)
            case .center: (GTK_JUSTIFY_CENTER, 0.5)
            case .trailing: (GTK_JUSTIFY_RIGHT, 1)
            }
            gtk_label_set_justify(labelOp, justify)
            gtk_swift_label_set_xalign(label, x)
        case .textCase(let textCase):
            // GTK4 CSS does not support text-transform. Transform label text directly.
            // Skip markup labels — transforming markup source would break entities
            // like &amp; → &AMP; and potentially corrupt tag syntax.
            guard gtk_swift_label_get_use_markup(label) == 0, GTKTextSettings.textCase.decide(on: label), let textCase else { return }
            let object = UnsafeMutableRawPointer(label).assumingMemoryBound(to: GObject.self)
            g_object_set_data(object, gtkTextCaseKey, gpointer(bitPattern: textCase == .uppercase ? 1 : 2))
            gtk_swift_label_set_text(label, gtkInCase(of: label, String(cString: gtk_label_get_text(labelOp))))
        // GTK4 CSS does not support text-decoration. Use Pango attributes.
        case .underline(let isActive):
            if GTKTextSettings.underline.decide(on: label) { gtk_swift_label_set_underline(label, isActive ? 1 : 0) }
        case .strikethrough(let isActive):
            if GTKTextSettings.strikethrough.decide(on: label) { gtk_swift_label_set_strikethrough(label, isActive ? 1 : 0) }
        case .selectable(let isSelectable):
            if GTKTextSettings.selection.decide(on: label) { gtk_swift_label_set_selectable(label, isSelectable ? 1 : 0) }
        }
    }
}

/// A text field's text follows `.multilineTextAlignment` too.
private func gtkAlignFields(in widget: UnsafeMutablePointer<GtkWidget>, _ alignment: TextAlignment) {
    guard !gtkIsPopover(widget) else { return }
    if ["GtkEntry", "GtkPasswordEntry"].contains(String(cString: g_type_name(gtk_swift_get_widget_type(widget)))) {
        guard GTKTextSettings.alignment.decide(on: widget) else { return }
        let x: Float = switch alignment {
        case .leading: 0
        case .center: 0.5
        case .trailing: 1
        }
        return gtk_editable_set_alignment(OpaquePointer(widget), x)
    }
    var child = gtk_widget_get_first_child(widget)
    while let c = child {
        gtkAlignFields(in: c, alignment)
        child = gtk_widget_get_next_sibling(c)
    }
}

private let gtkTextCaseKey = "swiftopenui-text-case"

/// `text` in the case that `.textCase(_:)` gives `label`.
func gtkInCase(of label: UnsafeMutablePointer<GtkWidget>, _ text: String) -> String {
    let object = UnsafeMutableRawPointer(label).assumingMemoryBound(to: GObject.self)
    return switch Int(bitPattern: g_object_get_data(object, gtkTextCaseKey)) {
    case 1: text.uppercased()
    case 2: text.lowercased()
    default: text
    }
}

private func gtkSetLineLimit(_ lineLimit: Int?, of label: UnsafeMutablePointer<GtkWidget>) {
    let labelOp = OpaquePointer(label)
    if let limit = lineLimit {
        if limit == 1 {
            gtk_label_set_wrap(labelOp, 0)
            gtk_label_set_lines(labelOp, 1)
            // Default tail truncation for single-line, but don't
            // overwrite an explicit truncation mode already set.
            if gtk_label_get_ellipsize(labelOp) == PANGO_ELLIPSIZE_NONE {
                gtk_label_set_ellipsize(labelOp, PANGO_ELLIPSIZE_END)
            }
            // Leave hexpand/halign alone. SwiftUI semantics for
            // Text(...).lineLimit(1) is "draw at natural size;
            // ellipsize only if the parent allocates less than
            // natural." The label must not grab horizontal space
            // — a trailing `Text(value).lineLimit(1)` inside a
            // Spacer-packed HStack (e.g. a settings row) must
            // stay at natural width and let the Spacer fill the
            // gap so the value ends up right-aligned.
            //
            // `max-width-chars = -1` keeps the natural request
            // at the full text width so short text displays in
            // full; ellipsize kicks in only when the allocation
            // is smaller than natural.
            gtk_label_set_width_chars(labelOp, -1)
            gtk_label_set_max_width_chars(labelOp, -1)
        } else {
            gtk_label_set_wrap(labelOp, 1)
            gtk_label_set_wrap_mode(labelOp, PANGO_WRAP_WORD_CHAR)
            gtk_label_set_lines(labelOp, gint(limit))
            // Default tail truncation for multi-line overflow, but
            // don't overwrite an explicit truncation mode already set.
            if gtk_label_get_ellipsize(labelOp) == PANGO_ELLIPSIZE_NONE {
                gtk_label_set_ellipsize(labelOp, PANGO_ELLIPSIZE_END)
            }
        }
    } else {
        // nil = unlimited wrapping — reset any prior line/ellipsis constraints
        gtk_label_set_wrap(labelOp, 1)
        gtk_label_set_wrap_mode(labelOp, PANGO_WRAP_WORD_CHAR)
        gtk_label_set_lines(labelOp, -1)
        gtk_label_set_ellipsize(labelOp, PANGO_ELLIPSIZE_NONE)
    }
}

/// The font, weight and other text settings around a view.
struct GTKFontAround: Equatable {
    var font: Font?
    /// Of `.bold()` or `.fontWeight(_:)`. It is used for any font, as in
    /// `.font(.headline).fontWeight(.light)`.
    var weight: Int?
    var isItalic = false
    /// The outermost first.
    var settings: [GTKTextSetting] = []
}

private struct GTKFontAroundKey: EnvironmentKey {
    static let defaultValue = GTKFontAround()
}

extension EnvironmentValues {
    var gtkFontAround: GTKFontAround {
        get { self[GTKFontAroundKey.self] }
        set { self[GTKFontAroundKey.self] = newValue }
    }
}

/// Run `body` with `change` made to the font and text settings around it.
private func gtkWithFontAround<R>(_ change: (inout GTKFontAround) -> Void, _ body: () -> R) -> R {
    let previous = getCurrentEnvironment()
    var environment = previous
    change(&environment.gtkFontAround)
    setCurrentEnvironment(environment)
    defer { setCurrentEnvironment(previous) }
    return body()
}

func gtkWithTextSetting<R>(_ setting: GTKTextSetting, _ body: () -> R) -> R {
    gtkWithFontAround({ $0.settings.append(setting) }, body)
}

/// Render `content` with a text setting.
func gtkRender(_ content: some View, _ setting: GTKTextSetting) -> OpaquePointer {
    let widget = gtkWithTextSetting(setting) { gtkRenderView(content) }
    setting.apply(to: widgetFromOpaque(widget))
    return widget
}

/// Give what was just built in `widget` the text settings around it, if it is
/// built later than the modifiers: a view that rebuilds itself, a lazy row,
/// a page. To be called in the environment it is built in.
func gtkApplyTextSettingsAround(to widget: UnsafeMutablePointer<GtkWidget>) {
    for setting in getCurrentEnvironment().gtkFontAround.settings.reversed() { setting.apply(to: widget) }
}

/// The color and font in `environment` as CSS, for the content of a sheet, cover
/// or popover: it doesn't inherit them from the view that opens it (#694).
func gtkInheritedCSS(in environment: EnvironmentValues) -> String {
    let around = environment.gtkFontAround
    let font = around.font.map { gtkFontCSS($0) }
    return [font?.size,
            around.weight.map { "font-weight: \($0);" } ?? font?.weight,
            around.isItalic ? "font-style: italic;" : nil,
            environment.gtkForegroundColor.map { "color: \($0.hex);" }].compactMap { $0 }.joined(separator: " ")
}

/// Render `content` in italics.
func gtkRenderItalic(_ content: some View) -> UnsafeMutablePointer<GtkWidget> {
    let widget = gtkWithFontAround { $0.isItalic = true } _: { widgetFromOpaque(gtkRenderView(content)) }
    applyCSSToWidget(widget, properties: "font-style: italic;")
    return widget
}

/// Render `content` in `font`.
func gtkRender(_ content: some View, in font: Font) -> UnsafeMutablePointer<GtkWidget> {
    let around = getCurrentEnvironment().gtkFontAround
    let symbols = GTKTextSetting.symbolSize(gtkFontPixelSize(font))
    let widget = gtkWithFontAround {
        $0.font = font
        $0.settings.append(symbols)
    } _: { widgetFromOpaque(gtkRenderView(content)) }
    symbols.apply(to: widget)
    let css = gtkFontCSS(font, in: around)
    if let size = css.size, GTKTextSettings.fontSize.decide(on: widget) { applyCSSToWidget(widget, properties: size) }
    if let weight = css.weight, GTKTextSettings.fontWeight.decide(on: widget) { applyCSSToWidget(widget, properties: weight) }
    return widget
}

/// Render `content` in `weight`, as in CSS.
func gtkRender(_ content: some View, weight: Int) -> UnsafeMutablePointer<GtkWidget> {
    let widget = gtkWithFontAround { $0.weight = weight } _: { widgetFromOpaque(gtkRenderView(content)) }
    if GTKTextSettings.fontWeight.decide(on: widget) { applyCSSToWidget(widget, properties: "font-weight: \(weight);") }
    return widget
}

/// CSS for `.font(_:)`. A font changed in place takes a full rebuild
/// (`.fontStyle` isn't a narrow intent), so this is the only mapping.
///
/// A font has a weight of its own: bold for `.headline` (semibold in
/// SwiftUI), the one it is made with for `.system(size:weight:)` and
/// `.weight(_:)`, else regular. A `.bold()` or `.fontWeight(_:)`, in or
/// around the font, replaces it.
///
/// In another font it replaces what it would inherit from that: a headline
/// takes the size of a text without a font, and a regular font in a bold one
/// isn't bold. Else a regular font sets no weight, and a headline no size.
func gtkFontCSS(_ font: Font, in around: GTKFontAround = GTKFontAround()) -> (size: String?, weight: String?) {
    let size = font == .headline ? (around.font == nil ? nil : "1rem") : "\(Int(gtkFontPixelSize(font)))px"
    let regular = gtkCSSWeight(.regular)
    let weight = gtkOwnWeight(font), inherited = around.font.map(gtkOwnWeight) ?? regular
    return (size.map { "font-size: \($0);" },
            weight == regular && inherited == regular ? nil : "font-weight: \(around.weight ?? weight);")
}

/// The weight of `font` without a `.bold()` or `.fontWeight(_:)`, as in CSS.
private func gtkOwnWeight(_ font: Font) -> Int {
    switch font {
    case .headline: gtkCSSWeight(.bold)
    case .custom(_, let weight, _): gtkCSSWeight(weight)
    default: gtkCSSWeight(.regular)
    }
}

func gtkCSSWeight(_ weight: FontWeight) -> Int {
    switch weight {
    case .ultraLight: 100
    case .thin: 200
    case .light: 300
    case .regular: 400
    case .medium: 500
    case .semibold: 600
    case .bold: 700
    case .heavy: 800
    case .black: 900
    }
}
