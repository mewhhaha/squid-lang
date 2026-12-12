#!/bin/sh
# Apply one experiment to a temporary source archive from the repository root.
set -eu
case "$1" in
    refs|stage|plan) mode=$1 ;;
    *) echo "Choose refs, stage or plan" >&2; exit 2 ;;
esac
here=$(cd "$(dirname "$0")" && pwd)
base=b96e4f9a9d9fa32c11b62380f0fdd608090eec92
mkdir -p build
out=$PWD/build/squidc-tables-$mode
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
git archive "$base" compiler-goose std >"$tmp/source.tar"
tar -xf "$tmp/source.tar" -C "$tmp"
git -C "$tmp" apply "$here/$mode.patch"
cd "$tmp"
CC="$here/../2026-12-12-gdev-overlap/split-cc.py" sh compiler-goose/build.sh --inline=-O2 --release --output "$out"
printf '#!/bin/sh\nexport SQUID_WARM_TABLES=1\nexec "%s" "$@"\n' "$out" >"$out-on"
chmod +x "$out-on"
