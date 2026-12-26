# Squid executable language guide

Start with `squid guide streams` to follow values from a producer to a
consumer, or `squid guide effects` to see a handler return a result.
The [specification](spec.md) covers ownership and how values cross calls.
Examples are complete modules unless introduced as excerpts or project files.

## Quick reference

- **Functions** use `func` and curried arguments. A single expression gives
  the result directly. In an indented suite, use `return value` or
  `return use call`.
- **Array & ownership type symbols:**
  - `#[T]` (unified owned dynamic array, equivalent to `Array T`),
  - `#[n; T]` (length-indexed array with symbolic arithmetic `#[n + 1; T]`, `#[a + b; T]`) and `#[k..; T]` (non-empty / minimum-length array such as `#[1..; T]`),
  - `0..<n` / `Index n` (bounded indices) and integer domains (`0..=255`, `1..`, `0..`),
  - `&[T]` / `&[n; T]` (read-only borrowed views),
  - `%[T]` (packed non-indexable sequential storage: SoA record/tuple columns and split-stream sums, equivalent to `Packed T`),
  - `~[T]` (reversible 16-way SIMD-RRB sequence with O(1) reverse, O(1) copy for flat elements and O(log₁₆ m) split/concat/slice, equivalent to `Seq T`),
  - `*T` (shared immutable handle via `@freeze`),
  - `*(A -> B)` (frozen closure value).
  - Collection destructuring patterns `[a, b]`, `[head, ...rest]`, and `[..., last]` work uniformly across `#[T]` (`#[n; T]`, `&[T]`, `*#[T]`), `%[T]` (`*%[T]`), and `~[T]` (`*~[T]`) in `case`, `let`, `if let`, `while let`, and `for`.
- **UTF-8 `String`, `$"..."` Templates & `Text`:** `String` (`type String is opaque = #[U8]`, `std/string`) is the default type of `"..."` string literals; `$"..."` template strings support symmetric interpolation and pattern matching across `String`, `StringView`, `Text`, and `&[U8]`; `Text` (`#[U32]` Unicode scalar values, `std/text`) remains available and `"..."` literals unify contextually with `String`, `Text`, or literal string domains.
- **Bitfields, derives, narrowing & mixed-operand operators:** `@[packed]` packs range/integer/bool/enum records into a single machine word; `@[derive(Eq, Hash, Ord, Codec)]` generates structural trait impls; `if`/`and`/`or`/`not` narrow paths, sum variants, and cross-function type guards; read-only traits lift automatically across `*T`, `#[n; T]`, `#[k..; T]`, `&[n; T]`, `0..<n`, and integer domains; and binary operators support right-operand fallback (`2.0 * v` via `rmul`) and multi-parameter `std/ops` traits (`Add`/`Sub`/`Mul`/`Div`/`Rem` with `{ output }`).
- **Operators, composition, sections & backtick infix:** All standard symbolic operators are ordinary prelude functions (`+`, `-`, `*`, `/`, `%`, `&`, `|`, `^`, `<<`, `>>`, `==`, `!=`, `<`, `<=`, `>`, `>=`, `|>`, `<|`, `>>>`, `<<<`); custom operators use parenthesized names (`func (++) a -> b => ...`), operator sections (`(+ 1)`, `(10 -)`, `(== ',')`) desugar to single-argument functions, and any 2-argument function (`f`, `mod.f`, `Type.f`) can be called infix in backticks (``x `F32.min` y``) at precedence `80` (left-associative).
- **Control flow, `do try:`, loops & targeted jumps:**
  - `if cond:` / `if let pat = expr:` chains with `else if cond:`, `else let pat = expr:`, and `else:`; single-line statement clauses (`if cond: return v`, `else if cond: break`, `while i < n: i := self + 1`, `while let $Just x = next_item i: i := self + x`) work anywhere an indented suite does.
  - Pure rebinding-carried loops: `for i in a..b:`, `for pat in xs:`, `for pat := in place:` (value-semantic in-place element updates on uniquely owned `#[T]`, `#[n; T]`, `%[T]`, and `~[T]`), `for ever:`, `while cond:`, and pattern-matching `while let pat = expr:`. Simultaneous tuple destructuring rebinding `(a, b) := (b, a)` supports `_` wildcards and inline irrefutable `let <pat>` slots such as `(q, let popped) := self.pop_front` or `(visited, let added) := self.insert_new k` (binding `self` on the RHS whenever there is a single rebound target). Attach a loop label with no space (`for[outer] ...:`, `while[scan] cond:`, `while[scan] let pat = expr:`) to jump directly with `break[label]` or `continue[label]`, and use `return[name] value` (or `return[do] value`, powering zero-overhead `do try:` error propagation) for targeted non-local exits.
- **Single-use streams**. A `[T]` parameter accepts a collection, view or stream. Use `produce:` and `yield` to emit items on demand. A consumer can stop early. See [Single-use streams](#single-use-streams).
- **Lazy stream comprehensions:** Bare `[expr | pat <- source, guard]` produces a zero-allocation push stream directly (equivalent to `iter.stream [expr | ...]`), supporting `|>` consumers (`iter.sum`, `iter.fold`, `iter.collect_array`) and collection into `#[...]` / `%[...]` / `~[...]`.
- **Zero-runtime fixed arrays, bounds proofs, cold outlining & explicit SIMD (`std/simd`):**
  - Fixed-length arrays `#[N; T]` and local `@array.fill N val` scratch buffers stay allocation-free (static `.bss` up to 64 KiB in single-shot builds or stack scratch otherwise) alongside zero-copy `&CONST_ARRAY[..]` `.rodata` views (regardless of declaration order), local `&work[..]` views, streaming `read_at` entries, `@[inline]` helpers returning `#[N; T]` or tuples `(#[N; T], ...)`, and flat structural records or single-constructor data structs, with stack-clean scalar RMW (`arr[i] := self + 1`) and elided narrow masks. Pass `--report-alloc` to inspect storage placement. `@[cold]` and `@[noinline]` keep cold paths out-of-line through both `squidc` and Binaryen `--wasm-opt[=LEVEL]`.
  - Domain-typed element arrays (`#[256; 0..4096]`), checker interval refinement through `&`/`%`/`>>`/`|`/`^`/`if`/narrowed `.to_u*` and unannotated `let` flow narrowings, unified inductive carry bounds across `for`/`while`/nested loops (`while pos + K <= bound:` for both owner-length and constant-bounded `bound`, plus runtime `if p <= CONST:` SIMD guards), bilinear grid bounds, `u8_any_gt`/`u8_max` SIMD lane-bound propagation, and caller-fact propagation across `@[inline]` helpers eliminate redundant bounds checks.
  - `std/simd` provides `U32x4`, `I32x4`, `F32x4`, `U64x2`, `I64x2`, `F64x2`, `U16x8`, `I16x8`, `U8x16`, and `I8x16`, compile-time `v128.const` literal constructors (`simd.u8x16 #[...]`, `simd.u16x8 #[...]`, `simd.i16x8 #[...]`, and constant `*_splat`) preserved zero-spill across `@[inline]` returns, full `u8_*`/`i8_*`/`u16_*` bitwise/comparison/predicate (`i8_lt`/`gt`/`le`/`ge`, `i8_any_*`)/extract/multi-byte slides (`u8_slide_right_{1,2,4,8}`, `u8_slide_left_{1,2,4,8}`)/`(u8_shr k x) & mask` -> `i16x8.shr_u` fusion/`i32_dot_i16`/`u32_extadd_pairwise_u16` ops, `u8_bitmask`/`u16_bitmask`/`u32_bitmask`, byte-offset slices (`simd.u8x16_slice_u64`, `simd.u8x16_slice_u32`), unaligned `bytes.write_u32_le`/`write_u64_le` & `simd.store_u32_le`/`store_u64_le`, and method-style `buf.load_u8x16` / `buf := self.store_u8x16` / `load_u32_le` / `store_u32_le` / `load_u64_le` / `store_u64_le` on `Array`, `View`, and `SizedArray`.
- **Composable effect handlers** give each installation its own state.
  Write `const name: Effect = handler:` and define the operations with `func`.
  [A handler can also return a result](#a-handler-that-returns-a-result),
  recover a typed abort, or perform cleanup.
- **Speculative undo scopes:** `fork x:` shadows linear `x` inside an indented
  suite, logs in-place updates, and restores `x` on exit (rejecting `Foreign`
  effects inside `fork`).
- **Typed compile-time introspection:** `#for field in #fields T:` and
  `#for variant in #variants T:` unroll over a concrete record/sum type's
  fields or variants, supporting `val.(field)` reads, `val.(field) := expr`
  updates, `#if` / `#else` compile-time conditionals, field metadata
  (`field.name`, `field.index`, `field.has_default`, `field.default`,
  `field.has_tag`, `field.tag`), and expression-position reflected record
  builders (`let built: T = #for field in #fields T: ... return value`).

## Commands

The standalone `squid` CLI runs Wasm with Goose wtime through `squid-host-goose`.

```sh
squid guide                                 # full language guide
squid guide --cheatsheet                    # condensed one-page cheatsheet
squid guide --idioms                        # idiomatic patterns (IDIOMS.md)
squid guide --list                          # list focused guide topics
squid explain SPENT_VALUE                   # explain any diagnostic code
squid check examples/arrays.sq              # type-check a module or project
squid build examples/arrays.sq build/arrays.wasm
squid build examples/arrays.sq build/arrays.wasm --wasm-opt          # Binaryen -O2 (or --wasm-opt=O3|O4|Os|Oz|none)
squid build examples/arrays.sq build/arrays.wasm --wasi --wasm-opt=O4 --report-alloc
squid build examples/arrays.sq build/arrays.wasm --aot -o build/arrays
squid run examples/scalar.sq answer         # compile and execute via wtime
squid test tests/std                        # run Squid unit tests via wtime
```

For a full build, `--report-alloc` also prints `opt:` records to stderr.
Each record identifies the decision, Core unit, source byte offset and
emitted function instance. For example, `outcome=dynamic reason=unknown-index`
means that a direct array still needs a runtime check. The `opt-totals:`
line counts proven and dynamic scalar array decisions, successful and
declined specializations and storage walks that exhausted their budget.
These counts cover serial lowering attempts, including speculative ones.
Use the final Wasm to count surviving instructions.

Build the compiler and CLI from source with these commands.

```sh
sh compiler-goose/build.sh --release
python3 scripts/build_goose_host.py
python3 scripts/build_goose_cli.py
```

The host loads the Wasm module and calls the `io`, `io const` and
`io let` declarations of the compiled file. In the sibling Gdev checkout,
`just dev` starts Pen with hot reload. `just run` compiles once and plays.

An edit loop compiles with the development tier (`codegenTier: "development"` in
a project session), which skips the optional scalar and vector passes and
behaves the same; release builds use the default optimized tier. See
`docs/compiler/PROJECT_CLIENT.md`.

## Layout, names, values, functions

Indent suites after `do:`, `if ...:`, and `case ... of`. No suite braces,
semicolons, or implicit final-expression returns in `do`. `//` starts a line
comment. Values use `snake_case`; types/constructors use `PascalCase`. Names are
lexically scoped. Every value is logically immutable: scalar and inline
aggregate values copy by value, and uniquely owned collections update in place
only via pure shadowing (`:=`) with no aliased mutation. `F32.sqrt` names a
function, not a method on an implicit receiver.

Scalars: `Unit` (`()`), `Bool` (`true`, `false`), `U8` (`42u8`, `0xff_u8`),
`I8` (`-12i8`), `U16` (`1000u16`), `I16` (`-500i16`),
`U32` (`42`, `0xFF`, `4_096`, `100u32`), `I32` (`-42i32`), `U64` (`100u64`),
`I64` (`-9223372036854775808i64`), `F32` (`1.0`, `1e-5`, `1f32`), and `F64`
(`1.5f64`). Character literals use the expected `Char`, `Rune`, `U8`, or
`U32` type. The `Char` and `U8` forms require ASCII. With no expected type,
`'A'` defaults to `U8` and `'é'` to `U32`.

String literals default to opaque UTF-8 `String`. A `#[U8]` context yields
UTF-8 bytes, and `#[Rune]` or `#[U32]` yields Unicode scalars. A `#[Char]`
context accepts only ASCII. For example, `"é"` is two bytes in `#[U8]` and one
scalar in `#[Rune]`. Function arguments that expect `&[U8]`, `&[U32]`,
`&[Char]` or `&[Rune]` use the same interpretation and borrow the literal.
Byte-string literals such as `b"\xff"` produce arbitrary
`#[U8]` data. A string literal can also inhabit a matching string domain.

Template strings (`$"..."`, with no space after `$`) work symmetrically in
both directions:
- **Interpolation (expressions):** `$"hello {name}, sum = {a + b}"` formats
  arbitrary expressions via `Display` (unquoted for `String`, `StringView`,
  `Text`, `&[U32]`, `&[U8]`, `#[U8]`; decimal for numbers; custom types may
  implement `Display` from `std/fmt`). The result defaults to `String` and
  adapts contextually to `Text` (`#[U32]`) or `#[U8]`. Escape literal braces
  as `{{` and `}}`.
- **Pattern matching (`case`, `if let`, `else let`, `while let`, `let ... else:`):**
  `$"{left}->{right}"` matches across `String`, `StringView`, `Text` (`#[U32]`),
  `&[U32]` (such as lines from `text.lines`), `&[U8]` (such as `bytes.lines`),
  and `#[U8]`, binding zero-copy views for view inputs and sliced owned values
  for owned inputs. Space-separated `f $ "hello"` remains infix `$` application.

Squid has no implicit numeric conversion. Integer arithmetic wraps at its
bit width. `F32` rounds to binary32 (canonical quiet NaN `0x7fc00000`) and
`F64` rounds to binary64 (canonical quiet NaN `0x7ff8000000000000`) on
arithmetic and rounding operations (`+`, `-`, `*`, `/`, `sqrt`, `floor`, `ceil`, `trunc`). Prefix
`-` negates floats bitwise. Parenthesize negative arguments as in
`F32.abs (-2.0)`.

All integer types (`U8`, `I8`, `U16`, `I16`, `U32`, `I32`, `U64`, `I64`) support
`.trailing_zeros`, `.leading_zeros`, and `.count_ones` (returning `U32`; zero
returns the type's bit width for trailing/leading zeros), and bitwise shifts
`<<` and `>>` accept a `U32` shift count across every integer width (`x << shift_u32`,
`x >> shift_u32`) as well as same-width shifts. `@u32.trailing_zeros` and
`@u64.trailing_zeros` remain available as direct intrinsics.

Functions take one argument at a time. Calls associate left: `f a b` means
`(f a) b`. Application binds tighter than infix operators. `f(x)` also calls a
function; `f(a, b)` passes one tuple. Unit thunks defer work until called with
`()`, without memoization. Recursion is supported.

Scalar numeric primitives are ordinary functions: `const multiply = @f32.mul`
and `const increment = @u32.add 1` work as aliases, partial applications and
callbacks. Captured scalar arguments copy their current value. The prelude uses
these aliases for terminal U32/F32 operations. Storage capacities and SIMD lane
selectors retain their literal-only rules.

A function produces the result of the expression after `=>`. Use a `do:`
expression when the body needs statements.

```squid
const next = func x => x + 1

const checked = func (x: U32) => do:
  if x == 0:
    return 0
  return next x
```

An indented suite directly after `=>` is the function's result scope. Each
reachable path through that form ends with `return` or diverges. An explicit
`do:` expression that falls through produces Unit.

Separate curried parameters with `->`: `func first -> second => body` means
`func first => func second => body`. A result annotation belongs to the final
stage. A call still uses `f first second`; `f first`
remains a partial application. The same rule applies to associated functions and
callbacks. Parameter names in this positional form are local names, not part of
the callable's public type. To run work **between** curried stages, write the
explicit nested lambdas; the short form introduces no such work or extra
allocation beyond the equivalent chain.

Write a result annotation with `:` before `=>`, for example
`func (x: U32) -> (y: U32): U32 => x + y`. Type arrows keep their usual
meaning in a binding annotation: `const add: U32 -> U32 -> U32 = ...`.
Curried parameters require the arrow separator.

Module functions may also use a named declaration. Parameters, currying, result
annotations and explicit returns work like function values:

```squid
func add (left: U32) -> (right: U32): U32 => @u32.add left right
const plus_two = add 2
io answer (): U32 => plus_two 40
```

`pub func` marks a function as supported API. Tags may decorate the
whole function, including `io` entry functions. Named module functions support forward
references and recursion. Function tags preserve every parameter type and any
written result type; wrappers may change inferred effects.
`const f = func ...` remains an ordinary function
value. The current implementation admits one declaration per name; see
[spec.md](spec.md) for the full function and module rules. Use `let f = func ...` for local closures.

**Lambda-set specialization (automatic devirtualization).** Whole-program
lambda-set specialization ([LAMBDA_SETS.md](../compiler/LAMBDA_SETS.md)) tracks
which named functions, partial applications, and closure literals can reach
every function-typed value—including module `const` partial applications
(`const plus_two = add 2`), function-bearing records and tuples (such as
`Codec` or `Consumer`), arrays of functions, `if`/`case` joins, `@freeze`
closures, and polymorphic higher-order functions. Singleton sets (including
polymorphic sets narrowed to one type-compatible member per monomorphization)
compile to direct Wasm calls or inlined code; small sets of `2..=8` members
compile to a defunctionalized `if`/`else` dispatch chain with zero
`call_indirect`. Prefer `func a -> b -> c =>` over deeply nested
`func a => func b => func c =>` chains so closures stay within the 4-capture
specialization cap.

Static associated functions use qualified names, for example
`func Vec2.add (left: Vec2) -> (right: Vec2): Vec2 => ...`.
Bare function names start with a lowercase letter or underscore.
A declaration's `where` follows its result type:
`func eq (left: a) -> (right: a): Bool where { Eq a } => return Eq.eq left right`.
Such declarations require written parameter and result types; ordinary function
values retain binding signatures and their existing predicate rules.

For many same-typed arguments, use a parameter record as a named-call
convention. The record type gives names a public interface, so renaming a field
requires updating callers. Field expressions run once in their written order,
even when that differs from the record type's order; unknown and duplicate
supplied fields receive diagnostics at the supplied field.

```squid
func rectangle (left: U32) -> (top: U32) -> (width: U32) -> (height: U32) => return
  @u32.add (@u32.add left top) (@u32.mul width height)
const placed = rectangle 2 3
func named_rectangle (args: { left: U32, top: U32, width: U32, height: U32 }) => return
  rectangle args.left args.top args.width args.height
io area () => return named_rectangle { height: 4, width: 5, top: 3, left: 2 }
```

A record parameter gives callers named fields in any order. Small scalar-record
helpers can be inlined without a record allocation in optimized builds; the
development tier may allocate a temporary record.

```squid
func twice value => return value + value
func apply_twice transform => return func value => return use transform (transform value)
io factorial (value: U32) : U32 => return do:
  if value <= 1:
    return 1
  return value * factorial (value - 1)

io offset (value: F32): F32 => return value + 1.0
io answer (value: F32) : F32 => return apply_twice offset (twice value)
io let delayed = func () => return (func () => return factorial 5) ()
```

Function inputs and results start as fresh unknown types. Uses constrain them;
unconstrained types remain generic at generalization boundaries. Types are
inferred, including generic functions and callback effects. Type syntax:
`Array F32`, `Maybe U32`, `Result [U32, Bool]`, `(U32, Bool)`, `U32 -> F32`,
`U32 -> U32 ! {Foreign}`. Arrows associate right; parenthesize function argument
types. An annotation such as `(value: U32)` constrains the fresh argument type;
`a is U32` describes that idea but is not source syntax. Local `let` bindings
generalize only when bound to a syntactic `func` (the value restriction);
effectful `use` bindings and rebindings (`:=`) do not generalize.

Give the enclosing value a type when a callback needs to know what it
can consume or which effects it can use. The annotation reaches the
function inside the constructor. Here `f` takes ownership of its array.

```squid
type Action = own #[U32] -> U32
const run: Maybe (Action -> U32) = $Just (func f => f #[7u32, 9])
```

## Blocks, shadowing, and composition

While editing, `@hole` stands for an unfinished expression. The checker infers
its expected type from surrounding code, then reports `typed_hole` with that
type and the current lexical bindings. It checks unused declarations too. Holes
always prevent output publication; correcting one allows a retained compiler
session to continue from its last successful revision. The client also returns
`diagnostic.hole`: a structured type graph, the visible bindings, and the
enclosing binding's generic requirements. Record fields, nominal identities,
effect arguments, repeated effect labels and open row tails remain explicit. The
graph shares repeated types and bounds its size; `truncated` signals omitted
detail. These are diagnostic-local identities, not reusable type witnesses.
Editor completion uses the same checked types and scope in a private query; it
does not build Wasm or replace a successful revision. Helix Ctrl-x requests
suggestions from unsaved buffers. See the
[completion contract](../compiler/EDITOR_COMPLETION.md). Failed dispatch is
explained below.

```text
func unfinished (value: U32) : F32 => return @hole
// Unfilled expression; expected: F32; in scope: value: U32
```

`let name = expression` binds a pure value; `let name: Type = expression`
annotates it. `name := expression` shadows an existing local or parameter.
Inside a `:=` RHS, `self` and the old name refer to the previous binding. Earlier
closures keep old captures; aliases are not mutated. The new binding can have a
different type and is visible in the remaining suite. An outer `self` is
restored after the RHS. Rebinding requires purity, like `let`; record and array
paths such as `world.camera.position := self + offset` are supported. A path
through storage needs a unique root (see [Owned updates and copies](#owned-updates-and-copies)).
Tuple rebinding `(a, b) := (b, a)` updates multiple locals simultaneously and
allows `_` discard slots and inline irrefutable `let <pattern>` slots (such as
`(q, let popped) := self.pop_front` or `(let plan, world) := step self dt`),
binding `self` on the RHS whenever exactly one slot is rebound.

An initializer can read the names it starts with, but it cannot write to
them. This applies even when the name is never used again. The compiler
may reorder independent pure definitions when that preserves control
flow, traps and observable results. Use `use` to specify an order.

```squid
func digits (n: U32): U32 =>
  let tens = n * 10
  let ones = n + 1
  let items = #[ones, tens]
  use a <- @storage.pop items
  use b <- @storage.pop items
  return a + b
```

Either of the first two definitions can run first. Both must precede
`items`, and the first pop gets `tens`. Writing `let a = @storage.pop items`
would give `let_capture`. Putting that pop inside a nested `do:` or changing
the loop that surrounds it cannot make it a pure definition.

`return value` finishes the nearest result scope in the current call (a
block-bodied function, `do:`, `fork`, or `region:`). Conditions and loops inside
it share that scope. A callback has its own function body and result scope.
In a `do:` block, `return $ result` passes an already wrapped value through.
For example, `return $ ($Just n)` in a `do try:` block returns `$Just n`
directly. Only `use` asks the adapter to unwrap a value.
Falling through a `do:` produces `Unit` and discards its last expression
statement.

Expression conditionals use `if ... then ... else ...`.

Conditional statements chain with `if cond:`, `if let pat = expr:`,
`else if cond:`, `else let pat = expr:`, and `else:`. Every branch header (`if`, `if let`,
`else if cond:`, `else let`, `else:`, `let pat = expr else:`, and `while`) accepts
either an indented suite or a single statement on the same line after `:` (such
as `if x == 0: return 0`, `else if x < 10: return 1`, or `else: break`).

```squid
func classify (x: U32): U32 =>
  if x == 0: return 0
  else if x < 10: return x * 2
  else: return x + 10

func answer (flag: Bool): U32 =>
  let value = do:
    if flag: return 40
    else: return 10
  return value + 2
```

Here `answer true` produces `42`. The two inner returns supply `value`.
`return use call` sequences the call before yielding its result.

Use `return[find] item` to leave the active named function `find` from an
inlineable callback or helper in the same module, or `return[do] value` to exit
the enclosing `do` block (used by custom `.try` adapters in `do try:`). The
brackets attach directly to `return` with no space; it supplies the target's
result and skips the rest of the traversal. A call that can
reach such a callback must be inlined, and the compiler reports it if not.

Branch-local bindings stay in their branch. Rebinding an existing outer name
carries out through `if`, `if let`, and statement `case`. A single update
can follow the arrow directly. Indent a block for several statements.

```squid
func count_events (events: #[U32]): (U32, U32) =>
  let hits = 0u32
  let misses = 0u32
  for event in events:
    case event of
      0 => misses := self + 1
      _ => hits := self + 1
  return (hits, misses)
```

A return directly in a statement arm finishes the arm and discards its
value. A nested return in an arm that rebinds an outer name currently reports
`case_arm_return`. Use an expression `case` when you need the arms' values.

Two buffers can swap places inside a conditional. Here both paths keep
`src` and `dst` distinct, so the next pass can write to `dst`.

```squid
func ping_pong () =>
  let src = #[1, 2]
  let dst = #[0, 0]
  for pass in 0..3:
    if pass != 1:
      for i in 0..src.length:
        if i < dst.length:
          dst[i] := src[i] + 1
      (src, dst) := (dst, src)
  return src
```

Use `return value` for the nearest result scope. To leave a named function
from a nested `do:`, use `return[name] value`. Each path can transfer the
same owner once. Here an early exit skips the final push.

```squid
func finish (xs: own #[U32]) -> (n: U32): #[U32] =>
  let k = do:
    if n > 0: return[finish] xs.push n
    return 1u32
  return xs.push k
```

Across an inline callback, a named function exit requires a synchronous
path and a non-owning result. An inline `.try` adapter that exits its
caller's `do` must also protect the caller's data. For example, `Result.try`
uses `return[do] ($Err (@copy error))` because its input is borrowed.

```squid
type Beat is data = $Up | $Down
io count (up: Bool) : U32 => return do:
  let beat = if up then $Up else $Down
  let total = 0
  case beat of
    $Up => do:
      total := 7
    $Down => do:
      total := 3
  return total
```

```squid
type Builder is data = $Builder U32
func add_step amount => return func builder => return case builder of
  $Builder value => $Builder (value + amount)
func plugin builder => return do:
  builder := add_step 10 self
  builder := add_step 20 self
  return builder

const application = do:
  let builder = $Builder 0
  builder := plugin self
  builder := add_step 12 self
  return builder

io answer () => return case application of
  $Builder value => value
```

Plugins/builders are ordinary source functions/types. The compiler has no
built-in ECS, resources, schedules, graphics, or application lifecycle.

## Loops

The owned-storage backend currently supports direct self-recursion in closed
named functions with U32 and fixed `Array U32` parameters and a Unit result.
Existing initialized arrays may be read and updated; allocation, resizing,
freezing, global-owner access, indirect calls and mutual recursion inside the
recursive component remain unsupported. Allocate work arrays in the caller.

Prefer `for` and `while` for iteration; reserve recursion for recursive
structures and algorithms.

- `for index in start..end:` uses `U32` bounds and excludes `end`. Reversed or
  equal bounds run zero iterations.
- `for i in (start..end).step stride:` advances by `stride`. A zero
  stride yields no items. Use `iter.enumerate` to get the position
  alongside the index. For example, `iter.enumerate ((2..10).step 3)`
  produces `(0, 2)`, `(1, 5)` and `(2, 8)`.
- `for pattern in values:` runs the body only for elements that match the
  pattern; matches bind names in the body. Bounds or the iteration source
  evaluate once. `for let value in values:` spells the binding explicitly.
  `for start..end:` discards the range index.
- `for pattern := in place:` performs a value-semantic in-place update over a
  uniquely owned container place (`#[T]`, `#[n; T]`, `#[k..; T]`, `%[T]`, or
  `~[T]`, including nested places such as `state.tokens` or `grid[1]`). Just
  like `xs[i] := ...`, it semantically rebinds `place` to a new collection
  value with the updated elements, statically requires unique ownership (no
  live aliases or borrows, and no reading/rebinding `place` inside the body),
  and reuses the owned memory directly. Both indented suites and single-line
  clauses (`for x := in xs: x := self + 1`) are supported; `for let pat := in`
  is disallowed.
  - Any pattern variable rebound with `:=` (including field/index paths like
    `t.start := self + delta`) is written back to that element's slot at the
    end of the iteration, at `continue` / `continue[label]`, or at `break` /
    `break[label]` (for rebindings already executed before `break`, leaving
    subsequent elements untouched). Untouched bindings and omitted record
    fields are left unmodified; refutable patterns such as
    `for $Call fn_id := in code:` leave non-matching elements untouched rather
    than dropping them.
  - Packed arrays (`%[T]`) stay zero-allocation in place for flat, bitpacked,
    and SoA column updates (loading/storing only the touched columns), stream
    directly over the matching variant's payload buffer for single-constructor
    refutable updates (`for $Call fn_id := in code:`), and lazily stream-rebuild
    split-sum storage only if an element changes to a variant with a different
    payload stream. Sequences (`~[T]`) stream across leaves in place with
    epoch-based copy-on-write cloning only for dirtied leaves and shared
    ancestors, preserving any `.copy` snapshots and `fork` rollback.
- `while cond:` evaluates the pure boolean condition `cond` before each
  iteration and exits immediately when it is `false` (running zero iterations if
  initially `false`). Semantically it is pure rebinding-carried iteration
  equivalent to `for ever: if not cond: break; ...`. Both indented suites and
  single-line clauses (`while i < n: i := self + 1`) are supported.
- `while let pat = expr:` evaluates `expr` before each iteration and matches it
  against `pat`, binding pattern variables inside the loop body and exiting when
  the match fails (running zero iterations if it fails initially). Equivalent to
  `for ever: let pat = expr else: break; ...`. Supports all patterns (including
  constructors, records, tuples, `[...]` collection patterns, pinned `^x`, and
  `$"..."` templates), optional `[label]` (`while[scan] let ...`), and both
  indented suites and single-line clauses.
- `for ever:` repeats without a bound until exited by `break`, `return`, or
  suspension through a host callback.
- **Labeled loops and targeted jumps:** attach `[label]` directly after `for` or
  `while` with no space (`for[outer] y in 0..h:`, `for[scan] ever:`,
  `while[outer] i < n:`, `while[scan] let $Just v = next_item i:`). Bare `break` and `continue` target the nearest
  enclosing loop; `break[label]` and `continue[label]` jump directly to the
  enclosing loop with that label, carrying the latest rebound outer locals.

An outer local rebound directly in any `for` or `while` loop with `:=` carries
its new value to the next iteration and after the loop. Its type must stay the
same across iterations. New locals and loop indices remain inside the loop.
Nested loops carry successors through their enclosing loop. Rebindings inside
`if`/`else if cond:`/`if let` branches and statement `case` arms also carry
outward. Any other nested `do:`, such as a statement-level `do:` or an arm of a
`case` whose value is used, keeps its own scope: a `:=` of an outer local there
that is never read inside that block is rejected with `dead_rebinding`. Rebind
with `if`/`else` or a statement `case`, or assign the value of a `case`
expression.

Inside a `let` initializer, build the array locally and return it. The loop
can update `kept` because the initializer introduces it.

```squid
func evens (limit: U32): #[U32] =>
  let found = do:
    let kept: #[U32] = #[]
    for i in 0..limit:
      if i % 2 == 0: kept := self.push i
    return kept
  return found
```

To extend an existing array, update it in the surrounding suite, or pass
it to a function taking an `own` parameter and bind the returned successor.
Use `@copy` when you need two independent versions.

Outside a `let` initializer, the separate `outer_update` ownership check
protects live arrays in value blocks such as `f (do: ...)` and in loops.
Single writes such as `out[0] := 9` stay allowed in a block that is a
statement of its own, and in an ordered `#for` builder. A
loop around that block, inside another one, counts as a loop in the outer
block. After such a write the outer name still shows the array, so in the rest
of the block a loop, a call or another name cannot change it.

The same holds for `region:`. Handler operations share state, but their
`let` initializers can only read that state. The initializer rule applies
equally to ranges, cursors such as `xs.iter`, and push producers. Outside
initializers, the older loop ownership check still has gaps for iterators.

`return value` exits the enclosing result scope (function body, `do:`, `fork`,
`region:` or a field of a `#for ... in #fields` builder); a loop creates no new result scope. `break` / `break[label]`
exits the target loop and carries its latest local values into the statements
after it.
`continue` / `continue[label]` skips the rest of the current iteration and
carries the values visible at that point into the next one. Range and collection
loops still advance one element; `while` loops re-evaluate their condition;
effects already performed stay performed, and temporary values from the skipped
path are cleaned up. A `continue` in a monadic loop produces its resolver's
`Continue` state.

The bounds prover understands `while` loop guards (such as `while n - i >= 16:`
or `while pos <= lim:`) and inductive constant upper bounds on carried `U32`
locals (such as `max_w` clamped by `<= 157`), eliminating bounds checks inside
`while` loops just as in `for i in 0..n:` loops.

For flat data, loop over the number of complete rows. For example, each
triangle uses three indices. In strict mode the loop bound proves all
three reads, including the last one.

```squid
func triangle_sum (indices: &[U32]): U32 =>
  let total = 0u32
  for i in 0 .. indices.length / 3:
    let start = i * 3
    total := total + indices[start] + indices[start + 1] + indices[start + 2]
  return total
```

This skips one or two trailing indices. Check `indices.length % 3 == 0`
separately if your format requires complete triangles. For a variable
width, handle zero before dividing and loop over `0 .. width` for the
columns. Using a value from the row to index another array still needs
its own proof.

When separate arrays hold indices and values, check the indices once.
In strict mode you can put the lookup in a helper and decide how to
handle invalid input in the caller.

```squid
func gather_sum (values: &[U32]) -> (ids: &[U32]): U32 =>
  let total = 0u32
  for id in ids:
    total := total + values[id]
  return total

func checked_sum (values: &[U32]) -> (ids: &[U32]): U32 =>
  for id in ids:
    if id >= values.length:
      return 0
  return gather_sum values ids
```

Every call to `gather_sum` needs the same guarantee. A `break` or
`continue` on an invalid index would still reach the call. If you
insert unchecked values, validate the list again. The same proof works with
`values[ids[k]]` when `k` runs over `0 .. ids.length`.

For triples, validate against `values.length / 3` and use
`values[id * 3 + 2]` for the last column. You can put the check in
a [Boolean validator](../../compiler-goose/tests/fixtures/validated_indices.sq)
or pass the two collections through a [wrapper](../../compiler-goose/tests/fixtures/caller_validated_indices.sq).

When you generate the indices yourself, Squid can often skip the scan.
This example reads the last coordinate of each complete triple in
reverse order. It ignores any incomplete triple at the end.

```squid
import * as array from "std/array"

func last_column (values: #[U32]): #[U32] =>
  let rows = values.length / 3
  let order = array.generate rows (func (i: U32) => rows - 1 - i)
  return array.generate rows (func (k: U32) => values[order[k] * 3 + 2])
```

Both callbacks run only for positions below `rows`. If there are no
complete triples, neither callback runs. The checker also follows
[nested reads and swaps](../../compiler-goose/tests/fixtures/generated_indices.sq)
that use only existing indices. The guarantee says each index is in
range. It allows duplicates.

You can move index generation into a helper. Here both directions
produce exactly `n` entries, and every entry is below `n`. The caller
can use those indices directly.

```squid
func order (backward: Bool) -> (n: U32): #[U32] =>
  if backward:
    return @array.generate n (func (i: U32) => n - 1 - i)
  return @array.generate n (func (i: U32) => i)

func reorder (values: #[U32]) -> (backward: Bool): #[U32] =>
  let ids = order backward values.length
  return @array.generate values.length (func (k: U32) => values[ids[k]])
```

The [complete row example](../../compiler-goose/tests/fixtures/returned_indices.sq)
builds the forward order with a loop and passes the result to another
helper. If one path returns arbitrary indices, validate them before use.

When walking backward, initialize the cursor from the exclusive end
of the range. This loop visits at most `i` positions, so `j` is still
positive when the loop reads `ids[j - 1]`.

```squid
func insert_positions (keys: #[U32]): #[U32] =>
  let ids = @array.generate keys.length (func (i: U32) => i)
  for i in 1..keys.length:
    let j = i
    for _ in 0..i:
      let prev = ids[j - 1]
      if keys[prev] <= keys[i]:
        break
      ids[j] := prev
      j := self - 1
    ids[j] := i
  return ids
```

The shift copies a valid index, and the final write stores the current
position `i`. Both preserve the bound on the IDs. The cursor can reach
zero, so `j - 1` needs a fresh proof after the loop. The
[sorted runs example](../../compiler-goose/tests/fixtures/sorted_index_runs.sq)
uses the same approach on groups of up to 16 elements.

To merge two sorted runs, start one cursor at the beginning of each
run. Advance only the cursor you read from. This excerpt uses the bounds
and the index array established by the enclosing sort.

```squid excerpt
let i = low
let j = mid
for k in low..high:
  if i < mid and (j >= high or le keys[ids[i]] keys[ids[j]]):
    dst[k] := ids[i]
    i := self + 1
  else:
    dst[k] := ids[j]
    j := self + 1
```

If the left run is empty, the right cursor can be at most `k`, which
is still below `high`. Otherwise the test selects the left run whenever
the right run is empty. In both cases the `else` arm can read `ids[j]`.
The [complete sort](../../compiler-goose/tests/fixtures/merged_index_runs.sq)
starts with an identity order and a zero-filled destination of the same
length. Each merge copies valid IDs. The buffers can trade places
between passes without scanning the IDs again.

To match each element directly, put the pattern in the loop header. To match a
value computed inside the body, use `let pattern = value else: continue`.

```squid
type Candidate is data = $Keep U32 | $Skip

io kept_total (): U32 =>
  let total = 0u32
  for $Keep value in #[$Skip, $Keep 2, $Keep 5]:
    if value > 3: continue
    total := self + value
  return total

io find_pair_sum (limit: U32): U32 =>
  let found = 0u32
  let i = 0u32
  while[outer] i < limit:
    let j = 0u32
    while j < limit:
      if i + j == 7:
        found := i * 10 + j
        break[outer]
      j := self + 1
    i := self + 1
  return found
```

```squid
io sum_to (end: U32): U32 =>
  let total = 0u32
  for index in 0..end:
    total := self + index
  return total

io weighted (): U32 =>
  let total = 0u32
  for (value, weight) in #[(2u32, 3u32), (4u32, 5u32)]:
    total := self + value * weight
  return total

io first_five (): U32 =>
  let count = 0u32
  for 0..5:
    count := self + 1
  return count
```

In-place update loops reuse owned storage across `#[T]`, `%[T]`, and `~[T]`
while keeping pure value semantics:

```squid
type Token = { start: U32, len: U32, kind: U8 }
type Instr is data = | $Nop | $Call U32 | $Push U32

func shift_tokens (own tokens: %[Token]) -> (pos: U32) -> (delta: U32): (%[Token], Bool) =>
  let changed = false
  for t := in tokens:
    if t.start < pos: continue
    t.start := self + delta
    changed := true
  return (tokens, changed)

func remap_calls (own code: %[Instr]) -> (remap: &[U32]): %[Instr] =>
  for $Call fn_id := in code:
    if fn_id < remap.length:
      fn_id := remap[self]
  return code
```

Use `zip (first, second, ...)` to walk arrays, views, packed arrays and
sequences in lockstep. Pass any nonempty tuple of these inputs. The shortest
input determines the length. Each step yields one tuple with the original
element types and field order. A pattern that skips a row still advances
every input.

The zipped value borrows its inputs. Use `for` for a single pass, `collect`
to keep the rows, or `.iter` and `.next` to walk them explicitly. A cursor
can be read twice at the same position. While you still need that cursor
or a row that shares storage with an input, leave that input unchanged.

You can leave the collection types open in a helper. Each call chooses the
storage for each input independently. Here the pattern requires Boolean
flags and the running total is a `U32`.

```squid
func active_total scores -> active -> weights: U32 =>
  let total = 0u32
  for (score, true, weight) in zip (scores, active, weights):
    total := self + score * weight
  return total

func example () => active_total #[2u32, 3] %[true, false] ~[4u32, 5]
```

## Data, records, tuples, patterns

Tuple operations derive their result types from the fields at each call site.
Use `unzip rows` to split an array or view of tuples into a tuple of owned arrays
in one traversal, preserving row order.

```squid
func columns () =>
  let (scores, flags, labels) = unzip #[(7u32, true, "oak"), (3u32, false, "ash")]
  return (scores.length, flags.length, labels.length)
```

`map_tuple functions values` takes one pure unary function per field. Each
function's result determines the corresponding output type, and the functions
run in tuple order. Both tuples can be passed as variables.

```squid
func transform () =>
  let transforms = (func (n: U32) => n + 1, func flag => if flag then "yes" else "no")
  let (next, answer) = map_tuple transforms (6u32, true)
  return (next, answer.length)
```

`sequence candidates` combines a tuple of `Maybe` values into a `Maybe` of
the payload tuple. A tuple of `Result` values with a common error type works
similarly. Arguments evaluate normally, then `sequence` returns the first
failure from left to right, or all the payloads in order.

Pass a tuple of consumers to `consume.all` to get several results in one
traversal. The result has the same order and nesting as the input tuple.
For example, `consume.all (a, consume.all (b, c))` returns a consumer
whose result is shaped like `(x, (y, z))`. Each branch can stop on its own.
The producer stops when all branches are done. Every branch finishes even
when the input is empty.

```squid
import * as consume from "std/consume"
import * as iter from "std/iter"

func stats (scores: &[U32]) =>
  let summary = consume.all (consume.sum (), consume.count (), consume.min (), consume.max ())
  return iter.reduce summary scores
```

Declare nominal algebraic types with `type ... is data`, including generic
parameters: `type Tree a is data = $Leaf a | $Branch (Tree a, Tree a)`.
Constructors have zero or one payload; use a tuple or named fields for several
values. Constructors themselves are values/functions. The prelude defines
`Maybe a = $Just a | $Nothing` and
`Result [value, error] = $Ok value | $Err error`.

Constructors use `$` in declarations, expressions and patterns:
`type Choice is data = $Some U32 | $None` and `$Some 42`. Booleans use plain
`true` and `false`, without a constructor marker. Keep `$` adjacent to the
constructor name. A spaced `f $ value` remains ordinary operator application.
Arrays keep their `#[...]` spelling.

A type or effect constructor takes at most one argument pattern. Use a list,
tuple, or record to bind several types. These shapes can nest; record arguments
match by field name. Record constructor declarations also support field
shorthand.

```squid
type Entry { head, tail } is data = $Entry { head, tail }
type Pair [left, right] is data = $Pair (left, right)
type Curried left => type right is data = $Curried (left, right)
func first (entry: Entry { head: U32, tail: a }) : U32 => return do:
  let $Entry { head } = entry
  return head
func number (pair: (Curried U32) Bool) => return do:
  let $Curried (value, flag) = pair
  return value
io answer () => return first ($Entry { head: 42, tail: true })
```

Transparent aliases name an existing type without introducing a constructor or
changing layout, equality, or associated dispatch. Aliases may refer forward to
other types, take the same shaped parameters as data declarations, and be
imported through either import form. Recursive alias expansion is an error;
recursive structures still use nominal data declarations. Alias names currently
belong in fully applied type positions, including effect-operation arguments,
not runtime type-constructor values. Named type parameters must be declared.
Written effect-row parameters, such as `e` in
`type Action a = Unit -> a ! {| e}`, are fresh at each alias use and remain
polymorphic across imports and compiled dependency files. Data and effect
declaration bodies cannot hide an unbound effect row through an alias. Pass the
full callable type as a type parameter, such as the `f` in
`type Box f is data = $Box f`, or use an alias with a closed row.

```squid
type Coordinate = F32
type Pair a = (a, a)
type Position = Pair Coordinate
const origin: Position = (0.0, 0.0)
io horizontal () => return @product.get origin 0
```

Currying is explicit in the declaration. `Curried U32` remains a constructor;
`(Curried U32) Bool` supplies its remaining argument. A free lowercase type name
in an annotation is inferred and shared within its binding. A local `let`
inherits type and effect-row names already introduced by an enclosing
annotation: a parameter's `a` and a local `let`'s `a` refer to the same type
variable. A name introduced only in that `let` gets a fresh scope, so sibling
`let` bindings may each use `b` independently.

Structural records use `{ x: value, y: value }`; their exact types use
`{ x: U32, y: F32 }`. A transparent alias such as
`type Point = { x: U32, y: F32 }` adds a name without a constructor. Named data
declarations retain their `$Constructor { ... }` forms. Field order does not
affect structural type equality or the executable layout.

Supply each field once; shorthand `{ x, y }` uses locals. Field expressions
execute once in written order. An ordinary call can pass a record directly:
`function { x: 1, y: 2 }`. Destructure a known record shape with `{ x, y }`;
fields can be reordered or omitted. An unannotated parameter's shape must be
known before destructuring; generic `record.x` access instead infers a field
requirement. A named record declaration is unnecessary: the body can infer the
requirement and each concrete call must satisfy it. Callback effects remain part
of the check. Read a field with `value.field`; `value.field := expression`
rebinds the local root, with `self` naming the old field value inside the
replacement. Structural updates may change that field's type and preserve the
remaining fields, including nested records.

An unannotated parameter can use a nested field directly. In this example
the comparison reads a number and replaces it with a Boolean. The caller
supplies the type of the original field.

```squid
func mark (own row) =>
  row.entry.flag := self == 1
  return row

io marked (n: U32): Bool =>
  let row = mark { entry: { flag: n } }
  return row.entry.flag
```

When an inferred callback takes the old field by ownership, pass
`(own self)`, as in `row.buffer := policy.write row (own self)`.

To combine fields from different records, name each field in the result.
Here a flag comes from the settings and the score comes from the player.

```squid
func join (player, settings) =>
  return { score: player.score, enabled: settings.enabled }

io answer (): U32 =>
  let row = join ({ score: 42u32 }, { enabled: true })
  return if row.enabled then row.score else 0
```

Tuples use `(a, b)`; project with patterns or `@product.get tuple 0` with a
literal index and known tuple shape.

Matches must be exhaustive. `case a, b of` evaluates inputs once left-to-right;
each arm has the same number of patterns. Patterns include constructors,
records, tuples, collections (`[...]`), integer/char/Bool literals, local
binders, and `_`. `^name` matches an existing integer or Bool local, parameter,
or constant instead of binding a new name. `if let` conditionally matches;
`let pattern = value else:` requires an exiting failure branch.

Collection destructuring patterns use bare `[...]` uniformly across all three
collection families (`#[T]` / `#[n; T]` / `&[T]` / `*#[T]`, `%[T]` / `*%[T]`,
and `~[T]` / `*~[T]`) whenever the scrutinee's collection type is known:

- **Exact length and prefix/suffix:** `[]`, `[a, b]`, `[first, ...]`,
  `[..., last]`, and `[first, ..., last]` match with at most one `...` rest
  element. Exact and anonymous-rest matches run in `O(1)` on `#[T]` and `%[T]`
  (including SoA and split-stream packed layouts) and `O(log_16 m)` on `~[T]`.
- **Named rest (`...rest`) — zero hidden `O(n)` copies:**
  - On `#[T]`, `#[n; T]`, `&[T]`, and `*#[T]`, `...rest` binds a zero-copy
    borrowed view `&[T]` (`O(1)`). Call `rest.copy` explicitly if you need an
    owned `#[T]`.
  - On `~[T]` and `*~[T]`, `...rest` binds an owned CoW sequence `~[T]`
    (`O(log_16 m)`, or `O(1)` on span/repeat/ramp leaves).
  - On `%[T]` and `*%[T]`, only anonymous `...` (or `..._`) is allowed; named
    `...rest` is rejected statically because `%[T]` has no zero-copy slice.
- **Exhaustiveness and fixed lengths:** `[]` + `[x, ...]` is exhaustive for
  dynamic collections. For literal fixed-length arrays `#[N; T]`, exact lengths
  other than `N` (or `prefix + suffix > N`) are rejected statically, and
  `let [x, y, z] = vec3` is irrefutable.

```squid
type Event is data = $Hit U32 | $Miss

func head_and_rest (xs: #[U32]): U32 => case xs of
  [] => 0
  [only] => only
  [first, ...rest] => first + rest.length

func first_event (ps: %[Event]): U32 => case ps of
  [$Hit dmg, ...] => dmg
  [$Miss, ...] => 0
  [] => 0

func pop_ends (sq: ~[U32]): U32 => case sq of
  [] => 0
  [only] => only
  [first, ...mid, last] => first + last + mid.length

func dot3 (a: #[3; U32]) -> (b: #[3; U32]): U32 =>
  let [ax, ay, az] = a
  let [bx, by, bz] = b
  return ax * bx + ay * by + az * bz

io answer (): U32 =>
  let a = head_and_rest #[10, 20, 30]
  let b = first_event %[$Hit 7, $Miss]
  let c = pop_ends ~[1, 2, 3, 4]
  let d = dot3 #[1, 2, 3] #[4, 5, 6]
  return a + b + c + d
```

```squid
type Vec2 is data = $Vec2 { x: F32, y: F32 }
io const selected = 7
func length position => return do:
  let $Vec2 { x, y } = position
  return F32.sqrt (x * x + y * y)
func unpack candidate => return do:
  let $Just value = candidate else:
    return 0
  return value

io distance () => return length ($Vec2 { y: 4.0, x: 3.0 })
io classify (key: U32) => return case key, true of
  ^selected, true => unpack ($Just 42)
  _, _ => 0
io conditional () => return do:
  if let $Just (number, true) = $Just (42, true):
    return number
  return 0
```

## Operators and compile-time associated dispatch

Precedence and associativity are determined lexically by each operator's spelling (no `infix` declarations are needed):

- `$` (0, right) — application syntax (`f $ g x` means `f (g x)`), built into the language and available without the prelude
- `|>`… (5, left), `<|`… (5, right) — pipes
- `$`… (10, right) — multi-character `$`-prefixed operators (`$>`, `$$`)
- `or` (20, right), `and` (25, right) — short-circuit boolean words, built into the language
- `==`, `!=`, `<`, `<=`, `>`, `>=` (30, non-associative) — comparisons; other `=`, `!`, `<`, `>`-prefixed operators (`<>`, `<+>`, `<*>`, `===`, `==>`) (30, left)
- `|`… (40, left), `^`… (45, left), `&`… (50, left), shifts `<<`, `>>` (55, left), composition `>>>` (55, left) and `<<<` (55, right)
- `+`, `-`, `~`, `?`-prefixed (60, left) — e.g. `+`, `-`, `++`, `~>`, `??`
- `*`, `/`, `%`-prefixed (70, left) — e.g. `*`, `/`, `%`, `/=`
- `**`… (75, right) — exponentiation and power-like operators
- `` `f` ``, `` `mod.f` ``, `` `Type.f` `` (80, left) — backticked infix functions; `a `f` b` desugars directly to `f a b` (tighter than `**`, looser than function application, supporting local functions, closures, module-qualified names, type-associated functions, and `own` parameters)

Custom and standard symbolic operators are ordinary functions or bindings named in parentheses:

```squid
func (><) (left: U32) -> (right: U32): U32 => left * 10 + right
io answer (): U32 => 4 >< 2
```

Parenthesized operator names work in `func`, `const`, `let`, `import`/`export`, first-class value references (`(+)`), and module-qualified lookups (`ops.(++)`).

Parenthesized **operator sections** partially apply either side of a binary operator (or backtick infix call) into a single-argument function:
- Right sections `(op rhs)` desugar to `func x => x op rhs`, e.g. `(== ',')`, `(< 10)`, `(+ 1)`, `(* 2)`, `(& 0xff)`, `(>>> g)`, ``(`F32.min` 10.0)``. Unary prefix forms `(-x)` / `(-5)`, `(~mask)`, attached `(&x)`, and attached `(^xs[i])` remain prefix expressions rather than sections.
- Left sections `(lhs op)` desugar to `func x => lhs op x`, e.g. `(10 -)`, `(',' ==)`, `(f >>>)`, ``(10.0 `F32.min`)``.

The standard operators (`+`, `-`, `*`, `/`, `%`, `&`, `|`, `^`, `<<`, `>>`, `==`, `!=`, `<`, `<=`, `>`, `>=`, `|>`, `<|`, `>>>`, `<<<`) are ordinary Squid definitions in `std/prelude.sq`, implemented with `@type.call`, `@pipe`, and function composition (`f >>> g` applies `f` then `g`; `g <<< f` applies `f` then `g`). For example, `func (+) left -> right => @type.call "add" left right` and `func (|>) value -> function => @pipe value function`. User-defined operators written the same way get the same compile-time associated/trait dispatch and zero-overhead lowering.

With `@type.call "member" left right`, the left operand's type supplies `member` (either via a trait implementation or an associated function in the type's defining module); its signature determines which right operand it accepts. Use an explicit qualified call for other operand orders. A compatible left implementation wins even if its result conflicts with an annotation. `@type.call` accepts any literal member name.

Receiver syntax selects a member from the receiver's type:
`tail.contains(witness)` means the type's `contains` function applied to `tail`,
then `witness`. `tail.contains` is a bound function; `values.length` is
`Array.length values`. This lookup never falls back to an argument's type. A
lexical receiver shadows a same-named module namespace. Ordinary qualified names
such as `Array.get` and `geometry.Point.add` still work.

A pipeline or partial application reads best with the collection last, and a
dot call needs it first. `@[receiver(name)]` gives one function both forms:

```squid
type Stack a is data = $Stack { items: #[a] }

@[receiver(stack)]
pub func push (value: a) -> (stack: own Stack a): Stack a =>
  return $Stack { items: stack.items.push value }

func push_twice (stack: own Stack U32): Stack U32 =>
  stack := push 1 self
  return stack.push 2
```

The attribute names a parameter whose type is a named type. It adds the method
`Stack.push`, which takes that parameter first and the others in their written
order, with the same visibility, effects and constraints. Writing the method by
hand means the same thing, and is still the way to give it another name, order
or signature.

When dispatch fails, the diagnostic explains it. The client returns
`diagnostic.explanation` (CLI JSON: `details.explanation`): the operator, the
member looked up, and each candidate in the order dispatch considered it. A
candidate has a `side` (`left`, `builtin`, `destination` for
`@type.result`, or `receiver`), the type's spelling and an `outcome`:
`unknown_operand`, `no_member`, `incompatible` (the member rejects these
operands), `unsupported_scalar`, or `result_mismatch` (selected, but its result
conflicts with the expected type, so no later candidate was tried). Explanations hold at most four candidates
and 256 bytes per spelling; `truncated` marks cut detail. For an operator
failure, `explanation.contexts` gives up to two source operand locations, even
when dispatch is checked inside an imported generic function. For a direct type
or effect mismatch at a call, `diagnostic.contexts` gives the callee and
argument locations. These spans use UTF-8 byte offsets, like the primary
diagnostic.

```text
io answer () => return 1 + 2.5
// missing_associated; `+` (add): left U32 incompatible
```

Named constructor fields support `point.x`. A field must exist on every
constructor of its type; use a pattern when a field is variant-specific. A field
and associated function with the same name produce an ambiguity error.
`point.x := self + 1` constructs a successor and rebinds the local `point`.
Paths can mix fields and indices: `grid.rows[row][column] := self + 1`. The root
and each index are evaluated once, left to right, before the replacement; `self`
is the old value at the selected leaf. Existing aliases keep the old root. As
with plain `:=`, the replacement must be pure; use `use` first for effects. A
path that reaches an array updates that storage in place, so its root must be
unique (see [Owned updates and copies](#owned-updates-and-copies)).

Nested path updates rebuild records cleanly while preserving existing aliases
and even changing a field's type:

```squid
func set_position_x (replacement: F32) -> (source: { position: { x: U32, y: U32 }, health: U32 }) =>
  let updated = source
  updated.position.x := replacement
  return updated

io answer (): F32 =>
  let original = { position: { x: 40, y: 7 }, health: 2 }
  let changed = set_position_x 2.5 original
  return @f32.add changed.position.x (@u32.to_f32 original.health)
```

Generic functions depending on dispatch monomorphize at their uses before const
evaluation and Wasm emission, including closures and recursion. No runtime
member lookup. Dispatch whose operand types (for members and fields: the
receiver's type constructor, such as `Array` or `Point`) are already fixed
inside the function by annotations, literals, primitives or other calls resolves
once at the function itself, so the function compiles once instead of once per
caller; only dispatch on types a caller supplies is specialized per use. Each
field access through the same nominal type and field shares one accessor. For
type identity, a closed name such as `U32` or `String` can appear in an
expression as a `Type` value. `:value` supplies the type of an expression.
Compare two type values with `==` or `!=`. Aliases use their target type,
and distinct nominal types keep their own identity even if their payloads
have the same layout. Ordinary value equality still uses each value type's
`eq` implementation.

```squid
func is_word (value: a): Bool =>
  let t = :value
  #if t == U32:
    return true
  #else:
    return false
```

When only the type parameter is available, use `$NamedType`. For example,
`let item: Type a = $NamedType` lets `#if item == U32:` choose the layout
of an empty collection without creating or reading an element.

In a generic function, the Wasm backend evaluates the type comparison for
each specialization. Both arms are checked against the function's declared
types. Exported functions need enough type information to resolve dispatch,
so annotate unconstrained parameters.
`1 + 2` selects `U32.add`; `1.0 + 2.0` selects `F32.add`. Mixed operands fail
unless an implementation explicitly accepts them. `/` supports F32 and U32; U32
division truncates and a zero divisor fails/traps. Bool supports ordinary
equality. Structural equality for arrays, records and algebraic data is opt-in
through [std/equality](../../std/equality.sq) and
[compiler-derived traits](../host/derive.md).

```squid
type Count is data = $Count U32
type Other is data = $Other U32
io const same_value = 1 == 2
io const same_type = $Type 1 == $Type 2
io const same_nominal = $Type $Count == $Type ($Count 42)
io const different = $Type $Count != $Type $Other
io compare () => return do:
  let head = $Type $Count
  let witness = $Type ($Count 0)
  return head == witness
```

```squid
type Box a is data = $Box a
const Box.add = func left => return func right => return case left, right of
  $Box a, $Box b => $Box (a + b)
func twice value => return value + value
io answer (value: F32) => return case twice ($Box value) of
  $Box result => result
```

## Arrays and libraries

Arrays are the primary contiguous indexable collection type, complemented by
packed sequential arrays (`%[T]`) for dense iteration-only storage and
reversible generative sequences (`~[T]`) for persistent split/concat/reverse and
cursor-local edits. `#[]`, `#[1, 2]`, and `#[#[1], #[2]]` construct owned
`#[T]` (`Array T`) values; `%[]` and `%[1, 2]` construct owned `%[T]`
(`Packed T`) values; `~[]` and `~[1, 2]` construct owned `~[T]` (`Seq T`)
values. Fixed-length arrays use `#[N; T]` (or `#[n; T]` to tie equal lengths
across parameters), read-only borrowed slices use `&[T]` (`View T`), and frozen
shared handles use `*T` (via `@freeze value`).

Use `#[?n; T]` in a function signature to accept either a dynamic array or a
fixed-length array while preserving the caller's length information. For
example, `std/sort.sort` takes `own #[?n; a]` and returns `#[?n; a]`. Sorting
`#[10; U32]` returns `#[10; U32]`, and sorting `#[U32]` returns `#[U32]`.
The function can update elements of its owned input. Changing the length
requires a dynamic array. Multiple dynamic arguments with the same `?n`
have the same type-level length information and may have different runtime
lengths. Use `#[n; T]` when you need proof of equal lengths.

An unannotated owned parameter can also keep the caller's array type.
Indexing requires a readable or writable collection as appropriate.
An element write preserves its length. This works when a helper returns
the collection alongside another value.

```squid
func replace_first (own xs) -> (value: U32) =>
  if xs.length == 0:
    return (xs, false)
  xs[0] := value
  return (xs, true)

io run (value: U32): U32 =>
  let input: #[1; U32] = #[7]
  let (result, changed) = replace_first input value
  let output: #[1; U32] = result
  return output[0]
```

The guard lets `replace_first` accept an empty array. For dynamic arrays,
the strict checker can reuse a caller's bounds guard when every return path
preserves the same length for that result. A branch that replaces the array
with a shorter one needs a fresh proof.

For a reverse traversal, the loop already proves that `i` is below
the length. The body never runs on an empty array, so neither subtraction
can wrap. For a read relative to a starting position, check the start
before subtracting it from the length.

```squid
func reverse_digits (xs: #[U32]): U32 =>
  let result = 0
  for i in 0..xs.length:
    result := self * 10 + xs[xs.length - 1 - i]
  return result

func read_at (xs: #[U32]) -> (start: U32) -> (offset: U32): U32 =>
  if start > xs.length or offset >= xs.length - start: return 0
  return xs[start + offset]

io run (i: U32): U32 =>
  let xs = #[1, 2, 3]
  return reverse_digits xs + read_at xs i 1
```

You can name a guard and still use the range it proves. After
`let small = i < 256` and `if not small: return 0`, the assignment
`let byte: 0..256 = i` is valid. Reassigning `i` or `small` before the
test breaks that connection.

Guards also combine across variables. If you reject `i >= limit` and
`limit > 256`, the checker knows that `i` fits in `0..256`. It can
follow the comparisons in either order. Equality works in both
directions, so `i == j` and `j < 256` give the same bound on `i`.
You can also name the endpoint of `for k in 0..256` with
`let limit = 256` and use `k` as a byte inside the loop.

For a clamped read, check for an empty array before computing its last
index. For a slice, check the endpoints before borrowing, then exclude
the empty case before reading.

```squid
func clamped (xs: #[U32]) -> (i: U32): U32 =>
  if xs.length == 0: return 0
  return xs[min i (xs.length - 1)]

func first (xs: #[U32]) -> (start: U32) -> (end: U32): U32 =>
  if start > end or end > xs.length: return 0
  let view = &xs[start..end]
  if start == end: return 0
  return view[0]

io run (i: U32): U32 =>
  let xs = #[11, 22, 33]
  return clamped xs i + first xs i 2
```

To walk two arrays together, use `min (min xs.length limit) ys.length`
as the loop endpoint. To read a neighbor, skip the last iteration.
Since `i < n`, the expression `i + 1` can reach `n` but cannot wrap.
The same reasoning allows `xs[n - (i + 1)]` and `xs[n - i - 1]`.

```squid
func sum_neighbors (xs: #[U32]): U32 =>
  let n = xs.length
  let total = 0
  for i in 0..n:
    if i + 1 == n: continue
    total := self + xs[i] + xs[i + 1]
  return total

func append (xs: own #[U32]) -> (x: U32): U32 =>
  let next = xs.length
  xs := self.push x
  return xs[next]

io run (x: U32): U32 =>
  return sum_neighbors #[1, 2, 3] + append #[] x
```

Saving the length before a push gives you the new element’s index.
A call to `reserve` alone leaves that index out of bounds. For a view
such as `&xs[start..end]`, checking `end - start >= 2` after validating
the endpoints lets you read the second element directly.

Within a function, a length guard follows the full path to a nested
array. Here the guard covers both writes and the final read. Updating
the sibling field `serial` leaves the length of `xs` unchanged.

```squid
io run (i: U32): U32 =>
  let state = { table: { left: { xs: #[10u32, 11], serial: 0u32 } } }
  if i >= state.table.left.xs.length: return 0
  state.table.left.xs[i] := 6
  state.table.left.serial := 7
  state.table.left.xs[i] := self + state.table.left.serial
  return state.table.left.xs[i]
```

Replacing `state.table.left` or its `xs` field calls for a new check.
The replacement could have a shorter array. Likewise, a guard on
`state.table.right.xs` says nothing about the length on the left.

A helper that always needs a particular element can leave the length
check to its callers. In strict mode, `second` below requires at least two
elements. A literal supplies the proof in `pair`. The guard supplies it in
`probe`.

```squid
func second xs: U32 => xs[1]

io pair (i: U32): U32 => second #[0, i]

io probe (xs: #[U32]): U32 =>
  if xs.length < 2:
    return 0
  return second xs
```

Changing the guard to `xs.length < 1` leaves the call unproved. The
diagnostic points to the argument and names the access in `second`.

A requirement can follow a nested field through several helpers. Here
`first` needs a nonempty `column.values`. The compiler combines that
path with `world.table.left` and checks `world.table.left.values` at
each call to `read_left`.

```squid
func first column: U32 => column.values[0]
func read_left world: U32 => first world.table.left

io sample (n: U32): U32 => read_left { table: { left: { values: #[n] } } }
```

Passing an empty array makes the diagnostic name `table.left.values`.
A helper can return the record with a new sibling field or an updated
array element and preserve a guard on the array's length. Replacing
`table`, `left` or `values` needs a fresh proof.

For a table with uneven rows, check the row first and then the column.
The [nested row example](../../compiler-goose/tests/fixtures/index_rows.sq)
also shows how to use the row's length as the limit of an inner loop.

```squid
io edit (n: U32): U32 =>
  let state = { rows: #[#[10u32, 11], #[20], #[]] }
  let i = n / 2
  let j = n % 2
  if i >= state.rows.length: return 0
  if j >= state.rows[i].length: return 0
  state.rows[i][j] := self + 1
  return state.rows[i][j]
```

Editing a cell leaves the lengths unchanged. After removing a cell,
check the row's current length before indexing it again.

A proof that crosses a function call can track **32 named fields**.
Count the full path, including any fields added by forwarding. At 33
fields the compiler drops that proof. Strict mode reports
`index_proof_required` if no other proof succeeds. Runtime mode keeps
a bounds check wherever it still needs one.

For a deep argument, bind a smaller record before the loop, check
its array length there and pass that binding to the helper. For example,
`let column = world.table.left` lets you guard `column.values.length`
once before repeated calls to `first column`. A guard inside `first`
also works, but may repeat on every call. For a returned record, use
the length on the **returned value** as the loop limit. Local guards
can follow more than 32 fields.

The replacement's type can supply the proof. In this example, `sum`
wraps a number in a `Pool` before the loop. Each iteration has a
one-element array, even when the loop replaces the entire pool.

```squid
type Pool is data = $Pool { values: #[1; U32] }
func first world: U32 => world.pool.values[0]
func sum (own world) -> (n: U32): U32 =>
  world.pool := $Pool { values: #[self] }
  let total = 0u32
  for i in 0 .. n:
    if i == 2:
      world.pool := $Pool { values: #[5u32] }
    total := self + first world
  return total
io sample (n: U32): U32 => sum { pool: 2u32 } n
```

`sample 4` returns 14. The first two iterations add 2 each and the next
two add 5 each. A helper can also install the pool before the loop.

A callback can supply that proof through its signature. Here every
`World` has a nonempty array, so `read` can safely call `head` with
any `World` it receives.

```squid
type World = { pool: { values: #[1; U32] } }
func head world: U32 => world.pool.values[0]
func read (get: World -> U32) -> (world: World): U32 => get world
io demo (n: U32): U32 => read head { pool: { values: #[n] } }
```

Changing the field type to `#[U32]` loses the guarantee even though
`demo` passes a one-element literal. Each use of `head` must satisfy
its requirement.

In strict mode you can also write a generic helper before you have
a caller for it. Here `pair` needs two values. The unused `from_pool`
passes that requirement on to whoever eventually calls it.

```squid
type Wrap a = { pool: a }
func pair s: U32 => s.values[0] + s.values[1]
func from_pool (world: Wrap a): U32 => pair world.pool
io run (n: U32): U32 => pair { values: #[n, 9] }
```

Changing the body of `run` to `from_pool { pool: { values: #[n, 9] } }`
works. Passing `#[n]` there fails at the call because `pool.values`
needs two elements. You can also pass the result of a helper that
updates the first element. With `Wrap`, `pair` and `from_pool` as above,
this version of `run` returns 42 for input 33.

```squid
type Wrap a = { pool: a }
func pair s: U32 => s.values[0] + s.values[1]
func from_pool (world: Wrap a): U32 => pair world.pool
func install (own world) -> (n: U32) =>
  if n == 0:
    return world
  world.pool.values[0] := n
  return world
io run (n: U32): U32 => from_pool (install { pool: { values: #[0u32, 9u32] } } n)
```

Both returns preserve the length of `pool.values`. Replacing the
array with `#[]` on either path loses the proof.

Here the type of `pool` is generic. An unused
helper taking `xs: #[a]` has only a generic element type, so it still
needs a guard or a length in the array type. Host entries also need
their own proof.

You can also put the check in a validator. Here `require` traps when
its argument is false. Once `exact` returns, the decoder knows that both
elements exist.

```squid
func require condition =>
  if not condition:
    return @panic "invalid packet"
  return ()

func exact (values: #[U32]) -> count => require (values.length == count)

io decode (xs: #[U32]): U32 =>
  use exact xs 2
  return xs[0] + xs[1]
```

In strict mode the checker follows the bodies of direct calls, including
imports. It can reuse a condition such as `use require (xs.length > 0)`
or a length checked against a parameter. You can compute the length
once and check it in different branches. Each path that returns normally
must establish the same bound. The validator still runs, so a packet
of the wrong length still traps.

A predicate can also tell the checker when a read is safe.

```squid
func available (xs: #[U32]) -> (at: U32) -> (count: U32) =>
  xs.has_slice at count

io pair (xs: #[U32]): U32 =>
  if not (available xs 0 2):
    return 0
  return xs[0] + xs[1]
```

Only the paths that return `true` matter for the last line. The helper
can return `false` for other reasons too, such as a malformed element.
An early `true` that skips the check would prevent the proof.

For a span, `use require (xs.has_slice start count)` validates the range
`start..start + count`. An empty range can start at `xs.length`. To read
`xs[start]` directly, the checker also needs to know that `count` is
positive.

When a record field expects a fixed length, you can name the array
before constructing the record.

```squid
type State is data = $State { slots: #[1; U32] }

func initial (n: U32): State =>
  let slots = #[n]
  return $State { slots }
```

The checker remembers the literal's length for both `{ slots }` and
`{ slots: slots }`. You can also pass the local directly to a function
expecting `#[1; U32]`. An unannotated alias keeps the length, as does
`if flag then #[1] else #[2]`. A branch that produces a different count
prevents that proof.

Writing `slots[0] := n` preserves the count. The local can still grow.
After `slots := self.push n` the new value
cannot use the original length. Writing `let slots: #[U32] = #[n]`
also discards the length. Use `#[1; U32]` when the binding itself must
stay fixed.

An explicit fixed-length result type also works with `std/array.generate`.
Use an integer literal or read the length of a sized array or view
directly with `@storage.length`. The compiler checks that the count
matches the annotation.

```squid
import * as array from "std/array"

let squares: #[4; U32] = array.generate 4 (func i => i * i)
```

To build one key per row, keep the same length in the return type.

```squid
func keys (rows: #[n; U32]): #[n; U32] =>
  return @array.generate (@storage.length rows) (func (i: U32) => rows[i] % 17)
```

An intermediate `U32` count or a `.length` method call loses the
connection to `n` for this constructor rule.

Packed arrays (`%[T]` / `Packed T`) cannot be randomly indexed (`p[i]`),
sliced (`&p[start..end]`), or linked (`^p[i]`), which allows the direct Wasm
backend to pick dense sequential layouts automatically:
- **Split-stream sums:** multi-variant data types store a dense 1-byte tag
  stream plus one contiguous payload stream per non-empty variant (no wide-tag
  padding for empty variants, and `for ev in ps: case ev of ...` fuses to direct
  tag dispatch that skips unused payload streams).
- **Structure of Arrays (SoA):** multi-field records and tuples store one
  contiguous column per field, so `for p in ps:` only loads the columns the loop
  body actually reads.
- **Flat cursors:** scalars and other single-stream elements walk a contiguous
  buffer by cursor.

`%[T]` supports comprehensions (`%[x * 2 | x <- xs]`), spreads
(`%[a, ...xs, b]`), `for` loops, `@freeze` (`*%[T]`), `fork` rollback, module
`const` values, and prelude methods (`Packed.length`, `is_empty`,
`with_capacity`, `reserve`, `push`, `pop`, `extend`, `extend_array`,
`extend_view`, `@copy`, `concat`, `to_array`, `from_array`, plus
`Array.to_packed`, `Array.from_packed`, `Array.extend_packed`).

Sequences (`~[T]` / `Seq T`) are 16-way Wasm SIMD-routed RRB trees with a
readable inline focus gap and specialized leaves (flat buffers, split-stream
packed sums, inline SoA packed records, zero-copy frozen `*#[T]` spans, and
`O(1)` `Seq.repeat` / `Seq.ramp` descriptors). They support indexing (`s[i]`),
indexed updates (`s[i] := v`), `push`/`pop`/`push_front`/`pop_front`,
`insert`/`remove`, `O(1)` `reverse`, `O(1)` `@freeze` (`*~[T]`),
`O(1)` `@copy` for flat elements through copy-on-write, `O(log_16 m)` `split`/`concat`/`slice`/`reverse_range`,
leaf-streaming `for` loops, `O(1)` `fork` rollback, comprehensions
(`~[x * 2 | x <- xs]`), spreads (`~[a, ...xs, b]`), and module `const` values.
Like `%[T]`, `~[T]` rejects contiguous views (`&s[a..b]`), refs (`&s[i]`),
links (`^s[i]`), and `truncate`.

Arrays have contiguous checked row storage. An owned `#[T]` supports in-place
element updates (`values[index] := replacement`), growth and truncation
(`@storage.push`, `@storage.pop`, `@storage.truncate`), and explicit copies
(`values.copy`). Reads of inline scalar/record rows copy their values; borrowed
read-only descriptors prevent updates to their owner while live. Copy payloads
explicitly (`values.copy`) when retaining an independent version. Exact layout
and lifetime support is in [docs/language/spec.md](spec.md).

Arrays and views share ordinary prelude members `values.length` and
`values.is_empty`. Owned arrays support `values[index]`, `values[index] :=
replacement` on a unique root, `values.copy`, `get`, and `set`. Lengths and
indices use `U32`. Indexing binds more tightly than application:
`f values[index]` passes the element to `f`. Separate an array argument with a
space (`f #[1]`), or write `f(#[1])`.

Spreads append or prepend elements into a fresh array while preserving written
evaluation order:

```squid
func prepend (value: U32) -> (values: #[U32]): #[U32] => return #[value, ...values]
func append (value: U32) -> (values: #[U32]): #[U32] => return #[...values, value]
func surrounded (values: #[U32]): #[U32] => return #[0, ...values, 99]
```

One spread is allowed, with any number of prefix and suffix elements.

Comprehensions construct owned arrays with `#[...]`:

```squid
const squares: #[U32] = #[x * x | x <- #[1, 2, 3]]
const pairs: #[U32] = #[x * 10 + y | x <- 1u32..3u32, y <- 3u32..5u32]
const selected: #[U32] = #[square | x <- #[1, 2, 3], x > 1, let square = x * x]
```

Generators run from left to right, with the leftmost as the outer loop. Later
sources and range bounds can use earlier bindings. A generator uses the same
patterns as `for`: for example, `#[id | (id, true) <- entries]` skips entries
with a false second field. A `let` qualifier can destructure a value. A Bool guard
skips the remaining qualifiers and the result expression when false. Bindings
stay inside the comprehension, and each generator source sees the scope before
its own binding. The owned backend constructs results in a checked destination
while preserving iteration and element evaluation order. Do not depend on a
particular temporary builder or
implicit snapshots of outer bindings.

`for` and comprehension generators also accept user-defined iterables. The
ordinary associated `iter` function creates a cursor once; its `next` function
returns `$Just (value, next_cursor)` or `$Nothing`. These are the usual prelude
Maybe constructors.

```squid
type Countdown is data = $Countdown U32
const Countdown.iter = func (cursor: Countdown) => return cursor
const Countdown.next = func (cursor: Countdown) => return do:
  let $Countdown remaining = cursor
  return if remaining == 0 then $Nothing
    else $Just (remaining, $Countdown (remaining - 1))

io sum count => return do:
  let total = 0
  for value in $Countdown count:
    total := self + value
  return total
```

Both operations may have effects. Each pull happens before the corresponding
body, and `break` or `return` stops further pulls. Array loops and numeric
ranges keep their direct traversal paths.

The compiler specializes a generic `for pattern in values` when the concrete
source is an array or view. It uses the same indexed traversal as a loop with
an explicit array or view type. This works inside user-defined functions as
well as `iter.from_iterable`. It does not depend on function names or an
`@[inline]` annotation. A user-defined iterable keeps its own traversal,
even when it stores an array or view internally. Explicit cursor calls keep
their ordinary meaning.

A type can also define `drive_steps`, which pushes its items to the loop. A
stream is the short way to write one:

```squid
type Countdown is data = $Countdown U32

func Countdown.drive_steps (cursor: Countdown): [U32] => produce:
  let $Countdown remaining = cursor
  for i in 0..remaining:
    yield remaining - i
```

When a type has `drive_steps`, every `for` loop and comprehension uses it. It
makes no difference whether the function holding the loop knows the type or is
generic. Keep `iter` and `next` as well if callers need to pull items by hand,
and make both give the same items.

A producer takes over the values a loop updates and hands them back at the
end. A loop over a type with `drive_steps`, or over an unannotated input in a
generic function, therefore can't update an array or view held by a borrowed
parameter. The `loop_ownership` error reports this. Update a local copy of the
part that changes and rebuild the value after the loop:

```squid
type Summary rows is data = $Summary { rows: rows, mask: U32 }

func observe items -> (summary: Summary rows) =>
  let mask = summary.mask
  for x in items:
    mask := self | (1u32 << x)
  return $Summary { rows: summary.rows, mask }
```

An array or sequence cursor borrows its input. Use `let c = values.iter`
for a read-only walk. Pulling `c.next` twice reads the same element. Use
the returned cursor for the next position. If you only need a number,
`let $Just (x, _) = values.iter.next else: return 0` leaves no cursor
keeping the input read-only. If `x` is itself an array, its storage can
still be shared with the input. For a sequence snapshot while editing
the original, use `let c = values.copy.iter`.

Pass the remaining cursor straight to a stream consumer. For example,
after `let $Just (first, rest) = values.iter.next else: return 0`,
`iter.sum rest` skips the first number. Reusing `rest` reads the same
suffix again. When you need every item, use `for x in values:` or
`iter.sum values`.

### Single-use streams

A producer sends items with `yield`. A consumer decides when it has enough
and what to return. You can get several answers from a stream in one pass.

```squid
import * as consume from "std/consume"
import * as iter from "std/iter"

func report (damage: [U32]) =>
  let hits = [n | n <- damage, n > 0]
  let summary = consume.all (consume.first (), consume.sum ())
  return use iter.reduce summary hits
```

With `#[0u32, 7u32, 9u32]`, the result is `($Just 7, 16)`. The first
consumer stops at 7. The sum still needs 9, so the producer keeps running.
With no hits you get `($Nothing, 0)`. Add more consumers to the tuple
to collect more results in the same pass.

Try `squid run examples/streams.sq summary 7`. The example uses a `produce:`
block to send the same hits and prints the two numbers as `#[7, 16]`.
With `run` in place of `summary`, the first hit ends the whole traversal.

A stream can stop before a later element traps or performs an effect.
An eager array operation produces its whole result before the next step
runs. Stream traversal alone guarantees neither SIMD nor allocation removal.

A `for` loop can consume a push source directly. For example, this function
sums values from successive groups and stops each group at the first zero.

```squid
import * as iter from "std/iter"

func sum_prefixes (rows: #[#[U32]]): U32 =>
  let total = 0u32
  for[group] row in iter.from_iterable rows:
    for x in [n | n <- row]:
      if x == 0: continue[group]
      total := self + x
  return total
```

The inner producer stops at the jump. The outer producer then resumes
with the updated total. The loop needs no intermediate collection. You
can also name a pipeline with `let` or write a source function that takes
a consumer and an owned seed. A generic loop also works when different
calls supply an array, a view, a cursor or a producer.

The opening delimiter of a comprehension chooses its destination.
For example, `func pack (xs: [a]): %[a] ! { | e } => %[x | x <- xs]`
collects a packed array. Use `~[x | x <- xs]` for a sequence or
`#[x | x <- xs]` for an ordinary array. A loop with an empty destination
like `let out = %[]` also keeps that representation as it adds items.

Write `[U32]` for a stream of unsigned integers. An input parameter with
this annotation accepts a collection or view directly. The function can
traverse it once. A returned stream defers traversal until its consumer
starts.

```squid
func squares (xs: [U32]): [U32] =>
  [x * x | x <- xs]

func first_square (xs: &[U32]): U32 =>
  for x in squares xs:
    return x
  return 0u32
```

The early return stops the source after the first element. No array of
squares is built. Passing a stream evaluates its argument once and leaves
traversal to the consumer. For example, `iter.chain left right |> iter.take 1`
leaves the driver for `right` unopened if `left` supplies an item.

To traverse a source twice, call its producer function
twice or explicitly collect the items. A second read of a named stream
on the same path reports `spent_value`. Separate branches can each take
the stream when only one branch runs. Assigning a stream to another
name moves its one traversal, including any borrow of the input.

```squid
import * as iter from "std/iter"

func append_sum (input: own #[U32]): #[U32] =>
  let source = iter.from_array input
  let next = source
  let total = iter.sum next
  input := self.push total
  return input
```

Here the read of `next` finishes before the push. Reading `source`
again would spend the same traversal twice. In a generic function,
`(items: [a])` already asks for an iterable source. A `where` clause
can focus on the item operations, for example `where { Eq a }`.

A local function that closes over `next` gets its one traversal.
It can run once. If a callback needs to run repeatedly, create the
stream inside it. For example, `func () => iter.sum (iter.from_array input)`
starts a new traversal on every call. Collect the items first when
restarting the producer would repeat effects.

The consumers in `std/iter` take a stream input. Pass a collection directly
to `iter.sum` or `iter.count`. A stream comprehension like
`[expr | x <- source, guard]` selects or transforms items without building
an intermediate array. It supports the same patterns, ranges and guards as
an array comprehension. Traversal starts when the consumer runs, and a
short-circuiting consumer stops all the generators.

```squid
import * as iter from "std/iter"

func sum_squares (n: U32): U32 =>
  return [x * x | x <- 0u32..n] |> iter.sum

func sums_of_three (xs: &[U32]): #[U32] =>
  return iter.windows 3 xs |> iter.map iter.sum |> iter.collect_array
```

Each window is a borrowed slice. Passing `iter.sum` to `iter.map` sums each
one in place. For `#[2, 3, 5, 7]` the two sums are `#[10, 15]`.

Give `collect` a destination type to choose a builder. The same producer
can build an array, a packed array, a sequence or a user-defined collection.
For example, the annotation here selects `Array.collect`.

```squid
func doubles (n: U32): #[U32] =>
  return produce collect:
    for i in 0..n:
      yield i * 2
```

A type can define its own builder, such as `Count.collect (xs: [U32]): Count`.
An effectful producer uses `use xs <- produce collect:` inside its handler.
If the surrounding code leaves the destination open, call a specific
builder such as `iter.collect_array`. The compiler can follow the input
length through a typed helper, even when it captures a scalar such as
`factor`.

```squid
import * as iter from "std/iter"

func scale (factor: U32) -> (xs: [U32]): [U32] =>
  [x * factor | x <- xs]

func multiples (n: U32): #[U32] =>
  return iter.range 0 n |> scale 3 |> iter.collect_array
```

Each input contributes one scalar, so the compiler can reserve space for
`n` items once and skip the growth check on each push. The same optimization
works for arrays and views, nested helpers and simple `iter.map` calls.
It depends on the compiler seeing the source, each transformation and
the collector together. Look for `reason=stream_collect` in the compiler's
`--report-alloc` output. The stream still makes just one pass.

When a stream yields arrays, collecting it gives you a new outer array.
You can append and pop rows, but a row may still be shared with the
input. Copy just the row you want to edit with `let draft = row.copy`.
If every row needs to change, use `rows.copy` on an existing array or
`#[row.copy | row <- source]` to copy rows as a stream yields them.
A copy detaches each writable row even if two positions held the same
array. If the rows contain views, the views still read their original
storage. Copying an array of views keeps those borrows alive.

If you're building rows from scratch, yield them directly. The resulting
array owns each new row, so the caller can edit it in place.

```squid
func table (n: U32): #[#[U32]] =>
  return produce collect:
    for i in 0..n:
      yield #[i, i + 1]
```

You can also name a new row inside the loop and `yield row` on its last
use. To keep using the same row for several iterations, `yield row.copy`
gives each position an independent copy.

You can separate the producer and collector in the same module. The
compiler checks what each `yield` gives the caller, even through the local
name `source`. The two rows returned by `table 2` can be edited independently.

```squid
func pairs (n: U32): [#[U32]] => produce:
  for i in 0..n:
    yield #[i, i + 1]

func table (n: U32): #[#[U32]] =>
  let source = pairs n
  return collect source
```

Prefer `produce` when you supply the rows. The consumer chooses what to
keep, and its state can contain a row you just lent it. A hand-written
driver must leave that state private. For example, `give` can pass a row
to either `iter.last` or `collect` because `s` is generic.

```squid
func give (row: #[U32]) -> (step: own s -> (#[U32] -> Step s)) -> (init: own s): Step s =>
  return step init row
```

`iter.zip` and `iter.zip_with` pair arrays, views and sequences in any
combination. They use `.at` on each side and stop at the shorter input.
For a single pass over sequences use `for (x, y) in zip (xs, ys):` so
each input can walk its leaves in order. This also works for packed
arrays, which have no random access. For arrays and views the compiler
can use the shorter length when collecting scalar pairs or mapping each
pair to a scalar. It also applies `iter.skip` and `iter.take` in pipeline order.

```squid
import * as iter from "std/iter"

func page (xs: #[U32]) -> (ys: &[U32]): #[U32] =>
  return iter.zip xs ys
    |> iter.skip 3
    |> iter.take 5
    |> iter.map (func (x, y) => x + y)
    |> iter.collect_array
```

With ten items on the left and six on the right, `page` skips three
pairs and collects the remaining three. Swapping `take` and `skip` would
leave two. Skipping more items than the source contains leaves an empty
array. Taking zero items never starts the source.

For a forward, reversed or stepped range, a scalar array or a view,
`iter.skip` can jump
directly to the first item you need. For example, this sum visits only
the last eight values of a million-item range.

```squid
import * as iter from "std/iter"

func sum_tail (): U32 =>
  return iter.range 0 1000000 |> iter.skip 999992 |> iter.sum
```

The compiler can also skip through simple, nontrapping maps, typed helpers
and zips with both inputs in bounds. An earlier `iter.take` still gets
to stop the source at its limit.

An upstream map that can trap or has effects must still run on skipped
items. Look for `reason=stream_skip` in `--report-alloc` to see which
loops can jump.

#### Skipping matches of a filter

`iter.skip` counts **matches** when it follows `iter.filter`. On a
consecutive `U32` range, Squid can sometimes compute the position of
the next match directly.

```squid
import * as iter from "std/iter"

func page_of_matches (offset: U32): #[U32] =>
  return iter.range 5 35
    |> iter.filter (func i => i % 3 == 2)
    |> iter.skip offset
    |> iter.take 3
    |> iter.collect_array
```

`page_of_matches 4` skips 5, 8, 11 and 14, then returns `#[17, 20, 23]`.
The compiler starts the loop at 17 and advances by three. It can also
narrow the range for a comparison such as `i >= cutoff` or `i < limit`,
and recognize low-bit tests such as `(i & 3) == 1`. Look for
`reason=stream_filter_seek` in `--report-alloc`.

The same rule applies to a guarded stream comprehension or a producer
that calls a predicate once and yields the original item when it passes.
For example, the following skips four matches and returns `#[17, 20, 23]`.

```squid
import * as iter from "std/iter"

func page (): #[U32] =>
  let matches = [i | i <- iter.range 5 35, i % 3 == 2]
  return matches |> iter.skip 4 |> iter.take 3 |> iter.collect_array
```

A pure predicate can still need to read every item. For example, an
array of scores can have any number of even values in its first ten
slots. A map that changes the range values or a take before the filter
can also prevent this optimization. Effectful predicates and operations
that might trap, such as a remainder with an unknown divisor, still run
in order.

Filters and data-dependent stops can leave the output size unknown.
Collection then grows on demand. If you have a useful estimate, supply
it with `iter.collect_array_with_capacity estimate`. The estimate never
limits how many items the stream can yield.

#### Seeking in filtered data

For repeated queries on the same array or view, `iter.indexed_filter`
builds an index of matching positions. You can read the pages in any order.

```squid
import * as iter from "std/iter"

func example (limit: U32): U32 =>
  let scores = #[15u32, 72u32, 34u32, 81u32, 60u32, 42u32, 95u32]
  let hits = iter.indexed_filter (func x => x >= limit) scores
  let later = hits |> iter.skip 2 |> iter.take 2 |> iter.sum
  let first = hits |> iter.take 2 |> iter.sum
  return later + first
```

With a limit of 50, `hits.length` is four. The first query starts at
60 and sums 60 and 95. The second sums 72 and 81. Neither query calls
the predicate again.

Building the index runs the predicate **immediately on every element**,
in order, even if you only read one page. It borrows the source and stores
one `U32` position per match. A skip then takes constant time and each
item read looks up its original row. Finish using the index before
changing the source.

If you don't know how many rows will match, replace `iter.indexed_filter`
with `iter.adaptive_filter` to minimize the stored index size. All three
indexes support the same page queries, `hits.length` for the match count and
`hits.index_bytes` for the logical size of the index, excluding the rows
and unused capacity.

| Index | Storage | Starting a page |
|---|---|---|
| `iter.indexed_filter` | 4 bytes per match | Read the matching position directly |
| `iter.bitmap_filter` | 8 bytes per 64 rows plus 4 bytes per 512 rows, rounding each group up | Search cumulative counts, then select a bit within one block |
| `iter.adaptive_filter` | Smallest payload among positions, bitmap and mixed blocks | Use the selected index |

The adaptive builder starts with 16-bit positions relative to each
512-row block. If the total stays at or below two matches per block
on average, global positions cost at most as much as the block directory
alone. In that case the builder never allocates a bitmap. Once the total
exceeds that limit, it converts the positions to bits and continues
without repeating any predicate calls.

A mixed index stores sparse blocks as local positions and dense blocks
as bitmap words. Empty and full blocks need only a directory entry.
The builder includes the directory cost when comparing layouts. It
reuses the bitmap buffer by moving dense words to the front, so the
buffer can retain unused capacity.

For example, consider 65,536 rows with 16,384 matches. With 128 matches
in every block, the whole bitmap wins at 8,704 bytes. With alternating
blocks of 252 and four matches, the mixed layout uses 5,632 bytes.
Both support the same `iter.skip` and `iter.take` queries. Code that
pattern matches on the index can encounter `$iter.Blocks` as well
as `$iter.Positions` and `$iter.Bitmap`.

A bitmap first estimates the starting block from the requested offset
and total match count. When matches are evenly distributed, checking the
counts around that block is enough. If the estimate misses, a four-way
search finds the correct block. Mixed indexes go straight to that search.
Both read the page in order across block boundaries. Choose
`iter.indexed_filter` for frequent individual lookups when you can afford
four bytes per match.

Use `iter.filter` for a single pass or to stop the predicate early.
If you read the same pages thousands of times, `array.filter` can be
faster because it stores the matching rows together. Indexing saves
the most storage when the rows are large and you already need to keep
them.

#### Seeking in a custom producer

If your producer can start at an item offset, wrap its factory with
`iter.seekable`. The factory takes a zero-based `U32` offset and returns a
stream. This example starts a cursor at the requested row.

```squid
import * as iter from "std/iter"

func rows (length: U32) -> (offset: U32): [U32] =>
  return produce:
    let i = offset
    for ever:
      if i >= length: break
      yield (i * 3 + 1)
      i := self + 1

func page (offset: U32): #[U32] =>
  return iter.seekable (rows 10)
    |> iter.skip offset
    |> iter.take 2
    |> iter.collect_array

func window (offset: U32): #[U32] =>
  return iter.seekable (rows 20)
    |> iter.skip 2
    |> iter.take 7
    |> iter.map (func x => x * 2)
    |> iter.skip offset
    |> iter.collect_array
```

`page 7` opens at row seven and returns `#[22, 25]`. `page 10` and
`page 11` both return an empty array. A downstream `iter.take 0` never
opens the producer. A `for` loop over `iter.seekable (rows 10)` starts at
zero and honors `break`.

`window 5` opens at row seven and returns `#[44, 50]`. The second skip
advances five rows inside the seven-row window, leaving two to map.
`window 7` discards the entire window, so the compiler can leave the
producer unopened. You can also start with `iter.map` or `iter.take`
directly on the wrapper.

Squid combines skips when it can see the pipeline and prove that any
intervening mapper is pure and cannot trap. Simple arithmetic lambdas
and named functions work. A mapper that logs each row or divides by a
row value still runs on skipped rows. A filter that always returns
`true` lets the factory receive the requested offset. Other predicates
require a separate proof about the values the producer yields.

A helper can take a typed stream and return another one. This example
uses the same `rows` factory.

```squid
import * as iter from "std/iter"

func rows (length: U32) -> (offset: U32): [U32] =>
  return produce:
    let i = offset
    for ever:
      if i >= length: break
      yield (i * 3 + 1)
      i := self + 1

func double (xs: [U32]): [U32] => [x * 2 | x <- xs]

func first (n: U32) -> (xs: [U32]): [U32] => xs |> iter.take n

func tail (offset: U32): #[U32] =>
  return iter.seekable (rows 20)
    |> double
    |> first 9
    |> iter.skip offset
    |> iter.collect_array
```

`tail 7` opens at row seven and returns `#[44, 50]`. For `tail 9` the
whole window is discarded. Squid can follow a helper that forwards
the consumer and seed unchanged, a one-to-one comprehension, or a
short sequence of bindings that builds a stream. It also checks simple
calls inside a mapper, including imported functions. An `@[noinline]`
arithmetic function can stay out of line and run only on retained items.

A helper that chooses between producers at runtime, yields extra rows,
or hides the traversal behind an unknown function can require walking
the prefix. The same applies when the compiler reaches its analysis
limit. Your code should work for any valid starting offset.

A producer type can also implement `stream_from` directly.

```squid
import * as iter from "std/iter"

type Progression is data = $Progression { length: U32, stride: U32 }

func Progression.stream_from (source: Progression) -> (offset: U32): [U32] =>
  return [i * source.stride | i <- offset..source.length]

func tail_sum (offset: U32): U32 =>
  let source = $Progression { length: 10, stride: 3 }
  return source |> iter.skip offset |> iter.sum
```

Only opt in if skipped items can be omitted safely. Squid checks the
factory's type. The producer is responsible for returning the correct
suffix, including for offsets past the end. Use an ordinary stream when
skipped items must still run effects or checks.

#### Writing producers with `produce:`

Use `produce:` to return a lazy push source. The body starts when a
consumer asks for items. The default form needs no import.

```squid
func pair (x: U32) => produce:
  yield x
  yield x + 1

func first_over (limit: U32): U32 =>
  for x in pair 7u32:
    if x > limit: return x
  return 0u32
```

`first_over 6` returns 7 without evaluating `x + 1`. A `break` also stops
the source, while `continue` asks for the next item. The compiler handles
the consumer state and stop signal. Inside the producer, `return ()`
finishes the source early.

For byte input, `bytes.byte_offsets needle input` produces the positions
of matching bytes. `bytes.lines input` yields borrowed lines without
copying them. To parse unsigned decimals, `bytes.u32_lines input` yields
one `Maybe U32` per line. A blank line, invalid digit or overflow gives
`$Nothing`. A final newline does not add a row.

```squid
import * as bytes from "std/bytes"

func sum_valid (input: &[U8]): U32 =>
  let total = 0u32
  for $Just n in bytes.u32_lines input:
    total := self + n
  return total
```

The loop skips invalid rows. To stop at the first one, use
`bytes.fold_u32_lines input 0u32 (func sum -> n => sum + n)`. It returns
`$Nothing` as soon as parsing fails.

Supply a function after `produce` to transform or consume the source.
The function receives the whole source once. Here `doubled` uses `iter.map`
to transform each item lazily. The eager builder `iter.collect_array` runs
the source immediately and returns an owned array.

```squid
import * as iter from "std/iter"

func doubled source => source |> iter.map (func x => x * 2u32)

func doubled_pair (x: U32) => produce doubled:
  yield x
  yield x + 1

func values (x: U32) => produce iter.collect_array:
  doubled_pair yield x

func sum_items source => return use source |> iter.fold (func acc -> x => acc + x) 0u32

func total (x: U32) => produce sum_items:
  doubled_pair yield x
```

`for x in doubled_pair 7u32:` visits 14 and 16. Breaking after 14 skips
the second yield. Calling `values 7u32` returns `#[14, 16]`. The forwarding
statement `doubled_pair yield x` sends the transformed items straight to
the collector. The custom eager builder `sum_items` consumes the source
with a fold, so `total 7u32` returns 30 without building an array.
The explicit pass-through builder `iter.stream` still works.

Use a scoped builder to send some items to an outer consumer while
producing a local result. A helper can send items to either destination.

```squid
import * as consume from "std/consume"
import * as iter from "std/iter"

func pair (x: U32) => produce:
  yield x
  yield x + 1

func numbers (limit: U32): #[U32] =>
  let source = produce[outer]:
    let picked = produce[inner] scoped consume.first ():
      yield[outer] 7u32
      pair yield[inner] 8u32
      yield[outer] 99u32
    let $Just x = picked else: return ()
    yield x + 1
  return source
    |> iter.take limit
    |> iter.collect_array
```

`numbers 3` returns `#[7, 9]`. The inner builder accepts 8 and stops.
That skips the second yield in `pair` and the 99 in its caller. The outer
producer resumes with `$Just 8`. With `numbers 1`, accepting 7 stops the
outer producer immediately, so the helper never runs. With `numbers 0`,
neither producer starts.

Name a producer with `produce[outer]` only when you need to address it.
`yield` sends one item to the nearest producer. `yield[outer]` targets the
enclosing producer named `outer`. Use `pair yield 8u32` or
`pair yield[inner] 8u32` to forward a whole source to that destination.
The helper gets the consumer and its current state. It cannot look up a
label in the caller. The same `pair` works in a pipeline, in a loop and
as a helper. The [nested benchmark](../../benchmarks/stream-control-flow/README.md)
checks that forwarding it needs no indirect calls.

`produce scoped` runs immediately in a `let` binding. Use `consume.array ()`
to collect an owned array, or supply your own `(initial, step, finish)` tuple.
The step returns `continue_with` or `stop_with` and the finalizer consumes
the resulting state. An outer stop skips the inner finalizer. A regular
`produce builder:` can defer execution, so its body gets a fresh
destination. A plain `do:` opens a separate result scope. Keep emissions
in statement suites, loops and conditionals.

One stream has one accumulator type. The accumulator is the state a loop
passes from one item to the next. If one branch forwards `xs` directly
and another loops over `xs` with a counter, the two branches ask for
different state. Move the choice inside the loop so both paths carry
the same counter.

```squid
func select (every: Bool) -> (xs: [U32]): [U32] => produce:
  let index = 0u32
  for x in xs:
    index := self + 1
    if every or index % 2 == 0:
      yield x
```

To share a source definition across consumers with different accumulator
types, declare the step and the owned initial state as parameters of a named
source function and pass them to the comprehension.

`std/array` provides structural and higher-order array operations with the
collection last for pipelines:

```squid
import * as array from "std/array"

io answer (): U32 =>
  let joined = array.concat #[1, 2, 3] #[4, 5]
  let middle = array.slice 1 3 joined       // #[2, 3, 4]
  let doubled = array.map (func value => value * 2) (array.filter (func value => value > 2) middle)
  return array.fold_left U32.add 0 doubled  // (3 + 4) * 2 = 14
```

`array.concat` and `array.slice start count` copy selected elements into
independent storage.

Direct array reads and updates check bounds at runtime and fail during constant
evaluation for an invalid index. `values.get(index)` returns `$Just value` or
`$Nothing`; `values.set(index)(replacement)` returns `$Just updated_array` or
`$Nothing`. These are ordinary functions, including their bounds checks. A guard
such as `if index < values.length:` is also useful. With strict index checking,
the compiler can prove a read or update from the guard. For example,
`if state.at + 1 < values.length:` justifies `values[state.at + 1]` while the
index and bound remain valid. Unsigned addition can wrap, so that comparison
alone cannot justify `values[state.at]`.

For a view of a span, first reject `span.start > packet.bytes.length`, then
reject `span.count > packet.bytes.length - span.start`. After both checks,
`&packet.bytes[span.start..span.start + span.count]` is in bounds. Checking
the sum alone can miss overflow.

`@array.length`, `@array.get`, and `@array.set` are the underlying array
primitives. `@array.fill count value` evaluates the fill value once;
`@array.generate count generator` calls a pure `U32 -> T` generator in ascending
index order. Empty array literals `#[]` can need an explicit `#[T]` (`Array T`)
annotation.

`array.flatten ranges payload` copies selected ranges from one readable payload
into an independent destination. Each range has `start` and `count` fields;
bounds and total length are checked before copying.
`array.flatten_read read
length ranges` accepts a pure indexed reader over the
same range representation. This avoids retaining an array of borrowed child
collections.

```squid
import * as array from "std/array"
io answer () => return do:
  let payload = #[10, 20, 30, 40]
  let ranges = #[{ start: 1, count: 2 }, { start: 0, count: 1 }]
  let copied = array.flatten ranges payload
  if copied.length < 3: return 0
  return copied[0] + copied[1] + copied[2]
```

### Ordering positions

`index.order_u32` returns the positions of keys in ascending order.
Equal keys keep their original order. Given `#[n; U32]`, the result
is `#[n; Index n]`. Both the order and the keys have length `n`, so
each position can index either array. The [standard library example](../../std/README.md#natural-ordering-and-sorting)
uses this to reorder labels. Import `std/index` for these operations
alone. If you also sort values, `std/sort` exports both ordering helpers.

For a dynamic array, `@storage.with_indices` gives its length a name
scoped to the callback. Use the positions inside that callback and
return the computed values.

```squid
import * as index from "std/index"

func ranked (keys: #[U32]): #[U32] =>
  return @storage.with_indices keys (func domain => return do:
    let order = index.order_u32 domain
    return #[domain[i] | i <- order]
  )
```

The scoped positions cannot escape or index an unrelated dynamic
array. To save plain numeric positions, convert them with
`index.to_u32` from `std/index`. This loses the length proof.

For several floating-point keys, start with `index.all` for an array
or `index.all_view` for a view. Apply `index.reorder_f32` from the least
significant key to the most significant. Each pass preserves the
previous order on ties. This example sorts by x, breaking ties by y.

```squid
import * as index from "std/index"

func order_xy (x: #[n; F32]) -> (y: #[n; F32]): #[n; Index n] =>
  let by_y = index.reorder_f32 (func i => y[i]) (index.all y)
  return index.reorder_f32 (func i => x[i]) by_y
```

If you implement a [radix sort](../../compiler-goose/tests/fixtures/radix_indices.sq),
strict mode can also prove the write to each bucket. Start with every
position exactly once, count the keys and turn the counts into starting
offsets. Visit the same positions and advance each bucket by one per
write. Both traversals must use the same pure key function. See the
[counting pass rules](../compiler/INDEX_PROOFS.md#counting-passes).

### Owned updates and copies

Arrays are owned values backed by storage, while records, tuples, sums, and
scalars are plain values. `:=` is the only update statement:

- `name := value` and `name.path := value` build a successor and rebind the
  local; prior snapshots keep the old value. A path that reaches an array is
  written in place, which is the successor only when nothing else can observe
  the old root. The compiler proves uniqueness inside the function and rejects
  aliased updates with `aliased_update`: take `values.copy` first to keep the
  old value, or end earlier borrows before updating.

A root is unique after it is bound to an array literal, a comprehension,
`values.copy`, or a fresh `@array` result (`fill`, `generate`, `set`, `concat`,
`slice`, `flatten`), and it stays unique across its own `:=` updates. A record
local is unique along a path when every array the path passes through is. The
root can be borrowed through another name, a pattern, a closure or an
element such as `let row = grid[r]`. While that reader is live, an update
must leave everything it can observe unchanged. Reading a plain element
or the length does not create an alias.

A value moves at its local's last read. When the local is named for the last
time and that read binds it to another name, puts it in a record, an array or
a constructor, stores it with `:=`, or returns it, the new
holder is unique if the local was: `let cells = #[0, 0]` followed by
`let grid = $Grid { cells: cells, width: 2 }` leaves `grid.cells` unique when
`cells` is not read again. A read is the last one when nothing on any path
after it reads the local: not a later statement, a closure made later, or a
loop that carries it. Inside a loop only a local bound in the same iteration
moves. Parameters are borrowed unless marked `own`, and constants are never
unique; what crosses a call is described under "Ownership across calls" below.
Branches keep uniqueness only when every arm that continues keeps it; an arm
that returns contributes nothing. A loop carry is unique when its first value
and every value it carries back are.

When a local array or sequence owns its rows all the way down, you can
take one row on the container's last read. A direct binding or return
can use indexing or `.at`. The caller of `second` below can update the
result in place. If you also need the original collection, use
`(rows.at 1).copy` to make an independent row.

```squid
func second (n: U32): #[U32] =>
  let rows: ~[#[U32]] = produce collect:
    yield #[n]
    yield #[n + 1]
  return rows.at 1
```

You can read back a number or Boolean you just assigned to a field. For
example, after `box.serial := next_serial self` and `world.box := box`,
`let serial = box.serial` leaves `world` free to pass to an `own` parameter.
Squid knows the type of the replacement even when the rest of `box` is
inferred. Reading a sibling array through `box` would keep the storage live.

```squid
func set_second (items: own #[U32]) -> (value: U32): #[U32] =>
  items[1] := value
  return items

io successors () => return do:
  let rows = #[1, 2, 3]
  let before = rows.copy
  let updated = set_second rows 20
  return before[1] + updated[1]
```

`successors` returns 22: `before` is a copy and keeps the old element, while
`set_second` takes ownership of `rows` and updates it in place. Without
`.copy`, `let before = rows` would make `rows[1] := 20` an `aliased_update`
(and passing `rows` to an `own` parameter an `own_argument`). Under the value
restriction, only a `let` bound to a syntactic `func` generalizes, so every
non-`func` local (including any storage-holding local) keeps one type and its
updates and reads always agree.

### Ownership across calls

A function's result belongs to its caller alone, and a call only borrows
its arguments. So a local stays unique after it is passed to a function,
and what a function returns can be updated in place with `:=`:

```squid
func scaled (rows: Array U32) -> (k: U32): Array U32 => return #[x * k | x <- rows]

io run (n: U32) : U32 => return do:
  let rows = #[1, 2, 3]
  let more = scaled rows n
  if more.length == 0: return 0
  more[0] := 9
  rows[1] := 5
  return more[0] + rows[1]
```

For that to hold, each `return` must give a value nothing else holds: a
fresh value, or a local that alone holds its value. A parameter, a field of
one, an element read out of an array of arrays, a module constant, or a
record that puts one array in two fields is `result_not_owned`. Return
`values.copy` of it, or take the parameter over with `own` (below). A
literal is a fresh value each time; a module constant is one shared array.

Two kinds of function are not held to this, and their results are not
taken to be unique either:

- an `io` entry function, whose result goes to the host, which copies it;
- a trait's member, which passes on what the chosen implementation
  returns. Implementations are held to it. One with type parameters is
  checked for the types it is used with: `{ get: func box => box.items }`
  can give a number away, but an array needs `@copy box.items`. For a
  member that is not written as a function or a function's name, such as
  `{ get: read 3 }`, the type decides: if an array in the result can come
  from an input, write `func box => @copy (read 3 box)`.

A generic function is checked at the types it is used with:
`func twice (own box: Box a) => (box.items, box.items)` may give a number
twice, but for an array the second use needs `box.items.copy`. The error
stands at the place in the generic function and names what is wrong there.
The check follows branches, loops and early returns. Where it cannot tell two
reads apart, such as `rows.at i` and `rows.at j`, it counts them as the same row
and asks for a copy.
A call can break the rule too: when `keep_both` puts its argument in two
places of its result, neither place is a value of its own, and the same goes
for `Array.create 3 row` with an array `row`, which gives one row three
times (`#[row.copy | _ <- 0..3]` makes three), and for a stream or a function
that gives `row` each time it is asked, such as `iter.repeat 3 row`. To close
a gap in an array of arrays, use `rows.swap`, which copies no row:
`rows[to] := rows[from]` leaves one row in two places.

A helper can store a row once and still let the caller edit it. For
example, `shelve` takes ownership of the shelf and only reads the row.
The call below is the last use of `row`, so its storage can move into
the shelf without a copy.

```squid
type Shelf a is data = $Shelf { rows: #[a] }

func shelve (s: own Shelf a) -> (row: a): Shelf a =>
  s.rows := self.push row
  return s

io example (n: U32): U32 =>
  let row = #[n]
  let shelf = shelve ($Shelf { rows: #[] }) row
  if shelf.rows.is_empty or shelf.rows[0].is_empty: return 0
  shelf.rows[0][0] := 12
  return (shelf.rows.at 0).at 0
```

If `shelve` pushed `row` twice, editing one row would also change the
other. Use `self.push (@copy row)` for the extra occurrence. A push in
each arm of an `if` is fine when only one arm can run.

A generic function that gives a value to an effect operation follows the rule
for kept values below: with an array, the value must be a copy, or an `own`
input or local that is not read again (`kept_value`). A function that only
passes on what it was lent is judged where it is called. A handler that answers
an operation with the same array each time is refused too; answer with
`@copy row`.

A result whose type owns no array is not checked: a number, a view, a
function, a type variable. Every owned array `#[T]` (`Array T`) follows these
rules: a function returning one returns its own, and an `own` parameter takes
an array nothing else holds. A type that hides its representation follows them
as well: an importer cannot see the array in a `BitSet`, but still passes one
to an `own` parameter only when nothing else holds it. `@copy set` makes a
separate one to edit. A `for` over such a value lends it out until the loop
ends. Keep a running total in a local, not in a field beside the value, if you
edit the value afterwards.

**Names that borrow.** Binding a name to something a local still holds
shares it only while the name is in use:

```squid
func step (own access) =>
  access.response := self.push 1u32
  return access

func next (own access) =>
  let response = access.response
  let size = response.length
  access := step access
  return (size, access)
```

That holds when the name's value went nowhere else (it was not bound to
another name, captured, stored or returned) and nothing else came to hold
the local meanwhile. A name rebound with `:=` does not give back. The
name gives back when the statement that read it last is done, or already
when the call that read it last has returned, so `return (count frame,
access)` hands back an `access` that `frame` borrowed from. A name that
nothing reads borrows nothing. Several names may borrow from one local at
once, the whole of it or a field each.

An inferred method or helper can return part of a borrowed input. For
example, `rows.at 0` borrows the first row when the caller still owns
`rows`. Copy just that row before passing it to a function that changes it.

```squid
func grow (own row) => row.push 9u32

func grow_first rows =>
  let row = (rows.at 0).copy
  return grow row
```

Calling `grow_first #[#[7u32]]` returns `#[7u32, 9u32]`. The input keeps
its one-element row. Dropping `.copy` gives `own_argument` when the caller
supplies the array type. That is so too if `grow` names its type, as in
`own row: #[U32]`, or if the function changes or returns the row itself.

If you already own the collection and its rows, a last read can move
one row out. A temporary works the same way. In
`let row = (#[#[7u32]]).at 0`, you can edit `row` directly. In
`let row = (#[x, x]).at 0`, both slots refer to the same `x` and the
read borrows it.

A helper can also make the copy for its caller. For instance, each
row in this comprehension is independent, so the caller can edit the
returned row even if it keeps using the input.

```squid
func first_enabled (rows: #[#[a]]) -> flags =>
  let enabled = #[(@copy row) | (row, true) <- zip (rows, flags)]
  return enabled.at 0
```

This example requires at least one enabled row. Returning an input row
on another path would keep it borrowed. If the rows contain views, the
views in the copy still borrow their original storage.

For `box.choose rows`, the result may borrow from either `box` or `rows`.
The selected method determines which input matters. If it returns
`rows.at 0`, copying `box` leaves that row shared. To edit just that row,
use `let draft = @copy (box.choose rows)`. Copying the result also works
when the method returns the same row twice and you need independent rows.

A borrowed value needs no name. The result of a call that borrows its
arguments is given back as soon as what is written around it is done with
it, when that keeps nothing:

```squid
func count_then_step (own access) =>
  let total = 0u32
  for stack in access.stacks:
    total := self + stack.count
  access.stacks := self.push { count: 1u32 }
  return (total, access)
```

A slice (`&rows[a..b]`) borrows its owner's elements for reading.
Assigning through its index is a type error, including through a slice
stored in a record or passed to a generic writer. After the last read, the
owner can be updated with `rows[i] := next`. You can also write while
slices are live if each write is provably outside all of them.
The end of a slice is exclusive, so both writes here leave the first
element untouched. This returns 11.

```squid
func keep_first (): U32 =>
  let values = #[11, 12, 13]
  let first = &values[0..1]
  values[1] := 9
  values[2] := 10
  if first.length == 0: return 0
  return first[0]
```

Two slices can overlap each other. The write must miss both until you
finish reading one of them. Here index 2 lies in the gap. After reading
`left` for the last time you can also update index 0 while `right` is
still live.

```squid
func two_views (): U32 =>
  let xs = #[10, 11, 12, 13, 14]
  let left = &xs[..2]
  let right = &xs[3..]
  xs[2] := 20
  if left.length == 0 or right.length == 0: return 0
  let saved = left[0]
  xs[0] := 42
  return saved + right[0] + xs[2]
```

The compiler follows nested record fields. Here the two slices leave a
gap at index 2. Updating `serial` preserves both borrows, so the second
write must still fall in the gap.

```squid
func nested_views (): U32 =>
  let state: { left: { xs: #[5; U32], serial: U32 } } =
    { left: { xs: #[10, 11, 12, 13, 14], serial: 0 } }
  let left = &state.left.xs[..2]
  let right = &state.left.xs[3..]
  state.left.xs[2] := 6
  state.left.serial := 7
  state.left.xs[2] := self + state.left.serial
  if left.length == 0 or right.length == 0: return 0
  return left[0] + right[0] + state.left.xs[2]
```

An independently owned `state.right.xs` can still be updated at any
valid index. Keeping a name for all of `state.left` live across the
write would block it, since that name could read the gap too.

When the endpoints vary, guard the write with `if i < lo or i >= hi:`.
You can also return early on overlap. In this example, `i == lo` returns
early and `i == hi` can proceed if the index is in bounds.

```squid
func write_outside (lo: U32) -> (hi: U32) -> (i: U32): U32 =>
  let xs = #[10, 11, 12, 13]
  if lo >= hi or hi > xs.length or i >= xs.length: return 0
  if i >= lo and i < hi: return 1
  let window = &xs[lo..hi]
  xs[i] := 20
  if window.length == 0: return 0
  return window[0] + xs[i]
```

For a deeply owned grid, you can read one row while updating another
inside `if i != j:`. You can also return early when the indices match.
Here the guard checks both bounds and rules out overlap for both writes.

```squid
func update_row (i: U32) -> (j: U32): U32 =>
  let grid: #[#[1; U32]] = #[#[11], #[12]]
  if i >= grid.length or j >= grid.length or i == j: return 0
  let row = grid[i]
  grid[j][0] := 6
  grid[j][0] := self + 3
  return row[0] + grid[j][0]
```

The comparison must resolve to a primitive that proves the indices
differ. Reassigning an index requires fresh evidence for that index.
Finish reading the row before resizing the grid, handing off the owner
or writing to a possibly overlapping element.

Use `squid check entry.sq --explain-proofs` to see which bound is missing.
For example, when reading `values[i]`, the compiler can ask for
`i < values.length`. If an update conflicts with a named borrow, the
diagnostic can identify the binding that still holds it.

**Facts that hold for every value of a type.** `@[invariant(...)]` states how
the fields of a record relate, so that functions can index without testing it
again:

```squid
@[invariant(cells.length == width * height)]
type Board is data = $Board { width: U32, height: U32, cells: #[U32] }

func cell (board: Board) -> (x: U32) -> (y: U32): U32 =>
  if x < board.width and y < board.height: return board.cells[y * board.width + x]
  return 0

func resize (board: own Board) -> (width: U32) -> (height: U32): Board =>
  let $Board { cells } = board
  cells := #[0 | _ <- 0..width * height]
  return $Board { width, height, cells }
```

A fact compares a field, or the `length` of an array field, with a constant,
another field, or two of them combined with `+`, `-` or `*`. The fields must be
`U8`, `U16`, `U32` or an `Index`. Join several facts with `and`. In a type with several
constructors, write the attribute in front of the constructor it belongs to.

The compiler relies on these facts, so it checks them whenever a value is built
and whenever a field they name changes, also deep inside another record or an
array. It leaves the check out where it can prove the fact. A value that breaks
one stops the program, or the build if `#run` or constants make it. `flat.decode`
gives `$Nothing` for words that break one.

Two fields that depend on each other can't change one at a time: take the value
apart and build it again, as `resize` does. Do the same to write at an index that
only the fact proves. Changing the length of such an array in place, as in
`@storage.pop board.cells`, is refused.

The compiler treats the borrow as retained if you store it in a record,
tuple or array, pass it to a function value, or carry an element that
holds storage out of a loop.

**Taking a value apart.** `let {first, second} = parts ()`, `let (a, b) =
pair ()` and `let ($Box inside) = box` give each name a value of its own
when the value taken apart was nothing else's: a fresh value, or a local
at its last read. You can also take a single field with `let events =
frame.events` or `let front = (slice_mesh mesh plane).front`. If you want
to keep the frame, use a temporary view instead.

```squid
func record (frame: own { events: #[U32], history: #[U32] }) =>
  let pending = &frame.events[..]
  for event in pending:
    if event != 0:
      frame.history := self.push event
  frame.events := self.push 7
  return frame
```

A guard like `$Just rows if rows.length > 0` can inspect the array before
the chosen arm takes it. A guard that consumes `rows` would leave the next
arm without its input and blocks the transfer.

**Generic functions that return what they were lent.** `Array.at`,
`View.at`, `Seq.at`, `identity` and `Maybe.unwrap_or` return a value of a variable type that came
in through a parameter. Called where that type is an array, the result
shares with the argument. Overlapping writes produce `aliased_update`
while the alias is live. The same holds for a generic function that puts
its argument into growable storage it was given (`bag.push rows`).

```squid
let grid = #[#[1, 2], #[3, 4]]
let row = grid.at 0          // shares with grid
let mine = (grid.at 0).copy  // an array of its own; grid stays unique
```

Using such a function as a value or applying it partly can lose the
connection between the array and its owner. Squid reports
`lent_result_value` even if you package the callback in a tuple, record,
array, or constructor. Call the reader directly, or provide a callback
that copies the result or takes ownership of its input.

Squid uses the function's signature at the call site. For example, a
generic helper of type `(Unit -> a) -> Unit -> a` might call the first
argument once and return the saved value on every later call. If `a` is a
writable array, call the helper with both arguments together or return
the fresh value directly from the callback.

The step inside `consume.array ()` can also be unpacked and called
on its own. It cannot promise unique rows if it stores each
borrowed row. To share rows for reading, use `iter.collect_array`.
To edit a collection of `#[U32]` rows independently in a scoped
consumer, take ownership of the accumulator and copy each incoming row.

```squid
import * as consume from "std/consume"
import * as iter from "std/iter"

func snapshots (rows: #[#[U32]]): #[#[U32]] =>
  let sink = consume.fold #[]
    (func (acc: own #[#[U32]]) -> (row: #[U32]) => acc.push row.copy)
    (func (acc: own #[#[U32]]) => acc)
  return iter.reduce sink rows
```

**Dynamic arrays and kept values.** Values pushed into an array the function
does not own, written via `@simd.store`, or passed to an effect operation
(whose handler may keep them) must hold no borrowed arrays: passing a borrowed
parameter or part of one is `kept_value`. Take an `own` parameter if the
caller can give it up, or pass `values.copy` to keep a snapshot. The string
helpers `fs.read_string`, `fs.write_string` and `fs.append_string` take
ownership of the path. `env.get_var_or` takes both the key and the fallback
and returns the fallback directly when the key is missing.

A handler may keep a view, and it does not matter whether the operation
is performed directly or in a function that was called. After a call whose
effects include an operation that takes a view, the arrays behind the views
in its arguments, or captured by a closure that performs the operation,
therefore stay shared. Write to a `.copy` instead. The type of the called
function decides: a row such as `! { Stash }` names every operation of
`Stash`, and a callback with an open row (`! {| e}`) that is given a view may
keep it. An operation that takes an owned value (`#[T]`) avoids this, and
`test.Test` works that way.

A function that is lent an array (`v: #[T]` without `own`) may not give a view
of it, or of a row or field in it, to such an effect: its caller cannot see
that and may write the array afterwards. This is `kept_value` too. Take the
array with `own`, take a view (`v: &[T]`), so that the caller knows, or give
away a view of `v.copy`. Where a function passes the view to a callback with
an open row, as `secret.expose body` does, the caller chose the effect, and its
array stays shared. The rows that a `for` loop gives away keep the whole array
shared after the loop. A function that handles the effect itself may give
away views of what it was lent, as long as its own type has no other effect that
could keep a view: the handler might pass the view on to that one. A function
value never keeps an array that it is lent, so `expose keep` without the secret
is `lent_result_value`.

An owned `#[T]` supports in-place `@storage.push` (which returns the updated `#[T]`,
wrapped in the prelude as `items := self.push value`), `@storage.pop`, and
`@storage.truncate` directly. To preserve a snapshot before handing a value to
a helper with an `own` parameter, copy it with `.copy`.

**Closures passed to a call.** A closure holds what it captured, so a
captured local is shared while the closure lives. A closure written as an
argument lives only as long as the call, when the call's result has no
part that borrows: nothing a function does can keep a function it was
lent (storing or pushing one is `kept_value`). So afterwards the local is
unique again:

```squid
func collect_lengths (rows: #[#[U32]]): *#[U32] =>
  let seen: #[U32] = #[]
  for row in rows:
    seen := self.push row.length
  return @freeze seen   // read-only shared handle *#[U32]
```

A closure bound to a name first, or passed to a call whose result is a
function or a view, keeps what it captured shared.

**Function values.** A call through a function value (a parameter, a
field, a local) is like any other call: the arguments are lent and the
result is the caller's. So everything that can be a function value obeys
the result rule, closures included, wherever they are written. A
constructor, a primitive or an effect operation keeps its argument, so it
cannot stand for a function value where that owns an array
(`lent_result_value`); write `func value => return $Just value.copy`. Where
the result type has a part that borrows (a view, a reference, a function),
a call through a function value shares its arguments and its result is
not unique.

Squid checks this rule again when a generic callback's types become
known. For example, `func v => v` can return a number, but returning a
lent array would let the caller change the original. Use
`func v => v.copy` for an independent array or `func (own v) => v` when
the caller gives up the array.

### `own` parameters

A function or a lambda can take a parameter over by writing `own` before
its type. Inside the function the parameter is unique, so `:=`
through it writes in place, and it can be returned.

```squid
type World is data = $World { counts: Array U32, size: U32 }

func World.damage (world: own World) -> (index: U32): World => return do:
  if index >= world.counts.length: return world
  world.counts[index] := world.counts[index] + 1
  return world

io run (n: U32) : U32 => return do:
  let world = $World { counts: #[0, 0, 0], size: 3 }
  for i in 0..n:
    world := world.damage 2
  if world.counts.length < 3: return 0
  world.counts[0] := world.size
  return world.counts[0] * 10 + world.counts[2]
```

No array is copied in `run`. The rules:

- The argument must be a value nothing else holds: a fresh value, or a
  whole local that is unique all the way down (every array in it, and
  every array in those). Anything else is `own_argument`; pass
  `values.copy` of it instead.
- The local is spent by the call. Reading it again is `spent_value`;
  rebind it to the result (`world := world.damage 2`) or use the result
  under a new name.
- In `place := f … self`, `self` is the old value of the place, which the
  update replaces, so it can be given away: `world.counts := filled self 0`
  hands the field to `filled` and puts the result back.
- Inside a loop, only a local bound in the same iteration can be given
  away, because the next iteration would give it away again. A local the
  loop rebinds each time, as `world` above, is one.

**In a function's type.** `own` is part of the type: `own World -> U32 ->
World` is a function that takes its first argument over. So an `own`
function is a value like any other, and a parameter, a record field or a
local can hold one:

```squid
type World is data = $World { counts: Array U32, size: U32 }
type Hooks is data = $Hooks { step: own World -> U32 -> World }

func run (hooks: Hooks) -> (world: own World): World => return do:
  for index in 0..world.size:
    world := hooks.step world index
  return world
```

A parameter can be taken over without naming its type: `func step (own
world) -> (dt: F32) => …`.

A call can say that it gives an argument away: `world := step (own world)
dt`, or without the parentheses `step own world dt`. Where the function's
type is known it changes nothing. Where it is not (a function that came
in as an untyped parameter, or as a field of one) it is what tells the
compiler that the function takes the argument over:

```squid
func twice step -> (own state) => return do:
  state := step (own state) 1
  state := step (own state) 2
  return state
```

A field of a local can be given as well, when the local alone holds its
value. The field is spent until something is put back in it, usually by
the same statement; the other fields stay usable meanwhile, and the local
cannot be read as a whole:

```squid
func add_robot (own world) -> robot =>
  world.robots := self.push robot
  return world
```

The other arguments of such a call are lent as in any call and are their
holder's own again after it. One call cannot be both lent a value and
given it: `mixed world.robots world.robots` is `own_argument`. A value is
given when the call happens, so another argument may read it first when
what it computes keeps nothing of it: `world := step world (count world)`.

A view borrows the field it is made of, so one field can be lent as a view
while another is given in the same call:

```squid
func write (rows: &[U32]) -> (out: own #[U32]) =>
  for row in rows:
    out := self.push row
  return out

func copy_rows (own world) =>
  world.out := write (&world.rows[..]) world.out
  return world
```

An arm of a `case` or an `if` that just names a local at its last read
hands that value on, so a world can be rebound from arms that change it
and arms that do not:

```squid
func update (own world) -> (kind: U32) =>
  world := case kind of
    0 => { hits: world.hits.push 1u32 }
    _ => world
  return world
```

A field also leaves with the function. `return stream.output` hands the
caller that field of a local of the function's own, and a returned record,
constructor or tuple may be made of such fields. Each can leave once:

```squid
type Parts = { rows: #[U32], marks: #[Bool] }
type World is data = $World { rows: #[U32], marks: #[Bool] }

func bind (parts: own Parts): World => return $World { rows: parts.rows, marks: parts.marks }
func split (world: own World) => return (world.rows, world.marks)
```

A function written against any record with certain fields can index and
update through them without saying what kind of array each is; the element
type comes from the record it is called with:

```squid
func count (own access) => return do:
  access.log[0] := access.log[0] + 1
  access.log := @storage.push self 7
  return access
```

A value whose type is not known inside a function (a parameter written
without a type, or a field of one) is read there as plain data, but it is
given to an `own` parameter only when the function took it over itself
and no name still borrows one of its fields:
`func stepped access => return step access` is `own_argument`, and `func
stepped (own access) => return step access` is not. A function held in a
field of such a value is called like any function value: the call only
borrows its arguments. What it returns is not known either, so a name
bound to it borrows the arguments unless its type is written (`let
context: EventContext = stages.route access event`). A call that stands
as a statement must produce `Unit` and gives back what it was lent when
the statement ends. Bind or return a collection update to retain its
result, for example `items := @storage.push self value`. The update reuses
the owned buffer and can grow it when needed.

Because `own` before a name marks what follows it, `own` itself names
nothing: a local, a parameter or a constant called `own` is
`own_parameter`.

A lambda takes a parameter over when it says so, `func (world: own World)
=> …`, or when it is written where such a function is expected:
`run_with (func world -> index => …)`. In a parameter's annotation `own`
goes with the type that follows it, so `(step: own World -> World)` is a
parameter that holds such a function, and `(world: own World)` is a
parameter taken over. A function type and its `own` do not match a type
without it, and no type variable stands for `own T`: a generic function
cannot be handed an `own` function to call on a value it only borrowed.

A call that gives a parameter that is taken over must give every argument
of the function's type at once. Given only some, the function would hold
the value for any number of calls (`own_function_value`); so does
`value.member` without its arguments.

A trait says it in the member's type: `take: own a -> b`. A call of the
member gives that argument away, and an implementation written in place,
`{ take: func box => box.items }`, owns its parameter.

What is not built yet:

- `own` on a member an operator stands for (`World.add` for `+`) is
  `own_parameter`. So is `own` in a type anywhere but a function type's
  parameter.
- A function that takes a parameter over cannot return a function to be
  called later: its type's arguments are all given in the one call.


### Named owners and explicit copies

Declare independent owners and keep their payloads alive through every borrowed
use. Assigning an owner to another binding, placing it in an access record or
capturing it in a known callback preserves its identity. Stores write through
those aliases. Inline records and scalar values copy by value.

`values.copy` (in std, `@copy values`) creates independent array
storage. Use it for retained history and previous-state data; copy separately
referenced payloads as needed.
A view records a borrowed range and length, not a snapshot of its contents.
Use `&values[..]` for a view spanning the whole collection.

Run `squid lint src` to preview suggestions. `squid lint --simplify src`
edits files in place. It shortens whole views on matching names or field
paths and removes redundant copies of scalar literals. Array literals
and nested copies retain their allocation and ownership behavior.

By default, the CLI also checks selected copies, temporary slices and
repeated scans against two compiled versions of the function.
[Performance hints](../../tools/squid-cli-goose/README.md#checking-array-traffic)
require individual review. Keep snapshots when later writes must remain
invisible, and check bounds, effects and trap order before changing a loop.
Use `--no-performance` for a quick pass without compiler probes.

When iterating a field of an owned record, a loop over scalar items can
update sibling fields and then pass the record to an `own` parameter after
the loop. Passing the whole record while still borrowing the field requires
separating the inputs or taking a snapshot.

`consume &values[..]` passes that view as one argument. A space before `&`
and an adjacent operand after it mark an attached borrow in a call.
`left & right` and `left&right` use the infix operator.
`@freeze value` produces a read-only shared `*T` handle without copying the
payload. Functions can return fresh owners directly; their checked lifetime
transfers to the caller. Return an owner together with any borrowed fields that
need it. A bare borrow cannot outlive its owner. Do not store borrowed rows in
older storage or carry a fresh owner through a loop.

The planner checks fixed rows, owner capacities and lexical reuse. Capacity
exhaustion traps; it does not trigger collection or implicit growth beyond the
plan. Configured temporary, persistent and transport budgets remain distinct
from the standard Wasm memory declaration, which includes reserved regions. Zero
runtime growth is not a claim that total linear memory fits the temporary budget
alone.

Runtime allocation/collector measurements from retired backends are
historical evidence, not cost guarantees for the current compiler. Qualify the
current backend through executed ownership, bounds and numerical laws, then
measure fresh release artifacts separately. See [spec.md](spec.md) and
[CONTINUE.md](../../CONTINUE.md).

For a small import, `std/array_core` provides `generate`, `fill`, `at`, `map`,
`slice`, `filter`, `concat`, `push`, `any`, and `all`. These are also exported
from `std/array`. Import `std/array_hash` for `unique` (first occurrence
order) and `frequencies` (counts by key).

Borrow `&xs[..end]`, `&xs[start..]`, or `&xs[..]` without copying. A view
supports `.is_empty` and `.to_array`. The latter copies just the selected
range and preserves its length for bounds checks.

Import `std/array` for `generate`, `fill`, `length`, `is_empty`,
`at index values`, `replace index value values`, `get index values`,
`set index value values`, `fold_left reduce initial values`, `any`, and `all`.
`get`/`set` return Maybe on bounds failure; folds propagate callback effects;
`any`/`all` stop early.

```squid
import * as array from "std/array"

const squares = array.generate 4 (func index => return index * index)
io total () => return array.fold_left U32.add 0 squares
io snapshot () => return do:
  let values = #[1, 2]
  let original = values.copy
  values[0] := self + 40
  return original[0] + values[0]
func checked index => return squares.get(index)
```

The implicit prelude supplies `identity`, `apply`, `always`, `compose`, `flip`,
`on`, `Bool.not`; `Maybe.map/bind/unwrap_or/is_some/to_result`;
`Result.map/map_error/bind/unwrap_or/to_maybe`; numeric arithmetic/comparisons;
`U32.to_f32`, `F32.to_u32`; `F32.abs/sqrt/floor/ceil/trunc/min/max`,
`clamp low high value`, `lerp left right weight`, `is_finite`, `sin/cos/tan`,
`wrap period value`, and `lerp_angle left right weight`.

Ordinary arguments are eager, including `Maybe.unwrap_or` fallbacks. `and` and
`or` are reserved primitive operators: both operands must be `Bool`, and the
right operand runs only when needed. They cannot be rebound or given a fixity.
`Maybe.unwrap_or_else fallback candidate` and
`Result.unwrap_or_else fallback candidate` also defer their fallbacks. Local
`let` initializers are eager too. The compiler may place single-use, total
scalar work at its only use when this preserves observable behavior; trapping,
effectful and unknown work stays in source order. A value consumed directly by
the next `if` or `return` can avoid a temporary without changing that order. Use
a demand parameter or unit thunk when delayed evaluation is part of the
program's intended behavior.

`std/array` also supplies `map`, `filter`, `filter_map`, `slice start count`,
`concat`, `flatten`, `push`, and `zip`. Collection arguments
come last for pipelines. Construction callbacks are pure; use `fold_left` or a
loop to sequence effects. Import `Vec2` and `Vec3` from `std/vector` for vector
operators and receiver members such as `dot`, `length`, and `normalized`.

```squid
import * as array from "std/array"
import { Vec2 } from "std/vector"

io total_length () => return
  #[$Vec2 { x: 3.0, y: 4.0 }, $Vec2 { x: 0.0, y: 0.0 }]
  |> array.map .length
  |> array.fold_left .add 0.0
```

## Runtime text

`Text` is an alias for `Array U32` containing Unicode scalar values. A string
literal such as `"Hi, 世界🙂"` is an ordinary `Text` value. Text length,
indexing and `std/array.slice` count scalars, rather than UTF-8 bytes or
grapheme clusters; the example has seven elements. Equality in `std/text`
compares scalar sequences exactly and does not perform Unicode normalization.
Text has no implicit IO.

```squid
import * as text from "std/text"

io greeting () => return text.join " " #["Hello,", "世界🙂"]
io label (count: U32) => return
  text.join "" #["count=", text.format count]
```

`text.from_scalars` validates an external `Array U32`, returning `Maybe Text`;
it rejects surrogate values and values above U+10FFFF. Since `Text` is a type
alias, code can also construct an array without validation. Validate values at
the host boundary. Encode each Unicode scalar value as one U32 lane.
Reject invalid scalar values when decoding guest lanes.
Use `@trace` to inspect a value during `squid run` or `squid test`.

```squid
import * as text from "std/text"

io next (count: U32): U32 =>
  @trace (text.format count)
  return count + 1
```

`@trace` takes `Text`, writes one message followed by a newline to stderr,
and returns `Unit`. It carries the `Foreign` effect. Use `use result <- call …`
to bind the return value of a function that traces. `@panic` takes a literal
message and stops execution. Use bare `@todo` as a placeholder for code
you still need to write. It traps if reached, and the linter warns until it
is replaced. The language server can fill missing `case` arms with `@todo`.

`text.parse_u32 value` accepts a nonempty sequence of ASCII decimal digits
in a Text or borrowed text slice, returning `$Just number` (leading zeroes
are allowed) or `$Nothing` for any other character, an empty sequence or U32
overflow. It does not trim whitespace or accept signs.
`text.is_whitespace` recognizes the Unicode White_Space property.
`text.split_whitespace source` lazily yields borrowed, nonempty words separated
by those characters. `text.lines source` yields borrowed lines separated by
LF, removing CR immediately before LF. Interior empty lines are preserved;
an empty source has no lines and a terminal LF does not add another line.
Keep the source alive while using either iterator or any returned slice.
For example, the following sums decimal tokens (rejecting malformed words):

```squid
import * as text from "std/text"
io total (source: Text): U32 => do:
  let sum = 0
  for word in text.split_whitespace source:
    let $Just number = text.parse_u32 word else:
      @panic "expected U32"
    sum := self + number
  return sum
```

`text.from_u32` formats a decimal integer. `text.from_f32` formats finite `F32`
values with exact IEEE-754 bit-pattern round-trip precision (emitting decimal
digits or hex bit patterns for out-of-range magnitudes).
`text.from_f32_fixed places value` formats 0–6 fractional places rounded half
away from zero and returns `$Nothing` for non-finite values or when the scaled
result does not fit `U32`. `text.Format` is an ordinary trait: applications can
provide `Format` implementations for their own types. Each `text.concat` copies
both inputs, so repeatedly appending to a growing `Text` can take quadratic
time. Build with `text.builder`, `text.push` or `text.append`, and `text.finish`
to collect scalars in an owned `#[U32]` builder and return the final `Text`
with zero copy. `text.join` uses this path.

## SIMD

`std/simd` exposes fixed-width 128-bit vector aliases across all lane sizes:
`U32x4`, `I32x4`, `F32x4`, `U64x2`, `I64x2`, `F64x2`, `U16x8`, `I16x8`, `U8x16`,
and `I8x16`. Construct or destructure 4-lane/2-lane vectors with tuples, or
construct constant 16-byte / 8-short tables with `simd.u8x16 #[...]`,
`simd.u16x8 #[...]`, `simd.i16x8 #[...]`, and constant `*_splat` calls (all of
which fold directly to single Wasm `v128.const` instructions and remain
zero-spill across `@[inline]` helper returns):

```squid
import * as simd from "std/simd"

func translated (lanes: simd.U32x4): simd.U32x4 => simd.u32_add lanes (1, 2, 3, 4)
func scaled (lanes: simd.F32x4): simd.F32x4 => simd.f32_mul lanes (2.0, 2.0, 2.0, 2.0)

func count_hashes (input: &[U8]): U32 =>
  let n = input.length
  let target = simd.u8_splat '#'
  let i = 0u32
  let count = 0u32
  while n - i >= 16:
    let mask = simd.u8_bitmask (simd.u8_eq (input.load_u8x16 i) target)
    count := self + mask.count_ones
    i := self + 16
  for p in i..n:
    if input[p] == '#': count := self + 1
  return count
```

Every operation with a scalar counterpart gives the bits of that scalar kernel
in each lane, including canonical positive quiet NaN (`0x7fc00000`) on F32
arithmetic/rounding producers, signed zero and wrapping. Collection arguments
and lane operands come last, so `lanes |> simd.u32_shl 13` pipelines.

- Arithmetic & bitwise: `u8_*`, `i8_*`, `u16_*`, `i16_*`, `u32_*`, `i32_*`,
  `u64_*`, `i64_*`, `f32_*`, `f64_*` add/subtract/multiply, bitwise
  `and`/`or`/`xor`/`andnot`/`not`, `u8_bitmask` / `u16_bitmask` / `i16_bitmask` /
  `u32_bitmask` / `i32_bitmask`, F32/F64 abs/negate/sqrt/rounding, and
  saturating F32/U32 conversions.
- Shifts: `u32_shl`, `u32_shr`, `u32_sar`, `u64_shl`, `u64_shr`, `u16_shl`,
  `u16_shr`, `i16_shl`, etc. take a scalar `U32` shift count first (`simd.u64_shl k v`).
- Min/max: `f32_min a b` is the prelude's `min a b`, `if a < b then a else b`,
  in each lane, so NaN and equal zeros choose `b`; `f32_max a b` is
  `if a > b then a else b`. They lower to `f32x4.pmin b a` and `f32x4.pmax b a`.
  `u32_min`/`u32_max`, `u16_min`/`u16_max`, and `u8_min`/`u8_max` compare unsigned.
- Comparisons, predicates, selection & extraction: `f32_eq`/`ne`/`lt`/`le`/`gt`/`ge`,
  `u32_*`, `u16_*`, `i16_*`, `u8_*`, `i8_lt`/`gt`/`le`/`ge`, `u64_*` return lane
  masks (all ones where true, zero elsewhere). `f32_select` / `u32_select` /
  `u16_select` / `u8_select` select bitwise; `any_true` / `all_true`,
  `u8_any_true` / `u8_all_true` / `u8_any_eq..u8_any_ge`, `i8_any_lt..i8_any_ge`,
  and `u16_any_true` / `u16_all_true` / `u16_any_eq..u16_any_ge` test lane
  conditions directly; `u8_extract lane v` and `u16_extract lane v` read a
  literal lane (with known scalar output ranges `0..=255` / `0..=65535`).
- Lane movement, widening & slicing: `f32_shuffle` / `u32_shuffle` / `u8_shuffle`,
  `f32_swizzle` / `u32_swizzle` / `u8_swizzle` (dynamic 16-byte LUT lookup via
  `i8x16.swizzle`), multi-byte zero-fill slides (`u8_slide_right_{1,2,4,8}`,
  `u8_slide_left_{1,2,4,8}` via `i8x16.shuffle`), `(simd.u8_shr k x) & const_mask`
  (fused to `i16x8.shr_u` when low bits of `const_mask` clear upper-byte bleed),
  and `f32_broadcast` / `u32_broadcast`. Pairwise widening and dot products
  (`u16_extadd_pairwise`, `u32_extadd_pairwise_u16`, `i32_dot_i16`) and
  horizontal reductions (`u8_min_all`/`max_all`/`sum_all`,
  `u16_min_all`/`max_all`/`sum_all`) lower directly to Wasm SIMD 1.0 ops.
  `u8_shuffle selectors left right` selects bytes 0–15 from `left` and
  16–31 from `right`. Selectors 32–255 produce zero, including in constant masks.
  Constant-table builders `simd.u8x16 #[b0, ..., b15]`,
  `simd.u16x8 #[w0, ..., w7]`, and `simd.i16x8 #[w0, ..., w7]` fold to
  `v128.const`. `simd.u8x16_slice_u64 byte_off lanes` and
  `simd.u8x16_slice_u32 byte_off lanes` extract overlapping little-endian
  64-bit / 32-bit windows at a literal byte offset (data-last). Lane selectors
  must be in-range `U32` literals; anything else is `simd_lane_literal`.
- Horizontal: `f32_sum` adds left to right; `f32_sum_pairwise` explicitly
  chooses `(a + b) + (c + d)`. `f32_dot a b` and `f32_dot3 a b` (lanes 0–2)
  multiply lanes and add left to right, matching `std/vector`'s `Vec3.dot` bit
  for bit.
- Reinterpretation: `f32_bits lanes` gives the U32 bits of each lane and
  `f32_from_bits lanes` rebuilds F32 lanes, payloads included.
- `f32_relaxed_bits lanes` and `f64_relaxed_bits lanes` skip the canonical NaN:
  the bits of a NaN lane depend on the host. Reading exact bits can make every
  float operation in the program canonicalize its NaNs. These never do, so use
  them for lanes that hold no NaN, such as a float made to carry an integer in
  its low bits.
- `f32_relaxed_madd a b c` computes `a * b + c` fused or separately rounded
  using relaxed-SIMD and is never chosen implicitly.
- Loads & stores (data-last & method style): `load`, `load_u8x16`, `load_u16x8`,
  `load_u64x2`, `load_f64x2` read a full 128-bit vector from `#[T]`, `#[N; T]`,
  or `&[T]`. `store`, `store_u8x16`, `store_u16x8`, `store_u64x2`, `store_f64x2`,
  `store_u32_le`, `store_u64_le` (plus `bytes.write_u32_le` / `write_u64_le`)
  write in place into an owned `#[T]` or `#[N; T]`. `Array`, `View`, and
  `SizedArray` also expose method-style `.load_u8x16`, `.store_u8x16`,
  `.load_u32_le`, `.store_u32_le`, `.load_u64_le`, and `.store_u64_le`.
  When a `while` guard (`while i + K <= bound:` for owner-length or
  constant-bounded `bound`), runtime constant guard (`if p <= CONST:`), range
  loop, offset chunk proof (`i + k + lanes <= len`), inductive loop-carry or
  branch-guarded merge interval, masked index, `min`/`max` clamp, `U32x4` lane
  range, or caller guard (propagated across `@[inline]` helpers) proves all
  lanes fit, bounds checks are elided. Direct narrow `U8`/`I8`/`U16`/`I16` array
  updates and narrow record field stores also elide redundant low-bit masking.

Explicit compiler operations use `@simd.u32x4.*` / `@simd.u8x16.*` / etc.
with their full argument lists. `@simd.load* values index` and
`@simd.store* values index lanes` take the collection first.

Fixed-length `#[N; T]` and local `@array.fill N val` arrays stay zero-runtime
(static `.bss` up to 64 KiB in single-shot builds, or stack scratch otherwise)
alongside zero-copy `&CONST_ARRAY[..]` `.rodata` views (order-independent),
local `&work[..]` views, `@[inline]` helpers returning `#[N; T]` or tuples
`(#[N; T], U32)`, and flat structural records (`{ seen: #[256; U64], cur: #[256; U64] }`)
or single-constructor data structs (`$State { seen: #[256; U64], ... }`). Pass
`--report-alloc` to inspect storage placement decisions (`rodata-view`,
`static-bss`, `scalar-packed`, `stack-direct`, `runtime-heap`). Mark cold
fallback helpers `@[cold]` or `@[noinline]` to keep them out-of-line through
both `squidc` and Binaryen `--wasm-opt`. Domain-typed direct arrays
(`#[256; 0..4096]`) carry their element range proofs into downstream indexing
(`adj[cur[i]]`), eliminating redundant `& mask` bounds checks.

The owned backend lowers supported closed four-lane values and operations
without changing lane order, bit reinterpretation or rounding contracts. Exact
support for calls, stored aggregates and callbacks follows its checked layout
rules; source spelling alone does not guarantee allocation-free execution.

Optimizations preserve F32 expression order and U32 wrapping. No reduction may
be silently regrouped: `f32_sum` adds left to right, while `f32_sum_pairwise`
explicitly chooses `(a + b) + (c + d)` and can round differently.

## Effects and host capabilities

`type Reader a is effect = { ask: Unit -> a }` declares an operation without
granting access to IO. A `handler` supplies the operations and can keep local
state for one run. A [handler with a result](#a-handler-that-returns-a-result)
can also transform the answer, recover from an abort or clean up.

For a single operation, `@effect.provider operation implementation` creates
a provider. `do provider:` handles it in that scope. `use value <- call` sequences
an effectful result; `use call` discards it. `use value <~ expr` (or `use <~ expr`)
registers a deferred independent batch item whose siblings cannot reference each
other (`DEPENDENT_LAZY_USE`) and resolve together at the first demand barrier
(parallel multi-core dispatch for pure non-allocating batches, one concurrent
`SSYS1` `OP_BATCH` round-trip for host `Sys`-backed effects, or deterministic
source-order fallback for local/stateful handlers). `let` and `:=` require purity.
Providers are synchronous function implementations, not resumable continuations.

Host callbacks are explicit values with the sealed `Foreign` effect; source
cannot declare or handle it. Executable exports cannot leave ordinary source
effects unhandled. Closures retain their latent effects.

```squid
type Reader a is effect = { ask: Unit -> a }
func read_twice () => return do:
  use first <- Reader.ask U32 ()
  use second <- Reader.ask U32 ()
  return first + second

const reader = @effect.provider (Reader.ask U32) (func () => return 21)
io mocked () => return do reader:
  use answer <- read_twice ()
  return answer

io main (read: Unit -> U32 ! {Foreign}) => return do (@effect.provider (Reader.ask U32) read):
  use answer <- read_twice ()
  return answer

io const uses_host = @effect.has (@effect.of main) Foreign
```

Const reflection: `@effect.of named_function`, `@effect.descriptor Operation`,
`@effect.has effects Operation`, `@effect.count effects`, and
`@effect.same descriptor descriptor`. These describe closed checked effects;
they cannot be runtime-reachable or create authority.

### Mark calls with effects

Every call that performs an effect needs `use`: `use value <- call`,
`use call`, `return use call` or a deferred `use value <~ call`. One marker
covers every call in its operand, but not a function written inside it.
A condition, a case subject, a range bound and a plain result must be pure, so
bind the value first. `UNMARKED_EFFECT` reports a call without its marker.

```squid
import * as iter from "std/iter"

type Reader is effect = { ask: U32 -> U32 }

func larger (n: U32): U32 ! {Reader} =>
  use found <- Reader.ask n
  if found > 10: return found
  return use Reader.ask (n + 1) + Reader.ask (n + 2)

// `f` may have effects, because its type is not written.
func apply_to n -> f => return use f n

// So may a stream, with or without a written type.
func count_all (source: [a]): U32 => return use iter.count source
```

A method without further arguments, such as `clock.peek`, is a call too. So is
a comprehension that pulls from a source with effects. A call is pure when a
handler has already supplied its effects. An operator section such as `(+ 1)`
marks its own call but not the calls in its operand. `@trace` on its own needs
no marker.

A `case` arm on one line cannot start with `use`. Put the marked call on its own
line below the arrow, or mark the whole `case` with `use` or `return use`.

An operator or a member of an untyped parameter is taken as pure, because most
members are fields. Write `return use value.member` to accept one with effects.

### A handler that returns a result

An effect operation asks for a reply. A stream's `yield` sends an item to
a consumer. Both can collect a result. A handler can also decide whether
the computation continues after a request.

Here each shopping trip gets a fresh budget. The handler returns the
remaining balance alongside either the receipt or the rejected cost.

```squid
type Wallet is effect = { spend: U32 -> Unit }

const budget: Wallet = handler run:
  let balance = 10u32

  func spend cost =>
    if cost > balance: abort cost
    balance := self - cost
    return ()

  try:
    use receipt <- run ()
    return $Ok (receipt, balance)
  catch cost:
    return $Err (cost, balance)

func shop (cost: U32): U32 ! { Wallet } =>
  use Wallet.spend 3
  use Wallet.spend cost
  return 42

func example () =>
  return (shop.handle budget).run 8
```

The first purchase leaves seven units. The second costs eight, so the handler
returns `$Err (8, 7)` and `shop` skips its last line. Running with two instead
returns `$Ok (42, 5)`. The argument to `.run` goes to `shop`. Inside the
handler, `run ()` starts that already prepared call.

For a handler that keeps the original result, omit the run binder and the
whole `try` block. You can still add `catch` or `finally` independently.

```squid
type Wallet is effect = { spend: U32 -> Unit }
type Audit is effect = { mark: U32 -> Unit }

const audited: Wallet = handler:
  let balance = 10u32
  func spend cost =>
    if cost > balance: abort cost
    balance := self - cost
    return ()

  finally:
    use Audit.mark balance
```

Here the outer handler receives the audit event on success and on abort.
An abort then continues to the next enclosing `catch`. Cleanup returns
`Unit`. Handle a recoverable failure from cleanup inside the cleanup itself,
or return a `Result` from the normal result transformation. An ordinary
`$Err` is a value and does not trigger `catch`.

Run `squid run examples/effects.sq run 2` to see `#[42, 5]` or pass `8`
to see `#[8, 7]`. The example converts each result to a pair of numbers
for the CLI. A panic or Wasm trap bypasses `catch` and `finally`.

### Using a consumer with a log handler

A producer can stop as soon as its consumer is done. A log handler can stop
collecting and let the computation keep running. Here only the first entry
is kept. The second write still runs and `work` returns 42.

```squid
import * as consume from "std/consume"
import * as log from "std/log"

func work (): U32 ! { log.Log } =>
  use log.info "app" "starting"
  use log.warn "net" "retry"
  return 42

func report () =>
  return log.with_consumer $log.Info (consume.first ()) work
```

`report ()` returns `(42, $Just entry)` with the starting message. Substitute
`consume.count ()` to get `(42, 2)` or `consume.array ()` to keep both entries.

### Effect families and scoped state

An effect family declares operations for any type argument. Apply its name to a
type with spaces, just like `Maybe U32`: `State U32` is the U32 instance of the
effect family. `State.get U32` names that instance's `get` operation, and
`State.get U32 ()` calls it. Each concrete type selects distinct operations. The
single-operation form uses the family name as its operation name.

```squid
type State a is effect = {
  get: Unit -> a
  set: a -> Unit
}
type Get a is effect = Unit -> a

func increment () => return do:
  use count <- State.get U32 ()
  use State.set U32 (count + 1)
  return count

io counted () => return do:
  let (next, previous) = do (@effect.state (State.get U32) (State.set U32) 41):
    return use increment ()
  return next + previous

const fixed = @effect.provider (Get U32) (func () => return 7)
io read_fixed () => return do fixed:
  return use Get U32 ()
```

Effect declarations name operations; providers supply their behavior in a `do`
scope. `State U32` and `State F32` can have different providers at the same
time.

For scoped state, `@effect.state ReadOp WriteOp initial` supplies a read/write
pair with signatures `Unit -> S` and `S -> Unit`. Its `do` block returns
`(successor_state, body_result)`. Each scope starts fresh, preserves the input
snapshot, and forwards unrelated effects.

Generic effect operations are ordinary functions. Their family arguments are
inferred from the operation's value argument and result context. A library can
express the relationship to a constructor witness with ordinary annotations:

```squid
type State a is effect = {
  get: Unit -> a
  set: a -> Unit
}
type Counter is data = $Counter U32

func get (witness: p -> a) : a => return State.get ()
func set value => return State.set value

func increment () => return do:
  use counter <- get $Counter
  let $Counter value = counter
  return set ($Counter (value + 1))

io answer () => return do:
  let ($Counter next, _) = @effect.run State.get State.set ($Counter 41) increment
  return next
```

`State.set value` infers the family argument from `value`. `State.get ()` infers
it from the expected result type. The `get` wrapper's `p -> a` parameter and `a`
result annotations connect a constructor's result to the operation's result. The
witness function is never called; an unused, unannotated witness would not
establish that relationship. Composite and curried effect arguments are inferred
by the same rules. Explicit arguments, including free annotation variables,
remain available: `State.get a ()`.

`@effect.run` installs the declared family's read/write pair, calls its Unit
thunk, and returns `(successor_state, result)`. `@effect.reader` and
`@effect.writer` install custom scoped implementations. These runner shortcuts
currently require a family with one plain type binder. Ordinary operation calls
and explicit providers support composite and curried families. Specialization
resolves operations before const evaluation and Wasm emission; there is no
runtime type lookup. Unhandled effects remain visible in function types; pure
annotations and const evaluation reject unhandled calls. An effect annotation
may include an open tail, as in `U32 -> U32 ! {State.get U32 | e}` or
`U32 -> U32 ! {| e}`. The tail is a row variable; using `e` as both a type
variable and a row variable in one binding is an error. Checked rows preserve
repeated labels; reflected effect sets discard repetitions. This release accepts
operation labels, including symbolic generic arguments such as `State.get a`,
before an open tail. Instantiation preserves their exact declaration and family
arguments. Reflection still requires complete closed descriptors; unresolved
arguments cannot become a closed reflected effect set.

Use inferred parameters for simple forwarding or when packaging distinct
callbacks in a record. Give each callback its own row if you write their
types explicitly. Share a tail only when the arrows must agree, as in
`std/array.iterate` where calling the step performs its effects.

Scoped effect identities carry symbolic family arguments, distinct same-typed
capabilities, and checked scope/capture lifetimes. The direct annotated-family
subset accepts `@effect.scope (func (state: State U32) => return body)`, with
member operations such as `state.get ()`. Each entry creates fresh authority.
Local aliases and providers preserve its identity; its operations must be
handled before exit.
Generic scope factories may use symbolic family payloads such as `State a`;
returning the same inherited payload shape retains its original lifetime. A
longer-lived outer capability may pass through an inner scope in structural
data; only the exiting owner is forbidden in that result. Primitive and
structural data may return; nominal and unresolved results or transferred
arguments conservatively reject. Direct source closures may return when a
bounded capture proof excludes the exiting owner; unknown captures still reject.
A direct anonymous adapter whose whole body invokes its callback may borrow a
capturing callable with a structural result. Exact generic identity and Unit
callback helpers own validated public flow contracts. A single annotated
capability parameter may read a Unit operation through source or compiled
helpers, for example
`func (state: State a) : a ! {state.get} => return state.get ()`; calls
substitute the argument's exact identity in that row. Exact curried callback
helpers also preserve it, for example
`func (state: State a) => return func (callback: Unit -> a ! {state.get | e}) => return callback ()`.
Complete annotations may bind the same capability relationship:
`const read: (state: State a) -> a ! {state.get} = func input => return input.get ()`.
For curried invocation, group the resulting callable type:
`(state: State a) -> ((Unit -> a ! {state.get | e}) -> a ! {state.get | e})`.
Binder names belong only to subsequent parts of that annotation; the
implementation may use different parameter names. The callback's remaining
effects must still be handled before their owner's scope exits. A direct source
closure may be written to a trusted local `@effect.state` cell installed inside
every captured capability's lifetime. Older cells, ordinary provider overrides
and unknown captures reject; a lambda does not inherit handlers from where it
was constructed. Fully applied helpers with two capability inputs may read a
Unit operation from either input; each argument retains its own identity, even
when the inputs share a family or payload. For example,
`func (left: State a) => return func (right: State b) => return right.get ()`
preserves `right` in its result row. The complete header form is
`(left: State a) -> ((right: State b) -> b ! {right.get})`.

A local `if flag then left else right` may select capabilities with the same
family and payload. Its aliases retain one selected identity; handling that
value subtracts its operation, while independent roots or another selection keep
their own requirements. Its footprint includes both possible owners. This
bounded form must be evaluated once in the active scope callback and reach that
scope's owner. A factory may resolve a symbolic payload while keeping that
identity. Repeated callback/loop selection and public generic selection schemes
still reject. Pure named helpers may construct nested products or records from
up to 16 parameters and scalar constants, such as
`func first => return func second => return {second, nested: (first, 42)}`.
Their owned result footprint records every retained input; unused inputs add no
result footprint. A named helper may also directly invoke one callback with
Unit, such as
`func unused => return func run => return func other => return run ()`. Its
contract retains the selected callback's exact operation row. Exact helpers may
pass ordered formal inputs to one callback, such as
`func run => return func left => return func right => return run left right`.
The actual literal or checked named callback must prove that it does not store
those inputs; earlier captures keep their own lifetimes. Local callback aliases
preserve their selected owners. Repeated effect labels still require separate
handler occurrences, including when two inputs alias one owner. These contracts
use the existing 16-parameter bound. Named forwarding helpers compose those
relationships through exact checked producers, including imported helpers.
Factory/projected callbacks remain unsupported. Other hidden capture/store
contracts and mixed-owner State pairs remain unsupported. See
[effects-and-io.md](effects-and-io.md).

## Qualified bindings

An inferred generic function keeps the associated operations, members, fields,
or effect operations it needs as constraints on its type. A caller selects the
implementation when it supplies concrete arguments. You may write the same
constraints explicitly after a complete binding annotation:

```squid
const twice: a -> a where { associated "add" a a a } = func value => return value + value
const first: a -> b where { field "first" a b } = func value => return value.first
const convert: a -> b where { result "from" a b } = func value => return @type.result "from" value
io answer () => return twice 21
```

The `where` clause is available on top-level `const`/`let` and local `let`;
`where` remains an ordinary identifier elsewhere. Predicates are separated by
commas, and a final comma is allowed. The forms are `associated "member" T T
T`,
`result "member" Input Output`, `receiver "member" T T T`, `field "member" T T`,
`update "member" T T
T`, `operation Operation.name T...`, `type_rep T`, and
`effect_rep !{...}`. Parenthesize a non-atomic type argument. `associated`,
`result`, `receiver`, and `update` may end in an effect row such as `! {| e}`;
without one, their invocation effects are inferred. The clause constrains the
binding's callers and must cover the requirements of its body. Extra predicates
deliberately narrow the public type. Parameter annotations cannot contain
`where` clauses.

`result "member" Input Output` requires the member selected by the **output**
type, matching `@type.result "member" input`. The input type does not supply a
fallback implementation. The selected member must accept `Input`, return
`Output`, and satisfy the optional invocation effect row. For an effectful
conversion, share that row with the function annotation:

```squid
const convert: a -> b ! {| e} where { result "from" a b ! {| e} } =
  func value => return @type.result "from" value
```

### Named traits

A trait describes the operations a caller needs. Declare the implementation
as a constant on the type. The `where` clause lets `twice` use the operation
without knowing which type it will receive.

```squid
type Bump a is trait = { bump: a -> a }

const U32.Bump: Bump U32 = {
  bump: func n => n + 1,
}

func twice (x: a): a where { Bump a } => Bump.bump (Bump.bump x)

io answer (): U32 => twice 40u32
```

A trait can also name output types. For example, `std/ops` declares
`Mul [lhs, rhs] { output }` so multiplying a matrix by a vector can
return a vector. See [traits](spec.md) for dispatch and ownership rules.

## Expression tags

Put `@[expression]` before a top-level `const`, `let` or named `func` to apply the expression
as a function to the initializer. A tag can use local names, named imports,
qualified imports, and function arguments. It may share the declaration line.
With several tags, the nearest runs first: `@[f] @[g] const x = value` binds
`f (g value)`. The declaration's type annotation constrains the result of all
tags, including when the initializer is a function.

```squid
func add amount => return func value => return value + amount
@[add 1]
@[func value => return value * 2] io const answer: U32 = 20
@[add 1] io let started: U32 = 41
```

`const` decorators execute at compile time under the usual step budget; `let`
decorators execute once at module startup. Unreachable tagged declarations are
type checked but not evaluated. A direct reference to the tagged declaration's
own bound name receives `recursive_tag`; tags on types, effects, and fixities
receive `unsupported_attribute`.

## Modules, constants, current limits

Use `squidc check-exports FILE...` to check that a module writes the types of
its public values. Named functions may annotate their parameters and result;
`const` and `let` may annotate the whole declaration. A unit parameter spells
its own type. Local functions keep ordinary inference. The command parses the
file and reports missing signatures even when an implementation contains an
unresolved name. `--all` also checks unmarked module-level values.
An ordinary build still checks bodies and infers omitted signatures.

`#run expression` evaluates a pure expression during compilation. Parentheses
delimit it inside a larger expression. Scalar results become Wasm constants. A staged function can build
arrays, named records, tuples and data constructors, select a field and read
an array element. Its returned data uses the same layout as a literal.
A table generator can use a captured value, and a staged function can produce
the implementation of a function with a declared type. For example, the
following function calculates the four entries during compilation. The runtime
argument selects an entry.

```squid
func lookup (base: U32): (U32 -> U32) => return do:
  let rows: Array U32 = @array.generate 4 (func i => return @u32.add base i)
  return func (i: U32): U32 => if i < rows.length then rows[i] else 0
io answer (i: U32): U32 => return (#run (lookup 40)) i
```

`@array.fill` and `@array.generate` charge their size against the evaluation
budget. Generators run in index order. A zero-length table invokes the
generator zero times. Staging produces a value inside a declaration; module
names and type definitions are known once parsing finishes.

The evaluator supports Unit, Bool, U32 and F32 literals,
scalar arithmetic and comparisons, conditionals, short-circuit logic, global
constants and fully applied named functions, including imports. Integer
arithmetic wraps as in Wasm. Integer division by zero fails compilation.

`#do:` is shorthand for `#run do:`. Its local statements execute at compile
time, and `return` supplies the resulting value:

```squid
io answer () => return #do:
  let base = 40
  return base + 2
```

Both forms can use bindings created inside the staged expression. A runtime
parameter, host effect, unsupported operation or exhausted evaluation budget
fails the build. Each evaluation has a 65,536-step budget for Core visits, generated elements and captured bindings, and a
depth limit of 256. Embedding the result has a separate 65,536-value budget.
Quoted code still needs backend support.

A project can grant a named file to a build by declaring a native asset with
kind `input`. Its module exports `file`. Pass that value to the ordinary
`include` function from `std/build` inside `#run`. This project file needs the
asset module `./icon`.

```squid project
import { include } from "std/build"
import { file as icon } from "./icon"
func header file => return do:
  let bytes = include file
  let magic = if bytes.length > 0 then bytes[0] else 0
  return { magic, size: bytes.length }
io icon_size () => return #do:
  let image = header icon
  return image.size
```

The project records the selected files and definitions from the branches it
evaluated. If all checked modules are reused and those files still match, it
can return the previous Wasm. A changed source definition currently goes
through emission even when it is outside the recorded branch. [Project build
inputs](../host/assets.md#files-read-by-run)

Compile-time reflection supports `#for field in #fields T:`,
`#for variant in #variants T:`, `#if ...:` / `#else:`, `val.(field)` field
reads, `val.(field) := expr` reflected updates, field metadata (`field.name`,
`field.index`, `field.has_default`, `field.default`, `field.has_tag`,
`field.tag`), and expression-position reflected record builders (`let built: T =
#for field in #fields T: ... return value`):

```squid
type Config is data = $Config {
  width: U32 = 800,
  height: U32 = 600,
}

func default_record (): t =>
  return #for field in #fields t:
    #if field.has_default:
      return field.default
    #else:
      return field.index

io area (): U32 =>
  let cfg: Config = default_record ()
  return cfg.width * cfg.height
```

Each field of such a builder is a result scope of its own: `return value`
supplies that field, and every path must supply one. Use `return[name] value`
to leave the enclosing function `name` from inside the builder.

All owned arrays share the unified `#[T]` (`Array T`) type and literal syntax,
with in-place element writes and dynamic growth/truncation:

```squid
io answer (): U32 =>
  let items: #[U32] = #[41]
  let score = 42
  items := @storage.push self 9
  items[0] := 42
  let first: &U32 = &items[0]
  let local_ref: &U32 = &score
  return @u32.add (@storage.load first) (@storage.load local_ref)
```

`#[...]` constructs an owned `#[T]` (`Array T`); `#[N; T]` checks fixed-length
arrays. `&T` borrows one value (`&local`, `&record.field`, or `&items[index]`),
`&[T]` borrows a range (`&items[start..end]`), and `^T` links to an element of a
stable pool (`^items[index]`). The named forms are `Ref T`, `View T`, and
`Link T`. `@storage.load` reads a reference/link and `@storage.read` reads a
view/array. References, views, links, and shared handles (`*T`) are strictly
read-only: none of them permit indexed `:=`, field `:=`, `@simd.store`, or
length changes. Updates use `:=` on a uniquely owned local or `own` parameter
(and fail with `aliased_update` while any borrow or alias is live; rebinding a
scalar/record local with `:=` produces a new version while existing `&local`
references keep reading the earlier value). `@copy` (`values.copy`)
makes an independent copy. `@freeze value` creates a read-only `*T` shared
handle; `@simd.store` likewise requires unique ownership.

`Array.with_capacity n` (`@storage.with_capacity n`) allocates an empty owned
`#[T]` array with room for at least `n` elements, and `values.reserve extra`
(`@storage.reserve values extra`) ensures capacity for `extra` additional
elements on a uniquely owned `#[T]` array and returns the updated owner. `Ref`,
`View`, `Link`, and `*T` values cannot reserve or change capacity.

These features select a data-stack backend with checked scalar and aggregate
layouts, generic helpers, known callbacks and lexical storage reuse. Named
global pools, including computed initializers, persist per instance. Numeric
arrays cross browser/Pen boundaries by copy; ordinary Foreign callbacks can
suspend while the guest adapter excludes reentry. Inline records copy by value,
and in-place array updates require unique ownership (no aliased writes). Use
`values.copy` when an independent snapshot is needed. It checks borrowed results
and permits shrinking after a local borrow’s final use. Language task execution
is excluded from this model; host worker jobs and data queues remain in scope.

Ink and Gdev use owned storage and copied packets; see
[spec.md](spec.md) and [CONTINUE.md](../../CONTINUE.md) for the supported
operations, lifetime checks, and current frontier.

Imports precede declarations: `import * as math from "./math"` or
`import { Point as Position, distance } from "./geometry"`. Relative paths may
omit `.sq`; the CLI maps `std/` to the source library. Cycles are errors.
Use `pub` before a top-level declaration to include it in generated API docs,
workspace symbol search, and completion suggestions from another module.
Unmarked declarations can be imported and may change with the implementation.
Place attributes on their own lines above `pub` or the declaration. For example:

```squid
@[inline]
pub func increment (value: U32): U32 => value + 1
```

Importing a type does not import differently named constructors. Imported
operator functions need local fixity declarations. `export { answer as
forwarded, Token } from "./producer"` forwards names while retaining their
original producer and kind.

`type Token is opaque = U32` declares a nominal type with one private
constructor, `$Token`. `opaque` takes the kind position used by `data`,
`trait` and `effect`. The producer can construct and match it, including
`func ($Token value) => return value`, and inspect record representation fields.
Callers use public factories, observers and associated declarations; aliases and
type witnesses preserve opacity. Token remains distinct from U32 inside its
producer. Scalar and reference representations erase the opaque wrapper without adding a
runtime allocation or tag. See [spec.md](spec.md) for module import and
visibility rules.

A native project session can map external files to typed virtual Squid
modules. Source imports those modules normally, for example
`import { value } from "./settings.json"`. The session configuration selects
the file reader. See [typed asset imports](../host/assets.md) for JSON and
shader integration.

`io`, `io const` and `io let` mark host entrypoints. Exactly the
entry module's entry declarations become Wasm exports, under their own names; a build needs at
least one, and nothing else is exported. An entry's final type must fit the
guest ABI: functions over Unit, U32, F32, Bool, Array U32 or Array F32 (or one
scalar `! {Foreign}` callback) that handle every other effect, and Unit, U32,
F32 or Bool values. A generic entry, an `Array` value or a function that leaves
an effect unhandled is an error. Only the entry module reaches the host, so a
module it imports cannot declare entries. `io` is contextual at top level (`io main () => ...`, `io const`, `io let`), so `io`, `entry`, `kernel` and `process` remain ordinary
names elsewhere, as in `func launch io => io ()`.

```squid
func helper (value: U32) => return value + 1
io answer () => return helper 41
io let started: U32 = helper 1
```

Compilation keeps only what the entries reach. Every declaration is type
checked, but unreachable ones are never specialized, const-evaluated, run at
startup or emitted: an unused constant that would panic or exhaust the step
budget no longer fails the build. Associated dispatch is selected while
specializing, so a missing implementation such as `true + false` is reported
only in reachable code.

Function values remain ordinary values: write `const name = func argument =>
return body` or `let name = func argument => return body` when a function value
is intended. Use `func name argument => return body` for a named module
function.
`const name = expression` evaluates at compile time under a step budget.
`let name = expression` initializes once at runtime when the module starts, if
an entry reaches it. Compile-time expressions can build immutable values,
closures, and builders, but cannot do foreign IO. `@panic "message"` fails const
evaluation or traps in Wasm. String literals are also ordinary runtime Unicode `Text` (`#[U32]`) values such
as `"é🙂"`; intrinsics that require a literal still read their argument as
source syntax. Compile-time reflection is provided by `#for #fields` /
`#variants`, `#if` / `#else`, `val.(field)` reads/updates, field defaults
(`field.default`), `field.index`, `@[...]` data tags, and reflected record
builders.

Startup orders `let` initializers by their dependencies and rejects cycles.
Dependency analysis includes referenced function bodies, even when a function is
passed without being called. This conservative rule can reject a deferred cycle
such as:

```text
func read () => return value
let value = (func ignored => return 42) read // rejected: initialization_cycle
```

Compile-time initializers cannot read top-level `let` values or functions.
Runtime initializers must handle their effects with providers; module startup
does not supply implicit handlers.

Early-return propagation uses the prelude `try` adapter in a `do try:` block:

```squid
func sequence candidate => do try:
  use value <- candidate
  return $Just (value + 1)
io answer () => return Maybe.unwrap_or 0 (sequence ($Just 41))
```

Inside `do try:`, every `use` (both sequential `<-` and deferred batch `<~`) calls the prelude `try` adapter (`Maybe.try`,
`Result.try`, or any user type's `@[inline]` `.try` method using `return[do]`).
For `<~` batches inside `do try:`, all raw operands resolve together in the batch
and `try` then unwraps them in deterministic source order so the earliest `$Nothing`
or `$Err error` wins.
A `$Nothing` or `$Err error` exits the nearest enclosing `do` block immediately
with that failure value, skipping subsequent statements and loop iterations.
`return` delivers the block's final wrapped result directly (such as
`return $Just value`, `return $Ok value`, or an already-wrapped expression).
Nested `do` blocks have independent exit targets, and unrelated effects remain
visible.

Monadic loops use the selected type's `iterate initial step` member. Each step
returns a wrapped `$Continue state` or `$Done result` using the prelude's
`Iteration state result` type. `Maybe.iterate` and `Result.iterate` use constant
call stack; failure skips later steps, and `return value` still exits the nearest
`do`. Custom monads need an `iterate` member only for blocks containing loops.

```squid
func step count => return
  if count < 42 then $Just ($Continue (count + 1)) else $Just ($Done count)
io answer () => return Maybe.unwrap_or 0 (Maybe.iterate 0 step)
```

Not yet executable: F64, arbitrary first-class
type-valued computation outside `#for`/`#if`, and exposed multi-shot
continuation values. Do not infer availability from editor highlighting or
design examples.

The native CLI uses the Goose wtime host. The owned-storage integration
uses guest ABI 8 and session protocol 2. The host rejects mixed-profile modules. Numeric
arrays cross as copied typed arrays; host callbacks are explicit scalar or
numeric-array capabilities. Async capabilities suspend a guest invocation
without discarding its local state. A guest closure capturing a host callback
stays bound to that invocation: calling it after the invocation ends fails; a
later host argument cannot rebind it. Records, general arrays and persistent
guest handles are not host ABI values yet. There are no implicit
window/filesystem/network imports. For details read `docs/host/guest-abi.md`,
`docs/language/effects-and-io.md` and `std/README.md`.

## Selectors, conversion, and type witnesses

`.name` is a function that selects a field or associated member. Chained
selectors such as `.position.x` select both fields from the eventual argument.
Write member access without a space (`point.x`); write a separate selector with
a space (`array.map .x points`). `.add` selects a receiver's `add` member and
returns its remaining curried function. It is useful in
`array.fold_left .add 0 values`. Uppercase names are allowed when the owning
type actually declares that member.

`from` is defined in the prelude as
`func value => return @type.result "from" value`. The expected result type
chooses that type's ordinary `from` function. Primitive implementations use
`to_f32`/`to_u32`; custom types can define their own conversions. There is no
default target when the context leaves it ambiguous.

A comparison can supply that context. In `from value <= limit`, a U32 limit
selects U32 if it is the only compatible destination. This also works when
a helper receives `limit` from its caller and discards the converted number
after validation. If a custom type can also compare with U32, write
`let number: U32 = from value` to choose the destination.

The selected function still checks its input. For example, `Char.from`
requires an ASCII byte. A literal such as `65u8`, a `CharCode`, or a byte
guarded by `byte <= 127` carries enough evidence for `let ch: Char = from byte`.
Use `Char.try_from byte` for an unrestricted byte and handle `$Nothing`.

```squid
io normalized (first: U32) => return from first / 6555.0
io explicit (value: U32) => return do:
  let converted: F32 = from value
  return converted
io const different = if :1 == :2.0 then false else true
```

`:value` abbreviates `$Type value`; `:(expression)` groups a larger expression.
The existing witness rules apply: a constructor/function witness describes its
final result type. Its body is not called; an ordinary witness expression is
evaluated once. Type names belong in annotations, constructors in expressions
and patterns. Constructors require `$` in declarations, expressions and patterns, including
qualified names (`$time.Clock`). Boolean literals and
patterns are the bare words `true` and `false`; they have primitive type `Bool`.
Type names and explicit type arguments stay unmarked.

`value |> transform` calls `transform value`. Both `pipe` and its fixity are
ordinary prelude declarations. For longer builder sequences, `:=` keeps each
step on its own line.

## Deferred work

Use an ordinary Unit callback for work that should run only when selected. `and`
and `or` are primitive short-circuit operators; their right operand runs only
when needed. Function arguments otherwise evaluate eagerly.

```squid
func choose enabled -> callback => return use
  if enabled then callback () else 42
io answer () => return
  choose false (func () => return @panic "unused callback")
io fallback () => return
  Maybe.unwrap_or_else (func () => return 42) $Nothing
```

`Maybe.unwrap_or_else` and `Result.unwrap_or_else` take a Unit callback as their
fallback. A selected callback runs once in these helpers. Calling an ordinary
callback again runs its body again; there is no implicit memoization or demand
cell. Callback effect rows and owner lifetimes follow the ordinary rules. The
former `~` parameter/type syntax and `@demand` intrinsic are removed.

## Pattern alternatives and layout

Alternative rows bind the same names and share one body. A failed guard falls
through to the next arm. Guards do not count toward exhaustiveness: retain an
unguarded fallback covering their cases.

```squid
type Choice is data =
  | $First U32
  | $Second U32
  | $Empty

io answer value => return case $Second value of
  $First amount | $Second amount if amount >= 40 => amount
  $First amount | $Second amount => amount + 2
  $Empty => 0
```

Indented expression continuations extend the preceding expression; `:` and `of`
open statement and case suites. Leading `|` can align with the first alternative
in a case arm. Parentheses also allow continuation across lines.
`squid fmt path.sq` and editor formatting share one style. They use two
spaces per level and wrap long signatures, lists and data alternatives
at a soft limit of 100 UTF-8 bytes. They preserve parentheses, commas,
comments and literal spelling. `--check` checks without writing. An edit
must preserve compiler tokens, layout and parsed structure and produce
the same output on a second pass. See the [examples](../../tools/squid-cli-goose/README.md#formatting).

## Sparks, parallel comprehensions, regions, kernels and isolated processes

Squid provides composable, compiler-verified concurrency and deterministic memory primitives:

1. **`@spark #[expr | pat <- source]` & `@spark %[expr | pat <- source]`** —
   synchronous, pure (`! {}`), ordered data-parallel map returning `#[T]` or
   packed SoA `%[T]`. Accepts an unguarded irrefutable collection generator
   (`#[T]`, `*[T]`, `%[T]`, `*%[T]`, `&[T]`) or 1D/2D/3D `U32` range generators
   (`y <- y0..y1, x <- x0..x1`, or `oy <- 0..h, ox <- 0..w, ch <- 0..3` flattened
   row-major). The compiler verifies read-only purity over outer captures, the
   generator source, and module globals, auto-vectorizing eligible scalar and
   packed SoA record kernels to Wasm SIMD (`v128`, including 64-byte/iter
   `i8x16` affine `U8` fills) and compiling non-numeric pure maps to a
   preallocated direct loop.
2. **`@par_spark #[...]` / `@par_spark %[...]` & `@par_reduce init combine #[expr | pat <- source]`** —
   deterministic shared-memory parallel map (dense `#[T]` or packed SoA `%[T]`,
   1D or row-partitioned 2D/3D ranges) and map-reduce (with selective SoA column
   loads over `*%[T]`). Captures must be shareable (`*T`, `&[T]`, or scalars;
   non-frozen owned containers are rejected statically with `parallel_mutable_capture`).
   Native AOT hosts (`squid run --aot`) run chunks across an OS thread pool
   (`SQUID_THREADS=N`) and combine `@par_reduce` partials in fixed deterministic
   order, keeping even `F32`/`F64` reductions bit-exact across thread counts.
3. **`region:`** — deterministic `O(1)` scratch arena scope. Any temporary
   arrays created inside `region:` rewind automatically on exit, and escaping
   views, references, closures, or frozen handles are statically rejected. Arrays
   of plain elements survive as the result, alone or inside a tuple, record or
   variant. A small one is copied out of the scratch once; one that grew onto the
   heap keeps its storage.
4. **Zero-copy host views (`&[T]`) & stdlib scaling structures** — `io` entries
   can accept read-only `&[U8]`..`&[F64]` views (or `(meta, &[T])`) mapped
   directly from host memory (`squid:host_ro`, memory 1) without packet copies.
   Use `std/iter` push `Stream`s, `std/ring` (`Pow2`, `Ring a`), `std/pool`
   (`Pool a`, `Handle a`), and `@[inline]`/`@[cold]` for zero-allocation hot
   loops; compile with `--opt=peak` for `wtime-aot` C-backend optimization or
   `--memory64` for 64-bit Wasm linear memory addressing.
5. **`#kernel`** — pure, compiler-verified multi-core batch kernels
   (stateless `#kernel func name (x: Item): Out => ...` or prepared-context
   `#kernel const name: Kernel [WireCtx, Item, Out] = { prepare: p, run: r }`),
   binding an opaque entry-module `Kernel [Ctx, Item, Out]` handle and emitting
   schema-validated `squid:kernels` metadata for warm host `KernelPool`s.
6. **`#process`** — isolated stateful sequential actors
   (`#process const name: Process [Config, Cmd, Reply] = { init: i, step: s }` where
   `step` takes `own State`), emitting `squid:processes` metadata for
   deterministic host schedulers (`Processes`).

```squid
// Pure data-parallel map (vectorizes to 4-wide Wasm SIMD):
io double (xs: #[U32]): #[U32] =>
  return @spark #[x * 2 | x <- xs]

// Stateless multi-core batch kernel:
#kernel func mix_u32 (x: U32): U32 =>
  return (x * 1664525) ^ 1013904223

// Isolated stateful process:
type PlannerState is data = $PlannerState { total: U32 }
func planner_init (seed: U32): PlannerState => return $PlannerState { total: seed }
func planner_step (s: own PlannerState) -> (delta: U32): (PlannerState, U32) =>
  let next = s.total + delta
  return ($PlannerState { total: next }, next)

#process const planner: Process [U32, U32, U32] = {
  init: planner_init,
  step: planner_step,
}
```

Host workers exchange canonical flat-numeric or numeric-array packets under
ABI 8 and Session Protocol 2. Guest closures, owners, borrowed views, opaque
handles, and provider capabilities stay inside their originating instance.

Host callbacks suspend the current invocation through the guest adapter. Keep
borrowed views within that invocation; retain later state by copying it into a
named owner. See [spec.md](spec.md) and
[the host boundary](../host/guest-abi.md).
