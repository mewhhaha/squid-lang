// Chronological projection publishes independently owned source interfaces.
namespace squid_reuse_dependency_snapshot;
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
type Error=squid_error::Error;
type Tree=squid_parse_ast::Tree;
type Checked=squid_check_check::Checked;
type Node=squid_check_types::Node;
type Tag=squid_check_types::Tag;
type List=squid_check_types::List;
type Identity=squid_check_types::NominalIdentity;
type Graph=squid_check_frozen_types::Graph;
type Interface=squid_reuse_principal_interface::Interface;
type Owner=squid_reuse_dependency_payload::Owner;
type OwnedGraph=squid_reuse_dependency_payload::Owned<Graph>;
type OwnedInterface=squid_reuse_dependency_payload::Owned<Interface>;
struct Words { storage: u32[:]=default<u32[:]>(),items: u32[:]=default<u32[:]>(),len: i64=0 }
reusable[] var pool_Words: u32[>..]=[];
fn push(self_: Words&,value: u32) -> Error { let error=squid_support_pooled_buffer::push(self_,value,pool_Words); self_.len=self_.items.len; return error; }
fn append(self_: Words&,values: const u32[:]) -> Error { let error=squid_support_pooled_buffer::append(self_,values,pool_Words); self_.len=self_.items.len; return error; }
fn fill(self_: Words&,count: i64,value: u32) -> Error { for index in count { let error=self_.push(value); if error!=squid_error::Error.none { return error; } } return squid_error::Error.none; }
fn clear(self_: Words&) { squid_support_pooled_buffer::clear(self_); self_.len=0; }
fn deinit(self_: Words&) { squid_support_pooled_buffer::deinit(self_,pool_Words); self_.len=0; }
struct Nodes { storage: Node[:]=default<Node[:]>(),items: Node[:]=default<Node[:]>(),len: i64=0 }
reusable[] var pool_Nodes: Node[>..]=[];
fn push(self_: Nodes&,value: Node) -> Error { let error=squid_support_pooled_buffer::push(self_,value,pool_Nodes); self_.len=self_.items.len; return error; }
fn append(self_: Nodes&,values: const Node[:]) -> Error { let error=squid_support_pooled_buffer::append(self_,values,pool_Nodes); self_.len=self_.items.len; return error; }
fn fill(self_: Nodes&,count: i64,value: Node) -> Error { for index in count { let error=self_.push(value); if error!=squid_error::Error.none { return error; } } return squid_error::Error.none; }
fn clear(self_: Nodes&) { squid_support_pooled_buffer::clear(self_); self_.len=0; }
fn deinit(self_: Nodes&) { squid_support_pooled_buffer::deinit(self_,pool_Nodes); self_.len=0; }
struct Obligations { storage: squid_check_types::Obligation[:]=default<squid_check_types::Obligation[:]>(),items: squid_check_types::Obligation[:]=default<squid_check_types::Obligation[:]>(),len: i64=0 }
reusable[] var pool_Obligations: squid_check_types::Obligation[>..]=[];
fn push(self_: Obligations&,value: squid_check_types::Obligation) -> Error { let error=squid_support_pooled_buffer::push(self_,value,pool_Obligations); self_.len=self_.items.len; return error; }
fn append(self_: Obligations&,values: const squid_check_types::Obligation[:]) -> Error { let error=squid_support_pooled_buffer::append(self_,values,pool_Obligations); self_.len=self_.items.len; return error; }
fn fill(self_: Obligations&,count: i64,value: squid_check_types::Obligation) -> Error { for index in count { let error=self_.push(value); if error!=squid_error::Error.none { return error; } } return squid_error::Error.none; }
fn clear(self_: Obligations&) { squid_support_pooled_buffer::clear(self_); self_.len=0; }
fn deinit(self_: Obligations&) { squid_support_pooled_buffer::deinit(self_,pool_Obligations); self_.len=0; }
struct Rows { storage: squid_check_effects::Row[:]=default<squid_check_effects::Row[:]>(),items: squid_check_effects::Row[:]=default<squid_check_effects::Row[:]>(),len: i64=0 }
reusable[] var pool_Rows: squid_check_effects::Row[>..]=[];
fn push(self_: Rows&,value: squid_check_effects::Row) -> Error { let error=squid_support_pooled_buffer::push(self_,value,pool_Rows); self_.len=self_.items.len; return error; }
fn append(self_: Rows&,values: const squid_check_effects::Row[:]) -> Error { let error=squid_support_pooled_buffer::append(self_,values,pool_Rows); self_.len=self_.items.len; return error; }
fn fill(self_: Rows&,count: i64,value: squid_check_effects::Row) -> Error { for index in count { let error=self_.push(value); if error!=squid_error::Error.none { return error; } } return squid_error::Error.none; }
fn clear(self_: Rows&) { squid_support_pooled_buffer::clear(self_); self_.len=0; }
fn deinit(self_: Rows&) { squid_support_pooled_buffer::deinit(self_,pool_Rows); self_.len=0; }
struct Operations { storage: squid_check_types::Operation[:]=default<squid_check_types::Operation[:]>(),items: squid_check_types::Operation[:]=default<squid_check_types::Operation[:]>(),len: i64=0 }
reusable[] var pool_Operations: squid_check_types::Operation[>..]=[];
fn push(self_: Operations&,value: squid_check_types::Operation) -> Error { let error=squid_support_pooled_buffer::push(self_,value,pool_Operations); self_.len=self_.items.len; return error; }
fn append(self_: Operations&,values: const squid_check_types::Operation[:]) -> Error { let error=squid_support_pooled_buffer::append(self_,values,pool_Operations); self_.len=self_.items.len; return error; }
fn fill(self_: Operations&,count: i64,value: squid_check_types::Operation) -> Error { for index in count { let error=self_.push(value); if error!=squid_error::Error.none { return error; } } return squid_error::Error.none; }
fn clear(self_: Operations&) { squid_support_pooled_buffer::clear(self_); self_.len=0; }
fn deinit(self_: Operations&) { squid_support_pooled_buffer::deinit(self_,pool_Operations); self_.len=0; }
struct Patterns { storage: squid_check_parameter_patterns::Node[:]=default<squid_check_parameter_patterns::Node[:]>(),items: squid_check_parameter_patterns::Node[:]=default<squid_check_parameter_patterns::Node[:]>(),len: i64=0 }
reusable[] var pool_Patterns: squid_check_parameter_patterns::Node[>..]=[];
fn push(self_: Patterns&,value: squid_check_parameter_patterns::Node) -> Error { let error=squid_support_pooled_buffer::push(self_,value,pool_Patterns); self_.len=self_.items.len; return error; }
fn append(self_: Patterns&,values: const squid_check_parameter_patterns::Node[:]) -> Error { let error=squid_support_pooled_buffer::append(self_,values,pool_Patterns); self_.len=self_.items.len; return error; }
fn fill(self_: Patterns&,count: i64,value: squid_check_parameter_patterns::Node) -> Error { for index in count { let error=self_.push(value); if error!=squid_error::Error.none { return error; } } return squid_error::Error.none; }
fn clear(self_: Patterns&) { squid_support_pooled_buffer::clear(self_); self_.len=0; }
fn deinit(self_: Patterns&) { squid_support_pooled_buffer::deinit(self_,pool_Patterns); self_.len=0; }
type PatternMap=squid_support_pooled_map::Map<u32,u32>;
reusable[] var pattern_slots: dictionary_slot<u32,u32>[>..]=[];
reusable[] var mapping_words: u32[>..]=[];
struct NoPrivate {}
fn physical(self_: NoPrivate&,identity_: Identity,selection: bool) -> Identity,Error { return Identity {0,0},squid_error::Error.dependency_limit; }
fn rigid(self_: NoPrivate&,scope: u32) -> u32,Error { return 0,squid_error::Error.dependency_limit; }
fn version(self_: NoPrivate&,id: u32) -> Identity,Error { return Identity {0,0},squid_error::Error.dependency_limit; }
struct Projector<C> {
 private_ctx: C,private_enabled: bool=false,allow_rank: bool=false,checked: Checked,tree: Tree,
 type_nodes: Nodes=Nodes {},type_extra: Words=Words {},
 effect_rows: Rows=Rows {},effect_labels: Words=Words {},effect_operations: Operations=Operations {},obligations: Obligations=Obligations {},
 pattern_nodes: Patterns=Patterns {},pattern_extra: Words=Words {},pattern_map: PatternMap=PatternMap {},type_map: u32[:]=default<u32[:]>(),variable_map: u32[:]=default<u32[:]>(),effect_row_map: u32[:]=default<u32[:]>(),effect_variable_map: u32[:]=default<u32[:]>(),effect_operation_map: u32[:]=default<u32[:]>(),binding_remap: u32[:]=default<u32[:]>(),variable_count: u32=0,effect_variable_count: u32=0
}
fn allocateMap(count: i64) -> u32[:] { let values=mapping_words.alloc_slice(count); for &value in values { value=0; } return values; }
fn initialize<C>(self_: Projector<C>&) -> Error {
 self_.type_map=allocateMap(self_.checked.types.nodes.len); self_.variable_map=allocateMap(self_.checked.types.variables.len); self_.effect_row_map=allocateMap(self_.checked.types.effects.rows.len); self_.effect_variable_map=allocateMap(self_.checked.types.effects.variables.len); self_.effect_operation_map=allocateMap(self_.checked.types.operations.len);
 for node in self_.checked.types.nodes.items[..squid_check_types::builtin_count] { let error=self_.type_nodes.push(Node {tag:node.tag,a:node.a,b:node.b,c:node.c}); if error!=squid_error::Error.none { return error; } } for index in 0..squid_check_types::builtin_count { self_.type_map[index]=index as u32; }
 let row=self_.effect_rows.push(squid_check_effects::Row {}); if row!=squid_error::Error.none { return row; } let operations=self_.effect_operations.append([squid_check_types::Operation {identity:Identity {0,0}},squid_check_types::Operation {identity:Identity {0,1}}]); if operations!=squid_error::Error.none { return operations; } self_.effect_operation_map[squid_check_types::foreign_operation]=squid_check_types::foreign_operation; return squid_error::Error.none;
}
fn deinit<C>(self_: Projector<C>&) { self_.pattern_nodes.deinit(); self_.pattern_extra.deinit(); squid_support_pooled_map::deinit(self_.pattern_map,pattern_slots); self_.type_nodes.deinit(); self_.type_extra.deinit(); self_.effect_rows.deinit(); self_.effect_labels.deinit(); self_.effect_operations.deinit(); self_.obligations.deinit(); mapping_words.free_slice(self_.type_map); mapping_words.free_slice(self_.variable_map); mapping_words.free_slice(self_.effect_row_map); mapping_words.free_slice(self_.effect_variable_map); mapping_words.free_slice(self_.effect_operation_map); if self_.binding_remap.len!=0 { mapping_words.free_slice(self_.binding_remap); self_.binding_remap=default<u32[:]>(); } self_.type_map=default<u32[:]>(); self_.variable_map=default<u32[:]>(); self_.effect_row_map=default<u32[:]>(); self_.effect_variable_map=default<u32[:]>(); self_.effect_operation_map=default<u32[:]>(); }
fn addType<C>(self_: Projector<C>&,value: Node) -> u32,Error { if self_.type_nodes.len==0xffffffff { return 0,squid_error::Error.dependency_limit; } let id=self_.type_nodes.len as u32; return id,self_.type_nodes.push(value); }
fn saveTypes<C>(self_: Projector<C>&,values: const u32[:]) -> List,Error { if values.len>0xffffffff-self_.type_extra.len { return List {},squid_error::Error.dependency_limit; } let start=self_.type_extra.len as u32; let error=self_.type_extra.append(values); if error!=squid_error::Error.none { return List {},error; } return List {start,values.len as u32},squid_error::Error.none; }
recursive fn projectType<C>(self_: Projector<C>&,source: u32,depth: i64) -> u32,Error {
 if source==0 { return 0,squid_error::Error.none; } if self_.type_map[source]!=0 { return self_.type_map[source],squid_error::Error.none; } if depth>=1024 { return 0,squid_error::Error.dependency_limit; } let resolved=self_.checked.types.head(source,0); if resolved!=source { let id,error=self_.projectType(resolved,depth+1); if error!=squid_error::Error.none { return 0,error; } self_.type_map[source]=id; return id,squid_error::Error.none; } let original=self_.checked.types.node(resolved); if original.tag==squid_check_types::Tag.variable&&self_.variable_map[original.a]!=0 { let id=self_.variable_map[original.a]; self_.type_map[source]=id; return id,squid_error::Error.none; } var value=Node {tag:original.tag,a:original.a,b:original.b,c:original.c};
 match original.tag {
  forall,existential=>{ return 0,squid_error::Error.dependency_limit; },
  bound=>{ if !self_.private_enabled { return 0,squid_error::Error.dependency_limit; } value=original; },
  rigid=>{ if !self_.private_enabled { return 0,squid_error::Error.dependency_limit; } let scope,error=self_.private_ctx.rigid(original.a); if error!=squid_error::Error.none { return 0,error; } value=Node {tag:squid_check_types::Tag.rigid,a:scope,b:original.b,c:original.c}; },
  instance_version=>{ if self_.private_enabled { let identity,error=self_.private_ctx.version(source); if error!=squid_error::Error.none { return 0,error; } value=Node {tag:squid_check_types::Tag.instance_version,a:identity.unit,b:identity.decl,c:original.c}; } else { value=original; } },
  usage=>{ let a,error=self_.projectType(original.a,depth+1); if error!=squid_error::Error.none { return 0,error; } var c: u32=0; if original.c!=0 { let id,e=self_.projectType(original.c,depth+1); if e!=squid_error::Error.none { return 0,e; } c=id; } value=Node {tag:squid_check_types::Tag.usage,a:a,b:original.b,c:c}; },
  scoped=>{ var instance=Identity {0,0}; if original.b==0 { let id,error=self_.projectType(original.c,depth+1); if error!=squid_error::Error.none { return 0,error; } instance.decl=id; } else { if !self_.private_enabled { return 0,squid_error::Error.dependency_limit; } let identity,error=self_.private_ctx.physical(Identity {original.b,original.c},false); if error!=squid_error::Error.none { return 0,error; } instance=identity; } let root,error=self_.projectType(original.a,depth+1); if error!=squid_error::Error.none { return 0,error; } value=Node {tag:squid_check_types::Tag.scoped,a:root,b:instance.unit,c:instance.decl}; },
  variable=>{ let index=self_.variable_count; self_.variable_count++; value=Node {tag:squid_check_types::Tag.variable,a:index}; },
  function=>{ let a,error=self_.projectType(original.a,depth+1); if error!=squid_error::Error.none { return 0,error; } let b,e=self_.projectType(original.b,depth+1); if e!=squid_error::Error.none { return 0,e; } let row,e2=self_.projectRow(original.c,depth+1); if e2!=squid_error::Error.none { return 0,e2; } value=Node {tag:squid_check_types::Tag.function,a:a,b:b,c:row}; },
  product=>{ var fields=Words {};  for child in self_.checked.types.list(List {original.a,original.b}) { let id,error=self_.projectType(child,depth+1); if error!=squid_error::Error.none { let __cleanup_result_6_0: u32 = 0; let __cleanup_result_6_1: Error = error; { fields.deinit(); } return __cleanup_result_6_0, __cleanup_result_6_1; } let appended=fields.push(id); if appended!=squid_error::Error.none { let __cleanup_result_7_0: u32 = 0; let __cleanup_result_7_1: Error = appended; { fields.deinit(); } return __cleanup_result_7_0, __cleanup_result_7_1; } } let span,error=self_.saveTypes(fields.items); if error!=squid_error::Error.none { let __cleanup_result_8_0: u32 = 0; let __cleanup_result_8_1: Error = error; { fields.deinit(); } return __cleanup_result_8_0, __cleanup_result_8_1; } value=Node {tag:squid_check_types::Tag.product,a:span.start,b:span.len};  { fields.deinit(); } },
  record=>{ var fields=Words {};  for index in 0..original.b { let field=self_.checked.types.recordField(original,index); let id,error=self_.projectType(field.ty,depth+1); if error!=squid_error::Error.none { let __cleanup_result_9_0: u32 = 0; let __cleanup_result_9_1: Error = error; { fields.deinit(); } return __cleanup_result_9_0, __cleanup_result_9_1; } let appended=fields.append([field.name,id]); if appended!=squid_error::Error.none { let __cleanup_result_10_0: u32 = 0; let __cleanup_result_10_1: Error = appended; { fields.deinit(); } return __cleanup_result_10_0, __cleanup_result_10_1; } } let span,error=self_.saveTypes(fields.items); if error!=squid_error::Error.none { let __cleanup_result_11_0: u32 = 0; let __cleanup_result_11_1: Error = error; { fields.deinit(); } return __cleanup_result_11_0, __cleanup_result_11_1; } value=Node {tag:squid_check_types::Tag.record,a:span.start,b:original.b};  { fields.deinit(); } },
  nominal,projection,instance_selection=>{ var arguments=Words {};  let source_arguments=self_.checked.types.nominalArguments(original); let pushed=arguments.push(source_arguments.len as u32); if pushed!=squid_error::Error.none { let __cleanup_result_12_0: u32 = 0; let __cleanup_result_12_1: Error = pushed; { arguments.deinit(); } return __cleanup_result_12_0, __cleanup_result_12_1; } for argument in source_arguments { let id,error=self_.projectType(argument,depth+1); if error!=squid_error::Error.none { let __cleanup_result_13_0: u32 = 0; let __cleanup_result_13_1: Error = error; { arguments.deinit(); } return __cleanup_result_13_0, __cleanup_result_13_1; } let appended=arguments.push(id); if appended!=squid_error::Error.none { let __cleanup_result_14_0: u32 = 0; let __cleanup_result_14_1: Error = appended; { arguments.deinit(); } return __cleanup_result_14_0, __cleanup_result_14_1; } } if original.tag==squid_check_types::Tag.projection { let error=arguments.push(self_.checked.types.projectionMember(original)); if error!=squid_error::Error.none { let __cleanup_result_15_0: u32 = 0; let __cleanup_result_15_1: Error = error; { arguments.deinit(); } return __cleanup_result_15_0, __cleanup_result_15_1; } } let span,error=self_.saveTypes(arguments.items); if error!=squid_error::Error.none { let __cleanup_result_16_0: u32 = 0; let __cleanup_result_16_1: Error = error; { arguments.deinit(); } return __cleanup_result_16_0, __cleanup_result_16_1; } var identity=Identity {original.a,original.b}; if original.tag==squid_check_types::Tag.instance_selection&&self_.private_enabled { let mapped,e=self_.private_ctx.physical(identity,true); if e!=squid_error::Error.none { let __cleanup_result_17_0: u32 = 0; let __cleanup_result_17_1: Error = e; { arguments.deinit(); } return __cleanup_result_17_0, __cleanup_result_17_1; } identity=mapped; } value=Node {tag:original.tag,a:identity.unit,b:identity.decl,c:span.start};  { arguments.deinit(); } },
  array,list,cursor,resolver=>{ let id,error=self_.projectType(original.a,depth+1); if error!=squid_error::Error.none { return 0,error; } value=Node {tag:original.tag,a:id}; },
  provider=>{ let id,error=self_.projectType(original.a,depth+1); if error!=squid_error::Error.none { return 0,error; } let row,e=self_.projectRow(original.c,depth+1); if e!=squid_error::Error.none { return 0,e; } value=Node {tag:original.tag,a:id,c:row}; },
  state_provider=>{ let a,error=self_.projectType(original.a,depth+1); if error!=squid_error::Error.none { return 0,error; } let b,e=self_.projectType(original.b,depth+1); if e!=squid_error::Error.none { return 0,e; } let c,e2=self_.projectType(original.c,depth+1); if e2!=squid_error::Error.none { return 0,e2; } value=Node {tag:squid_check_types::Tag.state_provider,a:a,b:b,c:c}; },
  _=>{},
 }
 let id,error=self_.addType(value); if error!=squid_error::Error.none { return 0,error; } self_.type_map[source]=id; if original.tag==squid_check_types::Tag.variable { self_.variable_map[original.a]=id; } return id,squid_error::Error.none;
}
recursive fn projectRowVariable<C>(self_: Projector<C>&,variable: u32) -> u32,Error { let formal=squid_check_types::rowKeyFormal(variable); if formal.present { let id,error=self_.projectType(formal.value,0); if error!=squid_error::Error.none { return 0,error; } let key,e=squid_check_types::formalRowKey(id); if e!=squid_error::Error.none { return 0,squid_error::Error.dependency_limit; } return key,squid_error::Error.none; } if variable>=self_.effect_variable_map.len { return 0,squid_error::Error.dependency_limit; } if self_.effect_variable_map[variable]!=0 { return self_.effect_variable_map[variable]-1,squid_error::Error.none; } if self_.effect_variable_count==0xffffffff { return 0,squid_error::Error.dependency_limit; } let id=self_.effect_variable_count; self_.effect_variable_count++; self_.effect_variable_map[variable]=id+1; return id,squid_error::Error.none; }
recursive fn projectOperation<C>(self_: Projector<C>&,label: u32,depth: i64) -> u32,Error {
 if depth>=1024||label==0||label>=self_.effect_operation_map.len { return 0,squid_error::Error.dependency_limit; } if self_.effect_operation_map[label]!=0 { return self_.effect_operation_map[label],squid_error::Error.none; } let source=self_.checked.types.operations.items[label]; var instance=source.instance; if instance.unit!=0 { if !self_.private_enabled { return 0,squid_error::Error.dependency_limit; } let identity,error=self_.private_ctx.physical(instance,false); if error!=squid_error::Error.none { return 0,error; } instance=identity; } else if instance.decl!=0 { let id,error=self_.projectType(instance.decl,depth+1); if error!=squid_error::Error.none { return 0,error; } instance.decl=id; }
 var values=Words {};  for argument in self_.checked.types.list(source.arguments) { let id,error=self_.projectType(argument,depth+1); if error!=squid_error::Error.none { let __cleanup_result_18_0: u32 = 0; let __cleanup_result_18_1: Error = error; { values.deinit(); } return __cleanup_result_18_0, __cleanup_result_18_1; } let appended=values.push(id); if appended!=squid_error::Error.none { let __cleanup_result_19_0: u32 = 0; let __cleanup_result_19_1: Error = appended; { values.deinit(); } return __cleanup_result_19_0, __cleanup_result_19_1; } } let arguments,error=self_.saveTypes(values.items); if error!=squid_error::Error.none { let __cleanup_result_20_0: u32 = 0; let __cleanup_result_20_1: Error = error; { values.deinit(); } return __cleanup_result_20_0, __cleanup_result_20_1; } if self_.effect_operations.len==0xffffffff { let __cleanup_result_21_0: u32 = 0; let __cleanup_result_21_1: Error = squid_error::Error.dependency_limit; { values.deinit(); } return __cleanup_result_21_0, __cleanup_result_21_1; } let id=self_.effect_operations.len as u32; let appended=self_.effect_operations.push(squid_check_types::Operation {source.identity,arguments,instance}); if appended!=squid_error::Error.none { let __cleanup_result_22_0: u32 = 0; let __cleanup_result_22_1: Error = appended; { values.deinit(); } return __cleanup_result_22_0, __cleanup_result_22_1; } self_.effect_operation_map[label]=id; let __cleanup_result_23_0: u32 = id; let __cleanup_result_23_1: Error = squid_error::Error.none; { values.deinit(); } return __cleanup_result_23_0, __cleanup_result_23_1;
 { values.deinit(); } }
recursive fn projectRow<C>(self_: Projector<C>&,source: u32,depth: i64) -> u32,Error {
 if source==0 { return 0,squid_error::Error.none; } if depth>=1024||source>=self_.effect_row_map.len { return 0,squid_error::Error.dependency_limit; } if self_.effect_row_map[source]!=0 { return self_.effect_row_map[source]-1,squid_error::Error.none; } let original=self_.checked.types.effects.node(source); var labels=Words {};  for label in self_.checked.types.effects.list(original.labels) { let id,error=self_.projectOperation(label,depth+1); if error!=squid_error::Error.none { let __cleanup_result_24_0: u32 = 0; let __cleanup_result_24_1: Error = error; { labels.deinit(); } return __cleanup_result_24_0, __cleanup_result_24_1; } let appended=labels.push(id); if appended!=squid_error::Error.none { let __cleanup_result_25_0: u32 = 0; let __cleanup_result_25_1: Error = appended; { labels.deinit(); } return __cleanup_result_25_0, __cleanup_result_25_1; } }
 var tail=squid_check_effects::Tail.closed; match original.tail { closed=>{},variable variable=>{ let id,error=self_.projectRowVariable(variable.value); if error!=squid_error::Error.none { let __cleanup_result_26_0: u32 = 0; let __cleanup_result_26_1: Error = error; { labels.deinit(); } return __cleanup_result_26_0, __cleanup_result_26_1; } tail=squid_check_effects::Tail.variable {id}; },parameter parameter=>{ tail=squid_check_effects::Tail.parameter {parameter.value}; },formal formal=>{ let id,error=self_.projectType(formal.value,depth+1); if error!=squid_error::Error.none { let __cleanup_result_27_0: u32 = 0; let __cleanup_result_27_1: Error = error; { labels.deinit(); } return __cleanup_result_27_0, __cleanup_result_27_1; } tail=squid_check_effects::Tail.formal {id}; }, }
 if labels.len==0&&tail==squid_check_effects::Tail.closed { self_.effect_row_map[source]=1; let __cleanup_result_28_0: u32 = 0; let __cleanup_result_28_1: Error = squid_error::Error.none; { labels.deinit(); } return __cleanup_result_28_0, __cleanup_result_28_1; } if self_.effect_rows.len==0xffffffff||labels.len>0xffffffff-self_.effect_labels.len { let __cleanup_result_29_0: u32 = 0; let __cleanup_result_29_1: Error = squid_error::Error.dependency_limit; { labels.deinit(); } return __cleanup_result_29_0, __cleanup_result_29_1; } let start=self_.effect_labels.len as u32; let appended=self_.effect_labels.append(labels.items); if appended!=squid_error::Error.none { let __cleanup_result_30_0: u32 = 0; let __cleanup_result_30_1: Error = appended; { labels.deinit(); } return __cleanup_result_30_0, __cleanup_result_30_1; } let id=self_.effect_rows.len as u32; let row=self_.effect_rows.push(squid_check_effects::Row {labels:squid_check_effects::List {start,labels.len as u32},tail:tail}); if row!=squid_error::Error.none { let __cleanup_result_31_0: u32 = 0; let __cleanup_result_31_1: Error = row; { labels.deinit(); } return __cleanup_result_31_0, __cleanup_result_31_1; } self_.effect_row_map[source]=id+1; let __cleanup_result_32_0: u32 = id; let __cleanup_result_32_1: Error = squid_error::Error.none; { labels.deinit(); } return __cleanup_result_32_0, __cleanup_result_32_1;
 { labels.deinit(); } }
fn projectScheme<C>(self_: Projector<C>&,scheme: squid_check_types::Scheme) -> squid_check_types::Scheme,Error {
 let root,error=self_.projectType(scheme.root,0); if error!=squid_error::Error.none { return squid_check_types::Scheme {},error; } var variables=Words {};  for id in self_.checked.types.list(scheme.variables) { let mapped,e=self_.projectType(id,0); if e!=squid_error::Error.none { let __cleanup_result_33_0: squid_check_types::Scheme = squid_check_types::Scheme {}; let __cleanup_result_33_1: Error = e; { variables.deinit(); } return __cleanup_result_33_0, __cleanup_result_33_1; } let appended=variables.push(mapped); if appended!=squid_error::Error.none { let __cleanup_result_34_0: squid_check_types::Scheme = squid_check_types::Scheme {}; let __cleanup_result_34_1: Error = appended; { variables.deinit(); } return __cleanup_result_34_0, __cleanup_result_34_1; } } let span,e=self_.saveTypes(variables.items); if e!=squid_error::Error.none { let __cleanup_result_35_0: squid_check_types::Scheme = squid_check_types::Scheme {}; let __cleanup_result_35_1: Error = e; { variables.deinit(); } return __cleanup_result_35_0, __cleanup_result_35_1; } var row_variables=Words {};
 for variable in self_.checked.types.list(scheme.row_variables) { let id,e=self_.projectRowVariable(variable); if e!=squid_error::Error.none { let __cleanup_result_36_0: squid_check_types::Scheme = squid_check_types::Scheme {}; let __cleanup_result_36_1: Error = e; { row_variables.deinit(); } { variables.deinit(); } return __cleanup_result_36_0, __cleanup_result_36_1; } let appended=row_variables.push(id); if appended!=squid_error::Error.none { let __cleanup_result_37_0: squid_check_types::Scheme = squid_check_types::Scheme {}; let __cleanup_result_37_1: Error = appended; { row_variables.deinit(); } { variables.deinit(); } return __cleanup_result_37_0, __cleanup_result_37_1; } } let row_span,e2=self_.saveTypes(row_variables.items); if e2!=squid_error::Error.none { let __cleanup_result_38_0: squid_check_types::Scheme = squid_check_types::Scheme {}; let __cleanup_result_38_1: Error = e2; { row_variables.deinit(); } { variables.deinit(); } return __cleanup_result_38_0, __cleanup_result_38_1; } row_variables.clear(); for variable in self_.checked.types.list(scheme.closed_rows) { let id,e=self_.projectRowVariable(variable); if e!=squid_error::Error.none { let __cleanup_result_39_0: squid_check_types::Scheme = squid_check_types::Scheme {}; let __cleanup_result_39_1: Error = e; { row_variables.deinit(); } { variables.deinit(); } return __cleanup_result_39_0, __cleanup_result_39_1; } let appended=row_variables.push(id); if appended!=squid_error::Error.none { let __cleanup_result_40_0: squid_check_types::Scheme = squid_check_types::Scheme {}; let __cleanup_result_40_1: Error = appended; { row_variables.deinit(); } { variables.deinit(); } return __cleanup_result_40_0, __cleanup_result_40_1; } } let closed_span,e3=self_.saveTypes(row_variables.items); if e3!=squid_error::Error.none { let __cleanup_result_41_0: squid_check_types::Scheme = squid_check_types::Scheme {}; let __cleanup_result_41_1: Error = e3; { row_variables.deinit(); } { variables.deinit(); } return __cleanup_result_41_0, __cleanup_result_41_1; }
 let start=self_.obligations.len as u32; for value in self_.checked.obligations[scheme.obligations.start..scheme.obligations.start+scheme.obligations.len] { var projected=squid_check_types::Obligation {ty:0,kind:value.kind,source:0,name:value.name,operator:value.operator,identity:value.identity,explicit:value.explicit,qualification_span:value.qualification_span,qualification_unit:value.qualification_unit}; if projected.kind==squid_check_types::ObligationKind.callee_use && self_.binding_remap.len!=0 && (projected.identity.unit==0 || projected.identity.unit==self_.checked.unit) && (projected.identity.decl as i64)<self_.binding_remap.len { projected.identity.decl=self_.binding_remap[projected.identity.decl]; } let ty,e=self_.projectType(value.ty,0); if e!=squid_error::Error.none { let __cleanup_result_42_0: squid_check_types::Scheme = squid_check_types::Scheme {}; let __cleanup_result_42_1: Error = e; { row_variables.deinit(); } { variables.deinit(); } return __cleanup_result_42_0, __cleanup_result_42_1; } projected.ty=ty; let result,e2=self_.projectType(value.result,0); if e2!=squid_error::Error.none { let __cleanup_result_43_0: squid_check_types::Scheme = squid_check_types::Scheme {}; let __cleanup_result_43_1: Error = e2; { row_variables.deinit(); } { variables.deinit(); } return __cleanup_result_43_0, __cleanup_result_43_1; } projected.result=result; let other,e3=self_.projectType(value.other,0); if e3!=squid_error::Error.none { let __cleanup_result_44_0: squid_check_types::Scheme = squid_check_types::Scheme {}; let __cleanup_result_44_1: Error = e3; { row_variables.deinit(); } { variables.deinit(); } return __cleanup_result_44_0, __cleanup_result_44_1; } projected.other=other; let signature,e4=self_.projectType(value.signature,0); if e4!=squid_error::Error.none { let __cleanup_result_45_0: squid_check_types::Scheme = squid_check_types::Scheme {}; let __cleanup_result_45_1: Error = e4; { row_variables.deinit(); } { variables.deinit(); } return __cleanup_result_45_0, __cleanup_result_45_1; } projected.signature=signature; let appended=self_.obligations.push(projected); if appended!=squid_error::Error.none { let __cleanup_result_46_0: squid_check_types::Scheme = squid_check_types::Scheme {}; let __cleanup_result_46_1: Error = appended; { row_variables.deinit(); } { variables.deinit(); } return __cleanup_result_46_0, __cleanup_result_46_1; } }
 let generative,e4=self_.projectedList(scheme.generative); if e4!=squid_error::Error.none { let __cleanup_result_48_0: squid_check_types::Scheme = squid_check_types::Scheme {}; let __cleanup_result_48_1: Error = e4; { row_variables.deinit(); } { variables.deinit(); } return __cleanup_result_48_0, __cleanup_result_48_1; } let __cleanup_result_49_0: squid_check_types::Scheme = squid_check_types::Scheme { root:root, variables:span, row_variables:row_span, closed_rows:closed_span, obligations:List {start,(self_.obligations.len-start) as u32}, generative:generative }; let __cleanup_result_49_1: Error = squid_error::Error.none; { row_variables.deinit(); } { variables.deinit(); } return __cleanup_result_49_0, __cleanup_result_49_1;
 { row_variables.deinit(); } { variables.deinit(); } }
fn projectedList<C>(self_: Projector<C>&,source: List) -> List,Error { var values=Words {};  for id in self_.checked.types.list(source) { let mapped,error=self_.projectType(id,0); if error!=squid_error::Error.none { let __cleanup_result_50_0: List = List {}; let __cleanup_result_50_1: Error = error; { values.deinit(); } return __cleanup_result_50_0, __cleanup_result_50_1; } let appended=values.push(mapped); if appended!=squid_error::Error.none { let __cleanup_result_51_0: List = List {}; let __cleanup_result_51_1: Error = appended; { values.deinit(); } return __cleanup_result_51_0, __cleanup_result_51_1; } } let __cleanup_result_52_0, __cleanup_result_52_1 = self_.saveTypes(values.items); { values.deinit(); } return __cleanup_result_52_0, __cleanup_result_52_1;  { values.deinit(); } }
fn copiedList<C>(self_: Projector<C>&,source: List) -> List,Error { return self_.saveTypes(self_.checked.types.list(source)); }
recursive fn parameterPattern<C>(self_: Projector<C>&,id: u32,depth: i64) -> u32,Error { if depth>=256 { return 0,squid_error::Error.dependency_limit; } let known=squid_support_pooled_map::get(self_.pattern_map,id); if known { return known,squid_error::Error.none; } let source=self_.checked.parameter_patterns.node(id); var result=source; if source.kind==squid_check_parameter_patterns::Kind.binding { let mapped,error=self_.projectType(source.a,0); if error!=squid_error::Error.none { return 0,error; } result.a=mapped; } else { var children=Words {};  if source.kind==squid_check_parameter_patterns::Kind.record { for index in 0..source.b { let field=self_.checked.parameter_patterns.field(source,index); let mapped,error=self_.parameterPattern(field.pattern,depth+1); if error!=squid_error::Error.none { let __cleanup_result_53_0: u32 = 0; let __cleanup_result_53_1: Error = error; { children.deinit(); } return __cleanup_result_53_0, __cleanup_result_53_1; } let appended=children.append([field.name,mapped]); if appended!=squid_error::Error.none { let __cleanup_result_54_0: u32 = 0; let __cleanup_result_54_1: Error = appended; { children.deinit(); } return __cleanup_result_54_0, __cleanup_result_54_1; } } } else { for child in self_.checked.parameter_patterns.list(List {source.a,source.b}) { let mapped,error=self_.parameterPattern(child,depth+1); if error!=squid_error::Error.none { let __cleanup_result_55_0: u32 = 0; let __cleanup_result_55_1: Error = error; { children.deinit(); } return __cleanup_result_55_0, __cleanup_result_55_1; } let appended=children.push(mapped); if appended!=squid_error::Error.none { let __cleanup_result_56_0: u32 = 0; let __cleanup_result_56_1: Error = appended; { children.deinit(); } return __cleanup_result_56_0, __cleanup_result_56_1; } } } result.a=self_.pattern_extra.len as u32; let appended=self_.pattern_extra.append(children.items); if appended!=squid_error::Error.none { let __cleanup_result_57_0: u32 = 0; let __cleanup_result_57_1: Error = appended; { children.deinit(); } return __cleanup_result_57_0, __cleanup_result_57_1; }  { children.deinit(); } } let index=self_.pattern_nodes.len as u32; let appended=self_.pattern_nodes.push(result); if appended!=squid_error::Error.none { return 0,appended; } squid_support_pooled_map::insert(self_.pattern_map,id,index,pattern_slots); return index,squid_error::Error.none; }
fn parameterPatterns<C>(self_: Projector<C>&,source: List) -> List,Error { var nodes=Words {};  for id in self_.checked.parameter_patterns.list(source) { let mapped,error=self_.parameterPattern(id,0); if error!=squid_error::Error.none { let __cleanup_result_58_0: List = List {}; let __cleanup_result_58_1: Error = error; { nodes.deinit(); } return __cleanup_result_58_0, __cleanup_result_58_1; } let appended=nodes.push(mapped); if appended!=squid_error::Error.none { let __cleanup_result_59_0: List = List {}; let __cleanup_result_59_1: Error = appended; { nodes.deinit(); } return __cleanup_result_59_0, __cleanup_result_59_1; } } let start=self_.pattern_extra.len as u32; let appended=self_.pattern_extra.append(nodes.items); if appended!=squid_error::Error.none { let __cleanup_result_60_0: List = List {}; let __cleanup_result_60_1: Error = appended; { nodes.deinit(); } return __cleanup_result_60_0, __cleanup_result_60_1; } let __cleanup_result_61_0: List = List {start,nodes.len as u32}; let __cleanup_result_61_1: Error = squid_error::Error.none; { nodes.deinit(); } return __cleanup_result_61_0, __cleanup_result_61_1;  { nodes.deinit(); } }
fn publishGraph<C>(self_: Projector<C>&,owner: Owner&) -> Graph,Error {
 let nodes,error=owner.copy(self_.type_nodes.items); if error!=squid_error::Error.none { return default<Graph>(),error; } let extra,e=owner.copy(self_.type_extra.items); if e!=squid_error::Error.none { return default<Graph>(),e; } let rows,e2=owner.copy(self_.effect_rows.items); if e2!=squid_error::Error.none { return default<Graph>(),e2; } let labels,e3=owner.copy(self_.effect_labels.items); if e3!=squid_error::Error.none { return default<Graph>(),e3; } let operations,e4=owner.copy(self_.effect_operations.items); if e4!=squid_error::Error.none { return default<Graph>(),e4; } return Graph {nodes,extra,rows,labels,operations,self_.effect_variable_count},squid_error::Error.none;
}
fn freezeRoots(tree: const Tree&,checked: const Checked&,roots: u32[:],row_variables: u32[:]) -> OwnedGraph,Error { return freezeRootsWithSchemes(tree,checked,roots,row_variables,default<squid_check_types::Scheme[:]>()); }
fn freezeRootsWithSchemes(tree: const Tree&,checked: const Checked&,roots: u32[:],row_variables: u32[:],schemes: squid_check_types::Scheme[:]) -> OwnedGraph,Error { var private=NoPrivate {}; return freezeCheckedRootsInner(tree,checked,roots,row_variables,schemes,default<u32[:]>(),default<u32[:]>(),private,false); }
fn freezeCheckedRoots<C>(tree: const Tree&,checked: const Checked&,roots: u32[:],row_variables: u32[:],schemes: squid_check_types::Scheme[:],rows: u32[:],labels: u32[:],private: C&) -> OwnedGraph,Error { return freezeCheckedRootsInner(tree,checked,roots,row_variables,schemes,rows,labels,private,true); }
fn freezeCheckedRootsInner<C>(tree: const Tree&,checked: const Checked&,roots: u32[:],row_variables: u32[:],schemes: squid_check_types::Scheme[:],rows: u32[:],labels: u32[:],private: C&,enabled: bool) -> OwnedGraph,Error {
 var projector=Projector<C> {private_ctx:private,private_enabled:enabled,allow_rank:enabled,checked:checked,tree:tree};   let initialized=projector.initialize(); if initialized!=squid_error::Error.none { let __cleanup_result_62_0: OwnedGraph = default<OwnedGraph>(); let __cleanup_result_62_1: Error = initialized; { private=projector.private_ctx; } { projector.deinit(); } return __cleanup_result_62_0, __cleanup_result_62_1; }
 for &root in roots { let id,error=projector.projectType(root,0); if error!=squid_error::Error.none { let __cleanup_result_63_0: OwnedGraph = default<OwnedGraph>(); let __cleanup_result_63_1: Error = error; { private=projector.private_ctx; } { projector.deinit(); } return __cleanup_result_63_0, __cleanup_result_63_1; } root=id; } for &variable in row_variables { let id,error=projector.projectRowVariable(variable); if error!=squid_error::Error.none { let __cleanup_result_64_0: OwnedGraph = default<OwnedGraph>(); let __cleanup_result_64_1: Error = error; { private=projector.private_ctx; } { projector.deinit(); } return __cleanup_result_64_0, __cleanup_result_64_1; } variable=id; } for &row in rows { let id,error=projector.projectRow(row,0); if error!=squid_error::Error.none { let __cleanup_result_65_0: OwnedGraph = default<OwnedGraph>(); let __cleanup_result_65_1: Error = error; { private=projector.private_ctx; } { projector.deinit(); } return __cleanup_result_65_0, __cleanup_result_65_1; } row=id; } for &label in labels { if label!=0 { let id,error=projector.projectOperation(label,0); if error!=squid_error::Error.none { let __cleanup_result_66_0: OwnedGraph = default<OwnedGraph>(); let __cleanup_result_66_1: Error = error; { private=projector.private_ctx; } { projector.deinit(); } return __cleanup_result_66_0, __cleanup_result_66_1; } label=id; } }
 for &scheme in schemes { if scheme.obligations.len!=0 { let __cleanup_result_67_0: OwnedGraph = default<OwnedGraph>(); let __cleanup_result_67_1: Error = squid_error::Error.dependency_limit; { private=projector.private_ctx; } { projector.deinit(); } return __cleanup_result_67_0, __cleanup_result_67_1; } let mapped,error=projector.projectScheme(scheme); if error!=squid_error::Error.none { let __cleanup_result_68_0: OwnedGraph = default<OwnedGraph>(); let __cleanup_result_68_1: Error = error; { private=projector.private_ctx; } { projector.deinit(); } return __cleanup_result_68_0, __cleanup_result_68_1; } scheme=mapped; }
 var owner,error=squid_reuse_dependency_payload::init(); if error!=squid_error::Error.none { let __cleanup_result_69_0: OwnedGraph = default<OwnedGraph>(); let __cleanup_result_69_1: Error = error; { private=projector.private_ctx; } { projector.deinit(); } return __cleanup_result_69_0, __cleanup_result_69_1; } let graph,published=projector.publishGraph(owner); if published!=squid_error::Error.none { owner.deinit(); let __cleanup_result_70_0: OwnedGraph = default<OwnedGraph>(); let __cleanup_result_70_1: Error = published; { private=projector.private_ctx; } { projector.deinit(); } return __cleanup_result_70_0, __cleanup_result_70_1; } let __cleanup_result_71_0: OwnedGraph = OwnedGraph {graph,owner}; let __cleanup_result_71_1: Error = squid_error::Error.none; { private=projector.private_ctx; } { projector.deinit(); } return __cleanup_result_71_0, __cleanup_result_71_1;
 { private=projector.private_ctx; } { projector.deinit(); } }
fn deinitGraph(graph: OwnedGraph&) { squid_reuse_dependency_payload::deinit(graph); }
fn deinit(owner: OwnedInterface&) { squid_reuse_dependency_payload::deinit(owner); }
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
fn freezePersistent(tree:const Tree&,checked:const Checked&,summaries:ProjectedSchemeSummary[>..]&) -> OwnedInterface,Error {
 return freezeMode(tree,checked,true,true,summaries);
}
fn projectSchemeSummary<C>(projector:Projector<C>&,source:SchemeSummary)->SchemeSummary,Error {
 var value=source;
 let variables,error=projector.projectedList(source.public_variables);
 if error!=squid_error::Error.none {return value,error;}
 value.public_variables=variables;
 var rows:u32[>..]=[];
 for row in projector.checked.types.list(source.public_rows) {
  let projected,error=projector.projectRowVariable(row);
  if error!=squid_error::Error.none {return value,error;}
  rows.push(projected);
 }
 let public_rows,error=projector.saveTypes(rows[..]);
 if error!=squid_error::Error.none {return value,error;}
 value.public_rows=public_rows;
 // These arrays hold positional flags and must not be remapped as type IDs.
 let inputs,error=projector.saveTypes(projector.checked.types.list(source.public_inputs));
 if error!=squid_error::Error.none {return value,error;}
 value.public_inputs=inputs;
 let outputs,error=projector.saveTypes(projector.checked.types.list(source.public_outputs));
 if error!=squid_error::Error.none {return value,error;}
 value.public_outputs=outputs;
 let requirements,error=projector.saveTypes(projector.checked.types.list(source.requirement_variables));
 if error!=squid_error::Error.none {return value,error;}
 value.requirement_variables=requirements;
 let row_requirements,error=projector.saveTypes(projector.checked.types.list(source.requirement_rows));
 if error!=squid_error::Error.none {return value,error;}
 value.requirement_rows=row_requirements;
 return value,squid_error::Error.none;
}
reusable[] var private_flags: bool[>..]=[];
fn projectPredicate<C>(projector: Projector<C>&,source: squid_check_types::Obligation) -> squid_check_types::Obligation,Error { var value=source; let ty,error=projector.projectType(source.ty,0); if error!=squid_error::Error.none { return default<squid_check_types::Obligation>(),error; } value.ty=ty; let other,e=projector.projectType(source.other,0); if e!=squid_error::Error.none { return default<squid_check_types::Obligation>(),e; } value.other=other; let result,e2=projector.projectType(source.result,0); if e2!=squid_error::Error.none { return default<squid_check_types::Obligation>(),e2; } value.result=result; let signature,e3=projector.projectType(source.signature,0); if e3!=squid_error::Error.none { return default<squid_check_types::Obligation>(),e3; } value.signature=signature; value.source=0; return value,squid_error::Error.none; }
fn freezeMode(tree: const Tree&,checked: const Checked&,principal_only: bool,publish_summaries:bool,summaries:ProjectedSchemeSummary[>..]&) -> OwnedInterface,Error {
 var projector=Projector<NoPrivate> {private_ctx:NoPrivate {},allow_rank:principal_only,checked:checked,tree:tree};  let initialized=projector.initialize(); if initialized!=squid_error::Error.none { let __cleanup_result_81_0: OwnedInterface = default<OwnedInterface>(); let __cleanup_result_81_1: Error = initialized; { projector.deinit(); } return __cleanup_result_81_0, __cleanup_result_81_1; } var owner,error=squid_reuse_dependency_payload::init(); if error!=squid_error::Error.none { let __cleanup_result_82_0: OwnedInterface = default<OwnedInterface>(); let __cleanup_result_82_1: Error = error; { projector.deinit(); } return __cleanup_result_82_0, __cleanup_result_82_1; } var alive=true;  var result=default<Interface>(); result.unit=checked.unit;
 var retained: bool[:]=default<bool[:]>(); var binding_count=checked.bindings.len;
 var compact_src: u32[>..]=[];
 if principal_only {
  retained=private_flags.alloc_slice(checked.bindings.len);
  for old,index in checked.bindings { retained[index]=(old.kind==squid_reuse_principal_interface::Kind.global&&!old.private)||(!publish_summaries&&old.kind==squid_reuse_principal_interface::Kind.external); }
  for method in checked.associated {
   if method.binding==0 { continue; }
   let old=checked.bindings[method.binding];
   if !old.private && (!publish_summaries || !old.external.present) { retained[method.binding]=true; }
  }
  if publish_summaries {
   for old in checked.member_templates { if !checked.bindings[old.binding].private { retained[old.binding]=true; } }
   var changed=true;
   while changed {
    changed=false;
    for old,index in checked.bindings {
     if !retained[index] { continue; }
     let range=old.scheme.obligations;
     for goal in checked.obligations[range.start..range.start+range.len] {
      if goal.kind==squid_check_types::ObligationKind.callee_use && goal.identity.decl<retained.len && !retained[goal.identity.decl] {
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
    if old.kind==squid_reuse_principal_interface::Kind.global { header_count=index+1; }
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
 let bindings,binding_error=squid_reuse_dependency_payload::alloc<squid_reuse_principal_interface::Binding>(owner,binding_count); if binding_error!=squid_error::Error.none { let __cleanup_result_83_0: OwnedInterface = default<OwnedInterface>(); let __cleanup_result_83_1: Error = binding_error; { private_flags.free_slice(retained); } { if alive { owner.deinit(); } } { projector.deinit(); } return __cleanup_result_83_0, __cleanup_result_83_1; } result.bindings=bindings;
 for out_index in 0..binding_count {
  var index=out_index;
  if compact_src.len!=0 { index=compact_src[out_index] as i64; }
  let old=checked.bindings[index];
  if !principal_only||retained[index] { var parameters=old.capability_parameters; if old.external.present { parameters=squid_check_capability_flow::Parameters {}; } let ty,error=projector.projectType(old.ty,0); if error!=squid_error::Error.none { let __cleanup_result_86_0: OwnedInterface = default<OwnedInterface>(); let __cleanup_result_86_1: Error = error; { private_flags.free_slice(retained); } { if alive { owner.deinit(); } } { projector.deinit(); } return __cleanup_result_86_0, __cleanup_result_86_1; } let scheme,e=projector.projectScheme(old.scheme); if e!=squid_error::Error.none { let __cleanup_result_87_0: OwnedInterface = default<OwnedInterface>(); let __cleanup_result_87_1: Error = e; { private_flags.free_slice(retained); } { if alive { owner.deinit(); } } { projector.deinit(); } return __cleanup_result_87_0, __cleanup_result_87_1; } bindings[out_index]=squid_reuse_principal_interface::Binding {capability_parameters:parameters,private:old.private,name:old.name,kind:old.kind,named_function:old.named_function,ty:ty,scheme:scheme,external:old.external};
  } else if publish_summaries && old.external.present && !old.private { bindings[out_index]=squid_reuse_principal_interface::Binding {private:false,name:0,kind:old.kind,named_function:old.named_function,ty:0,scheme:squid_check_types::Scheme {},external:old.external};
  } else { bindings[out_index]=squid_reuse_principal_interface::Binding {private:old.private,name:0,kind:old.kind,named_function:false,ty:0,scheme:squid_check_types::Scheme {},external:squid_support::none<squid_reuse_principal_interface::ExternalTarget>()}; }
 }
 let nominals,nominal_error=squid_reuse_dependency_payload::alloc<squid_reuse_principal_interface::Nominal>(owner,checked.nominals.len); if nominal_error!=squid_error::Error.none { let __cleanup_result_90_0: OwnedInterface = default<OwnedInterface>(); let __cleanup_result_90_1: Error = nominal_error; { private_flags.free_slice(retained); } { if alive { owner.deinit(); } } { projector.deinit(); } return __cleanup_result_90_0, __cleanup_result_90_1; } result.nominals=nominals;
 for old,index in checked.nominals { var value=old; value.declaration=0;
  if principal_only&&old.private { value.storage=squid_backend_opaque_storage::Storage {}; value.name=0; value.parameters=List {}; value.variables=List {}; value.patterns=List {}; value.parameter_names=List {}; value.constructors=List {}; value.alias=0; value.alias_rows=List {}; nominals[index]=value; continue; }
  if publish_summaries && old.identity.unit!=0 && old.identity.unit!=checked.unit && !old.is_opaque && old.alias==0 && old.constructors.len!=0 {
   value.parameters=List {}; value.variables=List {}; value.patterns=List {}; value.parameter_names=List {}; value.alias=0; value.alias_rows=List {};
   let constructors,e6=projector.copiedList(old.constructors); if e6!=squid_error::Error.none { private_flags.free_slice(retained); if alive { owner.deinit(); } projector.deinit(); return default<OwnedInterface>(),e6; } value.constructors=constructors; nominals[index]=value; continue;
  }
  let alias,error=projector.projectType(old.alias,0); if error!=squid_error::Error.none { let __cleanup_result_91_0: OwnedInterface = default<OwnedInterface>(); let __cleanup_result_91_1: Error = error; { private_flags.free_slice(retained); } { if alive { owner.deinit(); } } { projector.deinit(); } return __cleanup_result_91_0, __cleanup_result_91_1; } value.alias=alias; var alias_rows=Words {};  for row in checked.types.list(old.alias_rows) { let id,e=projector.projectRowVariable(row); if e!=squid_error::Error.none { let __cleanup_result_92_0: OwnedInterface = default<OwnedInterface>(); let __cleanup_result_92_1: Error = e; { alias_rows.deinit(); } { private_flags.free_slice(retained); } { if alive { owner.deinit(); } } { projector.deinit(); } return __cleanup_result_92_0, __cleanup_result_92_1; } let appended=alias_rows.push(id); if appended!=squid_error::Error.none { let __cleanup_result_93_0: OwnedInterface = default<OwnedInterface>(); let __cleanup_result_93_1: Error = appended; { alias_rows.deinit(); } { private_flags.free_slice(retained); } { if alive { owner.deinit(); } } { projector.deinit(); } return __cleanup_result_93_0, __cleanup_result_93_1; } } let rows,e=projector.saveTypes(alias_rows.items); if e!=squid_error::Error.none { let __cleanup_result_94_0: OwnedInterface = default<OwnedInterface>(); let __cleanup_result_94_1: Error = e; { alias_rows.deinit(); } { private_flags.free_slice(retained); } { if alive { owner.deinit(); } } { projector.deinit(); } return __cleanup_result_94_0, __cleanup_result_94_1; } value.alias_rows=rows; let parameters,e2=projector.projectedList(old.parameters); if e2!=squid_error::Error.none { let __cleanup_result_95_0: OwnedInterface = default<OwnedInterface>(); let __cleanup_result_95_1: Error = e2; { alias_rows.deinit(); } { private_flags.free_slice(retained); } { if alive { owner.deinit(); } } { projector.deinit(); } return __cleanup_result_95_0, __cleanup_result_95_1; } value.parameters=parameters; let variables,e3=projector.projectedList(old.variables); if e3!=squid_error::Error.none { let __cleanup_result_96_0: OwnedInterface = default<OwnedInterface>(); let __cleanup_result_96_1: Error = e3; { alias_rows.deinit(); } { private_flags.free_slice(retained); } { if alive { owner.deinit(); } } { projector.deinit(); } return __cleanup_result_96_0, __cleanup_result_96_1; } value.variables=variables; let names,e4=projector.copiedList(old.parameter_names); if e4!=squid_error::Error.none { let __cleanup_result_97_0: OwnedInterface = default<OwnedInterface>(); let __cleanup_result_97_1: Error = e4; { alias_rows.deinit(); } { private_flags.free_slice(retained); } { if alive { owner.deinit(); } } { projector.deinit(); } return __cleanup_result_97_0, __cleanup_result_97_1; } value.parameter_names=names; let patterns,e5=projector.parameterPatterns(old.patterns); if e5!=squid_error::Error.none { let __cleanup_result_98_0: OwnedInterface = default<OwnedInterface>(); let __cleanup_result_98_1: Error = e5; { alias_rows.deinit(); } { private_flags.free_slice(retained); } { if alive { owner.deinit(); } } { projector.deinit(); } return __cleanup_result_98_0, __cleanup_result_98_1; } value.patterns=patterns; value.constructors=List {}; if !principal_only||!old.is_opaque { let constructors,e6=projector.copiedList(old.constructors); if e6!=squid_error::Error.none { let __cleanup_result_99_0: OwnedInterface = default<OwnedInterface>(); let __cleanup_result_99_1: Error = e6; { alias_rows.deinit(); } { private_flags.free_slice(retained); } { if alive { owner.deinit(); } } { projector.deinit(); } return __cleanup_result_99_0, __cleanup_result_99_1; } value.constructors=constructors; } nominals[index]=value;
  { alias_rows.deinit(); } }
 let constructors,constructor_error=squid_reuse_dependency_payload::alloc<squid_reuse_principal_interface::Constructor>(owner,checked.constructors.len); if constructor_error!=squid_error::Error.none { let __cleanup_result_100_0: OwnedInterface = default<OwnedInterface>(); let __cleanup_result_100_1: Error = constructor_error; { private_flags.free_slice(retained); } { if alive { owner.deinit(); } } { projector.deinit(); } return __cleanup_result_100_0, __cleanup_result_100_1; } result.constructors=constructors; for old,index in checked.constructors { var value=old;
  // The worker can ask the defining module for the complete signature when
  // a consumer imports this type. Standalone dependency archives are complete.
  if publish_summaries && old.nominal!=0 && old.identity.unit!=0 && old.identity.unit!=checked.unit {
   let family=checked.nominals[old.nominal];
   if !family.private && !family.is_opaque && family.alias==0 {
    value.deferred_result=false;
    value.scheme=squid_check_types::Scheme {root:squid_reuse_principal_interface::forwarded_constructor,..};
    value.payload=0;
    constructors[index]=value;
    continue;
   }
  }
  if principal_only&&old.private { value.name=0; value.scheme=squid_check_types::Scheme {}; value.payload=0; constructors[index]=value; continue; } let scheme,error=projector.projectScheme(old.scheme); if error!=squid_error::Error.none { let __cleanup_result_101_0: OwnedInterface = default<OwnedInterface>(); let __cleanup_result_101_1: Error = error; { private_flags.free_slice(retained); } { if alive { owner.deinit(); } } { projector.deinit(); } return __cleanup_result_101_0, __cleanup_result_101_1; } value.scheme=scheme; let payload,e=projector.projectType(old.payload,0); if e!=squid_error::Error.none { let __cleanup_result_102_0: OwnedInterface = default<OwnedInterface>(); let __cleanup_result_102_1: Error = e; { private_flags.free_slice(retained); } { if alive { owner.deinit(); } } { projector.deinit(); } return __cleanup_result_102_0, __cleanup_result_102_1; } value.payload=payload; constructors[index]=value; }
 let families,family_error=squid_reuse_dependency_payload::alloc<squid_reuse_principal_interface::EffectFamily>(owner,checked.effect_families.len); if family_error!=squid_error::Error.none { let __cleanup_result_103_0: OwnedInterface = default<OwnedInterface>(); let __cleanup_result_103_1: Error = family_error; { private_flags.free_slice(retained); } { if alive { owner.deinit(); } } { projector.deinit(); } return __cleanup_result_103_0, __cleanup_result_103_1; } result.effect_families=families; for old,index in checked.effect_families { var value=old; if principal_only&&old.private { value.name=0; value.parameters=List {}; value.variables=List {}; value.patterns=List {}; value.parameter_names=List {}; value.operations=List {}; families[index]=value; continue; } let parameters,error=projector.projectedList(old.parameters); if error!=squid_error::Error.none { let __cleanup_result_104_0: OwnedInterface = default<OwnedInterface>(); let __cleanup_result_104_1: Error = error; { private_flags.free_slice(retained); } { if alive { owner.deinit(); } } { projector.deinit(); } return __cleanup_result_104_0, __cleanup_result_104_1; } value.parameters=parameters; let variables,e=projector.projectedList(old.variables); if e!=squid_error::Error.none { let __cleanup_result_105_0: OwnedInterface = default<OwnedInterface>(); let __cleanup_result_105_1: Error = e; { private_flags.free_slice(retained); } { if alive { owner.deinit(); } } { projector.deinit(); } return __cleanup_result_105_0, __cleanup_result_105_1; } value.variables=variables; let names,e2=projector.copiedList(old.parameter_names); if e2!=squid_error::Error.none { let __cleanup_result_106_0: OwnedInterface = default<OwnedInterface>(); let __cleanup_result_106_1: Error = e2; { private_flags.free_slice(retained); } { if alive { owner.deinit(); } } { projector.deinit(); } return __cleanup_result_106_0, __cleanup_result_106_1; } value.parameter_names=names; let patterns,e3=projector.parameterPatterns(old.patterns); if e3!=squid_error::Error.none { let __cleanup_result_107_0: OwnedInterface = default<OwnedInterface>(); let __cleanup_result_107_1: Error = e3; { private_flags.free_slice(retained); } { if alive { owner.deinit(); } } { projector.deinit(); } return __cleanup_result_107_0, __cleanup_result_107_1; } value.patterns=patterns; let operations,e4=projector.copiedList(old.operations); if e4!=squid_error::Error.none { let __cleanup_result_108_0: OwnedInterface = default<OwnedInterface>(); let __cleanup_result_108_1: Error = e4; { private_flags.free_slice(retained); } { if alive { owner.deinit(); } } { projector.deinit(); } return __cleanup_result_108_0, __cleanup_result_108_1; } value.operations=operations; families[index]=value; }
 let templates,template_error=squid_reuse_dependency_payload::alloc<squid_reuse_principal_interface::EffectTemplate>(owner,checked.effect_templates.len); if template_error!=squid_error::Error.none { let __cleanup_result_109_0: OwnedInterface = default<OwnedInterface>(); let __cleanup_result_109_1: Error = template_error; { private_flags.free_slice(retained); } { if alive { owner.deinit(); } } { projector.deinit(); } return __cleanup_result_109_0, __cleanup_result_109_1; } result.effect_templates=templates; for old,index in checked.effect_templates { var value=old; if principal_only&&checked.effect_families[old.family].private { value.name=0; value.parameter=0; value.result=0; templates[index]=value; continue; } let parameter,error=projector.projectType(old.parameter,0); if error!=squid_error::Error.none { let __cleanup_result_110_0: OwnedInterface = default<OwnedInterface>(); let __cleanup_result_110_1: Error = error; { private_flags.free_slice(retained); } { if alive { owner.deinit(); } } { projector.deinit(); } return __cleanup_result_110_0, __cleanup_result_110_1; } value.parameter=parameter; let result,e=projector.projectType(old.result,0); if e!=squid_error::Error.none { let __cleanup_result_111_0: OwnedInterface = default<OwnedInterface>(); let __cleanup_result_111_1: Error = e; { private_flags.free_slice(retained); } { if alive { owner.deinit(); } } { projector.deinit(); } return __cleanup_result_111_0, __cleanup_result_111_1; } value.result=result; templates[index]=value; }
 var associated: squid_reuse_principal_interface::Associated[>..]=[];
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
 let methods,method_error=owner.copy(associated); if method_error!=squid_error::Error.none { private_flags.free_slice(retained); if alive { owner.deinit(); } projector.deinit(); return default<OwnedInterface>(),method_error; } result.associated=methods;
 let contracts,contract_error=squid_reuse_dependency_payload::alloc<squid_reuse_principal_interface::Contract>(owner,checked.contracts.len); if contract_error!=squid_error::Error.none { private_flags.free_slice(retained); if alive { owner.deinit(); } projector.deinit(); return default<OwnedInterface>(),contract_error; } result.contracts=contracts;
 var cmems: squid_reuse_principal_interface::ContractMember[>..]=[];
 var cpreds: squid_check_types::Obligation[>..]=[];
 for old,index in checked.contracts { var value=old; value.declaration=0;
  if principal_only&&old.private { value.name=0; value.parameters=List {}; value.variables=List {}; value.patterns=List {}; value.parameter_names=List {}; value.row_variables=List {}; value.row_parameter_names=List {}; value.row_parameters=List {}; value.predicates=List {}; value.members=List {}; value.requires_implementation=false; contracts[index]=value; continue; }
  if publish_summaries && old.identity.unit!=0 && old.identity.unit!=checked.unit {
   value.declaration=squid_reuse_principal_interface::forwarded_constructor;
   value.parameters=List {}; value.variables=List {}; value.patterns=List {}; value.parameter_names=List {}; value.row_variables=List {}; value.row_parameter_names=List {}; value.row_parameters=List {}; value.predicates=List {}; value.members=List {};
   contracts[index]=value; continue;
  }
  let parameters,error=projector.projectedList(old.parameters); if error!=squid_error::Error.none { private_flags.free_slice(retained); if alive { owner.deinit(); } projector.deinit(); return default<OwnedInterface>(),error; } value.parameters=parameters;
  let variables,e=projector.projectedList(old.variables); if e!=squid_error::Error.none { private_flags.free_slice(retained); if alive { owner.deinit(); } projector.deinit(); return default<OwnedInterface>(),e; } value.variables=variables;
  let names,e2=projector.copiedList(old.parameter_names); if e2!=squid_error::Error.none { private_flags.free_slice(retained); if alive { owner.deinit(); } projector.deinit(); return default<OwnedInterface>(),e2; } value.parameter_names=names;
  let patterns,e3=projector.parameterPatterns(old.patterns); if e3!=squid_error::Error.none { private_flags.free_slice(retained); if alive { owner.deinit(); } projector.deinit(); return default<OwnedInterface>(),e3; } value.patterns=patterns;
  var rows=Words {};
  for row in checked.types.list(old.row_variables) { let id,er=projector.projectRowVariable(row); if er!=squid_error::Error.none { rows.deinit(); private_flags.free_slice(retained); if alive { owner.deinit(); } projector.deinit(); return default<OwnedInterface>(),er; } let ap=rows.push(id); if ap!=squid_error::Error.none { rows.deinit(); private_flags.free_slice(retained); if alive { owner.deinit(); } projector.deinit(); return default<OwnedInterface>(),ap; } }
  let row_variables,e4=projector.saveTypes(rows.items); if e4!=squid_error::Error.none { rows.deinit(); private_flags.free_slice(retained); if alive { owner.deinit(); } projector.deinit(); return default<OwnedInterface>(),e4; } value.row_variables=row_variables;
  let row_names,e5=projector.copiedList(old.row_parameter_names); if e5!=squid_error::Error.none { rows.deinit(); private_flags.free_slice(retained); if alive { owner.deinit(); } projector.deinit(); return default<OwnedInterface>(),e5; } value.row_parameter_names=row_names;
  rows.clear();
  for row in checked.types.list(old.row_parameters) { let id,er=projector.projectRow(row,0); if er!=squid_error::Error.none { rows.deinit(); private_flags.free_slice(retained); if alive { owner.deinit(); } projector.deinit(); return default<OwnedInterface>(),er; } let ap=rows.push(id); if ap!=squid_error::Error.none { rows.deinit(); private_flags.free_slice(retained); if alive { owner.deinit(); } projector.deinit(); return default<OwnedInterface>(),ap; } }
  let stored,e6=projector.saveTypes(rows.items); rows.deinit(); if e6!=squid_error::Error.none { private_flags.free_slice(retained); if alive { owner.deinit(); } projector.deinit(); return default<OwnedInterface>(),e6; } value.row_parameters=stored;
  let mstart=cmems.len as u32;
  for cm in checked.contract_members[old.members.start..old.members.start+old.members.len] {
   var mv=cm; let root,me=projector.projectType(cm.root,0); if me!=squid_error::Error.none { private_flags.free_slice(retained); if alive { owner.deinit(); } projector.deinit(); return default<OwnedInterface>(),me; } mv.root=root; cmems.push(mv);
  }
  value.members=List {mstart,old.members.len};
  let pstart=cpreds.len as u32;
  for cp in checked.contract_predicates[old.predicates.start..old.predicates.start+old.predicates.len] {
   let pv,pe=projectPredicate(projector,cp); if pe!=squid_error::Error.none { private_flags.free_slice(retained); if alive { owner.deinit(); } projector.deinit(); return default<OwnedInterface>(),pe; } cpreds.push(pv);
  }
  value.predicates=List {pstart,old.predicates.len};
  contracts[index]=value;
 }
 let contract_members,contract_member_error=owner.copy(cmems); if contract_member_error!=squid_error::Error.none { private_flags.free_slice(retained); if alive { owner.deinit(); } projector.deinit(); return default<OwnedInterface>(),contract_member_error; } result.contract_members=contract_members;
 let contract_predicates,predicate_error=owner.copy(cpreds); if predicate_error!=squid_error::Error.none { private_flags.free_slice(retained); if alive { owner.deinit(); } projector.deinit(); return default<OwnedInterface>(),predicate_error; } result.contract_predicates=contract_predicates;
 let implementations,implementation_error=squid_reuse_dependency_payload::alloc<squid_reuse_principal_interface::Implementation>(owner,checked.implementations.len); if implementation_error!=squid_error::Error.none { private_flags.free_slice(retained); if alive { owner.deinit(); } projector.deinit(); return default<OwnedInterface>(),implementation_error; } result.implementations=implementations;
 var imems: squid_reuse_principal_interface::ImplementationMember[>..]=[];
 var ipreds: squid_check_types::Obligation[>..]=[];
 for old,index in checked.implementations { var value=old; value.declaration=0;
  if principal_only&&old.private { value.name=0; value.head=List {}; value.variables=List {}; value.parameter_names=List {}; value.row_variables=List {}; value.row_parameter_names=List {}; value.row_parameters=List {}; value.predicates=List {}; value.members=List {}; implementations[index]=value; continue; }
  if publish_summaries && old.identity.unit!=0 && old.identity.unit!=checked.unit {
   value.declaration=squid_reuse_principal_interface::forwarded_constructor;
   value.head=List {}; value.variables=List {}; value.parameter_names=List {}; value.row_variables=List {}; value.row_parameter_names=List {}; value.row_parameters=List {}; value.predicates=List {}; value.members=List {};
   implementations[index]=value; continue;
  }
  let head,error=projector.projectedList(old.head); if error!=squid_error::Error.none { private_flags.free_slice(retained); if alive { owner.deinit(); } projector.deinit(); return default<OwnedInterface>(),error; } value.head=head;
  let variables,e=projector.projectedList(old.variables); if e!=squid_error::Error.none { private_flags.free_slice(retained); if alive { owner.deinit(); } projector.deinit(); return default<OwnedInterface>(),e; } value.variables=variables;
  let names,e2=projector.copiedList(old.parameter_names); if e2!=squid_error::Error.none { private_flags.free_slice(retained); if alive { owner.deinit(); } projector.deinit(); return default<OwnedInterface>(),e2; } value.parameter_names=names;
  var rows=Words {};
  for row in checked.types.list(old.row_variables) { let id,er=projector.projectRowVariable(row); if er!=squid_error::Error.none { rows.deinit(); private_flags.free_slice(retained); if alive { owner.deinit(); } projector.deinit(); return default<OwnedInterface>(),er; } let ap=rows.push(id); if ap!=squid_error::Error.none { rows.deinit(); private_flags.free_slice(retained); if alive { owner.deinit(); } projector.deinit(); return default<OwnedInterface>(),ap; } }
  let row_variables,e3=projector.saveTypes(rows.items); if e3!=squid_error::Error.none { rows.deinit(); private_flags.free_slice(retained); if alive { owner.deinit(); } projector.deinit(); return default<OwnedInterface>(),e3; } value.row_variables=row_variables;
  rows.clear();
  for row in checked.types.list(old.row_parameters) { let id,er=projector.projectRow(row,0); if er!=squid_error::Error.none { rows.deinit(); private_flags.free_slice(retained); if alive { owner.deinit(); } projector.deinit(); return default<OwnedInterface>(),er; } let ap=rows.push(id); if ap!=squid_error::Error.none { rows.deinit(); private_flags.free_slice(retained); if alive { owner.deinit(); } projector.deinit(); return default<OwnedInterface>(),ap; } }
  let row_parameters,e4=projector.saveTypes(rows.items); rows.deinit(); if e4!=squid_error::Error.none { private_flags.free_slice(retained); if alive { owner.deinit(); } projector.deinit(); return default<OwnedInterface>(),e4; } value.row_parameters=row_parameters;
  let row_names,e5=projector.copiedList(old.row_parameter_names); if e5!=squid_error::Error.none { private_flags.free_slice(retained); if alive { owner.deinit(); } projector.deinit(); return default<OwnedInterface>(),e5; } value.row_parameter_names=row_names;
  let mstart=imems.len as u32;
  for im in checked.implementation_members[old.members.start..old.members.start+old.members.len] {
   var mv=im; let root,me=projector.projectType(im.root,0); if me!=squid_error::Error.none { private_flags.free_slice(retained); if alive { owner.deinit(); } projector.deinit(); return default<OwnedInterface>(),me; } mv.root=root; imems.push(mv);
  }
  value.members=List {mstart,old.members.len};
  let pstart=ipreds.len as u32;
  for ip in checked.implementation_predicates[old.predicates.start..old.predicates.start+old.predicates.len] {
   let pv,pe=projectPredicate(projector,ip); if pe!=squid_error::Error.none { private_flags.free_slice(retained); if alive { owner.deinit(); } projector.deinit(); return default<OwnedInterface>(),pe; } ipreds.push(pv);
  }
  value.predicates=List {pstart,old.predicates.len};
  implementations[index]=value;
 }
 let implementation_members,member_error=owner.copy(imems); if member_error!=squid_error::Error.none { private_flags.free_slice(retained); if alive { owner.deinit(); } projector.deinit(); return default<OwnedInterface>(),member_error; } result.implementation_members=implementation_members;
 let implementation_predicates,implementation_predicate_error=owner.copy(ipreds); if implementation_predicate_error!=squid_error::Error.none { private_flags.free_slice(retained); if alive { owner.deinit(); } projector.deinit(); return default<OwnedInterface>(),implementation_predicate_error; } result.implementation_predicates=implementation_predicates;
 var member_templates: squid_reuse_principal_interface::MemberTemplate[>..]=[]; for old in checked.member_templates { if principal_only&&checked.bindings[old.binding].private { continue; } var value=old; let arguments,error=projector.projectedList(old.arguments); if error!=squid_error::Error.none { private_flags.free_slice(retained); if alive { owner.deinit(); } projector.deinit(); return default<OwnedInterface>(),error; } value.arguments=arguments; member_templates.push(value); } let members,templates_error=owner.copy(member_templates); if templates_error!=squid_error::Error.none { private_flags.free_slice(retained); if alive { owner.deinit(); } projector.deinit(); return default<OwnedInterface>(),templates_error; } result.member_templates=members;
 let pattern_nodes,patterns_error=owner.copy(projector.pattern_nodes.items); if patterns_error!=squid_error::Error.none { private_flags.free_slice(retained); if alive { owner.deinit(); } projector.deinit(); return default<OwnedInterface>(),patterns_error; } let pattern_extra,pattern_extra_error=owner.copy(projector.pattern_extra.items); if pattern_extra_error!=squid_error::Error.none { private_flags.free_slice(retained); if alive { owner.deinit(); } projector.deinit(); return default<OwnedInterface>(),pattern_extra_error; } result.patterns=squid_check_frozen_types::PatternGraph {pattern_nodes,pattern_extra}; let obligations,obligations_error=owner.copy(projector.obligations.items); if obligations_error!=squid_error::Error.none { private_flags.free_slice(retained); if alive { owner.deinit(); } projector.deinit(); return default<OwnedInterface>(),obligations_error; } result.obligations=obligations;
 if publish_summaries {
  for out_index in 0..binding_count {
   let index=compact_src[out_index] as i64;
   let old=checked.bindings[index];
   if !retained[index] || !old.summary.shareable {continue;}
   let summary,error=projectSchemeSummary(projector,old.summary);
   if error!=squid_error::Error.none {
    private_flags.free_slice(retained);
    owner.deinit();
    projector.deinit();
    return default<OwnedInterface>(),error;
   }
   summaries.push(ProjectedSchemeSummary{binding:out_index as u32,summary:summary});
  }
 }
 let graph,graph_error=projector.publishGraph(owner); if graph_error!=squid_error::Error.none { private_flags.free_slice(retained); if alive { owner.deinit(); } projector.deinit(); return default<OwnedInterface>(),graph_error; } result.graph=graph; alive=false; private_flags.free_slice(retained); projector.deinit(); return OwnedInterface {result,owner},squid_error::Error.none;
}
