// Copy open graphs between owners, preserving aliases and freshening binders.
namespace squid_reuse_principal_type_graph;
import std;
import dictionary;
import check.types;
import check.effects;
import check.frozen_types;
import check.core;
import support.error;
import support.option;
import support.native;
import support.pooled_map;
import support.pooled_buffer;
type Error = squid_error::Error;
type Id = u32;
type Tag = squid_check_types::Tag;
type Store = squid_check_types::Store;
type Source = squid_check_frozen_types::Source;
type Tail = squid_check_effects::Tail;
fn allUnknown(source: const Store&, root: Id, max_depth: i64) -> bool {
    var cursor = root;
    for depth in max_depth {
        let node = source.node(cursor); if node.tag != squid_check_types::Tag.function { return node.tag == squid_check_types::Tag.variable; }
        if source.node(node.a).tag != squid_check_types::Tag.variable { return false; }
        let row = source.row(node.c);
        if row.labels.len != 0 { return false; }
        match row.tail { parameter => { return false; }, _ => {} }
        cursor = node.b;
    }
    return false;
}
struct Pair { principal: Id, actual: Id, ambient: bool }
fn hash(pair:Pair)->u64 {var value=(pair.principal as u64)<<32|pair.actual as u64;if pair.ambient {value^=0x9e3779b185ebca87;}return value;}
struct Item { pair: Pair, depth: i64 }
struct MatchedRow { variable: squid_support::Option<u32>, cursor: u32 }
fn matchesOpen(source: const Store&, principal: Id, caller: const Store&, actual: Id, max_depth: i64, max_nodes: i64) -> bool, Error {
    return matches(source, principal, caller, actual, max_depth, max_nodes, false);
}
fn sameOpen(source: const Store&, left: Id, right: Id, max_depth: i64, max_nodes: i64) -> bool, Error {
    return matches(source, left, source, right, max_depth, max_nodes, true);
}
fn room(maximum: i64, used: i64, needed: i64) -> bool { used <= maximum && needed <= maximum - used }
fn matches(source: const Store&, principal: Id, caller: const Store&, actual: Id,
    max_depth: i64, max_nodes: i64, exact_binders: bool) -> bool, Error {
    var pending: Item[>..<] = [];
    var seen: dictionary<Pair,bool> = dictionary<Pair,bool> {};
    var variables: dictionary<u32,Id> = dictionary<u32,Id> {};
    var rows: dictionary<u32,MatchedRow> = dictionary<u32,MatchedRow> {};
    pending.push(Item { Pair { principal, actual, true }, 0 , ..});
    while pending.len != 0 {
        let item = pending[pending.len - 1]; pending.resize(pending.len - 1);
        if item.depth >= max_depth { return false, squid_error::Error.none; }
        let original = source.head(item.pair.principal, 0); let live = caller.head(item.pair.actual, 0);
        let key = Pair { original, live, item.pair.ambient , ..};
        if ::contains(seen,key) { continue; }
        if seen.count >= max_nodes { return false, squid_error::Error.none; } ::insert(seen,key, true);
        let from = source.node(original); let to = caller.node(live);
        if from.tag == squid_check_types::Tag.variable {
            if to.tag != squid_check_types::Tag.variable || exact_binders && original != live { return false, squid_error::Error.none; }
            { let optional_source_25 .= ::get(variables,from.a); if optional_source_25 { let known = optional_source_25; if known != live { return false, squid_error::Error.none; }  }
            else { ::insert(variables,from.a, live); } }
            continue;
        }
        if from.tag != to.tag { return false, squid_error::Error.none; }
        let depth = item.depth + 1;
        match from.tag {
            usage => {
                if from.b != to.b || (from.c == 0) != (to.c == 0) { return false, squid_error::Error.none; }
                pending.push(Item { Pair { from.a, to.a, false }, depth , ..});
                if from.c != 0 { pending.push(Item { Pair { from.c, to.c, false }, depth , ..}); }
            },
            scoped => {
                if from.b != to.b { return false, squid_error::Error.none; }
                if from.b == 0 { pending.push(Item { Pair { from.c, to.c, false }, depth , ..}); }
                else if from.c != to.c { return false, squid_error::Error.none; }
                pending.push(Item { Pair { from.a, to.a, false }, depth , ..});
            },
            function => {
                let before = source.row(from.c); let after = caller.row(to.c);
                if before.labels.len > max_nodes { return false, squid_error::Error.none; }
                if exact_binders && (before.tail != after.tail || before.cursor != after.cursor) { return false, squid_error::Error.none; }
                if before.labels.len != after.labels.len { return false, squid_error::Error.none; }
                match before.tail { parameter => { return false, squid_error::Error.none; }, _ => {} }
                match after.tail { parameter => { return false, squid_error::Error.none; }, _ => {} }
                let left_labels = source.rowLabels(from.c); let right_labels = caller.rowLabels(to.c);
                for left, index in left_labels {
                    let right = right_labels[index]; let old = source.operation(left); let current = caller.operation(right);
                    if old.identity != current.identity { return false, squid_error::Error.none; }
                    if old.instance.unit == 0 && old.instance.decl != 0 && current.instance.unit == 0 && current.instance.decl != 0 {
                        pending.push(Item { Pair { old.instance.decl, current.instance.decl, false }, depth , ..});
                    } else if old.instance != current.instance { return false, squid_error::Error.none; }
                    let arguments = source.operationArguments(left); let actuals = caller.operationArguments(right);
                    if arguments.len != actuals.len || !room(max_nodes, pending.len, arguments.len) { return false, squid_error::Error.none; }
                    for argument, i in arguments { pending.push(Item { Pair { argument, actuals[i], false }, depth , ..}); }
                }
                // Only the covariant ambient return spine may keep an open
                // caller view of a pure source row. Callback inputs stay exact.
                if before.tail == squid_check_effects::Tail.closed && (before.labels.len != 0 || !item.pair.ambient) && after.tail != squid_check_effects::Tail.closed {
                    return false, squid_error::Error.none;
                }
                match before.tail {
                    variable variable => {
                        var row = MatchedRow { cursor: after.cursor , ..};
                        match after.tail { variable value => { row.variable = squid_support::some(value.value); }, _ => {} }
                        { let optional_source_24 .= ::get(rows,variable.value); if optional_source_24 { let known = optional_source_24; if known != row { return false, squid_error::Error.none; }  }
                        else { ::insert(rows,variable.value, row); } }
                    },
                    _ => {},
                }
                pending.push(Item { Pair { from.a, to.a, false }, depth , ..});
                pending.push(Item { Pair { from.b, to.b, item.pair.ambient }, depth , ..});
            },
            array, list, cursor => { pending.push(Item { Pair { from.a, to.a, false }, depth , ..}); },
            product, nominal, instance_selection => {
                let nominal = from.tag == squid_check_types::Tag.nominal || from.tag == squid_check_types::Tag.instance_selection;
                if nominal && (from.a != to.a || from.b != to.b) { return false, squid_error::Error.none; }
                let left=selectedTypeChildren(source,from);let right=selectedTypeChildren(caller,to);
                if left.len != right.len || !room(max_nodes, pending.len, left.len) { return false, squid_error::Error.none; }
                for child, index in left { pending.push(Item { Pair { child, right[index], false }, depth , ..}); }
            },
            record => {
                if from.b != to.b || !room(max_nodes, pending.len, from.b) { return false, squid_error::Error.none; }
                for index in from.b {
                    let left = source.recordField(from, index); let right = caller.recordField(to, index);
                    if left.name != right.name { return false, squid_error::Error.none; }
                    pending.push(Item { Pair { left.ty, right.ty, false }, depth , ..});
                }
            },
            instance_version => { if from.a != to.a || from.b != to.b || from.c != to.c { return false, squid_error::Error.none; } },
            unit, boolean, unsigned32, floating32, unsigned8, signed32, unsigned64, signed64, floating64, signed8, unsigned16, signed16, never => {},
            _ => { return false, squid_error::Error.none; },
        }
    }
    return true, squid_error::Error.none;
}

struct WordMap { count: i64 = 0, slots: dictionary_slot<u32,u32>[:] = default<dictionary_slot<u32,u32>[:]>() }
reusable[] var copy_map_slots:dictionary_slot<u32,u32>[>..]=[];
fn get(self_:const WordMap&,key:u32)->u32? {return squid_support_pooled_map::get(self_,key);}
fn insert(self_:WordMap&,key:u32,value:u32) {squid_support_pooled_map::insert(self_,key,value,copy_map_slots);}
fn restore(self_:WordMap&,slots:const dictionary_slot<u32,u32>[:],count:i64) {
 squid_support_pooled_map::deinit(self_,copy_map_slots);
 if slots.len!=0 {self_.slots=copy_map_slots.alloc_slice(slots.len);for slot,index in slots {self_.slots[index]=slot;}}
 self_.count=count;
}
fn clear(self_:WordMap&) {squid_support_pooled_map::clear(self_);}
struct CopyMaps {live:bool=false,generation:u64=0,types:WordMap=WordMap {..},variables:WordMap=WordMap {..},rows:WordMap=WordMap {..},row_variables:WordMap=WordMap {..},labels:WordMap=WordMap {..}}
reusable var map_owners:CopyMaps[>..]=[];
var inactive_maps:CopyMaps=CopyMaps {..};
struct Copier {
 source:Source=squid_check_frozen_types::Source.inactive,destination:Store=Store {..},max_depth:i64=0,max_nodes:i64=0,frozen:bool=false,remaining:i64?=null,projection_observed:i64?=null,
 types:WordMap& =inactive_maps.types,variables:WordMap& =inactive_maps.variables,rows:WordMap& =inactive_maps.rows,row_variables:WordMap& =inactive_maps.row_variables,labels:WordMap& =inactive_maps.labels,
 lease:u32=0,generation:u64=0,
}
type Copy=Copier;
type NormalizedCopy=Copier;
type FrozenCopy=Copier;
fn valid(self_:const Copier&)->bool {return self_.lease!=0&&self_.lease-1<map_owners.len&&map_owners[self_.lease-1].live&&map_owners[self_.lease-1].generation==self_.generation;}
fn initPooled(source:Source,destination:Store,max_depth:i64,max_nodes:i64,frozen:bool,remaining:i64?=null,observed:i64?=null)->Copier,Error {
 if map_owners.len>=0xffffffff {return Copier {..},squid_error::Error.out_of_memory;}let generation=squid_native::fresh_owner_id();let at=map_owners.alloc_index(CopyMaps {live:true,generation:generation, ..});let maps:CopyMaps& =map_owners[at];
 return Copier {source,destination,max_depth,max_nodes,frozen,remaining,observed,maps.types,maps.variables,maps.rows,maps.row_variables,maps.labels,(at+1) as u32,generation, ..},squid_error::Error.none;
}
fn deinit(self_:Copier&) {
 if self_.lease==0 {return;}assert(valid(self_));squid_support_pooled_map::deinit(self_.types,copy_map_slots);squid_support_pooled_map::deinit(self_.variables,copy_map_slots);squid_support_pooled_map::deinit(self_.rows,copy_map_slots);squid_support_pooled_map::deinit(self_.row_variables,copy_map_slots);squid_support_pooled_map::deinit(self_.labels,copy_map_slots);let at=self_.lease-1;map_owners[at].live=false;self_=Copier {..};map_owners.free(at);
}
struct Words {storage:u32[:]=default<u32[:]>(),items:u32[:]=default<u32[:]>(),len:i64=0,failure:Error=squid_error::Error.none}
reusable[] var word_scratch:u32[>..]=[];
fn push(self_:Words&,value:u32) {if self_.failure!=squid_error::Error.none {return;}self_.failure=squid_support_pooled_buffer::push(self_,value,word_scratch);self_.len=self_.items.len;}
fn append(self_:Words&,values:const u32[:]) {if self_.failure!=squid_error::Error.none {return;}self_.failure=squid_support_pooled_buffer::append(self_,values,word_scratch);self_.len=self_.items.len;}
fn deinit(self_:Words&) {squid_support_pooled_buffer::deinit(self_,word_scratch);self_.len=0;self_.failure=squid_error::Error.none;}
struct Fields {storage:squid_check_types::Field[:]=default<squid_check_types::Field[:]>(),items:squid_check_types::Field[:]=default<squid_check_types::Field[:]>(),len:i64=0,failure:Error=squid_error::Error.none}
reusable[] var field_scratch:squid_check_types::Field[>..]=[];
fn push(self_:Fields&,value:squid_check_types::Field) {if self_.failure!=squid_error::Error.none {return;}self_.failure=squid_support_pooled_buffer::push(self_,value,field_scratch);self_.len=self_.items.len;}
fn deinit(self_:Fields&) {squid_support_pooled_buffer::deinit(self_,field_scratch);self_.len=0;self_.failure=squid_error::Error.none;}
fn charge(self_: Copier&) -> Error {
    { let optional_source_23 .= self_.remaining; if optional_source_23 { let remaining .= optional_source_23;
        { let optional_source_22 .= self_.projection_observed; if optional_source_22 { let observed .= optional_source_22;
            let spent = self_.destination.projection_steps - observed;
            if spent > remaining { return squid_error::Error.type_limit; }
            remaining -= spent; observed = self_.destination.projection_steps;
         } }
        if remaining == 0 { return squid_error::Error.type_limit; } remaining--;
        if self_.projection_observed != null { self_.destination.projection_limit = self_.destination.projection_steps + remaining; }
     } }
    return squid_error::Error.none;
}
recursive fn ty(self_: Copier&, original: Id, depth: i64) -> Id, Error {
    assert(valid(self_));
    if self_.frozen {
        match self_.source {
            store store => { let view:const squid_check_types::Store& =squid_check_types::canonical(store.lease,store.generation);assert(view.versions.len == 0 && view.effects.versions.len == 0); },
            _ => {},
        }
    }
    if original <= squid_check_types::never { return original, squid_error::Error.none; }
    if depth >= self_.max_depth || self_.types.count >= self_.max_nodes { return 0, squid_error::Error.type_limit; }
    { let optional_source_21 .= self_.types.get(original); if optional_source_21 { let known = optional_source_21; return known, squid_error::Error.none;  } }
    let charged = self_.charge(); if charged != squid_error::Error.none { return 0, charged; }
    let root = self_.source.head(original, 0);
    if root != original {
        let result, error = self_.ty(root, depth + 1); if error != squid_error::Error.none { return 0, error; }
        self_.types.insert(original, result); return result, squid_error::Error.none;
    }
    let node = self_.source.node(root);
    var result: Id = 0; var failure = squid_error::Error.none;
    match node.tag {
        bound, rigid, erased_proof, forall, existential => { return 0, squid_error::Error.type_limit; },
        instance_version => { let value, error = self_.destination.instanceVersion(squid_check_types::NominalIdentity { node.a, node.b , ..}, node.c); result = value; failure = error; },
        variable => {
            { let optional_source_20 .= self_.variables.get(node.a); if optional_source_20 { let known = optional_source_20; result = known;  }
            else { let value, error = self_.destination.fresh(); if error != squid_error::Error.none { return 0, error; } self_.variables.insert(node.a, value); result = value; } }
        },
        usage => {
            let payload, error = self_.ty(node.a, depth + 1); if error != squid_error::Error.none { return 0, error; }
            var region: Id = 0;
            if node.c != 0 { let value, error = self_.ty(node.c, depth + 1); if error != squid_error::Error.none { return 0, error; } region = value; }
            let value, error = self_.destination.usage(payload, node.b as squid_check_types::UsageKind, region); result = value; failure = error;
        },
        scoped => {
            let descriptor, error = self_.ty(node.a, depth + 1); if error != squid_error::Error.none { return 0, error; }
            var identity = squid_check_types::NominalIdentity { node.b, node.c , ..};
            if node.b == 0 { let value, error = self_.ty(node.c, depth + 1); if error != squid_error::Error.none { return 0, error; } identity.decl = value; }
            let value, error = self_.destination.scoped(descriptor, identity); result = value; failure = error;
        },
        function => {
            let parameter, e1 = self_.ty(node.a, depth + 1); if e1 != squid_error::Error.none { return 0, e1; }
            let output, e2 = self_.ty(node.b, depth + 1); if e2 != squid_error::Error.none { return 0, e2; }
            let row, e3 = self_.row(node.c, depth + 1); if e3 != squid_error::Error.none { return 0, e3; }
            let value, error = self_.destination.functionWithEffects(parameter, output, row); result = value; failure = error;
        },
        array, list, cursor => {
            let element, error = self_.ty(node.a, depth + 1); if error != squid_error::Error.none { return 0, error; }
            let value, error = self_.destination.sequence(node.tag, element); result = value; failure = error;
        },
        provider => {
            let operation, e1 = self_.ty(node.a, depth + 1); if e1 != squid_error::Error.none { return 0, e1; }
            let effects, e2 = self_.row(node.c, depth + 1); if e2 != squid_error::Error.none { return 0, e2; }
            let value, error = self_.destination.provider(operation, effects); result = value; failure = error;
        },
        resolver => {
            let target, error = self_.ty(node.a, depth + 1); if error != squid_error::Error.none { return 0, error; }
            let value, error = self_.destination.resolver(target); result = value; failure = error;
        },
        state_provider => {
            let read, e1 = self_.ty(node.a, depth + 1); if e1 != squid_error::Error.none { return 0, e1; }
            let write, e2 = self_.ty(node.b, depth + 1); if e2 != squid_error::Error.none { return 0, e2; }
            let state, e3 = self_.ty(node.c, depth + 1); if e3 != squid_error::Error.none { return 0, e3; }
            let value, error = self_.destination.stateProvider(read, write, state); result = value; failure = error;
        },
        type_constructor => { let value, error = self_.destination.typeConstructor(squid_check_types::NominalIdentity { node.a, node.b , ..}); result = value; failure = error; },
        record=>{let value,error=self_.copyRecord(node,depth);result=value;failure=error;},
        product,nominal,projection,instance_selection=>{let value,error=self_.copyChildren(node,depth);result=value;failure=error;},
        absent, unit, boolean, unsigned32, floating32, unsigned8, signed32, unsigned64, signed64, floating64, signed8, unsigned16, signed16, never => { assert(false); },
    }
    if failure != squid_error::Error.none { return 0, failure; } self_.types.insert(original, result); return result, squid_error::Error.none;
}
fn rowVariable(self_: Copier&, variable: u32) -> Id, Error {
    { let optional_source_19 .= self_.row_variables.get(variable); if optional_source_19 { let known = optional_source_19; return known, squid_error::Error.none;  } }
    if self_.row_variables.count >= self_.max_nodes { return 0, squid_error::Error.type_limit; }
    let charged = self_.charge(); if charged != squid_error::Error.none { return 0, charged; }
    let fresh, error = self_.destination.freshEffects(); if error != squid_error::Error.none { return 0, error; }
    self_.row_variables.insert(variable, fresh); return fresh, squid_error::Error.none;
}
recursive fn row(self_: Copier&, original: Id, depth: i64) -> Id, Error {
    assert(valid(self_));
    if original == 0 { return 0, squid_error::Error.none; }
    if depth >= self_.max_depth || self_.rows.count >= self_.max_nodes { return 0, squid_error::Error.type_limit; }
    { let optional_source_18 .= self_.rows.get(original); if optional_source_18 { let known = optional_source_18; return known, squid_error::Error.none;  } }
    let charged = self_.charge(); if charged != squid_error::Error.none { return 0, charged; }
    var copied=Words {..};
    block {

let source = self_.source.row(original);
    let source_visit_1_count=(self_.source.rowLabels(source.labels)).len;for source_visit_1_index in 0..source_visit_1_count {let operation=(self_.source.rowLabels(source.labels))[source_visit_1_index];
        let value, error = self_.label(operation, depth + 1); if error != squid_error::Error.none { let __flat_cleanup_2_0_0: Id = 0; let __flat_cleanup_2_0_1: Error = error; block {
copied.deinit();
} return __flat_cleanup_2_0_0,__flat_cleanup_2_0_1; } copied.push(value);if copied.failure!=squid_error::Error.none {let __flat_cleanup_2_1_0: Id = 0; let __flat_cleanup_2_1_1: Error = copied.failure; block {
copied.deinit();
} return __flat_cleanup_2_1_0,__flat_cleanup_2_1_1;}
    }
    if copied.failure!=squid_error::Error.none {let __flat_cleanup_2_2_0: Id = 0; let __flat_cleanup_2_2_1: Error = copied.failure; block {
copied.deinit();
} return __flat_cleanup_2_2_0,__flat_cleanup_2_2_1;}
    var result: Id = 0; var failure = squid_error::Error.none;
    match source.tail {
        closed => { let value, error = self_.destination.effects.row(copied.items, squid_check_effects::Tail.closed); result = value; failure = squid_check_types::effectError(error); },
        variable variable => {
            let replacement, error = self_.rowVariable(variable.value); if error != squid_error::Error.none { let __flat_cleanup_2_3_0: Id = 0; let __flat_cleanup_2_3_1: Error = error; block {
copied.deinit();
} return __flat_cleanup_2_3_0,__flat_cleanup_2_3_1; }
            if copied.len == 0 { result = replacement; }
            else {
                let resolved, error = self_.destination.resolveEffects(replacement, 0); if error != squid_error::Error.none { let __flat_cleanup_2_4_0: Id = 0; let __flat_cleanup_2_4_1: Error = error; block {
copied.deinit();
} return __flat_cleanup_2_4_0,__flat_cleanup_2_4_1; }
                let row = self_.destination.row(resolved); copied.append(self_.destination.rowLabels(resolved));
                if copied.failure!=squid_error::Error.none {let __flat_cleanup_2_5_0: Id = 0; let __flat_cleanup_2_5_1: Error = copied.failure; block {
copied.deinit();
} return __flat_cleanup_2_5_0,__flat_cleanup_2_5_1;}let value, error = self_.destination.effects.rowAt(copied.items, row.tail, row.cursor); result = value; failure = squid_check_types::effectError(error);
            }
        },
        formal formal => {
            let ty, error = self_.ty(formal.value, depth + 1); if error != squid_error::Error.none { let __flat_cleanup_2_6_0: Id = 0; let __flat_cleanup_2_6_1: Error = error; block {
copied.deinit();
} return __flat_cleanup_2_6_0,__flat_cleanup_2_6_1; }
            let value, error = self_.destination.effects.row(copied.items, squid_check_effects::Tail.formal { ty , ..}); result = value; failure = squid_check_types::effectError(error);
        },
        parameter => { let __flat_cleanup_2_7_0: Id = 0; let __flat_cleanup_2_7_1: Error = squid_error::Error.type_limit; block {
copied.deinit();
} return __flat_cleanup_2_7_0,__flat_cleanup_2_7_1; },
    }
    if failure != squid_error::Error.none { let __flat_cleanup_2_8_0: Id = 0; let __flat_cleanup_2_8_1: Error = failure; block {
copied.deinit();
} return __flat_cleanup_2_8_0,__flat_cleanup_2_8_1; } self_.rows.insert(original, result); let __flat_cleanup_2_9_0: Id = result; let __flat_cleanup_2_9_1: Error = squid_error::Error.none; block {
copied.deinit();
} return __flat_cleanup_2_9_0,__flat_cleanup_2_9_1;


    }
}
recursive fn label(self_: Copier&, original: Id, depth: i64) -> Id, Error {
    assert(valid(self_));
    if depth >= self_.max_depth || self_.labels.count >= self_.max_nodes { return 0, squid_error::Error.type_limit; }
    { let optional_source_17 .= self_.labels.get(original); if optional_source_17 { let known = optional_source_17; return known, squid_error::Error.none;  } }
    let charged = self_.charge(); if charged != squid_error::Error.none { return 0, charged; }
    let operation = self_.source.operation(original); var arguments=Words {..};
    block {

    let source_visit_2_count=(self_.source.list(operation.arguments)).len;for source_visit_2_index in 0..source_visit_2_count {let old=(self_.source.list(operation.arguments))[source_visit_2_index];
        let value, error = self_.ty(old, depth + 1); if error != squid_error::Error.none { let __flat_cleanup_1_0_0: Id = 0; let __flat_cleanup_1_0_1: Error = error; block {
arguments.deinit();
} return __flat_cleanup_1_0_0,__flat_cleanup_1_0_1; } arguments.push(value);if arguments.failure!=squid_error::Error.none {let __flat_cleanup_1_1_0: Id = 0; let __flat_cleanup_1_1_1: Error = arguments.failure; block {
arguments.deinit();
} return __flat_cleanup_1_1_0,__flat_cleanup_1_1_1;}
    }
    if arguments.failure!=squid_error::Error.none {let __flat_cleanup_1_2_0: Id = 0; let __flat_cleanup_1_2_1: Error = arguments.failure; block {
arguments.deinit();
} return __flat_cleanup_1_2_0,__flat_cleanup_1_2_1;}
    var instance = operation.instance;
    if instance.unit == 0 && instance.decl != 0 {
        let value, error = self_.ty(instance.decl, depth + 1); if error != squid_error::Error.none { let __flat_cleanup_1_3_0: Id = 0; let __flat_cleanup_1_3_1: Error = error; block {
arguments.deinit();
} return __flat_cleanup_1_3_0,__flat_cleanup_1_3_1; } instance.decl = value;
    }
    let result, error = self_.destination.internScopedOperation(operation.identity, instance, arguments.items);
    if error != squid_error::Error.none { let __flat_cleanup_1_4_0: Id = 0; let __flat_cleanup_1_4_1: Error = error; block {
arguments.deinit();
} return __flat_cleanup_1_4_0,__flat_cleanup_1_4_1; } self_.labels.insert(original, result); let __flat_cleanup_1_5_0: Id = result; let __flat_cleanup_1_5_1: Error = squid_error::Error.none; block {
arguments.deinit();
} return __flat_cleanup_1_5_0,__flat_cleanup_1_5_1;


    }
}

recursive fn copyRecord(self_:Copier&,node:squid_check_types::Node,depth:i64)->Id,Error {
    var fields=Fields {..};
    for index in node.b {
        let old=self_.source.recordField(node,index);
        let ty,error=self_.ty(old.ty,depth+1);
        if error!=squid_error::Error.none {
            let result:Id=0;let failure:Error=error;
            fields.deinit();return result,failure;
        }
        fields.push(squid_check_types::Field {old.name,ty,..});
        if fields.failure!=squid_error::Error.none {
            let result:Id=0;let failure:Error=fields.failure;
            fields.deinit();return result,failure;
        }
    }
    if fields.failure!=squid_error::Error.none {
        let result:Id=0;let failure:Error=fields.failure;
        fields.deinit();return result,failure;
    }
    let value,error=self_.destination.record(fields.items);
    let result:Id=value;let failure:Error=error;
    fields.deinit();return result,failure;
}

recursive fn copyChildren(self_:Copier&,node:squid_check_types::Node,depth:i64)->Id,Error {
    let children=selectedTypeChildren(self_.source,node);
    var copied=Words {..};
    for child in children {
        let value,error=self_.ty(child,depth+1);
        if error!=squid_error::Error.none {
            let result:Id=0;let failure:Error=error;
            copied.deinit();return result,failure;
        }
        copied.push(value);
        if copied.failure!=squid_error::Error.none {
            let result:Id=0;let failure:Error=copied.failure;
            copied.deinit();return result,failure;
        }
    }
    if copied.failure!=squid_error::Error.none {
        let result:Id=0;let failure:Error=copied.failure;
        copied.deinit();return result,failure;
    }
    let identity=squid_check_types::NominalIdentity {node.a,node.b,..};
    if node.tag==squid_check_types::Tag.instance_selection {
        let value,error=self_.destination.instanceSelection(identity,copied.items);
        let result:Id=value;let failure:Error=error;
        copied.deinit();return result,failure;
    } else if node.tag==squid_check_types::Tag.projection {
        let value,error=self_.destination.projection(identity,self_.source.projectionMember(node),copied.items);
        let result:Id=value;let failure:Error=error;
        copied.deinit();return result,failure;
    } else if node.tag==squid_check_types::Tag.nominal {
        let value,error=self_.destination.nominal(identity,copied.items);
        let result:Id=value;let failure:Error=error;
        copied.deinit();return result,failure;
    } else {
        let value,error=self_.destination.product(copied.items);
        let result:Id=value;let failure:Error=error;
        copied.deinit();return result,failure;
    }
}
recursive fn withCopy<C,F>(source:Source,destination:Store&,max_depth:i64,max_nodes:i64,remaining:i64&,observed:i64&,context:C&)->Error {
 var copier,error=initPooled(source,destination,max_depth,max_nodes,false,remaining,observed);if error!=squid_error::Error.none {return error;}let result=F(context,copier);copier.deinit();return result;
}
fn withFrozenCopy<C,F>(source:Source,destination:Store&,max_depth:i64,max_nodes:i64,remaining:i64&,observed:i64&,context:C&)->Error {
 var copier,error=initPooled(source,destination,max_depth,max_nodes,true,remaining,observed);if error!=squid_error::Error.none {return error;}let result=F(context,copier);copier.deinit();return result;
}

fn selectedTypeChildren<S>(source:const S&,node:squid_check_types::Node)->const u32[:] {if node.tag==squid_check_types::Tag.product {return source.list(squid_check_types::List{node.a,node.b});}return source.nominalArguments(node);}
