// Copy open graphs between owners, preserving aliases and freshening binders.
namespace squid_reuse_principal_type_graph;
namespace types = squid_check_types;
namespace err = squid_error;
namespace buffers = squid_support_pooled_buffer;
namespace maps = squid_support_pooled_map;
import std;
import check.types;
import check.effects;
import check.frozen_types;
import check.core;
import support.error;
import support.option;
import support.native;
import support.pooled_map;
import support.pooled_buffer;
type Error = err::Error;
type Id = u32;
type Tag = types::Tag;
type Store = types::Store;
type Source = squid_check_frozen_types::Source;
type Tail = squid_check_effects::Tail;

struct WordMap { count: i64 = 0, slots: dictionary_slot<u32,u32>[:] = default<dictionary_slot<u32,u32>[:]>() }
reusable[] var copy_map_slots:dictionary_slot<u32,u32>[>..]=[];
fn get(self_:const WordMap&,key:u32)->u32? {return maps::get(self_,key);}
fn insert(self_:WordMap&,key:u32,value:u32) {maps::insert(self_,key,value,copy_map_slots);}
fn restore(self_:WordMap&,slots:const dictionary_slot<u32,u32>[:],count:i64) {
 maps::deinit(self_,copy_map_slots);
 if slots.len!=0 {self_.slots=copy_map_slots.alloc_slice(slots.len);for slot,index in slots {self_.slots[index]=slot;}}
 self_.count=count;
}
fn clear(self_:WordMap&) {maps::clear(self_);}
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
 if map_owners.len>=0xffffffff {return Copier {..},Error.out_of_memory;}let generation=squid_native::fresh_owner_id();let at=map_owners.alloc_index(CopyMaps {live:true,generation:generation, ..});let maps:CopyMaps& =map_owners[at];
 return Copier {source,destination,max_depth,max_nodes,frozen,remaining,observed,maps.types,maps.variables,maps.rows,maps.row_variables,maps.labels,(at+1) as u32,generation, ..},Error.none;
}
fn deinit(self_:Copier&) {
 if self_.lease==0 {return;}assert(valid(self_));maps::deinit(self_.types,copy_map_slots);maps::deinit(self_.variables,copy_map_slots);maps::deinit(self_.rows,copy_map_slots);maps::deinit(self_.row_variables,copy_map_slots);maps::deinit(self_.labels,copy_map_slots);let at=self_.lease-1;map_owners[at].live=false;self_=Copier {..};map_owners.free(at);
}
struct Words {storage:u32[:]=default<u32[:]>(),items:u32[:]=default<u32[:]>(),len:i64=0,failure:Error=Error.none}
reusable[] var word_scratch:u32[>..]=[];
fn push(self_:Words&,value:u32) { buffers::pushChecked(self_, value, word_scratch); }
fn append(self_:Words&,values:const u32[:]) { buffers::appendChecked(self_, values, word_scratch); }
fn deinit(self_:Words&) {buffers::deinit(self_,word_scratch);self_.len=0;self_.failure=Error.none;}
struct Fields {storage:types::Field[:]=default<types::Field[:]>(),items:types::Field[:]=default<types::Field[:]>(),len:i64=0,failure:Error=Error.none}
reusable[] var field_scratch:types::Field[>..]=[];
fn push(self_:Fields&,value:types::Field) { buffers::pushChecked(self_, value, field_scratch); }
fn deinit(self_:Fields&) {buffers::deinit(self_,field_scratch);self_.len=0;self_.failure=Error.none;}
fn charge(self_: Copier&) -> Error {
    { let optional_source_23 .= self_.remaining; if optional_source_23 { let remaining .= optional_source_23;
        { let optional_source_22 .= self_.projection_observed; if optional_source_22 { let observed .= optional_source_22;
            let spent = self_.destination.projection_steps - observed;
            if spent > remaining { return Error.type_limit; }
            remaining -= spent; observed = self_.destination.projection_steps;
         } }
        if remaining == 0 { return Error.type_limit; } remaining--;
        if self_.projection_observed != null { self_.destination.projection_limit = self_.destination.projection_steps + remaining; }
     } }
    return Error.none;
}
recursive fn ty(self_: Copier&, original: Id, depth: i64) -> Id, Error {
    assert(valid(self_));
    if self_.frozen {
        match self_.source {
            store store => { let view:const types::Store& =types::canonical(store.lease,store.generation);assert(view.versions.len == 0 && view.effects.versions.len == 0); },
            _ => {},
        }
    }
    if original <= types::never { return original, Error.none; }
    if depth >= self_.max_depth || self_.types.count >= self_.max_nodes { return 0, Error.type_limit; }
    { let optional_source_21 .= self_.types.get(original); if optional_source_21 { let known = optional_source_21; return known, Error.none;  } }
    let charged = self_.charge(); if charged != Error.none { return 0, charged; }
    let root = self_.source.head(original, 0);
    if root != original {
        let result, error = self_.ty(root, depth + 1); if error != Error.none { return 0, error; }
        self_.types.insert(original, result); return result, Error.none;
    }
    let node = self_.source.node(root);
    var result: Id = 0; var failure = Error.none;
    match node.tag {
        bound, rigid, erased_proof, forall, existential => { return 0, Error.type_limit; },
        instance_version => { let value, error = self_.destination.instanceVersion(types::NominalIdentity { node.a, node.b , ..}, node.c); result = value; failure = error; },
        variable => {
            { let optional_source_20 .= self_.variables.get(node.a); if optional_source_20 { let known = optional_source_20; result = known;  }
            else { let value, error = self_.destination.fresh(); if error != Error.none { return 0, error; } self_.variables.insert(node.a, value); result = value; } }
        },
        usage => {
            let payload, error = self_.ty(node.a, depth + 1); if error != Error.none { return 0, error; }
            var region: Id = 0;
            if node.c != 0 { let value, error = self_.ty(node.c, depth + 1); if error != Error.none { return 0, error; } region = value; }
            let value, error = self_.destination.usage(payload, node.b as types::UsageKind, region); result = value; failure = error;
        },
        scoped => {
            let descriptor, error = self_.ty(node.a, depth + 1); if error != Error.none { return 0, error; }
            var identity = types::NominalIdentity { node.b, node.c , ..};
            if node.b == 0 { let value, error = self_.ty(node.c, depth + 1); if error != Error.none { return 0, error; } identity.decl = value; }
            let value, error = self_.destination.scoped(descriptor, identity); result = value; failure = error;
        },
        function => {
            let parameter, e1 = self_.ty(node.a, depth + 1); if e1 != Error.none { return 0, e1; }
            let output, e2 = self_.ty(node.b, depth + 1); if e2 != Error.none { return 0, e2; }
            let row, e3 = self_.row(node.c, depth + 1); if e3 != Error.none { return 0, e3; }
            let value, error = self_.destination.functionWithEffects(parameter, output, row); result = value; failure = error;
        },
        array, list, cursor => {
            let element, error = self_.ty(node.a, depth + 1); if error != Error.none { return 0, error; }
            let value, error = self_.destination.sequence(node.tag, element); result = value; failure = error;
        },
        provider => {
            let operation, e1 = self_.ty(node.a, depth + 1); if e1 != Error.none { return 0, e1; }
            let effects, e2 = self_.row(node.c, depth + 1); if e2 != Error.none { return 0, e2; }
            let value, error = self_.destination.provider(operation, effects); result = value; failure = error;
        },
        resolver => {
            let target, error = self_.ty(node.a, depth + 1); if error != Error.none { return 0, error; }
            let value, error = self_.destination.resolver(target); result = value; failure = error;
        },
        state_provider => {
            let read, e1 = self_.ty(node.a, depth + 1); if e1 != Error.none { return 0, e1; }
            let write, e2 = self_.ty(node.b, depth + 1); if e2 != Error.none { return 0, e2; }
            let state, e3 = self_.ty(node.c, depth + 1); if e3 != Error.none { return 0, e3; }
            let value, error = self_.destination.stateProvider(read, write, state); result = value; failure = error;
        },
        type_constructor => { let value, error = self_.destination.typeConstructor(types::NominalIdentity { node.a, node.b , ..}); result = value; failure = error; },
        record=>{let value,error=self_.copyRecord(node,depth);result=value;failure=error;},
        product,nominal,projection,instance_selection=>{let value,error=self_.copyChildren(node,depth);result=value;failure=error;},
        absent, unit, boolean, unsigned32, floating32, unsigned8, signed32, unsigned64, signed64, floating64, signed8, unsigned16, signed16, never => { assert(false); },
    }
    if failure != Error.none { return 0, failure; } self_.types.insert(original, result); return result, Error.none;
}
fn rowVariable(self_: Copier&, variable: u32) -> Id, Error {
    { let optional_source_19 .= self_.row_variables.get(variable); if optional_source_19 { let known = optional_source_19; return known, Error.none;  } }
    if self_.row_variables.count >= self_.max_nodes { return 0, Error.type_limit; }
    let charged = self_.charge(); if charged != Error.none { return 0, charged; }
    let fresh, error = self_.destination.freshEffects(); if error != Error.none { return 0, error; }
    self_.row_variables.insert(variable, fresh); return fresh, Error.none;
}
recursive fn row(self_: Copier&, original: Id, depth: i64) -> Id, Error {
    assert(valid(self_));
    if original == 0 { return 0, Error.none; }
    if depth >= self_.max_depth || self_.rows.count >= self_.max_nodes { return 0, Error.type_limit; }
    { let optional_source_18 .= self_.rows.get(original); if optional_source_18 { let known = optional_source_18; return known, Error.none;  } }
    let charged = self_.charge(); if charged != Error.none { return 0, charged; }
    var copied=Words {..};
    block {

let source = self_.source.row(original);
    let source_visit_1_count=(self_.source.rowLabels(source.labels)).len;for source_visit_1_index in 0..source_visit_1_count {let operation=(self_.source.rowLabels(source.labels))[source_visit_1_index];
        let value, error = self_.label(operation, depth + 1); if error != Error.none { let __flat_cleanup_2_0_0: Id = 0; let __flat_cleanup_2_0_1: Error = error; block {
copied.deinit();
} return __flat_cleanup_2_0_0,__flat_cleanup_2_0_1; } copied.push(value);if copied.failure!=Error.none {let __flat_cleanup_2_1_0: Id = 0; let __flat_cleanup_2_1_1: Error = copied.failure; block {
copied.deinit();
} return __flat_cleanup_2_1_0,__flat_cleanup_2_1_1;}
    }
    if copied.failure!=Error.none {let __flat_cleanup_2_2_0: Id = 0; let __flat_cleanup_2_2_1: Error = copied.failure; block {
copied.deinit();
} return __flat_cleanup_2_2_0,__flat_cleanup_2_2_1;}
    var result: Id = 0; var failure = Error.none;
    match source.tail {
        closed => { let value, error = self_.destination.effects.row(copied.items, squid_check_effects::Tail.closed); result = value; failure = types::effectError(error); },
        variable variable => {
            let replacement, error = self_.rowVariable(variable.value); if error != Error.none { let __flat_cleanup_2_3_0: Id = 0; let __flat_cleanup_2_3_1: Error = error; block {
copied.deinit();
} return __flat_cleanup_2_3_0,__flat_cleanup_2_3_1; }
            if copied.len == 0 { result = replacement; }
            else {
                let resolved, error = self_.destination.resolveEffects(replacement, 0); if error != Error.none { let __flat_cleanup_2_4_0: Id = 0; let __flat_cleanup_2_4_1: Error = error; block {
copied.deinit();
} return __flat_cleanup_2_4_0,__flat_cleanup_2_4_1; }
                let row = self_.destination.row(resolved); copied.append(self_.destination.rowLabels(resolved));
                if copied.failure!=Error.none {let __flat_cleanup_2_5_0: Id = 0; let __flat_cleanup_2_5_1: Error = copied.failure; block {
copied.deinit();
} return __flat_cleanup_2_5_0,__flat_cleanup_2_5_1;}let value, error = self_.destination.effects.rowAt(copied.items, row.tail, row.cursor); result = value; failure = types::effectError(error);
            }
        },
        formal formal => {
            let ty, error = self_.ty(formal.value, depth + 1); if error != Error.none { let __flat_cleanup_2_6_0: Id = 0; let __flat_cleanup_2_6_1: Error = error; block {
copied.deinit();
} return __flat_cleanup_2_6_0,__flat_cleanup_2_6_1; }
            let value, error = self_.destination.effects.row(copied.items, squid_check_effects::Tail.formal { ty , ..}); result = value; failure = types::effectError(error);
        },
        parameter => { let __flat_cleanup_2_7_0: Id = 0; let __flat_cleanup_2_7_1: Error = Error.type_limit; block {
copied.deinit();
} return __flat_cleanup_2_7_0,__flat_cleanup_2_7_1; },
    }
    if failure != Error.none { let __flat_cleanup_2_8_0: Id = 0; let __flat_cleanup_2_8_1: Error = failure; block {
copied.deinit();
} return __flat_cleanup_2_8_0,__flat_cleanup_2_8_1; } self_.rows.insert(original, result); let __flat_cleanup_2_9_0: Id = result; let __flat_cleanup_2_9_1: Error = Error.none; block {
copied.deinit();
} return __flat_cleanup_2_9_0,__flat_cleanup_2_9_1;


    }
}
recursive fn label(self_: Copier&, original: Id, depth: i64) -> Id, Error {
    assert(valid(self_));
    if depth >= self_.max_depth || self_.labels.count >= self_.max_nodes { return 0, Error.type_limit; }
    { let optional_source_17 .= self_.labels.get(original); if optional_source_17 { let known = optional_source_17; return known, Error.none;  } }
    let charged = self_.charge(); if charged != Error.none { return 0, charged; }
    let operation = self_.source.operation(original); var arguments=Words {..};
    block {

    let source_visit_2_count=(self_.source.list(operation.arguments)).len;for source_visit_2_index in 0..source_visit_2_count {let old=(self_.source.list(operation.arguments))[source_visit_2_index];
        let value, error = self_.ty(old, depth + 1); if error != Error.none { let __flat_cleanup_1_0_0: Id = 0; let __flat_cleanup_1_0_1: Error = error; block {
arguments.deinit();
} return __flat_cleanup_1_0_0,__flat_cleanup_1_0_1; } arguments.push(value);if arguments.failure!=Error.none {let __flat_cleanup_1_1_0: Id = 0; let __flat_cleanup_1_1_1: Error = arguments.failure; block {
arguments.deinit();
} return __flat_cleanup_1_1_0,__flat_cleanup_1_1_1;}
    }
    if arguments.failure!=Error.none {let __flat_cleanup_1_2_0: Id = 0; let __flat_cleanup_1_2_1: Error = arguments.failure; block {
arguments.deinit();
} return __flat_cleanup_1_2_0,__flat_cleanup_1_2_1;}
    var instance = operation.instance;
    if instance.unit == 0 && instance.decl != 0 {
        let value, error = self_.ty(instance.decl, depth + 1); if error != Error.none { let __flat_cleanup_1_3_0: Id = 0; let __flat_cleanup_1_3_1: Error = error; block {
arguments.deinit();
} return __flat_cleanup_1_3_0,__flat_cleanup_1_3_1; } instance.decl = value;
    }
    let result, error = self_.destination.internScopedOperation(operation.identity, instance, arguments.items);
    if error != Error.none { let __flat_cleanup_1_4_0: Id = 0; let __flat_cleanup_1_4_1: Error = error; block {
arguments.deinit();
} return __flat_cleanup_1_4_0,__flat_cleanup_1_4_1; } self_.labels.insert(original, result); let __flat_cleanup_1_5_0: Id = result; let __flat_cleanup_1_5_1: Error = Error.none; block {
arguments.deinit();
} return __flat_cleanup_1_5_0,__flat_cleanup_1_5_1;


    }
}

recursive fn copyRecord(self_:Copier&,node:types::Node,depth:i64)->Id,Error {
    var fields=Fields {..};
    for index in node.b {
        let old=self_.source.recordField(node,index);
        let ty,error=self_.ty(old.ty,depth+1);
        if error!=Error.none {
            let result:Id=0;let failure:Error=error;
            fields.deinit();return result,failure;
        }
        fields.push(types::Field {old.name,ty,..});
        if fields.failure!=Error.none {
            let result:Id=0;let failure:Error=fields.failure;
            fields.deinit();return result,failure;
        }
    }
    if fields.failure!=Error.none {
        let result:Id=0;let failure:Error=fields.failure;
        fields.deinit();return result,failure;
    }
    let value,error=self_.destination.record(fields.items);
    let result:Id=value;let failure:Error=error;
    fields.deinit();return result,failure;
}

recursive fn copyChildren(self_:Copier&,node:types::Node,depth:i64)->Id,Error {
    let children=selectedTypeChildren(self_.source,node);
    var copied=Words {..};
    for child in children {
        let value,error=self_.ty(child,depth+1);
        if error!=Error.none {
            let result:Id=0;let failure:Error=error;
            copied.deinit();return result,failure;
        }
        copied.push(value);
        if copied.failure!=Error.none {
            let result:Id=0;let failure:Error=copied.failure;
            copied.deinit();return result,failure;
        }
    }
    if copied.failure!=Error.none {
        let result:Id=0;let failure:Error=copied.failure;
        copied.deinit();return result,failure;
    }
    let identity=types::NominalIdentity {node.a,node.b,..};
    if node.tag==types::Tag.instance_selection {
        let value,error=self_.destination.instanceSelection(identity,copied.items);
        let result:Id=value;let failure:Error=error;
        copied.deinit();return result,failure;
    } else if node.tag==types::Tag.projection {
        let value,error=self_.destination.projection(identity,self_.source.projectionMember(node),copied.items);
        let result:Id=value;let failure:Error=error;
        copied.deinit();return result,failure;
    } else if node.tag==types::Tag.nominal {
        let value,error=self_.destination.nominal(identity,copied.items);
        let result:Id=value;let failure:Error=error;
        copied.deinit();return result,failure;
    } else {
        let value,error=self_.destination.product(copied.items);
        let result:Id=value;let failure:Error=error;
        copied.deinit();return result,failure;
    }
}

fn selectedTypeChildren<S>(source:const S&,node:types::Node)->const u32[:] {if node.tag==types::Tag.product {return source.list(types::List{node.a,node.b});}return source.nominalArguments(node);}
