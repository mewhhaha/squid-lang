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
var opt_report_alloc: bool = false;
fn relaxedSimdEnabled() -> bool { return opt_relaxed_simd; }
fn tailCallsEnabled() -> bool { return opt_tail_calls; }
fn memory64Enabled() -> bool { return opt_memory64; }
fn singleShotEnabled() -> bool { return opt_single_shot; }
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
struct Global { ty: ValType = 0x7f, mutable: bool = false, init: u32 = 0 }
type ExportKind = u8;
let EXPORT_function: ExportKind = 0;
let EXPORT_table: ExportKind = 1;
let EXPORT_memory: ExportKind = 2;
let EXPORT_global: ExportKind = 3;
struct Export { name: Range, kind: ExportKind = 0, index: u32 = 0 }
// A defined function: its signature and complete encoded body (locals + code).
struct Function { signature: u32 = 0, body: Range }
struct Custom { name: Range, payload: Range }
struct DataSegment { mem_offset: u32 = 0, start: u32 = 0, len: u32 = 0 }
// A function's name for the standard `name` section.
struct FunctionName { present: bool = false, text: Range }

// These readers scan instructions the direct emitter has just written.
inline fn codeU32(code: const u8[:], at: i64&) -> u32, bool {
    if at < code.len {
        let b0 = code[at];
        if b0 < 128 { at += 1; return b0 as u32, true; }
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

// Returns false for instructions outside the emitted subset. The optimizer
// must leave the entire body untouched if it cannot identify every local use.
fn skipCodeOperand(code: const u8[:], at: i64&, opcode: u8) -> bool {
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
    return v[0] as u32 | (v[1] as u32 << 8) | (v[2] as u32 << 16) | (v[3] as u32 << 24);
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
    module.globals.push(Global { ty: ty, mutable: mutable, init: init_value });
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
        let start = entry.name.start as i64;
        if (entry.name.len as i64) == section_name.len && module.text[start..start + (entry.name.len as i64)] == section_name {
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
                    byte(code_out, OP_local_set); uleb(code_out, vloc as! u64);
                    byte(code_out, 0xad);
                    byte(code_out, OP_local_get); uleb(code_out, vloc as! u64);
                }
            }
            byte(code_out, op);
            uleb(code_out, align);
            if (align & 64) != 0 { uleb(code_out, memidx as! u64); }
            uleb(code_out, offset);
        } else if op == 0x3f || op == 0x40 {
            var mv: u64 = 0; shift = 0;
            while pos < body.len { let b = body[pos]; pos += 1; mv |= ((b & 0x7f) as! u64) << (shift as! u64); if (b & 0x80) == 0 { break; } shift += 7; }
            let memidx = mv as! u32;
            if op == 0x40 && memidx == 0 { used_any = true; byte(code_out, 0xad); }
            byte(code_out, op); uleb(code_out, memidx as! u64);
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
                    byte(code_out, OP_local_set); uleb(code_out, tmp_i32_b as! u64);
                    byte(code_out, OP_local_set); uleb(code_out, tmp_i32_a as! u64);
                    if dst == 0 { byte(code_out, 0xad); }
                    byte(code_out, OP_local_get); uleb(code_out, tmp_i32_a as! u64);
                    if src == 0 { byte(code_out, 0xad); }
                    byte(code_out, OP_local_get); uleb(code_out, tmp_i32_b as! u64);
                    if dst == 0 && src == 0 { byte(code_out, 0xad); }
                }
                byte(code_out, 0xfc); uleb(code_out, 10); uleb(code_out, dst as! u64); uleb(code_out, src as! u64);
            } else if sub == 11 {
                var mv: u64 = 0; shift = 0;
                while pos < body.len { let b = body[pos]; pos += 1; mv |= ((b & 0x7f) as! u64) << (shift as! u64); if (b & 0x80) == 0 { break; } shift += 7; }
                let memidx = mv as! u32;
                if memidx == 0 {
                    used_any = true;
                    byte(code_out, OP_local_set); uleb(code_out, tmp_i32_b as! u64);
                    byte(code_out, OP_local_set); uleb(code_out, tmp_i32_a as! u64);
                    byte(code_out, 0xad);
                    byte(code_out, OP_local_get); uleb(code_out, tmp_i32_a as! u64);
                    byte(code_out, OP_local_get); uleb(code_out, tmp_i32_b as! u64);
                    byte(code_out, 0xad);
                }
                byte(code_out, 0xfc); uleb(code_out, 11); uleb(code_out, memidx as! u64);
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
                        byte(code_out, OP_local_set); uleb(code_out, tmp_v128 as! u64);
                        byte(code_out, 0xad);
                        byte(code_out, OP_local_get); uleb(code_out, tmp_v128 as! u64);
                    } else {
                        byte(code_out, 0xad);
                    }
                }
                byte(code_out, 0xfd); uleb(code_out, sub as! u64);
                uleb(code_out, align);
                if (align & 64) != 0 { uleb(code_out, memidx as! u64); }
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
    // 10: code — stream bodies directly into `out` (avoids double-copying multi-MB code sections).
    if module.memory64 {
        uleb(payload, module.functions.len as! u64);
        var body_buf: u8[>..<] = [];
        for function in module.functions {
            body_buf.clear();
            let param_count = module.signatures[function.signature].params.len as! u32;
            upgradeBodyToMemory64(text(module, function.body), param_count, body_buf);
            uleb(payload, body_buf.len as! u64);
            raw(payload, body_buf[..]);
        }
        section(out, 10, payload);
    } else {
        var code_size: i64 = ulebLen(module.functions.len as! u64);
        for function in module.functions {
            code_size += ulebLen(function.body.len as! u64) + function.body.len;
        }
        byte(out, 10);
        uleb(out, code_size as! u64);
        let code_start = out.len;
        uleb(out, module.functions.len as! u64);
        for function in module.functions {
            uleb(out, function.body.len as! u64);
            squid_direct_relocations::linkBody(function.body.start, out.len - code_start);
            raw(out, text(module, function.body));
        }
        squid_direct_relocations::finishCode(code_start);
    }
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
                    sleb(payload, seg.mem_offset as! i64);
                } else {
                    byte(payload, OP_i32_const);
                    sleb(payload, seg.mem_offset as! i32);
                }
                byte(payload, OP_end);
                uleb(payload, seg.len as! u64);
                let s0 = seg.start as i64;
                raw(payload, module.data[s0..s0 + (seg.len as i64)]);
            }
            section(out, 11, payload);
        }
    } else if module.data.len != 0 {
        uleb(payload, 1);
        byte(payload, 0);
        if module.memory64 {
            byte(payload, OP_i64_const);
            sleb(payload, module.data_offset as! i64);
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
