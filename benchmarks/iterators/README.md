# Generic iteration

A generic `for` over an array or view should be as cheap as writing the same
loop with an explicit input type. [pipelines.sq](pipelines.sq) checks two
ways to express this. The first pair maps a six-round integer mix and sums
the results through `iter.from_iterable` or the explicitly typed producer.
The second pair writes the loop in an ordinary generic function or directly
in a typed export. The generic function uses no iterator library calls.

## Results

Median thread CPU time per call in microseconds on a Ryzen 7 7800X3D, Linux
x86-64, CPU 4. Baseline [0aed3090](https://github.com/mewhhaha/squid-lang/commit/0aed30908b10d9b2266f5f786445c1bf729150ae)
and the specialized compiler use the same standard library. The table links
to the raw nanosecond samples.

| Source and traversal | [Native before](native.json) | Native after | Speedup | [V8 before](v8.json) | V8 after | Speedup |
|---|---:|---:|---:|---:|---:|---:|
| View · from_iterable | 220.25 | 5.32 | 41.43× | 140.80 | 113.76 | 1.24× |
| View · from_view | 5.29 | 5.31 | 1.00× | 113.55 | 114.27 | 0.99× |
| View · generic function | 5.41 | 5.29 | 1.02× | 143.22 | 108.01 | 1.33× |
| View · direct loop | 5.38 | 5.31 | 1.01× | 107.69 | 108.99 | 0.99× |
| Array · from_iterable | 272.40 | 67.06 | 4.06× | 187.20 | 111.17 | 1.68× |
| Array · from_array | 67.04 | 68.99 | 0.97× | 112.64 | 110.57 | 1.02× |
| Array · generic function | 145.29 | 67.88 | 2.14× | 213.27 | 105.94 | 2.01× |
| Array · direct loop | 66.32 | 67.16 | 0.99× | 103.54 | 103.53 | 1.00× |

For both input types the generic pipeline now emits the same Wasm function
body byte for byte as its typed counterpart. The module shrank from 9,972
to 8,437 bytes. The native backend was already able to optimize the simple
generic function over a view before this change. The larger gain comes
from removing cursor operations inside the higher-order pipeline, which
allows Clang to vectorize the mixing arithmetic. This is a compute-heavy
microbenchmark. Other transformations and backends will see different gains.

## Writing a producer outside the standard library

To check that the compiler treats a local producer the same way, insert
this function after the import in `pipelines.sq` and replace both uses of
`iter.from_iterable` with `push_each`. The two builds produced byte-identical
Wasm in this experiment.

```squid
@[inline]
func push_each values
  -> (step: own acc -> (a -> Step acc ! { | e }))
  -> (init: own acc): Step acc ! { | e } =>
    let state = continue_with init
    for item in values:
      use next <- step state.value item
      state := next
      if not state.more: break
    return state
```

The generic `for` determines how to read each item. It specializes even
without `@[inline]`, as in `checksum`. Here `@[inline]` also exposes the
consumer to the producer so the compiler can put its work in the loop.
Checking `state.more` before advancing lets the consumer stop immediately.

## Reproduce

Build the release CLI and compiler with `just build`. Run from the repository
root with Python 3, Clang and Wtime AOT for native, or Node with
`process.threadCpuUsage` for V8. The recorded runs used Wtime
[6946bfe6](https://github.com/mewhhaha/wtime/commit/6946bfe6b63949d66119a1a79d64292728c56496),
Clang 23.1.5 and Node 24.19.0.

```sh
export WTIME_AOT_BIN="$PWD/../wtime/tools/wtime-aot/target/release/wtime-aot"
python3 benchmarks/iterators/run.py
python3 benchmarks/iterators/run.py --backend v8
```

For paired measurements save the earlier `squidc-goose` binary before
rebuilding. Pass it as `--baseline /path/to/old/squidc-goose`. Use
`--compiler` to select the candidate, `--json PATH` for samples and
`--size N` to vary the input from 1 to 65,536 bytes.

The default input is 24,056 deterministic bytes. Each route processes the
same bytes and the harness checks the result of each batch against a Python
reference. Input generation, compilation, instantiation and host communication
with the benchmark driver are outside the clock. Each invocation includes the
ABI reset, solve and finish calls. Views use preloaded host memory. Owned
arrays get a fresh input packet each time. Compare routes within a source type.

The runner warms each export, calibrates batches to about 18 ms, then
interleaves the two builds in alternating forward and reverse order for 13
rounds. It measures CPU time on the calling thread to exclude time descheduled
on a busy machine. The recorded system was under load, so small differences
between equivalent routes should be treated as noise.
