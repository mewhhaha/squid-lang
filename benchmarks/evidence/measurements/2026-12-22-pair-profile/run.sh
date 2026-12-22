#!/usr/bin/env bash
# Run in a fresh directory. Pass the checkout and both wtime-aot executables.
set -euo pipefail
here=$(dirname "$(realpath "$0")")
python3 "$here/controls.py" "$1" >compile.log
sha256sum -c "$here/modules.sha256"
cc -O2 -Wall -Wextra "$here/measure.c" -ldl -o measure
cases=(candidate unchecked compact packed direct flat grouped tree)
for version in 0.18.34 0.18.10; do
    aot=$2
    if [[ $version == 0.18.10 ]]; then aot=$3; fi
    sha256sum "$aot"
    modules=()
    for name in "${cases[@]}"; do
        so=./$version-$name.so
        "$aot" "$name.wasm" --backend x64 --cdylib -o "$so"
        modules+=("$so")
    done
    for n in 0 1 4 1000; do
        taskset -c 5 ./measure "$n" 1 "${modules[@]}" >/dev/null
    done
    echo 'process,round,module,items,wall_ns,cpu_ns,cycles,instructions,branches,misses' >"$version.csv"
    for process in 1 2 3; do
        taskset -c 5 ./measure 100000 48 "${modules[@]}" | sed "s/^/$process,/" >>"$version.csv"
    done
done
python3 -B "$here/verify.py" "$here/modules.sha256" "$2" "$3"
bash "$here/trace.sh" >trace.csv
python3 "$here/summarize.py"
