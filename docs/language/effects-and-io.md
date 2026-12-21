# Effects, descriptors, and controlled IO

## Compiler boundary

Compiler primitives are general language/machine operations: numeric operations,
panic, generic effect installation/reflection, scoped state, and typed foreign
calls through explicit callbacks; checked memory operations remain future work.
There are no `@ecs.*`, `@window.*`, `@render.*`, `@input.*`, or `@asset.*`
primitives.

ECS registration, storage, entity lifecycle, queries, scheduling, and render
packet formats belong in Squid libraries. Source wrappers around compiler domain
hooks would not satisfy this boundary.

## Generic effects

```squid
type Reader a is effect = { ask: Unit -> a }

func read_twice (): U32 ! { Reader U32 } =>
  use left <- Reader.ask U32 ()
  use right <- Reader.ask U32 ()
  return left + right

const reader = @effect.provider (Reader.ask U32) (func () => 21)

func answer (): U32 => do reader:
  use value <- read_twice ()
  return value

const accesses = @effect.of read_twice
const reads_reader = @effect.has accesses (Reader.ask U32)
const effect_count = @effect.count accesses
```

An operation has a nominal module/declaration identity and a closed unary
signature. This is not a string-keyed runtime registry. Function types carry
latent effect rows, including inferred row variables in higher-order code.
Constructing an effectful function value is pure; calling it contributes the
latent effects.

A provider is an ordinary value tied to one operation. `do provider:` evaluates
it once, runs the suite in that scope, and removes only that operation's
requirement. Implementation effects propagate outward. Invoking a matching
provider runs its implementation in the outer scope, so forwarding to an older
provider does not recurse into itself. Escaping functions retain their effects
and do not capture the provider chain.

Monadic resolvers are also supported: `do try:` (and `do (monad Maybe):`)
applies `Maybe.try` / `Result.try` (using `return[do]` on failure) or
`Maybe.bind` for `use` and `return value` for the block's result (forwarding an
existing wrapper with `return $`). A failed bind skips the remaining block,
including later effects and loop iterations. The adapter is an ordinary prelude
function backed by a generic resolver protocol; user-defined data types can
provide their own `pure` and `bind` (or `.try`). It preserves unrelated effect
requirements. Nested plain `do:` blocks retain direct sequencing and
block-result rules.

## Deferred independent `use` batches (`<~`)

Use `use x <~ expr` (or `use <~ expr`) when consecutive steps are independent
and can be resolved together at the first demand barrier (first read of a
pending `<~` binding, a strict `use <-`, a rebind `:=`, or a control-flow
boundary):

- Sibling `<~` bindings are statically checked for independence
  (`DEPENDENT_LAZY_USE`), and intervening independent pure `let` statements stay
  ahead of the batch.
- Pure, non-allocating `<~` batches of `>= 2` items with plain-word results and
  shareable captures (`*T`, `&[T]`, scalars) dispatch concurrently across CPU
  threads via `"squid:par"."dispatch"`.
- Host-backed `Sys` batches (`Sys.call`, `sys_wire.call`, `with_sys`-handled
  `Fs`/`Net`/`Clock`/`Env`/`Stdio`/`Entropy`/`Crypto` operations, and thin
  monomorphic 1-effect wrappers like `fs.read_string` or `net.http_get`,
  including inside `do try:`) fuse into one concurrent `SSYS1` `OP_BATCH`
  (`0x0001`) round-trip executed across scoped threads on `SysHost`. Non-sys
  handlers (e.g. `with_memory_fs`) and custom `Sys` handlers that return
  `err_unsupported` for `OP_BATCH` fall back transparently.
- Local and stateful handlers fall back to deterministic source order.

Monadic loops call the selected type's `iterate initial step` member. Steps
return wrapped `$Continue state` or `$Done result` values of the prelude's
`Iteration state result` type. `Maybe` and `Result` implement this with ordinary
loops and constant call stack, preserving early returns, error propagation, and
callback effects. Custom monads supply `iterate` when they support loops; `pure`
and `bind` remain sufficient for blocks without loops.

## Returning a result from a handler

A handler can collect information while a computation runs. The following
handler starts a new counter for every installation. Its caller receives
both the answer and the number of messages.

```squid
type Log is effect = { write: U32 -> Unit }

const count: Log = handler run:
  let messages = 0u32
  func write _ => messages := self + 1
  try:
    use value <- run ()
    return (value, messages)

func work (): U32 ! { Log } =>
  use Log.write 5
  return 42

func report () => (work.handle count).run () // (42, 1)
```

With `handler:` and no `try`, the result passes through unchanged. Add
`catch error:` to recover an `abort error`, or `finally:` for cleanup on
either path. Cleanup must return Unit and handle its own aborts.
See [the wallet example](guide.md#a-handler-that-returns-a-result).

When a handler needs to consume an existing owned buffer, declare it with
`let` and install it immediately using `return use @handle name body`.
The compiler can then prove the buffer moves just once. See
[`log.with_consumer`](../../std/log.sq) for a consumer that owns its seed.

## Request handlers

Capture a Unit thunk with `@computation`, then handle its operations with a
request loop. Capturing does not run the thunk. Each operation clause can reply
with `yield`, finish the handler's enclosing `do` or function with
`return value` (or targeted `return[name] value`), or cancel and exit the
request loop with bare `break` / `break[label]`:

```squid
type Validate is effect = { check: U32 -> U32 }

func checked computation =>
  for request in @requests computation:
    case request of
      effect Validate.check value =>
        if value == 0: return 0
        yield value
      complete value =>
        return value

io answer (): U32 => checked (@computation (func () =>
  use left <- Validate.check 40
  use right <- Validate.check 2
  return left + right
))
```

The loop contains one `case` on its request binding, with distinct operation
clauses and exactly one `complete` clause. An operation's argument pattern and
`yield` value follow its declared signature. A generic operation must name its
closed instance, for example `effect (Reader.ask U32) () =>`.

`yield value` supplies the pending operation's result and ends that clause. The
computation proceeds to its next operation or completion without keeping a
recursive chain of handler callbacks. `return value` cancels the computation and
exits the nearest enclosing result scope; it skips the loop's suffix. Bare
`break` (or `break[label]`) cancels the computation and runs the suffix after
the target request loop. The `complete` clause receives the computation's final
value and must exit; it cannot yield. Clauses cannot fall through.

Rebinding an outer local with `:=` carries handler state to subsequent requests
and to the suffix after `break`, following ordinary loop rebinding rules.
Reusing a captured computation runs its thunk again and starts with fresh
handler state. Handlers also intercept operations invoked through helpers and
nested loops. Clause bodies run outside their request installation, so a call to
the same operation forwards to an outer handler or provider. Unmatched
operations and clause-body effects remain visible in the handler's type.

These forms are compiler syntax: `@computation`, `@requests`, `effect`,
`complete`, `yield`, `return`, and `break`. They do not require prelude request
constructors. The API permits one reply or cancellation per request; exposing or
invoking an arbitrary continuation remains outside this interface. See
[the executable example](../../examples/requests.sq) for cancellation and state.

## Scoped state

Ordinary providers return each operation result directly. A source-declared
effect family gives each concrete state type its own read/write operations:

```squid
type State a is effect = {
  get: Unit -> a
  set: a -> Unit
}

func advance initial =>
  let (next, previous) = do (@effect.state (State.get U32) (State.set U32) initial):
    use value <- State.get U32 ()
    use State.set U32 (value + 1)
    return value
  return (next, previous)
```

`State U32` names the concrete family instance; type application uses spaces
throughout the language. Generic libraries infer the same source-declared
operations from ordinary argument and result types, without naming the type
argument in each function body. A typed getter can connect a constructor or
function witness's result type to the operation's result type.

`@effect.state read write initial` checks that the distinct operations have
signatures `Unit -> S` and `S -> Unit`. Installing it creates fresh scoped state
and returns `(successor_state, body_result)`. Writes do not mutate the initial
value or earlier snapshots. Reusing a provider starts from its original value;
nested providers shadow the same operations and forward unrelated effects.
Closures use providers at their call site and never capture a state cell. State
resolvers work during bounded const evaluation and in the guest. This does not
add continuation/resumption semantics.

Generic libraries can let monomorphization select a family instance:

```squid
type State a is effect = {
  get: Unit -> a
  set: a -> Unit
}
type Counter is data = $Counter U32
const get = func (witness: p -> a) : a => State.get ()
const set = func value => State.set value

func advance () =>
  use counter <- get $Counter
  let $Counter value = counter
  return set ($Counter (value + 1))

func answer () =>
  let ($Counter next, _) = @effect.run State.get State.set ($Counter 41) advance
  return next
```

`State.get ()` and `State.set value` are ordinary effect calls. The compiler
infers their family arguments from the value argument and expected result type;
there are no get/set selector intrinsics. The `get` wrapper annotates its
witness as `p -> a` and its result as `a`, connecting a constructor's result to
the operation's result without invoking the constructor. An unused witness
without that annotation establishes no type relationship.

The same inference supports arbitrary operation signatures, composite arguments,
and curried families. Explicit arguments remain available, including shared free
annotation variables. Operations specialize to closed nominal identities before
const evaluation and Wasm emission, with no runtime type lookup.

`@effect.run` requires both operations to belong to one family, installs fresh
state, calls `action ()`, and returns `(successor, result)`. `@effect.reader`
and `@effect.writer` install custom implementations through ordinary provider
rules. These runner shortcuts require one plain family binder. Explicit
providers can handle composite and curried families. Explicit polymorphic
effect-row annotations such as `! {State a}` remain unsupported. Unhandled
effects remain visible in function types; pure annotations and const evaluation
reject unhandled calls.

In the sibling gdev checkout, `src/ecs.sq` implements the source ECS using
these operations. `insert_resource initial` and `register_component exemplar`
compose nested state and access closures in a const builder. Duplicate types,
including resource/component conflicts, fail during const evaluation.
`ecs.build` removes the registration schema and returns a simulation containing
initial state, scope and checkpoint closures. Component columns and their
snapshots are runtime values whose types come from registration; there is no
handwritten application World record or runtime type registry.

The gdev library's `get`, `previous`, `components`, `previous_components`,
column replacement and query functions require a unary constructor/function
witness; use `(func () => return Idle)` for a nullary constructor. Component
access requires `at entity action` or a query scope. Missing current components
trap; individual `previous` falls back to the current component when no snapshot
exists. Bulk `previous_components` preserves missing entries as `Nothing`, and
bulk access masks removed entities. Queries are explicit library calls; system
registration does not infer queries from a callback's effects.

## Compile-time descriptors

- `@effect.of named_function` returns an opaque EffectSet for a checked, closed
  function effect row. Open row variables are rejected.
- `@effect.descriptor Reader.ask` returns its nominal EffectDescriptor.
- `@effect.has effects Reader.ask` is convenient named-operation syntax;
  descriptor values can also be passed to generic const helpers.
- `@effect.count effects` counts distinct operations.
- `@effect.same left right` compares descriptors by nominal identity.

These values are usable in ordinary source functions during bounded const
evaluation. Only resulting runtime values, such as Bool/U32, cross into Wasm.
Descriptors do not expose table indices, addresses, or host authority.
Reflection dependencies invalidate inference/const caches when the reflected
interface changes. Runtime-reachable descriptor operations are a diagnostic.

## Controlled host IO

Host functions are passed explicitly to entry functions (`io` / `io const`), the
module's only exports. The boundary accepts one scalar or numeric-array callback
and returns a scalar or numeric array. For example:

```squid
io main (advance: U32 -> U32 ! {Foreign}): U32 ! {Foreign} =>
  use next <- advance 41
  return next
```

Run `just demo-host`; [the executable example](../../examples/host_io.sq) also
forwards a source operation through that callback. [Guest ABI](../host/guest-abi.md)
defines the manifest, value codecs, opaque references, lifetime and failure
rules. The compiler does not recognize `main`, `advance`, or any service name.

`Foreign` is a sealed, generic effect label, not an operation or authority
token. Source providers cannot remove it. Its descriptors are inspectable at
const time, but calling a foreign function is not. Closed function annotations
can also name source operations, as in `Unit -> U32 ! {Reader.ask}`.

Cross-boundary record bundles, Text/buffers and persistent world values still
need implementation. The executable
[Squid example](../../examples/host_capabilities.sq) uses the current scalar ABI
instead, constructing ordinary records of typed callbacks inside the guest.

Effect rows describe requirements. Capabilities grant authority. A source
declaration alone never opens a window, acquires a file handle, or creates a
Wasm import. A host-backed provider must originate from a capability supplied by
the trusted caller.

The host supplies a typed bundle of permitted services. Source can install a
provider from that bundle or pass a narrower capability to a subsystem. Host
handles/foreign closures must be unforgeable; ordinary integer values must not
turn into authority. There is no ambient global IO object or fallback for
unhandled effects. Pure providers remain constructible in source for tests.

Window, rendering, input, and filesystem effects will be declared by source
libraries and implemented through this generic foreign/capability boundary. The
compiler must not recognize those operation names. Reload must keep persistent
source state separate from transient host handles and reinstall explicit
capabilities for the replacement program.

Tuples, nominal data, immutable arrays, file imports, scoped state and generic
source libraries execute inside the guest. Numeric arrays cross the host
boundary as copied typed arrays, which gdev uses for transactional state and
render packets. The ECS itself is source code; the compiler implements general
state, effects, loops and specialization rather than domain operations.
