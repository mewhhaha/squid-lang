#!/usr/bin/env bash
set -euo pipefail
here=$(dirname "$(realpath "$0")")
export DEBUGINFOD_URLS=''
echo 'module,instructions,stack_loads,stack_stores,branches,jumps,calls,returns'
for so in ./0.18.*.so; do
    gdb -q -nx -batch -x "$here/trace.py" --args ./measure 4 1 "$so" >"$so.log" 2>&1
    tail -1 "$so.log"
done
