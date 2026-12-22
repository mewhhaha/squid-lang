#!/usr/bin/env bash
# Run in an empty directory with the checkout, old/new compiler and wtime-aot paths.
set -euo pipefail
root=$1
before=$2
after=$3
aot=$4
profile=$root/benchmarks/evidence/measurements/2026-12-22-pair-profile
fixtures=$root/compiler-goose/tests/fixtures
modules=()
for name in before four nested loop; do
    compiler=$after
    source=$fixtures/consumer_four.sq
    case "$name" in
        before) compiler=$before ;;
        nested) source=$fixtures/consumer_nested.sq ;;
        loop) source=$profile/../2026-12-22-always-continue/loop.sq ;;
    esac
    "$compiler" build-project "$source" "$name.wasm" --std-root "$root/std" \
        --prelude "$root/std/prelude.sq" --report-alloc >"$name.log" 2>"$name.alloc"
    "$aot" "$name.wasm" --backend x64 --cdylib -o "./$name.so"
    modules+=("./$name.so")
done
sha256sum *.wasm >modules.sha256
cc -O2 "$profile/measure.c" -ldl -o ascending
cc -O2 -DSHUFFLE "$profile/measure.c" -ldl -o shuffled
for order in ascending shuffled; do
    echo 'process,round,module,items,wall_ns,cpu_ns,cycles,instructions,branches,misses' >"$order.csv"
    for process in 1 2 3; do
        taskset -c 5 "./$order" 100000 48 "${modules[@]}" | sed "s/^/$process,/" >>"$order.csv"
    done
done
echo 'before,four,nested,loop' >node.csv
for process in 1 2 3; do
    taskset -c 5 node "$profile/../2026-12-22-consumers/bench.mjs" before four nested loop >>node.csv
done
python3 -B "$profile/verify.py" modules.sha256 "$aot"
export DEBUGINFOD_URLS='' MIN_LOOP_SPAN=100
echo 'module,instructions,stack_loads,stack_stores,branches,jumps,calls,returns' >trace.csv
for so in "${modules[@]}"; do
    gdb -q -nx -batch -x "$profile/trace.py" --args ./ascending 4 1 "$so" >"$so.log" 2>&1
    tail -1 "$so.log" >>trace.csv
done
