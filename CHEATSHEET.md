# Squid vNext Cheatsheet

Quick, version-matched reference for humans and coding agents. Run `squid guide --cheatsheet` to print this file, `squid guide --idioms` for idiomatic patterns, `squid guide --list` for focused topics, or `squid explain <CODE>` for any compiler error.

## 1. Top 10 Rules (Avoid Common Mistakes)

| Don't write | Write instead | Why |
|---|---|---|
| `fn add(a, b) -> U32 { ... }` | `func add (a: U32) -> (b: U32): U32 =>` | `func`, curried `->`, return after `:`, indented suite after `=>` |
| `[1, 2, 3]` (as expression) | `#[1, 2, 3]` | Collection literals use `#[...]`, `%[...]`, `~[...]`; bare `[...]` is for destructuring patterns |
| `type Opt = Some U32 \| Nothing` | `type Opt is data = $Just U32 \| $Nothing` | Data types need `is data` and `$` constructors |
| `Some 1`, `None` | `$Just 1`, `$Nothing` | Constructors always require `$`; prelude option is `$Just` / `$Nothing` |
| `a && b`, `a \|\| b`, `!a` | `a and b`, `a or b`, `not a` | Word boolean operators |
| `xs.len` | `xs.length` | Array length property is `.length` |
| `mut x = 1` / `var x = 1` | `let x = 1` then `x := 2` | Local rebinding uses `:=` (`x := self + 1`) |
| `1 + 2.0` | `@u32.to_f32 1 + 2.0` | No implicit `U32` / `F32` conversion |
| `let t = Clock.now ()` | `use t <- Clock.now ()` | Effects require `use <-` and `handler` + `.handle ... .run` / `@handle` |
| Updating a borrowed param | `func f (xs: own #[U32]): #[U32] =>` | Mark parameter `own` or copy via `let local = xs.copy` |

## 2. Scalars & Built-in Types

- `Unit` (`()`), `Bool` (`true`, `false`), `U8`, `I8`, `U16`, `I16`, `U32`, `I32`, `U64`, `I64`, `F32`, `F64`.
- Integer/float suffixes (optional `_`): `42u8`, `-12i8`, `1000u16`, `-500i16`, `100u32`, `-42i32`, `100u64`, `-9223372036854775808i64`, `1f32`, `1.5f64`. Unsuffixed integer defaults to `U32`, unsuffixed float defaults to `F32`.
- Bitfields: `@[packed]` (or `@[packed(U8|U16|U32|U64)]`) packs single-constructor records with `Bool`, integer, enum, and range-typed (`0..=15`) fields into a single machine word with zero runtime overhead.
- Refined integer & length types: integer ranges & open-ended domains (`0..=255`, `1..`, `0..`), bounded indices (`0..<n` / `Index n`), symbolic array length arithmetic (`#[n + 1; T]`, `#[a + b; T]`), and non-empty / min-length arrays (`#[1..; T]`, `#[k..; T]`).
- Char literals (`'a'`, `'\n'`, `'\x1b'`, `'é'`) type-check to `U8` (default if `<= 255`) or `U32` (any Unicode scalar), and work in `case` patterns.
- Byte-string literals (`b"hello\r\n\x00"`) have type `#[U8]` (see `std/bytes`).
- Negative arguments need parens: `F32.abs (-2.0)`.
- Arrays: `#[T]` (equivalent to `Array T`), fixed-length `#[n; T]`, non-empty `#[1..; T]`, borrowed read-only view `&[T]` / `&[n; T]`, frozen shared handle `*T` (via `@freeze x`). Pre-size with `Array.with_capacity`, `Array.reserve`, bulk append with `Array.extend` / `Array.extend_view`.
- Packed sequential arrays: `%[T]` (`Packed T`, constructed with `%[1, 2]`, `%[x * 2 | x <- xs]`, `%[a, ...xs]`) — non-indexable dense sequential storage (split-stream sums with fused `for`+`case`, SoA record/tuple columns, flat scalar cursors). Supports `.length`, `.is_empty`, `.push`, `.pop`, `.reserve`, `.extend`, `.copy`, `@freeze` (`*%[T]`), `.to_array`, and `Array.to_packed`.
- Sequences: `~[T]` (`Seq T`, constructed with `~[1, 2]`, `~[x * 2 | x <- xs]`, `~[a, ...xs]`, `Seq.repeat`, `Seq.ramp`, `Seq.from_frozen_array`) — reversible generative 16-way SIMD-RRB sequence with focus gap and packed leaves. Supports `s[i]`, `s[i] := v`, `.push`, `.pop`, `.push_front`, `.pop_front`, `.insert`, `.remove`, `O(1)` `.reverse`/`.copy`/`@freeze` (`*~[T]`), `O(log_16 m)` `.split`/`.concat`/`.slice`/`.reverse_range`, `.to_array`, and `.to_packed`.
- Strings & Text: `String` (`type String is opaque = #[U8]`, UTF-8 bytes; see `std/string`) is the default type of `"..."` string literals. `Text` (`#[U32]` Unicode scalar values; see `std/text`) remains available and `"..."` literals unify contextually with `String`, `Text`, or literal string domains (`"red" | "green"`).
- Traits, derives & operators: `@[derive(Eq, Hash, Ord, Codec)]` generates structural implementations for `std/equality`, `std/hash`, `std/ord`, and `std/codec`. Read-only traits lift automatically across `*T`, `#[n; T]`, `#[k..; T]`, `&[n; T]`, `0..<n`, and integer domains (while producer/owning traits like `Default` and `Codec` refuse unsafe lifting). Mixed-operand operators support right-operand fallback (`2.0 * v` via `Vec2.rmul`) and multi-parameter `std/ops` traits (`Add`/`Sub`/`Mul`/`Div`/`Rem` with `{ output }`).
- Flow narrowing & type guards: `if` / `and` / `or` / `not` narrow local bindings, record paths (`p.x`), sum variants (`$Just`, `$Ok`), and cross-function predicate helpers.
- Standard modules: `std/prelude`, `std/string`, `std/text`, `std/bytes`, `std/ops`, `std/equality`, `std/hash`, `std/ord`, `std/codec`, `std/map` (open-addressed hash map `Map K V`), `std/iter` (zero-alloc push `Stream`), `std/ring` (`Pow2`, `Ring a`), `std/pool` (generational dense-sparse `Pool a`/`Handle a`), `std/simd` (`F32x4`, `I32x4`, `F64x2`, `U64x2`, `U8x16`, `I16x8`).
- Compiler attributes: `@[inline]` (prioritize inlining on small helpers) and `@[cold]` (de-prioritize cold/error paths via `squid:cold`).
- Wide 64×64->128 multiply: `U64.mul_wide a b` returns `(lo, hi)` as `(U64, U64)`.

## 3. Functions, Control Flow & Patterns

```squid
// Single-expression (implicit return)
func add (a: U32) -> (b: U32): U32 => a + b

// Block-bodied (explicit return on every path)
func clamp (x: U32) -> (hi: U32): U32 =>
  if x > hi:
    return hi
  return x

// Entry point exported to Wasm ABI 8 (must handle all effects)
io main (): U32 =>
  let sum = 0
  for i in 0 .. 10:
    sum := self + i
  return sum
```

- Application is curried and left-associative: `add 1 2` means `(add 1) 2`.
- Custom operators are ordinary functions named in parentheses (`func (++) a -> b => ...`, `import { (++) } from "./ops"`, `fold (+) 0 xs`) with lexical precedence (`|>`/`<|` 5, `or` 20, `and` 25, `= ! < >` 30, `|` 40, `^` 45, `&` 50, `<< >>` 55, `+ - ~ ?` 60, `* / %` 70, `**` 75). Any 2-argument function (`f`, `mod.f`, `Type.f`) can also be used infix in backticks (``x `F32.min` y``, ``xs `Array.concat` ys``) at precedence `80`, left-associative (tighter than `**`, looser than application). Standard operators live in `std/prelude.sq` using `@type.call` and `@pipe`.
- Tuples use parens: `let (x, y) = pair`.
- Indented `do:` blocks yield via `break value`; `region:` blocks return via `return value` (or fall through as `Unit`) and deterministically rewind all local scratch allocations in `O(1)` on exit while statically rejecting escaping views, references, closures, or frozen handles.
- Pattern matching must be exhaustive. Collection patterns `[...]` destructure `#[T]` (`#[n; T]`, `&[T]`, `*#[T]`), `%[T]` (`*%[T]`), and `~[T]` (`*~[T]`) with prefix, optional `...` / `...rest`, and suffix:
  - `...rest` binds zero-copy `&[T]` on `#[T]`/`#[n; T]`/`&[T]`/`*#[T]` (`O(1)`), owned CoW `~[T]` on `~[T]`/`*~[T]` (`O(log_16 m)`), and is anonymous-only (`...` / `..._`) on `%[T]` (`O(1)` prefix/suffix, no hidden `O(n)` copy).
  - Literal fixed-length `#[N; T]` checks length statically and supports irrefutable `let [x, y, z] = vec3`.
- Higher-order functions, module-`const` partials, function-bearing records/tuples (`Codec`, `Reducer`), `@freeze` closures, and small `if`/`case`/array closure sets (`<= 8`) devirtualize automatically via whole-program lambda-set specialization (direct calls/inlines for singletons, branch dispatch for `2..=8`; prefer `func a -> b =>` over deeply nested `func a => func b =>` beyond 4 captures).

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

- Locals owning an array (`let a = #[1, 2, 3]`) update **in place with zero copies** via `a[i] := val`, `a := self.push val` (or `a := @storage.push self val`), `a := self.truncate n`.
- `let b = a` **borrows** `a` until `b`'s last read; updating `a` while `b` is still live fails with `[ALIASED_UPDATE]`.
  - Fix: `let b = a.copy` (explicit snapshot) or finish reading `b` before updating `a`.
- Passing `a` to an `own` parameter **moves** `a`; reading `a` afterward fails with `[SPENT_VALUE]`.
  - Fix: pass `a.copy` or use the returned value (`let a = append_one a 9`).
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
```

## 6. Algebraic Effects

```squid
type Clock is effect = { delta: Unit -> F32 }

func step (pos: F32) -> (vel: F32): F32 =>
  use dt <- Clock.delta ()
  return pos + vel * dt

io run (): F32 =>
  handler clock: Clock =>
    delta () => 0.01666667
  return (step 10.0).handle clock
    .run 6.0
```

## 7. CLI Commands

```sh
squid check app.sq                            # type-check with agent diagnostics
squid build app.sq build/app.wasm             # compile to Wasm ABI 8
squid build app.sq build/app.wasm --aot       # AOT-compile to a native binary via wtime-aot (--opt=fast default)
squid build app.sq build/app.wasm --aot --opt=peak # Peak throughput via wtime-aot C backend (-O3)
squid build app.sq build/app.wasm --memory64  # Emit Wasm memory64 (64-bit linear memory addressing)
squid build app.sq build/app.wasm --wasm3     # opt-in Wasm 3.0 (FMA + return_call)
squid build app.sq build/app.wasm --stack-mb 256 --heap-mb 256 --transport-mb 16  # custom memory budgets
squid run app.sq [export] [arg]               # compile and execute directly via wtime
squid run app.sq [export] [arg] --aot [--opt=peak] # compile & run cached native AOT (SQUID_THREADS=N for par_spark/par_reduce)
squid test tests/                             # run Squid test suite via wtime
squid fmt [--check] src/                      # format Squid files in place (or verify)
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
