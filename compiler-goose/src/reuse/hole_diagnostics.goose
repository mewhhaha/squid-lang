// Bounded owned semantic graphs for editor holes; IDs are diagnostic-local.
namespace squid_reuse_hole_diagnostics;
import dictionary;
import check.types;
import check.effects;
import parse.ast;
import support.option;
import support.error;
import support.pooled_buffer;
import support.pooled_map;
import support.json;
type Error=squid_error::Error;
type Text=squid_support::Option<const u8[:]>;
type IdOption=squid_support::Option<u32>;
enum Kind {truncated,absent,unit,boolean,unsigned32,floating32,never,variable,function,product,record,nominal,projection,array,list,cursor,type_constructor,resolver,provider,state_provider,effects,operation,row_variable,row_parameter,unsigned8,signed32,unsigned64,signed64,floating64,signed8,unsigned16,signed16}
struct Span {start:u32=0,len:u32=0}
struct Node {kind:Kind=Kind.truncated,name:Text=squid_support::none<const u8[:]>(),identity:squid_support::Option<squid_check_types::NominalIdentity> =squid_support::none<squid_check_types::NominalIdentity>(),variable:IdOption=squid_support::none<u32>(),children:Span=Span{},effects:IdOption=squid_support::none<u32>()}
struct Edge {name:Text=squid_support::none<const u8[:]>(),ty:u32=0}
struct Binding {name:const u8[:]=default<const u8[:]>(),ty:u32=0,requirements:Span=Span{}}
struct Requirement {kind:squid_check_types::ObligationKind,name:Text=squid_support::none<const u8[:]>(),subject:u32=0,argument:IdOption=squid_support::none<u32>(),result:IdOption=squid_support::none<u32>(),signature:IdOption=squid_support::none<u32>(),explicit:bool=false}
struct Snapshot {expected:u32=0,nodes:Node[:]=default<Node[:]>(),edges:Edge[:]=default<Edge[:]>(),scope:Binding[:]=default<Binding[:]>(),requirements:Requirement[:]=default<Requirement[:]>(),enclosing:Span=Span{},truncated:bool=false}
reusable[] var text_pool:u8[>..]=[];
reusable[] var node_pool:Node[>..]=[];
reusable[] var edge_pool:Edge[>..]=[];
reusable[] var binding_pool:Binding[>..]=[];
reusable[] var requirement_pool:Requirement[>..]=[];
reusable[] var memo_pool:dictionary_slot<u32,u32>[>..]=[];
// Only text already owned by text_pool crosses these transfer boundaries.
fn canonicalBytes(value:const u8[:])->const u8[:] {if value.len==0 {return default<const u8[:]>();}let owned=text_pool.realloc_slice(value,value.len);assert(squid_support::same_slice_identity(owned,value));let start=text_pool.index_of(owned[0]);assert(start>=0 && value.len<=text_pool.len-start);return text_pool[start..start+value.len];}
fn canonicalText(value:Text)->Text {if !value.present {return squid_support::none<const u8[:]>();}return squid_support::some<const u8[:]>(canonicalBytes(value.value));}
fn canonicalNode(value:Node)->Node {return Node{kind:value.kind,name:canonicalText(value.name),identity:value.identity,variable:value.variable,children:value.children,effects:value.effects};}
fn canonicalEdge(value:Edge)->Edge {return Edge{name:canonicalText(value.name),ty:value.ty};}
fn canonicalBinding(value:Binding)->Binding {return Binding{name:canonicalBytes(value.name),ty:value.ty,requirements:value.requirements};}
fn canonicalRequirement(value:Requirement)->Requirement {return Requirement{kind:value.kind,name:canonicalText(value.name),subject:value.subject,argument:value.argument,result:value.result,signature:value.signature,explicit:value.explicit};}
fn copyText(text:const u8[:])->const u8[:] {let result=text_pool.alloc_slice(text.len);for byte,index in text {result[index]=byte;}return result;}
fn freeText(text:const u8[:]) {if text.len==0 {return;}text_pool.free_slice(text);}
fn freeText(text:Text) {if text.present {freeText(text.value);}}
fn cloneText(text:Text)->Text {if !text.present {return squid_support::none<const u8[:]>();}return squid_support::some<const u8[:]>(copyText(text.value));}
fn deinit(self_:Snapshot&) {
 for node in self_.nodes {freeText(node.name);}for edge in self_.edges {freeText(edge.name);}for binding in self_.scope {freeText(binding.name);}for requirement in self_.requirements {freeText(requirement.name);}
 if self_.nodes.len!=0 {node_pool.free_slice(self_.nodes);}if self_.edges.len!=0 {edge_pool.free_slice(self_.edges);}if self_.scope.len!=0 {binding_pool.free_slice(self_.scope);}if self_.requirements.len!=0 {requirement_pool.free_slice(self_.requirements);}self_=Snapshot{};
}
fn clone(self_:Snapshot)->Snapshot,Error {
 var result=Snapshot{expected:self_.expected,enclosing:self_.enclosing,truncated:self_.truncated};let nodes=node_pool.alloc_slice(self_.nodes.len);for node,index in self_.nodes {nodes[index]=canonicalNode(Node{kind:node.kind,name:cloneText(node.name),identity:node.identity,variable:node.variable,children:node.children,effects:node.effects});}
 let edges=edge_pool.alloc_slice(self_.edges.len);for edge,index in self_.edges {edges[index]=canonicalEdge(Edge{name:cloneText(edge.name),ty:edge.ty});}let scope=binding_pool.alloc_slice(self_.scope.len);for binding,index in self_.scope {scope[index]=canonicalBinding(Binding{name:copyText(binding.name),ty:binding.ty,requirements:binding.requirements});}
 let requirements=requirement_pool.alloc_slice(self_.requirements.len);for requirement,index in self_.requirements {requirements[index]=canonicalRequirement(Requirement{kind:requirement.kind,name:cloneText(requirement.name),subject:requirement.subject,argument:requirement.argument,result:requirement.result,signature:requirement.signature,explicit:requirement.explicit});}result.nodes=nodes;result.edges=edges;result.scope=scope;result.requirements=requirements;return result,squid_error::Error.none;
}
fn jsonStringify(self_:Span,writer:squid_json::Writer&)->Error {return squid_json::jsonStringify(self_,writer);}
fn jsonStringify(self_:Node,writer:squid_json::Writer&)->Error {writer.beginObject();writer.key("kind");writer.enumValue(self_.kind);writer.field("name",self_.name);writer.key("identity");if self_.identity.present {writer.beginObject();writer.field("unit",self_.identity.value.unit);writer.field("decl",self_.identity.value.decl);writer.endObject();}else {writer.nullValue();}writer.field("variable",self_.variable);writer.field("children",self_.children);writer.field("effects",self_.effects);writer.endObject();return writer.failure;}
fn jsonStringify(self_:Edge,writer:squid_json::Writer&)->Error {writer.beginObject();writer.field("name",self_.name);writer.field("type",self_.ty);writer.endObject();return writer.failure;}
fn jsonStringify(self_:Binding,writer:squid_json::Writer&)->Error {writer.beginObject();writer.field("name",self_.name);writer.field("type",self_.ty);writer.field("requirements",self_.requirements);writer.endObject();return writer.failure;}
fn jsonStringify(self_:Requirement,writer:squid_json::Writer&)->Error {writer.beginObject();writer.key("kind");writer.enumValue(self_.kind);writer.field("name",self_.name);writer.field("subject",self_.subject);writer.field("argument",self_.argument);writer.field("result",self_.result);writer.field("signature",self_.signature);writer.field("explicit",self_.explicit);writer.endObject();return writer.failure;}
fn jsonStringify(self_:Snapshot,writer:squid_json::Writer&)->Error {writer.beginObject();writer.field("expected",self_.expected);writer.field("nodes",self_.nodes);writer.field("edges",self_.edges);writer.field("scope",self_.scope);writer.field("requirements",self_.requirements);writer.field("enclosing",self_.enclosing);writer.field("truncated",self_.truncated);writer.endObject();return writer.failure;}
struct Builder {nodes:squid_support_pooled_buffer::Buffer<Node> =squid_support_pooled_buffer::Buffer<Node>{},edges:squid_support_pooled_buffer::Buffer<Edge> =squid_support_pooled_buffer::Buffer<Edge>{},scope:squid_support_pooled_buffer::Buffer<Binding> =squid_support_pooled_buffer::Buffer<Binding>{},requirements:squid_support_pooled_buffer::Buffer<Requirement> =squid_support_pooled_buffer::Buffer<Requirement>{},memo:squid_support_pooled_map::Map<u32,u32> =squid_support_pooled_map::Map<u32,u32>{},remaining:i64=1024,name_bytes:i64=0,truncated:bool=false}
fn deinit(self_:Builder&) {for node in self_.nodes.items {freeText(node.name);}for edge in self_.edges.items {freeText(edge.name);}for binding in self_.scope.items {freeText(binding.name);}for requirement in self_.requirements.items {freeText(requirement.name);}self_.nodes.deinit(node_pool);self_.edges.deinit(edge_pool);self_.scope.deinit(binding_pool);self_.requirements.deinit(requirement_pool);self_.memo.deinit(memo_pool);}
fn saveName(self_:Builder&,text:const u8[:])->const u8[:] {var length=min(text.len,16384-self_.name_bytes);while length!=0 && length<text.len && (text[length]&0xc0)==0x80 {length--;}if length<text.len {self_.truncated=true;}self_.name_bytes+=length;return copyText(text[..length]);}
fn pushOwned(buffer:squid_support_pooled_buffer::Buffer<Node>&,value:Node)->Error {let length=buffer.items.len;let error=squid_support_pooled_buffer::ensure(buffer,length+1,node_pool);if error!=squid_error::Error.none {return error;}let storage=node_pool.realloc_slice(buffer.storage,buffer.storage.len);assert(squid_support::same_slice_identity(storage,buffer.storage));storage[length]=canonicalNode(value);buffer.items=storage[..length+1];return squid_error::Error.none;}
fn pushOwned(buffer:squid_support_pooled_buffer::Buffer<Edge>&,value:Edge)->Error {let length=buffer.items.len;let error=squid_support_pooled_buffer::ensure(buffer,length+1,edge_pool);if error!=squid_error::Error.none {return error;}let storage=edge_pool.realloc_slice(buffer.storage,buffer.storage.len);assert(squid_support::same_slice_identity(storage,buffer.storage));storage[length]=canonicalEdge(value);buffer.items=storage[..length+1];return squid_error::Error.none;}
fn pushOwned(buffer:squid_support_pooled_buffer::Buffer<Binding>&,value:Binding)->Error {let length=buffer.items.len;let error=squid_support_pooled_buffer::ensure(buffer,length+1,binding_pool);if error!=squid_error::Error.none {return error;}let storage=binding_pool.realloc_slice(buffer.storage,buffer.storage.len);assert(squid_support::same_slice_identity(storage,buffer.storage));storage[length]=canonicalBinding(value);buffer.items=storage[..length+1];return squid_error::Error.none;}
fn pushOwned(buffer:squid_support_pooled_buffer::Buffer<Requirement>&,value:Requirement)->Error {let length=buffer.items.len;let error=squid_support_pooled_buffer::ensure(buffer,length+1,requirement_pool);if error!=squid_error::Error.none {return error;}let storage=requirement_pool.realloc_slice(buffer.storage,buffer.storage.len);assert(squid_support::same_slice_identity(storage,buffer.storage));storage[length]=canonicalRequirement(value);buffer.items=storage[..length+1];return squid_error::Error.none;}
fn addNode(self_:Builder&,value:Node)->u32,Error {let id=self_.nodes.items.len as u32;let error=pushOwned(self_.nodes,canonicalNode(value));if error!=squid_error::Error.none {return 0,error;}return id,squid_error::Error.none;}
fn budget(self_:Builder&,depth:i64)->bool {if self_.remaining==0 || depth>=32 {self_.truncated=true;return false;}self_.remaining--;return true;}
fn save(self_:Builder&,values:const Edge[:])->Span,Error {let length=self_.edges.items.len;let count=values.len;let start=length as u32;if count>0x7fffffffffffffff-length {return Span{},squid_error::Error.out_of_memory;}let error=squid_support_pooled_buffer::ensure(self_.edges,length+count,edge_pool);if error!=squid_error::Error.none {return Span{},error;}let storage=edge_pool.realloc_slice(self_.edges.storage,self_.edges.storage.len);assert(squid_support::same_slice_identity(storage,self_.edges.storage));for index in 0..count {storage[length+index]=canonicalEdge(values[index]);}self_.edges.storage=storage;self_.edges.items=storage[..length+count];return Span{start,count as u32},squid_error::Error.none;}
fn nodeKind(tag:squid_check_types::Tag)->Kind {match tag {
 absent=>{return Kind.absent;},
 unit=>{return Kind.unit;},
 boolean=>{return Kind.boolean;},
 unsigned32=>{return Kind.unsigned32;},
 floating32=>{return Kind.floating32;},
 unsigned8=>{return Kind.unsigned8;},
 signed32=>{return Kind.signed32;},
 unsigned64=>{return Kind.unsigned64;},
 signed64=>{return Kind.signed64;},
 floating64=>{return Kind.floating64;},
 signed8=>{return Kind.signed8;},
 unsigned16=>{return Kind.unsigned16;},
 signed16=>{return Kind.signed16;},
 never=>{return Kind.never;},
 variable=>{return Kind.variable;},
 function=>{return Kind.function;},
 product=>{return Kind.product;},
 record=>{return Kind.record;},
 nominal=>{return Kind.nominal;},
 projection=>{return Kind.projection;},
 array=>{return Kind.array;},
 list=>{return Kind.list;},
 cursor=>{return Kind.cursor;},
 type_constructor=>{return Kind.type_constructor;},
 resolver=>{return Kind.resolver;},
 provider=>{return Kind.provider;},
 state_provider=>{return Kind.state_provider;},
 _=>{abort("type has no hole diagnostic kind");},}}
recursive fn typeNode<E>(self_:Builder&,engine:E&,ty:u32,depth:i64)->u32,Error {
 if !self_.budget(depth) {return 0,squid_error::Error.none;}let resolved,error=engine.types.resolve(ty,0);if error!=squid_error::Error.none {return 0,error;}let cached .= self_.memo.get(resolved);if cached {return cached,squid_error::Error.none;}
 let value=engine.types.node(resolved);let id,error=self_.addNode(Node{kind:nodeKind(value.tag)});if error!=squid_error::Error.none {return 0,error;}self_.memo.insert(resolved,id,memo_pool);
 var children=squid_support_pooled_buffer::Buffer<Edge>{};var saved=false;
 match value.tag {
  variable=>{self_.nodes.items[id].variable=squid_support::some(value.a);},
  nominal,projection,type_constructor=>{
   self_.nodes.items[id].identity=squid_support::some(squid_check_types::NominalIdentity{value.a,value.b});for nominal in engine.nominals {if nominal.identity.unit==value.a && nominal.identity.decl==value.b {self_.nodes.items[id].name=squid_support::some<const u8[:]>(self_.saveName(engine.pool.get(nominal.name)));break;}}
   if value.tag==squid_check_types::Tag.projection {let member=engine.types.projectionMember(value);var contract_name:u32=0;for contract in engine.contracts {if contract.identity.unit==value.a && contract.identity.decl==value.b {contract_name=contract.name;break;}}let left=engine.pool.get(contract_name);let right=engine.pool.get(member);let text=text_pool.alloc_slice(left.len+1+right.len);for byte,index in left {text[index]=byte;}text[left.len]='.';for byte,index in right {text[left.len+1+index]=byte;}freeText(self_.nodes.items[id].name);self_.nodes.items[id].name=squid_support::some<const u8[:]>(self_.saveName(text));text_pool.free_slice(text);}
   if value.tag==squid_check_types::Tag.nominal || value.tag==squid_check_types::Tag.projection {let span=squid_check_types::List{value.c+1,engine.types.nominalArguments(value).len as u32};for index in span.len {if self_.remaining==0 {self_.truncated=true;break;}let child=engine.types.list(span)[index];let projected,error=self_.typeNode(engine,child,depth+1);if error!=squid_error::Error.none {let __cleanup_result_1_0: u32 = 0; let __cleanup_result_1_1: Error = error; {if !saved {for edge in children.items {freeText(edge.name);}}children.deinit(edge_pool);} return __cleanup_result_1_0, __cleanup_result_1_1;}let error=pushOwned(children,canonicalEdge(Edge{ty:projected}));if error!=squid_error::Error.none {let __cleanup_result_2_0: u32 = 0; let __cleanup_result_2_1: Error = error; {if !saved {for edge in children.items {freeText(edge.name);}}children.deinit(edge_pool);} return __cleanup_result_2_0, __cleanup_result_2_1;}}}
  },
  function,state_provider=>{
   for child in [value.a,value.b] {let projected,error=self_.typeNode(engine,child,depth+1);if error!=squid_error::Error.none {let __cleanup_result_3_0: u32 = 0; let __cleanup_result_3_1: Error = error; {if !saved {for edge in children.items {freeText(edge.name);}}children.deinit(edge_pool);} return __cleanup_result_3_0, __cleanup_result_3_1;}let error=pushOwned(children,canonicalEdge(Edge{ty:projected}));if error!=squid_error::Error.none {let __cleanup_result_4_0: u32 = 0; let __cleanup_result_4_1: Error = error; {if !saved {for edge in children.items {freeText(edge.name);}}children.deinit(edge_pool);} return __cleanup_result_4_0, __cleanup_result_4_1;}}
   if value.tag==squid_check_types::Tag.state_provider {let child,error=self_.typeNode(engine,value.c,depth+1);if error!=squid_error::Error.none {let __cleanup_result_5_0: u32 = 0; let __cleanup_result_5_1: Error = error; {if !saved {for edge in children.items {freeText(edge.name);}}children.deinit(edge_pool);} return __cleanup_result_5_0, __cleanup_result_5_1;}let error=pushOwned(children,canonicalEdge(Edge{ty:child}));if error!=squid_error::Error.none {let __cleanup_result_6_0: u32 = 0; let __cleanup_result_6_1: Error = error; {if !saved {for edge in children.items {freeText(edge.name);}}children.deinit(edge_pool);} return __cleanup_result_6_0, __cleanup_result_6_1;}}
   else {let effects,error=self_.row(engine,value.c,depth+1);if error!=squid_error::Error.none {let __cleanup_result_7_0: u32 = 0; let __cleanup_result_7_1: Error = error; {if !saved {for edge in children.items {freeText(edge.name);}}children.deinit(edge_pool);} return __cleanup_result_7_0, __cleanup_result_7_1;}self_.nodes.items[id].effects=squid_support::some(effects);}
  },
  array,list,cursor,resolver,provider=>{
   let child,error=self_.typeNode(engine,value.a,depth+1);if error!=squid_error::Error.none {let __cleanup_result_8_0: u32 = 0; let __cleanup_result_8_1: Error = error; {if !saved {for edge in children.items {freeText(edge.name);}}children.deinit(edge_pool);} return __cleanup_result_8_0, __cleanup_result_8_1;}let error=pushOwned(children,canonicalEdge(Edge{ty:child}));if error!=squid_error::Error.none {let __cleanup_result_9_0: u32 = 0; let __cleanup_result_9_1: Error = error; {if !saved {for edge in children.items {freeText(edge.name);}}children.deinit(edge_pool);} return __cleanup_result_9_0, __cleanup_result_9_1;}
   if value.tag==squid_check_types::Tag.provider {let effects,error=self_.row(engine,value.c,depth+1);if error!=squid_error::Error.none {let __cleanup_result_10_0: u32 = 0; let __cleanup_result_10_1: Error = error; {if !saved {for edge in children.items {freeText(edge.name);}}children.deinit(edge_pool);} return __cleanup_result_10_0, __cleanup_result_10_1;}self_.nodes.items[id].effects=squid_support::some(effects);}
  },
  product,record=>{for index in value.b {if self_.remaining==0 {self_.truncated=true;break;}var field=squid_check_types::Field{0,0};if value.tag==squid_check_types::Tag.record {field=engine.types.recordField(value,index);}else {field.ty=engine.types.list(squid_check_types::List{value.a,value.b})[index];}let child,error=self_.typeNode(engine,field.ty,depth+1);if error!=squid_error::Error.none {let __cleanup_result_11_0: u32 = 0; let __cleanup_result_11_1: Error = error; {if !saved {for edge in children.items {freeText(edge.name);}}children.deinit(edge_pool);} return __cleanup_result_11_0, __cleanup_result_11_1;}var name=squid_support::none<const u8[:]>();if field.name!=0 {name=squid_support::some<const u8[:]>(self_.saveName(engine.pool.get(field.name)));}let error=pushOwned(children,canonicalEdge(Edge{name,child}));if error!=squid_error::Error.none {freeText(name);let __cleanup_result_12_0: u32 = 0; let __cleanup_result_12_1: Error = error; {if !saved {for edge in children.items {freeText(edge.name);}}children.deinit(edge_pool);} return __cleanup_result_12_0, __cleanup_result_12_1;}}},_=>{},
 }
 let span,error=self_.save(children.items);if error!=squid_error::Error.none {let __cleanup_result_13_0: u32 = 0; let __cleanup_result_13_1: Error = error; {if !saved {for edge in children.items {freeText(edge.name);}}children.deinit(edge_pool);} return __cleanup_result_13_0, __cleanup_result_13_1;}self_.nodes.items[id].children=span;saved=true;let __cleanup_result_14_0: u32 = id; let __cleanup_result_14_1: Error = squid_error::Error.none; {if !saved {for edge in children.items {freeText(edge.name);}}children.deinit(edge_pool);} return __cleanup_result_14_0, __cleanup_result_14_1;
 {if !saved {for edge in children.items {freeText(edge.name);}}children.deinit(edge_pool);} }
recursive fn row<E>(self_:Builder&,engine:E&,input:u32,depth:i64)->u32,Error {
 if !self_.budget(depth) {return 0,squid_error::Error.none;}let id,error=self_.addNode(Node{kind:Kind.effects});if error!=squid_error::Error.none {return 0,error;}let resolved,error=engine.types.resolveEffects(input,0);if error!=squid_error::Error.none {return 0,error;}let row=engine.types.effects.node(resolved);
 var children=squid_support_pooled_buffer::Buffer<Edge>{};
 for index in row.labels.len {
  if !self_.budget(depth+1) {break;}let label=engine.types.effects.list(row.labels)[index];let operation=engine.types.operation(label);let op,error=self_.addNode(Node{kind:Kind.operation,identity:squid_support::some(operation.identity)});if error!=squid_error::Error.none {let __cleanup_result_15_0: u32 = 0; let __cleanup_result_15_1: Error = error; {children.deinit(edge_pool);} return __cleanup_result_15_0, __cleanup_result_15_1;}
  if label==squid_check_types::foreign_operation {self_.nodes.items[op].name=squid_support::some<const u8[:]>(self_.saveName("Foreign"));}else {for template in engine.effect_templates {if template.identity==operation.identity {self_.nodes.items[op].name=squid_support::some<const u8[:]>(self_.saveName(engine.pool.get(template.name)));break;}}}
  var arguments=squid_support_pooled_buffer::Buffer<Edge>{};
  for index in operation.arguments.len {if self_.remaining==0 {self_.truncated=true;break;}let argument=engine.types.list(operation.arguments)[index];let child,error=self_.typeNode(engine,argument,depth+1);if error!=squid_error::Error.none {let __cleanup_result_16_0: u32 = 0; let __cleanup_result_16_1: Error = error; {arguments.deinit(edge_pool);} {children.deinit(edge_pool);} return __cleanup_result_16_0, __cleanup_result_16_1;}let error=pushOwned(arguments,canonicalEdge(Edge{ty:child}));if error!=squid_error::Error.none {let __cleanup_result_17_0: u32 = 0; let __cleanup_result_17_1: Error = error; {arguments.deinit(edge_pool);} {children.deinit(edge_pool);} return __cleanup_result_17_0, __cleanup_result_17_1;}}
  let span,error=self_.save(arguments.items);if error!=squid_error::Error.none {let __cleanup_result_18_0: u32 = 0; let __cleanup_result_18_1: Error = error; {arguments.deinit(edge_pool);} {children.deinit(edge_pool);} return __cleanup_result_18_0, __cleanup_result_18_1;}self_.nodes.items[op].children=span;let error=pushOwned(children,canonicalEdge(Edge{ty:op}));if error!=squid_error::Error.none {let __cleanup_result_19_0: u32 = 0; let __cleanup_result_19_1: Error = error; {arguments.deinit(edge_pool);} {children.deinit(edge_pool);} return __cleanup_result_19_0, __cleanup_result_19_1;}
  {arguments.deinit(edge_pool);} }
 match row.tail {
  closed=>{},formal payload=>{let child,error=self_.typeNode(engine,payload.value,depth+1);if error!=squid_error::Error.none {let __cleanup_result_20_0: u32 = 0; let __cleanup_result_20_1: Error = error; {children.deinit(edge_pool);} return __cleanup_result_20_0, __cleanup_result_20_1;}let error=pushOwned(children,canonicalEdge(Edge{ty:child}));if error!=squid_error::Error.none {let __cleanup_result_21_0: u32 = 0; let __cleanup_result_21_1: Error = error; {children.deinit(edge_pool);} return __cleanup_result_21_0, __cleanup_result_21_1;}},
  variable payload=>{var tail:u32=0;if self_.budget(depth+1) {let child,error=self_.addNode(Node{kind:Kind.row_variable,variable:squid_support::some(payload.value)});if error!=squid_error::Error.none {let __cleanup_result_22_0: u32 = 0; let __cleanup_result_22_1: Error = error; {children.deinit(edge_pool);} return __cleanup_result_22_0, __cleanup_result_22_1;}tail=child;}let error=pushOwned(children,canonicalEdge(Edge{ty:tail}));if error!=squid_error::Error.none {let __cleanup_result_23_0: u32 = 0; let __cleanup_result_23_1: Error = error; {children.deinit(edge_pool);} return __cleanup_result_23_0, __cleanup_result_23_1;}},
  parameter payload=>{var tail:u32=0;if self_.budget(depth+1) {let child,error=self_.addNode(Node{kind:Kind.row_parameter,variable:squid_support::some(payload.value)});if error!=squid_error::Error.none {let __cleanup_result_24_0: u32 = 0; let __cleanup_result_24_1: Error = error; {children.deinit(edge_pool);} return __cleanup_result_24_0, __cleanup_result_24_1;}tail=child;}let error=pushOwned(children,canonicalEdge(Edge{ty:tail}));if error!=squid_error::Error.none {let __cleanup_result_25_0: u32 = 0; let __cleanup_result_25_1: Error = error; {children.deinit(edge_pool);} return __cleanup_result_25_0, __cleanup_result_25_1;}},
 }
 let span,error=self_.save(children.items);if error!=squid_error::Error.none {let __cleanup_result_26_0: u32 = 0; let __cleanup_result_26_1: Error = error; {children.deinit(edge_pool);} return __cleanup_result_26_0, __cleanup_result_26_1;}self_.nodes.items[id].children=span;let __cleanup_result_27_0: u32 = id; let __cleanup_result_27_1: Error = squid_error::Error.none; {children.deinit(edge_pool);} return __cleanup_result_27_0, __cleanup_result_27_1;
 {children.deinit(edge_pool);} }
fn predicates<E>(self_:Builder&,engine:E&,scheme:squid_check_types::Scheme)->Span,Error {
 let start=self_.requirements.items.len as u32;
 for index in scheme.obligations.len {if self_.requirements.items.len==64 || self_.remaining==0 {self_.truncated=true;break;}let predicate=engine.obligations[scheme.obligations.start+index];if predicate.kind==squid_check_types::ObligationKind.callee_use {continue;}
  let subject,error=self_.typeNode(engine,predicate.ty,0);if error!=squid_error::Error.none {return Span{},error;}var argument=squid_support::none<u32>();var result=squid_support::none<u32>();var signature=squid_support::none<u32>();
  if predicate.other!=0 {let projected,error=self_.typeNode(engine,predicate.other,0);if error!=squid_error::Error.none {return Span{},error;}argument=squid_support::some(projected);}if predicate.result!=0 {let projected,error=self_.typeNode(engine,predicate.result,0);if error!=squid_error::Error.none {return Span{},error;}result=squid_support::some(projected);}if predicate.signature!=0 {let projected,error=self_.typeNode(engine,predicate.signature,0);if error!=squid_error::Error.none {return Span{},error;}signature=squid_support::some(projected);}
  var name=squid_support::none<const u8[:]>();if predicate.name!=0 {name=squid_support::some<const u8[:]>(self_.saveName(engine.pool.get(predicate.name)));}let error=pushOwned(self_.requirements,canonicalRequirement(Requirement{kind:predicate.kind,name:name,subject:subject,argument:argument,result:result,signature:signature,explicit:predicate.explicit}));if error!=squid_error::Error.none {freeText(name);return Span{},error;}
 }return Span{start,(self_.requirements.items.len as u32)-start},squid_error::Error.none;
}
fn finish(self_:Builder&,expected:u32,enclosing:Span)->Snapshot {var result=Snapshot{expected:expected,enclosing:enclosing}; let nodes=node_pool.alloc_slice(self_.nodes.items.len);for node,index in self_.nodes.items {nodes[index]=canonicalNode(node);self_.nodes.items[index].name=squid_support::none<const u8[:]>();}
 let edges=edge_pool.alloc_slice(self_.edges.items.len);for edge,index in self_.edges.items {edges[index]=canonicalEdge(edge);self_.edges.items[index].name=squid_support::none<const u8[:]>();}
 let scope=binding_pool.alloc_slice(self_.scope.items.len);for binding,index in self_.scope.items {scope[index]=canonicalBinding(binding);self_.scope.items[index].name=default<const u8[:]>();}
 let requirements=requirement_pool.alloc_slice(self_.requirements.items.len);for requirement,index in self_.requirements.items {requirements[index]=canonicalRequirement(requirement);self_.requirements.items[index].name=squid_support::none<const u8[:]>();}result.nodes=nodes;result.edges=edges;result.scope=scope;result.requirements=requirements;result.truncated=self_.truncated;return result;}
fn build<E>(engine:E&,source:u32,scope:squid_check_types::List,owner:u32)->Snapshot,Error {return buildNamed(engine,source,scope,owner,[]);}
fn buildNamed<E>(engine:E&,source:u32,scope:squid_check_types::List,owner:u32,scope_names:const u32[:])->Snapshot,Error {
 var builder=Builder{};let ignored,error=builder.addNode(Node{kind:Kind.truncated});if error!=squid_error::Error.none {let __cleanup_result_28_0: Snapshot = Snapshot{}; let __cleanup_result_28_1: Error = error; {builder.deinit();} return __cleanup_result_28_0, __cleanup_result_28_1;}var result=Snapshot{};
 let expected,error=builder.typeNode(engine,engine.expr_types[source],0);if error!=squid_error::Error.none {let __cleanup_result_29_0: Snapshot = Snapshot{}; let __cleanup_result_29_1: Error = error; {builder.deinit();} return __cleanup_result_29_0, __cleanup_result_29_1;}result.expected=expected;
 if owner!=0 {let enclosing,error=builder.predicates(engine,engine.bindings[owner].scheme);if error!=squid_error::Error.none {let __cleanup_result_30_0: Snapshot = Snapshot{}; let __cleanup_result_30_1: Error = error; {builder.deinit();} return __cleanup_result_30_0, __cleanup_result_30_1;}result.enclosing=enclosing;}
 for index in 0..min(scope.len,32) {let binding=engine.bindings[engine.types.list(scope)[index]];let ty,error=builder.typeNode(engine,binding.ty,0);if error!=squid_error::Error.none {let __cleanup_result_31_0: Snapshot = Snapshot{}; let __cleanup_result_31_1: Error = error; {builder.deinit();} return __cleanup_result_31_0, __cleanup_result_31_1;}let requirements,error=builder.predicates(engine,binding.scheme);if error!=squid_error::Error.none {let __cleanup_result_32_0: Snapshot = Snapshot{}; let __cleanup_result_32_1: Error = error; {builder.deinit();} return __cleanup_result_32_0, __cleanup_result_32_1;}var symbol=binding.name;if index<scope_names.len {symbol=scope_names[index];}let name=builder.saveName(engine.pool.get(symbol));let error=pushOwned(builder.scope,canonicalBinding(Binding{name,ty,requirements}));if error!=squid_error::Error.none {freeText(name);let __cleanup_result_33_0: Snapshot = Snapshot{}; let __cleanup_result_33_1: Error = error; {builder.deinit();} return __cleanup_result_33_0, __cleanup_result_33_1;}}
 if scope.len>32 {builder.truncated=true;}
 result=builder.finish(result.expected,result.enclosing);let __cleanup_result_34_0: Snapshot = result; let __cleanup_result_34_1: Error = squid_error::Error.none; {builder.deinit();} return __cleanup_result_34_0, __cleanup_result_34_1;
 {builder.deinit();} }

// Recover this owned diagnostic view without copying or retaining its live runs.
fn canonicalOwned(value:Snapshot)->Snapshot {
 let nodes=node_pool.realloc_slice(value.nodes,value.nodes.len);let edges=edge_pool.realloc_slice(value.edges,value.edges.len);let scope=binding_pool.realloc_slice(value.scope,value.scope.len);let requirements=requirement_pool.realloc_slice(value.requirements,value.requirements.len);
 if nodes.len!=0 {assert(squid_support::same_slice_identity(nodes,value.nodes));}if edges.len!=0 {assert(squid_support::same_slice_identity(edges,value.edges));}if scope.len!=0 {assert(squid_support::same_slice_identity(scope,value.scope));}if requirements.len!=0 {assert(squid_support::same_slice_identity(requirements,value.requirements));}
 for index in 0..nodes.len {nodes[index]=canonicalNode(nodes[index]);}for index in 0..edges.len {edges[index]=canonicalEdge(edges[index]);}for index in 0..scope.len {scope[index]=canonicalBinding(scope[index]);}for index in 0..requirements.len {requirements[index]=canonicalRequirement(requirements[index]);}
 return Snapshot{expected:value.expected,nodes:nodes,edges:edges,scope:scope,requirements:requirements,enclosing:value.enclosing,truncated:value.truncated};
}
