// Bounds precede every indexed read. Enum payloads are typed; wire codecs check ordinals.
namespace squid_check_frozen_core_validation;
namespace core = squid_check_core;
namespace storage = squid_check_storage_types;
namespace types = squid_check_types;
namespace iface = squid_reuse_principal_interface;
namespace opt = squid_support;
import reuse.principal_interface;

import backend.collection_ops;
import check.check_packet_owner;
import check.core;
import check.effects;
import check.storage_ops;
import check.storage_types;
import check.typed_staging;
import check.types;
import parse.ast;
import support.error;
import support.option;
import support.structural_adapters;

import std;
import .frozen_core_validation;
import .check;
import support.structural;
type TypeTag = types::Tag;
type CoreTag = core::Tag;
type BindingKind = squid_check_check::Kind;
type ObligationKind = types::ObligationKind;
struct Bounds { m: const Module&, context: Context, scoped_work: i64& }
fn scopedCharge(self_: Bounds) -> Error { { let propagated_error = require(self_.scoped_work != 0); if propagated_error != Error.none { return propagated_error; } } self_.scoped_work--; return Error.none; }
fn allowedOwner(self_: Bounds, unit: u32) -> Error { if self_.context.forbidden_owner.present { { let propagated_error = require(unit != self_.context.forbidden_owner.value); if propagated_error != Error.none { return propagated_error; } } } return Error.none; }
fn owner(self_: Bounds, unit: u32) -> opt::Option<OwnerBounds> {
    if self_.allowedOwner(unit) != Error.none { return opt::none<OwnerBounds>(); }
    if unit == 0 || unit == self_.m.unit { return opt::some(ownerBounds(self_.m)); }
    if unit == 0xffffffff { return opt::none<OwnerBounds>(); }
    for ref in self_.context.units { if ref.value.unit == unit { return opt::some(ownerBounds(ref.value)); } } return opt::none<OwnerBounds>();
}
fn identity(self_: Bounds, value: types::NominalIdentity, optional: bool) -> Error {
    if value.unit == 0 && value.decl == 0 { return require(optional); } { let propagated_error = require(value.decl != 0); if propagated_error != Error.none { return propagated_error; } }
    if value.unit == 0xffffffff { return require((value.decl >= 1 && value.decl <= 6) ||
        types::isTupleFields(value.unit,value.decl) ||
        storage::identity(value.unit,value.decl).present ||
        storage::isLengthLiteral(value.unit,value.decl) ||
        storage::isLenOp(value.unit,value.decl) ||
        storage::isDomainWord(value.unit,value.decl) ||
        value.decl == storage::int_domain ||
        value.decl == storage::str_domain ||
        value.decl == storage::domain_seg); }
    { let propagated_error = require(self_.owner(value.unit).present); if propagated_error != Error.none { return propagated_error; } }
    if value.unit != 0 && value.decl & types::opaque_name_bit != 0 { { let propagated_error = self_.symbol(value.decl & ~types::opaque_name_bit,false); if propagated_error != Error.none { return propagated_error; } } } return Error.none;
}
fn symbol(self_: Bounds, value: u32, optional: bool) -> Error { if value == 0 { return require(optional); } if self_.context.symbol_count.present { { let propagated_error = index(self_.context.symbol_count.value,value); if propagated_error != Error.none { return propagated_error; } } } return Error.none; }
fn span(self_: Bounds, value: core::Span) -> Error { { let propagated_error = require(value.start <= value.end); if propagated_error != Error.none { return propagated_error; } } if self_.context.source_length.present { { let propagated_error = require(value.end <= self_.context.source_length.value); if propagated_error != Error.none { return propagated_error; } } } return Error.none; }
fn ty(self_: Bounds,value: u32) -> Error { return index(self_.m.types.nodes.len,value); }
fn row(self_: Bounds,value: u32) -> Error { if value == 0 && self_.m.types.effects.rows.len == 0 { return Error.none; } return index(self_.m.types.effects.rows.len,value); }
fn label(self_: Bounds,value: u32) -> Error { return requiredIndex(self_.m.types.operations.len,value); }
fn node(self_: Bounds,value: u32,optional: bool) -> Error { if value == 0 { return require(optional); } return index(self_.m.nodes.len,value); }
fn binding(self_: Bounds,value: u32,optional: bool) -> Error { if value == 0 { return require(optional); } return index(self_.m.bindings.len,value); }
fn bindingRef(self_: Bounds,value: core::BindingRef,optional: bool) -> Error { if value.binding == 0 { return require(optional && value.unit == 0); } let producer = self_.owner(value.unit); { let propagated_error = require(producer.present); if propagated_error != Error.none { return propagated_error; } } return requiredIndex(producer.value.binding_count,value.binding); }
fn listTypes(self_: Bounds,value: types::List) -> Error { { let propagated_error = range(self_.m.types.extra.len,value.start,value.len); if propagated_error != Error.none { return propagated_error; } } for id in self_.m.types.extra[value.start..value.start+value.len] { { let propagated_error = self_.ty(id); if propagated_error != Error.none { return propagated_error; } } } return Error.none; }
fn listRows(self_: Bounds,value: types::List) -> Error { { let propagated_error = range(self_.m.types.extra.len,value.start,value.len); if propagated_error != Error.none { return propagated_error; } } for id in self_.m.types.extra[value.start..value.start+value.len] { { let propagated_error = index(self_.m.types.effects.variable_count,id); if propagated_error != Error.none { return propagated_error; } } } return Error.none; }
fn listNodes(self_: Bounds,value: core::List) -> Error { { let propagated_error = range(self_.m.extra.len,value.start,value.len); if propagated_error != Error.none { return propagated_error; } } for id in self_.m.extra[value.start..value.start+value.len] { { let propagated_error = self_.node(id,false); if propagated_error != Error.none { return propagated_error; } } } return Error.none; }
fn listBindings(self_: Bounds,value: core::List) -> Error { { let propagated_error = range(self_.m.extra.len,value.start,value.len); if propagated_error != Error.none { return propagated_error; } } for id in self_.m.extra[value.start..value.start+value.len] { { let propagated_error = self_.binding(id,false); if propagated_error != Error.none { return propagated_error; } } } return Error.none; }
fn listPatterns(self_: Bounds,value: core::List) -> Error { { let propagated_error = range(self_.m.extra.len,value.start,value.len); if propagated_error != Error.none { return propagated_error; } } for id in self_.m.extra[value.start..value.start+value.len] { { let propagated_error = requiredIndex(self_.m.patterns.len,id); if propagated_error != Error.none { return propagated_error; } } } return Error.none; }
fn scheme(self_: Bounds,value: types::Scheme) -> Error {
    { let propagated_error = self_.ty(value.root); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.listTypes(value.variables); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.listRows(value.row_variables); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.listRows(value.closed_rows); if propagated_error != Error.none { return propagated_error; } }
    { let propagated_error = require(value.generative.len <= 32 && value.generative.len % 2 == 0); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.listTypes(value.generative); if propagated_error != Error.none { return propagated_error; } } let binders = self_.m.types.list(value.generative);
    for ordinal in 0..binders.len/2 { let selected = self_.m.types.node(binders[ordinal*2+1]); { let propagated_error = require(self_.m.types.node(binders[ordinal*2]).tag == types::Tag.function && selected.tag == types::Tag.scoped && selected.b == 0); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.ty(selected.c); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = require(self_.m.types.node(selected.c).tag == types::Tag.instance_selection); if propagated_error != Error.none { return propagated_error; } } }
    return range(self_.m.obligations.len,value.obligations.start,value.obligations.len);
}
fn publicSlots(self_: Bounds,public: types::List,quantified: types::List,rows: bool) -> Error {
    if rows { { let propagated_error = self_.listRows(public); if propagated_error != Error.none { return propagated_error; } } } else { { let propagated_error = self_.listTypes(public); if propagated_error != Error.none { return propagated_error; } } }
    let quantifiers = self_.m.types.list(quantified); var next: i64=0;
    for slot in self_.m.types.list(public) { if !rows { { let propagated_error = require(self_.m.types.node(slot).tag == types::Tag.variable); if propagated_error != Error.none { return propagated_error; } } } while next < quantifiers.len && quantifiers[next] != slot { next++; } { let propagated_error = require(next < quantifiers.len); if propagated_error != Error.none { return propagated_error; } } next++; } return Error.none;
}
fn parameter(self_: Bounds,value: core::Parameter) -> Error { { let propagated_error = self_.binding(value.binding,true); if propagated_error != Error.none { return propagated_error; } } if value.binding != 0 { let kind = self_.m.bindings[value.binding].kind; { let propagated_error = require(kind == iface::Kind.parameter || kind == iface::Kind.local); if propagated_error != Error.none { return propagated_error; } } } { let propagated_error = self_.ty(value.ty); if propagated_error != Error.none { return propagated_error; } } return self_.span(value.span); }
fn control(self_: Bounds,value: u32,request: bool,optional: bool) -> Error { { let propagated_error = self_.node(value,optional); if propagated_error != Error.none { return propagated_error; } } if value == 0 { return Error.none; } let tag = self_.m.nodes[value].tag; if request { return require(tag == core::Tag.loop_); } return require(tag == core::Tag.block_); }
fn updateStep(self_: Bounds,value: core::UpdateStep) -> Error {
    { let propagated_error = self_.ty(value.source_type); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.ty(value.result_type); if propagated_error != Error.none { return propagated_error; } }
    match value.kind { field => { { let propagated_error = index(self_.m.projections.len,value.projection); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = require(value.index == 0); if propagated_error != Error.none { return propagated_error; } } }, comptime_field => { let err=self_.binding(value.projection,false); if err!=Error.none {return err;} return require(value.index==0); }, index => { { let propagated_error = self_.node(value.index,false); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = require(value.projection == 0); if propagated_error != Error.none { return propagated_error; } } } } return Error.none;
}
fn types(self_: Bounds) -> Error {
    let m .= self_.m; { let propagated_error = require(m.types.nodes.len >= types::builtin_count); if propagated_error != Error.none { return propagated_error; } }
    let builtins=[types::Tag.absent,types::Tag.unit,types::Tag.boolean,types::Tag.unsigned32,types::Tag.floating32,types::Tag.unsigned8,types::Tag.signed32,types::Tag.unsigned64,types::Tag.signed64,types::Tag.floating64,types::Tag.signed8,types::Tag.unsigned16,types::Tag.signed16,types::Tag.never];
    for value,id in m.types.nodes {
        if id < builtins.len { { let propagated_error = require(value.tag == builtins[id] && value.a == 0 && value.b == 0 && value.c == 0); if propagated_error != Error.none { return propagated_error; } } } else { { let propagated_error = require(value.tag != types::Tag.absent); if propagated_error != Error.none { return propagated_error; } } }
        match value.tag {
            erased_proof => { return Error.invalid_artifact; },
            usage => { { let propagated_error = self_.ty(value.a); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = require(value.b == squid_parse_ast::usagekind_own && value.c == 0); if propagated_error != Error.none { return propagated_error; } } },
            bound,forall,existential,rigid => { return Error.invalid_artifact; },
            instance_version => { { let propagated_error = require(value.a != 0 && value.b != 0 && value.b < 0x04000000 && value.c < 16); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = require(self_.owner(value.a).present); if propagated_error != Error.none { return propagated_error; } } },
            instance_selection => {
                { let propagated_error = self_.allowedOwner(value.a); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = require(value.a != 0 && value.b != 0); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = index(m.types.extra.len,value.c); if propagated_error != Error.none { return propagated_error; } } let count = m.types.extra[value.c]; { let propagated_error = require(count == 2 || count == 3); if propagated_error != Error.none { return propagated_error; } }
                if count == 2 { { let propagated_error = require(value.a == m.unit); if propagated_error != Error.none { return propagated_error; } } } { let propagated_error = require(value.c != 0xffffffff); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.listTypes(types::List{value.c+1,count, ..}); if propagated_error != Error.none { return propagated_error; } }
                let children=m.types.nominalArguments(value); for choice in children[..2] { { let propagated_error = require(m.types.node(choice).tag == types::Tag.scoped); if propagated_error != Error.none { return propagated_error; } } } if count == 3 { { let propagated_error = require(m.types.node(children[2]).tag == types::Tag.instance_version); if propagated_error != Error.none { return propagated_error; } } }
            },
            scoped => { { let propagated_error = self_.ty(value.a); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = require(m.types.node(value.a).tag == types::Tag.nominal && value.c != 0); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.scopedInstance(types::NominalIdentity{value.b,value.c, ..}); if propagated_error != Error.none { return propagated_error; } } },
            absent,unit,boolean,unsigned32,floating32,unsigned8,signed32,unsigned64,signed64,floating64,signed8,unsigned16,signed16,never => {if id>=builtins.len {return Error.invalid_artifact;}},
            variable => {},
            function => { { let propagated_error = self_.ty(value.a); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.ty(value.b); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.row(value.c); if propagated_error != Error.none { return propagated_error; } } },
            product => { { let propagated_error = self_.listTypes(types::List{value.a,value.b, ..}); if propagated_error != Error.none { return propagated_error; } } },
            record => { let count=value.b as i64*2; { let propagated_error = require(value.a <= m.types.extra.len && count <= m.types.extra.len-value.a); if propagated_error != Error.none { return propagated_error; } } for field in 0..value.b { let name=m.types.extra[value.a+field*2]; { let propagated_error = self_.symbol(name,false); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = hasFieldSpelling(m,name); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.ty(m.types.extra[value.a+field*2+1]); if propagated_error != Error.none { return propagated_error; } } } },
            nominal,projection => {
                { let propagated_error = self_.identity(types::NominalIdentity{value.a,value.b, ..},false); if propagated_error != Error.none { return propagated_error; } }
                { let propagated_error = index(m.types.extra.len,value.c); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = require(value.c != 0xffffffff); if propagated_error != Error.none { return propagated_error; } } let start=value.c+1; let count=m.types.extra[value.c]; { let propagated_error = self_.listTypes(types::List{start,count, ..}); if propagated_error != Error.none { return propagated_error; } }
                if value.tag == types::Tag.projection { { let propagated_error = require(count <= 0xffffffff-start); if propagated_error != Error.none { return propagated_error; } } let slot=start+count; { let propagated_error = index(m.types.extra.len,slot); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.symbol(m.types.extra[slot],false); if propagated_error != Error.none { return propagated_error; } }
                    if types::isTupleFields(value.a,value.b) {
                        if !types::validTupleFieldsArguments(m.types.nodes,m.types.nominalArguments(value)) {
                            return Error.invalid_artifact;
                        }
                        continue;
                    }
                    var declared=false;
                    for contract in m.contracts { if contract.identity.unit != value.a || contract.identity.decl != value.b { continue; } { let propagated_error = require(contract.parameters.len == count); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = range(m.contract_members.len,contract.members.start,contract.members.len); if propagated_error != Error.none { return propagated_error; } }
                        for member in m.contract_members[contract.members.start..contract.members.start+contract.members.len] { if member.name == m.types.extra[slot] && member.kind != iface::ContractMemberKind.value { declared=true; } }
                    } { let propagated_error = require(declared); if propagated_error != Error.none { return propagated_error; } }
                }
            },
            type_constructor => { { let propagated_error = self_.identity(types::NominalIdentity{value.a,value.b, ..},false); if propagated_error != Error.none { return propagated_error; } } },
            array,list,cursor,resolver => { { let propagated_error = self_.ty(value.a); if propagated_error != Error.none { return propagated_error; } } },
            provider => { { let propagated_error = self_.ty(value.a); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.row(value.c); if propagated_error != Error.none { return propagated_error; } } },
            state_provider => { { let propagated_error = self_.ty(value.a); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.ty(value.b); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.ty(value.c); if propagated_error != Error.none { return propagated_error; } } },
        }
    }
    { let propagated_error = require(m.types.effects.variable_count <= squid_check_effects::formal_key_bit); if propagated_error != Error.none { return propagated_error; } }
    for value,id in m.types.effects.rows {
        { let propagated_error = range(m.types.effects.labels.len,value.labels.start,value.labels.len); if propagated_error != Error.none { return propagated_error; } } for label in m.types.effects.labels[value.labels.start..value.labels.start+value.labels.len] { { let propagated_error = self_.label(label); if propagated_error != Error.none { return propagated_error; } } }
        match value.tail { closed,parameter => {}, formal formal => { { let propagated_error = self_.ty(formal.value); if propagated_error != Error.none { return propagated_error; } } let leaf=m.types.node(formal.value); { let propagated_error = require(leaf.tag == types::Tag.bound && leaf.b == 1 && leaf.c == 0); if propagated_error != Error.none { return propagated_error; } } }, variable v => { { let propagated_error = index(m.types.effects.variable_count,v.value); if propagated_error != Error.none { return propagated_error; } } } }
        if id == 0 { { let propagated_error = require(value.labels.len == 0 && value.tail == squid_check_effects::Tail.closed); if propagated_error != Error.none { return propagated_error; } } }
    }
    for label in m.types.effects.labels { { let propagated_error = self_.label(label); if propagated_error != Error.none { return propagated_error; } } } { let propagated_error = require(m.types.operations.len >= 2); if propagated_error != Error.none { return propagated_error; } }
    for value,id in m.types.operations {
        { let propagated_error = self_.scopedInstance(value.instance); if propagated_error != Error.none { return propagated_error; } } if value.identity.unit == 0 { { let propagated_error = require(value.instance.unit == 0 && value.instance.decl == 0); if propagated_error != Error.none { return propagated_error; } } }
        { let propagated_error = self_.identity(value.identity,id==0); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.listTypes(value.arguments); if propagated_error != Error.none { return propagated_error; } }
        if id == 0 { { let propagated_error = require(value.identity.unit == 0 && value.identity.decl == 0 && value.arguments.len == 0); if propagated_error != Error.none { return propagated_error; } } }
        if id == types::foreign_operation { { let propagated_error = require(value.identity.unit == 0 && value.identity.decl == 1 && value.arguments.len == 0); if propagated_error != Error.none { return propagated_error; } } }
    } return Error.none;
}
fn scopedInstance(self_: Bounds,instance: types::NominalIdentity) -> Error {
    let m .= self_.m; if instance.decl == 0 { return require(instance.unit == 0); }
    if instance.unit == 0 {
        { let propagated_error = self_.ty(instance.decl); if propagated_error != Error.none { return propagated_error; } } let region=m.types.node(instance.decl); if region.tag == types::Tag.instance_selection || (region.tag == types::Tag.bound && region.b == 2) { return Error.none; } { let propagated_error = require(region.tag == types::Tag.variable); if propagated_error != Error.none { return propagated_error; } }
        for binding in m.bindings { { let propagated_error = self_.scopedCharge(); if propagated_error != Error.none { return propagated_error; } } if binding.kind != iface::Kind.parameter || binding.ty >= m.types.nodes.len { continue; } let input=m.types.node(binding.ty); if input.tag == types::Tag.scoped && input.b == 0 && input.c == instance.decl { return Error.none; } }
        for definition,binding_id in m.bindings {
            { let propagated_error = self_.scopedCharge(); if propagated_error != Error.none { return propagated_error; } } if definition.kind == iface::Kind.global && definition.body_id != 0 { { let propagated_error = index(m.bodies.len,definition.body_id); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = require(m.bodies[definition.body_id].binding == binding_id); if propagated_error != Error.none { return propagated_error; } } }
            else if definition.kind == iface::Kind.local && definition.initializer != 0 { { let propagated_error = self_.node(definition.initializer,false); if propagated_error != Error.none { return propagated_error; } } } else { continue; }
            { let propagated_error = range(m.types.extra.len,definition.scheme.variables.start,definition.scheme.variables.len); if propagated_error != Error.none { return propagated_error; } } for variable in m.types.list(definition.scheme.variables) { { let propagated_error = self_.scopedCharge(); if propagated_error != Error.none { return propagated_error; } } if variable == instance.decl { return Error.none; } }
        } return Error.invalid_artifact;
    }
    { let propagated_error = require(instance.unit == m.unit); if propagated_error != Error.none { return propagated_error; } }
    return Error.invalid_artifact;
}
fn catalogs(self_: Bounds) -> Error {
    let m .= self_.m;
    for value,id in m.bindings {
        { let propagated_error = self_.ty(value.ty); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.scheme(value.scheme); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.publicSlots(value.public_variables,value.scheme.variables,false); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.publicSlots(value.public_rows,value.scheme.row_variables,true); if propagated_error != Error.none { return propagated_error; } }
        var has_explicit=false;
        for requirement in m.obligations[value.scheme.obligations.start..value.scheme.obligations.start+value.scheme.obligations.len] {
            has_explicit=has_explicit || requirement.explicit; if requirement.kind == types::ObligationKind.callee_use { { let propagated_error = self_.binding(requirement.identity.decl,false); if propagated_error != Error.none { return propagated_error; } } has_explicit=has_explicit || m.bindings[requirement.identity.decl].has_explicit; }
        }
        { let propagated_error = require(value.has_explicit == has_explicit); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.span(value.span); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.node(value.initializer,true); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.bindingRef(value.target,id==0 || value.kind == iface::Kind.local); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = index(m.bodies.len,value.body_id); if propagated_error != Error.none { return propagated_error; } }
        if id != 0 && value.kind != iface::Kind.external { { let propagated_error = require((value.target.binding == id || (value.kind == iface::Kind.local && value.target.binding == 0)) && (value.target.unit == 0 || value.target.unit == m.unit)); if propagated_error != Error.none { return propagated_error; } } }
        if value.body_id != 0 { { let propagated_error = require(value.kind == iface::Kind.global && m.bodies[value.body_id].binding == id); if propagated_error != Error.none { return propagated_error; } } }
    }
    for value,id in m.bodies {
        if value.lent_result != core::not_borrowed && self_.loanGraph(value.lent_result) != Error.none { return Error.invalid_artifact; }
        { let propagated_error = self_.binding(value.binding,id==0); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.node(value.root,id==0); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.scheme(value.scheme); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.listRows(value.closed_rows); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.span(value.span); if propagated_error != Error.none { return propagated_error; } }
        { let propagated_error = range(m.parameters.len,value.parameters.start,value.parameters.len); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = range(m.names.len,value.export_name.start,value.export_name.len); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = range(m.names.len,value.declaration_name.start,value.declaration_name.len); if propagated_error != Error.none { return propagated_error; } }
        if id == 0 { { let propagated_error = require(value.binding == 0 && value.root == 0 && value.parameters.len == 0 && !value.exported && !value.runtime && !value.is_function && !value.is_kernel); if propagated_error != Error.none { return propagated_error; } } }
        else { { let propagated_error = require(m.bindings[value.binding].body_id == id && squid_structural::equal(value.scheme,m.bindings[value.binding].scheme)); if propagated_error != Error.none { return propagated_error; } } }
        if !value.is_function { { let propagated_error = require(value.parameters.len == 0); if propagated_error != Error.none { return propagated_error; } } } if value.exported { { let propagated_error = require(value.export_name.len != 0); if propagated_error != Error.none { return propagated_error; } } }
    }
    for value in m.parameters { { let propagated_error = self_.parameter(value); if propagated_error != Error.none { return propagated_error; } } } for value in m.references { { let propagated_error = self_.bindingRef(value,false); if propagated_error != Error.none { return propagated_error; } } }
    for value in m.calls { { let propagated_error = self_.bindingRef(value.target,false); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.ty(value.callee_type); if propagated_error != Error.none { return propagated_error; } } }
    for value in m.merges { { let propagated_error = self_.node(value.node,false); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.binding(value.result,false); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.binding(value.then_binding,false); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.binding(value.else_binding,false); if propagated_error != Error.none { return propagated_error; } } }
    for value,id in m.merge_ranges { { let propagated_error = range(m.merges.len,value.start,value.len); if propagated_error != Error.none { return propagated_error; } } for merge in m.merges[value.start..value.start+value.len] { { let propagated_error = require(merge.node == id); if propagated_error != Error.none { return propagated_error; } } } }
    for value in m.obligations {
        { let propagated_error = self_.ty(value.ty); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.ty(value.result); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.ty(value.other); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.ty(value.signature); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.symbol(value.name,true); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.identity(value.identity,true); if propagated_error != Error.none { return propagated_error; } }
        if value.kind == types::ObligationKind.callee_use {
            { let propagated_error = require(value.identity.unit == 0 || value.identity.unit == m.unit); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.binding(value.identity.decl,false); if propagated_error != Error.none { return propagated_error; } } let callee=m.bindings[value.identity.decl];
            { let propagated_error = range(m.types.extra.len,callee.public_variables.start,callee.public_variables.len); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = range(m.types.extra.len,callee.public_rows.start,callee.public_rows.len); if propagated_error != Error.none { return propagated_error; } } let product=m.types.node(value.ty); { let propagated_error = require(product.tag == types::Tag.product); if propagated_error != Error.none { return propagated_error; } }
            { let propagated_error = require(product.b as i64 == callee.public_variables.len as i64+callee.public_rows.len as i64); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = range(m.types.extra.len,product.a,product.b); if propagated_error != Error.none { return propagated_error; } } let parts=m.types.extra[product.a..product.a+product.b];
            for part in parts[callee.public_variables.len..] { { let propagated_error = self_.ty(part); if propagated_error != Error.none { return propagated_error; } } let carrier=m.types.node(part); { let propagated_error = require(carrier.tag == types::Tag.function && carrier.a == types::unit && carrier.b == types::unit); if propagated_error != Error.none { return propagated_error; } } }
        }
        { let propagated_error = self_.span(value.span); if propagated_error != Error.none { return propagated_error; } }
        if value.qualification_span.present { let s=value.qualification_span.value; { let propagated_error = require(s.start <= s.end); if propagated_error != Error.none { return propagated_error; } } if value.qualification_unit == 0 || value.qualification_unit == m.unit { { let propagated_error = self_.span(s); if propagated_error != Error.none { return propagated_error; } } } else { { let propagated_error = require(self_.owner(value.qualification_unit).present); if propagated_error != Error.none { return propagated_error; } } } }
        else { { let propagated_error = require(value.qualification_unit == 0); if propagated_error != Error.none { return propagated_error; } } } { let propagated_error = range(m.names.len,value.diagnostic_name.start,value.diagnostic_name.len); if propagated_error != Error.none { return propagated_error; } }
    }
    { let propagated_error = require(m.implementations.len <= 4096); if propagated_error != Error.none { return propagated_error; } }
    for implementation in m.implementations {
        { let propagated_error = self_.identity(implementation.identity,false); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.identity(implementation.contract,false); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.symbol(implementation.name,false); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = require(implementation.declaration == 0 && implementation.identity.decl == (types::opaque_name_bit | implementation.name)); if propagated_error != Error.none { return propagated_error; } }
        { let propagated_error = self_.listTypes(implementation.head); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.listTypes(implementation.variables); if propagated_error != Error.none { return propagated_error; } } for root in m.types.list(implementation.variables) { { let propagated_error = require(m.types.node(root).tag == types::Tag.variable); if propagated_error != Error.none { return propagated_error; } } }
        { let propagated_error = range(m.types.extra.len,implementation.parameter_names.start,implementation.parameter_names.len); if propagated_error != Error.none { return propagated_error; } } for name in m.types.list(implementation.parameter_names) { { let propagated_error = self_.symbol(name,false); if propagated_error != Error.none { return propagated_error; } } }
        { let propagated_error = range(m.types.extra.len,implementation.row_parameter_names.start,implementation.row_parameter_names.len); if propagated_error != Error.none { return propagated_error; } } for name in m.types.list(implementation.row_parameter_names) { { let propagated_error = self_.symbol(name,false); if propagated_error != Error.none { return propagated_error; } } }
        { let propagated_error = require(implementation.parameter_names.len == implementation.variables.len && implementation.row_parameter_names.len == implementation.row_variables.len && implementation.row_parameters.len == implementation.row_variables.len); if propagated_error != Error.none { return propagated_error; } }
        { let propagated_error = range(m.types.extra.len,implementation.row_variables.start,implementation.row_variables.len); if propagated_error != Error.none { return propagated_error; } } for variable in m.types.list(implementation.row_variables) { { let propagated_error = index(m.types.effects.variable_count,variable); if propagated_error != Error.none { return propagated_error; } } }
        { let propagated_error = range(m.types.extra.len,implementation.row_parameters.start,implementation.row_parameters.len); if propagated_error != Error.none { return propagated_error; } } for row_id in m.types.list(implementation.row_parameters) { { let propagated_error = index(m.types.effects.rows.len,row_id); if propagated_error != Error.none { return propagated_error; } } }
        { let propagated_error = range(m.obligations.len,implementation.predicates.start,implementation.predicates.len); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = range(m.implementation_members.len,implementation.members.start,implementation.members.len); if propagated_error != Error.none { return propagated_error; } }
    }
    for member in m.implementation_members { { let propagated_error = self_.symbol(member.name,false); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.ty(member.root); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = require(member.root != 0); if propagated_error != Error.none { return propagated_error; } } if member.kind == iface::ImplementationMemberKind.type_ { { let propagated_error = require(member.target.unit == 0 && member.target.binding == 0); if propagated_error != Error.none { return propagated_error; } } } else { { let propagated_error = self_.bindingRef(core::BindingRef{member.target.unit,member.target.binding, ..},false); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = require(m.types.node(member.root).tag == types::Tag.function); if propagated_error != Error.none { return propagated_error; } } } }
    for template in m.member_templates { { let propagated_error = self_.binding(template.binding,false); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.identity(template.contract,false); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.symbol(template.name,false); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.listTypes(template.arguments); if propagated_error != Error.none { return propagated_error; } } }
    for contract in m.contracts {
        { let propagated_error = self_.identity(contract.identity,false); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.symbol(contract.name,false); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.listTypes(contract.parameters); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.listTypes(contract.variables); if propagated_error != Error.none { return propagated_error; } } for id in m.types.list(contract.variables) { { let propagated_error = require(m.types.node(id).tag == types::Tag.variable); if propagated_error != Error.none { return propagated_error; } } }
        { let propagated_error = range(m.types.extra.len,contract.row_variables.start,contract.row_variables.len); if propagated_error != Error.none { return propagated_error; } } for variable in m.types.list(contract.row_variables) { { let propagated_error = index(m.types.effects.variable_count,variable); if propagated_error != Error.none { return propagated_error; } } }
        { let propagated_error = range(m.types.extra.len,contract.row_parameters.start,contract.row_parameters.len); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = range(m.types.extra.len,contract.row_parameter_names.start,contract.row_parameter_names.len); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = require(contract.row_parameters.len == contract.row_parameter_names.len); if propagated_error != Error.none { return propagated_error; } }
        for row_id in m.types.list(contract.row_parameters) {
            { let propagated_error = index(m.types.effects.rows.len,row_id); if propagated_error != Error.none { return propagated_error; } } let value=m.types.effects.rows[row_id]; { let propagated_error = require(value.labels.len == 0); if propagated_error != Error.none { return propagated_error; } } var bound=false;
            match value.tail { variable tail => { for variable in m.types.list(contract.row_variables) { if variable == tail.value { bound=true; break; } } }, _ => { return Error.invalid_artifact; } } { let propagated_error = require(bound); if propagated_error != Error.none { return propagated_error; } }
        }
        for name,ordinal in m.types.list(contract.row_parameter_names) { { let propagated_error = self_.symbol(name,false); if propagated_error != Error.none { return propagated_error; } } for previous in m.types.list(contract.row_parameter_names)[..ordinal] { { let propagated_error = require(name != previous); if propagated_error != Error.none { return propagated_error; } } } }
        { let propagated_error = range(m.obligations.len,contract.predicates.start,contract.predicates.len); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = range(m.contract_members.len,contract.members.start,contract.members.len); if propagated_error != Error.none { return propagated_error; } } var requires_implementation=false;
        for member,ordinal in m.contract_members[contract.members.start..contract.members.start+contract.members.len] {
            { let propagated_error = self_.identity(member.contract,false); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = require(member.contract == contract.identity); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.symbol(member.name,false); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.ty(member.root); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = require((member.kind == iface::ContractMemberKind.abstract_type) == (member.root == 0)); if propagated_error != Error.none { return propagated_error; } }
            if member.kind == iface::ContractMemberKind.value { { let propagated_error = require(m.types.node(member.root).tag == types::Tag.function); if propagated_error != Error.none { return propagated_error; } } }
            for old in m.contract_members[contract.members.start..contract.members.start+ordinal] { { let propagated_error = require(old.name != member.name); if propagated_error != Error.none { return propagated_error; } } } requires_implementation=requires_implementation || member.kind != iface::ContractMemberKind.defined_type;
        } { let propagated_error = require(requires_implementation == contract.requires_implementation); if propagated_error != Error.none { return propagated_error; } }
    }
    return self_.executableCatalogs();
}
fn executableCatalogs(self_: Bounds) -> Error {
    let m .= self_.m;
    for value,id in m.nominals {
        { let propagated_error = require(!value.affine && !value.has_usage); if propagated_error != Error.none { return propagated_error; } }
        if value.identity.unit != 0 && value.identity.unit != 0xffffffff { { let propagated_error = require(value.is_opaque == (value.identity.decl & types::opaque_name_bit != 0)); if propagated_error != Error.none { return propagated_error; } } }
        { let propagated_error = range(m.names.len,value.diagnostic_name.start,value.diagnostic_name.len); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = range(m.names.len,value.diagnostic_origin.start,value.diagnostic_origin.len); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.identity(value.identity,id==0); if propagated_error != Error.none { return propagated_error; } }
        { let propagated_error = self_.listTypes(value.parameters); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.listTypes(value.variables); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = range(m.extra.len,value.constructors.start,value.constructors.len); if propagated_error != Error.none { return propagated_error; } }
        for constructor in m.extra[value.constructors.start..value.constructors.start+value.constructors.len] { { let propagated_error = requiredIndex(m.constructors.len,constructor); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = require(m.constructors[constructor].nominal == id); if propagated_error != Error.none { return propagated_error; } } }
    }
    for value in m.operation_names {
        { let propagated_error = self_.identity(value.identity,false); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = range(m.names.len,value.diagnostic_name.start,value.diagnostic_name.len); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = range(m.names.len,value.diagnostic_origin.start,value.diagnostic_origin.len); if propagated_error != Error.none { return propagated_error; } }
        { let propagated_error = self_.listTypes(value.variables); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.listTypes(value.parameters); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.ty(value.parameter); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.ty(value.result); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = require((value.parameter == 0) == (value.result == 0)); if propagated_error != Error.none { return propagated_error; } }
        if value.parameter == 0 { { let propagated_error = require(value.variables.len == 0 && value.parameters.len == 0); if propagated_error != Error.none { return propagated_error; } } } let variables=m.types.list(value.variables);
        for variable,ordinal in variables { { let propagated_error = require(m.types.node(variable).tag == types::Tag.variable); if propagated_error != Error.none { return propagated_error; } } for previous in variables[..ordinal] { { let propagated_error = require(previous != variable); if propagated_error != Error.none { return propagated_error; } } } }
    }
    for value,id in m.constructors {
        { let propagated_error = self_.identity(value.identity,id==0); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.scheme(value.scheme); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.ty(value.payload); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = index(m.nominals.len,value.nominal); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.symbol(value.name,true); if propagated_error != Error.none { return propagated_error; } }
        if id != 0 { { let propagated_error = require(value.nominal != 0); if propagated_error != Error.none { return propagated_error; } } let nominal=m.nominals[value.nominal]; { let propagated_error = require(value.identity.unit == nominal.identity.unit); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = index(nominal.constructors.len,value.tag); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = require(m.extra[nominal.constructors.start+value.tag] == id); if propagated_error != Error.none { return propagated_error; } } }
    }
    for value in m.type_tags {
        { let propagated_error = self_.identity(value.nominal,false); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.symbol(value.field_name,true); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.node(value.value,true); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.ty(value.ty); if propagated_error != Error.none { return propagated_error; } }
    }
    for value in m.invariants {
        { let propagated_error = requiredIndex(m.nominals.len,value.nominal_index); if propagated_error != Error.none { return propagated_error; } }
        let nominal=m.nominals[value.nominal_index];
        { let propagated_error = index(nominal.constructors.len,value.ctor_tag); if propagated_error != Error.none { return propagated_error; } }
        let ctor=m.constructors[m.extra[nominal.constructors.start+value.ctor_tag]];
        let rec=m.types.nodes[ctor.payload];
        { let propagated_error = require(rec.tag == types::Tag.record && value.cmp_op >= 1 && value.cmp_op <= squid_parse_ast::inv_range && value.rhs_op <= 4 && value.rhs2_shift <= 31); if propagated_error != Error.none { return propagated_error; } }
        if core::isFloatInvariant(value) {
            let valid = value.lhs_slot < rec.b && value.rhs1_slot == 0xffffffff && value.rhs2_slot == 0xffffffff &&
                !value.lhs_is_len && !value.rhs1_is_len && !value.rhs2_is_len && value.lhs_const == 0 &&
                value.rhs_op == 0 && value.rhs2_shift == 0 &&
                m.types.recordField(rec, value.lhs_slot).ty == types::f32_type &&
                squid_parse_ast::validFloatBounds(value.cmp_op, value.rhs1_const, value.rhs2_const);
            let error = require(valid);
            if error != Error.none { return error; }
            continue;
        }
        if value.lhs_slot != 0xffffffff { { let propagated_error = require(value.lhs_slot < rec.b); if propagated_error != Error.none { return propagated_error; } } }
        if value.rhs1_slot != 0xffffffff { { let propagated_error = require(value.rhs1_slot < rec.b); if propagated_error != Error.none { return propagated_error; } } }
        if value.rhs2_slot != 0xffffffff { { let propagated_error = require(value.rhs2_slot < rec.b); if propagated_error != Error.none { return propagated_error; } } }
    }
    for value in m.projections {
        { let propagated_error = self_.span(core::Span{value.diagnostic_point,value.diagnostic_point, ..}); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.identity(value.nominal,true); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.symbol(value.field,true); if propagated_error != Error.none { return propagated_error; } } if value.field != 0 { { let spelling=m.fieldSpelling(value.field); let propagated_error = require(spelling.present); if propagated_error != Error.none { return propagated_error; } } }
        { let propagated_error = self_.ty(value.source_type); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.ty(value.result_type); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = range(m.projection_variants.len,value.variants.start,value.variants.len); if propagated_error != Error.none { return propagated_error; } } let source=m.types.nodes[value.source_type];
        if source.tag == types::Tag.product || source.tag == types::Tag.record { for variant in m.projection_variants[value.variants.start..value.variants.start+value.variants.len] { { let propagated_error = require(variant.field < source.b); if propagated_error != Error.none { return propagated_error; } } } }
    }
    for value in m.projection_variants { { let propagated_error = require(value.field <= 0xffffffff/4); if propagated_error != Error.none { return propagated_error; } } }
    for value,id in m.patterns {
        { let propagated_error = self_.ty(value.ty); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.span(value.span); if propagated_error != Error.none { return propagated_error; } } if id == 0 { { let propagated_error = require(value.tag == core::PatternTag.invalid); if propagated_error != Error.none { return propagated_error; } } } else { { let propagated_error = require(value.tag != core::PatternTag.invalid); if propagated_error != Error.none { return propagated_error; } } }
        match value.tag {
            invalid,wildcard => {},
            constant => { if value.c == 2 { let propagated_error = range(m.extra.len, value.a, 4); if propagated_error != Error.none { return propagated_error; } } },
            bind => { { let propagated_error = self_.binding(value.a,false); if propagated_error != Error.none { return propagated_error; } } }, value => { { let propagated_error = self_.node(value.a,false); if propagated_error != Error.none { return propagated_error; } } },
            product => { { let propagated_error = self_.listPatterns(core::List{value.a,value.b, ..}); if propagated_error != Error.none { return propagated_error; } } },
            collection => { { let propagated_error = self_.listPatterns(core::List{value.a,value.b, ..}); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = require(value.c <= value.b); if propagated_error != Error.none { return propagated_error; } } },
            constructor => { { let propagated_error = requiredIndex(m.constructors.len,value.a); if propagated_error != Error.none { return propagated_error; } } if value.b != 0 { { let propagated_error = requiredIndex(m.patterns.len,value.b); if propagated_error != Error.none { return propagated_error; } } } },
            record_payload => { { let propagated_error = requiredIndex(m.patterns.len,value.b); if propagated_error != Error.none { return propagated_error; } } let record=m.types.nodes[value.ty]; { let propagated_error = require(record.tag == types::Tag.record && value.a == record.b); if propagated_error != Error.none { return propagated_error; } } },
        }
    }
    for value in m.pattern_rows { { let propagated_error = self_.listPatterns(value.patterns); if propagated_error != Error.none { return propagated_error; } } }
    for value in m.match_arms { { let propagated_error = range(m.pattern_rows.len,value.rows.start,value.rows.len); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.node(value.guard_,true); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.node(value.body,true); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.span(value.span); if propagated_error != Error.none { return propagated_error; } } }
    for value in m.matches { { let propagated_error = self_.listNodes(value.inputs); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = range(m.match_arms.len,value.arms.start,value.arms.len); if propagated_error != Error.none { return propagated_error; } } for arm in m.match_arms[value.arms.start..value.arms.start+value.arms.len] { if arm.body == 0 { { let propagated_error = require(value.statement); if propagated_error != Error.none { return propagated_error; } } } for row in m.pattern_rows[arm.rows.start..arm.rows.start+arm.rows.len] { { let propagated_error = require(row.patterns.len == value.inputs.len); if propagated_error != Error.none { return propagated_error; } } } } }
    for value in m.update_steps { { let propagated_error = self_.updateStep(value); if propagated_error != Error.none { return propagated_error; } } }
    for value in m.updates { { let propagated_error = self_.node(value.root,false); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.node(value.value,false); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.binding(value.self_binding,false); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = range(m.extra.len,value.path.start,value.path.len); if propagated_error != Error.none { return propagated_error; } } for projection in m.extra[value.path.start..value.path.start+value.path.len] { { let propagated_error = index(m.projections.len,projection); if propagated_error != Error.none { return propagated_error; } } } { let propagated_error = range(m.update_steps.len,value.selectors.start,value.selectors.len); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = require((value.path.len != 0) != (value.selectors.len != 0)); if propagated_error != Error.none { return propagated_error; } } }
    for value in m.closures { { let propagated_error = self_.binding(value.qualifier,true); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.node(value.body,false); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.parameter(value.parameter); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.listBindings(value.captures); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.ty(value.function_type); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.listRows(value.closed_rows); if propagated_error != Error.none { return propagated_error; } } }
    for value in m.associated { { let propagated_error = self_.identity(value.identity,false); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.symbol(value.member,true); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.bindingRef(value.target,false); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = require(value.member != 0 || value.operator != types::Operator.none); if propagated_error != Error.none { return propagated_error; } } }
    for value in m.primitives { let arity,error=primitiveArity(value); { let propagated_error = require(error == Error.none); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = require(value.arity == arity); if propagated_error != Error.none { return propagated_error; } } }
    for value in m.loops {
        { let propagated_error = self_.node(value.first,value.kind == core::LoopKind.forever); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.node(value.end,value.kind != core::LoopKind.range); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.node(value.body,false); if propagated_error != Error.none { return propagated_error; } } if value.pattern != 0 { { let propagated_error = requiredIndex(m.patterns.len,value.pattern); if propagated_error != Error.none { return propagated_error; } } }
        if value.kind == core::LoopKind.forever { { let propagated_error = require(value.first == 0 && value.end == 0 && value.pattern == 0); if propagated_error != Error.none { return propagated_error; } } } if value.kind == core::LoopKind.array { { let propagated_error = require(value.end == 0); if propagated_error != Error.none { return propagated_error; } } } if value.kind == core::LoopKind.update_ { { let propagated_error = require(value.carries.len >= 1); if propagated_error != Error.none { return propagated_error; } } } { let propagated_error = range(m.loop_carries.len,value.carries.start,value.carries.len); if propagated_error != Error.none { return propagated_error; } }
    }
    for value in m.sparks {
        { let propagated_error = self_.node(value.source,false); if propagated_error != Error.none { return propagated_error; } }
        { let propagated_error = self_.node(value.end,!value.is_range); if propagated_error != Error.none { return propagated_error; } }
        { let propagated_error = requiredIndex(m.patterns.len,value.pattern); if propagated_error != Error.none { return propagated_error; } }
        { let propagated_error = self_.node(value.body,false); if propagated_error != Error.none { return propagated_error; } }
        { let propagated_error = require((value.init == 0) == (value.combine == 0)); if propagated_error != Error.none { return propagated_error; } }
        { let propagated_error = self_.node(value.init,value.init == 0); if propagated_error != Error.none { return propagated_error; } }
        { let propagated_error = self_.node(value.combine,value.combine == 0); if propagated_error != Error.none { return propagated_error; } }
        { let propagated_error = self_.listBindings(value.captures); if propagated_error != Error.none { return propagated_error; } }
    }
    for value in m.kernels {
        { let propagated_error = range(m.names.len,value.name.start,value.name.len); if propagated_error != Error.none { return propagated_error; } }
        { let propagated_error = self_.binding(value.binding,false); if propagated_error != Error.none { return propagated_error; } }
        { let propagated_error = self_.bindingRef(value.prepare_target,!value.has_context); if propagated_error != Error.none { return propagated_error; } }
        { let propagated_error = self_.bindingRef(value.run_target,false); if propagated_error != Error.none { return propagated_error; } }
        { let propagated_error = self_.ty(value.ctx_type); if propagated_error != Error.none { return propagated_error; } }
        { let propagated_error = self_.ty(value.prepared_type); if propagated_error != Error.none { return propagated_error; } }
        { let propagated_error = self_.ty(value.item_type); if propagated_error != Error.none { return propagated_error; } }
        { let propagated_error = self_.ty(value.out_type); if propagated_error != Error.none { return propagated_error; } }
        { let propagated_error = self_.span(value.span); if propagated_error != Error.none { return propagated_error; } }
    }
    for value in m.processes {
        { let propagated_error = range(m.names.len,value.name.start,value.name.len); if propagated_error != Error.none { return propagated_error; } }
        { let propagated_error = self_.binding(value.binding,false); if propagated_error != Error.none { return propagated_error; } }
        { let propagated_error = self_.bindingRef(value.init_target,false); if propagated_error != Error.none { return propagated_error; } }
        { let propagated_error = self_.bindingRef(value.step_target,false); if propagated_error != Error.none { return propagated_error; } }
        { let propagated_error = self_.ty(value.config_type); if propagated_error != Error.none { return propagated_error; } }
        { let propagated_error = self_.ty(value.state_type); if propagated_error != Error.none { return propagated_error; } }
        { let propagated_error = self_.ty(value.cmd_type); if propagated_error != Error.none { return propagated_error; } }
        { let propagated_error = self_.ty(value.reply_type); if propagated_error != Error.none { return propagated_error; } }
        { let propagated_error = self_.span(value.span); if propagated_error != Error.none { return propagated_error; } }
    }
    for value in m.loop_carries { { let propagated_error = self_.binding(value.incoming,false); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.binding(value.iteration,false); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.binding(value.backedge,false); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.binding(value.outgoing,false); if propagated_error != Error.none { return propagated_error; } } }
    for value in m.operation_values {
        { let propagated_error = self_.scopedInstance(value.instance); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.node(value.capability,true); if propagated_error != Error.none { return propagated_error; } } if value.instance.decl != 0 { { let propagated_error = require(value.capability != 0); if propagated_error != Error.none { return propagated_error; } } let capability=m.types.node(m.typeOf(value.capability)); { let propagated_error = require(capability.tag == types::Tag.scoped && capability.b == value.instance.unit && capability.c == value.instance.decl); if propagated_error != Error.none { return propagated_error; } } } else { { let propagated_error = require(value.capability == 0); if propagated_error != Error.none { return propagated_error; } } }
        { let propagated_error = self_.identity(value.identity,false); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.listTypes(value.arguments); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.ty(value.signature); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.node(value.witness,true); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.ty(value.witness_result); if propagated_error != Error.none { return propagated_error; } }
    }
    for value,id in m.handle_effects { { let propagated_error = self_.node(value.node,false); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.ty(value.first); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.ty(value.second); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.row(value.extended); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.row(value.residual); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = require(m.nodes[value.node].tag == core::Tag.handle && m.nodes[value.node].c == id+1); if propagated_error != Error.none { return propagated_error; } } }
    var last_source: u32=0; for value in m.source_names { { let propagated_error = self_.binding(value.binding,false); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = require(value.binding > last_source && m.bindings[value.binding].body_id != 0); if propagated_error != Error.none { return propagated_error; } } if self_.context.source_length.present { { let propagated_error = require(value.point <= self_.context.source_length.value); if propagated_error != Error.none { return propagated_error; } } } last_source=value.binding; }
    var last_runtime: u32=0; for value in m.runtime_names { { let propagated_error = self_.binding(value.binding,false); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = require(value.binding > last_runtime); if propagated_error != Error.none { return propagated_error; } } let body_id=m.bindings[value.binding].body_id; { let propagated_error = require(body_id != 0 && m.bodies[body_id].runtime); if propagated_error != Error.none { return propagated_error; } } if self_.context.source_length.present { { let propagated_error = require(value.point <= self_.context.source_length.value); if propagated_error != Error.none { return propagated_error; } } } last_runtime=value.binding; }
    var last_tag: u32=0; for id in m.tag_calls { { let propagated_error = self_.node(id,false); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = require(id > last_tag && m.nodes[id].tag == core::Tag.apply); if propagated_error != Error.none { return propagated_error; } } last_tag=id; } return Error.none;
}
fn scalarArity(op: core::Op) -> u8,Error {
    match op {
        none => { return 0,Error.invalid_artifact; },
        neg,abs,ceil,floor,trunc,sqrt,
        convert_u32_f32,convert_f32_u32,convert_i32_f32,convert_f32_i32,numeric_convert,
        bit_not,not_,any_true,all_true,bits,from_bits,v128_bitcast,trailing_zeros,leading_zeros,popcnt,crypto_barrier,
        i8x16_splat,i8x16_bitmask,i8x16_popcnt,i8x16_all_true,i16x8_splat,i16x8_extend_low_u,i16x8_extend_high_u,i16x8_extadd_pairwise_u,i16x8_bitmask,i16x8_all_true,i32x4_extadd_pairwise_i16x8_u,i32x4_bitmask,
        i64x2_bitmask,i64x2_extend_low_u,i64x2_extend_high_u => { return 1,Error.none; },
        _ => { return 2,Error.none; },
    }
}
fn primitiveArity(value: core::Primitive) -> u8,Error { if value.kind == core::PrimitiveKind.scalar { return scalarArity(value.op); } return squid_backend_collection_ops::arity(value.array_op),Error.none; }
fn loanTest(self_: Bounds, test: u32, argument: u32) -> Error {
    if self_.node(test, false) != Error.none { return Error.invalid_artifact; }
    let tag = self_.m.node(test).tag;
    let holder = tag == core::Tag.array || tag == core::Tag.record || tag == core::Tag.product || tag == core::Tag.storage || tag == core::Tag.array_op || tag == core::Tag.update;
    if !holder && tag != core::Tag.project && tag != core::Tag.apply && tag != core::Tag.call && tag != core::Tag.associated { return Error.invalid_artifact; }
    return self_.node(argument, !holder && tag != core::Tag.call);
}
// A node, the number of edges and four words for each edge.
fn loanGraph(self_: Bounds, mark: u32) -> Error {
    let m .= self_.m;
    if mark < core::conditional_borrow { return Error.invalid_artifact; }
    let start = mark - core::conditional_borrow;
    if requiredIndex(m.extra.len, start) != Error.none || range(m.extra.len, start + 1, m.extra[start]) != Error.none { return Error.invalid_artifact; }
    let words = m.borrowedIf(mark);
    var at: i64 = 0;
    while at < words.len {
        if self_.node(words[at], false) != Error.none || at + 1 >= words.len { return Error.invalid_artifact; }
        let count = words[at + 1] as i64;
        at += 2;
        if count == 0 || count > (words.len - at) / 4 { return Error.invalid_artifact; }
        // Every state but the first two has an edge that leads to it.
        for index in 0..count {
            let edge = at + index * 4;
            if words[edge] >= loan_states || words[edge + 1] >= loan_states { return Error.invalid_artifact; }
            if words[edge + 2] != 0 && self_.loanTest(words[edge + 2], words[edge + 3]) != Error.none { return Error.invalid_artifact; }
            if words[edge + 2] == 0 && self_.node(words[edge + 3], true) != Error.none { return Error.invalid_artifact; }
        }
        at += count * 4;
    }
    return require(words.len != 0);
}
let loan_states: u32 = 0x20000;
fn borrowMark(self_: Bounds, value: core::Node) -> Error {
    let m .= self_.m;
    let receiver = value.tag == core::Tag.project;
    if value.borrow < core::conditional_borrow { return require((receiver && value.borrow < core::fresh_result) || (value.tag == core::Tag.reference && (value.borrow == core::is_borrowed || value.borrow == core::read_again || value.borrow == core::read_repeatedly || value.borrow == core::read_lent || value.borrow == core::read_plain)) || ((value.tag == core::Tag.bind || value.tag == core::Tag.update) && value.borrow == core::read_plain)); }
    if !receiver && value.tag != core::Tag.call && value.tag != core::Tag.apply && value.tag != core::Tag.update && value.tag != core::Tag.closure && value.tag != core::Tag.associated && value.tag != core::Tag.result_associated {
        return Error.invalid_artifact;
    }
    // A closure is judged like a function.
    if value.tag == core::Tag.closure { return self_.loanGraph(value.borrow); }
    let start = value.borrow - core::conditional_borrow;
    if requiredIndex(m.extra.len, start) != Error.none || range(m.extra.len, start + 1, m.extra[start]) != Error.none {
        return Error.invalid_artifact;
    }
    let words = m.borrowedIf(value.borrow);
    var at: i64 = 0;
    if m.freshResult(value.borrow) {
        if !receiver && value.tag != core::Tag.apply && value.tag != core::Tag.call && value.tag != core::Tag.associated && value.tag != core::Tag.result_associated { return Error.invalid_artifact; }
        at = 1;
    }
    while at < words.len {
        if !receiver {
            if self_.node(words[at], false) != Error.none { return Error.invalid_artifact; }
            at += 1;
        }
        while at < words.len && words[at] != 0 {
            if at + 1 >= words.len || self_.node(words[at], false) != Error.none { return Error.invalid_artifact; }
            if self_.loanTest(words[at], words[at + 1]) != Error.none { return Error.invalid_artifact; }
            at += 2;
        }
        if at == words.len { return Error.invalid_artifact; }
        at += 1;
    }
    return require(words.len != 0);
}
fn nodes(self_: Bounds) -> Error {
    let m .= self_.m;
    for value,id in m.nodes {
        if value.borrow != core::not_borrowed {
            let error = self_.borrowMark(value);
            if error != Error.none { return error; }
        }
        { let propagated_error = self_.ty(value.ty); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.span(m.spans[id]); if propagated_error != Error.none { return propagated_error; } } if id == 0 { { let propagated_error = require(squid_structural::equal(value,core::Node{tag:core::Tag.invalid, ..})); if propagated_error != Error.none { return propagated_error; } } } else { { let propagated_error = require(value.tag != core::Tag.invalid); if propagated_error != Error.none { return propagated_error; } } }
        if m.dispatch_signatures.len != 0 { { let propagated_error = self_.ty(m.dispatch_signatures[id]); if propagated_error != Error.none { return propagated_error; } } }
        match value.tag {
            staging => { let op,error=squid_check_typed_staging::opFromCode(value.c); { let propagated_error = require(error == Error.none); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = require(value.op == core::Op.none); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.node(value.a,false); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = require(value.b == 0); if propagated_error != Error.none { return propagated_error; } } },
            invalid,constant,type_constructor => {},
            trace => {
                let t_err = require(value.ty == types::unit && value.op == core::Op.none);
                if t_err != Error.none { return t_err; }
                let arg_err = self_.node(value.a,false);
                if arg_err != Error.none { return arg_err; }
            },
            reference => { { let propagated_error = index(m.references.len,value.a); if propagated_error != Error.none { return propagated_error; } } },
            scalar => { let arity,error=scalarArity(value.op); { let propagated_error = require(error == Error.none); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.node(value.a,false); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.node(value.b,arity==1); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = require(value.c <= 1); if propagated_error != Error.none { return propagated_error; } } if arity == 1 { { let propagated_error = require(value.b == 0); if propagated_error != Error.none { return propagated_error; } } } },
            logical => { { let propagated_error = require(value.op == core::Op.and_ || value.op == core::Op.or_); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.node(value.a,false); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.node(value.b,false); if propagated_error != Error.none { return propagated_error; } } },
            contract_method => { { let propagated_error = index(m.member_templates.len,value.a); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.listNodes(core::List{value.b,value.c, ..}); if propagated_error != Error.none { return propagated_error; } } },
            call => { { let propagated_error = index(m.calls.len,value.a); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.listNodes(core::List{value.b,value.c, ..}); if propagated_error != Error.none { return propagated_error; } } },
            if_value,if_stmt => { { let propagated_error = self_.node(value.a,false); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.node(value.b,false); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.node(value.c,value.tag == core::Tag.if_stmt); if propagated_error != Error.none { return propagated_error; } } },
            suite => {
                let err = self_.listNodes(core::List{value.a,value.b, ..});
                if err != Error.none { return err; }
                if value.c != 0 {
                    let verr = self_.node(value.c,false);
                    if verr != Error.none { return verr; }
                    if value.b != 2 || m.nodes[value.c].tag != core::Tag.suite { return Error.invalid_artifact; }
                }
            },
            block_,use_batch,product => {
                if value.tag==core::Tag.block_ {
                    if value.c==core::capture_block && value.b!=1 {return Error.invalid_artifact;}
                    if value.c==core::ensure_block && value.b!=2 {return Error.invalid_artifact;}
                }
                let err=self_.listNodes(core::List{value.a,value.b, ..});if err!=Error.none {return err;}
            },
            array => {
                let error = self_.listNodes(core::List{value.a,value.b, ..});
                if error != Error.none { return error; }
                let length = storage::lengthOf(m.types,value.ty);
                if length.present {
                    let extent = m.types.node(length.value);
                    if extent.tag != types::Tag.nominal ||
                        !storage::isLengthLiteral(extent.a,extent.b) ||
                        storage::lengthLiteralValue(extent.b) != value.b {
                        return Error.invalid_artifact;
                    }
                }
            },
            record => { { let propagated_error = self_.listNodes(core::List{value.a,value.b, ..}); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = range(m.extra.len,value.c,value.b); if propagated_error != Error.none { return propagated_error; } } for slot in m.extra[value.c..value.c+value.b] { { let propagated_error = require(slot < value.b); if propagated_error != Error.none { return propagated_error; } } } },
            bind => { { let propagated_error = self_.binding(value.a,false); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.node(value.b,false); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = require(m.bindings[value.a].initializer == value.b); if propagated_error != Error.none { return propagated_error; } } },
            return_ => { { let propagated_error = self_.node(value.a,false); if propagated_error != Error.none { return propagated_error; } } if value.c == 1 { { let propagated_error = self_.symbol(value.b,false); if propagated_error != Error.none { return propagated_error; } } } else { { let propagated_error = self_.control(value.b,false,false); if propagated_error != Error.none { return propagated_error; } } } },
            construct => { { let propagated_error = requiredIndex(m.constructors.len,value.a); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.node(value.b,true); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = require(value.c <= 1); if propagated_error != Error.none { return propagated_error; } } },
            project => { { let propagated_error = self_.node(value.a,false); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = index(m.projections.len,value.b); if propagated_error != Error.none { return propagated_error; } } },
            match_ => { { let propagated_error = index(m.matches.len,value.a); if propagated_error != Error.none { return propagated_error; } } },
            pattern_bind => { { let propagated_error = requiredIndex(m.patterns.len,value.a); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.node(value.b,false); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.node(value.c,true); if propagated_error != Error.none { return propagated_error; } } },
            update => { { let propagated_error = index(m.updates.len,value.a); if propagated_error != Error.none { return propagated_error; } } },
            storage => { let op,error=squid_check_storage_ops::opFromCode(value.c); { let propagated_error = require(error == Error.none); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = require(value.op == core::Op.none && value.b == squid_check_storage_ops::arity(op)); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.listNodes(core::List{value.a,value.b, ..}); if propagated_error != Error.none { return propagated_error; } } },
            fork_ => { { let propagated_error = require(value.op == core::Op.none && value.c == 0); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.node(value.a,false); if propagated_error != Error.none { return propagated_error; } } },
            with_handle => { { let propagated_error = require(value.op == core::Op.none); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.node(value.a,false); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.listNodes(core::List{value.b,value.c, ..}); if propagated_error != Error.none { return propagated_error; } } },
            comptime_for => { { let propagated_error = require(value.op == core::Op.none); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.binding(value.a,false); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.node(value.b,false); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = range(m.extra.len,value.c,3); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = range(m.loop_carries.len,m.extra[value.c],m.extra[value.c+1]); if propagated_error != Error.none { return propagated_error; } } let mode=m.extra[value.c+2]; if mode>4 || ((mode==2 || mode==3) && m.node(value.b).tag!=core::Tag.block_) {return Error.invalid_artifact;} if mode==4 { { let propagated_error = range(m.extra.len,value.c,5); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.node(m.extra[value.c+3],false); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.node(m.extra[value.c+4],false); if propagated_error != Error.none { return propagated_error; } } } },
            comptime_if => { { let propagated_error = require(value.op == core::Op.none); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.node(value.a,false); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.node(value.b,false); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.node(value.c,true); if propagated_error != Error.none { return propagated_error; } } },
            comptime_meta => { { let propagated_error = require(value.op == core::Op.none); if propagated_error != Error.none { return propagated_error; } } if value.c == 0 { { let propagated_error = self_.node(value.a,false); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.binding(value.b,false); if propagated_error != Error.none { return propagated_error; } } } else { { let propagated_error = self_.binding(value.a,false); if propagated_error != Error.none { return propagated_error; } } if value.c == 3 || value.c == 4 { { let propagated_error = self_.ty(value.b); if propagated_error != Error.none { return propagated_error; } } } else if value.c == 6 || value.c == 7 { { let propagated_error = requiredIndex(m.constructors.len,value.b); if propagated_error != Error.none { return propagated_error; } } } else if value.c == 8 || value.c == 9 { { let propagated_error = self_.node(value.b,false); if propagated_error != Error.none { return propagated_error; } } } } },
            spark => { { let propagated_error = require(value.op == core::Op.none); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = index(m.sparks.len,value.a); if propagated_error != Error.none { return propagated_error; } } if value.c != 0 { { let propagated_error = range(m.extra.len,value.b,value.c * 3); if propagated_error != Error.none { return propagated_error; } } for dim in 0..(value.c as i64) { { let propagated_error = self_.node(m.extra[value.b + (dim as u32) * 3],false); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.node(m.extra[value.b + (dim as u32) * 3 + 1],false); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = requiredIndex(m.patterns.len,m.extra[value.b + (dim as u32) * 3 + 2]); if propagated_error != Error.none { return propagated_error; } } } } },
            flat_op => { { let propagated_error = require(value.op == core::Op.none && value.c <= core::flat_op_scalar); if propagated_error != Error.none { return propagated_error; } } if core::flatOpHasOperand(value.c) { { let propagated_error = self_.node(value.a,false); if propagated_error != Error.none { return propagated_error; } } } if value.c <= core::flat_op_schema_hash || value.c == core::flat_op_scalar { { let propagated_error = self_.ty(value.b); if propagated_error != Error.none { return propagated_error; } } } if value.c == core::flat_op_kernel_handle { { let propagated_error = index(m.kernels.len,value.a); if propagated_error != Error.none { return propagated_error; } } } if value.c == core::flat_op_process_handle { { let propagated_error = index(m.processes.len,value.a); if propagated_error != Error.none { return propagated_error; } } } },
            array_op => {
                let op,error=squid_backend_collection_ops::opFromCode(value.c);
                if error!=Error.none || value.b!=squid_backend_collection_ops::arity(op) {return Error.invalid_artifact;}
                let error=self_.listNodes(core::List{value.a,value.b,..});
                if error!=Error.none {return error;}
            },
            closure => { { let propagated_error = index(m.closures.len,value.a); if propagated_error != Error.none { return propagated_error; } } },
            apply,associated,type_same,effect_provider,handle => {
                { let propagated_error = self_.node(value.a,false); if propagated_error != Error.none { return propagated_error; } } var optional=false; if value.tag == core::Tag.associated && value.op != core::Op.none { let arity,error=scalarArity(value.op); { let propagated_error = require(error == Error.none); if propagated_error != Error.none { return propagated_error; } } optional=arity==1; } { let propagated_error = self_.node(value.b,optional); if propagated_error != Error.none { return propagated_error; } }
                if value.tag == core::Tag.apply && value.c != 0 { { let propagated_error = self_.ty(value.c); if propagated_error != Error.none { return propagated_error; } } } if value.tag == core::Tag.associated { { let propagated_error = self_.symbol(value.c,true); if propagated_error != Error.none { return propagated_error; } } }
                if value.tag == core::Tag.handle && value.c != 0 { { let propagated_error = index(m.handle_effects.len,value.c-1); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = require(m.handle_effects[value.c-1].node == id); if propagated_error != Error.none { return propagated_error; } } }
            },
            constructor_function => { { let propagated_error = requiredIndex(m.constructors.len,value.a); if propagated_error != Error.none { return propagated_error; } } }, primitive_function => { { let propagated_error = index(m.primitives.len,value.a); if propagated_error != Error.none { return propagated_error; } } }, panic => { { let propagated_error = range(m.names.len,value.a,value.b); if propagated_error != Error.none { return propagated_error; } } }, loop_ => { { let propagated_error = index(m.loops.len,value.a); if propagated_error != Error.none { return propagated_error; } } },
            break_ => { { let propagated_error = require(value.op == core::Op.none || value.op == core::Op.continue_); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.control(value.a,true,false); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.listNodes(core::List{value.b,value.c, ..}); if propagated_error != Error.none { return propagated_error; } } let target=m.nodes[value.a]; { let propagated_error = require(target.tag == core::Tag.loop_); if propagated_error != Error.none { return propagated_error; } } let carries=m.loops[target.a].carries; { let propagated_error = require(value.c == carries.len); if propagated_error != Error.none { return propagated_error; } } },
            result_associated => { { let propagated_error = self_.node(value.a,false); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.symbol(value.b,false); if propagated_error != Error.none { return propagated_error; } } }, operation_value => { { let propagated_error = index(m.operation_values.len,value.a); if propagated_error != Error.none { return propagated_error; } } },
            state_provider => { { let propagated_error = self_.node(value.a,false); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.node(value.b,false); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.node(value.c,false); if propagated_error != Error.none { return propagated_error; } } },
            effect_reflection => { let kind,valid=squid_check_check::reflectionKindFromCode(value.a); { let propagated_error = require(valid); if propagated_error != Error.none { return propagated_error; } } match kind { of => { { let propagated_error = self_.row(value.b); if propagated_error != Error.none { return propagated_error; } } }, descriptor => { { let propagated_error = self_.label(value.b); if propagated_error != Error.none { return propagated_error; } } }, count => { { let propagated_error = self_.node(value.b,false); if propagated_error != Error.none { return propagated_error; } } }, has,same => { { let propagated_error = self_.node(value.b,false); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = self_.node(value.c,false); if propagated_error != Error.none { return propagated_error; } } } } },
        }
    } return Error.none;
}
fn boundedSlice<T>(values: const T[:]) -> bool { return values.len <= 0xffffffff; }
fn boundedSlice(value: bool) -> bool { return true; }
fn boundedSlice(value: u32) -> bool { return true; }
fn boundedSlice(value: i64) -> bool { return true; }
fn boundedSlice(value: core::TypesStampView) -> bool { return true; }
fn validateBounds(module: const Module&,context: Context) -> Error {
    if context.forbidden_owner.present { { let propagated_error = require(module.unit != context.forbidden_owner.value); if propagated_error != Error.none { return propagated_error; } } }
    let header=core::stampView(module); const for <N,A> in fields<core::StampView> { { let propagated_error = require(boundedSlice(header.A)); if propagated_error != Error.none { return propagated_error; } } }
    { let propagated_error = require(module.unit != 0xffffffff); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = require(module.nodes.len != 0 && module.bindings.len != 0 && module.bodies.len != 0); if propagated_error != Error.none { return propagated_error; } }
    { let propagated_error = require(module.spans.len == module.nodes.len && ((module.merges.len == 0 && module.merge_ranges.len == 0) || module.merge_ranges.len == module.nodes.len)); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = require(module.dispatch_signatures.len == 0 || module.dispatch_signatures.len == module.nodes.len); if propagated_error != Error.none { return propagated_error; } }
    { let propagated_error = require(module.diagnostics.len == 0 && module.body_lowerings == module.bodies.len-1); if propagated_error != Error.none { return propagated_error; } }
    { let propagated_error = require(module.types.nodes.len <= 0xffffffff && module.types.extra.len <= 0xffffffff && module.types.effects.rows.len <= 0xffffffff && module.types.effects.labels.len <= 0xffffffff && module.types.operations.len <= 0xffffffff); if propagated_error != Error.none { return propagated_error; } }
    for ref,i in context.units { { let propagated_error = require(ref.value.unit != 0 && ref.value.unit != 0xffffffff); if propagated_error != Error.none { return propagated_error; } } for prior in context.units[..i] { { let propagated_error = require(prior.value.unit != ref.value.unit); if propagated_error != Error.none { return propagated_error; } } } }
    var scoped_work: i64=65536; let b=Bounds{module,context,scoped_work, ..};
    for field,ordinal in module.field_names { { let propagated_error = b.symbol(field.symbol,false); if propagated_error != Error.none { return propagated_error; } } if ordinal != 0 { { let propagated_error = require(module.field_names[ordinal-1].symbol < field.symbol); if propagated_error != Error.none { return propagated_error; } } } { let propagated_error = range(module.names.len,field.spelling.start,field.spelling.len); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = require(field.spelling.len != 0); if propagated_error != Error.none { return propagated_error; } } }
    { let propagated_error = b.types(); if propagated_error != Error.none { return propagated_error; } }
    for n in module.nodes { if n.tag == core::Tag.loop_ { { let propagated_error = index(module.loops.len,n.a); if propagated_error != Error.none { return propagated_error; } } } }
    { let propagated_error = b.catalogs(); if propagated_error != Error.none { return propagated_error; } } { let propagated_error = b.nodes(); if propagated_error != Error.none { return propagated_error; } }
    for nominal in module.nominals {
        if nominal.identity.unit == module.unit || nominal.identity.unit == 0 { continue; } var producer=false;
        for ref in context.units { let owner .= ref.value; if owner.unit != nominal.identity.unit { continue; } producer=true; var found=false;
            for definition in owner.nominals { if definition.identity == nominal.identity { { let propagated_error = require(definition.affine == nominal.affine && definition.has_usage == nominal.has_usage && definition.closed_storage == nominal.closed_storage); if propagated_error != Error.none { return propagated_error; } } found=true; } } { let propagated_error = require(found); if propagated_error != Error.none { return propagated_error; } }
        }
        if nominal.closed_storage { { let propagated_error = require(producer); if propagated_error != Error.none { return propagated_error; } } }
    }
    return Error.none;
}

fn hasFieldSpelling(module:const Module&,name:u32)->Error { let text=module.fieldSpelling(name); return require(text.present); }
