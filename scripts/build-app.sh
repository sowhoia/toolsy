#!/bin/bash
# Builds build/Toolsy.app from the Swift packages.
#
#   scripts/build-app.sh             release build for Apple silicon and Intel Macs (universal), with
#                                    the helper and toolsy-mod embedded and the debug symbols of all
#                                    three next to the app (build/*.dSYM)
#   scripts/build-app.sh --debug     debug build of the app for this Mac's architecture only (faster
#                                    to compile)
#   scripts/build-app.sh --app-only  skip the embedded tools (UI work that does not need them)
#
# TOOLSY_SIGN_IDENTITY selects a signing identity; the default "-" signs ad hoc, which is all
# the privileged helper needs (it pins the app by code directory hash).
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
configuration=release
app_only=false
for argument in "$@"; do
    case "$argument" in
        --debug) configuration=debug ;;
        --app-only) app_only=true ;;
        *) echo "usage: $0 [--debug] [--app-only]" >&2; exit 64 ;;
    esac
done
identity=${TOOLSY_SIGN_IDENTITY:--}
build="$root/build"
app="$build/Toolsy.app"
# Toolsy supports both Apple silicon and Intel Macs.
if [ "$configuration" = release ]; then
    architectures=(arm64 x86_64)
else
    architectures=("$(uname -m)")
fi

# Swift Build uses one product path for all architectures. Keep each slice before the next build
# replaces it; SwiftPM's older build system also works with these separate copies.
build_slices=$(mktemp -d "${TMPDIR:-/tmp}/toolsy-build.XXXXXX")
trap 'rm -rf "$build_slices"' EXIT

# Builds PRODUCT of the package in directory PACKAGE for every architecture of this build and writes
# it to OUTPUT, as one universal file when there are several. Call it as a plain command, never
# inside $(…): bash 3.2 ignores `set -e` there, so a failed build would go on with the old binary.
build_product() {
    local package=$1 product=$2 product_configuration=$3 output=$4 architecture bin_path slice
    local slices=()
    for architecture in "${architectures[@]}"; do
        # The beta toolchain prints a "remark:" line per prebuilt module; drop them, keep everything else.
        (cd "$package" && swift build -c "$product_configuration" --arch "$architecture" --product "$product" 2>&1) |
            { grep -v 'remark:' || true; } >&2
        bin_path=$(cd "$package" && swift build -c "$product_configuration" --arch "$architecture" --show-bin-path)
        slice="$build_slices/$product-$architecture"
        cp "$bin_path/$product" "$slice"
        slices+=("$slice")
    done
    if [ "${#slices[@]}" -eq 1 ]; then
        cp "${slices[0]}" "$output"
    else
        lipo -create "${slices[@]}" -output "$output"
    fi
}

sign() {
    # Notarization requires a secure timestamp, which an ad hoc signature cannot have.
    local timestamp=--timestamp
    [ "$identity" != - ] || timestamp=--timestamp=none
    codesign --force --options runtime "$timestamp" --sign "$identity" "$@"
}

# A release keeps the debug symbols of BINARY, before they are stripped, as build/NAME.dSYM: crash
# reports of the shipped build are symbolicated with them. They do not go into the bundle.
keep_symbols() {
    [ "$configuration" = release ] || return 0
    dsymutil "$1" -o "$build/$2.dSYM"
}

# A release binary carries its whole symbol table, more than half of its size, and nothing reads it
# at run time. Stripping breaks the linker's ad hoc signature, which is removed first so that strip
# does not warn about it; the real signature comes afterwards.
slim() {
    codesign --remove-signature "$1"
    strip -rSTx "$1"
}

# Builds a command line tool in release and signs it into Contents/Helpers.
embed_tool() {
    local package=$1 product=$2 identifier=$3
    local tool="$app/Contents/Helpers/$product"
    build_product "$package" "$product" release "$tool"
    keep_symbols "$tool" "$product"
    slim "$tool"
    sign --identifier "$identifier" "$tool"
}

# Whatever an earlier build left must not pass for this one's, whichever step fails.
rm -rf "$app" "$build/Toolsy.app.dSYM" "$build/ToolsyHelper.dSYM" "$build/toolsy-mod.dSYM"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$app/Contents/Helpers"
build_product "$root" Toolsy "$configuration" "$app/Contents/MacOS/Toolsy"
if [ "$configuration" = release ]; then
    keep_symbols "$app/Contents/MacOS/Toolsy" Toolsy.app
    slim "$app/Contents/MacOS/Toolsy"
fi
cp "$root/Resources/Info.plist" "$app/Contents/Info.plist"
cp -R "$root"/Resources/*.lproj "$app/Contents/Resources/"
if [ -f "$root/Resources/AppIcon.icns" ]; then
    cp "$root/Resources/AppIcon.icns" "$app/Contents/Resources/AppIcon.icns"
fi

if [ "$app_only" = false ]; then
    embed_tool "$root/Packages/ToolsyPrivileged" ToolsyHelper app.toolsy.helper
    embed_tool "$root/Packages/ToolsyEngine" toolsy-mod app.toolsy.mod-tool
fi

# The hardened runtime (and no get-task-allow) keeps other processes of the user from
# injecting code into the app, which is the only client the helper accepts.
sign "$app"
codesign --verify --strict --deep "$app"
echo "$app"
