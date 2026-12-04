#!/usr/bin/env zsh
# Build one SwiftOpenUI example for Web and serve it in the browser.
#
# Usage:
#   ./web/run.sh HelloWorld
#   ./web/run.sh ColorMixer
#   ./web/run.sh ParityMaterialSymbols
#
# Needs the swiftly toolchain and Wasm SDK (docs/guides/web-setup.md) and
# `npm install` in web/ (for Vite, which serves the page). The example is
# built by web/build-wasm.sh into web/examples/, as for the examples index.

set -e
cd "$(dirname "$0")"

PRODUCT="${1:-HelloWorld}"

if [[ ! -x node_modules/.bin/vite ]]; then
    echo "error: Vite is not installed. Run: (cd web && npm install)" >&2
    exit 1
fi

# Stops here, with the build's error, if the example doesn't build.
./build-wasm.sh "$PRODUCT"

echo "Serving $PRODUCT at http://localhost:3000/examples/$PRODUCT.html"
exec node_modules/.bin/vite --port 3000 --strictPort
