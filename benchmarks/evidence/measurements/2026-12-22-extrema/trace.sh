#!/usr/bin/env bash
# Run after run.sh in the same output directory.
set -euo pipefail
here=$(dirname "$(realpath "$0")")
export DEBUGINFOD_URLS=''
# The direct loop's first backward jump now spans only 128 bytes.
export MIN_LOOP_SPAN=100
echo 'module,instructions,stack_loads,stack_stores,branches,jumps,calls,returns'
for so in ./before.so ./seed.so ./inline.so ./after.so ./four.so ./loop.so; do
    gdb -q -nx -batch -x "$here/../2026-12-22-pair-profile/trace.py" --args ./ascending 4 1 "$so" >"$so.log" 2>&1
    tail -1 "$so.log"
done
