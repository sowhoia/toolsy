#!/bin/bash
# Builds Toolsy and installs it into /Applications, replacing and restarting a running copy.
# TOOLSY_INSTALL_DIR overrides the destination folder.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
destination="${TOOLSY_INSTALL_DIR:-/Applications}/Toolsy.app"
uid=$(id -u)

"$root/scripts/build-app.sh" --native > /dev/null

# SIGTERM is a normal quit for Toolsy: it stops the services of its mods before exiting.
if pkill -TERM -u "$uid" -x Toolsy; then
    for ((i = 0; i < 50; i++)); do
        pgrep -u "$uid" -x Toolsy > /dev/null || break
        sleep 0.1
    done
fi
if pgrep -u "$uid" -x Toolsy > /dev/null; then
    echo "install.sh: Toolsy did not exit after SIGTERM" >&2
    exit 1
fi

rm -rf "$destination"
ditto "$root/build/Toolsy.app" "$destination"
open "$destination"
echo "$destination"
