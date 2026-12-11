#!/usr/bin/env zsh
# Build Wasm examples and create per-example HTML pages for Vite.
#
# Usage:
#   ./web/build-wasm.sh                 every example (or: cd web && npm run build:wasm)
#   ./web/build-wasm.sh HelloWorld ...  only these (web/run.sh uses this)
#
# An example that fails to build gets no page; the others still build, and
# the script lists the failures and exits non-zero.

set -e
set -o pipefail
cd "$(dirname "$0")/.."

# The Wasm toolchain: open-source Swift via swiftly (Xcode's Swift has no Wasm
# backend), with the matching swift.org Wasm SDK (docs/guides/web-setup.md).
# Selected with swiftly's +<version>, so neither the repo's .swift-version
# (the native toolchain) nor the global selection applies, and neither changes.
WASM_SWIFT_VERSION=6.3.3
WASM_SDK="swift-${WASM_SWIFT_VERSION}-RELEASE_wasm"
[ -d "$HOME/.swiftly/bin" ] && export PATH="$HOME/.swiftly/bin:$PATH"
if ! command -v swiftly > /dev/null; then
    echo "error: swiftly not found. Run ./configure (docs/guides/web-setup.md)." >&2
    exit 1
fi

# Every example product in Package.swift, in its order (Win32ReviewSmoke is
# a Win32-only smoke test, not an example).
PRODUCTS=(
    # Showcase
    GradientDemo HelloWorld Stopwatch Calculator ColorMixer SimplePaint
    LayoutStress
    # Parity
    ParityViewsBasic ParityViewsLayout ParityModifiers
    ParityCosmeticModifiers ParityAccessibility ParityMenu
    ParityStateData ParityNavigation ParityGestures
    ParityEnvironment ParityAnimation ParityViewsContainers
    ParityFocus ParityAppStructure ParityKeyboardShortcut
    ParityCommands ParityDropDestination ParityMaterialSymbols
)
(( $# )) && PRODUCTS=("$@")
WEB_EXAMPLES="web/examples"
mkdir -p "$WEB_EXAMPLES"

# File-backed images are loaded by URL relative to the page, so serve the
# package Resources/ beside the example pages, as web/run.sh does.
if [[ -d Resources ]]; then
    rm -rf "$WEB_EXAMPLES/Resources"
    cp -R Resources "$WEB_EXAMPLES/Resources"
fi

# The bundled Material Symbols fonts, outlined and filled (and their
# license), loaded by the Web backend from fonts/ beside the pages when a
# symbol is first drawn.
SYMBOLS="Sources/SwiftOpenUISymbols/Resources"
mkdir -p "$WEB_EXAMPLES/fonts"
cp "$SYMBOLS/MaterialSymbolsRounded-Regular.ttf" "$SYMBOLS/MaterialSymbolsRounded-Regular-Filled.ttf" \
   "$SYMBOLS/LICENSES/Material-Symbols-Apache-2.0.txt" "$WEB_EXAMPLES/fonts/"

FAILED=()
SDK_HINT=""
LOG=$(mktemp -t swiftopenui-build-wasm)
for product in $PRODUCTS; do
    echo "Building $product for Wasm..."
    PKG_OUT=".build/plugins/PackageToJS/outputs/Package"
    DEST="$WEB_EXAMPLES/$product"
    if swiftly run swift package --swift-sdk "$WASM_SDK" js --product "$product" "+$WASM_SWIFT_VERSION" > "$LOG" 2>&1; then
        tail -1 "$LOG"
    else
        # Show the whole build log, and leave no page (not even a stale one).
        cat "$LOG" >&2
        echo "  FAILED: $product" >&2
        FAILED+=("$product")
        grep -q -- "-target-arch-variant" "$LOG" && SDK_HINT=1
        rm -rf "$DEST" "$WEB_EXAMPLES/${product}.html"
        continue
    fi

    # Copy the PackageToJS output to web/examples/<product>/
    rm -rf "$DEST"
    cp -r "$PKG_OUT" "$DEST"

    # Create an HTML page for this example
    cat > "$WEB_EXAMPLES/${product}.html" << HTMLEOF
<!DOCTYPE html>
<html>
<head>
    <meta charset="utf-8">
    <meta name="viewport" content="width=device-width, initial-scale=1">
    <title>SwiftOpenUI — $product</title>
    <style>
        * { margin: 0; padding: 0; box-sizing: border-box; }
        body { font-family: -apple-system, BlinkMacSystemFont, 'Segoe UI', Roboto, sans-serif; }
    </style>
    <script type="importmap">
    {
        "imports": {
            "@aspect-build/browser_wasi_shim": "https://esm.sh/@aspect-build/browser_wasi_shim@0.3.0",
            "@bjorn3/browser_wasi_shim": "https://esm.sh/@bjorn3/browser_wasi_shim@0.3.0"
        }
    }
    </script>
</head>
<body>
    <script type="module">
        import { init } from './$product/index.js';
        try {
            await init();
        } catch (e) {
            document.body.textContent = 'Error: ' + e.message;
            console.error(e);
        }
    </script>
</body>
</html>
HTMLEOF

    echo "  Done: $WEB_EXAMPLES/${product}.html"
done

rm -f "$LOG"

echo ""
if (( ${#FAILED} )); then
    echo "error: ${#FAILED} of ${#PRODUCTS} examples failed to build: ${FAILED[*]}" >&2
    if [[ -n "$SDK_HINT" ]]; then
        echo "hint: Swift $WASM_SWIFT_VERSION can't use Xcode 27's SDK. Point DEVELOPER_DIR at an Xcode 26.x," >&2
        echo "      e.g. DEVELOPER_DIR=/Applications/Xcode-26.x.app/Contents/Developer (docs/guides/web-setup.md)" >&2
    fi
    exit 1
fi
echo "Built ${#PRODUCTS} example(s). Serve them with: cd web && npx vite"
