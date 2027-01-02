// Remembers what is in memory. A function that changes an array in a record reads the handle, compares its generation, writes
// the array, and writes the handle back, and the next statement does the same again. This follows the values through a body
// and leaves out reads of what was just read or written, writes of what is there already, and comparisons of a value with
// itself.
//
// What may be at the same place comes from how addresses are made: the table of owners, the storage of an array, or anything
// else. An array that was read from the storage of another one is never that other one, so a write into it leaves the record
// around it alone.
namespace squid_direct_remembered;
namespace rt = squid_direct_runtime;
namespace sure = squid_direct_sure;
namespace unused = squid_direct_unused;
namespace wasm = squid_direct_writer;
import direct.runtime;
import direct.sure;
import direct.unused;
import direct.writer;
import std;

let none: i64 = -1;
let no_local: u32 = 0xffffffff;
let most_facts: i64 = 64;
let buckets: i64 = 1024;
// In a body with more locals and constructs than this, a local that a construct writes has an unknown value after it.
let most_saved: i64 = 1 << 22;
// How many owners around an array are looked at.
let most_around: i64 = 8;

let OP_f64_load: u8 = 0x2b;
let OP_i64_store: u8 = 0x37;
let OP_f64_store: u8 = 0x39;

// Where a value comes from. `sum` is another value and a constant, `base` the place of an array's storage, `inside` a place
// in it, and `loaded` was read from memory.
enum Kind { other, sum, base, inside, loaded }
struct Number {
    kind: Kind = Kind.other,
    // For `sum`: the other value, or 0 for a constant, and what is added.
    root: u32 = 0,
    offset: u32 = 0,
    // For `base` and `inside`: the slot of the array. For `loaded`: the slot of the array that it was in, or 0.
    slot: u32 = 0,
    // The step that made it, if only that one can.
    maker: i64 = none,
    // The last local that it was written to, and one that is only for it.
    home: u32 = no_local,
    kept: u32 = no_local,
    // For `loaded`: how often an array may have been put into another one before.
    round: i64 = 0,
    // Proven freshly allocated in `fresh_epoch` (distinct from every other live slot/storage).
    is_fresh: bool = false,
    fresh_epoch: i64 = -1,
    // Proven live in `live_epoch` (valid owner table slot and non-free storage).
    live_epoch: i64 = -1,
    // A promoted handler frame or environment is separate from array storage.
    is_env: bool = false,
    // Proven fixed/frozen array parameter (`#[N; T]` or `shared #[T]`): entry_base/entry_length never mutate.
    is_fixed: bool = false,
    // The operation that made it, to find it again.
    opcode: u8 = 0,
    left: u32 = 0,
    right: u32 = 0,
    next: u32 = 0
}
enum Area { table, storage, env, unknown }
// `offset` is after `root`, or before it if it is negative.
struct Place { area: Area = Area.unknown, root: u32 = 0, offset: i64 = 0, slot: u32 = 0, is_pointer: bool = false }
struct Fact { place: Place = Place {}, opcode: u8 = 0, width: i64 = 0, value: u32 = 0 }
struct Facts { count: i64 = 0, items: Fact[most_facts] = [Fact {}; most_facts] }
struct Value { number: u32, at: i64 }
struct Frame {
    at: i64,
    height: i64,
    log: i64,
    glog: i64,
    livelog: i64,
    before: Facts,
    // What holds at each jump to its end.
    exits: Facts,
    has_exit: bool = false,
    // Where the values of all locals at its exits start in `saved`.
    saved: i64 = none
}
struct Write { local: u32, before: u32 }
struct LiveWrite { number: u32, before: i64 }
struct Hoist { at: i64, local: u32, offset: u32, dst: u32 }
// What becomes of a step: its value is in a local, with or without the steps before it, or nobody needs its operands, or the
// value that it writes to a local.
enum Change { no, read, drop_and_read, drop_one, drop_two, write }

// The globals of the runtime that say how far the owners and the stack go.
struct Stacks {
    owner_top: u32 = no_local,
    stack_pointer: u32 = no_local,
    escape_min_slot: u32 = no_local
}

root struct Memory {
    // True when a function or indirect-call signature cannot write linear memory.
    reads_only: bool[>..<] = [],
    table_reads_only: bool[>..<] = [],
    // True when a function or indirect-call signature may write existing Area.table entries.
    writes_table: bool[>..<] = [],
    table_writes_table: bool[>..<] = [],
    // True when a function or indirect-call signature may open new owner slots or stack buffers.
    writes_alloc: bool[>..<] = [],
    table_writes_alloc: bool[>..<] = [],
    // What may change generations: these functions, and calls through the table.
    release: bool[>..<] = [],
    table_releases: bool[>..<] = [],
    // What may invalidate caller-owned fixed/frozen array parameters (`free_persistent`, `reset`, `undo_rewind`, exports, unsafe imports).
    invalidates_fixed: bool[>..<] = [],
    table_invalidates_fixed: bool[>..<] = [],
    rt_release: u32 = no_local,
    rt_compact: u32 = no_local,
    // Bitset of globals each function (0..total) or indirect signature (total..total+sigs) may write.
    total: i64 = 0,
    gcount: i64 = 0,
    gwords: i64 = 0,
    mutable_global: bool[>..<] = [],
    is_env_global: bool[>..<] = [],
    writes_global: u64[>..<] = [],
    used_globals: u64[>..<] = [],
    dirty_globals: u64[>..<] = [],
    has_used_globals: bool = false,
    check: u32 = no_local,
    push: u32 = no_local,
    push_grow: u32 = no_local,
    open: u32 = no_local,
    open_heap: u32 = no_local,
    open_array: u32 = no_local,
    open_filled: u32 = no_local,
    create_empty: u32 = no_local,
    stack_alloc: u32 = no_local,
    stacks: Stacks = Stacks {},
    numbers: Number[>..<] = [],
    heads: u32[>..<] = [],
    locals: u32[>..<] = [],
    log: Write[>..<] = [],
    globals: u32[>..<] = [],
    glog: Write[>..<] = [],
    livelog: LiveWrite[>..<] = [],
    stack: Value[>..<] = [],
    frames: Frame[>..<] = [],
    ends: i64[>..<] = [],
    // For each step.
    is_removed: bool[>..<] = [],
    changes: Change[>..<] = [],
    sources: u32[>..<] = [],
    keeps: u32[>..<] = [],
    added: u8[>..<] = [],
    saved: u32[>..<] = [],
    hoists: Hoist[>..<] = [],
    has_changed: bool = false,
    round: i64 = 0,
    fresh_epoch: i64 = 0,
    live_epoch: i64 = 0,
    out: u8[>..<] = []
}

fn fresh(m: Memory&, maker: i64 = none) -> u32 {
    m.numbers.push(Number { maker: maker, .. });
    return (m.numbers.len - 1) as! u32;
}
// The value of an operation. The same operation on the same values gives the same number.
fn made(m: Memory&, opcode: u8, left: u32, right: u32) -> u32 {
    let bucket = ((left * 31 + right) * 31 + opcode) as i64 % buckets;
    var at = m.heads[bucket];
    while at != 0 {
        let number = m.numbers[at];
        if number.opcode == opcode && number.left == left && number.right == right { return at; }
        at = number.next;
    }
    let number = fresh(m);
    m.numbers[number].opcode = opcode;
    m.numbers[number].left = left;
    m.numbers[number].right = right;
    m.numbers[number].next = m.heads[bucket];
    m.heads[bucket] = number;
    return number;
}
fn constant(m: Memory&, value: u32) -> u32 {
    let number = made(m, wasm::OP_i32_const, value, 0);
    m.numbers[number].kind = Kind.sum;
    m.numbers[number].root = 0;
    m.numbers[number].offset = value;
    return number;
}
fn isConstant(m: const Memory&, number: u32) -> bool { return m.numbers[number].kind == Kind.sum && m.numbers[number].root == 0; }
fn isZero(m: const Memory&, number: u32) -> bool { return isConstant(m, number) && m.numbers[number].offset == 0; }
fn plus(m: Memory&, number: u32, value: u32) -> u32 {
    var root = number;
    var offset = value;
    if m.numbers[number].kind == Kind.sum { root = m.numbers[number].root; offset += m.numbers[number].offset; }
    if root == 0 { return constant(m, offset); }
    if offset == 0 { return root; }
    let sum = made(m, wasm::OP_i32_add, root, constant(m, offset));
    m.numbers[sum].kind = Kind.sum;
    m.numbers[sum].root = root;
    m.numbers[sum].offset = offset;
    return sum;
}
// The slot of the array that a place is in, or 0.
recursive fn storageOf(m: const Memory&, number: u32) -> u32 {
    let value = m.numbers[number];
    if value.kind == Kind.base || value.kind == Kind.inside { return value.slot; }
    if value.kind == Kind.sum && value.root != 0 { return storageOf(m, value.root); }
    return 0;
}
recursive fn operation(m: Memory&, opcode: u8, left: u32, right: u32) -> u32 {
    if opcode == wasm::OP_i32_add {
        if isConstant(m, right) { return plus(m, left, m.numbers[right].offset); }
        if isConstant(m, left) { return plus(m, right, m.numbers[left].offset); }
        // A constant goes to the outside, so that two fields of one element have the same root.
        let first = m.numbers[left];
        if first.kind == Kind.sum { return plus(m, operation(m, opcode, first.root, right), first.offset); }
        let second = m.numbers[right];
        if second.kind == Kind.sum { return plus(m, operation(m, opcode, left, second.root), second.offset); }
        let sum = made(m, opcode, left, right);
        let slot = if storageOf(m, left) != 0 { storageOf(m, left) } else { storageOf(m, right) };
        if slot != 0 { m.numbers[sum].kind = Kind.inside; m.numbers[sum].slot = slot; }
        return sum;
    }
    if (opcode == wasm::OP_i32_ne || opcode == wasm::OP_i32_xor) && left == right { return constant(m, 0); }
    if (opcode == wasm::OP_i32_or || opcode == wasm::OP_i32_and) && left == right { return left; }
    if opcode == wasm::OP_i32_or && isZero(m, left) { return right; }
    if opcode == wasm::OP_i32_or && isZero(m, right) { return left; }
    if opcode == wasm::OP_i32_and && (isZero(m, left) || isZero(m, right)) { return constant(m, 0); }
    return made(m, opcode, left, right);
}

fn placeAt(m: const Memory&, address: u32, offset: u32) -> Place {
    var root = address;
    var sum = offset;
    if m.numbers[address].kind == Kind.sum { root = m.numbers[address].root; sum += m.numbers[address].offset; }
    let place_offset = (sum as! i32) as i64;
    let slot = storageOf(m, root);
    if slot != 0 { return Place { Area.storage, root, place_offset, slot, .. }; }
    let base = rt::flat_owner_base as i64;
    if root != 0 && place_offset >= base && place_offset < base + rt::entry_bytes { return Place { Area.table, root, place_offset, root, .. }; }
    if root == 0 && place_offset >= base && place_offset < rt::flatOwnersEnd() as i64 { return Place { Area.table, root, place_offset, .. }; }
    if root != 0 && m.numbers[root].is_env { return Place { Area.env, root, place_offset, 0, false }; }
    return Place { area: Area.unknown, root: root, offset: place_offset, slot: 0, is_pointer: root != 0 && m.numbers[root].kind == Kind.loaded };
}

// Whether the first array held the second one, maybe with others in between. All links have to be from the same round: once an
// array was put into another one, it may be inside of what it held before.
fn isAround(m: const Memory&, outer: u32, inner: u32) -> bool {
    var slot = inner;
    for _ in 0..most_around {
        if slot == 0 || m.numbers[slot].kind != Kind.loaded { return false; }
        let round = m.numbers[slot].round;
        slot = m.numbers[slot].slot;
        if slot == outer && slot != 0 { return true; }
        if m.numbers[slot].round != round { return false; }
    }
    return false;
}
fn isFresh(m: const Memory&, slot: u32) -> bool {
    return slot != 0 && m.numbers[slot].is_fresh && m.numbers[slot].fresh_epoch == m.fresh_epoch;
}
fn isLive(m: const Memory&, slot: u32) -> bool {
    return slot != 0 && m.numbers[slot].live_epoch == m.live_epoch;
}
fn markLive(m: Memory&, slot: u32) {
    if slot == 0 || m.numbers[slot].live_epoch == m.live_epoch { return; }
    m.livelog.push(LiveWrite { slot, m.numbers[slot].live_epoch });
    m.numbers[slot].live_epoch = m.live_epoch;
}
fn goBackLive(m: Memory&, log: i64) {
    while m.livelog.len > log {
        let last = m.livelog[m.livelog.len - 1];
        m.numbers[last.number].live_epoch = last.before;
        m.livelog.pop();
    }
}
fn writeGlobal(m: Memory&, g: u32, number: u32) {
    if (g as i64) >= m.gcount || !m.mutable_global[g] { return; }
    if ((m.used_globals[(g >> 6) as i64] >> (g & 63)) & 1) == 0 { return; }
    m.glog.push(Write { g, m.globals[g] });
    m.globals[g] = number;
}
fn goBackGlobals(m: Memory&, log: i64) {
    while m.glog.len > log {
        let last = m.glog[m.glog.len - 1];
        m.globals[last.local] = last.before;
        m.glog.pop();
    }
}
fn applyDirtyGlobals(m: Memory&) {
    for w in 0..m.gwords {
        var bits = m.dirty_globals[w] & m.used_globals[w];
        var b: i64 = 0;
        while bits != 0 {
            if (bits & 0xff) == 0 { bits >>= 8; b += 8; continue; }
            if (bits & 1) != 0 {
                let g = (w * 64 + b) as! u32;
                if (g as i64) < m.gcount && m.mutable_global[g] {
                    m.glog.push(Write { g, m.globals[g] });
                    m.globals[g] = fresh(m);
                }
            }
            bits >>= 1;
            b += 1;
        }
    }
}
fn forgetGlobalsMask(m: Memory&, node: i64) {
    if !m.has_used_globals { return; }
    let base = node * m.gwords;
    for w in 0..m.gwords {
        var bits = m.writes_global[base + w] & m.used_globals[w];
        var b: i64 = 0;
        while bits != 0 {
            if (bits & 0xff) == 0 { bits >>= 8; b += 8; continue; }
            if (bits & 1) != 0 {
                let g = (w * 64 + b) as! u32;
                if (g as i64) < m.gcount && m.mutable_global[g] {
                    m.glog.push(Write { g, m.globals[g] });
                    m.globals[g] = fresh(m);
                }
            }
            bits >>= 1;
            b += 1;
        }
    }
}
fn forgetGlobalsInRange(p: const unused::Pass&, m: Memory&, first: i64, last: i64) {
    if !m.has_used_globals { return; }
    for w in 0..m.gwords { m.dirty_globals[w] = 0; }
    for at in first..last {
        let step = p.steps[at];
        if step.opcode == wasm::OP_global_set {
            let g = step.operand;
            if (g as i64) < m.gcount { m.dirty_globals[(g >> 6) as i64] |= (1 as u64) << (g & 63); }
        } else if step.opcode == wasm::OP_call {
            let base = (step.operand as i64) * m.gwords;
            for w in 0..m.gwords { m.dirty_globals[w] |= m.writes_global[base + w]; }
        } else if step.opcode == wasm::OP_call_indirect {
            let base = (m.total + step.operand as i64) * m.gwords;
            for w in 0..m.gwords { m.dirty_globals[w] |= m.writes_global[base + w]; }
        }
    }
    applyDirtyGlobals(m);
}
fn areApart(m: const Memory&, first: u32, second: u32) -> bool {
    if first == 0 || second == 0 || first == second { return false; }
    if isFresh(m, first) || isFresh(m, second) { return true; }
    return isAround(m, first, second) || isAround(m, second, first);
}
fn field(place: Place) -> u32 { return ((place.offset - rt::flat_owner_base) % rt::entry_bytes) as! u32; }

// Whether a write of `width` bytes at a place may change what is at the place of a fact.
fn mayChange(m: const Memory&, place: Place, width: i64, fact: Fact) -> bool {
    let other = fact.place;
    if other.root == place.root { return place.offset < other.offset + fact.width && other.offset < place.offset + width; }
    if place.area == Area.table {
        if other.area == Area.table { return field(place) == field(other) && !areApart(m, place.slot, other.slot); }
        return other.area == Area.unknown && !other.is_pointer;
    }
    if other.area == Area.table {
        if other.slot != 0 && m.numbers[other.slot].is_fixed && (field(other) == rt::entry_base || field(other) == rt::entry_length) { return false; }
        return place.area == Area.unknown && !place.is_pointer;
    }
    if place.area == Area.env { return other.area == Area.env || other.area == Area.unknown; }
    if other.area == Area.env { return place.area == Area.unknown; }
    if place.area == Area.storage && other.area == Area.storage { return !areApart(m, place.slot, other.slot); }
    return true;
}
fn removeFact(facts: Facts&, at: i64) {
    for i in at + 1..facts.count { facts.items[i - 1] = facts.items[i]; }
    facts.count -= 1;
}
fn forgetPlace(m: const Memory&, facts: Facts&, place: Place, width: i64) {
    var kept: i64 = 0;
    for i in 0..facts.count {
        if mayChange(m, place, width, facts.items[i]) { continue; }
        facts.items[kept] = facts.items[i];
        kept += 1;
    }
    facts.count = kept;
}
// After an array got more room: its storage and its entry changed.
fn forgetArray(m: const Memory&, facts: Facts&, slot: u32) {
    var kept: i64 = 0;
    for i in 0..facts.count {
        let place = facts.items[i].place;
        let is_other = place.area == Area.env || (place.area != Area.unknown && areApart(m, slot, place.slot)) ||
            (place.area == Area.table && place.slot != 0 && place.slot != slot && m.numbers[place.slot].is_fixed);
        if !is_other && (place.area != Area.table || field(place) != rt::entry_generation) { continue; }
        facts.items[kept] = facts.items[i];
        kept += 1;
    }
    facts.count = kept;
}
// After something that may change all there is. Only what gives arrays back changes generations: `sure` finds that.
fn forgetAll(facts: Facts&, keeps_generations: bool) {
    var kept: i64 = 0;
    for i in 0..facts.count {
        let place = facts.items[i].place;
        if !keeps_generations || place.area != Area.table || field(place) != rt::entry_generation { continue; }
        facts.items[kept] = facts.items[i];
        kept += 1;
    }
    facts.count = kept;
}
// Opening a fresh array or stack buffer only writes a new owner slot, fresh
// storage, or runtime metadata, never already-live owner entries or live array
// storage.
fn forgetAlloc(m: const Memory&, facts: Facts&) {
    var kept: i64 = 0;
    for i in 0..facts.count {
        let place = facts.items[i].place;
        let keep = place.area == Area.env || ((place.area == Area.table || place.area == Area.storage) && isLive(m, place.slot));
        if !keep { continue; }
        facts.items[kept] = facts.items[i];
        kept += 1;
    }
    facts.count = kept;
}
fn findFact(facts: const Facts&, place: Place, opcode: u8) -> i64 {
    for i in 0..facts.count {
        let fact = facts.items[i];
        if fact.place.root == place.root && fact.place.offset == place.offset && fact.opcode == opcode { return i; }
    }
    return none;
}
fn learn(facts: Facts&, fact: Fact) {
    if facts.count == most_facts { removeFact(facts, 0); }
    facts.items[facts.count] = fact;
    facts.count += 1;
}
fn meet(facts: Facts&, others: const Facts&) {
    var kept: i64 = 0;
    for i in 0..facts.count {
        let fact = facts.items[i];
        let at = findFact(others, fact.place, fact.opcode);
        if at == none || others.items[at].value != fact.value { continue; }
        facts.items[kept] = fact;
        kept += 1;
    }
    facts.count = kept;
}

// Whether a value may be the slot of an array: not if it was worked out.
fn mayBeArray(m: const Memory&, number: u32) -> bool { return m.numbers[number].opcode == 0; }

fn isWrite(step: unused::Step) -> bool { return step.opcode == wasm::OP_local_set || step.opcode == wasm::OP_local_tee; }
fn write(m: Memory&, local: u32, number: u32) {
    m.log.push(Write { local, m.locals[local] });
    m.locals[local] = number;
    m.numbers[number].home = local;
}
fn forgetWritten(p: const unused::Pass&, m: Memory&, first: i64, last: i64) {
    for at in first..last { if isWrite(p.steps[at]) && !m.is_removed[at] { write(m, p.steps[at].operand, fresh(m)); } }
}
// The value of a local that had one of two others. A place in the storage of the same array stays one.
fn either(m: Memory&, first: u32, second: u32) -> u32 {
    if first == second { return first; }
    if isFresh(m, first) { m.numbers[first].is_fresh = false; }
    if isFresh(m, second) { m.numbers[second].is_fresh = false; }
    let s1 = storageOf(m, first);
    let s2 = storageOf(m, second);
    if isFresh(m, s1) { m.numbers[s1].is_fresh = false; }
    if isFresh(m, s2) { m.numbers[s2].is_fresh = false; }
    let number = fresh(m);
    if s1 != 0 && s1 == s2 { m.numbers[number].kind = Kind.inside; m.numbers[number].slot = s1; }
    return number;
}
// Notes what holds at a jump to the end of a construct.
fn leaveTo(m: Memory&, at: i64, facts: const Facts&) {
    let count = m.locals.len;
    let frame = m.frames[at];
    if !frame.has_exit {
        m.frames[at].exits = facts;
        m.frames[at].has_exit = true;
        if m.saved.len + count > most_saved { return; }
        m.frames[at].saved = m.saved.len;
        for local in 0..count { let number = m.locals[local]; m.saved.push(number); }
        return;
    }
    meet(m.frames[at].exits, facts);
    if frame.saved == none { return; }
    for local in 0..count {
        let number = m.locals[local];
        if m.saved[frame.saved + local] != number { m.saved[frame.saved + local] = either(m, m.saved[frame.saved + local], number); }
    }
}
// The locals after a construct have what they had at its exits.
fn takeSaved(m: Memory&, saved: i64) {
    for local in 0..m.locals.len {
        let number = m.saved[saved + local];
        if m.locals[local] != number { write(m, local as! u32, number); }
    }
}
fn goBack(m: Memory&, log: i64) {
    while m.log.len > log {
        let last = m.log[m.log.len - 1];
        m.locals[last.local] = last.before;
        m.log.pop();
    }
}

fn isLoad(opcode: u8) -> bool { return opcode >= wasm::OP_i32_load && opcode <= wasm::OP_i64_load32_u; }
fn widthOf(opcode: u8) -> i64 {
    if opcode == wasm::OP_i64_load || opcode == OP_f64_load || opcode == OP_i64_store || opcode == OP_f64_store { return 8; }
    if opcode == wasm::OP_i32_load8_s || opcode == wasm::OP_i32_load8_u || opcode == wasm::OP_i64_load8_s || opcode == wasm::OP_i64_load8_u { return 1; }
    if opcode == wasm::OP_i32_load16_s || opcode == wasm::OP_i32_load16_u || opcode == wasm::OP_i64_load16_s || opcode == wasm::OP_i64_load16_u { return 2; }
    if opcode == wasm::OP_i32_store8 || opcode == wasm::OP_i64_store8 { return 1; }
    if opcode == wasm::OP_i32_store16 || opcode == wasm::OP_i64_store16 { return 2; }
    return 4;
}
// The type of what a load gives.
fn typeOf(opcode: u8) -> u8 {
    if opcode == wasm::OP_f32_load { return wasm::VT_f32; }
    if opcode == OP_f64_load { return wasm::VT_f64; }
    return if opcode == wasm::OP_i64_load || opcode >= wasm::OP_i64_load8_s { wasm::VT_i64 } else { wasm::VT_i32 };
}
// The load that reads all of what a store writes, or 0.
fn loadFor(opcode: u8) -> u8 {
    if opcode == wasm::OP_i32_store { return wasm::OP_i32_load; }
    if opcode == wasm::OP_f32_store { return wasm::OP_f32_load; }
    if opcode == OP_i64_store { return wasm::OP_i64_load; }
    if opcode == OP_f64_store { return OP_f64_load; }
    return 0;
}
// Operations on numbers that only depend on their operands and never fail.
fn isPlainOperation(opcode: u8) -> bool {
    if opcode < wasm::OP_i32_eqz || opcode > 0xc4 { return false; }
    if (opcode >= wasm::OP_i32_div_s && opcode <= wasm::OP_i32_rem_u) || (opcode >= wasm::OP_i64_div_s && opcode <= wasm::OP_i64_rem_u) { return false; }
    return !(opcode >= 0xa8 && opcode <= 0xab) && !(opcode >= 0xae && opcode <= 0xb1);
}

// Whether these steps only make a value, so that they can go away with it.
fn isPlain(p: const unused::Pass&, m: const Memory&, first: i64, last: i64) -> bool {
    for at in first..last + 1 {
        let step = p.steps[at];
        let opcode = step.opcode;
        let is_value = opcode == wasm::OP_local_get || opcode == wasm::OP_global_get || opcode == wasm::OP_select ||
            (opcode >= wasm::OP_i32_const && opcode <= wasm::OP_f64_const) || isLoad(opcode) || isPlainOperation(opcode);
        if !is_value || step.acts || m.keeps[at] != no_local { return false; }
    }
    return true;
}
fn removeSteps(m: Memory&, first: i64, last: i64) {
    for at in first..last + 1 { m.is_removed[at] = true; m.changes[at] = Change.no; }
}
// A local that has this value here, or `no_local`.
fn homeOf(p: const unused::Pass&, m: Memory&, number: u32) -> u32 {
    let value = m.numbers[number];
    if value.home != no_local && m.locals[value.home] == number { return value.home; }
    if value.kept != no_local { return value.kept; }
    if value.maker == none || m.is_removed[value.maker] { return no_local; }
    m.added.push(typeOf(p.steps[value.maker].opcode));
    let local = (m.locals.len + m.added.len - 1) as! u32;
    m.numbers[number].kept = local;
    m.keeps[value.maker] = local;
    return local;
}

fn isAllocHelper(m: const Memory&, called: u32) -> bool {
    return called != no_local && (called == m.open || called == m.open_heap || called == m.open_array ||
        called == m.open_filled || called == m.create_empty || called == m.stack_alloc);
}
fn callNamed(p: const unused::Pass&, m: Memory&, facts: Facts&, step: unused::Step) -> bool {
    let base = m.stack.len - step.pops as i64;
    if step.operand == m.push { forgetArray(m, facts, m.stack[base].number); return true; }
    if step.operand == m.push_grow {
        let place = placeAt(m, m.stack[base + 1].number, 0);
        if place.area != Area.table || place.slot == 0 { return false; }
        forgetArray(m, facts, place.slot);
        return true;
    }
    if step.operand == m.check {
        markLive(m, m.stack[base].number);
        return true;
    }
    if isAllocHelper(m, step.operand) {
        forgetAlloc(m, facts);
        if step.operand == m.open { m.fresh_epoch += 1; }
        return true;
    }
    return false;
}
// Leaves out the steps that make a condition. The only thing that often stays is the address of a table entry in a local.
fn removeCondition(p: const unused::Pass&, m: Memory&, first: i64, end: i64) {
    var tee = end - 1;
    while tee > first && p.steps[tee].opcode != wasm::OP_local_tee { tee -= 1; }
    if isPlain(p, m, first, end - 1) { removeSteps(m, first, end - 1); return; }
    if p.steps[tee].opcode == wasm::OP_local_tee && isPlain(p, m, tee + 1, end - 1) && m.changes[tee] == Change.no && m.keeps[tee] == no_local && p.steps[tee].first == first {
        removeSteps(m, tee + 1, end - 1);
        m.changes[tee] = Change.write;
        return;
    }
    m.changes[end] = Change.drop_one;
}
// After a comparison that fails if a generation is another one, the one in the table is known.
fn learnGeneration(m: Memory&, facts: Facts&, condition: u32) {
    let compared = m.numbers[condition];
    if compared.opcode != wasm::OP_i32_ne { return; }
    for i in 0..facts.count {
        let fact = facts.items[i];
        if fact.place.area != Area.table || field(fact.place) != rt::entry_generation { continue; }
        if fact.value == compared.left {
            facts.items[i].value = compared.right;
            if !isZero(m, compared.right) { markLive(m, fact.place.slot); }
        } else if fact.value == compared.right {
            facts.items[i].value = compared.left;
            if !isZero(m, compared.left) { markLive(m, fact.place.slot); }
        }
    }
}
fn forgetLoop(m: const Memory&, facts: Facts&, keeps_generations: bool, keeps_table: bool, writes_alloc: bool, keeps_fixed: bool) {
    if !keeps_table && !keeps_fixed {
        forgetAll(facts, keeps_generations);
        return;
    }
    var kept: i64 = 0;
    for i in 0..facts.count {
        let place = facts.items[i].place;
        if place.area != Area.table { continue; }
        let keep_gen = keeps_generations && field(place) == rt::entry_generation;
        let keep_fixed = keeps_fixed && place.slot != 0 && m.numbers[place.slot].is_fixed && field(place) != rt::entry_generation;
        let keep_entry = keeps_table && (!writes_alloc || isLive(m, place.slot));
        if !keep_gen && !keep_fixed && !keep_entry { continue; }
        facts.items[kept] = facts.items[i];
        kept += 1;
    }
    facts.count = kept;
}
fn skipOperandsBack(p: const unused::Pass&, first: i64, start: i64, skip: i64) -> i64 {
    var k = start;
    var need = skip;
    while k >= first && need > 0 {
        let step = p.steps[k];
        let op = step.opcode;
        if op == wasm::OP_block || op == wasm::OP_loop || op == wasm::OP_if_ || op == wasm::OP_else_ ||
            op == wasm::OP_end || step.jumps || op == wasm::OP_unreachable_ || op == wasm::OP_return_ {
            return none;
        }
        need = need - step.pushes as i64 + step.pops as i64;
        k -= 1;
    }
    if need != 0 || k < first { return none; }
    return k;
}
recursive fn exprIsStorage(p: const unused::Pass&, m: const Memory&, storage_locals: const bool[:], loop_first: i64, first: i64, end: i64, depth: i64) -> bool {
    if end < first || depth > 4 { return false; }
    let step = p.steps[end];
    let op = step.opcode;
    if op == wasm::OP_local_get || op == wasm::OP_local_tee {
        if (step.operand as i64) < m.locals.len && (storageOf(m, m.locals[step.operand]) != 0 || storage_locals[step.operand]) { return true; }
        if op == wasm::OP_local_tee { return exprIsStorage(p, m, storage_locals, loop_first, first, end - 1, depth + 1); }
        if end == first && end > loop_first {
            let prev = p.steps[end - 1];
            if prev.opcode == wasm::OP_local_set && prev.operand == step.operand && prev.first >= loop_first {
                return exprIsStorage(p, m, storage_locals, loop_first, prev.first, end - 2, depth + 1);
            }
        }
        return false;
    }
    if op == wasm::OP_i32_load && !unused::isOtherMemory(p, step) {
        let offset = unused::offsetOf(p, step) as i64;
        if offset == (rt::flat_owner_base + rt::entry_base) as i64 {
            return !exprIsStorage(p, m, storage_locals, loop_first, first, end - 1, depth + 1);
        }
        if offset == rt::entry_base as i64 && end > first {
            let prev = p.steps[end - 1];
            if (prev.opcode == wasm::OP_local_get || prev.opcode == wasm::OP_local_tee) &&
                (prev.operand as i64) < m.locals.len {
                let p0 = placeAt(m, m.locals[prev.operand], rt::entry_base);
                if p0.area == Area.table && field(p0) == rt::entry_base { return true; }
            }
        }
        return false;
    }
    if op == wasm::OP_i32_add {
        if exprIsStorage(p, m, storage_locals, loop_first, first, end - 1, depth + 1) { return true; }
        let left_end = skipOperandsBack(p, first, end - 1, 1);
        if left_end != none && exprIsStorage(p, m, storage_locals, loop_first, first, left_end, depth + 1) { return true; }
        return false;
    }
    return false;
}
fn storeAddrIsStorage(p: const unused::Pass&, m: const Memory&, storage_locals: const bool[:], loop_first: i64, at: i64, skip: i64) -> bool {
    let step = p.steps[at];
    if step.first < loop_first { return false; }
    let addr_end = skipOperandsBack(p, step.first, at - 1, skip);
    if addr_end == none { return false; }
    return exprIsStorage(p, m, storage_locals, loop_first, step.first, addr_end, 0);
}
// What a loop may change before it comes back to its beginning.
// Returns (writes_table, writes_alloc, keeps_fixed).
fn enterLoop(p: const unused::Pass&, m: Memory&, facts: Facts&, first: i64, last: i64, self_invalidates_fixed: bool) -> bool, bool, bool {
    var writes = false;
    var keeps_generations = true;
    var writes_table = false;
    var writes_alloc = false;
    var keeps_fixed = !self_invalidates_fixed;
    var storage_locals: bool[>..<] = [];
    storage_locals.resize(m.locals.len, false);
    for at in first..last {
        let step = p.steps[at];
        let op = step.opcode;
        if op == wasm::OP_loop || op == wasm::OP_else_ || op == wasm::OP_end {
            for li in 0..storage_locals.len { storage_locals[li] = false; }
        } else if (op == wasm::OP_local_set || op == wasm::OP_local_tee) && (step.operand as i64) < storage_locals.len {
            let is_st = step.first >= first && at > step.first &&
                exprIsStorage(p, m, storage_locals[..], first, step.first, at - 1, 0);
            storage_locals[step.operand] = is_st;
        } else if op == wasm::OP_call {
            if m.release[step.operand] { keeps_generations = false; }
            if m.invalidates_fixed[step.operand] { keeps_fixed = false; }
            if !m.reads_only[step.operand] {
                writes = true;
                if isAllocHelper(m, step.operand) { writes_alloc = true; }
                else if !m.writes_table[step.operand] {
                    if m.writes_alloc[step.operand] { writes_alloc = true; }
                } else { writes_table = true; }
            }
        } else if op == wasm::OP_call_indirect {
            if m.table_releases[step.operand] { keeps_generations = false; }
            if m.table_invalidates_fixed[step.operand] { keeps_fixed = false; }
            if !m.table_reads_only[step.operand] {
                writes = true;
                if !m.table_writes_table[step.operand] {
                    if m.table_writes_alloc[step.operand] { writes_alloc = true; }
                } else { writes_table = true; }
            }
        } else if (op == wasm::OP_prefix_fc && step.pushes == 0) {
            writes = true;
            if step.pops != 3 || !storeAddrIsStorage(p, m, storage_locals[..], first, at, 2) { writes_table = true; }
        } else if (op == wasm::OP_prefix_fd && step.pushes == 0) {
            writes = true;
            if step.pops != 2 || !storeAddrIsStorage(p, m, storage_locals[..], first, at, 1) { writes_table = true; }
        } else if op == wasm::OP_memory_grow { writes = true; writes_table = true; keeps_fixed = false; }
        else if unused::isStore(op) && !unused::isOtherMemory(p, step) {
            writes = true;
            if !storeAddrIsStorage(p, m, storage_locals[..], first, at, 1) {
                writes_table = true;
                let offset = unused::offsetOf(p, step);
                if offset == rt::entry_generation || offset == rt::flat_owner_base + rt::entry_generation { keeps_generations = false; }
            }
        }
    }
    if writes {
        forgetLoop(m, facts, keeps_generations, !writes_table, writes_alloc, keeps_fixed);
        if !keeps_generations { m.live_epoch += 1; }
    }
    forgetGlobalsInRange(p, m, first, last);
    return writes_table || !keeps_generations, writes_alloc, keeps_fixed;
}

// Hoists loop-invariant Area.table loads (`entry_base`, `entry_length`, `entry_capacity`)
// out of loops that never mutate existing owner entries (or fixed/frozen array parameters
// out of loops that preserve them).
fn hoistLoopTableLoads(p: const unused::Pass&, m: Memory&, facts: Facts&, loop_at: i64, loop_end: i64, pre_loop_numbers: u32, writes_alloc: bool, only_fixed: bool) {
    if m.hoists.len >= 32 { return; }
    var hoisted: i64 = 0;
    var in_header = true;
    for at in loop_at + 1..loop_end {
        let step = p.steps[at];
        let op = step.opcode;
        var is_table_load = false;
        if op == wasm::OP_i32_load && !unused::isOtherMemory(p, step) && at > loop_at + 1 &&
            p.steps[at - 1].opcode == wasm::OP_local_get {
            let loc = p.steps[at - 1].operand;
            if (loc as i64) < m.locals.len && m.locals[loc] < pre_loop_numbers {
                let off = unused::offsetOf(p, step);
                let place = placeAt(m, m.locals[loc], off);
                if place.area == Area.table && place.slot != 0 && field(place) != rt::entry_generation {
                    is_table_load = true;
                    let is_fixed_slot = m.numbers[place.slot].is_fixed;
                    if only_fixed && !is_fixed_slot {
                        // In a table-writing loop, only fixed/frozen array parameters are invariant.
                    } else {
                        let safe_live = is_fixed_slot || isLive(m, place.slot);
                        let safe_header = !only_fixed && in_header && (!writes_alloc || wasm::trustOwners());
                        if (safe_live || safe_header) && hoisted < 8 && m.hoists.len < 32 &&
                            findFact(facts, place, wasm::OP_i32_load) == none {
                            if safe_header && wasm::trustOwners() { markLive(m, place.slot); }
                            m.added.push(wasm::VT_i32);
                            let dst = (m.locals.len + m.added.len - 1) as! u32;
                            let val = fresh(m);
                            m.numbers[val].kind = Kind.loaded;
                            m.numbers[val].round = m.round;
                            m.numbers[val].kept = dst;
                            if field(place) == rt::entry_base {
                                m.numbers[val].kind = Kind.base;
                                m.numbers[val].slot = place.slot;
                            }
                            learn(facts, Fact { place, wasm::OP_i32_load, 4, val });
                            m.hoists.push(Hoist { at: loop_at, local: loc, offset: off, dst: dst });
                            m.has_changed = true;
                            hoisted += 1;
                        }
                    }
                }
            }
        }
        if in_header {
            let pure_step = op == wasm::OP_block || op == wasm::OP_nop || op == wasm::OP_drop || op == wasm::OP_select ||
                op == wasm::OP_local_get || op == wasm::OP_local_set || op == wasm::OP_local_tee || op == wasm::OP_global_get ||
                (op >= wasm::OP_i32_const && op <= wasm::OP_f64_const) || isPlainOperation(op) || is_table_load;
            if !pure_step { in_header = false; }
        }
    }
}

// Follows the values through a body and decides what becomes of each step.
fn follow(p: const unused::Pass&, m: Memory&, addresses: const u8[:], arrays: u64, fixed_arrays: u64, self_invalidates_fixed: bool) {
    let count = p.steps.len;
    m.numbers.clear(); m.heads.clear(); m.heads.resize(buckets, 0);
    m.saved.clear(); m.locals.clear(); m.log.clear(); m.globals.clear(); m.glog.clear(); m.livelog.clear();
    m.stack.clear(); m.frames.clear(); m.added.clear(); m.hoists.clear();
    m.ends.clear(); m.ends.resize(count, none);
    m.is_removed.clear(); m.is_removed.resize(count, false);
    m.changes.clear(); m.changes.resize(count, Change.no);
    m.sources.clear(); m.sources.resize(count, no_local);
    m.keeps.clear(); m.keeps.resize(count, no_local);
    m.has_changed = false;
    m.round = 0;
    m.fresh_epoch = 0;
    m.live_epoch = 0;
    // Number 0 is no value.
    let _ = fresh(m);
    for w in 0..m.gwords { m.used_globals[w] = 0; }
    m.has_used_globals = false;
    for step, at in p.steps {
        if step.opcode == wasm::OP_end && step.begin >= 0 { m.ends[step.begin] = at; }
        else if step.opcode == wasm::OP_global_get && (step.operand as i64) < m.gcount && m.mutable_global[step.operand] {
            m.used_globals[(step.operand >> 6) as i64] |= (1 as u64) << (step.operand & 63);
            m.has_used_globals = true;
        }
    }
    for _, local in p.kinds { m.locals.push(fresh(m)); m.numbers[m.locals[local]].home = local as! u32; }
    for _ in 0..m.gcount { m.globals.push(fresh(m)); }
    if arrays != 0 || fixed_arrays != 0 {
        let limit = if p.params < 64 { p.params } else { 64 };
        for param in 0..limit {
            if ((arrays >> (param as u32)) & 1) != 0 { markLive(m, m.locals[param]); }
            if !self_invalidates_fixed && ((fixed_arrays >> (param as u32)) & 1) != 0 {
                m.numbers[m.locals[param]].is_fixed = true;
                markLive(m, m.locals[param]);
            }
        }
    }
    for at in 0..addresses.len / 2 {
        let local = addresses[at * 2] as u32;
        let of = addresses[at * 2 + 1];
        var address = fresh(m);
        if of == wasm::address_storage {
            let slot = fresh(m);
            m.numbers[address].kind = Kind.base;
            m.numbers[address].slot = slot;
            markLive(m, slot);
        } else {
            let slot = if of == wasm::address_entry { address } else { m.locals[of] };
            markLive(m, slot);
            address = plus(m, slot, rt::flat_owner_base);
        }
        m.locals[local] = address;
        m.numbers[address].home = local;
    }
    var facts = Facts {};
    var is_dead = false;
    var at: i64 = -1;
    while at + 1 < count {
        at += 1;
        let step = p.steps[at];
        let opcode = step.opcode;
        if opcode == wasm::OP_block || opcode == wasm::OP_loop || opcode == wasm::OP_if_ {
            if opcode == wasm::OP_if_ {
                let condition = m.stack[m.stack.len - 1];
                m.stack.pop();
                if isZero(m, condition.number) && !step.has_else && p.steps[m.ends[at]].pushes == 0 {
                    m.has_changed = true;
                    let end = m.ends[at];
                    removeSteps(m, at, end);
                    removeCondition(p, m, step.first, at);
                    at = end;
                    continue;
                }
                if !is_dead && p.steps[at + 1].opcode == wasm::OP_unreachable_ { learnGeneration(m, facts, condition.number); }
            }
            if opcode == wasm::OP_loop {
                let pre_loop_numbers = m.numbers.len as! u32;
                forgetWritten(p, m, at, m.ends[at]);
                let writes_table, writes_alloc, keeps_fixed = enterLoop(p, m, facts, at, m.ends[at], self_invalidates_fixed);
                if !is_dead && (!writes_table || keeps_fixed) {
                    hoistLoopTableLoads(p, m, facts, at, m.ends[at], pre_loop_numbers, writes_alloc, writes_table);
                }
                m.round += 1;
                m.fresh_epoch += 1;
            }
            m.frames.push(Frame { at: at, height: m.stack.len, log: m.log.len, glog: m.glog.len, livelog: m.livelog.len, before: facts, exits: Facts {}, .. });
            continue;
        }
        if opcode == wasm::OP_else_ {
            let last = m.frames.len - 1;
            if !is_dead { leaveTo(m, last, facts); }
            facts = m.frames[last].before;
            is_dead = false;
            goBack(m, m.frames[last].log);
            goBackGlobals(m, m.frames[last].glog);
            goBackLive(m, m.frames[last].livelog);
            m.stack.resize(m.frames[last].height);
            continue;
        }
        if opcode == wasm::OP_end {
            if step.begin < 0 { continue; }
            let begin = p.steps[step.begin];
            let last = m.frames.len - 1;
            let guard_dead = begin.opcode == wasm::OP_if_ && !begin.has_else && is_dead && !m.frames[last].has_exit;
            let single_block = begin.opcode == wasm::OP_block && !m.frames[last].has_exit && !is_dead;
            if !is_dead { leaveTo(m, last, facts); }
            if begin.opcode == wasm::OP_if_ && !begin.has_else {
                goBack(m, m.frames[last].log);
                facts = m.frames[last].before;
                leaveTo(m, last, facts);
            }
            is_dead = !m.frames[last].has_exit;
            facts = m.frames[last].exits;
            if !single_block {
                goBackLive(m, m.frames[last].livelog);
                goBackGlobals(m, m.frames[last].glog);
                if !guard_dead && !is_dead && begin.opcode != wasm::OP_loop { forgetGlobalsInRange(p, m, step.begin, at); }
            }
            if is_dead { facts.count = 0; }
            else if m.frames[last].saved != none { takeSaved(m, m.frames[last].saved); }
            else { forgetWritten(p, m, step.begin, at); m.round += 1; m.fresh_epoch += 1; }
            if step.pushes != 0 { m.round += 1; m.fresh_epoch += 1; }
            m.stack.resize(m.frames[last].height);
            m.frames.pop();
            for _ in 0..step.pushes { m.stack.push(Value { fresh(m), if step.pushes == 1 { at } else { none } }); }
            continue;
        }
        if opcode == wasm::OP_br || opcode == wasm::OP_br_if || opcode == wasm::OP_br_table {
            let targets = if opcode == wasm::OP_br_table { unused::tableLength(p, step) as i64 } else { 1 };
            for i in 0..targets {
                let target = if opcode == wasm::OP_br_table { p.targets[step.operand as i64 + i] } else { step.target };
                if is_dead || target < 0 || p.steps[target].opcode == wasm::OP_loop { continue; }
                for frame in 0..m.frames.len { if m.frames[frame].at == target { leaveTo(m, frame, facts); } }
            }
            if opcode == wasm::OP_br { is_dead = true; continue; }
            m.stack.pop();
            if opcode == wasm::OP_br_table { is_dead = true; }
            continue;
        }
        if opcode == wasm::OP_return_ || opcode == wasm::OP_unreachable_ { is_dead = true; continue; }
        if opcode == wasm::OP_local_get {
            m.stack.push(Value { m.locals[step.operand], at });
            continue;
        }
        if isWrite(step) {
            let value = m.stack[m.stack.len - 1];
            write(m, step.operand, value.number);
            if opcode == wasm::OP_local_set { m.stack.pop(); }
            continue;
        }
        let base = m.stack.len - step.pops as i64;
        var result: u32 = 0;
        if opcode == wasm::OP_i32_const { result = constant(m, unused::constantOf(p, at)); }
        else if opcode == wasm::OP_global_get {
            if (step.operand as i64) < m.gcount {
                result = m.globals[step.operand];
                if m.is_env_global[step.operand] { m.numbers[result].is_env = true; }
            }
        } else if opcode == wasm::OP_global_set {
            let val = m.stack[base].number;
            if isFresh(m, val) { m.numbers[val].is_fresh = false; }
            let stored_slot = storageOf(m, val);
            if isFresh(m, stored_slot) { m.numbers[stored_slot].is_fresh = false; }
            if (step.operand as i64) < m.gcount && m.mutable_global[step.operand] {
                writeGlobal(m, step.operand, val);
            }
        } else if opcode == wasm::OP_select {
            let left = m.stack[base].number;
            let right = m.stack[base + 1].number;
            if isFresh(m, left) { m.numbers[left].is_fresh = false; }
            if isFresh(m, right) { m.numbers[right].is_fresh = false; }
            let s1 = storageOf(m, left);
            let s2 = storageOf(m, right);
            if isFresh(m, s1) { m.numbers[s1].is_fresh = false; }
            if isFresh(m, s2) { m.numbers[s2].is_fresh = false; }
        } else if isLoad(opcode) && !unused::isOtherMemory(p, step) {
            let place = placeAt(m, m.stack[base].number, unused::offsetOf(p, step));
            if wasm::trustOwners() && !is_dead && place.area == Area.table && place.slot != 0 && field(place) != rt::entry_generation {
                markLive(m, place.slot);
            }
            let known = findFact(facts, place, opcode);
            if known != none && !is_dead {
                result = facts.items[known].value;
                // `sure` looks for comparisons of generations as they are.
                let is_generation = place.area == Area.table && field(place) == rt::entry_generation;
                let local = if is_generation { no_local } else { homeOf(p, m, result) };
                if local != no_local {
                    m.has_changed = true;
                    m.sources[at] = local;
                    if isPlain(p, m, step.first, at) { removeSteps(m, step.first, at); m.changes[at] = Change.read; }
                    else { m.changes[at] = Change.drop_and_read; }
                }
            } else {
                result = fresh(m, at);
                m.numbers[result].kind = Kind.loaded;
                m.numbers[result].round = m.round;
                if place.area == Area.storage { m.numbers[result].slot = place.slot; }
                if place.area == Area.table && opcode == wasm::OP_i32_load && field(place) == rt::entry_base && place.slot != 0 {
                    m.numbers[result].kind = Kind.base;
                    m.numbers[result].slot = place.slot;
                }
                learn(facts, Fact { place, opcode, widthOf(opcode), result });
            }
        } else if unused::isStore(opcode) && !unused::isOtherMemory(p, step) {
            let place = placeAt(m, m.stack[base].number, unused::offsetOf(p, step));
            let value = m.stack[base + 1].number;
            let load = loadFor(opcode);
            let known = if load == 0 { none } else { findFact(facts, place, load) };
            if known != none && facts.items[known].value == value && !is_dead {
                m.has_changed = true;
                if isPlain(p, m, step.first, at - 1) { removeSteps(m, step.first, at); } else { m.changes[at] = Change.drop_two; }
            } else {
                forgetPlace(m, facts, place, widthOf(opcode));
                if isFresh(m, value) { m.numbers[value].is_fresh = false; }
                let stored_slot = storageOf(m, value);
                if isFresh(m, stored_slot) { m.numbers[stored_slot].is_fresh = false; }
                if opcode == wasm::OP_i32_store && place.area != Area.table && mayBeArray(m, value) { m.round += 1; }
                if load != 0 { learn(facts, Fact { place, load, widthOf(opcode), value }); }
            }
        } else if opcode == wasm::OP_prefix_fc && step.pushes == 0 {
            // Bytes that are copied or filled.
            m.round += 1;
            let place = placeAt(m, m.stack[base].number, 0);
            if place.area == Area.storage { forgetPlace(m, facts, Place { Area.storage, 0, 0, place.slot, .. }, 1 << 40); } else { forgetAll(facts, false); m.live_epoch += 1; m.fresh_epoch += 1; }
        } else if opcode == wasm::OP_prefix_fd && step.pushes == 0 {
            let place = placeAt(m, m.stack[base].number, 0);
            if place.area == Area.storage { forgetPlace(m, facts, Place { Area.storage, 0, 0, place.slot, .. }, 1 << 40); } else { forgetAll(facts, false); m.live_epoch += 1; m.fresh_epoch += 1; }
        } else if opcode == wasm::OP_call || opcode == wasm::OP_call_indirect {
            let reads = if opcode == wasm::OP_call_indirect { m.table_reads_only[step.operand] } else { m.reads_only[step.operand] };
            let named = opcode == wasm::OP_call && callNamed(p, m, facts, step);
            if !reads && !named {
                let keeps = if opcode == wasm::OP_call_indirect { !m.table_releases[step.operand] } else { !m.release[step.operand] };
                let wt = if opcode == wasm::OP_call_indirect { m.table_writes_table[step.operand] } else { m.writes_table[step.operand] };
                let wa = if opcode == wasm::OP_call_indirect { m.table_writes_alloc[step.operand] } else { m.writes_alloc[step.operand] };
                let kf = !self_invalidates_fixed && (if opcode == wasm::OP_call_indirect {
                    !m.table_invalidates_fixed[step.operand]
                } else {
                    !m.invalidates_fixed[step.operand]
                });
                forgetLoop(m, facts, keeps, keeps && !wt, wa, kf);
                if !keeps { m.live_epoch += 1; }
                m.round += 1;
                m.fresh_epoch += 1;
            }
            if opcode == wasm::OP_call {
                forgetGlobalsMask(m, step.operand as i64);
                if step.operand == m.check { result = plus(m, m.stack[base].number, rt::flat_owner_base); }
                if step.operand == m.push { result = fresh(m); m.numbers[result].kind = Kind.inside; m.numbers[result].slot = m.stack[base].number; }
            } else {
                forgetGlobalsMask(m, m.total + step.operand as i64);
            }
        } else if isPlainOperation(opcode) && step.pushes == 1 {
            let left = m.stack[base].number;
            let right = if step.pops == 2 { m.stack[base + 1].number } else { 0 };
            result = operation(m, opcode, left, right);
            if opcode == wasm::OP_i32_or && !is_dead && step.pops == 2 {
                let left_val = m.stack[base];
                let right_val = m.stack[base + 1];
                if isZero(m, right) && right_val.at != none && isPlain(p, m, p.steps[right_val.at].first, right_val.at) {
                    m.has_changed = true;
                    removeSteps(m, p.steps[right_val.at].first, right_val.at);
                    m.is_removed[at] = true;
                    m.changes[at] = Change.no;
                    m.stack.resize(base);
                    m.stack.push(Value { left, left_val.at });
                    continue;
                }
                if isZero(m, left) && left_val.at != none && isPlain(p, m, p.steps[left_val.at].first, left_val.at) {
                    m.has_changed = true;
                    removeSteps(m, p.steps[left_val.at].first, left_val.at);
                    m.is_removed[at] = true;
                    m.changes[at] = Change.no;
                    m.stack.resize(base);
                    m.stack.push(Value { right, right_val.at });
                    continue;
                }
            }
            if result != left && isFresh(m, left) && !(opcode == wasm::OP_i32_add && isConstant(m, right)) {
                m.numbers[left].is_fresh = false;
            }
            if right != 0 && result != right && isFresh(m, right) && !(opcode == wasm::OP_i32_add && isConstant(m, left)) {
                m.numbers[right].is_fresh = false;
            }
        }
        m.stack.resize(base);
        for _ in 0..step.pushes {
            if result == 0 { result = fresh(m); }
            m.stack.push(Value { result, if step.pushes == 1 { at } else { none } });
            if step.pushes > 1 { result = 0; }
        }
        if opcode == wasm::OP_call && isAllocHelper(m, step.operand) && step.operand != m.stack_alloc && step.pushes >= 2 {
            let first = m.stack.len - step.pushes as i64;
            let slot = m.stack[first].number;
            let gen = m.stack[first + 1].number;
            markLive(m, slot);
            if step.operand != m.open {
                m.numbers[slot].is_fresh = true;
                m.numbers[slot].fresh_epoch = m.fresh_epoch;
            }
            learn(facts, Fact {
                Place { Area.table, slot, (rt::flat_owner_base + rt::entry_generation) as i64, slot, false },
                wasm::OP_i32_load, 4, gen
            });
            if (step.operand == m.open_array || step.operand == m.open_heap) && step.pushes >= 3 {
                let ptr = m.stack[first + 2].number;
                m.numbers[ptr].kind = Kind.base;
                m.numbers[ptr].slot = slot;
                learn(facts, Fact {
                    Place { Area.table, slot, (rt::flat_owner_base + rt::entry_base) as i64, slot, false },
                    wasm::OP_i32_load, 4, ptr
                });
            }
        }
    }
}

fn change(p: const unused::Pass&, m: Memory&) {
    m.out.clear();
    let count = p.kinds.len - p.params + m.added.len;
    wasm::uleb(m.out, count as! u64);
    for kind in p.kinds[p.params..] { wasm::byte(m.out, 1); wasm::byte(m.out, kind); }
    for kind in m.added { wasm::byte(m.out, 1); wasm::byte(m.out, kind); }
    var hi: i64 = 0;
    for step, at in p.steps {
        while hi < m.hoists.len && m.hoists[hi].at == at {
            let h = m.hoists[hi];
            wasm::localOp(m.out, wasm::OP_local_get, h.local);
            wasm::byte(m.out, wasm::OP_i32_load);
            wasm::byte(m.out, 2);
            wasm::uleb(m.out, h.offset as u64);
            wasm::localOp(m.out, wasm::OP_local_set, h.dst);
            hi += 1;
        }
        match m.changes[at] {
            no => { if !m.is_removed[at] { m.out.append(p.code[step.at..step.end]); } },
            read => { wasm::localOp(m.out, wasm::OP_local_get, m.sources[at]); },
            drop_and_read => { wasm::byte(m.out, wasm::OP_drop); wasm::localOp(m.out, wasm::OP_local_get, m.sources[at]); },
            write => { wasm::localOp(m.out, wasm::OP_local_set, step.operand); },
            drop_one => { wasm::byte(m.out, wasm::OP_drop); },
            drop_two => { wasm::byte(m.out, wasm::OP_drop); wasm::byte(m.out, wasm::OP_drop); },
        }
        if m.keeps[at] != no_local { wasm::localOp(m.out, wasm::OP_local_tee, m.keeps[at]); }
    }
}

fn isNamed(module: const wasm::Module&, function: i64, name: const u8[:]) -> bool {
    return function < module.names.len && module.names[function].present && wasm::text(module, module.names[function].text) == name;
}

struct Edge { caller: u32, next: u32 }
root struct CallGraph {
    heads: u32[>..<] = [],
    edges: Edge[>..<] = []
}
fn addEdge(g: CallGraph&, caller: i64, target: i64) {
    g.edges.push(Edge { caller as! u32, g.heads[target] });
    g.heads[target] = g.edges.len as! u32;
}
fn setAllGlobals(m: Memory&, node: i64) {
    let base = node * m.gwords;
    for w in 0..m.gwords { m.writes_global[base + w] = 0xffffffffffffffff; }
}
fn setGlobalBit(m: Memory&, node: i64, g: u32) {
    if (g as i64) >= m.gcount { return; }
    m.writes_global[node * m.gwords + (g >> 6) as i64] |= (1 as u64) << (g & 63);
}

fn isTableSafeRuntime(module: const wasm::Module&, function: i64) -> bool {
    if function >= module.names.len || !module.names[function].present { return false; }
    let name = wasm::text(module, module.names[function].text);
    return name == "runtime.check" || name == "runtime.open" || name == "runtime.open_heap" ||
        name == "runtime.open_array" || name == "runtime.open_filled" || name == "runtime.create_empty" ||
        name == "runtime.stack" || name == "runtime.stack_slow" || name == "runtime.rewind_stack" ||
        name == "runtime.rewind_stack_slow" || name == "runtime.heap_alloc" || name == "runtime.heap_free" ||
        name == "runtime.alloc_raw";
}

fn isAllocRuntime(module: const wasm::Module&, function: i64) -> bool {
    if function >= module.names.len || !module.names[function].present { return false; }
    let name = wasm::text(module, module.names[function].text);
    return name == "runtime.open" || name == "runtime.open_heap" || name == "runtime.open_array" ||
        name == "runtime.open_filled" || name == "runtime.create_empty" || name == "runtime.stack" ||
        name == "runtime.stack_slow" || name == "runtime.alloc_raw";
}

fn hasEntryParam(module: const wasm::Module&, index: i64) -> bool {
    let addrs = wasm::types(module, module.functions[index].addresses);
    for i in 0..addrs.len / 2 {
        if addrs[i * 2 + 1] != wasm::address_storage { return true; }
    }
    return false;
}

fn propagateBool(graph: const CallGraph&, flags: bool[>..<]&) {
    var waiting: u32[>..<] = [];
    for f, id in flags { if f { waiting.push(id as! u32); } }
    var next: i64 = 0;
    while next < waiting.len {
        var link = graph.heads[waiting[next]];
        next += 1;
        while link != 0 {
            let edge = graph.edges[link - 1];
            link = edge.next;
            if flags[edge.caller] { continue; }
            flags[edge.caller] = true;
            waiting.push(edge.caller);
        }
    }
}

// Compute exact memory-write, table-write, alloc, and global-write summaries over the call graph.
// Unlike unused::findPure, loops and traps do not write memory.
fn findEffects(module: const wasm::Module&, p: unused::Pass&, m: Memory&) {
    let imports = module.imports.len;
    let total = imports + module.functions.len;
    let sigs = module.signatures.len;
    let nodes = total + sigs;
    m.total = total;
    m.gcount = module.globals.len;
    m.gwords = (m.gcount + 63) / 64;
    m.mutable_global.clear();
    m.is_env_global.clear();
    for glob in module.globals {
        m.mutable_global.push(glob.mutable);
        m.is_env_global.push(glob.effect_env);
    }
    m.writes_global.clear();
    m.writes_global.resize(nodes * m.gwords, 0);
    m.used_globals.clear();
    m.used_globals.resize(m.gwords, 0);
    m.dirty_globals.clear();
    m.dirty_globals.resize(m.gwords, 0);

    var writes_mem: bool[>..<] = [];
    writes_mem.resize(nodes, false);
    var writes_tbl: bool[>..<] = [];
    writes_tbl.resize(nodes, false);
    var writes_alc: bool[>..<] = [];
    writes_alc.resize(nodes, false);
    var inv_fixed: bool[>..<] = [];
    inv_fixed.resize(nodes, false);
    var graph = CallGraph {};
    graph.heads.resize(nodes, 0);

    for i in 0..imports {
        writes_mem[i] = true;
        writes_tbl[i] = true;
        writes_alc[i] = true;
        if !sure::isSafeImport(module, i) { inv_fixed[i] = true; }
        setAllGlobals(m, i);
    }
    for item in module.exports {
        if item.kind == wasm::EXPORT_function && (item.index as i64) < total { inv_fixed[item.index] = true; }
    }
    for called in module.table {
        let sig = if called < imports { module.imports[called].signature } else { module.functions[called - imports].signature };
        addEdge(graph, total + sig, called);
    }
    for function, index in module.functions {
        if function.body.len == 0 { continue; }
        let id = imports + index;
        let summary = p.summaries[index];
        let is_rt = id < module.names.len && module.names[id].present && isRuntime(module, id);
        if is_rt {
            if isNamed(module, id, "runtime.free_persistent") || isNamed(module, id, "runtime.reset") ||
                isNamed(module, id, "runtime.undo_rewind") {
                inv_fixed[id] = true;
            }
        }
        if !summary.readable {
            writes_mem[id] = true;
            writes_tbl[id] = !is_rt || !isTableSafeRuntime(module, id);
            writes_alc[id] = true;
            if !is_rt { inv_fixed[id] = true; }
            setAllGlobals(m, id);
        } else {
            if function.prepares || summary.writes_memory { writes_mem[id] = true; }
            for global in p.written_globals[summary.first_global..summary.end_global] {
                setGlobalBit(m, id, global);
                if global == m.stacks.owner_top || global == m.stacks.stack_pointer { writes_alc[id] = true; }
                if !is_rt && global == m.stacks.owner_top { inv_fixed[id] = true; }
            }
            if is_rt {
                if !isTableSafeRuntime(module, id) { writes_tbl[id] = true; }
                if isAllocRuntime(module, id) { writes_alc[id] = true; }
            } else if function.prepares {
                writes_tbl[id] = true;
                writes_alc[id] = true;
            } else if summary.writes_memory {
                var calls_chk = false;
                if m.check != no_local {
                    for target in p.called[summary.first..summary.end] {
                        if target == m.check { calls_chk = true; break; }
                    }
                }
                if summary.touches_table || hasEntryParam(module, index) || calls_chk {
                    writes_tbl[id] = true;
                }
            }
        }
        for target in p.called[summary.first..summary.end] {
            addEdge(graph, id, unused::nodeOf(module, target));
        }
    }

    propagateBool(graph, writes_mem);
    propagateBool(graph, writes_tbl);
    propagateBool(graph, writes_alc);
    propagateBool(graph, inv_fixed);
    m.reads_only.clear();
    m.writes_table.clear();
    m.writes_alloc.clear();
    m.invalidates_fixed.clear();
    for i in 0..total {
        let is_const = i >= imports && module.functions[i - imports].is_constant;
        m.reads_only.push(is_const || !writes_mem[i]);
        m.writes_table.push(!is_const && writes_tbl[i]);
        m.writes_alloc.push(!is_const && writes_alc[i]);
        m.invalidates_fixed.push(!is_const && inv_fixed[i]);
    }
    m.table_reads_only.clear();
    m.table_writes_table.clear();
    m.table_writes_alloc.clear();
    m.table_invalidates_fixed.clear();
    for sig in 0..sigs {
        m.table_reads_only.push(!writes_mem[total + sig]);
        m.table_writes_table.push(writes_tbl[total + sig]);
        m.table_writes_alloc.push(writes_alc[total + sig]);
        m.table_invalidates_fixed.push(inv_fixed[total + sig]);
    }

    // Propagate writes_global bitsets backward through callers and table signatures.
    if m.gwords > 0 {
        var waiting: u32[>..<] = [];
        var in_queue: bool[>..<] = [];
        in_queue.resize(nodes, false);
        for id in 0..nodes {
            var any = false;
            let base = id * m.gwords;
            for w in 0..m.gwords { if m.writes_global[base + w] != 0 { any = true; break; } }
            if any { in_queue[id] = true; waiting.push(id as! u32); }
        }
        var next: i64 = 0;
        while next < waiting.len {
            let cur = waiting[next] as i64;
            next += 1;
            in_queue[cur] = false;
            let src = cur * m.gwords;
            var link = graph.heads[cur];
            while link != 0 {
                let edge = graph.edges[link - 1];
                link = edge.next;
                let dst = (edge.caller as i64) * m.gwords;
                var changed = false;
                for w in 0..m.gwords {
                    let before = m.writes_global[dst + w];
                    let after = before | m.writes_global[src + w];
                    if after != before { m.writes_global[dst + w] = after; changed = true; }
                }
                if changed && !in_queue[edge.caller] {
                    in_queue[edge.caller] = true;
                    waiting.push(edge.caller);
                }
            }
        }
    }
}

fn writesGlobal(m: const Memory&, node: i64, g: u32) -> bool {
    if (g as i64) >= m.gcount { return true; }
    return ((m.writes_global[node * m.gwords + (g >> 6) as i64] >> (g & 63)) & 1) != 0;
}

struct EscFrame {
    at: i64,
    opcode: u8,
    before: bool,
    has_exit: bool = false,
    exit_live: bool = false,
}

fn isEscSaveAt(p: const unused::Pass&, at: i64, esc: u32, saved: u32) -> bool {
    if at + 3 >= p.steps.len { return false; }
    return p.steps[at].opcode == wasm::OP_global_get && p.steps[at].operand == esc &&
        p.steps[at + 1].opcode == wasm::OP_local_set && p.steps[at + 1].operand == saved &&
        p.steps[at + 2].opcode == wasm::OP_i32_const && unused::constantOf(p, at + 2) == 0xffffffff &&
        p.steps[at + 3].opcode == wasm::OP_global_set && p.steps[at + 3].operand == esc;
}

fn isEscMergeDirectAt(p: const unused::Pass&, at: i64, esc: u32, saved: u32) -> bool {
    if at + 6 >= p.steps.len { return false; }
    return p.steps[at].opcode == wasm::OP_global_get && p.steps[at].operand == esc &&
        p.steps[at + 1].opcode == wasm::OP_local_get && p.steps[at + 1].operand == saved &&
        p.steps[at + 2].opcode == wasm::OP_global_get && p.steps[at + 2].operand == esc &&
        p.steps[at + 3].opcode == wasm::OP_local_get && p.steps[at + 3].operand == saved &&
        p.steps[at + 4].opcode == wasm::OP_i32_lt_u &&
        p.steps[at + 5].opcode == wasm::OP_select &&
        p.steps[at + 6].opcode == wasm::OP_global_set && p.steps[at + 6].operand == esc;
}

fn localDeadAfter(p: const unused::Pass&, start: i64, loc: u32, in_loop: bool) -> bool {
    var k = start;
    while k < p.steps.len {
        let step = p.steps[k];
        let op = step.opcode;
        if op == wasm::OP_local_get && step.operand == loc { return false; }
        if (op == wasm::OP_local_set || op == wasm::OP_local_tee) && step.operand == loc { return true; }
        if op == wasm::OP_return_ || op == wasm::OP_unreachable_ { return true; }
        if op == wasm::OP_end {
            if step.begin < 0 { return true; }
            let begin_op = p.steps[step.begin].opcode;
            if begin_op == wasm::OP_block || begin_op == wasm::OP_if_ { k += 1; continue; }
            break;
        }
        if op == wasm::OP_block || op == wasm::OP_loop || op == wasm::OP_if_ || op == wasm::OP_else_ || step.jumps { break; }
        k += 1;
    }
    if in_loop { return false; }
    for j in start..p.steps.len {
        if p.steps[j].opcode == wasm::OP_local_get && p.steps[j].operand == loc { return false; }
    }
    return true;
}

fn isEscMergeTmpAt(p: const unused::Pass&, at: i64, esc: u32, saved: u32, in_loop: bool) -> bool {
    if at + 8 >= p.steps.len { return false; }
    if p.steps[at].opcode != wasm::OP_global_get || p.steps[at].operand != esc { return false; }
    if p.steps[at + 1].opcode != wasm::OP_local_set { return false; }
    let tmp = p.steps[at + 1].operand;
    if tmp == saved || (tmp as i64) < p.params { return false; }
    if p.steps[at + 2].opcode != wasm::OP_local_get || p.steps[at + 2].operand != tmp { return false; }
    if p.steps[at + 3].opcode != wasm::OP_local_get || p.steps[at + 3].operand != saved { return false; }
    if p.steps[at + 4].opcode != wasm::OP_local_get || p.steps[at + 4].operand != tmp { return false; }
    if p.steps[at + 5].opcode != wasm::OP_local_get || p.steps[at + 5].operand != saved { return false; }
    if p.steps[at + 6].opcode != wasm::OP_i32_lt_u || p.steps[at + 7].opcode != wasm::OP_select { return false; }
    if p.steps[at + 8].opcode != wasm::OP_global_set || p.steps[at + 8].operand != esc { return false; }
    return localDeadAfter(p, at + 9, tmp, in_loop);
}

// In a function that never writes `owner_top` or `stack_pointer` (nor calls
// anything that does), no release/compaction/trace can observe `escape_min_slot`.
// Balanced save-reset-merge pairs on `escape_min_slot` are pure min-semilattice
// identities and can be stripped.
fn stripDeadEscapeSaves(p: const unused::Pass&, m: Memory&) -> bool {
    let esc = m.stacks.escape_min_slot;
    let count = p.steps.len;
    var cands: u32[16] = [0; 16];
    var cand_len: i64 = 0;
    for at in 0..count {
        if at + 3 >= count { break; }
        if p.steps[at].opcode == wasm::OP_global_get && p.steps[at].operand == esc &&
            p.steps[at + 1].opcode == wasm::OP_local_set &&
            p.steps[at + 2].opcode == wasm::OP_i32_const && unused::constantOf(p, at + 2) == 0xffffffff &&
            p.steps[at + 3].opcode == wasm::OP_global_set && p.steps[at + 3].operand == esc {
            let s = p.steps[at + 1].operand;
            if (s as i64) < p.params { continue; }
            var seen = false;
            for ci in 0..cand_len { if cands[ci] == s { seen = true; break; } }
            if !seen && cand_len < 16 { cands[cand_len] = s; cand_len += 1; }
        }
    }
    if cand_len == 0 { return false; }
    m.is_removed.clear();
    m.is_removed.resize(count, false);
    m.changes.clear();
    m.changes.resize(count, Change.no);
    m.keeps.clear();
    m.keeps.resize(count, no_local);
    m.added.clear();
    m.hoists.clear();
    var any_removed = false;
    var frames: EscFrame[>..<] = [];
    var starts: i64[>..<] = [];
    var ends: i64[>..<] = [];
    for ci in 0..cand_len {
        let s = cands[ci];
        frames.clear();
        starts.clear();
        ends.clear();
        var live = false;
        var dead = false;
        var loop_depth: i64 = 0;
        var ok = true;
        var at: i64 = 0;
        while at < count {
            if !m.is_removed[at] && isEscSaveAt(p, at, esc, s) {
                if !dead {
                    if live { ok = false; break; }
                    live = true;
                }
                starts.push(at);
                ends.push(at + 4);
                at += 4;
                continue;
            }
            if !m.is_removed[at] && isEscMergeTmpAt(p, at, esc, s, loop_depth > 0) {
                if !dead {
                    if !live { ok = false; break; }
                    live = false;
                }
                starts.push(at);
                ends.push(at + 9);
                at += 9;
                continue;
            }
            if !m.is_removed[at] && isEscMergeDirectAt(p, at, esc, s) {
                if !dead {
                    if !live { ok = false; break; }
                    live = false;
                }
                starts.push(at);
                ends.push(at + 7);
                at += 7;
                continue;
            }
            let step = p.steps[at];
            let op = step.opcode;
            if (op == wasm::OP_local_get || op == wasm::OP_local_set || op == wasm::OP_local_tee) && step.operand == s {
                ok = false;
                break;
            }
            if op == wasm::OP_block || op == wasm::OP_loop || op == wasm::OP_if_ {
                frames.push(EscFrame { at: at, opcode: op, before: live, .. });
                if op == wasm::OP_loop { loop_depth += 1; }
            } else if op == wasm::OP_else_ {
                let last = frames.len - 1;
                if !dead {
                    if frames[last].has_exit && frames[last].exit_live != live { ok = false; break; }
                    frames[last].has_exit = true;
                    frames[last].exit_live = live;
                }
                live = frames[last].before;
                dead = false;
            } else if op == wasm::OP_end {
                if step.begin < 0 {
                    if !dead && live { ok = false; break; }
                } else {
                    let last = frames.len - 1;
                    let fr = frames[last];
                    if fr.opcode == wasm::OP_loop {
                        if !dead && live != fr.before { ok = false; break; }
                        loop_depth -= 1;
                    }
                    if !dead {
                        if frames[last].has_exit && frames[last].exit_live != live { ok = false; break; }
                        frames[last].has_exit = true;
                        frames[last].exit_live = live;
                    }
                    if fr.opcode == wasm::OP_if_ && !p.steps[step.begin].has_else {
                        if frames[last].has_exit && frames[last].exit_live != fr.before { ok = false; break; }
                        frames[last].has_exit = true;
                        frames[last].exit_live = fr.before;
                    }
                    let has_ex = frames[last].has_exit;
                    let ex_live = frames[last].exit_live;
                    frames.pop();
                    if !has_ex { dead = true; }
                    else { dead = false; live = ex_live; }
                }
            } else if op == wasm::OP_br || op == wasm::OP_br_if || op == wasm::OP_br_table {
                if !dead {
                    let targets = if op == wasm::OP_br_table { unused::tableLength(p, step) as i64 } else { 1 };
                    for ti in 0..targets {
                        let target = if op == wasm::OP_br_table { p.targets[step.operand as i64 + ti] } else { step.target };
                        if target < 0 {
                            if live { ok = false; break; }
                            continue;
                        }
                        for fi in 0..frames.len {
                            if frames[fi].at != target { continue; }
                            if frames[fi].opcode == wasm::OP_loop {
                                if live != frames[fi].before { ok = false; break; }
                            } else {
                                if frames[fi].has_exit && frames[fi].exit_live != live { ok = false; break; }
                                frames[fi].has_exit = true;
                                frames[fi].exit_live = live;
                            }
                        }
                        if !ok { break; }
                    }
                    if !ok { break; }
                }
                if op == wasm::OP_br || op == wasm::OP_br_table { dead = true; }
            } else if op == wasm::OP_return_ || op == wasm::OP_return_call || op == wasm::OP_return_call_indirect {
                if !dead && live { ok = false; break; }
                dead = true;
            } else if op == wasm::OP_unreachable_ {
                dead = true;
            }
            at += 1;
        }
        if ok && starts.len > 0 {
            for ri in 0..starts.len {
                for k in starts[ri]..ends[ri] { m.is_removed[k] = true; }
            }
            any_removed = true;
        }
    }
    if !any_removed { return false; }
    change(p, m);
    return true;
}

fn prepareAfterReleases(module: const wasm::Module&, p: unused::Pass&, c: const sure::Checker&, m: Memory&) {
    let imports = module.imports.len;
    for releases, sig in c.table_releases_sig {
        m.table_releases.push(releases || c.table_invalidates_sig[sig]);
    }
    m.rt_release = c.rt_release;
    m.rt_compact = c.rt_compact;
    for i in 0..imports + module.functions.len {
        m.release.push(c.release[i] || c.invalidates_all[i]);
        if isNamed(module, i, "runtime.check") { m.check = i as! u32; }
        if isNamed(module, i, "runtime.push") { m.push = i as! u32; }
        if isNamed(module, i, "runtime.push_grow") { m.push_grow = i as! u32; }
        if isNamed(module, i, "runtime.open") { m.open = i as! u32; }
        if isNamed(module, i, "runtime.open_heap") { m.open_heap = i as! u32; }
        if isNamed(module, i, "runtime.open_array") { m.open_array = i as! u32; }
        if isNamed(module, i, "runtime.open_filled") { m.open_filled = i as! u32; }
        if isNamed(module, i, "runtime.create_empty") { m.create_empty = i as! u32; }
        if isNamed(module, i, "runtime.stack") { m.stack_alloc = i as! u32; }
    }
    findEffects(module, p, m);
}

// Rewrites one body into `m.out`. The module can hold an intermediate body after this.
fn rewriteFunction(module: wasm::Module&, p: unused::Pass&, m: Memory&, index: i64, use_addresses: bool) -> bool {
    let id = module.imports.len + index;
    if module.functions[index].body.len == 0 || (id < module.names.len && module.names[id].present && isRuntime(module, id)) || !unused::read(module, p, index) { return false; }
    var empty_addrs: u8[0] = [];
    follow(p, m, if use_addresses { wasm::types(module, module.functions[index].addresses) } else { empty_addrs[..] },
        module.functions[index].arrays, module.functions[index].fixed_arrays, m.invalidates_fixed[id]);
    let has_changed = m.has_changed;
    if has_changed { change(p, m); }
    if m.stacks.escape_min_slot == no_local || m.stacks.owner_top == no_local || m.stacks.stack_pointer == no_local ||
        m.release[id] || writesGlobal(m, id, m.stacks.owner_top) || writesGlobal(m, id, m.stacks.stack_pointer) { return has_changed; }
    if has_changed {
        module.functions[index].body = wasm::own(module, m.out[..]);
        if !unused::read(module, p, index) { return true; }
    }
    return stripDeadEscapeSaves(p, m) || has_changed;
}

fn run(module: wasm::Module&, p: unused::Pass&, use_addresses: bool, stacks: Stacks) {
    if rt::flatOwners() == 0 { return; }
    var m = Memory { stacks: stacks, .. };
    var c = sure::Checker {};
    if !sure::findReleases(module, p, c) { return; }
    prepareAfterReleases(module, p, c, m);
    for index in 0..module.functions.len {
        if rewriteFunction(module, p, m, index, use_addresses) {
            module.functions[index].body = wasm::own(module, m.out[..]);
        }
    }
}
fn isRuntime(module: const wasm::Module&, function: i64) -> bool {
    let name = wasm::text(module, module.names[function].text);
    return name.len > 8 && name[..8] == "runtime.";
}
