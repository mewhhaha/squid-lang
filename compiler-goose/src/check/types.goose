// Dense owned types with chronological, non-collapsing substitution history.
namespace squid_check_types;
namespace effects = squid_check_effects;
namespace types = squid_check_types;
namespace err = squid_error;
namespace ast = squid_parse_ast;
namespace opt = squid_support;
namespace buffers = squid_support_pooled_buffer;
namespace maps = squid_support_pooled_map;
import check.effects;
import check.type_store_packet;
import parse.ast;
import reuse.composite_resolution_cache;
import reuse.epoch_resolution_cache;
import support.error;
import support.native;
import support.option;
import support.pooled_buffer;
import support.pooled_map;
import support.structural_adapters;
import work_counters;

import support.structural;
import std;
import dictionary;
import .type_store_snapshot;
type Error = err::Error;
type Id = u32;
type Cursor = u32;
type UsageKind = ast::UsageKind;
let absent: Id = 0; let unit: Id = 1; let boolean: Id = 2;
let u32_type: Id = 3; let f32_type: Id = 4;
let u8_type: Id = 5; let i32_type: Id = 6; let u64_type: Id = 7; let i64_type: Id = 8; let f64_type: Id = 9;
let i8_type: Id = 10; let u16_type: Id = 11; let i16_type: Id = 12;
let never: Id = 13;
let builtin_count: i64 = (never as i64) + 1;
let none: u32 = 0xffffffff;
let opaque_name_bit: u32 = 0x80000000;
enum Tag { absent, unit, boolean, unsigned32, floating32, never, variable, function, product, record, nominal, array, list, cursor, type_constructor, resolver, provider, state_provider, projection, scoped, instance_selection, erased_proof, forall, existential, bound, rigid, usage, instance_version, unsigned8, signed32, unsigned64, signed64, floating64, signed8, unsigned16, signed16 }
struct Node { tag: Tag, closed_height: u8 = 0, closed_generation: u16 = 0, a: u32 = 0, b: u32 = 0, c: u32 = 0 }
struct NominalIdentity { unit: u32, decl: u32 }
struct List { start: u32 = 0, len: u32 = 0 }
struct Field { name: u32, ty: Id }
struct Operation { identity: NominalIdentity, arguments: List = List {..}, instance: NominalIdentity = NominalIdentity { 0, 0 , ..} }
let foreign_operation: effects::Label = 1;
let builtin_state_read = NominalIdentity { 0xffffffff, 1 , ..};
let builtin_state_write = NominalIdentity { 0xffffffff, 2 , ..};
let effect_set_identity = NominalIdentity { 0xffffffff, 3 , ..};
let effect_descriptor_identity = NominalIdentity { 0xffffffff, 4 , ..};
struct Scheme { root: Id = absent, variables: List = List {..}, row_variables: List = List {..}, closed_rows: List = List {..}, obligations: List = List {..}, generative: List = List {..} }
struct ClosedCovariant { root: Id, closed_rows: List }
enum Operator { none, add, sub, mul, div, rem, equal, not_equal, less, less_equal, greater, greater_equal, bit_and, bit_or, bit_xor, shift_left, shift_right }
enum ObligationKind { arithmetic, ordered, equality, integer, field, writable_field, dispatch, result_dispatch, effect_operation, effect_handler, receiver, update, type_rep, effect_rep, type_head, collection, callee_use, type_eq, contract }
struct Obligation {
    ty: Id, kind: ObligationKind, source: u32, name: u32 = 0, result: Id = 0,
    other: Id = 0, signature: Id = 0, operator: Operator = Operator.none,
    identity: NominalIdentity = NominalIdentity { 0, 0 , ..}, explicit: bool = false,
    qualification_span: opt::Option<ast::Span>   = opt::Option<ast::Span> { false, default<ast::Span>() , ..},
    qualification_unit: u32 = 0,
}
struct Version { variable: u32, replacement: Id, position: Cursor, previous: u32, next: u32 = none }
struct Variable { first: u32 = none, last: u32 = none, region: bool = false, row_effect: effects::Id = none, principal: Id = absent }
struct Mark { nodes: i64, extra: i64, variables: i64, versions: i64, operations: i64, effects: effects::Mark }
struct ProjectionResolution { root: Id, at: Cursor, depth: u32 }
struct OperationKey { identity: NominalIdentity, instance: NominalIdentity, arity: u32, shape: u64 }
struct OperationChain { first: effects::Label, last: effects::Label }
struct OperationLink { next: effects::Label = none, previous: effects::Label = none, shape: u64 = 0 }
struct RowCertificate { generation: u16 = 0, argument_height: u8 = 0, has_arguments: bool = false }
struct ClosedRow { row: effects::Id = 0, generation: u16 = 0, argument_height: u8 = 0, has_arguments: bool = false }
struct OperationRow { row: effects::Id = 0, result: effects::Id = 0, at: Cursor = 0, depth: i64 = 0, limit: i64 = 0, mutation: u64 = 0xffffffffffffffff, effects: u64 = 0xffffffffffffffff }

struct Store {lease:u32=0,owner_generation:u64=0,
nodes:Table_nodes& =inactive_nodes,
extra:Table_extra& =inactive_extra,
variables:Table_variables& =inactive_variables,
versions:Table_versions& =inactive_versions,
operations:Table_operations& =inactive_operations,
operation_links:Table_operation_links& =inactive_operation_links,
occurs_seen:Table_occurs_seen& =inactive_occurs_seen,
closed_row_index:Table_closed_row_index& =inactive_closed_row_index,
closed_operation_index:Table_closed_operation_index& =inactive_closed_operation_index,
variable_views:Map_variable_views& =inactive_variable_views,
associated_equations:Map_associated_equations& =inactive_associated_equations,
projection_resolutions:Map_projection_resolutions& =inactive_projection_resolutions,
operation_chains:Map_operation_chains& =inactive_operation_chains,
effects:effects::Store& =inactive_effects,
resolved:squid_reuse_epoch_resolution_cache::Cache& =inactive_resolved,
composites:squid_reuse_composite_resolution_cache::Cache& =inactive_composites,
owner_id:(u64)& =inactive_scalars.owner_id,
use_closed_rows:(bool)& =inactive_scalars.use_closed_rows,
closed_rows:(ClosedRow[4])& =inactive_scalars.closed_rows,
use_operation_rows:(bool)& =inactive_scalars.use_operation_rows,
operation_rows:(OperationRow[64])& =inactive_scalars.operation_rows,
has_usage_types:(bool)& =inactive_scalars.has_usage_types,
has_rank_types:(bool)& =inactive_scalars.has_rank_types,
next_rigid_scope:(u32)& =inactive_scalars.next_rigid_scope,
use_closed_graphs:(bool)& =inactive_scalars.use_closed_graphs,
has_proof_kinds:(bool)& =inactive_scalars.has_proof_kinds,
has_projections:(bool)& =inactive_scalars.has_projections,
has_tuple_fields:(bool)& =inactive_scalars.has_tuple_fields,
projection_limit:(i64)& =inactive_scalars.projection_limit,
projection_steps:(i64)& =inactive_scalars.projection_steps,
resolution_depth_limit:(i64)& =inactive_scalars.resolution_depth_limit,
projection_exhausted:(bool)& =inactive_scalars.projection_exhausted,
projection_resolution_types:(u64)& =inactive_scalars.projection_resolution_types,
projection_resolution_rows:(u64)& =inactive_scalars.projection_resolution_rows,
projection_resolution_limit:(i64)& =inactive_scalars.projection_resolution_limit,
closed_generation:(u16)& =inactive_scalars.closed_generation,
closed_effect_physical_epoch:(u64)& =inactive_scalars.closed_effect_physical_epoch,
mutation_epoch:(u64)& =inactive_scalars.mutation_epoch,
occurs_steps:(u64)& =inactive_scalars.occurs_steps,
normalization:(squid_work_counters::Normalization)& =inactive_scalars.normalization,
resolution_steps:(u64)& =inactive_scalars.resolution_steps,
occurs_generation:(u32)& =inactive_scalars.occurs_generation,
use_resolution_cache:(bool)& =inactive_scalars.use_resolution_cache,
use_composite_cache:(bool)& =inactive_scalars.use_composite_cache,
composite_min_growth:(i64)& =inactive_scalars.composite_min_growth,
use_operation_shapes:(bool)& =inactive_scalars.use_operation_shapes,
operation_shape_generation:(u16)& =inactive_scalars.operation_shape_generation,
operation_shape_enabled:(bool)& =inactive_scalars.operation_shape_enabled,
}
struct Options { resolution_cache: bool = true, closed_graphs: bool = false, composite_cache: bool = true, composite_min_growth: i64 = 4 }



inline fn node(self_: const Store&, id: Id) -> Node { return self_.nodes.items[id]; }
inline fn list(self_: const Store&, span: List) -> const Id[:] { return self_.extra.items[span.start..span.start + span.len]; }
fn saveList(self_: Store&, values: const Id[:]) -> List, Error {
    if values.len > none - self_.extra.len { return List {..}, Error.type_limit; }
    let start = self_.extra.len as u32;
    if values.len != 0 { self_.extra.append(values); }
    if self_.extra.failure!=Error.none {return default<List>(),self_.extra.failure;}
    return List { start, values.len as u32 , ..}, Error.none;
}
fn tick(self_: Store&) { if self_.mutation_epoch != 0xffffffffffffffff { self_.mutation_epoch += 1; } }
inline fn invalidateClosedGraphs(self_: Store&) { if self_.closed_generation != 0xffff { self_.closed_generation += 1; } }
inline fn synchronizeClosedGraphs(self_: Store&) {
    if self_.closed_effect_physical_epoch == self_.effects.physical_epoch { return; }
    invalidateClosedGraphs(self_); self_.closed_effect_physical_epoch = self_.effects.physical_epoch;
}
fn replaceListItem(self_: Store&, span: List, index: i64, value: Id) {
    assert(index < span.len && value < self_.nodes.len); let slot = span.start + index;
    if self_.extra.items[slot] == value { return; } self_.extra.items[slot] = value;
    invalidateClosedGraphs(self_); tick(self_);
}
inline fn isVar(tag: Tag) -> bool {
    match tag { variable => { return true; }, _ => { return false; } }
}
inline fn isForall(tag: Tag) -> bool {
    match tag { forall => { return true; }, _ => { return false; } }
}
inline fn isNominal(tag: Tag) -> bool {
    match tag { nominal => { return true; }, _ => { return false; } }
}
inline fn isArray(tag: Tag) -> bool {
    match tag { array => { return true; }, _ => { return false; } }
}
fn add(self_: Store&, value: Node) -> Id, Error {
    if self_.nodes.len == none { return 0, Error.type_limit; }
    let id = self_.nodes.len as u32; var owned = value;
    if self_.use_closed_graphs {
        match value.tag {
            variable, absent, bound, rigid, forall, existential, projection => {
                owned.closed_height = 0;
                owned.closed_generation = self_.closed_generation;
            },
            function => {
                synchronizeClosedGraphs(self_);
                let gen = self_.closed_generation;
                if value.c == 0 {
                    let epoch = self_.effects.physical_epoch;
                    let active = gen != 0xffff && epoch != 0xffffffffffffffff && self_.closed_effect_physical_epoch == epoch;
                    let ha = childClosedHeight(self_.nodes.items, active, gen, value.a);
                    var h: u8 = 0;
                    if ha != 0 {
                        let hb = childClosedHeight(self_.nodes.items, active, gen, value.b);
                        if hb != 0 {
                            let m = max(ha, hb);
                            if m < 255 { h = m + 1; }
                        }
                    }
                    owned.closed_height = h;
                } else if self_.effects.rows.items[value.c].tail != effects::Tail.closed {
                    owned.closed_height = 0;
                } else {
                    owned.closed_height = closedNodeHeight(self_, value);
                }
                owned.closed_generation = gen;
            },
            usage => {
                synchronizeClosedGraphs(self_);
                let gen = self_.closed_generation;
                var h: u8 = 0;
                if value.c == 0 {
                    let epoch = self_.effects.physical_epoch;
                    let active = gen != 0xffff && epoch != 0xffffffffffffffff && self_.closed_effect_physical_epoch == epoch;
                    let ha = childClosedHeight(self_.nodes.items, active, gen, value.a);
                    if ha != 0 && ha < 255 { h = ha + 1; }
                }
                owned.closed_height = h;
                owned.closed_generation = gen;
            },
            nominal => {
                synchronizeClosedGraphs(self_);
                let gen = self_.closed_generation;
                let extra = self_.extra.items;
                let base = value.c as i64;
                let count = extra[base] as i64;
                if count == 0 {
                    owned.closed_height = 1;
                } else {
                    let epoch = self_.effects.physical_epoch;
                    let active = gen != 0xffff && epoch != 0xffffffffffffffff && self_.closed_effect_physical_epoch == epoch;
                    let nodes = self_.nodes.items;
                    var h: u8 = 0;
                    var ok_closed = true;
                    for child in extra[base + 1..base + 1 + count] {
                        let ch = childClosedHeight(nodes, active, gen, child);
                        if ch == 0 { ok_closed = false; break; }
                        if ch > h { h = ch; }
                    }
                    owned.closed_height = if ok_closed && h < 255 { h + 1 } else { 0 };
                }
                owned.closed_generation = gen;
            },
            array, list, cursor, resolver => {
                synchronizeClosedGraphs(self_);
                let gen = self_.closed_generation;
                let epoch = self_.effects.physical_epoch;
                let active = gen != 0xffff && epoch != 0xffffffffffffffff && self_.closed_effect_physical_epoch == epoch;
                let ha = childClosedHeight(self_.nodes.items, active, gen, value.a);
                owned.closed_height = if ha != 0 && ha < 255 { ha + 1 } else { 0 };
                owned.closed_generation = gen;
            },
            type_constructor, instance_version, erased_proof => {
                synchronizeClosedGraphs(self_);
                owned.closed_height = 1;
                owned.closed_generation = self_.closed_generation;
            },
            _ => {
                synchronizeClosedGraphs(self_);
                owned.closed_height = closedNodeHeight(self_, value);
                owned.closed_generation = self_.closed_generation;
            },
        }
    }
    self_.nodes.push(owned);if err::failed(self_.nodes.failure) {return 0,self_.nodes.failure;} return id, Error.none;
}
fn formalRowKey(binder: Id) -> u32, Error {
    if binder == 0 || binder >= effects::formal_key_bit { return 0, Error.type_limit; }
    return effects::formal_key_bit | binder, Error.none;
}
fn rowKeyFormal(key: u32) -> opt::Option<Id> {
    if key & effects::formal_key_bit == 0 { return opt::Option<Id> { false, 0 , ..}; }
    return opt::Option<Id> { true, key & ~effects::formal_key_bit , ..};
}
fn effectError(error: Error) -> Error { if error == Error.effect_limit { return Error.type_limit; } return error; }
fn numericBuiltin(name: const u8[:]) -> Id {
    if name == "U32" { return u32_type; }
    if name == "F32" { return f32_type; }
    if name == "U8" { return u8_type; }
    if name == "I32" { return i32_type; }
    if name == "U64" { return u64_type; }
    if name == "I64" { return i64_type; }
    if name == "F64" { return f64_type; }
    if name == "I8" { return i8_type; }
    if name == "U16" { return u16_type; }
    if name == "I16" { return i16_type; }
    return absent;
}
fn isNumeric(tag: Tag) -> bool {
    match tag {
        unsigned32, floating32, unsigned8, signed32, unsigned64, signed64, floating64, signed8, unsigned16, signed16 => { return true; },
        _ => { return false; },
    }
}
fn isInteger(tag: Tag) -> bool {
    match tag {
        unsigned32, unsigned8, signed32, unsigned64, signed64, signed8, unsigned16, signed16 => { return true; },
        _ => { return false; },
    }
}
fn isNumericId(id: Id) -> bool { return id >= u32_type && id < never; }
fn numericName(id: Id) -> const u8[:] {
    match id {
        u32_type => { return "U32"; }, f32_type => { return "F32"; },
        u8_type => { return "U8"; }, i32_type => { return "I32"; },
        u64_type => { return "U64"; }, i64_type => { return "I64"; },
        f64_type => { return "F64"; },
        i8_type => { return "I8"; }, u16_type => { return "U16"; }, i16_type => { return "I16"; },
        _ => { return ""; },
    }
}
// Like the array and function receiver IDs, this one belongs only to
// the prelude. Its members supply default implementations for cursors.
let iterable_receiver: u32 = none - 4;
fn receiverIdentity(value: Node) -> opt::Option<NominalIdentity> {
    match value.tag {
        nominal => { return opt::Option<NominalIdentity> { true, NominalIdentity { value.a, value.b , ..} , ..}; },
        unsigned32 => { return opt::Option<NominalIdentity> { true, NominalIdentity { 0, u32_type , ..} , ..}; },
        floating32 => { return opt::Option<NominalIdentity> { true, NominalIdentity { 0, f32_type , ..} , ..}; },
        unsigned8 => { return opt::some(NominalIdentity { 0, u8_type, .. }); },
        signed32 => { return opt::some(NominalIdentity { 0, i32_type, .. }); },
        unsigned64 => { return opt::some(NominalIdentity { 0, u64_type, .. }); },
        signed64 => { return opt::some(NominalIdentity { 0, i64_type, .. }); },
        floating64 => { return opt::some(NominalIdentity { 0, f64_type, .. }); },
        signed8 => { return opt::some(NominalIdentity { 0, i8_type, .. }); },
        unsigned16 => { return opt::some(NominalIdentity { 0, u16_type, .. }); },
        signed16 => { return opt::some(NominalIdentity { 0, i16_type, .. }); },
        boolean => { return opt::Option<NominalIdentity> { true, NominalIdentity { 0, boolean , ..} , ..}; },
        unit => { return opt::Option<NominalIdentity> { true, NominalIdentity { 0, unit , ..} , ..}; },
        array => { return opt::Option<NominalIdentity> { true, NominalIdentity { 0, none , ..} , ..}; },
        list => { return opt::Option<NominalIdentity> { true, NominalIdentity { 0, none - 1 , ..} , ..}; },
        cursor => { return opt::Option<NominalIdentity> { true, NominalIdentity { 0, none - 2 , ..} , ..}; },
        function => { return opt::Option<NominalIdentity> { true, NominalIdentity { 0, none - 3 , ..} , ..}; },
        _ => { return opt::Option<NominalIdentity> { false, default<NominalIdentity>() , ..}; },
    }
}
let tuple_fields_decl: u32 = 41;
fn isTupleFields(unit_:u32,decl:u32)->bool {return unit_==none && decl==tuple_fields_decl;}
// The compiler-owned projection stores the source shape, mapper, and the
// mapper parameters that are independent at each position.
fn validTupleFieldsArguments(nodes: const Node[:], arguments: const Id[:]) -> bool {
    if arguments.len != 3 { return false; }
    let mapper = nodes[arguments[1]];
    let parameters = nodes[arguments[2]];
    return mapper.tag == Tag.function && (parameters.tag == Tag.product || parameters.tag == Tag.unit);
}
fn compilerNominalArity(identity: NominalIdentity) -> opt::Option<u32> {
    if identity.unit != none { return opt::Option<u32> { false, 0 , ..}; }
    if identity.decl >= 0x10000000 && identity.decl < 0x80000000 { return opt::Option<u32> { true, 0 , ..}; }
    match identity.decl {
        3, 4, 16 => { return opt::Option<u32> { true, 0 , ..}; },
        5, 9, 20, 21, 22, 23, 24, 25 => { return opt::Option<u32> { true, 1 , ..}; },
        6, tuple_fields_decl => { return opt::Option<u32> { true, 3 , ..}; },
        8, 17, 18, 26, 27, 28 => { return opt::Option<u32> { true, 2 , ..}; },
        _ => { return opt::Option<u32> { false, 0 , ..}; },
    }
}
// A zero height carries no proof. Read the store epochs only when a node
// actually offers a certificate to validate.
inline fn closedHeightForNode(self_: const Store&, id: Id, value: Node) -> u8 {
    var height = value.closed_height;
    if id <= never {
        if id == absent { return 0; }
        height = 1;
    } else if height == 0 || value.closed_generation != self_.closed_generation {
        return 0;
    }
    if !self_.use_closed_graphs || self_.closed_generation == 0xffff { return 0; }
    let epoch = self_.effects.physical_epoch;
    if epoch == 0xffffffffffffffff || self_.closed_effect_physical_epoch != epoch { return 0; }
    return height;
}
inline fn closedHeight(self_: const Store&, id: Id) -> u8 {
    if id <= never { return closedHeightForNode(self_, id, default<Node>()); }
    // A disabled store offers no certificates, including for opaque IDs.
    if !self_.use_closed_graphs { return 0; }
    return closedHeightForNode(self_, id, node(self_, id));
}
inline fn knownClosed(self_: const Store&, id: Id) -> bool { return closedHeight(self_, id) != 0; }
fn spanSlot(labels: effects::List) -> i64 { return ((labels.start ^ (labels.start >> 8) ^ labels.len) % 4) as i64; }
fn closedRow(self_: const Store&, id: effects::Id) -> opt::Option<ClosedRow> {
    if !self_.use_closed_rows || !self_.use_closed_graphs || self_.closed_generation == 0xffff || self_.effects.physical_epoch == 0xffffffffffffffff || self_.closed_effect_physical_epoch != self_.effects.physical_epoch { return opt::Option<ClosedRow> { false, ClosedRow {..} , ..}; }
    var value = self_.closed_rows[id % self_.closed_rows.len];
    if id < self_.closed_row_index.len {
        let proof = self_.closed_row_index.items[id];
        value = ClosedRow { id, proof.generation, proof.argument_height, proof.has_arguments , ..};
    }
    if value.row == id && value.generation == self_.closed_generation { return opt::Option<ClosedRow> { true, value , ..}; }
    let labels = row(self_, id).labels; let shared = self_.closed_rows[spanSlot(labels)];
    if shared.generation != self_.closed_generation || shared.row >= self_.effects.rows.len { return opt::Option<ClosedRow> { false, ClosedRow {..} , ..}; }
    let old = row(self_, shared.row).labels;
    if old.start == labels.start && old.len == labels.len { return opt::Option<ClosedRow> { true, ClosedRow { id, shared.generation, shared.argument_height, shared.has_arguments , ..} , ..}; }
    return opt::Option<ClosedRow> { false, ClosedRow {..} , ..};
}
fn saveClosedRow(self_: Store&, id: effects::Id, height: u8, has_arguments: bool) {
    if !self_.use_closed_rows || !self_.use_closed_graphs || self_.closed_generation == 0xffff || self_.effects.physical_epoch == 0xffffffffffffffff || self_.closed_effect_physical_epoch != self_.effects.physical_epoch { return; }
    if id < self_.closed_row_index.len { self_.closed_row_index.items[id] = RowCertificate { self_.closed_generation, height, has_arguments , ..}; }
    let slot = spanSlot(row(self_, id).labels);
    if self_.closed_rows[slot].generation == self_.closed_generation && self_.closed_rows[slot].row != id { self_.normalization.closed_row_evictions += 1; }
    self_.closed_rows[slot] = ClosedRow { id, self_.closed_generation, height, has_arguments , ..};
}
fn closedOperation(self_: const Store&, label: effects::Label) -> opt::Option<RowCertificate> {
    if !self_.use_closed_rows || !self_.use_closed_graphs || self_.closed_generation == 0xffff || self_.effects.physical_epoch == 0xffffffffffffffff || self_.closed_effect_physical_epoch != self_.effects.physical_epoch || label >= self_.closed_operation_index.len { return opt::Option<RowCertificate> { false, RowCertificate {..} , ..}; }
    let proof = self_.closed_operation_index.items[label];
    return opt::Option<RowCertificate> { proof.generation == self_.closed_generation, proof , ..};
}
fn saveClosedOperation(self_: Store&, label: effects::Label, height: u8, has_arguments: bool) {
    if !self_.use_closed_rows || !self_.use_closed_graphs || self_.closed_generation == 0xffff || self_.effects.physical_epoch == 0xffffffffffffffff || self_.closed_effect_physical_epoch != self_.effects.physical_epoch || label >= self_.closed_operation_index.len { return; }
    self_.closed_operation_index.items[label] = RowCertificate { self_.closed_generation, height, has_arguments , ..};
}
fn closedRowHeight(self_: Store&, id: effects::Id) -> u8 {
    let value = self_.effects.node(id);
    if value.tail != effects::Tail.closed { return 0; }
    if value.labels.len == 0 { return 1; }
    let cached = closedRow(self_, id);
    if cached.present { if cached.value.argument_height == 255 { return 0; } return cached.value.argument_height + 1; }
    var height: u8 = 0; var has_arguments = false;
    for label in self_.effects.list(value.labels) {
        if label >= self_.operations.len { return 0; }
        let proof = closedOperation(self_, label);
        if proof.present { height = max(height, proof.value.argument_height); has_arguments = has_arguments || proof.value.has_arguments; continue; }
        let instance = self_.operations.items[label].instance;
        if instance.unit == 0 && instance.decl != 0 { return 0; }
        var operation_height: u8 = 0;
        for arg in list(self_, self_.operations.items[label].arguments) {
            has_arguments = true; let argument_height = closedHeight(self_, arg);
            if argument_height == 0 { return 0; }
            height = max(height, argument_height); operation_height = max(operation_height, argument_height);
        }
        saveClosedOperation(self_, label, operation_height, self_.operations.items[label].arguments.len != 0);
    }
    saveClosedRow(self_, id, height, has_arguments);
    if height == 255 { return 0; } return height + 1;
}
inline fn childClosedHeight(nodes: const Node[:], active: bool, gen: u16, id: Id) -> u8 {
    if !active { return 0; }
    if id <= never {
        if id == absent { return 0; }
        return 1;
    }
    let n .= nodes[id];
    if n.closed_generation != gen { return 0; }
    return n.closed_height;
}
fn closedNodeHeight(self_: Store&, value: Node) -> u8 {
    match value.tag {
        absent, variable, forall, existential, bound, rigid, projection => { return 0; },
        _ => {},
    }
    var height: u8 = 0;
    let gen = self_.closed_generation;
    let epoch = self_.effects.physical_epoch;
    let active = self_.use_closed_graphs && gen != 0xffff && epoch != 0xffffffffffffffff && self_.closed_effect_physical_epoch == epoch;
    let nodes = self_.nodes.items;
    match value.tag {
        function, provider => {
            var row_height: u8 = 1;
            if value.c != 0 {
                let r .= self_.effects.rows.items[value.c];
                if r.tail != effects::Tail.closed { return 0; }
                if r.labels.len != 0 {
                    row_height = closedRowHeight(self_, value.c);
                    if row_height == 0 { return 0; }
                }
            }
            height = childClosedHeight(nodes, active, gen, value.a); if height == 0 { return 0; } height = max(height, row_height);
            match value.tag {
                function => { let result = childClosedHeight(nodes, active, gen, value.b); if result == 0 { return 0; } height = max(height, result); },
                _ => {},
            }
        },
        usage => {
            if value.c != 0 { return 0; }
            height = childClosedHeight(nodes, active, gen, value.a); if height == 0 { return 0; }
        },
        scoped => {
            if value.b == 0 { return 0; }
            height = childClosedHeight(nodes, active, gen, value.a); if height == 0 { return 0; }
        },
        array, list, cursor, resolver => {
            height = childClosedHeight(nodes, active, gen, value.a); if height == 0 { return 0; }
        },
        state_provider => {
            let h0 = childClosedHeight(nodes, active, gen, value.a); if h0 == 0 { return 0; }
            let h1 = childClosedHeight(nodes, active, gen, value.b); if h1 == 0 { return 0; }
            let h2 = childClosedHeight(nodes, active, gen, value.c); if h2 == 0 { return 0; }
            height = max(max(h0, h1), h2);
        },
        product => {
            let extra = self_.extra.items;
            for child in extra[value.a..value.a + value.b] { let child_height = childClosedHeight(nodes, active, gen, child); if child_height == 0 { return 0; } height = max(height, child_height); }
        },
        record => {
            let extra = self_.extra.items;
            let base = value.a as i64;
            for index in 0..(value.b as i64) { let child_height = childClosedHeight(nodes, active, gen, extra[base + index * 2 + 1]); if child_height == 0 { return 0; } height = max(height, child_height); }
        },
        nominal, instance_selection => {
            let extra = self_.extra.items;
            let base = value.c as i64;
            let count = extra[base] as i64;
            for child in extra[base + 1..base + 1 + count] { let child_height = childClosedHeight(nodes, active, gen, child); if child_height == 0 { return 0; } height = max(height, child_height); }
        },
        _ => {},
    }
    if height == 255 { return 0; } return height + 1;
}
fn boundType(self_: Store&, ordinal: u32, sort: u32) -> Id, Error { self_.has_rank_types = true; return add(self_, Node { tag: Tag.bound, a: ordinal, b: sort , ..}); }
fn rigidScope(self_: Store&) -> u32, Error {
    if self_.next_rigid_scope == none { return 0, Error.type_limit; }
    let scope = self_.next_rigid_scope; self_.next_rigid_scope += 1; return scope, Error.none;
}
fn rigid(self_: Store&, scope: u32, ordinal: u32, sort: u32) -> Id, Error { self_.has_rank_types = true; return add(self_, Node { tag: Tag.rigid, a: scope, b: ordinal, c: sort , ..}); }
fn containsRigid(self_: Store&, root: Id, scope: u32) -> bool, Error { return false, Error.none; }
fn freeBound(self_: Store&, root: Id) -> bool, Error { return false, Error.none; }
fn increment(value: u64&) { if value != 0xffffffffffffffff { value += 1; } }
// The principal view exists for the whole lifetime of its binder. Only
// historical views need the (variable, cursor) dictionary.
fn newVariable(self_: Store&, variable: Variable) -> Id, Error {
    if self_.variables.len >= none { return 0, Error.type_limit; }
    let index = self_.variables.len as u32;
    self_.variables.push(variable);
    if self_.variables.failure != Error.none { return 0, self_.variables.failure; }
    increment(self_.normalization.type_binders_created);
    let id, error = add(self_, Node { tag: Tag.variable, a: index, ..});
    if error != Error.none { self_.variables.pop(); return 0, error; }
    self_.variables.items[index].principal = id;
    increment(self_.normalization.variable_views_created);
    return id, Error.none;
}
fn fresh(self_: Store&) -> Id, Error { return newVariable(self_, Variable {..}); }
recursive fn rowType(self_: Store&, root: Id) -> effects::Id, Error {
    let resolved, error = resolve(self_, root, 0); if error != Error.none { return 0, error; } let leaf = node(self_, resolved);
    if leaf.tag == Tag.variable && self_.variables.items[leaf.a].row_effect != none { return self_.variables.items[leaf.a].row_effect, Error.none; }
    if (leaf.tag == Tag.bound && leaf.b == 1 && leaf.c == 0) || (leaf.tag == Tag.rigid && leaf.c == 1) {
        let id, error = self_.effects.row([], effects::Tail.formal { resolved , ..}); return id, effectError(error);
    }
    return 0, Error.type_mismatch;
}
fn rowIdentity(self_: const Store&, root: Id) -> bool {
    if root >= self_.nodes.len { return false; } let leaf = node(self_, head(self_, root, 0));
    match leaf.tag { variable => { return self_.variables.items[leaf.a].row_effect != none; }, bound => { return leaf.b == 1 && leaf.c == 0; }, rigid => { return leaf.c == 1; }, _ => { return false; }, }
}
fn regionIdentity(self_: const Store&, root: Id) -> bool {
    if root >= self_.nodes.len { return false; } let leaf = node(self_, head(self_, root, 0));
    match leaf.tag { variable => { return self_.variables.items[leaf.a].region; }, bound => { return leaf.b == 2; }, rigid => { return leaf.c == 2; }, _ => { return false; }, }
}
fn usage(self_: Store&, payload: Id, kind: UsageKind, region: Id) -> Id, Error {
    if payload == absent || payload >= self_.nodes.len || node(self_, head(self_, payload, 0)).tag == Tag.erased_proof { return 0, Error.type_mismatch; }
    let loan = kind == ast::usagekind_borrow || kind == ast::usagekind_borrow_mut;
    if loan != (region != 0) || (loan && !regionIdentity(self_, region)) { return 0, Error.type_mismatch; }
    self_.has_usage_types = true; return add(self_, Node { tag: Tag.usage, a: payload, b: kind as u32, c: region , ..});
}
fn proofKind(self_: Store&) -> Id, Error { let marker, error = add(self_, Node { Tag.erased_proof , ..}); if error != Error.none { return 0, error; } self_.has_proof_kinds = true; return marker, Error.none; }
fn dataKind(self_: const Store&, root: Id) -> Error {
    if self_.has_rank_types && (regionIdentity(self_, root) || rowIdentity(self_, root)) { return Error.type_mismatch; }
    if self_.has_proof_kinds && node(self_, head(self_, root, 0)).tag == Tag.erased_proof { return Error.type_mismatch; }
    return Error.none;
}
fn variableView(self_: Store&, index: u32, at: Cursor) -> Id, Error {
    let variable = self_.variables.items[index];
    if at == 0 || (variable.first == none && at <= cursor(self_)) { return variable.principal, Error.none; }
    let position = at;
    let key = ((index as u64) << 32) | position;
    block { let saved = self_.variable_views.get(key); if saved { return saved, Error.none; } }
    let id, error = add(self_, Node { tag: Tag.variable, a: index, b: position , ..}); if error != Error.none { return 0, error; }
    self_.variable_views.insert(key, id);if self_.variable_views.failure!=Error.none {return 0,self_.variable_views.failure;} increment(self_.normalization.variable_views_created); return id, Error.none;
}
fn function(self_: Store&, parameter: Id, result: Id) -> Id, Error { return functionWithEffects(self_, parameter, result, 0); }
fn functionWithEffects(self_: Store&, parameter: Id, result: Id, effect_row: effects::Id) -> Id, Error {
    if self_.has_rank_types && (regionIdentity(self_, parameter) || regionIdentity(self_, result) || rowIdentity(self_, parameter) || rowIdentity(self_, result)) { return 0, Error.type_mismatch; }
    return add(self_, Node { tag: Tag.function, a: parameter, b: result, c: effect_row , ..});
}
fn product(self_: Store&, fields: const Id[:]) -> Id, Error {
    for field in fields { let error = dataKind(self_, field); if error != Error.none { return 0, error; } }
    let span, error = saveList(self_, fields); if error != Error.none { return 0, error; }
    return add(self_, Node { tag: Tag.product, a: span.start, b: span.len , ..});
}
fn array(self_: Store&, element: Id) -> Id, Error { let error = dataKind(self_, element); if error != Error.none { return 0, error; } return add(self_, Node { tag: Tag.array, a: element , ..}); }
fn sequence(self_: Store&, tag: Tag, element: Id) -> Id, Error { assert(tag == Tag.array || tag == Tag.list || tag == Tag.cursor); let error = dataKind(self_, element); if error != Error.none { return 0, error; } return add(self_, Node { tag: tag, a: element , ..}); }
fn typeConstructor(self_: Store&, identity: NominalIdentity) -> Id, Error { return add(self_, Node { tag: Tag.type_constructor, a: identity.unit, b: identity.decl , ..}); }
fn resolver(self_: Store&, token: Id) -> Id, Error { let error = dataKind(self_, token); if error != Error.none { return 0, error; } return add(self_, Node { tag: Tag.resolver, a: token , ..}); }
fn provider(self_: Store&, operation_type: Id, implementation_effects: effects::Id) -> Id, Error { let error = dataKind(self_, operation_type); if error != Error.none { return 0, error; } return add(self_, Node { tag: Tag.provider, a: operation_type, c: implementation_effects , ..}); }
fn stateProvider(self_: Store&, read: Id, write: Id, state_type: Id) -> Id, Error { let error = dataKind(self_, state_type); if error != Error.none { return 0, error; } return add(self_, Node { tag: Tag.state_provider, a: read, b: write, c: state_type , ..}); }
fn record(self_: Store&, fields: const Field[:]) -> Id, Error {
    if fields.len <= 16 {
        var small: Id[32] = [0; 32];
        var len: i64 = 0;
        for field in fields { let error = dataKind(self_, field.ty); if error != Error.none { return 0, error; } small[len] = field.name; small[len + 1] = field.ty; len += 2; }
        let span, error = saveList(self_, small[..len]); if error != Error.none { return 0, error; }
        return add(self_, Node { tag: Tag.record, a: span.start, b: fields.len as u32 , ..});
    }
    var words: Id[>..] = [];
    for field in fields { let error = dataKind(self_, field.ty); if error != Error.none { return 0, error; } words.push(field.name); words.push(field.ty); }
    let span, error = saveList(self_, words); if error != Error.none { return 0, error; }
    return add(self_, Node { tag: Tag.record, a: span.start, b: fields.len as u32 , ..});
}
fn scoped(self_: Store&, descriptor: Id, instance: NominalIdentity) -> Id, Error { let error = dataKind(self_, descriptor); if error != Error.none { return 0, error; } return add(self_, Node { tag: Tag.scoped, a: descriptor, b: instance.unit, c: instance.decl , ..}); }
fn capabilityParameter(self_: Store&, descriptor: Id) -> Id, Error { let variable, error = fresh(self_); if error != Error.none { return 0, error; } return scoped(self_, descriptor, NominalIdentity { 0, variable , ..}); }
recursive fn resolveInstance(self_: Store&, instance: NominalIdentity, at: Cursor, depth: i64) -> NominalIdentity, Error {
    if instance.unit != 0 || instance.decl == 0 { return instance, Error.none; }
    let bound, error = resolveDepth(self_, instance.decl, at, depth + 1); if error != Error.none { return default<NominalIdentity>(), error; }
    let value = node(self_, bound);
    if value.tag == Tag.variable || value.tag == Tag.instance_selection || regionIdentity(self_, bound) { return NominalIdentity { 0, bound , ..}, Error.none; }
    if value.tag != Tag.scoped { return default<NominalIdentity>(), Error.type_mismatch; }
    return NominalIdentity { value.b, value.c , ..}, Error.none;
}
fn instanceVersion(self_: Store&, identity: NominalIdentity, ordinal: u32) -> Id, Error {
    if identity.unit == 0 || identity.decl == 0 || identity.decl >= 0x04000000 || ordinal >= 16 { return 0, Error.type_mismatch; }
    return add(self_, Node { tag: Tag.instance_version, a: identity.unit, b: identity.decl, c: ordinal , ..});
}
fn instanceSelection(self_: Store&, identity: NominalIdentity, arguments: const Id[:]) -> Id, Error {
    if identity.unit == 0 || identity.decl == 0 || (arguments.len != 2 && arguments.len != 3) { return 0, Error.type_mismatch; }
    for argument in arguments[..2] { if argument >= self_.nodes.len || node(self_, argument).tag != Tag.scoped { return 0, Error.type_mismatch; } }
    if arguments.len == 3 && (arguments[2] >= self_.nodes.len || node(self_, arguments[2]).tag != Tag.instance_version) { return 0, Error.type_mismatch; }
    if self_.nodes.len > 65536 { return 0, Error.type_limit; }
    for value, index in self_.nodes.items {
        if value.tag != Tag.instance_selection || value.a != identity.unit || value.b != identity.decl { continue; }
        let choices = nominalArguments(self_, value); if choices.len != arguments.len { continue; }
        if choices.len == 3 && node(self_, choices[2]) != node(self_, arguments[2]) { continue; }
        var same = true;
        for choice, i in choices[..2] { let old = node(self_, choice); let next = node(self_, arguments[i]); same = same && old.b == next.b && old.c == next.c; }
        if same { return index as u32, Error.none; }
    }
    return nominalLike(self_, Tag.instance_selection, identity, arguments);
}
// The shapes of an ordinary array are dynamic, exact, or a quantified
// variable. Only the quantified form needs a distinct array node.
let sized_array_decl: u32 = 26;
let shaped_array_decl: u32 = 31;
let dynamic_length_decl: u32 = 32;
let exact_length_decl: u32 = 33;
let len_add_decl: u32 = 35;
let len_sub_decl: u32 = 36;
let len_mul_decl: u32 = 37;
let len_div_decl: u32 = 38;
let min_array_decl: u32 = 39;
let len_lit_base: u32 = 0x10000000;
let len_lit_limit: u32 = 0x80000000;
let dom_seg_decl: u32 = 34;
let dom_word_base: u32 = 0x80000000;

fn isShapedArray(value: Node) -> bool {
    return value.tag == Tag.nominal && value.a == 0xffffffff && value.b == shaped_array_decl;
}

fn lengthConstOf(self_: const Store&, id: Id) -> u32, bool {
    if id == 0 { return 0, false; }
    let n = node(self_, id);
    if n.tag != Tag.nominal || n.a != 0xffffffff { return 0, false; }
    if n.b >= len_lit_base && n.b < len_lit_limit { return n.b - len_lit_base, true; }
    if n.b == dynamic_length_decl { // 32 == int_domain when args.len == 2
        let args = nominalArguments(self_, n);
        if args.len != 2 { return 0, false; }
        let carrier = args[0];
        let seg_n = node(self_, args[1]);
        if seg_n.tag != Tag.nominal || seg_n.a != 0xffffffff || seg_n.b != dom_seg_decl { return 0, false; }
        let sargs = nominalArguments(self_, seg_n);
        var lo: u64 = 0;
        var hi: u64 = 0;
        if sargs.len == 2 {
            let a0 = node(self_, sargs[0]); let a1 = node(self_, sargs[1]);
            if a0.b < dom_word_base || a1.b < dom_word_base { return 0, false; }
            lo = (a0.b & 0x7fffffff) as u64;
            hi = (a1.b & 0x7fffffff) as u64;
        } else if sargs.len == 6 {
            let w0 = node(self_, sargs[0]); let w1 = node(self_, sargs[1]); let w2 = node(self_, sargs[2]);
            let w3 = node(self_, sargs[3]); let w4 = node(self_, sargs[4]); let w5 = node(self_, sargs[5]);
            lo = ((w0.b & 0x7fffffff) as u64) | (((w1.b & 0x7fffffff) as u64) << 30) | (((w2.b & 0x7fffffff) as u64) << 60);
            hi = ((w3.b & 0x7fffffff) as u64) | (((w4.b & 0x7fffffff) as u64) << 30) | (((w5.b & 0x7fffffff) as u64) << 60);
        } else {
            return 0, false;
        }
        if lo != hi { return 0, false; }
        if (carrier == i8_type || carrier == i16_type || carrier == i32_type || carrier == i64_type) && (lo as! i64) < 0 { return 0, false; }
        if lo < ((len_lit_limit - len_lit_base) as u64) { return lo as u32, true; }
    }
    return 0, false;
}

fn makeLenLit(self_: Store&, val: u32) -> Id, Error {
    return nominalLike(self_, Tag.nominal, NominalIdentity{0xffffffff, len_lit_base + val, ..}, []);
}

recursive fn simplifyLengthOp(self_: Store&, decl: u32, a: Id, b: Id) -> Id, Error {
    let ca, oka = lengthConstOf(self_, a);
    let cb, okb = lengthConstOf(self_, b);
    let max_l: u64 = (len_lit_limit - len_lit_base) as u64;
    if decl == len_add_decl {
        if oka && okb {
            let sum = (ca as u64) + (cb as u64);
            if sum < max_l { return makeLenLit(self_, sum as u32); }
        }
        if okb && cb == 0 { return a, Error.none; }
        if oka && ca == 0 { return b, Error.none; }
        // Canonicalize `const + x` -> `x + const`
        if oka && !okb { return simplifyLengthOp(self_, len_add_decl, b, a); }
        // Normalize `(x + k1) + k2` -> `x + (k1 + k2)` and `(x - k1) + k2`
        if okb {
            let an = node(self_, a);
            if an.tag == Tag.nominal && an.a == 0xffffffff && (an.b == len_add_decl || an.b == len_sub_decl) {
                let aargs = nominalArguments(self_, an);
                if aargs.len == 2 {
                    let ak, okak = lengthConstOf(self_, aargs[1]);
                    if okak {
                        if an.b == len_add_decl {
                            let sum = (ak as u64) + (cb as u64);
                            if sum < max_l {
                                let klit, kerr = makeLenLit(self_, sum as u32);
                                if kerr != Error.none { return 0, kerr; }
                                return nominalLike(self_, Tag.nominal, NominalIdentity{0xffffffff, len_add_decl, ..}, [aargs[0], klit]);
                            }
                        } else {
                            if cb == ak { return aargs[0], Error.none; }
                            if cb > ak {
                                let klit, kerr = makeLenLit(self_, cb - ak);
                                if kerr != Error.none { return 0, kerr; }
                                return nominalLike(self_, Tag.nominal, NominalIdentity{0xffffffff, len_add_decl, ..}, [aargs[0], klit]);
                            }
                            let klit, kerr = makeLenLit(self_, ak - cb);
                            if kerr != Error.none { return 0, kerr; }
                            return nominalLike(self_, Tag.nominal, NominalIdentity{0xffffffff, len_sub_decl, ..}, [aargs[0], klit]);
                        }
                    }
                }
            }
            let b_lit, berr = makeLenLit(self_, cb);
            if berr != Error.none { return 0, berr; }
            return nominalLike(self_, Tag.nominal, NominalIdentity{0xffffffff, len_add_decl, ..}, [a, b_lit]);
        }
    } else if decl == len_sub_decl {
        if oka && okb && ca >= cb { return makeLenLit(self_, ca - cb); }
        if okb && cb == 0 { return a, Error.none; }
        if okb {
            let an = node(self_, a);
            if an.tag == Tag.nominal && an.a == 0xffffffff && (an.b == len_add_decl || an.b == len_sub_decl) {
                let aargs = nominalArguments(self_, an);
                if aargs.len == 2 {
                    let ak, okak = lengthConstOf(self_, aargs[1]);
                    if okak {
                        if an.b == len_add_decl {
                            if cb == ak { return aargs[0], Error.none; }
                            if ak > cb {
                                let klit, kerr = makeLenLit(self_, ak - cb);
                                if kerr != Error.none { return 0, kerr; }
                                return nominalLike(self_, Tag.nominal, NominalIdentity{0xffffffff, len_add_decl, ..}, [aargs[0], klit]);
                            }
                            let klit, kerr = makeLenLit(self_, cb - ak);
                            if kerr != Error.none { return 0, kerr; }
                            return nominalLike(self_, Tag.nominal, NominalIdentity{0xffffffff, len_sub_decl, ..}, [aargs[0], klit]);
                        } else {
                            let sum = (ak as u64) + (cb as u64);
                            if sum < max_l {
                                let klit, kerr = makeLenLit(self_, sum as u32);
                                if kerr != Error.none { return 0, kerr; }
                                return nominalLike(self_, Tag.nominal, NominalIdentity{0xffffffff, len_sub_decl, ..}, [aargs[0], klit]);
                            }
                        }
                    }
                }
            }
            let b_lit, berr = makeLenLit(self_, cb);
            if berr != Error.none { return 0, berr; }
            return nominalLike(self_, Tag.nominal, NominalIdentity{0xffffffff, len_sub_decl, ..}, [a, b_lit]);
        }
    } else if decl == len_mul_decl {
        if oka && okb {
            let prod = (ca as u64) * (cb as u64);
            if prod < max_l { return makeLenLit(self_, prod as u32); }
        }
        if (oka && ca == 0) || (okb && cb == 0) { return makeLenLit(self_, 0); }
        if okb && cb == 1 { return a, Error.none; }
        if oka && ca == 1 { return b, Error.none; }
        if oka && !okb { return simplifyLengthOp(self_, len_mul_decl, b, a); }
    } else if decl == len_div_decl {
        if oka && okb && cb != 0 { return makeLenLit(self_, ca / cb); }
        if okb && cb == 1 { return a, Error.none; }
    }
    return nominalLike(self_, Tag.nominal, NominalIdentity{0xffffffff, decl, ..}, [a, b]);
}

fn nominal(self_: Store&, identity: NominalIdentity, arguments: const Id[:]) -> Id, Error {
    if identity.unit == 0xffffffff && identity.decl >= len_add_decl && identity.decl <= len_div_decl && arguments.len == 2 {
        return simplifyLengthOp(self_, identity.decl, arguments[0], arguments[1]);
    }
    if identity.unit == 0xffffffff && identity.decl == shaped_array_decl && arguments.len == 2 {
        let shape = node(self_, arguments[0]);
        if shape.tag == Tag.nominal && shape.a == 0xffffffff {
            if shape.b == dynamic_length_decl { return array(self_, arguments[1]); }
            if shape.b == exact_length_decl {
                let length = nominalArguments(self_, shape)[0];
                return nominalLike(self_, Tag.nominal, NominalIdentity{0xffffffff,sized_array_decl,..}, [length,arguments[1]]);
            }
        }
    }
    return nominalLike(self_, Tag.nominal, identity, arguments);
}
fn nominalLike(self_: Store&, tag: Tag, identity: NominalIdentity, arguments: const Id[:]) -> Id, Error {
    for argument in arguments { let error = dataKind(self_, argument); if error != Error.none { return 0, error; } }
    if arguments.len >= none || self_.extra.len > none - arguments.len - 1 { return 0, Error.type_limit; }
    let start = self_.extra.len as u32;
    if arguments.len <= 8 {
        var small: Id[8] = [0; 8];
        for arg, i in arguments { small[i] = arg; }
        self_.extra.push(arguments.len as u32);if self_.extra.failure!=Error.none {return 0,self_.extra.failure;}
        if arguments.len != 0 { self_.extra.append(small[..arguments.len]);if self_.extra.failure!=Error.none {return 0,self_.extra.failure;} }
        return add(self_, Node { tag: tag, a: identity.unit, b: identity.decl, c: start , ..});
    }
    var owned: Id[>..] = []; owned.append(arguments);
    self_.extra.push(owned.len as u32);if self_.extra.failure!=Error.none {return 0,self_.extra.failure;} self_.extra.append(owned);if self_.extra.failure!=Error.none {return 0,self_.extra.failure;}
    return add(self_, Node { tag: tag, a: identity.unit, b: identity.decl, c: start , ..});
}
fn chargeProjection(self_: Store&) -> Error { if self_.projection_steps >= self_.projection_limit { self_.projection_exhausted = true; return Error.type_limit; } self_.projection_steps += 1; return Error.none; }
fn projection(self_: Store&, identity: NominalIdentity, member: u32, arguments: const Id[:]) -> Id, Error {
    for argument in arguments { let error = dataKind(self_, argument); if error != Error.none { return 0, error; } }
    self_.has_projections = true;
    if isTupleFields(identity.unit, identity.decl) { self_.has_tuple_fields = true; }
    let id, error = nominal(self_, identity, arguments); if error != Error.none { return 0, error; }
    self_.extra.push(member);if self_.extra.failure!=Error.none {return 0,self_.extra.failure;} self_.nodes.items[id].tag = Tag.projection; self_.nodes.items[id].closed_height = 0; return id, Error.none;
}
// Store snapshots keep the type graph. Recover this derived flag without
// changing the packet layout.
fn restoreTupleFieldsFlag(self_: Store&) {
    self_.has_tuple_fields = false;
    if !self_.has_projections { return; }
    for value in self_.nodes.items {
        if value.tag == Tag.projection && isTupleFields(value.a, value.b) {
            self_.has_tuple_fields = true;
            return;
        }
    }
}
inline fn projectionMember(self_: const Store&, value: Node) -> u32 { assert(value.tag == Tag.projection); return self_.extra.items[value.c + 1 + self_.extra.items[value.c]]; }
inline fn nominalArguments(self_: const Store&, value: Node) -> const Id[:] { assert(value.tag == Tag.nominal || value.tag == Tag.projection || value.tag == Tag.instance_selection); return self_.extra.items[value.c + 1..value.c + 1 + self_.extra.items[value.c]]; }
inline fn recordField(self_: const Store&, value: Node, index: i64) -> Field { assert(value.tag == Tag.record && index < value.b); return Field { self_.extra.items[value.a + index * 2], self_.extra.items[value.a + index * 2 + 1] , ..}; }
inline fn cursor(self_: const Store&) -> Cursor { return self_.effects.next_position; }
inline fn mark(self_: const Store&) -> Mark { return Mark { self_.nodes.len, self_.extra.len, self_.variables.len, self_.versions.len, self_.operations.len, self_.effects.mark() , ..}; }
fn rollback(self_: Store&, point: Mark) {
    if self_.associated_equations.count != 0 {
        var discarded: Id[>..] = [];
        for slot in self_.associated_equations.slots { if slot.tag != 0 && (slot.key >= point.nodes || slot.val >= point.nodes) { discarded.push(slot.key); } }
        for key in discarded { self_.associated_equations.remove(key); }
    }
    tick(self_);
    while self_.versions.len > point.versions {
        let write = self_.versions.pop(); self_.variables.items[write.variable].last = write.previous;
        if write.previous == none { self_.variables.items[write.variable].first = none; } else { self_.versions.items[write.previous].next = none; }
    }
    for value in self_.nodes.items[point.nodes..] { if value.tag == Tag.variable && value.b != 0 { self_.variable_views.remove(((value.a as u64) << 32) | value.b); } }
    self_.nodes.pop_n(self_.nodes.len - point.nodes); self_.extra.pop_n(self_.extra.len - point.extra); self_.variables.pop_n(self_.variables.len - point.variables);
    // Clear closed-row and closed-operation certificates only for rolled-back
    // IDs. Surviving closed nodes < point.nodes are immutable and remain valid.
    var op_end = self_.operations.len;
    if op_end > self_.closed_operation_index.len { op_end = self_.closed_operation_index.len; }
    for op in point.operations..op_end { self_.closed_operation_index.items[op].generation = 0; }
    var row_end = self_.effects.rows.len;
    if row_end > self_.closed_row_index.len { row_end = self_.closed_row_index.len; }
    for r in point.effects.rows..row_end { self_.closed_row_index.items[r].generation = 0; }
    for slot in 0..self_.closed_rows.len {
        if self_.closed_rows[slot].row >= point.effects.rows { self_.closed_rows[slot].generation = 0; }
    }
    unlinkOperations(self_, point.operations); self_.operations.pop_n(self_.operations.len - point.operations);
    self_.effects.rollback(point.effects); self_.closed_effect_physical_epoch = self_.effects.physical_epoch;
}
fn appendVersion(self_: Store&, variable: Id, replacement_id: Id) -> Error {
    let value = node(self_, variable); assert(value.tag == Tag.variable); let old = self_.variables.items[value.a];
    if old.row_effect != none { if !rowIdentity(self_, replacement_id) { return Error.type_mismatch; } }
    else if old.region { if !regionIdentity(self_, replacement_id) { return Error.type_mismatch; } }
    else { let error = dataKind(self_, replacement_id); if error != Error.none { return error; } }
    if self_.versions.len == none || cursor(self_) == none { return Error.type_limit; }
    let index = self_.versions.len as u32; self_.versions.push(Version { value.a, replacement_id, cursor(self_), old.last , ..});if self_.versions.failure!=Error.none {return self_.versions.failure;}
    if old.last == none { self_.variables.items[value.a].first = index; } else { self_.versions.items[old.last].next = index; }
    self_.variables.items[value.a].last = index; self_.effects.next_position += 1; tick(self_); return Error.none;
}
inline fn replacement(self_: const Store&, index: u32, at: Cursor) -> opt::Option<Version> {
    var version = self_.variables.items[index].first;
    if version == none { return opt::Option<Version> { false, default<Version>() , ..}; }
    let first = self_.versions.items[version]; if first.position >= at { return opt::Option<Version> { true, first , ..}; }
    if self_.versions.items[self_.variables.items[index].last].position < at { return opt::Option<Version> { false, default<Version>() , ..}; }
    version = first.next;
    while version != none { let value = self_.versions.items[version]; if value.position >= at { return opt::Option<Version> { true, value , ..}; } version = value.next; }
    return opt::Option<Version> { false, default<Version>() , ..};
}
inline fn head(self_: const Store&, root: Id, at: Cursor) -> Id {
    if self_.associated_equations.count == 0 {
        if root <= never { return root; }
        let n = self_.nodes.items[root];
        if !isVar(n.tag) { return root; }
        if at == 0 && n.b == 0 {
            let v = self_.variables.items[n.a];
            if v.first == none { return v.principal; }
            let next = self_.versions.items[v.first].replacement;
            if !isVar(self_.nodes.items[next].tag) { return next; }
        }
    }
    return headSlow(self_, root, at);
}
fn headSlow(self_: const Store&, root: Id, at: Cursor) -> Id {
    if root <= never && self_.associated_equations.count == 0 { return root; }
    var id = root; var position = at; var value = node(self_, root);
    while isVar(value.tag) {
        position = max(position, value.b);
        let write = replacement(self_, value.a, position);
        if !write.present { break; }
        id = write.value.replacement; position = write.value.position + 1;
        value = node(self_, id);
    }
    if self_.associated_equations.count != 0 {
        let equation = self_.associated_equations.get(id);
        if equation { id = equation; value = node(self_, id); }
    }
    if isVar(value.tag) {
        if position == 0 { return self_.variables.items[value.a].principal; }
        let saved = self_.variable_views.get(((value.a as u64) << 32) | position); if saved { return saved; }
    }
    return id;
}

fn tagCode(value: Tag) -> u32 {
    match value {
        absent => { return 0; },
        unit => { return 1; },
        boolean => { return 2; },
        unsigned32 => { return 3; },
        floating32 => { return 4; },
        never => { return 5; },
        unsigned8 => { return 28; },
        signed32 => { return 29; },
        unsigned64 => { return 30; },
        signed64 => { return 31; },
        floating64 => { return 32; },
        signed8 => { return 33; },
        unsigned16 => { return 34; },
        signed16 => { return 35; },
        variable => { return 6; },
        function => { return 7; },
        product => { return 8; },
        record => { return 9; },
        nominal => { return 10; },
        array => { return 11; },
        list => { return 12; },
        cursor => { return 13; },
        type_constructor => { return 14; },
        resolver => { return 15; },
        provider => { return 16; },
        state_provider => { return 17; },
        projection => { return 18; },
        scoped => { return 19; },
        instance_selection => { return 20; },
        erased_proof => { return 21; },
        forall => { return 22; },
        existential => { return 23; },
        bound => { return 24; },
        rigid => { return 25; },
        usage => { return 26; },
        instance_version => { return 27; },
    }
}

fn operatorCode(value: Operator) -> u32 {
    match value {
        none => { return 0; },
        add => { return 1; },
        sub => { return 2; },
        mul => { return 3; },
        div => { return 4; },
        rem => { return 5; },
        equal => { return 6; },
        not_equal => { return 7; },
        less => { return 8; },
        less_equal => { return 9; },
        greater => { return 10; },
        greater_equal => { return 11; },
        bit_and => { return 12; },
        bit_or => { return 13; },
        bit_xor => { return 14; },
        shift_left => { return 15; },
        shift_right => { return 16; },
    }
}

fn obligationKindCode(value: ObligationKind) -> u32 {
    match value {
        arithmetic => { return 0; },
        ordered => { return 1; },
        equality => { return 2; },
        integer => { return 3; },
        field => { return 4; },
        writable_field => { return 5; },
        dispatch => { return 6; },
        result_dispatch => { return 7; },
        effect_operation => { return 8; },
        effect_handler => { return 9; },
        receiver => { return 10; },
        update => { return 11; },
        type_rep => { return 12; },
        effect_rep => { return 13; },
        type_head => { return 14; },
        collection => { return 15; },
        callee_use => { return 16; },
        type_eq => { return 17; },
        contract => { return 18; },
    }
}

fn saturatedAdd(value: u64&, added: u64) { if added > 0xffffffffffffffff - value { value = 0xffffffffffffffff; } else { value += added; } }
recursive fn compositeWindow(self_: Store&, root: Id, at: Cursor) -> Id, Error {
    let enabled = self_.use_composite_cache && self_.mutation_epoch < none && self_.effects.mutation_epoch < none;
    if enabled { let result = compositeResult(self_, root, at); if result.present { return result.value, Error.none; } }
    let before_nodes = self_.nodes.len;
    let result, error = resolveDepth(self_, root, at, 0); if error != Error.none { return 0, error; }
    if enabled && (result != root || self_.composites.entries.len != 0) && self_.nodes.len - before_nodes >= self_.composite_min_growth && self_.composites.activate(self_.closed_generation, self_.effects.physical_epoch) {
        let error = saveComposite(self_, root, at, result); if error != Error.none { return 0, error; }
    }
    return result, Error.none;
}
fn compositeResult(self_: Store&, root: Id, at: Cursor) -> opt::Option<Id> {
    self_.normalization.composite_probes += 1;
    var collision = false;
    let hit = self_.composites.probeHit(self_.closed_generation, self_.effects.physical_epoch, root, at, collision);
    if hit < 0 { if collision { self_.normalization.composite_collisions += 1; } return opt::Option<Id> { false, 0 , ..}; }
    let certificate = self_.composites.entries.items[hit].record;
    if !validResolution(self_, certificate) { return opt::Option<Id> { false, 0 , ..}; }
    self_.normalization.composite_hits += 1; return opt::Option<Id> { true, certificate.result , ..};
}
fn saveComposite(self_: Store&, root: Id, at: Cursor, result: Id) -> Error {
    let certificate = resolutionDependencies(self_, result);
    if !certificate.present { self_.normalization.composite_frontier_declines += 1; return Error.none; }
    let error = self_.composites.put(root, at, certificate.value); if error != Error.none { return error; }
    self_.normalization.composite_publications += 1; return Error.none;
}
fn validResolution(self_: Store&, certificate: squid_reuse_composite_resolution_cache::Record) -> bool {
    if certificate.future_clock.present && certificate.future_clock.value != cursor(self_) { self_.normalization.composite_future_clock_misses += 1; return false; }
    for dependency in certificate.dependencies[..certificate.count] {
        var last: u32 = 0; if dependency.effect { last = self_.effects.variables.items[dependency.variable].last; } else { last = self_.variables.items[dependency.variable].last; }
        if last != dependency.last { self_.normalization.composite_stale_dependencies += 1; return false; }
    }
    return true;
}
fn resolutionDependencies(self_: const Store&, result: Id) -> opt::Option<squid_reuse_composite_resolution_cache::Record> {
    var certificate = squid_reuse_composite_resolution_cache::Record { result: result , ..};
    var pending: Id[128] = [0; 128]; pending[0] = result; var count: i64 = 1; var budget: i64 = 256;
    while count != 0 {
        count -= 1; let id = pending[count]; if closedHeight(self_, id) != 0 || id <= never { continue; }
        if budget == 0 { return opt::Option<squid_reuse_composite_resolution_cache::Record> { false, certificate , ..}; } budget -= 1;
        let value = node(self_, id);
        if value.tag == Tag.variable {
            let variable = self_.variables.items[value.a];
            if !certificate.add(squid_reuse_composite_resolution_cache::Dependency { value.a, variable.last , ..}) { return opt::Option<squid_reuse_composite_resolution_cache::Record> { false, certificate , ..}; }
            if variable.first == none && value.b > cursor(self_) { certificate.future_clock = opt::Option<u32> { true, cursor(self_) , ..}; }
            continue;
        }
        if value.tag == Tag.function || value.tag == Tag.provider {
            let row_ = row(self_, value.c);
            for label in rowLabels(self_, value.c) {
                let arguments = operationArguments(self_, label);
                if arguments.len > pending.len - count { return opt::Option<squid_reuse_composite_resolution_cache::Record> { false, certificate , ..}; }
                for argument in arguments { pending[count] = argument; count += 1; }
                let instance = operation(self_, label).instance;
                if instance.unit == 0 && instance.decl != 0 { if count == pending.len { return opt::Option<squid_reuse_composite_resolution_cache::Record> { false, certificate , ..}; } pending[count] = instance.decl; count += 1; }
            }
            match row_.tail { variable v => {
                if !certificate.add(squid_reuse_composite_resolution_cache::Dependency { v.value, self_.effects.variables.items[v.value].last, true , ..}) { return opt::Option<squid_reuse_composite_resolution_cache::Record> { false, certificate , ..}; }
            }, _ => {}, }
        }
        var children: Id[3] = [0; 3]; var length: i64 = 0; let tail:const Id[:] = if value.tag==Tag.product {list(self_,List{value.a,value.b,..})}else if value.tag==Tag.nominal || value.tag==Tag.projection || value.tag==Tag.instance_selection {nominalArguments(self_,value)}else {default<const Id[:]>()};
        match value.tag {
            function => { children = [value.a, value.b, 0]; length = 2; },
            usage => { children = [value.a, value.c, 0]; length = 1; if value.c != 0 { length = 2; } },
            scoped => { children = [value.a, value.c, 0]; length = 1; if value.b == 0 { length = 2; } },
            array, list, cursor, resolver, provider => { children[0] = value.a; length = 1; },
            state_provider => { children = [value.a, value.b, value.c]; length = 3; },
            record => {
                if value.b > pending.len - count { return opt::Option<squid_reuse_composite_resolution_cache::Record> { false, certificate , ..}; }
                for i in value.b { pending[count + i] = recordField(self_, value, i).ty; } count += value.b;
            },
            _ => {},
        }
        if length + tail.len > pending.len - count { return opt::Option<squid_reuse_composite_resolution_cache::Record> { false, certificate , ..}; }
        for child in children[..length] { pending[count] = child; count += 1; }
        for child in tail { pending[count] = child; count += 1; }
    }
    return opt::Option<squid_reuse_composite_resolution_cache::Record> { true, certificate , ..};
}
recursive fn resolve(self_: Store&, root: Id, at: Cursor) -> Id, Error {
    if root >= unit && root <= never && !self_.has_projections && self_.associated_equations.count == 0 {
        if self_.resolution_depth_limit <= 0 { return 0, Error.type_limit; }
        return root, Error.none;
    }
    if self_.use_closed_graphs {
        synchronizeClosedGraphs(self_);
        let raw = node(self_, root);
        if closedHeightForNode(self_, root, raw) != 0 { return root, Error.none; }
        if at == 0 && isVar(raw.tag) && raw.b == 0 {
            let v0 = self_.variables.items[raw.a];
            if v0.first == none && !self_.has_projections && self_.associated_equations.count == 0 && self_.resolution_depth_limit > 0 {
                return root, Error.none;
            }
            if self_.use_resolution_cache && raw.c != 0 && self_.effects.physical_epoch < 0xfffe && raw.closed_generation == ((self_.effects.physical_epoch + 1) as! u16) && self_.closed_generation != 0xffff {
                let remaining = node(self_, raw.c); if closedHeightForNode(self_, raw.c, remaining) != 0 { return raw.c, Error.none; }
                if isVar(remaining.tag) {
                    let last = self_.variables.items[remaining.a].last;
                    if last == none { if remaining.b == 0 || remaining.b > cursor(self_) { return raw.c, Error.none; } }
                    else if self_.versions.items[last].position < remaining.b { return raw.c, Error.none; }
                }
            }
            if v0.first != none && !self_.has_projections && self_.associated_equations.count == 0 {
                var id = root; var pos: Cursor = 0; var value = raw;
                while isVar(value.tag) {
                    pos = max(pos, value.b);
                    let write = replacement(self_, value.a, pos);
                    if !write.present { break; }
                    id = write.value.replacement; pos = write.value.position + 1;
                    value = self_.nodes.items[id];
                }
                if !isVar(value.tag) {
                    let target_height = closedHeightForNode(self_, id, value);
                    if target_height != 0 && (target_height as i64) <= self_.resolution_depth_limit {
                        if self_.use_resolution_cache && self_.closed_generation != 0xffff && self_.effects.physical_epoch < 0xfffe {
                            self_.nodes.items[root].c = id;
                            self_.nodes.items[root].closed_generation = (self_.effects.physical_epoch + 1) as! u16;
                        }
                        return id, Error.none;
                    }
                } else if self_.resolution_depth_limit > 0 {
                    var res_id: Id = 0;
                    if pos == 0 {
                        res_id = self_.variables.items[value.a].principal;
                    } else {
                        let view_id, verr = variableView(self_, value.a, pos);
                        if verr != Error.none { return 0, verr; }
                        res_id = view_id;
                    }
                    if self_.use_resolution_cache && self_.closed_generation != 0xffff && self_.effects.physical_epoch < 0xfffe {
                        self_.nodes.items[root].c = res_id;
                        self_.nodes.items[root].closed_generation = (self_.effects.physical_epoch + 1) as! u16;
                    }
                    return res_id, Error.none;
                }
            }
        }
    }
    let attribution_start = self_.nodes.len; let result, error = resolveRoot(self_, root, at);
    saturatedAdd(self_.normalization.resolve_nodes_added, (self_.nodes.len - attribution_start) as u64);
    return result, error;
}
recursive fn resolveRoot(self_: Store&, root: Id, at: Cursor) -> Id, Error {
    if !self_.use_resolution_cache || root <= never { return resolveDepth(self_, root, at, 0); }
    if at != 0 { return compositeWindow(self_, root, at); }
    if self_.mutation_epoch >= none || self_.effects.mutation_epoch >= none { return resolveDepth(self_, root, at, 0); }
    if !self_.resolved.activate(self_.mutation_epoch as u32, self_.effects.mutation_epoch as u32) { return resolveDepth(self_, root, at, 0); }
    let cached = self_.resolved.get(root); if cached.present { return cached.value, Error.none; }
    let composite = self_.use_composite_cache;
    if composite && self_.composites.hasEntries(self_.closed_generation, self_.effects.physical_epoch) { let cached = compositeResult(self_, root, at); if cached.present {
        if cached.value != root || root < self_.resolved.high_water { let error = self_.resolved.put(root, cached.value); if error != Error.none { return 0, error; } }
        return cached.value, Error.none;
    } }
    let before_nodes = self_.nodes.len; let result, error = resolveDepth(self_, root, at, 0); if err::failed(error) { return 0, error; }
    if self_.use_closed_graphs && self_.closed_generation != 0xffff && self_.effects.physical_epoch < 0xfffe && (closedHeight(self_, result) != 0 || isVar(node(self_, result).tag)) && isVar(node(self_, root).tag) && node(self_, root).b == 0 {
        self_.nodes.items[root].c = result; self_.nodes.items[root].closed_generation = (self_.effects.physical_epoch + 1) as! u16; return result, Error.none;
    }
    if result == root && root >= self_.resolved.high_water { return result, Error.none; }
    let publication = self_.resolved.put(root, result); if err::failed(publication) { return 0, publication; }
    if composite && self_.nodes.len - before_nodes >= self_.composite_min_growth && self_.composites.activate(self_.closed_generation, self_.effects.physical_epoch) {
        let error = saveComposite(self_, root, at, result); if err::failed(error) { return 0, error; }
    }
    return result, Error.none;
}
recursive fn resolveDepth(self_: Store&, root: Id, at: Cursor, depth: i64) -> Id, Error {
    if root >= unit && root <= never && !self_.has_projections && self_.associated_equations.count == 0 {
        if depth >= self_.resolution_depth_limit { return 0, Error.type_limit; }
        return root, Error.none;
    }
    increment(self_.normalization.resolve_depth_entries);
    // A proven closed subtree has no substitutions. Projected stores still
    // pass through the charged path to preserve their exact inference budget.
    let raw = node(self_, root);
    let height = closedHeightForNode(self_, root, raw);
    if height != 0 && (!self_.has_projections || root > never) {
        if self_.has_projections { let error = chargeProjection(self_); if error != Error.none { return 0, error; } }
        if depth + height > self_.resolution_depth_limit { return 0, Error.type_limit; }
        return root, Error.none;
    }
    var resolved_id = root;
    var resolved_pos = at;
    var chased_non_var = false;
    var chased_value = default<Node>();
    if !self_.has_projections && self_.associated_equations.count == 0 && root > never {
        var value = raw;
        if isVar(value.tag) {
            if depth >= self_.resolution_depth_limit { return 0, Error.type_limit; }
            var id = root; var position = at;
            while isVar(value.tag) {
                position = max(position, value.b);
                let write = replacement(self_, value.a, position);
                if !write.present {
                    if position == 0 { return self_.variables.items[value.a].principal, Error.none; }
                    return variableView(self_, value.a, position);
                }
                id = write.value.replacement; position = write.value.position + 1;
                value = node(self_, id);
            }
            let target_height = closedHeightForNode(self_, id, value);
            if target_height != 0 {
                if depth + target_height > self_.resolution_depth_limit { return 0, Error.type_limit; }
                return id, Error.none;
            }
            resolved_id = id;
            resolved_pos = position;
            chased_value = value;
            chased_non_var = true;
        } else {
            chased_value = value;
            chased_non_var = true;
        }
    }
    if ((self_.has_projections && depth != 0) || (self_.use_closed_graphs && depth >= 4)) && self_.use_resolution_cache && root > never {
        // A variable with no substitutions is already a leaf. Resolve its
        // position directly instead of caching a separate key per depth.
        let leaf = isVar(raw.tag) && self_.variables.items[raw.a].first == none;
        if leaf || height != 0 || self_.mutation_epoch == 0xffffffffffffffff || self_.effects.mutation_epoch == 0xffffffffffffffff {
            if chased_non_var { return resolveChased(self_, resolved_id, chased_value, resolved_pos, depth); }
            return resolveNode(self_, root, at, depth, height);
        }
        if self_.projection_resolution_types != self_.mutation_epoch || self_.projection_resolution_rows != self_.effects.mutation_epoch || self_.projection_resolution_limit != self_.resolution_depth_limit {
            if self_.projection_resolutions.count != 0 { self_.projection_resolutions.clear(); }
            self_.projection_resolution_types = self_.mutation_epoch; self_.projection_resolution_rows = self_.effects.mutation_epoch; self_.projection_resolution_limit = self_.resolution_depth_limit;
        }
        if self_.has_projections { let error = chargeProjection(self_); if error != Error.none { return 0, error; } }
        let key = ProjectionResolution { root, at, depth as u32 , ..};
        block { let cached = self_.projection_resolutions.get(key); if cached { return cached, Error.none; } }
        var result: Id = 0; var error = Error.none;
        if chased_non_var { result, error = resolveChased(self_, resolved_id, chased_value, resolved_pos, depth); }
        else { result, error = resolveNode(self_, root, at, depth, height); }
        if error != Error.none { return 0, error; }
        if self_.projection_resolutions.count < 65536 { self_.projection_resolutions.insert(key, result);if self_.projection_resolutions.failure!=Error.none {return 0,self_.projection_resolutions.failure;} }
        return result, Error.none;
    }
    if chased_non_var { return resolveChased(self_, resolved_id, chased_value, resolved_pos, depth); }
    return resolveNode(self_, root, at, depth, height);
}
inline fn canRefreshClosed(self_: const Store&, value: Node) -> bool {
    if !self_.use_closed_graphs || self_.closed_generation == 0xffff { return false; }
    match value.tag {
        forall, existential, bound, rigid, projection, variable, absent => { return false; },
        _ => {},
    }
    if self_.closed_generation == 1 && value.closed_generation == 1 && self_.effects.physical_epoch == 0 { return false; }
    return true;
}
recursive fn resolveChased(self_: Store&, id: Id, value: Node, position: Cursor, depth: i64) -> Id, Error {
    if depth >= self_.resolution_depth_limit { return 0, Error.type_limit; }
    let result, error = resolveSelected(self_, id, value, position, depth);
    if result == id && canRefreshClosed(self_, value) {
        let refreshed = closedNodeHeight(self_, value); if refreshed != 0 { self_.nodes.items[id].closed_height = refreshed; self_.nodes.items[id].closed_generation = self_.closed_generation; }
    }
    return result, error;
}
recursive fn resolveNode(self_: Store&, root: Id, at: Cursor, depth: i64, height: u8) -> Id, Error {
    if self_.associated_equations.count != 0 { let equation = self_.associated_equations.get(root); if equation { return resolveDepth(self_, equation, at, depth + 1); } }
    if self_.has_projections { let error = chargeProjection(self_); if error != Error.none { return 0, error; } }
    if depth >= self_.resolution_depth_limit { return 0, Error.type_limit; }
    if height != 0 { if depth + height > self_.resolution_depth_limit { return 0, Error.type_limit; } return root, Error.none; }
    var id = root; var position = at; var value = node(self_, id);
    while isVar(value.tag) {
        position = max(position, value.b);
        let write = replacement(self_, value.a, position);
        if !write.present {
            if position == 0 { return self_.variables.items[value.a].principal, Error.none; }
            return variableView(self_, value.a, position);
        }
        id = write.value.replacement; position = write.value.position + 1;
        value = node(self_, id);
    }
    if id != root { let target_height = closedHeight(self_, id); if target_height != 0 { if depth + target_height > self_.resolution_depth_limit { return 0, Error.type_limit; } return id, Error.none; } }
    let result, error = resolveSelected(self_, id, value, position, depth);
    if result == id && canRefreshClosed(self_, value) {
        let refreshed = closedNodeHeight(self_, value); if refreshed != 0 { self_.nodes.items[id].closed_height = refreshed; self_.nodes.items[id].closed_generation = self_.closed_generation; }
    }
    return result, error;
}
inline fn resolveChild(self_: Store&, child: Id, position: Cursor, next_depth: i64) -> Id, Error {
    if !self_.has_projections && self_.associated_equations.count == 0 {
        if child <= never {
            if next_depth >= self_.resolution_depth_limit { return 0, Error.type_limit; }
            return child, Error.none;
        }
        let cn = self_.nodes.items[child];
        let h = closedHeightForNode(self_, child, cn);
        if h != 0 {
            if next_depth + (h as i64) > self_.resolution_depth_limit { return 0, Error.type_limit; }
            return child, Error.none;
        }
        if position == 0 && isVar(cn.tag) && cn.b == 0 {
            let v = self_.variables.items[cn.a];
            if v.first == none {
                if next_depth >= self_.resolution_depth_limit { return 0, Error.type_limit; }
                return v.principal, Error.none;
            }
        }
    }
    return resolveDepth(self_, child, position, next_depth);
}
recursive fn resolveSelected(self_: Store&, id: Id, value: Node, position: Cursor, depth: i64) -> Id, Error {
    match value.tag {
        forall, existential => { return id, Error.none; },
        usage => {
            let payload, pe = resolveChild(self_, value.a, position, depth + 1); if err::failed(pe) { return 0, pe; }
            var region = value.c; if region != 0 { let next, error = resolveChild(self_, region, position, depth + 1); if err::failed(error) { return 0, error; } region = next; }
            if payload == value.a && region == value.c { return id, Error.none; } return usage(self_, payload, value.b as UsageKind, region);
        },
        scoped => {
            let child, ce = resolveChild(self_, value.a, position, depth + 1); if err::failed(ce) { return 0, ce; }
            let instance, ie = resolveInstance(self_, NominalIdentity { value.b, value.c , ..}, position, depth + 1); if err::failed(ie) { return 0, ie; }
            if child == value.a && instance.unit == value.b && instance.decl == value.c { return id, Error.none; } return scoped(self_, child, instance);
        },
        function => {
            let parameter, pe = resolveChild(self_, value.a, position, depth + 1); if err::failed(pe) { return 0, pe; }
            let result, re = resolveChild(self_, value.b, position, depth + 1); if err::failed(re) { return 0, re; }
            var effect_row = value.c;
            if effect_row != 0 {
                var row_done = false;
                if depth < 1023 {
                    let r = row(self_, effect_row);
                    if r.labels.len == 0 {
                        match r.tail {
                            variable v => {
                                let w = self_.effects.variables.items[v.value];
                                if position <= r.cursor && (w.last == effects::none || self_.effects.versions.items[w.last].position < r.cursor) {
                                    row_done = true;
                                } else if w.first != effects::none {
                                    let fw = self_.effects.versions.items[w.first];
                                    if fw.position >= max(position, r.cursor) && fw.replacement == 0 {
                                        effect_row = 0; row_done = true;
                                    }
                                }
                            },
                            _ => { row_done = true; },
                        }
                    }
                }
                if !row_done {
                    let next_row, ee = resolveOperationRow(self_, effect_row, position, depth + 1); if err::failed(ee) { return 0, ee; } effect_row = next_row;
                }
            }
            if parameter == value.a && result == value.b && effect_row == value.c { return id, Error.none; }
            return functionWithEffects(self_, parameter, result, effect_row);
        },
        product => {
            return resolveProductFields(self_,id,value,position,depth);
        },
        array, list, cursor, resolver => {
            let child, error = resolveChild(self_, value.a, position, depth + 1); if err::failed(error) { return 0, error; }
            if child == value.a { return id, Error.none; } if value.tag == Tag.resolver { return resolver(self_, child); } return sequence(self_, value.tag, child);
        },
        provider => {
            let child, ce = resolveChild(self_, value.a, position, depth + 1); if err::failed(ce) { return 0, ce; }
            let effect_row, ee = resolveOperationRow(self_, value.c, position, depth + 1); if err::failed(ee) { return 0, ee; }
            if child == value.a && effect_row == value.c { return id, Error.none; } return provider(self_, child, effect_row);
        },
        state_provider => {
            let read, re = resolveChild(self_, value.a, position, depth + 1); if err::failed(re) { return 0, re; }
            let write, we = resolveChild(self_, value.b, position, depth + 1); if err::failed(we) { return 0, we; }
            let state_type, se = resolveChild(self_, value.c, position, depth + 1); if err::failed(se) { return 0, se; }
            if read == value.a && write == value.b && state_type == value.c { return id, Error.none; } return stateProvider(self_, read, write, state_type);
        },
        record => {
            return resolveRecordFields(self_,id,value,position,depth);
        },
        nominal, projection, instance_selection => {
            return resolveNominalArguments(self_,id,value,position,depth);
        },
        _ => { return id, Error.none; },
    }
}
reusable[] var resolution_fields:Field[>..];
// All three shapes can return their original node without allocating scratch.
recursive fn resolveProductFields(self_:Store&,id:Id,value:Node,position:Cursor,depth:i64)->Id,Error {
    if value.b <= 8 {
        var sbuf:Id[8] = [0; 8];
        var changed = false;
        for i in value.b {
            let old=self_.extra.items[value.a+i];
            let child,error=resolveChild(self_,old,position,depth+1);
            if err::failed(error) { return 0,error; }
            if !changed {
                if child==old {continue;}
                changed=true;
                for p in i { sbuf[p]=self_.extra.items[value.a+p]; }
            }
            sbuf[i]=child;
        }
        if !changed {return id,Error.none;}
        return product(self_,sbuf[..value.b]);
    }
    var fields:Id[:] = default<Id[:]>();
    for i in value.b {
        let old=self_.extra.items[value.a+i];
        let child,error=resolveChild(self_,old,position,depth+1);
        if err::failed(error) { if fields.len!=0 {resolution_arguments.free_slice(fields);} return 0,error; }
        if fields.len==0 {
            if child==old {continue;}
            fields=resolution_arguments.alloc_slice(value.b);
            fields[..i].move_from(self_.extra.items[value.a..value.a+i]);
        }
        fields[i]=child;
    }
    if fields.len==0 {return id,Error.none;}
    let result,error=product(self_,fields);resolution_arguments.free_slice(fields);return result,error;
}
recursive fn resolveRecordFields(self_:Store&,id:Id,value:Node,position:Cursor,depth:i64)->Id,Error {
    if value.b <= 8 {
        var fbuf:Field[8] = [Field{..}; 8];
        var changed = false;
        for i in value.b {
            let field=recordField(self_,value,i);
            let child,error=resolveChild(self_,field.ty,position,depth+1);
            if err::failed(error) { return 0,error; }
            if !changed {
                if child==field.ty {continue;}
                changed=true;
                for prefix in i { fbuf[prefix]=recordField(self_,value,prefix); }
            }
            fbuf[i]=Field{field.name,child,..};
        }
        if !changed {return id,Error.none;}
        return record(self_,fbuf[..value.b]);
    }
    var fields:Field[:] = default<Field[:]>();
    for i in value.b {
        let field=recordField(self_,value,i);
        let child,error=resolveChild(self_,field.ty,position,depth+1);
        if err::failed(error) { if fields.len!=0 {resolution_fields.free_slice(fields);} return 0,error; }
        if fields.len==0 {
            if child==field.ty {continue;}
            fields=resolution_fields.alloc_slice(value.b);
            for prefix in i {fields[prefix]=recordField(self_,value,prefix);}
        }
        fields[i]=Field{field.name,child,..};
    }
    if fields.len==0 {return id,Error.none;}
    let result,error=record(self_,fields);resolution_fields.free_slice(fields);return result,error;
}
recursive fn resolveNominalArguments(self_:Store&,id:Id,value:Node,position:Cursor,depth:i64)->Id,Error {
    let count=self_.extra.items[value.c];
    if count <= 8 {
        var abuf:Id[8] = [0; 8];
        var changed = false;
        for i in count {
            let old=self_.extra.items[value.c+1+i];
            let child,error=resolveChild(self_,old,position,depth+1);
            if err::failed(error) { return 0,error; }
            if !changed {
                if child==old {continue;}
                changed=true;
                for p in i { abuf[p]=self_.extra.items[value.c+1+p]; }
            }
            abuf[i]=child;
        }
        if !changed {return id,Error.none;}
        let identity=NominalIdentity{value.a,value.b,..};
        if value.tag==Tag.projection {return projection(self_,identity,projectionMember(self_,value),abuf[..count]);}
        if value.tag==Tag.instance_selection {return instanceSelection(self_,identity,abuf[..count]);}
        return nominal(self_,identity,abuf[..count]);
    }
    var args:Id[:] = default<Id[:]>();
    for i in count {
        let old=self_.extra.items[value.c+1+i];
        let child,error=resolveChild(self_,old,position,depth+1);
        if err::failed(error) { if args.len!=0 {resolution_arguments.free_slice(args);} return 0,error; }
        if args.len==0 {
            if child==old {continue;}
            args=resolution_arguments.alloc_slice(count);
            args[..i].move_from(self_.extra.items[value.c+1..value.c+1+i]);
        }
        args[i]=child;
    }
    if args.len==0 {return id,Error.none;}
    let identity=NominalIdentity{value.a,value.b,..};
    var result:Id=0;var error=Error.none;
    if value.tag==Tag.projection {result,error=projection(self_,identity,projectionMember(self_,value),args);}
    else if value.tag==Tag.instance_selection {result,error=instanceSelection(self_,identity,args);}
    else {result,error=nominal(self_,identity,args);}
    resolution_arguments.free_slice(args);return result,error;
}
fn occurs(self_: Store&, variable: u32, root: Id) -> bool, Error {
    let resolved_root, error = resolve(self_, root, 0); if error != Error.none { return false, error; }
    return occursResolved(self_, variable, resolved_root);
}
fn occursUnify(self_: Store&, variable: u32, resolved_root: Id) -> bool, Error {
    return occursResolved(self_, variable, resolved_root);
}
fn occursResolved(self_: Store&, variable: u32, resolved_root: Id) -> bool, Error {
    if resolved_root <= never || closedHeight(self_, resolved_root) != 0 { self_.occurs_steps += 1; return false, Error.none; }
    if self_.occurs_seen.len < self_.nodes.len { self_.occurs_seen.resize(self_.nodes.len, 0);if self_.occurs_seen.failure!=Error.none {return false,self_.occurs_seen.failure;} }
    self_.occurs_generation += 1;
    if self_.occurs_generation == 0 { for &value in self_.occurs_seen.items { value = 0; } self_.occurs_generation = 1; }
    var fast: Id[32] = [0; 32]; var fast_len: i64 = 1; fast[0] = resolved_root;
    var pending: Id[>..<] = []; var budget: i64 = 1000000;
    while fast_len > 0 || pending.len > 0 {
        var id: Id = 0;
        if pending.len > 0 { id = pending.pop(); } else { fast_len -= 1; id = fast[fast_len]; }
        if self_.occurs_seen.items[id] == self_.occurs_generation { continue; } self_.occurs_seen.items[id] = self_.occurs_generation;
        if budget == 0 { return false, Error.type_limit; } budget -= 1; self_.occurs_steps += 1; if closedHeight(self_, id) != 0 { continue; }
        let value = node(self_, id);
        if value.tag == Tag.function || value.tag == Tag.provider { for label in rowLabels(self_, value.c) {
            for arg in operationArguments(self_, label) { if pending.len == 0 && fast_len < 32 { fast[fast_len] = arg; fast_len += 1; } else { pending.push(arg); } }
            let instance = operation(self_, label).instance;
            if instance.unit == 0 && instance.decl != 0 { if pending.len == 0 && fast_len < 32 { fast[fast_len] = instance.decl; fast_len += 1; } else { pending.push(instance.decl); } }
        } }
        match value.tag {
            variable => { if value.a == variable { return true, Error.none; } },
            function => {
                if pending.len == 0 && fast_len + 2 <= 32 { fast[fast_len] = value.a; fast[fast_len + 1] = value.b; fast_len += 2; }
                else { pending.append([value.a, value.b]); }
            },
            product => { for child in list(self_, List { value.a, value.b , ..}) { if pending.len == 0 && fast_len < 32 { fast[fast_len] = child; fast_len += 1; } else { pending.push(child); } } },
            usage => {
                if pending.len == 0 && fast_len < 32 { fast[fast_len] = value.a; fast_len += 1; } else { pending.push(value.a); }
                if value.c != 0 { if pending.len == 0 && fast_len < 32 { fast[fast_len] = value.c; fast_len += 1; } else { pending.push(value.c); } }
            },
            scoped => {
                if pending.len == 0 && fast_len < 32 { fast[fast_len] = value.a; fast_len += 1; } else { pending.push(value.a); }
                if value.b == 0 { if pending.len == 0 && fast_len < 32 { fast[fast_len] = value.c; fast_len += 1; } else { pending.push(value.c); } }
            },
            forall, existential => { if pending.len == 0 && fast_len < 32 { fast[fast_len] = value.a; fast_len += 1; } else { pending.push(value.a); } },
            array, list, cursor, resolver, provider => { if pending.len == 0 && fast_len < 32 { fast[fast_len] = value.a; fast_len += 1; } else { pending.push(value.a); } },
            state_provider => {
                if pending.len == 0 && fast_len + 3 <= 32 { fast[fast_len] = value.a; fast[fast_len + 1] = value.b; fast[fast_len + 2] = value.c; fast_len += 3; }
                else { pending.append([value.a, value.b, value.c]); }
            },
            record => { for i in value.b { let fty = recordField(self_, value, i).ty; if pending.len == 0 && fast_len < 32 { fast[fast_len] = fty; fast_len += 1; } else { pending.push(fty); } } },
            nominal, projection, instance_selection => { for arg in nominalArguments(self_, value) { if pending.len == 0 && fast_len < 32 { fast[fast_len] = arg; fast_len += 1; } else { pending.push(arg); } } },
            _ => {},
        }
    }
    return false, Error.none;
}
fn snapshotResolutionIds(values:const Id[:])->Id[:] {let result=resolution_arguments.alloc_slice(values.len);for value,index in values {result[index]=value;}return result;}
recursive fn unifyEffects(self_: Store&, left: effects::Id, right: effects::Id) -> Error {
    if left == 0 && right == 0 { return Error.none; }
    if left == 0 {
        let r = row(self_, right);
        if r.labels.len == 0 {
            match r.tail {
                variable v => {
                    if self_.effects.variables.items[v.value].first == effects::none {
                        return effectError(self_.effects.appendVersion(v.value, 0));
                    }
                },
                _ => {},
            }
        }
    } else if right == 0 {
        let l = row(self_, left);
        if l.labels.len == 0 {
            match l.tail {
                variable v => {
                    if self_.effects.variables.items[v.value].first == effects::none {
                        return effectError(self_.effects.appendVersion(v.value, 0));
                    }
                },
                _ => {},
            }
        }
    } else {
        let l = row(self_, left);
        let r = row(self_, right);
        if l.labels.len == 0 && r.labels.len == 0 {
            if left == right {
                match l.tail {
                    variable v => { if self_.effects.variables.items[v.value].first == effects::none { return Error.none; } },
                    _ => { return Error.none; },
                }
            } else if l.cursor == 0 && r.cursor == 0 {
                match l.tail {
                    variable lv => {
                        if self_.effects.variables.items[lv.value].first == effects::none {
                            match r.tail {
                                variable rv => {
                                    if self_.effects.variables.items[rv.value].first == effects::none {
                                        if lv.value == rv.value { return Error.none; }
                                        return effectError(self_.effects.appendVersion(lv.value, right));
                                    }
                                },
                                _ => {},
                            }
                        }
                    },
                    _ => {},
                }
            }
        }
    }
    let point = mark(self_); let error = unifyEffectsInner(self_, left, right); if error != Error.none { rollback(self_, point); } return error;
}
recursive fn unifyEffectsInner(self_: Store&, left: effects::Id, right: effects::Id) -> Error {
    let a, ae = resolveEffects(self_, left, 0); if ae != Error.none { return ae; }
    let b, be = resolveEffects(self_, right, 0); if be != Error.none { return be; }
    var symbolic = false;
    for label in rowLabels(self_, a) { if symbolic { break; } let result, error = symbolicOperation(self_, label); if error != Error.none { return error; } symbolic = result; }
    for label in rowLabels(self_, b) { if symbolic { break; } let result, error = symbolicOperation(self_, label); if error != Error.none { return error; } symbolic = result; }
    if !symbolic { return effectError(self_.effects.unify(a, b)); }
    let labels=snapshotResolutionIds(rowLabels(self_,a));let candidates=snapshotResolutionIds(rowLabels(self_,b));
    let error=unifySymbolicEffects(self_,a,b,labels,candidates);resolution_arguments.free_slice(candidates);resolution_arguments.free_slice(labels);return error;
}
recursive fn unifySymbolicEffects(self_:Store&,a:effects::Id,b:effects::Id,labels:const effects::Label[:],candidates:const effects::Label[:])->Error {
    for label in labels {
        var exact = false; for candidate in candidates { exact = exact || candidate == label; } if exact { continue; }
        let operation_ = operation(self_, label); var selected: opt::Option<effects::Label>   = opt::Option<effects::Label> { false, 0 , ..};
        for candidate in candidates {
            let other = operation(self_, candidate);
            if operation_.identity != other.identity || operation_.instance != other.instance || operation_.arguments.len != other.arguments.len { continue; }
            let trial = mark(self_); let matched, error = unifyOperationArguments(self_, label, candidate); rollback(self_, trial);
            if error != Error.none { if error == Error.out_of_memory || error == Error.type_limit { return error; } continue; }
            if !matched { continue; }
            if selected.present { if selected.value != candidate { return Error.effect_mismatch; } }
            else { selected = opt::Option<effects::Label> { true, candidate , ..}; }
        }
        if selected.present { let matched, error = unifyOperationArguments(self_, label, selected.value); if error != Error.none { return error; } }
    }
    let ar, are = resolveEffects(self_, a, 0); if are != Error.none { return are; }
    let br, bre = resolveEffects(self_, b, 0); if bre != Error.none { return bre; }
    return effectError(self_.effects.unify(ar, br));
}
fn symbolicOperation(self_: Store&, label: effects::Label) -> bool, Error {
    for argument in operationArguments(self_, label) { if closedHeight(self_, argument) != 0 { continue; } let same, error = equalClosed(self_, argument, argument); if error != Error.none { return false, error; } if !same { return true, Error.none; } }
    return false, Error.none;
}
recursive fn unifyOperationArguments(self_: Store&, left: effects::Label, right: effects::Label) -> bool, Error {
    let ls, le = symbolicOperation(self_, left); if le != Error.none { return false, le; }
    if !ls { let rs, re = symbolicOperation(self_, right); if re != Error.none { return false, re; } if !rs { return false, Error.none; } }
    let a=snapshotResolutionIds(operationArguments(self_,left));let b=snapshotResolutionIds(operationArguments(self_,right));
    let result,error=unifyOperationArgumentSnapshots(self_,a,b);resolution_arguments.free_slice(b);resolution_arguments.free_slice(a);return result,error;
}
recursive fn unifyOperationArgumentSnapshots(self_:Store&,a:const Id[:],b:const Id[:])->bool,Error {
    for first, i in a { let error = unify(self_, first, b[i]); if error != Error.none { return false, error; } }
    return true, Error.none;
}
fn freshEffects(self_: Store&) -> effects::Id, Error { let id, error = self_.effects.fresh(); return id, effectError(error); }
fn resolveEffects(self_: Store&, effect_row: effects::Id, at: Cursor) -> effects::Id, Error { if effect_row == 0 { return 0, Error.none; } if self_.use_closed_graphs { synchronizeClosedGraphs(self_); } return resolveOperationRow(self_, effect_row, at, 0); }
recursive fn resolveOperationRow(self_: Store&, root: effects::Id, at: Cursor, depth: i64) -> effects::Id, Error {
    self_.normalization.row_requests += 1; if depth >= 1024 { return 0, Error.type_limit; }
    if root == 0 { return 0, Error.none; }
    let id, error = self_.effects.resolve(root, at); if error != Error.none { return 0, effectError(error); }
    let row_ = row(self_, id); if row_.labels.len == 0 { return id, Error.none; }
    if self_.use_closed_rows && self_.use_closed_graphs && id >= self_.closed_row_index.len {
        let previous = self_.closed_row_index.len; self_.closed_row_index.resize(self_.effects.rows.len, RowCertificate {..});if self_.closed_row_index.failure!=Error.none {return default<effects::Id>(),self_.closed_row_index.failure;}
        for value in self_.closed_rows { if value.row >= previous && value.row < self_.closed_row_index.len { self_.closed_row_index.items[value.row] = RowCertificate { value.generation, value.argument_height, value.has_arguments , ..}; } }
    }
    let cached = closedRow(self_, id);
    if cached.present { self_.normalization.closed_row_hits += 1; if cached.value.has_arguments && depth + 1 + cached.value.argument_height > self_.resolution_depth_limit { return 0, Error.type_limit; } return id, Error.none; }
    let mutation = self_.mutation_epoch; let effects = self_.effects.mutation_epoch;
    let cacheable = self_.use_operation_rows && self_.use_resolution_cache && mutation != 0xffffffffffffffff && effects != 0xffffffffffffffff;
    let slot = id % self_.operation_rows.len;
    if cacheable {
        self_.normalization.epoch_row_probes += 1; let saved = self_.operation_rows[slot];
        if saved.row == id && saved.at == at && saved.depth == depth && saved.limit == self_.resolution_depth_limit && saved.mutation == mutation && saved.effects == effects { self_.normalization.epoch_row_hits += 1; return saved.result, Error.none; }
        if saved.row != id { if saved.row != 0 { self_.normalization.epoch_row_collisions += 1; } }
        else if saved.mutation != mutation || saved.effects != effects { self_.normalization.epoch_row_stale += 1; }
        else { self_.normalization.epoch_row_context_misses += 1; }
    }
    let result, error = resolveOperationArguments(self_, id, at, depth); if error != Error.none { return 0, error; }
    if cacheable && self_.mutation_epoch == mutation && self_.effects.mutation_epoch == effects {
        self_.operation_rows[slot] = OperationRow { id, result, at, depth, self_.resolution_depth_limit, mutation, effects , ..}; self_.normalization.epoch_row_publications += 1;
    }
    return result, Error.none;
}
recursive fn resolveOperationArguments(self_: Store&, id: effects::Id, at: Cursor, depth: i64) -> effects::Id, Error {
    self_.normalization.argument_rows += 1;
    if self_.use_closed_rows && self_.use_closed_graphs && self_.closed_operation_index.len < self_.operations.len { self_.closed_operation_index.resize(self_.operations.len, RowCertificate {..});if self_.closed_operation_index.failure!=Error.none {return default<effects::Id>(),self_.closed_operation_index.failure;} }
    let row_=row(self_,id);let labels=resolution_arguments.alloc_slice(row_.labels.len);
    let result,error=resolveOperationLabels(self_,id,at,depth,row_,labels);resolution_arguments.free_slice(labels);return result,error;
}
reusable[] var resolution_arguments:Id[>..];
recursive fn resolveOperationLabels(self_:Store&,id:effects::Id,at:Cursor,depth:i64,row_:effects::Row,labels:effects::Label[:])->effects::Id,Error {
    var all_closed=true;var argument_height:u8=0;var has_arguments=false;var changed=false;
    for index in row_.labels.len {
        let label = self_.effects.list(row_.labels)[index]; let operation_ = operation(self_, label);
        self_.normalization.labels += 1; self_.normalization.arguments += operation_.arguments.len;
        let proof = closedOperation(self_, label);
        if proof.present {
            self_.normalization.closed_operation_hits += 1; has_arguments = has_arguments || proof.value.has_arguments; argument_height = max(argument_height, proof.value.argument_height);
            if proof.value.has_arguments && depth + 1 + proof.value.argument_height > self_.resolution_depth_limit { return 0, Error.type_limit; }
            if changed { labels[index]=label; } continue;
        }
        var closed = operation_.instance.unit != 0 || operation_.instance.decl == 0; var operation_height: u8 = 0;
        for argument in list(self_, operation_.arguments) {
            has_arguments = true; let height = closedHeight(self_, argument); self_.normalization.argument_height_checks += 1;
            argument_height = max(argument_height, height); operation_height = max(operation_height, height);
            if height == 0 { closed = false; } if height != 0 && depth + 1 + height > self_.resolution_depth_limit { return 0, Error.type_limit; }
        }
        all_closed = all_closed && closed;
        if closed { saveClosedOperation(self_, label, operation_height, operation_.arguments.len != 0); if changed { labels[index]=label; } continue; }
        let arguments=resolution_arguments.alloc_slice(operation_.arguments.len);
        let next,error=resolveOperationLabel(self_,label,operation_,at,depth,arguments);resolution_arguments.free_slice(arguments);if error!=Error.none {return 0,error;}
        if !changed && next != label { for previous,offset in self_.effects.list(row_.labels)[..index] {labels[offset]=previous;} changed=true; }
        if changed { labels[index]=next; }
    }
    if !changed { if all_closed { saveClosedRow(self_, id, argument_height, has_arguments); } return id, Error.none; }
    self_.normalization.changed_rows += 1; let result, error = self_.effects.rowAt(labels, row_.tail, row_.cursor); return result, effectError(error);
}
recursive fn resolveOperationLabel(self_:Store&,label:effects::Label,operation_:Operation,at:Cursor,depth:i64,arguments:Id[:])->effects::Label,Error {
 var argument_changed=false;
        for offset in operation_.arguments.len {
            let argument = list(self_, operation_.arguments)[offset]; let resolved, error = resolveDepth(self_, argument, at, depth + 1); if error != Error.none { return 0, error; }
            if !argument_changed && resolved != argument { for previous,index in list(self_,operation_.arguments)[..offset] {arguments[index]=previous;} argument_changed=true; }
            if argument_changed { arguments[offset]=resolved; }
        }
        let instance, ie = resolveInstance(self_, operation_.instance, at, depth + 1); if ie != Error.none { return 0, ie; }
        var next = label;
        if argument_changed || instance != operation_.instance {
            let selected_arguments:const Id[:] = if argument_changed {arguments}else {list(self_,operation_.arguments)};
            let result, error = internResolvedOperation(self_, operation_.identity, instance, selected_arguments, true); if error != Error.none { return 0, error; } next = result;
        }
 return next,Error.none;
}
inline fn row(self_: const Store&, id: effects::Id) -> effects::Row { return self_.effects.node(id); }
inline fn rowLabels(self_: const Store&, id: effects::Id) -> const effects::Label[:] { return self_.effects.list(row(self_, id).labels); }
inline fn operation(self_: const Store&, label: effects::Label) -> Operation { return self_.operations.items[label]; }
inline fn operationArguments(self_: const Store&, label: effects::Label) -> const Id[:] { return list(self_, operation(self_, label).arguments); }
fn internOperation(self_: Store&, identity: NominalIdentity, arguments: const Id[:]) -> effects::Label, Error { return internOperationMode(self_, identity, NominalIdentity { 0, 0 , ..}, arguments, false); }
fn internSymbolicOperation(self_: Store&, identity: NominalIdentity, arguments: const Id[:]) -> effects::Label, Error { return internOperationMode(self_, identity, NominalIdentity { 0, 0 , ..}, arguments, true); }
fn internScopedOperation(self_: Store&, identity: NominalIdentity, instance: NominalIdentity, arguments: const Id[:]) -> effects::Label, Error {
    if identity.unit == 0 && identity.decl == 1 && (instance.unit != 0 || instance.decl != 0) { return 0, Error.type_mismatch; }
    var resolved = instance;
    if instance.unit == 0 && instance.decl != 0 {
        let r, error = resolveInstance(self_, instance, 0, 0); if error != Error.none { return 0, error; }
        resolved = r;
    }
    return internOperationMode(self_, identity, resolved, arguments, true);
}
fn internOperationMode(self_: Store&, identity: NominalIdentity, instance: NominalIdentity, arguments: const Id[:], symbolic: bool) -> effects::Label, Error {
    if arguments.len == 0 {
        return internResolvedOperation(self_, identity, instance, arguments, symbolic);
    }
    let point = mark(self_);
    if arguments.len <= 8 {
        var borrowed_buf: Id[8] = [0; 8];
        var resolved_buf: Id[8] = [0; 8];
        let n = arguments.len;
        for i in 0..n { borrowed_buf[i] = arguments[i]; }
        for i in 0..n {
            let ty, error = resolve(self_, borrowed_buf[i], 0); if error != Error.none { rollback(self_, point); return 0, error; }
            let kind = dataKind(self_, ty); if kind != Error.none { rollback(self_, point); return 0, kind; }
            if !symbolic { let same, error = equalClosed(self_, ty, ty); if error != Error.none { rollback(self_, point); return 0, error; } if !same { rollback(self_, point); return 0, Error.type_mismatch; } }
            resolved_buf[i] = ty;
        }
        let label, error = internResolvedOperation(self_, identity, instance, resolved_buf[..n], symbolic); if error != Error.none { rollback(self_, point); } return label, error;
    }
    var borrowed: Id[>..] = []; borrowed.append(arguments); var resolved: Id[>..] = [];
    for argument in borrowed {
        let ty, error = resolve(self_, argument, 0); if error != Error.none { rollback(self_, point); return 0, error; }
        let kind = dataKind(self_, ty); if kind != Error.none { rollback(self_, point); return 0, kind; }
        if !symbolic { let same, error = equalClosed(self_, ty, ty); if error != Error.none { rollback(self_, point); return 0, error; } if !same { rollback(self_, point); return 0, Error.type_mismatch; } }
        resolved.push(ty);
    }
    let label, error = internResolvedOperation(self_, identity, instance, resolved, symbolic); if error != Error.none { rollback(self_, point); } return label, error;
}
fn internResolvedOperation(self_: Store&, identity: NominalIdentity, instance: NominalIdentity, resolved: const Id[:], symbolic: bool) -> effects::Label, Error {
    self_.normalization.interner_requests += 1;
    if identity.unit == 0 && identity.decl == 1 && instance.unit == 0 && instance.decl == 0 && resolved.len == 0 && self_.operations.len > foreign_operation {
        self_.normalization.interner_candidates += 1;
        return foreign_operation, Error.none;
    }
    let enabled = self_.use_operation_shapes && !self_.has_projections && self_.closed_generation != 0xffff;
    if self_.operation_links.len != self_.operations.len || self_.operation_links.len == 0 || self_.operation_shape_generation != self_.closed_generation || self_.operation_shape_enabled != enabled {
        let linked = linkOperations(self_); if linked != Error.none { return 0, linked; }
    }
    if resolved.len <= none {
        let shape: u64 = if resolved.len == 0 { 0 } else { operationShape(self_, resolved) };
        let key = OperationKey { identity, instance, resolved.len as u32, shape , ..};
        let slot = self_.operation_chains.probe(key);
        if slot >= 0 {
            var index = self_.operation_chains.slots[slot].val.first;
            if resolved.len == 0 {
                if index != none {
                    self_.normalization.interner_candidates += 1;
                    return index, Error.none;
                }
            } else {
                while index != none {
                    self_.normalization.interner_candidates += 1; let old = list(self_, self_.operations.items[index].arguments); var same = true;
                    for a, i in old { if !same { break; } self_.normalization.interner_arguments += 1; let result, error = equalGraph(self_, a, resolved[i], symbolic); if error != Error.none { return 0, error; } same = result; }
                    if same { return index, Error.none; } index = self_.operation_links.items[index].next;
                }
            }
        }
    }
    if self_.operations.len == none { return 0, Error.type_limit; }
    let point = mark(self_);
    let span, error = saveList(self_, resolved); if error != Error.none { rollback(self_, point); return 0, error; }
    let id = self_.operations.len as u32; self_.operations.push(Operation { identity, span, instance , ..});if self_.operations.failure!=Error.none {return default<effects::Label>(),self_.operations.failure;} return id, Error.none;
}
fn operationShape(self_: const Store&, arguments: const Id[:]) -> u64 {
    if !self_.operation_shape_enabled { return 0; } var value = arguments.len as u64;
    for argument in arguments[..min(arguments.len, 4)] { value = mixShape(value, operationTypeShape(self_, argument, 2)); } return value;
}
fn mixShape(left: u64, right: u64) -> u64 { return (left ^ right) * 0x9e3779b97f4a7c15 + 0x85ebca6b; }
recursive fn operationTypeShape(self_: const Store&, id: Id, depth: i64) -> u64 {
    let value = node(self_, id); var fingerprint = tagCode(value.tag) as u64;
    match value.tag {
        variable, nominal, type_constructor, instance_selection => { fingerprint = mixShape(mixShape(fingerprint, value.a), value.b); },
        rigid, instance_version => { fingerprint = mixShape(mixShape(mixShape(fingerprint, value.a), value.b), value.c); },
        record, product => { fingerprint = mixShape(fingerprint, value.b); },
        usage => { var has_region: u64 = 0; if value.c != 0 { has_region = 1; } fingerprint = mixShape(mixShape(fingerprint, value.b), has_region); },
        scoped => { var region: u64 = 0; if value.b != 0 { region = value.c; } fingerprint = mixShape(mixShape(fingerprint, value.b), region); },
        _ => {},
    }
    if depth == 0 { return fingerprint; }
    match value.tag {
        array, list, cursor, resolver, provider, usage, scoped => { fingerprint = mixShape(fingerprint, operationTypeShape(self_, value.a, depth - 1)); },
        function => { fingerprint = mixShape(fingerprint, operationTypeShape(self_, value.a, depth - 1)); fingerprint = mixShape(fingerprint, operationTypeShape(self_, value.b, depth - 1)); },
        product => { for child in list(self_, List { value.a, min(value.b, 2) , ..}) { fingerprint = mixShape(fingerprint, operationTypeShape(self_, child, depth - 1)); } },
        _ => {},
    }
    return fingerprint;
}
fn linkOperations(self_: Store&) -> Error {
    let enabled = self_.use_operation_shapes && !self_.has_projections && self_.closed_generation != 0xffff;
    if self_.operation_links.len > self_.operations.len || self_.operation_shape_generation != self_.closed_generation || self_.operation_shape_enabled != enabled {
        self_.normalization.interner_rebuilds += 1; self_.operation_chains.clear(); self_.operation_links.clear();
    }
    self_.operation_shape_generation = self_.closed_generation; self_.operation_shape_enabled = enabled;
    if self_.operation_links.len == 0 { self_.operation_links.push(OperationLink {..});if self_.operation_links.failure!=Error.none {return self_.operation_links.failure;} }
    while self_.operation_links.len < self_.operations.len {
        self_.normalization.interner_linked += 1; let index = self_.operation_links.len as u32; let operation_ = self_.operations.items[index];
        let shape = operationShape(self_, list(self_, operation_.arguments)); let key = OperationKey { operation_.identity, operation_.instance, operation_.arguments.len, shape , ..};
        var found = false; var last = none;
        block { let entry .= self_.operation_chains.get(key); if entry { found = true; last = entry.last; entry.last = index; } }
        if found { self_.operation_links.items[last].next = index; self_.operation_links.push(OperationLink { previous: last, shape: shape , ..});if self_.operation_links.failure!=Error.none {return self_.operation_links.failure;} }
        else { self_.operation_links.push(OperationLink { shape: shape , ..});if self_.operation_links.failure!=Error.none {return self_.operation_links.failure;} self_.operation_chains.insert(key, OperationChain { index, index , ..});if self_.operation_chains.failure!=Error.none {return self_.operation_chains.failure;} }
    }
    return Error.none;
}
fn unlinkOperations(self_: Store&, length: i64) {
    if self_.operation_links.len > self_.operations.len { self_.operation_chains.clear(); self_.operation_links.clear(); }
    while self_.operation_links.len > max(length, 1) {
        let index = self_.operation_links.len - 1; let operation_ = self_.operations.items[index];
        let key = OperationKey { operation_.identity, operation_.instance, operation_.arguments.len, self_.operation_links.items[index].shape , ..};
        let previous = self_.operation_links.pop().previous;
        if previous == none { self_.operation_chains.remove(key); }
        else { self_.operation_links.items[previous].next = none; let chain .= self_.operation_chains.get(key); assert(chain); chain.last = previous; }
    }
}
struct Pair { a: Id, b: Id, effect_row: bool = false }
inline fn mixHash64(v: u64) -> u64 {
    var h = v;
    h ^= h >> 30;
    h *= 0xbf58476d1ce4e5b9;
    h ^= h >> 27;
    h *= 0x94d049bb133111eb;
    return h ^ (h >> 31);
}
inline fn hash(value: Pair) -> u64 {
    var h = ((value.a as u64) | ((value.b as u64) << 32));
    if value.effect_row { h ^= 0x9e3779b97f4a7c15; }
    return mixHash64(h);
}
inline fn hash(value: ProjectionResolution) -> u64 {
    let h = ((value.root as u64) | ((value.at as u64) << 32)) ^ ((value.depth as u64) * 0x9e3779b97f4a7c15);
    return mixHash64(h);
}
inline fn hash(value: OperationKey) -> u64 {
    let a = (value.identity.unit as u64) | ((value.identity.decl as u64) << 32);
    let b = (value.instance.unit as u64) | ((value.instance.decl as u64) << 32);
    let h = (a ^ (b * 0x9e3779b97f4a7c15)) ^ ((value.arity as u64) * 0xbf58476d1ce4e5b9) ^ value.shape;
    return mixHash64(h);
}
fn equalClosed(self_: Store&, left: Id, right: Id) -> bool, Error { return equalGraph(self_, left, right, false); }
fn equalSymbolic(self_: Store&, left: Id, right: Id) -> bool, Error { return equalGraph(self_, left, right, true); }
fn equalGraph(self_: Store&, left: Id, right: Id, symbolic: bool) -> bool, Error {
    if !self_.has_projections {
        if symbolic && left == right { return true, Error.none; } if !symbolic && left == right && closedHeight(self_, left) != 0 { return true, Error.none; }
        let l = node(self_, left); let r = node(self_, right); if l.tag != r.tag { return false, Error.none; }
        match l.tag {
            absent, bound => { return false, Error.none; }, unit, boolean, unsigned32, floating32, unsigned8, signed32, unsigned64, signed64, floating64, signed8, unsigned16, signed16, never => { return true, Error.none; },
            nominal, instance_selection, type_constructor => { if l.a != r.a || l.b != r.b { return false, Error.none; } }, _ => {},
        }
    }
    return equalGraphWalk(self_, left, right, symbolic);
}
fn equalLabelMultisets(left: const effects::Label[:], right: const effects::Label[:]) -> bool, Error {
    if left.len != right.len { return false, Error.none; } if left == right { return true, Error.none; }
    if left.len <= 16 {
        for label in left { var before: i64 = 0; var after: i64 = 0; for value in left { if value == label { before += 1; } } for value in right { if value == label { after += 1; } } if before != after { return false, Error.none; } }
        return true, Error.none;
    }
    var counts = dictionary<effects::Label, i64> {};
    for label in left { let count .= ::get_or_insert(counts,label,0); count += 1; }
    for label in right { let count .= ::get(counts,label); if !count { return false, Error.none; } if count == 0 { return false, Error.none; } count -= 1; }
    return true, Error.none;
}
fn equalGraphWalk(self_: Store&, left: Id, right: Id, symbolic: bool) -> bool, Error {
    let shared_closed = !symbolic && !self_.has_projections && closedHeight(self_, left) != 0 && closedHeight(self_, right) != 0;
    var pending: Pair[>..<] = []; pending.push(Pair { left, right , ..}); var seen = dictionary<Pair, bool> {};
    var few: Pair[16] = [default<Pair>(); 16]; var few_count: i64 = 0; var budget: i64 = 1000000;
    while pending.len > 0 {
        let pair = pending.pop();
        if self_.has_projections { let error = chargeProjection(self_); if error != Error.none { return false, error; } }
        if symbolic && pair.a == pair.b { continue; }
        if symbolic || self_.has_projections || shared_closed {
            if few_count < few.len {
                var repeated = false; for prior in few[..few_count] { if prior.a == pair.a && prior.b == pair.b { repeated = true; break; } }
                if repeated { continue; } few[few_count] = pair; few_count += 1;
            } else {
                if seen.count == 0 { for prior in few { ::insert(seen,prior, true); } }
                if ::contains(seen,pair) { continue; } ::insert(seen,pair, true);
            }
        }
        if budget == 0 { return false, Error.type_limit; } budget -= 1;
        let a = node(self_, pair.a); let b = node(self_, pair.b); if a.tag != b.tag { return false, Error.none; }
        match a.tag {
            bound, absent => { return false, Error.none; },
            rigid => { if !symbolic || a.a != b.a || a.b != b.b || a.c != b.c { return false, Error.none; } },
            usage => { if a.b != b.b || (a.c == 0) != (b.c == 0) { return false, Error.none; } pending.push(Pair { a.a, b.a , ..}); if a.c != 0 { pending.push(Pair { a.c, b.c , ..}); } },
            forall, existential => { return false, Error.none; },
            variable => { if !symbolic || a.a != b.a || a.b != b.b { return false, Error.none; } },
            function, provider => {
                let ar = self_.effects.node(a.c); let br = self_.effects.node(b.c);
                if symbolic { if ar.tail != br.tail || ar.cursor != br.cursor { return false, Error.none; } }
                else if ar.tail != effects::Tail.closed || br.tail != effects::Tail.closed { return false, Error.none; }
                let same, error = equalLabelMultisets(self_.effects.list(ar.labels), self_.effects.list(br.labels)); if error != Error.none || !same { return same, error; }
                for label in self_.effects.list(ar.labels) {
                    for argument in operationArguments(self_, label) { pending.push(Pair { argument, argument , ..}); }
                    let instance = operation(self_, label).instance; if instance.unit == 0 && instance.decl != 0 { pending.push(Pair { instance.decl, instance.decl , ..}); }
                }
                if a.tag == Tag.function { pending.push(Pair { a.b, b.b , ..}); } pending.push(Pair { a.a, b.a , ..});
            },
            array, list, cursor, resolver => { pending.push(Pair { a.a, b.a , ..}); },
            state_provider => { pending.append([Pair { a.a, b.a , ..}, Pair { a.b, b.b , ..}, Pair { a.c, b.c , ..}]); },
            scoped => { if a.b != b.b { return false, Error.none; } if a.b == 0 { pending.push(Pair { a.c, b.c , ..}); } else if a.c != b.c { return false, Error.none; } pending.push(Pair { a.a, b.a , ..}); },
            instance_version => { if a.a != b.a || a.b != b.b || a.c != b.c { return false, Error.none; } },
            type_constructor => { if a.a != b.a || a.b != b.b { return false, Error.none; } },
            product => { if a.b != b.b { return false, Error.none; } for av, i in list(self_, List { a.a, a.b , ..}) { pending.push(Pair { av, list(self_, List { b.a, b.b , ..})[i] , ..}); } },
            nominal, projection, instance_selection => {
                if a.a != b.a || a.b != b.b { return false, Error.none; } if a.tag == Tag.projection && projectionMember(self_, a) != projectionMember(self_, b) { return false, Error.none; }
                let aa = nominalArguments(self_, a); let ba = nominalArguments(self_, b); if aa.len != ba.len { return false, Error.none; }
                for av, i in aa { pending.push(Pair { av, ba[i] , ..}); }
            },
            record => {
                if a.b != b.b { return false, Error.none; } var fields = dictionary<u32, Id> {};
                if b.b > 16 { for j in b.b { let other = recordField(self_, b, j); if !::contains(fields,other.name) { ::insert(fields,other.name, other.ty); } } }
                for i in a.b {
                    let field = recordField(self_, a, i); var found = false; var ty: Id = 0;
                    if b.b > 16 { let saved = ::get(fields,field.name); if saved { found = true; ty = saved; } }
                    else { for j in b.b { let other = recordField(self_, b, j); if field.name == other.name { ty = other.ty; found = true; break; } } }
                    if !found { return false, Error.none; } pending.push(Pair { field.ty, ty , ..});
                }
            },
            _ => {},
        }
    }
    return true, Error.none;
}
struct SilentReporter {}
fn report(self_: SilentReporter, store: const Store&, left: Id, right: Id) -> Error { return Error.none; }
fn mismatch(self_: const Store&, reporter, left: Id, right: Id) -> Error { let error = reporter.report(self_, left, right); if error != Error.none { return Error.out_of_memory; } return Error.type_mismatch; }
recursive fn unify(self_: Store&, left: Id, right: Id) -> Error { return unifyMode(self_, left, right, SilentReporter {..}, false); }
fn unifyPattern(self_: Store&, left: Id, right: Id) -> Error { return unifyMode(self_, left, right, SilentReporter {..}, true); }
fn resolveUnification(self_: Store&, root: Id) -> Id, Error {
    let entries = self_.normalization.resolve_depth_entries; let nodes = self_.nodes.len; increment(self_.normalization.unify_resolve_calls);
    let result, error = resolve(self_, root, 0); saturatedAdd(self_.normalization.unify_resolve_entries, self_.normalization.resolve_depth_entries - entries); saturatedAdd(self_.normalization.unify_resolve_nodes, (self_.nodes.len - nodes) as u64); return result, error;
}
fn fastUnifyHop(self_: const Store&, id: Id) -> Id {
    if id <= never { return id; }
    let n = node(self_, id);
    if n.tag == Tag.variable && n.b == 0 {
        let w = self_.variables.items[n.a];
        if w.first != none && w.first == w.last { return self_.versions.items[w.first].replacement; }
    }
    return id;
}
fn isEmptyUnboundRow(self_: const Store&, id: effects::Id) -> bool {
    if id == 0 { return false; }
    let r = row(self_, id);
    if r.labels.len != 0 || r.cursor != 0 { return false; }
    match r.tail {
        variable v => { return self_.effects.variables.items[v.value].first == effects::none; },
        _ => { return false; },
    }
}
fn trivialEffectsUnifyReady(self_: const Store&, left: effects::Id, right: effects::Id) -> bool {
    if left == 0 && right == 0 { return true; }
    if left == 0 { return isEmptyUnboundRow(self_, right); }
    if right == 0 { return isEmptyUnboundRow(self_, left); }
    if left == right {
        let r = row(self_, left);
        if r.labels.len != 0 { return false; }
        match r.tail {
            variable v => { return self_.effects.variables.items[v.value].first == effects::none; },
            _ => { return true; },
        }
    }
    return isEmptyUnboundRow(self_, left) && isEmptyUnboundRow(self_, right);
}
fn trivialReturnBindSteps(self_: const Store&, target: Id) -> u64 {
    if target <= never || closedHeight(self_, target) != 0 { return 1; }
    let n = node(self_, target);
    if n.tag == Tag.function && n.a <= never && n.b <= never && (n.c == 0 || isEmptyUnboundRow(self_, n.c)) {
        if n.a == n.b { return 2; }
        return 3;
    }
    return 0;
}
recursive fn unifyMode<R>(self_: Store&, left: Id, right: Id, reporter:R, associated: bool) -> Error {
    if !associated {
        if left == right && (left <= never || !self_.has_rank_types) {
            if self_.has_projections { let perr = chargeProjection(self_); if perr != Error.none { return perr; } increment(self_.normalization.unify_projected_pairs); }
            increment(self_.normalization.unify_pairs);
            return Error.none;
        }
        if left <= never && right <= never {
            if self_.has_projections { let perr = chargeProjection(self_); if perr != Error.none { return perr; } increment(self_.normalization.unify_projected_pairs); }
            increment(self_.normalization.unify_pairs);
            if left == never || right == never { return Error.none; }
            return mismatch(self_, reporter, left, right);
        }
        if !self_.has_rank_types && self_.associated_equations.count == 0 {
            let fl = fastUnifyHop(self_, left);
            let fr = fastUnifyHop(self_, right);
            let fl_closed = if fl > never { closedHeight(self_, fl) } else { 0 };
            let fr_closed = if fr > never { closedHeight(self_, fr) } else { 0 };
            let fl_closed_ok = fl_closed != 0 && (fl_closed as i64) <= self_.resolution_depth_limit;
            let fr_closed_ok = fr_closed != 0 && (fr_closed as i64) <= self_.resolution_depth_limit;
            if fl == fr && (fl <= never || fl_closed_ok || (fl == left && fr == right)) {
                if self_.has_projections { let perr = chargeProjection(self_); if perr != Error.none { return perr; } increment(self_.normalization.unify_projected_pairs); }
                increment(self_.normalization.unify_pairs);
                return Error.none;
            }
            if fl <= never && fr <= never {
                if self_.has_projections { let perr = chargeProjection(self_); if perr != Error.none { return perr; } increment(self_.normalization.unify_projected_pairs); }
                increment(self_.normalization.unify_pairs);
                if fl == never || fr == never { return Error.none; }
                return mismatch(self_, reporter, fl, fr);
            }
            if fr > absent && (fr < never || fr_closed_ok) {
                let ln = node(self_, fl);
                if ln.tag == Tag.variable && ln.b == 0 && self_.variables.items[ln.a].first == none {
                    if self_.has_projections { let perr = chargeProjection(self_); if perr != Error.none { return perr; } increment(self_.normalization.unify_projected_pairs); }
                    increment(self_.normalization.unify_pairs);
                    self_.occurs_steps += 1;
                    return appendVersion(self_, fl, fr);
                }
            }
            if fl > absent && (fl < never || fl_closed_ok) {
                let rn = node(self_, fr);
                if rn.tag == Tag.variable && rn.b == 0 && self_.variables.items[rn.a].first == none {
                    if self_.has_projections { let perr = chargeProjection(self_); if perr != Error.none { return perr; } increment(self_.normalization.unify_projected_pairs); }
                    increment(self_.normalization.unify_pairs);
                    self_.occurs_steps += 1;
                    return appendVersion(self_, fr, fl);
                }
            }
            if (fr == never && fl > absent && (fl < never || fl_closed_ok || (node(self_, fl).tag == Tag.variable && node(self_, fl).b == 0 && self_.variables.items[node(self_, fl).a].first == none))) ||
               (fl == never && fr > absent && (fr < never || fr_closed_ok || (node(self_, fr).tag == Tag.variable && node(self_, fr).b == 0 && self_.variables.items[node(self_, fr).a].first == none))) {
                if self_.has_projections { let perr = chargeProjection(self_); if perr != Error.none { return perr; } increment(self_.normalization.unify_projected_pairs); }
                increment(self_.normalization.unify_pairs);
                return Error.none;
            }
            if fl > never && fr > never {
                let ln = node(self_, fl);
                let rn = node(self_, fr);
                if ln.tag == Tag.function && rn.tag == Tag.function && trivialEffectsUnifyReady(self_, ln.c, rn.c) {
                    let la = if fl == left { fastUnifyHop(self_, ln.a) } else { ln.a };
                    let ra = if fr == right { fastUnifyHop(self_, rn.a) } else { rn.a };
                    let la_closed = if la > never { closedHeight(self_, la) } else { 0 };
                    let args_ok = (la == ra && (la <= never || (la_closed != 0 && (la_closed as i64) <= self_.resolution_depth_limit))) ||
                                  (la <= never && ra <= never && (la == never || ra == never));
                    if args_ok {
                        let lb = if fl == left { fastUnifyHop(self_, ln.b) } else { ln.b };
                        let rb = if fr == right { fastUnifyHop(self_, rn.b) } else { rn.b };
                        let lb_closed = if lb > never { closedHeight(self_, lb) } else { 0 };
                        if (lb == rb && (lb <= never || (lb_closed != 0 && (lb_closed as i64) <= self_.resolution_depth_limit))) ||
                           (lb <= never && rb <= never && (lb == never || rb == never)) {
                            if self_.has_projections { let perr = chargeProjection(self_); if perr != Error.none { return perr; } increment(self_.normalization.unify_projected_pairs); }
                            increment(self_.normalization.unify_pairs);
                            return unifyEffects(self_, ln.c, rn.c);
                        }
                        if rb > never {
                            let rbn = node(self_, rb);
                            if rbn.tag == Tag.variable && rbn.b == 0 && self_.variables.items[rbn.a].first == none {
                                let steps = trivialReturnBindSteps(self_, lb);
                                if steps != 0 {
                                    if self_.has_projections { let perr = chargeProjection(self_); if perr != Error.none { return perr; } increment(self_.normalization.unify_projected_pairs); }
                                    increment(self_.normalization.unify_pairs);
                                    self_.occurs_steps += steps;
                                    let berr = appendVersion(self_, rb, lb);
                                    if berr != Error.none { return berr; }
                                    return unifyEffects(self_, ln.c, rn.c);
                                }
                            }
                        }
                        if lb > never {
                            let lbn = node(self_, lb);
                            if lbn.tag == Tag.variable && lbn.b == 0 && self_.variables.items[lbn.a].first == none {
                                let steps = trivialReturnBindSteps(self_, rb);
                                if steps != 0 {
                                    if self_.has_projections { let perr = chargeProjection(self_); if perr != Error.none { return perr; } increment(self_.normalization.unify_projected_pairs); }
                                    increment(self_.normalization.unify_pairs);
                                    self_.occurs_steps += steps;
                                    let berr = appendVersion(self_, lb, rb);
                                    if berr != Error.none { return berr; }
                                    return unifyEffects(self_, ln.c, rn.c);
                                }
                            }
                        }
                    }
                }
            }
        }
    }
    let point = mark(self_); let error = unifyInner(self_, left, right, reporter, associated); if error != Error.none { rollback(self_, point); } return error;
}
type UnificationSeen=maps::Map<Pair,bool>;
type UnificationPending=buffers::Buffer<Pair>;
reusable[] var unification_seen:dictionary_slot<Pair,bool>[>..];
reusable[] var unification_pairs:Pair[>..];
struct UnificationStack { fast: Pair[16] = [Pair{..}; 16], fast_len: i64 = 0, overflow: UnificationPending = UnificationPending{..} }
fn pushUnification(pending:UnificationStack&,value:Pair)->Error {
    if pending.overflow.items.len == 0 && pending.fast_len < 16 { pending.fast[pending.fast_len] = value; pending.fast_len += 1; return Error.none; }
    return buffers::push(pending.overflow,value,unification_pairs);
}
fn appendUnification(pending:UnificationStack&,values:const Pair[:])->Error {
    if pending.overflow.items.len == 0 && pending.fast_len + values.len <= 16 {
        for v in values { pending.fast[pending.fast_len] = v; pending.fast_len += 1; }
        return Error.none;
    }
    return buffers::append(pending.overflow,values,unification_pairs);
}
fn popUnification(pending:UnificationStack&)->Pair {
    let length=pending.overflow.items.len;
    if length!=0 { let result=pending.overflow.items[length-1]; buffers::resize(pending.overflow,length-1); return result; }
    assert(pending.fast_len!=0); pending.fast_len-=1; return pending.fast[pending.fast_len];
}
recursive fn unifyInner<R>(self_:Store&,left:Id,right:Id,reporter:R,associated:bool)->Error {
 var seen=UnificationSeen{..};var pending=UnificationStack{..};let error=unifyWalk(self_,left,right,reporter,associated,seen,pending);
 buffers::deinit(pending.overflow,unification_pairs);maps::deinit(seen,unification_seen);return error;
}
fn concreteArrayShape(self_: Store&, value: Node) -> Id, Id, Error {
    if value.tag == Tag.array {
        let shape, err = nominal(self_, NominalIdentity{0xffffffff,dynamic_length_decl,..}, []);
        return shape, value.a, err;
    }
    if value.tag == Tag.nominal && value.a == 0xffffffff && value.b == sized_array_decl {
        let arguments = nominalArguments(self_, value);
        let length = arguments[0]; let element = arguments[1];
        let shape, err = nominal(self_, NominalIdentity{0xffffffff,exact_length_decl,..}, [length]);
        return shape, element, err;
    }
    return 0, 0, Error.none;
}

fn isShallowStructural(n: Node) -> bool {
    match n.tag {
        function, product, record, array, list, cursor, resolver, provider, state_provider, usage => { return true; },
        nominal => { return n.a != 0xffffffff; },
        _ => { return false; },
    }
}
fn unifyHeadShallow(self_: Store&, root: Id, associated: bool) -> Id, bool, Error {
    if root <= never { return root, true, Error.none; }
    if !associated && !self_.has_rank_types && self_.associated_equations.count == 0 {
        var id = root;
        var pos: Cursor = 0;
        var n = node(self_, id);
        while isVar(n.tag) {
            pos = max(pos, n.b);
            let write = replacement(self_, n.a, pos);
            if !write.present {
                if pos == 0 { return self_.variables.items[n.a].principal, true, Error.none; }
                let view, verr = variableView(self_, n.a, pos);
                return view, true, verr;
            }
            id = write.value.replacement;
            pos = write.value.position + 1;
            n = node(self_, id);
        }
        if id <= never { return id, true, Error.none; }
        let ch = closedHeightForNode(self_, id, n);
        if ch != 0 {
            if (ch as i64) > self_.resolution_depth_limit { return 0, false, Error.type_limit; }
            return id, true, Error.none;
        }
        if pos == 0 && isShallowStructural(n) {
            return id, false, Error.none;
        }
    }
    let resolved, err = resolveUnification(self_, root);
    return resolved, true, err;
}
fn unifyMismatch<R>(self_: Store&, reporter: R, a: Id, a_res: bool, b: Id, b_res: bool) -> Error {
    var ra = a;
    if !a_res {
        let resolved, ae = resolveUnification(self_, a);
        if ae != Error.none { return ae; }
        ra = resolved;
    }
    var rb = b;
    if !b_res {
        let resolved, be = resolveUnification(self_, b);
        if be != Error.none { return be; }
        rb = resolved;
    }
    return mismatch(self_, reporter, ra, rb);
}
recursive fn unifyWalk<R>(self_: Store&, left: Id, right: Id, reporter:R, associated: bool,seen:UnificationSeen&,pending:UnificationStack&) -> Error {
    let bounded = associated || self_.has_projections;
    let track_seen = associated || self_.associated_equations.count != 0;
    var rank_active = false; var rank_remaining: i64 = 4096;
    var pairs_visited: i64 = 0;
    var first = true;
    while first || pending.fast_len > 0 || pending.overflow.items.len > 0 {
        var pair = Pair { left, right, ..};
        if first { first = false; } else { pair = popUnification(pending); }
        pairs_visited += 1;
        if rank_active { if rank_remaining == 0 { return Error.type_limit; } rank_remaining -= 1; }
        if bounded { let error = chargeProjection(self_); if error != Error.none { return error; } }
        if pair.effect_row {
            if bounded { for label in rowLabels(self_, pair.a) { let error = chargeProjection(self_); if error != Error.none { return error; } } for label in rowLabels(self_, pair.b) { let error = chargeProjection(self_); if error != Error.none { return error; } } }
            let error = unifyEffects(self_, pair.a, pair.b); if error != Error.none { return error; } continue;
        }
        increment(self_.normalization.unify_pairs); if self_.has_projections { increment(self_.normalization.unify_projected_pairs); }
        var a, a_res, ae = unifyHeadShallow(self_, pair.a, associated);
        if ae != Error.none { return ae; }
        var b, b_res, be = unifyHeadShallow(self_, pair.b, associated);
        if be != Error.none { return be; }
        var an = node(self_, a); var bn = node(self_, b);
        // Only stores with rank types can contain a row or region identity.
        if self_.has_rank_types {
            let row_a = rowIdentity(self_, a); let row_b = rowIdentity(self_, b);
            if row_a || row_b {
                if !row_a || !row_b { return mismatch(self_, reporter, a, b); }
                let ar, are = rowType(self_, a); if are != Error.none { return are; } let br, bre = rowType(self_, b); if bre != Error.none { return bre; }
                let error = unifyEffects(self_, ar, br); if error != Error.none { return error; } continue;
            }
            if isVar(an.tag) && self_.variables.items[an.a].region && !regionIdentity(self_, b) { return mismatch(self_, reporter, a, b); }
            if isVar(bn.tag) && self_.variables.items[bn.a].region && !regionIdentity(self_, a) { return mismatch(self_, reporter, a, b); }
        }
        if a == b { continue; }
        if a == never || b == never {
            if a == never && !b_res { let _, re = resolveUnification(self_, b); if re != Error.none { return re; } }
            if b == never && !a_res { let _, re = resolveUnification(self_, a); if re != Error.none { return re; } }
            continue;
        }
        if self_.has_rank_types && (isRank(an.tag) || isRank(bn.tag)) { rank_active = true; }
        if track_seen || rank_active || pairs_visited >= 64 { let key = Pair { a, b , ..}; if maps::contains(seen,key) { continue; } maps::insert(seen,key,true,unification_seen); }
        if isVar(an.tag) && isVar(bn.tag) && an.a == bn.a { continue; }
        if isVar(an.tag) {
            if !b_res {
                let rb, rbe = resolveUnification(self_, b); if rbe != Error.none { return rbe; }
                b = rb; b_res = true; bn = node(self_, b);
                if a == b || b == never || (isVar(bn.tag) && an.a == bn.a) { continue; }
            }
            if isForall(bn.tag) { return mismatch(self_, reporter, a, b); }
            if !self_.variables.items[an.a].region { let free, error = freeBound(self_, b); if error != Error.none { return error; } if free { return mismatch(self_, reporter, a, b); } }
            let infinite, error = occursUnify(self_, an.a, b); if error != Error.none { return error; }
            if infinite {
                if isNominal(bn.tag) && bn.a == 0xffffffff && bn.b >= len_add_decl && bn.b <= len_div_decl { return mismatch(self_, reporter, a, b); }
                return Error.infinite_type;
            }
            let error = appendVersion(self_, a, b); if error != Error.none { return error; } continue;
        }
        if isVar(bn.tag) {
            if !a_res {
                let ra, rae = resolveUnification(self_, a); if rae != Error.none { return rae; }
                a = ra; a_res = true; an = node(self_, a);
                if a == b || a == never || (isVar(an.tag) && an.a == bn.a) { continue; }
            }
            if isForall(an.tag) { return mismatch(self_, reporter, a, b); }
            if !self_.variables.items[bn.a].region { let free, error = freeBound(self_, a); if error != Error.none { return error; } if free { return mismatch(self_, reporter, a, b); } }
            let infinite, error = occursUnify(self_, bn.a, a); if error != Error.none { return error; }
            if infinite {
                if isNominal(an.tag) && an.a == 0xffffffff && an.b >= len_add_decl && an.b <= len_div_decl { return mismatch(self_, reporter, a, b); }
                return Error.infinite_type;
            }
            let error = appendVersion(self_, b, a); if error != Error.none { return error; } continue;
        }
        if isNominal(an.tag) && isNominal(bn.tag) && (an.a == 0xffffffff || bn.a == 0xffffffff) {
            let ca, oka = lengthConstOf(self_, a);
            let cb, okb = lengthConstOf(self_, b);
            if oka && okb {
                if ca == cb { continue; }
                return mismatch(self_, reporter, a, b);
            }
            // Solve `x + k == m` / `x - k == m` / `x * k == m` against a constant length `m`.
            if oka != okb {
                let expr_n = if oka { bn } else { an };
                let target_k = if oka { ca } else { cb };
                if expr_n.a == 0xffffffff && (expr_n.b == len_add_decl || expr_n.b == len_sub_decl || expr_n.b == len_mul_decl) {
                    let eargs = nominalArguments(self_, expr_n);
                    if eargs.len == 2 {
                        let ck, okck = lengthConstOf(self_, eargs[1]);
                        if okck {
                            if expr_n.b == len_add_decl {
                                if target_k < ck { return mismatch(self_, reporter, a, b); }
                                let rem_lit, lerr = makeLenLit(self_, target_k - ck);
                                if lerr != Error.none { return lerr; }
                                let pe = pushUnification(pending, Pair { eargs[0], rem_lit, .. });
                                if pe != Error.none { return pe; }
                                continue;
                            } else if expr_n.b == len_sub_decl {
                                let sum = (target_k as u64) + (ck as u64);
                                if sum >= ((len_lit_limit - len_lit_base) as u64) { return mismatch(self_, reporter, a, b); }
                                let sum_lit, lerr = makeLenLit(self_, sum as u32);
                                if lerr != Error.none { return lerr; }
                                let pe = pushUnification(pending, Pair { eargs[0], sum_lit, .. });
                                if pe != Error.none { return pe; }
                                continue;
                            } else if expr_n.b == len_mul_decl {
                                if ck == 0 || (target_k % ck) != 0 { return mismatch(self_, reporter, a, b); }
                                let q_lit, lerr = makeLenLit(self_, target_k / ck);
                                if lerr != Error.none { return lerr; }
                                let pe = pushUnification(pending, Pair { eargs[0], q_lit, .. });
                                if pe != Error.none { return pe; }
                                continue;
                            }
                        }
                    }
                }
            }
            // Solve `x + k1 == y + k2` (e.g. `n + 1 == m + 2` -> `n == m + 1`).
            if an.a == 0xffffffff && bn.a == 0xffffffff && an.b == len_add_decl && bn.b == len_add_decl {
                let aargs = nominalArguments(self_, an);
                let bargs = nominalArguments(self_, bn);
                if aargs.len == 2 && bargs.len == 2 {
                    let ka, oka2 = lengthConstOf(self_, aargs[1]);
                    let kb, okb2 = lengthConstOf(self_, bargs[1]);
                    if oka2 && okb2 && ka != kb {
                        if ka > kb {
                            let dlit, lerr = makeLenLit(self_, ka - kb);
                            if lerr != Error.none { return lerr; }
                            let shifted, serr = simplifyLengthOp(self_, len_add_decl, aargs[0], dlit);
                            if serr != Error.none { return serr; }
                            let pe = pushUnification(pending, Pair { shifted, bargs[0], .. });
                            if pe != Error.none { return pe; }
                            continue;
                        } else {
                            let dlit, lerr = makeLenLit(self_, kb - ka);
                            if lerr != Error.none { return lerr; }
                            let shifted, serr = simplifyLengthOp(self_, len_add_decl, bargs[0], dlit);
                            if serr != Error.none { return serr; }
                            let pe = pushUnification(pending, Pair { aargs[0], shifted, .. });
                            if pe != Error.none { return pe; }
                            continue;
                        }
                    }
                }
            }
        }
        if isShapedArray(an) != isShapedArray(bn) {
            var shaped = an; var other = bn;
            if isShapedArray(bn) { shaped = bn; other = an; }
            let arguments = nominalArguments(self_, shaped);
            let shape = arguments[0]; let element = arguments[1];
            let other_shape, other_element, error = concreteArrayShape(self_, other);
            if error != Error.none { return error; }
            if other_shape == 0 { return mismatch(self_, reporter, a, b); }
            let err = appendUnification(pending, [Pair{element,other_element,..}, Pair{shape,other_shape,..}]);
            if err != Error.none { return err; }
            continue;
        }
        if an.tag != bn.tag { return unifyMismatch(self_, reporter, a, a_res, b, b_res); }
        match an.tag {
            usage => { if an.b != bn.b || (an.c == 0) != (bn.c == 0) { return unifyMismatch(self_, reporter, a, a_res, b, b_res); } let pending_failure_0=pushUnification(pending,Pair { an.a, bn.a , ..});if pending_failure_0!=Error.none {return pending_failure_0;} if an.c != 0 { let pending_failure_1=pushUnification(pending,Pair { an.c, bn.c , ..});if pending_failure_1!=Error.none {return pending_failure_1;} } },
            bound => { return unifyMismatch(self_, reporter, a, a_res, b, b_res); },
            rigid, instance_version => { if an.a != bn.a || an.b != bn.b || an.c != bn.c { return unifyMismatch(self_, reporter, a, a_res, b, b_res); } },
            forall, existential => { return unifyMismatch(self_, reporter, a, a_res, b, b_res); },
            function => {
                if an.c == 0 && bn.c == 0 {
                    let pending_failure_2=appendUnification(pending,[Pair { an.b, bn.b , ..}, Pair { an.a, bn.a , ..}]);if pending_failure_2!=Error.none {return pending_failure_2;}
                } else {
                    let pending_failure_2=appendUnification(pending,[Pair { an.c, bn.c, true , ..}, Pair { an.b, bn.b , ..}, Pair { an.a, bn.a , ..}]);if pending_failure_2!=Error.none {return pending_failure_2;}
                }
            },
            product => { if an.b != bn.b { return unifyMismatch(self_, reporter, a, a_res, b, b_res); } var i = an.b; while i != 0 { i -= 1; let pending_failure_3=pushUnification(pending,Pair { self_.extra.items[an.a + i], self_.extra.items[bn.a + i] , ..});if pending_failure_3!=Error.none {return pending_failure_3;} } },
            array, list, cursor, resolver => { let pending_failure_4=pushUnification(pending,Pair { an.a, bn.a , ..});if pending_failure_4!=Error.none {return pending_failure_4;} },
            provider => {
                if an.c == 0 && bn.c == 0 {
                    let pending_failure_5=pushUnification(pending,Pair { an.a, bn.a , ..});if pending_failure_5!=Error.none {return pending_failure_5;}
                } else {
                    let pending_failure_5=appendUnification(pending,[Pair { an.c, bn.c, true , ..}, Pair { an.a, bn.a , ..}]);if pending_failure_5!=Error.none {return pending_failure_5;}
                }
            },
            state_provider => { let pending_failure_6=appendUnification(pending,[Pair { an.c, bn.c , ..}, Pair { an.b, bn.b , ..}, Pair { an.a, bn.a , ..}]);if pending_failure_6!=Error.none {return pending_failure_6;} },
            scoped => {
                if an.b == 0 && node(self_, an.c).tag == Tag.variable && !regionIdentity(self_, an.c) { if bn.b != 0 || an.c != bn.c { let pending_failure_7=pushUnification(pending,Pair { an.c, b , ..});if pending_failure_7!=Error.none {return pending_failure_7;} } }
                else if bn.b == 0 && node(self_, bn.c).tag == Tag.variable && !regionIdentity(self_, bn.c) { let pending_failure_8=pushUnification(pending,Pair { bn.c, a , ..});if pending_failure_8!=Error.none {return pending_failure_8;} }
                else if an.b == 0 && bn.b == 0 { let pending_failure_9=pushUnification(pending,Pair { an.c, bn.c , ..});if pending_failure_9!=Error.none {return pending_failure_9;} }
                else if an.b != bn.b || an.c != bn.c { return unifyMismatch(self_, reporter, a, a_res, b, b_res); }
                let pending_failure_10=pushUnification(pending,Pair { an.a, bn.a , ..});if pending_failure_10!=Error.none {return pending_failure_10;}
            },
            type_constructor => { if an.a != bn.a || an.b != bn.b { return unifyMismatch(self_, reporter, a, a_res, b, b_res); } },
            projection => {
                if an.a != bn.a || an.b != bn.b || projectionMember(self_, an) != projectionMember(self_, bn) { return unifyMismatch(self_, reporter, a, a_res, b, b_res); }
                let aa=snapshotResolutionIds(nominalArguments(self_,an));let bb=snapshotResolutionIds(nominalArguments(self_,bn));
                let error=unifyProjectionArguments(self_,a,b,reporter,aa,bb);resolution_arguments.free_slice(bb);resolution_arguments.free_slice(aa);if error!=Error.none {return error;}
            },
            nominal, instance_selection => {
                if an.a != bn.a || an.b != bn.b { return unifyMismatch(self_, reporter, a, a_res, b, b_res); } let aa = nominalArguments(self_, an); let bb = nominalArguments(self_, bn);
                if aa.len != bb.len { return unifyMismatch(self_, reporter, a, a_res, b, b_res); } var i = aa.len; while i != 0 { i -= 1; let pending_failure_11=pushUnification(pending,Pair { aa[i], bb[i] , ..});if pending_failure_11!=Error.none {return pending_failure_11;} }
            },
            record => {
                if an.b != bn.b { return unifyMismatch(self_, reporter, a, a_res, b, b_res); }
                for i in an.b {
                    let af = recordField(self_, an, i);
                    var found = false;
                    var ty: Id = 0;
                    let same_pos = recordField(self_, bn, i);
                    if af.name == same_pos.name {
                        ty = same_pos.ty;
                        found = true;
                    } else {
                        for j in bn.b {
                            let bf = recordField(self_, bn, j);
                            if af.name == bf.name { ty = bf.ty; found = true; break; }
                        }
                    }
                    if !found { return unifyMismatch(self_, reporter, a, a_res, b, b_res); }
                    let pending_failure_12=pushUnification(pending,Pair { af.ty, ty , ..});
                    if pending_failure_12!=Error.none {return pending_failure_12;}
                }
            },
            _ => {},
        }
    }
    return Error.none;
}
// Two independently written tuple builders may bind different private
// variables for the same field transformation. Rename only these slots,
// leaving captured variables (such as a common item type) untouched.
recursive fn sameTupleMapper(self_:Store&,left:const Id[:],right:const Id[:])->bool,Error {
    let a = node(self_,head(self_,left[2],0));
    let b = node(self_,head(self_,right[2],0));
    if a.tag != Tag.product || b.tag != Tag.product || a.b != b.b { return false,Error.none; }
    var ax:Id[>..<]=[];
    var bx:Id[>..<]=[];
    var slots:Id[>..<]=[];
    for slot in list(self_,List{a.a,a.b,..}) { ax.push(head(self_,slot,0)); }
    for slot in list(self_,List{b.a,b.b,..}) { bx.push(head(self_,slot,0)); }
    for slot,i in ax {
        if node(self_,slot).tag!=Tag.variable || node(self_,bx[i]).tag!=Tag.variable {return false,Error.none;}
        let v,err=fresh(self_);
        if err!=Error.none {return false,err;}
        slots.push(v);
    }
    let l,err=resolve(self_,left[1],0);
    if err!=Error.none {return false,err;}
    let r,err=resolve(self_,right[1],0);
    if err!=Error.none {return false,err;}
    let one,err=substitute(self_,l,ax,slots);
    if err!=Error.none {return false,err;}
    let two,err=substitute(self_,r,bx,slots);
    if err!=Error.none {return false,err;}
    return equalSymbolic(self_,one,two);
}
recursive fn unifyProjectionArguments<R>(self_:Store&,a:Id,b:Id,reporter:R,aa:const Id[:],bb:const Id[:])->Error {
                if aa.len != bb.len { return mismatch(self_, reporter, a, b); }
                if aa.len == 3 && isTupleFields(node(self_,a).a,node(self_,a).b) && head(self_,aa[0],0) == head(self_,bb[0],0) {
                    let same,err=sameTupleMapper(self_,aa,bb);
                    if err!=Error.none || same {return err;}
                }
                for left_arg, i in aa {
                    let al, ae = resolve(self_, left_arg, 0); if ae != Error.none { return ae; } let bl, be = resolve(self_, bb[i], 0); if be != Error.none { return be; }
                    if al == bl { continue; } let same, error = equalSymbolic(self_, al, bl); if error != Error.none { return error; } if !same { return mismatch(self_, reporter, a, b); }
                }
 return Error.none;
}
fn isRank(tag: Tag) -> bool { match tag { forall, existential, bound, rigid => { return true; }, _ => { return false; }, } }
fn usageCode(kind: UsageKind) -> u32 { return kind; }
fn usageFromCode(code: u32) -> UsageKind, Error { if code > 8 { return 0, Error.type_mismatch; } return code, Error.none; }
fn appendChildren(self_: const Store&, pending: Id[>..<]&, id: Id, scoped_identity: bool) {
    let value = node(self_, id);
    match value.tag {
        function => { pending.append([value.a, value.b]); }, product => { pending.append(list(self_, List { value.a, value.b , ..})); },
        usage => { pending.push(value.a); if value.c != 0 { pending.push(value.c); } },
        scoped => { pending.push(value.a); if scoped_identity && value.b == 0 { pending.push(value.c); } },
        forall, existential => { pending.push(value.a); },
        array, list, cursor, resolver, provider => { pending.push(value.a); }, state_provider => { pending.append([value.a, value.b, value.c]); },
        record => { for i in value.b { pending.push(recordField(self_, value, i).ty); } },
        nominal, projection, instance_selection => { pending.append(nominalArguments(self_, value)); }, _ => {},
    }
}
// A worker may inspect a scheme between inference groups. Resolving it
// here would allocate nodes and charge the public inference budget.
fn generalized(self_:const Store&,scheme:Scheme)->bool {
    var pending:Id[>..<]=[];
    pending.push(scheme.root);
    let quantified=list(self_,scheme.variables);
    var seen=dictionary<Id,bool>{};
    while pending.len!=0 {
        let id=head(self_,pending.pop(),0);
        if id<=never || closedHeight(self_,id)!=0 {continue;}
        let value=node(self_,id);
        if value.tag==Tag.variable {
            if !has(quantified,id) {return false;}
            continue;
        }
        if ::contains(seen,id) {continue;}
        ::insert(seen,id,true);
        appendFreeChildren(self_,pending,id,value);
    }
    return true;
}
fn appendFreeChildren(self_:const Store&,pending:Id[>..<]&,id:Id,value:Node) {
    if value.tag==Tag.function || value.tag==Tag.provider {
        for label in rowLabels(self_,value.c) {
            pending.append(operationArguments(self_,label));
            let instance=operation(self_,label).instance;
            if instance.unit==0 && instance.decl!=0 {pending.push(instance.decl);}
        }
    }
    appendChildren(self_,pending,id,true);
}
fn freeVariables(self_: Store&, root: Id) -> Id[>..], Error {
    let resolved, error = resolve(self_, root, 0);
    if error != Error.none { return [], error; }
    if resolved <= never || closedHeight(self_, resolved) != 0 { return [], Error.none; }
    if node(self_, resolved).tag == Tag.variable { return [resolved], Error.none; }
    return collectFreeVariables(self_, resolved);
}

// Allocate traversal scratch only for composite types that might be open.
fn collectFreeVariables(self_: Store&, resolved: Id) -> Id[>..], Error {
    var values: Id[>..] = [];
    self_.normalization.free_type_queries += 1;
    if self_.occurs_seen.len < self_.nodes.len {
        self_.occurs_seen.resize(self_.nodes.len, 0);
        if self_.occurs_seen.failure != Error.none { return [], self_.occurs_seen.failure; }
    }
    self_.occurs_generation += 1;
    if self_.occurs_generation == 0 { for &v in self_.occurs_seen.items { v = 0; } self_.occurs_generation = 1; }
    let gen = self_.occurs_generation;
    var fast: Id[32] = [0; 32]; var fast_len: i64 = 1; fast[0] = resolved;
    var pending: Id[>..<] = [];
    while fast_len > 0 || pending.len > 0 {
        var id: Id = 0;
        if pending.len > 0 { id = pending.pop(); } else { fast_len -= 1; id = fast[fast_len]; }
        self_.normalization.free_type_visits += 1;
        if self_.has_projections { let error = chargeProjection(self_); if error != Error.none { return [], error; } }
        if closedHeight(self_, id) != 0 { continue; }
        if self_.occurs_seen.items[id] == gen { continue; }
        self_.occurs_seen.items[id] = gen;
        let value = node(self_, id);
        if value.tag == Tag.variable {
            values.push(id);
        } else if pending.len == 0 && fast_len <= 28 && (value.tag == Tag.function || value.tag == Tag.array || value.tag == Tag.list || value.tag == Tag.cursor || value.tag == Tag.resolver || value.tag == Tag.usage) {
            if value.tag == Tag.function {
                if value.c != 0 {
                    for label in rowLabels(self_, value.c) {
                        for arg in operationArguments(self_, label) { if pending.len == 0 && fast_len < 32 { fast[fast_len] = arg; fast_len += 1; } else { pending.push(arg); } }
                        let inst = operation(self_, label).instance;
                        if inst.unit == 0 && inst.decl != 0 { if pending.len == 0 && fast_len < 32 { fast[fast_len] = inst.decl; fast_len += 1; } else { pending.push(inst.decl); } }
                    }
                }
                if pending.len == 0 && fast_len + 2 <= 32 { fast[fast_len] = value.a; fast[fast_len + 1] = value.b; fast_len += 2; }
                else { pending.append([value.a, value.b]); }
            } else if value.tag == Tag.usage {
                fast[fast_len] = value.a; fast_len += 1;
                if value.c != 0 { fast[fast_len] = value.c; fast_len += 1; }
            } else {
                fast[fast_len] = value.a; fast_len += 1;
            }
        } else {
            appendFreeChildren(self_, pending, id, value);
        }
    }
    return values, Error.none;
}
struct ProjectionWork { root: Id, row: bool = false }
fn hash(value: ProjectionWork) -> u64 { var row: u64 = 0; if value.row { row = 1; } return ::hash_combine(::hash(value.root), ::hash(row)); }
fn containsProjection(self_: Store&, root: Id) -> bool, Error {
    if !self_.has_projections || root == 0 { return false, Error.none; }
    var pending: ProjectionWork[>..<] = []; var seen = dictionary<ProjectionWork, bool> {}; pending.push(ProjectionWork { root , ..}); var remaining: i64 = 1000000;
    while pending.len > 0 {
        let item = pending.pop(); if self_.has_projections { let error = chargeProjection(self_); if error != Error.none { return false, error; } }
        if remaining == 0 { return false, Error.type_limit; } remaining -= 1;
        if ::contains(seen,item) { continue; } ::insert(seen,item, true);
        if item.row { for label in rowLabels(self_, item.root) { for argument in operationArguments(self_, label) { pending.push(ProjectionWork { argument , ..}); } } continue; }
        let id = head(self_, item.root, 0); if closedHeight(self_, id) != 0 { continue; } let value = node(self_, id);
        if value.tag == Tag.projection { return true, Error.none; }
        if value.tag == Tag.function { pending.append([ProjectionWork { value.a , ..}, ProjectionWork { value.b , ..}, ProjectionWork { value.c, true , ..}]); continue; }
        if value.tag == Tag.provider { pending.append([ProjectionWork { value.a , ..}, ProjectionWork { value.c, true , ..}]); continue; }
        var children: Id[>..<] = []; appendChildren(self_, children, id, false); for child in children { pending.push(ProjectionWork { child , ..}); }
    }
    return false, Error.none;
}
fn has(values: const u32[:], value: u32) -> bool { for item in values { if item == value { return true; } } return false; }
fn unionInto(self_: Store&, values: u32[>..]&, added: const u32[:]) -> Error { for item in added { if !has(values, item) { values.push(item); } } return Error.none; }
struct RowWork { id: Id, at: Cursor, depth: u32 = 0 }
// Keep the empty case scalar. Computing the surrounding environment can
// examine every active binding at each level of a long call chain.
fn mayHaveFreeRows(self_: const Store&, root: Id) -> bool {
    if root <= never || closedHeight(self_, root) != 0 { return false; }
    let nodes = self_.nodes.items;
    var selected = root;
    if isVar(nodes[root].tag) || self_.associated_equations.count != 0 { selected = head(self_, root, 0); }
    if selected <= never { return false; }
    let sn = nodes[selected];
    match sn.tag {
        variable, type_constructor => { return false; },
        function => {
            if !self_.has_projections {
                if closedHeightForNode(self_, selected, sn) != 0 { return false; }
                if sn.c == 0 &&
                    (sn.a <= never || closedHeightForNode(self_, sn.a, nodes[sn.a]) != 0) &&
                    (sn.b <= never || closedHeightForNode(self_, sn.b, nodes[sn.b]) != 0) {
                    return false;
                }
            }
        },
        array, list, cursor => {
            if !self_.has_projections &&
                (closedHeightForNode(self_, selected, sn) != 0 || sn.a <= never || closedHeightForNode(self_, sn.a, nodes[sn.a]) != 0) {
                return false;
            }
        },
        usage => {
            if !self_.has_projections &&
                (closedHeightForNode(self_, selected, sn) != 0 || (sn.c == 0 && (sn.a <= never || closedHeightForNode(self_, sn.a, nodes[sn.a]) != 0))) {
                return false;
            }
        },
        nominal => {
            if !self_.has_projections {
                if closedHeightForNode(self_, selected, sn) != 0 { return false; }
                let n_args = nominalArguments(self_, sn);
                if n_args.len <= 4 {
                    var all_row_free = true;
                    for arg in n_args {
                        if arg <= never { continue; }
                        let an = nodes[arg];
                        if closedHeightForNode(self_, arg, an) != 0 { continue; }
                        if isVar(an.tag) && an.b == 0 && self_.variables.items[an.a].first == none { continue; }
                        all_row_free = false; break;
                    }
                    if all_row_free { return false; }
                }
            }
        },
        product => {
            if !self_.has_projections {
                if closedHeightForNode(self_, selected, sn) != 0 { return false; }
                if sn.b <= 4 {
                    var all_row_free = true;
                    for arg in self_.extra.items[sn.a..sn.a + sn.b] {
                        if arg <= never { continue; }
                        let an = nodes[arg];
                        if closedHeightForNode(self_, arg, an) != 0 { continue; }
                        if isVar(an.tag) && an.b == 0 && self_.variables.items[an.a].first == none { continue; }
                        all_row_free = false; break;
                    }
                    if all_row_free { return false; }
                }
            }
        },
        record => {
            if !self_.has_projections {
                if closedHeightForNode(self_, selected, sn) != 0 { return false; }
                if sn.b <= 4 {
                    var all_row_free = true;
                    for fi in 0..(sn.b as i64) {
                        let arg = recordField(self_, sn, fi).ty;
                        if arg <= never { continue; }
                        let an = nodes[arg];
                        if closedHeightForNode(self_, arg, an) != 0 { continue; }
                        if isVar(an.tag) && an.b == 0 && self_.variables.items[an.a].first == none { continue; }
                        all_row_free = false; break;
                    }
                    if all_row_free { return false; }
                }
            }
        },
        _ => {
            if !self_.has_projections && closedHeightForNode(self_, selected, sn) != 0 { return false; }
        },
    }
    return true;
}
fn freeRowVariables(self_: Store&, root: Id) -> u32[>..], Error {
    if !mayHaveFreeRows(self_, root) { return [], Error.none; }
    return collectFreeRows(self_, root);
}
fn collectFreeRows(self_: Store&, root: Id) -> u32[>..], Error {
    let nodes = self_.nodes.items;
    self_.normalization.free_row_queries += 1; var result: u32[>..] = [];
    if self_.occurs_seen.len < self_.nodes.len {
        self_.occurs_seen.resize(self_.nodes.len, 0);
        if self_.occurs_seen.failure != Error.none { return [], self_.occurs_seen.failure; }
    }
    self_.occurs_generation += 1;
    if self_.occurs_generation == 0 { for &v in self_.occurs_seen.items { v = 0; } self_.occurs_generation = 1; }
    let gen = self_.occurs_generation;
    var stack: RowWork[16] = [default<RowWork>(); 16]; var stack_len: i64 = 1; stack[0] = RowWork { root, 0 , ..};
    var overflow: RowWork[>..<] = [];
    var fast_seen: u64[16] = [0; 16];
    var fast_seen_len: i64 = 0;
    var seen_overflow = false;
    var seen = dictionary<u64, bool> {};
    while stack_len > 0 || overflow.len > 0 {
        var work = default<RowWork>();
        if overflow.len > 0 { work = overflow.pop(); } else { stack_len -= 1; work = stack[stack_len]; }
        self_.normalization.free_row_visits += 1;
        if self_.has_projections { let error = chargeProjection(self_); if error != Error.none { return [], error; } }
        if work.depth >= 1024 { return [], Error.type_limit; } var id = work.id; var at = work.at;
        if id <= never { continue; }
        var value = nodes[id];
        while isVar(value.tag) {
            at = max(at, value.b); let write = replacement(self_, value.a, at); if !write.present { break; }
            id = write.value.replacement; at = write.value.position + 1; value = nodes[id];
        }
        block {
            if id <= never { continue; }
            match value.tag { variable, type_constructor => { continue; }, _ => {}, }
            let height = closedHeightForNode(self_, id, value); if height != 0 { if work.depth + height > 1024 { return [], Error.type_limit; } continue; }
        }
        if at == 0 {
            if self_.occurs_seen.items[id] == gen { continue; }
            self_.occurs_seen.items[id] = gen;
        } else {
            let key = ((id as u64) << 32) | at;
            if !seen_overflow {
                var dup = false;
                for si in 0..fast_seen_len {
                    if fast_seen[si] == key { dup = true; break; }
                }
                if dup { continue; }
                if fast_seen_len < 16 {
                    fast_seen[fast_seen_len] = key;
                    fast_seen_len += 1;
                } else {
                    seen_overflow = true;
                    for si in 0..16 { ::insert(seen, fast_seen[si], true); }
                    ::insert(seen, key, true);
                }
            } else {
                if ::contains(seen,key) { continue; } ::insert(seen,key, true);
            }
        }
        let next_depth = work.depth + 1;
        var has_row_field = false;
        if value.c != 0 {
            match value.tag { function, provider => { has_row_field = true; }, _ => {}, }
        }
        if has_row_field {
            var row_ = self_.effects.node(value.c); var row_at = max(at, row_.cursor);
            loop {
                for label in self_.effects.list(row_.labels) {
                    for argument in operationArguments(self_, label) {
                        if stack_len < stack.len { stack[stack_len] = RowWork { argument, at, next_depth , ..}; stack_len += 1; }
                        else { overflow.push(RowWork { argument, at, next_depth , ..}); }
                    }
                }
                var variable = none; match row_.tail { variable v => { variable = v.value; }, _ => { break; }, }
                row_at = max(row_at, row_.cursor); let write, found = self_.effects.replacementAt(variable, row_at); if !found { break; }
                row_ = self_.effects.node(write.replacement); row_at = write.position + 1;
            }
            match row_.tail { variable v => { if !has(result, v.value) { result.push(v.value); } }, _ => {}, }
        }
        match value.tag {
            function => {
                if stack_len < stack.len { stack[stack_len] = RowWork { value.a, at, next_depth , ..}; stack_len += 1; } else { overflow.push(RowWork { value.a, at, next_depth , ..}); }
                if stack_len < stack.len { stack[stack_len] = RowWork { value.b, at, next_depth , ..}; stack_len += 1; } else { overflow.push(RowWork { value.b, at, next_depth , ..}); }
            },
            product => {
                for child in list(self_, List { value.a, value.b , ..}) {
                    if stack_len < stack.len { stack[stack_len] = RowWork { child, at, next_depth , ..}; stack_len += 1; }
                    else { overflow.push(RowWork { child, at, next_depth , ..}); }
                }
            },
            usage => {
                if stack_len < stack.len { stack[stack_len] = RowWork { value.a, at, next_depth , ..}; stack_len += 1; } else { overflow.push(RowWork { value.a, at, next_depth , ..}); }
                if value.c != 0 { if stack_len < stack.len { stack[stack_len] = RowWork { value.c, at, next_depth , ..}; stack_len += 1; } else { overflow.push(RowWork { value.c, at, next_depth , ..}); } }
            },
            scoped, forall, existential, array, list, cursor, resolver, provider => {
                if stack_len < stack.len { stack[stack_len] = RowWork { value.a, at, next_depth , ..}; stack_len += 1; } else { overflow.push(RowWork { value.a, at, next_depth , ..}); }
            },
            state_provider => {
                for child in [value.a, value.b, value.c] {
                    if stack_len < stack.len { stack[stack_len] = RowWork { child, at, next_depth , ..}; stack_len += 1; } else { overflow.push(RowWork { child, at, next_depth , ..}); }
                }
            },
            record => {
                for i in value.b {
                    let child = recordField(self_, value, i).ty;
                    if stack_len < stack.len { stack[stack_len] = RowWork { child, at, next_depth , ..}; stack_len += 1; } else { overflow.push(RowWork { child, at, next_depth , ..}); }
                }
            },
            nominal, projection, instance_selection => {
                for child in nominalArguments(self_, value) {
                    if stack_len < stack.len { stack[stack_len] = RowWork { child, at, next_depth , ..}; stack_len += 1; } else { overflow.push(RowWork { child, at, next_depth , ..}); }
                }
            },
            _ => {},
        }
    }
    return result, Error.none;
}
struct KindStamp { mutation_epoch: u64, rank_types: bool, proof_kinds: bool }
struct Substitution {
    old: const Id[:], fresh_ids: const Id[:], old_rows: const u32[:], fresh_rows: const effects::Id[:],
    leaves: dictionary<Id, u32>&, row_leaves: dictionary<u32, u32>&,
    checked: opt::Option<KindStamp>   = opt::Option<KindStamp> { false, default<KindStamp>() , ..},
}
fn deinit(self_:Substitution&) {::clear(self_.leaves);::clear(self_.row_leaves);self_.checked.present=false;}
fn substitutionLeaf(leaves:const dictionary<u32,u32>&,key:u32)->u32? {return ::get(leaves,key);}
fn substitutionLeaf(leaves:const Map_associated_equations&,key:u32)->u32? {return get(leaves,key);}
fn typeIndex<L>(old:const Id[:],leaves:const L&,root:Id) -> i64, bool {
    if leaves.count != 0 { let index = substitutionLeaf(leaves,root); if index { return index as i64, true; } return 0, false; }
    for before, index in old { if before == root { return index, true; } } return 0, false;
}
fn rowIndex<R>(old_rows:const u32[:],row_leaves:const R&,variable:u32,from:i64) -> i64, bool {
    if from == 0 && row_leaves.count != 0 { let index = substitutionLeaf(row_leaves,variable); if index { return index as i64, true; } return 0, false; }
    for before, offset in old_rows[from..] { if before == variable { return from + offset, true; } } return 0, false;
}
fn prepareSubstitution(self_: Store&, old: const Id[:], fresh_ids: const Id[:], old_rows: const u32[:], fresh_rows: const effects::Id[:],
                       leaves: dictionary<Id, u32>&, row_leaves: dictionary<u32, u32>&) -> Substitution, Error {
    assert(old.len == fresh_ids.len && old_rows.len == fresh_rows.len);
    var result = Substitution { old, fresh_ids, old_rows, fresh_rows, leaves, row_leaves , ..};
    if old.len > 16 { for before, index in old { if !::contains(leaves,before) { ::insert(leaves,before, index as u32); } } }
    if old_rows.len > 16 { for before, index in old_rows { if !::contains(row_leaves,before) { ::insert(row_leaves,before, index as u32); } } }
    return result, Error.none;
}
recursive fn substitute(self_:Store&,root:Id,old:const Id[:],fresh_ids:const Id[:])->Id,Error {return substituteWithRows(self_,root,old,fresh_ids,[],[]);}
recursive fn substituteWithRows(self_:Store&,root:Id,old:const Id[:],fresh_ids:const Id[:],old_rows:const u32[:],fresh_rows:const effects::Id[:])->Id,Error {
 assert(old.len==fresh_ids.len && old_rows.len==fresh_rows.len);
 var leaves=Map_associated_equations{..};var row_leaves=Map_associated_equations{..};var checked=opt::none<KindStamp>();
 return substituteInputs(self_,root,old,fresh_ids,old_rows,fresh_rows,leaves,row_leaves,checked);
}
recursive fn substitutePrepared(self_:Store&,substitution:Substitution&,root:Id)->Id,Error {
 return substituteInputs(self_,root,substitution.old,substitution.fresh_ids,substitution.old_rows,substitution.fresh_rows,substitution.leaves,substitution.row_leaves,substitution.checked);
}
recursive fn substituteInputs<L,R>(self_:Store&,root:Id,old:const Id[:],fresh_ids:const Id[:],old_rows:const u32[:],fresh_rows:const effects::Id[:],leaves:const L&,row_leaves:const R&,checked:opt::Option<KindStamp>&)->Id,Error {
 let attribution_start=self_.nodes.len;let result,error=substituteInputsInner(self_,root,old,fresh_ids,old_rows,fresh_rows,leaves,row_leaves,checked);
 saturatedAdd(self_.normalization.substitute_nodes_added,(self_.nodes.len-attribution_start) as u64);return result,error;
}
recursive fn substituteInputsInner<L,R>(self_:Store&,root:Id,old:const Id[:],fresh_ids:const Id[:],old_rows:const u32[:],fresh_rows:const effects::Id[:],leaves:const L&,row_leaves:const R&,checked:opt::Option<KindStamp>&)->Id,Error {
 if old.len==0 && old_rows.len==0 {return root,Error.none;}
 let error=checkReplacementKinds(self_,old,fresh_ids,checked);if error!=Error.none {return 0,error;}
 if root <= never || node(self_, root).tag == Tag.variable || (!self_.has_rank_types && !self_.has_proof_kinds && closedHeight(self_, root) != 0) {
  increment(self_.normalization.substitute_depth_entries);
  if self_.has_projections { let error = chargeProjection(self_); if error != Error.none { return 0, error; } }
  let index, found = typeIndex(old, leaves, root);
  if found { return fresh_ids[index], Error.none; }
  return root, Error.none;
 }
 var copied=Map_associated_equations{..};let result,error=substituteDepth(self_,root,old,fresh_ids,old_rows,fresh_rows,leaves,row_leaves,copied,0);copied.deinit();return result,error;
}
fn checkReplacementKinds(self_: Store&, old:const Id[:],fresh_ids:const Id[:],checked:opt::Option<KindStamp>&) -> Error {
    let stamp = KindStamp { self_.mutation_epoch, self_.has_rank_types, self_.has_proof_kinds , ..};
    if checked.present && stamp.mutation_epoch != 0xffffffffffffffff && checked.value == stamp { return Error.none; }
    for original, i in old {
        let replacement_id = fresh_ids[i]; let leaf = node(self_, original);
        if (leaf.tag == Tag.bound && leaf.b == 1) || (leaf.tag == Tag.rigid && leaf.c == 1) { if !rowIdentity(self_, replacement_id) { return Error.type_mismatch; } }
        else if (leaf.tag == Tag.bound && leaf.b == 2) || (leaf.tag == Tag.rigid && leaf.c == 2) { if !regionIdentity(self_, replacement_id) { return Error.type_mismatch; } }
        else { let error = dataKind(self_, replacement_id); if error != Error.none { return error; } }
    }
    checked = opt::Option<KindStamp> { true, stamp , ..}; return Error.none;
}
recursive fn substitutedRow<L,R>(self_:Store&,root:effects::Id,old:const Id[:],fresh_ids:const Id[:],old_rows:const u32[:],fresh_rows:const effects::Id[:],leaves:const L&,row_leaves:const R&,copied:Map_associated_equations&,depth:i64)->effects::Id,Error {
 if self_.has_projections {let error=chargeProjection(self_);if error!=Error.none {return 0,error;}}
 if root==0 {return 0,Error.none;}
 let row_=row(self_,root);
 if row_.labels.len==0 {
  match row_.tail {
   closed => {return root,Error.none;},
   _ => {},
  }
 }
 let labels=substitution_ids.alloc_slice(row_.labels.len);
 let result,error=substitutedRowLabels(self_,root,row_,old,fresh_ids,old_rows,fresh_rows,leaves,row_leaves,copied,depth,labels);substitution_ids.free_slice(labels);return result,error;
}
recursive fn substitutedRowLabels<L,R>(self_:Store&,root:effects::Id,row_:effects::Row,old:const Id[:],fresh_ids:const Id[:],old_rows:const u32[:],fresh_rows:const effects::Id[:],leaves:const L&,row_leaves:const R&,copied:Map_associated_equations&,depth:i64,labels:effects::Label[:])->effects::Id,Error {
 var changed=false;
    for index in row_.labels.len {
        let label = self_.effects.list(row_.labels)[index]; if self_.has_projections { let error = chargeProjection(self_); if error != Error.none { return 0, error; } }
        let operation_=operation(self_,label);let arguments=substitution_ids.alloc_slice(operation_.arguments.len);
        let next,error=substituteOperationArguments(self_,label,operation_,old,fresh_ids,old_rows,fresh_rows,leaves,row_leaves,copied,depth,arguments);substitution_ids.free_slice(arguments);if error!=Error.none {return 0,error;}
        changed=changed || next!=label;labels[index]=next;
    }
    var result = root;
    match row_.tail { formal v => {
        let index, found = typeIndex(old,leaves, v.value);
        if found { let replacement_row, re = rowType(self_, fresh_ids[index]); if re != Error.none { return 0, re; }
            let next, error = self_.effects.substituteFormal(root, old[index], replacement_row); if error != Error.none { return 0, effectError(error); } result = next; }
    }, _ => {}, }
    if changed {
        let next,error=rebuildSubstitutedRow(self_,root,row_,result,labels);if error!=Error.none {return 0,error;}result=next;
    }
    var from: i64 = 0;
    while from < old_rows.len {
        var variable = none; match self_.effects.node(result).tail { variable v => { variable = v.value; }, _ => { break; }, }
        let index, found = rowIndex(old_rows,row_leaves, variable, from); if !found { break; }
        let next, error = self_.effects.substitute(result, old_rows[index], fresh_rows[index]); if error != Error.none { return 0, effectError(error); } result = next; from = index + 1;
    }
    return result, Error.none;
}
recursive fn substituteOperationArguments<L,R>(self_:Store&,label:effects::Label,operation_:Operation,old:const Id[:],fresh_ids:const Id[:],old_rows:const u32[:],fresh_rows:const effects::Id[:],leaves:const L&,row_leaves:const R&,copied:Map_associated_equations&,depth:i64,arguments:Id[:])->effects::Label,Error {
 var argument_changed=false;
        for offset in operation_.arguments.len {
            let argument = list(self_, operation_.arguments)[offset]; let next, error = substituteDepth(self_, argument, old,fresh_ids,old_rows,fresh_rows,leaves,row_leaves,copied, depth + 1); if error != Error.none { return 0, error; }
            argument_changed = argument_changed || next != argument; arguments[offset]=next;
        }
        var instance = operation_.instance;
        if instance.unit == 0 && instance.decl != 0 { let next, error = substituteDepth(self_, instance.decl, old,fresh_ids,old_rows,fresh_rows,leaves,row_leaves,copied, depth + 1); if error != Error.none { return 0, error; } instance.decl = next; }
        var next = label;
        if argument_changed || instance != operation_.instance { let result, error = internResolvedOperation(self_, operation_.identity, instance, arguments, true); if error != Error.none { return 0, error; } next = result; }
 return next,Error.none;
}
fn rebuildSubstitutedRow(self_:Store&,root:effects::Id,original:effects::Row,result:effects::Id,labels:const effects::Label[:])->effects::Id,Error {
 let replaced=row(self_,result);let cursor=max(original.cursor,replaced.cursor);
 if result==root {let next,error=self_.effects.rowAt(labels,replaced.tail,cursor);return next,effectError(error);}
 let extra=self_.effects.list(replaced.labels)[original.labels.len..];
 if extra.len==0 {let next,error=self_.effects.rowAt(labels,replaced.tail,cursor);return next,effectError(error);}
 let combined=substitution_ids.alloc_slice(labels.len+extra.len);for label,index in labels {combined[index]=label;}for label,index in extra {combined[labels.len+index]=label;}
 let next,error=self_.effects.rowAt(combined,replaced.tail,cursor);substitution_ids.free_slice(combined);return next,effectError(error);
}
recursive fn substituteDepth<L,R>(self_: Store&, root: Id, old:const Id[:],fresh_ids:const Id[:],old_rows:const u32[:],fresh_rows:const effects::Id[:],leaves:const L&,row_leaves:const R&, copied:Map_associated_equations&, depth: i64) -> Id, Error {
    increment(self_.normalization.substitute_depth_entries); if self_.has_projections { let error = chargeProjection(self_); if error != Error.none { return 0, error; } }
    if depth >= 1024 { return 0, Error.type_limit; }
    let index, found = typeIndex(old,leaves, root); if found { return fresh_ids[index], Error.none; }
    if root <= never || node(self_, root).tag == Tag.variable { return root, Error.none; }
    if !self_.has_rank_types && !self_.has_proof_kinds && closedHeight(self_, root) != 0 { return root, Error.none; }
    if depth != 0 { let known = get(copied,root); if known { increment(self_.normalization.substitute_memo_hits); return known, Error.none; } }
    let result, error = substituteNode(self_, root, old,fresh_ids,old_rows,fresh_rows,leaves,row_leaves,copied, depth); if error != Error.none { return 0, error; }
    if result == root { increment(self_.normalization.substitute_unchanged); } if depth != 0 { insert(copied,root,result);if copied.failure!=Error.none {return 0,copied.failure;} }
    return result, Error.none;
}
recursive fn substituteNode<L,R>(self_: Store&, root: Id, old:const Id[:],fresh_ids:const Id[:],old_rows:const u32[:],fresh_rows:const effects::Id[:],leaves:const L&,row_leaves:const R&, copied:Map_associated_equations&, depth: i64) -> Id, Error {
    if depth >= 1024 { return 0, Error.type_limit; } let value = node(self_, root);
    match value.tag {
        forall, existential => { return 0, Error.type_mismatch; },
        usage => {
            let payload, pe = substituteDepth(self_, value.a, old,fresh_ids,old_rows,fresh_rows,leaves,row_leaves,copied, depth + 1); if pe != Error.none { return 0, pe; }
            var region: Id = 0; if value.c != 0 { let next, error = substituteDepth(self_, value.c, old,fresh_ids,old_rows,fresh_rows,leaves,row_leaves,copied, depth + 1); if error != Error.none { return 0, error; } region = next; }
            if payload == value.a && region == value.c && canReuseSubstitutedData(self_) { return root, Error.none; }
            return usage(self_, payload, value.b, region);
        },
        scoped => {
            let descriptor, de = substituteDepth(self_, value.a, old,fresh_ids,old_rows,fresh_rows,leaves,row_leaves,copied, depth + 1); if de != Error.none { return 0, de; }
            var instance = NominalIdentity { value.b, value.c , ..}; if instance.unit == 0 { let next, error = substituteDepth(self_, instance.decl, old,fresh_ids,old_rows,fresh_rows,leaves,row_leaves,copied, depth + 1); if error != Error.none { return 0, error; } instance.decl = next; }
            if descriptor == value.a && instance.unit == value.b && instance.decl == value.c && canReuseSubstitutedData(self_) { return root, Error.none; }
            return scoped(self_, descriptor, instance);
        },
        function => {
            let parameter, pe = substituteDepth(self_, value.a, old,fresh_ids,old_rows,fresh_rows,leaves,row_leaves,copied, depth + 1); if pe != Error.none { return 0, pe; }
            let result, re = substituteDepth(self_, value.b, old,fresh_ids,old_rows,fresh_rows,leaves,row_leaves,copied, depth + 1); if re != Error.none { return 0, re; }
            var row_ = value.c;
            if value.c != 0 || self_.has_projections {
                let next_row, ee = substitutedRow(self_, value.c, old,fresh_ids,old_rows,fresh_rows,leaves,row_leaves,copied, depth + 1); if ee != Error.none { return 0, ee; }
                row_ = next_row;
            }
            if parameter == value.a && result == value.b && row_ == value.c && !self_.has_rank_types {
                return root, Error.none;
            }
            return functionWithEffects(self_, parameter, result, row_);
        },
        product => {
            return substituteProduct(self_,root,value,old,fresh_ids,old_rows,fresh_rows,leaves,row_leaves,copied,depth);
        },
        array, list, cursor, resolver => {
            let next, error = substituteDepth(self_, value.a, old,fresh_ids,old_rows,fresh_rows,leaves,row_leaves,copied, depth + 1); if error != Error.none { return 0, error; }
            if next == value.a && canReuseSubstitutedData(self_) { return root, Error.none; }
            if value.tag == Tag.resolver { return resolver(self_, next); } return sequence(self_, value.tag, next);
        },
        provider => {
            let child, ce = substituteDepth(self_, value.a, old,fresh_ids,old_rows,fresh_rows,leaves,row_leaves,copied, depth + 1); if ce != Error.none { return 0, ce; }
            var row_ = value.c;
            if value.c != 0 || self_.has_projections {
                let next_row, re = substitutedRow(self_, value.c, old,fresh_ids,old_rows,fresh_rows,leaves,row_leaves,copied, depth + 1); if re != Error.none { return 0, re; }
                row_ = next_row;
            }
            if child == value.a && row_ == value.c && canReuseSubstitutedData(self_) { return root, Error.none; }
            return provider(self_, child, row_);
        },
        state_provider => {
            let read, re = substituteDepth(self_, value.a, old,fresh_ids,old_rows,fresh_rows,leaves,row_leaves,copied, depth + 1); if re != Error.none { return 0, re; }
            let write, we = substituteDepth(self_, value.b, old,fresh_ids,old_rows,fresh_rows,leaves,row_leaves,copied, depth + 1); if we != Error.none { return 0, we; }
            let state, se = substituteDepth(self_, value.c, old,fresh_ids,old_rows,fresh_rows,leaves,row_leaves,copied, depth + 1); if se != Error.none { return 0, se; }
            if read == value.a && write == value.b && state == value.c && canReuseSubstitutedData(self_) { return root, Error.none; }
            return stateProvider(self_, read, write, state);
        },
        record => {
            return substituteRecord(self_,root,value,old,fresh_ids,old_rows,fresh_rows,leaves,row_leaves,copied,depth);
        },
        nominal, projection, instance_selection => {
            return substituteArguments(self_,root,value,old,fresh_ids,old_rows,fresh_rows,leaves,row_leaves,copied,depth);
        },
        _ => { return root, Error.none; },
    }
}
reusable[] var substitution_ids:Id[>..];
reusable[] var substitution_fields:Field[>..];
// Rank and proof kinds can change the validity of a data child through its
// inference variable. Projected stores retain their original inference work.
fn canReuseSubstitutedData(self_: const Store&) -> bool {
    return !self_.has_rank_types && !self_.has_proof_kinds;
}

recursive fn substituteProduct<L,R>(self_:Store&,root:Id,value:Node,old:const Id[:],fresh_ids:const Id[:],old_rows:const u32[:],fresh_rows:const effects::Id[:],leaves:const L&,row_leaves:const R&,copied:Map_associated_equations&,depth:i64)->Id,Error {
    var fields: Id[:] = default<Id[:]>();
    for index in value.b {
        let child = self_.extra.items[value.a + index];
        let next, error = substituteDepth(self_, child, old, fresh_ids, old_rows, fresh_rows, leaves, row_leaves, copied, depth + 1);
        if error != Error.none { if fields.len != 0 { substitution_ids.free_slice(fields); } return 0, error; }
        if fields.len == 0 {
            if next == child { continue; }
            fields = substitution_ids.alloc_slice(value.b);
            fields[..index].move_from(self_.extra.items[value.a..value.a + index]);
        }
        fields[index] = next;
    }
    if fields.len == 0 {
        if canReuseSubstitutedData(self_) { return root, Error.none; }
        fields = substitution_ids.alloc_slice(value.b);
        fields.move_from(self_.extra.items[value.a..value.a + value.b]);
    }
    let result, error = product(self_, fields);
    substitution_ids.free_slice(fields);
    return result, error;
}

recursive fn substituteRecord<L,R>(self_:Store&,root:Id,value:Node,old:const Id[:],fresh_ids:const Id[:],old_rows:const u32[:],fresh_rows:const effects::Id[:],leaves:const L&,row_leaves:const R&,copied:Map_associated_equations&,depth:i64)->Id,Error {
    var fields: Field[:] = default<Field[:]>();
    for index in value.b {
        let field = recordField(self_, value, index);
        let next, error = substituteDepth(self_, field.ty, old, fresh_ids, old_rows, fresh_rows, leaves, row_leaves, copied, depth + 1);
        if error != Error.none { if fields.len != 0 { substitution_fields.free_slice(fields); } return 0, error; }
        if fields.len == 0 {
            if next == field.ty { continue; }
            fields = substitution_fields.alloc_slice(value.b);
            for prefix in index { fields[prefix] = recordField(self_, value, prefix); }
        }
        fields[index] = Field { field.name, next, .. };
    }
    if fields.len == 0 {
        if canReuseSubstitutedData(self_) { return root, Error.none; }
        fields = substitution_fields.alloc_slice(value.b);
        for index in value.b { fields[index] = recordField(self_, value, index); }
    }
    let result, error = record(self_, fields);
    substitution_fields.free_slice(fields);
    return result, error;
}

recursive fn substituteArguments<L,R>(self_:Store&,root:Id,value:Node,old:const Id[:],fresh_ids:const Id[:],old_rows:const u32[:],fresh_rows:const effects::Id[:],leaves:const L&,row_leaves:const R&,copied:Map_associated_equations&,depth:i64)->Id,Error {
    let count = self_.extra.items[value.c];
    if count == 0 && value.tag == Tag.nominal { return root, Error.none; }
    var args: Id[:] = default<Id[:]>();
    for index in count {
        let child = self_.extra.items[value.c + 1 + index];
        let next, error = substituteDepth(self_, child, old, fresh_ids, old_rows, fresh_rows, leaves, row_leaves, copied, depth + 1);
        if error != Error.none { if args.len != 0 { substitution_ids.free_slice(args); } return 0, error; }
        if args.len == 0 {
            if next == child { continue; }
            args = substitution_ids.alloc_slice(count);
            args[..index].move_from(self_.extra.items[value.c + 1..value.c + 1 + index]);
        }
        args[index] = next;
    }
    if args.len == 0 {
        if value.tag == Tag.nominal && canReuseSubstitutedData(self_) { return root, Error.none; }
        if count != 0 {
            args = substitution_ids.alloc_slice(count);
            args.move_from(self_.extra.items[value.c + 1..value.c + 1 + count]);
        }
    }
    var result: Id = 0; var error = Error.none;
    if value.tag == Tag.projection { result, error = projection(self_, NominalIdentity { value.a, value.b, .. }, projectionMember(self_, value), args); }
    else if value.tag == Tag.instance_selection { result, error = instanceSelection(self_, NominalIdentity { value.a, value.b, .. }, args); }
    else { result, error = nominal(self_, NominalIdentity { value.a, value.b, .. }, args); }
    if args.len != 0 { substitution_ids.free_slice(args); }
    return result, error;
}

// Each generic call instantiates its own variables. Once its result has been
// resolved, two tuples or records may have the very same children. Share that
// structure in the published scheme before the next caller instantiates it.
fn compactSignature(self_:Store&,root:Id)->Id,Error {
    if self_.has_projections {return root,Error.none;}
    var result=node(self_,root);
    while result.tag==Tag.function {result=node(self_,result.b);}
    if result.tag!=Tag.product && result.tag!=Tag.record {return root,Error.none;}
    var nested=false;
    for i in result.b {
        var child=self_.extra.items[result.a+i];
        if result.tag==Tag.record {child=recordField(self_,result,i).ty;}
        let tag=node(self_,child).tag;
        if tag==Tag.product || tag==Tag.record {nested=true;break;}
    }
    if !nested {return root,Error.none;}
    var visited=dictionary<Id,Id>{};
    var shapes=dictionary<u64,Id>{};
    var remaining:i64=65536;
    var arrows:Node[>..]=[];
    var result_id=root;
    while node(self_,result_id).tag==Tag.function {
        let arrow=node(self_,result_id);
        arrows.push(arrow);
        result_id=arrow.b;
    }
    let shared,error=compactAggregate(self_,result_id,visited,shapes,remaining,0);
    if error!=Error.none || shared==result_id {return root,error;}
    var child=shared;
    while arrows.len!=0 {
        let arrow=arrows.pop();
        let rebuilt,failure=functionWithEffects(self_,arrow.a,child,arrow.c);
        if failure!=Error.none {return 0,failure;}
        child=rebuilt;
    }
    return child,Error.none;
}
recursive fn compactAggregate(self_:Store&,root:Id,visited:dictionary<Id,Id>&,shapes:dictionary<u64,Id>&,remaining:i64&,depth:i64)->Id,Error {
    let value=node(self_,root);
    if depth>=1024 || remaining==0 {return root,Error.none;}
    if value.tag!=Tag.product && value.tag!=Tag.record {return root,Error.none;}
    let prior=::get(visited,root);if prior {return prior,Error.none;}
    var stride:u32=1;if value.tag==Tag.record {stride=2;}
    let count=value.b*stride;
    if count>=remaining {remaining=0;return root,Error.none;}
    remaining-=count+1;
    let words=substitution_ids.alloc_slice(count);
    let result,error=compactFields(self_,root,value,stride,words,visited,shapes,remaining,depth);
    substitution_ids.free_slice(words);
    if error==Error.none {::insert(visited,root,result);}
    return result,error;
}
recursive fn compactFields(self_:Store&,root:Id,value:Node,stride:u32,words:Id[:],visited:dictionary<Id,Id>&,shapes:dictionary<u64,Id>&,remaining:i64&,depth:i64)->Id,Error {
    var key=::hash(stride);var changed=false;
    for i in value.b {
        let offset=i*stride;
        if stride==2 {
            let label=self_.extra.items[value.a+offset];
            words[offset]=label;key=::hash_combine(key,::hash(label));
        }
        let index=offset+stride-1;
        let old=self_.extra.items[value.a+index];
        let child,error=compactAggregate(self_,old,visited,shapes,remaining,depth+1);
        if error!=Error.none {return 0,error;}
        words[index]=child;key=::hash_combine(key,::hash(child));changed=changed || old!=child;
    }
    let prior=::get(shapes,key);
    if prior {
        let found=node(self_,prior);
        if found.tag==value.tag && found.b==value.b && self_.extra.items[found.a..found.a+words.len]==words {return prior,Error.none;}
    }
    var result=root;
    if changed {
        let span,error=saveList(self_,words);if error!=Error.none {return 0,error;}
        let id,failure=add(self_,Node{tag:value.tag,a:span.start,b:value.b,..});if failure!=Error.none {return 0,failure;}
        result=id;
    }
    ::insert(shapes,key,result);
    return result,Error.none;
}

struct CovariantInput { root: Id, depth: i64 }
fn hash(value: CovariantInput) -> u64 { return ::hash_combine(::hash(value.root), ::hash(value.depth)); }
struct CovariantEntry { root: Id, depth: i64, protected: List, result: Id }
struct CovariantMemo { entries: CovariantEntry[>..]&, protected_values: u32[>..]& }
fn closeCovariant(self_: Store&, root: Id, generalized: const u32[:], protected: const u32[:]) -> Id, Error {
    let attribution_start = self_.nodes.len;
    var entries: CovariantEntry[>..] = []; var protected_values: u32[>..] = []; var memo = CovariantMemo { entries, protected_values , ..}; var decisions: u32[>..] = [];
    let result, error = closeCovariantDepth(self_, root, generalized, protected, decisions, false, memo, 0);
    saturatedAdd(self_.normalization.close_nodes_added, (self_.nodes.len - attribution_start) as u64); return result, error;
}
fn closeCovariantCertified(self_: Store&, root: Id, generalized: const u32[:], protected: const u32[:]) -> ClosedCovariant, Error {
    let attribution_start = self_.nodes.len;
    var entries: CovariantEntry[>..] = []; var protected_values: u32[>..] = []; var memo = CovariantMemo { entries, protected_values , ..}; var decisions: u32[>..] = [];
    let closed, error = closeCovariantDepth(self_, root, generalized, protected, decisions, true, memo, 0);
    saturatedAdd(self_.normalization.close_nodes_added, (self_.nodes.len - attribution_start) as u64);
    if error != Error.none { return default<ClosedCovariant>(), error; }
    let rows, error = saveList(self_, decisions); if error != Error.none { return default<ClosedCovariant>(), error; }
    return ClosedCovariant { closed, rows , ..}, Error.none;
}
recursive fn closeCovariantDepth(self_: Store&, root: Id, generalized: const u32[:], protected: const u32[:],
                                 decisions: u32[>..]&, record_decisions: bool, memo: CovariantMemo&, depth: i64) -> Id, Error {
    increment(self_.normalization.close_depth_entries); if self_.has_projections { let error = chargeProjection(self_); if error != Error.none { return 0, error; } }
    if depth >= 1024 { return 0, Error.type_limit; } if generalized.len == 0 { return root, Error.none; }
    if root <= never || closedHeight(self_, root) != 0 { return root, Error.none; }
    let root_tag = node(self_, root).tag;
    if root_tag == Tag.variable || root_tag == Tag.type_constructor || root_tag == Tag.bound || root_tag == Tag.rigid { return root, Error.none; }
    var any_unprotected = false;
    for g_id in generalized { if !has(protected, g_id) { any_unprotected = true; break; } }
    if !any_unprotected { return root, Error.none; }
    if self_.has_projections || self_.use_closed_graphs {
        for entry in memo.entries { if entry.root == root && entry.depth == depth && memo.protected_values[entry.protected.start..entry.protected.start + entry.protected.len] == protected { return entry.result, Error.none; } }
        if self_.has_projections || root_tag != Tag.function {
            let rows, error = freeRowVariables(self_, root); if error != Error.none { return 0, error; }
            var changes = false; for row_id in rows { if has(generalized, row_id) && !has(protected, row_id) { changes = true; break; } }
            if !changes { return root, Error.none; }
        }
    }
    let result, error = closeCovariantNode(self_, root, generalized, protected, decisions, record_decisions, memo, depth); if error != Error.none { return 0, error; }
    if (self_.has_projections || self_.use_closed_graphs) && memo.entries.len < 65536 {
        let span = List { memo.protected_values.len as u32, protected.len as u32 , ..}; memo.protected_values.append(protected); memo.entries.push(CovariantEntry { root, depth, span, result , ..});
    }
    return result, Error.none;
}
recursive fn closeCovariantNode(self_: Store&, root: Id, generalized: const u32[:], protected: const u32[:],
                                decisions: u32[>..]&, record_decisions: bool, memo: CovariantMemo&, depth: i64) -> Id, Error {
    if depth >= 1024 { return 0, Error.type_limit; } let value = node(self_, root);
    match value.tag {
        provider => {
            var effect_row = value.c; let tail = self_.effects.node(effect_row).tail;
            match tail { variable v => { if has(generalized, v.value) && !has(protected, v.value) {
                let token_rows, error = freeRowVariables(self_, value.a); if error != Error.none { return 0, error; }
                if !has(token_rows, v.value) {
                    if record_decisions && !has(decisions, v.value) { decisions.push(v.value); }
                    let next, error = self_.effects.rowWithList(self_.effects.node(effect_row).labels, effects::Tail.closed); if error != Error.none { return 0, effectError(error); } effect_row = next;
                }
            } }, _ => {}, }
            if effect_row == value.c { return root, Error.none; } return provider(self_, value.a, effect_row);
        },
        function => {
            var effect_row:u32=0;var nested:Id[:]=default<Id[:]>();var recurse_result=false;
            block {
                let parameter_free,pe=freeRowVariables(self_,value.a);if pe!=Error.none {return 0,pe;}
                let result_free,re=freeRowVariables(self_,value.b);if re!=Error.none {return 0,re;}
                effect_row=value.c;let tail=self_.effects.node(effect_row).tail;
                match tail {variable v=>{if has(generalized,v.value) && !has(protected,v.value) && !has(parameter_free,v.value) && !has(result_free,v.value) {
                    if record_decisions && !has(decisions,v.value) {decisions.push(v.value);}
                    let next,error=self_.effects.rowWithList(self_.effects.node(effect_row).labels,effects::Tail.closed);if error!=Error.none {return 0,effectError(error);}effect_row=next;
                }},_=>{},}
                var tail_var: u32 = none;
                match self_.effects.node(effect_row).tail {variable v=>{tail_var=v.value;},_=>{},}
                for r in result_free {
                    if has(generalized,r) && !has(protected,r) && !has(parameter_free,r) && r!=tail_var {
                        recurse_result=true; break;
                    }
                }
                if recurse_result {
                    var gathered:u32[>..]=[];gathered.append(protected);let union=unionInto(self_,gathered,parameter_free);if union!=Error.none {return 0,union;}
                    if tail_var!=none {let error=unionInto(self_,gathered,[tail_var]);if error!=Error.none {return 0,error;}}
                    nested=substitution_ids.alloc_slice(gathered.len);for id,index in gathered {nested[index]=id;}
                }
            }
            var result = value.b;
            if recurse_result {
                let next_res,error=closeCovariantDepth(self_,value.b,generalized,nested,decisions,record_decisions,memo,depth+1);
                if nested.len!=0 {substitution_ids.free_slice(nested);}if error!=Error.none {return 0,error;}
                result = next_res;
            }
            if result==value.b && effect_row==value.c {return root,Error.none;}return functionWithEffects(self_,value.a,result,effect_row);
        },
        product, record => {
            let protected_siblings,prepared=covariantSiblingRows(self_,value,protected,depth);if prepared!=Error.none {return 0,prepared;}
            var children: Id[:] = default<Id[:]>();
            var fields: Field[:] = default<Field[:]>();
            if value.tag == Tag.record { fields = substitution_fields.alloc_slice(value.b); }
            else { children = substitution_ids.alloc_slice(value.b); }
            let result, error = closeCovariantChildren(self_, root, value, generalized, protected_siblings, decisions,
                record_decisions, memo, depth, children, fields);
            if fields.len != 0 { substitution_fields.free_slice(fields); }
            if children.len != 0 { substitution_ids.free_slice(children); }
            if protected_siblings.len != 0 { substitution_ids.free_slice(protected_siblings); }
            return result, error;
        },
        usage => {
            let child, error = closeCovariantDepth(self_, value.a, generalized, protected, decisions, record_decisions, memo, depth + 1); if error != Error.none { return 0, error; }
            if child == value.a { return root, Error.none; } return usage(self_, child, value.b, value.c);
        },
        array, list, cursor => {
            let child, error = closeCovariantDepth(self_, value.a, generalized, protected, decisions, record_decisions, memo, depth + 1); if error != Error.none { return 0, error; }
            if child == value.a { return root, Error.none; } return sequence(self_, value.tag, child);
        },
        _ => { return root, Error.none; },
    }
}
// Use direct calls for both covariant walks. Capturing the child rewrite in
// a local function retains one native closure per product or record until exit.
// The caller owns the scratch slices and frees them even on a failed rewrite.
recursive fn closeCovariantChildren(self_: Store&, root: Id, value: Node,
    generalized: const u32[:], protected_siblings: const u32[:], decisions: u32[>..]&, record_decisions: bool,
    memo: CovariantMemo&, depth: i64, children: Id[:], fields: Field[:]) -> Id, Error {
    var changed = false;
    for i in value.b {
        var field = Field { 0, self_.extra.items[value.a + i], .. };
        if value.tag == Tag.record { field = recordField(self_, value, i); }
        let child, error = closeCovariantDepth(self_, field.ty, generalized, protected_siblings,
            decisions, record_decisions, memo, depth + 1);
        if error != Error.none { return 0, error; }
        changed = changed || child != field.ty;
        if value.tag == Tag.record { fields[i] = Field { field.name, child }; }
        else { children[i] = child; }
    }
    if !changed { return root, Error.none; }
    if value.tag == Tag.record { return record(self_, fields); }
    return product(self_, children);
}
// The recursive closing frame retains a fixed snapshot of protected row IDs.
fn covariantSiblingRows(self_:Store&,value:Node,protected:const u32[:],depth:i64)->Id[:],Error {
    var gathered:u32[>..]=[];gathered.append(protected);
    for i in value.b {var child=self_.extra.items[value.a+i];if value.tag==Tag.record {child=recordField(self_,value,i).ty;}let error=covariantInputs(self_,child,gathered,depth+1);if error!=Error.none {return default<Id[:]>(),error;}}
    let snapshot=substitution_ids.alloc_slice(gathered.len);for id,index in gathered {snapshot[index]=id;}return snapshot,Error.none;
}
fn covariantInputs(self_: Store&, root: Id, out: u32[>..]&, depth: i64) -> Error { var seen = dictionary<CovariantInput, bool> {}; return covariantInputsSeen(self_, root, out, depth, seen); }
recursive fn covariantInputsSeen(self_: Store&, root: Id, out: u32[>..]&, depth: i64, seen: dictionary<CovariantInput, bool>&) -> Error {
    if self_.has_projections { let error = chargeProjection(self_); if error != Error.none { return error; } }
    if depth >= 1024 { return Error.type_limit; }
    if self_.has_projections || self_.use_closed_graphs { let key = CovariantInput { root, depth , ..}; if ::contains(seen,key) { return Error.none; } ::insert(seen,key, true); }
    let value = node(self_, root);
    match value.tag {
        function => {block {let free,error=freeRowVariables(self_,value.a);if error!=Error.none {return error;}let added=unionInto(self_,out,free);if added!=Error.none {return added;}}return covariantInputsSeen(self_,value.b,out,depth+1,seen);},
        nominal, state_provider => { let free, error = freeRowVariables(self_, root); if error != Error.none { return error; } return unionInto(self_, out, free); },
        provider => { let free, error = freeRowVariables(self_, value.a); if error != Error.none { return error; } return unionInto(self_, out, free); },
        product, record => { for i in value.b { var child = self_.extra.items[value.a + i]; if value.tag == Tag.record { child = recordField(self_, value, i).ty; } let error = covariantInputsSeen(self_, child, out, depth + 1, seen); if error != Error.none { return error; } } },
        usage, array, list, cursor => { return covariantInputsSeen(self_, value.a, out, depth + 1, seen); }, _ => {},
    }
    return Error.none;
}
fn isCovariantContainer(tag: Tag) -> bool {
    match tag {
        function, provider, product, record, usage, array, list, cursor => { return true; },
        _ => { return false; },
    }
}
fn openFunctionEffect(self_: Store&, effect_row: effects::Id) -> effects::Id, Error {
    let existing = self_.effects.node(effect_row);
    if existing.tail != effects::Tail.closed { return effect_row, Error.none; }
    let opened, oe = freshEffects(self_); if oe != Error.none { return 0, oe; }
    if existing.labels.len == 0 { return opened, Error.none; }
    let next, error = self_.effects.rowWithList(existing.labels, self_.effects.node(opened).tail);
    if error != Error.none { return 0, effectError(error); }
    return next, Error.none;
}
fn openCovariant(self_: Store&, root: Id) -> Id, Error {
    var chain: Id[16] = [0; 16];
    var cur = root;
    var cur_node = node(self_, cur);
    var count: i64 = 0;
    while cur_node.tag == Tag.function && count < 16 {
        chain[count] = cur;
        count += 1;
        cur = cur_node.b;
        cur_node = node(self_, cur);
    }
    if !isCovariantContainer(cur_node.tag) {
        // A chain ending at a leaf visits each node once. With projections,
        // charge each descent, including the leaf, before opening any rows.
        increment(self_.normalization.open_depth_entries);
        if self_.has_projections {
            for i in 0..(count+1) {
                if i != 0 { increment(self_.normalization.open_depth_entries); }
                let error = chargeProjection(self_); if error != Error.none { return 0, error; }
            }
        }
        if count == 0 { return root, Error.none; }
        let before = self_.nodes.len;
        var rebuilt = cur;
        var idx = count;
        while idx > 0 {
            idx -= 1;
            let fn_id = chain[idx];
            let fn_node = node(self_, fn_id);
            let effect_row, oe = openFunctionEffect(self_, fn_node.c);
            if oe != Error.none { return 0, oe; }
            if rebuilt == fn_node.b && effect_row == fn_node.c {
                rebuilt = fn_id;
            } else {
                let made, me = functionWithEffects(self_, fn_node.a, rebuilt, effect_row);
                if me != Error.none { return 0, me; }
                rebuilt = made;
            }
        }
        if self_.nodes.len > before { saturatedAdd(self_.normalization.open_nodes_added, (self_.nodes.len - before) as u64); }
        return rebuilt, Error.none;
    }
    let attribution_start = self_.nodes.len; var memo = dictionary<CovariantInput, Id> {}; let result, error = openCovariantDepth(self_, root, memo, 0);
    saturatedAdd(self_.normalization.open_nodes_added, (self_.nodes.len - attribution_start) as u64); return result, error;
}
recursive fn openCovariantDepth(self_: Store&, root: Id, memo: dictionary<CovariantInput, Id>&, depth: i64) -> Id, Error {
    increment(self_.normalization.open_depth_entries);
    if !self_.has_projections { if depth >= 1024 { return 0, Error.type_limit; } match node(self_, root).tag { function, provider, product, record, usage, array, list, cursor => {}, _ => { return root, Error.none; }, } }
    var query = CovariantInput { root, depth , ..}; if self_.has_projections { query.depth = 0; }
    block { let known = ::get(memo,query); if known { return known, Error.none; } }
    let result, error = openCovariantNode(self_, root, memo, depth); if error != Error.none { return 0, error; }
    if (self_.has_projections || result == root) && memo.count < 65536 { ::insert(memo,query, result); } return result, Error.none;
}
recursive fn openCovariantNode(self_: Store&, root: Id, memo: dictionary<CovariantInput, Id>&, depth: i64) -> Id, Error {
    if self_.has_projections { let error = chargeProjection(self_); if error != Error.none { return 0, error; } } if depth >= 1024 { return 0, Error.type_limit; }
    let value = node(self_, root);
    match value.tag {
        provider => {
            let effect_row, oe = openFunctionEffect(self_, value.c); if oe != Error.none { return 0, oe; }
            if effect_row == value.c { return root, Error.none; } return provider(self_, value.a, effect_row);
        },
        function => {
            let result, re = openCovariantDepth(self_, value.b, memo, depth + 1); if re != Error.none { return 0, re; }
            let effect_row, oe = openFunctionEffect(self_, value.c); if oe != Error.none { return 0, oe; }
            if result == value.b && effect_row == value.c { return root, Error.none; } return functionWithEffects(self_, value.a, result, effect_row);
        },
        product, record => {
            var children: Id[:] = default<Id[:]>();
            var fields: Field[:] = default<Field[:]>();
            if value.tag == Tag.record { fields = substitution_fields.alloc_slice(value.b); }
            else { children = substitution_ids.alloc_slice(value.b); }
            let result, error = openCovariantChildren(self_, root, value, memo, depth, children, fields);
            if fields.len != 0 { substitution_fields.free_slice(fields); }
            if children.len != 0 { substitution_ids.free_slice(children); }
            return result, error;
        },
        usage => {
            if value.b == ast::usagekind_cleanup || value.b == ast::usagekind_concurrent { return root, Error.none; }
            let child, error = openCovariantDepth(self_, value.a, memo, depth + 1); if error != Error.none { return 0, error; }
            if child == value.a { return root, Error.none; } return usage(self_, child, value.b, value.c);
        },
        array, list, cursor => {
            let child, error = openCovariantDepth(self_, value.a, memo, depth + 1); if error != Error.none { return 0, error; }
            if child == value.a { return root, Error.none; } return sequence(self_, value.tag, child);
        },
        _ => { return root, Error.none; },
    }
}
recursive fn openCovariantChildren(self_: Store&, root: Id, value: Node,
    memo: dictionary<CovariantInput, Id>&, depth: i64, children: Id[:], fields: Field[:]) -> Id, Error {
    var changed = false;
    for i in value.b {
        var field = Field { 0, self_.extra.items[value.a + i], .. };
        if value.tag == Tag.record { field = recordField(self_, value, i); }
        let child, error = openCovariantDepth(self_, field.ty, memo, depth + 1);
        if error != Error.none { return 0, error; }
        changed = changed || child != field.ty;
        if value.tag == Tag.record { fields[i] = Field { field.name, child }; }
        else { children[i] = child; }
    }
    if !changed { return root, Error.none; }
    if value.tag == Tag.record { return record(self_, fields); }
    return product(self_, children);
}

fn squid_structural::equal(left: types::Tag, right: types::Tag) -> bool { return left == right; }
fn squid_check_types::squidStructuralHash<S>(value: types::Tag,sink: S&) { squid_structural::hash(sink, types::tagCode(value) as! u8); }

fn squid_structural::equal(left: types::Operator, right: types::Operator) -> bool { return left == right; }
fn squid_check_types::squidStructuralHash<S>(value: types::Operator,sink: S&) { squid_structural::hash(sink, types::operatorCode(value) as! u8); }

fn squid_structural::equal(left: types::ObligationKind, right: types::ObligationKind) -> bool { return left == right; }
fn squid_check_types::squidStructuralHash<S>(value: types::ObligationKind,sink: S&) { squid_structural::hash(sink, types::obligationKindCode(value) as! u8); }
fn usageKindFromCode(code: u32) -> UsageKind, bool { if code > 8 { return 0, false; } return code, true; }





struct ScalarDefaults {
owner_id:u64=default<u64>(),
use_closed_rows:bool=true,
closed_rows:ClosedRow[4]=[ClosedRow {..}; 4],
use_operation_rows:bool=true,
operation_rows:OperationRow[64]=[OperationRow {..}; 64],
has_usage_types:bool=false,
has_rank_types:bool=false,
next_rigid_scope:u32=1,
use_closed_graphs:bool=false,
has_proof_kinds:bool=false,
has_projections:bool=false,
has_tuple_fields:bool=false,
projection_limit:i64=1000000,
projection_steps:i64=0,
resolution_depth_limit:i64=1024,
projection_exhausted:bool=false,
projection_resolution_types:u64=0,
projection_resolution_rows:u64=0,
projection_resolution_limit:i64=0,
closed_generation:u16=1,
closed_effect_physical_epoch:u64=0,
mutation_epoch:u64=0,
occurs_steps:u64=0,
normalization:squid_work_counters::Normalization=squid_work_counters::Normalization {..},
resolution_steps:u64=0,
occurs_generation:u32=0,
use_resolution_cache:bool=true,
use_composite_cache:bool=true,
composite_min_growth:i64=4,
use_operation_shapes:bool=true,
operation_shape_generation:u16=0,
operation_shape_enabled:bool=false,
}
var inactive_scalars=ScalarDefaults{..};
struct OwnerState {generation:u64=0,live:bool=false,canonical:Store=Store{..},
nodes:Table_nodes=Table_nodes{..},
extra:Table_extra=Table_extra{..},
variables:Table_variables=Table_variables{..},
versions:Table_versions=Table_versions{..},
operations:Table_operations=Table_operations{..},
operation_links:Table_operation_links=Table_operation_links{..},
occurs_seen:Table_occurs_seen=Table_occurs_seen{..},
closed_row_index:Table_closed_row_index=Table_closed_row_index{..},
closed_operation_index:Table_closed_operation_index=Table_closed_operation_index{..},
variable_views:Map_variable_views=Map_variable_views{..},
associated_equations:Map_associated_equations=Map_associated_equations{..},
projection_resolutions:Map_projection_resolutions=Map_projection_resolutions{..},
operation_chains:Map_operation_chains=Map_operation_chains{..},
effects:effects::Store=effects::Store{..},
resolved:squid_reuse_epoch_resolution_cache::Cache=squid_reuse_epoch_resolution_cache::Cache{..},
composites:squid_reuse_composite_resolution_cache::Cache=squid_reuse_composite_resolution_cache::Cache{..},
owner_id:u64=default<u64>(),
use_closed_rows:bool=true,
closed_rows:ClosedRow[4]=[ClosedRow {..}; 4],
use_operation_rows:bool=true,
operation_rows:OperationRow[64]=[OperationRow {..}; 64],
has_usage_types:bool=false,
has_rank_types:bool=false,
next_rigid_scope:u32=1,
use_closed_graphs:bool=false,
has_proof_kinds:bool=false,
has_projections:bool=false,
has_tuple_fields:bool=false,
projection_limit:i64=1000000,
projection_steps:i64=0,
resolution_depth_limit:i64=1024,
projection_exhausted:bool=false,
projection_resolution_types:u64=0,
projection_resolution_rows:u64=0,
projection_resolution_limit:i64=0,
closed_generation:u16=1,
closed_effect_physical_epoch:u64=0,
mutation_epoch:u64=0,
occurs_steps:u64=0,
normalization:squid_work_counters::Normalization=squid_work_counters::Normalization {..},
resolution_steps:u64=0,
occurs_generation:u32=0,
use_resolution_cache:bool=true,
use_composite_cache:bool=true,
composite_min_growth:i64=4,
use_operation_shapes:bool=true,
operation_shape_generation:u16=0,
operation_shape_enabled:bool=false,
}
var inactive_nodes=Table_nodes{..};
var inactive_extra=Table_extra{..};
var inactive_variables=Table_variables{..};
var inactive_versions=Table_versions{..};
var inactive_operations=Table_operations{..};
var inactive_operation_links=Table_operation_links{..};
var inactive_occurs_seen=Table_occurs_seen{..};
var inactive_closed_row_index=Table_closed_row_index{..};
var inactive_closed_operation_index=Table_closed_operation_index{..};
var inactive_variable_views=Map_variable_views{..};
var inactive_associated_equations=Map_associated_equations{..};
var inactive_projection_resolutions=Map_projection_resolutions{..};
var inactive_operation_chains=Map_operation_chains{..};
var inactive_effects=effects::Store{..};
var inactive_resolved=squid_reuse_epoch_resolution_cache::Cache{..};
var inactive_composites=squid_reuse_composite_resolution_cache::Cache{..};































reusable var owner_states:OwnerState[>..]=[];
var next_owner_generation:u64=1;

struct Table_nodes {storage:Node[:]=default<Node[:]>(),items:Node[:]=default<Node[:]>(),len:i64=0,failure:Error=Error.none}
reusable[] var pool_Table_nodes:Node[>..];
fn ensure(self_:Table_nodes&,minimum:i64)->Error { return buffers::ensureChecked(self_, minimum, pool_Table_nodes); }
fn push(self_:Table_nodes&,value:Node) { buffers::pushChecked(self_, value, pool_Table_nodes); }
fn append(self_:Table_nodes&,values:const Node[:]) { buffers::appendChecked(self_, values, pool_Table_nodes); }
fn resize(self_:Table_nodes&,length:i64) {buffers::resize(self_,length);self_.len=length;}
fn resize(self_:Table_nodes&,length:i64,value:Node) { buffers::resizeFill(self_, length, value); }
fn pop(self_:Table_nodes&)->Node {assert(self_.len!=0);let value=self_.items[self_.len-1];self_.resize(self_.len-1);return value;}
fn pop_n(self_:Table_nodes&,count:i64) {assert(count>=0 && count<=self_.len);self_.resize(self_.len-count);}
fn clear(self_:Table_nodes&) {self_.items=self_.storage[..0];self_.len=0;self_.failure=Error.none;}
fn deinit(self_:Table_nodes&) {buffers::deinit(self_,pool_Table_nodes);self_.len=0;self_.failure=Error.none;}
fn index_of(self_:const Table_nodes&,value:const Node&)->i64 {return self_.items.index_of(value);}
fn restore(self_:Table_nodes&,values:const Node[:])->Error {self_.clear();self_.append(values);return self_.failure;}

struct Table_extra {storage:Id[:]=default<Id[:]>(),items:Id[:]=default<Id[:]>(),len:i64=0,failure:Error=Error.none}
reusable[] var pool_Table_extra:Id[>..];
fn ensure(self_:Table_extra&,minimum:i64)->Error { return buffers::ensureChecked(self_, minimum, pool_Table_extra); }
fn push(self_:Table_extra&,value:Id) { buffers::pushChecked(self_, value, pool_Table_extra); }
fn append(self_:Table_extra&,values:const Id[:]) { buffers::appendChecked(self_, values, pool_Table_extra); }
fn resize(self_:Table_extra&,length:i64) {buffers::resize(self_,length);self_.len=length;}
fn resize(self_:Table_extra&,length:i64,value:Id) { buffers::resizeFill(self_, length, value); }
fn pop(self_:Table_extra&)->Id {assert(self_.len!=0);let value=self_.items[self_.len-1];self_.resize(self_.len-1);return value;}
fn pop_n(self_:Table_extra&,count:i64) {assert(count>=0 && count<=self_.len);self_.resize(self_.len-count);}
fn clear(self_:Table_extra&) {self_.items=self_.storage[..0];self_.len=0;self_.failure=Error.none;}
fn deinit(self_:Table_extra&) {buffers::deinit(self_,pool_Table_extra);self_.len=0;self_.failure=Error.none;}
fn index_of(self_:const Table_extra&,value:const Id&)->i64 {return self_.items.index_of(value);}
fn restore(self_:Table_extra&,values:const Id[:])->Error {self_.clear();self_.append(values);return self_.failure;}

struct Table_variables {storage:Variable[:]=default<Variable[:]>(),items:Variable[:]=default<Variable[:]>(),len:i64=0,failure:Error=Error.none}
reusable[] var pool_Table_variables:Variable[>..];
fn ensure(self_:Table_variables&,minimum:i64)->Error { return buffers::ensureChecked(self_, minimum, pool_Table_variables); }
fn push(self_:Table_variables&,value:Variable) { buffers::pushChecked(self_, value, pool_Table_variables); }
fn append(self_:Table_variables&,values:const Variable[:]) { buffers::appendChecked(self_, values, pool_Table_variables); }
fn resize(self_:Table_variables&,length:i64) {buffers::resize(self_,length);self_.len=length;}
fn resize(self_:Table_variables&,length:i64,value:Variable) { buffers::resizeFill(self_, length, value); }
fn pop(self_:Table_variables&)->Variable {assert(self_.len!=0);let value=self_.items[self_.len-1];self_.resize(self_.len-1);return value;}
fn pop_n(self_:Table_variables&,count:i64) {assert(count>=0 && count<=self_.len);self_.resize(self_.len-count);}
fn clear(self_:Table_variables&) {self_.items=self_.storage[..0];self_.len=0;self_.failure=Error.none;}
fn deinit(self_:Table_variables&) {buffers::deinit(self_,pool_Table_variables);self_.len=0;self_.failure=Error.none;}
fn index_of(self_:const Table_variables&,value:const Variable&)->i64 {return self_.items.index_of(value);}
fn restore(self_:Table_variables&,values:const Variable[:])->Error {self_.clear();self_.append(values);return self_.failure;}

struct Table_versions {storage:Version[:]=default<Version[:]>(),items:Version[:]=default<Version[:]>(),len:i64=0,failure:Error=Error.none}
reusable[] var pool_Table_versions:Version[>..];
fn ensure(self_:Table_versions&,minimum:i64)->Error { return buffers::ensureChecked(self_, minimum, pool_Table_versions); }
fn push(self_:Table_versions&,value:Version) { buffers::pushChecked(self_, value, pool_Table_versions); }
fn append(self_:Table_versions&,values:const Version[:]) { buffers::appendChecked(self_, values, pool_Table_versions); }
fn resize(self_:Table_versions&,length:i64) {buffers::resize(self_,length);self_.len=length;}
fn resize(self_:Table_versions&,length:i64,value:Version) { buffers::resizeFill(self_, length, value); }
fn pop(self_:Table_versions&)->Version {assert(self_.len!=0);let value=self_.items[self_.len-1];self_.resize(self_.len-1);return value;}
fn pop_n(self_:Table_versions&,count:i64) {assert(count>=0 && count<=self_.len);self_.resize(self_.len-count);}
fn clear(self_:Table_versions&) {self_.items=self_.storage[..0];self_.len=0;self_.failure=Error.none;}
fn deinit(self_:Table_versions&) {buffers::deinit(self_,pool_Table_versions);self_.len=0;self_.failure=Error.none;}
fn index_of(self_:const Table_versions&,value:const Version&)->i64 {return self_.items.index_of(value);}
fn restore(self_:Table_versions&,values:const Version[:])->Error {self_.clear();self_.append(values);return self_.failure;}

struct Table_operations {storage:Operation[:]=default<Operation[:]>(),items:Operation[:]=default<Operation[:]>(),len:i64=0,failure:Error=Error.none}
reusable[] var pool_Table_operations:Operation[>..];
fn ensure(self_:Table_operations&,minimum:i64)->Error { return buffers::ensureChecked(self_, minimum, pool_Table_operations); }
fn push(self_:Table_operations&,value:Operation) { buffers::pushChecked(self_, value, pool_Table_operations); }
fn append(self_:Table_operations&,values:const Operation[:]) { buffers::appendChecked(self_, values, pool_Table_operations); }
fn resize(self_:Table_operations&,length:i64) {buffers::resize(self_,length);self_.len=length;}
fn resize(self_:Table_operations&,length:i64,value:Operation) { buffers::resizeFill(self_, length, value); }
fn pop(self_:Table_operations&)->Operation {assert(self_.len!=0);let value=self_.items[self_.len-1];self_.resize(self_.len-1);return value;}
fn pop_n(self_:Table_operations&,count:i64) {assert(count>=0 && count<=self_.len);self_.resize(self_.len-count);}
fn clear(self_:Table_operations&) {self_.items=self_.storage[..0];self_.len=0;self_.failure=Error.none;}
fn deinit(self_:Table_operations&) {buffers::deinit(self_,pool_Table_operations);self_.len=0;self_.failure=Error.none;}
fn index_of(self_:const Table_operations&,value:const Operation&)->i64 {return self_.items.index_of(value);}
fn restore(self_:Table_operations&,values:const Operation[:])->Error {self_.clear();self_.append(values);return self_.failure;}

struct Table_operation_links {storage:OperationLink[:]=default<OperationLink[:]>(),items:OperationLink[:]=default<OperationLink[:]>(),len:i64=0,failure:Error=Error.none}
reusable[] var pool_Table_operation_links:OperationLink[>..];
fn ensure(self_:Table_operation_links&,minimum:i64)->Error { return buffers::ensureChecked(self_, minimum, pool_Table_operation_links); }
fn push(self_:Table_operation_links&,value:OperationLink) { buffers::pushChecked(self_, value, pool_Table_operation_links); }
fn append(self_:Table_operation_links&,values:const OperationLink[:]) { buffers::appendChecked(self_, values, pool_Table_operation_links); }
fn resize(self_:Table_operation_links&,length:i64) {buffers::resize(self_,length);self_.len=length;}
fn resize(self_:Table_operation_links&,length:i64,value:OperationLink) { buffers::resizeFill(self_, length, value); }
fn pop(self_:Table_operation_links&)->OperationLink {assert(self_.len!=0);let value=self_.items[self_.len-1];self_.resize(self_.len-1);return value;}
fn pop_n(self_:Table_operation_links&,count:i64) {assert(count>=0 && count<=self_.len);self_.resize(self_.len-count);}
fn clear(self_:Table_operation_links&) {self_.items=self_.storage[..0];self_.len=0;self_.failure=Error.none;}
fn deinit(self_:Table_operation_links&) {buffers::deinit(self_,pool_Table_operation_links);self_.len=0;self_.failure=Error.none;}
fn index_of(self_:const Table_operation_links&,value:const OperationLink&)->i64 {return self_.items.index_of(value);}
fn restore(self_:Table_operation_links&,values:const OperationLink[:])->Error {self_.clear();self_.append(values);return self_.failure;}

struct Table_occurs_seen {storage:u32[:]=default<u32[:]>(),items:u32[:]=default<u32[:]>(),len:i64=0,failure:Error=Error.none}
reusable[] var pool_Table_occurs_seen:u32[>..];
fn ensure(self_:Table_occurs_seen&,minimum:i64)->Error { return buffers::ensureChecked(self_, minimum, pool_Table_occurs_seen); }
fn push(self_:Table_occurs_seen&,value:u32) { buffers::pushChecked(self_, value, pool_Table_occurs_seen); }
fn append(self_:Table_occurs_seen&,values:const u32[:]) { buffers::appendChecked(self_, values, pool_Table_occurs_seen); }
fn resize(self_:Table_occurs_seen&,length:i64) {buffers::resize(self_,length);self_.len=length;}
fn resize(self_:Table_occurs_seen&,length:i64,value:u32) { buffers::resizeFill(self_, length, value); }
fn pop(self_:Table_occurs_seen&)->u32 {assert(self_.len!=0);let value=self_.items[self_.len-1];self_.resize(self_.len-1);return value;}
fn pop_n(self_:Table_occurs_seen&,count:i64) {assert(count>=0 && count<=self_.len);self_.resize(self_.len-count);}
fn clear(self_:Table_occurs_seen&) {self_.items=self_.storage[..0];self_.len=0;self_.failure=Error.none;}
fn deinit(self_:Table_occurs_seen&) {buffers::deinit(self_,pool_Table_occurs_seen);self_.len=0;self_.failure=Error.none;}
fn index_of(self_:const Table_occurs_seen&,value:const u32&)->i64 {return self_.items.index_of(value);}
fn restore(self_:Table_occurs_seen&,values:const u32[:])->Error {self_.clear();self_.append(values);return self_.failure;}

struct Table_closed_row_index {storage:RowCertificate[:]=default<RowCertificate[:]>(),items:RowCertificate[:]=default<RowCertificate[:]>(),len:i64=0,failure:Error=Error.none}
reusable[] var pool_Table_closed_row_index:RowCertificate[>..];
fn ensure(self_:Table_closed_row_index&,minimum:i64)->Error { return buffers::ensureChecked(self_, minimum, pool_Table_closed_row_index); }
fn push(self_:Table_closed_row_index&,value:RowCertificate) { buffers::pushChecked(self_, value, pool_Table_closed_row_index); }
fn append(self_:Table_closed_row_index&,values:const RowCertificate[:]) { buffers::appendChecked(self_, values, pool_Table_closed_row_index); }
fn resize(self_:Table_closed_row_index&,length:i64) {buffers::resize(self_,length);self_.len=length;}
fn resize(self_:Table_closed_row_index&,length:i64,value:RowCertificate) { buffers::resizeFill(self_, length, value); }
fn pop(self_:Table_closed_row_index&)->RowCertificate {assert(self_.len!=0);let value=self_.items[self_.len-1];self_.resize(self_.len-1);return value;}
fn pop_n(self_:Table_closed_row_index&,count:i64) {assert(count>=0 && count<=self_.len);self_.resize(self_.len-count);}
fn clear(self_:Table_closed_row_index&) {self_.items=self_.storage[..0];self_.len=0;self_.failure=Error.none;}
fn deinit(self_:Table_closed_row_index&) {buffers::deinit(self_,pool_Table_closed_row_index);self_.len=0;self_.failure=Error.none;}
fn index_of(self_:const Table_closed_row_index&,value:const RowCertificate&)->i64 {return self_.items.index_of(value);}
fn restore(self_:Table_closed_row_index&,values:const RowCertificate[:])->Error {self_.clear();self_.append(values);return self_.failure;}

struct Table_closed_operation_index {storage:RowCertificate[:]=default<RowCertificate[:]>(),items:RowCertificate[:]=default<RowCertificate[:]>(),len:i64=0,failure:Error=Error.none}
reusable[] var pool_Table_closed_operation_index:RowCertificate[>..];
fn ensure(self_:Table_closed_operation_index&,minimum:i64)->Error { return buffers::ensureChecked(self_, minimum, pool_Table_closed_operation_index); }
fn push(self_:Table_closed_operation_index&,value:RowCertificate) { buffers::pushChecked(self_, value, pool_Table_closed_operation_index); }
fn append(self_:Table_closed_operation_index&,values:const RowCertificate[:]) { buffers::appendChecked(self_, values, pool_Table_closed_operation_index); }
fn resize(self_:Table_closed_operation_index&,length:i64) {buffers::resize(self_,length);self_.len=length;}
fn resize(self_:Table_closed_operation_index&,length:i64,value:RowCertificate) { buffers::resizeFill(self_, length, value); }
fn pop(self_:Table_closed_operation_index&)->RowCertificate {assert(self_.len!=0);let value=self_.items[self_.len-1];self_.resize(self_.len-1);return value;}
fn pop_n(self_:Table_closed_operation_index&,count:i64) {assert(count>=0 && count<=self_.len);self_.resize(self_.len-count);}
fn clear(self_:Table_closed_operation_index&) {self_.items=self_.storage[..0];self_.len=0;self_.failure=Error.none;}
fn deinit(self_:Table_closed_operation_index&) {buffers::deinit(self_,pool_Table_closed_operation_index);self_.len=0;self_.failure=Error.none;}
fn index_of(self_:const Table_closed_operation_index&,value:const RowCertificate&)->i64 {return self_.items.index_of(value);}
fn restore(self_:Table_closed_operation_index&,values:const RowCertificate[:])->Error {self_.clear();self_.append(values);return self_.failure;}
inline fn fastHashU64(key: u64) -> u64 {
    let p = key * 0x9e3779b97f4a7c15;
    return p ^ (p >> 32);
}
inline fn fastHashU32(key: u32) -> u64 {
    let p = (key as u64) * 0x9e3779b97f4a7c15;
    return p ^ (p >> 32);
}
inline fn fastHashProj(key: ProjectionResolution) -> u64 {
    let a = ((key.root as u64) << 32) | (key.at as u64);
    let b = (a ^ ((key.depth as u64) * 0x9e3779b97f4a7c15)) * 0xbf58476d1ce4e5b9;
    return b ^ (b >> 31);
}
struct Map_variable_views { count: i64 = 0, failure:Error=Error.none, slots: dictionary_slot<u64,Id>[:] = default<dictionary_slot<u64,Id>[:]>() }
fn probe(map: const Map_variable_views&,key: u64) -> i64 {
    if map.count == 0 { return -1; }
    let hash = fastHashU64(key); let tag = (hash as! u32) | 2147483648; let mask = map.slots.len - 1; var index = (hash & (mask as u64)) as i64;
    loop { let present = map.slots[index].tag; if present == tag && map.slots[index].key == key { return index; } if present == 0 { return -1; } index = (index + 1) & mask; }
}
fn get(map: const Map_variable_views&,key: u64) -> Id? { let index = probe(map,key); if index < 0 { return null; } return map.slots[index].val; }
fn contains(map: const Map_variable_views&,key: u64) -> bool { return probe(map,key) >= 0; }
fn release(slots: dictionary_slot<u64,Id>[:]) { if slots.len != 0 { pool_Map_variable_views.free_slice(slots); } }
fn grow(map: Map_variable_views&,capacity: i64) {
    if map.failure != Error.none { return; } if capacity < 8 || capacity > 0x1fffffffffffffff { map.failure = Error.out_of_memory; return; }
    let replacement = pool_Map_variable_views.alloc_slice(capacity); for &slot in replacement { slot.tag = 0; }
    for slot in map.slots { if slot.tag != 0 { var index = (fastHashU64(slot.key) & ((capacity - 1) as u64)) as i64; while replacement[index].tag != 0 { index = (index + 1) & (capacity - 1); } replacement[index] = slot; } }
    release(map.slots); map.slots = replacement;
}
fn insert(map: Map_variable_views&,key: u64,value: Id) -> bool {
    if map.failure != Error.none { return false; } if map.count > 0x1ffffffffffffffe || map.slots.len > 0x1fffffffffffffff { map.failure = Error.out_of_memory; return false; }
    if map.slots.len == 0 { grow(map,8); } else if (map.count + 1) * 3 > map.slots.len * 2 { grow(map,map.slots.len * 2); }
    if map.failure != Error.none { return false; }
    let hash = fastHashU64(key); let tag = (hash as! u32) | 2147483648; let mask = map.slots.len - 1; var index = (hash & (mask as u64)) as i64;
    loop { let present = map.slots[index].tag; if present == 0 { map.slots[index] = dictionary_slot<u64,Id> { key,value,tag }; map.count++; return true; } if present == tag && map.slots[index].key == key { map.slots[index].val = value; return false; } index = (index + 1) & mask; }
}
fn remove(map: Map_variable_views&,key: u64) -> bool {
    var hole = probe(map,key); if hole < 0 { return false; } let mask = map.slots.len - 1; var index = hole;
    loop { index = (index + 1) & mask; let tag = map.slots[index].tag; if tag == 0 { break; } let home = (fastHashU64(map.slots[index].key) & (mask as u64)) as i64; if ((index - home) & mask) >= ((index - hole) & mask) { map.slots[hole] = map.slots[index]; hole = index; } }
    map.slots[hole].tag = 0; map.count--; return true;
}
fn clear(map: Map_variable_views&) { for &slot in map.slots { slot.tag = 0; } map.count = 0; }
fn deinit(map: Map_variable_views&) { release(map.slots); map.slots = default<dictionary_slot<u64,Id>[:]>(); map.count = 0;map.failure=Error.none; }
fn clone(map: const Map_variable_views&) -> Map_variable_views { var copy = Map_variable_views {..}; if map.slots.len != 0 { let slots = pool_Map_variable_views.alloc_slice(map.slots.len); for slot,index in map.slots { slots[index] = slot; } copy.slots = slots; copy.count = map.count; } return copy; }
fn each<F>(map: Map_variable_views&) { for &slot in map.slots { if slot.tag != 0 { F(slot.key,&slot.val); } } }

reusable[] var pool_Map_variable_views:dictionary_slot<u64,Id>[>..];
fn restore(map:Map_variable_views&,slots:const dictionary_slot<u64,Id>[:],count:i64)->Error {map.deinit();if slots.len==0 {if count!=0 {return Error.invalid_artifact;}return Error.none;}let run=pool_Map_variable_views.alloc_slice(slots.len);for slot,index in slots {run[index]=slot;}map.slots=run;map.count=count;return Error.none;}
struct Map_associated_equations { count: i64 = 0, failure:Error=Error.none, slots: dictionary_slot<Id,Id>[:] = default<dictionary_slot<Id,Id>[:]>() }
inline fn probe(map: const Map_associated_equations&,key: Id) -> i64 {
    if map.count == 0 { return -1; }
    let hash = fastHashU32(key); let tag = (hash as! u32) | 2147483648; let mask = map.slots.len - 1; var index = (hash & (mask as u64)) as i64;
    loop { let present = map.slots[index].tag; if present == tag && map.slots[index].key == key { return index; } if present == 0 { return -1; } index = (index + 1) & mask; }
}
inline fn get(map: const Map_associated_equations&,key: Id) -> Id? { let index = probe(map,key); if index < 0 { return null; } return map.slots[index].val; }
fn contains(map: const Map_associated_equations&,key: Id) -> bool { return probe(map,key) >= 0; }
fn release(slots: dictionary_slot<Id,Id>[:]) { if slots.len != 0 { pool_Map_associated_equations.free_slice(slots); } }
fn grow(map: Map_associated_equations&,capacity: i64) {
    if map.failure != Error.none { return; } if capacity < 8 || capacity > 0x1fffffffffffffff { map.failure = Error.out_of_memory; return; }
    let replacement = pool_Map_associated_equations.alloc_slice(capacity); for &slot in replacement { slot.tag = 0; }
    for slot in map.slots { if slot.tag != 0 { var index = (fastHashU32(slot.key) & ((capacity - 1) as u64)) as i64; while replacement[index].tag != 0 { index = (index + 1) & (capacity - 1); } replacement[index] = slot; } }
    release(map.slots); map.slots = replacement;
}
fn insert(map: Map_associated_equations&,key: Id,value: Id) -> bool {
    if map.failure != Error.none { return false; } if map.count > 0x1ffffffffffffffe || map.slots.len > 0x1fffffffffffffff { map.failure = Error.out_of_memory; return false; }
    if map.slots.len == 0 { grow(map,8); } else if (map.count + 1) * 3 > map.slots.len * 2 { grow(map,map.slots.len * 2); }
    if map.failure != Error.none { return false; }
    let hash = fastHashU32(key); let tag = (hash as! u32) | 2147483648; let mask = map.slots.len - 1; var index = (hash & (mask as u64)) as i64;
    loop { let present = map.slots[index].tag; if present == 0 { map.slots[index] = dictionary_slot<Id,Id> { key,value,tag }; map.count++; return true; } if present == tag && map.slots[index].key == key { map.slots[index].val = value; return false; } index = (index + 1) & mask; }
}
fn remove(map: Map_associated_equations&,key: Id) -> bool {
    var hole = probe(map,key); if hole < 0 { return false; } let mask = map.slots.len - 1; var index = hole;
    loop { index = (index + 1) & mask; let tag = map.slots[index].tag; if tag == 0 { break; } let home = (fastHashU32(map.slots[index].key) & (mask as u64)) as i64; if ((index - home) & mask) >= ((index - hole) & mask) { map.slots[hole] = map.slots[index]; hole = index; } }
    map.slots[hole].tag = 0; map.count--; return true;
}
fn clear(map: Map_associated_equations&) { for &slot in map.slots { slot.tag = 0; } map.count = 0; }
fn deinit(map: Map_associated_equations&) { release(map.slots); map.slots=default<dictionary_slot<Id,Id>[:]>(); map.count = 0;map.failure=Error.none; }
fn clone(map: const Map_associated_equations&) -> Map_associated_equations { var copy = Map_associated_equations {..}; if map.slots.len != 0 { let slots = pool_Map_associated_equations.alloc_slice(map.slots.len); for slot,index in map.slots { slots[index] = slot; } copy.slots = slots; copy.count = map.count; } return copy; }
fn each<F>(map: Map_associated_equations&) { for &slot in map.slots { if slot.tag != 0 { F(slot.key,&slot.val); } } }

reusable[] var pool_Map_associated_equations:dictionary_slot<Id,Id>[>..];
fn restore(map:Map_associated_equations&,slots:const dictionary_slot<Id,Id>[:],count:i64)->Error {map.deinit();if slots.len==0 {if count!=0 {return Error.invalid_artifact;}return Error.none;}let run=pool_Map_associated_equations.alloc_slice(slots.len);for slot,index in slots {run[index]=slot;}map.slots=run;map.count=count;return Error.none;}
struct Map_projection_resolutions {
    count:i64=0, failure:Error=Error.none,
    slots:dictionary_slot<ProjectionResolution,Id>[:]=default<dictionary_slot<ProjectionResolution,Id>[:]>(),
    // Small epochs clear just the occupied slots. Larger epochs scan the table.
    touched:i64[32]=[0;32],
}
inline fn probe(map: const Map_projection_resolutions&,key: ProjectionResolution) -> i64 {
    if map.count == 0 { return -1; }
    let hash = fastHashProj(key); let tag = (hash as! u32) | 2147483648; let mask = map.slots.len - 1; var index = (hash & (mask as u64)) as i64;
    loop { let present = map.slots[index].tag; if present == tag && map.slots[index].key == key { return index; } if present == 0 { return -1; } index = (index + 1) & mask; }
}
inline fn get(map: const Map_projection_resolutions&,key: ProjectionResolution) -> Id? { let index = probe(map,key); if index < 0 { return null; } return map.slots[index].val; }
fn contains(map: const Map_projection_resolutions&,key: ProjectionResolution) -> bool { return probe(map,key) >= 0; }
fn release(slots: dictionary_slot<ProjectionResolution,Id>[:]) { if slots.len != 0 { pool_Map_projection_resolutions.free_slice(slots); } }
fn grow(map: Map_projection_resolutions&,capacity: i64) {
    if map.failure != Error.none { return; }
    if capacity < 8 || capacity > 0x1fffffffffffffff { map.failure = Error.out_of_memory; return; }
    let replacement = pool_Map_projection_resolutions.alloc_slice(capacity);
    for &slot in replacement { slot.tag = 0; }
    var moved:i64=0;
    for slot in map.slots {
        if slot.tag==0 {continue;}
        var index=(fastHashProj(slot.key) & ((capacity-1) as u64)) as i64;
        while replacement[index].tag!=0 {index=(index+1) & (capacity-1);}
        replacement[index]=slot;
        if map.count<=map.touched.len {map.touched[moved]=index; moved+=1;}
    }
    release(map.slots); map.slots = replacement;
}
fn insert(map: Map_projection_resolutions&,key: ProjectionResolution,value: Id) -> bool {
    if map.failure != Error.none { return false; } if map.count > 0x1ffffffffffffffe || map.slots.len > 0x1fffffffffffffff { map.failure = Error.out_of_memory; return false; }
    if map.slots.len == 0 { grow(map,8); } else if (map.count + 1) * 3 > map.slots.len * 2 { grow(map,map.slots.len * 2); }
    if map.failure != Error.none { return false; }
    let hash = fastHashProj(key); let tag = (hash as! u32) | 2147483648; let mask = map.slots.len - 1; var index = (hash & (mask as u64)) as i64;
    loop {
        let present=map.slots[index].tag;
        if present==0 {
            map.slots[index]=dictionary_slot<ProjectionResolution,Id>{key,value,tag};
            if map.count<map.touched.len {map.touched[map.count]=index;}
            map.count+=1;
            return true;
        }
        if present==tag && map.slots[index].key==key {map.slots[index].val=value; return false;}
        index=(index+1) & mask;
    }
}
fn clear(map: Map_projection_resolutions&) {
    if map.count<=map.touched.len {
        for index in map.touched[..map.count] {map.slots[index].tag=0;}
    } else {
        for &slot in map.slots {slot.tag=0;}
    }
    map.count=0;
}
fn deinit(map: Map_projection_resolutions&) { release(map.slots); map.slots=default<dictionary_slot<ProjectionResolution,Id>[:]>(); map.count = 0;map.failure=Error.none; }
fn each<F>(map: Map_projection_resolutions&) { for &slot in map.slots { if slot.tag != 0 { F(slot.key,&slot.val); } } }

reusable[] var pool_Map_projection_resolutions:dictionary_slot<ProjectionResolution,Id>[>..];
fn restore(map:Map_projection_resolutions&,slots:const dictionary_slot<ProjectionResolution,Id>[:],count:i64)->Error {
    map.deinit();
    if count<0 || count>slots.len {return Error.invalid_artifact;}
    if slots.len==0 {return Error.none;}
    let run=pool_Map_projection_resolutions.alloc_slice(slots.len);
    var live:i64=0;
    for slot,index in slots {
        run[index]=slot;
        if slot.tag!=0 {
            if live<map.touched.len {map.touched[live]=index;}
            live+=1;
        }
    }
    if live!=count {release(run); return Error.invalid_artifact;}
    map.slots=run; map.count=count;
    return Error.none;
}
struct Map_operation_chains { count: i64 = 0, failure:Error=Error.none, slots: dictionary_slot<OperationKey,OperationChain>[:] = default<dictionary_slot<OperationKey,OperationChain>[:]>() }
inline fn probe(map: const Map_operation_chains&,key: OperationKey) -> i64 {
    if map.count == 0 { return -1; }
    let hash = key.hash(); let tag = (hash as! u32) | 2147483648; let mask = map.slots.len - 1; var index = (hash & (mask as u64)) as i64;
    loop { let present = map.slots[index].tag; if present == tag && map.slots[index].key == key { return index; } if present == 0 { return -1; } index = (index + 1) & mask; }
}
inline fn get(map: const Map_operation_chains&,key: OperationKey) -> OperationChain? { let index = probe(map,key); if index < 0 { return null; } return map.slots[index].val; }
inline fn contains(map: const Map_operation_chains&,key: OperationKey) -> bool { return probe(map,key) >= 0; }
fn release(slots: dictionary_slot<OperationKey,OperationChain>[:]) { if slots.len != 0 { pool_Map_operation_chains.free_slice(slots); } }
fn grow(map: Map_operation_chains&,capacity: i64) {
    if map.failure != Error.none { return; } if capacity < 8 || capacity > 0x1fffffffffffffff { map.failure = Error.out_of_memory; return; }
    let replacement = pool_Map_operation_chains.alloc_slice(capacity); for &slot in replacement { slot = dictionary_slot<OperationKey,OperationChain> { default<OperationKey>(),default<OperationChain>(),0 }; }
    for slot in map.slots { if slot.tag != 0 { var index = (slot.key.hash() & ((capacity - 1) as u64)) as i64; while replacement[index].tag != 0 { index = (index + 1) & (capacity - 1); } replacement[index] = slot; } }
    release(map.slots); map.slots = replacement;
}
fn insert(map: Map_operation_chains&,key: OperationKey,value: OperationChain) -> bool {
    if map.failure != Error.none { return false; } if map.count > 0x1ffffffffffffffe || map.slots.len > 0x1fffffffffffffff { map.failure = Error.out_of_memory; return false; }
    if map.slots.len == 0 { grow(map,8); } else if (map.count + 1) * 3 > map.slots.len * 2 { grow(map,map.slots.len * 2); }
    if map.failure != Error.none { return false; }
    let hash = key.hash(); let tag = (hash as! u32) | 2147483648; let mask = map.slots.len - 1; var index = (hash & (mask as u64)) as i64;
    loop { let present = map.slots[index].tag; if present == 0 { map.slots[index] = dictionary_slot<OperationKey,OperationChain> { key,value,tag }; map.count++; return true; } if present == tag && map.slots[index].key == key { map.slots[index] = dictionary_slot<OperationKey,OperationChain> { map.slots[index].key,value,tag }; return false; } index = (index + 1) & mask; }
}
fn remove(map: Map_operation_chains&,key: OperationKey) -> bool {
    var hole = probe(map,key); if hole < 0 { return false; } let mask = map.slots.len - 1; var index = hole;
    loop { index = (index + 1) & mask; let tag = map.slots[index].tag; if tag == 0 { break; } let home = (map.slots[index].key.hash() & (mask as u64)) as i64; if ((index - home) & mask) >= ((index - hole) & mask) { map.slots[hole] = map.slots[index]; hole = index; } }
    map.slots[hole] = dictionary_slot<OperationKey,OperationChain> { default<OperationKey>(),default<OperationChain>(),0 }; map.count--; return true;
}
fn clear(map: Map_operation_chains&) { for &slot in map.slots { slot.tag = 0; } map.count = 0; }
fn deinit(map: Map_operation_chains&) { release(map.slots); map.slots=default<dictionary_slot<OperationKey,OperationChain>[:]>(); map.count = 0;map.failure=Error.none; }
fn clone(map: const Map_operation_chains&) -> Map_operation_chains { var copy = Map_operation_chains {..}; if map.slots.len != 0 { let slots = pool_Map_operation_chains.alloc_slice(map.slots.len); for slot,index in map.slots { slots[index] = slot; } copy.slots = slots; copy.count = map.count; } return copy; }
fn each<F>(map: Map_operation_chains&) { for &slot in map.slots { if slot.tag != 0 { F(slot.key,&slot.val); } } }

reusable[] var pool_Map_operation_chains:dictionary_slot<OperationKey,OperationChain>[>..];
fn restore(map:Map_operation_chains&,slots:const dictionary_slot<OperationKey,OperationChain>[:],count:i64)->Error {map.deinit();if slots.len==0 {if count!=0 {return Error.invalid_artifact;}return Error.none;}let run=pool_Map_operation_chains.alloc_slice(slots.len);for slot,index in slots {run[index]=slot;}map.slots=run;map.count=count;return Error.none;}
inline fn validLease(lease:u32,generation:u64)->bool {return lease!=0 && lease-1<owner_states.len && owner_states[lease-1].live && owner_states[lease-1].generation==generation;}
inline fn valid(self_:const Store&)->bool {return validLease(self_.lease,self_.owner_generation);}
// A live Store lease identifies its stable header and shared owner-state roots.
inline fn canonical(lease:u32,generation:u64)->const Store& {
 assert(lease!=0 && lease-1<owner_states.len);
 let state:const OwnerState& =owner_states[lease-1];
 assert(state.live && state.generation==generation);
 return state.canonical;
}
fn registeredView(lease:u32,generation:u64)->Store {assert(lease!=0 && lease-1<owner_states.len);let at=lease-1;assert(owner_states[at].live && owner_states[at].generation==generation);return Store{lease:lease,owner_generation:generation,nodes:owner_states[at].nodes,extra:owner_states[at].extra,variables:owner_states[at].variables,versions:owner_states[at].versions,operations:owner_states[at].operations,operation_links:owner_states[at].operation_links,occurs_seen:owner_states[at].occurs_seen,closed_row_index:owner_states[at].closed_row_index,closed_operation_index:owner_states[at].closed_operation_index,variable_views:owner_states[at].variable_views,associated_equations:owner_states[at].associated_equations,projection_resolutions:owner_states[at].projection_resolutions,operation_chains:owner_states[at].operation_chains,effects:owner_states[at].effects,resolved:owner_states[at].resolved,composites:owner_states[at].composites,owner_id:owner_states[at].owner_id,use_closed_rows:owner_states[at].use_closed_rows,closed_rows:owner_states[at].closed_rows,use_operation_rows:owner_states[at].use_operation_rows,operation_rows:owner_states[at].operation_rows,has_usage_types:owner_states[at].has_usage_types,has_rank_types:owner_states[at].has_rank_types,next_rigid_scope:owner_states[at].next_rigid_scope,use_closed_graphs:owner_states[at].use_closed_graphs,has_proof_kinds:owner_states[at].has_proof_kinds,has_projections:owner_states[at].has_projections,has_tuple_fields:owner_states[at].has_tuple_fields,projection_limit:owner_states[at].projection_limit,projection_steps:owner_states[at].projection_steps,resolution_depth_limit:owner_states[at].resolution_depth_limit,projection_exhausted:owner_states[at].projection_exhausted,projection_resolution_types:owner_states[at].projection_resolution_types,projection_resolution_rows:owner_states[at].projection_resolution_rows,projection_resolution_limit:owner_states[at].projection_resolution_limit,closed_generation:owner_states[at].closed_generation,closed_effect_physical_epoch:owner_states[at].closed_effect_physical_epoch,mutation_epoch:owner_states[at].mutation_epoch,occurs_steps:owner_states[at].occurs_steps,normalization:owner_states[at].normalization,resolution_steps:owner_states[at].resolution_steps,occurs_generation:owner_states[at].occurs_generation,use_resolution_cache:owner_states[at].use_resolution_cache,use_composite_cache:owner_states[at].use_composite_cache,composite_min_growth:owner_states[at].composite_min_growth,use_operation_shapes:owner_states[at].use_operation_shapes,operation_shape_generation:owner_states[at].operation_shape_generation,operation_shape_enabled:owner_states[at].operation_shape_enabled, ..};}
fn checkedView(store:const Store&)->Store {let canonical:const types::Store& =types::canonical(store.lease,store.owner_generation);assert(store.nodes .== canonical.nodes);assert(store.extra .== canonical.extra);assert(store.variables .== canonical.variables);assert(store.versions .== canonical.versions);assert(store.operations .== canonical.operations);assert(store.operation_links .== canonical.operation_links);assert(store.occurs_seen .== canonical.occurs_seen);assert(store.closed_row_index .== canonical.closed_row_index);assert(store.closed_operation_index .== canonical.closed_operation_index);assert(store.variable_views .== canonical.variable_views);assert(store.associated_equations .== canonical.associated_equations);assert(store.projection_resolutions .== canonical.projection_resolutions);assert(store.operation_chains .== canonical.operation_chains);assert(store.effects .== canonical.effects);assert(store.resolved .== canonical.resolved);assert(store.composites .== canonical.composites);assert(store.owner_id .== canonical.owner_id);assert(store.use_closed_rows .== canonical.use_closed_rows);assert(store.closed_rows .== canonical.closed_rows);assert(store.use_operation_rows .== canonical.use_operation_rows);assert(store.operation_rows .== canonical.operation_rows);assert(store.has_usage_types .== canonical.has_usage_types);assert(store.has_rank_types .== canonical.has_rank_types);assert(store.next_rigid_scope .== canonical.next_rigid_scope);assert(store.use_closed_graphs .== canonical.use_closed_graphs);assert(store.has_proof_kinds .== canonical.has_proof_kinds);assert(store.has_projections .== canonical.has_projections);assert(store.has_tuple_fields .== canonical.has_tuple_fields);assert(store.projection_limit .== canonical.projection_limit);assert(store.projection_steps .== canonical.projection_steps);assert(store.resolution_depth_limit .== canonical.resolution_depth_limit);assert(store.projection_exhausted .== canonical.projection_exhausted);assert(store.projection_resolution_types .== canonical.projection_resolution_types);assert(store.projection_resolution_rows .== canonical.projection_resolution_rows);assert(store.projection_resolution_limit .== canonical.projection_resolution_limit);assert(store.closed_generation .== canonical.closed_generation);assert(store.closed_effect_physical_epoch .== canonical.closed_effect_physical_epoch);assert(store.mutation_epoch .== canonical.mutation_epoch);assert(store.occurs_steps .== canonical.occurs_steps);assert(store.normalization .== canonical.normalization);assert(store.resolution_steps .== canonical.resolution_steps);assert(store.occurs_generation .== canonical.occurs_generation);assert(store.use_resolution_cache .== canonical.use_resolution_cache);assert(store.use_composite_cache .== canonical.use_composite_cache);assert(store.composite_min_growth .== canonical.composite_min_growth);assert(store.use_operation_shapes .== canonical.use_operation_shapes);assert(store.operation_shape_generation .== canonical.operation_shape_generation);assert(store.operation_shape_enabled .== canonical.operation_shape_enabled);return canonical;}
fn initPooled(options:Options=Options{..})->Store,Error {if next_owner_generation==0xffffffffffffffff || owner_states.len>=0xffffffff {return Store{..},Error.out_of_memory;}let generation=next_owner_generation;next_owner_generation+=1;let index=owner_states.alloc_index(OwnerState{generation:generation,live:true, ..});let state:OwnerState& =owner_states[index];state.canonical=registeredView((index+1) as u32,generation);var self_=state.canonical;self_.owner_id=squid_native::fresh_owner_id();self_.use_closed_graphs=options.closed_graphs;self_.use_resolution_cache=options.resolution_cache;self_.use_composite_cache=options.composite_cache && options.closed_graphs;self_.composite_min_growth=options.composite_min_growth;let effects,error=effects::initPooled(effects::Options{resolution_cache:options.resolution_cache, ..});if error!=Error.none {self_.deinit();return Store{..},effectError(error);}self_.effects=effects;let resolved,error=squid_reuse_epoch_resolution_cache::initPooled();if error!=Error.none {self_.deinit();return Store{..},error;}self_.resolved=resolved;let composites,error=squid_reuse_composite_resolution_cache::initPooled();if error!=Error.none {self_.deinit();return Store{..},error;}self_.composites=composites;self_.nodes.append([Node{Tag.absent, ..},Node{Tag.unit, ..},Node{Tag.boolean, ..},Node{Tag.unsigned32, ..},Node{Tag.floating32, ..},Node{Tag.unsigned8, ..},Node{Tag.signed32, ..},Node{Tag.unsigned64, ..},Node{Tag.signed64, ..},Node{Tag.floating64, ..},Node{Tag.signed8, ..},Node{Tag.unsigned16, ..},Node{Tag.signed16, ..},Node{Tag.never, ..}]);self_.operations.append([Operation{NominalIdentity{0,0}, ..},Operation{NominalIdentity{0,1}, ..}]);if self_.nodes.failure!=Error.none || self_.operations.failure!=Error.none {var error=self_.nodes.failure;if error==Error.none {error=self_.operations.failure;}self_.deinit();return Store{..},error;}return self_,Error.none;}
fn init()->Store,Error {return initPooled();}
fn initWithOptions(options:Options)->Store,Error {return initPooled(options);}
fn deinit(self_:Store&) {if self_.lease==0 {return;}assert(valid(self_));self_.nodes.deinit();self_.extra.deinit();self_.variables.deinit();self_.versions.deinit();self_.operations.deinit();self_.operation_links.deinit();self_.occurs_seen.deinit();self_.closed_row_index.deinit();self_.closed_operation_index.deinit();self_.variable_views.deinit();self_.associated_equations.deinit();self_.projection_resolutions.deinit();self_.operation_chains.deinit();self_.effects.deinit();self_.resolved.deinit();self_.composites.deinit();let index=self_.lease-1;owner_states[index].live=false;owner_states.free(index);self_=Store{..};}

fn obligationKindName(kind:ObligationKind)->const u8[:] {match kind {
arithmetic=>{return "arithmetic";},
ordered=>{return "ordered";},
equality=>{return "equality";},
integer=>{return "integer";},
field=>{return "field";},
writable_field=>{return "writable_field";},
dispatch=>{return "dispatch";},
result_dispatch=>{return "result_dispatch";},
effect_operation=>{return "effect_operation";},
effect_handler=>{return "effect_handler";},
receiver=>{return "receiver";},
update=>{return "update";},
type_rep=>{return "type_rep";},
effect_rep=>{return "effect_rep";},
type_head=>{return "type_head";},
collection=>{return "collection";},
callee_use=>{return "callee_use";},
type_eq=>{return "type_eq";},
contract=>{return "contract";},
}}

fn hash(value:u32)->u64 { return ::hash(value); }
fn hash(value:u64)->u64 { return ::hash(value); }

fn hash(key:NominalIdentity)->u64 {return ::hash_combine(::hash(key.unit),::hash(key.decl));}
