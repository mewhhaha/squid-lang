#!/bin/sh
# Apply one experiment to a temporary source archive from the repository root.
set -eu
case "$1" in
    observe|causes|defer|partials) mode=$1 ;;
    *) echo "Choose observe, causes, defer or partials" >&2; exit 2 ;;
esac
here=$(cd "$(dirname "$0")" && pwd)
base=7050d590708d4d2c8a2fd860144f2168f97399cb
mkdir -p build
out=$PWD/build/squidc-demand-$mode
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
git archive "$base" compiler-goose std >"$tmp/source.tar"
tar -xf "$tmp/source.tar" -C "$tmp"
if [ "$mode" = partials ]; then git -C "$tmp" apply "$here/defer.patch"; fi
git -C "$tmp" apply "$here/$mode.patch"
cd "$tmp"
CC="$here/../2026-12-12-gdev-overlap/split-cc.py" sh compiler-goose/build.sh --inline=-O2 --release --output "$out"
case "$mode" in
    defer|partials)
        printf '#!/bin/sh\nexport SQUID_SERIAL_CONSTANTS=1\nexec "%s" "$@"\n' "$out" >"$out-off"
        chmod +x "$out-off" ;;
esac
