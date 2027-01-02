// Uniqueness of `:=` paths through storage. A path update that reaches
// storage writes in place, which is only the successor semantics of `:=` when
// nothing else can observe the old root. This pass proves that inside one
// body and rejects the rest with `aliased_update`. One fact crosses a call:
// a named function may take over a parameter (`own`). That parameter is
// unique all the way down inside the function, so the call requires an
// argument nothing else holds, and the name it was passed by is spent: a
// later read of it is `spent_value`. In return, such a function's result is
// the caller's alone: each of its returns must give a value nothing else
// holds (`result_not_owned`), and the call's result is unique.
//
// Facts belong to binding versions and follow evaluation order. A version is
// unique after it is bound to a fresh allocation, stays unique across its own
// `:=` updates, and stops being unique once the same version escapes: bound
// to another name, captured, passed, placed in an aggregate, returned or
// broken out, or read out as a storage-holding element or field. Branches
// meet their arms through an undo trail; an arm that leaves the function
// contributes nothing. Each loop body is first probed with its carries'
// incoming facts, then checked once with the carries met with that probe's
// backedges; nested loops are probed by a single pass, so a body is visited
// once more per enclosing loop.
//
// A local's value moves at the local's last use: bound to another name,
// placed in a record, an array or a constructor, returned or broken out, the
// new holder takes the local's fact, because nothing reads the local again.
// Each body is first walked once without judging it, only to log every read
// of a local in evaluation order; the last read on each path is a last use.
//
// The walk is recursive, so every table lives in the Analyzer that `check`
// owns. Instead of a local per-visit list (a
// record's entries, a path's fields, a loop's carry facts, a branch's
// changed bindings) is a run on one of the Analyzer's stacks here, popped
// before the visit returns.
namespace squid_check_uniqueness;
namespace collections = squid_backend_collection_ops;
namespace core = squid_check_core;
namespace storage_parts = squid_backend_opaque_storage;
namespace ops = squid_check_storage_ops;
namespace storage = squid_check_storage_types;
namespace types = squid_check_types;
namespace effects = squid_check_effects;
namespace err = squid_error;
namespace iface = squid_reuse_principal_interface;
import check.typed_staging;
import std;
import dictionary;
import check.core;
import check.capability_flow;
import check.effects;
import check.types;
import check.storage_types;
import check.storage_ops;
import backend.collection_ops;
import support.error;
import support.option;
import support.native;

type Module = core::Module;
type UpdateStep = core::UpdateStep;
type LoopCarry = core::LoopCarry;

// `none`: something else may observe it. `shell`: its own storage is unique,
// but storage held by its elements may be shared. `deep`: it and all storage
// reachable inside it are unique. Larger values name record facts, whose
// fields have facts of their own. `top` only seeds a meet.
type Fact = u32;
let none: Fact = 0;
let shell: Fact = 1;
let deep: Fact = 2;
// Calling a closure that captures a stream uses that traversal. Like a
// stream, it can move between local names but it cannot be replayed.
let once: Fact = 3;
// Only specialization can decide if a member yields a fresh result.
// As with any candidate owner, lending it out suspends this fact.
let deferred: Fact = 4;
// A loop loan identifies an otherwise unique array by the foreach node
// reading it. It permits no writes. Only that loop may release it.
// An array that a name outside a block such as `do:` still shows. A single
// update may change it, and nothing can take it over.
let outer: Fact = 5;
// The same for an array that is a `shell`: something may share its elements.
let outer_shell: Fact = 6;
let first_loan: Fact = 7;
let first_record: Fact = 0x10000000;
fn loopLoan(fact: Fact) -> bool { return fact >= first_loan && fact < first_record; }
let top: Fact = 0xffffffff;
// The version was passed to an `own` parameter: its storage belongs to that
// call, which may have written it in place. Below every other fact.
let spent: Fact = 0xfffffffe;

struct Entry { field: u32, fact: Fact }
// A record's facts by field symbol, sorted; unlisted fields have `default_`.
struct Record { default_: Fact, start: u32, len: u32 }
struct Change { binding: u32, old: Fact, defined: bool = false }
struct IndexGuard { condition: u32, yes: bool }
struct LoopOuter { binding: u32, backedge: Fact, exit: Fact }
struct GuardMove { arm: i64, binding: u32, fact: Fact }
// A live reader saves the ownership fact for its path in loan_fields.
// An empty path denotes the whole binding.
struct Loan { holder: u32, source: u32, start: u32, len: u32, fact: Fact, kills: u32, live: bool, access: u32 = 0 }
// A local a closure captured for the length of one call: its fact before,
// and how often it had changed once the closure was made.
struct Captured { binding: u32, fact: Fact, stamp: u32, pre_stamp: u32 = 0, scalar_loop: bool = false, kills: u32 = 0, field_len: u8 = 0, fields: u32[8] = [0; 8] }
// An expression's result: the fact of a fresh value, or the version whose
// storage it may alias. `exits` means control only leaves the function.
// `shell_slot` (>= 0) marks the tuple slot of a 2-tuple result that retains
// shell-only container ownership when the whole tuple is weakened.
struct Value { fact: Fact = 0, origin: u32 = 0, exits: bool = false, shell_slot: i8 = -1, weakened_site: u32 = 0 }
// A loop being visited: its carries' continue facts, then their break facts,
// at `start` in the shared `carried` stack, plus the trail mark and outer-
// weakening slice for non-carried locals aliased inside the loop body.
struct LoopFrame { id: u32, start: i64, len: i64, trail_mark: i64 = 0, outer_start: i64 = 0, comptime_block: u32 = 0 }
// `used`: something uses the block's value. The body of a `#for` builder is not
// `scoped`: names it changes go on after it, as after a statement.
struct BlockFrame { id: u32, fact: Fact = 0xffffffff, broken: bool = false, weakened_site: u32 = 0, around: i64 = 0, held: i64 = 0, source: u32 = 0, used: bool = false, scoped: bool = true }
// A `for x := in` loop over a part of `binding`, inside block `at`.
struct PartUpdate { binding: u32, id: u32, at: i64 }
// `rows[0] := value` while its value is visited, inside `at` blocks.
// `self_binding` is the replaced element, below field `field` if that is not 0.
struct OpenUpdate { binding: u32, at: i64, self_binding: u32 = 0, field: u32 = 0 }
struct Rejection {
    node: u32,
    body: u32 = 0,
    span: core::Span,
    code: core::Code = core::Code.aliased_update,
    has_origin: bool = false,
    origin_span: core::Span = core::Span {..},
    origin_kind: u8 = 0,
    subject_span: core::Span = core::Span {..},
    holder_span: core::Span = core::Span {..},
}
// `member` is one that is taken to give a part otherwise: `x.copy`, which may
// be a field, or `first rows`.
// `value` is a member used as a function value: every result of it has to be
// its caller's own, so nothing about it is left to find out.
struct Unsure { node: u32, body: u32, member: bool = false, value: bool = false, relied: bool = false, doubted: bool = false }
struct OriginInfo {
    code: core::Code = core::Code.aliased_update,
    span: core::Span = core::Span {..},
    has_origin: bool = false,
    origin_start: u32 = 0,
    origin_end: u32 = 0,
    origin_kind: const u8[:] = "",
    subject_start: u32 = 0,
    subject_end: u32 = 0,
    holder_start: u32 = 0,
    holder_end: u32 = 0,
}
// A nominal being expanded, with whether each type argument holds storage.
struct Expansion { unit: u32, decl: u32, arguments: bool[16], len: i64 }
// The local version a projection chain starts from, and its fields.
struct Place { binding: u32 = 0, fields: u32[8] = [0; 8], len: i64 = 0 }
// A binding some arm of the branch being joined changed: the meet of its
// facts over those arms, how many arms changed it and the last one that did.
// `previous` is what `changed_slot` held before this entry.
struct Changed { binding: u32, fact: Fact, arms: i64, last: i64, previous: i64, defined: bool = false }
// The meet of a branch's arms. Each arm runs from the same trail mark; an
// arm that leaves the function contributes nothing. The join's changed
// bindings start at `changed_start` on the Analyzer's `changed` stack and
// its merge facts at `merged_start` on `merged`.
// No jump to a loop or to the end of a `do:`.
let no_jump: i64 = 0x7fffffff;
// The last read on a path to the end of a `region:` or a `fork`, in the
// function, and on a path that leaves the function.
let last_in_scope: u32 = 1;
let last_in_body: u32 = 2;
let last_in_function: u32 = 3;
struct Join {
    // Where this arm's reads start in the dry run's log.
    log: i64 = 0,
    begin: i64 = 0,
    base: i64,
    node: u32,
    falls: i64 = 0,
    value: Fact = 0xffffffff,
    exits: bool = true,
    jump: i64 = no_jump,
    block_exit: i64 = no_jump,
    field_exit: i64 = no_jump,
    ends_scope: bool = false,
    weakened_site: u32 = 0,
    changed_start: i64,
    merged_start: i64
}

root struct Analyzer {
    // The hidden step of a producer currently feeding a single-store array.
    // Forwarding it or emitting shared storage clears the proof.
    array_step: u32 = 0,
    // A named producer can also feed an unknown consumer. Observe its
    // normal borrow check and remember the arity only when every yield
    // could have moved the item. Zero means a ready local stream.
    named_step: u32 = 0,
    named_producers: dictionary<u32, u32> = dictionary<u32, u32> {},
    facts: Fact[>..<] = [],
    // Per binding: the innermost loop around its definition, or 0, and the
    // root of the function or closure that defines it.
    born: u32[>..<] = [],
    // How many blocks are around the place where each is defined.
    depth: i64[>..<] = [],
    home: u32[>..<] = [],
    // The dry run: every read of a local, as (binding, node) pairs in
    // evaluation order, and the nodes that are a local's last read.
    dry: bool = false,
    reads: u32[>..<] = [],
    last_read: bool[>..<] = [],
    // Which loops there are, and for a loop and a value from before it, how
    // far the dry run saw that nothing reads the value afterwards: one of
    // the `last_in_` values, or `last_in_function` plus the number of loops
    // around the path that leaves the function.
    loop_reads: dictionary<u32, u32> = dictionary<u32, u32> {},
    last_carries: dictionary<u64, u32> = dictionary<u64, u32> {},
    // What `lastReads` notes there.
    last_kind: u32 = last_in_body,
    // Names from outside this block or builder may still be read.
    last_block: i64 = -1,
    last_field: i64 = -1,
    part_updates: PartUpdate[>..<] = [],
    open_updates: OpenUpdate[>..<] = [],
    // Where the `part_updates` start since the last jump, arm or loop. Every
    // path from those goes through the next jump.
    straight: i64 = 0,
    // Whether `lastReads` leaves the reads themselves as they are.
    carries_only: bool = false,
    // Of the arm being visited: the outermost loop, `do:` and `#for` builder
    // that it jumps to, whether its last statement returns from a `do:` around
    // it, and whether it ends a `region:` or a `fork`, after which the
    // function goes on.
    jump: i64 = no_jump,
    block_exit: i64 = no_jump,
    field_exit: i64 = no_jump,
    returned: bool = false,
    ends_scope: bool = false,
    scope_root: u32 = 0,
    // A block that is a statement, so nothing uses its value.
    standalone: u32 = 0,
    // Names that a loop gives to a value which is read after the block around
    // the loop, such as `do:`.
    outside: bool[>..<] = [],
    // Whether any fact has an `outer` part.
    has_outer: bool = false,
    // The names that got such a fact, and whether a name is in that list.
    shown_names: u32[>..<] = [],
    in_shown: bool[>..<] = [],
    was_owner: bool[>..<] = [],
    bind_nodes: u32[>..<] = [],
    // Values that the function made or took over, and names for their parts.
    // `kept_reads` are the reads of such a value after which it is used
    // again, where only a caller knows its type.
    own_value: bool[>..<] = [],
    // The `do` blocks and calls that give such a value, and the statements that
    // name the blocks.
    own_blocks: dictionary<u32, u32> = dictionary<u32, u32> {},
    own_calls: dictionary<u32, u32> = dictionary<u32, u32> {},
    block_names: dictionary<u32, u32> = dictionary<u32, u32> {},
    kept_reads: u32[>..<] = [],
    repeated_reads: u32[>..<] = [],
    lent_reads: LentRead[>..<] = [],
    plain_reads: u32[>..<] = [],
    observations: u32[>..<] = [],
    // A receiver that is shared when read, and the sole local borrowing
    // it if there is one. Zero rules out a transfer unconditionally.
    shared_receivers: dictionary<u32, u32> = dictionary<u32, u32> {},
    reader_values: u32[>..<] = [],
    stamp: u32[>..<] = [],
    generation: u32 = 0,
    trail: Change[>..<] = [],
    touch: u32[>..<] = [],
    // A name bound to something a local still holds borrows it until its
    // last read (`Loan`). How many live loans a name holds, whether its
    // last read has been seen, and how often each local came to be held
    // by something for good.
    loans: Loan[>..<] = [],
    loan_fields: u32[>..<] = [],
    index_guards: IndexGuard[>..<] = [],
    loan_holds: u32[>..<] = [],
    loan_ended: bool[>..<] = [],
    kills: u32[>..<] = [],
    // What a handler may still hold: no end of a call or a name gives it back.
    kept: bool[>..<] = [],
    // The rows that are open in the body but that no caller can add an effect to.
    closed_rows: types::List = types::List {..},
    // Parameters that the function takes over (`own`).
    taken_over: bool[>..<] = [],
    // What every name can get its value from, by name: see `keepSources`.
    // Built when the module first gives a view to an effect.
    feeds: Feed[>..<] = [],
    feed_heads: u32[>..<] = [],
    // The type of the function that each parameter belongs to.
    lenders: u32[>..<] = [],
    // A captured name and what it had borrowed when a closure took that over.
    moved_loans: u32[>..<] = [],
    // The `let` whose value is being read, and the name it binds: a call
    // whose result borrows its arguments lends them to that name.
    let_node: u32 = 0,
    let_holder: u32 = 0,
    last_closure_result_deep: bool = false,
    // The node whose value is gone when the expression around it has been
    // read: an argument of a call that keeps nothing, or what a plain
    // value is read out of. What its call borrowed for it is given back
    // then (`briefs`).
    brief_node: u32 = 0,
    briefs: Captured[>..<] = [],
    // The locals whose values are arguments of calls still being read: a
    // name among them does not give back what it borrowed until its call
    // is done, even when that was its last read.
    arguments_held: u32[>..<] = [],
    argument_places: Place[>..<] = [],
    // The node that is read only for a field of it or to update a field of
    // it, not as a whole.
    base_node: u32 = 0,
    // The statement being read: where its block's loans start, and how
    // deep in loops and functions it stands. A call that has run in that
    // same place ends the loans of names read there for the last time.
    statement_mark: i64 = -1,
    statement_loops: i64 = 0,
    statement_roots: i64 = 0,
    statement_tentative: i64 = 0,
    // How many arms of a choice are being read: what an arm does to the
    // facts is taken back when the arms are joined, so no loan ends there.
    tentative: i64 = 0,
    // The locals some reference reads.
    ever_read: bool[>..<] = [],
    // For a message that points at the cause: the first part of a record
    // literal that was not its own, and the literal a local was bound to.
    culprits: dictionary<u32, u32> = dictionary<u32, u32> {},
    blame: u32[>..<] = [],
    // The versions whose value goes on into another: a branch's into the
    // version after it, a loop's into the next round. They do not borrow.
    flows: bool[>..<] = [],
    captured: Captured[>..<] = [],
    records: Record[>..<] = [],
    entries: Entry[>..<] = [],
    open_cache: u8[>..<] = [],
    // Whether a handler can keep a view that an operation gets, by its label. 0: not known yet, 1: no, 2: yes.
    keeps_cache: u8[>..<] = [],
    // The same for all operations of a row.
    row_keeps_cache: u8[>..<] = [],
    holds_cache: u8[>..<] = [],
    write_item: dictionary<u32, u32> = dictionary<u32, u32> {},
    nominal_index: dictionary<u64, u32> = dictionary<u64, u32> {},
    expanding: Expansion[>..<] = [],
    loops: LoopFrame[>..<] = [],
    carried: Fact[>..<] = [],
    blocks: BlockFrame[>..<] = [],
    function_roots: u32[>..<] = [],
    rejections: Rejection[>..<] = [],
    // The body being read, and the calls in it of members that only its
    // caller can name, whose results hold an array of a known type. The
    // caller's method may give a value of its own or a part of its input.
    // A `trial` reads a body again as if all but some gave parts. `noted` has
    // those by node, and in the first reading the ones in `unsure`.
    body: u32 = 0,
    unsure: Unsure[>..<] = [],
    trial: bool = false,
    noted: bool[>..<] = [],
    // The fields that an update in the module writes, once `fields_read`.
    written_fields: u32[>..<] = [],
    fields_read: bool = false,
    children: u32[>..<] = [],
    // Entries of the record fact being built.
    scratch: Entry[>..<] = [],
    // Field symbols of the path being updated.
    fields: u32[>..<] = [],
    // Per loop: its carries' incoming, assumed, result and outgoing facts.
    loop_facts: Fact[>..<] = [],
    // Per join: the bindings its arms changed, and for each binding the
    // index of its entry in the innermost join that has one, or -1.
    changed: Changed[>..<] = [],
    changed_slot: i64[>..<] = [],
    // Per join: one fact per branch merge.
    merged: Fact[>..<] = [],
    block_joins: Join[>..<] = [],
    case_reads: i64[>..<] = [],
    guard_moves: GuardMove[>..<] = [],
    // While positive, loop bodies are only probed: rejections are dropped.
    probing: u32 = 0,
    // The closure that is the whole body of the closure being read, and
    // the parameters the closures around it took over.
    chain: u32 = 0,
    chained: u32[>..<] = [],
    chained_base: i64[>..<] = [],
    // Nodes in callee position, and applications that are another's callee.
    heads: bool[>..<] = [],
    inner: bool[>..<] = [],
    // References to a `lent` function given as an argument.
    lent_arguments: bool[>..<] = [],
    // Migration aid: with SQUID_EXPLAIN_SHARING set, a result that is not
    // its function's own is reported where the local came to be shared.
    explain: bool = false,
    collect_origins: bool = false,
    at: u32 = 0,
    killer: u32[>..<] = [],
    weakened_at: u32[>..<] = [],
    borrow_site: u32[>..<] = [],
    borrow_holder: u32[>..<] = [],
    owns_cache: u8[>..<] = [],
    // Each binding by unit and number; whether it is a
    // generic function that returns what it was lent (0 unknown, 1 no,
    // 2 yes) and how many arguments its type takes; and each member of a
    // type by the type and the member's name.
    local_binding_index: u32[>..<] = [],
    binding_index: dictionary<u64, u32> = dictionary<u64, u32> {},
    // Per binding: 1 for a contract's member, which only passes on what
    // the chosen implementation returns; 2 for an implementation's
    // member, which is held to the result rule in every module, so that a
    // call through the contract can rely on it.
    member_kind: u8[>..<] = [],
    reader_state: u8[>..<] = [],
    reader_arity: u8[>..<] = [],
    identity_ids: dictionary<u64, u32> = dictionary<u64, u32> {},
    in_fork: u32 = 0,
    fork_taint: u32[>..<] = [],
    block_taint: dictionary<u32, u32> = dictionary<u32, u32> {},
    non_freezable: bool[>..<] = [],
    loop_outer: LoopOuter[>..<] = [],
    non_escaping_params: u32[>..<] = [],
    non_escaping_known: bool[>..<] = [],
    non_escaping_arity: u8[>..<] = [],
    members: dictionary<u64, u32> = dictionary<u64, u32> {},
    members_built: bool = false,
    lent_cache: dictionary<u64, Fact> = dictionary<u64, Fact> {},
    lends_cache: u8[>..<] = [],
    calls_cache: u8[>..<] = [],
    holds_keeper_cache: u8[>..<] = [],
    holds_keeper_takers_stamp: u32[>..<] = [],
    holds_keeper_takers_val: u8[>..<] = [],
    holds_keeper_takers_gen: u32 = 1,
    // Generic inputs that cannot be captured in a returned callback.
    hidden_inputs: u32[>..<] = [],
    // The root of the function being checked when its result must be owned,
    // and of a contract's member, whose result is its implementation's.
    owned_result: u32 = 0,
    exempt_root: u32 = 0,
    // The root of a contract's member, which may keep what it is lent as
    // its implementation may.
    keeps_root: u32 = 0,
    // The function a `return` being read leaves, or 0.
    leaving_root: u32 = 0,
    // The loop an unconditional `break` leaves, or 0.
    leaving_loop: u32 = 0,
    // Next physical projection above a reference or another projection.
    proj_parent: u32[>..<] = [],
    // The record or tuple a `return` leaves with: its parts may move
    // fields out of the function's own locals.
    result_node: u32 = 0,
    lent_constant: bool = false,
    // Blocks whose value is the function's result: `return do: ...`.
    tails: u32[>..<] = [],
    // Outer locals currently owned by inline `with` handler cells, and their saved facts.
    with_cells: u32[>..<] = [],
    with_cell_facts: Fact[>..<] = [],
    with_cell_latest: u32[>..<] = [],
    // Whether an effect may keep a view of the cell.
    with_cell_kept: bool[>..<] = [],
    with_cell_aliases: u32[>..<] = [],
    with_cell_alias_slots: i64[>..<] = [],
    rebinding_cell_slot: i64 = -1,
    // Handler closure node currently allowed to carry `with_cells`.
    with_handler_node: u32 = 0,
    // Undo trail and branch join stacks for `loan_ended` so exiting arms/returns
    // and loop probes never prematurely end loans on surviving paths.
    loan_trail_binding: u32[>..<] = [],
    loan_trail_old: bool[>..<] = [],
    loan_ended_changed: u32[>..<] = [],
    join_loan_base: i64[>..<] = [],
    join_loan_changed_start: i64[>..<] = [],
    join_saved_loans: Loan[>..<] = [],
    join_loan_survived: bool[>..<] = [],
    join_loan_fact_dropped: bool[>..<] = [],
    join_loans_mark: i64[>..<] = [],
    join_loans_count: i64[>..<] = [],
    // Per binding: 0 unknown, 1 no comptime reflection, 2 has `#for` / `.(f)`.
    comptime_reader: u8[>..<] = []
}

var reusable_analyzer: Analyzer = Analyzer { .. };
var analyzer_in_use: bool = false;
var cached_explain_checked: bool = false;
var cached_explain_value: bool = false;
fn explainSharingEnabled() -> bool {
    if !cached_explain_checked {
        let explaining = "SQUID_EXPLAIN_SHARING\0";
        cached_explain_value = squid_native::environment_size(explaining[0]) >= 0;
        cached_explain_checked = true;
    }
    return cached_explain_value;
}
fn resetUniqDict<K, V>(d: dictionary<K, V>&) {
    if d.slots.len > 2048 { d = dictionary<K, V> {}; return; }
    if d.count != 0 { d.clear(); }
}
fn resetAnalyzer(a: Analyzer&) {
    a.array_step = 0;
    a.named_step = 0;
    resetUniqDict(a.named_producers);
    a.facts.clear();
    a.born.clear();
    a.depth.clear();
    a.part_updates.clear();
    a.standalone = 0;
    a.open_updates.clear();
    a.home.clear();
    a.dry = false;
    a.reads.clear();
    a.loop_reads.clear();
    a.last_carries.clear();
    a.last_read.clear();
    a.was_owner.clear();
    a.bind_nodes.clear();
    a.own_value.clear();
    a.outside.clear();
    a.has_outer = false;
    a.shown_names.clear();
    a.in_shown.clear();
    a.straight = 0;
    a.own_blocks.clear();
    a.own_calls.clear();
    a.block_names.clear();
    a.kept_reads.clear();
    a.repeated_reads.clear();
    a.lent_reads.clear();
    a.plain_reads.clear();
    a.observations.clear();
    a.shared_receivers.clear();
    a.reader_values.clear();
    a.stamp.clear();
    a.generation = 0;
    a.trail.clear();
    a.touch.clear();
    a.loans.clear();
    a.loan_fields.clear();
    a.index_guards.clear();
    a.loan_holds.clear();
    a.loan_ended.clear();
    a.kills.clear();
    a.kept.clear();
    a.taken_over.clear();
    a.feeds.clear();
    a.feed_heads.clear();
    a.lenders.clear();
    a.moved_loans.clear();
    a.let_node = 0;
    a.let_holder = 0;
    a.brief_node = 0;
    a.briefs.clear();
    a.arguments_held.clear();
    a.argument_places.clear();
    a.base_node = 0;
    a.statement_mark = -1;
    a.statement_loops = 0;
    a.statement_roots = 0;
    a.statement_tentative = 0;
    a.tentative = 0;
    a.ever_read.clear();
    resetUniqDict(a.culprits);
    a.blame.clear();
    a.flows.clear();
    a.captured.clear();
    a.records.clear();
    a.entries.clear();
    a.open_cache.clear();
    a.keeps_cache.clear();
    a.row_keeps_cache.clear();
    a.holds_cache.clear();
    a.write_item.clear();
    resetUniqDict(a.nominal_index);
    a.expanding.clear();
    a.loops.clear();
    a.carried.clear();
    a.blocks.clear();
    a.function_roots.clear();
    a.rejections.clear();
    a.body = 0;
    a.unsure.clear();
    a.trial = false;
    a.noted.clear();
    a.written_fields.clear();
    a.fields_read = false;
    a.children.clear();
    a.scratch.clear();
    a.fields.clear();
    a.loop_facts.clear();
    a.changed.clear();
    a.block_joins.clear();
    a.case_reads.clear();
    a.guard_moves.clear();
    a.changed_slot.clear();
    a.merged.clear();
    a.probing = 0;
    a.chain = 0;
    a.chained.clear();
    a.chained_base.clear();
    a.heads.clear();
    a.inner.clear();
    a.lent_arguments.clear();
    a.explain = false;
    a.collect_origins = false;
    a.at = 0;
    a.killer.clear();
    a.weakened_at.clear();
    a.borrow_site.clear();
    a.borrow_holder.clear();
    a.owns_cache.clear();
    a.local_binding_index.clear();
    resetUniqDict(a.binding_index);
    a.member_kind.clear();
    a.reader_state.clear();
    a.reader_arity.clear();
    resetUniqDict(a.identity_ids);
    a.in_fork = 0;
    a.fork_taint.clear();
    resetUniqDict(a.block_taint);
    a.non_freezable.clear();
    a.loop_outer.clear();
    a.non_escaping_params.clear();
    a.non_escaping_known.clear();
    a.non_escaping_arity.clear();
    resetUniqDict(a.members);
    a.members_built = false;
    resetUniqDict(a.lent_cache);
    a.lends_cache.clear();
    a.calls_cache.clear();
    a.holds_keeper_cache.clear();
    a.holds_keeper_takers_stamp.clear();
    a.holds_keeper_takers_val.clear();
    a.holds_keeper_takers_gen = 1;
    a.hidden_inputs.clear();
    a.owned_result = 0;
    a.exempt_root = 0;
    a.keeps_root = 0;
    a.leaving_root = 0;
    a.leaving_loop = 0;
    a.proj_parent.clear();
    a.result_node = 0;
    a.lent_constant = false;
    a.tails.clear();
    a.with_cells.clear();
    a.with_cell_facts.clear();
    a.with_cell_latest.clear();
    a.with_cell_kept.clear();
    a.with_cell_aliases.clear();
    a.with_cell_alias_slots.clear();
    a.rebinding_cell_slot = -1;
    a.with_handler_node = 0;
    a.loan_trail_binding.clear();
    a.loan_trail_old.clear();
    a.loan_ended_changed.clear();
    a.join_loan_base.clear();
    a.join_loan_changed_start.clear();
    a.join_saved_loans.clear();
    a.join_loan_survived.clear();
    a.join_loan_fact_dropped.clear();
    a.join_loans_mark.clear();
    a.join_loans_count.clear();
    a.comptime_reader.clear();
}

// Appends one diagnostic per rejected `:=`, `own` argument and read of a
// spent name in `module`.
fn check(module: Module&, out: core::Diagnostic[>..<]&) {
    var unused_origins: OriginInfo[>..<] = [];
    analyzeSelected(module, out, unused_origins, false, default<const bool[:]>(), default<const bool[:]>(), false, module.nodes);
}
// Cone-scoped uniqueness check for spliced single-module edits where all
// unedited bodies already passed in the previous revision. Computes the exact
// reverse caller cone `R` of `edited` and forward callee cone `F` of `R`
// (including associated methods), falling back to full `check` when dependency
// tables are absent or contract/type-tag defaults may interact.
fn checkSelected(module: Module&, edited: const u32[:], out: core::Diagnostic[>..<]&) {
    let body_count = module.bodies.len;
    if edited.len == 0 || body_count <= 1 || module.declaration_dependencies.len != body_count {
        check(module, out);
        return;
    }
    for tt in module.type_tags {
        if !tt.has_default || tt.value == 0 || tt.value >= module.nodes.len { continue; }
        if tt.nominal.unit != 0 && tt.nominal.unit != module.unit { continue; }
        if module.node(tt.value).tag != core::Tag.invalid {
            check(module, out);
            return;
        }
    }
    var is_edited_binding: bool[>..] = [];
    is_edited_binding.resize(module.bindings.len, false);
    for b in edited {
        if b < is_edited_binding.len { is_edited_binding[b] = true; }
    }
    for template in module.member_templates {
        if template.binding < is_edited_binding.len && is_edited_binding[template.binding] {
            check(module, out);
            return;
        }
    }
    for member in module.implementation_members {
        if member.target.unit != 0 && member.target.unit != module.unit { continue; }
        if member.target.binding < is_edited_binding.len && is_edited_binding[member.target.binding] {
            check(module, out);
            return;
        }
    }
    // Pre-filter `module.associated` to same-module methods with a body so the
    // per-body dependency scan does O(0) work when no local associated methods exist.
    var local_assoc_member: u32[>..] = [];
    var local_assoc_op: types::Operator[>..] = [];
    var local_assoc_body: u32[>..] = [];
    for method in module.associated {
        var target = method.target;
        if target.unit == 0 && target.binding < module.bindings.len && module.bindings[target.binding].kind == iface::Kind.external {
            target = module.bindings[target.binding].target;
        }
        if target.unit != 0 && target.unit != module.unit { continue; }
        if target.binding == 0 || target.binding >= module.bindings.len { continue; }
        let dst_bi = module.bindings[target.binding].body_id;
        if dst_bi == 0 || dst_bi >= body_count { continue; }
        local_assoc_member.push(method.member);
        local_assoc_op.push(method.operator);
        local_assoc_body.push(dst_bi);
    }
    // Build compact linked-list forward & reverse call/associated graphs over module bodies.
    var fwd_head: i64[>..] = [];
    var rev_head: i64[>..] = [];
    fwd_head.resize(body_count, -1);
    rev_head.resize(body_count, -1);
    var fwd_to: u32[>..] = [];
    var fwd_next: i64[>..] = [];
    var rev_to: u32[>..] = [];
    var rev_next: i64[>..] = [];
    for bi in 1..body_count {
        let dep = module.declaration_dependencies[bi];
        if dep.references.len != 0 {
            let refs = module.dependency_references[dep.references.start..dep.references.start + dep.references.len];
            for raw_ref in refs {
                var target = raw_ref;
                if target.unit == 0 && target.binding < module.bindings.len && module.bindings[target.binding].kind == iface::Kind.external {
                    target = module.bindings[target.binding].target;
                }
                if target.unit != 0 && target.unit != module.unit { continue; }
                if target.binding == 0 || target.binding >= module.bindings.len { continue; }
                let dst_bi = module.bindings[target.binding].body_id;
                if dst_bi == 0 || dst_bi >= body_count { continue; }
                let fi = fwd_to.len;
                fwd_to.push(dst_bi);
                fwd_next.push(fwd_head[bi]);
                fwd_head[bi] = fi;
                let ri = rev_to.len;
                rev_to.push(bi as u32);
                rev_next.push(rev_head[dst_bi]);
                rev_head[dst_bi] = ri;
            }
        }
        if dep.members.len != 0 && local_assoc_body.len != 0 {
            let mems = module.dependency_members[dep.members.start..dep.members.start + dep.members.len];
            for mem in mems {
                for ai in 0..local_assoc_body.len {
                    if (mem.name != 0 && mem.name == local_assoc_member[ai]) || (mem.operator != types::Operator.none && mem.operator == local_assoc_op[ai]) {
                        let dst_bi = local_assoc_body[ai];
                        let fi = fwd_to.len;
                        fwd_to.push(dst_bi);
                        fwd_next.push(fwd_head[bi]);
                        fwd_head[bi] = fi;
                        let ri = rev_to.len;
                        rev_to.push(bi as u32);
                        rev_next.push(rev_head[dst_bi]);
                        rev_head[dst_bi] = ri;
                    }
                }
            }
        }
    }
    // Reverse BFS from edited bodies -> exact set `check_body` (`R`) that can observe edited changes.
    var check_body: bool[>..] = [];
    check_body.resize(body_count, false);
    var queue: u32[>..] = [];
    for b in edited {
        if b < module.bindings.len {
            let bi = module.bindings[b].body_id;
            if bi != 0 && bi < body_count && !check_body[bi] {
                check_body[bi] = true;
                queue.push(bi);
            }
        }
    }
    var qh: i64 = 0;
    while qh < queue.len {
        let cur = queue[qh];
        qh += 1;
        var e = rev_head[cur];
        while e >= 0 {
            let caller = rev_to[e];
            if !check_body[caller] {
                check_body[caller] = true;
                queue.push(caller);
            }
            e = rev_next[e];
        }
    }
    // Forward BFS from `R` -> exact set `needed_callee` (`F`) needed for `non_escaping_params`.
    var needed_callee: bool[>..] = [];
    needed_callee.resize(body_count, false);
    var fqueue: u32[>..] = [];
    for bi in queue {
        needed_callee[bi] = true;
        fqueue.push(bi);
    }
    var fh: i64 = 0;
    while fh < fqueue.len {
        let cur = fqueue[fh];
        fh += 1;
        var e = fwd_head[cur];
        while e >= 0 {
            let callee = fwd_to[e];
            if !needed_callee[callee] {
                needed_callee[callee] = true;
                fqueue.push(callee);
            }
            e = fwd_next[e];
        }
    }
    var unused_origins: OriginInfo[>..<] = [];
    analyzeSelected(module, out, unused_origins, false, check_body[..], needed_callee[..], true, module.nodes);
}
// Re-runs the analyzer on an already-rejected module to extract secondary blame
// origins (move site, borrow holder, alias site) for agent/CLI diagnostics.
fn explain(module: const Module&, out: OriginInfo[>..<]&) {
    var unused_diags: core::Diagnostic[>..<] = [];
    analyzeSelected(module, unused_diags, out, true, default<const bool[:]>(), default<const bool[:]>(), false);
}
fn originKindName(kind: u8) -> const u8[:] {
    if kind == 1 { return "moved"; }
    if kind == 2 { return "borrowed"; }
    if kind == 3 { return "aliased"; }
    if kind == 4 { return "parameter"; }
    if kind == 5 { return "weakened"; }
    return "";
}
fn moduleIsPureScalar(module: const Module&) -> bool {
    for b in module.bindings {
        if b.capability_parameters.own != 0 { return false; }
    }
    for c in module.calls {
        if c.own != 0 { return false; }
    }
    for tn in module.types.nodes {
        if tn.tag == types::Tag.usage { return false; }
    }
    var ni: i64 = 1;
    while ni < module.nodes.len {
        let n = module.nodes[ni];
        ni += 1;
        if n.ty > types::never { return false; }
        if n.tag == core::Tag.block_ && n.c != 0 { return false; }
        match n.tag {
            constant, reference, call, scalar, logical, if_value, if_stmt, block_, suite, use_batch, bind, return_, match_, loop_, break_, pattern_bind, panic, invalid, comptime_if => {},
            _ => { return false; },
        }
    }
    return true;
}
// A method may observe its receiver before taking it over, as in
// x.edit (x.read i). Return the competing read, the selector whose
// result might still hold the receiver, and any local holding the read.
fn observation(m: const Module&, argument: u32, owner: u32) -> u32, u32, u32 {
    var id = argument;
    var holder: u32 = 0;
    var copy: u32 = 0;
    for _ in 0..8 {
        if id == 0 { return 0, 0, 0; }
        let n = m.node(id);
        if n.tag == core::Tag.storage && n.c == ops::opCode(ops::Op.copy) {
            // A copy still holds the views and closures it contains.
            copy = id;
            id = m.children(id)[0];
        } else if n.tag == core::Tag.call && m.call(id).own == 0 && m.call(id).arguments.len == 1 {
            id = m.call(id).arguments[0];
        } else if m.localBinding(id) != 0 && m.localBinding(id) != owner {
            if holder == 0 { holder = id; }
            id = m.binding(m.localBinding(id)).initializer;
        } else { break; }
    }
    var head = id;
    while m.node(head).tag == core::Tag.apply { head = m.node(head).a; }
    let method = m.node(head);
    var input: u32 = 0;
    if method.tag == core::Tag.project && selectedByCaller(m, head) { input = method.a; }
    else if method.tag == core::Tag.array_op && m.arrayOperation(head) == collections::Op.get { input = m.children(head)[0]; }
    else if method.tag == core::Tag.storage && method.c == ops::opCode(ops::Op.read) { input = m.children(head)[0]; }
    else if copy != 0 { input = head; }
    if copy != 0 { id = copy; }
    while m.node(input).tag == core::Tag.project { input = m.node(input).a; }
    if input == 0 || m.localBinding(input) != owner { return 0, 0, 0; }
    return input, id, holder;
}

// One loan can be discharged by the same call, provided giving it
// back would restore the entire owner. A reassignment invalidates it.
fn soleHolder(a: Analyzer&, binding: u32) -> u32 {
    var saved = default<Loan>();
    for loan in a.loans {
        if !loan.live || loan.source != binding { continue; }
        if saved.holder != 0 || loan.fact != deep || loan.kills != a.kills[binding] || a.flows[loan.holder] { return 0; }
        saved = loan;
    }
    if saved.holder == 0 || replace(a, a.facts[binding], loanPath(a, saved), deep) != deep { return 0; }
    return saved.holder;
}

// A remaining loan can be the count in `emit (own x) count`. Check
// the type of the other argument before trusting it to be independent.
fn observedArgument(a: Analyzer&, m: const Module&, owner: u32, arguments: const u32[:]) -> bool {
    let holder = soleHolder(a, owner);
    if holder == 0 { return false; }
    for child in arguments {
        if m.localBinding(child) != holder { continue; }
        if !a.dry && a.probing == 0 { a.observations.push(child); }
        return true;
    }
    return false;
}

// Loans held solely by open-typed `let` bindings (`borrowVariable`, not proven
// indexed-write storage) can be discharged when every such local lowers to plain
// data at monomorphization (enforced by the `read_plain` check in `emit`).
fn plainLoans(a: Analyzer&, m: const Module&, owner: u32) -> bool {
    var restored = a.facts[owner];
    var matched: i64 = 0;
    for loan in a.loans {
        if !loan.live || loan.source != owner { continue; }
        if loan.len == 0 || loan.fact == none || loan.kills != a.kills[owner] || a.flows[loan.holder] { return false; }
        let hty = unwrapUsage(m, m.binding(loan.holder).ty);
        if !borrowVariable(m, hty) || a.write_item.get(hty) { return false; }
        if loan.holder >= a.bind_nodes.len || a.bind_nodes[loan.holder] == 0 { return false; }
        restored = replace(a, restored, loanPath(a, loan), loan.fact);
        matched += 1;
    }
    if matched == 0 || restored != deep { return false; }
    if !a.dry && a.probing == 0 {
        for loan in a.loans {
            if !loan.live || loan.source != owner { continue; }
            a.observations.push(a.bind_nodes[loan.holder]);
        }
    }
    return true;
}

// The head is evaluated first. Delay only the transfer of a bare
// local until the argument has been read, never the evaluation.
fn markObservations(a: Analyzer&, m: const Module&, nodes: core::Node[:]) {
    for call in nodes {
        if call.tag != core::Tag.apply { continue; }
        let edit = nodes[call.a];
        if edit.tag != core::Tag.project || m.dispatchSignature(call.a) == 0 { continue; }
        let binding = m.localBinding(edit.a);
        if binding == 0 || !borrowVariable(m, unwrapUsage(m, m.typeOf(edit.a))) { continue; }
        let shared .= a.shared_receivers.get(edit.a);
        if nodes[edit.a].borrow == core::read_again && !shared {
            let input, _, holder = observation(m, call.b, binding);
            if input == 0 || holder != 0 || !a.last_read[input] || nodes[input].borrow != core::not_borrowed { continue; }
            a.last_read[input] = false;
            a.last_read[edit.a] = true;
        } else if shared && a.last_read[edit.a] && nodes[edit.a].borrow == core::not_borrowed {
            let loan: u32 = shared;
            if loan == 0 { continue; }
            let input, _, holder = observation(m, call.b, binding);
            if input == 0 || m.localBinding(holder) != loan { continue; }
            if !a.last_read[holder] {
                if nodes[call.b].tag == core::Tag.storage && nodes[call.b].c == ops::opCode(ops::Op.copy) {
                    nodes[holder].borrow = core::read_again;
                } else { nodes[holder].borrow = core::read_plain; }
            }
            nodes[edit.a].borrow = core::read_again;
        }
    }
}

// A type-selected method cannot take a local whose value is still in
// use. Pure readers remain valid, including the last read in each branch.
fn markLaterReads(a: Analyzer&, m: const Module&, nodes: core::Node[:]) {
    if nodes.len == 0 { return; }
    for id in a.reader_values { nodes[id].borrow = core::is_borrowed; }
    for id in a.plain_reads { nodes[id].borrow = core::not_borrowed; }
    for id in a.kept_reads { nodes[id].borrow = core::read_again; }
    for id in a.repeated_reads { nodes[id].borrow = core::read_repeatedly; }
    for read in a.lent_reads { if !givesOnce(m, read.binding, read.position, read.count) { nodes[read.node].borrow = core::read_lent; } }
    for ref in a.observations { nodes[ref].borrow = core::read_plain; }
    markObservations(a, m, nodes);
    for node, index in nodes {
        if node.tag != core::Tag.project || m.dispatchSignature(index as! u32) == 0 { continue; }
        let binding = m.localBinding(node.a);
        if binding == 0 || !a.ever_read[binding] { continue; }
        if !borrowVariable(m, unwrapUsage(m, m.typeOf(node.a))) { continue; }
        if !a.last_read[node.a] || (nodes[node.a].borrow != core::read_again && a.shared_receivers.get(node.a)) { nodes[index].borrow = core::unavailable_receiver; }
        else if node.borrow == core::unavailable_receiver { nodes[index].borrow = core::not_borrowed; }
    }
}
fn markRelied(a: Analyzer&, m: const Module&, nodes: core::Node[:]) {
    if nodes.len == 0 { return; }
    for entry in a.unsure {
        let before = nodes[entry.node].borrow;
        let unavailable = before == core::unavailable_receiver;
        if entry.relied { nodes[entry.node].borrow = if unavailable { core::fresh_unavailable } else { core::fresh_result }; }
        else if m.freshResult(before) { nodes[entry.node].borrow = core::not_borrowed; }
    }
}
// The calls in one body, `first..end` of `unsure`.
struct Calls { body: u32, first: i64, end: i64, rejected: bool }
struct CallRange { calls: i64, from: i64, to: i64 }
// Reads the bodies in `only` again. Only the calls that are `relied` are taken
// to give values of their own. Gives the bodies that fail.
fn failing(a: const Analyzer&, m: const Module&, only: const bool[:], needed_callee: const bool[:]) -> bool[>..] {
    var trial = Analyzer { .. };
    trial.trial = true;
    trial.noted.resize(m.nodes.len, false);
    for entry in a.unsure { if entry.relied { trial.noted[entry.node] = true; } }
    analyzeSelectedWith(trial, m, false, only, needed_callee, true);
    var failed: bool[>..] = [];
    failed.resize(m.bodies.len, false);
    for rejection in trial.rejections { failed[rejection.body] = true; }
    return failed;
}
// Every reading takes all bodies in question at once. Two for each call,
// or four for each in the larger half, tell all calls of a body apart. What is left after the limit is relied on.
let settle_limit: i64 = 1024;
// Finds the calls in `unsure` whose results a body changes, gives away or
// returns as its own. The backend refuses those where the method that the
// caller selects gives a part of its input: `grow (rows.at 0)`.
fn settle(a: Analyzer&, m: const Module&, needed_callee: const bool[:], selective: bool) {
    var all: bool[>..] = [];
    if !selective { all.resize(m.bodies.len, true); }
    let needed = if selective { needed_callee } else { all[..] };
    var rejected: bool[>..] = [];
    rejected.resize(m.bodies.len, false);
    for rejection in a.rejections { rejected[rejection.body] = true; }
    var groups: Calls[>..<] = [];
    var only: bool[>..] = [];
    only.resize(m.bodies.len, false);
    var at: i64 = 0;
    while at < a.unsure.len {
        let first = at;
        let body = a.unsure[at].body;
        var calls = false;
        while at < a.unsure.len && a.unsure[at].body == body {
            let entry = a.unsure[at];
            calls = calls || (!entry.member && !entry.value);
            if entry.value { a.unsure[at].relied = true; }
            at += 1;
        }
        if body == 0 || (!rejected[body] && !calls) { continue; }
        groups.push(Calls { body: body, first: first, end: at, rejected: rejected[body] });
        // A body that passes without any trust relies on nothing. One that
        // was refused may pass with all of it.
        for index in first..at { if rejected[body] && !a.unsure[index].value { a.unsure[index].relied = true; } }
        only[body] = true;
    }
    if groups.len == 0 { return; }
    let failed = failing(a, m, only[..], needed);
    var ranges: CallRange[>..<] = [];
    var dropped = false;
    for index in 0..groups.len {
        let group = groups[index];
        only[group.body] = false;
        // Refused either way, or in need of nothing.
        if group.rejected == failed[group.body] {
            for entry in group.first..group.end { if !a.unsure[entry].value { a.unsure[entry].relied = false; } }
            continue;
        }
        if group.rejected { dropped = true; } else {
            for entry in group.first..group.end { if !a.unsure[entry].member { a.unsure[entry].relied = true; } }
        }
        only[group.body] = true;
        if group.end - group.first > 1 { splitCalls(ranges, CallRange { calls: index, from: group.first, to: group.end }); }
    }
    if dropped {
        var kept: i64 = 0;
        for index in 0..a.rejections.len {
            let rejection = a.rejections[index];
            if only[rejection.body] { continue; }
            a.rejections[kept] = rejection;
            kept += 1;
        }
        a.rejections.resize(kept);
    }
    // Take the trust back from ever smaller parts, where the body does without.
    var rounds: i64 = 0;
    for range in ranges {
        let needed = 4 * (range.to - range.from);
        if needed > rounds { rounds = needed; }
    }
    if rounds > settle_limit { rounds = settle_limit; }
    while ranges.len != 0 && rounds > 0 {
        rounds -= 1;
        for index in 0..only.len { only[index] = false; }
        var tried: CallRange[>..<] = [];
        var later: CallRange[>..<] = [];
        while ranges.len != 0 {
            let range = ranges.pop();
            let body = groups[range.calls].body;
            if only[body] { later.push(range); continue; }
            var trusts = false;
            for entry in range.from..range.to { if a.unsure[entry].relied && !a.unsure[entry].value { trusts = true; } }
            if !trusts { continue; }
            only[body] = true;
            tried.push(range);
            for entry in range.from..range.to { if a.unsure[entry].relied && !a.unsure[entry].value { a.unsure[entry].relied = false; a.unsure[entry].doubted = true; } }
        }
        if tried.len == 0 { break; }
        let failed = failing(a, m, only[..], needed);
        while later.len != 0 { let range = later.pop(); ranges.push(range); }
        for range in tried {
            let needs = failed[groups[range.calls].body];
            for entry in range.from..range.to {
                if a.unsure[entry].doubted { a.unsure[entry].doubted = false; a.unsure[entry].relied = needs; }
            }
            if needs && range.to - range.from > 1 { splitCalls(ranges, range); }
        }
    }
}
fn splitCalls(ranges: CallRange[>..<]&, range: CallRange) {
    let middle = (range.from + range.to) / 2;
    ranges.push(CallRange { calls: range.calls, from: range.from, to: middle });
    ranges.push(CallRange { calls: range.calls, from: middle, to: range.to });
}
// Whether only the caller knows which member `node` selects.
fn selectedByCaller(m: const Module&, node: u32) -> bool {
    if m.node(node).tag != core::Tag.project || m.dispatchSignature(node) == 0 { return false; }
    let receiver = storage::unwrapShared(m.types, unwrapUsage(m, m.typeOf(m.node(node).a)));
    if m.types.node(receiver).tag == types::Tag.record { return false; }
    let _, known = receiverIdentity(m, receiver);
    return !known;
}
// Whether an update writes a field with the name of member `id`. That member is
// taken for the field, so a conflict with the update is found here.
fn isWritten(self_: Analyzer&, m: const Module&, id: u32) -> bool {
    if !self_.fields_read {
        self_.fields_read = true;
        for node, index in m.nodes {
            if node.tag != core::Tag.update { continue; }
            for step in m.updateSelectors(index as! u32) {
                if step.kind == core::UpdateKind.field { self_.written_fields.push(m.projection(step.projection).field); }
            }
            for projection in m.updatePath(index as! u32) { self_.written_fields.push(m.projection(projection).field); }
        }
    }
    let name = m.projection(m.node(id).b).field;
    for field in self_.written_fields { if field == name { return true; } }
    return false;
}
// Whether only the caller knows what call `id` gives a part of.
// An indexed write already establishes storage. When that same type
// occurs in an input, forwarding it does not end the loan.
fn givesPartLater(self_: Analyzer&, m: const Module&, id: u32) -> bool {
    let result = m.typeOf(id);
    let writes .= self_.write_item.get(result);
    var open = false;
    for child in m.call(id).arguments {
        let input = m.typeOf(child);
        if writes && occurs(m, result, input, false, 0) { return false; }
        if openType(self_, m, input) { open = true; }
    }
    return open;
}
// Whether call `id` of such a member, with a result of type `ty`, is taken to
// give a value of its own. For `member` see `Unsure`. An array can
// own its slots before the caller chooses their type. Specialization
// must still check any nested ownership the body relies on.
fn givesOwn(self_: Analyzer&, m: const Module&, id: u32, ty: u32, member: bool) -> bool {
    if !owns(self_, m, ty) || (member && lends(self_, m, ty)) { return !member; }
    if self_.trial { return self_.noted[id]; }
    if !self_.dry { note(self_, Unsure { node: id, body: self_.body, member: member, .. }); }
    return !member;
}
fn note(self_: Analyzer&, call: Unsure) {
    if self_.noted[call.node] { return; }
    self_.noted[call.node] = true;
    self_.unsure.push(call);
}
// Whether a value of type `ty` is a function, or may be one for the caller.
fn functionLater(m: const Module&, ty: u32) -> bool {
    let tag = m.types.node(plainType(m, ty)).tag;
    return tag == types::Tag.function || tag == types::Tag.variable || tag == types::Tag.rigid || tag == types::Tag.bound;
}
// The same for a named function given some of its arguments: `mk row` with
// `func mk rows -> k => rows.at k`.
fn readerValue(self_: Analyzer&, m: const Module&, id: u32, head: u32, binding: u32) {
    if self_.trial || self_.dry || self_.inner[id] || binding == 0 || m.node(head).tag != core::Tag.reference { return; }
    let shape = m.bindings[binding];
    if shape.scheme.variables.len == 0 || shape.kind == iface::Kind.local || shape.kind == iface::Kind.parameter { return; }
    if m.types.node(plainType(m, m.typeOf(id))).tag != types::Tag.function || !openType(self_, m, finalType(m, m.typeOf(id))) { return; }
    if self_.reader_state[binding] != 2 && shape.scheme.obligations.len == 0 { return; }
    if selectedType(m, m.bodies[self_.body].scheme, finalType(m, m.typeOf(id))) { note(self_, Unsure { node: id, body: self_.body, value: true, .. }); }
}
// Whether a member or a function that only the caller knows may ask for an
// array where `scheme` has `ty`. Other generic code cannot change such a
// value: `bucket_upsert (always value) map`.
fn selectedType(m: const Module&, scheme: types::Scheme, ty: u32) -> bool {
    for variable in m.types.list(scheme.variables) {
        if !occurs(m, variable, ty, false, 0) { continue; }
        for goal in m.obligations[scheme.obligations.start..scheme.obligations.start + scheme.obligations.len] {
            if goal.kind != types::ObligationKind.field && goal.kind != types::ObligationKind.dispatch && goal.kind != types::ObligationKind.callee_use { continue; }
            for part in [goal.ty, goal.result, goal.other, goal.signature] {
                if part != 0 && occurs(m, variable, part, false, 0) { return true; }
            }
        }
    }
    return false;
}
// Member `head` as a function value `id`, with some of its arguments or none.
fn memberValue(self_: Analyzer&, m: const Module&, id: u32, head: u32) {
    let ty = m.typeOf(id);
    if self_.trial || self_.dry || self_.heads[id] || self_.inner[id] || !functionLater(m, ty) { return; }
    if !selectedByCaller(m, head) || calleeBinding(self_, m, head) != 0 { return; }
    let result = finalType(m, plainType(m, ty));
    if owns(self_, m, result) || openType(self_, m, result) { note(self_, Unsure { node: id, body: self_.body, value: true, .. }); }
}
fn analyzeSelected(module: const Module&, out: core::Diagnostic[>..<]&, origins: OriginInfo[>..<]&, collect_origins: bool, check_body: const bool[:], needed_callee: const bool[:], selective: bool, nodes: core::Node[:] = default<core::Node[:]>()) {
    if !selective && moduleIsPureScalar(module) { return; }
    if !analyzer_in_use {
        analyzer_in_use = true;
        analyzeSelectedWith(reusable_analyzer, module, collect_origins, check_body, needed_callee, selective);
        if reusable_analyzer.unsure.len != 0 && !collect_origins { settle(reusable_analyzer, module, needed_callee, selective); }
        report(reusable_analyzer, out, origins, collect_origins);
        markLaterReads(reusable_analyzer, module, nodes);
        markRelied(reusable_analyzer, module, nodes);
        resetAnalyzer(reusable_analyzer);
        analyzer_in_use = false;
        return;
    }
    var local_analyzer = Analyzer { .. };
    analyzeSelectedWith(local_analyzer, module, collect_origins, check_body, needed_callee, selective);
    if local_analyzer.unsure.len != 0 && !collect_origins { settle(local_analyzer, module, needed_callee, selective); }
    report(local_analyzer, out, origins, collect_origins);
    markLaterReads(local_analyzer, module, nodes);
    markRelied(local_analyzer, module, nodes);
}
fn analyzeSelectedWith(analyzer: Analyzer&, module: const Module&, collect_origins: bool, check_body: const bool[:], needed_callee: const bool[:], selective: bool) {
    analyzer.collect_origins = collect_origins;
    analyzer.explain = explainSharingEnabled();
    {
        let binding_count = module.bindings.len;
        analyzer.reader_state.resize(binding_count, 0);
        analyzer.reader_arity.resize(binding_count, 0);
        analyzer.comptime_reader.resize(binding_count, 0);
        analyzer.member_kind.resize(binding_count, 0);
        analyzer.non_escaping_arity.resize(binding_count, 0);
        analyzer.local_binding_index.resize(binding_count, 0);
        for binding, index in module.bindings {
            if index == 0 { continue; }
            let target = binding.target;
            if target.unit == 0 && target.binding < binding_count {
                analyzer.local_binding_index[target.binding] = index as! u32;
            } else {
                analyzer.binding_index.insert(((target.unit as u64) << 32) | target.binding, index as! u32);
            }
        }
    }
    for template in module.member_templates { if template.binding < analyzer.member_kind.len { analyzer.member_kind[template.binding] = 1; } }
    for member in module.implementation_members {
        if member.target.unit != 0 && member.target.unit != module.unit { continue; }
        if member.target.binding != 0 && member.target.binding < analyzer.member_kind.len { analyzer.member_kind[member.target.binding] = 2; }
    }
    let binding_count = module.bindings.len;
    let node_count = module.nodes.len;
    let type_count = module.types.nodes.len;
    analyzer.facts.resize(binding_count, none);
    analyzer.touch.resize(binding_count, 0);
    if analyzer.explain || analyzer.collect_origins {
        analyzer.killer.resize(binding_count, 0);
    }
    analyzer.weakened_at.resize(binding_count, 0);
    if analyzer.collect_origins {
        analyzer.borrow_site.resize(binding_count, 0);
        analyzer.borrow_holder.resize(binding_count, 0);
    }
    analyzer.loan_holds.resize(binding_count, 0);
    analyzer.loan_ended.resize(binding_count, false);
    analyzer.ever_read.resize(binding_count, false);
    analyzer.was_owner.resize(binding_count, false);
    analyzer.bind_nodes.resize(binding_count, 0);
    analyzer.own_value.resize(binding_count, false);
    analyzer.outside.resize(binding_count, false);
    analyzer.in_shown.resize(binding_count, false);
    analyzer.kills.resize(binding_count, 0);
    analyzer.kept.resize(binding_count, false);
    analyzer.taken_over.resize(binding_count, false);
    analyzer.blame.resize(binding_count, 0);
    analyzer.flows.resize(binding_count, false);
    analyzer.born.resize(binding_count, 0);
    analyzer.depth.resize(binding_count, 0);
    analyzer.home.resize(binding_count, 0);
    analyzer.stamp.resize(binding_count, 0);
    analyzer.changed_slot.resize(binding_count, -1);
    analyzer.fork_taint.resize(binding_count, 0);
    analyzer.non_freezable.resize(binding_count, false);
    // A closure can be the last reader of one capture but not its
    // siblings. Give each capture in the extra table its own read site.
    analyzer.last_read.resize(node_count + module.extra.len, false);
    analyzer.proj_parent.resize(node_count, 0);
    analyzer.heads.resize(node_count, false);
    analyzer.noted.resize(node_count, false);
    analyzer.inner.resize(node_count, false);
    analyzer.lent_arguments.resize(node_count, false);
    analyzer.open_cache.resize(type_count, 0);
    analyzer.keeps_cache.resize(module.types.operations.len, 0);
    analyzer.row_keeps_cache.resize(module.types.effects.rows.len, 0);
    analyzer.holds_cache.resize(type_count, 0);
    analyzer.owns_cache.resize(type_count, 0);
    analyzer.lends_cache.resize(type_count, 0);
    analyzer.calls_cache.resize(type_count, 0);
    analyzer.holds_keeper_cache.resize(type_count, 0);
    analyzer.holds_keeper_takers_stamp.resize(type_count, 0);
    analyzer.holds_keeper_takers_val.resize(type_count, 0);
    analyzer.holds_keeper_takers_gen = 1;
    indexedStorage(analyzer, module);
    // A summary can only help a complete call with a non-scalar argument.
    // Record eligible local functions here. Most modules never request one.
    for body, bi in module.bodies {
        if bi == 0 || body.root == 0 || !body.is_function || body.binding >= binding_count { continue; }
        if selective && !needed_callee[bi] { continue; }
        let params = module.bodyParameters(body);
        if params.len == 0 || params.len > 32 { continue; }
        for p in params {
            if p.ty > types::never {
                analyzer.non_escaping_arity[body.binding] = params.len as! u8;
                break;
            }
        }
    }
    for merge in module.merges {
        if merge.then_binding < analyzer.flows.len { analyzer.flows[merge.then_binding] = true; }
        if merge.else_binding < analyzer.flows.len { analyzer.flows[merge.else_binding] = true; }
    }
    for carry in module.loop_carries {
        if carry.incoming < analyzer.flows.len { analyzer.flows[carry.incoming] = true; }
        if carry.backedge < analyzer.flows.len { analyzer.flows[carry.backedge] = true; }
    }
    for node, id in module.nodes {
        if node.tag != core::Tag.suite || node.c == 0 { continue; }
        let cursor = scopedCursor(analyzer, module, id as! u32);
        if cursor < analyzer.flows.len { analyzer.flows[cursor] = false; }
    }
    // Check named producers before their consumers, including producers
    // declared later or reused from a previous successful check.
    for pass in 0..2 {
        for body, index in module.bodies {
            if index == 0 || body.root == 0 { continue; }
            let step = returnedStep(module, body);
            if (step != 0) != (pass == 0) { continue; }
            if selective && !check_body[index] && (step == 0 || !needed_callee[index]) { continue; }
            analyzer.body = index as! u32;
            checkBody(analyzer, module, body, step);
        }
    }
    analyzer.body = 0;
    // Validate field default expressions declared on types in this module:
    // `field.default` in `#for` builders treats them as fresh owned values, so
    // an owning field default cannot alias an immutable module `const` pool.
    if !selective {
    for tt in module.type_tags {
        if !tt.has_default || tt.value == 0 || tt.value >= module.nodes.len { continue; }
        if tt.nominal.unit != 0 && tt.nominal.unit != module.unit { continue; }
        if module.node(tt.value).tag == core::Tag.invalid { continue; }
        analyzer.in_fork = 0;
        analyzer.hidden_inputs.clear();
        analyzer.owned_result = tt.value;
        analyzer.exempt_root = 0;
        analyzer.keeps_root = 0;
        analyzer.lent_constant = false;
        analyzer.function_roots.push(tt.value);
        {
            let mark = analyzer.trail.len;
            let loan_mark = analyzer.loan_trail_binding.len;
            analyzer.dry = true;
            analyzer.probing += 1;
            analyzer.reads.resize(0);
            visit(analyzer, module, tt.value);
            lastReads(analyzer, 0);
            analyzer.probing -= 1;
            analyzer.dry = false;
            undo(analyzer, mark);
            undoLoanEnded(analyzer, loan_mark);
        }
        analyzer.result_node = tt.value;
        let value = visit(analyzer, module, tt.value);
        analyzer.result_node = 0;
        if !value.exits { ownedResult(analyzer, module, tt.value, value); }
        escape(analyzer, value);
        analyzer.function_roots.resize(analyzer.function_roots.len - 1);
    }
    }
}
fn report(analyzer: Analyzer&, out: core::Diagnostic[>..<]&, origins: OriginInfo[>..<]&, collect_origins: bool) {
    sort(analyzer.rejections[..]) { a, b => a.node < b.node }
    var previous: u32 = 0;
    for rejection in analyzer.rejections {
        if rejection.node == previous { continue; }
        previous = rejection.node;
        if collect_origins {
            origins.push(OriginInfo {
                code: rejection.code,
                span: rejection.span,
                has_origin: rejection.has_origin,
                origin_start: rejection.origin_span.start,
                origin_end: rejection.origin_span.end,
                origin_kind: originKindName(rejection.origin_kind),
                subject_start: rejection.subject_span.start,
                subject_end: rejection.subject_span.end,
                holder_start: rejection.holder_span.start,
                holder_end: rejection.holder_span.end,
            });
        } else {
            out.push(core::Diagnostic { code: rejection.code, span: rejection.span });
        }
    }
}

// A function can wrap its result in a suite and a function exit block.
// Follow only a single return at each level, never past earlier exits.
fn returnedStep(m: const Module&, body: core::Body) -> u32 {
    if !body.is_function { return 0; }
    var id = body.root;
    for _ in 0..8 {
        let n = m.node(id);
        if n.tag == core::Tag.closure && n.b != 0 { return m.closure(id).parameter.binding; }
        if n.tag != core::Tag.block_ || n.b != 1 { return 0; }
        let ret = m.node(m.children(id)[0]);
        if ret.tag != core::Tag.return_ || (ret.b != id && ret.b != body.root) { return 0; }
        id = ret.a;
    }
    return 0;
}
// A pattern on a parameter lowers to its destructuring followed by
// the remaining curried arguments. Once a caller supplies an owned
// argument it must supply those arguments in the same call.
fn patternTail(m: const Module&, body: core::Body) -> u32 {
    if !body.is_function || m.binding(body.binding).capability_parameters.own == 0 { return 0; }
    var id = body.root;
    for _ in 0..32 {
        if m.node(id).tag != core::Tag.block_ { break; }
        let items = m.children(id);
        if items.len != 2 { return 0; }
        let pat = m.node(items[0]);
        let ret = m.node(items[1]);
        if pat.tag != core::Tag.pattern_bind || pat.c != 0 || ret.tag != core::Tag.return_ || ret.b != id { return 0; }
        let input = m.localBinding(pat.b);
        if input == 0 || m.binding(input).kind != iface::Kind.parameter { return 0; }
        id = ret.a;
    }
    if id == body.root || m.node(id).tag != core::Tag.closure || m.node(id).b != 0 { return 0; }
    return id;
}
fn checkBody(analyzer: Analyzer&, module: const Module&, body: core::Body, step: u32) {
    analyzer.in_fork = 0;
    analyzer.closed_rows = body.closed_rows;
    if body.closed_rows.len != 0 {
        analyzer.holds_keeper_takers_gen += 1;
        if analyzer.holds_keeper_takers_gen == 0 {
            for &s in analyzer.holds_keeper_takers_stamp { s = 0; }
            analyzer.holds_keeper_takers_gen = 1;
        }
    }
    // An `own` parameter arrives unique all the way down: every call
    // names this function and gives up an argument that was.
    let own = module.bindings[body.binding].capability_parameters.own;
    var arrow = module.bindings[body.binding].scheme.root;
    for parameter, position in module.bodyParameters(body) {
        if arrow != 0 && module.types.node(arrow).tag == types::Tag.function {
            if exposesStreamState(analyzer, module, arrow) {
                rejectSubject(analyzer, module, body.root, core::Code.stream_state, parameter.binding);
            }
            arrow = module.types.node(arrow).b;
        }
        if !local(analyzer, parameter.binding) { continue; }
        analyzer.home[parameter.binding] = body.root;
        if own != 0 && body.is_function && position < 32 && (own >> (position as! u32)) & 1 != 0 && !isNonUniqueStorage(module, module.binding(parameter.binding).ty) {
            set(analyzer, parameter.binding, deep);
            analyzer.taken_over[parameter.binding] = true;
        }
    }
    analyzer.owned_result = 0;
    let kind = analyzer.member_kind[body.binding];
    analyzer.exempt_root = 0;
    analyzer.keeps_root = 0;
    // An entry's result goes to the host, which copies it.
    // So may a `lent` function return what it shares, while `=` exists.
    let named = module.bindings[body.binding];
    analyzer.hidden_inputs.clear();
    if named.scheme.variables.len != 0 && body.is_function { findHiddenInputs(analyzer, module, body.binding); }
    let lent = body.is_function && named.kind == iface::Kind.global && !named.capability_parameters.owned_results && kind == 0;
    let to_host = (body.runtime || body.exported || lent) && own == 0;
    // `lent const again = same` names a `lent` function: not a use of it as a value.
    analyzer.lent_constant = !body.is_function && named.kind == iface::Kind.global && !named.capability_parameters.owned_results;
    if kind == 1 || to_host { analyzer.exempt_root = body.root; }
    if kind == 1 { analyzer.keeps_root = body.root; }
    if kind != 1 && !to_host && body.is_function { analyzer.owned_result = body.root; }
    analyzer.function_roots.push(body.root);
    analyzer.chain = patternTail(module, body);
    if analyzer.chain != 0 {
        analyzer.chained_base.push(0);
        analyzer.chained.append(module.closureCaptures(analyzer.chain));
    }
    // The dry run: log the reads, judge nothing, keep no fact.
    {
        let mark = analyzer.trail.len;
        let loan_mark = analyzer.loan_trail_binding.len;
        analyzer.dry = true;
        analyzer.probing += 1;
        analyzer.reads.resize(0);
        visit(analyzer, module, body.root);
        lastReads(analyzer, 0);
        analyzer.probing -= 1;
        analyzer.dry = false;
        undo(analyzer, mark);
        undoLoanEnded(analyzer, loan_mark);
    }
    analyzer.named_step = step;
    analyzer.result_node = body.root;
    let value = visit(analyzer, module, body.root);
    analyzer.result_node = 0;
    if analyzer.owned_result != 0 && !value.exits { ownedResult(analyzer, module, body.root, value); }
    escape(analyzer, value);
    analyzer.function_roots.resize(analyzer.function_roots.len - 1);
    if analyzer.chain != 0 {
        analyzer.chain = 0;
        analyzer.chained.clear();
        analyzer.chained_base.clear();
    }
    if analyzer.named_step != 0 {
        analyzer.named_producers.insert(body.binding, body.parameters.len);
        analyzer.named_step = 0;
    }
}
// ---- Facts -------------------------------------------------------------

fn local(self_: const Analyzer&, binding: u32) -> bool { return binding != 0 && binding < self_.facts.len; }
fn set(self_: Analyzer&, binding: u32, fact: Fact, defined: bool = false) {
    if !local(self_, binding) || (!defined && self_.facts[binding] == fact) { return; }
    self_.trail.push(Change { binding: binding, old: self_.facts[binding], defined: defined });
    self_.facts[binding] = fact;
    if !self_.dry && (unique(fact) || fact == deferred) { self_.was_owner[binding] = true; }
    if unique(fact) { self_.own_value[binding] = true; }
    self_.touch[binding] += 1;
    if self_.with_cell_aliases.len != 0 {
        for wi in 0..self_.with_cell_latest.len {
            if self_.with_cell_latest[wi] == binding {
                let root = self_.with_cells[wi];
                if root != binding && local(self_, root) && self_.facts[root] != fact {
                    self_.trail.push(Change { binding: root, old: self_.facts[root] });
                    self_.facts[root] = fact;
                    self_.touch[root] += 1;
                }
            }
        }
    }
}
fn kill(self_: Analyzer&, binding: u32) {
    if !local(self_, binding) { return; }
    // Something else holds it now, for good. If the name borrowed its
    // value, what it borrowed from stays shared too.
    self_.touch[binding] += 1;
    self_.kills[binding] += 1;
    if (self_.explain || self_.collect_origins) && self_.facts[binding] != none && self_.facts[binding] != spent { self_.killer[binding] = self_.at; }
    keepLoans(self_, binding, false);
    share(self_, binding);
}
// Something else holds `binding` as well.
fn share(self_: Analyzer&, binding: u32) {
    if self_.facts[binding] == spent || self_.facts[binding] == once { return; }
    // A part that was given away stays given away.
    if partSpent(self_, self_.facts[binding]) { set(self_, binding, spent); return; }
    set(self_, binding, none);
}
// What `binding` borrowed stays shared for good.
fn keepLoans(self_: Analyzer&, binding: u32, for_good: bool) {
    if self_.loan_holds[binding] == 0 { return; }
    for loan, at in self_.loans {
        if !loan.live || loan.holder != binding { continue; }
        self_.loans[at].live = false;
        if for_good { setKept(self_, loan.source, true); }
        if loan.kills != self_.kills[loan.source] { continue; }
        // An escaped reader prevents any other reader from giving
        // this storage back. Preserve independently owned siblings.
        if loan.len == 0 {
            self_.kills[loan.source] += 1;
        } else {
            for &other in self_.loans {
                if other.live && other.source == loan.source && other.kills == loan.kills && pathPrefix(loanPath(self_, loan), loanPath(self_, other)) {
                    other.fact = none;
                }
            }
        }
    }
    self_.loan_holds[binding] = 0;
}
fn loanPath(self_: const Analyzer&, loan: Loan) -> const u32[:] {
    return self_.loan_fields[loan.start..loan.start + loan.len];
}
fn pathPrefix(prefix: const u32[:], path: const u32[:]) -> bool {
    if prefix.len > path.len { return false; }
    for symbol, at in prefix { if symbol != path[at] { return false; } }
    return true;
}
// The closest enclosing reader holds the fact to split or restore.
// For equal paths only the earliest live reader carries that fact.
fn coveringLoan(self_: const Analyzer&, source: u32, path: const u32[:]) -> i64 {
    var best: i64 = -1;
    for loan, at in self_.loans {
        if !loan.live || loan.source != source || loan.kills != self_.kills[source] { continue; }
        if best >= 0 && self_.loans[best].len >= loan.len { continue; }
        if pathPrefix(loanPath(self_, loan), path) { best = at; }
    }
    return best;
}
fn borrow(self_: Analyzer&, m: const Module&, holder: u32, source: u32, node: u32, direct: bool = false) {
    if !local(self_, holder) || !local(self_, source) || source == holder || self_.facts[source] == spent { kill(self_, source); return; }
    // A row read out of a collected array can outlive that array. Keep
    // both the immediate owner and its outstanding input loans live.
    if self_.loan_holds[source] != 0 {
        // A record of views has no storage of its own to keep live.
        let views = viewHolder(self_, m, m.binding(source).ty, holder) != 0;
        let move = moves(self_, m, node, source) && !self_.flows[source];
        if !transferLoans(self_, source, holder, move) { kill(self_, source); return; }
        if views || move { return; }
    }
    // Only the first access after a chain of plain projections can
    // separate indices. A nested index belongs to a different array.
    let mark = self_.loan_fields.len;
    var access: u32 = 0;
    var cursor = node;
    while cursor != 0 {
        let n = m.node(cursor);
        if n.tag == core::Tag.project {
            // An open row can give a physical field a dispatch signature.
            // Keep the field separate, but require a static receiver for
            // an index proof. A member call can observe its entire receiver.
            if m.dispatchSignature(cursor) != 0 {
                if calleeBinding(self_, m, cursor) != 0 { break; }
                access = 0;
            }
            let symbol = m.projection(n.b).field;
            if symbol == 0 { break; }
            self_.loan_fields.push(symbol);
            cursor = n.a;
            continue;
        }
        let base = readBase(m, cursor);
        if base == 0 { break; }
        self_.loan_fields.resize(mark);
        access = 0;
        if direct && cursor == node { access = node; }
        cursor = base;
    }
    if m.localBinding(cursor) != source {
        self_.loan_fields.resize(mark);
        access = 0;
    }
    let count = self_.loan_fields.len - mark;
    for i in 0..(count / 2) {
        let end = mark + count - 1 - i;
        let symbol = self_.loan_fields[end];
        self_.loan_fields[end] = self_.loan_fields[mark + i];
        self_.loan_fields[mark + i] = symbol;
    }
    let path = self_.loan_fields[mark..];
    // In `rows[0] := value`, the reader may see what `self` stands for. For
    // `world.rows[0]`, only a reader of `world.rows` counts: a call such as
    // `clock_of world` mostly reads another field.
    for at in 0..self_.open_updates.len {
        let open = self_.open_updates[at];
        if open.binding != source || (open.field != 0 && (path.len == 0 || path[0] != open.field)) { continue; }
        kill(self_, open.self_binding);
    }
    let parent = coveringLoan(self_, source, path);
    var saved = none;
    if parent < 0 {
        saved = partFact(self_, self_.facts[source], path);
        set(self_, source, replace(self_, self_.facts[source], path, sharedPart(self_, saved)));
    } else if self_.loans[parent].len < count {
        let suffix = path[self_.loans[parent].len..];
        let fact = self_.loans[parent].fact;
        saved = partFact(self_, fact, suffix);
        self_.loans[parent].fact = replace(self_, fact, suffix, sharedPart(self_, saved));
    }
    self_.loans.push(Loan { holder: holder, source: source, start: mark as! u32, len: count as! u32, fact: saved, kills: self_.kills[source], live: true, access: access });
    if self_.collect_origins {
        self_.borrow_site[source] = self_.at;
        self_.borrow_holder[source] = holder;
    }
    self_.loan_holds[holder] += 1;
    setLoanEnded(self_, holder, false);
}
enum LoanEnd { last_read, block_end, early_break }

// A break ends this block's loans on one path. Include the restored
// ownership in the join, but leave the readers live on the other path.
fn giveBackLoans(self_: Analyzer&, mark: i64, end: LoanEnd) {
    if mark == self_.loans.len { return; }
    var saved: Loan[>..<] = [];
    if end == LoanEnd.early_break { saved.append(self_.loans[..]); }
    for at in mark..self_.loans.len {
        let loan = self_.loans[at];
        if !loan.live || (end == LoanEnd.last_read && !self_.loan_ended[loan.holder]) { continue; }
        if end == LoanEnd.last_read {
            var in_use = false;
            for held in self_.arguments_held { in_use = in_use || held == loan.holder; }
            if in_use { continue; }
        }
        self_.loans[at].live = false;
        if end != LoanEnd.early_break && self_.loan_holds[loan.holder] != 0 { self_.loan_holds[loan.holder] -= 1; }
        if !local(self_, loan.source) || self_.kept[loan.source] || self_.kills[loan.source] != loan.kills || self_.facts[loan.source] == spent { continue; }
        let path = loanPath(self_, loan);
        let parent = coveringLoan(self_, loan.source, path);
        if parent < 0 {
            set(self_, loan.source, replace(self_, self_.facts[loan.source], path, loan.fact));
        } else if self_.loans[parent].len < loan.len {
            let enclosing = self_.loans[parent];
            self_.loans[parent].fact = replace(self_, enclosing.fact, path[enclosing.len..], loan.fact);
        } else if parent > at {
            self_.loans[parent].fact = loan.fact;
        }
    }
    if end == LoanEnd.early_break {
        for loan, i in saved { self_.loans[i] = loan; }
    } else if end == LoanEnd.block_end {
        self_.loan_fields.resize(self_.loans[mark].start);
        self_.loans.resize(mark);
    }
}
// Replacing a record detaches readers of that subtree. If a reader
// sees an enclosing record, it also sees the unchanged siblings in it:
// none of its descendants may restore ownership on the new version.
fn moveLoans(self_: Analyzer&, source: u32, successor: u32, path: const u32[:], disjoint: bool = false) {
    if self_.loans.len == 0 || !local(self_, source) || !local(self_, successor) { return; }
    var cut = path.len;
    if !disjoint {
        for loan in self_.loans {
            if loan.live && loan.source == source && loan.kills == self_.kills[source] &&
                loan.len < cut && pathPrefix(loanPath(self_, loan), path) { cut = loan.len; }
        }
    }
    for &loan in self_.loans {
        if !loan.live || loan.source != source { continue; }
        if self_.kills[source] != loan.kills || (!disjoint && pathPrefix(path[..cut], loanPath(self_, loan))) {
            loan.live = false;
            if self_.loan_holds[loan.holder] != 0 { self_.loan_holds[loan.holder] -= 1; }
            continue;
        }
        loan.source = successor;
        loan.kills = self_.kills[successor];
    }
}
// Sets the fact of a version at its definition.
fn define(self_: Analyzer&, binding: u32, fact: Fact) { defineOuter(self_, binding, settle(self_, fact)); }
// For the next version of a name, which may keep its `outer` parts.
fn defineOuter(self_: Analyzer&, binding: u32, fact: Fact) {
    if local(self_, binding) {
        var loop_id: u32 = 0;
        if self_.loops.len != 0 { loop_id = self_.loops[self_.loops.len - 1].id; }
        self_.born[binding] = loop_id;
        self_.depth[binding] = self_.blocks.len;
        setKept(self_, binding, false);
        if self_.function_roots.len != 0 { self_.home[binding] = self_.function_roots[self_.function_roots.len - 1]; }
        if self_.has_outer && !self_.in_shown[binding] && (fact == outer || fact == outer_shell || (fact >= first_record && fact < spent)) {
            self_.in_shown[binding] = true;
            self_.shown_names.push(binding);
        }
    }
    set(self_, binding, fact, true);
}
// The function returns, so nothing reads the names outside its blocks again.
// The caller restores the facts.
fn leaveOuter(self_: Analyzer&) {
    if !self_.has_outer || self_.function_roots.len == 0 { return; }
    for at in 0..self_.shown_names.len {
        let binding = self_.shown_names[at];
        if self_.home[binding] != self_.function_roots[self_.function_roots.len - 1] { continue; }
        let fact = carriedOn(self_, self_.facts[binding]);
        if fact != self_.facts[binding] { set(self_, binding, fact); }
    }
}
// A read of `binding` at `node`, for the dry run.
fn read(self_: Analyzer&, binding: u32, node: u32) {
    if self_.dry && local(self_, binding) { self_.reads.push(binding); self_.reads.push(node); self_.ever_read[binding] = true; }
}
// Marks a node in the log that writes to a value without reading it.
let written: u32 = 0x80000000;
// Beside an update's own id: whether its change shows outside any block.
let shown_outside: u32 = 0x40000000;
fn carryKey(loop_id: u32, binding: u32) -> u64 { return ((loop_id as u64) << 32) | (binding as u64); }
// How many of the open loops are around the place that defines `binding`.
fn loopsAround(self_: const Analyzer&, binding: u32) -> i64 {
    var inside = self_.loops.len;
    while inside != 0 && self_.loops[inside - 1].id != self_.born[binding] { inside -= 1; }
    return inside;
}
// Whether block `at` is in the value of an update of `binding`, or in a call
// after an argument that lends it. The update changes one part after the
// block, and the outer name keeps the others. The call reads the argument
// after the block.
fn updatedAround(self_: const Analyzer&, binding: u32, at: i64) -> bool {
    for open in self_.open_updates { if open.binding == binding && open.at <= at { return true; } }
    if at >= 0 { for held in self_.arguments_held[..self_.blocks[at].held] { if held == binding { return true; } } }
    return false;
}
// Whether a value from before loop `id` is still read after it, under a name
// outside a block that keeps its own scope.
fn keptOutside(self_: const Analyzer&, binding: u32, id: u32) -> bool {
    if updatedAround(self_, binding, self_.blocks.len - 1) { return true; }
    var last: u32 = 0;
    let found .= self_.last_carries.get(carryKey(id, binding));
    if found { last = found; }
    // `do` keeps what it rebinds to itself. The outer name then still has
    // the old value: later in the function, or when a loop around comes back.
    let kept = last == 0 || (last == last_in_scope && self_.home[binding] != self_.function_roots[self_.function_roots.len - 1]);
    if kept || withCellSlot(self_, binding) >= 0 { return kept; }
    var inside = loopsAround(self_, binding);
    if last >= last_in_function { inside = max(inside, (last - last_in_function) as i64); }
    return inside < self_.loops.len;
}
// The same for the array that `for x := in` changes. A name or a field is
// spent afterwards in a `do:`, which a `region:` or a `fork` undoes at its end.
fn outsideScope(self_: Analyzer&, binding: u32, id: u32) -> bool {
    if self_.function_roots.len == 0 || !local(self_, binding) { return false; }
    if self_.home[binding] == self_.function_roots[self_.function_roots.len - 1] { return false; }
    if !self_.dry { return keptOutside(self_, binding, id); }
    self_.loop_reads.insert(id, 1);
    read(self_, binding, id);
    return false;
}
// For a part such as `rows[0]` the name stays the same, inside the block and
// after it. Only the reads after the innermost block count.
fn partOutsideBlock(self_: Analyzer&, binding: u32, id: u32) -> bool {
    if !local(self_, binding) || self_.depth[binding] >= self_.blocks.len { return false; }
    return keptAfterBlock(self_, binding, id, self_.blocks.len - 1);
}
// Whether anything reads `binding` after block `at`, which holds update `id`.
fn keptAfterBlock(self_: Analyzer&, binding: u32, id: u32, at: i64) -> bool {
    if self_.dry { self_.part_updates.push(PartUpdate { binding: binding, id: id, at: at }); return false; }
    var last: u32 = 0;
    let found .= self_.last_carries.get(carryKey(id, binding));
    if found { last = found; }
    var inside = loopsAround(self_, binding);
    if last >= last_in_function { inside = max(inside, (last - last_in_function) as i64); }
    return last == 0 || inside < self_.blocks[at].around || updatedAround(self_, binding, at);
}
fn endPartUpdates(self_: Analyzer&) {
    if !self_.dry { return; }
    var kept: i64 = 0;
    for at in 0..self_.part_updates.len {
        let entry = self_.part_updates[at];
        if entry.at < self_.blocks.len { self_.part_updates[kept] = entry; kept += 1; continue; }
        read(self_, entry.binding, entry.id + written);
    }
    self_.part_updates.resize(kept);
    self_.straight = min(self_.straight, kept);
}
// A `return` from block `block_at`. Where that is around the block that an
// update just before it counts for, the update's path ends here and not at the
// end of its block. A `break` instead carries the changed value to its loop.
fn leaveBlocks(self_: Analyzer&, block_at: i64) {
    if !self_.dry { return; }
    var kept = self_.straight;
    for at in self_.straight..self_.part_updates.len {
        let entry = self_.part_updates[at];
        if block_at < entry.at { read(self_, entry.binding, entry.id + written); }
        else { self_.part_updates[kept] = entry; kept += 1; }
    }
    self_.part_updates.resize(kept);
    self_.straight = kept;
}
// The innermost block around the place that defines `binding` and an update of
// it here, or -1. With `strict`, a block whose changes to `binding` may not
// show outside it: something uses its value, as in `let x = do:`, or a loop in
// it does the update. Any other block may do single updates.
fn blockAround(self_: const Analyzer&, binding: u32, strict: bool) -> i64 {
    if !local(self_, binding) || withCellSlot(self_, binding) >= 0 { return -1; }
    var at = self_.blocks.len - 1;
    while at >= self_.depth[binding] {
        let around = self_.blocks[at];
        if around.scoped && (!strict || around.used || around.around < self_.loops.len) { return at; }
        at -= 1;
    }
    return -1;
}
// The fact that loop `id` starts with for a value from before it.
fn incomingFact(self_: Analyzer&, carry: core::LoopCarry, id: u32) -> Fact {
    let binding = carry.incoming;
    if self_.dry { self_.loop_reads.insert(id, 1); }
    read(self_, binding, id);
    if !local(self_, binding) { return none; }
    if self_.dry { return settle(self_, self_.facts[binding]); }
    if keptOutside(self_, binding, id) {
        if local(self_, carry.iteration) && (self_.facts[binding] != none || self_.outside[binding]) { self_.outside[carry.iteration] = true; }
        return none;
    }
    if local(self_, carry.iteration) && self_.outside[binding] { self_.outside[carry.iteration] = true; }
    return settle(self_, self_.facts[binding]);
}
// Two disjoint paths reach the same continuation. Mark the split only
// after their reads, so a later use still prevents moving in either arm.
fn alternatives(self_: Analyzer&, begin: i64, mid: i64) {
    if !self_.dry || begin >= mid || mid >= self_.reads.len { return; }
    self_.reads.push(0);
    self_.reads.push(begin as! u32);
    self_.reads.push(0);
    self_.reads.push(mid as! u32);
}
// Nothing reads `binding` after `node`, a loop or an update, on this path.
fn noteLast(self_: Analyzer&, node: u32, binding: u32) {
    let key = carryKey(node, binding);
    var last = self_.last_kind;
    if self_.depth[binding] <= self_.last_block || (self_.last_field >= 0 && loopsAround(self_, binding) <= self_.last_field) { last = 0; }
    let before .= self_.last_carries.get(key);
    if before && before > last { last = before; }
    if last != 0 { self_.last_carries.insert(key, last); }
}
// A zero binding ends a branch and stores the two arm starts. Walk each
// arm backwards with the same live-out set, then union the reads before
// visiting the condition. Log changes only while an arm needs undoing.
// The smaller arm is the one undone, bounding work for long else-if chains.
recursive fn lastInRange(self_: Analyzer&, start: i64, end: i64, added: u32[>..<]&, track: bool) {
    var at = end;
    while at > start {
        at -= 2;
        let binding = self_.reads[at];
        if binding == 0 {
            let mid = self_.reads[at + 1] as i64;
            at -= 2;
            let begin = self_.reads[at + 1] as i64;
            let left = mid - begin <= at - mid;
            let mark = added.len;
            if left { lastInRange(self_, begin, mid, added, true); }
            else { lastInRange(self_, mid, at, added, true); }
            let split = added.len;
            for i in mark..split { self_.stamp[added[i]] = 0; }
            if left { lastInRange(self_, mid, at, added, track); }
            else { lastInRange(self_, begin, mid, added, track); }
            for i in mark..split { self_.stamp[added[i]] = self_.generation; }
            if !track { added.resize(mark); }
            at = begin;
            continue;
        }
        if self_.stamp[binding] == self_.generation { continue; }
        if self_.reads[at + 1] >= written { noteLast(self_, self_.reads[at + 1] - written, binding); continue; }
        self_.stamp[binding] = self_.generation;
        if track { added.push(binding); }
        let node = self_.reads[at + 1];
        if !self_.carries_only { self_.last_read[node] = true; }
        if self_.loop_reads.count != 0 && self_.loop_reads.get(node) { noteLast(self_, node, binding); }
    }
}
fn lastReads(self_: Analyzer&, start: i64) {
    self_.generation += 1;
    var added: u32[>..<] = [];
    lastInRange(self_, start, self_.reads.len, added, false);
}
// The same at the end of an arm that does not go on after its join. Some
// path in it may go on after a `do:` around it, or with the next field. Then
// only what is defined in there is gone.
fn lastInArm(self_: Analyzer&, start: i64) {
    let outer = self_.last_kind;
    if self_.block_exit < self_.blocks.len { self_.last_block = self_.block_exit; }
    if self_.field_exit < self_.loops.len { self_.last_field = self_.field_exit; }
    if self_.ends_scope { self_.last_kind = last_in_scope; }
    else if self_.jump < self_.loops.len { self_.last_kind = last_in_body; }
    else { self_.last_kind = last_in_function + (self_.loops.len as! u32); }
    lastReads(self_, start);
    self_.last_kind = outer;
    self_.last_block = -1;
    self_.last_field = -1;
}
// The same for an arm that returns from a `do:` around it. For moves it
// counts as going on.
fn lastInBlock(self_: Analyzer&, start: i64) {
    if !self_.returned || self_.block_exit >= self_.blocks.len { return; }
    self_.carries_only = true;
    lastInArm(self_, start);
    self_.carries_only = false;
}
// Whether the value read at `node` moves out of `binding`: `node` names the
// local, is its last read, and runs once for each definition of it.
fn moves(self_: const Analyzer&, m: const Module&, node: u32, binding: u32) -> bool {
    return movableName(self_, m, node, binding) && self_.last_read[node];
}

// Sharing the loans of a view follows the same scope rules as moving it.
fn movableName(self_: const Analyzer&, m: const Module&, node: u32, binding: u32) -> bool {
    if m.node(node).tag != core::Tag.reference { return false; }
    return movableHere(self_, binding);
}
fn movableHere(self_: const Analyzer&, binding: u32) -> bool {
    if self_.dry || !local(self_, binding) { return false; }
    let wc_slot = withCellSlot(self_, binding);
    if wc_slot >= 0 && wc_slot != self_.rebinding_cell_slot { return false; }
    var loop_id: u32 = 0;
    if self_.loops.len != 0 { loop_id = self_.loops[self_.loops.len - 1].id; }
    if self_.function_roots.len == 0 { return false; }
    let root = self_.function_roots[self_.function_roots.len - 1];
    // A loop gives a local of an earlier iteration away again, unless the
    // function is being left.
    if self_.born[binding] != loop_id && self_.leaving_root != root { return false; }
    return self_.home[binding] == root;
}
fn ownedInScope(self_: const Analyzer&, binding: u32, loop_id: u32) -> bool {
    if self_.born[binding] == loop_id { return true; }
    if self_.function_roots.len == 0 { return false; }
    let root = self_.function_roots[self_.function_roots.len - 1];
    if self_.home[binding] != root || withCellSlot(self_, binding) >= 0 { return false; }
    if self_.leaving_root == root { return true; }
    if self_.leaving_loop != 0 {
        var target_idx: i64 = -1;
        for lf, idx in self_.loops {
            if lf.id == self_.leaving_loop { target_idx = idx; break; }
        }
        if target_idx >= 0 {
            let enclosing: u32 = if target_idx == 0 { 0 } else { self_.loops[target_idx - 1].id };
            if self_.born[binding] == enclosing { return true; }
            for idx in target_idx..self_.loops.len {
                if self_.born[binding] == self_.loops[idx].id { return true; }
            }
        }
    }
    return false;
}
// Query the dry read log backwards for one field path. The continuation
// after a choice is live in both arms. If the read is in the left arm,
// skip its alternative. In the right arm we reach the read before the
// left arm. Guards precede their bodies and can reach the next guard.
fn lastFieldRead(self_: const Analyzer&, m: const Module&, target: Place, ref_node: u32) -> bool {
    var pos: i64 = 0;
    while pos < self_.reads.len {
        if self_.reads[pos] == target.binding && self_.reads[pos + 1] == ref_node { break; }
        pos += 2;
    }
    if pos == self_.reads.len { return false; }
    var at = self_.reads.len;
    while at > pos + 2 {
        at -= 2;
        let binding = self_.reads[at];
        if binding == 0 {
            let mid = self_.reads[at + 1] as i64;
            at -= 2;
            let begin = self_.reads[at + 1] as i64;
            if begin <= pos && pos < mid { at = mid; }
            continue;
        }
        if binding != target.binding { continue; }
        var node = self_.reads[at + 1];
        if node >= self_.proj_parent.len || node == ref_node || m.localBinding(node) != binding { return false; }
        var other = Place { binding: binding, .. };
        while self_.proj_parent[node] != 0 {
            if other.len == other.fields.len { return false; }
            node = self_.proj_parent[node];
            let symbol = m.projection(m.node(node).b).field;
            if symbol == 0 { return false; }
            other.fields[other.len] = symbol;
            other.len += 1;
        }
        if placesOverlap(target, other) { return false; }
    }
    return true;
}

enum FieldUse { value, binding, row, result }

// A selector on an open parameter has no payload slots yet. Only use
// obligations visible in the function's signature, so calls and callback
// references can check the same selector against the actual input.
fn resultFieldGoal(self_: Analyzer&, m: const Module&, goal: core::Obligation, input: u32, result: u32, binding: u32, position: i64) -> bool {
    if goal.kind != types::ObligationKind.field || unwrapUsage(m, goal.ty) != input { return false; }
    let slot = recordSlot(m, result, goal.name);
    if slot == 0 || !holds(self_, m, slot) { return false; }
    // A module interface has only the field obligation. When the literal
    // is available, distinguish a direct transfer from e.g. @copy x.frame.
    let body .= m.body(binding);
    if !body { return true; }
    let params = m.bodyParameters(body);
    if position >= params.len { return true; }
    var literal = body.root;
    if m.node(literal).tag == core::Tag.block_ && m.children(literal).len == 1 { literal = m.children(literal)[0]; }
    if m.node(literal).tag == core::Tag.return_ { literal = m.node(literal).a; }
    if m.node(literal).tag != core::Tag.record { return true; }
    for child in m.children(literal) {
        let n = m.node(child);
        if n.tag == core::Tag.project && m.localBinding(n.a) == params[position].binding &&
            m.projection(n.b).field == goal.name { return true; }
    }
    return false;
}
fn openResultField(self_: Analyzer&, m: const Module&, node: u32, owner: u32) -> bool {
    let n = m.node(node);
    if !self_.taken_over[owner] || m.localBinding(n.a) != owner || !selectedByCaller(m, node) { return false; }
    let body = m.bodies[self_.body];
    if !body.is_function || self_.home[owner] != body.root { return false; }
    let scheme = m.binding(body.binding).scheme;
    if scheme.variables.len == 0 { return false; }
    let name = m.projection(n.b).field;
    var arrow = m.types.node(scheme.root);
    for parameter, position in m.bodyParameters(body) {
        if arrow.tag != types::Tag.function { return false; }
        if parameter.binding == owner {
            let input = unwrapUsage(m, arrow.a);
            if !borrowVariable(m, input) { return false; }
            let result = finalType(m, scheme.root);
            for goal in m.obligations[scheme.obligations.start..scheme.obligations.start + scheme.obligations.len] {
                if goal.name == name && resultFieldGoal(self_, m, goal, input, result, body.binding, position) { return true; }
            }
            return false;
        }
        arrow = m.types.node(arrow.b);
    }
    return false;
}

// Only an unbroken chain of physical projections can transfer a field.
// In particular, the last symbol of w.sub.items is not a field of w.
// A row extraction spends the entire collection, never a single index.
fn takeField(self_: Analyzer&, m: const Module&, node: u32, owner: u32, use: FieldUse) -> Fact {
    if self_.dry || !local(self_, owner) || m.node(node).tag != core::Tag.project ||
        self_.function_roots.len == 0 || self_.home[owner] != self_.function_roots[self_.function_roots.len - 1] ||
        isWithCell(self_, owner) || self_.kept[owner] { return none; }
    let target, found = place(self_, m, node);
    if !found || target.binding != owner || target.len == 0 { return none; }
    var root = node;
    for symbol in target.fields[..target.len] {
        if symbol == 0 { return none; }
        // A structural record can also identify the slot by name, even
        // when a dotted access shares the outer selector's signature.
        if !physicalProjection(m, root) && fieldType(m, root) == 0 &&
            (use != FieldUse.result || target.len != 1 || !openResultField(self_, m, root, owner)) { return none; }
        root = m.node(root).a;
        if isNonUniqueStorage(m, m.typeOf(root)) { return none; }
    }
    if m.localBinding(root) != owner { return none; }
    var loop_id: u32 = 0;
    if self_.loops.len != 0 { loop_id = self_.loops[self_.loops.len - 1].id; }
    if use != FieldUse.result && !ownedInScope(self_, owner, loop_id) { return none; }
    let path = target.fields[..target.len];
    let part = partFact(self_, self_.facts[owner], path);
    if part == none || partSpent(self_, part) || loopLoan(part) || (use == FieldUse.row && part != deep) { return none; }
    for held in self_.argument_places { if placesOverlap(target, held) { return none; } }
    for update in self_.open_updates { if update.binding == owner { return none; } }
    // A direct binding can also inherit a last-use local's weaker
    // fact. Killing the local keeps any loans it held from ending early.
    if use == FieldUse.binding && target.len == 1 && moves(self_, m, root, owner) && self_.leaving_loop == 0 {
        kill(self_, owner);
        return part;
    }
    // A field leaving in the function result is spent immediately.
    // A second use there must still report spent_value on that use.
    if use != FieldUse.result {
        if self_.flows[owner] || self_.loan_holds[owner] != 0 || !owns(self_, m, m.typeOf(node)) ||
            (!unique(part) && (part < first_record || part >= spent)) ||
            !lastFieldRead(self_, m, target, root) { return none; }
    }
    let given = replace(self_, self_.facts[owner], path, spent);
    set(self_, owner, given);
    if self_.collect_origins { self_.killer[owner] = node; }
    return part;
}

// A read spends a single-use stream immediately, before we know who
// receives it. Only the old name is spent. Moving the closure does not
// transfer ownership of its captures to the new name.
fn moveOut(self_: Analyzer&, m: const Module&, node: u32, origin: u32) -> Fact {
    let fact = self_.facts[origin];
    kill(self_, origin);
    if fact == spent && pushSource(self_, m, m.typeOf(node)) { return none; }
    return fact;
}
// The fact the holder of `value` gets, where `node` computed it: a fresh
// value's own fact, a moved local's fact, or none for an alias, which also
// ends the uniqueness of the version it aliases.
fn taken(self_: Analyzer&, m: const Module&, node: u32, value: Value) -> Fact {
    if value.origin == 0 { return value.fact; }
    if value.fact == once { kill(self_, value.origin); return once; }
    if moves(self_, m, node, value.origin) {
        return moveOut(self_, m, node, value.origin);
    }
    escape(self_, value);
    return none;
}
// `to` is `from` after a branch or in another round of a loop.
fn staysOwn(self_: Analyzer&, to: u32, from: u32) {
    if local(self_, to) && local(self_, from) {
        if self_.own_value[from] { self_.own_value[to] = true; }
        if !self_.dry && self_.was_owner[from] && self_.facts[to] != none && self_.facts[to] != deferred { self_.was_owner[to] = true; }
    }
}
// The names that statement `id` gives to a value of the function's own, or to
// parts of one, stand for such a value too.
fn nameParts(self_: Analyzer&, m: const Module&, id: u32) {
    let n = m.node(id);
    if n.tag == core::Tag.bind || n.tag == core::Tag.pattern_bind {
        // What a block gives is known at its returns.
        var value = n.b;
        while value != 0 && m.node(value).tag != core::Tag.block_ { value = if m.node(value).tag == core::Tag.project { m.node(value).a } else { readBase(m, value) }; }
        if value != 0 { self_.block_names.insert(value, id); }
    }
    match n.tag {
        bind => { if local(self_, n.a) && ownRoot(self_, m, n.b) { self_.own_value[n.a] = true; } },
        pattern_bind => { if ownRoot(self_, m, n.b) { ownNames(self_, m, n.a, 0); } },
        match_ => {
            for input, at in m.matchInputs(id) {
                if !ownRoot(self_, m, input) { continue; }
                for arm in m.matchArms(id) {
                    for row in m.armRows(arm) { for pattern, position in m.rowPatterns(row) { if position == at { ownNames(self_, m, pattern, 0); } } }
                }
            }
        },
        loop_ => {
            let info = m.loopInfo(id);
            if (info.kind == core::LoopKind.array || info.kind == core::LoopKind.update_) && ownRoot(self_, m, info.first) { ownNames(self_, m, info.pattern, 0); }
        },
        _ => {},
    }
}
// Whether `node` has a value of the function's own in it, or a part of one. A
// call can give back what it gets, and a copy is always the function's own.
recursive fn ownRoot(self_: Analyzer&, m: const Module&, node: u32, depth: i64 = 0) -> bool {
    var at = node;
    while at != 0 {
        let n = m.node(at);
        if n.tag == core::Tag.reference { return local(self_, m.localBinding(at)) && self_.own_value[m.localBinding(at)]; }
        if depth > 16 || !openType(self_, m, n.ty) { return false; }
        if ownParts(self_, m, at, depth) { return true; }
        at = if n.tag == core::Tag.project { n.a } else { readBase(m, at) };
    }
    return false;
}
recursive fn ownParts(self_: Analyzer&, m: const Module&, id: u32, depth: i64) -> bool {
    let n = m.node(id);
    match n.tag {
        storage => {
            let op, error = ops::opFromCode(n.c);
            return error == err::Error.none && op == ops::Op.copy;
        },
        array, product, record => { for child in m.children(id) { if ownRoot(self_, m, child, depth + 1) { return true; } } },
        construct => { return ownRoot(self_, m, n.b, depth + 1); },
        block_ => { if self_.own_blocks.get(id) { return true; } },
        if_value => { return ownRoot(self_, m, n.b, depth + 1) || ownRoot(self_, m, n.c, depth + 1); },
        match_ => { for arm in m.matchArms(id) { if ownRoot(self_, m, arm.body, depth + 1) { return true; } } },
        update => { return ownRoot(self_, m, m.updateInfo(id).root, depth + 1) || ownRoot(self_, m, m.updateInfo(id).value, depth + 1); },
        call => {
            if self_.own_calls.get(id) { return true; }
            for child in m.call(id).arguments { if ownRoot(self_, m, child, depth + 1) { return true; } }
        },
        apply => {
            if self_.own_calls.get(id) { return true; }
            var at = id;
            while m.node(at).tag == core::Tag.apply {
                if ownRoot(self_, m, m.node(at).b, depth + 1) { return true; }
                at = m.node(at).a;
            }
            // A handler gives each answer once.
            if m.node(at).tag == core::Tag.operation_value { return true; }
            return m.node(at).tag == core::Tag.project && ownRoot(self_, m, m.node(at).a, depth + 1);
        },
        _ => {},
    }
    return false;
}
recursive fn ownNames(self_: Analyzer&, m: const Module&, pattern: u32, depth: i64) {
    if pattern == 0 || pattern >= m.patterns.len || depth > 64 { return; }
    let shape = m.pattern(pattern);
    match shape.tag {
        bind => { if local(self_, shape.a) { self_.own_value[shape.a] = true; } },
        product, collection => { for child in m.patternChildren(pattern) { ownNames(self_, m, child, depth + 1); } },
        constructor, record_payload => { ownNames(self_, m, shape.b, depth + 1); },
        _ => {},
    }
}
// `(x, x)` with an `x` that the function owns and whose type only the caller
// knows: borrowed_receivers.goose follows both reads into the result.
fn noteRead(self_: Analyzer&, m: const Module&, id: u32, binding: u32, earlier: u32) {
    if earlier > core::is_borrowed { self_.plain_reads.push(id); }
    if !self_.own_value[binding] || !openType(self_, m, m.typeOf(id)) { return; }
    if !movableHere(self_, binding) { self_.repeated_reads.push(id); }
    else if !self_.last_read[id] { self_.kept_reads.push(id); }
}
// `twice x` with `func twice x => (x, x)`: the result can hold `x` twice.
fn noteLent(self_: Analyzer&, m: const Module&, id: u32, binding: u32, count: i64) {
    if m.bindings[binding].kind == iface::Kind.parameter { return; }
    var at = id;
    var index = count;
    if m.node(id).tag == core::Tag.call {
        for child, place in m.call(id).arguments { noteLentArgument(self_, m, child, binding, place, m.call(id).arguments.len); }
        return;
    }
    while m.node(at).tag == core::Tag.apply {
        index -= 1;
        noteLentArgument(self_, m, m.node(at).b, binding, index, count);
        at = m.node(at).a;
    }
    if m.node(at).tag == core::Tag.project { noteLentArgument(self_, m, m.node(at).a, binding, 0, count); }
}
fn noteLentArgument(self_: Analyzer&, m: const Module&, child: u32, binding: u32, index: i64, count: i64) {
    var root = child;
    while root != 0 && m.node(root).tag != core::Tag.reference { root = if m.node(root).tag == core::Tag.project { m.node(root).a } else { readBase(m, root) }; }
    if root == 0 || !openType(self_, m, m.typeOf(child)) || !ownRoot(self_, m, root) || !holdsTwice(m, binding, index, count) { return; }
    self_.lent_reads.push(LentRead { node: root, binding: binding, position: index, count: count });
}
// A later component may own other storage. Check literals one field at
// a time so an unrelated owner never hides a second move of this one.
recursive fn resultObservation(self_: Analyzer&, m: const Module&, id: u32, owner: u32, last: u32&, depth: i64) -> bool {
    if depth >= 32 { return false; }
    let n = m.node(id);
    if lends(self_, m, n.ty) || openType(self_, m, n.ty) { return false; }
    if !holds(self_, m, n.ty) { return observing(self_, m, id, owner, last, depth); }
    match n.tag {
        reference => { return m.localBinding(id) != owner; },
        array, product, record => {
            for child in m.children(id) {
                if !resultObservation(self_, m, child, owner, last, depth + 1) { return false; }
            }
            return true;
        },
        construct => { return n.b == 0 || resultObservation(self_, m, n.b, owner, last, depth + 1); },
        // Only the input of an explicit deep copy borrows its owner.
        project => {
            let fact, copied = memberCopy(self_, m, id);
            return copied && fact == deep && observing(self_, m, n.a, owner, last, depth + 1);
        },
        storage => {
            let op, error = ops::opFromCode(n.c);
            return error == err::Error.none && op == ops::Op.copy && copyResultFact(self_, m, n.ty, 0) == deep &&
                observing(self_, m, m.children(id)[0], owner, last, depth + 1);
        },
        _ => { return false; },
    }
}

// The fact a part of the function's result gets. A field of a local that
// leaves with the function moves out of it: `return { rows: world.rows }`.
// The field is spent from there on, so it cannot leave twice.
fn takenPart(self_: Analyzer&, m: const Module&, node: u32, value: Value, later: const u32[:]) -> Fact {
    if !self_.dry && value.origin != 0 && m.localBinding(node) == value.origin &&
        !self_.last_read[node] && !isWithCell(self_, value.origin) && owns(self_, m, m.typeOf(node)) {
        var last: u32 = 0;
        for child in later {
            if !resultObservation(self_, m, child, value.origin, last, 0) { break; }
            if last != 0 { return taken(self_, m, last, value); }
        }
    }
    let part = takeField(self_, m, node, value.origin, FieldUse.result);
    if part != none { return part; }
    return taken(self_, m, node, value);
}
// The value of an arm that names a local at its last read is that local's
// own value, moved out: `_ => world` beside arms that return a new world.
fn armValue(self_: Analyzer&, m: const Module&, node: u32, value: Value) -> Value {
    if value.fact == once { escape(self_, value); return Value { fact: once, exits: value.exits, .. }; }
    if node == 0 || value.origin == 0 || !moves(self_, m, node, value.origin) { return value; }
    let wsite: u32 = if local(self_, value.origin) { self_.weakened_at[value.origin] } else { 0 };
    let fact = moveOut(self_, m, node, value.origin);
    return Value { fact: fact, exits: value.exits, weakened_site: wsite, .. };
}
fn subjectOfNode(self_: const Analyzer&, m: const Module&, node: u32) -> u32 {
    if node == 0 || node >= m.nodes.len { return 0; }
    if m.node(node).tag == core::Tag.reference {
        let target = m.reference(node);
        if (target.unit == 0 || target.unit == m.unit) && local(self_, target.binding) { return target.binding; }
    }
    return 0;
}
fn reject(self_: Analyzer&, m: const Module&, node: u32, code: core::Code) {
    if self_.probing == 0 { self_.rejections.push(Rejection { node: node, body: self_.body, span: m.span(node), code: code }); }
}
fn rejectSubject(self_: Analyzer&, m: const Module&, node: u32, code: core::Code, binding: u32, weakened_site: u32 = 0, conflict: u32 = 0) {
    if self_.probing != 0 { return; }
    var rec = Rejection { node: node, body: self_.body, span: m.span(node), code: code };
    let named = if local(self_, binding) { binding } else { subjectOfNode(self_, m, node) };
    if conflict == 0 && local(self_, named) && self_.outside[named] && (code == core::Code.aliased_update || code == core::Code.own_argument) { rec.code = core::Code.outer_update; }
    if self_.collect_origins {
        var subject = binding;
        if !local(self_, subject) { subject = subjectOfNode(self_, m, node); }
        if local(self_, subject) {
            rec.subject_span = m.binding(subject).span;
            var live_holder = conflict;
            var at = self_.loans.len;
            while at > 0 && live_holder == 0 {
                at -= 1;
                let loan = self_.loans[at];
                if loan.live && loan.source == subject {
                    live_holder = loan.holder;
                    break;
                }
            }
            if live_holder != 0 {
                rec.has_origin = true;
                rec.origin_kind = 2;
                if local(self_, live_holder) { rec.holder_span = m.binding(live_holder).span; }
                if self_.borrow_site[subject] != 0 && self_.borrow_holder[subject] == live_holder {
                    rec.origin_span = m.span(self_.borrow_site[subject]);
                } else {
                    rec.origin_span = rec.holder_span;
                }
            } else if (self_.facts[subject] == shell || weakened_site != 0) && (self_.weakened_at[subject] != 0 || weakened_site != 0) {
                rec.has_origin = true;
                rec.origin_kind = 5;
                let wsite = if self_.weakened_at[subject] != 0 { self_.weakened_at[subject] } else { weakened_site };
                rec.origin_span = m.span(wsite);
            } else if self_.killer[subject] != 0 {
                rec.has_origin = true;
                rec.origin_span = m.span(self_.killer[subject]);
                if code == core::Code.spent_value { rec.origin_kind = 1; } else { rec.origin_kind = 3; }
            } else if self_.borrow_site[subject] != 0 {
                rec.has_origin = true;
                rec.origin_kind = 2;
                rec.origin_span = m.span(self_.borrow_site[subject]);
                if local(self_, self_.borrow_holder[subject]) { rec.holder_span = m.binding(self_.borrow_holder[subject]).span; }
            } else if m.binding(subject).kind == iface::Kind.parameter {
                rec.has_origin = true;
                rec.origin_kind = 4;
                rec.origin_span = m.binding(subject).span;
            }
        } else if weakened_site != 0 {
            rec.has_origin = true;
            rec.origin_kind = 5;
            rec.origin_span = m.span(weakened_site);
        }
    }
    self_.rejections.push(rec);
}
fn escape(self_: Analyzer&, value: Value) { if value.origin != 0 { kill(self_, value.origin); } }
// A handler may hold `binding`, or what it borrowed, from here on. A closure
// that gave it away stays a reason after the closure is gone.
fn keepForGood(self_: Analyzer&, binding: u32) {
    if !local(self_, binding) { return; }
    setKept(self_, binding, true);
    keepLoans(self_, binding, true);
}
fn setLoanEnded(self_: Analyzer&, binding: u32, value: bool) {
    if !local(self_, binding) || self_.loan_ended[binding] == value { return; }
    self_.loan_trail_binding.push(binding);
    self_.loan_trail_old.push(self_.loan_ended[binding]);
    self_.loan_ended[binding] = value;
}
// `kept` shares the trail of ended loans: a branch that is not taken keeps
// nothing, and one that falls through does.
let kept_entry: u32 = 0x80000000;
fn setKept(self_: Analyzer&, binding: u32, value: bool) {
    if !local(self_, binding) || self_.kept[binding] == value { return; }
    self_.loan_trail_binding.push(binding | kept_entry);
    self_.loan_trail_old.push(self_.kept[binding]);
    self_.kept[binding] = value;
}
fn undoLoanEnded(self_: Analyzer&, mark: i64) {
    // A closure that returns early has still given away what it captured.
    var captured: u32[>..<] = [];
    while self_.loan_trail_binding.len > mark {
        let at = self_.loan_trail_binding.len - 1;
        let binding = self_.loan_trail_binding[at];
        let old = self_.loan_trail_old[at];
        self_.loan_trail_binding.resize(at);
        self_.loan_trail_old.resize(at);
        if binding & kept_entry == 0 { self_.loan_ended[binding] = old; continue; }
        let name = binding & ~kept_entry;
        if self_.kept[name] && self_.function_roots.len > 1 && self_.home[name] != self_.function_roots[self_.function_roots.len - 1] { captured.push(name); }
        self_.kept[name] = old;
    }
    for name in captured {
        setKept(self_, name, true);
        share(self_, name);
    }
}
fn undo(self_: Analyzer&, mark: i64) {
    while self_.trail.len > mark {
        let change = self_.trail[self_.trail.len - 1];
        self_.trail.resize(self_.trail.len - 1);
        self_.facts[change.binding] = change.old;
    }
}
fn unique(fact: Fact) -> bool { return fact == shell || fact == deep; }
fn withCellSlot(self_: const Analyzer&, binding: u32) -> i64 {
    for wi in 0..self_.with_cells.len { if self_.with_cells[wi] == binding { return wi; } }
    for ai in 0..self_.with_cell_aliases.len { if self_.with_cell_aliases[ai] == binding { return self_.with_cell_alias_slots[ai]; } }
    return -1;
}
fn isWithCell(self_: const Analyzer&, binding: u32) -> bool {
    return withCellSlot(self_, binding) >= 0;
}
fn unwrapUsage(m: const Module&, ty: u32) -> u32 {
    var cur = ty;
    var steps: i64 = 0;
    while steps < 16 && cur != 0 && cur < m.types.nodes.len && m.types.node(cur).tag == types::Tag.usage {
        cur = m.types.node(cur).a;
        steps += 1;
    }
    return cur;
}
// Whether `ty` is an immutable shared handle (`*T`) or borrowed view/ref/link
// handle (`&[T]`, `&T`, `Link`), which is never uniquely writable.
fn isNonUniqueStorage(m: const Module&, ty: u32) -> bool {
    let base = unwrapUsage(m, ty);
    if base == 0 || base >= m.types.nodes.len { return false; }
    let info = storage::info(m.types, base);
    if !info.present { return false; }
    return info.value.kind == storage::shared ||
           storage::isView(info.value.kind) ||
           info.value.kind == storage::ref ||
           info.value.kind == storage::link;
}
// Whether `fact` is unique or a record fact containing any unique field.
recursive fn hasUnique(self_: const Analyzer&, fact: Fact) -> bool {
    if unique(fact) { return true; }
    if fact < first_record || fact >= spent { return false; }
    let rec = record(self_, fact);
    if hasUnique(self_, rec.default_) { return true; }
    for at in 0..rec.len {
        if hasUnique(self_, self_.entries[rec.start + at].fact) { return true; }
    }
    return false;
}
// Whether a `with`-shadowed outer cell that entered a handler with `saved`
// still satisfies all ownership obligations upon handler exit (`current`).
recursive fn factPreserved(self_: Analyzer&, m: const Module&, saved: Fact, current: Fact, ty: u32, depth: i64) -> bool {
    if depth > 16 { return false; }
    if partSpent(self_, current) { return false; }
    if !holds(self_, m, ty) { return true; }
    if saved == deep { return ownedAs(self_, m, current, ty, 0); }
    if saved == shell { return unique(current); }
    if saved < first_record || saved >= spent { return true; }
    if !hasUnique(self_, saved) { return true; }
    if ownedAs(self_, m, saved, ty, 0) { return ownedAs(self_, m, current, ty, 0); }
    if current == deep { return true; }
    if current < first_record || current >= spent { return false; }
    let base_ty = unwrapUsage(m, ty);
    if base_ty < m.types.nodes.len {
        let shape = m.types.node(base_ty);
        if shape.tag == types::Tag.record {
            for index in 0..shape.b {
                let declared = m.types.recordField(shape, index);
                if !factPreserved(self_, m, field(self_, saved, declared.name), field(self_, current, declared.name), declared.ty, depth + 1) { return false; }
            }
            return true;
        }
        if shape.tag == types::Tag.nominal && !storage::identity(shape.a, shape.b).present && shape.a != 0xffffffff {
            let index, found = nominalIndex(self_, m, shape.a, shape.b);
            if found {
                let nominal = m.nominal(index);
                let constructors = m.nominalConstructors(index);
                if !nominal.is_opaque && nominal.variables.len == 0 && constructors.len != 0 {
                    for constructor in constructors {
                        let payload = m.constructor(constructor).payload;
                        if payload == 0 || payload >= m.types.nodes.len { continue; }
                        let fields = m.types.node(payload);
                        if fields.tag != types::Tag.record { continue; }
                        for fi in 0..fields.b {
                            let declared = m.types.recordField(fields, fi);
                            if !factPreserved(self_, m, field(self_, saved, declared.name), field(self_, current, declared.name), declared.ty, depth + 1) { return false; }
                        }
                    }
                    return true;
                }
            }
        }
    }
    let rec = record(self_, saved);
    if hasUnique(self_, rec.default_) && !hasUnique(self_, record(self_, current).default_) { return false; }
    for at in 0..rec.len {
        let entry = self_.entries[rec.start + at];
        let cf = field(self_, current, entry.field);
        if entry.fact == deep && cf != deep { return false; }
        if entry.fact == shell && !unique(cf) { return false; }
        if entry.fact >= first_record && entry.fact < spent && hasUnique(self_, entry.fact) && !hasUnique(self_, cf) { return false; }
    }
    return true;
}
// Whether some part of a value with `fact` was given away: the whole of
// it, or a field that an `own` parameter took and nothing was put back in.
recursive fn partSpent(self_: const Analyzer&, fact: Fact) -> bool {
    if fact == spent { return true; }
    if fact < first_record || fact == top { return false; }
    let value = self_.records[fact - first_record];
    if value.default_ == spent { return true; }
    for at in 0..value.len { if partSpent(self_, self_.entries[value.start + at].fact) { return true; } }
    return false;
}
// Whether a field of a value with `fact` is lent or shared: a name still
// borrows it, or something else holds it.
recursive fn partShared(self_: const Analyzer&, fact: Fact) -> bool {
    if fact < first_record || fact >= spent { return false; }
    let value = self_.records[fact - first_record];
    for at in 0..value.len {
        let part = self_.entries[value.start + at].fact;
        if part == none || part == outer || part == outer_shell || part == deferred || loopLoan(part) || partShared(self_, part) { return true; }
    }
    return false;
}
// The fact of the part of a value with `fact` that `fields` select.
fn partFact(self_: const Analyzer&, fact: Fact, fields: const u32[:]) -> Fact {
    var part = fact;
    for symbol in fields { part = field(self_, part, symbol); }
    return part;
}
fn record(self_: const Analyzer&, fact: Fact) -> Record { return self_.records[fact - first_record]; }
fn field(self_: const Analyzer&, fact: Fact, symbol: u32) -> Fact {
    if fact == spent { return spent; }
    if fact < first_record { if fact == deep || fact == outer { return fact; } return none; }
    let value = record(self_, fact);
    for at in 0..value.len { let entry = self_.entries[value.start + at]; if entry.field == symbol { return entry.fact; } }
    return value.default_;
}
// A record fact from the sorted entries at `scratch[from..]`; plain facts
// when no field differs. The caller pops the entries.
fn makeRecord(self_: Analyzer&, default_: Fact, from: i64) -> Fact {
    var differs = false;
    for at in from..self_.scratch.len { differs = differs || self_.scratch[at].fact != default_; }
    if !differs { return default_; }
    let start = self_.entries.len as! u32;
    let count = (self_.scratch.len - from) as! u32;
    for at in from..self_.scratch.len { let entry = self_.scratch[at]; self_.entries.push(entry); }
    self_.records.push(Record { default_: default_, start: start, len: count });
    return first_record + (self_.records.len - 1) as! u32;
}
// The fact of something with `fact` once something else holds it as well: a
// part that was given away stays given away.
recursive fn sharedPart(self_: Analyzer&, fact: Fact) -> Fact {
    if fact == spent { return spent; }
    if !partSpent(self_, fact) { return none; }
    let value = self_.records[fact - first_record];
    let mark = self_.scratch.len;
    for at in 0..value.len {
        let entry = self_.entries[value.start + at];
        let part = sharedPart(self_, entry.fact);
        self_.scratch.push(Entry { field: entry.field, fact: part });
    }
    let shared = makeRecord(self_, if value.default_ == spent { spent } else { none }, mark);
    self_.scratch.resize(mark);
    return shared;
}
// Adds `entry` to the entries at `scratch[mark..]`, which stay sorted by
// field. No two of them share a field.
fn pushSorted(self_: Analyzer&, mark: i64, entry: Entry) {
    self_.scratch.push(entry);
    var at = self_.scratch.len - 1;
    while at > mark && self_.scratch[at].field < self_.scratch[at - 1].field {
        let moved = self_.scratch[at - 1];
        self_.scratch[at - 1] = self_.scratch[at];
        self_.scratch[at] = moved;
        at -= 1;
    }
}
fn withField(self_: Analyzer&, fact: Fact, symbol: u32, replacement: Fact) -> Fact {
    if fact == spent { return spent; }
    let mark = self_.scratch.len;
    var default_: Fact = none;
    if fact == deep || fact == outer { default_ = fact; }
    if fact >= first_record {
        let value = record(self_, fact);
        default_ = value.default_;
        for at in 0..value.len { let entry = self_.entries[value.start + at]; self_.scratch.push(entry); }
    }
    var found = false;
    for at in mark..self_.scratch.len {
        if self_.scratch[at].field == symbol { self_.scratch[at].fact = replacement; found = true; break; }
    }
    if !found { pushSorted(self_, mark, Entry { field: symbol, fact: replacement }); }
    let result = makeRecord(self_, default_, mark);
    self_.scratch.resize(mark);
    return result;
}
// `outer` parts shared for good, for a name that takes the value over.
fn settle(self_: Analyzer&, fact: Fact) -> Fact { return if self_.has_outer { exchange(self_, fact, none, none) } else { fact }; }
// What a name outside still shows after an update in a block.
fn showOutside(self_: Analyzer&, fact: Fact) -> Fact {
    self_.has_outer = true;
    return exchange(self_, fact, outer, outer_shell);
}
// `continue` and `break` in a block pass the changed value to the loop, where
// it takes the place of the name outside the block.
fn carriedOn(self_: Analyzer&, fact: Fact) -> Fact { return if self_.has_outer { exchange(self_, fact, deep, shell) } else { fact }; }
// Gives each part of `fact` that is unique, as `outer` or not, the fact `whole`,
// or `shared` where something may share the elements. With `none` for both,
// only the `outer` parts change.
recursive fn exchange(self_: Analyzer&, fact: Fact, whole: Fact, shared: Fact) -> Fact {
    if fact == outer || (fact == deep && whole != none) { return whole; }
    if fact == outer_shell || (fact == shell && whole != none) { return shared; }
    if fact < first_record || fact >= spent { return fact; }
    let value = record(self_, fact);
    let default_ = exchange(self_, value.default_, whole, shared);
    let mark = self_.scratch.len;
    for at in 0..value.len {
        let entry = self_.entries[value.start + at];
        let part = exchange(self_, entry.fact, whole, shared);
        self_.scratch.push(Entry { field: entry.field, fact: part });
    }
    let result = makeRecord(self_, default_, mark);
    self_.scratch.resize(mark);
    return result;
}
recursive fn meet(self_: Analyzer&, left: Fact, right: Fact) -> Fact {
    if left == top { return right; }
    if right == top { return left; }
    if left == right { return left; }
    if left == spent || right == spent { return spent; }
    if left == once || right == once { return once; }
    if left == none || right == none || left == deferred || right == deferred { return none; }
    if left == outer || left == outer_shell || right == outer || right == outer_shell {
        return showOutside(self_, meet(self_, carriedOn(self_, left), carriedOn(self_, right)));
    }
    // A replacement or escape on even one path loses the loan identity.
    if loopLoan(left) || loopLoan(right) { return none; }
    if left < first_record && right < first_record { return min(left, right); }
    // A record meets `deep` as itself; a record never has a `shell`.
    if left == deep { return right; }
    if right == deep { return left; }
    if left == shell || right == shell { return none; }
    let l = record(self_, left);
    let r = record(self_, right);
    // Nested meets append entries and records, never change them: both
    // records are read in place while the merged entries collect on scratch.
    let mark = self_.scratch.len;
    var i: u32 = 0;
    var j: u32 = 0;
    while i < l.len || j < r.len {
        if j == r.len || (i < l.len && self_.entries[l.start + i].field < self_.entries[r.start + j].field) {
            let entry = self_.entries[l.start + i];
            let fact = meet(self_, entry.fact, r.default_);
            self_.scratch.push(Entry { field: entry.field, fact: fact });
            i += 1;
        } else if i == l.len || self_.entries[r.start + j].field < self_.entries[l.start + i].field {
            let entry = self_.entries[r.start + j];
            let fact = meet(self_, l.default_, entry.fact);
            self_.scratch.push(Entry { field: entry.field, fact: fact });
            j += 1;
        } else {
            let a = self_.entries[l.start + i];
            let b = self_.entries[r.start + j];
            let fact = meet(self_, a.fact, b.fact);
            self_.scratch.push(Entry { field: a.field, fact: fact });
            i += 1;
            j += 1;
        }
    }
    let default_ = meet(self_, l.default_, r.default_);
    let result = makeRecord(self_, default_, mark);
    self_.scratch.resize(mark);
    return result;
}
recursive fn same(self_: const Analyzer&, left: Fact, right: Fact) -> bool {
    if left == right { return true; }
    if left < first_record || right < first_record || left >= spent || right >= spent { return false; }
    let l = record(self_, left);
    let r = record(self_, right);
    if !same(self_, l.default_, r.default_) || l.len != r.len { return false; }
    for at in 0..l.len {
        let a = self_.entries[l.start + at];
        let b = self_.entries[r.start + at];
        if a.field != b.field || !same(self_, a.fact, b.fact) { return false; }
    }
    return true;
}

// ---- Types -------------------------------------------------------------

// Depth affects the nesting-limit answer. Each root query has fixed arguments;
// entering a nominal definition gives its substitution and recursion stack a
// fresh scope. An instantiation query uses the concrete type as its second key.
struct WalkNode { ty: u32, other: u64, depth: i64 }
fn hash(node: WalkNode) -> u64 {
    return ::hash_combine(::hash_combine(::hash(node.ty), ::hash(node.other)), ::hash(node.depth));
}
// A value that function `binding` gets.
struct LentRead { node: u32, binding: u32, position: i64, count: i64 }
struct WalkMemo {
    direct_visits: i64 = 16,
    scope: u64 = 0,
    next_scope: u64 = 0,
    answers: dictionary<WalkNode, bool> = dictionary<WalkNode, bool> {}
}
fn tracking(memo: WalkMemo&, depth: i64) -> bool {
    if depth > 64 { return false; }
    if memo.direct_visits == 0 { return true; }
    memo.direct_visits -= 1;
    return false;
}
fn enterNominal(memo: WalkMemo&) -> u64 {
    let parent = memo.scope;
    memo.next_scope += 1;
    memo.scope = memo.next_scope;
    return parent;
}

// Whether a value of `ty` can hold storage. Unknown shapes can.
fn holds(self_: Analyzer&, m: const Module&, ty: u32) -> bool {
    if ty != 0 && ty <= types::never { return false; }
    let known, cached = holdsKnown(self_, ty);
    if cached { return known; }
    let result = holdsIn(self_, m, ty, [], [], 0);
    if ty < self_.holds_cache.len {
        var bit: u8 = 1;
        if result { bit = 2; }
        self_.holds_cache[ty] = bit;
    }
    return result;
}
fn holdsKnown(self_: Analyzer&, ty: u32) -> bool, bool {
    if ty >= self_.holds_cache.len { return false, false; }
    let bit = self_.holds_cache[ty];
    if bit == 0 { return false, false; }
    return bit == 2, true;
}
fn holdsIn(self_: Analyzer&, m: const Module&, ty: u32, variables: const u32[:], arguments: const bool[:], depth: i64) -> bool {
    var memo = WalkMemo {};
    return holdsInMemo(self_, m, ty, variables, arguments, depth, memo);
}
recursive fn holdsInMemo(self_: Analyzer&, m: const Module&, ty: u32, variables: const u32[:], arguments: const bool[:], depth: i64, memo: WalkMemo&) -> bool {
    if !tracking(memo, depth) { return holdsInNode(self_, m, ty, variables, arguments, depth, memo); }
    let key = WalkNode { ty, memo.scope, depth };
    let cached .= memo.answers.get(key);
    if cached { let answer: bool = cached; return answer; }
    let answer = holdsInNode(self_, m, ty, variables, arguments, depth, memo);
    memo.answers.insert(key, answer);
    return answer;
}
recursive fn matchParamShape(m: const Module&, own: const u32[:], pat: u32, actual: u32, out: u32[16]&, bound: bool[16]&, depth: i64) -> bool {
    if depth > 16 || pat == 0 || actual == 0 || pat >= m.types.nodes.len || actual >= m.types.nodes.len { return false; }
    for v, idx in own {
        if v == pat {
            out[idx] = actual;
            bound[idx] = true;
            return true;
        }
    }
    let pn = m.types.node(pat);
    let an = m.types.node(actual);
    if pn.tag == types::Tag.usage { return matchParamShape(m, own, pn.a, actual, out, bound, depth + 1); }
    if an.tag == types::Tag.usage { return matchParamShape(m, own, pat, an.a, out, bound, depth + 1); }
    if pn.tag == types::Tag.product && an.tag == types::Tag.product && pn.b == an.b {
        let pl = m.types.list(types::List { start: pn.a, len: pn.b });
        let al = m.types.list(types::List { start: an.a, len: an.b });
        for i in 0..pl.len {
            if !matchParamShape(m, own, pl[i], al[i], out, bound, depth + 1) { return false; }
        }
        return true;
    }
    if pn.tag == types::Tag.array && an.tag == types::Tag.array {
        return matchParamShape(m, own, pn.a, an.a, out, bound, depth + 1);
    }
    if pn.tag == types::Tag.record && an.tag == types::Tag.record && pn.b == an.b {
        for i in 0..pn.b {
            let pf = m.types.recordField(pn, i);
            let af = m.types.recordField(an, i);
            if pf.name != af.name || !matchParamShape(m, own, pf.ty, af.ty, out, bound, depth + 1) { return false; }
        }
        return true;
    }
    if pn.tag == types::Tag.nominal && an.tag == types::Tag.nominal && pn.a == an.a && pn.b == an.b {
        let pl = m.types.nominalArguments(pn);
        let al = m.types.nominalArguments(an);
        if pl.len != al.len { return false; }
        for i in 0..pl.len {
            if !matchParamShape(m, own, pl[i], al[i], out, bound, depth + 1) { return false; }
        }
        return true;
    }
    return pn.tag == an.tag;
}
fn matchNominalArgs(m: const Module&, nominal: const core::Nominal&, given: const u32[:], out: u32[16]&) -> bool {
    let own = m.types.list(nominal.variables);
    if own.len > 16 { return false; }
    if own.len == 0 { return true; }
    let params = m.types.list(nominal.parameters);
    if params.len == given.len && params.len != 0 {
        var bound: bool[16] = [false; 16];
        for i in 0..params.len {
            if !matchParamShape(m, own, params[i], given[i], out, bound, 0) { return false; }
        }
        for i in 0..own.len { if !bound[i] { return false; } }
        return true;
    }
    if own.len == given.len {
        for i in 0..own.len { out[i] = given[i]; }
        return true;
    }
    if given.len == 1 && given[0] < m.types.nodes.len && m.types.node(given[0]).tag == types::Tag.product {
        let pn = m.types.node(given[0]);
        let items = m.types.list(types::List { start: pn.a, len: pn.b });
        if items.len == own.len {
            for i in 0..own.len { out[i] = items[i]; }
            return true;
        }
    }
    return false;
}
recursive fn holdsInNode(self_: Analyzer&, m: const Module&, ty: u32, variables: const u32[:], arguments: const bool[:], depth: i64, memo: WalkMemo&) -> bool {
    if ty == types::unit || ty == types::boolean || ty == types::u32_type || ty == types::f32_type || ty == types::never { return false; }
    if depth > 64 || ty >= m.types.nodes.len { return true; }
    for variable, at in variables { if variable == ty { return arguments[at]; } }
    if variables.len == 0 {
        let known, cached = holdsKnown(self_, ty);
        if cached { return known; }
    }
    let n = m.types.node(ty);
    if n.tag == types::Tag.unit || n.tag == types::Tag.boolean || types::isNumeric(n.tag) || n.tag == types::Tag.never { return false; }
    // An indexed write proves that this parameter denotes storage.
    if n.tag == types::Tag.variable || n.tag == types::Tag.rigid || n.tag == types::Tag.bound {
        if self_.write_item.get(ty) { return true; }
        return false;
    }
    if n.tag == types::Tag.array || n.tag == types::Tag.function { return true; }
    if n.tag == types::Tag.product {
        for item in m.types.list(types::List { start: n.a, len: n.b }) {
            if holdsInMemo(self_, m, item, variables, arguments, depth + 1, memo) { return true; }
        }
        return false;
    }
    if n.tag == types::Tag.record {
        for index in 0..n.b {
            if holdsInMemo(self_, m, m.types.recordField(n, index).ty, variables, arguments, depth + 1, memo) { return true; }
        }
        return false;
    }
    if n.tag != types::Tag.nominal { return true; }
    if storage::isLengthLiteral(n.a, n.b) ||
       storage::isLenOp(n.a, n.b) ||
       storage::isDomainWord(n.a, n.b) ||
       (n.a == 0xffffffff && (n.b == storage::int_domain || n.b == storage::str_domain || n.b == storage::domain_seg)) { return false; }
    let storage_kind = storage::identity(n.a, n.b);
    if storage_kind.present {
        if storage_kind.value == storage::shared || storage_kind.value == storage::bounded_index { return false; }
        return true;
    }
    if n.a == 0xffffffff { return true; }
    let index, found = nominalIndex(self_, m, n.a, n.b);
    if !found { return true; }
    let nominal = m.nominal(index);
    if isPreludeScalar(m, nominal) { return false; }
    if nominal.is_opaque { return true; }
    let own = m.types.list(nominal.variables);
    let given = m.types.nominalArguments(n);
    var matched: u32[16] = [0; 16];
    if !matchNominalArgs(m, nominal, given, matched) { return true; }
    var bits: bool[16] = [false; 16];
    for at in 0..own.len { bits[at] = holdsInMemo(self_, m, matched[at], variables, arguments, depth + 1, memo); }
    // A recursive occurrence at the same arguments adds no storage its
    // first expansion lacks; one at other arguments might.
    for outer in self_.expanding {
        if outer.unit == n.a && outer.decl == n.b {
            if outer.len != own.len { return true; }
            for at in 0..own.len { if outer.arguments[at] != bits[at] { return true; } }
            return false;
        }
    }
    self_.expanding.push(Expansion { unit: n.a, decl: n.b, arguments: bits, len: own.len });
    var result = false;
    let parent_scope = enterNominal(memo);
    for constructor in m.nominalConstructors(index) {
        let payload = m.constructor(constructor).payload;
        if payload != 0 && holdsInMemo(self_, m, payload, own, bits[..own.len], depth + 1, memo) { result = true; break; }
    }
    memo.scope = parent_scope;
    self_.expanding.resize(self_.expanding.len - 1);
    return result;
}
// Whether a value of `ty` can hold an array it owns (`want_owned`), or a
// part that only borrows: a view, a reference, a link, a cursor or a
// function. Unconstrained variables do neither. A shape this cannot read (an opaque
// type, an effect type) counts as borrowing: its results are not checked
// and not promised. So does growable storage, until `=` is gone.
fn owns(self_: Analyzer&, m: const Module&, ty: u32) -> bool {
    if ty != 0 && ty <= types::never { return false; }
    if ty < self_.owns_cache.len {
        let bit = self_.owns_cache[ty];
        if bit != 0 { return bit == 2; }
    }
    let result = partsIn(self_, m, ty, Part.owner, [], [], 0);
    if ty < self_.owns_cache.len {
        var bit: u8 = 1;
        if result { bit = 2; }
        self_.owns_cache[ty] = bit;
    }
    return result;
}
fn lends(self_: Analyzer&, m: const Module&, ty: u32) -> bool {
    if ty != 0 && ty <= types::never { return false; }
    if ty < self_.lends_cache.len {
        let bit = self_.lends_cache[ty];
        if bit != 0 { return bit == 2; }
    }
    let result = partsIn(self_, m, ty, Part.borrower, [], [], 0);
    if ty < self_.lends_cache.len {
        var bit: u8 = 1;
        if result { bit = 2; }
        self_.lends_cache[ty] = bit;
    }
    return result;
}
// Whether a value of type `ty` can hold a function.
fn calls(self_: Analyzer&, m: const Module&, ty: u32) -> bool {
    if ty != 0 && ty <= types::never { return false; }
    if ty < self_.calls_cache.len {
        let bit = self_.calls_cache[ty];
        if bit != 0 { return bit == 2; }
    }
    let result = partsIn(self_, m, ty, Part.callable, [], [], 0);
    if ty < self_.calls_cache.len {
        var bit: u8 = 1;
        if result { bit = 2; }
        self_.calls_cache[ty] = bit;
    }
    return result;
}
fn isPreludeScalar(m: const Module&, nominal: core::Nominal) -> bool {
    if !nominal.is_opaque || nominal.variables.len != 0 { return false; }
    let name = m.name(nominal.diagnostic_name);
    if name != "Char" && name != "Rune" { return false; }
    let origin = m.name(nominal.diagnostic_origin);
    if origin == "prelude" || origin == "std/prelude" { return true; }
    if origin.len == 0 && nominal.identity.unit == m.unit {
        if nominal.constructors.len != 1 || nominal.constructors.start >= m.extra.len { return false; }
        let ctor = m.constructor(m.extra[nominal.constructors.start]);
        if ctor.payload == 0 || ctor.payload >= m.types.nodes.len { return false; }
        let pn = m.types.node(ctor.payload);
        return pn.tag == types::Tag.nominal && pn.a == 0xffffffff && pn.b == storage::int_domain;
    }
    return false;
}
fn isPreludeString(m: const Module&, nominal: core::Nominal) -> bool {
    if !nominal.is_opaque || nominal.variables.len != 0 { return false; }
    if m.name(nominal.diagnostic_name) != "String" { return false; }
    let origin = m.name(nominal.diagnostic_origin);
    return origin == "prelude" || origin == "std/prelude" || (origin.len == 0 && nominal.identity.unit == m.unit);
}
fn isPreludeStringTy(self_: Analyzer&, m: const Module&, raw_ty: u32) -> bool {
    let ty = unwrapUsage(m, raw_ty);
    if ty == 0 || ty >= m.types.nodes.len { return false; }
    let n = m.types.node(ty);
    if n.tag != types::Tag.nominal || n.a == 0xffffffff { return false; }
    let index, found = nominalIndex(self_, m, n.a, n.b);
    if !found { return false; }
    return isPreludeString(m, m.nominal(index));
}
// A query walks only the data fields of nominal types. String owns
// its bytes but exposes them only through immutable views or copies.
enum Part { owner, borrower, callable, writable, parameter }
fn partsIn(self_: Analyzer&, m: const Module&, ty: u32, want: Part, variables: const u32[:], arguments: const bool[:], depth: i64) -> bool {
    var memo = WalkMemo {};
    return partsInMemo(self_, m, ty, want, variables, arguments, depth, memo);
}
recursive fn partsInMemo(self_: Analyzer&, m: const Module&, ty: u32, want: Part, variables: const u32[:], arguments: const bool[:], depth: i64, memo: WalkMemo&) -> bool {
    if !tracking(memo, depth) { return partsInNode(self_, m, ty, want, variables, arguments, depth, memo); }
    let key = WalkNode { ty, memo.scope, depth };
    let cached .= memo.answers.get(key);
    if cached { let answer: bool = cached; return answer; }
    let answer = partsInNode(self_, m, ty, want, variables, arguments, depth, memo);
    memo.answers.insert(key, answer);
    return answer;
}
recursive fn partsInNode(self_: Analyzer&, m: const Module&, ty: u32, want: Part, variables: const u32[:], arguments: const bool[:], depth: i64, memo: WalkMemo&) -> bool {
    if ty == types::unit || ty == types::boolean || ty == types::u32_type || ty == types::f32_type || ty == types::never { return false; }
    let want_owned = want == Part.owner || want == Part.writable;
    let conservative = want == Part.borrower || want == Part.parameter;
    if depth > 64 || ty >= m.types.nodes.len { return conservative; }
    for variable, at in variables { if variable == ty { return arguments[at]; } }
    let n = m.types.node(ty);
    if n.tag == types::Tag.unit || n.tag == types::Tag.boolean || types::isNumeric(n.tag) || n.tag == types::Tag.never { return false; }
    if n.tag == types::Tag.variable || n.tag == types::Tag.rigid || n.tag == types::Tag.bound {
        if want_owned && self_.write_item.get(ty) { return true; }
        return false;
    }
    if n.tag == types::Tag.function { return want == Part.borrower || want == Part.callable; }
    if n.tag == types::Tag.usage { return partsInMemo(self_, m, n.a, want, variables, arguments, depth + 1, memo); }
    if n.tag == types::Tag.array {
        if want_owned { return true; }
        return partsInMemo(self_, m, n.a, want, variables, arguments, depth + 1, memo);
    }
    if n.tag == types::Tag.product {
        for item in m.types.list(types::List { start: n.a, len: n.b }) {
            if partsInMemo(self_, m, item, want, variables, arguments, depth + 1, memo) { return true; }
        }
        return false;
    }
    if n.tag == types::Tag.record {
        for index in 0..n.b {
            if partsInMemo(self_, m, m.types.recordField(n, index).ty, want, variables, arguments, depth + 1, memo) { return true; }
        }
        return false;
    }
    if n.tag != types::Tag.nominal { return conservative; }
    // A GrowArray and a ResizeArray own their storage as an array does. A
    // view, a reference and a link borrow.
    if storage::isLengthLiteral(n.a, n.b) ||
       storage::isLenOp(n.a, n.b) ||
       storage::isDomainWord(n.a, n.b) ||
       (n.a == 0xffffffff && (n.b == storage::int_domain || n.b == storage::str_domain || n.b == storage::domain_seg)) { return false; }
    if storage::identity(n.a, n.b).present {
        let kind = storage::identity(n.a, n.b).value;
        if kind == storage::shared || kind == storage::bounded_index {
            return false;
        }
        if storage::isFixedOrShaped(kind) || kind == storage::min_length_array || kind == storage::packed || kind == storage::seq {
            if want_owned { return true; }
            // Only elements can carry borrows or callbacks. A runtime length
            // witness on a sized array is opaque, but holds no values.
            let inner = element(self_, m, ty);
            if !inner.present { return conservative; }
            return partsInMemo(self_, m, inner.value, want, variables, arguments, depth + 1, memo);
        }
        if want != Part.callable && want != Part.parameter { return want == Part.borrower; }
        for argument in m.types.nominalArguments(n) { if partsInMemo(self_, m, argument, want, variables, arguments, depth + 1, memo) { return true; } }
        return false;
    }
    if n.a == 0xffffffff { return conservative; }
    let index, found = nominalIndex(self_, m, n.a, n.b);
    if !found { return conservative; }
    let nominal = m.nominal(index);
    if isPreludeScalar(m, nominal) { return false; }
    if isPreludeString(m, nominal) { return want == Part.owner; }
    if nominal.is_opaque { return opaqueParts(self_, m, nominal, n, want, variables, arguments, depth, memo); }
    let own = m.types.list(nominal.variables);
    let given = m.types.nominalArguments(n);
    var matched: u32[16] = [0; 16];
    if !matchNominalArgs(m, nominal, given, matched) { return conservative; }
    var bits: bool[16] = [false; 16];
    for at in 0..own.len { bits[at] = partsInMemo(self_, m, matched[at], want, variables, arguments, depth + 1, memo); }
    // A recursive occurrence at the same arguments adds nothing its first
    // expansion lacks; one at other arguments might.
    for outer in self_.expanding {
        if outer.unit == n.a && outer.decl == n.b {
            if outer.len != own.len { return conservative; }
            for at in 0..own.len { if outer.arguments[at] != bits[at] { return conservative; } }
            return false;
        }
    }
    self_.expanding.push(Expansion { unit: n.a, decl: n.b, arguments: bits, len: own.len });
    var result = false;
    let parent_scope = enterNominal(memo);
    for constructor in m.nominalConstructors(index) {
        let payload = m.constructor(constructor).payload;
        if payload != 0 && partsInMemo(self_, m, payload, want, own, bits[..own.len], depth + 1, memo) { result = true; break; }
    }
    memo.scope = parent_scope;
    self_.expanding.resize(self_.expanding.len - 1);
    return result;
}
// An opaque type says what it holds without showing its representation.
recursive fn opaqueParts(self_: Analyzer&, m: const Module&, nominal: core::Nominal, n: types::Node, want: Part, variables: const u32[:], arguments: const bool[:], depth: i64, memo: WalkMemo&) -> bool {
    // Only the declaring module can call a function that the value stores.
    if want == Part.callable { return false; }
    let held = nominal.storage;
    // One that could not be read may own and borrow.
    if held.parts == 0 || held.parts & storage_parts::part_unknown != 0 { return true; }
    var bit = storage_parts::part_owner;
    if want == Part.borrower { bit = storage_parts::part_borrower; }
    if want == Part.writable { bit = storage_parts::part_writable; }
    if want != Part.parameter && held.parts & bit != 0 { return true; }
    var reached = held.carried;
    if want == Part.owner || want == Part.writable { reached = held.given; }
    if reached == 0 { return false; }
    var matched: u32[16] = [0; 16];
    if !matchNominalArgs(m, nominal, m.types.nominalArguments(n), matched) { return true; }
    for at in 0..m.types.list(nominal.variables).len {
        if (reached >> (at as! u32)) & 1 != 0 && partsInMemo(self_, m, matched[at], want, variables, arguments, depth + 1, memo) { return true; }
    }
    return false;
}
fn nominalIndex(self_: Analyzer&, m: const Module&, unit: u32, decl: u32) -> u32, bool {
    if self_.nominal_index.count == 0 {
        for nominal, index in m.nominals {
            self_.nominal_index.insert(((nominal.identity.unit as u64) << 32) | nominal.identity.decl, index as! u32);
        }
    }
    let known .= self_.nominal_index.get(((unit as u64) << 32) | decl);
    if !known { return 0, false; }
    let index: u32 = known;
    return index, true;
}
fn element(self_: const Analyzer&, m: const Module&, ty: u32) -> squid_support::Option<u32> {
    if ty == 0 || ty >= m.types.nodes.len { return squid_support::none<u32>(); }
    return storage::loopElement(m.types, ty);
}
fn elementHolds(self_: Analyzer&, m: const Module&, container: u32) -> bool {
    let inner = element(self_, m, container);
    if !inner.present { return true; }
    return holds(self_, m, inner.value);
}
// The fact of a fresh container of `ty` whose elements are fresh only when
// `elements_deep`.
fn freshContainer(self_: Analyzer&, m: const Module&, ty: u32, elements_deep: bool) -> Fact {
    if elements_deep || !elementHolds(self_, m, ty) { return deep; }
    return shell;
}

// Copying detaches all writable storage, including fields of
// user-defined types. A view or closure keeps its borrow. For a bare
// type parameter, wait for the caller to supply the concrete type.
fn copyKeepsLoan(self_: Analyzer&, m: const Module&, ty: u32) -> bool {
    if ty == 0 || ty >= m.types.nodes.len { return true; }
    if borrowVariable(m, ty) {
        let item .= self_.write_item.get(ty);
        return !item || item == 0 || item > types::never;
    }
    return lends(self_, m, ty);
}

recursive fn copyInput(self_: Analyzer&, m: const Module&, child: u32, ty: u32, lends_to: u32) -> Value {
    let keeps = copyKeepsLoan(self_, m, ty);
    let ends = self_.briefs.len;
    if !keeps { self_.brief_node = child; }
    else if lends_to != 0 { self_.let_node = child; self_.let_holder = lends_to; }
    let input = visit(self_, m, child);
    self_.brief_node = 0;
    if !keeps { endBriefs(self_, ends); }
    else if input.fact != once && !storage::isShared(m.types, m.typeOf(child)) { held(self_, m, child, input, lends_to, false); }
    return input;
}

recursive fn copyResultFact(self_: Analyzer&, m: const Module&, ty: u32, depth: i64) -> Fact {
    if depth > 16 || ty == 0 || ty >= m.types.nodes.len { return none; }
    let n = m.types.node(ty);
    match n.tag {
        unit, boolean, unsigned32, floating32, unsigned8, signed32, unsigned64, signed64, floating64, signed8, unsigned16, signed16, never => { return deep; },
        usage => { return copyResultFact(self_, m, n.a, depth + 1); },
        array => { return freshContainer(self_, m, ty, !copyKeepsLoan(self_, m, ty)); },
        record => {
            let mark = self_.scratch.len;
            for index in 0..n.b {
                let rf = m.types.recordField(n, index);
                let ff = copyResultFact(self_, m, rf.ty, depth + 1);
                if ff != deep { pushSorted(self_, mark, Entry { field: rf.name, fact: ff }); }
            }
            let result = makeRecord(self_, deep, mark);
            self_.scratch.resize(mark);
            return result;
        },
        nominal => {
            if storage::isLengthLiteral(n.a, n.b) || storage::isLenOp(n.a, n.b) { return deep; }
            let sk = storage::identity(n.a, n.b);
            if sk.present {
                if storage::isFixedOrShaped(sk.value) || sk.value == storage::min_length_array || sk.value == storage::packed || sk.value == storage::seq {
                    return freshContainer(self_, m, ty, !copyKeepsLoan(self_, m, ty));
                }
                return none;
            }
            if n.a != 0xffffffff {
                let index, found = nominalIndex(self_, m, n.a, n.b);
                if found {
                    let nom = m.nominal(index);
                    if isPreludeScalar(m, nom) || isPreludeString(m, nom) { return deep; }
                    let ctors = m.nominalConstructors(index);
                    if !nom.is_opaque && nom.variables.len == 0 && ctors.len == 1 {
                        let payload = m.constructor(ctors[0]).payload;
                        if payload != 0 && m.types.node(payload).tag == types::Tag.record {
                            return copyResultFact(self_, m, payload, depth + 1);
                        }
                    }
                }
            }
            if copyKeepsLoan(self_, m, ty) { return none; }
            return deep;
        },
        _ => {
            if copyKeepsLoan(self_, m, ty) { return none; }
            return deep;
        },
    }
}

// ---- Places ------------------------------------------------------------

// The result is a temporary only when the entire receiver chain is
// physical. A named record or a selected method may keep the other fields.
fn projectedCall(m: const Module&, id: u32) -> bool {
    var at = id;
    for _ in 0..8 {
        let n = m.node(at);
        if n.tag != core::Tag.project || m.dispatchSignature(at) != 0 ||
            isNonUniqueStorage(m, m.typeOf(n.a)) { return false; }
        at = n.a;
        let tag = m.node(at).tag;
        if tag == core::Tag.call || tag == core::Tag.apply { return true; }
    }
    return false;
}

fn recordSlot(m: const Module&, ty: u32, name: u32) -> u32 {
    let shape = m.types.node(ty);
    if shape.tag != types::Tag.record { return 0; }
    for i in 0..shape.b {
        let slot = m.types.recordField(shape, i);
        if slot.name == name { return slot.ty; }
    }
    return 0;
}

fn isNominalPhysicalField(self_: const Analyzer&, m: const Module&, raw_ty: u32, field_symbol: u32) -> bool {
    if raw_ty == 0 || raw_ty >= m.types.nodes.len || field_symbol == 0 { return false; }
    let base_ty = unwrapUsage(m, raw_ty);
    if base_ty >= m.types.nodes.len { return false; }
    let shape = m.types.node(base_ty);
    if shape.tag != types::Tag.nominal || storage::identity(shape.a, shape.b).present || shape.a == 0xffffffff { return false; }
    var nom_idx: u32 = 0xffffffff;
    let key = ((shape.a as u64) << 32) | shape.b;
    if self_.nominal_index.count != 0 {
        let known .= self_.nominal_index.get(key);
        if known { nom_idx = known; }
    } else {
        for nom, i in m.nominals {
            if nom.identity.unit == shape.a && nom.identity.decl == shape.b { nom_idx = i as! u32; break; }
        }
    }
    if nom_idx == 0xffffffff { return false; }
    let nominal = m.nominal(nom_idx);
    if nominal.is_opaque { return false; }
    let constructors = m.nominalConstructors(nom_idx);
    if constructors.len == 0 { return false; }
    for constructor in constructors {
        let payload = m.constructor(constructor).payload;
        if payload == 0 || payload >= m.types.nodes.len || recordSlot(m, payload, field_symbol) == 0 { return false; }
    }
    return true;
}

// All projections of a dotted name share its source. In p.b.length the
// signature for length can therefore also appear on b. Only a physical
// field has recorded payload slots. A method has no such variants.
fn physicalProjection(m: const Module&, id: u32) -> bool {
    let n = m.node(id);
    return n.tag == core::Tag.project && (m.dispatchSignature(id) == 0 || m.projectionVariants(n.b).len != 0);
}

fn place(self_: const Analyzer&, m: const Module&, id: u32) -> Place, bool {
    var reverse: u32[8] = [0; 8];
    var count: i64 = 0;
    var cursor = id;
    loop {
        let n = m.node(cursor);
        if n.tag == core::Tag.reference {
            let target = m.reference(cursor);
            if target.unit != 0 && target.unit != m.unit { return Place { .. }, false; }
            var result = Place { binding: target.binding, len: count, .. };
            for at in 0..count { result.fields[at] = reverse[count - 1 - at]; }
            return result, true;
        }
        if n.tag != core::Tag.project || count == 8 { return Place { .. }, false; }
        // A method can borrow any field of its receiver. Its name
        // does not designate a field that can be held separately.
        let field_symbol = m.projection(n.b).field;
        if !physicalProjection(m, cursor) &&
            m.types.node(unwrapUsage(m, m.typeOf(n.a))).tag != types::Tag.record &&
            !selectedByCaller(m, cursor) && !isNominalPhysicalField(self_, m, m.typeOf(n.a), field_symbol) {
            return Place { .. }, false;
        }
        reverse[count] = field_symbol;
        count += 1;
        cursor = n.a;
    }
}
// The place a borrowed value comes out of: `world.rows` for `world.rows`,
// for an element or a field of an element of it, and for a view of it.
fn source(self_: const Analyzer&, m: const Module&, id: u32) -> Place, bool {
    var cursor = id;
    loop {
        let target, found = place(self_, m, cursor);
        if found { return target, true; }
        let n = m.node(cursor);
        if n.tag == core::Tag.project { cursor = n.a; continue; }
        cursor = readBase(m, cursor);
        if cursor == 0 { return Place { .. }, false; }
    }
}
fn readBase(m: const Module&, cursor: u32) -> u32 {
    let n = m.node(cursor);
    if n.tag == core::Tag.array_op {
        let operation = m.arrayOperation(cursor);
        if operation != collections::Op.get && operation != collections::Op.identity { return 0; }
    } else if n.tag == core::Tag.storage {
        let operation, unknown = ops::opFromCode(n.c);
        if unknown != err::Error.none || (!ops::formsView(operation) && operation != ops::Op.read && operation != ops::Op.ref && operation != ops::Op.at && operation != ops::Op.link) { return 0; }
    } else {
        return 0;
    }
    let children = m.children(cursor);
    if children.len == 0 { return 0; }
    return children[0];
}
// `fact` with the storage at `fields` no longer known to own its elements:
// a store or push put a value there that may be shared.
recursive fn weaken(self_: Analyzer&, fact: Fact, fields: const u32[:]) -> Fact {
    if fields.len == 0 {
        if fact == deep { return shell; }
        if fact == outer { return outer_shell; }
        if fact == spent { return spent; }
        if fact >= first_record { return none; }
        return fact;
    }
    let inner = weaken(self_, field(self_, fact, fields[0]), fields[1..]);
    return withField(self_, fact, fields[0], inner);
}
fn sharedIntoPlace(self_: Analyzer&, target: Place) {
    if !local(self_, target.binding) { return; }
    if self_.facts[target.binding] == spent { return; }
    let weakened = weaken(self_, self_.facts[target.binding], target.fields[..target.len]);
    set(self_, target.binding, weakened);
}
// After a value that may be shared is stored into the storage that `id` and
// the field steps of `selectors` before their first index select.

// ---- Visits ------------------------------------------------------------

recursive fn visitEscaping(self_: Analyzer&, m: const Module&, id: u32) -> Value {
    let value = visit(self_, m, id);
    escape(self_, value);
    return value;
}
fn appendChildren(out: u32[>..<]&, m: const Module&, id: u32) {
    let n = m.node(id);
    let tag = n.tag;
    if tag == core::Tag.fork_ { out.push(n.a); return; }
    if tag == core::Tag.with_handle { out.append(m.children(id)); out.push(n.a); return; }
    if tag == core::Tag.comptime_for {
        if m.extra[n.c + 2] == 4 { out.append([m.extra[n.c + 3], m.extra[n.c + 4]]); }
        out.push(n.b);
        return;
    }
    if tag == core::Tag.comptime_if { out.append([n.a, n.b, n.c]); return; }
    if tag == core::Tag.comptime_meta { if n.c == 0 { out.push(n.a); } else if n.c == 8 || n.c == 9 { out.push(n.b); } return; }
    if tag == core::Tag.staging || tag == core::Tag.scalar || tag == core::Tag.associated || tag == core::Tag.logical || tag == core::Tag.type_same || tag == core::Tag.apply || tag == core::Tag.effect_provider || tag == core::Tag.handle { out.append([n.a, n.b]); return; }
    if tag == core::Tag.if_value || tag == core::Tag.if_stmt || tag == core::Tag.state_provider { out.append([n.a, n.b, n.c]); return; }
    if tag == core::Tag.block_ || tag == core::Tag.suite || tag == core::Tag.use_batch || tag == core::Tag.product || tag == core::Tag.record || tag == core::Tag.array || tag == core::Tag.array_op || tag == core::Tag.storage || tag == core::Tag.call || tag == core::Tag.contract_method { out.append(m.children(id)); return; }
    if tag == core::Tag.bind || tag == core::Tag.construct { out.push(n.b); return; }
    if tag == core::Tag.return_ || tag == core::Tag.project || tag == core::Tag.result_associated || tag == core::Tag.trace { out.push(n.a); return; }
    if tag == core::Tag.pattern_bind { out.append([n.b, n.c]); return; }
    if tag == core::Tag.match_ { out.append(m.matchInputs(id)); for arm in m.matchArms(id) { out.append([arm.guard_, arm.body]); } return; }
    if tag == core::Tag.loop_ { let iteration = m.loopInfo(id); out.push(iteration.first); if iteration.kind != core::LoopKind.update_ { out.push(iteration.end); } out.push(iteration.body); return; }
    if tag == core::Tag.break_ { out.append(m.breakValues(id)); return; }
    if tag == core::Tag.update { let update = m.updateInfo(id); out.append([update.root, update.value]); for selector in m.updateSelectors(id) { if selector.kind == core::UpdateKind.index { out.push(selector.index); } } return; }
    if tag == core::Tag.effect_reflection { if n.a == 2 || n.a == 3 || n.a == 4 { out.push(n.b); } if n.c != 0 { out.push(n.c); } return; }
    if tag == core::Tag.spark { let info = m.sparkInfo(id); out.push(info.source); if info.end != 0 { out.push(info.end); } let edims = m.sparkExtraDimCount(id); for dim in 0..edims { out.push(m.sparkExtraDimStart(id, dim)); out.push(m.sparkExtraDimEnd(id, dim)); } if info.init != 0 { out.push(info.init); } if info.combine != 0 { out.push(info.combine); } out.push(info.body); return; }
    if tag == core::Tag.flat_op { if core::flatOpHasOperand(n.c) { out.push(n.a); } return; }
}
recursive fn visitChildren(self_: Analyzer&, m: const Module&, id: u32) -> bool {
    let start = self_.children.len;
    appendChildren(self_.children, m, id);
    var exits = false;
    var at = start;
    while at < self_.children.len {
        let child = self_.children[at];
        let value = visitEscaping(self_, m, child);
        exits = exits || value.exits;
        at += 1;
    }
    self_.children.resize(start);
    return exits;
}

// A push source is a step consumer with an owned seed. Ordinary callbacks
// and cursor factories are reusable, even when they take an owned argument.
fn pushSource(self_: Analyzer&, m: const Module&, ty: u32) -> bool {
    if ty == 0 || ty >= m.types.nodes.len { return false; }
    let source = m.types.node(ty);
    if source.tag != types::Tag.function || m.types.node(source.a).tag != types::Tag.function { return false; }
    let seed = m.types.node(source.b);
    if seed.tag != types::Tag.function || m.types.node(seed.a).tag != types::Tag.usage { return false; }
    let result = m.types.node(seed.b);
    if result.tag != types::Tag.nominal { return false; }
    // typeTaking packs arity in the high word and owned positions in the low word.
    let binary = (2 as u64) << 32;
    if typeTaking(m, ty) != (binary | 2) || typeTaking(m, source.a) != (binary | 1) { return false; }
    let step = m.types.node(m.types.node(source.a).b);
    let next = m.types.node(step.b);
    if next.tag != types::Tag.nominal || next.a != result.a || next.b != result.b { return false; }
    let index, found = nominalIndex(self_, m, result.a, result.b);
    if !found { return false; }
    let nominal = m.nominals[index];
    let origin = m.name(nominal.diagnostic_origin);
    return m.name(nominal.diagnostic_name) == "Step" && (origin == "prelude" || origin == "std/prelude" || (origin.len == 0 && nominal.identity.unit == m.unit));
}
// A stream's step may keep a borrowed item inside the state it gives
// back. A driver that fixes the state to writable storage could edit
// that item through the result, even if a generic consumer installed
// the step. Keep that state abstract in the driver.
fn exposesStreamState(self_: Analyzer&, m: const Module&, ty: u32) -> bool {
    if !pushSource(self_, m, ty) { return false; }
    let step = m.types.node(m.types.node(ty).a);
    let state = unwrapUsage(m, step.a);
    let item = m.types.node(step.b).a;
    return owns(self_, m, state) && partsIn(self_, m, state, Part.writable, [], [], 0) &&
        partsIn(self_, m, item, Part.writable, [], [], 0);
}
recursive fn visitHandle(self_: Analyzer&, m: const Module&, id: u32) -> Value {
    let n = m.node(id);
    let mark = self_.with_cells.len;
    var outers: u32[16] = [0; 16];
    var afters: u32[16] = [0; 16];
    var saved_facts: Fact[16] = [0; 16];
    var saved_homes: u32[16] = [0; 16];
    var rejected_unforked: bool[16] = [false; 16];
    var cell_count: i64 = 0;
    let kids = m.extra[n.b..n.b + n.c];
    for child in kids {
        let cn = m.node(child);
        if cn.tag == core::Tag.bind && cn.c == 1 && m.node(cn.b).tag == core::Tag.reference {
            let target = m.reference(cn.b);
            if (target.unit == 0 || target.unit == m.unit) && local(self_, target.binding) {
                let ob = target.binding;
                if self_.facts[ob] == spent || partSpent(self_, self_.facts[ob]) { rejectSubject(self_, m, child, core::Code.spent_value, ob); }
                let unforked_outer = self_.in_fork != 0 && self_.function_roots.len != 0 && self_.home[ob] != self_.function_roots[self_.function_roots.len - 1];
                let bad_fork_shadow = unforked_outer && (holds(self_, m, m.binding(ob).ty) || openType(self_, m, m.binding(ob).ty));
                if bad_fork_shadow && !self_.dry {
                    rejectSubject(self_, m, child, core::Code.aliased_update, ob);
                }
                if cell_count < 16 {
                    outers[cell_count] = ob;
                    afters[cell_count] = cn.a;
                    saved_facts[cell_count] = self_.facts[ob];
                    saved_homes[cell_count] = self_.home[ob];
                    rejected_unforked[cell_count] = bad_fork_shadow;
                    cell_count += 1;
                }
                if !bad_fork_shadow {
                    self_.with_cells.push(ob);
                    self_.with_cell_facts.push(self_.facts[ob]);
                    self_.with_cell_latest.push(ob);
                    self_.with_cell_kept.push(false);
                }
            }
        }
    }
    // An operation can give an effect a view of a cell, and a later one runs
    // after that. Then no operation has the cell for its own.
    let reported = self_.rejections.len;
    for round in 0..2 {
        if round == 1 {
            var kept = false;
            for wi in mark..self_.with_cells.len {
                if !self_.with_cell_kept[wi] { continue; }
                kept = true;
                for ci in 0..cell_count { if outers[ci] == self_.with_cells[wi] { saved_facts[ci] = none; } }
                self_.with_cell_facts[wi] = none;
                set(self_, self_.with_cells[wi], none);
            }
            if !kept { break; }
            self_.rejections.resize(reported);
        }
        for child in kids {
            let cn = m.node(child);
            if cn.tag == core::Tag.effect_provider {
                if m.node(cn.a).tag == core::Tag.operation_value { self_.heads[cn.a] = true; }
                // What an operation gets is for the handler to keep.
                var function = cn.b;
                while m.node(function).tag == core::Tag.closure {
                    let given = m.closure(function).parameter.binding;
                    if local(self_, given) { self_.own_value[given] = true; }
                    function = m.closure(function).body;
                }
                let alias_mark = self_.with_cell_aliases.len;
                for wi in mark..self_.with_cells.len { self_.with_cell_latest[wi] = self_.with_cells[wi]; }
                let outer_with_handler = self_.with_handler_node;
                self_.with_handler_node = cn.b;
                let _ = visit(self_, m, child);
                self_.with_handler_node = outer_with_handler;
                self_.with_cell_aliases.resize(alias_mark);
                self_.with_cell_alias_slots.resize(alias_mark);
                for wi in mark..self_.with_cells.len { self_.with_cell_latest[wi] = self_.with_cells[wi]; }
                for ci in 0..cell_count {
                    let ob = outers[ci];
                    if !self_.dry && !rejected_unforked[ci] && !factPreserved(self_, m, saved_facts[ci], self_.facts[ob], m.binding(ob).ty, 0) {
                        rejectSubject(self_, m, child, core::Code.spent_value, ob);
                    }
                    set(self_, ob, saved_facts[ci]);
                    self_.home[ob] = saved_homes[ci];
                }
            }
        }
    }
    self_.with_cells.resize(mark);
    self_.with_cell_facts.resize(mark);
    self_.with_cell_latest.resize(mark);
    self_.with_cell_kept.resize(mark);
    let body_val = visit(self_, m, n.a);
    for ci in 0..cell_count {
        if rejected_unforked[ci] {
            define(self_, afters[ci], none);
            self_.home[afters[ci]] = saved_homes[ci];
            if self_.in_fork != 0 { setForkTaint(self_, afters[ci], self_.in_fork); }
        } else {
            define(self_, afters[ci], saved_facts[ci]);
            if self_.in_fork != 0 { setForkTaint(self_, afters[ci], getForkTaint(self_, outers[ci])); }
        }
    }
    return body_val;
}

// A symbolic exit names a caller, not a local block. The ordinary result
// signature cannot expose a loan returned on this path. Nonlocal function
// exits are scalar-only. A do adapter can also send independent storage.
recursive fn nonlocalReturn(self_: Analyzer&, m: const Module&, n: core::Node) -> Value {
    let payload = m.activePayload(n.a);
    if payload == 0 { return Value { exits: true, .. }; }
    let value = visit(self_, m, payload);
    let fact = taken(self_, m, payload, value);
    let target = m.fieldSpelling(n.b);
    if !self_.dry && !value.exits && target.present && target.value == "do" {
        let ty = m.typeOf(payload);
        var independent = ownedAs(self_, m, fact, ty, 0) && !lends(self_, m, ty);
        if openType(self_, m, ty) {
            // Inside a generic body an aggregate of unknown elements may
            // look plain. Require a transfer or a copy at the boundary.
            let binding = m.localBinding(payload);
            independent = fact == deep && binding != 0 && m.binding(binding).kind == iface::Kind.parameter;
            let expression = m.node(payload);
            if expression.tag == core::Tag.storage {
                let op, error = ops::opFromCode(expression.c);
                independent = error == err::Error.none && op == ops::Op.copy;
            }
        }
        if !independent { rejectSubject(self_, m, culprit(self_, m, payload), core::Code.result_not_owned, value.origin); }
    }
    return Value { exits: true, .. };
}

// A direct storage read has one source and an index. Check the
// resolved operation even for a method named at.
fn rowRead(self_: Analyzer&, m: const Module&, id: u32) -> u32, u32 {
    let n = m.node(id);
    var base: u32 = 0;
    var index = n.b;
    var target: u32 = 0;
    match n.tag {
        storage, array_op => {
            if n.tag == core::Tag.storage && n.c != ops::opCode(ops::Op.read) { return 0, 0; }
            if n.tag == core::Tag.array_op && m.arrayOperation(id) != collections::Op.get { return 0, 0; }
            return m.children(id)[0], m.children(id)[1];
        },
        call => {
            let call = m.call(id);
            if call.arguments.len != 2 || call.own != 0 { return 0, 0; }
            target = bindingIndex(self_, call.target);
            base = call.arguments[0];
            index = call.arguments[1];
        },
        apply => {
            let head = m.node(n.a);
            if head.tag == core::Tag.project {
                target = calleeBinding(self_, m, n.a);
                base = head.a;
            } else if head.tag == core::Tag.apply && m.node(head.a).tag == core::Tag.reference {
                target = calleeBinding(self_, m, head.a);
                base = head.b;
            } else { return 0, 0; }
        },
        _ => { return 0, 0; },
    }
    if !directRead(m, target) { return 0, 0; }
    return base, index;
}
fn ownedRow(self_: Analyzer&, m: const Module&, base: u32, ty: u32) -> bool {
    let input = m.typeOf(base);
    if !storage::isArray(m.types, input) && !storage::isOwnedSeq(m.types, input) { return false; }
    return owns(self_, m, ty) && !lends(self_, m, ty);
}

// A single element can take its storage out of a deeply owned local at
// the last read. A view, a shared element or a second live reader blocks it.
fn takeRow(self_: Analyzer&, m: const Module&, id: u32, owner: u32, leaving: bool) -> bool {
    if self_.dry || !local(self_, owner) || self_.kept[owner] || self_.flows[owner] || isWithCell(self_, owner) { return false; }
    let base, _ = rowRead(self_, m, id);
    if base == 0 || !ownedRow(self_, m, base, m.typeOf(id)) { return false; }
    if m.node(base).tag == core::Tag.project { return takeField(self_, m, base, owner, FieldUse.row) == deep; }
    if self_.facts[owner] != deep || !moves(self_, m, base, owner) || m.localBinding(base) != owner { return false; }
    if !leaving { kill(self_, owner); }
    return true;
}

// The last read of a whole local can also reach a part through rows,
// as in `code.files[0].tree`. A row is no path that could be tracked,
// so the local is spent as a whole. The rest of the row may hold
// views, because only the part itself is kept.
fn takeThroughRow(self_: Analyzer&, m: const Module&, id: u32, owner: u32) -> bool {
    if self_.dry || !local(self_, owner) || self_.facts[owner] != deep || self_.kept[owner] || self_.flows[owner] ||
        isWithCell(self_, owner) || self_.leaving_loop != 0 { return false; }
    let ty = m.typeOf(id);
    if m.node(id).tag != core::Tag.project || !owns(self_, m, ty) || lends(self_, m, ty) { return false; }
    var root = id;
    var rows = false;
    for _ in 0..8 {
        let n = m.node(root);
        if n.tag == core::Tag.reference {
            if !rows || m.localBinding(root) != owner || !moves(self_, m, root, owner) { return false; }
            kill(self_, owner);
            return true;
        }
        if n.tag == core::Tag.project {
            if !physicalProjection(m, root) && fieldType(m, root) == 0 { return false; }
            root = n.a;
        } else {
            let base, _ = rowRead(self_, m, root);
            if base == 0 || (!storage::isArray(m.types, m.typeOf(base)) && !storage::isOwnedSeq(m.types, m.typeOf(base))) { return false; }
            rows = true;
            root = base;
        }
        if isNonUniqueStorage(m, m.typeOf(root)) { return false; }
    }
    return false;
}

// A fresh temporary has no remaining reader. Its row can be used
// exactly as if the temporary had been named and read for the last time.
fn readRow(self_: Analyzer&, m: const Module&, base: u32, ty: u32, source: Value, exits: bool) -> Value {
    if !self_.dry && source.origin == 0 && source.fact == deep && ownedRow(self_, m, base, ty) {
        return Value { fact: deep, exits: exits, .. };
    }
    return Value { origin: source.origin, exits: exits, .. };
}

recursive fn visitReturn(self_: Analyzer&, m: const Module&, id: u32) -> Value {
    let n = m.node(id);
    if n.c == 1 { return nonlocalReturn(self_, m, n); }
    let leaves = self_.function_roots.len != 0 && n.b == self_.function_roots[self_.function_roots.len - 1];
    // A local that leaves with the function has no later use, so the
    // value keeps the local's fact; so does one a tail block breaks with.
    let tail = leaves && n.a != 0 && m.node(n.a).tag == core::Tag.block_;
    if tail { self_.tails.push(n.a); }
    let logged = self_.reads.len;
    let outer_leaving = self_.leaving_root;
    let outer_rebind_slot = self_.rebinding_cell_slot;
    if leaves && !tail { self_.leaving_root = n.b; self_.rebinding_cell_slot = -1; }
    else if !tail && self_.tails.len != 0 && self_.tails[self_.tails.len - 1] == n.b && self_.function_roots.len != 0 { self_.leaving_root = self_.function_roots[self_.function_roots.len - 1]; }
    let outer_result = self_.result_node;
    self_.result_node = 0;
    if n.a != 0 && !tail && (leaves || (self_.tails.len != 0 && self_.tails[self_.tails.len - 1] == n.b)) { self_.result_node = n.a; }
    let return_mark = self_.trail.len;
    let return_loan_mark = self_.loan_trail_binding.len;
    var saved_bindings: u32[16] = [0; 16];
    var saved_touch: u32[16] = [0; 16];
    var saved_kills: u32[16] = [0; 16];
    var saved_count: i64 = 0;
    if leaves && !self_.dry {
        var bi = self_.briefs.len;
        while bi > 0 {
            bi -= 1;
            let entry = self_.briefs[bi];
            if entry.scalar_loop && self_.touch[entry.binding] == entry.stamp && self_.facts[entry.binding] != spent && self_.home[entry.binding] == n.b {
                if saved_count < 16 {
                    saved_bindings[saved_count] = entry.binding;
                    saved_touch[saved_count] = self_.touch[entry.binding];
                    saved_kills[saved_count] = self_.kills[entry.binding];
                    saved_count += 1;
                }
                self_.trail.push(Change { binding: entry.binding, old: self_.facts[entry.binding] });
                self_.facts[entry.binding] = entry.fact;
            }
        }
    }
    if leaves { leaveOuter(self_); }
    var result = visit(self_, m, n.a);
    if self_.result_node == n.a && result.origin != 0 && takeRow(self_, m, n.a, result.origin, leaves) {
        result = Value { fact: deep, exits: result.exits, .. };
    }
    self_.result_node = outer_result;
    self_.leaving_root = outer_leaving;
    if tail { self_.tails.resize(self_.tails.len - 1); }
    if n.a != 0 && m.node(n.b).tag == core::Tag.block_ && ownRoot(self_, m, n.a) {
        self_.own_blocks.insert(n.b, 1);
        let naming .= self_.block_names.get(n.b);
        if naming { let statement: u32 = naming; nameParts(self_, m, statement); }
    }
    if self_.dry {
        var block_at = self_.blocks.len;
        while block_at > 0 && self_.blocks[block_at - 1].id != n.b { block_at -= 1; }
        leaveBlocks(self_, block_at - 1);
    }
    // Nothing runs after a return: its reads are the last on its path.
    if leaves && self_.dry {
        if n.b == self_.scope_root { self_.last_kind = last_in_scope; self_.ends_scope = true; }
        lastReads(self_, logged);
        self_.last_kind = last_in_body;
    }
    var fact: Fact = none;
    let ends = leaves || (self_.tails.len != 0 && self_.tails[self_.tails.len - 1] == n.b);
    // So does a field of such a local: `return stream.output`.
    var part = Place { .. };
    if result.origin != 0 && ends && !self_.dry && !isWithCell(self_, result.origin) && m.node(n.a).tag == core::Tag.project && self_.home[result.origin] == self_.function_roots[self_.function_roots.len - 1] {
        let target, found = place(self_, m, n.a);
        if found && target.len != 0 && target.binding == result.origin && local(self_, target.binding) { part = target; }
    }
    // Where the function is left nothing runs after, so the local is
    // not marked as shared: on an early return inside a branch that
    // mark would outlive the branch and keep what names borrowed from
    // the local before it from ever being given back.
    // A `with` handler cell outlives the handler's `return`, so it can
    // never move out into the return value.
    if result.origin != 0 && ends && !self_.dry && !isWithCell(self_, result.origin) && m.node(n.a).tag == core::Tag.reference && self_.home[result.origin] == self_.function_roots[self_.function_roots.len - 1] {
        fact = self_.facts[result.origin];
        // On a function return of a bare local/param, any non-kept loan held by
        // another local of this same function ends immediately as the frame exits.
        if leaves && !result.exits && self_.home[result.origin] == n.b && !self_.kept[result.origin] {
            for l, li in self_.loans {
                if !l.live || l.fact == none || l.source != result.origin || l.kills != self_.kills[result.origin] { continue; }
                if l.holder == result.origin || !local(self_, l.holder) || self_.home[l.holder] != n.b || self_.kept[l.holder] { continue; }
                let lp = loanPath(self_, l);
                var covered = false;
                for p, pi in self_.loans {
                    if pi == li || !p.live || p.source != l.source || p.kills != l.kills { continue; }
                    if p.len <= l.len && pathPrefix(loanPath(self_, p), lp) {
                        if p.holder == result.origin || !local(self_, p.holder) || self_.home[p.holder] != n.b || self_.kept[p.holder] {
                            covered = true;
                            break;
                        }
                    }
                }
                if !covered { fact = replace(self_, fact, lp, l.fact); }
            }
        }
        if !leaves { kill(self_, result.origin); }
    } else if part.len != 0 {
        fact = partFact(self_, self_.facts[result.origin], part.fields[..part.len]);
        if fact == spent { fact = none; }
        if !leaves { kill(self_, result.origin); }
    } else if result.origin != 0 && ends && !self_.dry && isWithCell(self_, result.origin) {
        kill(self_, result.origin);
        fact = none;
    } else {
        fact = taken(self_, m, n.a, result);
    }
    self_.rebinding_cell_slot = outer_rebind_slot;
    if leaves { checkClosureResult(self_, m, n.a, result); }
    if leaves && n.a != 0 && !result.exits && resultChecked(self_, m, n.b, m.typeOf(n.a)) && !ownedAs(self_, m, fact, m.typeOf(n.a), 0) { rejectSubject(self_, m, culprit(self_, m, n.a), core::Code.result_not_owned, result.origin, if fact == shell { result.weakened_site } else { 0 }); }
    if leaves && n.a != 0 && !result.exits && n.b != self_.exempt_root && openType(self_, m, m.typeOf(n.a)) {
        let check_ty = if n.b == m.bodies[self_.body].root { finalType(m, m.bodies[self_.body].scheme.root) } else { m.typeOf(n.a) };
        if !openRecordOwned(self_, m, fact, check_ty, 0) {
            rejectSubject(self_, m, culprit(self_, m, n.a), core::Code.result_not_owned, result.origin);
        }
    }
    if leaves && n.a != 0 && !result.exits && m.node(n.b).tag == core::Tag.block_ && m.node(n.b).c == 1 && (lends(self_, m, m.typeOf(n.a)) || storage::isShared(m.types, m.typeOf(n.a))) {
        rejectSubject(self_, m, culprit(self_, m, n.a), core::Code.result_not_owned, result.origin);
    }
    if leaves && !self_.dry && n.a != 0 && !result.exits && m.node(n.a).tag == core::Tag.comptime_meta && m.node(n.a).c == 0 && openType(self_, m, m.typeOf(n.a)) && fact != deep {
        if self_.exempt_root == 0 || n.b != self_.exempt_root {
            rejectSubject(self_, m, culprit(self_, m, n.a), core::Code.result_not_owned, result.origin);
        }
    }
    if self_.in_fork != 0 && n.a != 0 && !result.exits {
        let taint = nodeTaint(self_, m, n.a, 0);
        if leaves && taint >= self_.in_fork && (holds(self_, m, m.typeOf(n.a)) || storage::isShared(m.types, m.typeOf(n.a))) {
            rejectSubject(self_, m, culprit(self_, m, n.a), core::Code.result_not_owned, result.origin);
        } else if taint != 0 {
            markBlockTaint(self_, n.b, taint);
        }
    }
    if leaves {
        if !self_.dry {
            for ci in 0..self_.with_cells.len {
                let wc = self_.with_cells[ci];
                if self_.home[wc] == n.b && !factPreserved(self_, m, self_.with_cell_facts[ci], self_.facts[wc], m.binding(wc).ty, 0) {
                    rejectSubject(self_, m, id, core::Code.spent_value, wc);
                }
            }
        }
        undo(self_, return_mark);
        undoLoanEnded(self_, return_loan_mark);
        for si in 0..saved_count {
            let b = saved_bindings[si];
            self_.touch[b] = saved_touch[si];
            self_.kills[b] = saved_kills[si];
        }
        return Value { exits: true, .. };
    }
    let builder_id = comptimeBreak(self_, m, id);
    let field_break = builder_id != 0;
    if field_break && n.a != 0 && !holds(self_, m, m.typeOf(n.a)) && !openType(self_, m, m.typeOf(n.a)) { fact = deep; }
    if field_break && !self_.dry && n.a != 0 && !result.exits && openType(self_, m, m.typeOf(builder_id)) {
        let elem_ty = m.typeOf(n.a);
        let exempt = self_.function_roots.len != 0 && self_.exempt_root != 0 && self_.function_roots[self_.function_roots.len - 1] == self_.exempt_root;
        if !exempt && ((openType(self_, m, elem_ty) && fact != deep) || (owns(self_, m, elem_ty) && !ownedAs(self_, m, fact, elem_ty, 0))) {
            rejectSubject(self_, m, culprit(self_, m, n.a), core::Code.result_not_owned, result.origin);
        }
    }
    if result.exits {
        return Value { exits: true, .. };
    }
    var at = self_.blocks.len;
    while at != 0 {
        at -= 1;
        if self_.blocks[at].id != n.b { continue; }
        self_.block_exit = min(self_.block_exit, at);
        let met = meet(self_, self_.blocks[at].fact, fact);
        self_.blocks[at].fact = met;
        self_.blocks[at].broken = true;
        if self_.collect_origins && self_.blocks[at].weakened_site == 0 && fact == shell {
            if result.weakened_site != 0 {
                self_.blocks[at].weakened_site = result.weakened_site;
            } else if result.origin != 0 && local(self_, result.origin) && self_.weakened_at[result.origin] != 0 {
                self_.blocks[at].weakened_site = self_.weakened_at[result.origin];
            }
        }
        break;
    }
    return Value { exits: field_break, .. };
}

recursive fn visit(self_: Analyzer&, m: const Module&, id: u32, unpack: u32 = 0) -> Value {
    let value = visitNode(self_, m, id, unpack);
    if id == 0 || id >= m.nodes.len || !unique(value.fact) { return value; }
    let tag = m.node(id).tag;
    if (tag == core::Tag.call || tag == core::Tag.apply) && openType(self_, m, m.typeOf(id)) { self_.own_calls.insert(id, 1); }
    return value;
}
recursive fn visitNode(self_: Analyzer&, m: const Module&, id: u32, unpack: u32) -> Value {
    if id == 0 || id >= m.nodes.len { return Value { .. }; }
    let n = m.node(id);
    let tag = n.tag;
    if (self_.explain || self_.collect_origins) && (tag == core::Tag.call || tag == core::Tag.apply || tag == core::Tag.bind || tag == core::Tag.closure || tag == core::Tag.return_ || tag == core::Tag.update || tag == core::Tag.storage || tag == core::Tag.array_op) { self_.at = id; }
    // The name a `let` binds this node's value to, when it may borrow.
    var lends_to: u32 = 0;
    if self_.let_node != 0 {
        if self_.let_node == id { lends_to = self_.let_holder; }
        self_.let_node = 0;
    }
    // Whether this node's value is gone with the expression around it.
    var brief = false;
    if self_.brief_node != 0 {
        brief = self_.brief_node == id;
        self_.brief_node = 0;
    }
    var based = false;
    if self_.base_node != 0 {
        based = self_.base_node == id;
        self_.base_node = 0;
    }
    if tag == core::Tag.call {
        checkCallbackResult(self_, m, id, bindingIndex(self_, m.call(id).target), m.call(id).callee_type);
    } else if tag == core::Tag.reference || (tag == core::Tag.project && m.dispatchSignature(id) != 0) {
        checkCallbackResult(self_, m, id, calleeBinding(self_, m, id), calleeType(m, id));
    }
    match tag {
    state_provider, effect_provider, handle => {
        // A provider names the operations it answers; that is not a use
        // of them as functions.
        let start = self_.children.len;
        appendChildren(self_.children, m, id);
        for child in self_.children[start..] { if m.node(child).tag == core::Tag.operation_value { self_.heads[child] = true; } }
        self_.children.resize(start);
        let exits = visitChildren(self_, m, id);
        // What it handles may give the view it answers with to any effect.
        if tag == core::Tag.effect_provider && m.node(n.b).tag == core::Tag.closure && lends(self_, m, finalType(m, m.typeOf(n.b))) {
            keepSources(self_, m, n.b, false, Keeps.operation);
        }
        return Value { exits: exits, .. };
    },
    constructor_function, primitive_function, operation_value => {
        if !self_.heads[id] { keeperValue(self_, m, id, n.ty); }
        return Value { .. };
    },
    constant, type_constructor, invalid => { return Value { .. }; },
    panic => { return Value { exits: true, .. }; },
    reference => {
        let target = m.reference(id);
        if !self_.heads[id] {
            if self_.array_step != 0 && m.localBinding(id) == self_.array_step { self_.array_step = 0; }
            if self_.named_step != 0 && m.localBinding(id) == self_.named_step { self_.named_step = 0; }
        }
        // A function that takes over a parameter is only ever called in
        // full, which `apply` and `call` see before this.
        if !self_.lent_arguments[id] && !self_.lent_constant {
            lentValue(self_, m, id);
            if !self_.heads[id] && m.types.node(plainType(m, n.ty)).tag == types::Tag.function { checkKeeperValue(self_, m, id, calleeBinding(self_, m, id), n.ty, 0); }
            {
                // An entry function may return what it shares, so it cannot
                // stand for a function whose result is the caller's alone.
                let named = calleeBinding(self_, m, id);
                if named != 0 && !self_.heads[id] {
                    match m.bindings[named].kind {
                        local, parameter => {},
                        _ => {
                            if !trusted(self_, m, named) && finalOwns(self_, m, n.ty) { reject(self_, m, id, core::Code.lent_result_value); }
                        },
                    }
                }
            }
        }
        if target.unit != 0 && target.unit != m.unit { return Value { .. }; }
        if !local(self_, target.binding) { return Value { .. }; }
        read(self_, target.binding, id);
        if !self_.dry && self_.probing == 0 { noteRead(self_, m, id, target.binding, n.borrow); }
        if !self_.dry && self_.probing == 0 && self_.was_owner[target.binding] &&
            (self_.facts[target.binding] == none || partShared(self_, self_.facts[target.binding])) && borrowVariable(m, unwrapUsage(m, n.ty)) {
            var holder: u32 = 0;
            if self_.last_read[id] { holder = soleHolder(self_, target.binding); }
            self_.shared_receivers.insert(id, holder);
        }
        // The last read inside a closure belongs to its invocation. A
        // capture can still be read later by the enclosing function.
        if !self_.dry && self_.last_read[id] && self_.loan_holds[target.binding] != 0 &&
            self_.function_roots.len != 0 && self_.home[target.binding] == self_.function_roots[self_.function_roots.len - 1] {
            setLoanEnded(self_, target.binding, true);
        }
        if self_.facts[target.binding] == spent { rejectSubject(self_, m, id, core::Code.spent_value, target.binding); return Value { .. }; }
        // Read as a whole while a field of it is given away.
        if !based && !self_.dry && partSpent(self_, self_.facts[target.binding]) { rejectSubject(self_, m, id, core::Code.spent_value, target.binding); return Value { .. }; }
        if !based && self_.facts[target.binding] == once {
            set(self_, target.binding, spent);
            return Value { origin: target.binding, fact: once, .. };
        }
        if !based && pushSource(self_, m, n.ty) { set(self_, target.binding, spent); }
        return Value { origin: target.binding, .. };
    },
    suite, use_batch => {
        let exits = statements(self_, m, id);
        return Value { exits: exits, .. };
    },
    block_ => { return block_(self_, m, id, lends_to, brief); },
    fork_ => { return forkNode(self_, m, id); },
    with_handle => { return visitHandle(self_, m, id); },
    bind => {
        if local(self_, n.a) { self_.bind_nodes[n.a] = id; }
        nameParts(self_, m, id);
        let value = m.node(n.b);
        // A loop's implicit writeback records the latest row. The same
        // version may have a second writeback on a mutually exclusive path.
        if n.c == 1 && value.tag == core::Tag.reference && writebackBinding(self_, m, n.a) {
            let item = visit(self_, m, n.b);
            var fact = item.fact;
            if local(self_, item.origin) { fact = self_.facts[item.origin]; }
            define(self_, n.a, fact);
            return Value { exits: item.exits, .. };
        }
        if value.tag == core::Tag.update {
            let upd = update(self_, m, n.b, n.a);
            if n.c >= 2 {
                let outer_b = n.c - 2;
                if local(self_, outer_b) && local(self_, n.a) {
                    set(self_, outer_b, self_.facts[n.a]);
                    let slot = withCellSlot(self_, outer_b);
                    if slot >= 0 {
                        self_.with_cell_aliases.push(n.a);
                        self_.with_cell_alias_slots.push(slot);
                        self_.with_cell_latest[slot] = n.a;
                    }
                    if self_.in_fork != 0 { setForkTaint(self_, outer_b, maxU32(getForkTaint(self_, outer_b), getForkTaint(self_, n.a))); }
                }
            }
            return upd;
        }
        // A `let` may borrow: another name for what a local holds, or the
        // result of a call that borrows its arguments. Never use a last
        // read to end a loan on a name that flows into a later version.
        let borrows = !self_.dry && n.c == 0 && local(self_, n.a) && !self_.flows[n.a];
        let outer_node = self_.let_node;
        let outer_holder = self_.let_holder;
        let outer_rebind_slot = self_.rebinding_cell_slot;
        self_.let_node = 0;
        // A straight-line update that consumes a container moves its input
        // loans to the returned version. Loop and branch carries can outlive
        // the last named read of that version.
        let rebind_call = !self_.dry && n.c == 1 && local(self_, n.a) && !self_.flows[n.a] &&
            (value.tag == core::Tag.call || value.tag == core::Tag.apply);
        if borrows || rebind_call { self_.let_node = n.b; self_.let_holder = n.a; }
        if n.c >= 2 { self_.rebinding_cell_slot = withCellSlot(self_, n.c - 2); } else { self_.rebinding_cell_slot = -1; }
        let cursor = !borrows && value.tag == core::Tag.project && self_.blocks.len > 0 &&
            self_.blocks[self_.blocks.len - 1].source == n.b;
        if cursor { self_.brief_node = n.b; }
        let remember = !self_.dry && self_.probing == 0 && n.c == 0 && local(self_, n.a) && !self_.flows[n.a];
        let local_producer = remember && self_.named_step == 0 && value.tag == core::Tag.closure && value.b != 0;
        if local_producer { self_.named_step = m.closure(n.b).parameter.binding; }
        var result = Value { .. };
        if value.tag == core::Tag.array_op || value.tag == core::Tag.storage {
            var to: u32 = 0;
            if borrows { to = n.a; }
            self_.let_node = 0;
            if value.tag == core::Tag.array_op { result = arrayOp(self_, m, n.b, true, false, to); }
            else { result = storageOp(self_, m, n.b, n.c != 0, false, to); }
        } else { result = visit(self_, m, n.b); }
        if local_producer {
            if self_.named_step != 0 { self_.named_producers.insert(n.a, 0); }
            self_.named_step = 0;
        } else if remember && self_.named_producers.count != 0 && pushSource(self_, m, value.ty) && namedProducer(self_, m, n.b) {
            self_.named_producers.insert(n.a, 0);
        }
        self_.let_node = outer_node;
        self_.let_holder = outer_holder;
        if cursor && result.origin != 0 {
            held(self_, m, n.b, result, 0, true);
            result.origin = 0;
        }
        if n.c < 2 && result.origin != 0 {
            let part = takeField(self_, m, n.b, result.origin, FieldUse.binding);
            if part != none { result = Value { fact: part, exits: result.exits, .. }; }
            else if takeRow(self_, m, n.b, result.origin, false) || takeThroughRow(self_, m, n.b, result.origin) {
                result = Value { fact: deep, exits: result.exits, .. };
            }
        }
        if borrows && result.origin != 0 && bindReader(self_, m, n.b, result.origin, n.a, true) {
            result = Value { fact: result.fact, exits: result.exits, .. };
        }
        if borrows && result.origin != 0 && result.fact != once && !moves(self_, m, n.b, result.origin) {
            self_.rebinding_cell_slot = outer_rebind_slot;
            define(self_, n.a, none);
            borrow(self_, m, n.a, result.origin, n.b, true);
            if !self_.ever_read[n.a] && self_.loan_holds[n.a] != 0 { setLoanEnded(self_, n.a, true); }
            if self_.in_fork != 0 { setForkTaint(self_, n.a, nodeTaint(self_, m, n.b, 0)); }
            if closureNonFreezable(self_, m, n.b) { setNonFreezable(self_, n.a, true); }
            return Value { exits: result.exits, .. };
        }
        if borrows && result.origin != 0 && self_.loan_holds[result.origin] != 0 && moves(self_, m, n.b, result.origin) {
            transferLoans(self_, result.origin, n.a, true);
        }
        let fact = taken(self_, m, n.b, result);
        self_.rebinding_cell_slot = outer_rebind_slot;
        if n.c >= 2 {
            let outer_b = n.c - 2;
            if local(self_, outer_b) {
                if !self_.dry && holds(self_, m, m.binding(outer_b).ty) && !result.exits && !ownedAs(self_, m, fact, m.binding(outer_b).ty, 0) {
                    rejectSubject(self_, m, culprit(self_, m, n.b), core::Code.result_not_owned, result.origin, if fact == shell { result.weakened_site } else { 0 });
                }
                set(self_, outer_b, fact);
                if self_.in_fork != 0 { setForkTaint(self_, outer_b, maxU32(getForkTaint(self_, outer_b), nodeTaint(self_, m, n.b, 0))); }
            }
        }
        if fact == none && borrows && (unresolvedProjection(m, n.b) || openCopy(m, n.b)) { define(self_, n.a, deferred); }
        else { define(self_, n.a, fact); }
        if self_.collect_origins && local(self_, n.a) {
            if result.weakened_site != 0 {
                self_.weakened_at[n.a] = result.weakened_site;
            } else if fact == shell {
                if result.origin != 0 && local(self_, result.origin) && self_.weakened_at[result.origin] != 0 {
                    self_.weakened_at[n.a] = self_.weakened_at[result.origin];
                } else {
                    self_.weakened_at[n.a] = n.b;
                }
            }
        }
        if n.c >= 2 {
            let slot = withCellSlot(self_, n.c - 2);
            if slot >= 0 && local(self_, n.a) {
                self_.with_cell_aliases.push(n.a);
                self_.with_cell_alias_slots.push(slot);
                self_.with_cell_latest[slot] = n.a;
            }
        }
        if local(self_, n.a) {
            self_.blame[n.a] = n.b;
            if (borrows || rebind_call) && !self_.ever_read[n.a] && self_.loan_holds[n.a] != 0 { setLoanEnded(self_, n.a, true); }
            if self_.in_fork != 0 { setForkTaint(self_, n.a, nodeTaint(self_, m, n.b, 0)); }
            if closureNonFreezable(self_, m, n.b) { setNonFreezable(self_, n.a, true); }
        }
        return Value { exits: result.exits, .. };
    },
    update => { return update(self_, m, id, 0); },
    return_ => { return visitReturn(self_, m, id); },
    if_value, if_stmt, comptime_if => { return conditional(self_, m, id, false, lends_to); },
    comptime_meta => {
        if n.c == 0 {
            let base = visit(self_, m, n.a);
            if movesTupleField(self_, m, id, base.origin) { return Value { fact: deep, exits: base.exits, .. }; }
            return Value { origin: base.origin, exits: base.exits, .. };
        }
        if n.c == 1 || n.c == 10 { return Value { fact: deep, .. }; }
        if n.c == 8 || n.c == 9 { return visit(self_, m, n.b); }
        return Value { .. };
    },
    comptime_for => {
        let field_exit = self_.field_exit;
        let value = comptimeFor(self_, m, id);
        self_.field_exit = field_exit;
        return value;
    },
    match_ => { nameParts(self_, m, id); return match_(self_, m, id, lends_to); },
    pattern_bind => {
        nameParts(self_, m, id);
        // Taking a value apart: the parts of a value nothing else holds
        // are each their name's alone. A wildcard `_` binds nothing and
        // does not retain an alias to `whole.origin`.
        // The tuple consumes the old fields together. Track every moved
        // projection until the subsequent field assignments restore it.
        let prior_result = self_.result_node;
        if n.op == core::Op.field_rebind && m.node(n.b).tag == core::Tag.product {
            self_.result_node = n.b;
        }
        let pat_tag = m.pattern(n.a).tag;
        var target: u32 = 0;
        if pat_tag == core::PatternTag.product { target = n.a; }
        // Destructuring can leave several readers, for example a row
        // and the rest of its cursor. Keep the loans until the last of
        // them goes away. A wildcard or unread binding retains nothing.
        let readers = self_.children.len;
        var holder: u32 = 0xffffffff;
        let temporary = self_.briefs.len;
        let kind = m.node(n.b).tag;
        if !self_.dry && n.op != core::Op.field_rebind &&
            (kind == core::Tag.call || kind == core::Tag.apply || kind == core::Tag.project || kind == core::Tag.reference) &&
            patternReaders(self_, m, n.a, 0) {
            if readers == self_.children.len { holder = 0; self_.brief_node = n.b; }
            else {
                for name in self_.children[readers..] { define(self_, name, none); }
                holder = self_.children[readers];
                self_.let_node = n.b;
                self_.let_holder = holder;
            }
        }
        var whole = visit(self_, m, n.b, target);
        self_.result_node = prior_result;
        if holder == 0 {
            endBriefs(self_, temporary);
            whole.origin = 0;
        } else if holder != 0xffffffff && whole.origin != 0 {
            if moves(self_, m, n.b, whole.origin) {
                if self_.loan_holds[whole.origin] != 0 { transferLoans(self_, whole.origin, holder, true); }
            } else {
                held(self_, m, n.b, whole, holder, false);
                whole.origin = 0;
            }
        }
        if holder != 0xffffffff && self_.children.len > readers + 1 && self_.loan_holds[holder] != 0 {
            for name in self_.children[readers + 1..] {
                if !transferLoans(self_, holder, name, false) {
                    keepLoans(self_, holder, true);
                    break;
                }
            }
        }
        self_.children.resize(readers);
        if pat_tag == core::PatternTag.collection {
            if patternRetainsCollectionStorage(self_, m, n.a, 0) { escape(self_, whole); }
        } else if pat_tag != core::PatternTag.wildcard {
            if !storage::isShared(m.types, m.typeOf(n.b)) {
                if whole.origin == 0 && whole.shell_slot >= 0 && pat_tag == core::PatternTag.product {
                    let pchildren = m.patternChildren(n.a);
                    let slot = whole.shell_slot as i64;
                    if slot < pchildren.len {
                        let child_pat = m.pattern(pchildren[slot]);
                        if child_pat.tag == core::PatternTag.bind && !storage::isShared(m.types, child_pat.ty) {
                            define(self_, child_pat.a, shell);
                            if self_.collect_origins && local(self_, child_pat.a) {
                                self_.weakened_at[child_pat.a] = if whole.weakened_site != 0 { whole.weakened_site } else { n.b };
                            }
                        }
                    }
                } else {
                    let tf = taken(self_, m, n.b, whole);
                    if tf == deep {
                        ownPattern(self_, m, n.a, 0);
                    } else if tf == shell || (tf >= first_record && tf < spent) {
                        ownPatternWithFact(self_, m, n.a, tf, 0);
                    }
                }
            }
        }
        defineCollectionRestPatterns(self_, m, n.a, 0);
        if self_.in_fork != 0 {
            let taint = nodeTaint(self_, m, n.b, 0);
            if taint != 0 { taintPattern(self_, m, n.a, taint, 0); }
        }
        if n.c != 0 {
            let mark = self_.trail.len;
            let loan_mark = self_.loan_trail_binding.len;
            self_.tentative += 1;
            let log = self_.reads.len;
            let jump = self_.jump;
            let ends_scope = self_.ends_scope;
            let block_exit = self_.block_exit;
            let field_exit = self_.field_exit;
            self_.jump = no_jump;
            self_.block_exit = no_jump;
            self_.ends_scope = false;
            self_.field_exit = no_jump;
            self_.returned = false;
            let fallback = visit(self_, m, n.c);
            self_.tentative -= 1;
            // Like an arm that leaves: what it reads is not read after it.
            if self_.dry {
                if fallback.exits { lastInArm(self_, log); }
                else { lastInBlock(self_, log); }
            }
            self_.returned = false;
            self_.jump = min(self_.jump, jump);
            self_.block_exit = min(self_.block_exit, block_exit);
            self_.ends_scope = self_.ends_scope || ends_scope;
            self_.field_exit = min(self_.field_exit, field_exit);
            if fallback.exits { undo(self_, mark); undoLoanEnded(self_, loan_mark); }
        }
        return Value { .. };
    },
    loop_ => { nameParts(self_, m, id); return loop_(self_, m, id); },
    break_ => { return breakNode(self_, m, id); },
    spark => { return sparkNode(self_, m, id); },
    trace => {
        self_.brief_node = n.a;
        let arg = visit(self_, m, n.a);
        self_.brief_node = 0;
        return Value { exits: arg.exits, .. };
    },
    flat_op => {
        var exits = false;
        if core::flatOpHasOperand(n.c) {
            self_.brief_node = n.a;
            let arg = visit(self_, m, n.a);
            self_.brief_node = 0;
            exits = arg.exits;
        }
        var fact: Fact = none;
        if n.c <= core::flat_op_decode_batch || n.c == core::flat_op_scalar { fact = deep; }
        return Value { fact: fact, exits: exits, .. };
    },
    closure => {
        // A spent capture is reported where the body reads it.
        let body = m.closure(id).body;
        let parameter = m.closure(id).parameter.binding;
        // `func (a: own A) -> (b: B) => …` is a closure whose body is a
        // closure. A call gives all its arguments at once (a parameter
        // taken over cannot be given without the rest), so the inner one
        // runs once with what the outer one took: it keeps the fact.
        let link = self_.chain == id;
        let is_with_handler = self_.with_handler_node == id;
        let closure_holder: u32 = if !self_.dry && lends_to != 0 && local(self_, lends_to) { lends_to } else { 0 };
        let stream_mark = self_.children.len;
        let sites = m.nodes.len + m.closure(id).captures.start;
        let moved_mark = self_.moved_loans.len;
        for captured, i in m.closureCaptures(id) {
            if !self_.dry && local(self_, captured) && (self_.facts[captured] == once || pushSource(self_, m, m.binding(captured).ty)) {
                // Capture transfers the traversal even if the body takes
                // an early return. The body still has to check its reads.
                self_.children.push(captured);
                if closure_holder == 0 || !movableHere(self_, captured) || !transferLoans(self_, captured, closure_holder, true) {
                    kill(self_, captured);
                }
                continue;
            }
            var carried = false;
            if link { for outer in self_.chained { if outer == captured { carried = true; } } }
            if is_with_handler { for wc in self_.with_cells { if wc == captured { carried = true; } } }
            if !carried && self_.hidden_inputs.len != 0 && !self_.dry && !is_with_handler && local(self_, captured) && openType(self_, m, m.binding(captured).ty) {
                checkFactoryCapture(self_, m, id, captured);
            }
            if carried {
                self_.home[captured] = body;
            } else if closure_holder != 0 && local(self_, captured) && self_.facts[captured] != spent && !isWithCell(self_, captured) {
                if self_.loan_holds[captured] != 0 && self_.last_read[sites + i] && !self_.flows[captured] && movableHere(self_, captured) {
                    for loan in self_.loans {
                        if loan.live && loan.holder == captured { self_.moved_loans.push(captured); self_.moved_loans.push(loan.source); }
                    }
                    transferLoans(self_, captured, closure_holder, true);
                }
                var already_held = false;
                for loan in self_.loans {
                    if loan.live && loan.holder == closure_holder && loan.source == captured && loan.len == 0 { already_held = true; break; }
                }
                if !already_held { borrow(self_, m, closure_holder, captured, 0); }
            } else {
                kill(self_, captured);
            }
        }
        // The compiler alone forwards the hidden step and seed of a
        // producer, a stream comprehension or a typed stream input.
        if !self_.dry && n.b == 0 && exposesStreamState(self_, m, n.ty) {
            rejectSubject(self_, m, id, core::Code.stream_state, parameter);
        }
        if local(self_, parameter) {
            self_.home[parameter] = body;
            if typeTaking(m, n.ty) & 1 != 0 && !isNonUniqueStorage(m, m.binding(parameter).ty) { define(self_, parameter, deep); self_.home[parameter] = body; self_.taken_over[parameter] = true; }
        }
        var inner_closure = body;
        if m.node(inner_closure).tag == core::Tag.return_ { inner_closure = m.node(inner_closure).a; }
        let outer_chain = self_.chain;
        let outer_with_handler = self_.with_handler_node;
        if is_with_handler && m.node(inner_closure).tag == core::Tag.closure {
            self_.with_handler_node = inner_closure;
        } else {
            self_.with_handler_node = 0;
        }
        if closure_holder != 0 && m.node(inner_closure).tag == core::Tag.closure {
            self_.let_node = inner_closure;
            self_.let_holder = closure_holder;
        }
        let chained_mark = self_.chained.len;
        if !link { self_.chained_base.push(chained_mark); }
        // The chain goes on through a parameter that is not taken over
        // (`-> (k: U32)`) while it carries one that was.
        let takes = local(self_, parameter) && unique(self_.facts[parameter]);
        let carries = link && self_.chained_base.len != 0 && self_.chained.len > self_.chained_base[self_.chained_base.len - 1];
        if m.node(inner_closure).tag == core::Tag.closure && (takes || carries) {
            self_.chain = inner_closure;
            if takes { self_.chained.push(parameter); }
        } else {
            self_.chain = 0;
        }
        self_.function_roots.push(body);
        let logged = self_.reads.len;
        // A body that is one expression is the function's result.
        let outer_result = self_.result_node;
        let outer_rebind_slot = self_.rebinding_cell_slot;
        self_.result_node = body;
        self_.rebinding_cell_slot = -1;
        let value = visit(self_, m, body);
        self_.result_node = outer_result;
        self_.chain = outer_chain;
        self_.with_handler_node = outer_with_handler;
        if !link { self_.chained.resize(self_.chained_base[self_.chained_base.len - 1]); self_.chained_base.resize(self_.chained_base.len - 1); }
        // The closure's own locals end with its body. What it captured is
        // read again whenever it runs, so those reads are never the last.
        if self_.dry {
            lastReads(self_, logged);
            for captured, i in m.closureCaptures(id) { read(self_, captured, (sites + i) as! u32); }
        }
        if !value.exits { ownedResult(self_, m, body, value); }
        let res_ty = m.typeOf(body);
        self_.last_closure_result_deep = value.exits ||
            (!isNonUniqueStorage(m, res_ty) && !lends(self_, m, res_ty) &&
             (value.fact == deep || ownedAs(self_, m, value.fact, res_ty, 0)));
        escape(self_, value);
        self_.rebinding_cell_slot = outer_rebind_slot;
        self_.function_roots.resize(self_.function_roots.len - 1);
        var moved = moved_mark;
        while moved < self_.moved_loans.len {
            if self_.kept[self_.moved_loans[moved]] { setKept(self_, self_.moved_loans[moved + 1], true); }
            moved += 2;
        }
        self_.moved_loans.resize(moved_mark);
        if self_.children.len > stream_mark {
            for captured in self_.children[stream_mark..] { set(self_, captured, spent); }
            self_.children.resize(stream_mark);
            if !pushSource(self_, m, n.ty) { return Value { fact: once, .. }; }
        }
        return Value { .. };
    },
    project => {
        if m.dispatchSignature(id) != 0 {
            let named = calleeBinding(self_, m, id);
            var taking: u64 = 0;
            taking = memberTaking(self_, m, named, m.dispatchSignature(id));
            let own_mask = taking as! u32;
            let own_arity = (taking >> 32) as i64;
            if own_mask != 0 {
                if own_arity == 1 {
                    let arg_arr: u32[1] = [n.a];
                    let exits, weakened, result_shell_slot, weakened_site = ownArguments(self_, m, arg_arr[..], own_mask, n.ty, named, m.dispatchSignature(id), lends_to, brief);
                    var fact: Fact = deep;
                    var slot: i8 = -1;
                    if isNonUniqueStorage(m, n.ty) || (!owns(self_, m, n.ty) && lends(self_, m, n.ty)) { fact = none; }
                    else if weakened {
                        if result_shell_slot >= 0 { fact = none; slot = result_shell_slot; }
                        else if result_shell_slot == -1 { fact = shell; }
                        else if named != 0 {
                            reader(self_, m, named);
                            fact = loanFact(self_, m, declaredResult(self_, m, named));
                        } else { fact = none; }
                    }
                    return Value { fact: fact, exits: exits, shell_slot: slot, weakened_site: weakened_site, .. };
                }
                if (own_mask & 1) != 0 {
                    // `value.member` without its remaining arguments would hold
                    // a value the member takes over for any number of calls.
                    reject(self_, m, id, core::Code.own_function_value);
                }
            }
        }
        let copied, is_copy = memberCopy(self_, m, id);
        if is_copy {
            // `values.copy` is the prelude's spelling of `@copy values`.
            let value = copyInput(self_, m, n.a, n.ty, lends_to);
            if value.fact == once { return value; }
            return Value { fact: copied, exits: value.exits, .. };
        }
        if m.dispatchSignature(id) != 0 {
            let member = calleeBinding(self_, m, id);
            let loan = callLoan(self_, m, member, calleeType(m, id));
            let lent = loan != deep;
            if member != 0 { reader(self_, m, member); }
            if trusted(self_, m, member) && self_.reader_arity[member] <= 1 {
                let kept = keptViews(self_, m, member, calleeType(m, id), m.bindings[member].ty, 1, false);
                if loan == shell {
                    // `rows.to_array` gives a new outer array over the rows
                    // it was lent, as the same call written with an
                    // argument does. Its slots are the caller's to replace.
                    let base = self_.captured.len;
                    let value = lend(self_, m, n.a, true, lends_to, brief);
                    giveBack(self_, base);
                    keepArgument(self_, m, n.a, kept, 0);
                    return Value { fact: shell, exits: value.exits, weakened_site: id, .. };
                }
                // `value.member` with no further argument is the whole call.
                let keeps = lends(self_, m, n.ty);
                let ends = self_.briefs.len;
                if brief || (!keeps && !lent) { self_.brief_node = n.a; }
                else if lends_to != 0 { self_.let_node = n.a; self_.let_holder = lends_to; }
                let value = visit(self_, m, n.a);
                self_.brief_node = 0;
                if lent { keepArgument(self_, m, n.a, kept, 0); return Value { origin: value.origin, exits: value.exits, .. }; }
                if keeps { held(self_, m, n.a, value, lends_to, brief); } else { endBriefs(self_, ends); }
                keepArgument(self_, m, n.a, kept, 0);
                var fact: Fact = none;
                if owns(self_, m, n.ty) { fact = deep; }
                return Value { fact: fact, exits: value.exits, .. };
            }
            lentValue(self_, m, id);
        }
        memberValue(self_, m, id, id);
        if !self_.heads[id] && selectedByCaller(m, id) && calleeBinding(self_, m, id) == 0 && !isWritten(self_, m, id) && givesOwn(self_, m, id, n.ty, true) {
            let ends = self_.briefs.len;
            self_.brief_node = n.a;
            let value = visit(self_, m, n.a);
            self_.brief_node = 0;
            endBriefs(self_, ends);
            return Value { fact: deep, exits: value.exits, .. };
        }
        // Open projections can carry a dispatch signature even for a
        // physical field. The real pass still checks for a spent name.
        if self_.dry && !based && readsWrittenScalar(m, id) { return Value { .. }; }
        if self_.dry && physicalProjection(m, id) &&
            (m.node(n.a).tag == core::Tag.reference || m.node(n.a).tag == core::Tag.project) {
            self_.proj_parent[n.a] = id;
        }
        let loans = self_.loans.len;
        let value = receiver(self_, m, n.a, n.ty, brief, lends_to);
        if !self_.dry && value.origin != 0 {
            // A field that an `own` parameter took is read again only
            // after something was put back in it.
            let target, found = place(self_, m, id);
            if found && target.binding == value.origin && local(self_, target.binding) && self_.facts[target.binding] != spent {
                let part = partFact(self_, self_.facts[target.binding], target.fields[..target.len]);
                // A partially spent parent can still select a sibling.
                // Reading the parent itself would expose its spent child.
                if part == spent || (!based && partSpent(self_, part)) {
                    rejectSubject(self_, m, id, core::Code.spent_value, target.binding);
                    return Value { exits: value.exits, .. };
                }
            }
        }
        // The chosen member can be a physical field, including one
        // whose type is still open. Keep its parent until the last read.
        let open_part = borrowVariable(m, n.ty) && (value.origin != 0 && self_.was_owner[value.origin] && selectedByCaller(m, id) || value.origin == 0 && value.fact == deep);
        if !based && !holds(self_, m, n.ty) && !open_part {
            return Value { exits: value.exits, .. };
        }
        // A physical projection consumes just the selected part of a fresh
        // record. A local projection must still track its parent until bound.
        if m.dispatchSignature(id) == 0 && !storage::isShared(m.types, m.typeOf(n.a)) {
            let symbol = m.projection(n.b).field;
            if value.origin == 0 && value.fact != none && value.fact != spent {
                // A checked result can own a snapshot and lend another
                // field. Projecting just the snapshot discards the views.
                if loans < self_.loans.len && value.fact == deep && lends_to != 0 &&
                    !lends(self_, m, n.ty) && !openType(self_, m, n.ty) &&
                    owns(self_, m, n.ty) && projectedCall(m, id) {
                    var temporary = true;
                    for loan in self_.loans[loans..] {
                        if loan.holder != lends_to { temporary = false; break; }
                    }
                    if temporary { giveBackLoans(self_, loans, LoanEnd.block_end); }
                }
                return Value { fact: field(self_, value.fact, symbol), exits: value.exits, .. };
            }
        }
        return Value { origin: value.origin, exits: value.exits, .. };
    },
    array => {
        var elements_deep = true;
        var exits = false;
        var first_shared: u32 = 0;
        for child in m.children(id) {
            let fact, ended = literalPart(self_, m, child, [], false, 0, brief);
            exits = exits || ended;
            let child_deep = fact == deep || ownedAs(self_, m, fact, m.typeOf(child), 0);
            if !child_deep && first_shared == 0 { first_shared = child; }
            elements_deep = elements_deep && child_deep;
        }
        let fact = freshContainer(self_, m, n.ty, elements_deep);
        let wsite: u32 = if fact == shell { first_shared } else { 0 };
        return Value { fact: fact, exits: exits, weakened_site: wsite, .. };
    },
    product => {
        // A tuple nothing else holds: every part that can hold an array
        // is fresh or moved in.
        var parts_deep = true;
        var exits = false;
        let leaving = id == self_.result_node;
        let holder = viewHolder(self_, m, n.ty, lends_to);
        for child, index in m.children(id) {
            var target: u32 = 0;
            if unpack != 0 && index < m.patternChildren(unpack).len {
                let part = m.pattern(m.patternChildren(unpack)[index]);
                if part.tag == core::PatternTag.bind { target = part.a; }
            }
            let fact, ended = literalPart(self_, m, child, m.children(id)[index + 1..], leaving, holder, brief, target);
            exits = exits || ended;
            parts_deep = parts_deep && fact != once && ownedAs(self_, m, fact, m.typeOf(child), 0);
        }
        var fact: Fact = none;
        if parts_deep { fact = deep; }
        return Value { fact: fact, exits: exits, .. };
    },
    record => { return recordLiteral(self_, m, id, lends_to, brief); },
    construct => {
        if id == self_.result_node { self_.result_node = n.b; }
        let literal = n.b != 0 && m.node(n.b).tag == core::Tag.record;
        let holder = viewHolder(self_, m, n.ty, lends_to);
        let held, exits = literalPart(self_, m, n.b, [], false, holder, brief);
        var fact: Fact = none;
        if literal { fact = held; }
        // A constructor holds what its payload does: nothing without one,
        // and a payload nothing else holds stays that way inside it.
        if n.b == 0 || ownedAs(self_, m, held, m.typeOf(n.b), 0) { fact = deep; }
        return Value { fact: fact, exits: exits, .. };
    },
    staging => {
        if n.c == squid_check_typed_staging::opCode(squid_check_typed_staging::Op.read_input) || n.c == squid_check_typed_staging::opCode(squid_check_typed_staging::Op.evaluate) {
            let input = visit(self_, m, n.a);
            return Value { fact: deep, exits: input.exits, .. };
        }
        let exits = visitChildren(self_, m, id);
        return Value { exits: exits, .. };
    },
    array_op => { return arrayOp(self_, m, id, false, brief, lends_to); },
    storage => { return storageOp(self_, m, id, false, brief, lends_to); },
    call, apply => {
        if tag == core::Tag.call && m.call(id).own != 0 {
            let target = m.call(id).target;
            let call_binding = bindingIndex(self_, target);
            let exits, weakened, result_shell_slot, weakened_site = ownArguments(self_, m, m.call(id).arguments, m.call(id).own, n.ty, call_binding, m.call(id).callee_type, lends_to, brief, true);
            if !self_.dry && self_.probing == 0 && call_binding != 0 { noteLent(self_, m, id, call_binding, m.call(id).arguments.len); }
            // Every return of the callee gave a value nothing else holds, unless
            // the instantiated result is a shared handle or borrowing view/closure.
            var fact: Fact = deep;
            var slot: i8 = -1;
            if isNonUniqueStorage(m, n.ty) || (!owns(self_, m, n.ty) && lends(self_, m, n.ty)) { fact = none; }
            else if weakened {
                if result_shell_slot >= 0 { fact = none; slot = result_shell_slot; }
                else if result_shell_slot == -1 { fact = shell; }
                else if call_binding != 0 {
                    reader(self_, m, call_binding);
                    fact = loanFact(self_, m, declaredResult(self_, m, call_binding));
                } else { fact = none; }
            }
            return Value { fact: fact, exits: exits, shell_slot: slot, weakened_site: weakened_site, .. };
        }
        if tag == core::Tag.apply {
            // `f a b` and `a.f b` reach a function through its value: a
            // chain of applications, one argument each. Its type says which
            // parameters it takes over.
            var arguments: u32[32] = [0; 32];
            var count: i64 = 0;
            var callee = id;
            while count < 32 && m.node(callee).tag == core::Tag.apply {
                arguments[count] = m.node(callee).b;
                count += 1;
                callee = m.node(callee).a;
            }
            let member = m.node(callee).tag == core::Tag.project && m.dispatchSignature(callee) != 0;
            var taking: u64 = 0;
            if m.node(callee).tag != core::Tag.apply {
                if member {
                    // The member the value's type selects says it itself; the
                    // signature the checker wrote for the use need not.
                    let named = calleeBinding(self_, m, callee);
                    checkCallbackResult(self_, m, id, named, m.dispatchSignature(callee));
                    taking = memberTaking(self_, m, named, m.dispatchSignature(callee));
                } else {
                    taking = typeTaking(m, m.typeOf(callee));
                }
            }
            let mask = taking as! u32;
            // The value of `value.member` is the first argument.
            if mask != 0 && member && count < 32 {
                arguments[count] = m.node(callee).a;
                count += 1;
            }
            // More arguments than the member needs go to the function that it
            // returns, which gives a value of the caller's too.
            if mask != 0 && (count == (taking >> 32) as i64 || (member && count > (taking >> 32) as i64)) {
                for at in 0..count / 2 {
                    let other = arguments[count - 1 - at];
                    arguments[count - 1 - at] = arguments[at];
                    arguments[at] = other;
                }
                var exits = false;
                if !member {
                    self_.heads[callee] = true;
                    let held = visit(self_, m, callee);
                    exits = held.exits;
                }
                let call_binding = calleeBinding(self_, m, callee);
                let call_exits, weakened, result_shell_slot, weakened_site = ownArguments(self_, m, arguments[..count], mask, n.ty, call_binding, calleeType(m, callee), lends_to, brief);
                exits = call_exits || exits;
                if !self_.dry && self_.probing == 0 && call_binding != 0 { noteLent(self_, m, id, call_binding, count); }
                // Every return of the callee gave a value nothing else holds, unless
                // the instantiated result is a shared handle or borrowing view/closure.
                var fact: Fact = deep;
                var slot: i8 = -1;
                if isNonUniqueStorage(m, n.ty) || (!owns(self_, m, n.ty) && lends(self_, m, n.ty)) { fact = none; }
                else if weakened {
                    if result_shell_slot >= 0 { fact = none; slot = result_shell_slot; }
                    else if result_shell_slot == -1 { fact = shell; }
                    else if call_binding != 0 {
                        reader(self_, m, call_binding);
                        fact = loanFact(self_, m, declaredResult(self_, m, call_binding));
                    } else { fact = none; }
                }
                return Value { fact: fact, exits: exits, shell_slot: slot, weakened_site: weakened_site, .. };
            }
            // Given a parameter it takes over but not all its arguments, the
            // function would hold the argument for any number of calls.
            if mask != 0 && count < (taking >> 32) as i64 && count < 32 && mask & (((1 as u32) << (count as! u32)) - 1) != 0 && !self_.inner[id] {
                reject(self_, m, id, core::Code.own_function_value);
            }
        }
        // A call only borrows its arguments, and the arrays its result
        // owns are the caller's alone. A part of the result that borrows
        // (a view, a function) may hold the arguments, so then they are
        // shared from here on.
        var head = id;
        var count: i64 = 0;
        while m.node(head).tag == core::Tag.apply { head = m.node(head).a; count += 1; if m.node(head).tag == core::Tag.apply { self_.inner[head] = true; } }
        if tag == core::Tag.apply { self_.heads[head] = true; }
        if tag == core::Tag.apply && self_.inner[id] {
            // Part of a longer application whose callee is not known: the
            // arguments are shared, as phase 1 had it.
            let exits = visitChildren(self_, m, id);
            return Value { exits: exits, .. };
        }
        let keeper = m.node(head).tag == core::Tag.constructor_function || m.node(head).tag == core::Tag.primitive_function || m.node(head).tag == core::Tag.operation_value;
        if tag == core::Tag.apply && keeper && !self_.inner[id] {
            // A constructor or an effect operation given only some of its
            // arguments is a function that keeps the others.
            if m.types.node(n.ty).tag == types::Tag.function { keeperValue(self_, m, head, m.typeOf(head)); }
            if m.node(head).tag == core::Tag.operation_value {
                // The handler may keep what the operation is given, and
                // what it resumes with is still its own.
                var exits = false;
                var cursor = id;
                while m.node(cursor).tag == core::Tag.apply {
                    let child = m.node(cursor).b;
                    let value = visit(self_, m, child);
                    let given = taken(self_, m, child, value);
                    if !keeping(self_) && ((owns(self_, m, m.typeOf(child)) && !ownedAs(self_, m, given, m.typeOf(child), 0)) || lentHolder(self_, m, child)) { reject(self_, m, child, core::Code.kept_value); }
                    if lends(self_, m, m.typeOf(child)) {
                        keepForGood(self_, value.origin);
                        keepSources(self_, m, child, false, Keeps.operation);
                    }
                    escape(self_, value);
                    exits = exits || value.exits;
                    cursor = m.node(cursor).a;
                }
                let result_fact: Fact = if m.types.node(n.ty).tag != types::Tag.function && !lends(self_, m, n.ty) && !storage::isShared(m.types, n.ty) { deep } else { none };
                return Value { fact: result_fact, exits: exits, .. };
            }
        }
        var binding: u32 = 0;
        var used_at: u32 = 0;
        if tag == core::Tag.call {
            let target = m.call(id).target;
            binding = bindingIndex(self_, target);
            count = m.call(id).arguments.len;
            used_at = m.call(id).callee_type;
        } else {
            binding = calleeBinding(self_, m, head);
            if binding != 0 && m.node(head).tag == core::Tag.project { count += 1; }
            used_at = calleeType(m, head);
            if used_at == 0 { used_at = m.typeOf(head); }
        }
        let declared = if binding != 0 { m.bindings[binding].ty } else { fieldType(m, head) };
        // A generic function that returns what it was lent, called in
        // full where that holds an array: the result shares the arguments,
        // as `grid[0]` shares `grid`.
        // A call given a `lent` function is as little to be relied on as
        // the function: it shares its arguments and its result is not
        // unique.
        if !self_.dry && binding != 0 && m.types.node(n.ty).tag == types::Tag.function && (self_.hidden_inputs.len != 0 || finalOwns(self_, m, n.ty)) && !pushSource(self_, m, n.ty) {
            checkPartialFactory(self_, m, id, binding, used_at, count);
        }
        if binding != 0 && m.types.node(plainType(m, n.ty)).tag == types::Tag.function && !pushSource(self_, m, n.ty) { checkKeeperValue(self_, m, id, binding, used_at, count); }
        if !self_.dry && self_.probing == 0 && binding != 0 { noteLent(self_, m, id, binding, count); }
        let lent_given = lentArgument(self_, m, id);
        var loan = deep;
        if !lent_given && trusted(self_, m, binding) {
            let at_call = callLoan(self_, m, binding, used_at);
            if count >= self_.reader_arity[binding] as i64 { loan = at_call; }
            // `first rows` gives what a member selected in `first` does.
            // This also applies to an owned container of borrowed rows.
            if loan != deep && tag == core::Tag.call && givesPartLater(self_, m, id) && givesOwn(self_, m, id, n.ty, true) { loan = deep; }
        }
        if tag == core::Tag.apply { memberValue(self_, m, id, head); readerValue(self_, m, id, head, binding); }
        if tag == core::Tag.apply && binding == 0 && !self_.inner[id] && selectedByCaller(m, head) && !givesOwn(self_, m, id, n.ty, false) { loan = none; }
        let shared_items = loan == shell;
        if shared_items && tag == core::Tag.apply { self_.lent_arguments[head] = true; }
        if loan == none {
            if !lent_given && count == 2 && binding != 0 && m.binding(binding).capability_parameters.direct_op == squid_check_capability_flow::direct_read {
                let base, index = rowRead(self_, m, id);
                if base != 0 {
                    let source = visit(self_, m, base);
                    let pos = visitEscaping(self_, m, index);
                    return readRow(self_, m, base, n.ty, source, source.exits || pos.exits);
                }
            }
            var shared = Value { .. };
            if tag == core::Tag.call {
                for child in m.call(id).arguments { let value = visit(self_, m, child); sharedWith(self_, shared, value); }
            } else {
                // The applications run outermost first here; which argument
                // the result is taken to alias does not matter.
                var cursor = id;
                while m.node(cursor).tag == core::Tag.apply {
                    let value = visit(self_, m, m.node(cursor).b);
                    sharedWith(self_, shared, value);
                    cursor = m.node(cursor).a;
                }
                if m.node(head).tag == core::Tag.project { let value = visit(self_, m, m.node(head).a); sharedWith(self_, shared, value); }
            }
            return shared;
        }
        // Whether the callee's result is the caller's alone: every
        // function's is, except an entry function's. A constructor keeps
        // its argument, and so may a primitive.
        let head_tag = m.node(head).tag;
        var unresolved = false;
        var known = !lent_given && trusted(self_, m, binding);
        // A `lent` function (and an entry called like any function) may
        // return what it was lent but keeps nothing: `kept_value` holds in
        // it too. With all its arguments, its result holds them as a
        // result with a part that borrows does, and is never unique.
        var returns_lent = false;
        if !known && !lent_given && tag == core::Tag.call && binding != 0 && m.bindings[binding].kind != iface::Kind.local && m.bindings[binding].kind != iface::Kind.parameter {
            known = true;
            returns_lent = true;
        }
        // A `lent` or entry function given only some of its arguments is
        // a function value too.
        if !known && !lent_given && tag == core::Tag.apply && head_tag == core::Tag.reference && binding != 0 && m.bindings[binding].kind != iface::Kind.local && m.bindings[binding].kind != iface::Kind.parameter && !self_.inner[id] && finalOwns(self_, m, n.ty) {
            reject(self_, m, id, core::Code.lent_result_value);
        }
        if !known && !lent_given && tag == core::Tag.apply {
            // Every function value obeys the result rule: a closure, a
            // local or a parameter that holds one, a record's field, what
            // a call or a choice gave.
            // Not where the result has a part that borrows: a `lent`
            // function may stand for such a function value.
            let plain = !lends(self_, m, n.ty);
            if head_tag == core::Tag.closure { known = true; }
            if plain && (head_tag == core::Tag.call || head_tag == core::Tag.if_value || head_tag == core::Tag.match_ || head_tag == core::Tag.block_) { known = true; }
            if plain && head_tag == core::Tag.project && m.dispatchSignature(head) == 0 { known = true; }
            // A field of a record whose type is not known yet holds a
            // function value like any other. What it returns is not known
            // either, so it may borrow the arguments (`unresolved`).
            if plain && head_tag == core::Tag.project && m.dispatchSignature(head) != 0 && binding == 0 { known = true; unresolved = true; }
            if head_tag == core::Tag.reference && binding != 0 {
                let kind = m.bindings[binding].kind;
                if plain && (kind == iface::Kind.local || kind == iface::Kind.parameter) { known = true; }
                if kind == iface::Kind.local {
                    let made = m.bindings[binding].initializer;
                    if made != 0 && made < m.nodes.len && m.node(made).tag == core::Tag.closure { known = true; }
                }
            }
        }
        if known {
            // With all its arguments the call only borrows them. A part
            // of the result that borrows (a function, when arguments are
            // still missing) may hold them, so then they are shared.
            let capture_mark = self_.loans.len;
            var checking_items = false;
            var fresh_items = false;
            if !self_.dry && shared_items && self_.array_step == 0 && count == 1 {
                var producer = n.b;
                if tag == core::Tag.call { producer = m.call(id).arguments[0]; }
                if producer != 0 && collectsOnce(self_, m, binding, n.ty, m.typeOf(producer)) {
                    if m.node(producer).tag == core::Tag.closure && m.node(producer).b != 0 {
                        self_.array_step = m.closure(producer).parameter.binding;
                        checking_items = true;
                    } else {
                        fresh_items = namedProducer(self_, m, producer);
                    }
                }
            }
            let kept_views = keptViews(self_, m, binding, used_at, declared, count, binding == 0 || m.bindings[binding].kind == iface::Kind.local || m.bindings[binding].kind == iface::Kind.parameter);
            let reader_result = binding != 0 && self_.reader_state[binding] == 2 &&
                count >= self_.reader_arity[binding] as i64 && openType(self_, m, n.ty);
            let holder = shared_items || lends(self_, m, n.ty) || (unresolved && openType(self_, m, n.ty)) || (returns_lent && (holds(self_, m, n.ty) || openType(self_, m, n.ty)));
            var non_esc: u32 = 0;
            if holder && !unresolved && !shared_items { non_esc = nonEscaping(self_, m, binding, count); }
            var exits = false;
            let base = self_.captured.len;
            let ends = self_.briefs.len;
            let held_base = self_.arguments_held.len;
            let place_base = self_.argument_places.len;
            var partial = false;
            if tag == core::Tag.call {
                for child, pos in m.call(id).arguments {
                    let retained = reader_result && borrowVariable(m, m.typeOf(child)) && borrowedResult(m, binding, pos);
                    let arg_holder = retained || (holder && !(pos < 32 && ((non_esc >> (pos as! u32)) & 1) != 0));
                    let value = lendTo(self_, m, child, arg_holder, lends_to, brief, kept_views, pos);
                    exits = exits || value.exits;
                }
            } else {
                var arguments: u32[32] = [0; 32];
                var given: i64 = 0;
                var cursor = id;
                while given < 32 && m.node(cursor).tag == core::Tag.apply {
                    arguments[given] = m.node(cursor).b;
                    given += 1;
                    cursor = m.node(cursor).a;
                }
                if cursor != head {
                    // Too long to read as one call.
                    self_.captured.resize(base);
                    self_.briefs.resize(ends);
                    self_.arguments_held.resize(held_base);
                    self_.argument_places.resize(place_base);
                    let all = visitChildren(self_, m, id);
                    return Value { exits: all, .. };
                }
                // The value of `value.member` is the first argument.
                var callee = Value { .. };
                if head_tag == core::Tag.project {
                    let recv_holder = holder && (non_esc & 1) == 0;
                    callee = lendTo(self_, m, m.node(head).a, recv_holder, lends_to, brief, kept_views, 0);
                } else {
                    callee = lend(self_, m, head, holder, lends_to, brief);
                    // `let p = expose secret`, then `p keep`: `p` holds the array.
                    if kept_views.given && kept_views.by != Keeps.nothing { keepSources(self_, m, head, true, kept_views.by); }
                }
                partial = callee.fact == once && m.types.node(n.ty).tag == types::Tag.function && !pushSource(self_, m, n.ty);
                exits = callee.exits;
                var arg_offset: i64 = 0;
                if head_tag == core::Tag.project { arg_offset = 1; }
                for back in 0..given {
                    let arg_node = arguments[given - 1 - back];
                    let pos = arg_offset + back;
                    let retained = reader_result && borrowVariable(m, m.typeOf(arg_node)) && borrowedResult(m, binding, pos);
                    let arg_holder = retained || (holder && !(pos < 32 && ((non_esc >> (pos as! u32)) & 1) != 0));
                    let value = lendTo(self_, m, arg_node, arg_holder, lends_to, brief, kept_views, pos);
                    exits = exits || value.exits;
                }
            }
            self_.arguments_held.resize(held_base);
            self_.argument_places.resize(place_base);
            giveBack(self_, base, ends);
            if !holder {
                endBriefs(self_, ends);
                // A name read for the last time by this call, which kept
                // nothing, gives back what it borrowed.
                if !self_.dry && self_.statement_mark >= 0 && self_.loops.len == self_.statement_loops && self_.function_roots.len == self_.statement_roots && self_.tentative == self_.statement_tentative { giveBackLoans(self_, self_.statement_mark, LoanEnd.last_read); }
            }
            var fact: Fact = none;
            // (a result of a type that is not known yet is its caller's too)
            if !returns_lent && (owns(self_, m, n.ty) || openType(self_, m, n.ty)) { fact = deep; }
            if fresh_items || (checking_items && self_.array_step != 0) {
                self_.array_step = 0;
                if !lends(self_, m, n.ty) && !openType(self_, m, n.ty) {
                    giveBackLoans(self_, capture_mark, LoanEnd.block_end);
                }
                return Value { fact: deep, exits: exits, .. };
            }
            if shared_items { return Value { fact: shell, exits: exits, weakened_site: id, .. }; }
            if partial { fact = once; }
            return Value { fact: fact, exits: exits, .. };
        }
        let exits = visitChildren(self_, m, id);
        if !self_.dry {
            // Its result may hold what it was lent, so that is shared by now.
            let is_value = binding == 0 || m.bindings[binding].kind == iface::Kind.local || m.bindings[binding].kind == iface::Kind.parameter;
            let kept = keptViews(self_, m, binding, used_at, declared, count, is_value);
            if tag == core::Tag.call {
                for child, position in m.call(id).arguments { keepArgument(self_, m, child, kept, position); }
            } else {
                var cursor = id;
                var position = count;
                while m.node(cursor).tag == core::Tag.apply {
                    position -= 1;
                    keepArgument(self_, m, m.node(cursor).b, kept, position);
                    cursor = m.node(cursor).a;
                }
                if m.node(cursor).tag == core::Tag.project && m.dispatchSignature(cursor) != 0 { keepArgument(self_, m, m.node(cursor).a, kept, 0); }
                else if kept.given && kept.by != Keeps.nothing { keepSources(self_, m, cursor, true, kept.by); }
            }
        }
        return Value { exits: exits, .. };
    },
    scalar, logical => {
        let primitive_result = n.ty != 0 && n.ty <= types::never;
        let holder = !primitive_result && lends(self_, m, n.ty);
        let base = self_.captured.len;
        let ends = self_.briefs.len;
        let held_base = self_.arguments_held.len;
        let place_base = self_.argument_places.len;
        var exits = false;
        if n.a != 0 {
            let value = lend(self_, m, n.a, holder, lends_to, brief);
            exits = exits || value.exits;
        }
        // `and` and `or` may skip their right side.
        if tag == core::Tag.logical { self_.straight = self_.part_updates.len; }
        if n.b != 0 {
            let value = lend(self_, m, n.b, holder, lends_to, brief);
            exits = exits || value.exits;
        }
        if tag == core::Tag.logical { self_.straight = self_.part_updates.len; }
        if self_.arguments_held.len != held_base { self_.arguments_held.resize(held_base); }
        if self_.argument_places.len != place_base { self_.argument_places.resize(place_base); }
        if self_.captured.len != base { giveBack(self_, base); }
        if !holder {
            if self_.briefs.len != ends { endBriefs(self_, ends); }
            if !self_.dry && self_.loans.len != 0 && self_.statement_mark >= 0 && self_.loops.len == self_.statement_loops && self_.function_roots.len == self_.statement_roots && self_.tentative == self_.statement_tentative { giveBackLoans(self_, self_.statement_mark, LoanEnd.last_read); }
        }
        var fact: Fact = none;
        if !primitive_result && (owns(self_, m, n.ty) || openType(self_, m, n.ty)) { fact = deep; }
        return Value { fact: fact, exits: exits, .. };
    },
    associated, result_associated => {
        // Deferred polymorphic associated dispatch (`+`, `@type.call`, `@type.result`)
        // borrows its operands rather than escaping them. When the result type is still
        // open, conservatively treat it as a potential holder (matching unresolved
        // `Tag.project`) so loans stay live until last use, while concrete non-borrowing
        // results (e.g. `F32`, `Bool`) end temporary briefs and loans immediately.
        let primitive_result = n.ty != 0 && n.ty <= types::never;
        let holder = !primitive_result && (lends(self_, m, n.ty) || openType(self_, m, n.ty));
        let base = self_.captured.len;
        let ends = self_.briefs.len;
        let held_base = self_.arguments_held.len;
        let place_base = self_.argument_places.len;
        var exits = false;
        if !primitive_result && !givesOwn(self_, m, id, n.ty, false) {
            var shared = Value { .. };
            sharedWith(self_, shared, visit(self_, m, n.a));
            if tag == core::Tag.associated && n.b != 0 { sharedWith(self_, shared, visit(self_, m, n.b)); }
            return shared;
        }
        if n.a != 0 {
            let value = lend(self_, m, n.a, holder, lends_to, brief);
            exits = exits || value.exits;
        }
        if tag == core::Tag.associated && n.b != 0 {
            let value = lend(self_, m, n.b, holder, lends_to, brief);
            exits = exits || value.exits;
        }
        if self_.arguments_held.len != held_base { self_.arguments_held.resize(held_base); }
        if self_.argument_places.len != place_base { self_.argument_places.resize(place_base); }
        if self_.captured.len != base { giveBack(self_, base); }
        if !holder {
            if self_.briefs.len != ends { endBriefs(self_, ends); }
            if !self_.dry && self_.loans.len != 0 && self_.statement_mark >= 0 && self_.loops.len == self_.statement_loops && self_.function_roots.len == self_.statement_roots && self_.tentative == self_.statement_tentative { giveBackLoans(self_, self_.statement_mark, LoanEnd.last_read); }
        }
        var fact: Fact = none;
        if !primitive_result && (owns(self_, m, n.ty) || openType(self_, m, n.ty)) { fact = deep; }
        return Value { fact: fact, exits: exits, .. };
    },
    _ => {
        let exits = visitChildren(self_, m, id);
        return Value { exits: exits, .. };
    },
    }
}

// Whether `binding` is a named function of a module without stores: its
// result is the caller's alone, and it keeps nothing it is lent.
fn trusted(self_: const Analyzer&, m: const Module&, binding: u32) -> bool {
    var current = binding;
    for step in 0..8 {
        if current == 0 || current >= m.bindings.len { return false; }
        if m.bindings[current].capability_parameters.owned_results || self_.member_kind[current] != 0 { return true; }
        current = aliased(self_, m, current);
        if current == 0 { return false; }
    }
    return false;
}
// The function a constant such as `const replace = array.replace` names,
// or 0 when the constant is anything else.
fn aliased(self_: const Analyzer&, m: const Module&, binding: u32) -> u32 {
    let alias = m.bindings[binding];
    if alias.kind != iface::Kind.global { return 0; }
    var made = alias.initializer;
    let body = alias.body_id;
    if made == 0 && body != 0 && body < m.bodies.len && !m.bodies[body].is_function { made = m.bodies[body].root; }
    if made != 0 && made < m.nodes.len && m.node(made).tag == core::Tag.return_ { made = m.node(made).a; }
    if made == 0 || made >= m.nodes.len || m.node(made).tag != core::Tag.reference { return 0; }
    return bindingIndex(self_, m.reference(made));
}
// Whether the storage `node` names is a local's own: nothing else holds
// it, so writing it in place is the local's business alone.
fn paramBitOfBinding(pbindings: const u32[:], binding: u32) -> u32 {
    for pb, pos in pbindings {
        if pb == binding { return (1 as u32) << (pos as! u32); }
    }
    return 0;
}
fn paramBitOfRef(m: const Module&, node: u32, pbindings: const u32[:]) -> u32 {
    if node == 0 || node >= m.nodes.len || m.node(node).tag != core::Tag.reference { return 0; }
    let target = m.reference(node);
    if target.unit != 0 && target.unit != m.unit { return 0; }
    return paramBitOfBinding(pbindings, target.binding);
}
fn arrowsHaveNoConcreteEffects(m: const Module&, fn_ty: u32, count: i64, closed: bool = false) -> bool {
    var cur = fn_ty;
    for _ in 0..count {
        var steps: i64 = 0;
        while steps < 8 && cur != 0 && cur < m.types.nodes.len && m.types.node(cur).tag == types::Tag.usage {
            cur = m.types.node(cur).a;
            steps += 1;
        }
        if cur == 0 || cur >= m.types.nodes.len { return false; }
        let tn = m.types.node(cur);
        if tn.tag != types::Tag.function { return false; }
        if tn.c != 0 {
            if tn.c >= m.types.effects.rows.len { return false; }
            let row = m.types.effects.rows[tn.c];
            if row.labels.len != 0 || (closed && row.tail != effects::Tail.closed) { return false; }
        }
        cur = tn.b;
    }
    return true;
}
fn callDownwardSafe(self_: Analyzer&, m: const Module&, call_id: u32, callee: u32, fn_ty: u32, recv: u32, args: const u32[:]) -> bool {
    if callee == 0 || callee >= m.bindings.len { return false; }
    let ckind = m.bindings[callee].kind;
    if ckind != iface::Kind.global && ckind != iface::Kind.external { return false; }
    let res_ty = m.typeOf(call_id);
    if holds(self_, m, res_ty) || lends(self_, m, res_ty) || openType(self_, m, res_ty) { return false; }
    var arity = args.len;
    if recv != 0 { arity += 1; }
    if !arrowsHaveNoConcreteEffects(m, fn_ty, arity) { return false; }
    if recv != 0 && m.node(recv).tag != core::Tag.closure {
        let rty = m.typeOf(recv);
        if owns(self_, m, rty) || calls(self_, m, rty) || openType(self_, m, rty) { return false; }
    }
    for arg in args {
        if m.node(arg).tag == core::Tag.closure { continue; }
        let aty = m.typeOf(arg);
        if owns(self_, m, aty) || calls(self_, m, aty) || openType(self_, m, aty) { return false; }
    }
    return true;
}
// Whether a function used at type `used_at`, given `count` arguments, can
// perform an effect whose handler may keep a view, now or when its result is
// called. The type of the use can list every effect of the place around the
// call, so the function's own type `declared` says which of them are its own.
// What that type leaves open comes from a function or a cursor among the
// arguments, or from the function itself where that is a `value`.
enum Keeps {
    nothing,
    // Only an effect that this function's caller chose may keep one.
    unknown,
    operation
}
struct KeptViews {
    by: Keeps = Keeps.nothing,
    // A function among the arguments keeps them, and takes views. The callee
    // may give it views of any other argument: `secret.expose keep`.
    given: bool = false,
    // The arguments, by position, whose type the callee leaves open while it
    // gives views to an effect of its own. Only its caller sees whether such an
    // argument is an array or already a view.
    unseen: u32 = 0
}
fn keptViews(self_: Analyzer&, m: const Module&, binding: u32, used_at: u32, declared: u32, count: i64, value: bool) -> KeptViews {
    if resolvesOperation(self_, m, binding) { return KeptViews { by: Keeps.operation, .. }; }
    var cur = plainType(m, used_at);
    var own = plainType(m, declared);
    var source = false;
    var given = false;
    var by = Keeps.nothing;
    var unseen: u32 = 0;
    var own_keeps = false;
    var at: i64 = 0;
    while cur != 0 && m.types.node(cur).tag == types::Tag.function {
        let n = m.types.node(cur);
        let known = own != 0 && m.types.node(own).tag == types::Tag.function;
        if at < count {
            if value || !known { source = source || givesView(self_, m, n.a); }
            if known {
                source = source || takesView(self_, m, m.types.node(own).a, n.a);
                given = given || callsWithView(self_, m, m.types.node(own).a, n.a);
                let written = m.types.node(own).a;
                if at < 32 && openType(self_, m, written) && !owns(self_, m, written) { unseen |= (1 as u32) << (at as! u32); }
            }
        }
        var own_row = effects::Row {};
        var open = source;
        if known {
            own_row = m.types.effects.rows[m.types.node(own).c];
            match own_row.tail { closed => { open = false; }, _ => {}, }
            own = plainType(m, m.types.node(own).b);
        } else { own = 0; }
        let row = m.types.effects.rows[n.c];
        if open && by == Keeps.nothing && choosable(self_, m, row.tail) { by = Keeps.unknown; }
        for label in m.types.effects.labels[row.labels.start..row.labels.start + row.labels.len] {
            // Few operations keep views, and a long row is searched for each that does.
            if !operationKeepsViews(self_, m, label) { continue; }
            let performed = performs(m, own_row, label);
            if !(open || performed) { continue; }
            by = Keeps.operation;
            own_keeps = own_keeps || performed;
        }
        cur = plainType(m, n.b);
        at += 1;
    }
    if own != 0 && at >= count && calls(self_, m, own) && holdsKeeper(self_, m, own) { by = Keeps.operation; }
    return KeptViews { by: by, given: given, unseen: if own_keeps { unseen } else { 0 } };
}
// One way a name gets its value: from the expression `node`, or from the name
// `binding`. `views` is for a name that is a view of what `node` holds, such as
// the rest in a pattern of a collection.
struct Feed {
    next: u32 = 0,
    node: u32 = 0,
    binding: u32 = 0,
    views: bool = false
}
fn addFeed(self_: Analyzer&, name: u32, node: u32, binding: u32, views: bool) {
    if name == 0 || name >= self_.feed_heads.len || (node == 0 && binding == 0) { return; }
    self_.feeds.push(Feed { next: self_.feed_heads[name], node: node, binding: binding, views: views });
    self_.feed_heads[name] = (self_.feeds.len - 1) as! u32;
}
recursive fn feedPattern(self_: Analyzer&, m: const Module&, pattern: u32, node: u32, views: bool) {
    if pattern == 0 || pattern >= m.patterns.len || node == 0 { return; }
    let shape = m.pattern(pattern);
    match shape.tag {
        bind => { addFeed(self_, shape.a, node, 0, views); },
        product => {
            let parts = m.patternChildren(pattern);
            let written = m.node(node).tag == core::Tag.product && m.children(node).len == parts.len;
            for part, at in parts { feedPattern(self_, m, part, if written { m.children(node)[at] } else { node }, views); }
        },
        constructor, record_payload => { feedPattern(self_, m, shape.b, node, views); },
        collection => {
            for part, at in m.patternChildren(pattern) { feedPattern(self_, m, part, node, views || (shape.c != 0 && (at as u32) + 1 == shape.c)); }
        },
        _ => {},
    }
}
fn feedCarries(self_: Analyzer&, carries: const LoopCarry[:]) {
    for carry in carries {
        for name in [carry.iteration, carry.outgoing] {
            addFeed(self_, name, 0, carry.incoming, false);
            addFeed(self_, name, 0, carry.backedge, false);
        }
    }
}
// `step` runs for every item of a stream made of `sources`. It gets its state
// back, and an item that comes out of the stream.
fn feedStep(self_: Analyzer&, m: const Module&, step: u32, sources: const u32[:], views: bool) {
    if m.node(step).tag != core::Tag.closure { return; }
    var inner = m.closure(step).body;
    if m.node(inner).tag == core::Tag.return_ { inner = m.node(inner).a; }
    if m.node(inner).tag != core::Tag.closure { return; }
    let item = m.closure(inner).parameter.binding;
    for name in [m.closure(step).parameter.binding, item] {
        if name < self_.taken_over.len { self_.taken_over[name] = true; }
    }
    for source in sources { addFeed(self_, item, source, 0, views); }
}
fn findFeeds(self_: Analyzer&, m: const Module&) {
    self_.feed_heads.resize(m.bindings.len, 0);
    self_.lenders.resize(m.bindings.len, 0);
    self_.feeds.push(Feed { .. });
    for body, index in m.bodies {
        if index == 0 || !body.is_function { continue; }
        for parameter in m.bodyParameters(body) {
            if parameter.binding < self_.lenders.len { self_.lenders[parameter.binding] = m.bindings[body.binding].scheme.root; }
        }
    }
    for merge in m.merges {
        addFeed(self_, merge.result, 0, merge.then_binding, false);
        addFeed(self_, merge.result, 0, merge.else_binding, false);
    }
    for n, at in m.nodes {
        let id = at as! u32;
        match n.tag {
            bind => {
                addFeed(self_, n.a, n.b, 0, false);
                if n.c >= 2 { addFeed(self_, n.c - 2, n.b, 0, false); }
            },
            pattern_bind => { feedPattern(self_, m, n.a, n.b, false); },
            match_ => {
                let inputs = m.matchInputs(id);
                for case_ in m.matchArms(id) {
                    for row in m.armRows(case_) {
                        for pattern, column in m.rowPatterns(row) {
                            if column < inputs.len { feedPattern(self_, m, pattern, inputs[column], false); }
                        }
                    }
                }
            },
            loop_ => {
                let info = m.loopInfo(id);
                feedPattern(self_, m, info.pattern, info.first, false);
                feedCarries(self_, m.loopCarries(id));
            },
            comptime_for => {
                let start = m.extra[n.c];
                feedCarries(self_, m.loop_carries[start..start + m.extra[n.c + 1]]);
            },
            break_ => {
                if m.node(n.a).tag != core::Tag.loop_ { continue; }
                let carries = m.loopCarries(n.a);
                for value, position in m.breakValues(id) {
                    if position < carries.len { addFeed(self_, carries[position].outgoing, value, 0, false); }
                }
            },
            spark => {
                let info = m.sparkInfo(id);
                feedPattern(self_, m, info.pattern, info.source, false);
            },
            effect_provider => {
                // What an operation is given is the handler's own.
                var handler = n.b;
                while m.node(handler).tag == core::Tag.closure {
                    let given = m.closure(handler).parameter.binding;
                    if given < self_.taken_over.len { self_.taken_over[given] = true; }
                    handler = m.closure(handler).body;
                    if m.node(handler).tag == core::Tag.return_ { handler = m.node(handler).a; }
                }
            },
            closure => {
                let parameter = m.closure(id).parameter.binding;
                if parameter < self_.lenders.len { self_.lenders[parameter] = n.ty; }
            },
            apply => { if pushSource(self_, m, m.typeOf(n.a)) { feedStep(self_, m, n.b, [n.a], false); } },
            call => {
                // The stream is what the call gives with the arguments before.
                let arguments = m.call(id).arguments;
                var rest = plainType(m, m.call(id).callee_type);
                for argument, at in arguments {
                    if rest == 0 || m.types.node(rest).tag != types::Tag.function { break; }
                    if pushSource(self_, m, rest) { feedStep(self_, m, argument, arguments[..at], true); break; }
                    rest = plainType(m, m.types.node(rest).b);
                }
            },
            update => {
                let info = m.updateInfo(id);
                addFeed(self_, info.self_binding, info.root, 0, false);
            },
            _ => {},
        }
    }
}
// A value that a kept view may come out of. `stored` says that the view is of
// an array that the value itself owns, and not one it was only made with.
struct Kept {
    node: u32 = 0,
    binding: u32 = 0,
    stored: bool = false
}
// Whether a value of type `ty` can lead to the kept view.
fn leadsToView(self_: Analyzer&, m: const Module&, ty: u32, stored: bool) -> bool {
    return ty == 0 || lends(self_, m, ty) || openType(self_, m, ty) || calls(self_, m, ty) || (stored && owns(self_, m, ty));
}
// Adds every value that a `return` gives the block `block_`.
fn blockResults(m: const Module&, block_: u32, out: u32[>..<]&) {
    var pending: u32[>..<] = [];
    appendChildren(pending, m, block_);
    while pending.len != 0 {
        let id = pending.pop();
        if id == 0 { continue; }
        let n = m.node(id);
        if n.tag == core::Tag.return_ && n.b == block_ && n.a != 0 { out.push(n.a); }
        if n.tag == core::Tag.closure { pending.push(m.closure(id).body); } else { appendChildren(pending, m, id); }
    }
}
// Whoever calls a function value takes it to keep no array it is lent. This one,
// given `count` arguments so far, would: its type is open where it gives a view
// away, or it was given a function that keeps the views it gets.
fn checkKeeperValue(self_: Analyzer&, m: const Module&, id: u32, binding: u32, used_at: u32, count: i64) {
    if self_.dry || binding == 0 { return; }
    let kind = m.bindings[binding].kind;
    if kind == iface::Kind.local || kind == iface::Kind.parameter { return; }
    let whole = keptViews(self_, m, binding, used_at, m.bindings[binding].ty, 32, false);
    if whole.by == Keeps.nothing { return; }
    let given = count != 0 && keptViews(self_, m, binding, used_at, m.bindings[binding].ty, count, false).given;
    var cur = plainType(m, used_at);
    var at: i64 = 0;
    while cur != 0 && m.types.node(cur).tag == types::Tag.function {
        let parameter = m.types.node(cur).a;
        let unseen = at < 32 && (whole.unseen >> (at as! u32)) & 1 != 0;
        if at >= count && (given || unseen) && m.types.node(parameter).tag != types::Tag.usage && owns(self_, m, parameter) {
            reject(self_, m, id, core::Code.lent_result_value);
            return;
        }
        cur = plainType(m, m.types.node(cur).b);
        at += 1;
    }
}
// Whether the arguments of a call can own an array that a kept view shows, where
// the view comes out of the call's result, of type `ty`. `stored` says that it
// is of an array in the result: that is its caller's own, unless the function
// returns what it was lent.
fn callShows(self_: Analyzer&, m: const Module&, ty: u32, binding: u32, used_at: u32, stored: bool) -> bool {
    // A function or a stream holds what it was made with.
    if lends(self_, m, ty) || calls(self_, m, ty) { return true; }
    if !stored || binding == 0 { return false; }
    let kind = m.bindings[binding].kind;
    if kind == iface::Kind.local || kind == iface::Kind.parameter { return false; }
    return !trusted(self_, m, binding) || callLoan(self_, m, binding, used_at) != deep;
}
// A handler may keep the views in the value at `child` from here on. Follows
// them back to the arrays they show. An array of this function stays shared. One
// that the function was only lent is not the function's to give: its caller goes
// on writing it, and cannot tell from the type of the function. Where the effect
// is the caller's own choice, the caller does know (`KeptViews.given`).
fn keepSources(self_: Analyzer&, m: const Module&, child: u32, whole: bool, by: Keeps) {
    if self_.dry { return; }
    if self_.feed_heads.len == 0 { findFeeds(self_, m); }
    var seen = dictionary<u64, bool> {};
    var pending: Kept[>..<] = [];
    pending.push(Kept { node: child, stored: whole, .. });
    var children: u32[>..<] = [];
    var refused = by != Keeps.operation || keeping(self_);
    while pending.len != 0 {
        let at = pending.pop();
        var key = ((at.node as u64) << 32) | (at.binding as u64);
        if at.stored { key |= (1 as u64) << 63; }
        let known .= seen.get(key);
        if known { continue; }
        seen.insert(key, true);
        if at.node == 0 {
            if !local(self_, at.binding) { continue; }
            let named = m.binding(at.binding);
            if !leadsToView(self_, m, named.ty, at.stored) { continue; }
            if at.stored && owns(self_, m, named.ty) && m.types.node(plainType(m, named.ty)).tag != types::Tag.variable {
                for wi in 0..self_.with_cells.len {
                    if self_.with_cells[wi] == at.binding || self_.with_cell_latest[wi] == at.binding { self_.with_cell_kept[wi] = true; }
                }
                if named.kind == iface::Kind.parameter && !self_.taken_over[at.binding] {
                    // Where the function handles the effect itself, the handler is
                    // gone before its caller writes.
                    if !refused && mayKeep(self_, m, self_.lenders[at.binding]) { 
                        rejectSubject(self_, m, child, core::Code.kept_value, at.binding);
                        refused = true;
                    }
                } else {
                    setKept(self_, at.binding, true);
                    kill(self_, at.binding);
                }
            }
            var next = self_.feed_heads[at.binding];
            while next != 0 {
                let feed = self_.feeds[next];
                pending.push(Kept { node: feed.node, binding: feed.binding, stored: at.stored || feed.views });
                next = feed.next;
            }
            continue;
        }
        let n = m.node(at.node);
        if !leadsToView(self_, m, n.ty, at.stored) { continue; }
        var stored = at.stored;
        children.clear();
        match n.tag {
            // A name set in a block is followed from where it is read.
            constant, bind, pattern_bind => { continue; },
            reference => {
                let target = m.reference(at.node);
                if target.unit == 0 || target.unit == m.unit { pending.push(Kept { binding: target.binding, stored: stored, .. }); }
                continue;
            },
            closure => {
                // What it returns can be a view of what it captured.
                for captured in m.closureCaptures(at.node) { pending.push(Kept { binding: captured, stored: true, .. }); }
                continue;
            },
            if_value, if_stmt, comptime_if => { children.append([n.b, n.c]); },
            block_ => { blockResults(m, at.node, children); },
            match_ => { for case_ in m.matchArms(at.node) { children.push(case_.body); } },
            loop_ => { children.push(m.loopInfo(at.node).body); },
            storage => {
                let operation, unknown = ops::opFromCode(n.c);
                let parts = m.children(at.node);
                if parts.len == 0 { continue; }
                match operation {
                    view, full_view, suffix_view, ref, link => { stored = true; children.push(parts[0]); },
                    read, at, load, index_value => { children.push(parts[0]); },
                    copy => { stored = false; children.push(parts[0]); },
                    // A new array, with the same views and rows in it.
                    _ => { stored = stored && elementHolds(self_, m, n.ty); children.append(parts); },
                }
            },
            array_op => {
                let operation = m.arrayOperation(at.node);
                let parts = m.children(at.node);
                if parts.len == 0 { continue; }
                if operation == collections::Op.get || operation == collections::Op.identity { children.push(parts[0]); } else { stored = stored && elementHolds(self_, m, n.ty); children.append(parts); }
            },
            call => {
                let target = m.call(at.node).target;
                stored = callShows(self_, m, n.ty, bindingIndex(self_, target), m.call(at.node).callee_type, stored);
                if !stored && !leadsToView(self_, m, n.ty, false) { continue; }
                children.append(m.call(at.node).arguments);
            },
            apply => {
                var head = at.node;
                while m.node(head).tag == core::Tag.apply { children.push(m.node(head).b); head = m.node(head).a; }
                stored = callShows(self_, m, n.ty, calleeBinding(self_, m, head), calleeType(m, head), stored);
                if !stored && !leadsToView(self_, m, n.ty, false) { continue; }
                if m.node(head).tag == core::Tag.project { children.push(m.node(head).a); }
                // What a function value was made with.
                else if m.node(head).tag != core::Tag.operation_value { pending.push(Kept { node: head, stored: true, .. }); }
            },
            project => {
                // `value.copy` calls a member that takes nothing else.
                let member = if m.dispatchSignature(at.node) != 0 { calleeBinding(self_, m, at.node) } else { 0 };
                if member != 0 { stored = callShows(self_, m, n.ty, member, calleeType(m, at.node), stored); }
                if !leadsToView(self_, m, n.ty, stored) { continue; }
                children.push(n.a);
            },
            associated, result_associated => {
                // Whatever implements it, an array in the result is its caller's own.
                if lends(self_, m, n.ty) { stored = true; } else if !openType(self_, m, n.ty) { continue; }
                appendChildren(children, m, at.node);
            },
            _ => { appendChildren(children, m, at.node); },
        }
        for next in children { if next != 0 { pending.push(Kept { node: next, stored: stored, .. }); } }
    }
}
// Whether `binding` performs an operation that only a use picks, such as
// `Cell.set x` for an `x` of any type, and that can be about a view.
fn resolvesOperation(self_: Analyzer&, m: const Module&, binding: u32) -> bool {
    if binding == 0 { return false; }
    let goals = m.bindings[binding].scheme.obligations;
    for goal in m.obligations[goals.start..goals.start + goals.len] {
        if goal.kind != types::ObligationKind.effect_operation { continue; }
        var cur = plainType(m, goal.signature);
        while cur != 0 && m.types.node(cur).tag == types::Tag.function {
            let parameter = m.types.node(cur).a;
            if lends(self_, m, parameter) || openType(self_, m, parameter) { return true; }
            cur = plainType(m, m.types.node(cur).b);
        }
    }
    return false;
}
fn givesView(self_: Analyzer&, m: const Module&, ty: u32) -> bool {
    return !pushSource(self_, m, ty) && (lends(self_, m, ty) || (openType(self_, m, ty) && !storage::isArray(m.types, ty)));
}
// Whether a function inside a value of type `ty`, such as a field of a
// record, performs an effect whose handler may keep a view. With `takers`,
// whether one takes a view.
fn holdsKeeper(self_: Analyzer&, m: const Module&, ty: u32, takers: bool = false) -> bool {
    if ty == 0 || ty <= types::never { return false; }
    let in_range = ty < self_.holds_keeper_cache.len;
    let use_global = in_range && (!takers || self_.closed_rows.len == 0);
    let use_body = in_range && takers && self_.closed_rows.len != 0;
    let shift: u32 = if takers { 2 } else { 0 };
    if use_global {
        let bits = (self_.holds_keeper_cache[ty] >> shift) & 3;
        if bits != 0 { return bits == 2; }
    } else if use_body {
        if self_.holds_keeper_takers_stamp[ty] == self_.holds_keeper_takers_gen {
            return self_.holds_keeper_takers_val[ty] != 0;
        }
    }
    var seen: u32[256] = [0; 256];
    var seen_len: i64 = 0;
    var pending: u32[>..<] = [];
    pending.push(ty);
    var result = false;
    while pending.len != 0 {
        let at = pending.pop();
        if at == 0 { continue; }
        var known = false;
        for i in 0..seen_len {
            if seen[i] == at { known = true; break; }
        }
        if known { continue; }
        // Types this large are taken to hold one.
        if seen_len == 256 { result = true; break; }
        seen[seen_len] = at;
        seen_len += 1;
        let n = m.types.node(at);
        match n.tag {
            function => {
                if takers {
                    if m.types.node(n.a).tag != types::Tag.usage && lends(self_, m, n.a) && arrowsKeep(self_, m, at) { result = true; break; }
                } else {
                    if rowKeepsViews(self_, m, n.c) { result = true; break; }
                }
                pending.push(n.b);
            },
            usage, forall, array => { pending.push(n.a); },
            product => { for item in m.types.list(types::List { start: n.a, len: n.b }) { pending.push(item); } },
            record => { for index in 0..n.b { pending.push(m.types.recordField(n, index).ty); } },
            nominal => {
                for argument in m.types.nominalArguments(n) { pending.push(argument); }
                let index, found = nominalIndex(self_, m, n.a, n.b);
                if !found { continue; }
                let nominal = m.nominal(index);
                for at_constructor in nominal.constructors.start..nominal.constructors.start + nominal.constructors.len {
                    pending.push(m.constructor(m.extra[at_constructor]).payload);
                }
            },
            _ => {},
        }
    }
    if use_global {
        let bits: u8 = if result { 2 } else { 1 };
        self_.holds_keeper_cache[ty] |= bits << shift;
    } else if use_body {
        self_.holds_keeper_takers_stamp[ty] = self_.holds_keeper_takers_gen;
        self_.holds_keeper_takers_val[ty] = if result { 1 } else { 0 };
    }
    return result;
}
// Whether a parameter declared as `given` and used at `used_at` can perform an
// effect of its own on a view: a function that is given one, or a value of a
// type that the caller chose, such as a cursor. A stream over a view ends with
// the call that runs it, and its items are all that a function in it is given.
fn takesView(self_: Analyzer&, m: const Module&, given: u32, used_at: u32) -> bool {
    if pushSource(self_, m, given) || pushSource(self_, m, used_at) { return false; }
    var cur = plainType(m, used_at);
    if cur == 0 || m.types.node(cur).tag != types::Tag.function {
        if !calls(self_, m, given) && (!openType(self_, m, given) || storage::isArray(m.types, given)) { return false; }
        // Going through an array or a view runs no code of the caller's.
        if m.types.node(cur).tag == types::Tag.array || (m.types.node(cur).tag == types::Tag.nominal && storage::identity(m.types.node(cur).a, m.types.node(cur).b).present) { return calls(self_, m, used_at); }
        return lends(self_, m, used_at) || openType(self_, m, used_at);
    }
    while cur != 0 && m.types.node(cur).tag == types::Tag.function {
        let n = m.types.node(cur);
        // An `own` parameter gets the state that the function gave back before.
        let state = m.types.node(n.a).tag == types::Tag.usage;
        if !state && (lends(self_, m, n.a) || (openType(self_, m, n.a) && !storage::isArray(m.types, n.a))) { return true; }
        cur = plainType(m, n.b);
    }
    return false;
}
// Whether a function of type `ty` can perform an effect that keeps a view, once
// it has the first of its arguments.
fn arrowsKeep(self_: Analyzer&, m: const Module&, ty: u32) -> bool {
    var cur = plainType(m, ty);
    while cur != 0 && m.types.node(cur).tag == types::Tag.function {
        let row = m.types.effects.rows[m.types.node(cur).c];
        if choosable(self_, m, row.tail) { return true; }
        if rowKeepsViews(self_, m, m.types.node(cur).c) { return true; }
        cur = plainType(m, m.types.node(cur).b);
    }
    return cur == 0;
}
// The same, or its result holds a function that can.
fn mayKeep(self_: Analyzer&, m: const Module&, ty: u32) -> bool {
    if arrowsKeep(self_, m, ty) { return true; }
    let result = finalType(m, plainType(m, ty));
    return calls(self_, m, result) && holdsKeeper(self_, m, result);
}
// Whether a parameter declared as `given` and used at `used_at` is a function
// that the callee itself gives views to, so also views of another argument. An
// element of an argument is no view of it: a function given `rows[0]` is lent it.
fn callsWithView(self_: Analyzer&, m: const Module&, given: u32, used_at: u32) -> bool {
    var cur = plainType(m, given);
    if pushSource(self_, m, given) || cur == 0 { return false; }
    if m.types.node(cur).tag != types::Tag.function {
        cur = plainType(m, used_at);
        // A record of functions.
        if cur != 0 && m.types.node(cur).tag != types::Tag.function { return calls(self_, m, cur) && holdsKeeper(self_, m, cur, true); }
    }
    while cur != 0 && m.types.node(cur).tag == types::Tag.function {
        let n = m.types.node(cur);
        if m.types.node(n.a).tag != types::Tag.usage && lends(self_, m, n.a) && mayKeep(self_, m, cur) { return true; }
        cur = plainType(m, n.b);
    }
    return false;
}
// Whether a caller of the body can add effects to a row with this `tail`.
fn choosable(self_: const Analyzer&, m: const Module&, tail: effects::Tail) -> bool {
    match tail {
        closed => { return false; },
        variable open => {
            for row in m.types.list(self_.closed_rows) { if row == open.value { return false; } }
            return true;
        },
        _ => { return true; },
    }
}
fn performs(m: const Module&, row: effects::Row, label: effects::Label) -> bool {
    for own in m.types.effects.labels[row.labels.start..row.labels.start + row.labels.len] {
        if own == label { return true; }
        if own == types::foreign_operation || label == types::foreign_operation { continue; }
        if m.types.operation(own).identity == m.types.operation(label).identity { return true; }
    }
    return false;
}
fn plainType(m: const Module&, ty: u32) -> u32 {
    var cur = ty;
    while cur != 0 && (m.types.node(cur).tag == types::Tag.usage || m.types.node(cur).tag == types::Tag.forall) { cur = m.types.node(cur).a; }
    return cur;
}
// Whether the argument at `node` holds a view, or can lead to one. Of a
// function, only what it returns or passes on can be kept: a function that
// was lent cannot be given to an effect.
fn argumentKept(self_: Analyzer&, m: const Module&, node: u32) -> bool {
    let ty = m.typeOf(node);
    if pushSource(self_, m, ty) {
        // What is kept of a stream is its items.
        let step = m.types.node(m.types.node(m.types.node(ty).a).b);
        return lends(self_, m, step.a);
    }
    var cur = plainType(m, ty);
    if cur != 0 && m.types.node(cur).tag == types::Tag.function {
        while cur != 0 && m.types.node(cur).tag == types::Tag.function {
            let n = m.types.node(cur);
            if calls(self_, m, n.a) { return true; }
            cur = plainType(m, n.b);
        }
        return lends(self_, m, cur) || openType(self_, m, cur);
    }
    return lends(self_, m, ty) || (openType(self_, m, ty) && !storage::isArray(m.types, ty));
}
fn rowKeepsViews(self_: Analyzer&, m: const Module&, row: u32) -> bool {
    let known = self_.row_keeps_cache[row];
    if known != 0 { return known == 2; }
    let labels = m.types.effects.rows[row].labels;
    var result = false;
    for label in m.types.effects.labels[labels.start..labels.start + labels.len] {
        if operationKeepsViews(self_, m, label) { result = true; break; }
    }
    self_.row_keeps_cache[row] = if result { 2 } else { 1 };
    return result;
}
fn operationKeepsViews(self_: Analyzer&, m: const Module&, label: effects::Label) -> bool {
    // Foreign code keeps nothing.
    if label == types::foreign_operation { return false; }
    let known = self_.keeps_cache[label];
    if known != 0 { return known == 2; }
    let result = operationMayKeepViews(self_, m, label);
    self_.keeps_cache[label] = if result { 2 } else { 1 };
    return result;
}
fn operationMayKeepViews(self_: Analyzer&, m: const Module&, label: effects::Label) -> bool {
    let performed = m.types.operation(label);
    if performed.identity.unit == 0xffffffff { return false; }
    for name in m.operation_names {
        if name.identity.unit != performed.identity.unit || name.identity.decl != performed.identity.decl { continue; }
        // An operation can take its arguments one at a time.
        var parameter = name.parameter;
        var rest = plainType(m, name.result);
        loop {
            if lends(self_, m, parameter) { return true; }
            if rest == 0 || m.types.node(rest).tag != types::Tag.function { break; }
            parameter = m.types.node(rest).a;
            rest = plainType(m, m.types.node(rest).b);
        }
        for argument in m.types.list(performed.arguments) {
            // The use need not say what an inferred effect is about.
            if lends(self_, m, argument) || openType(self_, m, argument) { return true; }
        }
        return false;
    }
    return true;
}
// A summary can only change a call whose result might borrow an argument.
// Scan its local callee once. If that answer can depend on another local
// call, solve the module in declaration order, including recursive groups.
fn pureParamReadChain(m: const Module&, node: u32, pbindings: const u32[:]) -> u32 {
    var cur = node;
    var steps: i64 = 0;
    while steps < 16 && cur != 0 && cur < m.nodes.len {
        let cn = m.node(cur);
        if cn.tag == core::Tag.reference { return paramBitOfRef(m, cur, pbindings); }
        if cn.tag == core::Tag.project && m.dispatchSignature(cur) == 0 {
            cur = cn.a;
            steps += 1;
            continue;
        }
        return 0;
    }
    return 0;
}
fn importedNonEscaping(m: const Module&, binding: u32, count: i64) -> u32 {
    if binding == 0 || binding >= m.bindings.len { return 0; }
    let cp = m.binding(binding).capability_parameters;
    if cp.non_escaping_arity != 0 && count >= (cp.non_escaping_arity as i64) { return cp.non_escaping_inputs; }
    return 0;
}
fn nonEscaping(self_: Analyzer&, m: const Module&, binding: u32, count: i64) -> u32 {
    if binding == 0 || binding >= self_.non_escaping_arity.len { return 0; }
    let arity = self_.non_escaping_arity[binding];
    if arity == 0 { return importedNonEscaping(m, binding, count); }
    if count < arity as i64 { return 0; }
    if self_.non_escaping_params.len == 0 {
        self_.non_escaping_params.resize(m.bindings.len, 0);
        self_.non_escaping_known.resize(m.bindings.len, false);
    }
    if self_.non_escaping_known[binding] { return self_.non_escaping_params[binding]; }
    let body .= m.body(binding);
    if !body || body.parameters.len != arity { return 0; }
    let params = m.bodyParameters(body);
    var candidates: u32 = 0;
    var pbindings: u32[32] = [0; 32];
    for p, pos in params {
        if p.ty > types::never { candidates |= (1 as u32) << (pos as! u32); }
        pbindings[pos] = p.binding;
    }
    var saw_local = false;
    let kept = paramNonEscapingMask(self_, m, body.root, pbindings[..params.len], candidates, 0, false, saw_local);
    if !saw_local {
        self_.non_escaping_params[binding] = kept;
        self_.non_escaping_known[binding] = true;
        return kept;
    }
    solveNonEscaping(self_, m);
    return self_.non_escaping_params[binding];
}
fn solveNonEscaping(analyzer: Analyzer&, module: const Module&) {
    // Restart from zero so earlier queries cannot change the eight-round limit.
    var body_cand_masks: u32[>..] = [];
    body_cand_masks.resize(module.bodies.len, 0);
    var body_has_local_call: bool[>..] = [];
    body_has_local_call.resize(module.bodies.len, true);
    for body, bi in module.bodies {
        if body.binding >= analyzer.non_escaping_arity.len || analyzer.non_escaping_arity[body.binding] == 0 { continue; }
        let params = module.bodyParameters(body);
        var cmask: u32 = 0;
        for p, pos in params {
            if p.ty > types::never { cmask |= (1 as u32) << (pos as! u32); }
        }
        body_cand_masks[bi] = cmask;
        analyzer.non_escaping_params[body.binding] = 0;
        analyzer.non_escaping_known[body.binding] = true;
    }
    var pbindings: u32[32] = [0; 32];
    for iter in 0..8 {
        var changed = false;
        for body, bi in module.bodies {
            let all_cand = body_cand_masks[bi];
            if all_cand == 0 { continue; }
            if iter > 0 && !body_has_local_call[bi] { continue; }
            let prev_mask = analyzer.non_escaping_params[body.binding];
            let remaining = all_cand & ~prev_mask;
            if remaining == 0 { continue; }
            let params = module.bodyParameters(body);
            for p, pos in params { pbindings[pos] = p.binding; }
            var saw_local = false;
            let kept = paramNonEscapingMask(analyzer, module, body.root, pbindings[..params.len], remaining, 0, false, saw_local);
            if iter == 0 { body_has_local_call[bi] = saw_local; }
            let next_mask = prev_mask | kept;
            if next_mask != prev_mask {
                analyzer.non_escaping_params[body.binding] = next_mask;
                changed = true;
            }
        }
        if !changed { break; }
    }
}
// Single-pass bitmask version of parameter non-escape analysis. Each bit in
// `cand_mask` represents a parameter in `pbindings`; a bit remains set in the
// returned mask iff every occurrence of that parameter inside `id` is strictly
// in-place (growable push/truncate/length, proven non-escaping callee param, or
// pure downward closure). Sets `saw_local_call` if any call/apply targets a
// local candidate function whose mask could improve in a subsequent iteration.
recursive fn paramNonEscapingMask(
    self_: Analyzer&,
    m: const Module&,
    id: u32,
    pbindings: const u32[:],
    cand_mask: u32,
    depth: i64,
    discarded: bool,
    saw_local_call: bool&
) -> u32 {
    var mask = cand_mask;
    if mask == 0 || id == 0 || id >= m.nodes.len { return mask; }
    if depth > 64 { return 0; }
    let n = m.node(id);
    if n.tag == core::Tag.reference {
        let bit = paramBitOfRef(m, id, pbindings);
        if bit != 0 { return mask & ~bit; }
        return mask;
    }
    if n.tag == core::Tag.suite || n.tag == core::Tag.use_batch || n.tag == core::Tag.block_ {
        for child in m.children(id) {
            mask = paramNonEscapingMask(self_, m, child, pbindings, mask, depth + 1, true, saw_local_call);
            if mask == 0 { return 0; }
        }
        return mask;
    }
    if n.tag == core::Tag.fork_ || n.tag == core::Tag.operation_value || n.tag == core::Tag.handle || n.tag == core::Tag.with_handle { return 0; }
    if n.tag == core::Tag.closure {
        for cap in m.closureCaptures(id) {
            let bit = paramBitOfBinding(pbindings, cap);
            if bit != 0 { mask &= ~bit; if mask == 0 { return 0; } }
        }
        return mask;
    }
    if n.tag == core::Tag.project {
        if n.ty != 0 && !holds(self_, m, n.ty) && !openType(self_, m, n.ty) {
            let dsig = m.dispatchSignature(id);
            if dsig == 0 && pureParamReadChain(m, id, pbindings) != 0 {
                return mask;
            }
            if dsig != 0 && pureParamReadChain(m, n.a, pbindings) != 0 {
                let callee = calleeBinding(self_, m, id);
                if callee == 0 || (importedNonEscaping(m, callee, 1) & 1) != 0 ||
                    (callee < self_.non_escaping_params.len && self_.non_escaping_arity[callee] == 1 && (self_.non_escaping_params[callee] & 1) != 0) ||
                    arrowsHaveNoConcreteEffects(m, dsig, 1, true) {
                    return mask;
                }
            }
        }
    }
    if n.tag == core::Tag.associated {
        if n.ty != 0 && !holds(self_, m, n.ty) && !openType(self_, m, n.ty) {
            if n.a != 0 && pureParamReadChain(m, n.a, pbindings) == 0 {
                mask = paramNonEscapingMask(self_, m, n.a, pbindings, mask, depth + 1, false, saw_local_call);
                if mask == 0 { return 0; }
            }
            if n.b != 0 && pureParamReadChain(m, n.b, pbindings) == 0 {
                mask = paramNonEscapingMask(self_, m, n.b, pbindings, mask, depth + 1, false, saw_local_call);
                if mask == 0 { return 0; }
            }
            return mask;
        }
    }
    if n.tag == core::Tag.array_op {
        let aop = m.arrayOperation(id);
        let safe_first = aop == collections::Op.length ||
            ((aop == collections::Op.get || aop == collections::Op.simd_load || aop == collections::Op.simd_load_u8x16 ||
                aop == collections::Op.simd_load_f64x2 || aop == collections::Op.simd_load_u16x8 ||
                aop == collections::Op.simd_load_u64x2 || aop == collections::Op.load_u32_le ||
                aop == collections::Op.load_u64_le) && n.ty != 0 && !holds(self_, m, n.ty) && !openType(self_, m, n.ty));
        if safe_first {
            for child, at in m.children(id) {
                if at == 0 && pureParamReadChain(m, child, pbindings) != 0 { continue; }
                mask = paramNonEscapingMask(self_, m, child, pbindings, mask, depth + 1, false, saw_local_call);
                if mask == 0 { return 0; }
            }
            return mask;
        }
    }
    if n.tag == core::Tag.storage {
        let op, err = ops::opFromCode(n.c);
        let safe_read = op == ops::Op.read && n.ty != 0 && !holds(self_, m, n.ty) && !openType(self_, m, n.ty);
        let safe_first = err == err::Error.none && ((discarded && op == ops::Op.push) || op == ops::Op.truncate || op == ops::Op.length || safe_read);
        let allow_chain = err == err::Error.none && (op == ops::Op.length || safe_read);
        for child, at in m.children(id) {
            if at == 0 && safe_first && (paramBitOfRef(m, child, pbindings) != 0 || (allow_chain && pureParamReadChain(m, child, pbindings) != 0)) { continue; }
            mask = paramNonEscapingMask(self_, m, child, pbindings, mask, depth + 1, false, saw_local_call);
            if mask == 0 { return 0; }
        }
        return mask;
    }
    if n.tag == core::Tag.call {
        let target = m.call(id).target;
        let args = m.call(id).arguments;
        let callee = bindingIndex(self_, target);
        var callee_mask: u32 = 0;
        if callee != 0 && callee < self_.non_escaping_params.len && self_.non_escaping_arity[callee] != 0 && args.len >= (self_.non_escaping_arity[callee] as i64) {
            callee_mask = self_.non_escaping_params[callee];
            saw_local_call = true;
        } else if callee != 0 && callee < self_.non_escaping_arity.len && self_.non_escaping_arity[callee] == 0 {
            callee_mask = importedNonEscaping(m, callee, args.len);
        }
        var has_closure = false;
        for arg in args { if m.node(arg).tag == core::Tag.closure { has_closure = true; break; } }
        let downward = has_closure && callDownwardSafe(self_, m, id, callee, m.call(id).callee_type, 0, args);
        for arg, pos in args {
            if pos < 32 && ((callee_mask >> (pos as! u32)) & 1) != 0 && pureParamReadChain(m, arg, pbindings) != 0 { continue; }
            if downward && m.node(arg).tag == core::Tag.closure {
                mask = paramNonEscapingMask(self_, m, m.closure(arg).body, pbindings, mask, depth + 1, false, saw_local_call);
            } else {
                mask = paramNonEscapingMask(self_, m, arg, pbindings, mask, depth + 1, false, saw_local_call);
            }
            if mask == 0 { return 0; }
        }
        return mask;
    }
    if n.tag == core::Tag.apply {
        var rev: u32[32] = [0; 32];
        var given: i64 = 0;
        var head = id;
        while given < 32 && m.node(head).tag == core::Tag.apply {
            rev[given] = m.node(head).b;
            given += 1;
            head = m.node(head).a;
        }
        if m.node(head).tag == core::Tag.apply { return 0; }
        var args: u32[32] = [0; 32];
        for at in 0..given { args[at] = rev[given - 1 - at]; }
        let head_tag = m.node(head).tag;
        let callee = calleeBinding(self_, m, head);
        var recv: u32 = 0;
        var offset: i64 = 0;
        if head_tag == core::Tag.project {
            recv = m.node(head).a;
            offset = 1;
        }
        var callee_mask: u32 = 0;
        if callee != 0 && callee < self_.non_escaping_params.len && self_.non_escaping_arity[callee] != 0 && (given + offset) >= (self_.non_escaping_arity[callee] as i64) {
            callee_mask = self_.non_escaping_params[callee];
            saw_local_call = true;
        } else if callee != 0 && callee < self_.non_escaping_arity.len && self_.non_escaping_arity[callee] == 0 {
            callee_mask = importedNonEscaping(m, callee, given + offset);
        }
        if head_tag == core::Tag.project {
            if !((callee_mask & 1) != 0 && pureParamReadChain(m, recv, pbindings) != 0) {
                mask = paramNonEscapingMask(self_, m, recv, pbindings, mask, depth + 1, false, saw_local_call);
                if mask == 0 { return 0; }
            }
        } else {
            mask = paramNonEscapingMask(self_, m, head, pbindings, mask, depth + 1, false, saw_local_call);
            if mask == 0 { return 0; }
        }
        var has_closure = false;
        for at in 0..given { if m.node(args[at]).tag == core::Tag.closure { has_closure = true; break; } }
        let downward = has_closure && head_tag != core::Tag.operation_value && callDownwardSafe(self_, m, id, callee, calleeType(m, head), recv, args[..given]);
        for at in 0..given {
            let arg = args[at];
            let pos = offset + at;
            if pos < 32 && ((callee_mask >> (pos as! u32)) & 1) != 0 && pureParamReadChain(m, arg, pbindings) != 0 { continue; }
            if downward && m.node(arg).tag == core::Tag.closure {
                mask = paramNonEscapingMask(self_, m, m.closure(arg).body, pbindings, mask, depth + 1, false, saw_local_call);
            } else {
                mask = paramNonEscapingMask(self_, m, arg, pbindings, mask, depth + 1, false, saw_local_call);
            }
            if mask == 0 { return 0; }
        }
        return mask;
    }
    let start = self_.children.len;
    appendChildren(self_.children, m, id);
    let end = self_.children.len;
    var at = start;
    while at < end {
        let child = self_.children[at];
        at += 1;
        mask = paramNonEscapingMask(self_, m, child, pbindings, mask, depth + 1, false, saw_local_call);
        if mask == 0 {
            self_.children.resize(start);
            return 0;
        }
    }
    self_.children.resize(start);
    return mask;
}
fn placesOverlap(a: Place, b: Place) -> bool {
    if a.binding != b.binding { return false; }
    var shared = a.len;
    if b.len < shared { shared = b.len; }
    for at in 0..shared {
        if a.fields[at] != b.fields[at] { return false; }
    }
    return true;
}
fn ownedInPlacePath(self_: Analyzer&, m: const Module&, node: u32, origin: u32) -> Place, bool {
    var rev_kind: u8[16] = [0; 16];
    var rev_field: u32[16] = [0; 16];
    var count: i64 = 0;
    var cursor = node;
    var root: u32 = 0;
    loop {
        let n = m.node(cursor);
        if isNonUniqueStorage(m, m.typeOf(cursor)) { return Place { .. }, false; }
        if n.tag == core::Tag.reference {
            let target = m.reference(cursor);
            if target.unit != 0 && target.unit != m.unit { return Place { .. }, false; }
            root = target.binding;
            break;
        }
        if count == 16 { return Place { .. }, false; }
        if n.tag == core::Tag.project {
            if m.dispatchSignature(cursor) != 0 && calleeBinding(self_, m, cursor) != 0 { return Place { .. }, false; }
            if storage::isShared(m.types, m.typeOf(n.a)) { return Place { .. }, false; }
            rev_kind[count] = 0;
            rev_field[count] = m.projection(n.b).field;
            count += 1;
            cursor = n.a;
            continue;
        }
        if n.tag == core::Tag.array_op && m.arrayOperation(cursor) == collections::Op.get {
            let children = m.children(cursor);
            if children.len == 0 || !storage::isArray(m.types, m.typeOf(children[0])) { return Place { .. }, false; }
            rev_kind[count] = 1;
            rev_field[count] = 0;
            count += 1;
            cursor = children[0];
            continue;
        }
        if n.tag == core::Tag.storage {
            let op, err = ops::opFromCode(n.c);
            if err == err::Error.none && op == ops::Op.read {
                let children = m.children(cursor);
                if children.len == 0 || !storage::isArray(m.types, m.typeOf(children[0])) { return Place { .. }, false; }
                rev_kind[count] = 1;
                rev_field[count] = 0;
                count += 1;
                cursor = children[0];
                continue;
            }
        }
        return Place { .. }, false;
    }
    if !local(self_, root) || origin != root { return Place { .. }, false; }
    if self_.function_roots.len == 0 || self_.home[root] != self_.function_roots[self_.function_roots.len - 1] { return Place { .. }, false; }
    var base = Place { binding: root, .. };
    var fact = self_.facts[root];
    if fact == spent { return Place { .. }, false; }
    var crossed_index = false;
    var step = count - 1;
    while step >= 0 {
        if rev_kind[step] == 0 {
            let f = rev_field[step];
            fact = field(self_, fact, f);
            if !crossed_index {
                if base.len == 8 { return Place { .. }, false; }
                base.fields[base.len] = f;
                base.len += 1;
            }
        } else {
            crossed_index = true;
            if !unique(fact) { return Place { .. }, false; }
            if fact != deep { fact = none; }
        }
        step -= 1;
    }
    for held in self_.argument_places {
        if placesOverlap(held, base) { return Place { .. }, false; }
    }
    if unique(fact) { return base, true; }
    if fact >= first_record && fact < spent && ownedAs(self_, m, fact, m.typeOf(node), 0) { return base, true; }
    return Place { .. }, false;
}
// The identity the backend's dispatch gives a receiver of type `ty`.
fn receiverIdentity(m: const Module&, ty: u32) -> types::NominalIdentity, bool {
    var identity = types::NominalIdentity { unit: 0, decl: ty };
    if ty == 0 || ty >= m.types.nodes.len { return identity, false; }
    let shape = m.types.node(ty);
    if shape.tag == types::Tag.nominal {
        identity = types::NominalIdentity { unit: shape.a, decl: shape.b };
    } else if shape.tag == types::Tag.array {
        identity.decl = 0xffffffff;
    } else if types::isNumeric(shape.tag) {
        identity.decl = ty;
    } else if shape.tag == types::Tag.boolean {
        identity.decl = types::boolean;
    } else if shape.tag == types::Tag.unit {
        identity.decl = types::unit;
    } else if shape.tag == types::Tag.function {
        identity.decl = 0xfffffffc;
    } else {
        return identity, false;
    }
    return identity, true;
}
// The binding a reference names, or the member `value.member` selects; 0
// when this module's tables do not say.
fn bindingIndex(self_: const Analyzer&, target: core::BindingRef) -> u32 {
    if target.unit == 0 && target.binding < self_.local_binding_index.len {
        return self_.local_binding_index[target.binding];
    }
    let found .= self_.binding_index.get(((target.unit as u64) << 32) | target.binding);
    if found { return found; }
    return 0;
}
fn ensureMembers(self_: Analyzer&, m: const Module&) {
    if self_.members_built { return; }
    self_.members_built = true;
    for method in m.associated {
        if method.member == 0 { continue; }
        let index = bindingIndex(self_, method.target);
        if index == 0 { continue; }
        let key = ((method.identity.unit as u64) << 32) | method.identity.decl;
        var identity_id = self_.identity_ids.count as u32 + 1;
        let known .= self_.identity_ids.get(key);
        if known { let existing: u32 = known; identity_id = existing; } else { self_.identity_ids.insert(key, identity_id); }
        self_.members.insert(((identity_id as u64) << 32) | method.member, index);
    }
}
fn calleeBinding(self_: Analyzer&, m: const Module&, node: u32) -> u32 {
    let n = m.node(node);
    if n.tag == core::Tag.reference {
        let target = m.reference(node);
        return bindingIndex(self_, target);
    }
    if n.tag != core::Tag.project || m.dispatchSignature(node) == 0 { return 0; }
    return memberBinding(self_, m, m.typeOf(n.a), m.projection(n.b).field);
}
fn memberBinding(self_: Analyzer&, m: const Module&, ty: u32, name: u32) -> u32 {
    let identity, known = receiverIdentity(m, ty);
    if !known { return 0; }
    let direct = memberForIdentity(self_, m, identity, name);
    if direct != 0 { return direct; }
    // Mirror projectKnownField. After an exact lookup, a sized array can
    // use a borrowing Array member. Missing this fallback makes a read
    // such as rows.at i look like a call returning fresh storage.
    if identity.unit == 0xffffffff && storage::isArray(m.types, ty) {
        let member = memberForIdentity(self_, m, types::NominalIdentity { unit: 0, decl: 0xffffffff }, name);
        if member != 0 && (m.binding(member).capability_parameters.own & 1) == 0 { return member; }
    }
    if identity.unit == 0xffffffff && identity.decl == storage::sized_view {
        return memberForIdentity(self_, m, types::NominalIdentity { unit: 0xffffffff, decl: storage::view }, name);
    }
    return 0;
}
fn memberForIdentity(self_: Analyzer&, m: const Module&, identity: types::NominalIdentity, name: u32) -> u32 {
    ensureMembers(self_, m);
    let id .= self_.identity_ids.get(((identity.unit as u64) << 32) | identity.decl);
    if !id { return 0; }
    let identity_id: u32 = id;
    let found .= self_.members.get(((identity_id as u64) << 32) | name);
    if !found { return 0; }
    let index: u32 = found;
    return index;
}
// Whether `variable` occurs in `ty`; with `data`, not counting what is
// under a function type. A shape this cannot read counts as holding it.
fn occurs(m: const Module&, variable: u32, ty: u32, data: bool, depth: i64) -> bool {
    if ty == variable { return true; }
    if ty == 0 || ty >= m.types.nodes.len { return false; }
    if depth <= 64 {
        // Most queries end at the root, before the walk needs a memo.
        let tag = m.types.node(ty).tag;
        if tag == types::Tag.absent || tag == types::Tag.unit || tag == types::Tag.boolean || types::isNumeric(tag) || tag == types::Tag.never { return false; }
        if tag == types::Tag.variable || tag == types::Tag.rigid || tag == types::Tag.bound { return false; }
        if data && tag == types::Tag.function { return false; }
    }
    var memo = WalkMemo {};
    return occursMemo(m, variable, ty, data, depth, memo);
}
recursive fn occursMemo(m: const Module&, variable: u32, ty: u32, data: bool, depth: i64, memo: WalkMemo&) -> bool {
    if !tracking(memo, depth) { return occursNode(m, variable, ty, data, depth, memo); }
    let key = WalkNode { ty, 0, depth };
    let cached .= memo.answers.get(key);
    if cached { let answer: bool = cached; return answer; }
    let answer = occursNode(m, variable, ty, data, depth, memo);
    memo.answers.insert(key, answer);
    return answer;
}
recursive fn occursNode(m: const Module&, variable: u32, ty: u32, data: bool, depth: i64, memo: WalkMemo&) -> bool {
    if ty == variable { return true; }
    if ty == 0 || ty >= m.types.nodes.len { return false; }
    if depth > 64 { return true; }
    let n = m.types.node(ty);
    if n.tag == types::Tag.absent || n.tag == types::Tag.unit || n.tag == types::Tag.boolean || types::isNumeric(n.tag) || n.tag == types::Tag.never { return false; }
    if n.tag == types::Tag.variable || n.tag == types::Tag.rigid || n.tag == types::Tag.bound { return false; }
    if n.tag == types::Tag.function {
        if data { return false; }
        return occursMemo(m, variable, n.a, data, depth + 1, memo) || occursMemo(m, variable, n.b, data, depth + 1, memo);
    }
    // `own T` in a function type's parameter, and the other usage wrappers.
    if n.tag == types::Tag.usage { return occursMemo(m, variable, n.a, data, depth + 1, memo); }
    if n.tag == types::Tag.array { return occursMemo(m, variable, n.a, data, depth + 1, memo); }
    if n.tag == types::Tag.product {
        for item in m.types.list(types::List { start: n.a, len: n.b }) { if occursMemo(m, variable, item, data, depth + 1, memo) { return true; } }
        return false;
    }
    if n.tag == types::Tag.record {
        for index in 0..n.b { if occursMemo(m, variable, m.types.recordField(n, index).ty, data, depth + 1, memo) { return true; } }
        return false;
    }
    if n.tag == types::Tag.nominal {
        if storage::isLenOp(n.a, n.b) || storage::isLengthLiteral(n.a, n.b) { return false; }
        let storage = storage::identity(n.a, n.b);
        let skip_len = storage.present && (storage::isFixedOrShaped(storage.value) || storage.value == storage::bounded_index || storage::isMinArray(storage.value));
        for argument, at in m.types.nominalArguments(n) {
            if skip_len && at == 0 { continue; }
            if occursMemo(m, variable, argument, data, depth + 1, memo) { return true; }
        }
        return false;
    }
    return true;
}
// Whether `ty` has a type variable where data is: a value of such a type
// may hold storage once the variable has its type. Inside a generic body it
// is read as plain data, but it is not given to an `own` parameter out of
// what the function was only lent.
fn openType(self_: Analyzer&, m: const Module&, ty: u32) -> bool {
    if ty == 0 || ty >= m.types.nodes.len { return false; }
    let cached = self_.open_cache[ty];
    if cached != 0 { return cached == 2; }
    var memo = WalkMemo {};
    let answer = openTypeMemo(m, ty, 0, memo);
    self_.open_cache[ty] = if answer { 2 } else { 1 };
    return answer;
}
recursive fn openTypeMemo(m: const Module&, ty: u32, depth: i64, memo: WalkMemo&) -> bool {
    if !tracking(memo, depth) { return openTypeNode(m, ty, depth, memo); }
    let key = WalkNode { ty, 0, depth };
    let cached .= memo.answers.get(key);
    if cached { let answer: bool = cached; return answer; }
    let answer = openTypeNode(m, ty, depth, memo);
    memo.answers.insert(key, answer);
    return answer;
}
recursive fn openTypeNode(m: const Module&, ty: u32, depth: i64, memo: WalkMemo&) -> bool {
    if ty == 0 || ty >= m.types.nodes.len { return false; }
    if depth > 64 { return true; }
    let n = m.types.node(ty);
    if n.tag == types::Tag.variable || n.tag == types::Tag.rigid || n.tag == types::Tag.bound { return true; }
    if n.tag == types::Tag.usage || n.tag == types::Tag.array { return openTypeMemo(m, n.a, depth + 1, memo); }
    if n.tag == types::Tag.product {
        for item in m.types.list(types::List { start: n.a, len: n.b }) { if openTypeMemo(m, item, depth + 1, memo) { return true; } }
        return false;
    }
    if n.tag == types::Tag.record {
        for index in 0..n.b { if openTypeMemo(m, m.types.recordField(n, index).ty, depth + 1, memo) { return true; } }
        return false;
    }
    if n.tag == types::Tag.nominal {
        if storage::isLenOp(n.a, n.b) || storage::isLengthLiteral(n.a, n.b) { return false; }
        let storage = storage::identity(n.a, n.b);
        let skip_len = storage.present && (storage::isFixedOrShaped(storage.value) || storage.value == storage::bounded_index || storage::isMinArray(storage.value));
        for argument, at in m.types.nominalArguments(n) {
            if skip_len && at == 0 { continue; }
            if openTypeMemo(m, argument, depth + 1, memo) { return true; }
        }
        return false;
    }
    return false;
}
// Whether `variable` occurs in `ty` inside growable storage, a reference or
// a link: storage a function can put a value into for later.
fn occursInSink(m: const Module&, variable: u32, ty: u32, inside: bool, depth: i64) -> bool {
    var memo = WalkMemo {};
    return occursInSinkMemo(m, variable, ty, inside, depth, memo);
}
recursive fn occursInSinkMemo(m: const Module&, variable: u32, ty: u32, inside: bool, depth: i64, memo: WalkMemo&) -> bool {
    if !tracking(memo, depth) { return occursInSinkNode(m, variable, ty, inside, depth, memo); }
    var state: u32 = 0;
    if inside { state = 1; }
    let key = WalkNode { ty, state, depth };
    let cached .= memo.answers.get(key);
    if cached { let answer: bool = cached; return answer; }
    let answer = occursInSinkNode(m, variable, ty, inside, depth, memo);
    memo.answers.insert(key, answer);
    return answer;
}
recursive fn occursInSinkNode(m: const Module&, variable: u32, ty: u32, inside: bool, depth: i64, memo: WalkMemo&) -> bool {
    if ty == variable { return inside; }
    if ty == 0 || ty >= m.types.nodes.len || depth > 64 { return false; }
    let n = m.types.node(ty);
    if n.tag == types::Tag.function { return occursInSinkMemo(m, variable, n.a, inside, depth + 1, memo) || occursInSinkMemo(m, variable, n.b, inside, depth + 1, memo); }
    if n.tag == types::Tag.usage { return occursInSinkMemo(m, variable, n.a, inside, depth + 1, memo); }
    if n.tag == types::Tag.array { return occursInSinkMemo(m, variable, n.a, inside, depth + 1, memo); }
    if n.tag == types::Tag.product {
        for item in m.types.list(types::List { start: n.a, len: n.b }) { if occursInSinkMemo(m, variable, item, inside, depth + 1, memo) { return true; } }
        return false;
    }
    if n.tag == types::Tag.record {
        for index in 0..n.b { if occursInSinkMemo(m, variable, m.types.recordField(n, index).ty, inside, depth + 1, memo) { return true; } }
        return false;
    }
    if n.tag == types::Tag.nominal {
        if storage::isLenOp(n.a, n.b) || storage::isLengthLiteral(n.a, n.b) { return false; }
        let storage = storage::identity(n.a, n.b);
        let skip_len = storage.present && (storage::isFixedOrShaped(storage.value) || storage.value == storage::bounded_index || storage::isMinArray(storage.value));
        // A zip holds its sources for reading. A step cannot install a
        // new value into any of them through the zip or its cursor.
        let sink = inside || (storage.present && storage.value != storage::view &&
            storage.value != storage::zipped && storage.value != storage::zip_state);
        for argument, at in m.types.nominalArguments(n) {
            if skip_len && at == 0 { continue; }
            if occursInSinkMemo(m, variable, argument, sink, depth + 1, memo) { return true; }
        }
        return false;
    }
    return false;
}
// Whether a function of type `root` with `arity` parameters can keep a value
// of type `variable` past the call: in its result, or in storage one of its
// parameters gives it.
fn keeps(m: const Module&, root: u32, arity: i64, variable: u32) -> bool {
    var parameter = root;
    for position in 0..arity {
        if occursInSink(m, variable, m.types.node(parameter).a, false, 0) { return true; }
        parameter = m.types.node(parameter).b;
    }
    return occurs(m, variable, parameter, false, 0);
}
recursive fn nodeHasComptimeReflect(self_: Analyzer&, m: const Module&, id: u32, depth: i64) -> bool {
    if id == 0 || id >= m.nodes.len || depth > 64 { return false; }
    let n = m.node(id);
    if n.tag == core::Tag.comptime_for { return true; }
    if n.tag == core::Tag.comptime_meta && n.c == 0 { return true; }
    if n.tag == core::Tag.closure {
        return nodeHasComptimeReflect(self_, m, m.closure(id).body, depth + 1);
    }
    let start = self_.children.len;
    appendChildren(self_.children, m, id);
    let end = self_.children.len;
    var at = start;
    while at < end {
        let child = self_.children[at];
        at += 1;
        if nodeHasComptimeReflect(self_, m, child, depth + 1) {
            self_.children.resize(start);
            return true;
        }
    }
    self_.children.resize(start);
    return false;
}
fn hasComptimeReflect(self_: Analyzer&, m: const Module&, binding: u32) -> bool {
    if binding == 0 || binding >= self_.comptime_reader.len { return false; }
    if self_.comptime_reader[binding] != 0 { return self_.comptime_reader[binding] == 2; }
    self_.comptime_reader[binding] = 1;
    let body_id = m.bindings[binding].body_id;
    if body_id != 0 && body_id < m.bodies.len && m.bodies[body_id].root != 0 {
        if nodeHasComptimeReflect(self_, m, m.bodies[body_id].root, 0) {
            self_.comptime_reader[binding] = 2;
            return true;
        }
    }
    return false;
}
// Reader analysis walks the entire arrow chain, including callbacks
// returned by a factory. The declaration mask covers its written parameters
// only. Include the same owned arguments that apply consumes by type.
fn readerOwnMask(m: const Module&, binding: u32) -> u32 {
    return m.bindings[binding].capability_parameters.own | (typeTaking(m, m.bindings[binding].scheme.root) as! u32);
}
// A push source is a callback but its step receives borrowed data.
// A consumer may store an item just as a reader may store a parameter.
fn yieldsVariable(self_: Analyzer&, m: const Module&, variable: u32, ty: u32) -> bool {
    if !pushSource(self_, m, ty) { return false; }
    return occurs(m, variable, driverItem(m, ty), true, 0);
}
recursive fn lentParameter(self_: Analyzer&, m: const Module&, binding: u32, variable: u32, ty: u32, depth: u32 = 0) -> bool {
    if occurs(m, variable, ty, true, 0) || yieldsVariable(self_, m, variable, ty) { return true; }
    // A [T] parameter keeps the receiver and its item type related
    // through the inferred drive_steps signature, outside the arrow.
    let goals = m.bindings[binding].scheme.obligations;
    for goal in m.obligations[goals.start..goals.start + goals.len] {
        if goal.kind == types::ObligationKind.callee_use {
            // A forwarding helper can retain this relationship in a
            // shared instantiation. Match the item and receiver together.
            let callee = goal.identity.decl;
            if callee == 0 || callee >= m.bindings.len || copiesStorage(m.binding(callee).capability_parameters.direct_op) { continue; }
            let product = m.types.node(goal.ty);
            if product.tag != types::Tag.product { continue; }
            let actual = m.types.list(types::List { product.a, product.b });
            let formal = m.types.list(m.binding(callee).public_variables);
            for item, i in formal {
                if i >= actual.len || !occurs(m, variable, actual[i], true, 0) { continue; }
                for receiver, j in formal {
                    if j >= actual.len || !occurs(m, actual[j], ty, true, 0) { continue; }
                    if depth >= 32 || lentParameter(self_, m, callee, item, receiver, depth + 1) { return true; }
                }
            }
            continue;
        }
        let item = iteratedItem(m, goal);
        if item != 0 && occurs(m, goal.ty, ty, true, 0) && occurs(m, variable, item, true, 0) { return true; }
    }
    return false;
}
fn borrowedVariable(self_: Analyzer&, m: const Module&, binding: u32, variable: u32, own: u32) -> bool {
    var parameter = m.bindings[binding].scheme.root;
    for position in 0..self_.reader_arity[binding] {
        let taken_over = position < 32 && (own >> (position as u32)) & 1 != 0;
        let arrow = m.types.node(parameter);
        if !taken_over && lentParameter(self_, m, binding, variable, arrow.a) { return true; }
        parameter = arrow.b;
    }
    return false;
}
// Whether `binding` is a generic function that may return what it was lent:
// a type variable of its scheme occurs in its result and, as data, in a
// parameter it does not take over. Also sets how many arguments its type
// takes. Inside its body the variable is plain data, so nothing there
// stops it returning the parameter; each call decides (rule 2).
fn reader(self_: Analyzer&, m: const Module&, binding: u32) -> bool {
    if binding == 0 || binding >= self_.reader_state.len { return false; }
    if self_.reader_state[binding] != 0 { return self_.reader_state[binding] == 2; }
    self_.reader_state[binding] = 1;
    let scheme = m.bindings[binding].scheme;
    if scheme.root == 0 || scheme.root >= m.types.nodes.len { return false; }
    let own = readerOwnMask(m, binding);
    var result = scheme.root;
    var arity: u32 = 0;
    while arity < 255 && m.types.node(result).tag == types::Tag.function { result = m.types.node(result).b; arity += 1; }
    self_.reader_arity[binding] = arity as! u8;
    let variables = m.types.list(scheme.variables);
    var found = false;
    var has_result_var = false;
    for variable in variables {
        if !keeps(m, scheme.root, arity as i64, variable) { continue; }
        has_result_var = true;
        if borrowedVariable(self_, m, binding, variable, own) { found = true; break; }
    }
    // Comptime reflection (`#for #fields` / `val.(f)`) can link distinct
    // parameter and result type variables (e.g. `a -> t` or `t -> Maybe a`).
    if !found && has_result_var && hasComptimeReflect(self_, m, binding) {
        for variable in variables {
            if borrowedVariable(self_, m, binding, variable, own) { found = true; break; }
        }
    }
    if found { self_.reader_state[binding] = 2; }
    return found;
}
// Adds `argument` to what the result `shared` of a call may alias. A value
// names one version, so the first argument that is one stands for the
// result and every other one is shared outright.
fn sharedWith(self_: Analyzer&, shared: Value&, argument: Value) {
    shared.exits = shared.exits || argument.exits;
    if shared.origin == 0 && argument.origin != 0 { shared.origin = argument.origin; return; }
    escape(self_, argument);
}
root struct InstanceWalk {
    variable: u32,
    writable: bool,
    matches: WalkMemo = WalkMemo {},
    occurrences: WalkMemo = WalkMemo {}
}
// Whether `actual`, an instance of the scheme type `pattern`, gives
// `variable` a type that owns an array. Where the two cannot be matched it
// may.
fn instanceOwns(self_: Analyzer&, m: const Module&, pattern: u32, actual: u32, variable: u32, writable: bool = false) -> bool {
    var walk = InstanceWalk { variable: variable, writable: writable, .. };
    return instanceOwnsMemo(self_, m, pattern, actual, walk, 0);
}
recursive fn instanceOwnsMemo(self_: Analyzer&, m: const Module&, pattern: u32, actual: u32, walk: InstanceWalk&, depth: i64) -> bool {
    if !tracking(walk.matches, depth) { return instanceOwnsNode(self_, m, pattern, actual, walk, depth); }
    let key = WalkNode { pattern, actual, depth };
    let cached .= walk.matches.answers.get(key);
    if cached { let answer: bool = cached; return answer; }
    let answer = instanceOwnsNode(self_, m, pattern, actual, walk, depth);
    walk.matches.answers.insert(key, answer);
    return answer;
}
recursive fn instanceOwnsNode(self_: Analyzer&, m: const Module&, pattern: u32, actual: u32, walk: InstanceWalk&, depth: i64) -> bool {
    if pattern == walk.variable {
        // A stored callback can hide its reader behind another generic
        // factory. Its open arguments can become writable at the next use.
        if self_.hidden_inputs.len != 0 && openType(self_, m, actual) && hiddenStorage(self_, m, actual) { return true; }
        if walk.writable { return partsIn(self_, m, actual, Part.writable, [], [], 0); }
        return owns(self_, m, actual);
    }
    if !occursMemo(m, walk.variable, pattern, false, 0, walk.occurrences) { return false; }
    if depth > 64 || actual == 0 || actual >= m.types.nodes.len || pattern >= m.types.nodes.len { return true; }
    let p = m.types.node(pattern);
    let a = m.types.node(actual);
    if p.tag == types::Tag.usage { return instanceOwnsMemo(self_, m, p.a, actual, walk, depth + 1); }
    if a.tag == types::Tag.usage { return instanceOwnsMemo(self_, m, pattern, a.a, walk, depth + 1); }
    // Array methods keep the concrete receiver type at the use site.
    // Match its element so reading a scalar does not borrow the array.
    if p.tag == types::Tag.array {
        let item = storage::arrayElement(m.types, actual);
        return !item.present || instanceOwnsMemo(self_, m, p.a, item.value, walk, depth + 1);
    }
    if p.tag != a.tag { return true; }
    if p.tag == types::Tag.function { return instanceOwnsMemo(self_, m, p.a, a.a, walk, depth + 1) || instanceOwnsMemo(self_, m, p.b, a.b, walk, depth + 1); }
    if p.tag == types::Tag.product {
        if p.b != a.b { return true; }
        let left = m.types.list(types::List { start: p.a, len: p.b });
        let right = m.types.list(types::List { start: a.a, len: a.b });
        for item, at in left { if instanceOwnsMemo(self_, m, item, right[at], walk, depth + 1) { return true; } }
        return false;
    }
    if p.tag == types::Tag.record {
        if p.b != a.b { return true; }
        for index in 0..p.b { if instanceOwnsMemo(self_, m, m.types.recordField(p, index).ty, m.types.recordField(a, index).ty, walk, depth + 1) { return true; } }
        return false;
    }
    // An associated state in a callback descriptor can depend on the
    // sink tuple without depending on the step's item type.
    let projection = walk.writable && p.tag == types::Tag.projection;
    if p.tag == types::Tag.nominal || projection {
        if projection && m.types.projectionMember(p) != m.types.projectionMember(a) { return true; }
        if storage::isLenOp(p.a, p.b) || storage::isLengthLiteral(p.a, p.b) { return false; }
        let left = m.types.nominalArguments(p);
        let right = m.types.nominalArguments(a);
        if p.a != a.a || p.b != a.b || left.len != right.len { return true; }
        let storage = storage::identity(p.a, p.b);
        let skip_len = !projection && storage.present && (storage::isFixedOrShaped(storage.value) || storage.value == storage::bounded_index || storage::isMinArray(storage.value));
        for item, at in left {
            if skip_len && at == 0 { continue; }
            if instanceOwnsMemo(self_, m, item, right[at], walk, depth + 1) { return true; }
        }
        return false;
    }
    return true;
}
// Whether this use of the generic function `binding`, at the function type
// `actual`, may get back an array it lent: one of the type variables that
// make it a reader stands for a type that owns an array here.
fn lentHereCompute(self_: Analyzer&, m: const Module&, binding: u32, actual: u32) -> bool {
    let scheme = m.bindings[binding].scheme;
    let own = readerOwnMask(m, binding);
    let arity = self_.reader_arity[binding] as i64;
    let comptime = hasComptimeReflect(self_, m, binding);
    var lent_param_owns = false;
    var result_var_owns = false;
    for variable in m.types.list(scheme.variables) {
        let in_result = keeps(m, scheme.root, arity, variable);
        if !in_result && !comptime { continue; }
        let lent = borrowedVariable(self_, m, binding, variable, own);
        if !lent && !comptime { continue; }
        let var_owns = (in_result || lent) && instanceOwns(self_, m, scheme.root, actual, variable);
        if in_result && lent && var_owns { return true; }
        if lent && var_owns { lent_param_owns = true; }
        if in_result && var_owns { result_var_owns = true; }
    }
    if lent_param_owns && result_var_owns && comptime { return true; }
    return false;
}
// A declared container owns its outer storage even if it stores borrowed
// items. A bare type variable can also stand for the input itself.
fn loanFact(self_: Analyzer&, m: const Module&, result: u32) -> Fact {
    if element(self_, m, result).present && owns(self_, m, result) { return shell; }
    return none;
}
fn declaredResult(self_: const Analyzer&, m: const Module&, binding: u32) -> u32 {
    var ty = m.bindings[binding].scheme.root;
    for _ in 0..self_.reader_arity[binding] { ty = m.types.node(ty).b; }
    return ty;
}
// A result-selected method can connect two otherwise independent variables.
// Follow just the returned variable through shared instantiations, then ask
// the selected method which of its result components can be borrowed.
recursive fn selectedLoan(self_: Analyzer&, m: const Module&, binding: u32, variable: u32, target: u32, seen: dictionary<u64, bool>&, depth: u32) -> Fact {
    if depth > 64 { return none; }
    let key = ((binding as u64) << 32) | variable;
    let known .= seen.get(key);
    if known { return deep; }
    seen.insert(key, true);
    let obligations = m.bindings[binding].scheme.obligations;
    var loan = deep;
    for goal in m.obligations[obligations.start..obligations.start + obligations.len] {
        if goal.kind == types::ObligationKind.result_dispatch && goal.result == variable {
            if target == 0 { return none; }
            let member = memberBinding(self_, m, target, goal.name);
            if member == 0 { return none; }
            if !reader(self_, m, member) { continue; }
            let result = declaredResult(self_, m, member);
            let own = readerOwnMask(m, member);
            for item in m.types.list(m.bindings[member].scheme.variables) {
                if instanceOwns(self_, m, result, target, item) && borrowedVariable(self_, m, member, item, own) {
                    if loanFact(self_, m, result) == none { return none; }
                    loan = shell;
                }
            }
        }
        if goal.kind != types::ObligationKind.callee_use { continue; }
        let callee = goal.identity.decl;
        if callee == 0 || callee >= m.bindings.len { continue; }
        let product = m.types.node(goal.ty);
        if product.tag != types::Tag.product { continue; }
        let actual = m.types.list(types::List { product.a, product.b });
        for item, i in m.types.list(m.binding(callee).public_variables) {
            if i >= actual.len || !occurs(m, variable, actual[i], true, 0) { continue; }
            var sub = target;
            if actual[i] != variable { sub = 0; }
            let linked = selectedLoan(self_, m, callee, item, sub, seen, depth + 1);
            if linked < loan { loan = linked; }
        }
    }
    return loan;
}
fn suppliesItems(self_: Analyzer&, binding: u32, count: i64) -> bool {
    if binding == 0 || isWithCell(self_, binding) { return false; }
    let arity .= self_.named_producers.get(binding);
    if arity { let n: u32 = arity; return n == count; }
    return false;
}
// A producer is ready once the caller supplies the written arguments.
// The final two applications, made by the consumer, are its step and seed.
fn namedProducer(self_: Analyzer&, m: const Module&, source: u32) -> bool {
    if self_.named_producers.count == 0 { return false; }
    var id = source;
    var count: i64 = 0;
    while m.node(id).tag == core::Tag.apply {
        count += 1;
        id = m.node(id).a;
    }
    if m.node(id).tag == core::Tag.call {
        let call = m.call(id);
        return suppliesItems(self_, bindingIndex(self_, call.target), count + call.arguments.len);
    }
    if m.node(id).tag == core::Tag.project { count += 1; }
    return suppliesItems(self_, calleeBinding(self_, m, id), count);
}
// Even an ordinary array collector can receive each item twice if a
// replacement driver calls the supplied step more than once.
fn collectsOnce(self_: Analyzer&, m: const Module&, binding: u32, result: u32, producer: u32) -> bool {
    if binding == 0 || (m.types.node(result).tag != types::Tag.array && !storage::isOwnedSeq(m.types, result) && !storage::isOwnedPacked(m.types, result)) { return false; }
    var collector = binding;
    if m.binding(binding).capability_parameters.direct_op == squid_check_capability_flow::collect_result {
        let goals = m.binding(binding).scheme.obligations;
        for goal in m.obligations[goals.start..goals.start + goals.len] {
            if goal.kind == types::ObligationKind.result_dispatch {
                collector = memberBinding(self_, m, result, goal.name);
                break;
            }
        }
    }
    if collector == 0 || m.binding(collector).capability_parameters.direct_op != squid_check_capability_flow::collect_once { return false; }
    for method in m.associated {
        if method.member == 0 { continue; }
        let name = m.fieldSpelling(method.member);
        if !name.present || name.value != "drive_steps" { continue; }
        let driver = memberBinding(self_, m, producer, method.member);
        return driver != 0 && m.binding(driver).capability_parameters.direct_op == squid_check_capability_flow::forwards_step;
    }
    return false;
}

let unknown_borrow: u32 = 0xffffffff;

// A type variable that supports indexed writes must be an owned
// array or sequence. This requirement also follows calls to a writer.
fn indexedStorage(a: Analyzer&, m: const Module&) {
    var changed = false;
    for goal in m.obligations {
        if goal.kind != types::ObligationKind.collection || goal.signature != storage::indexed_write { continue; }
        let ty = unwrapUsage(m, goal.ty);
        if !borrowVariable(m, ty) { continue; }
        a.write_item.insert(ty, goal.result);
        changed = true;
    }
    while changed {
        changed = false;
        for goal in m.obligations {
            if goal.kind != types::ObligationKind.callee_use { continue; }
            let callee = goal.identity.decl;
            if callee == 0 || callee >= m.bindings.len { continue; }
            let product = m.types.node(goal.ty);
            if product.tag != types::Tag.product { continue; }
            let actual = m.types.list(types::List { product.a, product.b });
            let variables = inputVariables(m, callee);
            for formal, i in variables {
                if i >= actual.len { break; }
                let found .= a.write_item.get(formal);
                if !found { continue; }
                let ty = unwrapUsage(m, actual[i]);
                if !borrowVariable(m, ty) || a.write_item.get(ty) { continue; }
                let item: u32 = found;
                var value = item;
                for param, j in variables {
                    if param == item && j < actual.len { value = actual[j]; break; }
                }
                a.write_item.insert(ty, value);
                changed = true;
            }
        }
    }
}

fn borrowVariable(m: const Module&, ty: u32) -> bool {
    if ty == 0 || ty >= m.types.nodes.len { return false; }
    let tag = m.types.node(ty).tag;
    return tag == types::Tag.variable || tag == types::Tag.rigid || tag == types::Tag.bound;
}
fn deferredInput(m: const Module&, child: u32) -> u32 {
    let binding = m.localBinding(child);
    if binding == 0 { return 0; }
    let made = m.binding(binding).initializer;
    if !unresolvedProjection(m, made) { return 0; }
    return made;
}
// Whether `id` is `@copy x` for an `x` whose type only the caller knows.
fn openCopy(m: const Module&, id: u32) -> bool {
    if id == 0 || m.node(id).tag != core::Tag.storage || !borrowVariable(m, m.typeOf(id)) { return false; }
    let op, error = ops::opFromCode(m.node(id).c);
    return error == err::Error.none && op == ops::Op.copy;
}
fn unresolvedProjection(m: const Module&, id: u32) -> bool {
    if id == 0 || m.node(id).tag != core::Tag.project || m.dispatchSignature(id) == 0 { return false; }
    return borrowVariable(m, m.typeOf(id)) || borrowVariable(m, m.typeOf(m.node(id).a));
}
// Only a generic parameter the function borrows can lend part of its
// input to its result. A direct copy and an owned parameter both detach.
fn copiesStorage(op: u8) -> bool {
    return op == squid_check_capability_flow::direct_copy || op == squid_check_capability_flow::copied_result;
}
fn readerInput(m: const Module&, binding: u32, position: i64, resolve_copy: bool = false) -> u32 {
    if position < 0 || position >= 32 || binding == 0 || binding >= m.bindings.len { return 0; }
    let b = m.binding(binding);
    if b.scheme.variables.len == 0 || (!resolve_copy && copiesStorage(b.capability_parameters.direct_op)) { return 0; }
    if (readerOwnMask(m, binding) >> (position as! u32)) & 1 != 0 { return 0; }
    var arrow = m.types.node(b.scheme.root);
    for _ in 0..position {
        if arrow.tag != types::Tag.function { return 0; }
        arrow = m.types.node(arrow.b);
    }
    if arrow.tag != types::Tag.function { return 0; }
    return unwrapUsage(m, arrow.a);
}
fn borrowedResult(m: const Module&, binding: u32, position: i64) -> bool {
    let input = readerInput(m, binding, position);
    if input == 0 { return false; }
    let scheme = m.binding(binding).scheme;
    let result = finalType(m, scheme.root);
    for variable in m.types.list(scheme.variables) {
        if occurs(m, variable, input, true, 0) && occurs(m, variable, result, true, 0) { return true; }
    }
    return false;
}
// How many places a value of type `ty` has for one of `variable`: 0, 1 or
// more than that. Any number of calls can ask a function for one.
recursive fn placesFor(m: const Module&, variable: u32, ty: u32, depth: i64) -> i64 {
    if ty == variable { return 1; }
    if !occurs(m, variable, ty, false, 0) { return 0; }
    let n = m.types.node(ty);
    if depth > 16 { return 2; }
    var places: i64 = 0;
    if n.tag == types::Tag.usage { return placesFor(m, variable, n.a, depth + 1); }
    if n.tag == types::Tag.product {
        for item in m.types.list(types::List { start: n.a, len: n.b }) { places += placesFor(m, variable, item, depth + 1); }
        return places;
    }
    if n.tag == types::Tag.record {
        for index in 0..n.b { places += placesFor(m, variable, m.types.recordField(n, index).ty, depth + 1); }
        return places;
    }
    if n.tag != types::Tag.nominal { return 2; }
    for nominal, index in m.nominals {
        if nominal.identity.unit != n.a || nominal.identity.decl != n.b { continue; }
        if nominal.is_opaque || nominal.constructors.len == 0 { return 2; }
        let own = m.types.list(nominal.variables);
        for argument, at in m.types.nominalArguments(n) {
            let inside = placesFor(m, variable, argument, depth + 1);
            if inside == 0 { continue; }
            if at >= own.len { return 2; }
            for constructor in m.nominalConstructors(index as! u32) {
                let payload = m.constructor(constructor).payload;
                if payload != 0 { places = max(places, inside * placesFor(m, own[at], payload, depth + 1)); }
            }
        }
        return places;
    }
    return 2;
}
// Whether `ty` is `(state -> item -> step) -> state -> step`.
fn isProducer(m: const Module&, ty: u32) -> bool {
    let shape = m.types.node(unwrapUsage(m, ty));
    if shape.tag != types::Tag.function || m.types.node(shape.b).tag != types::Tag.function { return false; }
    let step = m.types.node(unwrapUsage(m, shape.a));
    return step.tag == types::Tag.function && m.types.node(step.b).tag == types::Tag.function;
}
// The type of a function of type `ty` after `count` arguments.
fn typeAfter(m: const Module&, ty: u32, count: i64) -> u32 {
    var result = ty;
    for _ in 0..count {
        let arrow = m.types.node(unwrapUsage(m, result));
        if arrow.tag != types::Tag.function { return 0; }
        result = arrow.b;
    }
    return unwrapUsage(m, result);
}
// Whether `binding` puts `variable`, which it gets at `position`, into a
// function or a stream that a call with `count` arguments gives or uses.
fn staysHeld(m: const Module&, binding: u32, variable: u32, position: i64, count: i64) -> bool {
    let root = m.binding(binding).scheme.root;
    for given in position + 1..count + 1 {
        let result = typeAfter(m, root, given);
        if m.types.node(result).tag != types::Tag.function { return false; }
        if (given == count || isProducer(m, result)) && occurs(m, variable, result, false, 0) { return true; }
    }
    return false;
}
// A single transfer has to hold through the call and every use of a
// returned closure. A stream may hand the same row back on each step.
fn givesOnce(m: const Module&, binding: u32, position: i64, count: i64) -> bool {
    if position < 0 || position >= 32 { return false; }
    let shape = m.binding(binding);
    let params = shape.capability_parameters;
    let bit = (1 as u32) << (position as! u32);
    if ((params.unstored_inputs | params.stores_once) & bit) == 0 { return false; }
    let input = readerInput(m, binding, position);
    for variable in m.types.list(shape.scheme.variables) {
        if occurs(m, variable, input, true, 0) && staysHeld(m, binding, variable, position, count) { return false; }
    }
    return true;
}
// Whether the result of `binding` can hold what it gets at `position`, and
// has more than one place for it. A function or a stream gives it each time
// that it is asked.
fn holdsTwice(m: const Module&, binding: u32, position: i64, count: i64) -> bool {
    let given = readerInput(m, binding, position);
    if given == 0 { return false; }
    for variable in m.types.list(m.binding(binding).scheme.variables) {
        if occurs(m, variable, given, true, 0) && staysHeld(m, binding, variable, position, count) { return true; }
    }
    if !borrowedResult(m, binding, position) && !inferredReader(m, binding, position) { return false; }
    let scheme = m.binding(binding).scheme;
    let result = finalType(m, scheme.root);
    for variable in m.types.list(scheme.variables) {
        if occurs(m, variable, given, true, 0) && placesFor(m, variable, result, 0) > 1 { return true; }
    }
    // The result's type can follow from what a member gives.
    return scheme.obligations.len != 0 && !borrowedResult(m, binding, position) && !borrowVariable(m, result);
}
fn inferredReader(m: const Module&, binding: u32, position: i64) -> bool {
    let input = readerInput(m, binding, position);
    if input == 0 || m.binding(binding).scheme.obligations.len == 0 { return false; }
    for variable in m.types.list(m.binding(binding).scheme.variables) {
        if occurs(m, variable, input, true, 0) { return true; }
    }
    return false;
}
fn holdsOwner(self_: Analyzer&, m: const Module&, ty: u32) -> bool {
    return owns(self_, m, ty) || openType(self_, m, ty);
}
fn drivenItem<C>(context: C&, m: const Module&, binding: u32, receiver: u32) -> u32 {
    if binding == 0 { return unknown_borrow; }
    let method = m.types.node(m.binding(binding).scheme.root);
    if method.tag != types::Tag.function { return unknown_borrow; }
    let item = driverItem(m, method.b);
    if item == 0 || !borrowVariable(m, item) { return unknown_borrow; }
    return context.inputVariable(m, method.a, item, receiver);
}
fn borrowedElement(self_: Analyzer&, m: const Module&, receiver: u32, goal: core::Obligation) -> u32 {
    let item = element(self_, m, receiver);
    if item.present { return item.value; }
    if goal.kind != types::ObligationKind.field { return unknown_borrow; }
    let yielded = driverItem(m, receiver);
    if yielded != 0 { return yielded; }
    return drivenItem(self_, m, memberBinding(self_, m, receiver, goal.name), receiver);
}
fn inputVariable(self_: Analyzer&, m: const Module&, input: u32, variable: u32, receiver: u32) -> u32 {
    var params: u32[16] = [0;16];
    var bound: bool[16] = [false;16];
    let vars: u32[1] = [variable];
    matchParamShape(m, vars[..], input, receiver, params, bound, 0);
    if bound[0] { return params[0]; }
    return unknown_borrow;
}
// A selected method may lend a part of any argument. The argument
// alone cannot identify the implementation. Keep the receiver's type
// at the call site, indexed like the declaration's public variables.
fn inputVariables(m: const Module&, binding: u32) -> const u32[:] {
    let b = m.binding(binding);
    if b.public_variables.len == 0 { return m.types.list(b.scheme.variables); }
    return m.types.list(b.public_variables);
}
fn rememberInput<C>(context: C&, m: const Module&, binding: u32, formal: u32, actual: u32, known: u32[16]&) {
    if actual == 0 { return; }
    for variable, i in inputVariables(m, binding) {
        if i >= known.len { break; }
        if variable == formal { known[i] = actual; }
        else if occurs(m, variable, formal, true, 0) { known[i] = context.inputVariable(m, formal, variable, actual); }
    }
}
fn knownInput(m: const Module&, binding: u32, variable: u32, known: const u32[:]) -> u32 {
    for v, i in inputVariables(m, binding) {
        if i >= known.len { break; }
        if v == variable && known[i] != 0 { return known[i]; }
    }
    return unknown_borrow;
}
// A forwarded type can occur in more than one argument. Only detach
// that path when all of the possible inputs have been copied.
fn copiedInput(m: const Module&, binding: u32, input: u32) -> bool {
    let mask = m.binding(binding).capability_parameters.copied_inputs;
    if mask == 0 { return false; }
    var arrow = m.types.node(m.binding(binding).scheme.root);
    var position: u32 = 0;
    var found = false;
    while arrow.tag == types::Tag.function {
        let parameter = unwrapUsage(m, arrow.a);
        if occurs(m, input, parameter, true, 0) {
            if parameter != input || position >= 32 || (mask >> position) & 1 == 0 { return false; }
            found = true;
        }
        arrow = m.types.node(arrow.b);
        position += 1;
    }
    return found;
}
recursive fn parameterLoan<C>(context: C&, m: const Module&, binding: u32, input: u32, output: u32, receiver: u32, budget: i64&, known: const u32[:]) -> u32 {
    let part = inputLoan(context, m, binding, input, output, receiver, budget, known);
    if part == 0 || receiver == unknown_borrow || !copiedInput(m, binding, input) || context.copyKeepsLoan(m, receiver) { return part; }
    // A method can return two references to the same copied row. If
    // we lost the path, require a flat result with no internal aliases.
    if part == unknown_borrow {
        if finalType(m, m.binding(binding).scheme.root) != output { return part; }
        let result = knownInput(m, binding, output, known);
        if result == unknown_borrow || context.elementHolds(m, result) || context.copyKeepsLoan(m, result) { return part; }
    }
    return 0;
}
recursive fn inputLoan<C>(context: C&, m: const Module&, binding: u32, input: u32, output: u32, receiver: u32, budget: i64&, known: const u32[:]) -> u32 {
    if input == 0 || receiver == 0 { return 0; }
    if borrowVariable(m, input) { return projectedLoan(context, m, binding, input, output, receiver, budget, known); }
    for variable in m.types.list(m.binding(binding).scheme.variables) {
        if !occurs(m, variable, input, true, 0) { continue; }
        var actual = receiver;
        if actual != unknown_borrow { actual = context.inputVariable(m, input, variable, receiver); }
        let result = projectedLoan(context, m, binding, variable, output, actual, budget, known);
        if result != 0 { return result; }
    }
    return 0;
}
// `argumentLoan` for a call whose inputs have the types `given`. 0 is one that
// is not known.
recursive fn callArgumentLoan<C>(context: C&, m: const Module&, binding: u32, position: i64, given: const u32[:], budget: i64&) -> u32 {
    if m.binding(binding).scheme.obligations.len == 0 { return argumentLoan(context, m, binding, position, given[position], budget); }
    var known: u32[16] = [0; 16];
    var arrow = m.types.node(m.binding(binding).scheme.root);
    for ty in given {
        if arrow.tag != types::Tag.function { break; }
        rememberInput(context, m, binding, unwrapUsage(m, arrow.a), ty, known);
        arrow = m.types.node(arrow.b);
    }
    return argumentLoan(context, m, binding, position, given[position], budget, known[..]);
}
recursive fn argumentLoan<C>(context: C&, m: const Module&, binding: u32, position: i64, receiver: u32, budget: i64&, known: const u32[:] = default<const u32[:]>()) -> u32 {
    let input = readerInput(m, binding, position, true);
    if input == 0 { return 0; }
    let scheme = m.binding(binding).scheme;
    let result = finalType(m, scheme.root);
    // A type variable can sit under a view in the declaration, as in
    // Box a = { rows: &[a] }. Test the enclosing value before opening
    // its fields. Matching only a would lose the borrow of rows.
    let op = m.binding(binding).capability_parameters.direct_op;
    if copiesStorage(op) {
        let whole = op == squid_check_capability_flow::direct_copy || input == result;
        if whole || !borrowVariable(m, result) {
            if receiver == unknown_borrow { return receiver; }
            if context.copyKeepsLoan(m, receiver) {
                if whole { return receiver; }
                return unknown_borrow;
            }
            if whole { return 0; }
        }
    }
    if borrowVariable(m, result) {
        return parameterLoan(context, m, binding, input, result, receiver, budget, known);
    }
    for variable in m.types.list(scheme.variables) {
        if !occurs(m, variable, result, true, 0) { continue; }
        let held = parameterLoan(context, m, binding, input, variable, receiver, budget, known);
        if held == unknown_borrow || (held != 0 && context.holdsOwner(m, held)) { return unknown_borrow; }
    }
    return 0;
}
// What a method such as `radd`, which `name` calls on its right operand, can
// return of that operand.
recursive fn reverseMember(self_: Analyzer&, m: const Module&, receiver: u32, name: u32, budget: i64&) -> u32 {
    let ty = storage::unwrapShared(m.types, receiver);
    let identity, known = receiverIdentity(m, ty);
    let operator = m.fieldSpelling(name);
    if !known || !operator.present { return 0; }
    for method in m.associated {
        if method.identity != identity { continue; }
        let spelling = m.fieldSpelling(method.member);
        if !spelling.present || !isReverse(spelling.value, operator.value) { continue; }
        let binding = memberForIdentity(self_, m, identity, method.member);
        if binding != 0 { return argumentLoan(self_, m, binding, 1, ty, budget); }
    }
    return 0;
}
fn isReverse(name: const u8[:], operator: const u8[:]) -> bool {
    return name.len == operator.len + 1 && name[0] == 'r' && name[1..] == operator;
}
fn directRead(m: const Module&, binding: u32) -> bool {
    return binding != 0 && m.binding(binding).capability_parameters.direct_op == squid_check_capability_flow::direct_read;
}
// A method may read an argument other than its receiver. If the
// caller wrapped our input, the enclosing argument has a different
// layout. Keep the loan unless the selected method proves a copy.
struct MemberArgument {
    position: i64 = 0,
    source: u32 = 0,
    nested: bool = false,
    result: u32 = unknown_borrow,
}
recursive fn memberArgument<C>(context: C&, m: const Module&, binding: u32, arg: MemberArgument, budget: i64&) -> u32 {
    if copiesStorage(m.binding(binding).capability_parameters.direct_op) {
        if arg.result != unknown_borrow && !context.copyKeepsLoan(m, arg.result) { return 0; }
        if arg.nested && !context.copyKeepsLoan(m, arg.source) { return 0; }
    }
    var ty = arg.source;
    if arg.nested { ty = unknown_borrow; }
    return argumentLoan(context, m, binding, arg.position, ty, budget);
}
recursive fn borrowedMember(self_: Analyzer&, m: const Module&, receiver: u32, member: u32, raw: u32, applied: bool, budget: i64&, argument: MemberArgument = MemberArgument {}) -> u32 {
    let ty = storage::unwrapShared(m.types, receiver);
    let shape = m.types.node(ty);
    var record = shape;
    var variables: const u32[:] = m.extra[..0];
    var params: u32[16] = [0;16];
    if shape.tag == types::Tag.nominal {
        let index, known = nominalIndex(self_, m, shape.a, shape.b);
        if known && m.nominals[index].constructors.len == 1 {
            let ctor = m.constructor(m.nominalConstructors(index)[0]);
            record = m.types.node(ctor.payload);
            if matchNominalArgs(m, m.nominals[index], m.types.nominalArguments(shape), params) {
                variables = m.types.list(m.nominals[index].variables);
            }
        }
    }
    if record.tag == types::Tag.record {
        for i in 0..record.b {
            let part = m.types.recordField(record, i as! u32);
            if part.name != member { continue; }
            if applied { return 0; }
            for v, j in variables { if part.ty == v { return params[j]; } }
            if borrowVariable(m, part.ty) { return unknown_borrow; }
            return part.ty;
        }
    }
    let binding = memberBinding(self_, m, ty, member);
    if binding == 0 { return unknown_borrow; }
    if argument.position == 0 { return argumentLoan(self_, m, binding, 0, ty, budget); }
    return memberArgument(self_, m, binding, argument, budget);
}
// A generic for loop asks for drive_steps. Its item is the second
// argument to the consumer. Its result carries the Step state.
fn iteratedItem(m: const Module&, goal: core::Obligation) -> u32 {
    if goal.kind == types::ObligationKind.collection { return goal.result; }
    if goal.kind != types::ObligationKind.field { return 0; }
    let field = m.fieldSpelling(goal.name);
    if !field.present || field.value != "drive_steps" { return 0; }
    return driverItem(m, goal.result);
}
fn driverItem(m: const Module&, ty: u32) -> u32 {
    let driver = m.types.node(ty);
    if driver.tag != types::Tag.function { return 0; }
    let step = m.types.node(driver.a);
    if step.tag != types::Tag.function { return 0; }
    let receive = m.types.node(step.b);
    if receive.tag != types::Tag.function { return 0; }
    return receive.a;
}
// A concrete selection identifies one part of the argument. Its copy
// belongs to this call. An aggregate can contain multiple aliases, and
// copying a view never detaches it from the underlying storage.
fn afterCopy<C>(context: C&, m: const Module&, source: u32, part: u32) -> u32 {
    if part == 0 || part == unknown_borrow || context.copyKeepsLoan(m, source) { return part; }
    return 0;
}
// In `func first rows => rows.at 0` the element and receiver have
// different type variables. Follow member and callee constraints between
// them. The checker works with source types, the emitter with lowered
// types. Both ask their own member resolver when a path reaches a call.
// Zero ends a loan. An unresolved selector conservatively keeps it.
recursive fn projectedLoan<C>(context: C&, m: const Module&, binding: u32, input: u32, output: u32, receiver: u32, budget: i64&, known: const u32[:]) -> u32 {
    if receiver == 0 { return 0; }
    if input == output {
        // Copying an owned row detaches it. A copied view still
        // selects rows from its source, even inside another helper.
        if receiver != unknown_borrow && copiesStorage(m.binding(binding).capability_parameters.direct_op) &&
            !context.copyKeepsLoan(m, receiver) { return 0; }
        return receiver;
    }
    if !borrowVariable(m, output) { return 0; }
    if budget <= 0 { return unknown_borrow; }
    budget -= 1;
    let goals = m.binding(binding).scheme.obligations;
    for goal in m.obligations[goals.start..goals.start + goals.len] {
        let item = iteratedItem(m, goal);
        if item != 0 && goal.ty == input && item != input {
            var part = receiver;
            if receiver != unknown_borrow { part = context.borrowedElement(m, receiver, goal); }
            let carried = inputLoan(context, m, binding, item, output, part, budget, known);
            if carried != 0 { return carried; }
        }
        // In xs.pick ys, the selected method can return a row of ys.
        // Count the receiver as position zero of the curried function.
        if goal.kind == types::ObligationKind.field && item == 0 {
            var arrow = m.types.node(goal.result);
            var position: i64 = 1;
            while arrow.tag == types::Tag.function {
                let parameter = unwrapUsage(m, arrow.a);
                if m.types.node(arrow.a).tag != types::Tag.usage && occurs(m, input, parameter, true, 0) {
                    let result = finalType(m, goal.result);
                    let owner = knownInput(m, binding, goal.ty, known);
                    var part = unknown_borrow;
                    if owner != unknown_borrow && receiver != unknown_borrow {
                        let arg = MemberArgument { position, receiver, parameter != input, knownInput(m, binding, result, known) };
                        part = context.borrowedMember(m, owner, goal.name, goal.ty, true, budget, arg);
                    }
                    let carried = projectedLoan(context, m, binding, result, output, part, budget, known);
                    if carried != 0 { return carried; }
                }
                arrow = m.types.node(arrow.b);
                position += 1;
            }
        }
        // An operator selects a method of its left operand.
        let operator = goal.kind == types::ObligationKind.dispatch;
        if (operator || goal.kind == types::ObligationKind.field) && goal.ty == input {
            let result = finalType(m, goal.result);
            if result == input || !borrowVariable(m, result) { continue; }
            var part = receiver;
            if receiver != unknown_borrow {
                part = context.borrowedMember(m, receiver, goal.name, input, operator || result != goal.result, budget);
                if !operator && result == output && m.binding(binding).capability_parameters.direct_op == squid_check_capability_flow::copied_read {
                    part = afterCopy(context, m, receiver, part);
                }
            }
            let carried = projectedLoan(context, m, binding, result, output, part, budget, known);
            if carried != 0 { return carried; }
        }
        // The method of the left operand can return a part of the right one.
        if operator && goal.other == input && goal.ty != input {
            let selector = knownInput(m, binding, goal.ty, known);
            if selector != unknown_borrow {
                let part = context.borrowedMember(m, selector, goal.name, goal.ty, true, budget, MemberArgument { position: 1, source: receiver, .. });
                let carried = projectedLoan(context, m, binding, finalType(m, goal.result), output, part, budget, known);
                if carried != 0 { return carried; }
            }
        }
        // In `3 + x` it can be a method of the right operand.
        if operator && goal.other == input && goal.ty != input {
            let part = if receiver == unknown_borrow { receiver } else { context.reverseMember(m, receiver, goal.name, budget) };
            let carried = projectedLoan(context, m, binding, finalType(m, goal.result), output, part, budget, known);
            if carried != 0 { return carried; }
        }
        if goal.kind != types::ObligationKind.callee_use { continue; }
        let callee = goal.identity.decl;
        if callee == 0 || callee >= m.bindings.len { continue; }
        let product = m.types.node(goal.ty);
        if product.tag != types::Tag.product { continue; }
        let formal = m.types.list(m.binding(callee).public_variables);
        let actual = m.types.list(types::List { product.a, product.b });
        let result = finalType(m, m.binding(callee).scheme.root);
        for v, i in formal {
            if i >= actual.len || v == result || !occurs(m, input, actual[i], true, 0) { continue; }
            // The collected item can occur inside the result. In
            // Array.collect it is the a in #[a], read by a later .at.
            for r, j in formal {
                if j >= actual.len || actual[j] == input || !occurs(m, r, result, true, 0) { continue; }
                var mapped: u32[16] = [0;16];
                if known.len != 0 {
                    for param, index in actual {
                        if index >= mapped.len { break; }
                        mapped[index] = knownInput(m, binding, param, known);
                    }
                }
                var source = unknown_borrow;
                if actual[i] == input { source = receiver; }
                let part = parameterLoan(context, m, callee, v, r, source, budget, mapped[..]);
                let carried = inputLoan(context, m, binding, actual[j], output, part, budget, known);
                if carried != 0 { return carried; }
            }
        }
    }
    return 0;
}
fn resultBorrowsField(self_: Analyzer&, m: const Module&, binding: u32, actual: u32, variable: u32) -> bool {
    var formal = m.binding(binding).scheme.root;
    var at = actual;
    let mask = readerOwnMask(m, binding);
    var known: u32[16] = [0;16];
    if self_.reader_arity[binding] > 1 {
        for _ in 0..self_.reader_arity[binding] {
            let arrow = m.types.node(formal);
            let signature = m.types.node(at);
            rememberInput(self_, m, binding, unwrapUsage(m, arrow.a), unwrapUsage(m, signature.a), known);
            formal = arrow.b;
            at = signature.b;
        }
        if borrowVariable(m, formal) { rememberInput(self_, m, binding, formal, at, known); }
        formal = m.binding(binding).scheme.root;
        at = actual;
    }
    for pos in 0..self_.reader_arity[binding] {
        let arrow = m.types.node(formal);
        let signature = m.types.node(at);
        formal = arrow.b;
        at = signature.b;
        if pos < 32 && (mask >> (pos as! u32)) & 1 != 0 { continue; }
        let input = unwrapUsage(m, arrow.a);
        if occurs(m, variable, input, true, 0) { continue; }
        let actual_in = unwrapUsage(m, signature.a);
        var budget: i64 = 64;
        if parameterLoan(self_, m, binding, input, variable, actual_in, budget, known[..]) != 0 { return true; }
        if !copiedInput(m, binding, input) && (actual_in == 0 || holdsOwner(self_, m, actual_in)) {
            for iv in m.types.list(m.binding(binding).scheme.variables) {
                if !occurs(m, iv, input, true, 0) { continue; }
                let sub_in = if unwrapUsage(m, input) == iv { actual_in } else if actual_in != 0 { inputVariable(self_, m, input, iv, actual_in) } else { unknown_borrow };
                if sub_in != 0 && sub_in != unknown_borrow && !holdsOwner(self_, m, sub_in) { continue; }
                var sbud: i64 = 64;
                var seen: u64[64] = [0; 64];
                var seen_len: i64 = 0;
                if storedReaches(self_, m, binding, iv, variable, sub_in, sbud, 0, false, seen, seen_len) { return true; }
            }
        }
    }
    return false;
}
fn readerResult(self_: Analyzer&, m: const Module&, binding: u32, actual: u32) -> u32 {
    var to = actual;
    for _ in 0..self_.reader_arity[binding] {
        if to == 0 || to >= m.types.nodes.len || m.types.node(to).tag != types::Tag.function { return 0; }
        to = m.types.node(to).b;
    }
    return to;
}
fn callLoanCompute(self_: Analyzer&, m: const Module&, binding: u32, actual: u32) -> Fact {
    let op = m.binding(binding).capability_parameters.direct_op;
    if copiesStorage(op) {
        let copy = readerResult(self_, m, binding, actual);
        if copy != 0 && !copyKeepsLoan(self_, m, copy) { return deep; }
    }
    let result = declaredResult(self_, m, binding);
    if self_.reader_state[binding] == 2 && lentHereCompute(self_, m, binding, actual) { return loanFact(self_, m, result); }
    let scheme = m.bindings[binding].scheme;
    if scheme.obligations.len == 0 || scheme.variables.len == 0 { return deep; }
    let to = readerResult(self_, m, binding, actual);
    if to == 0 || !holds(self_, m, to) { return deep; }
    let vars = m.types.list(scheme.variables);
    var out: u32[16] = [0; 16];
    var bound: bool[16] = [false; 16];
    if vars.len <= 16 { matchParamShape(m, vars, result, to, out, bound, 0); }
    for variable, i in vars {
        if !instanceOwns(self_, m, result, to, variable) { continue; }
        var target: u32 = 0;
        if result == variable { target = to; }
        else if i < 16 && bound[i] { target = out[i]; }
        var seen = dictionary<u64, bool> {};
        if instanceOwns(self_, m, result, to, variable, true) && resultBorrowsField(self_, m, binding, actual, variable) { return loanFact(self_, m, result); }
        let loan = selectedLoan(self_, m, binding, variable, target, seen, 0);
        if loan == deep { continue; }
        if result == variable { return loan; }
        return none;
    }
    return deep;
}
fn callLoan(self_: Analyzer&, m: const Module&, binding: u32, actual: u32) -> Fact {
    if binding == 0 || binding >= self_.reader_state.len { return deep; }
    reader(self_, m, binding);
    if self_.reader_state[binding] != 2 && m.bindings[binding].scheme.obligations.len == 0 { return deep; }
    if self_.hidden_inputs.len != 0 { return callLoanCompute(self_, m, binding, actual); }
    let key = ((binding as u64) << 32) | (actual as u64);
    let cached .= self_.lent_cache.get(key);
    if cached { let answer: Fact = cached; return answer; }
    let answer = callLoanCompute(self_, m, binding, actual);
    self_.lent_cache.insert(key, answer);
    return answer;
}
fn lentHere(self_: Analyzer&, m: const Module&, binding: u32, actual: u32) -> bool {
    return callLoan(self_, m, binding, actual) != deep;
}
// The function type a callee is used at: a reference's own type, or for
// `value.member` the member's type with the value as its first parameter.
fn calleeType(m: const Module&, node: u32) -> u32 {
    if m.node(node).tag == core::Tag.project { return m.dispatchSignature(node); }
    return m.typeOf(node);
}
// The type that a record gives its field `node`, or 0. The type of the use can
// list every effect of the place around the call.
fn fieldType(m: const Module&, node: u32) -> u32 {
    let n = m.node(node);
    if n.tag != core::Tag.project { return 0; }
    let name = if m.node(n.a).tag == core::Tag.reference { m.localBinding(n.a) } else { 0 as u32 };
    let ty = plainType(m, if name != 0 { m.binding(name).ty } else { m.typeOf(n.a) });
    return recordSlot(m, ty, m.projection(n.b).field);
}
// A reference to, or a member projection of, a generic function that
// returns what it was lent, where that holds an array and the function is
// not being called in full: its value would be a function whose result is
// not the caller's alone.
// A constructor, a primitive or an effect operation used as a value: it
// keeps its argument, in its result or in a handler, so it may not be one
// where that owns an array.
// Whether the function being read is one that may keep what it was lent:
// a `lent` function or an entry, outside any closure in it.
fn keeping(self_: const Analyzer&) -> bool {
    return self_.function_roots.len != 0 && self_.keeps_root != 0 && self_.function_roots[self_.function_roots.len - 1] == self_.keeps_root;
}
// Whether a caller would take the result of a function value of type `ty`,
// given all its arguments, to be its own: it owns an array and has no part
// that borrows. A call through a function value whose result borrows
// shares its arguments and is not unique, whatever the function does.
fn finalOwns(self_: Analyzer&, m: const Module&, ty: u32) -> bool {
    let result = finalType(m, ty);
    return result != ty && owns(self_, m, result) && !lends(self_, m, result);
}
// An argument of a call that only borrows. A closure written as the
// argument holds what it captured for the length of the call: nothing
// the callee does can keep a function it was lent, unless its result
// borrows (`holder`). So what it captured is unique again afterwards.
recursive fn lend(self_: Analyzer&, m: const Module&, child: u32, holder: bool, lends_to: u32, brief: bool) -> Value {
    let from = self_.captured.len;
    if !holder && m.node(child).tag == core::Tag.closure {
        for binding in m.closureCaptures(child) {
            if local(self_, binding) && self_.facts[binding] != spent {
                self_.captured.push(Captured {
                    binding: binding, fact: self_.facts[binding], stamp: 0,
                    pre_stamp: self_.touch[binding], kills: self_.kills[binding], ..
                });
            }
        }
    }
    // The call keeps nothing: what this argument's own call borrowed is
    // gone when the call has run.
    // A call that keeps its arguments in its result hands on where that
    // result goes.
    if !holder || brief { self_.brief_node = child; } else if lends_to != 0 { self_.let_node = child; self_.let_holder = lends_to; }
    let value = visit(self_, m, child);
    if value.fact == once && !self_.heads[child] { rejectSubject(self_, m, child, core::Code.stream_escape, value.origin); }
    self_.brief_node = 0;
    self_.let_node = 0;
    for at in from..self_.captured.len { self_.captured[at].stamp = self_.touch[self_.captured[at].binding]; }
    if value.origin != 0 && local(self_, value.origin) {
        self_.arguments_held.push(value.origin);
        var held_place = Place { binding: value.origin, .. };
        let src, found = source(self_, m, child);
        if found && src.binding == value.origin { held_place = src; }
        self_.argument_places.push(held_place);
    }
    if holder {
        if lends_to != 0 && (value.fact == once || pushSource(self_, m, m.typeOf(child))) && bindReader(self_, m, child, value.origin, lends_to, true) { return value; }
        held(self_, m, child, value, lends_to, brief);
    }
    return value;
}
// Whether a call that keeps `kept` can keep views of arrays that the argument
// `child` itself owns.
fn argumentShown(self_: Analyzer&, m: const Module&, child: u32, kept: KeptViews, position: i64) -> bool {
    let shown = kept.given || (position < 32 && (kept.unseen >> (position as! u32)) & 1 != 0);
    return shown && kept.by != Keeps.nothing && owns(self_, m, m.typeOf(child));
}
// For an argument that the call was already taken to share.
fn keepArgument(self_: Analyzer&, m: const Module&, child: u32, kept: KeptViews, position: i64) {
    let stored = argumentShown(self_, m, child, kept, position);
    if self_.dry || kept.by == Keeps.nothing || (!stored && !argumentKept(self_, m, child)) { return; }
    let target, found = source(self_, m, child);
    if found { keepForGood(self_, target.binding); escape(self_, Value { origin: target.binding, .. }); }
    keepSources(self_, m, child, stored, kept.by);
}
// The same for a call that may leave views of the argument in a handler: they
// stay after the call, whatever its result is.
recursive fn lendTo(self_: Analyzer&, m: const Module&, child: u32, holder: bool, lends_to: u32, brief: bool, kept: KeptViews, position: i64) -> Value {
    let stored = argumentShown(self_, m, child, kept, position);
    if kept.by == Keeps.nothing || (!stored && !argumentKept(self_, m, child)) { return lend(self_, m, child, holder, lends_to, brief); }
    let ty = m.typeOf(child);
    let target, found = place(self_, m, child);
    if !found || !local(self_, target.binding) || (lends(self_, m, ty) && !owns(self_, m, ty)) {
        let given = lend(self_, m, child, true, 0, false);
        keepForGood(self_, given.origin);
        keepSources(self_, m, child, stored, kept.by);
        return given;
    }
    // The views in it may stay, but nothing keeps its own arrays.
    let value = lend(self_, m, child, holder, lends_to, brief);
    keepLoans(self_, target.binding, true);
    keepSources(self_, m, child, stored, kept.by);
    return value;
}
// The result of a call may hold `value`, its argument at `child`. Bound by
// a `let`, that name borrows it and gives it back, at once when nothing
// reads the name. Gone with the expression around the call, it is given
// back there. Otherwise it is shared for good.
fn held(self_: Analyzer&, m: const Module&, child: u32, value: Value, lends_to: u32, brief: bool) {
    if value.origin == 0 { return; }
    if lends_to != 0 {
        borrow(self_, m, lends_to, value.origin, child);
        if local(self_, lends_to) && !self_.ever_read[lends_to] && self_.loan_holds[lends_to] != 0 { setLoanEnded(self_, lends_to, true); }
        return;
    }
    if brief && local(self_, value.origin) && self_.facts[value.origin] != spent {
        let fact = self_.facts[value.origin];
        let target, found = place(self_, m, child);
        if found && target.binding == value.origin && target.len != 0 && target.len <= 8 {
            let part = partFact(self_, fact, target.fields[..target.len]);
            set(self_, value.origin, replace(self_, fact, target.fields[..target.len], none));
            self_.briefs.push(Captured { binding: value.origin, fact: part, stamp: self_.touch[value.origin], kills: self_.kills[value.origin], field_len: target.len as! u8, fields: target.fields, .. });
            return;
        }
        set(self_, value.origin, none);
        self_.briefs.push(Captured { binding: value.origin, fact: fact, stamp: self_.touch[value.origin], kills: self_.kills[value.origin], .. });
        return;
    }
    escape(self_, value);
}
// Gives back what was borrowed since `base` for values that are gone now.
fn endBriefs(self_: Analyzer&, base: i64) {
    restoreBriefs(self_, base);
    self_.briefs.resize(base);
}
// One expression can read a binding twice. The oldest loan saved
// the original fact. Restore it last, after the nested readers.
fn restoreBriefs(self_: Analyzer&, base: i64) {
    var at = self_.briefs.len;
    while at > base {
        at -= 1;
        let entry = self_.briefs[at];
        if self_.kept[entry.binding] || self_.facts[entry.binding] == spent { continue; }
        if entry.field_len != 0 {
            if self_.kills[entry.binding] == entry.kills {
                let path = entry.fields[..(entry.field_len as i64)];
                let cur = self_.facts[entry.binding];
                if partFact(self_, cur, path) == none {
                    set(self_, entry.binding, replace(self_, cur, path, entry.fact));
                }
            }
        } else if self_.touch[entry.binding] == entry.stamp {
            set(self_, entry.binding, entry.fact);
        }
    }
}
// A one-field write proves this is a physical field, even when the
// record is still open. Reading back its scalar replacement does not
// observe storage carried over from the old record.
fn readsWrittenScalar(m: const Module&, id: u32) -> bool {
    let n = m.node(id);
    let binding = m.localBinding(n.a);
    if binding == 0 { return false; }
    let init = m.binding(binding).initializer;
    if init == 0 || m.node(init).tag != core::Tag.update { return false; }
    let field = m.projection(n.b).field;
    if field == 0 || m.updateRootField(init) != field { return false; }
    let info = m.updateInfo(init);
    if info.selectors.len + info.path.len != 1 { return false; }
    let ty = m.typeOf(info.value);
    if ty == 0 { return false; }
    let tag = m.types.node(ty).tag;
    return tag == types::Tag.boolean || types::isNumeric(tag);
}

// Reads `child`, which a field or an element of type `ty` is read out of.
// A plain value keeps nothing of `child`, so what a call borrowed for
// `child` is given back; anything else stands for `child` in what is
// around it.
recursive fn receiver(self_: Analyzer&, m: const Module&, child: u32, ty: u32, brief: bool, lends_to: u32) -> Value {
    if ty == 0 || !holds(self_, m, ty) {
        let ends = self_.briefs.len;
        self_.brief_node = child;
        self_.base_node = child;
        let value = visit(self_, m, child);
        self_.brief_node = 0;
        self_.base_node = 0;
        endBriefs(self_, ends);
        return value;
    }
    if brief { self_.brief_node = child; } else if lends_to != 0 { self_.let_node = child; self_.let_holder = lends_to; }
    self_.base_node = child;
    let value = visit(self_, m, child);
    self_.brief_node = 0;
    self_.let_node = 0;
    self_.base_node = 0;
    return value;
}
fn giveBack(self_: Analyzer&, base: i64, brief_base: i64 = -1) {
    for at in base..self_.captured.len {
        let entry = self_.captured[at];
        // Only if nothing else happened to the local since.
        if !self_.kept[entry.binding] && self_.touch[entry.binding] == entry.stamp && self_.facts[entry.binding] != spent {
            let after_kills = self_.kills[entry.binding];
            set(self_, entry.binding, entry.fact);
            if brief_base >= 0 {
                for bi in brief_base..self_.briefs.len {
                    if self_.briefs[bi].binding == entry.binding &&
                        self_.briefs[bi].kills == entry.kills &&
                        (self_.briefs[bi].field_len != 0 || self_.briefs[bi].stamp == entry.pre_stamp) {
                        self_.briefs[bi].kills = after_kills;
                        self_.briefs[bi].stamp = self_.touch[entry.binding];
                    }
                }
            }
        }
    }
    self_.captured.resize(base);
}
// Whether `node` reads a function the function was lent: a parameter it
// does not own, or a capture, that can hold one. Keeping it would keep
// what the function captured shared after the call that lent it.
fn lentHolder(self_: Analyzer&, m: const Module&, node: u32) -> bool {
    if !calls(self_, m, m.typeOf(node)) { return false; }
    let target, found = place(self_, m, node);
    if !found || !local(self_, target.binding) { return false; }
    if self_.function_roots.len != 0 && self_.home[target.binding] != self_.function_roots[self_.function_roots.len - 1] { return true; }
    return m.bindings[target.binding].kind == iface::Kind.parameter && !unique(self_.facts[target.binding]);
}
// Whether one of the arguments of the call or application `id` names a
// `lent` or entry function. Such an argument is not a use of the function
// as a value that anything relies on.
fn lentArgument(self_: Analyzer&, m: const Module&, id: u32) -> bool {
    var found = false;
    if m.node(id).tag == core::Tag.call {
        for child in m.call(id).arguments { if lentFunction(self_, m, child) { self_.lent_arguments[child] = true; found = true; } }
        return found;
    }
    var cursor = id;
    var steps: i64 = 0;
    while steps < 64 && m.node(cursor).tag == core::Tag.apply {
        let child = m.node(cursor).b;
        if lentFunction(self_, m, child) { self_.lent_arguments[child] = true; found = true; }
        cursor = m.node(cursor).a;
        steps += 1;
    }
    return found;
}
fn lentFunction(self_: Analyzer&, m: const Module&, node: u32) -> bool {
    if m.node(node).tag != core::Tag.reference { return false; }
    if m.types.node(m.typeOf(node)).tag != types::Tag.function { return false; }
    let named = calleeBinding(self_, m, node);
    if named == 0 { return false; }
    let kind = m.bindings[named].kind;
    if kind == iface::Kind.local || kind == iface::Kind.parameter { return false; }
    return !trusted(self_, m, named);
}
// Gives every name `pattern` binds a value of its own.
recursive fn ownPattern(self_: Analyzer&, m: const Module&, pattern: u32, depth: i64) {
    if pattern == 0 || pattern >= m.patterns.len || depth > 64 { return; }
    let shape = m.pattern(pattern);
    if storage::isShared(m.types, shape.ty) { return; }
    if shape.tag == core::PatternTag.bind { define(self_, shape.a, deep); return; }
    if shape.tag == core::PatternTag.product { for child in m.patternChildren(pattern) { ownPattern(self_, m, child, depth + 1); } return; }
    if shape.tag == core::PatternTag.constructor || shape.tag == core::PatternTag.record_payload { ownPattern(self_, m, shape.b, depth + 1); }
}
// Unpacks per-field record ownership (`first_record`) and `shell` facts when destructuring.
recursive fn ownPatternWithFact(self_: Analyzer&, m: const Module&, pattern: u32, fact: Fact, depth: i64) {
    if pattern == 0 || pattern >= m.patterns.len || depth > 64 { return; }
    if fact == deep { ownPattern(self_, m, pattern, depth); return; }
    if fact != shell && !(fact >= first_record && fact < spent) { return; }
    let shape = m.pattern(pattern);
    if storage::isShared(m.types, shape.ty) { return; }
    if shape.tag == core::PatternTag.bind { define(self_, shape.a, fact); return; }
    if shape.tag == core::PatternTag.constructor { ownPatternWithFact(self_, m, shape.b, fact, depth + 1); return; }
    if shape.tag == core::PatternTag.product {
        if fact < first_record { return; }
        let rec = m.types.node(shape.ty);
        if rec.tag != types::Tag.record { return; }
        let pchildren = m.patternChildren(pattern);
        let n = min<i64>(rec.b as i64, pchildren.len);
        for i in 0..n {
            let ffact = partFact(self_, fact, [m.types.recordField(rec, i as u32).name]);
            ownPatternWithFact(self_, m, pchildren[i], ffact, depth + 1);
        }
        return;
    }
    if shape.tag == core::PatternTag.record_payload {
        if fact < first_record { return; }
        let rec = m.types.node(shape.ty);
        if rec.tag != types::Tag.record { return; }
        if shape.b != 0 && m.pattern(shape.b).tag == core::PatternTag.product {
            let pchildren = m.patternChildren(shape.b);
            let n = min<i64>(rec.b as i64, pchildren.len);
            for i in 0..n {
                let ffact = partFact(self_, fact, [m.types.recordField(rec, i as u32).name]);
                ownPatternWithFact(self_, m, pchildren[i], ffact, depth + 1);
            }
        } else if rec.b == 1 {
            let ffact = partFact(self_, fact, [m.types.recordField(rec, 0).name]);
            ownPatternWithFact(self_, m, shape.b, ffact, depth + 1);
        }
    }
}
// A binding that flows through a branch merge or loop carry can outlive
// the statements that read it here. Leave those loans conservative.
recursive fn patternReaders(self_: Analyzer&, m: const Module&, pattern: u32, depth: i64) -> bool {
    if pattern == 0 || pattern >= m.patterns.len || depth > 64 { return false; }
    let shape = m.pattern(pattern);
    match shape.tag {
        wildcard, constant, value => {},
        bind => {
            if !patternRetainsCollectionStorage(self_, m, pattern, depth) { return true; }
            if !local(self_, shape.a) || self_.flows[shape.a] { return false; }
            if self_.ever_read[shape.a] { self_.children.push(shape.a); }
        },
        constructor, record_payload => { return shape.b == 0 || patternReaders(self_, m, shape.b, depth + 1); },
        // Reading plain elements finishes the loan with the initializer.
        // Preserve the conservative path for aliases, including rest views.
        collection => { return !patternRetainsCollectionStorage(self_, m, pattern, depth); },
        product => {
            for child in m.patternChildren(pattern) {
                if !patternReaders(self_, m, child, depth + 1) { return false; }
            }
        },
        _ => { return false; }
    }
    return true;
}
// Whether destructuring a collection with `pattern` retains a view or storage-holding
// reference back into the scrutinee container.
recursive fn patternRetainsCollectionStorage(self_: Analyzer&, m: const Module&, pattern: u32, depth: i64) -> bool {
    if pattern == 0 || pattern >= m.patterns.len || depth > 64 { return true; }
    let shape = m.pattern(pattern);
    match shape.tag {
        wildcard, constant, value => { return false; },
        bind => { return holds(self_, m, shape.ty) || openType(self_, m, shape.ty) || isNonUniqueStorage(m, shape.ty); },
        product => {
            for child in m.patternChildren(pattern) {
                if patternRetainsCollectionStorage(self_, m, child, depth + 1) { return true; }
            }
            return false;
        },
        constructor, record_payload => { return patternRetainsCollectionStorage(self_, m, shape.b, depth + 1); },
        collection => {
            let children = m.patternChildren(pattern);
            for child, idx in children {
                if shape.c != 0 && (idx as u32) + 1 == shape.c {
                    let rp = m.pattern(child);
                    if rp.tag == core::PatternTag.wildcard { continue; }
                    if storage::isOwnedSeq(m.types, rp.ty) {
                        if !storage::isShared(m.types, shape.ty) && elementHolds(self_, m, rp.ty) { return true; }
                        continue;
                    }
                    return true;
                }
                if patternRetainsCollectionStorage(self_, m, child, depth + 1) { return true; }
            }
            return false;
        },
        _ => { return true; },
    }
}
// Gives any `~[T]` rest slice bound inside a collection pattern its own fresh container fact.
recursive fn defineCollectionRestPatterns(self_: Analyzer&, m: const Module&, pattern: u32, depth: i64) {
    if pattern == 0 || pattern >= m.patterns.len || depth > 64 { return; }
    let shape = m.pattern(pattern);
    if shape.tag == core::PatternTag.product {
        for child in m.patternChildren(pattern) { defineCollectionRestPatterns(self_, m, child, depth + 1); }
        return;
    }
    if shape.tag == core::PatternTag.constructor || shape.tag == core::PatternTag.record_payload {
        defineCollectionRestPatterns(self_, m, shape.b, depth + 1);
        return;
    }
    if shape.tag == core::PatternTag.collection {
        let children = m.patternChildren(pattern);
        for child, idx in children {
            if shape.c != 0 && (idx as u32) + 1 == shape.c {
                let rp = m.pattern(child);
                if rp.tag == core::PatternTag.bind && storage::isOwnedSeq(m.types, rp.ty) {
                    define(self_, rp.a, freshContainer(self_, m, rp.ty, false));
                }
            } else {
                defineCollectionRestPatterns(self_, m, child, depth + 1);
            }
        }
    }
}
// Where to point for a value that is not its holder's own: the part of
// the record it was built from that something else holds, if one is known.
fn culprit(self_: const Analyzer&, m: const Module&, node: u32) -> u32 {
    var at = node;
    for step in 0..8 {
        if at == 0 || at >= m.nodes.len { return node; }
        let n = m.node(at);
        var literal = at;
        if n.tag == core::Tag.return_ && n.a != 0 { at = n.a; continue; }
        if n.tag == core::Tag.reference {
            let target = m.reference(at);
            if self_.explain && (target.unit == 0 || target.unit == m.unit) && local(self_, target.binding) && self_.killer[target.binding] != 0 { return self_.killer[target.binding]; }
            if (target.unit != 0 && target.unit != m.unit) || !local(self_, target.binding) || self_.blame[target.binding] == 0 { return at; }
            literal = self_.blame[target.binding];
        }
        if literal < m.nodes.len && m.node(literal).tag == core::Tag.construct && m.node(literal).b != 0 { literal = m.node(literal).b; }
        let found .= self_.culprits.get(literal);
        // Only a part that was never the record's own explains it; a local
        // that was shared after it was bound is named where it is used.
        if !found { return at; }
        let part: u32 = found;
        at = part;
    }
    return at;
}
fn keeperValue(self_: Analyzer&, m: const Module&, node: u32, ty: u32) {
    var result = ty;
    var takes = false;
    var sinks = false;
    var steps: i64 = 0;
    while steps < 64 && result != 0 && result < m.types.nodes.len && m.types.node(result).tag == types::Tag.function {
        let parameter = m.types.node(result).a;
        takes = takes || owns(self_, m, parameter);
        sinks = sinks || lends(self_, m, parameter);
        result = m.types.node(result).b;
        steps += 1;
    }
    var keeps = owns(self_, m, result);
    if m.node(node).tag == core::Tag.primitive_function { keeps = keeps || (takes && sinks); } else { keeps = keeps || takes; }
    if keeps { reject(self_, m, node, core::Code.lent_result_value); }
}
fn finalType(m: const Module&, ty: u32) -> u32 {
    var result = ty;
    while result != 0 && result < m.types.nodes.len && m.types.node(result).tag == types::Tag.function { result = m.types.node(result).b; }
    return result;
}
struct CallbackInputs {
    data: bool = false,
    owned: bool = false,
    supplied: bool = false
}
fn callbackInputs(self_: Analyzer&, m: const Module&, root: u32, result: u32, variable: u32, supplied_before: i64 = -1) -> CallbackInputs {
    var inputs = CallbackInputs {};
    var parameter = root;
    var pos: i64 = 0;
    while parameter != result {
        let arrow = m.types.node(parameter);
        if containsData(self_, m, variable, arrow.a) {
            inputs.data = true;
            if unwrapUsage(m, arrow.a) != arrow.a { inputs.owned = true; }
        // The step of a stream receives its state by ownership at
        // traversal. It does not supply a saved result to the factory.
        } else if (supplied_before < 0 || (pos < supplied_before && arrow.b != result)) &&
                calls(self_, m, arrow.a) && occurs(m, variable, arrow.a, false, 0) &&
                !pushSource(self_, m, parameter) {
            inputs.supplied = true;
        }
        parameter = arrow.b;
        pos += 1;
    }
    return inputs;
}
// Borrowed data is visible to the caller. A value transferred to a
// factory, or supplied by another function, can be hidden in a callback.
fn findHiddenInputs(self_: Analyzer&, m: const Module&, binding: u32) {
    let scheme = m.bindings[binding].scheme;
    let result = finalType(m, scheme.root);
    if !calls(self_, m, result) { return; }
    for variable in m.types.list(scheme.variables) {
        let inputs = callbackInputs(self_, m, scheme.root, result, variable);
        if inputs.owned || (inputs.supplied && !inputs.data) { self_.hidden_inputs.push(variable); }
    }
}
fn hiddenStorage(self_: Analyzer&, m: const Module&, ty: u32) -> bool {
    for variable in self_.hidden_inputs {
        if containsData(self_, m, variable, ty) { return true; }
    }
    return false;
}
// A function supplied to a partial application may run only once.
// Its result must not become a fresh result at every later invocation.
fn checkPartialFactory(self_: Analyzer&, m: const Module&, id: u32, binding: u32, actual: u32, count: i64) {
    let scheme = m.bindings[binding].scheme;
    if scheme.variables.len == 0 { return; }
    let result = finalType(m, scheme.root);
    for variable in m.types.list(scheme.variables) {
        if !occurs(m, variable, result, true, 0) { continue; }
        let inputs = callbackInputs(self_, m, scheme.root, result, variable, count);
        if inputs.supplied && instanceOwns(self_, m, scheme.root, actual, variable, true) {
            reject(self_, m, id, core::Code.lent_result_value);
            return;
        }
    }
}
// A type parameter of a record can occur solely in the types of its
// callbacks, as with a codec that decodes an A but stores no A.
fn containsData(self_: Analyzer&, m: const Module&, variable: u32, ty: u32) -> bool {
    if !occurs(m, variable, ty, true, 0) { return false; }
    return partsIn(self_, m, ty, Part.parameter, [variable], [true], 0);
}
// A callback may be invoked more than once. Its factory cannot
// turn a transferred state or a value supplied once by another
// function into a fresh result at every call.
fn checkFactoryCapture(self_: Analyzer&, m: const Module&, id: u32, captured: u32) {
    let ty = finalType(m, m.typeOf(id));
    for variable in self_.hidden_inputs {
        if containsData(self_, m, variable, m.binding(captured).ty) && occurs(m, variable, ty, true, 0) {
            rejectSubject(self_, m, id, core::Code.result_not_owned, captured);
            return;
        }
    }
}
struct CallbackWalk {
    captured: bool = false,
    transferred: bool = false,
    seen: dictionary<u64, bool> = dictionary<u64, bool> {}
}
// A callback inside an aggregate has the same result contract as a
// first-class function. A generic step that stores its borrowed item
// in the result would lose that fact when unpacked from a consumer.
recursive fn storedReader(self_: Analyzer&, m: const Module&, ty: u32, variable: u32, walk: CallbackWalk&, depth: i64) -> bool {
    if ty == 0 || ty >= m.types.nodes.len || !occurs(m, variable, ty, false, 0) { return false; }
    // A recursive nominal can reach the same callback more than once.
    if depth > 64 { return true; }
    let key = ((ty as u64) << 32) | variable;
    let known .= walk.seen.get(key);
    if known { return false; }
    walk.seen.insert(key, true);
    let n = m.types.node(ty);
    if n.tag == types::Tag.function {
        let mask = typeTaking(m, ty);
        let arity = (mask >> 32) as i64;
        var parameter = ty;
        var taken = false;
        for pos in 0..arity {
            let arrow = m.types.node(parameter);
            if occurs(m, variable, arrow.a, true, 0) || yieldsVariable(self_, m, variable, arrow.a) {
                if ((mask >> (pos as u32)) & 1) == 0 { return keeps(m, ty, arity, variable); }
                taken = true;
            }
            parameter = arrow.b;
        }
        // A stored function may also be applied one argument at a time.
        if arity > 1 && occurs(m, variable, parameter, true, 0) {
            let inputs = callbackInputs(self_, m, ty, parameter, variable, arity - 1);
            if inputs.supplied { return true; }
        }
        // A seed transferred alongside a step can be given back to
        // the step by ownership. It cannot also be captured (checked
        // at the declaration by checkFactoryCapture).
        if walk.captured && !(taken && walk.transferred) && occurs(m, variable, parameter, true, 0) { return true; }
        return storedReader(self_, m, parameter, variable, walk, depth + 1);
    }
    if n.tag == types::Tag.usage || n.tag == types::Tag.array { return storedReader(self_, m, n.a, variable, walk, depth + 1); }
    if n.tag == types::Tag.product {
        for item in m.types.list(types::List { n.a, n.b }) {
            if storedReader(self_, m, item, variable, walk, depth + 1) { return true; }
        }
    }
    if n.tag == types::Tag.record {
        for index in 0..n.b {
            if storedReader(self_, m, m.types.recordField(n, index).ty, variable, walk, depth + 1) { return true; }
        }
    }
    if n.tag == types::Tag.nominal {
        for arg in m.types.nominalArguments(n) {
            if storedReader(self_, m, arg, variable, walk, depth + 1) { return true; }
        }
        let index, found = nominalIndex(self_, m, n.a, n.b);
        if !found || !calls(self_, m, ty) { return false; }
        let nominal = m.nominal(index);
        var matched: u32[16] = [0; 16];
        if !matchNominalArgs(m, nominal, m.types.nominalArguments(n), matched) { return true; }
        for formal, i in m.types.list(nominal.variables) {
            if !occurs(m, variable, matched[i], false, 0) { continue; }
            for constructor in m.nominalConstructors(index) {
                if storedReader(self_, m, m.constructor(constructor).payload, formal, walk, depth + 1) { return true; }
            }
        }
    }
    return false;
}
// A generic state stops being private if a second parameter can
// inspect it. Check the concrete item and state at instantiation.
fn checkDriverUse(self_: Analyzer&, m: const Module&, id: u32, root: u32, actual: u32) {
    var ty = root;
    var at = actual;
    while ty != 0 && at != 0 && at < m.types.nodes.len {
        let arrow = m.types.node(ty);
        if arrow.tag != types::Tag.function || m.types.node(at).tag != types::Tag.function { return; }
        if pushSource(self_, m, ty) {
            if !exposesStreamState(self_, m, at) { return; }
            let state = unwrapUsage(m, m.types.node(arrow.a).a);
            var prior = root;
            while prior != ty {
                let input = m.types.node(prior).a;
                if !pushSource(self_, m, input) && hasOwnCallback(m, input, 0) && occurs(m, state, input, false, 0) {
                    reject(self_, m, id, core::Code.stream_state);
                    return;
                }
                prior = m.types.node(prior).b;
            }
            return;
        }
        ty = arrow.b;
        at = m.types.node(at).b;
    }
}
// A field obligation can also be satisfied by a method. In that case
// the result could alias *any* sibling, so the open transfer above
// needs a physical slot in the caller's concrete input.
fn checkResultFields(self_: Analyzer&, m: const Module&, id: u32, binding: u32, actual: u32, result: u32) {
    let scheme = m.binding(binding).scheme;
    var mask = readerOwnMask(m, binding);
    var formal = scheme.root;
    var at = actual;
    var position: i64 = 0;
    while mask != 0 && m.types.node(formal).tag == types::Tag.function {
        let arrow = m.types.node(formal);
        let input = unwrapUsage(m, arrow.a);
        let signature = m.types.node(at);
        if (mask & 1) != 0 && borrowVariable(m, input) {
            for goal in m.obligations[scheme.obligations.start..scheme.obligations.start + scheme.obligations.len] {
                if !resultFieldGoal(self_, m, goal, input, result, binding, position) { continue; }
                var receiver: u32 = 0;
                if m.node(id).tag == core::Tag.call && position < m.call(id).arguments.len {
                    receiver = unwrapUsage(m, m.typeOf(m.call(id).arguments[position]));
                } else if signature.tag == types::Tag.function {
                    receiver = unwrapUsage(m, signature.a);
                }
                if recordSlot(m, receiver, goal.name) != 0 || isNominalPhysicalField(self_, m, receiver, goal.name) { continue; }
                reject(self_, m, id, core::Code.own_argument);
                return;
            }
        }
        formal = arrow.b;
        if signature.tag == types::Tag.function { at = signature.b; }
        position += 1;
        mask >>= 1;
    }
}
fn checkCallbackResult(self_: Analyzer&, m: const Module&, id: u32, binding: u32, actual: u32) {
    if self_.dry || binding == 0 || binding >= m.bindings.len { return; }
    let scheme = m.bindings[binding].scheme;
    if scheme.variables.len == 0 { return; }
    let result = finalType(m, scheme.root);
    if scheme.obligations.len != 0 && m.types.node(result).tag == types::Tag.record {
        checkResultFields(self_, m, id, binding, actual, result);
    }
    if m.types.node(result).tag == types::Tag.nominal { checkDriverUse(self_, m, id, scheme.root, actual); }
    if !calls(self_, m, result) { return; }
    for variable in m.types.list(scheme.variables) {
        if !occurs(m, variable, result, false, 0) || !instanceOwns(self_, m, scheme.root, actual, variable, true) { continue; }
        let inputs = callbackInputs(self_, m, scheme.root, result, variable);
        var walk = CallbackWalk { captured: inputs.data, transferred: inputs.owned && occurs(m, variable, result, true, 0), .. };
        if storedReader(self_, m, result, variable, walk, 0) {
            reject(self_, m, id, core::Code.lent_result_value);
            return;
        }
    }
}
fn lentValue(self_: Analyzer&, m: const Module&, node: u32) {
    let binding = calleeBinding(self_, m, node);
    if binding == 0 { return; }
    let actual = calleeType(m, node);
    if lentHere(self_, m, binding, actual) { reject(self_, m, node, core::Code.lent_result_value); }
    // A reference used as a callback has to own its result at every
    // specialization. Recheck it where the result type becomes concrete.
    if !self_.dry && !self_.heads[node] && m.node(node).tag == core::Tag.reference &&
        m.bindings[binding].scheme.variables.len != 0 && m.types.node(actual).tag == types::Tag.function &&
        openType(self_, m, finalType(m, actual)) && (self_.reader_state[binding] == 2 || m.bindings[binding].scheme.obligations.len != 0) {
        self_.reader_values.push(node);
    }
    if !self_.dry && !self_.heads[node] && (self_.hidden_inputs.len != 0 || finalOwns(self_, m, actual)) && !pushSource(self_, m, actual) {
        checkPartialFactory(self_, m, node, binding, actual, 32);
    }
}
// Which parameters a function of type `ty` takes over, and how many it
// has: the count above bit 32, one bit a parameter below.
fn typeTaking(m: const Module&, ty: u32) -> u64 {
    var mask: u32 = 0;
    var arity: u64 = 0;
    var cursor = ty;
    while arity < 32 && cursor != 0 && cursor < m.types.nodes.len && m.types.node(cursor).tag == types::Tag.function {
        let parameter = m.types.node(cursor).a;
        if parameter < m.types.nodes.len && m.types.node(parameter).tag == types::Tag.usage && m.types.node(parameter).b == types::usageCode(squid_parse_ast::usagekind_own) { mask |= (1 as u32) << (arity as! u32); }
        arity += 1;
        cursor = m.types.node(cursor).b;
    }
    return (arity << 32) | mask;
}
// What a member takes over. A function declaration records it, also for
// constants such as `const Bag.again = Bag.grow` that name one. Any other
// constant has only its type to say so, and the signature the checker
// wrote for the use covers members with no binding.
fn memberTaking(self_: const Analyzer&, m: const Module&, named: u32, signature: u32) -> u64 {
    var current = named;
    for step in 0..8 {
        if current == 0 || current >= m.bindings.len { break; }
        let member = m.bindings[current];
        if member.capability_parameters.own != 0 {
            return ((member.capability_parameters.own_count as u64) << 32) | member.capability_parameters.own;
        }
        current = aliased(self_, m, current);
    }
    if named != 0 {
        let taking = typeTaking(m, m.bindings[named].scheme.root);
        if (taking as! u32) != 0 { return taking; }
    }
    return typeTaking(m, signature);
}
// Whether `ty` contains a function type with an `own` parameter.
recursive fn hasOwnCallback(m: const Module&, ty: u32, depth: i64) -> bool {
    if depth > 32 || ty == 0 || ty >= m.types.nodes.len { return true; }
    let n = m.types.node(ty);
    if n.tag == types::Tag.function {
        if n.a < m.types.nodes.len && m.types.node(n.a).tag == types::Tag.usage && m.types.node(n.a).b == types::usageCode(squid_parse_ast::usagekind_own) {
            return true;
        }
        return hasOwnCallback(m, n.a, depth + 1) || hasOwnCallback(m, n.b, depth + 1);
    }
    if n.tag == types::Tag.usage || n.tag == types::Tag.array {
        return hasOwnCallback(m, n.a, depth + 1);
    }
    if n.tag == types::Tag.product {
        for item in m.types.list(types::List { start: n.a, len: n.b }) {
            if hasOwnCallback(m, item, depth + 1) { return true; }
        }
        return false;
    }
    if n.tag == types::Tag.record {
        for index in 0..n.b {
            if hasOwnCallback(m, m.types.recordField(n, index).ty, depth + 1) { return true; }
        }
        return false;
    }
    if n.tag == types::Tag.nominal {
        for arg in m.types.nominalArguments(n) {
            if hasOwnCallback(m, arg, depth + 1) { return true; }
        }
        return false;
    }
    return false;
}
// Whether a scheme type contains concrete owning storage nested inside an array/storage container.
recursive fn hasConcreteNestedOwning(self_: Analyzer&, m: const Module&, ty: u32, depth: i64) -> bool {
    if depth > 16 || ty == 0 || ty >= m.types.nodes.len { return true; }
    let n = m.types.node(ty);
    if n.tag == types::Tag.usage { return hasConcreteNestedOwning(self_, m, n.a, depth + 1); }
    if n.tag == types::Tag.array { return owns(self_, m, n.a); }
    if n.tag == types::Tag.product {
        for item in m.types.list(types::List { start: n.a, len: n.b }) {
            if hasConcreteNestedOwning(self_, m, item, depth + 1) { return true; }
        }
        return false;
    }
    if n.tag == types::Tag.record {
        for index in 0..n.b {
            if hasConcreteNestedOwning(self_, m, m.types.recordField(n, index).ty, depth + 1) { return true; }
        }
        return false;
    }
    if n.tag == types::Tag.nominal {
        let sk = storage::identity(n.a, n.b);
        if sk.present {
            if storage::isFixedOrShaped(sk.value) || sk.value == storage::min_length_array || sk.value == storage::packed || sk.value == storage::seq {
                let inner = element(self_, m, ty);
                if !inner.present { return true; }
                return owns(self_, m, inner.value);
            }
            return false;
        }
        if n.a == 0xffffffff { return false; }
        let index, found = nominalIndex(self_, m, n.a, n.b);
        if !found { return true; }
        let nom = m.nominal(index);
        if isPreludeScalar(m, nom) || isPreludeString(m, nom) { return false; }
        if nom.is_opaque { return true; }
        for outer in self_.expanding {
            if outer.unit == n.a && outer.decl == n.b { return true; }
        }
        self_.expanding.push(Expansion { unit: n.a, decl: n.b, len: 0, .. });
        var result = false;
        for constructor in m.nominalConstructors(index) {
            let payload = m.constructor(constructor).payload;
            if payload != 0 && hasConcreteNestedOwning(self_, m, payload, depth + 1) { result = true; break; }
        }
        self_.expanding.resize(self_.expanding.len - 1);
        return result;
    }
    return false;
}
recursive fn sameSchemeType(m: const Module&, a_raw: u32, b_raw: u32, depth: i64) -> bool {
    let a = unwrapUsage(m, a_raw);
    let b = unwrapUsage(m, b_raw);
    if a == b { return true; }
    if depth > 16 || a == 0 || b == 0 || a >= m.types.nodes.len || b >= m.types.nodes.len { return false; }
    let na = m.types.node(a);
    let nb = m.types.node(b);
    if na.tag != nb.tag { return false; }
    if na.tag == types::Tag.variable || na.tag == types::Tag.rigid || na.tag == types::Tag.bound {
        return na.a == nb.a && na.b == nb.b;
    }
    if na.tag == types::Tag.array {
        return sameSchemeType(m, na.a, nb.a, depth + 1);
    }
    if na.tag == types::Tag.product {
        if na.b != nb.b { return false; }
        let la = m.types.list(types::List { start: na.a, len: na.b });
        let lb = m.types.list(types::List { start: nb.a, len: nb.b });
        for i in 0..la.len { if !sameSchemeType(m, la[i], lb[i], depth + 1) { return false; } }
        return true;
    }
    if na.tag == types::Tag.record {
        if na.b != nb.b { return false; }
        for i in 0..na.b {
            let fa = m.types.recordField(na, i);
            let fb = m.types.recordField(nb, i);
            if fa.name != fb.name || !sameSchemeType(m, fa.ty, fb.ty, depth + 1) { return false; }
        }
        return true;
    }
    if na.tag == types::Tag.nominal {
        if na.a != nb.a || na.b != nb.b { return false; }
        let la = m.types.nominalArguments(na);
        let lb = m.types.nominalArguments(nb);
        if la.len != lb.len { return false; }
        for i in 0..la.len { if !sameSchemeType(m, la[i], lb[i], depth + 1) { return false; } }
        return true;
    }
    return na.a == nb.a && na.b == nb.b;
}
fn sameContainerShellDirect(self_: Analyzer&, m: const Module&, param_raw: u32, ret_raw: u32) -> bool {
    let a = unwrapUsage(m, param_raw);
    let b = unwrapUsage(m, ret_raw);
    if a == 0 || b == 0 || a >= m.types.nodes.len || b >= m.types.nodes.len { return false; }
    if sameSchemeType(m, a, b, 0) { return true; }
    let na = m.types.node(a);
    let nb = m.types.node(b);
    if na.tag == types::Tag.nominal && nb.tag == types::Tag.nominal {
        let sa = storage::identity(na.a, na.b);
        let sb = storage::identity(nb.a, nb.b);
        if sa.present && sb.present && sa.value == sb.value {
            let ea = element(self_, m, a);
            let eb = element(self_, m, b);
            return ea.present && eb.present && sameSchemeType(m, ea.value, eb.value, 0);
        }
    }
    return false;
}
fn sameContainerShellSlot(self_: Analyzer&, m: const Module&, param_raw: u32, ret_raw: u32) -> bool, i8 {
    let a = unwrapUsage(m, param_raw);
    let b = unwrapUsage(m, ret_raw);
    if a == 0 || b == 0 || a >= m.types.nodes.len || b >= m.types.nodes.len { return false, -1; }
    if sameContainerShellDirect(self_, m, a, b) { return true, -1; }
    let nb = m.types.node(b);
    if nb.tag == types::Tag.product && nb.b == 2 {
        let items = m.types.list(types::List { start: nb.a, len: nb.b });
        if !hasConcreteNestedOwning(self_, m, items[1], 0) && sameContainerShellDirect(self_, m, a, items[0]) && !sameContainerShellDirect(self_, m, a, items[1]) {
            return true, 0;
        }
        if !hasConcreteNestedOwning(self_, m, items[0], 0) && sameContainerShellDirect(self_, m, a, items[1]) && !sameContainerShellDirect(self_, m, a, items[0]) {
            return true, 1;
        }
    }
    return false, -1;
}
// True when scheme type variable `input` (from a borrowed argument whose
// concrete instantiation `actual_ty` holds an owner) can be stored into an
// open-record or indexed-storage field that flows into `ret_ty`.
// Fails closed (returns true) on budget, depth, or visited-set exhaustion.
recursive fn storedReaches(self_: Analyzer&, m: const Module&, binding: u32, input: u32, ret_ty: u32, actual_ty: u32, budget: i64&, depth: i64, mutated: bool, seen: u64[64]&, seen_len: i64&) -> bool {
    let cur = unwrapUsage(m, input);
    if occurs(m, cur, ret_ty, true, 0) { return true; }
    if !borrowVariable(m, cur) { return false; }
    let key = ((binding as u64) << 33) | ((cur as u64) << 1) | (if mutated { 1 } else { 0 });
    for si in 0..seen_len { if seen[si] == key { return false; } }
    if budget <= 0 || depth > 16 || seen_len >= 64 { return true; }
    seen[seen_len] = key;
    seen_len += 1;
    budget -= 1;
    let goals = m.binding(binding).scheme.obligations;
    for goal in m.obligations[goals.start..goals.start + goals.len] {
        if goal.kind == types::ObligationKind.update {
            let target = unwrapUsage(m, finalType(m, goal.result));
            if target != cur && borrowVariable(m, target) {
                if occurs(m, cur, goal.other, true, 0) {
                    if storedReaches(self_, m, binding, target, ret_ty, unknown_borrow, budget, depth + 1, true, seen, seen_len) { return true; }
                }
                if unwrapUsage(m, goal.ty) == cur {
                    if storedReaches(self_, m, binding, target, ret_ty, unknown_borrow, budget, depth + 1, mutated, seen, seen_len) { return true; }
                }
            }
        } else if goal.kind == types::ObligationKind.writable_field {
            if occurs(m, cur, goal.result, true, 0) {
                let target = unwrapUsage(m, finalType(m, goal.ty));
                if target != cur && borrowVariable(m, target) &&
                    storedReaches(self_, m, binding, target, ret_ty, unknown_borrow, budget, depth + 1, true, seen, seen_len) { return true; }
            }
        } else if goal.kind == types::ObligationKind.collection && goal.signature == storage::indexed_write {
            if occurs(m, cur, goal.result, true, 0) {
                let target = unwrapUsage(m, finalType(m, goal.ty));
                if target != cur && borrowVariable(m, target) &&
                    storedReaches(self_, m, binding, target, ret_ty, unknown_borrow, budget, depth + 1, true, seen, seen_len) { return true; }
            }
        } else if !mutated && goal.kind == types::ObligationKind.collection && goal.signature != storage::indexed_write &&
            unwrapUsage(m, goal.ty) == cur {
            let elem = unwrapUsage(m, goal.result);
            if elem != cur && borrowVariable(m, elem) {
                var part = unknown_borrow;
                if actual_ty != 0 && actual_ty != unknown_borrow {
                    part = borrowedElement(self_, m, actual_ty, goal);
                    if part == 0 || (part != unknown_borrow && !holdsOwner(self_, m, part)) { continue; }
                }
                if storedReaches(self_, m, binding, elem, ret_ty, part, budget, depth + 1, false, seen, seen_len) { return true; }
            }
        } else if goal.kind == types::ObligationKind.field {
            if mutated && occurs(m, cur, goal.result, true, 0) && m.types.node(goal.result).tag != types::Tag.function {
                let target = unwrapUsage(m, finalType(m, goal.ty));
                if target != cur && borrowVariable(m, target) &&
                    storedReaches(self_, m, binding, target, ret_ty, unknown_borrow, budget, depth + 1, true, seen, seen_len) { return true; }
            }
            if !mutated && unwrapUsage(m, goal.ty) == cur {
                if m.types.node(goal.result).tag != types::Tag.function {
                    let result = unwrapUsage(m, goal.result);
                    if result != cur && borrowVariable(m, result) {
                        var part = unknown_borrow;
                        if actual_ty != 0 && actual_ty != unknown_borrow {
                            var mbud: i64 = 16;
                            part = borrowedMember(self_, m, actual_ty, goal.name, cur, false, mbud);
                            if part == 0 || (part != unknown_borrow && !holdsOwner(self_, m, part)) { continue; }
                        }
                        if storedReaches(self_, m, binding, result, ret_ty, part, budget, depth + 1, false, seen, seen_len) { return true; }
                    }
                } else if actual_ty != 0 && actual_ty != unknown_borrow {
                    let result = unwrapUsage(m, finalType(m, goal.result));
                    if result != cur && borrowVariable(m, result) {
                        var mbud: i64 = 16;
                        let part = borrowedMember(self_, m, actual_ty, goal.name, cur, true, mbud);
                        if part != 0 && (part == unknown_borrow || holdsOwner(self_, m, part)) {
                            if storedReaches(self_, m, binding, result, ret_ty, part, budget, depth + 1, false, seen, seen_len) { return true; }
                        }
                    }
                }
            }
        } else if goal.kind == types::ObligationKind.callee_use {
            let callee = goal.identity.decl;
            if callee == 0 || callee >= m.bindings.len || copiesStorage(m.binding(callee).capability_parameters.direct_op) { continue; }
            let product = m.types.node(goal.ty);
            if product.tag != types::Tag.product { continue; }
            let formal = m.types.list(m.binding(callee).public_variables);
            let actual = m.types.list(types::List { product.a, product.b });
            let callee_ret = finalType(m, m.binding(callee).scheme.root);
            for v, i in formal {
                if i >= actual.len || !occurs(m, cur, actual[i], true, 0) { continue; }
                let sub_actual = if unwrapUsage(m, actual[i]) == cur { actual_ty } else { unknown_borrow };
                for r, j in formal {
                    if j >= actual.len || unwrapUsage(m, actual[j]) == cur || !occurs(m, r, callee_ret, true, 0) { continue; }
                    var sub_seen: u64[64] = [0; 64];
                    var sub_seen_len: i64 = 0;
                    if storedReaches(self_, m, callee, v, r, sub_actual, budget, depth + 1, false, sub_seen, sub_seen_len) &&
                        storedReaches(self_, m, binding, actual[j], ret_ty, unknown_borrow, budget, depth + 1, true, seen, seen_len) { return true; }
                }
            }
        }
    }
    return false;
}
// Computes `(stored_mask, shell_own_mask, single_store)` for an `own` call:
// - `stored_mask`: bit `i` set when parameter `i` carries a scheme type variable
//   that flows into the result and is instantiated to an owning type here.
// - `shell_own_mask`: bit `i` set when `own` param `i` is a generic container whose outer
//   shell can safely be mutated without `deep` element ownership (no `own` callback,
//   no concrete nested owning storage, and result preserves the container shell).
// - `single_store`: arguments placed at most once on each path through the callee.
fn ownCallInfo(self_: Analyzer&, m: const Module&, binding: u32, used_at: u32, own_mask: u32, arguments: const u32[:]) -> u32, u32, u32, i8 {
    if binding == 0 || binding >= m.bindings.len || !trusted(self_, m, binding) { return 0, 0, 0, -2; }
    let scheme = m.bindings[binding].scheme;
    if scheme.root == 0 || scheme.root >= m.types.nodes.len { return 0, 0, 0, -2; }
    let variables = m.types.list(scheme.variables);
    if variables.len == 0 { return 0, 0, 0, -2; }
    var param_tys: u32[32] = [0; 32];
    var arity: i64 = 0;
    var cursor = scheme.root;
    while arity < 32 && cursor != 0 && cursor < m.types.nodes.len && m.types.node(cursor).tag == types::Tag.function {
        param_tys[arity] = m.types.node(cursor).a;
        arity += 1;
        cursor = m.types.node(cursor).b;
    }
    if arity == 0 || arity != arguments.len { return 0, 0, 0, -2; }
    let ret_ty = cursor;
    var stored_mask: u32 = 0;
    let params = m.binding(binding).capability_parameters;
    let single_store = params.stores_once;
    var any_own_callback = false;
    for pos in 0..arity {
        if hasOwnCallback(m, param_tys[pos], 0) { any_own_callback = true; }
        let bit = (1 as u32) << (pos as! u32);
        if ((own_mask | params.unstored_inputs) & bit) != 0 { continue; }
        if !holds(self_, m, m.typeOf(arguments[pos])) { continue; }
        for variable in variables {
            if !lentParameter(self_, m, binding, variable, param_tys[pos]) || !instanceOwns(self_, m, scheme.root, used_at, variable) { continue; }
            if keeps(m, scheme.root, arity, variable) {
                stored_mask |= bit;
                break;
            }
            if scheme.obligations.len != 0 && !copiedInput(m, binding, variable) {
                let arg_ty = unwrapUsage(m, m.typeOf(arguments[pos]));
                let p_raw = unwrapUsage(m, param_tys[pos]);
                let sub_ty = if p_raw == variable { arg_ty } else { inputVariable(self_, m, p_raw, variable, arg_ty) };
                if sub_ty != 0 && sub_ty != unknown_borrow && !holdsOwner(self_, m, sub_ty) { continue; }
                var sbud: i64 = 64;
                var seen: u64[64] = [0; 64];
                var seen_len: i64 = 0;
                if storedReaches(self_, m, binding, variable, ret_ty, sub_ty, sbud, 0, false, seen, seen_len) {
                    stored_mask |= bit;
                    break;
                }
            }
        }
    }
    var shell_own_mask: u32 = 0;
    var shell_slot: i8 = -2;
    var shell_slot_set = false;
    var shell_slot_conflict = false;
    if !any_own_callback {
        for pos in 0..arity {
            if ((own_mask >> (pos as! u32)) & 1) == 0 { continue; }
            let p_inner = unwrapUsage(m, param_tys[pos]);
            var has_var = false;
            for variable in variables {
                if occurs(m, variable, p_inner, true, 0) { has_var = true; break; }
            }
            if has_var && owns(self_, m, p_inner) && !hasConcreteNestedOwning(self_, m, p_inner, 0) {
                let matches, slot = sameContainerShellSlot(self_, m, p_inner, ret_ty);
                if matches {
                    shell_own_mask |= (1 as u32) << (pos as! u32);
                    if !shell_slot_set {
                        shell_slot = slot;
                        shell_slot_set = true;
                    } else if shell_slot != slot {
                        shell_slot_conflict = true;
                    }
                }
            }
        }
    }
    if shell_slot_conflict { shell_slot = -2; }
    return stored_mask, shell_own_mask, single_store, shell_slot;
}
// The arguments of a full call of a function that takes over the parameters
// in `mask`. An `own` argument must be a fresh value, or a local that holds
// its value alone; the local is spent. Inside a loop the local must belong
// to the same iteration, or the next one would give it away again.
// The other arguments are lent as in any call. While the call's arguments
// are read, what a lent one names counts as shared, so the same value
// cannot be lent and given in one call; it has its fact back after the call.
recursive fn ownArguments(self_: Analyzer&, m: const Module&, arguments: const u32[:], mask: u32, result: u32, callee_binding: u32, used_at: u32, lends_to: u32, brief: bool, named_call: bool = false) -> bool, bool, i8, u32 {
    let call_node = self_.at;
    var exits = false;
    var weakened = false;
    var weakened_site: u32 = 0;
    let stored_mask, shell_own_mask, single_store, shell_slot = ownCallInfo(self_, m, callee_binding, used_at, mask, arguments);
    let holder = lends(self_, m, result);
    var non_esc: u32 = 0;
    if holder { non_esc = nonEscaping(self_, m, callee_binding, arguments.len); }
    let base = self_.captured.len;
    let ends = self_.briefs.len;
    let held_base = self_.arguments_held.len;
    let place_base = self_.argument_places.len;
    var guarded: u32[32] = [0; 32];
    var guard_saved: u32[32] = [0; 32];
    var guard_kills: u32[32] = [0; 32];
    var guard_fields: u32[256] = [0; 256];
    var guard_len: i64[32] = [0; 32];
    var guards: i64 = 0;
    // A value is given when the call happens, after its other arguments
    // are computed: those are read first, then the ones given are judged.
    for phase in 0..2 {
    if phase == 1 && !holder && !self_.dry && self_.statement_mark >= 0 && self_.loops.len == self_.statement_loops && self_.function_roots.len == self_.statement_roots && self_.tentative == self_.statement_tentative {
        // The other arguments are computed. A name they read for the last
        // time gives back what it borrowed before the given ones are
        // judged, unless an argument still being read holds it.
        giveBackLoans(self_, self_.statement_mark, LoanEnd.last_read);
    }
    for child, position in arguments {
        let ty = m.typeOf(child);
        let open = openType(self_, m, ty);
        let lent = position >= 32 || (mask >> (position as! u32)) & 1 == 0 || (!holds(self_, m, ty) && !open);
        if lent != (phase == 0) { continue; }
        if lent {
            let is_stored = position < 32 && ((stored_mask >> (position as! u32)) & 1) != 0;
            let emitted = self_.array_step != 0 && callee_binding == self_.array_step && position == 1;
            if is_stored || emitted {
                let value = visit(self_, m, child);
                if emitted { checkStoredStream(self_, m, child, value); }
                exits = exits || value.exits;
                let given = taken(self_, m, child, value);
                if emitted {
                    if !ownedAs(self_, m, given, ty, 0) { self_.array_step = 0; }
                } else if (single_store >> (position as! u32)) & 1 == 0 || !ownedAs(self_, m, given, ty, 0) {
                    weakened = true;
                    if weakened_site == 0 { weakened_site = child; }
                }
                continue;
            }
            if unwrapUsage(m, ty) < m.types.nodes.len && m.types.node(unwrapUsage(m, ty)).tag == types::Tag.function {
                let cb_binding = calleeBinding(self_, m, child);
                if cb_binding != 0 && lentHere(self_, m, cb_binding, calleeType(m, child)) {
                    weakened = true;
                    if weakened_site == 0 { weakened_site = child; }
                }
            }
            let arg_holder = holder && !(position < 32 && ((non_esc >> (position as! u32)) & 1) != 0);
            // `rows yield args` forwards the step followed by the owned
            // seed. Only accept that use for a checked producer.
            let step = self_.array_step;
            let forwards = step != 0 && position + 2 == arguments.len && m.localBinding(child) == step &&
                suppliesItems(self_, callee_binding, position);
            let named_item = self_.named_step != 0 && callee_binding == self_.named_step && position == 1;
            // Lending can remove the local's unique fact. A hypothetical
            // move uses the fact immediately before that borrow.
            var delivered = none;
            if named_item && m.node(child).tag == core::Tag.reference {
                let origin = m.localBinding(child);
                if moves(self_, m, child, origin) { delivered = self_.facts[origin]; }
            }
            let value = lend(self_, m, child, arg_holder, lends_to, brief);
            if forwards { self_.array_step = step; }
            if named_item {
                if value.origin == 0 { delivered = value.fact; }
                if open || !ownedAs(self_, m, delivered, ty, 0) { self_.named_step = 0; }
            }
            exits = exits || value.exits;
            if !arg_holder && guards < 32 && local(self_, value.origin) && self_.facts[value.origin] != spent {
                var path = Place { .. };
                let target, found = source(self_, m, child);
                if found && target.binding == value.origin { path = target; }
                let saved = partFact(self_, self_.facts[value.origin], path.fields[..path.len]);
                let shared = replace(self_, self_.facts[value.origin], path.fields[..path.len], none);
                set(self_, value.origin, shared);
                guarded[guards] = value.origin;
                guard_saved[guards] = saved;
                guard_kills[guards] = self_.kills[value.origin];
                guard_len[guards] = path.len;
                for at in 0..path.len { guard_fields[guards * 8 + at] = path.fields[at]; }
                guards += 1;
            } else if !arg_holder {
                escape(self_, value);
            }
            continue;
        }
        let allow_shell = position < 32 && ((shell_own_mask >> (position as! u32)) & 1) != 0;
        var named: u32 = 0;
        if m.node(child).tag == core::Tag.reference {
            let target = m.reference(child);
            if (target.unit == 0 || target.unit == m.unit) && local(self_, target.binding) { named = target.binding; }
        }
        // A field of a local can be given too: `world.pool := grown
        // world.pool`. The field is spent until something is put back.
        var part = Place { .. };
        if named == 0 {
            let target, found = place(self_, m, child);
            if found && target.len != 0 && local(self_, target.binding) { part = target; }
        }
        var was_spent = named != 0 && self_.facts[named] == spent;
        if part.len != 0 && partFact(self_, self_.facts[part.binding], part.fields[..part.len]) == spent { was_spent = true; }
        let value = visit(self_, m, child);
        exits = exits || value.exits;
        if was_spent { continue; }
        var accepted = false;
        var loop_id: u32 = 0;
        if self_.loops.len != 0 { loop_id = self_.loops[self_.loops.len - 1].id; }
        if value.origin == 0 {
            accepted = ownedAs(self_, m, value.fact, ty, 0);
            if !accepted && allow_shell && unique(value.fact) {
                accepted = true;
                weakened = true;
                if weakened_site == 0 { weakened_site = if value.weakened_site != 0 { value.weakened_site } else { child }; }
            }
        } else if named != 0 {
            let nf = self_.facts[named];
            let in_scope = ownedInScope(self_, named, loop_id);
            accepted = in_scope && ownedAs(self_, m, nf, ty, 0);
            if !accepted && allow_shell && in_scope && unique(nf) {
                accepted = true;
                weakened = true;
                if weakened_site == 0 && self_.weakened_at[named] != 0 { weakened_site = self_.weakened_at[named]; }
            }
            // What a type variable stands for may hold storage: a name of
            // such a type is given only when it is known to be its own.
            if open && !unique(nf) && nf < first_record {
                // Handing over `let mine = x.copy` at its last use has the
                // same obligation as giving `x.copy` directly.
                let delayed = named_call && nf == deferred && !self_.flows[named] &&
                    moves(self_, m, child, named) && (deferredInput(m, child) != 0 || openCopy(m, m.binding(named).initializer));
                if !delayed { accepted = false; }
            }
            // Nor while a name still borrows one of its fields.
            if open && partShared(self_, nf) { accepted = false; }
            if !accepted && open && borrowVariable(m, unwrapUsage(m, ty)) && self_.was_owner[named] &&
                self_.born[named] == loop_id && moves(self_, m, child, named) {
                accepted = observedArgument(self_, m, named, arguments) || plainLoans(self_, m, named);
            }
        } else if part.len != 0 && value.origin == part.binding {
            let fact = partFact(self_, self_.facts[part.binding], part.fields[..part.len]);
            let in_scope = ownedInScope(self_, part.binding, loop_id);
            accepted = in_scope && fact != spent && ownedAs(self_, m, fact, ty, 0);
            if !accepted && allow_shell && in_scope && fact != spent && unique(fact) {
                accepted = true;
                weakened = true;
                if weakened_site == 0 && self_.weakened_at[part.binding] != 0 { weakened_site = self_.weakened_at[part.binding]; }
            }
            if open && !unique(fact) && fact < first_record { accepted = false; }
            if open && partShared(self_, fact) { accepted = false; }
        }
        if !accepted {
            var subject: u32 = value.origin;
            var rej_wsite: u32 = if value.origin == 0 && value.fact == shell { value.weakened_site } else { 0 };
            if named != 0 {
                subject = named;
            } else if part.len != 0 {
                subject = part.binding;
                if local(self_, part.binding) && partFact(self_, self_.facts[part.binding], part.fields[..part.len]) == shell {
                    rej_wsite = self_.weakened_at[part.binding];
                }
            }
            // A pushed loop passes its step and its state, both generated from
            // the loop, so they share a span. Written arguments never do, and
            // a `@[receiver(p)]` forward only passes on what its caller owns.
            var code = core::Code.own_argument;
            if position > 0 {
                let own = m.span(child);
                let previous = m.span(arguments[position - 1]);
                if own.start == previous.start && own.end == previous.end { code = core::Code.loop_ownership; }
            }
            rejectSubject(self_, m, child, code, subject, rej_wsite);
        }
        if accepted && named != 0 {
            // A popped item can outlive the collection. Pass the loan to
            // a known successor, or prevent early recovery of its input.
            if (holder || allow_shell) && self_.loan_holds[named] != 0 {
                if lends_to == 0 || !moves(self_, m, child, named) || !transferLoans(self_, named, lends_to, true) { kill(self_, named); }
            }
            set(self_, named, spent);
            if self_.collect_origins { if call_node != 0 { self_.killer[named] = call_node; } else { self_.killer[named] = child; } }
        } else if accepted && part.len != 0 && value.origin == part.binding {
            let given = replace(self_, self_.facts[part.binding], part.fields[..part.len], spent);
            set(self_, part.binding, given);
            if self_.collect_origins { self_.killer[part.binding] = child; }
        } else {
            escape(self_, value);
        }
    }
    }
    self_.arguments_held.resize(held_base);
    self_.argument_places.resize(place_base);
    // Undo non-escaping closure captures first (LIFO with respect to earlier
    // lent arguments' guards and briefs), carrying restored kill counts forward
    // so an earlier argument's guard/brief still restores cleanly.
    for at in base..self_.captured.len {
        let entry = self_.captured[at];
        if !self_.kept[entry.binding] && self_.touch[entry.binding] == entry.stamp && self_.facts[entry.binding] != spent {
            let after_kills = self_.kills[entry.binding];
            set(self_, entry.binding, entry.fact);
            for gi in 0..guards {
                if guarded[gi] == entry.binding && guard_kills[gi] == entry.kills {
                    guard_kills[gi] = after_kills;
                }
            }
            for bi in ends..self_.briefs.len {
                if self_.briefs[bi].binding == entry.binding &&
                    self_.briefs[bi].kills == entry.kills &&
                    (self_.briefs[bi].field_len != 0 || self_.briefs[bi].stamp == entry.pre_stamp) {
                    self_.briefs[bi].kills = after_kills;
                    self_.briefs[bi].stamp = self_.touch[entry.binding];
                }
            }
        }
    }
    self_.captured.resize(base);
    var gi = guards;
    while gi > 0 {
        gi -= 1;
        let binding = guarded[gi];
        if self_.kills[binding] != guard_kills[gi] || self_.facts[binding] == spent { continue; }
        let restored = replace(self_, self_.facts[binding], guard_fields[gi * 8..gi * 8 + guard_len[gi]], guard_saved[gi]);
        set(self_, binding, restored);
    }
    if !holder {
        endBriefs(self_, ends);
        if !self_.dry && self_.statement_mark >= 0 && self_.loops.len == self_.statement_loops && self_.function_roots.len == self_.statement_roots && self_.tentative == self_.statement_tentative { giveBackLoans(self_, self_.statement_mark, LoanEnd.last_read); }
    }
    let out_slot: i8 = if weakened { shell_slot } else { -2 };
    let out_wsite: u32 = if weakened { if weakened_site != 0 { weakened_site } else { call_node } } else { 0 };
    return exits, weakened, out_slot, out_wsite;
}
// The value a function with an `own` parameter ends with, when it ends
// without a `return`.
// A field or element can be extracted any number of times.
fn checkStoredStream(self_: Analyzer&, m: const Module&, child: u32, value: Value) {
    if !self_.dry && child != 0 && (value.fact == once || pushSource(self_, m, m.typeOf(child))) {
        rejectSubject(self_, m, child, core::Code.stream_escape, value.origin);
    }
}

// Curried lambdas return the inner parameter directly. The outer
// closure already sees the same captures and takes the traversal.
fn checkClosureResult(self_: Analyzer&, m: const Module&, node: u32, value: Value) {
    if value.fact != once { return; }
    if self_.function_roots.len > 1 {
        var root = self_.function_roots[self_.function_roots.len - 1];
        if m.node(root).tag == core::Tag.return_ { root = m.node(root).a; }
        if root == node && m.node(node).tag == core::Tag.closure { return; }
    }
    rejectSubject(self_, m, node, core::Code.stream_escape, value.origin);
}
fn ownedResult(self_: Analyzer&, m: const Module&, node: u32, value: Value) {
    checkClosureResult(self_, m, node, value);
    var fact = value.fact;
    if value.origin != 0 {
        fact = none;
        if !isWithCell(self_, value.origin) {
            if m.node(node).tag == core::Tag.reference {
                fact = self_.facts[value.origin];
            } else if m.node(node).tag == core::Tag.project && local(self_, value.origin) && self_.function_roots.len != 0 && self_.home[value.origin] == self_.function_roots[self_.function_roots.len - 1] {
                // A field of a local of its own leaves with the function.
                let target, found = place(self_, m, node);
                if found && target.len != 0 && target.binding == value.origin { fact = partFact(self_, self_.facts[value.origin], target.fields[..target.len]); }
                if fact == spent { fact = none; }
            }
        }
    }
    if !owns(self_, m, m.typeOf(node)) { return; }
    if !ownedAs(self_, m, fact, m.typeOf(node), 0) { rejectSubject(self_, m, culprit(self_, m, node), core::Code.result_not_owned, value.origin, if fact == shell { value.weakened_site } else { 0 }); }
}
// Whether the function or closure with `root` must return a value nothing
// else holds: one that takes over a parameter, and under the rules being
// measured every one whose result can own an array.
fn resultChecked(self_: Analyzer&, m: const Module&, root: u32, ty: u32) -> bool {
    if root == self_.owned_result { return owns(self_, m, ty); }
    if root == self_.exempt_root { return false; }
    return owns(self_, m, ty);
}
// Whether a value of `ty` with `fact` is unique all the way down. A record
// fact is when every field that holds storage is; a nominal is read through
// its one record constructor when it has no type parameters.
recursive fn ownedAs(self_: Analyzer&, m: const Module&, fact: Fact, ty: u32, depth: i64) -> bool {
    if fact == deep { return true; }
    if !holds(self_, m, ty) { return true; }
    // A part that only borrows may hold what it likes, and so may the
    // elements of an array that is itself unique.
    if !owns(self_, m, ty) { return true; }
    if fact == shell {
        if isPreludeStringTy(self_, m, ty) { return true; }
        let inner = element(self_, m, ty);
        if inner.present && !owns(self_, m, inner.value) { return true; }
    }
    if fact < first_record || fact >= spent || depth > 16 || ty >= m.types.nodes.len { return false; }
    var shape = m.types.node(ty);
    if shape.tag == types::Tag.nominal {
        if storage::identity(shape.a, shape.b).present || shape.a == 0xffffffff { return false; }
        let index, found = nominalIndex(self_, m, shape.a, shape.b);
        if !found { return false; }
        let nominal = m.nominal(index);
        let constructors = m.nominalConstructors(index);
        if nominal.variables.len != 0 || constructors.len == 0 { return false; }
        // Whichever constructor made the value, each field of its that
        // can own an array has the fact its name has.
        for constructor in constructors {
            let payload = m.constructor(constructor).payload;
            if payload == 0 { continue; }
            if payload >= m.types.nodes.len { return false; }
            let fields = m.types.node(payload);
            if fields.tag != types::Tag.record { if owns(self_, m, payload) { return false; } continue; }
            for index in 0..fields.b {
                let declared = m.types.recordField(fields, index);
                if !ownedAs(self_, m, field(self_, fact, declared.name), declared.ty, depth + 1) { return false; }
            }
        }
        return true;
    }
    if shape.tag != types::Tag.record { return false; }
    for index in 0..shape.b {
        let declared = m.types.recordField(shape, index);
        if !ownedAs(self_, m, field(self_, fact, declared.name), declared.ty, depth + 1) { return false; }
    }
    return true;
}

// Check owning fields of an open-record return value against the body's
// field obligations so writing a borrowed array into an open `own` parameter
// cannot bypass `result_not_owned`.
recursive fn openRecordOwned(self_: Analyzer&, m: const Module&, fact: Fact, ty: u32, depth: i64) -> bool {
    if fact == deep || depth > 12 || ty == 0 || ty >= m.types.nodes.len { return true; }
    if fact < first_record || fact >= spent { return true; }
    let plain = unwrapUsage(m, ty);
    let shape = m.types.node(plain);
    if shape.tag != types::Tag.bound && shape.tag != types::Tag.variable && shape.tag != types::Tag.rigid {
        return ownedAs(self_, m, fact, plain, depth);
    }
    let scheme = m.bodies[self_.body].scheme;
    for goal in m.obligations[scheme.obligations.start..scheme.obligations.start + scheme.obligations.len] {
        var fty: u32 = 0;
        var owner_ty: u32 = 0;
        if goal.kind == types::ObligationKind.writable_field {
            owner_ty = goal.ty;
            fty = goal.result;
        } else if goal.kind == types::ObligationKind.update {
            owner_ty = goal.result;
            fty = goal.other;
        } else {
            continue;
        }
        if owner_ty == 0 || fty == 0 { continue; }
        let gty = unwrapUsage(m, owner_ty);
        let gn = m.types.node(gty);
        let alt_ty = if goal.kind == types::ObligationKind.update && goal.ty != 0 { unwrapUsage(m, goal.ty) } else { 0 };
        let an = if alt_ty != 0 { m.types.node(alt_ty) } else { gn };
        let matches = gty == plain || (gn.tag == shape.tag && gn.a == shape.a && gn.b == shape.b) ||
            (alt_ty != 0 && (alt_ty == plain || (an.tag == shape.tag && an.a == shape.a && an.b == shape.b)));
        if !matches { continue; }
        let part = field(self_, fact, goal.name);
        if !ownedAs(self_, m, part, fty, depth + 1) || !openRecordOwned(self_, m, part, fty, depth + 1) {
            return false;
        }
    }
    return true;
}

// Only a wrapper around the actual copy primitive can detach a row.
// A user-defined member with the same spelling may keep the original.
fn memberCopy(self_: Analyzer&, m: const Module&, id: u32) -> Fact, bool {
    let n = m.node(id);
    if m.dispatchSignature(id) == 0 { return none, false; }
    let receiver = storage::unwrapShared(m.types, m.typeOf(n.a));
    let member = memberBinding(self_, m, receiver, m.projection(n.b).field);
    if member == 0 || m.binding(member).capability_parameters.direct_op != squid_check_capability_flow::direct_copy { return none, false; }
    return copyResultFact(self_, m, n.ty, 0), true;
}
// An if whose first arm breaks out of this do block makes all remaining
// statements the other path. The paths first meet after the block.
fn breaksBlock(m: const Module&, id: u32, target: u32) -> bool {
    let n = m.node(id);
    if n.tag != core::Tag.if_stmt || m.node(n.b).tag != core::Tag.suite || m.branchMerges(id).len != 0 { return false; }
    let body = m.children(n.b);
    if body.len == 0 { return false; }
    let last = m.node(body[body.len - 1]);
    return last.tag == core::Tag.return_ && last.b == target;
}

// Consecutive projections of distinct tuple columns are one disjoint
// unpack. Only the last one may be the final read of the whole tuple.
// Each builder reads exactly one position and discards all the others.
fn disjointColumnRead(self_: const Analyzer&, m: const Module&, stmts: const u32[:]) -> u32 {
    if self_.dry || stmts.len < 2 || self_.loops.len != 0 { return 0; }
    var first: u32 = 0;
    var seen: u32 = 0;
    for id in stmts {
        let n = m.node(id);
        if n.tag != core::Tag.bind || n.c != 0 { return 0; }
        let index, _, _, ref_ = m.tupleColumn(n.b);
        if index < 0 || index >= 32 { return 0; }
        if first == 0 {
            let owner = m.localBinding(ref_);
            // Marking a borrow's read as final would release its loan.
            if !local(self_, owner) || self_.facts[owner] != deep || self_.loan_holds[owner] != 0 { return 0; }
            first = ref_;
        }
        if m.localBinding(first) != m.localBinding(ref_) { return 0; }
        let bit = (1 as u32) << (index as u32);
        if (seen & bit) != 0 { return 0; }
        seen |= bit;
        if self_.last_read[ref_] {
            if ref_ == first { return 0; }
            return first;
        }
    }
    return 0;
}

// The statements of a block or a suite, one after another. Each is the
// place where the loans of names it read for the last time end, and the
// result of a call that stands as a statement is gone with it.
recursive fn statements(self_: Analyzer&, m: const Module&, id: u32, stop_on_exit: bool = false) -> bool {
    let is_batch = m.node(id).tag == core::Tag.use_batch;
    let guards = self_.index_guards.len;
    var exits = false;
    let mark = if is_batch && self_.statement_mark >= 0 { self_.statement_mark } else { self_.loans.len };
    let outer_mark = self_.statement_mark;
    let outer_loops = self_.statement_loops;
    let outer_roots = self_.statement_roots;
    let outer_tentative = self_.statement_tentative;
    let joins = self_.block_joins.len;
    let do_block = m.node(id).tag == core::Tag.block_ && m.node(id).c != 1;
    let stmts = m.children(id);
    let outer_leaving = self_.leaving_root;
    let outer_leaving_loop = self_.leaving_loop;
    if leavesFunction(self_, m, stmts) { self_.leaving_root = self_.function_roots[self_.function_roots.len - 1]; }
    else {
        let broken_loop = leavesLoop(self_, m, stmts);
        if broken_loop != 0 { self_.leaving_loop = broken_loop; }
    }
    for child, i in stmts {
        self_.statement_mark = mark;
        self_.statement_loops = self_.loops.len;
        self_.statement_roots = self_.function_roots.len;
        self_.statement_tentative = self_.tentative;
        let discarded = m.node(child).tag == core::Tag.call || m.node(child).tag == core::Tag.apply;
        let ends = self_.briefs.len;
        if discarded { self_.brief_node = child; }
        var column: u32 = 0;
        if m.node(child).tag == core::Tag.bind && m.node(m.node(child).b).tag == core::Tag.comptime_for {
            column = disjointColumnRead(self_, m, stmts[i..]);
            if column != 0 { self_.last_read[column] = true; }
        }
        if m.node(child).tag == core::Tag.block_ { self_.standalone = child; }
        var value = Value { .. };
        if do_block && breaksBlock(m, child, id) {
            value = conditional(self_, m, child, true);
        } else {
            value = visit(self_, m, child);
        }
        if column != 0 { self_.last_read[column] = false; }
        self_.brief_node = 0;
        if discarded { endBriefs(self_, ends); }
        exits = value.exits || exits;
        giveBackLoans(self_, mark, LoanEnd.last_read);
        if stop_on_exit && exits { break; }
        if !self_.dry && m.node(child).tag == core::Tag.if_stmt {
            let branch = m.node(child);
            let yes = exitsArm(m, branch.c);
            if yes != exitsArm(m, branch.b) { self_.index_guards.push(IndexGuard { condition: branch.a, yes: yes }); }
        }
    }
    self_.leaving_root = outer_leaving;
    self_.leaving_loop = outer_leaving_loop;
    while self_.block_joins.len > joins {
        var join = self_.block_joins[self_.block_joins.len - 1];
        self_.block_joins.resize(self_.block_joins.len - 1);
        let mid = join.log;
        arm(self_, m, join, 1, Value { exits: exits });
        alternatives(self_, join.begin, mid);
        exits = finish(self_, m, join).exits;
    }
    self_.returned = stmts.len != 0 && m.node(stmts[stmts.len - 1]).tag == core::Tag.return_ && m.node(stmts[stmts.len - 1]).b != id;
    self_.index_guards.resize(guards);
    if !is_batch {
        giveBackLoans(self_, mark, LoanEnd.block_end);
    }
    self_.statement_mark = outer_mark;
    self_.statement_loops = outer_loops;
    self_.statement_roots = outer_roots;
    self_.statement_tentative = outer_tentative;
    return exits;
}
recursive fn block_(self_: Analyzer&, m: const Module&, id: u32, holder: u32, brief: bool) -> Value {
    let bn = m.node(id);
    if bn.c == 1 {
        let outer_owned = self_.owned_result;
        let outer_exempt = self_.exempt_root;
        let outer_keeps = self_.keeps_root;
        self_.owned_result = id;
        self_.exempt_root = 0;
        self_.keeps_root = 0;
        self_.function_roots.push(id);
        self_.blocks.push(BlockFrame { id: id, around: self_.loops.len, held: self_.arguments_held.len, used: id != self_.standalone, .. });
        let outer_scope = self_.scope_root;
        let outer_ends = self_.ends_scope;
        self_.scope_root = id;
        statements(self_, m, id, true);
        self_.scope_root = outer_scope;
        self_.ends_scope = outer_ends;
        self_.blocks.resize(self_.blocks.len - 1);
        endPartUpdates(self_);
        self_.function_roots.resize(self_.function_roots.len - 1);
        self_.owned_result = outer_owned;
        self_.exempt_root = outer_exempt;
        self_.keeps_root = outer_keeps;
        var fact: Fact = none;
        if holds(self_, m, bn.ty) && !isNonUniqueStorage(m, bn.ty) { fact = deep; }
        return Value { fact: fact, exits: bn.ty == types::never, .. };
    }
    var source: u32 = 0;
    if holder != 0 || brief { source = collectionSource(m, id); }
    let mark = self_.briefs.len;
    self_.blocks.push(BlockFrame { id: id, around: self_.loops.len, held: self_.arguments_held.len, source: source, used: id != self_.standalone && (self_.function_roots.len == 0 || id != self_.function_roots[self_.function_roots.len - 1]), .. });
    let exits = statements(self_, m, id);
    let frame = self_.blocks[self_.blocks.len - 1];
    self_.blocks.resize(self_.blocks.len - 1);
    endPartUpdates(self_);
    // A comprehension used as an immediate input passes its temporary
    // loans straight through to the surrounding expression.
    if source != 0 && (holder != 0 || frame.fact == deep) {
        // Release all inputs before establishing loans for the result.
        // Otherwise restoring a second read of the same input can
        // overwrite the first loan, as in zip (xs, xs).
        restoreBriefs(self_, mark);
        if frame.broken && frame.fact != deep {
            for entry in self_.briefs[mark..] { borrow(self_, m, holder, entry.binding, source); }
        }
        self_.briefs.resize(mark);
    }
    if frame.broken {
        var fact = frame.fact;
        if fact == top { fact = none; }
        return Value { fact: fact, weakened_site: if fact == shell { frame.weakened_site } else { 0 }, .. };
    }
    return Value { exits: exits, .. };
}

// Within one suite a new name can take the previous reader's loans.
// For a direct alias with both names still live, keep two readers. The
// earliest live loan for each path holds the fact that restores it.
fn bindReader(self_: Analyzer&, m: const Module&, child: u32, source: u32, holder: u32, alias: bool = false) -> bool {
    if !local(self_, source) || self_.loan_holds[source] == 0 || !movableName(self_, m, child, source) { return false; }
    if !self_.last_read[child] && !alias { return false; }
    // A direct stream rename moves all of its outstanding borrows.
    // It may never duplicate a closure's loans into a second reader.
    let transfer = alias && self_.last_read[child] && self_.facts[source] == spent;
    if !transfer && viewHolder(self_, m, m.typeOf(child), holder) == 0 { return false; }
    // Only an unchanged view handed to its next name has the same
    // coordinates. An aggregate, cursor, capture or call loses them.
    var rename = false;
    if alias && !transfer && self_.last_read[child] && self_.loan_holds[source] == 1 &&
        !self_.flows[source] && !isWithCell(self_, source) && local(self_, holder) &&
        m.localBinding(child) == source {
        let shape = storage::info(m.types, m.typeOf(child));
        let next = storage::info(m.types, m.binding(holder).ty);
        rename = shape.present && storage::isView(shape.value.kind) && next.present && next.value.kind == shape.value.kind;
    }
    return transferLoans(self_, source, holder, self_.last_read[child], rename);
}

fn coversInput(self_: const Analyzer&, mark: i64, holder: u32, loan: Loan) -> bool {
    for prior in self_.loans[mark..] {
        if prior.live && prior.holder == holder && prior.source == loan.source && prior.access == 0 &&
            prior.kills == loan.kills && pathPrefix(loanPath(self_, prior), loanPath(self_, loan)) { return true; }
    }
    return false;
}

fn transferLoans(self_: Analyzer&, source: u32, holder: u32, move: bool, rename: bool = false) -> bool {
    if self_.statement_mark < 0 || self_.tentative != self_.statement_tentative { return false; }
    // A copy in a nested suite can borrow from a longer-lived reader.
    // Moving the original requires both names to end in the same suite.
    var mark = self_.statement_mark;
    if !move { mark = 0; }
    var count: u32 = 0;
    for loan in self_.loans[mark..] { if loan.live && loan.holder == source { count += 1; } }
    if count != self_.loan_holds[source] { return false; }
    if move {
        for &loan in self_.loans[mark..] {
            if loan.live && loan.holder == source {
                loan.holder = holder;
                if !rename { loan.access = 0; }
            }
        }
        self_.loan_holds[source] = 0;
    } else {
        let end = self_.loans.len;
        for i in mark..end {
            var loan = self_.loans[i];
            if !loan.live || loan.holder != source { continue; }
            // Projecting several fields of the same record can bring the
            // same input here repeatedly. Keep one copy per borrowed path.
            if self_.loan_holds[holder] != 0 && coversInput(self_, mark, holder, loan) { count -= 1; continue; }
            let start = self_.loan_fields.len;
            for j in 0..loan.len { self_.loan_fields.push(self_.loan_fields[loan.start + j]); }
            loan.start = start as! u32;
            loan.holder = holder;
            loan.access = 0;
            loan.fact = none;
            self_.loans.push(loan);
        }
    }
    self_.loan_holds[holder] += count;
    setLoanEnded(self_, holder, !self_.ever_read[holder]);
    return true;
}

// A name bound to an aggregate of views holds its fields' loans for the
// same lifetime as a single view. Owners, closures and open shapes keep
// their normal transfer and escape rules.
fn viewHolder(self_: Analyzer&, m: const Module&, ty: u32, holder: u32) -> u32 {
    if holder == 0 || !lends(self_, m, ty) || owns(self_, m, ty) || calls(self_, m, ty) || openType(self_, m, ty) { return 0; }
    return holder;
}

recursive fn literalPart(self_: Analyzer&, m: const Module&, child: u32, later: const u32[:], leaving: bool, holder: u32, brief: bool, target: u32 = 0) -> Fact, bool {
    if leaving { self_.result_node = child; }
    let loan = holder != 0 && child != 0 && lends(self_, m, m.typeOf(child));
    if loan { self_.let_node = child; self_.let_holder = holder; }
    // A temporary literal such as @copy #[row, row] holds both
    // references only until the surrounding expression finishes.
    let temporary = brief && !leaving && holder == 0 && target == 0;
    if temporary { self_.brief_node = child; }
    let value = visit(self_, m, child);
    // A literal unpacked immediately gives each traversal to a
    // separate name. No tuple remains from which to take it again.
    if !self_.dry && target != 0 && (value.fact == once || pushSource(self_, m, m.typeOf(child))) {
        if value.origin != 0 && !bindReader(self_, m, child, value.origin, target, true) { escape(self_, value); }
        define(self_, target, value.fact);
        return value.fact, value.exits;
    }
    checkStoredStream(self_, m, child, value);
    if leaving { return takenPart(self_, m, child, value, later), value.exits; }
    if (temporary || loan) && value.origin != 0 {
        if loan && bindReader(self_, m, child, value.origin, holder) { return none, value.exits; }
        held(self_, m, child, value, holder, temporary);
        return none, value.exits;
    }
    let part = takeField(self_, m, child, value.origin, FieldUse.value);
    if part != none { return part, value.exits; }
    return taken(self_, m, child, value), value.exits;
}

recursive fn recordLiteral(self_: Analyzer&, m: const Module&, id: u32, lends_to: u32, brief: bool) -> Value {
    let n = m.node(id);
    var shape = types::Node { tag: types::Tag.absent, .. };
    if n.ty != 0 && n.ty < m.types.nodes.len { shape = m.types.node(n.ty); }
    let is_record = shape.tag == types::Tag.record;
    let mark = self_.scratch.len;
    var exits = false;
    let leaving = id == self_.result_node;
    let holder = viewHolder(self_, m, n.ty, lends_to);
    for child, index in m.children(id) {
        let fact, ended = literalPart(self_, m, child, m.children(id)[index + 1..], leaving, holder, brief);
        exits = exits || ended;
        if !self_.dry && !self_.culprits.contains(id) && owns(self_, m, m.typeOf(child)) && !ownedAs(self_, m, fact, m.typeOf(child), 0) { self_.culprits.insert(id, child); }
        if !is_record { continue; }
        let destination = m.recordDestinations(id)[index];
        if destination >= shape.b { continue; }
        let declared = m.types.recordField(shape, destination);
        if !holds(self_, m, declared.ty) { continue; }
        pushSorted(self_, mark, Entry { field: declared.name, fact: fact });
    }
    if !is_record { return Value { exits: exits, .. }; }
    let fact = makeRecord(self_, none, mark);
    self_.scratch.resize(mark);
    return Value { fact: fact, exits: exits, .. };
}

// A guard survives only when an arm ends in a definite transfer of
// control. Do not look through expressions with their own return target.
fn exitsArm(m: const Module&, arm: u32) -> bool {
    if arm == 0 || m.node(arm).tag != core::Tag.suite { return false; }
    let body = m.children(arm);
    if body.len == 0 { return false; }
    let tag = m.node(body[body.len - 1]).tag;
    return tag == core::Tag.return_ || tag == core::Tag.break_ || tag == core::Tag.panic;
}

// Whether these statements of a loop's body run once, because the function
// returns at their end: `rows[i] := row`, then `return rows`. No jump may
// lead back into the loop before that.
fn leavesFunction(self_: const Analyzer&, m: const Module&, stmts: const u32[:]) -> bool {
    if self_.dry || self_.loops.len == 0 || stmts.len < 2 || self_.function_roots.len == 0 { return false; }
    let root = self_.function_roots[self_.function_roots.len - 1];
    let last = m.node(stmts[stmts.len - 1]);
    if last.tag != core::Tag.return_ || last.b != root { return false; }
    var open: u32[>..<] = [];
    open.append(stmts[..stmts.len - 1]);
    while open.len != 0 {
        let id = open[open.len - 1];
        open.pop();
        let n = m.node(id);
        if n.tag == core::Tag.break_ || (n.tag == core::Tag.return_ && n.b != root) { return false; }
        appendChildren(open, m, id);
    }
    return true;
}
// Whether these statements of a loop's body run at most once before exiting
// `target` via `break` (not `continue`), with no nested loops or other jumps.
fn leavesLoop(self_: const Analyzer&, m: const Module&, stmts: const u32[:]) -> u32 {
    if self_.dry || self_.loops.len == 0 || stmts.len < 2 || self_.function_roots.len == 0 { return 0; }
    let last = m.node(stmts[stmts.len - 1]);
    if last.tag != core::Tag.break_ || last.op == core::Op.continue_ { return 0; }
    let target = last.a;
    var found = false;
    for lf in self_.loops {
        if lf.id == target { found = true; break; }
    }
    if !found { return 0; }
    let root = self_.function_roots[self_.function_roots.len - 1];
    var open: u32[>..<] = [];
    open.append(stmts[..stmts.len - 1]);
    while open.len != 0 {
        let id = open[open.len - 1];
        open.pop();
        let n = m.node(id);
        if n.tag == core::Tag.break_ || n.tag == core::Tag.loop_ || n.tag == core::Tag.comptime_for ||
            (n.tag == core::Tag.return_ && n.b != root) { return 0; }
        appendChildren(open, m, id);
    }
    return target;
}
// Only resolved arithmetic on stable U32 values is repeatable. A method
// with the same spelling, a call or a handler cell is not an index key.
fn indexStep(m: const Module&, id: u32) -> bool {
    let n = m.node(id);
    return n.tag == core::Tag.scalar && (n.op == core::Op.add || n.op == core::Op.sub) &&
        m.typeOf(id) == types::u32_type && m.typeOf(n.a) == types::u32_type && m.typeOf(n.b) == types::u32_type;
}
fn isCellIn(cells: const u32[:], cell_aliases: const u32[:], binding: u32) -> bool {
    for c in cells { if c == binding { return true; } }
    for ca in cell_aliases { if ca == binding { return true; } }
    return false;
}
recursive fn sameIndex(m: const Module&, left: u32, right: u32, cells: const u32[:] = [], cell_aliases: const u32[:] = [], depth: i64 = 0) -> bool {
    if depth > 4 || m.typeOf(left) != types::u32_type || m.typeOf(right) != types::u32_type { return false; }
    let a = m.localBinding(left);
    if a != 0 { return a == m.localBinding(right) && !isCellIn(cells, cell_aliases, a); }
    let x = m.node(left);
    let y = m.node(right);
    if x.tag == core::Tag.constant { return y.tag == core::Tag.constant && x.a == y.a; }
    return indexStep(m, left) && indexStep(m, right) && x.op == y.op &&
        sameIndex(m, x.a, y.a, cells, cell_aliases, depth + 1) && sameIndex(m, x.b, y.b, cells, cell_aliases, depth + 1);
}

// Keep the displacement signed and wide for ordering. For equality only
// the low 32 bits matter, even when the addition or subtraction wraps.
fn indexOffset(m: const Module&, id: u32) -> u32, i64 {
    var base = id;
    var delta: i64 = 0;
    for _ in 0..4 {
        if !indexStep(m, base) { break; }
        let n = m.node(base);
        if m.node(n.b).tag == core::Tag.constant {
            let k = m.node(n.b).a as i64;
            if n.op == core::Op.add { delta += k; } else { delta -= k; }
            base = n.a;
        } else if n.op == core::Op.add && m.node(n.a).tag == core::Tag.constant {
            delta += m.node(n.a).a as i64;
            base = n.b;
        } else { break; }
    }
    return base, delta;
}

// A bound on the common base proves neither endpoint wrapped. For
// example i > 0 proves i - 1 < i, but i != j alone says nothing about it.
fn offsetBefore(m: const Module&, first: u32, second: u32, base: u32, lo: i64, hi: i64, cells: const u32[:] = [], cell_aliases: const u32[:] = []) -> bool {
    let a, x = indexOffset(m, first);
    let b, y = indexOffset(m, second);
    return x < y && lo + x >= 0 && hi + y <= 0xffffffff &&
        sameIndex(m, a, base, cells, cell_aliases) && sameIndex(m, b, base, cells, cell_aliases);
}
fn excludesByBound(m: const Module&, write: u32, start: u32, end: u32, view: bool, base: u32, lo: i64, hi: i64, cells: const u32[:] = [], cell_aliases: const u32[:] = []) -> bool {
    if view {
        return offsetBefore(m, write, start, base, lo, hi, cells, cell_aliases) ||
            (end != 0 && offsetBefore(m, end, write, base, lo, hi, cells, cell_aliases));
    }
    // A nonzero variable displacement also separates two elements.
    if lo <= 0 { return false; }
    for pair in [write, start] {
        if !indexStep(m, pair) { continue; }
        let n = m.node(pair);
        let other = if pair == write { start } else { write };
        if sameIndex(m, n.a, other, cells, cell_aliases) && sameIndex(m, n.b, base, cells, cell_aliases) { return true; }
        if n.op == core::Op.add && sameIndex(m, n.b, other, cells, cell_aliases) && sameIndex(m, n.a, base, cells, cell_aliases) { return true; }
    }
    return false;
}

// Inspect guards only when an update needs proof. For a single element
// require inequality. A suffix has no explicit end, so only a write
// strictly below its start can be disjoint.
recursive fn separates(m: const Module&, id: u32, yes: bool, write: u32, start: u32, end: u32, view: bool, depth: i64 = 0, cells: const u32[:] = [], cell_aliases: const u32[:] = []) -> bool {
    if depth > 16 { return false; }
    let n = m.node(id);
    if n.tag == core::Tag.logical {
        // A true AND or false OR guarantees both operands, so either
        // proof suffices. Otherwise every alternative must be safe.
        let left = separates(m, n.a, yes, write, start, end, view, depth + 1, cells, cell_aliases);
        if (n.op == core::Op.and_) == yes {
            return left || separates(m, n.b, yes, write, start, end, view, depth + 1, cells, cell_aliases);
        }
        return left && separates(m, n.b, yes, write, start, end, view, depth + 1, cells, cell_aliases);
    }
    if n.tag != core::Tag.scalar { return false; }
    if n.op == core::Op.not_ { return separates(m, n.a, !yes, write, start, end, view, depth + 1, cells, cell_aliases); }
    if m.typeOf(n.a) != types::u32_type || m.typeOf(n.b) != types::u32_type { return false; }
    if n.op == core::Op.equal || n.op == core::Op.not_equal {
        let equal = (n.op == core::Op.equal) == yes;
        if !equal {
            for side in [n.a, n.b] {
                if m.node(side).tag != core::Tag.constant { continue; }
                let other_side = if side == n.a { n.b } else { n.a };
                let k = m.node(side).a;
                if k == 0 && excludesByBound(m, write, start, end, view, other_side, 1, 0xffffffff, cells, cell_aliases) { return true; }
                if k == 0xffffffff && excludesByBound(m, write, start, end, view, other_side, 0, 0xfffffffe, cells, cell_aliases) { return true; }
            }
        }
        if equal != view || (view && end == 0) { return false; }
        let other = if equal { end } else { start };
        return (sameIndex(m, n.a, write, cells, cell_aliases) && sameIndex(m, n.b, other, cells, cell_aliases)) ||
               (sameIndex(m, n.b, write, cells, cell_aliases) && sameIndex(m, n.a, other, cells, cell_aliases));
    }
    // Normalize the resolved U32 comparison to left < right or left <= right.
    let less = n.op == core::Op.less || n.op == core::Op.less_equal;
    if !less && n.op != core::Op.greater && n.op != core::Op.greater_equal { return false; }
    let strict = (n.op == core::Op.less || n.op == core::Op.greater) == yes;
    let left = if less == yes { n.a } else { n.b };
    let right = if less == yes { n.b } else { n.a };
    if strict && sameIndex(m, left, write, cells, cell_aliases) && sameIndex(m, right, start, cells, cell_aliases) { return true; }
    if view && end != 0 && sameIndex(m, left, end, cells, cell_aliases) && sameIndex(m, right, write, cells, cell_aliases) { return true; }
    if !view && strict && sameIndex(m, left, start, cells, cell_aliases) && sameIndex(m, right, write, cells, cell_aliases) { return true; }
    var lower: i64 = 0;
    var upper: i64 = 0xffffffff;
    if m.node(left).tag == core::Tag.constant { lower = m.node(left).a as i64; }
    if m.node(right).tag == core::Tag.constant { upper = m.node(right).a as i64; }
    if strict { lower += 1; upper -= 1; }
    return excludesByBound(m, write, start, end, view, right, lower, 0xffffffff, cells, cell_aliases) ||
        excludesByBound(m, write, start, end, view, left, 0, upper, cells, cell_aliases);
}

fn outsideRead(self_: const Analyzer&, m: const Module&, read: u32, write: u32) -> bool {
    if read == 0 { return false; }
    let access = m.node(read);
    let args = m.children(read);
    var view = false;
    var end: u32 = 0;
    if access.tag == core::Tag.storage {
        let op, error = ops::opFromCode(access.c);
        if error != err::Error.none { return false; }
        view = op == ops::Op.view || op == ops::Op.suffix_view;
        if !view && op != ops::Op.read { return false; }
        if op == ops::Op.view { end = args[2]; }
    } else if access.tag != core::Tag.array_op || m.arrayOperation(read) != collections::Op.get { return false; }
    let index = args[1];
    let cells = self_.with_cells[..];
    let cell_aliases = self_.with_cell_aliases[..];
    if end != 0 && sameIndex(m, write, end, cells, cell_aliases) { return true; }
    let a, x = indexOffset(m, write);
    if !view {
        let b, y = indexOffset(m, index);
        if ((x - y) & 0xffffffff) != 0 && sameIndex(m, a, b, cells, cell_aliases) { return true; }
    } else if end != 0 {
        let b, y = indexOffset(m, end);
        if ((x - y) & 0xffffffff) == 0 && sameIndex(m, a, b, cells, cell_aliases) { return true; }
    }
    if m.node(write).tag == core::Tag.constant && m.typeOf(write) == types::u32_type {
        let k = m.node(write).a;
        if m.node(index).tag == core::Tag.constant && m.typeOf(index) == types::u32_type {
            if k < m.node(index).a || (!view && k != m.node(index).a) { return true; }
        }
        if end != 0 && m.node(end).tag == core::Tag.constant && m.typeOf(end) == types::u32_type && k >= m.node(end).a { return true; }
    }
    for check in self_.index_guards {
        if separates(m, check.condition, check.yes, write, index, end, view, 0, cells, cell_aliases) { return true; }
    }
    return false;
}

// Only the earliest reader holds the owner's fact. Every live reader
// must exclude the write, even if their own ranges overlap each other.
fn disjointReads(self_: const Analyzer&, m: const Module&, owner: u32, path: const u32[:], selectors: const UpdateStep[:]) -> bool, u32 {
    if !local(self_, owner) || isWithCell(self_, owner) || path.len >= selectors.len ||
        selectors[path.len].kind != core::UpdateKind.index || partFact(self_, self_.facts[owner], path) != none { return false, 0; }
    for held in self_.argument_places { if held.binding == owner { return false, 0; } }
    var found = false;
    for entry in self_.loans {
        if !entry.live || entry.source != owner { continue; }
        let borrowed = loanPath(self_, entry);
        if !pathPrefix(path, borrowed) {
            if pathPrefix(borrowed, path) { return false, entry.holder; }
            continue;
        }
        if borrowed.len != path.len { return false, entry.holder; }
        if entry.kills != self_.kills[owner] || (!found && entry.fact != deep) { return false, 0; }
        if !outsideRead(self_, m, entry.access, selectors[path.len].index) { return false, entry.holder; }
        found = true;
    }
    return found, 0;
}

// A `:=` path update bound to `successor`, or a store when the update is
// flagged as one (then `successor` is zero).
recursive fn update(self_: Analyzer&, m: const Module&, id: u32, successor: u32) -> Value {
    let info = m.updateInfo(id);
    let selectors = m.updateSelectors(id);
    self_.base_node = info.root;
    let root = visit(self_, m, info.root);
    self_.base_node = 0;
    let open_mark = self_.open_updates.len;
    if local(self_, root.origin) && (selectors.len != 0 || m.updatePath(id).len != 0) {
        var first: u32 = 0;
        if selectors.len != 0 { if selectors[0].kind == core::UpdateKind.field { first = m.projection(selectors[0].projection).field; } }
        else { for projection in m.updatePath(id) { first = m.projection(projection).field; break; } }
        self_.open_updates.push(OpenUpdate { binding: root.origin, at: self_.blocks.len, self_binding: info.self_binding, field: first });
    }
    for step in selectors { if step.kind == core::UpdateKind.index { visitEscaping(self_, m, step.index); } }
    // After a strict block the outer name must not show the change. After any
    // other block it may, and then nothing else can take the arrays over.
    let strict_block = blockAround(self_, root.origin, true);
    let any_block = blockAround(self_, root.origin, false);
    let strict = self_.has_outer && (strict_block >= 0 || (local(self_, root.origin) && self_.loops.len > loopsAround(self_, root.origin)));
    let outside = strict_block >= 0 && keptAfterBlock(self_, root.origin, id, strict_block);
    let shown = any_block >= 0 && self_.in_fork == 0 && keptAfterBlock(self_, root.origin, id + shown_outside, any_block);
    // `self` in the value is the old leaf, which this update replaces: it
    // is unique when every array the path goes through is, and a value
    // read out of an array is only when the array is unique all the way
    // down. So `world.items := grown self x` can give the old leaf away.
    if info.self_binding != 0 && local(self_, info.self_binding) {
        var leaf: Fact = none;
        var element = false;
        if local(self_, root.origin) && self_.facts[root.origin] != spent {
            leaf = if strict { settle(self_, self_.facts[root.origin]) } else { self_.facts[root.origin] };
            for step in selectors {
                if step.kind == core::UpdateKind.field {
                    leaf = field(self_, leaf, m.projection(step.projection).field);
                } else if step.kind == core::UpdateKind.comptime_field {
                    if leaf >= first_record && leaf < spent && ownedAs(self_, m, leaf, step.source_type, 0) {
                        leaf = deep;
                    } else if leaf != deep {
                        leaf = none;
                    }
                } else {
                    element = true;
                    if leaf != deep && leaf != outer { leaf = none; }
                }
            }
            if selectors.len == 0 { for projection in m.updatePath(id) { leaf = field(self_, leaf, m.projection(projection).field); } }
        }
        if local(self_, root.origin) { self_.outside[info.self_binding] = self_.outside[root.origin]; }
        // The outer name shows the new element, so the old one is free. An
        // array in a field it keeps.
        if element && !outside { leaf = carriedOn(self_, leaf); self_.outside[info.self_binding] = false; }
        else if (outside || shown) && holds(self_, m, m.typeOf(info.value)) { leaf = none; self_.outside[info.self_binding] = true; }
        define(self_, info.self_binding, leaf);
        if !self_.dry && leaf == none && local(self_, root.origin) && self_.was_owner[root.origin] &&
            partShared(self_, self_.facts[root.origin]) {
            self_.was_owner[info.self_binding] = true;
        }
        if self_.in_fork != 0 { setForkTaint(self_, info.self_binding, nodeTaint(self_, m, info.root, 0)); }
    }
    var has_index_step = false;
    for step in selectors { if step.kind == core::UpdateKind.index { has_index_step = true; break; } }
    let rhs_ty = unwrapUsage(m, m.typeOf(info.value));
    let open_field_index_rhs = has_index_step && selectors.len >= 2 && selectors[0].kind == core::UpdateKind.field &&
        local(self_, root.origin) && self_.was_owner[root.origin] &&
        borrowVariable(m, rhs_ty) && !self_.write_item.get(rhs_ty);
    let rhs_briefs = self_.briefs.len;
    if open_field_index_rhs { self_.brief_node = info.value; }
    let value = visit(self_, m, info.value);
    self_.brief_node = 0;
    let rhs_borrowed = open_field_index_rhs && (self_.briefs.len > rhs_briefs || value.origin == root.origin);
    if open_field_index_rhs { endBriefs(self_, rhs_briefs); }
    self_.open_updates.resize(open_mark);
    checkStoredStream(self_, m, info.value, value);
    var replacement: Fact = none;
    if rhs_borrowed {
        replacement = deep;
        if !self_.dry && self_.probing == 0 { self_.observations.push(id); }
    } else {
        replacement = settle(self_, taken(self_, m, info.value, value));
    }
    if !self_.dry && self_.loans.len != 0 && self_.statement_mark >= 0 &&
        self_.loops.len == self_.statement_loops && self_.function_roots.len == self_.statement_roots &&
        self_.tentative == self_.statement_tentative {
        giveBackLoans(self_, self_.statement_mark, LoanEnd.last_read);
    }
    var through_storage = false;
    var reflective = false;
    var first_non_field_comptime = false;
    var reflective_open = false;
    var seen_non_field = false;
    for step in selectors {
        if step.kind == core::UpdateKind.index {
            through_storage = true;
            if !seen_non_field { seen_non_field = true; }
        } else if step.kind == core::UpdateKind.comptime_field {
            reflective = true;
            if openType(self_, m, step.source_type) { reflective_open = true; }
            if !seen_non_field { seen_non_field = true; first_non_field_comptime = true; }
        }
    }
    var leaf = m.typeOf(info.value);
    if selectors.len != 0 { leaf = selectors[selectors.len - 1].result_type; }
    let val_ty = m.typeOf(info.value);
    let shared = holds(self_, m, leaf) && replacement != deep;
    let reflective_shared = reflective && ((holds(self_, m, val_ty) && !ownedAs(self_, m, replacement, val_ty, 0)) || (openType(self_, m, val_ty) && replacement != deep));
    var old: Fact = none;
    if local(self_, root.origin) { old = self_.facts[root.origin]; }
    if old == deferred && selectors.len != 0 && selectors[0].kind == core::UpdateKind.index &&
        deferredInput(m, info.root) != 0 { old = deep; }
    if strict { old = settle(self_, old); }
    if local(self_, root.origin) && local(self_, successor) && (outside || self_.outside[root.origin] || (shown && (through_storage || replacement != none))) { self_.outside[successor] = true; }
    let mark = self_.fields.len;
    if reflective && partSpent(self_, old) {
        rejectSubject(self_, m, id, core::Code.spent_value, root.origin);
    }
    if !through_storage && !reflective {
        // A value path rebuilds records; the replaced field takes the
        // value's fact and every other field keeps its storage.
        if selectors.len != 0 {
            for step in selectors { self_.fields.push(m.projection(step.projection).field); }
        } else {
            for projection in m.updatePath(id) { self_.fields.push(m.projection(projection).field); }
        }
        // Plain values and frozen handles cannot introduce a mutable alias.
        // Recording none for a reused scalar would look like an outstanding
        // loan when this record crosses an open-row own boundary.
        let frozen = storage::sharedInner(m.types, leaf);
        let plain = frozen.present || (val_ty != 0 && !holds(self_, m, val_ty) && !openType(self_, m, val_ty));
        // The outer name keeps the other fields.
        if outside && old != spent { old = none; } else if shown { old = showOutside(self_, old); }
        let replaced = replace(self_, old, self_.fields[mark..], if plain { deep } else { replacement });
        defineOuter(self_, successor, replaced);
        if !self_.dry && local(self_, root.origin) && local(self_, successor) && self_.was_owner[root.origin] &&
            self_.facts[successor] != none && self_.facts[successor] != deferred { self_.was_owner[successor] = true; }
        if self_.in_fork != 0 && local(self_, successor) { setForkTaint(self_, successor, maxU32(nodeTaint(self_, m, info.root, 0), nodeTaint(self_, m, info.value, 0))); }
        moveLoans(self_, root.origin, successor, self_.fields[mark..]);
        self_.fields.resize(mark);
        return Value { exits: value.exits, .. };
    }
    for step in selectors {
        if step.kind != core::UpdateKind.field { break; }
        self_.fields.push(m.projection(step.projection).field);
    }
    var separate = false;
    var conflict: u32 = 0;
    if !self_.dry && self_.loans.len != 0 && old != deep && !reflective && !shared && (!openType(self_, m, leaf) || replacement == deep) {
        separate, conflict = disjointReads(self_, m, root.origin, self_.fields[mark..], selectors);
    }
    var available = old;
    if separate { available = deep; }
    if !accepts(self_, m, available, selectors) || (self_.in_fork != 0 && local(self_, root.origin) && self_.function_roots.len != 0 && self_.home[root.origin] != self_.function_roots[self_.function_roots.len - 1]) { rejectSubject(self_, m, id, core::Code.aliased_update, root.origin, 0, conflict); }
    else if outside { reject(self_, m, id, core::Code.outer_update); }
    var next = old;
    if (!reflective && shared) || reflective_shared {
        if first_non_field_comptime {
            if partFact(self_, old, self_.fields[mark..]) != spent {
                next = replace(self_, old, self_.fields[mark..], none);
            }
        } else {
            next = weaken(self_, old, self_.fields[mark..]);
        }
        if reflective_open && reflective_shared && !self_.dry {
            let exempt = self_.function_roots.len != 0 && self_.exempt_root != 0 && self_.function_roots[self_.function_roots.len - 1] == self_.exempt_root;
            if !exempt {
                rejectSubject(self_, m, culprit(self_, m, info.value), core::Code.aliased_update, value.origin);
            }
        }
    }
    if shown { next = showOutside(self_, next); }
    defineOuter(self_, successor, next);
    if self_.collect_origins && local(self_, successor) && next == shell {
        if shared || reflective_shared {
            self_.weakened_at[successor] = info.value;
        } else if local(self_, root.origin) && self_.weakened_at[root.origin] != 0 {
            self_.weakened_at[successor] = self_.weakened_at[root.origin];
        }
    }
    if self_.in_fork != 0 && local(self_, successor) { setForkTaint(self_, successor, maxU32(nodeTaint(self_, m, info.root, 0), nodeTaint(self_, m, info.value, 0))); }
    if !self_.dry && local(self_, root.origin) && local(self_, successor) && self_.was_owner[root.origin] &&
        self_.facts[successor] != none && self_.facts[successor] != deferred { self_.was_owner[successor] = true; }
    moveLoans(self_, root.origin, successor, self_.fields[mark..], separate);
    self_.fields.resize(mark);
    return Value { exits: value.exits, .. };
}
recursive fn replace(self_: Analyzer&, fact: Fact, fields: const u32[:], replacement: Fact) -> Fact {
    if fields.len == 0 { return replacement; }
    let inner = replace(self_, field(self_, fact, fields[0]), fields[1..], replacement);
    return withField(self_, fact, fields[0], inner);
}
// Every storage the path writes through must be unique.
fn accepts(self_: Analyzer&, m: const Module&, fact: Fact, selectors: const UpdateStep[:]) -> bool {
    var current = fact;
    for step in selectors {
        if step.kind == core::UpdateKind.field {
            current = field(self_, current, m.projection(step.projection).field);
        } else if step.kind == core::UpdateKind.comptime_field {
            if isNonUniqueStorage(m, step.source_type) || !ownedAs(self_, m, current, step.source_type, 0) { return false; }
            if current >= first_record && current < spent { current = deep; }
            else if current != deep { current = none; }
        } else {
            if (!unique(current) && current != outer && current != outer_shell) || isNonUniqueStorage(m, step.source_type) { return false; }
            if current != deep && current != outer { current = none; }
        }
    }
    return true;
}

// `bound`: the operation is a binding's whole value, where the backend
// appends in place to an input named once.
recursive fn arrayOp(self_: Analyzer&, m: const Module&, id: u32, bound: bool, brief: bool, lends_to: u32) -> Value {
    let n = m.node(id);
    let children = m.children(id);
    let operation = m.arrayOperation(id);
    if operation == collections::Op.length {
        let container = receiver(self_, m, children[0], 0, false, 0);
        return Value { exits: container.exits, .. };
    }
    if operation == collections::Op.get || operation == collections::Op.simd_load || operation == collections::Op.simd_load_u8x16 || operation == collections::Op.simd_load_f64x2 || operation == collections::Op.simd_load_u16x8 || operation == collections::Op.simd_load_u64x2 || operation == collections::Op.load_u32_le || operation == collections::Op.load_u64_le {
        var element = n.ty;
        if operation != collections::Op.get { element = 0; }
        let container = receiver(self_, m, children[0], element, brief, lends_to);
        let index = visitEscaping(self_, m, children[1]);
        let exits = container.exits || index.exits;
        if operation == collections::Op.get && holds(self_, m, n.ty) { return readRow(self_, m, children[0], n.ty, container, exits); }
        return Value { exits: exits, .. };
    }
    if operation == collections::Op.identity { return visit(self_, m, children[0]); }
    if operation == collections::Op.simd_store || operation == collections::Op.simd_store_u8x16 || operation == collections::Op.simd_store_f64x2 || operation == collections::Op.simd_store_u16x8 || operation == collections::Op.simd_store_u64x2 || operation == collections::Op.store_u32_le || operation == collections::Op.store_u64_le {
        // Writes four elements in place and returns the same storage; requires
        // unique ownership of the target container.
        let container = visit(self_, m, children[0]);
        let fresh = container.origin == 0 && unique(container.fact);
        var exits = container.exits;
        let place_base = self_.argument_places.len;
        if local(self_, container.origin) {
            var locked = Place { binding: container.origin, .. };
            let src, found = source(self_, m, children[0]);
            if found && src.binding == container.origin { locked = src; }
            self_.argument_places.push(locked);
        }
        let idx_val = visitEscaping(self_, m, children[1]);
        exits = idx_val.exits || exits;
        let lanes_val = visit(self_, m, children[2]);
        let lanes_fact = taken(self_, m, children[2], lanes_val);
        self_.argument_places.resize(place_base);
        exits = lanes_val.exits || exits;
        let elem_holds = elementHolds(self_, m, n.ty);
        let lanes_shared = elem_holds && !ownedAs(self_, m, lanes_fact, m.typeOf(children[2]), 0);
        if fresh {
            var fact = container.fact;
            if lanes_shared && fact == deep { fact = shell; }
            return Value { fact: fact, exits: exits, .. };
        }
        let base, ok = ownedInPlacePath(self_, m, children[0], container.origin);
        if !ok {
            rejectSubject(self_, m, id, core::Code.aliased_update, container.origin);
            escape(self_, container);
            return Value { exits: exits, .. };
        }
        // A local written at its last read hands its storage on.
        if container.origin != 0 && moves(self_, m, children[0], container.origin) {
            var fact = self_.facts[container.origin];
            if lanes_shared && fact == deep { fact = shell; }
            kill(self_, container.origin);
            return Value { fact: fact, exits: exits, .. };
        }
        if lanes_shared { sharedIntoPlace(self_, base); }
        return Value { origin: container.origin, exits: exits, .. };
    }
    if bound && operation == collections::Op.append && children.len == 2 && m.node(children[0]).tag == core::Tag.reference {
        // The backend grows an input named once in place, so the result is
        // that input's storage with one more element. A module without
        // stores may only do that to an array it owns.
        let grown = visit(self_, m, children[0]);
        let owned = local(self_, grown.origin) && unique(self_.facts[grown.origin]);
        let item = visit(self_, m, children[1]);
        checkStoredStream(self_, m, children[1], item);
        let added = taken(self_, m, children[1], item);
        let exits = grown.exits || item.exits;
        if owned {
            var fact = self_.facts[grown.origin];
            if fact == deep && elementHolds(self_, m, n.ty) && !ownedAs(self_, m, added, m.typeOf(children[1]), 0) { fact = shell; }
            kill(self_, grown.origin);
            return Value { fact: fact, exits: exits, .. };
        }
        rejectSubject(self_, m, id, core::Code.aliased_update, grown.origin);
        escape(self_, grown);
        return Value { exits: exits, .. };
    }
    if operation == collections::Op.set || operation == collections::Op.concat || operation == collections::Op.slice || operation == collections::Op.flatten || operation == collections::Op.prepend || operation == collections::Op.append {
        // A new container whose elements are copies of the inputs'.
        let shares = elementHolds(self_, m, n.ty);
        var exits = false;
        var inputs_unique = true;
        for child, position in children {
            let container_input = position == 0 || operation == collections::Op.concat;
            let value = visit(self_, m, child);
            exits = exits || value.exits;
            if !container_input || shares { escape(self_, value); }
            // A bound append to a reference used once grows that input in
            // place, so the result shares its storage.
            if bound && operation == collections::Op.append && position == 0 && m.node(child).tag == core::Tag.reference {
                inputs_unique = local(self_, value.origin) && unique(self_.facts[value.origin]);
            }
        }
        if !inputs_unique { return Value { exits: exits, .. }; }
        let fact = freshContainer(self_, m, n.ty, false);
        return Value { fact: fact, exits: exits, .. };
    }
    if operation == collections::Op.fill || operation == collections::Op.generate {
        var exits = false;
        var gen_elements_deep = false;
        let cap_base = self_.captured.len;
        for child, ci in children {
            if operation == collections::Op.generate && m.node(child).tag == core::Tag.closure {
                let from = self_.captured.len;
                for binding in m.closureCaptures(child) {
                    if local(self_, binding) && self_.facts[binding] != spent { self_.captured.push(Captured { binding: binding, fact: self_.facts[binding], stamp: 0, .. }); }
                }
                self_.last_closure_result_deep = false;
                let value = visitEscaping(self_, m, child);
                if ci == 1 { gen_elements_deep = self_.last_closure_result_deep; }
                for at in from..self_.captured.len { self_.captured[at].stamp = self_.touch[self_.captured[at].binding]; }
                exits = value.exits || exits;
            } else {
                let value = visitEscaping(self_, m, child);
                if operation == collections::Op.generate && ci == 1 && m.node(child).tag == core::Tag.reference {
                    let b = m.node(child).a;
                    if b != 0 && b < m.bindings.len && trusted(self_, m, b) && m.bindings[b].capability_parameters.owned_results {
                        let elem = storage::arrayElement(m.types, n.ty);
                        if elem.present && !isNonUniqueStorage(m, elem.value) && !lends(self_, m, elem.value) && !openType(self_, m, elem.value) {
                            gen_elements_deep = true;
                        }
                    }
                }
                exits = value.exits || exits;
            }
        }
        if gen_elements_deep || (!elementHolds(self_, m, n.ty) && !lends(self_, m, n.ty) && !openType(self_, m, n.ty)) {
            giveBack(self_, cap_base);
        } else {
            self_.captured.resize(cap_base);
        }
        let fact = freshContainer(self_, m, n.ty, gen_elements_deep);
        return Value { fact: fact, exits: exits, .. };
    }
    let exits = visitChildren(self_, m, id);
    return Value { exits: exits, .. };
}

recursive fn storageOp(self_: Analyzer&, m: const Module&, id: u32, rebind: bool, brief: bool, lends_to: u32) -> Value {
    let n = m.node(id);
    let children = m.children(id);
    let operation, unknown = ops::opFromCode(n.c);
    if unknown == err::Error.none {
        if operation == ops::Op.unzip {
            let input = visit(self_, m, children[0]);
            let has_aliases = elementHolds(self_, m, m.typeOf(children[0]));
            if has_aliases { escape(self_, input); }
            return Value { fact: if has_aliases { none } else { deep }, exits: input.exits, .. };
        }
        if operation == ops::Op.zip {
            let inputs = children[0];
            if m.node(inputs).tag != core::Tag.product || (!brief && lends_to == 0) {
                return visit(self_, m, inputs);
            }
            // The tuple is only a way to group the readers. The zip
            // borrows each input until its last use or the end of the loop.
            var exits = false;
            for part in m.children(inputs) {
                if brief { self_.brief_node = part; }
                else if lends_to != 0 { self_.let_node = part; self_.let_holder = lends_to; }
                let value = visit(self_, m, part);
                held(self_, m, part, value, lends_to, brief);
                exits = exits || value.exits;
            }
            return Value { exits: exits, .. };
        }
        if operation == ops::Op.length || operation == ops::Op.zip_length || operation == ops::Op.index || operation == ops::Op.index_value {
            let container = visit(self_, m, children[0]);
            var exits = container.exits;
            for child in children[1..] { let value = visitEscaping(self_, m, child); exits = value.exits || exits; }
            return Value { exits: exits, .. };
        }
        if operation == ops::Op.with_indices {
            let callback = children[1];
            if m.node(callback).tag == core::Tag.closure {
                for capture in m.closureCaptures(callback) {
                    let ty = m.binding(capture).ty;
                    let shape = storage::info(m.types, ty);
                    let read_only = shape.present && storage::isView(shape.value.kind);
                    if !read_only && (holds(self_, m, ty) || lends(self_, m, ty)) {
                        rejectSubject(self_, m, callback, core::Code.kept_value, capture);
                    }
                }
            }
            if lends(self_, m, n.ty) || calls(self_, m, n.ty) {
                reject(self_, m, id, core::Code.lent_result_value);
            }
            let arrow = m.types.node(m.typeOf(callback));
            let input = m.types.node(arrow.a);
            let mask: u32 = if input.tag == types::Tag.usage && input.b == squid_parse_ast::usagekind_own {1} else {0};
            let exits, _, _, _ = ownArguments(self_, m, children, mask, n.ty, 0, 0, 0, false);
            let fact = if holds(self_, m, n.ty) {deep} else {none};
            return Value {fact: fact, exits: exits, ..};
        }
        if operation == ops::Op.indices {
            let container = visit(self_, m, children[0]);
            return Value {fact: freshContainer(self_, m, n.ty, false), exits: container.exits, ..};
        }
        if operation == ops::Op.truncate || operation == ops::Op.pop || operation == ops::Op.pop_front || operation == ops::Op.remove {
            let container = visit(self_, m, children[0]);
            let place_base = self_.argument_places.len;
            if local(self_, container.origin) {
                var locked = Place { binding: container.origin, .. };
                let src, found = source(self_, m, children[0]);
                if found && src.binding == container.origin { locked = src; }
                self_.argument_places.push(locked);
            }
            var exits = container.exits;
            for child in children[1..] { let value = visitEscaping(self_, m, child); exits = value.exits || exits; }
            self_.argument_places.resize(place_base);
            let base, ok = ownedInPlacePath(self_, m, children[0], container.origin);
            if !ok {
                rejectSubject(self_, m, id, core::Code.aliased_update, container.origin);
                return Value { exits: exits, .. };
            }
            if operation == ops::Op.truncate {
                let direct_rebind = rebind && base.len == 0 && local(self_, container.origin) && m.node(children[0]).tag == core::Tag.reference;
                if container.origin != 0 && (direct_rebind || moves(self_, m, children[0], container.origin)) {
                    let fact = self_.facts[container.origin];
                    kill(self_, container.origin);
                    return Value { fact: fact, exits: exits, .. };
                }
                return Value { fact: container.fact, origin: container.origin, exits: exits, .. };
            }
            if local(self_, container.origin) && self_.loan_holds[container.origin] != 0 && holds(self_, m, n.ty) {
                let old = self_.facts[container.origin];
                kill(self_, container.origin);
                set(self_, container.origin, old);
            }
            return Value { exits: exits, .. };
        }
        if operation == ops::Op.zip_start || operation == ops::Op.zip_step {
            if brief { self_.brief_node = children[0]; }
            else if lends_to != 0 { self_.let_node = children[0]; self_.let_holder = lends_to; }
            return visit(self_, m, children[0]);
        }
        if operation == ops::Op.read {
            let container = visit(self_, m, children[0]);
            let index = visitEscaping(self_, m, children[1]);
            let exits = container.exits || index.exits;
            if holds(self_, m, n.ty) { return readRow(self_, m, children[0], n.ty, container, exits); }
            return Value { exits: exits, .. };
        }
        if operation == ops::Op.load {
            let container = visit(self_, m, children[0]);
            if holds(self_, m, n.ty) { return Value { origin: container.origin, exits: container.exits, .. }; }
            return Value { exits: container.exits, .. };
        }
        if ops::formsView(operation) || operation == ops::Op.ref || operation == ops::Op.at || operation == ops::Op.link {
            // A view, ref, or link borrows the storage it names, as a value read out
            // of it does: it is given back where the borrow is last used.
            let container = visit(self_, m, children[0]);
            var exits = container.exits;
            for child in children[1..] { let value = visitEscaping(self_, m, child); exits = value.exits || exits; }
            return Value { origin: container.origin, exits: exits, .. };
        }
        if operation == ops::Op.push_sized {
            // Consumes unique ownership of the sized array and returns a new length type.
            let container = visit(self_, m, children[0]);
            let fresh = container.origin == 0 && unique(container.fact);
            let place_base = self_.argument_places.len;
            if local(self_, container.origin) {
                var locked = Place { binding: container.origin, .. };
                let src, found = source(self_, m, children[0]);
                if found && src.binding == container.origin { locked = src; }
                self_.argument_places.push(locked);
            }
            let value = visit(self_, m, children[1]);
            let pushed = taken(self_, m, children[1], value);
            self_.argument_places.resize(place_base);
            let exits = container.exits || value.exits;
            let pushed_shared = elementHolds(self_, m, m.typeOf(children[0])) && pushed != deep && !ownedAs(self_, m, pushed, m.typeOf(children[1]), 0);
            if fresh {
                var fact = container.fact;
                var wsite = container.weakened_site;
                if pushed_shared && fact == deep { fact = shell; wsite = children[1]; }
                return Value { fact: fact, exits: exits, weakened_site: wsite, .. };
            }
            let base, ok = ownedInPlacePath(self_, m, children[0], container.origin);
            if !ok || container.origin == 0 || !moves(self_, m, children[0], container.origin) {
                rejectSubject(self_, m, id, core::Code.aliased_update, container.origin);
                escape(self_, container);
                return Value { exits: exits, .. };
            }
            if self_.in_fork != 0 && local(self_, base.binding) {
                let vt = nodeTaint(self_, m, children[1], 0);
                if vt != 0 { setForkTaint(self_, base.binding, maxU32(getForkTaint(self_, base.binding), vt)); }
            }
            var fact = self_.facts[container.origin];
            var wsite: u32 = if local(self_, container.origin) { self_.weakened_at[container.origin] } else { 0 };
            if pushed_shared && fact == deep { fact = shell; wsite = children[1]; }
            kill(self_, container.origin);
            return Value { fact: fact, exits: exits, weakened_site: wsite, .. };
        }
        if operation == ops::Op.pop_sized {
            // Consumes unique ownership of the sized array and returns `(#[n; a], a)`.
            let container = visit(self_, m, children[0]);
            let fresh = container.origin == 0 && unique(container.fact);
            if fresh {
                let arr_fact = container.fact;
                let elem_fact = if arr_fact == deep { deep } else { none };
                let mark = self_.scratch.len;
                if arr_fact != deep { self_.scratch.push(Entry { field: 0, fact: arr_fact }); }
                if elem_fact != deep { self_.scratch.push(Entry { field: 1, fact: elem_fact }); }
                let fact = makeRecord(self_, deep, mark);
                self_.scratch.resize(mark);
                return Value { fact: fact, exits: container.exits, .. };
            }
            let _, ok = ownedInPlacePath(self_, m, children[0], container.origin);
            if !ok || container.origin == 0 || !moves(self_, m, children[0], container.origin) {
                rejectSubject(self_, m, id, core::Code.aliased_update, container.origin);
                escape(self_, container);
                return Value { exits: container.exits, .. };
            }
            let arr_fact = self_.facts[container.origin];
            kill(self_, container.origin);
            let elem_fact = if arr_fact == deep { deep } else { none };
            let mark = self_.scratch.len;
            if arr_fact != deep { self_.scratch.push(Entry { field: 0, fact: arr_fact }); }
            if elem_fact != deep { self_.scratch.push(Entry { field: 1, fact: elem_fact }); }
            let fact = makeRecord(self_, deep, mark);
            self_.scratch.resize(mark);
            return Value { fact: fact, exits: container.exits, .. };
        }
        if operation == ops::Op.swap {
            // Mutates two slots in place and preserves exact array ownership (`deep` or `shell`).
            let container = visit(self_, m, children[0]);
            let fresh = container.origin == 0 && unique(container.fact);
            let place_base = self_.argument_places.len;
            if local(self_, container.origin) {
                var locked = Place { binding: container.origin, .. };
                let src, found = source(self_, m, children[0]);
                if found && src.binding == container.origin { locked = src; }
                self_.argument_places.push(locked);
            }
            let iv = visitEscaping(self_, m, children[1]);
            let jv = visitEscaping(self_, m, children[2]);
            self_.argument_places.resize(place_base);
            let exits = container.exits || iv.exits || jv.exits;
            if fresh {
                return Value { fact: container.fact, exits: exits, weakened_site: container.weakened_site, .. };
            }
            let base, ok = ownedInPlacePath(self_, m, children[0], container.origin);
            if !ok {
                rejectSubject(self_, m, id, core::Code.aliased_update, container.origin);
                escape(self_, container);
                return Value { exits: exits, .. };
            }
            let direct_rebind = rebind && base.len == 0 && local(self_, container.origin) && m.node(children[0]).tag == core::Tag.reference;
            if container.origin != 0 && (direct_rebind || moves(self_, m, children[0], container.origin)) {
                let fact = self_.facts[container.origin];
                let wsite: u32 = if local(self_, container.origin) { self_.weakened_at[container.origin] } else { 0 };
                kill(self_, container.origin);
                return Value { fact: fact, exits: exits, weakened_site: wsite, .. };
            }
            return Value { origin: container.origin, exits: exits, .. };
        }
        if operation == ops::Op.replace_at {
            // Consumes unique ownership of the array, inserts `val` at `i`, and extracts the old element `(arr, old)`.
            let container = visit(self_, m, children[0]);
            let fresh = container.origin == 0 && unique(container.fact);
            let place_base = self_.argument_places.len;
            if local(self_, container.origin) {
                var locked = Place { binding: container.origin, .. };
                let src, found = source(self_, m, children[0]);
                if found && src.binding == container.origin { locked = src; }
                self_.argument_places.push(locked);
            }
            let iv = visitEscaping(self_, m, children[1]);
            let val_child = children[2];
            let value = visit(self_, m, val_child);
            checkStoredStream(self_, m, val_child, value);
            let inserted = taken(self_, m, val_child, value);
            self_.argument_places.resize(place_base);
            let exits = container.exits || iv.exits || value.exits;
            let inserted_shared = elementHolds(self_, m, m.typeOf(children[0])) && inserted != deep && !ownedAs(self_, m, inserted, m.typeOf(val_child), 0);
            if fresh {
                let orig_fact = container.fact;
                var arr_fact = orig_fact;
                if inserted_shared && arr_fact == deep { arr_fact = shell; }
                let elem_fact = if orig_fact == deep { deep } else { none };
                let mark = self_.scratch.len;
                if arr_fact != deep { self_.scratch.push(Entry { field: 0, fact: arr_fact }); }
                if elem_fact != deep { self_.scratch.push(Entry { field: 1, fact: elem_fact }); }
                let fact = makeRecord(self_, deep, mark);
                self_.scratch.resize(mark);
                return Value { fact: fact, exits: exits, .. };
            }
            let base, ok = ownedInPlacePath(self_, m, children[0], container.origin);
            if !ok || container.origin == 0 || !moves(self_, m, children[0], container.origin) {
                rejectSubject(self_, m, id, core::Code.aliased_update, container.origin);
                escape(self_, container);
                return Value { exits: exits, .. };
            }
            if self_.in_fork != 0 && local(self_, base.binding) {
                let vt = nodeTaint(self_, m, val_child, 0);
                if vt != 0 { setForkTaint(self_, base.binding, maxU32(getForkTaint(self_, base.binding), vt)); }
            }
            let orig_fact = self_.facts[container.origin];
            kill(self_, container.origin);
            var arr_fact = orig_fact;
            if inserted_shared && arr_fact == deep { arr_fact = shell; }
            let elem_fact = if orig_fact == deep { deep } else { none };
            let mark = self_.scratch.len;
            if arr_fact != deep { self_.scratch.push(Entry { field: 0, fact: arr_fact }); }
            if elem_fact != deep { self_.scratch.push(Entry { field: 1, fact: elem_fact }); }
            let fact = makeRecord(self_, deep, mark);
            self_.scratch.resize(mark);
            return Value { fact: fact, exits: exits, .. };
        }
        if operation == ops::Op.push || operation == ops::Op.push_front || operation == ops::Op.insert {
            // Mutates in place and returns the same storage; requires unique
            // ownership of the target container.
            let container = visit(self_, m, children[0]);
            let fresh = container.origin == 0 && unique(container.fact);
            let place_base = self_.argument_places.len;
            if local(self_, container.origin) {
                var locked = Place { binding: container.origin, .. };
                let src, found = source(self_, m, children[0]);
                if found && src.binding == container.origin { locked = src; }
                self_.argument_places.push(locked);
            }
            var exits = container.exits;
            var val_child = children[1];
            if operation == ops::Op.insert {
                let idx_val = visitEscaping(self_, m, children[1]);
                exits = exits || idx_val.exits;
                val_child = children[2];
            }
            let value = visit(self_, m, val_child);
            checkStoredStream(self_, m, val_child, value);
            let pushed = taken(self_, m, val_child, value);
            self_.argument_places.resize(place_base);
            exits = exits || value.exits;
            let pushed_shared = elementHolds(self_, m, m.typeOf(children[0])) && pushed != deep && !ownedAs(self_, m, pushed, m.typeOf(val_child), 0);
            if fresh {
                var fact = container.fact;
                var wsite = container.weakened_site;
                if pushed_shared && fact == deep { fact = shell; wsite = val_child; }
                return Value { fact: fact, exits: exits, weakened_site: wsite, .. };
            }
            let base, ok = ownedInPlacePath(self_, m, children[0], container.origin);
            if !ok {
                rejectSubject(self_, m, id, core::Code.aliased_update, container.origin);
                escape(self_, container);
                return Value { exits: exits, .. };
            }
            if self_.in_fork != 0 && local(self_, base.binding) {
                let vt = nodeTaint(self_, m, val_child, 0);
                if vt != 0 { setForkTaint(self_, base.binding, maxU32(getForkTaint(self_, base.binding), vt)); }
            }
            // A local pushed at its last read or direct rebinding hands its storage on.
            let direct_rebind = rebind && base.len == 0 && local(self_, container.origin) && m.node(children[0]).tag == core::Tag.reference;
            if container.origin != 0 && (direct_rebind || moves(self_, m, children[0], container.origin)) {
                var fact = self_.facts[container.origin];
                var wsite: u32 = if local(self_, container.origin) { self_.weakened_at[container.origin] } else { 0 };
                if pushed_shared && fact == deep { fact = shell; wsite = val_child; }
                kill(self_, container.origin);
                return Value { fact: fact, exits: exits, weakened_site: wsite, .. };
            }
            if pushed_shared {
                sharedIntoPlace(self_, base);
                if self_.collect_origins && local(self_, base.binding) && self_.weakened_at[base.binding] == 0 {
                    self_.weakened_at[base.binding] = val_child;
                }
            }
            return Value { origin: container.origin, exits: exits, .. };
        }
        if operation == ops::Op.reverse || operation == ops::Op.slice {
            let input_ty = m.typeOf(children[0]);
            let container = visit(self_, m, children[0]);
            var exits = container.exits;
            for child in children[1..] { let v = visitEscaping(self_, m, child); exits = exits || v.exits; }
            if !storage::isShared(m.types, input_ty) && elementHolds(self_, m, n.ty) { escape(self_, container); }
            return Value { fact: freshContainer(self_, m, n.ty, false), exits: exits, .. };
        }
        if operation == ops::Op.split {
            let input_ty = m.typeOf(children[0]);
            let container = visit(self_, m, children[0]);
            let idx_val = visitEscaping(self_, m, children[1]);
            let exits = container.exits || idx_val.exits;
            let out_seq_ty = storage::unwrapShared(m.types, input_ty);
            if !storage::isShared(m.types, input_ty) && elementHolds(self_, m, out_seq_ty) { escape(self_, container); }
            var fact: Fact = none;
            if !elementHolds(self_, m, out_seq_ty) { fact = deep; }
            return Value { fact: fact, exits: exits, .. };
        }
        if operation == ops::Op.concat {
            let ty0 = m.typeOf(children[0]);
            let ty1 = m.typeOf(children[1]);
            let c0 = visit(self_, m, children[0]);
            let c1 = visit(self_, m, children[1]);
            let exits = c0.exits || c1.exits;
            let uncopied = elementHolds(self_, m, n.ty);
            if !storage::isShared(m.types, ty0) && uncopied { escape(self_, c0); }
            if !storage::isShared(m.types, ty1) && uncopied { escape(self_, c1); }
            return Value { fact: freshContainer(self_, m, n.ty, false), exits: exits, .. };
        }
        if operation == ops::Op.repeat {
            let cnt = visitEscaping(self_, m, children[0]);
            let val = visit(self_, m, children[1]);
            let exits = cnt.exits || val.exits;
            if elementHolds(self_, m, n.ty) {
                escape(self_, val);
                return Value { fact: shell, exits: exits, weakened_site: children[1], .. };
            }
            return Value { fact: deep, exits: exits, .. };
        }
        if operation == ops::Op.ramp {
            let a = visitEscaping(self_, m, children[0]);
            let b = visitEscaping(self_, m, children[1]);
            let c = visitEscaping(self_, m, children[2]);
            return Value { fact: deep, exits: a.exits || b.exits || c.exits, .. };
        }
        if operation == ops::Op.from_frozen {
            let arr = visit(self_, m, children[0]);
            return Value { fact: freshContainer(self_, m, n.ty, false), exits: arr.exits, .. };
        }
        if operation == ops::Op.with_capacity {
            let cap = visitEscaping(self_, m, children[0]);
            return Value { fact: deep, exits: cap.exits, .. };
        }
        if operation == ops::Op.reserve {
            let container = visit(self_, m, children[0]);
            let fresh = container.origin == 0 && unique(container.fact);
            let place_base = self_.argument_places.len;
            if local(self_, container.origin) {
                var locked = Place { binding: container.origin, .. };
                let src, found = source(self_, m, children[0]);
                if found && src.binding == container.origin { locked = src; }
                self_.argument_places.push(locked);
            }
            let cap = visitEscaping(self_, m, children[1]);
            self_.argument_places.resize(place_base);
            let exits = container.exits || cap.exits;
            if fresh { return Value { fact: container.fact, exits: exits, .. }; }
            let base, ok = ownedInPlacePath(self_, m, children[0], container.origin);
            if !ok {
                rejectSubject(self_, m, id, core::Code.aliased_update, container.origin);
                escape(self_, container);
                return Value { exits: exits, .. };
            }
            let direct_rebind = rebind && base.len == 0 && local(self_, container.origin) && m.node(children[0]).tag == core::Tag.reference;
            if container.origin != 0 && (direct_rebind || moves(self_, m, children[0], container.origin)) {
                let fact = self_.facts[container.origin];
                kill(self_, container.origin);
                return Value { fact: fact, exits: exits, .. };
            }
            return Value { origin: container.origin, exits: exits, .. };
        }
        if operation == ops::Op.extend {
            let container = visit(self_, m, children[0]);
            let fresh = container.origin == 0 && unique(container.fact);
            let place_base = self_.argument_places.len;
            if local(self_, container.origin) {
                var locked = Place { binding: container.origin, .. };
                let src, found = source(self_, m, children[0]);
                if found && src.binding == container.origin { locked = src; }
                self_.argument_places.push(locked);
            }
            let more = visit(self_, m, children[1]);
            self_.argument_places.resize(place_base);
            let exits = container.exits || more.exits;
            let dst_ty = m.typeOf(children[0]);
            var elem_shared = false;
            if elementHolds(self_, m, dst_ty) {
                let elem_opt = storage::iterableElement(m.types, dst_ty);
                if elem_opt.present && copyKeepsLoan(self_, m, elem_opt.value) {
                    elem_shared = true;
                    escape(self_, more);
                }
            }
            if fresh {
                var fact = container.fact;
                var wsite = container.weakened_site;
                if elem_shared && fact == deep { fact = shell; wsite = children[1]; }
                return Value { fact: fact, exits: exits, weakened_site: wsite, .. };
            }
            let base, ok = ownedInPlacePath(self_, m, children[0], container.origin);
            if !ok {
                rejectSubject(self_, m, id, core::Code.aliased_update, container.origin);
                escape(self_, container);
                return Value { exits: exits, .. };
            }
            if self_.in_fork != 0 && local(self_, base.binding) && elementHolds(self_, m, dst_ty) {
                let vt = nodeTaint(self_, m, children[1], 0);
                if vt != 0 { setForkTaint(self_, base.binding, maxU32(getForkTaint(self_, base.binding), vt)); }
            }
            let direct_rebind = rebind && base.len == 0 && local(self_, container.origin) && m.node(children[0]).tag == core::Tag.reference;
            if container.origin != 0 && (direct_rebind || moves(self_, m, children[0], container.origin)) {
                var fact = self_.facts[container.origin];
                var wsite: u32 = if local(self_, container.origin) { self_.weakened_at[container.origin] } else { 0 };
                if elem_shared && fact == deep { fact = shell; wsite = children[1]; }
                kill(self_, container.origin);
                return Value { fact: fact, exits: exits, weakened_site: wsite, .. };
            }
            if elem_shared {
                sharedIntoPlace(self_, base);
                if self_.collect_origins && local(self_, base.binding) && self_.weakened_at[base.binding] == 0 {
                    self_.weakened_at[base.binding] = children[1];
                }
            }
            return Value { origin: container.origin, exits: exits, .. };
        }
        if operation == ops::Op.copy {
            let container = copyInput(self_, m, children[0], n.ty, lends_to);
            if container.fact == once { return container; }
            var fact = copyResultFact(self_, m, n.ty, 0);
            let input = m.node(children[0]);
            if fact != deep && input.tag == core::Tag.comptime_meta && input.c == 0 {
                // A field projection has an open type until expansion. If
                // copying every field of the concrete record is deep, so
                // is copying whichever one the current iteration selects.
                let owner = m.typeOf(input.a);
                if !openType(self_, m, owner) && copyResultFact(self_, m, owner, 0) == deep { fact = deep; }
            }
            return Value { fact: fact, exits: container.exits, .. };
        }
        if operation == ops::Op.share {
            // `@freeze x`: takes over a linear value in O(1) and produces `*T`,
            // or freezes a closure/partial application into `*(A -> B)` (2B)
            // provided all captures are inline or `*T` (no linear/borrowed captures).
            let child = children[0];
            let input_ty = unwrapUsage(m, m.typeOf(child));
            if input_ty < m.types.nodes.len && m.types.node(input_ty).tag == types::Tag.function {
                let container = visit(self_, m, child);
                if closureNonFreezable(self_, m, child) { reject(self_, m, child, core::Code.own_function_value); }
                return Value { fact: none, exits: container.exits, .. };
            }
            if storage::isShared(m.types, input_ty) {
                let container = visit(self_, m, child);
                return Value { fact: none, exits: container.exits, .. };
            }
            // The outer array still needs the ordinary deep ownership
            // check and move below. A polymorphic element is checked at
            // specialization, once its concrete layout is available.
            let shape = m.types.node(input_ty);
            var generic_array = false;
            if shape.tag == types::Tag.array {
                let elem = m.types.node(shape.a).tag;
                generic_array = elem == types::Tag.variable || elem == types::Tag.rigid || elem == types::Tag.bound;
            }
            if !generic_array && openType(self_, m, input_ty) {
                let container = visit(self_, m, child);
                if !self_.dry {
                    var is_owned = container.origin == 0 && container.fact == deep;
                    if container.origin != 0 && local(self_, container.origin) {
                        is_owned = unique(self_.facts[container.origin]) && !partShared(self_, self_.facts[container.origin]);
                    }
                    if !is_owned {
                        rejectSubject(self_, m, child, core::Code.own_argument, container.origin);
                    } else {
                        reject(self_, m, child, core::Code.own_function_value);
                    }
                }
                escape(self_, container);
                return Value { fact: none, exits: container.exits, .. };
            }
            if lends(self_, m, input_ty) {
                let container = visit(self_, m, child);
                if !self_.dry {
                    if calls(self_, m, input_ty) {
                        reject(self_, m, child, core::Code.own_function_value);
                    } else {
                        rejectSubject(self_, m, child, core::Code.own_argument, container.origin);
                    }
                }
                escape(self_, container);
                return Value { fact: none, exits: container.exits, .. };
            }
            if !holds(self_, m, input_ty) {
                let container = visit(self_, m, child);
                return Value { fact: none, exits: container.exits, .. };
            }
            var named: u32 = 0;
            if m.node(child).tag == core::Tag.reference {
                let target = m.reference(child);
                if (target.unit == 0 || target.unit == m.unit) && local(self_, target.binding) { named = target.binding; }
            }
            var part = Place { .. };
            if named == 0 {
                let target, found = place(self_, m, child);
                if found && target.len != 0 && local(self_, target.binding) { part = target; }
            }
            var was_spent = named != 0 && self_.facts[named] == spent;
            if part.len != 0 && partFact(self_, self_.facts[part.binding], part.fields[..part.len]) == spent { was_spent = true; }
            let value = visit(self_, m, child);
            if was_spent { return Value { fact: none, exits: value.exits, .. }; }
            var accepted = false;
            var loop_id: u32 = 0;
            if self_.loops.len != 0 { loop_id = self_.loops[self_.loops.len - 1].id; }
            if value.origin == 0 {
                accepted = ownedAs(self_, m, value.fact, input_ty, 0);
            } else if named != 0 {
                accepted = ownedInScope(self_, named, loop_id) && ownedAs(self_, m, self_.facts[named], input_ty, 0);
            } else if part.len != 0 && value.origin == part.binding {
                let fact = partFact(self_, self_.facts[part.binding], part.fields[..part.len]);
                accepted = ownedInScope(self_, part.binding, loop_id) && fact != spent && ownedAs(self_, m, fact, input_ty, 0);
            }
            if !accepted {
                var subject: u32 = value.origin;
                if named != 0 { subject = named; } else if part.len != 0 { subject = part.binding; }
                rejectSubject(self_, m, child, core::Code.own_argument, subject);
            }
            if accepted && named != 0 {
                set(self_, named, spent);
                if self_.collect_origins { self_.killer[named] = id; }
            } else if accepted && part.len != 0 && value.origin == part.binding {
                let given = replace(self_, self_.facts[part.binding], part.fields[..part.len], spent);
                set(self_, part.binding, given);
                if self_.collect_origins { self_.killer[part.binding] = child; }
            } else {
                escape(self_, value);
            }
            return Value { fact: none, exits: value.exits, .. };
        }
        if operation == ops::Op.zeroize {
            // `@crypto.zeroize x`: linearly consumes a uniquely owned array, wipes its
            // allocated buffer with an optimization barrier, and marks `x` spent.
            let child = children[0];
            let input_ty = unwrapUsage(m, m.typeOf(child));
            var named: u32 = 0;
            if m.node(child).tag == core::Tag.reference {
                let target = m.reference(child);
                if (target.unit == 0 || target.unit == m.unit) && local(self_, target.binding) { named = target.binding; }
            }
            var part = Place { .. };
            if named == 0 {
                let target, found = place(self_, m, child);
                if found && target.len != 0 && local(self_, target.binding) { part = target; }
            }
            var was_spent = named != 0 && self_.facts[named] == spent;
            if part.len != 0 && partFact(self_, self_.facts[part.binding], part.fields[..part.len]) == spent { was_spent = true; }
            let value = visit(self_, m, child);
            if was_spent { return Value { fact: none, exits: value.exits, .. }; }
            var accepted = false;
            var loop_id: u32 = 0;
            if self_.loops.len != 0 { loop_id = self_.loops[self_.loops.len - 1].id; }
            if !storage::isShared(m.types, input_ty) && !lends(self_, m, input_ty) {
                if value.origin == 0 {
                    accepted = ownedAs(self_, m, value.fact, input_ty, 0);
                } else if named != 0 {
                    accepted = ownedInScope(self_, named, loop_id) && ownedAs(self_, m, self_.facts[named], input_ty, 0);
                } else if part.len != 0 && value.origin == part.binding {
                    let fact = partFact(self_, self_.facts[part.binding], part.fields[..part.len]);
                    accepted = ownedInScope(self_, part.binding, loop_id) && fact != spent && ownedAs(self_, m, fact, input_ty, 0);
                }
            }
            if !accepted && !self_.dry {
                var subject: u32 = value.origin;
                if named != 0 { subject = named; } else if part.len != 0 { subject = part.binding; }
                rejectSubject(self_, m, child, core::Code.own_argument, subject);
            }
            if accepted && named != 0 {
                set(self_, named, spent);
                if self_.collect_origins { self_.killer[named] = id; }
            } else if accepted && part.len != 0 && value.origin == part.binding {
                let given = replace(self_, self_.facts[part.binding], part.fields[..part.len], spent);
                set(self_, part.binding, given);
                if self_.collect_origins { self_.killer[part.binding] = child; }
            } else {
                escape(self_, value);
            }
            return Value { fact: none, exits: value.exits, .. };
        }
    }
    // References, views and links alias the storage they name.
    let exits = visitChildren(self_, m, id);
    return Value { exits: exits, .. };
}

// A conditional view borrows the union of the possible sources. The
// surrounding name keeps both loans until its final use.
fn choiceHolder(self_: Analyzer&, m: const Module&, ty: u32, holder: u32) -> u32 {
    if holder == 0 { return 0; }
    let item = element(self_, m, ty);
    if item.present && holds(self_, m, item.value) { return holder; }
    return viewHolder(self_, m, ty, holder);
}

recursive fn choiceValue(self_: Analyzer&, m: const Module&, id: u32, holder: u32) -> Value {
    if holder != 0 { self_.let_node = id; self_.let_holder = holder; }
    let value = visit(self_, m, id);
    if value.origin == 0 { return value; }
    let part = takeField(self_, m, id, value.origin, FieldUse.value);
    if part != none { return Value { fact: part, exits: value.exits, .. }; }
    if holder == 0 || (moves(self_, m, id, value.origin) && owns(self_, m, m.typeOf(id))) { return value; }
    held(self_, m, id, value, holder, false);
    return Value { exits: value.exits, .. };
}

recursive fn conditional(self_: Analyzer&, m: const Module&, id: u32, defer_else: bool = false, lends_to: u32 = 0) -> Value {
    let n = m.node(id);
    let holder = choiceHolder(self_, m, n.ty, lends_to);
    let condition = visitEscaping(self_, m, n.a);
    var join = joinInit(self_, m, id);
    self_.tentative += 1;
    let guards = self_.index_guards.len;
    if !self_.dry { self_.index_guards.push(IndexGuard { condition: n.a, yes: true }); }
    var first = choiceValue(self_, m, n.b, holder);
    self_.index_guards.resize(guards);
    if n.tag == core::Tag.if_value { first = armValue(self_, m, n.b, first); }
    if defer_else { giveBackLoans(self_, self_.statement_mark, LoanEnd.early_break); }
    arm(self_, m, join, 0, first);
    let mid = join.log;
    var second = Value { .. };
    if n.c != 0 {
        if !self_.dry { self_.index_guards.push(IndexGuard { condition: n.a, yes: false }); }
        second = choiceValue(self_, m, n.c, holder);
        self_.index_guards.resize(guards);
    }
    if n.tag == core::Tag.if_value { second = armValue(self_, m, n.c, second); }
    if defer_else {
        self_.block_joins.push(join);
        self_.tentative -= 1;
        return Value { exits: condition.exits || second.exits };
    }
    arm(self_, m, join, 1, second);
    alternatives(self_, join.begin, mid);
    self_.tentative -= 1;
    let value = finish(self_, m, join);
    var fact: Fact = none;
    if n.tag == core::Tag.if_value { fact = value.fact; }
    return Value { fact: fact, exits: condition.exits || value.exits, weakened_site: if fact == shell { value.weakened_site } else { 0 }, .. };
}

fn matchInputIsReadOnlyCollection(self_: Analyzer&, m: const Module&, id: u32, col: i64) -> bool {
    var saw_collection = false;
    for case_ in m.matchArms(id) {
        for row in m.armRows(case_) {
            let pats = m.rowPatterns(row);
            if col >= pats.len { return false; }
            let pid = pats[col];
            let ptag = m.pattern(pid).tag;
            if ptag == core::PatternTag.wildcard { continue; }
            if ptag != core::PatternTag.collection { return false; }
            if patternRetainsCollectionStorage(self_, m, pid, 0) { return false; }
            saw_collection = true;
        }
    }
    return saw_collection;
}

// A guard may inspect a value without consuming it. In a function
// result also allow flat snapshots such as (work, $Row {cost: work.costs[i]}).
// Find the final read of that owner without crossing a move or an effect.
recursive fn observing(self_: Analyzer&, m: const Module&, id: u32, owner: u32, last: u32&, depth: i64) -> bool {
    if id == 0 { return true; }
    if depth >= 32 { return false; }
    let n = m.node(id);
    match n.tag {
        reference => {
            if owner != 0 && m.localBinding(id) == owner && self_.last_read[id] { last = id; }
            return true;
        },
        constant => { return true; },
        scalar, logical => {
            return observing(self_, m, n.a, owner, last, depth + 1) &&
                observing(self_, m, n.b, owner, last, depth + 1);
        },
        project => {
            let signature = m.dispatchSignature(id);
            // An open row can leave a dispatch signature on a resolved field.
            if signature != 0 && (owner == 0 || m.projectionVariants(n.b).len == 0) {
                let member = calleeBinding(self_, m, id);
                if !trusted(self_, m, member) || readerOwnMask(m, member) != 0 ||
                    holds(self_, m, n.ty) || !arrowsHaveNoConcreteEffects(m, signature, 1) { return false; }
            }
            return observing(self_, m, n.a, owner, last, depth + 1);
        },
        array_op => {
            let op = m.arrayOperation(id);
            if op != collections::Op.length && (owner == 0 || op != collections::Op.get) { return false; }
        },
        storage => {
            let op, error = ops::opFromCode(n.c);
            if error != err::Error.none || (op != ops::Op.length &&
                (owner == 0 || (op != ops::Op.index && op != ops::Op.index_value))) { return false; }
        },
        construct => { return owner != 0 && observing(self_, m, n.b, owner, last, depth + 1); },
        record, product => { if owner == 0 { return false; } },
        call => {
            if owner == 0 { return false; }
            let info = m.call(id);
            let callee = bindingIndex(self_, info.target);
            if info.own != 0 || !trusted(self_, m, callee) || readerOwnMask(m, callee) != 0 ||
                !arrowsHaveNoConcreteEffects(m, info.callee_type, info.arguments.len) ||
                holds(self_, m, n.ty) || lends(self_, m, n.ty) || openType(self_, m, n.ty) { return false; }
            for arg in info.arguments {
                if calls(self_, m, m.typeOf(arg)) || !observing(self_, m, arg, owner, last, depth + 1) { return false; }
            }
            return true;
        },
        _ => { return false; },
    }
    for child in m.children(id) {
        if !observing(self_, m, child, owner, last, depth + 1) { return false; }
    }
    return true;
}

// A failed guard only reaches another arm if the patterns can overlap.
// Prove disjointness for simple tags and exact integer patterns. Leave
// ranges, payloads with the same tag and alternative rows conservative.
fn disjointArms(m: const Module&, left: core::MatchArm, right: core::MatchArm) -> bool {
    let a = m.armRows(left);
    let b = m.armRows(right);
    if a.len != 1 || b.len != 1 { return false; }
    let xs = m.rowPatterns(a[0]);
    let ys = m.rowPatterns(b[0]);
    if xs.len != ys.len { return false; }
    for pat, i in xs {
        let x = m.pattern(pat);
        let y = m.pattern(ys[i]);
        if x.tag != y.tag || x.ty != y.ty { continue; }
        if x.tag == core::PatternTag.constructor && m.constructor(x.a).tag != m.constructor(y.a).tag { return true; }
        if x.tag == core::PatternTag.constant && x.c == 0 && y.c == 0 && x.ty != 0 {
            let tag = m.types.node(x.ty).tag;
            if (types::isInteger(tag) || tag == types::Tag.boolean) && (x.a != y.a || x.b != y.b) { return true; }
        }
    }
    return false;
}

recursive fn match_(self_: Analyzer&, m: const Module&, id: u32, lends_to: u32) -> Value {
    let holder = choiceHolder(self_, m, m.typeOf(id), lends_to);
    let info = m.matchInfo(id);
    let inputs = m.matchInputs(id);
    // A guard may expose a binding before a different arm is selected.
    // Only a fresh value or the last read of a unique local can transfer.
    var ignored: u32 = 0;
    var transfer = inputs.len == 1;
    var transfer_fact: Fact = none;
    for branch in m.matchArms(id) {
        if m.armRows(branch).len != 1 || !observing(self_, m, branch.guard_, 0, ignored, 0) { transfer = false; }
    }
    var exits = false;
    var borrow_scrutinee: u32 = 0;
    var borrow_input: u32 = 0;
    for input, col in inputs {
        var value = visit(self_, m, input);
        let collection = matchInputIsReadOnlyCollection(self_, m, id, col);
        if transfer && !collection && value.origin != 0 && !storage::isShared(m.types, m.typeOf(input)) {
            let part = takeField(self_, m, input, value.origin, FieldUse.value);
            if part != none { value = Value { fact: part, exits: value.exits, .. }; }
        }
        if collection {
            transfer = false;
        } else if !self_.dry && inputs.len == 1 && col == 0 &&
            value.origin != 0 && local(self_, value.origin) &&
            unique(self_.facts[value.origin]) &&
            !moves(self_, m, input, value.origin) &&
            !storage::isShared(m.types, m.typeOf(input)) &&
            (m.node(input).tag == core::Tag.reference || m.node(input).tag == core::Tag.project) {
            var all_borrowable = true;
            let probe_mark = self_.children.len;
            for branch in m.matchArms(id) {
                if !observing(self_, m, branch.guard_, 0, ignored, 0) { all_borrowable = false; break; }
                for row in m.armRows(branch) {
                    let pats = m.rowPatterns(row);
                    if pats.len != 1 || !patternReaders(self_, m, pats[0], 0) { all_borrowable = false; break; }
                }
                self_.children.resize(probe_mark);
                if !all_borrowable { break; }
            }
            if all_borrowable {
                transfer = false;
                borrow_scrutinee = value.origin;
                borrow_input = input;
            } else {
                let fact = taken(self_, m, input, value);
                if transfer && !storage::isShared(m.types, m.typeOf(input)) && (fact == deep || (fact >= first_record && fact < spent)) {
                    transfer_fact = fact;
                } else {
                    transfer = false;
                }
            }
        } else {
            let fact = taken(self_, m, input, value);
            if transfer && !storage::isShared(m.types, m.typeOf(input)) && (fact == deep || (fact >= first_record && fact < spent)) {
                transfer_fact = fact;
            } else {
                transfer = false;
            }
        }
        exits = value.exits || exits;
    }
    var join = joinInit(self_, m, id);
    self_.tentative += 1;
    let paths_start = self_.case_reads.len;
    let moves_start = self_.guard_moves.len;
    for case_, index in m.matchArms(id) {
        // An unsuccessful guard can still have moved an outer owner.
        // Include that path in the next arm, then undo it with the arm.
        for at in moves_start..self_.guard_moves.len {
            let entry = self_.guard_moves[at];
            if disjointArms(m, m.matchArms(id)[entry.arm], case_) { continue; }
            let after = meet(self_, self_.facts[entry.binding], entry.fact);
            set(self_, entry.binding, after);
        }
        let arm_readers = self_.children.len;
        for row in m.armRows(case_) {
            let pats = m.rowPatterns(row);
            for pat_id, col in pats {
                if transfer && col == 0 {
                    let pat = m.pattern(pat_id);
                    if (pat.tag == core::PatternTag.constructor && pat.b != 0) ||
                        pat.tag == core::PatternTag.product ||
                        pat.tag == core::PatternTag.record_payload {
                        if transfer_fact == deep {
                            ownPattern(self_, m, pat_id, 0);
                        } else if transfer_fact >= first_record && transfer_fact < spent {
                            ownPatternWithFact(self_, m, pat_id, transfer_fact, 0);
                        }
                    }
                } else if borrow_scrutinee != 0 && col == 0 {
                    let _ = patternReaders(self_, m, pat_id, 0);
                }
                defineCollectionRestPatterns(self_, m, pat_id, 0);
                if self_.in_fork != 0 && col < inputs.len {
                    let taint = nodeTaint(self_, m, inputs[col], 0);
                    if taint != 0 { taintPattern(self_, m, pat_id, taint, 0); }
                }
            }
        }
        let arm_loan_mark = self_.loans.len;
        if borrow_scrutinee != 0 && self_.children.len > arm_readers {
            for name in self_.children[arm_readers..] { define(self_, name, none); }
            let primary = self_.children[arm_readers];
            held(self_, m, borrow_input, Value { origin: borrow_scrutinee, .. }, primary, false);
            if self_.children.len > arm_readers + 1 && self_.loan_holds[primary] != 0 {
                for name in self_.children[arm_readers + 1..] {
                    if !transferLoans(self_, primary, name, false) {
                        keepLoans(self_, primary, true);
                        break;
                    }
                }
            }
        }
        self_.children.resize(arm_readers);
        var guard_exits = false;
        if case_.guard_ != 0 {
            let mark = self_.trail.len;
            let guarded = visitEscaping(self_, m, case_.guard_);
            guard_exits = guarded.exits;
            if !self_.dry && !guard_exits {
                for at in mark..self_.trail.len {
                    let change = self_.trail[at];
                    let fact = self_.facts[change.binding];
                    if !change.defined && partSpent(self_, fact) {
                        self_.guard_moves.push(GuardMove { arm: index, binding: change.binding, fact: fact });
                    }
                }
            }
        }
        // Guards run before a choice. On a miss later arms can still
        // read everything the guard used, even if its own body returns.
        let begin = self_.reads.len;
        join.log = begin;
        var body = Value { .. };
        if case_.body != 0 { body = choiceValue(self_, m, case_.body, holder); }
        body = armValue(self_, m, case_.body, body);
        body.exits = body.exits || guard_exits;
        if !self_.dry && arm_loan_mark < self_.loans.len && !body.exits {
            if body.origin != 0 && local(self_, body.origin) && self_.loan_holds[body.origin] != 0 {
                keepLoans(self_, body.origin, true);
            }
            giveBackLoans(self_, arm_loan_mark, LoanEnd.last_read);
        }
        arm(self_, m, join, index, body);
        if !self_.dry && arm_loan_mark < self_.loans.len {
            // Undo any arm-scoped loan entries whose holders are out of scope before the next arm.
            var all_dead = true;
            for lat in arm_loan_mark..self_.loans.len {
                if self_.loans[lat].live {
                    let h = self_.loans[lat].holder;
                    if !local(self_, h) || self_.loan_ended[h] {
                        self_.loans[lat].live = false;
                        if local(self_, h) && self_.loan_holds[h] != 0 { self_.loan_holds[h] -= 1; }
                    } else {
                        all_dead = false;
                    }
                }
            }
            if all_dead {
                self_.loan_fields.resize(self_.loans[arm_loan_mark].start);
                self_.loans.resize(arm_loan_mark);
            }
        }
        if self_.dry && begin < join.log {
            self_.case_reads.push(begin);
            self_.case_reads.push(join.log);
        }
    }
    while self_.case_reads.len > paths_start {
        alternatives(self_, self_.case_reads[self_.case_reads.len - 2], self_.case_reads[self_.case_reads.len - 1]);
        self_.case_reads.resize(self_.case_reads.len - 2);
    }
    self_.guard_moves.resize(moves_start);
    self_.tentative -= 1;
    let value = finish(self_, m, join);
    var fact = value.fact;
    if info.statement { fact = none; }
    return Value { fact: fact, exits: exits || value.exits, weakened_site: if fact == shell { value.weakened_site } else { 0 }, .. };
}

// A positional builder visits each field once. A single projection
// of an otherwise dead, deeply owned tuple can therefore transfer the
// field just as an irrefutable tuple pattern would. Restrict this to
// straight-line bodies with no other way to observe the tuple.
fn movesTupleField(self_: const Analyzer&, m: const Module&, id: u32, binding: u32) -> bool {
    if self_.dry || !local(self_, binding) || self_.facts[binding] != deep || self_.loan_holds[binding] != 0 ||
        self_.loops.len != 1 || self_.function_roots.len == 0 || self_.born[binding] != 0 ||
        self_.home[binding] != self_.function_roots[self_.function_roots.len - 1] ||
        withCellSlot(self_, binding) >= 0 { return false; }
    let field = m.node(id);
    let loop_node = m.node(self_.loops[0].id);
    if loop_node.tag != core::Tag.comptime_for || m.extra[loop_node.c + 2] != 3 ||
        field.b != loop_node.a || m.node(field.a).tag != core::Tag.reference ||
        !self_.last_read[field.a] { return false; }
    var pending: u32[>..<] = [];
    pending.push(loop_node.b);
    var found = false;
    while pending.len != 0 {
        let current = pending.pop();
        if current == 0 { continue; }
        let node = m.node(current);
        match node.tag {
            reference => {
                let ref_ = m.reference(current);
                if (ref_.unit == 0 || ref_.unit == m.unit) && ref_.binding == binding {
                    if found || current != field.a { return false; }
                    found = true;
                }
            },
            suite, block_, bind, pattern_bind, return_, product, call, apply, project, logical, constant, comptime_meta => {
                appendChildren(pending, m, current);
            },
            _ => { return false; },
        }
    }
    return found;
}

recursive fn comptimeFor(self_: Analyzer&, m: const Module&, id: u32) -> Value {
    let n = m.node(id);
    if m.extra[n.c + 2] == 4 {
        let _ = visit(self_, m, m.extra[n.c + 3]);
        let _ = visit(self_, m, m.extra[n.c + 4]);
    }
    let cstart = m.extra[n.c];
    let clen = m.extra[n.c + 1];
    let carries = m.loop_carries[cstart..cstart + clen];
    let count = carries.len;
    let incoming = self_.loop_facts.len;
    let assumed = incoming + count;
    let result = assumed + count;
    let outgoing = result + count;
    for carry in carries {
        self_.loop_facts.push(incomingFact(self_, carry, id));
    }
    for at in 0..count { let fact = self_.loop_facts[incoming + at]; self_.loop_facts.push(fact); }
    for at in 0..count * 2 { self_.loop_facts.push(none); }
    var fact: Fact = none;
    if self_.probing != 0 {
        let outer_start = self_.loop_outer.len;
        fact = comptimeForPass(self_, m, id, carries, assumed);
        applyComptimeOuter(self_, outer_start);
    } else {
        self_.probing += 1;
        let mark = self_.trail.len;
        let loan_mark = self_.loan_trail_binding.len;
        let outer_start = self_.loop_outer.len;
        let _ = comptimeForPass(self_, m, id, carries, assumed);
        undo(self_, mark);
        undoLoanEnded(self_, loan_mark);
        self_.probing -= 1;
        applyComptimeOuter(self_, outer_start);
        for at in 0..count {
            let met = meet(self_, self_.loop_facts[incoming + at], self_.loop_facts[result + at]);
            self_.loop_facts[assumed + at] = met;
            if self_.collect_origins && met == shell {
                let carry = carries[at];
                if local(self_, carry.iteration) && self_.weakened_at[carry.iteration] == 0 {
                    if local(self_, carry.backedge) && self_.weakened_at[carry.backedge] != 0 {
                        self_.weakened_at[carry.iteration] = self_.weakened_at[carry.backedge];
                    } else if local(self_, carry.incoming) && self_.weakened_at[carry.incoming] != 0 {
                        self_.weakened_at[carry.iteration] = self_.weakened_at[carry.incoming];
                    }
                }
            }
        }
        var attempt: i64 = 0;
        loop {
            let checked = self_.trail.len;
            let checked_loan = self_.loan_trail_binding.len;
            let rejected = self_.rejections.len;
            let outer_start = self_.loop_outer.len;
            fact = comptimeForPass(self_, m, id, carries, assumed);
            var stable = true;
            for at in 0..count {
                let fact = self_.loop_facts[assumed + at];
                let reached = meet(self_, self_.loop_facts[incoming + at], self_.loop_facts[result + at]);
                let next = meet(self_, fact, reached);
                if !same(self_, next, fact) { stable = false; }
                var stored = next;
                if attempt >= 2 && stored != spent { stored = none; }
                self_.loop_facts[assumed + at] = stored;
                if self_.collect_origins && stored == shell {
                    let carry = carries[at];
                    if local(self_, carry.iteration) && self_.weakened_at[carry.iteration] == 0 {
                        if local(self_, carry.backedge) && self_.weakened_at[carry.backedge] != 0 {
                            self_.weakened_at[carry.iteration] = self_.weakened_at[carry.backedge];
                        } else if local(self_, carry.incoming) && self_.weakened_at[carry.incoming] != 0 {
                            self_.weakened_at[carry.iteration] = self_.weakened_at[carry.incoming];
                        }
                    }
                }
            }
            if stable {
                applyComptimeOuter(self_, outer_start);
                break;
            }
            undo(self_, checked);
            undoLoanEnded(self_, checked_loan);
            applyComptimeOuter(self_, outer_start);
            self_.rejections.resize(rejected);
            attempt += 1;
        }
    }
    for carry, at in carries {
        let met = meet(self_, self_.loop_facts[assumed + at], self_.loop_facts[outgoing + at]);
        define(self_, carry.outgoing, met);
        // Field loans on untouched sibling fields survive across the carry to `carry.outgoing`.
        if local(self_, carry.incoming) && local(self_, carry.outgoing) && carry.outgoing != carry.incoming {
            for li in 0..self_.loans.len {
                let reader = self_.loans[li];
                if !reader.live || reader.len == 0 || reader.source != carry.incoming ||
                    reader.kills != self_.kills[carry.incoming] { continue; }
                let rpath = loanPath(self_, reader);
                if partFact(self_, met, rpath) == none && loopCarryPreservesField(m, id, carry, at, rpath) {
                    self_.loans[li].source = carry.outgoing;
                    self_.loans[li].kills = self_.kills[carry.outgoing];
                }
            }
        }
        for from in [carry.incoming, carry.iteration, carry.backedge] { staysOwn(self_, carry.outgoing, from); }
        if self_.collect_origins && met == shell && local(self_, carry.outgoing) && self_.weakened_at[carry.outgoing] == 0 {
            if local(self_, carry.backedge) && self_.weakened_at[carry.backedge] != 0 {
                self_.weakened_at[carry.outgoing] = self_.weakened_at[carry.backedge];
            } else if local(self_, carry.iteration) && self_.weakened_at[carry.iteration] != 0 {
                self_.weakened_at[carry.outgoing] = self_.weakened_at[carry.iteration];
            } else if local(self_, carry.incoming) && self_.weakened_at[carry.incoming] != 0 {
                self_.weakened_at[carry.outgoing] = self_.weakened_at[carry.incoming];
            }
        }
        if self_.in_fork != 0 {
            let ct = maxU32(getForkTaint(self_, carry.incoming), getForkTaint(self_, carry.backedge));
            if ct != 0 { setForkTaint(self_, carry.outgoing, maxU32(getForkTaint(self_, carry.outgoing), ct)); }
        }
    }
    self_.loop_facts.resize(incoming);
    return Value { fact: fact, .. };
}

fn applyComptimeOuter(self_: Analyzer&, start: i64) {
    for at in start..self_.loop_outer.len {
        let entry = self_.loop_outer[at];
        let met = meet(self_, self_.facts[entry.binding], entry.exit);
        if !same(self_, met, self_.facts[entry.binding]) { set(self_, entry.binding, met); }
    }
    self_.loop_outer.resize(start);
}

fn comptimeBreak(self_: Analyzer&, m: const Module&, id: u32) -> u32 {
    let target = m.node(id).b;
    var at = self_.loops.len;
    while at != 0 {
        at -= 1;
        let frame = self_.loops[at];
        if frame.comptime_block == 0 || frame.comptime_block != target { continue; }
        self_.field_exit = min(self_.field_exit, at);
        for merge, position in m.branchMerges(id) {
            let binding = merge.then_binding;
            read(self_, binding, id);
            var fact: Fact = none;
            if local(self_, binding) {
                fact = self_.facts[binding];
                if partSpent(self_, fact) { rejectSubject(self_, m, id, core::Code.spent_value, binding); }
            }
            let slot = frame.start + position;
            let met = meet(self_, self_.carried[slot], fact);
            self_.carried[slot] = met;
        }
        recordLoopOuter(self_, frame);
        return frame.id;
    }
    return 0;
}

recursive fn comptimeForPass(self_: Analyzer&, m: const Module&, id: u32, carries: const LoopCarry[:], assumed: i64) -> Fact {
    let n = m.node(id);
    let count = carries.len;
    let start = self_.carried.len;
    for at in 0..count * 2 { self_.carried.push(top); }
    let builder = m.extra[n.c + 2] >= 2;
    var block_: u32 = 0;
    if builder { block_ = n.b; }
    let frame = LoopFrame { id: id, start: start, len: count, trail_mark: self_.trail.len, outer_start: self_.loop_outer.len, comptime_block: block_ };
    let outer_leaving = self_.leaving_root;
    let outer_leaving_loop = self_.leaving_loop;
    self_.leaving_root = 0;
    self_.leaving_loop = 0;
    self_.straight = self_.part_updates.len;
    self_.loops.push(frame);
    for carry, at in carries {
        define(self_, carry.iteration, self_.loop_facts[assumed + at]);
        for from in [carry.incoming, carry.backedge] { staysOwn(self_, carry.iteration, from); }
        if self_.in_fork != 0 {
            let ct = maxU32(getForkTaint(self_, carry.incoming), getForkTaint(self_, carry.backedge));
            if ct != 0 { setForkTaint(self_, carry.iteration, maxU32(getForkTaint(self_, carry.iteration), ct)); }
        }
    }
    var exits = false;
    var fact: Fact = none;
    if builder {
        self_.blocks.push(BlockFrame { id: n.b, around: self_.loops.len, held: self_.arguments_held.len, scoped: false, .. });
        exits = statements(self_, m, n.b);
        let body_frame = self_.blocks[self_.blocks.len - 1];
        self_.blocks.resize(self_.blocks.len - 1);
        endPartUpdates(self_);
        // Only a deeply owned yield proves all reflected fields are owned.
        if body_frame.fact == deep || (!body_frame.broken && !exits) { fact = deep; }
        if !exits { recordLoopOuter(self_, frame); }
    } else {
        exits = visit(self_, m, n.b).exits;
    }
    self_.straight = self_.part_updates.len;
    self_.loops.resize(self_.loops.len - 1);
    self_.leaving_root = outer_leaving;
    self_.leaving_loop = outer_leaving_loop;
    for carry, at in carries {
        var backedge: Fact = none;
        read(self_, carry.backedge, id);
        if exits { backedge = top; } else if local(self_, carry.backedge) { backedge = self_.facts[carry.backedge]; }
        let next = meet(self_, backedge, self_.carried[start + at]);
        self_.loop_facts[assumed + count + at] = carriedOn(self_, next);
        self_.loop_facts[assumed + count * 2 + at] = carriedOn(self_, self_.carried[start + count + at]);
    }
    self_.carried.resize(start);
    return fact;
}
recursive fn defineUpdatePattern(self_: Analyzer&, m: const Module&, pattern: u32, elem_fact: Fact, depth: i64) {
    if pattern == 0 || pattern >= m.patterns.len || depth > 64 { return; }
    let shape = m.pattern(pattern);
    if shape.tag == core::PatternTag.bind {
        if local(self_, shape.a) && shape.a < m.bindings.len {
            let ty = m.bindings[shape.a].ty;
            if holds(self_, m, ty) || openType(self_, m, ty) {
                define(self_, shape.a, elem_fact);
            }
        }
        return;
    }
    if shape.tag == core::PatternTag.product {
        for child in m.patternChildren(pattern) { defineUpdatePattern(self_, m, child, elem_fact, depth + 1); }
        return;
    }
    if shape.tag == core::PatternTag.constructor || shape.tag == core::PatternTag.record_payload {
        defineUpdatePattern(self_, m, shape.b, elem_fact, depth + 1);
    }
}
recursive fn collectUpdatePatternBindings(m: const Module&, pattern: u32, out: u32[32]&, len: i64&, depth: i64) {
    if pattern == 0 || pattern >= m.patterns.len || depth > 64 || len >= 32 { return; }
    let shape = m.pattern(pattern);
    if shape.tag == core::PatternTag.bind {
        out[len] = shape.a;
        len += 1;
        return;
    }
    if shape.tag == core::PatternTag.product {
        for child in m.patternChildren(pattern) { collectUpdatePatternBindings(m, child, out, len, depth + 1); }
        return;
    }
    if shape.tag == core::PatternTag.constructor || shape.tag == core::PatternTag.record_payload {
        collectUpdatePatternBindings(m, shape.b, out, len, depth + 1);
    }
}
fn writebackBinding(self_: const Analyzer&, m: const Module&, binding: u32) -> bool {
    var at = self_.loops.len;
    while at > 0 {
        at -= 1;
        let loop_id = self_.loops[at].id;
        if m.node(loop_id).tag != core::Tag.loop_ { continue; }
        let info = m.loopInfo(loop_id);
        if info.kind != core::LoopKind.update_ || info.end == 0 { continue; }
        for child in m.children(info.end) {
            if m.localBinding(child) == binding { return true; }
        }
    }
    return false;
}
// The current element stays in its slot even on a jump. If no new
// version was written, the original binding must still be readable.
fn writtenContainer(self_: Analyzer&, m: const Module&, site: u32, info: core::LoopInfo, container: Fact) -> Fact {
    if info.end == 0 || (!self_.dry && container != deep) { return container; }
    var bindings: u32[32] = [0; 32];
    var count: i64 = 0;
    collectUpdatePatternBindings(m, info.pattern, bindings, count, 0);
    let writes = m.children(info.end);
    var result = container;
    for index in 0..count {
        let binding = bindings[index];
        if !local(self_, binding) { continue; }
        let ty = m.binding(binding).ty;
        if !holds(self_, m, ty) && !openType(self_, m, ty) { continue; }
        var fact: Fact = top;
        if index < writes.len {
            let slot = m.localBinding(writes[index]);
            if local(self_, slot) { fact = self_.facts[slot]; }
        }
        if fact == top {
            read(self_, binding, info.end);
            fact = self_.facts[binding];
            if fact == spent { rejectSubject(self_, m, site, core::Code.spent_value, binding); }
        }
        if fact != deep { result = shell; }
    }
    return result;
}
// Whether `node` reads a member of its receiver that is declared without
// effects. The instance here may have taken on those of its surroundings.
fn pureMember(self_: Analyzer&, m: const Module&, node: u32) -> bool {
    let binding = calleeBinding(self_, m, node);
    if binding == 0 { return false; }
    let member = m.types.node(m.bindings[binding].scheme.root);
    if member.tag != types::Tag.function { return false; }
    return isPure(m, member);
}
// Whether a function of type `arrow` has no effects.
fn isPure(m: const Module&, arrow: types::Node) -> bool {
    return arrow.c == 0 || (m.types.rowLabels(arrow.c).len == 0 && m.types.row(arrow.c).tail == squid_check_effects::Tail.closed);
}
// A copied carry may outlive the cursor if the copy really detaches
// its storage. In particular copying a view still borrows its owner.
fn detachedCarry(self_: Analyzer&, m: const Module&, backedge: u32) -> bool {
    if backedge == 0 { return false; }
    let id = m.binding(backedge).initializer;
    if id == 0 { return false; }
    let node = m.node(id);
    if copyKeepsLoan(self_, m, node.ty) { return false; }
    if node.tag == core::Tag.project {
        let _, detached = memberCopy(self_, m, id);
        return detached;
    }
    if node.tag != core::Tag.storage { return false; }
    let op, error = ops::opFromCode(node.c);
    return error == err::Error.none && op == ops::Op.copy;
}
// A row can contain storage and still be used only inside the loop.
// Limit that proof to closed, effect-free calls and independent outputs.
// A stored view, a handler or a targeted return may keep the row.
fn cursorReads(self_: Analyzer&, m: const Module&, body: u32, copied: bool) -> bool {
    let mark = self_.children.len;
    self_.children.push(body);
    var safe = true;
    while safe && self_.children.len > mark {
        let id = self_.children[self_.children.len - 1];
        self_.children.resize(self_.children.len - 1);
        if id == 0 { continue; }
        let n = m.node(id);
        match n.tag {
            constant, reference, scalar, logical, project, product, record, construct, if_stmt, if_value,
            match_, suite, pattern_bind, array, update => {
                if n.tag == core::Tag.project && m.dispatchSignature(id) != 0 { safe = pureMember(self_, m, id); }
            },
            bind => { safe = n.c < 2; },
            return_ => { safe = !holds(self_, m, m.typeOf(n.a)) && !openType(self_, m, m.typeOf(n.a)); },
            // An early exit could bypass the copy on the backedge.
            break_ => { safe = !copied; },
            array_op => {
                let op = m.arrayOperation(id);
                safe = op == collections::Op.get || op == collections::Op.length;
            },
            storage => {
                let op, error = ops::opFromCode(n.c);
                safe = error == err::Error.none && (op == ops::Op.read || op == ops::Op.length || op == ops::Op.copy);
            },
            call => {
                let call = m.call(id);
                safe = arrowsHaveNoConcreteEffects(m, call.callee_type, call.arguments.len, true);
            },
            apply => { safe = arrowsHaveNoConcreteEffects(m, m.typeOf(n.a), 1, true); },
            _ => { safe = false; },
        }
        if safe { appendChildren(self_.children, m, id); }
    }
    self_.children.resize(mark);
    return safe;
}
// The first cursor of a `for` that the parser expanded, or 0. Only the
// generated statements name the cursors, so what they borrow leaves the
// loop only in an item, or in an effect that `iter` or `next` performs.
// Without those, the loan of the source ends with the loop and must not
// be treated as flowing out of it.
// `Builder.iteratorSuite` gives such an expansion a second body in `c`.
fn scopedCursor(self_: Analyzer&, m: const Module&, id: u32) -> u32 {
    let stmts = m.children(id);
    if stmts.len != 2 { return 0; }
    let first = m.node(stmts[0]);
    let loop_node = m.node(stmts[1]);
    if first.tag != core::Tag.bind || loop_node.tag != core::Tag.loop_ { return 0; }
    // step = cursor.next, then `let $Just (item, rest) = step else: break`
    let body = m.children(m.loopInfo(stmts[1]).body);
    if body.len < 4 || m.node(body[1]).tag != core::Tag.pattern_bind { return 0; }
    let step = m.types.node(m.typeOf(m.node(body[1]).b));
    if step.tag != types::Tag.nominal { return 0; }
    let arguments = m.types.nominalArguments(step);
    if arguments.len != 1 { return 0; }
    let pair = m.types.node(arguments[0]);
    if pair.tag != types::Tag.product || pair.b != 2 { return 0; }
    let item = m.types.list(types::List { start: pair.a, len: pair.b })[0];
    if openType(self_, m, item) { return 0; }
    if !pureMember(self_, m, first.b) || !pureMember(self_, m, m.node(body[0]).b) { return 0; }
    if holds(self_, m, item) {
        var copied = false;
        for carry in m.loopCarries(stmts[1]) {
            if carry.incoming == first.a { continue; }
            let ty = m.binding(carry.incoming).ty;
            if openType(self_, m, ty) { return 0; }
            if !holds(self_, m, ty) { continue; }
            if !detachedCarry(self_, m, carry.backedge) { return 0; }
            copied = true;
        }
        if !cursorReads(self_, m, m.node(id).c, copied) { return 0; }
    }
    return first.a;
}
// A comprehension gives its accumulator to the surrounding name.
// Keep the input of a direct loop or of its cursor expansion alive
// with that name if elements of the input may have escaped.
fn collectionSource(m: const Module&, block_id: u32) -> u32 {
    let stmts = m.children(block_id);
    if stmts.len != 3 { return 0; }
    let initial = m.node(stmts[0]);
    let result = m.node(stmts[2]);
    if initial.tag != core::Tag.bind || m.node(initial.b).tag != core::Tag.array || m.children(initial.b).len != 0 ||
        result.tag != core::Tag.return_ || result.b != block_id { return 0; }
    var loop_id = stmts[1];
    var cursor: u32 = 0;
    if m.node(loop_id).tag == core::Tag.suite {
        let suite = m.children(loop_id);
        if suite.len != 2 || m.node(suite[0]).tag != core::Tag.bind { return 0; }
        cursor = m.node(suite[0]).b;
        if m.node(cursor).tag != core::Tag.project || m.dispatchSignature(cursor) == 0 { return 0; }
        loop_id = suite[1];
    }
    if m.node(loop_id).tag != core::Tag.loop_ { return 0; }
    let carries = m.loopCarries(loop_id);
    for carry in carries {
        if carry.incoming != initial.a || m.localBinding(result.a) != carry.outgoing { continue; }
        if cursor != 0 && carries.len == 2 { return cursor; }
        let info = m.loopInfo(loop_id);
        if carries.len == 1 && info.kind == core::LoopKind.array { return info.first; }
    }
    return 0;
}

recursive fn loop_(self_: Analyzer&, m: const Module&, id: u32) -> Value {
    let info = m.loopInfo(id);
    let carries = m.loopCarries(id);
    var exits = false;
    var iterated: u32 = 0;
    var source_place = Place { .. };
    var source_fact = none;
    var named_loan: i64 = -1;
    let loan = if id < first_record - first_loan { first_loan + id } else { none };
    var aliasing = false;
    var update_container_fact: Fact = none;
    var indexed_update_has_root = false;
    var indexed_update_root = Place { .. };
    var indexed_update_part: Fact = none;
    let ends = self_.briefs.len;
    if info.kind == core::LoopKind.range {
        let first = visitEscaping(self_, m, info.first);
        exits = first.exits || exits;
        let end = visitEscaping(self_, m, info.end);
        exits = end.exits || exits;
    } else if info.kind == core::LoopKind.update_ {
        let target, found = place(self_, m, info.first);
        if found {
            read(self_, target.binding, info.first);
            let old = if local(self_, target.binding) { self_.facts[target.binding] } else { none };
            let leaf_fact = partFact(self_, old, target.fields[..target.len]);
            let fork_outer = self_.in_fork != 0 && local(self_, target.binding) && self_.function_roots.len != 0 && self_.home[target.binding] != self_.function_roots[self_.function_roots.len - 1];
            if leaf_fact == spent {
                rejectSubject(self_, m, id, core::Code.spent_value, target.binding);
            } else if !unique(leaf_fact) || fork_outer {
                rejectSubject(self_, m, id, core::Code.aliased_update, target.binding);
            } else if outsideScope(self_, target.binding, id) {
                reject(self_, m, id, core::Code.outer_update);
            }
            if unique(leaf_fact) { update_container_fact = leaf_fact; }
            if local(self_, target.binding) {
                if target.len == 0 {
                    set(self_, target.binding, spent);
                } else {
                    set(self_, target.binding, replace(self_, old, target.fields[..target.len], spent));
                }
            }
        } else {
            // Indexed nested place (e.g. `grid[r]` or `state.grid[r].tokens`).
            var cursor = info.first;
            var root_place = Place { .. };
            var has_root = false;
            loop {
                let tp, ok = place(self_, m, cursor);
                if ok { root_place = tp; has_root = true; break; }
                let cn = m.node(cursor);
                if cn.tag == core::Tag.project { cursor = cn.a; continue; }
                if cn.tag == core::Tag.array_op || cn.tag == core::Tag.storage {
                    let ch = m.children(cursor);
                    for ci in 1..ch.len {
                        let iv = visitEscaping(self_, m, ch[ci]);
                        exits = exits || iv.exits;
                    }
                    if ch.len != 0 { cursor = ch[0]; continue; }
                }
                break;
            }
            if has_root {
                read(self_, root_place.binding, info.first);
                let old = if local(self_, root_place.binding) { self_.facts[root_place.binding] } else { none };
                let root_part = partFact(self_, old, root_place.fields[..root_place.len]);
                let fork_outer = self_.in_fork != 0 && local(self_, root_place.binding) && self_.function_roots.len != 0 && self_.home[root_place.binding] != self_.function_roots[self_.function_roots.len - 1];
                // The dry run may not know the facts yet, and still has to log this.
                let outside_block = partOutsideBlock(self_, root_place.binding, id);
                if root_part == spent {
                    rejectSubject(self_, m, id, core::Code.spent_value, root_place.binding);
                } else if root_part != deep || fork_outer {
                    rejectSubject(self_, m, id, core::Code.aliased_update, root_place.binding);
                } else if outside_block {
                    reject(self_, m, id, core::Code.outer_update);
                }
                if root_part == deep { update_container_fact = deep; }
                if local(self_, root_place.binding) && root_part != spent {
                    indexed_update_has_root = true;
                    indexed_update_root = root_place;
                    indexed_update_part = root_part;
                    if root_place.len == 0 {
                        set(self_, root_place.binding, spent);
                    } else {
                        set(self_, root_place.binding, replace(self_, old, root_place.fields[..root_place.len], spent));
                    }
                }
            } else {
                let src = visitEscaping(self_, m, info.first);
                exits = exits || src.exits;
                rejectSubject(self_, m, id, core::Code.aliased_update, src.origin);
            }
        }
    } else if info.kind == core::LoopKind.array {
        // The pattern binds elements, so storage-holding ones alias. The
        // loop reads its source throughout, so a carry that starts as the
        // source is observed by every iteration.
        // What the loop walks is shared for the loop, and so is what a
        // call borrowed to make it. Both are given back after the loop,
        // unless an element that holds storage may have left it (below).
        aliasing = elementHolds(self_, m, m.typeOf(info.first));
        self_.brief_node = info.first;
        let source = visit(self_, m, info.first);
        self_.brief_node = 0;
        exits = source.exits;
        if local(self_, source.origin) && self_.facts[source.origin] != spent {
            let fact = self_.facts[source.origin];
            var weakened: Fact = none;
            var field_target = Place { .. };
            var has_field_target = false;
            var place_node = info.first;
            while place_node != 0 && m.node(place_node).tag == core::Tag.storage &&
                (m.node(place_node).c == ops::opCode(ops::Op.view) || m.node(place_node).c == ops::opCode(ops::Op.suffix_view)) &&
                m.children(place_node).len != 0 {
                place_node = m.children(place_node)[0];
            }
            let target, found = place(self_, m, place_node);
            if found && target.binding == source.origin && target.len != 0 && target.len <= 8 {
                let part = partFact(self_, fact, target.fields[..target.len]);
                var borrowed = none;
                if unique(part) && loan != none {
                    source_place = target;
                    source_fact = part;
                    borrowed = loan;
                }
                weakened = replace(self_, fact, target.fields[..target.len], borrowed);
                field_target = target;
                has_field_target = true;
            }
            // For a named field borrow, the loop reads the alias but
            // carries its owner. Track the field through the same joins as
            // a direct iteration. Never restore through a replaced path.
            if !aliasing && source_place.binding == 0 && loan != none && self_.loan_holds[source.origin] == 1 {
                for entry, at in self_.loans {
                    if !entry.live || entry.holder != source.origin || entry.len == 0 || !unique(entry.fact) ||
                        self_.kills[entry.source] != entry.kills || self_.facts[entry.source] == spent { continue; }
                    for carry in carries {
                        if carry.incoming != entry.source { continue; }
                        let old = self_.facts[entry.source];
                        let path = loanPath(self_, entry);
                        if partFact(self_, old, path) != none || coveringLoan(self_, entry.source, path[..path.len - 1]) >= 0 { break; }
                        source_place.binding = entry.source;
                        named_loan = at;
                        set(self_, entry.source, replace(self_, old, path, loan));
                        break;
                    }
                    break;
                }
            }
            set(self_, source.origin, weakened);
            if has_field_target && aliasing {
                let part = partFact(self_, fact, field_target.fields[..field_target.len]);
                self_.briefs.push(Captured { binding: source.origin, fact: part, stamp: self_.touch[source.origin], scalar_loop: false, kills: self_.kills[source.origin], field_len: field_target.len as! u8, fields: field_target.fields });
            } else {
                self_.briefs.push(Captured { binding: source.origin, fact: fact, stamp: self_.touch[source.origin], scalar_loop: !aliasing, kills: self_.kills[source.origin], .. });
            }
        } else if !aliasing {
            iterated = source.origin;
        } else {
            escape(self_, source);
        }
    }
    // The carries' facts are four runs of `count` on `loop_facts`:
    // incoming, assumed, result and outgoing.
    let count = carries.len;
    let incoming = self_.loop_facts.len;
    let assumed = incoming + count;
    let result = assumed + count;
    let outgoing = result + count;
    for carry, ci in carries {
        if info.kind == core::LoopKind.update_ && ci == 0 {
            self_.loop_facts.push(update_container_fact);
            continue;
        }
        let fact = incomingFact(self_, carry, id);
        self_.loop_facts.push(if carry.incoming != iterated { fact } else { none });
    }
    for at in 0..count { let fact = self_.loop_facts[incoming + at]; self_.loop_facts.push(fact); }
    for at in 0..count * 2 { self_.loop_facts.push(none); }
    if self_.probing != 0 {
        // Inside a probe: one optimistic pass approximates the carries.
        let outer_start = self_.loop_outer.len;
        loopPass(self_, m, id, carries, assumed, outer_start);
        for at in outer_start..self_.loop_outer.len {
            let entry = self_.loop_outer[at];
            let met = meet(self_, self_.facts[entry.binding], entry.exit);
            if !same(self_, met, self_.facts[entry.binding]) { set(self_, entry.binding, met); }
        }
        self_.loop_outer.resize(outer_start);
    } else {
        self_.probing += 1;
        let mark = self_.trail.len;
        let loan_mark = self_.loan_trail_binding.len;
        let probe_outer_start = self_.loop_outer.len;
        loopPass(self_, m, id, carries, assumed, probe_outer_start);
        undo(self_, mark);
        undoLoanEnded(self_, loan_mark);
        self_.probing -= 1;
        for at in probe_outer_start..self_.loop_outer.len {
            let entry = self_.loop_outer[at];
            if entry.backedge == top { continue; }
            let met = meet(self_, self_.facts[entry.binding], entry.backedge);
            if !same(self_, met, self_.facts[entry.binding]) { set(self_, entry.binding, met); }
        }
        self_.loop_outer.resize(probe_outer_start);
        for at in 0..count {
            let met = meet(self_, self_.loop_facts[incoming + at], self_.loop_facts[result + at]);
            self_.loop_facts[assumed + at] = met;
            if self_.collect_origins && met == shell {
                let carry = carries[at];
                if local(self_, carry.iteration) && self_.weakened_at[carry.iteration] == 0 {
                    if local(self_, carry.backedge) && self_.weakened_at[carry.backedge] != 0 {
                        self_.weakened_at[carry.iteration] = self_.weakened_at[carry.backedge];
                    } else if local(self_, carry.incoming) && self_.weakened_at[carry.incoming] != 0 {
                        self_.weakened_at[carry.iteration] = self_.weakened_at[carry.incoming];
                    }
                }
            }
        }
        var attempt: i64 = 0;
        loop {
            let checked = self_.trail.len;
            let checked_loan = self_.loan_trail_binding.len;
            let rejected = self_.rejections.len;
            let check_outer_start = self_.loop_outer.len;
            loopPass(self_, m, id, carries, assumed, check_outer_start);
            var stable = true;
            for at in 0..count {
                let fact = self_.loop_facts[assumed + at];
                let reached = meet(self_, self_.loop_facts[incoming + at], self_.loop_facts[result + at]);
                let next = meet(self_, fact, reached);
                if !same(self_, next, fact) { stable = false; }
                var stored = next;
                if attempt >= 2 && stored != spent { stored = none; }
                self_.loop_facts[assumed + at] = stored;
                if self_.collect_origins && stored == shell {
                    let carry = carries[at];
                    if local(self_, carry.iteration) && self_.weakened_at[carry.iteration] == 0 {
                        if local(self_, carry.backedge) && self_.weakened_at[carry.backedge] != 0 {
                            self_.weakened_at[carry.iteration] = self_.weakened_at[carry.backedge];
                        } else if local(self_, carry.incoming) && self_.weakened_at[carry.incoming] != 0 {
                            self_.weakened_at[carry.iteration] = self_.weakened_at[carry.incoming];
                        }
                    }
                }
            }
            var outer_changed = false;
            for at in check_outer_start..self_.loop_outer.len {
                let entry = self_.loop_outer[at];
                if entry.backedge == top { continue; }
                // Compare against pre-pass state recorded in the trail, if any.
                var before = self_.facts[entry.binding];
                for t in checked..self_.trail.len {
                    if self_.trail[t].binding == entry.binding {
                        before = self_.trail[t].old;
                        break;
                    }
                }
                let met = meet(self_, before, entry.backedge);
                if !same(self_, met, before) {
                    outer_changed = true;
                    stable = false;
                }
            }
            if stable {
                for at in check_outer_start..self_.loop_outer.len {
                    let entry = self_.loop_outer[at];
                    let met = meet(self_, self_.facts[entry.binding], entry.exit);
                    if !same(self_, met, self_.facts[entry.binding]) { set(self_, entry.binding, met); }
                }
                self_.loop_outer.resize(check_outer_start);
                break;
            }
            // A probe that underestimated the carries or outer weakenings: check again.
            undo(self_, checked);
            undoLoanEnded(self_, checked_loan);
            self_.rejections.resize(rejected);
            if outer_changed {
                for at in check_outer_start..self_.loop_outer.len {
                    let entry = self_.loop_outer[at];
                    if entry.backedge == top { continue; }
                    let met = meet(self_, self_.facts[entry.binding], entry.backedge);
                    if !same(self_, met, self_.facts[entry.binding]) { set(self_, entry.binding, met); }
                }
            }
            self_.loop_outer.resize(check_outer_start);
            attempt += 1;
        }
    }
    // An element can leave the loop only in a carry, and a carry that is
    // its own all the way down holds none. Check before restoring `source_place`
    // (temporarily restoring `loan` on the iterated field itself so sibling-only
    // mutation does not look like an escaped element).
    var kept = false;
    if aliasing {
        for carry, at in carries {
            if carry.outgoing < m.bindings.len {
                var chk = meet(self_, self_.loop_facts[assumed + at], self_.loop_facts[outgoing + at]);
                if source_place.binding != 0 && carry.incoming == source_place.binding {
                    let path = if named_loan >= 0 { loanPath(self_, self_.loans[named_loan]) } else { source_place.fields[..source_place.len] };
                    if partFact(self_, chk, path) == loan { chk = replace(self_, chk, path, source_fact); }
                }
                let ty = m.bindings[carry.outgoing].ty;
                if holds(self_, m, ty) && !ownedAs(self_, m, chk, ty, 0) { kept = true; break; }
            }
        }
    }
    for carry, at in carries {
        var met = meet(self_, self_.loop_facts[assumed + at], self_.loop_facts[outgoing + at]);
        // Keep the field shared throughout the loop. Restore only that
        // field on the outgoing version (when no element escaped), leaving all sibling facts intact.
        if source_place.binding != 0 && carry.incoming == source_place.binding {
            let path = if named_loan >= 0 { loanPath(self_, self_.loans[named_loan]) } else { source_place.fields[..source_place.len] };
            if partFact(self_, met, path) == loan {
                met = replace(self_, met, path, if kept { none } else { source_fact });
                if !kept && named_loan >= 0 && self_.loans[named_loan].live &&
                    self_.loans[named_loan].kills == self_.kills[carry.incoming] {
                    // Other readers of the iterated field share its
                    // lifetime across this carry, even after iteration ends.
                    for &reader in self_.loans {
                        if !reader.live || reader.source != carry.incoming || reader.len != path.len || !pathPrefix(path, loanPath(self_, reader)) ||
                            reader.kills != self_.kills[carry.incoming] { continue; }
                        reader.source = carry.outgoing;
                        reader.kills = self_.kills[carry.outgoing];
                    }
                }
            }
            source_place.binding = 0;
        }
        define(self_, carry.outgoing, met);
        // Field loans on untouched sibling fields survive across the carry to `carry.outgoing`.
        if local(self_, carry.incoming) && local(self_, carry.outgoing) && carry.outgoing != carry.incoming {
            for li in 0..self_.loans.len {
                let reader = self_.loans[li];
                if !reader.live || reader.len == 0 || reader.source != carry.incoming ||
                    reader.kills != self_.kills[carry.incoming] { continue; }
                let rpath = loanPath(self_, reader);
                if partFact(self_, met, rpath) == none && loopCarryPreservesField(m, id, carry, at, rpath) {
                    self_.loans[li].source = carry.outgoing;
                    self_.loans[li].kills = self_.kills[carry.outgoing];
                }
            }
        }
        for from in [carry.incoming, carry.iteration, carry.backedge] { staysOwn(self_, carry.outgoing, from); }
        if self_.collect_origins && met == shell && local(self_, carry.outgoing) && self_.weakened_at[carry.outgoing] == 0 {
            if local(self_, carry.backedge) && self_.weakened_at[carry.backedge] != 0 {
                self_.weakened_at[carry.outgoing] = self_.weakened_at[carry.backedge];
            } else if local(self_, carry.iteration) && self_.weakened_at[carry.iteration] != 0 {
                self_.weakened_at[carry.outgoing] = self_.weakened_at[carry.iteration];
            } else if local(self_, carry.incoming) && self_.weakened_at[carry.incoming] != 0 {
                self_.weakened_at[carry.outgoing] = self_.weakened_at[carry.incoming];
            }
        }
        if self_.in_fork != 0 {
            var ct = maxU32(getForkTaint(self_, carry.incoming), getForkTaint(self_, carry.backedge));
            if info.kind == core::LoopKind.update_ && at == 0 {
                ct = maxU32(ct, nodeTaint(self_, m, info.first, 0));
            }
            if ct != 0 { setForkTaint(self_, carry.outgoing, maxU32(getForkTaint(self_, carry.outgoing), ct)); }
        }
    }
    self_.loop_facts.resize(incoming);
    // A temporary borrow inside the loop can advance the root's touch
    // stamp even after giving the field back. For an invariant root the
    // exact surviving field loan is stronger evidence than the stamp.
    if source_place.binding != 0 {
        let current = self_.facts[source_place.binding];
        if partFact(self_, current, source_place.fields[..source_place.len]) == loan {
            set(self_, source_place.binding, replace(self_, current, source_place.fields[..source_place.len], if kept { none } else { source_fact }));
        }
    }
    if !kept {
        endBriefs(self_, ends);
    } else if self_.blocks.len == 0 || info.kind != core::LoopKind.array || self_.blocks[self_.blocks.len - 1].source != info.first {
        for at in ends..self_.briefs.len {
            let entry = self_.briefs[at];
            if entry.field_len != 0 {
                let cur = self_.facts[entry.binding];
                let path = entry.fields[..(entry.field_len as i64)];
                if cur != spent { set(self_, entry.binding, replace(self_, cur, path, none)); }
            } else {
                kill(self_, entry.binding);
            }
        }
        self_.briefs.resize(ends);
    }
    if indexed_update_has_root {
        var restore_b = indexed_update_root.binding;
        for carry, at in carries {
            if at >= 1 && carry.incoming == indexed_update_root.binding {
                restore_b = carry.outgoing;
                break;
            }
        }
        if local(self_, restore_b) {
            if indexed_update_root.len == 0 {
                set(self_, restore_b, indexed_update_part);
            } else {
                let cur = self_.facts[restore_b];
                if cur != spent {
                    set(self_, restore_b, replace(self_, cur, indexed_update_root.fields[..indexed_update_root.len], indexed_update_part));
                }
            }
        }
    }
    return Value { exits: exits || (info.kind == core::LoopKind.forever && !info.can_exit), .. };
}
// Records every outer (non-loop-born) local whose fact changed since
// `frame.trail_mark` onto `self_.loop_outer[frame.outer_start..]`.
fn recordLoopOuter(self_: Analyzer&, frame: LoopFrame, is_break: bool = false) {
    for t in frame.trail_mark..self_.trail.len {
        let b = self_.trail[t].binding;
        if !local(self_, b) || self_.born[b] == frame.id { continue; }
        let cur_fact = self_.facts[b];
        var found = false;
        for k in frame.outer_start..self_.loop_outer.len {
            if self_.loop_outer[k].binding == b {
                let met_exit = meet(self_, self_.loop_outer[k].exit, cur_fact);
                self_.loop_outer[k].exit = met_exit;
                if !is_break {
                    let met_back = meet(self_, self_.loop_outer[k].backedge, cur_fact);
                    self_.loop_outer[k].backedge = met_back;
                }
                found = true;
                break;
            }
        }
        if !found {
            self_.loop_outer.push(LoopOuter { binding: b, backedge: if is_break { top } else { cur_fact }, exit: cur_fact });
        }
    }
}
// One pass over a loop body with its carries at `loop_facts[assumed..]`. The
// run after it receives the facts reaching the next iteration, and the run
// after that those carried out by breaks.
recursive fn loopPass(self_: Analyzer&, m: const Module&, id: u32, carries: const LoopCarry[:], assumed: i64, outer_start: i64) {
    let info = m.loopInfo(id);
    let count = carries.len;
    let start = self_.carried.len;
    for at in 0..count * 2 { self_.carried.push(top); }
    let trail_mark = self_.trail.len;
    let frame = LoopFrame { id: id, start: start, len: count, trail_mark: trail_mark, outer_start: outer_start };
    let outer_leaving = self_.leaving_root;
    let outer_leaving_loop = self_.leaving_loop;
    self_.leaving_root = 0;
    self_.leaving_loop = 0;
    self_.straight = self_.part_updates.len;
    self_.loops.push(frame);
    // Defined inside the frame: each iteration has its own version.
    for carry, at in carries {
        define(self_, carry.iteration, self_.loop_facts[assumed + at]);
        for from in [carry.incoming, carry.backedge] { staysOwn(self_, carry.iteration, from); }
        if self_.in_fork != 0 {
            let ct = maxU32(getForkTaint(self_, carry.incoming), getForkTaint(self_, carry.backedge));
            if ct != 0 { setForkTaint(self_, carry.iteration, maxU32(getForkTaint(self_, carry.iteration), ct)); }
        }
    }
    if info.kind == core::LoopKind.update_ {
        let elem_fact: Fact = if count > 0 && self_.loop_facts[assumed] == deep { deep } else { none };
        if info.pattern != 0 { defineUpdatePattern(self_, m, info.pattern, elem_fact, 0); }
        if info.end != 0 {
            for wb_ref in m.children(info.end) {
                let wb_b = m.reference(wb_ref).binding;
                if local(self_, wb_b) { define(self_, wb_b, top); }
            }
        }
    } else if info.pattern != 0 {
        defineCollectionRestPatterns(self_, m, info.pattern, 0);
    }
    let body = visit(self_, m, info.body);
    if !body.exits { recordLoopOuter(self_, frame); }
    self_.straight = self_.part_updates.len;
    self_.loops.resize(self_.loops.len - 1);
    self_.leaving_root = outer_leaving;
    self_.leaving_loop = outer_leaving_loop;
    for carry, at in carries {
        var backedge: Fact = none;
        if info.kind == core::LoopKind.update_ && at == 0 {
            if body.exits {
                backedge = top;
            } else {
                backedge = writtenContainer(self_, m, id, info, self_.loop_facts[assumed]);
            }
        } else {
            read(self_, carry.backedge, id);
            if body.exits { backedge = top; } else if local(self_, carry.backedge) { backedge = self_.facts[carry.backedge]; }
        }
        let next = meet(self_, backedge, self_.carried[start + at]);
        self_.loop_facts[assumed + count + at] = carriedOn(self_, next);
        self_.loop_facts[assumed + count * 2 + at] = carriedOn(self_, self_.carried[start + count + at]);
    }
    self_.carried.resize(start);
}
recursive fn breakNode(self_: Analyzer&, m: const Module&, id: u32) -> Value {
    let n = m.node(id);
    var found = false;
    var frame = LoopFrame { id: 0, start: 0, len: 0 };
    var at = self_.loops.len;
    while at != 0 {
        at -= 1;
        if self_.loops[at].id == n.a { frame = self_.loops[at]; found = true; break; }
    }
    self_.straight = self_.part_updates.len;
    let target_linfo = m.loopInfo(n.a);
    let is_upd_target = target_linfo.kind == core::LoopKind.update_;
    for child, position in m.breakValues(id) {
        // A carried version moves to the loop's next iteration or exit; that
        // is not an alias.
        if is_upd_target && position == 0 {
            if !found || position >= frame.len { continue; }
            let bound = self_.facts[m.reference(child).binding];
            let cfact = writtenContainer(self_, m, id, target_linfo, bound);
            var slot = frame.start + position;
            if n.op != core::Op.continue_ { slot += frame.len; }
            let met = meet(self_, self_.carried[slot], cfact);
            self_.carried[slot] = met;
            continue;
        }
        let value = visit(self_, m, child);
        var fact = value.fact;
        if m.node(child).tag == core::Tag.reference && value.origin != 0 {
            fact = self_.facts[value.origin];
        } else {
            escape(self_, value);
            if value.origin != 0 { fact = none; }
        }
        if !found || position >= frame.len { continue; }
        if ownRoot(self_, m, child) && position < m.loopCarries(n.a).len {
            let carry = m.loopCarries(n.a)[position];
            let next = if n.op == core::Op.continue_ { carry.iteration } else { carry.outgoing };
            if local(self_, next) { self_.own_value[next] = true; }
        }
        if self_.in_fork != 0 && n.op != core::Op.continue_ {
            let taint = nodeTaint(self_, m, child, 0);
            if taint != 0 {
                let loop_carries = m.loopCarries(n.a);
                if position < loop_carries.len { setForkTaint(self_, loop_carries[position].outgoing, maxU32(getForkTaint(self_, loop_carries[position].outgoing), taint)); }
            }
        }
        if self_.collect_origins && fact == shell && value.origin != 0 && local(self_, value.origin) && self_.weakened_at[value.origin] != 0 {
            let loop_carries = m.loopCarries(n.a);
            if position < loop_carries.len {
                let target_b = if n.op == core::Op.continue_ { loop_carries[position].iteration } else { loop_carries[position].outgoing };
                if local(self_, target_b) && self_.weakened_at[target_b] == 0 {
                    self_.weakened_at[target_b] = self_.weakened_at[value.origin];
                }
            }
        }
        var slot = frame.start + position;
        if n.op != core::Op.continue_ { slot += frame.len; }
        let met = meet(self_, self_.carried[slot], fact);
        self_.carried[slot] = met;
    }
    // A jump already delivered the owners to the next iteration or the exit.
    // In particular a break cannot also write the same row back on fallthrough.
    if found {
        self_.jump = min(self_.jump, at);
        recordLoopOuter(self_, frame, n.op != core::Op.continue_);
        return Value { exits: true, .. };
    }
    return Value { .. };
}

// True iff `cur_b` derives from `base_b` solely through field updates strictly
// disjoint from `path` (and joins/references thereof), so `cur_b.<path>` is
// guaranteed to be the exact untouched field `base_b.<path>`.
recursive fn rebindPreservesField(m: const Module&, base_b: u32, cur_b: u32, path: const u32[:], depth: i64 = 0) -> bool {
    if cur_b == 0 || path.len == 0 || depth > 16 { return false; }
    if cur_b == base_b { return true; }
    let init = m.binding(cur_b).initializer;
    if init != 0 {
        let vn = m.node(init);
        if vn.tag == core::Tag.reference {
            return rebindPreservesField(m, base_b, m.localBinding(init), path, depth + 1);
        }
        if vn.tag == core::Tag.update {
            let selectors = m.updateSelectors(init);
            let upath = m.updatePath(init);
            var sel_fields: u32[8] = [0; 8];
            var slen: i64 = 0;
            if selectors.len != 0 {
                for step in selectors {
                    if step.kind != core::UpdateKind.field || slen >= 8 { break; }
                    sel_fields[slen] = m.projection(step.projection).field;
                    slen += 1;
                }
            } else {
                for proj in upath {
                    if slen >= 8 { break; }
                    sel_fields[slen] = m.projection(proj).field;
                    slen += 1;
                }
            }
            if slen == 0 { return false; }
            if pathPrefix(sel_fields[..slen], path) || pathPrefix(path, sel_fields[..slen]) { return false; }
            return rebindPreservesField(m, base_b, m.localBinding(m.updateInfo(init).root), path, depth + 1);
        }
        return false;
    }
    for merge in m.merges {
        if merge.result == cur_b {
            return rebindPreservesField(m, base_b, merge.then_binding, path, depth + 1) &&
                rebindPreservesField(m, base_b, merge.else_binding, path, depth + 1);
        }
    }
    return false;
}

fn loopCarryPreservesField(m: const Module&, loop_id: u32, carry: LoopCarry, ordinal: i64, path: const u32[:]) -> bool {
    if !rebindPreservesField(m, carry.iteration, carry.backedge, path) { return false; }
    for bnode, bid in m.nodes {
        if bnode.tag != core::Tag.break_ || bnode.a != loop_id { continue; }
        let vals = m.breakValues(bid as u32);
        if ordinal >= vals.len { return false; }
        if !rebindPreservesField(m, carry.iteration, m.localBinding(vals[ordinal]), path) { return false; }
    }
    return true;
}

// ---- Joins -------------------------------------------------------------

fn joinInit(self_: Analyzer&, m: const Module&, id: u32) -> Join {
    self_.straight = self_.part_updates.len;
    let join = Join {
        log: self_.reads.len, begin: self_.reads.len, base: self_.trail.len, node: id,
        changed_start: self_.changed.len, merged_start: self_.merged.len,
        jump: self_.jump, block_exit: self_.block_exit, ends_scope: self_.ends_scope, field_exit: self_.field_exit,
    };
    self_.jump = no_jump;
    self_.block_exit = no_jump;
    self_.ends_scope = false;
    self_.field_exit = no_jump;
    self_.returned = false;
    self_.join_loan_base.push(self_.loan_trail_binding.len);
    self_.join_loan_changed_start.push(self_.loan_ended_changed.len);
    self_.join_loans_mark.push(self_.join_saved_loans.len);
    self_.join_loans_count.push(self_.loans.len);
    for loan in self_.loans {
        self_.join_saved_loans.push(loan);
        self_.join_loan_survived.push(false);
        self_.join_loan_fact_dropped.push(false);
    }
    for at in 0..m.branchMerges(id).len { self_.merged.push(top); }
    return join;
}
fn arm(self_: Analyzer&, m: const Module&, join: Join&, index: i64, result: Value) {
    self_.straight = self_.part_updates.len;
    let loan_base = self_.join_loan_base[self_.join_loan_base.len - 1];
    if self_.dry {
        // An arm that only leaves the function reads nothing afterwards.
        if result.exits { lastInArm(self_, join.log); }
        else { lastInBlock(self_, join.log); }
        join.jump = min(join.jump, self_.jump);
        join.block_exit = min(join.block_exit, self_.block_exit);
        join.ends_scope = join.ends_scope || self_.ends_scope;
        join.field_exit = min(join.field_exit, self_.field_exit);
        self_.jump = no_jump;
        self_.block_exit = no_jump;
        self_.ends_scope = false;
        self_.field_exit = no_jump;
        self_.returned = false;
        if index < 2 {
            for merge in m.branchMerges(join.node) {
                var binding = merge.else_binding;
                if index == 0 { binding = merge.then_binding; }
                read(self_, binding, merge.node);
            }
        }
        join.log = self_.reads.len;
    }
    if !result.exits {
        escape(self_, result);
        join.exits = false;
        join.falls += 1;
        var fact = result.fact;
        if result.origin != 0 { fact = none; }
        join.value = meet(self_, join.value, fact);
        if self_.collect_origins && result.weakened_site != 0 && join.weakened_site == 0 {
            join.weakened_site = result.weakened_site;
        }
        if index < 2 {
            for merge, at in m.branchMerges(join.node) {
                var binding = merge.else_binding;
                if index == 0 { binding = merge.then_binding; }
                var current: Fact = none;
                if local(self_, binding) { current = self_.facts[binding]; }
                let met = meet(self_, self_.merged[join.merged_start + at], current);
                self_.merged[join.merged_start + at] = met;
            }
        }
        var at = join.base;
        while at < self_.trail.len {
            let ch = self_.trail[at];
            let binding = ch.binding;
            at += 1;
            let slot = self_.changed_slot[binding];
            if slot < join.changed_start {
                self_.changed.push(Changed { binding: binding, fact: self_.facts[binding], arms: 1, last: index, previous: slot, defined: ch.defined });
                self_.changed_slot[binding] = self_.changed.len - 1;
            } else {
                if ch.defined { self_.changed[slot].defined = true; }
                if self_.changed[slot].last != index {
                    let met = meet(self_, self_.changed[slot].fact, self_.facts[binding]);
                    self_.changed[slot].fact = met;
                    self_.changed[slot].arms += 1;
                    self_.changed[slot].last = index;
                }
            }
        }
        var lat = loan_base;
        while lat < self_.loan_trail_binding.len {
            let lb = self_.loan_trail_binding[lat];
            lat += 1;
            if lb & kept_entry != 0 {
                if self_.kept[lb & ~kept_entry] { self_.loan_ended_changed.push(lb); }
            } else if self_.loan_ended[lb] { self_.loan_ended_changed.push(lb); }
        }
    }
    let jmark = self_.join_loans_mark[self_.join_loans_mark.len - 1];
    let jcount = self_.join_loans_count[self_.join_loans_count.len - 1];
    for li in 0..jcount {
        let saved = self_.join_saved_loans[jmark + li];
        let cur = self_.loans[li];
        if !result.exits && saved.live && cur.live {
            self_.join_loan_survived[jmark + li] = true;
            if cur.fact == none && saved.fact != none {
                self_.join_loan_fact_dropped[jmark + li] = true;
            }
        }
        if cur.live != saved.live {
            if saved.live { self_.loan_holds[saved.holder] += 1; }
            else if self_.loan_holds[saved.holder] != 0 { self_.loan_holds[saved.holder] -= 1; }
        }
        self_.loans[li] = saved;
    }
    undo(self_, join.base);
    undoLoanEnded(self_, loan_base);
}
fn finish(self_: Analyzer&, m: const Module&, join: Join&) -> Value {
    self_.jump = join.jump;
    self_.block_exit = join.block_exit;
    self_.ends_scope = join.ends_scope;
    self_.field_exit = join.field_exit;
    self_.returned = false;
    let loan_changed_start = self_.join_loan_changed_start[self_.join_loan_changed_start.len - 1];
    self_.join_loan_base.resize(self_.join_loan_base.len - 1);
    self_.join_loan_changed_start.resize(self_.join_loan_changed_start.len - 1);
    let jmark = self_.join_loans_mark[self_.join_loans_mark.len - 1];
    let jcount = self_.join_loans_count[self_.join_loans_count.len - 1];
    self_.join_loans_mark.resize(self_.join_loans_mark.len - 1);
    self_.join_loans_count.resize(self_.join_loans_count.len - 1);
    if !join.exits {
        for li in 0..jcount {
            if self_.loans[li].live {
                if !self_.join_loan_survived[jmark + li] {
                    self_.loans[li].live = false;
                    if self_.loan_holds[self_.loans[li].holder] != 0 { self_.loan_holds[self_.loans[li].holder] -= 1; }
                } else if self_.join_loan_fact_dropped[jmark + li] {
                    self_.loans[li].fact = none;
                }
            }
        }
    }
    self_.join_saved_loans.resize(jmark);
    self_.join_loan_survived.resize(jmark);
    self_.join_loan_fact_dropped.resize(jmark);
    var at = join.changed_start;
    while at < self_.changed.len {
        let entry = self_.changed[at];
        at += 1;
        var fact = entry.fact;
        // An arm that left an outer binding alone carries the base fact.
        // A binding newly defined inside an arm had no pre-join value; if it
        // survives past the join, all other arms exited or broke.
        if !entry.defined && entry.arms < join.falls { fact = meet(self_, fact, self_.facts[entry.binding]); }
        set(self_, entry.binding, fact, entry.defined);
    }
    if !join.exits {
        var lat = loan_changed_start;
        while lat < self_.loan_ended_changed.len {
            let lb = self_.loan_ended_changed[lat];
            lat += 1;
            if lb & kept_entry != 0 { setKept(self_, lb & ~kept_entry, true); } else { setLoanEnded(self_, lb, true); }
        }
    }
    self_.loan_ended_changed.resize(loan_changed_start);
    for merge, index in m.branchMerges(join.node) {
        var fact = self_.merged[join.merged_start + index];
        if fact == top { fact = none; }
        defineOuter(self_, merge.result, fact);
        // Advance field loans on untouched sibling fields to the merged binding.
        if !join.exits && local(self_, merge.result) {
            for li in 0..self_.loans.len {
                let reader = self_.loans[li];
                if !reader.live || reader.len == 0 || !local(self_, reader.source) ||
                    reader.source == merge.result || reader.kills != self_.kills[reader.source] { continue; }
                let rpath = loanPath(self_, reader);
                if partFact(self_, self_.facts[merge.result], rpath) == none &&
                    (merge.then_binding != reader.source || merge.else_binding != reader.source) &&
                    rebindPreservesField(m, reader.source, merge.then_binding, rpath) &&
                    rebindPreservesField(m, reader.source, merge.else_binding, rpath) {
                    self_.loans[li].source = merge.result;
                    self_.loans[li].kills = self_.kills[merge.result];
                }
            }
        }
        for from in [merge.then_binding, merge.else_binding] { if local(self_, merge.result) && local(self_, from) && self_.outside[from] { self_.outside[merge.result] = true; } }
        staysOwn(self_, merge.result, merge.then_binding);
        staysOwn(self_, merge.result, merge.else_binding);
        if self_.collect_origins && fact == shell && local(self_, merge.result) && self_.weakened_at[merge.result] == 0 {
            if local(self_, merge.then_binding) && self_.weakened_at[merge.then_binding] != 0 {
                self_.weakened_at[merge.result] = self_.weakened_at[merge.then_binding];
            } else if local(self_, merge.else_binding) && self_.weakened_at[merge.else_binding] != 0 {
                self_.weakened_at[merge.result] = self_.weakened_at[merge.else_binding];
            }
        }
        if self_.in_fork != 0 {
            let mt = maxU32(getForkTaint(self_, merge.then_binding), getForkTaint(self_, merge.else_binding));
            if mt != 0 { setForkTaint(self_, merge.result, mt); }
        }
    }
    var release = self_.changed.len;
    while release > join.changed_start {
        release -= 1;
        self_.changed_slot[self_.changed[release].binding] = self_.changed[release].previous;
    }
    self_.changed.resize(join.changed_start);
    self_.merged.resize(join.merged_start);
    var value = join.value;
    if value == top { value = none; }
    return Value { fact: value, exits: join.exits, weakened_site: if value == shell { join.weakened_site } else { 0 }, .. };
}

// ---- Speculative fork & 2B frozen closures -----------------------------

fn maxU32(a: u32, b: u32) -> u32 { if a >= b { return a; } return b; }
fn setForkTaint(self_: Analyzer&, binding: u32, taint: u32) {
    if local(self_, binding) { self_.fork_taint[binding] = taint; }
}
fn getForkTaint(self_: const Analyzer&, binding: u32) -> u32 {
    if !local(self_, binding) { return 0; }
    return self_.fork_taint[binding];
}
fn markBlockTaint(self_: Analyzer&, block_id: u32, taint: u32) {
    if taint == 0 { return; }
    let prev .= self_.block_taint.get(block_id);
    var merged = taint;
    if prev { let old: u32 = prev; merged = maxU32(old, taint); }
    self_.block_taint.insert(block_id, merged);
}
fn setNonFreezable(self_: Analyzer&, binding: u32, value: bool) {
    if local(self_, binding) { self_.non_freezable[binding] = value; }
}
fn isNonFreezable(self_: const Analyzer&, binding: u32) -> bool {
    return local(self_, binding) && self_.non_freezable[binding];
}
recursive fn taintPattern(self_: Analyzer&, m: const Module&, pattern: u32, taint: u32, depth: i64) {
    if pattern == 0 || pattern >= m.patterns.len || depth > 64 { return; }
    let shape = m.pattern(pattern);
    if shape.tag == core::PatternTag.bind { setForkTaint(self_, shape.a, maxU32(getForkTaint(self_, shape.a), taint)); return; }
    if shape.tag == core::PatternTag.product { for child in m.patternChildren(pattern) { taintPattern(self_, m, child, taint, depth + 1); } return; }
    if shape.tag == core::PatternTag.constructor || shape.tag == core::PatternTag.record_payload { taintPattern(self_, m, shape.b, taint, depth + 1); return; }
    if shape.tag == core::PatternTag.collection {
        let children = m.patternChildren(pattern);
        for child, idx in children {
            if shape.c != 0 && (idx as u32) + 1 == shape.c {
                let rp = m.pattern(child);
                if storage::isOwnedSeq(m.types, rp.ty) && !elementHolds(self_, m, rp.ty) { continue; }
            }
            taintPattern(self_, m, child, taint, depth + 1);
        }
    }
}
// Maximum fork depth whose shadowed storage `id` may alias (0 = untainted).
recursive fn nodeTaint(self_: Analyzer&, m: const Module&, id: u32, depth: i64) -> u32 {
    if id == 0 || id >= m.nodes.len || depth > 32 { return 0; }
    let n = m.node(id);
    if !holds(self_, m, n.ty) && !storage::isShared(m.types, n.ty) { return 0; }
    if n.tag == core::Tag.reference {
        let target = m.reference(id);
        if target.unit != 0 && target.unit != m.unit { return 0; }
        return getForkTaint(self_, target.binding);
    }
    if n.tag == core::Tag.project {
        let _, is_copy = memberCopy(self_, m, id);
        if is_copy && !copyKeepsLoan(self_, m, n.ty) { return 0; }
        return nodeTaint(self_, m, n.a, depth + 1);
    }
    if n.tag == core::Tag.storage {
        let children = m.children(id);
        if children.len == 0 { return 0; }
        let op, unknown = ops::opFromCode(n.c);
        if unknown == err::Error.none && (op == ops::Op.with_capacity || op == ops::Op.ramp) { return 0; }
        if unknown == err::Error.none && op == ops::Op.repeat {
            if !elementHolds(self_, m, n.ty) { return 0; }
            if children.len >= 2 { return nodeTaint(self_, m, children[1], depth + 1); }
            return 0;
        }
        if unknown == err::Error.none && (op == ops::Op.reverse || op == ops::Op.slice || op == ops::Op.from_frozen) {
            if !elementHolds(self_, m, n.ty) { return 0; }
            return nodeTaint(self_, m, children[0], depth + 1);
        }
        if unknown == err::Error.none && op == ops::Op.split {
            if !elementHolds(self_, m, m.typeOf(children[0])) { return 0; }
            return nodeTaint(self_, m, children[0], depth + 1);
        }
        if unknown == err::Error.none && op == ops::Op.concat {
            if !elementHolds(self_, m, n.ty) { return 0; }
            if children.len >= 2 { return maxU32(nodeTaint(self_, m, children[0], depth + 1), nodeTaint(self_, m, children[1], depth + 1)); }
            return nodeTaint(self_, m, children[0], depth + 1);
        }
        if unknown == err::Error.none && op == ops::Op.copy {
            if !element(self_, m, n.ty).present || !copyKeepsLoan(self_, m, n.ty) { return 0; }
        }
        if unknown == err::Error.none && (op == ops::Op.push || op == ops::Op.push_sized || op == ops::Op.push_front || (op == ops::Op.extend && elementHolds(self_, m, n.ty))) && children.len >= 2 {
            return maxU32(nodeTaint(self_, m, children[0], depth + 1), nodeTaint(self_, m, children[1], depth + 1));
        }
        if unknown == err::Error.none && op == ops::Op.insert && children.len >= 3 {
            return maxU32(nodeTaint(self_, m, children[0], depth + 1), nodeTaint(self_, m, children[2], depth + 1));
        }
        return nodeTaint(self_, m, children[0], depth + 1);
    }
    if n.tag == core::Tag.array_op {
        let op = m.arrayOperation(id);
        let children = m.children(id);
        if op == collections::Op.slice || op == collections::Op.concat || op == collections::Op.set || op == collections::Op.prepend || op == collections::Op.append || op == collections::Op.flatten {
            if !elementHolds(self_, m, n.ty) { return 0; }
        }
        var best: u32 = 0;
        for child in children { best = maxU32(best, nodeTaint(self_, m, child, depth + 1)); }
        return best;
    }
    if n.tag == core::Tag.call {
        var best: u32 = 0;
        for child in m.call(id).arguments { best = maxU32(best, nodeTaint(self_, m, child, depth + 1)); }
        return best;
    }
    if n.tag == core::Tag.apply {
        return maxU32(nodeTaint(self_, m, n.a, depth + 1), nodeTaint(self_, m, n.b, depth + 1));
    }
    if n.tag == core::Tag.construct { return nodeTaint(self_, m, n.b, depth + 1); }
    if n.tag == core::Tag.product || n.tag == core::Tag.record || n.tag == core::Tag.array {
        var best: u32 = 0;
        for child in m.children(id) { best = maxU32(best, nodeTaint(self_, m, child, depth + 1)); }
        return best;
    }
    if n.tag == core::Tag.if_value {
        return maxU32(nodeTaint(self_, m, n.b, depth + 1), nodeTaint(self_, m, n.c, depth + 1));
    }
    if n.tag == core::Tag.match_ {
        var best: u32 = 0;
        for case_ in m.matchArms(id) { best = maxU32(best, nodeTaint(self_, m, case_.body, depth + 1)); }
        return best;
    }
    if n.tag == core::Tag.update {
        let info = m.updateInfo(id);
        return maxU32(nodeTaint(self_, m, info.root, depth + 1), nodeTaint(self_, m, info.value, depth + 1));
    }
    if n.tag == core::Tag.block_ || n.tag == core::Tag.fork_ {
        var key = id;
        if n.tag == core::Tag.fork_ { key = n.a; }
        let found .= self_.block_taint.get(key);
        if found { let v: u32 = found; return v; }
        return 0;
    }
    if n.tag == core::Tag.closure {
        var best: u32 = 0;
        for captured in m.closureCaptures(id) { best = maxU32(best, getForkTaint(self_, captured)); }
        return best;
    }
    if n.tag == core::Tag.spark {
        let info = m.sparkInfo(id);
        var best = maxU32(nodeTaint(self_, m, info.source, depth + 1), nodeTaint(self_, m, info.body, depth + 1));
        if info.end != 0 { best = maxU32(best, nodeTaint(self_, m, info.end, depth + 1)); }
        let edims = m.sparkExtraDimCount(id);
        for dim in 0..edims {
            best = maxU32(best, nodeTaint(self_, m, m.sparkExtraDimStart(id, dim), depth + 1));
            best = maxU32(best, nodeTaint(self_, m, m.sparkExtraDimEnd(id, dim), depth + 1));
        }
        if info.init != 0 { best = maxU32(best, nodeTaint(self_, m, info.init, depth + 1)); }
        for captured in m.sparkCaptures(id) { best = maxU32(best, getForkTaint(self_, captured)); }
        return best;
    }
    return 0;
}
// Whether function expression `id` captures linear/borrowed storage or an
// unfrozen callable and therefore cannot be frozen into `*(A -> B)` (2B).
recursive fn closureNonFreezable(self_: Analyzer&, m: const Module&, id: u32) -> bool {
    if id == 0 || id >= m.nodes.len { return false; }
    let n = m.node(id);
    if n.tag == core::Tag.closure {
        for binding in m.closureCaptures(id) {
            if binding == 0 || binding >= m.bindings.len { continue; }
            let cap_ty = m.bindings[binding].ty;
            if holds(self_, m, cap_ty) || openType(self_, m, cap_ty) { return true; }
        }
        return false;
    }
    if n.tag == core::Tag.call {
        if m.call(id).own != 0 { return true; }
        for arg in m.call(id).arguments {
            let arg_ty = m.typeOf(arg);
            if holds(self_, m, arg_ty) || openType(self_, m, arg_ty) { return true; }
        }
        return false;
    }
    if n.tag == core::Tag.apply {
        let arg_ty = m.typeOf(n.b);
        if holds(self_, m, arg_ty) || openType(self_, m, arg_ty) { return true; }
        return closureNonFreezable(self_, m, n.a);
    }
    if n.tag == core::Tag.reference {
        let target = m.reference(id);
        if (target.unit == 0 || target.unit == m.unit) && local(self_, target.binding) {
            if isNonFreezable(self_, target.binding) { return true; }
            let b = m.bindings[target.binding];
            if b.kind == iface::Kind.parameter && !storage::isShared(m.types, b.ty) && m.types.node(b.ty).tag == types::Tag.function { return true; }
            return false;
        }
        let named = calleeBinding(self_, m, id);
        if named != 0 && m.bindings[named].capability_parameters.own != 0 { return true; }
        return false;
    }
    if n.tag == core::Tag.project {
        if m.dispatchSignature(id) != 0 {
            let recv_ty = m.typeOf(n.a);
            if holds(self_, m, recv_ty) || openType(self_, m, recv_ty) { return true; }
            return false;
        }
        let uty = unwrapUsage(m, n.ty);
        return uty < m.types.nodes.len && m.types.node(uty).tag == types::Tag.function;
    }
    if n.tag == core::Tag.operation_value { return true; }
    if n.tag == core::Tag.if_value {
        return closureNonFreezable(self_, m, n.b) || closureNonFreezable(self_, m, n.c);
    }
    if n.tag == core::Tag.match_ {
        for case_ in m.matchArms(id) { if closureNonFreezable(self_, m, case_.body) { return true; } }
        return false;
    }
    let uty = unwrapUsage(m, n.ty);
    return uty < m.types.nodes.len && m.types.node(uty).tag == types::Tag.function;
}
recursive fn forkNode(self_: Analyzer&, m: const Module&, id: u32) -> Value {
    let n = m.node(id);
    let block_id = n.a;
    let entry_count = n.b as i64;
    let children = m.children(block_id);
    // Verify each forked outer variable is live and uniquely owned (not aliased).
    for at in 0..entry_count {
        let bind_node = m.node(children[at]);
        let outer_ref = bind_node.b;
        let target = m.reference(outer_ref);
        let is_local = (target.unit == 0 || target.unit == m.unit) && local(self_, target.binding);
        if is_local { read(self_, target.binding, outer_ref); }
        if !self_.dry {
            let outer_ty = m.typeOf(outer_ref);
            if is_local && self_.facts[target.binding] == spent {
                rejectSubject(self_, m, outer_ref, core::Code.spent_value, target.binding);
            } else if isNonUniqueStorage(m, outer_ty) {
                var subject: u32 = 0;
                if is_local { subject = target.binding; }
                rejectSubject(self_, m, outer_ref, core::Code.aliased_update, subject);
            } else if holds(self_, m, outer_ty) || openType(self_, m, outer_ty) {
                let open = openType(self_, m, outer_ty);
                var ok = is_local && ownedAs(self_, m, self_.facts[target.binding], outer_ty, 0);
                if ok && open && !unique(self_.facts[target.binding]) && self_.facts[target.binding] < first_record { ok = false; }
                if ok && open && partShared(self_, self_.facts[target.binding]) { ok = false; }
                if !ok {
                    var subject: u32 = 0;
                    if is_local { subject = target.binding; }
                    rejectSubject(self_, m, outer_ref, core::Code.aliased_update, subject);
                }
            }
        }
    }
    let mark = self_.trail.len;
    let loan_ended_mark = self_.loan_trail_binding.len;
    let loan_mark = self_.loans.len;
    let outer_owned = self_.owned_result;
    let outer_exempt = self_.exempt_root;
    let outer_keeps = self_.keeps_root;
    let outer_mark = self_.statement_mark;
    let outer_loops = self_.statement_loops;
    let outer_roots = self_.statement_roots;
    let outer_tentative = self_.statement_tentative;
    self_.owned_result = block_id;
    self_.exempt_root = 0;
    self_.keeps_root = 0;
    self_.in_fork += 1;
    let depth_level = self_.in_fork;
    self_.function_roots.push(block_id);
    let outer_scope = self_.scope_root;
    let outer_ends = self_.ends_scope;
    self_.scope_root = block_id;
    self_.blocks.push(BlockFrame { id: block_id, around: self_.loops.len, held: self_.arguments_held.len, .. });
    for at in 0..entry_count {
        let bind_node = m.node(children[at]);
        let inner = bind_node.a;
        var init_fact = deep;
        if isNonUniqueStorage(m, m.typeOf(bind_node.b)) { init_fact = none; }
        define(self_, inner, init_fact);
        setForkTaint(self_, inner, depth_level);
    }
    for at in entry_count..children.len {
        let child = children[at];
        self_.statement_mark = loan_mark;
        self_.statement_loops = self_.loops.len;
        self_.statement_roots = self_.function_roots.len;
        self_.statement_tentative = self_.tentative;
        let discarded = m.node(child).tag == core::Tag.call || m.node(child).tag == core::Tag.apply;
        let ends = self_.briefs.len;
        if discarded { self_.brief_node = child; }
        let _ = visit(self_, m, child);
        self_.brief_node = 0;
        if discarded { endBriefs(self_, ends); }
        giveBackLoans(self_, loan_mark, LoanEnd.last_read);
    }
    giveBackLoans(self_, loan_mark, LoanEnd.block_end);
    self_.blocks.resize(self_.blocks.len - 1);
    endPartUpdates(self_);
    self_.function_roots.resize(self_.function_roots.len - 1);
    self_.in_fork -= 1;
    self_.scope_root = outer_scope;
    self_.ends_scope = outer_ends;
    self_.owned_result = outer_owned;
    self_.exempt_root = outer_exempt;
    self_.keeps_root = outer_keeps;
    self_.statement_mark = outer_mark;
    self_.statement_loops = outer_loops;
    self_.statement_roots = outer_roots;
    self_.statement_tentative = outer_tentative;
    undo(self_, mark);
    undoLoanEnded(self_, loan_ended_mark);
    var fact: Fact = none;
    if holds(self_, m, n.ty) && !isNonUniqueStorage(m, n.ty) { fact = deep; }
    return Value { fact: fact, .. };
}
recursive fn sparkNode(self_: Analyzer&, m: const Module&, id: u32) -> Value {
    let n = m.node(id);
    let info = m.sparkInfo(id);
    var exits = false;
    let ends = self_.briefs.len;
    var aliasing = false;
    if info.is_range {
        let first = visitEscaping(self_, m, info.source);
        exits = first.exits || exits;
        let last = visitEscaping(self_, m, info.end);
        exits = last.exits || exits;
        let edims = m.sparkExtraDimCount(id);
        for dim in 0..edims {
            let ds = visitEscaping(self_, m, m.sparkExtraDimStart(id, dim));
            exits = ds.exits || exits;
            let de = visitEscaping(self_, m, m.sparkExtraDimEnd(id, dim));
            exits = de.exits || exits;
        }
    } else {
        if info.is_parallel && owns(self_, m, m.typeOf(info.source)) {
            reject(self_, m, info.source, core::Code.parallel_mutable_capture);
        }
        aliasing = elementHolds(self_, m, m.typeOf(info.source));
        self_.brief_node = info.source;
        let src = visit(self_, m, info.source);
        self_.brief_node = 0;
        exits = src.exits;
        if aliasing {
            if local(self_, src.origin) && self_.facts[src.origin] != spent {
                let fact = self_.facts[src.origin];
                set(self_, src.origin, none);
                self_.briefs.push(Captured { binding: src.origin, fact: fact, stamp: self_.touch[src.origin], .. });
            } else {
                escape(self_, src);
            }
        }
    }
    if info.init != 0 {
        let init_v = visitEscaping(self_, m, info.init);
        exits = init_v.exits || exits;
        let comb_v = visit(self_, m, info.combine);
        exits = comb_v.exits || exits;
    }
    for captured in m.sparkCaptures(id) {
        if info.is_parallel && captured < m.bindings.len && owns(self_, m, m.bindings[captured].ty) {
            reject(self_, m, id, core::Code.parallel_mutable_capture);
        }
        read(self_, captured, id);
        if local(self_, captured) && self_.facts[captured] != spent {
            let fact = self_.facts[captured];
            set(self_, captured, none);
            self_.briefs.push(Captured { binding: captured, fact: fact, stamp: self_.touch[captured], .. });
        }
    }
    if self_.in_fork != 0 && !info.is_range {
        let taint = nodeTaint(self_, m, info.source, 0);
        if taint != 0 { taintPattern(self_, m, info.pattern, taint, 0); }
    }
    let body_val = visit(self_, m, info.body);
    let body_ty = m.typeOf(info.body);
    let body_owned = !holds(self_, m, body_ty) || ownedAs(self_, m, taken(self_, m, info.body, body_val), body_ty, 0);
    if !body_owned {
        for at in ends..self_.briefs.len { kill(self_, self_.briefs[at].binding); }
        self_.briefs.resize(ends);
    }
    endBriefs(self_, ends);
    var fact: Fact = none;
    if body_owned { fact = deep; }
    return Value { fact: fact, exits: exits, .. };
}
// Whether a type holds an array that can be written, or can hold one at some
// caller.
fn sharesArray(m: const Module&, ty: u32) -> bool {
    var memo = WalkMemo {};
    if openTypeMemo(m, ty, 0, memo) { return true; }
    var analyzer = Analyzer { .. };
    return partsIn(analyzer, m, ty, Part.writable, [], [], 0) || partsIn(analyzer, m, ty, Part.callable, [], [], 0);
}
