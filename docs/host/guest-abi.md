# Guest ABI: numeric arrays and explicit host capabilities

The data-stack backend emits ABI **8**, including modules with scalar-only
exports. Its manifest uses the function/constant layout described below for ABI
2, with the version byte changed to 8. Numeric arrays cross the boundary as
copied packets through `squid:allocate`/`squid:reset`; those functions do not own
application pools. Ordinary `Foreign` callbacks and JSPI remain supported. ABI 8
has no counted ownership hooks, resource adapters, cleanup schemas or language
tasks. Hosts reject a module that combines this version with those extensions.
Pen native metadata version 2 requires older packages to be rebuilt.

### ABI 8 invocation finish

An ABI 8 module can declare a single `squid:invocation` custom section with
the payload byte `1`. It then exports `squid:finish_invocation` with no
parameters and one WebAssembly `i32` result. Scalar-only modules can declare
the hook without exporting a packet arena. Existing ABI 8 modules without the
section or hook still load and reclaim a trapped invocation on the next entry.

A host calls the hook after the invocation returns and its result has been
copied out, or after the invocation traps. A suspended host callback is still
part of the active invocation. The hook releases temporary owners, rewinds
scratch and effect frames, and clears the guest's host callback references.
It leaves application pools and packet transport alone. The result counts
the temporary owners reclaimed by that call. Calling it again while idle
reclaims zero additional owners. The host resets the packet arena separately.

`squid:allocate` can move the packet arena when it grows. Returning an array
can publish the result at the start of the arena and overwrite an earlier
packet. Consume packet results before the next operation that can change the
arena. Keep state needed across invocations in a named guest owner, such as a
process's state.

During the compiler migration, ordinary programs can still emit earlier
profiles. The sections below document those existing profiles as well as the
shared scalar, packet and callback representation. Unconditional data-stack
dispatch and removal of the earlier profiles remain task 120.

This is the implemented host boundary. See
[the executable host example](../../examples/host_io.sq).

```squid
io const main = func (advance: U32 -> U32 ! {Foreign}) => return do:
  use next <- advance 41
  return next
```

The [execution host](../../tools/squid-host-goose/README.md) loads the Wasm
and marshals copied packets for CLI calls. See the [host tests](../../tools/squid-host-goose/test.py)
and [guest export fixtures](../../tests/cli/guest) for executable examples.

`main` and `advance` are ordinary names. `io` makes `main` a host entrypoint.
The entry module's `io`, `io const` and `io let` declarations are exactly the
module's exports. The host selects one and supplies its callable argument; there
is no implicit entrypoint, ambient registry, operation-name dispatcher, or
game-specific import. Declaring a source effect does not create host authority.
Providers can forward source operations into a supplied callback; their inferred
residual row still contains `Foreign`.

`Foreign` is one sealed compiler effect label, identified internally by the pair
`("squid:compiler", "Foreign")`. It is not a callable operation and cannot be
declared or discharged by a source provider. `! {Foreign}` annotates a
function's latent effect; acquiring the function value is pure. Calling it
requires `use` in a binding and is forbidden in const evaluation. Reflection is
inert: `@effect.descriptor Foreign` and `@effect.has (@effect.of main) Foreign`
expose requirements, never a callable or handle.

Closed row annotations also accept declared operation names, for example
`Unit -> U32 ! {Reader.ask}`. A suffix annotates the outermost arrow;
`U32 -> (U32 -> U32 ! {Foreign})` instead describes a pure function returning an
effectful function. Open rows are inferred in higher-order source code, not
written in this first annotation syntax.

## Values and Wasm signatures

Every export is an entry declaration and takes exactly one argument and returns
one value; an entry whose final type does not fit is a compile error
(`entry_type`, or `entry_let_type` for a runtime-initialized value). Arguments are scalars (`Unit`, `U8`, `U32`, `I32`, `U64`, `I64`, `Bool`, `F32`,
`F64`), numeric arrays (`Array U8`, `Array U32`, `Array I32`, `Array U64`,
`Array I64`, `Array F32`, `Array F64`), or a single scalar/numeric-array
callback with exactly the closed `Foreign` row. Results are scalars or numeric
arrays; exported constants remain scalars. Callback arguments/results use the
same scalar and numeric-array types. Pure callbacks, unknown/open rows, callback
results, algebraic values and bundles are not host ABI values.

| Squid type     | Adapter value                             | Wasm boundary representation  |
| ------------- | ----------------------------------------- | ----------------------------- |
| Unit          | `null`                                    | `i32`, canonical zero         |
| U8            | integer from 0 through 255                | `i32`, low 8 bits             |
| U32           | integer from 0 through 2³²−1              | `i32`, same 32 bits           |
| I32           | integer from −2³¹ through 2³¹−1           | `i32`, two's complement       |
| U64           | `bigint` from `0n` through `2n**64n - 1n` | `i64`, same 64 bits           |
| I64           | `bigint` from `-(2n**63n)` to `2n**63n-1` | `i64`, two's complement       |
| Bool          | `boolean`                                 | `i32`, canonical 0 or 1       |
| F32           | `number`, rounded with `Math.fround`      | `f32`; NaN/infinities allowed |
| F64           | `number` (IEEE-754 binary64)              | `f64`; NaN/infinities allowed |
| Array U8      | copied `Uint8Array`                       | `i32` array pointer           |
| Array U32     | copied `Uint32Array`                      | `i32` array pointer           |
| Array I32     | copied `Int32Array`                       | `i32` array pointer           |
| Array U64     | copied `BigUint64Array`                   | `i32` array pointer           |
| Array I64     | copied `BigInt64Array`                    | `i32` array pointer           |
| Array F32     | copied `Float32Array`                     | `i32` array pointer           |
| Array F64     | copied `Float64Array`                     | `i32` array pointer           |
| Host callback | opaque capability token                   | `externref`                   |

**Scalar `F32` JS host-boundary NaN contract:** Array packets copy raw 32-bit
IEEE-754 bits verbatim across Rust and JS/V8. Per the WebAssembly JS API
(`ToWebAssemblyValue`), JS↔Wasm scalar `f32` conversion preserves all finite
values, signed zeros, and infinities, while arbitrary implementation-defined
NaN bit patterns are not preserved across the JS scalar `f32` boundary (use
`U32` bit-words or array packets for portable bit-exact NaN transport across
JS).

Arguments and callback results are validated, not JS-coerced. U32 values
returned by Wasm are converted from signed i32 representation back to unsigned
numbers. Unit callbacks return `null`, not `undefined`. `guest.read(name)` reads
a scalar constant. The adapter does not expose the instance, arena or raw
callable refs.

Capability modules import only signature-specific adapters from `squid:host/1`:
`call_<parameter>_<result>`, with lowercase `unit`, `u8`, `u32`, `i32`, `u64`,
`i64`, `bool`, `f32`, `f64`, `array_u8`, `array_u32`, `array_i32`, `array_u64`,
`array_i64`, `array_f32`, or `array_f64`. Each import takes `(externref, value)`
and returns a value; array values are i32 pointers into the guest arena. For
example, `call_u32_f32` has Wasm signature `(externref, i32) -> f32`. Signatures
are deduplicated in first-export occurrence order. Scalar-only modules remain
import-free.

The wrapper creates an ordinary internal closure pointing to a signature stub.
Calls through source functions, closures, and providers use the usual internal
application ABI. No special foreign expression or domain operation enters the
IR. Direct function relocations account for imports; cached table slots and
symbolic function bodies do not acquire hard-coded import indices.

## Copied numeric arrays

```squid
const advance = func (positions: Array F32) => return @array.set positions 0 42.0
const packet = func (count: U32) => return @array.fill count 0.0
```

```ts
const positions = new Float32Array([1, 2, 3]);
const next = guest.call("advance", positions); // Float32Array([42, 2, 3])
// positions stays [1, 2, 3]; next owns separate storage.
```

The adapter copies numeric inputs into guest memory and copies results back into
fresh typed arrays before resetting the arena. Empty arrays are supported.
Pointers never escape through `Guest`; inputs, results, later calls and
replacement instances cannot alias each other's storage. A host can retain a
returned packet and supply it to a replacement guest after reload. Its schema
and compatibility are application responsibilities.

Only modules with array arguments/results (including callback signatures) export
`squid:memory`, `squid:allocate` and `squid:reset` for the adapter (`packets == true`).
Scalar-only `#process` modules still define internal linear memory without
exporting `squid:memory`/`squid:allocate`/`squid:reset` so existing ABI 8 strict
export checks continue to accept them. Allocation takes an i32 byte count and
returns an aligned i32 pointer from the module's transport bank (for host-to-guest
packets and callback replies without resetting the arena between callbacks).
The requested bytes start at zero. When allocation grows linear memory, the
runtime clears the part of the request in existing pages and uses WebAssembly's
zero initialization for the new pages. Moving a bank preserves its used prefix.
During a host call that returns an array, the first request for an answer of
64 KiB or more gets a block of the application heap instead, when the heap has
room. If the host returns that packet, the block becomes the array of the
program without a copy, and its room is free again when the program drops the
array. Otherwise the block is freed when the call returns, or at the next reset
after a failure. A request still has to fit what is left of the transport
budget, but such an answer does not use it up.
Reset takes an ignored i32 and retires all packets in the transport bank. The
runtime can keep the bank reserved for the next allocation. For modules with
`squid:kernels` or `squid:processes`, `numericPacketCapacity()` reports the exact
declared `transport_budget`; for ABI 8 modules without those optional sections,
it reports the compiler's nominal 2 MiB default (bounded at runtime by actual
memory growth and host limits). Arrays use a little-endian
U32 length followed by contiguous 32-bit words, with F32 values stored as
IEEE-754 bits. Modules with an arena also export `squid:allocation`, the raw
`(i32 bytes) -> i32 pointer` allocator used internally, for development tools to
instrument. This is not a host input allocation API: use `squid:allocate` to
publish ownership. The hook includes recycled arena requests and runtime
metadata; grouped allocations count their physical backing allocation, not each
logical object. Static data and allocations removed by optimization do not reach
it. Requested bytes exclude arena headers and size-class rounding; they measure
traffic, not live or peak memory. Normal execution adds no counters. Memory
grows on demand through the Wasm32 address space, subject to the engine's
available memory. Allocation overflow and failed growth trap. The adapter checks
typed-array kinds, lengths, aligned pointers and ranges; it acquires fresh
memory views after allocation and guest execution because either can grow
memory. It resets before preparing inputs and in `finally` after output copying,
including traps. Raw Wasm callers must implement the same lifetime.
Read a returned packet at the returned pointer. Its backing may be the
transport bank or invocation-local storage. Consume it before finishing the
invocation and resetting the bank.

## Versioned manifest

Exactly one custom section named `squid:abi` is required by the adapter. Its
payload is, in order:

1. Version: canonical unsigned LEB128 U32, currently `2`.
2. Function count: unsigned LEB128 U32. For each exported function: name,
   parameter type, result value type.
3. Constant count: unsigned LEB128 U32. For each exported constant: name, scalar
   type.

Names are a canonical unsigned LEB128 byte length followed by UTF-8 bytes,
without normalization or BOM stripping. Scalar type tags are one byte:
`0 = Unit`, `1 = U32`, `2 = Bool`, `3 = F32`, and ABI 8 extended scalar tags
`14 = U8`, `15 = I32`, `16 = U64`, `17 = I64`, `18 = F64`. A callback parameter
is tag `4` followed by its value parameter tag and value result tag. Numeric array value tags are `5 = Array U32`, `6 = Array F32`, and ABI 8 extended
array tags `19 = Array U8`, `20 = Array I32`, `21 = Array U64`, `22 = Array I64`,
`23 = Array F64`. Scoped zero-copy read-only host view tags are `24 = View U32`,
`25 = View F32`, `26 = View U8`, `27 = View I32`, `28 = View U64`,
`29 = View I64`, `30 = View F64`, and `31 = HostPair` (followed by a meta tag
and a view tag `24..30`). The meta type can be a scalar other than `U64`,
`I64`, or `F64`, or one of the numeric array types. A host pair encodes one
`i64` argument. Its low 32 bits hold the scalar bits or the numeric array
packet offset in memory 0.
Its high 32 bits hold the view's element count. Modules using host views
export linear memory 1 as `squid:host_ro`. The guest can read it, and the host
maps it directly for one invocation. Modules using `par_spark` or
`par_reduce` import `"squid:par"."dispatch": (i32) -> i32` and export
`"squid:par_run": (i32) -> i32` so native AOT hosts execute outlined pure chunk
workers across an OS thread pool (`SQUID_THREADS`) while single-threaded hosts
fall back to direct sequential execution. A host that calls the workers itself
gives each call its own copy of the module's globals and lets all of them share
memory 0, as `wtime_aot_call_pure_worker` does. Workers that create arrays divide
the memory by chunk number, so each chunk must run once, with the bounds that
`squid:par_run` computes. They need no calls to `memory.grow` or to the host. The
module tests this with a packet of one chunk before the first such dispatch, and
runs its workers in place if they share globals. If a chunk traps, the host waits
for the other chunks and returns nonzero. Modules with `@[cold]` declarations
emit a `squid:cold` custom section listing cold function indices. Passing
`--memory64` emits Wasm `memory64` (`0x05` 64-bit limits on memory 0, `i64`
data-segment offset, and `i64` linear memory instructions) validated and
executed by `wtime-aot` (`--opt=fast` x64 and `--opt=peak` C backends). (Tags
`7..13` remain reserved for earlier ABI profiles.)
Counts preserve export declaration order within functions and constants.
Duplicate names, unknown tags/versions, invalid UTF-8, truncated or trailing
bytes, and imports or exports inconsistent with the manifest are errors.

Memory budgets default to `128` MiB stack, `128` MiB heap, and `2` MiB host
transport; builds can override them with `--stack-mb`, `--heap-mb`, and
`--transport-mb` (`1..1024` MiB each, sum `<= 3584` MiB). Array packets use a
little-endian U32 element count followed by contiguous 1-byte (`U8`), 4-byte
(`U32`/`I32`/`F32`), or 8-byte (`U64`/`I64`/`F64`) little-endian elements, with
the total allocation padded up to a 4-byte multiple.

Test vectors (payload only): an empty module is `02 00 00`; a single export
`main: (U32 -> U32 ! {Foreign}) -> U32` is
`02 01 04 6d 61 69 6e 04 01 01 01 00`.

The manifest describes types, not permissions. It is independent of compiler
analysis/protocol metadata. This is a Squid ABI using Wasm reference types, not a
claim of WIT/Canonical ABI compatibility. The
[WebAssembly JS interface](https://www.w3.org/TR/wasm-js-api-2/) specifies
`externref`, imports, and custom-section access used by the adapter.

## Runtime trace

`@trace` uses the import `"squid:debug"."trace"` with signature
`(i32, i32) -> ()`. The arguments are the byte offset in `squid:memory` and
the number of little-endian U32 Unicode scalars. The host reads the message
during the call. A `squid:debug` custom section with the single byte `01`
declares the memory export for modules without array entrypoints.

## Lifetime, failure, and reload

Tokens are owned by one guest instance and checked against private identity
metadata. Numbers, copied token properties, another instance's token, or a
disposed token cannot authorize a call. Definitions are snapshotted when bound;
mutating the caller's descriptor does not change the installed signature.

Every invocation creates a fresh opaque reference. Only its active adapter call
can use it; `finally` expires it on success, trap, bad result, or host
exception. Wrappers clear their reference global on normal return. On a trap it
may retain an inert reference until the next call, never a live callback. Tests
also cover a Wasm module deliberately retaining and retrying a previous call's
reference.

`guest.call` and `guest.capability` are synchronous. Unexpected
Promises/thenables produce `async_host_call`; rejected Promises are observed to
avoid a second unhandled rejection. Host exceptions produce `host_exception`
with the original cause. These failures do not poison the next invocation. The
adapter rejects same-instance reentry (including disposal during a call),
because calls share the invocation arena. Calling a different guest is allowed.
All host bindings are released on disposal.

The host is trusted: this does not isolate mutually untrusted libraries inside
one guest, validate arbitrary binaries as compiler-produced programs, cancel
already-started asynchronous host work, or roll back IO already performed.
Engine callbacks must implement their own command staging before speculative
frames can be transactional.

Reload creates a new instance and rebinds callbacks explicitly. Persistent state
can be represented by copied numeric packets owned by the host. Closures,
records, Text, nested arrays and multiple capabilities per call remain outside
this ABI. Do not copy arena pointers or old tokens into a replacement instance.

## Suspended program entrypoints

Create a guest with `{ asynchronous: true }`, bind a `capabilityAsync` and start
its entrypoint with `callAsync`. This requires WebAssembly JS Promise
Integration (`WebAssembly.Suspending` and `WebAssembly.promising`); missing
support reports `unsupported_async`. Imports are bound when instantiating, so
the asynchronous mode is selected once. An asynchronous guest rejects
synchronous `call`.

```ts
const guest = await instantiateGuest(bytes, { asynchronous: true });
const host = guest.capabilityAsync({
  parameter: "Array F32",
  result: "Array F32",
  call: async (packet) => await nextInput(packet),
});
await guest.callAsync("main", host);
guest.dispose();
```

A callback can return a value immediately or resolve a Promise/thenable later.
Suspension preserves the Wasm stack, locals, capability and guest allocations.
The adapter does **not** reset the arena between host callbacks: it resets only
before entering the program and after that invocation completes or fails.
A callback packet is copied on both crossings, except for a large answer, which
the host writes straight into the array of the program. Keeping a world in a
program local does not transfer it to the host unless the program includes it in
a callback packet.

Only one invocation may be active per instance, including while suspended.
Reentry, constant reads, new capability binding and disposal remain rejected
until the invocation settles. Shutdown is cooperative: reject or resolve the
pending host callback so the invocation can unwind, then dispose. A rejected
host callback produces `host_exception` with the original rejection as its
cause. A new invocation remains possible after cleanup.

Owned-storage suspension preserves the active owners and borrows until the
invocation unwinds. The adapter excludes same-instance reentry and copies
callback packets. It must not reset application pools while a suspended call
still uses them. Capacity and lifetime checks follow the data-stack plan;
suspension does not introduce a collector or implicit rollback.

## Retired runtime extensions

ABI 8 rejects counted ownership/resource hooks, task imports and task metadata.
The retired task protocol used scope, spawn, join and cancellation imports.
The current `@spawn Start program config` calls an ordinary scoped effect.
A host provider copies the configuration and returns an admission endpoint
before running either child entry. A host scheduler drives each child through
the guest ABI. A spark pool exchanges numeric arrays with separate instances
through its worker channel.
[Language forms and registration contracts](../language/guide.md#sparks-processes-and-host-workers)

The still-existing earlier backend and its removal are tracked by task 120. Its
former collector and task protocol details are preserved in
[the exact historical ABI document](https://github.com/mewhhaha/squid-lang/blob/4b594a129df6683c900021f355dd771a3de4a311/compiler/guest-abi.md#structured-task-extension).
Those details are evidence for retirement and rejection tests, not a current
application API or a direction to restore compatibility.
