// Storage runtime of the direct backend: a 2-level paged owner table of
// (base, length, capacity, generation) entries addressed by (slot, generation)
// handles, an active-only exact-capacity free-list bump stack for fixed arrays
// and closure environments, a power-of-two free-list heap for growable storage,
// a dedicated transport free-list bank, and on-demand persistent/undo regions.
// Modules commit 1 Wasm page (64 KiB) initially and grow on demand via
// `memory.grow` up to the planned budget ceiling, reusing chunks and free lists
// across invocations while keeping logical stack/heap budgets history-independent.
namespace squid_direct_runtime;
namespace wasm = squid_direct_writer;
import std;
import direct.writer;

let entry_bytes: u32 = 16;
// The slot in a handle is the place of the entry in the table in bytes, so that a check only adds the start of the table.
let first_slot: u32 = entry_bytes;
let entry_base: u32 = 0;
let entry_length: u32 = 4;
let entry_capacity: u32 = 8;
let entry_generation: u32 = 12;
// 2-bit top state tag in entry_capacity (bits 30..31); bits 0..29 hold byte capacity up to 1 GiB - 1:
//   00 (0x00000000) = dead / freed slot
//   01 (0x40000000) = live immutable static const pool (persistent) or transport pin (temporary)
//   10 (0x80000000) = live mutable stack-backed / non-heap owner
//   11 (0xc0000000) = live mutable heap-backed owner (freed via rt.heap_free)
let state_static: u32 = 0x40000000;
let state_stack: u32 = 0x80000000;
let state_heap: u32 = 0xc0000000;
let mutable_flag: u32 = 0x80000000;
let flag_mask: u32 = 0xc0000000;
let capacity_mask: u32 = 0x3fffffff;
let max_heap_block: u32 = 0x20000000; // 512 MiB (largest power of two <= capacity_mask)
let max_elements: u32 = 0x10000000;   // 256M elements (further bounded by capacity_mask / stride)
// Speculative fork undo journal budget (2 MiB, allocated lazily only when a module executes `fork`).
let undo_bytes: u32 = 2097152;
// Fixed page-0 layout:
//   [0..512)    zero guard
//   [512..640)  heap free lists (32 power-of-two classes)
//   [640..644)  arena_oom_flag (1u32 on physical retained-chunk/free-list/alloc_raw OOM; zeroed on reset)
//   [644..772)  transport free lists (32 power-of-two classes)
//   [772..776)  trap_site_id (1-based index into squid:traps custom section; 0 = none; zeroed on reset)
//   [784..976)  what the workers of a parallel spark share, see `par_begin` (only with parallel storage)
//   [1024..17408) owner block directory (4096 entries)
//   [17408..65536) initial arena
let arena_oom_offset: u32 = 640;
let transport_free_lists_offset: u32 = 644;
let trap_site_offset: u32 = 772;
let owner_block_bytes: u32 = 4096;
let owner_block_shift: u32 = 12;
// Each directory entry points to a block of 256 owners.
let owner_directory_entries: u32 = 4096;
let owner_directory_shift: u32 = owner_block_shift - 2;
// Every worker that creates arrays has slots of its own, so that such a program has more of them.
let parallel_directory_entries: u32 = 32768;
fn ownerDirectoryEntries() -> u32 { return if wasm::parallelStorage() { parallel_directory_entries } else { owner_directory_entries }; }
fn ownerDirectoryMask() -> u32 { return (ownerDirectoryEntries() - 1) * 4; }
let owner_block_mask: u32 = owner_block_bytes - entry_bytes;
let initial_page_bytes: u32 = 65536;
// A program with a heap budget from this size on has all owner blocks one after the other before the arena, so that a check
// finds an owner without the directory. The rest of the memory is reserved anyway, and untouched pages cost nothing. The
// directory stays for everything that is not a check. A small program keeps its first page instead.
let flat_owner_heap: u32 = 0x20000000;
let flat_owner_base: u32 = 20480;
fn flatOwners() -> u32 {
    let is_flat = wasm::heapBudget() >= flat_owner_heap && !wasm::singleShotEnabled() && !wasm::memory64Enabled();
    return if is_flat { flat_owner_base } else { 0 };
}
// The end of the owner blocks when all follow each other.
fn flatOwnersEnd() -> u32 { return flat_owner_base + ownerDirectoryEntries() * owner_block_bytes; }
// The larger directory of a program with parallel storage does not fit before the owner blocks, so that it follows them.
fn directoryStart() -> u32 { return if flatOwners() != 0 && wasm::parallelStorage() { flatOwnersEnd() } else { 1024 }; }
fn arenaStart() -> u32 {
    let directory_end = directoryStart() + ownerDirectoryEntries() * 4;
    return if flatOwners() != 0 && flatOwnersEnd() > directory_end { flatOwnersEnd() } else { directory_end };
}
// The words that the workers of a parallel spark share.
let par_slots: u32 = 784;        // the first slot of the first worker
let par_slot_bytes: u32 = 788;   // slots of each worker, in bytes as every slot
let par_memory: u32 = 792;       // the memory of the first worker
let par_memory_bytes: u32 = 796;
let par_chunks: u32 = 800;
let par_seen: u32 = 804;         // set by the probe
let par_closed: u32 = 808;       // the chunks whose parts are given back
let par_probe_packet: u32 = 816;
let par_tops: u32 = 848;         // for each chunk the first slot that it did not use, or `par_unknown`
let par_most_chunks: u32 = 32;
let par_unknown: u32 = 0xffffffff;
// The memory of such a program can grow to this size, whatever its budgets are, because each worker gets a part of it.
let parallel_total: u32 = 0xffff0000;
// With less memory for each worker the spark runs on one thread.
let par_least_memory: u32 = 0x1000000;
// Active-only chunked stack: 32-byte header (+0=prev, +4=next/free_next,
// +8=limit, +12=cap, +16=used_end). The last word can hold a result packet length.
let stack_header_bytes: u32 = 32;
let stack_chunk_std: u32 = 32768;
// A host answer with this many bytes or more is written to a heap block, which then is the array of the program. The
// length of a packet is in the word before its elements, so that every heap block from this size on has room in front.
let answer_least_bytes: u32 = 65536;
let answer_room: u32 = 16;

// Defaults: 1048576 owners, 4 MiB persistent, 128 MiB stack, 128 MiB heap, 2 MiB transport.
struct Budgets {
    owners: u32 = 0,
    persistent: u32 = 4194304,
    stack: u32 = 134217728,
    heap: u32 = 134217728,
    transport: u32 = 2097152
}
struct Layout {
    free_lists: u32 = 512,
    arena_oom_offset: u32 = 640,
    transport_free_lists: u32 = 644,
    trap_site_offset: u32 = 772,
    owner_table: u32 = 1024,
    // The first owner block when all follow each other, or 0.
    flat_owners: u32 = 0,
    // The ends of all slots and of the temporary ones, in bytes as every slot.
    owner_capacity: u32 = 0,
    persistent_split: u32 = 0,
    persistent_base: u32 = 0,
    persistent_end: u32 = 0,
    stack_base: u32 = 0,
    stack_end: u32 = 0,
    heap_base: u32 = 0,
    heap_end: u32 = 0,
    transport_base: u32 = 0,
    transport_end: u32 = 0,
    undo_base: u32 = 0,
    undo_end: u32 = 0,
    total: u32 = 0
}
fn init(budgets: Budgets) -> Layout { return initWithFork(budgets, false); }
fn initialPages(layout: Layout) -> u32 { return if layout.flat_owners == 0 && !wasm::parallelStorage() { 1 } else { (arenaStart() + initial_page_bytes) / initial_page_bytes }; }
fn initWithFork(budgets: Budgets, has_fork: bool) -> Layout {
    let owners = if budgets.owners == 0 { ownerDirectoryEntries() * 256 } else { budgets.owners };
    let owner_bytes = owners * entry_bytes;
    var split = ((owners * 3) / 4) & 0xffffff00;
    if split == 0 { split = owners / 2; }
    if split >= owners { split = owners - 1; }
    let persistent_base = 1024 + ownerDirectoryEntries() * 4 + owner_bytes;
    let stack_base = persistent_base + budgets.persistent;
    let heap_base = stack_base + budgets.stack;
    let transport_base = heap_base + budgets.heap;
    let transport_end = transport_base + budgets.transport;
    var undo_end = transport_end;
    if has_fork { undo_end = transport_end + undo_bytes; }
    // Allow small overhead for chunk headers and alignment rounding.
    var total = undo_end + 262144;
    if total < initial_page_bytes { total = initial_page_bytes; }
    if wasm::parallelStorage() { total = parallel_total; }
    return Layout {
        flat_owners: flatOwners(),
        owner_table: directoryStart(),
        owner_capacity: owner_bytes,
        persistent_split: split * entry_bytes,
        persistent_base: persistent_base,
        persistent_end: stack_base,
        stack_base: stack_base,
        stack_end: heap_base,
        heap_base: heap_base,
        heap_end: transport_base,
        transport_base: transport_base,
        transport_end: transport_end,
        undo_base: transport_end,
        undo_end: undo_end,
        total: total,
        ..
    };
}

struct Runtime {
    layout: Layout,
    has_fork: bool = false,
    // Whether workers of a parallel spark can create arrays. The globals below are only there then. A host gives each
    // worker its own copy of the globals, so that a worker which moves its marks to its own slots and memory shares
    // nothing that it writes.
    parallel: bool = false,
    arena_end: u32 = 0,
    owner_end: u32 = 0,
    free_lists: u32 = 0,
    // Whether this is a worker, or runs one in place.
    par_active: u32 = 0,
    // Whether the slots and the memory are divided now.
    par_open: u32 = 0,
    // 0 before the first use, 1 if the host has workers with their own globals, 2 if it runs them in place.
    par_host: u32 = 0,
    par_touched: u32 = 0,
    par_begin: u32 = 0,
    par_close: u32 = 0,
    par_end: u32 = 0,
    par_enter: u32 = 0,
    par_leave: u32 = 0,
    par_probe: u32 = 0,
    par_run: u32 = 0,
    has_persistent_state: bool = false,
    owner_top: u32 = 0,
    owner_block_end: u32 = 0,
    persistent_bottom: u32 = 0,
    arena_top: u32 = 0,
    page_top: u32 = 0,
    stack_head: u32 = 0,
    stack_chunk: u32 = 0,
    stack_pointer: u32 = 0,
    stack_limit: u32 = 0,
    stack_total: u32 = 0,
    stack_live_bytes: u32 = 0,
    stack_free_32k: u32 = 0,
    stack_free_large: u32 = 0,
    heap_top: u32 = 0,
    heap_live_bytes: u32 = 0,
    persistent_top: u32 = 0,
    transport_base: u32 = 0,
    transport_cap: u32 = 0,
    transport_top: u32 = 0,
    // Optional response staging globals, declared only for eligible exports.
    response_unit: u32 = 0,
    response_packet: u32 = 0,
    response_bank_cap: u32 = 0,
    response_allocate: u32 = 0,
    // Only with host calls that return arrays: 0 while the host may not answer, 1 while it may, or else the heap block
    // of its answer, which has `answer_cap` bytes. `drop_answer` frees the block and ends the answer.
    answer: u32 = 0,
    answer_cap: u32 = 0,
    drop_answer: u32 = 0,
    // Nothing has used the memory from `arena_top` to this address, so that it is zero. Workers and the traces of
    // function_trace.goose use memory there that they don't keep.
    answer_clean_end: u32 = 0,
    // The installed providers: a table with the address of the newest frame of
    // each effect, or 0. A frame has one entry for each operation of its effect:
    // {closure slot, closure environment, table of the scope that installed it}.
    effect_context: u32 = 0,
    // Only with trusted owners: how many invocations began or were finished, so that one can tell after a host call that
    // its arrays are still there.
    invocations: u32 = 0,
    // Copies the table of the current scope for one that installs providers.
    effect_open: u32 = 0,
    abort_pending: u32 = 0,
    // Inter-procedural escape tracker: minimum normalized owner slot written to
    // inside the active scope (0 for persistent/untracked stores, 0xffffffff = none).
    escape_min_slot: u32 = 0,
    // Persistent slot free-list (singly linked through entry_base).
    persistent_free_head: u32 = 0,
    persistent_free_count: u32 = 0,
    // Deeply-immutable static const box registry: (addr, logical_bytes, ty_id) triples.
    static_blocks_ptr: u32 = 0,
    static_blocks_len: u32 = 0,
    static_blocks_cap: u32 = 0,
    // Speculative `fork` state: owner slots below `fork_owner_mark` (or persistent
    // slots >= persistent_split) predate the active `fork` and journal writes onto `undo_sp`.
    fork_owner_mark: u32 = 0,
    fork_depth: u32 = 0,
    undo_base: u32 = 0,
    undo_end: u32 = 0,
    undo_sp: u32 = 0,
    alloc_raw: u32 = 0,
    open: u32 = 0,
    open_persistent: u32 = 0,
    open_heap: u32 = 0,
    open_array: u32 = 0,
    open_filled: u32 = 0,
    create_empty: u32 = 0,
    detach_temp_slot: u32 = 0,
    take_array: u32 = 0,
    compact_small_array: u32 = 0,
    release: u32 = 0,
    check: u32 = 0,
    stack: u32 = 0,
    stack_slow: u32 = 0,
    rewind_stack: u32 = 0,
    rewind_stack_slow: u32 = 0,
    heap_alloc: u32 = 0,
    heap_free: u32 = 0,
    alloc_transport: u32 = 0,
    open_transport_pin: u32 = 0,
    free_transport: u32 = 0,
    alloc_persistent: u32 = 0,
    address: u32 = 0,
    length: u32 = 0,
    push_grow: u32 = 0,
    push: u32 = 0,
    pop: u32 = 0,
    truncate: u32 = 0,
    reserve: u32 = 0,
    create: u32 = 0,
    copy: u32 = 0,
    persist: u32 = 0,
    allocate: u32 = 0,
    reset: u32 = 0,
    packet_length: u32 = 0,
    free_persistent: u32 = 0,
    ensure_persistent_slots: u32 = 0,
    is_stack_range: u32 = 0,
    record_static_block: u32 = 0,
    open_vec: u32 = 0,
    scratch_push: u32 = 0,
    open_hmap: u32 = 0,
    hmap_get: u32 = 0,
    hmap_put: u32 = 0,
    undo_reserve: u32 = 0,
    undo_record: u32 = 0,
    undo_rewind: u32 = 0
}

// A helper body under construction. Every local is an i32, so `locals` counts
// the parameters and then the temporaries.
struct H {
    parameters: u32 = 0,
    locals: u32 = 0,
    code: u8[>..<] = []
}
fn temp(h: H&) -> u32 {
    let id = h.locals;
    h.locals += 1;
    return id;
}
fn op(h: H&, value: wasm::Op) { wasm::byte(h.code, value); }
fn idx(h: H&, value: wasm::Op, index: u32) {
    op(h, value);
    wasm::uleb(h.code, index);
}
fn get(h: H&, local: u32) { idx(h, wasm::OP_local_get, local); }
fn set(h: H&, local: u32) { idx(h, wasm::OP_local_set, local); }
fn tee(h: H&, local: u32) { idx(h, wasm::OP_local_tee, local); }
fn gget(h: H&, global: u32) { idx(h, wasm::OP_global_get, global); }
fn gset(h: H&, global: u32) { idx(h, wasm::OP_global_set, global); }
fn k(h: H&, value: u32) {
    op(h, wasm::OP_i32_const);
    wasm::sleb(h.code, value as! i32);
}
fn load(h: H&, offset: u32) {
    op(h, wasm::OP_i32_load);
    wasm::uleb(h.code, 2);
    wasm::uleb(h.code, offset);
}
fn store(h: H&, offset: u32) {
    op(h, wasm::OP_i32_store);
    wasm::uleb(h.code, 2);
    wasm::uleb(h.code, offset);
}
// Traps when the i32 on the stack is nonzero (logical failure: leaves arena_oom_flag = 0).
fn trapIf(h: H&) {
    op(h, wasm::OP_if_);
    wasm::byte(h.code, 0x40);
    op(h, wasm::OP_unreachable_);
    op(h, wasm::OP_end);
}
// Traps when the i32 on the stack is nonzero, recording physical arena OOM at Page-0 offset 640.
fn trapOomIf(h: H&, oom_offset: u32) {
    op(h, wasm::OP_if_);
    wasm::byte(h.code, 0x40);
    k(h, oom_offset);
    k(h, 1);
    store(h, 0);
    op(h, wasm::OP_unreachable_);
    op(h, wasm::OP_end);
}
fn open(h: H&, kind: wasm::Op) {
    op(h, kind);
    wasm::byte(h.code, 0x40);
}
fn call(h: H&, function: u32) { idx(h, wasm::OP_call, function); }
fn memoryCopy(h: H&) {
    op(h, wasm::OP_prefix_fc);
    wasm::uleb(h.code, 10);
    wasm::byte(h.code, 0);
    wasm::byte(h.code, 0);
}
fn memoryFill(h: H&) {
    op(h, wasm::OP_prefix_fc);
    wasm::uleb(h.code, 11);
    wasm::byte(h.code, 0);
}
fn memorySize(h: H&) {
    op(h, wasm::OP_memory_size);
    wasm::byte(h.code, 0);
}
fn memoryGrow(h: H&) {
    op(h, wasm::OP_memory_grow);
    wasm::byte(h.code, 0);
}
fn finish(h: H&, module: wasm::Module&, function: u32) {
    op(h, wasm::OP_end);
    var out: u8[>..<] = [];
    let declared = h.locals - h.parameters;
    if declared == 0 { wasm::uleb(out, 0); } else {
        wasm::uleb(out, 1);
        wasm::uleb(out, declared);
        wasm::byte(out, wasm::VT_i32);
    }
    wasm::raw(out, h.code[..]);
    wasm::setBody(module, function, out[..]);
}

// A signature of `params` i32 parameters and `results` i32 results (at most six each).
fn sig(module: wasm::Module&, params: i64, results: i64) -> u32 {
    let all: wasm::ValType[6] = [wasm::VT_i32; 6];
    return wasm::signature(module, all[..params], all[..results]);
}
fn helper(module: wasm::Module&, params: i64, results: i64) -> u32 {
    return wasm::addFunction(module, sig(module, params, results));
}

// effect_open(table) -> a copy of the table, or a new one if there is none.
// How many effects the program installs is only known at the end.
fn declareEffectOpen(module: wasm::Module&, r: Runtime&) {
    r.effect_open = helper(module, 1, 1);
    wasm::setName(module, r.effect_open, "runtime.effect_open");
}
fn vectorOp(h: H&, code: u32, offset: u32) {
    op(h, wasm::OP_prefix_fd);
    wasm::uleb(h.code, code);
    wasm::uleb(h.code, 2);
    wasm::uleb(h.code, offset);
}
fn emitEffectOpen(module: wasm::Module&, r: const Runtime&, effects: u32) {
    var h = H { parameters: 1, locals: 1, .. };
    let bytes = (max(effects, 1) * 4 + 15) & 0xfffffff0;
    let made = temp(h);
    k(h, bytes);
    call(h, r.stack);
    set(h, made);
    if bytes <= 256 {
        // Without a context this reads the zero guard.
        for at in 0..bytes / 16 {
            get(h, made);
            get(h, 0);
            vectorOp(h, 0, at * 16);
            vectorOp(h, 11, at * 16);
        }
    } else {
        get(h, 0);
        open(h, wasm::OP_if_);
        get(h, made);
        get(h, 0);
        k(h, bytes);
        memoryCopy(h);
        op(h, wasm::OP_else_);
        get(h, made);
        k(h, 0);
        k(h, bytes);
        memoryFill(h);
        op(h, wasm::OP_end);
    }
    get(h, made);
    finish(h, module, r.effect_open);
}

// Emits the address of the slot's directory entry onto the stack.
fn emitOwnerDirAddr(h: H&, slot_local: u32, owner_dir: u32) {
    get(h, slot_local);
    k(h, owner_directory_shift);
    op(h, wasm::OP_i32_shr_u);
    k(h, ownerDirectoryMask());
    op(h, wasm::OP_i32_and);
    k(h, owner_dir);
    op(h, wasm::OP_i32_add);
}
// Emits the address of the slot's entry in its block onto the stack.
fn emitOwnerEntryFromBlock(h: H&, block_local: u32, slot_local: u32) {
    get(h, block_local);
    get(h, slot_local);
    k(h, owner_block_mask);
    op(h, wasm::OP_i32_and);
    op(h, wasm::OP_i32_add);
}
// Leaves the table entry of a slot whose block exists.
fn emitOwner(h: H&, layout: const Layout&, slot_local: u32, block_local: u32) {
    if layout.flat_owners != 0 {
        emitFlatOwner(h, layout, slot_local);
        return;
    }
    emitOwnerDirAddr(h, slot_local, layout.owner_table);
    load(h, 0);
    set(h, block_local);
    emitOwnerEntryFromBlock(h, block_local, slot_local);
}
fn emitFlatOwner(h: H&, layout: const Layout&, slot_local: u32) {
    get(h, slot_local);
    k(h, layout.flat_owners);
    op(h, wasm::OP_i32_add);
}
// Leaves the table entry of the owner in parameters 0 (slot) and 1 (generation).
// Closing an owner changes its generation, so a match also means that the slot
// is open. Handles only come from `open`, so the slot is in range, its block
// exists, and the generation is not 0, which only slots never opened have.
// With trusted owners only the entry is found, unless `always`.
fn emitCheck(h: H&, r: const Runtime&, always: bool = false) {
    let entry = temp(h);
    if r.layout.flat_owners != 0 {
        emitFlatOwner(h, r.layout, 0);
    } else {
        get(h, 0);
        k(h, owner_directory_shift);
        op(h, wasm::OP_i32_shr_u);
        k(h, ownerDirectoryMask());
        op(h, wasm::OP_i32_and);
        load(h, r.layout.owner_table);
        get(h, 0);
        k(h, owner_block_mask);
        op(h, wasm::OP_i32_and);
        op(h, wasm::OP_i32_add);
    }
    if wasm::trustOwners() && !always { return; }
    tee(h, entry);
    load(h, entry_generation);
    get(h, 1);
    op(h, wasm::OP_i32_ne);
    trapIf(h);
    get(h, entry);
}
// Emits `(fork_depth != 0) && ((slot < fork_owner_mark) || (slot >= persistent_split))`.
fn emitMustUndo(h: H&, r: const Runtime&, slot_local: u32) {
    gget(h, r.fork_depth);
    k(h, 0);
    op(h, wasm::OP_i32_ne);
    get(h, slot_local);
    gget(h, r.fork_owner_mark);
    op(h, wasm::OP_i32_lt_u);
    get(h, slot_local);
    k(h, r.layout.persistent_split);
    op(h, wasm::OP_i32_ge_u);
    op(h, wasm::OP_i32_or);
    op(h, wasm::OP_i32_and);
}
// Emits `size_class` and `size = next_pow2(max(bytes_local, 16))` into locals.
fn emitPow2Class(h: H&, bytes_local: u32, class_local: u32, size_local: u32) {
    k(h, 32);
    get(h, bytes_local);
    k(h, 16);
    get(h, bytes_local);
    k(h, 16);
    op(h, wasm::OP_i32_gt_u);
    op(h, wasm::OP_select);
    k(h, 1);
    op(h, wasm::OP_i32_sub);
    op(h, wasm::OP_i32_clz);
    op(h, wasm::OP_i32_sub);
    set(h, class_local);
    k(h, 1);
    get(h, class_local);
    op(h, wasm::OP_i32_shl);
    set(h, size_local);
}
// Push an unlinked stack chunk onto its exact-capacity free list.
fn emitPushStackFree(h: H&, r: const Runtime&, chunk_local: u32, std_cap: u32) {
    get(h, chunk_local);
    load(h, 12);
    k(h, std_cap);
    op(h, wasm::OP_i32_eq);
    open(h, wasm::OP_if_);
    get(h, chunk_local);
    gget(h, r.stack_free_32k);
    store(h, 4);
    get(h, chunk_local);
    gset(h, r.stack_free_32k);
    op(h, wasm::OP_else_);
    get(h, chunk_local);
    gget(h, r.stack_free_large);
    store(h, 4);
    get(h, chunk_local);
    gset(h, r.stack_free_large);
    op(h, wasm::OP_end);
}

// compact_small_array(slot, generation, owner_mark, stack_mark) -> (slot, generation).
// Called only below the eight-owner threshold. Fail closed before changing any
// state. Capacity bounds both the copy and retained storage, even after truncate.
fn emitSmallArrayCompaction(module: wasm::Module&, r: const Runtime&, std_cap: u32) {
    var h = H { parameters: 4, locals: 4, .. };
    let flat = r.layout.flat_owners;
    let slot = temp(h);
    let blk = if flat == 0 { temp(h) } else { 0 };
    let entry = if flat == 0 { temp(h) } else { 0 };
    let top = if flat != 0 { temp(h) } else { 0 };
    let cap = temp(h);
    let bytes = temp(h);
    let scratch = temp(h);
    let base = temp(h);
    let length = temp(h);
    let dest = temp(h);
    let other_cap = temp(h);
    let max_result: u32 = 256;
    let min_scratch: u32 = 4096;
    open(h, wasm::OP_block);
    if r.has_fork {
        gget(h, r.fork_depth);
        idx(h, wasm::OP_br_if, 0);
    }
    gget(h, r.owner_top);
    if flat != 0 { tee(h, top); }
    get(h, 2); op(h, wasm::OP_i32_sub);
    k(h, 2 * entry_bytes); op(h, wasm::OP_i32_lt_u);
    idx(h, wasm::OP_br_if, 0);
    if flat != 0 {
        get(h, 0); load(h, flat + entry_capacity); tee(h, cap);
    } else {
        emitOwner(h, r.layout, 0, blk);
        tee(h, entry); load(h, entry_capacity); tee(h, cap);
    }
    k(h, state_stack); op(h, wasm::OP_i32_lt_u);
    idx(h, wasm::OP_br_if, 0);
    get(h, cap); k(h, capacity_mask); op(h, wasm::OP_i32_and); tee(h, bytes);
    k(h, max_result); op(h, wasm::OP_i32_gt_u);
    idx(h, wasm::OP_br_if, 0);

    // Count only other live mutable owners. Stop at the threshold so even
    // several very large blocks cannot overflow the accumulator.
    get(h, 2); set(h, slot);
    open(h, wasm::OP_loop);
    get(h, slot); get(h, 0); op(h, wasm::OP_i32_ne);
    open(h, wasm::OP_if_);
    if flat != 0 {
        get(h, slot); load(h, flat + entry_capacity); tee(h, other_cap);
    } else {
        emitOwner(h, r.layout, slot, blk);
        load(h, entry_capacity); tee(h, other_cap);
    }
    k(h, state_stack); op(h, wasm::OP_i32_ge_u);
    open(h, wasm::OP_if_);
    get(h, other_cap); k(h, capacity_mask); op(h, wasm::OP_i32_and);
    get(h, scratch); op(h, wasm::OP_i32_add); set(h, scratch);
    op(h, wasm::OP_end);
    op(h, wasm::OP_end);
    get(h, slot); k(h, entry_bytes); op(h, wasm::OP_i32_add); tee(h, slot);
    if flat != 0 { get(h, top); } else { gget(h, r.owner_top); }
    op(h, wasm::OP_i32_lt_u);
    get(h, scratch); k(h, min_scratch); op(h, wasm::OP_i32_lt_u);
    op(h, wasm::OP_i32_and);
    idx(h, wasm::OP_br_if, 0);
    op(h, wasm::OP_end);
    get(h, scratch); k(h, min_scratch); op(h, wasm::OP_i32_lt_u);
    idx(h, wasm::OP_br_if, 0);

    if flat != 0 {
        get(h, 0); load(h, flat + entry_base); set(h, base);
        get(h, 0); load(h, flat + entry_length); set(h, length);
    } else {
        get(h, entry); load(h, entry_base); set(h, base);
        get(h, entry); load(h, entry_length); set(h, length);
    }
    get(h, cap); k(h, state_heap); op(h, wasm::OP_i32_ge_u);
    open(h, wasm::OP_if_);
    get(h, 0); call(h, r.detach_temp_slot);
    op(h, wasm::OP_else_);
    // Rewind must either make room at the mark or return a standard chunk
    // to the free list. Never promote into a possibly full heap. Check the
    // used suffix in the last chunk, since chunk addresses need not increase.
    get(h, bytes);
    open(h, wasm::OP_if_);
    gget(h, r.stack_chunk); op(h, wasm::OP_i32_eqz);
    idx(h, wasm::OP_br_if, 2);
    gget(h, r.stack_chunk); load(h, 12); k(h, std_cap); op(h, wasm::OP_i32_ne);
    idx(h, wasm::OP_br_if, 2);
    gget(h, r.stack_pointer); gget(h, r.stack_chunk); op(h, wasm::OP_i32_sub);
    k(h, stack_header_bytes); op(h, wasm::OP_i32_sub);
    get(h, bytes); op(h, wasm::OP_i32_lt_u);
    idx(h, wasm::OP_br_if, 2);
    gget(h, r.stack_pointer); get(h, 3); op(h, wasm::OP_i32_sub);
    get(h, bytes); op(h, wasm::OP_i32_lt_u);
    idx(h, wasm::OP_br_if, 2);
    op(h, wasm::OP_end);
    op(h, wasm::OP_end);

    get(h, 2); call(h, r.release);
    get(h, 3); call(h, r.rewind_stack);
    get(h, cap); k(h, state_heap); op(h, wasm::OP_i32_lt_u);
    open(h, wasm::OP_if_);
    // Rewind and stack reservation write only chunk headers. The old payload
    // is still intact, and memory.copy permits overlapping source and target.
    get(h, bytes); call(h, r.stack); tee(h, dest);
    get(h, base); get(h, bytes); memoryCopy(h);
    get(h, dest); set(h, base);
    op(h, wasm::OP_end);
    get(h, base); get(h, length); get(h, cap); call(h, r.open);
    op(h, wasm::OP_return_);
    op(h, wasm::OP_end);
    get(h, 0); get(h, 1);
    finish(h, module, r.compact_small_array);
}

// open(base, length, capacity) -> (slot, generation)
// Initializes generation = 1 when 0, ORs `live_flag` into capacity.
// Persistent variant pops `persistent_free_head` before bumping `persistent_bottom`.
// Replaces the number of an owner block on the stack by the address of its new block.
fn emitNewOwnerBlock(h: H&, r: const Runtime&) {
    if r.layout.flat_owners != 0 {
        k(h, owner_block_bytes);
        op(h, wasm::OP_i32_mul);
        k(h, r.layout.flat_owners);
        op(h, wasm::OP_i32_add);
        return;
    }
    op(h, wasm::OP_drop);
    k(h, owner_block_bytes);
    call(h, r.alloc_raw);
    if r.parallel {
        // A worker may have written to this memory before.
        let fresh_block = temp(h);
        tee(h, fresh_block);
        k(h, 0);
        k(h, owner_block_bytes);
        memoryFill(h);
        get(h, fresh_block);
    }
}
// Leaves the first address that the arena must not reach.
fn emitArenaEnd(h: H&, r: const Runtime&) {
    if r.parallel { gget(h, r.arena_end); } else { k(h, r.layout.total); }
}
// Turns the place of a size class in the free lists into its address.
fn emitFreeList(h: H&, r: const Runtime&) {
    if r.parallel { gget(h, r.free_lists); } else { k(h, r.layout.free_lists); }
    op(h, wasm::OP_i32_add);
}
// Leaves whether this many bytes more than the global counts are too many.
fn emitOverBudget(h: H&, used: u32, bytes: u32, budget: u32) {
    gget(h, used);
    get(h, bytes);
    op(h, wasm::OP_i32_add);
    gget(h, used);
    op(h, wasm::OP_i32_lt_u);
    gget(h, used);
    get(h, bytes);
    op(h, wasm::OP_i32_add);
    k(h, budget);
    op(h, wasm::OP_i32_gt_u);
    op(h, wasm::OP_i32_or);
}
// The large answer of a host call gets a heap block, from which `allocate` returns here. A second packet, and one for
// which the heap has no room, goes to the transport bank.
fn emitAnswerBlock(h: H&, r: const Runtime&, heap_budget: u32) {
    let bytes = temp(h);
    let class = temp(h);
    let size = temp(h);
    let packet = temp(h);
    let old_top = temp(h);
    gget(h, r.answer);
    k(h, 1);
    op(h, wasm::OP_i32_eq);
    get(h, 0);
    k(h, 4);
    op(h, wasm::OP_i32_sub);
    tee(h, bytes);
    k(h, answer_least_bytes);
    op(h, wasm::OP_i32_sub);
    k(h, max_heap_block - answer_least_bytes);
    op(h, wasm::OP_i32_le_u);
    op(h, wasm::OP_i32_and);
    open(h, wasm::OP_if_);
    emitPow2Class(h, bytes, class, size);
    emitOverBudget(h, r.heap_live_bytes, size, heap_budget);
    emitOverBudget(h, r.heap_top, size, heap_budget);
    op(h, wasm::OP_i32_or);
    op(h, wasm::OP_i32_eqz);
    open(h, wasm::OP_if_);
    gget(h, r.arena_top);
    set(h, old_top);
    get(h, bytes);
    call(h, r.heap_alloc);
    gset(h, r.answer_cap);
    tee(h, packet);
    gset(h, r.answer);
    // A packet starts at zero, and so does memory that nothing has used.
    get(h, packet);
    get(h, old_top);
    op(h, wasm::OP_i32_lt_u);
    gget(h, r.arena_top);
    gget(h, r.answer_clean_end);
    op(h, wasm::OP_i32_gt_u);
    op(h, wasm::OP_i32_or);
    get(h, packet);
    k(h, 4);
    op(h, wasm::OP_i32_sub);
    set(h, packet);
    open(h, wasm::OP_if_);
    get(h, packet);
    k(h, 0);
    get(h, 0);
    memoryFill(h);
    op(h, wasm::OP_end);
    get(h, packet);
    op(h, wasm::OP_return_);
    op(h, wasm::OP_end);
    op(h, wasm::OP_end);
}
// Takes the next temporary slot and leaves its table entry.
fn emitTempSlot(h: H&, r: const Runtime&, slot: u32, dir: u32, blk: u32) {
    gget(h, r.owner_top);
    tee(h, slot);
    if r.parallel { gget(h, r.owner_end); } else { k(h, r.layout.persistent_split); }
    op(h, wasm::OP_i32_ge_u);
    trapIf(h);
    if r.layout.flat_owners != 0 {
        get(h, slot);
        gget(h, r.owner_block_end);
        op(h, wasm::OP_i32_ge_u);
        open(h, wasm::OP_if_);
        emitOwnerDirAddr(h, slot, r.layout.owner_table);
        get(h, slot);
        k(h, ~(owner_block_bytes - 1));
        op(h, wasm::OP_i32_and);
        tee(h, blk);
        k(h, r.layout.flat_owners);
        op(h, wasm::OP_i32_add);
        store(h, 0);
        get(h, blk);
        k(h, owner_block_bytes);
        op(h, wasm::OP_i32_add);
        gset(h, r.owner_block_end);
        op(h, wasm::OP_end);
        get(h, slot);
        k(h, entry_bytes);
        op(h, wasm::OP_i32_add);
        gset(h, r.owner_top);
        emitFlatOwner(h, r.layout, slot);
        return;
    }
    emitOwnerDirAddr(h, slot, r.layout.owner_table);
    tee(h, dir);
    load(h, 0);
    tee(h, blk);
    op(h, wasm::OP_i32_eqz);
    open(h, wasm::OP_if_);
    get(h, slot);
    k(h, owner_block_shift);
    op(h, wasm::OP_i32_shr_u);
    emitNewOwnerBlock(h, r);
    tee(h, blk);
    get(h, dir);
    get(h, blk);
    store(h, 0);
    op(h, wasm::OP_drop);
    op(h, wasm::OP_end);
    get(h, slot);
    k(h, entry_bytes);
    op(h, wasm::OP_i32_add);
    gset(h, r.owner_top);
    emitOwnerEntryFromBlock(h, blk, slot);
}
// Sets `gen` to the generation of a slot, which starts at 1.
fn emitFirstGeneration(h: H&, entry: u32, gen: u32, persistent: bool = false) {
    if !persistent && wasm::trustOwners() {
        k(h, 1);
        set(h, gen);
        return;
    }
    get(h, entry);
    load(h, entry_generation);
    tee(h, gen);
    op(h, wasm::OP_i32_eqz);
    open(h, wasm::OP_if_);
    k(h, 1);
    tee(h, gen);
    get(h, entry);
    get(h, gen);
    store(h, entry_generation);
    op(h, wasm::OP_drop);
    op(h, wasm::OP_end);
}
fn emitOpen(module: wasm::Module&, r: const Runtime&, function: u32, persistent: bool) {
    var h = H { parameters: 3, locals: 3, .. };
    let slot = temp(h);
    let dir = temp(h);
    let blk = temp(h);
    let entry = temp(h);
    let gen = temp(h);
    if persistent {
        gget(h, r.persistent_free_head);
        tee(h, slot);
        open(h, wasm::OP_if_);
        emitOwner(h, r.layout, slot, blk);
        tee(h, entry);
        load(h, entry_base);
        gset(h, r.persistent_free_head);
        gget(h, r.persistent_free_count);
        k(h, 1);
        op(h, wasm::OP_i32_sub);
        gset(h, r.persistent_free_count);
        op(h, wasm::OP_else_);
        gget(h, r.persistent_bottom);
        tee(h, slot);
        k(h, r.layout.owner_capacity);
        op(h, wasm::OP_i32_ge_u);
        trapIf(h);
        emitOwnerDirAddr(h, slot, r.layout.owner_table);
        tee(h, dir);
        load(h, 0);
        tee(h, blk);
        op(h, wasm::OP_i32_eqz);
        open(h, wasm::OP_if_);
        get(h, slot);
        k(h, owner_block_shift);
        op(h, wasm::OP_i32_shr_u);
        emitNewOwnerBlock(h, r);
        tee(h, blk);
        get(h, dir);
        get(h, blk);
        store(h, 0);
        op(h, wasm::OP_drop);
        op(h, wasm::OP_end);
        // Advance slot pointer only after the backing block is committed (trap-safe).
        get(h, slot);
        k(h, entry_bytes);
        op(h, wasm::OP_i32_add);
        gset(h, r.persistent_bottom);
        emitOwnerEntryFromBlock(h, blk, slot);
        set(h, entry);
        op(h, wasm::OP_end);
    } else {
        emitTempSlot(h, r, slot, dir, blk);
        set(h, entry);
    }
    get(h, entry);
    get(h, 0);
    store(h, entry_base);
    get(h, entry);
    get(h, 1);
    store(h, entry_length);
    get(h, entry);
    get(h, 2);
    get(h, 2);
    k(h, state_stack);
    op(h, wasm::OP_i32_or);
    get(h, 2);
    k(h, flag_mask);
    op(h, wasm::OP_i32_and);
    op(h, wasm::OP_select);
    store(h, entry_capacity);
    emitFirstGeneration(h, entry, gen, persistent);
    get(h, slot);
    get(h, gen);
    finish(h, module, function);
}

// Loads and stores of the words that the workers share.
fn shared(h: H&, word: u32) { k(h, 0); load(h, word); }
fn share(h: H&, word: u32, local: u32) { k(h, 0); get(h, local); store(h, word); }
fn leaveIf(h: H&, results: i64) {
    open(h, wasm::OP_if_);
    if results != 0 { k(h, 0); }
    op(h, wasm::OP_return_);
    op(h, wasm::OP_end);
}
// Leaves the address of a chunk's entry in `par_tops`.
fn topOf(h: H&, chunk: u32) {
    get(h, chunk);
    k(h, 2);
    op(h, wasm::OP_i32_shl);
}

// Keep the five leading bits of each nonzero, aligned share (at least one
// owner block). This leaves less than 1/16 of it with the caller. Anchoring
// at the upper limit lets successive sparks reuse the same physical pages
// as the caller's arena grows, without moving the worker boundaries each time.
fn anchorParts(h: H&, top: u32, first: u32, part: u32) {
    get(h, part);
    k(h, 0xffffffff);
    k(h, 27);
    get(h, part);
    op(h, wasm::OP_i32_clz);
    op(h, wasm::OP_i32_sub);
    op(h, wasm::OP_i32_shl);
    op(h, wasm::OP_i32_and);
    set(h, part);
    k(h, top);
    get(h, 0);
    get(h, part);
    op(h, wasm::OP_i32_mul);
    op(h, wasm::OP_i32_sub);
    set(h, first);
}

// The helpers of a parallel spark whose workers create arrays.
//
// The host runs the workers on threads that share the memory, and each has its own copy of the globals. The slots and
// the memory that are free when the spark starts are divided among the chunks, never among the threads, so that the
// result does not depend on how many threads there are. A worker sets its marks to its own part and then uses the same
// allocator as any other code. It can read what existed before, but nothing that another worker makes.
//
// When all are done, the program copies what the results hold out of the parts, and everything in them is free again.
// A host without such threads runs the workers in place, as calls of the program itself. They need no part then.
fn emitParallel(module: wasm::Module&, r: const Runtime&, dispatch: u32) {
    let layout = r.layout;
    let block_mask = 0 - owner_block_bytes;
    // par_probe(chunk, start, end, packet) -> 0: a worker that shows what it shares with the program.
    {
        var h = H { parameters: 4, locals: 4, .. };
        k(h, 1);
        gset(h, r.par_touched);
        k(h, 0);
        k(h, 1);
        store(h, par_seen);
        k(h, 0);
        finish(h, module, r.par_probe);
    }
    // par_begin(chunks, keeps) -> whether the workers can run at the same time. If so, the slots and the memory are divided.
    // With `keeps` the program gets an eighth of both, for its copies of what the first chunk's results hold. After those it
    // has the part of that chunk too, and so on.
    {
        var h = H { parameters: 2, locals: 2, .. };
        let first = temp(h);
        let part = temp(h);
        let slots = temp(h);
        let slot_part = temp(h);
        gget(h, r.par_active);
        gget(h, r.par_host);
        k(h, 2);
        op(h, wasm::OP_i32_eq);
        op(h, wasm::OP_i32_or);
        leaveIf(h, 1);
        gget(h, r.par_host);
        op(h, wasm::OP_i32_eqz);
        open(h, wasm::OP_if_);
        k(h, 2);
        gset(h, r.par_host);
        k(h, 0);
        gset(h, r.par_touched);
        k(h, 0);
        k(h, 0);
        store(h, par_seen);
        let packet: u32[6] = [wasm::tableSlot(module, r.par_probe), 1, 1, 0, 0, 0];
        for word, at in packet {
            k(h, 0);
            k(h, word);
            store(h, par_probe_packet + (at as u32) * 4);
        }
        k(h, par_probe_packet);
        call(h, dispatch);
        gget(h, r.par_touched);
        op(h, wasm::OP_i32_or);
        shared(h, par_seen);
        op(h, wasm::OP_i32_eqz);
        op(h, wasm::OP_i32_or);
        leaveIf(h, 1);
        // No worker can grow the memory. Pages that nothing touches cost nothing.
        k(h, layout.total);
        gget(h, r.page_top);
        op(h, wasm::OP_i32_sub);
        k(h, 16);
        op(h, wasm::OP_i32_shr_u);
        memoryGrow(h);
        k(h, 0xffffffff);
        op(h, wasm::OP_i32_eq);
        leaveIf(h, 1);
        k(h, layout.total);
        gset(h, r.page_top);
        k(h, 1);
        gset(h, r.par_host);
        op(h, wasm::OP_end);
        // The memory.
        let mem_top = layout.total & 0xffffffc0;
        gget(h, r.arena_top);
        k(h, 63);
        op(h, wasm::OP_i32_add);
        k(h, 0xffffffc0);
        op(h, wasm::OP_i32_and);
        tee(h, first);
        k(h, mem_top);
        op(h, wasm::OP_i32_ge_u);
        leaveIf(h, 1);
        k(h, 0);
        get(h, 1);
        op(h, wasm::OP_i32_ne);
        open(h, wasm::OP_if_);
        k(h, mem_top);
        get(h, first);
        op(h, wasm::OP_i32_sub);
        k(h, 3);
        op(h, wasm::OP_i32_shr_u);
        k(h, 0xffffffc0);
        op(h, wasm::OP_i32_and);
        get(h, first);
        op(h, wasm::OP_i32_add);
        set(h, first);
        op(h, wasm::OP_end);
        k(h, mem_top);
        get(h, first);
        op(h, wasm::OP_i32_sub);
        get(h, 0);
        op(h, wasm::OP_i32_div_u);
        k(h, 0xffffffc0);
        op(h, wasm::OP_i32_and);
        tee(h, part);
        k(h, par_least_memory);
        op(h, wasm::OP_i32_lt_u);
        leaveIf(h, 1);
        anchorParts(h, mem_top, first, part);
        // The slots. A part starts with a block of its own.
        let slot_top = layout.persistent_split & block_mask;
        gget(h, r.owner_top);
        k(h, owner_block_bytes - 1);
        op(h, wasm::OP_i32_add);
        k(h, block_mask);
        op(h, wasm::OP_i32_and);
        tee(h, slots);
        k(h, slot_top);
        op(h, wasm::OP_i32_ge_u);
        leaveIf(h, 1);
        get(h, 1);
        open(h, wasm::OP_if_);
        k(h, slot_top);
        get(h, slots);
        op(h, wasm::OP_i32_sub);
        k(h, 3);
        op(h, wasm::OP_i32_shr_u);
        k(h, block_mask);
        op(h, wasm::OP_i32_and);
        get(h, slots);
        op(h, wasm::OP_i32_add);
        set(h, slots);
        op(h, wasm::OP_end);
        k(h, slot_top);
        get(h, slots);
        op(h, wasm::OP_i32_sub);
        get(h, 0);
        op(h, wasm::OP_i32_div_u);
        k(h, block_mask);
        op(h, wasm::OP_i32_and);
        tee(h, slot_part);
        op(h, wasm::OP_i32_eqz);
        leaveIf(h, 1);
        anchorParts(h, slot_top, slots, slot_part);
        share(h, par_chunks, 0);
        k(h, 0);
        k(h, 0);
        store(h, par_closed);
        share(h, par_memory, first);
        share(h, par_memory_bytes, part);
        share(h, par_slots, slots);
        share(h, par_slot_bytes, slot_part);
        k(h, par_tops);
        k(h, 0xff);
        k(h, par_most_chunks * 4);
        memoryFill(h);
        get(h, first);
        gset(h, r.arena_end);
        if r.answer != 0 {
            get(h, first);
            gget(h, r.answer_clean_end);
            get(h, first);
            gget(h, r.answer_clean_end);
            op(h, wasm::OP_i32_lt_u);
            op(h, wasm::OP_select);
            gset(h, r.answer_clean_end);
        }
        get(h, slots);
        gset(h, r.owner_end);
        k(h, 1);
        gset(h, r.par_open);
        k(h, 1);
        finish(h, module, r.par_begin);
    }
    // par_enter(chunk) -> whether the worker has a part of its own, which starts empty.
    {
        var h = H { parameters: 1, locals: 1, .. };
        let start = temp(h);
        gget(h, r.par_active);
        gget(h, r.par_open);
        op(h, wasm::OP_i32_eqz);
        op(h, wasm::OP_i32_or);
        leaveIf(h, 1);
        k(h, 1);
        gset(h, r.par_active);
        shared(h, par_slots);
        get(h, 0);
        shared(h, par_slot_bytes);
        op(h, wasm::OP_i32_mul);
        op(h, wasm::OP_i32_add);
        tee(h, start);
        gset(h, r.owner_top);
        get(h, start);
        shared(h, par_slot_bytes);
        op(h, wasm::OP_i32_add);
        gset(h, r.owner_end);
        if layout.flat_owners != 0 {
            k(h, 0);
            gset(h, r.owner_block_end);
        }
        shared(h, par_memory);
        get(h, 0);
        shared(h, par_memory_bytes);
        op(h, wasm::OP_i32_mul);
        op(h, wasm::OP_i32_add);
        tee(h, start);
        k(h, 0);
        k(h, 128);
        memoryFill(h);
        get(h, start);
        gset(h, r.free_lists);
        get(h, start);
        k(h, 128);
        op(h, wasm::OP_i32_add);
        gset(h, r.arena_top);
        get(h, start);
        shared(h, par_memory_bytes);
        op(h, wasm::OP_i32_add);
        gset(h, r.arena_end);
        for mark in [r.stack_head, r.stack_chunk, r.stack_pointer, r.stack_limit, r.stack_total, r.stack_live_bytes,
            r.stack_free_32k, r.stack_free_large, r.heap_top, r.heap_live_bytes] {
            k(h, 0);
            gset(h, mark);
        }
        k(h, 0xffffffff);
        gset(h, r.escape_min_slot);
        k(h, 1);
        finish(h, module, r.par_enter);
    }
    // par_leave(chunk): notes how many slots a worker used.
    {
        var h = H { parameters: 1, locals: 1, .. };
        topOf(h, 0);
        gget(h, r.owner_top);
        store(h, par_tops);
        finish(h, module, r.par_leave);
    }
    // par_close(until): gives back the parts of the chunks before that one, for the program to use. Every array in them is
    // closed.
    {
        var h = H { parameters: 1, locals: 1, .. };
        let chunk = temp(h);
        let slot = temp(h);
        let end = temp(h);
        let top = temp(h);
        let blk = temp(h);
        let entry = temp(h);
        let last = temp(h);
        shared(h, par_closed);
        set(h, chunk);
        open(h, wasm::OP_block);
        open(h, wasm::OP_loop);
        get(h, chunk);
        get(h, 0);
        op(h, wasm::OP_i32_ge_u);
        idx(h, wasm::OP_br_if, 1);
        shared(h, par_slots);
        get(h, chunk);
        shared(h, par_slot_bytes);
        op(h, wasm::OP_i32_mul);
        op(h, wasm::OP_i32_add);
        tee(h, slot);
        shared(h, par_slot_bytes);
        op(h, wasm::OP_i32_add);
        set(h, end);
        topOf(h, chunk);
        load(h, par_tops);
        set(h, top);
        // A worker uses the blocks of its part one after the other.
        open(h, wasm::OP_block);
        open(h, wasm::OP_loop);
        get(h, slot);
        get(h, end);
        op(h, wasm::OP_i32_ge_u);
        idx(h, wasm::OP_br_if, 1);
        if layout.flat_owners != 0 {
            get(h, slot);
            get(h, top);
            op(h, wasm::OP_i32_ge_u);
            idx(h, wasm::OP_br_if, 1);
        }
        emitOwnerDirAddr(h, slot, layout.owner_table);
        load(h, 0);
        tee(h, blk);
        op(h, wasm::OP_i32_eqz);
        idx(h, wasm::OP_br_if, 1);
        if layout.flat_owners == 0 {
            // The block is in the memory of the worker.
            get(h, blk);
            shared(h, par_memory);
            op(h, wasm::OP_i32_ge_u);
            open(h, wasm::OP_if_);
            emitOwnerDirAddr(h, slot, layout.owner_table);
            k(h, 0);
            store(h, 0);
            op(h, wasm::OP_else_);
        }
        get(h, blk);
        set(h, entry);
        get(h, blk);
        k(h, owner_block_bytes);
        get(h, top);
        get(h, slot);
        op(h, wasm::OP_i32_sub);
        tee(h, last);
        k(h, owner_block_bytes);
        get(h, last);
        op(h, wasm::OP_i32_lt_u);
        op(h, wasm::OP_select);
        k(h, 0);
        get(h, top);
        get(h, slot);
        op(h, wasm::OP_i32_gt_u);
        op(h, wasm::OP_select);
        op(h, wasm::OP_i32_add);
        set(h, last);
        open(h, wasm::OP_block);
        open(h, wasm::OP_loop);
        get(h, entry);
        get(h, last);
        op(h, wasm::OP_i32_ge_u);
        idx(h, wasm::OP_br_if, 1);
        get(h, entry);
        k(h, 0);
        store(h, entry_capacity);
        // 0 is only for a slot that was never open.
        get(h, entry);
        get(h, entry);
        load(h, entry_generation);
        k(h, 1);
        op(h, wasm::OP_i32_add);
        k(h, 1);
        get(h, entry);
        load(h, entry_generation);
        k(h, 0xffffffff);
        op(h, wasm::OP_i32_ne);
        op(h, wasm::OP_select);
        store(h, entry_generation);
        get(h, entry);
        k(h, entry_bytes);
        op(h, wasm::OP_i32_add);
        set(h, entry);
        idx(h, wasm::OP_br, 0);
        op(h, wasm::OP_end);
        op(h, wasm::OP_end);
        if layout.flat_owners == 0 { op(h, wasm::OP_end); }
        get(h, slot);
        k(h, owner_block_bytes);
        op(h, wasm::OP_i32_add);
        set(h, slot);
        idx(h, wasm::OP_br, 0);
        op(h, wasm::OP_end);
        op(h, wasm::OP_end);
        get(h, chunk);
        k(h, 1);
        op(h, wasm::OP_i32_add);
        set(h, chunk);
        idx(h, wasm::OP_br, 0);
        op(h, wasm::OP_end);
        op(h, wasm::OP_end);
        share(h, par_closed, 0);
        shared(h, par_memory);
        get(h, 0);
        shared(h, par_memory_bytes);
        op(h, wasm::OP_i32_mul);
        op(h, wasm::OP_i32_add);
        gset(h, r.arena_end);
        shared(h, par_slots);
        get(h, 0);
        shared(h, par_slot_bytes);
        op(h, wasm::OP_i32_mul);
        op(h, wasm::OP_i32_add);
        gset(h, r.owner_end);
        finish(h, module, r.par_close);
    }
    // par_end(): gives back every part, unless a worker calls it.
    {
        var h = H { parameters: 0, locals: 0, .. };
        gget(h, r.par_open);
        op(h, wasm::OP_i32_eqz);
        gget(h, r.par_active);
        op(h, wasm::OP_i32_or);
        leaveIf(h, 0);
        k(h, 0);
        gset(h, r.par_open);
        shared(h, par_chunks);
        call(h, r.par_close);
        k(h, layout.total);
        gset(h, r.arena_end);
        k(h, layout.persistent_split);
        gset(h, r.owner_end);
        finish(h, module, r.par_end);
    }
}

// Emits the globals and helpers. Call before any other function is added
// only if imports are already declared (imports precede functions).
fn emit(module: wasm::Module&, budgets: Budgets) -> Runtime {
    return emitWithOptions(module, budgets, false, false);
}
// `dispatch` is the import that runs the workers of a parallel spark.
fn emitWithOptions(module: wasm::Module&, budgets: Budgets, has_fork: bool, has_persistent_state: bool, dispatch: u32 = 0xffffffff, has_host_answers: bool = false) -> Runtime {
    let has_answers = has_host_answers && !wasm::singleShotEnabled();
    var layout = initWithFork(budgets, has_fork);
    // The room in front of large heap blocks is not part of the heap budget.
    if has_answers && !wasm::parallelStorage() { layout.total += budgets.heap / (answer_least_bytes / answer_room); }
    let i32t = wasm::VT_i32;
    var r = Runtime { layout: layout, has_fork: has_fork, has_persistent_state: has_persistent_state, parallel: wasm::parallelStorage(), .. };
    r.owner_top = wasm::addGlobal(module, i32t, true, first_slot);
    if layout.flat_owners != 0 { r.owner_block_end = wasm::addGlobal(module, i32t, true, 0); }
    r.persistent_bottom = wasm::addGlobal(module, i32t, true, layout.persistent_split);
    r.arena_top = wasm::addGlobal(module, i32t, true, arenaStart());
    r.page_top = wasm::addGlobal(module, i32t, true, initialPages(layout) * initial_page_bytes);
    r.stack_head = wasm::addGlobal(module, i32t, true, 0);
    r.stack_chunk = wasm::addGlobal(module, i32t, true, 0);
    r.stack_pointer = wasm::addGlobal(module, i32t, true, 0);
    r.stack_limit = wasm::addGlobal(module, i32t, true, 0);
    r.stack_total = wasm::addGlobal(module, i32t, true, 0);
    r.stack_live_bytes = wasm::addGlobal(module, i32t, true, 0);
    r.stack_free_32k = wasm::addGlobal(module, i32t, true, 0);
    r.stack_free_large = wasm::addGlobal(module, i32t, true, 0);
    r.heap_top = wasm::addGlobal(module, i32t, true, 0);
    r.heap_live_bytes = wasm::addGlobal(module, i32t, true, 0);
    r.persistent_top = wasm::addGlobal(module, i32t, true, 0);
    r.transport_base = wasm::addGlobal(module, i32t, true, 0);
    r.transport_cap = wasm::addGlobal(module, i32t, true, 0);
    r.transport_top = wasm::addGlobal(module, i32t, true, 0);
    r.effect_context = wasm::addGlobal(module, i32t, true, 0);
    if wasm::trustOwners() { r.invocations = wasm::addGlobal(module, i32t, true, 0); }
    r.escape_min_slot = wasm::addGlobal(module, i32t, true, 0xffffffff);
    r.persistent_free_head = wasm::addGlobal(module, i32t, true, 0);
    r.persistent_free_count = wasm::addGlobal(module, i32t, true, 0);
    if has_persistent_state {
        r.static_blocks_ptr = wasm::addGlobal(module, i32t, true, 0);
        r.static_blocks_len = wasm::addGlobal(module, i32t, true, 0);
        r.static_blocks_cap = wasm::addGlobal(module, i32t, true, 0);
    }
    if has_fork {
        r.fork_owner_mark = wasm::addGlobal(module, i32t, true, 0);
        r.fork_depth = wasm::addGlobal(module, i32t, true, 0);
        r.undo_base = wasm::addGlobal(module, i32t, true, 0);
        r.undo_end = wasm::addGlobal(module, i32t, true, 0);
        r.undo_sp = wasm::addGlobal(module, i32t, true, 0);
    }
    if r.parallel {
        r.arena_end = wasm::addGlobal(module, i32t, true, layout.total);
        r.owner_end = wasm::addGlobal(module, i32t, true, layout.persistent_split);
        r.free_lists = wasm::addGlobal(module, i32t, true, layout.free_lists);
        r.par_active = wasm::addGlobal(module, i32t, true, 0);
        r.par_open = wasm::addGlobal(module, i32t, true, 0);
        r.par_host = wasm::addGlobal(module, i32t, true, 0);
        r.par_touched = wasm::addGlobal(module, i32t, true, 0);
    }
    if has_answers {
        r.answer = wasm::addGlobal(module, i32t, true, 0);
        r.answer_cap = wasm::addGlobal(module, i32t, true, 0);
        r.answer_clean_end = wasm::addGlobal(module, i32t, true, 0xffffffff);
    }
    r.alloc_raw = helper(module, 1, 1);
    r.open = helper(module, 3, 2);
    r.open_persistent = helper(module, 3, 2);
    r.open_heap = helper(module, 2, 4);
    r.open_array = helper(module, 2, 3);
    r.open_filled = helper(module, 1, 2);
    r.create_empty = helper(module, 0, 2);
    r.detach_temp_slot = helper(module, 1, 0);
    r.take_array = helper(module, 3, 3);
    r.release = helper(module, 1, 0);
    r.check = helper(module, 2, 1);
    r.stack = helper(module, 1, 1);
    r.stack_slow = helper(module, 2, 1);
    r.rewind_stack = helper(module, 1, 0);
    r.rewind_stack_slow = helper(module, 1, 0);
    r.heap_alloc = helper(module, 1, 2);
    r.heap_free = helper(module, 2, 0);
    r.alloc_transport = helper(module, 1, 2);
    r.open_transport_pin = helper(module, 1, 4);
    r.free_transport = helper(module, 2, 0);
    r.alloc_persistent = helper(module, 1, 1);
    r.address = helper(module, 4, 1);
    r.length = helper(module, 2, 1);
    r.push = helper(module, 3, 1);
    r.pop = helper(module, 3, 1);
    r.truncate = helper(module, 3, 0);
    r.reserve = helper(module, 4, 0);
    r.create = helper(module, 3, 2);
    r.copy = helper(module, 4, 2);
    r.persist = helper(module, 4, 2);
    r.allocate = helper(module, 1, 1);
    r.reset = helper(module, 1, 1);
    r.packet_length = helper(module, 1, 1);
    r.compact_small_array = helper(module, 4, 2);
    if has_persistent_state {
        r.free_persistent = helper(module, 2, 0);
        r.ensure_persistent_slots = helper(module, 1, 0);
        r.is_stack_range = helper(module, 2, 1);
        r.record_static_block = helper(module, 3, 0);
        r.open_vec = helper(module, 1, 1);
        r.scratch_push = helper(module, 2, 1);
        r.open_hmap = helper(module, 0, 1);
        r.hmap_get = helper(module, 4, 2);
        r.hmap_put = helper(module, 5, 0);
    }
    if has_fork {
        r.undo_reserve = helper(module, 1, 0);
        r.undo_record = helper(module, 2, 0);
        r.undo_rewind = helper(module, 1, 0);
    }
    if has_answers { r.drop_answer = helper(module, 0, 0); }
    if r.parallel {
        r.par_begin = helper(module, 2, 1);
        r.par_close = helper(module, 1, 0);
        r.par_end = helper(module, 0, 0);
        r.par_enter = helper(module, 1, 1);
        r.par_leave = helper(module, 1, 0);
        r.par_probe = helper(module, 4, 1);
        r.par_run = helper(module, 1, 1);
        emitParallel(module, r, dispatch);
    }
    let ot = layout.owner_table;
    let stack_budget = layout.stack_end - layout.stack_base;
    let heap_budget = layout.heap_end - layout.heap_base;
    let persistent_budget = layout.persistent_end - layout.persistent_base;
    let transport_budget = layout.transport_end - layout.transport_base;
    var std_cap: u32 = stack_chunk_std;
    if stack_budget < stack_chunk_std + stack_header_bytes {
        if stack_budget > stack_header_bytes { std_cap = (stack_budget - stack_header_bytes) & 0xfffffff0; } else { std_cap = 0; }
    }

    // alloc_raw(bytes) -> 16-byte aligned address, growing Wasm pages on demand.
    // Sets Page-0 offset 640 (`arena_oom_flag`) before trapping on physical exhaustion.
    {
        var h = H { parameters: 1, locals: 1, .. };
        let address = temp(h);
        let next = temp(h);
        let need_pages = temp(h);
        let step_pages = temp(h);
        let old_pages = temp(h);
        gget(h, r.arena_top);
        k(h, 15);
        op(h, wasm::OP_i32_add);
        k(h, 0xfffffff0);
        op(h, wasm::OP_i32_and);
        tee(h, address);
        get(h, 0);
        op(h, wasm::OP_i32_add);
        tee(h, next);
        get(h, address);
        op(h, wasm::OP_i32_lt_u);
        get(h, next);
        emitArenaEnd(h, r);
        op(h, wasm::OP_i32_gt_u);
        op(h, wasm::OP_i32_or);
        trapOomIf(h, layout.arena_oom_offset);
        get(h, next);
        gget(h, r.page_top);
        op(h, wasm::OP_i32_gt_u);
        open(h, wasm::OP_if_);
        get(h, next);
        gget(h, r.page_top);
        op(h, wasm::OP_i32_sub);
        k(h, 65535);
        op(h, wasm::OP_i32_add);
        k(h, 16);
        op(h, wasm::OP_i32_shr_u);
        set(h, need_pages);
        // Growing costs a call to the system, so a large memory grows by a sixteenth of its size at least.
        gget(h, r.page_top);
        k(h, 20);
        op(h, wasm::OP_i32_shr_u);
        tee(h, step_pages);
        get(h, need_pages);
        get(h, step_pages);
        get(h, need_pages);
        op(h, wasm::OP_i32_gt_u);
        k(h, layout.total);
        gget(h, r.page_top);
        op(h, wasm::OP_i32_sub);
        k(h, 16);
        op(h, wasm::OP_i32_shr_u);
        get(h, step_pages);
        op(h, wasm::OP_i32_ge_u);
        op(h, wasm::OP_i32_and);
        op(h, wasm::OP_select);
        tee(h, step_pages);
        memoryGrow(h);
        tee(h, old_pages);
        k(h, 0xffffffff);
        op(h, wasm::OP_i32_eq);
        open(h, wasm::OP_if_);
        get(h, need_pages);
        tee(h, step_pages);
        memoryGrow(h);
        tee(h, old_pages);
        k(h, 0xffffffff);
        op(h, wasm::OP_i32_eq);
        trapOomIf(h, layout.arena_oom_offset);
        op(h, wasm::OP_end);
        get(h, old_pages);
        get(h, step_pages);
        op(h, wasm::OP_i32_add);
        k(h, 16);
        op(h, wasm::OP_i32_shl);
        gset(h, r.page_top);
        op(h, wasm::OP_end);
        get(h, next);
        gset(h, r.arena_top);
        get(h, address);
        finish(h, module, r.alloc_raw);
    }

    emitOpen(module, r, r.open, false);
    emitOpen(module, r, r.open_persistent, true);
    let single_shot = wasm::singleShotEnabled();

    // heap_free(address, size): decrement heap_live_bytes and push onto size class free list.
    if single_shot {
        var h = H { parameters: 2, locals: 2, .. };
        finish(h, module, r.heap_free);
    } else {
        var h = H { parameters: 2, locals: 2, .. };
        let head = temp(h);
        get(h, 1);
        op(h, wasm::OP_i32_eqz);
        open(h, wasm::OP_if_);
        op(h, wasm::OP_return_);
        op(h, wasm::OP_end);
        gget(h, r.heap_live_bytes);
        get(h, 1);
        op(h, wasm::OP_i32_sub);
        gset(h, r.heap_live_bytes);
        k(h, 31);
        get(h, 1);
        op(h, wasm::OP_i32_clz);
        op(h, wasm::OP_i32_sub);
        k(h, 4);
        op(h, wasm::OP_i32_mul);
        emitFreeList(h, r);
        set(h, head);
        get(h, 0);
        get(h, head);
        load(h, 0);
        store(h, 0);
        get(h, head);
        get(h, 0);
        store(h, 0);
        finish(h, module, r.heap_free);
    }

    // free_transport(address, size): push onto dedicated transport free list (never touches heap_live_bytes).
    {
        var h = H { parameters: 2, locals: 2, .. };
        let head = temp(h);
        get(h, 1);
        op(h, wasm::OP_i32_eqz);
        open(h, wasm::OP_if_);
        op(h, wasm::OP_return_);
        op(h, wasm::OP_end);
        k(h, 31);
        get(h, 1);
        op(h, wasm::OP_i32_clz);
        op(h, wasm::OP_i32_sub);
        k(h, 4);
        op(h, wasm::OP_i32_mul);
        k(h, layout.transport_free_lists);
        op(h, wasm::OP_i32_add);
        set(h, head);
        get(h, 0);
        get(h, head);
        load(h, 0);
        store(h, 0);
        get(h, head);
        get(h, 0);
        store(h, 0);
        finish(h, module, r.free_transport);
    }

    // alloc_transport(want) -> (address, size): dedicated power-of-two transport pool.
    {
        var h = H { parameters: 1, locals: 1, .. };
        let class = temp(h);
        let head = temp(h);
        let address = temp(h);
        let size = temp(h);
        get(h, 0);
        k(h, transport_budget);
        op(h, wasm::OP_i32_gt_u);
        trapIf(h);
        emitPow2Class(h, 0, class, size);
        get(h, class);
        k(h, 4);
        op(h, wasm::OP_i32_mul);
        k(h, layout.transport_free_lists);
        op(h, wasm::OP_i32_add);
        tee(h, head);
        load(h, 0);
        tee(h, address);
        open(h, wasm::OP_if_);
        get(h, head);
        get(h, address);
        load(h, 0);
        store(h, 0);
        op(h, wasm::OP_else_);
        get(h, size);
        call(h, r.alloc_raw);
        set(h, address);
        op(h, wasm::OP_end);
        get(h, address);
        get(h, size);
        finish(h, module, r.alloc_transport);
    }

    // open_transport_pin(want) -> (slot, gen, base, actual_cap): reserve temp slot FIRST,
    // then allocate from transport pool, tagging slot with static_pool_flag | live_flag.
    {
        var h = H { parameters: 1, locals: 1, .. };
        let slot = temp(h);
        let gen = temp(h);
        let base = temp(h);
        let size = temp(h);
        let blk = temp(h);
        let entry = temp(h);
        let dir = temp(h);
        // A free slot has no capacity, so that it needs none until the allocation succeeds.
        emitTempSlot(h, r, slot, dir, blk);
        set(h, entry);
        emitFirstGeneration(h, entry, gen);
        get(h, 0);
        call(h, r.alloc_transport);
        set(h, size);
        set(h, base);
        get(h, entry);
        get(h, base);
        store(h, entry_base);
        get(h, entry);
        k(h, 0);
        store(h, entry_length);
        get(h, entry);
        get(h, size);
        k(h, state_static);
        op(h, wasm::OP_i32_or);
        store(h, entry_capacity);
        get(h, slot);
        get(h, gen);
        get(h, base);
        get(h, size);
        finish(h, module, r.open_transport_pin);
    }

    // open_heap(bytes, length) -> (slot, gen, base, actual_cap): reserve temp slot FIRST,
    // then allocate from rt.heap, writing state_heap.
    {
        var h = H { parameters: 2, locals: 2, .. };
        let slot = temp(h);
        let gen = temp(h);
        let base = temp(h);
        let size = temp(h);
        let blk = temp(h);
        let entry = temp(h);
        let dir = temp(h);
        emitTempSlot(h, r, slot, dir, blk);
        set(h, entry);
        emitFirstGeneration(h, entry, gen);
        // Write entry_length before heap_alloc so param 1 does not stay live across the call.
        get(h, entry);
        get(h, 1);
        store(h, entry_length);
        get(h, 0);
        call(h, r.heap_alloc);
        set(h, size);
        set(h, base);
        get(h, entry);
        get(h, base);
        store(h, entry_base);
        get(h, entry);
        get(h, size);
        k(h, state_heap);
        op(h, wasm::OP_i32_or);
        store(h, entry_capacity);
        get(h, slot);
        get(h, gen);
        get(h, base);
        get(h, size);
        finish(h, module, r.open_heap);
    }

    // open_array(bytes, length) -> (slot, gen, base): reserve temp slot FIRST, try exact-size
    // stack allocation (O(1) bump + O(1) rewind), and automatically spill to rt.heap when
    // logical or physical stack budget cannot fit `bytes` (freed automatically by rt.release).
    if single_shot {
        var h = H { parameters: 2, locals: 2, .. };
        let base = temp(h);
        get(h, 0);
        op(h, wasm::OP_i32_eqz);
        open(h, wasm::OP_if_);
        k(h, 16);
        set(h, base);
        op(h, wasm::OP_else_);
        get(h, 0);
        call(h, r.alloc_raw);
        set(h, base);
        op(h, wasm::OP_end);
        get(h, base);
        get(h, 1);
        get(h, 0);
        k(h, state_stack);
        op(h, wasm::OP_i32_or);
        call(h, r.open);
        get(h, base);
        finish(h, module, r.open_array);
    } else {
        var h = H { parameters: 2, locals: 2, .. };
        let slot = temp(h);
        let gen = temp(h);
        let base = temp(h);
        let cap_word = temp(h);
        let need = temp(h);
        let next_live = temp(h);
        let blk = temp(h);
        let entry = temp(h);
        let dir = temp(h);
        emitTempSlot(h, r, slot, dir, blk);
        set(h, entry);
        emitFirstGeneration(h, entry, gen);
        // Write entry_length before the fast/slow branch so param 1 dies early.
        get(h, entry);
        get(h, 1);
        store(h, entry_length);
        // The chunk ends at a multiple of 16 bytes and is within the budget, so that what fits still fits when it is rounded up.
        get(h, 0);
        gget(h, r.stack_limit);
        gget(h, r.stack_pointer);
        tee(h, base);
        op(h, wasm::OP_i32_sub);
        op(h, wasm::OP_i32_le_u);
        open(h, wasm::OP_if_);
        // Write entry fields before rounding so entry and bytes die early and the
        // fast path returns bare without spilling to callee-saved registers.
        get(h, entry);
        get(h, base);
        store(h, entry_base);
        get(h, entry);
        get(h, 0);
        k(h, state_stack);
        op(h, wasm::OP_i32_or);
        store(h, entry_capacity);
        get(h, 0);
        k(h, 15);
        op(h, wasm::OP_i32_add);
        k(h, 0xfffffff0);
        op(h, wasm::OP_i32_and);
        tee(h, need);
        get(h, base);
        op(h, wasm::OP_i32_add);
        gset(h, r.stack_pointer);
        gget(h, r.stack_live_bytes);
        get(h, need);
        op(h, wasm::OP_i32_add);
        gset(h, r.stack_live_bytes);
        get(h, slot);
        get(h, gen);
        get(h, base);
        op(h, wasm::OP_return_);
        op(h, wasm::OP_end);
        k(h, 0);
        set(h, base);
        get(h, 0);
        k(h, 15);
        op(h, wasm::OP_i32_add);
        k(h, 0xfffffff0);
        op(h, wasm::OP_i32_and);
        tee(h, need);
        get(h, 0);
        op(h, wasm::OP_i32_ge_u);
        gget(h, r.stack_live_bytes);
        get(h, need);
        op(h, wasm::OP_i32_add);
        tee(h, next_live);
        gget(h, r.stack_live_bytes);
        op(h, wasm::OP_i32_ge_u);
        op(h, wasm::OP_i32_and);
        get(h, next_live);
        k(h, stack_budget);
        op(h, wasm::OP_i32_le_u);
        op(h, wasm::OP_i32_and);
        open(h, wasm::OP_if_);
        get(h, need);
        k(h, 1);
        call(h, r.stack_slow);
        set(h, base);
        op(h, wasm::OP_end);
        get(h, base);
        open(h, wasm::OP_if_);
        get(h, 0);
        k(h, state_stack);
        op(h, wasm::OP_i32_or);
        set(h, cap_word);
        op(h, wasm::OP_else_);
        get(h, 0);
        call(h, r.heap_alloc);
        k(h, state_heap);
        op(h, wasm::OP_i32_or);
        set(h, cap_word);
        set(h, base);
        op(h, wasm::OP_end);
        get(h, entry);
        get(h, base);
        store(h, entry_base);
        get(h, entry);
        get(h, cap_word);
        store(h, entry_capacity);
        get(h, slot);
        get(h, gen);
        get(h, base);
        finish(h, module, r.open_array);
    }

    // open_filled(bytes) -> (slot, gen): an empty array that is about to be filled, and that a heap block of the next
    // power of two would fit badly. It takes its exact size of the stack when doing so genuinely saves physical memory:
    // aligned size packs >= 2 rows per standard chunk or exceeds the power-of-two large-chunk ceiling, waste is at least
    // both 1/8 of the row and 256 bytes, and at least half of the stack budget stays free.
    if single_shot {
        var h = H { parameters: 1, locals: 1, .. };
        get(h, 0);
        k(h, max_heap_block);
        op(h, wasm::OP_i32_le_u);
        open(h, wasm::OP_if_);
        get(h, 0);
        k(h, 0);
        call(h, r.open_array);
        op(h, wasm::OP_drop);
        op(h, wasm::OP_return_);
        op(h, wasm::OP_end);
        get(h, 0);
        k(h, 0);
        call(h, r.open_heap);
        op(h, wasm::OP_drop);
        op(h, wasm::OP_drop);
        finish(h, module, r.open_filled);
    } else {
        var h = H { parameters: 1, locals: 1, .. };
        let class = temp(h);
        let size = temp(h);
        let aligned = temp(h);
        let waste = temp(h);
        var pow2_cap_limit: u32 = 16777216;
        if stack_budget / 4 < pow2_cap_limit { pow2_cap_limit = stack_budget / 4; }
        let half_stack: u32 = stack_budget / 2;
        get(h, 0);
        k(h, 15);
        op(h, wasm::OP_i32_add);
        k(h, 0xfffffff0);
        op(h, wasm::OP_i32_and);
        tee(h, aligned);
        get(h, 0);
        op(h, wasm::OP_i32_ge_u);
        get(h, 0);
        k(h, max_heap_block);
        op(h, wasm::OP_i32_le_u);
        op(h, wasm::OP_i32_and);
        get(h, aligned);
        k(h, half_stack);
        op(h, wasm::OP_i32_le_u);
        op(h, wasm::OP_i32_and);
        // Only stack-place where physical chunk allocation actually avoids power-of-two rounding.
        get(h, aligned);
        k(h, std_cap / 2);
        op(h, wasm::OP_i32_le_u);
        get(h, aligned);
        k(h, pow2_cap_limit);
        op(h, wasm::OP_i32_gt_u);
        op(h, wasm::OP_i32_or);
        op(h, wasm::OP_i32_and);
        open(h, wasm::OP_if_);
        emitPow2Class(h, 0, class, size);
        get(h, size);
        get(h, aligned);
        op(h, wasm::OP_i32_gt_u);
        open(h, wasm::OP_if_);
        get(h, size);
        get(h, aligned);
        op(h, wasm::OP_i32_sub);
        tee(h, waste);
        get(h, aligned);
        k(h, 3);
        op(h, wasm::OP_i32_shr_u);
        op(h, wasm::OP_i32_gt_u);
        get(h, waste);
        k(h, 256);
        op(h, wasm::OP_i32_ge_u);
        op(h, wasm::OP_i32_and);
        gget(h, r.stack_live_bytes);
        k(h, half_stack);
        get(h, aligned);
        op(h, wasm::OP_i32_sub);
        op(h, wasm::OP_i32_le_u);
        op(h, wasm::OP_i32_and);
        open(h, wasm::OP_if_);
        get(h, 0);
        k(h, 0);
        call(h, r.open_array);
        op(h, wasm::OP_drop);
        op(h, wasm::OP_return_);
        op(h, wasm::OP_end);
        op(h, wasm::OP_end);
        op(h, wasm::OP_end);
        get(h, 0);
        k(h, 0);
        call(h, r.open_heap);
        op(h, wasm::OP_drop);
        op(h, wasm::OP_drop);
        finish(h, module, r.open_filled);
    }

    // create_empty() -> (slot, gen): an array without elements, which gets its storage when it grows.
    {
        var h = H { parameters: 0, locals: 0, .. };
        let slot = temp(h);
        let gen = temp(h);
        let blk = temp(h);
        let entry = temp(h);
        let dir = temp(h);
        emitTempSlot(h, r, slot, dir, blk);
        set(h, entry);
        emitFirstGeneration(h, entry, gen);
        get(h, entry);
        k(h, 16);
        store(h, entry_base);
        get(h, entry);
        k(h, 0);
        store(h, entry_length);
        get(h, entry);
        k(h, state_stack);
        store(h, entry_capacity);
        get(h, slot);
        get(h, gen);
        finish(h, module, r.create_empty);
    }

    // detach_temp_slot(slot): zero base/length/capacity so release(1) does not free transferred backing.
    {
        var h = H { parameters: 1, locals: 1, .. };
        let blk = temp(h);
        let entry = temp(h);
        emitOwner(h, layout, 0, blk);
        tee(h, entry);
        k(h, 0);
        store(h, entry_base);
        get(h, entry);
        k(h, 0);
        store(h, entry_length);
        get(h, entry);
        k(h, 0);
        store(h, entry_capacity);
        finish(h, module, r.detach_temp_slot);
    }

    // take_array(slot, owner_mark, stride) -> (base, length, capacity): takes the storage of a plain array out of what a
    // release to the mark frees, so that `open` can give it an owner again. Bytes on the stack go to the heap.
    // The capacity is 0 for an array that is older than the mark.
    {
        var h = H { parameters: 3, locals: 3, .. };
        let blk = temp(h);
        let entry = temp(h);
        let base = temp(h);
        let length = temp(h);
        let capacity = temp(h);
        let bytes = temp(h);
        let address = temp(h);
        get(h, 0);
        get(h, 1);
        op(h, wasm::OP_i32_sub);
        k(h, layout.persistent_split);
        get(h, 1);
        op(h, wasm::OP_i32_sub);
        op(h, wasm::OP_i32_ge_u);
        open(h, wasm::OP_if_);
        k(h, 0);
        k(h, 0);
        k(h, 0);
        op(h, wasm::OP_return_);
        op(h, wasm::OP_end);
        emitOwner(h, layout, 0, blk);
        tee(h, entry);
        load(h, entry_base);
        set(h, base);
        get(h, entry);
        load(h, entry_length);
        set(h, length);
        get(h, entry);
        load(h, entry_capacity);
        tee(h, capacity);
        k(h, flag_mask);
        op(h, wasm::OP_i32_and);
        k(h, state_stack);
        op(h, wasm::OP_i32_eq);
        open(h, wasm::OP_if_);
        get(h, length);
        open(h, wasm::OP_if_);
        get(h, length);
        get(h, 2);
        op(h, wasm::OP_i32_mul);
        tee(h, bytes);
        call(h, r.heap_alloc);
        k(h, state_heap);
        op(h, wasm::OP_i32_or);
        set(h, capacity);
        tee(h, address);
        get(h, base);
        get(h, bytes);
        memoryCopy(h);
        get(h, address);
        set(h, base);
        op(h, wasm::OP_else_);
        k(h, 16);
        set(h, base);
        k(h, state_stack);
        set(h, capacity);
        op(h, wasm::OP_end);
        op(h, wasm::OP_else_);
        get(h, entry);
        k(h, 0);
        store(h, entry_capacity);
        op(h, wasm::OP_end);
        get(h, base);
        get(h, length);
        get(h, capacity);
        finish(h, module, r.take_array);
    }
    emitSmallArrayCompaction(module, r, std_cap);

    // release(mark): every temp owner opened above mark is invalidated and its backing freed.
    // The capacity of a free slot is 0, so that nothing is freed twice if an allocation fails.
    {
        var h = H { parameters: 1, locals: 1, .. };
        let flat_trust = layout.flat_owners != 0 && wasm::trustOwners();
        let slot = temp(h);
        let blk = if flat_trust { 0 } else { temp(h) };
        let entry = if flat_trust { 0 } else { temp(h) };
        let capacity = temp(h);
        let next_gen = if flat_trust { 0 } else { temp(h) };
        gget(h, r.owner_top);
        tee(h, slot);
        get(h, 0);
        op(h, wasm::OP_i32_le_u);
        open(h, wasm::OP_if_);
        op(h, wasm::OP_return_);
        op(h, wasm::OP_end);
        if layout.flat_owners != 0 && !flat_trust {
            emitFlatOwner(h, layout, slot);
            set(h, entry);
        }
        open(h, wasm::OP_loop);
        get(h, slot);
        k(h, entry_bytes);
        op(h, wasm::OP_i32_sub);
        if flat_trust {
            tee(h, slot);
            load(h, layout.flat_owners + entry_capacity);
            set(h, capacity);
            get(h, slot);
            k(h, 0);
            store(h, layout.flat_owners + entry_capacity);
        } else {
            set(h, slot);
            if layout.flat_owners != 0 {
                get(h, entry);
                k(h, entry_bytes);
                op(h, wasm::OP_i32_sub);
                tee(h, entry);
            } else {
                emitOwner(h, layout, slot, blk);
                tee(h, entry);
            }
            if !wasm::trustOwners() {
                load(h, entry_generation);
                k(h, 1);
                op(h, wasm::OP_i32_add);
                tee(h, next_gen);
                op(h, wasm::OP_i32_eqz);
                get(h, next_gen);
                op(h, wasm::OP_i32_add);
                set(h, next_gen);
                get(h, entry);
                get(h, next_gen);
                store(h, entry_generation);
                get(h, entry);
            }
            load(h, entry_capacity);
            set(h, capacity);
            get(h, entry);
            k(h, 0);
            store(h, entry_capacity);
        }
        // Bit 30 (`state_static`) is set iff the owner holds heap (11) or transport (01) backing.
        get(h, capacity);
        k(h, state_static);
        op(h, wasm::OP_i32_and);
        open(h, wasm::OP_if_);
        get(h, slot);
        gset(h, r.owner_top);
        get(h, capacity);
        k(h, state_heap);
        op(h, wasm::OP_i32_ge_u);
        open(h, wasm::OP_if_);
        if flat_trust {
            get(h, slot);
            load(h, layout.flat_owners + entry_base);
        } else {
            get(h, entry);
            load(h, entry_base);
        }
        get(h, capacity);
        k(h, capacity_mask);
        op(h, wasm::OP_i32_and);
        call(h, r.heap_free);
        op(h, wasm::OP_else_);
        if flat_trust {
            get(h, slot);
            load(h, layout.flat_owners + entry_base);
        } else {
            get(h, entry);
            load(h, entry_base);
        }
        get(h, capacity);
        k(h, capacity_mask);
        op(h, wasm::OP_i32_and);
        call(h, r.free_transport);
        op(h, wasm::OP_end);
        op(h, wasm::OP_end);
        get(h, slot);
        get(h, 0);
        op(h, wasm::OP_i32_gt_u);
        idx(h, wasm::OP_br_if, 0);
        op(h, wasm::OP_end);
        get(h, slot);
        gset(h, r.owner_top);
        finish(h, module, r.release);
    }

    // check(slot, generation) -> entry
    {
        var h = H { parameters: 2, locals: 2, .. };
        emitCheck(h, r);
        finish(h, module, r.check);
    }

    // stack_slow(need, allow_fail) -> address: active-only order-independent canonical-cap free lists.
    // Caller (`rt.stack` or `rt.open_array`) has already checked logical `stack_live_bytes + need <= stack_budget`.
    // When `allow_fail != 0`, returns 0 instead of trapping on physical exhaustion so `open_array` can spill to heap.
    {
        var h = H { parameters: 2, locals: 2, .. };
        let want_cap = temp(h);
        let tmp_class = temp(h);
        let cur = temp(h);
        let prev_free = temp(h);
        let chunk_bytes = temp(h);
        let tail = temp(h);
        let result = temp(h);
        let limit = temp(h);
        var pow2_cap_limit: u32 = 16777216;
        if stack_budget / 4 < pow2_cap_limit { pow2_cap_limit = stack_budget / 4; }
        // Canonical want_cap = std_cap (need <= std_cap), next_pow2(need) (std_cap < need <= pow2_cap_limit), else need.
        get(h, 0);
        k(h, std_cap);
        op(h, wasm::OP_i32_le_u);
        open(h, wasm::OP_if_);
        k(h, std_cap);
        set(h, want_cap);
        gget(h, r.stack_free_32k);
        tee(h, cur);
        open(h, wasm::OP_if_);
        get(h, cur);
        load(h, 4);
        gset(h, r.stack_free_32k);
        op(h, wasm::OP_end);
        op(h, wasm::OP_else_);
        get(h, 0);
        k(h, pow2_cap_limit);
        op(h, wasm::OP_i32_le_u);
        open(h, wasm::OP_if_);
        emitPow2Class(h, 0, tmp_class, want_cap);
        op(h, wasm::OP_else_);
        get(h, 0);
        set(h, want_cap);
        op(h, wasm::OP_end);
        let best = temp(h);
        let best_prev = temp(h);
        let best_cap = temp(h);
        let cur_cap = temp(h);
        k(h, 0);
        set(h, prev_free);
        k(h, 0);
        set(h, best);
        k(h, 0);
        set(h, best_prev);
        k(h, 0xffffffff);
        set(h, best_cap);
        gget(h, r.stack_free_large);
        set(h, cur);
        open(h, wasm::OP_block);
        open(h, wasm::OP_loop);
        get(h, cur);
        op(h, wasm::OP_i32_eqz);
        idx(h, wasm::OP_br_if, 1);
        get(h, cur);
        load(h, 12);
        tee(h, cur_cap);
        get(h, want_cap);
        op(h, wasm::OP_i32_eq);
        open(h, wasm::OP_if_);
        get(h, cur);
        set(h, best);
        get(h, prev_free);
        set(h, best_prev);
        idx(h, wasm::OP_br, 2);
        op(h, wasm::OP_end);
        // Best-fit reuse of a slightly larger chunk (want_cap < cap <= want_cap * 4)
        // prevents e.g. 40M -> 20M -> 10M allocations from growing separate Wasm pages.
        get(h, cur_cap);
        get(h, want_cap);
        op(h, wasm::OP_i32_gt_u);
        get(h, cur_cap);
        k(h, 2);
        op(h, wasm::OP_i32_shr_u);
        get(h, want_cap);
        op(h, wasm::OP_i32_le_u);
        op(h, wasm::OP_i32_and);
        get(h, cur_cap);
        get(h, best_cap);
        op(h, wasm::OP_i32_lt_u);
        op(h, wasm::OP_i32_and);
        open(h, wasm::OP_if_);
        get(h, cur);
        set(h, best);
        get(h, prev_free);
        set(h, best_prev);
        get(h, cur_cap);
        set(h, best_cap);
        op(h, wasm::OP_end);
        get(h, cur);
        set(h, prev_free);
        get(h, cur);
        load(h, 4);
        set(h, cur);
        idx(h, wasm::OP_br, 0);
        op(h, wasm::OP_end);
        op(h, wasm::OP_end);
        get(h, best);
        tee(h, cur);
        open(h, wasm::OP_if_);
        get(h, best_prev);
        open(h, wasm::OP_if_);
        get(h, best_prev);
        get(h, cur);
        load(h, 4);
        store(h, 4);
        op(h, wasm::OP_else_);
        get(h, cur);
        load(h, 4);
        gset(h, r.stack_free_large);
        op(h, wasm::OP_end);
        op(h, wasm::OP_end);
        op(h, wasm::OP_end);
        // Miss: carve a new canonical-cap chunk (`want_cap + 32` bytes), marking offset 640 on physical ceiling.
        get(h, cur);
        op(h, wasm::OP_i32_eqz);
        open(h, wasm::OP_if_);
        get(h, want_cap);
        k(h, stack_header_bytes);
        op(h, wasm::OP_i32_add);
        tee(h, chunk_bytes);
        get(h, want_cap);
        op(h, wasm::OP_i32_lt_u);
        gget(h, r.stack_total);
        get(h, chunk_bytes);
        op(h, wasm::OP_i32_add);
        gget(h, r.stack_total);
        op(h, wasm::OP_i32_lt_u);
        op(h, wasm::OP_i32_or);
        gget(h, r.stack_total);
        get(h, chunk_bytes);
        op(h, wasm::OP_i32_add);
        k(h, stack_budget);
        op(h, wasm::OP_i32_gt_u);
        op(h, wasm::OP_i32_or);
        open(h, wasm::OP_if_);
        get(h, 1);
        open(h, wasm::OP_if_);
        k(h, 0);
        op(h, wasm::OP_return_);
        op(h, wasm::OP_end);
        k(h, layout.arena_oom_offset);
        k(h, 1);
        store(h, 0);
        op(h, wasm::OP_unreachable_);
        op(h, wasm::OP_end);
        get(h, chunk_bytes);
        call(h, r.alloc_raw);
        set(h, cur);
        gget(h, r.stack_total);
        get(h, chunk_bytes);
        op(h, wasm::OP_i32_add);
        gset(h, r.stack_total);
        get(h, cur);
        get(h, want_cap);
        store(h, 12);
        op(h, wasm::OP_end);
        // Append `cur` to tail of active-only chain and save outgoing chunk's used_end.
        gget(h, r.stack_chunk);
        tee(h, tail);
        open(h, wasm::OP_if_);
        get(h, tail);
        gget(h, r.stack_pointer);
        store(h, 16);
        get(h, tail);
        get(h, cur);
        store(h, 4);
        op(h, wasm::OP_else_);
        get(h, cur);
        gset(h, r.stack_head);
        op(h, wasm::OP_end);
        get(h, cur);
        get(h, tail);
        store(h, 0);
        get(h, cur);
        k(h, 0);
        store(h, 4);
        get(h, cur);
        k(h, stack_header_bytes);
        op(h, wasm::OP_i32_add);
        tee(h, result);
        get(h, cur);
        get(h, result);
        store(h, 16);
        op(h, wasm::OP_drop);
        // Effective active limit: `result + std_cap` for standard chunks, `result + need` for large chunks.
        get(h, result);
        k(h, std_cap);
        get(h, 0);
        get(h, 0);
        k(h, std_cap);
        op(h, wasm::OP_i32_le_u);
        op(h, wasm::OP_select);
        op(h, wasm::OP_i32_add);
        tee(h, limit);
        gset(h, r.stack_limit);
        get(h, cur);
        get(h, limit);
        store(h, 8);
        get(h, cur);
        gset(h, r.stack_chunk);
        get(h, result);
        get(h, 0);
        op(h, wasm::OP_i32_add);
        gset(h, r.stack_pointer);
        gget(h, r.stack_live_bytes);
        get(h, 0);
        op(h, wasm::OP_i32_add);
        gset(h, r.stack_live_bytes);
        get(h, result);
        finish(h, module, r.stack_slow);
    }

    // stack(bytes) -> address, 16-byte aligned; checks logical stack_live_bytes FIRST.
    if single_shot {
        var h = H { parameters: 1, locals: 1, .. };
        get(h, 0);
        op(h, wasm::OP_i32_eqz);
        open(h, wasm::OP_if_);
        k(h, 16);
        op(h, wasm::OP_return_);
        op(h, wasm::OP_end);
        get(h, 0);
        call(h, r.alloc_raw);
        finish(h, module, r.stack);
    } else {
        var h = H { parameters: 1, locals: 1, .. };
        let need = temp(h);
        let next_live = temp(h);
        let address = temp(h);
        get(h, 0);
        op(h, wasm::OP_i32_eqz);
        open(h, wasm::OP_if_);
        k(h, 16);
        op(h, wasm::OP_return_);
        op(h, wasm::OP_end);
        // As in open_array, what fits in the chunk is within the budget.
        get(h, 0);
        gget(h, r.stack_limit);
        gget(h, r.stack_pointer);
        tee(h, address);
        op(h, wasm::OP_i32_sub);
        op(h, wasm::OP_i32_le_u);
        open(h, wasm::OP_if_);
        get(h, 0);
        k(h, 15);
        op(h, wasm::OP_i32_add);
        k(h, 0xfffffff0);
        op(h, wasm::OP_i32_and);
        tee(h, need);
        get(h, address);
        op(h, wasm::OP_i32_add);
        gset(h, r.stack_pointer);
        gget(h, r.stack_live_bytes);
        get(h, need);
        op(h, wasm::OP_i32_add);
        gset(h, r.stack_live_bytes);
        get(h, address);
        op(h, wasm::OP_return_);
        op(h, wasm::OP_end);
        get(h, 0);
        k(h, 15);
        op(h, wasm::OP_i32_add);
        k(h, 0xfffffff0);
        op(h, wasm::OP_i32_and);
        tee(h, need);
        get(h, 0);
        op(h, wasm::OP_i32_lt_u);
        gget(h, r.stack_live_bytes);
        get(h, need);
        op(h, wasm::OP_i32_add);
        tee(h, next_live);
        gget(h, r.stack_live_bytes);
        op(h, wasm::OP_i32_lt_u);
        op(h, wasm::OP_i32_or);
        get(h, next_live);
        k(h, stack_budget);
        op(h, wasm::OP_i32_gt_u);
        op(h, wasm::OP_i32_or);
        trapIf(h);
        get(h, need);
        k(h, 0);
        call(h, r.stack_slow);
        finish(h, module, r.stack);
    }

    // rewind_stack(mark): fast path in current active chunk; slow path unlinks unwound chunks.
    if single_shot {
        var h = H { parameters: 1, locals: 1, .. };
        finish(h, module, r.rewind_stack);
    } else {
        var h = H { parameters: 1, locals: 1, .. };
        // With no active chunk the pointer is zero. No unsigned mark
        // can be both at least stack_header_bytes and at most zero.
        get(h, 0);
        gget(h, r.stack_chunk);
        k(h, stack_header_bytes);
        op(h, wasm::OP_i32_add);
        op(h, wasm::OP_i32_ge_u);
        get(h, 0);
        gget(h, r.stack_pointer);
        op(h, wasm::OP_i32_le_u);
        op(h, wasm::OP_i32_and);
        open(h, wasm::OP_if_);
        gget(h, r.stack_live_bytes);
        gget(h, r.stack_pointer);
        get(h, 0);
        op(h, wasm::OP_i32_sub);
        op(h, wasm::OP_i32_sub);
        gset(h, r.stack_live_bytes);
        get(h, 0);
        gset(h, r.stack_pointer);
        op(h, wasm::OP_return_);
        op(h, wasm::OP_end);
        get(h, 0);
        call(h, r.rewind_stack_slow);
        finish(h, module, r.rewind_stack);
    }

    // rewind_stack_slow(mark): unlinks unwound chunks onto exact-cap free lists and maintains stack_live_bytes.
    {
        var h = H { parameters: 1, locals: 1, .. };
        let cur = temp(h);
        let prev = temp(h);
        let used = temp(h);
        let start = temp(h);
        get(h, 0);
        op(h, wasm::OP_i32_eqz);
        open(h, wasm::OP_if_);
        gget(h, r.stack_chunk);
        set(h, cur);
        open(h, wasm::OP_block);
        open(h, wasm::OP_loop);
        get(h, cur);
        op(h, wasm::OP_i32_eqz);
        idx(h, wasm::OP_br_if, 1);
        get(h, cur);
        load(h, 0);
        set(h, prev);
        emitPushStackFree(h, r, cur, std_cap);
        get(h, prev);
        set(h, cur);
        idx(h, wasm::OP_br, 0);
        op(h, wasm::OP_end);
        op(h, wasm::OP_end);
        k(h, 0);
        gset(h, r.stack_head);
        k(h, 0);
        gset(h, r.stack_chunk);
        k(h, 0);
        gset(h, r.stack_pointer);
        k(h, 0);
        gset(h, r.stack_limit);
        k(h, 0);
        gset(h, r.stack_live_bytes);
        op(h, wasm::OP_return_);
        op(h, wasm::OP_end);
        gget(h, r.stack_chunk);
        set(h, cur);
        gget(h, r.stack_pointer);
        set(h, used);
        open(h, wasm::OP_block);
        open(h, wasm::OP_loop);
        get(h, cur);
        op(h, wasm::OP_i32_eqz);
        open(h, wasm::OP_if_);
        k(h, 0);
        gset(h, r.stack_head);
        k(h, 0);
        gset(h, r.stack_chunk);
        k(h, 0);
        gset(h, r.stack_pointer);
        k(h, 0);
        gset(h, r.stack_limit);
        k(h, 0);
        gset(h, r.stack_live_bytes);
        idx(h, wasm::OP_br, 2);
        op(h, wasm::OP_end);
        get(h, cur);
        k(h, stack_header_bytes);
        op(h, wasm::OP_i32_add);
        set(h, start);
        get(h, 0);
        get(h, start);
        op(h, wasm::OP_i32_ge_u);
        get(h, 0);
        get(h, used);
        op(h, wasm::OP_i32_le_u);
        op(h, wasm::OP_i32_and);
        open(h, wasm::OP_if_);
        gget(h, r.stack_live_bytes);
        get(h, used);
        get(h, 0);
        op(h, wasm::OP_i32_sub);
        op(h, wasm::OP_i32_sub);
        gset(h, r.stack_live_bytes);
        get(h, cur);
        k(h, 0);
        store(h, 4);
        get(h, cur);
        gset(h, r.stack_chunk);
        get(h, cur);
        load(h, 8);
        gset(h, r.stack_limit);
        get(h, 0);
        gset(h, r.stack_pointer);
        idx(h, wasm::OP_br, 2);
        op(h, wasm::OP_end);
        gget(h, r.stack_live_bytes);
        get(h, used);
        get(h, start);
        op(h, wasm::OP_i32_sub);
        op(h, wasm::OP_i32_sub);
        gset(h, r.stack_live_bytes);
        get(h, cur);
        load(h, 0);
        set(h, prev);
        emitPushStackFree(h, r, cur, std_cap);
        get(h, prev);
        tee(h, cur);
        open(h, wasm::OP_if_);
        get(h, cur);
        load(h, 16);
        set(h, used);
        op(h, wasm::OP_end);
        idx(h, wasm::OP_br, 0);
        op(h, wasm::OP_end);
        op(h, wasm::OP_end);
        finish(h, module, r.rewind_stack_slow);
    }

    // heap_alloc(bytes) -> (address, size): power-of-two classes from 16 bytes.
    // Checks deterministic logical `heap_live_bytes + size <= heap_budget` FIRST;
    // sets Page-0 offset 640 on physical retained-free-list `heap_top` or `alloc_raw` OOM.
    if single_shot {
        var h = H { parameters: 1, locals: 1, .. };
        let class = temp(h);
        let size = temp(h);
        get(h, 0);
        k(h, max_heap_block);
        op(h, wasm::OP_i32_gt_u);
        trapIf(h);
        emitPow2Class(h, 0, class, size);
        get(h, size);
        call(h, r.alloc_raw);
        get(h, size);
        finish(h, module, r.heap_alloc);
    } else {
        var h = H { parameters: 1, locals: 1, .. };
        let class = temp(h);
        let address = temp(h);
        let size = temp(h);
        get(h, 0);
        k(h, if heap_budget < max_heap_block { heap_budget } else { max_heap_block });
        op(h, wasm::OP_i32_gt_u);
        trapIf(h);
        emitPow2Class(h, 0, class, size);
        get(h, class);
        k(h, 2);
        op(h, wasm::OP_i32_shl);
        if r.parallel { emitFreeList(h, r); }
        tee(h, class);
        load(h, if r.parallel { 0 } else { layout.free_lists });
        tee(h, address);
        open(h, wasm::OP_if_);
        // What is on a free list was within the budget before.
        get(h, class);
        get(h, address);
        load(h, 0);
        store(h, if r.parallel { 0 } else { layout.free_lists });
        op(h, wasm::OP_else_);
        // Logical heap budget check FIRST (history-independent, offset 640 == 0).
        emitOverBudget(h, r.heap_live_bytes, size, heap_budget);
        trapIf(h);
        emitOverBudget(h, r.heap_top, size, heap_budget);
        trapOomIf(h, layout.arena_oom_offset);
        if has_answers {
            let room = temp(h);
            get(h, size);
            k(h, answer_least_bytes);
            op(h, wasm::OP_i32_ge_u);
            k(h, 4);
            op(h, wasm::OP_i32_shl);
            tee(h, room);
            get(h, size);
            op(h, wasm::OP_i32_add);
            call(h, r.alloc_raw);
            get(h, room);
            op(h, wasm::OP_i32_add);
        } else {
            get(h, size);
            call(h, r.alloc_raw);
        }
        set(h, address);
        gget(h, r.heap_top);
        get(h, size);
        op(h, wasm::OP_i32_add);
        gset(h, r.heap_top);
        op(h, wasm::OP_end);
        gget(h, r.heap_live_bytes);
        get(h, size);
        op(h, wasm::OP_i32_add);
        gset(h, r.heap_live_bytes);
        get(h, address);
        get(h, size);
        finish(h, module, r.heap_alloc);
    }

    // alloc_persistent(bytes) -> address in persistent bump region (start-time static pools).
    {
        var h = H { parameters: 1, locals: 1, .. };
        let aligned = temp(h);
        let address = temp(h);
        get(h, 0);
        k(h, 15);
        op(h, wasm::OP_i32_add);
        k(h, 0xfffffff0);
        op(h, wasm::OP_i32_and);
        tee(h, aligned);
        get(h, 0);
        op(h, wasm::OP_i32_lt_u);
        gget(h, r.persistent_top);
        get(h, aligned);
        op(h, wasm::OP_i32_add);
        gget(h, r.persistent_top);
        op(h, wasm::OP_i32_lt_u);
        op(h, wasm::OP_i32_or);
        gget(h, r.persistent_top);
        get(h, aligned);
        op(h, wasm::OP_i32_add);
        k(h, persistent_budget);
        op(h, wasm::OP_i32_gt_u);
        op(h, wasm::OP_i32_or);
        trapIf(h);
        get(h, aligned);
        call(h, r.alloc_raw);
        set(h, address);
        gget(h, r.persistent_top);
        get(h, aligned);
        op(h, wasm::OP_i32_add);
        gset(h, r.persistent_top);
        get(h, address);
        finish(h, module, r.alloc_persistent);
    }

    // address(slot, generation, index, stride) -> element address
    {
        var h = H { parameters: 4, locals: 4, .. };
        let entry = temp(h);
        get(h, 0);
        get(h, 1);
        call(h, r.check);
        tee(h, entry);
        get(h, 2);
        get(h, entry);
        load(h, entry_length);
        op(h, wasm::OP_i32_ge_u);
        trapIf(h);
        load(h, entry_base);
        get(h, 2);
        get(h, 3);
        op(h, wasm::OP_i32_mul);
        op(h, wasm::OP_i32_add);
        finish(h, module, r.address);
    }

    // length(slot, generation)
    {
        var h = H { parameters: 2, locals: 2, .. };
        emitCheck(h, r);
        load(h, entry_length);
        finish(h, module, r.length);
    }

    // Cold out-of-line heap grow helper shared by `r.push` and `r.reserve`:
    // push_grow(slot, entry, need, length, stride, capacity).
    // Extends in place at `arena_top` only for large blocks (`old_cap >= 8 MiB`) when the
    // target size class free list is empty (preserving small/medium free-list reuse & zero drift).
    let push_grow = helper(module, 6, 0);
    r.push_grow = push_grow;
    {
        var h = H { parameters: 6, locals: 6, .. };
        let want = temp(h);
        let old_cap = temp(h);
        let ext_cls = temp(h);
        let size = temp(h);
        let ext_delta = temp(h);
        let fresh = temp(h);
        let dbl = temp(h);
        get(h, 5);
        k(h, capacity_mask);
        op(h, wasm::OP_i32_and);
        tee(h, old_cap);
        if !has_fork {
            // Most arrays start empty, and there is nothing to copy or to free then.
            op(h, wasm::OP_i32_eqz);
            open(h, wasm::OP_if_);
            get(h, 2);
            call(h, r.heap_alloc);
            set(h, size);
            set(h, fresh);
            get(h, 1);
            get(h, fresh);
            store(h, entry_base);
            get(h, 1);
            get(h, size);
            k(h, state_heap);
            op(h, wasm::OP_i32_or);
            store(h, entry_capacity);
            op(h, wasm::OP_return_);
            op(h, wasm::OP_end);
        } else {
            op(h, wasm::OP_drop);
        }
        // Stack-backed exact-sized arrays use 1.5x growth when spilling to the
        // power-of-two heap so a 2^k + 1 row lands in the next power-of-two class
        // rather than skipping two classes (4x). Heap blocks keep 2x growth.
        get(h, old_cap);
        get(h, old_cap);
        k(h, 1);
        op(h, wasm::OP_i32_shr_u);
        op(h, wasm::OP_i32_add);
        get(h, old_cap);
        k(h, 1);
        op(h, wasm::OP_i32_shl);
        get(h, 5);
        k(h, state_heap);
        op(h, wasm::OP_i32_lt_u);
        op(h, wasm::OP_select);
        tee(h, dbl);
        k(h, max_heap_block);
        get(h, dbl);
        k(h, max_heap_block);
        op(h, wasm::OP_i32_lt_u);
        op(h, wasm::OP_select);
        set(h, dbl);
        get(h, 2);
        get(h, dbl);
        get(h, 2);
        get(h, dbl);
        op(h, wasm::OP_i32_gt_u);
        op(h, wasm::OP_select);
        set(h, want);
        get(h, 5);
        k(h, state_heap);
        op(h, wasm::OP_i32_ge_u);
        get(h, old_cap);
        k(h, 8388608);
        op(h, wasm::OP_i32_ge_u);
        op(h, wasm::OP_i32_and);
        get(h, 1);
        load(h, entry_base);
        get(h, old_cap);
        op(h, wasm::OP_i32_add);
        gget(h, r.arena_top);
        op(h, wasm::OP_i32_eq);
        op(h, wasm::OP_i32_and);
        get(h, want);
        k(h, heap_budget);
        op(h, wasm::OP_i32_le_u);
        op(h, wasm::OP_i32_and);
        get(h, want);
        k(h, max_heap_block);
        op(h, wasm::OP_i32_le_u);
        op(h, wasm::OP_i32_and);
        if has_fork {
            emitMustUndo(h, r, 0);
            op(h, wasm::OP_i32_eqz);
            op(h, wasm::OP_i32_and);
        }
        open(h, wasm::OP_if_);
        emitPow2Class(h, want, ext_cls, size);
        get(h, size);
        get(h, old_cap);
        op(h, wasm::OP_i32_gt_u);
        get(h, ext_cls);
        k(h, 4);
        op(h, wasm::OP_i32_mul);
        emitFreeList(h, r);
        load(h, 0);
        op(h, wasm::OP_i32_eqz);
        op(h, wasm::OP_i32_and);
        open(h, wasm::OP_if_);
        // Deterministic logical budget check FIRST (identical to heap_alloc, offset 640 == 0).
        emitOverBudget(h, r.heap_live_bytes, size, heap_budget);
        trapIf(h);
        get(h, size);
        get(h, old_cap);
        op(h, wasm::OP_i32_sub);
        set(h, ext_delta);
        emitOverBudget(h, r.heap_top, ext_delta, heap_budget);
        trapOomIf(h, layout.arena_oom_offset);
        get(h, ext_delta);
        call(h, r.alloc_raw);
        op(h, wasm::OP_drop);
        gget(h, r.heap_top);
        get(h, ext_delta);
        op(h, wasm::OP_i32_add);
        gset(h, r.heap_top);
        gget(h, r.heap_live_bytes);
        get(h, ext_delta);
        op(h, wasm::OP_i32_add);
        gset(h, r.heap_live_bytes);
        get(h, 1);
        get(h, size);
        k(h, state_heap);
        op(h, wasm::OP_i32_or);
        store(h, entry_capacity);
        op(h, wasm::OP_return_);
        op(h, wasm::OP_end);
        op(h, wasm::OP_end);
        get(h, want);
        call(h, r.heap_alloc);
        set(h, size);
        set(h, fresh);
        if has_fork {
            emitMustUndo(h, r, 0);
            open(h, wasm::OP_if_);
            gget(h, r.undo_sp);
            get(h, fresh);
            store(h, 0);
            gget(h, r.undo_sp);
            get(h, size);
            k(h, 0x80000000);
            op(h, wasm::OP_i32_or);
            store(h, 4);
            gget(h, r.undo_sp);
            k(h, 8);
            op(h, wasm::OP_i32_add);
            gset(h, r.undo_sp);
            op(h, wasm::OP_end);
        }
        get(h, 3);
        open(h, wasm::OP_if_);
        get(h, fresh);
        get(h, 1);
        load(h, entry_base);
        get(h, 3);
        get(h, 4);
        op(h, wasm::OP_i32_mul);
        memoryCopy(h);
        op(h, wasm::OP_end);
        get(h, 5);
        k(h, state_heap);
        op(h, wasm::OP_i32_ge_u);
        get(h, old_cap);
        k(h, 0);
        op(h, wasm::OP_i32_ne);
        op(h, wasm::OP_i32_and);
        if has_fork {
            emitMustUndo(h, r, 0);
            op(h, wasm::OP_i32_eqz);
            op(h, wasm::OP_i32_and);
        }
        open(h, wasm::OP_if_);
        get(h, 1);
        load(h, entry_base);
        get(h, old_cap);
        call(h, r.heap_free);
        op(h, wasm::OP_end);
        get(h, 1);
        get(h, fresh);
        store(h, entry_base);
        get(h, 1);
        get(h, size);
        k(h, state_heap);
        op(h, wasm::OP_i32_or);
        store(h, entry_capacity);
        finish(h, module, push_grow);
    }

    // push(slot, generation, stride) -> address of the new last element.
    {
        var h = H { parameters: 3, locals: 3, .. };
        let entry = temp(h);
        let capacity = temp(h);
        let length = temp(h);
        let need = temp(h);
        emitCheck(h, r);
        tee(h, entry);
        load(h, entry_capacity);
        tee(h, capacity);
        k(h, mutable_flag);
        op(h, wasm::OP_i32_and);
        op(h, wasm::OP_i32_eqz);
        trapIf(h);
        if has_fork {
            emitMustUndo(h, r, 0);
            open(h, wasm::OP_if_);
            get(h, entry);
            k(h, 12);
            call(h, r.undo_record);
            op(h, wasm::OP_end);
        }
        get(h, entry);
        load(h, entry_length);
        k(h, 1);
        op(h, wasm::OP_i32_add);
        tee(h, length);
        get(h, 2);
        op(h, wasm::OP_i32_mul);
        tee(h, need);
        get(h, capacity);
        k(h, capacity_mask);
        op(h, wasm::OP_i32_and);
        op(h, wasm::OP_i32_le_u);
        open(h, wasm::OP_if_);
        // Fast path: fits in existing capacity; return directly without a second multiply
        // and with only volatile registers live.
        get(h, entry);
        get(h, length);
        store(h, entry_length);
        get(h, entry);
        load(h, entry_base);
        get(h, need);
        get(h, 2);
        op(h, wasm::OP_i32_sub);
        op(h, wasm::OP_i32_add);
        op(h, wasm::OP_return_);
        op(h, wasm::OP_end);
        if has_fork {
            emitMustUndo(h, r, 0);
            open(h, wasm::OP_if_);
            k(h, 32);
            call(h, r.undo_reserve);
            op(h, wasm::OP_end);
        }
        // push_grow only inspects slot when fork undo is enabled.
        if has_fork { get(h, 0); } else { k(h, 0); }
        get(h, entry);
        get(h, need);
        get(h, length);
        k(h, 1);
        op(h, wasm::OP_i32_sub);
        get(h, 2);
        get(h, capacity);
        call(h, push_grow);
        get(h, entry);
        get(h, length);
        store(h, entry_length);
        // Recompute the old byte offset on the cold grow path so `need` does not
        // stay live across `push_grow` and force a frame spill in the entry block.
        get(h, entry);
        load(h, entry_base);
        get(h, length);
        k(h, 1);
        op(h, wasm::OP_i32_sub);
        get(h, 2);
        op(h, wasm::OP_i32_mul);
        op(h, wasm::OP_i32_add);
        finish(h, module, r.push);
    }

    // pop(slot, generation, stride) -> address of the removed element.
    {
        var h = H { parameters: 3, locals: 3, .. };
        let entry = temp(h);
        let length = temp(h);
        emitCheck(h, r);
        tee(h, entry);
        load(h, entry_capacity);
        k(h, mutable_flag);
        op(h, wasm::OP_i32_and);
        op(h, wasm::OP_i32_eqz);
        trapIf(h);
        get(h, entry);
        load(h, entry_length);
        tee(h, length);
        op(h, wasm::OP_i32_eqz);
        trapIf(h);
        if has_fork {
            emitMustUndo(h, r, 0);
            open(h, wasm::OP_if_);
            get(h, entry);
            k(h, entry_length);
            op(h, wasm::OP_i32_add);
            k(h, 4);
            call(h, r.undo_record);
            op(h, wasm::OP_end);
        }
        get(h, entry);
        get(h, length);
        k(h, 1);
        op(h, wasm::OP_i32_sub);
        tee(h, length);
        store(h, entry_length);
        get(h, entry);
        load(h, entry_base);
        get(h, length);
        get(h, 2);
        op(h, wasm::OP_i32_mul);
        op(h, wasm::OP_i32_add);
        finish(h, module, r.pop);
    }

    // truncate(slot, generation, count)
    {
        var h = H { parameters: 3, locals: 3, .. };
        let entry = temp(h);
        get(h, 0);
        get(h, 1);
        call(h, r.check);
        tee(h, entry);
        load(h, entry_capacity);
        k(h, mutable_flag);
        op(h, wasm::OP_i32_and);
        op(h, wasm::OP_i32_eqz);
        trapIf(h);
        get(h, 2);
        get(h, entry);
        load(h, entry_length);
        op(h, wasm::OP_i32_gt_u);
        trapIf(h);
        if has_fork {
            emitMustUndo(h, r, 0);
            open(h, wasm::OP_if_);
            get(h, entry);
            k(h, entry_length);
            op(h, wasm::OP_i32_add);
            k(h, 4);
            call(h, r.undo_record);
            op(h, wasm::OP_end);
        }
        get(h, entry);
        get(h, 2);
        store(h, entry_length);
        finish(h, module, r.truncate);
    }

    // reserve(slot, generation, min_elements, stride): ensures heap-backed capacity >= min_elements * stride.
    {
        var h = H { parameters: 4, locals: 4, .. };
        let entry = temp(h);
        let capacity = temp(h);
        let need = temp(h);
        emitCheck(h, r);
        tee(h, entry);
        load(h, entry_capacity);
        tee(h, capacity);
        k(h, mutable_flag);
        op(h, wasm::OP_i32_and);
        op(h, wasm::OP_i32_eqz);
        trapIf(h);
        get(h, 2);
        k(h, max_elements);
        op(h, wasm::OP_i32_gt_u);
        trapIf(h);
        get(h, 2);
        op(h, wasm::OP_i64_extend_i32_u);
        get(h, 3);
        op(h, wasm::OP_i64_extend_i32_u);
        op(h, wasm::OP_i64_mul);
        op(h, wasm::OP_i64_const);
        wasm::sleb(h.code, capacity_mask);
        op(h, wasm::OP_i64_gt_u);
        trapIf(h);
        get(h, 2);
        get(h, 3);
        op(h, wasm::OP_i32_mul);
        tee(h, need);
        op(h, wasm::OP_i32_eqz);
        open(h, wasm::OP_if_);
        op(h, wasm::OP_return_);
        op(h, wasm::OP_end);
        get(h, capacity);
        k(h, state_heap);
        op(h, wasm::OP_i32_ge_u);
        get(h, need);
        get(h, capacity);
        k(h, capacity_mask);
        op(h, wasm::OP_i32_and);
        op(h, wasm::OP_i32_le_u);
        op(h, wasm::OP_i32_and);
        open(h, wasm::OP_if_);
        op(h, wasm::OP_return_);
        op(h, wasm::OP_end);
        if has_fork {
            emitMustUndo(h, r, 0);
            open(h, wasm::OP_if_);
            get(h, entry);
            k(h, 12);
            call(h, r.undo_record);
            k(h, 32);
            call(h, r.undo_reserve);
            op(h, wasm::OP_end);
        }
        // push_grow only inspects slot when fork undo is enabled.
        if has_fork { get(h, 0); } else { k(h, 0); }
        get(h, entry);
        get(h, need);
        get(h, entry);
        load(h, entry_length);
        get(h, 3);
        get(h, capacity);
        call(h, push_grow);
        finish(h, module, r.reserve);
    }

    // create(length, stride, growable) -> (slot, generation), zeroed, reserve-slot-first.
    // Non-growable creates try stack first and automatically spill to heap via r.open_array.
    {
        var h = H { parameters: 3, locals: 3, .. };
        let bytes = temp(h);
        let slot = temp(h);
        let gen = temp(h);
        let address = temp(h);
        let size = temp(h);
        get(h, 0);
        k(h, max_elements);
        op(h, wasm::OP_i32_gt_u);
        trapIf(h);
        // More bytes than `capacity_mask`, without a division.
        get(h, 0);
        op(h, wasm::OP_i64_extend_i32_u);
        get(h, 1);
        op(h, wasm::OP_i64_extend_i32_u);
        op(h, wasm::OP_i64_mul);
        op(h, wasm::OP_i64_const);
        wasm::sleb(h.code, 30);
        op(h, wasm::OP_i64_shr_u);
        op(h, wasm::OP_i32_wrap_i64);
        trapIf(h);
        get(h, 0);
        get(h, 1);
        op(h, wasm::OP_i32_mul);
        set(h, bytes);
        get(h, 2);
        open(h, wasm::OP_if_);
        get(h, bytes);
        get(h, 0);
        call(h, r.open_heap);
        set(h, size);
        set(h, address);
        set(h, gen);
        set(h, slot);
        op(h, wasm::OP_else_);
        get(h, bytes);
        get(h, 0);
        call(h, r.open_array);
        set(h, address);
        set(h, gen);
        set(h, slot);
        op(h, wasm::OP_end);
        get(h, address);
        k(h, 0);
        get(h, bytes);
        memoryFill(h);
        get(h, slot);
        get(h, gen);
        finish(h, module, r.create);
    }

    // copy(slot, generation, stride, growable) -> independent (slot, generation)
    {
        var h = H { parameters: 4, locals: 4, .. };
        let entry = temp(h);
        let slot = temp(h);
        let generation = temp(h);
        get(h, 0);
        get(h, 1);
        call(h, r.check);
        tee(h, entry);
        load(h, entry_length);
        get(h, 2);
        get(h, 3);
        call(h, r.create);
        set(h, generation);
        set(h, slot);
        get(h, slot);
        get(h, generation);
        call(h, r.check);
        load(h, entry_base);
        get(h, entry);
        load(h, entry_base);
        get(h, entry);
        load(h, entry_length);
        get(h, 2);
        op(h, wasm::OP_i32_mul);
        memoryCopy(h);
        get(h, slot);
        get(h, generation);
        finish(h, module, r.copy);
    }

    // persist(slot, generation, stride, mode) -> persistent copy, reserve-slot-first.
    // mode: 0 = non-growable mutable/not deeply immutable (live_flag),
    //       1 = growable on rt.heap (heap_flag | live_flag),
    //       2 = deeply-immutable static const pool (static_pool_flag | live_flag).
    {
        var h = H { parameters: 4, locals: 4, .. };
        let entry = temp(h);
        let length = temp(h);
        let bytes = temp(h);
        let p_slot = temp(h);
        let p_gen = temp(h);
        let address = temp(h);
        let size = temp(h);
        let blk = temp(h);
        let p_entry = temp(h);
        get(h, 0);
        get(h, 1);
        call(h, r.check);
        tee(h, entry);
        load(h, entry_length);
        tee(h, length);
        get(h, 2);
        op(h, wasm::OP_i32_mul);
        set(h, bytes);
        k(h, 0);
        k(h, 0);
        k(h, 0);
        call(h, r.open_persistent);
        set(h, p_gen);
        set(h, p_slot);
        get(h, 3);
        k(h, 1);
        op(h, wasm::OP_i32_eq);
        open(h, wasm::OP_if_);
        get(h, bytes);
        call(h, r.heap_alloc);
        set(h, size);
        set(h, address);
        get(h, size);
        k(h, state_heap);
        op(h, wasm::OP_i32_or);
        set(h, size);
        op(h, wasm::OP_else_);
        get(h, bytes);
        call(h, r.alloc_persistent);
        set(h, address);
        get(h, 3);
        k(h, 2);
        op(h, wasm::OP_i32_eq);
        open(h, wasm::OP_if_);
        get(h, bytes);
        k(h, state_static);
        op(h, wasm::OP_i32_or);
        set(h, size);
        op(h, wasm::OP_else_);
        get(h, bytes);
        k(h, state_stack);
        op(h, wasm::OP_i32_or);
        set(h, size);
        op(h, wasm::OP_end);
        op(h, wasm::OP_end);
        get(h, address);
        get(h, entry);
        load(h, entry_base);
        get(h, bytes);
        memoryCopy(h);
        emitOwner(h, layout, p_slot, blk);
        tee(h, p_entry);
        get(h, address);
        store(h, entry_base);
        get(h, p_entry);
        get(h, length);
        store(h, entry_length);
        get(h, p_entry);
        get(h, size);
        store(h, entry_capacity);
        get(h, p_slot);
        get(h, p_gen);
        finish(h, module, r.persist);
    }

    // Host transport: allocate(bytes) -> zeroed packet address; grows via dedicated transport pool
    // preserving callback `used != 0` prefix bytes when growing without an intervening reset.
    {
        var h = H { parameters: 1, locals: 1, .. };
        let address = temp(h);
        let used = temp(h);
        let need = temp(h);
        let new_base = temp(h);
        let new_cap = temp(h);
        let want = temp(h);
        let old_pages = temp(h);
        let old_end = temp(h);
        let clear = temp(h);
        let old_bytes = temp(h);
        let class = temp(h);
        get(h, 0);
        op(h, wasm::OP_i32_eqz);
        get(h, 0);
        k(h, 3);
        op(h, wasm::OP_i32_and);
        op(h, wasm::OP_i32_or);
        trapIf(h);
        gget(h, r.transport_top);
        gget(h, r.transport_base);
        op(h, wasm::OP_i32_sub);
        set(h, used);
        get(h, 0);
        k(h, transport_budget);
        get(h, used);
        op(h, wasm::OP_i32_sub);
        op(h, wasm::OP_i32_gt_u);
        trapIf(h);
        if has_answers { emitAnswerBlock(h, r, heap_budget); }
        get(h, 0);
        set(h, clear);
        get(h, used);
        get(h, 0);
        op(h, wasm::OP_i32_add);
        tee(h, need);
        gget(h, r.transport_cap);
        op(h, wasm::OP_i32_gt_u);
        open(h, wasm::OP_if_);
        // Leave room on the first native page for the owner records of small packets.
        var default_init: u32 = 1024;
        if default_init > transport_budget { default_init = transport_budget; }
        get(h, need);
        k(h, default_init);
        get(h, need);
        k(h, default_init);
        op(h, wasm::OP_i32_gt_u);
        op(h, wasm::OP_select);
        set(h, want);
        memorySize(h);
        set(h, old_pages);
        emitPow2Class(h, want, class, new_cap);
        // The last physical allocation can grow without moving its live
        // prefix or keeping the old capacity on a free list. A free bank of
        // the wanted size goes first: a small reply bank at the end would
        // otherwise grow by a new large bank on every call.
        gget(h, r.transport_base);
        gget(h, r.transport_cap);
        op(h, wasm::OP_i32_add);
        gget(h, r.arena_top);
        op(h, wasm::OP_i32_eq);
        gget(h, r.transport_cap);
        k(h, 0);
        op(h, wasm::OP_i32_ne);
        op(h, wasm::OP_i32_and);
        get(h, class);
        k(h, 4);
        op(h, wasm::OP_i32_mul);
        k(h, layout.transport_free_lists);
        op(h, wasm::OP_i32_add);
        load(h, 0);
        op(h, wasm::OP_i32_eqz);
        op(h, wasm::OP_i32_and);
        open(h, wasm::OP_if_);
        get(h, new_cap);
        gget(h, r.transport_cap);
        op(h, wasm::OP_i32_sub);
        call(h, r.alloc_raw);
        op(h, wasm::OP_drop);
        gget(h, r.transport_base);
        set(h, new_base);
        op(h, wasm::OP_else_);
        get(h, want);
        call(h, r.alloc_transport);
        set(h, new_cap);
        set(h, new_base);
        gget(h, r.transport_cap);
        open(h, wasm::OP_if_);
        get(h, used);
        open(h, wasm::OP_if_);
        get(h, new_base);
        gget(h, r.transport_base);
        get(h, used);
        memoryCopy(h);
        op(h, wasm::OP_end);
        gget(h, r.transport_base);
        gget(h, r.transport_cap);
        call(h, r.free_transport);
        op(h, wasm::OP_end);
        op(h, wasm::OP_end);
        get(h, new_base);
        gset(h, r.transport_base);
        get(h, new_cap);
        gset(h, r.transport_cap);
        get(h, new_base);
        get(h, used);
        op(h, wasm::OP_i32_add);
        gset(h, r.transport_top);
        // The new Wasm pages are already zero. Only clear the request's
        // intersection with the pages that were accessible before growth.
        memorySize(h);
        get(h, old_pages);
        op(h, wasm::OP_i32_gt_u);
        open(h, wasm::OP_if_);
        get(h, old_pages);
        k(h, 16);
        op(h, wasm::OP_i32_shl);
        tee(h, old_end);
        gget(h, r.transport_top);
        op(h, wasm::OP_i32_gt_u);
        open(h, wasm::OP_if_);
        get(h, old_end);
        gget(h, r.transport_top);
        op(h, wasm::OP_i32_sub);
        set(h, old_bytes);
        get(h, old_bytes);
        get(h, 0);
        get(h, old_bytes);
        get(h, 0);
        op(h, wasm::OP_i32_lt_u);
        op(h, wasm::OP_select);
        set(h, clear);
        op(h, wasm::OP_else_);
        k(h, 0);
        set(h, clear);
        op(h, wasm::OP_end);
        op(h, wasm::OP_end);
        op(h, wasm::OP_end);
        gget(h, r.transport_top);
        tee(h, address);
        k(h, 0);
        get(h, clear);
        memoryFill(h);
        get(h, address);
        get(h, 0);
        op(h, wasm::OP_i32_add);
        gset(h, r.transport_top);
        get(h, address);
        finish(h, module, r.allocate);
    }

    // drop_answer(): free what the host wrote but did not return, and expect no answer.
    if has_answers {
        var h = H { .. };
        gget(h, r.answer);
        k(h, 1);
        op(h, wasm::OP_i32_gt_u);
        open(h, wasm::OP_if_);
        gget(h, r.answer);
        gget(h, r.answer_cap);
        call(h, r.heap_free);
        op(h, wasm::OP_end);
        k(h, 0);
        gset(h, r.answer);
        finish(h, module, r.drop_answer);
        wasm::setName(module, r.drop_answer, "runtime.drop_answer");
    }

    // reset(ignored) -> 0: clear the trap markers and rewind the active transport bank.
    // Host packets are gone at reset. Keep the reservation for subsequent sizes.
    {
        var h = H { parameters: 1, locals: 1, .. };
        k(h, layout.arena_oom_offset);
        k(h, 0);
        store(h, 0);
        k(h, layout.trap_site_offset);
        k(h, 0);
        store(h, 0);
        gget(h, r.transport_base);
        gset(h, r.transport_top);
        if r.parallel {
            // A worker may have failed.
            k(h, 0);
            gset(h, r.par_active);
            call(h, r.par_end);
        }
        // A host call may have failed.
        if has_answers { call(h, r.drop_answer); }
        k(h, 0);
        finish(h, module, r.reset);
    }

    // packet_length(address): checked word count of a host packet bounded by exact `transport_top`.
    {
        var h = H { parameters: 1, locals: 1, .. };
        let end = temp(h);
        let length = temp(h);
        gget(h, r.transport_cap);
        op(h, wasm::OP_i32_eqz);
        trapIf(h);
        gget(h, r.transport_top);
        set(h, end);
        get(h, end);
        k(h, 4);
        op(h, wasm::OP_i32_lt_u);
        get(h, 0);
        gget(h, r.transport_base);
        op(h, wasm::OP_i32_lt_u);
        op(h, wasm::OP_i32_or);
        get(h, 0);
        k(h, 3);
        op(h, wasm::OP_i32_and);
        op(h, wasm::OP_i32_or);
        get(h, 0);
        get(h, end);
        k(h, 4);
        op(h, wasm::OP_i32_sub);
        op(h, wasm::OP_i32_gt_u);
        op(h, wasm::OP_i32_or);
        trapIf(h);
        get(h, 0);
        load(h, 0);
        tee(h, length);
        get(h, end);
        get(h, 0);
        op(h, wasm::OP_i32_sub);
        k(h, 4);
        op(h, wasm::OP_i32_sub);
        k(h, 2);
        op(h, wasm::OP_i32_shr_u);
        op(h, wasm::OP_i32_gt_u);
        trapIf(h);
        get(h, length);
        finish(h, module, r.packet_length);
    }

    if has_persistent_state {
        // free_persistent(slot, gen): free heap backing if any, clear entry, bump gen;
        // permanently retire slot if next_gen wraps to 0.
        {
            var h = H { parameters: 2, locals: 2, .. };
            let entry = temp(h);
            let cap = temp(h);
            let base = temp(h);
            let next_gen = temp(h);
            get(h, 0);
            k(h, layout.persistent_split);
            op(h, wasm::OP_i32_lt_u);
            trapIf(h);
            // Freeing an entry twice would damage the free lists, and this runs rarely.
            emitCheck(h, r, true);
            tee(h, entry);
            load(h, entry_capacity);
            tee(h, cap);
            k(h, mutable_flag);
            op(h, wasm::OP_i32_and);
            op(h, wasm::OP_i32_eqz);
            trapIf(h);
            get(h, entry);
            load(h, entry_base);
            set(h, base);
            get(h, entry);
            k(h, 0);
            store(h, entry_base);
            get(h, entry);
            k(h, 0);
            store(h, entry_length);
            get(h, entry);
            k(h, 0);
            store(h, entry_capacity);
            get(h, cap);
            k(h, state_heap);
            op(h, wasm::OP_i32_ge_u);
            open(h, wasm::OP_if_);
            get(h, base);
            get(h, cap);
            k(h, capacity_mask);
            op(h, wasm::OP_i32_and);
            call(h, r.heap_free);
            op(h, wasm::OP_end);
            get(h, 1);
            k(h, 1);
            op(h, wasm::OP_i32_add);
            tee(h, next_gen);
            get(h, entry);
            get(h, next_gen);
            store(h, entry_generation);
            open(h, wasm::OP_if_);
            get(h, entry);
            gget(h, r.persistent_free_head);
            store(h, entry_base);
            get(h, 0);
            gset(h, r.persistent_free_head);
            gget(h, r.persistent_free_count);
            k(h, 1);
            op(h, wasm::OP_i32_add);
            gset(h, r.persistent_free_count);
            op(h, wasm::OP_end);
            finish(h, module, r.free_persistent);
        }

        // ensure_persistent_slots(needed): pre-allocate owner directory blocks so Phase 2 commit is trap-free.
        {
            var h = H { parameters: 1, locals: 1, .. };
            let fresh = temp(h);
            let end_slot = temp(h);
            let block_idx = temp(h);
            let last_block = temp(h);
            let dir = temp(h);
            get(h, 0);
            gget(h, r.persistent_free_count);
            op(h, wasm::OP_i32_le_u);
            open(h, wasm::OP_if_);
            op(h, wasm::OP_return_);
            op(h, wasm::OP_end);
            get(h, 0);
            gget(h, r.persistent_free_count);
            op(h, wasm::OP_i32_sub);
            k(h, entry_bytes);
            op(h, wasm::OP_i32_mul);
            set(h, fresh);
            gget(h, r.persistent_bottom);
            get(h, fresh);
            op(h, wasm::OP_i32_add);
            tee(h, end_slot);
            gget(h, r.persistent_bottom);
            op(h, wasm::OP_i32_lt_u);
            get(h, end_slot);
            k(h, layout.owner_capacity);
            op(h, wasm::OP_i32_gt_u);
            op(h, wasm::OP_i32_or);
            trapIf(h);
            gget(h, r.persistent_bottom);
            k(h, owner_block_shift);
            op(h, wasm::OP_i32_shr_u);
            set(h, block_idx);
            get(h, end_slot);
            k(h, entry_bytes);
            op(h, wasm::OP_i32_sub);
            k(h, owner_block_shift);
            op(h, wasm::OP_i32_shr_u);
            set(h, last_block);
            open(h, wasm::OP_block);
            open(h, wasm::OP_loop);
            get(h, block_idx);
            get(h, last_block);
            op(h, wasm::OP_i32_gt_u);
            idx(h, wasm::OP_br_if, 1);
            get(h, block_idx);
            k(h, 2);
            op(h, wasm::OP_i32_shl);
            k(h, ot);
            op(h, wasm::OP_i32_add);
            tee(h, dir);
            load(h, 0);
            op(h, wasm::OP_i32_eqz);
            open(h, wasm::OP_if_);
            get(h, dir);
            get(h, block_idx);
            emitNewOwnerBlock(h, r);
            store(h, 0);
            op(h, wasm::OP_end);
            get(h, block_idx);
            k(h, 1);
            op(h, wasm::OP_i32_add);
            set(h, block_idx);
            idx(h, wasm::OP_br, 0);
            op(h, wasm::OP_end);
            op(h, wasm::OP_end);
            finish(h, module, r.ensure_persistent_slots);
        }

        // is_stack_range(ptr, logical_bytes) -> 1 if [ptr, ptr + logical_bytes) lies inside active stack chunks.
        {
            var h = H { parameters: 2, locals: 2, .. };
            let end = temp(h);
            let cur = temp(h);
            let used = temp(h);
            gget(h, r.stack_chunk);
            tee(h, cur);
            op(h, wasm::OP_i32_eqz);
            open(h, wasm::OP_if_);
            k(h, 0);
            op(h, wasm::OP_return_);
            op(h, wasm::OP_end);
            get(h, 0);
            get(h, 1);
            op(h, wasm::OP_i32_add);
            tee(h, end);
            get(h, 0);
            op(h, wasm::OP_i32_lt_u);
            open(h, wasm::OP_if_);
            k(h, 0);
            op(h, wasm::OP_return_);
            op(h, wasm::OP_end);
            gget(h, r.stack_pointer);
            set(h, used);
            open(h, wasm::OP_block);
            open(h, wasm::OP_loop);
            get(h, cur);
            op(h, wasm::OP_i32_eqz);
            idx(h, wasm::OP_br_if, 1);
            get(h, 0);
            get(h, cur);
            k(h, stack_header_bytes);
            op(h, wasm::OP_i32_add);
            op(h, wasm::OP_i32_ge_u);
            get(h, end);
            get(h, used);
            op(h, wasm::OP_i32_le_u);
            op(h, wasm::OP_i32_and);
            open(h, wasm::OP_if_);
            k(h, 1);
            op(h, wasm::OP_return_);
            op(h, wasm::OP_end);
            get(h, cur);
            load(h, 0);
            tee(h, cur);
            open(h, wasm::OP_if_);
            get(h, cur);
            load(h, 16);
            set(h, used);
            op(h, wasm::OP_end);
            idx(h, wasm::OP_br, 0);
            op(h, wasm::OP_end);
            op(h, wasm::OP_end);
            k(h, 0);
            finish(h, module, r.is_stack_range);
        }

        // record_static_block(addr, logical_bytes, ty_id): appends 3-word entry at Wasm start.
        {
            var h = H { parameters: 3, locals: 3, .. };
            let new_cap = temp(h);
            let new_ptr = temp(h);
            let dst = temp(h);
            gget(h, r.static_blocks_len);
            gget(h, r.static_blocks_cap);
            op(h, wasm::OP_i32_ge_u);
            open(h, wasm::OP_if_);
            gget(h, r.static_blocks_cap);
            open(h, wasm::OP_if_);
            gget(h, r.static_blocks_cap);
            k(h, 1);
            op(h, wasm::OP_i32_shl);
            set(h, new_cap);
            op(h, wasm::OP_else_);
            k(h, 16);
            set(h, new_cap);
            op(h, wasm::OP_end);
            get(h, new_cap);
            k(h, 12);
            op(h, wasm::OP_i32_mul);
            call(h, r.alloc_raw);
            set(h, new_ptr);
            gget(h, r.static_blocks_len);
            open(h, wasm::OP_if_);
            get(h, new_ptr);
            gget(h, r.static_blocks_ptr);
            gget(h, r.static_blocks_len);
            k(h, 12);
            op(h, wasm::OP_i32_mul);
            memoryCopy(h);
            op(h, wasm::OP_end);
            get(h, new_ptr);
            gset(h, r.static_blocks_ptr);
            get(h, new_cap);
            gset(h, r.static_blocks_cap);
            op(h, wasm::OP_end);
            gget(h, r.static_blocks_ptr);
            gget(h, r.static_blocks_len);
            k(h, 12);
            op(h, wasm::OP_i32_mul);
            op(h, wasm::OP_i32_add);
            tee(h, dst);
            get(h, 0);
            store(h, 0);
            get(h, dst);
            get(h, 1);
            store(h, 4);
            get(h, dst);
            get(h, 2);
            store(h, 8);
            gget(h, r.static_blocks_len);
            k(h, 1);
            op(h, wasm::OP_i32_add);
            gset(h, r.static_blocks_len);
            finish(h, module, r.record_static_block);
        }

        // open_vec(init_bytes) -> slot: opens a temp heap-backed scratch vector (len = 0).
        {
            var h = H { parameters: 1, locals: 1, .. };
            let slot = temp(h);
            get(h, 0);
            k(h, 0);
            call(h, r.open_heap);
            op(h, wasm::OP_drop);
            op(h, wasm::OP_drop);
            op(h, wasm::OP_drop);
            set(h, slot);
            get(h, slot);
            finish(h, module, r.open_vec);
        }

        // scratch_push(slot, elem_bytes) -> dst_addr: appends 1 element of `elem_bytes` to temp heap vector.
        {
            var h = H { parameters: 2, locals: 2, .. };
            let blk = temp(h);
            let entry = temp(h);
            let len = temp(h);
            let cap = temp(h);
            let need = temp(h);
            let dbl = temp(h);
            let new_base = temp(h);
            let new_cap = temp(h);
            let old_base = temp(h);
            emitOwner(h, layout, 0, blk);
            tee(h, entry);
            load(h, entry_length);
            set(h, len);
            get(h, entry);
            load(h, entry_capacity);
            k(h, capacity_mask);
            op(h, wasm::OP_i32_and);
            set(h, cap);
            get(h, len);
            k(h, 1);
            op(h, wasm::OP_i32_add);
            get(h, 1);
            op(h, wasm::OP_i32_mul);
            tee(h, need);
            get(h, cap);
            op(h, wasm::OP_i32_gt_u);
            open(h, wasm::OP_if_);
            get(h, cap);
            k(h, 1);
            op(h, wasm::OP_i32_shl);
            set(h, dbl);
            get(h, need);
            get(h, dbl);
            get(h, need);
            get(h, dbl);
            op(h, wasm::OP_i32_gt_u);
            op(h, wasm::OP_select);
            call(h, r.heap_alloc);
            set(h, new_cap);
            set(h, new_base);
            get(h, entry);
            load(h, entry_base);
            set(h, old_base);
            get(h, new_base);
            get(h, old_base);
            get(h, len);
            get(h, 1);
            op(h, wasm::OP_i32_mul);
            memoryCopy(h);
            get(h, old_base);
            get(h, cap);
            call(h, r.heap_free);
            get(h, entry);
            get(h, new_base);
            store(h, entry_base);
            get(h, entry);
            get(h, new_cap);
            k(h, state_heap);
            op(h, wasm::OP_i32_or);
            store(h, entry_capacity);
            op(h, wasm::OP_end);
            get(h, entry);
            get(h, len);
            k(h, 1);
            op(h, wasm::OP_i32_add);
            store(h, entry_length);
            get(h, entry);
            load(h, entry_base);
            get(h, len);
            get(h, 1);
            op(h, wasm::OP_i32_mul);
            op(h, wasm::OP_i32_add);
            finish(h, module, r.scratch_push);
        }

        // open_hmap() -> slot: opens a 16-bucket (256-byte) zeroed open-addressed hash table on rt.heap.
        {
            var h = H { parameters: 0, locals: 0, .. };
            let slot = temp(h);
            let base = temp(h);
            k(h, 256);
            k(h, 0);
            call(h, r.open_heap);
            op(h, wasm::OP_drop);
            set(h, base);
            op(h, wasm::OP_drop);
            set(h, slot);
            get(h, base);
            k(h, 0);
            k(h, 256);
            memoryFill(h);
            get(h, slot);
            finish(h, module, r.open_hmap);
        }

        // hmap_get(map_slot, k0, k1, k2) -> (val, found): O(1) lookup (k0 != 0 invariant).
        {
            var h = H { parameters: 4, locals: 4, .. };
            let blk = temp(h);
            let entry = temp(h);
            let base = temp(h);
            let mask = temp(h);
            let idx_loc = temp(h);
            let cell = temp(h);
            let ck0 = temp(h);
            emitOwner(h, layout, 0, blk);
            tee(h, entry);
            load(h, entry_base);
            set(h, base);
            get(h, entry);
            load(h, entry_capacity);
            k(h, capacity_mask);
            op(h, wasm::OP_i32_and);
            k(h, 4);
            op(h, wasm::OP_i32_shr_u);
            k(h, 1);
            op(h, wasm::OP_i32_sub);
            set(h, mask);
            get(h, 1);
            k(h, 0x9e3779b1);
            op(h, wasm::OP_i32_mul);
            get(h, 2);
            k(h, 0x85ebca77);
            op(h, wasm::OP_i32_mul);
            op(h, wasm::OP_i32_xor);
            get(h, 3);
            k(h, 0xc2b2ae3d);
            op(h, wasm::OP_i32_mul);
            op(h, wasm::OP_i32_xor);
            get(h, mask);
            op(h, wasm::OP_i32_and);
            set(h, idx_loc);
            open(h, wasm::OP_block);
            open(h, wasm::OP_loop);
            get(h, base);
            get(h, idx_loc);
            k(h, 4);
            op(h, wasm::OP_i32_shl);
            op(h, wasm::OP_i32_add);
            tee(h, cell);
            load(h, 0);
            tee(h, ck0);
            op(h, wasm::OP_i32_eqz);
            idx(h, wasm::OP_br_if, 1);
            get(h, ck0);
            get(h, 1);
            op(h, wasm::OP_i32_eq);
            get(h, cell);
            load(h, 4);
            get(h, 2);
            op(h, wasm::OP_i32_eq);
            op(h, wasm::OP_i32_and);
            get(h, cell);
            load(h, 8);
            get(h, 3);
            op(h, wasm::OP_i32_eq);
            op(h, wasm::OP_i32_and);
            open(h, wasm::OP_if_);
            get(h, cell);
            load(h, 12);
            k(h, 1);
            op(h, wasm::OP_return_);
            op(h, wasm::OP_end);
            get(h, idx_loc);
            k(h, 1);
            op(h, wasm::OP_i32_add);
            get(h, mask);
            op(h, wasm::OP_i32_and);
            set(h, idx_loc);
            idx(h, wasm::OP_br, 0);
            op(h, wasm::OP_end);
            op(h, wasm::OP_end);
            k(h, 0);
            k(h, 0);
            finish(h, module, r.hmap_get);
        }

        // hmap_put(map_slot, k0, k1, k2, val): O(1) amortized insert/overwrite with 2x rehash.
        {
            var h = H { parameters: 5, locals: 5, .. };
            let blk = temp(h);
            let entry = temp(h);
            let old_base = temp(h);
            let old_cap = temp(h);
            let count = temp(h);
            let buckets = temp(h);
            let new_base = temp(h);
            let new_cap = temp(h);
            let new_mask = temp(h);
            let ri = temp(h);
            let src = temp(h);
            let rk0 = temp(h);
            let rk1 = temp(h);
            let rk2 = temp(h);
            let rval = temp(h);
            let pidx = temp(h);
            let dst = temp(h);
            emitOwner(h, layout, 0, blk);
            tee(h, entry);
            load(h, entry_length);
            set(h, count);
            get(h, entry);
            load(h, entry_capacity);
            k(h, capacity_mask);
            op(h, wasm::OP_i32_and);
            tee(h, old_cap);
            k(h, 4);
            op(h, wasm::OP_i32_shr_u);
            set(h, buckets);
            // Rehash if (count + 1) * 2 > buckets.
            get(h, count);
            k(h, 1);
            op(h, wasm::OP_i32_add);
            k(h, 1);
            op(h, wasm::OP_i32_shl);
            get(h, buckets);
            op(h, wasm::OP_i32_gt_u);
            open(h, wasm::OP_if_);
            get(h, old_cap);
            k(h, 1);
            op(h, wasm::OP_i32_shl);
            call(h, r.heap_alloc);
            set(h, new_cap);
            set(h, new_base);
            get(h, new_base);
            k(h, 0);
            get(h, new_cap);
            memoryFill(h);
            get(h, new_cap);
            k(h, 4);
            op(h, wasm::OP_i32_shr_u);
            k(h, 1);
            op(h, wasm::OP_i32_sub);
            set(h, new_mask);
            get(h, entry);
            load(h, entry_base);
            set(h, old_base);
            k(h, 0);
            set(h, ri);
            open(h, wasm::OP_block);
            open(h, wasm::OP_loop);
            get(h, ri);
            get(h, buckets);
            op(h, wasm::OP_i32_ge_u);
            idx(h, wasm::OP_br_if, 1);
            get(h, old_base);
            get(h, ri);
            k(h, 4);
            op(h, wasm::OP_i32_shl);
            op(h, wasm::OP_i32_add);
            tee(h, src);
            load(h, 0);
            tee(h, rk0);
            open(h, wasm::OP_if_);
            get(h, src);
            load(h, 4);
            set(h, rk1);
            get(h, src);
            load(h, 8);
            set(h, rk2);
            get(h, src);
            load(h, 12);
            set(h, rval);
            get(h, rk0);
            k(h, 0x9e3779b1);
            op(h, wasm::OP_i32_mul);
            get(h, rk1);
            k(h, 0x85ebca77);
            op(h, wasm::OP_i32_mul);
            op(h, wasm::OP_i32_xor);
            get(h, rk2);
            k(h, 0xc2b2ae3d);
            op(h, wasm::OP_i32_mul);
            op(h, wasm::OP_i32_xor);
            get(h, new_mask);
            op(h, wasm::OP_i32_and);
            set(h, pidx);
            open(h, wasm::OP_block);
            open(h, wasm::OP_loop);
            get(h, new_base);
            get(h, pidx);
            k(h, 4);
            op(h, wasm::OP_i32_shl);
            op(h, wasm::OP_i32_add);
            tee(h, dst);
            load(h, 0);
            op(h, wasm::OP_i32_eqz);
            open(h, wasm::OP_if_);
            get(h, dst);
            get(h, rk0);
            store(h, 0);
            get(h, dst);
            get(h, rk1);
            store(h, 4);
            get(h, dst);
            get(h, rk2);
            store(h, 8);
            get(h, dst);
            get(h, rval);
            store(h, 12);
            idx(h, wasm::OP_br, 2);
            op(h, wasm::OP_end);
            get(h, pidx);
            k(h, 1);
            op(h, wasm::OP_i32_add);
            get(h, new_mask);
            op(h, wasm::OP_i32_and);
            set(h, pidx);
            idx(h, wasm::OP_br, 0);
            op(h, wasm::OP_end);
            op(h, wasm::OP_end);
            op(h, wasm::OP_end);
            get(h, ri);
            k(h, 1);
            op(h, wasm::OP_i32_add);
            set(h, ri);
            idx(h, wasm::OP_br, 0);
            op(h, wasm::OP_end);
            op(h, wasm::OP_end);
            get(h, old_base);
            get(h, old_cap);
            call(h, r.heap_free);
            get(h, entry);
            get(h, new_base);
            store(h, entry_base);
            get(h, entry);
            get(h, new_cap);
            k(h, state_heap);
            op(h, wasm::OP_i32_or);
            store(h, entry_capacity);
            op(h, wasm::OP_end);
            // Insert or overwrite (k0, k1, k2, val).
            get(h, entry);
            load(h, entry_base);
            set(h, new_base);
            get(h, entry);
            load(h, entry_capacity);
            k(h, capacity_mask);
            op(h, wasm::OP_i32_and);
            k(h, 4);
            op(h, wasm::OP_i32_shr_u);
            k(h, 1);
            op(h, wasm::OP_i32_sub);
            set(h, new_mask);
            get(h, 1);
            k(h, 0x9e3779b1);
            op(h, wasm::OP_i32_mul);
            get(h, 2);
            k(h, 0x85ebca77);
            op(h, wasm::OP_i32_mul);
            op(h, wasm::OP_i32_xor);
            get(h, 3);
            k(h, 0xc2b2ae3d);
            op(h, wasm::OP_i32_mul);
            op(h, wasm::OP_i32_xor);
            get(h, new_mask);
            op(h, wasm::OP_i32_and);
            set(h, pidx);
            open(h, wasm::OP_block);
            open(h, wasm::OP_loop);
            get(h, new_base);
            get(h, pidx);
            k(h, 4);
            op(h, wasm::OP_i32_shl);
            op(h, wasm::OP_i32_add);
            tee(h, dst);
            load(h, 0);
            tee(h, rk0);
            op(h, wasm::OP_i32_eqz);
            open(h, wasm::OP_if_);
            get(h, dst);
            get(h, 1);
            store(h, 0);
            get(h, dst);
            get(h, 2);
            store(h, 4);
            get(h, dst);
            get(h, 3);
            store(h, 8);
            get(h, dst);
            get(h, 4);
            store(h, 12);
            get(h, entry);
            get(h, count);
            k(h, 1);
            op(h, wasm::OP_i32_add);
            store(h, entry_length);
            idx(h, wasm::OP_br, 2);
            op(h, wasm::OP_end);
            get(h, rk0);
            get(h, 1);
            op(h, wasm::OP_i32_eq);
            get(h, dst);
            load(h, 4);
            get(h, 2);
            op(h, wasm::OP_i32_eq);
            op(h, wasm::OP_i32_and);
            get(h, dst);
            load(h, 8);
            get(h, 3);
            op(h, wasm::OP_i32_eq);
            op(h, wasm::OP_i32_and);
            open(h, wasm::OP_if_);
            get(h, dst);
            get(h, 4);
            store(h, 12);
            idx(h, wasm::OP_br, 2);
            op(h, wasm::OP_end);
            get(h, pidx);
            k(h, 1);
            op(h, wasm::OP_i32_add);
            get(h, new_mask);
            op(h, wasm::OP_i32_and);
            set(h, pidx);
            idx(h, wasm::OP_br, 0);
            op(h, wasm::OP_end);
            op(h, wasm::OP_end);
            finish(h, module, r.hmap_put);
        }
    }

    if has_fork {
        // undo_reserve(bytes): lazily allocate undo journal and verify `bytes` of headroom exist.
        {
            var h = H { parameters: 1, locals: 1, .. };
            let base = temp(h);
            let next = temp(h);
            gget(h, r.undo_base);
            op(h, wasm::OP_i32_eqz);
            open(h, wasm::OP_if_);
            k(h, undo_bytes);
            call(h, r.alloc_raw);
            tee(h, base);
            gset(h, r.undo_base);
            get(h, base);
            k(h, undo_bytes);
            op(h, wasm::OP_i32_add);
            gset(h, r.undo_end);
            get(h, base);
            gset(h, r.undo_sp);
            op(h, wasm::OP_end);
            gget(h, r.undo_sp);
            get(h, 0);
            op(h, wasm::OP_i32_add);
            tee(h, next);
            gget(h, r.undo_end);
            op(h, wasm::OP_i32_gt_u);
            get(h, next);
            gget(h, r.undo_sp);
            op(h, wasm::OP_i32_lt_u);
            op(h, wasm::OP_i32_or);
            trapIf(h);
            finish(h, module, r.undo_reserve);
        }
        // undo_record(addr, bytes): lazily allocate undo journal and save slice.
        {
            var h = H { parameters: 2, locals: 2, .. };
            let aligned = temp(h);
            let sp = temp(h);
            let next = temp(h);
            get(h, 1);
            k(h, 3);
            op(h, wasm::OP_i32_add);
            k(h, 0xfffffffc);
            op(h, wasm::OP_i32_and);
            tee(h, aligned);
            k(h, 8);
            op(h, wasm::OP_i32_add);
            call(h, r.undo_reserve);
            gget(h, r.undo_sp);
            tee(h, sp);
            get(h, aligned);
            op(h, wasm::OP_i32_add);
            k(h, 8);
            op(h, wasm::OP_i32_add);
            set(h, next);
            get(h, sp);
            get(h, 0);
            get(h, 1);
            memoryCopy(h);
            get(h, sp);
            get(h, aligned);
            op(h, wasm::OP_i32_add);
            get(h, 0);
            store(h, 0);
            get(h, sp);
            get(h, aligned);
            op(h, wasm::OP_i32_add);
            get(h, 1);
            store(h, 4);
            get(h, next);
            gset(h, r.undo_sp);
            finish(h, module, r.undo_record);
        }
        // undo_rewind(saved_sp): LIFO restore every journaled slice and free realloc sentinels down to saved_sp.
        {
            var h = H { parameters: 1, locals: 1, .. };
            let target = temp(h);
            let sp = temp(h);
            let raw_bytes = temp(h);
            let addr = temp(h);
            let src = temp(h);
            gget(h, r.undo_base);
            op(h, wasm::OP_i32_eqz);
            open(h, wasm::OP_if_);
            op(h, wasm::OP_return_);
            op(h, wasm::OP_end);
            get(h, 0);
            gget(h, r.undo_base);
            get(h, 0);
            op(h, wasm::OP_select);
            set(h, target);
            open(h, wasm::OP_block);
            open(h, wasm::OP_loop);
            gget(h, r.undo_sp);
            tee(h, sp);
            get(h, target);
            op(h, wasm::OP_i32_le_u);
            idx(h, wasm::OP_br_if, 1);
            get(h, sp);
            k(h, 4);
            op(h, wasm::OP_i32_sub);
            load(h, 0);
            set(h, raw_bytes);
            get(h, sp);
            k(h, 8);
            op(h, wasm::OP_i32_sub);
            load(h, 0);
            set(h, addr);
            get(h, raw_bytes);
            k(h, 0x80000000);
            op(h, wasm::OP_i32_and);
            open(h, wasm::OP_if_);
            get(h, sp);
            k(h, 8);
            op(h, wasm::OP_i32_sub);
            gset(h, r.undo_sp);
            get(h, addr);
            get(h, raw_bytes);
            k(h, 0x7fffffff);
            op(h, wasm::OP_i32_and);
            call(h, r.heap_free);
            op(h, wasm::OP_else_);
            get(h, sp);
            k(h, 8);
            op(h, wasm::OP_i32_sub);
            get(h, raw_bytes);
            k(h, 3);
            op(h, wasm::OP_i32_add);
            k(h, 0xfffffffc);
            op(h, wasm::OP_i32_and);
            op(h, wasm::OP_i32_sub);
            set(h, src);
            get(h, addr);
            get(h, src);
            get(h, raw_bytes);
            memoryCopy(h);
            get(h, src);
            gset(h, r.undo_sp);
            op(h, wasm::OP_end);
            idx(h, wasm::OP_br, 0);
            op(h, wasm::OP_end);
            op(h, wasm::OP_end);
            finish(h, module, r.undo_rewind);
        }
    }

    module.has_memory = true;
    module.memory_pages = initialPages(layout);
    module.memory_max_pages = (layout.total + 0xffff) / 0x10000;
    // Helper names for traces, in the order of the struct's fields.
    wasm::setName(module, r.alloc_raw, "runtime.alloc_raw");
    wasm::setName(module, r.open, "runtime.open");
    wasm::setName(module, r.open_persistent, "runtime.open_persistent");
    wasm::setName(module, r.open_heap, "runtime.open_heap");
    wasm::setName(module, r.open_array, "runtime.open_array");
    wasm::setName(module, r.open_filled, "runtime.open_filled");
    wasm::setName(module, r.create_empty, "runtime.create_empty");
    wasm::setName(module, r.detach_temp_slot, "runtime.detach_temp_slot");
    wasm::setName(module, r.take_array, "runtime.take_array");
    wasm::setName(module, r.compact_small_array, "runtime.compact_small_array");
    wasm::setName(module, r.release, "runtime.release");
    wasm::setName(module, r.check, "runtime.check");
    wasm::setName(module, r.stack, "runtime.stack");
    wasm::setName(module, r.stack_slow, "runtime.stack_slow");
    wasm::setName(module, r.rewind_stack, "runtime.rewind_stack");
    wasm::setName(module, r.rewind_stack_slow, "runtime.rewind_stack_slow");
    wasm::setName(module, r.heap_alloc, "runtime.heap_alloc");
    wasm::setName(module, r.heap_free, "runtime.heap_free");
    wasm::setName(module, r.alloc_transport, "runtime.alloc_transport");
    wasm::setName(module, r.open_transport_pin, "runtime.open_transport_pin");
    wasm::setName(module, r.free_transport, "runtime.free_transport");
    wasm::setName(module, r.alloc_persistent, "runtime.alloc_persistent");
    wasm::setName(module, r.address, "runtime.address");
    wasm::setName(module, r.length, "runtime.length");
    wasm::setName(module, r.push, "runtime.push");
    wasm::setName(module, r.pop, "runtime.pop");
    wasm::setName(module, r.truncate, "runtime.truncate");
    wasm::setName(module, r.create, "runtime.create");
    wasm::setName(module, r.copy, "runtime.copy");
    wasm::setName(module, r.persist, "runtime.persist");
    wasm::setName(module, r.allocate, "runtime.allocate");
    wasm::setName(module, r.reset, "runtime.reset");
    wasm::setName(module, r.packet_length, "runtime.packet_length");
    if r.parallel {
        wasm::setName(module, r.par_begin, "runtime.par_begin");
        wasm::setName(module, r.par_close, "runtime.par_close");
        wasm::setName(module, r.par_end, "runtime.par_end");
        wasm::setName(module, r.par_enter, "runtime.par_enter");
        wasm::setName(module, r.par_leave, "runtime.par_leave");
        wasm::setName(module, r.par_probe, "runtime.par_probe");
        wasm::setName(module, r.par_run, "runtime.par_run");
    }
    if has_persistent_state {
        wasm::setName(module, r.free_persistent, "runtime.free_persistent");
        wasm::setName(module, r.ensure_persistent_slots, "runtime.ensure_persistent_slots");
        wasm::setName(module, r.is_stack_range, "runtime.is_stack_range");
        wasm::setName(module, r.record_static_block, "runtime.record_static_block");
        wasm::setName(module, r.open_vec, "runtime.open_vec");
        wasm::setName(module, r.scratch_push, "runtime.scratch_push");
        wasm::setName(module, r.open_hmap, "runtime.open_hmap");
        wasm::setName(module, r.hmap_get, "runtime.hmap_get");
        wasm::setName(module, r.hmap_put, "runtime.hmap_put");
    }
    if has_fork {
        wasm::setName(module, r.undo_reserve, "runtime.undo_reserve");
        wasm::setName(module, r.undo_record, "runtime.undo_record");
        wasm::setName(module, r.undo_rewind, "runtime.undo_rewind");
    }
    return r;
}
