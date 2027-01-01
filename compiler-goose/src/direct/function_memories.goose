// Block form of loops over bytes. Nothing here depends on how a loop is
// spelled: every variable it carries is a memory, and two kinds of memory
// have a closed form over 64 steps.
//
//   last(c, x)  the x of the latest step on which c held
//   count(c)    how many steps so far had c
//
// A Boolean that a step can only set, clear or flip is one word operation
// away from its values on all 64 steps: a carry chain finds the last write,
// a prefix XOR counts flips. Numbers are never stored per step. They are
// read back, where a step needs them, from the masks of their writes.
// A variable that needs its own old value in any other way is feedback, and
// a loop with feedback keeps its scalar form.
//
// Conditions are decision diagrams over these memories whose leaves are sets
// of byte values. That makes equal conditions identical, so that disjoint
// tests, dead branches and unused old values disappear without rules.
namespace squid_direct_function;
namespace ast = squid_parse_ast;
namespace core = squid_check_core;
namespace collections = squid_backend_collection_ops;
namespace ops = squid_check_storage_ops;
namespace err = squid_error;
namespace types = squid_check_types;
namespace emit = squid_direct_emit;
namespace reloc = squid_direct_relocations;
namespace wasmty = squid_direct_types;
namespace wasm = squid_direct_writer;
import .function;

let mem_none: u32 = 0xffffffff;
let mem_no: u32 = 0;
let mem_yes: u32 = 1;
let mem_max_masks: i64 = 768;
let mem_max_nums: i64 = 384;
let mem_max_atoms: i64 = 16;
let mem_max_work: u32 = 24000;
let mem_max_visits: u32 = 512;
// Numbers share their parts, but reading one back writes each part out. A
// number has at most this many parts, and all that a block reads back this
// many.
let mem_max_parts: u32 = 64;
let mem_max_read: u32 = 400;
// Steps on which a number is needed run one at a time. Per 1000 bytes of
// ordinary text, more of them than this are not worth a block.
let mem_max_dense: u32 = 90;

enum MemKind { none, mask, constant, input, index, byte, carry, binary, mux, widen, array, opaque, source, length }
// A number (or a Boolean, an array or something opaque) on one step.
struct MemNum {
    kind: MemKind,
    ty: Ty = 0,
    a: u32 = 0,
    b: u32 = 0,
    c: u32 = 0,
    op: core::Op = core::Op.none,
    k: u64 = 0,
    parts: u32 = 1,
}
struct MemSet { w: u64[4] = [0; 4] }
// Leaf: a set of byte values. Otherwise a choice on the value of an atom.
struct MemMask {
    atom: u32 = mem_none,
    hi: u32 = 0,
    lo: u32 = 0,
    set: MemSet = MemSet {},
    local: u32 = mem_none,
}
enum MemAtomKind { carry, compare, input, ahead }
enum MemPhase { state, test, fixed }
struct MemAtom {
    kind: MemAtomKind,
    op: core::Op = core::Op.none,
    a: u32 = 0,
    b: u32 = 0,
    phase: MemPhase = MemPhase.fixed,
    next: u32 = 0,
    on: u32 = 0,  // the next value where the old one is true
    off: u32 = 0, // and where it is false
    flips: bool = false,
    writes: bool = false,
    clock: u32 = 0,
    needs: u64 = 0,
    color: u8 = 0,
    local: u32 = mem_none, // values on the 64 steps
    state: u32 = mem_none, // value before the block, 0 or 1
    after: u32 = mem_none,
}
struct MemAdd { mask: u32 = 0, amount: u32 = 0, minus: bool = false }
struct MemCount {
    reset: u32 = 0,
    payload: u32 = 0,
    adds: MemAdd[4] = [MemAdd {}; 4],
    adds_len: i64 = 0,
    next: u32 = 0,
    held: bool = true,
    color: u8 = 0,
    after: u32 = mem_none,
}
struct MemPush { carry: u32, path: u32, item: u32, site: u32 }
struct MemBinding { binding: u32, value: u32 }
struct MemReturn { target: u32, path: u32, value: u32 }
// `index + ahead` stays below this number for a whole block.
struct MemBound { limit: u32, ahead: u32 }
struct MemLiteral { unit: u32, node: u32 }
struct MemCache { key: u64 = 0, value: u32 = mem_none }
root struct MemPlan {
    nums: MemNum[>..<] = [],
    masks: MemMask[>..<] = [],
    atoms: MemAtom[>..<] = [],
    order: u32[>..<] = [],
    counts: MemCount[>..<] = [],
    pushes: MemPush[>..<] = [],
    bindings: MemBinding[>..<] = [],
    exits: MemReturn[>..<] = [],
    constants: MemLiteral[>..<] = [],
    calls: BindingRef[>..<] = [],
    inlined: BindingRef[>..<] = [],
    next: u32[>..<] = [],
    cache: MemCache[>..<] = [],
    cond: u32[>..<] = [],
    env: Env = Env {},
    base: i64 = 0,
    path: u32 = mem_yes,
    again: u32 = mem_no,
    loop_id: u32 = 0,
    index_binding: u32 = 0,
    text: u32 = 0,
    // Emission
    bytes: u32 = mem_none, // address of the first byte, none for zero
    mem: u32 = 0,
    index: u32 = 0,
    lanes: u32[4] = [0; 4],
    vals: Vals = Vals {},
    uses_index: bool = false,
    width: u32 = 64,
    // A loop that moves its own index. Steps in `stop` run in the scalar loop.
    cursor: bool = false,
    cursor_carry: u32 = 0,
    stop: u32 = mem_no,
    reach: u32 = 0,
    bounds: MemBound[>..<] = [],
    open_blocks: u32[>..<] = [],
    work: u32 = 0,
    visited: u32 = 0,
    failed: u32 = 0,
    reason: Chars = "",
}

fn memReject(p: MemPlan&, id: u32, why: Chars) -> u32 {
    // What a step without any path here would do does not matter.
    if p.cursor && p.path == mem_no && why != "budget" { return 0; }
    if p.reason.len == 0 { p.failed = id; p.reason = why; }
    return 0;
}

// Conditions

fn memLeaf(p: MemPlan&, set: MemSet) -> u32 {
    for mask, i in p.masks[..] {
        if mask.atom == mem_none && mask.set.w[0] == set.w[0] && mask.set.w[1] == set.w[1] &&
            mask.set.w[2] == set.w[2] && mask.set.w[3] == set.w[3] { return i as u32; }
    }
    if p.masks.len >= mem_max_masks { return memReject(p, 0, "budget"); }
    p.masks.push(MemMask { set: set });
    return (p.masks.len - 1) as u32;
}
fn memChoice(p: MemPlan&, atom: u32, hi: u32, lo: u32) -> u32 {
    if hi == lo { return hi; }
    for mask, i in p.masks[..] {
        if mask.atom == atom && mask.hi == hi && mask.lo == lo { return i as u32; }
    }
    if p.masks.len >= mem_max_masks { return memReject(p, 0, "budget"); }
    p.masks.push(MemMask { atom: atom, hi: hi, lo: lo });
    return (p.masks.len - 1) as u32;
}
enum MemLogic { and_, or_, xor_ }
recursive fn memApply(p: MemPlan&, kind: MemLogic, x: u32, y: u32) -> u32 {
    if p.reason.len != 0 { return 0; }
    let a = if x < y { x } else { y };
    let b = if x < y { y } else { x };
    match kind {
        and_ => {
            if a == mem_no || a == b { return a; }
            if a == mem_yes { return b; }
        },
        or_ => {
            if a == mem_no || a == b { return b; }
            if a == mem_yes { return mem_yes; }
        },
        xor_ => {
            if a == b { return mem_no; }
            if a == mem_no { return b; }
        },
    }
    let code: u64 = match kind { and_ => 1, or_ => 2, xor_ => 3 };
    let key = (code << 60) | ((a as u64) << 30) | (b as u64);
    let slot = ((key * 0x9e3779b97f4a7c15) >> 54) as i64;
    if p.cache[slot].key == key { return p.cache[slot].value; }
    p.work += 1;
    if p.work > mem_max_work { return memReject(p, 0, "budget"); }
    let u = p.masks[a];
    let v = p.masks[b];
    var made: u32 = 0;
    if u.atom == mem_none && v.atom == mem_none {
        var set = MemSet {};
        for i in 0..4 {
            set.w[i] = match kind {
                and_ => u.set.w[i] & v.set.w[i],
                or_ => u.set.w[i] | v.set.w[i],
                xor_ => u.set.w[i] ^ v.set.w[i],
            };
        }
        made = memLeaf(p, set);
    } else {
        let atom = if u.atom < v.atom { u.atom } else { v.atom };
        let hi = memApply(p, kind, if u.atom == atom { u.hi } else { a }, if v.atom == atom { v.hi } else { b });
        let lo = memApply(p, kind, if u.atom == atom { u.lo } else { a }, if v.atom == atom { v.lo } else { b });
        made = memChoice(p, atom, hi, lo);
    }
    if p.reason.len != 0 { return 0; }
    p.cache[slot] = MemCache { key: key, value: made };
    return made;
}
fn memAnd(p: MemPlan&, a: u32, b: u32) -> u32 { return memApply(p, MemLogic.and_, a, b); }
fn memOr(p: MemPlan&, a: u32, b: u32) -> u32 { return memApply(p, MemLogic.or_, a, b); }
fn memXor(p: MemPlan&, a: u32, b: u32) -> u32 { return memApply(p, MemLogic.xor_, a, b); }
fn memNot(p: MemPlan&, a: u32) -> u32 { return memXor(p, a, mem_yes); }
fn memPick(p: MemPlan&, c: u32, a: u32, b: u32) -> u32 {
    if c == mem_yes || a == b { return a; }
    if c == mem_no { return b; }
    let yes = memAnd(p, c, a);
    let not_c = memNot(p, c);
    let no = memAnd(p, not_c, b);
    return memOr(p, yes, no);
}
// The condition with one atom fixed.
recursive fn memGiven(p: MemPlan&, id: u32, atom: u32, value: bool) -> u32 {
    if p.reason.len != 0 { return 0; }
    let mask = p.masks[id];
    if mask.atom == mem_none || mask.atom > atom { return id; }
    if mask.atom == atom { return if value { mask.hi } else { mask.lo }; }
    p.work += 1;
    if p.work > mem_max_work { return memReject(p, 0, "budget"); }
    let hi = memGiven(p, mask.hi, atom, value);
    let lo = memGiven(p, mask.lo, atom, value);
    return memChoice(p, mask.atom, hi, lo);
}
recursive fn memSupport(p: MemPlan&, id: u32) -> u64 {
    let mask = p.masks[id];
    if mask.atom == mem_none { return 0; }
    p.work += 1;
    if p.work > mem_max_work { memReject(p, 0, "budget"); return 0; }
    let hi = memSupport(p, mask.hi);
    let lo = memSupport(p, mask.lo);
    return (1 << (mask.atom as u64)) | hi | lo;
}
fn memAtom(p: MemPlan&, atom: MemAtom) -> u32 {
    for old, i in p.atoms[..] {
        if old.kind == atom.kind && old.op == atom.op && old.a == atom.a && old.b == atom.b {
            return memChoice(p, i as u32, mem_yes, mem_no);
        }
    }
    if p.atoms.len >= mem_max_atoms { return memReject(p, 0, "budget"); }
    p.atoms.push(atom);
    return memChoice(p, (p.atoms.len - 1) as u32, mem_yes, mem_no);
}

// Numbers

fn memWide(ty: Ty) -> bool { return ty == wasmty::u64_ || ty == wasmty::i64_; }
fn memSigned(ty: Ty) -> bool { return ty == wasmty::i32_ || ty == wasmty::i64_; }
fn memWord(ty: Ty) -> bool { return memWide(ty) || ty == wasmty::u32_ || ty == wasmty::i32_; }
fn memNumber(ty: Ty) -> bool { return memWord(ty) || ty == wasmty::u8_ || ty == wasmty::u16_; }
fn memTrim(ty: Ty, value: u64) -> u64 {
    if ty == wasmty::u8_ { return value & 255; }
    if ty == wasmty::u16_ { return value & 65535; }
    if memWide(ty) { return value; }
    return value & 0xffffffff;
}
fn memNum(p: MemPlan&, num: MemNum) -> u32 {
    for old, i in p.nums[..] {
        if old.kind == num.kind && old.ty == num.ty && old.a == num.a && old.b == num.b &&
            old.c == num.c && old.op == num.op && old.k == num.k { return i as u32; }
    }
    if p.nums.len >= mem_max_nums { return memReject(p, 0, "budget"); }
    var made = num;
    match num.kind {
        binary => { made.parts = 1 + p.nums[num.a].parts + p.nums[num.b].parts; },
        mux => { made.parts = 1 + p.nums[num.b].parts + p.nums[num.c].parts; },
        widen => { made.parts = 1 + p.nums[num.a].parts; },
        _ => {},
    }
    if made.parts > mem_max_parts { return memReject(p, 0, "budget"); }
    p.nums.push(made);
    return (p.nums.len - 1) as u32;
}
fn memTruth(p: MemPlan&, mask: u32) -> u32 { return memNum(p, MemNum { kind: MemKind.mask, ty: wasmty::boolean, a: mask }); }
fn memConst(p: MemPlan&, ty: Ty, value: u64) -> u32 { return memNum(p, MemNum { kind: MemKind.constant, ty: ty, k: memTrim(ty, value) }); }
// Whether a number depends on nothing but the byte of its own step.
recursive fn memPure(p: const MemPlan&, id: u32) -> bool {
    let n = p.nums[id];
    match n.kind {
        constant => { return true; },
        byte => { return n.k == 0; },
        binary => { return memPure(p, n.a) && memPure(p, n.b); },
        widen => { return memPure(p, n.a); },
        mux => { return p.masks[n.a].atom == mem_none && memPure(p, n.b) && memPure(p, n.c); },
        _ => { return false; },
    }
}
// The distance of the only byte a number depends on, when it is a later one.
recursive fn memLater(p: const MemPlan&, id: u32) -> bool, u32 {
    let n = p.nums[id];
    match n.kind {
        constant => { return true, 0; },
        byte => { return n.k != 0, n.k as u32; },
        widen => { let ok, far = memLater(p, n.a); return ok, far; },
        binary => {
            let left, near = memLater(p, n.a);
            let right, far = memLater(p, n.b);
            return left && right && (near == far || near == 0 || far == 0), if near == 0 { far } else { near };
        },
        _ => { return false, 0; },
    }
}
// `index + distance`, for a loop that moves its own index.
fn memDistance(p: const MemPlan&, id: u32) -> bool, u32 {
    let n = p.nums[id];
    if n.kind == MemKind.index { return p.cursor, 0; }
    if !p.cursor || n.kind != MemKind.binary || n.op != core::Op.add { return false, 0; }
    let x = p.nums[n.a];
    let y = p.nums[n.b];
    if x.kind == MemKind.index && y.kind == MemKind.constant && y.k <= 8 { return true, y.k as u32; }
    if y.kind == MemKind.index && x.kind == MemKind.constant && x.k <= 8 { return true, x.k as u32; }
    return false, 0;
}
fn memHas(set: MemSet, byte: u64) -> bool { return ((set.w[(byte >> 6) as i64] >> (byte & 63)) & 1) != 0; }
fn memLess(ty: Ty, x: u64, y: u64) -> bool {
    if ty == wasmty::i64_ { return (x as i64) < (y as i64); }
    if ty == wasmty::i32_ { return ((x as u32) as i32) < ((y as u32) as i32); }
    return x < y;
}
fn memFold(op: core::Op, ty: Ty, x: u64, y: u64) -> u64 {
    match op {
        add => { return memTrim(ty, x + y); },
        sub => { return memTrim(ty, x - y); },
        bit_and => { return x & y; },
        bit_or => { return x | y; },
        bit_xor => { return x ^ y; },
        _ => { return if memLess(ty, x, y) == (op == core::Op.min) { x } else { y }; },
    }
}
recursive fn memValue(p: const MemPlan&, id: u32, byte: u64) -> u64 {
    let n = p.nums[id];
    match n.kind {
        constant => { return n.k; },
        byte => { return byte; },
        widen => { return memValue(p, n.a, byte); },
        mux => { return memValue(p, if memHas(p.masks[n.a].set, byte) { n.b } else { n.c }, byte); },
        binary => { return memFold(n.op, n.ty, memValue(p, n.a, byte), memValue(p, n.b, byte)); },
        _ => { return 0; },
    }
}
fn memBinary(p: MemPlan&, op: core::Op, ty: Ty, a: u32, b: u32) -> u32 {
    if a == 0 || b == 0 { return 0; }
    let x = p.nums[a];
    let y = p.nums[b];
    if x.kind == MemKind.constant && y.kind == MemKind.constant { return memConst(p, ty, memFold(op, ty, x.k, y.k)); }
    if (op == core::Op.add || op == core::Op.sub) && y.kind == MemKind.constant && y.k == 0 { return a; }
    if op == core::Op.add && y.kind == MemKind.constant && x.kind == MemKind.binary {
        let moved, far = memDistance(p, a);
        if moved && y.k <= 8 && (far as u64) + y.k <= 8 {
            let index = if p.nums[x.a].kind == MemKind.index { x.a } else { x.b };
            let sum = memConst(p, ty, (far as u64) + y.k);
            return memNum(p, MemNum { kind: MemKind.binary, ty: ty, a: index, b: sum, op: op });
        }
    }
    return memNum(p, MemNum { kind: MemKind.binary, ty: ty, a: a, b: b, op: op });
}
fn memMux(p: MemPlan&, site: u32, c: u32, a: u32, b: u32) -> u32 {
    if a == b || c == mem_yes || b == 0 { return a; }
    if c == mem_no || a == 0 { return b; }
    let x = p.nums[a];
    let y = p.nums[b];
    if x.kind == MemKind.mask && y.kind == MemKind.mask {
        let picked = memPick(p, c, x.a, y.a);
        return memTruth(p, picked);
    }
    if x.ty != y.ty || !memNumber(x.ty) || x.kind == MemKind.opaque || y.kind == MemKind.opaque { return memReject(p, site, "choice"); }
    return memNum(p, MemNum { kind: MemKind.mux, ty: x.ty, a: c, b: a, c: b });
}
// The steps on which `x op y`, for op equal or less.
recursive fn memCompare(p: MemPlan&, op: core::Op, x: u32, y: u32) -> u32 {
    if p.reason.len != 0 || x == 0 || y == 0 { return 0; }
    p.work += 1;
    if p.work > mem_max_work { return memReject(p, 0, "budget"); }
    if x == y { return if op == core::Op.equal { mem_yes } else { mem_no }; }
    let a = p.nums[x];
    let b = p.nums[y];
    if p.cursor {
        // Blocks end before any limit that the index is tested against.
        for side in 0..2 {
            let moved, far = memDistance(p, if side == 0 { x } else { y });
            let limit = if side == 0 { b } else { a };
            if !moved || (limit.kind != MemKind.input && limit.kind != MemKind.length) { continue; }
            p.bounds.push(MemBound { limit: if side == 0 { y } else { x }, ahead: far });
            return if op == core::Op.less && side == 0 { mem_yes } else { mem_no };
        }
    }
    var later: u32 = 0;
    if p.cursor {
        let left, near = memLater(p, x);
        let right, far = memLater(p, y);
        if left && right && (near == far || near == 0 || far == 0) { later = if near == 0 { far } else { near }; }
    }
    if later != 0 || (memPure(p, x) && memPure(p, y)) {
        p.work += a.parts + b.parts;
        var set = MemSet {};
        for byte in 0..256 {
            let left = memValue(p, x, byte as u64);
            let right = memValue(p, y, byte as u64);
            if if op == core::Op.equal { left == right } else { memLess(a.ty, left, right) } {
                set.w[byte >> 6] |= 1 << ((byte & 63) as u64);
            }
        }
        let leaf = memLeaf(p, set);
        if later == 0 || leaf <= mem_yes { return leaf; }
        return memAtom(p, MemAtom { kind: MemAtomKind.ahead, a: later, b: leaf });
    }
    if a.kind == MemKind.mux {
        let yes = memCompare(p, op, a.b, y);
        let no = memCompare(p, op, a.c, y);
        return memPick(p, a.a, yes, no);
    }
    if b.kind == MemKind.mux {
        let yes = memCompare(p, op, x, b.b);
        let no = memCompare(p, op, x, b.c);
        return memPick(p, b.a, yes, no);
    }
    if op == core::Op.equal && x > y { return memAtom(p, MemAtom { kind: MemAtomKind.compare, op: op, a: y, b: x }); }
    return memAtom(p, MemAtom { kind: MemAtomKind.compare, op: op, a: x, b: y });
}
recursive fn memReads(p: const MemPlan&, id: u32, carry: u32) -> bool {
    let n = p.nums[id];
    match n.kind {
        carry => { return n.a == carry; },
        binary => { return memReads(p, n.a, carry) || memReads(p, n.b, carry); },
        mux => { return memReads(p, n.b, carry) || memReads(p, n.c, carry); },
        widen => { return memReads(p, n.a, carry); },
        _ => { return false; },
    }
}

// Reading the body. Every value is an equation over the start of the step.

fn memBase(g: const Generator&, ty: Ty) -> Ty {
    match tagOf(g, ty) {
        boolean => { return wasmty::boolean; },
        u8_ => { return wasmty::u8_; },
        u16_ => { return wasmty::u16_; },
        u32_ => { return wasmty::u32_; },
        i32_ => { return wasmty::i32_; },
        u64_ => { return wasmty::u64_; },
        i64_ => { return wasmty::i64_; },
        domain => { return wasmty::u32_; },
        _ => { return wasmty::never; },
    }
}
fn memType(g: Generator&, m: const Module&, p: const MemPlan&, id: u32) -> Ty {
    if id == 0 { return wasmty::never; }
    let ty, ok = lowerInEnv(g, m, m.typeOf(id), p.env);
    if !ok { return wasmty::never; }
    return memBase(g, ty);
}
fn memText(g: const Generator&, ty: Ty) -> bool {
    let tag = tagOf(g, ty);
    return (tag == wasmty::Tag.array || tag == wasmty::Tag.view) && g.types.node(ty).a == wasmty::u8_;
}
fn memBind(p: MemPlan&, binding: u32, value: u32) {
    if binding != 0 { p.bindings.push(MemBinding { binding, value }); }
}
fn memLocal(g: Generator&, f: const Fn&, m: const Module&, p: MemPlan&, id: u32, binding: u32) -> u32 {
    if binding == 0 { return memReject(p, id, "outer-name"); }
    var at = p.bindings.len;
    while at > p.base {
        at -= 1;
        if p.bindings[at].binding == binding { return p.bindings[at].value; }
    }
    if p.base != 0 || m.unit != f.unit { return memReject(p, id, "unbound"); }
    let value, known = bindGet(g, f, binding);
    let _, cell = withCellType(g, f, binding);
    if cell || !known { return memReject(p, id, "cell"); }
    let ty = memBase(g, value.ty);
    if p.cursor && memText(g, value.ty) {
        let text = memNum(p, MemNum { kind: MemKind.source, ty: value.ty, a: binding });
        memBind(p, binding, text);
        return text;
    }
    if value.len != 1 || isShadowWord(w(g, value, 0)) { return memReject(p, id, "outer-value"); }
    var made: u32 = 0;
    if ty == wasmty::boolean {
        let atom = memAtom(p, MemAtom { kind: MemAtomKind.input, a: w(g, value, 0) });
        made = memTruth(p, atom);
    } else if memNumber(ty) {
        made = memNum(p, MemNum { kind: MemKind.input, ty: ty, a: w(g, value, 0) });
    } else { return memReject(p, id, "outer-value"); }
    memBind(p, binding, made);
    return made;
}
fn memLiteral(p: MemPlan&, m: const Module&, id: u32, ty: Ty, low: u32, high: u32) -> u32 {
    if id != 0 { p.constants.push(MemLiteral { m.unit, id }); }
    if ty == wasmty::boolean { return memTruth(p, if low != 0 { mem_yes } else { mem_no }); }
    if !memNumber(ty) { return memReject(p, id, "literal"); }
    return memConst(p, ty, (low as u64) | (if memWide(ty) { (high as u64) << 32 } else { 0 }));
}
fn memMask(p: MemPlan&, id: u32, value: u32) -> u32 {
    if value == 0 || p.nums[value].kind != MemKind.mask { return memReject(p, id, "condition"); }
    return p.nums[value].a;
}
fn memOperator(p: MemPlan&, id: u32, op: core::Op, ty: Ty, x: u32, y: u32) -> u32 {
    if x == 0 || p.reason.len != 0 { return 0; }
    let a = p.nums[x];
    if op == core::Op.not_ {
        let mask = memMask(p, id, x);
        let flipped = memNot(p, mask);
        return memTruth(p, flipped);
    }
    if op == core::Op.numeric_convert {
        if a.ty == ty { return x; }
        // Widening keeps the value. Everything else can fail or wrap.
        if !memNumber(a.ty) || memSigned(a.ty) || !memWord(ty) || (a.ty == wasmty::u32_ && !memWide(ty)) || a.ty == wasmty::u64_ {
            return memReject(p, id, "conversion");
        }
        if a.kind == MemKind.constant { return memConst(p, ty, a.k); }
        return memNum(p, MemNum { kind: MemKind.widen, ty: ty, a: x });
    }
    if y == 0 { return memReject(p, id, "operator"); }
    let b = p.nums[y];
    if a.ty != b.ty { return memReject(p, id, "operand-types"); }
    if a.ty == wasmty::boolean {
        let left = memMask(p, id, x);
        let right = memMask(p, id, y);
        var made: u32 = 0;
        match op {
            and_, bit_and => { made = memAnd(p, left, right); },
            or_, bit_or => { made = memOr(p, left, right); },
            not_equal, bit_xor => { made = memXor(p, left, right); },
            equal => {
                let differs = memXor(p, left, right);
                made = memNot(p, differs);
            },
            _ => { return memReject(p, id, "operator"); },
        }
        return memTruth(p, made);
    }
    if !memNumber(a.ty) { return memReject(p, id, "operand-types"); }
    var mask: u32 = 0;
    match op {
        add, sub, bit_and, bit_or, bit_xor, min, max => {
            if ty != a.ty { return memReject(p, id, "operand-types"); }
            return memBinary(p, op, ty, x, y);
        },
        equal, not_equal => { mask = memCompare(p, core::Op.equal, x, y); },
        less, greater_equal => { mask = memCompare(p, core::Op.less, x, y); },
        greater, less_equal => { mask = memCompare(p, core::Op.less, y, x); },
        _ => { return memReject(p, id, "operator"); },
    }
    if op == core::Op.not_equal || op == core::Op.greater_equal || op == core::Op.less_equal { mask = memNot(p, mask); }
    return memTruth(p, mask);
}
recursive fn memBlock(g: Generator&, f: Fn&, m: const Module&, p: MemPlan&, id: u32, depth: u32) -> u32 {
    let v = m.node(id);
    if v.c != 0 { return memReject(p, id, "special-block"); }
    let first = p.exits.len;
    let nested = p.open_blocks.len;
    if v.tag == core::Tag.block_ { p.open_blocks.push(id); }
    var result: u32 = 0;
    for child in m.children(id) {
        let before = p.path;
        let known = p.bindings.len;
        let left = p.exits.len;
        result = memWalk(g, f, m, p, child, depth + 1);
        if p.reason.len == 0 { continue; }
        // A cursor loop leaves what it cannot follow to its scalar form.
        if !p.cursor || p.base != 0 || p.reason == "budget" || before == mem_yes { return 0; }
        p.reason = "";
        p.bindings.resize(known);
        p.exits.resize(left);
        p.open_blocks.resize(nested);
        p.stop = memOr(p, p.stop, before);
        p.path = mem_no;
        result = 0;
        break;
    }
    p.open_blocks.resize(nested);
    if p.reason.len != 0 { return 0; }
    if v.tag != core::Tag.block_ { return result; }
    var kept = first;
    for at in first..p.exits.len {
        let item = p.exits[at];
        if item.target != id {
            p.exits[kept] = item;
            kept += 1;
            continue;
        }
        if item.value != 0 { result = if result == 0 { item.value } else { memMux(p, id, item.path, item.value, result) }; }
        p.path = memOr(p, p.path, item.path);
    }
    p.exits.resize(kept);
    return result;
}
recursive fn memBranch(g: Generator&, f: Fn&, m: const Module&, p: MemPlan&, id: u32, depth: u32) -> u32 {
    let v = m.node(id);
    let tested = memWalk(g, f, m, p, v.a, depth + 1);
    let c = memMask(p, id, tested);
    let not_c = memNot(p, c);
    let before = p.path;
    let pos = memAnd(p, before, c);
    let neg = memAnd(p, before, not_c);
    if p.reason.len != 0 || (p.cursor && before == mem_no) { return 0; }
    if v.tag == core::Tag.logical {
        let and_op = v.op == core::Op.and_;
        let enabled = if and_op { pos } else { neg };
        if p.cursor && enabled == mem_no { return tested; }
        p.path = enabled;
        let right = memWalk(g, f, m, p, v.b, depth + 1);
        let rhs = memMask(p, id, right);
        if p.path != enabled { return memReject(p, id, "exit"); }
        p.path = before;
        let made = if and_op { memAnd(p, c, rhs) } else { memOr(p, c, rhs) };
        return memTruth(p, made);
    }
    p.path = pos;
    let a = memWalk(g, f, m, p, v.b, depth + 1);
    let yes = p.path;
    p.path = neg;
    let b = memWalk(g, f, m, p, v.c, depth + 1);
    let no = p.path;
    p.path = memOr(p, yes, no);
    if p.reason.len != 0 { return 0; }
    for merge in m.branchMerges(id) {
        if p.cursor && (yes == mem_no || no == mem_no) {
            if p.path == mem_no { break; }
            let kept = memLocal(g, f, m, p, id, if yes == mem_no { merge.else_binding } else { merge.then_binding });
            if p.reason.len != 0 { return 0; }
            memBind(p, merge.result, kept);
            continue;
        }
        let left = memLocal(g, f, m, p, id, merge.then_binding);
        let right = memLocal(g, f, m, p, id, merge.else_binding);
        if p.reason.len != 0 { return 0; }
        let value = memMux(p, id, c, left, right);
        memBind(p, merge.result, value);
    }
    if v.tag == core::Tag.if_stmt { return 0; }
    if p.cursor && yes == mem_no { return b; }
    if p.cursor && no == mem_no { return a; }
    return memMux(p, id, c, a, b);
}
fn memPattern(p: MemPlan&, m: const Module&, id: u32, pat: core::Pattern, input: u32, can_bind: bool) -> u32 {
    let ty = p.nums[input].ty;
    if pat.tag == core::PatternTag.wildcard { return mem_yes; }
    if pat.tag == core::PatternTag.bind && can_bind {
        memBind(p, pat.a, input);
        return mem_yes;
    }
    if pat.tag != core::PatternTag.constant { return memReject(p, id, "pattern"); }
    if pat.c == 0 {
        let literal = memLiteral(p, m, 0, ty, pat.a, pat.b);
        let same = memOperator(p, id, core::Op.equal, wasmty::boolean, input, literal);
        return memMask(p, id, same);
    }
    if pat.c == 2 || !memNumber(ty) { return memReject(p, id, "pattern"); }
    let low = memLiteral(p, m, 0, ty, pat.a, 0);
    let high = memLiteral(p, m, 0, ty, pat.b, 0);
    let under = memCompare(p, core::Op.less, input, low);
    let over = memCompare(p, core::Op.less, high, input);
    let outside = memOr(p, under, over);
    return memNot(p, outside);
}
// Earlier arms take a step before later ones can see it.
recursive fn memMatch(g: Generator&, f: Fn&, m: const Module&, p: MemPlan&, id: u32, depth: u32) -> u32 {
    var inputs: u32[4] = [0; 4];
    let args = m.matchInputs(id);
    if args.len > inputs.len || m.branchMerges(id).len != 0 { return memReject(p, id, "match-layout"); }
    for arg, at in args {
        inputs[at] = memWalk(g, f, m, p, arg, depth + 1);
        if inputs[at] == 0 || p.reason.len != 0 { return memReject(p, id, "match-input"); }
    }
    var remaining = p.path;
    var resumed = mem_no;
    var result: u32 = 0;
    for arm in m.matchArms(id) {
        var matches = mem_no;
        let rows = m.armRows(arm);
        for row in rows {
            let pats = m.rowPatterns(row);
            if pats.len != args.len { return memReject(p, id, "pattern"); }
            var accept = mem_yes;
            for pat_id, i in pats {
                let bit = memPattern(p, m, id, m.pattern(pat_id), inputs[i], rows.len == 1);
                accept = memAnd(p, accept, bit);
            }
            matches = memOr(p, matches, accept);
        }
        if p.reason.len != 0 { return 0; }
        if arm.guard_ != 0 {
            let open_ = memAnd(p, remaining, matches);
            p.path = open_;
            let guard_ = memWalk(g, f, m, p, arm.guard_, depth + 1);
            let test = memMask(p, id, guard_);
            if p.path != open_ { return memReject(p, id, "exit"); }
            matches = memAnd(p, matches, test);
        }
        let chosen = memAnd(p, remaining, matches);
        let missed = memNot(p, matches);
        remaining = memAnd(p, remaining, missed);
        p.path = chosen;
        let value = memWalk(g, f, m, p, arm.body, depth + 1);
        if p.reason.len != 0 { return 0; }
        if value != 0 { result = if result == 0 { value } else { memMux(p, id, chosen, value, result) }; }
        resumed = memOr(p, resumed, p.path);
    }
    if remaining != mem_no { return memReject(p, id, "partial-match"); }
    p.path = resumed;
    return if m.matchInfo(id).statement { 0 } else { result };
}
// `text.at (i + k)` in a loop that moves `i` itself.
recursive fn memReadAhead(g: Generator&, f: Fn&, m: const Module&, p: MemPlan&, id: u32, source: u32, at: u32, depth: u32) -> u32 {
    let from = memWalk(g, f, m, p, source, depth + 1);
    let place = memWalk(g, f, m, p, at, depth + 1);
    if p.reason.len != 0 || from == 0 || place == 0 { return memReject(p, id, "read"); }
    let moved, far = memDistance(p, place);
    if !moved || p.nums[from].kind != MemKind.source { return memReject(p, id, "read"); }
    let text = p.nums[from].a;
    if p.text != 0 && p.text != text { return memReject(p, id, "second-source"); }
    p.text = text;
    if far > p.reach { p.reach = far; }
    return memNum(p, MemNum { kind: MemKind.byte, ty: wasmty::u8_, k: far as u64 });
}
fn memLengthOf(m: const Module&, id: u32) -> u32 {
    let n = m.node(id);
    if n.tag == core::Tag.array_op && m.arrayOperation(id) == collections::Op.length && m.children(id).len == 1 { return m.children(id)[0]; }
    if n.tag == core::Tag.storage {
        let kind, bad = ops::opFromCode(n.c);
        if bad == err::Error.none && kind == ops::Op.length && m.children(id).len == 1 { return m.children(id)[0]; }
    }
    if n.tag == core::Tag.project {
        let name = m.fieldSpelling(m.projection(n.b).field);
        if name.present && name.value == "length" { return n.a; }
    }
    return 0;
}
// `text.at i` at the loop's own index reads the byte of the step.
fn memRead(g: Generator&, m: const Module&, p: MemPlan&, id: u32, source: u32, at: u32) -> u32 {
    let text = localRef(m, source);
    if p.base != 0 || p.index_binding == 0 || text == 0 || localRef(m, at) != p.index_binding { return memReject(p, id, "read"); }
    if memType(g, m, p, id) != wasmty::u8_ { return memReject(p, id, "read-type"); }
    for known in p.bindings[..] { if known.binding == text { return memReject(p, id, "read-carry"); } }
    if p.text != 0 && p.text != text { return memReject(p, id, "second-source"); }
    p.text = text;
    return memNum(p, MemNum { kind: MemKind.byte, ty: wasmty::u8_ });
}
// The owner a push appends to, when the statement is one.
fn memPushOwner(m: const Module&, p: const MemPlan&, id: u32) -> u32 {
    let n = m.node(id);
    var owner: u32 = 0;
    if n.tag == core::Tag.storage && m.children(id).len == 2 { owner = m.children(id)[0]; }
    else if n.tag == core::Tag.apply && m.node(n.a).tag == core::Tag.project { owner = m.node(n.a).a; }
    else if n.tag == core::Tag.call && m.call(id).arguments.len == 2 { owner = m.call(id).arguments[0]; }
    let binding = localRef(m, owner);
    if binding == 0 || p.base != 0 { return 0; }
    var at = p.bindings.len;
    while at > 0 {
        at -= 1;
        if p.bindings[at].binding == binding { return if p.nums[p.bindings[at].value].kind == MemKind.array { binding } else { 0 }; }
    }
    return 0;
}
fn memMethod(g: const Generator&, m: const Module&, id: u32) -> BindingRef {
    let none = BindingRef { 0, 0 };
    let n = m.node(id);
    if m.projectionVariants(n.b).len != 0 { return none; }
    let receiver = m.types.node(m.typeOf(n.a));
    if !types::isNumeric(receiver.tag) && receiver.tag != types::Tag.boolean { return none; }
    let identity = types::receiverIdentity(receiver);
    if !identity.present { return none; }
    let target, found = g.dispatchTarget(m, identity.value, m.projection(n.b).field, types::Operator.none);
    return if found { target } else { none };
}
recursive fn memCall(g: Generator&, f: Fn&, m: const Module&, p: MemPlan&, id: u32, depth: u32) -> u32 {
    var target = BindingRef { 0, 0 };
    var supplied: u32[4] = [0; 4];
    var first = supplied.len;
    var head = id;
    while m.node(head).tag == core::Tag.apply {
        if first == 0 { return memReject(p, id, "call-arity"); }
        first -= 1;
        supplied[first] = m.node(head).b;
        head = m.node(head).a;
    }
    let node = m.node(head);
    if node.tag == core::Tag.project {
        target = memMethod(g, m, head);
        if first == 0 { return memReject(p, id, "call-arity"); }
        first -= 1;
        supplied[first] = node.a;
    } else if node.tag == core::Tag.call {
        let call = m.call(head);
        if call.arguments.len > first { return memReject(p, id, "call-arity"); }
        first -= call.arguments.len;
        for arg, at in call.arguments { supplied[first + at] = arg; }
        target = recordAliasChain(g, g.resolve(m, call.target));
    } else if node.tag == core::Tag.reference && localRef(m, head) == 0 {
        target = recordAliasChain(g, g.resolve(m, m.reference(head)));
    } else { return memReject(p, id, "call-target"); }
    if !g.hasUnit(target.unit) || target.binding == 0 { return memReject(p, id, "call-target"); }
    let count = supplied.len - first;
    if count == 0 { return memReject(p, id, "call-arity"); }
    var args: u32[4] = [0; 4];
    for arg, at in supplied[first..] {
        args[at] = memWalk(g, f, m, p, arg, depth + 1);
        if args[at] == 0 { return memReject(p, id, "call-input"); }
    }
    let tm .= g.units[target.unit - 1];
    if target.binding >= tm.bindings.len || ast::isNoInlineHint(tm.binding(target.binding).capability_parameters.inline_hint) {
        return memReject(p, id, "separate-call");
    }
    let alias, primitive = primitiveAlias(tm, target.binding);
    if primitive {
        let machine = tm.primitive(alias);
        if machine.kind != core::PrimitiveKind.scalar || machine.arity != count || count > 2 { return memReject(p, id, "primitive"); }
        let result = memType(g, m, p, id);
        p.inlined.push(target);
        return memOperator(p, id, machine.op, result, args[0], args[1]);
    }
    let body .= tm.body(target.binding);
    if !body || !body.is_function || body.runtime || body.is_kernel || body.exported ||
        body.root == 0 || body.parameters.len != count || p.calls.len >= 6 { return memReject(p, id, "opaque-call"); }
    for frame in p.calls[..] { if frame == target { return memReject(p, id, "recursion"); } }
    let env = p.env;
    let base = p.base;
    let start = p.bindings.len;
    let exits = p.exits.len;
    let path = p.path;
    // A generic helper would need its own type environment.
    for param, at in tm.bodyParameters(body) {
        let ty, ok = lowerInEnv(g, tm, param.ty, Env {});
        let given = p.nums[args[at]];
        if given.kind == MemKind.source {
            if ok && memText(g, ty) { continue; }
            return memReject(p, id, "parameter");
        }
        if !ok || memBase(g, ty) != given.ty { return memReject(p, id, "parameter"); }
    }
    p.calls.push(target);
    p.inlined.push(target);
    p.bindings.push(MemBinding { 0, 0 });
    p.base = start + 1;
    p.env = Env {};
    for param, at in tm.bodyParameters(body) { memBind(p, param.binding, args[at]); }
    let value = memWalk(g, f, tm, p, body.root, depth + 1);
    p.bindings.resize(start);
    p.calls.pop();
    p.env = env;
    p.base = base;
    if p.reason.len != 0 { p.failed = id; return 0; }
    if p.cursor && path == mem_no { return 0; }
    if p.exits.len != exits || p.path != path || value == 0 { return memReject(p, id, "call-exit"); }
    return value;
}
recursive fn memWalk(g: Generator&, f: Fn&, m: const Module&, p: MemPlan&, id: u32, depth: u32) -> u32 {
    if id == 0 || p.reason.len != 0 || (p.cursor && p.path == mem_no) { return 0; }
    if depth > 64 || p.visited >= mem_max_visits { return memReject(p, id, "budget"); }
    p.visited += 1;
    let v = m.node(id);
    let owner = memPushOwner(m, p, id);
    if owner != 0 {
        var set: u32[64] = [0; 64];
        set[0] = owner;
        let held = memLocal(g, f, m, p, id, owner);
        let array = p.nums[held];
        let pushed, item = matchPushOnSet(g, m, array.ty, id, set, 1);
        if !pushed { return memReject(p, id, "array-use"); }
        let value = memWalk(g, f, m, p, item, depth + 1);
        if value == 0 || p.nums[value].ty != g.types.node(array.ty).a || !memNumber(p.nums[value].ty) { return memReject(p, id, "push-item"); }
        for old in p.pushes[..] { if old.carry == array.a { return memReject(p, id, "second-push"); } }
        p.pushes.push(MemPush { carry: array.a, path: p.path, item: value, site: id });
        return held;
    }
    if v.borrow != 0 && (m.freshResult(v.borrow) || v.borrow == core::read_plain ||
        (v.tag != core::Tag.reference && v.tag != core::Tag.project)) { return memReject(p, id, "ownership"); }
    match v.tag {
        constant => {
            if m.typeOf(id) == types::unit { return 0; }
            return memLiteral(p, m, id, memType(g, m, p, id), v.a, v.b);
        },
        reference => {
            let local = localRef(m, id);
            if local == 0 {
                let target = recordAliasChain(g, g.resolve(m, m.reference(id)));
                if !g.hasUnit(target.unit) { return memReject(p, id, "outer-name"); }
                let tm .= g.units[target.unit - 1];
                let body .= tm.body(target.binding);
                if !body || body.runtime || body.is_function || body.root == 0 || tm.node(body.root).tag != core::Tag.constant {
                    return memReject(p, id, "outer-name");
                }
                p.inlined.push(target);
                return memLiteral(p, tm, body.root, memType(g, m, p, id), tm.node(body.root).a, tm.node(body.root).b);
            }
            if p.base == 0 && local == p.index_binding { p.uses_index = true; }
            return memLocal(g, f, m, p, id, local);
        },
        scalar, associated => {
            let machine = wirePrimitive(g, f, m, v);
            if machine == core::Op.none { return memReject(p, id, "dispatch"); }
            let left = memWalk(g, f, m, p, v.a, depth + 1);
            let right = memWalk(g, f, m, p, v.b, depth + 1);
            return memOperator(p, id, machine, memType(g, m, p, id), left, right);
        },
        call, apply, project, array_op, storage => {
            let read, source, at = matchArrayGetOrAt(g, m, id, p.env);
            if read && p.cursor { return memReadAhead(g, f, m, p, id, source, at, depth); }
            if read { return memRead(g, m, p, id, source, at); }
            let sized = if p.cursor { memLengthOf(m, id) } else { 0 };
            if sized != 0 {
                let text = memWalk(g, f, m, p, sized, depth + 1);
                if text == 0 || p.nums[text].kind != MemKind.source { return memReject(p, id, "length"); }
                return memNum(p, MemNum { kind: MemKind.length, ty: wasmty::u32_, a: p.nums[text].a });
            }
            if p.cursor && v.tag == core::Tag.storage && m.children(id).len == 1 {
                // An array given to a parameter that takes a view of it.
                let kind, bad = ops::opFromCode(v.c);
                let text = if bad == err::Error.none && kind == ops::Op.full_view { memWalk(g, f, m, p, m.children(id)[0], depth + 1) } else { 0 };
                if text != 0 && p.nums[text].kind == MemKind.source { return text; }
            }
            if v.tag == core::Tag.storage || v.tag == core::Tag.array_op { return memReject(p, id, "storage"); }
            return memCall(g, f, m, p, id, depth);
        },
        match_ => { return memMatch(g, f, m, p, id, depth); },
        logical, if_value, if_stmt => { return memBranch(g, f, m, p, id, depth); },
        block_, suite => { return memBlock(g, f, m, p, id, depth); },
        bind => {
            // The state of a handler also lives in memory, for its next call.
            if v.c >= 2 { return memReject(p, id, "handler-state"); }
            let value = memWalk(g, f, m, p, v.b, depth + 1);
            if value == 0 { return memReject(p, id, "binding"); }
            memBind(p, v.a, value);
            return 0;
        },
        return_ => {
            if p.cursor {
                var inner = false;
                for at in p.open_blocks[..] { if at == v.b { inner = true; } }
                if !inner {
                    if p.base != 0 { return memReject(p, id, "call-exit"); }
                    p.stop = memOr(p, p.stop, p.path);
                    p.path = mem_no;
                    return 0;
                }
            }
            if v.c != 0 || m.branchMerges(id).len != 0 { return memReject(p, id, "named-return"); }
            let value = memWalk(g, f, m, p, v.a, depth + 1);
            if p.path != mem_no { p.exits.push(MemReturn { v.b, p.path, value }); }
            p.path = mem_no;
            return 0;
        },
        break_ => {
            if p.cursor && p.base == 0 && (p.loop_id != v.a || v.op != core::Op.continue_) {
                p.stop = memOr(p, p.stop, p.path);
                p.path = mem_no;
                return 0;
            }
            if p.base != 0 || p.loop_id != v.a || v.op != core::Op.continue_ || m.breakValues(id).len != p.next.len { return memReject(p, id, "early-exit"); }
            for src, at in m.breakValues(id) {
                let value = memWalk(g, f, m, p, src, depth + 1);
                if value == 0 { return memReject(p, id, "continue-value"); }
                p.next[at] = memMux(p, id, p.path, value, p.next[at]);
            }
            p.again = memOr(p, p.again, p.path);
            p.path = mem_no;
            return 0;
        },
        _ => { return memReject(p, id, emit::nodeTagName(v.tag)); },
    }
}

// Splitting a number's step into its last write and what was added since.
fn memContribute(p: MemPlan&, count: MemCount&, id: u32, c: u32, minus: bool) {
    var ids: u32[16] = [0; 16];
    var conds: u32[16] = [0; 16];
    ids[0] = id;
    conds[0] = c;
    var left: i64 = 1;
    while left > 0 && p.reason.len == 0 {
        left -= 1;
        let n = p.nums[ids[left]];
        let when = conds[left];
        if when == mem_no || (n.kind == MemKind.constant && n.k == 0) { continue; }
        if n.kind == MemKind.mux {
            if left + 2 > 16 { memReject(p, 0, "budget"); return; }
            let not_c = memNot(p, n.a);
            let yes = memAnd(p, when, n.a);
            let no = memAnd(p, when, not_c);
            ids[left + 1] = n.b;
            conds[left + 1] = yes;
            ids[left] = n.c;
            conds[left] = no;
            left += 2;
            continue;
        }
        if n.kind != MemKind.constant && n.kind != MemKind.input { memReject(p, 0, "sum"); return; }
        var merged = false;
        for i in 0..count.adds_len {
            let add = count.adds[i];
            if add.amount != ids[left] || add.minus != minus { continue; }
            let both = memAnd(p, add.mask, when);
            if both != mem_no { continue; }
            count.adds[i].mask = memOr(p, add.mask, when);
            merged = true;
            break;
        }
        if merged { continue; }
        if count.adds_len == 4 { memReject(p, 0, "sum"); return; }
        count.adds[count.adds_len] = MemAdd { mask: when, amount: ids[left], minus: minus };
        count.adds_len += 1;
    }
}
fn memSplit(p: MemPlan&, carry: u32, next: u32) -> MemCount {
    var count = MemCount { next: next, held: false };
    p.cond.resize(0);
    for _ in 0..(next + 1) { p.cond.push(0); }
    p.cond[next] = mem_yes;
    var id = next;
    while id > 0 && p.reason.len == 0 {
        let c = p.cond[id];
        let n = p.nums[id];
        let at = id;
        id -= 1;
        if c == mem_no { continue; }
        if n.kind == MemKind.carry && n.a == carry { continue; }
        if !memReads(p, at, carry) {
            count.payload = if count.reset == mem_no { at } else { memMux(p, 0, c, at, count.payload) };
            count.reset = memOr(p, count.reset, c);
            continue;
        }
        if n.kind == MemKind.mux {
            let not_c = memNot(p, n.a);
            let yes = memAnd(p, c, n.a);
            let no = memAnd(p, c, not_c);
            p.cond[n.b] = memOr(p, p.cond[n.b], yes);
            p.cond[n.c] = memOr(p, p.cond[n.c], no);
            continue;
        }
        if n.kind != MemKind.binary || !memWord(n.ty) || (n.op != core::Op.add && n.op != core::Op.sub) {
            memReject(p, 0, "feedback");
            return count;
        }
        let left = memReads(p, n.a, carry);
        if left == memReads(p, n.b, carry) || (!left && n.op == core::Op.sub) {
            memReject(p, 0, "feedback");
            return count;
        }
        let kept = if left { n.a } else { n.b };
        p.cond[kept] = memOr(p, p.cond[kept], c);
        memContribute(p, count, if left { n.b } else { n.a }, c, n.op == core::Op.sub);
    }
    return count;
}

// Roughly how many of 1000 bytes of text have this value.
fn memFrequency(byte: u32) -> u32 {
    if byte == 32 { return 160; }
    if byte >= 97 && byte <= 122 { return 25; }
    if byte == 10 { return 30; }
    if byte < 32 { return if byte == 9 || byte == 13 { 2 } else { 0 }; }
    if byte >= 127 { return if (byte & 7) == 0 { 1 } else { 0 }; }
    return 4;
}
recursive fn memWeight(p: const MemPlan&, id: u32, depth: u32) -> u32 {
    let mask = p.masks[id];
    if mask.atom == mem_none {
        var total: u32 = 0;
        for byte in 0..256 { if memHas(mask.set, byte as u64) { total += memFrequency(byte as u32); } }
        return if total > 1000 { 1000 } else { total };
    }
    if depth > 12 { return 1000; }
    let atom = p.atoms[mask.atom];
    let chance: u32 = if atom.kind == MemAtomKind.ahead { memWeight(p, atom.b, depth + 4) } else if atom.phase == MemPhase.state && atom.on == atom.off { memWeight(p, atom.on, depth + 4) } else { 500 };
    return (memWeight(p, mask.hi, depth + 1) * chance + memWeight(p, mask.lo, depth + 1) * (1000 - chance)) / 1000;
}
fn memSpread(p: MemPlan&, atoms: u64) -> u64 {
    var all = atoms;
    for _ in 0..(p.atoms.len) {
        for atom, i in p.atoms[..] { if ((all >> (i as u64)) & 1) != 0 { all |= atom.needs; } }
    }
    return all;
}
// The atoms behind a number, and a place to notice that it needs itself.
recursive fn memNumNeeds(p: MemPlan&, id: u32) -> u64 {
    if p.reason.len != 0 { return 0; }
    let n = p.nums[id];
    match n.kind {
        mux => {
            let c = memSupport(p, n.a);
            let a = memNumNeeds(p, n.b);
            let b = memNumNeeds(p, n.c);
            return c | a | b;
        },
        binary => {
            let a = memNumNeeds(p, n.a);
            let b = memNumNeeds(p, n.b);
            return a | b;
        },
        widen => { return memNumNeeds(p, n.a); },
        carry => { return memCountNeeds(p, n.a); },
        _ => { return 0; },
    }
}
recursive fn memCountNeeds(p: MemPlan&, carry: u32) -> u64 {
    let count = p.counts[carry];
    if count.held { return 0; }
    if count.color == 1 { memReject(p, 0, "feedback"); return 0; }
    p.work += 1;
    if p.work > mem_max_work { memReject(p, 0, "budget"); return 0; }
    p.counts[carry].color = 1;
    var all = memSupport(p, count.reset);
    for add in count.adds[..count.adds_len] { all |= memSupport(p, add.mask); }
    if count.reset != mem_no { all |= memNumNeeds(p, count.payload); }
    p.counts[carry].color = 0;
    return all;
}
recursive fn memVisit(p: MemPlan&, at: u32) {
    if p.reason.len != 0 || p.atoms[at].color == 2 { return; }
    if p.atoms[at].color == 1 { memReject(p, 0, "feedback"); return; }
    p.atoms[at].color = 1;
    let needs = p.atoms[at].needs;
    for i in 0..p.atoms.len { if ((needs >> (i as u64)) & 1) != 0 { memVisit(p, i as u32); } }
    p.atoms[at].color = 2;
    p.order.push(at);
}
// Where a condition could turn out differently for another value of `atom`.
fn memDemand(p: MemPlan&, root_: u32, atom: u32) -> u32 {
    let yes = memGiven(p, root_, atom, true);
    let no = memGiven(p, root_, atom, false);
    return memXor(p, yes, no);
}
recursive fn memMarkMuxes(p: MemPlan&, id: u32) {
    let n = p.nums[id];
    match n.kind {
        mux => {
            p.cond.push(n.a);
            memMarkMuxes(p, n.b);
            memMarkMuxes(p, n.c);
        },
        binary => {
            memMarkMuxes(p, n.a);
            memMarkMuxes(p, n.b);
        },
        widen => { memMarkMuxes(p, n.a); },
        _ => {},
    }
}
// How much code reading a number back takes. A carried number is read back
// from what it was last set to, which can name further ones.
recursive fn memReadCost(p: const MemPlan&, id: u32, left: u32) -> u32 {
    if left == 0 { return 0; }
    let n = p.nums[id];
    let rest = left - 1;
    match n.kind {
        binary => { let more = memReadCost(p, n.a, rest); return memReadCost(p, n.b, more); },
        mux => { let more = memReadCost(p, n.b, rest); return memReadCost(p, n.c, more); },
        widen => { return memReadCost(p, n.a, rest); },
        carry => { return memCarryCost(p, n.a, rest); },
        _ => { return rest; },
    }
}
recursive fn memCarryCost(p: const MemPlan&, carry: u32, left: u32) -> u32 {
    let count = p.counts[carry];
    if left == 0 || count.held || p.nums[count.next].kind == MemKind.mask { return left; }
    let own = 1 + count.adds_len as u32;
    if left <= own { return 0; }
    return if count.reset == mem_no { left - own } else { memReadCost(p, count.payload, left - own) };
}
fn memSettle(p: MemPlan&) {
    // An atom's next value can name further atoms: `older == 13` follows
    // `prev == 13`, which follows the byte.
    var at: i64 = 0;
    while at < p.atoms.len && p.reason.len == 0 {
        let atom = p.atoms[at];
        let self_ = at as u32;
        at += 1;
        if atom.kind == MemAtomKind.input || atom.kind == MemAtomKind.ahead { continue; }
        var next = mem_none;
        if atom.kind == MemAtomKind.carry { next = p.nums[p.counts[atom.a].next].a; }
        else {
            let x = p.nums[atom.a];
            let y = p.nums[atom.b];
            let x_fixed = x.kind == MemKind.constant || x.kind == MemKind.input;
            let y_fixed = y.kind == MemKind.constant || y.kind == MemKind.input;
            if x.kind == MemKind.carry && y_fixed && p.counts[x.a].adds_len == 0 { next = memCompare(p, atom.op, p.counts[x.a].next, atom.b); }
            else if y.kind == MemKind.carry && x_fixed && p.counts[y.a].adds_len == 0 { next = memCompare(p, atom.op, atom.a, p.counts[y.a].next); }
            else if (x.kind == MemKind.byte && x.k == 0 && y.kind == MemKind.input) || (y.kind == MemKind.byte && y.k == 0 && x.kind == MemKind.input) { continue; }
        }
        if p.reason.len != 0 { return; }
        if next == mem_none {
            p.atoms[self_].phase = MemPhase.test;
            continue;
        }
        let on = memGiven(p, next, self_, true);
        let off = memGiven(p, next, self_, false);
        let not_on = memNot(p, on);
        let flips = memAnd(p, off, not_on);
        let differs = memXor(p, on, off);
        let on_needs = memSupport(p, on);
        let off_needs = memSupport(p, off);
        p.atoms[self_].phase = MemPhase.state;
        p.atoms[self_].next = next;
        p.atoms[self_].on = on;
        p.atoms[self_].off = off;
        p.atoms[self_].flips = flips != mem_no;
        p.atoms[self_].writes = differs != mem_yes;
        p.atoms[self_].needs = on_needs | off_needs;
    }
    if p.reason.len != 0 { return; }

    // Every condition that decides anything.
    p.cond.resize(0);
    for atom in p.atoms[..] {
        if atom.phase == MemPhase.state { p.cond.push(atom.next); }
        if atom.phase == MemPhase.test {
            memMarkMuxes(p, atom.a);
            memMarkMuxes(p, atom.b);
        }
    }
    for count in p.counts[..] {
        if count.held { continue; }
        if p.nums[count.next].kind == MemKind.mask { p.cond.push(p.nums[count.next].a); continue; }
        p.cond.push(count.reset);
        for add in count.adds[..count.adds_len] { p.cond.push(add.mask); }
        if count.reset != mem_no { memMarkMuxes(p, count.payload); }
    }
    for push in p.pushes[..] {
        p.cond.push(push.path);
        memMarkMuxes(p, push.item);
    }
    if p.cursor {
        // A step whose outcome hangs on a test that has no mask is a stop.
        p.cond.push(p.stop);
        for i in 0..p.atoms.len {
            if p.atoms[i].phase != MemPhase.test { continue; }
            for r in 0..p.cond.len {
                let demand = memDemand(p, p.cond[r], i as u32);
                p.stop = memOr(p, p.stop, demand);
                p.cond[p.cond.len - 1] = p.stop;
            }
        }
        if p.reason.len != 0 { return; }
        if memWeight(p, p.stop, 0) > mem_max_dense { memReject(p, 0, "dense-stop"); return; }
    }
    var tests: u64 = 0;
    for atom, i in p.atoms[..] { if atom.phase == MemPhase.test && !p.cursor { tests |= 1 << (i as u64); } }
    if tests != 0 {
        var late = tests;
        for _ in 0..p.atoms.len {
            for atom, i in p.atoms[..] { if (atom.needs & late) != 0 { late |= 1 << (i as u64); } }
        }
        for i in 0..p.atoms.len {
            if ((tests >> (i as u64)) & 1) == 0 { continue; }
            var clock = mem_no;
            for r in 0..p.cond.len {
                let demand = memDemand(p, p.cond[r], i as u32);
                clock = memOr(p, clock, demand);
            }
            for u in 0..p.atoms.len {
                if ((late >> (u as u64)) & 1) == 0 { continue; }
                let yes = memGiven(p, clock, u as u32, true);
                let no = memGiven(p, clock, u as u32, false);
                clock = memOr(p, yes, no);
            }
            if p.reason.len != 0 { return; }
            if memWeight(p, clock, 0) > mem_max_dense { memReject(p, 0, "dense-test"); return; }
            let c = memSupport(p, clock);
            let a = memNumNeeds(p, p.atoms[i].a);
            let b = memNumNeeds(p, p.atoms[i].b);
            p.atoms[i].clock = clock;
            p.atoms[i].needs = c | a | b;
        }
    }
    var wanted: u64 = memSupport(p, p.stop);
    for push in p.pushes[..] {
        if memWeight(p, push.path, 0) > mem_max_dense { memReject(p, push.site, "dense-push"); return; }
        let c = memSupport(p, push.path);
        let item = memNumNeeds(p, push.item);
        wanted |= c | item;
    }
    for count, i in p.counts[..] {
        if count.held { continue; }
        if p.nums[count.next].kind == MemKind.mask { wanted |= memSupport(p, p.nums[count.next].a); }
        else { wanted |= memCountNeeds(p, i as u32); }
    }
    for i in 0..p.atoms.len { if ((wanted >> (i as u64)) & 1) != 0 { memVisit(p, i as u32); } }
    if p.reason.len != 0 { return; }
    var left = mem_max_read;
    for i in 0..p.counts.len { left = memCarryCost(p, i as u32, left); }
    for push in p.pushes[..] { left = memReadCost(p, push.item, left); }
    for atom in p.atoms[..] {
        if atom.phase != MemPhase.test || p.cursor { continue; }
        left = memReadCost(p, atom.a, left);
        left = memReadCost(p, atom.b, left);
    }
    if left == 0 { memReject(p, 0, "budget"); }
}

// Emission. Masks have bit i set for step i of the block.

struct MemStep {
    local: u32 = mem_none, // the step, when it is not known
    known: u32 = 0,
    below: u32 = mem_none, // mask of the earlier steps
}
fn memPut(g: Generator&, p: const MemPlan&, id: u32) {
    if id == mem_no { i64Const(g, 0); }
    else if id == mem_yes { i64Const(g, -1); }
    else { lget(g, p.masks[id].local); }
}
fn memSplat(g: Generator&, byte: u32) { v128Const4(g, byte * 0x01010101); }
fn memRuns(set: MemSet, invert: bool) -> i64 {
    var runs: i64 = 0;
    var inside = false;
    for byte in 0..256 {
        let now = memHas(set, byte as u64) != invert;
        if now && !inside { runs += 1; }
        inside = now;
    }
    return runs;
}
fn memRow(set: MemSet, invert: bool, low: i64, half: i64) -> u8 {
    var row: u32 = 0;
    for bit in 0..8 {
        if memHas(set, ((half * 8 + bit) * 16 + low) as u64) != invert { row |= 1 << (bit as u32); }
    }
    return row as u8;
}
fn memTable(g: Generator&, bytes: const u8[16]&) {
    simdOp(g, SIMD_v128_const);
    for byte in bytes { g.s.code.push(byte); }
}
// One 16-byte lane of a byte class.
fn memClass(g: Generator&, set: MemSet, invert: bool, lane: u32, simple: bool) {
    if simple {
        var first = true;
        var at: u32 = 0;
        while at < 256 {
            if memHas(set, at as u64) == invert { at += 1; continue; }
            let low = at;
            while at < 256 && memHas(set, at as u64) != invert { at += 1; }
            let high = at - 1;
            lget(g, lane);
            if low == high { memSplat(g, low); simdOp(g, SIMD_i8x16_eq); }
            else if low == 0 { memSplat(g, high); simdOp(g, SIMD_i8x16_le_u); }
            else if high == 255 { memSplat(g, low); simdOp(g, SIMD_i8x16_ge_u); }
            else {
                memSplat(g, low); simdOp(g, SIMD_i8x16_sub);
                memSplat(g, high - low); simdOp(g, SIMD_i8x16_le_u);
            }
            if !first { simdOp(g, SIMD_v128_or); }
            first = false;
        }
        return;
    }
    // Any set at all: the low nibble gives a row, the high nibble a bit.
    var used = false;
    for half in 0..2 {
        var rows: u8[16] = [0; 16];
        var bits: u8[16] = [0; 16];
        var any = false;
        for low in 0..16 {
            rows[low] = memRow(set, invert, low, half);
            if rows[low] != 0 { any = true; }
        }
        if !any { continue; }
        for bit in 0..8 { bits[half * 8 + bit] = ((1 as u32) << (bit as u32)) as u8; }
        memTable(g, rows);
        lget(g, lane); memSplat(g, 15); simdOp(g, SIMD_v128_and);
        simdOp(g, SIMD_i8x16_swizzle);
        memTable(g, bits);
        lget(g, lane); i32Const(g, 4); simdOp(g, SIMD_i8x16_shr_u);
        simdOp(g, SIMD_i8x16_swizzle);
        simdOp(g, SIMD_v128_and);
        if used { simdOp(g, SIMD_v128_or); }
        used = true;
    }
    memSplat(g, 0); simdOp(g, SIMD_i8x16_ne);
}
// Joins four lane masks, each from the comparison on top of the stack.
fn memGather(g: Generator&, lane: i64) {
    simdOp(g, SIMD_i8x16_bitmask);
    if (lane & 1) != 0 {
        i32Const(g, 16); op(g, OP_i32_shl); op(g, OP_i32_or);
        op(g, OP_i64_extend_i32_u);
        if lane == 3 { i64Const(g, 32); op(g, OP_i64_shl); op(g, OP_i64_or); }
    }
}
fn memEmitSet(g: Generator&, f: const Fn&, p: const MemPlan&, set: MemSet) -> u32 {
    let made = local(g, f, VT_i64);
    let plain = memRuns(set, false);
    let other = memRuns(set, true);
    let invert = other < plain;
    let simple = (if invert { other } else { plain }) <= 3;
    for lane in 0..((p.width / 16) as i64) {
        memClass(g, set, invert, p.lanes[lane], simple);
        memGather(g, lane);
    }
    if p.width == 16 { op(g, OP_i64_extend_i32_u); }
    if invert { i64Const(g, -1); op(g, OP_i64_xor); }
    lset(g, made);
    return made;
}
recursive fn memEmitMask(g: Generator&, f: const Fn&, p: MemPlan&, id: u32) {
    if id <= mem_yes || p.masks[id].local != mem_none { return; }
    let mask = p.masks[id];
    if mask.atom == mem_none {
        p.masks[id].local = memEmitSet(g, f, p, mask.set);
        return;
    }
    memEmitMask(g, f, p, mask.hi);
    memEmitMask(g, f, p, mask.lo);
    let atom = p.atoms[mask.atom].local;
    if mask.hi == mem_yes && mask.lo == mem_no { p.masks[id].local = atom; return; }
    let made = local(g, f, VT_i64);
    if mask.lo == mem_no { lget(g, atom); memPut(g, p, mask.hi); op(g, OP_i64_and); }
    else if mask.hi == mem_yes { lget(g, atom); memPut(g, p, mask.lo); op(g, OP_i64_or); }
    else if mask.hi == mem_no { lget(g, atom); i64Const(g, -1); op(g, OP_i64_xor); memPut(g, p, mask.lo); op(g, OP_i64_and); }
    else if mask.lo == mem_yes { lget(g, atom); i64Const(g, -1); op(g, OP_i64_xor); memPut(g, p, mask.hi); op(g, OP_i64_or); }
    else {
        memPut(g, p, mask.lo);
        lget(g, atom);
        memPut(g, p, mask.lo); memPut(g, p, mask.hi); op(g, OP_i64_xor);
        op(g, OP_i64_and);
        op(g, OP_i64_xor);
    }
    lset(g, made);
    p.masks[id].local = made;
}
// Prefix XOR of the local on top of the stack, up to and including each step.
fn memParity(g: Generator&, x: u32) {
    for shift in 0..6 {
        lget(g, x);
        lget(g, x); i64Const(g, 1 << shift); op(g, OP_i64_shl);
        op(g, OP_i64_xor);
        lset(g, x);
    }
}
fn memEmitState(g: Generator&, f: const Fn&, p: MemPlan&, at: u32) {
    let atom = p.atoms[at];
    memEmitMask(g, f, p, atom.on);
    memEmitMask(g, f, p, atom.off);
    let made = local(g, f, VT_i64);
    let after = local(g, f, VT_i64);
    if atom.on == atom.off {
        // Written on every step: the value written on the step before.
        memPut(g, p, atom.on); i64Const(g, 1); op(g, OP_i64_shl);
        lget(g, atom.state); op(g, OP_i64_or); lset(g, made);
        memPut(g, p, atom.on); i64Const(g, 63); op(g, OP_i64_shr_u); lset(g, after);
        p.atoms[at].local = made;
        p.atoms[at].after = after;
        return;
    }
    var flipped: u32 = mem_none;
    if atom.flips {
        // Steps before this one that flipped, modulo two.
        flipped = local(g, f, VT_i64);
        let flips = local(g, f, VT_i64);
        memPut(g, p, atom.off);
        memPut(g, p, atom.on); i64Const(g, -1); op(g, OP_i64_xor);
        op(g, OP_i64_and); ltee(g, flips); lset(g, flipped);
        memParity(g, flipped);
        lget(g, flipped); lget(g, flips); op(g, OP_i64_xor); lset(g, flipped);
    }
    if !atom.writes {
        // Only flips, or nothing at all: the old value is always kept.
        i64Const(g, 0); lget(g, atom.state); op(g, OP_i64_sub);
        if atom.flips { lget(g, flipped); op(g, OP_i64_xor); }
    } else if !atom.flips {
        // Addition carries the last write forward: a step that sets
        // generates a carry, one that clears stops it, others pass it on.
        memPut(g, p, atom.on); memPut(g, p, atom.off); op(g, OP_i64_xor);
        memPut(g, p, atom.on); memPut(g, p, atom.off); op(g, OP_i64_add);
        lget(g, atom.state); op(g, OP_i64_add);
        op(g, OP_i64_xor);
    } else {
        // The same with values taken relative to the flips so far.
        let keeps = local(g, f, VT_i64);
        let sets = local(g, f, VT_i64);
        memPut(g, p, atom.on); memPut(g, p, atom.off); op(g, OP_i64_xor); lset(g, keeps);
        lget(g, keeps); i64Const(g, -1); op(g, OP_i64_xor);
        memPut(g, p, atom.on); lget(g, flipped); op(g, OP_i64_xor);
        op(g, OP_i64_and); lset(g, sets);
        lget(g, keeps); lget(g, sets); op(g, OP_i64_or);
        lget(g, sets); op(g, OP_i64_add);
        lget(g, atom.state); op(g, OP_i64_add);
        lget(g, keeps); op(g, OP_i64_xor);
        lget(g, flipped); op(g, OP_i64_xor);
    }
    lset(g, made);
    lget(g, made); memPut(g, p, atom.on); op(g, OP_i64_and);
    lget(g, made); i64Const(g, -1); op(g, OP_i64_xor); memPut(g, p, atom.off); op(g, OP_i64_and);
    op(g, OP_i64_or); i64Const(g, 63); op(g, OP_i64_shr_u); lset(g, after);
    p.atoms[at].local = made;
    p.atoms[at].after = after;
}
recursive fn memPrepareCount(g: Generator&, f: const Fn&, p: MemPlan&, carry: u32) {
    let count = p.counts[carry];
    if count.held { return; }
    memEmitMask(g, f, p, count.reset);
    for add in count.adds[..count.adds_len] { memEmitMask(g, f, p, add.mask); }
    if count.reset != mem_no { memPrepare(g, f, p, count.payload); }
}
// Emits the masks a number is read back from.
recursive fn memPrepare(g: Generator&, f: const Fn&, p: MemPlan&, id: u32) {
    let n = p.nums[id];
    match n.kind {
        mux => {
            memEmitMask(g, f, p, n.a);
            memPrepare(g, f, p, n.b);
            memPrepare(g, f, p, n.c);
        },
        binary => {
            memPrepare(g, f, p, n.a);
            memPrepare(g, f, p, n.b);
        },
        widen => { memPrepare(g, f, p, n.a); },
        carry => { memPrepareCount(g, f, p, n.a); },
        _ => {},
    }
}
recursive fn memEmitNum(g: Generator&, f: Fn&, p: const MemPlan&, id: u32, step: MemStep, site: u32) -> Error {
    let n = p.nums[id];
    match n.kind {
        constant => { pushConstant(g, n.ty, n.k as u32, (n.k >> 32) as u32); },
        input => { lget(g, n.a); },
        index => {
            lget(g, p.index);
            if step.local != mem_none { lget(g, step.local); } else { i32Const(g, step.known); }
            op(g, OP_i32_add);
        },
        byte => {
            lget(g, p.index);
            if p.bytes != mem_none { lget(g, p.bytes); op(g, OP_i32_add); }
            if step.local != mem_none { lget(g, step.local); op(g, OP_i32_add); }
            op(g, OP_i32_load8_u);
            emitMemArg(g, 0, (n.k as u32) + (if step.local != mem_none { 0 } else { step.known }), p.mem);
        },
        carry => {
            let value, error = memEmitCarry(g, f, p, n.a, step, site);
            if error != Error.none { return error; }
            lget(g, value);
        },
        binary => {
            let left = memEmitNum(g, f, p, n.a, step, site);
            if left != Error.none { return left; }
            let right = memEmitNum(g, f, p, n.b, step, site);
            if right != Error.none { return right; }
            return scalarOp(g, f, n.op, n.ty, site, true, n.ty);
        },
        mux => {
            let left = memEmitNum(g, f, p, n.b, step, site);
            if left != Error.none { return left; }
            let right = memEmitNum(g, f, p, n.c, step, site);
            if right != Error.none { return right; }
            memPut(g, p, n.a);
            if step.local != mem_none { lget(g, step.local); op(g, OP_i64_extend_i32_u); } else { i64Const(g, step.known as i64); }
            op(g, OP_i64_shr_u); op(g, OP_i32_wrap_i64); i32Const(g, 1); op(g, OP_i32_and);
            op(g, OP_select);
        },
        widen => {
            let inner = memEmitNum(g, f, p, n.a, step, site);
            if inner != Error.none { return inner; }
            if memWide(n.ty) { op(g, OP_i64_extend_i32_u); }
        },
        _ => { return g.fail(g.units[f.unit - 1], site, "a loop memory has no value"); },
    }
    return Error.none;
}
// The mask of earlier steps, on top of a mask already on the stack.
fn memBelow(g: Generator&, step: MemStep) {
    if step.local != mem_none { lget(g, step.below); op(g, OP_i64_and); }
    else if step.known < 64 { i64Const(g, ((1 << (step.known as u64)) - 1) as i64); op(g, OP_i64_and); }
}
fn memAddUp(g: Generator&, f: const Fn&, p: const MemPlan&, count: MemCount, out: u32, step: MemStep, from: MemStep) {
    for add in count.adds[..count.adds_len] {
        let amount = p.nums[add.amount];
        let wide = memWide(amount.ty);
        lget(g, out);
        memPut(g, p, add.mask);
        memBelow(g, step);
        // What the last write itself added counts as well.
        if from.local != mem_none { i64Const(g, -1); lget(g, from.local); op(g, OP_i64_extend_i32_u); op(g, OP_i64_shl); op(g, OP_i64_and); }
        else if from.known != 0 { i64Const(g, (-1) << (from.known as i64)); op(g, OP_i64_and); }
        op(g, OP_i64_popcnt);
        if !wide { op(g, OP_i32_wrap_i64); }
        if amount.kind == MemKind.input { lget(g, amount.a); op(g, if wide { OP_i64_mul } else { OP_i32_mul }); }
        else if amount.k != 1 { pushConstant(g, amount.ty, amount.k as u32, (amount.k >> 32) as u32); op(g, if wide { OP_i64_mul } else { OP_i32_mul }); }
        if add.minus { op(g, if wide { OP_i64_sub } else { OP_i32_sub }); }
        else { op(g, if wide { OP_i64_add } else { OP_i32_add }); }
        lset(g, out);
    }
}
// A carried number at the start of a step.
recursive fn memEmitCarry(g: Generator&, f: Fn&, p: const MemPlan&, carry: u32, step: MemStep, site: u32) -> u32, Error {
    let count = p.counts[carry];
    let held = w(g, g.s.vals[p.vals.start + (carry as i64)], 0);
    if count.held { return held, Error.none; }
    let out = local(g, f, localType(g, f, held));
    if count.reset == mem_no || (step.local == mem_none && step.known == 0) {
        lget(g, held); lset(g, out);
        memAddUp(g, f, p, count, out, step, MemStep {});
        return out, Error.none;
    }
    if count.reset == mem_yes && step.local == mem_none {
        let last = MemStep { known: step.known - 1 };
        let error = memEmitNum(g, f, p, count.payload, last, site);
        if error != Error.none { return 0, error; }
        lset(g, out);
        memAddUp(g, f, p, count, out, step, last);
        return out, Error.none;
    }
    let before = local(g, f, VT_i64);
    memPut(g, p, count.reset);
    memBelow(g, step);
    ltee(g, before); i64Const(g, 0); op(g, OP_i64_ne);
    let written = open(g, f, OP_if_);
    let last = MemStep { local: local32(g, f), below: local(g, f, VT_i64) };
    i32Const(g, 63); lget(g, before); op(g, OP_i64_clz); op(g, OP_i32_wrap_i64); op(g, OP_i32_sub); lset(g, last.local);
    i64Const(g, 1); lget(g, last.local); op(g, OP_i64_extend_i32_u); op(g, OP_i64_shl); i64Const(g, 1); op(g, OP_i64_sub); lset(g, last.below);
    let error = memEmitNum(g, f, p, count.payload, last, site);
    if error != Error.none { return 0, error; }
    lset(g, out);
    memAddUp(g, f, p, count, out, step, last);
    popCheckedArraysAt(f, written);
    op(g, OP_else_);
    lget(g, held); lset(g, out);
    memAddUp(g, f, p, count, out, step, MemStep {});
    close(g, f);
    return out, Error.none;
}
struct MemEach { done: u32 = 0, again: u32 = 0, rest: u32 = 0, step: MemStep = MemStep {} }
fn memOpenEach(g: Generator&, f: Fn&, p: const MemPlan&, mask: u32) -> MemEach {
    var each = MemEach { rest: local(g, f, VT_i64), step: MemStep { local: local32(g, f), below: local(g, f, VT_i64) } };
    memPut(g, p, mask); lset(g, each.rest);
    each.done = open(g, f, OP_block);
    each.again = open(g, f, OP_loop);
    lget(g, each.rest); op(g, OP_i64_eqz); br(g, f, OP_br_if, each.done);
    lget(g, each.rest); op(g, wasm::OP_i64_ctz); op(g, OP_i32_wrap_i64); lset(g, each.step.local);
    i64Const(g, 1); lget(g, each.step.local); op(g, OP_i64_extend_i32_u); op(g, OP_i64_shl); i64Const(g, 1); op(g, OP_i64_sub); lset(g, each.step.below);
    lget(g, each.rest); lget(g, each.rest); i64Const(g, 1); op(g, OP_i64_sub); op(g, OP_i64_and); lset(g, each.rest);
    return each;
}
fn memCloseEach(g: Generator&, f: Fn&, each: MemEach) {
    br(g, f, OP_br, each.again);
    close(g, f);
    close(g, f);
}
fn memEmitTest(g: Generator&, f: Fn&, p: MemPlan&, at: u32, site: u32) -> Error {
    let atom = p.atoms[at];
    memEmitMask(g, f, p, atom.clock);
    memPrepare(g, f, p, atom.a);
    memPrepare(g, f, p, atom.b);
    let made = local(g, f, VT_i64);
    i64Const(g, 0); lset(g, made);
    let each = memOpenEach(g, f, p, atom.clock);
    let left = memEmitNum(g, f, p, atom.a, each.step, site);
    if left != Error.none { return left; }
    let right = memEmitNum(g, f, p, atom.b, each.step, site);
    if right != Error.none { return right; }
    let compared = scalarOp(g, f, atom.op, p.nums[atom.a].ty, site, true, wasmty::boolean);
    if compared != Error.none { return compared; }
    op(g, OP_i64_extend_i32_u); lget(g, each.step.local); op(g, OP_i64_extend_i32_u); op(g, OP_i64_shl);
    lget(g, made); op(g, OP_i64_or); lset(g, made);
    memCloseEach(g, f, each);
    p.atoms[at].local = made;
    return Error.none;
}
// The value before the first step, of an atom that lives across steps or
// does not change at all.
fn memEmitStart(g: Generator&, f: Fn&, p: MemPlan&, at: u32, site: u32) -> Error {
    let atom = p.atoms[at];
    if atom.phase == MemPhase.test || atom.kind == MemAtomKind.ahead { return Error.none; }
    if atom.kind == MemAtomKind.input {
        let made = local(g, f, VT_i64);
        i64Const(g, 0); lget(g, atom.a); op(g, OP_i64_extend_i32_u); op(g, OP_i64_sub); lset(g, made);
        p.atoms[at].local = made;
        return Error.none;
    }
    if atom.phase == MemPhase.fixed {
        // The byte against a value from outside the loop.
        let other = if p.nums[atom.a].kind == MemKind.byte { p.nums[atom.b] } else { p.nums[atom.a] };
        let made = local(g, f, VT_v128);
        lget(g, other.a); simdOp(g, SIMD_i8x16_splat); lset(g, made);
        p.atoms[at].state = made;
        return Error.none;
    }
    let made = local(g, f, VT_i64);
    if atom.kind == MemAtomKind.carry { lget(g, w(g, g.s.vals[p.vals.start + (atom.a as i64)], 0)); }
    else {
        for side in 0..2 {
            let n = p.nums[if side == 0 { atom.a } else { atom.b }];
            if n.kind == MemKind.carry { lget(g, w(g, g.s.vals[p.vals.start + (n.a as i64)], 0)); }
            else if n.kind == MemKind.input { lget(g, n.a); }
            else { pushConstant(g, n.ty, n.k as u32, (n.k >> 32) as u32); }
        }
        let compared = scalarOp(g, f, atom.op, p.nums[atom.a].ty, site, true, wasmty::boolean);
        if compared != Error.none { return compared; }
    }
    op(g, OP_i64_extend_i32_u); lset(g, made);
    p.atoms[at].state = made;
    return Error.none;
}
fn memEmitFixed(g: Generator&, f: const Fn&, p: MemPlan&, at: u32) {
    let atom = p.atoms[at];
    if atom.kind == MemAtomKind.input { return; }
    let made = local(g, f, VT_i64);
    let first = p.nums[atom.a].kind == MemKind.byte;
    if atom.kind == MemAtomKind.ahead {
        let here = p.lanes[0];
        let there = local(g, f, VT_v128);
        lget(g, p.index);
        if p.bytes != mem_none { lget(g, p.bytes); op(g, OP_i32_add); }
        simdMemOpMem(g, SIMD_v128_load, 0, atom.a, p.mem);
        lset(g, there);
        p.lanes[0] = there;
        p.atoms[at].local = memEmitSet(g, f, p, p.masks[atom.b].set);
        p.lanes[0] = here;
        return;
    }
    for lane in 0..((p.width / 16) as i64) {
        lget(g, if first { p.lanes[lane] } else { atom.state });
        lget(g, if first { atom.state } else { p.lanes[lane] });
        simdOp(g, if atom.op == core::Op.equal { SIMD_i8x16_eq } else { SIMD_i8x16_lt_u });
        memGather(g, lane);
    }
    if p.width == 16 { op(g, OP_i64_extend_i32_u); }
    lset(g, made);
    p.atoms[at].local = made;
}

// Runs whole blocks of 64 steps and leaves the rest, and any step that
// fails, to the loop that follows.
fn tryEmitMemoryLoop(
    g: Generator&,
    f: Fn&,
    loop_id: u32,
    info: core::LoopInfo,
    iteration: Vals,
    carry_in_place: const bool[64]&,
    source: Val,
    index: u32,
    end: u32,
    ptr_view: bool,
) -> Error {
    if info.body == 0 || wasm::memory64Enabled() { return Error.none; }
    let m .= g.units[f.unit - 1];
    let carries = m.loopCarries(loop_id);
    if carries.len == 0 || carries.len > 12 { return Error.none; }
    let over_bytes = info.kind == core::LoopKind.array;
    if over_bytes {
        let tag = tagOf(g, source.ty);
        if (tag != wasmty::Tag.array && tag != wasmty::Tag.view) || g.types.node(source.ty).a != wasmty::u8_ { return Error.none; }
    }
    var plan = MemPlan {};
    memPlanLoop(g, f, m, plan, loop_id, info, iteration, carry_in_place, over_bytes);
    reportDecision(g, f, loop_id, "memories", if plan.reason.len == 0 { "blocks" } else { "declined" }, if plan.reason.len == 0 { "last-and-count" } else { plan.reason });
    if plan.reason.len != 0 { return Error.none; }
    return memEmitLoop(g, f, m, plan, loop_id, iteration, source, index, end, over_bytes, ptr_view);
}
// Steps that do not move the index by exactly one are stops.
recursive fn memStrides(p: MemPlan&, id: u32, c: u32) {
    if p.reason.len != 0 || c == mem_no { return; }
    let n = p.nums[id];
    if n.kind == MemKind.mux {
        let not_a = memNot(p, n.a);
        let yes = memAnd(p, c, n.a);
        let no = memAnd(p, c, not_a);
        memStrides(p, n.b, yes);
        memStrides(p, n.c, no);
        return;
    }
    let moved, far = memDistance(p, id);
    if !moved || far != 1 { p.stop = memOr(p, p.stop, c); }
}
fn memPlanLoop(
    g: Generator&, f: Fn&, m: const Module&, p: MemPlan&, loop_id: u32, info: core::LoopInfo,
    iteration: Vals, carry_in_place: const bool[64]&, over_bytes: bool, cursor: u32 = 0xffffffff,
) {
    let carries = m.loopCarries(loop_id);
    p.vals = iteration;
    p.env = f.env;
    p.loop_id = loop_id;
    for _ in 0..1024 { p.cache.push(MemCache {}); }
    p.masks.push(MemMask {});
    p.masks.push(MemMask { set: MemSet { w: [~(0 as u64); 4] } });
    p.nums.push(MemNum { kind: MemKind.none });
    p.cursor = cursor != mem_none;
    p.cursor_carry = cursor;
    if info.pattern != 0 {
        let pat = m.pattern(info.pattern);
        if pat.tag == core::PatternTag.bind {
            let value = if over_bytes { MemNum { kind: MemKind.byte, ty: wasmty::u8_ } } else { MemNum { kind: MemKind.index, ty: wasmty::u32_ } };
            memBind(p, pat.a, memNum(p, value));
            if !over_bytes { p.index_binding = pat.a; }
        } else if pat.tag != core::PatternTag.wildcard { memReject(p, loop_id, "pattern"); return; }
    }
    for carry, at in carries {
        let value = g.s.vals[iteration.start + at];
        let ty = memBase(g, value.ty);
        let _, cell = withCellType(g, f, carry.iteration);
        let scalar_ = value.len == 1 && !cell && !carry_in_place[at] && !isShadowWord(w(g, value, 0));
        var made: u32 = 0;
        if at as u32 == cursor { made = memNum(p, MemNum { kind: MemKind.index, ty: wasmty::u32_ }); }
        else if scalar_ && ty == wasmty::boolean {
            let atom = memAtom(p, MemAtom { kind: MemAtomKind.carry, a: at as u32 });
            made = memTruth(p, atom);
        } else if scalar_ && memNumber(ty) { made = memNum(p, MemNum { kind: MemKind.carry, ty: ty, a: at as u32 }); }
        else if !cell && carry_in_place[at] && tagOf(g, value.ty) == wasmty::Tag.array { made = memNum(p, MemNum { kind: MemKind.array, ty: value.ty, a: at as u32 }); }
        else { made = memNum(p, MemNum { kind: MemKind.opaque, ty: value.ty, a: at as u32 }); }
        memBind(p, carry.iteration, made);
        p.next.push(made);
        p.counts.push(MemCount {});
    }
    memWalk(g, f, m, p, info.body, 0);
    if p.reason.len != 0 { return; }
    var ends = memOr(p, p.path, p.again);
    ends = memOr(p, ends, p.stop);
    let falls = p.path != mem_no;
    p.path = mem_yes;
    if p.exits.len != 0 { memReject(p, loop_id, "early-exit"); return; }
    if ends != mem_yes { memReject(p, loop_id, "early-exit"); return; }
    var bytes = false;
    for n in p.nums[..] { if n.kind == MemKind.byte { bytes = true; } }
    if !bytes { memReject(p, loop_id, "no-bytes"); return; }
    for carry, at in carries {
        let start = memLocal(g, f, m, p, loop_id, carry.iteration);
        var next = p.next[at];
        if falls {
            let back = memLocal(g, f, m, p, loop_id, carry.backedge);
            next = memMux(p, loop_id, p.again, next, back);
        }
        if p.reason.len != 0 { return; }
        if at as u32 == cursor { memStrides(p, next, mem_yes); continue; }
        if next == start { continue; }
        if p.nums[start].kind == MemKind.mask {
            if p.nums[next].kind != MemKind.mask { memReject(p, loop_id, "carry"); return; }
            p.counts[at] = MemCount { next: next, held: false };
            continue;
        }
        if p.nums[start].kind != MemKind.carry || p.nums[next].ty != p.nums[start].ty { memReject(p, loop_id, "carry"); return; }
        p.counts[at] = memSplit(p, at as u32, next);
        if p.reason.len != 0 { return; }
    }
    for carry, at in carries {
        if p.counts[at].held { p.counts[at].next = memLocal(g, f, m, p, loop_id, carry.iteration); }
    }
    memSettle(p);
}
fn memEmitLoop(
    g: Generator&, f: Fn&, m: const Module&, p: MemPlan&, loop_id: u32, iteration: Vals,
    source: Val, index: u32, end: u32, over_bytes: bool, ptr_view: bool,
) -> Error {
    let carries = m.loopCarries(loop_id);
    var limit = end;
    if over_bytes {
        if ptr_view { p.mem = 1; }
        else {
            let ok, base, length, mem = resolveU8ScanValue(g, f, source, loop_id);
            if !ok { return Error.none; }
            p.bytes = base;
            p.mem = mem;
        }
    } else {
        let ok, base, length, mem = resolveU8ScanContainer(g, f, p.text, loop_id);
        if !ok { return Error.none; }
        p.bytes = base;
        p.mem = mem;
        if length != end {
            limit = local32(g, f);
            lget(g, length); lget(g, end); lget(g, length); lget(g, end); op(g, OP_i32_lt_u); op(g, OP_select); lset(g, limit);
        }
    }
    for literal in p.constants[..] { reloc::unpatchableOperand(literal.unit, literal.node); }
    for target in p.inlined[..] { g.recordInlined(target.unit, target.binding); }
    p.index = index;
    for push in p.pushes[..] {
        let owner = g.s.vals[iteration.start + (push.carry as i64)];
        // A push that an open fork can undo goes through the runtime.
        if !mayFork(g, f) && findDirectArrayBySlot(f, w(g, owner, 0)) < 0 { let _ = ensureCheckedGrow(g, f, owner); }
    }
    // The last index at which a whole block still fits, plus one.
    let stop = local32(g, f);
    lget(g, limit); i32Const(g, 63); op(g, OP_i32_sub); i32Const(g, 0);
    lget(g, limit); i32Const(g, 64); op(g, OP_i32_ge_u); op(g, OP_select); lset(g, stop);
    lget(g, index); lget(g, stop); op(g, OP_i32_lt_u);
    let outer = open(g, f, OP_if_);
    for at in p.order[..] {
        let error = memEmitStart(g, f, p, at, loop_id);
        if error != Error.none { return error; }
    }
    for lane in 0..4 { p.lanes[lane] = local(g, f, VT_v128); }
    let again = open(g, f, OP_loop);
    for lane in 0..4 {
        lget(g, index);
        if p.bytes != mem_none { lget(g, p.bytes); op(g, OP_i32_add); }
        simdMemOpMem(g, SIMD_v128_load, 0, (lane as u32) * 16, p.mem);
        lset(g, p.lanes[lane]);
    }
    for i in 0..p.order.len {
        let at = p.order[i];
        match p.atoms[at].phase {
            fixed => { memEmitFixed(g, f, p, at); },
            state => { memEmitState(g, f, p, at); },
            test => {
                let error = memEmitTest(g, f, p, at, loop_id);
                if error != Error.none { return error; }
            },
        }
    }
    for i in 0..p.pushes.len {
        let push = p.pushes[i];
        memEmitMask(g, f, p, push.path);
        memPrepare(g, f, p, push.item);
        let each = memOpenEach(g, f, p, push.path);
        let error = memEmitNum(g, f, p, push.item, each.step, push.site);
        if error != Error.none { return error; }
        let ty = p.nums[push.item].ty;
        let item = local(g, f, if memWide(ty) { VT_i64 } else { VT_i32 });
        lset(g, item);
        let _, pushed = emitStoragePushVal(g, f, g.s.vals[iteration.start + (push.carry as i64)], valOf1(g, ty, item), push.site, true);
        if pushed != Error.none { return pushed; }
        memCloseEach(g, f, each);
    }
    // Every new value reads the old ones, so store them together.
    for i in 0..p.counts.len {
        let count = p.counts[i];
        if count.held { continue; }
        let next = p.nums[count.next];
        if next.kind == MemKind.mask {
            memEmitMask(g, f, p, next.a);
            let after = local32(g, f);
            memPut(g, p, next.a); i64Const(g, 63); op(g, OP_i64_shr_u); op(g, OP_i32_wrap_i64); lset(g, after);
            p.counts[i].after = after;
            continue;
        }
        memPrepareCount(g, f, p, i as u32);
        let after, error = memEmitCarry(g, f, p, i as u32, MemStep { known: 64 }, loop_id);
        if error != Error.none { return error; }
        p.counts[i].after = after;
    }
    for count, i in p.counts[..] {
        if count.held { continue; }
        lget(g, count.after); lset(g, w(g, g.s.vals[iteration.start + i], 0));
    }
    for at in p.order[..] {
        let atom = p.atoms[at];
        if atom.phase == MemPhase.state { lget(g, atom.after); lset(g, atom.state); }
    }
    lget(g, index); i32Const(g, 64); op(g, OP_i32_add); ltee(g, index);
    lget(g, stop); op(g, OP_i32_lt_u); br(g, f, OP_br_if, again);
    close(g, f);
    popCheckedArraysAt(f, outer);
    close(g, f);
    return Error.none;
}

// A loop that moves its own index, such as `while at < end`. A block of 16
// steps runs in front of the scalar steps of the loop. It takes the steps up
// to the first one that leaves the loop or does something without a mask.
// That step is scalar, and so are the first few, because most of these loops
// end after a handful of bytes.
struct MemCursor {
    carry: u32 = 0xffffffff, // no cursor when it is unset
    bytes: u32 = 0,
    mem: u32 = 0,
    resume: u32 = 0, // blocks start at this index, and
    limits: u32[4] = [0; 4], // `edges` before each of these
    edges: u32[4] = [0; 4],
    limits_len: i64 = 0,
}
// Single steps before the first block.
let mem_cursor_wait: u32 = 12;

fn memPlanCursor(g: Generator&, f: Fn&, m: const Module&, p: MemPlan&, loop_id: u32, info: core::LoopInfo, iteration: Vals, at: u32) {
    let none: bool[64] = [false; 64];
    memPlanLoop(g, f, m, p, loop_id, info, iteration, none, false, at);
    p.width = 16;
    if p.reason.len == 0 && p.text == 0 { memReject(p, loop_id, "no-bytes"); }
}
fn canResolveU8ScanContainer(g: Generator&, f: Fn&, hay_b: u32, id: u32) -> bool, u32 {
    let av, aok = bindGet(g, f, hay_b);
    if !aok { return false, 0; }
    let atag = tagOf(g, av.ty);
    if atag != wasmty::Tag.array && atag != wasmty::Tag.view { return false, 0; }
    let ety, eerr = elementOf(g, f, av.ty, id);
    if eerr != Error.none || tagOf(g, ety) != wasmty::Tag.u8_ {
        if eerr != Error.none { g.dropFailure(); }
        return false, 0;
    }
    if atag == wasmty::Tag.array {
        let s0 = w(g, av, 0);
        let s1 = w(g, av, 1);
        if findDirectArrayBySlot(f, s0) >= 0 { return false, 0; }
        let wr = findWorkerR(g, f, s0, s1);
        if wr >= 0 { return true, g.s.worker_facts[wr].length; }
        let cp = findCheckedPoolByHandle(f, s0, s1);
        if cp >= 0 && f.checked_pools[cp].length != 0xffffffff { return true, f.checked_pools[cp].length; }
        let ca = findCheckedArray(f, s0, s1);
        if ca >= 0 { return true, f.checked_arrays[ca].length; }
        return true, 0x80000000 | hay_b;
    }
    let vm = viewMemKind(g, f, av);
    if vm == 1 { return true, w(g, av, 3); }
    if vm == 0 {
        if findDirectArrayBySlot(f, w(g, av, 0)) >= 0 { return false, 0; }
        return true, w(g, av, 3);
    }
    return false, 0;
}
fn memRecordPlanDeps(g: Generator&, plan: const MemPlan&) {
    for literal in plan.constants[..] { reloc::unpatchableOperand(literal.unit, literal.node); }
    for target in plan.inlined[..] { g.recordInlined(target.unit, target.binding); }
}
fn hasMemoryCursor(g: Generator&, f: Fn&, loop_id: u32, info: core::LoopInfo, iteration: Vals, slots: Words) -> bool {
    if info.kind != core::LoopKind.forever || info.body == 0 || f.scanned_loop == loop_id || wasm::memory64Enabled() { return false; }
    let m .= g.units[f.unit - 1];
    let carries = m.loopCarries(loop_id);
    if carries.len == 0 || carries.len > 12 { return false; }
    var budget: i64 = 2048;
    if !noStorageResizeInFn(g, f, m, info.body, budget) { return false; }
    for at in 0..carries.len { if g.s.words[slots.start + at] != 0 { return false; } }
    for carry, at in carries {
        let value = g.s.vals[iteration.start + at];
        if value.len != 1 || value.ty != wasmty::u32_ || carry.backedge == 0 || isShadowWord(w(g, value, 0)) { continue; }
        var plan = MemPlan {};
        memPlanCursor(g, f, m, plan, loop_id, info, iteration, at as u32);
        memRecordPlanDeps(g, plan);
        if plan.reason.len != 0 { continue; }
        // Mirror `prepareMemoryCursor` (returns on the first valid carry) and `memOpenCursor` (4-limit cap).
        let text_ok, text_len = canResolveU8ScanContainer(g, f, plan.text, loop_id);
        if !text_ok { return false; }
        var limits: u32[4] = [0; 4];
        var limits_len: i64 = 0;
        plan.bounds.push(MemBound { limit: mem_none, ahead: plan.reach });
        for bound in plan.bounds[..] {
            var lim = text_len;
            if bound.limit != mem_none {
                let n = plan.nums[bound.limit];
                if n.kind == MemKind.input { lim = n.a; }
                else if n.a != plan.text {
                    let other_ok, other_len = canResolveU8ScanContainer(g, f, n.a, loop_id);
                    if !other_ok { return false; }
                    lim = other_len;
                }
            }
            var known = false;
            for i in 0..limits_len {
                if limits[i] == lim { known = true; break; }
            }
            if known { continue; }
            if limits_len == limits.len { return false; }
            limits[limits_len] = lim;
            limits_len += 1;
        }
        return true;
    }
    return false;
}
fn prepareMemoryCursor(g: Generator&, f: Fn&, loop_id: u32, info: core::LoopInfo, iteration: Vals, slots: Words) -> MemCursor {
    if info.kind != core::LoopKind.forever || info.body == 0 || f.scanned_loop == loop_id || wasm::memory64Enabled() { return MemCursor {}; }
    let m .= g.units[f.unit - 1];
    let carries = m.loopCarries(loop_id);
    if carries.len == 0 || carries.len > 12 { return MemCursor {}; }
    var budget: i64 = 2048;
    if !noStorageResizeInFn(g, f, m, info.body, budget) { return MemCursor {}; }
    for at in 0..carries.len { if g.s.words[slots.start + at] != 0 { return MemCursor {}; } }
    for carry, at in carries {
        let value = g.s.vals[iteration.start + at];
        if value.len != 1 || value.ty != wasmty::u32_ || carry.backedge == 0 || isShadowWord(w(g, value, 0)) { continue; }
        var plan = MemPlan {};
        memPlanCursor(g, f, m, plan, loop_id, info, iteration, at as u32);
        memRecordPlanDeps(g, plan);
        reportDecision(g, f, loop_id, "cursor-memories", if plan.reason.len == 0 { "blocks" } else { "declined" }, if plan.reason.len == 0 { "last-and-count" } else { plan.reason });
        if plan.reason.len != 0 { continue; }
        return memOpenCursor(g, f, plan, loop_id, iteration, at as u32);
    }
    return MemCursor {};
}
fn memOpenCursor(g: Generator&, f: Fn&, p: MemPlan&, loop_id: u32, iteration: Vals, carry: u32) -> MemCursor {
    let ok, base, length, mem = resolveU8ScanContainer(g, f, p.text, loop_id);
    if !ok { return MemCursor {}; }
    var made = MemCursor { carry: carry, bytes: base, mem: mem };
    p.bounds.push(MemBound { limit: mem_none, ahead: p.reach });
    for bound in p.bounds[..] {
        var limit = length;
        if bound.limit != mem_none {
            let n = p.nums[bound.limit];
            if n.kind == MemKind.input { limit = n.a; }
            else if n.a != p.text {
                let other, _, size, _ = resolveU8ScanContainer(g, f, n.a, loop_id);
                if !other { return MemCursor {}; }
                limit = size;
            }
        }
        let edge = bound.ahead + 15;
        var known = false;
        for i in 0..made.limits_len {
            if made.limits[i] != limit { continue; }
            known = true;
            if made.edges[i] < edge { made.edges[i] = edge; }
        }
        if known { continue; }
        if made.limits_len == made.limits.len { return MemCursor {}; }
        made.limits[made.limits_len] = limit;
        made.edges[made.limits_len] = edge;
        made.limits_len += 1;
    }
    made.resume = local32(g, f);
    lget(g, w(g, g.s.vals[iteration.start + (carry as i64)], 0)); i32Const(g, mem_cursor_wait); op(g, OP_i32_add); lset(g, made.resume);
    return made;
}
recursive fn memDirect(p: const MemPlan&, id: u32) -> bool {
    let n = p.nums[id];
    match n.kind {
        constant => { return true; },
        byte => { return n.k == 0; },
        widen => { return memDirect(p, n.a); },
        binary => { return memDirect(p, n.a) && memDirect(p, n.b); },
        _ => { return false; },
    }
}
// A number that every step writes from its own byte, and that no other
// number reads. Only the last step matters, wherever the blocks end.
fn memTrails(p: const MemPlan&, carry: i64) -> bool {
    let count = p.counts[carry];
    if count.held || p.nums[count.next].kind == MemKind.mask || count.reset != mem_yes || count.adds_len != 0 || !memDirect(p, count.payload) { return false; }
    for other in p.counts[..] { if !other.held && other.reset != mem_no && memReads(p, other.payload, carry as u32) { return false; } }
    return true;
}
fn emitMemoryCursor(g: Generator&, f: Fn&, cursor: MemCursor, loop_id: u32, info: core::LoopInfo, iteration: Vals) -> Error {
    let m .= g.units[f.unit - 1];
    var p = MemPlan {};
    memPlanCursor(g, f, m, p, loop_id, info, iteration, cursor.carry);
    if p.reason.len != 0 { return g.fail(m, loop_id, "a cursor loop has no plan"); }
    for literal in p.constants[..] { reloc::unpatchableOperand(literal.unit, literal.node); }
    for target in p.inlined[..] { g.recordInlined(target.unit, target.binding); }
    p.index = w(g, g.s.vals[iteration.start + (cursor.carry as i64)], 0);
    p.bytes = cursor.bytes;
    p.mem = cursor.mem;
    lget(g, p.index); lget(g, cursor.resume); op(g, OP_i32_ge_u);
    let ready = open(g, f, OP_if_);
    // Blocks start below this index.
    let stop = local32(g, f);
    for i in 0..cursor.limits_len {
        let start = if i == 0 { stop } else { local32(g, f) };
        lget(g, cursor.limits[i]); i32Const(g, cursor.edges[i]); op(g, OP_i32_sub); i32Const(g, 0);
        lget(g, cursor.limits[i]); i32Const(g, cursor.edges[i]); op(g, wasm::OP_i32_gt_u); op(g, OP_select); lset(g, start);
        if i == 0 { continue; }
        lget(g, start); lget(g, stop); lget(g, start); lget(g, stop); op(g, OP_i32_lt_u); op(g, OP_select); lset(g, stop);
    }
    lget(g, p.index); lget(g, stop); op(g, OP_i32_lt_u);
    let fits = open(g, f, OP_if_);
    for at in p.order[..] {
        let error = memEmitStart(g, f, p, at, loop_id);
        if error != Error.none { return error; }
    }
    p.lanes[0] = local(g, f, VT_v128);
    let step = MemStep { local: local32(g, f), below: local(g, f, VT_i64) };
    let from = local32(g, f);
    lget(g, p.index); lset(g, from);
    let again = open(g, f, OP_loop);
    lget(g, p.index); lget(g, p.bytes); op(g, OP_i32_add);
    simdMemOpMem(g, SIMD_v128_load, 0, 0, p.mem);
    lset(g, p.lanes[0]);
    for i in 0..p.order.len {
        let at = p.order[i];
        match p.atoms[at].phase {
            fixed => { memEmitFixed(g, f, p, at); },
            state => { memEmitState(g, f, p, at); },
            test => {
                // Steps that need it are stops, so any value will do.
                let unknown = local(g, f, VT_i64);
                i64Const(g, 0); lset(g, unknown);
                p.atoms[at].local = unknown;
            },
        }
    }
    memEmitMask(g, f, p, p.stop);
    memPut(g, p, p.stop); i64Const(g, 1 << 16); op(g, OP_i64_or); op(g, wasm::OP_i64_ctz);
    op(g, OP_i32_wrap_i64); lset(g, step.local);
    var numbers = false;
    for count, i in p.counts[..] { if !count.held && p.nums[count.next].kind != MemKind.mask && !memTrails(p, i) { numbers = true; } }
    if numbers {
        i64Const(g, 1); lget(g, step.local); op(g, OP_i64_extend_i32_u); op(g, OP_i64_shl);
        i64Const(g, 1); op(g, OP_i64_sub); lset(g, step.below);
    }
    // Every mask is right up to the first stop, and so is everything read
    // from the bits below it.
    for i in 0..p.counts.len {
        let count = p.counts[i];
        if count.held || memTrails(p, i) { continue; }
        let next = p.nums[count.next];
        if next.kind == MemKind.mask {
            memEmitMask(g, f, p, next.a);
            let after = local32(g, f);
            memPut(g, p, next.a); i64Const(g, 1); op(g, OP_i64_shl);
            lget(g, w(g, g.s.vals[iteration.start + i], 0)); op(g, OP_i64_extend_i32_u); op(g, OP_i64_or);
            lget(g, step.local); op(g, OP_i64_extend_i32_u); op(g, OP_i64_shr_u);
            op(g, OP_i32_wrap_i64); i32Const(g, 1); op(g, OP_i32_and); lset(g, after);
            p.counts[i].after = after;
            continue;
        }
        memPrepareCount(g, f, p, i as u32);
        let after, error = memEmitCarry(g, f, p, i as u32, step, loop_id);
        if error != Error.none { return error; }
        p.counts[i].after = after;
    }
    for count, i in p.counts[..] {
        if count.held || memTrails(p, i) { continue; }
        lget(g, count.after); lset(g, w(g, g.s.vals[iteration.start + i], 0));
    }
    for at in p.order[..] {
        let atom = p.atoms[at];
        if atom.phase != MemPhase.state { continue; }
        lget(g, atom.local); lget(g, step.local); op(g, OP_i64_extend_i32_u); op(g, OP_i64_shr_u);
        i64Const(g, 1); op(g, OP_i64_and); lset(g, atom.state);
    }
    lget(g, p.index); lget(g, step.local); op(g, OP_i32_add); ltee(g, p.index);
    lget(g, stop); op(g, OP_i32_lt_u);
    lget(g, step.local); i32Const(g, 16); op(g, OP_i32_eq); op(g, OP_i32_and);
    br(g, f, OP_br_if, again);
    close(g, f);
    var trails = false;
    for i in 0..p.counts.len { if memTrails(p, i) { trails = true; } }
    if trails {
        lget(g, p.index); lget(g, from); op(g, OP_i32_ne);
        let moved = open(g, f, OP_if_);
        let last = local32(g, f);
        i32Const(g, 0xffffffff); lset(g, last);
        for i in 0..p.counts.len {
            let count = p.counts[i];
            if !memTrails(p, i) { continue; }
            let error = memEmitNum(g, f, p, count.payload, MemStep { local: last }, loop_id);
            if error != Error.none { return error; }
            lset(g, w(g, g.s.vals[iteration.start + i], 0));
        }
        popCheckedArraysAt(f, moved);
        close(g, f);
    }
    // After a short block, take a few single steps again.
    lget(g, p.index);
    i32Const(g, mem_cursor_wait); i32Const(g, 1);
    lget(g, step.local); i32Const(g, mem_cursor_wait); op(g, OP_i32_lt_u); op(g, OP_select);
    op(g, OP_i32_add); lset(g, cursor.resume);
    popCheckedArraysAt(f, fits);
    op(g, OP_else_);
    // Too close to the end for good.
    i32Const(g, 0xffffffff); lset(g, cursor.resume);
    close(g, f);
    popCheckedArraysAt(f, ready);
    close(g, f);
    return Error.none;
}
