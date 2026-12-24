# Revision 6 conformance

[The specification](../../docs/language/spec.md) defines the language target.
[The guide](../../docs/language/guide.md) describes the current compiler.
The examples here check a subset of the rules affected by Revision 6.
Each test name starts with its section number.

## Run the examples

The full compiler gate runs these tests against the release compiler.
For a focused run from the repository root, use Node 24 and the development
compiler.

```sh
python3 scripts/build_compiler.py --dev
export SQUIDC_BIN="$PWD/compiler-goose/build/squidc-goose-dev"
node --test 'tests/spec/*.test.mjs'
```

The runner compiles each example in its own temporary directory. It compares
the first diagnostic for an invalid program or runs each export in fresh
Wasm instances for inputs 0, 1, 2, 3 and 7. A zero-argument export ignores the
extra input. Parallel dispatch runs synchronously. These checks cover guest
values and static rejection. They make no throughput or allocation claims.

In `example(name, source, expected, observed)`, a number denotes a constant
result, an array lists the five results and an object describes multiple
exports. A string expects a specific diagnostic and no module. The `emit`
stage counts, because a rule about a caller's type is decided there, while
the generic function is specialized.
`staticError` is reserved for a new rule without an assigned diagnostic.

The optional fourth argument records an exact known difference. The test
still runs. Only that outcome is marked TODO. A different result, compiler
crash, timeout or Wasm trap fails the gate. When a fix lands, review the new
outcome, specify the diagnostic code if needed and remove the observation in
the same change. To see all differences as failures, run the strict check.

```sh
SQUID_SPEC_STRICT=1 node --test 'tests/spec/*.test.mjs'
```

## Baseline and migration

At [e90b986](https://github.com/mewhhaha/squid-lang/commit/e90b98690c47f7741b6d26567c111aa4531deae2)
the development compiler matched 89 of 113 examples. The 24 remaining
examples include both existing inconsistencies and proposed changes.
Several exercise the same rule. The table counts the differences that are
left, and includes examples added since.

| Examples | Differences | Migration |
| --- | ---: | --- |
| [Calls and grouping](syntax.test.mjs) | 0 | Parenthesize negative arguments and preserve the receiver when wrapping a chain. |
| [Bindings](bindings.test.mjs) | 0 | Use `:=` to evolve a visible name. Choose a fresh name when both values must remain visible. The compiler still lets `for`, `case` arms, `use`, handlers and comprehension generators reuse a visible name. |
| [Ownership](ownership.test.mjs) | 1 | Follow a borrowed element through an inferred `at`. |
| [Control flow](control.test.mjs) | 4 | Implement per-field results before migrating builder bodies. |
| [Effects](effects.test.mjs) | 0 | Mark residual calls with `use`. |

### Inferred receivers

```squid
func edit x => x.replace 0 42u32
io run (n: U32): U32 =>
  let x = #[n]
  let y = edit x
  return 100 * (x.at 0) + (y.at 0)
```

The baseline returned 4242 at input 7, because the caller observed a write
through its old name. All three forms now report `own_argument`: this one,
the equivalent qualified call and a typed borrower. The inferred form
reports it at the method, once a call settles the receiver's type.
Write `func edit (x: own _) => x.replace 0 42u32` and use `edit x.copy` to
keep the input. This yields 742. Use `x := edit self` if only the successor
is needed.

Two inferred forms still slip through. In the first, the receiver is what
another function or method returned, and that result is or contains the
parameter. An example is `func edit x => (x.at 0).push 9u32`. In the second, a
part of the parameter goes to an untyped `own` parameter, as in `eat r.items`
with `func eat (own v) => v.push 1u32`. The typed versions are rejected.

### Result scopes

Resolve the old destination before changing a value-bearing `break`.
A plain `break` still leaves a loop. A block result uses `return value`.
The [tuple builders in consume.all](../../std/consume.sq) still require
`break value` on this compiler. Switching them before the compiler supports
per-field returns would break the standard library.

A record builder has the same gap, and no example covers it because the
baseline emits an invalid module: `return #for field in #fields t:` with
`return r.(field) + 1` in its body. Add one with the per-field results.

## Optional syntax experiments

These are separate from Revision 6 and the normal gate. Run
`node --test tests/spec/experiments.mjs` to compare them with the values
of their expansions. All three are expected to fail parsing on the baseline.

**X-1 · Match a returned value while keeping the next owner**

```squid
(q, let $Just value) := self.pop_front else: break
```

The proposed expansion evaluates the call once and installs the successor
before trying the pattern. Failure keeps the updated queue.

```squid
(q, let popped) := self.pop_front
let $Just value = popped else: break
```

**X-2 · Defer destructuring until a batch resolves**

```squid
use (x, y) <~ pair n
use (u, v) <~ pair (n + 10)
```

The proposed expansion binds both raw results before either is unpacked.
The adapter runs in binding order. A sibling still cannot read a pending
component.

```squid
use first <~ pair n
use second <~ pair (n + 10)
let (x, y) = first
let (u, v) = second
```
