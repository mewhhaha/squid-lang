# Executable prelude

[prelude.sq](prelude.sq) is ordinary Squid source, implicitly available to
source compiler sessions. It covers generic functions, `Maybe`, `Result`,
`Iteration`, type witnesses, `Bool`, `Char`, `Rune`, `String`, signed and
unsigned integers (`I8`, `U8`, `I16`, `U16`, `I32`, `U32`, `I64`, `U64`),
floating-point scalars (`F32`, `F64`), `Array` (`#[T]`), `Packed` (`%[T]`),
`Seq` (`~[T]`), `collect`, and standard operators. Root
declarations can shadow prelude names; the prelude keeps its own scope and
nominal identities. Top-level bindings are public to other Squid modules.

Beyond the prelude, `std/` ships a complete batteries-included standard library
spanning core traits (`equality`, `ord`, `hash`, `default`, `convert`, `ops`,
`functor`, `codec`, `char`), numeric/SIMD/linear-algebra libraries (`math`,
`vector`, `linalg`, `bigint`, `word`, `simd`), collections and data structures
(`array`, `iter`, `consume`, `map`, `set`, `btree`, `dsu`, `deque`, `heap`,
`ring`, `pool`, `bitset`, `rolling`, `summary`, `memo`), graph/grid/sorting
algorithms (`sort`, `graph`, `grid`), text/binary/serialization tools (`bytes`,
`string`, `text`, `fmt`, `json`, `regex`, `csv`, `encoding`, `compress`),
utilities (`rand`, `crypto`, `datetime`, `path`, `args`, `test`), and
capability-scoped host-IO/runtime effects (`sys_wire`, `io`, `fs`, `time`,
`env`, `net`, `log`, `runtime`, `kernel`, `process`, `flat`). The
[derivation guide](../docs/host/derive.md) shows compiler-generated structural
traits for data declarations. Only the root module's
`io`, `io const` and `io let` declarations become Wasm exports; they must fit
the guest ABI, and Wasm emission keeps the declarations they reach. Unused
source declarations are still checked. Use `squid build --prelude none` for a
freestanding module.
The project API and CLI resolve relative file imports and map `std/` to this
directory. Configure additional directory aliases through `BuildOptions::aliases` or
`--alias`. General module re-exports are not implemented yet.

All examples below use the default prelude. Values/functions use `snake_case`;
types and constructors use `PascalCase`. Functions are curried:
`func left -> right
=> return ...` abbreviates
`func left => return func right => return ...`, and both are called
`function left right`.

See the [API and performance audit](PERFORMANCE.md) for measured costs,
optimization guarantees and remaining work.

## Pure functions

| Function                    | Result or behavior                        |
| --------------------------- | ----------------------------------------- |
| `identity value`            | `value`                                   |
| `apply function value`      | `function value`, also `function $ value` |
| `always value ignored`      | `value`                                   |
| `compose outer inner value` | `outer (inner value)`                     |
| `first >>> second`          | Left-to-right composition `func x => second (first x)` |
| `outer <<< inner`           | Right-to-left composition `func x => outer (inner x)`  |
| `flip combine right left`   | `combine left right`                      |
| `on combine project a b`    | `combine (project a) (project b)`         |
| `Bool.not value`            | Exchanges `true` and `false`              |

```squid
const increment = func value => return value + 1
const double = U32.mul 2
const transform = compose double increment

io const answer = func () => return transform 20

io const inferred = func () => do:
  let same = func value => return value
  if same true:
    return same 42
  return 0
```

`answer ()` returns 42. Closures capture values without observable aliased
mutation. Pure local bindings generalize independently at
each use. Higher-order functions propagate the inferred effect rows of
callbacks. Creating an effectful closure is pure; calling it requires the
corresponding provider. Deferred work uses ordinary Unit callbacks; `and` and
`or` short-circuit their right operand directly. See
[effects and controlled IO](../docs/language/effects-and-io.md).

Plain `do:` blocks produce `()` when they fall through. Their last expression
statement is discarded. Use `return value` to give the nearest block a result.
Expression bodies such as `const answer = func () => 42` give the function its
result directly.

## Characters and runes

`Char` is a one-byte ASCII character. `Rune` is a Unicode scalar backed by
`U32`. The two types carry the `CharCode` and `RuneCode` domain proofs.
Wrapping a proven code or reading a character's numeric representation needs
no validation or allocation.

```squid
let ch: Char = 'A'
let rune: Rune = 'é'
let ascii: #[Char] = "abc"
let runes: #[Rune] = "café"
let utf8: #[U8] = "café"
let byte: U8 = from ch
let scalar: U32 = from rune
let round_trip = Rune.from rune.code
```

For arbitrary numbers, `Char.try_from` and `Rune.try_from` return `Maybe`.
The same conversions are available through `std/convert.try_from`.
`string.chars` yields runes. Use `string.from_char` and `string.from_rune`
for individual values, or `from_chars` and `from_runes` for borrowed arrays.
`string.to_chars` returns `Maybe #[Char]` because its input may contain
non-ASCII scalars. `string.to_runes` returns `#[Rune]`. `text.rune_at` checks
an index and scalar value in `Text` (`#[U32]`).

## Type equality

Wrap a value or constructor/function witness with `$Type` (or prefix it with
`:`) to compare its concrete type using ordinary `==` and `!=`:

```squid
type Count is data = $Count U32
type Other is data = $Other U32

io const same_value = 1 == 2                         // False
io const same_type = $Type 1 == $Type 2                // True
io const same_nominal = $Type $Count == $Type ($Count 42) // True
io const different = $Type $Count != $Type $Other       // True

io const compare = func () => do:
  let head = $Type $Count
  let witness = $Type ($Count 0)
  return head == witness
```

`Type` and its associated `eq`/`ne` functions are ordinary prelude declarations.
`Type.eq` unwraps both witnesses and uses `@type.same`, which resolves during
specialization. Comparisons include nominal module identity, generic arguments,
and structural element types. Constructor/function witnesses describe their
final result type and are never called by the comparison. Witness expressions
still evaluate once, left to right.

`$Type` takes a value expression: use `$Type 0` for U32 or a constructor witness
such as `$Type $Count`; bare type names such as `U32` are only valid in type
positions. Ordinary value equality continues to use the value type's own `eq`
implementation.

## Maybe and Result

```squid
type Maybe a is data = $Just a | $Nothing
type Result [value, error] is data = $Ok value | $Err error
type Iteration [state, result] is data = $Continue state | $Done result
```

Those declarations describe the prelude's types; do not redeclare them unless
you intend a new nominal type. Constructors are ordinary values. `$Just value`
and `$Just(value)` are equivalent in expressions and patterns.

| Function                               | Behavior                                                             |
| -------------------------------------- | -------------------------------------------------------------------- |
| `Maybe.pure value`                     | `$Just value`                                                        |
| `Maybe.map transform candidate`        | Transforms a present value                                           |
| `Maybe.bind candidate next`            | Calls `next` on a present value; `next` returns a `Maybe`            |
| `Maybe.iterate initial step`           | Iterates with constant call stack; `$Nothing` stops immediately      |
| `Maybe.unwrap_or fallback candidate`   | Extracts `$Just`, otherwise returns `fallback`                       |
| `Maybe.is_some candidate`              | Returns a Bool                                                       |
| `Maybe.to_result error candidate`      | Converts `$Just value` to `$Ok value`, or `$Nothing` to `$Err error` |
| `Result.pure value`                    | `$Ok value`                                                          |
| `Result.map transform candidate`       | Transforms only `$Ok`                                                |
| `Result.map_error transform candidate` | Transforms only `$Err`                                               |
| `Result.bind candidate next`           | Calls `next` on `$Ok`; `next` returns a `Result`                     |
| `Result.iterate initial step`          | Iterates with constant call stack; preserves the first `$Err`        |
| `Result.unwrap_or fallback candidate`  | Extracts `$Ok`, otherwise returns `fallback`                         |
| `Result.to_maybe candidate`            | Keeps `$Ok` as `$Just`, discards `$Err` as `$Nothing`                |

Import `(<$>)` from `std/functor` to map over a value using its `Functor`
implementation. `transform <$> source` maps the payload of a `Maybe`, the
success value of a `Result`, or the elements of an array, view, packed array,
or sequence. Views and sized arrays map to ordinary arrays. Maps transform
their values and preserve their keys.

```squid
const nonzero = func value => do:
  if value == 0:
    return $Nothing
  return $Just value

const candidate = Maybe.bind ($Just 40) nonzero

io const answer = func () => do:
  let $Just value = Maybe.map (U32.add 2) candidate else:
    return 0
  return Result.unwrap_or 0 (Maybe.to_result false ($Just value))

io const inspect = func () => return case $Just ($Just 42) of
  $Just ($Just value) => value
  $Just $Nothing => 0
  $Nothing => 0
```

Matches must be exhaustive. `if let` binds only in its successful branch;
`let pattern = value else:` requires an exiting failure branch. The RHS is pure
and evaluated once. For propagating `$Nothing` / `$Err` across multiple steps,
use the prelude `try` adapter with `do try:`:

```squid
const add_present = func left -> right => do try:
  use first <- left
  use second <- right
  return $Just (first + second)
```

`do try:` applies `try` (`Maybe.try` / `Result.try`, or any user type's `.try`
method using `return[do]`) to every `use` statement in the block. `$Nothing` or
`$Err error` exits the enclosing `do` block immediately with that failure value;
`return` returns the block's final wrapped value directly (e.g., `return $Just v`,
`return $Ok v`, or forwarding an already-wrapped `return left.checked_add right`).
`use candidate` binds and discards its successful payload while still
short-circuiting on failure. Ordinary `let` and expression statements do not
unwrap values. Nested `do` blocks have independent targets, and unrelated effects
still require providers.

Loops inside a monadic block also use its `iterate initial step` member. The
callback receives a state and returns a wrapped `Iteration state result`:
`$Continue next` advances with the next state; `$Done result` finishes with a
result, which can have a different type. `$Nothing` or `$Err error` propagates
immediately. Callback effects remain visible to callers. These functions also
work as ordinary calls:

```squid
const step = func count => return
  if count < 42 then $Just ($Continue (count + 1)) else $Just ($Done count)
io const answer = func () => return Maybe.unwrap_or 0 (Maybe.iterate 0 step)
```

`Maybe.iterate` and `Result.iterate` finish each callback before starting the
next, using constant call stack. For a custom monad `M`, `iterate` must
implement the same result and sequencing as repeatedly binding `step state`:
`$Continue` repeats and `$Done value` finishes with `M.pure value`. Its
implementation is responsible for stack safety and any branching behavior of the
monad. This does not make arbitrary recursion stack safe. Blocks without loops
do not require an `iterate` member.

`unwrap_or` is eager. `Maybe.unwrap_or_else fallback candidate` and
`Result.unwrap_or_else fallback candidate` take an ordinary Unit callback: they
call `fallback ()` only for `$Nothing` or `$Err`, once per invocation.
`Maybe.filter predicate candidate` keeps a matching `$Just`, and `Maybe.flatten`
removes one nested `Maybe`.

## U32 and operators

U32 literals are decimal or hexadecimal, optionally separated by underscores:
`42`, `4_096`, `0xFFFF_FFFF`. Values outside 0..2^32−1 are rejected. `U32.add`,
`U32.sub`, and `U32.mul` wrap modulo 2^32; subtraction is not signed arithmetic.

| Operations                             | Purpose                    |
| -------------------------------------- | -------------------------- |
| `U32.add`, `U32.sub`, `U32.mul`        | Binary arithmetic          |
| `U32.eq`, `ne`, `lt`, `le`, `gt`, `ge` | Binary comparisons to Bool |
| `U32.to_f32 value`                     | Rounded numeric conversion |

The prelude defines all standard symbolic operators as ordinary Squid source functions:
`+`, `-`, `*`, `/`, `%`, `&`, `|`, `^`, `<<`, `>>`, `==`, `!=`, `<`, `<=`, `>`, `>=`
via `@type.call`, plus `|>` and `<|` via `@pipe`. `1.0 + 2.0` selects `F32.add`; `1 + 2`
selects `U32.add`. `/` also supports U32 division. There is no implicit numeric
conversion: use `42.0`, `U32.to_f32 42`, or `from 42` when an F32 result is
required by the context.

The generic operator functions use `@type.call "add" left right`. At compile time this
resolves a trait method or associated function `LeftType.add(left, right)` on the left
operand's type. Arguments keep their original order.
The selected function determines the result type and effects. A matching left
implementation takes precedence; an incompatible return annotation is an error.

Nominal types can define associated functions in their owning module:

```squid
type Vec2 is data = $Vec2 { x: F32, y: F32 }
const Vec2.add = func (a: Vec2) -> (b: Vec2) => do:
  let $Vec2 { x: ax, y: ay } = a
  let $Vec2 { x: bx, y: by } = b
  return $Vec2 { x: ax + bx, y: ay + by }

const twice = func value => return value + value
io const answer = func (value: F32) => return twice value
```

Generic functions that depend on associated dispatch are specialized for their
uses before const evaluation and Wasm emission. Dispatch whose operand types the
function itself already fixes, such as `Array.get`'s bounds comparison of a
`U32` index, resolves once inside the function and needs no per-use copy. This
also works through closures, local function aliases, and recursive functions. No
runtime member lookup is emitted. An entry function must have enough type
information to select a concrete implementation; annotate an otherwise
unconstrained entry parameter. Dispatch is selected while specializing reachable
code, so a call with no implementation (`true + false`) in a declaration no
entry reaches is type checked but not reported. `@type.call` also accepts other
literal member names, such as `"distance"`.

Operators are ordinary functions named in parentheses (`func (++) a -> b => ...`,
`const (><) = ...`, `import { (++) } from "./ops"`). Precedence and associativity are
lexical (determined by the operator's spelling with no `infix` declarations). Application
binds tighter than operators. `and` and `or` are reserved short-circuit Boolean keywords:
the right operand runs only when the left operand does not determine the result.

`$` (precedence 0, right-associative) is built-in application syntax: `f $ g $ x` groups
as `f (g x)` and binds below arithmetic and pipes. Unlike Haskell, Squid still evaluates
ordinary arguments eagerly; `$` neither defers work nor handles effects.

```squid
io const answer = func () => return U32.mul 2 $ U32.add 1 $ 20
io const discarded = func () => do:
  use identity $ 42

const invoke = func callback => return use callback 41
io const callback_example = func () => return invoke $ func value => return value + 1
```

An infix RHS can also be a `do:` block or `case` expression without parentheses.
`return f $ value` gives the call result to the block. Inside `do:` or
`do try:`, `return $ value` passes through an already wrapped result.

## Adding multiword numbers

`U64.add_with_carry left right carry_in` returns the low 64 bits of the sum and
a Boolean carry. Pass the carry to the next word when adding large integers.

```squid
func add_words () =>
  let (low, carry) = U64.add_with_carry 0xffff_ffff_ffff_ffffu64 1u64 false
  let (high, _) = U64.add_with_carry 7u64 0u64 carry
  return (low, high) // (0u64, 8u64)
```

## F32 and game math

F32 is an actual IEEE binary32 scalar in inference, const evaluation, and Wasm.
Decimal literals require a decimal point or exponent: `1.0`, `-0.25`, `1e-5`,
`1_000.5_0`. Prefix `-` negates F32 expressions. Parenthesize negative function
arguments: `F32.mul speed (-2.5)`.

| Operations                                 | Purpose                                     |
| ------------------------------------------ | ------------------------------------------- |
| `F32.add`, `sub`, `mul`, `div`             | Binary arithmetic                           |
| `F32.eq`, `ne`, `lt`, `le`, `gt`, `ge`     | IEEE comparisons returning Bool             |
| `F32.neg`, `abs`, `sqrt`                   | Unary math                                  |
| `F32.floor`, `ceil`, `trunc`               | Rounding with an F32 result                 |
| `F32.min left right`, `F32.max left right` | Comparison-based selection                  |
| `F32.clamp low high value`                 | Bounds a value; supply `low <= high`        |
| `F32.lerp left right weight`               | `left + (right - left) * weight`, unclamped |
| `F32.square value`, `F32.length3 x y z`    | Squared value and 3D Euclidean length       |
| `F32.is_finite value`                      | False for NaN and either infinity           |
| `F32.to_u32 value`                         | Truncating, saturating conversion           |
| `F32.wrap period value`                    | Wraps into a positive period                |
| `F32.lerp_angle left right weight`         | Interpolates along the shortest angular arc |
| `F32.sin`, `cos`, `tan`                    | Pure Squid trigonometric approximations      |

```squid
io const negative_zero = -0.0
io const rounded = F32.add 16_777_216.0 1.0

io const vector_length = func () => return F32.length3 2.0 3.0 6.0
io const bounded_speed = func (value: F32) => return F32.clamp 0.0 12.0 value
io const halfway = func (value: F32) => return F32.lerp value 10.0 0.5
io const integer_part = func (value: F32) => return F32.to_u32 value
```

`rounded` is 16,777,216, and `vector_length ()` is 7. Arithmetic rounds each
operation to F32; `lerp` is separate multiply/add, not a fused operation.
Decimal literals round once, ties-to-even, using exact midpoint checks so native
and JavaScript compiler backends agree even at subnormal boundaries. Literal
overflow is an error. Finite underflow can become a subnormal or zero.

Arithmetic follows IEEE behavior: division by zero can produce infinity,
`0.0 / 0.0` expressed as `F32.div 0.0 0.0` produces NaN, and signed zero is
preserved. NaN is unequal to every value, including itself; ordered comparisons
with it are false. `min`/`max` select the right operand when their comparison is
false, including unordered comparisons. Use `is_finite` at application
boundaries that require finite geometry.

`F32.to_u32` truncates toward zero, then saturates to 0..4,294,967,295. Negative
values and NaN yield zero; positive overflow/infinity yield 4,294,967,295.
`U32.to_f32` rounds to the nearest representable F32, so large integers may lose
precision. No bit reinterpretation is exposed as one of these conversions.

Trigonometry uses split constants through 8,192 radians and a fixed-point
reciprocal of 2π for larger finite F32 angles. Nonfinite inputs produce NaN.
`F32.phase seconds radians_per_second` wraps a finite product to [0, 2π). `tan` divides those approximations and is ill-conditioned
near its poles. Keep accumulated game angles wrapped. The compiled numeric
regressions in
[the archived native stdlib tests](https://github.com/mewhhaha/squid-lang/blob/41f92b9846d882ed71e0759b1171fcbd88778f3b/tools/squid-cli/tests/guest_types_lowering/stdlib.rs)
check approximation error over the supported domain and NaN outside it.

Host scalar exports use Wasm `f32` parameters and results. See
[the guest ABI](../docs/host/guest-abi.md#values-and-wasm-signatures).

## Arrays

In the compiler, `#[1, 2]` has type `#[U32]` (`Array U32`, a unified contiguous
dynamic array supporting `push`, `pop`, `truncate`, `reserve`, and `extend` when
uniquely owned). A fixed-length type annotation `#[N; T]` selects a statically
sized array whose length cannot change. Arrays support indexing (`xs[i]`),
views (`&xs[start..end]`), `length`, `is_empty`, `get`, `set`, `copy`, and
`@freeze` (`*#[T]`). Numeric arrays are the collection type accepted by the host
ABI.

Import [array.sq](array.sq) for `map`, `filter`, `filter_map`, `fold_left`,
`any`, `all`, `concat`, `flatten`, `indices`, `prefix_sums`, and related
helpers. `fold_left`, `filter`, `any`, and `all` propagate callback effects;
`any`/`all` stop early and return `false`/`true` respectively on an empty array.
Comprehensions (`#[x * x | x <- values, x > 0]`) and `for` loops traverse arrays
and integer ranges (`0..n`).

Arrays use contiguous checked rows (`#[U8]` and `#[Bool]` are 1-byte packed;
other scalars and unboxed aggregates are stored flat inline). Helpers such as
`Array.push` take `own #[a] -> a -> #[a]` to append in place and return the
updated owner. Views and shared handles (`*#[T]`) are read-only; use `copy`
when an independent uniquely owned copy is needed. See
[collection and ownership contracts](../docs/language/guide.md#lists-arrays-and-libraries).

### Packed sequential arrays (`%[T]` / `Packed T`)

`%[1, 2]` constructs a packed non-indexable sequential array of type `%[U32]`
(`Packed U32`). Because `%[T]` disallows random indexing, slicing, and element
links, the compiler lowers sum types to split-stream storage (dense `U8` tag
stream + per-variant contiguous payload streams with fused `for`+`case`
dispatch), multi-field records and tuples to Structure-of-Arrays (SoA) columns
with touched-column projection, and scalars to flat sequential cursors.

The prelude exposes `Packed.length`, `Packed.is_empty`, `Packed.with_capacity`,
`Packed.reserve`, `Packed.push`, `Packed.pop`, `Packed.extend`,
`Packed.extend_array`, `Packed.extend_view`, `Packed.copy`, `Packed.concat`,
`Packed.to_array`, and `Packed.from_array`, alongside `Array.to_packed`,
`Array.from_packed`, and `Array.extend_packed`. `Array.extend`,
`MinArray.extend`, `Packed.extend`, and `Seq.extend` accept any iterable source
(`#[T]`, `&[T]`, `%[T]`, `~[T]`, sized/min-length, and frozen collections);
sources whose layout comes only from expected type (like `collect` or bare
`@storage.with_capacity`) should name their target collection explicitly.
`%[T]` also supports `for`
iteration, comprehensions (`%[x * 2 | x <- xs]`), spreads (`%[a, ...xs, b]`),
`@freeze` (`*%[T]`), `fork` rollback, and module `const` values.

### Reversible generative sequences (`~[T]` / `Seq T`)

`~[1, 2]` constructs a reversible generative SIMD-RRB sequence of type `~[U32]`
(`Seq U32`). Internally, `~[T]` combines 16-way `v128` SIMD prefix-routed tree
nodes, a readable inline focus gap for `O(1)` cursor-local edits, and six tagged
leaf flavors: flat buffers, split-stream packed sums, inline SoA packed records,
zero-copy frozen `*#[T]` spans, `O(1)` `Seq.repeat`, and `O(1)` `Seq.ramp`.

Arrays, views and sequences share the same indexed methods. For example,
`func item_at values -> i => values.at i` works with all three. The
`at` method traps outside the collection. Use `values.get i` when an
out-of-range index should give `$Nothing`.

The prelude exposes `Seq.length`, `Seq.is_empty`, `Seq.at`, `Seq.get`, `Seq.with_capacity`,
`Seq.reserve`, `Seq.push`, `Seq.pop`, `Seq.push_front`, `Seq.pop_front`,
`Seq.insert`, `Seq.remove`, `Seq.reverse`, `Seq.split`, `Seq.concat`,
`Seq.slice`, `Seq.reverse_range`, `Seq.repeat`, `Seq.ramp`,
`Seq.from_frozen_array`, `Seq.copy`, `Seq.extend`, `Seq.extend_array`,
`Seq.extend_packed`, `Seq.extend_view`, `Seq.to_array`, `Seq.from_array`,
`Seq.to_packed`, and `Seq.from_packed`, alongside `Array.to_seq`,
`Array.from_seq`, `Array.extend_seq`, `Packed.to_seq`, `Packed.from_seq`, and
`Packed.extend_seq`. `~[T]` supports `s[i]`, `s[i] := v`, leaf-streaming `for`
loops, comprehensions (`~[x * 2 | x <- xs]`), spreads (`~[a, ...xs, b]`), `O(1)`
`@freeze` (`*~[T]`), `O(1)` CoW `copy`, `O(1)` `fork` rollback, and module
`const` values.

### Rolling reductions, summaries, and SIMD

[rolling.sq](rolling.sq) provides complete overlapping reductions.
`fold step initial width values` reduces each window in order, including
effectful reducers and F32 arithmetic. `monoid combine identity width values`
keeps balanced runs of consecutive values. It merges equal-sized runs as
values arrive and splits the oldest run as values leave. Each slide takes
at most logarithmically many combines. `group combine inverse identity
width values` removes the oldest value on the left before adding the
incoming value. It moves at most two buffered items per slide to prepare
the next half of the queue, so each slide takes constant work outside
the callbacks and input cursor. Both algorithms wait for a full window
before calling a reducer. The fast callbacks must be pure. Callers promise an associative, total combine, a
two-sided identity and, for groups, a two-sided inverse. These are explicit
algebra contracts; use `fold` when they do not hold. Width zero traps before
obtaining the input cursor. Copies of a cursor keep independent windows.

[summary.sq](summary.sq) provides opaque persistent `Summary s` trees.
`build combine identity values` reads its input once; `length tree`,
`get index
tree`, `query combine identity start count tree`,
`set combine index value tree` and `concat combine left right` preserve earlier
versions. Queries use half-open ranges and return the identity for an empty
range. Reuse the same algebra and immutable captures for every operation. Build
is linear; queries, updates and concatenation follow logarithmic paths.

[simd.sq](simd.sq) supplies explicit four-lane U32/F32 operations on
ordinary tuple aliases: arithmetic, shifts, min/max, comparison masks and
bitwise selection, literal shuffles, dot products, bit reinterpretation, an
opt-in relaxed multiply-add, checked array load/store, and ordered or explicitly
pairwise reductions. Lane, rounding and relaxed-multiply-add contracts follow
the language guide; source spelling does not guarantee a particular optimizer
representation. [SIMD semantics](../docs/language/guide.md#simd) specify the
exact arithmetic and admission limits.

Unique linear ownership and lexical borrow checks govern collections. Updates
via `:=` apply only to a uniquely owned binding (never through an alias);
retaining an independent version requires an explicit `.copy`, and read-only
sharing uses `@freeze` (`*T`). The runtime uses planned data stacks without a
tracing collector.

### Array library

Arrays expose prelude members without importing `std/array`: `values.length`,
`values.is_empty`, `values.get(index)`, and `values.set(index)(replacement)`.
The checked operations return `Maybe`. `values[index]` reads with a bounds
check. `values[index] := replacement` updates a uniquely owned array in place
via pure shadowing (failing with `aliased_update` while any borrow or alias is
live); `self` denotes the old element. Nested writes require checked fixed rows
or uniquely owned paths.

Receiver members are ordinary receiver-first associated functions. For example,
`values.get` is `Array.get values`, a function awaiting its index. Record fields
use the same dot syntax and preserve their values during functional updates.

`std/deque` and `std/map` mark the collection parameter with `@[receiver(...)]`,
so one declaration serves both `push_back 3 jobs` and `jobs.push_back 3`.

Import [array.sq](array.sq) for additional collection functions:

```squid
import * as array from "std/array"

const values: Array U32 = #[10, 20, 12]
io const answer = func () => return array.fold_left U32.add 0 values
```

- `length values` and `is_empty values` inspect length without visiting elements
  in Wasm.
- `at index values` reads an element; `replace index value values` returns an
  updated array. An invalid U32 index traps in Wasm or fails const evaluation.
- `get index values` and `set index value values` return `Maybe` instead of
  trapping on an invalid index.
- `fill count value` allocates an array with a repeated value;
  `generate count generator` calls a pure generator for each index in order.
- `fold_left reduce initial values` visits elements left-to-right.
- `any predicate values` and `all predicate values` stop as soon as the result
  is known. Empty arrays return `false` for `any` and `true` for `all`.

`fold_left`, `any`, and `all` propagate callback effects. Array construction
through `generate`, `map`, `filter`, and `filter_map` requires pure callbacks.
Array elements are homogeneous. The owned profile requires checked fixed inline
rows and valid borrowed descriptors; arbitrary nested owning arrays and runtime
closures are not promised. Empty arrays infer their element type from use.
Tuples use `(42, true)` and `(U32, Bool)` syntax; `@product.get pair 0` requires
a statically known tuple shape.

Owned arrays use checked contiguous rows. Direct element updates (`:=`) and
grow/shrink operations (`push`, `pop`, `truncate`, `reserve`, `extend`) require
unique ownership (`own`). Source folds and predicates preserve iteration order
and callback effects. Explicit copies (`.copy`) express independent versions
rather than depending on hidden CoW copying.

The const evaluator retains immutable collection values. Appending or
prepending to the latest version uses unused buffer slots and grows the buffer
geometrically, making repeated construction linear in work and storage. Earlier
versions retain their original contents. Branching from an older version copies
its elements; indexed updates also copy and can still make staged update loops
quadratic. Reserved slots count against the evaluator's storage budget.
Collection patterns remain unimplemented. Numeric arrays cross the host ABI as
copied `Uint32Array` or `Float32Array` values; tuples and other composite values
remain internal.

See [the executable array example](../examples/arrays.sq).

## Current boundary

The prelude and `std/` cover core types (including `I8`..`I64`, `U8`..`U64`,
`F32`, `F64`, `Char`, `Rune`, `String`, `Array`, `Packed`, and `Seq`), pure
data structures and algorithms, and capability-scoped host-IO effects (`Stdio`,
`Fs`, `Clock`, `Env`, `Net`, `Log`, `Entropy`, `Runtime`) over ABI 8 with zero
ambient authority. General type-valued programming and resumable handlers
remain outside the current language core. Libraries provide host interaction
only through explicit entrypoint `Foreign` capabilities (or pure in-memory
handlers in tests). Runtime `Text` and `String` values have no implicit IO or
privileged operations.

For a complete small program, see
[examples/prelude.sq](../examples/prelude.sq).

## Readability helpers

| Form                                 | Behavior                                                       |
| ------------------------------------ | -------------------------------------------------------------- |
| `from value`                         | Converts using the expected destination type's `from` function |
| `value \|> transform`                | Applies `transform` to `value` (defined via `@pipe`)           |
| `transform <\| value`                | Applies `transform` to `value` (right-associative `@pipe`)     |
| `.name`                              | Selects a field or receiver member as a function               |
| `:value`, `:(expression)`            | Creates an ordinary `Type` witness                             |
| `left and right`, `left or right`    | Short-circuits primitive Boolean operands                      |
| `value / divisor`, `value % divisor` | U32 quotient and remainder; zero divisor fails/traps           |
| `a & b`, `a \| b`, `a ^ b`           | U32 bitwise operations                                         |
| `value << bits`, `value >> bits`     | U32 shifts, masking the count to its low five bits             |
| `bit_not value`                      | U32 complement                                                 |

From low to high, lexical infix precedences are `$` (0, right), `|>` (5, left) /
`<|` (5, right), `$`… (10, right), `or` (20, right), `and` (25, right), comparisons
`== != < <= > >=` (30, non-associative) and other `= ! < >`-prefixed (30, left),
`|`… (40, left), `^`… (45, left), `&`… (50, left), shifts `<< >>` and `>>>` (55, left), `<<<` (55, right),
`+ - ~ ?`-prefixed (60, left), `* / %`-prefixed (70, left), and `**`… (75, right).

`from` is ordinary source. Its body uses the general result-directed intrinsic
`@type.result "member" value`; there is no compiler rule for the name `from`.
Use a result annotation when context does not determine the destination.
`F32.from` and `U32.from` delegate to `to_f32` and `to_u32`, respectively.

Math helpers include generic `abs`, `min`, `max`, `clamp`, `lerp`, `square`; F32
`sqrt`, `floor`, `ceil`, `trunc`, `sin`, `cos`, `tan`, `sin_cos`, `wrap`,
`lerp_angle`, `is_finite`, `saturate`, and `smoothstep`, plus `pi` and `tau`.
`sin_cos` returns `(sine, cosine)` using one angle reduction. `tan` also shares
its angle reduction between sine and cosine. `smoothstep low high value` expects
`low < high`; `saturate` clamps to 0..1.

Import [vector.sq](vector.sq) for `Vec2`, `Vec3`, `Vec4`, `Quat`, and `Mat4`
graphics math (`+`/`-`, scalar `*`/`/`, `dot`, `cross`, `length`, `normalized`,
`lerp`, `slerp`, `reflect`, `refract`, `project`, `rotate_vec3`, perspective,
orthographic, and `look_at`). Import [linalg.sq](linalg.sq) for `Mat2`, `Mat3`,
`Mat4`, and general dense `F64` matrices (`Mat`) with transpose, multiply,
determinant, inverse, LU with partial pivoting, Cholesky, QR, and linear-system
solvers.

Additional functions in `std/array`:

| Function                                      | Behavior                                       |
| --------------------------------------------- | ---------------------------------------------- |
| `map transform values`                        | Transforms elements in order                   |
| `filter predicate values`                     | Keeps matching elements in order               |
| `filter_map transform values`                 | Keeps the payloads of `$Just` results          |
| `indices flags`                               | Indices of `true` values, in order             |
| `prefix_sums values`                          | Inclusive U32 prefix sums, wrapping at 32 bits |
| `slice start count values`                    | Copies a checked contiguous range              |
| `concat left right`, `flatten ranges payload` | Concatenates arrays or payload ranges in order |
| `push value values`                           | Appends one value                              |
| `array.zip left right`                        | Pairs elements up to the shorter length        |
| `zip (xs, ys, ...)` (built-in)                | Walks a nonempty tuple of arrays, views, sequences and packed arrays up to the shortest length |
| `unzip rows` (built-in)                       | Separates an array or view of tuples into typed columns in one pass |

Filtering evaluates its predicate/transform once per element. These helpers
handle empty arrays. An invalid slice traps or fails constant evaluation.
Filtering and `indices` append selected values into a local `Array` and return
it directly. `prefix_sums` traverses the input in order, writing each inclusive
sum into one independent destination. Evaluator operation and storage limits
still apply.

## Standard library modules

### Core traits and primitives

| Module | Highlights |
| --- | --- |
| [prelude.sq](prelude.sq) | Implicit core: `Maybe`, `Result`, `Iteration`, `Bool`, `Char`, `Rune`, `String`, `I8`/`U8`..`I64`/`U64`, `F32`, `F64`, `Array`, `Packed`, `Seq`, `collect`, `Layer`/`Handled`, operators, and checked/saturating/bit-op primitives |
| [equality.sq](equality.sq) | Structural `Eq` trait, `eq` and `eq_struct`, and instances for scalars, `Char`, `Rune`, `String`, collections, `Maybe`, `Result`, tuples |
| [ord.sq](ord.sq) | Unified total-ordering `Ord` (`cmp -> Ordering`: `$Less`, `$Equal`, `$Greater`), `min`, `max`, `clamp`, `cmp_struct`, and instances for all primitives, `Char`, `Rune`, `String`, arrays, `Maybe`, `Result`, tuples |
| [hash.sq](hash.sq) | `Hash` trait, `hash`, `combine`, `hash_struct`, and instances across scalars, `Char`, `Rune`, `String`, collections, `Maybe`, `Result`, tuples |
| [default.sq](default.sq) | `Default` trait and result-directed `default ()` across scalars, `Char`, `Rune`, `String`, `Array`, `Packed`, `Seq`, `Maybe`, and standard collections |
| [convert.sq](convert.sq) | `TryFrom`, `FromStr`, `FromString`, and checked boundary conversions across all integer/float/character types |
| [ops.sq](ops.sq) | Algebraic `Zero` and `One` identity traits for generic reductions |
| [functor.sq](functor.sq) | `Functor` and `(<$>)` mapping over `Maybe`, `Result`, `Array`, views, `Packed`, `Seq`, and `Map` |
| [codec.sq](codec.sq) | Explicit numeric-lane codecs for scalars and structs |
| [char.sq](char.sq) | ASCII `Char` and Unicode `Rune` classification, case folding, digit parsing, and UTF-8 byte-width helpers |
| [index.sq](index.sq) | Checked indexing, full position arrays and stable ordering (`order_u32`, `reorder_f32`) |

### Numeric, math, SIMD, and linear algebra

| Module | Highlights |
| --- | --- |
| [math.sq](math.sq) | Integer `gcd`/`lcm`/`ext_gcd`/`mod_pow`/`mod_inv`/`isqrt`/`pow`/digits, `F32`/`F64` constants (`PI`, `TAU`, `E`, `SQRT2`, `LN2`), `exp`/`expm1`/`ln`/`ln_1p`/`log2`/`log10`/`pow_f64`/`cbrt`/`hypot`, `asin`/`acos`/`atan`/`atan2`, `sinh`/`cosh`/`tanh`/`asinh`/`acosh`/`atanh`, `round`/`fract`/`signum`/`copysign`/`lerp`/`smoothstep`, checked & saturating integer arithmetic |
| [vector.sq](vector.sq) | `Vec2`, `Vec3`, `Vec4`, `Quat`, and `Mat4` (F32 game/graphics math, quaternion `slerp`/rotation, `perspective`/`ortho`/`look_at`) |
| [linalg.sq](linalg.sq) | `Mat2`, `Mat3`, `Mat4`, and general dense `F64` `Mat` (`mul`, `transpose`, `det`, `inv`, LU with partial pivoting, Cholesky, QR, linear `solve`) |
| [bigint.sq](bigint.sq) | Arbitrary-precision `BigUint` & `BigInt` (`add`, `sub`, `mul`, Karatsuba, 60-bit Harvey/Shoup NTT + `NttPlan`, Knuth D / Newton `div_rem`, `pow`, `gcd`, decimal & radix text/string conversions, `Eq`/`Ord`/`Hash`/`Default`/`Format`) |
| [word.sq](word.sq) | Precomputed nonzero `U64` divisor for exact two-word `div_rem` and carry arithmetic |
| [simd.sq](simd.sq) | `v128` SIMD types (`F32x4`, `I32x4`, `F64x2`, `U64x2`, `U16x8`, `I16x8`, `U8x16`, `I8x16`), signed/unsigned comparisons & predicates, multi-byte slides, shuffles, swizzles, bitmasks, `(u8_shr k x) & mask` folding, relaxed FMA, checked/unaligned loads & stores, and reductions |

### Collections, iteration, and data structures

| Module | Highlights |
| --- | --- |
| [array.sq](array.sq) | Full array & view suite: `map`, `filter`, `filter_map`, `fold_left`, `fold_right`, `scan`, `first`, `last`, `contains`, `index_of`, `last_index_of`, `rfind`, `rposition`, `starts_with`, `ends_with`, `split_at`, `split_by`, `insert`, `remove`, `swap_remove`, `retain`, `rotate_left`, `rotate_right`, `intersperse`, `zip_with`, `min_by`/`max_by`, `transpose`, `binary_search` |
| [iter.sq](iter.sq) | Push streams & cursor adapters: `empty`, `once`, `unfold`, `successors`, `from_iterable`, `from_view`, `range`, `chain`, `cycle`, `rev`, `dedup`, `flatten`, `flat_map`, `intersperse`, `inspect`, `step_by`, `take`, `skip`, `windows`, `chunks`, `zip_with`, `partition`, `position`, `nth`, `last`, `min_by`/`max_by`, `fold_until`, `try_fold`, `group_by`, `reduce`, and `collect` |
| [consume.sq](consume.sq) | Consumers for streams, scoped producers and logs (`array`, `first`, `last`, `ignore`, `count`, `sum`, `min`, `max`, `fold`, `all`, `filter`, `map`) |
| [map.sq](map.sq) | Open-addressed `Map [k, v]` (with flat `U32`/`U64` fast paths), `iter`, `clear`, `retain`, `filter`, `extend`, `merge`, `upsert`, `remove_entry`, `get_or_else`, `Eq`/`Default`/`collect`, plus unboxed `U32Map` and `U64Map` |
| [set.sq](set.sq) | Hash `Set a` with set algebra (`union`, `intersection`, `difference`, `symmetric_difference`, subset/disjoint), `clear`, `retain`, `filter`, `from_view`, `Eq`/`Default`, plus unboxed `U32Set` and `U64Set` |
| [btree.sq](btree.sq) | Arena-backed balanced AVL `BTreeMap [k, v]` and `BTreeSet a` with O(log n) lookup/insert/remove, `min`/`max`, `floor`/`ceiling`, pruned `range`, sorted iterators, `Eq`/`Default`/`collect` |
| [dsu.sq](dsu.sq) | Disjoint Set Union (Union-Find) with path halving, union by size, `find`, `same`, `union`, `component_size`, `component_count`, `groups` |
| [deque.sq](deque.sq) | Circular-buffer `Deque a` (`push_front`/`back`, `pop_front`/`back`, `get`/`at`/`set`, `clear`, `reserve`, `extend`, `rotate_left`/`right`, `Eq`/`Default`/`collect`) |
| [heap.sq](heap.sq) | `MinHeap a`, `MaxHeap a`, `PriorityQueue [p, v]`, and `MaxPriorityQueue [p, v]` (`push_pop`, `replace`, `merge`, `clear`, `pq_into_sorted_array`, iter cursors) |
| [ring.sq](ring.sq) | Fixed-capacity power-of-two ring buffer (`push_front`/`back`, `pop_front`/`back`, `iter`, receiver methods) |
| [pool.sq](pool.sq) | Generational arena `Pool a` with ABA-safe `Handle` (`Eq`/`Hash`/`Ord`/`Format`), `remove_value`, `clear`, `retain`, `iter`, `Default` |
| [bitset.sq](bitset.sq) | Dense `BitSet` (O(popcount) `iter`/`ones`, set algebra, `toggle`, `invert`, `first_one`, `Eq`) and 2D `BitGrid` |
| [rolling.sq](rolling.sq) | Sliding-window `fold`, persistent-monoid `monoid`, invertible `group` reductions, and `window_sums` of `U32` views |
| [summary.sq](summary.sq) | Persistent O(log n) monoid-annotated `Summary s` sequence tree (`build`, `query`, `set`, `concat`) |
| [memo.sq](memo.sq) | Effect-based `Memo [k, v]` memoization backed by `Map` or dense arrays |

### Algorithms

| Module | Highlights |
| --- | --- |
| [sort.sq](sort.sq) | In-place introsort (`sort` via `std/ord.Ord`, `sort_by`, `sort_by_key`), stable index ordering (`order_u32`, `reorder_f32`), `top_k`, `reverse`, `is_sorted`, `lower_bound`, `upper_bound`, `binary_search`, `binary_search_by` |
| [graph.sq](graph.sq) | `bfs_reachable`, `bfs_distances` (arrays or streams of neighbors), `bfs_shortest_path`, `bfs_01`, `dfs_preorder`, `dfs_postorder`, `has_cycle`, `toposort` (Kahn), `dijkstra`, `astar`, `bellman_ford`, `floyd_warshall`, `scc` (Kosaraju), `connected_components`, `mst_kruskal`, `is_bipartite` |
| [grid.sq](grid.sq) | 2D `Point`, `Dir` (4-way), `Dir8` (8-way), flat `Grid a` (`from_fn`, `row`/`col`, `flip_h`/`flip_v`, `subgrid`, `flood_fill`, `connected_region`, `iter`/`coords`, `Eq`/`Format`) |

### Text, bytes, serialization, and parsing

| Module | Highlights |
| --- | --- |
| [bytes.sq](bytes.sq) | `#[U8]` / `&[U8]` helpers: full LE/BE `U16`..`F64` readers (`read_*`, `try_read_*`), in-place unaligned writers (`write_u32_le`, `write_u64_le`), and append writers (`append_*`), multi-byte search/split/replace, general decimal/scientific float formatting & parsing, radix 2..=36 integer formatting & parsing |
| [string.sq](string.sq) | UTF-8 `String`, zero-copy `StringView`, `Builder`, `Chars`/`CharIndices`, ASCII case/checks, `trim*`/`strip*`/`split*`/`rsplit*`/`replace*`/`pad*`/`repeat`, full integer/float/radix parsing & formatting |
| [text.sq](text.sq) | Unicode-scalar `Text` (`#[U32]`) operations, `Format` trait, number/collection formatting |
| [fmt.sq](fmt.sq) | Template `format` (`{}`, `{0}`, `{{`, `}}`), `Display` trait re-export for `$"..."` interpolation, `pad_left`/`pad_right`/`center`, `hex*`/`bin*`/`oct*`, `fixed_f64`, `sci_f64`, `decimal_f64`, `bytes_size` |
| [json.sq](json.sq) | Zero-GC flat-arena RFC 8259 JSON parser (`parse`, `parse_view`, `parse_text`) with lossless 64-bit integer storage (`as_i64_exact`), programmatic `JsonBuilder`, compact & pretty `stringify*`, and `#for`-based `JsonEncode` / `to_json_struct` |
| [regex.sq](regex.sq) | Byte regex engine with SIMD prefiltering, a flat DFA and PikeVM capturing groups (`captures`, `captures_all`, `replace_all_captures` with `$0`..`$9`/`${n}`/`$$`), counted quantifiers `{m,n}`, `\b`/`\B`, inline/scoped flags `(?i)`/`(?m)`/`(?s)`, `split`, `replace_first`, `replace_with`, and reusable `FindIter`. `find`, `is_match` and `find_iter` accept arrays and views. A cursor borrows both the pattern and the input through its last read. A single search takes O(n × m) for n bytes and m states. Successive searches may revisit a suffix. |
| [csv.sq](csv.sq) | RFC 4180 CSV/TSV parser, serializer, and header-keyed record maps |
| [encoding.sq](encoding.sq) | Hex, RFC 4648 Base64 & Base64URL (padded/unpadded), Base32, percent-encoding, and query-string codec |
| [compress.sq](compress.sq) | Pure-Squid RFC 1951 DEFLATE (stored/fixed/dynamic Huffman), RFC 1950 Zlib, and RFC 1952 Gzip |
| [string_pattern.sq](string_pattern.sq) | Runtime `PatternSource`, `Display`, and `TemplateOutput` helpers for symmetric `$"..."` template matching and interpolation across `String`, `StringView`, `Text`, `&[U32]`, `&[U8]`, and `#[U8]` |

### Utilities, cryptography, and testing

| Module | Highlights |
| --- | --- |
| [rand.sq](rand.sq) | SplitMix64 & Xoshiro256++ `Rng`, unbiased ranges, normal/Bernoulli variates, Fisher-Yates `shuffle`/`choose`/`sample`/`weighted_index`, and `Entropy` capability effect (`with_seed`, `with_sys`, `with_host`) |
| [crypto.sq](crypto.sq) | Constant-time primitives (`ct_barrier_*`, `ct_mask_*`, `ct_eq_*`, `ct_lt_u32`, `ct_select_*`, `constant_time_eq`), linear `SecretBytes` & `@crypto.zeroize` (`zeroize_bytes`/`zeroize_u32`/`zeroize_u64`), CRC-32, Adler-32, FNV-1a 64-bit, SHA-256, HMAC-SHA256 + `hmac_sha256_verify`, RFC 5869 HKDF-SHA256, unkeyed/keyed/`derive_key` BLAKE3, and host-delegated `Crypto` capability effect (`with_pure`, `with_sys`, `with_host`) |
| [datetime.sq](datetime.sq) | Signed nanosecond `Duration`, civil `Date` (Howard Hinnant O(1) calendar), UTC `DateTime`, and ISO-8601 / RFC 3339 parsing and formatting |
| [path.sq](path.sq) | Pure POSIX path normalization, `join`, `parent`, `file_name`, `file_stem`, `extension`, `with_extension`, `components`, `relative_to` |
| [args.sq](args.sq) | Declarative CLI `ArgsSpec` builder, long/short/clustered/inline/`--` argument parser, typed getters, and `--help` text rendering |
| [test.sq](test.sq) | `Test` effect, `run`/`suite`/`group`, structural/ordering/float/string/bytes/Maybe/Result assertions, `skip`, `todo` |
| [build.sq](build.sq) | Project build-script helpers |

`std/crypto` builds on two compiler intrinsics: `@crypto.barrier_{u8,u32,u64}`
(opaque Wasm linear-memory XOR barrier against constant-folding and branch
re-introduction) and `@crypto.zeroize` (linearly consuming an owned array,
zero-filling its full allocated capacity with Wasm `memory.fill`, and committing
an observable sink store so dead-store elimination cannot remove the wipe).
Because WebAssembly VMs and AOT backends (`wtime-aot` / `clang`) do not provide
CPU-level microarchitectural timing guarantees, use the `Crypto` capability
effect (`crypto.with_host` / `SysHost::with_crypto()`) to delegate sensitive
key operations to a native host or audited native crypto backend when
microarchitectural side-channel resistance is required.

### Host-capability effects and runtime coordination

All system capabilities are strictly opt-in through explicit effects and share
the versioned `SSYS1` binary packet protocol over ABI 8 (`#[U32] -> #[U32] ! {Foreign}`),
with zero ambient IO and pure in-memory handlers for deterministic tests.

| Module | Highlights |
| --- | --- |
| [sys_wire.sq](sys_wire.sq) | Versioned `SSYS1` (`0x5353_5953` v1) packet framing, `Sys` effect, `provider`, `with_host`, and LE binary payload helpers |
| [io.sq](io.sq) | `IoError`, `Reader`/`Writer` traits, seekable in-memory `Cursor`, `Stdio` effect (`read_stdin`, `write_stdout`, `write_stderr`, `flush_stdout`), `print`/`println`/`eprint`/`eprintln`/`read_all_stdin`, `with_memory_stdio`, `with_sys`/`with_host` |
| [fs.sq](fs.sq) | `FsError`, `FileKind`, `Metadata`, `DirEntry`, `Fs` effect (`read_file`, `write_file`, `append_file`, `path_exists`, `is_file`, `is_dir`, `list_dir`, `mkdir`, `remove_file`, `remove_dir`, `metadata`, `rename`), pure `MemoryFs` + `with_memory_fs`, `with_sys`/`with_host` |
| [time.sq](time.sq) | `Clock` effect (`now_unix_nanos`, `monotonic_nanos`, `sleep_nanos`), `now_utc`, `sleep`, `measure`, `with_fixed_clock`, `with_stepping_clock`, `datetime` helpers, `with_sys`/`with_host` |
| [env.sq](env.sq) | `Env` effect (`args`, `get_var`, `set_var`, `remove_var`, `vars`, `current_dir`, `set_exit_code`), `get_var_or`, `with_env`, `with_sys`/`with_host` |
| [net.sq](net.sq) | `NetError`, `SocketAddr`, `TcpHandle`, `HttpMethod`/`HttpRequest`/`HttpResponse`, `Net` effect (`tcp_connect`/`read`/`write`/`close`, `http_request`), `http_get`/`http_post`, `with_mock_net`, `with_sys`/`with_host` |
| [log.sq](log.sq) | `Level` (`$Trace`..`$Error`), `LogEntry`, `Log` effect, `trace`/`debug`/`info`/`warn`/`error`, `with_consumer`, `with_min_level`, `with_noop`, and `with_trace` (`@trace` bridge) |
| [runtime.sq](runtime.sq) | `SRT1` (`0x5352_5431` v1) packet framing and `Runtime` effect for `#kernel` and `#process` orchestration |
| [kernel.sq](kernel.sq) | Typed `#kernel` batch compute (`run`, `prepare`, `run_prepared`, `submit`, `poll`, `await_job`) over `Runtime` |
| [process.sq](process.sq) | Typed `#process` isolated actor orchestration over `Runtime` |
| [flat.sq](flat.sq) | Deterministic flat-word binary wire encoding/decoding for kernels and processes |

## Constructor spelling

Data constructors use `$` in declarations, expressions and patterns (`#` is also
accepted):

```squid
type Optional x is data = $Present x | $Absent
const value: Optional U32 = $Present 42
const answer = case value of
  $Present number => number
  $Absent => 0
```

Primitive Boolean values are `true` and `false`. A type annotation uses the type
name without `$`; qualified construction puts the marker before the namespace,
such as `$vector.Vec3 { x: 0.0, y: 0.0, z: 0.0 }`. `:value` is shorthand for the
source-defined witness `$Type value`.

## Standard-library traits

### Natural ordering and sorting

Import `std/ord` (or `std/sort`, which re-exports `Ord` and `Ordering`) for
`cmp`, `sort`, `sort_by`, `sort_by_key`, `compare`, and `is_sorted`. These use
the unified `Ord` trait (`cmp: a -> a -> Ordering` returning `$Less`, `$Equal`,
or `$Greater`). Instances cover all fixed-width integers, `F32`, `F64`, `Bool`,
`Char`, `Rune`, `String`, arrays, `Maybe`, `Result`, and tuples. Floating-point
order puts NaNs last and treats the two signed zeros as equivalent.

```squid
import { sort } from "std/sort"

let ascending = sort #[3u64, 1u64, 2u64]
```

Define `Type.Ord` for a custom type with a total `cmp` function returning
`Ordering` (or compose fields with `std/ord.cmp_struct`). Use `sort_by` or
`sort_by_key` to supply a custom comparator/key for a particular call. Sorting
takes ownership of the array and sorts it in place.

For position-only operations, import `std/index`. The `std/sort` module
also exports both ordering functions. Use `index.order_u32` to leave
the keys in place and visit their positions
in ascending key order. Ties keep their input order. For keys of type
`#[n; U32]` it returns `#[n; Index n]`. Every position can also select a
row from a separate array of the same length, including another order.

```squid
import * as index from "std/index"

func ordered_labels (keys: #[n; U32]) -> (labels: #[n; U32]): #[U32] =>
  let order = index.order_u32 keys
  return #[labels[i] | i <- order]
```

For dynamic keys, use [a scoped length](../docs/language/guide.md#ordering-positions)
to keep the indices tied to the input. The helper allocates one array
of positions. On unsorted inputs above 64 keys, radix sorting uses a
second array of positions and 1,024 counters.

`index.reorder_f32 key ids` returns the supplied positions in ascending
key order. It computes the key once per input position, puts NaNs last,
and preserves the input order for ties, including signed zeros and
different NaN payloads. Both the input and result have type
`#[n; Index n]`. Start with `index.all` or `index.all_view` and apply
the least significant key first. See the [two-key example](../docs/language/guide.md#ordering-positions).

### Hashable keys

`std/map` uses `Hash` from that module and `Eq` from `std/equality`. For
example, `map.insert "north" 9 table` and `map.get "north" table` select the
default policies for `Text`. Define `Type.Hash` and `Type.Eq` for a custom
key. Equal keys must produce the same hash. Integers, booleans, floats, and
arrays of supported elements have instances, as do `Maybe` and `Result` when
their contents support both traits.

The float instances treat all NaNs as equivalent and the two signed zeros as
equivalent, matching `Ord`. Use `@f32.eq` or `@f64.eq` for IEEE equality.

To compare keys another way, wrap the key in its own type and define `Eq` and
`Hash` there. The rule is then part of the map's type, so lookup, growth,
`filter`, and map equality all follow it:

```squid
import * as map from "std/map"
import * as string from "std/string"
import { Eq } from "std/equality"
import { Hash, hash } from "std/hash"

type Caseless is data = $Caseless String

func same (left: Caseless) -> (right: Caseless): Bool =>
  let ($Caseless a, $Caseless b) = (left, right)
  return string.eq_ignore_ascii_case a b

func caseless_hash (key: Caseless): U64 =>
  let $Caseless name = key
  return hash (string.to_ascii_lowercase name)

const Caseless.Eq: Eq Caseless = { eq: same }
const Caseless.Hash: Hash Caseless = { hash: caseless_hash }

func age_of_ada (): U32 =>
  let ages = map.insert ($Caseless "Ada") 36 (map.empty ())
  let $Just age = map.get ($Caseless "ADA") ages else: return 0
  return age
```

### Sets

`std/set` provides `Set a` for element types with `Hash` from `std/hash` and
`Eq` from `std/equality`. Use `@[derive(Eq, Hash)]` for structural keys.

```squid
import * as set from "std/set"

let left = set.from_array #[1u32, 2, 2]
let right = set.singleton 3u32
let combined = set.union left right
let present = set.contains 2u32 combined
```

Construct a set with `empty ()`, `with_capacity n`, `singleton value`,
`from_array values`, or `collect` with an expected `Set` type. Query it with
`length`, `is_empty`, and `contains`. Iterate with `for value in values` or
call `to_array` to materialize the members. Iteration order is
unspecified.

`union`, `intersection`, `difference`, and `symmetric_difference` produce
new sets. Relations include `is_subset`, `is_superset`, `is_disjoint`, and
equality by membership. `insert` and `remove` consume the set they update.
Use `destination := set.extend self source` to add members to an existing
owned set.

### Defaults, conversion, and collection

The expected result type selects an instance for these operations.

```squid
import { from_str, try_from } from "std/convert"
import { default } from "std/default"

let empty: #[U32] = default ()
let parsed: Maybe I64 = from_str "-42"
let small: Maybe U8 = try_from 255u64
let packed: %[U32] = collect #[3u32, 1u32, 2u32]
```

`Default` provides zero for numbers, false for booleans, and empty values
for arrays, packed arrays, sequences, and `Maybe`. `TryFrom [target, source]`
checks conversions between the fixed-width integers. `FromStr` parses complete
boolean, decimal integer, or finite decimal float input. Failed conversions and
parses return `$Nothing`, including floats too large for the target type.
Integer parsing accepts a leading minus for signed
types. The parsers reject leading and trailing whitespace.

`collect` selects a builder from the expected result type. For example,
`let values: #[U32] = collect (0..n)` selects `Array.collect`. It accepts
the same arrays, views, ranges, cursors and producers as a stream parameter.
The prelude supplies arrays, packed arrays and sequences. The collection
modules supply sets, maps, deques, heaps and priority queues. Maps take
`(key, value)` pairs. Define `Count.collect (source: [U32]): Count` to add
a builder for a local type. See [the executable example](../tests/std/traits.sq).

Use `iter.from_iterable` to feed any iterable accepted by `for` into a push
pipeline. Seeded `iter.adjacent_pairs_from` emits `(previous, current)` for each
item, with the seed as the first predecessor.

### Consumers

A `Consumer [item, state, result]` is a tuple of initial state, a pure step
and a pure finalizer. The step owns the current state and returns a
`Step state`. The finalizer takes the last state and produces the answer.
Use `consume.fold seed advance finish` when every item should be processed.

```squid
import * as consume from "std/consume"
import * as iter from "std/iter"
import * as log from "std/log"

func stats values =>
  return use iter.reduce (consume.all (consume.first (), consume.count ())) values

func two_items () =>
  let first = produce scoped consume.first ():
    yield 7u32
    yield 8u32
  return first

func work (): U32 ! { log.Log } =>
  use log.info "app" "starting"
  use log.warn "net" "retry"
  return 42

func report () =>
  let warnings = consume.filter (func (e: log.LogEntry) => e.level == $log.Warn) (consume.count ())
  return log.with_consumer $log.Info (consume.all (consume.first (), warnings)) work
```

`stats` counts every item while retaining only the first.
`consume.all` accepts a tuple of consumers that share an item type. It keeps
the order and nesting of their results. Each branch stops independently.
When all branches stop, the source stops. Each finalizer runs once on normal
completion, even with no items.

`consume.map f sink` transforms incoming items before feeding them to
`sink`. `consume.filter pred sink` skips items that fail the predicate.

Where the consumer runs determines what a stop means.

| Caller | When the consumer stops |
| --- | --- |
| `iter.reduce` | Ends stream traversal and returns the finalized result. |
| `produce scoped` | Leaves the producer immediately. In `two_items` the second yield never runs. |
| `log.with_consumer` | Stops feeding entries. The application keeps running and returns its own result alongside the consumer's answer. |

`report ()` returns 42, the first enabled entry and a warning count of one,
grouped as `(value, (first, count))`. The `Log` handler owns the consumer
state and returns the pair from its `try` block. It still answers
`Log.enabled` according to the minimum level, even after the consumer stops.
Use `log.with_noop` to disable logging entirely. Other effects pass through
to the enclosing handlers.

### Early stopping in push streams

The push functions in `std/iter` pass an owned accumulator and an item to a
step. Return `iter.continue_with state` to request another item or
`iter.stop_with state` to finish immediately. A custom producer checks the
returned `Step` before advancing. `fold_until` exposes the stop decision to a
consumer, while `fold` and `fold_own` accept callbacks that return the next
accumulator directly.

`find`, `any`, `all`, and `take` stop upstream production when their result is
decided. `take 0` never starts its source. When `take` is used in an inner
stream, reaching its limit completes that stream and lets `flat_map` advance
to the next one.

## SIMD (`std/simd`)

`std/simd` provides explicit 128-bit Wasm SIMD (`v128`) types and operations
across `U32x4`, `F32x4`, `U64x2`, `F64x2`, `U16x8`, `I16x8`, and `U8x16`:

- **Constant vectors & zero-spill inline returns:** `simd.u8x16 #[b0, ..., b15]`,
  `simd.u16x8 #[w0, ..., w7]`, `simd.i16x8 #[w0, ..., w7]`, and constant `*_splat`
  calls fold directly to a single `v128.const` (and fold directly into
  `i8x16.shuffle` lane immediates when passed to `simd.u8_shuffle` or
  `simd.u8_slide_right_1`). `@[inline]` helpers returning `v128` vectors preserve
  vector values across return slots with zero `extract_lane`/`splat`/`replace_lane`
  roundtrips.
- **Loads & in-place stores (data-last):** `load`, `load_u8x16`, `load_u16x8`,
  `load_u64x2`, `load_f64x2` read from `#[T]`, `#[N; T]`, or `&[T]`;
  `store`, `store_u8x16`, `store_u16x8`, `store_u64x2`, `store_f64x2` update
  owned `#[T]` and fixed-length `#[N; T]` arrays in place with zero copies.
- **Byte & 16-bit lane ops:** `u8_*` and `u16_*` provide arithmetic, shifts,
  min/max, comparisons (`eq`/`ne`/`lt`/`le`/`gt`/`ge`), bitwise (`and`/`or`/`xor`/
  `andnot`/`not`/`select`), predicates (`any_true`/`all_true`/`any_eq`/`any_ne`/
  `any_lt`/`any_le`/`any_gt`/`any_ge`), lane extraction (`u8_extract`,
  `u16_extract`), pairwise widening (`u16_extadd_pairwise`,
  `u32_extadd_pairwise_u16`), signed dot product (`i32_dot_i16`), horizontal
  reductions (`min_all`/`max_all`/`sum_all`), `u8_slide_right_1`, `u8_swizzle`,
  `u8_shuffle`, and `u8_bitmask` / `u16_bitmask` / `u32_bitmask`.
- **Slicing:** `simd.u8x16_slice_u64 byte_off lanes` and
  `simd.u8x16_slice_u32 byte_off lanes` extract overlapping little-endian windows.

