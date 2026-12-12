#!/bin/sh
# Apply one experiment to a temporary source archive from the repository root.
set -eu
case "$1" in
    baseline|edges|trace|leaf) mode=$1 ;;
    *) echo "Choose baseline, edges, trace or leaf" >&2; exit 2 ;;
esac
here=$(cd "$(dirname "$0")" && pwd)
base=3f718510bc3216671b760309c68d66df9824f1c0
mkdir -p build
out=$PWD/build/squidc-overlap-$mode
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
git archive "$base" compiler-goose std tools/squid-cli/tests/lambda_set_specialization.rs >"$tmp/source.tar"
tar -xf "$tmp/source.tar" -C "$tmp"
if [ "$mode" != baseline ]; then git -C "$tmp" apply "$here/$mode.patch"; fi
cd "$tmp"
case "$mode" in
    baseline|edges) sh compiler-goose/build.sh --release --output "$out" ;;
    trace|leaf) CC="$here/split-cc.py" sh compiler-goose/build.sh --inline=-O2 --release --output "$out" ;;
esac
if [ "$mode" = leaf ]; then
    printf '#!/bin/sh\nexport SQUID_OVERLAP=1\nexec "%s" "$@"\n' "$out" >"$out-on"
    chmod +x "$out-on"
fi
