// Public constructors publish only complete ownership.
namespace squid_reuse_project_check;
import .project_check;
import phase_profile;
import work_counters;
fn checkProject<E>(executor:E&,source:Project,spent:ModuleDebit=ModuleDebit{},compact_associated:bool=false)->CheckedProject,Error {return checkProjectMode(executor,source,Editor.none,false,default<ModuleDebit[:]>(),spent,compact_associated,false);}
// One request-local checker graph, with a shared work budget across modules.
fn checkProjectForEditor<E>(executor:E&,source:Project,query:EditorQuery)->CheckedProject,Error {return checkProjectMode(executor,source,Editor.query{query},false,default<ModuleDebit[:]>());}
// checkProject for callers that publish only the first diagnostic. Checking
// stops after the first module that reports one, so `diagnostics` is a
// non-empty prefix of the complete check's list exactly when that list is
// non-empty, and later modules stay unchecked.
fn checkProjectToFirstDiagnostic<E>(executor:E&,source:Project,compact_associated:bool=false,allow_embedded_prelude:bool=false)->CheckedProject,Error {return checkProjectMode(executor,source,Editor.none,true,default<ModuleDebit[:]>(),ModuleDebit{},compact_associated,allow_embedded_prelude);}
fn checkProjectToFirstDiagnosticTracked(source:Project,debits:ModuleDebit[:],compact_associated:bool=false,allow_embedded_prelude:bool=false)->CheckedProject,Error {
 assert(source.checking.workers<=1 && debits.len==source.units.len);
 var executor=Workers{..};
 return checkProjectMode(executor,source,Editor.none,true,debits,ModuleDebit{},compact_associated,allow_embedded_prelude);
}
fn finishProject(engine:Engine&)->CheckedProject {engine.reportBlockedModules();engine.result.diagnostics=copyDiagnostics(engine.diagnostics);engine.diagnostics.items=engine.diagnostics.storage[..0];let result=canonicalOwnedResult(engine.result);engine.result=CheckedProject{..};return result;}
fn checkProjectMode<E>(executor:E&,source:Project,editor:Editor,first_diagnostic:bool,debits:ModuleDebit[:],spent:ModuleDebit=ModuleDebit{},compact_associated:bool=false,allow_embedded_prelude:bool=false)->CheckedProject,Error {
 let timing=squid_phase_profile::enter(squid_phase_profile::Phase.check);var engine,error=initEngine(source,editor);if error!=Error.none {timing.exit();return CheckedProject{..},error;}
 engine.compact_associated=compact_associated;
 engine.allow_embedded_prelude=allow_embedded_prelude;
 // A dependency bundle changes the work performed, never the project budget.
 for module,index in source.compiled_modules {
  if source.compiledModule(index+1)==null {continue;}
  if module.resolution_used>(engine.resolution_remaining as u64) || module.associated_used>(engine.associated_remaining as u64) {
   engine.deinit();timing.exit();return CheckedProject{..},Error.invalid_artifact;
  }
  engine.resolution_remaining-=module.resolution_used as i64;
  engine.associated_remaining-=module.associated_used as i64;
  if debits.len!=0 {
   debits[index]=ModuleDebit{module.resolution_used as i64,module.associated_used as i64,source.symbols.entries.len};
  }
 }
 engine.resolution_remaining-=spent.resolution;engine.associated_remaining-=spent.associated;
 let error=checkProjectInto(engine,executor,first_diagnostic,debits);if error!=Error.none {engine.deinit();timing.exit();return CheckedProject{..},error;}let result=finishProject(engine);engine.deinit();timing.exit();return result,Error.none;
}
fn checkProjectInto<E>(self_:Engine&,executor:E&,first_diagnostic:bool,debits:ModuleDebit[:])->Error {
 let source=self_.source;if source.diagnostics.len!=0 {return self_.appendSourceDiagnostics();}
 { let propagated_error = self_.result.allocateModules(source.units.len); if propagated_error != Error.none { return propagated_error; } }self_.source_validation=source.input_mode==squid_reuse_project::InputMode.source && squid_check_check::sourceImportDiagnostic(source.unit(source.entry).tree).present;
 for unit in source.units.items {if squid_check_check::hasNumericFailure(unit.tree) {self_.source_validation=true;break;}}
 if self_.source_validation {self_.source_modules=source_module_runs.alloc_slice(source.units.len);for &value in self_.source_modules {value=squid_support::none<SourceModule>();}}
 else {self_.initTypedValues(source.units.len);}
 { let propagated_error = self_.initCompiledCatalogs(); if propagated_error != Error.none { return propagated_error; } }
 if self_.source.prelude_unit!=0 && self_.source.compiledModule(self_.source.prelude_unit)!=null {self_.populateSerialPreludeMethods();}
 let parallel,error=self_.checkParallel(executor);{ let propagated_error = error; if propagated_error != Error.none { return propagated_error; } }
 // Diagnostics are appended in dependency order and never reordered, so the
 // first is final once it exists. Source validation still collects every
 // module's numeric diagnostics.
 if !parallel {return checkSerial(self_,first_diagnostic,debits);}
 return Error.none;
}
fn checkSerial(self_:Engine&,first_diagnostic:bool,debits:ModuleDebit[:])->Error {
 for unit in self_.source.order.items {
  if unit==1 && self_.allow_embedded_prelude {
   let matched,res_used,assoc_used,perr=self_.tryLoadEmbeddedPrelude();
   if perr!=Error.none {return perr;}
   if matched {
    self_.resolution_remaining-=res_used;
    self_.associated_remaining-=assoc_used;
    self_.result.used_embedded_prelude=true;
    if debits.len!=0 {debits[0]=ModuleDebit{res_used,assoc_used,self_.source.symbols.entries.len};}
    squid_phase_profile::recordChecking(squid_work_counters::Frontend{verified_preludes:1,..});
    continue;
   }
  }
  let resolution=self_.resolution_remaining;
  let associated=self_.associated_remaining;
  let continued,error=self_.checkOrdered(unit);
  if error!=Error.none {return error;}
  if !continued {break;}
  if unit==self_.source.prelude_unit && self_.prelude_methods_slot==0 {self_.populateSerialPreludeMethods();}
  if debits.len!=0 {debits[unit-1]=ModuleDebit{resolution-self_.resolution_remaining,associated-self_.associated_remaining,self_.source.symbols.entries.len};}
  if first_diagnostic && !self_.source_validation && self_.diagnostics.items.len!=0 {break;}
 }
 return Error.none;
}
