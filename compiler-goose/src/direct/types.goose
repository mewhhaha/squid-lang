// Concrete types of one direct compilation, hash-consed across all units, so
// type equality is handle equality and each layout is computed once.
// Direct backend value and layout types.
namespace squid_direct_types;
namespace storage = squid_check_storage_types;
namespace types = squid_check_types;
namespace wasm = squid_direct_writer;
import std;
import check.core;
import check.types;
import check.storage_types;
import reuse.principal_interface;
import support.option;
import direct.writer;
import direct.map;

type Ty = u32;
let unit: Ty = 0;
let boolean: Ty = 1;
let u32_: Ty = 2;
let f32_: Ty = 3;
let u8_: Ty = 4;
let i32_: Ty = 5;
let u64_: Ty = 6;
let i64_: Ty = 7;
let f64_: Ty = 8;
let i8_: Ty = 9;
let u16_: Ty = 10;
let i16_: Ty = 11;
let never: Ty = 12;
// The concrete IDs follow the checked primitive IDs without the absent slot.
inline fn lowerBuiltin(ty: u32) -> Ty { return ty - types::unit; }
type Module = squid_check_core::Module;
type ValType = wasm::ValType;
type TId = types::Id;
type TTag = types::Tag;
type Text = const u8[:];
type U64Map = squid_direct_map::U64Map;

// Backend error/divergence flags. Allocation
// failure is not an error value here.
enum Error { none, unsupported, diverged }
inline fn isErr(e: Error) -> bool { match e { none => { return false; }, _ => { return true; } } }

enum Tag { unit, boolean, u32_, f32_, u8_, i32_, u64_, i64_, f64_, i8_, u16_, i16_, never, tuple, record, nominal, function, array, packed, seq, ref, view, link, provider, state_provider, cell, domain }
fn tagCode(tag: Tag) -> u32 {
    match tag {
        unit => { return 0; }, boolean => { return 1; }, u32_ => { return 2; }, f32_ => { return 3; }, never => { return 4; },
        u8_ => { return 18; },
        i32_ => { return 19; },
        u64_ => { return 20; },
        i64_ => { return 21; },
        f64_ => { return 22; },
        i8_ => { return 26; },
        u16_ => { return 27; },
        i16_ => { return 28; },
        tuple => { return 5; }, record => { return 6; }, nominal => { return 7; }, function => { return 8; }, array => { return 9; },
        packed => { return 23; },
        seq => { return 24; },
        ref => { return 12; },
        view => { return 13; }, link => { return 14; }, provider => { return 15; }, state_provider => { return 16; }, cell => { return 17; },
        domain => { return 25; },
    }
}
// Diagnostic spelling of each tag.
fn tagName(tag: Tag) -> Text {
    match tag {
        unit => { return "unit"; }, boolean => { return "boolean"; }, u32_ => { return "u32"; }, f32_ => { return "f32"; }, never => { return "never"; },
        u8_ => { return "u8"; },
        i32_ => { return "i32"; },
        u64_ => { return "u64"; },
        i64_ => { return "i64"; },
        f64_ => { return "f64"; },
        i8_ => { return "i8"; },
        u16_ => { return "u16"; },
        i16_ => { return "i16"; },
        tuple => { return "tuple"; }, record => { return "record"; }, nominal => { return "nominal"; }, function => { return "function"; }, array => { return "array"; },
        packed => { return "packed"; },
        seq => { return "seq"; },
        ref => { return "ref"; },
        view => { return "view"; }, link => { return "link"; }, provider => { return "provider"; }, state_provider => { return "state_provider"; }, cell => { return "cell"; },
        domain => { return "domain"; },
    }
}
// Domain flag bits stored in `Tag.domain` payload word 1.
// bits 0..3: mem_bytes (0, 1, 2, 4, 8)
let dom_flag_signed: u32       = 1 << 4;
let dom_flag_has_niche: u32    = 1 << 5;
let dom_flag_is_const: u32     = 1 << 6;
let dom_flag_nonzero: u32      = 1 << 7;
let dom_flag_nonneg: u32       = 1 << 8;
let dom_flag_no_min: u32       = 1 << 9;
// bits 10..11: niche_bytes encoding (1 => 1B, 2 => 2B, 3 => 4B)
let dom_flag_niche_signed: u32 = 1 << 12;
let dom_flag_has_bounds32: u32 = 1 << 13;
// Diagnostic spelling of a Core type tag.
fn coreTypeTagName(tag: TTag) -> Text {
    match tag {
        absent => { return "absent"; }, unit => { return "unit"; }, boolean => { return "boolean"; }, unsigned32 => { return "u32"; }, floating32 => { return "f32"; },
        unsigned8 => { return "u8"; },
        signed32 => { return "i32"; },
        unsigned64 => { return "u64"; },
        signed64 => { return "i64"; },
        floating64 => { return "f64"; },
        signed8 => { return "i8"; },
        unsigned16 => { return "u16"; },
        signed16 => { return "i16"; },
        never => { return "never"; }, variable => { return "variable"; }, function => { return "function"; }, product => { return "product"; }, record => { return "record"; },
        nominal => { return "nominal"; }, array => { return "array"; }, type_constructor => { return "type_constructor"; },
        provider => { return "provider"; }, state_provider => { return "state_provider"; }, projection => { return "projection"; },
        scoped => { return "scoped"; }, instance_selection => { return "instance_selection"; }, erased_proof => { return "erased_proof"; }, forall => { return "forall"; },
        existential => { return "existential"; }, bound => { return "bound"; }, rigid => { return "rigid"; }, usage => { return "usage"; }, instance_version => { return "instance_version"; },
        _ => { return "retired"; },
    }
}

// tuple/record: a = list start, b = count (records store name/type pairs in
// spelling order); nominal: a = list start ([unit, decl, arguments...]), b =
// argument count; function: a = parameter, b = result; containers: a = element.
struct Node { tag: Tag, a: u32 = 0, b: u32 = 0 }
struct Field { name: u32, ty: Ty }
let chunk_words: i64 = 65536;

struct VarKey { unit: u32 = 0, ty: TId = 0 }
// Bindings of Core type variables (by unit and type node) to concrete types.
// An environment is a persistent
// list in `Types.env_nodes`: binding prepends a node, so a copy of the header
// is a clone that later bindings to either copy do not disturb.
struct Env { head: u32 = 0, count: u32 = 0 }
struct EnvNode { unit: u32, ty: TId, value: Ty, next: u32 }

// The constructors of one concrete nominal type, in declaration order: `len`
// tags from `tags` in Types.variant_tags and payloads in Types.variant_payloads.
struct Variants { tags: u32 = 0, payloads: u32 = 0, len: u32 = 0 }
struct Span { start: u32 = 0, len: u32 = 0 }
struct Slot { present: bool = false, start: u32 = 0, len: u32 = 0 }
struct VariantSlot { present: bool = false, value: Variants = Variants {} }
// One field inside a `@[packed]` / `@[packed(U8|U16|U32|U64)]` bitfield nominal.
let bf_signed_ext: u8 = 1;
let bf_is_f32: u8     = 2;
let bf_is_f64: u8     = 4;
let bf_has_bias: u8   = 8;
let bf_is_const: u8   = 16;
let bf_wide_field: u8 = 32;
struct BitField {
    offset: u8 = 0,
    width: u8 = 0,
    flags: u8 = 0,
    bias_lo: u32 = 0,
    bias_hi: u32 = 0,
}

struct TypeMeta {
    key: Span = Span {},
    index_next: u32 = 0,
    layout: Slot = Slot {},
    reg_layout: Slot = Slot {},
    field_byte_offs: Slot = Slot {},
    field_word_offs: Slot = Slot {},
    packed_bit_slot: Slot = Slot {},
    recursive_: Slot = Slot {},
    variant_cache: VariantSlot = VariantSlot {},
    outlined_mask: u64 = 0,
    flat_bytes: u32 = 0xffffffff,
    block_bytes: u32 = 0xffffffff,
    niche_sentinel: u32 = 0,
    niche_word_idx: u32 = 0,
    boxed: u8 = 0,
    flat_align: u8 = 0,
    plain_mem: u8 = 0,
    holds_mem: u8 = 0,
    outlined_computed: u8 = 0,
    niche_null_idx: u8 = 0,
    niche_mem: u8 = 0,
    packed_carrier_bytes: u8 = 0,
    packed_total_bits: u8 = 0,
    packed_checked: u8 = 0,
    concrete_depth: u8 = 0,
    in_holds_mem: bool = false,
    in_mem_layout: bool = false,
    in_layout: bool = false,
}

root struct Types {
    units: const Module[:],
    nodes: Node[>..] = [],
    meta: TypeMeta[>..] = [],
    // Interned type lists. The array only grows, so a slice from `list`
    // stays valid while more types are interned.
    words: u32[>..] = [],
    encodings: u32[>..] = [],
    // Hash of an encoding to the newest type with that hash (id + 1), and
    // each type's next older one in `meta[id].index_next`.
    index: U64Map = U64Map {},
    // Field names: hash of a spelling to the newest name (id + 1).
    names: U64Map = U64Map {},
    name_next: u32[>..] = [],
    spelling_bytes: u8[>..] = [],
    spellings: Span[>..] = [],
    layout_words: ValType[>..] = [],
    field_byte_offs: u32[>..] = [],
    field_word_offs: u32[>..] = [],
    packed_bit_fields: BitField[>..] = [],
    // Direct `(record_ty, field_name) -> position` index for records with >= 12 fields.
    record_field_index: U64Map = U64Map {},
    variant_tags: u32[>..] = [],
    variant_payloads: Ty[>..] = [],
    // Lowered closed Core types; open ones depend on an environment.
    closed_base: u32[>..] = [],
    closed_len: u32[>..] = [],
    closed_vals: u32[>..] = [],
    // Per-unit closed/no-vars marker for matchInner/refine: 0 = unknown, 2 = proven no variables.
    no_vars_vals: u8[>..] = [],
    field_id_base: u32[>..] = [],
    field_id_len: u32[>..] = [],
    field_ids: u32[>..] = [],
    // Direct-mapped cache for fieldNameOf: key64(unit, symbol) -> field_id.
    fn_cache_keys: u64[4096] = [0; 4096],
    fn_cache_vals: u32[4096] = [0; 4096],
    nominal_positions: U64Map = U64Map {},
    // The Core type that last failed to lower, for diagnostics.
    has_failure: bool = false,
    failure: VarKey = VarKey {},
    holes: bool = false,
    // What an unbound variable lowers to while `holes` is set.
    hole_fill: Ty = never,
    failure_reason: Text = "",
    env_nodes: EnvNode[>..] = [],
    // Scratch shared by the recursive walks; grows only, top tracked by *_len.
    scratch: u32[>..] = [],
    scratch_len: i64 = 0,
    scratch_fields: Field[>..] = [],
    scratch_fields_len: i64 = 0,
    scratch_layout: ValType[>..] = [],
    scratch_layout_len: i64 = 0,
    has_seq_type: bool = false,
    contract_callbacks: bool = false,
}

fn pushScratch(self_: Types&, value: u32) {
    if self_.scratch_len < self_.scratch.len { self_.scratch[self_.scratch_len] = value; }
    else { self_.scratch.push(value); }
    self_.scratch_len += 1;
}
fn pushScratchField(self_: Types&, value: Field) {
    if self_.scratch_fields_len < self_.scratch_fields.len { self_.scratch_fields[self_.scratch_fields_len] = value; }
    else { self_.scratch_fields.push(value); }
    self_.scratch_fields_len += 1;
}
fn pushScratchLayout(self_: Types&, value: ValType) {
    if self_.scratch_layout_len < self_.scratch_layout.len { self_.scratch_layout[self_.scratch_layout_len] = value; }
    else { self_.scratch_layout.push(value); }
    self_.scratch_layout_len += 1;
}

fn key64(unit_id: u32, id: u32) -> u64 { let high: u64 = unit_id; return (high << 32) | id; }

fn isClosed(self_: const Types&, unit_id: u32, ty: TId) -> bool {
    return self_.closed_vals[(self_.closed_base[unit_id - 1] as i64) + (ty as i64)] != 0xffffffff;
}
fn isNoVars(self_: const Types&, unit_id: u32, ty: TId) -> bool {
    let idx = (self_.closed_base[unit_id - 1] as i64) + (ty as i64);
    return self_.closed_vals[idx] != 0xffffffff || self_.no_vars_vals[idx] == 2;
}

let fill_ffffffff: u32[1024] = [0xffffffff; 1024];
let fill_zeros_u8: u8[4096] = [0; 4096];
fn growFill(buf: u32[>..]&, count: i64) {
    var rem = count;
    while rem >= 1024 { buf.append(fill_ffffffff[..]); rem -= 1024; }
    if rem > 0 { buf.append(fill_ffffffff[..rem]); }
}
fn growZerosU8(buf: u8[>..]&, count: i64) {
    var rem = count;
    while rem >= 4096 { buf.append(fill_zeros_u8[..]); rem -= 4096; }
    if rem > 0 { buf.append(fill_zeros_u8[..rem]); }
}
// Function layout erases effects and parameter modes. Keep these in
// specialization keys only if a trait implementation can observe them.
recursive fn hasContractCallbacks(m: const Module&, ty: TId, depth: i64) -> bool {
    if depth >= 256 { return true; }
    if ty <= types::never { return false; }
    let n = m.types.node(ty);
    match n.tag {
        function => { return true; },
        array, usage, forall => { return hasContractCallbacks(m, n.a, depth + 1); },
        product => {
            for item in m.types.list(types::List { n.a, n.b }) {
                if hasContractCallbacks(m, item, depth + 1) { return true; }
            }
        },
        record => {
            for i in 0..n.b {
                if hasContractCallbacks(m, m.types.recordField(n, i).ty, depth + 1) { return true; }
            }
        },
        nominal, projection => {
            for item in m.types.nominalArguments(n) {
                if hasContractCallbacks(m, item, depth + 1) { return true; }
            }
        },
        _ => {},
    }
    return false;
}
fn initUnitTables(self_: Types&) {
    var total_types: i64 = 0;
    var total_fields: i64 = 0;
    for m in self_.units {
        for impl_ in m.implementations {
            if self_.contract_callbacks { break; }
            for arg in m.types.list(impl_.head) {
                if hasContractCallbacks(m, arg, 0) { self_.contract_callbacks = true; }
            }
        }
        self_.closed_base.push(total_types as u32);
        self_.closed_len.push(m.types.nodes.len as u32);
        total_types += m.types.nodes.len;
        self_.field_id_base.push(total_fields as u32);
        self_.field_id_len.push(m.field_names.len as u32);
        total_fields += m.field_names.len;
    }
    if self_.closed_vals.len < total_types { growFill(self_.closed_vals, total_types - self_.closed_vals.len); }
    if self_.no_vars_vals.len < total_types { growZerosU8(self_.no_vars_vals, total_types - self_.no_vars_vals.len); }
    if self_.field_ids.len < total_fields { growFill(self_.field_ids, total_fields - self_.field_ids.len); }
}

fn resetClosedUnit(self_: Types&, unit_id: u32) {
    let idx = (unit_id - 1) as i64;
    let need = self_.units[idx].types.nodes.len;
    if need <= (self_.closed_len[idx] as i64) {
        let base = self_.closed_base[idx] as i64;
        for at in base..base + need {
            self_.closed_vals[at] = 0xffffffff;
            self_.no_vars_vals[at] = 0;
        }
    } else {
        let base = self_.closed_vals.len as u32;
        self_.closed_base[idx] = base;
        self_.closed_len[idx] = need as u32;
        growFill(self_.closed_vals, need);
        growZerosU8(self_.no_vars_vals, need);
    }
    let fneed = self_.units[idx].field_names.len;
    if fneed <= (self_.field_id_len[idx] as i64) {
        let fbase = self_.field_id_base[idx] as i64;
        for at in fbase..fbase + fneed { self_.field_ids[at] = 0xffffffff; }
    } else {
        let fbase = self_.field_ids.len as u32;
        self_.field_id_base[idx] = fbase;
        self_.field_id_len[idx] = fneed as u32;
        growFill(self_.field_ids, fneed);
    }
    for ci in 0..4096 { self_.fn_cache_keys[ci] = 0; }
}


fn init(self_: Types&) {
    // Pre-seed canonical layout patterns:
    // [0..1] = [VT_i32] (boxed ptr, boolean, u32_, cell)
    // [1..2] = [VT_f32] (f32_)
    // [2..6] = [VT_i32 x 4] ([2..4] fn/provider/array, [2..5] ref/link, [2..6] view)
    self_.layout_words.push(wasm::VT_i32);
    self_.layout_words.push(wasm::VT_f32);
    self_.layout_words.push(wasm::VT_i32);
    self_.layout_words.push(wasm::VT_i32);
    self_.layout_words.push(wasm::VT_i32);
    self_.layout_words.push(wasm::VT_i32);
    // [6..7] = [VT_i64], [7..8] = [VT_f64]
    self_.layout_words.push(wasm::VT_i64);
    self_.layout_words.push(wasm::VT_f64);
    // Environment node 0 ends every list.
    self_.env_nodes.push(EnvNode { 0, 0, 0, 0 });
    initUnitTables(self_);
    for tag in [Tag.unit, Tag.boolean, Tag.u32_, Tag.f32_, Tag.u8_, Tag.i32_, Tag.u64_, Tag.i64_, Tag.f64_, Tag.i8_, Tag.u16_, Tag.i16_, Tag.never] {
        let id, error = intern(self_, tag, []);
        assert(error == Error.none);
    }
}
fn node(self_: const Types&, ty: Ty) -> Node { return self_.nodes[ty]; }
fn list(self_: const Types&, start: u32, len: u32) -> const u32[:] {
    if len == 0 { return self_.words[0..0]; }
    return self_.words[start..start + len];
}
fn storeList(self_: Types&, payload: const u32[:]) -> u32, Error {
    if payload.len == 0 { return 0, Error.none; }
    if payload.len > chunk_words { return 0, Error.unsupported; }
    let start = self_.words.len as u32;
    self_.words.append(payload);
    return start, Error.none;
}
fn tupleItems(self_: const Types&, ty: Ty) -> const Ty[:] {
    let n = self_.node(ty);
    assert(n.tag == Tag.tuple);
    return self_.list(n.a, n.b);
}
fn recordField(self_: const Types&, ty: Ty, index: i64) -> Field {
    let n = self_.node(ty);
    assert(n.tag == Tag.record);
    let pair = self_.list(n.a + (index * 2) as u32, 2);
    return Field { pair[0], pair[1] };
}
fn nominalIdentity(self_: const Types&, ty: Ty) -> types::NominalIdentity {
    let n = self_.node(ty);
    assert(n.tag == Tag.nominal);
    let pair = self_.list(n.a, 2);
    return types::NominalIdentity { pair[0], pair[1] };
}
fn nominalArguments(self_: const Types&, ty: Ty) -> const Ty[:] {
    let n = self_.node(ty);
    assert(n.tag == Tag.nominal);
    return self_.list(n.a + 2, n.b);
}
// Units are numbered from one in compilation order.
fn module(self_: const Types&, unit_id: u32) -> const Module? {
    if unit_id == 0 || unit_id > self_.units.len { return null; }
    return self_.units[unit_id - 1];
}

// --- Environments -------------------------------------------------------

fn envGet(self_: const Types&, env: Env, unit_id: u32, ty: TId) -> Ty, bool {
    var at = env.head;
    while at != 0 {
        let entry = self_.env_nodes[at];
        if entry.ty == ty && entry.unit == unit_id { return entry.value, true; }
        at = entry.next;
    }
    return 0, false;
}
// Insert only if absent. Returns true when a new binding was added.
fn envBind(self_: Types&, env: Env&, unit_id: u32, ty: TId, value: Ty) -> bool {
    let found, present = envGet(self_, env, unit_id, ty);
    if present { return false; }
    self_.env_nodes.push(EnvNode { unit_id, ty, value, env.head });
    env.head = (self_.env_nodes.len - 1) as u32;
    env.count += 1;
    return true;
}
// Insert or replace an existing binding.
fn envPut(self_: Types&, env: Env&, unit_id: u32, ty: TId, value: Ty) {
    let found, present = envGet(self_, env, unit_id, ty);
    if present && found == value { return; }
    self_.env_nodes.push(EnvNode { unit_id, ty, value, env.head });
    env.head = (self_.env_nodes.len - 1) as u32;
    if !present { env.count += 1; }
}

// --- Interning ----------------------------------------------------------

inline fn hashEncoding(tag: u32, payload: const u32[:]) -> u64 {
    var h: u64 = ((tag as u64) + 1) * 0x9e3779b97f4a7c15;
    for word in payload {
        h = (h ^ ((word as u64) + 0x9e3779b97f4a7c15)) * 0xbf58476d1ce4e5b9;
    }
    return h ^ (h >> 31);
}
inline fn sameEncoding(self_: const Types&, id: Ty, tag: u32, payload: const u32[:]) -> bool {
    let span = self_.meta[id].key;
    if span.len != payload.len + 1 { return false; }
    let base = span.start as i64;
    if self_.encodings[base] != tag { return false; }
    for word, at in payload { if self_.encodings[base + 1 + at] != word { return false; } }
    return true;
}
fn intern(self_: Types&, tag: Tag, payload: const u32[:]) -> Ty, Error {
    let code = tagCode(tag);
    let hashed = hashEncoding(code, payload);
    let head, known = self_.index.get(hashed);
    var at = head;
    while at != 0 {
        if sameEncoding(self_, at - 1, code, payload) { return at - 1, Error.none; }
        at = self_.meta[at - 1].index_next;
    }
    var arity: i64 = -1;
    var listed = false;
    match tag {
        function => { if payload.len < 2 { return 0, Error.unsupported; } arity = payload.len; },
        seq => { arity = 1; self_.has_seq_type = true; },
        // Retain the immutable backing of *#[T] in specialization keys.
        // Its layout and element type are identical to #[T].
        array, view => { arity = if payload.len == 2 && payload[1] != 0 { 2 } else { 1 }; },
        packed, ref, link, provider, cell => { arity = 1; },
        state_provider => { arity = 3; listed = true; },
        nominal => { if payload.len < 2 { return 0, Error.unsupported; } listed = true; },
        tuple, record, domain => { listed = true; },
        _ => {},
    }
    if arity >= 0 && payload.len != arity { return 0, Error.unsupported; }
    var start: u32 = 0;
    if listed {
        let stored, error = storeList(self_, payload);
        if isErr(error) { return 0, error; }
        start = stored;
    }
    // A function key starts with its parameter and result. Any remaining
    // words discriminate implementations without changing the layout.
    var first: u32 = 0;
    if arity >= 0 { first = payload[0]; }
    var value = Node { tag: tag };
    match tag {
        unit, boolean, u32_, f32_, u8_, i32_, u64_, i64_, f64_, i8_, u16_, i16_, never => {},
        tuple, state_provider, domain => { value = Node { tag, start, payload.len as u32 }; },
        record => { value = Node { tag, start, (payload.len / 2) as u32 }; },
        nominal => { value = Node { tag, start, (payload.len - 2) as u32 }; },
        function => { value = Node { tag, first, payload[1] }; },
        array, view => { value = Node { tag, first, if payload.len >= 2 { payload[1] } else { 0 } }; },
        packed, seq, ref, link, provider, cell => { value = Node { tag, first, 0 }; },
    }
    var cdepth: u8 = 0;
    match tag {
        never => { cdepth = 255; },
        unit, boolean, u32_, f32_, u8_, i32_, u64_, i64_, f64_, i8_, u16_, i16_, domain => { cdepth = 0; },
        function => {
            var md = self_.meta[payload[0]].concrete_depth;
            let d1 = self_.meta[payload[1]].concrete_depth;
            if d1 > md { md = d1; }
            if md == 255 { cdepth = 255; } else if md >= 65 { cdepth = 65; } else { cdepth = md + 1; }
        },
        array, packed, seq, ref, view, link, provider, cell => {
            let md = self_.meta[payload[0]].concrete_depth;
            if md == 255 { cdepth = 255; } else if md >= 65 { cdepth = 65; } else { cdepth = md + 1; }
        },
        tuple, state_provider => {
            if payload.len > 0 {
                var md: u8 = 0;
                for child in payload {
                    let d = self_.meta[child].concrete_depth;
                    if d > md { md = d; }
                }
                if md == 255 { cdepth = 255; } else if md >= 65 { cdepth = 65; } else { cdepth = md + 1; }
            }
        },
        record => {
            if payload.len > 0 {
                var md: u8 = 0;
                for idx in 0..(payload.len / 2) {
                    let d = self_.meta[payload[idx * 2 + 1]].concrete_depth;
                    if d > md { md = d; }
                }
                if md == 255 { cdepth = 255; } else if md >= 65 { cdepth = 65; } else { cdepth = md + 1; }
            }
        },
        nominal => {
            if payload.len > 2 {
                var md: u8 = 0;
                for idx in 2..payload.len {
                    let d = self_.meta[payload[idx]].concrete_depth;
                    if d > md { md = d; }
                }
                if md == 255 { cdepth = 255; } else if md >= 65 { cdepth = 65; } else { cdepth = md + 1; }
            }
        },
    }
    var init_flat = Slot {};
    var init_reg = Slot {};
    var init_boxed: u8 = 0;
    var init_fbytes: u32 = 0xffffffff;
    var init_falign: u8 = 0;
    var init_plain: u8 = 0;
    var init_bbytes: u32 = 0xffffffff;
    var init_hmem: u8 = 0;
    match tag {
        unit, never => { init_flat = Slot { true, 0, 0 }; init_reg = init_flat; init_boxed = 1; init_fbytes = 0; init_falign = 1; init_plain = 2; init_bbytes = 0; init_hmem = 1; },
        boolean, u8_, i8_ => { init_flat = Slot { true, 0, 1 }; init_reg = init_flat; init_boxed = 1; init_fbytes = 1; init_falign = 1; init_plain = 1; init_bbytes = 1; init_hmem = 1; },
        u16_, i16_ => { init_flat = Slot { true, 0, 1 }; init_reg = init_flat; init_boxed = 1; init_fbytes = 2; init_falign = 2; init_plain = 1; init_bbytes = 2; init_hmem = 1; },
        u32_, i32_ => { init_flat = Slot { true, 0, 1 }; init_reg = init_flat; init_boxed = 1; init_fbytes = 4; init_falign = 4; init_plain = 2; init_bbytes = 4; init_hmem = 1; },
        cell => { init_flat = Slot { true, 0, 1 }; init_reg = init_flat; init_boxed = 1; init_fbytes = 4; init_falign = 4; init_plain = 2; init_bbytes = 4; init_hmem = 2; },
        u64_, i64_ => { init_flat = Slot { true, 6, 1 }; init_reg = init_flat; init_boxed = 1; init_fbytes = 8; init_falign = 8; init_plain = 2; init_bbytes = 8; init_hmem = 1; },
        f64_ => { init_flat = Slot { true, 7, 1 }; init_reg = init_flat; init_boxed = 1; init_fbytes = 8; init_falign = 8; init_plain = 2; init_bbytes = 8; init_hmem = 1; },
        f32_ => { init_flat = Slot { true, 1, 1 }; init_reg = init_flat; init_boxed = 1; init_fbytes = 4; init_falign = 4; init_plain = 2; init_bbytes = 4; init_hmem = 1; },
        function, provider, array, packed, seq => { init_flat = Slot { true, 2, 2 }; init_reg = init_flat; init_boxed = 1; init_fbytes = 8; init_falign = 4; init_plain = 2; init_bbytes = 8; init_hmem = 2; },
        ref, link => { init_flat = Slot { true, 2, 3 }; init_reg = init_flat; init_boxed = 1; init_fbytes = 12; init_falign = 4; init_plain = 2; init_bbytes = 12; init_hmem = 2; },
        view => { init_flat = Slot { true, 2, 4 }; init_reg = init_flat; init_boxed = 1; init_fbytes = 16; init_falign = 4; init_plain = 2; init_bbytes = 16; init_hmem = 2; },
        domain => {
            let carrier = payload[0];
            let flags = payload[1];
            let mbytes = flags & 15;
            let wide = carrier == u64_ || carrier == i64_;
            let cbytes: u32 = if wide { 8 } else if carrier == u8_ || carrier == i8_ { 1 } else if carrier == u16_ || carrier == i16_ { 2 } else { 4 };
            init_flat = if wide { Slot { true, 6, 1 } } else { Slot { true, 0, 1 } };
            init_reg = init_flat;
            init_boxed = 1;
            init_fbytes = mbytes;
            init_bbytes = mbytes;
            init_falign = if mbytes == 0 { 1 } else if mbytes >= 8 { 8 } else if mbytes >= 4 { 4 } else { mbytes as u8 };
            init_plain = if mbytes == cbytes && cbytes >= 4 { 2 } else { 1 };
            init_hmem = 1;
        },
        _ => {},
    }
    let id = self_.nodes.len as Ty;
    let span = Span { self_.encodings.len as u32, (payload.len + 1) as u32 };
    self_.encodings.push(code);
    self_.encodings.append(payload);
    self_.nodes.push(value);
    self_.meta.push(TypeMeta {
        key: span,
        index_next: head,
        layout: init_flat,
        reg_layout: init_reg,
        flat_bytes: init_fbytes,
        block_bytes: init_bbytes,
        boxed: init_boxed,
        flat_align: init_falign,
        plain_mem: init_plain,
        holds_mem: init_hmem,
        concrete_depth: cdepth,
    });
    self_.index.put(hashed, id + 1);
    if tag == Tag.record && payload.len >= 24 {
        for idx in 0..(payload.len / 2) {
            self_.record_field_index.put(key64(id, payload[idx * 2]), idx as u32);
        }
    }
    return id, Error.none;
}
fn carrier(self_: const Types&, ty: Ty) -> Ty {
    let n = self_.node(ty);
    if n.tag == Tag.domain { return self_.words[n.a]; }
    return ty;
}
fn carrierTag(self_: const Types&, ty: Ty) -> Tag {
    return self_.node(carrier(self_, ty)).tag;
}
fn isDomain(self_: const Types&, ty: Ty) -> bool {
    return self_.node(ty).tag == Tag.domain;
}
fn domainFlags(self_: const Types&, ty: Ty) -> u32 {
    return self_.words[self_.node(ty).a + 1];
}
fn domainMemBytes(self_: const Types&, ty: Ty) -> u32 {
    return domainFlags(self_, ty) & 15;
}
fn domainMemSigned(self_: const Types&, ty: Ty) -> bool {
    return (domainFlags(self_, ty) & dom_flag_signed) != 0;
}
fn domainIsConst(self_: const Types&, ty: Ty) -> bool, u32, u32 {
    let n = self_.node(ty);
    if n.tag != Tag.domain { return false, 0, 0; }
    if (self_.words[n.a + 1] & dom_flag_is_const) == 0 { return false, 0, 0; }
    return true, self_.words[n.a + 3], self_.words[n.a + 4];
}
fn domainNonZero(self_: const Types&, ty: Ty) -> bool {
    let n = self_.node(ty);
    return n.tag == Tag.domain && (self_.words[n.a + 1] & dom_flag_nonzero) != 0;
}
fn domainNonNeg(self_: const Types&, ty: Ty) -> bool {
    let n = self_.node(ty);
    return n.tag == Tag.domain && (self_.words[n.a + 1] & dom_flag_nonneg) != 0;
}
fn domainNoMin(self_: const Types&, ty: Ty) -> bool {
    let n = self_.node(ty);
    return n.tag == Tag.domain && (self_.words[n.a + 1] & dom_flag_no_min) != 0;
}
fn domainBounds32(self_: const Types&, ty: Ty) -> bool, u32, u32, bool {
    let n = self_.node(ty);
    if n.tag != Tag.domain { return false, 0, 0, false; }
    let flags = self_.words[n.a + 1];
    if (flags & dom_flag_has_bounds32) == 0 { return false, 0, 0, false; }
    let car = self_.words[n.a];
    let is_signed = (car == i32_ || car == i16_ || car == i8_) && (flags & dom_flag_nonneg) == 0;
    return true, self_.words[n.a + 5], self_.words[n.a + 6], is_signed;
}
fn scalarNicheInfo(self_: const Types&, ty: Ty) -> bool, u32, u32, bool {
    if ty == boolean { return true, 2, 1, false; }
    let n = self_.node(ty);
    if n.tag == Tag.domain {
        let flags = self_.words[n.a + 1];
        if (flags & dom_flag_has_niche) == 0 { return false, 0, 0, false; }
        let nenc = (flags >> 10) & 3;
        let nbytes: u32 = if nenc == 1 { 1 } else if nenc == 2 { 2 } else { 4 };
        let nsigned = (flags & dom_flag_niche_signed) != 0;
        return true, self_.words[n.a + 2], nbytes, nsigned;
    }
    if n.tag == Tag.nominal && self_.meta[ty].packed_checked == 2 {
        let cb = self_.meta[ty].packed_carrier_bytes as u32;
        let tb = self_.meta[ty].packed_total_bits as u32;
        if cb > 0 && cb <= 4 && tb < cb * 8 {
            let sent: u32 = if cb == 1 { 0xff } else if cb == 2 { 0xffff } else { 0xffffffff };
            return true, sent, cb, false;
        }
    }
    if n.tag == Tag.nominal && self_.meta[ty].outlined_computed == 3 {
        // Nested scalar niche: collect used sentinels along the chain down to the leaf domain/bool.
        var used: u32[8] = [0; 8];
        var used_n: i64 = 0;
        var cur: Ty = ty;
        let nmem = self_.meta[ty].niche_mem;
        let nb = (nmem & 7) as u32;
        let ns = (nmem & 8) != 0;
        while self_.node(cur).tag == Tag.nominal && self_.meta[cur].outlined_computed == 3 {
            if used_n >= 8 { return false, 0, 0, false; }
            used[used_n] = self_.meta[cur].niche_sentinel;
            used_n += 1;
            let cases = self_.meta[cur].variant_cache.value;
            let some_i = 1 - (self_.meta[cur].niche_null_idx as i64);
            cur = self_.variant_payloads[cases.payloads + some_i];
        }
        var leaf_lo: i64 = 0;
        var leaf_hi: i64 = 0;
        var is_bool_leaf = false;
        if cur == boolean {
            leaf_lo = 0; leaf_hi = 1; is_bool_leaf = true;
        } else {
            let ok, lo32, hi32, is_s = domainBounds32(self_, cur);
            if !ok { return false, 0, 0, false; }
            if is_s { leaf_lo = (lo32 as! i32) as i64; leaf_hi = (hi32 as! i32) as i64; }
            else { leaf_lo = lo32 as i64; leaf_hi = hi32 as i64; }
        }
        var cands: i64[12] = [0; 12];
        var cand_n: i64 = 0;
        if !ns {
            if is_bool_leaf && nb == 1 {
                for k in 0..10 { cands[k] = 2 + k; }
                cand_n = 10;
            } else if nb == 1 {
                for k in 0..10 { cands[k] = 255 - k; }
                cand_n = 10;
            } else if nb == 2 {
                for k in 0..10 { cands[k] = 65535 - k; }
                cand_n = 10;
            } else {
                for k in 0..10 { cands[k] = 0xffffffff - k; }
                cand_n = 10;
            }
        } else {
            if nb == 1 {
                for k in 0..6 { cands[k] = -128 + k; }
                for k in 0..6 { cands[6 + k] = 127 - k; }
                cand_n = 12;
            } else if nb == 2 {
                for k in 0..6 { cands[k] = -32768 + k; }
                for k in 0..6 { cands[6 + k] = 32767 - k; }
                cand_n = 12;
            } else {
                for k in 0..6 { cands[k] = -2147483648 + k; }
                for k in 0..6 { cands[6 + k] = 2147483647 - k; }
                cand_n = 12;
            }
        }
        for ci in 0..cand_n {
            let cv = cands[ci];
            if cv >= leaf_lo && cv <= leaf_hi { continue; }
            let cv_u32 = cv as! u32;
            var taken = false;
            for ui in 0..used_n {
                if used[ui] == cv_u32 { taken = true; break; }
            }
            if !taken {
                return true, cv_u32, nb, ns;
            }
        }
    }
    return false, 0, 0, false;
}
fn packContainerMeta(min_len: u32, exact: bool, frozen: bool) -> u32 {
    let clamped = if min_len > 0x3fffffff { 0x3fffffff } else { min_len };
    return (clamped << 2) | (if exact { 2 as u32 } else { 0 as u32 }) | (if frozen { 1 as u32 } else { 0 as u32 });
}
fn arrayFrozen(self_: const Types&, ty: Ty) -> bool {
    let n = self_.nodes[ty];
    return n.tag == Tag.array && (n.b & 1) != 0;
}
fn containerMinLen(self_: const Types&, ty: Ty) -> u32 {
    let n = self_.nodes[ty];
    if n.tag == Tag.array || n.tag == Tag.view { return n.b >> 2; }
    return 0;
}
fn coreLengthLiteral(m: const Module&, len_ty: TId) -> u32, bool {
    if len_ty == 0 { return 0, false; }
    let ln = m.types.node(m.types.head(len_ty, 0));
    if ln.tag == types::Tag.nominal && storage::isLengthLiteral(ln.a, ln.b) {
        return storage::lengthLiteralValue(ln.b), true;
    }
    return 0, false;
}
recursive fn sameImplType(self_: const Types&, a: Ty, b: Ty) -> bool {
    if a == b || carrier(self_, a) == carrier(self_, b) { return true; }
    let sa = self_.nodes[a];
    let sb = self_.nodes[b];
    // Shared/sized arrays and views share element-preserving read-only implementations.
    if sa.tag == Tag.array && sb.tag == Tag.array { return sameImplType(self_, sa.a, sb.a); }
    if sa.tag == Tag.view && sb.tag == Tag.view { return sameImplType(self_, sa.a, sb.a); }
    if sa.tag == Tag.tuple && sb.tag == Tag.tuple && sa.b == sb.b {
        for i in 0..sa.b {
            if !sameImplType(self_, self_.words[sa.a + i], self_.words[sb.a + i]) { return false; }
        }
        return true;
    }
    return false;
}
fn lowerIntDomain(self_: Types&, m: const Module&, ty: TId, carrier_ty: Ty) -> Ty, Error {
    if carrier_ty != u8_ && carrier_ty != i8_ && carrier_ty != u16_ && carrier_ty != i16_ && carrier_ty != u32_ && carrier_ty != i32_ && carrier_ty != u64_ && carrier_ty != i64_ {
        return carrier_ty, Error.none;
    }
    var segs: storage::IntSeg[16] = [storage::IntSeg { 0, 0 }; 16];
    let ok, _, seg_n, signed = storage::readIntDomain(m.types, ty, segs[..]);
    if !ok || seg_n == 0 { return carrier_ty, Error.none; }
    let lo = segs[0].lo;
    let hi = segs[seg_n - 1].hi;
    let is_const = seg_n == 1 && lo == hi;
    let lo_s = lo as! i64;
    let hi_s = hi as! i64;
    let nonneg = signed && lo_s >= 0;
    let nonzero = !storage::intDomainContains(m.types, ty, 0, false);
    let no_min = signed && ((carrier_ty == i8_ && lo_s > -128) || (carrier_ty == i16_ && lo_s > -32768) || (carrier_ty == i32_ && lo_s > -2147483648) || (carrier_ty == i64_ && lo != 0x8000000000000000));
    var mem_bytes: u32 = if carrier_ty == u64_ || carrier_ty == i64_ { 8 } else if carrier_ty == u8_ || carrier_ty == i8_ { 1 } else if carrier_ty == u16_ || carrier_ty == i16_ { 2 } else { 4 };
    var mem_signed = false;
    if is_const {
        mem_bytes = 0;
        mem_signed = false;
    } else if !signed || nonneg {
        if hi <= 255 { mem_bytes = 1; }
        else if hi <= 65535 { mem_bytes = 2; }
        else if hi <= 0xffffffff { mem_bytes = 4; }
        else { mem_bytes = 8; }
        mem_signed = false;
    } else {
        if lo_s >= -128 && hi_s <= 127 { mem_bytes = 1; }
        else if lo_s >= -32768 && hi_s <= 32767 { mem_bytes = 2; }
        else if lo_s >= -2147483648 && hi_s <= 2147483647 { mem_bytes = 4; }
        else { mem_bytes = 8; }
        mem_signed = true;
    }
    var has_niche = false;
    var sentinel: u32 = 0;
    var nenc: u32 = 0;
    var nsigned = false;
    if carrier_ty == u8_ || carrier_ty == i8_ || carrier_ty == u16_ || carrier_ty == i16_ || carrier_ty == u32_ || carrier_ty == i32_ {
        if !signed || nonneg {
            if hi <= 255 {
                if !storage::intDomainContains(m.types, ty, 255, false) {
                    has_niche = true; sentinel = 255; nenc = 1; nsigned = false;
                } else if !storage::intDomainContains(m.types, ty, 0, false) {
                    has_niche = true; sentinel = 0; nenc = 1; nsigned = false;
                } else {
                    var cand: u64 = 254;
                    while cand >= 1 {
                        if !storage::intDomainContains(m.types, ty, cand, false) {
                            has_niche = true; sentinel = cand as! u32; nenc = 1; nsigned = false;
                            break;
                        }
                        cand -= 1;
                    }
                }
            }
            if !has_niche && hi <= 65535 {
                if hi < 65535 {
                    has_niche = true; sentinel = 65535; nenc = 2; nsigned = false;
                } else if lo > 0 {
                    has_niche = true; sentinel = 0; nenc = 2; nsigned = false;
                }
            }
            if !has_niche && carrier_ty != u8_ && carrier_ty != i8_ {
                if hi < 0xffffffff {
                    has_niche = true; sentinel = 0xffffffff; nenc = 3; nsigned = false;
                } else if lo > 0 {
                    has_niche = true; sentinel = 0; nenc = 3; nsigned = false;
                }
            }
        } else {
            if lo_s >= -128 && hi_s <= 127 {
                if lo_s > -128 {
                    has_niche = true; sentinel = 0xffffff80; nenc = 1; nsigned = true;
                } else if hi_s < 127 {
                    has_niche = true; sentinel = 127; nenc = 1; nsigned = true;
                }
            }
            if !has_niche && lo_s >= -32768 && hi_s <= 32767 {
                if lo_s > -32768 {
                    has_niche = true; sentinel = 0xffff8000; nenc = 2; nsigned = true;
                } else if hi_s < 32767 {
                    has_niche = true; sentinel = 32767; nenc = 2; nsigned = true;
                }
            }
            if !has_niche {
                if lo_s > -2147483648 {
                    has_niche = true; sentinel = 0x80000000; nenc = 3; nsigned = true;
                } else if hi_s < 0x7fffffff {
                    has_niche = true; sentinel = 0x7fffffff; nenc = 3; nsigned = true;
                }
            }
        }
    }
    var flags: u32 = mem_bytes;
    if mem_signed { flags |= dom_flag_signed; }
    if has_niche { flags |= dom_flag_has_niche | (nenc << 10); }
    if nsigned { flags |= dom_flag_niche_signed; }
    if is_const { flags |= dom_flag_is_const; }
    if nonzero { flags |= dom_flag_nonzero; }
    if nonneg { flags |= dom_flag_nonneg; }
    if no_min { flags |= dom_flag_no_min; }
    let has_b32 = carrier_ty == u8_ || carrier_ty == i8_ || carrier_ty == u16_ || carrier_ty == i16_ || carrier_ty == u32_ || carrier_ty == i32_;
    if has_b32 { flags |= dom_flag_has_bounds32; }
    let clo: u32 = if is_const { lo as! u32 } else { 0 };
    let chi: u32 = if is_const { (lo >> 32) as! u32 } else { 0 };
    let lo32: u32 = if has_b32 { lo as! u32 } else { 0 };
    let hi32: u32 = if has_b32 { hi as! u32 } else { 0 };
    return intern(self_, Tag.domain, [carrier_ty, flags, sentinel, clo, chi, lo32, hi32]);
}
fn lowerStrDomain(self_: Types&, m: const Module&, ty: TId) -> Ty, Error {
    let rec_id = storage::strDomainRecord(m.types, ty);
    if rec_id == 0 { return u32_, Error.none; }
    let count = m.types.node(rec_id).b;
    let is_const = count == 1;
    let mem_bytes: u32 = if is_const { 0 } else if count <= 256 { 1 } else if count <= 65536 { 2 } else { 4 };
    var has_niche = false;
    var sentinel: u32 = 0;
    var nenc: u32 = 0;
    if count <= 255 {
        has_niche = true; sentinel = 255; nenc = 1;
    } else if count <= 65535 {
        has_niche = true; sentinel = 65535; nenc = 2;
    } else if count < 0xffffffff {
        has_niche = true; sentinel = 0xffffffff; nenc = 3;
    }
    var flags: u32 = mem_bytes | dom_flag_has_bounds32;
    if has_niche { flags |= dom_flag_has_niche | (nenc << 10); }
    if is_const { flags |= dom_flag_is_const; }
    let hi32: u32 = if count > 0 { count - 1 } else { 0 };
    return intern(self_, Tag.domain, [u32_, flags, sentinel, 0, 0, 0, hi32]);
}
fn function(self_: Types&, parameter: Ty, result: Ty) -> Ty, Error { return intern(self_, Tag.function, [parameter, result]); }
fn cell(self_: Types&, element: Ty) -> Ty, Error { return intern(self_, Tag.cell, [element]); }
fn tuple(self_: Types&, items: const Ty[:]) -> Ty, Error {
    if items.len == 0 { return unit, Error.none; }
    return intern(self_, Tag.tuple, items);
}
fn spelling(self_: const Types&, name: u32) -> Text {
    let span = self_.spellings[name];
    return self_.spelling_bytes[span.start..span.start + span.len];
}
inline fn lessText(left: Text, right: Text) -> bool {
    let shared = min(left.len, right.len);
    if shared != 0 && left[0] != right[0] { return left[0] < right[0]; }
    for at in 1..shared { if left[at] != right[at] { return left[at] < right[at]; } }
    return left.len < right.len;
}
// Field order is the UTF-8 spelling order, independent of source order.
// `fields` is sorted in place.
fn record(self_: Types&, fields: Field[:]) -> Ty, Error {
    if fields.len > 1 {
        var sorted = true;
        var prev = self_.spelling(fields[0].name);
        for at in 1..fields.len {
            let cur = self_.spelling(fields[at].name);
            if lessText(cur, prev) { sorted = false; break; }
            prev = cur;
        }
        if !sorted {
            for at in 1..fields.len {
                let moved = fields[at];
                let moved_text = self_.spelling(moved.name);
                var slot = at;
                while slot > 0 && lessText(moved_text, self_.spelling(fields[slot - 1].name)) {
                    fields[slot] = fields[slot - 1];
                    slot -= 1;
                }
                fields[slot] = moved;
            }
        }
    }
    let mark = self_.scratch_len;
    for field in fields { self_.pushScratch(field.name); self_.pushScratch(field.ty); }
    let id, error = intern(self_, Tag.record, self_.scratch[mark..self_.scratch_len]);
    self_.scratch_len = mark;
    return id, error;
}
fn findName(self_: const Types&, text: Text) -> u32, bool {
    let first, known = self_.names.get(::hash(text));
    var at = first;
    while at != 0 {
        if self_.spelling(at - 1) == text { return at - 1, true; }
        at = self_.name_next[at - 1];
    }
    return 0, false;
}
fn fieldName(self_: Types&, text: Text) -> u32 {
    let found, present = findName(self_, text);
    if present { return found; }
    let hashed = ::hash(text);
    let head, known = self_.names.get(hashed);
    let id = self_.spellings.len as u32;
    self_.spellings.push(Span { self_.spelling_bytes.len as u32, text.len as u32 });
    self_.spelling_bytes.append(text);
    self_.name_next.push(head);
    self_.names.put(hashed, id + 1);
    return id;
}
fn fieldNameOf(self_: Types&, m: const Module&, symbol: u32, intern_missing: bool) -> u32, bool {
    let fkey = key64(m.unit, symbol);
    let fslot = (((m.unit * 2654435761) ^ (symbol * 2246822507)) & 4095) as i64;
    if self_.fn_cache_keys[fslot] == fkey { return self_.fn_cache_vals[fslot], true; }
    var low: i64 = 0;
    var high = m.field_names.len;
    while low < high {
        let middle = low + (high - low) / 2;
        let value = m.field_names[middle];
        if value.symbol < symbol { low = middle + 1; }
        else if value.symbol > symbol { high = middle; }
        else {
            let slot = (self_.field_id_base[m.unit - 1] as i64) + middle;
            let cached = self_.field_ids[slot];
            if cached != 0xffffffff {
                self_.fn_cache_keys[fslot] = fkey;
                self_.fn_cache_vals[fslot] = cached;
                return cached, true;
            }
            let text = m.name(value.spelling);
            if intern_missing {
                let id = fieldName(self_, text);
                self_.field_ids[slot] = id;
                self_.fn_cache_keys[fslot] = fkey;
                self_.fn_cache_vals[fslot] = id;
                return id, true;
            }
            let id, known = findName(self_, text);
            if known {
                self_.field_ids[slot] = id;
                self_.fn_cache_keys[fslot] = fkey;
                self_.fn_cache_vals[fslot] = id;
                return id, true;
            }
            return 0, false;
        }
    }
    return 0, false;
}
fn findField(self_: const Types&, ty: Ty, name: u32) -> i64 {
    let n = self_.node(ty);
    if n.tag != Tag.record { return -1; }
    if n.b >= 12 {
        let pos, ok = self_.record_field_index.get(key64(ty, name));
        if ok { return pos as i64; }
        return -1;
    }
    var at = n.a as i64;
    for index in 0..(n.b as i64) {
        if self_.words[at] == name { return index; }
        at += 2;
    }
    return -1;
}

fn fail(self_: Types&, m: const Module&, ty: TId, reason: Text) -> Error {
    self_.has_failure = true;
    self_.failure = VarKey { m.unit, ty };
    self_.failure_reason = reason;
    return Error.unsupported;
}

// --- Lowering Core types ------------------------------------------------

// Lowers a Core type under `env`, which binds the type variables of the
// instance being compiled.
fn lower(self_: Types&, m: const Module&, ty: TId, env: Env) -> Ty, Error {
    var open = false;
    return lowerInner(self_, m, ty, env, open, 0);
}
// Like lower, but unbound variables become `never` holes, which `match_`
// skips: an expected type known only in part.
fn lowerHoles(self_: Types&, m: const Module&, ty: TId, env: Env) -> Ty, Error { return lowerFilled(self_, m, ty, env, never); }
// Like lowerHoles, with `fill` in place of each unbound variable.
fn lowerFilled(self_: Types&, m: const Module&, ty: TId, env: Env, fill: Ty) -> Ty, Error {
    self_.holes = true;
    self_.hole_fill = fill;
    var open = false;
    let result, error = lowerInner(self_, m, ty, env, open, 0);
    self_.holes = false;
    self_.hole_fill = never;
    return result, error;
}
recursive fn lowerTupleFields(self_: Types&, m: const Module&, ty: TId, n: types::Node, env: Env, open: bool&, depth: i64) -> Ty, Error {
    let arguments = m.types.nominalArguments(n);
    if arguments.len != 3 { return 0, fail(self_, m, ty, "tuple fields projection arity"); }
    let source, error = lowerInner(self_, m, arguments[0], env, open, depth);
    if error != Error.none || source == unit { return source, error; }
    if self_.node(source).tag != Tag.tuple { return 0, fail(self_, m, ty, "tuple fields projection expects a tuple"); }
    let mapper = m.types.node(arguments[1]);
    if mapper.tag != types::Tag.function { return 0, fail(self_, m, ty, "tuple fields projection mapper"); }
    let mark = self_.scratch_len;
    for field in self_.tupleItems(source) {
        var field_env = env;
        match_(self_, m, mapper.a, field, field_env);
        let actual, error = lowerInner(self_, m, mapper.a, field_env, open, depth);
        if error != Error.none { self_.scratch_len = mark; return 0, error; }
        if actual != field { self_.scratch_len = mark; return 0, fail(self_, m, ty, "tuple fields projection input type"); }
        let output, error = lowerInner(self_, m, mapper.b, field_env, open, depth);
        if error != Error.none { self_.scratch_len = mark; return 0, error; }
        self_.pushScratch(output);
    }
    let result, error = tuple(self_, self_.scratch[mark..self_.scratch_len]);
    self_.scratch_len = mark;
    return result, error;
}
// Intern each operation with its type arguments and instance across
// units. Sort the resulting IDs so {Log, Clock} and {Clock, Log}
// select the same implementation.
recursive fn lowerFunction(self_: Types&, m: const Module&, n: types::Node, parameter: Ty, returned: Ty, env: Env, open: bool&, depth: i64) -> Ty, Error {
    if !self_.contract_callbacks { return function(self_, parameter, returned); }
    let input = m.types.node(n.a);
    var usage: u32 = 0;
    if input.tag == types::Tag.usage { usage = input.b + 1; }
    if usage == 0 && (n.c == 0 || m.types.rowLabels(n.c).len == 0) { return function(self_, parameter, returned); }
    let mark = self_.scratch_len;
    self_.pushScratch(parameter);
    self_.pushScratch(returned);
    self_.pushScratch(usage);
    let first = self_.scratch_len;
    for label in m.types.rowLabels(n.c) {
        let op = m.types.operation(label);
        var key, error = lowerNominal(self_, m, op.identity, m.types.list(op.arguments), env, open, depth);
        if error != Error.none { self_.scratch_len = mark; return 0, error; }
        if op.instance.unit != 0 || op.instance.decl != 0 {
            let instance, err = intern(self_, Tag.nominal, [op.instance.unit, op.instance.decl]);
            if err != Error.none { self_.scratch_len = mark; return 0, err; }
            let pair, err = tuple(self_, [key, instance]);
            if err != Error.none { self_.scratch_len = mark; return 0, err; }
            key = pair;
        }
        var at = self_.scratch_len;
        self_.pushScratch(key);
        while at > first && self_.scratch[at - 1] > key {
            self_.scratch[at] = self_.scratch[at - 1];
            at -= 1;
        }
        self_.scratch[at] = key;
    }
    let made, error = intern(self_, Tag.function, self_.scratch[mark..self_.scratch_len]);
    self_.scratch_len = mark;
    return made, error;
}

recursive fn lowerInner(self_: Types&, m: const Module&, ty: TId, env: Env, open: bool&, depth: i64) -> Ty, Error {
    if ty >= types::unit && ty <= types::never { return lowerBuiltin(ty), Error.none; }
    if depth > 256 { return 0, fail(self_, m, ty, "type nesting exceeds 256"); }
    let closed_idx = (self_.closed_base[m.unit - 1] as i64) + (ty as i64);
    let hit = self_.closed_vals[closed_idx];
    if hit != 0xffffffff { return hit, Error.none; }
    var child_open = false;
    let n = m.types.node(ty);
    var result: Ty = 0;
    match n.tag {
        variable, bound, rigid => {
            child_open = true;
            let bound_to, present = envGet(self_, env, m.unit, ty);
            if present { result = bound_to; }
            else if self_.holes { result = self_.hole_fill; }
            else { return 0, fail(self_, m, ty, "unresolved type variable"); }
        },
        usage, forall => {
            let inner, error = lowerInner(self_, m, n.a, env, child_open, depth + 1);
            if isErr(error) { return 0, error; }
            result = inner;
        },
        function => {
            let parameter, error = lowerInner(self_, m, n.a, env, child_open, depth + 1);
            if isErr(error) { return 0, error; }
            let returned, error = lowerInner(self_, m, n.b, env, child_open, depth + 1);
            if isErr(error) { return 0, error; }
            let made, error = lowerFunction(self_, m, n, parameter, returned, env, child_open, depth);
            if isErr(error) { return 0, error; }
            result = made;
        },
        product => {
            let children = m.types.list(types::List { n.a, n.b });
            let mark = self_.scratch_len;
            for child in children {
                let item, error = lowerInner(self_, m, child, env, child_open, depth + 1);
                if isErr(error) { self_.scratch_len = mark; return 0, error; }
                self_.pushScratch(item);
            }
            let made, error = tuple(self_, self_.scratch[mark..self_.scratch_len]);
            self_.scratch_len = mark;
            if isErr(error) { return 0, error; }
            result = made;
        },
        record => {
            let mark = self_.scratch_fields_len;
            for index in 0..(n.b as i64) {
                let source = m.types.recordField(n, index);
                let name, ok = fieldNameOf(self_, m, source.name, true);
                if !ok { self_.scratch_fields_len = mark; return 0, fail(self_, m, ty, "record field without a spelling"); }
                let field_ty, error = lowerInner(self_, m, source.ty, env, child_open, depth + 1);
                if isErr(error) { self_.scratch_fields_len = mark; return 0, error; }
                self_.pushScratchField(Field { name, field_ty });
            }
            let made, error = record(self_, self_.scratch_fields[mark..self_.scratch_fields_len]);
            self_.scratch_fields_len = mark;
            if isErr(error) { return 0, error; }
            result = made;
        },
        nominal => {
            let arguments = m.types.nominalArguments(n);
            if storage::isLengthLiteral(n.a, n.b) ||
               storage::isLenOp(n.a, n.b) ||
               storage::isDomainWord(n.a, n.b) ||
               (n.a == 0xffffffff && n.b == storage::domain_seg) {
                result = unit;
            } else if n.a == 0xffffffff && n.b == storage::int_domain {
                if arguments.len < 2 { return 0, fail(self_, m, ty, "int domain arity"); }
                let cty, error = lowerInner(self_, m, arguments[0], env, child_open, depth + 1);
                if error != Error.none { return 0, error; }
                let dom_ty, derr = lowerIntDomain(self_, m, ty, cty);
                if derr != Error.none { return 0, derr; }
                result = dom_ty;
            } else if n.a == 0xffffffff && n.b == storage::str_domain {
                let dom_ty, derr = lowerStrDomain(self_, m, ty);
                if derr != Error.none { return 0, derr; }
                result = dom_ty;
            } else {
            let kind = storage::identity(n.a, n.b);
            if kind.present {
                if kind.value == storage::shared {
                    if arguments.len != 1 { return 0, fail(self_, m, ty, "storage type arity"); }
                    let inner, error = lowerInner(self_, m, arguments[0], env, child_open, depth + 1);
                    if error != Error.none { return 0, error; }
                    let carrier = self_.node(inner);
                    if carrier.tag == Tag.array {
                        let frozen, err = intern(self_, Tag.array, [carrier.a, carrier.b | 1]);
                        if err != Error.none { return 0, err; }
                        result = frozen;
                    } else { result = inner; }
                } else if kind.value == storage::zipped || kind.value == storage::zip_state {
                    if arguments.len != 2 { return 0, fail(self_, m, ty, "zipped type arity"); }
                    let sources, error = lowerInner(self_, m, arguments[0], env, child_open, depth + 1);
                    if error != Error.none { return 0, error; }
                    let items, ierr = lowerInner(self_, m, arguments[1], env, child_open, depth + 1);
                    if ierr != Error.none { return 0, ierr; }
                    let made, err = intern(self_, Tag.nominal, [0xffffffff, kind.value, sources, items]);
                    if err != Error.none { return 0, err; }
                    result = made;
                } else if kind.value == storage::bounded_index {
                    if arguments.len != 1 { return 0, fail(self_, m, ty, "index type arity"); }
                    // Keep the same word layout for literal and abstract lengths.
                    // i < n <= U32.max leaves exactly one universal sentinel.
                    let flags: u32 = 4 | dom_flag_has_bounds32 | dom_flag_has_niche | (3 << 10);
                    let made, err = intern(self_, Tag.domain, [u32_, flags, 0xffffffff, 0, 0, 0, 0xfffffffe]);
                    if err != Error.none { return 0, err; }
                    result = made;
                } else if kind.value == storage::sized_view {
                    if arguments.len != 2 { return 0, fail(self_, m, ty, "storage type arity"); }
                    let element, error = lowerInner(self_, m, arguments[1], env, child_open, depth + 1);
                    if error != Error.none { return 0, error; }
                    let n_val, has_n = coreLengthLiteral(m, arguments[0]);
                    let meta = if has_n && n_val > 0 { packContainerMeta(n_val, true, false) } else { 0 as u32 };
                    let made, error = if meta != 0 { intern(self_, Tag.view, [element, meta]) } else { intern(self_, Tag.view, [element]) };
                    if error != Error.none { return 0, error; }
                    result = made;
                } else if storage::isFixedOrShaped(kind.value) || storage::isMinArray(kind.value) {
                    if arguments.len != 2 { return 0, fail(self_, m, ty, "storage type arity"); }
                    let element, error = lowerInner(self_, m, arguments[1], env, child_open, depth + 1);
                    if error != Error.none { return 0, error; }
                    let n_val, has_n = coreLengthLiteral(m, arguments[0]);
                    let meta = if has_n && n_val > 0 { packContainerMeta(n_val, storage::isFixedOrShaped(kind.value), false) } else { 0 as u32 };
                    let made, error = if meta != 0 { intern(self_, Tag.array, [element, meta]) } else { intern(self_, Tag.array, [element]) };
                    if error != Error.none { return 0, error; }
                    result = made;
                } else {
                    if arguments.len != 1 { return 0, fail(self_, m, ty, "storage type arity"); }
                    let element, error = lowerInner(self_, m, arguments[0], env, child_open, depth + 1);
                    if error != Error.none { return 0, error; }
                    var tag = Tag.link;
                    if kind.value == storage::ref { tag = Tag.ref; }
                    else if kind.value == storage::view { tag = Tag.view; }
                    else if kind.value == storage::packed { tag = Tag.packed; }
                    else if kind.value == storage::seq { tag = Tag.seq; }
                    let made, error = intern(self_, tag, [element]);
                    if error != Error.none { return 0, error; }
                    result = made;
                }
            } else {
                if n.a == 0xffffffff { return 0, fail(self_, m, ty, "compiler-owned nominal type"); }
                let made, error = lowerNominal(self_, m, types::NominalIdentity { n.a, n.b }, arguments, env, child_open, depth);
                if error != Error.none { return 0, error; }
                result = made;
            }
            }
        },
        provider => {
            let operand, error = operation(self_, m, n.a, env, child_open, depth + 1);
            if error != Error.none { return 0, error; }
            let made, error = intern(self_, Tag.provider, [operand]);
            if error != Error.none { return 0, error; }
            result = made;
        },
        state_provider => {
            let get, error = operation(self_, m, n.a, env, child_open, depth + 1);
            if error != Error.none { return 0, error; }
            let set, error = operation(self_, m, n.b, env, child_open, depth + 1);
            if error != Error.none { return 0, error; }
            let state, error = lowerInner(self_, m, n.c, env, child_open, depth + 1);
            if error != Error.none { return 0, error; }
            let made, error = intern(self_, Tag.state_provider, [get, set, state]);
            if error != Error.none { return 0, error; }
            result = made;
        },
        array => {
            let element, error = lowerInner(self_, m, n.a, env, child_open, depth + 1);
            if error != Error.none { return 0, error; }
            let made, error = intern(self_, Tag.array, [element]);
            if error != Error.none { return 0, error; }
            result = made;
        },
        projection => {
            if types::isTupleFields(n.a, n.b) {
                let value, error = lowerTupleFields(self_, m, ty, n, env, child_open, depth + 1);
                if error != Error.none { return 0, error; }
                open = open || child_open;
                return value, Error.none;
            }
            let contract_id = types::NominalIdentity { n.a, n.b };
            let proj_member = m.types.projectionMember(n);
            let raw_args = m.types.nominalArguments(n);
            if raw_args.len > 16 { return 0, fail(self_, m, ty, "projection"); }
            var raw_arg_ids: TId[16] = [0; 16];
            let proj_len = raw_args.len;
            for ai in 0..proj_len { raw_arg_ids[ai] = raw_args[ai]; }
            var proj_args: Ty[16] = [0; 16];
            for ai in 0..proj_len {
                let lowered_arg, aerr = lowerInner(self_, m, raw_arg_ids[ai], env, child_open, depth + 1);
                if aerr != Error.none { return 0, aerr; }
                proj_args[ai] = lowered_arg;
            }
            var found = false;
            var found_ty: Ty = 0;
            let unit_count = self_.units.len;
            let proj_sp = m.fieldSpelling(proj_member);
            for unit_idx in 0..unit_count {
                let impl_count = self_.units[unit_idx].implementations.len;
                if impl_count == 0 { continue; }
                let same_unit = self_.units[unit_idx].unit == m.unit;
                if !same_unit && !proj_sp.present { continue; }
                for impl_idx in 0..impl_count {
                    let impl_ = self_.units[unit_idx].implementations[impl_idx];
                    if impl_.contract != contract_id { continue; }
                    if impl_.head.len != proj_len { continue; }
                    var harg_ids: TId[16] = [0; 16];
                    for pi in 0..proj_len { harg_ids[pi] = self_.units[unit_idx].types.list(impl_.head)[pi]; }
                    var match_env = Env {};
                    var matches = true;
                    for pi in 0..proj_len {
                        var dummy_match_open = false;
                        matchInner(self_, self_.units[unit_idx], harg_ids[pi], proj_args[pi], match_env, dummy_match_open, 0);
                        var dummy_open = false;
                        let resolved_harg, herr = lowerInner(self_, self_.units[unit_idx], harg_ids[pi], match_env, dummy_open, depth + 1);
                        if herr != Error.none { matches = false; break; }
                        if !sameImplType(self_, resolved_harg, proj_args[pi]) {
                            matches = false; break;
                        }
                    }
                    if !matches { continue; }
                    var mem_root: TId = 0;
                    var has_mem = false;
                    let mem_start = impl_.members.start as i64;
                    let mem_end = mem_start + (impl_.members.len as i64);
                    for mi in mem_start..mem_end {
                        let member = self_.units[unit_idx].implementation_members[mi];
                        if member.kind != squid_reuse_principal_interface::ImplementationMemberKind.type_ { continue; }
                        var name_match = same_unit && member.name == proj_member;
                        if !name_match && proj_sp.present {
                            let msp = self_.units[unit_idx].fieldSpelling(member.name);
                            name_match = msp.present && msp.value == proj_sp.value;
                        }
                        if name_match {
                            mem_root = member.root;
                            has_mem = true;
                            break;
                        }
                    }
                    if has_mem {
                        var mem_open = false;
                        let lowered_mem, merr = lowerInner(self_, self_.units[unit_idx], mem_root, match_env, mem_open, depth + 1);
                        if merr != Error.none { return 0, merr; }
                        found_ty = lowered_mem;
                        found = true;
                        break;
                    }
                }
                if found { break; }
            }
            if !found { return 0, fail(self_, m, ty, "projection"); }
            result = found_ty;
        },
        _ => { return 0, fail(self_, m, ty, coreTypeTagName(n.tag)); },
    }
    if child_open { open = true; } else { self_.closed_vals[closed_idx] = result; }
    return result, Error.none;
}

// An effect operation's nominal type: only an identity, so compiler-owned
// operations (the builtin State family) lower like declared ones.
recursive fn operation(self_: Types&, m: const Module&, ty: TId, env: Env, open: bool&, depth: i64) -> Ty, Error {
    let n = m.types.node(ty);
    if n.tag != types::Tag.nominal { return lowerInner(self_, m, ty, env, open, depth); }
    return lowerNominal(self_, m, types::NominalIdentity { n.a, n.b }, m.types.nominalArguments(n), env, open, depth);
}
recursive fn lowerNominal(self_: Types&, m: const Module&, identity: types::NominalIdentity, arguments: const TId[:], env: Env, open: bool&, depth: i64) -> Ty, Error {
    let mark = self_.scratch_len;
    self_.pushScratch(identity.unit);
    self_.pushScratch(identity.decl);
    for argument in arguments {
        let item, error = lowerInner(self_, m, argument, env, open, depth + 1);
        if error != Error.none { self_.scratch_len = mark; return 0, error; }
        self_.pushScratch(item);
    }
    let made, error = intern(self_, Tag.nominal, self_.scratch[mark..self_.scratch_len]);
    self_.scratch_len = mark;
    return made, error;
}
// Binds the variables of `pattern` (a Core type of `m`) so that it lowers to
// `actual`. Already bound variables keep their binding.
fn match_(self_: Types&, m: const Module&, pattern: TId, actual: Ty, env: Env&) {
    var open = false;
    matchInner(self_, m, pattern, actual, env, open, 0);
}
recursive fn matchInner(self_: Types&, m: const Module&, pattern: TId, actual: Ty, env: Env&, open: bool&, depth: i64) {
    if pattern <= types::never { return; }
    if depth > 256 { open = true; return; }
    let cidx = (self_.closed_base[m.unit - 1] as i64) + (pattern as i64);
    if self_.closed_vals[cidx] != 0xffffffff || self_.no_vars_vals[cidx] == 2 { return; }
    var sub_open = false;
    let n = m.types.node(pattern);
    let have = self_.node(actual);
    match n.tag {
        variable, bound, rigid => {
            sub_open = true;
            if actual != never { envBind(self_, env, m.unit, pattern, actual); }
        },
        usage, forall => { matchInner(self_, m, n.a, actual, env, sub_open, depth + 1); },
        function => {
            if have.tag == Tag.function {
                matchInner(self_, m, n.a, have.a, env, sub_open, depth + 1);
                matchInner(self_, m, n.b, have.b, env, sub_open, depth + 1);
            } else { sub_open = true; }
        },
        product => {
            if have.tag == Tag.tuple && have.b == n.b {
                let children = m.types.list(types::List { n.a, n.b });
                for child, at in children { matchInner(self_, m, child, self_.words[have.a + at], env, sub_open, depth + 1); }
            } else { sub_open = true; }
        },
        record => {
            if have.tag == Tag.record {
                for index in 0..(n.b as i64) {
                    let source = m.types.recordField(n, index);
                    let name, known = fieldNameOf(self_, m, source.name, false);
                    if !known { sub_open = true; continue; }
                    let position = self_.findField(actual, name);
                    if position < 0 { sub_open = true; continue; }
                    matchInner(self_, m, source.ty, self_.recordField(actual, position).ty, env, sub_open, depth + 1);
                }
            } else { sub_open = true; }
        },
        nominal => {
            let arguments = m.types.nominalArguments(n);
            let skind = storage::identity(n.a, n.b);
            if skind.present && skind.value != storage::zipped && skind.value != storage::zip_state {
                if skind.value == storage::shared && arguments.len == 1 {
                    matchInner(self_, m, arguments[0], actual, env, sub_open, depth + 1);
                } else if storage::arity(skind.value) == 2 && arguments.len == 2 {
                    if isContainer(have.tag) {
                        // Length arg[0] might be a variable or literal; mark conservative if not length literal.
                        let len_node = m.types.node(arguments[0]);
                        if len_node.tag != types::Tag.nominal || !storage::isLengthLiteral(len_node.a, len_node.b) { sub_open = true; }
                        matchInner(self_, m, arguments[1], have.a, env, sub_open, depth + 1);
                    } else { sub_open = true; }
                } else if arguments.len == 1 && isContainer(have.tag) {
                    matchInner(self_, m, arguments[0], have.a, env, sub_open, depth + 1);
                } else { sub_open = true; }
            } else if have.tag == Tag.nominal {
                let identity = self_.nominalIdentity(actual);
                if identity.unit != n.a || identity.decl != n.b || have.b != arguments.len {
                    sub_open = true;
                } else {
                    for argument, at in arguments { matchInner(self_, m, argument, self_.words[have.a + 2 + at], env, sub_open, depth + 1); }
                }
            } else { sub_open = true; }
        },
        array => { if isContainer(have.tag) { matchInner(self_, m, n.a, have.a, env, sub_open, depth + 1); } else { sub_open = true; } },
        provider => { if have.tag == Tag.provider { matchInner(self_, m, n.a, have.a, env, sub_open, depth + 1); } else { sub_open = true; } },
        state_provider => {
            if have.tag == Tag.state_provider {
                // Zips three children with the stored list (always three).
                matchInner(self_, m, n.a, self_.words[have.a], env, sub_open, depth + 1);
                matchInner(self_, m, n.b, self_.words[have.a + 1], env, sub_open, depth + 1);
                matchInner(self_, m, n.c, self_.words[have.a + 2], env, sub_open, depth + 1);
            } else { sub_open = true; }
        },
        _ => { sub_open = true; },
    }
    if sub_open { open = true; } else { self_.no_vars_vals[cidx] = 2; }
}

// Whether `ty` has no hole (`never`) anywhere, even under functions and
// containers.
fn concrete(self_: const Types&, ty: Ty, depth: i64) -> bool {
    return (self_.meta[ty].concrete_depth as i64) <= 64 - depth;
}
fn isZipped(self_: const Types&, ty: Ty) -> bool {
    if self_.node(ty).tag != Tag.nominal { return false; }
    let identity = self_.nominalIdentity(ty);
    return identity.unit == 0xffffffff && identity.decl == storage::zipped;
}
// Reserve one byte offset per possible payload stream in a packed
// sum. With the tags there can be at most sixteen streams in all.
recursive fn zipPayloadSlots(self_: Types&, source: Ty) -> i64, Error {
    let n = self_.node(source);
    if n.tag != Tag.packed || self_.node(n.a).tag != Tag.nominal { return 0, Error.none; }
    let cases, err = self_.variants(n.a);
    if err != Error.none { return 0, err; }
    if cases.len < 2 || cases.len > 256 { return 0, Error.none; }
    var count: i64 = 0;
    for payload in self_.variantPayloads(cases) {
        if payload != unit { count += 1; }
    }
    return min(15, count), Error.none;
}
fn variantTags(self_: const Types&, value: Variants) -> const u32[:] { return self_.variant_tags[value.tags..value.tags + value.len]; }
fn variantPayloads(self_: const Types&, value: Variants) -> const Ty[:] { return self_.variant_payloads[value.payloads..value.payloads + value.len]; }
// The constructors of a concrete nominal type and their payload types.
recursive fn variants(self_: Types&, ty: Ty) -> Variants, Error {
    if self_.meta[ty].variant_cache.present { return self_.meta[ty].variant_cache.value, Error.none; }
    if self_.node(ty).tag != Tag.nominal {
        self_.failure_reason = "constructor of a non-nominal type";
        return Variants {}, Error.unsupported;
    }
    let identity = self_.nominalIdentity(ty);
    let state = identity.unit == 0xffffffff && identity.decl == storage::zip_state;
    if isZipped(self_, ty) || state {
        let arguments = self_.nominalArguments(ty);
        if arguments.len != 2 || self_.node(arguments[0]).tag != Tag.tuple { return Variants {}, Error.unsupported; }
        var payload = arguments[0];
        if state {
            let mark = self_.scratch_len;
            self_.pushScratch(payload);
            self_.pushScratch(u32_);
            for input in self_.tupleItems(payload) {
                let n, err = zipPayloadSlots(self_, input);
                if err != Error.none { self_.scratch_len = mark; return Variants {}, err; }
                for _ in 0..n { self_.pushScratch(u32_); }
            }
            let tuple_ty, err = self_.tuple(self_.scratch[mark..self_.scratch_len]);
            self_.scratch_len = mark;
            if err != Error.none { return Variants {}, err; }
            payload = tuple_ty;
        }
        let value = Variants { self_.variant_tags.len as u32, self_.variant_payloads.len as u32, 1 };
        self_.variant_tags.push(0);
        self_.variant_payloads.push(payload);
        self_.meta[ty].variant_cache = VariantSlot { true, value };
        return value, Error.none;
    }
    // Each payload of `type Nest a = $Leaf a | $More (Nest #[a])` names a
    // larger type. 65 is the depth at which counting stops.
    if self_.meta[ty].concrete_depth == 65 {
        self_.failure_reason = "a type nested more than 64 levels deep, or one that contains itself with a larger argument";
        return Variants {}, Error.unsupported;
    }
    let owner .= self_.module(identity.unit);
    if !owner { return Variants {}, Error.unsupported; }
    let ordinal, error = nominalOrdinal(self_, owner, identity);
    if error != Error.none { return Variants {}, error; }
    let constructors = owner.nominalConstructors(ordinal);
    // A hole argument (a type no use determines) leaves holes.
    var holed = false;
    for argument in self_.nominalArguments(ty) { if argument == never { holed = true; } }
    let mark = self_.scratch_len;
    for constructor_id in constructors { self_.pushScratch(owner.constructor(constructor_id).tag); }
    for constructor_id in constructors {
        let constructor = owner.constructor(constructor_id);
        let signature = owner.types.node(constructor.scheme.root);
        var result = constructor.scheme.root;
        if signature.tag == types::Tag.function { result = signature.b; }
        var env = Env {};
        match_(self_, owner, result, ty, env);
        var payload = unit;
        if constructor.payload != 0 {
            if holed {
                let lowered, error = lowerHoles(self_, owner, constructor.payload, env);
                if error != Error.none { self_.scratch_len = mark; return Variants {}, error; }
                payload = lowered;
            } else {
                let lowered, error = lower(self_, owner, constructor.payload, env);
                if error != Error.none { self_.scratch_len = mark; return Variants {}, error; }
                payload = lowered;
            }
        }
        self_.pushScratch(payload);
    }
    let count = constructors.len;
    let value = Variants { self_.variant_tags.len as u32, self_.variant_payloads.len as u32, count as u32 };
    self_.variant_tags.append(self_.scratch[mark..mark + count]);
    self_.variant_payloads.append(self_.scratch[mark + count..self_.scratch_len]);
    self_.scratch_len = mark;
    self_.meta[ty].variant_cache = VariantSlot { true, value };
    return value, Error.none;
}
fn bitsNeededU64(span: u64) -> u32 {
    if span == 0 { return 0; }
    var b: u32 = 0;
    var v = span;
    while v != 0 { b += 1; v >>= 1; }
    return b;
}
recursive fn bitFieldSpec(self_: Types&, fty: Ty, depth: i64) -> BitField, bool, Error {
    if depth > 16 { return BitField {}, false, Error.none; }
    let n = self_.node(fty);
    match n.tag {
        unit => { return BitField { offset: 0, width: 0, flags: bf_is_const }, true, Error.none; },
        boolean => { return BitField { offset: 0, width: 1, flags: 0 }, true, Error.none; },
        u8_ => { return BitField { offset: 0, width: 8, flags: 0 }, true, Error.none; },
        i8_ => { return BitField { offset: 0, width: 8, flags: bf_signed_ext }, true, Error.none; },
        u16_ => { return BitField { offset: 0, width: 16, flags: 0 }, true, Error.none; },
        i16_ => { return BitField { offset: 0, width: 16, flags: bf_signed_ext }, true, Error.none; },
        u32_, i32_ => { return BitField { offset: 0, width: 32, flags: 0 }, true, Error.none; },
        f32_ => { return BitField { offset: 0, width: 32, flags: bf_is_f32 }, true, Error.none; },
        u64_, i64_ => { return BitField { offset: 0, width: 64, flags: bf_wide_field }, true, Error.none; },
        f64_ => { return BitField { offset: 0, width: 64, flags: bf_is_f64 | bf_wide_field }, true, Error.none; },
        domain => {
            let is_c, clo, chi = domainIsConst(self_, fty);
            let car = carrier(self_, fty);
            let wide = car == u64_ || car == i64_;
            if is_c {
                let fl: u8 = bf_is_const | (if wide { bf_wide_field } else { 0 });
                return BitField { offset: 0, width: 0, flags: fl, bias_lo: clo, bias_hi: chi }, true, Error.none;
            }
            if !wide {
                let ok, lo32, hi32, is_s = domainBounds32(self_, fty);
                if ok {
                    let lo: u64 = if is_s { ((lo32 as! i32) as i64) as! u64 } else { lo32 as u64 };
                    let hi: u64 = if is_s { ((hi32 as! i32) as i64) as! u64 } else { hi32 as u64 };
                    let span = hi - lo;
                    if span == 0 {
                        return BitField { offset: 0, width: 0, flags: bf_is_const, bias_lo: lo32, bias_hi: 0 }, true, Error.none;
                    }
                    let w = bitsNeededU64(span) as u8;
                    if w == 32 && (lo32 == 0 || (is_s && lo32 == 0x80000000)) {
                        return BitField { offset: 0, width: 32, flags: 0 }, true, Error.none;
                    }
                    if lo32 == 0 {
                        return BitField { offset: 0, width: w, flags: 0 }, true, Error.none;
                    }
                    return BitField { offset: 0, width: w, flags: bf_has_bias, bias_lo: lo32, bias_hi: 0 }, true, Error.none;
                }
            }
            let w: u8 = if wide { 64 } else { 32 };
            return BitField { offset: 0, width: w, flags: if wide { bf_wide_field } else { 0 } }, true, Error.none;
        },
        nominal => {
            let is_pk, perr = computePackedBitfieldDepth(self_, fty, depth + 1);
            if perr != Error.none { return BitField {}, false, perr; }
            if is_pk {
                let ident = nominalIdentity(self_, fty);
                let owner .= module(self_, ident.unit);
                if !owner { return BitField {}, false, Error.unsupported; }
                let ord, oerr = nominalOrdinal(self_, owner, ident);
                if oerr != Error.none { return BitField {}, false, oerr; }
                let pw = owner.nominals[ord].packed_width;
                let w: u8 = if pw >= 8 { pw } else { self_.meta[fty].packed_total_bits };
                let fl: u8 = if self_.meta[fty].packed_carrier_bytes == 8 { bf_wide_field } else { 0 };
                return BitField { offset: 0, width: w, flags: fl }, true, Error.none;
            }
            let cases, cerr = variants(self_, fty);
            if cerr != Error.none { return BitField {}, false, cerr; }
            if cases.len >= 1 {
                var all_nullary = true;
                var max_tag: u32 = 0;
                for ci in 0..(cases.len as i64) {
                    let pty = self_.variant_payloads[cases.payloads + ci];
                    if pty != unit { all_nullary = false; break; }
                    let ctag = self_.variant_tags[cases.tags + ci];
                    if ctag > max_tag { max_tag = ctag; }
                }
                if all_nullary {
                    if cases.len == 1 {
                        return BitField { offset: 0, width: 0, flags: bf_is_const, bias_lo: max_tag }, true, Error.none;
                    }
                    let w = bitsNeededU64(max_tag as u64) as u8;
                    return BitField { offset: 0, width: w, flags: 0 }, true, Error.none;
                }
            }
            return BitField {}, false, Error.none;
        },
        _ => { return BitField {}, false, Error.none; },
    }
}
recursive fn computePackedBitfieldDepth(self_: Types&, ty: Ty, depth: i64) -> bool, Error {
    let cached = self_.meta[ty].packed_checked;
    if cached != 0 { return cached == 2, Error.none; }
    if self_.node(ty).tag != Tag.nominal {
        self_.meta[ty].packed_checked = 1;
        return false, Error.none;
    }
    let ident = nominalIdentity(self_, ty);
    let owner .= module(self_, ident.unit);
    if !owner { self_.meta[ty].packed_checked = 1; return false, Error.none; }
    let ord, oerr = nominalOrdinal(self_, owner, ident);
    if oerr != Error.none { return false, oerr; }
    let pw = owner.nominals[ord].packed_width;
    if pw == 0 {
        self_.meta[ty].packed_checked = 1;
        return false, Error.none;
    }
    if depth > 16 {
        self_.failure_reason = "recursive @[packed] type";
        return false, Error.unsupported;
    }
    let cases, cerr = variants(self_, ty);
    if cerr != Error.none { return false, cerr; }
    if cases.len != 1 {
        self_.failure_reason = "@[packed] requires a single-constructor data type";
        return false, Error.unsupported;
    }
    let pty = self_.variant_payloads[cases.payloads];
    let pn = self_.node(pty);
    var count: i64 = 1;
    if pn.tag == Tag.record || pn.tag == Tag.tuple { count = pn.b as i64; }
    let start = self_.packed_bit_fields.len as u32;
    for _ in 0..count { self_.packed_bit_fields.push(BitField {}); }
    var cursor: u32 = 0;
    if pn.tag == Tag.record {
        // Pack in source declaration order when available, indexed by lowered canonical record position.
        let ctors = owner.nominalConstructors(ord);
        let core_p = owner.constructor(ctors[0]).payload;
        let core_pn = owner.types.node(core_p);
        var used_decl_order = false;
        if core_p != 0 && core_pn.tag == types::Tag.record && (core_pn.b as i64) == count {
            used_decl_order = true;
            for di in 0..count {
                let sym = owner.types.recordField(core_pn, di as u32).name;
                let fname, has_fn = fieldNameOf(self_, owner, sym, true);
                let pos = if has_fn { findField(self_, pty, fname) } else { -1 };
                if pos < 0 { used_decl_order = false; break; }
            }
            if used_decl_order {
                for di in 0..count {
                    let sym = owner.types.recordField(core_pn, di as u32).name;
                    let fname, _ = fieldNameOf(self_, owner, sym, true);
                    let pos = findField(self_, pty, fname);
                    let fty = recordField(self_, pty, pos).ty;
                    var bf, ok, berr = bitFieldSpec(self_, fty, depth + 1);
                    if berr != Error.none { return false, berr; }
                    if !ok {
                        self_.failure_reason = "@[packed] field type cannot be bit-packed";
                        return false, Error.unsupported;
                    }
                    bf.offset = cursor as u8;
                    cursor += bf.width as u32;
                    self_.packed_bit_fields[(start as i64) + pos] = bf;
                }
            }
        }
        if !used_decl_order {
            for pos in 0..count {
                let fty = recordField(self_, pty, pos).ty;
                var bf, ok, berr = bitFieldSpec(self_, fty, depth + 1);
                if berr != Error.none { return false, berr; }
                if !ok {
                    self_.failure_reason = "@[packed] field type cannot be bit-packed";
                    return false, Error.unsupported;
                }
                bf.offset = cursor as u8;
                cursor += bf.width as u32;
                self_.packed_bit_fields[(start as i64) + pos] = bf;
            }
        }
    } else if pn.tag == Tag.tuple {
        for pos in 0..count {
            let fty = self_.words[(pn.a as i64) + pos];
            var bf, ok, berr = bitFieldSpec(self_, fty, depth + 1);
            if berr != Error.none { return false, berr; }
            if !ok {
                self_.failure_reason = "@[packed] field type cannot be bit-packed";
                return false, Error.unsupported;
            }
            bf.offset = cursor as u8;
            cursor += bf.width as u32;
            self_.packed_bit_fields[(start as i64) + pos] = bf;
        }
    } else {
        var bf, ok, berr = bitFieldSpec(self_, pty, depth + 1);
        if berr != Error.none { return false, berr; }
        if !ok {
            self_.failure_reason = "@[packed] field type cannot be bit-packed";
            return false, Error.unsupported;
        }
        bf.offset = 0;
        cursor = bf.width as u32;
        self_.packed_bit_fields[start as i64] = bf;
    }
    var carrier_bits: u32 = 0;
    if pw == 1 {
        if cursor <= 8 { carrier_bits = 8; }
        else if cursor <= 16 { carrier_bits = 16; }
        else if cursor <= 32 { carrier_bits = 32; }
        else if cursor <= 64 { carrier_bits = 64; }
        else {
            self_.failure_reason = "@[packed] fields exceed 64 bits";
            return false, Error.unsupported;
        }
    } else {
        if cursor > (pw as u32) {
            self_.failure_reason = "@[packed] fields exceed carrier bit width";
            return false, Error.unsupported;
        }
        carrier_bits = pw as u32;
    }
    self_.meta[ty].packed_bit_slot = Slot { true, start, count as u32 };
    self_.meta[ty].packed_carrier_bytes = (carrier_bits / 8) as u8;
    self_.meta[ty].packed_total_bits = cursor as u8;
    self_.meta[ty].packed_checked = 2;
    return true, Error.none;
}
fn computePackedBitfield(self_: Types&, ty: Ty) -> bool, Error {
    return computePackedBitfieldDepth(self_, ty, 0);
}
fn isPackedBitfield(self_: Types&, ty: Ty) -> bool, Error {
    if self_.node(ty).tag != Tag.nominal { return false, Error.none; }
    return computePackedBitfield(self_, ty);
}
fn packedBitfieldCarrier(self_: Types&, ty: Ty) -> bool, u32, Error {
    let ok, err = isPackedBitfield(self_, ty);
    if err != Error.none || !ok { return false, 0, err; }
    return true, self_.meta[ty].packed_carrier_bytes as u32, Error.none;
}
fn nominalOrdinal(self_: Types&, owner: const Module&, identity: types::NominalIdentity) -> u32, Error {
    let key = key64(identity.unit, identity.decl);
    let hit, cached = self_.nominal_positions.get(key);
    if cached { return hit, Error.none; }
    for nominal, ordinal in owner.nominals {
        if nominal.identity.unit == identity.unit && nominal.identity.decl == identity.decl {
            self_.nominal_positions.put(key, ordinal as u32);
            return ordinal as u32, Error.none;
        }
    }
    return 0, Error.unsupported;
}

// --- Layouts ------------------------------------------------------------

// Values wider than this many words are passed and held as a pointer to an
// immutable copy (decision 5: one fixed layout per type).
let box_words: i64 = 16;
let accumulator_words: u32 = 32;
fn layoutSlice(self_: const Types&, slot: Slot) -> const ValType[:] { return self_.layout_words[slot.start..slot.start + slot.len]; }
fn onePointer(self_: const Types&) -> const ValType[:] { return self_.layout_words[0..1]; }
fn stepRecord(self_: const Types&, ty: Ty) -> bool {
    let n = self_.node(ty);
    if n.tag != Tag.record || n.b != 2 { return false; }
    let more = self_.recordField(ty, 0);
    return more.ty == boolean && self_.spelling(more.name) == "more" &&
        self_.spelling(self_.recordField(ty, 1).name) == "value";
}
fn stepPayload(self_: Types&, ty: Ty) -> Ty {
    if self_.node(ty).tag != Tag.nominal { return 0; }
    let cases, err = variants(self_, ty);
    if err != Error.none || cases.len != 1 { return 0; }
    let record = self_.variant_payloads[cases.payloads];
    if !self_.stepRecord(record) { return 0; }
    return self_.recordField(record, 1).ty;
}

// A producer threads a Step through each yield. Keep a bounded
// number of scalar locals and at most one owner in registers.
fn flatAccumulator(self_: Types&, ty: Ty) -> bool {
    var payload = ty;
    if self_.node(payload).tag == Tag.nominal {
        let cases, err = variants(self_, payload);
        if err != Error.none || cases.len != 1 { return false; }
        payload = self_.variant_payloads[cases.payloads];
    }
    let n = self_.node(payload);
    if n.tag == Tag.record && n.b == 2 && self_.recordField(payload, 0).ty == boolean {
        let wrapper = payload;
        payload = self_.recordField(payload, 1).ty;
        // Nested producers add a stop flag per layer. Spilling these
        // scalar flags to a fresh box on every item defeats inlining.
        if self_.node(payload).tag == Tag.nominal && self_.stepRecord(wrapper) {
            for _ in 1..accumulator_words {
                payload = self_.stepPayload(payload);
                if payload == 0 { return false; }
                if self_.node(payload).tag != Tag.nominal { break; }
            }
            match self_.node(payload).tag {
                array, boolean, u32_, f32_, u8_, i32_, u64_, i64_, f64_, i8_, u16_, i16_ => { return true; },
                _ => {},
            }
        }
    }
    if self_.node(payload).tag != Tag.tuple { return false; }
    var owner = false;
    for item in self_.tupleItems(payload) {
        match self_.node(item).tag {
            array => {
                if owner { return false; }
                owner = true;
            },
            boolean, u32_, f32_, u8_, i32_, u64_, i64_, f64_, i8_, u16_, i16_ => {},
            _ => { return false; },
        }
    }
    return owner;
}

// Whether values of `ty` are boxed: a pointer to their flat words.
recursive fn boxed(self_: Types&, ty: Ty) -> bool, Error {
    let cached = self_.meta[ty].boxed;
    if cached != 0 { return cached == 2, Error.none; }
    let tag = self_.node(ty).tag;
    if tag != Tag.tuple && tag != Tag.record && tag != Tag.nominal {
        self_.meta[ty].boxed = 1;
        return false, Error.none;
    }
    let slot, error = flatSlot(self_, ty);
    if error != Error.none { return false, error; }
    var is_b = self_.meta[ty].recursive_.present || slot.len > accumulator_words;
    if !is_b && (slot.len as i64) > box_words && !flatAccumulator(self_, ty) {
        // Plain data has no storage that a loop or function has to keep.
        let holds, error = tyHoldsMemory(self_, ty);
        if error != Error.none { return false, error; }
        is_b = holds;
        // A function returns its state in a tuple with something else, which is taken apart by the caller.
        if holds && tag == Tag.tuple {
            is_b = false;
            for index in 0..(self_.tupleItems(ty).len as i64) {
                let item = self_.tupleItems(ty)[index];
                let is_large, error = boxed(self_, item);
                if error != Error.none { return false, error; }
                let words, error = flatSlot(self_, item);
                if error != Error.none { return false, error; }
                if is_large && words.len > 1 { is_b = true; break; }
            }
        }
    }
    if is_b {
        self_.meta[ty].boxed = 2;
        self_.meta[ty].reg_layout = Slot { true, 0, 1 };
    } else {
        self_.meta[ty].boxed = 1;
        self_.meta[ty].reg_layout = slot;
    }
    return is_b, Error.none;
}
// Whether `ty` contains itself and so is always held by pointer.
fn isRecursive(self_: Types&, ty: Ty) -> bool, Error {
    if self_.node(ty).tag != Tag.nominal { return false, Error.none; }
    let _, error = flatSlot(self_, ty);
    if error != Error.none { return false, error; }
    return self_.meta[ty].recursive_.present, Error.none;
}
// The machine words of a boxed value's block: a recursive type's contents,
// otherwise its flat form.
fn blockFlat(self_: Types&, ty: Ty) -> const ValType[:], Error {
    let words, error = flat(self_, ty);
    if error != Error.none { return words, error; }
    if self_.meta[ty].recursive_.present { return layoutSlice(self_, self_.meta[ty].recursive_), Error.none; }
    return words, Error.none;
}
fn wordBytes(words: const ValType[:]) -> u32 {
    var bytes: u32 = 0;
    for kind in words { bytes += wasm::wordBytes(kind); }
    return bytes;
}
fn alignUp(v: u32, a: u32) -> u32 {
    if a <= 1 { return v; }
    return (v + a - 1) & ~(a - 1);
}
// Pure type-level check matching `contentsHoldMemory`: whether values of `ty`
// already hold scope/heap references (arrays, views, refs, links, closures,
// providers, cells, or recursive nominals). Used so cold-variant outlining only
// triggers on sums that already hold memory (preserving zero-leak scope-arena
// rewind for pure-data mutable arrays).
recursive fn tyHoldsMemory(self_: Types&, ty: Ty) -> bool, Error {
    let cached = self_.meta[ty].holds_mem;
    if cached != 0 { return cached == 2, Error.none; }
    if self_.meta[ty].recursive_.present || self_.meta[ty].in_holds_mem {
        return true, Error.none;
    }
    let n = self_.node(ty);
    var res = false;
    match n.tag {
        unit, boolean, u32_, f32_, u8_, i32_, u64_, i64_, f64_, i8_, u16_, i16_, never, domain => {},
        function, provider, array, packed, seq, ref, view, link, cell => { res = true; },
        state_provider => {
            let h, err = tyHoldsMemory(self_, self_.words[n.a + 2]);
            if err != Error.none { return false, err; }
            res = h;
        },
        tuple => {
            for at in 0..(n.b as i64) {
                let h, err = tyHoldsMemory(self_, self_.words[n.a + at]);
                if err != Error.none { return false, err; }
                if h { res = true; break; }
            }
        },
        record => {
            for idx in 0..(n.b as i64) {
                let h, err = tyHoldsMemory(self_, self_.recordField(ty, idx).ty);
                if err != Error.none { return false, err; }
                if h { res = true; break; }
            }
        },
        nominal => {
            let is_pk, pkerr = computePackedBitfield(self_, ty);
            if pkerr != Error.none { return false, pkerr; }
            if is_pk {
                self_.meta[ty].holds_mem = 1;
                return false, Error.none;
            }
            self_.meta[ty].in_holds_mem = true;
            let cases, cerr = variants(self_, ty);
            if cerr != Error.none { self_.meta[ty].in_holds_mem = false; return false, cerr; }
            for ci in 0..(cases.len as i64) {
                let h, err = tyHoldsMemory(self_, self_.variant_payloads[cases.payloads + ci]);
                if err != Error.none { self_.meta[ty].in_holds_mem = false; return false, err; }
                if h { res = true; break; }
            }
            self_.meta[ty].in_holds_mem = false;
        },
    }
    self_.meta[ty].holds_mem = if res { 2 } else { 1 };
    return res, Error.none;
}
fn variantOutlinedBit(self_: const Types&, ty: Ty, ci: i64) -> bool {
    return ci >= 0 && ci < 64 && ((self_.meta[ty].outlined_mask >> (ci as u64)) & 1) != 0;
}
fn variantOutlined(self_: Types&, ty: Ty, ci: i64) -> bool, Error {
    if self_.node(ty).tag != Tag.nominal || ci < 0 || ci >= 64 { return false, Error.none; }
    let _, err = flatSlot(self_, ty);
    if err != Error.none { return false, err; }
    return variantOutlinedBit(self_, ty, ci), Error.none;
}
fn hasOutlinedVariants(self_: Types&, ty: Ty) -> bool, Error {
    if self_.node(ty).tag != Tag.nominal { return false, Error.none; }
    let _, err = flatSlot(self_, ty);
    if err != Error.none { return false, err; }
    return self_.meta[ty].outlined_mask != 0, Error.none;
}
fn nullableNiche(self_: Types&, ty: Ty) -> bool, u32, u32, Ty, Error {
    if self_.node(ty).tag != Tag.nominal { return false, 0, 0, 0, Error.none; }
    let _, err = flatSlot(self_, ty);
    if err != Error.none { return false, 0, 0, 0, err; }
    if self_.meta[ty].outlined_computed != 2 { return false, 0, 0, 0, Error.none; }
    let cases = self_.meta[ty].variant_cache.value;
    let null_i = self_.meta[ty].niche_null_idx as i64;
    let some_i = 1 - null_i;
    return true, self_.variant_tags[cases.tags + null_i], self_.variant_tags[cases.tags + some_i], self_.variant_payloads[cases.payloads + some_i], Error.none;
}
fn scalarNiche(self_: Types&, ty: Ty) -> bool, u32, u32, Ty, u32, u32, bool, Error {
    if self_.node(ty).tag != Tag.nominal { return false, 0, 0, 0, 0, 0, false, Error.none; }
    let _, err = flatSlot(self_, ty);
    if err != Error.none { return false, 0, 0, 0, 0, 0, false, err; }
    if self_.meta[ty].outlined_computed != 3 { return false, 0, 0, 0, 0, 0, false, Error.none; }
    let cases = self_.meta[ty].variant_cache.value;
    let null_i = self_.meta[ty].niche_null_idx as i64;
    let some_i = 1 - null_i;
    let nmem = self_.meta[ty].niche_mem;
    return true, self_.variant_tags[cases.tags + null_i], self_.variant_tags[cases.tags + some_i], self_.variant_payloads[cases.payloads + some_i], self_.meta[ty].niche_sentinel, (nmem & 7) as u32, (nmem & 8) != 0, Error.none;
}
fn fieldNiche(self_: Types&, ty: Ty) -> bool, u32, u32, Ty, u32, u32, Error {
    if self_.node(ty).tag != Tag.nominal { return false, 0, 0, 0, 0, 0, Error.none; }
    let _, err = flatSlot(self_, ty);
    if err != Error.none { return false, 0, 0, 0, 0, 0, err; }
    if self_.meta[ty].outlined_computed != 4 { return false, 0, 0, 0, 0, 0, Error.none; }
    let cases = self_.meta[ty].variant_cache.value;
    let null_i = self_.meta[ty].niche_null_idx as i64;
    let some_i = 1 - null_i;
    return true, self_.variant_tags[cases.tags + null_i], self_.variant_tags[cases.tags + some_i], self_.variant_payloads[cases.payloads + some_i], self_.meta[ty].niche_sentinel, self_.meta[ty].niche_word_idx, Error.none;
}
fn disjointNiche(self_: Types&, ty: Ty) -> bool, u32, u32, u32, u32, bool, Error {
    if self_.node(ty).tag != Tag.nominal { return false, 0, 0, 0, 0, false, Error.none; }
    let _, err = flatSlot(self_, ty);
    if err != Error.none { return false, 0, 0, 0, 0, false, err; }
    if self_.meta[ty].outlined_computed != 5 { return false, 0, 0, 0, 0, false, Error.none; }
    let cases = self_.meta[ty].variant_cache.value;
    let low_i = self_.meta[ty].niche_null_idx as i64;
    let high_i = 1 - low_i;
    let nmem = self_.meta[ty].niche_mem;
    return true, self_.variant_tags[cases.tags + low_i], self_.variant_tags[cases.tags + high_i], self_.meta[ty].niche_sentinel, (nmem & 7) as u32, (nmem & 8) != 0, Error.none;
}
fn anyNiche(self_: Types&, ty: Ty) -> bool, Error {
    if self_.node(ty).tag != Tag.nominal { return false, Error.none; }
    let _, err = flatSlot(self_, ty);
    if err != Error.none { return false, err; }
    let oc = self_.meta[ty].outlined_computed;
    return oc == 2 || oc == 3 || oc == 4 || oc == 5, Error.none;
}
fn tryFindFieldNiche(self_: Types&, p_some: Ty) -> bool, u32, u32, Error {
    let pn = self_.node(p_some);
    if pn.tag != Tag.record && pn.tag != Tag.tuple { return false, 0, 0, Error.none; }
    if self_.meta[p_some].recursive_.present || self_.meta[p_some].layout.len == 0 { return false, 0, 0, Error.none; }
    let holds, herr = tyHoldsMemory(self_, p_some);
    if herr != Error.none || holds { return false, 0, 0, herr; }
    var word_off: u32 = 0;
    for fi in 0..(pn.b as i64) {
        let fty = if pn.tag == Tag.record { recordField(self_, p_some, fi).ty } else { self_.words[pn.a + fi] };
        let fw = self_.meta[fty].layout.len;
        if fw == 1 {
            let ok, sent, nb, ns = scalarNicheInfo(self_, fty);
            if ok {
                var fbytes: u32 = 0;
                var fsigned = false;
                if fty == boolean { fbytes = 1; fsigned = false; }
                else if self_.node(fty).tag == Tag.domain { fbytes = domainMemBytes(self_, fty); fsigned = domainMemSigned(self_, fty); }
                else if self_.node(fty).tag == Tag.nominal && self_.meta[fty].packed_checked == 2 {
                    fbytes = self_.meta[fty].packed_carrier_bytes as u32;
                    fsigned = false;
                }
                else if self_.node(fty).tag == Tag.nominal && self_.meta[fty].outlined_computed == 3 {
                    let fm = self_.meta[fty].niche_mem;
                    fbytes = (fm & 7) as u32;
                    fsigned = (fm & 8) != 0;
                }
                if fbytes > 0 && fbytes == nb && fsigned == ns {
                    return true, sent, word_off, Error.none;
                }
            }
        }
        word_off += fw;
    }
    return false, 0, 0, Error.none;
}
// Computes cold-variant outlining, 2-variant scalar-domain niche, record/tuple
// field niche, disjoint-domain niche, and 2-variant nullable-pointer niche.
fn computeSumOutlining(self_: Types&, ty: Ty, cases: Variants) -> Error {
    if self_.meta[ty].outlined_computed != 0 { return Error.none; }
    if self_.meta[ty].recursive_.present || cases.len <= 1 || cases.len > 64 {
        self_.meta[ty].outlined_mask = 0;
        self_.meta[ty].outlined_computed = 1;
        return Error.none;
    }
    if cases.len == 2 {
        let p0 = self_.variant_payloads[cases.payloads];
        let p1 = self_.variant_payloads[cases.payloads + 1];
        if self_.meta[p0].layout.len == 0 {
            let ok, sent, nb, ns = scalarNicheInfo(self_, p1);
            if ok {
                self_.meta[ty].outlined_mask = 0;
                self_.meta[ty].outlined_computed = 3;
                self_.meta[ty].niche_null_idx = 0;
                self_.meta[ty].niche_sentinel = sent;
                self_.meta[ty].niche_mem = (nb as u8) | (if ns { 8 } else { 0 });
                return Error.none;
            }
            let fok, fsent, fword, ferr = tryFindFieldNiche(self_, p1);
            if ferr != Error.none { return ferr; }
            if fok {
                self_.meta[ty].outlined_mask = 0;
                self_.meta[ty].outlined_computed = 4;
                self_.meta[ty].niche_null_idx = 0;
                self_.meta[ty].niche_sentinel = fsent;
                self_.meta[ty].niche_word_idx = fword;
                return Error.none;
            }
        }
        if self_.meta[p1].layout.len == 0 {
            let ok, sent, nb, ns = scalarNicheInfo(self_, p0);
            if ok {
                self_.meta[ty].outlined_mask = 0;
                self_.meta[ty].outlined_computed = 3;
                self_.meta[ty].niche_null_idx = 1;
                self_.meta[ty].niche_sentinel = sent;
                self_.meta[ty].niche_mem = (nb as u8) | (if ns { 8 } else { 0 });
                return Error.none;
            }
            let fok, fsent, fword, ferr = tryFindFieldNiche(self_, p0);
            if ferr != Error.none { return ferr; }
            if fok {
                self_.meta[ty].outlined_mask = 0;
                self_.meta[ty].outlined_computed = 4;
                self_.meta[ty].niche_null_idx = 1;
                self_.meta[ty].niche_sentinel = fsent;
                self_.meta[ty].niche_word_idx = fword;
                return Error.none;
            }
        }
        // Disjoint 32-bit domain 2-variant niche (e.g. Result (0..=100) (101..=200) or $Ok (0..=127) | $Err (-128..=-1)).
        let ok0, lo0, hi0, s0 = domainBounds32(self_, p0);
        let ok1, lo1, hi1, s1 = domainBounds32(self_, p1);
        if ok0 && ok1 {
            if !s0 && !s1 {
                var matched = false;
                var low_i: u8 = 0;
                var split: u32 = 0;
                var hi_all: u32 = 0;
                if hi0 < lo1 { matched = true; low_i = 0; split = lo1; hi_all = hi1; }
                else if hi1 < lo0 { matched = true; low_i = 1; split = lo0; hi_all = hi0; }
                if matched {
                    let nb: u8 = if hi_all <= 255 { 1 } else if hi_all <= 65535 { 2 } else { 4 };
                    self_.meta[ty].outlined_mask = 0;
                    self_.meta[ty].outlined_computed = 5;
                    self_.meta[ty].niche_null_idx = low_i;
                    self_.meta[ty].niche_sentinel = split;
                    self_.meta[ty].niche_mem = nb;
                    return Error.none;
                }
            } else if (s0 || hi0 <= 0x7fffffff) && (s1 || hi1 <= 0x7fffffff) {
                let lo0_s = if s0 { (lo0 as! i32) as i64 } else { lo0 as i64 };
                let hi0_s = if s0 { (hi0 as! i32) as i64 } else { hi0 as i64 };
                let lo1_s = if s1 { (lo1 as! i32) as i64 } else { lo1 as i64 };
                let hi1_s = if s1 { (hi1 as! i32) as i64 } else { hi1 as i64 };
                var matched = false;
                var low_i: u8 = 0;
                var split: u32 = 0;
                var lo_all: i64 = 0;
                var hi_all: i64 = 0;
                if hi0_s < lo1_s { matched = true; low_i = 0; split = lo1; lo_all = lo0_s; hi_all = hi1_s; }
                else if hi1_s < lo0_s { matched = true; low_i = 1; split = lo0; lo_all = lo1_s; hi_all = hi0_s; }
                if matched {
                    let nb: u8 = if lo_all >= -128 && hi_all <= 127 { 1 } else if lo_all >= -32768 && hi_all <= 32767 { 2 } else { 4 };
                    self_.meta[ty].outlined_mask = 0;
                    self_.meta[ty].outlined_computed = 5;
                    self_.meta[ty].niche_null_idx = low_i;
                    self_.meta[ty].niche_sentinel = split;
                    self_.meta[ty].niche_mem = nb | 8;
                    return Error.none;
                }
            }
        }
    }
    let holds, herr = tyHoldsMemory(self_, ty);
    if herr != Error.none { return herr; }
    if !holds {
        self_.meta[ty].outlined_mask = 0;
        self_.meta[ty].outlined_computed = 1;
        return Error.none;
    }
    var min_psize: u32 = 0xffffffff;
    var max_psize: u32 = 0;
    for ci in 0..(cases.len as i64) {
        let pty = self_.variant_payloads[cases.payloads + ci];
        let cerr = computeMemLayout(self_, pty);
        if cerr != Error.none { return cerr; }
        let psz = self_.meta[pty].flat_bytes;
        if psz < min_psize { min_psize = psz; }
        if psz > max_psize { max_psize = psz; }
    }
    if !(max_psize > 24 && (min_psize == 0 || max_psize >= 2 * min_psize + 16)) {
        self_.meta[ty].outlined_mask = 0;
        self_.meta[ty].outlined_computed = 1;
        return Error.none;
    }
    let cap: u32 = if min_psize > 24 { min_psize } else { 24 };
    var mask: u64 = 0;
    for ci in 0..(cases.len as i64) {
        let pty = self_.variant_payloads[cases.payloads + ci];
        let psz = self_.meta[pty].flat_bytes;
        if psz > cap && !self_.meta[pty].recursive_.present {
            mask |= (1 as u64) << (ci as u64);
        }
    }
    self_.meta[ty].outlined_mask = mask;
    if cases.len == 2 {
        let p0 = self_.variant_payloads[cases.payloads];
        let p1 = self_.variant_payloads[cases.payloads + 1];
        if self_.meta[p0].layout.len == 0 && self_.meta[p0].flat_bytes == 0 && ((mask & 2) != 0) {
            self_.meta[ty].outlined_computed = 2;
            self_.meta[ty].niche_null_idx = 0;
            return Error.none;
        }
        if self_.meta[p1].layout.len == 0 && self_.meta[p1].flat_bytes == 0 && ((mask & 1) != 0) {
            self_.meta[ty].outlined_computed = 2;
            self_.meta[ty].niche_null_idx = 1;
            return Error.none;
        }
    }
    self_.meta[ty].outlined_computed = 1;
    return Error.none;
}
// Computes and caches byte size, alignment (1/2/4), plain-memory flag, block bytes,
// and alignment-sorted field/item byte offsets for `ty`.
recursive fn computeMemLayout(self_: Types&, ty: Ty) -> Error {
    if self_.meta[ty].flat_bytes != 0xffffffff && self_.meta[ty].block_bytes != 0xffffffff {
        return Error.none;
    }
    if self_.meta[ty].in_mem_layout {
        return Error.none;
    }
    let _, ferr = flatSlot(self_, ty);
    if ferr != Error.none { return ferr; }
    if self_.meta[ty].flat_bytes != 0xffffffff && self_.meta[ty].block_bytes != 0xffffffff {
        return Error.none;
    }
    let n = self_.node(ty);
    let is_rec = n.tag == Tag.nominal && self_.meta[ty].recursive_.present;
    if is_rec {
        self_.meta[ty].flat_bytes = 4;
        self_.meta[ty].flat_align = 4;
        self_.meta[ty].plain_mem = 2;
        if self_.meta[ty].in_layout { return Error.none; }
    }
    self_.meta[ty].in_mem_layout = true;
    let err = computeMemLayoutBody(self_, ty, n, is_rec);
    self_.meta[ty].in_mem_layout = false;
    return err;
}
recursive fn computeMemLayoutBody(self_: Types&, ty: Ty, n: Node, is_rec: bool) -> Error {
    match n.tag {
        state_provider => {
            let inner = self_.words[n.a + 2];
            let err = computeMemLayout(self_, inner);
            if err != Error.none { return err; }
            self_.meta[ty].flat_bytes = self_.meta[inner].flat_bytes;
            self_.meta[ty].flat_align = self_.meta[inner].flat_align;
            self_.meta[ty].plain_mem = self_.meta[inner].plain_mem;
            self_.meta[ty].block_bytes = self_.meta[inner].block_bytes;
            return Error.none;
        },
        record, tuple => {
            let count = n.b as i64;
            for i in 0..count {
                let fty = if n.tag == Tag.record {
                    self_.words[(n.a as i64) + i * 2 + 1]
                } else {
                    self_.words[(n.a as i64) + i]
                };
                let err = computeMemLayout(self_, fty);
                if err != Error.none { return err; }
            }
            let start = self_.field_byte_offs.len;
            for i in 0..count { self_.field_byte_offs.push(0); }
            var all_plain = true;
            var off: u32 = 0;
            var max_align: u32 = 1;
            for tier in [8 as u8, 4 as u8, 2 as u8, 1 as u8] {
                for i in 0..count {
                    let fty = if n.tag == Tag.record {
                        self_.words[(n.a as i64) + i * 2 + 1]
                    } else {
                        self_.words[(n.a as i64) + i]
                    };
                    let falign = self_.meta[fty].flat_align;
                    if falign != tier { continue; }
                    if self_.meta[fty].plain_mem != 2 { all_plain = false; }
                    let fsize = self_.meta[fty].flat_bytes;
                    if fsize == 0 {
                        self_.field_byte_offs[start + i] = off;
                        continue;
                    }
                    let a = tier as u32;
                    if a > max_align { max_align = a; }
                    off = alignUp(off, a);
                    self_.field_byte_offs[start + i] = off;
                    off += fsize;
                }
            }
            let total = alignUp(off, max_align);
            if all_plain {
                var seq_off: u32 = 0;
                for i in 0..count {
                    let fty = if n.tag == Tag.record {
                        self_.words[(n.a as i64) + i * 2 + 1]
                    } else {
                        self_.words[(n.a as i64) + i]
                    };
                    let fsize = self_.meta[fty].flat_bytes;
                    if fsize > 0 && self_.field_byte_offs[start + i] != seq_off {
                        all_plain = false;
                        break;
                    }
                    seq_off += fsize;
                }
                if seq_off != total { all_plain = false; }
            }
            self_.meta[ty].field_byte_offs = Slot { true, start as u32, count as u32 };
            self_.meta[ty].flat_bytes = total;
            self_.meta[ty].flat_align = max_align as u8;
            self_.meta[ty].plain_mem = if all_plain { 2 } else { 1 };
            self_.meta[ty].block_bytes = total;
            return Error.none;
        },
        nominal => {
            let is_pk, pkerr = computePackedBitfield(self_, ty);
            if pkerr != Error.none { return pkerr; }
            if is_pk {
                let cbytes = self_.meta[ty].packed_carrier_bytes as u32;
                self_.meta[ty].block_bytes = cbytes;
                self_.meta[ty].flat_bytes = cbytes;
                self_.meta[ty].flat_align = if cbytes >= 8 { 8 } else if cbytes >= 4 { 4 } else { cbytes as u8 };
                self_.meta[ty].plain_mem = if cbytes >= 4 { 2 } else { 1 };
                return Error.none;
            }
            let cases, cerr = variants(self_, ty);
            if cerr != Error.none { return cerr; }
            if cases.len == 0 {
                self_.meta[ty].block_bytes = 0;
                if !is_rec {
                    self_.meta[ty].flat_bytes = 0;
                    self_.meta[ty].flat_align = 1;
                    self_.meta[ty].plain_mem = 2;
                }
                return Error.none;
            }
            if cases.len == 1 {
                let pty = self_.variant_payloads[cases.payloads];
                let err = computeMemLayout(self_, pty);
                if err != Error.none { return err; }
                self_.meta[ty].block_bytes = self_.meta[pty].flat_bytes;
                if !is_rec {
                    self_.meta[ty].flat_bytes = self_.meta[pty].flat_bytes;
                    self_.meta[ty].flat_align = self_.meta[pty].flat_align;
                    self_.meta[ty].plain_mem = self_.meta[pty].plain_mem;
                }
                return Error.none;
            }
            if !is_rec && self_.meta[ty].outlined_computed == 2 {
                self_.meta[ty].block_bytes = 4;
                self_.meta[ty].flat_bytes = 4;
                self_.meta[ty].flat_align = 4;
                self_.meta[ty].plain_mem = 2;
                return Error.none;
            }
            if !is_rec && (self_.meta[ty].outlined_computed == 3 || self_.meta[ty].outlined_computed == 5) {
                let nb = (self_.meta[ty].niche_mem & 7) as u32;
                self_.meta[ty].block_bytes = nb;
                self_.meta[ty].flat_bytes = nb;
                self_.meta[ty].flat_align = nb as u8;
                self_.meta[ty].plain_mem = if nb == 4 { 2 } else { 1 };
                return Error.none;
            }
            if !is_rec && self_.meta[ty].outlined_computed == 4 {
                let some_i = 1 - (self_.meta[ty].niche_null_idx as i64);
                let pty = self_.variant_payloads[cases.payloads + some_i];
                let err = computeMemLayout(self_, pty);
                if err != Error.none { return err; }
                self_.meta[ty].block_bytes = self_.meta[pty].flat_bytes;
                self_.meta[ty].flat_bytes = self_.meta[pty].flat_bytes;
                self_.meta[ty].flat_align = self_.meta[pty].flat_align;
                self_.meta[ty].plain_mem = self_.meta[pty].plain_mem;
                return Error.none;
            }
            var max_tag: u32 = 0;
            var max_psize: u32 = 0;
            var max_palign: u32 = 1;
            var all_pplain = true;
            for ci in 0..(cases.len as i64) {
                let ctag = self_.variant_tags[cases.tags + ci];
                if ctag > max_tag { max_tag = ctag; }
                let pty = self_.variant_payloads[cases.payloads + ci];
                let err = computeMemLayout(self_, pty);
                if err != Error.none { return err; }
                let is_out = !is_rec && variantOutlinedBit(self_, ty, ci);
                let psz = if is_out { 4 } else { self_.meta[pty].flat_bytes };
                let pal = if is_out { 4 } else { self_.meta[pty].flat_align as u32 };
                if psz > max_psize { max_psize = psz; }
                if psz > 0 && pal > max_palign { max_palign = pal; }
                if !is_out && self_.meta[pty].plain_mem != 2 { all_pplain = false; }
            }
            var tag_bytes: u32 = 4;
            var sum_align: u32 = 4;
            var sum_size: u32 = 0;
            if max_psize == 0 {
                if max_tag <= 0xff { tag_bytes = 1; }
                else if max_tag <= 0xffff { tag_bytes = 2; }
                sum_align = tag_bytes;
                sum_size = tag_bytes;
            } else if max_palign == 1 {
                if max_tag <= 0xff { tag_bytes = 1; }
                else if max_tag <= 0xffff { tag_bytes = 2; }
                sum_align = tag_bytes;
                sum_size = alignUp(tag_bytes + max_psize, sum_align);
            } else if max_palign == 2 {
                if max_tag <= 0xffff { tag_bytes = 2; }
                sum_align = tag_bytes;
                sum_size = alignUp(tag_bytes + max_psize, sum_align);
            } else if max_palign == 8 {
                tag_bytes = 4;
                sum_align = 8;
                sum_size = alignUp(8 + max_psize, 8);
            } else {
                tag_bytes = 4;
                sum_align = 4;
                sum_size = alignUp(4 + max_psize, 4);
            }
            let bwords, bwerr = blockFlat(self_, ty);
            if bwerr != Error.none { return bwerr; }
            let sum_plain: u8 = if tag_bytes == 4 && sum_align == 4 && all_pplain && wordBytes(bwords) == sum_size { 2 } else { 1 };
            self_.meta[ty].block_bytes = sum_size;
            if !is_rec {
                self_.meta[ty].flat_bytes = sum_size;
                self_.meta[ty].flat_align = sum_align as u8;
                self_.meta[ty].plain_mem = sum_plain;
            }
            return Error.none;
        },
        _ => {
            let words, error = flat(self_, ty);
            if error != Error.none { return error; }
            let bytes = wordBytes(words);
            self_.meta[ty].flat_bytes = bytes;
            self_.meta[ty].flat_align = if bytes == 0 { 1 } else { 4 };
            self_.meta[ty].plain_mem = 2;
            self_.meta[ty].block_bytes = bytes;
            return Error.none;
        },
    }
}
fn blockBytes(self_: Types&, ty: Ty) -> u32, Error {
    let err = computeMemLayout(self_, ty);
    if err != Error.none { return 0, err; }
    return self_.meta[ty].block_bytes, Error.none;
}
// A value's register words: its flat words, or one pointer if boxed.
fn layout(self_: Types&, ty: Ty) -> const ValType[:], Error {
    let rslot = self_.meta[ty].reg_layout;
    if rslot.present { return layoutSlice(self_, rslot), Error.none; }
    let is_boxed, error = boxed(self_, ty);
    if error != Error.none { return self_.layout_words[0..0], error; }
    if is_boxed { return onePointer(self_), Error.none; }
    let fslot, ferr = flatSlot(self_, ty);
    if ferr != Error.none { return self_.layout_words[0..0], ferr; }
    self_.meta[ty].reg_layout = fslot;
    return layoutSlice(self_, fslot), Error.none;
}
// Bytes of a value's flat form in memory.
fn flatBytes(self_: Types&, ty: Ty) -> u32, Error {
    let cached = self_.meta[ty].flat_bytes;
    if cached != 0xffffffff { return cached, Error.none; }
    let err = computeMemLayout(self_, ty);
    if err != Error.none { return 0, err; }
    return self_.meta[ty].flat_bytes, Error.none;
}
fn isPlainMem(self_: Types&, ty: Ty) -> bool, Error {
    if self_.meta[ty].plain_mem != 0 { return self_.meta[ty].plain_mem == 2, Error.none; }
    let err = computeMemLayout(self_, ty);
    if err != Error.none { return false, err; }
    return self_.meta[ty].plain_mem == 2, Error.none;
}
// Tag byte width (1/2/4) and payload byte offset for a multi-constructor nominal.
fn sumTagInfo(self_: Types&, ty: Ty) -> u32, u32, Error {
    let err = computeMemLayout(self_, ty);
    if err != Error.none { return 4, 4, err; }
    let cases, cerr = variants(self_, ty);
    if cerr != Error.none { return 4, 4, cerr; }
    if cases.len <= 1 { return 0, 0, Error.none; }
    if self_.meta[ty].outlined_computed == 2 { return 4, 0, Error.none; }
    var max_tag: u32 = 0;
    var max_psize: u32 = 0;
    var max_palign: u32 = 1;
    for ci in 0..(cases.len as i64) {
        let ctag = self_.variant_tags[cases.tags + ci];
        if ctag > max_tag { max_tag = ctag; }
        let pty = self_.variant_payloads[cases.payloads + ci];
        let is_out = !self_.meta[ty].recursive_.present && variantOutlinedBit(self_, ty, ci);
        let psz = if is_out { 4 } else { self_.meta[pty].flat_bytes };
        let pal = if is_out { 4 } else { self_.meta[pty].flat_align as u32 };
        if psz > max_psize { max_psize = psz; }
        if psz > 0 && pal > max_palign { max_palign = pal; }
    }
    var tag_bytes: u32 = 4;
    if max_psize == 0 || max_palign == 1 {
        if max_tag <= 0xff { tag_bytes = 1; }
        else if max_tag <= 0xffff { tag_bytes = 2; }
    } else if max_palign == 2 {
        if max_tag <= 0xffff { tag_bytes = 2; }
    }
    let payload_off = if max_psize == 0 { tag_bytes } else { alignUp(tag_bytes, max_palign) };
    return tag_bytes, payload_off, Error.none;
}
// Cached byte offset of record field `index` in flat form.
fn recordFieldByteOffset(self_: Types&, ty: Ty, index: i64) -> u32, Error {
    let cached = self_.meta[ty].field_byte_offs;
    if cached.present { return self_.field_byte_offs[(cached.start as i64) + index], Error.none; }
    let err = computeMemLayout(self_, ty);
    if err != Error.none { return 0, err; }
    let slot = self_.meta[ty].field_byte_offs;
    return self_.field_byte_offs[(slot.start as i64) + index], Error.none;
}
// Cached byte offset of tuple item `index` in flat form.
fn tupleItemByteOffset(self_: Types&, ty: Ty, index: i64) -> u32, Error {
    let cached = self_.meta[ty].field_byte_offs;
    if cached.present { return self_.field_byte_offs[(cached.start as i64) + index], Error.none; }
    let err = computeMemLayout(self_, ty);
    if err != Error.none { return 0, err; }
    let slot = self_.meta[ty].field_byte_offs;
    return self_.field_byte_offs[(slot.start as i64) + index], Error.none;
}
// Cached register word offset and width of record field `index`.
fn recordFieldWordSlice(self_: Types&, ty: Ty, index: i64) -> u32, u32, Error {
    var cached = self_.meta[ty].field_word_offs;
    if !cached.present {
        let n = self_.node(ty);
        let count = n.b as i64;
        var offs: u32[>..<] = [];
        var woff: u32 = 0;
        for i in 0..count {
            offs.push(woff);
            let fw, err = layout(self_, self_.words[(n.a as i64) + i * 2 + 1]);
            if err != Error.none { return 0, 0, err; }
            woff += fw.len as u32;
        }
        offs.push(woff);
        let start = self_.field_word_offs.len as u32;
        self_.field_word_offs.append(offs[..]);
        cached = Slot { true, start, (count + 1) as u32 };
        self_.meta[ty].field_word_offs = cached;
    }
    let base = (cached.start as i64) + index;
    let s = self_.field_word_offs[base];
    return s, self_.field_word_offs[base + 1] - s, Error.none;
}
// The flattened machine words of a value of type `ty`: nested values inline,
// as stored in memory.
fn flat(self_: Types&, ty: Ty) -> const ValType[:], Error {
    let slot, error = flatSlot(self_, ty);
    return layoutSlice(self_, slot), error;
}
recursive fn flatSlot(self_: Types&, ty: Ty) -> Slot, Error {
    if self_.meta[ty].layout.present { return self_.meta[ty].layout, Error.none; }
    if self_.meta[ty].in_layout {
        // A nominal reached from its own layout is held by pointer.
        if self_.node(ty).tag == Tag.nominal {
            if !self_.meta[ty].recursive_.present { self_.meta[ty].recursive_ = Slot { true, 0, 0 }; }
            return Slot { true, 0, 1 }, Error.none;
        }
        self_.failure_reason = "recursive data type needs an indirection";
        return Slot {}, Error.unsupported;
    }
    self_.meta[ty].in_layout = true;
    let mark = self_.scratch_layout_len;
    let error = flatWords(self_, ty);
    self_.meta[ty].in_layout = false;
    if error != Error.none { self_.scratch_layout_len = mark; return Slot {}, error; }
    let owned = Slot { true, self_.layout_words.len as u32, (self_.scratch_layout_len - mark) as u32 };
    self_.layout_words.append(self_.scratch_layout[mark..self_.scratch_layout_len]);
    self_.scratch_layout_len = mark;
    if self_.meta[ty].recursive_.present {
        self_.meta[ty].recursive_ = owned;
        self_.meta[ty].layout = Slot { true, 0, 1 };
        return self_.meta[ty].layout, Error.none;
    }
    self_.meta[ty].layout = owned;
    return owned, Error.none;
}
// Pushes the flat words of `ty` on scratch_layout.
recursive fn flatWords(self_: Types&, ty: Ty) -> Error {
    let i32w = wasm::VT_i32;
    let n = self_.node(ty);
    match n.tag {
        unit, never => {},
        boolean, u32_, u8_, i32_, i8_, u16_, i16_ => { self_.pushScratchLayout(i32w); },
        u64_, i64_ => { self_.pushScratchLayout(wasm::VT_i64); },
        f64_ => { self_.pushScratchLayout(wasm::VT_f64); },
        f32_ => { self_.pushScratchLayout(wasm::VT_f32); },
        domain => {
            let c = carrier(self_, ty);
            if c == u64_ || c == i64_ { self_.pushScratchLayout(wasm::VT_i64); }
            else { self_.pushScratchLayout(i32w); }
        },
        tuple => {
            for at in 0..(n.b as i64) {
                let item, error = flatSlot(self_, self_.words[n.a + at]);
                if error != Error.none { return error; }
                pushSlot(self_, item);
            }
        },
        record => {
            for index in 0..(n.b as i64) {
                let item, error = flatSlot(self_, self_.recordField(ty, index).ty);
                if error != Error.none { return error; }
                pushSlot(self_, item);
            }
        },
        // A provider is its implementation closure; a state provider is its
        // initial state.
        function, provider => { self_.pushScratchLayout(i32w); self_.pushScratchLayout(i32w); },
        state_provider => {
            let item, error = flatSlot(self_, self_.words[n.a + 2]);
            if error != Error.none { return error; }
            pushSlot(self_, item);
        },
        nominal => {
            let is_pk, pkerr = computePackedBitfield(self_, ty);
            if pkerr != Error.none { return pkerr; }
            if is_pk {
                if self_.meta[ty].packed_carrier_bytes == 8 { self_.pushScratchLayout(wasm::VT_i64); }
                else { self_.pushScratchLayout(i32w); }
                return Error.none;
            }
            let cases, error = variants(self_, ty);
            if error != Error.none { return error; }
            if cases.len == 1 {
                let item, error = flatSlot(self_, self_.variant_payloads[cases.payloads]);
                if error != Error.none { return error; }
                pushSlot(self_, item);
            } else if cases.len > 1 {
                // Each payload's layout slot, kept on the word scratch.
                let mark = self_.scratch_len;
                for at in 0..(cases.len as i64) {
                    let item, error = flatSlot(self_, self_.variant_payloads[cases.payloads + at]);
                    if error != Error.none { self_.scratch_len = mark; return error; }
                    self_.pushScratch(item.start);
                    self_.pushScratch(item.len);
                }
                let oerr = computeSumOutlining(self_, ty, cases);
                if oerr != Error.none { self_.scratch_len = mark; return oerr; }
                if self_.meta[ty].outlined_computed == 2 || self_.meta[ty].outlined_computed == 3 || self_.meta[ty].outlined_computed == 5 {
                    // 2-variant nullable-pointer, scalar-domain, or disjoint-domain niche: single VT_i32.
                    self_.scratch_len = mark;
                    self_.pushScratchLayout(i32w);
                    return Error.none;
                }
                if self_.meta[ty].outlined_computed == 4 {
                    // 2-variant record/tuple field niche: reuse payload's exact register words.
                    let some_i = 1 - (self_.meta[ty].niche_null_idx as i64);
                    let pstart = self_.scratch[mark + some_i * 2];
                    let plen = self_.scratch[mark + some_i * 2 + 1];
                    self_.scratch_len = mark;
                    pushSlot(self_, Slot { true, pstart, plen });
                    return Error.none;
                }
                self_.pushScratchLayout(i32w);
                var width: i64 = 0;
                for at in 0..(cases.len as i64) {
                    if !self_.meta[ty].recursive_.present && variantOutlinedBit(self_, ty, at) {
                        self_.scratch[mark + at * 2] = 0;
                        self_.scratch[mark + at * 2 + 1] = 1;
                    }
                    let len = self_.scratch[mark + at * 2 + 1] as i64;
                    width = max(width, len);
                }
                for position in 0..width {
                    var all_f32 = true;
                    var all_f64 = true;
                    var any_wide = false;
                    var any_present = false;
                    var any_v128 = false;
                    for at in 0..(cases.len as i64) {
                        let start = self_.scratch[mark + at * 2];
                        let len = self_.scratch[mark + at * 2 + 1];
                        if position < len {
                            any_present = true;
                            let kind = self_.layout_words[start + position];
                            if kind != wasm::VT_f32 { all_f32 = false; }
                            if kind != wasm::VT_f64 { all_f64 = false; }
                            if kind == wasm::VT_i64 || kind == wasm::VT_f64 { any_wide = true; }
                            if kind == wasm::VT_v128 { any_v128 = true; }
                        }
                    }
                    if any_v128 {
                        self_.scratch_len = mark;
                        self_.failure_reason = "SIMD payload in a sum type";
                        return Error.unsupported;
                    }
                    if any_present && all_f64 { self_.pushScratchLayout(wasm::VT_f64); }
                    else if any_wide { self_.pushScratchLayout(wasm::VT_i64); }
                    else if any_present && all_f32 { self_.pushScratchLayout(wasm::VT_f32); }
                    else { self_.pushScratchLayout(i32w); }
                }
                self_.scratch_len = mark;
            }
        },
        // Owner handles: (slot, generation); views add (start, length),
        // element references and links add an index.
        array, packed, seq => { self_.pushScratchLayout(i32w); self_.pushScratchLayout(i32w); },
        view => { for at in 0..4 { self_.pushScratchLayout(i32w); } },
        ref, link => { for at in 0..3 { self_.pushScratchLayout(i32w); } },
        cell => { self_.pushScratchLayout(i32w); },
    }
    return Error.none;
}
fn pushSlot(self_: Types&, slot: Slot) {
    for at in 0..(slot.len as i64) { self_.pushScratchLayout(self_.layout_words[slot.start + at]); }
}

fn isContainer(tag: Tag) -> bool {
    match tag {
        array, packed, seq, ref, view, link => { return true; },
        _ => { return false; },
    }
}
