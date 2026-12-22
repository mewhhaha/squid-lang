#!/usr/bin/env bash
# Run in an empty directory with the checkout and four compiler paths.
set -euo pipefail
root=$1
here=$(dirname "$(realpath "$0")")
profile=$here/../2026-12-22-pair-profile
fixture=$root/compiler-goose/tests/fixtures/consumer_nested.sq
aot=${6:-$root/build/wtime-aot}
names=(base implicit literal sum count both loop length)
modules=()
cp -R "$root/std" literal-std
cp -R "$root/std" implicit-std
sed -i '/pub func continue_with /,+1s/return \$Step/$Step/' implicit-std/prelude.sq
sed -i 's/continue_with (state + item)/$Step { more: true, value: state + item }/;s/continue_with (n + 1)/$Step { more: true, value: n + 1 }/' literal-std/consume.sq
for name in "${names[@]}"; do
    compiler=$2
    source=$fixture
    std=$root/std
    case $name in
        implicit) std=$PWD/implicit-std ;;
        literal) std=$PWD/literal-std ;;
        sum) compiler=$3 ;;
        count) compiler=$4 ;;
        both) compiler=$5 ;;
        loop) source=$here/../2026-12-22-always-continue/loop.sq ;;
        length) compiler=$5; source=$here/length.sq ;;
    esac
    "$compiler" build-project "$source" "$name.wasm" --std-root "$std" \
        --prelude "$std/prelude.sq" --report-alloc >"$name.log" 2>"$name.alloc"
    "$aot" "$name.wasm" --backend x64 --cdylib -o "./$name.so"
    modules+=("./$name.so")
done
for name in base implicit literal sum count both; do
    test "$(grep -c reason=always_continue_leaf "$name.alloc")" = 4
    test "$(grep -c reason=optional_extremum "$name.alloc")" = 2
done
test "$(grep -c reason=live_add_ sum.alloc)" = 1
test "$(grep -c reason=live_add_ count.alloc)" = 1
test "$(grep -c reason=live_add_ both.alloc)" = 2
grep -q reason=live_add_item sum.alloc
grep -q reason=live_add_one count.alloc
test "$(grep -c reason=live_add_item length.alloc)" = 1
test "$(grep -c reason=optional_extremum length.alloc)" = 2
sha256sum *.wasm >modules.sha256
cc -O2 "$profile/measure.c" -ldl -o ascending
cc -O2 -DSHUFFLE "$profile/measure.c" -ldl -o shuffled
for order in ascending shuffled; do
    echo 'process,round,module,items,wall_ns,cpu_ns,cycles,instructions,branches,misses' >"$order.csv"
    for process in 1 2 3; do
        taskset -c 5 "./$order" 100000 48 "${modules[@]}" | sed "s/^/$process,/" >>"$order.csv"
    done
done
echo 'base,implicit,literal,sum,count,both' >node.csv
for process in 1 2 3; do
    taskset -c 5 node "$here/../2026-12-22-consumers/bench.mjs" base implicit literal sum count both >>node.csv
done
python3 -B "$profile/verify.py" modules.sha256 "$aot"
export DEBUGINFOD_URLS='' MIN_LOOP_SPAN=100
echo 'module,instructions,stack_loads,stack_stores,branches,jumps,calls,returns' >trace.csv
for so in "${modules[@]}"; do
    gdb -q -nx -batch -x "$profile/trace.py" --args ./ascending 4 1 "$so" >"$so.log" 2>&1
    tail -1 "$so.log" >>trace.csv
done
