import Foundation

/// Locates the bundled Material Symbols font inside this target's resource
/// bundle. Backends call this to obtain a URL they can hand to their
/// platform-specific process-local font registration API
/// (e.g. `FcConfigAppFontAddFile` on Linux, `AddFontResourceExW` with
/// `FR_PRIVATE` on Win32).
///
/// On macOS SwiftOpenUI ships its own icon story via native SF Symbols,
/// so `SwiftOpenUISymbols` is intentionally not depended on from macOS
/// targets — the font is never present in macOS app bundles.
public enum MaterialSymbolsResources {
    /// File URL for the bundled Material Symbols Rounded Regular static
    /// font. Derived from the upstream variable font at axes
    /// `wght=400, FILL=0, GRAD=0, opsz=24`.
    ///
    /// See `Sources/SwiftOpenUISymbols/Resources/README.md` for upstream
    /// provenance (pinned commit, source URL, license).
    public static let roundedRegularFontURL: URL = {
        guard let url = Bundle.module.url(
            forResource: "MaterialSymbolsRounded-Regular",
            withExtension: "ttf"
        ) else {
            preconditionFailure(
                "MaterialSymbolsRounded-Regular.ttf not found in SwiftOpenUISymbols bundle"
            )
        }
        return url
    }()

    /// PostScript family name of the bundled font, used by Pango /
    /// DirectWrite / CoreText to look up the registered font once the
    /// backend has added it to its process-local font config.
    public static let roundedRegularFamilyName: String = "Material Symbols Rounded"

    /// File URL for the filled companion: the same variable font at
    /// `wght=400, FILL=1, GRAD=0, opsz=24`, under its own family name
    /// (`roundedFilledFamilyName`) so a backend can register both. Used
    /// for SF `.fill` names (`SFSymbolCompatibility.isFilled`).
    public static let roundedFilledFontURL: URL = {
        guard let url = Bundle.module.url(
            forResource: "MaterialSymbolsRounded-Regular-Filled",
            withExtension: "ttf"
        ) else {
            preconditionFailure(
                "MaterialSymbolsRounded-Regular-Filled.ttf not found in SwiftOpenUISymbols bundle"
            )
        }
        return url
    }()

    /// Family name of the filled companion font.
    public static let roundedFilledFamilyName: String = "Material Symbols Rounded Filled"

    /// The family to draw a glyph in: filled or outlined.
    public static func familyName(filled: Bool) -> String {
        filled ? roundedFilledFamilyName : roundedRegularFamilyName
    }
}
