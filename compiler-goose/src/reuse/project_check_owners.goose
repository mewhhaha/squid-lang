// Retained project outputs own every checker, cache, remap and diagnostic run.
namespace squid_reuse_project_check;
namespace check = squid_check_check;
namespace opt = squid_support;
import .project_check;
import reuse.dependency_owned_headers;
struct ResultOwner {slot:u32=0,generation:u64=0}
struct ResultState {generation:u64=0,live:bool=false}
reusable var result_states:ResultState[>..]=[];
reusable[] var owned_u8:u8[>..]=[];
fn copyOwned(values:const u8[:])->u8[:] {if values.len==0 {return default<u8[:]>();}let run=owned_u8.alloc_slice(values.len);for value,index in values {run[index]=value;}return run;}
fn releaseOwned(values:const u8[:]) {if values.len==0 {return;}owned_u8.free_slice(values);}
fn canonicalDiagnosticText(value:const u8[:])->const u8[:] {let text=owned_u8.realloc_slice(value,value.len);assert(opt::same_slice_identity(text,value));return text;}
fn canonicalOwnedDiagnostic(value:Diagnostic)->Diagnostic {
 var purity=opt::none<check::PurityWitness>();if value.purity.present {let old=value.purity.value;var name=opt::none<const u8[:]>();if old.operation_name.present {name=opt::some<const u8[:]>(canonicalDiagnosticText(old.operation_name.value));}purity=opt::Option<check::PurityWitness>{true,check::PurityWitness{identity:old.identity,family:old.family,member:old.member,compound:old.compound,foreign:old.foreign,specialized:old.specialized,origin_unavailable:old.origin_unavailable,operation_name:name}};}
 var detail=opt::none<const u8[:]>();if value.detail.present {detail=opt::some<const u8[:]>(canonicalDiagnosticText(value.detail.value));}
 var hole=opt::none<squid_reuse_hole_diagnostics::Snapshot>();if value.hole.present {hole=opt::Option<squid_reuse_hole_diagnostics::Snapshot>{true,squid_reuse_hole_diagnostics::canonicalOwned(value.hole.value)};}
 var explanation=opt::none<squid_reuse_dispatch_explanation::Explanation>();if value.explanation.present {explanation=opt::Option<squid_reuse_dispatch_explanation::Explanation>{true,squid_reuse_dispatch_explanation::canonicalOwned(value.explanation.value)};}
 var source=opt::none<squid_reuse_project::Diagnostic>();if value.source.present {source=opt::Option<squid_reuse_project::Diagnostic>{true,squid_reuse_project::canonicalOwnedDiagnostic(value.source.value)};}
 var completion=value.case_completion;
 if completion.present && completion.value.patterns.len!=0 {
  completion=opt::some(check::caseCompletionWithPatterns(completion.value,canonicalDiagnosticText(completion.value.patterns)));
 }
 return Diagnostic{case_completion:completion,unit:value.unit,span:value.span,code:value.code,semantic:value.semantic,type_application:value.type_application,symbol:value.symbol,implicit_type_witness:value.implicit_type_witness,source_terminator:value.source_terminator,numeric_literal:value.numeric_literal,purity:purity,detail:detail,hole:hole,explanation:explanation,contexts:value.contexts,context_len:value.context_len,source:source};
}
reusable[] var owned_u32:u32[>..]=[];
fn copyOwned(values:const u32[:])->u32[:] {if values.len==0 {return default<u32[:]>();}let run=owned_u32.alloc_slice(values.len);for value,index in values {run[index]=value;}return run;}
fn releaseOwned(values:const u32[:]) {if values.len==0 {return;}owned_u32.free_slice(values);}
reusable[] var owned_bool:bool[>..]=[];
fn copyOwned(values:const bool[:])->bool[:] {if values.len==0 {return default<bool[:]>();}let run=owned_bool.alloc_slice(values.len);for value,index in values {run[index]=value;}return run;}
fn releaseOwned(values:const bool[:]) {if values.len==0 {return;}owned_bool.free_slice(values);}
reusable[] var owned_Export:Export[>..]=[];
fn copyOwned(values:const Export[:])->Export[:] {if values.len==0 {return default<Export[:]>();}let run=owned_Export.alloc_slice(values.len);for value,index in values {run[index]=value;}return run;}
fn releaseOwned(values:const Export[:]) {if values.len==0 {return;}owned_Export.free_slice(values);}
fn canonicalExports(values:const Export[:])->const Export[:] {let length=values.len;if length==0 {return default<const Export[:]>();}let owned=owned_Export.realloc_slice(values,length);assert(opt::same_slice_identity(owned,values));let start=owned_Export.index_of(owned[0]);return owned_Export[start..start+length];}
reusable[] var owned_Diagnostic:Diagnostic[>..]=[];
fn copyDiagnostics(buffer:DiagnosticBuffer)->Diagnostic[:] {
 if buffer.items.len==0 {return default<Diagnostic[:]>();}let source=owned_Diagnostic.realloc_slice(buffer.storage,buffer.storage.len);assert(opt::same_slice_identity(source,buffer.storage));
 let run=owned_Diagnostic.alloc_slice(buffer.items.len);for index in 0..buffer.items.len {run[index]=canonicalOwnedDiagnostic(source[index]);}return run;
}
fn releaseOwned(values:const Diagnostic[:]) {if values.len==0 {return;}owned_Diagnostic.free_slice(values);}
reusable[] var owned_squid_support__Option_Module_:opt::Option<Module>[>..]=[];
fn copyOwned(values:const opt::Option<Module>[:])->opt::Option<Module>[:] {if values.len==0 {return default<opt::Option<Module>[:]>();}let run=owned_squid_support__Option_Module_.alloc_slice(values.len);for value,index in values {run[index]=value;}return run;}
fn moduleSlots(self_:CheckedProject)->opt::Option<Module>[:] {
 assert(self_.owner.valid());let length=self_.modules.len;if length==0 {return default<opt::Option<Module>[:]>();}
 let owned=owned_squid_support__Option_Module_.realloc_slice(self_.modules,length);assert(opt::same_slice_identity(owned,self_.modules));
 let start=owned_squid_support__Option_Module_.index_of(owned[0]);return owned_squid_support__Option_Module_[start..start+length];
}
fn canonicalModule(value:Module)->Module {let checked=check::canonicalOwnedChecked(value.checked);let length=value.exports.len;if length==0 {return Module{checked:checked,exports:default<Export[:]>(),valid:value.valid};}let owned=owned_Export.realloc_slice(value.exports,length);assert(opt::same_slice_identity(owned,value.exports));let start=owned_Export.index_of(owned[0]);return Module{checked:checked,exports:owned_Export[start..start+length],valid:value.valid};}
fn publishModule(self_:CheckedProject,unit:u32,value:Module) {let modules=moduleSlots(self_);modules[unit-1]=opt::Option<Module>{true,canonicalModule(value)};}

// Commit is the first point where the previous result's owned slots may move.
fn moveSkippedModules(candidate:CheckedProject&,previous:CheckedProject&,compiled_len:i64=0,compiled_reuse:const bool[:]=default<const bool[:]>()) {
 assert(candidate.modules.len==previous.modules.len);
 let old=moduleSlots(previous);
 let next=moduleSlots(candidate);
 for index in 0..next.len {
  if next[index].present {continue;}
  if index==0 && candidate.used_embedded_prelude && previous.used_embedded_prelude {continue;}
  if index<compiled_len && (compiled_reuse.len==0 || compiled_reuse[index]) {continue;}
  assert(old[index].present);
  next[index]=opt::Option<Module>{true,canonicalModule(old[index].value)};
  old[index]=opt::none<Module>();
 }
}
fn releaseOwned(values:const opt::Option<Module>[:]) {if values.len==0 {return;}owned_squid_support__Option_Module_.free_slice(values);}
fn valid(self_:ResultOwner)->bool {return self_.slot!=0 && self_.slot-1<result_states.len && result_states[self_.slot-1].live && result_states[self_.slot-1].generation==self_.generation;}
fn initResult()->CheckedProject,Error {if result_states.len>=0xffffffff {return CheckedProject{..},Error.out_of_memory;}let generation=squid_native::fresh_owner_id();let at=result_states.alloc_index(ResultState{generation:generation,live:true, ..});return CheckedProject{owner:ResultOwner{(at+1) as u32,generation, ..}, ..},Error.none;}
// Publish the exact owned runs without retaining the temporary Engine header.
fn canonicalOwnedResult(value:CheckedProject)->CheckedProject {
 assert(value.owner.valid());
 let modules=owned_squid_support__Option_Module_.realloc_slice(value.modules,value.modules.len);assert(opt::same_slice_identity(modules,value.modules));
 let diagnostics=owned_Diagnostic.realloc_slice(value.diagnostics,value.diagnostics.len);assert(opt::same_slice_identity(diagnostics,value.diagnostics));
 return CheckedProject{owner:value.owner,modules:modules,diagnostics:diagnostics,body_elaborations:value.body_elaborations,imported_schemes:value.imported_schemes,normalization:value.normalization,used_embedded_prelude:value.used_embedded_prelude};
}
fn allocateModules(self_:CheckedProject&,count:i64)->Error {assert(self_.owner.valid());self_.modules=owned_squid_support__Option_Module_.alloc_slice(count);for &value in self_.modules {value=opt::none<Module>();}return Error.none;}
fn deinit(self_:Module&) {self_.checked.deinit();releaseOwned(self_.exports);self_.exports=default<squid_reuse_project_check::Export[:]>();self_.valid=false;}
fn deinit(self_:Diagnostic&) {if self_.purity.present && self_.purity.value.operation_name.present {releaseOwned(self_.purity.value.operation_name.value);}if self_.detail.present {releaseOwned(self_.detail.value);}if self_.case_completion.present {releaseOwned(self_.case_completion.value.patterns);}self_.case_completion=opt::none<check::CaseCompletion>();if self_.hole.present {self_.hole.value.deinit();}if self_.explanation.present {self_.explanation.value.deinit();}self_.purity=opt::none<check::PurityWitness>();self_.detail=opt::none<const u8[:]>();self_.hole=opt::none<squid_reuse_hole_diagnostics::Snapshot>();self_.explanation=opt::none<squid_reuse_dispatch_explanation::Explanation>();}
fn deinit(self_:CheckedProject&) {
 if self_.owner.slot==0 {return;}assert(self_.owner.valid());
 for &item in self_.modules {if item.present {item.value.deinit();}}releaseOwned(self_.modules);
 let state:ResultState& =result_states[self_.owner.slot-1];
 for &diagnostic in self_.diagnostics {diagnostic.deinit();}releaseOwned(self_.diagnostics);let at=self_.owner.slot-1;state=ResultState{..};result_states.free(at);self_=CheckedProject{..};
}
