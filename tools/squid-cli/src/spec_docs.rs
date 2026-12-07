#![forbid(unsafe_code)]

/// Specification-backed hover documentation for Squid keywords, built-in types,
/// operators, sigils, comptime directives, and intrinsics.
pub fn lookup_spec_doc(symbol: &str) -> Option<(&'static str, &'static str, &'static str)> {
    // Returns (signature_header, description, spec_section)
    match symbol {
        // --- Keywords (Reserved & Contextual) ---
        "func" => Some((
            "func name (a: T) -> (b: U): R => body",
            "Declares a named function or anonymous lambda (`func x => expr`). Module-level functions use curried `->` parameter separators and either a single expression or an indented suite with explicit `return`. Whole-program lambda-set specialization (LSS) devirtualizes singletons and small closure sets (`2..=8`) across constants, records/tuples, arrays, joins, and polymorphic higher-order functions.",
            "Squid Spec §5.1, §6.4 — Functions & Callables",
        )),
        "io" => Some((
            "io main (arg: T): R => body",
            "Marks an entry-module Wasm ABI-8 export (`io name (...)`, `io const`, or `io let`). Entry functions must handle all algebraic effects before returning and use ABI-8 boundary types.",
            "Squid Spec §4 — Modules",
        )),
        "const" => Some((
            "const NAME: T = expr",
            "Declares a deeply immutable compile-time constant evaluated purely at compile time under a bounded step budget. Cannot read module-level `let` bindings.",
            "Squid Spec §5.2 — Constants",
        )),
        "let" => Some((
            "let pattern [: Type] = expr [else: suite]",
            "Introduces a new immutable-by-default lexical binding (or module-level startup binding). Always introduces a fresh name; use `:=` to evolve an existing local. Supports guarded destructuring with `let $Variant x = expr else:`.",
            "Squid Spec §1, §5.2, §7 — Bindings",
        )),
        "type" => Some((
            "type Name [params] [is data | effect | contract | opaque] = ...",
            "Declares a type alias, algebraic data type (`is data`), algebraic effect (`is effect`), contract/trait (`is contract`), or opaque nominal wrapper (`is opaque`).",
            "Squid Spec §5.3 — Types",
        )),
        "is" => Some((
            "type Name is data | effect | contract | opaque",
            "Specifies the declaration kind of a nominal type (`data`, `effect`, `contract`, or `opaque`).",
            "Squid Spec §5.3 — Types",
        )),
        "data" => Some((
            "type Name [params] is data = $Ctor1 Payload | $Ctor2 { field: T }",
            "Declares an algebraic data type (sum type or nominal record) whose constructors are prefixed with `$`.",
            "Squid Spec §5.3 — Data Types",
        )),
        "effect" => Some((
            "type Name is effect = { op: Param -> Result }",
            "Declares an algebraic effect family with typed operations invoked via `use x <- Name.op arg` and discharged by a `handler`.",
            "Squid Spec §10 — Effects",
        )),
        "trait" => Some((
            "type Name a is trait = { ... }",
            "Declares a type trait defining required operations and instances selected by type constraints (`where { Name a }`).",
            "Squid Spec §5.3 — Traits",
        )),
        "contract" => Some((
            "type Name a is contract = { ... }",
            "Declares a type contract (trait) defining required operations and associated types implemented via `implement`.",
            "Squid Spec §5.3 — Contracts",
        )),
        "opaque" => Some((
            "type Name [params] is opaque = UnderlyingType",
            "Declares an opaque nominal type whose internal representation is hidden outside its defining module.",
            "Squid Spec §4, §5.3 — Opaque Types",
        )),
        "implement" => Some((
            "implement Contract for Type => ...",
            "Provides a contract (trait) implementation for a target type in its defining module.",
            "Squid Spec §5.3 — Contract Implementations",
        )),
        "where" => Some((
            "where Contract a",
            "Attaches contract constraints to a polymorphic function, constant, or implementation signature.",
            "Squid Spec §5 — Constraints",
        )),
        "import" => Some((
            "import * as alias from \"path\"  |  import { a, b as c } from \"path\"",
            "Imports a module namespace or named declarations. All `import` statements must appear at the top of the module before any declarations.",
            "Squid Spec §4 — Modules",
        )),
        "export" => Some((
            "export { name1, name2 } from \"path\"",
            "Re-exports named declarations from another module.",
            "Squid Spec §4 — Modules",
        )),
        "from" => Some((
            "import ... from \"module/path\"",
            "Specifies the source module path (`\"std/...\"`, `\"./relative\"`, or a `squid.json` alias) in an `import` or `export` declaration.",
            "Squid Spec §4 — Modules",
        )),
        "as" => Some((
            "import * as alias from \"path\"  |  import { orig as local } from \"path\"",
            "Binds a local alias for an imported module namespace or renamed symbol.",
            "Squid Spec §4 — Modules",
        )),
        "pub" => Some((
            "pub func | const | type ...",
            "Marks a declaration as part of the supported API for documentation and editor discovery. Unmarked declarations can still be imported explicitly.",
            "Squid Spec §4 — Visibility",
        )),
        "own" => Some((
            "(param: own T)",
            "Marks a function parameter as taking unique linear ownership. Allows zero-copy in-place updates (`:=`, `.push`, `.truncate`) without garbage collection or borrow-checker lifetimes. Moving an owned value spends the caller's binding unless `.copy` is passed.",
            "Squid Spec §9.3 — Ownership",
        )),
        "return" => Some((
            "return expr  |  return[function] expr  |  return[do] expr",
            "Supplies the nearest result scope in the current call (function suite, `do:`, `fork`, or `region:`). Naming a function (`return[name]`) exits that active function through an inlineable call path; `return[do]` exits the enclosing `do` block.",
            "Squid Spec §5.1, §9.5 — Control Flow",
        )),
        "if" => Some((
            "if cond then a else b  |  if cond: stmt_or_suite [else cond: ... | else: ...]",
            "Conditional expression (`if ... then ... else ...`) or statement (`if cond:` / `if let pat = expr:`). Supports single-line clauses (`if cond: return v`) and `else cond:` / `else if` / `else let` / `else:` chains.",
            "Squid Spec §8.5, §9.5 — Control Flow",
        )),
        "then" => Some((
            "if cond then expr1 else expr2",
            "Introduces the true branch of an inline conditional expression.",
            "Squid Spec §8.5 — Control Flow",
        )),
        "else" => Some((
            "else expr  |  else cond: ...  |  else if cond: ...  |  else let pat = expr: ...  |  else: ...  |  let pat = expr else: ...",
            "Introduces a conditional (`else cond:`, `else if cond:`, `else let pat = expr:`) or unconditional (`else:`) fallback branch, or the exiting fallback of a refutable `let` destructuring. Accepts an indented suite or a single inline statement.",
            "Squid Spec §9.1, §9.5 — Control Flow",
        )),
        "case" => Some((
            "case expr of\n  $Pat1 => ...\n  [head, ...rest] => ...\n  [] => ...",
            "Exhaustive pattern matching over algebraic data types, collections (`#[T]`, `#[n; T]`, `&[T]`, `%[T]`, `~[T]`), tuples, records, scalars, or characters. Every variant or length must be covered.",
            "Squid Spec §7 — Pattern Matching",
        )),
        "of" => Some((
            "case expr of",
            "Opens the indented list of pattern-matching arms for a `case` expression or statement.",
            "Squid Spec §7 — Pattern Matching",
        )),
        "for" => Some((
            "for[label]? i in start..end: suite  |  for[label]? x in coll: suite  |  for[label]? ever: suite",
            "Structured loop over a half-open range (`a..b`), collection/iterator, or infinite loop (`for ever:`). Supports optional `[label]` (adjacent to `for`), `break` / `break[label]`, and `continue` / `continue[label]`.",
            "Squid Spec §9.5 — Loops",
        )),
        "in" => Some((
            "for item in source:",
            "Connects the loop binding to the range or iterable expression in a `for` loop.",
            "Squid Spec §9.5 — Loops",
        )),
        "ever" => Some((
            "for ever:\n  ...  |  for[label] ever:\n  ...",
            "Opens an unconditional loop terminated by `break`, `break[label]`, or `return`.",
            "Squid Spec §9.5 — Loops",
        )),
        "while" => Some((
            "while cond: stmt_or_suite  |  while[label] cond: stmt_or_suite",
            "Condition-tested pure loop over carried rebound locals (equivalent to `for ever: if not cond: break`). Supports single-line bodies, optional `[label]`, `break` / `break[label]`, `continue` / `continue[label]`, and inductive bounds proofs.",
            "Squid Spec §9.5 — Loops",
        )),
        "break" => Some((
            "break  |  break[label]",
            "Exits the nearest enclosing loop (or the enclosing loop labeled `label`), carrying the latest rebound locals. Use `return value` to supply a `do:` block's result.",
            "Squid Spec §9.5 — Control Flow",
        )),
        "continue" => Some((
            "continue  |  continue[label]",
            "Skips the remainder of the current iteration of the nearest loop (or the enclosing loop labeled `label`) and advances to the next iteration, carrying rebound locals.",
            "Squid Spec §9.5 — Loops",
        )),
        "use" => Some((
            "use x <- Effect.op arg  |  use x <~ expr  |  use Effect.op arg",
            "Performs an algebraic effect operation in sequence (`<-`) or registers an independent deferred `use` batch item (`<~`). Independent `<~` items are checked statically for independence and resolved together at the first demand barrier (parallel multi-core dispatch for pure non-allocating batches, concurrent `SSYS1` `OP_BATCH` for host `Sys` effects, or deterministic source-order fallback).",
            "Squid Spec §1, §10 — Effects",
        )),
        "handler" => Some((
            "handler name: Effect =>\n  op param => body",
            "Defines an effect handler implementation that can be composed with `layer` and installed via `.handle h .run arg`.",
            "Squid Spec §10 — Effects & Handlers",
        )),
        "layer" => Some((
            "layer h1 h2 ...",
            "Composes multiple effect handlers into a single handler layer applied with `.handle env`.",
            "Squid Spec §10 — Effects & Handlers",
        )),
        "do" => Some((
            "do:\n  ...\n  return value",
            "Opens a result scope. `return value` finishes the block, and falling through produces Unit.",
            "Squid Spec §7 — Blocks",
        )),
        "fork" => Some((
            "fork x:\n  ...",
            "Runs speculative in-place updates on `x` at `O(edits)` cost, rolling back automatically on exit.",
            "Squid Spec §1, §9 — Ownership & Timelines",
        )),
        "region" => Some((
            "region:\n  ...\n  return value",
            "Opens a deterministic scratch region that rewinds all local scratch allocations in O(1) on exit while statically forbidding borrowed views, references, or closures from escaping.",
            "Squid Spec §7, §9 — Deterministic Scratch Regions",
        )),
        "@spark" => Some((
            "@spark #[expr | i <- 0 .. n]",
            "Auto-vectorizes a pure elementwise array comprehension straight to WebAssembly `v128` SIMD.",
            "Squid Spec §11 — Sparks & SIMD",
        )),
        "@par_spark" => Some((
            "@par_spark #[expr | i <- 0 .. n]",
            "Executes a pure data-parallel array comprehension across native OS worker threads with deterministic chunking; captured bindings must be immutable (`*T`, `&[T]`, or scalars).",
            "Squid Spec §11 — Deterministic Parallelism",
        )),
        "@par_reduce" => Some((
            "@par_reduce init combine #[expr | i <- 0 .. n]",
            "Executes a deterministic parallel map-reduce across native OS worker threads with fixed chunk-tree reduction order, producing bit-exact results independent of thread count.",
            "Squid Spec §11 — Deterministic Parallelism",
        )),
        "test" => Some((
            "test \"name\" => suite",
            "Declares a native Squid unit test executed by `squid test` inside `wtime`.",
            "Squid Guide — Testing",
        )),
        "self" => Some((
            "x := self + 1  |  arr := self.push v",
            "Inside the right-hand side of `:=`, refers to the previous owned value of the binding being updated in place without aliasing.",
            "Squid Spec §1, §9 — In-Place Rebinding",
        )),
        "true" => Some((
            "true: Bool",
            "Boolean literal representing truth.",
            "Squid Spec §3.4 — Literals",
        )),
        "false" => Some((
            "false: Bool",
            "Boolean literal representing falsehood.",
            "Squid Spec §3.4 — Literals",
        )),
        "and" => Some((
            "(and): Bool -> Bool -> Bool",
            "Short-circuiting logical conjunction (precedence 25, tighter than `or`, looser than comparisons).",
            "Squid Spec §3.3, §8 — Operators",
        )),
        "or" => Some((
            "(or): Bool -> Bool -> Bool",
            "Short-circuiting logical disjunction (precedence 20).",
            "Squid Spec §3.3, §8 — Operators",
        )),
        "not" => Some((
            "not: Bool -> Bool",
            "Logical boolean negation.",
            "Squid Spec §3.3 — Operators",
        )),
        "_" => Some((
            "_ (wildcard / typed hole)",
            "In patterns, matches and discards any value. In expressions, acts as a typed hole.",
            "Squid Spec §3.3 — Names",
        )),

        // --- Built-in Types ---
        "Unit" => Some((
            "type Unit",
            "Unit type with a single value `()`. Used for procedures that return no data.",
            "Squid Spec §3.4 — Built-in Types",
        )),
        "Bool" => Some((
            "type Bool",
            "Boolean scalar type with values `true` and `false`.",
            "Squid Spec §3.4 — Built-in Types",
        )),
        "U8" => Some((
            "type U8",
            "8-bit unsigned integer (`0..=255`) with wrapping arithmetic. Literal suffix `u8` (e.g. `42u8`, `'a'`).",
            "Squid Spec §3.4 — Built-in Types",
        )),
        "I8" => Some((
            "type I8",
            "8-bit signed two's-complement integer (`-128..=127`) with wrapping arithmetic. Literal suffix `i8` (e.g. `-1i8`).",
            "Squid Spec §3.4 — Built-in Types",
        )),
        "U16" => Some((
            "type U16",
            "16-bit unsigned integer (`0..=65_535`) with wrapping arithmetic. Literal suffix `u16` (e.g. `1024u16`).",
            "Squid Spec §3.4 — Built-in Types",
        )),
        "I16" => Some((
            "type I16",
            "16-bit signed two's-complement integer (`-32_768..=32_767`) with wrapping arithmetic. Literal suffix `i16` (e.g. `-16i16`).",
            "Squid Spec §3.4 — Built-in Types",
        )),
        "U32" => Some((
            "type U32",
            "32-bit unsigned integer (`0..=4_294_967_295`) with wrapping arithmetic. Default type for unsuffixed integer literals.",
            "Squid Spec §3.4 — Built-in Types",
        )),
        "I32" => Some((
            "type I32",
            "32-bit signed two's-complement integer with wrapping arithmetic. Literal suffix `i32` (e.g. `-42i32`).",
            "Squid Spec §3.4 — Built-in Types",
        )),
        "U64" => Some((
            "type U64",
            "64-bit unsigned integer with wrapping arithmetic. Literal suffix `u64` (e.g. `100u64`).",
            "Squid Spec §3.4 — Built-in Types",
        )),
        "I64" => Some((
            "type I64",
            "64-bit signed two's-complement integer with wrapping arithmetic. Literal suffix `i64`.",
            "Squid Spec §3.4 — Built-in Types",
        )),
        "F32" => Some((
            "type F32",
            "32-bit IEEE 754 floating-point number (canonical quiet NaN `0x7fc00000`). Default type for unsuffixed float literals.",
            "Squid Spec §1, §3.4 — Built-in Types",
        )),
        "F64" => Some((
            "type F64",
            "64-bit IEEE 754 double-precision floating-point number. Literal suffix `f64` (e.g. `1.5f64`).",
            "Squid Spec §3.4 — Built-in Types",
        )),
        "Char" => Some((
            "type Char is opaque = CharCode",
            "One-byte ASCII character. A single-quoted ASCII literal adopts this type in a Char context. Use Char.try_from for an arbitrary U8.",
            "Squid Spec — Character Literals",
        )),
        "Rune" => Some((
            "type Rune is opaque = RuneCode",
            "Unicode scalar carried by U32. Single-quoted literals adopt this type in a Rune context. String literals also support arrays of Rune.",
            "Squid Spec — Character Literals",
        )),
        "Text" => Some((
            "type Text = #[U32]",
            "Prelude alias for an owned contiguous array of Unicode scalar values (`#[U32]`). Constructed by string literals `\"...\"`; see `std/text` for utilities.",
            "Squid Guide — Text & Strings",
        )),
        "Array" => Some((
            "type Array t  // syntax: #[t] or #[n; t]",
            "Owned contiguous growable array (`#[T]`) or fixed-length array (`#[n; T]`). Supports `O(1)` indexing, `.length`, and in-place updates via `:=`, `.push`, `.pop`, `.truncate`, `.reserve`, and `.extend`.",
            "Squid Spec §2, §9 — Arrays",
        )),
        "Packed" => Some((
            "type Packed t  // syntax: %[t]",
            "Packed sequential storage (`%[T]`): Structure-of-Arrays (SoA) record columns and split-stream sums with fused `for`+`case` scans.",
            "Squid Guide — Packed Storage",
        )),
        "Seq" => Some((
            "type Seq t  // syntax: ~[t]",
            "Reversible 16-way SIMD-RRB sequence (`~[T]`) with `O(1)` `.reverse`/`.copy`/`@freeze` and `O(log_16 m)` `.split`/`.concat`/`.slice`.",
            "Squid Guide — Sequences",
        )),
        "Shared" => Some((
            "type Shared t  // syntax: *t",
            "Frozen immutable value (`*T`) created by `@freeze x` in `O(1)` time and shared freely across scopes with zero copying.",
            "Squid Spec §1, §9 — Frozen Values",
        )),
        "View" => Some((
            "type View t  // syntax: &[t]",
            "Borrowed non-escaping read-only slice view (`&[T]`) into contiguous array storage.",
            "Squid Spec §9 — Views & Borrows",
        )),
        "Maybe" => Some((
            "type Maybe a is data = $Just a | $Nothing",
            "Prelude optional value type representing either presence (`$Just value`) or absence (`$Nothing`).",
            "Squid Prelude — std/prelude.sq",
        )),
        "Result" => Some((
            "type Result [ok, err] is data = $Ok ok | $Err err",
            "Prelude error-handling sum type representing either success (`$Ok value`) or failure (`$Err error`).",
            "Squid Prelude — std/prelude.sq",
        )),
        "Kernel" => Some((
            "type Kernel [ctx, item, out]",
            "Handle to a pure, compiler-verified `#kernel` multi-core batch compute kernel.",
            "Squid Spec §4 — Kernels",
        )),
        "Process" => Some((
            "type Process [cfg, cmd, reply]",
            "Handle to a `#process` isolated stateful actor (`init` + `step` with `own State`).",
            "Squid Spec §4 — Processes",
        )),
        "EffectSet" => Some((
            "type EffectSet",
            "Type-level row of algebraic effects attached to a function type with `!{ Eff1, Eff2 }`.",
            "Squid Spec §10 — Effects",
        )),
        "EffectDescriptor" => Some((
            "type EffectDescriptor",
            "First-class descriptor identifying a declared algebraic effect family.",
            "Squid Spec §10 — Effects",
        )),

        // --- Comptime Directives & Intrinsics ---
        "#kernel" => Some((
            "#kernel func name (...) => ...  |  #kernel const k: Kernel [...] = ...",
            "Declares a pure, FlatNumeric-verified compute kernel exported for isolated multi-core batch execution.",
            "Squid Spec §4 — Kernels",
        )),
        "#process" => Some((
            "#process const p: Process [cfg, cmd, reply] = { init, step }",
            "Declares an isolated persistent stateful actor with `init` and `step` (`own State`) entrypoints.",
            "Squid Spec §4 — Processes",
        )),
        "#for" => Some((
            "#for field in #fields t:\n  ...",
            "Compile-time loop unrolling over `#fields t` or `#variants t` for zero-overhead typed reflection.",
            "Squid Spec §1, §12 — Comptime Reflection",
        )),
        "#if" => Some((
            "#if comptime_cond:\n  ...",
            "Compile-time conditional evaluated during monomorphization; untaken branches are not emitted.",
            "Squid Spec §1, §12 — Comptime",
        )),
        "#fields" => Some((
            "#fields T",
            "Compile-time reflection operator yielding the fields (name, type, and `@[...]` tags) of a record type `T`. Access field values via `val.(field)`.",
            "Squid Spec §3.5, §12 — Typed Reflection",
        )),
        "#variants" => Some((
            "#variants T",
            "Compile-time reflection operator yielding the `$Constructor` variants of a `data` type `T`.",
            "Squid Spec §3.5, §12 — Typed Reflection",
        )),
        "#run" => Some((
            "#run expr",
            "Evaluates a pure expression at compile time inside a function body.",
            "Squid Spec §1, §12 — Comptime",
        )),
        "@hole" => Some((
            "@hole",
            "Explicit typed hole placeholder. The compiler reports the expected type and matching in-scope bindings without guessing.",
            "Squid Diagnostics — TYPED_HOLE",
        )),
        "@panic" => Some((
            "@panic (msg: Text): Never",
            "Intrinsic trap that aborts the current guest invocation with `msg`.",
            "Squid Spec §1 — Traps",
        )),
        "@todo" => Some((
            "@todo: Never",
            "Placeholder that traps if reached. The linter warns until it is replaced.",
            "Squid Spec §11 — Dynamic Traps",
        )),
        "@copy" => Some((
            "@copy value",
            "Creates an independent owned copy. Copying a frozen value produces an owned value of its inner type.",
            "Squid Spec §9 — Ownership",
        )),
        "@handle" => Some((
            "@handle handler_expr expr",
            "Installs an effect handler around a computation.",
            "Squid Spec §10 — Effects & Handlers",
        )),

        // --- Operators & Sigils ---
        ":=" => Some((
            "target := expr  |  (a, b) := (x, y)",
            "Pure shadowing evolution / in-place update. Evolves an existing local binding, tuple of locals simultaneously (`(a, b) := (b, a)`), array slot (`arr[i] := v`), or record field in place when uniquely owned. Arithmetic/bitwise updates also support compound assignment (`+=`, `-=`, `*=`, `/=`, `%=`, `&=`, `|=`, `^=`, `<<=`, `>>=`).",
            "Squid Spec §1, §3.5, §9.2 — In-Place Evolution",
        )),
        "+=" | "-=" | "*=" | "/=" | "%=" | "&=" | "|=" | "^=" | "<<=" | ">>=" => Some((
            "place <op>= expr  ≡  place := self <op> expr",
            "Compound shadowing assignment (`+=`, `-=`, `*=`, `/=`, `%=`, `&=`, `|=`, `^=`, `<<=`, `>>=`). Evolves a local binding, field path, or uniquely owned array slot in place using its previous value (`self`).",
            "Squid Spec §3.5, §9.2 — Compound Assignment",
        )),
        "=>" => Some((
            "params => body  |  pattern => arm",
            "Separates a function header, `case` pattern, or `handler` operation from its body expression or indented suite.",
            "Squid Spec §3.5 — Punctuation",
        )),
        "->" => Some((
            "(a: T) -> (b: U)  |  T -> U",
            "Curried parameter separator in function declarations, or function type arrow (`A -> B`).",
            "Squid Spec §3.5, §5.1 — Functions",
        )),
        "<-" => Some((
            "use x <- Effect.op arg  |  #[expr | x <- xs]  |  [expr | x <- xs]",
            "Binds the result of an effectful operation sequentially in a `use` statement, or introduces a generator in an array/packed/seq or lazy bare `[...]` stream comprehension.",
            "Squid Spec §3.5, §8.2 — Punctuation",
        )),
        "<~" => Some((
            "use x <~ expr  |  use <~ expr",
            "Registers a deferred independent `use` binding in the current batch. Sibling `<~` items may not reference each other (`DEPENDENT_LAZY_USE`) and resolve together at the first demand barrier (first read of a pending binding, strict `use <-`, rebind, or control-flow boundary): pure non-allocating batches dispatch across CPU threads via `squid:par`, `Sys`-backed effects batch into one concurrent `SSYS1` `OP_BATCH` round-trip, and local/stateful handlers fall back to deterministic source order.",
            "Squid Spec §3.5, §10 — Deferred Independent Use Batches",
        )),
        "|>" => Some((
            "x |> f  ≡  f x",
            "Forward pipe operator (precedence 5, left-associative). Passes the left value as the argument to the right function.",
            "Squid Spec §8 — Operators",
        )),
        "<|" => Some((
            "f <| x  ≡  f x",
            "Backward application operator (precedence 5).",
            "Squid Spec §8 — Operators",
        )),
        ".." => Some((
            "start..end",
            "Half-open integer range (`start <= i < end`) used in `for i in start..end:`, comprehensions, slices (`&xs[a..b]`), and domain types (`0..4096`).",
            "Squid Spec §3.5 — Ranges",
        )),
        "..=" => Some((
            "start..=end",
            "Closed inclusive range (`start <= i <= end`) used in domain types (`0..=255`, `'a'..='z'`), `case` patterns, and loops.",
            "Squid Spec §3.5 — Ranges",
        )),
        "..<" => Some((
            "start..<end",
            "Explicit half-open exclusive range (`start <= i < end`) used in `for` loops, slices, and domain types.",
            "Squid Spec §3.5 — Ranges",
        )),
        "..." => Some((
            "[first, ...rest]  |  [first, ..., last]  |  #[a, ...xs]",
            "Spread in collection literals (`#[...]`, `%[...]`, `~[...]`) and rest binder in `[...]` destructuring patterns. Named `...rest` binds a borrowed `&[T]` view on `#[T]`/`#[n; T]`/`&[T]`/`*#[T]` and a CoW `~[T]` slice on `~[T]`/`*~[T]`; `%[T]`/`*%[T]` allow anonymous `...` or `..._` only.",
            "Squid Spec §3.5, §7 — Spread & Rest",
        )),
        "#[" => Some((
            "#[a, b, c]  |  #[expr | x <- xs]  |  #[T]  |  #[n; T]",
            "Dynamic contiguous owned array literal, comprehension, or type (`Array T` / fixed-length `#[n; T]`).",
            "Squid Spec §3.5 — Arrays",
        )),
        "%[" => Some((
            "%[a, b]  |  %[expr | x <- xs]  |  %[T]",
            "Packed sequential storage (`Packed T`): SoA record columns and split-stream sums.",
            "Squid Guide — Packed Storage",
        )),
        "~[" => Some((
            "~[a, b]  |  ~[expr | x <- xs]  |  ~[T]",
            "Reversible 16-way SIMD-RRB sequence (`Seq T`) with constant-time reverse and copy.",
            "Squid Guide — Sequences",
        )),
        "&[" => Some((
            "&[T]",
            "Borrowed read-only slice view type (`View T`).",
            "Squid Spec §9 — Views",
        )),
        "@[" => Some((
            "@[tag_expr]  |  @[inline]  |  @[cold]  |  @[noinline]",
            "Attaches a typed compile-time reflection tag to a record field/declaration (inspectable via `#fields`), or a compiler attribute (`@[inline]`, `@[cold]`, `@[noinline]`, preserved through `squidc` and `wasm-opt`).",
            "Squid Spec §3.5, §8.2, §12 — Expression Tags & Attributes",
        )),
        "$" => Some((
            "$Constructor [payload]",
            "Nominal data constructor prefix in expressions and patterns (e.g. `$Just 1`, `$Nothing`, `$Point { x: 1, y: 2 }`). Must touch the PascalCase constructor name.",
            "Squid Spec §3.5, §3.6 — Constructors",
        )),
        "==" => Some((
            "(==): a -> a -> Bool",
            "Value equality operator (precedence 30).",
            "Squid Spec §8 — Operators",
        )),
        "!=" => Some((
            "(!=): a -> a -> Bool",
            "Value inequality operator (precedence 30).",
            "Squid Spec §8 — Operators",
        )),
        "<=" | ">=" | "<" | ">" => Some((
            "Comparison operator (precedence 30)",
            "Ordered comparison operator returning `Bool` (precedence 30).",
            "Squid Spec §8 — Operators",
        )),
        "+" | "-" => Some((
            "Additive operator (precedence 60)",
            "Wrapping integer or IEEE-754 float addition/subtraction (precedence 60). Integers and floats do not implicitly coerce.",
            "Squid Spec §1, §8 — Operators",
        )),
        "*" => Some((
            "a * b  |  *T",
            "Multiplication operator (precedence 70), or frozen shared handle type prefix `*T` when touching a type.",
            "Squid Spec §3.5, §8 — Operators & Frozen Types",
        )),
        "/" | "%" => Some((
            "Multiplicative operator (precedence 70)",
            "Division or remainder operator (precedence 70). Integer division/remainder by zero traps.",
            "Squid Spec §8 — Operators",
        )),
        "**" => Some((
            "(**): exponentiation (precedence 75)",
            "Exponentiation operator (precedence 75).",
            "Squid Spec §8 — Operators",
        )),
        "<<" | ">>" => Some((
            "Bitwise shift operator (precedence 55)",
            "Bitwise left/right shift operator (precedence 55). Accepts either a same-width shift count or a `U32` shift count across every integer type.",
            "Squid Spec §8 — Operators",
        )),
        "&" => Some((
            "a & b  |  &xs[a..b]",
            "Bitwise AND operator (precedence 50), or borrowed view slice prefix `&xs[start..end]`.",
            "Squid Spec §3.5, §8 — Operators",
        )),
        "^" => Some((
            "a ^ b  |  ^name",
            "Bitwise XOR operator (precedence 45), or pinned-value pattern `^name` matching an existing binding's value.",
            "Squid Spec §3.5, §8 — Operators & Patterns",
        )),
        "|" => Some((
            "a | b  |  $A | $B  |  #[e | x <- xs]",
            "Bitwise OR (precedence 40), data variant separator, pattern alternative, or comprehension generator separator.",
            "Squid Spec §3.5 — Punctuation",
        )),
        "!" => Some((
            "!{ Effect1, Effect2 }",
            "Closed algebraic effect set annotation on a function signature.",
            "Squid Spec §3.5, §10 — Effects",
        )),
        _ => None,
    }
}

/// Curated list of Squid compiler intrinsics for `@` completion and hover.
pub const INTRINSIC_DOCS: &[(&str, &str, &str)] = &[
    ("@hole", "@hole", "Explicit typed hole placeholder reporting expected type and visible bindings."),
    ("@panic", "@panic (msg: Text): Never", "Immediately traps the guest invocation with `msg`."),
    ("@todo", "@todo: Never", "Placeholder that traps if reached and emits a lint warning."),
    ("@copy", "@copy value", "Creates an independent owned copy."),
    ("@freeze", "@freeze (value: own T): *T", "Consumes the owner and makes its value immutable and shareable without copying. Frozen closures (`*(A -> B)`) participate in whole-program lambda-set specialization."),
    ("@spark", "@spark #[expr | i <- 0..n]", "Vectorizes a pure array comprehension."),
    ("@par_spark", "@par_spark #[expr | i <- 0..n]", "Runs a deterministic parallel array comprehension."),
    ("@par_reduce", "@par_reduce init combine #[expr | i <- 0..n]", "Runs a deterministic parallel map-reduce."),
    ("@handle", "@handle handler expr", "Installs an effect handler around an expression."),
    ("@array.fill", "@array.fill (count: U32) (val: a): #[a]", "Allocates an array of `count` copies of `val`."),
    ("@array.generate", "@array.generate (count: U32) (f: U32 -> a): #[a]", "Allocates an array by calling `f i` for `0..count`."),
    ("@array.concat", "@array.concat (a: #[t]) (b: #[t]): #[t]", "Concatenates two arrays into a new owned array."),
    ("@array.set", "@array.set (xs: own #[t]) (i: U32) (v: t): #[t]", "Sets element `i` in an owned array."),
    ("@storage.push", "@storage.push (xs: own #[t]) (v: t): #[t]", "Appends `v` to owned storage in place."),
    ("@storage.pop", "@storage.pop (xs: own #[t]): (#[t], Maybe t)", "Pops the last element from owned storage."),
    ("@storage.truncate", "@storage.truncate (xs: own #[t]) (len: U32): #[t]", "Truncates owned storage to `len` in place."),
    ("@storage.reserve", "@storage.reserve (xs: own #[t]) (cap: U32): #[t]", "Reserves capacity on owned storage in place."),
    ("@u32.to_f32", "@u32.to_f32 (x: U32): F32", "Converts a `U32` to `F32`."),
    ("@f32.to_u32", "@f32.to_u32 (x: F32): U32", "Converts an `F32` to `U32` (truncating toward zero)."),
    ("@u32.to_u64", "@u32.to_u64 (x: U32): U64", "Zero-extends a `U32` to `U64`."),
    ("@u64.to_u32", "@u64.to_u32 (x: U64): U32", "Truncates a `U64` to `U32`."),
];

pub fn lookup_intrinsic_doc(name: &str) -> Option<(&'static str, &'static str, &'static str)> {
    INTRINSIC_DOCS
        .iter()
        .find(|(k, _, _)| *k == name)
        .map(|(_, sig, desc)| (*sig, *desc, "Squid Intrinsics"))
}

pub fn format_spec_hover(sig: &str, desc: &str, section: &str) -> String {
    format!("```squid\n{sig}\n```\n\n{desc}\n\n*{section}*")
}

#[cfg(test)]
mod tests {
    use super::lookup_spec_doc;

    #[test]
    fn lazy_use_hover_doc_present() {
        let (sig, desc, _) = lookup_spec_doc("<~").expect("expected hover doc for `<~`");
        assert!(sig.contains("<~"));
        assert!(desc.contains("DEPENDENT_LAZY_USE") && desc.contains("OP_BATCH"));
        let (use_sig, _, _) = lookup_spec_doc("use").expect("expected hover doc for `use`");
        assert!(use_sig.contains("<~"));
    }

    #[test]
    fn compound_assignment_hover_docs_present() {
        for op in ["+=", "-=", "*=", "/=", "%=", "&=", "|=", "^=", "<<=", ">>="] {
            let (sig, desc, _) = lookup_spec_doc(op).expect("expected hover doc for compound op");
            assert!(sig.contains("<op>="));
            assert!(desc.contains("self"));
        }
    }
}
