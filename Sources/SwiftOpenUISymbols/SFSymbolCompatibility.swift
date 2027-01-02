import Foundation

/// Curated SF Symbols → Material Symbols name translation table.
///
/// Non-macOS backends use this to resolve `Image(systemName:)` calls
/// against the bundled Material Symbols Rounded font: the renderer looks
/// the SF name up in `map`, and — if found — renders the corresponding
/// Material glyph through the same path as `Image(material:)`.
///
/// Unmapped SF names fall through to a visible "missing icon" placeholder
/// (`missingSymbolPlaceholderName`) rather than silent failure, so app
/// developers notice and can either pass a name that's already mapped or
/// file/propose an addition to this table.
///
/// ## Policy notes (see docs/architecture/icon-symbols.md M-Symbols-3)
///
/// - **`.fill` variants draw filled** (M-Symbols-3b). A `.fill` name maps
///   to the same Material glyph as its outlined counterpart, and the
///   backend draws it in the filled companion font
///   (`MaterialSymbolsResources.roundedFilledFamilyName`) when `isFilled`
///   says so. Until then both drew outlined.
/// - **Swift source file, not JSON**, deliberately — compile-time dedup
///   checks, trivial grep/edit workflow, no runtime parse cost.
/// - **Coverage is demand-driven, not comprehensive.** V1 targets
///   Synca's observed usage plus the common SwiftUI-tutorial icon set
///   (~50 entries). Expansion happens one entry at a time as apps
///   request them; mapping each entry is a small product decision.
public enum SFSymbolCompatibility {
    /// Material Symbols glyph rendered when `Image(systemName:)` is given
    /// a name that has no entry in `map`. Chosen to read as "icon
    /// missing" rather than stray text content. `help_outline` is a
    /// boxed-circle question-mark frame in Material Rounded.
    public static let missingSymbolPlaceholderName: String = "help_outline"

    /// Look up the Material Symbols name corresponding to an SF Symbols
    /// name, or nil if the SF name isn't currently mapped.
    public static func materialName(for sfName: String) -> String? {
        map[sfName]
    }

    /// Whether an SF name is a filled variant (`heart.fill`,
    /// `person.crop.circle.fill`, `circle.fill.badge.plus`): one of its
    /// dot-separated parts is `fill`. Such a name draws in the filled
    /// companion font.
    public static func isFilled(_ sfName: String) -> Bool {
        sfName.split(separator: ".").contains("fill")
    }

    /// The curated SF→Material map. Keep alphabetized within each
    /// thematic section to make merge conflicts easy to resolve.
    public static let map: [String: String] = [
        // MARK: Navigation / chevrons
        "chevron.backward":       "chevron_left",
        "chevron.down":           "expand_more",
        "chevron.forward":        "chevron_right",
        "chevron.left":           "chevron_left",
        "chevron.right":          "chevron_right",
        "chevron.up":             "expand_less",

        // MARK: Status / shapes
        "circle":                 "radio_button_unchecked",
        "circle.dotted":          "radio_button_unchecked",

        // MARK: Arrows and motion
        "arrow.backward":         "arrow_back",
        "arrow.clockwise":        "refresh",
        "arrow.clockwise.circle": "refresh",
        "arrow.counterclockwise": "undo",
        "arrow.down":             "arrow_downward",
        "arrow.forward":          "arrow_forward",
        "arrow.forward.circle":   "arrow_circle_right",
        "arrow.forward.circle.fill": "arrow_circle_right",
        "arrow.left":             "arrow_back",
        "arrow.left.arrow.right": "swap_horiz",
        "arrow.right":            "arrow_forward",
        "arrow.triangle.2.circlepath": "sync",
        "arrow.up":               "arrow_upward",
        "arrow.up.arrow.down":    "swap_vert",
        "clock.arrow.circlepath": "history",

        // MARK: File / folder
        "doc":                    "description",
        "doc.fill":               "description",
        "doc.on.doc":             "content_copy",
        "doc.text":               "description",
        "doc.text.magnifyingglass": "find_in_page",
        "doc.zipper":             "folder_zip",
        "folder":                 "folder",
        "folder.badge.plus":      "create_new_folder",
        "folder.fill":            "folder",
        "plus.square.on.square":  "library_add",
        "rectangle.on.rectangle": "filter_none",
        "trash":                  "delete",
        "trash.fill":             "delete",

        // MARK: Search / find
        "magnifyingglass":        "search",
        "magnifyingglass.circle": "search",

        // MARK: Status / feedback
        "checkmark":              "check",
        "checkmark.circle":       "check_circle",
        "checkmark.circle.fill":  "check_circle",
        "checkmark.seal.fill":    "verified",
        "exclamationmark.triangle": "warning",
        "exclamationmark.triangle.fill": "warning",
        "info.circle":            "info",
        "info.circle.fill":       "info",
        "questionmark":           "help_outline",
        "questionmark.circle":    "help_outline",
        "xmark":                  "close",
        "xmark.circle":           "cancel",
        "xmark.circle.fill":      "cancel",

        // MARK: Common actions
        "gear":                   "settings",
        "gearshape":              "settings",
        "gearshape.fill":         "settings",
        "minus":                  "remove",
        "minus.circle":           "remove_circle",
        "pencil":                 "edit",
        "pencil.circle":          "edit",       // no circled pencil in the font
        "pencil.circle.fill":     "edit",
        "plus":                   "add",
        "plus.circle":            "add_circle",
        "plus.circle.fill":       "add_circle",
        "square.and.arrow.down":  "download",
        "square.and.arrow.up":    "share",
        "square.and.pencil":      "edit",
        "text.badge.plus":        "playlist_add",
        "wand.and.sparkles":      "auto_fix_high",

        // MARK: People / accounts
        "person":                 "person",
        "person.2":               "group",
        "person.crop.circle":     "account_circle",
        "person.fill":            "person",

        // MARK: UI primitives
        "bell":                   "notifications",
        "bell.fill":              "notifications",
        "bookmark":               "bookmark",
        "bookmark.fill":          "bookmark",
        "books.vertical":         "library_books",
        "books.vertical.fill":    "library_books",
        "building.2":             "apartment",
        "building.2.fill":        "apartment",
        "calendar":               "calendar_today",
        "clock":                  "schedule",
        "ellipsis":               "more_horiz",
        "ellipsis.circle":        "more_horiz",
        "envelope":               "mail",
        "eye":                    "visibility",
        "eye.slash":              "visibility_off",
        "face.smiling":           "sentiment_satisfied",
        "hand.raised":            "back_hand",
        "hand.thumbsdown":        "thumb_down",
        "hand.thumbsup":          "thumb_up",
        "heart":                  "favorite_border",
        "heart.fill":             "favorite",
        "house":                  "home",
        "house.fill":             "home",
        "icloud.and.arrow.down":  "cloud_download",
        "keyboard":               "keyboard",
        "lightswitch.on.square":  "toggle_on",
        "link":                   "link",
        "list.bullet":            "format_list_bulleted",
        "lock":                   "lock",
        "lock.fill":              "lock",
        "lock.open":              "lock_open",
        "square.grid.2x2":        "grid_view",
        "star":                   "star_border",
        "star.fill":              "star",
        "tag":                    "label",
        "tag.fill":               "label",

        // MARK: Devices / media
        "camera":                 "photo_camera",
        "camera.viewfinder":      "document_scanner",
        "iphone.gen3":            "smartphone",
        "iphone.slash":           "no_sim",
        "mic.circle.fill":        "mic",
        "pause.fill":             "pause",
        "photo":                  "image",
        "photo.badge.exclamationmark": "broken_image",
        "play":                   "play_arrow",
        "play.fill":              "play_arrow",
        "play.rectangle":         "smart_display",
        "play.slash":             "play_disabled",
        "record.circle":          "fiber_manual_record",
        "speaker.slash":          "volume_off",
        "speaker.wave.2":         "volume_up",
        "speaker.wave.2.fill":    "volume_up",
        "square.on.square":       "history",
        "stop.circle.fill":       "stop_circle",
        "stop.fill":              "stop",

        // MARK: Learning / charts
        "book.closed":            "book",
        "book.closed.fill":       "book",
        "chart.bar.xaxis":        "bar_chart",
        "chart.pie":              "pie_chart",
        "figure.strengthtraining.functional": "fitness_center",
        "text.book.closed":       "menu_book",

        "bolt":                   "bolt",
        "bolt.fill":              "bolt",
        "drop":                   "water_drop",
        "drop.fill":              "water_drop",
        "earbud.left":            "earbud_left",
        "earbud.right":           "earbud_right",
        "earbuds":                "earbuds",
        "earbuds.case":           "earbud_case",
        "earbuds.case.fill":      "earbud_case",
        "hammer":                 "hardware",
        "hammer.fill":            "hardware",
        "hand.tap":               "touch_app",
        "hand.tap.fill":          "touch_app",
        "phone":                  "call",
        "phone.fill":             "call",
        "slider.horizontal.3":    "tune",
        "slider.vertical.3":      "instant_mix",
        "waveform":               "graphic_eq",
        "wrench.and.screwdriver": "construction",
        "wrench.and.screwdriver.fill": "construction",
    ]
}
