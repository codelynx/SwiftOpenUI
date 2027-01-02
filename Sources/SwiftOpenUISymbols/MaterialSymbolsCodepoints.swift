import Foundation

/// Material Symbols name → Unicode codepoint lookup.
///
/// Google publishes each Material Symbols glyph at a Unicode Private Use
/// Area codepoint (the `U+E000…U+F8FF` range Unicode reserves for
/// application-defined glyphs). Backends that can't apply OpenType
/// ligature substitution — notably GDI on Win32 — use this table to
/// draw the glyph directly by its PUA codepoint instead of relying on
/// ligatures.
///
/// Backends that do apply ligatures (GTK4 / Pango, Web / CSS) don't
/// need this table; they draw the literal name as text and let the
/// font's ligature feature substitute the glyph during shaping.
///
/// Coverage is demand-driven: V1 targets every Material name referenced
/// by `SFSymbolCompatibility.map` plus the parity sample. New entries
/// are cheap — one line each, drawn from the upstream
/// `MaterialSymbolsRounded-Regular.codepoints` metadata file shipped
/// alongside the font.
public enum MaterialSymbolsCodepoints {
    /// Look up the Unicode PUA codepoint for a Material Symbols name.
    /// Returns `nil` if the name isn't in the table.
    public static func codepoint(for name: String) -> UInt32? {
        table[name]
    }

    /// Fallback codepoint used when a requested name isn't in the table.
    /// Matches `SFSymbolCompatibility.missingSymbolPlaceholderName`
    /// (`help_outline`) so both unknown SF names and unknown Material
    /// names render the same "icon missing" glyph.
    public static let missingGlyphCodepoint: UInt32 = 0xE8FD  // help_outline

    /// The name → codepoint table. Keep alphabetized within each
    /// thematic section to minimize merge conflicts when extending.
    public static let table: [String: UInt32] = [
        // Navigation / chevrons
        "chevron_left":        0xE5CB,
        "chevron_right":       0xE5CC,
        "expand_less":         0xE5CE,
        "expand_more":         0xE5CF,

        // Arrows and motion
        "arrow_back":          0xE5C4,
        "arrow_circle_right":  0xEAAA,
        "arrow_downward":      0xE5DB,
        "arrow_forward":       0xE5C8,
        "arrow_upward":        0xE5D8,
        "refresh":             0xE5D5,
        "swap_horiz":          0xE8D4,
        "swap_vert":           0xE8D5,
        "sync":                0xE627,
        "undo":                0xE166,

        // File / folder
        "content_copy":        0xE14D,
        "create_new_folder":   0xE2CC,
        "delete":              0xE872,
        "description":         0xE873,
        "find_in_page":        0xE880,
        "folder":              0xE2C7,
        "folder_open":         0xE2C8,

        // Search / find
        "search":              0xE8B6,

        // Status / feedback
        "cancel":              0xE5C9,
        "check":               0xE5CA,
        "check_circle":        0xE86C,
        "close":               0xE5CD,
        "help_outline":        0xE8FD,
        "info":                0xE88E,
        "verified":            0xEF76,
        "warning":             0xE002,
        // Devices / media
        "fiber_manual_record": 0xE061,
        "history":             0xE889,
        "no_sim":              0xE0CC,
        "photo_camera":        0xE412,
        "smartphone":          0xE32C,

        // Common actions
        "add":                 0xE145,
        "add_circle":          0xE147,
        "download":            0xF090,
        "edit":                0xE3C9,
        "radio_button_unchecked": 0xE836,
        "remove":              0xE15B,
        "remove_circle":       0xE15C,
        "settings":            0xE8B8,
        "share":               0xE80D,

        // People / accounts
        "account_circle":      0xE853,
        "group":               0xE7EF,
        "person":              0xE7FD,

        // UI primitives
        "apartment":           0xEA40,
        "bookmark":            0xE866,
        "calendar_today":      0xE935,
        "library_books":       0xE02F,
        "favorite":            0xE87D,
        "favorite_border":     0xE87E,
        "home":                0xE88A,
        "label":               0xE892,
        "link":                0xE157,
        "lock":                0xE897,
        "lock_open":           0xE898,
        "more_horiz":          0xE5D3,
        "notifications":       0xE7F4,
        "schedule":            0xE8B5,
        "star":                0xE838,
        "star_border":         0xE83A,
        "visibility":          0xE8F4,
        "visibility_off":      0xE8F5,
        // Media, learning, charts (iVocabulary)
        "auto_fix_high":       0xE663,
        "back_hand":           0xE764,
        "bar_chart":           0xE26B,
        "book":                0xE86E,
        "broken_image":        0xE3AD,
        "cloud_download":      0xE2C0,
        "document_scanner":    0xE5FA,
        "filter_none":         0xE3E0,
        "fitness_center":      0xEB43,
        "folder_zip":          0xEB2C,
        "format_list_bulleted": 0xE241,
        "grid_view":           0xE9B0,
        "image":               0xE3F4,
        "keyboard":            0xE312,
        "library_add":         0xE03C,
        "mail":                0xE159,
        "menu_book":           0xEA19,
        "mic":                 0xE31D,
        "pause":               0xE034,
        "pie_chart":           0xF0DA,
        "play_arrow":          0xE037,
        "play_disabled":       0xEF6A,
        "playlist_add":        0xE03B,
        "sentiment_satisfied": 0xE813,
        "smart_display":       0xF06A,
        "stop":                0xE047,
        "stop_circle":         0xEF71,
        "thumb_down":          0xF578,
        "thumb_up":            0xF577,
        "toggle_on":           0xE9F6,
        "volume_off":          0xE04F,
        "volume_up":           0xE050,

        "bolt":                0xEA0B,
        "water_drop":          0xE798,
        "earbud_left":         0xF326,
        "earbud_right":        0xF325,
        "earbuds":             0xF003,
        "earbud_case":         0xF327,
        "hardware":            0xEA59,
        "touch_app":           0xE913,
        "call":                0xF0D4,
        "tune":                0xE429,
        "instant_mix":         0xE026,
        "graphic_eq":          0xE1B8,
        "construction":        0xEA3C,
    ]
}
