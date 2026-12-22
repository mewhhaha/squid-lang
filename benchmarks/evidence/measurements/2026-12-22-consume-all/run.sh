#!/usr/bin/env bash
# Run in an empty directory with the two release builds and wtime-aot.
set -euo pipefail
before=$1
after=$2
aot=$3
profile=$after/benchmarks/evidence/measurements/2026-12-22-pair-profile
modules=()
for shape in four nested; do
    for api in old all; do
        root=$after
        if [ "$api" = old ]; then root=$before; fi
        name=$api-$shape
        "$root/compiler-goose/build/squidc-goose" build-project \
            "$root/compiler-goose/tests/fixtures/consumer_$shape.sq" "$name.wasm" \
            --std-root "$root/std" --prelude "$root/std/prelude.sq" \
            --report-alloc >"$name.json" 2>"$name.alloc"
        "$aot" "$name.wasm" --backend x64 --cdylib -o "./$name.so"
        modules+=("./$name.so")
    done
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
echo 'old-four,all-four,old-nested,all-nested' >node.csv
for process in 1 2 3; do
    taskset -c 5 node "$profile/../2026-12-22-consumers/bench.mjs" old-four all-four old-nested all-nested >>node.csv
done
python3 -B "$profile/verify.py" modules.sha256 "$aot"
export DEBUGINFOD_URLS='' MIN_LOOP_SPAN=100
echo 'module,instructions,stack_loads,stack_stores,branches,jumps,calls,returns' >trace.csv
for so in "${modules[@]}"; do
    gdb -q -nx -batch -x "$profile/trace.py" --args ./ascending 4 1 "$so" >"$so.log" 2>&1
    tail -1 "$so.log" >>trace.csv
done
