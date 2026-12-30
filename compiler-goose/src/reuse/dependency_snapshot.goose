// Chronological projection publishes independently owned source interfaces.
namespace squid_reuse_dependency_snapshot;
namespace effects = squid_check_effects;
namespace types = squid_check_types;
namespace err = squid_error;
namespace payload = squid_reuse_dependency_payload;
namespace iface = squid_reuse_principal_interface;
namespace buffers = squid_support_pooled_buffer;
namespace maps = squid_support_pooled_map;
import dictionary;
import parse.ast;
import check.check;
import check.types;
import check.effects;
import check.frozen_types;
import check.parameter_patterns;
import check.capability_flow;
import backend.opaque_storage;
import reuse.principal_interface;
import reuse.dependency_payload;
import support.error;
import support.option;
import support.pooled_buffer;
import support.pooled_map;
type Error=err::Error;
type Tree=squid_parse_ast::Tree;
type Checked=squid_check_check::Checked;
type Node=types::Node;
type Tag=types::Tag;
type List=types::List;
type Identity=types::NominalIdentity;
type Graph=squid_check_frozen_types::Graph;
type Interface=iface::Interface;
type Owner=payload::Owner;
type OwnedGraph=payload::Owned<Graph>;
type OwnedInterface=payload::Owned<Interface>;
struct Words { storage: u32[:]=default<u32[:]>(),items: u32[:]=default<u32[:]>(),len: i64=0 }
reusable[] var pool_Words: u32[>..]=[];
fn push(self_: Words&,value: u32) -> Error { let error=buffers::push(self_,value,pool_Words); self_.len=self_.items.len; return error; }
fn append(self_: Words&,values: const u32[:]) -> Error { let error=buffers::append(self_,values,pool_Words); self_.len=self_.items.len; return error; }
fn fill(self_: Words&,count: i64,value: u32) -> Error { for index in count { let error=self_.push(value); if error!=Error.none { return error; } } return Error.none; }
fn clear(self_: Words&) { buffers::clear(self_); self_.len=0; }
fn deinit(self_: Words&) { buffers::deinit(self_,pool_Words); self_.len=0; }
struct Nodes { storage: Node[:]=default<Node[:]>(),items: Node[:]=default<Node[:]>(),len: i64=0 }
reusable[] var pool_Nodes: Node[>..]=[];
fn push(self_: Nodes&,value: Node) -> Error { let error=buffers::push(self_,value,pool_Nodes); self_.len=self_.items.len; return error; }
fn append(self_: Nodes&,values: const Node[:]) -> Error { let error=buffers::append(self_,values,pool_Nodes); self_.len=self_.items.len; return error; }
fn fill(self_: Nodes&,count: i64,value: Node) -> Error { for index in count { let error=self_.push(value); if error!=Error.none { return error; } } return Error.none; }
fn clear(self_: Nodes&) { buffers::clear(self_); self_.len=0; }
fn deinit(self_: Nodes&) { buffers::deinit(self_,pool_Nodes); self_.len=0; }
struct Obligations { storage: types::Obligation[:]=default<types::Obligation[:]>(),items: types::Obligation[:]=default<types::Obligation[:]>(),len: i64=0 }
reusable[] var pool_Obligations: types::Obligation[>..]=[];
fn push(self_: Obligations&,value: types::Obligation) -> Error { let error=buffers::push(self_,value,pool_Obligations); self_.len=self_.items.len; return error; }
fn append(self_: Obligations&,values: const types::Obligation[:]) -> Error { let error=buffers::append(self_,values,pool_Obligations); self_.len=self_.items.len; return error; }
fn fill(self_: Obligations&,count: i64,value: types::Obligation) -> Error { for index in count { let error=self_.push(value); if error!=Error.none { return error; } } return Error.none; }
fn clear(self_: Obligations&) { buffers::clear(self_); self_.len=0; }
fn deinit(self_: Obligations&) { buffers::deinit(self_,pool_Obligations); self_.len=0; }
struct Rows { storage: effects::Row[:]=default<effects::Row[:]>(),items: effects::Row[:]=default<effects::Row[:]>(),len: i64=0 }
reusable[] var pool_Rows: effects::Row[>..]=[];
fn push(self_: Rows&,value: effects::Row) -> Error { let error=buffers::push(self_,value,pool_Rows); self_.len=self_.items.len; return error; }
fn append(self_: Rows&,values: const effects::Row[:]) -> Error { let error=buffers::append(self_,values,pool_Rows); self_.len=self_.items.len; return error; }
fn fill(self_: Rows&,count: i64,value: effects::Row) -> Error { for index in count { let error=self_.push(value); if error!=Error.none { return error; } } return Error.none; }
fn clear(self_: Rows&) { buffers::clear(self_); self_.len=0; }
fn deinit(self_: Rows&) { buffers::deinit(self_,pool_Rows); self_.len=0; }
struct Operations { storage: types::Operation[:]=default<types::Operation[:]>(),items: types::Operation[:]=default<types::Operation[:]>(),len: i64=0 }
reusable[] var pool_Operations: types::Operation[>..]=[];
fn push(self_: Operations&,value: types::Operation) -> Error { let error=buffers::push(self_,value,pool_Operations); self_.len=self_.items.len; return error; }
fn append(self_: Operations&,values: const types::Operation[:]) -> Error { let error=buffers::append(self_,values,pool_Operations); self_.len=self_.items.len; return error; }
fn fill(self_: Operations&,count: i64,value: types::Operation) -> Error { for index in count { let error=self_.push(value); if error!=Error.none { return error; } } return Error.none; }
fn clear(self_: Operations&) { buffers::clear(self_); self_.len=0; }
fn deinit(self_: Operations&) { buffers::deinit(self_,pool_Operations); self_.len=0; }
struct Patterns { storage: squid_check_parameter_patterns::Node[:]=default<squid_check_parameter_patterns::Node[:]>(),items: squid_check_parameter_patterns::Node[:]=default<squid_check_parameter_patterns::Node[:]>(),len: i64=0 }
reusable[] var pool_Patterns: squid_check_parameter_patterns::Node[>..]=[];
fn push(self_: Patterns&,value: squid_check_parameter_patterns::Node) -> Error { let error=buffers::push(self_,value,pool_Patterns); self_.len=self_.items.len; return error; }
fn append(self_: Patterns&,values: const squid_check_parameter_patterns::Node[:]) -> Error { let error=buffers::append(self_,values,pool_Patterns); self_.len=self_.items.len; return error; }
fn fill(self_: Patterns&,count: i64,value: squid_check_parameter_patterns::Node) -> Error { for index in count { let error=self_.push(value); if error!=Error.none { return error; } } return Error.none; }
fn clear(self_: Patterns&) { buffers::clear(self_); self_.len=0; }
fn deinit(self_: Patterns&) { buffers::deinit(self_,pool_Patterns); self_.len=0; }
type PatternMap=maps::Map<u32,u32>;
reusable[] var pattern_slots: dictionary_slot<u32,u32>[>..]=[];
reusable[] var mapping_words: u32[>..]=[];
struct NoPrivate {}
fn physical(self_: NoPrivate&,identity_: Identity,selection: bool) -> Identity,Error { return Identity {0,0},Error.dependency_limit; }
fn rigid(self_: NoPrivate&,scope: u32) -> u32,Error { return 0,Error.dependency_limit; }
fn version(self_: NoPrivate&,id: u32) -> Identity,Error { return Identity {0,0},Error.dependency_limit; }
struct Projector<C> {
 private_ctx: C,private_enabled: bool=false,allow_rank: bool=false,checked: Checked,tree: Tree,
 type_nodes: Nodes=Nodes {},type_extra: Words=Words {},
 effect_rows: Rows=Rows {},effect_labels: Words=Words {},effect_operations: Operations=Operations {},obligations: Obligations=Obligations {},
 pattern_nodes: Patterns=Patterns {},pattern_extra: Words=Words {},pattern_map: PatternMap=PatternMap {},type_map: u32[:]=default<u32[:]>(),variable_map: u32[:]=default<u32[:]>(),effect_row_map: u32[:]=default<u32[:]>(),effect_variable_map: u32[:]=default<u32[:]>(),effect_operation_map: u32[:]=default<u32[:]>(),binding_remap: u32[:]=default<u32[:]>(),variable_count: u32=0,effect_variable_count: u32=0
}
fn allocateMap(count: i64) -> u32[:] { let values=mapping_words.alloc_slice(count); for &value in values { value=0; } return values; }
fn initialize<C>(self_: Projector<C>&) -> Error {
 self_.type_map=allocateMap(self_.checked.types.nodes.len); self_.variable_map=allocateMap(self_.checked.types.variables.len); self_.effect_row_map=allocateMap(self_.checked.types.effects.rows.len); self_.effect_variable_map=allocateMap(self_.checked.types.effects.variables.len); self_.effect_operation_map=allocateMap(self_.checked.types.operations.len);
 for node in self_.checked.types.nodes.items[..types::builtin_count] { let error=self_.type_nodes.push(Node {tag:node.tag,a:node.a,b:node.b,c:node.c}); if error!=Error.none { return error; } } for index in 0..types::builtin_count { self_.type_map[index]=index as u32; }
 let row=self_.effect_rows.push(effects::Row {}); if row!=Error.none { return row; } let operations=self_.effect_operations.append([types::Operation {identity:Identity {0,0}},types::Operation {identity:Identity {0,1}}]); if operations!=Error.none { return operations; } self_.effect_operation_map[types::foreign_operation]=types::foreign_operation; return Error.none;
}
fn deinit<C>(self_: Projector<C>&) { self_.pattern_nodes.deinit(); self_.pattern_extra.deinit(); maps::deinit(self_.pattern_map,pattern_slots); self_.type_nodes.deinit(); self_.type_extra.deinit(); self_.effect_rows.deinit(); self_.effect_labels.deinit(); self_.effect_operations.deinit(); self_.obligations.deinit(); mapping_words.free_slice(self_.type_map); mapping_words.free_slice(self_.variable_map); mapping_words.free_slice(self_.effect_row_map); mapping_words.free_slice(self_.effect_variable_map); mapping_words.free_slice(self_.effect_operation_map); if self_.binding_remap.len!=0 { mapping_words.free_slice(self_.binding_remap); self_.binding_remap=default<u32[:]>(); } self_.type_map=default<u32[:]>(); self_.variable_map=default<u32[:]>(); self_.effect_row_map=default<u32[:]>(); self_.effect_variable_map=default<u32[:]>(); self_.effect_operation_map=default<u32[:]>(); }
fn addType<C>(self_: Projector<C>&,value: Node) -> u32,Error { if self_.type_nodes.len==0xffffffff { return 0,Error.dependency_limit; } let id=self_.type_nodes.len as u32; return id,self_.type_nodes.push(value); }
fn saveTypes<C>(self_: Projector<C>&,values: const u32[:]) -> List,Error { if values.len>0xffffffff-self_.type_extra.len { return List {},Error.dependency_limit; } let start=self_.type_extra.len as u32; let error=self_.type_extra.append(values); if error!=Error.none { return List {},error; } return List {start,values.len as u32},Error.none; }
recursive fn projectType<C>(self_: Projector<C>&,source: u32,depth: i64) -> u32,Error {
 if source==0 { return 0,Error.none; } if self_.type_map[source]!=0 { return self_.type_map[source],Error.none; } if depth>=1024 { return 0,Error.dependency_limit; } let resolved=self_.checked.types.head(source,0); if resolved!=source { let id,error=self_.projectType(resolved,depth+1); if error!=Error.none { return 0,error; } self_.type_map[source]=id; return id,Error.none; } let original=self_.checked.types.node(resolved); if original.tag==types::Tag.variable&&self_.variable_map[original.a]!=0 { let id=self_.variable_map[original.a]; self_.type_map[source]=id; return id,Error.none; } var value=Node {tag:original.tag,a:original.a,b:original.b,c:original.c};
 match original.tag {
  forall,existential=>{ return 0,Error.dependency_limit; },
  bound=>{ if !self_.private_enabled { return 0,Error.dependency_limit; } value=original; },
  rigid=>{ if !self_.private_enabled { return 0,Error.dependency_limit; } let scope,error=self_.private_ctx.rigid(original.a); if error!=Error.none { return 0,error; } value=Node {tag:types::Tag.rigid,a:scope,b:original.b,c:original.c}; },
  instance_version=>{ if self_.private_enabled { let identity,error=self_.private_ctx.version(source); if error!=Error.none { return 0,error; } value=Node {tag:types::Tag.instance_version,a:identity.unit,b:identity.decl,c:original.c}; } else { value=original; } },
  usage=>{ let a,error=self_.projectType(original.a,depth+1); if error!=Error.none { return 0,error; } var c: u32=0; if original.c!=0 { let id,e=self_.projectType(original.c,depth+1); if e!=Error.none { return 0,e; } c=id; } value=Node {tag:types::Tag.usage,a:a,b:original.b,c:c}; },
  scoped=>{ var instance=Identity {0,0}; if original.b==0 { let id,error=self_.projectType(original.c,depth+1); if error!=Error.none { return 0,error; } instance.decl=id; } else { if !self_.private_enabled { return 0,Error.dependency_limit; } let identity,error=self_.private_ctx.physical(Identity {original.b,original.c},false); if error!=Error.none { return 0,error; } instance=identity; } let root,error=self_.projectType(original.a,depth+1); if error!=Error.none { return 0,error; } value=Node {tag:types::Tag.scoped,a:root,b:instance.unit,c:instance.decl}; },
  variable=>{ let index=self_.variable_count; self_.variable_count++; value=Node {tag:types::Tag.variable,a:index}; },
  function=>{ let a,error=self_.projectType(original.a,depth+1); if error!=Error.none { return 0,error; } let b,e=self_.projectType(original.b,depth+1); if e!=Error.none { return 0,e; } let row,e2=self_.projectRow(original.c,depth+1); if e2!=Error.none { return 0,e2; } value=Node {tag:types::Tag.function,a:a,b:b,c:row}; },
  product=>{
   let src_list=self_.checked.types.list(List {original.a,original.b});
   if src_list.len<=16 {
    var sbuf:u32[16]=[0;16];
    for child,i in src_list { let id,error=self_.projectType(child,depth+1); if error!=Error.none { return 0,error; } sbuf[i]=id; }
    let span,error=self_.saveTypes(sbuf[..src_list.len]); if error!=Error.none { return 0,error; }
    value=Node {tag:types::Tag.product,a:span.start,b:span.len};
   } else {
    var fields=Words {};
    for child in src_list { let id,error=self_.projectType(child,depth+1); if error!=Error.none { fields.deinit(); return 0,error; } let appended=fields.push(id); if appended!=Error.none { fields.deinit(); return 0,appended; } }
    let span,error=self_.saveTypes(fields.items); fields.deinit(); if error!=Error.none { return 0,error; }
    value=Node {tag:types::Tag.product,a:span.start,b:span.len};
   }
  },
  record=>{
   if original.b<=8 {
    var sbuf:u32[16]=[0;16];
    for index in 0..original.b { let field=self_.checked.types.recordField(original,index); let id,error=self_.projectType(field.ty,depth+1); if error!=Error.none { return 0,error; } sbuf[index*2]=field.name; sbuf[index*2+1]=id; }
    let span,error=self_.saveTypes(sbuf[..original.b*2]); if error!=Error.none { return 0,error; }
    value=Node {tag:types::Tag.record,a:span.start,b:original.b};
   } else {
    var fields=Words {};
    for index in 0..original.b { let field=self_.checked.types.recordField(original,index); let id,error=self_.projectType(field.ty,depth+1); if error!=Error.none { fields.deinit(); return 0,error; } let appended=fields.append([field.name,id]); if appended!=Error.none { fields.deinit(); return 0,appended; } }
    let span,error=self_.saveTypes(fields.items); fields.deinit(); if error!=Error.none { return 0,error; }
    value=Node {tag:types::Tag.record,a:span.start,b:original.b};
   }
  },
  nominal,projection,instance_selection=>{
   let source_arguments=self_.checked.types.nominalArguments(original);
   var span=List {};
   if source_arguments.len<=14 {
    var sbuf:u32[16]=[0;16];
    sbuf[0]=source_arguments.len as u32;
    var slen:i64=1;
    for argument in source_arguments { let id,error=self_.projectType(argument,depth+1); if error!=Error.none { return 0,error; } sbuf[slen]=id; slen+=1; }
    if original.tag==types::Tag.projection { sbuf[slen]=self_.checked.types.projectionMember(original); slen+=1; }
    let sp,error=self_.saveTypes(sbuf[..slen]); if error!=Error.none { return 0,error; }
    span=sp;
   } else {
    var arguments=Words {};
    let pushed=arguments.push(source_arguments.len as u32); if pushed!=Error.none { arguments.deinit(); return 0,pushed; }
    for argument in source_arguments { let id,error=self_.projectType(argument,depth+1); if error!=Error.none { arguments.deinit(); return 0,error; } let appended=arguments.push(id); if appended!=Error.none { arguments.deinit(); return 0,appended; } }
    if original.tag==types::Tag.projection { let error=arguments.push(self_.checked.types.projectionMember(original)); if error!=Error.none { arguments.deinit(); return 0,error; } }
    let sp,error=self_.saveTypes(arguments.items); arguments.deinit(); if error!=Error.none { return 0,error; }
    span=sp;
   }
   var identity=Identity {original.a,original.b};
   if original.tag==types::Tag.instance_selection&&self_.private_enabled { let mapped,e=self_.private_ctx.physical(identity,true); if e!=Error.none { return 0,e; } identity=mapped; }
   value=Node {tag:original.tag,a:identity.unit,b:identity.decl,c:span.start};
  },
  array,list,cursor,resolver=>{ let id,error=self_.projectType(original.a,depth+1); if error!=Error.none { return 0,error; } value=Node {tag:original.tag,a:id}; },
  provider=>{ let id,error=self_.projectType(original.a,depth+1); if error!=Error.none { return 0,error; } let row,e=self_.projectRow(original.c,depth+1); if e!=Error.none { return 0,e; } value=Node {tag:original.tag,a:id,c:row}; },
  state_provider=>{ let a,error=self_.projectType(original.a,depth+1); if error!=Error.none { return 0,error; } let b,e=self_.projectType(original.b,depth+1); if e!=Error.none { return 0,e; } let c,e2=self_.projectType(original.c,depth+1); if e2!=Error.none { return 0,e2; } value=Node {tag:types::Tag.state_provider,a:a,b:b,c:c}; },
  _=>{},
 }
 let id,error=self_.addType(value); if error!=Error.none { return 0,error; } self_.type_map[source]=id; if original.tag==types::Tag.variable { self_.variable_map[original.a]=id; } return id,Error.none;
}
recursive fn projectRowVariable<C>(self_: Projector<C>&,variable: u32) -> u32,Error { let formal=types::rowKeyFormal(variable); if formal.present { let id,error=self_.projectType(formal.value,0); if error!=Error.none { return 0,error; } let key,e=types::formalRowKey(id); if e!=Error.none { return 0,Error.dependency_limit; } return key,Error.none; } if variable>=self_.effect_variable_map.len { return 0,Error.dependency_limit; } if self_.effect_variable_map[variable]!=0 { return self_.effect_variable_map[variable]-1,Error.none; } if self_.effect_variable_count==0xffffffff { return 0,Error.dependency_limit; } let id=self_.effect_variable_count; self_.effect_variable_count++; self_.effect_variable_map[variable]=id+1; return id,Error.none; }
recursive fn projectOperation<C>(self_: Projector<C>&,label: u32,depth: i64) -> u32,Error {
 if depth>=1024||label==0||label>=self_.effect_operation_map.len { return 0,Error.dependency_limit; } if self_.effect_operation_map[label]!=0 { return self_.effect_operation_map[label],Error.none; } let source=self_.checked.types.operations.items[label]; var instance=source.instance; if instance.unit!=0 { if !self_.private_enabled { return 0,Error.dependency_limit; } let identity,error=self_.private_ctx.physical(instance,false); if error!=Error.none { return 0,error; } instance=identity; } else if instance.decl!=0 { let id,error=self_.projectType(instance.decl,depth+1); if error!=Error.none { return 0,error; } instance.decl=id; }
 let src_args=self_.checked.types.list(source.arguments);
 var arguments=List {};
 if src_args.len<=8 {
  var sbuf:u32[8]=[0;8];
  for argument,i in src_args { let id,error=self_.projectType(argument,depth+1); if error!=Error.none { return 0,error; } sbuf[i]=id; }
  let sp,error=self_.saveTypes(sbuf[..src_args.len]); if error!=Error.none { return 0,error; }
  arguments=sp;
 } else {
  var values=Words {};
  for argument in src_args { let id,error=self_.projectType(argument,depth+1); if error!=Error.none { values.deinit(); return 0,error; } let appended=values.push(id); if appended!=Error.none { values.deinit(); return 0,appended; } }
  let sp,error=self_.saveTypes(values.items); values.deinit(); if error!=Error.none { return 0,error; }
  arguments=sp;
 }
 if self_.effect_operations.len==0xffffffff { return 0,Error.dependency_limit; }
 let id=self_.effect_operations.len as u32;
 let appended=self_.effect_operations.push(types::Operation {source.identity,arguments,instance}); if appended!=Error.none { return 0,appended; }
 self_.effect_operation_map[label]=id; return id,Error.none;
}
recursive fn projectRow<C>(self_: Projector<C>&,source: u32,depth: i64) -> u32,Error {
 if source==0 { return 0,Error.none; } if depth>=1024||source>=self_.effect_row_map.len { return 0,Error.dependency_limit; } if self_.effect_row_map[source]!=0 { return self_.effect_row_map[source]-1,Error.none; }
 let original=self_.checked.types.effects.node(source);
 let src_labels=self_.checked.types.effects.list(original.labels);
 var tail=effects::Tail.closed;
 match original.tail {
  closed=>{},
  variable variable=>{ let id,error=self_.projectRowVariable(variable.value); if error!=Error.none { return 0,error; } tail=effects::Tail.variable {id}; },
  parameter parameter=>{ tail=effects::Tail.parameter {parameter.value}; },
  formal formal=>{ let id,error=self_.projectType(formal.value,depth+1); if error!=Error.none { return 0,error; } tail=effects::Tail.formal {id}; },
 }
 if src_labels.len==0 {
  if tail==effects::Tail.closed { self_.effect_row_map[source]=1; return 0,Error.none; }
  if self_.effect_rows.len==0xffffffff { return 0,Error.dependency_limit; }
  let start=self_.effect_labels.len as u32;
  let id=self_.effect_rows.len as u32;
  let row=self_.effect_rows.push(effects::Row {labels:effects::List {start,0},tail:tail}); if row!=Error.none { return 0,row; }
  self_.effect_row_map[source]=id+1; return id,Error.none;
 }
 if src_labels.len<=8 {
  var sbuf:u32[8]=[0;8];
  for label,i in src_labels { let id,error=self_.projectOperation(label,depth+1); if error!=Error.none { return 0,error; } sbuf[i]=id; }
  if self_.effect_rows.len==0xffffffff||src_labels.len>0xffffffff-self_.effect_labels.len { return 0,Error.dependency_limit; }
  let start=self_.effect_labels.len as u32;
  let appended=self_.effect_labels.append(sbuf[..src_labels.len]); if appended!=Error.none { return 0,appended; }
  let id=self_.effect_rows.len as u32;
  let row=self_.effect_rows.push(effects::Row {labels:effects::List {start,src_labels.len as u32},tail:tail}); if row!=Error.none { return 0,row; }
  self_.effect_row_map[source]=id+1; return id,Error.none;
 }
 var labels=Words {};
 for label in src_labels { let id,error=self_.projectOperation(label,depth+1); if error!=Error.none { labels.deinit(); return 0,error; } let appended=labels.push(id); if appended!=Error.none { labels.deinit(); return 0,appended; } }
 if self_.effect_rows.len==0xffffffff||labels.len>0xffffffff-self_.effect_labels.len { labels.deinit(); return 0,Error.dependency_limit; }
 let start=self_.effect_labels.len as u32;
 let appended=self_.effect_labels.append(labels.items); if appended!=Error.none { labels.deinit(); return 0,appended; }
 let id=self_.effect_rows.len as u32;
 let row=self_.effect_rows.push(effects::Row {labels:effects::List {start,labels.len as u32},tail:tail}); labels.deinit(); if row!=Error.none { return 0,row; }
 self_.effect_row_map[source]=id+1; return id,Error.none;
}
fn projectRowVariableList<C>(self_: Projector<C>&,source: List) -> List,Error {
 let src=self_.checked.types.list(source);
 if src.len==0 { return List {self_.type_extra.len as u32,0},Error.none; }
 if src.len<=16 {
  var sbuf:u32[16]=[0;16];
  for v,i in src { let id,e=self_.projectRowVariable(v); if e!=Error.none { return List {},e; } sbuf[i]=id; }
  return self_.saveTypes(sbuf[..src.len]);
 }
 var values=Words {};
 for v in src { let id,e=self_.projectRowVariable(v); if e!=Error.none { values.deinit(); return List {},e; } let ap=values.push(id); if ap!=Error.none { values.deinit(); return List {},ap; } }
 let res,err=self_.saveTypes(values.items); values.deinit(); return res,err;
}
fn projectScheme<C>(self_: Projector<C>&,scheme: types::Scheme) -> types::Scheme,Error {
 let root,error=self_.projectType(scheme.root,0); if error!=Error.none { return types::Scheme {},error; }
 let span,e=self_.projectedList(scheme.variables); if e!=Error.none { return types::Scheme {},e; }
 let row_span,e2=self_.projectRowVariableList(scheme.row_variables); if e2!=Error.none { return types::Scheme {},e2; }
 let closed_span,e3=self_.projectRowVariableList(scheme.closed_rows); if e3!=Error.none { return types::Scheme {},e3; }
 let start=self_.obligations.len as u32;
 for value in self_.checked.obligations[scheme.obligations.start..scheme.obligations.start+scheme.obligations.len] {
  var projected=types::Obligation {ty:0,kind:value.kind,source:0,name:value.name,operator:value.operator,identity:value.identity,explicit:value.explicit,qualification_span:value.qualification_span,qualification_unit:value.qualification_unit};
  if projected.kind==types::ObligationKind.callee_use && self_.binding_remap.len!=0 && (projected.identity.unit==0 || projected.identity.unit==self_.checked.unit) && (projected.identity.decl as i64)<self_.binding_remap.len { projected.identity.decl=self_.binding_remap[projected.identity.decl]; }
  let ty,oe=self_.projectType(value.ty,0); if oe!=Error.none { return types::Scheme {},oe; } projected.ty=ty;
  let result,oe2=self_.projectType(value.result,0); if oe2!=Error.none { return types::Scheme {},oe2; } projected.result=result;
  let other,oe3=self_.projectType(value.other,0); if oe3!=Error.none { return types::Scheme {},oe3; } projected.other=other;
  let signature,oe4=self_.projectType(value.signature,0); if oe4!=Error.none { return types::Scheme {},oe4; } projected.signature=signature;
  let appended=self_.obligations.push(projected); if appended!=Error.none { return types::Scheme {},appended; }
 }
 let generative,e4=self_.projectedList(scheme.generative); if e4!=Error.none { return types::Scheme {},e4; }
 return types::Scheme { root:root, variables:span, row_variables:row_span, closed_rows:closed_span, obligations:List {start,(self_.obligations.len-start) as u32}, generative:generative },Error.none;
}
fn projectedList<C>(self_: Projector<C>&,source: List) -> List,Error {
 let src=self_.checked.types.list(source);
 if src.len==0 { return List {self_.type_extra.len as u32,0},Error.none; }
 if src.len<=16 {
  var sbuf:u32[16]=[0;16];
  for id,i in src { let mapped,error=self_.projectType(id,0); if error!=Error.none { return List {},error; } sbuf[i]=mapped; }
  return self_.saveTypes(sbuf[..src.len]);
 }
 var values=Words {};
 for id in src { let mapped,error=self_.projectType(id,0); if error!=Error.none { values.deinit(); return List {},error; } let appended=values.push(mapped); if appended!=Error.none { values.deinit(); return List {},appended; } }
 let res,err=self_.saveTypes(values.items); values.deinit(); return res,err;
}
fn copiedList<C>(self_: Projector<C>&,source: List) -> List,Error { return self_.saveTypes(self_.checked.types.list(source)); }
recursive fn parameterPattern<C>(self_: Projector<C>&,id: u32,depth: i64) -> u32,Error {
 if depth>=256 { return 0,Error.dependency_limit; } let known=maps::get(self_.pattern_map,id); if known { return known,Error.none; } let source=self_.checked.parameter_patterns.node(id); var result=source;
 if source.kind==squid_check_parameter_patterns::Kind.binding { let mapped,error=self_.projectType(source.a,0); if error!=Error.none { return 0,error; } result.a=mapped; }
 else if source.kind==squid_check_parameter_patterns::Kind.record && source.b<=8 {
  var sbuf:u32[16]=[0;16];
  for index in 0..source.b { let field=self_.checked.parameter_patterns.field(source,index); let mapped,error=self_.parameterPattern(field.pattern,depth+1); if error!=Error.none { return 0,error; } sbuf[index*2]=field.name; sbuf[index*2+1]=mapped; }
  result.a=self_.pattern_extra.len as u32; let appended=self_.pattern_extra.append(sbuf[..source.b*2]); if appended!=Error.none { return 0,appended; }
 } else if source.kind!=squid_check_parameter_patterns::Kind.record && source.b<=16 {
  var sbuf:u32[16]=[0;16];
  for child,i in self_.checked.parameter_patterns.list(List {source.a,source.b}) { let mapped,error=self_.parameterPattern(child,depth+1); if error!=Error.none { return 0,error; } sbuf[i]=mapped; }
  result.a=self_.pattern_extra.len as u32; let appended=self_.pattern_extra.append(sbuf[..source.b]); if appended!=Error.none { return 0,appended; }
 } else {
  var children=Words {};
  if source.kind==squid_check_parameter_patterns::Kind.record { for index in 0..source.b { let field=self_.checked.parameter_patterns.field(source,index); let mapped,error=self_.parameterPattern(field.pattern,depth+1); if error!=Error.none { children.deinit(); return 0,error; } let appended=children.append([field.name,mapped]); if appended!=Error.none { children.deinit(); return 0,appended; } } }
  else { for child in self_.checked.parameter_patterns.list(List {source.a,source.b}) { let mapped,error=self_.parameterPattern(child,depth+1); if error!=Error.none { children.deinit(); return 0,error; } let appended=children.push(mapped); if appended!=Error.none { children.deinit(); return 0,appended; } } }
  result.a=self_.pattern_extra.len as u32; let appended=self_.pattern_extra.append(children.items); children.deinit(); if appended!=Error.none { return 0,appended; }
 }
 let index=self_.pattern_nodes.len as u32; let appended=self_.pattern_nodes.push(result); if appended!=Error.none { return 0,appended; } maps::insert(self_.pattern_map,id,index,pattern_slots); return index,Error.none;
}
fn parameterPatterns<C>(self_: Projector<C>&,source: List) -> List,Error {
 let src=self_.checked.parameter_patterns.list(source);
 if src.len==0 { return List {self_.pattern_extra.len as u32,0},Error.none; }
 if src.len<=16 {
  var sbuf:u32[16]=[0;16];
  for id,i in src { let mapped,error=self_.parameterPattern(id,0); if error!=Error.none { return List {},error; } sbuf[i]=mapped; }
  let start=self_.pattern_extra.len as u32; let appended=self_.pattern_extra.append(sbuf[..src.len]); if appended!=Error.none { return List {},appended; }
  return List {start,src.len as u32},Error.none;
 }
 var nodes=Words {};
 for id in src { let mapped,error=self_.parameterPattern(id,0); if error!=Error.none { nodes.deinit(); return List {},error; } let appended=nodes.push(mapped); if appended!=Error.none { nodes.deinit(); return List {},appended; } }
 let start=self_.pattern_extra.len as u32; let appended=self_.pattern_extra.append(nodes.items); let nlen=nodes.len as u32; nodes.deinit(); if appended!=Error.none { return List {},appended; }
 return List {start,nlen},Error.none;
}
fn publishGraph<C>(self_: Projector<C>&,owner: Owner&) -> Graph,Error {
 let nodes,error=owner.copy(self_.type_nodes.items); if error!=Error.none { return default<Graph>(),error; } let extra,e=owner.copy(self_.type_extra.items); if e!=Error.none { return default<Graph>(),e; } let rows,e2=owner.copy(self_.effect_rows.items); if e2!=Error.none { return default<Graph>(),e2; } let labels,e3=owner.copy(self_.effect_labels.items); if e3!=Error.none { return default<Graph>(),e3; } let operations,e4=owner.copy(self_.effect_operations.items); if e4!=Error.none { return default<Graph>(),e4; } return Graph {nodes,extra,rows,labels,operations,self_.effect_variable_count},Error.none;
}
fn deinit(owner: OwnedInterface&) { payload::deinit(owner); }
type SchemeSummary=squid_check_check::SchemeSummary;
struct ProjectedSchemeSummary { binding:u32, summary:SchemeSummary }
fn freeze(tree: const Tree&,checked: const Checked&) -> OwnedInterface,Error {
 var summaries:ProjectedSchemeSummary[>..]=[];
 return freezeMode(tree,checked,false,false,summaries);
}
fn freezePrincipal(tree: const Tree&,checked: const Checked&) -> OwnedInterface,Error {
 var summaries:ProjectedSchemeSummary[>..]=[];
 return freezeMode(tree,checked,true,false,summaries);
}
fn freezePersistent(tree:const Tree&,checked:const Checked&,summaries:ProjectedSchemeSummary[>..]&,ready:const u8[:]=default<const u8[:]>(),omitted:const u32[:]=default<const u32[:]>()) -> OwnedInterface,Error {
 return freezeMode(tree,checked,true,true,summaries,ready,omitted);
}
fn projectSchemeSummary<C>(projector:Projector<C>&,source:SchemeSummary)->SchemeSummary,Error {
 var value=source;
 let variables,error=projector.projectedList(source.public_variables);
 if error!=Error.none {return value,error;}
 value.public_variables=variables;
 let public_rows,error=projector.projectRowVariableList(source.public_rows);
 if error!=Error.none {return value,error;}
 value.public_rows=public_rows;
 // These arrays hold positional flags and must not be remapped as type IDs.
 let inputs,error=projector.saveTypes(projector.checked.types.list(source.public_inputs));
 if error!=Error.none {return value,error;}
 value.public_inputs=inputs;
 let outputs,error=projector.saveTypes(projector.checked.types.list(source.public_outputs));
 if error!=Error.none {return value,error;}
 value.public_outputs=outputs;
 let requirements,error=projector.saveTypes(projector.checked.types.list(source.requirement_variables));
 if error!=Error.none {return value,error;}
 value.requirement_variables=requirements;
 let row_requirements,error=projector.saveTypes(projector.checked.types.list(source.requirement_rows));
 if error!=Error.none {return value,error;}
 value.requirement_rows=row_requirements;
 return value,Error.none;
}
reusable[] var private_flags: bool[>..]=[];
fn projectPredicate<C>(projector: Projector<C>&,source: types::Obligation) -> types::Obligation,Error { var value=source; let ty,error=projector.projectType(source.ty,0); if error!=Error.none { return default<types::Obligation>(),error; } value.ty=ty; let other,e=projector.projectType(source.other,0); if e!=Error.none { return default<types::Obligation>(),e; } value.other=other; let result,e2=projector.projectType(source.result,0); if e2!=Error.none { return default<types::Obligation>(),e2; } value.result=result; let signature,e3=projector.projectType(source.signature,0); if e3!=Error.none { return default<types::Obligation>(),e3; } value.signature=signature; value.source=0; return value,Error.none; }
fn freezeMode(tree: const Tree&,checked: const Checked&,principal_only: bool,publish_summaries:bool,summaries:ProjectedSchemeSummary[>..]&,ready:const u8[:]=default<const u8[:]>(),omitted:const u32[:]=default<const u32[:]>()) -> OwnedInterface,Error {
 var projector=Projector<NoPrivate> {private_ctx:NoPrivate {},allow_rank:principal_only,checked:checked,tree:tree};  let initialized=projector.initialize(); if initialized!=Error.none { let __cleanup_result_81_0: OwnedInterface = default<OwnedInterface>(); let __cleanup_result_81_1: Error = initialized; { projector.deinit(); } return __cleanup_result_81_0, __cleanup_result_81_1; } var owner,error=payload::init(); if error!=Error.none { let __cleanup_result_82_0: OwnedInterface = default<OwnedInterface>(); let __cleanup_result_82_1: Error = error; { projector.deinit(); } return __cleanup_result_82_0, __cleanup_result_82_1; } var alive=true;  var result=default<Interface>(); result.unit=checked.unit;
 var retained: bool[:]=default<bool[:]>(); var binding_count=checked.bindings.len;
 var compact_src: u32[>..]=[];
 if principal_only {
  retained=private_flags.alloc_slice(checked.bindings.len);
  // An early packet preserves the complete namespace and stable binding
  // slots. A zero scheme root means the consumer must request the final view.
  for old,index in checked.bindings {
   let offered=ready.len==0 || (index<ready.len && ready[index]!=0);
   retained[index]=(old.kind==iface::Kind.global && !old.private && offered) ||
                   (!publish_summaries && old.kind==iface::Kind.external);
  }
  for method in checked.associated {
   if method.binding==0 { continue; }
   let old=checked.bindings[method.binding];
   if ready.len==0 && !old.private && (!publish_summaries || !old.external.present) { retained[method.binding]=true; }
  }
  // Something that stays can still require an omitted binding below.
  for binding in omitted {retained[binding]=false;}
  if publish_summaries {
   for old in checked.member_templates { if ready.len==0 && !checked.bindings[old.binding].private { retained[old.binding]=true; } }
   var changed=true;
   while changed {
    changed=false;
    for old,index in checked.bindings {
     if !retained[index] { continue; }
     let range=old.scheme.obligations;
     for goal in checked.obligations[range.start..range.start+range.len] {
      if goal.kind==types::ObligationKind.callee_use && goal.identity.decl<retained.len && !retained[goal.identity.decl] {
       retained[goal.identity.decl]=true; changed=true;
      }
     }
    }
   }
   // Keep header bindings (globals/associated/impl/member templates) at their
   // exact stable indices, and compact any lazily-imported external callee_use
   // targets right after them in canonical (unit, binding) order so body-local
   // binding edits never shift the persistent interface packet.
   var header_count:i64=0;
   for old,index in checked.bindings {
    if old.kind==iface::Kind.global { header_count=index+1; }
   }
   for method in checked.associated {
    if method.binding==0 { continue; }
    let old=checked.bindings[method.binding];
    if !old.private && !old.external.present { let need=(method.binding as i64)+1; if need>header_count { header_count=need; } }
   }
   for old in checked.implementation_members { if old.target.binding!=0 && (old.target.unit==0||old.target.unit==checked.unit) { let need=(old.target.binding as i64)+1; if need>header_count { header_count=need; } } }
   for old in checked.member_templates { if !checked.bindings[old.binding].private { let need=(old.binding as i64)+1; if need>header_count { header_count=need; } } }
   if header_count==0 && checked.bindings.len>0 { header_count=1; }
   if header_count>checked.bindings.len { header_count=checked.bindings.len; }
   var tail_externals: u32[>..]=[];
   for index in header_count..checked.bindings.len {
    if retained[index] { tail_externals.push(index as u32); }
   }
   // Canonical order by (external.unit, external.binding) so callee encounter
   // order inside edited bodies does not perturb the packet.
   for i in 1..tail_externals.len {
    let key_idx=tail_externals[i];
    let kb=checked.bindings[key_idx];
    var ku:u32=0; var kbi:u32=key_idx;
    if kb.external.present { ku=kb.external.value.unit; kbi=kb.external.value.binding; }
    var j=i;
    while j>0 {
     let prev_idx=tail_externals[j-1];
     let pb=checked.bindings[prev_idx];
     var pu:u32=0; var pbi:u32=prev_idx;
     if pb.external.present { pu=pb.external.value.unit; pbi=pb.external.value.binding; }
     if pu<ku || (pu==ku && pbi<=kbi) { break; }
     tail_externals[j]=prev_idx;
     j-=1;
    }
    tail_externals[j]=key_idx;
   }
   projector.binding_remap=allocateMap(checked.bindings.len);
   for i in 0..header_count {
    projector.binding_remap[i]=i as u32;
    compact_src.push(i as u32);
   }
   for old_idx,k in tail_externals {
    let mapped=(header_count+k) as u32;
    projector.binding_remap[old_idx]=mapped;
    compact_src.push(old_idx);
   }
   binding_count=compact_src.len;
  }
 }
 let bindings,binding_error=payload::alloc<iface::Binding>(owner,binding_count); if binding_error!=Error.none { let __cleanup_result_83_0: OwnedInterface = default<OwnedInterface>(); let __cleanup_result_83_1: Error = binding_error; { private_flags.free_slice(retained); } { if alive { owner.deinit(); } } { projector.deinit(); } return __cleanup_result_83_0, __cleanup_result_83_1; } result.bindings=bindings;
 for out_index in 0..binding_count {
  var index=out_index;
  if compact_src.len!=0 { index=compact_src[out_index] as i64; }
  let old=checked.bindings[index];
  if !principal_only||retained[index] {
   var parameters=old.capability_parameters;
   if old.external.present { parameters=squid_check_capability_flow::Parameters {}; }
   // The inference type may still contain unfinished rows. Early readers
   // use the generalized scheme and never the producer's inference type.
   let root=if ready.len!=0 {old.scheme.root} else {old.ty};
   let ty,error=projector.projectType(root,0); if error!=Error.none { let __cleanup_result_86_0: OwnedInterface = default<OwnedInterface>(); let __cleanup_result_86_1: Error = error; { private_flags.free_slice(retained); } { if alive { owner.deinit(); } } { projector.deinit(); } return __cleanup_result_86_0, __cleanup_result_86_1; } let scheme,e=projector.projectScheme(old.scheme); if e!=Error.none { let __cleanup_result_87_0: OwnedInterface = default<OwnedInterface>(); let __cleanup_result_87_1: Error = e; { private_flags.free_slice(retained); } { if alive { owner.deinit(); } } { projector.deinit(); } return __cleanup_result_87_0, __cleanup_result_87_1; } bindings[out_index]=iface::Binding {capability_parameters:parameters,private:old.private,name:old.name,kind:old.kind,named_function:old.named_function,ty:ty,scheme:scheme,external:old.external};
  } else if publish_summaries && old.external.present && !old.private { bindings[out_index]=iface::Binding {private:false,name:0,kind:old.kind,named_function:old.named_function,ty:0,scheme:types::Scheme {},external:old.external};
  } else { bindings[out_index]=iface::Binding {private:old.private,name:0,kind:old.kind,named_function:false,ty:0,scheme:types::Scheme {},external:squid_support::none<iface::ExternalTarget>()}; }
 }
 let nominals,nominal_error=payload::alloc<iface::Nominal>(owner,checked.nominals.len); if nominal_error!=Error.none { let __cleanup_result_90_0: OwnedInterface = default<OwnedInterface>(); let __cleanup_result_90_1: Error = nominal_error; { private_flags.free_slice(retained); } { if alive { owner.deinit(); } } { projector.deinit(); } return __cleanup_result_90_0, __cleanup_result_90_1; } result.nominals=nominals;
 for old,index in checked.nominals { var value=old; value.declaration=0;
  if principal_only&&old.private { value.storage=squid_backend_opaque_storage::Storage {}; value.name=0; value.parameters=List {}; value.variables=List {}; value.patterns=List {}; value.parameter_names=List {}; value.constructors=List {}; value.alias=0; value.alias_rows=List {}; nominals[index]=value; continue; }
  if publish_summaries && old.identity.unit!=0 && old.identity.unit!=checked.unit && !old.is_opaque && old.alias==0 && old.constructors.len!=0 {
   value.parameters=List {}; value.variables=List {}; value.patterns=List {}; value.parameter_names=List {}; value.alias=0; value.alias_rows=List {};
   let constructors,e6=projector.copiedList(old.constructors); if e6!=Error.none { private_flags.free_slice(retained); if alive { owner.deinit(); } projector.deinit(); return default<OwnedInterface>(),e6; } value.constructors=constructors; nominals[index]=value; continue;
  }
  let alias,error=projector.projectType(old.alias,0); if error!=Error.none { private_flags.free_slice(retained); if alive { owner.deinit(); } projector.deinit(); return default<OwnedInterface>(),error; } value.alias=alias;
  let rows,e=projector.projectRowVariableList(old.alias_rows); if e!=Error.none { private_flags.free_slice(retained); if alive { owner.deinit(); } projector.deinit(); return default<OwnedInterface>(),e; } value.alias_rows=rows;
  let parameters,e2=projector.projectedList(old.parameters); if e2!=Error.none { private_flags.free_slice(retained); if alive { owner.deinit(); } projector.deinit(); return default<OwnedInterface>(),e2; } value.parameters=parameters;
  let variables,e3=projector.projectedList(old.variables); if e3!=Error.none { private_flags.free_slice(retained); if alive { owner.deinit(); } projector.deinit(); return default<OwnedInterface>(),e3; } value.variables=variables;
  let names,e4=projector.copiedList(old.parameter_names); if e4!=Error.none { private_flags.free_slice(retained); if alive { owner.deinit(); } projector.deinit(); return default<OwnedInterface>(),e4; } value.parameter_names=names;
  let patterns,e5=projector.parameterPatterns(old.patterns); if e5!=Error.none { private_flags.free_slice(retained); if alive { owner.deinit(); } projector.deinit(); return default<OwnedInterface>(),e5; } value.patterns=patterns;
  value.constructors=List {}; if !principal_only||!old.is_opaque { let constructors,e6=projector.copiedList(old.constructors); if e6!=Error.none { private_flags.free_slice(retained); if alive { owner.deinit(); } projector.deinit(); return default<OwnedInterface>(),e6; } value.constructors=constructors; } nominals[index]=value;
 }
 let constructors,constructor_error=payload::alloc<iface::Constructor>(owner,checked.constructors.len); if constructor_error!=Error.none { let __cleanup_result_100_0: OwnedInterface = default<OwnedInterface>(); let __cleanup_result_100_1: Error = constructor_error; { private_flags.free_slice(retained); } { if alive { owner.deinit(); } } { projector.deinit(); } return __cleanup_result_100_0, __cleanup_result_100_1; } result.constructors=constructors; for old,index in checked.constructors { var value=old;
  // The worker can ask the defining module for the complete signature when
  // a consumer imports this type. Standalone dependency archives are complete.
  if publish_summaries && old.nominal!=0 && old.identity.unit!=0 && old.identity.unit!=checked.unit {
   let family=checked.nominals[old.nominal];
   if !family.private && !family.is_opaque && family.alias==0 {
    value.deferred_result=false;
    value.scheme=types::Scheme {root:iface::forwarded_constructor,..};
    value.payload=0;
    constructors[index]=value;
    continue;
   }
  }
  if principal_only&&old.private { value.name=0; value.scheme=types::Scheme {}; value.payload=0; constructors[index]=value; continue; } let scheme,error=projector.projectScheme(old.scheme); if error!=Error.none { let __cleanup_result_101_0: OwnedInterface = default<OwnedInterface>(); let __cleanup_result_101_1: Error = error; { private_flags.free_slice(retained); } { if alive { owner.deinit(); } } { projector.deinit(); } return __cleanup_result_101_0, __cleanup_result_101_1; } value.scheme=scheme; let payload,e=projector.projectType(old.payload,0); if e!=Error.none { let __cleanup_result_102_0: OwnedInterface = default<OwnedInterface>(); let __cleanup_result_102_1: Error = e; { private_flags.free_slice(retained); } { if alive { owner.deinit(); } } { projector.deinit(); } return __cleanup_result_102_0, __cleanup_result_102_1; } value.payload=payload; constructors[index]=value; }
 let families,family_error=payload::alloc<iface::EffectFamily>(owner,checked.effect_families.len); if family_error!=Error.none { let __cleanup_result_103_0: OwnedInterface = default<OwnedInterface>(); let __cleanup_result_103_1: Error = family_error; { private_flags.free_slice(retained); } { if alive { owner.deinit(); } } { projector.deinit(); } return __cleanup_result_103_0, __cleanup_result_103_1; } result.effect_families=families; for old,index in checked.effect_families { var value=old; if principal_only&&old.private { value.name=0; value.parameters=List {}; value.variables=List {}; value.patterns=List {}; value.parameter_names=List {}; value.operations=List {}; families[index]=value; continue; } let parameters,error=projector.projectedList(old.parameters); if error!=Error.none { let __cleanup_result_104_0: OwnedInterface = default<OwnedInterface>(); let __cleanup_result_104_1: Error = error; { private_flags.free_slice(retained); } { if alive { owner.deinit(); } } { projector.deinit(); } return __cleanup_result_104_0, __cleanup_result_104_1; } value.parameters=parameters; let variables,e=projector.projectedList(old.variables); if e!=Error.none { let __cleanup_result_105_0: OwnedInterface = default<OwnedInterface>(); let __cleanup_result_105_1: Error = e; { private_flags.free_slice(retained); } { if alive { owner.deinit(); } } { projector.deinit(); } return __cleanup_result_105_0, __cleanup_result_105_1; } value.variables=variables; let names,e2=projector.copiedList(old.parameter_names); if e2!=Error.none { let __cleanup_result_106_0: OwnedInterface = default<OwnedInterface>(); let __cleanup_result_106_1: Error = e2; { private_flags.free_slice(retained); } { if alive { owner.deinit(); } } { projector.deinit(); } return __cleanup_result_106_0, __cleanup_result_106_1; } value.parameter_names=names; let patterns,e3=projector.parameterPatterns(old.patterns); if e3!=Error.none { let __cleanup_result_107_0: OwnedInterface = default<OwnedInterface>(); let __cleanup_result_107_1: Error = e3; { private_flags.free_slice(retained); } { if alive { owner.deinit(); } } { projector.deinit(); } return __cleanup_result_107_0, __cleanup_result_107_1; } value.patterns=patterns; let operations,e4=projector.copiedList(old.operations); if e4!=Error.none { let __cleanup_result_108_0: OwnedInterface = default<OwnedInterface>(); let __cleanup_result_108_1: Error = e4; { private_flags.free_slice(retained); } { if alive { owner.deinit(); } } { projector.deinit(); } return __cleanup_result_108_0, __cleanup_result_108_1; } value.operations=operations; families[index]=value; }
 let templates,template_error=payload::alloc<iface::EffectTemplate>(owner,checked.effect_templates.len); if template_error!=Error.none { let __cleanup_result_109_0: OwnedInterface = default<OwnedInterface>(); let __cleanup_result_109_1: Error = template_error; { private_flags.free_slice(retained); } { if alive { owner.deinit(); } } { projector.deinit(); } return __cleanup_result_109_0, __cleanup_result_109_1; } result.effect_templates=templates; for old,index in checked.effect_templates { var value=old; if principal_only&&checked.effect_families[old.family].private { value.name=0; value.parameter=0; value.result=0; templates[index]=value; continue; } let parameter,error=projector.projectType(old.parameter,0); if error!=Error.none { let __cleanup_result_110_0: OwnedInterface = default<OwnedInterface>(); let __cleanup_result_110_1: Error = error; { private_flags.free_slice(retained); } { if alive { owner.deinit(); } } { projector.deinit(); } return __cleanup_result_110_0, __cleanup_result_110_1; } value.parameter=parameter; let result,e=projector.projectType(old.result,0); if e!=Error.none { let __cleanup_result_111_0: OwnedInterface = default<OwnedInterface>(); let __cleanup_result_111_1: Error = e; { private_flags.free_slice(retained); } { if alive { owner.deinit(); } } { projector.deinit(); } return __cleanup_result_111_0, __cleanup_result_111_1; } value.result=result; templates[index]=value; }
 var associated: iface::Associated[>..]=[];
 for method in checked.associated {
  if method.binding==0 { associated.push(method); continue; }
  let old=checked.bindings[method.binding];
  if principal_only&&old.private { continue; }
  var mapped=method;
  if publish_summaries && old.external.present {
   mapped.target=old.external.value;
   if !retained[method.binding] { mapped.binding=0; }
   else if projector.binding_remap.len!=0 { mapped.binding=projector.binding_remap[method.binding]; }
  } else if projector.binding_remap.len!=0 {
   mapped.binding=projector.binding_remap[method.binding];
  }
  associated.push(mapped);
 }
 let methods,method_error=owner.copy(associated); if method_error!=Error.none { private_flags.free_slice(retained); if alive { owner.deinit(); } projector.deinit(); return default<OwnedInterface>(),method_error; } result.associated=methods;
 let contracts,contract_error=payload::alloc<iface::Contract>(owner,checked.contracts.len); if contract_error!=Error.none { private_flags.free_slice(retained); if alive { owner.deinit(); } projector.deinit(); return default<OwnedInterface>(),contract_error; } result.contracts=contracts;
 var cmems: iface::ContractMember[>..]=[];
 var cpreds: types::Obligation[>..]=[];
 for old,index in checked.contracts { var value=old; value.declaration=0;
  if principal_only&&old.private { value.name=0; value.parameters=List {}; value.variables=List {}; value.patterns=List {}; value.parameter_names=List {}; value.row_variables=List {}; value.row_parameter_names=List {}; value.row_parameters=List {}; value.predicates=List {}; value.members=List {}; value.requires_implementation=false; contracts[index]=value; continue; }
  if publish_summaries && old.identity.unit!=0 && old.identity.unit!=checked.unit {
   value.declaration=iface::forwarded_constructor;
   value.parameters=List {}; value.variables=List {}; value.patterns=List {}; value.parameter_names=List {}; value.row_variables=List {}; value.row_parameter_names=List {}; value.row_parameters=List {}; value.predicates=List {}; value.members=List {};
   contracts[index]=value; continue;
  }
  let parameters,error=projector.projectedList(old.parameters); if error!=Error.none { private_flags.free_slice(retained); if alive { owner.deinit(); } projector.deinit(); return default<OwnedInterface>(),error; } value.parameters=parameters;
  let variables,e=projector.projectedList(old.variables); if e!=Error.none { private_flags.free_slice(retained); if alive { owner.deinit(); } projector.deinit(); return default<OwnedInterface>(),e; } value.variables=variables;
  let names,e2=projector.copiedList(old.parameter_names); if e2!=Error.none { private_flags.free_slice(retained); if alive { owner.deinit(); } projector.deinit(); return default<OwnedInterface>(),e2; } value.parameter_names=names;
  let patterns,e3=projector.parameterPatterns(old.patterns); if e3!=Error.none { private_flags.free_slice(retained); if alive { owner.deinit(); } projector.deinit(); return default<OwnedInterface>(),e3; } value.patterns=patterns;
  var rows=Words {};
  for row in checked.types.list(old.row_variables) { let id,er=projector.projectRowVariable(row); if er!=Error.none { rows.deinit(); private_flags.free_slice(retained); if alive { owner.deinit(); } projector.deinit(); return default<OwnedInterface>(),er; } let ap=rows.push(id); if ap!=Error.none { rows.deinit(); private_flags.free_slice(retained); if alive { owner.deinit(); } projector.deinit(); return default<OwnedInterface>(),ap; } }
  let row_variables,e4=projector.saveTypes(rows.items); if e4!=Error.none { rows.deinit(); private_flags.free_slice(retained); if alive { owner.deinit(); } projector.deinit(); return default<OwnedInterface>(),e4; } value.row_variables=row_variables;
  let row_names,e5=projector.copiedList(old.row_parameter_names); if e5!=Error.none { rows.deinit(); private_flags.free_slice(retained); if alive { owner.deinit(); } projector.deinit(); return default<OwnedInterface>(),e5; } value.row_parameter_names=row_names;
  rows.clear();
  for row in checked.types.list(old.row_parameters) { let id,er=projector.projectRow(row,0); if er!=Error.none { rows.deinit(); private_flags.free_slice(retained); if alive { owner.deinit(); } projector.deinit(); return default<OwnedInterface>(),er; } let ap=rows.push(id); if ap!=Error.none { rows.deinit(); private_flags.free_slice(retained); if alive { owner.deinit(); } projector.deinit(); return default<OwnedInterface>(),ap; } }
  let stored,e6=projector.saveTypes(rows.items); rows.deinit(); if e6!=Error.none { private_flags.free_slice(retained); if alive { owner.deinit(); } projector.deinit(); return default<OwnedInterface>(),e6; } value.row_parameters=stored;
  let mstart=cmems.len as u32;
  for cm in checked.contract_members[old.members.start..old.members.start+old.members.len] {
   var mv=cm; let root,me=projector.projectType(cm.root,0); if me!=Error.none { private_flags.free_slice(retained); if alive { owner.deinit(); } projector.deinit(); return default<OwnedInterface>(),me; } mv.root=root; cmems.push(mv);
  }
  value.members=List {mstart,old.members.len};
  let pstart=cpreds.len as u32;
  for cp in checked.contract_predicates[old.predicates.start..old.predicates.start+old.predicates.len] {
   let pv,pe=projectPredicate(projector,cp); if pe!=Error.none { private_flags.free_slice(retained); if alive { owner.deinit(); } projector.deinit(); return default<OwnedInterface>(),pe; } cpreds.push(pv);
  }
  value.predicates=List {pstart,old.predicates.len};
  contracts[index]=value;
 }
 let contract_members,contract_member_error=owner.copy(cmems); if contract_member_error!=Error.none { private_flags.free_slice(retained); if alive { owner.deinit(); } projector.deinit(); return default<OwnedInterface>(),contract_member_error; } result.contract_members=contract_members;
 let contract_predicates,predicate_error=owner.copy(cpreds); if predicate_error!=Error.none { private_flags.free_slice(retained); if alive { owner.deinit(); } projector.deinit(); return default<OwnedInterface>(),predicate_error; } result.contract_predicates=contract_predicates;
 let implementations,implementation_error=payload::alloc<iface::Implementation>(owner,checked.implementations.len); if implementation_error!=Error.none { private_flags.free_slice(retained); if alive { owner.deinit(); } projector.deinit(); return default<OwnedInterface>(),implementation_error; } result.implementations=implementations;
 var imems: iface::ImplementationMember[>..]=[];
 var ipreds: types::Obligation[>..]=[];
 for old,index in checked.implementations { var value=old; value.declaration=0;
  if principal_only&&old.private { value.name=0; value.head=List {}; value.variables=List {}; value.parameter_names=List {}; value.row_variables=List {}; value.row_parameter_names=List {}; value.row_parameters=List {}; value.predicates=List {}; value.members=List {}; implementations[index]=value; continue; }
  if publish_summaries && old.identity.unit!=0 && old.identity.unit!=checked.unit {
   value.declaration=iface::forwarded_constructor;
   value.head=List {}; value.variables=List {}; value.parameter_names=List {}; value.row_variables=List {}; value.row_parameter_names=List {}; value.row_parameters=List {}; value.predicates=List {}; value.members=List {};
   implementations[index]=value; continue;
  }
  let head,error=projector.projectedList(old.head); if error!=Error.none { private_flags.free_slice(retained); if alive { owner.deinit(); } projector.deinit(); return default<OwnedInterface>(),error; } value.head=head;
  let variables,e=projector.projectedList(old.variables); if e!=Error.none { private_flags.free_slice(retained); if alive { owner.deinit(); } projector.deinit(); return default<OwnedInterface>(),e; } value.variables=variables;
  let names,e2=projector.copiedList(old.parameter_names); if e2!=Error.none { private_flags.free_slice(retained); if alive { owner.deinit(); } projector.deinit(); return default<OwnedInterface>(),e2; } value.parameter_names=names;
  var rows=Words {};
  for row in checked.types.list(old.row_variables) { let id,er=projector.projectRowVariable(row); if er!=Error.none { rows.deinit(); private_flags.free_slice(retained); if alive { owner.deinit(); } projector.deinit(); return default<OwnedInterface>(),er; } let ap=rows.push(id); if ap!=Error.none { rows.deinit(); private_flags.free_slice(retained); if alive { owner.deinit(); } projector.deinit(); return default<OwnedInterface>(),ap; } }
  let row_variables,e3=projector.saveTypes(rows.items); if e3!=Error.none { rows.deinit(); private_flags.free_slice(retained); if alive { owner.deinit(); } projector.deinit(); return default<OwnedInterface>(),e3; } value.row_variables=row_variables;
  rows.clear();
  for row in checked.types.list(old.row_parameters) { let id,er=projector.projectRow(row,0); if er!=Error.none { rows.deinit(); private_flags.free_slice(retained); if alive { owner.deinit(); } projector.deinit(); return default<OwnedInterface>(),er; } let ap=rows.push(id); if ap!=Error.none { rows.deinit(); private_flags.free_slice(retained); if alive { owner.deinit(); } projector.deinit(); return default<OwnedInterface>(),ap; } }
  let row_parameters,e4=projector.saveTypes(rows.items); rows.deinit(); if e4!=Error.none { private_flags.free_slice(retained); if alive { owner.deinit(); } projector.deinit(); return default<OwnedInterface>(),e4; } value.row_parameters=row_parameters;
  let row_names,e5=projector.copiedList(old.row_parameter_names); if e5!=Error.none { private_flags.free_slice(retained); if alive { owner.deinit(); } projector.deinit(); return default<OwnedInterface>(),e5; } value.row_parameter_names=row_names;
  let mstart=imems.len as u32;
  for im in checked.implementation_members[old.members.start..old.members.start+old.members.len] {
   var mv=im; let root,me=projector.projectType(im.root,0); if me!=Error.none { private_flags.free_slice(retained); if alive { owner.deinit(); } projector.deinit(); return default<OwnedInterface>(),me; } mv.root=root; imems.push(mv);
  }
  value.members=List {mstart,old.members.len};
  let pstart=ipreds.len as u32;
  for ip in checked.implementation_predicates[old.predicates.start..old.predicates.start+old.predicates.len] {
   let pv,pe=projectPredicate(projector,ip); if pe!=Error.none { private_flags.free_slice(retained); if alive { owner.deinit(); } projector.deinit(); return default<OwnedInterface>(),pe; } ipreds.push(pv);
  }
  value.predicates=List {pstart,old.predicates.len};
  implementations[index]=value;
 }
 let implementation_members,member_error=owner.copy(imems); if member_error!=Error.none { private_flags.free_slice(retained); if alive { owner.deinit(); } projector.deinit(); return default<OwnedInterface>(),member_error; } result.implementation_members=implementation_members;
 let implementation_predicates,implementation_predicate_error=owner.copy(ipreds); if implementation_predicate_error!=Error.none { private_flags.free_slice(retained); if alive { owner.deinit(); } projector.deinit(); return default<OwnedInterface>(),implementation_predicate_error; } result.implementation_predicates=implementation_predicates;
 var member_templates: iface::MemberTemplate[>..]=[]; for old in checked.member_templates { if principal_only&&checked.bindings[old.binding].private { continue; } var value=old; let arguments,error=projector.projectedList(old.arguments); if error!=Error.none { private_flags.free_slice(retained); if alive { owner.deinit(); } projector.deinit(); return default<OwnedInterface>(),error; } value.arguments=arguments; member_templates.push(value); } let members,templates_error=owner.copy(member_templates); if templates_error!=Error.none { private_flags.free_slice(retained); if alive { owner.deinit(); } projector.deinit(); return default<OwnedInterface>(),templates_error; } result.member_templates=members;
 let pattern_nodes,patterns_error=owner.copy(projector.pattern_nodes.items); if patterns_error!=Error.none { private_flags.free_slice(retained); if alive { owner.deinit(); } projector.deinit(); return default<OwnedInterface>(),patterns_error; } let pattern_extra,pattern_extra_error=owner.copy(projector.pattern_extra.items); if pattern_extra_error!=Error.none { private_flags.free_slice(retained); if alive { owner.deinit(); } projector.deinit(); return default<OwnedInterface>(),pattern_extra_error; } result.patterns=squid_check_frozen_types::PatternGraph {pattern_nodes,pattern_extra}; let obligations,obligations_error=owner.copy(projector.obligations.items); if obligations_error!=Error.none { private_flags.free_slice(retained); if alive { owner.deinit(); } projector.deinit(); return default<OwnedInterface>(),obligations_error; } result.obligations=obligations;
 if publish_summaries {
  for out_index in 0..binding_count {
   let index=compact_src[out_index] as i64;
   let old=checked.bindings[index];
   if !retained[index] || !old.summary.shareable {continue;}
   let summary,error=projectSchemeSummary(projector,old.summary);
   if error!=Error.none {
    private_flags.free_slice(retained);
    owner.deinit();
    projector.deinit();
    return default<OwnedInterface>(),error;
   }
   summaries.push(ProjectedSchemeSummary{binding:out_index as u32,summary:summary});
  }
 }
 let graph,graph_error=projector.publishGraph(owner); if graph_error!=Error.none { private_flags.free_slice(retained); if alive { owner.deinit(); } projector.deinit(); return default<OwnedInterface>(),graph_error; } result.graph=graph; alive=false; private_flags.free_slice(retained); projector.deinit(); return OwnedInterface {result,owner},Error.none;
}
