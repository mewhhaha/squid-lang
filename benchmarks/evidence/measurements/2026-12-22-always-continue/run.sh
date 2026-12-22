#!/usr/bin/env bash
# Run in a fresh directory with the checkout and before/after compiler paths.
set -euo pipefail
root=$1
here=$(dirname "$(realpath "$0")")
profile=$here/../2026-12-22-pair-profile
fixture=$root/compiler-goose/tests/fixtures/consumer_nested.sq
aot=${4:-$root/build/wtime-aot}
names=(before after always loop)
modules=()
for name in "${names[@]}"; do
    compiler=$3
    source=$fixture
    if [[ $name == before ]]; then compiler=$2; fi
    if [[ $name == always || $name == loop ]]; then source=$here/$name.sq; fi
    "$compiler" build-project "$source" "$name.wasm" --std-root "$root/std" \
        --prelude "$root/std/prelude.sq" --report-alloc >"$name.log" 2>"$name.alloc"
    "$aot" "$name.wasm" --backend x64 --cdylib -o "./$name.so"
    modules+=("./$name.so")
done
test "$(grep -c reason=always_continue_leaf after.alloc)" = 4
sha256sum *.wasm >modules.sha256
cc -O2 "$profile/measure.c" -ldl -o ascending
cc -O2 -DSHUFFLE "$profile/measure.c" -ldl -o shuffled
for order in ascending shuffled; do
    echo 'process,round,module,items,wall_ns,cpu_ns,cycles,instructions,branches,misses' >"$order.csv"
    for process in 1 2 3; do
        taskset -c 5 "./$order" 100000 48 "${modules[@]}" | sed "s/^/$process,/" >>"$order.csv"
    done
done
echo 'before,after' >node.csv
for process in 1 2 3; do
    taskset -c 5 node "$here/../2026-12-22-consumers/bench.mjs" before after >>node.csv
done
