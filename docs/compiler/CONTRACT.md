# Native compiler implementation contract

This directory is a handwritten Zig 0.17 compiler. `host/parser/grammar.baba`,
`docs/language/guide.md`, executable behavior tests and `std/` are the source of
language behavior. Frozen reference fixtures are test data, not runtime
dependencies. No generated semantic functions or boxed `Value` runtime may be
imported into this compiler.

[Module abstraction](MODULE_ABSTRACTION.md) specifies the public/private views,
opaque identities, storage contracts and exact cutoff laws required by tasks
052–053. It adds no executable visibility feature.

[Associated contracts](ASSOCIATED_CONTRACTS.md) specifies type members,
projections, implementation coherence and owned evidence for tasks 055–056.
These declarations extend qualified evidence without changing legacy associated
dispatch. Symbolic principal projections and complete selected witnesses remain
distinct claims; neither mutable solver IDs nor private catalogs cross the
public or portable evidence boundary.

A written `result "member" Input Output` clause owns the same destination-only
selection obligation as `@type.result`. Its signature is an invocation-row
carrier; the covered body operation retains an actual input/output signature for
Core and emission. A caller's additional ambient effects do not widen that
selected method's exact requirement. No input-owner fallback is authorized.

A completed selected-query receipt may own the closure results frozen by that
query's solved region. Replay imports their graphs and exact semantic evidence,
validates every source and observed input, and reserves all publication capacity
before restoring completion for the outer result and those captures. A bare
typed view or imported closure grants no completion. Canonical session replay
must remap these receipt values alongside the returned graph. Native capture
completion lists are omitted from portable archives; restart keeps the outer
query result and rechecks nested closures when needed. This authority proves
selection at an exact interface, not a reusable backend body or arbitrary effect
widening.

Checked source-interface proofs may inspect one reached declaration at a time
only after the complete immutable source context's bounds have been validated.
Active recursive headers are hypotheses, and success requires all reached bodies
to pass; failure revokes nested claims. This mode never establishes serialized
package authority. Lexical row facts are bounded sparse pages copied by value
for rollback; saturation declines the optional proof. Open substitutions remain
private, and ordinary package admission retains its existing size limits.
Completed source-body authority may instead come from the private factory that
itself checks and lowers the exact source context. Its live prefix/entry
receipts are distinct from Core-validation receipts, match immutable Core and
identity, and are revoked on ownership transfer. Decoded, precomputed, mixed and
copied entry inputs retain reconstruction. All backend bounds, Core,
instantiated-call and storage ownership checks still apply; this authority is
never serialized. Successful checked source instantiation may retain lexical
ownership of its exact generic row-tail witnesses. These facts are copied and
restored with the source scope and are published only after every prerequisite
succeeds. They do not assert purity, closure or Foreign authority, and
invocation rows still have to match the body's ambient effects. Portable
admission does not use them.

One source equation inquiry may reuse completed callee prerequisites with exact
immutable-prefix data arguments, closed rows and unchanged lexical authority.
Receipts retain the successful depth and never contain temporary solver IDs.
Failed proofs publish nothing; requested predicates still reconstruct their
exported equations. These receipts remain private to the inquiry.

## Storage and ownership

Guest storage migration is specified in [SCOPED_STORAGE.md](SCOPED_STORAGE.md).
The data-stack backend owns a separate Wasm runtime with no counted-heap
fallback. It independently validates immutable Core before assigning stacks,
retains all possible roots through joins and captures, and releases scoped
owners without walking their contents. This path is not yet the default for
ordinary programs; the migration document lists the required remaining work.
These guest rules do not change the host compiler allocation contracts below.

Completed scopes that added no owner omit their fixed-region mark and rewind.
The owner inventory remains monotonic after release, so a closed temporary or
conditional return still retains cleanup. Loop exits keep the shared mark until
the whole body is known; neutral instructions preserve machine coordinates.
Calls remain responsible for reclaiming their own temporary owners.

An indexed assignment validates its selected address before evaluating the
replacement. Its live borrow pins the nonmoving extent across that evaluation,
including growth. The final store reuses that address and writes only the
selected field, retaining sibling writes through aliases. Shrinking remains
rejected while the selected borrow is live.

A terminal plain scalar assignment in a program without scalar addresses may
omit the discarded old value load after the ordinary address, owner and bounds
checks. A bounded Core walk proves the replacement independent of `self`:
constants, local/parameter references, scalar/logical operations and array
get/length only. Calls, dispatch, captures, globals and unsupported or exhausted
walks retain the load. This proof does not use the incomplete liveness map.
Replacement evaluation, borrow pinning and the final store keep their order;
exact scalar bits remain intact.

A control-flow merge may retain a dominating aggregate's physical words when
both incoming Core values canonicalize to that exact binding and the complete
compilation has no scalar addresses. This identity proof includes unchanged
callback captures; it does not require the broader `fixedCarry` shape admission.
Indexed heap writes preserve descriptor identity. Changed fields, callbacks or
capture roots retain ordinary transport, and assignment still checks types,
owners, reads and variants. Equal shapes or scalar bits never prove identity.

A statement-match arm with one pattern row may retain its introduced Binding
metadata directly when the compilation has no scalar addresses, matching the
existing `if` survivor rule. Only a sole continuing arm publishes those
bindings. Explicit SSA merges remain independent; multi-row arms retain checked
physical carriers. The rule does not use remaining-use counts as a dead-value
proof: their current traversal is not complete for alternative rows, value
patterns or refutable-binding fallbacks.

Closed named functions may call themselves directly with U32 bounds, fixed
`Array U32` inputs and Unit results. Checked Core and every reached helper must
preserve owner identity and layout without allocating, changing capacity,
freezing, transferring owners or using globals, host effects or indirect calls.
Mutual recursion and recursive results with storage remain excluded.

A recursive function reserves its complete direct i32 header before constructing
its body. Semantic input-owner aliases remain in its identity; physical word
aliases, caller constants, local IDs and empty-owner hints do not. Recursive
headers never narrow parameters or use addressed/packed transport. A private
provisional header resolves only its own direct self edge; complete body
checking and reserved publication capacity precede cache completion. Failed
construction rolls back dependent functions, plans and committed counters.

Recursive access uses a finite invariant footprint per canonical plain owner,
separate from ordinary ordered writer events. Existing accessed rows must be
initialized, or vacuously empty in a fixed owner. Reads enter enclosing loop
checks. Possible writes reject frozen owners and invalidate optional literals;
they never establish initialization or nonempty storage, including when replayed
through ordinary wrappers. Unused owners receive no invented access. Recursive
components and their helpers have no guest scratch or result-bank requirement.

Outline-bank safety uses machine-call strongly connected components. Reachable
ordinary cycles are allowed only when disjoint from the bank root and all its
extracted helpers. Any reachable indirect call or cyclic component containing a
bank member rejects publication; recursion alone does not grant bank reentry.

Machine copy coalescing retains a dominating i32 snapshot through nested blocks
and branches. Append-only scope identities end arm-local visibility at
`else`/`end`; source write versions never roll back. Loops and jumps remain
barriers for mutable sources. A source with no writes, or whose unique write has
already occurred outside every active loop, stays immutable across those
barriers. Logical helpers inherit their caller's loop depth and scopes. Helper
returns and branches to their implicit function label decline the proof; traps
and root returns have no continuing path. Every original read must still be
proved, and publication forwards only through copies actually removed, retaining
intermediate snapshots and default-zero behavior.

Final prepared bodies may permute local indices by static encoded-use frequency.
Parameter indices stay fixed, and each declared local retains its type and zero
initialization. All get/set/tee operands follow the same bijection; instruction
order and other packed metadata remain. Hidden local identities decline. The
pass charges exact ULEB operand and local-declaration costs, publishing only a
smaller body. Source semantic/table coordinates remain in immutable input IR.
Outline admission previews stay conservative; finalized outlined bodies and
ordinary assembly use the same ordering.

Private fixed scalar-array inputs validate their descriptor lazily at first
actual use. A validation dominates later uses only while its original machine
scope remains active. Arm, block and loop facts never escape their scope;
function changes, rollback, outlining and suffix replacement invalidate them.
Scalar layout fixes the element stride at four bytes. Per-access bounds checks
remain, and skipped branches or empty loops cannot initialize a later read.

A successful fixed plain scalar Array creation may grant a private descriptor
receipt. Only the exact live, singleton, nonglobal word/token/epoch tuple can
reuse it. Every reinitialization resets the receipt. Complete argument walks and
canonical input-owner bitmaps distinguish ordinary and recursive helper plans;
unknown or mixed inputs and scalar-address programs decline. First actual use
may read the created header length directly. Other descriptors keep lazy
validation; per-access bounds and ordinary source/owner checks remain. This adds
neither public ABI words nor a mutable runtime validation cache.

A bounded source proof may batch eight independent cyclic U32 recurrences. Only
exact selected scalar primitives and invariant carries qualify. Prelude
forwarding wrappers require the selected primitive's authority; an overloaded
implementation or curried application declines. Complete state/input bounds,
address nonwrap and disjointness guards preserve access order before resident
lanes delay their stores. Two i32x4 vectors handle supported DAGs with uniform
literal shifts; other admitted expressions use scalar lanes. The exact original
loop handles unsafe aliases, short or unaligned ranges, tails and trap prefixes.

An exact strided read/count/last-index loop may use a branchless reduction. The
complete exit, predicate, branch merges and backedge must match, with an
invariant array/limit, distinct scalar coordinates and a positive literal step.
Activity and minimum-trip guards precede descriptor validation. Full inclusive
bounds and nonwrapping addresses/final cursor license one read, Boolean count
add, last-index select and cursor increment per step. A declined guard retains
the exact original loop. Both loop rewrites publish detached output only after
source/owner/backedge checks and all capacity reservations finish.

An exact range-loop assignment `dst[index] := src[index]` or scalar literal may
use bulk memory operations after all normal source, owner and backedge checks.
The descriptors must retain their physical identity. Full-range bounds, stride,
nonwrapping address and safe forward-copy overlap guards precede the bulk path;
unsafe ranges retain the original scalar loop and its valid-prefix writes before
a later trap. Empty/reversed ranges avoid validation, and fewer than sixteen
elements retain scalar execution. Literal fill preserves exact scalar bits.
Detached output and all local/instruction capacity are reserved before replacing
the canonical loop suffix; pending outline or semantic coordinates reject it.

An exact U32 two-cursor merge loop may use two cached comparison loads and one
`i32_select` store. The source proof requires two ordered upper-bound exits,
matching indexed reads/stores, distinct cursor/output carries, invariant limits
and complete SSA branch/backedge correspondence. Other effects, self-dependent
stores, changed increments and additional statements decline. Ordinary source,
owner, read and escape checks still finish before replacing the bounded suffix.
Short merges retain lazy owner validation and per-access bounds in their
original order: first source, second source, destination. With at least eight
elements in each source, nested guards may prove both complete source ranges,
destination capacity and nonwrapping addresses. They validate in the same order;
a declined guard enters the exact checked loop. Fixed scalar descriptor
admission supplies the four-byte layout. Only the successful arm advances
private byte pointers, then restores the actual scalar cursor positions on exit.
Both input values reload before every store, retaining aliases and ties.
Unproven ranges preserve wrapping arithmetic and valid-prefix writes before
traps through the fallback. Publication reserves capacity and invalidates
span/snapshot receipts. The private select opcode has the exact pure,
nontrapping `(i32,i32,i32)->i32` contract.

A fixed range loop with one U32 carry may compose one through eight pure bit
rounds into an exact affine transform. Normal source checking, ownership, escape
and backedge validation finish first. The bounded machine interpreter admits
only closed scalar bit operations, exact pure helpers and affine branch joins;
iterator use, another live carry, effects, memory, arithmetic traps, nonlinear
operations and escaping control retain the original loop. The exact header/tail
must contain no runtime cleanup. A suffix rewrite also rejects scanned
instructions, pending copies, changed outline helpers or semantic/table
coordinates. Detached output and capacity reservation precede mutation; snapshot
caches are invalidated and committed counters participate in rollback.

The non-scoped emitter may lower a statically selected, saturated scalar
primitive alias directly to its existing scalar opcode. Its complete type/effect
arrow, exact arity, input/result machines and hidden provider ABI remain
checked. Partial applications and unsupported primitives retain their ordinary
closure path; the optimization does not establish a general allocation-free
closure ABI.

Private named calls retain their complete semantic Value tree and owner/event
contracts. Exact caller-local equality becomes a normalized input partition in
the call key; runtime bits and local numbers never become specialization keys.
Logical input slots remain reserved, but identical words bind to one canonical
entry local before body construction, so nested calls retain that identity.
Before publication, the complete body must leave every shared entry local
unwritten, without hidden identities or semantic coordinates. Scalar addresses
disable sharing. Failed proofs roll back and retry independent inputs before
recording a declined key. The alias counter counts shared logical bindings,
including bindings that ordinary dead-input analysis could also omit.

Wide private arguments may instead travel as immutable addressed bundles. The
complete semantic Value tree, owner roles, alias partition and ordered access
events remain checked. Pointer parameters and narrow scalar parameters precede
reserved logical leaf locals; outputs use a separate slot. Exact contiguous
input-local ranges may forward their address, with transitive physical demand
recorded before publication. A structural borrowed-input preference
distinguishes private cache alternatives without recording caller local IDs or
addresses. Ordinary callers retain addressed transport only when completed
input/result pointer demand exceeds 512 words or at least 16 input words forward
to nested helpers. Other sparse calls rebuild with the ordinary ABI. A bounded
rejection memo can skip repeated optional probes after executable rollback; it
grants no semantic authority. Other inputs serialize snapshots. Completed bodies
must leave bundle words and pointers unwritten and have no hidden identities or
instruction coordinates. Failed proofs roll back to the ordinary private ABI.
One/two actual reads load at use; frequent reads retain one entry snapshot.

Reusable snapshots require complete ordered local equality and a stored demand
superset. Local writes, all control boundaries, close/rewind and successful
outlining invalidate the cache. The runtime packet remains owned by its
enclosing scope; invocation cleanup still applies. Per generated function,
retained snapshots are bounded to eight slots and 32 KiB including headers;
later packets are reclaimed after their call. Input snapshots precede result
scratch marks. Owner payload writes remain visible through their descriptors;
record rebinding does not change old snapshots. Physical addresses never become
semantic keys or guest-visible values.

Packed inputs occupy logical locals `1..W` after parameter zero. Physical demand
follows the completed body, result serialization and cleanup. A packed helper
with at most 512 demanded words, including a needed result pointer, promotes to
ordinary parameters. Descending entry copies preserve logical IDs; the promoted
result pointer occupies logical slot zero. Only compiler-owned result-store
offsets are rebased. Larger or opaque helpers retain packets with full logical
input extents and masked stores/loads. Scalar results return their word directly
through either ABI, including exact F32 bits. Masks belong to the completed
plan's arena and roll back with failed plans.

Completed direct helpers likewise retain only incoming words read by their
finished body, including result serialization. A narrower private signature and
descending entry copies preserve the original logical local IDs and types;
padding locals retain the old body suffix. Result aliases still address complete
logical caller arguments. All semantic arguments execute before physical
filtering; ordered owner events remain independent. Only unpublished helpers
without semantic/table position catalogs may gain this prefix. Hidden operands,
table identities, entry/provider roles and non-i32 formals keep ordinary inputs.
Unused result pointers may disappear from the private signature; logical result
word positions remain unchanged.

After dependency-ordered source-global initialization dominates an export, named
helpers may import the persistent owners as implicit semantic input roles. These
roles add no physical arguments. Their complete row shapes and argument alias
edges participate in the call key, ordered read/write replay and result
provenance. A cached source dependency graph includes transitive declarations,
associated candidates by name/operator, and actual callback bodies/captures.
Unknown metadata and bounded scans retain all globals conservatively. Sorted
global slots and persistent owner identities enter the key. Missing imports
decline before initialization. Core retains associated and obligation spellings
even when no executable projection uses them. Each actual global reference
guards freshly allocated helper-local descriptors with a runtime readiness bit;
conditional first use cannot leave a later reference uninitialized. Unused roles
allocate no locals. Mixed-root or inactive argument descriptors never seed these
named-global descriptors. Initializers are not replayed, persistent owners
remain outside cleanup, and the ordinary input-owner mutation/lifetime barriers
remain in force. Helpers constructed during initialization retain the earlier
fallback.

A bound closure's nonzero qualifier does not by itself require expansion.
Concrete qualifiers with no type/row variables, obligations, generative bindings
or public quantifiers may participate in graph helpers. Closed-row certificates
remain attached. Closure identity, selected signature and complete capture
evidence still determine sharing; qualified polymorphism retains fallback.

Graph helpers may write input owners and return input-owned records or borrows.
Ordered event shapes retain only input owner ordinals; caller replay checks
actual lifetimes and loop read/write order. Results may additionally transfer
fixed, nonpersistent, nondedicated owners with plain inline elements from the
caller's fixed region. Each fresh owner needs an unconditional singleton array
descriptor outside variant payloads. Input roles precede compact fresh roles;
repeated aliases and borrowed siblings map to one caller root. Mixed fresh/input
alternatives, conditional donors and resizable results retain fallback.
Summaries own element/type evidence and retain no child span/capacity locals.
Imported roots use caller depth and ordinary mutable-token analysis. Packets
close after result import; rewind preserves transferred extents until enclosing
scope cleanup. Packet bytes can remain below live results, but packet owner
slots close immediately. Bare borrowed escapes and fresh borrows stored into
input owners remain rejected. Input freeze, reserve, pop and truncate retain
their separate barriers. A helper's input-root prefix precedes every cleanup
range, so its token locals are immutable through joins; local owners and loop
carriers retain their mutable marking. This exemption does not apply to exports.
Direct results with complete input-alias recipes need no caller result slot or
rewind. The logical result-pointer mask position remains present; an unchanged
signature receives an unread zero pointer. Partial results retain allocation,
and packed packets keep their existing layout and allocation.

Checked aggregate joins reserve edge copies and materialize only lanes whose
physical origins differ. Multiple edges may share only a dominating immutable
local; a sole continuing edge may keep a branch-local definition. Normal
fallthrough, owner tokens and loop carriers retain fresh capture storage.
Tagged, host and unowned-reference subtrees keep ordinary transport while
independent siblings may share. Every incoming Value still passes complete type,
owner, read and variant checks. Outlining cannot extract across an unresolved
copy reservation; final assembly removes released nops.

Completed buffered helper results may reuse an original argument word only when
it names a formal local that the finished helper never writes. Logical ordinals
remain complete across blocked subtrees, packet extents and offsets stay fixed,
and semantic calls and owner events still execute. Aliased result stores and
caller loads disappear before packed-input demand is computed. Value-less
completions and static callable placeholders share one unwritten default-zero
local per function. Mutable scratch and state retain separate locals;
speculative helper rollback restores the zero-source cache.

Final data-stack prepared bodies remove adjacent same-local get/set pairs and
fold same-local set/get pairs to tee after physical local compaction. Original
module bodies and their semantic/table coordinates remain immutable; assembly
captures the shortened prepared body. Ownership/resource markers decline this
cleanup, and flagged table operands remain unchanged. Diagnostic origins never
select an optimization; a surviving tee retains the set's origin. Global banks,
call conventions, semantic arguments and ownership admission remain independent.

Before physical slot reuse, single-set/single-read numeric locals may become
ordered stack expression trees. Only typed, pure, nontrapping producers move.
Calls, memory, globals, local writes, control and symbolic operands flush
pending definitions and the live operand stack. Unknown stack prefixes remain in
place. Only eliminated locals disappear; parameter positions and original bodies
stay unchanged. Hidden ownership/resource/layout operands decline the pass. Tree
emission is iterative, including long chains.

Before outline banking, adjacent numeric copies may share a retained source when
every destination read observes that exact unchanged source version within one
control segment. The unique-callsite outline tree is traversed iteratively;
ordinary calls cannot mutate caller locals. Computation and effects never move.
Only complete destination proofs erase copies; published aliases stop at
retained snapshots. Cached helper entry reads translate through accepted aliases
and keep only words actually read. A replay audit reconstructs entry reads
independently. Bank writes and sharing are recomputed from staged bodies before
publication. Ordinary completed bodies use the same proof before slot reuse,
pruning only the eliminated destinations. Parameters, hidden operands and source
bodies retain their identities. Source writes, branches, default-zero reads and
loop backedges retain snapshots when the complete proof fails.

Flat unowned scalar record loop carries may share fields whose exact Core
projection identities survive every backedge, continue and break. Changed fields
retain carriers and simultaneous snapshots. Complete assignment, owner, read and
variant checks still run; tagged, nominal, borrowed, callable and nested fields
keep ordinary transport. Field proofs have a separate bounded budget.

A top-level pre-sized numeric array in an ordinary export can use the unused
tail of the transport bank or a cached transport block. On a miss, an array
at the start of its stack chunk can use the last header word for the packet
length. The export publishes a staged packet only when the returned owner
still has that backing. Growth or an alternate return takes the ordinary copy
path. For a published stack packet, the export releases temporary owners and
keeps the stack backing alive until invocation finish. Beginning another
entry also rewinds any retained scratch. Resetting the invocation returns
unpublished transport blocks to the pool. Modules with host callbacks, fork
or persistent state retain the ordinary copy path. A change to export
eligibility rebuilds the retained image prefix.

Backend getter selection shares the existing bounds-only equation workspace
across generators in one compilation. Its successful receipts retain the exact
ordered immutable unit context. Receipt allocation failure propagates before
negative dispatch publication. Catalog selection, privacy and per-method work
charges remain independent of bounds reuse.

Source bytes are immutable UTF-8. Tokens refer to byte ranges. Identifiers use
`symbols.Symbol = u32`; zero is absent. `symbols.Pool` owns one byte buffer with
offset/length entries and stable numeric IDs. Hashes locate candidates; exact
bytes decide identity. Array growth must never invalidate hash keys or handles.
Immutable Core keeps one owned spelling for each record field symbol it uses.
Backend spawn preparation computes contract presence once per generator and owns
a pointer view of that run's immutable modules only when a spawn contract
exists. The view borrows Core, is freed with the generator, and never crosses a
retained revision or retry. Every positive application still validates its
actual spawn wrapper and arguments; cached presence grants no authority. Runtime
structural record slots follow UTF-8 spelling order, independent of source
evaluation order and symbol relocation. Constructor tuple views keep declaration
order and convert explicitly at the representation boundary. Evaluator records
retain slot names beside their values; every projection matches names rather
than assuming an annotation's field order. Merge results intern their ordered
name spans, so repeated updates do not grow shape metadata.

Closure validation computes spawn-contract presence once in a synchronous,
immutable-context batch. Its opaque handle borrows the exact module views and
cannot outlive the callback. Changed contexts start new batches; standalone
modules also inspect their own bindings. Source/symbol bounds, forbidden-owner
checks, per-module task budgets and actual spawn validation remain unchanged.
The batch allocates nothing and grants no retained validation authority.

Specialization diagnostic provenance consists of owned unit IDs and byte spans,
scoped to the current requesting use. It never participates in semantic or
executable cache keys. Secondary filenames are copied before a project
preparation is released. An inferred-parameter bit retains source provenance
after callback inputs have been concretized; dependency schemas and exact body
stamps include this bit.

AST IDs, type IDs and instruction IDs are 32-bit indexes into contiguous owned
tables. Lists are spans in side arrays. There are no per-character nodes,
semantic linked lists or persistent tree maps in hot mutable state.

Generic-requirement candidates likewise use owned flat variable buffers and
index spans scoped to one generalization. Buffer growth cannot invalidate a
candidate, and publication retains no temporary span. Schemes without residual
predicates keep their ordinary quantified types and rows; they omit only
metadata for shared-predicate instantiation, which they cannot request.

Unqualified Array, GrowArray and ResizeArray locals may omit generalization when
a current closed-graph certificate proves both quantifier sets empty. The
shortcut requires no generative bindings and declines pending contracts before
the inherited-explicit exclusion, then declines retained methods or explicit
predicates. It preserves the binding's raw type and resolved root. Open
elements, open callback rows and revoked certificates use generalization.

Shared read-only aggregate results require plain, stable layouts without variant
tags or borrowed roots. Their keys bind the result's semantic and physical
schema; emitted output must match that ABI before publication. Each caller
reconstructs its own result shape and scratch slot. No child environment is
retained. Read-only admission receipts use the same result boundary and preserve
the original height and work charges; writer aggregates keep their prior path.

Indexed updates and direct indexed projections may load a selected field when
the complete merged row is plain and variant-free. Whole-owner read tracking,
bounds checks and source-work charges remain. Updates clone metadata, load the
old leaf before the RHS, retain extent protection and reacquire the address
afterward. Getter fallback releases temporary view protection before calling the
getter; rows with variants or borrows retain whole-value loading.

Owned assembly honors the selected tier, worker count, IO, profiling and
physical machine-code sharing. Defaults remain optimized, serial and unshared.
Returned optimizer counters describe actual assembly; unchanged-output replay
can report zero fresh work. Emitted-function counts exclude physically shared
functions. The complete execution policy remains part of retained whole-output
identity.

Type transformations preserve shared subgraphs. Ordinary covariance opening
reuses unchanged data while keeping changed occurrences' fresh rows independent.
Exact typed literal-closure definitions may be shared across generators when
signature, capture and result evidence is complete and read-only admission
succeeds. Runtime captures/arguments are parameters; plain aggregate results
travel through caller-owned scratch loaded before release/rewind. Caller
refinement and definition reuse are independent. Each use replays descriptor
reads into enclosing loops and writers. Qualified/goaled closures keep the
checked scalar leaf fallback; pending array destinations still decline aggregate
scratch calls. Literal closures retain this separate admission path.

Named functions use one immutable completed plan keyed by complete semantic and
owner-graph evidence. It stores the ABI, result layout, ordered actual
reads/writes and required regions. Every call replays those events, including
reads from compiled branches; unused arguments do not invent reads. Caller
initialization, alias, frozen-owner, outlives and epoch checks remain. Returned
array/view aliases must retain only input roots, including alternate roots;
fresh owners decline into checked expansion. Trapping bodies retain the declared
result layout. Export bodies stay in registered outline roots; oversized helpers
roll back before publication. Raw-body feasibility never replaces final encoder
limits. Planning and key construction still perform semantic work.

Reusable plain inline aggregates with one to four scalar words may return
through an eager instance-private word bank and the ordinary scalar return.
Callees publish only after nested calls and cleanup; callers immediately drain
every word into fresh locals. Other shapes retain caller-owned scratch. Physical
argument projection follows complete original source/type checking, uses one
consistent descriptor ordinal space, and preserves complete formal type
admission. Expanded fallback always binds the original arguments. Zero-argument,
nonopaque single-constructor data may narrow its named-record payload under the
same complete footprint. The nominal wrapper and full semantic witness remain
intact; getters and whole-value uses retain the full argument.

Normalization work counters record recursive entries and inclusive node growth
under import, substitution, resolution and covariance operations. Nested counts
can overlap and are not exclusive CPU timings. View and binder counters include
rolled-back creation work; they grant no type, cache or publication authority.
Unification caller counters attribute its type pairs and resolver work,
including projection-bearing stores. They preserve the original normalization
path and do not establish a CPU share or reusable inference result.

Recursive normalization receipts retain the cursor, depth and exact type/row
epochs; changing the depth limit invalidates them. Closing receipts also retain
the complete protected-row context and their invocation's recorded decisions.
Final list normalization rereads numeric slots after each resolution instead of
copying the list: resolution may grow its backing array, but only appends to it.
Each item still resolves and publishes in the original order.

Requirement dependency caches are local to one checker and pending ordinal. They
preserve ordered variable discovery and invalidate on type/effect writes,
rollback, reused slots and future IDs. Projection queries keep their original
charged path. A cache hit grants no semantic completion or cross-revision reuse.
Completed live sharing summaries borrow immutable producer tables only for the
import transaction; every retained type/row ID is relocated into the consumer.
Frozen interfaces and bindings without a published sharing summary recompute it.

Parallel fresh-module checking admits only dependency-ready modules. Workers
borrow immutable syntax, symbols and completed producer interfaces, own separate
solvers/diagnostics/budgets, and publish into distinct module slots. Joins
precede symbol growth, allocator-adapter release and ordered budget accounting.
All retained stores restore their owning allocator before the temporary adapter
is released. Any diagnostic, missing synthesized name or aggregate budget
failure releases speculative modules and replays the serial check. Allocation
failure joins all workers before returning. No worker owns the borrowed symbol
pool.

Ready checker jobs dispatch by descending syntax size with a stable unit-ID tie
break. Name preparation, ordered budget charging, diagnostics and publication
retain dependency traversal order; the dispatch queue grants no new readiness.
With `profileTrace`, bounded per-worker clocks report preparation, batch
capacity and worker wall/CPU sums after joining. Capacity gaps include narrow
batches, launch delay and uneven work; worker CPU includes allocator spin.

The same opt-in trace records pooled allocation-lock diagnostics. Waits sum
elapsed acquisition intervals across workers, including scheduling delay, rather
than elapsed build time or exclusive CPU. Counters reset per build and disable
after joined cleanup. The emitted successful-result snapshot excludes later
reply/cleanup work; failed or cancelled builds publish no heap summary. These
diagnostics change no allocator ownership, retained-memory bounds or authority.

A staged callable may accept data containing unobserved open callback rows.
Selected source emission retains that callable and its exact Session-owned
captures without materializing a closed semantic header. It rechecks the body
against the selected concrete type positions and imports the caller's frozen
argument signature, preserving known effect labels beside open tails. A pure
implementation can run under a larger caller ambient; parameter and result rows
retain their exact checks. These live hints disable semantic receipts and
executable fragment reuse. They never enter a dependency archive or certify
erased type positions. A synchronous projection copies partial physical shapes
out of the solved region without retaining solver IDs; open rows stay unknown.
Ordinary selected named and closure queries also copy partial physical shapes
when semantic export cannot represent them. Those queries publish no semantic
receipt. Reconciliation fills erased positions and unknown rows while rejecting
conflicting known heads, physical slots and effect rows; it never defaults a
language type. Small bodies inline with inherited cleanups, and larger or deeply
composed bodies use private functions. Runtime arguments evaluate once in their
original order. Private functions have ordinary invocation-local cleanup and
provider scopes.

A generalized local result from a call, application, selected named member or
local alias whose concrete checked uses all agree on one layout may prepare its
private storage at that instance. Bindings are visited last to first, so the
facts of a later local close the uses feeding it through aliases and rebinding
chains; a use read only by an unused local alias is ignored. A local with no use
observes nothing, so its quantified holes take scalar word storage. Only
quantified local holes gain physical facts; known layouts still reconcile
exactly. Captures, merges and carries decline this bounded proof. When uses
disagree, a closed initializer built by a call, application, projection or
constructor is evaluated instead; it keeps its evaluator value and each use
serializes it at its own layout. A callback whose rows that use leaves open is
serialized at the instance its own body infers: each arrow the closure owns,
including every literal arrow of a curried anonymous closure, closes to its own
effects. That attempt reads only enclosing locals that already hold evaluator
values, so each link of a rebinding chain headed by a promoted value is promoted
too; it publishes no diagnostic when it declines and marks its code fresh. A
compilation that fails after such a promotion runs once more without promotions,
and that attempt owns the reported outcome. Otherwise a producer built only from
pure calls, applications, projections, construction and local reads, whose value
has a representation-free shape, runs once per distinct concrete use layout (at
most four), in order at its binding. Each instance owns a Body prepared under
facts that close only the local's quantified type holes and its quantified or
still unknown rows; each use reads the instance of its own layout. A read inside
an instanced producer counts once per instance, so alias and rebinding chains
instance every link. The producer's free locals are immutable, so every instance
reads the same values. Built data, arrays included, with a single use takes a
single instance. A use whose remaining holes are all ambiguous type variables,
which no scheme, type declaration, operation, contract or implementation of the
unit quantifies, observes nothing there: checking left them unconstrained, so no
value of such a type is ever built. The whole body stores each as a scalar word
and closes each such row tail at that use as the empty row. The choice depends
only on the variable, so bodies that make it agree, and nested closures and
callee instances receive it through their layouts. A quantified hole never takes
this storage: it stands for each type its instances choose, and a later use may
read its shared storage at a concrete type. In the promoting attempt a
promotable local that only such storage closes stays undecided, so a closed
initializer keeps its evaluator value; one that is not promoted fails that
attempt, and the retry decides it under the same storage. Captures, merges,
carries, qualified or generative schemes, authority-bearing or usage-contract
values, effects, blocks, matches, collection edits proven to run in place and
any use that leaves a quantified hole open decline. A declined runtime-dependent
initializer whose uses disagree still reports `ownership_unproved`. That is not
only an ownership limit: no single physical value serves both uses, because
closure signatures and field words depend on the layout, and emitting one traps
with a signature mismatch. The source scheme and semantic generalization remain
unchanged. Substitutions belong to the owned resolved Body, including encoding,
an inlined body's too; they never become solver evidence.

Finite closed local data can instead retain its evaluator value, including
independent generic uses and captures. The proof checks exact constructor
wrappers and capture-free pure closures, recursively rejects authority-bearing
types, and records every selected body dependency. Runtime captures, effects,
traps decline promotion. The promoted initializer's executable owner remains
fresh and retains exact wrapper body reads. Captured closures may reuse through
static-key graph admission, which compares current values, evidence, callable
sources and capture relationships before importing code. These graphs do not
authorize independent solved principal mapping receipts.

Copied static data also restores its serializer sharing bindings. Each binding
requires an exact current value graph and an imported physical layout. Old
addresses select candidates only. A serializer-derived capture-free closure
undergoes ordinary current specialization and complete graph comparison before
its binding is restored; this creates no solved principal receipt from an erased
field. Existing cache entries, conflicting aliases, missing proofs and
unsupported mixtures with fresh aggregate children force fresh emission before
candidate bytes are copied.

Individual compilations use owned arrays and explicit deinitialization, not an
unbounded arena of obsolete inference versions. Published syntax/typed bodies
are immutable. Scratch state is released before final output publication.
Historical solver semantics use dense version records and explicit cursors;
ordinary union-find is not an assumed substitute for the reference behavior.

Solver-owned variables may retain a certified resolution in their unused node
field. A closed answer survives unrelated appended substitutions. An open answer
also checks the remaining variable's latest write against its chronological
lower bound. An unwritten future alias must be resolved again when the shared
type/effect clock reaches that alias's cursor, so its canonical principal view
matches ordinary traversal. Only current queries of principal variable nodes use
this path; historical variable views do not use that node-local certificate.
Rollback, physical type/effect edits and saturated certificate clocks revoke
these answers. The certificate is nonsemantic metadata and is stripped when
variables leave the solver owner.

Composite resolution certificates belong to the same solver, in a separate
bounded table keyed by root and chronological cursor. They retain owned numeric
IDs and a complete unresolved type/effect frontier, never pointers into scratch
storage. A hit checks the remaining variables, future-view clock and physical
generations. Rollback and saturated generations revoke reuse before recycled IDs
can be read. Recording a certificate requires a complete local record and
successful table allocation; failure cannot publish a partial answer. The
default cost policy retains only normalizations creating at least four nodes.
Larger frontiers and cheaper queries keep ordinary resolution. See
[resolution caching](RESOLUTION_CACHING.md) for the bounds and qualification.

Inference regions lease arenas that own their solver, constraints and scratch.
Small buffers use bump storage; larger buffers are recycled within size classes.
Large remapping preserves live neighboring buffers and every allocation header.
Reset performs no allocation. One session-owned pool retains at most 64 MiB;
oversized regions are freed. Only raw storage returns to the pool: no inference
answer, projection owner or source borrow remains accessible. Nested active
regions own separate arenas. A temporary allocator wrapper cannot take or
populate the durable allocator's slot. Published evidence uses the Session's
durable allocator. Checker pending obligations and scheme-copy spills have
separate arena leases; published Checked tables retain their original owners.
Callable-definition indexes read immutable Core and belong to the whole Session.
An emitter may memoize successful layout roots only while its source owner, type
mappings and row mappings remain immutable. Recursive conversions retain their
ordinary depth checks.

Constraint and data-alias scheduling metadata belongs to the inference region.
Regions with at most eight items of each kind use bounded scans; larger regions
own one lazily allocated pair of variable-indexed worklists. A growing region
switches before another whole pass. Reverse watches and ready bits retain
numeric IDs, never pointers into growing solver tables. Writes wake work in
source order; earlier items wait for the next pass, and aliases settle before
constraints. Rollback, physical edits and saturated generations revoke narrow
watches. Source collection and completed summary jobs explicitly wake their
dependent work. Larger or unsupported dependency frontiers retain conservative
write watches. Every queue buffer and owner is released with its region,
including partially allocated state. See
[indexed inference work](INDEXED_SOLVER.md).

Watcher discovery may deduplicate exact node IDs in a bounded local table;
collisions repeat work and never omit a dependency. An unchanged ordered watch
frontier keeps its existing links, including external and broad-write watches.
Type and row-variable lexical indexes belong to one region and scope. Sharing
walks the entries present at entry, even if unification appends new entries.

Within one inference region, copies of the same closed semantic evidence may
share solver nodes. Keys include request depth; changing the depth limit revokes
the cache. Closed evidence contains no solver variables, so substitutions do not
invalidate it. Rollback, physical list edits, owner changes and saturated
physical clocks do invalidate it. Type sharing never merges independently scoped
variables. Pooled scratch clears these answers and their owners.

Closed frozen source types may likewise share one imported graph per region,
owner and request depth. Source classification belongs to the immutable Session;
open type/effect variables always keep their scoped imports. Physical mutation,
rollback and limit changes revoke the region's imported answers.

Completed refinement answers may be reused within one evidence owner only under
the same root, expected shape, type/row seeds, options and dynamic observations.
Only complete results with no evaluation or value publication qualify. Closed
call proofs accumulate monotonically within that Session; independently scoped
generic variables are never used as a principal cache key. The receipt owner
also exists in fresh CLI builds, independently of artifact recording. Keeping a
local query answer does not enable the emission journal or retain a complete
backend snapshot.

A retained principal source graph owns normalized immutable types, source IDs
and copied diagnostic names. It may be leased across revisions only with the
same durable allocator, exact source-owner correspondence and unchanged body and
source dependencies. The first retained family excludes plain-memo facts, value
observations/publications, untracked reads, evaluated allocations and normalized
child imports. Each receiving Session charges its own graph budgets and acquires
a lease only after query-table publication storage is reserved. The next
successful artifact retains only eligible graphs used in that Session; failed
attempts release their leases and leave the previous artifact intact. These
source descriptions are not closed selected-call proofs or executable artifacts.
They never retain mutable solver substitutions.

Across revisions, a refinement receipt distinguishes collected source bodies
from positive closed-call proof reads. An unchanged local body may survive a
transitive runtime-body edit only when every collected source remains exact and
every consumed call judgment has already been established in the new Session.
The ordered namespaces, semantic catalogs, expected shape, seeds, scalar reads,
plain-data facts and publication dependencies must still agree. This cutoff
grants no executable or compile-time-value reuse; those dependencies rebuild.

Call summaries give each closed first-order or callback-interface job its own
chronological solver. The session drains an explicit job stack keyed by source
target, complete input evidence and interface-checking mode. Result-directed
first-order jobs also key the complete expected result or complete arrow when
those are consumed. They use fresh source binders; open caller variables never
enter an independent job. A caller imports only a fully solved arrow. A declared
global source function with no residual scheme predicates already proves its
quantified inputs, including callbacks and effect rows; ordinary call checking
may import that scheme without collecting its body. Checked written predicates
on first-order global schemes are likewise imported with fresh scope variables
and the original argument witnesses. They must solve before a closed judgment is
published. Type-only associated/member selection and result-selected
construction may use that same checked scheme: the fresh scope already owns the
imported predicates and selected signature. The source receipt records the
implementation; selected capture/emission and complete body checking still
collect its body. No caller-selected fact becomes a principal proof. Transitive
job admission classifies each reachable scheme once per immutable Session and
reserves capacity before publishing the complete classification. Source shape
and active-recursion checks remain local to the requesting job; a cached graph
classification does not override them. Computed values still require capture
proofs, and predicate-free source-interface checking, selected captures and
complete body checking retain ordinary collection. Unsupported lexical captures
and incomplete callback boundaries keep ordinary collection. Active recursive
targets share their inline region. Failed speculative jobs publish no
diagnostic; fallback preserves the caller's argument witness sites and
deferred-member context. An independently completed callee proof may survive an
enclosing caller's failed qualification.

Admitted inferred first-order bodies also have bounded immutable principal
graphs owned by that source Session. Ordered constraints and callee edges retain
their original argument/result witnesses. Import freshens type and row binders
without copying transitive diamond paths. Optional principal inquiries may
export checked residual edges with source-owned first-order physical structure,
nominal identities, alias relationships and operation rows. They remain unsolved
and cannot certify a complete call or refinement receipt. Matching preserves
exact live alias classes; a fixed effect row cannot match an open caller tail.
Written header requirements are traversed in source order and remain mandatory
even when a body edge is deferred. Region-local header keys retain only public
slots consumed by those requirements, demanding the complete public interface
when a requirement also consumes a private binder. Open slots keep exact live
solver identity and chronology; rollback, recycled variables and saturated
history revoke reuse. Region-local header reuse schedules required work; it is
not a completed proof. Optional inquiries that use residual export retry
ordinary checking on semantic failure, preserving original witness diagnostics.
A residual edge is exported only when the callee's normalized call graph has at
least twice as many call paths as distinct bodies; a callee tree is collected
ordinarily. Both choices give equal judgments, so this is a cost policy, not a
semantic rule.

Raw and source-normalized principal graphs are separate owned objects. Source
normalization solves only immutable source equations and already-qualified
source interfaces; it never evaluates a caller or imports a caller-selected
implementation. Resolved type and row roots are copied into a fresh store with
no inference history. A newly revealed selected-method edge is checked before
its parent is published. Source dependencies follow those edges and are replayed
when the graph is consumed. Source completeness is a parametric interface
theorem, not a closed call judgment. Fixed source type heads, comparisons and
closed operation/handler rows may be proved here; unknown owners and rows stay
residual. Unsupported shapes decline without publishing a partial theorem.

Higher-order principal graphs retain a dedicated callback-use action with the
formal parameter slot, curried invocation stage, original argument/result
witness and complete source callback signature. Source solving verifies its
arrow and latent row equations but leaves the action unsolved: it is a
parametric relationship, not a proof of any executable callback or capture. An
imported graph freshens the same equations; a complete input-keyed job checks
them in its private solver. Callback input purity and concrete operation rows
remain exact, and returned or curried callbacks retain row aliases. First-order
data predicates used by dispatch and physical representation keep their original
domain. Separate bounded function-DAG checks admit summary interfaces, including
callbacks receiving or returning callbacks.

Source recipes classify the presence of lexical captures before optional graph
admission. A region carrying live capture inputs or code capture hints retains
ordinary checking for open higher-order graphs. A missing bounded recipe is also
conservative. Complete callback interfaces can still key independent type jobs;
the actual value owner checks its body, captures and provider observations. The
recipe classification schedules work and certifies no capture result.

Description and cache publication finish every ownership allocation before
installing a visible graph; out-of-memory never becomes a cached semantic
decline. Cycles currently decline optional principal publication.

Live lexical summary inputs own ordered capture bindings, complete interfaces,
alias ordinals, source/body identities, stored mappings and exact semantic graph
words. Source identities belong to the immutable session version; portable
revision keys remain separate work. Scalar bits, nested executable bodies and
provider creation identities participate in key equality. Unsupported, cyclic or
incomplete graphs retain ordinary collection. Aggregate
examined-word/interface-visit budgets include declined admissions. Interface
selection projects only the scopes of values reachable from the closure's
captures; a capture-free closure has no key.

Each lexical job imports those inputs into a private solver and exports only a
complete session-owned arrow. Its owner still checks executable captured values.
It publishes no capture-free global principal proof or call receipt. Source
interface, complete body and receipt/refinement observer paths retain ordinary
checking. Entry-interface and full-body view caches have distinct keys. Complete
monomorphic views preserve value aliases; generic views freshen.

Allocation failure abandons pending summary jobs without allocation, rebuilds
keys for independently finished jobs, and clears active state. It never caches
an allocation failure or resumes a partially collected job. Joint recursive
components and portable canonical keys remain tasks 007–008.

Summary jobs own their solver and scratch until completion or session teardown.
Evidence copied into the session may outlive a job; solver IDs and source
borrows may not. Compile-time evaluation counts nested function calls against
`Options.max_call_depth` (4,096) and reports `constant_recursion` at the
outermost call of the failing evaluation. `Options.max_depth` (65,536) bounds
nested executed expressions and patterns across calls; it guards the native
stack, which `main` reserves at 1 GiB for the compile thread. Structural
type-depth and storage limits remain separate.

The extension contract is [General call summaries](CALL_SUMMARIES.md). It keeps
principal summaries separate from caller-selected judgments, requires explicit
capture and residual-obligation inputs, and defines component-atomic publication
and authoritative diagnostic fallback. Component-atomic publication remains
implementation work.

Constant collection values publish immutable child spans. Session-owned growth
buffers may write outside every published span and extend only the latest span
in that buffer. Branching from an earlier version copies its visible children.
The runtime uniqueness proof never authorizes mutation of evaluator values.
Reserved slots count against the child budget; private growth metadata is not
part of snapshots or imported value templates.

An admitted indexed-construction region owns a separate child buffer, copied
from its immutable input once. Finite nested loops and scalar carries use the
ordinary evaluator; only proven unobserved indexed writes target this buffer. No
intermediate collection reference may escape, be captured, or be read by an
arbitrary expression. A frame-qualified private carry is never a published
value. Freeze once at the region boundary; discard scratch on failure.

Runtime lists use balanced trees with right-sized leaves and copy only an edited
path when shared. Ownership tokens are not GC pointers. Detaching a branch
freezes both children, so either surviving version may later be consumed
exclusively. All pointers remain allocation bases; spare words stay zero. Empty
lists reuse immutable descriptors in reserved arena metadata. Whole slices,
empty concatenations and identical-bit replacements may share a descriptor only
after freezing it: later consuming edits must detach that descriptor too.

The symbolic lifetime pass records one owning allocation and local/fixed-offset
borrows. Direct-call summaries record bounded borrows and fresh owned results;
recursive and opaque calls remain conservative. A returned allocation transfers
ownership only when it has no other escaping or embedded alias. A single-result
summary cannot transfer a self/back edge hidden in its returned storage.
Structured control-flow liveness releases storage on every edge ending a proven
lifetime, including branches, early returns and loop exits. Branch operands and
label depths remain unchanged. Conditional definitions must dominate their uses;
unknown or out-of-range offsets and multiply assigned locals reject the proof.
Calls that can invalidate arena storage form a barrier. Assembly owns scratch
and output; retained instructions and fragments remain immutable.

Known private pointer stores and dominating exact field loads form closed
allocation groups. Shared children and cycles may belong to one group; liveness
is the union of its members' uses. Every member must be constructed in the same
straight-line segment, with its own valid allocation-base local. An exit
releases each member's temporary owner once. Production recycle drops that
member's counted journal lease, and zero-count destruction follows typed edges.
Legacy tracing fixtures free only the recycled member's storage. Escaping a
parent also escapes its reachable children. Unknown field reads/copies,
overlapping writes, conditional field provenance, cross-segment construction and
invalidating calls reject the proof. Reference-overlap checking has a bounded
work budget and conservatively declines wider proofs. Escaping shared/cyclic
values retain counted ownership and localized trial deletion. Production has no
general tracing fallback.

[Ragged builders](RAGGED_BUILDERS.md) specifies bounded count/fill admission,
direct final storage, ownership and ordinary fallback for dependent or filtered
collection construction.

Ownership roles come from checked layouts, never from machine types. The emitter
records each created function's parameter roles and precedes each constant-size
allocation with an `ownership` annotation run giving its word roles
(`runtime_ir.Ownership`). Annotations are never encoded, never count as code for
size heuristics or machine-code sharing, and describe an allocation only when
their terminator directly precedes its size constant. The lifetime pass treats
only non-scalar `i32` parameters as candidate addresses, and a tracked
allocation stored into a scalar word escapes and counts as a `role_conflict`;
correct emission produces none. Unknown roles stay conservative. A captured
closure template's word is its environment pointer.

Private provider heads and State/request cell IDs never enter source values or
closures. `runtime_cleanup.Stack` records their releases at construction and
tracks a checkpoint at each return/break target. A normal exit emits its suffix;
a cancellation emits all active scopes, including inherited inlining scopes. The
cleanup calls bypass cancellation guards. Releasing private storage does not
release its payload: callbacks and State values may outlive that scope.

All optimizer passes use `runtime_ir` opcode/call contracts. New opcodes require
an exhaustive stack/effect definition; there is no fallback binary arity. Memory
word types do not prove pointer roles. `runtime_pipeline` owns at most the input
and next transformed body, releasing the input after a successful replacement;
failure must not mutate the retained function or fragment.

[Persistent roots](PERSISTENT_ROOTS.md) adds checked result roles and entry
status without widening `runtime_ir.Function`. Scope annotations lower only on
the whole-module admitted route. Each allocation's counted lease belongs to one
journal slot; moves preserve that owner and copied slots retain independently.
Lease retirement clears the slot/header links before releasing. The reserved
cycle link cannot serve both the journal and a cycle queue simultaneously. A
slot that provably keeps one value until its frame closes covers duplicate
stores, publications and slots of that value. A lexical frame that owns nothing
loses its open/close but keeps its collector safe point. Both proofs use exact
copies and current executable control flow, never pointer bits. Checked globals
and mutable static reference fields publish through one typed module owner
table. Scalar fields never add edges. Optimizer context includes root mode and
owner-table geometry; start bodies cannot reuse an old table size. ABI 3 private
entry/leave hooks preserve the public value set and copy numeric results before
leave. [Suspended ownership](SUSPENDED_OWNERSHIP.md) admits exact generated host
imports and checked request graphs with the same counted journal through JSPI.
Unknown imports outside the checked ownership contracts reject production
emission; they do not enable a tracing fallback.

Optimized body captures own their inputs and outputs. Reuse requires exact local
instructions and types, called bodies, call signatures, arena roles and
completed callee lifetime facts. Compute summaries in deterministic order before
selecting cached bodies; cache hits must not change recursive summary
observation order. Failed assembly discards its candidate capture and preserves
the previous one.

Function positions are relocations, not body identities. Relocation reuse checks
the complete direct-call graph, including cycles, imports, globals, signatures
and every completed lifetime summary. Each old call target must map consistently
to one current target. Rewrite only an owned output copy; ambiguity or bounded
proof exhaustion declines reuse.

Optimizer captures have their own bounded 16,384-record / 8 MiB query index;
generic query tables retain their smaller budgets. An unsealed or saturated
index still falls back to ordinary preparation. A retained final-body RC verdict
also requires exact arena, cohort and fixture-helper roles in addition to the
complete optimizer correspondence; module-level ownership admission still runs.
Encoded function bodies occupy one owned buffer whose payload and allocated
capacity are capped at 8 MiB. Reuse requires an unchanged physical body and
ordinal, exact function-index mapping, globals, section counts, root/RC/wide
lowering modes and resource-retirement import. Every other body encodes normally
and complete section publication remains unchanged. These RC/encoding caches are
absent from restart archives.

Compilation tiers belong to the session and to optimized captures. Development
mode may omit scalar replacement and automatic vectorization, but never
checking, evaluation or required cleanup. Cross-tier optimized bodies cannot be
reused. Optional machine-code sharing compares complete instruction/type
sequences; hashes only select candidates. Source/evidence identities, logical
fragments and indirect table slots remain separate. Public functions retain
distinct Wasm identities. Every source body is independently prepared and
retained before sharing compares final ownership-aware machine bodies. Shared
emission never bypasses qualification or prevents a separated identity from
reusing its exact prepared output. An absent output still requires preparation.

Concurrent optimization borrows only immutable functions and fully prepared
lifetime summaries. A compact queue contains only outstanding optimizer or RC
jobs, ordered by descending instruction count with deterministic ordinal ties.
Each worker owns a bounded reusable scratch arena and clones surviving output
into the synchronized parent allocator. Every job joins before output
publication, failure cleanup or owner destruction. Small workloads stay serial.
Scheduling cannot change emitted bytes or cache validity.

The experimental optimizer archive stores owned portable values, never native
pointers or allocator capacities. Compiler identity, bounded decoding and a
checksum protect the format; they do not authorize semantic reuse. Every loaded
body still requires the ordinary exact matcher against fresh machine inputs and
completed callee lifetime facts. Automatic disk-cache loading uses these same
admission rules; finding a file never proves semantic validity.

A backend checkpoint also owns eligible principal-query type/row results and
their closed call evidence. It contains no Core pointers, native capacities or
evaluated values. Exact ordered Core/catalog and symbol/producer images
(including literal bits) precede dynamic input validation. Re-intern imported
closed evidence into the current session, validate all targets and reserve all
publication capacity before publishing any memo or call proof. Providers,
generative identities and unbounded graphs decline. Source-image equality alone
does not authorize a query whose observed inputs differ. Every lookup clears the
preceding lookup's borrowed input key, including an in-memory hit.

Portable nonempty results validate every source variable and effect-row
variable, reject duplicates and import every evidence graph into the new owner.
Complete dynamic input recording is required. Failed imports publish no memo or
call certificate; ordinary compilation remains available.

Only a committed successful revision can export a checkpoint. Export never
advances its revision; failed edits preserve the last successful export. Loading
is optional, bounded and compiler-versioned; unsupported or corrupt candidates
fall back to fresh work, while allocation failures propagate. Source and runtime
evaluation still run. Automatic persistence is best effort: cache read, decode,
encode and write failures (including allocation failures) may discard only the
optional candidate, never a successful compilation or the last complete file.
Atomic replacement publishes complete bytes after a successful build or
committed revision. The server saves its first successful revision and the
latest one at graceful close. Explicit checkpoint import still propagates
allocation failure to its caller.

Checked scalar element layouts select pointer-free array allocation and list
leaves. The descriptor carries this fact through cloning, structural operations
and conversion. Reference-valued elements use typed owning fields when the whole
module is admitted; incomplete production ownership is diagnosed. Machine i32
alone is never evidence that a word is scalar. Runtime list branches remain
pointerful.

Flat products and structural records with 1–16 checked scalar fields retain
consecutive payload storage. A generator-owned numeric layout plan also packs
nested products, records and public, non-opaque nominal values. A sum has at
most four constructors and stores a discriminant plus the largest scalar arm;
nested sums use the same guarded plan. Bounds are sixteen physical words,
thirty-two object nodes, sixty-four logical leaves and sixteen levels.
References, usage, hidden or open storage and exhausted proof bounds decline.
Plans contain stable layout IDs, never borrowed inference-store or source
pointers.

Source lengths count rows; indexing, overflow checks, copies, conversions and
edits use the same checked stride. Constant serialization matches physical
record field names and nominal payloads. Observable extraction reconstructs an
owned object tree, with children initialized before parents; no interior pointer
escapes. A complete checked scalar projection path may borrow a packed row,
including through checked indexing and a known immediate reader. Up to four
recoverable selected-reader targets may receive guarded direct calls with the
original selector/environment and an owned indirect fallback. Unknown calls and
escaping values materialize ordinary owned values. Scalar replacement keeps its
own proof. Generated temporary rows retire in normal root scopes of at most 32
rows, after scalar words have been copied; older captures and destination
storage remain owned outside that scope. Full and partial batches preserve
callback order and failure cleanup.

Raw word copies preserve floating-point bits. List descriptors and tree ranges
count storage words; typed emission converts logical counts and positions and
handles leaf boundaries. Intermediate word edits stay private until the whole
row is published. Numeric host-array signatures remain unchanged; structured
host cleanup copies reconstruct checked logical records and nominal values
without guest aliases. [Numeric layouts](NUMERIC_LAYOUTS.md) specifies the
bounds, call ABI and separate allocation-free-boundary limitation.

[Shared and cyclic ownership](SHARED_OWNERSHIP.md) specifies typed
strong/borrowed roots, iterative destruction, suspension ownership and localized
trial deletion for tasks 030–035. Production source compilation uses counted
ownership with localized trial deletion. Legacy tracing is isolated to explicit
partial-runtime fixtures; it is not a production fallback.
[Typed RC transition](SHARED_RC.md) retains the admission history and shared
retirement rules.

Wasm values live in nonmoving linear-memory blocks with free lists. This does
not use the Wasm GC extension. Exact counted edges and root journals preserve
owners; iterative destruction releases acyclic graphs. Legal strong cycles use
localized trial deletion. Safe points consider allocation/removal traffic, with
a minimum of 64 KiB and an additional 64 bytes per surviving visited vertex,
capped at 262,144 vertices. Forced drains remain ownership-boundary operations.
An exact `no_cycle` proof covers an object's entire reachable graph for its
lifetime, including future publication; being acyclic at one instant is
insufficient.

An acyclic value, an entry that adds no cycle candidates, and an arena that
executes no graph collector are distinct claims. A program certificate must
cover initialization, every entrypoint, persistent owners, callees and host
contracts in the same arena. A local allocation proof or an observed zero-scan
run cannot certify that complete boundary. Collector-free execution can still
allocate and perform destruction proportional to a released acyclic graph.

Small aggregate scalar replacement requires full initialization before aliasing
and fixed field offsets. Every lexical version and loop carry owns separate
scalar locals. ABI values, captured/escaped values and GC roots remain boxed.
Each snapshot stores only its demanded fields. Demand propagates backwards
through every alias/carry edge to a fixed point; all source field values are
read before destination writes. Dropped fields still evaluate their operands.
The pass transforms an assembly copy, preserving retained symbolic fragments.
Block results include only reachable fallthroughs and branches to that block.
Outward exits stay unreachable through skipped enclosing frames; alternate arms
restore their entry reachability. A loop backedge never proves a normal exit.
Empty constructor cells carry exact symbolic tag/zero-payload facts; replacing
one never depends on mutable module data or pointer-looking scalar bits. A
private tagged join needs mutually exclusive producers and a common enclosing
loop activation before field aliases can share an owning root. Other admitted
joins keep independent field roots. Completed nested loops may transfer exact
empty constructors through single-write aliases before the live producer runs.
Live producers and child uses inside nested loops retain independent roots; raw
literal words and disabled owning mode grant no exception. Checked nonempty
field-read facts admit an absent zero alternative in private tuple/record
copies; unmarked reads, unknown uses, incomplete initialization and escapes
retain their ordinary values.

Compiler-only collection carriers may disappear in owning mode when their exact
scalar/reference fields duplicate the journal without adding roots. Only the
root argument of collect/recycle is admitted. Observed, incomplete, unknown or
escaping carriers preserve all their stored children. Removed empty constructor
facts are consumed with their static address, so a later pass cannot reinterpret
the inserted scalar tag as another static cell.

Copied field slots need no additional edge if every publication is zero, an
explicit relocated static address, or an annotated initial allocation held by
the enclosing function frame before any source scope or control starts. This
proof follows all writes, branch results and parallel copies. It never infers
static or reference identity from scalar bits. Machine-observed slots stay.

Nested child replacement proceeds while allocation sites strictly decrease.
Admission bounds loops and control nesting and compares added root publications
against removed allocation sites in each unchanged loop. One-time allocations
and cadence-only carrier allocations do not pay for per-pull journal traffic. An
unprofitable candidate keeps the established scalar/activation optimization.
Direct loop patterns containing only bindings, wildcards and products need no
failure blocks; their local definitions dominate the loop body. Patterns with
runtime tests retain the failure path. Generic iterator lowering still creates
step/cursor values, and these are not universally eliminated. Before scalar
replacement, small straight-line direct callees containing one bounded
allocation can be expanded at the call site. Admission excludes other calls,
control flow, global/host operations and reads of uninitialized locals.
Arguments evaluate once, and traps stay at the original call position. Expansion
is bounded to 96 callee instructions, 64 locals/parameters and approximately
4,096 caller instructions. Optimized-body reuse checks the full callee body; the
development tier skips this optional pass. Ordinary source inlining has a
four-node budget, expanded to 64 for aggregate results inside loops or known
callback arguments. Nesting is limited to six levels and expansion stops past
4,096 emitted instructions. These are structural cost limits, independent of
declaration names and source modules.

Resolved generic List/Array iteration may use direct private progress only when
its generated cursor, step and rest are unobservable and both selected methods
are the exact ordinary pure cursor producers. The resolved selection preserves
immutable Core and publishes the cursor's owned collection edge before reuse.
Unknown methods, observable progress, packed rows and bounded-proof exhaustion
retain the written protocol. Exact producer-body reads currently force the
containing artifact code job to regenerate. Private List traversal storage is
sized from the checked root height; only its descriptor word owns a reference,
and pending node bases borrow the descriptor's tree.

An exact empty collection cursor with the ordinary pure next method returns its
nullary empty constructor without compiling the unreachable element payload.
Receiver evaluation remains eager. Admission checks the exact cursor producer
and next bodies and the empty literal; custom methods keep their written path.
The producer reads force fresh artifact code. This preserves unresolved language
types and never treats an unknown word as scalar or reference.

Word-element cursors own a leaf base and its logical start, separate from the
collection's lookup cache. Forks only consult that shared cache on a leaf
crossing. The four-word cursor uses the 48-byte allocation class with the
32-byte ownership header. Serialized cursors start without a cached leaf. Every
stored pointer remains an allocation base and published cursors are initialized
once, never mutated. Packed-row cursors keep logical positions with a private
leaf cache whose base counts words. Direct loops retain their own leaf span and
a bounded stack of pending right subtrees. The private stack roots the original
collection and is cleared before use; its references are allocation bases. Each
tree edge is visited at most once, independently of descriptor-cache changes.
Each request consumes the immediately next leaf: direct loops read every word in
order, including fragments of crossing rows. Stack-position locals may contain
private interior addresses; the stored collection and subtree references remain
allocation bases. The balanced tree's word bound fits within 64 stack entries,
and a checked overflow traps instead of writing past the private storage.

Scalar-only row views use transient Wasm address locals while that collection
root remains live. They never enter source values, captures or heap fields. A
nonempty loop activation over multi-word rows allocates one scalar buffer of two
rows before its first iteration, so no allocation call sits on the per-leaf
path. Rows crossing leaves are copied in raw words into its second half. When
two leaves hold the row, two copies of one row width each end at their
fragment's end: the later leaf's block lands first, then the earlier leaf's
block overwrites the row's leading words and spills only into the first half.
Their discarded leading bytes may come from headers or neighboring objects, but
never from below the 256 reserved bytes or past a fragment's end. A row spanning
more leaves copies exact fragments with sizes selected from the checked row
width. Projection offsets come from the canonical flat layout. The buffer is
reused only after the previous view's last possible use. The inner row loop is
bounded by the current leaf; the outer loop handles crossings and the final
logical length, recovering the logical row index only at a leaf boundary. Empty
loops allocate neither buffer. Normal exits, breaks, returns and cancellation
release private traversal storage exactly once; optional cleanup skips
unallocated storage. Serialized cursors start uncached and retain
allocation-base fields.

After lifetime lowering has consumed pointer provenance, a straight-line U32 sum
may combine exact adjacent four-byte fields using vector loads and wrapping lane
addition. Every removed temporary has one definition and one read. The
transformation accesses exactly the original bytes, retains scalar tails, and
cannot cross cleanup calls or control edges. Floating-point addition retains its
original order. This pass must not move ahead of lifetime analysis.

Numeric construction proofs may use private locals defined independently on each
lane and unconditional exits from proved lexical blocks. Checked complete F32
row loads may share four same-factor products; scalar additions keep their
written order. Memory writes, calls, escaping control and exhausted proofs take
ordinary lowering. Transformed bodies own their locals/instructions without
mutating retained inputs. See[numeric SIMD qualification](NUMERIC_SIMD.md).

`function_facts` memoizes bounded source-body facts within one Generator owner.
Unknown dispatch/calls remain unknown, and inlined bodies retain the ordinary
executable dependency reads. A collection of up to eight scalar elements can use
locals when all its uses are finite traversal or intrinsic length reads;
literal-producing helpers and admitted consuming helpers share that path.
Elements and arguments evaluate once in written order. Captures, merges,
loop-carried collections, updates, returned values and opaque uses remain boxed.
Small-collection uses also justify the existing 64-node inlining budget.

`exact_builder` proves a private append region with up to four rectangular
finite generators. Bounds cannot read region binders, allocate, trap or perform
effects. The intermediate list must never escape or be observed. Admitted
regions allocate their final List or Array directly; count overflow uses the
ordinary path with its original failure order. Reference storage is cleared
before element evaluation. Effectful regions remain ordinary builders.
Production packed collections use the checked flat and nested row rules above.
The earlier layout-only recursive fixture is not the authority for nominal
packing or ownership.

`ragged_builder` admits dependent bounds and filters using already selected
operation facts and bounded capture-free primitive forwarding spines. Exact body
dependencies invalidate changed adapters. A count probe borrows immutable inputs
and uses bounded traversal scratch; exhaustion resumes ordinary building.
Runtime filling reuses final-storage allocation and ownership. Staged counting
publishes no values and consumes no source fuel; ordinary filling preserves
every source charge, reserves exact private child handles and publishes once.
Neither scratch pointers nor borrowed interior row views enter published values.
See [Ragged builders](RAGGED_BUILDERS.md) and its
[qualification](../qualification/RAGGED_BUILDERS_QUALIFICATION.md).

Executable fragment validity records each inlined source body and every static
value root. Exact source/catalog dependencies and complete
value/evidence/capture graph comparison authorize reuse; unsupported providers
and generative domains rebuild. Rebuilt dependency seeds may offer old pinned
fragments for admission. Candidate failure must preserve the last successful
revision and its owners. Within one compile, code and principal/query admission
share immutable semantic validation arrays through independently released
leases. Source owners, current Core, allocator and admission options must match;
executable body/value checks remain separate.

Successful revision candidates may retain frozen-Core/dependency validation
certificates. They own the validated module stamps and exactly the foreign
binding bounds and symbol/source bounds observed by validation. Retained pins
are checked by generation token: a pin holds while its module still names the
pinned buffers, since Core is immutable once pinned, and a view inherits a token
only from those buffers or from exactly equal contents. The opt-in
`validate_pins` option also recomputes each pin's Core digest; checkpoints store
digests, never tokens. A certificate saves validation work; it grants no
interface, value or executable reuse. Only successful publication can make the
new certificate available to a later revision.

An already completed scalar constant no longer blocks its enclosing code
fragment when source admission, layout, scalar kind and bits match. Admission
never evaluates that constant. Replay records the ordinary constant job and
preserves evaluation counts; aggregate data and runtime globals remain separate.

Optional semantic workers reconstruct independent closed-call judgments in owned
Sessions. They borrow immutable source, scalar inputs and validation facts, and
copy all importer maps into private storage. They never share Gate reference
counts, solver state, evaluated values or diagnostic publication. Every worker
joins before the caller validates and publishes results in original input order.

The opt-in ready-component scheduler follows the same private-owner boundary.
One recursive component is one job. Exact canonical Options, closed type/effect
inputs and copied capture interfaces enter private Sessions; live value handles
and caller variables do not. All workers join before the coordinator imports
results into a staged evidence owner. Key validation and capacity reservation
precede allocation-free publication of every completed member. Source reads
touching active coordinator inference return to the serial SCC path. Completed
independent jobs and current-query certificates survive sibling failure without
granting executable or artifact admission. See
[SEMANTIC_JOBS.md](SEMANTIC_JOBS.md) for bounds, cancellation, source-unit
limits and qualification.

Static closure keys retain binding-to-value roots. Admission compares the whole
captured graph and records only proven old-to-current value correspondences; it
never clones an unvalidated value to make a key match. Dynamic capture slots
still require known layouts. Static generic slots may remain erased because
their complete evaluator graph supplies the code identity, not a reusable
principal scheme. Capture environments evaluate and store dynamic arguments once
in source order.

Refinement reuse records live in the Context-owned typed query table. Local
lookup preserves newest-first order; retained lookup preserves oldest-first
order. Hash buckets select positions, while exact source, shape, seed and
dynamic fact gates decide hits. Builders own complete dependency/result slices;
reserve all table and replay destinations before allocation-free publication.
Explicit record, payload, buffer-capacity and lookup bounds decline optional
reuse on saturation. Numeric handles remain scoped to their evidence/Context
owners. See [REFINEMENT_QUERIES.md](REFINEMENT_QUERIES.md) for limits and
qualification.

A projected principal query may retain empty or nonempty type/row results when
its source inputs and dynamic observations match. Nonempty results are imported
into the current owner under the existing bounded principal type/row checks.
Source admission requires either the complete input projection, or a complete
record of exact consumed declarations including the root. Both paths require the
entire ordered type, nominal and effect catalog and producer namespace to match.
A bounded Session-owned containment index may attribute a nested closure,
suspension or local binding to its exact containing global declaration. It
confers no equality authority: replay still validates that declaration, its
catalog and dynamic observations. Ambiguous ownership, incomplete walks and
unknown observations retain the complete principal input image of their source
module. Named declaration origins use unique owned spellings within an already
paired unit and the same binding ordinal. Duplicate names or moved ordinals
decline. An unchanged declaration may translate all diagnostic positions by its
origin's byte delta, including nested parameters, captures, patterns and field
projections. Every graph ID, edge, payload, type and non-position metadata field
remains exact. Inconsistent relative movement declines. Legacy nameless Cores
retain exact positions. This correspondence authorizes principal-source proof
only; whole-module executable admission remains separate. Unknown observations
still decline the narrower path. A graph whose builder proves all non-root
scopes contain imported types only can use the exact semantic-catalog gate;
source receipts keep their existing foreign-source rejection. No source
certificate grants executable or value reuse.

Principal source observations distinguish a collected body from a consumed
checked interface. Only the collector's existing checked-scheme branch may
record the latter. It observes the entire transitive requirement-header graph,
including producers without explicit leaves. Admission proves the same unique
callable origin, exact schemes, public binders, closed rows, flags, requirement
diagnostic locations and semantic catalogs in freshly checked Core. A body read
remains independently authoritative even when the same declaration also has an
interface read. Interface equality never admits old executable code, evaluated
values or bypass solving outstanding requirements. Both observation kinds own
bounded storage; principal archive key v9 includes the transitive interface
records. The recorder's deduplicated output is also its bounded traversal queue.
Unprojected external alias chains decline this optional observation proof.

Closed operation-argument certificates may follow an exact immutable label span
across different chronological row headers. The existing four fallback slots
carry this correspondence; no new allocation or approximate content match is
involved. Tails resolve first and argument depth limits remain live. Physical
writes, rollback and generation saturation revoke the certificates as before.
Rebuilt effect rows may share a label slice already owned by the same store.
Each receives its own row header, tail and cursor; external slices are copied.
Rollback discards later headers and spans without changing surviving rows.

Executable admission memoizes successful structural imports of named requests
and closures without static captures, by old job ID within one exact importer
and destination generator. It never memoizes failure or complete job admission.
Static reads, constants, captures, operands and publication checks remain live.
Capture matching prepares a multi-root graph once, checks every current value
with shared alias maps and independent per-root depth walks, and retains new
anchors only after all roots succeed. Decline and OOM roll back new anchors.
Source-only capture plans are bounded to 64 plans / 65,536 value positions in
one exact importer/gate pair; they never cache a current-value match. Graph-copy
temporary buffers fall back to the heap above their stack capacity, and only
destination-owned arrays survive publication.

Declaration projection reuses one generation-tagged visited workspace per module
pair. Declines and OOM cannot leak visited marks into the next scan; generation
exhaustion clears the tables before reuse. Static-key matching uses the existing
source-value query scratch and its exact owner/generator/session/gate/policy
guards, clearing touched entries on success, decline and OOM. Region-local
scheme membership indexes copy/sort immutable lists above 16 IDs, keyed by Core
owner and list span, bounded to 64 lists / 16,384 IDs. Small lists and saturated
admission retain linear membership and caller ownership.

The completed-query plan table may memoize only immutable source admission for
its exact old/current owner pair. Every query still checks configuration,
resource limits, current values, dynamic proofs and negative observations.

Call inputs record both presence and absence with owner-translated signatures.
An initially empty validated-call table compactly proves all external negatives;
otherwise each consumed lookup is recorded. Nominal memo inputs retain absence,
true and false separately; internal writes preserve the final value. No value
evaluation, nested specialization or unrecorded runtime read may enter the key.
Reserve all memo capacity before publication. Ordinary evaluation still runs and
reports errors; executable admission has its own source/value checks.

Closed call publications are optional memo outputs of that completed query. An
individual proof that cannot be translated under the existing type/depth checks
is omitted; its next use performs ordinary checking. This does not decline the
independently admitted result or publish the old evidence ID. The next capture
owns only successfully translated publications. Scalar and nominal inputs,
source admission, result admission and atomic memo publication retain their
checks. Principal statistics distinguish projected owner, result,
missing-recording, dynamic-input, image and importer declines;
`call_publications_declined` counts omitted memo outputs separately from query
declines.

The recorded region includes the independent summary jobs it drains: their
reads, publications and consumed jobs pass through the same recorder, so their
results are recorded work even when they publish no validated call. A job
finished outside that recording must match a recorded ordinary call proof or an
exact completed-summary key and result. Supported summary keys contain the
source target, closed argument product, deferred-member mode and query options;
lexical, result-directed and source-interface jobs decline this import. Joint
recursive summaries remain completed memo judgments, never global validated-call
certificates. Optional summary outputs are translated and may be omitted under
the same ownership rule as call outputs. Portable principal archive version
eight owns these inputs and outputs and still requires the complete source
image. Portable summary inputs must translate and match exactly. An unsupported
optional summary output is omitted without discarding the admitted principal
result; its next use performs ordinary checking. All allocation and required
input failures retain their existing behavior. A principal-graph description
detaches the recorder but reports nominal memo observations in order. Owned
module observations are unique, bounded and validated before archive exposure.
Exact named-source results may remain valid independently of these broader
observations; unverified memo outputs are neither replayed nor carried into the
next capture.

Operation-row normalization caches at most 64 answers per solver. Every lookup
matches the resolved row, historical cursor, depth, depth limit, and both type
and effect mutation epochs. Writes, physical edits and rollback invalidate those
epochs; saturation disables reuse. The separate positive row certificate may
cover immutable operation arguments beside an open tail, because tail resolution
runs first. Only a closed tail can certify an entire closed type. Positive row
certificates use a solver-owned dense index grown at the fallible resolution
boundary. Infallible construction uses a four-entry fallback. Generation and
physical-epoch checks invalidate both stores on rollback or mutation; recycled
row IDs cannot restore discarded proofs. The sidecar is released with the
solver.

Positive operation-argument certificates share the same generation and physical
epoch guards. They record maximum closed argument height and whether arguments
exist; no-argument operations retain their distinct depth behavior. Operations
with symbolic instances or unresolved arguments cannot acquire these proofs. The
sidecar grows only at a fallible resolver boundary and does not escape its
solver. Historical type/effect lookup still selects the first successor at or
after a cursor; checking the last write may prove there is no successor.

Operation interning uses bounded structural argument fingerprints only to select
candidate chains. Exact equality and oldest-match priority remain authoritative.
Physical mutation and rollback revoke the index generation; projections and
saturated generations keep the ordinary comparison path. Closed DAG equality may
deduplicate visited pairs only after positive closure certificates exclude open
and cyclic graphs. Wide record lookup retains first matching field names, and
effect equality preserves operation multiplicities and argument checks.

Frontend graph correspondence distinguishes constructor storage sharing from
binder identity. Equal immutable constructors and rows may have different
physical sharing; type variables and row variables still require injective
correspondence. Work/depth bounds, catalog checks and exact node contents remain
required. A frontend match grants no executable-artifact authority.

Selected-query fingerprints include source, options and depth; cross-owner input
and expected handles remain graph comparisons. Session-local canonical keys may
also discriminate mode and expected handles in their own owner. A lower-bound
admission check may avoid allocating an optional replay payload, while final
capacity checks and real allocation failures retain their original behavior.
Temporary import arrays may use bounded stack scratch; interned evidence and
published results always copy into their durable destination owner.

Effect unification walks immutable label-span views. A left remainder keeps its
chronological cursor; extracting a right label resets that cursor just as
ordinary extraction does. Repeated operations, ordered substitutions, rollback
and the work limit retain their original behavior. Publishing fewer temporary
row headers must not collapse distinct historical variable views.

## Frontend interface

`token.zig`: `Tag`, `Token { tag, start: u32, end: u32 }`. `lexer.zig`:
`lex(allocator, source) !Result`, where Result owns a flat token array and
diagnostics; `deinit(allocator)` releases it. Preserve comments, numeric/Unicode
errors and layout behavior from source preprocessing.

`ast.zig`: `Id = u32`, absent ID zero; `Span { start: u32, end: u32 }`; `Tag`
with semantic syntax roles; compact `Node { tag, a, b, c }` and separate source
spans. `Tree` owns node/span/extra/root arrays and diagnostics. An extras list
is always `(start, len)`, never a head/tail. `Tree.node(id)` and `Tree.span(id)`
read immutable entries. Names are numeric symbols. Literal numbers carry exact
U32 or binary32 bits.

`parser.zig`: `parse(allocator, source, tokens, symbols) !ast.Tree`. Full
surface syntax is separate from semantic admission. Preserve import/declaration
order, fixity and written evaluation order. Grammar keywords `froM`/`wherE` are
private frontend markers; source accepts contextual `from`/`where` without
reserving them everywhere.

The default `$` parses to ordinary application at precedence zero, right
associative. It does not route through a generic helper: primitive arity, scoped
callbacks and ownership therefore use the parenthesized call path. An explicit
local or inherited `$` fixity still selects ordinary binary operator dispatch.
The prelude does not override this default.

The following task contracts describe the retained legacy backend. Language
tasks are retired from the owned-storage model, which uses copied-packet host
workers. These constraints remain regression requirements until the legacy task
implementation is removed; they grant no ABI 8 task authority.

Spark expansion retains an unbound `task_region` leaf until checking. It has no
source spelling and resolves to the exact active task-scope parameter, including
under local shadowing. Ordinary nested lambdas do not inherit that permission.
An ordinary scope wrapper requires a once callback universally quantified over
its fresh region. That region cannot occur in the callback's result or effects.
The primitive creates the region when the wrapper executes; forwarding uses
ordinary calls and retains the callback's rank evidence. The exact
`func body => return @task.scope body` marker is checked against its immutable
Core body. Neither the marker nor a physical closure layout certifies arbitrary
callbacks or permits a scoped result to escape.

The exact `func group => return func action => return @task.spawn group action`
body has a separate spawn contract. Its group parameter is symbolic; the action
has once usage. Frozen admission validates both formal references and checks the
actual action at every completed call, including aliases and partial
applications. These callable values cannot flow into arbitrary data or
higher-order inputs. A partial call retains its already evaluated group in a
private carrier; final emission uses the actual action's capture descriptor.
That carrier never grants authority through an ordinary indirect invocation.

Receiver helpers retain a `task_receive` type/effect predicate until the input
shape is known. Its generic form requires the exact consuming body or a checked
alias; arbitrary polymorphic bodies gain no affine authority. Frozen admission
reconstructs the input/result relation and every latent row. Collect-all passes
an array of `(task ID, descriptor ID)` words to the guest bridge and publishes
result-envelope slots only after all selected results and their resource
journals transfer. The host never interprets source payload layouts.

Document exact node fields in ast.zig before checker/backend consumers use them.
Lambda fields must expose parameter, annotations, and body. Declaration fields
must expose name, annotations, body and export modifier. No consumer should
recover semantic structure by reparsing source.

`check.zig` bounds each module's inference with
`ModuleOptions.max_inference_transitions` (1,000,000 steps by default).
Exhausting it rejects the module with one `inference_budget` diagnostic at the
innermost declaration being inferred (a solved field's owner, else the active
global, else the top-level declaration), naming that declaration and the budget.
The partially inferred engine is discarded; no other diagnostic from that module
is kept. Rejected modules may have empty declaration catalogs; project export
handling must preserve the diagnostic without assuming sentinel entries exist.
The budget is not a project or CLI setting. The `budget-fixture` test executable
runs these same CLI and server paths with a build-local 256-step default and a
distinct compiler identity. Routine guest laws use it for rejection and
recovery; `deno task test:compiler:stress` keeps the production million-step
exhaustion regression.

## Semantic and backend boundaries

`types.zig`: an owned compact type table and chronological constraints with
occurs checks, rollback and cursor-relative resolution. Invalid inference is a
diagnostic; unsupported features must explicitly decline. Frozen principal
schemes belong to declarations, instantiated evidence belongs to uses.

Effect-row resolution may retain a followed prefix across appended writes, but
must recheck its terminal open tail. Prefix row IDs are invalidated by physical
rollback. Chronological version shortcuts skip only empty-label intermediate
rows between already selected first successors; each target is a later version
with the same birth stamp. A suffix rollback or recycled target invalidates the
shortcut. Saturated epochs disable these caches. Neither cache changes label
order/multiplicity, cursor selection, occurs checks or independent row identity.

Recursive inference uses exact region-local body edges and heap scheduling.
Adding a late selected edge may merge components; restart unfinished joint
solver state before any member becomes visible. Publish a component's closed
interfaces together, while independently completed dependencies keep their
proofs. Open recursive instances share their monomorphic source root; closed
polymorphic instances require equal complete interfaces. No component key owns
or exports a solver variable. Summary scheduling has its own bounded transition
budget; exhausting an optional summary declines it and resumes ordinary bounded
inference without spending executed evaluation depth or fuel.

Frontend global bodies stay on their component stack after body checking until
selection, qualification and scheme predicates stabilize. Dependency discovery
respects lexical shadowing and uses an explicit worklist. Scheme predicates and
qualification diagnostics remain locally owned until every member can publish. A
queued selected method keeps an ordinary field obligation and yields to its
body's scheduler; an active recursive method retains its receiver requirement.
Source diagnostics retain their occurrence order. Allocation failure releases
all frames, staged predicates and diagnostic payloads.

`check.zig`: `check(allocator, tree, symbols) !Checked`; Checked owns expression
types, resolved local/global identities and diagnostics. Validate unused source
declarations too. Report unsupported semantic features explicitly; no silent
fallback or pretending an unsupported construct is valid.

A branch merge is binary: one result binding chosen from the binding of a then
arm or an else arm. `if` lowers to `if_stmt` and `if let` to a two-arm statement
match. A statement `case` whose `do:` arms rebind enclosing locals keeps that
shape as nested two-arm statement matches, keyed by arm syntax: level k tests
arm k and otherwise binds every input once to a fresh Core local for level k+1;
the last level tests the last two arms, and a lone arm falls back to its
incoming versions. `Checked.statement_arms` names the arm blocks whose
statements lower inline as their level's suite, like an if branch, with a direct
`break value` reduced to its discarded value. Exiting arms join no merge.
Consumers therefore never see a merge with more than two arms.

Typed-hole snapshots own a bounded flat diagnostic graph and the strings inside
its node, edge, binding and requirement arrays. Cloning copies each nested name;
cleanup frees those names before the four arrays. No snapshot borrows source
storage or live inference tables. Capture the nearest 32 unshadowed bindings,
with one additional binding indicating truncation, without quadratic scope
lookup.

Dispatch explanations (`dispatch_explanation.zig`) own their operation, member
and operand strings. The checker attaches one to the diagnostic it has just
appended, built from member tables and resolved operand types without further
inference; speculative rollback frees the payloads of the diagnostics it drops.
The evaluator records a plain `DispatchRecord` inside its diagnostic, so copied
and restored diagnostics carry it without ownership. Its evidence names the
failing Session's store, and the backend spells it into `Result.explanation`
before that store is released. Explanations never change selection, its order or
which diagnostic is reported.

The CLI, native checks and executed-Wasm tests are the production gates.
Validate all declarations, including unused ones. Keep effects, staging, guest
ABI and fresh-versus-retained output checks intact during performance changes.

The Session-local canonical specialization cache owns its exact capture keys,
complete observation receipts and created value/child deltas. It never owns a
whole Session snapshot and never stores solver nodes. Its immutable evidence,
closure mapping and record-layout handles refer only to the same live Session. A
hit reconstructs fresh output values around the current capture handles after
revalidating reads. All publication capacity is reserved first; the final graph
and proof-map commit allocates nothing. Mutable creation state and unsupported
observations decline. Local canonical plans are not portable artifacts; existing
portable receipt import must prove source pairing and remap all owner handles.

Region allocation meters belong to the heap-stable leased Arena. Solver and
scratch adapters never point into a returned-by-value region and reset only on a
new exclusive lease. Logical client requests overlap backing block requests and
are reported separately. Capture collection retains handles, reacquiring child
storage after recursive growth. Frozen publication prepares scratch-owned edge
replacements, reserves all durable arrays, then reacquires/copies the original
span once; no scratch type ID or temporary allocator pointer enters the result.
Owned snapshot metering preserves the read-only copy API and returns slices
freed by its original backing allocator. See
[semantic allocation ownership](SEMANTIC_ALLOCATION.md).

Row/layout conversion, mapping export and certificate maps may use 512-byte
stack scratch; scalar replacement uses 2 KiB for temporary analysis. Overflow
uses the original allocator and remains subject to allocation-failure checks.
Interned evidence copies its inputs; exported mappings and scalar-replacement
output always belong to the destination allocator. No returned slice or retained
allocator points into local scratch.

The shared query tables retain distinct selected, principal, source-description
and open-residual claims. A completed selected receipt pins its evaluator owner;
a principal result never includes caller-selected implementations. Local source
templates own copied type Stores and freshly instantiate binders. Cache owner
and units pins stay outside canonical key data. Ordered fact validation and
bounded lookup precede every optional hit; budget exhaustion takes ordinary
checking. Private unsupported-source memos never become successful records.
Portable principal candidates remain archive ordinals within an immutable Reader
lease until full source/input/import/publication validation produces current
evidence. Their common index preserves wire order, and its lazy construction
releases every partial record on OOM before retry. See
[the migration and qualification](SPECIALIZATION_PRINCIPAL_QUERIES.md).

Successful revision inputs move into a typed source-validation record without
copying source bytes. Checked Core certificates own exact namespace/graph and
foreign-bound images and grant only validation reuse. Singleton source owners
retain their separate lifetimes and ordinary admission gates; optional oversized
certificates rerun validation. See [the qualification](SOURCE_VALIDATION.md).

Executable fragment and optimizer queries own complete read sets and result
ordinals within an immutable capture lease. Their shared table is sealed in
source order only after complete job/output ownership is established. Fragment
lookup preserves oldest-first order and its exact source, selected evidence,
capture, static-value and chronological replay gates. Optimizer lookup preserves
newest-first relocation order, exact instruction/signature/context comparisons
and completed transitive lifetime checks. Unsealed or saturated tables decline,
including the same-position optimizer path. Semantic interface stability never
certifies executable consumers. See [the qualification](EXECUTABLE_QUERIES.md).

Executable capture indexes have a separate 16,384-record / 8 MiB retained
capacity budget so moderately sized complete captures can be sealed. The generic
semantic query default remains 4,096 records / 2 MiB. Refinement Contexts use a
separate 8,192-record / 8 MiB buffer bound (CT113); their 16 MiB payload and
4,096-position per-lookup bounds remain unchanged. Exceeding any bound still
declines reuse.

Same-position optimizer invalidation scans local observations once, then walks
callee-to-caller edges until every changed dependency has invalidated its
callers. The shared bounded relocation budget charges graph storage and visits;
exhaustion clears positional admission and unfinished candidates remain misses.
The worklist changes neither ownership-context admission nor transitive input
proofs. See [retained assembly qualification](RETAINED_ASSEMBLY_WORKLIST.md).

An exact pure generic collection-length body may execute without reconstructing
open element interfaces. Its checked body and header establish that
independence; ordinary method reads, invocation and fuel remain required. This
grants no element authority. See
[collection shape members](COLLECTION_SHAPE_MEMBERS.md).

Portable principal and optimizer records travel in typed sections that name one
claim, kind, schema and interpretation version. Decoding validates every
ordinal, evidence edge, body operand, control frame and record/input
correspondence before exposing an owner, then rebuilds native indexes from the
owned payload. Unknown versions or claims and corrupt or forged payloads are
optional-cache misses; no partial record survives a failed decode. Refinement,
canonical specialization, local templates, source validation and executable
fragments stay owner-local. See [portable query records](PORTABLE_QUERIES.md).

A checkpoint may also carry a complete previous-revision semantic owner: exact
checked Core per unit with certificate bytes, the namespace, evaluator snapshot,
slots, field locations and completed selected receipts. Decoding validates the
namespace, every Core graph and stamp, every snapshot ordinal and receipt before
rebuilding a Capture whose pins name the decoded Core. It serves only as the
query predecessor of a compile with no in-process previous revision, and the
ordinary Gate, Importer and Plan still admit each receipt against current
source. See [persisted semantic artifacts](SEMANTIC_ARTIFACTS.md).

Artifact pool fields are leased. A capture compares each plain pool slice with
the previous revision's leased slice and retains that lease when the content is
equal, copying otherwise; leases are taken during candidate preparation and
released by failed, rejected or discarded candidates, so commit stays
allocation-free and the published revision is unchanged. Captured slices are
immutable; a lease names one allocation, never a revision. Code that replaces a
pool slice must release its lease, never free it. See
[revision deltas](REVISION_DELTAS.md).

A retained fragment may replay an aggregate constant child when the current
value is already evaluated and its complete graph matches the old one; the child
is re-serialized in the current owner through the ordinary constant path, and
only the caller's exact root-address operands are relocated. Generative or
operational values rebuild their callers. See
[retained constants](RETAINED_CONSTANTS.md).

An edited module that is not structurally equal keeps the reuse gate enabled
only when its ordered semantic catalog is identical, including every operation
value entry: identity, arguments, signature, witness node and witness result.
Each entry belongs to the one declaration whose operation-value node names it;
definition equality compares the entry and scans its witness, and the dependency
walk follows it, so a changed provider, state initial value or witness dirties
exactly that declaration and its transitive consumers. An added, removed or
shifted entry still disables the gate for the program. A published dependency
certificate shares, by lease, the previous certificate's image of a unit only
when that image exactly matched the old pin and the current module is proven
stream-equal to it; every other unit is re-imaged. Matching still walks every
byte of the shared image. See [literal edits](LITERAL_EDITS.md).

A refinement receipt rooted in an edited module may replay when its root is
admitted by its own declaration: a body root by the declaration's exact
projection and identity, and a closure root when the gate recorded that such an
admitted declaration's exact projection reaches that closure catalog entry. The
receipt's facts still carry the interface cutoff: collected sources must be
exact, consumed call judgments need only unchanged identities and must already
hold in the new session. Retained executable fragments keep the transitive dirty
set, so executable callers of a changed body always regenerate. Hygienic loop
names are numbered within their top-level declaration. See
[body interface cutoff](BODY_CUTOFF.md).

Population checks every dependency within the whole project and the entry once,
as the consumer of the frozen dependencies. Published capability collections are
built children-first from each binding's recipe, so a module checked against
live dependencies publishes the same Core and interface as one checked against
their frozen interfaces, and the first edit after population cuts off like any
later one.

A build publishes only its first diagnostic, so a project check that reports one
stops after that module. A portable check rejection is published by the lane
that found it: the entry checked against the frozen dependencies, or the changed
modules checked against the seed. Portable means the diagnostic belongs to a
module that lane parsed, its text is the code's fixed message with at most a
name (no hole, explanation, purity witness, numeric fault or detail), it is no
budget, analysis-limit or dependency-failure rejection, and every loaded module
is reachable from the entry or the prelude. The modules taken from the seed are
closed under imports and checked successfully on the same inputs, and a frozen
producer publishes what a live one does, so a fresh check meets the same first
failing module and diagnostic: the premise successful retained revisions already
rely on. The published fields are identical; the unit ordinal, which is not
published, numbers the lane's own modules. Any other rejection, lowering
diagnostic or freeze failure finishes the deferred entry check with the same
budgets and body offers and takes the undivided lane, which reports it.

Receiver syntax, operators and `from` select an associated function by type,
through no named reference. A dirty associated candidate therefore dirties every
declaration whose body may resolve its member name or operator (recipe members
plus projected and updated fields and every obligation,
`declaration_dependencies.selectionMembers`) and their transitive readers; the
rest of the program keeps the gate.

A retained revision whose inputs equal the last compiled revision's except for
trivia (each changed source lexes cleanly to the same tokens and adjacency, and
size limits hold) publishes the last successful output and keeps the retained
state; the next real edit diffs against the last compiled sources. The reuse
gate compares obligations without their diagnostic spans, so shifted positions
revoke only the declarations whose node spans moved. See
[trivia-only edits](TRIVIA_EDITS.md).

## Module privacy and opaque storage

Declaration visibility is checked before publication of the public catalog.
Private declarations retain executable Core ownership but publish no names,
schemes, payload graphs or associated evidence. Public opaque interfaces expose
only nominal identity, public parameters and an exact one-word ABI/ownership
recipe. The defining Core owner proves that recipe against its private payload.
Generic recipes select a variable occurrence in the public parameter shape;
unknown or exhausted recipes cannot license a guessed pointer/F32 layout.

Opaque identity uses the original producer path and declaration name. Dependency
and backend artifact relocation translate its name handle alongside unit IDs;
reserved built-in structural identities retain their separate domain. Forwarding
preserves original kinds/targets and validates reachable producers within a
shared bounded graph walk. No private catalog can become public through a
source, dependency or checkpoint import. Delayed generic dispatch and field
resolution enforce the defining-module boundary too.

A retained semantic caller may relocate public bindings and catalog positions
only after complete original-producer correspondence. Public implementation
members additionally compare their hidden methods' flow, positional capability
parameters and owned capability recipes against complete old Core and current
Checked owners. Those views are borrowed only during comparison; returned maps
own numeric slots and unambiguous provenance spans. Private names, schemes and
recipes stay redacted at the public boundary. Symbolic associated type
projections retain exact contract/member identities and argument relationships;
they confer no selected implementation proof. Missing owners, unsupported
catalogs and exhausted bounds keep ordinary checking.

A checked associated getter remains symbolic Core dispatch. Its receiver type
retains the original nominal identity; its projection metadata grants no
physical payload view. Artifact validation continues to reject foreign opaque
construction, patterns and physical projections. Executable consumers still
rebuild after private method bodies or storage facts change.

Erasure changes physical storage, never semantic identity: scalar payload bits
and reference payload addresses pass through unchanged. There is no wrapper
cell, tag, indirection or additional owned reference. Typed physical roles
govern aggregate storage, captures, callable results and staged relocations. All
new scans/proofs own their scratch, retain only plain descriptors and obey the
existing transactional revision and allocation-failure laws. See
[qualification and current conservative reuse limits](../qualification/MODULE_ABSTRACTION_QUALIFICATION.md).

[Rolling reductions and summaries](ROLLING_SUMMARIES.md) specifies the ordinary
source APIs. Sequential folds preserve callback/F32 order; fast monoid/group
APIs require explicit pure, total algebra and consistent reducer captures.
Cached summaries retain checked reference roles and persistent versions. Their
implementation is ordinary source library code.

The source emitter may mark a fresh record, product, algebraic node, Array or
List as immutable and acyclic only when its exact layout closes over scalar
fields and other immutable shapes (`backend/acyclic_layout.zig`). Data values
are immutable and in-place writes need an owner no other value reaches, so only
State, callables, providers, cursors and erased or unknown fields can close a
cycle; they decline, as do exhausted proofs. A nominal of any unit, including
the prelude and std, checks every constructor of its defining unit, including
unused variants. Executable reuse (retained fragments, the semantic gate and
restart checkpoints) requires equal type, nominal and constructor catalogs in
every unit, and optimizer records compare complete machine inputs, so editing a
foreign definition re-emits every claim that depends on it. Array and List edges
follow their element layout. Repeated nominal layouts close an immutable
recursive type proof; they do not assert runtime pointer uniqueness. The checked
canonical allocation receives the existing no-cycle flag. Its typed edges,
counts and iterative destructor remain unchanged. Trial discovery stops at the
flag, because the proof excludes every cycle through the object. A wrong flag
could only leak a cycle, never free a live object.

Arrays with a proven reference element layout take the flag at allocation:
literals, `generate`/`fill`, exact builders, `set`/`append`/`concat`/`slice`
copies and carrier conversions. A List records the proof as bit 1 of its
descriptor's immutable word (bit 0 still freezes the descriptor), requested by a
zero row width plus `acyclic_kind` in `new` and `from_array`; an empty such List
uses its own static descriptor. Every descriptor, branch and leaf of that tree,
and an Array converted from it, takes the flag. Freezing, thawing, copies,
slices and conversions keep the bit, and a concatenation keeps it only when both
inputs carry it. Update copies without a known element layout, static constant
Lists and unknown or erased element layouts leave the allocation eligible for
candidates.

A named callable with exactly one applied argument may use that argument's
canonical reference as its environment when the checked first parameter layout
is a reference. The descriptor owns that edge directly; invocation borrows it.
Static serialization and later curry stages use the same selected layout rule.
Scalar, erased and multi-argument environments keep their ordinary boxes.
Machine signatures, typed descriptor edges and table relocation remain exact;
portable optimizer meaning distinguishes the direct representation.

A nonescaping scalar-only object may keep its fields in independent locals when
all allocations in its version/copy group have exact scalar roles. Anonymous
roots and acyclic flags for the removed object disappear; scope boundaries and
carry-slot clearing retain their original order. Unknown/owning fields decline.
Source arithmetic, eager operands and F32 bits remain exact; this grants no
semantic or value-cache validity. See
[iterator state qualification](ITERATOR_STATE.md).

A version/copy group of 16-byte scalar-only objects accessed through whole v128
loads or stores keeps one v128 local per version instead; lane loads and stores
become lane extracts and replacements, every lane written before any read. Only
in such a body, an address from outside the function (parameter, call result,
field or static constant) copied into the group loads its lanes there, and an
escaping read straight from a local (a non-helper call argument, a stored field,
a return) or a returned block result boxes a fresh scalar-only copy, annotated
like an emitted allocation, when the group is read in lanes and the box runs
outside every loop or in a loop activation that allocates the group. Any other
escape keeps the group's storage. Ordinary lifetime and root passes then own
every remaining allocation.

A private function whose parameter or result holds a proved four-lane product
gets a v128 worker in a detached assembly view, and every direct call in that
view enters the worker. The proof is a checked type fact, not a name: locals,
block results, direct arguments and parameters, and returns and direct results
connected by copies share one type, and a class read or written whole by a v128
access at offset zero is a four-lane product. An arithmetic address, plain
constant, host or helper result, erased or provider parameter, access outside
sixteen bytes, or allocation other than a sixteen-byte scalar-only box makes the
class ineligible. The worker stores each v128 parameter in a fresh scalar-only
box on entry and loads its returned box at every exit; callers load argument
lanes and box a v128 result the same way, and scalar replacement then removes
the boxes that do not escape. Entries, start, adapters, region or cohort owners,
callees the inline pass expands and bodies branching to their own label keep
their ABI. The original keeps its boxed body for tables, exports and helper
callers, and otherwise becomes a trapping body. The view is rebuilt for every
optimized assembly and artifact replay; the development tier assembles without
it.

An exact table target in a selected private closure may expose a bounded checked
scalar consumer with internal blocks. Copied locals start at typed zero on every
call, and branches remain inside that body. Calls, loops, writes, unknown roles,
source root scopes and external observations retain the call. This admission
consumes complete callable inputs; see
[the private callback checkpoint](PRIVATE_SCALAR_CONSUMERS.md).

A closed private packed List cursor family may keep its four immutable version
fields in machine locals. Exact source uses, scalar row layouts and constructor
bodies license this representation; publication, captures and unsupported uses
retain heap cursors. Its binding/root slot contains the canonical collection
base, so collection follows the actual allocation header and owning tree. Every
backedge snapshots all fields before destination writes. Private scalar row
views and flat tuple bindings remain scoped to that live collection; no interior
pointer becomes a source or captured value. Constructor body reads participate
in retained and portable validity. See
[the cursor boundary](LIST_TRAVERSAL.md#private-packed-cursor-checkpoint).

## Planned erased proof ownership

[Bounded erased proofs](ERASED_PROOFS.md) specifies tasks 069–071. This is a
future checked representation: body-owned immutable value/proof graphs, exact
formal substitution, complete body/control-flow admission, transactional
retained invalidation and no proof runtime storage. Optional limits retain
checks; required evidence never guesses. The current compiler does not yet
implement this proof surface.

A checked host callback descriptor may store its own allocation base in its
scalar environment word as a borrowed identity. An adjacent exact store fact
qualifies only the same allocation base and an aligned checked scalar word. The
identity carries field-load alias liveness but contributes no counted edge.
Unmarked, malformed and interior identities keep the conservative escape rule;
unknown reads, publication and overlapping writes retain ordinary invalidation.

Persistent field updates carry the selected constructor payload's exact counted
mask through allocation, copy and publication. All-scalar payloads keep the
scalar allocator and local-elimination path. Distinct constructor arms may
select different sizes and masks. Typed allocation's runtime mask remains the
authority for checked stores/copies; an unknown mask never licenses scalar
lifetime proofs. Unannotated raw storage and unsupported heterogeneous tails
retain conservative ownership admission.

Typed allocation initializes every reference-bearing payload to null before
returning, including reused storage while counted ownership is disabled.
Builders publish into that initialized storage and need no duplicate bulk fill.
Scalar allocation retains its existing initialization contract.

An adjacent checked scalar-store fact can qualify a complete aligned machine
word or vector range through a returned or dynamically indexed address. It
asserts physical nonowning storage, without alias or owner lifetime authority.
Known contradictory layouts, fresh reference values, malformed widths/opcodes
and detached facts decline. Mixed owning layouts at unknown offsets retain the
ordinary publication proof. Packed lane stores remain the same Wasm operations.

Payloads with distinct reference roles beyond word 31 use an immutable static
shape: an exact physical word count followed by finite 32-bit reference bitmaps.
The counted header stays 32 bytes; its shaped flag distinguishes a static shape
address from the compact mask. Checked shaped allocation validates descriptor
bounds, alignment and the exact payload size, then initializes storage to null.
Publication, copying, destruction and trial deletion use the same bitmap. Each
constructor arm selects its own shape and size. Unknown shapes still do not
shorten owner lifetimes or certify scalar storage.

The bitmap-reader demand is a compile-time bit in the symbolic ownership flag;
encoding emits only the ordinary runtime boolean. Retained fragment replay
preserves this demand and relocates static shape operands. Narrow modules fold
away bitmap handling. This feature does not grant caller ownership authority.

Source and retained modules reserve the legacy tracer signatures without
materializing scanner instructions or locals. After final whole-module
admission, complete output traps those unused signatures and omits the
allocator's tracing chain/cache writes. Partial assembly alone generates its
three legacy helper bodies in separate temporary ownership, without mutating
source or cached IR. Empty tracer slots retain distinct machine identities even
with code sharing.

Runtime List literals publish exact reference elements through the descriptor's
current leaf base, immediately after its checked address lookup. Scalar elements
retain their scalar machine stores with a publication-only fact. Packed row
stores retain their current path, and erased/unknown element layouts retain
conservative admission. This reuses collection publication and adds no borrowed
owner lifetime authority.

Optional machine-code sharing preserves complete journal admission. Ownership
facts do not participate in machine equality; their publication and cleanup
consequences must already be present in every compared prepared body. Sharing
counts final omitted machine bodies independently of optimized/reused source
preparation counts. Parallel preparation likewise handles every source identity
before emission sharing, without mutating source or evidence.

Production source emission and artifact replay use checked whole-module
assembly. They either emit complete ownership or return an owned emission
diagnostic; the checked assembly instantiation cannot materialize legacy
scanners. Deliberately raw private Module fixtures retain their separate partial
assembly contract. A bounded Core proof may fill an erased computation
completion slot only when its exact action cannot produce a normal value.
Cancellation's ABI zero is scalar; this rule supplies no source type default or
ownership authority for an arbitrary erased value. Function creation journals
the resulting physical role. Aggregates, Array/List literals and constructor
payloads stop emission after a checked Never operand, preserving the eager
prefix before that operand.

## Project reply ownership

Project replies may borrow independently owned Wasm and asset byte segments. The
whole frame length and encoded metadata are validated before either candidate
commits. Both commits retain segment owners through the final flush; post-commit
IO failure remains terminal. The wire format and binary offsets are unchanged;
no combined payload-sized allocation is required on the asset path.

## Identity-generated arrays

`identity_array.zig` recognizes exact length/index generation over one immutable
local or parameter, including bounded, saturated forwarding wrappers. Emission
may share the source array, while recording every wrapper body as a retained
code dependency. The same proof prevents treating the result as fresh storage
and prevents exclusive mutation of the source. Escaping aliases, captured
callbacks, suspension and nested edits retain ordinary counted ownership and
snapshot semantics. Different counts, indices, effectful bodies and exhausted
proof bounds retain ordinary generation. No global region reset participates.
