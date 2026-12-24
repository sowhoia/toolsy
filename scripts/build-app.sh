#!/bin/bash
# Builds build/Toolsy.app from the Swift packages.
#
#   scripts/build-app.sh             release build for Apple silicon and Intel Macs (universal), with
#                                    the helper and toolsy-mod embedded and the debug symbols of all
#                                    three next to the app (build/*.dSYM)
#   scripts/build-app.sh --native    release build for this Mac's architecture only (faster to
#                                    compile, still stripped, signed and with debug symbols)
#   scripts/build-app.sh --debug     debug build of the app for this Mac's architecture only (faster
#                                    to compile)
#   scripts/build-app.sh --app-only  skip the embedded tools (UI work that does not need them)
#
# TOOLSY_SIGN_IDENTITY selects a signing identity; the default "-" signs ad hoc, which is all
# the privileged helper needs (it pins the app by code directory hash).
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
configuration=release
native=false
app_only=false
for argument in "$@"; do
    case "$argument" in
        --debug) configuration=debug ;;
        --native) native=true ;;
        --app-only) app_only=true ;;
        *) echo "usage: $0 [--debug] [--native] [--app-only]" >&2; exit 64 ;;
    esac
done
identity=${TOOLSY_SIGN_IDENTITY:--}
build="$root/build"
app="$build/Toolsy.app"
work=$(mktemp -d "${TMPDIR:-/tmp}/toolsy-build-app.XXXXXX")
cleanup() {
    trap - EXIT INT TERM
    rm -rf "$work"
}
trap cleanup EXIT
trap 'cleanup; exit 130' INT
trap 'cleanup; exit 143' TERM
# Toolsy supports both Apple silicon and Intel Macs.
if [ "$configuration" = release ] && [ "$native" = false ]; then
    architectures=(arm64 x86_64)
else
    architectures=("$(uname -m)")
fi

assemble() {
    local output=$1
    shift
    if [ "$#" -eq 1 ]; then
        cp "$1" "$output"
    else
        lipo -create "$@" -output "$output"
    fi
}

# Builds PRODUCT of the root package for every architecture of this build and writes it to OUTPUT,
# as one universal file when there are several. Call it as a plain command, never inside $(…):
# bash 3.2 ignores `set -e` there, so a failed build would go on with the old binary.
build_product() {
    local product=$1 product_configuration=$2 output=$3 architecture bin_path
    local slices=()
    for architecture in "${architectures[@]}"; do
        # The beta toolchain prints a "remark:" line per prebuilt module; drop them, keep everything else.
        (cd "$root" && swift build -c "$product_configuration" --arch "$architecture" --product "$product" 2>&1) |
            { grep -v 'remark:' || true; } >&2
        bin_path=$(cd "$root" && swift build -c "$product_configuration" --arch "$architecture" --show-bin-path)
        mkdir -p "$work/$architecture"
        cp "$bin_path/$product" "$work/$architecture/$product"
        slices+=("$work/$architecture/$product")
    done
    assemble "$output" "${slices[@]}"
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

finish_helper() {
    local product=$1 identifier=$2
    local tool="$app/Contents/Helpers/$product"
    keep_symbols "$tool" "$product"
    slim "$tool"
    sign --identifier "$identifier" "$tool"
}

# Whatever an earlier build left must not pass for this one's, whichever step fails.
rm -rf "$app" "$build/Toolsy.app.dSYM" "$build/ToolsyHelper.dSYM" "$build/toolsy-mod.dSYM"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$app/Contents/Helpers"

if [ "$app_only" = true ]; then
    build_product Toolsy "$configuration" "$app/Contents/MacOS/Toolsy"
    if [ "$configuration" = release ]; then
        keep_symbols "$app/Contents/MacOS/Toolsy" Toolsy.app
        slim "$app/Contents/MacOS/Toolsy"
    fi
elif [ "$configuration" = release ]; then
    # Build Toolsy, ToolsyHelper and toolsy-mod inside the root package so ToolsyShared,
    # ToolsyEngine and ToolsyHelperXPC are compiled once per architecture instead of per sub-package.
    # Copy each architecture's products immediately because swiftbuild shares one Products/Release path.
    for architecture in "${architectures[@]}"; do
        for product in Toolsy ToolsyHelper toolsy-mod; do
            (cd "$root" && swift build -c release --arch "$architecture" --product "$product" 2>&1) |
                { grep -v 'remark:' || true; } >&2
        done
        bin_path=$(cd "$root" && swift build -c release --arch "$architecture" --show-bin-path)
        mkdir -p "$work/$architecture"
        for product in Toolsy ToolsyHelper toolsy-mod; do
            cp "$bin_path/$product" "$work/$architecture/$product"
        done
    done

    collect_product() {
        local product=$1 output=$2 architecture
        local slices=()
        for architecture in "${architectures[@]}"; do
            slices+=("$work/$architecture/$product")
        done
        assemble "$output" "${slices[@]}"
    }

    collect_product Toolsy "$app/Contents/MacOS/Toolsy"
    keep_symbols "$app/Contents/MacOS/Toolsy" Toolsy.app
    slim "$app/Contents/MacOS/Toolsy"

    collect_product ToolsyHelper "$app/Contents/Helpers/ToolsyHelper"
    finish_helper ToolsyHelper app.toolsy.helper
    collect_product toolsy-mod "$app/Contents/Helpers/toolsy-mod"
    finish_helper toolsy-mod app.toolsy.mod-tool
else
    arch="${architectures[0]}"
    # Run in the root package sequentially so SwiftPM shares one .build without lock contention.
    for spec in "debug:Toolsy" "release:ToolsyHelper" "release:toolsy-mod"; do
        cfg=${spec%%:*}
        product=${spec#*:}
        (cd "$root" && swift build -c "$cfg" --arch "$arch" --product "$product" 2>&1) |
            { grep -v 'remark:' || true; } >&2
    done

    debug_bin=$(cd "$root" && swift build -c debug --arch "$arch" --show-bin-path)
    release_bin=$(cd "$root" && swift build -c release --arch "$arch" --show-bin-path)
    cp "$debug_bin/Toolsy" "$app/Contents/MacOS/Toolsy"
    cp "$release_bin/ToolsyHelper" "$app/Contents/Helpers/ToolsyHelper"
    finish_helper ToolsyHelper app.toolsy.helper
    cp "$release_bin/toolsy-mod" "$app/Contents/Helpers/toolsy-mod"
    finish_helper toolsy-mod app.toolsy.mod-tool
fi

cp "$root/Resources/Info.plist" "$app/Contents/Info.plist"
cp -R "$root"/Resources/*.lproj "$app/Contents/Resources/"
if [ -f "$root/Resources/AppIcon.icns" ]; then
    cp "$root/Resources/AppIcon.icns" "$app/Contents/Resources/AppIcon.icns"
fi

# The hardened runtime (and no get-task-allow) keeps other processes of the user from
# injecting code into the app, which is the only client the helper accepts.
sign "$app"
codesign --verify --strict --deep "$app"
echo "$app"
