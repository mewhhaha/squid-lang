// One live checker context supplies typed producer services during inference.
namespace squid_reuse_project_check;
namespace check = squid_check_check;
namespace opt = squid_support;
import .project_check;
import inference_limits;
import phase_profile;
struct SourceModule {validation:check::SourceValidation,exports:Export[:],valid:bool}
struct CompiledCatalog {values:ValueCatalog=ValueCatalog{..},exports:Export[:]=default<Export[:]>(),declarations:check::SourceDeclaration[:]=default<check::SourceDeclaration[:]>()}
enum CatalogOwner {inactive,typed{value:const Checked&},source{value:const check::SourceValidation&},frozen{value:const squid_reuse_principal_interface::Interface&}}
struct CatalogModule {owner:CatalogOwner=CatalogOwner.inactive,exports:const Export[:]=default<const Export[:]>(),valid:bool=false,summaries:const check::SchemeSummary[:]=default<const check::SchemeSummary[:]>(),values:const ValueCatalog?=null}
fn catalog(self_:CatalogModule)->check::DeclarationCatalog {match self_.owner {
 typed payload=>{return check::declarationCatalog(payload.value);},source payload=>{return check::declarationCatalog(payload.value);},
 frozen payload=>{return check::ImportedCatalog{frozen:opt::Option<check::FrozenProducer>{true,check::frozenProducer(payload.value,self_.summaries)},kind:check::ImportedCatalog_kind.catalog,index:0,origin:0, ..}.catalog();},inactive=>{abort("inactive project declaration catalog");},
}}
fn declaration(self_:CatalogModule,binding:u32)->check::SourceDeclaration {match self_.owner {
 typed payload=>{return check::sourceDeclaration(payload.value.bindings[binding]);},source payload=>{return payload.value.declarations[binding];},
 frozen payload=>{return check::ImportedCatalog{frozen:opt::Option<check::FrozenProducer>{true,check::frozenProducer(payload.value,self_.summaries)},kind:check::ImportedCatalog_kind.catalog,index:0,origin:0, ..}.declaration(binding);},inactive=>{abort("inactive project declaration catalog");},
}}
fn resolved(self_:CatalogModule,node:u32)->u32 {match self_.owner {typed payload=>{return payload.value.resolved[node];},source payload=>{return payload.value.resolved[node];},_=>{abort("source resolution requires a live source catalog");}}}
enum Editor {none,query{value:EditorQuery}}

struct DiagnosticBuffer {storage:Diagnostic[:]=default<Diagnostic[:]>(),items:Diagnostic[:]=default<Diagnostic[:]>()}
struct Engine {
 // The diagnostic that used up the shared budget, and the modules after it.
 budget_issue:i64=-1,budget_modules:i64=0,budget_blocked:bool=false,budget_units:bool[:]=default<bool[:]>(),
 source:Project=Project{..},result:CheckedProject=CheckedProject{..},diagnostics:DiagnosticBuffer=DiagnosticBuffer{..},
 retained:const CheckedProject?=null,
 persistent_cache:u32=0,
 compact_associated:bool=false,
 allow_embedded_prelude:bool=false,
 typed_values:ValueCatalog[:]=default<ValueCatalog[:]>(),
 prelude_producer_slot:u32=0,
 prelude_methods_slot:u32=0,
 persistent_previous:const u8[:][:]=default<const u8[:][:]>(),
 persistent_candidate:const u8[:][:]=default<const u8[:][:]>(),
 persistent_changed:const bool[:]=default<const bool[:]>(),
 seed_symbols:i64=0,
 source_validation:bool=false,prepare_names:bool=false,resolution_remaining:i64=1000000,associated_remaining:i64=1000000,editor:Editor=Editor.none,
 source_modules:opt::Option<SourceModule>[:]=default<opt::Option<SourceModule>[:]>(),compiled_catalogs:CompiledCatalog[:]=default<CompiledCatalog[:]>(),
}
reusable[] var source_module_runs:opt::Option<SourceModule>[>..]=[];
reusable[] var compiled_catalog_runs:CompiledCatalog[>..]=[];
reusable[] var source_declaration_runs:check::SourceDeclaration[>..]=[];
reusable[] var typed_value_runs:ValueCatalog[>..]=[];
reusable[] var budget_unit_runs:bool[>..]=[];
reusable var serial_prelude_producers:PersistentProducer[>..]=[];
reusable var serial_prelude_methods:check::PreludeMethods[>..]=[];
fn push(self_:DiagnosticBuffer&,value:Diagnostic)->Error {let length=self_.items.len;let error=squid_support_pooled_buffer::ensure(self_,length+1,owned_Diagnostic);if error!=Error.none {return error;}let storage=owned_Diagnostic.realloc_slice(self_.storage,self_.storage.len);assert(opt::same_slice_identity(storage,self_.storage));storage[length]=canonicalOwnedDiagnostic(value);self_.items=storage[..length+1];return Error.none;}
fn appendSourceDiagnostics(self_:Engine&)->Error {
 let count=self_.source.diagnostics.len;for index in 0..count {let diagnostic=squid_reuse_project::diagnosticAt(self_.source,index);let error=self_.diagnostics.push(Diagnostic{unit:diagnostic.unit,span:diagnostic.span,code:Code.source_validation,source:opt::Option<squid_reuse_project::Diagnostic>{true,diagnostic},..});if error!=Error.none {return error;}}
 return Error.none;
}
fn initEngine(source:Project,editor:Editor)->Engine,Error {
 let result,error=initResult();if error!=Error.none {return Engine{..},error;}
 return Engine{source:source,result:result,associated_remaining:min(squid_inference_limits::configured(),9223372036854775807 as u64) as i64,editor:editor,..},Error.none;
}
fn deinitSourceModules(self_:Engine&) {
 for &item in self_.source_modules {if item.present {item.value.validation.deinit();releaseOwned(item.value.exports);}}
 if self_.source_modules.len!=0 {source_module_runs.free_slice(self_.source_modules);}self_.source_modules=default<opt::Option<SourceModule>[:]>();
 for catalog in self_.compiled_catalogs {releaseOwned(catalog.values.slots);releaseOwned(catalog.exports);if catalog.declarations.len!=0 {source_declaration_runs.free_slice(catalog.declarations);}}
 if self_.compiled_catalogs.len!=0 {compiled_catalog_runs.free_slice(self_.compiled_catalogs);}self_.compiled_catalogs=default<CompiledCatalog[:]>();
}
fn deinitDiagnostics(self_:Engine&) {for &item in self_.diagnostics.items {item.deinit();}squid_support_pooled_buffer::deinit(self_.diagnostics,owned_Diagnostic);}
fn deinit(self_:Engine&) {
 if self_.prelude_methods_slot!=0 {check::releasePreludeMethods(serial_prelude_methods[self_.prelude_methods_slot-1]);serial_prelude_methods.free(self_.prelude_methods_slot-1);self_.prelude_methods_slot=0;}
 if self_.prelude_producer_slot!=0 {deinitPersistentProducer(serial_prelude_producers[self_.prelude_producer_slot-1]);serial_prelude_producers.free(self_.prelude_producer_slot-1);self_.prelude_producer_slot=0;}
 for vc in self_.typed_values {releaseOwned(vc.slots);}
 if self_.typed_values.len!=0 {typed_value_runs.free_slice(self_.typed_values);self_.typed_values=default<ValueCatalog[:]>();}
 if self_.budget_units.len!=0 {budget_unit_runs.free_slice(self_.budget_units);self_.budget_units=default<bool[:]>();}
 self_.deinitPersistentProducers();self_.deinitDiagnostics();self_.deinitSourceModules();self_.result.deinit();self_=Engine{..};
}
fn markBudgetUnit(self_:Engine&,unit:u32) {
 if unit==0 || unit>self_.source.units.len {return;}
 if self_.budget_units.len==0 {
  self_.budget_units=budget_unit_runs.alloc_slice(self_.source.units.len);
  for &flag in self_.budget_units {flag=false;}
 }
 self_.budget_units[unit-1]=true;
}
fn isBudgetBlocked(self_:const Engine&,unit:u32)->bool {
 return unit!=0 && unit<=self_.budget_units.len && self_.budget_units[unit-1];
}
fn initTypedValues(self_:Engine&,count:i64) {
 if count==0 || self_.typed_values.len!=0 {return;}
 self_.typed_values=typed_value_runs.alloc_slice(count);
 for &vc in self_.typed_values {vc=ValueCatalog{..};}
}
fn checkedModule(self_:const Engine&,unit:u32)->const Module? {
 if unit<=self_.result.modules.len && self_.result.modules[unit-1].present {return self_.result.modules[unit-1].value;}
 let retained .= self_.retained;
 if retained && unit!=0 && unit<=retained.modules.len && retained.modules[unit-1].present {return retained.modules[unit-1].value;}
 return null;
}
fn catalogModule(self_:const Engine&,unit:u32,binding:u32=0)->opt::Option<CatalogModule> {
 if unit==0 || unit>self_.source.units.len {return opt::none<CatalogModule>();}let compiled .= self_.source.compiledModule(unit);if compiled {return opt::some(CatalogModule{CatalogOwner.frozen{compiled.interface},self_.compiled_catalogs[unit-1].exports,true,default<const check::SchemeSummary[:]>(),self_.compiled_catalogs[unit-1].values, ..});}
 let producer .= self_.persistentProducer(unit,binding);
 if producer {return opt::some(CatalogModule{CatalogOwner.frozen{producer.interface},producer.exports,true,producer.summaries,producer.values, ..});}
 if unit==1 && self_.prelude_producer_slot!=0 {let pp .= serial_prelude_producers[self_.prelude_producer_slot-1];return opt::some(CatalogModule{CatalogOwner.frozen{pp.interface},pp.exports,true,pp.summaries,pp.values, ..});}
 if self_.source_validation {if unit<=self_.source_modules.len && self_.source_modules[unit-1].present {let source:const SourceModule& =self_.source_modules[unit-1].value;return opt::some(CatalogModule{CatalogOwner.source{source.validation},source.exports,source.valid, ..});}}
 else {let module .= self_.checkedModule(unit);if module {
  var vals:const ValueCatalog?=null;
  if unit<=self_.typed_values.len && self_.typed_values[unit-1].slots.len!=0 {vals .= self_.typed_values[unit-1];}
  return opt::some(CatalogModule{CatalogOwner.typed{module.checked},module.exports,module.valid,default<const check::SchemeSummary[:]>(),vals, ..});
 }}
 return opt::none<CatalogModule>();
}
fn headerImport(self_:const Engine&,target:ExternalTarget,origin:u32)->check::SourceHeader {
 assert(self_.source_validation);let module=self_.catalogModule(target.unit);assert(module.present);let declaration=module.value.declaration(target.binding);return check::SourceHeader{ capability_parameters:declaration.capability_parameters, target:target, named_function:declaration.named_function, origin:origin, .. };
}
fn initCompiledCatalogs(self_:Engine&)->Error {
 self_.compiled_catalogs=compiled_catalog_runs.alloc_slice(self_.source.compiled_modules.len);for &value in self_.compiled_catalogs {value=CompiledCatalog{..};}
 for module,index in self_.source.compiled_modules {if self_.source.compiledModule(index+1)==null {continue;}let exports=owned_Export.alloc_slice(module.exports.len);for old,at in module.exports {exports[at]=Export{old.name,old.target,old.kind,old.catalog, ..};}self_.compiled_catalogs[index].exports=exports;
 if !self_.source_validation {self_.compiled_catalogs[index].values=indexValues((index+1) as u32,exports);}
 if self_.source_validation {let declarations=source_declaration_runs.alloc_slice(module.interface.bindings.len);self_.compiled_catalogs[index].declarations=declarations;let view=check::ImportedCatalog{frozen:opt::Option<check::FrozenProducer>{true,check::frozenProducer(module.interface)},kind:check::ImportedCatalog_kind.catalog,index:0,origin:0, ..};for at in declarations.len {declarations[at]=view.declaration(at as u32);}}}return Error.none;
}
fn diagnostic(self_:Engine&,unit:u32,span:Span,code:Code)->Error {return self_.diagnostics.push(Diagnostic{unit:unit,span:span,code:code, ..});}
fn checkOrdered(self_:Engine&,unit:u32)->bool,Error {
 if self_.source.input_mode==squid_reuse_project::InputMode.source && unit==self_.source.entry {let issue=check::sourceImportDiagnostic(self_.source.unit(unit).tree);if issue.present {if self_.diagnostics.items.len==0 {let error=self_.diagnostics.push(Diagnostic{unit:unit,span:issue.value.span,code:Code.semantic,semantic:opt::some(issue.value.code), ..});if error!=Error.none {return false,error;}}return false,Error.none;}}
 let error=self_.checkModule(unit);return error==Error.none,error;
}

struct ModuleDebit {resolution:i64=0,associated:i64=0,symbols_after:i64=0}
reusable[] var module_debit_runs:ModuleDebit[>..]=[];
fn allocateModuleDebits(count:i64)->ModuleDebit[:] {
 let debits=module_debit_runs.alloc_slice(count);
 for &debit in debits {debit=ModuleDebit{};}
 return debits;
}
fn canonicalModuleDebits(debits:const ModuleDebit[:])->ModuleDebit[:] {
 if debits.len==0 {return default<ModuleDebit[:]>();}
 let run=module_debit_runs.realloc_slice(debits,debits.len);
 assert(opt::same_slice_identity(run,debits));
 return run;
}
fn releaseModuleDebits(debits:const ModuleDebit[:]) {if debits.len!=0 {module_debit_runs.free_slice(debits);}}

// The modules of a rebuild. `before` is the checkpoint's source, and `edited`
// the modules that cannot be taken from it whatever their dependencies are.
struct Rebuild {before:const Project&,edited:const bool[:],propagates:const bool[:]}

// The caller has verified that every skipped module's checker inputs are
// equivalent to the checkpoint. Replay its global budget and symbol changes
// at exactly its original position, including for independent modules.
// `changed` holds the edited modules and all that depend on them, and loses
// those that no change of an interface reaches.
fn checkRetainedModules(source:Project,retained:const CheckedProject&,rebuild:Rebuild,changed:bool[:],debits:const ModuleDebit[:],candidate_debits:ModuleDebit[:],symbols:const squid_parse_symbols::Pool&)->CheckedProject,Error {
 let timing=squid_phase_profile::enter(squid_phase_profile::Phase.check);
 var engine,error=initEngine(source,Editor.none);
 if error!=Error.none {timing.exit();return CheckedProject{..},error;}
 engine.retained .= retained;
 engine.compact_associated=true;
 engine.initTypedValues(changed.len);
 if source.compiled_modules.len!=0 {
  let cerr=engine.initCompiledCatalogs();
  if cerr!=Error.none {engine.deinit();timing.exit();return CheckedProject{..},cerr;}
 }
 if changed.len!=0 && !changed[0] && retained.used_embedded_prelude && source.compiledModule(1)==null {
  let ok,_,_,perr=engine.tryLoadEmbeddedPrelude();
  if perr!=Error.none || !ok {engine.deinit();timing.exit();return CheckedProject{..},if perr!=Error.none {perr} else {Error.invalid_artifact};}
  engine.result.used_embedded_prelude=true;
 }
 for edited,idx in changed {
  if !edited && idx<retained.modules.len && retained.modules[idx].present && retained.modules[idx].value.valid {
   engine.typed_values[idx]=indexValues((idx+1) as u32,canonicalExports(retained.modules[idx].value.exports));
  }
 }
 if engine.prelude_methods_slot==0 {engine.populateSerialPreludeMethods();}
 var in_order:bool[>..]=[];
 in_order.resize(changed.len,false);
 for u in source.order.items {if u!=0 && u<=in_order.len {in_order[u-1]=true;}}
 for _,idx in source.compiled_modules {
  if in_order[idx] || source.compiledModule(idx+1)==null {continue;}
  let debit=debits[idx];
  if debit.resolution>engine.resolution_remaining || debit.associated>engine.associated_remaining {
   engine.deinit();timing.exit();return CheckedProject{..},Error.invalid_artifact;
  }
  engine.resolution_remaining-=debit.resolution;
  engine.associated_remaining-=debit.associated;
  candidate_debits[idx]=debit;
 }
 let error=checkChangedModules(engine,retained,rebuild,changed,debits,candidate_debits,symbols);
 if error!=Error.none {engine.deinit();timing.exit();return CheckedProject{..},error;}
 let result=finishProject(engine);
 engine.deinit();timing.exit();
 return result,Error.none;
}

fn checkChangedModules(self_:Engine&,retained:const CheckedProject&,rebuild:Rebuild,changed:bool[:],debits:const ModuleDebit[:],candidate_debits:ModuleDebit[:],symbols:const squid_parse_symbols::Pool&)->Error {
 let error=self_.result.allocateModules(changed.len);
 if error!=Error.none {return error;}
 var changes:InterfaceChange[>..]=[];
 for _ in changed.len {changes.push(InterfaceChange{});}
 for unit in self_.source.order.items {
  let index=unit-1;
  var inherited=false;
  if changed[index] {
   inherited=reaches(self_.source,unit,changes[..]);
   if !inherited && !rebuild.edited[index] {
    changed[index]=false;
    self_.typed_values[index]=indexValues(unit,canonicalExports(retained.modules[index].value.exports));
   }
  }
  let before=self_.source.symbols.entries.len;
  let debit=debits[unit-1];
  if debit.symbols_after<before {return Error.invalid_artifact;}
  if changed[unit-1] {
   let resolution=self_.resolution_remaining;
   let associated=self_.associated_remaining;
   let continued,error=self_.checkOrdered(unit);
   if error!=Error.none {return error;}
   if !continued || self_.diagnostics.items.len!=0 {return Error.invalid_artifact;}
   if self_.source.symbols.entries.len!=debit.symbols_after {return Error.invalid_artifact;}
   for index in before..debit.symbols_after {
    let symbol=(index+1) as u32;
    if self_.source.symbols.get(symbol)!=symbols.get(symbol) {return Error.invalid_artifact;}
   }
   candidate_debits[unit-1]=ModuleDebit{resolution-self_.resolution_remaining,associated-self_.associated_remaining,debit.symbols_after};
   changes[index]=self_.interfaceChange(retained,rebuild,unit,inherited);
  } else {
   if debit.resolution>self_.resolution_remaining || debit.associated>self_.associated_remaining {return Error.invalid_artifact;}
   self_.resolution_remaining-=debit.resolution;
   self_.associated_remaining-=debit.associated;
   let error=replaySymbols(self_.source.symbols,symbols,debit.symbols_after);
   if error!=Error.none {return error;}
   candidate_debits[unit-1]=debit;
  }
 }
 return Error.none;
}

// A dependency that changed can reach further through types that this module passes on.
fn interfaceChange(self_:const Engine&,retained:const CheckedProject&,rebuild:Rebuild,unit:u32,inherited:bool)->InterfaceChange {
 let index=unit-1;
 if !inherited && !rebuild.propagates[index] {return InterfaceChange{};}
 if inherited || !retained.modules[index].present || unit==self_.source.entry {return InterfaceChange{changed:true,..};}
 let old .= retained.modules[index].value;
 let next .= self_.result.modules[index].value;
 let old_tree .= rebuild.before.unit(unit).tree;
 let next_tree .= self_.source.unit(unit).tree;
 var before:u8[>..<]=[];
 var after:u8[>..<]=[];
 if encodePersistentInterface(old_tree,old.checked,old.exports,before)!=Error.none ||
    encodePersistentInterface(next_tree,next.checked,next.exports,after)!=Error.none {return InterfaceChange{changed:true,..};}
 if before[..]==after[..] {return InterfaceChange{};}
 var change=InterfaceChange{changed:true,..};
 if !editedFunctions(rebuild.before.unit(unit),self_.source.unit(unit),self_.source.symbols,change) ||
    !sameButFunctions(old_tree,old,next_tree,next,change.names()) {change.count=0;}
 return change;
}

fn replaySymbols(pool:squid_parse_symbols::Pool&,original:const squid_parse_symbols::Pool&,end:i64)->Error {
 if pool.entries.len==0 && end<=original.entries.len {
  return pool.appendUniqueSlice(original,0,end);
 }
 for index in pool.entries.len..end {
  let symbol=(index+1) as u32;
  let actual,error=pool.intern_hashed(original.get(symbol),original.entries.items[index].hash);
  if error!=Error.none {return error;}
  if actual!=symbol {return Error.invalid_artifact;}
 }
 return Error.none;
}


// Candidate dependencies are published in source order. A changed module never
// receives the previous body or interface at its old ordinal.
fn retainedPersistentPacket(self_:const Engine&,unit:u32)->const u8[:] {
 if unit==0 || unit>self_.persistent_changed.len {return default<const u8[:]>();}
 if self_.persistent_changed[unit-1] {return self_.persistent_candidate[unit-1];}
 return self_.persistent_previous[unit-1];
}
