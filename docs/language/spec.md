# Squid Language Specification (vNext)

Revision 6 — 23 December 2026.

This document defines the Squid vNext language target. It specifies syntax,
static rules, ownership, effects, traits, compile-time evaluation and dynamic
traps. The [executable guide](guide.md) describes the current compiler.

Revision 6 specifies how inference preserves input modes (§9.3), how layout
affects member selection (§8.4), which bindings an update replaces (§9.2),
where control transfers (§9.5, §10.2) and when effects run (§9.7).
The [conformance suite](../../tests/spec/README.md) records the known
differences for a tested subset, with migration examples.

---

## 1. Core Identity & Design Rules

Squid is a pure, value-semantic, data-oriented language compiling directly to
WebAssembly. Every design rule below is an invariant:

1. **Pure shadowing is the only mutation model.** Every value is logically
   immutable, arrays included. `let` always introduces new names; `:=` (with
   `self`) always evolves an existing binding, nested path, or loop/branch
   carry. No code can ever observe another name mutating a value it holds.
2. **Intrinsics are symbols; user types are names.** Built-in type constructors
   and modes use compact symbols (`#[T]`, `#[n; T]`, `*T`, `->`, `*(A -> B)`).
   User-defined and standard-library types use `PascalCase` names.
3. **Transfers are visible.** A read keeps its source live through the last
   use of the borrow. A consuming parameter declares `own`. The caller
   chooses `@copy`, `@freeze` or `fork` when two versions must coexist.
   The compiler cannot insert an implicit linear-time copy to satisfy a
   consuming call.
4. **A module parses without knowing any declaration.** Operator precedence and
   associativity are derived lexically, name casing decides syntactic class, and
   no declaration alters parsing.
5. **Declarations determine the module's names.** Parsing determines names,
   arities, written modes, annotations and source locations. Checking resolves
   inferred types, effects and member requirements. Reuse an interface only
   once the facts it exposes are known. Compile-time evaluation and typed
   reflection operate inside bodies and cannot add module-level names.
6. **One meaning per program.** Every build tier preserves identical wrapping
   integers, IEEE 754 floats (with canonical positive quiet NaN `0x7fc00000`
   produced by all `F32` arithmetic and rounding operations `+`, `-`, `*`, `/`,
   `sqrt`, `floor`, `ceil`, and `trunc` across scalar Wasm, `@spark` SIMD,
   `std/simd`, and `#run`), trap behavior, and effect order.
7. **Effects are visible.** Calls with residual effects require `use`,
   including deferred `use <~` and `return use` (Section 9.7).

Terms

- **Error**: static rejection during compilation (no Wasm emitted).
- **Trap**: immediate termination of the current host invocation (uncatchable).
- **Linear (owned)**: a value with exactly one live holder, eligible for
  in-place reuse on `:=` and transfer to `own`.
- **Frozen (`*T`)**: an immutable, `O(1)`-shareable value with `0..∞` holders.

---

## 2. Notation

```
Name       = Alternative | Alternative
"text"     terminal token
A?         optional
A*         zero or more
A+         one or more
A,+        one or more separated by ",", optional trailing ","
A,*        zero or more separated by ",", optional trailing ","
```

`NEWLINE`, `INDENT`, and `DEDENT` are layout tokens (Section 3.2).
`Suite = NEWLINE INDENT Statement+ DEDENT`.

---

## 3. Lexical Grammar

### 3.1 Source Text & Comments

A module is UTF-8. Outside string literals and comments, only ASCII is allowed.
Line endings are LF or CRLF. `//` starts a line comment to end of line; there
are no block comments.

### 3.2 Layout

- Top-level items begin at column 0. Indentation uses spaces only (tabs are an
  error).
- **Suite.** A line ending in `:`, `of`, or `=>` opens an indented suite.
- **Continuation.** A line indented further than the current suite continues the
  preceding item. A line starting with `|` at the current suite's indentation
  continues a data or `case` alternative. A line starting with `.name` continues
  the expression above it (Section 8.4).
- **Brackets.** Line breaks inside `( )`, `[ ]`, and `{ }` are ignored except
  inside a nested suite. Physical line breaks still affect the receiver of a
  leading dot (Section 8.4).

### 3.3 Names & Keywords

```
LowerName = [a-z_] [a-z0-9_]*
UpperName = [A-Z] [A-Za-z0-9_]*
```

- `LowerName`: values, functions, fields, module aliases, type/length variables.
- `UpperName`: types, traits, effects, constructors (always prefixed `$Name`).
- `_` alone is a wildcard in patterns and a typed hole in expressions.

Reserved everywhere:
```
and  as  break  case  const  continue  data  effect  else  ever  false  for
fork  func  if  import  in  is  let  not  of  or  produce  return  spark  then
true  type  use  while
```

Contextual keywords (ordinary names elsewhere): `opaque`, `trait` (after `is`);
`pub`, `export` (start of module item); `from` (imports); `where` (after
signature); `self` (RHS of `:=`); `own` (input mode); `handler`
(before `<name>: <Effect> =>` at statement start). Bare `entry`, `kernel`,
`process`, and `with` are ordinary names.

### 3.4 Literals

```
Integer  = Digit ("_"? Digit)* | "0" ("x" | "X") Hex ("_"? Hex)*
Float    = Digits "." Digits Exponent? | Digits Exponent
Exponent = ("e" | "E") ("+" | "-")? Digits
String   = '"' (Character | Escape)* '"'
Escape   = '\"' | "\\" | "\n" | "\r" | "\t"
```

- Integer literals accept optional width suffixes (`u8`, `i8`, `u16`, `i16`, `u32`, `i32`, `u64`, `i64`), adopt the expected integer or integer-domain type, and default to `U32`.
- Float literals accept optional width suffixes (`f32`, `f64`), adopt the expected float type, and default to `F32`.
- Out-of-range literals are errors. Integers never coerce to floats.
- Character literals represent one Unicode scalar. ASCII literals such as `'a'`
  adopt an expected `Char`, `Rune`, `U8`, or `U32` type. Non-ASCII literals
  such as `'é'` adopt `Rune` or `U32`. With no expected type they default to
  `U8` for ASCII and `U32` otherwise.
- String literals (`"..."`) default to UTF-8 `String`. An expected `#[U8]`
  selects UTF-8 bytes, `#[U32]` or `#[Rune]` selects Unicode scalars, and
  `#[Char]` selects ASCII characters and rejects non-ASCII input. A string
  literal passed to a read-only view parameter uses the corresponding array
  element type before borrowing. A literal also adopts an expected literal
  string domain (`"red" | "green"`).
  Byte-string literals (`b"..."`) produce `#[U8]` and allow arbitrary bytes.
- Template strings (`$"..."`, with no whitespace between `$` and `"`) support
  symmetric interpolation in expressions (`$"hello {name}, sum = {a + b}"`) and
  pattern matching in `case`, `if let`, `else let`, and `let ... else:`
  (`$"{left}->{right}"`). Double braces (`{{`, `}}`) denote literal braces.
  Interpolated expressions format values via `Display` (from `std/fmt` /
  `std/string_pattern`), defaulting to `String` and adapting contextually to
  `Text` (`#[U32]`) or `#[U8]`. Space-separated `f $ "x"` and `return $ "x"`
  remain ordinary `$` application/forwarding.
  A template pattern with one or more captures reads its value through
  `PatternSource`, whose three operations find the outer ends, find the next
  delimiter and make one capture (a zero-capture template lowers directly to
  an ordinary string pattern). Captures are made only after every delimiter is
  found.
- `true` / `false` have type `Bool`; `()` has type `Unit`.

### 3.5 Punctuation Table

| Mark | Expressions & Statements | Types | Patterns |
| --- | --- | --- | --- |
| `.` | member / chain / field splice `.(f)` | type member / trait output | |
| `..` | range (`start..end`) | | |
| `...` | collection spread (`#[a, ...xs]`) | | collection rest (`[a, ...rest]`, `[a, ...]`) |
| `[ ]` | indexing (`xs[i]`); stream comprehension (`[e \| x <- xs]`) | traversal (`[a]`), type arguments (`Result [a, b]`) | collection pattern (`[a, b]`, `[a, ...rest]`) |
| `:` | suite opener; annotation; field | annotation; field | field |
| `=` | definition | definition; field default | |
| `:=` | shadowing evolution | | |
| `->` | curried parameter separator | function type | |
| `=>` | function / arm body | | arm body |
| `<-` | comprehension generator; strict `use` bind | | |
| `<~` | deferred independent `use` batch bind | | |
| `$` | constructor (`$Just`), application (`f $ x`) | | constructor |
| `#[` | array literal / comprehension | array type (`#[T]`, `#[n; T]`) | |
| `*` | multiplication | frozen / shared (`*T`, `*(A -> B)`) | |
| `+` | addition | | |
| `;` | | length separator (`#[n; T]`) | |
| `&` | bitwise AND, borrow | view (`&[T]`) | |
| `^` | bitwise xor | | pin existing value (`^name`) |
| `\|` | bitwise or; comprehension bar | data alternative | alternative |
| `!` | | effect row (`! {Log}`, `! {Log \| e}`) | |
| `#` | compile-time (`#run`, `#for`, `#if`, `#fields`, `#variants`) | | |
| `@` | compiler intrinsic (`@copy`, `@freeze`) | tag (`@[expr]`) | |
| `_` | typed hole | inferred input type | wildcard |

### 3.6 Significant Adjacency

- `$` touches its constructor name (`$Just`).
- `#[`, `%[`, and `~[` have no internal space.
- `#` touches `run`, `for`, `if`, `else`, `fields`, `variants`. `@` touches its
  name or `[`.
- `*` in type position touches its operand (`*#[U32]`, `*(U32 -> U32)`).
- `[` touching the preceding expression is indexing (`rows[i]`).
- `[label]` or `[target]` touching `for`, `while`, `break`, `continue`, or
  `return` with no space attaches a loop label or targeted return (`for[outer]`,
  `while[scan]`, `break[outer]`, `continue[outer]`, `return[find]`, `return[do]`).
- After a complete operand, a minus token denotes subtraction regardless of
  spacing. `7-1`, `7 -1` and `7 - 1` all yield 6. In operand position, `-`
  denotes negation. Group a negative argument as in `twice (-1.0)`.
- In an application, whitespace before `&` and an identifier touching its
  right side start a borrowed argument. `size &xs[..]` means `size (&xs[..])`.
  Both `a & b` and `a&b` use bitwise AND.
- Adjacency and line breaks distinguish member access, selector arguments
  and chained calls (Section 8.4).

---

## 4. Modules

```
Module      = Import* Item*
Import      = "import" "*" "as" LowerName "from" String
            | "import" "{" ImportName,+ "}" "from" String
ImportName  = Name ("as" Name)?
Name        = LowerName | UpperName
Item        = Reexport
            | Tag* "pub"? (Declaration | EntryKernelDecl | EntryProcessDecl)
Reexport    = "export" "{" ImportName,+ "}" "from" String
Declaration = IoFuncDecl | "io"? (ConstDecl | LetDecl) | FuncDecl | TypeDecl
            | HandlerBinding
IoFuncDecl  = "io" ValuePath Param ("->" Param)* (":" Type ("!" EffectSet)?)?
              Where? "=>" Body
CallablePath     = (LowerName ".")? (UpperName ".")* LowerName
EntryKernelDecl  = "#kernel" FuncDecl
                 | "#kernel" "const" LowerName ":" Type "=" "{" "prepare" ":" CallablePath "," "run" ":" CallablePath ","? "}"
EntryProcessDecl = "#process" "const" LowerName ":" Type "=" "{" "init" ":" CallablePath "," "step" ":" CallablePath ","? "}"
```

- Imports precede all declarations. Import cycles are errors.
- Top-level names can be imported whether or not they are marked `pub`.
- `pub` marks the supported API. Documentation and editor discovery across
  modules list declarations marked `pub`. Imports of unmarked names are legal,
  and their signatures may change. Constructors and effect operations take
  their API status from the declaring type or effect.
- Write attributes above the declaration, including above `pub`.
- `io` marks host Wasm exports on the entry module only (`io name (...) => ...`,
  `io const`, `io let`; at least one entry required). Only the entry module may
  declare entries. `pub` does not change host exports.
- `#kernel` declares a pure, compiler-verified multi-core batch kernel
  (stateless or prepared-context) and binds its entry-module `Kernel [ctx, item, out]`
  handle. `#process` declares an isolated stateful actor (`init` + `step`
  with `own State`) and binds its entry-module `Process [cfg, cmd, reply]` handle.
  Each `CallablePath` must resolve to a named function of the exact required arity.
- Module-level names are declared once (no ad-hoc overloads).

---

## 5. Declarations

### 5.1 Functions

```
FuncDecl  = "func" (ValuePath | "(" Operator ")") Param ("->" Param)*
            Result? Where? "=>" Body
ValuePath = (UpperName ".")* LowerName
Param     = LambdaParam
Result    = ":" Type ("!" EffectSet)?
Body      = Expression | ReturnStmt | Rebind | UseStmt | LazyUseStmt
          | AbortStmt | Suite
```

- Parameter and result types may be inferred, also for `pub` declarations
  and for names that other modules import. The parsed declaration then
  gives the name and arity, and checking the body gives the type and
  effects. `squidc check-exports` reports omitted types without checking.
  An omitted annotation does not grant permission to consume the argument (Section 9.3).
- Each parameter binds one argument. Function application associates to
  the left and arrow types to the right. `step n 2` supplies two arguments.
  Both `pair(n, 2)` and `pair (n, 2)` supply one tuple. There is no implicit
  conversion between these calling conventions.
- A single expression supplies the result directly, even when written on
  the next indented line. A single explicit `return` or `return use` may
  also follow `=>`. An inline rebind or discarded `use` produces `Unit`.
- In an indented statement suite, every path that completes the function
  normally must return a result. This includes `return ()` for `Unit`.
  A `do:` expression has its own fallthrough rule (Section 9.5).
- `func Type.name ...` declares a member in `Type`'s namespace (defining module
  only).
- Module-level functions may refer to one another in any order.

### 5.2 Constants and Module-Level `let`

```
ConstDecl = "const" ConstPath (":" Type)? Where? "=" Expression
ConstPath = (UpperName ".")* Name
LetDecl   = "let" LowerName (":" Type)? "=" Expression
```

- `const` evaluates purely at compile time under a bounded step budget and
  cannot read module-level `let` bindings.
- Module-level `let` initializes once at module startup in dependency order;
  initialization cycles are errors.

### 5.3 Types

```
TypeDecl    = "type" TypeHead "=" Type
            | "type" TypeHead "is" "data" "=" "|"? Constructor ("|" Constructor)*
            | "type" TypeHead "is" "opaque" "=" Type
            | "type" TraitHead "is" "trait" "=" RecordType
            | "type" TypeHead "is" "effect" "=" RecordType
TypeHead    = TypeName TypeParams?
TypeName    = (UpperName ".")* UpperName
TypeParams  = LowerName | "[" LowerName,+ "]"
Constructor = Tag* "$" UpperName (TypeAtom | "{" DataField,* "}")?
DataField   = Tag* LowerName ":" Type ("=" Expression)?
```

- **Alias** (`type A = T`): transparent; recursive aliases are errors.
- **Data** (`is data`): nominal sum/product type. Constructors take 0 or 1
  payload (use a tuple or `{ ... }` named fields for multiple values). Named
  fields may specify pure module-level defaults (`hp: F32 = 100.0`).
- **Opaque** (`is opaque`): nominal wrapper with one private constructor `$Name`,
  erased at runtime with zero allocation overhead. Hiding the representation
  does not relax ownership: an opaque type owns and borrows whatever its
  representation does, in every module (Section 9.3).
- **Type members**: `type Pool.Id = U32` lives in `Pool`'s namespace.
- **Representation invariants** (`@[invariant(...)]`) on a data record or
  constructor join up to 32 facts per attribute with commas or `and`. Alongside
  unsigned field and length comparisons, an `F32` field accepts `is_finite x`,
  `abs x <= C` or `x >= lo and x <= hi`. Use finite `F32` literals or module-local
  constants initialized with those literals, with `C >= 0.0` and `lo <= hi`. A constant
  may use a local transparent alias for `F32`.
  All three forms reject NaN and both infinities. Comparisons
  include the endpoints and preserve the sign of zero. Strict checking rejects
  statically invalid constant construction. At runtime, construction and field
  updates trap on a failed invariant. `flat.decode`, `flat.decode_wire` and
  `flat.decode_batch` return `$Nothing` if any decoded value violates an
  invariant. A proved check may be omitted. Arithmetic on finite fields can
  still overflow.
- **Packed bitfields (`@[packed]`):** A single-constructor `is data` record annotated with `@[packed]` or `@[packed(U8|U16|U32|U64)]` packs `Bool`, integer, flat enum, and range-typed (`0..=15`) fields bit-tightly into a single machine word with static width verification and zero runtime overhead.
- **Structural derives (`@[derive(...)]`):** `@[derive(Eq, Hash, Ord, Codec)]` synthesizes standard trait implementations (`std/equality`, `std/hash`, `std/ord`, `std/codec`) for `is data` records and sums.
- **Receiver methods (`@[receiver(p)]`):** On an unqualified `func` in a
  module, `@[receiver(p)]` also declares the associated function `T.name`,
  where `T` heads the declared type of parameter `p`. The method takes `p`
  first and the remaining parameters in their written order, and calls the
  function. It is inline and has the function's visibility, result, effects,
  ownership and `where` clause. Every parameter needs a plain name that differs
  from the function's, and `p` an annotation that starts with an unqualified
  type name; `io` functions and `[a]` stream parameters are excluded.
  Anything else is a `receiver_parameter` error. As with a method written by
  hand, dot calls find `T.name` only when this module declares `T` itself, not
  an alias or an import. A second declaration of `T.name` is a duplicate.
- **Length variables in data**: A data record may share a length variable across
  fields (Section 6.2), proving equal length across parallel arrays:
  ```squid
  type Robots is data = $Robots {
    pos: #[n; Vec2],
    vel: #[n; Vec2],
    hp:  #[n; F32],
  }
  ```

### 5.4 Traits

```
TraitHead   = UpperName LowerName ("{" LowerName,+ "}")?
Where       = "where" "{" Predicate,+ "}"
Predicate   = TypePath TypeAtom OutputTypes?
OutputTypes = "{" OutputType,+ "}"
OutputType  = LowerName ":" Type
```

```squid
type Eq a is trait = { eq: a -> a -> Bool }
type Mul left { right, out } is trait = { mul: left -> right -> out }

const U32.Eq: Eq U32 = { eq: U32.eq }
const Vec3.Mul: Mul Vec3 { right: F32, out: Vec3 } = { mul: Vec3.scale }

func square (x: a): a where { Mul a { right: a, out: a } } => x * x
```

- A trait is a compile-time nominal record type. Braced names are output types
  determined by the dispatch type.
- There is **no `impl` keyword**. Implementing trait `T` for type `X` is
  declaring `const X.T: T X ...` in `T`'s module or a module owning a concrete
  nominal dispatch argument (for multi-parameter traits such as
  `const F32.MulMat2: Mul [F32, Mat2] { output: Mat2 }`, any concrete local
  nominal argument preceding any uncovered type variable establishes ownership).
  Uniqueness is guaranteed by the namespace.
- Trait implementations are keyed by the resolved trait identity (not spelling),
  so two same-named traits from different modules never collide.
- `where { T a }` is a compile-time hidden argument resolved statically at each
  concrete use. No runtime dictionaries exist unless passed explicitly as a
  normal record parameter.
- A clause also supplies the requirements an implementation derives from it.
  With `Eq a` declared, a body can compare `#[a]`, `(a, a)` or `Maybe #[a]`.
  Exactly one implementation must match the compound type, and the declared
  clauses must supply every trait it needs in turn, up to eight levels deep.
- On a type variable `c` with `where { Collection c }`, `c.item` names the
  output type (qualify as `Collection.item c` if ambiguous).
- **Sound read-only trait lifting:** Any trait parameter whose operations only
  borrow it (no `own` and never appearing in positive/output value position, e.g.
  `Eq`, `Hash`, `Ord`, `Format`, and the operand parameters of `std/ops` traits)
  automatically lifts across `*T`, `#[n; T]`, `#[k..; T]`, `&[n; T]`, `0..<n`,
  and integer domains (`1..`) when the borrowed representation is preserved.
  For example, an implementation expecting `#[U32]` can read `#[Index n]`,
  but one expecting `#[Maybe U32]` cannot read `#[Maybe (Index n)]`. The latter
  uses a spare index value for `$Nothing` and has a different element stride.
  Carrier lifting through nominal wrappers requires a separate implementation.
  Producer or owning traits whose parameter appears
  in output position (`Default`, `Codec`, `FromStr`, `TryFrom`'s target) refuse
  unsafe lifting onto refined or non-empty types.

### 5.5 Effects

```squid
type Log is effect = { write: Text -> Unit }
```

- An effect is a nominal record type of operations. Declaring one grants no IO.
- Calling `Log.write msg` requires `Log` in the enclosing function's effect set
  (`! {Log}`) unless handled by an enclosing `@handle` / `.handle ... .run`
  installation.
- A written effect set such as `! {Log}` is closed. A row tail such as
  `! {Log | e}` allows other effects. Repeating `e` relates the effects of
  separate arrows. For example, `std/array.iterate` forwards the effects of
  its step to its caller. Use independent tails for independent callbacks.
  A label may name an operation, as in `! {Counter.next}`, or a
  parameterized operation, as in `! {State.get U32 | e}`.
  An unannotated forwarding function can infer the effects of its calls.
  Storing a callback in a record does not perform its effects.
- `Foreign` is the sole built-in effect. It marks host callbacks and
  `@trace`, which accepts runtime `Text` and returns `Unit`. Source cannot
  declare or handle `Foreign`.
- **No magic built-in `State` effect.** Scoped `handler` bindings may capture
  and linearly shadow outer locals (Section 9.6), expressing scoped state,
  counters, accumulators, and deterministic replay recorders in ordinary source
  code.

### 5.6 Tags

```
Tag = "@[" Expression "]"
```

Tags attach compile-time constants to type declarations, constructors, or data
fields (`@[Codec.since 3] stamina: F32 = 1.0`). They are readable inside `#for`
reflection (Section 10) and have no other runtime effect.

---

## 6. Types & Intrinsic Symbols

```
Type        = "own"? TypeApply "->" Type ("!" EffectSet)? | TypeApply
TypeApply   = TypePrefix (TypeArg OutputTypes?)?
TypeArg     = TypePrefix | "[" Type,+ "]"
TypePrefix  = "*" TypePrefix | TypeAtom
TypeAtom    = TypePath
            | ArrayType | ViewType | StreamType
            | PackedType
            | SeqType
            | LowerName ("." LowerName)?
            | "(" Type ")"
            | "(" Type "," Type,+ ")"
            | RecordType
ArrayType   = "#[" (LengthExpr ";")? Type "]"
ViewType    = "&[" (LengthExpr ";")? Type "]"
StreamType  = "[" Type "]"
PackedType  = "%[" Type "]"
SeqType     = "~[" Type "]"
LengthExpr  = LowerName | Integer
TypePath    = (LowerName ".")? UpperName ("." UpperName)*
RecordType  = "{" FieldType,* "}"
FieldType   = LowerName ":" Type
EffectSet   = "{" EffectLabel,* ("|" LowerName)? "}"
EffectLabel = TypePath ("." LowerName)? TypeArg?
```

In argument position after a type constructor, brackets delimit type
arguments. Elsewhere `[a]` denotes a single-use traversal (Section 8.2).
For example, `Result [a, b]` has two type arguments. An `own` immediately
before an arrow input belongs to that input, including in an annotated
parameter. Parenthesize the entire arrow to consume the callable itself
(Section 9.3).

### 6.1 Scalars, `String`, & `Text`

- `Unit`, `Bool`
- Signed integers: `I8`, `I16`, `I32`, `I64` (wrapping arithmetic)
- Unsigned integers: `U8`, `U16`, `U32`, `U64` (wrapping arithmetic)
- Floats: `F32`, `F64` (IEEE 754)
- Integer domains & bounded indices: closed/half-open/open-ended integer domain
  types (`0..=255`, `0..<10`, `1..`, `0..`, `-10..`, union domains `0 | 1 | 2`)
  and symbolic bounded index types (`0..<n` / `Index n`) eliminate division-by-zero
  and array bounds checks statically while erasing to their scalar carrier at
  runtime.
- `String`: prelude opaque type (`type String is opaque = #[U8]`) holding
  validated UTF-8 bytes (see `std/string`). Default type of `"..."` literals;
  supported across `Eq`, `Hash`, `Ord`, `Codec`, `Format`, `bytes`, `json`, and
  ABI-8 `io` exports.
- `Char` and `Rune`: opaque scalar types for ASCII and Unicode scalar
  values, respectively. Their representations are `CharCode` (the `U8`
  domain `0..=0x7f`) and `RuneCode` (the `U32` domain
  `0..=0xd7ff | 0xe000..=0x10ffff`). `from` wraps a value with domain
  evidence, and `code` exposes the same evidence for an infallible round trip.
  `try_from` checks an unrestricted integer and returns a `Maybe`.
- `Text`: prelude alias for `#[U32]` Unicode scalar values (see `std/text`).
  `"..."` literals unify contextually with `Text` or string-literal domains
  (`"red" | "green"`) wherever expected. `text.rune_at` checks the index and
  scalar value before yielding a `Rune`. `string.chars` yields runes.
- No implicit numeric conversions; conversions are explicit member calls
  (`count.to_f32`).

### 6.2 Intrinsic Collection Symbols (`#[T]`, `#[n; T]`, `#[k..; T]`, `%[T]`, `~[T]`)

Squid uses four intrinsic collection type symbols, with length changes gated by
unique ownership (`own`) rather than separate grow/resize types:

| Symbol | Mode | Length / Bounds & Layout Guarantee |
| --- | --- | --- |
| `#[T]` | Dynamic (`Array T`) | Contiguous indexable array; supports in-place element writes and `push` / `pop` / `truncate` / `reserve` / `extend` whenever uniquely owned (`own`), and read-only indexing/iteration when borrowed or frozen (`*#[T]`) |
| `#[n; T]` | Fixed / length-linked | Statically fixed length with literal or symbolic linear length arithmetic (`n`, `n + 1`, `a + b`, `n - 1`); shares length across fields or parameters, proves equal length at zero runtime cost, accepts `0..<n` indices without bounds checks, stays zero-runtime (stack / static `.bss`) across `@[inline]` tuple returns and flat records / single-constructor structs, propagates element domains (`#[N; 0..M]`) to downstream indexing, and forbids length changes |
| `#[k..; T]` | Minimum-length / non-empty | Contiguous array statically guaranteed to hold at least `k` elements (e.g. `#[1..; T]` non-empty array created via `Array.non_empty` or literals, permitting total `head` / `last` / `reduce` without `Maybe`) |
| `%[T]` | Packed sequential (`Packed T`) | Non-indexable sequential array optimized for dense storage and streaming `for` loops. Lowers to split-stream storage for sum types (dense `U8` tag stream + per-variant contiguous payload streams, with fused `for`+`case` dispatch), Structure-of-Arrays (SoA) columns for multi-field records and tuples (loading only touched columns), and contiguous flat cursors for scalars. Supports `push` / `pop` / `reserve` / `extend` / `length` / `@copy` / `@freeze` (`*%[T]`) / `to_array`, while rejecting indexing (`p[i]`), slicing (`&p[a..b]`), and element links (`^p[i]`). |
| `~[T]` | Sequence (`Seq T`) | Reversible generative SIMD-RRB sequence (16-way `v128` prefix-routed tree with readable inline focus gap and tagged leaves: flat, split-stream packed sums, inline SoA packed records, zero-copy frozen `*#[T]` spans, `O(1)` `repeat`, and `O(1)` `ramp`). Supports `s[i]`, `s[i] := v`, `push`/`pop`/`push_front`/`pop_front`/`insert`/`remove`, `O(1)` `reverse`/`@freeze` (`*~[T]`) and `O(1)` `@copy` for flat elements, `O(log_16 m)` `split`/`concat`/`slice`/`reverse_range`, leaf-streaming `for` loops, and `O(1)` `fork` rollback, while rejecting contiguous views (`&s[a..b]`), refs (`&s[i]`), links (`^s[i]`), and `truncate`. |

- **Read-only borrow coercion:** A borrowed (non-`own`) parameter of type `#[T]`
  accepts `#[T]`, `#[n; T]`, and `*#[T]`. Inside the callee the array cannot
  grow or shrink, so its length stays fixed for the call.
- **Inferred owned indexing:** An indexed write on an unconstrained
  receiver requires a writable indexed collection. A read of an unannotated
  owned parameter requires a readable indexed collection. These requirements
  preserve the receiver type, including a fixed length supplied by the
  caller. Explicit owned array annotations still constrain the argument.
  An indexing requirement alone establishes no minimum length.
- **Complete rows** in strict index mode use the current array or view
  length. For a positive `U32` width `w`, the strict bounds
  `i < a.length / w` and `j < w` prove `a[i * w + j]` is in bounds.
  The product and sum cannot wrap. The same rule covers `a[i * w]`.
  Reusing a row count requires the measured length and width to remain
  valid. This rule makes no claim that `a.length` is divisible by `w`.
- **Local bounds through records** follow the complete sequence of
  direct fields from the guarded binding. A comparison against
  `state.table.left.xs.length` can justify reads, indexed writes and
  slices of that array. The same rule applies to a loop whose range
  ends at that length. Updating a sibling field or writing an element
  preserves the length. Replacing the array or any enclosing record
  requires new evidence. Every branch and loop path reaching the
  access must preserve the bound. A computed member can depend on
  other fields and does not establish an independent record path.
- **Rows inside records** can use a separate local bound for each
  dimension. A check against `state.rows[i].length` applies to that
  row with the same index binding or constant. Writing a cell
  preserves both lengths. Replacing a row, popping a cell or truncating
  the row requires a fresh bound for the cells. Such edits preserve
  the number of rows.
- **Case guards** must prove their own indexed accesses. In a single
  pattern row, a match such as `[head, ..., last]` establishes a minimum
  length of two for the guard and its arm. An access guarded by
  `i < xs.length and xs[i] != 0` is valid both in the right operand and
  in that arm's body. A later arm cannot assume that the guard succeeded.
  A saved length or predicate still describes the version it inspected.
  After a pop, the new length needs a fresh check. When evaluating the
  replacement in `xs[i] := value` can shrink `xs`, the write checks the
  current bounds even if `i` was valid when selecting the element.
- **Caller-proved bounds** apply in strict index mode. A constant index
  `k` into a parameter or a collection reached through named fields
  can require at least `k + 1` elements at each direct call. Forwarding
  a nested argument prefixes its field path to the required path.
  Cross-function summaries support up to 32 fields and discard a path
  that exceeds this budget. A returned record retains a bound when
  every return preserves the length at the same path on the same
  input. Element writes and updates to sibling fields
  preserve the length. Replacing the collection or an enclosing record
  requires a proof for the replacement. A fixed or minimum field length
  guaranteed by the instantiated record type applies to every value of
  that type. A guard on the old value cannot establish that guarantee.
  Updating another field preserves the required field's type. Updating
  the required field can establish a new bound from the assigned type.
  This bound holds across loop iterations if the loop carries the
  resulting field type.

  If a helper reads `xs[i]`, a direct caller can prove that single
  access using the same evidence as an inline read. The requirement
  follows the array and index when another helper forwards both
  unchanged. A helper that reads additional elements needs a proof
  covering its entire range.

  The checker verifies every direct call, including recursive calls, and
  every explicit reference to the function. A callback's instantiated
  parameter type must guarantee the required length for every invocation.
  An unused helper can retain a minimum as a requirement on its generic
  signature if the parameter or a type reached along the required field
  path is a type variable quantified by that function. A generic element
  type in `#[a]` alone does not qualify. The same rule applies to a
  forwarding function's own parameter and path. In all cases, an
  unchecked use, an unproved argument or an unresolved callback prevents
  this inference. Host inputs and implicit dispatch require an independent
  proof inside the function. Runtime index mode retains its usual checks.
- **Local bounds** can justify selecting between two indices when both are
  strictly below the same length. If `i < xs.length`, the reverse index
  `xs.length - 1 - i` is also in range, as are `xs.length - i - 1` and
  `xs.length - (i + 1)`. The same bound prevents `i + 1` from wrapping
  and permits the exclusive end in `&xs[..(i + 1)]` or `&xs[i..(i + 1)]`.
  A different start still requires proof that it is at most the end.
  Excluding `i + 1 == xs.length` or `i == xs.length - 1` then permits
  reading the next element. For `xs[start + offset]`, the
  guards `start <= xs.length` and `offset < xs.length - start` exclude
  both unsigned wrap and an access at the end. A bound shared by both
  sides of a disjunction or both continuing arms of a guarded branch
  can be used after the paths meet.
- **Clamped indices** can use a minimum if either operand is already
  strictly below the current length. For example, after excluding an
  empty array, `min i (xs.length - 1)` is safe for any `U32` index `i`.
  Subtracting a larger constant requires proof that the length is at
  least that constant. The selector and its resolved comparison must
  implement a minimum. A range ending at a nested minimum is bounded
  by each of its operands.
- **Array growth** lets a saved length serve as an index after a
  successful push. If a sequence of operations adds `k` elements,
  a saved length plus a constant offset below `k` is valid. The base
  can also be capped by the saved length. Reserving capacity contributes
  no elements. A helper can supply a length guarantee when the compiler
  proves the same change on every returning path.
- **Nonempty collections** permit a read or update at index zero. An
  early exit such as `if work.costs.is_empty: return 0` or
  `if work.costs.length == 0: return 0` establishes this for the same
  field until its length can shrink. The predicate must implement the
  length test.
- **Nonempty views** can also be established by ordering the endpoints.
  A valid `&xs[start..end]` already guarantees `start <= end`. On paths
  where `start != end`, its length is at least one. This justifies
  reading element zero. A guard such as `end - start >= 2` also permits
  reading element one of the corresponding view. Constructing the view still requires valid
  bounds on the source.
- **Successful validation** can establish a strict bounds proof for later
  statements in a sequential suite. A direct validator can establish a
  Boolean condition, an exact collection length or a valid slice when
  all normal returns imply that fact. In a branch that tests a direct
  Boolean call, the checker can also use facts shared by all returns
  producing the selected result. Trapping paths establish no normal
  return. The proof applies to the checked arguments. It does not
  survive replacement by a shorter collection or pass between
  independent items of a deferred batch.
- **Validated indices** in strict mode can come from an array or view
  of `U32`. If a complete traversal rejects each value `i >= limit`
  by returning or trapping, subsequent reads from that same collection
  are strictly below the limit. The checker recognizes a single rejecting
  guard per iteration and can carry the result through a direct Boolean
  validator taking the collection and limit. Writing an index requires
  fresh evidence for the resulting collection. Reading `ids[k]` still requires
  a proof for `k`. Using the result to index a second collection also
  requires the validated limit to match its current length or row capacity.
  A complete rejecting scan can also bound individual `U32` record fields.
  A disjunction such as `e.a >= xs.length or e.b >= xs.length` checks
  both fields for later traversals of the same array version. Either
  field can index a destination built by unconditionally appending one
  item per element of `xs`, provided later updates preserve its length.
  A direct helper can require that the indices in one parameter select
  elements of another parameter, or complete rows with a constant width
  from 1 through 64. Every direct call must establish the relationship
  or forward it using its own parameters. Parameter order may change.
  A function used as a callback, an exported host entry or a function
  with no callers cannot rely on this inferred relationship.
- **Validated spans** can be reused after a complete traversal of a
  record array. For each row `s`, reject
  `s.start > xs.length or s.count > xs.length - s.start` by returning
  or trapping. A later loop over `0..s.count` can read `xs[s.start + k]`
  with that loop's index `k`. Both fields must come from the same row of
  the validated array. Skipping rows, replacing either array or changing
  the validated fields requires fresh evidence.
- **Position arrays** from `@storage.indices` have type `#[n; Index n]`
  for an array or view of exact length `n`. The initial values are
  the positions in ascending order. The type guarantees the count
  and element bounds after updates. It allows duplicates. Two orders
  with the same length can be composed by indexing one with the
  elements of the other. The length bound by `@storage.with_indices`
  remains local to its callback.
- **Generated arrays** can satisfy an expected `#[n; T]` when the count
  of `@array.generate` or `@array.fill` is a direct `@storage.length xs`
  and the array or view `xs` has exact length `n`. The same rule applies
  to a direct wrapper forwarding both arguments unchanged. A minimum
  length or an ordinary `U32` parameter cannot establish this equality.
- **Generated indices** in strict mode use the range `0 .. n` for the
  parameter of an inline callback to `@array.generate n`. The same rule
  applies to a direct wrapper that forwards the count and callback
  unchanged as its entire body. Returning `i` or `n - 1 - i` establishes
  that every result is below `n`. A direct read such as `a[b[i]]`
  inherits the element bound of `a` when each read is proved in range.
  A loop of indexed writes can preserve a bound if each value comes
  from the same list at iteration entry or immediately before its write,
  from a list with the same element bound, or is a position proved
  below that limit. Both sides of a branch,
  nested loops and every `break` and `continue` must preserve the bound.
  These rules allow duplicate indices.
- **Swapping index buffers** can preserve both the exact length and
  the element bound. The buffers must agree on each property before
  the loop, and every path through the loop must preserve both.
  A `U32` array filled with zeros has every element below its length,
  including when it is empty. An index below `min x n` can select an
  element of a buffer whose exact length is `n`.
- **Descending cursors** in a `U32` range loop can establish a lower
  bound. If a cursor starts at the exclusive end of the range and each
  path to another iteration decrements it by at most one, the cursor
  is positive at iteration entry. This can prove the subtraction in
  `ids[j - 1]` safe. The upper bound still needs its own proof.
  After the last decrement the cursor can be zero.
- **Paired cursors** can prove the right input of a merge is available.
  In a range `low..high`, start `i` at `low` and `j` at `mid`. The
  checker recognizes a single branch on
  `i < mid and (j >= high or p)` that increments only `i` by one
  in the true arm and only `j` by one in the false arm. When no
  `continue` targets this loop, `j < high` holds on entry to the
  false arm. Each access still needs a matching collection length.
- **Counting passes** can establish a destination bound in strict mode.
  The checker recognizes a zeroed histogram with one counter per digit
  value per pass, an exclusive prefix sum over the active counters and
  a complete scatter of the key positions. Counting and scattering must
  select the same digits of the same keys, optionally through the same
  pure function. The starting positions must cover each key exactly once.
  A list of individually bounded IDs can contain duplicates and is
  insufficient. Each scatter writes the current ID, advances its bucket
  by one and exchanges equally sized buffers after completing the pass.
  Skipping a whole pass must leave the buffers and counters unchanged.
- **Returned indices** can retain both their length and their element
  bound in strict mode. A direct helper can generate forward or reverse
  indices, or fill an array of length `n` with `out[i] := i` over
  `0 .. n`. The fill must cover every slot. The checker can use the
  result when all return paths establish the same limit from a count
  parameter or the length of a collection parameter. Direct wrappers
  can forward this relationship. A partial fill, an unknown return
  path or a change to the result requires a separate proof.
- **Zero-copy freezing:** `@freeze`: `own T -> *T` converts an eligible linear value
  into an immutable, `O(1)`-shareable `*T` in place. Section 9.3 specifies
  the restrictions on array elements.
- **Linked-length fields:** When a record binds a length variable `n` across
  multiple `#[n; ...]` fields, every parallel column is statically proved to
  have the same length.

### 6.3 Frozen / Shared Values (`*T`)

- `*T` is an immutable, freely aliasable value with `0..∞` holders.
- Creating `*T` via `@freeze` is `O(1)` and consumes the linear input (same
  memory, no copy).
- Aliasing, storing in history buffers, or capturing `*T` in closures is `O(1)`.
- Linear types (`#[T]`, `#[n; T]`, structs containing them) pay **zero**
  reference-counting overhead. Only `*T` carries shared lifetime management.
- To evolve a `*T` in place again, take an explicit `@copy` (yielding linear `T`).

### 6.4 Callables (2A + 2B Model)

The expected function type of a literal determines the ownership and
effect requirements of its parameters. A written type can supply this
context through a record field, tuple element, collection element,
constructor payload or branch. The checker verifies the body against
that contract. A parameter that takes an owner still consumes it.

Functions keep curried `a -> b -> c` syntax while distinguishing four callable
forms with explicit cost and zero lifetime annotations:

1. **Saturated direct calls (`add 2 3`)**: compiled to direct Wasm calls with
   zero closure allocation.
2. **Downward templated closures & partial applications (2A)**: a capturing
   lambda (`func x => x + bias`) or partial application (`add 2`) may be called
   locally or passed *down* into a higher-order function (`xs.map (add 2)`). The
   compiler templates/specializes the callee directly—zero heap allocation, zero
   `call_indirect`, captures borrow lexically with no lifetimes, and effects flow
   automatically to the caller. Downward closures **cannot** be stored in data
   or returned from a function.
3. **Storable capture-free function pointers (`A -> B`) (2A)**: any top-level
   `func` or capture-free lambda may be stored in records, arrays, or returned
   as `A -> B`. Represented as a single 4-byte Wasm table index with a closed
   effect set (`! {Log}`). Zero ownership/lifetime interaction.
4. **Storable frozen closures (`*(A -> B)`) (2B)**: created explicitly via
   `@freeze (add 2)` or `@freeze (func x => ...)`. Represented as a uniform 2-word
   fat pointer `(fn_idx, *env)` with a closed effect set. Captures **must** be
   inline values or `*T`—never borrowed locals or unshared linear values—so no
   lifetime checker is ever required.

To eliminate `call_indirect` beyond purely local downward calls, the direct
backend also runs whole-program **lambda-set specialization (LSS)**
([LAMBDA_SETS.md](../compiler/LAMBDA_SETS.md)): function values flowing through
module constants, unboxed records/tuples, arrays, `if`/`case` joins, `@freeze`
closures, and polymorphic higher-order functions specialize to direct calls or
inlines when their (type-filtered) lambda set is a singleton, and to a
defunctionalized branch chain for small sets (`2..=8`), falling back to
`call_indirect` only when a set is open, larger than 8, captures `> 4`
bindings, or escapes across an unmodeled boundary.

### 6.5 Structural Records & Tuples

- Structural records `{ x: U32, y: F32 }` are **closed** (no row polymorphism
  or `@record.merge`). Field order does not affect type equality or layout.
- Tuples `(a, b)` have two or more elements and are read via pattern matching.
- A nested field assignment such as `r.entry.flag := expr` requires each
  intermediate field on the input. If `expr` reads `self`, that binding has
  the original type of `r.entry.flag`. The replacement determines the new
  field type in a structural record. A nominal field must still satisfy its
  constructor's type.

---

## 7. Patterns

```
Pattern      = "$" CtorPath PatternAtom? | PatternAtom
PatternAtom  = "_" | LowerName | Integer | "true" | "false" | "()"
             | "^" ValueName
             | "$" CtorPath
             | "(" Pattern ")"
             | "(" Pattern "," Pattern,+ ")"
             | "[" ArrayPatElem,* "]"
             | "{" FieldPattern,* "}"
ArrayPatElem = "..." LowerName? | Pattern
FieldPattern = LowerName (":" Pattern)?
CtorPath     = (LowerName ".")? UpperName
ValueName    = (Name ".")* LowerName
```

- `LowerName` binds a new local; `^name` compares against an existing integer or
  `Bool` binding.
- Record patterns may omit fields and list them in any order.
- Collection patterns `[...]` destructure any known collection type (`#[T]`,
  `#[n; T]`, `&[T]`, `*#[T]`, `%[T]`, `*%[T]`, `~[T]`, `*~[T]`) with at most
  one `...` rest element (prefix, optional `...` / `...rest`, suffix):
  - On `#[T]` / `#[n; T]` / `&[T]` / `*#[T]`, named `...rest` binds a zero-copy
    borrowed view (`&[T]`, `O(1)`).
  - On `~[T]` / `*~[T]`, named `...rest` binds a fresh CoW sequence (`~[T]`,
    `O(log_16 m)`).
  - On `%[T]` / `*%[T]`, only anonymous `...` / `..._` is allowed; named
    `...rest` is a static error (no hidden `O(n)` copy).
  - On literal fixed-length `#[N; T]`, exact lengths `!= N` or
    `prefix + suffix > N` are static errors, and exact-length / bounded-rest
    matches with irrefutable element patterns are irrefutable.
- Duplicate binder names in one pattern are errors.

---

## 8. Expressions

```
Expression  = Lambda | IfExpr | CaseExpr | ForkExpr | RegionExpr | DoExpr
            | ProduceExpr | ComptimeBuilder | RunExpr | Operators
RunExpr     = "#run" Expression
DoExpr      = "do" Application? ":" Suite
ProduceExpr = "produce" LoopLabel? Application? ":" Suite
```

`Operators` combines applications (Section 8.2) with the prefix and infix
operators of Section 8.1. `Operator` denotes a symbolic operator token.
Section 9.7 specifies where an expression may perform effects. Producer
destinations and the eager `produce scoped` form are defined in Section 8.2.

### 8.1 Fixed Operator Table (Weakest to Strongest)

Operator spelling determines precedence and associativity. Exact tokens
take priority over families, then the longest matching prefix wins. A
family includes the prefix itself when it is an operator.

| Level | Operators | Grouping |
| ---: | --- | --- |
| 0 | `$` (application) | right |
| 5 | `\|>` family | left |
| 5 | `<\|` family | right |
| 10 | other operators starting with `$` | right |
| 20 | `or` | right (short-circuit `Bool`) |
| 25 | `and` | right (short-circuit `Bool`) |
| 27 | `not` | prefix (`Bool`) |
| 30 | `==` `!=` `<` `<=` `>` `>=` | non-associative |
| 30 | `=` `!` `<` `>` families | left |
| 40 | `\|` family | left |
| 45 | `^` family | left |
| 50 | `&` family | left |
| 55 | `<<` `>>` `>>>` | left |
| 55 | `<<<` | right |
| 60 | `+` `-` `~` `?` families | left |
| 70 | `*` `/` `%` families | left |
| 75 | `**` family | right |
| 80 | binary functions in backticks | left |

At equal precedence, operators with different associativity require
parentheses. A non-associative operator cannot chain with any operator
at its level without parentheses. For example, `twice <| 3 |> inc` requires
grouping. With doubling and increment, `twice $ 3 |> inc` yields 8 and
`(twice $ 3) |> inc` yields 7. The form `f $ x` applies `f` to `x`.

Above these levels, unary operators such as `-` bind less tightly than
ordinary application (`f a b`, left-associative). Attached members and
indices bind to their operand before application (Section 8.4). Borrow
and link prefixes `&` and `^` take a single postfix operand.

Custom operators are ordinary parenthesized functions
(`func (++) a -> b => ...`). There are no custom fixity declarations.
Parenthesized sections partially apply either side of a binary operator or
backtick infix call (`(== ',')`, `(+ 1)`, `(10 -)`, ``(`F32.min` 10.0)``).
Unary forms `(-x)`, `(~x)`, attached `(&x)` and attached `(^xs[i])` remain
prefix expressions.

Standard binary operators (`+`, `-`, `*`, `/`, `%`, `==`, `!=`, `<`, `<=`,
`>`, `>=`) dispatch statically in the following order.

1. Left-operand associated member (`Vec2.mul`),
2. Right-operand explicit reverse-operator member (`radd`/`rsub`/`rmul`/`rdiv`/`rrem`, e.g. `Vec2.rmul` for `2.0 * v`),
3. Unique matching trait in scope (`std/ops` `Add`/`Sub`/`Mul`/`Div`/`Rem` with
   `{ output }`, or `Eq` for `==`), including lifted read-only operands
   (`(*Mat2) * (*Vec2)`).

### 8.1.1 Flow Narrowing & Type Guards

Inside `if` / `else`, `and` / `or` / `not`, and `let ... else:` branches, the
checker narrows integer domains, string domains, and sum-type constructors along
local bindings and record field paths (`p.x`, `state.mode`). Boolean functions
whose bodies establish a refinement or variant fact act as cross-function and
composed type guards in caller branches.

An integer comparison can use a local `U32` literal limit and can be
saved in a Boolean binding. Refinements refer to the binding versions
used by the comparison. When two branches continue, the checker can
combine domains for the same binding and field path by taking their
union. Inside `for k in 0..256`, the loop variable retains its `U32`
arithmetic type and also satisfies the domain `0..256`. This fact is
local to the body, even when the range is empty. The endpoints can
also be named locals with known constant values.

The checker can follow chains of `==`, `<`, `<=`, `>` and `>=` between local
values of the same signed or unsigned integer type. For example, `i < limit`
and `limit <= 256` imply `i < 256` in either guard order. Replacing
the first comparison with `i <= limit` admits 256. The search is
bounded and can conservatively leave a long chain unproved.

Integer arithmetic and comparison proofs use the resolved primitive.
For example, the standard binary `-` dispatches to `sub`, which for
`U32` is an alias of `@u32.sub`. A user function with the same operator
or member name acquires no subtraction rule from that name.

### 8.2 Application & Primary Expressions

```
Application = Postfix Argument*
Argument    = Postfix | "." Name | "&" Postfix | OwnedArg
OwnedArg    = "own" Postfix
Postfix     = Primary ("." Name | ".(" LowerName ")" | "[" Expression "]" | Parens)*
Parens      = "()" | "(" Expression ")" | "(" Expression "," Expression,+ ")"
Primary     = Integer | Float | String | "true" | "false" | Parens | "." Name
            | LowerName | UpperName | "self" | "_"
            | "$" CtorPath
            | "(" OwnedArg ")"
            | "{" Field,* "}"
            | "#[" CollectionItem,* "]"
            | "#[" Expression "|" Qualifier,+ "]"
            | "%[" CollectionItem,* "]"
            | "%[" Expression "|" Qualifier,+ "]"
            | "~[" CollectionItem,* "]"
            | "~[" Expression "|" Qualifier,+ "]"
            | StreamExpr
            | SparkExpr
            | "#fields" TypeAtom | "#variants" TypeAtom
SparkExpr   = "spark" "#[" CollectionExpr "|" Pattern "<-" (Range | Expression) "]"
StreamExpr  = (LowerName "." "stream")? "[" Expression "|" Generator ("," Qualifier)* "]"
Field       = LowerName (":" Expression)?
CollectionItem = "..."? Expression
Qualifier   = Generator | "let" Pattern "=" Expression
            | Expression
Generator   = Pattern "<-" (Range | Expression)
Range       = Expression ".." Expression
```

- Arguments evaluate eagerly left-to-right. A postfix argument in parentheses
  touches its callee. Grouping and tuple contents determine the argument as
  in Section 5.1. The `"." Name` alternative of `Argument` denotes a chain
  continuation only at a physical line break. Elsewhere a separate selector
  is a primary. Apply Sections 3.6 and 8.4 before grouping the application.
- `#[1, 2, 3]` builds `#[T]` (or `#[n; T]` when a fixed-length type is expected);
  `%[1, 2, 3]` builds packed sequential `%[T]` (`Packed T`); `~[1, 2, 3]` builds
  sequence `~[T]` (`Seq T`). Empty `#[]`, `%[]`, and `~[]` require an expected
  type.
- A simple unannotated `let` binding of an array literal retains its
  length for a use that expects a fixed array. The checker unifies the
  actual count and element type with the expected type. It follows
  unannotated aliases and `if` expressions whose arms agree on the count.
  Writes to an element or its fields preserve the outer array's count.
  Other uses retain the dynamic array type. Explicit dynamic annotations,
  whole-array rebindings and loop carries do not inherit this evidence.
- A collection literal may mix elements with any number of spreads, as in
  `#[tag, ...header, ...payload, checksum]`. An element contributes one value.
  A spread contributes the visible elements of an array, borrowed view,
  packed array or sequence in traversal order. The outer delimiter chooses
  the result layout. All contributions must agree on the element type.
- Evaluate the operands once each, left to right. The result is a fresh
  collection. A spread does not consume its source. Repeated segments can
  be updated independently, including their owned rows. Borrowed elements
  remain subject to the usual lifetime rules.
- Comprehensions (`#[... | ...]`, `%[... | ...]`, `~[... | ...]`) accept
  ranges (`0..n`) and other iterables. A comprehension has one result
  expression and cannot mix in spread items. Rest patterns are unchanged.
- A standalone `[a]` in a type position denotes a push stream of items
  of type `a`. Brackets after a type constructor still delimit arguments,
  as in `Result [a, b]`. The stream carries a fresh accumulator type and
  an effect row shared by the consumer step and the traversal. Its
  representation is `(own s -> (a -> Step s ! { | e })) -> (own s -> Step s ! { | e })`.
  All uses of the same stream binding must agree on `s`, including
  uses in mutually exclusive branches. A loop's accumulator includes
  the values it carries between items.
  A named stream is consumed by a read, including transfer to another
  binding. The new name receives the remaining traversal and keeps any
  input loans live until its last use. The ordinary control-flow rules
  for spent values apply.
- A local function that captures a stream takes its traversal. Reading
  such a function consumes its name, including when partially applying
  it or capturing it in another function. An ordinary callback parameter
  does not specify how often the callback runs. Passing the function
  there, returning it as a reusable function or storing it in a reusable
  container reports `stream_escape`. A tuple literal unpacked immediately
  into separate names transfers each traversal directly. Creating a
  fresh stream inside a function imposes no restriction on its calls.
- A named parameter `(xs: [a])` binds a lazy traversal of the supplied
  iterable. The argument is evaluated once. Its driver opens only when
  traversal starts, even if a function accepts several stream parameters.
  The driver receives the consumer step and owned seed and returns the
  resulting `Step`, preserving effects and early stops. Traversing a borrowed
  array or view leaves its owner available after the last use. The
  annotation supplies the traversal requirement in a function with
  an explicit `where` clause. The checker still verifies the actual
  driver's item type and effects at the call. If a method returns a
  producer, its consumer supplies the accumulator type. For example,
  `iter.sum source.open` can use an array or a producer returned by
  `open` without an intermediate binding.
- The consumer may put borrowed items into its accumulator. When both
  have writable storage, a hand-written driver must keep the accumulator
  type abstract. Fixing it to a writable type in the driver or exposing
  it to another callback that takes ownership reports `stream_state`.
  The generated driver of `produce` and stream comprehensions forwards
  the accumulator without exposing it to the producer body.
- The initial values carried by a producer loop constrain the step's
  state before its body is checked. In collection comprehensions,
  `#[...]`, `%[...]` and `~[...]` choose the storage type even when the
  source is generic. The yielded values constrain its element type.
- A custom producer can expose a `stream_from` method or field of type
  `U32 -> [a]` on its receiver. `iter.seekable start` wraps a function of
  that type. `iter.skip n source` requests a suffix starting at zero-based
  item offset `n`. The producer must supply the same items as dropping
  that prefix, including an empty suffix at or past the end of a finite
  source. Opening a suffix and omitting the prefix must be safe even if
  the factory is called at a later offset or an empty traversal never
  opens it. The wrapper drives an ordinary loop from offset zero.
  With no explicit `stream_from`, a collection, cursor or push driver
  traverses the skipped prefix in order. It runs the effects of those
  steps and stops as soon as the downstream consumer stops.
- `iter.map`, `iter.filter` and `iter.take` accept a seekable input directly.
  The result of each adapter, including `iter.skip`, is a push stream. A traversal
  may combine successive offsets through one-to-one maps proven pure and
  nontrapping. A skip inside a take shortens the remaining limit by the
  number skipped, down to zero. Offsets never wrap. Any excess beyond
  the largest representable offset must still be skipped. An ordinary
  traversal preserves effects, traps and consumer stops, including any
  unspent skip count when a producer ends before the next one begins.
  This optimization can cross helper calls when the compiler proves
  that one traversal forwards exactly one item per input until a stop,
  subject to any known take or skip limits. Calls made to construct
  the stream still run in order. A stream type alone provides no
  guarantee about the cost of skipping.
- A skip after a filter counts retained items. A traversal may jump
  over the prefix if it can prove the matching positions and preserve
  effects, traps and cancellation. For example, a constant nonzero
  modulus and a fixed remainder can identify regularly spaced matches
  on a consecutive `U32` range. Purity alone does not establish how many
  values match. Any unspent count applies to later items in the stream.
- `iter.indexed_filter`, `iter.bitmap_filter` and `iter.adaptive_filter`
  take a predicate `pred` followed by an array or view. They
  eagerly visit the input in order, calling `pred` once per element.
  All three indexes borrow the source and preserve match order.
  `FilterIndex` stores positions. `BitmapIndex` stores a bit per row
  and cumulative match counts. `AdaptiveIndex` chooses the smallest
  payload, breaking ties in the order `$Positions`, `$Bitmap`, `$Blocks`.
  For `n` rows and `m` matches, the first two sizes in bytes are
  `4 * m` and `8 * ceil(n / 64) + 4 * ceil(n / 512)`.
  `BlockIndex` partitions the input from its start into blocks of 512
  rows, with a possibly shorter final block. Each block costs eight
  bytes for its cumulative match count and payload offset. A block
  with all rows or no rows selected has no further cost. Otherwise,
  for `w` rows and `k` matches in the block, add the smaller of
  `2 * k` bytes for local positions and `8 * ceil(w / 64)` bytes for
  bitmap words, choosing local positions on ties.
  For each index, `length` counts matches
  and `index_bytes` counts the bytes occupied by the index entries,
  excluding the source, headers and unused capacity.
  Each traversal starts independently, with
  `stream_from` taking a zero-based match offset. Traversing the index
  never reruns `pred`. The usual borrow rules apply until its last use.
- A stream comprehension can be written directly with bare brackets
  `[x * x | x <- 0..n, x % 2 == 0]` or qualified through a `std/iter` module
  alias (`iter.stream [x * x | x <- 0..n]`). It returns a lazy push `Stream`
  using `Step` (`continue_with` / `stop_with`) that evaluates its generators,
  guards, and result during traversal without building an intermediate
  collection. If a consumer stops early, the source returns immediately without
  evaluating any further qualifiers.
- `produce:` evaluates to a lazy push source with the same callback and
  owned initial accumulator as a stream comprehension. Its body runs only
  during traversal. This form requires no builder or module import.
  `produce builder:` applies the builder expression to that source once.
  The builder controls when to run the source and determines the result type.
  Any function accepting that source can serve as the builder. Both forms
  accept an optional lexical destination, as in `produce[label]:` and
  `produce[label] builder:`. The opening bracket must touch `produce`.
  A label introduces no value binding. A `do adapter:` block retains its
  ordinary `use` semantics.
- In the producer's statement suite, including loops, conditional branches
  and inline or indented arms of a statement `case`,
  `yield item` and `yield[label] item` evaluate one item and invoke the step
  once. The returned `Step` replaces the current state. If `more` is false,
  the producer returns that state immediately. Falling through or executing
  `return ()` finishes with the current state. Loop exits keep their usual
  targets. The source starts with `continue_with init`.
- In a `let` statement, `produce scoped descriptor:` or the labeled form
  `produce[label] scoped descriptor:` runs an eager
  builder. With no descriptor, `produce scoped:` uses a builder named
  `scoped`. Evaluate the descriptor once to obtain a seed, a consumer
  `own state -> item -> Step state` and a finalizer `own state -> result`.
  The block starts with `continue_with seed`. Fallthrough, `return ()` or
  a stop by its consumer passes the latest state to the finalizer exactly
  once. A jump or cancellation that exits an enclosing destination skips
  the rest of each crossed block, including its finalizer. A scoped builder
  does not supply a target for bare `break` or `continue`. Use a loop label
  to address a surrounding loop.
- A scoped builder retains the surrounding producer destinations. `yield`
  selects the nearest one and `yield[label]` selects the innermost matching
  label. Both `produce:` and `produce builder:` start a fresh scope because
  the source may run later. Neither a nested function nor an expression
  suite has implicit access to a caller's emitter.
- A helper is an ordinary function returning a push source. At the head of
  a producer statement, `helper yield args` or `helper yield[label] args`
  applies the helper to its arguments and runs its result with the consumer
  and the current accumulator. A normal return transfers the successor
  back to the caller. A stop transfers the same successor directly to the
  chosen destination, skipping the rest of the call chain. The emitter
  argument is lexical syntax and creates no storable value. A helper can
  forward its own emitter but cannot look up a label in its caller.
- `@spark #[body | pat <- source]` and `@spark %[body | pat <- source]` are
  synchronous, pure (`! {}`), ordered data-parallel maps producing dense `#[T]`
  or packed SoA `%[T]`. Generators may be a single unguarded irrefutable
  collection (`#[T]`, `*[T]`, `%[T]`, `*%[T]`, `&[T]`) or 1D/2D/3D `U32` ranges
  (`y <- y0..y1, x <- x0..x1` or `oy <- 0..h, ox <- 0..w, ch <- 0..3`), whose
  results flatten in row-major order. Their bodies cannot update any storage
  reachable from outer captures, the generator source, or module globals.
  Eligible scalar, packed SoA record, and affine `U8` kernels vectorize to Wasm
  SIMD (`v128`).
- `@par_spark #[body | ...]` / `@par_spark %[body | ...]` and
  `@par_reduce init combine #[body | pat <- source]` are deterministic shared-memory
  parallel comprehensions. Multi-dimensional `@par_spark` ranges partition the
  outermost dimension across chunks and run inner dimensions sequentially with
  zero index divisions (unrolling small constant innermost bounds `0..C`,
  `C <= 4`). They require pure (`! {}`) bodies (and pure
  `init_ty -> init_ty -> init_ty ! {}` combiners for `@par_reduce`), and reject
  capturing any non-frozen owned container (`parallel_mutable_capture`): only frozen handles
  (`*T`), borrowed views (`&[T]`), and scalars may be captured. Native AOT hosts
  execute fixed deterministic chunks in parallel (`squid:par.dispatch` /
  `squid:par_run`) and combine `@par_reduce` partial results in fixed chunk order
  for bit-exact reproducibility independent of thread count.
  A body may create arrays, records and closures. Each worker then has slots and
  memory of its own, at most `--heap-mb` of it in arrays, and what it created goes
  when the comprehension ends. Results that hold arrays are copied into the
  program's memory, one worker after the other, so a small result costs less than
  a large one. A frozen array from before the comprehension stays shared. The
  workers run one after another if a result holds a function, a view, a packed
  array or a sequence, or if the program uses `@trace`, `fork`, `#kernel`,
  `#process`, `--single-shot` or `--memory64`. A `@par_spark` inside a worker
  always runs in place.
- Declaration attributes `@[inline]`, `@[cold]`, and `@[noinline]` guide
  direct-backend inlining and emit the `squid:cold` custom section so cold /
  noinline functions stay out-of-line in both `squidc` and Binaryen `wasm-opt`
  as well as AOT cold-path placement.
- `_` in expression position is a typed hole (compile error reporting expected
  type and locals in scope).

### 8.3 Lambdas

```
Lambda      = "func" LambdaParam ("->" LambdaParam)*
              Result? "=>" Body
LambdaParam = LowerName | "_" | "(" ")" | "(" Pattern "," Pattern,+ ")"
            | "$" CtorPath PatternAtom? | "[" ArrayPatElem,* "]"
            | "{" FieldPattern,* "}" | "(" "own"? Pattern (":" InputType)? ")"
InputType   = Type | "own" TypeApply | "own" "_"
```

Each parameter binds one argument. Tuple parameters such as `func (x, y) => x + y`
and constructor parameters such as `func $Id value => value` destructure that
argument before evaluating the body. Use an outer pair of parentheses for an
annotation, as in `func ((x, y): (U32, U32)) => x + y`.
Parameter patterns must match every value of the parameter type, just like
patterns in a `let` binding without `else`.

Lambdas follow the 2A/2B rules (Section 6.4).

### 8.4 Members and Chaining

Resolve `value.name` in the following order.

1. A field of `value` (for multi-constructor data, every constructor must have
   the field).
2. A function in `value`'s type namespace taking `value` as its first parameter.
3. A member of a trait implemented for `value`'s type (in generic code, checked
   only against the function's `where` clause).

A resolved method call supplies the receiver as its first argument. It
has the same ownership requirements as the qualified call (Section 9.3).

An attached `.name` selects from the immediately preceding operand. A
separate `.name` in argument position is a function that selects from its
eventual input. At the start of a continuation line, `.name` selects from
the completed application immediately preceding the break, before any
surrounding infix operation. The result can take further arguments.

```squid
func inc (x: U32): U32 => x + 1
func apply (f: U32 -> U32) -> (x: U32): U32 => f x
io attached (): U32 => inc 7u32.count_ones
io broken (): U32 =>
  return inc 7u32
    .count_ones
io explicit (): U32 => (inc 7u32).count_ones
io selector (): U32 => apply .count_ones 7
```

The four results are 4, 1, 1 and 3. The first call increments the count
of set bits in 7. The next two count the set bits in 8. The last passes
the selector to `apply`. A continuation after `1u32 + 7u32` applies to
`7u32` alone. Group `(1u32 + 7u32)` to select from the sum.

A formatter must preserve the receiver when wrapping a chain. Use
`inc (7u32.count_ones)` to group the argument or `(.count_ones)` to keep
a selector argument on a separate line.

```squid
let reach = robots
  .filter (func r => r.charge > 0.2)
  .map (func r => r.home.length)
```

### 8.5 Conditionals, `case`, `fork`, and `region`

```
IfExpr     = "if" Expression "then" Expression "else" Expression
CaseExpr   = "case" Subject,+ "of" NEWLINE INDENT Arm+ DEDENT
Subject    = "use"? Expression
Arm        = PatternRow ("|" PatternRow)* ("if" Expression)? "=>"
             (Expression | YieldStmt | Suite | Rebind)
ForkExpr   = "fork" LowerName,+ ":" Suite
RegionExpr = "region" ":" Suite
```

- `case` must be exhaustive. Guards do not contribute to coverage. Value `case`
  arms must agree on their result type. A path that exits an enclosing
  result scope supplies no local value. A statement `case` arm can also
  contain a suite or a single rebinding after `=>`, such as
  `0 => state.hits := self + 1`. Inline and indented updates carry the same
  bindings to subsequent statements. In a producer, a statement `case`
  can yield or forward inline or from a suite (Section 8.2).
- In a single-input `case` arm, `if let`, `else let`, or `let ... else:`, a
  template pattern such as `$"*{operand}"` or `$"{left}->{right}"` matches the
  whole value across `String`, `StringView`, `Text` (`#[U32]`), `&[U32]`,
  `&[U8]`, and `#[U8]`. Each capture binds a slice of the matching type (zero-copy
  views for `StringView`, `&[U32]`, and `&[U8]`). Literal separators between
  captures match at their first occurrence. Captures may be empty. Write
  `{{` or `}}` to match a literal brace. In `case`, each capturing template
  occupies its own arm and goes before an ordinary fallback arm.
- `fork x:` creates an inner lexical shadow of one or more linear locals at
  `O(edits)` cost (Section 9.4).
- `region:` (contextual keyword; `region` remains a valid identifier/field name
  outside `region:`) opens a deterministic scratch arena scope. All local scratch
  allocations rewind in `O(1)` when `region:` exits; returning an owned plain
  array promotes/detaches it while still reclaiming all scratch. Returning
  borrowed views (`&[T]`), references (`&T`), links (`^T`), closures, records
  containing borrows, or frozen handles (`*T`) out of `region:` is rejected
  statically (`result_not_owned`).

---

## 9. Statements, Shadowing, Ownership & Effects

```
Statement     = LetStmt | UseStmt | LazyUseStmt | Rebind | IfStmt | CaseExpr
              | ForStmt | WhileStmt | HandlerStmt | HandlerBinding | AbortStmt
              | ComptimeFor | ComptimeIf | ReturnStmt | YieldStmt
              | "break" LoopLabel? | "continue" LoopLabel? | Expression
ReturnStmt    = "return" ReturnTarget? "use"? Expression
              | "return" "$" Expression
ReturnTarget  = "[" (ValuePath | "do") "]"
LoopLabel     = "[" LowerName "]"
YieldStmt     = "yield" LoopLabel? Expression
              | LowerName ("." LowerName)* "yield" LoopLabel? Argument*
InlineOrSuite = Statement | Suite
```

Labels and targets must touch their keyword. The producer forms of
`yield`, including forwarding, are scoped as in Section 8.2.

### 9.1 `let` (Always New Names)

```
LetStmt = "let" Pattern (":" Type)? "=" (Expression | ScopedProducer)
          ("else" ":" InlineOrSuite)?
        | "let" Pattern (":" Type)? "=" "use" Expression "else" ":" InlineOrSuite
ScopedProducer = "produce" LoopLabel? "scoped" Application ":" Suite
```

- Every binder in a local pattern must be distinct. In the same function,
  a new binding must not reuse a visible parameter or local, including
  in `if let`, `while let` and tuple rebindings. A nested function starts
  its own parameter scope. Use `:=` to replace an existing binding.
  A closure formed before a rebind keeps the value it captured, subject
  to the borrowing rules in Section 9.3.
- With `else:`, a failed pattern runs the suite, which must exit (`return`,
  `break`, `continue`, or trap).
- **Value restriction:** Only a `let` bound to a syntactic `func` generalizes.
- Without `use`, the initializer must be pure after local handling (§9.7).
  `use` before it requires an `else:`. Bindings in scope when the
  initializer starts are read-only throughout its evaluation.
  Rebinding one, writing a field or element, traversing it in place, or
  mutating it through a storage primitive is a `let_capture` error. This
  includes handler state and discarded results. The rule is lexical, even
  on the last use of a binding or a path that exits the function.
- Each nested `let` starts its own boundary. A loop, field builder, `case`
  arm, `region:`, or nested `use` cannot remove an enclosing boundary.
  The pattern and failure suite are outside their own initializer. A
  function body runs when called and has its own scope and capture rules.
- Locals introduced inside the initializer may evolve there. Ownership
  transfer to an `own` parameter, explicit copies and isolated `fork`
  bindings retain their normal rules (§§9.3–9.4). There is no implicit
  copy. A second name does not make aliased storage unique.
- Source order determines which binding each name denotes. Independent
  pure initializers have no additional sequencing requirement. The compiler
  may place them wherever it preserves dependencies, ownership, control
  flow, termination, traps and observable effects. This grants no forward
  references. Strict `use` statements execute in source order (§9.7).

### 9.2 Shadowing: `:=` and `self`

```
Rebind     = Place ":=" Expression
           | "(" RebindSlot ("," RebindSlot)+ ","? ")" ":=" Expression
RebindSlot = FieldPath | "_" | "let" Pattern
FieldPath  = LowerName ("." LowerName)*
Place      = LowerName ("." LowerName | ".(" LowerName ")" | "[" Expression "]")*
```

- `name := expr` consumes the old version of `name` (visible as `self` on the
  RHS) and shadows `name` with the new value for the rest of its scope.
- Tuple rebinding evaluates the right side once in the old environment.
  It installs all successors and new bindings simultaneously. A field path
  updates a named local or one of its fields. `_` discards the element and
  `let Pattern` introduces fresh, irrefutable bindings for the remaining
  suite. Only one existing target supplies `self`, bound to its old value.
  With zero or multiple existing targets there is no `self`.
- Targets must be disjoint. A target cannot be the parent of another
  target. Indexed or computed paths are excluded from tuples. Duplicate
  bindings report `duplicate_pattern_binding`, refutable patterns report
  `non_exhaustive_match` and unknown targets report `unknown_rebinding`.
- For example, `(p.a, p.b) := (p.b, p.a)` exchanges two owners.
  In `(q, let popped) := self.pop_front` the old queue supplies `self`.
  Even if a subsequent `let $Just value = popped else: break` exits the
  loop, `q` already holds its successor. The same rule applies to
  `(visited, let added) := self.insert_new k` and
  `(let plan, world) := step self dt`.
- `name.path := expr` builds the successor along `path` with `self` naming the
  old leaf value. The root and all index expressions evaluate once, left to
  right.
- **Type-changing shadowing:** `name := expr` (on a whole local, outside a loop
  carry or branch join) may change `name`'s type (e.g., `xs := @freeze self`),
  reusing the underlying allocation in place.
- **In-place reuse & FBIP:** Updating an array path (`rows[i] := ...`) or
  reconstructing a matching data variant on a linear local reuses storage in
  place with zero allocation. If the compiler cannot prove linearity at an array
  update, it rejects the statement with an error suggesting `@copy` or `own`.
- Rebinding an outer local inside `if`, `else if cond:`, `if let`, statement `case`,
  `handler`, `for`, or `while` carries out to the statements that follow (types
  must match at joins and loop backedges).

### 9.3 Ownership, Borrowing, `own`, `@freeze`, and `@copy`

A write produces a successor value. Storage may be reused only when no
other live name can observe the write. Ownership is checked separately
for a container and the storage reachable through its elements.

1. **Inline values** (scalars, tuples, flat records/enums containing no heap
   arrays) copy implicitly in `O(1)`.
2. **Linear ownership inside a function:**
   - An array literal, eager comprehension or array copy supplies an owner
     of its outer storage. `@copy` also gives it the nested storage. A binding
     retains ownership across `:=` when the successor is also owned. A read
     alias or a view remains borrowed.
   - Replacing `rows[i]` with a fresh row requires exclusive access to that
     slot. The old row may be shared. Its other readers keep their original
     value. Writing `rows[i][j]` requires a writable path through the row to
     that cell. Both operations preserve borrows along untouched paths.
   - Record fields are **independently linear along disjoint paths**: borrowing
     `world.terrain` does not prevent shadowing `world.robots.pos[i] := ...` in
     the same expression or statement.
   - Binding a read alias or iterating with `for` temporarily borrows the owner;
     linearity returns automatically after the borrow's last read.
   - Moving a local at its last read transfers linearity (`let r = $Box xs`).
     Binding a direct field of such a local (`let xs = r.items`) can transfer
     that field. A projection of a fresh record such as `(split data).left`
     also preserves the selected field's ownership.
     A direct binding or return of one element at the last read of a
     deeply owned local array or sequence can transfer that element.
     A fresh, deeply owned temporary also permits this transfer.
     Indexing and the corresponding `.at` accessor follow the same rule.
     Binding a field below such an element (`let tree = code.files[0].tree`)
     at the last read of the local spends the local as a whole.
     A live alias of the collection or a borrowed element blocks transfer.
     The bodies of `if` and `case` arms are mutually exclusive. A guard may
     run even when its arm is skipped. A move in that guard spends the owner
     for later arms whose patterns can also match. An early `if done: return xs`
     in a `do` block and a later `return xs.push item` can each transfer `xs`.
     A read after the choice keeps the old binding live on every path reaching
     that read. Distinct owners can trade places on a loop backedge if each
     incoming path keeps them distinct.
   - In a returned tuple or record, a local owner can move alongside later
     observations of its value. For example, `return (work, work.costs.length)`
     returns one owner and a number. Other owners may appear between the
     move and the read, as in `return (xs, ys, xs.length + ys.length)`.
     Each element of an intervening literal must be independent of the moved
     storage. The observation can use fields, indexed reads, scalar operations
     and pure read-only functions with flat results.
     An explicit deep copy such as `return (work, @copy work)` also gives
     independent results. A view, another move or a consuming call on the
     same owner cannot take the place of an observation.
   - When `case` or `if let` matches a single deeply owned value, a
     constructor pattern such as `$Ok bytes` can transfer the payload to
     its direct binding. The input must be fresh or a local that can move
     at its last read. Each arm must have a single pattern row. A guard may
     inspect names, constants, fields and lengths, combine them with primitive
     scalar and logical operations, or use a verified pure, read-only scalar
     accessor. A consuming guard prevents transfer, as do shared or borrowed
     inputs.
   - With direct reads of a deeply owned array, each write to a
     storage-free leaf must prove that its outer index is outside every
     live read. Read ranges may overlap each other. Each read stays live
     across writes until its own last use. If a reader escapes, ending
     the other reads cannot restore exclusive ownership.
     This rule follows direct record fields up to the first array
     index. For example, a write to `state.left.xs[i]` must exclude
     every live read of `state.left.xs`. A live alias of `state`,
     `state.left` or the whole array blocks the write. Independently
     owned siblings, including `state.right.xs`, stay separate. Updating
     `state.left.serial` preserves the outstanding reads. Replacing
     `state.left` disconnects those reads from the new value. The
     replacement must establish ownership from its own source.
     The proof does not compare indices across different levels of
     nested arrays or rely on a user-defined accessor.
     Different constant indices qualify. Index expressions can repeat
     primitive U32 addition and subtraction on the same binding versions
     and constants. For a single element, different constant offsets
     from the same base modulo 2³² prove distinct indices, even across
     wraparound. A nonzero `k` also separates `start + k` from `start`.
     Primitive U32 comparisons on these expressions establish
     distinct indices when `!=`, `<` or `>` is true, or when `==`, `<=`
     or `>=` is false. For a slice `&xs[lo..hi]`, a write at `i` qualifies
     if constants or primitive U32 comparisons on the same bindings prove
     `i < lo` or `i >= hi`. The exclusive end itself qualifies. For a
     suffix `&xs[lo..]`, the write must be strictly before `lo`.
     Ordering by offset requires proof that neither endpoint wraps.
     For example, `i > 0` proves that `i - 1` precedes `i`. A guard on
     the computed index itself can establish order directly. These
     proofs do not apply to user-defined operators or handler cells.
     A true `and` or false `or` establishes both operands. For a true `or`
     or false `and`, each alternative must independently exclude overlap.
     Primitive `not` reverses the outcome. These facts apply in the
     corresponding arm. If one arm ends directly in `return`, `break`,
     `continue` or a panic, the surviving outcome also applies to the
     following statements in the same scope. Bounds checks apply
     independently. Resizing or transferring the whole array still
     requires the borrow to have ended.
   - After a direct field update (`box.serial := n`) with a numeric or Boolean
     replacement, reading that field on the resulting version of `box` does
     not extend the lifetime of its sibling storage. This also applies when
     the enclosing record type is open. An explicit `own` transfer still
     spends the name.
   - Iterating over an array field of plain values, directly or via a named
     borrow such as `let pending = &frame.events[..]`, keeps that field
     borrowed through the loop. Conditional writes to siblings preserve the
     borrow. When all paths keep the field intact and no alias escapes, the
     outgoing record regains ownership after the last read.
   - A local tuple, record or constructor containing only views and plain
     values keeps the fields it borrows read-only until its last use. For
     example, `let r = { rows: &box.rows[..], n }` permits a write to
     `box.labels` while `r` is live. A named view used for the last time
     in such a literal in the same suite transfers its borrow to the new
     name. A surviving alias still prevents a write to the source.
   - A view selected by `if` or `case` borrows every possible source.
     Other fields stay writable. For example, after
     `let codes = if back then &p.history[..] else &p.draft[..]` and
     `let line = codes`, both sources stay read-only until the last use of
     either name.
   - Destructuring a cursor result keeps the input borrowed for any
     surviving reader. Discarding the rest cursor and retaining only a
     scalar does not prolong the borrow. A retained array element can
     keep the input borrowed after the last use of the cursor.
   - Capturing a reader in a closure keeps the input borrowed through
     both the closure and any later use of the reader itself. Each
     captured reader has its own last use in the enclosing function.
   - An immediate projection of an independently owned field from a call,
     such as `let text = (page xs).line.text`, discards any temporary views
     in the rest of the result. Selecting a view keeps its borrow live.
3. **Across calls**
   - An unmarked parameter of a named function borrows its argument even
     when its type is inferred. The callee cannot update borrowed storage
     in place or return it as owned. The caller retains the owner. Single-use
     streams still transfer their traversal (Section 8.2). A lambda checked
     against a callback signature may take its modes from that signature.
   - An `own` parameter takes a linear argument or a disjoint linear field.
     The caller's name or field is spent until rebound. Write `(xs: own #[a])`
     for a typed input or `(xs: own _)` to infer its type. Both `(own xs: T)`
     and `(own xs)` also mark the parameter as consuming. Two markers for
     the same transfer, as in `(own xs: own T)`, are an error.
   - In an arrow type, `own` marks its immediate input. Thus `(f: own A -> B)`
     and `(f: (own A -> B))` borrow a function that consumes its input.
     `(f: own (A -> B))` takes the function itself. `(f: own (own A -> B))`
     specifies both transfers.
   - A known consuming parameter takes its argument without a call-site
     marker. An explicit `f (own x)` or `f own x` requires a consuming input
     even when the callable's type is still unknown. A conflicting signature
     is an error.
   - Check every argument mode, including the receiver, when the callee
     is resolved. If selection depends on specialization, check the selected
     method at specialization. For the same resolved function and argument
     order, dot and qualified calls must agree on transfers, result ownership,
     evaluation order and observable values. A unique argument at one call
     site cannot make a borrowed parameter consumable.
   - For example, `func edit x => x.replace 0 42u32` must be rejected for
     `#[U32]` because `Array.replace` consumes its receiver. With
     `func edit (x: own _) => x.replace 0 42u32`, use `xs := edit self` to
     transfer the owner or `let ys = edit xs.copy` to retain the original.
   - A generic container operation can take a container with uniquely owned
     outer storage and shared elements when its signature preserves the
     container and the operation needs only outer ownership. Storing a
     borrowed element can leave a container in this state.
   - A generic helper that consumes a container can pass a unique
     element into its result on the caller's last use of that element.
     This requires at most one retained occurrence on each possible path.
     Mutually exclusive branches can each install the element once.
     Two installations on the same path, including repeated iterations,
     can share the element. A separate deep copy counts as a fresh value.
     Where the check cannot establish a single transfer, the caller must
     treat the element as shared. This rule depends on the selected
     implementation, including across module boundaries.
   - A borrowed element may also arrive through a stream. For example,
     collecting a stream of arrays gives the caller its own outer array.
     Its rows may still alias the input or each other. While a row can
     still be read through the result, the source of that row stays
     borrowed. This applies through a generic forwarding function and
     when a row is removed from the result. In `#[row | row <- rows]`
     the borrow can end at the last read of the result whether `rows`
     is an array, a cursor or a stream. Use `rows.copy` for an existing
     array or `#[row.copy | row <- source]` for a stream of rows.
   - Array collection transfers ownership of each row when every `yield`
     gives a fresh row or moves a uniquely owned local on its last read.
     This includes `produce collect:`, a single-use local stream, and a
     same-module function that returns a producer directly. The check
     follows a forwarded emitter to such a producer when the array
     collector stores each item once. A local created outside a loop
     cannot move on each iteration. An unknown producer or a collector
     that can store an item twice keeps the conservative sharing rule.
     This transfer inserts no copies.
   - For a method selected by result type, such as `collect`, its signature determines which parts
     may be shared. Determining the outer type selects the method even if
     the types of its elements are still open.
   - A callback stored in an aggregate must meet the same result
     ownership contract as a standalone function value. A generic
     callback that could return or retain borrowed mutable storage
     cannot be instantiated at that storage type as a value
     (`lent_result_value`). A reusable callback can return state
     received through its own `own` parameter. It cannot repeatedly
     return the same captured state as a fresh result.
   - Non-`io` call results are linear by default. A returned container
     preserves the ownership of its outer storage and the borrows of its
     elements whether or not the call is inlined. When an operation takes a
     container with shared elements, direct destructuring of a pair of the
     container and an element preserves outer ownership of the container.
     The element may still be shared and requires an independent copy
     before an in-place update.
   - A partial application may leave an `own` parameter unsupplied. It
     cannot capture an argument already supplied to an `own` parameter.
   - A borrowed view `&xs[start..end]` uses an exclusive end. The omitted
     start in `&xs[..end]` is zero. The omitted end in `&xs[start..]` is the
     receiver length. `&xs[..]` selects the whole receiver. Each expression
     is evaluated once. Invalid ranges trap. A view of a view is relative
     to its visible range and has the same lifetime restrictions.
   - Passing a contiguous array to a view parameter borrows its full range.
     In `func draw page => print_codes page.line.codes`, if `print_codes`
     expects `&[U32]`, the caller may supply a field holding either an
     array or a view of U32. The borrow has the same lifetime as an
     explicit slice. Text literals and unions of text literals can supply
     a U32 view of their code points.
   - A named unary reader `&[T] -> R` can satisfy a callback parameter
     `#[T] -> R` for numeric, Boolean and unit results. Each invocation
     borrows the entire input and preserves the reader's effects. This
     conversion cannot transfer ownership or return a borrowed view.
4. **Explicit `@copy` and `@freeze`:**
   - `@copy x` copies owned storage recursively. If `rows` contains the
     same mutable array twice, `rows.copy` gives each slot an independent
     row. Both rows and the original can then be edited separately.
     Copying a view, link or closure preserves its borrow, including when
     it is an element of a copied array. A temporary input such as
     `@copy (iter.collect_array source)` releases its loan when the copy
     finishes if the result retains no borrowers. A generic helper may
     transfer a copied result when the checker can establish that every
     returning path supplies independent storage. This includes selecting
     a row from an array built solely by appending copies. A member named
     `copy` alone supplies no such guarantee.
   - Copy cost depends on the total data copied. A sequence of flat
     elements can share its tree until an edit, so copying it takes
     `O(1)`. Copying a sequence of writable arrays also copies the rows.
     An explicit copy may become a move at the last use of a unique value.
   - `@freeze x`: `O(1)` linear transfer `own T -> *T` (same memory, zero copy).
     A generic `own #[a]` may be frozen when the concrete element is flat.
     Specializations containing borrows, storage or callables are rejected.
   - `view.is_empty` checks the visible length. `view.to_array` allocates
     independent outer storage for that range. As in the equivalent
     comprehension, the elements retain their original borrows. No implicit
     materialization takes place.
5. **Storage costs** are separate from the value rules. Account for moved,
   borrowed and frozen inputs, storage retained by results and temporary
   storage reclaimed on exit. The `O(1)` rewind in Section 8.5 applies only
   to reclaiming scratch storage. It imposes no bound on the cost of
   promoting an owned result out of the region.

### 9.4 Speculative Shadowing: `fork`

```squid
let score = fork world:
  let (_, w) = step world candidate_move
  world := w
  return evaluate world
// Outer `world` is bit-for-bit untouched!
```

- `fork x:` takes one or more linear locals, allows shadowing them freely inside
  the suite (including passing them `own` to helpers and updating or pushing to
  `#[T]`), and produces the suite's returned value.
- **Semantics:** Identical to copying each listed local before the suite and
  discarding the copy on exit.
- **Cost:** `O(edits)` via a scratch undo journal recording overwritten words
  and prior lengths, replayed in reverse on exit—never an `O(size)` upfront
  copy.
- **Rules:**
  - The listed linear locals cannot be returned out of `fork` (return computed
    results, scalars, or an explicit `@copy` of a small slice).
  - Inside `fork`, `Foreign` effects are forbidden (speculative work must be
    pure or locally handled).

### 9.5 Conditionals, Loops, Leaving & Statements

```
IfStmt    = "if" Test ":" InlineOrSuite
            ("else" ("if" Test | "let" Pattern "=" Subject) ":" InlineOrSuite)*
            ("else" ":" InlineOrSuite)?
Test      = Subject | "let" Pattern "=" Subject
WhileStmt = "while" LoopLabel? Test ":" InlineOrSuite
ForStmt   = "for" LoopLabel? ("ever" | Range | Iteration) ":" Suite
          | "for" LoopLabel? Pattern ":=" "in" Place ":" InlineOrSuite
Iteration = "let"? Pattern "in" (Range | Expression)
```

- **Conditionals & single-line clauses:**
  - `if cond:` / `if let pat = expr:` chain with `else if cond:`, `else let pat = expr:`, and
    `else:`.
  - Every conditional clause (`if`, `if let`, `else if cond:`, `else let`, `else:`,
    `let pat = expr else:`), `while`, `while let`, and `for pat := in place:` accepts either
    an indented `Suite` or a single `Statement` on the same line after `:`
    (e.g., `if n == 0: return 0`, `else if n < 4: break`, `while i < n: i := self + 1`,
    `while let $Just x = next_item i: i := self + x`, `for x := in xs: x := self + 1`).
- **Loops & loop labels:**
  - `for[label]? ever:`, `for[label]? start..end:`,
    `for[label]? pat in source:`. The pattern binds names for matching
    elements. Nonmatching elements are skipped.
  - `(start..end).step stride` visits `start`, `start + stride` and so
    on below `end`. The inputs are `U32`. A zero stride or an empty range
    yields nothing. Advancement never wraps into another item. The
    `length` of a forward, reversed or stepped cursor counts remaining
    items, including an uneven last step.
  - A source whose inferred type is a function must accept a consumer
    `own acc -> (item -> Step acc ! { | e })` and an owned initial
    accumulator and produce `Step acc`. The loop evaluates the source once
    and invokes it with the loop body as the consumer. Rebound locals
    travel in the accumulator. Fallthrough, a pattern miss and `continue`
    request another item. A local `break` stops this producer. A jump to
    an enclosing loop or an early function return stops each intervening
    push traversal and resumes at its lexical destination. The destination
    supplies the expected result type for the return expression, including
    literals and callbacks inside a tuple. Producers must propagate a
    consumer stop before producing another item.
  - Ranges and known indexed storage retain direct traversal. Known
    function sources receive the step and seed directly. A type that declares
    `drive_steps` uses that push method, whether or not it also declares
    `iter`. Other iterables use `iter` and `next`. The choice is the same
    when the receiver type is unresolved: the loop constrains the consumer
    and seed together and selects `drive_steps` at specialization. The
    prelude's own ranges and cursors yield the same items through both
    protocols, and the compiler may use either for them. The prelude supplies implementations
    for functions, arrays, views, packed arrays, sequences, array and
    sequence cursors, and forward, reversed and stepped ranges. A cursor
    streams only the remaining items. An array cursor at or beyond the
    end of its view produces no items. The default calls `iter` once and `next`
    until exhaustion or a stop. When both `drive_steps` and
    `iter` are absent, a `stream_from` method supplies traversal from
    offset zero. A cursor can perform effects
    on each pull. No pull is issued after a consumer stops.
    An explicit `Seq.iter` cursor borrows its sequence. Calling `next` twice on
    the same cursor reads the same position. The returned cursor advances
    by one element.
  - A push step takes ownership of its state. In a loop over a push source,
    or a source whose type is unresolved, a borrowed parameter cannot carry
    storage such as an array, a view, or a record holding one, even when the
    loop changes just a scalar field of it. Such a loop is a
    `loop_ownership` error. Carry the changed part in a local and rebuild the
    value after the loop, or take the parameter with `own`. Values without
    storage are copied and need no `own`. A loop over a known cursor or
    indexed source can still update a scalar field of a borrowed record in
    place.
  - `for[label]? pat := in place:` (value-semantic in-place element update;
    `for let pat := in` is rejected). `place` must denote a local variable or
    field/index place (`xs`, `state.tokens`, `grid[r]`) holding an owned
    `#[T]`, `#[n; T]`, `#[k..; T]`, `%[T]`, or `~[T]` (borrowed views `&[T]`,
    shared `*...`, ranges, non-places, and collection patterns `[a, b]` are
    rejected).
    - **Ownership & purity:** Semantically rebinds `place` to a successor
      collection value of the same length and type. Statically enforces unique
      ownership of `place` (identical to `place[i] := ...`, rejecting aliased
      or borrowed containers with `aliased_update`, spent values with
      `spent_value`, and in-body reads or rebindings of `place` with
      `borrow_conflict` / `spent_value`). When `place` is deeply unique
      (`#[#[T]]`), element bindings receive deep uniqueness; aliasing a
      storage-holding write-back weakens the container from deep to shell
      uniqueness. Compatible with speculative `fork` rollback.
    - **Write-back & control flow:** Rebinding a pattern variable (or a
      field/index path within it) writes back to the current element on normal
      iteration completion, on `continue` / `continue[label]`, and on `break` /
      `break[label]` for rebindings executed prior to the jump (leaving
      remaining elements untouched). Elements that do not match a refutable
      pattern (`for $Call fn_id := in code:`), wildcard positions, and omitted
      record fields are preserved unchanged. The binding rule of Section 9.1
      also applies to names introduced by the loop pattern.
    - **Storage execution:** Runs zero-bounds-check contiguous updates on
      `#[T]` / `#[n; T]`; flat, bitpacked read-modify-write, column-selective
      SoA, direct single-variant split-stream, and lazy streaming rebuild on
      `%[T]`; and leaf-streaming epoch copy-on-write on `~[T]` (preserving
      `.copy` snapshots and generative leaves).
  - `while[label]? cond:` evaluates the boolean condition `cond` before
    each iteration and exits when `false` (running zero times if initially
    `false`). `while use cond:` performs the effects of `cond` on each
    evaluation. Semantically it is rebinding-carried iteration equivalent to
    `for[label]? ever: if not cond: break; ...`. Outer locals rebound via `:=`
    carry across iterations and out of the loop with invariant types.
  - `while[label]? let pat = expr:` evaluates `expr` before each iteration and
    matches it against `pat` (supporting all patterns including constructors,
    records, tuples, `[...]` collection patterns, pinned `^x` values, and
    `$"..."` template patterns). When the pattern matches, its bindings are
    scoped to the loop body; when it fails to match, the loop exits with the
    current carried locals (running zero times if it fails initially).
    Semantically it is equivalent to `for[label]? ever: let pat = expr else: break; ...`.
  - Optional `[label]` must immediately follow `for` or `while` with no space
    (`for[outer]`, `while[scan]`, `while[scan] let ...`).
- **Leaving & targeted jumps (`return`, `break`, `continue`):**
  - `return expr` supplies the nearest result scope in the current call.
    Function bodies, `do`, `fork`, `region` and each field of a reflected
    builder (Section 10.2) provide result scopes. A loop, conditional or
    ordinary `case` arm provides none. A lambda starts a new call.
    `return use` supplies the result after any adapter (Section 9.7).
    Falling through an explicit `do:` produces `Unit`. Section 8.2 defines
    how a producer completes.
  - In a local result scope, `return $ value` forwards an already wrapped
    result. It cannot carry an explicit target or a `use` marker.
  - Resolve all jumps before code emission. A missing or out-of-scope
    target is a static error. Neither `break` nor `continue` accepts a
    result value. A bare loop jump cannot cross a function boundary.
  - `return[name] value` (or `return[name] use call`) returns from the active
    enclosing function `name` in the same module. Inside that function the
    exit participates in result inference and may transfer an owner, even
    from a nested block or loop. An exit across an inlineable call requires
    a synchronous path with a non-owning result. The helper and its target
    may run inside the same handler. The jump cannot leave a handler or
    region installed between them. A call that can
    reach a function value with such a jump must be inlined. If it cannot
    be, the call is a static error.
  - `return[do] value` exits the enclosing `do` block. An intervening case
    arm does not change the target. An inline `.try` adapter can also exit
    its caller's block. Its payload must be independent of any storage the
    caller retained. A generic adapter can transfer an `own` parameter or
    explicitly copy a payload. A view or callback cannot cross this call
    boundary. The brackets must attach directly to `return` with no space.
  - `break` leaves the innermost loop and `continue` starts its next iteration;
    `break[label]` and `continue[label]` (no space before `[`) target the
    enclosing loop labeled `label`, carrying the latest rebound locals visible
    at the jump site. A labeled jump stays in the same function.
- An expression used as a statement must have type `Unit`; discard non-`Unit`
  values explicitly with `let _ = expr`.

For example, `run` below returns 13. Replacing the jump with
`return 7u32` or `return[do] 7u32` finishes the block and yields 17 from
the function. Using `return[run] 7u32` finishes the function and yields 7.

```squid
io run (n: U32): U32 =>
  let x = do:
    for ever:
      break
    return 3u32
  return 10 + x
```

### 9.6 Composable Scoped Effect Handlers: `handler`, `@handle`, `Layer`

```
HandlerStmt = "handler" LowerName ":" TypeApply "=>" HandlerBody
HandlerBody = IndentedArms | RecordLiteral | Lambda | CallableArm
```

```squid
const log: Log = handler run:
  let lines: #[Text] = #[]
  func write msg => lines := self.push msg.copy
  try:
    use value <- run ()
    return (value, lines)

let (value, lines) = run_game.handle log
  .handle clock
  .run initial_state
```

- `@handle handler thunk` is the core compiler intrinsic: it installs `handler`
  (an effect record, handler value, scoped binding or `Layer`), runs `thunk ()`,
  subtracts the handled effects and returns the installation's result.
  Without an explicit transformation this is the result of `thunk ()`.
- The standard prelude (`std/prelude.sq`) provides pure value wrappers and
  fluent chaining on top of `@handle`:
  - `type Layer [inner, outer] is data = $Layer { inner: inner, outer: outer }`
    and `layer a b` / `env.layer c` to bundle reusable handler stacks (including
    at module top level with `const env = layer a b`).
  - `type Handled [body, handler] is data = $Handled { body: body, handler: handler }`,
    `Function.handle`, `Handled.handle`, `Function.run`, and `.run value` to
    peel effects one layer at a time (`((eff.handle h1).handle h2).run value`) or
    install a handler/layer directly (`env.run thunk`).
- A scoped `handler name: Effect =>` statement may:
  - capture outer locals (including `Foreign` host callbacks);
  - perform outer effects (resolved against outer handlers at installation);
  - **linearly shadow outer locals** (`lines := self.push msg`). From the
    `handler` declaration until it is consumed at `.run` / `@handle`, any
    shadowed outer local is locked (inaccessible directly) and the stateful
    handler cannot escape its defining frame or be installed twice. When `.run`
    / `@handle` finishes, the outer local unlocks with its updated final value.

#### Handler values and typed aborts

```
HandlerBinding = ("const" | "let") LowerName ":" TypeApply "="
                 "handler" LowerName? ":" NEWLINE INDENT
                 LetStmt* FuncDecl+ Try? Catch? Finally? DEDENT
Try            = "try" ":" Suite
Catch          = "catch" LowerName ":" Suite
Finally        = "finally" ":" Suite
AbortStmt      = "abort" Expression
```

- The annotation names the handled effect. A handler value packages an
  installation function. Each installation evaluates its initializers afresh.
  Operation definitions use `func` and the effect's parameter and result types.
  Scoped handler statements can still update a caller's bindings.
- A local handler value can consume an owned initializer when the very next
  statement installs it with `use result <- @handle h body` and `h` is not
  named again. The result can also be unpacked by a pattern, discarded or
  returned with `return use`. Here `h` names that binding and `body` is a
  separate, unqualified thunk name. `(body.handle h).run ()`, also written as a
  chain over several lines, counts as `@handle h body` when `body` is a parameter
  with a written function type. This installation is single-use and
  executes in the enclosing frame. Unless it is returned directly, its setup
  cannot use `return`, and its `try`, `catch` and `finally` suites cannot use
  a targeted return. A handler
  that escapes, is aliased or can run again cannot move a captured owner.
- A `break` or `continue` in a handler needs a loop in the same suite. It
  cannot leave a loop around the handler (`break_scope`, `continue_scope`).
- With no run binder, the body runs once and its value passes through.
  A run binder and `try` occur together. The first statement of `try` invokes
  the binder directly with Unit, as in `use value <- run ()` or
  `return use run ()`. The binder cannot escape or be called twice.
  The result of the block becomes the result of the installation. Nested
  installations transform results from the innermost outward.
- `abort e` evaluates its payload once and transfers control using the
  `Abort E` effect, where `E` is the payload type. A matching `catch`
  covers the computation, its operation clauses and the rest of `try`.
  It sees the state written back by the operations and must produce the
  same result type as normal completion. An abort from `catch` propagates
  outward. Omitting `catch` leaves the effect in the enclosing row.
- `finally` runs once after success, recovery or a propagating abort, before
  the next outer handler resumes. It must return Unit and may not expose
  an `Abort` effect. It may perform other effects. Omitting it does nothing.
  Neither `catch` nor `finally` intercepts a Wasm trap or guarantees
  recovery from a panic. Returning `$Err` counts as normal completion.

### 9.7 Effects: `use` and Deferred Independent Batches (`<~`)

```
UseStmt     = "use" (Pattern (":" Type)? "<-")? Expression
LazyUseStmt = "use" (Pattern (":" Type)?)? "<~" Expression
```

#### Effect visibility and strict evaluation

A function's effect row states which effects may escape the function. At
each call, the **residual effects** are those still required after applying
local handlers. Evaluating a call with residual effects requires `use`,
`return use`, deferred `use <~` or a marked subject. These forms also accept
pure operands.
The marker covers eager evaluation of its operand in the current call.
A new function or producer body must mark its own calls. Constructing a
callable leaves its effects latent. Handler clauses, `abort` and `yield`
retain their own rules.

An unmarked `let` initializer, condition or `case` subject must be pure
after local handling. The same applies to rebind initializers, ordinary
result expressions and loop sources. A fully handled computation is
valid in these positions. A block that supplies a function's result marks
its own calls. Subsequent cursor pulls and producer steps may
perform effects (Section 9.5). These contribute to the enclosing effect row.

Strict `use` statements execute in source order. Each evaluates its operand
once, then binds, discards or returns the result. Use this form when the
order of operations such as two pops from the same array matters.
It preserves the usual ownership and borrowing checks. Optimizations of intervening
pure expressions must preserve observable values, effect order and traps.
Here `Tick.read` receives 1 on the first call and 2 on the second.

```squid
type Tick is effect = { read: U32 -> U32 }

func walk (n: U32): U32 ! {Tick} =>
  use a <- Tick.read 1
  use b <- Tick.read 2
  return a * 10 + b
```

A single `return use (Tick.read 1) * 10 + (Tick.read 2)` also marks both
calls. Omitting `use` from that expression is an error.

`use` also marks a condition, the value that a pattern is tested against, or
a `case` subject (`Subject` in §8.5 and §9.5), as in `if use f x:`,
`while use f x:`, `if let $Just y = use f x:`, `let $Just y = use f x else:`
and `case use f x of`. The marker covers the whole operand, including both
sides of `and` and `or`, which still stop at the operand that decides them.
Each subject of a `case` has its own marker. An operand is evaluated where it
is reached: that of `else if` or `else let` only after the tests before it have
failed, that of a loop before each iteration. The marker does not cover the
suites, arms or guards that follow. A marked `case` or `let` stays an ordinary
expression or binding, so it cannot perform effects inside a `let` initializer
that must be pure.

#### Callable adapters

A callable header in `do adapt:` selects the adapter before running the
suite. Apply it once to each strict `use` result before binding, discarding
or returning that result. Ordinary `let` and `return` bypass the adapter.
For example, when `double` multiplies its input by two, `return 4` in
`do double:` yields 4 and `return use 4` yields 8.
A marked subject cannot apply the adapter and is an error in the suite of
such a block; bind its value with `use` first. Nested `do` blocks and
functions establish their own rules. A provider header installs its handler
as described in §9.6.

In `do try:`, an inline `.try` adapter may return an owned success payload
locally and exit the caller's block on failure via `return[do]` (§9.5).
Check the success payload against the adapter result type and the failure
value against the target block's result type. Matching the same owned input
with `case` or with `let … else` must allow the same transfer.

#### Deferred independent batches

- **Patterns.** A deferred binding accepts the patterns of a strict one,
  which cannot fail. All of its names stay pending. The batch resolves and
  adapts every result before it takes any of them apart.
- **Independence.** A deferred operand must not reference another pending
  result in its batch or a part of one, even in a nested block, branch or closure
  (`dependent_lazy_use`). Ownership applies across the batch. Two operands
  cannot both move the same owner.
- **Demand.** Pending items resolve together before the first read of a
  pending result, strict `use`, rebind, branch, loop, handler, return or
  block exit. A separate `let` that destructures a pending result is a read. An
  independent pure `let` may run before resolution if it preserves ownership,
  effects and traps. Later deferred operands can use that binding and join
  the batch. A `let` containing a control-flow barrier ends the batch.
- **Adaptation.** Resolve the raw operands before applying any adapter.
  Apply the adapter in binding order, including for discarded results.
  In `do try:` the earliest failing binding wins, even if a later operand
  finished first. An adapter exit skips the remaining adaptations and
  subsequent statements. It cannot undo work already performed by the batch.

For example, both calls to `pair` below belong to the same batch.

```squid
func pair (n: U32): Maybe (U32, U32) => if n == 0 then $Nothing else $Just (n, n + 1)

func both (n: U32): Maybe U32 => do try:
  use (x, y) <~ pair n
  use (u, v) <~ pair (n + 10)
  return $Just (x + y + u + v)
```

#### Execution strategies

Sequential execution in source order is always permitted. The same demand
and adapter rules apply under every strategy. The Core representation
groups a batch as `Tag.use_batch`. Implementations may use either of the
following optimizations for batches of two or more items.

- Pure, non-allocating operations with plain-word results and shareable
  captures (`*T`, `&[T]`, scalars) can dispatch via `"squid:par"."dispatch"`
  with a sequential `"squid:par_run"` fallback.
- Host-backed `Sys` operations can share a concurrent `SSYS1` `OP_BATCH`
  (`0x0001`) round trip on `SysHost`. These include `Sys.call`,
  `sys_wire.call`, `with_sys` capability operations in `std/fs`, `std/net`,
  `std/time`, `std/env`, `std/io`, `std/rand`, `std/crypto` and monomorphic
  single-effect wrappers such as `fs.read_string` and `net.http_get`.
  Local or stateful handlers such as `MemoryFs` and custom `Sys` handlers
  without batch support fall back to source order.

---

## 10. Compile-Time `#run` and Typed `#for` / `#if`

### 10.1 Value Evaluation: `#run`

`#run expr` evaluates a pure expression during compilation under a bounded step
budget and embeds the resulting value (scalars, records, arrays, lookup tables,
parsed build assets via `std/build.include`). It cannot perform `Foreign` IO or
read module-level `let` bindings. Traps during `#run` are compile errors.

### 10.2 Typed Body-Only Reflection: `#for` and `#if`

```
ComptimeFor     = "#for" LowerName "in"
                  (Range | ("#fields" | "#variants") TypeAtom) ":" Suite
ComptimeIf      = "#if" Expression ":" Suite ("#else" ":" Suite)?
ComptimeBuilder = "#for" LowerName "in" "#fields" TypeAtom ("into" "tuple")? ":" Suite
```

```squid
func derive_encode (out: own #[U8]) -> (val: t): #[U8] =>
  #for field in #fields t:
    #if not (field.has_tag Codec.Skip):
      out := Encode.encode self val.(field)
  return out
```

- `#for` and `#if` appear only inside function or `const` bodies. They cannot
  introduce module-level declarations.
- A statement `#for i in lo..hi:` unrolls over a half-open range of
  compile-time `U32` bounds in ascending order. If `hi <= lo` the body
  runs zero times. A return still targets the enclosing result scope.
- During monomorphization for a concrete type `T`, `#for field in #fields T`
  unrolls its suite once per field of `T` (and `#variants T` once per data
  constructor), type-checking each unrolled iteration with ordinary Squid rules.
  Tuples are enumerated in positional order starting at zero. Tuple field
  names are their decimal indices, and tuple fields have no tags or defaults.
  `Unit` has no fields.
- A `#for field in #fields T into tuple:` expression takes a tuple type `T`.
  Each field introduces a result scope. Every path that completes the field
  must supply one output with `return value`. Execution resumes after the
  builder once every field is complete. A record builder using plain
  `#fields` in expression position follows the same return rule. An ordinary
  statement `#for` introduces no result scope.
  The checker infers the relationship between input field and output types and
  specializes it independently at each position. The builder body needs a
  result type the checker can infer with an abstract input field. An
  overloaded operation can need an explicit type. The plain `#fields` builder
  keeps the original type.
- Type variables from the enclosing function are shared by all iterations.
  Variables introduced by the builder are local to each position. For
  example, `consume.all` requires the same item type for every consumer
  while each state and result type can differ. The same field index can
  project a tuple produced by a builder over the same input type.
- A positional builder can move each field of a deeply owned local tuple
  on its last use. The body must read the tuple only through that field,
  once, in straight-line code. Consecutive builders can split tuples of
  tuples by selecting distinct positions with a pattern such as
  `let (_, next, _) = sinks.(field)`. Each field must return the selected
  value or the result of applying a unary function to it. The original
  owner cannot be reused.
- `val.(field)` projects the compile-time field from `val`; `field.name`,
  `field.has_tag`, `field.tag`, and `field.has_default` inspect field metadata
  and `@[...]` tags at compile time.
- Untyped `#quote` / `#(...)` AST splicing is not part of the language.

### 10.3 Type values

A scalar or an unapplied name for a closed type can appear in expression
position, such as `U32` or `String`. It has type `Type U32` or
`Type String` respectively. The prelude's `:value` form supplies a type
witness for an expression. In a type comparison inside `#if`, the compiler
can inspect the type of a local binding without reading the binding's value.

`==` and `!=` on these values compare their witnessed types. Closed types
preserve alias normalization and nominal identity. In generic code the
comparison uses the specialized types seen by the Wasm backend. A refinement
erased during specialization can compare equal to its underlying type.
Both branches of `#if` are checked against the function's declared types.

---

## 11. Dynamic Traps

The following conditions trap the current Wasm invocation (uncatchable):
- Array index or slice range out of bounds (when not statically eliminated by
  `#[T]` or `#[n; T]`).
- Integer division or remainder by zero, or `MIN / -1` on signed integers.
- Explicit `@panic "message"` or a bare `@todo`.
- Appending beyond planned/available linear memory, or stack exhaustion.
- Invoking a host `Foreign` callback after its originating invocation ends.

Integer `+`, `-`, `*` wrap deterministically at bit width; floats follow IEEE 754.

`@todo` has type `Never`. It marks unfinished code and produces a warning in
`squid lint` and the language server.

---

## Annex. Implementation Details to Settle During Rollout

1. **`*T` reclamation policy:** Linear values pay zero refcounting. For
   long-lived `*T` (e.g., 64-frame history buffers), choose between opt-in
   per-allocation refcounting on `*T` only vs. explicit region/arena ownership.
2. **Length-variable binder syntax:** Confirm whether `#[n; T]` binds `n`
   implicitly inside a `data` declaration / `func` header (like lowercase type
   variables `a`) or takes an explicit binder.
3. **Host ABI transition:** Expanding numeric widths (`U8..U64`, `I8..I64`,
   `F64`) and UTF-8 `Text` (`#[U8]`) coordinates with guest ABI 8 / save schema
   26 migration timing across `Pen`, `Ink`, and `Gdev`.
