// Mutable source-to-Core construction with lexical tables and retained publication.
namespace squid_check_core_builder;
namespace collections = squid_backend_collection_ops;
namespace check = squid_check_check;
namespace core = squid_check_core;
namespace builder = squid_check_core_builder;
namespace effects = squid_check_effects;
namespace ops = squid_check_storage_ops;
namespace storage = squid_check_storage_types;
namespace types = squid_check_types;
namespace err = squid_error;
namespace ast = squid_parse_ast;
namespace payload = squid_reuse_dependency_payload;
namespace iface = squid_reuse_principal_interface;
namespace opt = squid_support;
namespace buffers = squid_support_pooled_buffer;
namespace maps = squid_support_pooled_map;
import reuse.principal_interface;

import backend.collection_ops;
import backend.simd_intrinsics;
import check.capability_flow;
import check.check_packet_owner;
import check.core;
import check.effects;
import check.source_sort;
import check.storage_types;
import check.storage_ops;
import check.typed_staging;
import check.types;
import check.uniqueness;
import check.borrowed_receivers;
import parse.ast;
import parse.lexer;
import parse.symbols;
import reuse.declaration_dependencies;
import reuse.dependency_payload;
import support.error;
import support.native;
import support.option;
import support.pooled_buffer;
import support.pooled_map;

import std;
import dictionary;
import .check;
type Error=err::Error;
type Id=u32;
type List=core::List;
type Identity=types::NominalIdentity;
type Module=core::Module;
struct Source {tree:const ast::Tree&,names:const squid_parse_symbols::Pool&,checked:const check::Checked&,diagnostic_origins:check::ModuleOrigins=check::ModuleOrigins{..}}
struct Tables {
field_names:core::FieldName[>..]&,
tag_calls:core::Id[>..<]&,
nodes:core::Node[>..<]&,
spans:core::Span[>..<]&,
extra:core::Id[>..<]&,
type_nodes:types::Node[>..<]&,
type_extra:types::Id[>..<]&,
effect_rows:effects::Row[>..<]&,
effect_labels:effects::Label[>..<]&,
effect_operations:types::Operation[>..<]&,
bindings:core::Binding[>..<]&,
bodies:core::Body[>..<]&,
parameters:core::Parameter[>..<]&,
runtime_names:core::RuntimeName[>..<]&,
source_names:core::RuntimeName[>..<]&,
erased_declaration_references:core::ErasedDeclarationReference[>..<]&,
references:core::BindingRef[>..<]&,
calls:core::CallInfo[>..<]&,
merges:core::Merge[>..<]&,
merge_ranges:core::List[>..<]&,
name_bytes:u8[>..<]&,
obligations:core::Obligation[>..<]&,
diagnostics:core::Diagnostic[>..<]&,
nominals:core::Nominal[>..<]&,
operation_names:core::OperationName[>..<]&,
constructors:core::Constructor[>..<]&,
projections:core::Projection[>..<]&,
projection_variants:core::ProjectionVariant[>..<]&,
patterns:core::Pattern[>..<]&,
pattern_rows:core::PatternRow[>..<]&,
match_arms:core::MatchArm[>..<]&,
matches:core::MatchInfo[>..<]&,
updates:core::UpdateInfo[>..<]&,
update_steps:core::UpdateStep[>..<]&,
closures:core::ClosureInfo[>..<]&,
associated:core::Associated[>..<]&,
contracts:core::Contract[>..<]&,
contract_members:core::ContractMember[>..<]&,
implementations:core::Implementation[>..<]&,
implementation_members:core::ImplementationMember[>..<]&,
member_templates:core::MemberTemplate[>..<]&,
primitives:core::Primitive[>..<]&,
loops:core::LoopInfo[>..<]&,
loop_carries:core::LoopCarry[>..<]&,
operation_values:core::OperationValue[>..<]&,
handle_effects:core::HandleEffects[>..<]&,
dispatch_signatures:types::Id[>..<]&,
type_tags:core::TypeTag[>..<]&,
invariants:core::Invariant[>..<]&,
sparks:core::SparkInfo[>..<]&,
kernels:core::KernelDecl[>..<]&,
processes:core::ProcessDecl[>..<]&,
}
type NullaryNominals=maps::Map<Identity,u32>;
struct Scratch {binding_map:u32[:]=default<u32[:]>(),saved_fields:u32[:]=default<u32[:]>(),nullary_nominals:NullaryNominals=NullaryNominals{..},effect_family_index:NullaryNominals=NullaryNominals{..},visit_epochs:WordBuffer=WordBuffer{..},closed_containers:u32[11][1]=[[0;11];1],
type_map:u32[:]=default<u32[:]>(),
variable_map:u32[:]=default<u32[:]>(),
effect_row_map:u32[:]=default<u32[:]>(),
effect_variable_map:u32[:]=default<u32[:]>(),
effect_operation_map:u32[:]=default<u32[:]>(),
ast_map:u32[:]=default<u32[:]>(),
member_origin_heads:u32[:]=default<u32[:]>(),
member_origin_next:u32[:]=default<u32[:]>(),
signature_sources:u32[:]=default<u32[:]>(),
merge_heads:u32[:]=default<u32[:]>(),
merge_next:u32[:]=default<u32[:]>(),
loop_exit_indices:u32[:]=default<u32[:]>(),
statement_arms:u32[:]=default<u32[:]>(),
definition_epochs:u32[:]=default<u32[:]>(),
reference_epochs:u32[:]=default<u32[:]>(),
capture_epoch:u32=0,return_target:u32=0,function_target:u32=0,non_do_block:u32=0,variable_count:u32=0,effect_variable_count:u32=0,body_lowerings:i64=0,body_non_scalar:bool=false}
struct Builder {source:Source,tables:Tables,scratch:Scratch}
type WordBuffer=buffers::Buffer<u32>;
reusable[] var word_runs:u32[>..];
reusable[] var nullary_nominal_slots:dictionary_slot<Identity,u32>[>..]=[];
fn append(self_:WordBuffer&,value:u32)->Error {return buffers::push(self_,value,word_runs);}
fn appendSlice(self_:WordBuffer&,values:const u32[:])->Error {return buffers::append(self_,values,word_runs);}
fn deinit(self_:WordBuffer&) {buffers::deinit(self_,word_runs);}
fn resizeVisitEpochs(self_:Builder&,length:i64)->Error {let old=self_.scratch.visit_epochs.items.len;let error=buffers::ensure(self_.scratch.visit_epochs,length,word_runs);if error!=Error.none {return error;}if length>old {for index in old..length {self_.scratch.visit_epochs.storage[index]=0;}}self_.scratch.visit_epochs.items=self_.scratch.visit_epochs.storage[..length];return Error.none;}
fn allocateEmpty(self_:Builder&,destination:u32[:]& ,count:i64)->Error {assert(destination.len==0);if count<0 {return Error.core_limit;}destination=word_runs.alloc_slice(count);return Error.none;}

fn binaryOp(text:const u8[:])->opt::Option<core::Op> {
if text=="and" {return opt::some(core::Op.and_);}
if text=="or" {return opt::some(core::Op.or_);}
return opt::none<core::Op>();}
fn scalarOp(operator: types::Operator) -> core::Op {
    match operator {
        add => { return core::Op.add; },
        sub => { return core::Op.sub; },
        mul => { return core::Op.mul; },
        div => { return core::Op.div; },
        rem => { return core::Op.rem; },
        equal => { return core::Op.equal; },
        not_equal => { return core::Op.not_equal; },
        less => { return core::Op.less; },
        less_equal => { return core::Op.less_equal; },
        greater => { return core::Op.greater; },
        greater_equal => { return core::Op.greater_equal; },
        bit_and => { return core::Op.bit_and; },
        bit_or => { return core::Op.bit_or; },
        bit_xor => { return core::Op.bit_xor; },
        shift_left => { return core::Op.shift_left; },
        shift_right => { return core::Op.shift_right; },
        none => { return core::Op.none; },
    }
}

// Integer methods can be ordinary functions or aliases of a different
// primitive. Only lower a resolved method directly when its body permits it.
fn resolvedScalarOp(self_: const Builder&, binding: u32, member: core::Op, left: u32, right: u32) -> core::Op {
    if !isScalarPair(self_, left, right) || isMemberTemplate(self_, binding) { return core::Op.none; }
    if types::isInteger(scalarTag(self_, self_.tables.nodes[left].ty)) {
        return scalarOp(self_.source.checked.bindings[binding].capability_parameters.scalar_op);
    }
    return member;
}

struct Intrinsic {op:core::Op,arity:u8}
struct ArrayIntrinsic {op:core::ArrayOp,arity:u8}
fn arrayIntrinsic(text:const u8[:])->opt::Option<ArrayIntrinsic> {let value=collections::lookup(text);if !value.present {return opt::none<ArrayIntrinsic>();}return opt::some(ArrayIntrinsic{value.value.op,value.value.arity, ..});}
fn intrinsic(text:const u8[:])->opt::Option<Intrinsic> {
if text.len>=5 && text[0]=='@' && text[2]=='3' && text[3]=='2' && text[4]=='.' {
if text[1]=='u' {
if text=="@u32.add" {return opt::some(Intrinsic{core::Op.add,2, ..});}
if text=="@u32.sub" {return opt::some(Intrinsic{core::Op.sub,2, ..});}
if text=="@u32.mul" {return opt::some(Intrinsic{core::Op.mul,2, ..});}
if text=="@u32.div" {return opt::some(Intrinsic{core::Op.div,2, ..});}
if text=="@u32.rem" {return opt::some(Intrinsic{core::Op.rem,2, ..});}
if text=="@u32.eq" {return opt::some(Intrinsic{core::Op.equal,2, ..});}
if text=="@u32.ne" {return opt::some(Intrinsic{core::Op.not_equal,2, ..});}
if text=="@u32.lt" {return opt::some(Intrinsic{core::Op.less,2, ..});}
if text=="@u32.le" {return opt::some(Intrinsic{core::Op.less_equal,2, ..});}
if text=="@u32.gt" {return opt::some(Intrinsic{core::Op.greater,2, ..});}
if text=="@u32.ge" {return opt::some(Intrinsic{core::Op.greater_equal,2, ..});}
if text=="@u32.bit_and" {return opt::some(Intrinsic{core::Op.bit_and,2, ..});}
if text=="@u32.bit_or" {return opt::some(Intrinsic{core::Op.bit_or,2, ..});}
if text=="@u32.bit_xor" {return opt::some(Intrinsic{core::Op.bit_xor,2, ..});}
if text=="@u32.shl" {return opt::some(Intrinsic{core::Op.shift_left,2, ..});}
if text=="@u32.shr" {return opt::some(Intrinsic{core::Op.shift_right,2, ..});}
if text=="@u32.to_f32" {return opt::some(Intrinsic{core::Op.convert_u32_f32,1, ..});}
} else if text[1]=='f' {
if text=="@f32.add" {return opt::some(Intrinsic{core::Op.add,2, ..});}
if text=="@f32.sub" {return opt::some(Intrinsic{core::Op.sub,2, ..});}
if text=="@f32.mul" {return opt::some(Intrinsic{core::Op.mul,2, ..});}
if text=="@f32.div" {return opt::some(Intrinsic{core::Op.div,2, ..});}
if text=="@f32.eq" {return opt::some(Intrinsic{core::Op.equal,2, ..});}
if text=="@f32.ne" {return opt::some(Intrinsic{core::Op.not_equal,2, ..});}
if text=="@f32.lt" {return opt::some(Intrinsic{core::Op.less,2, ..});}
if text=="@f32.le" {return opt::some(Intrinsic{core::Op.less_equal,2, ..});}
if text=="@f32.gt" {return opt::some(Intrinsic{core::Op.greater,2, ..});}
if text=="@f32.ge" {return opt::some(Intrinsic{core::Op.greater_equal,2, ..});}
if text=="@f32.abs" {return opt::some(Intrinsic{core::Op.abs,1, ..});}
if text=="@f32.neg" {return opt::some(Intrinsic{core::Op.neg,1, ..});}
if text=="@f32.ceil" {return opt::some(Intrinsic{core::Op.ceil,1, ..});}
if text=="@f32.floor" {return opt::some(Intrinsic{core::Op.floor,1, ..});}
if text=="@f32.trunc" {return opt::some(Intrinsic{core::Op.trunc,1, ..});}
if text=="@f32.sqrt" {return opt::some(Intrinsic{core::Op.sqrt,1, ..});}
if text=="@f32.to_u32" {return opt::some(Intrinsic{core::Op.convert_f32_u32,1, ..});}
}
}
if text=="@u64.mul_wide" {return opt::some(Intrinsic{core::Op.mul_wide,2, ..});}
let numeric=core::numericIntrinsic(text);
if numeric.arity!=0 {return opt::some(Intrinsic{numeric.op,numeric.arity, ..});}
let simd_=squid_backend_simd_intrinsics::lookup(text);if simd_.present {return opt::some(Intrinsic{simd_.value.op,simd_.value.arity, ..});}
return opt::none<Intrinsic>();}
fn initialize(self_:Builder&,retained:bool=false)->Error {
 let checked .= self_.source.checked;let tree .= self_.source.tree;let error=self_.allocateEmpty(self_.scratch.type_map,checked.types.nodes.len);if error!=Error.none {return error;}let error=self_.allocateEmpty(self_.scratch.variable_map,checked.types.variables.len);if error!=Error.none {return error;}let error=self_.allocateEmpty(self_.scratch.effect_row_map,checked.types.effects.rows.len);if error!=Error.none {return error;}let error=self_.allocateEmpty(self_.scratch.effect_variable_map,checked.types.effects.variables.len);if error!=Error.none {return error;}let error=self_.allocateEmpty(self_.scratch.effect_operation_map,checked.types.operations.len);if error!=Error.none {return error;}if !retained {self_.tables.effect_rows.push(effects::Row{..});self_.tables.effect_operations.append([types::Operation{identity:Identity{0,0, ..}, ..},types::Operation{identity:Identity{0,1, ..}, ..}]);}self_.scratch.effect_operation_map[types::foreign_operation]=types::foreign_operation;let error=self_.allocateEmpty(self_.scratch.ast_map,tree.nodes.len);if error!=Error.none {return error;}
 let ast_origins_count=tree.operator_origins.items.len;var member_origin=false;let ast_walk_1_count=tree.operator_origins.items.len;for ast_walk_1_index in 0..ast_walk_1_count {let origin=tree.operator_origins.items[ast_walk_1_index];if origin.member_point!=0 && origin.node<tree.nodes.len {member_origin=true;break;}}if member_origin {if ast_origins_count>0xffffffff {return Error.core_limit;}let error=self_.allocateEmpty(self_.scratch.member_origin_heads,tree.nodes.len);if error!=Error.none {return error;}let error=self_.allocateEmpty(self_.scratch.member_origin_next,ast_origins_count);if error!=Error.none {return error;}let ast_walk_2_count=tree.operator_origins.items.len;for index in 0..ast_walk_2_count {let origin=tree.operator_origins.items[index];if origin.member_point==0 || origin.node>=self_.scratch.member_origin_heads.len {continue;}self_.scratch.member_origin_next[index]=self_.scratch.member_origin_heads[origin.node];self_.scratch.member_origin_heads[origin.node]=(index+1) as u32;}}
 for signature,source in checked.dispatch_signatures {if signature==0 {continue;}if self_.scratch.signature_sources.len==0 {let error=self_.allocateEmpty(self_.scratch.signature_sources,tree.nodes.len);if error!=Error.none {return error;}}self_.scratch.signature_sources[source]=signature;}for obligation in checked.obligations {if obligation.signature!=0 {if self_.scratch.signature_sources.len==0 {let error=self_.allocateEmpty(self_.scratch.signature_sources,tree.nodes.len);if error!=Error.none {return error;}}self_.scratch.signature_sources[obligation.source]=obligation.signature;}}if retained && self_.scratch.signature_sources.len!=0 && self_.tables.dispatch_signatures.len==0 {for _ in 0..self_.tables.nodes.len {self_.tables.dispatch_signatures.push(0);}}
 if checked.merges.len!=0 {let error=self_.allocateEmpty(self_.scratch.merge_heads,tree.nodes.len);if error!=Error.none {return error;}for &head in self_.scratch.merge_heads {head=0xffffffff;}let error=self_.allocateEmpty(self_.scratch.merge_next,checked.merges.len);if error!=Error.none {return error;}var index=checked.merges.len;while index!=0 {index-=1;let source=checked.merges[index].node;self_.scratch.merge_next[index]=self_.scratch.merge_heads[source];self_.scratch.merge_heads[source]=index as u32;}}
 if checked.loop_exits.len!=0 {let error=self_.allocateEmpty(self_.scratch.loop_exit_indices,tree.nodes.len);if error!=Error.none {return error;}for exit,index in checked.loop_exits {self_.scratch.loop_exit_indices[exit.node]=(index+1) as u32;}}if checked.statement_arms.len!=0 {let error=self_.allocateEmpty(self_.scratch.statement_arms,tree.nodes.len);if error!=Error.none {return error;}for arm in checked.statement_arms {self_.scratch.statement_arms[arm.node]=1;}}
 if checked.effect_families.len>1 {for fi in 1..checked.effect_families.len {let fam=checked.effect_families[fi];if !maps::contains(self_.scratch.effect_family_index,fam.identity) {maps::insert(self_.scratch.effect_family_index,fam.identity,fi as u32,nullary_nominal_slots);}}}
 for index in 0..types::builtin_count {self_.scratch.type_map[index]=index as u32;}if retained {return Error.none;}self_.tables.type_nodes.append(checked.types.nodes.items[..types::builtin_count]);let ignored,error=self_.reserve(0);if error!=Error.none {return error;}self_.tables.bodies.push(core::Body{..});return Error.none;
}
fn diagnostic(self_:Builder&,code:core::Code,source:u32)->Error {self_.tables.diagnostics.push(core::Diagnostic{code:code,span:self_.source.checked.diagnosticSpan(self_.source.tree,source), ..});return Error.none;}
fn addType(self_:Builder&,value:types::Node)->u32,Error {var container:i64=-1;if types::isArray(value.tag) {container=0;}var canonical:u32?=null;if container>=0 && value.a!=0 && value.a<self_.scratch.closed_containers[0].len && value.b==0 && value.c==0 {canonical .= self_.scratch.closed_containers[container][value.a];if canonical && canonical!=0 {return canonical,Error.none;}}if self_.tables.type_nodes.len==0xffffffff {return 0,Error.core_limit;}let id=self_.tables.type_nodes.len as u32;let nullary=types::isNominal(value.tag) && self_.tables.type_extra[value.c]==0;self_.tables.type_nodes.push(value);if canonical {canonical=id;}if nullary {let identity=Identity{value.a,value.b, ..};if !maps::contains(self_.scratch.nullary_nominals,identity) {maps::insert(self_.scratch.nullary_nominals,identity,id,nullary_nominal_slots);}}return id,Error.none;}
recursive fn projectType(self_:Builder&,source:u32,depth:i64)->u32,Error {if source==0 {return 0,Error.none;}if self_.scratch.type_map[source]!=0 {return self_.scratch.type_map[source],Error.none;}if depth>=1024 {return 0,Error.core_limit;}let original=self_.source.checked.types.node(source);var resolved=source;
 if types::isVar(original.tag) || self_.source.checked.types.associated_equations.count!=0 {resolved=self_.source.checked.types.head(source,0);}
 if resolved!=source {let id,error=self_.projectType(resolved,depth+1);if squid_error::failed(error) {return 0,error;}self_.scratch.type_map[source]=id;return id,Error.none;}if types::isVar(original.tag) && self_.scratch.variable_map[original.a]!=0 {let id=self_.scratch.variable_map[original.a];self_.scratch.type_map[source]=id;return id,Error.none;}var ef_opt=opt::none<u32>();if types::isNominal(original.tag) {ef_opt=self_.effectFamilyForNominal(original.a,original.b);if !ef_opt.present && self_.source.checked.types.nominalArguments(original).len==0 {let known .= maps::get(self_.scratch.nullary_nominals,Identity{original.a,original.b, ..});if known {self_.scratch.type_map[source]=known;return known,Error.none;}}}let value,error=projectTypeShape(self_,source,original,depth,ef_opt);if squid_error::failed(error) {return 0,error;}let id,error=self_.addType(value);if squid_error::failed(error) {return 0,error;}self_.scratch.type_map[source]=id;if types::isVar(original.tag) {self_.scratch.variable_map[original.a]=id;}return id,Error.none;}
recursive fn projectOperationNominal(self_:Builder&,source:u32,depth:i64)->u32,Error {
 if source==0 { return 0,Error.none; }
 if depth>=1024 { return 0,Error.core_limit; }
 let inner_head=self_.source.checked.types.head(source,0);
 let inner_node=self_.source.checked.types.node(inner_head);
 if inner_node.tag==types::Tag.nominal && self_.effectFamilyForNominal(inner_node.a,inner_node.b).present {
  let arguments=self_.source.checked.types.nominalArguments(inner_node);
  if arguments.len==0 {
   let known .= maps::get(self_.scratch.nullary_nominals,Identity{inner_node.a,inner_node.b, ..});
   if known { return known,Error.none; }
  }
  var words=WordBuffer{..};
  let e0=builder::append(words,arguments.len as u32);
  if e0!=Error.none { builder::deinit(words); return 0,e0; }
  for argument in arguments {
   let projected,e1=self_.projectType(argument,depth+1);
   if e1!=Error.none { builder::deinit(words); return 0,e1; }
   let e2=builder::append(words,projected);
   if e2!=Error.none { builder::deinit(words); return 0,e2; }
  }
  let span,es=self_.saveTypes(words.items);
  builder::deinit(words);
  if es!=Error.none { return 0,es; }
  return self_.addType(types::Node{tag:types::Tag.nominal,a:inner_node.a,b:inner_node.b,c:span.start, ..});
 }
 return self_.projectType(source,depth+1);
}
fn effectFamilyForNominal(self_:const Builder&,unit:u32,decl:u32)->opt::Option<u32> {
 if self_.scratch.effect_family_index.count==0 { return opt::none<u32>(); }
 let found .= maps::get(self_.scratch.effect_family_index,Identity{unit,decl,..});
 if found { return opt::some(found); }
 return opt::none<u32>();
}
recursive fn projectEffectTypeSubst(self_:Builder&,source:u32,old_vars:const u32[:],new_args:const u32[:],depth:i64)->u32,Error {
 if depth>=1024 { return 0,Error.core_limit; }
 let resolved=self_.source.checked.types.head(source,0);
 for ov,oi in old_vars {
  if ov==resolved { return new_args[oi],Error.none; }
 }
 let original=self_.source.checked.types.node(resolved);
 match original.tag {
  unit,boolean,unsigned32,floating32,unsigned8,signed32,unsigned64,signed64,floating64,signed8,unsigned16,signed16,never=>{ return self_.projectType(resolved,depth+1); },
  function=>{
   let a,e1=self_.projectEffectTypeSubst(original.a,old_vars,new_args,depth+1); if e1!=Error.none { return 0,e1; }
   let b,e2=self_.projectEffectTypeSubst(original.b,old_vars,new_args,depth+1); if e2!=Error.none { return 0,e2; }
   let c,e3=self_.projectRow(original.c,depth+1); if e3!=Error.none { return 0,e3; }
   return self_.addType(types::Node{tag:types::Tag.function,a:a,b:b,c:c, ..});
  },
  array=>{
   let a,e1=self_.projectEffectTypeSubst(original.a,old_vars,new_args,depth+1); if e1!=Error.none { return 0,e1; }
   return self_.addType(types::Node{tag:original.tag,a:a, ..});
  },
  usage=>{
   let a,e1=self_.projectEffectTypeSubst(original.a,old_vars,new_args,depth+1); if e1!=Error.none { return 0,e1; }
   var c:u32=0;
   if original.c!=0 { let pc,e2=self_.projectEffectTypeSubst(original.c,old_vars,new_args,depth+1); if e2!=Error.none { return 0,e2; } c=pc; }
   return self_.addType(types::Node{tag:types::Tag.usage,a:a,b:original.b,c:c, ..});
  },
  product=>{
   var items=WordBuffer{..};
   for child in self_.source.checked.types.list(types::List{original.a,original.b, ..}) {
    let p,e1=self_.projectEffectTypeSubst(child,old_vars,new_args,depth+1);
    if e1!=Error.none { builder::deinit(items); return 0,e1; }
    let e2=builder::append(items,p);
    if e2!=Error.none { builder::deinit(items); return 0,e2; }
   }
   let span,es=self_.saveTypes(items.items); builder::deinit(items);
   if es!=Error.none { return 0,es; }
   return self_.addType(types::Node{tag:types::Tag.product,a:span.start,b:span.len, ..});
  },
  record=>{
   var items=WordBuffer{..};
   for fi in 0..original.b {
    let field=self_.source.checked.types.recordField(original,fi);
    let es=self_.saveFieldName(field.name); if es!=Error.none { builder::deinit(items); return 0,es; }
    let e1=builder::append(items,field.name); if e1!=Error.none { builder::deinit(items); return 0,e1; }
    let pt,e2=self_.projectEffectTypeSubst(field.ty,old_vars,new_args,depth+1); if e2!=Error.none { builder::deinit(items); return 0,e2; }
    let e3=builder::append(items,pt); if e3!=Error.none { builder::deinit(items); return 0,e3; }
   }
   let span,es=self_.saveTypes(items.items); builder::deinit(items);
   if es!=Error.none { return 0,es; }
   return self_.addType(types::Node{tag:types::Tag.record,a:span.start,b:original.b, ..});
  },
  nominal=>{
   let fam_opt=self_.effectFamilyForNominal(original.a,original.b);
   if fam_opt.present {
    var inner_words=WordBuffer{..};
    var sub_args=WordBuffer{..};
    for arg in self_.source.checked.types.nominalArguments(original) {
     let pa,e1=self_.projectEffectTypeSubst(arg,old_vars,new_args,depth+1);
     if e1!=Error.none { builder::deinit(sub_args); builder::deinit(inner_words); return 0,e1; }
     let e2=builder::append(sub_args,pa);
     if e2!=Error.none { builder::deinit(sub_args); builder::deinit(inner_words); return 0,e2; }
    }
    let node,en=self_.projectEffectFamilyFromArgs(fam_opt.value,sub_args.items,depth+1,inner_words);
    builder::deinit(sub_args); builder::deinit(inner_words);
    if en!=Error.none { return 0,en; }
    return self_.addType(node);
   }
   var items=WordBuffer{..};
   let arguments=self_.source.checked.types.nominalArguments(original);
   let e0=builder::append(items,arguments.len as u32); if e0!=Error.none { builder::deinit(items); return 0,e0; }
   for arg in arguments {
    let pa,e1=self_.projectEffectTypeSubst(arg,old_vars,new_args,depth+1);
    if e1!=Error.none { builder::deinit(items); return 0,e1; }
    let e2=builder::append(items,pa);
    if e2!=Error.none { builder::deinit(items); return 0,e2; }
   }
   let span,es=self_.saveTypes(items.items); builder::deinit(items);
   if es!=Error.none { return 0,es; }
   return self_.addType(types::Node{tag:types::Tag.nominal,a:original.a,b:original.b,c:span.start, ..});
  },
  _=>{ return self_.projectType(resolved,depth+1); },
 }
}
recursive fn projectEffectFamilyFromArgs(self_:Builder&,family_idx:u32,projected_args:const u32[:],depth:i64,words:WordBuffer&)->types::Node,Error {
 let family=self_.source.checked.effect_families[family_idx];
 let param_list=self_.source.checked.types.list(family.parameters);
 let old_vars=word_runs.alloc_slice(param_list.len);
 for pi in 0..param_list.len { old_vars[pi]=self_.source.checked.types.head(param_list[pi],0); }
 let ops=self_.source.checked.types.list(family.operations);
 if family.callable && ops.len==1 {
  let tmpl=self_.source.checked.effect_templates[ops[0]];
  let param,e1=self_.projectEffectTypeSubst(tmpl.parameter,old_vars,projected_args,depth+1);
  if e1!=Error.none { word_runs.free_slice(old_vars); return types::Node{tag:types::Tag.unit, ..},e1; }
  let res,e2=self_.projectEffectTypeSubst(tmpl.result,old_vars,projected_args,depth+1);
  word_runs.free_slice(old_vars);
  if e2!=Error.none { return types::Node{tag:types::Tag.unit, ..},e2; }
  return types::Node{tag:types::Tag.function,a:param,b:res,c:0, ..},Error.none;
 }
 for op_i in 0..ops.len {
  let tmpl=self_.source.checked.effect_templates[ops[op_i]];
  let es=self_.saveFieldName(tmpl.name);
  if es!=Error.none { word_runs.free_slice(old_vars); return types::Node{tag:types::Tag.unit, ..},es; }
  let param,e1=self_.projectEffectTypeSubst(tmpl.parameter,old_vars,projected_args,depth+1);
  if e1!=Error.none { word_runs.free_slice(old_vars); return types::Node{tag:types::Tag.unit, ..},e1; }
  let res,e2=self_.projectEffectTypeSubst(tmpl.result,old_vars,projected_args,depth+1);
  if e2!=Error.none { word_runs.free_slice(old_vars); return types::Node{tag:types::Tag.unit, ..},e2; }
  let fn_ty,e3=self_.addType(types::Node{tag:types::Tag.function,a:param,b:res,c:0, ..});
  if e3!=Error.none { word_runs.free_slice(old_vars); return types::Node{tag:types::Tag.unit, ..},e3; }
  let e4=builder::append(words,tmpl.name);
  if e4!=Error.none { word_runs.free_slice(old_vars); return types::Node{tag:types::Tag.unit, ..},e4; }
  let e5=builder::append(words,fn_ty);
  if e5!=Error.none { word_runs.free_slice(old_vars); return types::Node{tag:types::Tag.unit, ..},e5; }
 }
 word_runs.free_slice(old_vars);
 let span,es=self_.saveTypes(words.items);
 return types::Node{tag:types::Tag.record,a:span.start,b:ops.len as u32, ..},es;
}
recursive fn projectTypeShape(self_:Builder&,source:u32,original:types::Node,depth:i64,ef_opt:opt::Option<u32>)->types::Node,Error {let tag=original.tag;var value=original;match tag {
 usage=>{let a,error=self_.projectType(original.a,depth+1);if error!=Error.none {return value,error;}var c:u32=0;if original.c!=0 {let projected,error=self_.projectType(original.c,depth+1);if error!=Error.none {return value,error;}c=projected;}return types::Node{tag:tag,a:a,b:original.b,c:c, ..},Error.none;},
 bound=>{return types::Node{tag:tag,a:original.a,b:original.b, ..},Error.none;},
 forall,existential=>{
  let binders=self_.source.checked.types.list(types::List{original.b,original.c, ..});
  if binders.len<=8 {
   var small:u32[8]=[0;8];
   for i in 0..binders.len {let projected,error=self_.projectType(binders[i],depth+1);if error!=Error.none {return value,error;}small[i]=projected;}
   let body,error=self_.projectType(original.a,depth+1);if error!=Error.none {return value,error;}
   let span,error=self_.saveTypes(small[..binders.len]);
   return types::Node{tag:tag,a:body,b:span.start,c:span.len, ..},error;
  }
  var words=WordBuffer{..};for binder in binders {let projected,error=self_.projectType(binder,depth+1);if error!=Error.none {builder::deinit(words);return value,error;}let error=builder::append(words,projected);if error!=Error.none {builder::deinit(words);return value,error;}}let body,error=self_.projectType(original.a,depth+1);if error!=Error.none {builder::deinit(words);return value,error;}let span,error=self_.saveTypes(words.items);builder::deinit(words);return types::Node{tag:tag,a:body,b:span.start,c:span.len, ..},error;
 },
 variable=>{let index=self_.scratch.variable_count;self_.scratch.variable_count+=1;return types::Node{tag:tag,a:index, ..},Error.none;},
 function=>{let a,error=self_.projectType(original.a,depth+1);if error!=Error.none {return value,error;}let b,error=self_.projectType(original.b,depth+1);if error!=Error.none {return value,error;}let c,error=self_.projectRow(original.c,depth+1);return types::Node{tag:tag,a:a,b:b,c:c, ..},error;},
 product=>{
  let children=self_.source.checked.types.list(types::List{original.a,original.b, ..});
  if children.len<=8 {
   var small:u32[8]=[0;8];
   for i in 0..children.len {let projected,error=self_.projectType(children[i],depth+1);if error!=Error.none {return value,error;}small[i]=projected;}
   let span,error=self_.saveTypes(small[..children.len]);
   return types::Node{tag:tag,a:span.start,b:span.len, ..},error;
  }
  var words=WordBuffer{..};for child in children {let projected,error=self_.projectType(child,depth+1);if error!=Error.none {builder::deinit(words);return value,error;}let error=builder::append(words,projected);if error!=Error.none {builder::deinit(words);return value,error;}}let span,error=self_.saveTypes(words.items);builder::deinit(words);return types::Node{tag:tag,a:span.start,b:span.len, ..},error;
 },
 record=>{
  if original.b<=8 {
   var small:u32[16]=[0;16];
   let count=original.b as i64;
   for index in 0..count {
    let field=self_.source.checked.types.recordField(original,index);
    let error=self_.saveFieldName(field.name);if error!=Error.none {return value,error;}
    let projected,error=self_.projectType(field.ty,depth+1);if error!=Error.none {return value,error;}
    small[index*2]=field.name;small[index*2+1]=projected;
   }
   let span,error=self_.saveTypes(small[..count*2]);
   return types::Node{tag:tag,a:span.start,b:original.b, ..},error;
  }
  var words=WordBuffer{..};for index in 0..original.b {let field=self_.source.checked.types.recordField(original,index);let error=self_.saveFieldName(field.name);if error!=Error.none {builder::deinit(words);return value,error;}let error=builder::append(words,field.name);if error!=Error.none {builder::deinit(words);return value,error;}let projected,error=self_.projectType(field.ty,depth+1);if error!=Error.none {builder::deinit(words);return value,error;}let error=builder::append(words,projected);if error!=Error.none {builder::deinit(words);return value,error;}}let span,error=self_.saveTypes(words.items);builder::deinit(words);return types::Node{tag:tag,a:span.start,b:original.b, ..},error;
 },
 nominal,projection,instance_selection=>{
  if tag==types::Tag.nominal && ef_opt.present {
   let arguments=self_.source.checked.types.nominalArguments(original);
   var words=WordBuffer{..};
   var pargs=WordBuffer{..};
   for argument in arguments {
    let projected,error=self_.projectType(argument,depth+1);
    if error!=Error.none { builder::deinit(pargs); builder::deinit(words); return value,error; }
    let e2=builder::append(pargs,projected);
    if e2!=Error.none { builder::deinit(pargs); builder::deinit(words); return value,e2; }
   }
   let res,err=self_.projectEffectFamilyFromArgs(ef_opt.value,pargs.items,depth+1,words);
   builder::deinit(pargs);
   builder::deinit(words);
   return res,err;
  }
  let arguments=self_.source.checked.types.nominalArguments(original);
  if tag==types::Tag.nominal && arguments.len==0 {let span,error=self_.saveTypes([0 as u32]);return types::Node{tag:tag,a:original.a,b:original.b,c:span.start, ..},error;}
  if arguments.len<=6 {
   var small:u32[8]=[0;8];
   small[0]=arguments.len as u32;
   var len:i64=1;
   for i in 0..arguments.len {
    let projected,error=self_.projectType(arguments[i],depth+1);if error!=Error.none {return value,error;}
    small[len]=projected;len+=1;
   }
   if tag==types::Tag.projection {
    let pmem=self_.source.checked.types.projectionMember(original);
    let ferr=self_.saveFieldName(pmem);if ferr!=Error.none {return value,ferr;}
    small[len]=pmem;len+=1;
   }
   let span,error=self_.saveTypes(small[..len]);
   return types::Node{tag:tag,a:original.a,b:original.b,c:span.start, ..},error;
  }
  var words=WordBuffer{..};let error=builder::append(words,arguments.len as u32);if error!=Error.none {builder::deinit(words);return value,error;}for argument in arguments {let projected,error=self_.projectType(argument,depth+1);if error!=Error.none {builder::deinit(words);return value,error;}let error=builder::append(words,projected);if error!=Error.none {builder::deinit(words);return value,error;}}if tag==types::Tag.projection {let pmem=self_.source.checked.types.projectionMember(original);let ferr=self_.saveFieldName(pmem);if ferr!=Error.none {builder::deinit(words);return value,ferr;}let error=builder::append(words,pmem);if error!=Error.none {builder::deinit(words);return value,error;}}let span,error=self_.saveTypes(words.items);builder::deinit(words);return types::Node{tag:tag,a:original.a,b:original.b,c:span.start, ..},error;},
 scoped=>{let a,error=self_.projectOperationNominal(original.a,depth+1);if error!=Error.none {return value,error;}var c=original.c;if original.b==0 {let projected,error=self_.projectType(original.c,depth+1);if error!=Error.none {return value,error;}c=projected;}return types::Node{tag:tag,a:a,b:original.b,c:c, ..},Error.none;},
 array=>{let a,error=self_.projectType(original.a,depth+1);return types::Node{tag:tag,a:a, ..},error;},
 provider=>{let a,error=self_.projectOperationNominal(original.a,depth+1);if error!=Error.none {return value,error;}let c,error=self_.projectRow(original.c,depth+1);return types::Node{tag:tag,a:a,c:c, ..},error;},
 state_provider=>{let a,error=self_.projectOperationNominal(original.a,depth+1);if error!=Error.none {return value,error;}let b,error=self_.projectOperationNominal(original.b,depth+1);if error!=Error.none {return value,error;}let c,error=self_.projectType(original.c,depth+1);return types::Node{tag:tag,a:a,b:b,c:c, ..},error;},_=>{return original,Error.none;},}}
fn projectRowVariable(self_:Builder&,variable:u32)->u32,Error {if variable>=self_.scratch.effect_variable_map.len {return 0,Error.core_limit;}if self_.scratch.effect_variable_map[variable]!=0 {return self_.scratch.effect_variable_map[variable]-1,Error.none;}if self_.scratch.effect_variable_count==0xffffffff {return 0,Error.core_limit;}let id=self_.scratch.effect_variable_count;self_.scratch.effect_variable_count+=1;self_.scratch.effect_variable_map[variable]=id+1;return id,Error.none;}
recursive fn projectInstance(self_:Builder&,original:Identity,depth:i64)->Identity,Error {if original.unit!=0 || original.decl==0 {return original,Error.none;}let projected,error=self_.projectType(original.decl,depth+1);if error!=Error.none {return Identity{0,0, ..},error;}let node=self_.tables.type_nodes[projected];if node.tag==types::Tag.scoped {return Identity{node.b,node.c, ..},Error.none;}if node.tag!=types::Tag.variable && node.tag!=types::Tag.instance_selection {return Identity{0,0, ..},Error.core_limit;}return Identity{0,projected, ..},Error.none;}
recursive fn projectOperation(self_:Builder&,label:u32,depth:i64)->u32,Error {
 if depth>=1024 || label==0 || label>=self_.scratch.effect_operation_map.len {return 0,Error.core_limit;}
 if self_.scratch.effect_operation_map[label]!=0 {return self_.scratch.effect_operation_map[label],Error.none;}
 let source=self_.source.checked.types.operations.items[label];
 let args=self_.source.checked.types.list(source.arguments);
 if args.len<=8 {
  var small:u32[8]=[0;8];
  for i in 0..args.len {let projected,error=self_.projectType(args[i],depth+1);if error!=Error.none {return 0,error;}small[i]=projected;}
  let arguments,error=self_.saveTypes(small[..args.len]);if error!=Error.none {return 0,error;}
  if self_.tables.effect_operations.len==0xffffffff {return 0,Error.core_limit;}
  let id=self_.tables.effect_operations.len as u32;
  let instance,error=self_.projectInstance(source.instance,depth+1);if error!=Error.none {return 0,error;}
  self_.tables.effect_operations.push(types::Operation{identity:source.identity,arguments:arguments,instance:instance, ..});
  self_.scratch.effect_operation_map[label]=id;
  return id,Error.none;
 }
 var values=WordBuffer{..};let result,error=projectOperationValues(self_,label,source,depth,values);builder::deinit(values);return result,error;
}
recursive fn projectOperationValues(self_:Builder&,label:u32,source:types::Operation,depth:i64,values:WordBuffer&)->u32,Error {for argument in self_.source.checked.types.list(source.arguments) {let projected,error=self_.projectType(argument,depth+1);if error!=Error.none {return 0,error;}let error=builder::append(values,projected);if error!=Error.none {return 0,error;}}let arguments,error=self_.saveTypes(values.items);if error!=Error.none {return 0,error;}if self_.tables.effect_operations.len==0xffffffff {return 0,Error.core_limit;}let id=self_.tables.effect_operations.len as u32;let instance,error=self_.projectInstance(source.instance,depth+1);if error!=Error.none {return 0,error;}self_.tables.effect_operations.push(types::Operation{identity:source.identity,arguments:arguments,instance:instance, ..});self_.scratch.effect_operation_map[label]=id;return id,Error.none;}
recursive fn projectRow(self_:Builder&,source:u32,depth:i64)->u32,Error {
 if source==0 {return 0,Error.none;}
 if depth>=1024 || source>=self_.scratch.effect_row_map.len {return 0,Error.core_limit;}
 if self_.scratch.effect_row_map[source]!=0 {return self_.scratch.effect_row_map[source]-1,Error.none;}
 let original=self_.source.checked.types.effects.node(source);
 if original.labels.len<=8 {
  var small:u32[8]=[0;8];
  let label_list=self_.source.checked.types.effects.list(original.labels);
  for i in 0..label_list.len {let projected,error=self_.projectOperation(label_list[i],depth+1);if error!=Error.none {return 0,error;}small[i]=projected;}
  var tail=effects::Tail.closed;
  match original.tail {
   closed=>{},
   variable payload=>{let variable,error=self_.projectRowVariable(payload.value);if error!=Error.none {return 0,error;}tail=effects::Tail.variable{value:variable, ..};},
   parameter payload=>{tail=effects::Tail.parameter{value:payload.value, ..};},
   formal payload=>{let formal,error=self_.projectType(payload.value,depth+1);if error!=Error.none {return 0,error;}tail=effects::Tail.formal{value:formal, ..};},
  }
  if label_list.len==0 && tail==effects::Tail.closed {self_.scratch.effect_row_map[source]=1;return 0,Error.none;}
  if self_.tables.effect_rows.len==0xffffffff || label_list.len>0xffffffff-self_.tables.effect_labels.len {return 0,Error.core_limit;}
  let start=self_.tables.effect_labels.len as u32;
  if label_list.len!=0 {self_.tables.effect_labels.append(small[..label_list.len]);}
  let id=self_.tables.effect_rows.len as u32;
  self_.tables.effect_rows.push(effects::Row{labels:effects::List{start,label_list.len as u32, ..},tail:tail, ..});
  self_.scratch.effect_row_map[source]=id+1;
  return id,Error.none;
 }
 var labels=WordBuffer{..};let result,error=projectRowLabels(self_,source,original,depth,labels);builder::deinit(labels);return result,error;
}
recursive fn projectRowLabels(self_:Builder&,source:u32,original:effects::Row,depth:i64,labels:WordBuffer&)->u32,Error {for label in self_.source.checked.types.effects.list(original.labels) {let projected,error=self_.projectOperation(label,depth+1);if error!=Error.none {return 0,error;}let error=builder::append(labels,projected);if error!=Error.none {return 0,error;}}var tail=effects::Tail.closed;match original.tail {closed=>{},variable payload=>{let variable,error=self_.projectRowVariable(payload.value);if error!=Error.none {return 0,error;}tail=effects::Tail.variable{value:variable, ..};},parameter payload=>{tail=effects::Tail.parameter{value:payload.value, ..};},formal payload=>{let formal,error=self_.projectType(payload.value,depth+1);if error!=Error.none {return 0,error;}tail=effects::Tail.formal{value:formal, ..};},}if labels.items.len==0 && tail==effects::Tail.closed {self_.scratch.effect_row_map[source]=1;return 0,Error.none;}if self_.tables.effect_rows.len==0xffffffff || labels.items.len>0xffffffff-self_.tables.effect_labels.len {return 0,Error.core_limit;}let start=self_.tables.effect_labels.len as u32;self_.tables.effect_labels.append(labels.items);let id=self_.tables.effect_rows.len as u32;self_.tables.effect_rows.push(effects::Row{labels:effects::List{start,labels.items.len as u32, ..},tail:tail, ..});self_.scratch.effect_row_map[source]=id+1;return id,Error.none;}
fn saveTypes(self_:Builder&,values:const u32[:])->types::List,Error {if values.len>0xffffffff-self_.tables.type_extra.len {return types::List{..},Error.core_limit;}let start=self_.tables.type_extra.len as u32;if values.len!=0 {self_.tables.type_extra.append(values);}return types::List{start,values.len as u32, ..},Error.none;}
fn projectScheme(self_:Builder&,scheme:types::Scheme,local:bool)->types::Scheme,Error {let root,error=self_.projectType(scheme.root,0);if error!=Error.none {return types::Scheme{..},error;}if scheme.variables.len==0 && scheme.row_variables.len==0 && scheme.closed_rows.len==0 && scheme.obligations.len==0 && scheme.generative.len==0 && self_.tables.type_nodes[root].tag!=types::Tag.forall {
  let empty,error=self_.saveTypes([]);
  if error!=Error.none {return types::Scheme{..},error;}
  return types::Scheme{root:root,variables:empty,row_variables:empty,closed_rows:empty,obligations:types::List{self_.tables.obligations.len as u32,0,..},generative:empty,..},Error.none;
 }
 var variables=WordBuffer{..};var rows=WordBuffer{..};let result,error=projectSchemeLists(self_,scheme,local,root,variables,rows);builder::deinit(variables);builder::deinit(rows);return result,error;}
fn wordContains(words:const u32[:],value:u32)->bool {for word in words {if word==value {return true;}}return false;}
fn projectSchemeLists(self_:Builder&,scheme:types::Scheme,local:bool,root:u32,variables:WordBuffer&,rows:WordBuffer&)->types::Scheme,Error {for id in self_.source.checked.types.list(scheme.variables) {let projected,error=self_.projectType(id,0);if error!=Error.none {return types::Scheme{..},error;}let tag=self_.tables.type_nodes[root].tag;if local && tag!=types::Tag.forall && tag!=types::Tag.existential {if self_.tables.type_nodes[projected].tag!=types::Tag.variable || wordContains(variables.items,projected) {continue;}}let error=builder::append(variables,projected);if error!=Error.none {return types::Scheme{..},error;}}var universal=root;var scopes:i64=0;while self_.tables.type_nodes[universal].tag==types::Tag.forall {if scopes==128 {return types::Scheme{..},Error.core_limit;}scopes+=1;let quantifier=self_.tables.type_nodes[universal];let error=builder::appendSlice(variables,self_.tables.type_extra[quantifier.b..quantifier.b+quantifier.c]);if error!=Error.none {return types::Scheme{..},error;}universal=quantifier.a;}let span,error=self_.saveTypes(variables.items);if error!=Error.none {return types::Scheme{..},error;}for variable in self_.source.checked.types.list(scheme.row_variables) {let projected,error=self_.projectRowVariable(variable);if error!=Error.none {return types::Scheme{..},error;}let error=builder::append(rows,projected);if error!=Error.none {return types::Scheme{..},error;}}let row_span,error=self_.saveTypes(rows.items);if error!=Error.none {return types::Scheme{..},error;}rows.clear();for variable in self_.source.checked.types.list(scheme.closed_rows) {let projected,error=self_.projectRowVariable(variable);if error!=Error.none {return types::Scheme{..},error;}let error=builder::append(rows,projected);if error!=Error.none {return types::Scheme{..},error;}}let closed_span,error=self_.saveTypes(rows.items);if error!=Error.none {return types::Scheme{..},error;}let start=self_.tables.obligations.len as u32;for value in self_.source.checked.obligations[scheme.obligations.start..scheme.obligations.start+scheme.obligations.len] {let error=self_.projectObligation(value);if error!=Error.none {return types::Scheme{..},error;}}let generative,error=self_.projectPublic(scheme.generative,false);if error!=Error.none {return types::Scheme{..},error;}return types::Scheme{ root:root, variables:span, row_variables:row_span, closed_rows:closed_span, obligations:types::List{start,(self_.tables.obligations.len-start) as u32, ..}, generative:generative, .. },Error.none;}
fn projectObligation(self_:Builder&,value:types::Obligation)->Error {let ty,error=self_.projectType(value.ty,0);if error!=Error.none {return error;}let result,error=self_.projectType(value.result,0);if error!=Error.none {return error;}let other,error=self_.projectType(value.other,0);if error!=Error.none {return error;}let signature,error=self_.projectType(value.signature,0);if error!=Error.none {return error;}var identity=value.identity;
if value.kind==types::ObligationKind.callee_use {identity.decl=self_.mappedBinding(identity.decl);}
var diagnostic_name=core::Name{..};if value.explicit && value.name!=0 {let name,error=self_.saveName(self_.source.names.get(value.name));if error!=Error.none {return error;}diagnostic_name=name;}self_.tables.obligations.push(core::Obligation{ty:ty,kind:value.kind,span:self_.source.checked.diagnosticSpan(self_.source.tree,value.source),name:value.name,result:result,other:other,signature:signature,operator:value.operator,identity:identity,explicit:value.explicit,qualification_span:value.qualification_span,qualification_unit:value.qualification_unit,diagnostic_name:diagnostic_name, ..});return Error.none;}
fn projectPublic(self_:Builder&,public:types::List,rows:bool)->types::List,Error {
 if public.len==0 {return self_.saveTypes([]);}
 if public.len<=8 {
  var small:u32[8]=[0;8];
  let items=self_.source.checked.types.list(public);
  for i in 0..items.len {
   if rows {let value,error=self_.projectRowVariable(items[i]);if error!=Error.none {return types::List{..},error;}small[i]=value;}
   else {let value,error=self_.projectType(items[i],0);if error!=Error.none {return types::List{..},error;}small[i]=value;}
  }
  return self_.saveTypes(small[..items.len]);
 }
 var values=WordBuffer{..};let result,error=projectPublicValues(self_,public,rows,values);builder::deinit(values);return result,error;
}
fn projectPublicValues(self_:Builder&,public:types::List,rows:bool,values:WordBuffer&)->types::List,Error {for id in self_.source.checked.types.list(public) {var projected:u32=0;if rows {let value,error=self_.projectRowVariable(id);if error!=Error.none {return types::List{..},error;}projected=value;}else {let value,error=self_.projectType(id,0);if error!=Error.none {return types::List{..},error;}projected=value;}let error=builder::append(values,projected);if error!=Error.none {return types::List{..},error;}}return self_.saveTypes(values.items);}
fn reserve(self_:Builder&,source:u32)->u32,Error {if self_.tables.nodes.len==0xffffffff {return 0,Error.core_limit;}let id=self_.tables.nodes.len as u32;self_.tables.nodes.push(core::Node{tag:core::Tag.invalid, ..});self_.tables.spans.push(self_.source.checked.diagnosticSpan(self_.source.tree,source));self_.tables.merge_ranges.push(List{..});if self_.tables.dispatch_signatures.len!=0 || self_.scratch.signature_sources.len!=0 {self_.tables.dispatch_signatures.push(0);}return id,Error.none;}
fn make(self_:Builder&,source:u32,value:core::Node)->u32,Error {
 if self_.tables.nodes.len==0xffffffff {return 0,Error.core_limit;}
 if !self_.scratch.body_non_scalar {
  match value.tag {
   constant,scalar,logical,if_value,if_stmt,block_,suite,return_,break_,product,record=>{},
   bind=>{if value.c>=2 {self_.scratch.body_non_scalar=true;}},
   project=>{if (value.b as i64)>=self_.tables.projections.len || self_.tables.projections[value.b].variants.len==0 {self_.scratch.body_non_scalar=true;}},
   reference=>{
    if (value.a as i64)>=self_.tables.references.len {self_.scratch.body_non_scalar=true;}
    else {
     let rtarget=self_.tables.references[value.a];
     if rtarget.unit!=0 || (rtarget.binding as i64)>=self_.tables.bindings.len {self_.scratch.body_non_scalar=true;}
     else {
      let bk=self_.tables.bindings[rtarget.binding].kind;
      if bk!=iface::Kind.local && bk!=iface::Kind.parameter {self_.scratch.body_non_scalar=true;}
     }
    }
   },
   _=>{self_.scratch.body_non_scalar=true;},
  }
 }
 let id=self_.tables.nodes.len as u32;
 self_.tables.nodes.push(value);
 self_.tables.spans.push(self_.source.checked.diagnosticSpan(self_.source.tree,source));
 self_.tables.merge_ranges.push(List{..});
 if self_.tables.dispatch_signatures.len!=0 || self_.scratch.signature_sources.len!=0 {self_.tables.dispatch_signatures.push(0);}
 if value.tag==core::Tag.project && self_.tables.projections[value.b].diagnostic_point==0 {let field=self_.tables.projections[value.b].field;var member_point:u32=0;var matches:i64=0;var next:u32=0;if source<self_.scratch.member_origin_heads.len {next=self_.scratch.member_origin_heads[source];}while next!=0 {let index=next-1;let origin=self_.source.tree.operator_origins.items[index];next=self_.scratch.member_origin_next[index];if origin.member!=field {continue;}matches+=1;member_point=origin.member_point;if matches==2 {break;}}if matches==1 {let ordinary=self_.source.tree.span(source);let selected=self_.source.checked.diagnosticSpan(self_.source.tree,source);var point=member_point;if selected.start!=ordinary.start || selected.end!=ordinary.end {point=selected.start;}self_.tables.projections[value.b].diagnostic_point=point;}}
 if value.tag==core::Tag.bind && value.a!=0 && value.a<self_.tables.bindings.len {self_.tables.bindings[value.a].initializer=value.b;if self_.tables.nodes[value.b].tag==core::Tag.closure {let template .= self_.tables.closures[self_.tables.nodes[value.b].a];if template.qualifier==0 {template.qualifier=value.a;}}}if self_.scratch.signature_sources.len!=0 && self_.scratch.signature_sources[source]!=0 {let signature,error=self_.projectType(self_.scratch.signature_sources[source],0);if error!=Error.none {return 0,error;}let callable=self_.tables.type_nodes[signature];if value.tag==core::Tag.project && callable.tag==types::Tag.function {let projected,error=self_.addType(types::Node{tag:types::Tag.function,a:self_.tables.nodes[value.a].ty,b:value.ty,c:callable.c, ..});if error!=Error.none {return 0,error;}self_.tables.dispatch_signatures[id]=projected;}else {self_.tables.dispatch_signatures[id]=signature;}}return id,Error.none;
}
fn save(self_:Builder&,values:const u32[:])->List,Error {if values.len>0xffffffff-self_.tables.extra.len {return List{..},Error.core_limit;}let start=self_.tables.extra.len as u32;self_.tables.extra.append(values);return List{start,values.len as u32, ..},Error.none;}
fn unwrap(self_:const Builder&,original:u32)->u32 {var source=original;while self_.source.tree.node(source).tag==ast::tag_group {source=self_.source.tree.node(source).a;}return source;}
fn mappedBinding(self_:const Builder&,binding:u32)->u32 {
 if self_.scratch.binding_map.len==0 || binding>=self_.scratch.binding_map.len {return binding;}
 return self_.scratch.binding_map[binding];
}
fn target(self_:const Builder&,binding:u32)->core::BindingRef {if binding>=self_.source.checked.bindings.len {return core::BindingRef{binding:binding, ..};}let value=self_.source.checked.bindings[binding];if value.external.present {let external=value.external.value;return core::BindingRef{unit:external.unit,binding:external.binding, ..};}return core::BindingRef{binding:self_.mappedBinding(binding), ..};}
fn typeOf(self_:Builder&,source:u32)->u32,Error {return self_.projectType(self_.source.checked.expr_types[source],0);}
fn referenceNode(self_:Builder&,source:u32,binding:u32,ty:u32)->u32,Error {let index=self_.tables.references.len as u32;self_.tables.references.push(self_.target(binding));return self_.make(source,core::Node{tag:core::Tag.reference,ty:ty,a:index, ..});}
// A source symbol is a one-based index in this builder's name pool.
fn markFieldName(self_:Builder&,symbol:u32)->bool {
 if self_.scratch.saved_fields.len==0 {
  self_.scratch.saved_fields=word_runs.alloc_slice(1+self_.source.names.entries.len/32);
 }
 let index=symbol>>5;
 if index>=self_.scratch.saved_fields.len {
  // A retained table can outlive the symbol view used for the current edit.
  for name in self_.tables.field_names {if name.symbol==symbol {return false;}}
  return true;
 }
 let mask=(1 as u32)<<(symbol&31);
 let old=self_.scratch.saved_fields[index];
 if (old&mask)!=0 {return false;}
 self_.scratch.saved_fields[index]=old|mask;
 return true;
}
fn saveFieldName(self_:Builder&,symbol:u32)->Error {
 if symbol==0 || !markFieldName(self_,symbol) {return Error.none;}
 let spelling,error=self_.saveName(self_.source.names.get(symbol));
 if error!=Error.none {return error;}
 self_.tables.field_names.push(core::FieldName{symbol:symbol,spelling:spelling,..});
 return Error.none;
}
fn projectionIndex(self_:Builder&,catalog:u32,source_type:u32,result_type:u32)->u32,Error {let metadata=self_.source.checked.projection_catalog[catalog];let error=self_.saveFieldName(metadata.field);if error!=Error.none {return 0,error;}let start=self_.tables.projection_variants.len as u32;let words=self_.source.checked.types.list(metadata.variants);var offset:i64=0;while offset<words.len {self_.tables.projection_variants.push(core::ProjectionVariant{tag:words[offset],field:words[offset+1], ..});offset+=2;}let index=self_.tables.projections.len as u32;self_.tables.projections.push(core::Projection{nominal:metadata.nominal,field:metadata.field,source_type:source_type,result_type:result_type,variants:List{start,(words.len/2) as u32, ..}, ..});return index,Error.none;}
fn directProjection(self_:Builder&,source_type:u32,result_type:u32,field:u32)->u32,Error {let start=self_.tables.projection_variants.len as u32;self_.tables.projection_variants.push(core::ProjectionVariant{tag:0,field:field, ..});let index=self_.tables.projections.len as u32;self_.tables.projections.push(core::Projection{nominal:Identity{0,0, ..},source_type:source_type,result_type:result_type,variants:List{start,1, ..}, ..});return index,Error.none;}
fn resolvedReference(self_:Builder&,source:u32,ty:u32)->u32,Error {let binding=self_.source.checked.resolved[source];if binding==0 {let error=self_.diagnostic(core::Code.unresolved_binding,source);return 0,error;}return self_.projectedReference(source,binding,ty,source);}
fn projectedReferencePrefix(self_:Builder&,source:u32,binding:u32,path_source:u32,limit:i64)->u32,Error {let path=selectedAccessPath(self_,path_source);let types=self_.source.checked.types.list(self_.source.checked.access_types[path_source]);if types.len!=path.len+1 {let error=self_.diagnostic(core::Code.unresolved_binding,source);return 0,error;}let first_type,error=self_.projectType(types[0],0);if error!=Error.none {return 0,error;}let first,error=self_.referenceNode(source,binding,first_type);if error!=Error.none {return 0,error;}var result=first;for index in 0..limit {let catalog=path[index];let result_type,error=self_.projectType(types[index+1],0);if error!=Error.none {return 0,error;}let meta=self_.source.checked.projection_catalog[catalog];if meta.nominal.unit==0xffffffff && meta.nominal.decl==0xfffffffe {let widened,werr=self_.emitDomainCoercion(source,result,self_.tables.nodes[result].ty,result_type);if werr!=Error.none {return 0,werr;}result=widened;}else if meta.nominal.unit==0xffffffff {let called,cerr=self_.namedCall(source,meta.nominal.decl,[result],result_type);if cerr!=Error.none {return 0,cerr;}result=called;}else {let projection,error=self_.projectionIndex(catalog,self_.tables.nodes[result].ty,result_type);if error!=Error.none {return 0,error;}let projected,error=self_.make(source,core::Node{tag:core::Tag.project,ty:result_type,a:result,b:projection, ..});if error!=Error.none {return 0,error;}result=projected;}}return result,Error.none;}
fn projectedReference(self_:Builder&,source:u32,binding:u32,ty:u32,path_source:u32)->u32,Error {let path=selectedAccessPath(self_,path_source);if path.len==0 {return self_.referenceNode(source,binding,ty);}return self_.projectedReferencePrefix(source,binding,path_source,path.len);}
recursive fn productExpression(self_:Builder&,source:u32,ty:u32,tag:core::Tag,depth:i64)->u32,Error {var values=WordBuffer{..};let result,error=productExpressionValues(self_,source,ty,tag,depth,values);builder::deinit(values);return result,error;}
recursive fn productExpressionValues(self_:Builder&,source:u32,ty:u32,tag:core::Tag,depth:i64,values:WordBuffer&)->u32,Error {let ast_walk_3_source=source;let ast_walk_3_count=self_.source.tree.children(ast_walk_3_source).len;for ast_walk_3_index in 0..ast_walk_3_count {let child=self_.source.tree.children(ast_walk_3_source)[ast_walk_3_index];let value,error=self_.expression(child,depth+1);if error!=Error.none {return 0,error;}let error=builder::append(values,value);if error!=Error.none {return 0,error;}}let range,error=self_.save(values.items);if error!=Error.none {return 0,error;}return self_.make(source,core::Node{tag:tag,ty:ty,a:range.start,b:range.len, ..});}
fn coreIntDomainCarrier(self_:const Builder&,ty:u32)->u32 {
 if ty==0 || (ty as i64)>=self_.tables.type_nodes.len {return 0;}
 let n=self_.tables.type_nodes[ty];
 if n.tag==types::Tag.nominal && n.a==0xffffffff && n.b==storage::int_domain {
  let count=self_.tables.type_extra[n.c];
  if count>=2 {return self_.tables.type_extra[n.c+1];}
 }
 return 0;
}
fn coreStrDomainRecord(self_:const Builder&,ty:u32)->u32 {
 if ty==0 || (ty as i64)>=self_.tables.type_nodes.len {return 0;}
 let n=self_.tables.type_nodes[ty];
 if n.tag==types::Tag.nominal && n.a==0xffffffff && n.b==storage::str_domain {
  let count=self_.tables.type_extra[n.c];
  if count==1 {return self_.tables.type_extra[n.c+1];}
 }
 return 0;
}
fn coreStrDomainIndex(self_:const Builder&,ty:u32,sym:u32)->i64 {
 let rec_id=coreStrDomainRecord(self_,ty);
 if rec_id==0 {return -1;}
 let rec=self_.tables.type_nodes[rec_id];
 if rec.tag!=types::Tag.record {return -1;}
 for i in 0..rec.b {
  if self_.tables.type_extra[rec.a+i*2]==sym {return i as i64;}
 }
 return -1;
}
fn isCoreNominalTy(self_:const Builder&,ty:u32)->bool {
 var cur=ty;
 if cur!=0 && self_.tables.type_nodes[cur].tag==types::Tag.usage {cur=self_.tables.type_nodes[cur].a;}
 return cur!=0 && self_.tables.type_nodes[cur].tag==types::Tag.nominal && coreStrDomainRecord(self_,cur)==0 && coreIntDomainCarrier(self_,cur)==0;
}
recursive fn emitDomainCoercion(self_:Builder&,source:u32,val_node:u32,from_ty:u32,to_ty:u32)->u32,Error {
 if from_ty==to_ty || to_ty==0 {return val_node,Error.none;}
 let to_node=self_.tables.type_nodes[to_ty];
 let original=self_.tables.type_nodes[from_ty];
 if to_node.tag==types::Tag.function && original.tag==types::Tag.function && self_.tables.type_nodes[to_node.a].tag==types::Tag.array {
  let input=self_.tables.type_nodes[original.a];
  if input.tag==types::Tag.nominal && input.a==0xffffffff && input.b==storage::view {
   // Lower the same capture-free adapter as `func xs => reader (&xs[..])`.
   let span=self_.source.tree.span(source);
   let binding=self_.tables.bindings.len as u32;
   self_.tables.bindings.push(core::Binding{kind:iface::Kind.parameter,ty:to_node.a,scheme:types::Scheme{root:to_node.a, ..},target:core::BindingRef{binding:0, ..},span:span, ..});
   let param=core::Parameter{binding:binding,ty:to_node.a,span:span, ..};
   let arg,err=self_.referenceNode(source,binding,to_node.a);
   if err!=Error.none {return 0,err;}
   let args,err=self_.save([arg]);
   if err!=Error.none {return 0,err;}
   let view,err=self_.make(source,core::Node{tag:core::Tag.storage,ty:original.a,a:args.start,b:args.len,c:ops::opCode(ops::Op.full_view), ..});
   if err!=Error.none {return 0,err;}
   let call,err=self_.make(source,core::Node{tag:core::Tag.apply,ty:original.b,a:val_node,b:view, ..});
   if err!=Error.none {return 0,err;}
   let index=self_.tables.closures.len as u32;
   self_.tables.closures.push(core::ClosureInfo{body:call,parameter:param,captures:List{..},function_type:to_ty, ..});
   return self_.make(source,core::Node{tag:core::Tag.closure,ty:to_ty,a:index, ..});
  }
 }
 if to_node.tag==types::Tag.nominal && to_node.a==0xffffffff && (to_node.b==storage::view || to_node.b==storage::sized_view) {
  let from_node=self_.tables.type_nodes[from_ty];
  if !(from_node.tag==types::Tag.nominal && from_node.a==0xffffffff && (from_node.b==storage::view || from_node.b==storage::sized_view)) {
   var collection=val_node;
   if coreStrDomainRecord(self_,from_ty)!=0 {
    // A literal union is a tag. Decode its code points before borrowing.
    let text,terr=self_.addType(types::Node{tag:types::Tag.array,a:types::u32_type, ..});
    if terr!=Error.none {return 0,terr;}
    let decoded,derr=self_.emitDomainCoercion(source,val_node,from_ty,text);
    if derr!=Error.none {return 0,derr;}
    collection=decoded;
   }
   let values,verr=self_.save([collection]);
   if verr!=Error.none {return 0,verr;}
   return self_.make(source,core::Node{tag:core::Tag.storage,ty:to_ty,a:values.start,b:values.len,c:ops::opCode(ops::Op.full_view), ..});
  }
  return val_node,Error.none;
 }
 if coreIntDomainCarrier(self_,from_ty)!=0 || coreIntDomainCarrier(self_,to_ty)!=0 {
  return self_.make(source,core::Node{tag:core::Tag.scalar,op:core::Op.numeric_convert,ty:to_ty,a:val_node, ..});
 }
 let from_rec_id=coreStrDomainRecord(self_,from_ty);
 if from_rec_id!=0 {
  let from_rec=self_.tables.type_nodes[from_rec_id];
  if from_rec.tag!=types::Tag.record || from_rec.b==0 {return val_node,Error.none;}
  let to_rec_id=coreStrDomainRecord(self_,to_ty);
  let input_range,ir_err=self_.save([val_node]);
  if ir_err!=Error.none {return 0,ir_err;}
  var arms:core::MatchArm[>..<]=[];
  for i in 0..from_rec.b {
   let sym=self_.tables.type_extra[from_rec.a+i*2];
   let pat,perr=self_.addPattern(source,core::Pattern{tag:core::PatternTag.constant,ty:from_ty,a:i as u32,b:0, ..});
   if perr!=Error.none {return 0,perr;}
   let row,rerr=self_.addPatternRow([pat]);
   if rerr!=Error.none {return 0,rerr;}
   var body:u32=0;
   if to_rec_id!=0 {
    let tidx=coreStrDomainIndex(self_,to_ty,sym);
    let bnode,berr=self_.make(source,core::Node{tag:core::Tag.constant,ty:to_ty,a:if tidx>=0 {tidx as u32} else {0 as u32},b:0, ..});
    if berr!=Error.none {return 0,berr;}
    body=bnode;
   } else {
    var values=WordBuffer{..};
    let snode,serr=stringExpressionValues(self_,source,to_ty,self_.source.names.get(sym),values);
    builder::deinit(values);
    if serr!=Error.none {return 0,serr;}
    body=snode;
   }
   arms.push(core::MatchArm{rows:List{start:row,len:1, ..},body:body,span:self_.source.tree.span(source), ..});
  }
  let arm_start=self_.tables.match_arms.len as u32;
  self_.tables.match_arms.append(arms);
  let match_idx=self_.tables.matches.len as u32;
  self_.tables.matches.push(core::MatchInfo{inputs:input_range,arms:List{start:arm_start,len:arms.len as u32, ..}, ..});
  return self_.make(source,core::Node{tag:core::Tag.match_,ty:to_ty,a:match_idx, ..});
 }
 return val_node,Error.none;
}
fn emitDomainCheck(self_:Builder&,source:u32,arg_node:u32,result_ty:u32)->u32,Error {
 let rnode=self_.tables.type_nodes[result_ty];
 if rnode.tag!=types::Tag.nominal {return 0,Error.core_limit;}
 let dom_ty=self_.tables.type_extra[rnode.c+1];
 var nothing_ctor:u32=0;
 var some_ctor:u32=0;
 for ni in 1..self_.source.checked.nominals.len {
  let nom=self_.source.checked.nominals[ni];
  if nom.identity.unit==rnode.a && nom.identity.decl==rnode.b && nom.constructors.len==2 {
   let c0=self_.source.checked.types.list(nom.constructors)[0];
   let c1=self_.source.checked.types.list(nom.constructors)[1];
   if self_.source.checked.constructors[c0].payload==0 && self_.source.checked.constructors[c1].payload!=0 {
    nothing_ctor=c0; some_ctor=c1;
   } else if self_.source.checked.constructors[c1].payload==0 && self_.source.checked.constructors[c0].payload!=0 {
    nothing_ctor=c1; some_ctor=c0;
   }
   break;
  }
 }
 if nothing_ctor==0 || some_ctor==0 {return 0,Error.core_limit;}
 let nothing_val,nerr=self_.make(source,core::Node{tag:core::Tag.construct,ty:result_ty,a:nothing_ctor, ..});
 if nerr!=Error.none {return 0,nerr;}
 let carrier=coreIntDomainCarrier(self_,dom_ty);
 if carrier!=0 {
  let chk_res=self_.source.checked.types.head(self_.source.checked.expr_types[source],0);
  let chk_dom=self_.source.checked.types.head(self_.source.checked.types.nominalArguments(self_.source.checked.types.node(chk_res))[0],0);
  var segs:storage::IntSeg[16]=[storage::IntSeg{0,0};16];
  let dok,_,seg_n,_=storage::readIntDomain(self_.source.checked.types,chk_dom,segs[..]);
  if !dok || seg_n==0 {return 0,Error.core_limit;}
  let wide=carrier==types::u64_type || carrier==types::i64_type;
  let arg_ty=self_.tables.nodes[arg_node].ty;
  if self_.tables.bindings.len==0xffffffff {return 0,Error.core_limit;}
  let tmp_b=self_.tables.bindings.len as u32;
  self_.tables.bindings.push(core::Binding{kind:iface::Kind.local,ty:arg_ty,scheme:types::Scheme{root:arg_ty, ..},target:core::BindingRef{binding:0, ..},span:self_.source.tree.span(source), ..});
  let tmp_ref,rerr=self_.referenceNode(source,tmp_b,arg_ty);
  if rerr!=Error.none {return 0,rerr;}
  let tmp_ref2,rerr2=self_.referenceNode(source,tmp_b,arg_ty);
  if rerr2!=Error.none {return 0,rerr2;}
  let conv_val,cerr=self_.make(source,core::Node{tag:core::Tag.scalar,op:core::Op.numeric_convert,ty:dom_ty,a:tmp_ref2, ..});
  if cerr!=Error.none {return 0,cerr;}
  let some_val,serr=self_.make(source,core::Node{tag:core::Tag.construct,ty:result_ty,a:some_ctor,b:conv_val, ..});
  if serr!=Error.none {return 0,serr;}
  let inner_in,iierr=self_.save([tmp_ref]);
  if iierr!=Error.none {return 0,iierr;}
  let row_start=self_.tables.pattern_rows.len as u32;
  for si in 0..seg_n {
   let seg=segs[si];
   var pat:u32=0;
   if seg.lo==seg.hi {
    let hi_bits=if wide {(seg.lo>>32) as u32} else {0 as u32};
    let p,perr=self_.addPattern(source,core::Pattern{tag:core::PatternTag.constant,ty:arg_ty,a:seg.lo as! u32,b:hi_bits, ..});
    if perr!=Error.none {return 0,perr;}
    pat=p;
   } else if !wide {
    let p,perr=self_.addPattern(source,core::Pattern{tag:core::PatternTag.constant,ty:arg_ty,a:seg.lo as! u32,b:seg.hi as! u32,c:1, ..});
    if perr!=Error.none {return 0,perr;}
    pat=p;
   } else {
    let words,werr=self_.save([seg.lo as! u32,(seg.lo>>32) as u32,seg.hi as! u32,(seg.hi>>32) as u32]);
    if werr!=Error.none {return 0,werr;}
    let p,perr=self_.addPattern(source,core::Pattern{tag:core::PatternTag.constant,ty:arg_ty,a:words.start,b:0,c:2, ..});
    if perr!=Error.none {return 0,perr;}
    pat=p;
   }
   let _,prerr=self_.addPatternRow([pat]);
   if prerr!=Error.none {return 0,prerr;}
  }
  let ok_rows=List{start:row_start,len:(self_.tables.pattern_rows.len as u32)-row_start, ..};
  let wc,wcerr=self_.addPattern(source,core::Pattern{tag:core::PatternTag.wildcard,ty:arg_ty, ..});
  if wcerr!=Error.none {return 0,wcerr;}
  let wc_row,wcrerr=self_.addPatternRow([wc]);
  if wcrerr!=Error.none {return 0,wcrerr;}
  let arm_start=self_.tables.match_arms.len as u32;
  self_.tables.match_arms.append([
   core::MatchArm{rows:ok_rows,body:some_val,span:self_.source.tree.span(source), ..},
   core::MatchArm{rows:List{start:wc_row,len:1, ..},body:nothing_val,span:self_.source.tree.span(source), ..},
  ]);
  let inner_idx=self_.tables.matches.len as u32;
  self_.tables.matches.push(core::MatchInfo{inputs:inner_in,arms:List{start:arm_start,len:2, ..}, ..});
  let inner_match,imerr=self_.make(source,core::Node{tag:core::Tag.match_,ty:result_ty,a:inner_idx, ..});
  if imerr!=Error.none {return 0,imerr;}
  let outer_in,oierr=self_.save([arg_node]);
  if oierr!=Error.none {return 0,oierr;}
  let bpat,bperr=self_.addPattern(source,core::Pattern{tag:core::PatternTag.bind,ty:arg_ty,a:tmp_b, ..});
  if bperr!=Error.none {return 0,bperr;}
  let brow,brerr=self_.addPatternRow([bpat]);
  if brerr!=Error.none {return 0,brerr;}
  let oarm_start=self_.tables.match_arms.len as u32;
  self_.tables.match_arms.push(core::MatchArm{rows:List{start:brow,len:1, ..},body:inner_match,span:self_.source.tree.span(source), ..});
  let outer_idx=self_.tables.matches.len as u32;
  self_.tables.matches.push(core::MatchInfo{inputs:outer_in,arms:List{start:oarm_start,len:1, ..}, ..});
  return self_.make(source,core::Node{tag:core::Tag.match_,ty:result_ty,a:outer_idx, ..});
 }
 let rec_id=coreStrDomainRecord(self_,dom_ty);
 if rec_id!=0 {
  let rec=self_.tables.type_nodes[rec_id];
  if rec.tag!=types::Tag.record {return 0,Error.core_limit;}
  let arg_ty=self_.tables.nodes[arg_node].ty;
  let in_range,ierr=self_.save([arg_node]);
  if ierr!=Error.none {return 0,ierr;}
  var arms:core::MatchArm[>..<]=[];
  for i in 0..rec.b {
   let sym=self_.tables.type_extra[rec.a+i*2];
   let bytes=self_.source.names.get(sym);
   let raw_str=isCoreNominalTy(self_,arg_ty);
   var children=WordBuffer{..};
   if raw_str {
    for byte in bytes {
     let cp,perr=self_.addPattern(source,core::Pattern{tag:core::PatternTag.constant,ty:types::u8_type,a:byte as u32,b:0, ..});
     if perr!=Error.none {builder::deinit(children);return 0,perr;}
     let aerr=builder::append(children,cp);
     if aerr!=Error.none {builder::deinit(children);return 0,aerr;}
    }
   } else {
    var at:i64=0;
    while at<bytes.len {
     let width=squid_parse_lexer::utf8_width(bytes[at]);
     let point,derr=squid_parse_lexer::decode_point(bytes[at..at+width]);
     if derr!=Error.none {builder::deinit(children);return 0,Error.core_limit;}
     at+=width;
     let cp,perr=self_.addPattern(source,core::Pattern{tag:core::PatternTag.constant,ty:types::u32_type,a:point,b:0, ..});
     if perr!=Error.none {builder::deinit(children);return 0,perr;}
     let aerr=builder::append(children,cp);
     if aerr!=Error.none {builder::deinit(children);return 0,aerr;}
    }
   }
   let range,rerr=self_.save(children.items);
   builder::deinit(children);
   if rerr!=Error.none {return 0,rerr;}
   let cpat,cperr=self_.addPattern(source,core::Pattern{tag:core::PatternTag.collection,ty:arg_ty,a:range.start,b:range.len,c:0, ..});
   if cperr!=Error.none {return 0,cperr;}
   let row,rowerr=self_.addPatternRow([cpat]);
   if rowerr!=Error.none {return 0,rowerr;}
   let cval,cverr=self_.make(source,core::Node{tag:core::Tag.constant,ty:dom_ty,a:i as u32,b:0, ..});
   if cverr!=Error.none {return 0,cverr;}
   let some_val,sverr=self_.make(source,core::Node{tag:core::Tag.construct,ty:result_ty,a:some_ctor,b:cval, ..});
   if sverr!=Error.none {return 0,sverr;}
   arms.push(core::MatchArm{rows:List{start:row,len:1, ..},body:some_val,span:self_.source.tree.span(source), ..});
  }
  let wc,wcerr=self_.addPattern(source,core::Pattern{tag:core::PatternTag.wildcard,ty:arg_ty, ..});
  if wcerr!=Error.none {return 0,wcerr;}
  let wc_row,wcrerr=self_.addPatternRow([wc]);
  if wcrerr!=Error.none {return 0,wcrerr;}
  arms.push(core::MatchArm{rows:List{start:wc_row,len:1, ..},body:nothing_val,span:self_.source.tree.span(source), ..});
  let arm_start=self_.tables.match_arms.len as u32;
  self_.tables.match_arms.append(arms);
  let match_idx=self_.tables.matches.len as u32;
  self_.tables.matches.push(core::MatchInfo{inputs:in_range,arms:List{start:arm_start,len:arms.len as u32, ..}, ..});
  return self_.make(source,core::Node{tag:core::Tag.match_,ty:result_ty,a:match_idx, ..});
 }
 return 0,Error.core_limit;
}
fn stringLiteralElement(self_:const Builder&,ty:u32)->u32 {
 let node=self_.tables.type_nodes[ty];
 let value=if node.tag==types::Tag.usage {self_.tables.type_nodes[node.a]} else {node};
 if value.tag==types::Tag.array {return value.a;}
 // The only opaque string literal target is UTF-8 String.
 return types::u8_type;
}
fn stringLiteralPoint(bytes:const u8[:],at:i64,element:u32)->u32,i64,Error {
 if element==types::u8_type {return bytes[at] as u32,at+1,Error.none;}
 let end=at+squid_parse_lexer::utf8_width(bytes[at]);
 if end>bytes.len {return 0,at,Error.core_limit;}
 let point,err=squid_parse_lexer::decode_point(bytes[at..end]);
 if err!=Error.none {return 0,at,Error.core_limit;}
 return point,end,Error.none;
}
fn stringExpression(self_:Builder&,source:u32,ty:u32)->u32,Error {
 let syntax=self_.source.tree.node(source);
 if coreStrDomainRecord(self_,ty)!=0 {
  let idx=coreStrDomainIndex(self_,ty,syntax.a);
  return self_.make(source,core::Node{tag:core::Tag.constant,ty:ty,a:if idx>=0 {idx as u32} else {0 as u32},b:0, ..});
 }
 var values=WordBuffer{..};
 let result,error=stringExpressionValues(self_,source,ty,self_.source.names.get(syntax.a),values);
 builder::deinit(values);
 return result,error;
}
fn stringExpressionValues(self_:Builder&,source:u32,ty:u32,bytes:const u8[:],values:WordBuffer&)->u32,Error {
 let element=self_.stringLiteralElement(ty);
 var at:i64=0;
 while at<bytes.len {
  let point,next,err=stringLiteralPoint(bytes,at,element);
  if err!=Error.none {return 0,err;}
  at=next;
  let value,value_err=self_.make(source,core::Node{tag:core::Tag.constant,ty:element,a:point, ..});
  if value_err!=Error.none {return 0,value_err;}
  let append_err=builder::append(values,value);
  if append_err!=Error.none {return 0,append_err;}
 }
 let range,err=self_.save(values.items);
 if err!=Error.none {return 0,err;}
 return self_.make(source,core::Node{tag:core::Tag.array,ty:ty,a:range.start,b:range.len, ..});
}
fn fieldDefaultExpr(self_:const Builder&,catalog:u32,field_name:u32)->u32 {
 if catalog==0 || catalog>=self_.source.checked.constructors.len { return 0; }
 let ctor=self_.source.checked.constructors[catalog];
 if ctor.identity.unit!=self_.source.checked.unit { return 0; }
 let nom=self_.source.checked.nominals[ctor.nominal];
 if nom.declaration==0 { return 0; }
 let decl_children=self_.source.tree.children(self_.source.tree.node(nom.declaration).b);
 if (ctor.tag as i64)>=decl_children.len { return 0; }
 let cnode=self_.source.tree.node(decl_children[ctor.tag]);
 if cnode.tag!=ast::tag_constructor_ref || cnode.b==0 { return 0; }
 let pnode=self_.source.tree.node(cnode.b);
 if pnode.tag!=ast::tag_type_record { return 0; }
 let count=self_.source.tree.children(cnode.b).len;
 for idx in 0..count {
  let fid=self_.source.tree.children(cnode.b)[idx];
  let fnode=self_.source.tree.node(fid);
  if fnode.a==field_name && fnode.c!=0 { return self_.source.tree.extra.items[fnode.c+1]; }
 }
 return 0;
}
recursive fn recordExpression(self_:Builder&,source:u32,ty:u32,depth:i64)->u32,Error {var catalog:u32=0;if source<self_.source.checked.constructor_resolved.len {catalog=self_.source.checked.constructor_resolved[source];}if catalog==0 && self_.source.tree.node(source).a!=0 {let error=self_.diagnostic(core::Code.unresolved_binding,source);return 0,error;}var fields_count=self_.source.tree.children(source).len;if catalog!=0 {let cp=self_.source.checked.constructors[catalog].payload;if cp!=0 {let cpn=self_.source.checked.types.node(cp);if cpn.tag==types::Tag.record && (cpn.b as i64)>fields_count {fields_count=cpn.b as i64;}}}if catalog!=0 && fields_count==0 && self_.source.checked.constructors[catalog].payload==0 {return self_.make(source,core::Node{tag:core::Tag.construct,ty:ty,a:catalog, ..});}if fields_count>0x3fffffffffffffff {return 0,Error.core_limit;}var values=WordBuffer{..};var destinations=WordBuffer{..};let types=word_runs.alloc_slice(fields_count*2);for &value in types {value=0;}let result,error=recordExpressionFields(self_,source,ty,depth,catalog,fields_count,values,destinations,types);word_runs.free_slice(types);builder::deinit(values);builder::deinit(destinations);return result,error;}
recursive fn recordExpressionFields(self_:Builder&,source:u32,ty:u32,depth:i64,catalog:u32,fields_count:i64,values:WordBuffer&,destinations:WordBuffer&,types:u32[:])->u32,Error {let ast_walk_4_source=source;let ast_walk_4_count=self_.source.tree.children(ast_walk_4_source).len;for ast_walk_4_index in 0..ast_walk_4_count {let field=self_.source.tree.children(ast_walk_4_source)[ast_walk_4_index];let syntax=self_.source.tree.node(field);let destination=self_.source.checked.projections[field];if destination>=fields_count {let error=self_.diagnostic(core::Code.unresolved_binding,field);return 0,error;}var value:u32=0;if syntax.b==0 || (self_.source.checked.resolved[field]!=0 && self_.source.checked.bindings[self_.source.checked.resolved[field]].declaration==field) {let field_type,error=self_.typeOf(field);if error!=Error.none {return 0,error;}let reference,error=self_.resolvedReference(field,field_type);if error!=Error.none {return 0,error;}value=reference;if (field as i64)<self_.source.checked.expr_coercions.len && self_.source.checked.expr_coercions[field]!=0 {let target_ty,terr=self_.projectType(self_.source.checked.expr_coercions[field],0);if terr!=Error.none {return 0,terr;}let coerced,cerr=self_.emitDomainCoercion(field,value,self_.tables.nodes[value].ty,target_ty);if cerr!=Error.none {return 0,cerr;}value=coerced;}}else {let expression,error=self_.expression(syntax.b,depth+1);if error!=Error.none {return 0,error;}value=expression;}let error=builder::append(values,value);if error!=Error.none {return 0,error;}let error=builder::append(destinations,destination);if error!=Error.none {return 0,error;}types[destination*2]=syntax.a;types[destination*2+1]=self_.tables.nodes[value].ty;}if catalog!=0 && values.items.len<fields_count {let cp=self_.source.checked.constructors[catalog].payload;let cpn=self_.source.checked.types.node(cp);for slot in 0..fields_count {if types[slot*2]!=0 {continue;}let decl_f=self_.source.checked.types.recordField(cpn,slot as u32);let def_expr=self_.fieldDefaultExpr(catalog,decl_f.name);if def_expr==0 {let error=self_.diagnostic(core::Code.unresolved_binding,source);return 0,error;}let prev_map=self_.scratch.ast_map[def_expr];self_.scratch.ast_map[def_expr]=0;let def_val,derr=self_.expression(def_expr,depth+1);self_.scratch.ast_map[def_expr]=prev_map;if derr!=Error.none {return 0,derr;}let sferr=self_.saveFieldName(decl_f.name);if sferr!=Error.none {return 0,sferr;}let error=builder::append(values,def_val);if error!=Error.none {return 0,error;}let error=builder::append(destinations,slot as u32);if error!=Error.none {return 0,error;}types[slot*2]=decl_f.name;types[slot*2+1]=self_.tables.nodes[def_val].ty;}}let type_range,error=self_.saveTypes(types);if error!=Error.none {return 0,error;}let payload_type,error=self_.addType(types::Node{tag:types::Tag.record,a:type_range.start,b:fields_count as u32, ..});if error!=Error.none {return 0,error;}let value_range,error=self_.save(values.items);if error!=Error.none {return 0,error;}var result_type=payload_type;if catalog==0 && self_.tables.type_nodes[ty].tag==types::Tag.usage {result_type=ty;let required=self_.tables.type_nodes[self_.tables.type_nodes[ty].a];if required.tag!=types::Tag.record || required.b!=fields_count {return 0,Error.core_limit;}let ast_walk_5_source=source;let ast_walk_5_count=self_.source.tree.children(ast_walk_5_source).len;for ordinal in 0..ast_walk_5_count {let field=self_.source.tree.children(ast_walk_5_source)[ordinal];let name=self_.source.tree.node(field).a;var found=false;for index in 0..required.b {if self_.tables.type_extra[required.a+index*2]==name {destinations.items[ordinal]=index as u32;found=true;break;}}if !found {return 0,Error.core_limit;}}}let destination_range,error=self_.save(destinations.items);if error!=Error.none {return 0,error;}let payload,error=self_.make(source,core::Node{tag:core::Tag.record,ty:result_type,a:value_range.start,b:value_range.len,c:destination_range.start, ..});if error!=Error.none {return 0,error;}if catalog==0 {return payload,Error.none;}return self_.make(source,core::Node{tag:core::Tag.construct,ty:ty,a:catalog,b:payload, ..});}
fn coreUnwrapShared(self_:const Builder&,ty:u32)->u32 {
 var cur=ty;
 for _ in 0..16 {
  if cur==0 || (cur as i64)>=self_.tables.type_nodes.len {return cur;}
  let n=self_.tables.type_nodes[cur];
  if n.tag==types::Tag.usage {cur=n.a;continue;}
  if n.tag==types::Tag.nominal && (n.a==0xffffffff || n.a==0) && n.b==storage::shared {
   if self_.tables.type_extra[n.c]==1 {cur=self_.tables.type_extra[n.c+1];continue;}
  }
  return cur;
 }
 return cur;
}
fn addPattern(self_:Builder&,source:u32,value:core::Pattern)->u32,Error {if self_.tables.patterns.len==0 {self_.tables.patterns.push(core::Pattern{tag:core::PatternTag.invalid, ..});}let index=self_.tables.patterns.len as u32;var owned=value;owned.span=self_.source.tree.span(source);self_.tables.patterns.push(owned);return index,Error.none;}
recursive fn patternNode(self_:Builder&,source:u32,depth:i64)->u32,Error {if depth>=1024 {let error=self_.diagnostic(core::Code.complexity,source);return 0,error;}let syntax=self_.source.tree.node(source);if syntax.tag==ast::tag_rebind_let {return self_.patternNode(syntax.a,depth+1);}let ty,error=self_.typeOf(source);if error!=Error.none {return 0,error;}let u_ty=coreUnwrapShared(self_,ty);match syntax.tag {
 ast::tag_pattern_name=>{if self_.source.names.get(syntax.a)=="_" {return self_.addPattern(source,core::Pattern{tag:core::PatternTag.wildcard,ty:ty, ..});}let binding=self_.source.checked.resolved[source];if binding==0 {let error=self_.diagnostic(core::Code.unresolved_binding,source);return 0,error;}return self_.addPattern(source,core::Pattern{tag:core::PatternTag.bind,ty:ty,a:self_.mappedBinding(binding), ..});},
 ast::tag_pattern_integer,ast::tag_pattern_boolean=>{
   let bits=patternBits(syntax);
   let eff_c=coreIntDomainCarrier(self_,u_ty);
   let eff_ty=if eff_c!=0 {eff_c} else {u_ty};
   let wide=eff_ty==types::u64_type || eff_ty==types::i64_type;
   let high=if wide {(bits>>32) as u32} else {0 as u32};
   return self_.addPattern(source,core::Pattern{tag:core::PatternTag.constant,ty:ty,a:bits as! u32,b:high, ..});
 },
 ast::tag_pattern_string=>{
   if coreStrDomainRecord(self_,u_ty)!=0 {
    let idx=coreStrDomainIndex(self_,u_ty,syntax.a);
    return self_.addPattern(source,core::Pattern{tag:core::PatternTag.constant,ty:ty,a:if idx>=0 {idx as u32} else {0 as u32},b:0, ..});
   }
   let bytes=self_.source.names.get(syntax.a);
   let element=self_.stringLiteralElement(u_ty);
   var children=WordBuffer{..};
   var at:i64=0;
   while at<bytes.len {
    let point,next,derr=stringLiteralPoint(bytes,at,element);
    if derr!=Error.none {builder::deinit(children);return 0,derr;}
    at=next;
    let cp,perr=self_.addPattern(source,core::Pattern{tag:core::PatternTag.constant,ty:element,a:point,b:0, ..});
    if perr!=Error.none {builder::deinit(children);return 0,perr;}
    let aerr=builder::append(children,cp);
    if aerr!=Error.none {builder::deinit(children);return 0,aerr;}
   }
   let range,rerr=self_.save(children.items);
   builder::deinit(children);
   if rerr!=Error.none {return 0,rerr;}
   return self_.addPattern(source,core::Pattern{tag:core::PatternTag.collection,ty:ty,a:range.start,b:range.len,c:0, ..});
 },
 ast::tag_pattern_range=>{
   let lo_bits=patternBits(self_.source.tree.node(syntax.a));
   let hi_raw=patternBits(self_.source.tree.node(syntax.b));
   let eff_c=coreIntDomainCarrier(self_,u_ty);
   let eff_ty=if eff_c!=0 {eff_c} else {u_ty};
   let signed=eff_ty==types::i8_type || eff_ty==types::i16_type || eff_ty==types::i32_type || eff_ty==types::i64_type;
   let wide=eff_ty==types::u64_type || eff_ty==types::i64_type;
   let hi_bits:u64=if syntax.c!=0 {hi_raw} else if signed {((hi_raw as! i64)-1) as! u64} else {hi_raw-1};
   if !wide {
    return self_.addPattern(source,core::Pattern{tag:core::PatternTag.constant,ty:ty,a:lo_bits as! u32,b:hi_bits as! u32,c:1, ..});
   }
   let words,werr=self_.save([lo_bits as! u32,(lo_bits>>32) as u32,hi_bits as! u32,(hi_bits>>32) as u32]);
   if werr!=Error.none {return 0,werr;}
   return self_.addPattern(source,core::Pattern{tag:core::PatternTag.constant,ty:ty,a:words.start,b:0,c:2, ..});
 },
 ast::tag_pattern_value=>{let reference,error=self_.resolvedReference(source,ty);if error!=Error.none {return 0,error;}return self_.addPattern(source,core::Pattern{tag:core::PatternTag.value,ty:ty,a:reference, ..});},
 ast::tag_pattern_constructor=>{return patternConstructor(self_,source,syntax,ty,depth);},
 ast::tag_pattern_product=>{if self_.source.tree.children(source).len==0 && u_ty==types::unit {return self_.addPattern(source,core::Pattern{tag:core::PatternTag.constant,ty:types::unit, ..});}var children=WordBuffer{..};let result,error=patternProduct(self_,source,ty,depth,children);builder::deinit(children);return result,error;},
 ast::tag_pattern_record=>{let record=self_.tables.type_nodes[u_ty];if record.tag!=types::Tag.record {let error=self_.diagnostic(core::Code.unsupported,source);return 0,error;}let children=word_runs.alloc_slice(record.b);let result,error=patternRecord(self_,source,ty,record,depth,children);word_runs.free_slice(children);return result,error;},
 ast::tag_pattern_array=>{var children=WordBuffer{..};let result,error=patternArray(self_,source,syntax,ty,depth,children);builder::deinit(children);return result,error;},
 _=>{let error=self_.diagnostic(core::Code.unsupported,source);return 0,error;},}}
recursive fn patternConstructor(self_:Builder&,source:u32,syntax:ast::Node,ty:u32,depth:i64)->u32,Error {let catalog=self_.source.checked.constructor_resolved[source];if catalog==0 {let error=self_.diagnostic(core::Code.unresolved_binding,source);return 0,error;}let metadata=self_.source.checked.constructors[catalog];var payload:u32=0;if metadata.payload!=0 && syntax.b!=0 {let child,error=self_.patternNode(syntax.b,depth+1);if error!=Error.none {return 0,error;}payload=child;let record=self_.source.checked.types.node(metadata.payload);if !self_.source.checked.nominals[metadata.nominal].is_opaque && record.tag==types::Tag.record && self_.source.tree.node(syntax.b).tag!=ast::tag_pattern_record {let child_type=self_.tables.patterns[payload].ty;let child=self_.tables.type_nodes[child_type];if record.b==0 || (record.b!=1 && (child.tag!=types::Tag.product || child.b!=record.b)) {return 0,Error.core_limit;}var fields=WordBuffer{..};let result,error=patternRecordPayload(self_,syntax.b,record,child_type,child,payload,fields);builder::deinit(fields);if error!=Error.none {return 0,error;}payload=result;}}return self_.addPattern(source,core::Pattern{tag:core::PatternTag.constructor,ty:ty,a:catalog,b:payload, ..});}
fn patternRecordPayload(self_:Builder&,source:u32,record:types::Node,child_type:u32,child:types::Node,payload:u32,fields:WordBuffer&)->u32,Error {for index in 0..record.b {let field=self_.source.checked.types.recordField(record,index);var ty=child_type;if record.b!=1 {ty=self_.tables.type_extra[child.a+index];}let error=builder::append(fields,field.name);if error!=Error.none {return 0,error;}let error=builder::append(fields,ty);if error!=Error.none {return 0,error;}}let range,error=self_.saveTypes(fields.items);if error!=Error.none {return 0,error;}let record_type,error=self_.addType(types::Node{tag:types::Tag.record,a:range.start,b:record.b, ..});if error!=Error.none {return 0,error;}return self_.addPattern(source,core::Pattern{tag:core::PatternTag.record_payload,ty:record_type,a:record.b,b:payload, ..});}
recursive fn patternProduct(self_:Builder&,source:u32,ty:u32,depth:i64,children:WordBuffer&)->u32,Error {let ast_walk_6_source=source;let ast_walk_6_count=self_.source.tree.children(ast_walk_6_source).len;for ast_walk_6_index in 0..ast_walk_6_count {let child=self_.source.tree.children(ast_walk_6_source)[ast_walk_6_index];let pattern,error=self_.patternNode(child,depth+1);if error!=Error.none {return 0,error;}let error=builder::append(children,pattern);if error!=Error.none {return 0,error;}}let range,error=self_.save(children.items);if error!=Error.none {return 0,error;}return self_.addPattern(source,core::Pattern{tag:core::PatternTag.product,ty:ty,a:range.start,b:range.len, ..});}
recursive fn patternArray(self_:Builder&,source:u32,syntax:ast::Node,ty:u32,depth:i64,children:WordBuffer&)->u32,Error {
 let count=self_.source.tree.children(source).len;
 let rest_c=syntax.c;
 for idx in 0..count {
  let child=self_.source.tree.children(source)[idx];
  var pat_id:u32=0;
  if rest_c!=0 && (idx as u32)+1==rest_c {
   let rnode=self_.source.tree.node(child);
   if rnode.a!=0 {
    let rp,rerr=self_.patternNode(rnode.a,depth+1);
    if rerr!=Error.none {return 0,rerr;}
    pat_id=rp;
   } else {
    let rty,terr=self_.typeOf(child);
    if terr!=Error.none {return 0,terr;}
    let rp,rerr=self_.addPattern(child,core::Pattern{tag:core::PatternTag.wildcard,ty:rty, ..});
    if rerr!=Error.none {return 0,rerr;}
    pat_id=rp;
   }
  } else {
   let cp,cerr=self_.patternNode(child,depth+1);
   if cerr!=Error.none {return 0,cerr;}
   pat_id=cp;
  }
  let aerr=builder::append(children,pat_id);
  if aerr!=Error.none {return 0,aerr;}
 }
 let range,error=self_.save(children.items);
 if error!=Error.none {return 0,error;}
 return self_.addPattern(source,core::Pattern{tag:core::PatternTag.collection,ty:ty,a:range.start,b:range.len,c:rest_c, ..});
}
recursive fn patternRecord(self_:Builder&,source:u32,ty:u32,record:types::Node,depth:i64,children:u32[:])->u32,Error {for &child,index in children {let wildcard,error=self_.addPattern(source,core::Pattern{tag:core::PatternTag.wildcard,ty:self_.tables.type_extra[record.a+index*2+1], ..});if error!=Error.none {return 0,error;}child=wildcard;}let ast_walk_7_source=source;let ast_walk_7_count=self_.source.tree.children(ast_walk_7_source).len;for ast_walk_7_index in 0..ast_walk_7_count {let field=self_.source.tree.children(ast_walk_7_source)[ast_walk_7_index];let syntax=self_.source.tree.node(field);let destination=self_.source.checked.projections[field];if destination>=children.len {let error=self_.diagnostic(core::Code.unresolved_binding,field);return 0,error;}if syntax.b!=0 {let child,error=self_.patternNode(syntax.b,depth+1);if error!=Error.none {return 0,error;}children[destination]=child;}else {let binding=self_.source.checked.resolved[field];let field_type=self_.tables.type_extra[record.a+destination*2+1];var tag=core::PatternTag.bind;if binding==0 {tag=core::PatternTag.wildcard;}let child,error=self_.addPattern(field,core::Pattern{tag:tag,ty:field_type,a:self_.mappedBinding(binding), ..});if error!=Error.none {return 0,error;}children[destination]=child;}}let range,error=self_.save(children);if error!=Error.none {return 0,error;}return self_.addPattern(source,core::Pattern{tag:core::PatternTag.product,ty:ty,a:range.start,b:range.len, ..});}
fn addPatternRow(self_:Builder&,patterns:const u32[:])->u32,Error {let range,error=self_.save(patterns);if error!=Error.none {return 0,error;}let index=self_.tables.pattern_rows.len as u32;self_.tables.pattern_rows.push(core::PatternRow{patterns:range, ..});return index,Error.none;}
reusable[] var arm_runs:core::MatchArm[>..];
type ArmBuffer=buffers::Buffer<core::MatchArm>;
fn hasCaseMerges(self_:const Builder&,source:u32)->bool {if self_.scratch.merge_heads.len==0 {return false;}let syntax=self_.source.tree.node(source);let arms=ast::List{start:syntax.b,len:syntax.c, ..};let count=self_.source.tree.list(arms).len;for index in 0..count {let arm=self_.source.tree.list(arms)[index];if self_.scratch.merge_heads[arm]!=0xffffffff {return true;}}return false;}
recursive fn caseExpression(self_:Builder&,source:u32,ty:u32,depth:i64)->u32,Error {let syntax=self_.source.tree.node(source);let ast_inputs_start=(syntax.a) as i64;let ast_inputs_count=self_.source.tree.extra.items[ast_inputs_start..syntax.a+2].len;let inputs=ast::List{start:ast_inputs_start as u32,len:ast_inputs_count as u32,..};var values=WordBuffer{..};if self_.hasCaseMerges(source) {let result,error=caseExpressionMerged(self_,source,ty,depth,syntax,inputs,values);builder::deinit(values);return result,error;}var patterns=WordBuffer{..};var arms=ArmBuffer{..};let result,error=caseExpressionArms(self_,source,ty,depth,syntax,inputs,values,patterns,arms);builder::deinit(values);builder::deinit(patterns);arms.deinit(arm_runs);return result,error;}
recursive fn caseExpressionMerged(self_:Builder&,source:u32,ty:u32,depth:i64,syntax:ast::Node,inputs:ast::List,values:WordBuffer&)->u32,Error {let ast_walk_8_source=ast::List{self_.source.tree.list(inputs)[0],self_.source.tree.list(inputs)[1], ..};let ast_walk_8_count=self_.source.tree.list(ast_walk_8_source).len;for ast_walk_8_index in 0..ast_walk_8_count {let input=self_.source.tree.list(ast_walk_8_source)[ast_walk_8_index];let value,error=self_.expression(input,depth+1);if error!=Error.none {return 0,error;}let error=builder::append(values,value);if error!=Error.none {return 0,error;}}return self_.caseExprLevel(source,ty,self_.source.tree.list(ast::List{start:syntax.b,len:syntax.c, ..}),0,values.items,depth+1);}
recursive fn caseExprArm(self_:Builder&,source:u32,depth:i64)->core::MatchArm,Error {var patterns=WordBuffer{..};let value,error=caseExprArmValue(self_,source,depth,patterns);builder::deinit(patterns);return value,error;}
recursive fn caseExprArmValue(self_:Builder&,source:u32,depth:i64,patterns:WordBuffer&)->core::MatchArm,Error {let syntax=self_.source.tree.node(source);let row_start=self_.tables.pattern_rows.len as u32;let row_list=ast::List{start:syntax.a,len:syntax.b, ..};let row_count=self_.source.tree.list(row_list).len;for row_index in 0..row_count {let row_source=self_.source.tree.list(row_list)[row_index];patterns.clear();let pat_count=self_.source.tree.children(row_source).len;for pat_index in 0..pat_count {let pattern_source=self_.source.tree.children(row_source)[pat_index];let pattern,error=self_.patternNode(pattern_source,depth+1);if error!=Error.none {return core::MatchArm{..},error;}let error=builder::append(patterns,pattern);if error!=Error.none {return core::MatchArm{..},error;}}let ignored,error=self_.addPatternRow(patterns.items);if error!=Error.none {return core::MatchArm{..},error;}}let rows=List{start:row_start,len:(self_.tables.pattern_rows.len-row_start) as u32, ..};let ast_details_start=(syntax.c) as i64;let ast_details_count=self_.source.tree.extra.items[ast_details_start..syntax.c+2].len;let details=ast::List{start:ast_details_start as u32,len:ast_details_count as u32,..};let guard_,error=self_.expression(self_.source.tree.list(details)[0],depth+1);if error!=Error.none {return core::MatchArm{..},error;}let arm_body_src=self_.source.tree.list(details)[1];let prev_non_do=self_.scratch.non_do_block;self_.scratch.non_do_block=arm_body_src;let body,error=self_.expression(arm_body_src,depth+1);self_.scratch.non_do_block=prev_non_do;if error!=Error.none {return core::MatchArm{..},error;}return core::MatchArm{rows:rows,guard_:guard_,body:body,span:self_.source.tree.span(source), ..},Error.none;}
recursive fn caseExprLevel(self_:Builder&,source:u32,ty:u32,arms:const u32[:],level:i64,inputs:const u32[:],depth:i64)->u32,Error {if depth>=1024 {let error=self_.diagnostic(core::Code.complexity,source);return 0,error;}let input_range,error=self_.save(inputs);if error!=Error.none {return 0,error;}let tested,error=self_.caseExprArm(arms[level],depth+1);if error!=Error.none {return 0,error;}var fallback=core::MatchArm{..};if arms.len-level==2 {let value,error=self_.caseExprArm(arms[level+1],depth+1);if error!=Error.none {return 0,error;}fallback=value;}else {var binders=WordBuffer{..};var references=WordBuffer{..};let value,error=caseExprFallback(self_,source,ty,arms,level,inputs,depth,binders,references);builder::deinit(references);builder::deinit(binders);if error!=Error.none {return 0,error;}fallback=value;}let arm_start=self_.tables.match_arms.len as u32;self_.tables.match_arms.append([tested,fallback]);let index=self_.tables.matches.len as u32;self_.tables.matches.push(core::MatchInfo{inputs:input_range,arms:List{start:arm_start,len:2, ..}, ..});var site=arms[level];if level==0 {site=source;}let id,error=self_.make(site,core::Node{tag:core::Tag.match_,ty:ty,a:index, ..});if error!=Error.none {return 0,error;}let error=self_.copyMerges(arms[level],id);return id,error;}
recursive fn caseExprFallback(self_:Builder&,source:u32,ty:u32,arms:const u32[:],level:i64,inputs:const u32[:],depth:i64,binders:WordBuffer&,references:WordBuffer&)->core::MatchArm,Error {if arms.len-level==1 {for input in inputs {let wildcard,error=self_.addPattern(source,core::Pattern{tag:core::PatternTag.wildcard,ty:self_.tables.nodes[input].ty, ..});if error!=Error.none {return core::MatchArm{..},error;}let error=builder::append(binders,wildcard);if error!=Error.none {return core::MatchArm{..},error;}}let row,error=self_.addPatternRow(binders.items);return core::MatchArm{rows:List{start:row,len:1, ..},body:0,span:self_.source.tree.span(source), ..},error;}let next=arms[level+1];for input in inputs {let inp_ty=self_.tables.nodes[input].ty;if self_.tables.bindings.len==0xffffffff {return core::MatchArm{..},Error.core_limit;}let binding=self_.tables.bindings.len as u32;self_.tables.bindings.push(core::Binding{kind:iface::Kind.local,ty:inp_ty,scheme:types::Scheme{root:inp_ty, ..},target:core::BindingRef{binding:0, ..},span:self_.source.tree.span(next), ..});let pattern,error=self_.addPattern(next,core::Pattern{tag:core::PatternTag.bind,ty:inp_ty,a:self_.mappedBinding(binding), ..});if error!=Error.none {return core::MatchArm{..},error;}let error=builder::append(binders,pattern);if error!=Error.none {return core::MatchArm{..},error;}let reference,error=self_.referenceNode(next,binding,inp_ty);if error!=Error.none {return core::MatchArm{..},error;}let error=builder::append(references,reference);if error!=Error.none {return core::MatchArm{..},error;}}let row,error=self_.addPatternRow(binders.items);if error!=Error.none {return core::MatchArm{..},error;}let rest,error=self_.caseExprLevel(source,ty,arms,level+1,references.items,depth+1);if error!=Error.none {return core::MatchArm{..},error;}return core::MatchArm{rows:List{start:row,len:1, ..},body:rest,span:self_.source.tree.span(next), ..},Error.none;}
recursive fn caseExpressionArms(self_:Builder&,source:u32,ty:u32,depth:i64,syntax:ast::Node,inputs:ast::List,values:WordBuffer&,patterns:WordBuffer&,arms:ArmBuffer&)->u32,Error {let ast_walk_8_source=ast::List{self_.source.tree.list(inputs)[0],self_.source.tree.list(inputs)[1], ..};let ast_walk_8_count=self_.source.tree.list(ast_walk_8_source).len;for ast_walk_8_index in 0..ast_walk_8_count {let input=self_.source.tree.list(ast_walk_8_source)[ast_walk_8_index];let value,error=self_.expression(input,depth+1);if error!=Error.none {return 0,error;}let error=builder::append(values,value);if error!=Error.none {return 0,error;}}let input_range,error=self_.save(values.items);if error!=Error.none {return 0,error;}let ast_walk_9_source=ast::List{syntax.b,syntax.c, ..};let ast_walk_9_count=self_.source.tree.list(ast_walk_9_source).len;for ast_walk_9_index in 0..ast_walk_9_count {let arm_source=self_.source.tree.list(ast_walk_9_source)[ast_walk_9_index];let arm=self_.source.tree.node(arm_source);let row_start=self_.tables.pattern_rows.len as u32;let ast_walk_10_source=ast::List{arm.a,arm.b, ..};let ast_walk_10_count=self_.source.tree.list(ast_walk_10_source).len;for ast_walk_10_index in 0..ast_walk_10_count {let row_source=self_.source.tree.list(ast_walk_10_source)[ast_walk_10_index];patterns.clear();let ast_walk_11_source=row_source;let ast_walk_11_count=self_.source.tree.children(ast_walk_11_source).len;for ast_walk_11_index in 0..ast_walk_11_count {let pattern_source=self_.source.tree.children(ast_walk_11_source)[ast_walk_11_index];let pattern,error=self_.patternNode(pattern_source,depth+1);if error!=Error.none {return 0,error;}let error=builder::append(patterns,pattern);if error!=Error.none {return 0,error;}}let ignored,error=self_.addPatternRow(patterns.items);if error!=Error.none {return 0,error;}}let row_range=List{row_start,(self_.tables.pattern_rows.len-row_start) as u32, ..};let ast_details_start=(arm.c) as i64;let ast_details_count=self_.source.tree.extra.items[ast_details_start..arm.c+2].len;let details=ast::List{start:ast_details_start as u32,len:ast_details_count as u32,..};let guard_,error=self_.expression(self_.source.tree.list(details)[0],depth+1);if error!=Error.none {return 0,error;}let arm_body_src=self_.source.tree.list(details)[1];let prev_non_do=self_.scratch.non_do_block;self_.scratch.non_do_block=arm_body_src;let body,error=self_.expression(arm_body_src,depth+1);self_.scratch.non_do_block=prev_non_do;if error!=Error.none {return 0,error;}let error=arms.push(core::MatchArm{rows:row_range,guard_:guard_,body:body,span:self_.source.tree.span(arm_source), ..},arm_runs);if error!=Error.none {return 0,error;}}let start=self_.tables.match_arms.len as u32;self_.tables.match_arms.append(arms.items);let index=self_.tables.matches.len as u32;self_.tables.matches.push(core::MatchInfo{inputs:input_range,arms:List{start,arms.items.len as u32, ..}, ..});return self_.make(source,core::Node{tag:core::Tag.match_,ty:ty,a:index, ..});}
fn noteCapture(self_:Builder&,binding:u32,epoch:u32,captures:WordBuffer&)->Error {if binding==0 || self_.tables.bindings[binding].kind==iface::Kind.global || self_.tables.bindings[binding].kind==iface::Kind.external {return Error.none;}if self_.scratch.reference_epochs[binding]==epoch {return Error.none;}self_.scratch.reference_epochs[binding]=epoch;return builder::append(captures,binding);}
recursive fn patternCaptures(self_:Builder&,id:u32,epoch:u32,captures:WordBuffer&,depth:i64)->Error {if id==0 {return Error.none;}if depth>=1024 {return Error.core_limit;}let value=self_.tables.patterns[id];match value.tag {bind=>{self_.scratch.definition_epochs[value.a]=epoch;},value=>{return self_.nodeCaptures(value.a,epoch,captures,depth+1);},product,collection=>{for child in self_.tables.extra[value.a..value.a+value.b] {let error=self_.patternCaptures(child,epoch,captures,depth+1);if error!=Error.none {return error;}}},constructor,record_payload=>{return self_.patternCaptures(value.b,epoch,captures,depth+1);},_=>{},}return Error.none;}
recursive fn nodeCaptures(self_:Builder&,id:u32,epoch:u32,captures:WordBuffer&,depth:i64)->Error {if id==0 || self_.scratch.visit_epochs.items[id]==epoch {return Error.none;}if depth>=1024 {return Error.core_limit;}self_.scratch.visit_epochs.items[id]=epoch;let value=self_.tables.nodes[id];let error=nodeCaptureEdges(self_,value,epoch,captures,depth);if error!=Error.none {return error;}let range=self_.tables.merge_ranges[id];for merge in self_.tables.merges[range.start..range.start+range.len] {self_.scratch.definition_epochs[merge.result]=epoch;let error=self_.noteCapture(merge.then_binding,epoch,captures);if error!=Error.none {return error;}let error=self_.noteCapture(merge.else_binding,epoch,captures);if error!=Error.none {return error;}}return Error.none;}
recursive fn nodeCaptureEdges(self_:Builder&,value:core::Node,epoch:u32,captures:WordBuffer&,depth:i64)->Error {match value.tag {
 staging=>{let error=self_.nodeCaptures(value.a,epoch,captures,depth+1);if error!=Error.none {return error;}return self_.nodeCaptures(value.b,epoch,captures,depth+1);},
 operation_value=>{return self_.nodeCaptures(self_.tables.operation_values[value.a].capability,epoch,captures,depth+1);},
 effect_reflection=>{let kind,valid=check::reflectionKindFromCode(value.a);if !valid {return Error.core_limit;}if kind==check::ReflectionKind.count || kind==check::ReflectionKind.has || kind==check::ReflectionKind.same {let error=self_.nodeCaptures(value.b,epoch,captures,depth+1);if error!=Error.none {return error;}}if value.c!=0 {return self_.nodeCaptures(value.c,epoch,captures,depth+1);}},
 return_,result_associated,project,fork_=>{return self_.nodeCaptures(value.a,epoch,captures,depth+1);},
 if_value,if_stmt,state_provider=>{for child in [value.a,value.b,value.c] {let error=self_.nodeCaptures(child,epoch,captures,depth+1);if error!=Error.none {return error;}}},
 scalar,logical,apply,associated,type_same,effect_provider,handle=>{let error=self_.nodeCaptures(value.a,epoch,captures,depth+1);if error!=Error.none {return error;}return self_.nodeCaptures(value.b,epoch,captures,depth+1);},
 reference=>{let reference=self_.tables.references[value.a];if reference.unit==0 {return self_.noteCapture(reference.binding,epoch,captures);}},
 closure=>{let range=self_.tables.closures[value.a].captures;for binding in self_.tables.extra[range.start..range.start+range.len] {let error=self_.noteCapture(binding,epoch,captures);if error!=Error.none {return error;}}},
 bind=>{if value.c>=2 {let err=self_.noteCapture(value.c-2,epoch,captures);if err!=Error.none {return err;}}self_.scratch.definition_epochs[value.a]=epoch;return self_.nodeCaptures(value.b,epoch,captures,depth+1);},
 with_handle=>{for child in self_.tables.extra[value.b..value.b+value.c] {let error=self_.nodeCaptures(child,epoch,captures,depth+1);if error!=Error.none {return error;}}return self_.nodeCaptures(value.a,epoch,captures,depth+1);},
 comptime_for=>{let cstart=self_.tables.extra[value.c];let clen=self_.tables.extra[value.c+1];let carries=self_.tables.loop_carries[cstart..cstart+clen];for carry in carries {let error=self_.noteCapture(carry.incoming,epoch,captures);if error!=Error.none {return error;}self_.scratch.definition_epochs[carry.iteration]=epoch;self_.scratch.definition_epochs[carry.outgoing]=epoch;}self_.scratch.definition_epochs[value.a]=epoch;let error=self_.nodeCaptures(value.b,epoch,captures,depth+1);if error!=Error.none {return error;}for carry in carries {let error=self_.noteCapture(carry.backedge,epoch,captures);if error!=Error.none {return error;}}},
 comptime_if=>{let error=self_.nodeCaptures(value.a,epoch,captures,depth+1);if error!=Error.none {return error;}let error=self_.nodeCaptures(value.b,epoch,captures,depth+1);if error!=Error.none {return error;}return self_.nodeCaptures(value.c,epoch,captures,depth+1);},
 comptime_meta=>{if value.c==0 {return self_.nodeCaptures(value.a,epoch,captures,depth+1);}if value.c==8 || value.c==9 {return self_.nodeCaptures(value.b,epoch,captures,depth+1);}},
 block_,suite,use_batch,product,record,array,array_op,storage=>{for child in self_.tables.extra[value.a..value.a+value.b] {let error=self_.nodeCaptures(child,epoch,captures,depth+1);if error!=Error.none {return error;}}},
 call,break_=>{for child in self_.tables.extra[value.b..value.b+value.c] {let error=self_.nodeCaptures(child,epoch,captures,depth+1);if error!=Error.none {return error;}}},
 loop_=>{let info=self_.tables.loops[value.a];let error=self_.nodeCaptures(info.first,epoch,captures,depth+1);if error!=Error.none {return error;}if info.kind==core::LoopKind.update_ {if info.end!=0 {let en=self_.tables.nodes[info.end];for wb_ref in self_.tables.extra[en.a..en.a+en.b] {let r=self_.tables.references[self_.tables.nodes[wb_ref].a];if r.unit==0 {self_.scratch.definition_epochs[r.binding]=epoch;}}}}else {let error=self_.nodeCaptures(info.end,epoch,captures,depth+1);if error!=Error.none {return error;}}let carries=self_.tables.loop_carries[info.carries.start..info.carries.start+info.carries.len];for carry,ci in carries {if info.kind==core::LoopKind.update_ && ci==0 {if self_.tables.nodes[info.first].tag!=core::Tag.reference {self_.scratch.definition_epochs[carry.incoming]=epoch;}}else {let error=self_.noteCapture(carry.incoming,epoch,captures);if error!=Error.none {return error;}}self_.scratch.definition_epochs[carry.iteration]=epoch;self_.scratch.definition_epochs[carry.outgoing]=epoch;}let error=self_.patternCaptures(info.pattern,epoch,captures,depth+1);if error!=Error.none {return error;}let error=self_.nodeCaptures(info.body,epoch,captures,depth+1);if error!=Error.none {return error;}for carry in carries {let error=self_.noteCapture(carry.backedge,epoch,captures);if error!=Error.none {return error;}}},
 construct=>{return self_.nodeCaptures(value.b,epoch,captures,depth+1);},
 pattern_bind=>{let error=self_.patternCaptures(value.a,epoch,captures,depth+1);if error!=Error.none {return error;}let error=self_.nodeCaptures(value.b,epoch,captures,depth+1);if error!=Error.none {return error;}return self_.nodeCaptures(value.c,epoch,captures,depth+1);},
 match_=>{let info=self_.tables.matches[value.a];for input in self_.tables.extra[info.inputs.start..info.inputs.start+info.inputs.len] {let error=self_.nodeCaptures(input,epoch,captures,depth+1);if error!=Error.none {return error;}}for arm in self_.tables.match_arms[info.arms.start..info.arms.start+info.arms.len] {for row in self_.tables.pattern_rows[arm.rows.start..arm.rows.start+arm.rows.len] {for pattern in self_.tables.extra[row.patterns.start..row.patterns.start+row.patterns.len] {let error=self_.patternCaptures(pattern,epoch,captures,depth+1);if error!=Error.none {return error;}}}let error=self_.nodeCaptures(arm.guard_,epoch,captures,depth+1);if error!=Error.none {return error;}let error=self_.nodeCaptures(arm.body,epoch,captures,depth+1);if error!=Error.none {return error;}}},
 update=>{let info=self_.tables.updates[value.a];if info.self_binding!=0 {self_.scratch.definition_epochs[info.self_binding]=epoch;}let error=self_.nodeCaptures(info.root,epoch,captures,depth+1);if error!=Error.none {return error;}for step in self_.tables.update_steps[info.selectors.start..info.selectors.start+info.selectors.len] {let error=self_.nodeCaptures(step.index,epoch,captures,depth+1);if error!=Error.none {return error;}}return self_.nodeCaptures(info.value,epoch,captures,depth+1);},
 spark=>{let info=self_.tables.sparks[value.a];let error=self_.nodeCaptures(info.source,epoch,captures,depth+1);if error!=Error.none {return error;}if info.end!=0 {let error=self_.nodeCaptures(info.end,epoch,captures,depth+1);if error!=Error.none {return error;}}if info.init!=0 {let error=self_.nodeCaptures(info.init,epoch,captures,depth+1);if error!=Error.none {return error;}}for binding in self_.tables.extra[info.captures.start..info.captures.start+info.captures.len] {let error=self_.noteCapture(binding,epoch,captures);if error!=Error.none {return error;}}},
 flat_op=>{if core::flatOpHasOperand(value.c) {return self_.nodeCaptures(value.a,epoch,captures,depth+1);}},_=>{},}return Error.none;}
recursive fn closureExpression(self_:Builder&,source:u32,ty:u32,depth:i64)->u32,Error {let syntax=self_.source.tree.node(source);let parameter_type,error=self_.typeOf(syntax.a);if error!=Error.none {return 0,error;}let parameter=core::Parameter{binding:self_.mappedBinding(self_.source.checked.resolved[syntax.a]),ty:parameter_type,span:self_.source.checked.diagnosticSpan(self_.source.tree,syntax.a),inferred:self_.source.tree.parameter(syntax.a).annotation==0 && !self_.source.tree.parameter(syntax.a).is_unit, ..};let previous=self_.scratch.return_target;let previous_function=self_.scratch.function_target;let prev_non_do=self_.scratch.non_do_block;var function_block:u32=0;if wordContains(self_.source.checked.function_exit_lambdas,source) {let reserved,error=self_.reserve(syntax.b);if error!=Error.none {return 0,error;}function_block=reserved;}self_.scratch.return_target=0;self_.scratch.function_target=function_block;self_.scratch.non_do_block=syntax.b;let body_value,error=self_.expression(syntax.b,depth+1);self_.scratch.return_target=previous;self_.scratch.function_target=previous_function;self_.scratch.non_do_block=prev_non_do;if error!=Error.none {return 0,error;}var body=body_value;if function_block!=0 {let signature,error=self_.callableType(ty);if error!=Error.none {return 0,error;}if signature.tag!=types::Tag.function {return 0,Error.core_limit;}let completion,error=self_.make(syntax.b,core::Node{tag:core::Tag.return_,ty:types::never,a:body_value,b:function_block, ..});if error!=Error.none {return 0,error;}let children,error=self_.save([completion]);if error!=Error.none {return 0,error;}self_.tables.nodes[function_block]=core::Node{tag:core::Tag.block_,ty:signature.b,a:children.start,b:children.len, ..};body=function_block;}let index,error=self_.captureClosure(body,parameter,ty,source);if error!=Error.none {return 0,error;}if source<self_.source.checked.lambda_closed_rows.len {let rows,error=self_.projectedRowVariables(self_.source.checked.lambda_closed_rows[source]);if error!=Error.none {return 0,error;}self_.tables.closures[index].closed_rows=rows;}let flags=self_.source.tree.extra.items[self_.source.tree.node(syntax.a).c];
return self_.make(source,core::Node{tag:core::Tag.closure,ty:ty,a:index,b:flags & ast::producer_step, ..});}
fn captureClosure(self_:Builder&,body:u32,parameter:core::Parameter,function_type:u32,introduction:u32)->u32,Error {if self_.scratch.definition_epochs.len==0 {let error=self_.allocateEmpty(self_.scratch.definition_epochs,self_.tables.bindings.len);if error!=Error.none {return 0,error;}let error=self_.allocateEmpty(self_.scratch.reference_epochs,self_.tables.bindings.len);if error!=Error.none {return 0,error;}}let error=self_.growCaptureEpochs(self_.scratch.definition_epochs);if error!=Error.none {return 0,error;}let error=self_.growCaptureEpochs(self_.scratch.reference_epochs);if error!=Error.none {return 0,error;}let epochs_error=resizeVisitEpochs(self_,self_.tables.nodes.len);if epochs_error!=Error.none {return 0,epochs_error;}if self_.scratch.capture_epoch==0xffffffff {return 0,Error.core_limit;}self_.scratch.capture_epoch+=1;let epoch=self_.scratch.capture_epoch;if parameter.binding!=0 {self_.scratch.definition_epochs[parameter.binding]=epoch;}var captures=WordBuffer{..};let result,error=captureClosureValues(self_,body,parameter,function_type,epoch,captures);builder::deinit(captures);return result,error;}
fn captureClosureValues(self_:Builder&,body:u32,parameter:core::Parameter,function_type:u32,epoch:u32,captures:WordBuffer&)->u32,Error {let error=self_.nodeCaptures(body,epoch,captures,0);if error!=Error.none {return 0,error;}var count:i64=0;for binding in captures.items {if self_.scratch.definition_epochs[binding]!=epoch {captures.items[count]=binding;count+=1;}}let range,error=self_.save(captures.items[..count]);if error!=Error.none {return 0,error;}let index=self_.tables.closures.len as u32;self_.tables.closures.push(core::ClosureInfo{body:body,parameter:parameter,captures:range,function_type:function_type, ..});return index,Error.none;}
fn growCaptureEpochs(self_:Builder&,epochs:u32[:]&)->Error {let old=epochs.len;if old>=self_.tables.bindings.len {return Error.none;}let source:u32[:]=epochs;let replacement=word_runs.realloc_slice(source,self_.tables.bindings.len);for index in old..replacement.len {replacement[index]=0;}epochs=replacement;return Error.none;}
recursive fn taggedExpression(self_:Builder&,attributes:const u32[:],source:u32,depth:i64)->u32,Error {if depth>=1024 {return 0,Error.core_limit;}if attributes.len==0 {return self_.expression(source,depth+1);}let attribute=attributes[0];if ast::compilerHintAttr(self_.source.tree,self_.source.names,attribute)!=ast::compiler_hint_none {return self_.taggedExpression(attributes[1..],source,depth+1);}let callee,error=self_.expression(self_.source.tree.node(attribute).a,depth+1);if error!=Error.none {return 0,error;}let argument,error=self_.taggedExpression(attributes[1..],source,depth+1);if error!=Error.none {return 0,error;}let ty,error=self_.typeOf(attribute);if error!=Error.none {return 0,error;}let call,error=self_.make(attribute,core::Node{tag:core::Tag.apply,ty:ty,a:callee,b:argument, ..});if error!=Error.none {return 0,error;}self_.tables.tag_calls.push(call);return call,Error.none;}
fn selectorExpression(self_:Builder&,source:u32,ty:u32)->u32,Error {let function=self_.tables.type_nodes[ty];if function.tag!=types::Tag.function {return 0,Error.core_limit;}let body,error=self_.resolvedReference(source,function.b);if error!=Error.none {return 0,error;}let index=self_.tables.closures.len as u32;self_.tables.closures.push(core::ClosureInfo{body:body,parameter:core::Parameter{binding:self_.mappedBinding(self_.source.checked.resolved[source]),ty:function.a,span:self_.source.tree.span(source), ..},captures:List{..},function_type:ty, ..});return self_.make(source,core::Node{tag:core::Tag.closure,ty:ty,a:index, ..});}
fn primitiveExpression(self_:Builder&,source:u32,ty:u32)->u32,Error {let text=self_.source.names.get(self_.source.tree.node(source).a);var metadata=core::Primitive{..};let scalar=intrinsic(text);if scalar.present {metadata=core::Primitive{kind:core::PrimitiveKind.scalar,op:scalar.value.op,arity:scalar.value.arity, ..};}else {let array=arrayIntrinsic(text);if !array.present {let error=self_.diagnostic(core::Code.unsupported,source);return 0,error;}metadata=core::Primitive{kind:core::PrimitiveKind.array,array_op:array.value.op,arity:array.value.arity, ..};}var index:i64=0;while index<self_.tables.primitives.len {let previous=self_.tables.primitives[index];if previous.kind==metadata.kind && previous.op==metadata.op && previous.array_op==metadata.array_op && previous.arity==metadata.arity {break;}index+=1;}if index==self_.tables.primitives.len {self_.tables.primitives.push(metadata);}return self_.make(source,core::Node{tag:core::Tag.primitive_function,ty:ty,a:index as u32, ..});}
recursive fn expression(self_:Builder&,original:u32,depth:i64)->u32,Error {if original==0 {return 0,Error.none;}if self_.scratch.ast_map[original]!=0 {return self_.scratch.ast_map[original],Error.none;}if depth>=1024 {let error=self_.diagnostic(core::Code.complexity,original);return 0,error;}let source=self_.unwrap(original);if source!=original {let id,error=self_.expression(source,depth+1);if error!=Error.none {return 0,error;}self_.scratch.ast_map[original]=id;return id,Error.none;}let syntax=self_.source.tree.node(source);let ty,error=self_.typeOf(source);if error!=Error.none {return 0,error;}let checked .= self_.source.checked;var result:u32=0;if checked.effect_runners.len!=0 || checked.reflections.len!=0 || checked.operation_uses.len!=0 || (source<checked.projections.len && checked.projections[source]==check::handle_site_tag_base) {let special,error=expressionMetadata(self_,source,ty,depth);if error!=Error.none {return 0,error;}if special.present {self_.scratch.ast_map[source]=special.value;return special.value,Error.none;}}let value,error=expressionSyntax(self_,source,syntax,ty,depth);if error!=Error.none {return 0,error;}result=value;if (source as i64)<checked.expr_coercions.len && checked.expr_coercions[source]!=0 {let target_ty,terr=self_.projectType(checked.expr_coercions[source],0);if terr!=Error.none {return 0,terr;}let coerced,cerr=self_.emitDomainCoercion(source,result,self_.tables.nodes[result].ty,target_ty);if cerr!=Error.none {return 0,cerr;}result=coerced;}self_.scratch.ast_map[source]=result;return result,Error.none;}
recursive fn expressionMetadata(self_:Builder&,source:u32,ty:u32,depth:i64)->opt::Option<u32>,Error {let checked .= self_.source.checked;
 if source<checked.projections.len && checked.projections[source]==check::handle_site_tag_base {let node,error=self_.lowerHandleSite(source,ty,depth+1);return opt::some(node),error;}
 var runner:u32=0;if source<checked.effect_runner_ids.len {runner=checked.effect_runner_ids[source];}if runner!=0 {let node,error=self_.effectRunner(source,checked.effect_runners[runner-1],depth+1);return opt::some(node),error;}
 let reflection=checked.reflection(source);if reflection.present {let item=reflection.value;var left:u32=0;match item.kind {of=>{let row,error=self_.projectRow(item.row,0);if error!=Error.none {return opt::none<u32>(),error;}left=row;},descriptor=>{let operation,error=self_.projectOperation(item.label,0);if error!=Error.none {return opt::none<u32>(),error;}left=operation;},_=>{let expression,error=self_.expression(item.left,depth+1);if error!=Error.none {return opt::none<u32>(),error;}left=expression;},}var right:u32=0;if item.right!=0 {let expression,error=self_.expression(item.right,depth+1);if error!=Error.none {return opt::none<u32>(),error;}right=expression;}let node,error=self_.make(source,core::Node{tag:core::Tag.effect_reflection,ty:ty,a:check::reflectionKindCode(item.kind),b:left,c:right, ..});if error!=Error.none {return opt::none<u32>(),error;}if item.kind==check::ReflectionKind.of {self_.tables.erased_declaration_references.push(core::ErasedDeclarationReference{node:node,target:self_.target(item.binding), ..});}return opt::some(node),Error.none;}
 var operation:u32=0;if source<checked.operation_refs.len {operation=checked.operation_refs[source];}if operation!=0 {let node,error=expressionOperation(self_,source,ty,depth,operation);return opt::some(node),error;}return opt::none<u32>(),Error.none;
}
recursive fn expressionOperation(self_:Builder&,source:u32,ty:u32,depth:i64,operation:u32)->u32,Error {let checked .= self_.source.checked;if operation>checked.operation_uses.len {return 0,Error.core_limit;}let use=checked.operation_uses[operation-1];if use.template==0 || use.template>=checked.effect_templates.len {return 0,Error.core_limit;}let catalog=self_.tables.operation_values.len as u32;let arguments,error=self_.projectedTypeList(use.arguments);if error!=Error.none {return 0,error;}let signature,error=self_.projectType(use.signature,0);if error!=Error.none {return 0,error;}let instance,error=self_.projectInstance(use.instance,0);if error!=Error.none {return 0,error;}var capability:u32=0;if use.capability_binding!=0 {let capability_type,error=self_.projectType(checked.bindings[use.capability_binding].ty,0);if error!=Error.none {return 0,error;}let reference,error=self_.projectedReference(source,use.capability_binding,capability_type,use.node);if error!=Error.none {return 0,error;}capability=reference;}else if use.capability!=0 {let value,error=self_.expression(use.capability,depth+1);if error!=Error.none {return 0,error;}capability=value;}self_.tables.operation_values.push(core::OperationValue{identity:checked.effect_templates[use.template].identity,arguments:arguments,signature:signature,instance:instance,capability:capability, ..});var operation_type=signature;if use.call==check::OperationUse_call.value {operation_type=ty;}let operation_node,error=self_.make(source,core::Node{tag:core::Tag.operation_value,ty:operation_type,a:catalog, ..});if error!=Error.none {return 0,error;}if use.call==check::OperationUse_call.value {return operation_node,Error.none;}var prefix=WordBuffer{..};let result,error=operationCall(self_,source,ty,depth,catalog,operation_node,use,prefix);builder::deinit(prefix);return result,error;}
recursive fn operationCall(self_:Builder&,source:u32,ty:u32,depth:i64,catalog:u32,operation_node:u32,use:check::OperationUse,prefix:WordBuffer&)->u32,Error {let operand_type,error=self_.typeOf(use.operand);if error!=Error.none {return 0,error;}let operand,error=self_.runnerOperand(use.operand,operand_type,prefix,depth+1);if error!=Error.none {return 0,error;}var argument=operand;if use.call==check::OperationUse_call.state_read {self_.tables.operation_values[catalog].witness=operand;self_.tables.operation_values[catalog].witness_result=ty;let unit,error=self_.make(source,core::Node{tag:core::Tag.constant,ty:types::unit, ..});if error!=Error.none {return 0,error;}argument=unit;}let call,error=self_.make(source,core::Node{tag:core::Tag.apply,ty:ty,a:operation_node,b:argument, ..});if error!=Error.none {return 0,error;}return self_.sequenceValue(source,prefix.items,call);}
recursive fn expressionSyntax(self_:Builder&,source:u32,syntax:ast::Node,ty:u32,depth:i64)->u32,Error {match syntax.tag {
 ast::tag_integer,ast::tag_float,ast::tag_boolean=>{return self_.make(source,core::Node{tag:core::Tag.constant,ty:ty,a:literalLow(ty,syntax),b:literalHigh(self_,ty,syntax), ..});},ast::tag_string=>{return self_.stringExpression(source,ty);},ast::tag_unit=>{return self_.make(source,core::Node{tag:core::Tag.constant,ty:ty, ..});},
 ast::tag_name=>{
  // A single tuple field target introduces self as a projection of its
  // previous owner. Keep that projection visible to the ownership pass.
  let binding=self_.source.checked.resolved[source];
  if binding!=0 && binding<self_.source.checked.bindings.len && self_.source.checked.bindings[binding].kind==iface::Kind.local {
   let decl=self_.source.checked.bindings[binding].declaration;
   if decl!=0 && decl<self_.source.tree.nodes.len {
    let slot=self_.source.tree.node(decl);
    if slot.tag==ast::tag_rebind_let && slot.b!=0 {return self_.expression(slot.b,depth+1);}
   }
  }
  let ctor=self_.source.checked.constructor_resolved[source];if ctor!=0 {return self_.make(source,core::Node{tag:core::Tag.construct,ty:ty,a:ctor, ..});}if source<self_.source.checked.projections.len && (self_.source.checked.projections[source] & 0xc0000000)==check::comptime_meta_tag_base {let op=self_.source.checked.projections[source] & 0x3fffffff;let path=selectedAccessPath(self_,source);if path.len==0 {return self_.make(source,core::Node{tag:core::Tag.comptime_meta,ty:ty,a:self_.mappedBinding(self_.source.checked.resolved[source]),b:0,c:op, ..});}let types=self_.source.checked.types.list(self_.source.checked.access_types[source]);if types.len!=path.len+1 {let error=self_.diagnostic(core::Code.unresolved_binding,source);return 0,error;}let first_type,ferr=self_.projectType(types[0],0);if ferr!=Error.none {return 0,ferr;}let base_node,berr=self_.make(source,core::Node{tag:core::Tag.comptime_meta,ty:first_type,a:self_.mappedBinding(self_.source.checked.resolved[source]),b:0,c:op, ..});if berr!=Error.none {return 0,berr;}var result=base_node;for idx in 0..path.len {let catalog=path[idx];let result_type,rerr=self_.projectType(types[idx+1],0);if rerr!=Error.none {return 0,rerr;}let meta=self_.source.checked.projection_catalog[catalog];if meta.nominal.unit==0xffffffff && meta.nominal.decl==0xfffffffe {let widened,werr=self_.emitDomainCoercion(source,result,self_.tables.nodes[result].ty,result_type);if werr!=Error.none {return 0,werr;}result=widened;}else if meta.nominal.unit==0xffffffff {let called,cerr=self_.namedCall(source,meta.nominal.decl,[result],result_type);if cerr!=Error.none {return 0,cerr;}result=called;}else {let projection,perr=self_.projectionIndex(catalog,self_.tables.nodes[result].ty,result_type);if perr!=Error.none {return 0,perr;}let projected,jerr=self_.make(source,core::Node{tag:core::Tag.project,ty:result_type,a:result,b:projection, ..});if jerr!=Error.none {return 0,jerr;}result=projected;}}return result,Error.none;}if self_.tables.type_nodes[ty].tag==types::Tag.type_constructor && self_.source.checked.resolved[source]==0 {return self_.make(source,core::Node{tag:core::Tag.type_constructor,ty:ty, ..});}return self_.resolvedReference(source,ty);},ast::tag_selector=>{return self_.selectorExpression(source,ty);},ast::tag_intrinsic=>{return self_.primitiveExpression(source,ty);},
 ast::tag_field_access=>{let ctor=self_.source.checked.constructor_resolved[source];if ctor!=0 {return self_.make(source,core::Node{tag:core::Tag.construct,ty:ty,a:ctor, ..});}if source<self_.source.checked.projections.len && (self_.source.checked.projections[source] & 0xc0000000)==check::comptime_meta_tag_base {let op=self_.source.checked.projections[source] & 0x3fffffff;return self_.make(source,core::Node{tag:core::Tag.comptime_meta,ty:ty,a:self_.mappedBinding(self_.source.checked.resolved[source]),b:0,c:op, ..});}var catalog:u32=0;if source<self_.source.checked.projection_resolved.len {catalog=self_.source.checked.projection_resolved[source];}if catalog==0 {let resolved_binding=self_.source.checked.resolved[source];if resolved_binding!=0 && isMemberTemplate(self_,resolved_binding) {let owner,error=self_.expression(syntax.a,depth+1);if error!=Error.none {return 0,error;}return self_.namedCall(source,resolved_binding,[owner],ty);}if self_.tables.type_nodes[ty].tag==types::Tag.type_constructor && resolved_binding==0 {return self_.make(source,core::Node{tag:core::Tag.type_constructor,ty:ty, ..});}return self_.resolvedReference(source,ty);}let owner,error=self_.expression(syntax.a,depth+1);if error!=Error.none {return 0,error;}let cat_meta=self_.source.checked.projection_catalog[catalog];if cat_meta.nominal.unit==0xffffffff && cat_meta.nominal.decl==0xfffffffe {return self_.emitDomainCoercion(source,owner,self_.tables.nodes[owner].ty,ty);}let projection,error=self_.projectionIndex(catalog,self_.tables.nodes[owner].ty,ty);if error!=Error.none {return 0,error;}return self_.make(source,core::Node{tag:core::Tag.project,ty:ty,a:owner,b:projection, ..});},
 ast::tag_product=>{return self_.productExpression(source,ty,core::Tag.product,depth+1);},ast::tag_array=>{return self_.productExpression(source,ty,core::Tag.array,depth+1);},ast::tag_index_access=>{let owner,error=self_.expression(syntax.a,depth+1);if error!=Error.none {return 0,error;}let index,error=self_.expression(syntax.b,depth+1);if error!=Error.none {return 0,error;}let values,error=self_.save([owner,index]);if error!=Error.none {return 0,error;}if storage::indexLength(self_.source.checked.types,self_.source.checked.expr_types[syntax.b]).present {return self_.make(source,core::Node{tag:core::Tag.storage,ty:ty,a:values.start,b:values.len,c:ops::opCode(ops::Op.read), ..});}return self_.make(source,core::Node{tag:core::Tag.array_op,ty:ty,a:values.start,b:values.len,c:collections::opCode(collections::Op.get), ..});},ast::tag_record=>{return self_.recordExpression(source,ty,depth+1);},
 ast::tag_type_witness=>{var catalog:u32=0;if source<self_.source.checked.constructor_resolved.len {catalog=self_.source.checked.constructor_resolved[source];}if catalog==0 {let error=self_.diagnostic(core::Code.unresolved_binding,source);return 0,error;}let payload,error=self_.expression(syntax.a,depth+1);if error!=Error.none {return 0,error;}return self_.make(source,core::Node{tag:core::Tag.construct,ty:ty,a:catalog,b:payload, ..});},ast::tag_lambda=>{return self_.closureExpression(source,ty,depth+1);},ast::tag_case_expr=>{return self_.caseExpression(source,ty,depth+1);},
 ast::tag_constructor_ref=>{var catalog:u32=0;if source<self_.source.checked.constructor_resolved.len {catalog=self_.source.checked.constructor_resolved[source];}if catalog==0 {let error=self_.diagnostic(core::Code.unresolved_binding,source);return 0,error;}if self_.source.checked.constructors[catalog].payload!=0 {return self_.make(source,core::Node{tag:core::Tag.constructor_function,ty:ty,a:catalog, ..});}return self_.make(source,core::Node{tag:core::Tag.construct,ty:ty,a:catalog, ..});},ast::tag_apply=>{return self_.application(source,depth+1);},
 ast::tag_binary=>{
  let left,error=self_.expression(syntax.b,depth+1);if error!=Error.none {return 0,error;}
  let right,error=self_.expression(syntax.c,depth+1);if error!=Error.none {return 0,error;}
  let spelling=self_.source.names.get(syntax.a);
  let logical_op=binaryOp(spelling);
  if logical_op.present {return self_.make(source,core::Node{tag:core::Tag.logical,op:logical_op.value,ty:ty,a:left,b:right,c:1, ..});}
  var proj:u32=0;if source<self_.source.checked.projections.len {proj=self_.source.checked.projections[source];}
  if proj==check::pipe_binary_tag {return self_.make(source,core::Node{tag:core::Tag.apply,ty:ty,a:right,b:left, ..});}
  if proj==check::pipe_flipped_binary_tag {return self_.make(source,core::Node{tag:core::Tag.apply,ty:ty,a:left,b:right, ..});}
  if proj!=0xffffffff && (proj & check::ctor_tag_cmp_mask)==check::ctor_tag_cmp_base {
   let is_ne=(proj & 0x08000000)!=0;
   let swapped=(proj & 0x04000000)!=0;
   let ctor_idx=proj & 0x03ffffff;
   let val_node=if swapped {right} else {left};
   let val_ty=self_.tables.nodes[val_node].ty;
   let input_range,ierr=self_.save([val_node]);if ierr!=Error.none {return 0,ierr;}
   let ctor_pat,perr=self_.addPattern(source,core::Pattern{tag:core::PatternTag.constructor,ty:val_ty,a:ctor_idx,b:0, ..});if perr!=Error.none {return 0,perr;}
   let row0,r0err=self_.addPatternRow([ctor_pat]);if r0err!=Error.none {return 0,r0err;}
   let wild_pat,werr=self_.addPattern(source,core::Pattern{tag:core::PatternTag.wildcard,ty:val_ty, ..});if werr!=Error.none {return 0,werr;}
   let row1,r1err=self_.addPatternRow([wild_pat]);if r1err!=Error.none {return 0,r1err;}
   let hit_val,herr=self_.make(source,core::Node{tag:core::Tag.constant,ty:types::boolean,a:if is_ne {0} else {1}, ..});if herr!=Error.none {return 0,herr;}
   let miss_val,merr=self_.make(source,core::Node{tag:core::Tag.constant,ty:types::boolean,a:if is_ne {1} else {0}, ..});if merr!=Error.none {return 0,merr;}
   let arm_start=self_.tables.match_arms.len as u32;
   self_.tables.match_arms.append([
    core::MatchArm{rows:List{start:row0,len:1, ..},body:hit_val,span:self_.source.tree.span(source), ..},
    core::MatchArm{rows:List{start:row1,len:1, ..},body:miss_val,span:self_.source.tree.span(source), ..},
   ]);
   let mindex=self_.tables.matches.len as u32;
   self_.tables.matches.push(core::MatchInfo{inputs:input_range,arms:List{start:arm_start,len:2, ..},statement:false, ..});
   return self_.make(source,core::Node{tag:core::Tag.match_,ty:types::boolean,a:mindex, ..});
  }
  if proj==check::type_value_comparison_tag {
   let op=if spelling=="!=" {core::Op.not_equal} else {core::Op.equal};
   return self_.make(source,core::Node{tag:core::Tag.type_same,op:op,ty:ty,a:left,b:right, ..});
  }
  let binding=self_.source.checked.resolved[source];
  if proj!=0xffffffff && (proj & 0xc0000000)==check::binary_dispatch_tag_base {
   let member_sym=proj & 0x3fffffff;
   let sferr=self_.saveFieldName(member_sym);if sferr!=Error.none {return 0,sferr;}
   let mop=scalarOp(check::memberOperator(self_.source.names.get(member_sym)));
   if binding!=0 {
    let actual=resolvedScalarOp(self_,binding,mop,left,right);
    if actual!=core::Op.none {
     return self_.make(source,core::Node{tag:core::Tag.scalar,op:actual,ty:ty,a:left,b:right,c:1, ..});
    }
    let tmpl_name=memberTemplateName(self_,binding);
    if mop==core::Op.not_equal && tmpl_name=="eq" {
     let eq_val,eq_err=self_.namedCall(source,binding,[left,right],types::boolean);
     if eq_err!=Error.none {return 0,eq_err;}
     return self_.make(source,core::Node{tag:core::Tag.scalar,op:core::Op.not_,ty:types::boolean,a:eq_val,c:1, ..});
    }
    if (mop==core::Op.less || mop==core::Op.less_equal || mop==core::Op.greater || mop==core::Op.greater_equal) && tmpl_name=="cmp" && self_.scratch.signature_sources.len!=0 && self_.scratch.signature_sources[source]!=0 {
     var sig_t=self_.source.checked.types.head(self_.scratch.signature_sources[source],0);
     for _ in 0..2 {
      while self_.source.checked.types.node(sig_t).tag==types::Tag.usage || self_.source.checked.types.node(sig_t).tag==types::Tag.forall {
       sig_t=self_.source.checked.types.head(self_.source.checked.types.node(sig_t).a,0);
      }
      if self_.source.checked.types.node(sig_t).tag==types::Tag.function {
       sig_t=self_.source.checked.types.head(self_.source.checked.types.node(sig_t).b,0);
      }
     }
     let ord_node=self_.source.checked.types.node(sig_t);
     if ord_node.tag==types::Tag.nominal {
      let want_name=if mop==core::Op.less || mop==core::Op.greater_equal {"Less"} else {"Greater"};
      let hit_bool:u32=if mop==core::Op.less || mop==core::Op.greater {1} else {0};
      var ctor_idx:u32=0;
      for nom in self_.source.checked.nominals {
       if nom.identity.unit==ord_node.a && nom.identity.decl==ord_node.b {
        for cid in self_.source.checked.types.list(nom.constructors) {
         if self_.source.names.get(self_.source.checked.constructors[cid].name)==want_name {ctor_idx=cid;break;}
        }
        break;
       }
      }
      if ctor_idx!=0 {
       let ord_ty,oerr=self_.projectType(sig_t,0);if oerr!=Error.none {return 0,oerr;}
       let cmp_val,cerr=self_.namedCall(source,binding,[left,right],ord_ty);if cerr!=Error.none {return 0,cerr;}
       let input_range,ierr=self_.save([cmp_val]);if ierr!=Error.none {return 0,ierr;}
       let ctor_pat,perr=self_.addPattern(source,core::Pattern{tag:core::PatternTag.constructor,ty:ord_ty,a:ctor_idx,b:0, ..});if perr!=Error.none {return 0,perr;}
       let row0,r0err=self_.addPatternRow([ctor_pat]);if r0err!=Error.none {return 0,r0err;}
       let wild_pat,werr=self_.addPattern(source,core::Pattern{tag:core::PatternTag.wildcard,ty:ord_ty, ..});if werr!=Error.none {return 0,werr;}
       let row1,r1err=self_.addPatternRow([wild_pat]);if r1err!=Error.none {return 0,r1err;}
       let hit_val,herr=self_.make(source,core::Node{tag:core::Tag.constant,ty:types::boolean,a:hit_bool, ..});if herr!=Error.none {return 0,herr;}
       let miss_val,merr=self_.make(source,core::Node{tag:core::Tag.constant,ty:types::boolean,a:1-hit_bool, ..});if merr!=Error.none {return 0,merr;}
       let arm_start=self_.tables.match_arms.len as u32;
       self_.tables.match_arms.append([
        core::MatchArm{rows:List{start:row0,len:1, ..},body:hit_val,span:self_.source.tree.span(source), ..},
        core::MatchArm{rows:List{start:row1,len:1, ..},body:miss_val,span:self_.source.tree.span(source), ..},
       ]);
       let mindex=self_.tables.matches.len as u32;
       self_.tables.matches.push(core::MatchInfo{inputs:input_range,arms:List{start:arm_start,len:2, ..},statement:false, ..});
       return self_.make(source,core::Node{tag:core::Tag.match_,ty:types::boolean,a:mindex, ..});
      }
     }
    }
    return self_.namedCall(source,binding,[left,right],ty);
   }
   if mop!=core::Op.none && isScalarPair(self_,left,right) {
    return self_.make(source,core::Node{tag:core::Tag.scalar,op:mop,ty:ty,a:left,b:right,c:1, ..});
   }
   return self_.make(source,core::Node{tag:core::Tag.associated,op:mop,ty:ty,a:left,b:right,c:member_sym, ..});
  }
  if binding!=0 {
   let kind=self_.source.checked.bindings[binding].kind;
   let returned,rerr=self_.callableType(ty);if rerr!=Error.none {return 0,rerr;}
   let arity=self_.directArity(binding);
   if (kind==iface::Kind.global || kind==iface::Kind.external) && (!arity.present || arity.value==2) && returned.tag!=types::Tag.function {
    return self_.namedCall(source,binding,[left,right],ty);
   }
   var callee_type=ty;
   if self_.scratch.signature_sources.len!=0 && self_.scratch.signature_sources[source]!=0 {
    let ct,cterr=self_.projectType(self_.scratch.signature_sources[source],0);if cterr!=Error.none {return 0,cterr;}
    callee_type=ct;
   } else {
    let f2,e2=self_.addType(types::Node{tag:types::Tag.function,a:self_.tables.nodes[right].ty,b:ty, ..});if e2!=Error.none {return 0,e2;}
    let f1,e1=self_.addType(types::Node{tag:types::Tag.function,a:self_.tables.nodes[left].ty,b:f2, ..});if e1!=Error.none {return 0,e1;}
    callee_type=f1;
   }
   let initial,ierr=self_.referenceNode(source,binding,callee_type);if ierr!=Error.none {return 0,ierr;}
   let sig1,s1err=self_.callableType(self_.tables.nodes[initial].ty);if s1err!=Error.none {return 0,s1err;}
   if sig1.tag!=types::Tag.function {let derr=self_.diagnostic(core::Code.invalid_call,source);return 0,derr;}
   let mid_val,merr=self_.make(source,core::Node{tag:core::Tag.apply,ty:sig1.b,a:initial,b:left, ..});if merr!=Error.none {return 0,merr;}
   let sig2,s2err=self_.callableType(self_.tables.nodes[mid_val].ty);if s2err!=Error.none {return 0,s2err;}
   if sig2.tag!=types::Tag.function {let derr=self_.diagnostic(core::Code.invalid_call,source);return 0,derr;}
   return self_.make(source,core::Node{tag:core::Tag.apply,ty:sig2.b,a:mid_val,b:right, ..});
  }
  let error=self_.diagnostic(core::Code.unsupported,source);return 0,error;
 },
 ast::tag_unary=>{let spelling=self_.source.names.get(syntax.a);if spelling=="-" || spelling=="~" {let operand,error=self_.expression(syntax.b,depth+1);if error!=Error.none {return 0,error;}return self_.make(source,core::Node{tag:core::Tag.scalar,op:if spelling=="-" {core::Op.neg} else {core::Op.bit_not},ty:ty,a:operand, ..});}if spelling=="not" {let operand,error=self_.expression(syntax.b,depth+1);if error!=Error.none {return 0,error;}return self_.make(source,core::Node{tag:core::Tag.scalar,op:core::Op.not_,ty:ty,a:operand, ..});}let error=self_.diagnostic(core::Code.unsupported,source);return 0,error;},
 ast::tag_if_expr=>{let condition,error=self_.expression(syntax.a,depth+1);if error!=Error.none {return 0,error;}let yes,error=self_.expression(syntax.b,depth+1);if error!=Error.none {return 0,error;}let no,error=self_.expression(syntax.c,depth+1);if error!=Error.none {return 0,error;}return self_.make(source,core::Node{tag:core::Tag.if_value,ty:ty,a:condition,b:yes,c:no, ..});},
 ast::tag_block=>{
  let collected=self_.source.checked.iterator_bodies[source];
  if collected!=0 {return self_.expression(collected,depth+1);}
  if syntax.c!=0 {let provider=self_.source.checked.provider_block_ids[source];if provider!=0 {return self_.providerBlock(source,self_.source.checked.provider_blocks[provider-1],depth+1);}}let id,error=self_.reserve(source);if error!=Error.none {return 0,error;}self_.scratch.ast_map[source]=id;let is_do_block=syntax.c!=0 || source!=self_.scratch.non_do_block;let previous=self_.scratch.return_target;self_.scratch.return_target=id;let include_adapter=syntax.c!=0 && self_.source.checked.resolved[self_.source.tree.blockChildren(source,true)[0]]!=0;let children,error=self_.statements(source,depth+1,include_adapter);self_.scratch.return_target=previous;if error!=Error.none {return 0,error;}self_.tables.nodes[id]=core::Node{tag:core::Tag.block_,ty:ty,a:children.start,b:children.len,c:if is_do_block {2 as u32} else {0 as u32}, ..};return id,Error.none;},
 ast::tag_region_expr=>{let id,error=self_.reserve(source);if error!=Error.none {return 0,error;}let previous_return=self_.scratch.return_target;let previous_function=self_.scratch.function_target;self_.scratch.return_target=0;self_.scratch.function_target=id;let children,error=self_.statements(source,depth+1);self_.scratch.return_target=previous_return;self_.scratch.function_target=previous_function;if error!=Error.none {return 0,error;}self_.tables.nodes[id]=core::Node{tag:core::Tag.block_,ty:ty,a:children.start,b:children.len,c:1, ..};return id,Error.none;},
 ast::tag_fork_expr=>{return self_.forkExpression(source,syntax,ty,depth);},
 ast::tag_spark_expr=>{return self_.sparkExpression(source,syntax,ty,depth);},
 ast::tag_comptime_for=>{return self_.comptimeFor(source,syntax,ty,depth);},
 ast::tag_comptime_project=>{let val_node,verr=self_.expression(syntax.a,depth+1);if verr!=Error.none {return 0,verr;}return self_.make(source,core::Node{tag:core::Tag.comptime_meta,ty:ty,a:val_node,b:self_.mappedBinding(self_.source.checked.resolved[source]),c:0, ..});},
 _=>{let error=self_.diagnostic(core::Code.unsupported,source);return 0,error;},}}
recursive fn sparkExpression(self_:Builder&,source:u32,syntax:ast::Node,ty:u32,depth:i64)->u32,Error {
 let src_id=self_.source.tree.spark_source(source);
 let end_id=self_.source.tree.spark_end(source);
 let is_parallel=self_.source.tree.spark_is_parallel(source);
 let init_id=self_.source.tree.spark_init(source);
 let combine_id=self_.source.tree.spark_combine(source);
 let extra_dims=self_.source.tree.spark_extra_dim_count(source);
 let is_range=end_id!=0;
 let src_node,serr=self_.expression(src_id,depth+1);if serr!=Error.none {return 0,serr;}
 var end_node:u32=0;
 if is_range {
  let en,eerr=self_.expression(end_id,depth+1);if eerr!=Error.none {return 0,eerr;}
  end_node=en;
 }
 var edim_words: u32[6]=[0; 6];
 for dim in 0..extra_dims {
  let ds_node,dserr=self_.expression(self_.source.tree.spark_extra_dim_start(source,dim),depth+1);if dserr!=Error.none {return 0,dserr;}
  let de_node,deerr=self_.expression(self_.source.tree.spark_extra_dim_end(source,dim),depth+1);if deerr!=Error.none {return 0,deerr;}
  edim_words[(dim*3) as i64]=ds_node;
  edim_words[(dim*3+1) as i64]=de_node;
 }
 var init_node:u32=0;
 var combine_node:u32=0;
 if init_id!=0 {
  let ino,ierr=self_.expression(init_id,depth+1);if ierr!=Error.none {return 0,ierr;}
  init_node=ino;
  let cno,cerr=self_.expression(combine_id,depth+1);if cerr!=Error.none {return 0,cerr;}
  combine_node=cno;
 }
 let pat_node,perr=self_.patternNode(syntax.b,depth+1);if perr!=Error.none {return 0,perr;}
 for dim in 0..extra_dims {
  let dp_node,dperr=self_.patternNode(self_.source.tree.spark_extra_dim_pattern(source,dim),depth+1);if dperr!=Error.none {return 0,dperr;}
  edim_words[(dim*3+2) as i64]=dp_node;
 }
 let prev_return=self_.scratch.return_target;
 let prev_fn=self_.scratch.function_target;
 self_.scratch.return_target=0;
 self_.scratch.function_target=0;
 let body_node,berr=self_.expression(syntax.a,depth+1);
 self_.scratch.return_target=prev_return;
 self_.scratch.function_target=prev_fn;
 if berr!=Error.none {return 0,berr;}
 if self_.scratch.definition_epochs.len==0 {
  let e1=self_.allocateEmpty(self_.scratch.definition_epochs,self_.tables.bindings.len);if e1!=Error.none {return 0,e1;}
  let e2=self_.allocateEmpty(self_.scratch.reference_epochs,self_.tables.bindings.len);if e2!=Error.none {return 0,e2;}
 }
 let g1=self_.growCaptureEpochs(self_.scratch.definition_epochs);if g1!=Error.none {return 0,g1;}
 let g2=self_.growCaptureEpochs(self_.scratch.reference_epochs);if g2!=Error.none {return 0,g2;}
 let g3=resizeVisitEpochs(self_,self_.tables.nodes.len);if g3!=Error.none {return 0,g3;}
 if self_.scratch.capture_epoch==0xffffffff {return 0,Error.core_limit;}
 self_.scratch.capture_epoch+=1;
 let epoch=self_.scratch.capture_epoch;
 var captures=WordBuffer{..};
 let pce=self_.patternCaptures(pat_node,epoch,captures,0);
 if pce!=Error.none {builder::deinit(captures);return 0,pce;}
 for dim in 0..extra_dims {
  let dpce=self_.patternCaptures(edim_words[(dim*3+2) as i64],epoch,captures,0);
  if dpce!=Error.none {builder::deinit(captures);return 0,dpce;}
 }
 let bce=self_.nodeCaptures(body_node,epoch,captures,0);
 if bce!=Error.none {builder::deinit(captures);return 0,bce;}
 if combine_node!=0 {
  let cce=self_.nodeCaptures(combine_node,epoch,captures,0);
  if cce!=Error.none {builder::deinit(captures);return 0,cce;}
 }
 var count:i64=0;
 for binding in captures.items {
  if self_.scratch.definition_epochs[binding]!=epoch {captures.items[count]=binding;count+=1;}
 }
 let cap_range,rerr=self_.save(captures.items[..count]);
 builder::deinit(captures);
 if rerr!=Error.none {return 0,rerr;}
 var edim_start:u32=0;
 if extra_dims!=0 {
  let edim_range,ederr=self_.save(edim_words[..(extra_dims*3) as i64]);
  if ederr!=Error.none {return 0,ederr;}
  edim_start=edim_range.start;
 }
 if self_.tables.sparks.len==0xffffffff {return 0,Error.core_limit;}
 let spark_idx=self_.tables.sparks.len as u32;
 self_.tables.sparks.push(core::SparkInfo{is_range:is_range,is_parallel:is_parallel,source:src_node,end:end_node,pattern:pat_node,body:body_node,init:init_node,combine:combine_node,captures:cap_range, ..});
 return self_.make(source,core::Node{tag:core::Tag.spark,ty:ty,a:spark_idx,b:edim_start,c:extra_dims, ..});
}
recursive fn forkExpression(self_:Builder&,source:u32,syntax:ast::Node,ty:u32,depth:i64)->u32,Error {
 let block_id,error=self_.reserve(source);
 if error!=Error.none {return 0,error;}
 var children=WordBuffer{..};
 let entries=ast::List{start:syntax.a,len:syntax.b, ..};
 let entry_count=self_.source.tree.list(entries).len;
 for index in 0..entry_count {
  let entry_id=self_.source.tree.list(entries)[index];
  let entry=self_.source.tree.node(entry_id);
  let outer=self_.source.checked.resolved[entry.b];
  let inner=self_.source.checked.resolved[entry_id];
  if outer==0 || inner==0 {builder::deinit(children);return 0,Error.core_limit;}
  let outer_ty=self_.tables.bindings[self_.mappedBinding(outer)].ty;
  let outer_ref,rerr=self_.referenceNode(entry.b,outer,outer_ty);
  if rerr!=Error.none {builder::deinit(children);return 0,rerr;}
  let bind_node,berr=self_.make(entry_id,core::Node{tag:core::Tag.bind,ty:types::unit,a:self_.mappedBinding(inner),b:outer_ref, ..});
  if berr!=Error.none {builder::deinit(children);return 0,berr;}
  let aerr=builder::append(children,bind_node);
  if aerr!=Error.none {builder::deinit(children);return 0,aerr;}
 }
 let previous_return=self_.scratch.return_target;
 let previous_function=self_.scratch.function_target;
 self_.scratch.return_target=0;
 self_.scratch.function_target=block_id;
 let body_stmts,serr=self_.statements(syntax.c,depth+1);
 self_.scratch.return_target=previous_return;
 self_.scratch.function_target=previous_function;
 if serr!=Error.none {builder::deinit(children);return 0,serr;}
 for child in self_.tables.extra[body_stmts.start..body_stmts.start+body_stmts.len] {
  let aerr=builder::append(children,child);
  if aerr!=Error.none {builder::deinit(children);return 0,aerr;}
 }
 let saved,save_err=self_.save(children.items);
 builder::deinit(children);
 if save_err!=Error.none {return 0,save_err;}
 self_.tables.nodes[block_id]=core::Node{tag:core::Tag.block_,ty:ty,a:saved.start,b:saved.len, ..};
 return self_.make(source,core::Node{tag:core::Tag.fork_,ty:ty,a:block_id,b:entry_count as u32, ..});
}

recursive fn providerBlock(self_:Builder&, source:u32, metadata:check::ProviderBlock, depth:i64)->u32,Error {
 let provider,error=self_.expression(metadata.provider,depth+1);
 if error!=Error.none {return 0,error;}
 let inner,error=self_.reserve(source);
 if error!=Error.none {return 0,error;}
 // A local return and an explicit return[do] both leave the handler body.
 // The provider wraps the value only after that exit.
 let previous=self_.scratch.return_target;
 self_.scratch.return_target=inner;
 self_.scratch.ast_map[source]=inner;
 let children,error=self_.statements(source,depth+1);
 self_.scratch.return_target=previous;
 self_.scratch.ast_map[source]=0;
 if error!=Error.none {return 0,error;}
 let body_type,error=self_.projectType(metadata.body_result,0);
 if error!=Error.none {return 0,error;}
 self_.tables.nodes[inner]=core::Node{tag:core::Tag.block_,ty:body_type,a:children.start,b:children.len,c:2, ..};
 let result_type,error=self_.projectType(metadata.result,0);
 if error!=Error.none {return 0,error;}
 return self_.make(source,core::Node{tag:core::Tag.handle,ty:result_type,a:provider,b:inner, ..});
}
recursive fn runnerOperand(self_:Builder&,source:u32,ty:u32,prefix:WordBuffer&,depth:i64)->u32,Error {
 let value,error=self_.expression(source,depth+1);
 if error!=Error.none {return 0,error;}
 return self_.bindOperand(source,value,ty,prefix);
}
fn bindOperand(self_:Builder&,source:u32,value:u32,ty:u32,prefix:WordBuffer&)->u32,Error {
 if self_.tables.bindings.len==0xffffffff {return 0,Error.core_limit;}
 let binding=self_.tables.bindings.len as u32;
 self_.tables.bindings.push(core::Binding{kind:iface::Kind.local,ty:ty,scheme:types::Scheme{root:ty, ..},target:core::BindingRef{binding:0, ..},span:self_.source.tree.span(source), ..});
 let node,error=self_.make(source,core::Node{tag:core::Tag.bind,ty:types::unit,a:self_.mappedBinding(binding),b:value, ..});
 if error!=Error.none {return 0,error;}
 let error=builder::append(prefix,node);
 if error!=Error.none {return 0,error;}
 return self_.referenceNode(source,binding,ty);
}
fn runnerOperation(self_:Builder&,source:u32,token:u32,parameter:u32,result:u32,row:u32)->u32,Error {let identity=self_.tables.type_nodes[token];if identity.tag!=types::Tag.nominal {return 0,Error.core_limit;}let count=self_.tables.type_extra[identity.c];let signature,error=self_.addType(types::Node{tag:types::Tag.function,a:parameter,b:result,c:row, ..});if error!=Error.none {return 0,error;}let index=self_.tables.operation_values.len as u32;self_.tables.operation_values.push(core::OperationValue{identity:Identity{unit:identity.a,decl:identity.b, ..},arguments:types::List{start:identity.c+1,len:count, ..},signature:signature, ..});return self_.make(source,core::Node{tag:core::Tag.operation_value,ty:signature,a:index, ..});}
recursive fn effectRunner(self_:Builder&,source:u32,metadata:check::EffectRunner,depth:i64)->u32,Error {var prefix=WordBuffer{..};let result,error=effectRunnerValues(self_,source,metadata,depth,prefix);builder::deinit(prefix);return result,error;}
recursive fn effectRunnerValues(self_:Builder&,source:u32,metadata:check::EffectRunner,depth:i64,prefix:WordBuffer&)->u32,Error {let state,error=self_.projectType(metadata.state_type,0);if error!=Error.none {return 0,error;}let result,error=self_.projectType(metadata.body_result,0);if error!=Error.none {return 0,error;}let outer,error=self_.projectRow(metadata.outer_effects,0);if error!=Error.none {return 0,error;}let extended,error=self_.projectRow(metadata.body_effects,0);if error!=Error.none {return 0,error;}let read,error=self_.projectType(metadata.read_token,0);if error!=Error.none {return 0,error;}let write,error=self_.projectType(metadata.write_token,0);if error!=Error.none {return 0,error;}var initial:u32=0;if metadata.kind==check::EffectRunnerKind.run {let value,error=self_.runnerOperand(metadata.initial,state,prefix,depth+1);if error!=Error.none {return 0,error;}initial=value;}var witness:u32=0;if metadata.witness!=0 {let ty,error=self_.typeOf(metadata.witness);if error!=Error.none {return 0,error;}let value,error=self_.runnerOperand(metadata.witness,ty,prefix,depth+1);if error!=Error.none {return 0,error;}witness=value;}var implementation:u32=0;if metadata.implementation!=0 {let ty,error=self_.projectType(metadata.implementation_type,0);if error!=Error.none {return 0,error;}let value,error=self_.runnerOperand(metadata.implementation,ty,prefix,depth+1);if error!=Error.none {return 0,error;}implementation=value;}let action_type,error=self_.projectType(metadata.action_type,0);if error!=Error.none {return 0,error;}let action,error=self_.runnerOperand(metadata.action,action_type,prefix,depth+1);if error!=Error.none {return 0,error;}var first=write;if read!=0 {first=read;}var provider:u32=0;var second:u32=0;if metadata.kind==check::EffectRunnerKind.run {let reader,error=self_.runnerOperation(source,read,types::unit,state,extended);if error!=Error.none {return 0,error;}let writer,error=self_.runnerOperation(source,write,state,types::unit,extended);if error!=Error.none {return 0,error;}let ty,error=self_.addType(types::Node{tag:types::Tag.state_provider,a:read,b:write,c:state, ..});if error!=Error.none {return 0,error;}let value,error=self_.make(source,core::Node{tag:core::Tag.state_provider,ty:ty,a:reader,b:writer,c:initial, ..});if error!=Error.none {return 0,error;}provider=value;second=write;}else {var parameter=state;var returned=types::unit;if read!=0 {parameter=types::unit;returned=state;}let operation,error=self_.runnerOperation(source,first,parameter,returned,extended);if error!=Error.none {return 0,error;}let operation_index=self_.tables.nodes[operation].a;self_.tables.operation_values[operation_index].witness=witness;self_.tables.operation_values[operation_index].witness_result=state;let ty,error=self_.addType(types::Node{tag:types::Tag.provider,a:first,c:outer, ..});if error!=Error.none {return 0,error;}let value,error=self_.make(source,core::Node{tag:core::Tag.effect_provider,ty:ty,a:operation,b:implementation, ..});if error!=Error.none {return 0,error;}provider=value;}let unit,error=self_.make(source,core::Node{tag:core::Tag.constant,ty:types::unit, ..});if error!=Error.none {return 0,error;}let call,error=self_.make(source,core::Node{tag:core::Tag.apply,ty:result,a:action,b:unit, ..});if error!=Error.none {return 0,error;}let handler_type,error=self_.projectType(metadata.result,0);if error!=Error.none {return 0,error;}let handler,error=self_.make(source,core::Node{tag:core::Tag.handle,ty:handler_type,a:provider,b:call,c:(self_.tables.handle_effects.len+1) as u32, ..});if error!=Error.none {return 0,error;}self_.tables.handle_effects.push(core::HandleEffects{node:handler,first:first,second:second,extended:extended,residual:outer, ..});return self_.sequenceValue(source,prefix.items,handler);}
fn callableType(self_:Builder&,original:u32)->types::Node,Error {var id=original;for count in 0..128 {let node=self_.tables.type_nodes[id];if node.tag==types::Tag.nominal && node.a==0 && node.b==storage::shared {id=self_.tables.type_extra[node.c+1];continue;}if node.tag!=types::Tag.usage && node.tag!=types::Tag.forall {return node,Error.none;}id=node.a;}return types::Node{..},Error.core_limit;}
fn namedCall(self_:Builder&,source:u32,binding:u32,arguments:const u32[:],result:u32)->u32,Error {var callee_type=result;if self_.scratch.signature_sources.len!=0 && self_.scratch.signature_sources[source]!=0 {let ty,error=self_.projectType(self_.scratch.signature_sources[source],0);if error!=Error.none {return 0,error;}callee_type=ty;}else {var index=arguments.len;while index!=0 {index-=1;let ty,error=self_.addType(types::Node{tag:types::Tag.function,a:self_.tables.nodes[arguments[index]].ty,b:callee_type, ..});if error!=Error.none {return 0,error;}callee_type=ty;}}let kind=self_.source.checked.bindings[binding].kind;let returned,error=self_.callableType(result);if error!=Error.none {return 0,error;}if kind==iface::Kind.local || kind==iface::Kind.parameter || returned.tag==types::Tag.function {let initial,error=self_.referenceNode(source,binding,callee_type);if error!=Error.none {return 0,error;}var value=initial;for argument in arguments {let signature,error=self_.callableType(self_.tables.nodes[value].ty);if error!=Error.none {return 0,error;}if signature.tag!=types::Tag.function {let error=self_.diagnostic(core::Code.invalid_call,source);return 0,error;}let next,error=self_.make(source,core::Node{tag:core::Tag.apply,ty:signature.b,a:value,b:argument, ..});if error!=Error.none {return 0,error;}value=next;}return value,Error.none;}return self_.typedNamedCall(source,binding,arguments,result,callee_type);}
// The parameters a call gives away. A function declaration records its own.
// A constant that holds a function, such as `const extend = map.extend`,
// has only its type to say so.
fn ownedArguments(self_: const Builder&, binding: u32, count: i64) -> u32 {
    let callee = self_.source.checked.bindings[binding];
    if callee.capability_parameters.own != 0 || callee.named_function { return callee.capability_parameters.own; }
    let types_ .= self_.source.checked.types;
    var own: u32 = 0;
    var arrow = types_.node(types_.head(callee.scheme.root, 0));
    for position in 0..min(count, 32) {
        if arrow.tag != types::Tag.function { break; }
        let parameter = types_.node(types_.head(arrow.a, 0));
        if parameter.tag == types::Tag.usage && parameter.b == types::usageCode(ast::usagekind_own) { own |= (1 as u32) << (position as u32); }
        arrow = types_.node(types_.head(arrow.b, 0));
    }
    return own;
}
// The prelude's `try` only borrows its value, but the `.try` that the value's
// type declares can take it over. Then the call gives that value away.
fn adaptedArgument(self_: const Builder&, source: u32, binding: u32) -> u32 {
    let target = self_.source.checked.bindings[binding];
    if !target.external.present || self_.source.names.get(target.name) != "try" { return 0; }
    let tree .= self_.source.tree;
    let call = tree.node(source);
    var callee: u32 = 0;
    if call.tag == ast::tag_apply { callee = call.a; } else if call.tag == ast::tag_binary { callee = call.c; }
    while tree.node(callee).tag == ast::tag_group { callee = tree.node(callee).a; }
    if tree.node(callee).tag != ast::tag_name { return 0; }
    let selected = self_.source.checked.dispatch_signatures[callee];
    if selected == 0 { return 0; }
    let types_ .= self_.source.checked.types;
    let receiver = types_.node(types_.head(types_.node(types_.head(selected, 0)).a, 0));
    return if receiver.tag == types::Tag.usage && receiver.b == types::usageCode(ast::usagekind_own) { 1 } else { 0 };
}
fn typedNamedCall(self_:Builder&,source:u32,binding:u32,arguments:const u32[:],result:u32,callee_type:u32)->u32,Error {let index=self_.tables.calls.len as u32;self_.tables.calls.push(core::CallInfo{target:self_.target(binding),callee_type:callee_type,own:self_.ownedArguments(binding,arguments.len)|self_.adaptedArgument(source,binding), ..});let values,error=self_.save(arguments);if error!=Error.none {return 0,error;}return self_.make(source,core::Node{tag:core::Tag.call,ty:result,a:index,b:values.start,c:values.len, ..});}
fn literalLow(ty:u32,syntax:ast::Node)->u32 {
 if ty==types::f64_type {return syntax.b;}
 return syntax.a;
}
fn literalHigh(self_:const Builder&,ty:u32,syntax:ast::Node)->u32 {
 if ty==types::f64_type {return syntax.c;}
 let eff_c=coreIntDomainCarrier(self_,ty);
 let eff_ty=if eff_c!=0 {eff_c} else {ty};
 if eff_ty==types::i64_type || eff_ty==types::u64_type {return syntax.b;}
 return 0;
}
fn patternBits(syntax:ast::Node)->u64 {
 let magnitude=ast::integerMagnitude(syntax);
 if (syntax.c & 2)!=0 {return 0 - magnitude;}
 return magnitude;
}
fn scalarTag(self_:const Builder&,original:u32)->types::Tag {var id=original;for step in 0..32 {let ic=coreIntDomainCarrier(self_,id);if ic!=0 {id=ic;continue;}if coreStrDomainRecord(self_,id)!=0 {return types::Tag.unsigned32;}let node=self_.tables.type_nodes[id];if node.tag!=types::Tag.usage {return node.tag;}id=node.a;}return types::Tag.never;}
fn isScalarPair(self_:const Builder&,left:u32,right:u32)->bool {let lt=scalarTag(self_,self_.tables.nodes[left].ty);let rt=scalarTag(self_,self_.tables.nodes[right].ty);return lt==rt && (types::isNumeric(lt) || lt==types::Tag.boolean);}
fn isMemberTemplate(self_:const Builder&,binding:u32)->bool {for template in self_.source.checked.member_templates {if template.binding==binding {return true;}}return false;}
fn memberTemplateName(self_:const Builder&,binding:u32)->const u8[:] {for template in self_.source.checked.member_templates {if template.binding==binding {return self_.source.names.get(template.name);}}return "";}
fn directArity(self_:const Builder&,original:u32)->opt::Option<i64> {var binding=original;for iteration in 0..256 {let metadata=self_.source.checked.bindings[binding];if metadata.kind==iface::Kind.external {return opt::none<i64>();}if metadata.kind!=iface::Kind.global {return opt::some(0 as i64);}for template in self_.source.checked.member_templates {if template.binding==binding {return opt::none<i64>();}}var raw_body:u32=0;let dtag=self_.source.tree.node(metadata.declaration).tag;if dtag==ast::tag_field {raw_body=self_.source.tree.node(metadata.declaration).b;}else if dtag==ast::tag_entry_kernel_decl {let decl=self_.source.tree.entry_kernel_decl(metadata.declaration);if metadata.named_function && decl.stateless {raw_body=decl.first;}else {return opt::some(0 as i64);}}else if dtag==ast::tag_entry_process_decl {return opt::some(0 as i64);}else {raw_body=self_.source.tree.value_decl(metadata.declaration).body;}if raw_body==0 {return opt::some(0 as i64);}
if self_.scratch.binding_map.len!=0 && self_.source.checked.expr_types[raw_body]==0 {
 let body=self_.tables.bodies[self_.tables.bindings[binding].body_id];
 if body.is_function {return opt::some(body.parameters.len as i64);}
 // Alias bodies can encode a higher-arity intrinsic or named function.
 // With no checked source facts, let the caller use normal application.
 return opt::none<i64>();
}
var source=self_.unwrap(raw_body);var count:i64=0;while self_.source.tree.node(source).tag==ast::tag_lambda {let boundary=self_.source.checked.types.node(self_.source.checked.types.head(self_.source.checked.expr_types[source],0)).tag;if count!=0 && (boundary==types::Tag.usage || boundary==types::Tag.forall) {break;}count+=1;source=self_.unwrap(self_.source.tree.node(source).b);}if count!=0 {return opt::some(count);}let leaf_tag=self_.source.tree.node(source).tag;if leaf_tag==ast::tag_intrinsic {let iname=self_.source.names.get(self_.source.tree.node(source).a);let prim=intrinsic(iname);if prim.present {return opt::some(prim.value.arity as i64);}let arr=arrayIntrinsic(iname);if arr.present {return opt::some(arr.value.arity as i64);}return opt::some(0 as i64);}if (leaf_tag!=ast::tag_name && leaf_tag!=ast::tag_field_access) || self_.source.checked.resolved[source]==0 {return opt::some(0 as i64);}binding=self_.source.checked.resolved[source];}return opt::some(0 as i64);}
struct ApplicationArgument {value:u32,site:u32}
type ApplicationBuffer=buffers::Buffer<ApplicationArgument>;
recursive fn appliedValue(self_:Builder&,source:u32,callee:u32,arguments:const u32[:],sites:const ApplicationArgument[:],depth:i64)->u32,Error {if arguments.len!=sites.len {return 0,Error.core_limit;}let first,error=self_.expression(callee,depth+1);if error!=Error.none {return 0,error;}var value=first;for index in 0..arguments.len {if value==0 {return 0,Error.none;}var callable_type=self_.tables.nodes[value].ty;while self_.tables.type_nodes[callable_type].tag==types::Tag.usage || (self_.tables.type_nodes[callable_type].tag==types::Tag.nominal && self_.tables.type_nodes[callable_type].a==0 && self_.tables.type_nodes[callable_type].b==storage::shared) {if self_.tables.type_nodes[callable_type].tag==types::Tag.usage {callable_type=self_.tables.type_nodes[callable_type].a;}else {callable_type=self_.tables.type_extra[self_.tables.type_nodes[callable_type].c+1];}}let signature=self_.tables.type_nodes[callable_type];if signature.tag!=types::Tag.function && signature.tag!=types::Tag.never && signature.tag!=types::Tag.forall {let error=self_.diagnostic(core::Code.invalid_call,source);return 0,error;}let site=sites[sites.len-index-1].site;var instance:u32=0;if signature.tag==types::Tag.forall {let ty,error=self_.typeOf(self_.source.tree.node(site).a);if error!=Error.none {return 0,error;}instance=ty;}let ty,error=self_.typeOf(site);if error!=Error.none {return 0,error;}let next,error=self_.make(site,core::Node{tag:core::Tag.apply,ty:ty,a:value,b:arguments[index],c:instance, ..});if error!=Error.none {return 0,error;}value=next;}return value,Error.none;}

reusable[] var application_runs:ApplicationArgument[>..];
recursive fn application(self_:Builder&,source:u32,depth:i64)->u32,Error {
 if source<self_.source.checked.projections.len && (self_.source.checked.projections[source] & 0xc0000000)==check::comptime_meta_tag_base {let op=self_.source.checked.projections[source] & 0x3fffffff;let ty,terr=self_.typeOf(source);if terr!=Error.none {return 0,terr;}let binder=self_.source.checked.resolved[source];let syntax=self_.source.tree.node(source);if op==3 || op==4 {let tag_ty,tterr=self_.typeOf(syntax.b);if tterr!=Error.none {return 0,tterr;}return self_.make(source,core::Node{tag:core::Tag.comptime_meta,ty:ty,a:self_.mappedBinding(binder),b:tag_ty,c:op, ..});}if op==6 || op==7 {let ctor_idx=self_.source.checked.constructor_resolved[source];return self_.make(source,core::Node{tag:core::Tag.comptime_meta,ty:ty,a:self_.mappedBinding(binder),b:ctor_idx,c:op, ..});}let arg_val,aerr=self_.expression(syntax.b,depth+1);if aerr!=Error.none {return 0,aerr;}return self_.make(source,core::Node{tag:core::Tag.comptime_meta,ty:ty,a:self_.mappedBinding(binder),b:arg_val,c:op, ..});}
 var small_back:ApplicationArgument[8]=[ApplicationArgument{value:0,site:0};8];
 var n_back:i64=0;
 var callee=source;
 var overflow=false;
 let op_refs_len=self_.source.checked.operation_refs.len;
 while self_.source.tree.node(callee).tag==ast::tag_apply {
  if n_back==8 {overflow=true;break;}
  let value=self_.source.tree.node(callee);
  small_back[n_back]=ApplicationArgument{value:value.b,site:callee, ..};
  n_back+=1;
  let inner=self_.unwrap(value.a);
  if inner<op_refs_len && self_.source.checked.operation_refs[inner]!=0 {callee=inner;break;}
  if self_.source.tree.node(value.a).tag==ast::tag_group && self_.source.tree.node(inner).tag==ast::tag_apply {callee=value.a;break;}
  callee=inner;
 }
 if !overflow {
  let syntax=self_.source.tree.node(callee);
  let result,error=self_.typeOf(source);if error!=Error.none {return 0,error;}
  let back=small_back[..n_back];
  if syntax.tag==ast::tag_intrinsic {
   var fast_prim=opt::none<Intrinsic>();
   var is_u32_f32=false;
   var maybe_pre=false;
   {
    let name=self_.source.names.get(syntax.a);
    if name.len>=5 && (name[1]=='u' || name[1]=='f') && name[2]=='3' && name[3]=='2' && name[4]=='.' {
     is_u32_f32=true;
     fast_prim=intrinsic(name);
    } else if self_.source.tree.has_typed_staging || (name.len>=2 && (name[0]=='$' || name[1]=='f' || name[1]=='e' || name[1]=='t' || name[1]=='p')) {
     maybe_pre=true;
    }
   }
   if is_u32_f32 {
    var small_args:u32[8]=[0;8];
    var ai:i64=0;
    var bi=n_back;
    while bi!=0 {bi-=1;let v,e=self_.expression(back[bi].value,depth+1);if e!=Error.none {return 0,e;}small_args[ai]=v;ai+=1;}
    if !fast_prim.present {let error=self_.diagnostic(core::Code.unsupported,source);return 0,error;}
    if ai<fast_prim.value.arity {return self_.appliedValue(source,callee,small_args[..ai],back,depth);}
    if ai!=fast_prim.value.arity {let error=self_.diagnostic(core::Code.invalid_call,source);return 0,error;}
    var right:u32=0;if fast_prim.value.arity==2 {right=small_args[1];}
    return self_.make(source,core::Node{tag:core::Tag.scalar,op:fast_prim.value.op,ty:result,a:small_args[0],b:right, ..});
   }
   if maybe_pre {
    let pre,pre_err=applicationIntrinsicPre(self_,source,callee,syntax,result,depth,back);
    if pre_err!=Error.none {return 0,pre_err;}
    if pre.present {return pre.value,Error.none;}
   }
  }
  var small_args:u32[8]=[0;8];
  var ai:i64=0;
  var bi=n_back;
  while bi!=0 {bi-=1;let v,e=self_.expression(back[bi].value,depth+1);if e!=Error.none {return 0,e;}small_args[ai]=v;ai+=1;}
  return applicationDispatch(self_,source,callee,syntax,result,depth,back,small_args[..ai]);
 }
 var backwards=ApplicationBuffer{..};
 for i in 0..8 {let err=backwards.push(small_back[i],application_runs);if err!=Error.none {backwards.deinit(application_runs);return 0,err;}}
 var arguments=WordBuffer{..};
 let res,err=applicationOverflow(self_,source,callee,depth,backwards,arguments);
 builder::deinit(arguments);
 backwards.deinit(application_runs);
 return res,err;
}
recursive fn applicationIntrinsicPre(self_:Builder&,source:u32,callee:u32,syntax:ast::Node,result:u32,depth:i64,backwards:const ApplicationArgument[:])->opt::Option<u32>,Error {
 var staged_op=squid_check_typed_staging::Op.read_input;
 var has_staged=false;
 var maybe_special=false;
 {
  let name=self_.source.names.get(syntax.a);
  if self_.source.tree.has_typed_staging {
   let op,present=squid_check_typed_staging::lookup(name);
   if present {staged_op=op;has_staged=true;}
  }
  if !has_staged && name.len>=2 && (name[0]=='$' || name[1]=='f' || name[1]=='e' || name[1]=='t' || name[1]=='p') {
   maybe_special=true;
  }
 }
 if has_staged {
  if backwards.len!=squid_check_typed_staging::arity(staged_op) {return opt::none<u32>(),Error.core_limit;}
  let left,error=self_.expression(backwards[backwards.len-1].value,depth+1);if error!=Error.none {return opt::none<u32>(),error;}
  var right:u32=0;if backwards.len==2 {let value,error=self_.expression(backwards[0].value,depth+1);if error!=Error.none {return opt::none<u32>(),error;}right=value;}
  let node,err=self_.make(source,core::Node{tag:core::Tag.staging,ty:result,a:left,b:right,c:squid_check_typed_staging::opCode(staged_op), ..});
  return opt::some(node),err;
 }
 if maybe_special {
  return applicationSpecial(self_,source,callee,syntax,result,depth,backwards);
 }
 return opt::none<u32>(),Error.none;
}
recursive fn applicationOverflow(self_:Builder&,source:u32,start_callee:u32,depth:i64,backwards:ApplicationBuffer&,arguments:WordBuffer&)->u32,Error {
 var callee=start_callee;
 let op_refs_len=self_.source.checked.operation_refs.len;
 while self_.source.tree.node(callee).tag==ast::tag_apply {
  let value=self_.source.tree.node(callee);
  let error=backwards.push(ApplicationArgument{value:value.b,site:callee, ..},application_runs);if error!=Error.none {return 0,error;}
  let inner=self_.unwrap(value.a);
  if inner<op_refs_len && self_.source.checked.operation_refs[inner]!=0 {callee=inner;break;}
  if self_.source.tree.node(value.a).tag==ast::tag_group && self_.source.tree.node(inner).tag==ast::tag_apply {callee=value.a;break;}
  callee=inner;
 }
 let syntax=self_.source.tree.node(callee);
 let result,error=self_.typeOf(source);if error!=Error.none {return 0,error;}
 if syntax.tag==ast::tag_intrinsic {
  let pre,pre_err=applicationIntrinsicPre(self_,source,callee,syntax,result,depth,backwards.items);
  if pre_err!=Error.none {return 0,pre_err;}
  if pre.present {return pre.value,Error.none;}
 }
 var index=backwards.items.len;while index!=0 {index-=1;let value,error=self_.expression(backwards.items[index].value,depth+1);if error!=Error.none {return 0,error;}let error=builder::append(arguments,value);if error!=Error.none {return 0,error;}}
 return applicationDispatch(self_,source,callee,syntax,result,depth,backwards.items,arguments.items);
}
recursive fn applicationDispatch(self_:Builder&,source:u32,callee:u32,syntax:ast::Node,result:u32,depth:i64,backwards:const ApplicationArgument[:],args:const u32[:])->u32,Error {
 if syntax.tag==ast::tag_constructor_ref {var catalog:u32=0;if callee<self_.source.checked.constructor_resolved.len {catalog=self_.source.checked.constructor_resolved[callee];}if catalog==0 || args.len!=1 {let error=self_.diagnostic(core::Code.invalid_call,source);return 0,error;}let payload=self_.source.checked.constructors[catalog].payload;var record:u32=0;if !self_.source.checked.nominals[self_.source.checked.constructors[catalog].nominal].is_opaque && payload!=0 && self_.source.checked.types.node(payload).tag==types::Tag.record {record=1;}return self_.make(source,core::Node{tag:core::Tag.construct,ty:result,a:catalog,b:args[0],c:record, ..});}
 if syntax.tag==ast::tag_name && self_.source.checked.resolved[callee]==0 {let builtin_op=ops::lookupBare(self_.source.names.get(syntax.a));if builtin_op.present && args.len==ops::arity(builtin_op.value) {let values,error=self_.save(args);if error!=Error.none {return 0,error;}return self_.make(source,core::Node{tag:core::Tag.storage,ty:result,a:values.start,b:values.len,c:ops::opCode(builtin_op.value), ..});}}
 if syntax.tag==ast::tag_intrinsic {let name=self_.source.names.get(syntax.a);if name=="@domain.check" {if args.len!=1 {let error=self_.diagnostic(core::Code.invalid_call,source);return 0,error;}return emitDomainCheck(self_,source,args[0],result);}let storage=ops::lookup(name);if storage.present {if args.len!=ops::arity(storage.value) {return 0,Error.core_limit;}let values,error=self_.save(args);if error!=Error.none {return 0,error;}return self_.make(source,core::Node{tag:core::Tag.storage,ty:result,a:values.start,b:values.len,c:ops::opCode(storage.value), ..});}let array=arrayIntrinsic(name);if array.present {if args.len<array.value.arity {return self_.appliedValue(source,callee,args,backwards,depth);}if args.len!=array.value.arity {let error=self_.diagnostic(core::Code.invalid_call,source);return 0,error;}let values,error=self_.save(args);if error!=Error.none {return 0,error;}return self_.make(source,core::Node{tag:core::Tag.array_op,ty:result,a:values.start,b:values.len,c:collections::opCode(array.value.op), ..});}if name=="@product.get" {if args.len!=2 || self_.source.tree.node(self_.unwrap(backwards[0].value)).tag!=ast::tag_integer {let error=self_.diagnostic(core::Code.invalid_call,source);return 0,error;}let field=self_.source.tree.node(self_.unwrap(backwards[0].value)).a;let projection,error=self_.directProjection(self_.tables.nodes[args[0]].ty,result,field);if error!=Error.none {return 0,error;}return self_.make(source,core::Node{tag:core::Tag.project,ty:result,a:args[0],b:projection, ..});}let primitive=intrinsic(name);if !primitive.present {let error=self_.diagnostic(core::Code.unsupported,source);return 0,error;}if args.len<primitive.value.arity {return self_.appliedValue(source,callee,args,backwards,depth);}if args.len!=primitive.value.arity {let error=self_.diagnostic(core::Code.invalid_call,source);return 0,error;}var right:u32=0;if primitive.value.arity==2 {right=args[1];}return self_.make(source,core::Node{tag:core::Tag.scalar,op:primitive.value.op,ty:result,a:args[0],b:right, ..});}
 let binding=self_.source.checked.resolved[callee];
 if binding!=0 && args.len==2 &&
     (self_.source.checked.bindings[binding].capability_parameters.direct_op==squid_check_capability_flow::direct_generate ||
      self_.source.checked.bindings[binding].capability_parameters.direct_op==squid_check_capability_flow::direct_fill) &&
     selectedAccessPath(self_,callee).len==0 {
  let checked_type=self_.source.checked.expr_types[source];
  if storage::lengthOf(self_.source.checked.types,checked_type).present {
   let values,error=self_.save(args);if error!=Error.none {return 0,error;}
   let array_op=if self_.source.checked.bindings[binding].capability_parameters.direct_op==squid_check_capability_flow::direct_fill {collections::Op.fill} else {collections::Op.generate};
   return self_.make(source,core::Node{tag:core::Tag.array_op,ty:result,a:values.start,b:values.len,c:collections::opCode(array_op),..});
  }
 }
 if binding!=0 && syntax.tag==ast::tag_name {let cpath=selectedAccessPath(self_,callee);if cpath.len!=0 {let last_meta=self_.source.checked.projection_catalog[cpath[cpath.len-1]];if last_meta.nominal.unit==0xffffffff {let trait_binding=last_meta.nominal.decl;let owner,oerr=self_.projectedReferencePrefix(callee,binding,callee,cpath.len-1);if oerr!=Error.none {return 0,oerr;}var full=WordBuffer{..};let aerr=builder::append(full,owner);if aerr!=Error.none {builder::deinit(full);return 0,aerr;}let serr=builder::appendSlice(full,args);if serr!=Error.none {builder::deinit(full);return 0,serr;}var callee_type=result;var arg_i=full.items.len;while arg_i!=0 {arg_i-=1;let fn_t,ferr=self_.addType(types::Node{tag:types::Tag.function,a:self_.tables.nodes[full.items[arg_i]].ty,b:callee_type, ..});if ferr!=Error.none {builder::deinit(full);return 0,ferr;}callee_type=fn_t;}if self_.tables.type_nodes[result].tag!=types::Tag.function {let called,cerr=self_.typedNamedCall(source,trait_binding,full.items,result,callee_type);builder::deinit(full);return called,cerr;}let called,cerr=self_.namedCall(source,trait_binding,full.items,result);builder::deinit(full);return called,cerr;}}}if binding!=0 && syntax.tag==ast::tag_field_access && (callee>=self_.source.checked.projection_resolved.len || self_.source.checked.projection_resolved[callee]==0) && isMemberTemplate(self_,binding) {let owner,error=self_.expression(syntax.a,depth+1);if error!=Error.none {return 0,error;}var full=WordBuffer{..};let aerr=builder::append(full,owner);if aerr!=Error.none {builder::deinit(full);return 0,aerr;}let serr=builder::appendSlice(full,args);if serr!=Error.none {builder::deinit(full);return 0,serr;}var callee_type=result;var arg_i=full.items.len;while arg_i!=0 {arg_i-=1;let fn_t,ferr=self_.addType(types::Node{tag:types::Tag.function,a:self_.tables.nodes[full.items[arg_i]].ty,b:callee_type, ..});if ferr!=Error.none {builder::deinit(full);return 0,ferr;}callee_type=fn_t;}if self_.tables.type_nodes[result].tag!=types::Tag.function {let called,cerr=self_.typedNamedCall(source,binding,full.items,result,callee_type);builder::deinit(full);return called,cerr;}let called,cerr=self_.namedCall(source,binding,full.items,result);builder::deinit(full);return called,cerr;}if binding!=0 && self_.source.checked.operation_refs[callee]==0 && (syntax.tag==ast::tag_name || syntax.tag==ast::tag_field_access) && (self_.source.checked.bindings[binding].kind==iface::Kind.global || self_.source.checked.bindings[binding].kind==iface::Kind.external) && (callee>=self_.source.checked.access_paths.len || self_.source.checked.access_paths[callee].len==0) && self_.tables.type_nodes[result].tag!=types::Tag.function {let arity=self_.directArity(binding);if !arity.present || arity.value==args.len {let callee_type,error=self_.typeOf(callee);if error!=Error.none {return 0,error;}return self_.typedNamedCall(source,binding,args,result,callee_type);}}return self_.appliedValue(source,callee,args,backwards,depth);
}
recursive fn applicationSpecial(self_:Builder&,source:u32,callee:u32,syntax:ast::Node,result:u32,depth:i64,backwards:const ApplicationArgument[:])->opt::Option<u32>,Error {let name=self_.source.names.get(syntax.a);
 if name=="@flat.encode" || name=="@flat.decode" || name=="@flat.schema_hash" || name=="@flat.kernel_id" || name=="@flat.kernel_binding_hash" || name=="@flat.kernel_ctx_hash" || name=="@flat.kernel_io_hash" || name=="@flat.process_id" || name=="@flat.process_binding_hash" || name=="@flat.encode_wire" || name=="@flat.decode_wire" || name=="@flat.encode_batch" || name=="@flat.decode_batch" || name=="@flat.scalar" {
  if backwards.len!=1 {let error=self_.diagnostic(core::Code.invalid_call,source);return opt::some(0 as u32),error;}
  let arg,aerr=self_.expression(backwards[0].value,depth+1);if aerr!=Error.none {return opt::none<u32>(),aerr;}
  var op_code:u32=core::flat_op_encode;
  if name=="@flat.decode" {op_code=core::flat_op_decode;}
  else if name=="@flat.encode_wire" {op_code=core::flat_op_encode_wire;}
  else if name=="@flat.decode_wire" {op_code=core::flat_op_decode_wire;}
  else if name=="@flat.encode_batch" {op_code=core::flat_op_encode_batch;}
  else if name=="@flat.decode_batch" {op_code=core::flat_op_decode_batch;}
  else if name=="@flat.scalar" {op_code=core::flat_op_scalar;}
  else if name=="@flat.schema_hash" {op_code=core::flat_op_schema_hash;}
  else if name=="@flat.kernel_id" {op_code=core::flat_op_kernel_id;}
  else if name=="@flat.kernel_binding_hash" {op_code=core::flat_op_kernel_binding_hash;}
  else if name=="@flat.kernel_ctx_hash" {op_code=core::flat_op_kernel_ctx_hash;}
  else if name=="@flat.kernel_io_hash" {op_code=core::flat_op_kernel_io_hash;}
  else if name=="@flat.process_id" {op_code=core::flat_op_process_id;}
  else if name=="@flat.process_binding_hash" {op_code=core::flat_op_process_binding_hash;}
  let value,error=self_.make(source,core::Node{tag:core::Tag.flat_op,ty:result,a:arg,b:self_.tables.nodes[arg].ty,c:op_code, ..});
  return opt::some(value),error;
 }
 if name=="$capture" || name=="$ensure" {
  var body=backwards[0].value;
  var cleanup:u32=0;
  if name=="$ensure" {
   let pair=self_.source.tree.children(body);
   body=pair[0];cleanup=pair[1];
  }
  let inner,err=self_.expression(body,depth+1);if err!=Error.none {return opt::none<u32>(),err;}
  var kind=core::capture_block;
  var nodes:u32[2]=[inner,0];
  var count:i64=1;
  if cleanup!=0 {
   let final,err=self_.expression(cleanup,depth+1);if err!=Error.none {return opt::none<u32>(),err;}
   nodes[1]=final;count=2;kind=core::ensure_block;
  }
  let range,err=self_.save(nodes[..count]);if err!=Error.none {return opt::none<u32>(),err;}
  let value,err=self_.make(source,core::Node{tag:core::Tag.block_,ty:result,a:range.start,b:range.len,c:kind,..});
  return opt::some(value),err;
 }
 if name=="$abort" {
  let value,error=self_.make(source,core::Node{tag:core::Tag.panic,ty:result,c:core::abort_transfer,..});
  return opt::some(value),error;
 }
 if name=="@trace" {
  if backwards.len!=1 {let error=self_.diagnostic(core::Code.invalid_call,source);return opt::some(0 as u32),error;}
  let arg,err=self_.expression(backwards[0].value,depth+1);
  if err!=Error.none {return opt::none<u32>(),err;}
  let value,error=self_.make(source,core::Node{tag:core::Tag.trace,ty:result,a:arg,..});
  return opt::some(value),error;
 }
 var arity:i64=0;if name=="@effect.provider" || name=="@type.same" || name=="@type.result" || name=="@pipe" {arity=2;}else if name=="@effect.state" || name=="@type.call" {arity=3;}else if name=="@panic" {arity=1;}else {return opt::none<u32>(),Error.none;}if backwards.len!=arity {let error=self_.diagnostic(core::Code.invalid_call,source);return opt::some(0 as u32),error;}
 if name=="@pipe" {let val_node,verr=self_.expression(backwards[1].value,depth+1);if verr!=Error.none {return opt::none<u32>(),verr;}let fn_node,ferr=self_.expression(backwards[0].value,depth+1);if ferr!=Error.none {return opt::none<u32>(),ferr;}let app_node,aerr=self_.make(source,core::Node{tag:core::Tag.apply,ty:result,a:fn_node,b:val_node, ..});return opt::some(app_node),aerr;}
 if name=="@panic" {let literal=self_.source.tree.node(self_.unwrap(backwards[0].value));if literal.tag!=ast::tag_string || literal.b!=0 {let error=self_.diagnostic(core::Code.unsupported,source);return opt::some(0 as u32),error;}let message=self_.source.names.get(literal.a);if message.len>0xffffffff-self_.tables.name_bytes.len {return opt::none<u32>(),Error.core_limit;}let start=self_.tables.name_bytes.len as u32;self_.tables.name_bytes.append(message);let value,error=self_.make(source,core::Node{tag:core::Tag.panic,ty:result,a:start,b:message.len as u32, ..});return opt::some(value),error;}
 if name=="@type.result" || name=="@type.call" {let member=self_.source.tree.node(self_.unwrap(backwards[arity-1].value));if member.tag!=ast::tag_string || member.b!=0 {let error=self_.diagnostic(core::Code.unsupported,source);return opt::some(0 as u32),error;}let sferr=self_.saveFieldName(member.a);if sferr!=Error.none {return opt::none<u32>(),sferr;}let left,error=self_.expression(backwards[arity-2].value,depth+1);if error!=Error.none {return opt::none<u32>(),error;}let binding=self_.source.checked.resolved[source];if name=="@type.result" {var value:u32=0;var error=Error.none;if binding!=0 {value,error=self_.namedCall(source,binding,[left],result);}else {value,error=self_.make(source,core::Node{tag:core::Tag.result_associated,ty:result,a:left,b:member.a, ..});}return opt::some(value),error;}let right,error=self_.expression(backwards[0].value,depth+1);if error!=Error.none {return opt::none<u32>(),error;}let mop=scalarOp(check::memberOperator(self_.source.names.get(member.a)));var value:u32=0;var error=Error.none;if binding!=0 && (mop==core::Op.none || resolvedScalarOp(self_,binding,mop,left,right)!=mop) {value,error=self_.namedCall(source,binding,[left,right],result);}else {value,error=self_.make(source,core::Node{tag:core::Tag.associated,op:mop,ty:result,a:left,b:right,c:member.a, ..});}return opt::some(value),error;}
 let left,error=self_.expression(backwards[arity-1].value,depth+1);if error!=Error.none {return opt::none<u32>(),error;}let right,error=self_.expression(backwards[arity-2].value,depth+1);if error!=Error.none {return opt::none<u32>(),error;}var third:u32=0;var tag=core::Tag.effect_provider;if name=="@effect.state" {tag=core::Tag.state_provider;let value,error=self_.expression(backwards[0].value,depth+1);if error!=Error.none {return opt::none<u32>(),error;}third=value;}else if name=="@type.same" {tag=core::Tag.type_same;}let value,error=self_.make(source,core::Node{tag:tag,ty:result,a:left,b:right,c:third, ..});return opt::some(value),error;
}

fn sequenceValue(self_:Builder&,source:u32,prefix:const u32[:],value:u32)->u32,Error {if prefix.len==0 {return value,Error.none;}let id,error=self_.reserve(source);if error!=Error.none {return 0,error;}var children=WordBuffer{..};let error=builder::appendSlice(children,prefix);if error!=Error.none {builder::deinit(children);return 0,error;}let returned,error=self_.make(source,core::Node{tag:core::Tag.return_,ty:types::never,a:value,b:id, ..});if error!=Error.none {builder::deinit(children);return 0,error;}let error=builder::append(children,returned);if error!=Error.none {builder::deinit(children);return 0,error;}let range,error=self_.save(children.items);builder::deinit(children);if error!=Error.none {return 0,error;}self_.tables.nodes[id]=core::Node{tag:core::Tag.block_,ty:self_.tables.nodes[value].ty,a:range.start,b:range.len, ..};return id,Error.none;}
// A batch contains only raw operands. Keep the checked adapter calls in
// the enclosing suite, in source order, before any pattern unpacking.
// An adapter can exit that suite, but cannot skip work in the batch.
recursive fn flushLazyUseBatch(self_:Builder&,pending:const u32[:],unpacks:const u32[:],children:WordBuffer&,depth:i64)->Error {
 var items=WordBuffer{..};
 var adapters:u32[64]=[0;64];
 var count:i64=0;
 for child in pending {
  let adapter=self_.source.tree.node(self_.source.tree.node(child).b);
  if adapter.tag==ast::tag_adapted_use && self_.source.checked.expr_types[adapter.b]!=0 {
   let raw,error=self_.expression(adapter.a,depth+1);
   if error!=Error.none {builder::deinit(items);return error;}
   let ref,rerr=self_.bindOperand(adapter.a,raw,self_.tables.nodes[raw].ty,items);
   if rerr!=Error.none {builder::deinit(items);return rerr;}
   // Lower the original use (including a discarded result) with a
   // reference to the saved operand in place of its expression.
   self_.scratch.ast_map[adapter.a]=ref;
   let lowered,err=self_.statement(child,depth+1);
   self_.scratch.ast_map[adapter.a]=raw;
   if err!=Error.none {builder::deinit(items);return err;}
   adapters[count]=lowered;
   count+=1;
  } else {
   let lowered,err=self_.statement(child,depth+1);
   if err!=Error.none {builder::deinit(items);return err;}
   let aerr=builder::append(items,lowered);
   if aerr!=Error.none {builder::deinit(items);return aerr;}
  }
 }
 let range,rerr=self_.save(items.items);
 builder::deinit(items);
 if rerr!=Error.none {return rerr;}
 let batch,berr=self_.make(pending[0],core::Node{tag:core::Tag.use_batch,ty:types::unit,a:range.start,b:range.len, ..});
 if berr!=Error.none {return berr;}
 let appended=builder::append(children,batch);
 if appended!=Error.none {return appended;}
 let adapted=builder::appendSlice(children,adapters[..count]);
 if adapted!=Error.none {return adapted;}
 for child in unpacks {
  let lowered,err=self_.statement(child,depth+1);
  if err!=Error.none {return err;}
  let aerr=builder::append(children,lowered);
  if aerr!=Error.none {return aerr;}
 }
 return Error.none;
}
// A scalar expression may be crossed only if it cannot trap, call user
// code or read the producer we want to delay. Charge the whole search to
// one small budget, including constants and both sides of each operation.
recursive fn independentScalar(self_:const Builder&,id:u32,producer:u32,budget:i64&)->bool {
 if id==0 || budget==0 {return false;}
 budget-=1;
 let n=self_.tables.nodes[id];
 if !types::isNumericId(n.ty) && n.ty!=types::boolean {return false;}
 match n.tag {
  constant=>{return true;},
  reference=>{
   let ref=self_.tables.references[n.a];
   if ref.unit!=0 || ref.binding==0 || ref.binding==producer {return false;}
   let kind=self_.tables.bindings[ref.binding].kind;
   return kind==iface::Kind.local || kind==iface::Kind.parameter;
  },
  scalar=>{
   return core::isSafeNonTrappingOp(n.op) && independentScalar(self_,n.a,producer,budget)
       && (n.b==0 || independentScalar(self_,n.b,producer,budget));
  },
  _=>{return false;},
 }
}

// Place a scalar let just before a consumer's left operand. The Wasm
// emitter can then leave a single-use result on the stack. Work backwards
// so chains move together. Only rotate let IDs within the same suite:
// strict use lowers to bind too, so its source tag matters here.
fn scheduleLets(self_:const Builder&,syntax:const u32[:],ids:u32[:]) {
 var at=ids.len;
 while at>2 {
  at-=1;
  let consumer=self_.tables.nodes[ids[at]];
  var rhs:u32=0;
  if consumer.tag==core::Tag.return_ {rhs=consumer.a;}
  else if consumer.tag==core::Tag.bind && self_.source.tree.node(syntax[at]).tag==ast::tag_let_stmt {rhs=consumer.b;}
  else {continue;}
  var budget:i64=24;
  var left=self_.tables.nodes[rhs];
  if left.tag!=core::Tag.scalar {continue;}
  while left.tag==core::Tag.scalar && budget>0 {
   left=self_.tables.nodes[left.a];
   budget-=1;
  }
  if left.tag!=core::Tag.reference {continue;}
  let ref=self_.tables.references[left.a];
  if ref.unit!=0 || ref.binding==0 {continue;}
  let producer=self_.tables.bindings[ref.binding];
  if producer.kind!=iface::Kind.local || producer.initializer==0 ||
     self_.tables.nodes[producer.initializer].tag!=core::Tag.scalar {continue;}
  var pos=at;
  while pos>0 {
   pos-=1;
   let id=ids[pos];
   let candidate=self_.tables.nodes[id];
   if candidate.tag!=core::Tag.bind || self_.source.tree.node(syntax[pos]).tag!=ast::tag_let_stmt {break;}
   if candidate.a==ref.binding && pos+1==at {break;}
   if !independentScalar(self_,candidate.b,ref.binding,budget) {break;}
   if candidate.a!=ref.binding {continue;}
   for j in pos..at-1 {ids[j]=ids[j+1];}
   ids[at-1]=id;
   break;
  }
 }
}
recursive fn statements(self_:Builder&,source:u32,depth:i64,include_adapter:bool=false)->List,Error {
 let syntax_children=if include_adapter {self_.source.tree.blockChildren(source,true)} else {self_.source.tree.children(source)};
 let ast_walk_14_count=syntax_children.len;
 var has_lazy=false;
 for idx in 0..ast_walk_14_count {
  if self_.source.tree.node(syntax_children[idx]).tag==ast::tag_lazy_use_stmt { has_lazy=true; break; }
 }
 // Deferred batches have their own placement rules and no longer have
 // a one-to-one syntax-to-statement mapping. Keep their order intact.
 if !has_lazy {
  if ast_walk_14_count<=16 {
   var small_kids:u32[16]=[0;16];
   for idx in 0..ast_walk_14_count {
    let child=syntax_children[idx];
    let value,error=self_.statement(child,depth+1);if error!=Error.none {return List{..},error;}
    small_kids[idx]=value;
   }
   scheduleLets(self_,syntax_children,small_kids[..ast_walk_14_count]);
   return self_.save(small_kids[..ast_walk_14_count]);
  }
  var children=WordBuffer{..};
  for ast_walk_14_index in 0..ast_walk_14_count {let child=syntax_children[ast_walk_14_index];let value,error=self_.statement(child,depth+1);if error!=Error.none {builder::deinit(children);return List{..},error;}let error=builder::append(children,value);if error!=Error.none {builder::deinit(children);return List{..},error;}}
  scheduleLets(self_,syntax_children,children.items);
  let result,error=self_.save(children.items);builder::deinit(children);return result,error;
 }
 var children=WordBuffer{..};
 var pending_ast:u32[64]=[0;64];
 var pending_len:i64=0;
 var pending_names:u32[64]=[0;64];
 var pending_names_len:i64=0;
 var names_overflow=false;
 var unpacks:u32[64]=[0;64];
 var unpacks_len:i64=0;
 for idx in 0..ast_walk_14_count {
  let child=syntax_children[idx];
  let cnode=self_.source.tree.node(child);
  if cnode.tag==ast::tag_lazy_use_stmt {
   if pending_len>=64 || names_overflow {
    let aerr=self_.flushLazyUseBatch(pending_ast[..pending_len],unpacks[..unpacks_len],children,depth);
    if aerr!=Error.none {builder::deinit(children);return List{..},aerr;}
    pending_len=0;unpacks_len=0;pending_names_len=0;names_overflow=false;
   }
   pending_ast[pending_len]=child;
   pending_len+=1;
   if cnode.a!=0 {
    ast::lazySymPush(cnode.a,pending_names,pending_names_len,names_overflow);
   }
   continue;
  }
  if idx!=0 && ast::lazyUnpacks(self_.source.tree,syntax_children[idx-1],child) {
   unpacks[unpacks_len]=child;
   unpacks_len+=1;
   ast::lazyPatternNames(self_.source.tree,cnode.a,pending_names,pending_names_len,names_overflow);
   continue;
  }
  if pending_len>0 {
   var must_flush=true;
   if cnode.tag==ast::tag_let_stmt {
    if child<self_.source.checked.projections.len && self_.source.checked.projections[child]==check::lazy_float_let_tag {
     must_flush=false;
    }
   }
   if must_flush {
    let aerr=self_.flushLazyUseBatch(pending_ast[..pending_len],unpacks[..unpacks_len],children,depth);
    if aerr!=Error.none {builder::deinit(children);return List{..},aerr;}
    pending_len=0;unpacks_len=0;pending_names_len=0;names_overflow=false;
   }
  }
  let value,error=self_.statement(child,depth+1);
  if error!=Error.none {builder::deinit(children);return List{..},error;}
  let aerr=builder::append(children,value);
  if aerr!=Error.none {builder::deinit(children);return List{..},aerr;}
 }
 if pending_len>0 {
  let aerr=self_.flushLazyUseBatch(pending_ast[..pending_len],unpacks[..unpacks_len],children,depth);
  if aerr!=Error.none {builder::deinit(children);return List{..},aerr;}
 }
 let result,error=self_.save(children.items);builder::deinit(children);return result,error;
}
recursive fn suite(self_:Builder&,source:u32,depth:i64)->u32,Error {if source==0 {return 0,Error.none;}if depth>=1024 {let error=self_.diagnostic(core::Code.complexity,source);return 0,error;}let children,error=self_.statements(source,depth+1);if error!=Error.none {return 0,error;}let id,error=self_.make(source,core::Node{tag:core::Tag.suite,ty:types::unit,a:children.start,b:children.len, ..});if error!=Error.none {return 0,error;}self_.scratch.ast_map[source]=id;return id,Error.none;}

struct InPlaceLoopCtx {
 target_source:u32=0,
 carries_len:i64=0,
 pat_count:i64=0,
 pat_orig:u32[32]=[0;32],
 wb_bindings:u32[32]=[0;32],
}
var in_place_loop_stack:InPlaceLoopCtx[64]=[InPlaceLoopCtx{};64];
var in_place_loop_len:i64=0;

fn lowerCarries(self_: Builder&, checked: const check::LoopCarry[:]) -> List, Error {
    let start = self_.tables.loop_carries.len;
    if checked.len > 0xffffffff - start { return List {..}, Error.core_limit; }
    for carry in checked {
        self_.tables.loop_carries.push(core::LoopCarry {
            incoming: self_.mappedBinding(carry.incoming),
            iteration: self_.mappedBinding(carry.iteration),
            backedge: self_.mappedBinding(carry.backedge),
            outgoing: self_.mappedBinding(carry.outgoing),
        });
    }
    return List { start: start as u32, len: checked.len as u32 }, Error.none;
}

// Appends the bindings of a lowered pattern in the order the backend visits
// them. False when there are more than 32.
recursive fn patternBindings(self_:const Builder&,pattern:u32,found:u32[32]&,count:i64&)->bool {
 let value=self_.tables.patterns[pattern];
 match value.tag {
  bind=>{if count==32 {return false;}found[count]=value.a;count+=1;},
  product=>{for child in self_.tables.extra[value.a..value.a+value.b] {if !patternBindings(self_,child,found,count) {return false;}}},
  constructor,record_payload=>{if value.b!=0 {return patternBindings(self_,value.b,found,count);}},
  _=>{},
 }
 return true;
}
recursive fn inPlaceLoopStatement(self_:Builder&,source:u32,checked_carries:const check::LoopCarry[:],depth:i64)->u32,Error {
 let syntax=self_.source.tree.node(source);
 let pattern_source=syntax.a;
 let first_source=syntax.b;
 let body_source=self_.source.tree.extra.items[(syntax.c as i64)+1];
 let checked .= self_.source.checked;
 let has_path=source<checked.rebindings.len && checked.rebindings[source].path.len!=0;
 var setup_stmts=WordBuffer{..};
 var idx_tmps:u32[32]=[0;32];
 var has_cur = false;
 var cur_node: u32 = 0;
 if has_path {
  let metadata=checked.rebindings[source];
  let type_path=checked.types.list(checked.access_types[source]);
  let source_path=checked.types.list(metadata.path);
  let access_nodes=checked.types.list(checked.access_nodes[source]);
  if type_path.len!=source_path.len+1 || access_nodes.len!=source_path.len || source_path.len>32 {
   builder::deinit(setup_stmts);
   let error=self_.diagnostic(core::Code.unresolved_binding,source);
   return 0,error;
  }
  let root_ty,rterr=self_.projectType(type_path[0],0);
  if rterr!=Error.none {builder::deinit(setup_stmts);return 0,rterr;}
  var cur,cerr=self_.referenceNode(source,metadata.root,root_ty);
  if cerr!=Error.none {builder::deinit(setup_stmts);return 0,cerr;}
  for si in 0..source_path.len {
   let access_id=access_nodes[si];
   let access=self_.source.tree.node(access_id);
   let owner_ty,oerr=self_.projectType(type_path[si],0);
   if oerr!=Error.none {builder::deinit(setup_stmts);return 0,oerr;}
   let res_ty,reerr=self_.projectType(type_path[si+1],0);
   if reerr!=Error.none {builder::deinit(setup_stmts);return 0,reerr;}
   if access.tag==ast::tag_index_access && source_path[si]==0 {
    let idx_val,ierr=self_.expression(access.b,depth+1);
    if ierr!=Error.none {builder::deinit(setup_stmts);return 0,ierr;}
    let idx_ty=self_.tables.nodes[idx_val].ty;
    if self_.tables.bindings.len==0xffffffff {builder::deinit(setup_stmts);return 0,Error.core_limit;}
    let idx_b=self_.tables.bindings.len as u32;
    self_.tables.bindings.push(core::Binding{kind:iface::Kind.local,ty:idx_ty,scheme:types::Scheme{root:idx_ty, ..},target:core::BindingRef{binding:0, ..},span:self_.source.tree.span(access.b), ..});
    let idx_bind,iberr=self_.make(access.b,core::Node{tag:core::Tag.bind,ty:types::unit,a:idx_b,b:idx_val, ..});
    if iberr!=Error.none {builder::deinit(setup_stmts);return 0,iberr;}
    let aerr=builder::append(setup_stmts,idx_bind);
    if aerr!=Error.none {builder::deinit(setup_stmts);return 0,aerr;}
    idx_tmps[si]=idx_b;
    let idx_ref,irerr=self_.referenceNode(access.b,idx_b,idx_ty);
    if irerr!=Error.none {builder::deinit(setup_stmts);return 0,irerr;}
    let pair,perr=self_.save([cur,idx_ref]);
    if perr!=Error.none {builder::deinit(setup_stmts);return 0,perr;}
    if storage::indexLength(checked.types,checked.expr_types[access.b]).present {
     let next_cur,nerr=self_.make(access_id,core::Node{tag:core::Tag.storage,ty:res_ty,a:pair.start,b:pair.len,c:ops::opCode(ops::Op.read), ..});
     if nerr!=Error.none {builder::deinit(setup_stmts);return 0,nerr;}
     cur=next_cur;
    }else {
     let next_cur,nerr=self_.make(access_id,core::Node{tag:core::Tag.array_op,ty:res_ty,a:pair.start,b:pair.len,c:collections::opCode(collections::Op.get), ..});
     if nerr!=Error.none {builder::deinit(setup_stmts);return 0,nerr;}
     cur=next_cur;
    }
   }else if access.tag==ast::tag_field_access && source_path[si]!=0 {
    let proj,perr=self_.projectionIndex(source_path[si],owner_ty,res_ty);
    if perr!=Error.none {builder::deinit(setup_stmts);return 0,perr;}
    let next_cur,nerr=self_.make(access_id,core::Node{tag:core::Tag.project,ty:res_ty,a:cur,b:proj, ..});
    if nerr!=Error.none {builder::deinit(setup_stmts);return 0,nerr;}
    cur=next_cur;
   }else {
    builder::deinit(setup_stmts);
    let error=self_.diagnostic(core::Code.unresolved_binding,access_id);
    return 0,error;
   }
  }
  has_cur=true;
  cur_node=cur;
 }
 var info=core::LoopInfo{kind:core::LoopKind.update_,body:0, ..};
 self_.scratch.body_non_scalar=true;
 let id,rerr=self_.reserve(source);
 if rerr!=Error.none {builder::deinit(setup_stmts);return 0,rerr;}
 if self_.tables.loops.len==0xffffffff {builder::deinit(setup_stmts);return 0,Error.core_limit;}
 let catalog=self_.tables.loops.len as u32;
 self_.tables.loops.push(info);
 self_.tables.nodes[id]=core::Node{tag:core::Tag.loop_,ty:types::unit,a:catalog, ..};
 self_.scratch.ast_map[source]=id;
 let carries,carry_error=self_.lowerCarries(checked_carries);
 if carry_error!=Error.none {builder::deinit(setup_stmts);return 0,carry_error;}
 info.carries=carries;
 let cont_ty=self_.tables.bindings[self_.mappedBinding(checked_carries[0].incoming)].ty;
 if has_cur {
  info.first=cur_node;
 }else {
  let first_node,ferr=self_.referenceNode(first_source,checked_carries[0].incoming,cont_ty);
  if ferr!=Error.none {builder::deinit(setup_stmts);return 0,ferr;}
  info.first=first_node;
 }
 if pattern_source!=0 {
  let pat_node,perr=self_.patternNode(pattern_source,depth+1);
  if perr!=Error.none {builder::deinit(setup_stmts);return 0,perr;}
  info.pattern=pat_node;
 }
 let pat_pairs=checked.types.list(checked.access_paths[source]);
 let pat_count=pat_pairs.len/2;
 if pat_count>32 || in_place_loop_len>=64 {builder::deinit(setup_stmts);return 0,Error.core_limit;}
 var ctx=InPlaceLoopCtx{target_source:source,carries_len:checked_carries.len,pat_count:pat_count, ..};
 var wb_refs=WordBuffer{..};
 for pi in 0..pat_count {
  let orig_b=pat_pairs[pi*2];
  let mapped_orig=self_.mappedBinding(orig_b);
  let wb_ty=self_.tables.bindings[mapped_orig].ty;
  if self_.tables.bindings.len==0xffffffff {builder::deinit(wb_refs);builder::deinit(setup_stmts);return 0,Error.core_limit;}
  let wb_b=self_.tables.bindings.len as u32;
  self_.tables.bindings.push(core::Binding{kind:iface::Kind.local,ty:wb_ty,scheme:types::Scheme{root:wb_ty, ..},target:core::BindingRef{binding:0, ..},span:self_.source.tree.span(pattern_source), ..});
  ctx.pat_orig[pi]=orig_b;
  ctx.wb_bindings[pi]=wb_b;
  let wref,wrerr=self_.referenceNode(pattern_source,wb_b,wb_ty);
  if wrerr!=Error.none {builder::deinit(wb_refs);builder::deinit(setup_stmts);return 0,wrerr;}
  let aerr=builder::append(wb_refs,wref);
  if aerr!=Error.none {builder::deinit(wb_refs);builder::deinit(setup_stmts);return 0,aerr;}
 }
 if pat_count>0 {
  // The pairs follow the source, where record fields can stand in any order.
  var order:u32[32]=[0;32];
  var found:i64=0;
  if !patternBindings(self_,info.pattern,order,found) || found!=pat_count {builder::deinit(wb_refs);builder::deinit(setup_stmts);return 0,Error.core_limit;}
  for slot in 0..pat_count {
   var at:i64=0;
   while at<pat_count && self_.mappedBinding(pat_pairs[at*2])!=order[slot] {at+=1;}
   if at==pat_count {builder::deinit(wb_refs);builder::deinit(setup_stmts);return 0,Error.core_limit;}
   order[slot]=wb_refs.items[at];
  }
  let wrange,wrerr=self_.save(order[..pat_count]);
  builder::deinit(wb_refs);
  if wrerr!=Error.none {builder::deinit(setup_stmts);return 0,wrerr;}
  let end_suite,eserr=self_.make(pattern_source,core::Node{tag:core::Tag.suite,ty:types::unit,a:wrange.start,b:wrange.len, ..});
  if eserr!=Error.none {builder::deinit(setup_stmts);return 0,eserr;}
  info.end=end_suite;
 }else {
  builder::deinit(wb_refs);
 }
 let ctx_mark=in_place_loop_len;
 in_place_loop_stack[ctx_mark]=ctx;
 in_place_loop_len=ctx_mark+1;
 let body_list,blerr=self_.statements(body_source,depth+1);
 in_place_loop_len=ctx_mark;
 if blerr!=Error.none {builder::deinit(setup_stmts);return 0,blerr;}
 var body_stmts=WordBuffer{..};
 let body_items=self_.tables.extra[body_list.start..body_list.start+body_list.len];
 let bserr=builder::appendSlice(body_stmts,body_items);
 if bserr!=Error.none {builder::deinit(body_stmts);builder::deinit(setup_stmts);return 0,bserr;}
 for pi in 0..pat_count {
  let orig_b=pat_pairs[pi*2];
  let latest_b=pat_pairs[pi*2+1];
  if latest_b!=orig_b {
   let mapped_latest=self_.mappedBinding(latest_b);
   let lref,lrerr=self_.referenceNode(body_source,latest_b,self_.tables.bindings[mapped_latest].ty);
   if lrerr!=Error.none {builder::deinit(body_stmts);builder::deinit(setup_stmts);return 0,lrerr;}
   let wbind,wberr=self_.make(body_source,core::Node{tag:core::Tag.bind,ty:types::unit,a:ctx.wb_bindings[pi],b:lref,c:1, ..});
   if wberr!=Error.none {builder::deinit(body_stmts);builder::deinit(setup_stmts);return 0,wberr;}
   let aerr=builder::append(body_stmts,wbind);
   if aerr!=Error.none {builder::deinit(body_stmts);builder::deinit(setup_stmts);return 0,aerr;}
  }
 }
 let brange,brerr=self_.save(body_stmts.items);
 builder::deinit(body_stmts);
 if brerr!=Error.none {builder::deinit(setup_stmts);return 0,brerr;}
 let body_node,bnerr=self_.make(body_source,core::Node{tag:core::Tag.suite,ty:types::unit,a:brange.start,b:brange.len, ..});
 if bnerr!=Error.none {builder::deinit(setup_stmts);return 0,bnerr;}
 self_.scratch.ast_map[body_source]=body_node;
 info.body=body_node;
 info.can_exit=self_.tables.loops[catalog].can_exit;
 self_.tables.loops[catalog]=info;
 if !has_path {
  builder::deinit(setup_stmts);
  if source<checked.projection_resolved.len && checked.projection_resolved[source]!=0 {
   let out_b=self_.mappedBinding(checked_carries[0].outgoing);
   let out_ref,orerr=self_.referenceNode(source,checked_carries[0].outgoing,self_.tables.bindings[out_b].ty);
   if orerr!=Error.none {return 0,orerr;}
   let wbind,wberr=self_.make(source,core::Node{tag:core::Tag.bind,ty:types::unit,a:out_b,b:out_ref,c:2+checked.projection_resolved[source], ..});
   if wberr!=Error.none {return 0,wberr;}
   let sr,serr=self_.save([id,wbind]);
   if serr!=Error.none {return 0,serr;}
   return self_.make(source,core::Node{tag:core::Tag.suite,ty:types::unit,a:sr.start,b:sr.len, ..});
  }
  return id,Error.none;
 }
 // Write updated container back into nested place (`state.tokens` / `grid[r]`).
 let metadata=checked.rebindings[source];
 let type_path=checked.types.list(checked.access_types[source]);
 let source_path=checked.types.list(metadata.path);
 let access_nodes=checked.types.list(checked.access_nodes[source]);
 let root_ty,rterr=self_.projectType(type_path[0],0);
 if rterr!=Error.none {builder::deinit(setup_stmts);return 0,rterr;}
 let root_ref,rrerr=self_.referenceNode(source,metadata.self_binding,root_ty);
 if rrerr!=Error.none {builder::deinit(setup_stmts);return 0,rrerr;}
 var mixed=false;
 for catalog_step in source_path {if catalog_step==0 {mixed=true;break;}}
 var path_buf=WordBuffer{..};
 var sel_buf=UpdateBuffer{..};
 var selector_range=List{..};
 if mixed {
  for si in 0..source_path.len {
   let owner_ty,oerr=self_.projectType(type_path[si],0);
   if oerr!=Error.none {sel_buf.deinit(update_runs);builder::deinit(path_buf);builder::deinit(setup_stmts);return 0,oerr;}
   let res_ty,reerr=self_.projectType(type_path[si+1],0);
   if reerr!=Error.none {sel_buf.deinit(update_runs);builder::deinit(path_buf);builder::deinit(setup_stmts);return 0,reerr;}
   var step=core::UpdateStep{source_type:owner_ty,result_type:res_ty, ..};
   if source_path[si]==0 {
    let idx_b=idx_tmps[si];
    let idx_ref,irerr=self_.referenceNode(access_nodes[si],idx_b,self_.tables.bindings[idx_b].ty);
    if irerr!=Error.none {sel_buf.deinit(update_runs);builder::deinit(path_buf);builder::deinit(setup_stmts);return 0,irerr;}
    step.kind=core::UpdateKind.index;
    step.index=idx_ref;
   }else {
    let proj,perr=self_.projectionIndex(source_path[si],owner_ty,res_ty);
    if perr!=Error.none {sel_buf.deinit(update_runs);builder::deinit(path_buf);builder::deinit(setup_stmts);return 0,perr;}
    step.kind=core::UpdateKind.field;
    step.projection=proj;
   }
   let serr=sel_buf.push(step,update_runs);
   if serr!=Error.none {sel_buf.deinit(update_runs);builder::deinit(path_buf);builder::deinit(setup_stmts);return 0,serr;}
  }
  if sel_buf.items.len>0xffffffff-self_.tables.update_steps.len {sel_buf.deinit(update_runs);builder::deinit(path_buf);builder::deinit(setup_stmts);return 0,Error.core_limit;}
  selector_range=List{start:self_.tables.update_steps.len as u32,len:sel_buf.items.len as u32, ..};
  self_.tables.update_steps.append(sel_buf.items);
 }else {
  for si in 0..source_path.len {
   let owner_ty,oerr=self_.projectType(type_path[si],0);
   if oerr!=Error.none {sel_buf.deinit(update_runs);builder::deinit(path_buf);builder::deinit(setup_stmts);return 0,oerr;}
   let res_ty,reerr=self_.projectType(type_path[si+1],0);
   if reerr!=Error.none {sel_buf.deinit(update_runs);builder::deinit(path_buf);builder::deinit(setup_stmts);return 0,reerr;}
   let proj,perr=self_.projectionIndex(source_path[si],owner_ty,res_ty);
   if perr!=Error.none {sel_buf.deinit(update_runs);builder::deinit(path_buf);builder::deinit(setup_stmts);return 0,perr;}
   let aerr=builder::append(path_buf,proj);
   if aerr!=Error.none {sel_buf.deinit(update_runs);builder::deinit(path_buf);builder::deinit(setup_stmts);return 0,aerr;}
  }
 }
 let prange,prerr=self_.save(path_buf.items);
 sel_buf.deinit(update_runs);
 builder::deinit(path_buf);
 if prerr!=Error.none {builder::deinit(setup_stmts);return 0,prerr;}
 let cont_out_ref,corerr=self_.referenceNode(source,checked_carries[0].outgoing,cont_ty);
 if corerr!=Error.none {builder::deinit(setup_stmts);return 0,corerr;}
 let upd_idx=self_.tables.updates.len as u32;
 self_.tables.updates.push(core::UpdateInfo{root:root_ref,path:prange,value:cont_out_ref,self_binding:self_.mappedBinding(checked_carries[0].incoming),selectors:selector_range, ..});
 let root_out=checked.resolved[source];
 let root_out_ty,roterr=self_.projectType(checked.bindings[root_out].ty,0);
 if roterr!=Error.none {builder::deinit(setup_stmts);return 0,roterr;}
 let upd_node,unerr=self_.make(source,core::Node{tag:core::Tag.update,ty:root_out_ty,a:upd_idx, ..});
 if unerr!=Error.none {builder::deinit(setup_stmts);return 0,unerr;}
 var rebind_c:u32=1;
 if source<checked.projection_resolved.len && checked.projection_resolved[source]!=0 {rebind_c=2+checked.projection_resolved[source];}
 let wb_bind,wberr=self_.make(source,core::Node{tag:core::Tag.bind,ty:types::unit,a:self_.mappedBinding(root_out),b:upd_node,c:rebind_c, ..});
 if wberr!=Error.none {builder::deinit(setup_stmts);return 0,wberr;}
 let e1=builder::append(setup_stmts,id);
 if e1!=Error.none {builder::deinit(setup_stmts);return 0,e1;}
 let e2=builder::append(setup_stmts,wb_bind);
 if e2!=Error.none {builder::deinit(setup_stmts);return 0,e2;}
 let srange,srerr=self_.save(setup_stmts.items);
 builder::deinit(setup_stmts);
 if srerr!=Error.none {return 0,srerr;}
 return self_.make(source,core::Node{tag:core::Tag.suite,ty:types::unit,a:srange.start,b:srange.len, ..});
}
// Use the same exit test for a while loop and an explicit leading
// break. Only complement a resolved integer comparison. In particular
// `not (x < y)` can differ from `x >= y` for floating-point values.
fn whileHeader(self_: Builder&, source: u32, condition: u32, exit: u32) -> u32, Error {
    var test = self_.tables.nodes[condition];
    if test.tag == core::Tag.scalar && test.b != 0 {
        let inverse = core::inverseIntegerComparison(test.op);
        let tag = scalarTag(self_, self_.tables.nodes[test.a].ty);
        if inverse != core::Op.none && types::isInteger(tag) && scalarTag(self_, self_.tables.nodes[test.b].ty) == tag {
            test.op = inverse;
            let inverted, error = self_.make(source, test);
            if error != Error.none { return 0, error; }
            return self_.make(source, core::Node { tag: core::Tag.if_stmt, ty: types::unit, a: inverted, b: exit });
        }
    }
    let empty, error = self_.make(source, core::Node { tag: core::Tag.suite, ty: types::unit });
    if error != Error.none { return 0, error; }
    return self_.make(source, core::Node { tag: core::Tag.if_stmt, ty: types::unit, a: condition, b: empty, c: exit });
}

recursive fn loopStatement(self_:Builder&,source:u32,checked_carries:const check::LoopCarry[:],depth:i64)->u32,Error {let syntax=self_.source.tree.node(source);if syntax.tag==ast::tag_for_stmt && ast::for_is_in_place(self_.source.tree,source) {return self_.inPlaceLoopStatement(source,checked_carries,depth);}var info=core::LoopInfo{kind:core::LoopKind.forever,body:0, ..};var first_source:u32=0;var end_source:u32=0;var pattern_source:u32=0;var cond_source:u32=0;var while_let_pat_source:u32=0;var while_let_val_source:u32=0;var body_source=syntax.a;match syntax.tag {ast::tag_forever_stmt=>{},ast::tag_while_stmt=>{cond_source=syntax.a;body_source=syntax.b;},ast::tag_while_let_stmt=>{while_let_pat_source=syntax.a;while_let_val_source=syntax.b;body_source=self_.source.tree.extra.items[syntax.c];},ast::tag_range_stmt=>{info.kind=core::LoopKind.range;first_source=syntax.a;end_source=syntax.b;body_source=syntax.c;},ast::tag_for_stmt=>{let ast_details_start=(syntax.c) as i64;let ast_details_count=self_.source.tree.extra.items[ast_details_start..syntax.c+3].len;let details=ast::List{start:ast_details_start as u32,len:ast_details_count as u32,..};info.kind=core::LoopKind.range;if self_.source.tree.list(details)[0]==0 {info.kind=core::LoopKind.array;}first_source=syntax.b;end_source=self_.source.tree.list(details)[0];pattern_source=syntax.a;body_source=self_.source.tree.list(details)[1];},_=>{abort("invalid checked loop syntax");},}var domain_range=false;var domain_lo:u32=0;var domain_hi_excl:u32=0;if syntax.tag==ast::tag_for_stmt && end_source==0 && (first_source as i64)<self_.source.checked.expr_types.len {let cty=self_.source.checked.types.head(self_.source.checked.expr_types[first_source],0);let sr=storage::strDomainRecord(self_.source.checked.types,cty);if sr!=0 {domain_range=true;domain_lo=0;domain_hi_excl=self_.source.checked.types.node(sr).b;info.kind=core::LoopKind.range;}else {let ic=storage::intDomainCarrier(self_.source.checked.types,cty);if ic!=0 {var dsegs:storage::IntSeg[16]=[storage::IntSeg{0,0};16];let dok,_,dn,_=storage::readIntDomain(self_.source.checked.types,cty,dsegs[..]);if dok && dn==1 {domain_range=true;domain_lo=dsegs[0].lo as u32;domain_hi_excl=(dsegs[0].hi+1) as u32;info.kind=core::LoopKind.range;}}}}let id,error=self_.reserve(source);if error!=Error.none {return 0,error;}if info.kind!=core::LoopKind.range && info.kind!=core::LoopKind.forever {self_.scratch.body_non_scalar=true;}if self_.tables.loops.len==0xffffffff {return 0,Error.core_limit;}let catalog=self_.tables.loops.len as u32;self_.tables.loops.push(info);self_.tables.nodes[id]=core::Node{tag:core::Tag.loop_,ty:types::unit,a:catalog, ..};self_.scratch.ast_map[source]=id;
 let carries,carry_error=self_.lowerCarries(checked_carries);
 if carry_error!=Error.none {return 0,carry_error;}
 info.carries=carries;
 if domain_range {let first,ferr=self_.make(first_source,core::Node{tag:core::Tag.constant,ty:types::u32_type,a:domain_lo, ..});if ferr!=Error.none {return 0,ferr;}info.first=first;let end,eerr=self_.make(first_source,core::Node{tag:core::Tag.constant,ty:types::u32_type,a:domain_hi_excl, ..});if eerr!=Error.none {return 0,eerr;}info.end=end;}else {let first,error=self_.expression(first_source,depth+1);if error!=Error.none {return 0,error;}info.first=first;let end,error=self_.expression(end_source,depth+1);if error!=Error.none {return 0,error;}info.end=end;}if pattern_source!=0 {let pattern,error=self_.patternNode(pattern_source,depth+1);if error!=Error.none {return 0,error;}info.pattern=pattern;let ptag=self_.tables.patterns[pattern].tag;if ptag!=core::PatternTag.bind && ptag!=core::PatternTag.wildcard {self_.scratch.body_non_scalar=true;}}if cond_source!=0 {let cond_node,cerr=self_.expression(cond_source,depth+1);if cerr!=Error.none {return 0,cerr;}var bvals=WordBuffer{..};for carry in checked_carries {let value,verr=self_.referenceNode(cond_source,carry.iteration,self_.tables.bindings[self_.mappedBinding(carry.iteration)].ty);if verr!=Error.none {builder::deinit(bvals);return 0,verr;}let aerr=builder::append(bvals,value);if aerr!=Error.none {builder::deinit(bvals);return 0,aerr;}}let brange,rerr=self_.save(bvals.items);builder::deinit(bvals);if rerr!=Error.none {return 0,rerr;}let exit_break,berr=self_.make(cond_source,core::Node{tag:core::Tag.break_,op:core::Op.none,ty:types::never,a:id,b:brange.start,c:brange.len, ..});if berr!=Error.none {return 0,berr;}let header_if,herr=self_.whileHeader(cond_source,cond_node,exit_break);if herr!=Error.none {return 0,herr;}self_.tables.loops[catalog].can_exit=true;let body_list,blerr=self_.statements(body_source,depth+1);if blerr!=Error.none {return 0,blerr;}var combined=WordBuffer{..};let cerr1=builder::append(combined,header_if);if cerr1!=Error.none {builder::deinit(combined);return 0,cerr1;}let body_items=self_.tables.extra[body_list.start..body_list.start+body_list.len];let cerr2=builder::appendSlice(combined,body_items);if cerr2!=Error.none {builder::deinit(combined);return 0,cerr2;}let crange,srerr=self_.save(combined.items);builder::deinit(combined);if srerr!=Error.none {return 0,srerr;}let body,serr=self_.make(body_source,core::Node{tag:core::Tag.suite,ty:types::unit,a:crange.start,b:crange.len, ..});if serr!=Error.none {return 0,serr;}self_.scratch.ast_map[body_source]=body;info.body=body;}else if while_let_pat_source!=0 {let pat_node,perr=self_.patternNode(while_let_pat_source,depth+1);if perr!=Error.none {return 0,perr;}let val_node,verr=self_.expression(while_let_val_source,depth+1);if verr!=Error.none {return 0,verr;}var bvals=WordBuffer{..};for carry in checked_carries {let value,cerr=self_.referenceNode(while_let_val_source,carry.iteration,self_.tables.bindings[self_.mappedBinding(carry.iteration)].ty);if cerr!=Error.none {builder::deinit(bvals);return 0,cerr;}let aerr=builder::append(bvals,value);if aerr!=Error.none {builder::deinit(bvals);return 0,aerr;}}let brange,rerr=self_.save(bvals.items);builder::deinit(bvals);if rerr!=Error.none {return 0,rerr;}let exit_break,berr=self_.make(while_let_val_source,core::Node{tag:core::Tag.break_,op:core::Op.none,ty:types::never,a:id,b:brange.start,c:brange.len, ..});if berr!=Error.none {return 0,berr;}let exit_range,ererr=self_.save([exit_break]);if ererr!=Error.none {return 0,ererr;}let exit_suite,eserr=self_.make(while_let_val_source,core::Node{tag:core::Tag.suite,ty:types::unit,a:exit_range.start,b:exit_range.len, ..});if eserr!=Error.none {return 0,eserr;}let header_bind,hberr=self_.make(source,core::Node{tag:core::Tag.pattern_bind,ty:types::unit,a:pat_node,b:val_node,c:exit_suite, ..});if hberr!=Error.none {return 0,hberr;}self_.tables.loops[catalog].can_exit=true;let body_list,blerr=self_.statements(body_source,depth+1);if blerr!=Error.none {return 0,blerr;}var combined=WordBuffer{..};let cerr1=builder::append(combined,header_bind);if cerr1!=Error.none {builder::deinit(combined);return 0,cerr1;}let body_items=self_.tables.extra[body_list.start..body_list.start+body_list.len];let cerr2=builder::appendSlice(combined,body_items);if cerr2!=Error.none {builder::deinit(combined);return 0,cerr2;}let crange,srerr=self_.save(combined.items);builder::deinit(combined);if srerr!=Error.none {return 0,srerr;}let body,serr=self_.make(body_source,core::Node{tag:core::Tag.suite,ty:types::unit,a:crange.start,b:crange.len, ..});if serr!=Error.none {return 0,serr;}self_.scratch.ast_map[body_source]=body;info.body=body;}else {let body,error=self_.suite(body_source,depth+1);if error!=Error.none {return 0,error;}info.body=body;}info.can_exit=self_.tables.loops[catalog].can_exit;self_.tables.loops[catalog]=info;return id,Error.none;}
fn breakStatement(self_:Builder&,source:u32,target_source:u32,bindings:const u32[:])->u32,Error {let target_id=self_.scratch.ast_map[target_source];if target_id==0 || self_.tables.nodes[target_id].tag!=core::Tag.loop_ {let error=self_.diagnostic(core::Code.unresolved_binding,source);return 0,error;}let continues=self_.source.tree.node(source).tag==ast::tag_continue_stmt;if !continues {self_.tables.loops[self_.tables.nodes[target_id].a].can_exit=true;}var ip_idx:i64=-1;var probe=in_place_loop_len;while probe>0 {probe-=1;if in_place_loop_stack[probe].target_source==target_source {ip_idx=probe;break;}}let carry_count=if ip_idx>=0 {in_place_loop_stack[ip_idx].carries_len} else {bindings.len};var values=WordBuffer{..};for bi in 0..carry_count {let binding=bindings[bi];if binding==0 || binding>=self_.tables.bindings.len {builder::deinit(values);let error=self_.diagnostic(core::Code.unresolved_binding,source);return 0,error;}let value,error=self_.referenceNode(source,binding,self_.tables.bindings[self_.mappedBinding(binding)].ty);if error!=Error.none {builder::deinit(values);return 0,error;}let error=builder::append(values,value);if error!=Error.none {builder::deinit(values);return 0,error;}}let range,error=self_.save(values.items);builder::deinit(values);if error!=Error.none {return 0,error;}var op=core::Op.none;if continues {op=core::Op.continue_;}let brk_node,berr=self_.make(source,core::Node{tag:core::Tag.break_,op:op,ty:types::never,a:target_id,b:range.start,c:range.len, ..});if berr!=Error.none || ip_idx<0 {return brk_node,berr;}let ctx=in_place_loop_stack[ip_idx];var stmts=WordBuffer{..};for pi in 0..ctx.pat_count {let latest=bindings[ctx.carries_len+pi];if latest!=ctx.pat_orig[pi] {let mapped_latest=self_.mappedBinding(latest);let lref,lrerr=self_.referenceNode(source,latest,self_.tables.bindings[mapped_latest].ty);if lrerr!=Error.none {builder::deinit(stmts);return 0,lrerr;}let wbind,wberr=self_.make(source,core::Node{tag:core::Tag.bind,ty:types::unit,a:ctx.wb_bindings[pi],b:lref,c:1, ..});if wberr!=Error.none {builder::deinit(stmts);return 0,wberr;}let aerr=builder::append(stmts,wbind);if aerr!=Error.none {builder::deinit(stmts);return 0,aerr;}}}if stmts.items.len==0 {builder::deinit(stmts);return brk_node,Error.none;}let baerr=builder::append(stmts,brk_node);if baerr!=Error.none {builder::deinit(stmts);return 0,baerr;}let srange,srerr=self_.save(stmts.items);builder::deinit(stmts);if srerr!=Error.none {return 0,srerr;}return self_.make(source,core::Node{tag:core::Tag.suite,ty:types::unit,a:srange.start,b:srange.len, ..});}
// A generic for is checked with the cursor protocol. Keep a second view
// of the very same body for instantiations with built-in indexed storage.
// Only the parser-generated next, unpack and cursor rebind are skipped.
// In particular the user's pattern guard, effects and loop exits are shared.
recursive fn iteratorSuite(self_: Builder&, source: u32, expansion: u32, depth: i64) -> u32, Error {
    let id, err = self_.suite(expansion, depth);
    if err != Error.none { return 0, err; }
    let suite = self_.tables.nodes[id];
    if suite.b != 2 { return id, Error.none; }
    let loop_node = self_.tables.nodes[self_.tables.extra[suite.a + 1]];
    if loop_node.tag != core::Tag.loop_ { return id, Error.none; }
    let body = self_.tables.nodes[self_.tables.loops[loop_node.a].body];
    if body.tag != core::Tag.suite || body.b < 4 { return id, Error.none; }
    let indexed, ierr = self_.make(source, core::Node {
        tag: core::Tag.suite, ty: types::unit, a: body.a + 3, b: body.b - 3, ..
    });
    if ierr != Error.none { return 0, ierr; }
    self_.tables.nodes[id].c = indexed;
    return id, Error.none;
}

recursive fn statement(self_:Builder&,source:u32,depth:i64)->u32,Error {if depth>=1024 {let error=self_.diagnostic(core::Code.complexity,source);return 0,error;}let syntax=self_.source.tree.node(source);if self_.source.checked.iterator_bodies.len!=0 && self_.source.checked.iterator_bodies[source]!=0 {
 let selected=self_.source.checked.iterator_bodies[source];
 if syntax.tag!=ast::tag_for_stmt {return self_.statement(selected,depth+1);}
 if selected!=self_.source.tree.extra.items[syntax.c+ast::for_cursor_body] {return self_.suite(selected,depth+1);}
 return self_.iteratorSuite(source,selected,depth+1);}match syntax.tag {
 ast::tag_for_stmt,ast::tag_range_stmt,ast::tag_forever_stmt,ast::tag_while_stmt,ast::tag_while_let_stmt=>{let range=self_.source.checked.loop_ranges[source];return self_.loopStatement(source,self_.source.checked.loop_carries[range.start..range.start+range.len],depth+1);},
 ast::tag_break_stmt,ast::tag_continue_stmt=>{var index:u32=0;if self_.scratch.loop_exit_indices.len!=0 {index=self_.scratch.loop_exit_indices[source];}if index==0 {let error=self_.diagnostic(core::Code.unresolved_binding,source);return 0,error;}let exit=self_.source.checked.loop_exits[index-1];return self_.breakStatement(source,exit.loop_,self_.source.checked.types.list(exit.bindings));},
 ast::tag_let_stmt=>{if source<self_.source.checked.projections.len && self_.source.checked.projections[source]==check::handle_composite_let_tag {return self_.make(source,core::Node{tag:core::Tag.constant,ty:types::unit, ..});}let value=self_.source.tree.binding(source);let binding=self_.source.checked.resolved[source];if self_.source.tree.node(value.pattern).tag!=ast::tag_pattern_name || value.fallback!=0 || binding==0 {let pattern,error=self_.patternNode(value.pattern,depth+1);if error!=Error.none {return 0,error;}let expression,error=self_.expression(value.value,depth+1);if error!=Error.none {return 0,error;}let fallback,error=self_.suite(value.fallback,depth+1);if error!=Error.none {return 0,error;}return self_.make(source,core::Node{tag:core::Tag.pattern_bind,ty:types::unit,a:pattern,b:expression,c:fallback, ..});}let expression,error=self_.expression(value.value,depth+1);if error!=Error.none {return 0,error;}return self_.make(source,core::Node{tag:core::Tag.bind,ty:types::unit,a:self_.mappedBinding(binding),b:expression, ..});},
 ast::tag_use_stmt,ast::tag_lazy_use_stmt,ast::tag_iterator_bind=>{
 let adapter=self_.source.tree.node(syntax.b);
 var operand=syntax.b;
 if adapter.tag==ast::tag_adapted_use {
  operand=if self_.source.checked.expr_types[adapter.b]!=0 {adapter.b} else {adapter.a};
 }
 let value,error=self_.expression(operand,depth+1);if error!=Error.none {return 0,error;}if syntax.a==0 || self_.source.names.get(syntax.a)=="_" {return value,Error.none;}let binding=self_.source.checked.resolved[source];if binding==0 {let error=self_.diagnostic(core::Code.unresolved_binding,source);return 0,error;}return self_.make(source,core::Node{tag:core::Tag.bind,ty:types::unit,a:self_.mappedBinding(binding),b:value, ..});},
 ast::tag_rebind_stmt=>{if self_.source.tree.node(syntax.a).tag==ast::tag_pattern_product {var has_with_outer=false;let pcount=self_.source.tree.children(syntax.a).len;for pi in 0..pcount {let child=self_.source.tree.children(syntax.a)[pi];if (child as i64)<self_.source.checked.projection_resolved.len && self_.source.checked.projection_resolved[child]!=0 {has_with_outer=true;break;}}if !has_with_outer {let pat,perr=self_.patternNode(syntax.a,depth+1);if perr!=Error.none {return 0,perr;}let val,verr=self_.expression(syntax.b,depth+1);if verr!=Error.none {return 0,verr;}return self_.make(source,core::Node{tag:core::Tag.pattern_bind,op:if syntax.c!=0 {core::Op.field_rebind} else {core::Op.none},ty:types::unit,a:pat,b:val,c:0, ..});}let val,verr=self_.expression(syntax.b,depth+1);if verr!=Error.none {return 0,verr;}let tup_ty,tterr=self_.typeOf(syntax.a);if tterr!=Error.none {return 0,tterr;}var pchildren=WordBuffer{..};var post_stmts=WordBuffer{..};for pi in 0..pcount {let child=self_.source.tree.children(syntax.a)[pi];let wo=if (child as i64)<self_.source.checked.projection_resolved.len {self_.source.checked.projection_resolved[child]} else {0 as u32};if wo==0 {let cpat,cperr=self_.patternNode(child,depth+1);if cperr!=Error.none {builder::deinit(pchildren);builder::deinit(post_stmts);return 0,cperr;}let aerr=builder::append(pchildren,cpat);if aerr!=Error.none {builder::deinit(pchildren);builder::deinit(post_stmts);return 0,aerr;}}else {let target_b=self_.source.checked.resolved[child];let elem_ty,eterr=self_.typeOf(child);if eterr!=Error.none {builder::deinit(pchildren);builder::deinit(post_stmts);return 0,eterr;}if self_.tables.bindings.len==0xffffffff {builder::deinit(pchildren);builder::deinit(post_stmts);return 0,Error.core_limit;}let tmp_b=self_.tables.bindings.len as u32;self_.tables.bindings.push(core::Binding{kind:iface::Kind.local,ty:elem_ty,scheme:types::Scheme{root:elem_ty, ..},target:core::BindingRef{binding:0, ..},span:self_.source.tree.span(child), ..});let cpat,cperr=self_.addPattern(child,core::Pattern{tag:core::PatternTag.bind,ty:elem_ty,a:tmp_b, ..});if cperr!=Error.none {builder::deinit(pchildren);builder::deinit(post_stmts);return 0,cperr;}let aerr=builder::append(pchildren,cpat);if aerr!=Error.none {builder::deinit(pchildren);builder::deinit(post_stmts);return 0,aerr;}let tref,trerr=self_.referenceNode(child,tmp_b,elem_ty);if trerr!=Error.none {builder::deinit(pchildren);builder::deinit(post_stmts);return 0,trerr;}let wbind,wberr=self_.make(child,core::Node{tag:core::Tag.bind,ty:types::unit,a:self_.mappedBinding(target_b),b:tref,c:2+wo, ..});if wberr!=Error.none {builder::deinit(pchildren);builder::deinit(post_stmts);return 0,wberr;}let paerr=builder::append(post_stmts,wbind);if paerr!=Error.none {builder::deinit(pchildren);builder::deinit(post_stmts);return 0,paerr;}}}let prange,prerr=self_.save(pchildren.items);builder::deinit(pchildren);if prerr!=Error.none {builder::deinit(post_stmts);return 0,prerr;}let prod_pat,pperr=self_.addPattern(syntax.a,core::Pattern{tag:core::PatternTag.product,ty:tup_ty,a:prange.start,b:prange.len, ..});if pperr!=Error.none {builder::deinit(post_stmts);return 0,pperr;}let pb_node,pberr=self_.make(source,core::Node{tag:core::Tag.pattern_bind,ty:types::unit,a:prod_pat,b:val,c:0, ..});if pberr!=Error.none {builder::deinit(post_stmts);return 0,pberr;}var all_stmts=WordBuffer{..};let a1=builder::append(all_stmts,pb_node);let a2=if a1==Error.none {builder::appendSlice(all_stmts,post_stmts.items)} else {a1};builder::deinit(post_stmts);if a2!=Error.none {builder::deinit(all_stmts);return 0,a2;}let srange,srerr=self_.save(all_stmts.items);builder::deinit(all_stmts);if srerr!=Error.none {return 0,srerr;}return self_.make(source,core::Node{tag:core::Tag.suite,ty:types::unit,a:srange.start,b:srange.len, ..});}let binding=self_.source.checked.resolved[source];if binding==0 {let error=self_.diagnostic(core::Code.unresolved_binding,source);return 0,error;}if source<self_.source.checked.rebindings.len && self_.source.checked.rebindings[source].path.len!=0 {var path=WordBuffer{..};var selectors=UpdateBuffer{..};let result,error=rebindPath(self_,source,syntax,binding,depth,path,selectors);selectors.deinit(update_runs);builder::deinit(path);return result,error;}let value,error=self_.expression(syntax.b,depth+1);if error!=Error.none {return 0,error;}var rebind_c:u32=1;if source<self_.source.checked.projection_resolved.len && self_.source.checked.projection_resolved[source]!=0 {rebind_c=2+self_.source.checked.projection_resolved[source];}return self_.make(source,core::Node{tag:core::Tag.bind,ty:types::unit,a:self_.mappedBinding(binding),b:value,c:rebind_c, ..});},
 ast::tag_return_stmt=>{
 let target=if syntax.c==0 {self_.scratch.return_target} else {self_.scratch.ast_map[syntax.c]};
 if target==0 {let error=self_.diagnostic(core::Code.unsupported,source);return 0,error;}let value,error=self_.expression(syntax.a,depth+1);if error!=Error.none {return 0,error;}let id,error=self_.make(source,core::Node{tag:core::Tag.return_,ty:types::never,a:value,b:target, ..});if error!=Error.none {return 0,error;}self_.copyComptimeBreakCarries(source,id);return id,Error.none;},
 ast::tag_function_return_stmt=>{
 if syntax.b!=0 && self_.source.checked.resolved[source]==0 {
  let target=syntax.b;
  let name_error=self_.saveFieldName(target);
  if name_error!=Error.none {return 0,name_error;}
  let value,err=self_.expression(syntax.a,depth+1);
  if err!=Error.none {return 0,err;}
  return self_.make(source,core::Node{tag:core::Tag.return_,ty:types::never,a:value,b:target,c:1, ..});
 }
 if self_.scratch.function_target==0 {let error=self_.diagnostic(core::Code.unsupported,source);return 0,error;}let value,error=self_.expression(syntax.a,depth+1);if error!=Error.none {return 0,error;}return self_.make(source,core::Node{tag:core::Tag.return_,ty:types::never,a:value,b:self_.scratch.function_target, ..});},
 ast::tag_if_stmt=>{let condition,error=self_.expression(syntax.a,depth+1);if error!=Error.none {return 0,error;}let yes,error=self_.suite(syntax.b,depth+1);if error!=Error.none {return 0,error;}let no,error=self_.suite(syntax.c,depth+1);if error!=Error.none {return 0,error;}let id,error=self_.make(source,core::Node{tag:core::Tag.if_stmt,ty:types::unit,a:condition,b:yes,c:no, ..});if error!=Error.none {return 0,error;}let error=self_.copyMerges(source,id);return id,error;},
 ast::tag_case_expr=>{if self_.carryingCase(source) {return self_.caseStatement(source,depth+1);}return self_.expression(source,depth+1);},ast::tag_if_let_stmt=>{return ifLetStatement(self_,source,syntax,depth);},ast::tag_handler_stmt=>{if source<self_.source.checked.projections.len && self_.source.checked.projections[source]==check::handle_materialized_tag {let binding=self_.source.checked.resolved[source];let val_node,verr=self_.expression(syntax.c,depth+1);if verr!=Error.none {return 0,verr;}return self_.make(source,core::Node{tag:core::Tag.bind,ty:types::unit,a:self_.mappedBinding(binding),b:val_node, ..});}return self_.make(source,core::Node{tag:core::Tag.constant,ty:types::unit, ..});},ast::tag_comptime_for=>{return self_.comptimeFor(source,syntax,types::unit,depth);},ast::tag_comptime_if=>{let condition,error=self_.expression(syntax.a,depth+1);if error!=Error.none {return 0,error;}let yes,error=self_.suite(syntax.b,depth+1);if error!=Error.none {return 0,error;}let no,error=self_.suite(syntax.c,depth+1);if error!=Error.none {return 0,error;}let id,error=self_.make(source,core::Node{tag:core::Tag.comptime_if,ty:types::unit,a:condition,b:yes,c:no, ..});if error!=Error.none {return 0,error;}let error=self_.copyMerges(source,id);return id,error;},_=>{return self_.expression(source,depth+1);},}}
fn projectNamedField(self_:Builder&,site:u32,recv:u32,field_sym:u32,field_slot:u32,res_ty:u32)->u32,Error {
 let sferr=self_.saveFieldName(field_sym);
 if sferr!=Error.none { return 0,sferr; }
 let vstart=self_.tables.projection_variants.len as u32;
 self_.tables.projection_variants.push(core::ProjectionVariant{tag:0,field:field_slot, ..});
 let proj_idx=self_.tables.projections.len as u32;
 self_.tables.projections.push(core::Projection{nominal:Identity{0,0, ..},field:field_sym,source_type:self_.tables.nodes[recv].ty,result_type:res_ty,variants:List{vstart,1, ..}, ..});
 return self_.make(site,core::Node{tag:core::Tag.project,ty:res_ty,a:recv,b:proj_idx, ..});
}
fn clearAstMapSpan(self_:Builder&,root:u32) {
 let sp=self_.source.tree.span(root);
 for ni in 1..self_.scratch.ast_map.len {
  if self_.scratch.ast_map[ni]==0 { continue; }
  let ns=self_.source.tree.span(ni as u32);
  if ns.start>=sp.start && ns.end<=sp.end { self_.scratch.ast_map[ni]=0; }
 }
}
recursive fn lowerHandleSite(self_:Builder&,source:u32,ty:u32,depth:i64)->u32,Error {
 var prefix=WordBuffer{..};
 var base_bindings=WordBuffer{..};
 var base_tys=WordBuffer{..};
 var layer_offsets=WordBuffer{..};
 let result,err=lowerHandleSiteBody(self_,source,ty,depth,prefix,base_bindings,base_tys,layer_offsets);
 builder::deinit(layer_offsets);
 builder::deinit(base_tys);
 builder::deinit(base_bindings);
 builder::deinit(prefix);
 return result,err;
}
recursive fn lowerHandleSiteBody(self_:Builder&,source:u32,ty:u32,depth:i64,prefix:WordBuffer&,base_bindings:WordBuffer&,base_tys:WordBuffer&,layer_offsets:WordBuffer&)->u32,Error {
 let checked .= self_.source.checked;
 let words=checked.types.list(checked.access_nodes[source]);
 let stypes=checked.types.list(checked.access_types[source]);
 var pos:i64=0;
 let num_bases=words[pos] as i64; pos+=1;
 for bi in 0..num_bases {
  let bkind=words[pos]; let bast=words[pos+1]; let bty_idx=words[pos+2]; pos+=3;
  let bty,perr=self_.projectType(stypes[bty_idx],0);
  if perr!=Error.none { return 0,perr; }
  var bval:u32=0;
  if bkind==1 {
   let rv,rerr=self_.resolvedReference(bast,bty);
   if rerr!=Error.none { return 0,rerr; }
   bval=rv;
  } else {
   let ev,eerr=self_.expression(bast,depth+1);
   if eerr!=Error.none { return 0,eerr; }
   bval=ev;
  }
  let vty=self_.tables.nodes[bval].ty;
  if self_.tables.bindings.len==0xffffffff { return 0,Error.core_limit; }
  let tmp_b=self_.tables.bindings.len as u32;
  self_.tables.bindings.push(core::Binding{kind:iface::Kind.local,ty:vty,scheme:types::Scheme{root:vty, ..},target:core::BindingRef{binding:0, ..},span:self_.source.tree.span(bast), ..});
  let bnode,berr=self_.make(bast,core::Node{tag:core::Tag.bind,ty:types::unit,a:tmp_b,b:bval, ..});
  if berr!=Error.none { return 0,berr; }
  let e1=builder::append(prefix,bnode); if e1!=Error.none { return 0,e1; }
  let e2=builder::append(base_bindings,tmp_b); if e2!=Error.none { return 0,e2; }
  let e3=builder::append(base_tys,vty); if e3!=Error.none { return 0,e3; }
 }
 let body_kind=words[pos]; let body_arg1=words[pos+1]; let body_arg2=words[pos+2]; pos+=3;
 let body_path_start=pos;
 if body_kind==2 { pos+=(body_arg2 as i64)*3; }
 let arg_ast=words[pos]; pos+=1;
 let num_layers=words[pos] as i64; pos+=1;
 // Scan layer start offsets so we can build nested with_handle from innermost to outermost!
 for li in 0..num_layers {
  let eo=builder::append(layer_offsets,pos as u32);
  if eo!=Error.none { return 0,eo; }
  let lkind=words[pos+1];
  let ncells=words[pos+5] as i64;
  pos+=6+ncells*2;
  if lkind==0 {
   pos+=1; // lh_source
   let opn=words[pos] as i64;
   pos+=1+opn*2;
  } else {
   let plen=words[pos+1] as i64;
   pos+=2+plen*3;
   let opn=words[pos] as i64;
   pos+=1+opn*2;
  }
 }
 // Evaluate argument expression in prefix under outer ambient before installing handlers!
 var arg_node:u32=0;
 if arg_ast==0 || self_.source.tree.node(self_.unwrap(arg_ast)).tag==ast::tag_unit {
  let un,uerr=self_.make(source,core::Node{tag:core::Tag.constant,ty:types::unit, ..});
  if uerr!=Error.none { return 0,uerr; }
  arg_node=un;
 } else {
  let aval,aerr=self_.expression(arg_ast,depth+1);
  if aerr!=Error.none { return 0,aerr; }
  let aty=self_.tables.nodes[aval].ty;
  if self_.tables.bindings.len==0xffffffff { return 0,Error.core_limit; }
  let tmp_arg=self_.tables.bindings.len as u32;
  self_.tables.bindings.push(core::Binding{kind:iface::Kind.local,ty:aty,scheme:types::Scheme{root:aty, ..},target:core::BindingRef{binding:0, ..},span:self_.source.tree.span(arg_ast), ..});
  let anode,aberr=self_.make(arg_ast,core::Node{tag:core::Tag.bind,ty:types::unit,a:tmp_arg,b:aval, ..});
  if aberr!=Error.none { return 0,aberr; }
  let ep=builder::append(prefix,anode);
  if ep!=Error.none { return 0,ep; }
  let aref,arerr=self_.referenceNode(arg_ast,tmp_arg,aty);
  if arerr!=Error.none { return 0,arerr; }
  arg_node=aref;
 }
 // Build body callable node
 var body_fn_node:u32=0;
 if body_kind==2 {
  let bidx=body_arg1 as i64;
  var cur,rerr=self_.referenceNode(source,base_bindings.items[bidx],base_tys.items[bidx]);
  if rerr!=Error.none { return 0,rerr; }
  let plen=body_arg2 as i64;
  for pi in 0..plen {
   let fsym=words[body_path_start+pi*3];
   let fslot=words[body_path_start+pi*3+1];
   let rty_idx=words[body_path_start+pi*3+2];
   let rty,terr=self_.projectType(stypes[rty_idx],0);
   if terr!=Error.none { return 0,terr; }
   let next,perr=self_.projectNamedField(source,cur,fsym,fslot,rty);
   if perr!=Error.none { return 0,perr; }
   cur=next;
  }
  body_fn_node=cur;
 } else if body_kind==1 {
  let bty,terr=self_.projectType(stypes[body_arg2],0);
  if terr!=Error.none { return 0,terr; }
  if body_arg1<checked.operation_refs.len && checked.operation_refs[body_arg1]!=0 {
   let opn,oerr=expressionOperation(self_,body_arg1,bty,depth+1,checked.operation_refs[body_arg1]);
   if oerr!=Error.none { return 0,oerr; }
   body_fn_node=opn;
  } else {
   let rv,rerr=self_.resolvedReference(body_arg1,bty);
   if rerr!=Error.none { return 0,rerr; }
   body_fn_node=rv;
  }
 } else {
  let ev,eerr=self_.expression(body_arg1,depth+1);
  if eerr!=Error.none { return 0,eerr; }
  body_fn_node=ev;
 }
 var body_ty=ty;
 for offset in layer_offsets.items {
  if words[offset+1]!=2 {continue;}
  let sig,err=self_.projectType(stypes[words[offset+4]],0);if err!=Error.none {return 0,err;}
  body_ty=self_.tables.type_nodes[self_.tables.type_nodes[sig].a].b;
 }
 var cur_body=body_fn_node;
 if body_kind!=3 {
  let call,cerr=self_.make(source,core::Node{tag:core::Tag.apply,ty:body_ty,a:body_fn_node,b:arg_node, ..});
  if cerr!=Error.none { return 0,cerr; }
  cur_body=call;
 }
 // Wrap cur_body with nested Tag.with_handle from innermost (num_layers-1) to outermost (0)!
 var li=num_layers;
 while li>0 {
  li-=1;
  let lpos=layer_offsets.items[li] as i64;
  let wrapped,werr=self_.lowerHandleLayer(source,self_.tables.nodes[cur_body].ty,words,stypes,lpos,base_bindings.items,base_tys.items,cur_body,depth);
  if werr!=Error.none { return 0,werr; }
  cur_body=wrapped;
 }
 return self_.sequenceValue(source,prefix.items,cur_body);
}
fn installationLayer(self_:Builder&,site:u32,words:const u32[:],stypes:const u32[:],base_bindings:const u32[:],base_tys:const u32[:],body:u32)->u32,Error {
 let base=words[6];
 var cur,err=self_.referenceNode(site,base_bindings[base],base_tys[base]);if err!=Error.none {return 0,err;}
 for i in 0..words[7] {
  let p=8+i*3;
  let ty,err=self_.projectType(stypes[words[p+2]],0);if err!=Error.none {return 0,err;}
  let next,err=self_.projectNamedField(site,cur,words[p],words[p+1],ty);if err!=Error.none {return 0,err;}
  cur=next;
 }
 let signature,err=self_.projectType(stypes[words[4]],0);if err!=Error.none {return 0,err;}
 let fn_type=self_.tables.type_nodes[signature];
 let install,err=self_.projectNamedField(site,cur,words[0],0,signature);if err!=Error.none {return 0,err;}
 let param=core::Parameter{binding:0,ty:types::unit,span:self_.source.tree.span(site), ..};
 let index,err=self_.captureClosure(body,param,fn_type.a,site);if err!=Error.none {return 0,err;}
 let thunk,err=self_.make(site,core::Node{tag:core::Tag.closure,ty:fn_type.a,a:index, ..});if err!=Error.none {return 0,err;}
 return self_.make(site,core::Node{tag:core::Tag.apply,ty:fn_type.b,a:install,b:thunk, ..});
}
recursive fn lowerHandleLayer(self_:Builder&,source:u32,ty:u32,words:const u32[:],stypes:const u32[:],lpos:i64,base_bindings:const u32[:],base_tys:const u32[:],inner_body:u32,depth:i64)->u32,Error {
 let checked .= self_.source.checked;
 let family_idx=words[lpos];
 let lkind=words[lpos+1];
 let site_ast=words[lpos+2];
 if lkind==2 {return self_.installationLayer(site_ast,words[lpos..],stypes,base_bindings,base_tys,inner_body);}
 let arg_n=words[lpos+3] as i64;
 let args_ty_start=words[lpos+4] as i64;
 let num_cells=words[lpos+5] as i64;
 var cursor=lpos+6;
 var children=WordBuffer{..};
 for ci in 0..num_cells {
  let outer_b=words[cursor];
  let after_b=words[cursor+1];
  cursor+=2;
  let outer_ty=self_.tables.bindings[self_.mappedBinding(outer_b)].ty;
  let outer_ref,rerr=self_.referenceNode(site_ast,outer_b,outer_ty);
  if rerr!=Error.none { builder::deinit(children); return 0,rerr; }
  let cell_node,berr=self_.make(site_ast,core::Node{tag:core::Tag.bind,ty:types::unit,a:self_.mappedBinding(after_b),b:outer_ref,c:1, ..});
  if berr!=Error.none { builder::deinit(children); return 0,berr; }
  let aerr=builder::append(children,cell_node);
  if aerr!=Error.none { builder::deinit(children); return 0,aerr; }
 }
 let family=checked.effect_families[family_idx];
 var pargs=WordBuffer{..};
 for ai in 0..arg_n {
  let pt,perr=self_.projectType(stypes[args_ty_start+ai],0);
  if perr!=Error.none { builder::deinit(pargs); builder::deinit(children); return 0,perr; }
  let aerr=builder::append(pargs,pt);
  if aerr!=Error.none { builder::deinit(pargs); builder::deinit(children); return 0,aerr; }
 }
 let arg_list,alerr=self_.saveTypes(pargs.items);
 if alerr!=Error.none { builder::deinit(pargs); builder::deinit(children); return 0,alerr; }
 var lh_source:u32=0;
 var use_materialized=false;
 var base_idx:i64=0;
 var path_start:i64=0;
 var path_len:i64=0;
 if lkind==0 {
  lh_source=words[cursor]; cursor+=1;
  use_materialized=lh_source<checked.projections.len && checked.projections[lh_source]==check::handle_materialized_tag;
 } else {
  base_idx=words[cursor] as i64;
  path_len=words[cursor+1] as i64;
  path_start=cursor+2;
  cursor+=2+path_len*3;
 }
 let op_n=words[cursor] as i64; cursor+=1;
 for oi in 0..op_n {
  let tmpl_idx=words[cursor];
  let field_or_slot=words[cursor+1];
  cursor+=2;
  let tmpl=checked.effect_templates[tmpl_idx];
  let op_sig,serr=self_.projectType(stypes[args_ty_start+arg_n+oi],0);
  if serr!=Error.none { builder::deinit(pargs); builder::deinit(children); return 0,serr; }
  let catalog=self_.tables.operation_values.len as u32;
  self_.tables.operation_values.push(core::OperationValue{identity:tmpl.identity,arguments:arg_list,signature:op_sig, ..});
  let op_node,onerr=self_.make(site_ast,core::Node{tag:core::Tag.operation_value,ty:op_sig,a:catalog, ..});
  if onerr!=Error.none { builder::deinit(pargs); builder::deinit(children); return 0,onerr; }
  var handler_node:u32=0;
  if lkind==0 && !use_materialized {
   if family.callable {
    if self_.scratch.ast_map[field_or_slot]!=0 { self_.clearAstMapSpan(field_or_slot); }
    let h,herr=self_.expression(field_or_slot,depth+1);
    if herr!=Error.none { builder::deinit(pargs); builder::deinit(children); return 0,herr; }
    handler_node=h;
   } else {
    let fsyntax=self_.source.tree.node(field_or_slot);
    if fsyntax.b==0 {
     let h,herr=self_.resolvedReference(field_or_slot,op_sig);
     if herr!=Error.none { builder::deinit(pargs); builder::deinit(children); return 0,herr; }
     handler_node=h;
    } else {
     if self_.scratch.ast_map[fsyntax.b]!=0 { self_.clearAstMapSpan(fsyntax.b); }
     let h,herr=self_.expression(fsyntax.b,depth+1);
     if herr!=Error.none { builder::deinit(pargs); builder::deinit(children); return 0,herr; }
     handler_node=h;
    }
   }
  } else {
   var leaf_val:u32=0;
   if lkind==0 {
    let lh_binding=checked.resolved[lh_source];
    let lh_ty=self_.tables.bindings[self_.mappedBinding(lh_binding)].ty;
    let r,rerr=self_.referenceNode(site_ast,lh_binding,lh_ty);
    if rerr!=Error.none { builder::deinit(pargs); builder::deinit(children); return 0,rerr; }
    leaf_val=r;
   } else {
    var cur,rerr=self_.referenceNode(site_ast,base_bindings[base_idx],base_tys[base_idx]);
    if rerr!=Error.none { builder::deinit(pargs); builder::deinit(children); return 0,rerr; }
    for pi in 0..path_len {
     let fsym=words[path_start+pi*3];
     let fslot=words[path_start+pi*3+1];
     let rty_idx=words[path_start+pi*3+2];
     let rty,terr=self_.projectType(stypes[rty_idx],0);
     if terr!=Error.none { builder::deinit(pargs); builder::deinit(children); return 0,terr; }
     let next,perr=self_.projectNamedField(site_ast,cur,fsym,fslot,rty);
     if perr!=Error.none { builder::deinit(pargs); builder::deinit(children); return 0,perr; }
     cur=next;
    }
    leaf_val=cur;
   }
   if family.callable {
    handler_node=leaf_val;
   } else {
    let pnode,perr=self_.projectNamedField(site_ast,leaf_val,tmpl.name,oi as u32,op_sig);
    if perr!=Error.none { builder::deinit(pargs); builder::deinit(children); return 0,perr; }
    handler_node=pnode;
   }
  }
  var tok_words=WordBuffer{..};
  let e0=builder::append(tok_words,pargs.items.len as u32);
  if e0!=Error.none { builder::deinit(tok_words); builder::deinit(pargs); builder::deinit(children); return 0,e0; }
  for pa in pargs.items {
   let ea=builder::append(tok_words,pa);
   if ea!=Error.none { builder::deinit(tok_words); builder::deinit(pargs); builder::deinit(children); return 0,ea; }
  }
  let tok_span,tserr=self_.saveTypes(tok_words.items);
  builder::deinit(tok_words);
  if tserr!=Error.none { builder::deinit(pargs); builder::deinit(children); return 0,tserr; }
  let op_token,oterr=self_.addType(types::Node{tag:types::Tag.nominal,a:tmpl.identity.unit,b:tmpl.identity.decl,c:tok_span.start, ..});
  if oterr!=Error.none { builder::deinit(pargs); builder::deinit(children); return 0,oterr; }
  let fn_row=self_.tables.type_nodes[op_sig].c;
  let prov_ty,pterr=self_.addType(types::Node{tag:types::Tag.provider,a:op_token,c:fn_row, ..});
  if pterr!=Error.none { builder::deinit(pargs); builder::deinit(children); return 0,pterr; }
  let prov_node,pnerr=self_.make(site_ast,core::Node{tag:core::Tag.effect_provider,ty:prov_ty,a:op_node,b:handler_node, ..});
  if pnerr!=Error.none { builder::deinit(pargs); builder::deinit(children); return 0,pnerr; }
  let aerr=builder::append(children,prov_node);
  if aerr!=Error.none { builder::deinit(pargs); builder::deinit(children); return 0,aerr; }
 }
 builder::deinit(pargs);
 let saved,save_err=self_.save(children.items);
 builder::deinit(children);
 if save_err!=Error.none { return 0,save_err; }
 return self_.make(source,core::Node{tag:core::Tag.with_handle,ty:ty,a:inner_body,b:saved.start,c:saved.len, ..});
}
type UpdateBuffer=buffers::Buffer<core::UpdateStep>;
reusable[] var update_runs:core::UpdateStep[>..];
// The field and index steps of a path update that reaches storage, with each
// index lowered in written order. The flag is false after a diagnostic.
recursive fn comptimeFor(self_:Builder&,source:u32,syntax:ast::Node,ty:u32,depth:i64)->u32,Error {
 let range=self_.source.checked.loop_ranges[source];
 let checked_carries=self_.source.checked.loop_carries[range.start..range.start+range.len];
 let carries,carry_error=self_.lowerCarries(checked_carries);
 if carry_error!=Error.none {return 0,carry_error;}
 let body_src=self_.source.tree.extra.items[syntax.c];
 let mode=self_.source.tree.extra.items[syntax.c+1];
 var body_node:u32=0;
 var range_start:u32=0;
 var range_end:u32=0;
 if mode==4 {
  let rs,rserr=self_.expression(syntax.b,depth+1);
  if rserr!=Error.none {return 0,rserr;}
  let re,reerr=self_.expression(self_.source.tree.extra.items[syntax.c+2],depth+1);
  if reerr!=Error.none {return 0,reerr;}
  range_start=rs;
  range_end=re;
  let body,error=self_.suite(body_src,depth+1);
  if error!=Error.none {return 0,error;}
  body_node=body;
 } else if mode==2 || mode==3 {
  let field_type,error=self_.typeOf(body_src);
  if error!=Error.none {return 0,error;}
  let block_id,error=self_.reserve(body_src);
  if error!=Error.none {return 0,error;}
  let saved=self_.scratch.return_target;
  self_.scratch.return_target=block_id;
  let children,error=self_.statements(body_src,depth+1);
  self_.scratch.return_target=saved;
  if error!=Error.none {return 0,error;}
  self_.tables.nodes[block_id]=core::Node{tag:core::Tag.block_,ty:field_type,a:children.start,b:children.len, ..};
  body_node=block_id;
 }else {
  let body,error=self_.suite(body_src,depth+1);
  if error!=Error.none {return 0,error;}
  body_node=body;
 }
 var meta=core::List{..};
 if mode==4 {
  let m4,error=self_.save([carries.start,carries.len,4,range_start,range_end]);
  if error!=Error.none {return 0,error;}
  meta=m4;
 } else {
  let m3,error=self_.save([carries.start,carries.len,mode]);
  if error!=Error.none {return 0,error;}
  meta=m3;
 }
 let binder=self_.source.checked.resolved[source];
 return self_.make(source,core::Node{tag:core::Tag.comptime_for,ty:ty,a:self_.mappedBinding(binder),b:body_node,c:meta.start, ..});
}
fn copyComptimeBreakCarries(self_:Builder&,source:u32,id:u32) {
 if self_.scratch.loop_exit_indices.len==0 {return;}
 let index=self_.scratch.loop_exit_indices[source];
 if index==0 {return;}
 let exit=self_.source.checked.loop_exits[index-1];
 let versions=self_.source.checked.types.list(exit.bindings);
 let start=self_.tables.merges.len as u32;
 let range=self_.source.checked.loop_ranges[exit.loop_];
 for version,at in versions {
  let carry=self_.source.checked.loop_carries[range.start+at];
  let binding=self_.mappedBinding(version);
  self_.tables.merges.push(core::Merge{node:id,result:self_.mappedBinding(carry.iteration),then_binding:binding,else_binding:binding, ..});
 }
 self_.tables.merge_ranges[id]=List{start:start,len:versions.len as u32, ..};
}
recursive fn updateSteps(self_:Builder&,source:u32,depth:i64,selectors:UpdateBuffer&)->List,bool,Error {
 let metadata=self_.source.checked.rebindings[source];let type_path=self_.source.checked.types.list(self_.source.checked.access_types[source]);let source_path=self_.source.checked.types.list(metadata.path);
 let access_nodes=self_.source.checked.types.list(self_.source.checked.access_nodes[source]);if access_nodes.len!=source_path.len {let error=self_.diagnostic(core::Code.unresolved_binding,source);return List{..},false,error;}
 for index in 0..source_path.len {let catalog=source_path[index];let access_id=access_nodes[index];let access=self_.source.tree.node(access_id);let owner_type,error=self_.projectType(type_path[index],0);if error!=Error.none {return List{..},false,error;}let result_type,error=self_.projectType(type_path[index+1],0);if error!=Error.none {return List{..},false,error;}var step=core::UpdateStep{source_type:owner_type,result_type:result_type, ..};if access.tag==ast::tag_index_access && catalog==0 {let value,error=self_.expression(access.b,depth+1);if error!=Error.none {return List{..},false,error;}step.kind=core::UpdateKind.index;step.index=value;}else if access.tag==ast::tag_comptime_project {step.kind=core::UpdateKind.comptime_field;step.projection=self_.mappedBinding(self_.source.checked.resolved[access_id]);}else if access.tag==ast::tag_field_access && catalog!=0 {let projection,error=self_.projectionIndex(catalog,owner_type,result_type);if error!=Error.none {return List{..},false,error;}step.kind=core::UpdateKind.field;step.projection=projection;}else {let error=self_.diagnostic(core::Code.unresolved_binding,access_id);return List{..},false,error;}let error=selectors.push(step,update_runs);if error!=Error.none {return List{..},false,error;}}
 if selectors.items.len>0xffffffff-self_.tables.update_steps.len {return List{..},false,Error.core_limit;}let range=List{start:self_.tables.update_steps.len as u32,len:selectors.items.len as u32, ..};self_.tables.update_steps.append(selectors.items);return range,true,Error.none;
}
recursive fn rebindPath(self_:Builder&,source:u32,syntax:ast::Node,binding:u32,depth:i64,path:WordBuffer&,selectors:UpdateBuffer&)->u32,Error {let metadata=self_.source.checked.rebindings[source];let type_path=self_.source.checked.types.list(self_.source.checked.access_types[source]);let source_path=self_.source.checked.types.list(metadata.path);if type_path.len!=source_path.len+1 {let error=self_.diagnostic(core::Code.unresolved_binding,source);return 0,error;}let root_type,error=self_.projectType(type_path[0],0);if error!=Error.none {return 0,error;}let root,error=self_.referenceNode(source,metadata.root,root_type);if error!=Error.none {return 0,error;}var mixed=false;for catalog in source_path {if catalog==0 {mixed=true;break;}}var selector_range=List{..};if mixed {let steps,stored,error=updateSteps(self_,source,depth,selectors);if error!=Error.none || !stored {return 0,error;}selector_range=steps;}else {for index in 0..source_path.len {let owner,error=self_.projectType(type_path[index],0);if error!=Error.none {return 0,error;}let result,error=self_.projectType(type_path[index+1],0);if error!=Error.none {return 0,error;}let projection,error=self_.projectionIndex(source_path[index],owner,result);if error!=Error.none {return 0,error;}let error=builder::append(path,projection);if error!=Error.none {return 0,error;}}}let range,error=self_.save(path.items);if error!=Error.none {return 0,error;}let value,error=self_.expression(syntax.b,depth+1);if error!=Error.none {return 0,error;}let index=self_.tables.updates.len as u32;self_.tables.updates.push(core::UpdateInfo{root:root,path:range,value:value,self_binding:self_.mappedBinding(metadata.self_binding),selectors:selector_range, ..});let ty,error=self_.projectType(self_.source.checked.bindings[binding].ty,0);if error!=Error.none {return 0,error;}let updated,error=self_.make(source,core::Node{tag:core::Tag.update,ty:ty,a:index, ..});if error!=Error.none {return 0,error;}var rebind_c:u32=1;if source<self_.source.checked.projection_resolved.len && self_.source.checked.projection_resolved[source]!=0 {rebind_c=2+self_.source.checked.projection_resolved[source];}return self_.make(source,core::Node{tag:core::Tag.bind,ty:types::unit,a:self_.mappedBinding(binding),b:updated,c:rebind_c, ..});}
recursive fn ifLetStatement(self_:Builder&,source:u32,syntax:ast::Node,depth:i64)->u32,Error {let input,error=self_.expression(syntax.b,depth+1);if error!=Error.none {return 0,error;}let input_range,error=self_.save([input]);if error!=Error.none {return 0,error;}let pattern,error=self_.patternNode(syntax.a,depth+1);if error!=Error.none {return 0,error;}let success_row,error=self_.addPatternRow([pattern]);if error!=Error.none {return 0,error;}let wildcard,error=self_.addPattern(source,core::Pattern{tag:core::PatternTag.wildcard,ty:self_.tables.nodes[input].ty, ..});if error!=Error.none {return 0,error;}let fallback_row,error=self_.addPatternRow([wildcard]);if error!=Error.none {return 0,error;}let ast_suites_start=(syntax.c) as i64;let ast_suites_count=self_.source.tree.extra.items[ast_suites_start..syntax.c+2].len;let suites=ast::List{start:ast_suites_start as u32,len:ast_suites_count as u32,..};let then_body,error=self_.suite(self_.source.tree.list(suites)[0],depth+1);if error!=Error.none {return 0,error;}let else_body,error=self_.suite(self_.source.tree.list(suites)[1],depth+1);if error!=Error.none {return 0,error;}let arm_start=self_.tables.match_arms.len as u32;self_.tables.match_arms.append([core::MatchArm{rows:List{start:success_row,len:1, ..},body:then_body,span:self_.source.tree.span(source), ..},core::MatchArm{rows:List{start:fallback_row,len:1, ..},body:else_body,span:self_.source.tree.span(source), ..}]);let index=self_.tables.matches.len as u32;self_.tables.matches.push(core::MatchInfo{inputs:input_range,arms:List{start:arm_start,len:2, ..},statement:true, ..});let id,error=self_.make(source,core::Node{tag:core::Tag.match_,ty:types::unit,a:index, ..});if error!=Error.none {return 0,error;}let error=self_.copyMerges(source,id);return id,error;}
fn statementArm(self_:const Builder&,source:u32)->bool {return self_.scratch.statement_arms.len!=0 && self_.scratch.statement_arms[source]!=0;}
fn carryingCase(self_:const Builder&,source:u32)->bool {if self_.hasCaseMerges(source) {return true;}let syntax=self_.source.tree.node(source);let ast_walk_15_source=ast::List{start:syntax.b,len:syntax.c, ..};let ast_walk_15_count=self_.source.tree.list(ast_walk_15_source).len;for ast_walk_15_index in 0..ast_walk_15_count {let arm=self_.source.tree.list(ast_walk_15_source)[ast_walk_15_index];if self_.statementArm(self_.source.tree.extra.items[self_.source.tree.node(arm).c+1]) {return true;}}return false;}
recursive fn caseStatement(self_:Builder&,source:u32,depth:i64)->u32,Error {let syntax=self_.source.tree.node(source);let ast_source_inputs_start=(syntax.a) as i64;let ast_source_inputs_count=self_.source.tree.extra.items[ast_source_inputs_start..syntax.a+2].len;let source_inputs=ast::List{start:ast_source_inputs_start as u32,len:ast_source_inputs_count as u32,..};var inputs=WordBuffer{..};let ast_walk_16_source=ast::List{start:self_.source.tree.list(source_inputs)[0],len:self_.source.tree.list(source_inputs)[1], ..};let ast_walk_16_count=self_.source.tree.list(ast_walk_16_source).len;for ast_walk_16_index in 0..ast_walk_16_count {let input=self_.source.tree.list(ast_walk_16_source)[ast_walk_16_index];let value,error=self_.expression(input,depth+1);if error!=Error.none {builder::deinit(inputs);return 0,error;}let error=builder::append(inputs,value);if error!=Error.none {builder::deinit(inputs);return 0,error;}}let id,error=self_.caseLevel(source,self_.source.tree.list(ast::List{start:syntax.b,len:syntax.c, ..}),0,inputs.items,depth+1);builder::deinit(inputs);if error!=Error.none {return 0,error;}self_.scratch.ast_map[source]=id;return id,Error.none;}
recursive fn caseLevel(self_:Builder&,source:u32,arms:const u32[:],level:i64,inputs:const u32[:],depth:i64)->u32,Error {if depth>=1024 {let error=self_.diagnostic(core::Code.complexity,source);return 0,error;}let input_range,error=self_.save(inputs);if error!=Error.none {return 0,error;}let tested,error=self_.caseArm(arms[level],depth+1);if error!=Error.none {return 0,error;}var fallback=core::MatchArm{..};if arms.len-level==2 {let value,error=self_.caseArm(arms[level+1],depth+1);if error!=Error.none {return 0,error;}fallback=value;}else {var binders=WordBuffer{..};var references=WordBuffer{..};let value,error=caseFallback(self_,source,arms,level,inputs,depth,binders,references);builder::deinit(references);builder::deinit(binders);if error!=Error.none {return 0,error;}fallback=value;}let arm_start=self_.tables.match_arms.len as u32;self_.tables.match_arms.append([tested,fallback]);let index=self_.tables.matches.len as u32;self_.tables.matches.push(core::MatchInfo{inputs:input_range,arms:List{start:arm_start,len:2, ..},statement:true, ..});var site=arms[level];if level==0 {site=source;}let id,error=self_.make(site,core::Node{tag:core::Tag.match_,ty:types::unit,a:index, ..});if error!=Error.none {return 0,error;}let error=self_.copyMerges(arms[level],id);return id,error;}
recursive fn caseFallback(self_:Builder&,source:u32,arms:const u32[:],level:i64,inputs:const u32[:],depth:i64,binders:WordBuffer&,references:WordBuffer&)->core::MatchArm,Error {if arms.len-level==1 {for input in inputs {let wildcard,error=self_.addPattern(source,core::Pattern{tag:core::PatternTag.wildcard,ty:self_.tables.nodes[input].ty, ..});if error!=Error.none {return core::MatchArm{..},error;}let error=builder::append(binders,wildcard);if error!=Error.none {return core::MatchArm{..},error;}}let row,error=self_.addPatternRow(binders.items);return core::MatchArm{rows:List{start:row,len:1, ..},body:0,span:self_.source.tree.span(source), ..},error;}let next=arms[level+1];for input in inputs {let ty=self_.tables.nodes[input].ty;if self_.tables.bindings.len==0xffffffff {return core::MatchArm{..},Error.core_limit;}let binding=self_.tables.bindings.len as u32;self_.tables.bindings.push(core::Binding{kind:iface::Kind.local,ty:ty,scheme:types::Scheme{root:ty, ..},target:core::BindingRef{binding:0, ..},span:self_.source.tree.span(next), ..});let pattern,error=self_.addPattern(next,core::Pattern{tag:core::PatternTag.bind,ty:ty,a:self_.mappedBinding(binding), ..});if error!=Error.none {return core::MatchArm{..},error;}let error=builder::append(binders,pattern);if error!=Error.none {return core::MatchArm{..},error;}let reference,error=self_.referenceNode(next,binding,ty);if error!=Error.none {return core::MatchArm{..},error;}let error=builder::append(references,reference);if error!=Error.none {return core::MatchArm{..},error;}}let row,error=self_.addPatternRow(binders.items);if error!=Error.none {return core::MatchArm{..},error;}let rest,error=self_.caseLevel(source,arms,level+1,references.items,depth+1);if error!=Error.none {return core::MatchArm{..},error;}let children,error=self_.save([rest]);if error!=Error.none {return core::MatchArm{..},error;}let body,error=self_.make(next,core::Node{tag:core::Tag.suite,ty:types::unit,a:children.start,b:children.len, ..});return core::MatchArm{rows:List{start:row,len:1, ..},body:body,span:self_.source.tree.span(next), ..},error;}
recursive fn caseArm(self_:Builder&,source:u32,depth:i64)->core::MatchArm,Error {var patterns=WordBuffer{..};var children=WordBuffer{..};let value,error=caseArmValue(self_,source,depth,patterns,children);builder::deinit(children);builder::deinit(patterns);return value,error;}
recursive fn caseArmValue(self_:Builder&,source:u32,depth:i64,patterns:WordBuffer&,children:WordBuffer&)->core::MatchArm,Error {let syntax=self_.source.tree.node(source);let row_start=self_.tables.pattern_rows.len as u32;let ast_walk_17_source=ast::List{start:syntax.a,len:syntax.b, ..};let ast_walk_17_count=self_.source.tree.list(ast_walk_17_source).len;for ast_walk_17_index in 0..ast_walk_17_count {let row_source=self_.source.tree.list(ast_walk_17_source)[ast_walk_17_index];patterns.clear();let ast_walk_18_source=row_source;let ast_walk_18_count=self_.source.tree.children(ast_walk_18_source).len;for ast_walk_18_index in 0..ast_walk_18_count {let pattern_source=self_.source.tree.children(ast_walk_18_source)[ast_walk_18_index];let pattern,error=self_.patternNode(pattern_source,depth+1);if error!=Error.none {return core::MatchArm{..},error;}let error=builder::append(patterns,pattern);if error!=Error.none {return core::MatchArm{..},error;}}let row,error=self_.addPatternRow(patterns.items);if error!=Error.none {return core::MatchArm{..},error;}}let rows=List{start:row_start,len:(self_.tables.pattern_rows.len-row_start) as u32, ..};let ast_details_start=(syntax.c) as i64;let ast_details_count=self_.source.tree.extra.items[ast_details_start..syntax.c+2].len;let details=ast::List{start:ast_details_start as u32,len:ast_details_count as u32,..};let guard_,error=self_.expression(self_.source.tree.list(details)[0],depth+1);if error!=Error.none {return core::MatchArm{..},error;}if self_.statementArm(self_.source.tree.list(details)[1]) {let ast_walk_19_source=self_.source.tree.list(details)[1];let ast_walk_19_count=self_.source.tree.children(ast_walk_19_source).len;for ast_walk_19_index in 0..ast_walk_19_count {let child=self_.source.tree.children(ast_walk_19_source)[ast_walk_19_index];let syntax=self_.source.tree.node(child);var value:u32=0;var error=Error.none;if syntax.tag==ast::tag_return_stmt {if syntax.a==0 {continue;}value,error=self_.expression(syntax.a,depth+1);}else {value,error=self_.statement(child,depth+1);}if error!=Error.none {return core::MatchArm{..},error;}let error=builder::append(children,value);if error!=Error.none {return core::MatchArm{..},error;}}}else {let value,error=self_.expression(self_.source.tree.list(details)[1],depth+1);if error!=Error.none {return core::MatchArm{..},error;}let error=builder::append(children,value);if error!=Error.none {return core::MatchArm{..},error;}}let range,error=self_.save(children.items);if error!=Error.none {return core::MatchArm{..},error;}let body,error=self_.make(self_.source.tree.list(details)[1],core::Node{tag:core::Tag.suite,ty:types::unit,a:range.start,b:range.len, ..});if error!=Error.none {return core::MatchArm{..},error;}if self_.statementArm(self_.source.tree.list(details)[1]) {self_.scratch.ast_map[self_.source.tree.list(details)[1]]=body;}return core::MatchArm{rows:rows,guard_:guard_,body:body,span:self_.source.tree.span(source), ..},Error.none;}
fn copyMerges(self_:Builder&,source:u32,id:u32)->Error {let start=self_.tables.merges.len as u32;var index:u32=0xffffffff;if self_.scratch.merge_heads.len!=0 {index=self_.scratch.merge_heads[source];}while index!=0xffffffff {let merge=self_.source.checked.merges[index];self_.tables.merges.push(core::Merge{node:id,result:self_.mappedBinding(merge.result),then_binding:self_.mappedBinding(merge.then_binding),else_binding:self_.mappedBinding(merge.else_binding), ..});index=self_.scratch.merge_next[index];}self_.tables.merge_ranges[id]=List{start:start,len:(self_.tables.merges.len-start) as u32, ..};return Error.none;}

fn lowerBinding(self_:Builder&,index:u32)->core::Binding,Error {let value=self_.source.checked.bindings[index];var has_explicit=value.summary.has_explicit;for requirement in self_.source.checked.obligations[value.scheme.obligations.start..value.scheme.obligations.start+value.scheme.obligations.len] {has_explicit=has_explicit || requirement.explicit || (requirement.kind==types::ObligationKind.callee_use && self_.source.checked.bindings[requirement.identity.decl].summary.has_explicit);}var capability_parameters=squid_check_capability_flow::Parameters{..};if value.kind==iface::Kind.global || value.kind==iface::Kind.external {capability_parameters=value.capability_parameters;}let ty,error=self_.projectType(value.ty,0);if error!=Error.none {return default<core::Binding>(),error;}let scheme,error=self_.projectScheme(value.scheme,value.kind==iface::Kind.local);if error!=Error.none {return default<core::Binding>(),error;}let public_variables,error=self_.projectPublic(value.summary.public_variables,false);if error!=Error.none {return default<core::Binding>(),error;}let public_rows,error=self_.projectPublic(value.summary.public_rows,true);if error!=Error.none {return default<core::Binding>(),error;}var target=core::BindingRef{binding:0, ..};if index!=0 {target=self_.target(index);}var result=core::Binding{capability_parameters:capability_parameters,private:value.private,kind:value.kind,ty:ty,scheme:scheme,public_variables:public_variables,public_rows:public_rows,has_explicit:has_explicit,target:target,span:self_.source.tree.span(value.declaration), ..};if value.kind==iface::Kind.parameter && value.scheme.root==0 && value.scheme.variables.len==0 && value.scheme.row_variables.len==0 && value.scheme.closed_rows.len==0 && value.scheme.obligations.len==0 {result.scheme.root=result.ty;}return result,Error.none;}
fn allBindings(self_:Builder&)->Error {
 for _,index in self_.source.checked.bindings {
  let value,error=self_.lowerBinding(index as u32);
  if error!=Error.none {return error;}
  self_.tables.bindings.push(value);
 }
 return Error.none;
}
fn projectedTypeList(self_:Builder&,source:types::List)->types::List,Error {var values=WordBuffer{..};for id in self_.source.checked.types.list(source) {let value,error=self_.projectType(id,0);if error!=Error.none {builder::deinit(values);return types::List{..},error;}let error=builder::append(values,value);if error!=Error.none {builder::deinit(values);return types::List{..},error;}}let result,error=self_.saveTypes(values.items);builder::deinit(values);return result,error;}
fn projectedRows(self_:Builder&,source:types::List)->types::List,Error {var values=WordBuffer{..};for id in self_.source.checked.types.list(source) {let value,error=self_.projectRow(id,0);if error!=Error.none {builder::deinit(values);return types::List{..},error;}let error=builder::append(values,value);if error!=Error.none {builder::deinit(values);return types::List{..},error;}}let result,error=self_.saveTypes(values.items);builder::deinit(values);return result,error;}
fn projectedRowVariables(self_:Builder&,source:types::List)->types::List,Error {var values=WordBuffer{..};for id in self_.source.checked.types.list(source) {let value,error=self_.projectRowVariable(id);if error!=Error.none {builder::deinit(values);return types::List{..},error;}let error=builder::append(values,value);if error!=Error.none {builder::deinit(values);return types::List{..},error;}}let result,error=self_.saveTypes(values.items);builder::deinit(values);return result,error;}
fn catalogPredicate(self_:Builder&,value:types::Obligation,explicit:bool)->Error {let ty,error=self_.projectType(value.ty,0);if error!=Error.none {return error;}let result,error=self_.projectType(value.result,0);if error!=Error.none {return error;}let other,error=self_.projectType(value.other,0);if error!=Error.none {return error;}let signature,error=self_.projectType(value.signature,0);if error!=Error.none {return error;}self_.tables.obligations.push(core::Obligation{ty:ty,kind:value.kind,span:self_.source.checked.diagnosticSpan(self_.source.tree,value.source),name:value.name,result:result,other:other,signature:signature,operator:value.operator,identity:value.identity,explicit:explicit,qualification_span:value.qualification_span,qualification_unit:value.qualification_unit, ..});return Error.none;}
fn projectConstructorScheme(self_:Builder&,constructor:check::Constructor)->types::Scheme,Error {
    if !constructor.deferred_result {return self_.projectScheme(constructor.scheme,false);}
    let argument,error=self_.projectType(constructor.scheme.root,0);
    if error!=Error.none {return types::Scheme{..},error;}
    let identity=self_.source.checked.nominals[constructor.nominal].identity;
    var result:u32=0;
    let known .= maps::get(self_.scratch.nullary_nominals,identity);
    if known {result=known;}else {
        let span,error=self_.saveTypes([0 as u32]);
        if error!=Error.none {return types::Scheme{..},error;}
        let value,error=self_.addType(types::Node{tag:types::Tag.nominal,a:identity.unit,b:identity.decl,c:span.start,..});
        if error!=Error.none {return types::Scheme{..},error;}
        result=value;
    }
    if constructor.payload!=0 {
        let root,error=self_.addType(types::Node{tag:types::Tag.function,a:argument,b:result,..});
        if error!=Error.none {return types::Scheme{..},error;}
        result=root;
    }
    return types::Scheme{root:result,..},Error.none;
}
fn allCatalogs(self_:Builder&,declared_signatures_only:bool)->Error {for metadata in self_.source.checked.nominals {let constructors,error=self_.save(self_.source.checked.types.list(metadata.constructors));if error!=Error.none {return error;}let display,derr=self_.nominalDiagnosticNames(metadata);if derr!=Error.none {return derr;}var parameters=types::List{..};if !declared_signatures_only || metadata.identity.unit==self_.source.checked.unit {let params_out,error=self_.projectedTypeList(metadata.parameters);if error!=Error.none {return error;}parameters=params_out;}let variables,error=self_.projectedTypeList(metadata.variables);if error!=Error.none {return error;}self_.tables.nominals.push(core::Nominal{affine:metadata.affine,has_usage:metadata.has_usage,closed_storage:metadata.closed_storage,private:metadata.private,is_opaque:metadata.is_opaque,storage:metadata.storage,diagnostic_name:display.name,diagnostic_origin:display.origin,identity:metadata.identity,parameters:parameters,variables:variables,constructors:constructors,packed_width:metadata.packed_width, ..});}for metadata in self_.source.checked.effect_templates {if metadata.identity.decl==0 || metadata.family==0 {continue;}let family=self_.source.checked.effect_families[metadata.family];if family.name==0 || (!family.callable && metadata.name==0) {continue;}let origin,error=self_.source.diagnostic_origins.name(metadata.identity.unit,self_.source.checked.unit);if error==Error.out_of_memory {return error;}if error!=Error.none {continue;}var bytes=NameBuffer{..};let failure=operationDiagnosticName(self_,metadata,family,origin,bytes);bytes.deinit(name_runs);if failure!=Error.none {return failure;}}
 for contract in self_.source.checked.contracts {if contract.members.len==0 || (declared_signatures_only && contract.identity.unit!=self_.source.checked.unit) {continue;}let start=self_.tables.contract_members.len as u32;for old in self_.source.checked.contract_members[contract.members.start..contract.members.start+contract.members.len] {var member=old;let root,error=self_.projectType(old.root,0);if error!=Error.none {return error;}member.root=root;self_.tables.contract_members.push(member);}let predicate_start=self_.tables.obligations.len as u32;for value in self_.source.checked.contract_predicates[contract.predicates.start..contract.predicates.start+contract.predicates.len] {let error=catalogPredicate(self_,value,value.explicit);if error!=Error.none {return error;}}let parameters,error=self_.projectedTypeList(contract.parameters);if error!=Error.none {return error;}let variables,error=self_.projectedTypeList(contract.variables);if error!=Error.none {return error;}let row_variables,error=self_.projectedRowVariables(contract.row_variables);if error!=Error.none {return error;}let names,error=self_.saveTypes(self_.source.checked.types.list(contract.row_parameter_names));if error!=Error.none {return error;}let rows,error=self_.projectedRows(contract.row_parameters);if error!=Error.none {return error;}self_.tables.contracts.push(core::Contract{private:contract.private,identity:contract.identity,name:contract.name,parameters:parameters,variables:variables,row_variables:row_variables,predicates:types::List{start:predicate_start,len:contract.predicates.len, ..},members:types::List{start:start,len:contract.members.len, ..},requires_implementation:contract.requires_implementation,row_parameter_names:names,row_parameters:rows, ..});}
 // Execution looks up constructor signatures in the defining module. Local
 // payload IDs still describe field layout to ownership checking and lowering.
 for metadata in self_.source.checked.constructors {
  var scheme=types::Scheme{};
  if !declared_signatures_only || metadata.identity.unit==self_.source.checked.unit {
   let projected,error=self_.projectConstructorScheme(metadata);
   if error!=Error.none {return error;}
   scheme=projected;
  }
  let payload,error=self_.projectType(metadata.payload,0);
  if error!=Error.none {return error;}
  if metadata.name!=0 && (!declared_signatures_only || metadata.identity.unit==self_.source.checked.unit) {let nerr=self_.saveFieldName(metadata.name);if nerr!=Error.none {return nerr;}}
  self_.tables.constructors.push(core::Constructor{identity:metadata.identity,nominal:metadata.nominal,tag:metadata.tag,scheme:scheme,payload:payload,name:metadata.name,..});
 }
 for metadata in self_.source.checked.associated {
  if declared_signatures_only && metadata.binding==0 && metadata.target.unit!=0 {continue;}
  let target=if metadata.binding==0 && metadata.target.unit!=0 {core::BindingRef{unit:metadata.target.unit,binding:metadata.target.binding,..}} else {self_.target(metadata.binding)};
  let error=self_.saveFieldName(metadata.member);if error!=Error.none {return error;}
  self_.tables.associated.push(core::Associated{identity:metadata.identity,member:metadata.member,operator:metadata.operator,target:target, ..});
 }
 return self_.implementationCatalog(declared_signatures_only);}
type NameBuffer=buffers::Buffer<u8>;
reusable[] var name_runs:u8[>..];
fn operationDiagnosticName(self_:Builder&,metadata:check::EffectTemplate,family:check::EffectFamily,origin:const u8[:],bytes:NameBuffer&)->Error {let error=buffers::append(bytes,self_.source.names.get(family.name),name_runs);if error!=Error.none {return error;}if !family.callable {let error=bytes.push('.' as u8,name_runs);if error!=Error.none {return error;}let error=buffers::append(bytes,self_.source.names.get(metadata.name),name_runs);if error!=Error.none {return error;}}let name,error=self_.saveName(bytes.items);if error!=Error.none {return error;}let diagnostic_origin,error=self_.saveName(origin);if error!=Error.none {return error;}let variables,error=self_.projectedTypeList(family.variables);if error!=Error.none {return error;}let parameters,error=self_.projectedTypeList(family.parameters);if error!=Error.none {return error;}let parameter,error=self_.projectType(metadata.parameter,0);if error!=Error.none {return error;}let result,error=self_.projectType(metadata.result,0);if error!=Error.none {return error;}let siblings=self_.source.checked.types.list(family.operations);let family_first=if siblings.len==0 {metadata.identity.decl} else {self_.source.checked.effect_templates[siblings[0]].identity.decl};self_.tables.operation_names.push(core::OperationName{identity:metadata.identity,family_first:family_first,family_len:max(siblings.len,1) as u32,diagnostic_name:name,diagnostic_origin:diagnostic_origin,variables:variables,parameters:parameters,parameter:parameter,result:result, ..});return Error.none;}
fn implementationCatalog(self_:Builder&,declared_signatures_only:bool)->Error {for old in self_.source.checked.implementations {if declared_signatures_only && old.identity.unit!=self_.source.checked.unit {continue;}var declaration=old;declaration.declaration=0;let head,error=self_.projectedTypeList(old.head);if error!=Error.none {return error;}declaration.head=head;let variables,error=self_.projectedTypeList(old.variables);if error!=Error.none {return error;}declaration.variables=variables;let names,error=self_.saveTypes(self_.source.checked.types.list(old.parameter_names));if error!=Error.none {return error;}declaration.parameter_names=names;let rows,error=self_.projectedRowVariables(old.row_variables);if error!=Error.none {return error;}declaration.row_variables=rows;let names,error=self_.saveTypes(self_.source.checked.types.list(old.row_parameter_names));if error!=Error.none {return error;}declaration.row_parameter_names=names;let rows,error=self_.projectedRows(old.row_parameters);if error!=Error.none {return error;}declaration.row_parameters=rows;let members=self_.tables.implementation_members.len as u32;for before in self_.source.checked.implementation_members[old.members.start..old.members.start+old.members.len] {var member=before;let sferr=self_.saveFieldName(before.name);if sferr!=Error.none {return sferr;}let root,error=self_.projectType(before.root,0);if error!=Error.none {return error;}member.root=root;self_.tables.implementation_members.push(member);}declaration.members=types::List{start:members,len:old.members.len, ..};let predicates=self_.tables.obligations.len as u32;for old_predicate in self_.source.checked.implementation_predicates[old.predicates.start..old.predicates.start+old.predicates.len] {let error=catalogPredicate(self_,old_predicate,true);if error!=Error.none {return error;}}declaration.predicates=types::List{start:predicates,len:old.predicates.len, ..};self_.tables.implementations.push(declaration);}for old in self_.source.checked.member_templates {var template=old;let sferr=self_.saveFieldName(old.name);if sferr!=Error.none {return sferr;}let arguments,error=self_.projectedTypeList(old.arguments);if error!=Error.none {return error;}template.arguments=arguments;self_.tables.member_templates.push(template);}return Error.none;}
fn memberTemplateBody(self_:Builder&,template_index:u32)->Error {var arguments=WordBuffer{..};let result=memberTemplateBodyValue(self_,template_index,arguments);builder::deinit(arguments);return result;}
fn memberTemplateBodyValue(self_:Builder&,template_index:u32,arguments:WordBuffer&)->Error {self_.scratch.body_lowerings+=1;let template=self_.tables.member_templates[template_index];let source=self_.source.checked.bindings[template.binding].declaration;let span=self_.source.tree.span(source);let body_id=self_.tables.bodies.len as u32;let start=self_.tables.parameters.len as u32;var root=self_.tables.bindings[template.binding].ty;while self_.tables.type_nodes[root].tag==types::Tag.function {let arrow=self_.tables.type_nodes[root];let parameter=self_.tables.bindings.len as u32;self_.tables.bindings.push(core::Binding{kind:iface::Kind.parameter,ty:arrow.a,scheme:types::Scheme{root:arrow.a, ..},target:core::BindingRef{unit:self_.source.checked.unit,binding:parameter, ..},span:span, ..});self_.tables.parameters.push(core::Parameter{binding:parameter,ty:arrow.a,span:span, ..});let reference=self_.tables.references.len as u32;self_.tables.references.push(core::BindingRef{unit:self_.source.checked.unit,binding:parameter, ..});let value,error=self_.make(source,core::Node{tag:core::Tag.reference,ty:arrow.a,a:reference, ..});if error!=Error.none {return error;}let error=builder::append(arguments,value);if error!=Error.none {return error;}let row=self_.tables.effect_rows[arrow.c];let pure_arrow=row.tail==effects::Tail.closed && row.labels.len==0;root=arrow.b;if !pure_arrow {break;}if arguments.items.len>=256 {return Error.core_limit;}}let list,error=self_.save(arguments.items);if error!=Error.none {return error;}let body,error=self_.make(source,core::Node{tag:core::Tag.contract_method,ty:root,a:template_index,b:list.start,c:list.len, ..});if error!=Error.none {return error;}self_.tables.bodies.push(core::Body{binding:template.binding,root:body,parameters:List{start:start,len:list.len, ..},scheme:self_.tables.bindings[template.binding].scheme,span:span,is_function:true, ..});self_.tables.bindings[template.binding].body_id=body_id;return Error.none;}
fn saveName(self_:Builder&,text:const u8[:])->core::Name,Error {if self_.tables.name_bytes.len>0xffffffff || text.len>0xffffffff-self_.tables.name_bytes.len {return core::Name{..},Error.core_limit;}let result=core::Name{start:self_.tables.name_bytes.len as u32,len:text.len as u32, ..};self_.tables.name_bytes.append(text);return result,Error.none;}
struct DiagnosticNames {name:core::Name=core::Name{..},origin:core::Name=core::Name{..}}
// The function that ends a loop over a stream. The parser writes its name.
fn stopWith(self_:const Builder&)->core::BindingRef {
 let name,used=self_.source.names.lookup("stop_with$prelude");
 if !used {return core::BindingRef{..};}
 for binding,index in self_.source.checked.bindings {
  if binding.name==name && binding.external.present {return self_.target(index as! u32);}
 }
 return core::BindingRef{..};
}
fn nominalDiagnosticNames(self_:Builder&,nominal:check::Nominal)->DiagnosticNames,Error {if nominal.name==0 || nominal.identity.decl==0 {return DiagnosticNames{..},Error.none;}let owner,error=self_.source.diagnostic_origins.name(nominal.identity.unit,self_.source.checked.unit);if error==Error.out_of_memory {return DiagnosticNames{..},error;}if error!=Error.none {return DiagnosticNames{..},Error.none;}let name,error=self_.saveName(self_.source.names.get(nominal.name));if error!=Error.none {return DiagnosticNames{..},error;}let origin,error=self_.saveName(owner);return DiagnosticNames{name:name,origin:origin, ..},error;}
fn memberAlias(self_:Builder&,source:u32,owner:u32,root:u32)->opt::Option<u32>,Error {let node=self_.tables.nodes[root];if node.tag!=core::Tag.reference || self_.tables.type_nodes[node.ty].tag!=types::Tag.function {return opt::none<u32>(),Error.none;}let principal=self_.tables.bindings[owner].scheme;if principal.variables.len==0 && self_.tables.type_nodes[principal.root].tag!=types::Tag.forall {return opt::none<u32>(),Error.none;}let reference=self_.tables.references[node.a];var found=false;var contract=Identity{..};for candidate in self_.tables.member_templates {if self_.target(candidate.binding)==reference {contract=candidate.contract;found=true;break;}}if !found {return opt::none<u32>(),Error.none;}var required=false;for goal in self_.tables.obligations[principal.obligations.start..principal.obligations.start+principal.obligations.len] {if goal.kind==types::ObligationKind.contract && goal.identity==contract {required=true;}}if !required && self_.tables.type_nodes[principal.root].tag!=types::Tag.forall {return opt::none<u32>(),Error.none;}let arrow=self_.tables.type_nodes[node.ty];let parameter=self_.tables.bindings.len as u32;let span=self_.source.tree.span(source);self_.tables.bindings.push(core::Binding{kind:iface::Kind.parameter,ty:arrow.a,scheme:types::Scheme{root:arrow.a, ..},target:core::BindingRef{unit:self_.source.checked.unit,binding:parameter, ..},span:span, ..});self_.tables.parameters.push(core::Parameter{binding:parameter,ty:arrow.a,span:span, ..});let operand=self_.tables.references.len as u32;self_.tables.references.push(core::BindingRef{unit:self_.source.checked.unit,binding:parameter, ..});let argument,error=self_.make(source,core::Node{tag:core::Tag.reference,ty:arrow.a,a:operand, ..});if error!=Error.none {return opt::none<u32>(),error;}let call=self_.tables.calls.len as u32;self_.tables.calls.push(core::CallInfo{target:reference,callee_type:node.ty, ..});let values,error=self_.save([argument]);if error!=Error.none {return opt::none<u32>(),error;}let value,error=self_.make(source,core::Node{tag:core::Tag.call,ty:arrow.b,a:call,b:values.start,c:values.len, ..});return opt::some(value),error;}

reusable[] var certificate_runs:types::List[>..];
fn allBodies(self_:Builder&,skip_root:const bool[:]=default<const bool[:]>())->Error {let certificates=certificate_runs.alloc_slice(self_.source.checked.bindings.len);for &range in certificates {range=types::List{..};}let error=allBodiesValue(self_,certificates,skip_root);certificate_runs.free_slice(certificates);return error;}
fn allBodiesValue(self_:Builder&,certificates:types::List[:],skip_root:const bool[:])->Error {if self_.source.checked.body_closed_rows.len>0xffffffff-self_.tables.type_extra.len {return Error.core_limit;}for decision in self_.source.checked.body_closed_rows {if decision.owner>=certificates.len {return Error.core_limit;}certificates[decision.owner].len+=1;}var certificate_start=self_.tables.type_extra.len as u32;for &range in certificates {range.start=certificate_start;certificate_start+=range.len;}for decision in self_.source.checked.body_closed_rows {self_.tables.type_extra.push(0);}for decision in self_.source.checked.body_closed_rows {let range .= certificates[decision.owner];let value,error=self_.projectRowVariable(decision.variable);if error!=Error.none {return error;}self_.tables.type_extra[range.start]=value;range.start+=1;}for &range in certificates {range.start-=range.len;}
 var edited:bool[>..<]=[];
 if skip_root.len!=0 {
  edited.resize(self_.source.tree.nodes.len,false);
  for root,index in self_.source.tree.roots.items {edited[root]=!skip_root[index];}
 }
 for value,index in self_.source.checked.bindings {if index==0 || value.kind!=iface::Kind.global || (edited.len!=0 && !edited[value.declaration]) {continue;}var template=opt::none<u32>();for candidate,ordinal in self_.tables.member_templates {if candidate.binding==index {template=opt::some(ordinal as u32);break;}}if template.present {let error=self_.memberTemplateBody(template.value);if error!=Error.none {return error;}continue;}let dtag=self_.source.tree.node(value.declaration).tag;
if dtag==ast::tag_entry_kernel_decl && !value.named_function {
 let decl=self_.source.tree.entry_kernel_decl(value.declaration);
 self_.scratch.body_lowerings+=1;
 let body_id=self_.tables.bodies.len as u32;
 let kname,nerr=self_.saveName(self_.source.names.get(decl.name));if nerr!=Error.none {return nerr;}
 let handle_ty=self_.tables.bindings[index].ty;
 let hnode=self_.tables.type_nodes[handle_ty];
 var ctx_ty:u32=0;var item_ty:u32=0;var out_ty:u32=0;
 if hnode.tag==types::Tag.nominal {
  let argc=self_.tables.type_extra[hnode.c];
  if argc>=3 {
   ctx_ty=self_.tables.type_extra[hnode.c+1];
   item_ty=self_.tables.type_extra[hnode.c+2];
   out_ty=self_.tables.type_extra[hnode.c+3];
  } else if argc==1 {
   let pack=self_.tables.type_nodes[self_.tables.type_extra[hnode.c+1]];
   if pack.tag==types::Tag.product && pack.b==3 {
    ctx_ty=self_.tables.type_extra[pack.a];
    item_ty=self_.tables.type_extra[pack.a+1];
    out_ty=self_.tables.type_extra[pack.a+2];
   }
  }
 }
 var prep_target=core::BindingRef{binding:0, ..};
 var run_target=core::BindingRef{binding:0, ..};
 var prep_ty:u32=0;
 if decl.stateless {
  let fn_b=self_.source.checked.resolved[decl.first];
  if fn_b!=0 {run_target=self_.target(fn_b);}
 }else {
  let prep_b=self_.source.checked.resolved[decl.first];
  let run_b=self_.source.checked.resolved[decl.second];
  if prep_b!=0 {prep_target=self_.target(prep_b);}
  if run_b!=0 {run_target=self_.target(run_b);}
  if decl.first<self_.source.checked.expr_types.len && self_.source.checked.expr_types[decl.first]!=0 {
   let pfn,perr=self_.projectType(self_.source.checked.expr_types[decl.first],0);if perr!=Error.none {return perr;}
   let parrow,cerr=self_.callableType(pfn);if cerr!=Error.none {return cerr;}
   if parrow.tag==types::Tag.function {prep_ty=parrow.b;}
  }
 }
 let kernel_idx=self_.tables.kernels.len as u32;
 self_.tables.kernels.push(core::KernelDecl{name:kname,binding:index as u32,has_context:!decl.stateless,prepare_target:prep_target,run_target:run_target,ctx_type:ctx_ty,prepared_type:prep_ty,item_type:item_ty,out_type:out_ty,span:self_.source.tree.span(value.declaration), ..});
 let root,rerr=self_.make(value.declaration,core::Node{tag:core::Tag.flat_op,ty:handle_ty,a:kernel_idx,b:0,c:core::flat_op_kernel_handle, ..});
 if rerr!=Error.none {return rerr;}
 self_.tables.bodies.push(core::Body{binding:index as u32,root:root,parameters:List{..},scheme:self_.tables.bindings[index].scheme,closed_rows:certificates[index],span:self_.source.tree.span(value.declaration),declaration_name:kname,export_name:core::Name{..},exported:false,runtime:false,is_function:false,is_kernel:false, ..});
 self_.tables.bindings[index].body_id=body_id;
 self_.tables.source_names.push(core::RuntimeName{binding:index as u32,point:decl.name_point, ..});
 continue;
}
if dtag==ast::tag_entry_process_decl {
 let decl=self_.source.tree.entry_process_decl(value.declaration);
 self_.scratch.body_lowerings+=1;
 let body_id=self_.tables.bodies.len as u32;
 let pname,nerr=self_.saveName(self_.source.names.get(decl.name));if nerr!=Error.none {return nerr;}
 let handle_ty=self_.tables.bindings[index].ty;
 let hnode=self_.tables.type_nodes[handle_ty];
 var cfg_ty:u32=0;var cmd_ty:u32=0;var reply_ty:u32=0;
 if hnode.tag==types::Tag.nominal {
  let argc=self_.tables.type_extra[hnode.c];
  if argc>=3 {
   cfg_ty=self_.tables.type_extra[hnode.c+1];
   cmd_ty=self_.tables.type_extra[hnode.c+2];
   reply_ty=self_.tables.type_extra[hnode.c+3];
  } else if argc==1 {
   let pack=self_.tables.type_nodes[self_.tables.type_extra[hnode.c+1]];
   if pack.tag==types::Tag.product && pack.b==3 {
    cfg_ty=self_.tables.type_extra[pack.a];
    cmd_ty=self_.tables.type_extra[pack.a+1];
    reply_ty=self_.tables.type_extra[pack.a+2];
   }
  }
 }
 var init_target=core::BindingRef{binding:0, ..};
 var step_target=core::BindingRef{binding:0, ..};
 var state_ty:u32=0;
 let init_b=self_.source.checked.resolved[decl.init];
 let step_b=self_.source.checked.resolved[decl.step];
 if init_b!=0 {init_target=self_.target(init_b);}
 if step_b!=0 {step_target=self_.target(step_b);}
 if decl.init<self_.source.checked.expr_types.len && self_.source.checked.expr_types[decl.init]!=0 {
  let ifn,ierr=self_.projectType(self_.source.checked.expr_types[decl.init],0);if ierr!=Error.none {return ierr;}
  let iarrow,cerr=self_.callableType(ifn);if cerr!=Error.none {return cerr;}
  if iarrow.tag==types::Tag.function {state_ty=iarrow.b;}
 }
 let proc_idx=self_.tables.processes.len as u32;
 self_.tables.processes.push(core::ProcessDecl{name:pname,binding:index as u32,init_target:init_target,step_target:step_target,config_type:cfg_ty,state_type:state_ty,cmd_type:cmd_ty,reply_type:reply_ty,span:self_.source.tree.span(value.declaration), ..});
 let root,rerr=self_.make(value.declaration,core::Node{tag:core::Tag.flat_op,ty:handle_ty,a:proc_idx,b:0,c:core::flat_op_process_handle, ..});
 if rerr!=Error.none {return rerr;}
 self_.tables.bodies.push(core::Body{binding:index as u32,root:root,parameters:List{..},scheme:self_.tables.bindings[index].scheme,closed_rows:certificates[index],span:self_.source.tree.span(value.declaration),declaration_name:pname,export_name:core::Name{..},exported:false,runtime:false,is_function:false,is_kernel:false, ..});
 self_.tables.bindings[index].body_id=body_id;
 self_.tables.source_names.push(core::RuntimeName{binding:index as u32,point:decl.name_point, ..});
 continue;
}
let is_field_decl=dtag==ast::tag_field;var decl_body:u32=0;var decl_attrs=ast::List{..};var decl_exported=false;var decl_runtime=false;var decl_is_kernel=false;var decl_name_sym=value.name;var decl_name_point=self_.source.tree.span(value.declaration).start;if is_field_decl {decl_body=self_.source.tree.node(value.declaration).b;}else if dtag==ast::tag_entry_kernel_decl {let decl=self_.source.tree.entry_kernel_decl(value.declaration);decl_body=decl.first;decl_attrs=decl.attributes;decl_is_kernel=true;decl_name_sym=decl.name;decl_name_point=decl.name_point;}else {let declaration=self_.source.tree.value_decl(value.declaration);decl_body=declaration.body;decl_attrs=declaration.attributes;decl_exported=declaration.exported;decl_runtime=declaration.runtime;}self_.scratch.body_lowerings+=1;let body_id=self_.tables.bodies.len as u32;let start=self_.tables.parameters.len as u32;var source=self_.unwrap(decl_body);let introduction=source;let has_tag_attrs=ast::hasNonHintAttributes(self_.source.tree,self_.source.names,decl_attrs);var function=!has_tag_attrs && source!=0 && self_.source.tree.node(source).tag==ast::tag_lambda;var innermost_lambda:u32=0;while !has_tag_attrs && source!=0 && self_.source.tree.node(source).tag==ast::tag_lambda {let boundary=self_.source.checked.types.node(self_.source.checked.types.head(self_.source.checked.expr_types[source],0)).tag;if self_.tables.parameters.len!=start && (boundary==types::Tag.usage || boundary==types::Tag.forall) {break;}let lambda=self_.source.tree.node(source);innermost_lambda=source;let ty,error=self_.typeOf(lambda.a);if error!=Error.none {return error;}self_.tables.parameters.push(core::Parameter{binding:self_.mappedBinding(self_.source.checked.resolved[lambda.a]),ty:ty,span:self_.source.tree.span(lambda.a),inferred:self_.source.tree.parameter(lambda.a).annotation==0 && !self_.source.tree.parameter(lambda.a).is_unit, ..});source=self_.unwrap(lambda.b);}var function_block:u32=0;if function && wordContains(self_.source.checked.function_exit_lambdas,innermost_lambda) {let reserved,error=self_.reserve(source);if error!=Error.none {return error;}function_block=reserved;}let previous_function=self_.scratch.function_target;let prev_non_do=self_.scratch.non_do_block;self_.scratch.function_target=function_block;self_.scratch.non_do_block=source;self_.scratch.body_non_scalar=false;var body:u32=0;if source!=0 {let lowered_body,error=self_.taggedExpression(self_.source.tree.list(decl_attrs),source,0);self_.scratch.function_target=previous_function;self_.scratch.non_do_block=prev_non_do;if error!=Error.none {return error;}body=lowered_body;}else {self_.scratch.function_target=previous_function;self_.scratch.non_do_block=prev_non_do;let field_name=self_.source.tree.node(value.declaration).a;var target_binding:u32=0;for b,bi in self_.source.checked.bindings {if bi!=0 && bi!=index && b.name==field_name && (b.kind==iface::Kind.global || b.kind==iface::Kind.external) {target_binding=bi as u32;break;}}let ref_node,rerr=self_.referenceNode(value.declaration,target_binding,self_.tables.bindings[index].ty);if rerr!=Error.none {return rerr;}body=ref_node;}var root=body;if function_block!=0 {var result_type=self_.tables.bindings[index].ty;for parameter in self_.tables.parameters[start..] {let arrow,error=self_.callableType(result_type);if error!=Error.none {return error;}if arrow.tag!=types::Tag.function {return Error.core_limit;}result_type=arrow.b;}let completion,error=self_.make(source,core::Node{tag:core::Tag.return_,ty:types::never,a:root,b:function_block, ..});if error!=Error.none {return error;}let children,error=self_.save([completion]);if error!=Error.none {return error;}self_.tables.nodes[function_block]=core::Node{tag:core::Tag.block_,ty:result_type,a:children.start,b:children.len, ..};root=function_block;}if !function && !decl_runtime && !has_tag_attrs {let alias,error=self_.memberAlias(source,index as u32,root);if error!=Error.none {return error;}if alias.present {root=alias.value;function=true;}}if introduction!=0 {self_.scratch.ast_map[introduction]=root;}let bytes=self_.source.names.get(decl_name_sym);let declaration_name=core::Name{start:self_.tables.name_bytes.len as u32,len:bytes.len as u32, ..};self_.tables.name_bytes.append(bytes);var export_name=core::Name{..};if decl_exported {export_name=declaration_name;}
 var test_kind:u8=0;
 var test_name=core::Name{..};
 var test_line:u32=0;
 let meta=self_.source.tree.testMeta(value.declaration);
 if meta.present {
  let display_name=self_.source.names.get(meta.value.display_name);
  test_name=core::Name{start:self_.tables.name_bytes.len as u32,len:display_name.len as u32,..};
  self_.tables.name_bytes.append(display_name);
  test_kind=if meta.value.is_trap {2 as u8} else {1 as u8};
  test_line=meta.value.line;
 }
 let lowered=core::Body{binding:index as u32,root:root,parameters:List{start:start,len:(self_.tables.parameters.len-start) as u32, ..},scheme:self_.tables.bindings[index].scheme,closed_rows:certificates[index],span:self_.source.tree.span(value.declaration),declaration_name:declaration_name,export_name:export_name,exported:decl_exported,runtime:decl_runtime,is_function:function,is_kernel:decl_is_kernel,scalar_only:!self_.scratch.body_non_scalar,test_kind:test_kind,test_name:test_name,test_line:test_line, ..};
 if edited.len!=0 {
  let prior_id=self_.tables.bindings[index].body_id;
  let prior=self_.tables.bodies[prior_id];
  if prior.is_function!=lowered.is_function || prior.parameters.len!=lowered.parameters.len {return Error.invalid_artifact;}
  var replacement=lowered;
  replacement.declaration_name=prior.declaration_name;
  replacement.export_name=prior.export_name;
  replacement.test_name=prior.test_name;
  self_.tables.bodies[prior_id]=replacement;
  self_.tables.bindings[index].span=lowered.span;
  continue;
 }
 self_.tables.bodies.push(lowered);self_.tables.bindings[index].body_id=body_id;let value_point,has_value_point=self_.source.tree.value_name_point(value.declaration);var point=decl_name_point;if has_value_point {point=value_point;}self_.tables.source_names.push(core::RuntimeName{binding:index as u32,point:point, ..});if decl_runtime {let runtime_point,has_runtime_point=self_.source.tree.runtime_name_point(value.declaration);point=self_.source.tree.span(value.declaration).start;if has_runtime_point {point=runtime_point;}self_.tables.runtime_names.push(core::RuntimeName{binding:index as u32,point:point, ..});}}return Error.none;}

struct FieldNameOrder {items:core::FieldName[:]}
fn lessThan(self_:FieldNameOrder,left:i64,right:i64)->bool {return self_.items[left].symbol<self_.items[right].symbol;}
fn swap(self_:FieldNameOrder,left:i64,right:i64) {let value=self_.items[left];self_.items[left]=self_.items[right];self_.items[right]=value;}
fn finish(self_:Tables&,owner:payload::Owner&,body_lowerings:i64,effect_variable_count:u32)->Module,Error {
 var result=default<Module>();result.body_lowerings=body_lowerings;result.owner_id=squid_native::fresh_owner_id();result.types.owner_id=squid_native::fresh_owner_id();
 squid_check_source_sort::sortContext(0,self_.field_names.len,FieldNameOrder{items:self_.field_names[..], ..});
 let field_names,error=payload::copy<core::FieldName>(owner,self_.field_names[..]);if error!=Error.none {return default<Module>(),error;}result.field_names=field_names;
 let tag_calls,error=payload::copy<core::Id>(owner,self_.tag_calls[..]);if error!=Error.none {return default<Module>(),error;}result.tag_calls=tag_calls;
 let nodes,error=payload::copy<core::Node>(owner,self_.nodes[..]);if error!=Error.none {return default<Module>(),error;}result.nodes=nodes;
 let spans,error=payload::copy<core::Span>(owner,self_.spans[..]);if error!=Error.none {return default<Module>(),error;}result.spans=spans;
 let extra,error=payload::copy<core::Id>(owner,self_.extra[..]);if error!=Error.none {return default<Module>(),error;}result.extra=extra;
 let type_nodes,error=payload::copy<types::Node>(owner,self_.type_nodes[..]);if error!=Error.none {return default<Module>(),error;}result.types.nodes=type_nodes;
 let type_extra,error=payload::copy<types::Id>(owner,self_.type_extra[..]);if error!=Error.none {return default<Module>(),error;}result.types.extra=type_extra;
 let effect_rows,error=payload::copy<effects::Row>(owner,self_.effect_rows[..]);if error!=Error.none {return default<Module>(),error;}result.types.effects.rows=effect_rows;
 let effect_labels,error=payload::copy<effects::Label>(owner,self_.effect_labels[..]);if error!=Error.none {return default<Module>(),error;}result.types.effects.labels=effect_labels;
 let effect_operations,error=payload::copy<types::Operation>(owner,self_.effect_operations[..]);if error!=Error.none {return default<Module>(),error;}result.types.operations=effect_operations;
 let bindings,error=payload::copy<core::Binding>(owner,self_.bindings[..]);if error!=Error.none {return default<Module>(),error;}result.bindings=bindings;
 let bodies,error=payload::copy<core::Body>(owner,self_.bodies[..]);if error!=Error.none {return default<Module>(),error;}result.bodies=bodies;
 let parameters,error=payload::copy<core::Parameter>(owner,self_.parameters[..]);if error!=Error.none {return default<Module>(),error;}result.parameters=parameters;
 let runtime_names,error=payload::copy<core::RuntimeName>(owner,self_.runtime_names[..]);if error!=Error.none {return default<Module>(),error;}result.runtime_names=runtime_names;
 let source_names,error=payload::copy<core::RuntimeName>(owner,self_.source_names[..]);if error!=Error.none {return default<Module>(),error;}result.source_names=source_names;
 let erased_declaration_references,error=payload::copy<core::ErasedDeclarationReference>(owner,self_.erased_declaration_references[..]);if error!=Error.none {return default<Module>(),error;}result.erased_declaration_references=erased_declaration_references;
 let references,error=payload::copy<core::BindingRef>(owner,self_.references[..]);if error!=Error.none {return default<Module>(),error;}result.references=references;
 let calls,error=payload::copy<core::CallInfo>(owner,self_.calls[..]);if error!=Error.none {return default<Module>(),error;}result.calls=calls;
 let merges,error=payload::copy<core::Merge>(owner,self_.merges[..]);if error!=Error.none {return default<Module>(),error;}result.merges=merges;
 if self_.merges.len!=0 {let merge_ranges,error=payload::copy<core::List>(owner,self_.merge_ranges[..]);if error!=Error.none {return default<Module>(),error;}result.merge_ranges=merge_ranges;}
 let name_bytes,error=payload::copy<u8>(owner,self_.name_bytes[..]);if error!=Error.none {return default<Module>(),error;}result.names=name_bytes;
 let obligations,error=payload::copy<core::Obligation>(owner,self_.obligations[..]);if error!=Error.none {return default<Module>(),error;}result.obligations=obligations;
 let diagnostics,error=payload::copy<core::Diagnostic>(owner,self_.diagnostics[..]);if error!=Error.none {return default<Module>(),error;}result.diagnostics=diagnostics;
 let nominals,error=payload::copy<core::Nominal>(owner,self_.nominals[..]);if error!=Error.none {return default<Module>(),error;}result.nominals=nominals;
 let operation_names,error=payload::copy<core::OperationName>(owner,self_.operation_names[..]);if error!=Error.none {return default<Module>(),error;}result.operation_names=operation_names;
 let constructors,error=payload::copy<core::Constructor>(owner,self_.constructors[..]);if error!=Error.none {return default<Module>(),error;}result.constructors=constructors;
 let projections,error=payload::copy<core::Projection>(owner,self_.projections[..]);if error!=Error.none {return default<Module>(),error;}result.projections=projections;
 let projection_variants,error=payload::copy<core::ProjectionVariant>(owner,self_.projection_variants[..]);if error!=Error.none {return default<Module>(),error;}result.projection_variants=projection_variants;
 let patterns,error=payload::copy<core::Pattern>(owner,self_.patterns[..]);if error!=Error.none {return default<Module>(),error;}result.patterns=patterns;
 let pattern_rows,error=payload::copy<core::PatternRow>(owner,self_.pattern_rows[..]);if error!=Error.none {return default<Module>(),error;}result.pattern_rows=pattern_rows;
 let match_arms,error=payload::copy<core::MatchArm>(owner,self_.match_arms[..]);if error!=Error.none {return default<Module>(),error;}result.match_arms=match_arms;
 let matches,error=payload::copy<core::MatchInfo>(owner,self_.matches[..]);if error!=Error.none {return default<Module>(),error;}result.matches=matches;
 let updates,error=payload::copy<core::UpdateInfo>(owner,self_.updates[..]);if error!=Error.none {return default<Module>(),error;}result.updates=updates;
 let update_steps,error=payload::copy<core::UpdateStep>(owner,self_.update_steps[..]);if error!=Error.none {return default<Module>(),error;}result.update_steps=update_steps;
 let closures,error=payload::copy<core::ClosureInfo>(owner,self_.closures[..]);if error!=Error.none {return default<Module>(),error;}result.closures=closures;
 let associated,error=payload::copy<core::Associated>(owner,self_.associated[..]);if error!=Error.none {return default<Module>(),error;}result.associated=associated;
 let contracts,error=payload::copy<core::Contract>(owner,self_.contracts[..]);if error!=Error.none {return default<Module>(),error;}result.contracts=contracts;
 let contract_members,error=payload::copy<core::ContractMember>(owner,self_.contract_members[..]);if error!=Error.none {return default<Module>(),error;}result.contract_members=contract_members;
 let implementations,error=payload::copy<core::Implementation>(owner,self_.implementations[..]);if error!=Error.none {return default<Module>(),error;}result.implementations=implementations;
 let implementation_members,error=payload::copy<core::ImplementationMember>(owner,self_.implementation_members[..]);if error!=Error.none {return default<Module>(),error;}result.implementation_members=implementation_members;
 let member_templates,error=payload::copy<core::MemberTemplate>(owner,self_.member_templates[..]);if error!=Error.none {return default<Module>(),error;}result.member_templates=member_templates;
 let primitives,error=payload::copy<core::Primitive>(owner,self_.primitives[..]);if error!=Error.none {return default<Module>(),error;}result.primitives=primitives;
 let loops,error=payload::copy<core::LoopInfo>(owner,self_.loops[..]);if error!=Error.none {return default<Module>(),error;}result.loops=loops;
 let loop_carries,error=payload::copy<core::LoopCarry>(owner,self_.loop_carries[..]);if error!=Error.none {return default<Module>(),error;}result.loop_carries=loop_carries;
 let operation_values,error=payload::copy<core::OperationValue>(owner,self_.operation_values[..]);if error!=Error.none {return default<Module>(),error;}result.operation_values=operation_values;
 let handle_effects,error=payload::copy<core::HandleEffects>(owner,self_.handle_effects[..]);if error!=Error.none {return default<Module>(),error;}result.handle_effects=handle_effects;
 let dispatch_signatures,error=payload::copy<types::Id>(owner,self_.dispatch_signatures[..]);if error!=Error.none {return default<Module>(),error;}result.dispatch_signatures=dispatch_signatures;
 let type_tags,error=payload::copy<core::TypeTag>(owner,self_.type_tags[..]);if error!=Error.none {return default<Module>(),error;}result.type_tags=type_tags;
 let invariants,error=payload::copy<core::Invariant>(owner,self_.invariants[..]);if error!=Error.none {return default<Module>(),error;}result.invariants=invariants;
 let sparks,error=payload::copy<core::SparkInfo>(owner,self_.sparks[..]);if error!=Error.none {return default<Module>(),error;}result.sparks=sparks;
 let kernels,error=payload::copy<core::KernelDecl>(owner,self_.kernels[..]);if error!=Error.none {return default<Module>(),error;}result.kernels=kernels;
 let processes,error=payload::copy<core::ProcessDecl>(owner,self_.processes[..]);if error!=Error.none {return default<Module>(),error;}result.processes=processes;

 result.types.effects.variable_count=effect_variable_count;
 return result,Error.none;
}
fn deinit(self_:Builder&) {
 if self_.scratch.binding_map.len!=0 {word_runs.free_slice(self_.scratch.binding_map);}
 if self_.scratch.saved_fields.len!=0 {word_runs.free_slice(self_.scratch.saved_fields);self_.scratch.saved_fields=default<u32[:]>();}maps::deinit(self_.scratch.nullary_nominals,nullary_nominal_slots);maps::deinit(self_.scratch.effect_family_index,nullary_nominal_slots);
 builder::deinit(self_.scratch.visit_epochs);
 if self_.scratch.type_map.len!=0 {word_runs.free_slice(self_.scratch.type_map);self_.scratch.type_map=default<u32[:]>();}
 if self_.scratch.variable_map.len!=0 {word_runs.free_slice(self_.scratch.variable_map);self_.scratch.variable_map=default<u32[:]>();}
 if self_.scratch.effect_row_map.len!=0 {word_runs.free_slice(self_.scratch.effect_row_map);self_.scratch.effect_row_map=default<u32[:]>();}
 if self_.scratch.effect_variable_map.len!=0 {word_runs.free_slice(self_.scratch.effect_variable_map);self_.scratch.effect_variable_map=default<u32[:]>();}
 if self_.scratch.effect_operation_map.len!=0 {word_runs.free_slice(self_.scratch.effect_operation_map);self_.scratch.effect_operation_map=default<u32[:]>();}
 if self_.scratch.ast_map.len!=0 {word_runs.free_slice(self_.scratch.ast_map);self_.scratch.ast_map=default<u32[:]>();}
 if self_.scratch.member_origin_heads.len!=0 {word_runs.free_slice(self_.scratch.member_origin_heads);self_.scratch.member_origin_heads=default<u32[:]>();}
 if self_.scratch.member_origin_next.len!=0 {word_runs.free_slice(self_.scratch.member_origin_next);self_.scratch.member_origin_next=default<u32[:]>();}
 if self_.scratch.signature_sources.len!=0 {word_runs.free_slice(self_.scratch.signature_sources);self_.scratch.signature_sources=default<u32[:]>();}
 if self_.scratch.merge_heads.len!=0 {word_runs.free_slice(self_.scratch.merge_heads);self_.scratch.merge_heads=default<u32[:]>();}
 if self_.scratch.merge_next.len!=0 {word_runs.free_slice(self_.scratch.merge_next);self_.scratch.merge_next=default<u32[:]>();}
 if self_.scratch.loop_exit_indices.len!=0 {word_runs.free_slice(self_.scratch.loop_exit_indices);self_.scratch.loop_exit_indices=default<u32[:]>();}
 if self_.scratch.statement_arms.len!=0 {word_runs.free_slice(self_.scratch.statement_arms);self_.scratch.statement_arms=default<u32[:]>();}
 if self_.scratch.definition_epochs.len!=0 {word_runs.free_slice(self_.scratch.definition_epochs);self_.scratch.definition_epochs=default<u32[:]>();}
 if self_.scratch.reference_epochs.len!=0 {word_runs.free_slice(self_.scratch.reference_epochs);self_.scratch.reference_epochs=default<u32[:]>();}
}

fn lower(tree:const ast::Tree&,names:const squid_parse_symbols::Pool&,checked:const check::Checked&)->payload::Owned<Module>,Error {return lowerWithOrigins(tree,names,checked,check::ModuleOrigins{..});}
fn lowerWithOrigins(tree:const ast::Tree&,names:const squid_parse_symbols::Pool&,checked:const check::Checked&,diagnostic_origins:check::ModuleOrigins,declared_signatures_only:bool=false)->payload::Owned<Module>,Error {
 return lowerTables(tree,names,checked,diagnostic_origins,declared_signatures_only,null,default<const bool[:]>(),default<const SourceShift[:]>());
}
fn lowerRetainedUnitSelective(tree:const ast::Tree&,names:const squid_parse_symbols::Pool&,checked:const check::Checked&,diagnostic_origins:check::ModuleOrigins,previous:const Module&,skip_root:const bool[:],shifts:const SourceShift[:])->payload::Owned<Module>,Error {
 return lowerTables(tree,names,checked,diagnostic_origins,true,previous,skip_root,shifts);
}
root struct BuilderTablesStorage {
 tag_calls:core::Id[>..<]=[],
 nodes:core::Node[>..<]=[],
 spans:core::Span[>..<]=[],
 extra:core::Id[>..<]=[],
 type_nodes:types::Node[>..<]=[],
 type_extra:types::Id[>..<]=[],
 effect_rows:effects::Row[>..<]=[],
 effect_labels:effects::Label[>..<]=[],
 effect_operations:types::Operation[>..<]=[],
 bindings:core::Binding[>..<]=[],
 bodies:core::Body[>..<]=[],
 parameters:core::Parameter[>..<]=[],
 runtime_names:core::RuntimeName[>..<]=[],
 source_names:core::RuntimeName[>..<]=[],
 erased_declaration_references:core::ErasedDeclarationReference[>..<]=[],
 references:core::BindingRef[>..<]=[],
 calls:core::CallInfo[>..<]=[],
 merges:core::Merge[>..<]=[],
 merge_ranges:core::List[>..<]=[],
 name_bytes:u8[>..<]=[],
 obligations:core::Obligation[>..<]=[],
 diagnostics:core::Diagnostic[>..<]=[],
 nominals:core::Nominal[>..<]=[],
 operation_names:core::OperationName[>..<]=[],
 constructors:core::Constructor[>..<]=[],
 projections:core::Projection[>..<]=[],
 projection_variants:core::ProjectionVariant[>..<]=[],
 patterns:core::Pattern[>..<]=[],
 pattern_rows:core::PatternRow[>..<]=[],
 match_arms:core::MatchArm[>..<]=[],
 matches:core::MatchInfo[>..<]=[],
 updates:core::UpdateInfo[>..<]=[],
 update_steps:core::UpdateStep[>..<]=[],
 closures:core::ClosureInfo[>..<]=[],
 associated:core::Associated[>..<]=[],
 contracts:core::Contract[>..<]=[],
 contract_members:core::ContractMember[>..<]=[],
 implementations:core::Implementation[>..<]=[],
 implementation_members:core::ImplementationMember[>..<]=[],
 member_templates:core::MemberTemplate[>..<]=[],
 primitives:core::Primitive[>..<]=[],
 loops:core::LoopInfo[>..<]=[],
 loop_carries:core::LoopCarry[>..<]=[],
 operation_values:core::OperationValue[>..<]=[],
 handle_effects:core::HandleEffects[>..<]=[],
 dispatch_signatures:types::Id[>..<]=[],
 type_tags:core::TypeTag[>..<]=[],
 invariants:core::Invariant[>..<]=[],
 sparks:core::SparkInfo[>..<]=[],
 kernels:core::KernelDecl[>..<]=[],
 processes:core::ProcessDecl[>..<]=[],
 dep_declarations:squid_reuse_declaration_dependencies::Recipe[>..<]=[],
 dep_references:core::BindingRef[>..<]=[],
 dep_members:core::DependencyMember[>..<]=[],
}
var reusable_builder_tables:BuilderTablesStorage=BuilderTablesStorage{..};
var builder_tables_in_use:bool=false;
fn resetBuilderTables(s:BuilderTablesStorage&) {
 s.tag_calls.clear();
 s.nodes.clear();
 s.spans.clear();
 s.extra.clear();
 s.type_nodes.clear();
 s.type_extra.clear();
 s.effect_rows.clear();
 s.effect_labels.clear();
 s.effect_operations.clear();
 s.bindings.clear();
 s.bodies.clear();
 s.parameters.clear();
 s.runtime_names.clear();
 s.source_names.clear();
 s.erased_declaration_references.clear();
 s.references.clear();
 s.calls.clear();
 s.merges.clear();
 s.merge_ranges.clear();
 s.name_bytes.clear();
 s.obligations.clear();
 s.diagnostics.clear();
 s.nominals.clear();
 s.operation_names.clear();
 s.constructors.clear();
 s.projections.clear();
 s.projection_variants.clear();
 s.patterns.clear();
 s.pattern_rows.clear();
 s.match_arms.clear();
 s.matches.clear();
 s.updates.clear();
 s.update_steps.clear();
 s.closures.clear();
 s.associated.clear();
 s.contracts.clear();
 s.contract_members.clear();
 s.implementations.clear();
 s.implementation_members.clear();
 s.member_templates.clear();
 s.primitives.clear();
 s.loops.clear();
 s.loop_carries.clear();
 s.operation_values.clear();
 s.handle_effects.clear();
 s.dispatch_signatures.clear();
 s.type_tags.clear();
 s.invariants.clear();
 s.sparks.clear();
 s.kernels.clear();
 s.processes.clear();
 s.dep_declarations.clear();
 s.dep_references.clear();
 s.dep_members.clear();
}
fn lowerTables(tree:const ast::Tree&,names:const squid_parse_symbols::Pool&,checked:const check::Checked&,diagnostic_origins:check::ModuleOrigins,declared_signatures_only:bool,previous:const Module?,skip_root:const bool[:],shifts:const SourceShift[:])->payload::Owned<Module>,Error {
 if !builder_tables_in_use {
  builder_tables_in_use=true;
  let owned,err=lowerTablesWithStorage(reusable_builder_tables,tree,names,checked,diagnostic_origins,declared_signatures_only,previous,skip_root,shifts);
  resetBuilderTables(reusable_builder_tables);
  builder_tables_in_use=false;
  return owned,err;
 }
 var local_storage=BuilderTablesStorage{..};
 return lowerTablesWithStorage(local_storage,tree,names,checked,diagnostic_origins,declared_signatures_only,previous,skip_root,shifts);
}
fn lowerTablesWithStorage(s:BuilderTablesStorage&,tree:const ast::Tree&,names:const squid_parse_symbols::Pool&,checked:const check::Checked&,diagnostic_origins:check::ModuleOrigins,declared_signatures_only:bool,previous:const Module?,skip_root:const bool[:],shifts:const SourceShift[:])->payload::Owned<Module>,Error {
 var table_field_names:core::FieldName[>..]=[];
 var builder=Builder{source:Source{tree:tree,names:names,checked:checked,diagnostic_origins:diagnostic_origins, ..},tables:Tables{field_names:table_field_names,tag_calls:s.tag_calls,nodes:s.nodes,spans:s.spans,extra:s.extra,type_nodes:s.type_nodes,type_extra:s.type_extra,effect_rows:s.effect_rows,effect_labels:s.effect_labels,effect_operations:s.effect_operations,bindings:s.bindings,bodies:s.bodies,parameters:s.parameters,runtime_names:s.runtime_names,source_names:s.source_names,erased_declaration_references:s.erased_declaration_references,references:s.references,calls:s.calls,merges:s.merges,merge_ranges:s.merge_ranges,name_bytes:s.name_bytes,obligations:s.obligations,diagnostics:s.diagnostics,nominals:s.nominals,operation_names:s.operation_names,constructors:s.constructors,projections:s.projections,projection_variants:s.projection_variants,patterns:s.patterns,pattern_rows:s.pattern_rows,match_arms:s.match_arms,matches:s.matches,updates:s.updates,update_steps:s.update_steps,closures:s.closures,associated:s.associated,contracts:s.contracts,contract_members:s.contract_members,implementations:s.implementations,implementation_members:s.implementation_members,member_templates:s.member_templates,primitives:s.primitives,loops:s.loops,loop_carries:s.loop_carries,operation_values:s.operation_values,handle_effects:s.handle_effects,dispatch_signatures:s.dispatch_signatures,type_tags:s.type_tags,invariants:s.invariants,sparks:s.sparks,kernels:s.kernels,processes:s.processes, ..},scratch:Scratch{..}, ..};

 let initialized,error=payload::init();if error!=Error.none {return default<payload::Owned<Module>>(),error;}var owner=initialized;
 var module=default<Module>();
 var failure=Error.none;
 let retained .= previous;
 if retained {module,failure=builder.splice(owner,retained,skip_root,shifts);}
 else {module,failure=lowerOwned(builder,owner,s.dep_declarations,s.dep_references,s.dep_members,declared_signatures_only);}
 builder.deinit();if failure!=Error.none {owner.deinit();return default<payload::Owned<Module>>(),failure;}return payload::Owned<Module>{value:module,owner:owner, ..},Error.none;
}
fn findRecordFieldSlot(self_:const Builder&,rec:types::Node,sym:u32)->u32 {
 for slot in 0..rec.b {
  if self_.tables.type_extra[rec.a+slot*2]==sym { return slot; }
 }
 return 0xffffffff;
}
fn resolveLoweredInvariantTerm(self_: const Builder&, rec: types::Node, term: ast::InvariantTerm) -> bool, u32, u32, bool {
 if term.field == 0 { return true, 0xffffffff, term.const_val, false; }
 let slot = self_.findRecordFieldSlot(rec, term.field);
 if slot != 0xffffffff { return true, slot, 0, term.is_len; }
 if term.node_id != 0 && (term.node_id as i64) < self_.source.checked.expr_types.len {
  let ety = self_.source.checked.expr_types[term.node_id];
  if ety != 0 {
   let single = storage::intDomainSingleton(self_.source.checked.types, self_.source.checked.types.head(ety, 0));
   if single.present && single.value <= 0xffffffff {
    return true, 0xffffffff, single.value as u32, false;
   }
  }
 }
 return false, 0xffffffff, 0, false;
}
fn lowerInvariantAttr(self_:Builder&,nominal_ordinal:i64,ctor_tag:u32,attr_id:ast::Id) {
 let nom=self_.tables.nominals[nominal_ordinal];
 if ctor_tag>=nom.constructors.len { return; }
 let ctor_id=self_.tables.extra[nom.constructors.start+ctor_tag];
 let payload_ty=self_.tables.constructors[ctor_id].payload;
 if payload_ty==0 { return; }
 let rec=self_.tables.type_nodes[payload_ty];
 if rec.tag!=types::Tag.record { return; }
 let payload_expr=self_.source.tree.node(attr_id).a;
 if payload_expr==0 || self_.source.tree.node(payload_expr).tag!=ast::tag_apply { return; }
 let arg_expr=self_.source.tree.node(payload_expr).b;
 var atoms:ast::ParsedInvariant[32]=[ast::ParsedInvariant{};32];
 var atom_len:i64=0;
 let fields=self_.tables.type_extra[rec.a..rec.a+rec.b*2];
 if !ast::collectInvariantAtoms(self_.source.tree,self_.source.names,arg_expr,atoms[..],atom_len,0,fields) { return; }
 for i in 0..atom_len {
  let atom=atoms[i];
  let lok, lhs_slot, lhs_const, lhs_is_len = self_.resolveLoweredInvariantTerm(rec, atom.lhs);
  if !lok { continue; }
  let r1ok, r1_slot, r1_const, r1_is_len = self_.resolveLoweredInvariantTerm(rec, atom.rhs1);
  if !r1ok { continue; }
  var r2_slot: u32 = 0xffffffff;
  var r2_const: u32 = 0;
  var r2_is_len = false;
  if atom.rhs_op != 0 || atom.cmp_op == ast::inv_range {
   let r2ok, s2, c2, l2 = self_.resolveLoweredInvariantTerm(rec, atom.rhs2);
   if !r2ok { continue; }
   r2_slot = s2;
   r2_const = c2;
   r2_is_len = l2;
  }
  self_.tables.invariants.push(core::Invariant{
   nominal_index:nominal_ordinal as u32,
   ctor_tag:ctor_tag,
   lhs_slot:lhs_slot,
   lhs_const:lhs_const,
   rhs1_slot:r1_slot,
   rhs1_const:r1_const,
   rhs2_slot:r2_slot,
   rhs2_const:r2_const,
   rhs2_shift:atom.rhs2_shift,
   cmp_op:atom.cmp_op,
   rhs_op:atom.rhs_op,
   lhs_is_len:lhs_is_len,
   rhs1_is_len:r1_is_len,
   rhs2_is_len:r2_is_len,
  });
 }
}
fn allTypeTags(self_:Builder&)->Error {
 for ordinal in 1..self_.source.checked.nominals.len {
  let nominal=self_.source.checked.nominals[ordinal];
  if nominal.identity.unit!=self_.source.checked.unit { continue; }
  let dnode=self_.source.tree.node(nominal.declaration);
  if dnode.tag!=ast::tag_data_decl { continue; }
  let meta=ast::List{dnode.c,4, ..};
  let attr_list=ast::List{self_.source.tree.list(meta)[2],self_.source.tree.list(meta)[3], ..};
  let attr_count=self_.source.tree.list(attr_list).len;
  let ccount=self_.source.tree.children(dnode.b).len;
  for ai in 0..attr_count {
   let attr_id=self_.source.tree.list(attr_list)[ai];
   if ast::isPackedAttr(self_.source.tree,self_.source.names,attr_id) || ast::isDeriveAttr(self_.source.tree,self_.source.names,attr_id) { continue; }
   if ast::isInvariantAttr(self_.source.tree,self_.source.names,attr_id) {
    for ci in 0..ccount { self_.lowerInvariantAttr(ordinal,ci as u32,attr_id); }
    continue;
   }
   let expr_id=self_.source.tree.node(attr_id).a;
   if expr_id==0 || expr_id>=self_.source.checked.expr_types.len || self_.source.checked.expr_types[expr_id]==0 { continue; }
   let val_node,verr=self_.expression(expr_id,0);
   if verr!=Error.none { return verr; }
   self_.tables.type_tags.push(core::TypeTag{nominal:nominal.identity,constructor_tag:0xffffffff,field_name:0,has_default:false,value:val_node,ty:self_.tables.nodes[val_node].ty, ..});
  }
  for ci in 0..ccount {
   let cid=self_.source.tree.children(dnode.b)[ci];
   let cnode=self_.source.tree.node(cid);
   if cnode.c!=0 {
    let clist=ast::List{self_.source.tree.extra.items[cnode.c-1],self_.source.tree.extra.items[cnode.c], ..};
    let calen=self_.source.tree.list(clist).len;
    for ai in 0..calen {
     let attr_id=self_.source.tree.list(clist)[ai];
     if ast::isInvariantAttr(self_.source.tree,self_.source.names,attr_id) {
      self_.lowerInvariantAttr(ordinal,ci as u32,attr_id);
      continue;
     }
     let expr_id=self_.source.tree.node(attr_id).a;
     if expr_id==0 || expr_id>=self_.source.checked.expr_types.len || self_.source.checked.expr_types[expr_id]==0 { continue; }
     let val_node,verr=self_.expression(expr_id,0);
     if verr!=Error.none { return verr; }
     self_.tables.type_tags.push(core::TypeTag{nominal:nominal.identity,constructor_tag:ci as u32,field_name:0,has_default:false,value:val_node,ty:self_.tables.nodes[val_node].ty, ..});
    }
   }
   if cnode.b!=0 && self_.source.tree.node(cnode.b).tag==ast::tag_type_record {
    let fcount=self_.source.tree.children(cnode.b).len;
    for fi in 0..fcount {
     let fid=self_.source.tree.children(cnode.b)[fi];
     let fnode=self_.source.tree.node(fid);
     if fnode.c==0 { continue; }
     let sferr=self_.saveFieldName(fnode.a);
     if sferr!=Error.none { return sferr; }
     let flist=ast::List{self_.source.tree.extra.items[fnode.c-1],self_.source.tree.extra.items[fnode.c], ..};
     let falen=self_.source.tree.list(flist).len;
     for ai in 0..falen {
      let attr_id=self_.source.tree.list(flist)[ai];
      let expr_id=self_.source.tree.node(attr_id).a;
      if expr_id==0 || expr_id>=self_.source.checked.expr_types.len || self_.source.checked.expr_types[expr_id]==0 { continue; }
      let val_node,verr=self_.expression(expr_id,0);
      if verr!=Error.none { return verr; }
      self_.tables.type_tags.push(core::TypeTag{nominal:nominal.identity,constructor_tag:ci as u32,field_name:fnode.a,has_default:false,value:val_node,ty:self_.tables.nodes[val_node].ty, ..});
     }
     let def_expr=self_.source.tree.extra.items[fnode.c+1];
     if def_expr!=0 && def_expr<self_.source.checked.expr_types.len && self_.source.checked.expr_types[def_expr]!=0 {
      let val_node,verr=self_.expression(def_expr,0);
      if verr!=Error.none { return verr; }
      self_.tables.type_tags.push(core::TypeTag{nominal:nominal.identity,constructor_tag:ci as u32,field_name:fnode.a,has_default:true,value:val_node,ty:self_.tables.nodes[val_node].ty, ..});
     }
    }
   }
  }
 }
 return Error.none;
}
fn lowerOwned(builder:Builder&,owner:payload::Owner&,declarations:squid_reuse_declaration_dependencies::Recipe[>..<]&,references:core::BindingRef[>..<]&,members:core::DependencyMember[>..<]&,declared_signatures_only:bool)->Module,Error {let error=builder.initialize();
if error!=Error.none {return default<Module>(),error;
}if builder.source.checked.diagnostics.len!=0 {let error=builder.diagnostic(core::Code.unchecked,0);
if error!=Error.none {return default<Module>(),error;
}}else {let error=builder.allBindings();
if error!=Error.none {return default<Module>(),error;
}let error=builder.allCatalogs(declared_signatures_only);
if error!=Error.none {return default<Module>(),error;
}let error=builder.allBodies();
if error!=Error.none {return default<Module>(),error;
}let error=builder.allTypeTags();
if error!=Error.none {return default<Module>(),error;
}}for goal in builder.tables.obligations {let error=builder.saveFieldName(goal.name);
if error!=Error.none {return default<Module>(),error;
}}let finished,error=builder.tables.finish(owner,builder.scratch.body_lowerings,builder.scratch.effect_variable_count);
if error!=Error.none {return default<Module>(),error;
}var result=finished;
result.unit=builder.source.checked.unit;
if result.diagnostics.len==0 {var rejected:core::Diagnostic[>..<]=[];squid_check_uniqueness::check(result,rejected);if rejected.len==0 {let error=squid_check_borrowed_receivers::mark(owner,result,stopWith(builder));if error!=Error.none {return default<Module>(),error;}}if rejected.len!=0 {let diagnostics,error=payload::copy<core::Diagnostic>(owner,rejected[..]);if error!=Error.none {return default<Module>(),error;}result.diagnostics=diagnostics;}}
if !declared_signatures_only {
let error=squid_reuse_declaration_dependencies::capture(result,declarations,references,members);
if error!=Error.none {return default<Module>(),error;
}let declaration_dependencies,error=payload::copy<core::DeclarationDependencies>(owner,declarations[..]);
if error!=Error.none {return default<Module>(),error;
}let dependency_references,error=payload::copy<core::BindingRef>(owner,references[..]);
if error!=Error.none {return default<Module>(),error;
}let dependency_members,error=payload::copy<core::DependencyMember>(owner,members[..]);
if error!=Error.none {return default<Module>(),error;
}result.declaration_dependencies=declaration_dependencies;
result.dependency_references=dependency_references;
result.dependency_members=dependency_members;
}
return result,Error.none;
}

fn selectedAccessPath(self_:const Builder&,source:u32)->const u32[:] {if source<self_.source.checked.access_paths.len {return self_.source.checked.types.list(self_.source.checked.access_paths[source]);}return default<const u32[:]>();}

struct SourceShift {start:u32,offset:i64}

fn shiftedPoint(point:u32,shifts:const SourceShift[:])->u32 {
 var offset:i64=0;
 for shift in shifts {
  if shift.start>point {break;}
  offset=shift.offset;
 }
 return (point+offset) as u32;
}

fn shiftedSpan(span:ast::Span,shifts:const SourceShift[:])->ast::Span {
 if span.start==0 && span.end==0 {return span;}
 let start=shiftedPoint(span.start,shifts);
 return ast::Span{start:start,end:max(start,shiftedPoint(span.end,shifts)),..};
}

fn shiftRetainedSpans(self_:Builder&,shifts:const SourceShift[:]) {
 if shifts.len==0 {return;}
 for &span in self_.tables.spans {span=shiftedSpan(span,shifts);}
 for &item in self_.tables.bindings {item.span=shiftedSpan(item.span,shifts);}
 for &item in self_.tables.bodies {item.span=shiftedSpan(item.span,shifts);}
 for &item in self_.tables.parameters {item.span=shiftedSpan(item.span,shifts);}
 for &item in self_.tables.patterns {item.span=shiftedSpan(item.span,shifts);}
 for &item in self_.tables.match_arms {item.span=shiftedSpan(item.span,shifts);}
 for &item in self_.tables.closures {item.parameter.span=shiftedSpan(item.parameter.span,shifts);}
 for &item in self_.tables.kernels {item.span=shiftedSpan(item.span,shifts);}
 for &item in self_.tables.processes {item.span=shiftedSpan(item.span,shifts);}
 for &item in self_.tables.projections {
  if item.diagnostic_point!=0 {item.diagnostic_point=shiftedPoint(item.diagnostic_point,shifts);}
 }
 for &item in self_.tables.source_names {item.point=shiftedPoint(item.point,shifts);}
 for &item in self_.tables.runtime_names {item.point=shiftedPoint(item.point,shifts);}
 for &item in self_.tables.obligations {item.span=shiftedSpan(item.span,shifts);}
}

// The tables only grow, so the old versions of edited bodies stay behind.
// Passes that look at every node of a module, such as the count of a
// function's call sites, must not see what those versions did.
fn clearReplacedNodes(self_:Builder&,previous:const Module&,skip_root:const bool[:]) {
 for root,i in self_.source.tree.roots.items {
  if skip_root[i] {continue;}
  let body .= previous.body(self_.source.checked.resolved[root]);
  if !body {continue;}
  for span,id in previous.spans {
   if id==0 || span.end<=span.start || span.start<body.span.start || span.end>body.span.end {continue;}
   self_.tables.nodes[id]=core::Node{tag:core::Tag.constant,ty:types::unit, ..};
   self_.tables.spans[id]=core::Span{start:0,end:0, ..};
  }
 }
}

fn seedSpliceTables(self_:Builder&,previous:const Module&) {
 self_.tables.field_names.append(previous.field_names);
 self_.tables.tag_calls.append(previous.tag_calls);
 self_.tables.nodes.append(previous.nodes);
 self_.tables.spans.append(previous.spans);
 self_.tables.extra.append(previous.extra);
 self_.tables.type_nodes.append(previous.types.nodes);
 self_.tables.type_extra.append(previous.types.extra);
 self_.tables.effect_rows.append(previous.types.effects.rows);
 self_.tables.effect_labels.append(previous.types.effects.labels);
 self_.tables.effect_operations.append(previous.types.operations);
 self_.tables.bindings.append(previous.bindings);
 self_.tables.bodies.append(previous.bodies);
 self_.tables.parameters.append(previous.parameters);
 self_.tables.runtime_names.append(previous.runtime_names);
 self_.tables.source_names.append(previous.source_names);
 self_.tables.erased_declaration_references.append(previous.erased_declaration_references);
 self_.tables.references.append(previous.references);
 self_.tables.calls.append(previous.calls);
 self_.tables.merges.append(previous.merges);
 if previous.merge_ranges.len!=0 {self_.tables.merge_ranges.append(previous.merge_ranges);} else {for _ in 0..previous.nodes.len {self_.tables.merge_ranges.push(List{..});}}
 self_.tables.name_bytes.append(previous.names);
 self_.tables.obligations.append(previous.obligations);
 self_.tables.diagnostics.append(previous.diagnostics);
 self_.tables.nominals.append(previous.nominals);
 self_.tables.operation_names.append(previous.operation_names);
 self_.tables.constructors.append(previous.constructors);
 self_.tables.projections.append(previous.projections);
 self_.tables.projection_variants.append(previous.projection_variants);
 self_.tables.patterns.append(previous.patterns);
 self_.tables.pattern_rows.append(previous.pattern_rows);
 self_.tables.match_arms.append(previous.match_arms);
 self_.tables.matches.append(previous.matches);
 self_.tables.updates.append(previous.updates);
 self_.tables.update_steps.append(previous.update_steps);
 self_.tables.closures.append(previous.closures);
 self_.tables.contracts.append(previous.contracts);
 self_.tables.contract_members.append(previous.contract_members);
 self_.tables.implementations.append(previous.implementations);
 self_.tables.implementation_members.append(previous.implementation_members);
 self_.tables.member_templates.append(previous.member_templates);
 self_.tables.primitives.append(previous.primitives);
 self_.tables.loops.append(previous.loops);
 self_.tables.loop_carries.append(previous.loop_carries);
 self_.tables.operation_values.append(previous.operation_values);
 self_.tables.handle_effects.append(previous.handle_effects);
 self_.tables.dispatch_signatures.append(previous.dispatch_signatures);
 self_.tables.type_tags.append(previous.type_tags);
 self_.tables.invariants.append(previous.invariants);
 self_.tables.sparks.append(previous.sparks);
 self_.tables.kernels.append(previous.kernels);
 self_.tables.processes.append(previous.processes);
 self_.scratch.effect_variable_count=previous.types.effects.variable_count;
 for node in previous.types.nodes {
  if node.tag==types::Tag.variable {
   self_.scratch.variable_count=max(self_.scratch.variable_count,node.a+1);
  }
 }
 for name in previous.field_names {
  if (name.symbol>>5)<=self_.source.names.entries.len/32 {markFieldName(self_,name.symbol);}
 }
}

fn seedSpliceVariables(self_:Builder&,previous:const Module&,skip_root:const bool[:]) {
 let checked .= self_.source.checked;
 for root,index in self_.source.tree.roots.items {
  if skip_root[index] {continue;}
  let binding=checked.resolved[root];
  let old=previous.bindings[binding].scheme;
  let next=checked.bindings[binding].scheme;
  for prior,i in previous.types.list(old.variables) {
   let source=checked.types.head(checked.types.list(next.variables)[i],0);
   let node=checked.types.node(source);
   assert(node.tag==types::Tag.variable);
   self_.scratch.variable_map[node.a]=prior;
   self_.scratch.type_map[source]=prior;
  }
  self_.seedSpliceRows(previous.types.list(old.row_variables),checked.types.list(next.row_variables));
  self_.seedSpliceRows(previous.types.list(old.closed_rows),checked.types.list(next.closed_rows));
  let certificates=previous.types.list(previous.bodies[previous.bindings[binding].body_id].closed_rows);
  var row:i64=0;
  for record in checked.body_closed_rows {
   if record.owner!=binding {continue;}
   self_.scratch.effect_variable_map[record.variable]=certificates[row]+1;
   row++;
  }
 }
}

fn seedSpliceRows(self_:Builder&,old:const u32[:],next:const u32[:]) {
 for prior,i in old {
  if !types::rowKeyFormal(prior).present {self_.scratch.effect_variable_map[next[i]]=prior+1;}
 }
}

fn stableSpliceCatalogs(self_:const Builder&,previous:const Module&)->bool {
 let checked .= self_.source.checked;
 if checked.member_templates.len!=previous.member_templates.len ||
    checked.constructors.len!=previous.constructors.len || checked.nominals.len!=previous.nominals.len {return false;}
 var ai:i64=0;
 for member in checked.associated {
  let target=if member.binding==0 && member.target.unit!=0 {core::BindingRef{unit:member.target.unit,binding:member.target.binding,..}} else {self_.target(member.binding)};
  let is_own=target.unit==0 || target.unit==checked.unit;
  if ai<previous.associated.len {
   let prior=previous.associated[ai];
   if prior.identity==member.identity && prior.member==member.member && prior.operator==member.operator && prior.target==target {
    ai+=1;
    continue;
   }
  }
  if is_own {return false;}
 }
 if ai!=previous.associated.len {return false;}
 for template,i in checked.member_templates {
  let prior=previous.member_templates[i];
  if prior.binding!=template.binding || prior.contract!=template.contract || prior.name!=template.name ||
     prior.arguments.len!=template.arguments.len {return false;}
 }
 var ii:i64=0;
 var mi:i64=0;
 for impl in checked.implementations {
  if impl.identity.unit!=checked.unit {continue;}
  if ii>=previous.implementations.len {return false;}
  let prior=previous.implementations[ii];
  if prior.identity!=impl.identity || prior.contract!=impl.contract || prior.private!=impl.private ||
     prior.members.len!=impl.members.len || prior.predicates.len!=impl.predicates.len {return false;}
  for member in checked.implementation_members[impl.members.start..impl.members.start+impl.members.len] {
   if mi>=previous.implementation_members.len {return false;}
   let pmem=previous.implementation_members[mi];
   if pmem.name!=member.name || pmem.kind!=member.kind || pmem.target!=member.target {return false;}
   mi+=1;
  }
  ii+=1;
 }
 if ii!=previous.implementations.len || mi!=previous.implementation_members.len {return false;}
 return true;
}

// Physical effect instances can name a source node, rather than a stable
// declaration ordinal. A shifted AST could reuse that identity for a new
// instance while the prefix still contains its old definition.
fn hasPhysicalSpliceTypes(nodes:const types::Node[:],operations:const types::Operation[:],unit:u32)->bool {
 for node in nodes {
  if (node.tag==types::Tag.scoped && node.b==unit) ||
     (node.tag==types::Tag.instance_version && (node.a & 0x7fffffff)==unit) {return true;}
 }
 for operation in operations {if operation.instance.unit==unit {return true;}}
 return false;
}

fn splice(self_:Builder&,owner:payload::Owner&,previous:const Module&,skip_root:const bool[:],shifts:const SourceShift[:])->Module,Error {
 if hasPhysicalSpliceTypes(previous.types.nodes,previous.types.operations,previous.unit) {
  return default<Module>(),Error.invalid_artifact;
 }
 self_.seedSpliceTables(previous);
 self_.clearReplacedNodes(previous,skip_root);
 self_.shiftRetainedSpans(shifts);
 let error=self_.initialize(true);
 if error!=Error.none {return default<Module>(),error;}
 let error=self_.allocateEmpty(self_.scratch.binding_map,self_.source.checked.bindings.len);
 if error!=Error.none {return default<Module>(),error;}
 var externals=dictionary<core::BindingRef,u32>{};
 for value,index in previous.bindings {
  if value.kind!=iface::Kind.external {continue;}
  let prior .= externals.get(value.target);
  if !prior || (previous.bindings[prior].scheme.root==0 && value.scheme.root!=0) {
   externals.insert(value.target,index as u32);
  }
 }
 var next=previous.bindings.len as u32;
 for value,index in self_.source.checked.bindings {
  if index==0 || value.kind==iface::Kind.global {
   self_.scratch.binding_map[index]=index as u32;
  } else {
   if value.kind==iface::Kind.external {
    let target=self_.target(index as u32);
    let prior .= externals.get(target);
    if prior && (value.scheme.root==0 || previous.bindings[prior].scheme.root!=0) {
     self_.scratch.binding_map[index]=prior;
     continue;
    }
   }
   self_.scratch.binding_map[index]=next;
   next+=1;
  }
 }
 if !self_.stableSpliceCatalogs(previous) {return default<Module>(),Error.invalid_artifact;}
 self_.seedSpliceVariables(previous,skip_root);
 for _,index in self_.source.checked.bindings {
  if self_.scratch.binding_map[index]<previous.bindings.len {continue;}
  let binding,error=self_.lowerBinding(index as u32);
  if error!=Error.none {return default<Module>(),error;}
  self_.tables.bindings.push(binding);
 }
 // Populate `self_.tables.associated` as the in-order union of `previous.associated`
 // and any newly-activated imported associated methods from the edited body.
 {
  var ai:i64=0;
  for member in self_.source.checked.associated {
   let target=if member.binding==0 && member.target.unit!=0 {core::BindingRef{unit:member.target.unit,binding:member.target.binding,..}} else {self_.target(member.binding)};
   var matched=false;
   if ai<previous.associated.len {
    let prior=previous.associated[ai];
    if prior.identity==member.identity && prior.member==member.member && prior.operator==member.operator && prior.target==target {
     ai+=1;
     matched=true;
    }
   }
   if matched || !(member.binding==0 && member.target.unit!=0) {
    if !matched {
     let ferr=self_.saveFieldName(member.member);
     if ferr!=Error.none {return default<Module>(),ferr;}
    }
    self_.tables.associated.push(core::Associated{identity:member.identity,member:member.member,operator:member.operator,target:target, ..});
   }
  }
 }
 var edited:u32[>..]=[];
 var projected_types:u32[>..]=[];
 for root,i in self_.source.tree.roots.items {
  if skip_root[i] {continue;}
  let binding=self_.source.checked.resolved[root];
  let projected,error=self_.projectType(self_.source.checked.bindings[binding].ty,0);
  if error!=Error.none {return default<Module>(),error;}
  edited.push(binding);
  projected_types.push(projected);
 }
 if !squid_reuse_declaration_dependencies::independentEdits(previous,edited[..]) {return default<Module>(),Error.invalid_artifact;}
 let error=self_.allBodies(skip_root);
 if error!=Error.none {return default<Module>(),error;}
 for node in self_.tables.nodes[previous.nodes.len..] {
  if node.tag==core::Tag.fork_ {return default<Module>(),Error.invalid_artifact;}
 }
 for goal in self_.tables.obligations[previous.obligations.len..] {
  let error=self_.saveFieldName(goal.name);
  if error!=Error.none {return default<Module>(),error;}
 }
 if self_.tables.diagnostics.len!=0 || self_.tables.tag_calls.len!=previous.tag_calls.len ||
    self_.tables.sparks.len!=previous.sparks.len ||
    hasPhysicalSpliceTypes(self_.tables.type_nodes[previous.types.nodes.len..],
     self_.tables.effect_operations[previous.types.operations.len..],previous.unit) {
  return default<Module>(),Error.invalid_artifact;
 }
 var result,error=self_.tables.finish(owner,self_.scratch.body_lowerings,self_.scratch.effect_variable_count);
 if error!=Error.none {return default<Module>(),error;}
 result.unit=previous.unit;
 for binding,i in edited {
  if !core::sameCoreType(previous,previous.bindings[binding].ty,result,projected_types[i],0) {
   return default<Module>(),Error.invalid_artifact;
  }
 }
 if !squid_reuse_declaration_dependencies::independentEdits(result,edited[..]) {return default<Module>(),Error.invalid_artifact;}
 var s_decls:squid_reuse_declaration_dependencies::Recipe[>..<]=[];
 var s_refs:core::BindingRef[>..<]=[];
 var s_mems:core::DependencyMember[>..<]=[];
 let deps_ok,deps_err=squid_reuse_declaration_dependencies::spliceDependencies(previous,result,edited[..],s_decls,s_refs,s_mems);
 if deps_err!=Error.none {return default<Module>(),deps_err;}
 if deps_ok {
  let dd,e1=payload::copy<core::DeclarationDependencies>(owner,s_decls[..]);
  if e1!=Error.none {return default<Module>(),e1;}
  let dr,e2=payload::copy<core::BindingRef>(owner,s_refs[..]);
  if e2!=Error.none {return default<Module>(),e2;}
  let dm,e3=payload::copy<core::DependencyMember>(owner,s_mems[..]);
  if e3!=Error.none {return default<Module>(),e3;}
  result.declaration_dependencies=dd;
  result.dependency_references=dr;
  result.dependency_members=dm;
 }
 var rejected:core::Diagnostic[>..<]=[];
 squid_check_uniqueness::checkSelected(result,edited[..],rejected);
 if rejected.len!=0 {return default<Module>(),Error.invalid_artifact;}
 let mark_error=squid_check_borrowed_receivers::mark(owner,result,stopWith(self_));
 if mark_error!=Error.none {return default<Module>(),mark_error;}
 return result,Error.none;
}
