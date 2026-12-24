#!/bin/bash
# Builds every mod in Mods/, checks each packed file with toolsy-mod (the same checks the app
# runs at install time) and collects them in dist/.
# Each mod provides a build.sh that leaves build/<name>.toolsymod next to itself.
# TOOLSY_MOD_BIN points to an already-built toolsy-mod binary, skipping its compilation.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
logs=$(mktemp -d "${TMPDIR:-/tmp}/toolsy-build-mods.XXXXXX")

pids=()
names=()
cleanup() {
    trap - EXIT INT TERM
    if [ "${#pids[@]}" -gt 0 ]; then
        for pid in "${pids[@]}"; do
            kill "$pid" 2>/dev/null || true
        done
    fi
    rm -rf "$logs"
}
trap cleanup EXIT
trap 'cleanup; exit 130' INT
trap 'cleanup; exit 143' TERM

validator=${TOOLSY_MOD_BIN-}
if [ -n "$validator" ] && { [ ! -f "$validator" ] || [ ! -x "$validator" ]; }; then
    echo "build-mods.sh: TOOLSY_MOD_BIN is not an executable file: $validator" >&2
    exit 1
fi
if [ -z "$validator" ]; then
    (
        cd "$root"
        # The beta toolchain prints a "remark:" line per prebuilt module; drop them, keep everything else.
        swift build -c release --product toolsy-mod 2>&1 | { grep -v 'remark:' || true; }
    ) >"$logs/toolsy-mod.log" 2>&1 &
    pids+=("$!")
    names+=("toolsy-mod")
fi

mods=()
for mod in "$root"/Mods/*/; do
    mods+=("$mod")
    name=$(basename "$mod")
    "$mod/build.sh" >"$logs/$name.log" 2>&1 &
    pids+=("$!")
    names+=("$name")
done

failed=0
for i in "${!pids[@]}"; do
    if ! wait "${pids[$i]}"; then
        echo "build-mods.sh: ${names[$i]} failed:" >&2
        cat "$logs/${names[$i]}.log" >&2
        failed=1
    fi
done
pids=()
[ "$failed" -eq 0 ] || exit 1

if [ -z "$validator" ]; then
    validator="$(cd "$root" && swift build -c release --show-bin-path)/toolsy-mod"
fi

mkdir -p "$root/dist"
for mod in "${mods[@]}"; do
    name=$(basename "$mod")
    "$validator" validate "$mod/build/$name.toolsymod" >&2
    cp "$mod/build/$name.toolsymod" "$root/dist/$name.toolsymod"
    echo "$root/dist/$name.toolsymod"
done
