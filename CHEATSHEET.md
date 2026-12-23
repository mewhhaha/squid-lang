# Squid Cheatsheet

Quick, version-matched reference for humans and coding agents. Run `squid guide --cheatsheet` to print this file, `squid guide --idioms` for idiomatic patterns, `squid guide --list` for focused topics, or `squid explain <CODE>` for any compiler error.

## 1. Top 10 Rules (Avoid Common Mistakes)

| Don't write | Write instead | Why |
|---|---|---|
| `fn add(a, b) -> U32 { ... }` | `func add (a: U32) -> (b: U32): U32 =>` | `func`, curried `->`, return after `:`, indented suite after `=>` |
| `[1, 2, 3]` (as array literal) | `#[1, 2, 3]` | Collection literals use `#[...]`, `%[...]`, `~[...]`; bare `[expr \| x <- xs]` is a lazy stream comprehension (`std/iter`), and `[...]` in patterns destructures collections |
| `type Opt = Some U32 \| Nothing` | `type Opt is data = $Just U32 \| $Nothing` | Data types need `is data` and `$` constructors |
| `Some 1`, `None` | `$Just 1`, `$Nothing` | Constructors always require `$`; prelude option is `$Just` / `$Nothing` |
| `a && b`, `a \|\| b`, `!a` | `a and b`, `a or b`, `not a` | Word boolean operators |
| `xs.len` | `xs.length` | Array length property is `.length` |
| `mut x = 1` / `var x = 1` | `let x = 1` then `x := 2` | Local evolution uses `:=` (`x := self + 1`, `(a, b) := (b, a)`, `(q, let item) := self.pop_front`) |
| `1 + 2.0` | `@u32.to_f32 1 + 2.0` | No implicit `U32` / `F32` conversion |
| `let t = Clock.now ()` | `use t <- Clock.now ()` | Effects require `use <-` and `handler` + `.handle ... .run` / `@handle` |
| Updating a borrowed param | `func f (xs: own #[U32]): #[U32] =>` | Mark parameter `own` or copy via `let local = xs.copy` |

## 2. Scalars & Built-in Types

- `Unit` (`()`), `Bool` (`true`, `false`), `U8`, `I8`, `U16`, `I16`, `U32`, `I32`, `U64`, `I64`, `F32`, `F64`.
- Integer/float suffixes (optional `_`): `42u8`, `-12i8`, `1000u16`, `-500i16`, `100u32`, `-42i32`, `100u64`, `-9223372036854775808i64`, `1f32`, `1.5f64`. Unsuffixed integer defaults to `U32`, unsuffixed float defaults to `F32`.
- Integer bit-ops & shifts: `.trailing_zeros`, `.leading_zeros`, and `.count_ones` work across **all** integer types (`U8`, `I8`, `U16`, `I16`, `U32`, `I32`, `U64`, `I64`, returning `U32`). Bitwise shifts `<<` and `>>` accept a `U32` shift amount on every integer width (`val_u64 << shift_u32`, `byte >> 4u32`) as well as same-width shifts.
- Bitfields: `@[packed]` (or `@[packed(U8|U16|U32|U64)]`) packs single-constructor records with `Bool`, integer, enum, and range-typed (`0..=15`) fields into a single machine word with zero runtime overhead.
- Refined integer & length types: integer ranges & open-ended domains (`0..=255`, `1..`, `0..`), bounded indices (`0..<n` / `Index n`), symbolic array length arithmetic (`#[n + 1; T]`, `#[a + b; T]`), and non-empty / min-length arrays (`#[1..; T]`, `#[k..; T]`).
- Char literals (`'a'`, `'\n'`, `'\x1b'`, `'é'`) type-check to `U8` (default if `<= 255`) or `U32` (any Unicode scalar), and work in `case` patterns.
- Byte-string literals (`b"hello\r\n\x00"`) have type `#[U8]` (see `std/bytes`).
- Negative arguments need parens: `F32.abs (-2.0)`.
- Arrays: `#[T]` (equivalent to `Array T`), fixed-length `#[n; T]`, non-empty `#[1..; T]`, borrowed read-only view `&[T]` / `&[n; T]`, frozen shared handle `*T` (via `@freeze x`). Pre-size with `Array.with_capacity`, `Array.reserve`, bulk append with `Array.extend` / `Array.extend_view`.
- Packed sequential arrays: `%[T]` (`Packed T`, constructed with `%[1, 2]`, `%[x * 2 | x <- xs]`, `%[a, ...xs]`) — non-indexable dense sequential storage (split-stream sums with fused `for`+`case`, SoA record/tuple columns, flat scalar cursors). Supports `.length`, `.is_empty`, `.push`, `.pop`, `.reserve`, `.extend`, `.copy`, `@freeze` (`*%[T]`), `.to_array`, and `Array.to_packed`.
- Sequences: `~[T]` (`Seq T`, constructed with `~[1, 2]`, `~[x * 2 | x <- xs]`, `~[a, ...xs]`, `Seq.repeat`, `Seq.ramp`, `Seq.from_frozen_array`) — reversible generative 16-way SIMD-RRB sequence with focus gap and packed leaves. Supports `s[i]`, `s[i] := v`, `.push`, `.pop`, `.push_front`, `.pop_front`, `.insert`, `.remove`, `O(1)` `.reverse`/`.copy`/`@freeze` (`*~[T]`), `O(log_16 m)` `.split`/`.concat`/`.slice`/`.reverse_range`, `.to_array`, and `.to_packed`.
- Strings, Templates & Text: `String` (`type String is opaque = #[U8]`, UTF-8 bytes; see `std/string`) is the default type of `"..."` string literals. Template strings `$"..."` (no space after `$`) work symmetrically for interpolation (`$"hello {name}, {a + b}"`) and pattern matching (`$"{left}->{right}"`, `$"*{n}"`) across `String`, `StringView`, `Text`, and `&[U8]` (`{{`/`}}` escape literal braces). `Text` (`#[U32]` Unicode scalar values; see `std/text`) remains available and `"..."` literals unify contextually with `String`, `Text`, or literal string domains (`"red" | "green"`).
- Traits, derives & operators: `@[derive(Eq, Hash, Ord, Codec)]` generates structural implementations for `std/equality`, `std/hash`, `std/ord`, and `std/codec`. Read-only traits lift automatically across `*T`, `#[n; T]`, `#[k..; T]`, `&[n; T]`, `0..<n`, and integer domains (while producer/owning traits like `Default` and `Codec` refuse unsafe lifting). Mixed-operand operators support right-operand fallback (`2.0 * v` via `Vec2.rmul`) and multi-parameter `std/ops` traits (`Add`/`Sub`/`Mul`/`Div`/`Rem` with `{ output }`).
- Receiver methods: `@[receiver(dq)] pub func push (value: a) -> (dq: own Deque a): Deque a => ...` also declares `Deque.push`, so `push 3 dq` and `dq.push 3` both work.
- Flow narrowing & type guards: `if` / `and` / `or` / `not` narrow local bindings, record paths (`p.x`), sum variants (`$Just`, `$Ok`), and cross-function predicate helpers.
- Standard modules: batteries-included `std/` spanning core traits (`prelude`, `ops`, `equality`, `hash`, `ord`, `default`, `convert`, `functor`, `codec`, `char`), collections (`array`, `iter`, `consume`, `map`, `set`, `btree`, `dsu`, `deque`, `heap`, `ring`, `pool`, `bitset`, `rolling`, `summary`, `memo`), algorithms (`sort`, `graph`, `grid`), numerics/SIMD (`math`, `vector`, `linalg`, `bigint`, `word`, `simd`), text/data (`string`, `text`, `bytes`, `fmt`, `json`, `regex`, `csv`, `encoding`, `compress`), utilities (`rand`, `crypto`, `datetime`, `path`, `args`, `test`), and host-capability effects (`io`, `fs`, `time`, `env`, `net`, `log`, `runtime`, `kernel`, `process`, `flat`). See `std/README.md`.
- Single-use streams. `func squares (xs: [U32]): [U32] => [x * x | x <- xs]` accepts an array, view or stream. Traverse a named stream once. A second read on the same path reports `spent_value`. Use `produce:` with `yield x` for branching producers. Returning from a consumer loop stops the producer.
- Combine consumers with `consume.all (consume.first (), consume.sum ())` and pass the pair to `iter.reduce`. Add more consumers to the tuple for more results in the same pass. See `squid guide streams`.
- Lazy stream comprehensions. Bare `[expr | x <- xs, guard]` produces a zero-allocation push stream directly (equivalent to `iter.stream [expr | ...]`), ready for pipelines (`[x * x | x <- 0..n, x % 2 == 0] |> iter.sum`) or collecting into `#[...]` / `%[...]` / `~[...]`.
- Explicit SIMD (`std/simd`) & unaligned byte/SIMD methods: `U32x4`, `I32x4`, `F32x4`, `U64x2`, `I64x2`, `F64x2`, `U16x8`, `I16x8`, `U8x16`, `I8x16`; constant `v128.const` constructors (`simd.u8x16 #[...]`, `simd.u16x8 #[...]`, `simd.i16x8 #[...]`, constant `*_splat`), full `u8_*`/`i8_*`/`u16_*` arithmetic/bitwise/comparison/predicate (`i8_lt`/`gt`/`le`/`ge`, `i8_any_*`, `any_*`, `all_true`), lane extraction (`u8_extract`/`u16_extract`), multi-byte slides (`u8_slide_right_{1,2,4,8}`, `u8_slide_left_{1,2,4,8}`), `(u8_shr k x) & const_mask` -> `i16x8.shr_u` fusion, `u16_extadd_pairwise`/`u32_extadd_pairwise_u16`, `i32_dot_i16`, `u8_bitmask`/`u16_bitmask`/`u32_bitmask`, `u8x16_slice_u64`/`u32`, unaligned `bytes.write_u32_le`/`write_u64_le` & `simd.store_u32_le`/`store_u64_le`, and method-style `buf.load_u8x16`/`buf.store_u8x16`/`buf.load_u32_le`/`buf.store_u32_le`/`buf.load_u64_le`/`buf.store_u64_le` on `Array`, `View`, and `SizedArray` (preserving zero-spill `v128` across `@[inline]` returns).
- Compiler attributes: `@[inline]` (prioritize inlining on small helpers), `@[cold]`, and `@[noinline]` (prevent inlining and de-prioritize cold/error paths via `squid:cold`, preserved across both `squidc` and Binaryen `wasm-opt`).
- Wide 64×64->128 multiply: `U64.mul_wide a b` returns `(lo, hi)` as `(U64, U64)`.

## 3. Functions, Control Flow & Patterns

```squid
// Single-expression (implicit return)
func add (a: U32) -> (b: U32): U32 => a + b

// Block-bodied with `else if cond:` and single-line clauses
func classify (x: U32): U32 =>
  if x == 0: return 0
  else if x < 10: return x * 2
  else: return x + 10

// Entry point with `for`, `while`, and labeled `break[label]`
io main (): U32 =>
  let sum = 0u32
  for i in 0 .. 10:
    sum := self + i
  let r = 0u32
  while[outer] r < 4:
    let c = 0u32
    while c < 4:
      if r + c == 3: break[outer]
      sum := self + 1
      c := self + 1
    r := self + 1
  return sum + classify 5
```

- Application is curried and left-associative: `add 1 2` means `(add 1) 2`.
- Conditionals chain with `if cond:`, `if let pat = expr:`, `else if cond:`, `else let pat = expr:`, and `else:`. Every branch header (`if`, `if let`, `else if cond:`, `else let`, `else:`, `let pat = expr else:`, `while`, and `while let`) accepts either an indented suite or a single statement on the same line after `:` (`if n == 0: return 0`, `while i < n: i := self + 1`, `while let $Just x = next_item i: i := self + x`).
- Loops: `for i in a..b:`, `for pat in xs:`, `for ever:`, pure rebinding-carried `while cond:`, and pattern-matching `while let pat = expr:`. Attach `[label]` immediately after `for` or `while` with no space (`for[outer]`, `while[scan]`, `while[scan] let $Just v = ...`) and jump directly with `break[label]` or `continue[label]`. `return value` exits the nearest result scope (`func`, `do:`, `fork`, `region:`); `return[name] value` exits an enclosing active named function across inlineable helpers, and `return[do] value` exits the enclosing `do` block.
- Custom operators, composition & sections: operators are ordinary functions named in parentheses (`func (++) a -> b => ...`, `import { (++) } from "./ops"`, `fold (+) 0 xs`) with lexical precedence (`|>`/`<|` 5, `or` 20, `and` 25, `= ! < >` 30, `|` 40, `^` 45, `&` 50, `<< >> >>> <<<` 55, `+ - ~ ?` 60, `* / %` 70, `**` 75). Compose functions with `f >>> g` (left-to-right) or `g <<< f` (right-to-left), write operator sections (`(+ 1)`, `(== ',')`, `(10 -)`, ``(`F32.min` 10.0)``), and apply any 2-argument function infix in backticks (``x `F32.min` y``, ``xs `Array.concat` ys``) at precedence `80` (left-associative). Standard operators live in `std/prelude.sq` using `@type.call` and `@pipe`.
- Tuples use parens: `let (x, y) = pair`.
- Indented `do:` blocks yield via `return value` (and `do try:` propagates `Maybe`/`Result` via `use v <- fallible` + `return[do]` with zero allocation); `region:` blocks return via `return value` (or fall through as `Unit`) and deterministically rewind all local scratch allocations in `O(1)` on exit while statically rejecting escaping views, references, closures, or frozen handles.
- Pattern matching must be exhaustive. Collection patterns `[...]` destructure `#[T]` (`#[n; T]`, `&[T]`, `*#[T]`), `%[T]` (`*%[T]`), and `~[T]` (`*~[T]`) with prefix, optional `...` / `...rest`, and suffix:
  - `...rest` binds zero-copy `&[T]` on `#[T]`/`#[n; T]`/`&[T]`/`*#[T]` (`O(1)`), owned CoW `~[T]` on `~[T]`/`*~[T]` (`O(log_16 m)`), and is anonymous-only (`...` / `..._`) on `%[T]` (`O(1)` prefix/suffix, no hidden `O(n)` copy).
  - Literal fixed-length `#[N; T]` checks length statically and supports irrefutable `let [x, y, z] = vec3`.
- Higher-order functions, module-`const` partials, function-bearing records/tuples (`Codec`, `Consumer`), `@freeze` closures, and small `if`/`case`/array closure sets (`<= 8`) devirtualize automatically via whole-program lambda-set specialization (direct calls/inlines for singletons, branch dispatch for `2..=8`; prefer `func a -> b =>` over deeply nested `func a => func b =>` beyond 4 captures).

```squid
type Event is data = $Tick U32 | $Reset

func step (ev: Event) -> (acc: U32): U32 => case ev of
  $Tick n => acc + n
  $Reset => 0

func describe (xs: #[U32]): U32 => case xs of
  [] => 0
  [only] => only
  [first, ...rest, last] => first + last + rest.length

func unwrap_or_zero (opt: Maybe U32): U32 =>
  let $Just v = opt else:
    return 0
  return v
```

## 4. Ownership, Borrowing & In-Place Updates

- Locals owning an array (`let a = #[1, 2, 3]`) update **in place with zero copies** via `a[i] := val`, `a[i] := self + delta`, `a := self.push val` (or `a := @storage.push self val`), `a := self.truncate n`, `a := self.store_u8x16 i v`.
- Fixed-length arrays `#[N; T]` and local `@array.fill N val` scratch buffers stay zero-runtime (static `.bss` up to 64 KiB in single-shot builds or stack scratch otherwise) even alongside `&CONST[..]` zero-copy `.rodata` views (order-independent), local `&work[..]` views, `@[inline]` helpers returning `#[N; T]` or `(#[N; T], U32)`, and flat structural records/single-constructor structs. Pass `--report-alloc` to inspect storage placement. Domain-typed arrays (`#[256; 0..4096]`) propagate element bounds to downstream indexing (`adj[cur[i]]`).
- `let b = a` **borrows** `a` until `b`'s last read; updating `a` while `b` is still live fails with `[ALIASED_UPDATE]`.
  - Fix: `let b = a.copy` (explicit snapshot) or finish reading `b` before updating `a`.
- Passing `a` to an `own` parameter **moves** `a`; reading `a` afterward fails with `[SPENT_VALUE]`.
  - Fix: pass `a.copy` or use the returned value (`let a = append_one a 9`).
- An untyped parameter borrows too. `func add xs => xs.push 9` called with an array fails with `[OWN_ARGUMENT]`, because `push` takes its receiver over.
  - Fix: `func add (xs: own _) => xs.push 9`, or `xs.copy.push 9` to leave the caller's array alone.
- Non-entry functions returning storage must return a fresh value, `.copy`, or an `own` parameter (`[RESULT_NOT_OWNED]`).
- Module `const` arrays are deeply immutable; copy (`pool.copy`) before updating.

## 5. Fast SIMD (`@spark`), Shared-Memory Parallelism (`@par_spark` / `@par_reduce`) & `#kernel` / `#process`

```squid
// Auto-vectorized 4-wide Wasm v128 SIMD (must be pure)
func saxpy (a: F32) -> (xs: #[F32]) -> (ys: #[F32]): #[F32] =>
  if ys.length < xs.length:
    return #[]
  return @spark #[a * xs[i] + ys[i] | i <- 0 .. xs.length]

// Deterministic multi-core parallel map & reduction (immutable captures only: *T, &[T], scalars)
func sum_squares_par (xs: &[U32]): U32 =>
  return @par_reduce 0u32 (+) #[xs[i] * xs[i] | i <- 0u32 .. xs.length]

// Deferred independent `use <~` batch: sibling bindings cannot depend on each other
// and resolve together at the first demand barrier (multi-core for pure non-allocating
// batches, concurrent `SSYS1` `OP_BATCH` for host `Sys` effects, deterministic fallback otherwise)
func fib (n: U32): U32 =>
  if n <= 1u32:
    return n
  return fib (n - 1u32) + fib (n - 2u32)

func parallel_pair (x: U32): U32 =>
  use a <~ fib x
  use b <~ fib (x + 1u32)
  return a + b
```

## 6. Algebraic Effects & Deferred Independent Batches (`<~`)

- Use `use x <- Effect.op arg` for sequential effectful steps.
- `handler:` passes the computation’s result through. Use `handler run:` with `try:` and `use value <- run ()` to transform it. Each installation has fresh local state.
- `catch error:` recovers a typed abort. Omit it to propagate. Optional `finally:` runs on either path, returns Unit and must handle its own aborts. See `squid guide effects`.
- Use `use x <~ expr` (or `use <~ expr`) to declare **independent** batch items that resolve together at the first demand barrier (first read of a pending `<~` binding, strict `use <-`, rebind, or control-flow boundary). Referencing a sibling `<~` binding in the same batch is rejected statically with `[DEPENDENT_LAZY_USE]`. Pure non-allocating batches dispatch across threads via `squid:par`; `Sys`-backed stdlib effects (`fs`, `net`, `time`, `env`, `io`, `rand`, `crypto`, `sys_wire`) fuse into one concurrent `SSYS1` `OP_BATCH` round-trip (including inside `do try:`); local/stateful handlers fall back to deterministic source order.

```squid
type Clock is effect = { delta: Unit -> F32 }

func step (pos: F32) -> (vel: F32): F32 =>
  use dt <- Clock.delta ()
  return pos + vel * dt

io run (): F32 =>
  let clock: Clock = handler:
    func delta () => 0.01666667
  return (step 10.0).handle clock
    .run 6.0
```

## 7. CLI Commands

```sh
squid check app.sq                            # type-check with agent diagnostics
squid build app.sq build/app.wasm             # compile to Wasm ABI 8
squid build app.sq build/app.wasm --wasm-opt  # optimize via Binaryen wasm-opt (default O2; or --wasm-opt=O3|O4|Os|Oz|none)
squid build app.sq build/app.wasm --wasi --wasi-buffered-stdin --wasm-opt=O4 --report-alloc  # WASI binary + alloc report
squid build app.sq build/app.wasm --aot       # AOT-compile to a native binary via wtime-aot (--opt=fast default)
squid build app.sq build/app.wasm --aot --opt=peak # Peak throughput via wtime-aot C backend (-O3)
squid build app.sq build/app.wasm --memory64  # Emit Wasm memory64 (64-bit linear memory addressing)
squid build app.sq build/app.wasm --wasm3     # opt-in Wasm 3.0 (FMA + return_call)
squid build app.sq build/app.wasm --stack-mb 256 --heap-mb 256 --transport-mb 16  # custom memory budgets
squid run app.sq [export] [arg]               # compile and execute directly via wtime
squid run app.sq [export] [arg] --aot [--opt=peak] # compile & run cached native AOT (SQUID_THREADS=N for par_spark/par_reduce)
squid test tests/                             # run Squid test suite via wtime
squid fmt [--check] src/                      # format Squid files in place (or verify)
squid lint [--json] src/                      # run static lints and style/idiom checks
squid doc [std/] [--search q] [--out d --html]# browse, search, or generate Markdown/HTML docs
squid lsp                                     # native Language Server (diagnostics, hover, completion, fmt)
squid pkg init|add|remove|install|list|check  # manage squid.json projects & dependencies
squid exports build/app.wasm                  # inspect squid:abi exports
squid explain SPENT_VALUE                     # explain any diagnostic code
squid explain --list                          # list all diagnostic codes
squid guide                                   # full language guide
squid guide --cheatsheet                      # print this cheatsheet
squid guide --idioms                          # print idiomatic patterns (IDIOMS.md)
squid guide --list                            # list focused guide topics
squid guide ownership                         # print a single focused topic
```
