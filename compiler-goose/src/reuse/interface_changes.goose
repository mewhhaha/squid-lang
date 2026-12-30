// Which importers an edit can reach.
//
// A rebuild compares the interface of each checked module with the one before.
// When only the declarations of some plain functions differ, a module that
// imports other names from it reads the same facts as before.
namespace squid_reuse_project_check;
namespace ast = squid_parse_ast;
namespace check = squid_check_check;
import .project_check;
import .persistent_unit;
import .project;
import parse.ast;
import parse.symbols;

type Unit=squid_reuse_project::Unit;

// What importers of a module have to know about a rebuild of it.
struct InterfaceChange {
 changed:bool=false,
 // When there are any, only these functions differ. Every name, type, method and other declaration is as it was.
 functions:u32[16]=[0;16],
 count:i64=0,
}
fn names(self_:const InterfaceChange&)->const u32[:] {return self_.functions[..self_.count];}

fn sameSyntax(old:const Unit&,a:u32,next:const Unit&,b:u32)->bool {
 if a==0 || b==0 {return a==b;}
 let before=old.tree.span(a);
 let after=next.tree.span(b);
 return before.end>=before.start && after.end>=after.start &&
  old.tree.node(a).tag==next.tree.node(b).tag &&
  old.source[before.start..before.end]==next.source[after.start..after.end];
}

// Notes the names of the functions that differ. False when something else differs,
// or a method does, which importers find without its name.
fn editedFunctions(old:const Unit&,next:const Unit&,symbols:const squid_parse_symbols::Pool&,change:InterfaceChange&)->bool {
 let a .= old.tree;
 let b .= next.tree;
 if a.diagnostics.len!=0 || b.diagnostics.len!=0 || a.has_typed_staging || b.has_typed_staging || a.roots.len!=b.roots.len {return false;}
 for ar,index in a.roots.items {
  let br=b.roots.items[index];
  if a.node(ar).tag!=b.node(br).tag {return false;}
  if a.node(ar).tag!=ast::tag_value_decl {
   if !sameSyntax(old,ar,next,br) {return false;}
   continue;
  }
  let av=a.value_decl(ar);
  let bv=b.value_decl(br);
  let at=ast::declaration_traits(a,ar);
  let bt=ast::declaration_traits(b,br);
  if av.name!=bv.name || at.private!=bt.private || at.published!=bt.published || at.is_opaque!=bt.is_opaque ||
     av.runtime!=bv.runtime || av.exported!=bv.exported || av.modifier!=bv.modifier ||
     av.function_declaration!=bv.function_declaration || av.attributes.len!=bv.attributes.len {return false;}
  for attr,i in a.list(av.attributes) {
   if !sameSyntax(old,attr,next,b.list(bv.attributes)[i]) {return false;}
  }
  if sameSyntax(old,ar,next,br) && sameSyntax(old,av.body,next,bv.body) && sameSyntax(old,av.annotation,next,bv.annotation) &&
     sameSyntax(old,av.where_node,next,bv.where_node) {continue;}
  if !av.function_declaration || av.runtime || av.exported || change.count==change.functions.len {return false;}
  for byte in symbols.get(av.name) {if byte=='.' {return false;}}
  change.functions[change.count]=av.name;
  change.count++;
 }
 return change.count!=0;
}

// Whether two checks of one module differ only in the interfaces of the functions `names`.
fn sameButFunctions(old_tree:const ast::Tree&,old:const Module&,next_tree:const ast::Tree&,next:const Module&,names:const u32[:])->bool {
 var omitted:u32[>..<]=[];
 for name in names {
  var found:u32=0;
  for binding,index in next.checked.bindings {
   if binding.kind!=check::Kind.global || binding.name!=name {continue;}
   if found!=0 || index>=old.checked.bindings.len {return false;}
   let before=old.checked.bindings[index];
   if before.kind!=binding.kind || before.name!=name || before.private!=binding.private {return false;}
   found=index as u32;
  }
  if found==0 {return false;}
  omitted.push(found);
 }
 var before:u8[>..<]=[];
 var after:u8[>..<]=[];
 if encodePersistentInterface(old_tree,old.checked,old.exports,before,default<const u8[:]>(),omitted[..])!=Error.none {return false;}
 if encodePersistentInterface(next_tree,next.checked,next.exports,after,default<const u8[:]>(),omitted[..])!=Error.none {return false;}
 return before[..]==after[..];
}

// Whether every import that `unit` has of `target` names what it takes, and none of `names`.
fn importsOthers(source:const Project&,unit:u32,target:u32,names:const u32[:])->bool {
 if names.len==0 || (source.isDeferred(unit) && source.materializeUnit(unit)!=Error.none) {return false;}
 let tree .= source.unit(unit).tree;
 for edge in source.unitImports(unit) {
  if edge.target!=target {continue;}
  let tag=tree.node(edge.declaration.node).tag;
  if tag!=ast::tag_import_decl {return false;}
  let import_=tree.import_decl(edge.declaration.node);
  if import_.namespace_!=0 || import_.bindings.len==0 {return false;}
  for item in tree.list(import_.bindings) {
   if tree.node(item).tag!=ast::tag_import_binding {return false;}
   let name=tree.import_binding(item).name;
   for changed in names {if name==changed {return false;}}
  }
 }
 return true;
}

// Whether a rebuilt dependency of `unit` can make its check come out differently.
fn reaches(source:const Project&,unit:u32,changes:const InterfaceChange[:])->bool {
 if source.unit(unit).implicit_prelude && changes[source.prelude_unit-1].changed {return true;}
 for edge in source.unitImports(unit) {
  let change .= changes[edge.target-1];
  if change.changed && !importsOthers(source,unit,edge.target,change.names()) {return true;}
 }
 return false;
}
