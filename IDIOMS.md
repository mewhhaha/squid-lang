# Squid Idioms

Practical patterns for writing fast, zero-GC, ownership-checked Squid code. Run `squid guide --idioms` to print this document, `squid guide --cheatsheet` for syntax tables, or `squid guide --list` to browse focused topics.

## 1. Choosing the Right Collection

Squid puts memory layout in the type symbol so hot loops stay dense without changing high-level code:

| Type | Literal / Constructor | Layout & Complexity | Use When |
|---|---|---|---|
| `#[T]` (`Array T`) | `#[1, 2, 3]` | Contiguous dynamic buffer; O(1) index, amortized O(1) push | Default collection, random access, `@spark` SIMD, in-place updates |
| `#[n; T]` | `#[4; F32]` | Equal-length-checked fixed array family | Matrices, small fixed vectors, zero-bounds-check hot inner loops |
| `&[T]` (`View T`) | `&xs[start..end]` | Zero-copy read-only borrowed slice | Passing read-only subranges without copying |
| `%[T]` (`Packed T`) | `%[1, 2, 3]` | Non-indexable dense sequential storage: SoA columns for records/tuples, dense U8 tag + payload streams for sums | Event/command logs, particle SoA sweeps, sum-type streams scanned with `for` + `case` |
| `~[T]` (`Seq T`) | `~[1, 2, 3]`, `Seq.ramp` | 16-way SIMD-RRB tree with focus gap & packed leaves; O(1) `.reverse`/`@freeze` and O(1) `.copy` for flat elements, O(log16 m) `.split`/`.concat`/`.slice`/`.insert`/`.remove` | Rope/undo buffers, reversible sequences, front+back queues, structural sharing |
| `[T]` | `func squares (xs: [U32]): [U32] => [x * x \| x <- xs]` | Single-use traversal of a collection or producer | Stop early with `return` or `break`. For another pass, call the producer again or collect once with `iter.collect_array`. |
| `[e \| x <- xs]` | `[x * 2 \| x <- 0..n, x % 2 == 0]` | Lazy push stream that stops when its consumer stops | Fused `std/iter` pipelines without intermediate buffers (`\|> iter.sum`, `\|> iter.collect_array`) |
| `*T` | `@freeze x` | O(1) frozen shared handle | Immutable lookup tables, snapshots shared freely across scopes or closures |

Prefer `%[T]` when you only push and scan sequentially, especially for sum types (`for ev in events: case ev of ...` fuses tag scanning and skips runs in 16-byte SIMD) and wide records where loops only read a subset of fields (SoA). Prefer `~[T]` when you need cheap `.copy`, `.reverse`, `.split`, `.concat`, or front edits:

```squid
type Event is data = $Hit U32 | $Heal U32 | $Miss

func net_damage (raw: #[U32]): U32 =>
  let events: %[Event] = %[
    if x == 0 then $Miss else if (x & 1) == 0 then $Hit x else $Heal x
    | x <- raw
  ]
  let total: U32 = 0
  for ev in events:
    case ev of
      $Hit dmg =>
        total := self + dmg
      $Heal _ => ()
      $Miss => ()
  return total

func mirror_middle (n: U32): U32 =>
  if n < 3:
    return 0
  let seq = Seq.ramp 0 1 n
  let reversed = seq.reverse_range 1 (n - 1)
  let last = n - 2
  if 1 < reversed.length and last < reversed.length:
    return reversed[1] + reversed[last]
  return 0

io main (): U32 => net_damage #[0, 4, 3, 6] + mirror_middle 8
```

### Choosing a stream or a loop

- Use a comprehension for one output per matching input. Write
  `[value | value <- values, value > 0]` and let the consumer decide
  whether to collect, sum or stop at the first match.
- Use `produce:` when the next item depends on state. In
  [iter.unfold](std/iter.sq), `yield item` replaces a call to the consumer,
  an accumulator update and a stop check. A consumer that stops also
  prevents the next effectful call. Put required cleanup outside the producer.
- Take `[T]` to consume once, `&[T]` to look back or make another pass,
  and `own #[T]` to reuse a caller's output buffer. A named stream is
  spent after one traversal. Renaming it or capturing it moves that one
  traversal. Build a fresh stream inside a reusable callback. A collection
  passed as a stream stays usable.
- Pass the input directly to a consumer. `iter.sum xs` works for an array,
  a borrowed slice, a range or a producer. To sum the borrowed windows of
  an array, write `iter.windows 3 xs |> iter.map iter.sum`.
- Keep a direct loop when the loop itself is the only consumer and it
  updates several related fields. Use an effect when a caller must supply
  policy, such as what to do on a failed operation.

Use `yield @copy item` when the consumer needs an independent value and
the producer still needs the original. For example, `iter.successors`
uses the original to compute the next item only if the consumer continues.
For U32 the [pipeline benchmark](benchmarks/iterators/pipelines.sq) compiles
to the same loop with or without the copy. Arrays still need real storage.

When collecting arrays, choose where to copy. `iter.collect_array` owns
the outer array and can share rows with the input. Copy one row with
`row.copy`, an existing array of rows with `rows.copy`, or a stream of
rows with `#[row.copy | row <- source]`. Each copied row is independent.
Views inside a row still borrow their original storage.
When building rows from scratch, `yield #[i, i + 1]` inside
[`produce collect:`](compiler-goose/tests/fixtures/producer_rows.sq) gives
the caller a writable row without a second allocation.
In a scoped consumer, a stored step must also be safe when called on its
own. For writable rows use [a fold that copies each row](compiler-goose/tests/fixtures/owned_callbacks/main.sq).

## 2. Zero-Copy Ownership, `own`, and In-Place Updates

- **Borrow by default.** An unannotated parameter (`func sum (xs: #[U32])`) borrows with zero copies and leaves ownership with the caller.
- **Take `own` to update and return in place.** Use `xs: own #[T]` (or `state: own State` for records/structs holding fixed `#[N; T]` or dynamic arrays) and evolve in place with `:=` (`xs := self.push v`, `xs := self.store_u8x16 i v`, `xs[i] := self * factor`, `state.field := ...`) or simultaneous tuple rebinding (`(a, b) := (b, a)`, `(q, let popped) := self.pop_front`, `(visited, let added) := self.insert_new k` — with `self` bound whenever there is a single rebound target). Fixed-length `#[N; T]` and local `@array.fill N val` scratch buffers stay zero-runtime (static `.bss` up to 64 KiB in single-shot builds or stack scratch otherwise) alongside zero-copy `&CONST_LUT[..]` `.rodata` views (regardless of declaration order), local `&work[..]` views, flat records/single-constructor structs, and tuple returns `(#[N; T], U32)` from `@[inline]` helpers. Pass `--report-alloc` to inspect storage placement decisions.
- **Return the updated owner first.** An operation that updates a collection and also reports something returns `(updated_owner, observation)`, as in `(q, let popped) := self.pop_front` or `(pool, let handle) := self.alloc value`. It returns the owner on failure too, so callers rebind first and check the observation next.
- **Make timeline splits explicit.**
  - `x.copy` copies owned storage recursively. For `~[T]` with flat elements, it shares the tree until an edit and costs O(1).
  - `@freeze x` — O(1) immutable `*T` shared across scopes and closures.
  - `fork x:` — O(edits) speculative update block that rolls back `x` automatically on exit (pure only; no `Foreign` effects inside `fork`).
  - `region:` — O(1) deterministic scratch arena block that rewinds all local scratch allocations on exit (and promotes/detaches an owned returned array), while statically rejecting escaping views, references, closures, or frozen handles.
  - Large local arrays automatically spill from the bounded bump stack to the power-of-two heap when the stack budget fills, and are reclaimed automatically on scope/region exit without manual `--stack-mb` tuning.

```squid
func scale_and_append (xs: own #[F32]) -> (factor: F32) -> (extra: F32): #[F32] =>
  for i in 0 .. xs.length:
    xs[i] := self * factor
  xs := self.push extra
  return xs

func preview_first (xs: own #[F32]): (F32, F32) =>
  if xs.length == 0:
    return (0.0, 0.0)
  let speculated: F32 = 0.0
  fork xs:
    xs[0] := self + 10.0
    speculated := xs[0]
  // `xs` is rolled back automatically after `fork` exits.
  return (speculated, xs[0])

io main (): F32 =>
  let values = scale_and_append #[2.0, 4.0] 3.0 9.0
  let (tried, kept) = preview_first values
  return tried + kept
```

## 3. Flat Control Flow & Exhaustive Patterns

- **Use `else if cond:` and single-line clauses** to keep branching flat without nesting: `if x == 0: return 0`, `else if x < 10: return 1`, `else let $Just v = opt: return v`, `else: return 2`.
- **Use `while cond:` / `while let pat = expr:` for condition- and pattern-driven loops** (and `while[label] cond:` / `while[label] let pat = expr:` / `for[label] ...:` with `break[label]` and `continue[label]` for clean multi-level exits). Any outer local rebound with `:=` carries across iterations purely, and the bounds prover understands `while` guards like `while n - i >= 16:` and inductive carry bounds.
- **Use `let <pattern> = expr else:` for early exits** instead of deeply nested `case` blocks. The `else:` branch must exit (`return`, `break`, `continue`, or `@panic`) and can be written inline (`let $Just v = opt else: return 0`).
- **Use `return[name] value`** to exit an enclosing active named function across inlineable helpers/callbacks, and `return value` inside `do:` blocks to scope local setup inside an expression without introducing a helper function.
- **Use `if let` when only the matching branch matters.**
- **Match multiple values at once with `case a, b of`** instead of nested `case` or tuple allocations.
- **Destructure arrays, packed arrays, and sequences with `[...]` patterns.** Use `[]`, `[a, b]`, `[first, ...]`, `[..., last]`, and `[first, ...rest]` directly in `case`, `let`, `if let`, and `while let` (`...rest` binds zero-copy `&[T]` on arrays, CoW `~[T]` on sequences, and anonymous `...` only on `%[T]`; literal `#[N; T]` supports irrefutable `let [x, y] = pair`).
- **Use single-expression `func x => expr`** for one-liners and block-bodied `func x =>` with explicit `return` for multi-step logic.

```squid
type Mode is data = $Fast | $Safe

func pick_limit (mode: Mode) -> (opt: Maybe U32): U32 =>
  let $Just cap = opt else: return 0
  return case mode, cap > 100 of
    $Fast, true => 100
    $Fast, false => cap
    $Safe, _ => cap / 2

func bounded_step (xs: #[U32]) -> (idx: U32): U32 =>
  let found = do:
    if let $Just v = xs.get idx: return v + 1
    return 0
  return found

func find_first_gt (xs: &[U32]) -> (limit: U32): U32 =>
  let i = 0u32
  while i < xs.length:
    if xs[i] > limit: return xs[i]
    else if xs[i] == 0: i := self + 1
    else: i := self + 1
  return 0

func split_ends (sq: ~[U32]) -> (pair: #[2; U32]): U32 =>
  let [px, py] = pair
  let ends = case sq of
    [] => 0
    [only] => only
    [head, ...mid, tail] => head + tail + mid.length
  return px + py + ends

io main (): U32 =>
  let a = pick_limit $Fast ($Just 140)
  let b = bounded_step #[10, 20] 1
  let c = split_ends ~[3, 4, 5, 6] #[1, 2]
  let d = find_first_gt #[1, 0, 9, 4] 5
  return a + b + c + d
```

## 4. High-Throughput SIMD, Deterministic Parallelism & Scaling Primitives

- **Vectorize pure elementwise maps with `@spark`.** `@spark #[expr | i <- 0 .. n]` compiles to 4-wide Wasm `v128` SIMD (and reuses uniquely owned buffers in place when assigned back).
- **Scale across CPU cores with `@par_spark` and `@par_reduce`.** `@par_spark #[expr | i <- 0 .. n]` and `@par_reduce init combine #[expr | i <- 0 .. n]` outline pure parallel chunk workers over native OS threads (`SQUID_THREADS=N`) with deterministic fixed-chunk reduction order (bit-exact across thread counts, even for `F32`/`F64`). Captures must be shareable (`*T`, `&[T]`, or scalars — non-frozen owned containers are statically rejected with `PARALLEL_MUTABLE_CAPTURE`).
- **Stream host buffers zero-copy with `&[T]`.** Entrypoints taking `buf: &[U8]` (or `&[U32]`, `&[F32]`, `&[F64]`, `(meta, &[T])`) read directly from read-only host memory (`squid:host_ro`, memory 1) without copying through the transport bank.
- **Avoid intermediate collections.** Use bare stream comprehensions `[expr | x <- xs, guard]` and `std/iter` push `Stream` (`from_view` -> `filter` -> `map` -> `fold`) for single-pass pipelines, `std/ring` (`Pow2`, `Ring a`) for branch-free masked circular buffers, `std/pool` (`Pool a`, `Handle a`) for generational dense-sparse handles, and `@[inline]`/`@[cold]`/`@[noinline]` to guide inlining and cold-code placement (preserved through both `squidc` and Binaryen `--wasm-opt=O4`).
- **Write direct `for v in xs:` reductions.** `for v in xs: acc := self + v` automatically lowers to 16-wide `v128` SIMD for `U32`/`I32`, 8-wide `v128` for `U64`/`I64`, and exact IEEE-754 left-to-right 4× unrolled loops for `F32`/`F64` across `#[T]`, `%[T]`, and `~[T]`.
- **Pre-reserve or use counted range-push loops.** `for i in 0 .. n: out := self.push (a * i + b)` pre-reserves once and fills via SIMD without repeated growth checks; for conditional pushes, start with `Array.with_capacity n`.
- **Use `std/simd` and method-style SIMD/LE loads & stores for byte-level / 16-bit kernels.** Build constant tables with `simd.u8x16 #[...]` / `simd.u16x8 #[...]` / `simd.i16x8 #[...]` and constant `*_splat` (all folded to `v128.const`, staying zero-spill across `@[inline]` returns), or borrow larger module constants zero-copy via `&CONST_LUT[..]`. Combine `u8_*` / `i8_*` (`i8_lt`/`gt`/`le`/`ge`, `i8_any_*`) / `u16_*` arithmetic, bitwise, comparisons, `any_*` / `all_true` predicates, `u8_extract` / `u16_extract`, multi-byte slides (`u8_slide_right_{1,2,4,8}`, `u8_slide_left_{1,2,4,8}`), `(simd.u8_shr k v) & const_mask` (fused to `i16x8.shr_u`), `u32_extadd_pairwise_u16`, `i32_dot_i16`, `u8_bitmask` / `u16_bitmask` / `u32_bitmask`, and `simd.u8x16_slice_u64`/`u32`. Read/write unaligned chunks directly via `buf.load_u8x16 i`, `buf := self.store_u8x16 i v`, `buf.load_u32_le i`, `buf := self.store_u32_le i w`, `buf.load_u64_le i`, `buf := self.store_u64_le i w` (on `Array`, `View`, and `SizedArray`, or `bytes.write_u32_le`/`write_u64_le`). Scan chunks with `while n - i >= 16:`, `while ck + 64 <= p:` (with constant/owner-length `p` bounds), or runtime guards `if p <= CONST:` so all chunk bounds checks are elided statically, and use `.trailing_zeros`/`.leading_zeros`/`.count_ones` and mixed-width shifts (`x << shift_u32`) on every integer width.
- **Use domain-typed fixed arrays (`#[256; 0..4096]`)** when storing bounded indices into another fixed table (`#[4096; U64]`): the element domain propagates into `adj[cur[i]]` without manual `& mask` checks.
- **Keep `#kernel` and `#process` pure.** Exported compute kernels and stateful processes cannot perform unhandled effects; pass flat arrays or scalars across the host boundary.

```squid
func saxpy (a: F32) -> (xs: #[F32]) -> (ys: #[F32]): #[F32] =>
  if ys.length < xs.length:
    return #[]
  return @spark #[a * xs[i] + ys[i] | i <- 0 .. xs.length]

func sum_f32 (xs: #[F32]): F32 =>
  let acc: F32 = 0.0
  for x in xs:
    acc := self + x
  return acc

func build_ramp (n: U32): #[U32] =>
  let out: #[U32] = Array.with_capacity n
  for i in 0 .. n:
    out := self.push (i * 3 + 1)
  return out

#kernel func checksum_row (n: U32): U32 =>
  let xs = build_ramp n
  let total: U32 = 0
  for x in xs:
    total := self + x
  return total

io main (): F32 => sum_f32 (saxpy 2.0 #[1.0, 2.0, 3.0, 4.0] #[0.5, 0.5, 0.5, 0.5])
```

## 5. Pipelines, Custom Operators & Backtick Infix

- **Chain left-to-right transformations with `|>`, `>>>`/`<<<`, and operator sections.** Application binds tighter than `|>`, `f >>> g` composes functions left-to-right (`g <<< f` right-to-left), and sections like `(+ 1)`, `(== ',')`, or `(10 -)` avoid boilerplate lambdas.
- **Name custom operators in parentheses** (`func (++) a -> b => ...`) and pass any operator as a first-class function (`(+)`, `(*)`).
- **Use backticks to apply any 2-argument function infix** (``x `F32.min` y``, ``xs `concat_u32` ys``). Backtick infix binds at precedence `80` (tighter than `**`, looser than function application) and is left-associative.
- **Rely on whole-program lambda-set specialization (LSS) for first-class functions.** Module-`const` partial applications (`const scale = mul 2`), function-bearing records/tuples (`Codec`, `Consumer`, policy structs), small `if`/`case` function joins (`2..=8`), function arrays, `@freeze` closures, and polymorphic higher-order functions devirtualize automatically to direct calls/inlines or compact branch chains with zero `call_indirect`. Write multi-argument functions with `func a -> b -> c =>` rather than deeply nested `func a => func b =>` chains so closures stay within the 4-capture specialization cap.

```squid
func (+*) (a: U32) -> (b: U32): U32 => a * b + 1

func clamp_hi (x: U32) -> (hi: U32): U32 => if x > hi then hi else x

func fold_u32 (combine: U32 -> U32 -> U32) -> (init: U32) -> (xs: #[U32]): U32 =>
  let acc = init
  for x in xs:
    acc := combine self x
  return acc

func transform (xs: #[U32]): U32 =>
  return xs
    |> fold_u32 (+) 0
    |> (func total => (total `clamp_hi` 50) +* 2)

io main (): U32 => transform #[10, 20, 30]
```

## 6. Composable Effects & Deterministic Testing

An effect describes what a function can ask for. A handler decides how to
answer. Here `sample_twice` asks for the time twice and records the difference
plus a bias. The clock supplies the same two ticks on every run. The log
returns a second result without changing `sample_twice`.

```squid
type Clock is effect = { now: Unit -> U32 }
type Log is effect = { record: U32 -> Unit }

func sample_twice (bias: U32): U32 !{ Clock, Log } =>
  use t0 <- Clock.now ()
  use t1 <- Clock.now ()
  let diff = t1 - t0 + bias
  use Log.record diff
  return diff

const clock: Clock = handler:
  let tick = 100u32
  func now () =>
    tick := self + 16
    return tick

const log: Log = handler run:
  let logged = 0u32
  func record v => logged := self + v
  try:
    use result <- run ()
    return (result, logged)

io main (): U32 =>
  let env = layer clock log
  let (result, logged) = (sample_twice.handle env).run 4
  return result + logged
```

The clock reads 116 and 132. With a bias of 4 the function returns 20.
The log also records 20, so the caller receives `(20, 20)` and `main` returns 40.

- `handler:` runs the computation once and passes its result through.
- `handler run:` names the computation. Start `try:` with `use value <- run ()`
  and return the result you want the caller to see. Each installation gets
  fresh state.
- `catch error:` can recover a typed `abort error`. Without it the abort
  propagates. A returned `$Err` is an ordinary value.
- `finally:` runs after success, recovery or a propagating abort. It can
  appear on its own. Cleanup returns Unit and must handle its own aborts.
  A panic or Wasm trap bypasses this mechanism.

Try `squid run examples/effects.sq run 2` for a purchase or change the cost
to `8` to see the handler recover a refused payment.

A stream sends items to a consumer. An effect asks a handler for a reply.
They can share a consumer. For example, `log.with_consumer $log.Info
(consume.count ()) work` returns the result of `work` alongside the number
of accepted entries. If a consumer stops early, logging stops feeding it
and the application keeps running.

- **Batch independent work with `use r <~ expr`.** Sibling `<~` items cannot reference each other (`DEPENDENT_LAZY_USE`) and resolve together at the first demand barrier: pure non-allocating batches run concurrently across CPU threads (`squid:par`), host `Sys`-backed capability calls (`fs.read_string`, `net.http_get`, `time.Clock.*`, `sys_wire.call`, including inside `do try:`) execute in one concurrent `SSYS1` `OP_BATCH` round-trip, and local/stateful handlers (like `MemoryFs`) transparently fall back to deterministic source order.

## 7. Comptime Reflection Without Macros

- **Attach typed `@[...]` tags to fields** and iterate `#fields T` or `#variants T` with `#for` / `#if`.
- **Read and update reflected fields with `val.(field)` and `val.(field) := expr`**; construct records in expression position with `#for field in #fields T: ... return value`.
- **Use `is opaque`** on data types whose layout must stay hidden outside their defining module—`#fields` and `#variants` automatically respect `is opaque` encapsulation.

```squid
type Skip is data = $Skip
type Weight is data = $Weight U32

type Stats is data = $Stats {
  @[$Weight 2] hp: U32 = 10,
  @[$Weight 3] mp: U32 = 5,
  @[$Skip] scratch: U32 = 99,
}

func weighted_sum (value: t): U32 =>
  let total: U32 = 0
  #for field in #fields t:
    #if not (field.has_tag $Skip):
      total := self + value.(field) * field.tag $Weight
  return total

io main (): U32 => weighted_sum ($Stats {})
```

## 8. Error Handling & Anti-Patterns

- **Use `Maybe a`** when absence is ordinary and needs no reason; **use `Result [a, e]`** when callers need a typed error reason; reserve `@panic` for unrecoverable invariant bugs.
- **Chain fallible steps flatly** with `do try:` (`use v <- fallible` using `return[do]` with zero allocation), `let $Ok v = ... else: return $Err ...`, `Result.map`, `Result.bind`, and `Result.unwrap_or`.
- **Use symmetric `$"..."` templates** for both string interpolation (`$"row {r}: {val}"`) and zero-boilerplate string/view pattern matching (`$"{left}->{right}"`).

```squid
func checked_div (a: U32) -> (b: U32): Result [U32, U32] =>
  if b == 0:
    return $Err 1
  return $Ok (a / b)

func ratio_plus_one (a: U32) -> (b: U32): Result [U32, U32] =>
  let $Ok q = checked_div a b else:
    return $Err 1
  return $Ok (q + 1)

io main (): U32 =>
  let chained = Result.bind (checked_div 42 2) (func q => ratio_plus_one q 3)
  return Result.unwrap_or 0 chained
```

| Prefer | Avoid | Why |
|---|---|---|
| `let $Just v = opt else: return 0` | Nested `case` pyramids | Keeps the happy path flat |
| `while cond:` / `while let pat = expr:` + `break[lbl]` | `for ever:` + manual guard + sentinel flags | Clear termination condition, pattern binding, labeled multi-level exits, and inductive bounds proofs |
| `if a: ... else b: ... else: ...` | Deeply nested `if`/`else` chains | Flat conditional branches with single-line clause support |
| `simd.u8x16`/`u16x8`/`i16x8 #[...]` + `u8_*`/`u16_*` + `simd.store_*` | Manual lane-by-lane splat/replace chains | Folds to `v128.const`, stays zero-spill across `@[inline]` returns, and updates fixed arrays in place |
| `do try:` + `use v <- expr` / `let $Just v = opt else: return 0` | Nested `case` pyramids | Zero-overhead early propagation via `return[do]` and flat happy paths |
| `#[N; 0..M]` domain-typed index arrays | Manual `& (M - 1)` masks on every lookup | Static element-range proofs eliminate redundant downstream bounds checks |
| `xs := self.push v` / `xs[i] := self + 1` | Rebuilding arrays in a loop | Updates uniquely owned storage in place with zero copies |
| `[x * x \| x <- 0..n, x % 2 == 0] \|> iter.sum` | Materializing temporary `#[...]` arrays just to fold/reduce | Bare stream comprehensions support early stop without a temporary array |
| `@[cold]` / `@[noinline]` + `--wasm-opt=O4` + `--report-alloc` | Letting rare fallback loops bloat hot functions or guessing `.bss` vs heap | Keeps cold paths out-of-line through Binaryen and verifies static `.bss` / `.rodata` views |
| `let snap = xs.copy` only when needed | Defensive `.copy` on every call | Unannotated parameters already borrow zero-copy |
| `%[Event]` for append-and-scan streams | `#[Event]` when random indexing is unused | Enables dense U8 tag streams, SoA columns, and SIMD tag-run skipping |
| `~[T]` for frequent reverse/split/front ops | Copying `#[T]` on every front edit | O(1) `.reverse` and O(log16 m) `.split`/`.concat` |
| `@freeze table` (`*#[T]`) for shared read tables | Passing copies of static tables | O(1) immutable handle shared across scopes and `@par_spark` workers |
| `region:` around loop-local temporary scratch | Letting per-iteration scratch accumulate | O(1) deterministic rewind with compile-time escape checking |
| `@par_spark` / `@par_reduce` over `*T` / `&[T]` | Manual thread partitioning | Deterministic fixed-chunk parallel scaling with zero data races |
| `use x <~ expr` for independent I/O or pure fan-out | Sequential `use x <- ...` chains with no data dependency | Statically verifies independence (`DEPENDENT_LAZY_USE`), batches host `Sys` effects into one concurrent `OP_BATCH`, and parallelizes pure non-allocating work across threads |
| `std/iter`, `std/ring`, `std/pool` | Ad-hoc intermediate arrays / modulo queues | Single-use streams, power-of-two masked rings, dense generational handles |
| ``x `F32.min` y`` or `|>` chains | Deeply nested right-leaning parens | Clear left-to-right data flow |
| Small `handler`s composed with `layer` | Monolithic effect records | Easier deterministic testing and local reuse |
| Module-`const` partials, function records, & small closure joins (`<= 8`) | Hand-rolled integer dispatch enums | Whole-program lambda-set specialization (LSS) emits direct calls/branches with zero `call_indirect` |
| Multi-parameter `func a -> b -> c =>` | Deeply nested `func a => func b =>` (`> 4` captures) | Keeps arity flat and within LSS's 4-capture closure specialization cap |
