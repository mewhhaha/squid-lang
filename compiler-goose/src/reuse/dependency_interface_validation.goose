// Principal payloads remain untrusted until bounds, graph and contract admission.
namespace squid_reuse_dependency_interface_validation;
import std;
import dictionary;
import reuse.principal_interface;
import check.types;
import check.effects;
import check.frozen_types;
import check.parameter_patterns;
import backend.opaque_storage;
import support.error;
import support.option;
type Error=squid_error::Error;
type Interface=squid_reuse_principal_interface::Interface;
type Tag=squid_check_types::Tag;
type List=squid_check_types::List;
fn require(value:bool)->Error {if !value {return squid_error::Error.invalid_artifact;}return squid_error::Error.none;}
fn range(start:u32,count:u32,length:i64)->Error {return require(start<=length&&count<=length-start);}
fn ty(owner:const Interface&,id:u32)->Error {return require(id<owner.graph.nodes.len);}
fn units(id:u32,count:i64)->Error {return require(id==0||id==0xffffffff||id<=count);}
fn identity(value:squid_check_types::NominalIdentity,symbol_count:i64,unit_count:i64)->Error {
 { let propagated_error = units(value.unit,unit_count); if propagated_error != squid_error::Error.none { return propagated_error; } }
 if value.unit!=0&&value.unit!=0xffffffff&&value.decl&squid_check_types::opaque_name_bit!=0 {{ let propagated_error = require((value.decl&~squid_check_types::opaque_name_bit)<symbol_count); if propagated_error != squid_error::Error.none { return propagated_error; } }}
 return squid_error::Error.none;
}
fn target(owner:const Interface&,value:squid_reuse_principal_interface::ExternalTarget,unit_count:i64)->Error {{ let propagated_error = units(value.unit,unit_count); if propagated_error != squid_error::Error.none { return propagated_error; } }if value.unit==0||value.unit==owner.unit {{ let propagated_error = require(value.binding<owner.bindings.len); if propagated_error != squid_error::Error.none { return propagated_error; } }}return squid_error::Error.none;}
fn callee(owner:const Interface&,value:squid_check_types::Obligation,local:bool,unit_count:i64)->Error {
 if value.kind!=squid_check_types::ObligationKind.callee_use {return squid_error::Error.none;}
 if local||value.identity.unit==0||value.identity.unit==owner.unit {return require(value.identity.decl!=0&&value.identity.decl<owner.bindings.len);}
 { let propagated_error = require(value.identity.unit<=unit_count&&value.identity.decl!=0); if propagated_error != squid_error::Error.none { return propagated_error; } }
 for binding in owner.bindings {if binding.kind!=squid_reuse_principal_interface::Kind.external||!binding.external.present {continue;}let external=binding.external.value;if external.unit==value.identity.unit&&external.binding==value.identity.decl {return squid_error::Error.none;}}
 return squid_error::Error.invalid_artifact;
}
fn typeList(owner:const Interface&,value:List)->Error {{ let propagated_error = range(value.start,value.len,owner.graph.extra.len); if propagated_error != squid_error::Error.none { return propagated_error; } }for id in owner.graph.extra[value.start..value.start+value.len] {{ let propagated_error = ty(owner,id); if propagated_error != squid_error::Error.none { return propagated_error; } }}return squid_error::Error.none;}
fn variableList(owner:const Interface&,value:List)->Error {{ let propagated_error = range(value.start,value.len,owner.graph.extra.len); if propagated_error != squid_error::Error.none { return propagated_error; } }for id in owner.graph.extra[value.start..value.start+value.len] {{ let propagated_error = ty(owner,id); if propagated_error != squid_error::Error.none { return propagated_error; } }{ let propagated_error = require(owner.graph.nodes[id].tag==squid_check_types::Tag.variable); if propagated_error != squid_error::Error.none { return propagated_error; } }}return squid_error::Error.none;}
fn namesList(owner:const Interface&,value:List,count:i64)->Error {{ let propagated_error = range(value.start,value.len,owner.graph.extra.len); if propagated_error != squid_error::Error.none { return propagated_error; } }for id in owner.graph.extra[value.start..value.start+value.len] {{ let propagated_error = require(id<count); if propagated_error != squid_error::Error.none { return propagated_error; } }}return squid_error::Error.none;}
fn patternList(owner:const Interface&,value:List)->Error {{ let propagated_error = range(value.start,value.len,owner.patterns.extra.len); if propagated_error != squid_error::Error.none { return propagated_error; } }for id in owner.patterns.extra[value.start..value.start+value.len] {{ let propagated_error = require(id<owner.patterns.nodes.len); if propagated_error != squid_error::Error.none { return propagated_error; } }}return squid_error::Error.none;}
fn scheme(owner:const Interface&,value:squid_check_types::Scheme)->Error {
 { let propagated_error = ty(owner,value.root); if propagated_error != squid_error::Error.none { return propagated_error; } }{ let propagated_error = variableList(owner,value.variables); if propagated_error != squid_error::Error.none { return propagated_error; } }{ let propagated_error = namesList(owner,value.row_variables,owner.graph.row_variable_count); if propagated_error != squid_error::Error.none { return propagated_error; } }{ let propagated_error = namesList(owner,value.closed_rows,owner.graph.row_variable_count); if propagated_error != squid_error::Error.none { return propagated_error; } }
 { let propagated_error = range(value.obligations.start,value.obligations.len,owner.obligations.len); if propagated_error != squid_error::Error.none { return propagated_error; } }{ let propagated_error = require(value.generative.len<=32&&value.generative.len%2==0); if propagated_error != squid_error::Error.none { return propagated_error; } }
 { let propagated_error = range(value.generative.start,value.generative.len,owner.graph.extra.len); if propagated_error != squid_error::Error.none { return propagated_error; } }let binders=owner.graph.extra[value.generative.start..value.generative.start+value.generative.len];
 for index in 0..binders.len/2 {{ let propagated_error = ty(owner,binders[index*2]); if propagated_error != squid_error::Error.none { return propagated_error; } }{ let propagated_error = ty(owner,binders[index*2+1]); if propagated_error != squid_error::Error.none { return propagated_error; } }let selected=owner.graph.nodes[binders[index*2+1]];{ let propagated_error = require(owner.graph.nodes[binders[index*2]].tag==squid_check_types::Tag.function&&selected.tag==squid_check_types::Tag.scoped&&selected.b==0&&owner.graph.nodes[selected.c].tag==squid_check_types::Tag.instance_selection); if propagated_error != squid_error::Error.none { return propagated_error; } }}
 return squid_error::Error.none;
}
fn predicateTypes(owner:const Interface&,value:squid_check_types::Obligation)->Error {{ let propagated_error = ty(owner,value.ty); if propagated_error != squid_error::Error.none { return propagated_error; } }{ let propagated_error = ty(owner,value.other); if propagated_error != squid_error::Error.none { return propagated_error; } }{ let propagated_error = ty(owner,value.result); if propagated_error != squid_error::Error.none { return propagated_error; } }{ let propagated_error = ty(owner,value.signature); if propagated_error != squid_error::Error.none { return propagated_error; } }return squid_error::Error.none;}
fn validate(owner:const Interface&,symbol_count:i64,unit_count:i64)->Error {
 for value in owner.obligations {{ let propagated_error = callee(owner,value,true,unit_count); if propagated_error != squid_error::Error.none { return propagated_error; } }}
 for value in owner.contract_predicates {{ let propagated_error = callee(owner,value,false,unit_count); if propagated_error != squid_error::Error.none { return propagated_error; } }}for value in owner.implementation_predicates {{ let propagated_error = callee(owner,value,false,unit_count); if propagated_error != squid_error::Error.none { return propagated_error; } }}
 { let propagated_error = require(owner.unit!=0&&owner.unit<=unit_count); if propagated_error != squid_error::Error.none { return propagated_error; } }{ let propagated_error = require(owner.graph.nodes.len>=squid_check_types::builtin_count&&owner.graph.rows.len!=0&&owner.graph.operations.len>=2); if propagated_error != squid_error::Error.none { return propagated_error; } }
 let prefix:Tag[14]=[squid_check_types::Tag.absent,squid_check_types::Tag.unit,squid_check_types::Tag.boolean,squid_check_types::Tag.unsigned32,squid_check_types::Tag.floating32,squid_check_types::Tag.unsigned8,squid_check_types::Tag.signed32,squid_check_types::Tag.unsigned64,squid_check_types::Tag.signed64,squid_check_types::Tag.floating64,squid_check_types::Tag.signed8,squid_check_types::Tag.unsigned16,squid_check_types::Tag.signed16,squid_check_types::Tag.never];
 for tag,index in prefix {let node=owner.graph.nodes[index];{ let propagated_error = require(node.tag==tag&&node.a==0&&node.b==0&&node.c==0); if propagated_error != squid_error::Error.none { return propagated_error; } }}
 for node,index in owner.graph.nodes {
  match node.tag {
   bound,forall,existential,rigid,erased_proof=>{return squid_error::Error.invalid_artifact;},
   instance_version=>{{ let propagated_error = units(node.a,unit_count); if propagated_error != squid_error::Error.none { return propagated_error; } }{ let propagated_error = require(node.a!=0&&node.b!=0&&node.b<0x04000000&&node.c<16); if propagated_error != squid_error::Error.none { return propagated_error; } }},
   instance_selection=>{
    { let propagated_error = units(node.a,unit_count); if propagated_error != squid_error::Error.none { return propagated_error; } }{ let propagated_error = require(node.a!=0&&node.b!=0&&node.c<owner.graph.extra.len&&owner.graph.extra[node.c]==3); if propagated_error != squid_error::Error.none { return propagated_error; } }
    { let propagated_error = require(node.c!=0xffffffff); if propagated_error != squid_error::Error.none { return propagated_error; } }{ let propagated_error = typeList(owner,List {node.c+1,3, ..}); if propagated_error != squid_error::Error.none { return propagated_error; } }let children=owner.graph.extra[node.c+1..node.c+4];
    { let propagated_error = require(owner.graph.nodes[children[0]].tag==squid_check_types::Tag.scoped&&owner.graph.nodes[children[1]].tag==squid_check_types::Tag.scoped&&owner.graph.nodes[children[2]].tag==squid_check_types::Tag.instance_version); if propagated_error != squid_error::Error.none { return propagated_error; } }
   },
   usage=>{{ let propagated_error = ty(owner,node.a); if propagated_error != squid_error::Error.none { return propagated_error; } }{ let propagated_error = require(node.b==8&&node.c==0); if propagated_error != squid_error::Error.none { return propagated_error; } }},
   scoped=>{{ let propagated_error = ty(owner,node.a); if propagated_error != squid_error::Error.none { return propagated_error; } }{ let propagated_error = ty(owner,node.c); if propagated_error != squid_error::Error.none { return propagated_error; } }let region=owner.graph.nodes[node.c];{ let propagated_error = require(node.b==0&&(region.tag==squid_check_types::Tag.variable||region.tag==squid_check_types::Tag.instance_selection||(region.tag==squid_check_types::Tag.bound&&region.b==2))&&owner.graph.nodes[node.a].tag==squid_check_types::Tag.nominal); if propagated_error != squid_error::Error.none { return propagated_error; } }},
   absent,unit,boolean,unsigned32,floating32,unsigned8,signed32,unsigned64,signed64,floating64,signed8,unsigned16,signed16,never=>{if index>=prefix.len {return squid_error::Error.invalid_artifact;}},
   variable=>{{ let propagated_error = require(node.b==0&&node.c==0); if propagated_error != squid_error::Error.none { return propagated_error; } }},
   function=>{{ let propagated_error = ty(owner,node.a); if propagated_error != squid_error::Error.none { return propagated_error; } }{ let propagated_error = ty(owner,node.b); if propagated_error != squid_error::Error.none { return propagated_error; } }{ let propagated_error = require(node.c<owner.graph.rows.len); if propagated_error != squid_error::Error.none { return propagated_error; } }},
   product=>{{ let propagated_error = typeList(owner,List {node.a,node.b, ..}); if propagated_error != squid_error::Error.none { return propagated_error; } }},
   record=>{
    { let propagated_error = require(node.b<=0x7fffffff); if propagated_error != squid_error::Error.none { return propagated_error; } }{ let propagated_error = range(node.a,node.b*2,owner.graph.extra.len); if propagated_error != squid_error::Error.none { return propagated_error; } }
    for index in 0..node.b {let name=owner.graph.extra[node.a+index*2];{ let propagated_error = require(name!=0&&name<symbol_count); if propagated_error != squid_error::Error.none { return propagated_error; } }{ let propagated_error = ty(owner,owner.graph.extra[node.a+index*2+1]); if propagated_error != squid_error::Error.none { return propagated_error; } }}
   },
   nominal,projection=>{
    { let propagated_error = identity(squid_check_types::NominalIdentity {node.a,node.b, ..},symbol_count,unit_count); if propagated_error != squid_error::Error.none { return propagated_error; } }{ let propagated_error = require(node.c<owner.graph.extra.len&&node.c!=0xffffffff); if propagated_error != squid_error::Error.none { return propagated_error; } }
    let count=owner.graph.extra[node.c];let start=node.c+1;{ let propagated_error = typeList(owner,List {start,count, ..}); if propagated_error != squid_error::Error.none { return propagated_error; } }
    if node.tag==squid_check_types::Tag.projection {
     { let propagated_error = require(count<=0xffffffff-start); if propagated_error != squid_error::Error.none { return propagated_error; } }let slot=start+count;{ let propagated_error = require(slot<owner.graph.extra.len); if propagated_error != squid_error::Error.none { return propagated_error; } }let member_name=owner.graph.extra[slot];{ let propagated_error = require(member_name!=0&&member_name<symbol_count); if propagated_error != squid_error::Error.none { return propagated_error; } }
     if squid_check_types::isTupleFields(node.a,node.b) {
      if !squid_check_types::validTupleFieldsArguments(owner.graph.nodes,owner.graph.extra[start..start+count]) {
       return squid_error::Error.invalid_artifact;
      }
      continue;
     }
     var declared=false;for member in owner.contract_members {if member.contract.unit==node.a&&member.contract.decl==node.b&&member.name==member_name&&member.kind!=squid_reuse_principal_interface::ContractMemberKind.value {declared=true;}}{ let propagated_error = require(declared); if propagated_error != squid_error::Error.none { return propagated_error; } }
     var selected=false;for candidate in owner.contracts {if candidate.identity.unit==node.a&&candidate.identity.decl==node.b {{ let propagated_error = require(count==candidate.parameters.len); if propagated_error != squid_error::Error.none { return propagated_error; } }selected=true;break;}}{ let propagated_error = require(selected); if propagated_error != squid_error::Error.none { return propagated_error; } }
    }
   },
   type_constructor=>{{ let propagated_error = identity(squid_check_types::NominalIdentity {node.a,node.b, ..},symbol_count,unit_count); if propagated_error != squid_error::Error.none { return propagated_error; } }},
   array,list,cursor,resolver=>{{ let propagated_error = ty(owner,node.a); if propagated_error != squid_error::Error.none { return propagated_error; } }},
   provider=>{{ let propagated_error = ty(owner,node.a); if propagated_error != squid_error::Error.none { return propagated_error; } }{ let propagated_error = require(node.c<owner.graph.rows.len); if propagated_error != squid_error::Error.none { return propagated_error; } }},
   state_provider=>{{ let propagated_error = ty(owner,node.a); if propagated_error != squid_error::Error.none { return propagated_error; } }{ let propagated_error = ty(owner,node.b); if propagated_error != squid_error::Error.none { return propagated_error; } }{ let propagated_error = ty(owner,node.c); if propagated_error != squid_error::Error.none { return propagated_error; } }},
  }
 }
 { let propagated_error = require(owner.graph.row_variable_count<=squid_check_effects::formal_key_bit); if propagated_error != squid_error::Error.none { return propagated_error; } }
 for row in owner.graph.rows {
  { let propagated_error = require(row.cursor==0); if propagated_error != squid_error::Error.none { return propagated_error; } }{ let propagated_error = range(row.labels.start,row.labels.len,owner.graph.labels.len); if propagated_error != squid_error::Error.none { return propagated_error; } }
  for label in owner.graph.labels[row.labels.start..row.labels.start+row.labels.len] {{ let propagated_error = require(label!=0&&label<owner.graph.operations.len); if propagated_error != squid_error::Error.none { return propagated_error; } }}
  match row.tail {
   variable value=>{{ let propagated_error = require(value.value<owner.graph.row_variable_count); if propagated_error != squid_error::Error.none { return propagated_error; } }},
   formal value=>{{ let propagated_error = ty(owner,value.value); if propagated_error != squid_error::Error.none { return propagated_error; } }let leaf=owner.graph.nodes[value.value];{ let propagated_error = require(leaf.tag==squid_check_types::Tag.bound&&leaf.b==1&&leaf.c==0); if propagated_error != squid_error::Error.none { return propagated_error; } }},
   _=>{},
  }
 }
 { let propagated_error = require(owner.graph.rows[0].labels.len==0&&owner.graph.rows[0].tail==squid_check_effects::Tail.closed); if propagated_error != squid_error::Error.none { return propagated_error; } }
 for operation in owner.graph.operations {
  { let propagated_error = require(operation.instance.unit==0); if propagated_error != squid_error::Error.none { return propagated_error; } }if operation.instance.decl!=0 {{ let propagated_error = ty(owner,operation.instance.decl); if propagated_error != squid_error::Error.none { return propagated_error; } }let tag=owner.graph.nodes[operation.instance.decl].tag;{ let propagated_error = require(tag==squid_check_types::Tag.variable||tag==squid_check_types::Tag.instance_selection); if propagated_error != squid_error::Error.none { return propagated_error; } }}
  { let propagated_error = identity(operation.identity,symbol_count,unit_count); if propagated_error != squid_error::Error.none { return propagated_error; } }{ let propagated_error = typeList(owner,operation.arguments); if propagated_error != squid_error::Error.none { return propagated_error; } }
 }
 { let propagated_error = require(owner.graph.operations[0].identity.unit==0&&owner.graph.operations[0].identity.decl==0); if propagated_error != squid_error::Error.none { return propagated_error; } }{ let propagated_error = require(owner.graph.operations[1].identity.unit==0&&owner.graph.operations[1].identity.decl==1); if propagated_error != squid_error::Error.none { return propagated_error; } }
 for node in owner.patterns.nodes {
  match node.kind {
   binding=>{{ let propagated_error = ty(owner,node.a); if propagated_error != squid_error::Error.none { return propagated_error; } }},
   tuple,array=>{{ let propagated_error = patternList(owner,List {node.a,node.b, ..}); if propagated_error != squid_error::Error.none { return propagated_error; } }},
   record=>{
    { let propagated_error = require(node.b<=0x7fffffff); if propagated_error != squid_error::Error.none { return propagated_error; } }{ let propagated_error = range(node.a,node.b*2,owner.patterns.extra.len); if propagated_error != squid_error::Error.none { return propagated_error; } }
    for index in 0..node.b {{ let propagated_error = require(owner.patterns.extra[node.a+index*2]<symbol_count); if propagated_error != squid_error::Error.none { return propagated_error; } }{ let propagated_error = require(owner.patterns.extra[node.a+index*2+1]<owner.patterns.nodes.len); if propagated_error != squid_error::Error.none { return propagated_error; } }}
   },
  }
 }
 for binding in owner.bindings {
  { let propagated_error = require(binding.name<symbol_count); if propagated_error != squid_error::Error.none { return propagated_error; } }
  { let propagated_error = ty(owner,binding.ty); if propagated_error != squid_error::Error.none { return propagated_error; } }{ let propagated_error = scheme(owner,binding.scheme); if propagated_error != squid_error::Error.none { return propagated_error; } }
  if binding.external.present {{ let propagated_error = target(owner,binding.external.value,unit_count); if propagated_error != squid_error::Error.none { return propagated_error; } }{ let propagated_error = require(binding.external.value.binding!=0); if propagated_error != squid_error::Error.none { return propagated_error; } }}
 }
 for obligation in owner.obligations {
  { let propagated_error = ty(owner,obligation.ty); if propagated_error != squid_error::Error.none { return propagated_error; } }{ let propagated_error = ty(owner,obligation.result); if propagated_error != squid_error::Error.none { return propagated_error; } }{ let propagated_error = ty(owner,obligation.other); if propagated_error != squid_error::Error.none { return propagated_error; } }{ let propagated_error = ty(owner,obligation.signature); if propagated_error != squid_error::Error.none { return propagated_error; } }
  { let propagated_error = require(obligation.source==0&&obligation.name<symbol_count); if propagated_error != squid_error::Error.none { return propagated_error; } }{ let propagated_error = identity(obligation.identity,symbol_count,unit_count); if propagated_error != squid_error::Error.none { return propagated_error; } }{ let propagated_error = units(obligation.qualification_unit,unit_count); if propagated_error != squid_error::Error.none { return propagated_error; } }
 }
 for nominal in owner.nominals {
  { let propagated_error = require(!nominal.affine&&!nominal.has_usage); if propagated_error != squid_error::Error.none { return propagated_error; } }
  if nominal.identity.unit!=0&&nominal.identity.unit!=0xffffffff {{ let propagated_error = require(nominal.is_opaque==(nominal.identity.decl&squid_check_types::opaque_name_bit!=0)); if propagated_error != squid_error::Error.none { return propagated_error; } }}
  if nominal.is_opaque {{ let propagated_error = require(nominal.alias==0&&nominal.constructors.len==0); if propagated_error != squid_error::Error.none { return propagated_error; } }{ let propagated_error = require(nominal.storage.kind!=squid_backend_opaque_storage::Kind.parameter||nominal.storage.parameter<nominal.parameters.len); if propagated_error != squid_error::Error.none { return propagated_error; } }{ let propagated_error = require(nominal.identity.decl&squid_check_types::opaque_name_bit!=0); if propagated_error != squid_error::Error.none { return propagated_error; } }{ let propagated_error = require((nominal.identity.decl&~squid_check_types::opaque_name_bit)<symbol_count); if propagated_error != squid_error::Error.none { return propagated_error; } }}
  { let propagated_error = ty(owner,nominal.alias); if propagated_error != squid_error::Error.none { return propagated_error; } }{ let propagated_error = namesList(owner,nominal.alias_rows,owner.graph.row_variable_count); if propagated_error != squid_error::Error.none { return propagated_error; } }if nominal.alias!=0 {{ let propagated_error = require(nominal.constructors.len==0); if propagated_error != squid_error::Error.none { return propagated_error; } }}
  { let propagated_error = identity(nominal.identity,symbol_count,unit_count); if propagated_error != squid_error::Error.none { return propagated_error; } }{ let propagated_error = require(nominal.name<symbol_count); if propagated_error != squid_error::Error.none { return propagated_error; } }{ let propagated_error = typeList(owner,nominal.parameters); if propagated_error != squid_error::Error.none { return propagated_error; } }{ let propagated_error = typeList(owner,nominal.variables); if propagated_error != squid_error::Error.none { return propagated_error; } }{ let propagated_error = patternList(owner,nominal.patterns); if propagated_error != squid_error::Error.none { return propagated_error; } }{ let propagated_error = namesList(owner,nominal.parameter_names,symbol_count); if propagated_error != squid_error::Error.none { return propagated_error; } }{ let propagated_error = namesList(owner,nominal.constructors,owner.constructors.len); if propagated_error != squid_error::Error.none { return propagated_error; } }
 }
 for contract in owner.contracts {
  { let propagated_error = identity(contract.identity,symbol_count,unit_count); if propagated_error != squid_error::Error.none { return propagated_error; } }{ let propagated_error = require(contract.name<symbol_count); if propagated_error != squid_error::Error.none { return propagated_error; } }{ let propagated_error = typeList(owner,contract.parameters); if propagated_error != squid_error::Error.none { return propagated_error; } }{ let propagated_error = variableList(owner,contract.variables); if propagated_error != squid_error::Error.none { return propagated_error; } }{ let propagated_error = namesList(owner,contract.row_variables,owner.graph.row_variable_count); if propagated_error != squid_error::Error.none { return propagated_error; } }{ let propagated_error = namesList(owner,contract.parameter_names,symbol_count); if propagated_error != squid_error::Error.none { return propagated_error; } }{ let propagated_error = namesList(owner,contract.row_parameter_names,symbol_count); if propagated_error != squid_error::Error.none { return propagated_error; } }
  { let propagated_error = require(contract.row_parameters.len==contract.row_parameter_names.len&&contract.declaration==0); if propagated_error != squid_error::Error.none { return propagated_error; } }{ let propagated_error = range(contract.row_parameters.start,contract.row_parameters.len,owner.graph.extra.len); if propagated_error != squid_error::Error.none { return propagated_error; } }
  { let propagated_error = range(contract.row_variables.start,contract.row_variables.len,owner.graph.extra.len); if propagated_error != squid_error::Error.none { return propagated_error; } }let variables=owner.graph.extra[contract.row_variables.start..contract.row_variables.start+contract.row_variables.len];
  for row in owner.graph.extra[contract.row_parameters.start..contract.row_parameters.start+contract.row_parameters.len] {
   { let propagated_error = require(row<owner.graph.rows.len); if propagated_error != squid_error::Error.none { return propagated_error; } }let value=owner.graph.rows[row];var variable:u32=0;match value.tail {variable item=>{variable=item.value;},_=>{return squid_error::Error.invalid_artifact;}}{ let propagated_error = require(value.labels.len==0); if propagated_error != squid_error::Error.none { return propagated_error; } }
   var bound=false;for candidate in variables {if candidate==variable {bound=true;break;}}{ let propagated_error = require(bound); if propagated_error != squid_error::Error.none { return propagated_error; } }
  }
  let row_names=owner.graph.extra[contract.row_parameter_names.start..contract.row_parameter_names.start+contract.row_parameter_names.len];
  for name,ordinal in row_names {{ let propagated_error = require(name!=0); if propagated_error != squid_error::Error.none { return propagated_error; } }for previous in row_names[..ordinal] {{ let propagated_error = require(name!=previous); if propagated_error != squid_error::Error.none { return propagated_error; } }}}
  { let propagated_error = require(contract.parameter_names.len==contract.variables.len&&contract.patterns.len==contract.parameters.len); if propagated_error != squid_error::Error.none { return propagated_error; } }{ let propagated_error = patternList(owner,contract.patterns); if propagated_error != squid_error::Error.none { return propagated_error; } }
  { let propagated_error = range(contract.predicates.start,contract.predicates.len,owner.contract_predicates.len); if propagated_error != squid_error::Error.none { return propagated_error; } }{ let propagated_error = range(contract.members.start,contract.members.len,owner.contract_members.len); if propagated_error != squid_error::Error.none { return propagated_error; } }var requires_implementation=false;
  for member,index in owner.contract_members[contract.members.start..contract.members.start+contract.members.len] {
   { let propagated_error = require(member.contract==contract.identity); if propagated_error != squid_error::Error.none { return propagated_error; } }{ let propagated_error = require(member.name!=0&&member.name<symbol_count); if propagated_error != squid_error::Error.none { return propagated_error; } }{ let propagated_error = ty(owner,member.root); if propagated_error != squid_error::Error.none { return propagated_error; } }{ let propagated_error = require((member.kind==squid_reuse_principal_interface::ContractMemberKind.abstract_type)==(member.root==0)); if propagated_error != squid_error::Error.none { return propagated_error; } }
   if member.kind==squid_reuse_principal_interface::ContractMemberKind.value {{ let propagated_error = require(owner.graph.nodes[member.root].tag==squid_check_types::Tag.function); if propagated_error != squid_error::Error.none { return propagated_error; } }}
   for previous in owner.contract_members[contract.members.start..contract.members.start+index] {{ let propagated_error = require(previous.name!=member.name); if propagated_error != squid_error::Error.none { return propagated_error; } }}
   requires_implementation=requires_implementation||member.kind!=squid_reuse_principal_interface::ContractMemberKind.defined_type;
  }
  { let propagated_error = require(contract.requires_implementation==requires_implementation); if propagated_error != squid_error::Error.none { return propagated_error; } }
 }
 for predicate in owner.contract_predicates {{ let propagated_error = predicateTypes(owner,predicate); if propagated_error != squid_error::Error.none { return propagated_error; } }{ let propagated_error = require(predicate.source==0&&predicate.name<symbol_count&&predicate.explicit); if propagated_error != squid_error::Error.none { return propagated_error; } }{ let propagated_error = identity(predicate.identity,symbol_count,unit_count); if propagated_error != squid_error::Error.none { return propagated_error; } }{ let propagated_error = units(predicate.qualification_unit,unit_count); if propagated_error != squid_error::Error.none { return propagated_error; } }}
 { let propagated_error = require(owner.implementations.len<=4096); if propagated_error != squid_error::Error.none { return propagated_error; } }
 for implementation in owner.implementations {
  { let propagated_error = identity(implementation.identity,symbol_count,unit_count); if propagated_error != squid_error::Error.none { return propagated_error; } }{ let propagated_error = identity(implementation.contract,symbol_count,unit_count); if propagated_error != squid_error::Error.none { return propagated_error; } }{ let propagated_error = require(implementation.name<symbol_count&&implementation.declaration==0); if propagated_error != squid_error::Error.none { return propagated_error; } }
  if implementation.private&&implementation.name==0 {{ let propagated_error = require(implementation.head.len==0&&implementation.variables.len==0&&implementation.row_variables.len==0&&implementation.predicates.len==0&&implementation.members.len==0); if propagated_error != squid_error::Error.none { return propagated_error; } }continue;}
  { let propagated_error = require(implementation.name!=0&&implementation.identity.decl==(squid_check_types::opaque_name_bit|implementation.name)); if propagated_error != squid_error::Error.none { return propagated_error; } }
  { let propagated_error = typeList(owner,implementation.head); if propagated_error != squid_error::Error.none { return propagated_error; } }{ let propagated_error = variableList(owner,implementation.variables); if propagated_error != squid_error::Error.none { return propagated_error; } }{ let propagated_error = namesList(owner,implementation.parameter_names,symbol_count); if propagated_error != squid_error::Error.none { return propagated_error; } }{ let propagated_error = namesList(owner,implementation.row_parameter_names,symbol_count); if propagated_error != squid_error::Error.none { return propagated_error; } }
  { let propagated_error = require(implementation.parameter_names.len==implementation.variables.len&&implementation.row_parameter_names.len==implementation.row_variables.len&&implementation.row_parameters.len==implementation.row_variables.len); if propagated_error != squid_error::Error.none { return propagated_error; } }
  { let propagated_error = namesList(owner,implementation.row_variables,owner.graph.row_variable_count); if propagated_error != squid_error::Error.none { return propagated_error; } }{ let propagated_error = namesList(owner,implementation.row_parameters,owner.graph.rows.len); if propagated_error != squid_error::Error.none { return propagated_error; } }{ let propagated_error = range(implementation.predicates.start,implementation.predicates.len,owner.implementation_predicates.len); if propagated_error != squid_error::Error.none { return propagated_error; } }{ let propagated_error = range(implementation.members.start,implementation.members.len,owner.implementation_members.len); if propagated_error != squid_error::Error.none { return propagated_error; } }
 }
 for member in owner.implementation_members {
  { let propagated_error = require(member.name<symbol_count); if propagated_error != squid_error::Error.none { return propagated_error; } }{ let propagated_error = ty(owner,member.root); if propagated_error != squid_error::Error.none { return propagated_error; } }{ let propagated_error = target(owner,member.target,unit_count); if propagated_error != squid_error::Error.none { return propagated_error; } }
  if member.kind==squid_reuse_principal_interface::ImplementationMemberKind.type_ {{ let propagated_error = require(member.target.unit==0&&member.target.binding==0); if propagated_error != squid_error::Error.none { return propagated_error; } }}
  if member.name!=0&&member.kind==squid_reuse_principal_interface::ImplementationMemberKind.value {{ let propagated_error = require(member.target.binding!=0&&owner.graph.nodes[member.root].tag==squid_check_types::Tag.function); if propagated_error != squid_error::Error.none { return propagated_error; } }}
 }
 for predicate in owner.implementation_predicates {{ let propagated_error = predicateTypes(owner,predicate); if propagated_error != squid_error::Error.none { return propagated_error; } }{ let propagated_error = require(predicate.source==0&&predicate.name<symbol_count); if propagated_error != squid_error::Error.none { return propagated_error; } }{ let propagated_error = identity(predicate.identity,symbol_count,unit_count); if propagated_error != squid_error::Error.none { return propagated_error; } }}
 for template in owner.member_templates {{ let propagated_error = require(template.binding!=0&&template.binding<owner.bindings.len&&template.name!=0&&template.name<symbol_count); if propagated_error != squid_error::Error.none { return propagated_error; } }{ let propagated_error = identity(template.contract,symbol_count,unit_count); if propagated_error != squid_error::Error.none { return propagated_error; } }{ let propagated_error = typeList(owner,template.arguments); if propagated_error != squid_error::Error.none { return propagated_error; } }}
 for constructor in owner.constructors {{ let propagated_error = identity(constructor.identity,symbol_count,unit_count); if propagated_error != squid_error::Error.none { return propagated_error; } }{ let propagated_error = require(constructor.name<symbol_count&&constructor.nominal<owner.nominals.len); if propagated_error != squid_error::Error.none { return propagated_error; } }{ let propagated_error = scheme(owner,constructor.scheme); if propagated_error != squid_error::Error.none { return propagated_error; } }{ let propagated_error = ty(owner,constructor.payload); if propagated_error != squid_error::Error.none { return propagated_error; } }}
 for family in owner.effect_families {{ let propagated_error = identity(family.identity,symbol_count,unit_count); if propagated_error != squid_error::Error.none { return propagated_error; } }{ let propagated_error = require(family.name<symbol_count); if propagated_error != squid_error::Error.none { return propagated_error; } }{ let propagated_error = typeList(owner,family.parameters); if propagated_error != squid_error::Error.none { return propagated_error; } }{ let propagated_error = typeList(owner,family.variables); if propagated_error != squid_error::Error.none { return propagated_error; } }{ let propagated_error = patternList(owner,family.patterns); if propagated_error != squid_error::Error.none { return propagated_error; } }{ let propagated_error = namesList(owner,family.parameter_names,symbol_count); if propagated_error != squid_error::Error.none { return propagated_error; } }{ let propagated_error = namesList(owner,family.operations,owner.effect_templates.len); if propagated_error != squid_error::Error.none { return propagated_error; } }}
 for operation in owner.effect_templates {{ let propagated_error = identity(operation.identity,symbol_count,unit_count); if propagated_error != squid_error::Error.none { return propagated_error; } }{ let propagated_error = require(operation.name<symbol_count&&operation.family<owner.effect_families.len); if propagated_error != squid_error::Error.none { return propagated_error; } }{ let propagated_error = ty(owner,operation.parameter); if propagated_error != squid_error::Error.none { return propagated_error; } }{ let propagated_error = ty(owner,operation.result); if propagated_error != squid_error::Error.none { return propagated_error; } }}
 for method in owner.associated {{ let propagated_error = identity(method.identity,symbol_count,unit_count); if propagated_error != squid_error::Error.none { return propagated_error; } }{ let propagated_error = require(method.member<symbol_count&&method.binding<owner.bindings.len); if propagated_error != squid_error::Error.none { return propagated_error; } }}
 return squid_error::Error.none;
}

// Bounds admission precedes graph traversal; none of these edges repair input.
struct GraphEdges {owner:const Interface&}
fn rowStart(self_:GraphEdges)->i64 {return self_.owner.graph.nodes.len;}
fn operationStart(self_:GraphEdges)->i64 {return self_.rowStart()+self_.owner.graph.rows.len;}
fn patternStart(self_:GraphEdges)->i64 {return self_.operationStart()+self_.owner.graph.operations.len;}
fn total(self_:GraphEdges)->i64 {return self_.patternStart()+self_.owner.patterns.nodes.len;}
fn absentEdge()->squid_support::Option<i64> {return squid_support::none<i64>();}
fn edge(value:i64)->squid_support::Option<i64> {return squid_support::some(value);}
fn child(self_:GraphEdges,key:i64,index:i64)->squid_support::Option<i64> {
 let g=self_.owner.graph;
 if key<self_.rowStart() {
  let n=g.nodes[key];
  match n.tag {
   usage=>{if index==0 {return edge(n.a);}if index==1&&n.c!=0 {return edge(n.c);}return absentEdge();},
   function=>{if index==0 {return edge(n.a);}if index==1 {return edge(n.b);}if index==2 {return edge(self_.rowStart()+n.c);}return absentEdge();},
   forall,existential=>{
    if index==0 {return edge(n.a);}if index-1<n.c {return edge(g.extra[n.b+index-1]);}
    return absentEdge();
   },
   product=>{if index<n.b {return edge(g.extra[n.a+index]);}return absentEdge();},
   record=>{if index<n.b {return edge(g.extra[n.a+index*2+1]);}return absentEdge();},
   nominal=>{if index<g.extra[n.c] {return edge(g.extra[n.c+1+index]);}return absentEdge();},
   projection=>{
    let count=g.extra[n.c];if index<count {return edge(g.extra[n.c+1+index]);}if index!=count {return absentEdge();}let member_name=g.extra[n.c+1+count];
    for member in self_.owner.contract_members {if member.contract.unit==n.a&&member.contract.decl==n.b&&member.name==member_name&&member.kind==squid_reuse_principal_interface::ContractMemberKind.defined_type {return edge(member.root);}}
    return absentEdge();
   },
   array,list,cursor,resolver=>{if index==0 {return edge(n.a);}return absentEdge();},
   provider=>{if index==0 {return edge(n.a);}if index==1 {return edge(self_.rowStart()+n.c);}return absentEdge();},
   state_provider=>{if index==0 {return edge(n.a);}if index==1 {return edge(n.b);}if index==2 {return edge(n.c);}return absentEdge();},
   _=>{return absentEdge();},
  }
 }
 if key<self_.operationStart() {let row=g.rows[key-self_.rowStart()];if index<row.labels.len {return edge(self_.operationStart()+g.labels[row.labels.start+index]);}return absentEdge();}
 if key<self_.patternStart() {let operation=g.operations[key-self_.operationStart()];if index<operation.arguments.len {return edge(g.extra[operation.arguments.start+index]);}return absentEdge();}
 let p=self_.owner.patterns;let n=p.nodes[key-self_.patternStart()];
 match n.kind {
  binding=>{if index==0 {return edge(n.a);}return absentEdge();},
  tuple,array=>{if index<n.b {return edge(self_.patternStart()+p.extra[n.a+index]);}return absentEdge();},
  record=>{if index<n.b {return edge(self_.patternStart()+p.extra[n.a+index*2+1]);}return absentEdge();},
 }
}
struct Frame {key:i64=0,next:i64=0}
fn validateGraph(owner:const Interface&)->Error {var remaining:i64=1000000;return validateGraphWithBudget(owner,remaining);}
fn validateGraphWithBudget(owner:const Interface&,remaining:i64&)->Error {
 var symbol_limit:i64=0;
 for n in owner.graph.nodes {if n.tag==squid_check_types::Tag.record {for index in 0..n.b {symbol_limit=max(symbol_limit,(owner.graph.extra[n.a+index*2] as i64)+1);}}}
 var stamps:u32[>..<]=[];stamps.resize(symbol_limit,0);var generation:u32=0;
 for n in owner.graph.nodes {
  if n.tag!=squid_check_types::Tag.record {continue;}if generation==0xffffffff {return squid_error::Error.invalid_artifact;}generation++;
  for index in 0..n.b {let name=owner.graph.extra[n.a+index*2];if stamps[name]==generation {return squid_error::Error.invalid_artifact;}stamps[name]=generation;}
 }
 let graph=GraphEdges {owner, ..};let count=graph.total();var colors:u8[>..<]=[];colors.resize(count,0);var frames:Frame[>..<]=[];frames.resize(count,Frame {..});
 for root in 0..count {
  if colors[root]!=0 {continue;}var depth:i64=1;frames[0]=Frame {key:root, ..};colors[root]=1;
  while depth!=0 {
   let current:Frame& =frames[depth-1];let next=graph.child(current.key,current.next);
   if !next.present {colors[current.key]=2;depth--;continue;}current.next++;
   let child=next.value;if colors[child]==1 {return squid_error::Error.invalid_artifact;}if colors[child]==2 {continue;}
   colors[child]=1;frames[depth]=Frame {key:child, ..};depth++;
  }
 }
 return squid_error::Error.none;
}
