# Squid vNext Compiler Architecture & Pruning Roadmap

This roadmap records the design proposed on 21 November 2026. Its [source inventory and pruning estimates](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/docs/compiler/VNEXT_ROADMAP.md#1-where-the-71k-lines-actually-go-today) apply to that revision. The current [language specification](../language/spec.md) and [compiler handoff](../../CONTINUE.md) describe the supported features and qualification status.

## 3. Phase 2 — vNext Frontend, Type Checker & Linearity (`parse/` + `check/`)

With the dead weight gone, build the small, fast vNext semantic pipeline:

1. **Parse-only module interfaces (`parse/` + `reuse/`):**
   - Because every top-level `func`, `const`, `let`, and `type` writes its full
     signature, a module's public interface is extracted immediately after
     parsing—**zero cross-module HM inference**, unlocking maximum parallelism
     across modules.
   - Add syntax for `#[T]`, `#[+T]`, `#[~T]`, `#[n; T]`, `*T`, `*(A -> B)`,
     `fork x:`, `with Effect = { ... }:`, `return use`, `#for` / `#if` over
     `#fields` / `#variants`, and `val.(field)`.
2. **Closed effect sets (delete row unification in `check/effects.goose`):**
   - Represent effects as a compact sorted set / bitset of concrete `EffectId`s.
   - Remove row variables (`| e`), row-tail unification, and open-row cloning.
   - Downward 2A callbacks propagate their concrete effects directly when
     templated; `with Effect = { ... }:` subtracts `Effect` and adds any outer
     effects performed by the handler body.
3. **2A/2B callable checking:**
   - Classify every callable expression as:
     - **Capture-free** -> assignable to `A -> B` (4B fn ptr) or templated.
     - **Capturing / partial app (2A)** -> downward-only (templated at call
       site); error if stored in data or returned without `freeze`.
     - **Frozen closure `*(A -> B)` (2B)** -> created by `freeze (...)`; verify
       every captured binding is inline or `*T` (reject borrowed/linear captures).
4. **Local linearity, `#[n; T]` lengths & `fork` (`check/uniqueness.goose`):**
   - Shrink `uniqueness.goose` (currently 2,962 LOC) by removing `lent`, `=`,
     and escaping-closure capture graphs.
   - Add **disjoint path linearity** on record fields (`world.pos` vs
     `world.vel`), **typestate shadowing** (`seal`, `freeze`), and **scoped
     `with` handler exclusive ownership** of shadowed outer locals.
   - Add **`#[n; T]` length-variable unification** (equal-length proof across
     fields and parameters; lockstep `n -> n + 1` check on record construction)
     and index-validity tracking (`#[T]` / `#[+T]` preserve checked indices;
     `#[~T]` invalidates indices after shrink).
   - Add **`fork x:` checking** (verify `x` is linear on entry, does not escape
     the `fork` return value, and no `Foreign` effect runs inside `fork`).
5. **Typed `#for` / `#if` unrolling:**
   - Lower `#for field in #fields t:` and `#variants t` during monomorphization
     for each concrete `T`, resolving `val.(field)` and `@[...]` tag queries
     directly into typed Core nodes—zero AST macros or `#quote` runtime.

---

## 4. Phase 3 — Direct Wasm Backend (`direct/`)

`direct/` is already lean (~10k LOC) and maps cleanly onto vNext:

1. **2A Templated Callables & Lambda-Set Specialization (`direct/lambda_sets.goose`, `direct/function_lambda_sets.goose`, `direct/function_calls.goose`):**
   - Specialize/inline downward partial applications and capturing lambdas into
     direct Wasm loops—zero closure heap allocations, zero `call_indirect`.
   - Whole-program lambda-set specialization ([LAMBDA_SETS.md](LAMBDA_SETS.md))
     extends devirtualization across module constants, function-bearing
     records/tuples (`Codec`, `Reducer`), arrays, `if`/`case` joins, `@freeze`
     closures, and polymorphic higher-order functions (singleton direct
     calls/inlines, type-filtered monomorphizations, and `2..=8`
     defunctionalized dispatch).
2. **2B Frozen Closures & `*T` Runtime (`direct/runtime.goose`, `direct/function_storage.goose`):**
   - `A -> B` emits a single `i32` Wasm table index.
   - `*(A -> B)` emits a 2-word `(fn_idx: i32, env_ptr: i32)` fat pointer using
     the same `*T` immutable allocator as `*#[T]`.
   - Linear `#[T]` / `#[+T]` / `#[~T]` pay **0% refcounting**; only `*T`
     participates in shared lifetime tracking (refcount-on-`*T`-only or region).
3. **Speculative `fork x:` Undo Journal (`direct/function_control.goose`):**
   - Maintain a compact scratch undo stack of `(addr: i32, old_word: i32)` pairs
     plus saved array lengths for `#[+T]` / `#[~T]`.
   - Inside `fork`, array stores emit a 2-instruction log push before writing in
     place. On `fork` exit, a tight reverse loop restores overwritten words and
     rewinds array lengths / scratch marks in `O(edits)`.
4. **Bounds-Check Elimination & FBIP Reuse (`direct/function_data.goose`):**
   - Emit zero bounds checks for `a[i]` / `b[i]` when `i` is bounded by `n` and
     both arrays share `#[n; T]` (or for checked indices on `#[T]` / `#[+T]`).
   - On `:=` of a linear sum-type value whose RHS constructs a same-size
     variant, overwrite payload words in place without reallocating.
5. **Scoped `with` Handlers (`direct/function_effects.goose`):**
   - Lower inline `with Effect = { ... }:` to stack-framed handler slots
     pointing directly at the enclosing function's shadowed locals—zero heap
     allocation.

---

## 5. Phase 4 — Hitting 50k–1M LOC/s and <100ms Retained Edits

Why the pruned architecture hits the compile-speed goals naturally:

1. **Parse-only module boundaries:** Editing a function body in module `M`
   re-parses and re-checks **only `M`** (no downstream re-check unless `M`'s
   written public signature changed).
2. **Tiny interface packets:** Shrinking `reuse/dependency_payload.goose` from
   7,957 LOC by ~75% eliminates the 67+ MB worker reply serialization bottleneck
   recorded in [CONTINUE.md](../../CONTINUE.md).
3. **Per-body Wasm replay:** Build on the existing retained-backend one-body
   replay (already measured at **12.7 ms** for a Gdev simulation edit!) once
   module interfaces and closed call/effect keys are small and stable.
4. **No global constraint/row/lifetime solver:** Checking becomes a single
   predictable linear pass per function body, scaling linearly with LOC.

---

## 6. Recommended Execution Order

Keep tests and `Gdev` / `Ink` green at clear checkpoints rather than breaking
the world all at once:

1. **Checkpoint 1 (Zero-risk prune):** Execute **Batch 1A** (delete the 6
   zero-use academic subsystems in `check/`), regenerate `support/` adapters,
   verify `just test` and the Gdev frame. Expect immediate
   compile-time & binary-size drop.
2. **Checkpoint 2 (Backend & legacy cleanup):** Retire counted backend (task
   120), delete `List`/`@cursor`/`@requests`/`monad`/custom fixities, and finish
   migrating remaining Gdev `=` sites so `=` and `lent` can be deleted.
3. **Checkpoint 3 (Traits, closed effects & 2A/2B callables):** Switch to
   nominal trait records (deleting `eval/` & Batch 1B), drop `! {| e}` row
   variables, enforce 2A downward templating + `A -> B` / `*(A -> B)`, and
   enable scoped `with` shadowing handlers.
4. **Checkpoint 4 (vNext symbols & superpowers):** Land `#[T]` / `#[+T]` /
   `#[~T]` / `#[n; T]`, `*T` (`freeze` / `seal`), `fork x:` undo journal, and
   typed `#for` / `#if` over `#fields` / `#variants` (then delete the 202
   hand-written codecs in `Ink` & `Gdev`!).
5. **Checkpoint 5 (Throughput gate):** Collapse `reuse/dependency_payload.goose`
   to the slim vNext IR, wire per-body Wasm replay into the production session,
   and benchmark cold builds + retained edits against the **<1s / <100ms / 1–2 MB**
   targets.
