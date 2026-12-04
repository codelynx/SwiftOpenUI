#!/usr/bin/env zsh
# Build all Wasm examples and create per-example HTML pages for Vite.
#
# Usage:
#   cd web && ./build-wasm.sh

set -e
cd "$(dirname "$0")/.."

# Prefer the swiftly-managed (open-source) toolchain over Xcode's, which has
# no Wasm backend, even when /usr/bin comes first on PATH.
[ -d "$HOME/.swiftly/bin" ] && export PATH="$HOME/.swiftly/bin:$PATH"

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
WEB_EXAMPLES="web/examples"
mkdir -p "$WEB_EXAMPLES"

# File-backed images are loaded by URL relative to the page, so serve the
# package Resources/ beside the example pages, as web/run.sh does.
if [[ -d Resources ]]; then
    rm -rf "$WEB_EXAMPLES/Resources"
    cp -R Resources "$WEB_EXAMPLES/Resources"
    # Image(resource: "name") has no app bundle on Wasm and loads "name"
    # relative to the page, so the top-level resource files go beside it too.
    find Resources -maxdepth 1 -type f ! -name '.*' -exec cp {} "$WEB_EXAMPLES/" \;
fi

# The bundled Material Symbols font (and its license), loaded by the Web
# backend from fonts/ beside the pages when a symbol is first drawn.
SYMBOLS="Sources/SwiftOpenUISymbols/Resources"
mkdir -p "$WEB_EXAMPLES/fonts"
cp "$SYMBOLS/MaterialSymbolsRounded-Regular.ttf" "$SYMBOLS/LICENSES/Material-Symbols-Apache-2.0.txt" "$WEB_EXAMPLES/fonts/"

for product in $PRODUCTS; do
    echo "Building $product for Wasm..."
    swift package --swift-sdk swift-6.2.4-RELEASE_wasm js --product "$product" 2>&1 | tail -1

    # Copy the PackageToJS output to web/examples/<product>/
    PKG_OUT=".build/plugins/PackageToJS/outputs/Package"
    DEST="$WEB_EXAMPLES/$product"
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

echo ""
echo "All examples built. Run: cd web && npx vite"
