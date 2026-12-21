---
name: squid
description: Write, check, optimize, and debug Squid vNext code cleanly on the first try using current syntax, ownership rules, algebraic effects, and CLI tooling.
---

# Writing Squid vNext Code

Read [CHEATSHEET.md](../../CHEATSHEET.md) for the condensed one-page syntax table (`squid guide --cheatsheet`), [IDIOMS.md](../../IDIOMS.md) for idiomatic collection, ownership, SIMD, and effect patterns (`squid guide --idioms`, or `squid guide <topic>`), [skills/squid-diagnostics/SKILL.md](../squid-diagnostics/SKILL.md) whenever `squid check` or `squid build` reports a diagnostic `[CODE]`, and [skills/agent-loops/SKILL.md](../agent-loops/SKILL.md) for the structured `--json` / quick-fix / trap / Stage-0 agent verification workflow.

## Core Mental Model

1. **Pure-by-default functional language with zero-GC in-place ownership.**
   - There is no garbage collector and no Rust `'a` lifetime syntax.
   - Owned arrays (`#[T]` / `Array T`) update in place via pure shadowing `:=` (`xs[i] := ...`, `xs := self.push v`, `xs := self.store_u8x16 i v`) whenever the compiler statically proves unique ownership; multiple locals can be updated simultaneously via tuple destructuring rebinding `(a, b) := (b, a)`.
2. **Indentation-sensitive grammar (no `{ ... }` statement blocks).**
   - Functions use `func name (a: T) -> (b: U): R =>` followed by either a single expression (implicit return) or an indented suite with explicit `return`.
   - `->` separates curried parameters; `:` before `=>` introduces the return type.
   - Algebraic data types always use `type Name is data = $Ctor1 T | $Ctor2`, and every constructor reference/pattern starts with `$`.
   - Control flow supports `if cond:` / `if let pat = expr:` / `else if cond:` / `else let pat = expr:` / `else:` (with inline single-line clauses like `if n == 0: return 0`), `for` and `while` loops, optional loop labels (`for[lbl]`, `while[lbl]`), targeted `break[lbl]` / `continue[lbl]`, and `return[func_name] value` / `return[do] value`.
3. **Strict explicitness.**
   - Collection literals use `#[1, 2, 3]`, `%[...]`, `~[...]` (never bare `[1, 2, 3]`); bare `[expr | x <- xs, guard]` is a lazy zero-allocation stream comprehension (`std/iter.Stream`), and bare `[...]` in patterns destructures `#[T]` (`#[n; T]`, `&[T]`, `*#[T]`), `%[T]`, and `~[T]` (`...rest` binds `&[T]` on arrays, CoW `~[T]` on `~[T]`, and anonymous `...` only on `%[T]`).
   - Boolean operators are `and`, `or`, `not` (`true` / `false`).
   - No implicit `U32` / `F32` numeric conversions (`@u32.to_f32`, `@f32.to_u32`); all integer widths support `.trailing_zeros`/`.leading_zeros`/`.count_ones` and mixed-width shifts (`x << shift_u32` / `x >> shift_u32`).
   - Array length is `.length` (not `.len`).

## Ownership Recipe

- **Read-only parameter (default):** `func sum (xs: #[U32]): U32 => ...` — borrows `xs` with zero copies; caller keeps ownership.
- **Update-and-return parameter:** `func push_one (xs: own #[U32]) -> (v: U32): #[U32] =>` — caller moves `xs` in, callee updates in place with `xs := self.push v` (or `return @storage.push xs v` / `xs[i] := ...`), and returns `xs` zero-copy.
- **Need to keep the old value after moving or before updating a binding:** call `.copy` explicitly (`let snap = xs.copy` or `consume xs.copy`).
- **Share read-only in O(1):** `let shared: *#[U32] = @freeze xs`.
- **Choose the right collection:** `#[T]` for random access / `@spark` SIMD, `#[N; T]` / `@array.fill N v` for zero-runtime fixed/static `.bss` arrays (including `&CONST[..]` zero-copy `.rodata` views, local `&work[..]` views, flat records/structs, tuple returns from `@[inline]` helpers, and domain-typed index tables like `#[256; 0..4096]`), `%[T]` for append-and-scan SoA records or split-stream sums, `~[T]` for O(1) reverse/copy and O(log16 m) split/concat/front edits, and bare `[expr | x <- xs]` for zero-allocation lazy push streams. Use `--report-alloc` to inspect storage placement.
- **Explicit SIMD (`std/simd`) & method loads/stores:** use `simd.u8x16 #[...]` / `simd.u16x8 #[...]` / `simd.i16x8 #[...]` and constant `*_splat` for `v128.const` tables (preserved zero-spill across `@[inline]` returns), `u8_*`/`i8_*`/`u16_*` bitwise/comparisons/predicates (`i8_lt`/`gt`/`le`/`ge`, `i8_any_*`)/`extract`/slides (`u8_slide_right_{1,2,4,8}`, `u8_slide_left_{1,2,4,8}`)/`(u8_shr k x) & mask` fusion/`i32_dot_i16`/`u32_extadd_pairwise_u16`, `while n - i >= 16:` / `while ck + 64 <= p:` / `if p <= CONST:` for bounds-check-free loops, `simd.u8x16_slice_u64`/`u32`, `bytes.write_u32_le`/`write_u64_le`, and method-style `buf.load_u8x16`/`buf := self.store_u8x16`/`load_u32_le`/`store_u32_le`/`load_u64_le`/`store_u64_le` on `Array`/`View`/`SizedArray`. Mark cold fallback helpers `@[cold]` or `@[noinline]` (preserved through `--wasm-opt=O4`).
- **Templates, composition & propagation:** use `$"..."` for symmetric interpolation/pattern matching, `do try:` (`use v <- fallible`) for zero-overhead `Maybe`/`Result` early return, `>>>`/`<<<` and operator sections (`(+ 1)`, `(== ',')`), and backtick infix (``x `F32.min` y``) at precedence `80`.

## Effects Recipe

- Declare with `type Eff is effect = { op: In -> Out }`.
- Invoke sequential operations with `use res <- Eff.op arg` (never `let res = Eff.op arg`).
- Batch independent operations or pure work with `use res <~ expr` (`use <~ expr`): sibling `<~` items cannot depend on each other (`DEPENDENT_LAZY_USE`) and resolve together at the first demand barrier (multi-core via `squid:par` for pure non-allocating batches, concurrent `SSYS1` `OP_BATCH` for host `Sys` effects including `do try:`, or deterministic source-order fallback for local/stateful handlers).
- Declare `const h: Eff = handler:` with indented `func op arg => ...` operations. Install it with `(eff.handle h).run value` or compose handlers with `layer h1 h2`.
- For a transformed result, use `handler run:` and start `try:` with `use value <- run ()`. Optional `catch error:` recovers typed aborts. Optional `finally:` returns Unit and must handle its own aborts.
- To consume an owned seed once, declare a local handler with `let` and immediately end the function with `return use @handle h body`.

## Callables & Specialization

- Whole-program lambda-set specialization (LSS) devirtualizes module-`const` partial applications, function-bearing records/tuples (`Codec`, `Consumer`, policy structs), `@freeze` closures, small `if`/`case` joins, function arrays (`2..=8`), and polymorphic HOFs into direct calls/inlines or compact branch chains with zero `call_indirect`.
- Prefer flat curried `func a -> b -> c =>` over deeply nested `func a => func b =>` closures so captures stay within LSS's 4-capture specialization cap.

## Fast Verification Loop

```sh
squid check path/to/file.sq
squid build path/to/file.sq build/out.wasm [--wasm-opt[=O2|O3|O4|Os|Oz|none]] [--wasi] [--report-alloc]
squid guide --cheatsheet
squid guide --idioms
squid guide --list
squid explain <CODE>
```

For machine-readable JSON diagnostics (editor/tooling integration), append `--json`.
