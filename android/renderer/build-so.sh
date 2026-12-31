#!/usr/bin/env zsh
# Build the BackendAndroid .so and copy it + Swift runtime to the Android project.
# Builds from the root Package.swift (not swift-lib — see docs/issues/android-package-split-regression.md)
#
# Never changes the global toolchain selection (no `swiftly use`). It finds,
# and prints before building:
#   Swift SDK  $SWIFTOPENUI_ANDROID_SDK (6.4 or later), else the 6.4.4 release
#   toolchain  $SWIFTOPENUI_ANDROID_TOOLCHAIN (a swiftly toolchain name or a bin
#              dir), else the installed swiftly toolchain matching the SDK's version
#   NDK        $ANDROID_NDK_HOME or $ANDROID_NDK_ROOT, else the newest r27+ NDK
#              under ~/Library/Android/sdk/ndk
# See docs/guides/android-setup.md.
set -e
set -o pipefail
cd "$(dirname "$0")/../.."

DEFAULT_SDK=swift-6.4.4-RELEASE_android
TRIPLE=aarch64-unknown-linux-android28
JNILIBS="android/renderer/app/app/src/main/jniLibs/arm64-v8a"

fail() { echo "build-so.sh: error: $*" >&2; exit 1; }

[[ -f ~/.swiftly/env.sh ]] && source ~/.swiftly/env.sh

# --- Swift SDK
command -v swift >/dev/null || fail "no swift on PATH (install swiftly: see docs/guides/android-setup.md)"
installed_sdks=$(swift sdk list 2>/dev/null | grep '_android$' || true)
SDK=${SWIFTOPENUI_ANDROID_SDK:-$DEFAULT_SDK}
print -r -- "$installed_sdks" | grep -qx "$SDK" || fail "Swift SDK $SDK is not installed. Installed Android SDKs: ${installed_sdks:-none}. See docs/guides/android-setup.md, step 3."

SDK_BUNDLE=""
for dir in ~/Library/org.swift.swiftpm/swift-sdks ~/.swiftpm/swift-sdks; do
    [[ -d "$dir/$SDK.artifactbundle" ]] && { SDK_BUNDLE="$dir/$SDK.artifactbundle"; break; }
done
[[ -n "$SDK_BUNDLE" ]] || fail "can't find the artifact bundle for $SDK"
SWIFT_LIBS=$(dirname "$(find "$SDK_BUNDLE" -path '*/swift-aarch64/android/libswiftCore.so' | head -1)")
[[ -f "$SWIFT_LIBS/libswiftCore.so" ]] || fail "no aarch64 Swift runtime (swift-aarch64/android/libswiftCore.so) in $SDK_BUNDLE"
[[ -d "$SDK_BUNDLE/swift-android/ndk-sysroot" ]] || fail "$SDK isn't linked to the NDK yet. See docs/guides/android-setup.md, step 4."

# --- Toolchain: the swiftly name of the SDK's Swift version.
#   swift-6.4-DEVELOPMENT-SNAPSHOT-2026-08-05-a_android -> 6.4-snapshot-2026-08-05
#   swift-DEVELOPMENT-SNAPSHOT-2026-03-05-a_android     -> main-snapshot-2026-03-05
#   swift-6.4.4-RELEASE_android                         -> 6.4.4
toolchain_for_sdk() {
    local v=${1#swift-}; v=${v%_android}
    if [[ $v =~ '^([0-9.]+)-DEVELOPMENT-SNAPSHOT-([0-9]{4}-[0-9]{2}-[0-9]{2})' ]]; then
        echo "$match[1]-snapshot-$match[2]"
    elif [[ $v =~ '^DEVELOPMENT-SNAPSHOT-([0-9]{4}-[0-9]{2}-[0-9]{2})' ]]; then
        echo "main-snapshot-$match[1]"
    else
        echo "${v%-RELEASE}"
    fi
}
swiftly_installed() {
    command -v swiftly >/dev/null || return 0
    swiftly list 2>/dev/null | grep -E '^(Swift )?[0-9a-z]' | grep -vE '^(Installed|Available|xcode)' | sed -E 's/^Swift //; s/ \(.*\)$//'
}

TOOLCHAIN_BIN=""; TOOLCHAIN_NAME=""
want=${SWIFTOPENUI_ANDROID_TOOLCHAIN:-$(toolchain_for_sdk "$SDK")}
if [[ -x "$want/swift" ]]; then
    TOOLCHAIN_BIN=${want:A}
elif command -v swiftly >/dev/null && swiftly_installed | grep -qx "$want"; then
    TOOLCHAIN_NAME=$want
elif [[ -n "$SWIFTOPENUI_ANDROID_TOOLCHAIN" ]]; then
    fail "SWIFTOPENUI_ANDROID_TOOLCHAIN=$want is neither a bin dir with swift nor an installed swiftly toolchain. Installed swiftly toolchains: $(swiftly_installed | tr '\n' ' ')"
else
    fail "no toolchain '$want' for $SDK. Installed swiftly toolchains: $(swiftly_installed | tr '\n' ' ')
Install it (swiftly install $want), or set SWIFTOPENUI_ANDROID_TOOLCHAIN to a toolchain name or bin dir."
fi

# Run swift from the chosen toolchain, without changing the global selection.
tswift() {
    if [[ -n "$TOOLCHAIN_BIN" ]]; then
        "$TOOLCHAIN_BIN/swift" "$@"
    else
        swiftly run swift "$@" "+$TOOLCHAIN_NAME"
    fi
}

# --- NDK (for libc++_shared.so)
ndk_major() { sed -n 's/^Pkg.Revision *= *\([0-9]*\).*/\1/p' "$1/source.properties" 2>/dev/null; }
NDK=${ANDROID_NDK_HOME:-$ANDROID_NDK_ROOT}
if [[ -z "$NDK" ]]; then
    for dir in ${ANDROID_HOME:-$HOME/Library/Android/sdk}/ndk/*(N/); do
        m=$(ndk_major "$dir"); [[ -n "$m" && $m -ge 27 ]] || continue
        if [[ -z "$NDK" ]] || [[ $(printf '%s\n%s\n' "${NDK:t}" "${dir:t}" | sort -V | tail -1) == "${dir:t}" ]]; then
            NDK=${dir%/}
        fi
    done
    [[ -n "$NDK" ]] || fail "no Android NDK r27 or later under ${ANDROID_HOME:-$HOME/Library/Android/sdk}/ndk. Install one, or set ANDROID_NDK_HOME."
fi
[[ -d "$NDK" ]] || fail "NDK not found: $NDK"
m=$(ndk_major "$NDK"); [[ -n "$m" && $m -ge 27 ]] || fail "NDK at $NDK is r${m:-?}; r27 or later is needed."
NDK_LIBS=""
for prebuilt in "$NDK"/toolchains/llvm/prebuilt/darwin-*(N/); do
    [[ -f "$prebuilt/sysroot/usr/lib/aarch64-linux-android/libc++_shared.so" ]] && { NDK_LIBS="$prebuilt/sysroot/usr/lib/aarch64-linux-android"; break; }
done
[[ -n "$NDK_LIBS" ]] || fail "no darwin prebuilt libc++_shared.so for aarch64 in $NDK"

echo "Building BackendAndroid for Android ARM64 with:"
echo "  Swift SDK:     $SDK"
if [[ -n "$TOOLCHAIN_BIN" ]]; then
    echo "  toolchain:     $TOOLCHAIN_BIN"
else
    echo "  toolchain:     $TOOLCHAIN_NAME (swiftly run; global selection unchanged)"
fi
echo "  swift:         $(tswift --version 2>&1 | grep -m1 'Swift version' || echo '?')"
echo "  NDK:           $NDK"

# The SDK's name and the target: by target alone, the build fails when
# several Android SDKs are installed. (Before 6.4, SwiftPM ignored --triple here.)
BUILD_ARGS=(--swift-sdk "$SDK" --triple "$TRIPLE" --product BackendAndroid -c release)
LOG=.build/build-so.log
mkdir -p .build
if ! tswift build "${BUILD_ARGS[@]}" > "$LOG" 2>&1; then
    tail -30 "$LOG" >&2
    fail "swift build failed (full log: $LOG)"
fi
tail -1 "$LOG"

BIN_PATH=$(tswift build "${BUILD_ARGS[@]}" --show-bin-path 2>/dev/null | tail -1)
SO_PATH="$BIN_PATH/libBackendAndroid.so"
[[ -f "$SO_PATH" ]] || fail "the build didn't produce $SO_PATH"

mkdir -p "$JNILIBS"
echo "Copying libBackendAndroid.so..."
cp "$SO_PATH" "$JNILIBS/"

echo "Copying Swift runtime libraries..."
cp "$SWIFT_LIBS"/*.so "$JNILIBS/"
cp "$NDK_LIBS/libc++_shared.so" "$JNILIBS/"

echo "Done. $(ls "$JNILIBS" | wc -l | tr -d ' ') libraries in $JNILIBS/"
echo ""
echo "Open android/renderer/app/ in Android Studio and run."
