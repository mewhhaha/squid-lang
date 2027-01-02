// Lean Wasm module writer (direct Wasm binary sections). Function bodies
// are encoded straight to bytes by the emitter; this owner only lays out
// sections around them.
namespace squid_direct_writer;
import direct.relocations;
import std;
import support.error;
import support.goosehash;
import support.bytes;
import support.io;

type ValType = u8;
let VT_i32: ValType = 0x7f;
let VT_i64: ValType = 0x7e;
let VT_f32: ValType = 0x7d;
let VT_f64: ValType = 0x7c;
let VT_v128: ValType = 0x7b;
let VT_funcref: ValType = 0x70;
let VT_externref: ValType = 0x6f;

// Opcodes used by the direct backend.
type Op = u8;
let OP_unreachable_: Op = 0x00;
let OP_nop: Op = 0x01;
let OP_block: Op = 0x02;
let OP_loop: Op = 0x03;
let OP_if_: Op = 0x04;
let OP_else_: Op = 0x05;
let OP_end: Op = 0x0b;
let OP_br: Op = 0x0c;
let OP_br_if: Op = 0x0d;
let OP_br_table: Op = 0x0e;
let OP_return_: Op = 0x0f;
let OP_call: Op = 0x10;
let OP_call_indirect: Op = 0x11;
let OP_return_call: Op = 0x12;
let OP_return_call_indirect: Op = 0x13;

var opt_test_mode: bool = false;
fn testModeEnabled() -> bool { return opt_test_mode; }
fn setTestMode(enabled: bool) { opt_test_mode = enabled; }

var opt_emit_workers: u8 = 1;
fn emitWorkers() -> u8 { return opt_emit_workers; }
fn setEmitWorkers(workers: u8) { opt_emit_workers = workers; }

// Opt-in Wasm 3.0 backend feature toggles (default false: strict deterministic V8 + wtime-aot x64 subset).
var opt_relaxed_simd: bool = false;
var opt_tail_calls: bool = false;
var opt_memory64: bool = false;
var opt_single_shot: bool = false;
var opt_parallel_dispatch: bool = true;
// Whether the program goes by the ownership rules alone: an owner that the source can name is open, so a use of it does not
// compare its generation. Without this, a mistake of the compiler traps instead of using an array that replaced the other.
var opt_trust_owners: bool = false;
var opt_three_only: bool = false;
var opt_three_bits: bool = false;
fn threeOnly() -> bool { return opt_three_only; }
fn threeBits() -> bool { return opt_three_bits; }
fn setThree(strict: bool, bits: bool) {
    opt_three_only = opt_three_only || strict;
    opt_three_bits = opt_three_bits || bits;
}
var opt_report_alloc: bool = false;
fn relaxedSimdEnabled() -> bool { return opt_relaxed_simd; }
fn tailCallsEnabled() -> bool { return opt_tail_calls; }
fn memory64Enabled() -> bool { return opt_memory64; }
fn singleShotEnabled() -> bool { return opt_single_shot; }
fn trustOwners() -> bool { return opt_trust_owners; }
fn setTrustOwners(enabled: bool) { opt_trust_owners = enabled; }
// Whether workers of a parallel spark can create arrays. The build finds that out from the program.
var opt_parallel_storage: bool = false;
fn parallelStorage() -> bool { return opt_parallel_storage; }
fn setParallelStorage(enabled: bool) { opt_parallel_storage = enabled; }
fn parallelDispatchEnabled() -> bool { return opt_parallel_dispatch; }
fn setParallelDispatch(enabled: bool) { opt_parallel_dispatch = enabled; }
fn reportAllocEnabled() -> bool { return opt_report_alloc; }
fn setWasmFeatures(relaxed_simd: bool, tail_calls: bool) {
    opt_relaxed_simd = relaxed_simd;
    opt_tail_calls = tail_calls;
}
fn setMemory64(enabled: bool) {
    opt_memory64 = enabled;
}
fn setSingleShot(enabled: bool) {
    opt_single_shot = enabled;
}
fn setReportAlloc(enabled: bool) {
    opt_report_alloc = enabled;
}
fn emitAllocReport(line: const u8[:]) {
    let _ = squid_io::write_all(squid_io::Writer{2}, line);
}
// Configurable guest linear-memory budgets (defaults: 128 MiB stack, 128 MiB heap, 2 MiB transport).
let default_stack_bytes: u32 = 134217728;
let default_heap_bytes: u32 = 134217728;
let default_transport_bytes: u32 = 2097152;
var opt_stack_bytes: u32 = 134217728;
var opt_heap_bytes: u32 = 134217728;
var opt_transport_bytes: u32 = 2097152;
fn stackBudget() -> u32 { return opt_stack_bytes; }
fn heapBudget() -> u32 { return opt_heap_bytes; }
fn transportBudget() -> u32 { return opt_transport_bytes; }
fn setMemoryBudgets(stack_bytes: u32, heap_bytes: u32, transport_bytes: u32) {
    opt_stack_bytes = stack_bytes;
    opt_heap_bytes = heap_bytes;
    opt_transport_bytes = transport_bytes;
}
let OP_drop: Op = 0x1a;
let OP_select: Op = 0x1b;
let OP_local_get: Op = 0x20;
let OP_local_set: Op = 0x21;
let OP_local_tee: Op = 0x22;
let OP_global_get: Op = 0x23;
let OP_global_set: Op = 0x24;
let OP_table_get: Op = 0x25;
let OP_table_set: Op = 0x26;
let OP_i32_load: Op = 0x28;
let OP_f32_load: Op = 0x2a;
let OP_i32_load8_s: Op = 0x2c;
let OP_i32_load8_u: Op = 0x2d;
let OP_i32_load16_s: Op = 0x2e;
let OP_i32_load16_u: Op = 0x2f;
let OP_i64_load8_s: Op = 0x30;
let OP_i64_load8_u: Op = 0x31;
let OP_i64_load16_s: Op = 0x32;
let OP_i64_load16_u: Op = 0x33;
let OP_i64_load32_s: Op = 0x34;
let OP_i64_load32_u: Op = 0x35;
let OP_i32_store: Op = 0x36;
let OP_f32_store: Op = 0x38;
let OP_i32_store8: Op = 0x3a;
let OP_i32_store16: Op = 0x3b;
let OP_i64_store8: Op = 0x3c;
let OP_i64_store16: Op = 0x3d;
let OP_i64_store32: Op = 0x3e;
let OP_memory_size: Op = 0x3f;
let OP_memory_grow: Op = 0x40;
let OP_i32_const: Op = 0x41;
let OP_i64_const: Op = 0x42;
let OP_f32_const: Op = 0x43;
let OP_i32_eqz: Op = 0x45;
let OP_i32_eq: Op = 0x46;
let OP_i32_ne: Op = 0x47;
let OP_i32_lt_s: Op = 0x48;
let OP_i32_lt_u: Op = 0x49;
let OP_i32_gt_s: Op = 0x4a;
let OP_i32_gt_u: Op = 0x4b;
let OP_i32_le_s: Op = 0x4c;
let OP_i32_le_u: Op = 0x4d;
let OP_i32_ge_s: Op = 0x4e;
let OP_i32_ge_u: Op = 0x4f;
let OP_f32_eq: Op = 0x5b;
let OP_f32_ne: Op = 0x5c;
let OP_f32_lt: Op = 0x5d;
let OP_f32_gt: Op = 0x5e;
let OP_f32_le: Op = 0x5f;
let OP_f32_ge: Op = 0x60;
let OP_i32_clz: Op = 0x67;
let OP_i32_ctz: Op = 0x68;
let OP_i32_popcnt: Op = 0x69;
let OP_i32_add: Op = 0x6a;
let OP_i32_sub: Op = 0x6b;
let OP_i32_mul: Op = 0x6c;
let OP_i32_div_s: Op = 0x6d;
let OP_i32_div_u: Op = 0x6e;
let OP_i32_rem_s: Op = 0x6f;
let OP_i32_rem_u: Op = 0x70;
let OP_i32_and: Op = 0x71;
let OP_i32_or: Op = 0x72;
let OP_i32_xor: Op = 0x73;
let OP_i32_shl: Op = 0x74;
let OP_i32_shr_s: Op = 0x75;
let OP_i32_shr_u: Op = 0x76;
let OP_i32_rotl: Op = 0x77;
let OP_i32_rotr: Op = 0x78;
let OP_i64_clz: Op = 0x79;
let OP_i64_ctz: Op = 0x7a;
let OP_i64_popcnt: Op = 0x7b;
let OP_i64_add: Op = 0x7c;
let OP_i64_sub: Op = 0x7d;
let OP_i64_mul: Op = 0x7e;
let OP_i64_div_u: Op = 0x80;
let OP_i64_shl: Op = 0x86;
let OP_i64_shr_u: Op = 0x88;
let OP_i64_rotl: Op = 0x89;
let OP_i64_rotr: Op = 0x8a;
let OP_f32_abs: Op = 0x8b;
let OP_f32_neg: Op = 0x8c;
let OP_f32_ceil: Op = 0x8d;
let OP_f32_floor: Op = 0x8e;
let OP_f32_trunc: Op = 0x8f;
let OP_f32_nearest: Op = 0x90;
let OP_f32_sqrt: Op = 0x91;
let OP_f32_add: Op = 0x92;
let OP_f32_sub: Op = 0x93;
let OP_f32_mul: Op = 0x94;
let OP_f32_div: Op = 0x95;
let OP_f32_min: Op = 0x96;
let OP_f32_max: Op = 0x97;
let OP_i32_wrap_i64: Op = 0xa7;
let OP_i64_extend_i32_u: Op = 0xad;
let OP_f32_convert_i32_s: Op = 0xb2;
let OP_f32_convert_i32_u: Op = 0xb3;
let OP_i32_reinterpret_f32: Op = 0xbc;
let OP_f32_reinterpret_i32: Op = 0xbe;
let OP_ref_null: Op = 0xd0;
let OP_prefix_fc: Op = 0xfc;
let OP_prefix_fd: Op = 0xfd;

let OP_i64_load: Op = 0x29;
let OP_f64_load: Op = 0x2b;
let OP_i64_store: Op = 0x37;
let OP_f64_store: Op = 0x39;
let OP_f64_const: Op = 0x44;
let OP_i64_eqz: Op = 0x50;
let OP_i64_eq: Op = 0x51;
let OP_i64_ne: Op = 0x52;
let OP_i64_lt_s: Op = 0x53;
let OP_i64_lt_u: Op = 0x54;
let OP_i64_gt_s: Op = 0x55;
let OP_i64_gt_u: Op = 0x56;
let OP_i64_le_s: Op = 0x57;
let OP_i64_le_u: Op = 0x58;
let OP_i64_ge_s: Op = 0x59;
let OP_i64_ge_u: Op = 0x5a;
let OP_f64_eq: Op = 0x61;
let OP_f64_ne: Op = 0x62;
let OP_f64_lt: Op = 0x63;
let OP_f64_gt: Op = 0x64;
let OP_f64_le: Op = 0x65;
let OP_f64_ge: Op = 0x66;
let OP_i64_div_s: Op = 0x7f;
let OP_i64_rem_s: Op = 0x81;
let OP_i64_rem_u: Op = 0x82;
let OP_i64_and: Op = 0x83;
let OP_i64_or: Op = 0x84;
let OP_i64_xor: Op = 0x85;
let OP_i64_shr_s: Op = 0x87;
let OP_f64_abs: Op = 0x99;
let OP_f64_neg: Op = 0x9a;
let OP_f64_ceil: Op = 0x9b;
let OP_f64_floor: Op = 0x9c;
let OP_f64_trunc: Op = 0x9d;
let OP_f64_nearest: Op = 0x9e;
let OP_f64_sqrt: Op = 0x9f;
let OP_f64_add: Op = 0xa0;
let OP_f64_sub: Op = 0xa1;
let OP_f64_mul: Op = 0xa2;
let OP_f64_div: Op = 0xa3;
let OP_f64_min: Op = 0xa4;
let OP_f64_max: Op = 0xa5;
let OP_i64_extend_i32_s: Op = 0xac;
let OP_f32_convert_i64_s: Op = 0xb4;
let OP_f32_convert_i64_u: Op = 0xb5;
let OP_f32_demote_f64: Op = 0xb6;
let OP_f64_convert_i32_s: Op = 0xb7;
let OP_f64_convert_i32_u: Op = 0xb8;
let OP_f64_convert_i64_s: Op = 0xb9;
let OP_f64_convert_i64_u: Op = 0xba;
let OP_f64_promote_f32: Op = 0xbb;
let OP_i64_reinterpret_f64: Op = 0xbd;
let OP_f64_reinterpret_i64: Op = 0xbf;
let OP_i32_extend8_s: Op = 0xc0;
let OP_i32_extend16_s: Op = 0xc1;

fn wordBytes(kind: ValType) -> u32 {
    if kind == VT_v128 { return 16; }
    if kind == VT_i64 || kind == VT_f64 { return 8; }
    return 4;
}

// Every function appends to the caller's byte array.
fn byte(bytes: u8[>..<]&, value: u8) { bytes.push(value); }
fn raw(bytes: u8[>..<]&, value: const u8[:]) { bytes.append(value); }
inline fn uleb(bytes: u8[>..<]&, value: u64) {
    squid_bytes::write_uleb64(squid_bytes::Writer {data:bytes}, value);
}
inline fn sleb(bytes: u8[>..<]&, value: i64) {
    var rest = value;
    while (rest < -64 || rest >= 64) {
        bytes.push((rest as! u8) | 128);
        rest >>= 7;
    }
    bytes.push((rest as! u8) & 127);
}
fn ulebLen(value: u64) -> i64 {
    if value < (1 as u64 << 7) { return 1; }
    if value < (1 as u64 << 14) { return 2; }
    if value < (1 as u64 << 21) { return 3; }
    if value < (1 as u64 << 28) { return 4; }
    if value < (1 as u64 << 35) { return 5; }
    if value < (1 as u64 << 42) { return 6; }
    if value < (1 as u64 << 49) { return 7; }
    if value < (1 as u64 << 56) { return 8; }
    if value < (1 as u64 << 63) { return 9; }
    return 10;
}
fn name(bytes: u8[>..<]&, value: const u8[:]) { uleb(bytes, value.len as! u64); raw(bytes, value); }
// The four bytes of a 32-bit value, least significant first.
fn word(bytes: u8[>..<]&, value: u32) {
    squid_bytes::write_u32(squid_bytes::Writer {data:bytes},value);
}

// A run of `Module.text` or `Module.types`.
struct Range { start: i64 = 0, len: i64 = 0 }
// `next` chains the signatures of one hash bucket, as an ordinal plus one.
struct Signature { params: Range, results: Range, next: u32 = 0 }
struct Import { module: Range, name: Range, signature: u32 = 0 }
struct Global { ty: ValType = 0x7f, mutable: bool = false, init: u32 = 0, effect_env: bool = false }
type ExportKind = u8;
let EXPORT_function: ExportKind = 0;
let EXPORT_table: ExportKind = 1;
let EXPORT_memory: ExportKind = 2;
let EXPORT_global: ExportKind = 3;
struct Export { name: Range, kind: ExportKind = 0, index: u32 = 0 }
// A defined function: its signature and complete encoded body (locals + code).
// A `separate` function is never put into its callers (`@[noinline]`, `@[cold]`).
// One that `is_constant` returns a constant, and only makes it at the first call. One that `prepares` makes such constants
// before the program runs, in memory that stays. All its calls matter.
struct Function { signature: u32 = 0, body: Range, separate: bool = false, is_constant: bool = false, prepares: bool = false, traces: bool = false,
    effect_handler: bool = false, effect_trampoline: bool = false,
    // The parameters where the handle of an array begins, for the first 64.
    arrays: u64 = 0,
    // Subset of `arrays` whose length and backing storage are fixed/frozen (`#[N; T]` or `shared #[T]`).
    fixed_arrays: u64 = 0,
    // Two bytes for each parameter that is an address: which one it is, and what it is the address of.
    addresses: Range = Range {} }
// The address of an array's storage, or of the table entry of one that is not passed itself. Any other number is the
// parameter with the slot of the array whose entry it is.
let address_storage: u8 = 0xfe;
let address_entry: u8 = 0xff;
struct Custom { name: Range, payload: Range }
struct DataSegment { mem_offset: u32 = 0, start: u32 = 0, len: u32 = 0 }
// A function's name for the standard `name` section.
struct FunctionName { present: bool = false, text: Range }

// These readers scan instructions the direct emitter has just written.
inline fn codeU32(code: const u8[:], at: i64&) -> u32, bool {
    if at < code.len {
        let b0 = code[at];
        if b0 < 128 { at += 1; return b0, true; }
    }
    var value: u32 = 0;
    for i in 0..5 {
        if at >= code.len { return 0, false; }
        let b = code[at];
        at += 1;
        if i == 4 && b > 15 { return 0, false; }
        value |= ((b & 127) as u32) << ((i * 7) as u32);
        if b < 128 { return value, true; }
    }
    return 0, false;
}

inline fn skipCodeLeb(code: const u8[:], at: i64&) -> bool {
    if at < code.len && code[at] < 128 { at += 1; return true; }
    for _ in 0..10 {
        if at >= code.len { return false; }
        let b = code[at];
        at += 1;
        if b < 128 { return true; }
    }
    return false;
}

inline fn skipCodeMemarg(code: const u8[:], at: i64&) -> bool {
    let align, valid = codeU32(code, at);
    if !valid { return false; }
    if (align & 64) != 0 && !skipCodeLeb(code, at) { return false; }
    return skipCodeLeb(code, at);
}

// Slow path for rare multi-operand / SIMD / bulk-memory opcodes.
fn skipCodeOperandSlow(code: const u8[:], at: i64&, opcode: u8) -> bool {
    if opcode == 0x11 || opcode == 0x13 {
        return skipCodeLeb(code, at) && skipCodeLeb(code, at);
    }
    if opcode == 0x0e {
        let count, valid = codeU32(code, at);
        if !valid { return false; }
        for _ in 0..((count as i64) + 1) {
            if !skipCodeLeb(code, at) { return false; }
        }
        return true;
    }
    if opcode == 0x43 || opcode == 0x44 {
        at += if opcode == 0x43 { 4 } else { 8 };
        return at <= code.len;
    }
    if opcode == 0xfc || opcode == 0xfd {
        let sub, valid = codeU32(code, at);
        if !valid { return false; }
        if opcode == 0xfc {
            if sub <= 7 { return true; }
            if sub == 8 || sub == 10 || sub == 12 || sub == 14 {
                return skipCodeLeb(code, at) && skipCodeLeb(code, at);
            }
            if sub == 9 || sub == 11 || sub == 13 || (sub >= 15 && sub <= 17) {
                return skipCodeLeb(code, at);
            }
            return false;
        }
        if sub <= 11 || (sub >= 0x54 && sub <= 0x5d) {
            if !skipCodeMemarg(code, at) { return false; }
            if sub >= 0x54 && sub <= 0x5b { at += 1; }
        } else if sub == 12 || sub == 13 {
            at += 16;
        } else if sub >= 0x15 && sub <= 0x22 {
            at += 1;
        } else if sub > 0x113 {
            return false;
        }
        return at <= code.len;
    }
    return false;
}

// Returns false for instructions outside the emitted subset. The optimizer
// must leave the entire body untouched if it cannot identify every local use.
inline fn skipCodeOperand(code: const u8[:], at: i64&, opcode: u8) -> bool {
    if opcode >= 0x45 && opcode <= 0xc4 { return true; }
    if opcode >= 0x28 && opcode <= 0x3e { return skipCodeMemarg(code, at); }
    if opcode == 0x00 || opcode == 0x01 || opcode == 0x05 || opcode == 0x0b ||
        opcode == 0x0f || opcode == 0x1a || opcode == 0x1b || opcode == 0xd1 {
        return true;
    }
    if (opcode >= 0x02 && opcode <= 0x04) || opcode == 0x0c || opcode == 0x0d ||
        opcode == 0x10 || opcode == 0x12 || (opcode >= 0x20 && opcode <= 0x26) ||
        (opcode >= 0x3f && opcode <= 0x42) || opcode == 0xd0 || opcode == 0xd2 {
        return skipCodeLeb(code, at);
    }
    return skipCodeOperandSlow(code, at, opcode);
}

let signature_buckets = 1024;

root struct Module {
    // Parameter and result types of every signature.
    types: ValType[>..] = [],
    // Names, function bodies and custom payloads.
    text: u8[>..] = [],
    signatures: Signature[>..] = [],
    signature_heads: u32[signature_buckets] = [0; signature_buckets],
    imports: Import[>..] = [],
    functions: Function[>..<] = [],
    globals: Global[>..] = [],
    exports: Export[>..] = [],
    // Function indices (import-relative) stored in table 0, slot = position.
    table: u32[>..] = [],
    // A branch can call a closure even when no constructor puts one in the table.
    needs_table: bool = false,
    // Externref slots for host callbacks (table 1); zero when unused.
    host_slots: u32 = 0,
    has_memory: bool = false,
    memory_pages: u32 = 0,
    memory_max_pages: u32 = 0,
    memory64: bool = false,
    // Read-only host view memory 1 (`squid:host_ro`), emitted only when used.
    has_host_ro: bool = false,
    // The start function (exported constants are computed there).
    has_start: bool = false,
    start: u32 = 0,
    data_offset: u32 = 0,
    data: u8[>..<] = [],
    data_segments: DataSegment[>..] = [],
    customs: Custom[>..] = [],
    // Function names by function index.
    names: FunctionName[>..<] = [],
    named: i64 = 0,
    // Speculative parallel wave guard (never serialized).
    readonly: bool = false,
    readonly_hit: bool = false
}

fn own(module: Module&, value: const u8[:]) -> Range {
    let result = Range { start: module.text.len, len: value.len };
    module.text.append(value);
    return result;
}
fn text(module: const Module&, range: Range) -> const u8[:] { module.text[range.start..range.start + range.len] }
fn types(module: const Module&, range: Range) -> const ValType[:] { module.types[range.start..range.start + range.len] }
inline fn typeWord(v: const ValType[:]) -> u32 {
    return v[0] | (v[1] as u32 << 8) | (v[2] as u32 << 16) | (v[3] as u32 << 24);
}
inline fn same(left: const u8[:], right: const u8[:]) -> bool {
    if left.len != right.len { return false; }
    if left.len == 4 { return typeWord(left) == typeWord(right); }
    if left.len == 1 { return left[0] == right[0]; }
    return left == right;
}
inline fn bucket(params: const ValType[:], results: const ValType[:]) -> i64 {
    // Frame both arities. A four-parameter, single-result key fits in a word.
    var hash = params.len as u64 | (results.len as u64 << 32);
    if params.len == 4 && results.len == 1 {
        hash ^= typeWord(params) as u64 | (results[0] as u64 << 32);
    } else {
        for v in params { hash = (hash ^ v) * squid_support_goosehash::mult_a; }
        for v in results { hash = (hash ^ v) * squid_support_goosehash::mult_a; }
    }
    return ((hash * squid_support_goosehash::mult_a) >> 54) as i64;
}
fn findSignature(module: const Module&, params: const ValType[:], results: const ValType[:]) -> u32, bool {
    let home = bucket(params, results);
    var at = module.signature_heads[home];
    while at != 0 {
        let known = module.signatures[at - 1];
        if same(types(module, known.params), params) && same(types(module, known.results), results) {
            return at - 1, true;
        }
        at = known.next;
    }
    return 0, false;
}
// The index of the signature with these types, added when it is new.
inline fn signature(module: Module&, params: const ValType[:], results: const ValType[:]) -> u32 {
    let home = bucket(params, results);
    var at = module.signature_heads[home];
    while at != 0 {
        let known = module.signatures[at - 1];
        if same(types(module, known.params), params) && same(types(module, known.results), results) {
            return at - 1;
        }
        at = known.next;
    }
    if module.readonly { module.readonly_hit = true; return 0; }
    return insertSignature(module,params,results,home);
}
fn insertSignature(module: Module&, params: const ValType[:], results: const ValType[:], home: i64) -> u32 {
    let id = module.signatures.len as! u32;
    let owned_params = Range { start: module.types.len, len: params.len };
    let owned_results = Range { start: owned_params.start+params.len, len: results.len };
    if params.len == 4 && results.len == 1 {
        module.types.append(params[..4]);
        module.types.push(results[0]);
    } else {
        module.types.append(params);
        module.types.append(results);
    }
    module.signatures.push(Signature { params: owned_params, results: owned_results, next: module.signature_heads[home] });
    module.signature_heads[home] = id + 1;
    return id;
}
// Imports precede defined functions in the index space; add them first.
fn importFunction(module: Module&, from: const u8[:], member: const u8[:], signature_id: u32) -> u32 {
    if module.readonly { module.readonly_hit = true; return 0; }
    assert(module.functions.len == 0);
    let id = module.imports.len as! u32;
    let owned_module = own(module, from);
    let owned_name = own(module, member);
    module.imports.push(Import { module: owned_module, name: owned_name, signature: signature_id });
    return id;
}
// Reserves a defined function; its body is supplied later.
fn addFunction(module: Module&, signature_id: u32) -> u32 {
    if module.readonly { module.readonly_hit = true; return 0; }
    let id = (module.imports.len + module.functions.len) as! u32;
    module.functions.push(Function { signature: signature_id, body: Range {} });
    return id;
}
fn setBody(module: Module&, function: u32, body: const u8[:]) {
    if module.readonly { module.readonly_hit = true; return; }
    let owned = own(module, body);
    module.functions[function - module.imports.len].body = owned;
}
fn addGlobal(module: Module&, ty: ValType, mutable: bool, init_value: u32) -> u32 {
    if module.readonly { module.readonly_hit = true; return 0; }
    let id = module.globals.len as! u32;
    module.globals.push(Global { ty: ty, mutable: mutable, init: init_value, .. });
    return id;
}
fn exportItem(module: Module&, exported: const u8[:], kind: ExportKind, index: u32) {
    if module.readonly { module.readonly_hit = true; return; }
    let owned = own(module, exported);
    module.exports.push(Export { name: owned, kind: kind, index: index });
}
fn tableSlot(module: Module&, function: u32) -> u32 {
    if module.readonly { module.readonly_hit = true; return 0; }
    let slot = module.table.len as! u32;
    module.table.push(function);
    return slot;
}
fn custom(module: Module&, section_name: const u8[:], payload: const u8[:]) {
    if module.readonly { module.readonly_hit = true; return; }
    let owned_name = own(module, section_name);
    let owned_payload = own(module, payload);
    module.customs.push(Custom { name: owned_name, payload: owned_payload });
}
fn setCustom(module: Module&, section_name: const u8[:], payload: const u8[:]) {
    if module.readonly { module.readonly_hit = true; return; }
    for &entry in module.customs {
        let start = entry.name.start;
        if entry.name.len == section_name.len && module.text[start..start + entry.name.len] == section_name {
            entry.payload = own(module, payload);
            return;
        }
    }
    custom(module, section_name, payload);
}
fn setName(module: Module&, function: u32, value: const u8[:]) {
    if module.readonly { module.readonly_hit = true; return; }
    let owned = own(module, value);
    while module.names.len <= function { module.names.push(FunctionName { present: false, text: Range {} }); }
    if !module.names[function as i64].present { module.named += 1; }
    module.names[function as i64] = FunctionName { present: true, text: owned };
}

// Upgrades a compiled Wasm32 function body to address memory 0 as Wasm `memory64` (i64).
fn upgradeBodyToMemory64(body: const u8[:], param_count: u32, out: u8[>..<]&) {
    var pos: i64 = 0;
    var group_count: u64 = 0;
    var shift: u32 = 0;
    while pos < body.len { let b = body[pos]; pos += 1; group_count |= ((b & 0x7f) as! u64) << (shift as! u64); if (b & 0x80) == 0 { break; } shift += 7; }
    let header_end = pos;
    var decl_locals: u32 = 0;
    for _ in 0..(group_count as! i64) {
        var cnt: u64 = 0; shift = 0;
        while pos < body.len { let b = body[pos]; pos += 1; cnt |= ((b & 0x7f) as! u64) << (shift as! u64); if (b & 0x80) == 0 { break; } shift += 7; }
        decl_locals += cnt as! u32;
        pos += 1; // ValType byte
    }
    let locals_end = pos;
    let base_tmp = param_count + decl_locals;
    let tmp_i32_a = base_tmp;
    let tmp_i32_b = base_tmp + 1;
    let tmp_i64 = base_tmp + 2;
    let tmp_f32 = base_tmp + 3;
    let tmp_f64 = base_tmp + 4;
    let tmp_v128 = base_tmp + 5;
    var code_out: u8[>..<] = [];
    var used_any = false;
    var used_v128 = false;
    var raw_start = pos;
    while pos < body.len {
        let op_start = pos;
        let op = body[pos];
        pos += 1;
        let special = (op >= 0x28 && op <= 0x40) || op == 0xfc || op == 0xfd;
        if special && raw_start < op_start { raw(code_out, body[raw_start..op_start]); }
        if op >= 0x28 && op <= 0x3e {
            var align: u64 = 0; shift = 0;
            while pos < body.len { let b = body[pos]; pos += 1; align |= ((b & 0x7f) as! u64) << (shift as! u64); if (b & 0x80) == 0 { break; } shift += 7; }
            var memidx: u32 = 0;
            if (align & 64) != 0 {
                var mv: u64 = 0; shift = 0;
                while pos < body.len { let b = body[pos]; pos += 1; mv |= ((b & 0x7f) as! u64) << (shift as! u64); if (b & 0x80) == 0 { break; } shift += 7; }
                memidx = mv as! u32;
            }
            var offset: u64 = 0; shift = 0;
            while pos < body.len { let b = body[pos]; pos += 1; offset |= ((b & 0x7f) as! u64) << (shift as! u64); if (b & 0x80) == 0 { break; } shift += 7; }
            if memidx == 0 {
                used_any = true;
                if op <= 0x35 {
                    byte(code_out, 0xad);
                } else {
                    var vloc = tmp_i32_a;
                    if op == 0x37 || op == 0x3c || op == 0x3d || op == 0x3e { vloc = tmp_i64; }
                    else if op == 0x38 { vloc = tmp_f32; }
                    else if op == 0x39 { vloc = tmp_f64; }
                    byte(code_out, OP_local_set); uleb(code_out, vloc);
                    byte(code_out, 0xad);
                    byte(code_out, OP_local_get); uleb(code_out, vloc);
                }
            }
            byte(code_out, op);
            uleb(code_out, align);
            if (align & 64) != 0 { uleb(code_out, memidx); }
            uleb(code_out, offset);
        } else if op == 0x3f || op == 0x40 {
            var mv: u64 = 0; shift = 0;
            while pos < body.len { let b = body[pos]; pos += 1; mv |= ((b & 0x7f) as! u64) << (shift as! u64); if (b & 0x80) == 0 { break; } shift += 7; }
            let memidx = mv as! u32;
            if op == 0x40 && memidx == 0 { used_any = true; byte(code_out, 0xad); }
            byte(code_out, op); uleb(code_out, memidx);
            if memidx == 0 { used_any = true; byte(code_out, 0xa7); }
        } else if op == 0xfc {
            var sv: u64 = 0; shift = 0;
            while pos < body.len { let b = body[pos]; pos += 1; sv |= ((b & 0x7f) as! u64) << (shift as! u64); if (b & 0x80) == 0 { break; } shift += 7; }
            let sub = sv as! u32;
            if sub == 10 {
                var dv: u64 = 0; shift = 0;
                while pos < body.len { let b = body[pos]; pos += 1; dv |= ((b & 0x7f) as! u64) << (shift as! u64); if (b & 0x80) == 0 { break; } shift += 7; }
                var srcv: u64 = 0; shift = 0;
                while pos < body.len { let b = body[pos]; pos += 1; srcv |= ((b & 0x7f) as! u64) << (shift as! u64); if (b & 0x80) == 0 { break; } shift += 7; }
                let dst = dv as! u32;
                let src = srcv as! u32;
                if dst == 0 || src == 0 {
                    used_any = true;
                    byte(code_out, OP_local_set); uleb(code_out, tmp_i32_b);
                    byte(code_out, OP_local_set); uleb(code_out, tmp_i32_a);
                    if dst == 0 { byte(code_out, 0xad); }
                    byte(code_out, OP_local_get); uleb(code_out, tmp_i32_a);
                    if src == 0 { byte(code_out, 0xad); }
                    byte(code_out, OP_local_get); uleb(code_out, tmp_i32_b);
                    if dst == 0 && src == 0 { byte(code_out, 0xad); }
                }
                byte(code_out, 0xfc); uleb(code_out, 10); uleb(code_out, dst); uleb(code_out, src);
            } else if sub == 11 {
                var mv: u64 = 0; shift = 0;
                while pos < body.len { let b = body[pos]; pos += 1; mv |= ((b & 0x7f) as! u64) << (shift as! u64); if (b & 0x80) == 0 { break; } shift += 7; }
                let memidx = mv as! u32;
                if memidx == 0 {
                    used_any = true;
                    byte(code_out, OP_local_set); uleb(code_out, tmp_i32_b);
                    byte(code_out, OP_local_set); uleb(code_out, tmp_i32_a);
                    byte(code_out, 0xad);
                    byte(code_out, OP_local_get); uleb(code_out, tmp_i32_a);
                    byte(code_out, OP_local_get); uleb(code_out, tmp_i32_b);
                    byte(code_out, 0xad);
                }
                byte(code_out, 0xfc); uleb(code_out, 11); uleb(code_out, memidx);
            } else {
                var skip_u: i64 = 0;
                if sub == 8 || sub == 12 || sub == 14 { skip_u = 2; }
                else if sub == 9 || sub == 13 || sub == 15 || sub == 16 || sub == 17 { skip_u = 1; }
                for _ in 0..skip_u { while pos < body.len { let b = body[pos]; pos += 1; if (b & 0x80) == 0 { break; } } }
                raw(code_out, body[op_start..pos]);
            }
        } else if op == 0xfd {
            var sv: u64 = 0; shift = 0;
            while pos < body.len { let b = body[pos]; pos += 1; sv |= ((b & 0x7f) as! u64) << (shift as! u64); if (b & 0x80) == 0 { break; } shift += 7; }
            let sub = sv as! u32;
            if sub <= 11 || (sub >= 0x54 && sub <= 0x5d) {
                var align: u64 = 0; shift = 0;
                while pos < body.len { let b = body[pos]; pos += 1; align |= ((b & 0x7f) as! u64) << (shift as! u64); if (b & 0x80) == 0 { break; } shift += 7; }
                var memidx: u32 = 0;
                if (align & 64) != 0 {
                    var mv: u64 = 0; shift = 0;
                    while pos < body.len { let b = body[pos]; pos += 1; mv |= ((b & 0x7f) as! u64) << (shift as! u64); if (b & 0x80) == 0 { break; } shift += 7; }
                    memidx = mv as! u32;
                }
                var offset: u64 = 0; shift = 0;
                while pos < body.len { let b = body[pos]; pos += 1; offset |= ((b & 0x7f) as! u64) << (shift as! u64); if (b & 0x80) == 0 { break; } shift += 7; }
                var has_lane = sub >= 0x54 && sub <= 0x5b;
                var lane: u8 = 0;
                if has_lane { lane = body[pos]; pos += 1; }
                if memidx == 0 {
                    used_any = true;
                    if sub == 11 || has_lane {
                        used_v128 = true;
                        byte(code_out, OP_local_set); uleb(code_out, tmp_v128);
                        byte(code_out, 0xad);
                        byte(code_out, OP_local_get); uleb(code_out, tmp_v128);
                    } else {
                        byte(code_out, 0xad);
                    }
                }
                byte(code_out, 0xfd); uleb(code_out, sub);
                uleb(code_out, align);
                if (align & 64) != 0 { uleb(code_out, memidx); }
                uleb(code_out, offset);
                if has_lane { byte(code_out, lane); }
            } else {
                if sub == 12 || sub == 13 { pos += 16; }
                else if sub >= 0x15 && sub <= 0x22 { pos += 1; }
                raw(code_out, body[op_start..pos]);
            }
        } else {
            if op == 0x02 || op == 0x03 || op == 0x04 || op == 0x41 || op == 0x42 || op == 0x0c || op == 0x0d || op == 0x10 || op == 0x12 || (op >= 0x20 && op <= 0x26) || op == 0xd0 || op == 0xd2 {
                while pos < body.len { let b = body[pos]; pos += 1; if (b & 0x80) == 0 { break; } }
            } else if op == 0x0e {
                var nv: u64 = 0; shift = 0;
                while pos < body.len { let b = body[pos]; pos += 1; nv |= ((b & 0x7f) as! u64) << (shift as! u64); if (b & 0x80) == 0 { break; } shift += 7; }
                for _ in 0..((nv as! i64) + 1) { while pos < body.len { let b = body[pos]; pos += 1; if (b & 0x80) == 0 { break; } } }
            } else if op == 0x11 || op == 0x13 {
                while pos < body.len { let b = body[pos]; pos += 1; if (b & 0x80) == 0 { break; } }
                while pos < body.len { let b = body[pos]; pos += 1; if (b & 0x80) == 0 { break; } }
            } else if op == 0x1c {
                var nv: u64 = 0; shift = 0;
                while pos < body.len { let b = body[pos]; pos += 1; nv |= ((b & 0x7f) as! u64) << (shift as! u64); if (b & 0x80) == 0 { break; } shift += 7; }
                pos += nv as! i64;
            } else if op == 0x43 {
                pos += 4;
            } else if op == 0x44 {
                pos += 8;
            }
            assert(pos <= body.len);
        }
        if special { raw_start = pos; }
    }
    if !used_any {
        raw(out, body);
        return;
    }
    var extra_groups: u64 = 4;
    if used_v128 { extra_groups = 5; }
    uleb(out, group_count + extra_groups);
    raw(out, body[header_end..locals_end]);
    uleb(out, 2); byte(out, VT_i32);
    uleb(out, 1); byte(out, VT_i64);
    uleb(out, 1); byte(out, VT_f32);
    uleb(out, 1); byte(out, VT_f64);
    if used_v128 { uleb(out, 1); byte(out, VT_v128); }
    raw(out, code_out[..]);
    if raw_start < body.len { raw(out, body[raw_start..]); }
}

fn section(out: u8[>..<]&, id: u8, payload: u8[>..<]&) {
    byte(out, id);
    uleb(out, payload.len as! u64);
    raw(out, payload[..]);
    payload.clear();
}
// Putting small functions into their callers. A Wasm engine does not do that by
// itself, so a call of an accessor or of `runtime.check` costs more than what
// it does. This works on the bytes at the very end: the bodies that the module
// keeps stay as they were emitted, because a later build replays them.
let small_limit: i64 = 48;
let small_params: i64 = 16;
let small_locals: i64 = 64;
// Copies go into a copy up to this depth and this many bytes.
let small_depth: i64 = 4;
let copied_limit: i64 = 512;
// A body may grow by half and by this many bytes. V8 takes at most 7.6 MB.
let grown_limit: i64 = 512;
let body_limit: i64 = 4 << 20;

struct SmallFunction {
    known: bool = false,
    fits: bool = false,
    // Set while a copy of it is written, so that functions that call each other are not unrolled.
    open: bool = false,
    // Where the instructions are in the body, without the last `end`.
    first: i64 = 0,
    end: i64 = 0,
    params: u32 = 0,
    locals: u32 = 0,
    param_types: ValType[small_params] = [0; small_params],
    local_types: ValType[small_locals] = [0; small_locals],
    // Locals that may be read before they are written, so that they have to start at 0.
    zeroed: u64 = 0,
    // Parameters that get another value.
    written: u32 = 0,
    // Whether something leaves before the end. Then a block goes around it.
    leaves: bool = false,
    block_type: i64 = 0x40
}

root struct Inliner {
    small: SmallFunction[>..<] = [],
    // When non-empty, only inline functions whose index is marked true.
    only: bool[>..<] = [],
    limit: i64 = small_limit,
    reject_loops: bool = false,
    growth_num: i64 = 1,
    growth_den: i64 = 2,
    growth_add: i64 = grown_limit,
    max_body: i64 = body_limit,
    // The locals added to the caller. Each is only busy while a copy that uses it is written.
    added: ValType[>..<] = [],
    busy: bool[>..<] = [],
    base: u32 = 0,
    caller: i64 = 0,
    // Where a copy is long enough.
    enough: i64 = 0,
    code: u8[>..<] = [],
    moves: squid_direct_relocations::Move[>..<] = []
}

// Reads the count and the types of the declared locals. `at` is at the first instruction then.
fn skipLocals(code: const u8[:], at: i64&) -> u32, bool {
    let groups, valid = codeU32(code, at);
    if !valid { return 0, false; }
    var total: u32 = 0;
    for _ in 0..(groups as i64) {
        let count, valid_count = codeU32(code, at);
        if !valid_count || count > 50000 || at >= code.len { return 0, false; }
        total += count;
        at += 1;
    }
    return total, total <= 50000;
}

fn readSmall(module: const Module&, index: i64, limit: i64, reject_loops: bool) -> SmallFunction {
    var small = SmallFunction { known: true, .. };
    let function = module.functions[index];
    if function.separate || function.body.len == 0 { return small; }
    let code = text(module, function.body);
    let params = types(module, module.signatures[function.signature].params);
    let results = types(module, module.signatures[function.signature].results);
    if params.len > small_params { return small; }
    for kind, i in params { small.param_types[i] = kind; }
    small.params = params.len as! u32;
    var at: i64 = 0;
    let groups, valid = codeU32(code, at);
    if !valid { return small; }
    for _ in 0..(groups as i64) {
        let count, valid_count = codeU32(code, at);
        if !valid_count || at >= code.len || (small.locals as i64) + count > small_locals { return small; }
        for _ in 0..(count as i64) {
            small.local_types[small.locals] = code[at];
            small.locals += 1;
        }
        at += 1;
    }
    small.first = at;
    small.end = code.len - 1;
    if small.end - small.first > limit { return small; }
    // Locals definitely written on all paths from entry to the current point at each nesting depth.
    var definite: u64[64] = [0; 64];
    var depth: u32 = 0;
    while at < small.end {
        let opcode = code[at];
        at += 1;
        if opcode == OP_unreachable_ {
            // A function that only fails is called once at most.
            if depth == 0 { return small; }
        } else if opcode == OP_return_ {
            small.leaves = true;
        } else if opcode == OP_br || opcode == OP_br_if {
            let label, valid_label = codeU32(code, at);
            if !valid_label { return small; }
            if label == depth { small.leaves = true; }
        } else if opcode == OP_br_table || opcode == OP_call_indirect || opcode == OP_return_call || opcode == OP_return_call_indirect {
            return small;
        } else if opcode == OP_call {
            let called, valid_call = codeU32(code, at);
            if !valid_call || called == index + module.imports.len { return small; }
        } else if opcode == OP_block || opcode == OP_loop || opcode == OP_if_ {
            if reject_loops && opcode == OP_loop { return small; }
            if depth == 60 || !skipCodeLeb(code, at) { return small; }
            depth += 1;
            definite[depth] = definite[depth - 1];
        } else if opcode == OP_else_ {
            if depth == 0 { return small; }
            definite[depth] = definite[depth - 1];
        } else if opcode == OP_end {
            if depth == 0 { return small; }
            depth -= 1;
        } else if opcode == OP_local_get || opcode == OP_local_set || opcode == OP_local_tee {
            let local, valid_local = codeU32(code, at);
            if !valid_local { return small; }
            if local < small.params {
                if opcode != OP_local_get { small.written |= (1 as u32) << local; }
            } else {
                let bit = (1 as u64) << ((local - small.params) as u64);
                if opcode == OP_local_get {
                    if (definite[depth] & bit) == 0 { small.zeroed |= bit; }
                } else {
                    definite[depth] |= bit;
                }
            }
        } else if !skipCodeOperand(code, at, opcode) {
            return small;
        }
    }
    if at != small.end || depth != 0 { return small; }
    for i in 0..(small.locals as i64) {
        let kind = small.local_types[i];
        if ((small.zeroed >> (i as u64)) & 1) != 0 && kind != VT_i32 && kind != VT_i64 && kind != VT_f32 && kind != VT_f64 { return small; }
    }
    if small.leaves {
        if results.len == 1 {
            small.block_type = results[0];
        } else if results.len > 1 {
            let none: ValType[1] = [0; 1];
            let type_index, found = findSignature(module, none[0..0], results);
            if !found { return small; }
            small.block_type = type_index;
        }
    }
    small.fits = true;
    return small;
}

fn findSmall(module: const Module&, s: Inliner&, called: u32) -> i64 {
    let index = called - module.imports.len;
    if index < 0 || index >= module.functions.len || index == s.caller { return -1; }
    if s.only.len != 0 && (index >= s.only.len || !s.only[index]) { return -1; }
    if !s.small[index].known { s.small[index] = readSmall(module, index, s.limit, s.reject_loops); }
    return if s.small[index].fits && !s.small[index].open { index } else { -1 };
}

fn takeLocal(s: Inliner&, kind: ValType) -> u32 {
    for other, i in s.added {
        if other == kind && !s.busy[i] {
            s.busy[i] = true;
            return s.base + (i as u32);
        }
    }
    s.added.push(kind);
    s.busy.push(true);
    return s.base + ((s.added.len - 1) as u32);
}

fn localOp(out: u8[>..<]&, opcode: u8, local: u32) {
    byte(out, opcode);
    uleb(out, local);
}

// Locals whose value is on top of the stack, as the last instructions read them one after the other.
struct Reads { count: i64 = 0, locals: u32[small_params] = [0; small_params], starts: i64[small_params] = [0; small_params] }

fn addRead(reads: Reads&, local: u32, start: i64) {
    if reads.count == small_params {
        for i in 1..small_params {
            reads.locals[i - 1] = reads.locals[i];
            reads.starts[i - 1] = reads.starts[i];
        }
        reads.count -= 1;
    }
    reads.locals[reads.count] = local;
    reads.starts[reads.count] = start;
    reads.count += 1;
}

// Writes a copy of a small function in place of a call. The last `direct` arguments are not on the stack: they are in the
// last locals of `reads`.
recursive fn copySmall(module: const Module&, s: Inliner&, index: i64, reads: const Reads&, direct: i64, depth: i64) {
    let small = s.small[index];
    s.small[index].open = true;
    let params = small.params as i64;
    let code = text(module, module.functions[index].body);
    var places: u32[small_params + small_locals] = [0; small_params + small_locals];
    var taken: bool[small_params + small_locals] = [false; small_params + small_locals];
    var param = params;
    while param > 0 {
        param -= 1;
        let is_direct = params - param <= direct;
        let from = if is_direct { reads.locals[reads.count - (params - param)] } else { 0 };
        if is_direct && (small.written >> (param as u32) & 1) == 0 {
            places[param] = from;
            continue;
        }
        places[param] = takeLocal(s, small.param_types[param]);
        taken[param] = true;
        if is_direct { localOp(s.code, OP_local_get, from); }
        localOp(s.code, OP_local_set, places[param]);
    }
    for i in 0..(small.locals as i64) {
        let kind = small.local_types[i];
        places[params + i] = takeLocal(s, kind);
        taken[params + i] = true;
        if ((small.zeroed >> (i as u64)) & 1) == 0 { continue; }
        if kind == VT_i32 || kind == VT_i64 {
            byte(s.code, if kind == VT_i32 { OP_i32_const } else { OP_i64_const });
            byte(s.code, 0);
        } else {
            byte(s.code, if kind == VT_f32 { OP_f32_const } else { OP_f64_const });
            word(s.code, 0);
            if kind == VT_f64 { word(s.code, 0); }
        }
        localOp(s.code, OP_local_set, places[params + i]);
    }
    if small.leaves {
        byte(s.code, OP_block);
        // No result or a value type is one byte. The index of a signature is a number, which may also be 0x40.
        if module.signatures[module.functions[index].signature].results.len <= 1 { byte(s.code, small.block_type as! u8); }
        else { sleb(s.code, small.block_type); }
    }
    var inner = Reads {};
    var labels: u32 = 0;
    var at = small.first;
    while at < small.end {
        let start = at;
        let opcode = code[at];
        at += 1;
        if opcode == OP_local_get || opcode == OP_local_set || opcode == OP_local_tee {
            let local, valid = codeU32(code, at);
            if opcode == OP_local_get { addRead(inner, places[local], s.code.len); }
            else { inner.count = 0; }
            localOp(s.code, opcode, places[local]);
            continue;
        }
        if opcode == OP_call {
            let called, valid = codeU32(code, at);
            if depth < small_depth && s.code.len < s.enough {
                let next = findSmall(module, s, called);
                if next >= 0 {
                    let wanted = s.small[next].params as i64;
                    let given = if inner.count < wanted { inner.count } else { wanted };
                    if given != 0 { s.code.resize(inner.starts[inner.count - given]); }
                    copySmall(module, s, next, inner, given, depth + 1);
                    inner.count = 0;
                    continue;
                }
            }
        } else if opcode == OP_return_ {
            byte(s.code, OP_br);
            uleb(s.code, labels);
            inner.count = 0;
            continue;
        } else {
            if opcode == OP_block || opcode == OP_loop || opcode == OP_if_ { labels += 1; }
            if opcode == OP_end { labels -= 1; }
            if opcode == OP_i32_const || opcode == OP_f32_const { squid_direct_relocations::copyOperand(index as! u32, start, s.code.len); }
            let known = skipCodeOperand(code, at, opcode);
            assert(known);
        }
        inner.count = 0;
        raw(s.code, code[start..at]);
    }
    if small.leaves { byte(s.code, OP_end); }
    for is_taken, i in taken {
        if is_taken { s.busy[places[i] - s.base] = false; }
    }
    s.small[index].open = false;
}

// Appends a body with its small functions put in, if there are any that it calls.
fn inlineBody(module: const Module&, s: Inliner&, index: i64, out: u8[>..<]&) -> bool {
    let function = module.functions[index];
    let code = text(module, function.body);
    let first_copy = squid_direct_relocations::copyCount();
    var at: i64 = 0;
    let declared, valid = skipLocals(code, at);
    if !valid { return false; }
    let first = at;
    s.caller = index;
    s.base = module.signatures[function.signature].params.len as! u32 + declared;
    s.added.clear();
    s.busy.clear();
    s.code.clear();
    s.moves.clear();
    var reads = Reads {};
    var done = first;
    while at < code.len {
        let start = at;
        let opcode = code[at];
        at += 1;
        if opcode == OP_local_get {
            let local, valid_local = codeU32(code, at);
            addRead(reads, local, start);
            continue;
        }
        if opcode == OP_call {
            let called, valid_call = codeU32(code, at);
            let has_room = s.code.len - (done - first) < (code.len * s.growth_num) / s.growth_den + s.growth_add && s.code.len < s.max_body;
            let small = if has_room { findSmall(module, s, called) } else { -1 };
            if small >= 0 {
                let wanted = s.small[small].params as i64;
                let given = if reads.count < wanted { reads.count } else { wanted };
                let end = if given == 0 { start } else { reads.starts[reads.count - given] };
                raw(s.code, code[done..end]);
                s.enough = s.code.len + copied_limit;
                copySmall(module, s, small, reads, given, 1);
                done = at;
                s.moves.push(squid_direct_relocations::Move { from: at, shift: s.code.len - at });
            }
        } else if !skipCodeOperand(code, at, opcode) {
            squid_direct_relocations::dropCopies(first_copy);
            return false;
        }
        reads.count = 0;
    }
    if done == first || s.base + s.added.len > 50000 {
        squid_direct_relocations::dropCopies(first_copy);
        return false;
    }
    raw(s.code, code[done..code.len]);
    // The locals come first, in groups of one type.
    var head: i64 = 0;
    let groups, valid_groups = codeU32(code, head);
    var added_groups: u32 = 0;
    for kind, i in s.added {
        if i == 0 || kind != s.added[i - 1] { added_groups += 1; }
    }
    var header: u8[>..<] = [];
    uleb(header, groups + added_groups);
    raw(header, code[head..first]);
    var run: i64 = 0;
    for kind, i in s.added {
        run += 1;
        if i + 1 == s.added.len || kind != s.added[i + 1] {
            uleb(header, run as! u64);
            byte(header, kind);
            run = 0;
        }
    }
    uleb(out, (header.len + s.code.len) as! u64);
    let position = out.len;
    squid_direct_relocations::moveOperands(squid_direct_relocations::Move {  from: first, shift: header.len - first });
    for move in s.moves { squid_direct_relocations::moveOperands(squid_direct_relocations::Move {  from: move.from, shift: move.shift + header.len }); }
    squid_direct_relocations::placeCopies(first_copy, position + header.len);
    squid_direct_relocations::linkBody(function.body.start, position);
    raw(out, header[..]);
    raw(out, s.code[..]);
    return true;
}

// Functions that the host calls. They only prepare and clean up, so that a call more does not count there.
fn exportedFunctions(module: const Module&, exported: bool[>..<]&) {
    exported.resize(module.functions.len, false);
    for item in module.exports {
        if item.kind == EXPORT_function && item.index >= module.imports.len { exported[item.index - module.imports.len] = true; }
    }
}

// Inlines small callees into a single non-exported function, writing its new body
// (without the outer body-length prefix) into `body[first..]` and returning `(true, first)`.
fn inlineOne(module: const Module&, inliner: Inliner&, exported: const bool[:], index: i64, body: u8[>..<]&) -> bool, i64 {
    body.clear();
    if exported[index] || !inlineBody(module, inliner, index, body) { return false, 0; }
    var first: i64 = 0;
    let _, _ = codeU32(body[..], first);
    return true, first;
}

// The bodies of all functions with small functions put in. Those of the module stay as they are.
fn inlineAll(module: Module&) {
    var bodies: Range[>..<] = [];
    var inliner = Inliner {};
    inliner.small.resize(module.functions.len, SmallFunction {});
    var exported: bool[>..<] = [];
    exportedFunctions(module, exported);
    var body: u8[>..<] = [];
    for index in 0..module.functions.len {
        body.clear();
        if exported[index] || !inlineBody(module, inliner, index, body) {
            bodies.push(module.functions[index].body);
            continue;
        }
        var first: i64 = 0;
        let _, _ = codeU32(body[..], first);
        bodies.push(own(module, body[first..]));
    }
    for body, index in bodies { module.functions[index].body = body; }
}

// Inlines only the small functions marked in `only` into their callers, recording rewritten callers in `changed`.
fn inlineSelected(module: Module&, only: const bool[:], changed: bool[>..<]&) {
    var bodies: Range[>..<] = [];
    var inliner = Inliner {};
    inliner.small.resize(module.functions.len, SmallFunction {});
    inliner.only.append(only);
    changed.clear();
    changed.resize(module.functions.len, false);
    var exported: bool[>..<] = [];
    exportedFunctions(module, exported);
    var body: u8[>..<] = [];
    for index in 0..module.functions.len {
        body.clear();
        if exported[index] || !inlineBody(module, inliner, index, body) {
            bodies.push(module.functions[index].body);
            continue;
        }
        var first: i64 = 0;
        let _, _ = codeU32(body[..], first);
        bodies.push(own(module, body[first..]));
        changed[index] = true;
    }
    for body, index in bodies { module.functions[index].body = body; }
}

// Inlines loop-free monomorphic effect handlers marked in `only` up to `limit` code bytes
// into non-trampoline callers.
fn inlineEffects(module: Module&, only: const bool[:], limit: i64) {
    var bodies: Range[>..<] = [];
    var inliner = Inliner {
        limit: limit,
        reject_loops: true,
        growth_num: 1,
        growth_den: 1,
        growth_add: 2048,
        max_body: 256 * 1024,
        ..
    };
    inliner.small.resize(module.functions.len, SmallFunction {});
    inliner.only.append(only);
    var exported: bool[>..<] = [];
    exportedFunctions(module, exported);
    var body: u8[>..<] = [];
    for index in 0..module.functions.len {
        body.clear();
        if exported[index] || module.functions[index].effect_trampoline || !inlineBody(module, inliner, index, body) {
            bodies.push(module.functions[index].body);
            continue;
        }
        var first: i64 = 0;
        let _, _ = codeU32(body[..], first);
        bodies.push(own(module, body[first..]));
    }
    for body, index in bodies { module.functions[index].body = body; }
}

// Appends the whole module to `out`.
fn assemble(module: const Module&, out: u8[>..<]&) {
    var payload: u8[>..<] = [];
    raw(out, [0 as u8, 97, 115, 109, 1, 0, 0, 0]);
    // 1: types
    uleb(payload, module.signatures.len as! u64);
    for sig in module.signatures {
        byte(payload, 0x60);
        uleb(payload, sig.params.len as! u64);
        raw(payload, types(module, sig.params));
        uleb(payload, sig.results.len as! u64);
        raw(payload, types(module, sig.results));
    }
    section(out, 1, payload);
    // 2: imports
    if module.imports.len != 0 {
        uleb(payload, module.imports.len as! u64);
        for item in module.imports {
            name(payload, text(module, item.module));
            name(payload, text(module, item.name));
            byte(payload, 0);
            uleb(payload, item.signature);
        }
        section(out, 2, payload);
    }
    // 3: functions
    uleb(payload, module.functions.len as! u64);
    for function in module.functions { uleb(payload, function.signature); }
    section(out, 3, payload);
    // 4: tables (0: closures, 1: host callbacks)
    if module.needs_table || module.table.len != 0 || module.host_slots != 0 {
        uleb(payload, 2);
        byte(payload, VT_funcref);
        byte(payload, 1);
        uleb(payload, module.table.len as! u64);
        uleb(payload, module.table.len as! u64);
        byte(payload, VT_externref);
        byte(payload, 1);
        uleb(payload, module.host_slots);
        uleb(payload, module.host_slots);
        section(out, 4, payload);
    }
    // 5: memory (min = memory_pages, max = memory_max_pages or memory_pages;
    //    optional memory 1 = `squid:host_ro` with min=0, max=65535 when used,
    //    folded into memory 0 under `--single-shot`).
    if module.has_memory || module.has_host_ro {
        let emit_host_ro = module.has_host_ro && !opt_single_shot;
        uleb(payload, if emit_host_ro { 2 } else { 1 });
        byte(payload, if module.memory64 { 5 } else { 1 });
        var min_pages = module.memory_pages;
        var max_pages = module.memory_max_pages;
        if !module.has_memory {
            min_pages = 1;
            max_pages = if opt_single_shot { 4096 } else { 1 };
        }
        if max_pages == 0 { max_pages = min_pages; }
        uleb(payload, min_pages);
        uleb(payload, max_pages);
        if emit_host_ro {
            byte(payload, 1);
            uleb(payload, 0);
            uleb(payload, 65535);
        }
        section(out, 5, payload);
    }
    // 6: globals
    if module.globals.len != 0 {
        uleb(payload, module.globals.len as! u64);
        for global in module.globals {
            byte(payload, global.ty);
            byte(payload, if global.mutable { 1 } else { 0 });
            if global.ty == VT_f32 {
                byte(payload, OP_f32_const);
                word(payload, global.init);
            } else if global.ty == VT_i64 {
                byte(payload, OP_i64_const);
                sleb(payload, global.init);
            } else if global.ty == VT_f64 {
                byte(payload, OP_f64_const);
                word(payload, global.init);
                word(payload, 0);
            } else {
                byte(payload, OP_i32_const);
                sleb(payload, global.init as! i32);
            }
            byte(payload, OP_end);
        }
        section(out, 6, payload);
    }
    // 7: exports
    uleb(payload, module.exports.len as! u64);
    for item in module.exports {
        name(payload, text(module, item.name));
        byte(payload, item.kind);
        uleb(payload, item.index);
    }
    section(out, 7, payload);
    // 8: start
    if module.has_start {
        uleb(payload, module.start);
        section(out, 8, payload);
    }
    // 9: elements (table 0, offset 0, function indices)
    if module.table.len != 0 {
        uleb(payload, 1);
        byte(payload, 0);
        byte(payload, OP_i32_const);
        sleb(payload, 0);
        byte(payload, OP_end);
        uleb(payload, module.table.len as! u64);
        for function in module.table { uleb(payload, function); }
        section(out, 9, payload);
    }
    // 10: code
    uleb(payload, module.functions.len as! u64);
    var inliner = Inliner {};
    inliner.small.resize(module.functions.len, SmallFunction {});
    var exported: bool[>..<] = [];
    exportedFunctions(module, exported);
    squid_direct_relocations::beginCode();
    var body_buf: u8[>..<] = [];
    for function, index in module.functions {
        if module.memory64 {
            // Memory instructions change here, so that no operand stays where it was.
            body_buf.clear();
            let param_count = module.signatures[function.signature].params.len as! u32;
            upgradeBodyToMemory64(text(module, function.body), param_count, body_buf);
            uleb(payload, body_buf.len as! u64);
            raw(payload, body_buf[..]);
            continue;
        }
        if !exported[index] && inlineBody(module, inliner, index, payload) { continue; }
        uleb(payload, function.body.len as! u64);
        squid_direct_relocations::linkBody(function.body.start, payload.len);
        raw(payload, text(module, function.body));
    }
    let code_size = payload.len;
    section(out, 10, payload);
    if !module.memory64 { squid_direct_relocations::finishCode(out.len - code_size); }
    // 11: data
    if module.data_segments.len != 0 {
        var seg_count: u64 = 0;
        for seg in module.data_segments {
            if seg.len != 0 { seg_count += 1; }
        }
        if seg_count != 0 {
            uleb(payload, seg_count);
            for seg in module.data_segments {
                if seg.len == 0 { continue; }
                byte(payload, 0);
                if module.memory64 {
                    byte(payload, OP_i64_const);
                    sleb(payload, seg.mem_offset);
                } else {
                    byte(payload, OP_i32_const);
                    sleb(payload, seg.mem_offset as! i32);
                }
                byte(payload, OP_end);
                uleb(payload, seg.len);
                let s0 = seg.start as i64;
                raw(payload, module.data[s0..s0 + seg.len]);
            }
            section(out, 11, payload);
        }
    } else if module.data.len != 0 {
        uleb(payload, 1);
        byte(payload, 0);
        if module.memory64 {
            byte(payload, OP_i64_const);
            sleb(payload, module.data_offset);
        } else {
            byte(payload, OP_i32_const);
            sleb(payload, module.data_offset as! i32);
        }
        byte(payload, OP_end);
        uleb(payload, module.data.len as! u64);
        byte(out, 11);
        uleb(out, (payload.len + module.data.len) as! u64);
        raw(out, payload[..]);
        raw(out, module.data[..]);
        payload.clear();
    }
    for item in module.customs {
        name(payload, text(module, item.name));
        raw(payload, text(module, item.payload));
        section(out, 0, payload);
    }
    if module.named != 0 {
        var map: u8[>..<] = [];
        uleb(map, module.named as! u64);
        for entry, index in module.names {
            if entry.present {
                uleb(map, index as! u64);
                name(map, text(module, entry.text));
            }
        }
        name(payload, "name");
        byte(payload, 1);
        uleb(payload, map.len as! u64);
        raw(payload, map[..]);
        section(out, 0, payload);
    }
}
