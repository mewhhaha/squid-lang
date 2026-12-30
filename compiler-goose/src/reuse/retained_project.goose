// A session retains the latest successful checked project and its Core.
// Each candidate reloads the project before deciding which interfaces still hold.
namespace squid_reuse_partial_dependency;
namespace builder = squid_check_core_builder;
namespace ast = squid_parse_ast;
namespace payload = squid_reuse_dependency_payload;
namespace project = squid_reuse_project;
namespace project_check = squid_reuse_project_check;
import .partial_dependency;
import reuse.project_check_engine;
import reuse.project_check_owners;
import parse.symbols;
import inference_limits;
import reuse.persistent_unit;
import check.typed_staging_names;

type Tree=ast::Tree;
type Unit=project::Unit;
type ModuleDebit=project_check::ModuleDebit;
reusable[] var retained_packet_tables:(const u8[:])[>..]=[];
reusable[] var retained_reuse_runs:bool[>..]=[];

struct Retained {
 source:Project=Project{..},
 checked:CheckedProject=CheckedProject{..},
 parsed_symbols:i64=0,
 seed_symbols:i64=0,
 inference_limit:u64=0,
 debits:ModuleDebit[:]=default<ModuleDebit[:]>(),
 packets:const u8[:][:]=default<const u8[:][:]>(),
 seed_owner:Owner=Owner{},
 compiled_modules:const squid_reuse_frozen_dependency::Module[:]=default<const squid_reuse_frozen_dependency::Module[:]>(),
 compiled_reuse:const bool[:]=default<const bool[:]>(),
 seed_from_standard:bool=false,
}

fn deinit(self_:Retained&) {
 self_.checked.deinit();
 self_.source.deinit();
 project_check::releaseModuleDebits(self_.debits);
 releaseRetainedPackets(self_.packets);
 if self_.compiled_reuse.len!=0 {
  let owned=retained_reuse_runs.realloc_slice(self_.compiled_reuse,self_.compiled_reuse.len);
  retained_reuse_runs.free_slice(owned);
 }
 self_.seed_owner.release();
 self_=Retained{};
}

fn compiledModule(self_:const Retained&,id:i64)->const squid_reuse_frozen_dependency::Module? {
 if id==0 || id>self_.compiled_modules.len {return null;}
 if self_.compiled_reuse.len!=0 && !self_.compiled_reuse[id-1] {return null;}
 return self_.compiled_modules[id-1];
}

fn adoptSeed(self_:Retained&,seed:Owner,modules:const squid_reuse_frozen_dependency::Module[:],
             reuse:const bool[:],seed_symbols:i64,from_standard:bool)->Error {
 if modules.len==0 {return Error.none;}
 let retained_seed,err=seed.retain();
 if err!=Error.none {return err;}
 var copied_reuse=default<const bool[:]>();
 if reuse.len!=0 {
  let buf=retained_reuse_runs.alloc_slice(reuse.len);
  for flag,i in reuse {buf[i]=flag;}
  copied_reuse=buf;
 }
 self_.seed_owner=retained_seed;
 self_.compiled_modules=retained_seed.sharedModules(modules);
 self_.compiled_reuse=copied_reuse;
 self_.seed_symbols=seed_symbols;
 self_.seed_from_standard=from_standard;
 return Error.none;
}

fn adopt(self_:Retained&,source:Project&,checked:CheckedProject&,parsed_symbols:i64,debits:const ModuleDebit[:],full_order:const u32[:]=default<const u32[:]>()) {
 self_.adoptSource(source,parsed_symbols,debits,full_order);
 self_.checked=project_check::canonicalOwnedResult(checked);
 checked=CheckedProject{..};
}

fn adoptSource(self_:Retained&,source:Project&,parsed_symbols:i64,debits:const ModuleDebit[:],full_order:const u32[:]=default<const u32[:]>()) {
 assert(self_.source.lease==0 && self_.checked.owner.slot==0);
 // This checkpoint owns every loaded unit. Portable dependency catalogs
 // have a separate lifetime in the project session.
 project::restoreOrder(source,full_order);
 self_.source=project::withCompiled(source,default<const squid_reuse_frozen_dependency::Module[:]>(),default<const bool[:]>());
 self_.parsed_symbols=parsed_symbols;
 if self_.compiled_modules.len==0 {self_.seed_symbols=parsed_symbols;}
 self_.inference_limit=squid_inference_limits::configured();
 self_.debits=project_check::canonicalModuleDebits(debits);
 source=Project{..};
}

fn completeFrom(self_:Retained&,previous:Retained&) {
 if self_.packets.len!=0 {
  let next=retained_packet_tables.realloc_slice(self_.packets,self_.packets.len);
  let old=retained_packet_tables.realloc_slice(previous.packets,previous.packets.len);
  for packet,index in old {
   if next[index].len!=0 {continue;}
   next[index]=packet;
   old[index]=default<const u8[:]>();
  }
  return;
 }
 project_check::moveSkippedModules(self_.checked,previous.checked,self_.compiled_modules.len,self_.compiled_reuse);
}

fn allocateRetainedPackets(length:i64)->const u8[:][:] {
 let packets=retained_packet_tables.alloc_slice(length);
 for &entry in packets {entry=default<const u8[:]>();}
 return packets;
}

fn releaseRetainedPackets(packets:const u8[:][:]) {
 if packets.len==0 {return;}
 for packet in packets {project_check::releaseOwned(packet);}
 retained_packet_tables.free_slice(packets);
}

fn adoptPersistent(self_:Retained&,source:Project&,symbols:squid_parse_symbols::Pool&,parsed:i64,debits:const ModuleDebit[:],packets:const u8[:][:],full_order:const u32[:]=default<const u32[:]>()) {
 source.symbols.deinit();
 source.symbols=squid_parse_symbols::canonical(symbols);
 symbols=squid_parse_symbols::Pool{..};
 self_.adoptSource(source,parsed,debits,full_order);
 let owned=retained_packet_tables.realloc_slice(packets,packets.len);
 assert(squid_support::same_slice_identity(owned,packets));
 self_.packets=owned;
}

fn prepareRetainableProject(source:Project&,entry_path:const u8[:],candidate:Retained&)->Preparation,Error {
 return prepareProject(source,entry_path,squid_support::none<const u8[:]>(),null,candidate);
}

fn prepareRetainableSeededProject(source:Project&,entry_path:const u8[:],seed:Owner,candidate:Retained&,
                                  raw_parsed_symbols:i64,full_order:const u32[:],
                                  from_standard:bool)->Preparation,Error {
 return prepareProject(source,entry_path,squid_support::none<const u8[:]>(),null,candidate,
                       seed,raw_parsed_symbols,full_order,from_standard);
}

fn sameSeedMask(previous:const Retained&,modules:const squid_reuse_frozen_dependency::Module[:],reuse:const bool[:])->bool {
 return !previous.seed_from_standard &&
        squid_support::same_slice_identity(modules,previous.compiled_modules) &&
        sameBools(reuse,previous.compiled_reuse);
}

fn prepareUnchangedRetained(previous:const Retained&,previous_core:const Prepared&)->Preparation,Error {
 var changed:bool[>..]=[];
 changed.resize(previous.source.units.len,false);
 let empty=CheckedProject{..};
 return prepareWithRetainedCore(previous.source,empty,previous,previous_core,changed[..]);
}

fn sameWords(left:const u32[:],right:const u32[:])->bool {
 if left.len!=right.len {return false;}
 for word,index in left {if word!=right[index] {return false;}}
 return true;
}

fn sameBools(left:const bool[:],right:const bool[:])->bool {
 if left.len!=right.len {return false;}
 for flag,index in left {if flag!=right[index] {return false;}}
 return true;
}

fn sameCompiledSeed(source:const Project&,previous:const Retained&)->bool {
 if source.compiled_modules.len==0 {
  return previous.compiled_modules.len==0 || previous.seed_from_standard;
 }
 if previous.seed_from_standard {return false;}
 return squid_support::same_slice_identity(source.compiled_modules,previous.compiled_modules) &&
        sameBools(source.compiled_reuse,previous.compiled_reuse);
}

// Only the root sees names following the dependency prefix. A committed
// packet from a dependency was checked and lowered within that prefix.
fn entryOnlyEdit(source:const Project&,previous:const Retained&)->bool {
 let old .= previous.source;
 if previous.packets.len==0 || old.lease==0 || source.entry==0 || source.entry!=old.entry ||
    source.units.len!=old.units.len || project::entryPacket(source).len==0 ||
    project::entryPacket(old).len==0 {return false;}
 if project::sameSource(source.unit(source.entry),old.unit(old.entry)) ||
    source.unit(source.entry).parse_start!=old.unit(old.entry).parse_start {return false;}
 for unit,i in source.units.items {
  if i+1!=source.entry && !project::sameSource(unit,old.units.items[i]) {return false;}
 }
 return true;
}
fn sameGraph(source:const Project&,previous:const Retained&,entry_only:bool,scoped:bool)->bool {
 let old:const Project& =previous.source;
 if old.lease==0 || source.diagnostics.len!=0 || !sameCompiledSeed(source,previous) || previous.inference_limit!=squid_inference_limits::configured() {return false;}
 if source.input_mode!=old.input_mode || source.entry!=old.entry || source.prelude_unit!=old.prelude_unit || source.units.len!=old.units.len || source.checking.workers!=old.checking.workers {return false;}
 if !sameWords(source.order.items,old.order.items) {return false;}
 var prefix=previous.parsed_symbols;
 if scoped {prefix=0;}
 else if entry_only {prefix=source.unit(source.entry).parse_start;}
 else if source.symbols.entries.len!=prefix {
  if previous.compiled_modules.len!=0 && source.symbols.entries.len==previous.seed_symbols {
   prefix=previous.seed_symbols;
  } else {return false;}
 }
 if !squid_parse_symbols::samePrefix(source.symbols,old.symbols,prefix) {return false;}
 if (scoped || entry_only) && previous.compiled_modules.len!=0 {
  if source.symbols.entries.len<previous.seed_symbols ||
     !squid_parse_symbols::samePrefix(source.symbols,old.symbols,previous.seed_symbols) {return false;}
 }
 for unit,index in source.units.items {
  let prior:const Unit& =old.units.items[index];
  if unit.filename!=prior.filename || source.symbols.get(unit.filename)!=old.symbols.get(prior.filename) || unit.implicit_prelude!=prior.implicit_prelude || unit.is_std!=prior.is_std {return false;}
  let id=(index+1) as u32;
  let imports=source.unitImports(id);
  let prior_imports=old.unitImports(id);
  if imports.len!=prior_imports.len {return false;}
  for item,at in imports {
   let prior=prior_imports[at];
   if item.path!=prior.path || source.symbols.get(item.path)!=old.symbols.get(prior.path) || item.declaration.node!=prior.declaration.node || item.target!=prior.target {return false;}
  }
 }
 return true;
}

recursive fn constructorHead(tree:const Tree&,id:u32,depth:i64)->bool {
 if id==0 || depth==256 {return false;}
 let node=tree.node(id);
 if node.tag==ast::tag_constructor_ref {return true;}
 if node.tag==ast::tag_apply || node.tag==ast::tag_group {return constructorHead(tree,node.a,depth+1);}
 return false;
}

// Only closed data constructors can introduce an editable leaf. This keeps
// the same types, ownership, effects and dispatch at every use of the value.
recursive fn initializerLeaves(tree:const Tree&,id:u32,leaves:u32[>..<]&,depth:i64)->bool {
 if id==0 || depth==256 {return false;}
 let node=tree.node(id);
 match node.tag {
  ast::tag_boolean=>{leaves.push(id);return true;},
  ast::tag_integer,ast::tag_float,ast::tag_string,ast::tag_unit,ast::tag_constructor_ref=>{return true;},
  ast::tag_group=>{return initializerLeaves(tree,node.a,leaves,depth+1);},
  ast::tag_apply=>{
   if !constructorHead(tree,node.a,depth+1) {return false;}
   return initializerLeaves(tree,node.a,leaves,depth+1) && initializerLeaves(tree,node.b,leaves,depth+1);
  },
  ast::tag_record=>{
   for child in tree.children(id) {
    if !initializerLeaves(tree,tree.node(child).b,leaves,depth+1) {return false;}
   }
   return true;
  },
  ast::tag_product=>{
   for child in tree.children(id) {if !initializerLeaves(tree,child,leaves,depth+1) {return false;}}
   return true;
  },
  _=>{return false;},
 }
}

fn markInitializerLeaves(tree:const Tree&,eligible:bool[:]) {
 var leaves:u32[>..<]=[];
 for root in tree.roots.items {
  if tree.node(root).tag!=ast::tag_value_decl {continue;}
  let decl=tree.value_decl(root);
  if decl.runtime || decl.function_declaration || decl.where.len!=0 || decl.attributes.len!=0 || decl.modifier!=0 {continue;}
  leaves.clear();
  if initializerLeaves(tree,decl.body,leaves,0) {for id in leaves {eligible[id]=true;}}
 }
}

fn boolToken(bytes:const u8[:],start:u32,end:u32,value:u32)->bool {
 if end<start || end>bytes.len {return false;}
 if value==1 {return bytes[start..end]=="true";}
 return value==0 && bytes[start..end]=="false";
}

fn sameInitializerShape(old:const Unit&,new_:const Unit&)->bool {
 let old_tree:const Tree& =old.tree;
 let new_tree:const Tree& =new_.tree;
 if old_tree.nodes.len!=new_tree.nodes.len || !sameWords(old_tree.roots.items,new_tree.roots.items) || !sameWords(old_tree.extra.items,new_tree.extra.items) {return false;}
 var eligible:bool[>..]=[];
 eligible.resize(old_tree.nodes.len,false);
 markInitializerLeaves(old_tree,eligible[..]);
 var old_end:u32=0;
 var new_end:u32=0;
 for node,index in old_tree.nodes.items {
  let next=new_tree.nodes.items[index];
  if node.tag!=next.tag || node.b!=next.b || node.c!=next.c {return false;}
  if node.a==next.a {continue;}
  if !eligible[index] {return false;}
  let old_span=old_tree.spans.items[index];
  let new_span=new_tree.spans.items[index];
  if !boolToken(old.source,old_span.start,old_span.end,node.a) || !boolToken(new_.source,new_span.start,new_span.end,next.a) {return false;}
  if old_span.start<old_end || new_span.start<new_end || old.source[old_end..old_span.start]!=new_.source[new_end..new_span.start] {return false;}
  old_end=old_span.end;
  new_end=new_span.end;
 }
 return old_end!=0 && old.source[old_end..]==new_.source[new_end..];
}

fn needsLiveValues(tree:const Tree&,symbols:const squid_parse_symbols::Pool&)->bool {
 if !tree.has_typed_staging {return false;}
 for node in tree.nodes.items {
  if node.tag!=ast::tag_intrinsic {continue;}
  let operation,staged=squid_check_typed_staging::lookup(symbols.get(node.a));
  if staged && operation!=squid_check_typed_staging::Op.evaluate {return true;}
 }
 return false;
}

fn unitNeedsLiveValues(unit:const Unit&,symbols:const squid_parse_symbols::Pool&)->bool {
 if unit.tree.lease==0 && unit.deferred_parse_id!=0 {return unit.deferred_live_values;}
 return needsLiveValues(unit.tree,symbols);
}

fn planModules(source:const Project&,previous:const Project&,changed:bool[:],propagates:bool[:])->bool,bool {
 var any_changed=false;
 var value_observer=false;
 for unit,index in source.units.items {
  let old:const Unit& =previous.units.items[index];
  value_observer=value_observer || unitNeedsLiveValues(unit,source.symbols);
  if project::sameSource(unit,old) {continue;}
  let uid=(index+1) as u32;
  if previous.isDeferred(uid) && previous.materializeUnit(uid)!=Error.none {return false,false;}
  if source.isDeferred(uid) && source.materializeUnit(uid)!=Error.none {return false,false;}
  if squid_check_check::hasNumericFailure(source.unit(uid).tree) {return false,false;}
  if index+1==source.prelude_unit || !sameInitializerShape(previous.unit(uid),source.unit(uid)) {
   propagates[index]=true;
  }
  changed[index]=true;
  any_changed=true;
 }
 if any_changed && value_observer {return false,false;}
 return any_changed,true;
}

fn includeDependents(source:const Project&,changed:bool[:]) {
 for unit in source.order.items {
  if changed[unit-1] {continue;}
  if source.unit(unit).implicit_prelude && changed[source.prelude_unit-1] {
   changed[unit-1]=true;
   continue;
  }
  for imported in source.unitImports(unit) {
   if changed[imported.target-1] {changed[unit-1]=true;break;}
  }
 }
}

fn prepareRetainedProject(source:Project&,previous:const Retained&,previous_core:const Prepared&,candidate:Retained&)->Preparation,Error {
 let seed_preserved=previous.compiled_modules.len==0 ||
    (source.symbols.entries.len>=previous.seed_symbols &&
     squid_parse_symbols::samePrefix(source.symbols,previous.source.symbols,previous.seed_symbols));
 let entry_only=seed_preserved && entryOnlyEdit(source,previous);
 let scoped=seed_preserved && previous.packets.len!=0 && source.lease!=0 && previous.source.lease!=0 &&
    project::projects[source.lease-1].parser_symbols.lease!=0 &&
    project::projects[previous.source.lease-1].parser_symbols.lease!=0;
 var common:i64=0;
 if scoped {
  let limit=min(previous.parsed_symbols,source.symbols.entries.len);
  if squid_parse_symbols::samePrefix(source.symbols,previous.source.symbols,limit) {common=limit;}
  while common<limit {
   let id=(common+1) as u32;
   if source.symbols.get(id)!=previous.source.symbols.get(id) {break;}
   common++;
  }
 }
 if !sameGraph(source,previous,entry_only,scoped) {return Preparation.inactive,Error.none;}
 var changed:bool[>..]=[];
 changed.resize(source.units.len,false);
 var propagates:bool[>..]=[];propagates.resize(changed.len,false);
 let edited,admitted=planModules(source,previous.source,changed[..],propagates[..]);
 if !admitted {return Preparation.inactive,Error.none;}
 if !edited {
  let empty=CheckedProject{..};
  return prepareWithRetainedCore(source,empty,previous,previous_core,changed[..]);
 }
 var affected:bool[>..]=[];affected.resize(changed.len,false);
 var symbol_shifted:bool[>..]=[];symbol_shifted.resize(changed.len,false);
 if scoped {
  for unit,i in source.units.items {
   let old=previous.source.units.items[i];
   if i+1==source.entry {
    symbol_shifted[i]=common<previous.parsed_symbols;
    affected[i]=symbol_shifted[i];
   } else {
    symbol_shifted[i]=old.visible_names>common;
    affected[i]=unit.visible_names!=old.visible_names || symbol_shifted[i];
   }
   if affected[i] {propagates[i]=true;}
  }
 }
 var edits:bool[>..]=[];
 var roots:bool[>..]=[];
 for dirty,i in changed {edits.push(dirty || propagates[i]);roots.push(propagates[i]);}
 includeDependents(source,propagates[..]);
 for dirty,i in propagates {if dirty {changed[i]=true;}}
 if previous.compiled_modules.len!=0 {
  for dirty,i in changed {
   if dirty && previous.compiledModule(i+1)!=null {return Preparation.inactive,Error.none;}
  }
 }
 if previous.debits.len!=source.units.len {return Preparation.inactive,Error.none;}
 var any_reused=false;
 for dirty in changed {any_reused=any_reused || !dirty;}
 if !any_reused {return Preparation.inactive,Error.none;}
 if previous.packets.len!=0 {
  return prepareRetainedPersistent(source,previous,previous_core,changed[..],affected[..],symbol_shifted[..],scoped || entry_only,candidate);
 }

 // A fallback starts with the loaded parser symbols exactly as they were.
 // Only this private pool receives names while the checker replays the prefix.
 var symbols,error=squid_parse_symbols::initPooled();
 if error!=Error.none {return declineRetained(error);}
 let debits=project_check::allocateModuleDebits(source.units.len);
 let rebuild=project_check::Rebuild{previous.source,edits[..],roots[..]};
 let value,error=prepareRetainedWithSymbols(source,previous,previous_core,rebuild,changed[..],symbols,debits,candidate);
 symbols.deinit();
 if candidate.source.lease==0 {project_check::releaseModuleDebits(debits);}
 return value,error;
}

fn prepareRetainedWithSymbols(source:Project&,previous:const Retained&,previous_core:const Prepared&,rebuild:project_check::Rebuild,changed:bool[:],symbols:squid_parse_symbols::Pool&,debits:ModuleDebit[:],candidate:Retained&)->Preparation,Error {
 let mat_err=source.materializeAllDeferred();
 if mat_err!=Error.none {return declineRetained(mat_err);}
 let error=project_check::replaySymbols(symbols,source.symbols,source.symbols.entries.len);
 if error!=Error.none {return declineRetained(error);}
 if previous.seed_symbols>source.symbols.entries.len {
  let serr=project_check::replaySymbols(symbols,previous.source.symbols,previous.seed_symbols);
  if serr!=Error.none {return declineRetained(serr);}
 }
 var checking=project::withCompiled(source,previous.compiled_modules,previous.compiled_reuse);
 checking.symbols=squid_parse_symbols::canonical(symbols);
 var checked,error=project_check::checkRetainedModules(checking,previous.checked,rebuild,changed,previous.debits,debits,previous.source.symbols);
 if error!=Error.none {return declineRetained(error);}
 if checked.diagnostics.len!=0 {checked.deinit();return Preparation.inactive,Error.none;}
 let result,error=prepareWithRetainedCore(checking,checked,previous,previous_core,changed);
 match result {
  ready=>{
   if previous.compiled_modules.len!=0 {
    let serr=candidate.adoptSeed(previous.seed_owner,previous.compiled_modules,previous.compiled_reuse,previous.seed_symbols,previous.seed_from_standard);
    if serr!=Error.none {
     candidate.deinit();
     var drop=result;
     drop.deinit();
     checked.deinit();
     return declineRetained(serr);
    }
   }
   let adopted_parsed=if previous.compiled_modules.len!=0 && source.symbols.entries.len==previous.seed_symbols {previous.seed_symbols} else {previous.parsed_symbols};
   source.symbols.deinit();
   source.symbols=squid_parse_symbols::canonical(symbols);
   symbols=squid_parse_symbols::Pool{..};
   candidate.adopt(source,checked,adopted_parsed,debits);
  },
  _=>{},
 }
 checked.deinit();
 return result,error;
}

fn declineRetained(error:Error)->Preparation,Error {
 if error==Error.out_of_memory {return Preparation.inactive,error;}
 return Preparation.inactive,Error.none;
}

fn prepareWithRetainedCore(source:const Project&,checked:const CheckedProject&,previous_retained:const Retained&,previous:const Prepared&,changed:const bool[:])->Preparation,Error {
 let owner,error=payload::init();
 if error!=Error.none {return Preparation.inactive,error;}
 var ready=Prepared{entry:source.entry,source_bytes:source.source_bytes,stats:Stats{body_elaborations:checked.body_elaborations,imported_schemes:checked.imported_schemes,normalization:checked.normalization},catalog_owner:owner};
 let complete,error=lowerWithRetainedCore(source,checked,previous_retained,previous,changed,ready);
 if !complete || error!=Error.none {ready.deinit();return declineRetained(error);}
 return Preparation.ready{publishPrepared(ready)},Error.none;
}

fn lowerWithRetainedCore(source:const Project&,checked:const CheckedProject&,previous_retained:const Retained&,previous:const Prepared&,changed:const bool[:],ready:Prepared&)->bool,Error {
 assert(changed.len==previous.units.len && changed.len==source.units.len);
 let error=allocateCatalog(ready,changed.len);
 if error!=Error.none {return false,error;}
 for edited,index in changed {
  let id=(index+1) as u32;
  let path,error=ready.catalog_owner.copy(source.filename(id));
  if error!=Error.none {return false,error;}
  ready.paths[index]=path;
  var issue=Error.none;
  if edited {issue=lowerCheckedUnit(source,checked.module(id).checked,id,ready,true);}
  else {issue=reuseRetainedCore(previous,index,ready,0,0,previous_retained.compiledModule(id)!=null);}
  if issue!=Error.none {return false,issue;}
 }
 return true,Error.none;
}

fn reuseRetainedCore(previous:const Prepared&,index:i64,ready:Prepared&,literal:u32=0,bits:u32=0,from_seed:bool=false)->Error {
 if previous.seed_owner.valid() && !ready.seed_owner.valid() {
  let owner,error=previous.seed_owner.retain();
  if error!=Error.none {return error;}
  ready.seed_owner=owner;
 }
 let prior=previous.unit_owners[index];
 if prior.tables.lease!=0 {
  let owner,error=prior.tables.retain();
  if error!=Error.none {return error;}
  ready.unit_owners[index].tables=owner;
 } else if !from_seed && ready.wire_owner.slot==0 && previous.wire_owner.slot!=0 {
  // The initial parallel check puts every unit's tables in one immutable packet.
  let owner,error=previous.wire_owner.retain();
  if error!=Error.none {return error;}
  ready.wire_owner=owner;
 }
 let units=previous.catalog_owner.mutable(previous.units);
 ready.units[index]=units[index];
 if literal!=0 {
  let owner,error=payload::init();
  if error!=Error.none {return error;}
  ready.unit_owners[index].nodes=owner;
  let nodes,error=payload::copy<squid_check_core::Node>(ready.unit_owners[index].nodes,units[index].nodes);
  if error!=Error.none {return error;}
  nodes[literal].a=bits;
  ready.units[index].nodes=nodes;
  ready.units[index].owner_id=squid_native::fresh_owner_id();
 } else if prior.nodes.lease!=0 {
  let owner,error=prior.nodes.retain();
  if error!=Error.none {return error;}
  ready.unit_owners[index].nodes=owner;
 }
 ready.borrowed[index]=literal==0;
 ready.unit_has_fork[index]=previous.unit_has_fork[index];
 return Error.none;
}

fn prepareRetainedPersistent(source:Project&,previous:const Retained&,previous_core:const Prepared&,changed:bool[:],affected:const bool[:],symbol_shifted:const bool[:],verified_suffix:bool,candidate:Retained&)->Preparation,Error {
 var symbols,error=squid_parse_symbols::initPooled();
 if error!=Error.none {return declineRetained(error);}
 let packets=allocateRetainedPackets(changed.len);
 let debits=project_check::allocateModuleDebits(changed.len);
 let value,error=checkRetainedPersistent(source,previous,previous_core,changed,affected,symbol_shifted,symbols,packets,debits,verified_suffix,candidate);
 symbols.deinit();
 if candidate.source.lease==0 {
  releaseRetainedPackets(packets);
  project_check::releaseModuleDebits(debits);
 }
 return value,error;
}

fn checkRetainedPersistent(source:Project&,previous:const Retained&,previous_core:const Prepared&,changed:bool[:],affected:const bool[:],symbol_shifted:const bool[:],symbols:squid_parse_symbols::Pool&,packets:const u8[:][:],debits:ModuleDebit[:],verified_suffix:bool,candidate:Retained&)->Preparation,Error {
 let parsed=source.symbols.entries.len;
 let error=project_check::replaySymbols(symbols,source.symbols,parsed);
 if error!=Error.none {return declineRetained(error);}
 var seed_symbols=parsed;
 if previous.seed_symbols>parsed {
  let serr=project_check::replaySymbols(symbols,previous.source.symbols,previous.seed_symbols);
  if serr!=Error.none {return declineRetained(serr);}
  seed_symbols=previous.seed_symbols;
 }
 var input=project::withCompiled(source,previous.compiled_modules,previous.compiled_reuse);
 input.symbols=squid_parse_symbols::canonical(symbols);
 let prepared,error=project_check::preparePersistentNames(input);
 if error!=Error.none {return declineRetained(error);}
 let end=symbols.entries.len;
 if !prepared || (!verified_suffix && end!=previous.source.symbols.entries.len) {return Preparation.inactive,Error.none;}
 var verified=seed_symbols;
 if verified_suffix {verified=end;}
 for index in verified..end {
  let id=(index+1) as u32;
  if symbols.get(id)!=previous.source.symbols.get(id) {return Preparation.inactive,Error.none;}
 }
 var engine,error=project_check::initPersistentWorker(input);
 if error!=Error.none {return declineRetained(error);}
 if previous.compiled_modules.len!=0 {engine.seed_symbols=previous.seed_symbols;}
 engine.persistent_previous=previous.packets;
 engine.persistent_candidate=packets;
 engine.persistent_changed=changed;
 let owner,error=payload::init();
 if error!=Error.none {engine.deinit();return declineRetained(error);}
 var ready=Prepared{entry:source.entry,source_bytes:source.source_bytes,catalog_owner:owner,..};
 let allocated=allocateCatalog(ready,changed.len);
 var failure=allocated;
 if failure==Error.none {failure=rebuildRetainedPersistent(engine,previous,previous_core,changed,affected,symbol_shifted,debits,packets,ready);}
 engine.deinit();
 if failure!=Error.none {ready.deinit();return declineRetained(failure);}
 if previous.compiled_modules.len!=0 {
  let serr=candidate.adoptSeed(previous.seed_owner,previous.compiled_modules,previous.compiled_reuse,previous.seed_symbols,previous.seed_from_standard);
  if serr!=Error.none {
   candidate.deinit();
   ready.deinit();
   return declineRetained(serr);
  }
 }
 candidate.adoptPersistent(source,symbols,parsed,debits,packets);
 return Preparation.ready{publishPrepared(ready)},Error.none;
}

// A U32 passed by value to an ordinary function has the same type, effects
// and ownership at every value. Keep source positions and the old interface
// only when the sole change is inside that one decimal token.
fn editedInteger(old:const Unit&,next:const Unit&)->u32 {
 if old.source.len!=next.source.len || old.tree.nodes.len!=next.tree.nodes.len {return 0;}
 var first:i64=0;
 while first<old.source.len && old.source[first]==next.source[first] {first++;}
 if first==old.source.len {return 0;}
 for node,i in next.tree.nodes.items {
  if node.tag!=ast::tag_integer {continue;}
  let span=next.tree.spans.items[i];
  if span.start>first || span.end<=first {continue;}
  let prior=old.tree.nodes.items[i];
  let before=old.tree.spans.items[i];
  if prior.tag!=node.tag || prior.a==node.a || prior.b!=0 || node.b!=0 || before.start!=span.start || before.end!=span.end {return 0;}
  for at in span.start..span.end {
   if old.source[at]<48 || old.source[at]>57 || next.source[at]<48 || next.source[at]>57 {return 0;}
  }
  if old.source[span.end..]!=next.source[span.end..] {return 0;}
  return i as u32;
 }
 return 0;
}

// Match the syntax and its checked use. An index, loop bound, pattern,
// intrinsic, or proof can depend on the value of an integer during checking.
fn boundIntegerCall(tree:const Tree&,literal:u32)->u32 {
 for node,i in tree.nodes.items {
  if node.tag!=ast::tag_let_stmt {continue;}
  let binding=tree.binding(i as u32);
  if binding.fallback!=0 || binding.where.len!=0 || tree.node(binding.pattern).tag!=ast::tag_pattern_name {continue;}
  var head=binding.value;
  var found=false;
  while tree.node(head).tag==ast::tag_apply {
   let apply=tree.node(head);
   if tree.node(apply.b).tag!=ast::tag_integer {break;}
   found=found || apply.b==literal;
   head=apply.a;
  }
  if found && tree.node(head).tag==ast::tag_name {return binding.value;}
 }
 return 0;
}

fn revisedCallLiteral(old:const Unit&,next:const Unit&,core:const Core&)->u32,u32 {
 let literal=editedInteger(old,next);
 if literal==0 {return 0,0;}
 let call=boundIntegerCall(next.tree,literal);
 if call==0 {return 0,0;}
 let span=next.tree.span(literal);
 let call_span=next.tree.span(call);
 var id:u32=0;
 var target:u32=0;
 for node,i in core.nodes {
  let site=core.spans[i];
  if site.start==span.start && site.end==span.end {
   if id!=0 || node.tag!=squid_check_core::Tag.constant || node.ty!=squid_check_types::u32_type ||
      node.a!=old.tree.node(literal).a {return 0,0;}
   id=i as u32;
  }
  if site.start==call_span.start && site.end==call_span.end && node.tag==squid_check_core::Tag.call {
   if target!=0 || core.calls[node.a].target.unit==0 || core.calls[node.a].target.unit==core.unit {return 0,0;}
   target=i as u32;
  }
 }
 if id==0 || target==0 {return 0,0;}
 let invocation=core.nodes[target];
 for operand in core.extra[invocation.b..invocation.b+invocation.c] {
  if operand==id {return id,next.tree.node(literal).a;}
 }
 return 0,0;
}

fn sameSymbolPrefix(old:const squid_parse_symbols::Pool&,next:const squid_parse_symbols::Pool&)->bool {
 if old.entries.len>next.entries.len || old.bytes.len>next.bytes.len {return false;}
 return squid_parse_symbols::samePrefix(old,next,old.entries.len);
}

fn sameTests(old: const Tree&, next: const Tree&) -> bool {
 if old.test_meta.len!=next.test_meta.len {return false;}
 for a,i in old.test_meta.items {
  let b=next.test_meta.items[i];
  if a.declaration!=b.declaration || a.display_name!=b.display_name || a.line!=b.line || a.is_trap!=b.is_trap {return false;}
 }
 return true;
}
fn sameTriviaSyntax(old:const Unit&,next:const Unit&,old_syms:const squid_parse_symbols::Pool&,next_syms:const squid_parse_symbols::Pool&)->bool {
 let ot:const Tree& =old.tree;
 let nt:const Tree& =next.tree;
 if ot.diagnostics.len!=0 || nt.diagnostics.len!=0 {return false;}
 if ot.has_typed_staging!=nt.has_typed_staging {return false;}
 if ot.nodes.len!=nt.nodes.len || !sameWords(ot.roots.items,nt.roots.items) || !sameWords(ot.extra.items,nt.extra.items) {return false;}
 if !sameSymbolPrefix(old_syms,next_syms) {return false;}
 for i in 0..ot.nodes.len {
  let a=ot.nodes.items[i];
  let b=nt.nodes.items[i];
  let sa=ot.spans.items[i];
  let sb=nt.spans.items[i];
  if a.tag!=b.tag || a.a!=b.a || a.b!=b.b || a.c!=b.c || sa.start!=sb.start || sa.end!=sb.end {return false;}
  if a.tag==ast::tag_string {
   if sa.end>old.source.len || sb.end>next.source.len || old.source[sa.start..sa.end]!=next.source[sb.start..sb.end] {return false;}
  }
 }
 return true;
}

fn spanInFunctionDecl(tree:const Tree&,span:ast::Span)->bool {
 for root in tree.roots.items {
  let rs=tree.span(root);
  if span.start<rs.start || span.end>rs.end {continue;}
  if tree.node(root).tag!=ast::tag_value_decl {return false;}
  let decl=tree.value_decl(root);
  if !decl.function_declaration || decl.where.len!=0 || decl.attributes.len!=0 {return false;}
  let bs=tree.span(decl.body);
  return span.start>=bs.start && span.end<=bs.end;
 }
 return false;
}

fn isSafeU32LiteralUse(core:const Core&,id:u32,old_bits:u32,new_bits:u32)->bool {
 for n,i in core.nodes {
  let tag=n.tag;
  match tag {
   invalid,constant,reference,constructor_function,primitive_function,panic,type_constructor,operation_value,contract_method,closure=>{},
   scalar=>{
    if n.a==id || n.b==id {
     match n.op {
      equal,not_equal,less,less_equal,greater,greater_equal,bit_and,bit_or,bit_xor=>{},
      add,sub,mul=>{ if old_bits<=1 || new_bits<=1 {return false;} },
      _=>{return false;},
     }
    }
   },
   associated=>{
    if n.a==id || n.b==id {
     match n.op {
      none,equal,not_equal,less,less_equal,greater,greater_equal,bit_and,bit_or,bit_xor=>{},
      add,sub,mul=>{ if old_bits<=1 || new_bits<=1 {return false;} },
      _=>{return false;},
     }
    }
   },
   logical,apply,if_value,if_stmt,bind,pattern_bind,return_,project,result_associated,product,record,construct,block_,suite,array,break_=>{},
   call=>{
    let ci=core.call(i as u32);
    for arg in ci.arguments {
     if arg==id {
      if ci.target.unit==0 && (ci.target.binding as i64)<core.bindings.len {
       if core.bindings[ci.target.binding].kind==squid_reuse_principal_interface::Kind.external && core.bindings[ci.target.binding].target.binding==0 {return false;}
      }
     }
    }
   },
   loop_=>{
    let li=core.loopInfo(i as u32);
    if li.first==id || li.end==id {return false;}
   },
   spark=>{
    let si=core.sparkInfo(i as u32);
    if si.source==id || si.end==id {return false;}
   },
   update=>{
    let ui=core.updateInfo(i as u32);
    if ui.root==id || ui.value==id {return false;}
    for st in core.updateSelectors(i as u32) {if st.index==id {return false;}}
   },
   match_=>{
    for inp in core.matchInputs(i as u32) {if inp==id {return false;}}
   },
   array_op,storage=>{
    for child in core.children(i as u32) {if child==id {return false;}}
   },
   _=>{
    if n.a==id || n.b==id || n.c==id {return false;}
    for child in core.children(i as u32) {if child==id {return false;}}
   },
  }
 }
 return true;
}

fn isSafeF32LiteralPatch(old_bits:u32,new_bits:u32)->bool {
 // Reject NaN/Inf, special peephole constants (0, -0, 1, 2, -2), or bounded-finite class changes.
 if (old_bits & 0x7f800000)==0x7f800000 || (new_bits & 0x7f800000)==0x7f800000 {return false;}
 if old_bits==0 || old_bits==0x80000000 || old_bits==0x3f800000 || old_bits==0x40000000 || old_bits==0xc0000000 {return false;}
 if new_bits==0 || new_bits==0x80000000 || new_bits==0x3f800000 || new_bits==0x40000000 || new_bits==0xc0000000 {return false;}
 let old_le1=(old_bits & 0x7fffffff)<=0x3f800000;
 let new_le1=(new_bits & 0x7fffffff)<=0x3f800000;
 if old_le1!=new_le1 {return false;}
 let old_bf=(old_bits & 0x7f800000)<0x50000000;
 let new_bf=(new_bits & 0x7f800000)<0x50000000;
 return old_bf==new_bf;
}

fn revisedScalarLiteral(old:const Unit&,next:const Unit&,core:const Core&)->u32,u32 {
 let ot:const Tree& =old.tree;
 let nt:const Tree& =next.tree;
 if ot.has_typed_staging || nt.has_typed_staging {return 0,0;}
 if old.source.len!=next.source.len || ot.nodes.len!=nt.nodes.len {return 0,0;}
 if !sameWords(ot.roots.items,nt.roots.items) || !sameWords(ot.extra.items,nt.extra.items) {return 0,0;}
 var first:i64=0;
 while first<old.source.len && old.source[first]==next.source[first] {first++;}
 if first==old.source.len {return 0,0;}
 var lit:u32=0;
 for i in 0..nt.nodes.len {
  let a=ot.nodes.items[i];
  let b=nt.nodes.items[i];
  let sa=ot.spans.items[i];
  let sb=nt.spans.items[i];
  if sa.start!=sb.start || sa.end!=sb.end {return 0,0;}
  if a.tag!=b.tag {return 0,0;}
  if a.a!=b.a || a.b!=b.b || a.c!=b.c {
   if a.tag==ast::tag_integer && (a.b!=0 || b.b!=0) {return 0,0;}
   if lit!=0 {return 0,0;}
   if a.tag!=ast::tag_integer && a.tag!=ast::tag_float {return 0,0;}
   if (sb.start as i64)>first || (sb.end as i64)<=first {return 0,0;}
   lit=i as u32;
  }
 }
 if lit==0 {return 0,0;}
 let span=nt.spans.items[lit];
 if old.source[span.end..]!=next.source[span.end..] {return 0,0;}
 if !spanInFunctionDecl(nt,span) {return 0,0;}
 for pat in core.patterns {
  if pat.span.start==span.start && pat.span.end==span.end {return 0,0;}
 }
 let old_bits=ot.nodes.items[lit].a;
 let new_bits=nt.nodes.items[lit].a;
 let is_float=nt.nodes.items[lit].tag==ast::tag_float;
 if is_float && (old_bits==0x7f800000 || new_bits==0x7f800000 || !isSafeF32LiteralPatch(old_bits,new_bits)) {return 0,0;}
 var want_ty=squid_check_types::u32_type;
 if is_float {want_ty=squid_check_types::f32_type;}
 var id:u32=0;
 for node,i in core.nodes {
  let site=core.spans[i];
  if site.start==span.start && site.end==span.end {
   if id!=0 || node.tag!=squid_check_core::Tag.constant || node.ty!=want_ty || node.a!=old_bits {return 0,0;}
   id=i as u32;
  }
 }
 if id==0 {return 0,0;}
 if !is_float && !isSafeU32LiteralUse(core,id,old_bits,new_bits) {return 0,0;}
 return id,new_bits;
}

// Parsing a declaration with the same source and linked symbol prefix
// produces the same syntax. Compare the complete declaration slice so string
// contents, layout, and syntax stored outside the fixed node fields count.
fn sameAstSubtree(old:const Unit&,a:u32,next:const Unit&,b:u32)->bool {
 if a==0 || b==0 {return a==b;}
 let before=old.tree.span(a);
 let after=next.tree.span(b);
 return before.end>=before.start && after.end>=after.start &&
  old.tree.node(a).tag==next.tree.node(b).tag &&
  old.source[before.start..before.end]==next.source[after.start..after.end];
}

fn sameSyntheticImport(old:const Unit&,a:u32,next:const Unit&,b:u32)->bool {
 let before=old.tree.span(a);
 let after=next.tree.span(b);
 if before.end>before.start || after.end>after.start {return false;}
 let ai=old.tree.import_decl(a);
 let bi=next.tree.import_decl(b);
 if ai.path!=bi.path || ai.namespace_!=bi.namespace_ || ai.bindings.len!=bi.bindings.len {return false;}
 let ab=old.tree.list(ai.bindings);
 let bb=next.tree.list(bi.bindings);
 for item,i in ab {
  let left=old.tree.import_binding(item);
  let right=next.tree.import_binding(bb[i]);
  if left.name!=right.name || left.alias!=right.alias {return false;}
 }
 return true;
}

fn selectiveRoots(old:const Unit&,next:const Unit&,skip_root:bool[>..]&)->bool {
 let a:const Tree& =old.tree;
 let b:const Tree& =next.tree;
 if a.diagnostics.len!=0 || b.diagnostics.len!=0 || a.has_typed_staging || b.has_typed_staging ||
    !sameTests(a,b) || a.roots.len!=b.roots.len {return false;}
 var edited:i64=0;
 var unchanged:i64=0;
 for ar,index in a.roots.items {
  let br=b.roots.items[index];
  let tag=a.node(ar).tag;
  if tag!=b.node(br).tag {return false;}
  if tag!=ast::tag_value_decl {
   let sp_a=a.span(ar);
   let sp_b=b.span(br);
   let same_root=if tag==ast::tag_import_decl && (sp_a.end<=sp_a.start || sp_b.end<=sp_b.start) {
    sameSyntheticImport(old,ar,next,br)
   } else {
    sameAstSubtree(old,ar,next,br)
   };
   if !same_root {return false;}
   skip_root.push(true);
   continue;
  }
  let av=a.value_decl(ar);
  let bv=b.value_decl(br);
  let at=ast::declaration_traits(a,ar);
  let bt=ast::declaration_traits(b,br);
  if av.name!=bv.name || at.private!=bt.private || at.published!=bt.published || at.is_opaque!=bt.is_opaque ||
     av.runtime!=bv.runtime || av.exported!=bv.exported || av.modifier!=bv.modifier ||
     av.function_declaration!=bv.function_declaration || av.where.len!=bv.where.len ||
     !sameAstSubtree(old,av.annotation,next,bv.annotation) ||
     !sameAstSubtree(old,av.where_node,next,bv.where_node) ||
     av.attributes.len!=bv.attributes.len {return false;}
  for attr,i in a.list(av.attributes) {
   if !sameAstSubtree(old,attr,next,b.list(bv.attributes)[i]) {return false;}
  }
  let a_lambda=a.node(av.body).tag==ast::tag_lambda;
  let b_lambda=b.node(bv.body).tag==ast::tag_lambda;
  if a_lambda!=b_lambda {return false;}
  let same=sameAstSubtree(old,ar,next,br) && sameAstSubtree(old,av.body,next,bv.body);
  if same {unchanged+=1;}
  else {
   if !a_lambda || av.attributes.len!=0 || av.runtime {return false;}
   var first:u32=1;
   if index!=0 {first=a.roots.items[index-1]+1;}
   for node in a.nodes.items[first..ar] {
    if node.tag==ast::tag_fork_expr {return false;}
   }
   edited+=1;
   if edited>16 {return false;}
  }
  skip_root.push(same);
 }
 return edited!=0 && unchanged>=1;
}

fn trySelectiveRetainedUnit(engine:project_check::Engine&,unit:u32,old_tree:const Tree&,previous:const Core&,skip_root:const bool[:],ready:Prepared&)->bool,Error {
 let source=engine.source.unit(unit);
 // Bound the append-only tables even when one session keeps editing the
 // same body. A normal rebuild drops unreachable versions of edited bodies.
 // The imported associated catalog contributes stable external bindings even
 // when the module has a small syntax tree. Splices reuse those bindings.
 let binding_budget=2*source.tree.nodes.len+previous.associated.len;
 if previous.nodes.len>2*source.tree.nodes.len || previous.bindings.len>binding_budget {
  return false,Error.none;
 }
 var checked=default<squid_check_check::Checked>();
 let check=squid_phase_profile::enter(squid_phase_profile::Phase.check);
 let error=engine.checkModuleBody(unit,previous,skip_root,checked);
 check.exit();
 if error!=Error.none {
  return false,error;
 }
 let timing=squid_phase_profile::enter(squid_phase_profile::Phase.lower);
 // Synthetic template imports have zero-width interior spans appended at the
 // end of `roots`, and `@[derive]`/`@[receiver]` roots can share or precede
 // their parent's start. Build monotonic source shifts from non-empty roots.
 var raw_shifts:builder::SourceShift[>..]=[];
 for root,index in old_tree.roots.items {
  let old_sp=old_tree.span(root);
  let new_sp=source.tree.span(source.tree.roots.items[index]);
  if old_sp.end<=old_sp.start || new_sp.end<=new_sp.start {continue;}
  let start=old_sp.start;
  let next=new_sp.start as i64-start;
  raw_shifts.push(builder::SourceShift{start:start,offset:next});
 }
 for i in 1..raw_shifts.len {
  let item=raw_shifts[i];
  var j=i;
  while j>0 && raw_shifts[j-1].start>item.start {
   raw_shifts[j]=raw_shifts[j-1];
   j-=1;
  }
  raw_shifts[j]=item;
 }
 var shifts:builder::SourceShift[>..]=[];
 var offset:i64=0;
 for item,i in raw_shifts {
  if i+1<raw_shifts.len && raw_shifts[i+1].start==item.start {continue;}
  if item.offset==offset {continue;}
  shifts.push(item);
  offset=item.offset;
 }
 let core,error=builder::lowerRetainedUnitSelective(source.tree,engine.source.symbols,checked,project_check::moduleOrigins(engine.source),previous,skip_root,shifts[..]);
 timing.exit();
 if error==Error.none {
  ready.stats.body_elaborations+=checked.body_elaborations;
  ready.stats.imported_schemes+=checked.imported_schemes;
  ready.stats.normalization.merge(checked.types.normalization);
  ready.installUnit(unit,core,source.tree.nodes.len-1);
  ready.spliced_unit=unit;
 }
 checked.deinit();
 return error==Error.none,error;
}

// Checks the earlier source of `unit` again to see which functions an edit changed. The
// session keeps only the packet of that check, which does not tell them apart.
fn findChangedFunctions(engine:project_check::Engine&,unit:u32,old:const Unit&,change:project_check::InterfaceChange&)->Error {
 let current=engine.source.unit(unit);
 var edited=project_check::InterfaceChange{changed:true,..};
 if !project_check::editedFunctions(old,current,engine.source.symbols,edited) {return Error.none;}
 let resolution=engine.resolution_remaining;
 let associated=engine.associated_remaining;
 let symbol_count=engine.source.symbols.entries.len;
 let slots=project_check::moduleSlots(engine.result);
 let kept=slots[unit-1];
 slots[unit-1]=squid_support::none<project_check::Module>();
 let visible=current.visible_names;
 let source=current;
 engine.source.units.items[unit-1]=old;
 engine.source.units.items[unit-1].visible_names=visible;
 let continued,error=engine.checkOrdered(unit);
 if error==Error.none && continued && engine.diagnostics.items.len==0 && slots[unit-1].present &&
    project_check::sameButFunctions(old.tree,slots[unit-1].value,source.tree,kept.value,edited.names()) {
  change=edited;
 }
 if slots[unit-1].present {slots[unit-1].value.deinit();}
 slots[unit-1]=kept;
 engine.source.units.items[unit-1]=source;
 engine.resolution_remaining=resolution;
 engine.associated_remaining=associated;
 if error!=Error.none {return error;}
 if !continued || engine.persistentCache().error!=Error.none || engine.diagnostics.items.len!=0 ||
    engine.source.symbols.entries.len!=symbol_count {return Error.invalid_artifact;}
 return Error.none;
}

fn rebuildRetainedPersistent(engine:project_check::Engine&,previous:const Retained&,previous_core:const Prepared&,changed:bool[:],affected:const bool[:],symbol_shifted:const bool[:],debits:ModuleDebit[:],packets:const u8[:][:],ready:Prepared&)->Error {
 let owned=retained_packet_tables.realloc_slice(packets,packets.len);
 let cache .= engine.persistentCache();
 // An unchanged packet certifies the complete catalog that a caller reads.
 // Forward a changed transitive origin even through an identical re-export.
 var changes:project_check::InterfaceChange[>..]=[];
 for _ in changed.len {changes.push(project_check::InterfaceChange{});}
 if engine.source.compiled_modules.len!=0 {
  var in_order:bool[>..]=[];
  in_order.resize(changed.len,false);
  for u in engine.source.order.items {if u!=0 && u<=in_order.len {in_order[u-1]=true;}}
  for _,index in engine.source.compiled_modules {
   let id=(index+1) as u32;
   if in_order[index] || engine.source.compiledModule(id)==null {continue;}
   let path,perr=ready.catalog_owner.copy(engine.source.filename(id));
   if perr!=Error.none {return perr;}
   ready.paths[index]=path;
   let debit=previous.debits[index];
   if debit.resolution>engine.resolution_remaining || debit.associated>engine.associated_remaining {return Error.invalid_artifact;}
   engine.resolution_remaining-=debit.resolution;
   engine.associated_remaining-=debit.associated;
   debits[index]=debit;
   let rerr=reuseRetainedCore(previous_core,index,ready,0,0,true);
   if rerr!=Error.none {return rerr;}
  }
 }
 for unit in engine.source.order.items {
  let index=unit-1;
  let path,error=ready.catalog_owner.copy(engine.source.filename(unit));
  if error!=Error.none {return error;}
  ready.paths[index]=path;
  var inherited=false;
  if changed[index] {
   inherited=project_check::reaches(engine.source,unit,changes[..]);
   changed[index]=affected[index] || inherited || !project::sameSource(engine.source.unit(unit),previous.source.unit(unit));
  }
  var literal:u32=0;
  var bits:u32=0;
  if changed[index] {
   if previous.source.isDeferred(unit) {
    let merr=previous.source.materializeUnit(unit);
    if merr!=Error.none {return merr;}
   }
   if engine.source.isDeferred(unit) {
    let merr=engine.source.materializeUnit(unit);
    if merr!=Error.none {return merr;}
   }
  }
  if changed[index] && !inherited && !affected[index] && sameTests(previous.source.unit(unit).tree,engine.source.unit(unit).tree) {
   if sameTriviaSyntax(previous.source.unit(unit),engine.source.unit(unit),previous.source.symbols,engine.source.symbols) {
    changed[index]=false;
   } else {
    literal,bits=revisedCallLiteral(previous.source.unit(unit),engine.source.unit(unit),previous_core.units[index]);
    if literal==0 {
     literal,bits=revisedScalarLiteral(previous.source.unit(unit),engine.source.unit(unit),previous_core.units[index]);
    }
    if literal!=0 {changed[index]=false;}
   }
  }
  if !changed[index] {
   let debit=previous.debits[index];
   if debit.resolution>engine.resolution_remaining || debit.associated>engine.associated_remaining {return Error.invalid_artifact;}
   engine.resolution_remaining-=debit.resolution;
   engine.associated_remaining-=debit.associated;
   debits[index]=debit;
   let error=reuseRetainedCore(previous_core,index,ready,literal,bits,previous.compiledModule(unit)!=null);
   if error!=Error.none {return error;}
   continue;
  }
  let resolution=engine.resolution_remaining;
  let associated=engine.associated_remaining;
  let symbol_count=engine.source.symbols.entries.len;
  cache.current=unit;
  if inherited && unit!=engine.source.entry && engine.source.units.items[index].visible_names<engine.source.symbols.entries.len {
   engine.source.units.items[index].visible_names=engine.source.symbols.entries.len;
  }
  engine.selectUnitNames(unit);
  if !inherited && !symbol_shifted[index] && sameSymbolPrefix(previous.source.symbols,engine.source.symbols) {
   var skip_root:bool[>..]=[];
   if selectiveRoots(previous.source.unit(unit),engine.source.unit(unit),skip_root) {
    let accepted,error=trySelectiveRetainedUnit(engine,unit,previous.source.unit(unit).tree,previous_core.units[index],skip_root[..],ready);
    if error==Error.out_of_memory {return error;}
    if engine.source.symbols.outsideView() || engine.source.symbols.missing_name ||
       engine.source.symbols.entries.len!=symbol_count {return Error.invalid_artifact;}
    if accepted {
     owned[index]=project_check::copyOwned(previous.packets[index]);
     let debit=previous.debits[index];
     // The prior debit covers unchanged work. Charge the trial's projections
     // too, so a selective success cannot give later modules more budget.
     if debit.resolution>resolution || debit.associated>engine.associated_remaining {return Error.invalid_artifact;}
     engine.resolution_remaining=resolution-debit.resolution;
     engine.associated_remaining-=debit.associated;
     debits[index]=ModuleDebit{debit.resolution,associated-engine.associated_remaining,symbol_count};
     cache.current=0;
     continue;
    }
    engine.resolution_remaining=resolution;
    engine.associated_remaining=associated;
   }
  }
  let check=squid_phase_profile::enter(squid_phase_profile::Phase.check);
  let continued,error=engine.checkOrdered(unit);
  check.exit();
  if error!=Error.none {return error;}
  if !continued || cache.error!=Error.none || engine.source.symbols.missing_name || engine.diagnostics.items.len!=0 {
   if cache.error!=Error.none {return cache.error;}
   return Error.invalid_artifact;
  }
  let slots=project_check::moduleSlots(engine.result);
  let module:const project_check::Module& =slots[index].value;
  var packet:u8[>..<]=[];
  let freeze=squid_phase_profile::enter(squid_phase_profile::Phase.freeze);
  let encoded=project_check::encodePersistentInterface(engine.source.unit(unit).tree,module.checked,module.exports,packet);
  freeze.exit();
  if encoded!=Error.none {return encoded;}
  changes[index].changed=inherited || symbol_shifted[index] || packet[..]!=previous.packets[index];
  owned[index]=project_check::copyOwned(packet[..]);
  let lowered=lowerCheckedUnit(engine.source,module.checked,unit,ready,true);
  if lowered!=Error.none {return lowered;}
  if engine.source.symbols.outsideView() || engine.source.symbols.missing_name || engine.source.symbols.entries.len!=symbol_count {return Error.invalid_artifact;}
  ready.stats.body_elaborations+=module.checked.body_elaborations;
  ready.stats.imported_schemes+=module.checked.imported_schemes;
  ready.stats.normalization.merge(module.checked.types.normalization);
  debits[index]=ModuleDebit{resolution-engine.resolution_remaining,associated-engine.associated_remaining,symbol_count};
  if changes[index].changed && !inherited && !affected[index] && unit!=engine.source.entry &&
     sameSymbolPrefix(previous.source.symbols,engine.source.symbols) {
   let error=findChangedFunctions(engine,unit,previous.source.unit(unit),changes[index]);
   if error!=Error.none {return error;}
  }
  slots[index].value.deinit();
  slots[index]=squid_support::none<project_check::Module>();
  cache.current=0;
 }
 return Error.none;
}
