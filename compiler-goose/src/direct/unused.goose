// Leaves out what nobody reads. A function that returns a value with several
// parts computes them all, also for a caller that only looks at one of them. It
// gets a copy here for each set of parts that callers read, and the code that
// only led to the other parts goes away, in callers as well.
//
// The first result often tells which constructor a value has, and most callers
// only ask about one or two of them. A copy for these gives any of the others as
// soon as it knows that it is none of them, without the fields.
//
// This works on the bodies at the very end, after small functions went into their
// callers. It only runs for a module that no later build changes in place.
namespace squid_direct_unused;
namespace wasm = squid_direct_writer;
namespace rt = squid_direct_runtime;
import direct.runtime;
import direct.writer;
import std;

// Copies of a body beyond this size in bytes only differ in how many of the first results they have.
let exact_limit: i64 = 1600;
// All copies together make the module at most this part and this many bytes larger.
let copied_part: i64 = 3;
let copied_bytes: i64 = 4096;
// More rounds than this mean that a loop is in a loop that often. Then the body stays as it is.
let round_limit: i64 = 64;
let no_step: i64 = -1;
// A copy is made for at most this many constructors that a caller asks about.
let most_asked: i64 = 4;
// A function that answers with fewer constants than this is not worth such a copy.
let least_answers: i64 = 3;
// How many steps after a call are looked at to find what is asked about its first result, and in how many locals it can be.
let most_asked_steps: i64 = 4000;
let most_places: i64 = 4;
// Stands for the place of a first result that is in no local any more.
let no_place: i64 = 4;

let no_global: u32 = 0xffffffff;
// Numbers of arrays are below this.
let array_limit: u32 = 786432 * rt::entry_bytes;

// Every pass goes over all steps of a module a few times, so that a step should stay small.
struct Step {
    opcode: u8 = 0,
    has_else: bool = false,
    // It does more than to make a value and to write locals.
    acts: bool = false,
    jumps: bool = false,
    leaves: bool = false,
    pops: i32 = 0,
    pushes: i32 = 0,
    // A local, a function, or the first of `targets` of a `br_table`.
    operand: u32 = 0,
    // Where it is in the code.
    at: i32 = 0,
    end: i32 = 0,
    // Where the instructions begin that make its operands.
    first: i32 = 0,
    // At `else` and `end`: the beginning of the construct.
    begin: i32 = -1,
    // How many constructs are around it.
    depth: i32 = 0,
    // The outermost construct that a jump goes to, or `no_step` for the whole function.
    target: i32 = -1,
    // Values that leave the function here, in `leaving`.
    leaving: i32 = 0
}
struct Open { at: i64, height: i64, results: i64, is_loop: bool }
// A value on the stack. `call` is the call that made it together with others, and `part` its place there.
struct Entry { first: i64, call: i64, part: i64 }
// The first of `loop_sets` for a loop.
struct Loop { at: i64, set: i64 }
// The constants that a first result is compared with. Without any, all of it is needed.
struct Asked { count: i64 = 0, values: u32[4] = [0; 4] }
// A copy of `function` that returns the results in `needed`, for callers that only ask about `asked`.
struct Copy { function: i64, needed: u64, asked: Asked, index: u32, next: u32 = 0 }
struct Unneeded { first: i64, last: i64 }

struct Callee { index: u32 = 0, given: u64 = 0, first: i64 = no_step }

// Whether a function answers with one of several constants as its first result.
enum Answers { unknown, no, yes }
// What becomes of a step in a copy for some constructors: it gives another constructor and leaves, or it comes after that.
enum Short { no, leaves, gone }

struct Known {
    answers: Answers = Answers.unknown,
    // It only makes values from what it is given and what it reads.
    is_pure: bool = false,
    acts: bool = true,
    first_copy: u32 = 0
}

// In `called`, this and a signature stand for an indirect call.
let indirect: u32 = 0x80000000;

// Facts local to one immutable body. Calls use Wasm function numbers, and
// `nodeOf` gives a node to each signature for indirect calls. Keep the order and
// multiplicity of calls, including ones whose results are dropped.
struct Summary {
    body: wasm::Range = wasm::Range {},
    first: i64 = 0,
    end: i64 = 0,
    readable: bool = false,
    acts: bool = true,
    checked_releases: bool = false,
    invalidates: bool = false,
    // Whether it writes memory, may touch owner-table addresses, and the globals it writes, in `written_globals`.
    writes_memory: bool = true,
    touches_table: bool = true,
    first_global: i64 = 0,
    end_global: i64 = 0
}

// A body that was read, in the `kept` arrays of a pass. The place of its code tells whether the function still has it.
struct Kept {
    body: wasm::Range = wasm::Range {},
    steps: wasm::Range = wasm::Range {},
    targets: wasm::Range = wasm::Range {},
    leaving: wasm::Range = wasm::Range {},
    kinds: wasm::Range = wasm::Range {},
    params: i64 = 0
}
struct KeptRef { index: u32, start: i64 }
struct CopyReq { called: u32 = 0, needed: u64 = 0, asked: Asked = Asked {} }
struct ResolvedCallee { index: u32 = 0, given: u64 = 0 }
// With more steps than this it starts again. They take half a gigabyte, less than what the workers needed before.
let most_kept: i64 = 12000000;

root struct Pass {
    code: u8[>..<] = [],
    steps: Step[>..<] = [],
    targets: i64[>..<] = [],
    open: Open[>..<] = [],
    stack: Entry[>..<] = [],
    leaving: Entry[>..<] = [],
    kinds: u8[>..<] = [],
    params: i64 = 0,
    // For each step: how many before it act.
    acting: i64[>..<] = [],
    words: i64 = 0,
    // The locals that are read later: now, after each construct around, and after the `if` part of it.
    live: u64[>..<] = [],
    around: u64[>..<] = [],
    loops: Loop[>..<] = [],
    loop_sets: u64[>..<] = [],
    removed: bool[>..<] = [],
    dropped: bool[>..<] = [],
    drop_after: bool[>..<] = [],
    // For a call: the results that are needed, and whether they leave the function.
    needed: u64[>..<] = [],
    narrowed: bool[>..<] = [],
    passed_on: bool[>..<] = [],
    // For a narrowed call: the function to call now, the results it gives, and the first of `added` locals if some of those
    // have to go away under others.
    callees: Callee[>..<] = [],
    added: i64 = 0,
    // What the copy that is being made is for, a constructor that it is not for, and the local for numbers of jump tables.
    asked: Asked = Asked {},
    other: u32 = 0,
    shorts: Short[>..<] = [],
    has_shorts: bool = false,
    number: i64 = 0,
    // In such a copy: which steps can still be reached, which constructs a jump leaves, and the constructs around the code that
    // is being written.
    reached: bool[>..<] = [],
    targeted: bool[>..<] = [],
    is_short: bool[>..<] = [],
    written: i64[>..<] = [],
    // For a construct: its `else` and its `end`.
    elses: i64[>..<] = [],
    ends: i64[>..<] = [],
    // Whether the step makes the first of the values that leave the function, on its own.
    leads: bool[>..<] = [],
    // For a step that makes any of these values on its own: the step that makes the first one, or `no_step`.
    lead_of: i64[>..<] = [],
    // For a walk over the steps: in which walk a step was seen, for each place of the value.
    seen: u32[>..<] = [],
    seen_ready: bool = false,
    walk: u32 = 0,
    unneeded: Unneeded[>..<] = [],
    // The new numbers of the locals.
    places: u32[>..<] = [],
    known: Known[>..<] = [],
    summaries: Summary[>..<] = [],
    called: u32[>..<] = [],
    written_globals: u32[>..<] = [],
    copies: Copy[>..<] = [],
    copied: i64 = 0,
    // From `given`: which results of each function are the same as a parameter, and the number of that parameter plus one
    // for each result, from `first_source` on.
    given: u64[>..<] = [],
    // The global with the number of the next array, and `no_global` in a program without arrays.
    next_array: u32 = no_global,
    first_source: i64[>..<] = [],
    sources: u32[>..<] = [],
    may_copy: i64 = 0,
    // The passes go over the same bodies many times, and change few of them. To copy what was read takes far less time than
    // to read it again.
    keeps_bodies: bool = false,
    kept: Kept[>..<] = [],
    kept_order: KeptRef[>..<] = [],
    kept_steps: Step[>..<] = [],
    kept_targets: i64[>..<] = [],
    kept_leaving: Entry[>..<] = [],
    kept_kinds: u8[>..<] = [],
    scalar_load: u32[>..<] = [],
    out: u8[>..<] = []
}

fn calledSignature(module: const wasm::Module&, called: u32) -> wasm::Signature {
    let id = if called < module.imports.len { module.imports[called].signature }
        else { module.functions[called - module.imports.len].signature };
    return module.signatures[id];
}

// How many values an instruction takes and makes, when that does not depend on types.
inline fn arity(opcode: u8) -> i32, i32, bool {
    if opcode == wasm::OP_drop || opcode == wasm::OP_local_set || opcode == wasm::OP_global_set || opcode == wasm::OP_br_if || opcode == wasm::OP_br_table { return 1, 0, true; }
    if opcode == wasm::OP_select { return 3, 1, true; }
    if opcode == wasm::OP_nop || opcode == wasm::OP_unreachable_ || opcode == wasm::OP_return_ || opcode == wasm::OP_br { return 0, 0, true; }
    if opcode == wasm::OP_local_get || opcode == wasm::OP_global_get || opcode == wasm::OP_memory_size { return 0, 1, true; }
    if opcode >= wasm::OP_i32_const && opcode <= wasm::OP_f64_const { return 0, 1, true; }
    if opcode == wasm::OP_local_tee || opcode == wasm::OP_memory_grow { return 1, 1, true; }
    if opcode >= wasm::OP_i32_load && opcode <= wasm::OP_i64_load32_u { return 1, 1, true; }
    if opcode >= wasm::OP_i32_store && opcode <= wasm::OP_i64_store32 { return 2, 0, true; }
    if opcode == wasm::OP_i32_eqz || opcode == wasm::OP_i64_eqz { return 1, 1, true; }
    if opcode >= wasm::OP_i32_eq && opcode <= wasm::OP_f64_ge { return 2, 1, true; }
    if (opcode >= wasm::OP_i32_clz && opcode <= wasm::OP_i32_popcnt) || (opcode >= wasm::OP_i64_clz && opcode <= wasm::OP_i64_popcnt) ||
        (opcode >= wasm::OP_f32_abs && opcode <= wasm::OP_f32_sqrt) || (opcode >= wasm::OP_f64_abs && opcode <= wasm::OP_f64_sqrt) ||
        (opcode >= wasm::OP_i32_wrap_i64 && opcode <= 0xc4) { return 1, 1, true; }
    if opcode >= wasm::OP_i32_add && opcode <= 0xa6 { return 2, 1, true; }
    return 0, 0, false;
}

// The same for the instructions on vectors that are in use.
fn vectorArity(sub: u32) -> i32, i32, bool {
    // Loads, a constant, and a store.
    if sub <= 10 || sub == 92 || sub == 93 { return 1, 1, true; }
    if sub == 11 { return 2, 0, true; }
    if sub == 12 { return 0, 1, true; }
    if sub == 13 || sub == 14 { return 2, 1, true; }
    if sub <= 20 { return 1, 1, true; }
    // Reading a lane, and writing one.
    if sub <= 34 { return if sub == 23 || sub == 26 || (sub >= 28 && (sub & 1) == 0) { 2 } else { 1 }, 1, true; }
    if sub <= 76 { return 2, 1, true; }
    // Bits.
    if sub == 77 || sub == 83 { return 1, 1, true; }
    if sub <= 81 { return 2, 1, true; }
    if sub == 82 { return 3, 1, true; }
    if sub == 99 || sub == 100 || sub == 131 || sub == 132 || sub == 163 || sub == 164 || sub == 195 || sub == 196 { return 1, 1, true; }
    // Sums, differences and products of whole numbers.
    if sub == 110 || sub == 113 || sub == 142 || sub == 145 || sub == 149 || sub == 174 || sub == 177 || sub == 181 || sub == 206 || sub == 209 || sub == 213 { return 2, 1, true; }
    return 0, 0, false;
}

// Whether it can fail or changes something that others see. A division by a constant other than 0 and -1 does not fail.
inline fn actsAlone(p: const Pass&, opcode: u8) -> bool {
    if (opcode >= wasm::OP_i32_store && opcode <= wasm::OP_i64_store32) || opcode == wasm::OP_global_set || opcode == wasm::OP_memory_grow { return true; }
    // From a float to an integer.
    if (opcode >= 0xa8 && opcode <= 0xab) || (opcode >= 0xae && opcode <= 0xb1) { return true; }
    let divides = (opcode >= wasm::OP_i32_div_s && opcode <= wasm::OP_i32_rem_u) || (opcode >= wasm::OP_i64_div_s && opcode <= wasm::OP_i64_rem_u);
    if !divides || p.steps.len == 0 { return divides; }
    let before = p.steps[p.steps.len - 1];
    let operand = p.code[before.at + 1];
    return (before.opcode != wasm::OP_i32_const && before.opcode != wasm::OP_i64_const) || operand == 0 || operand == 0x7f;
}

fn hasOpcodes(p: const Pass&, opcodes: const u8[:]) -> bool {
    if p.steps.len < opcodes.len { return false; }
    let first = p.steps.len - opcodes.len;
    for opcode, i in opcodes { if p.steps[first + i].opcode != opcode { return false; } }
    return true;
}
// Whether a load or a store names another memory than the first one. Its number then comes before the offset.
fn isOtherMemory(p: const Pass&, step: Step) -> bool { return (p.code[step.at + 1] & 64) != 0; }
// The offset of a load or a store in the first memory follows its alignment.
fn offsetOf(p: const Pass&, step: Step) -> u32 {
    var at: i64 = step.at + 2;
    let offset, _ = wasm::codeU32(p.code[..], at);
    return offset;
}
// The checks that an array still exists and that an index is inside of it never fail in a checked program, so that they go
// away together with the access. All other failures stay.
fn isCheck(p: const Pass&) -> bool {
    return hasOpcodes(p, [wasm::OP_local_get, wasm::OP_local_get, wasm::OP_i32_ge_u, wasm::OP_if_]) || isOwnerCheck(p) || isViewExtentCheck(p);
}
// Whether `at` is the `unreachable` of a view entry extent check (`checkViewExtent`) immediately following
// its backing owner check and `entry_length` load. Returns `(matched, handle_local, slot_local, owner_unreachable_at, vlen_local)`.
fn viewExtentCheckAt(p: const Pass&, at: i64) -> bool, u32, u32, i64, u32 {
    if at < 15 { return false, 0, 0, no_step, 0; }
    if p.steps[at - 1].opcode != wasm::OP_if_ || p.steps[at - 2].opcode != wasm::OP_i32_or ||
        p.steps[at - 3].opcode != wasm::OP_i32_gt_u || p.steps[at - 4].opcode != wasm::OP_i32_sub ||
        p.steps[at - 5].opcode != wasm::OP_local_get || p.steps[at - 6].opcode != wasm::OP_local_get ||
        p.steps[at - 7].opcode != wasm::OP_local_get || p.steps[at - 8].opcode != wasm::OP_i32_gt_u ||
        p.steps[at - 9].opcode != wasm::OP_local_get || p.steps[at - 10].opcode != wasm::OP_local_get ||
        p.steps[at - 11].opcode != wasm::OP_local_set || p.steps[at - 12].opcode != wasm::OP_i32_load ||
        p.steps[at - 13].opcode != wasm::OP_local_get {
        return false, 0, 0, no_step, 0;
    }
    let vstart = p.steps[at - 10].operand;
    let backing_len = p.steps[at - 9].operand;
    let vlen = p.steps[at - 7].operand;
    if p.steps[at - 6].operand != backing_len || p.steps[at - 5].operand != vstart || p.steps[at - 11].operand != backing_len {
        return false, 0, 0, no_step, 0;
    }
    if isOtherMemory(p, p.steps[at - 12]) { return false, 0, 0, no_step, 0; }
    let len_off = offsetOf(p, p.steps[at - 12]);
    let is_flat = len_off == rt::flat_owner_base + rt::entry_length;
    if !is_flat && len_off != rt::entry_length { return false, 0, 0, no_step, 0; }
    let handle = p.steps[at - 13].operand;
    var u = at - 15;
    if is_flat && at >= 18 && p.steps[at - 14].opcode == wasm::OP_local_set && p.steps[at - 15].opcode == wasm::OP_i32_load &&
        !isOtherMemory(p, p.steps[at - 15]) && p.steps[at - 16].opcode == wasm::OP_local_get &&
        p.steps[at - 16].operand == handle && offsetOf(p, p.steps[at - 15]) == rt::flat_owner_base + rt::entry_base {
        u = at - 18;
    } else if !is_flat && at >= 17 && p.steps[at - 14].opcode == wasm::OP_local_set && p.steps[at - 15].opcode == wasm::OP_i32_load &&
        !isOtherMemory(p, p.steps[at - 15]) && offsetOf(p, p.steps[at - 15]) == rt::entry_base {
        u = at - 17;
    }
    if u < 5 || p.steps[u].opcode != wasm::OP_unreachable_ || p.steps[u].acts || p.steps[u + 1].opcode != wasm::OP_end {
        return false, 0, 0, no_step, 0;
    }
    let gen_load = p.steps[u - 4];
    if gen_load.opcode != wasm::OP_i32_load || isOtherMemory(p, gen_load) { return false, 0, 0, no_step, 0; }
    if is_flat {
        if offsetOf(p, gen_load) != rt::flat_owner_base + rt::entry_generation ||
            p.steps[u - 5].opcode != wasm::OP_local_get || p.steps[u - 5].operand != handle {
            return false, 0, 0, no_step, 0;
        }
        return true, handle, handle, u, vlen;
    }
    if offsetOf(p, gen_load) != rt::entry_generation ||
        p.steps[u - 5].opcode != wasm::OP_local_tee || p.steps[u - 5].operand != handle {
        return false, 0, 0, no_step, 0;
    }
    var slot = handle;
    if u >= 8 && p.steps[u - 6].opcode == wasm::OP_i32_add && p.steps[u - 7].opcode == wasm::OP_i32_const &&
        p.steps[u - 8].opcode == wasm::OP_local_get {
        slot = p.steps[u - 8].operand;
    } else if u >= 9 && p.steps[u - 6].opcode == wasm::OP_i32_add && p.steps[u - 7].opcode == wasm::OP_i32_and &&
        p.steps[u - 8].opcode == wasm::OP_i32_const && p.steps[u - 9].opcode == wasm::OP_local_get {
        slot = p.steps[u - 9].operand;
    } else {
        return false, 0, 0, no_step, 0;
    }
    return true, handle, slot, u, vlen;
}
fn isViewExtentCheck(p: const Pass&) -> bool {
    if p.open.len < 3 { return false; }
    let inner = p.open[p.open.len - 1];
    let outer = p.open[p.open.len - 2];
    if inner.is_loop || inner.results != 0 || outer.is_loop || outer.results != 0 || outer.at < 1 { return false; }
    if p.steps[outer.at].opcode != wasm::OP_if_ || p.steps[outer.at - 1].opcode != wasm::OP_local_get { return false; }
    let matched, _, _, u, vlen = viewExtentCheckAt(p, p.steps.len);
    return matched && u > outer.at && p.steps[outer.at - 1].operand == vlen;
}
// Whether the constant this many steps before the end is `value`.
fn endsWithConstant(p: const Pass&, before: i64, value: u32) -> bool { return constantOf(p, p.steps.len - before) == value; }
// The table entry of an owner is found by its slot, and its last word has to be the generation.
fn isOwnerCheck(p: const Pass&) -> bool {
    if !hasOpcodes(p, [wasm::OP_i32_load, wasm::OP_local_get, wasm::OP_i32_ne, wasm::OP_if_]) { return false; }
    let load = p.steps[p.steps.len - 4];
    if isOtherMemory(p, load) { return false; }
    let offset = offsetOf(p, load);
    // Where the start of the owner blocks is part of the load, the slot is all there is before it.
    if offset == rt::flat_owner_base + rt::entry_generation { return true; }
    if offset != rt::entry_generation { return false; }
    if hasOpcodes(p, [wasm::OP_i32_const, wasm::OP_i32_add, wasm::OP_local_tee, wasm::OP_i32_load, wasm::OP_local_get, wasm::OP_i32_ne, wasm::OP_if_]) {
        return endsWithConstant(p, 7, rt::flat_owner_base);
    }
    return hasOpcodes(p, [wasm::OP_i32_const, wasm::OP_i32_and, wasm::OP_i32_add, wasm::OP_local_tee, wasm::OP_i32_load, wasm::OP_local_get, wasm::OP_i32_ne, wasm::OP_if_]) &&
        endsWithConstant(p, 8, rt::owner_block_mask);
}

// Whether this step reads the generation of a slot that nothing after it reads. With the flat table all later reads of the
// array take the slot. Otherwise a `local.tee` keeps the address of the table entry for them.
fn isUnreadSlot(p: const Pass&, at: i64) -> bool {
    let load = p.steps[at];
    if load.opcode != wasm::OP_i32_load || at == 0 || p.steps[at - 1].opcode != wasm::OP_local_get || isOtherMemory(p, load) { return false; }
    return offsetOf(p, load) == rt::flat_owner_base + rt::entry_generation && !isLive(p, p.steps[at - 1].operand);
}

// Notes the values on top of the stack that leave the function at this step.
fn leave(p: Pass&, step: Step&, results: i64) -> bool {
    if p.stack.len < results { return false; }
    step.leaves = true;
    step.leaving = p.leaving.len as! i32;
    for i in p.stack.len - results..p.stack.len { p.leaving.push(p.stack[i]); }
    return true;
}

fn forgetBodies(p: Pass&) {
    p.kept.clear();
    p.kept_order.clear();
    p.kept_steps.clear();
    p.kept_targets.clear();
    p.kept_leaving.clear();
    p.kept_kinds.clear();
}

// Reclaims stale decoded bodies in place so unchanged functions stay cached.
fn compactBodies(module: const wasm::Module&, p: Pass&, replacing: i64) {
    var w_steps: i64 = 0;
    var w_targets: i64 = 0;
    var w_leaving: i64 = 0;
    var w_kinds: i64 = 0;
    var w_order: i64 = 0;
    for ref_ in p.kept_order {
        let idx = ref_.index as i64;
        if idx >= p.kept.len || idx >= module.functions.len { continue; }
        let k = p.kept[idx];
        if k.steps.start != ref_.start || k.body.len == 0 { continue; }
        let cur = module.functions[idx].body;
        if idx == replacing || k.body.start != cur.start || k.body.len != cur.len {
            p.kept[idx].body = wasm::Range {};
            continue;
        }
        if w_steps != k.steps.start {
            for j in 0..k.steps.len { p.kept_steps[w_steps + j] = p.kept_steps[k.steps.start + j]; }
        }
        if w_targets != k.targets.start {
            for j in 0..k.targets.len { p.kept_targets[w_targets + j] = p.kept_targets[k.targets.start + j]; }
        }
        if w_leaving != k.leaving.start {
            for j in 0..k.leaving.len { p.kept_leaving[w_leaving + j] = p.kept_leaving[k.leaving.start + j]; }
        }
        if w_kinds != k.kinds.start {
            for j in 0..k.kinds.len { p.kept_kinds[w_kinds + j] = p.kept_kinds[k.kinds.start + j]; }
        }
        p.kept[idx] = Kept {
            body: k.body,
            steps: wasm::Range { w_steps, k.steps.len },
            targets: wasm::Range { w_targets, k.targets.len },
            leaving: wasm::Range { w_leaving, k.leaving.len },
            kinds: wasm::Range { w_kinds, k.kinds.len },
            params: k.params
        };
        p.kept_order[w_order] = KeptRef { ref_.index, w_steps };
        w_order += 1;
        w_steps += k.steps.len;
        w_targets += k.targets.len;
        w_leaving += k.leaving.len;
        w_kinds += k.kinds.len;
    }
    p.kept_steps.resize(w_steps);
    p.kept_targets.resize(w_targets);
    p.kept_leaving.resize(w_leaving);
    p.kept_kinds.resize(w_kinds);
    p.kept_order.resize(w_order);
}

fn keep(module: const wasm::Module&, p: Pass&, index: i64) {
    if p.kept.len > module.functions.len {
        forgetBodies(p);
    } else if p.kept_steps.len + p.steps.len > most_kept {
        compactBodies(module, p, index);
        if p.kept_steps.len + p.steps.len > most_kept { forgetBodies(p); }
    }
    p.kept.resize(module.functions.len, Kept {});
    let start_steps = p.kept_steps.len;
    p.kept[index] = Kept {
        body: module.functions[index].body,
        steps: wasm::Range { start_steps, p.steps.len },
        targets: wasm::Range { p.kept_targets.len, p.targets.len },
        leaving: wasm::Range { p.kept_leaving.len, p.leaving.len },
        kinds: wasm::Range { p.kept_kinds.len, p.kinds.len },
        params: p.params
    };
    p.kept_order.push(KeptRef { index as! u32, start_steps });
    p.kept_steps.append(p.steps[..]);
    p.kept_targets.append(p.targets[..]);
    p.kept_leaving.append(p.leaving[..]);
    p.kept_kinds.append(p.kinds[..]);
}

// Reads a body, or takes what was read of it before. Returns false for one with something in it that this does not know.
fn read(module: const wasm::Module&, p: Pass&, index: i64) -> bool {
    let body = module.functions[index].body;
    if index < p.kept.len && p.kept.len <= module.functions.len && body.len != 0 {
        let kept = p.kept[index];
        if kept.body.start == body.start && kept.body.len == body.len {
            p.code.clear();
            p.code.append(wasm::text(module, body));
            p.steps.clear();
            p.steps.append(p.kept_steps[kept.steps.start..kept.steps.start + kept.steps.len]);
            p.targets.clear();
            p.targets.append(p.kept_targets[kept.targets.start..kept.targets.start + kept.targets.len]);
            p.leaving.clear();
            p.leaving.append(p.kept_leaving[kept.leaving.start..kept.leaving.start + kept.leaving.len]);
            p.kinds.clear();
            p.kinds.append(p.kept_kinds[kept.kinds.start..kept.kinds.start + kept.kinds.len]);
            p.params = kept.params;
            return true;
        }
    }
    if !decode(module, p, index) { return false; }
    if p.keeps_bodies { keep(module, p, index); }
    return true;
}

// Reads a body. Returns false for one with something in it that this does not know. What cannot be reached is left out.
fn decode(module: const wasm::Module&, p: Pass&, index: i64) -> bool {
    let function = module.functions[index];
    let signature = module.signatures[function.signature];
    p.code.clear();
    p.code.append(wasm::text(module, function.body));
    p.steps.clear();
    p.targets.clear();
    p.open.clear();
    p.stack.clear();
    p.leaving.clear();
    p.kinds.clear();
    p.kinds.append(wasm::types(module, signature.params));
    p.params = p.kinds.len;
    // The places in a step are this small.
    let code_len = p.code.len;
    if code_len > 0x7fffffff { return false; }
    var at: i64 = 0;
    let groups, valid_groups = wasm::codeU32(p.code[..], at);
    if !valid_groups { return false; }
    for _ in 0..(groups as i64) {
        let count, valid = wasm::codeU32(p.code[..], at);
        if !valid || at >= code_len || p.kinds.len + count > 50000 { return false; }
        let k = p.code[at];
        for _ in 0..(count as i64) { p.kinds.push(k); }
        at += 1;
    }
    let results = signature.results.len;
    p.open.push(Open { at: no_step, height: 0, results: results, is_loop: false });
    var dead = false;
    var skipped: i64 = 0;
    while at < code_len {
        let start = at;
        let opcode = p.code[at];
        at += 1;
        let here = p.steps.len;
        let depth = p.open.len as! i32;
        if !dead {
            // Hot-path inline decode for the highest-frequency Wasm opcodes:
            // avoids `skipCodeOperand`, `arity`, and `actsAlone` dispatch overhead.
            if opcode == wasm::OP_local_get {
                let operand, valid = wasm::codeU32(p.code[..], at);
                if !valid { return false; }
                p.stack.push(Entry { first: here, call: no_step, part: 0 });
                p.steps.push(Step { opcode: opcode, pushes: 1, operand: operand, at: start as! i32, end: at as! i32, first: here as! i32, depth: depth, .. });
                continue;
            }
            if opcode == wasm::OP_local_set {
                let operand, valid = wasm::codeU32(p.code[..], at);
                if !valid { return false; }
                let floor = p.open[p.open.len - 1].height;
                if p.stack.len < floor + 1 { return false; }
                let first = p.stack[p.stack.len - 1].first as! i32;
                p.stack.pop();
                p.steps.push(Step { opcode: opcode, pops: 1, operand: operand, at: start as! i32, end: at as! i32, first: first, depth: depth, .. });
                continue;
            }
            if opcode == wasm::OP_local_tee {
                let operand, valid = wasm::codeU32(p.code[..], at);
                if !valid { return false; }
                let floor = p.open[p.open.len - 1].height;
                if p.stack.len < floor + 1 { return false; }
                let top = p.stack.len - 1;
                let first = p.stack[top].first as! i32;
                p.stack[top] = Entry { first: first, call: no_step, part: 0 };
                p.steps.push(Step { opcode: opcode, pops: 1, pushes: 1, operand: operand, at: start as! i32, end: at as! i32, first: first, depth: depth, .. });
                continue;
            }
            if opcode == wasm::OP_i32_const || opcode == wasm::OP_i64_const {
                if !wasm::skipCodeLeb(p.code[..], at) { return false; }
                p.stack.push(Entry { first: here, call: no_step, part: 0 });
                p.steps.push(Step { opcode: opcode, pushes: 1, at: start as! i32, end: at as! i32, first: here as! i32, depth: depth, .. });
                continue;
            }
            if opcode >= 0x45 && opcode <= 0xc4 {
                let unary = opcode == wasm::OP_i32_eqz || opcode == wasm::OP_i64_eqz ||
                    (opcode >= wasm::OP_i32_clz && opcode <= wasm::OP_i32_popcnt) ||
                    (opcode >= wasm::OP_i64_clz && opcode <= wasm::OP_i64_popcnt) ||
                    (opcode >= wasm::OP_f32_abs && opcode <= wasm::OP_f32_sqrt) ||
                    (opcode >= wasm::OP_f64_abs && opcode <= wasm::OP_f64_sqrt) ||
                    opcode >= wasm::OP_i32_wrap_i64;
                let pops: i32 = if unary { 1 } else { 2 };
                let floor = p.open[p.open.len - 1].height;
                if p.stack.len < floor + pops { return false; }
                let acts = opcode >= 0x6d && opcode <= 0xb1 && actsAlone(p, opcode);
                let top = p.stack.len - pops;
                let first = p.stack[top].first as! i32;
                if !unary { p.stack.pop(); }
                p.stack[top] = Entry { first: first, call: no_step, part: 0 };
                p.steps.push(Step { opcode: opcode, acts: acts, pops: pops, pushes: 1, at: start as! i32, end: at as! i32, first: first, depth: depth, .. });
                continue;
            }
            if opcode >= wasm::OP_i32_load && opcode <= wasm::OP_i64_load32_u {
                if !wasm::skipCodeMemarg(p.code[..], at) { return false; }
                let floor = p.open[p.open.len - 1].height;
                if p.stack.len < floor + 1 { return false; }
                let top = p.stack.len - 1;
                let first = p.stack[top].first as! i32;
                p.stack[top] = Entry { first: first, call: no_step, part: 0 };
                p.steps.push(Step { opcode: opcode, pops: 1, pushes: 1, at: start as! i32, end: at as! i32, first: first, depth: depth, .. });
                continue;
            }
            if opcode >= wasm::OP_i32_store && opcode <= wasm::OP_i64_store32 {
                if !wasm::skipCodeMemarg(p.code[..], at) { return false; }
                let floor = p.open[p.open.len - 1].height;
                if p.stack.len < floor + 2 { return false; }
                let top = p.stack.len - 2;
                let first = p.stack[top].first as! i32;
                p.stack.resize(top);
                p.steps.push(Step { opcode: opcode, acts: true, pops: 2, at: start as! i32, end: at as! i32, first: first, depth: depth, .. });
                continue;
            }
            if opcode == wasm::OP_drop {
                let floor = p.open[p.open.len - 1].height;
                if p.stack.len < floor + 1 { return false; }
                let first = p.stack[p.stack.len - 1].first as! i32;
                p.stack.pop();
                p.steps.push(Step { opcode: opcode, pops: 1, at: start as! i32, end: at as! i32, first: first, depth: depth, .. });
                continue;
            }
        }
        var step = Step { opcode: opcode, at: start as! i32, first: here as! i32, depth: depth, .. };
        var block_results: i64 = 0;
        if opcode == wasm::OP_end || opcode == wasm::OP_else_ || opcode == wasm::OP_nop || opcode == wasm::OP_return_ || opcode == wasm::OP_unreachable_ || opcode == wasm::OP_drop || opcode == wasm::OP_select {
            // Zero-operand control/stack opcodes: no operand to skip.
        } else if opcode == wasm::OP_block || opcode == wasm::OP_loop || opcode == wasm::OP_if_ {
            if at >= code_len { return false; }
            let kind = p.code[at];
            if kind >= 0x40 && kind < 0x80 {
                at += 1;
                block_results = if kind == 0x40 { 0 } else { 1 };
            } else {
                let id, valid = wasm::codeU32(p.code[..], at);
                if !valid || id >= module.signatures.len || module.signatures[id].params.len != 0 { return false; }
                block_results = module.signatures[id].results.len;
            }
        } else if opcode == wasm::OP_local_get || opcode == wasm::OP_local_set || opcode == wasm::OP_local_tee || opcode == wasm::OP_global_get || opcode == wasm::OP_global_set || opcode == wasm::OP_br || opcode == wasm::OP_br_if || opcode == wasm::OP_call {
            let operand, valid = wasm::codeU32(p.code[..], at);
            if !valid { return false; }
            step.operand = operand;
        } else if opcode == wasm::OP_br_table {
            let count, valid = wasm::codeU32(p.code[..], at);
            if !valid { return false; }
            step.operand = p.targets.len as! u32;
            step.target = here as! i32;
            for _ in 0..(count as i64) + 1 {
                let label, valid_label = wasm::codeU32(p.code[..], at);
                if !valid_label { return false; }
                if dead { continue; }
                if label >= p.open.len { return false; }
                let to = p.open[p.open.len - 1 - label];
                if !to.is_loop && to.results != 0 { return false; }
                p.targets.push(to.at);
                if to.at < step.target { step.target = to.at as! i32; }
            }
            step.jumps = true;
        } else if opcode == wasm::OP_call_indirect {
            let id, valid = wasm::codeU32(p.code[..], at);
            if !valid || id >= module.signatures.len || !wasm::skipCodeLeb(p.code[..], at) { return false; }
            step.operand = id;
        } else if opcode == wasm::OP_prefix_fc {
            let sub, valid = wasm::codeU32(p.code[..], at);
            if !valid || (sub > 7 && sub != 10 && sub != 11) { return false; }
            if sub == 10 { at += 2; } else if sub == 11 { at += 1; }
            step.pops = if sub <= 7 { 1 } else { 3 };
            step.pushes = if sub <= 7 { 1 } else { 0 };
            step.acts = sub > 7;
        } else if opcode == wasm::OP_prefix_fd {
            let sub, _ = wasm::codeU32(p.code[..], at);
            at = start + 1;
            let pops, pushes, is_known = vectorArity(sub);
            if !is_known || !wasm::skipCodeOperand(p.code[..], at, opcode) { return false; }
            step.pops = pops;
            step.pushes = pushes;
            step.acts = pushes == 0;
        } else if opcode == wasm::OP_return_call || opcode == wasm::OP_return_call_indirect ||
            !wasm::skipCodeOperand(p.code[..], at, opcode) { return false; }
        step.end = at as! i32;
        if dead {
            if opcode == wasm::OP_block || opcode == wasm::OP_loop || opcode == wasm::OP_if_ { skipped += 1; continue; }
            if opcode == wasm::OP_end && skipped != 0 { skipped -= 1; continue; }
            if skipped != 0 || (opcode != wasm::OP_end && opcode != wasm::OP_else_) { continue; }
        }
        let floor = p.open[p.open.len - 1].height;
        if opcode == wasm::OP_else_ || opcode == wasm::OP_end {
            let around = p.open[p.open.len - 1];
            if !dead && p.stack.len != around.height + around.results { return false; }
            if opcode == wasm::OP_end && p.open.len == 1 {
                if !dead && !leave(p, step, results) { return false; }
                p.steps.push(step);
                return at == code_len;
            }
            p.stack.resize(around.height);
            dead = false;
            step.begin = around.at as! i32;
            step.first = p.steps[around.at].first;
            step.depth = p.steps[around.at].depth;
            if opcode == wasm::OP_else_ {
                p.steps[around.at].has_else = true;
            } else {
                p.open.pop();
                step.pushes = around.results as! i32;
                for part in 0..around.results {
                    p.stack.push(Entry { first: step.first, call: if around.results == 1 { no_step } else { here }, part: part });
                }
            }
            p.steps.push(step);
            continue;
        }
        if opcode == wasm::OP_call || opcode == wasm::OP_call_indirect {
            if opcode == wasm::OP_call && step.operand >= module.imports.len + module.functions.len { return false; }
            let called = if opcode == wasm::OP_call { calledSignature(module, step.operand) } else { module.signatures[step.operand] };
            step.pops = called.params.len as! i32;
            step.pushes = called.results.len as! i32;
            if opcode == wasm::OP_call_indirect { step.pops += 1; step.acts = true; }
        } else if opcode == wasm::OP_if_ {
            step.pops = 1;
        } else if opcode == wasm::OP_loop {
            // It may never end.
            step.acts = true;
        } else if opcode != wasm::OP_block && opcode != wasm::OP_prefix_fc && opcode != wasm::OP_prefix_fd {
            let pops, pushes, is_known = arity(opcode);
            if !is_known { return false; }
            step.pops = pops;
            step.pushes = pushes;
            step.acts = actsAlone(p, opcode);
        }
        if p.stack.len < floor + step.pops { return false; }
        if step.pops != 0 {
            step.first = p.stack[p.stack.len - step.pops].first as! i32;
            p.stack.resize(p.stack.len - step.pops);
        }
        if opcode == wasm::OP_block || opcode == wasm::OP_loop || opcode == wasm::OP_if_ {
            step.pushes = 0;
            p.open.push(Open { at: here, height: p.stack.len, results: block_results, is_loop: opcode == wasm::OP_loop });
            p.steps.push(step);
            continue;
        }
        if opcode == wasm::OP_br || opcode == wasm::OP_br_if {
            if step.operand >= p.open.len { return false; }
            let to = p.open[p.open.len - 1 - step.operand];
            step.jumps = true;
            step.target = to.at as! i32;
            if to.at == no_step {
                if opcode == wasm::OP_br_if { if results != 0 { return false; } }
                else if !leave(p, step, results) { return false; }
            } else if opcode == wasm::OP_br && !to.is_loop && p.stack.len < floor + to.results { return false; }
            dead = opcode == wasm::OP_br;
        } else if opcode == wasm::OP_br_table {
            dead = true;
        } else if opcode == wasm::OP_return_ {
            if !leave(p, step, results) { return false; }
            step.jumps = true;
            dead = true;
        } else if opcode == wasm::OP_unreachable_ {
            step.acts = !isCheck(p);
            dead = true;
        }
        for part in 0..(step.pushes as i64) {
            p.stack.push(Entry { first: step.first, call: if step.pushes == 1 { no_step } else { here }, part: part });
        }
        p.steps.push(step);
    }
    return false;
}

// A rewrite appends a new body to module.text, so that the place of a body tells
// whether it is still the one that was read. Call this when functions got other
// numbers, which invalidates the entire graph, even for unchanged bodies. New
// functions come after all others and change no number.
fn resetSummaries(module: const wasm::Module&, p: Pass&) {
    p.called.clear();
    p.written_globals.clear();
    p.summaries.clear();
    p.summaries.resize(module.functions.len, Summary {});
    forgetBodies(p);
}

fn addSummaries(module: const wasm::Module&, p: Pass&) {
    if p.summaries.len > module.functions.len { resetSummaries(module, p); }
    p.summaries.resize(module.functions.len, Summary {});
}

// The node of a call in a graph of all functions, followed by one node for each signature.
inline fn nodeOf(module: const wasm::Module&, called: u32) -> u32 {
    return if called < indirect { called } else { (module.imports.len + module.functions.len + (called - indirect)) as! u32 };
}

fn current(p: const Pass&, index: i64, body: wasm::Range) -> bool {
    let saved = p.summaries[index].body;
    return saved.start == body.start && saved.len == body.len;
}

inline fn isStore(opcode: u8) -> bool { return opcode >= wasm::OP_i32_store && opcode <= wasm::OP_i64_store32; }

// What a body does by itself, from its steps. It leaves the shared arrays of the pass alone.
struct Does { acts: bool, writes_memory: bool, touches_table: bool }

fn summarizeOnly(module: const wasm::Module&, p: const Pass&, readable: bool, called: u32[>..<]&, globals: u32[>..<]&) -> Does {
    called.clear();
    globals.clear();
    return does(module, p, readable, called, globals);
}

fn does(module: const wasm::Module&, p: const Pass&, readable: bool, called: u32[>..<]&, globals: u32[>..<]&) -> Does {
    var made = Does { acts: !readable, writes_memory: !readable, touches_table: !readable };
    if !readable { return made; }
    let flat_base = rt::flat_owner_base;
    let flat_end = rt::flatOwnersEnd();
    for step, at in p.steps {
        let opcode = step.opcode;
        if isStore(opcode) || opcode == wasm::OP_memory_grow || opcode == 0xfe ||
            ((opcode == wasm::OP_prefix_fc || opcode == wasm::OP_prefix_fd) && step.pushes == 0) {
            made.writes_memory = true;
            if opcode == wasm::OP_memory_grow || opcode == 0xfe || (opcode == wasm::OP_prefix_fc && step.pushes == 0) {
                made.touches_table = true;
            } else if isStore(opcode) && !isOtherMemory(p, step) && offsetOf(p, step) >= flat_base {
                made.touches_table = true;
            }
        } else if opcode == wasm::OP_i32_const && flat_end > flat_base {
            let k = constantOf(p, at);
            if k >= flat_base && k < flat_end { made.touches_table = true; }
        } else if opcode == wasm::OP_global_set { globals.push(step.operand); }
        if step.acts { made.acts = true; }
        if opcode == wasm::OP_call {
            if step.operand < module.imports.len { made.acts = true; }
            called.push(step.operand);
        } else if opcode == wasm::OP_call_indirect {
            called.push(indirect + step.operand);
        }
    }
    return made;
}

// Record the current decode while its steps are still available.
fn summarize(module: const wasm::Module&, p: Pass&, index: i64, readable: bool) {
    var called: u32[>..<] = [];
    var globals: u32[>..<] = [];
    let made = does(module, p, readable, called, globals);
    let first = p.called.len;
    let first_global = p.written_globals.len;
    p.called.append(called[..]);
    p.written_globals.append(globals[..]);
    p.summaries[index] = Summary {
        body: module.functions[index].body, first: first, end: p.called.len,
        readable: readable, acts: made.acts, writes_memory: made.writes_memory, touches_table: made.touches_table,
        first_global: first_global, end_global: p.written_globals.len, ..
    };
}

// Finishes findPure after all function summaries are up to date.
fn finishPure(module: const wasm::Module&, p: Pass&) {
    p.known.clear();
    var waiting: i64[>..<] = [];
    for function, index in module.functions {
        var known = Known {};
        // To prepare a constant only matters to those who read it.
        if function.is_constant { known.is_pure = true; known.acts = false; }
        else { known.acts = function.prepares || p.summaries[index].acts; }
        if !known.acts && !known.is_pure { waiting.push(index); }
        p.known.push(known);
    }
    loop {
        var kept: i64 = 0;
        for i in 0..waiting.len {
            let index = waiting[i];
            let summary = p.summaries[index];
            var is_pure = true;
            var acts = false;
            // Calls to imports and indirect calls already act.
            for target in p.called[summary.first..summary.end] {
                let called = target - module.imports.len;
                if !p.known[called].is_pure { is_pure = false; }
                if p.known[called].acts { acts = true; }
            }
            p.known[index].is_pure = is_pure;
            p.known[index].acts = acts;
            if !is_pure && !acts { waiting[kept] = index; kept += 1; }
        }
        if kept == waiting.len { return; }
        waiting.resize(kept);
    }
}

// Finds the functions that only make values. One that may call itself is none of them.
fn findPure(module: const wasm::Module&, p: Pass&) {
    addSummaries(module, p);
    for function, index in module.functions {
        if !current(p, index, function.body) {
            let readable = function.body.len != 0 && read(module, p, index);
            summarize(module, p, index, readable);
        }
    }
    finishPure(module, p);
}

inline fn isLive(p: const Pass&, local: u32) -> bool { return (p.live[(local >> 6) as i64] >> (local & 63) & 1) != 0; }
inline fn setLive(p: Pass&, local: u32) { p.live[(local >> 6) as i64] |= (1 as u64) << (local & 63); }
inline fn setDead(p: Pass&, local: u32) { p.live[(local >> 6) as i64] &= ~((1 as u64) << (local & 63)); }
fn noneLive(p: Pass&) { for &word in p.live { word = 0; } }
fn copyLive(p: Pass&, from: const u64[>..<]&, first: i64) { for i in 0..p.words { p.live[i] = from[first + i]; } }

fn loopSet(p: const Pass&, at: i64) -> i64 {
    var low: i64 = 0;
    var high = p.loops.len;
    while low < high {
        let middle = low + (high - low) / 2;
        if p.loops[middle].at < at { low = middle + 1; } else { high = middle; }
    }
    return p.loops[low].set;
}
// Adds the locals that are read after a jump to this construct.
fn addTarget(p: Pass&, target: i64) {
    if target == no_step { return; }
    if p.steps[target].opcode == wasm::OP_loop {
        let first = loopSet(p, target);
        for i in 0..p.words { p.live[i] |= p.loop_sets[first + i]; }
        return;
    }
    let first = p.steps[target].depth * 2 * p.words;
    for i in 0..p.words { p.live[i] |= p.around[first + i]; }
}

// Whether these steps can go away: they do nothing that is seen later.
fn isUnseen(p: const Pass&, first: i64, last: i64) -> bool {
    if p.acting[last + 1] != p.acting[first] { return false; }
    for at in first..last + 1 {
        let step = p.steps[at];
        if (step.opcode == wasm::OP_local_set || step.opcode == wasm::OP_local_tee) && isLive(p, step.operand) { return false; }
        // A flat owner check has no `local.tee`; keep it and any enclosing construct while its slot stays live.
        if step.opcode == wasm::OP_unreachable_ && !step.acts {
            if at >= 5 &&
                p.steps[at - 1].opcode == wasm::OP_if_ && p.steps[at - 2].opcode == wasm::OP_i32_ne &&
                p.steps[at - 4].opcode == wasm::OP_i32_load && !isOtherMemory(p, p.steps[at - 4]) &&
                offsetOf(p, p.steps[at - 4]) == rt::flat_owner_base + rt::entry_generation &&
                p.steps[at - 5].opcode != wasm::OP_local_tee && !isUnreadSlot(p, at - 4) {
                return false;
            }
            let is_view, handle, slot, _, _ = viewExtentCheckAt(p, at);
            if is_view && (isLive(p, handle) || isLive(p, slot)) { return false; }
        }
        if step.jumps && step.target < first { return false; }
    }
    return true;
}
fn remove(p: Pass&, first: i64, last: i64) { for i in first..last + 1 { p.removed[i] = true; } }

// The call whose results are written or dropped by the steps up to this one, or `no_step`.
fn callBefore(p: const Pass&, at: i64) -> i64 {
    var call = at - 1;
    while call >= 0 && (p.steps[call].opcode == wasm::OP_local_set || p.steps[call].opcode == wasm::OP_drop) { call -= 1; }
    if call < 0 { return no_step; }
    return if p.steps[call].pushes > 1 && at - call <= p.steps[call].pushes { call } else { no_step };
}

inline fn allOf(count: i64) -> u64 { return if count >= 64 { ~(0 as u64) } else { ((1 as u64) << (count as u32)) - 1 }; }

// Only some values that leave the function here are needed.
fn leaveUnneeded(p: Pass&, at: i64, results: i64, needed: u64) {
    let step = p.steps[at];
    if !step.leaves || needed == allOf(results) { return; }
    for i in 0..results {
        let is_needed = (needed >> (i as u32) & 1) != 0;
        let value = p.leaving[step.leaving + i];
        if value.call != no_step {
            if !p.passed_on[value.call] {
                p.passed_on[value.call] = true;
                p.needed[value.call] = allOf(p.steps[value.call].pushes);
            }
            if !is_needed { p.needed[value.call] &= ~((1 as u64) << (value.part as u32)); }
        } else if !is_needed {
            let last = if i + 1 < results { p.leaving[step.leaving + i + 1].first } else { at };
            p.unneeded.push(Unneeded { first: value.first, last: last - 1 });
        }
    }
}

// Whether this step only takes a result of a call before it.
inline fn isTaken(p: const Pass&, at: i64) -> bool {
    return at < p.steps.len && !p.removed[at] && (p.steps[at].opcode == wasm::OP_local_set || p.steps[at].opcode == wasm::OP_drop);
}

// Goes backwards over the body once. Returns whether a loop reads more than was known.
fn mark(module: const wasm::Module&, p: Pass&, results: i64, needed: u64) -> bool {
    let count = p.steps.len;
    p.removed.clear();
    p.removed.resize(count, false);
    p.dropped.clear();
    p.dropped.resize(count, false);
    p.drop_after.clear();
    p.drop_after.resize(count, false);
    p.narrowed.clear();
    p.narrowed.resize(count, false);
    p.passed_on.clear();
    p.passed_on.resize(count, false);
    p.needed.resize(count, 0);
    p.unneeded.clear();
    noneLive(p);
    var grew = false;
    var at = count - 1;
    while at >= 0 {
        // A result that nobody needs ends here.
        if p.unneeded.len != 0 {
            var gone = false;
            for i in 0..p.unneeded.len {
                let value = p.unneeded[i];
                if value.last != at { continue; }
                p.unneeded[i] = p.unneeded[p.unneeded.len - 1];
                p.unneeded.pop();
                if isUnseen(p, value.first, at) {
                    remove(p, value.first, at);
                    at = value.first - 1;
                    gone = true;
                } else { p.drop_after[at] = true; }
                break;
            }
            if gone { continue; }
        }
        if p.has_shorts && p.shorts[at] != Short.no {
            if p.shorts[at] == Short.gone { p.removed[at] = true; } else { noneLive(p); }
            at -= 1;
            continue;
        }
        let step = p.steps[at];
        let opcode = step.opcode;
        if opcode == wasm::OP_local_get {
            setLive(p, step.operand);
        } else if opcode == wasm::OP_local_set || opcode == wasm::OP_drop {
            if opcode == wasm::OP_local_set && isLive(p, step.operand) {
                setDead(p, step.operand);
            } else {
                if callBefore(p, at) == no_step && isUnseen(p, step.first, at) {
                    remove(p, step.first, at);
                    at = step.first - 1;
                    continue;
                }
                p.dropped[at] = true;
            }
        } else if opcode == wasm::OP_local_tee {
            if isLive(p, step.operand) { setDead(p, step.operand); } else { p.removed[at] = true; }
        } else if opcode == wasm::OP_end {
            if step.begin == no_step {
                noneLive(p);
                leaveUnneeded(p, at, results, needed);
            } else {
                if step.pushes == 0 {
                    // A check alone only goes away when it looks for the array that nobody reads.
                    var can_go = true;
                    if p.steps[step.begin].opcode == wasm::OP_if_ && at == step.begin + 2 && p.steps[at - 1].opcode == wasm::OP_unreachable_ {
                        can_go = false;
                        for i in step.first..step.begin { if p.steps[i].opcode == wasm::OP_local_tee || isUnreadSlot(p, i) { can_go = true; } }
                    }
                    if can_go && isUnseen(p, step.first, at) {
                        remove(p, step.first, at);
                        at = step.first - 1;
                        continue;
                    }
                }
                let first = step.depth * 2 * p.words;
                for i in 0..p.words { p.around[first + i] = p.live[i]; }
            }
        } else if opcode == wasm::OP_else_ {
            let first = step.depth * 2 * p.words;
            for i in 0..p.words {
                p.around[first + p.words + i] = p.live[i];
                p.live[i] = p.around[first + i];
            }
        } else if opcode == wasm::OP_if_ {
            let first = step.depth * 2 * p.words + (if step.has_else { p.words } else { 0 });
            for i in 0..p.words { p.live[i] |= p.around[first + i]; }
        } else if opcode == wasm::OP_loop {
            let first = loopSet(p, at);
            for i in 0..p.words {
                if (p.live[i] & ~p.loop_sets[first + i]) != 0 {
                    p.loop_sets[first + i] |= p.live[i];
                    grew = true;
                }
            }
        } else if opcode == wasm::OP_br || opcode == wasm::OP_br_if {
            if opcode == wasm::OP_br { noneLive(p); }
            addTarget(p, step.target);
            leaveUnneeded(p, at, results, needed);
        } else if opcode == wasm::OP_br_table {
            noneLive(p);
            // `targets` go on until those of the next table.
            var next = step.operand as i64;
            let end = next + tableLength(p, step);
            while next < end { addTarget(p, p.targets[next]); next += 1; }
        } else if opcode == wasm::OP_return_ {
            noneLive(p);
            leaveUnneeded(p, at, results, needed);
        } else if opcode == wasm::OP_unreachable_ {
            noneLive(p);
        } else if opcode == wasm::OP_call {
            if step.pushes == 0 {
                if isUnseen(p, step.first, at) {
                    remove(p, step.first, at);
                    at = step.first - 1;
                    continue;
                }
            } else if step.pushes <= 64 && (step.pushes > 1 || p.passed_on[at]) {
                // The last results can go to locals while the first ones leave the function.
                let all = allOf(step.pushes);
                var read_ = if p.passed_on[at] { p.needed[at] } else { all };
                var users: i64 = 0;
                while users < step.pushes && isTaken(p, at + 1 + users) {
                    if p.dropped[at + 1 + users] { read_ &= ~((1 as u64) << (((step.pushes as i64) - 1 - users) as u32)); }
                    users += 1;
                }
                if read_ == 0 && isUnseen(p, step.first, at) {
                    remove(p, at + 1, at + users);
                    remove(p, step.first, at);
                    at = step.first - 1;
                    continue;
                }
                if read_ != all {
                    p.narrowed[at] = true;
                    p.needed[at] = read_;
                }
            }
        }
        at -= 1;
    }
    return grew;
}
fn tableLength(p: const Pass&, step: Step) -> i64 {
    var at: i64 = step.at + 1;
    let count, _ = wasm::codeU32(p.code[..], at);
    return (count as i64) + 1;
}

// Tools count calls of the runtime by its names, for example to show that a function makes no arrays.
fn isRuntime(module: const wasm::Module&, function: u32) -> bool {
    if function >= module.names.len || !module.names[function].present { return false; }
    let name = wasm::text(module, module.names[function].text);
    let start = "runtime.";
    return name.len > start.len && name[..start.len] == start;
}

// The function that returns at least these results, and which ones it returns.
recursive fn copyFor(module: wasm::Module&, p: Pass&, called: u32, wanted: u64, asked: Asked) -> u32, u64 {
    let index = called - module.imports.len;
    if index < 0 { return called, ~(0 as u64); }
    let signature = module.signatures[module.functions[index].signature];
    let count = signature.results.len;
    let all = allOf(count);
    let size = module.functions[index].body.len;
    var needed = wanted;
    if size > exact_limit && asked.count == 0 {
        // The number of the first results with all that are needed, in a few steps.
        var first: i64 = 0;
        while (needed >> (first as u32)) != 0 { first += 1; if first == 64 { break; } }
        needed = allOf(if first <= 3 { first } else if first <= 5 { 5 } else if first <= 8 { 8 } else { count });
        if first > count || needed > all { needed = all; }
        if (wanted & p.given[index]) == 0 { needed &= ~p.given[index]; }
    }
    if needed == all && asked.count == 0 { return called, all; }
    var next = p.known[index].first_copy;
    while next != 0 {
        let copy = p.copies[next - 1];
        if copy.needed == needed && isSame(copy.asked, asked) { return copy.index, needed; }
        next = copy.next;
    }
    // Little is left of a copy for some constructors.
    // One without what callers have anyway takes the place of the function.
    let expected = if isWithoutGiven(p, index, needed, asked, all) { 0 } else if asked.count == 0 { size } else { size / 8 };
    if size == 0 || p.copied + expected > p.may_copy || isRuntime(module, called) {
        if asked.count != 0 { return copyFor(module, p, called, wanted, Asked {}); }
        let rest = all & ~p.given[index];
        if needed != rest && p.given[index] != 0 && (wanted & p.given[index]) == 0 { return copyFor(module, p, called, rest, asked); }
        return called, all;
    }
    p.copied += expected;
    var params: u8[>..<] = [];
    params.append(wasm::types(module, signature.params));
    var kept: u8[>..<] = [];
    for i in 0..count {
        if (needed >> (i as u32) & 1) != 0 { kept.push(module.types[signature.results.start + i]); }
    }
    let made = wasm::addFunction(module, wasm::signature(module, params[..], kept[..]));
    module.functions[module.functions.len - 1].separate = module.functions[index].separate;
    module.functions[module.functions.len - 1].effect_handler = module.functions[index].effect_handler;
    module.functions[module.functions.len - 1].arrays = module.functions[index].arrays;
    module.functions[module.functions.len - 1].addresses = module.functions[index].addresses;
    if called < module.names.len && module.names[called].present {
        var name: u8[>..<] = [];
        name.append("part.");
        name.append(wasm::text(module, module.names[called].text));
        wasm::setName(module, made, name[..]);
    }
    p.copies.push(Copy { function: index, needed: needed, asked: asked, index: made, next: p.known[index].first_copy });
    p.known[index].first_copy = p.copies.len as! u32;
    return made, needed;
}

// Whether this copy returns all results but those that are the same as a parameter.
fn isWithoutGiven(p: const Pass&, index: i64, needed: u64, asked: Asked, all: u64) -> bool {
    return asked.count == 0 && p.given[index] != 0 && needed == all & ~p.given[index];
}

fn isSame(left: Asked, right: Asked) -> bool {
    if left.count != right.count { return false; }
    for i in 0..left.count { if left.values[i] != right.values[i] { return false; } }
    return true;
}
// Adds a constant in its place. Returns false if there is no room.
fn addAsked(asked: Asked&, value: u32) -> bool {
    var at: i64 = 0;
    while at < asked.count && asked.values[at] < value { at += 1; }
    if at < asked.count && asked.values[at] == value { return true; }
    if asked.count == most_asked { return false; }
    var from = asked.count;
    while from > at { asked.values[from] = asked.values[from - 1]; from -= 1; }
    asked.values[at] = value;
    asked.count += 1;
    return true;
}
fn isAsked(asked: Asked, value: u32) -> bool {
    for i in 0..asked.count { if asked.values[i] == value { return true; } }
    return false;
}

// The value of a constant of 32 bits.
fn constantOf(p: const Pass&, at: i64) -> u32 {
    var bits: u64 = 0;
    var shift: u32 = 0;
    for byte in p.code[p.steps[at].at + 1..p.steps[at].end] {
        bits |= ((byte & 0x7f) as u64) << shift;
        shift += 7;
        if (byte & 0x80) == 0 && (byte & 0x40) != 0 && shift < 32 { bits |= (0xffffffff as u64) << shift; }
    }
    return (bits & 0xffffffff) as u32;
}

// Records only `elses` and `ends` of constructs (used by `given` which does not read `leads`/`lead_of`).
fn findConstructEnds(p: Pass&) {
    let count = p.steps.len;
    p.elses.clear();
    p.elses.resize(count, no_step);
    p.ends.clear();
    p.ends.resize(count, no_step);
    for step, at in p.steps {
        if step.begin != no_step {
            if step.opcode == wasm::OP_else_ { p.elses[step.begin] = at; } else { p.ends[step.begin] = at; }
        }
    }
}

// Where constructs go on and end, and which steps make a first result.
fn findEnds(p: Pass&, results: i64) {
    let count = p.steps.len;
    p.elses.clear();
    p.elses.resize(count, no_step);
    p.ends.clear();
    p.ends.resize(count, no_step);
    p.leads.clear();
    p.leads.resize(count, false);
    p.seen_ready = false;
    p.lead_of.clear();
    p.lead_of.resize(count, no_step);
    p.walk = 0;
    for step, at in p.steps {
        if step.begin != no_step {
            if step.opcode == wasm::OP_else_ { p.elses[step.begin] = at; } else { p.ends[step.begin] = at; }
        }
        if !step.leaves || results == 0 { continue; }
        let value = p.leaving[step.leaving];
        let next = if results > 1 { p.leaving[step.leaving + 1].first } else { at };
        if value.call != no_step || next != value.first + 1 { continue; }
        p.leads[value.first] = true;
        for i in 1..results {
            let other = p.leaving[step.leaving + i];
            let end = if i + 1 < results { p.leaving[step.leaving + i + 1].first } else { at };
            if other.call == no_step && end == other.first + 1 { p.lead_of[other.first] = value.first; }
        }
    }
}
fn ensureSeen(p: Pass&) {
    if p.seen_ready { return; }
    p.seen_ready = true;
    p.seen.clear();
    p.seen.resize(p.steps.len * (most_places + 1), 0);
    p.walk = 0;
}
// Where a jump out of a construct, or to the start of a loop, goes on.
fn after(p: const Pass&, target: i64) -> i64 {
    if p.steps[target].opcode == wasm::OP_loop { return target + 1; }
    return p.ends[target] + 1;
}

// A walk over all steps that a value in a local can reach.
struct Visit { at: i64, place: i64 }
fn visit(p: Pass&, waiting: Visit[>..<]&, at: i64, place: i64) {
    let i = at * (most_places + 1) + place;
    if at >= p.steps.len || p.seen[i] == p.walk { return; }
    p.seen[i] = p.walk;
    waiting.push(Visit { at: at, place: place });
}
// Goes on with the steps that can come after this one.
fn visitNext(p: Pass&, waiting: Visit[>..<]&, at: i64, place: i64) {
    let step = p.steps[at];
    let opcode = step.opcode;
    if opcode == wasm::OP_br {
        if step.target != no_step { visit(p, waiting, after(p, step.target), place); }
    } else if opcode == wasm::OP_br_table {
        for i in 0..tableLength(p, step) { visit(p, waiting, after(p, p.targets[(step.operand as i64) + i]), place); }
    } else if opcode == wasm::OP_else_ {
        visit(p, waiting, p.ends[step.begin] + 1, place);
    } else if opcode != wasm::OP_return_ && opcode != wasm::OP_unreachable_ {
        if opcode == wasm::OP_br_if && step.target != no_step { visit(p, waiting, after(p, step.target), place); }
        if opcode == wasm::OP_if_ { visit(p, waiting, (if p.elses[at] != no_step { p.elses[at] } else { p.ends[at] }) + 1, place); }
        visit(p, waiting, at + 1, place);
    }
}
// The next step that stays, or the number of steps.
fn staying(p: const Pass&, from: i64) -> i64 {
    var at = from;
    while at < p.steps.len && p.removed[at] { at += 1; }
    return at;
}

// The locals that hold the first result of a call.
struct Places { locals: u32[4] = [0; 4], used: i64 = 0 }
// Finds the constants that the local is compared with after a step. Returns false if anything else is done with it.
fn findAsked(p: Pass&, start: i64, local: u32, asked: Asked&, held: Places&) -> bool {
    ensureSeen(p);
    var places: u32[4] = [0; 4];
    var used: i64 = 1;
    places[0] = local;
    var waiting: Visit[>..<] = [];
    p.walk += 1;
    visit(p, waiting, start, 0);
    var steps: i64 = 0;
    while waiting.len != 0 {
        let now = waiting[waiting.len - 1];
        waiting.pop();
        steps += 1;
        if steps > most_asked_steps { return false; }
        let at = now.at;
        let step = p.steps[at];
        if p.removed[at] { visit(p, waiting, at + 1, now.place); continue; }
        let opcode = step.opcode;
        if opcode == wasm::OP_local_get && step.operand == places[now.place] {
            var user = at + 1;
            while user < p.steps.len && p.removed[user] { user += 1; }
            if user + 1 >= p.steps.len { return false; }
            let next = p.steps[user];
            if p.leads[at] {
                // It is the first result of this function as well.
                if p.asked.count == 0 { return false; }
                for i in 0..p.asked.count { if !addAsked(asked, p.asked.values[i]) { return false; } }
            } else if next.opcode == wasm::OP_i32_eqz {
                if !addAsked(asked, 0) { return false; }
            } else if next.opcode == wasm::OP_local_set {
                if !p.dropped[user] {
                    var place: i64 = 0;
                    while place < used && places[place] != next.operand { place += 1; }
                    if place == most_places { return false; }
                    if place == used { places[place] = next.operand; used += 1; }
                    visit(p, waiting, user + 1, place);
                    if places[now.place] == next.operand { continue; }
                }
                visit(p, waiting, user + 1, now.place);
                continue;
            } else if next.opcode == wasm::OP_br_table {
                if !askTable(p, next, 0, asked) { return false; }
            } else if next.opcode == wasm::OP_i32_const {
                let value = constantOf(p, user);
                let compared = p.steps[user + 1].opcode;
                if compared == wasm::OP_i32_eq || compared == wasm::OP_i32_ne {
                    if !addAsked(asked, value) { return false; }
                } else if compared == wasm::OP_i32_sub && user + 2 < p.steps.len && p.steps[user + 2].opcode == wasm::OP_br_table {
                    if !askTable(p, p.steps[user + 2], value, asked) { return false; }
                } else { return false; }
            } else { return false; }
        } else if (opcode == wasm::OP_local_set || opcode == wasm::OP_local_tee) && step.operand == places[now.place] {
            continue;
        }
        visitNext(p, waiting, at, now.place);
    }
    held.locals = places;
    held.used = used;
    return asked.count != 0;
}
// A jump table asks about the numbers that do not go where all others go.
fn askTable(p: const Pass&, step: Step, base: u32, asked: Asked&) -> bool {
    let first = step.operand as i64;
    let last = tableLength(p, step) - 1;
    for i in 0..last {
        if p.targets[first + i] != p.targets[first + last] && !addAsked(asked, ((base as u64 + (i as u64)) & 0xffffffff) as u32) { return false; }
    }
    return true;
}

// Goes on after a comparison of the first result with a constant, only for the case that they differ. Returns false if the
// steps after it do not decide right away where to go.
fn visitUnequal(p: Pass&, waiting: Visit[>..<]&, compared: i64, place: i64) -> bool {
    // Whether the condition is true if they are the same.
    var is_equal = p.steps[compared].opcode != wasm::OP_i32_ne;
    var at = staying(p, compared + 1);
    while at < p.steps.len && p.steps[at].opcode == wasm::OP_i32_eqz { is_equal = !is_equal; at = staying(p, at + 1); }
    if at == p.steps.len { return false; }
    let step = p.steps[at];
    if step.opcode == wasm::OP_br_if {
        if is_equal { visit(p, waiting, at + 1, place); }
        else if step.target != no_step { visit(p, waiting, after(p, step.target), place); }
        return true;
    }
    if step.opcode != wasm::OP_if_ { return false; }
    if !is_equal { visit(p, waiting, at + 1, place); }
    else { visit(p, waiting, (if p.elses[at] != no_step { p.elses[at] } else { p.ends[at] }) + 1, place); }
    return true;
}
// Whether another result in this local is only read where the first result is one of the constants. The last constructor
// of a match is often not compared, and still its fields are read.
fn isOnlyReadIfAsked(p: Pass&, start: i64, held: Places, field: u32) -> bool {
    ensureSeen(p);
    var waiting: Visit[>..<] = [];
    p.walk += 1;
    visit(p, waiting, start, 0);
    var steps: i64 = 0;
    while waiting.len != 0 {
        let now = waiting[waiting.len - 1];
        waiting.pop();
        steps += 1;
        if steps > most_asked_steps { return false; }
        let at = now.at;
        let step = p.steps[at];
        if p.removed[at] { visit(p, waiting, at + 1, now.place); continue; }
        let opcode = step.opcode;
        if (opcode == wasm::OP_local_set || opcode == wasm::OP_local_tee) && step.operand == field { continue; }
        if opcode == wasm::OP_local_get && step.operand == field {
            // It can leave the function together with the first result.
            let lead = p.lead_of[at];
            if now.place == no_place || p.asked.count == 0 || lead == no_step || p.steps[lead].opcode != wasm::OP_local_get || p.steps[lead].operand != held.locals[now.place] { return false; }
        }
        if now.place != no_place && opcode == wasm::OP_local_get && step.operand == held.locals[now.place] {
            let user = staying(p, at + 1);
            if user < p.steps.len {
                let next = p.steps[user];
                if next.opcode == wasm::OP_i32_eqz {
                    if visitUnequal(p, waiting, user, now.place) { continue; }
                } else if next.opcode == wasm::OP_local_set && !p.dropped[user] {
                    if next.operand == field { continue; }
                    // One of the places is enough to follow.
                    var place: i64 = 0;
                    while place < held.used && held.locals[place] != next.operand { place += 1; }
                    if place == held.used { return false; }
                    visit(p, waiting, user + 1, place);
                    continue;
                } else if next.opcode == wasm::OP_br_table || (next.opcode == wasm::OP_i32_const && p.steps[user + 1].opcode == wasm::OP_i32_sub && p.steps[user + 2].opcode == wasm::OP_br_table) {
                    let table = if next.opcode == wasm::OP_br_table { next } else { p.steps[user + 2] };
                    visit(p, waiting, after(p, p.targets[(table.operand as i64) + tableLength(p, table) - 1]), now.place);
                    continue;
                } else if next.opcode == wasm::OP_i32_const && (p.steps[user + 1].opcode == wasm::OP_i32_eq || p.steps[user + 1].opcode == wasm::OP_i32_ne) {
                    if visitUnequal(p, waiting, user + 1, now.place) { continue; }
                }
            }
        }
        let is_lost = now.place != no_place && (opcode == wasm::OP_local_set || opcode == wasm::OP_local_tee) && step.operand == held.locals[now.place];
        visitNext(p, waiting, at, if is_lost { no_place } else { now.place });
    }
    return true;
}

// Where the results leave the function whose first one is made at `start`, or 0 if something else can happen until then.
fn leavesAt(p: const Pass&, start: i64) -> i64 {
    var end = start + 1;
    while end < p.steps.len && !p.steps[end].leaves { end += 1; }
    if end == p.steps.len || p.steps[end].depth != p.steps[start].depth || p.acting[end] != p.acting[start] { return 0; }
    for step in p.steps[start..end] { if step.jumps { return 0; } }
    return end;
}

// Whether the constant at this step becomes the first result while nothing else happens. `last` is the end of what only
// comes after it.
fn answersAt(p: const Pass&, start: i64) -> bool, i64 {
    if p.steps[start].opcode != wasm::OP_i32_const { return false, 0; }
    if p.leads[start] {
        let end = leavesAt(p, start);
        if end == 0 { return false, 0; }
        // The end of the function stays.
        return true, if p.steps[end].opcode == wasm::OP_end { end } else { end + 1 };
    }
    if start + 1 >= p.steps.len || p.steps[start + 1].opcode != wasm::OP_local_set { return false, 0; }
    var place = p.steps[start + 1].operand;
    var last: i64 = 0;
    var at = start + 2;
    for _ in 0..200 {
        if at >= p.steps.len { return false, 0; }
        let step = p.steps[at];
        if step.opcode == wasm::OP_local_get {
            if p.leads[at] { return step.operand == place && last != 0 && leavesAt(p, at) != 0, last; }
            if step.operand == place && at + 1 < p.steps.len && p.steps[at + 1].opcode == wasm::OP_local_set {
                place = p.steps[at + 1].operand;
                at += 2;
                continue;
            }
        } else if step.opcode == wasm::OP_local_set {
            if step.operand == place { return false, 0; }
        } else if step.opcode == wasm::OP_br {
            if step.target == no_step { return false, 0; }
            if last == 0 { last = at + 1; }
            let next = after(p, step.target);
            if next <= at { return false, 0; }
            at = next;
            continue;
        } else if step.opcode == wasm::OP_end || step.opcode == wasm::OP_else_ {
            if step.pushes != 0 { return false, 0; }
            if last == 0 { last = at; }
            if step.opcode == wasm::OP_else_ { at = p.ends[step.begin] + 1; continue; }
        } else if step.acts || step.jumps || step.opcode == wasm::OP_if_ || step.opcode == wasm::OP_call || step.opcode == wasm::OP_unreachable_ ||
            (step.opcode == wasm::OP_local_tee && step.operand == place) { return false, 0; }
        at += 1;
    }
    return false, 0;
}

fn countActing(module: const wasm::Module&, p: Pass&, index: i64) {
    p.acting.clear();
    p.acting.push(0);
    for step, i in p.steps {
        var acts = step.acts;
        if step.opcode == wasm::OP_call { acts = module.functions[index].prepares || step.operand < module.imports.len || !p.known[step.operand - module.imports.len].is_pure; }
        p.acting.push(p.acting[i] + (if acts { 1 } else { 0 }));
    }
}

// Returns 0 if ineligible/unreadable, 1 if candidate (waiting), 2 if Answers.yes.
fn checkAnswersOne(module: const wasm::Module&, p: Pass&, index: i64) -> u32 {
    let results = module.signatures[module.functions[index].signature].results;
    if results.len < 2 || results.len > 64 || module.types[results.start] != wasm::VT_i32 || module.functions[index].body.len == 0 { return 0; }
    if !read(module, p, index) { return 0; }
    findEnds(p, results.len);
    countActing(module, p, index);
    var found: Asked = Asked {};
    for at in 0..p.steps.len {
        let answers, _ = answersAt(p, at);
        if answers && !addAsked(found, constantOf(p, at)) { break; }
        if found.count >= least_answers { break; }
    }
    return if found.count >= least_answers { 2 } else { 1 };
}

fn finishAnswers(module: const wasm::Module&, p: Pass&, waiting: const i64[:]) {
    for _ in 0..3 {
        var grew = false;
        for index in waiting {
            if p.known[index].answers == Answers.yes { continue; }
            let summary = p.summaries[index];
            let results = module.signatures[module.functions[index].signature].results.len;
            for target in p.called[summary.first..summary.end] {
                if target < module.imports.len || target >= module.imports.len + module.functions.len { continue; }
                let called = target - module.imports.len;
                if p.known[called].answers != Answers.yes || module.signatures[module.functions[called].signature].results.len != results { continue; }
                p.known[index].answers = Answers.yes;
                grew = true;
                break;
            }
        }
        if !grew { break; }
    }
}

// Finds the functions with a constant as their first result in several places, and those that give on the results of one.
fn findAnswers(module: const wasm::Module&, p: Pass&) {
    var waiting: i64[>..<] = [];
    for index in 0..module.functions.len {
        let kind = checkAnswersOne(module, p, index);
        if kind == 2 { p.known[index].answers = Answers.yes; }
        else if kind == 1 { waiting.push(index); }
    }
    finishAnswers(module, p, waiting[..]);
}

// Finds where a copy for some constructors can leave early.
fn findShorts(p: Pass&) {
    p.shorts.clear();
    p.shorts.resize(p.steps.len, Short.no);
    p.has_shorts = false;
    for at in 0..p.steps.len {
        if p.shorts[at] != Short.no { continue; }
        let answers, last = answersAt(p, at);
        if !answers { continue; }
        let value = constantOf(p, at);
        if isAsked(p.asked, value) { continue; }
        if !p.has_shorts { p.other = value; p.has_shorts = true; }
        p.shorts[at] = Short.leaves;
        p.steps[at].jumps = true;
        p.steps[at].target = no_step as! i32;
        for i in at + 1..last { p.shorts[i] = Short.gone; }
    }
}

// What the first result of a call is asked about, or nothing if all of it is needed.
fn askedOf(module: const wasm::Module&, p: Pass&, at: i64, needed: u64) -> Asked {
    let step = p.steps[at];
    var asked = Asked {};
    // A copy without any fields is short as it is.
    if (needed & 1) == 0 || needed == 1 || step.pushes < 2 || step.operand < module.imports.len || p.known[step.operand - module.imports.len].answers != Answers.yes { return asked; }
    var users: i64 = 0;
    while users < step.pushes && isTaken(p, at + 1 + users) { users += 1; }
    if users == step.pushes {
        let taker = p.steps[at + users];
        var held = Places {};
        if taker.opcode != wasm::OP_local_set || p.dropped[at + users] || !findAsked(p, at + users + 1, taker.operand, asked, held) { return Asked {}; }
        for user in at + 1..at + users {
            if p.dropped[user] { continue; }
            if p.steps[user].operand == taker.operand || !isOnlyReadIfAsked(p, at + users + 1, held, p.steps[user].operand) { return Asked {}; }
        }
        return asked;
    }
    if !p.passed_on[at] || p.asked.count == 0 { return asked; }
    // The first result leaves right away, and the others only leave with it.
    var end = at + users + 1;
    while end < p.steps.len && !p.steps[end].leaves {
        let opcode = p.steps[end].opcode;
        if opcode != wasm::OP_local_get && opcode != wasm::OP_i32_const && opcode != wasm::OP_i64_const { return asked; }
        end += 1;
    }
    if end == p.steps.len { return asked; }
    let first = p.leaving[p.steps[end].leaving];
    return if first.call == at && first.part == 0 { p.asked } else { asked };
}

// The results of a call through the table or of a construct with more than one.
fn resultsOf(module: const wasm::Module&, p: const Pass&, step: Step) -> wasm::Range {
    if step.opcode == wasm::OP_call_indirect { return module.signatures[step.operand].results; }
    var at: i64 = p.steps[step.begin].at + 1;
    let signature, _ = wasm::codeU32(p.code[..], at);
    return module.signatures[signature].results;
}

// Finds what the narrowed calls call. Results that nobody needs can be under others that leave the function. New locals take
// them all then.
fn chooseCallees(module: wasm::Module&, p: Pass&) {
    let before = p.kinds.len;
    p.callees.clear();
    p.callees.resize(p.steps.len, Callee {});
    for i in 0..p.steps.len {
        if p.removed[i] || p.steps[i].opcode != wasm::OP_call { continue; }
        let step = p.steps[i];
        if !p.narrowed[i] { p.needed[i] = allOf(step.pushes); }
        let asked = if step.pushes > 64 { Asked {} } else { askedOf(module, p, i, p.needed[i]) };
        if asked.count == 0 && !p.narrowed[i] { continue; }
        p.narrowed[i] = true;
        let index, given = copyFor(module, p, step.operand, p.needed[i], asked);
        var callee = Callee { index: index, given: given, .. };
        if p.passed_on[i] && given != p.needed[i] {
            callee.first = p.kinds.len;
            let results = calledSignature(module, step.operand).results;
            for part in 0..(step.pushes as i64) {
                if (given >> (part as u32) & 1) != 0 { p.kinds.push(module.types[results.start + part]); }
            }
        }
        p.callees[i] = callee;
    }
    // A construct and a call through the table give all results, so that those which nobody needs go away after it.
    for i in 0..p.steps.len {
        let step = p.steps[i];
        if p.removed[i] || !p.passed_on[i] || step.opcode == wasm::OP_call || step.pushes > 64 || p.needed[i] == allOf(step.pushes) { continue; }
        if p.has_shorts && !p.reached[i] { continue; }
        p.callees[i] = Callee { given: allOf(step.pushes), first: p.kinds.len, .. };
        p.kinds.append(wasm::types(module, resultsOf(module, p, step)));
    }
    if p.has_shorts {
        p.number = p.kinds.len;
        p.kinds.push(wasm::VT_i32);
    }
    p.added = p.kinds.len - before;
}

// Writes the types of the locals that are still in use, and finds their new numbers.
fn placeLocals(p: Pass&) {
    p.places.clear();
    p.places.resize(p.kinds.len, 0);
    for i in 0..p.steps.len {
        let step = p.steps[i];
        if p.removed[i] || p.dropped[i] { continue; }
        if step.opcode == wasm::OP_local_get || step.opcode == wasm::OP_local_set || step.opcode == wasm::OP_local_tee { p.places[step.operand] = 1; }
    }
    for i in p.kinds.len - p.added..p.kinds.len { p.places[i] = 1; }
    var kept: u8[>..<] = [];
    for i in 0..p.kinds.len {
        if i >= p.params {
            if p.places[i] == 0 { continue; }
            kept.push(p.kinds[i]);
        }
        p.places[i] = (if i < p.params { i } else { p.params + kept.len - 1 }) as! u32;
    }
    var groups: u64 = 0;
    for kind, i in kept { if i == 0 || kind != kept[i - 1] { groups += 1; } }
    wasm::uleb(p.out, groups);
    var run: i64 = 0;
    for kind, i in kept {
        run += 1;
        if i + 1 == kept.len || kind != kept[i + 1] {
            wasm::uleb(p.out, run as! u64);
            wasm::byte(p.out, kind);
            run = 0;
        }
    }
}

// Takes all results of a call into the new locals, and puts back the ones in `kept`.
fn writeSelected(p: Pass&, callee: Callee, kept: u64) {
    var count: i64 = 0;
    for part in 0..64 { if (callee.given >> (part as u32) & 1) != 0 { count += 1; } }
    for i in 0..count { wasm::localOp(p.out, wasm::OP_local_set, p.places[callee.first + count - 1 - i]); }
    var place = callee.first;
    for part in 0..64 {
        if (callee.given >> (part as u32) & 1) == 0 { continue; }
        if (kept >> (part as u32) & 1) != 0 { wasm::localOp(p.out, wasm::OP_local_get, p.places[place]); }
        place += 1;
    }
}

// Gives a constructor that nobody asks about, with zeros for all else.
fn writeShort(module: const wasm::Module&, p: Pass&, results: wasm::Range, needed: u64) {
    wasm::byte(p.out, wasm::OP_i32_const);
    wasm::sleb(p.out, p.other as! i32);
    for i in 1..results.len {
        if (needed >> (i as u32) & 1) == 0 { continue; }
        let kind = module.types[results.start + i];
        if kind == wasm::VT_i32 || kind == wasm::VT_i64 {
            wasm::byte(p.out, if kind == wasm::VT_i32 { wasm::OP_i32_const } else { wasm::OP_i64_const });
            wasm::byte(p.out, 0);
            continue;
        }
        if kind == wasm::VT_v128 {
            wasm::byte(p.out, wasm::OP_prefix_fd);
            wasm::uleb(p.out, 12);
            for _ in 0..16 { wasm::byte(p.out, 0); }
            continue;
        }
        wasm::byte(p.out, if kind == wasm::VT_f32 { wasm::OP_f32_const } else { wasm::OP_f64_const });
        for _ in 0..(if kind == wasm::VT_f32 { 4 } else { 8 }) { wasm::byte(p.out, 0); }
    }
    wasm::byte(p.out, wasm::OP_return_);
}
// Whether a jump out of a construct only leads to a constructor that nobody asks about.
fn isShort(p: const Pass&, target: i64) -> bool { return p.is_short[target]; }
fn findShortTargets(p: Pass&) {
    p.is_short.clear();
    p.is_short.resize(p.steps.len, false);
    for step, target in p.steps {
        if step.opcode != wasm::OP_block { continue; }
        var at = p.ends[target] + 1;
        while at < p.steps.len && p.removed[at] { at += 1; }
        p.is_short[target] = at < p.steps.len && p.shorts[at] == Short.leaves;
    }
}

// How a jump table is written now: `short` is one of the numbers that lead to a constructor that nobody asks about.
struct Table { short: i64 = no_step, compares: bool = false }
fn tableOf(p: const Pass&, step: Step) -> Table {
    let first = step.operand as i64;
    let last = tableLength(p, step) - 1;
    var table = Table {};
    var others: i64 = 0;
    for i in 0..last + 1 { if isShort(p, p.targets[first + i]) { table.short = i; } else if i < last { others += 1; } }
    table.compares = table.short != no_step && others <= most_asked;
    return table;
}
// Finds what can still be reached once a jump table only leads to one of the constructors that nobody asks about.
fn findReached(p: Pass&) {
    p.reached.clear();
    p.reached.resize(p.steps.len, false);
    p.targeted.clear();
    p.targeted.resize(p.steps.len, false);
    var waiting: i64[>..<] = [0];
    while waiting.len != 0 {
        var at = waiting[waiting.len - 1];
        waiting.pop();
        while at < p.steps.len && !p.reached[at] {
            p.reached[at] = true;
            let step = p.steps[at];
            if p.removed[at] { at += 1; continue; }
            if p.shorts[at] == Short.leaves { break; }
            let opcode = step.opcode;
            if opcode == wasm::OP_return_ || opcode == wasm::OP_unreachable_ { break; }
            if opcode == wasm::OP_br || opcode == wasm::OP_br_if {
                if step.target != no_step {
                    p.targeted[step.target] = true;
                    waiting.push(after(p, step.target));
                }
                if opcode == wasm::OP_br { break; }
            } else if opcode == wasm::OP_br_table {
                let table = tableOf(p, step);
                let first = step.operand as i64;
                let last = tableLength(p, step) - 1;
                for i in 0..last + 1 {
                    if table.compares && i != table.short && isShort(p, p.targets[first + i]) { continue; }
                    p.targeted[p.targets[first + i]] = true;
                    waiting.push(after(p, p.targets[first + i]));
                }
                break;
            } else if opcode == wasm::OP_else_ {
                at = p.ends[step.begin];
                // The end is reached from here, but not from the other part.
                continue;
            } else if opcode == wasm::OP_if_ {
                waiting.push(if p.elses[at] != no_step { p.elses[at] + 1 } else { p.ends[at] });
            }
            at += 1;
        }
    }
}
// The label for a jump to a construct, or out of the function.
fn labelOf(p: const Pass&, target: i64) -> u64 {
    var label: u64 = 0;
    var i = p.written.len;
    while i > 0 && p.written[i - 1] != target { i -= 1; label += 1; }
    return label;
}
fn writeTable(p: Pass&, step: Step) {
    let table = tableOf(p, step);
    let first = step.operand as i64;
    let last = tableLength(p, step) - 1;
    if !table.compares {
        wasm::byte(p.out, wasm::OP_br_table);
        wasm::uleb(p.out, last as! u64);
        for i in 0..last + 1 { wasm::uleb(p.out, labelOf(p, p.targets[first + i])); }
        return;
    }
    let number = p.places[p.number];
    wasm::localOp(p.out, wasm::OP_local_set, number);
    for i in 0..last {
        if isShort(p, p.targets[first + i]) { continue; }
        wasm::localOp(p.out, wasm::OP_local_get, number);
        wasm::byte(p.out, wasm::OP_i32_const);
        wasm::sleb(p.out, i);
        wasm::byte(p.out, wasm::OP_i32_eq);
        wasm::byte(p.out, wasm::OP_br_if);
        wasm::uleb(p.out, labelOf(p, p.targets[first + i]));
    }
    if table.short != last {
        wasm::localOp(p.out, wasm::OP_local_get, number);
        wasm::byte(p.out, wasm::OP_i32_const);
        wasm::sleb(p.out, last);
        wasm::byte(p.out, wasm::OP_i32_lt_u);
        wasm::byte(p.out, wasm::OP_br_if);
        wasm::uleb(p.out, labelOf(p, p.targets[first + table.short]));
    }
    wasm::byte(p.out, wasm::OP_br);
    wasm::uleb(p.out, labelOf(p, p.targets[first + last]));
}
// Writes the steps of such a copy that have to do with where it goes on. Returns false for all others.
fn writeJump(module: const wasm::Module&, p: Pass&, at: i64, results: wasm::Range, needed: u64) -> bool {
    let step = p.steps[at];
    let opcode = step.opcode;
    if opcode == wasm::OP_end || opcode == wasm::OP_else_ {
        if step.begin == no_step { return false; }
        if p.written.len == 0 || p.written[p.written.len - 1] != step.begin { return true; }
        wasm::byte(p.out, opcode);
        if opcode == wasm::OP_else_ { return true; }
        p.written.pop();
        // What follows is only left out if nothing leads to it.
        if at + 1 < p.steps.len && !p.reached[at + 1] { wasm::byte(p.out, wasm::OP_unreachable_); }
        return true;
    }
    if p.shorts[at] == Short.leaves { writeShort(module, p, results, needed); return true; }
    if opcode == wasm::OP_block || opcode == wasm::OP_loop || opcode == wasm::OP_if_ {
        if opcode == wasm::OP_block && !p.targeted[at] { return true; }
        p.written.push(at);
        return false;
    }
    if opcode == wasm::OP_br || opcode == wasm::OP_br_if {
        wasm::byte(p.out, opcode);
        wasm::uleb(p.out, labelOf(p, step.target));
        return true;
    }
    if opcode == wasm::OP_br_table { writeTable(p, step); return true; }
    return false;
}

fn vectorLoadOffset(p: const Pass&, at_step: i64) -> u32, bool {
    let step = p.steps[at_step];
    if step.opcode != wasm::OP_prefix_fd { return 0, false; }
    var at: i64 = step.at + 1;
    let sub, ok_sub = wasm::codeU32(p.code[..], at);
    if !ok_sub || sub != 0 { return 0, false; }
    let align, ok_align = wasm::codeU32(p.code[..], at);
    if !ok_align || align != 2 { return 0, false; }
    let offset, ok_off = wasm::codeU32(p.code[..], at);
    if !ok_off || offset > 0xfffffff3 { return 0, false; }
    return offset, true;
}

fn extractI32Lane(p: const Pass&, at_step: i64) -> u32, bool {
    let step = p.steps[at_step];
    if step.opcode != wasm::OP_prefix_fd { return 0, false; }
    var at: i64 = step.at + 1;
    let sub, ok_sub = wasm::codeU32(p.code[..], at);
    if !ok_sub || sub != 27 || at >= p.code.len { return 0, false; }
    let lane = p.code[at] as u32;
    if lane >= 4 { return 0, false; }
    return lane, true;
}

fn prevKept(p: const Pass&, from: i64) -> i64 {
    var i = from - 1;
    while i >= 0 && p.removed[i] { i -= 1; }
    return i;
}

fn nextKept(p: const Pass&, from: i64) -> i64 {
    var i = from + 1;
    while i < p.steps.len && p.removed[i] { i += 1; }
    return i;
}

fn isControlOp(op: u8) -> bool {
    return op == wasm::OP_block || op == wasm::OP_loop || op == wasm::OP_if_ || op == wasm::OP_else_ ||
        op == wasm::OP_end || op == wasm::OP_br || op == wasm::OP_br_if || op == wasm::OP_br_table ||
        op == wasm::OP_return_ || op == wasm::OP_unreachable_;
}

struct ScalarVLoadDef {
    loc: i64 = 0,
    def_step: i64 = no_step,
    load_step: i64 = no_step,
    ptr_step: i64 = no_step,
    ptr: u32 = 0,
    off: u32 = 0,
    uses: i32 = 0,
    max_use: i64 = no_step,
    reuse_ptr: bool = false,
    ptr_clobbered: bool = false
}

// Replace straight-line `v128.load` sequences whose only consumers are
// `i32x4.extract_lane` with direct `i32.load` instructions. Preserves vector
// loads used by `v128.store`, shuffles, float lanes, or vector arithmetic.
fn scalarizeVectorLoads(p: Pass&) -> bool {
    p.scalar_load.clear();
    p.scalar_load.resize(p.steps.len, no_global);
    if p.has_shorts { return false; }
    var changed = false;
    let nloc = p.kinds.len - p.added;
    var has_v128 = false;
    for i in p.params..nloc {
        if p.kinds[i] == wasm::VT_v128 { has_v128 = true; break; }
    }
    // 1. Direct stack `v128.load; i32x4.extract_lane k`.
    for i in 0..p.steps.len {
        if p.removed[i] || p.dropped[i] || p.drop_after[i] { continue; }
        let off, is_vload = vectorLoadOffset(p, i);
        if !is_vload || off > 0xffff_ffec { continue; }
        let nxt = nextKept(p, i);
        if nxt < p.steps.len && !p.dropped[nxt] {
            let lane, is_ext = extractI32Lane(p, nxt);
            if is_ext {
                p.removed[i] = true;
                p.scalar_load[nxt] = off + lane * 4;
                changed = true;
            }
        }
    }
    if !has_v128 { return changed; }
    // 2. Single- and multi-def `...; v128.load; local.set $v` locals where every
    //    `local.get $v` is immediately followed by `i32x4.extract_lane k` and
    //    reached in straight-line code from a `v128.load; local.set $v` without
    //    any intervening control transfer (other than `block` entry), call, or
    //    side-effecting instruction.
    var loc_ok: bool[>..<] = []; loc_ok.resize(nloc, true);
    var def_count: i32[>..<] = []; def_count.resize(nloc, 0);
    var use_count: i32[>..<] = []; use_count.resize(nloc, 0);
    for i in 0..p.steps.len {
        if p.removed[i] { continue; }
        let step = p.steps[i];
        let op = step.opcode;
        if op != wasm::OP_local_get && op != wasm::OP_local_set && op != wasm::OP_local_tee { continue; }
        let loc = step.operand as i64;
        if loc < p.params || loc >= nloc || p.kinds[loc] != wasm::VT_v128 { continue; }
        if op == wasm::OP_local_tee {
            loc_ok[loc] = false;
        } else if op == wasm::OP_local_set {
            def_count[loc] += 1;
            if p.dropped[i] || p.drop_after[i] { loc_ok[loc] = false; continue; }
            let s_load = prevKept(p, i);
            if s_load < 0 || p.dropped[s_load] || p.drop_after[s_load] { loc_ok[loc] = false; continue; }
            let off, is_vload = vectorLoadOffset(p, s_load);
            if !is_vload || off > 0xffff_ffec { loc_ok[loc] = false; }
        } else {
            use_count[loc] += 1;
            if p.dropped[i] || p.drop_after[i] { loc_ok[loc] = false; continue; }
            let nxt = nextKept(p, i);
            if nxt >= p.steps.len || p.dropped[nxt] { loc_ok[loc] = false; continue; }
            let _, is_ext = extractI32Lane(p, nxt);
            if !is_ext { loc_ok[loc] = false; }
        }
    }
    var any_candidate = false;
    for loc in p.params..nloc {
        if p.kinds[loc] != wasm::VT_v128 || !loc_ok[loc] || def_count[loc] < 1 || use_count[loc] < 1 {
            loc_ok[loc] = false;
        } else {
            any_candidate = true;
        }
    }
    if !any_candidate { return changed; }

    var defs: ScalarVLoadDef[>..] = [];
    var active_def: i64[>..<] = []; active_def.resize(nloc, -1);
    var active_locs: i64[>..] = [];
    for i in 0..p.steps.len {
        if p.removed[i] { continue; }
        let st = p.steps[i];
        let op = st.opcode;
        if (isControlOp(op) && op != wasm::OP_block) || st.acts || op == wasm::OP_call {
            for aloc in active_locs { active_def[aloc] = -1; }
            active_locs.clear();
            continue;
        }
        if op == wasm::OP_local_set || op == wasm::OP_local_tee {
            for aloc in active_locs {
                let d_idx = active_def[aloc];
                if d_idx >= 0 && defs[d_idx].reuse_ptr && defs[d_idx].ptr == st.operand {
                    defs[d_idx].ptr_clobbered = true;
                }
            }
            if op == wasm::OP_local_set {
                let loc = st.operand as i64;
                if loc >= p.params && loc < nloc && loc_ok[loc] {
                    let s_load = prevKept(p, i);
                    let off, _ = vectorLoadOffset(p, s_load);
                    var ptr_step: i64 = no_step;
                    var ptr: u32 = 0;
                    var reuse_ptr = false;
                    let s_ptr = prevKept(p, s_load);
                    if s_ptr >= 0 && !p.dropped[s_ptr] && !p.drop_after[s_ptr] &&
                        p.steps[s_ptr].opcode == wasm::OP_local_get && (p.steps[s_ptr].operand as i64) != loc {
                        ptr_step = s_ptr;
                        ptr = p.steps[s_ptr].operand;
                        reuse_ptr = !p.removed[s_ptr];
                    }
                    let d_idx = defs.len;
                    defs.push(ScalarVLoadDef {
                        loc: loc,
                        def_step: i,
                        load_step: s_load,
                        ptr_step: ptr_step,
                        ptr: ptr,
                        off: off,
                        uses: 0,
                        max_use: no_step,
                        reuse_ptr: reuse_ptr,
                        ptr_clobbered: false
                    });
                    if active_def[loc] < 0 { active_locs.push(loc); }
                    active_def[loc] = d_idx;
                }
            }
        } else if op == wasm::OP_local_get {
            let loc = st.operand as i64;
            if loc >= p.params && loc < nloc && loc_ok[loc] {
                let d_idx = active_def[loc];
                if d_idx < 0 {
                    loc_ok[loc] = false;
                } else {
                    defs[d_idx].uses += 1;
                    let nxt = nextKept(p, i);
                    defs[d_idx].max_use = nxt;
                    if defs[d_idx].ptr_clobbered { defs[d_idx].reuse_ptr = false; }
                    if defs[d_idx].uses > 4 { loc_ok[loc] = false; }
                }
            }
        }
    }

    for d in defs {
        if d.uses < 1 || d.uses > 4 || d.max_use <= d.def_step {
            loc_ok[d.loc] = false;
        }
    }
    for d in defs {
        if !loc_ok[d.loc] { continue; }
        let base_off = d.off;
        let reuse_ptr = d.reuse_ptr && d.ptr_step != no_step && !p.removed[d.ptr_step];
        if reuse_ptr {
            p.removed[d.ptr_step] = true;
            p.removed[d.load_step] = true;
            p.removed[d.def_step] = true;
            for k in d.def_step + 1..d.max_use {
                if p.removed[k] { continue; }
                if p.steps[k].opcode == wasm::OP_local_get && (p.steps[k].operand as i64) == d.loc {
                    let nxt = nextKept(p, k);
                    let lane, _ = extractI32Lane(p, nxt);
                    p.steps[k].operand = d.ptr;
                    p.scalar_load[nxt] = base_off + lane * 4;
                }
            }
        } else {
            p.kinds[d.loc] = wasm::VT_i32;
            p.removed[d.load_step] = true;
            for k in d.def_step + 1..d.max_use {
                if p.removed[k] { continue; }
                if p.steps[k].opcode == wasm::OP_local_get && (p.steps[k].operand as i64) == d.loc {
                    let nxt = nextKept(p, k);
                    let lane, _ = extractI32Lane(p, nxt);
                    p.scalar_load[nxt] = base_off + lane * 4;
                }
            }
        }
        changed = true;
    }
    return changed;
}

// Common mark + short-exit setup shared by `narrow`, `narrowAnalyze`, and `narrowWithResolved`.
fn prepareNarrow(module: const wasm::Module&, p: Pass&, index: i64, needed: u64, needs_ends: bool) -> bool {
    if !read(module, p, index) { return false; }
    let results = module.signatures[module.functions[index].signature].results.len;
    if needs_ends { findEnds(p, results); }
    p.words = (p.kinds.len + 63) / 64;
    p.live.resize(p.words, 0);
    countActing(module, p, index);
    p.has_shorts = false;
    if p.asked.count != 0 { findShorts(p); }
    p.loops.clear();
    var deepest: i64 = 0;
    for i in 0..p.steps.len {
        let step = p.steps[i];
        if step.opcode == wasm::OP_loop { p.loops.push(Loop { at: i, set: p.loops.len * p.words }); }
        if step.depth > deepest { deepest = step.depth; }
    }
    p.around.resize((deepest + 1) * 2 * p.words, 0);
    p.loop_sets.clear();
    p.loop_sets.resize(p.loops.len * p.words, 0);
    var rounds: i64 = 0;
    while mark(module, p, results, needed) {
        rounds += 1;
        if rounds == round_limit { return false; }
    }
    p.out.clear();
    if p.has_shorts {
        findShortTargets(p);
        findReached(p);
        p.written.clear();
        // The ends of constructs are still needed.
        for step, i in p.steps { if !p.reached[i] && step.opcode != wasm::OP_end && step.opcode != wasm::OP_else_ { p.removed[i] = true; } }
    }
    return true;
}

fn finishNonCallCallees(module: const wasm::Module&, p: Pass&, before: i64) {
    for i in 0..p.steps.len {
        let step = p.steps[i];
        if p.removed[i] || !p.passed_on[i] || step.opcode == wasm::OP_call || step.pushes > 64 || p.needed[i] == allOf(step.pushes) { continue; }
        if p.has_shorts && !p.reached[i] { continue; }
        p.callees[i] = Callee { given: allOf(step.pushes), first: p.kinds.len, .. };
        p.kinds.append(wasm::types(module, resultsOf(module, p, step)));
    }
    if p.has_shorts {
        p.number = p.kinds.len;
        p.kinds.push(wasm::VT_i32);
    }
    p.added = p.kinds.len - before;
}

fn emitNarrowBody(module: const wasm::Module&, p: Pass&, index: i64, needed: u64, has_callees: bool) -> bool {
    let results = module.signatures[module.functions[index].signature].results.len;
    var changed = needed != allOf(results);
    if scalarizeVectorLoads(p) { changed = true; }
    placeLocals(p);
    for i in 0..p.steps.len {
        if p.removed[i] { changed = true; continue; }
        let step = p.steps[i];
        if p.has_shorts && writeJump(module, p, i, module.signatures[module.functions[index].signature].results, needed) {
            changed = true;
        } else if p.scalar_load[i] != no_global {
            wasm::byte(p.out, wasm::OP_i32_load);
            wasm::uleb(p.out, 2);
            wasm::uleb(p.out, p.scalar_load[i] as! u64);
            changed = true;
        } else if p.narrowed[i] {
            let callee = p.callees[i];
            wasm::byte(p.out, wasm::OP_call);
            wasm::uleb(p.out, callee.index);
            if callee.index != step.operand { changed = true; }
            var kept = callee.given;
            if callee.first != no_step {
                kept = p.needed[i];
                writeSelected(p, callee, kept);
                changed = true;
            }
            var part = step.pushes as i64;
            var user = i;
            while part > 0 {
                part -= 1;
                user += 1;
                if !isTaken(p, user) { break; }
                if (kept >> (part as u32) & 1) == 0 { p.removed[user] = true; }
            }
        } else if p.dropped[i] {
            wasm::byte(p.out, wasm::OP_drop);
        } else if step.opcode == wasm::OP_local_get || step.opcode == wasm::OP_local_set || step.opcode == wasm::OP_local_tee {
            wasm::localOp(p.out, step.opcode, p.places[step.operand]);
        } else {
            p.out.append(p.code[step.at..step.end]);
        }
        if has_callees && step.opcode != wasm::OP_call && p.callees[i].first != no_step {
            writeSelected(p, p.callees[i], p.needed[i]);
            changed = true;
        }
        if p.drop_after[i] { wasm::byte(p.out, wasm::OP_drop); changed = true; }
    }
    return changed;
}

// Writes a body without what nobody reads to `p.out`. Returns false if it stays as it is.
fn narrow(module: wasm::Module&, p: Pass&, index: i64, needed: u64, allow_copies: bool = true) -> bool {
    if !prepareNarrow(module, p, index, needed, allow_copies || p.asked.count != 0) { return false; }
    if allow_copies {
        chooseCallees(module, p);
    } else {
        for &n in p.narrowed { n = false; }
        p.added = 0;
    }
    return emitNarrowBody(module, p, index, needed, allow_copies);
}

// Read-only narrowing for parallel workers:
// Returns 0 = unchanged, 1 = changed (body ready in `p.out`), 2 = needs `copyFor` (`reqs` populated),
// 3 = failed (`read` failed or `round_limit` reached).
fn narrowAnalyze(module: const wasm::Module&, p: Pass&, index: i64, needed: u64, reqs: CopyReq[>..<]&) -> u32 {
    reqs.clear();
    if !prepareNarrow(module, p, index, needed, true) { return 3; }
    let before = p.kinds.len;
    for i in 0..p.steps.len {
        if p.removed[i] || p.steps[i].opcode != wasm::OP_call { continue; }
        let step = p.steps[i];
        if !p.narrowed[i] { p.needed[i] = allOf(step.pushes); }
        let asked = if step.pushes > 64 { Asked {} } else { askedOf(module, p, i, p.needed[i]) };
        if asked.count == 0 && !p.narrowed[i] { continue; }
        reqs.push(CopyReq { called: step.operand, needed: p.needed[i], asked: asked });
    }
    if reqs.len != 0 { return 2; }
    p.callees.clear();
    p.callees.resize(p.steps.len, Callee {});
    finishNonCallCallees(module, p, before);
    return if emitNarrowBody(module, p, index, needed, true) { 1 } else { 0 };
}

struct SavedNeeded { step: u32, needed: u64 }
struct SavedNarrow {
    flag_start: i64 = 0,
    flag_len: i64 = 0,
    need_start: i64 = 0,
    need_len: i64 = 0,
    req_start: i64 = 0,
    req_len: i64 = 0
}

// Read-only narrowing for parallel workers that also saves mark state when `copyFor` is needed
// (only for main sweep where `p.asked.count == 0` and `!p.has_shorts`).
fn narrowAnalyzeSave(module: const wasm::Module&, p: Pass&, index: i64, needed: u64, reqs: CopyReq[>..<]&, flags_pool: u8[>..<]&, needed_pool: SavedNeeded[>..<]&, req_steps_pool: u32[>..<]&, saved: SavedNarrow&) -> u32 {
    reqs.clear();
    if !prepareNarrow(module, p, index, needed, true) { return 3; }
    let before = p.kinds.len;
    let r_start = req_steps_pool.len;
    for i in 0..p.steps.len {
        if p.removed[i] || p.steps[i].opcode != wasm::OP_call { continue; }
        let step = p.steps[i];
        if !p.narrowed[i] { p.needed[i] = allOf(step.pushes); }
        let asked = if step.pushes > 64 { Asked {} } else { askedOf(module, p, i, p.needed[i]) };
        if asked.count == 0 && !p.narrowed[i] { continue; }
        p.narrowed[i] = true;
        reqs.push(CopyReq { called: step.operand, needed: p.needed[i], asked: asked });
        req_steps_pool.push(i as! u32);
    }
    if reqs.len != 0 {
        let f_start = flags_pool.len;
        let n_start = needed_pool.len;
        let sc = p.steps.len;
        flags_pool.resize(f_start + sc, 0);
        for i in 0..sc {
            var bits: u8 = 0;
            if p.removed[i] { bits |= 1; }
            if p.dropped[i] { bits |= 2; }
            if p.drop_after[i] { bits |= 4; }
            if p.narrowed[i] { bits |= 8; }
            if p.passed_on[i] { bits |= 16; }
            flags_pool[f_start + i] = bits;
            if (bits & 24) != 0 { needed_pool.push(SavedNeeded { step: i as! u32, needed: p.needed[i] }); }
        }
        saved = SavedNarrow {
            flag_start: f_start, flag_len: sc,
            need_start: n_start, need_len: needed_pool.len - n_start,
            req_start: r_start, req_len: req_steps_pool.len - r_start
        };
        return 2;
    }
    p.callees.clear();
    p.callees.resize(p.steps.len, Callee {});
    finishNonCallCallees(module, p, before);
    return if emitNarrowBody(module, p, index, needed, true) { 1 } else { 0 };
}

// Completes main-sweep narrowing from saved mark state without re-running `prepareNarrow`.
fn narrowEmitSaved(module: const wasm::Module&, p: Pass&, index: i64, needed: u64, saved: SavedNarrow, flags_pool: const u8[:], needed_pool: const SavedNeeded[:], req_steps_pool: const u32[:], resolved: const ResolvedCallee[:]) -> bool {
    if !read(module, p, index) { return false; }
    let sc = p.steps.len;
    assert(sc == saved.flag_len);
    p.has_shorts = false;
    p.out.clear();
    p.removed.clear(); p.removed.resize(sc, false);
    p.dropped.clear(); p.dropped.resize(sc, false);
    p.drop_after.clear(); p.drop_after.resize(sc, false);
    p.narrowed.clear(); p.narrowed.resize(sc, false);
    p.passed_on.clear(); p.passed_on.resize(sc, false);
    p.needed.resize(sc, 0);
    for i in 0..sc {
        let bits = flags_pool[saved.flag_start + i];
        if bits == 0 { continue; }
        if (bits & 1) != 0 { p.removed[i] = true; }
        if (bits & 2) != 0 { p.dropped[i] = true; }
        if (bits & 4) != 0 { p.drop_after[i] = true; }
        if (bits & 8) != 0 { p.narrowed[i] = true; }
        if (bits & 16) != 0 { p.passed_on[i] = true; }
    }
    for k in saved.need_start..saved.need_start + saved.need_len {
        let sn = needed_pool[k];
        p.needed[sn.step] = sn.needed;
    }
    let before = p.kinds.len;
    p.callees.clear();
    p.callees.resize(sc, Callee {});
    for r_at in 0..saved.req_len {
        let i = req_steps_pool[saved.req_start + r_at] as i64;
        let step = p.steps[i];
        let res = resolved[r_at];
        var callee = Callee { index: res.index, given: res.given, .. };
        if p.passed_on[i] && res.given != p.needed[i] {
            callee.first = p.kinds.len;
            let results = calledSignature(module, step.operand).results;
            for part in 0..(step.pushes as i64) {
                if (res.given >> (part as u32) & 1) != 0 { p.kinds.push(module.types[results.start + part]); }
            }
        }
        p.callees[i] = callee;
    }
    finishNonCallCallees(module, p, before);
    return emitNarrowBody(module, p, index, needed, true);
}

// Completes narrowing using `copyFor` results resolved sequentially on the coordinator.
fn narrowWithResolved(module: const wasm::Module&, p: Pass&, index: i64, needed: u64, resolved: const ResolvedCallee[:]) -> bool {
    if !prepareNarrow(module, p, index, needed, true) { return false; }
    let before = p.kinds.len;
    p.callees.clear();
    p.callees.resize(p.steps.len, Callee {});
    var r_at: i64 = 0;
    for i in 0..p.steps.len {
        if p.removed[i] || p.steps[i].opcode != wasm::OP_call { continue; }
        let step = p.steps[i];
        if !p.narrowed[i] { p.needed[i] = allOf(step.pushes); }
        let asked = if step.pushes > 64 { Asked {} } else { askedOf(module, p, i, p.needed[i]) };
        if asked.count == 0 && !p.narrowed[i] { continue; }
        p.narrowed[i] = true;
        let res = resolved[r_at];
        r_at += 1;
        var callee = Callee { index: res.index, given: res.given, .. };
        if p.passed_on[i] && res.given != p.needed[i] {
            callee.first = p.kinds.len;
            let results = calledSignature(module, step.operand).results;
            for part in 0..(step.pushes as i64) {
                if (res.given >> (part as u32) & 1) != 0 { p.kinds.push(module.types[results.start + part]); }
            }
        }
        p.callees[i] = callee;
    }
    finishNonCallCallees(module, p, before);
    return emitNarrowBody(module, p, index, needed, true);
}

fn narrowNoCopies(module: const wasm::Module&, p: Pass&, index: i64, needed: u64) -> bool {
    if !prepareNarrow(module, p, index, needed, p.asked.count != 0) { return false; }
    for &n in p.narrowed { n = false; }
    p.added = 0;
    return emitNarrowBody(module, p, index, needed, false);
}

// The body of a copy that calls the function and gives on what is needed.
fn callWhole(module: const wasm::Module&, p: Pass&, index: i64, needed: u64) {
    let signature = module.signatures[module.functions[index].signature];
    p.out.clear();
    wasm::uleb(p.out, signature.results.len as! u64);
    for kind in wasm::types(module, signature.results) {
        wasm::byte(p.out, 1);
        wasm::byte(p.out, kind);
    }
    for i in 0..signature.params.len { wasm::localOp(p.out, wasm::OP_local_get, i as! u32); }
    wasm::byte(p.out, wasm::OP_call);
    wasm::uleb(p.out, (module.imports.len + index) as! u64);
    var part = signature.results.len;
    while part > 0 {
        part -= 1;
        wasm::localOp(p.out, wasm::OP_local_set, (signature.params.len + part) as! u32);
    }
    for i in 0..signature.results.len {
        if (needed >> (i as u32) & 1) != 0 { wasm::localOp(p.out, wasm::OP_local_get, (signature.params.len + i) as! u32); }
    }
    wasm::byte(p.out, wasm::OP_end);
}

// The body of a function whose copy leaves out what is the same as a parameter.
fn giveBack(module: const wasm::Module&, p: Pass&, copy: Copy) {
    let signature = module.signatures[module.functions[copy.function].signature];
    let results = signature.results.len;
    p.out.clear();
    wasm::uleb(p.out, results as! u64);
    for kind in wasm::types(module, signature.results) {
        wasm::byte(p.out, 1);
        wasm::byte(p.out, kind);
    }
    for i in 0..signature.params.len { wasm::localOp(p.out, wasm::OP_local_get, i as! u32); }
    wasm::byte(p.out, wasm::OP_call);
    wasm::uleb(p.out, copy.index);
    var part = results;
    while part > 0 {
        part -= 1;
        if (copy.needed >> (part as u32) & 1) != 0 { wasm::localOp(p.out, wasm::OP_local_set, (signature.params.len + part) as! u32); }
    }
    for i in 0..results {
        let is_needed = (copy.needed >> (i as u32) & 1) != 0;
        wasm::localOp(p.out, wasm::OP_local_get, if is_needed { (signature.params.len + i) as! u32 } else { p.sources[p.first_source[copy.function] + i] - 1 });
    }
    wasm::byte(p.out, wasm::OP_end);
}

// Changes all bodies of a finished module, whose small functions are in their callers.
fn run(module: wasm::Module&, p: Pass&) {
    let count = module.functions.len;
    var bodies: wasm::Range[>..<] = [];
    for function in module.functions { bodies.push(function.body); }
    findPure(module, p);
    findAnswers(module, p);
    for function in module.functions { p.may_copy += function.body.len; }
    p.may_copy = p.may_copy / copied_part + copied_bytes;
    // A copy starts from the whole body, so that all of these stay until the end.
    for index in 0..count {
        let function = module.functions[index];
        let all = allOf(module.signatures[function.signature].results.len);
        if function.body.len != 0 && narrow(module, p, index, all) { bodies[index] = wasm::own(module, p.out[..]); }
    }
    var next: i64 = 0;
    while next < p.copies.len {
        let copy = p.copies[next];
        next += 1;
        p.asked = copy.asked;
        let is_narrow = narrow(module, p, copy.function, copy.needed);
        if !is_narrow { callWhole(module, p, copy.function, copy.needed); }
        wasm::setBody(module, copy.index, p.out[..]);
        let results = module.signatures[module.functions[copy.function].signature].results.len;
        if is_narrow && isWithoutGiven(p, copy.function, copy.needed, copy.asked, allOf(results)) {
            giveBack(module, p, copy);
            bodies[copy.function] = wasm::own(module, p.out[..]);
            // The work is in the copy now, so that it has the name of the function.
            let whole = module.imports.len + copy.function;
            if whole < module.names.len && module.names[whole].present {
                var name: u8[>..<] = [];
                name.append("whole.");
                name.append(wasm::text(module, module.names[whole].text));
                module.names[copy.index as i64].text = module.names[whole].text;
                wasm::setName(module, whole as! u32, name[..]);
            }
        }
    }
    for body, index in bodies { module.functions[index].body = body; }
}

// Removes dead code inside `selected` bodies without creating new specialized copies.
fn cleanSelected(module: wasm::Module&, p: Pass&, selected: const bool[:]) {
    var any = false;
    for flag in selected { if flag { any = true; break; } }
    if !any { return; }
    findPure(module, p);
    p.asked = Asked {};
    for index in 0..module.functions.len {
        if index >= selected.len || !selected[index] { continue; }
        let function = module.functions[index];
        if function.body.len == 0 { continue; }
        let all = allOf(module.signatures[function.signature].results.len);
        if narrow(module, p, index, all, false) {
            module.functions[index].body = wasm::own(module, p.out[..]);
        }
    }
}
