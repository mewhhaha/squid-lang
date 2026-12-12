#!/bin/sh
# Run from the Squid repository root. Leave the normal compiler untouched.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
base=5977b9796c2cfa4df41fa738963a6dba141c15c2
mkdir -p build
out=$PWD/build/squidc-fragments
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
git archive "$base" compiler-goose std >"$tmp/source.tar"
tar -xf "$tmp/source.tar" -C "$tmp"
git -C "$tmp" apply "$here/fragments.patch"
cd "$tmp"
sh compiler-goose/build.sh --inline=-O2 --release --output "$out"
