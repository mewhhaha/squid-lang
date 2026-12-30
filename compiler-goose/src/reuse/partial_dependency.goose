// Combine admitted generic modules with newly loaded ordinary source modules.
// Cached syntax/solvers are never reconstructed; new modules use the same
// source loader, checker and Core lowering as an ordinary project.
namespace squid_reuse_partial_dependency;
namespace err = squid_error;
namespace payload = squid_reuse_dependency_payload;
namespace project = squid_reuse_project;
namespace project_check = squid_reuse_project_check;
namespace opt = squid_support;
import std;
import reuse.project;
import reuse.project_check;
import reuse.frozen_dependency;
import reuse.principal_interface;
import reuse.dependency_payload;
import reuse.dependency_owned_headers;
import reuse.dependency_consumer;
import reuse.purity_diagnostics;
import reuse.hole_diagnostics;
import reuse.dispatch_explanation;
import check.core;
import check.check;
import check.core_builder;
import check.uniqueness;
import check.wire_schema;
import parse.ast;
import parse.syntax_diagnostics;
import phase_profile;
import support.error;
import support.option;
import support.native;
import support.project_packet;
import .retained_project;
import .persistent_project;
import direct.lambda_sets;
type Error=err::Error;
type Core=squid_check_core::Module;
type Frozen=squid_reuse_frozen_dependency::FrozenDependency;
type Project=project::Project;
type CheckedProject=project_check::CheckedProject;
type Owner=payload::Owner;
type OwnedCore=payload::Owned<Core>;
type OwnedFrozen=payload::Owned<Frozen>;
type ConsumerResult=squid_reuse_dependency_consumer::Result;
type ConsumerDiagnostic=squid_reuse_dependency_consumer::Diagnostic;
type Stats=squid_reuse_dependency_consumer::Stats;
reusable[] var result_bytes:u8[>..]=[];
// A scalar revision shares the immutable tables and owns only a new node slice.
struct CoreOwners { tables:Owner=Owner{}, nodes:Owner=Owner{} }
reusable[] var core_owners:CoreOwners[>..]=[];
fn copyResultBytes(bytes:const u8[:])->u8[:] {let result=result_bytes.alloc_slice(bytes.len);if bytes.len!=0 {squid_native::copy_u8(result[0],bytes[0],bytes.len as u64);}return result;}
fn releaseResultBytes(bytes:u8[:]) {if bytes.len!=0 {result_bytes.free_slice(bytes);}}
struct Result {result:ConsumerResult=default<ConsumerResult>(),diagnostic_filename:opt::Option<u8[:]> =opt::none<u8[:]>(),source_bytes:i64=0,fresh_modules:i64=0,cached_modules:i64=0}
fn deinit(self_:Result&) {self_.result.deinit();if self_.diagnostic_filename.present {releaseResultBytes(self_.diagnostic_filename.value);}self_=Result{};}
// The catalog owns headers, paths, flags and any consumer-specific origin
// tables. Fresh Core lives in unit_owners or wire_owner. One retained seed
// covers all unchanged library tables, including across revision replacement.
struct Prepared {
 spliced_unit:u32=0,
 units:Core[:]=default<Core[:]>(),
 paths:const u8[:][:]=default<const u8[:][:]>(),
 borrowed:bool[:]=default<bool[:]>(),
 unit_has_fork:u8[:]=default<u8[:]>(),
 entry:u32=0,source_bytes:i64=0,stats:Stats=default<Stats>(),
 seed_owner:Owner=Owner{},
 catalog_owner:Owner=Owner{},
 unit_owners:CoreOwners[:]=default<CoreOwners[:]>(),
 wire_owner:squid_project_packet::Owner=default<squid_project_packet::Owner>(),
 pre_lss_token:u64=0,
}
// Re-publish the owned runs without retaining the temporary header.
fn publishPrepared(value:Prepared)->Prepared {
 let catalog=value.catalog_owner;
 assert(catalog.unique());
 let owners=core_owners.realloc_slice(value.unit_owners,value.unit_owners.len);
 assert(opt::same_slice_identity(owners,value.unit_owners));
 return Prepared{
  spliced_unit:value.spliced_unit,
  units:catalog.mutable(value.units),paths:catalog.mutable(value.paths),
  borrowed:catalog.mutable(value.borrowed),unit_has_fork:catalog.mutable(value.unit_has_fork),
  entry:value.entry,source_bytes:value.source_bytes,stats:value.stats,
  seed_owner:value.seed_owner,catalog_owner:catalog,unit_owners:owners,wire_owner:value.wire_owner,
  pre_lss_token:value.pre_lss_token,
 };
}
fn scanUnitFork(m:const Core&)->u8 {
 for node in m.nodes { if node.tag==squid_check_core::Tag.fork_ { return 2; } }
 return 1;
}
fn deinit(self_:Prepared&) {
 if self_.pre_lss_token!=0 {squid_direct_lambda_sets::releasePreLss(self_.pre_lss_token);}
 for &owners in self_.unit_owners {owners.nodes.release();owners.tables.release();}if self_.unit_owners.len!=0 {core_owners.free_slice(self_.unit_owners);}
 if self_.wire_owner.slot!=0 {self_.wire_owner.deinit();}
 self_.catalog_owner.release();self_.seed_owner.release();self_=Prepared{};
}
fn cachedCount(self_:const Prepared&)->i64 {var count:i64=0;for borrowed in self_.borrowed {if borrowed {count++;}}return count;}
// Borrows Prepared. Every returned byte and diagnostic filename belongs to
// the new result.
fn emit(self_:const Prepared&,build_inputs:i64 = -1)->Result,Error {
 squid_direct_lambda_sets::setActivePreLss(self_.pre_lss_token);
 let compiled,error=squid_reuse_dependency_consumer::compileUnits(self_.units,self_.entry,build_inputs);
 squid_direct_lambda_sets::setActivePreLss(0);
 if error!=Error.none {return Result{},error;}
 var result=Result{result:ConsumerResult{compiled:compiled,stats:self_.stats, ..},source_bytes:self_.source_bytes,fresh_modules:self_.units.len-self_.cachedCount(),cached_modules:self_.cachedCount()};
 if compiled.failed {let unit=compiled.diagnostic.unit;if unit==0 || unit>self_.paths.len {result.deinit();return Result{},Error.invalid_unit;}result.diagnostic_filename=opt::some(copyResultBytes(self_.paths[unit-1]));}
 return result,Error.none;
}
fn emitWithAnalysis(self_:const Prepared&,pinfo:const squid_check_wire_schema::ProgramInfo&,build_inputs:i64 = -1)->Result,Error {
 squid_direct_lambda_sets::setActivePreLss(self_.pre_lss_token);
 let compiled,error=squid_reuse_dependency_consumer::compileUnitsWithAnalysis(self_.units,self_.entry,pinfo,build_inputs);
 squid_direct_lambda_sets::setActivePreLss(0);
 if error!=Error.none {return Result{},error;}
 var result=Result{result:ConsumerResult{compiled:compiled,stats:self_.stats, ..},source_bytes:self_.source_bytes,fresh_modules:self_.units.len-self_.cachedCount(),cached_modules:self_.cachedCount()};
 if compiled.failed {let unit=compiled.diagnostic.unit;if unit==0 || unit>self_.paths.len {result.deinit();return Result{},Error.invalid_unit;}result.diagnostic_filename=opt::some(copyResultBytes(self_.paths[unit-1]));}
 return result,Error.none;
}
// Both cases own their fresh allocations. Match and move one case or destroy
// the union; the admitted seed's Core/PI owner is always retained by the caller.
enum Preparation {inactive,ready{value:Prepared},rejected{value:Result}}
fn deinit(self_:Preparation&) {match self_ {inactive=>{},ready payload=>{var value=payload.value;value.deinit();},rejected payload=>{var value=payload.value;value.deinit();}}self_=Preparation.inactive;}
fn diagnosticFilename(source:const Project&,entry:const u8[:],unit:u32)->const u8[:] {
 if unit!=0 {return source.filename(unit);}
 return entry;
}
fn diagnosticFilename(result:const Result&,entry:const u8[:])->const u8[:] {
 if result.diagnostic_filename.present {return result.diagnostic_filename.value;}
 return entry;
}
fn reject(source:const Project&,entry_path:const u8[:],diagnostic:ConsumerDiagnostic)->Preparation,Error {
 // Invalid loader settings can reject before any seed module is installed.
 // Count actual installed units rather than the borrowed seed's capacity.
 let path=diagnosticFilename(source,entry_path,diagnostic.unit);let cached=min(source.units.len,source.compiledCount());
 return Preparation.rejected{Result{result:ConsumerResult{stats:Stats{},diagnostic:opt::Option<squid_reuse_dependency_consumer::Diagnostic>{true,diagnostic}, ..},diagnostic_filename:opt::some(copyResultBytes(path)),source_bytes:source.source_bytes,fresh_modules:source.units.len-cached,cached_modules:cached}},Error.none;
}
// Loads/checks/lowers fresh source against an admitted unchanged seed. All
// Project, source, syntax and solver owners are destroyed before returning.
// The caller must validate seed wire/compiler/settings/source/import identity.
fn prepare(entry_path:const u8[:],output_identity:opt::Option<const u8[:]>,options:project::Options,dependency:OwnedFrozen&)->Preparation,Error {
 let loaded,error=project::loadCompiled(entry_path,options,dependency);if error!=Error.none {return Preparation.inactive,error;}var source=loaded;let value,failure=prepareProject(source,entry_path,output_identity,dependency);source.deinit();return value,failure;
}
// A borrowed module view cannot authorize publication. Check that the loader
// used this exact seed before retaining any of its tables.
fn prepareProject(source:Project&,entry_path:const u8[:],output_identity:opt::Option<const u8[:]>,
                  dependency:const OwnedFrozen?=null,retained:Retained?=null,
                  seed_in:Owner=Owner{},raw_parsed_symbols:i64=0,
                  full_order:const u32[:]=default<const u32[:]>(),
                  seed_from_standard:bool=false)->Preparation,Error {
 var seed=Owner{};
 if dependency {
  if !opt::same_slice_identity(source.compiled_modules,dependency.value.modules) {return Preparation.inactive,Error.invalid_artifact;}
  seed=dependency.owner;
 } else if seed_in.valid() {
  seed=seed_in;
 } else if source.compiled_modules.len!=0 {return Preparation.inactive,Error.invalid_artifact;}
 if source.diagnostics.len!=0 {
  let issue=source.diagnostics.items[0];
  if issue.publication.present {
   let unit .= source.unit(issue.unit);var diagnostic:ConsumerDiagnostic;
   if issue.parse_code.present {let value,error=squid_reuse_dependency_consumer::publishedDiagnostic(issue.unit,"parse-project",unit.source,issue.publication.value,unit.tree.diagnostics.items);if error!=Error.none {return Preparation.inactive,error;}diagnostic=value;}
   else {let value,error=squid_reuse_dependency_consumer::publishedDiagnostic(issue.unit,"parse-project",unit.source,issue.publication.value,issue.lexical_details);if error!=Error.none {return Preparation.inactive,error;}diagnostic=value;}
   return reject(source,entry_path,diagnostic);
  }
  let diagnostic,error=squid_reuse_dependency_consumer::init(issue.unit,"load",issue.codeName(),issue.span,issue.message());if error!=Error.none {return Preparation.inactive,error;}return reject(source,entry_path,diagnostic);
 }
 if output_identity.present {for unit in source.units.items {if output_identity.value==source.symbols.get(unit.filename) {return Preparation.inactive,Error.output_is_source;}}}
 let seed_symbols=source.symbols.entries.len;
 let base_parsed=if raw_parsed_symbols!=0 {raw_parsed_symbols} else {seed_symbols};
 if source.checking.workers>1 && source.checking.io && source.units.len>=16 && source.order.items.len!=0 && source.input_mode==project::InputMode.project {
  let prepared,error=preparePersistent(source,retained,seed,base_parsed,full_order,seed_from_standard);
  if error==Error.out_of_memory {return Preparation.inactive,error;}
  match prepared {ready=>{return prepared,Error.none;},_=>{}}
 }
 let mat_err=source.materializeAllDeferred();
 if mat_err!=Error.none {return Preparation.inactive,mat_err;}
 // Checking stops at the first module that reports a diagnostic.
 var debits=default<ModuleDebit[:]>();
 var checked=CheckedProject{..};
 var error=Error.none;
 if retained!=null {
  debits=project_check::allocateModuleDebits(source.units.len);
  var serial=source;
  serial.checking.workers=1;
  checked,error=project_check::checkProjectToFirstDiagnosticTracked(serial,debits,true,true);
 } else {
  checked,error=project_check::checkProjectToFirstDiagnosticWithWorkers(source,true,true);
 }
 if error!=Error.none {project_check::releaseModuleDebits(debits);return Preparation.inactive,error;}
 let value,failure=prepareChecked(source,entry_path,checked,seed);
 if retained {
  match value {
   ready payload=>{
    let modules=source.compiled_modules;
    let reuse=source.compiled_reuse;
    if modules.len!=0 {
     let serr=retained.adoptSeed(seed,modules,reuse,seed_symbols,seed_from_standard);
     if serr!=Error.none {
      retained.deinit();
      project_check::releaseModuleDebits(debits);
      var drop=value;
      drop.deinit();
      checked.deinit();
      return Preparation.inactive,serr;
     }
    }
    retained.adopt(source,checked,base_parsed,debits,full_order);
    debits=default<ModuleDebit[:]>();
   },
   _=>{},
  }
 }
 project_check::releaseModuleDebits(debits);
 checked.deinit();return value,failure;
}
fn prepareChecked(source:Project&,entry_path:const u8[:],checked:CheckedProject&,seed:Owner)->Preparation,Error {
 if checked.diagnostics.len!=0 {return rejectChecked(source,entry_path,checked.diagnostics[0]);}
 let owner,error=payload::init();if error!=Error.none {return Preparation.inactive,error;}
 var ready=Prepared{entry:source.entry,source_bytes:source.source_bytes,stats:Stats{body_elaborations:checked.body_elaborations,imported_schemes:checked.imported_schemes,normalization:checked.normalization},catalog_owner:owner};
 let issue,failure=lowerUnits(source,checked,ready,seed);if failure!=Error.none {ready.deinit();return Preparation.inactive,failure;}
 if issue.present {ready.deinit();return reject(source,entry_path,issue.value);}
 return Preparation.ready{publishPrepared(ready)},Error.none;
}
// Keep each Core header, its storage owner and its fork summary together.
// Borrowed revisions with shared owners go through reuseRetainedCore instead.
fn installUnit(ready: Prepared&, id: u32, ir: const OwnedCore&, syntax_nodes: i64) {
    let index = id - 1;
    ready.units[index] = squid_reuse_dependency_owned_headers::canonical(ir.owner, ir.value);
    ready.unit_owners[index].tables = ir.owner;
    ready.unit_has_fork[index] = scanUnitFork(ready.units[index]);
    if !ready.borrowed[index] {
        ready.stats.body_lowerings += ir.value.body_lowerings;
        ready.stats.syntax_nodes += syntax_nodes;
    }
}

fn lowerCheckedUnit(source: const Project&, checked: const squid_check_check::Checked&,
                    id: u32, ready: Prepared&, retained: bool) -> Error {
    let unit .= source.unit(id);
    let timing = squid_phase_profile::enter(squid_phase_profile::Phase.lower);
    var ir, error = squid_check_core_builder::lowerWithOrigins(
        unit.tree, source.symbols, checked, project_check::moduleOrigins(source), true);
    timing.exit();
    if error != Error.none { return error; }
    // Decline reuse on a diagnostic. The fresh path publishes its full origin.
    if retained && ir.value.diagnostics.len != 0 {
        ir.owner.release();
        return Error.invalid_artifact;
    }
    ir.value.unit = id;
    ready.installUnit(id, ir, unit.tree.nodes.len - 1);
    return Error.none;
}

// Nominal schema hashes include entry-relative display paths. Copy an
// affected table on its first changed span. All other slices stay immutable.
fn projectOrigins<T>(owner:Owner&,items:T[:]&,core:const Core&,
                     origins:const squid_check_check::ModuleOrigins&,
                     mapped:squid_check_core::Name[:],names:u8[>..]&)->Error {
 var copied=false;
 for item,index in items {
  let span=item.diagnostic_origin;
  if span.len==0 {continue;}
  let unit=item.identity.unit;
  if unit==0 || unit>mapped.len || origins.entries[unit-1].unit!=unit {return Error.invalid_artifact;}
  if mapped[unit-1].len==0 {
   let name=origins.entries[unit-1].name;
   if name==core.name(span) {continue;}
   if names.len==0 {names.append(core.names);}
   if name.len>0xffffffff-names.len {return Error.symbol_limit;}
   mapped[unit-1]=squid_check_core::Name{names.len as u32,name.len as u32};
   names.append(name);
  }
  if !copied {
   if !owner.valid() {
    let created,oerr=payload::init();
    if oerr!=Error.none {return oerr;}
    owner=created;
   }
   let records,error=payload::copy<T>(owner,items);
   if error!=Error.none {return error;}
   items=records;
   copied=true;
  }
  items[index].diagnostic_origin=mapped[unit-1];
 }
 return Error.none;
}

fn installCompiled(ready:Prepared&,source:const Project&,id:u32,core:const Core&)->Error {
 let origins=project_check::moduleOrigins(source);
 if origins.failure!=Error.none {return origins.failure;}
 var ir=core;
 var mapped:squid_check_core::Name[>..]=[];
 mapped.resize(origins.entries.len,squid_check_core::Name{..});
 var names:u8[>..]=[];
 var unit_owner=Owner{};
 let nominal_error=projectOrigins(unit_owner,ir.nominals,core,origins,mapped[..],names);
 if nominal_error!=Error.none {unit_owner.release();return nominal_error;}
 let operation_error=projectOrigins(unit_owner,ir.operation_names,core,origins,mapped[..],names);
 if operation_error!=Error.none {unit_owner.release();return operation_error;}
 if names.len!=0 {
  if !unit_owner.valid() {
   let created,oerr=payload::init();
   if oerr!=Error.none {return oerr;}
   unit_owner=created;
  }
  let bytes,error=unit_owner.copy(names[..]);
  if error!=Error.none {unit_owner.release();return error;}
  ir.names=bytes;
  ir.owner_id=squid_native::fresh_owner_id();
 }
 if unit_owner.valid() {
  ready.unit_owners[id-1].tables=unit_owner;
 }
 ready.units[id-1]=ir;
 ready.borrowed[id-1]=true;
 ready.unit_has_fork[id-1]=scanUnitFork(ir);
 return Error.none;
}

// Both serial lowering and the parallel coordinator install the same headers.
// The latter does this while the workers are checking fresh modules.
fn allocateProjectCatalog(ready:Prepared&,source:const Project&,seed:Owner)->Error {
 let error=allocateCatalog(ready,source.units.len);
 if error!=Error.none || source.compiled_modules.len==0 {return error;}
 let owner,error=seed.retain();
 if error!=Error.none {return error;}
 ready.seed_owner=owner;
 let modules=owner.sharedModules(source.compiled_modules);
 for module,index in modules {
  let id=(index+1) as u32;
  if source.compiledModule(id)==null {continue;}
  let error=ready.installCompiled(source,id,module.core);
  if error!=Error.none {return error;}
 }
 return Error.none;
}

fn lowerUnits(source:Project&,checked:CheckedProject&,ready:Prepared&,seed:Owner)->opt::Option<ConsumerDiagnostic>,Error {
 let error=allocateProjectCatalog(ready,source,seed);if error!=Error.none {return opt::none<ConsumerDiagnostic>(),error;}
 for unit,index in source.units.items {
  let id=(index+1) as u32;let path,error=ready.catalog_owner.copy(source.filename(id));if error!=Error.none {return opt::none<ConsumerDiagnostic>(),error;}ready.paths[index]=path;
  if source.compiledModule(id)!=null {continue;}
  if id==1 && checked.used_embedded_prelude {
   if ready.wire_owner.slot==0 {
    let wire,werr=squid_project_packet::initOwner();
    if werr!=Error.none {return opt::none<ConsumerDiagnostic>(),werr;}
    ready.wire_owner=wire;
   }
   let derr=project_check::decodeEmbeddedPreludeCore(ready.wire_owner,ready.units[0],ready.unit_has_fork[0]);
   if derr!=Error.none {return opt::none<ConsumerDiagnostic>(),derr;}
   ready.stats.syntax_nodes+=unit.tree.nodes.len-1;
   continue;
  }
  let error=lowerCheckedUnit(source,checked.module(id).checked,id,ready,false);
  if error!=Error.none {return opt::none<ConsumerDiagnostic>(),error;}
  let ir .= ready.units[index];
  if ir.diagnostics.len!=0 {return loweringDiagnostic(ir,id,unit.source);}
 }
 return opt::none<ConsumerDiagnostic>(),Error.none;
}

fn loweringDiagnostic(ir:const Core&,id:u32,source:const u8[:])->opt::Option<ConsumerDiagnostic>,Error {
 let issue=ir.diagnostics[0];
 var origins:squid_check_uniqueness::OriginInfo[>..<]=[];
 squid_check_uniqueness::explain(ir,origins);
 var matched=false;
 var origin=squid_check_uniqueness::OriginInfo{..};
 for candidate in origins {
  if candidate.code==issue.code&&candidate.span.start==issue.span.start&&candidate.span.end==issue.span.end&&(candidate.has_origin||candidate.subject_end>candidate.subject_start) {
   origin=candidate;matched=true;break;
  }
 }
 if matched {
  let publication=squid_parse_syntax_diagnostics::Publication{cause:squid_parse_syntax_diagnostics::native_detail,code:coreCodeName(issue.code),span:issue.span,message:issue.message()};
  let diagnostic,error=squid_reuse_dependency_consumer::publishedDiagnostic(id,"lower",source,publication,OriginDetails{origin_kind:origin.origin_kind,origin_start:origin.origin_start,origin_end:origin.origin_end,subject_start:origin.subject_start,subject_end:origin.subject_end,holder_start:origin.holder_start,holder_end:origin.holder_end});
  if error!=Error.none {return opt::none<ConsumerDiagnostic>(),error;}
  return opt::some(diagnostic),Error.none;
 }
 let diagnostic,error=squid_reuse_dependency_consumer::init(id,"lower",coreCodeName(issue.code),issue.span,issue.message());if error!=Error.none {return opt::none<ConsumerDiagnostic>(),error;}return opt::some(diagnostic),Error.none;
}
fn allocateCatalog(ready:Prepared&,count:i64)->Error {
 let units,error=payload::alloc<Core>(ready.catalog_owner,count);if error!=Error.none {return error;}ready.units=units;for &unit in ready.units {unit=default<Core>();}
 ready.unit_owners=core_owners.alloc_slice(count);for &owner in ready.unit_owners {owner=CoreOwners{};}
 let borrowed,error=payload::alloc<bool>(ready.catalog_owner,count);if error!=Error.none {return error;}ready.borrowed=borrowed;for &flag in ready.borrowed {flag=false;}
 let unit_has_fork,error=payload::alloc<u8>(ready.catalog_owner,count);if error!=Error.none {return error;}ready.unit_has_fork=unit_has_fork;for &flag in ready.unit_has_fork {flag=0;}
 let paths,error=payload::alloc<const u8[:]>(ready.catalog_owner,count);if error!=Error.none {return error;}ready.paths=paths;for &path in ready.paths {path=default<const u8[:]>();}
 return Error.none;
}
fn coreCodeName(code:squid_check_core::Code)->const u8[:] {match code {const for <N,V> in variants<squid_check_core::Code> {V=>{return N;},}}}
struct HoleDetails {hole:squid_reuse_hole_diagnostics::Snapshot}
struct ExplanationDetails {explanation:squid_reuse_dispatch_explanation::Explanation,contexts:const squid_check_check::DiagnosticContext[:]}
struct ContextDetails {contexts:const squid_check_check::DiagnosticContext[:]}
struct OriginDetails {origin_kind:const u8[:],origin_start:u32,origin_end:u32,subject_start:u32,subject_end:u32,holder_start:u32,holder_end:u32}
fn rejectChecked(source:Project&,entry_path:const u8[:],issue:project_check::Diagnostic)->Preparation,Error {
 let unit .= source.unit(issue.unit);let contexts=issue.contexts[..issue.context_len];let publication=squid_parse_syntax_diagnostics::Publication{cause:squid_parse_syntax_diagnostics::native_detail,code:issue.codeName(),span:issue.span,message:issue.message()};
 if issue.case_completion.present {
  let diagnostic,error=squid_reuse_dependency_consumer::publishedDiagnostic(issue.unit,"check-project",unit.source,publication,issue.case_completion.value);
  if error!=Error.none {return Preparation.inactive,error;}
  return reject(source,entry_path,diagnostic);
 }
 if issue.hole.present {let diagnostic,error=squid_reuse_dependency_consumer::publishedDiagnostic(issue.unit,"check-project",unit.source,publication,HoleDetails{issue.hole.value});if error!=Error.none {return Preparation.inactive,error;}return reject(source,entry_path,diagnostic);}
 if issue.explanation.present {let diagnostic,error=squid_reuse_dependency_consumer::publishedDiagnostic(issue.unit,"check-project",unit.source,publication,ExplanationDetails{issue.explanation.value,contexts});if error!=Error.none {return Preparation.inactive,error;}return reject(source,entry_path,diagnostic);}
 if contexts.len!=0 {let diagnostic,error=squid_reuse_dependency_consumer::publishedDiagnostic(issue.unit,"check-project",unit.source,publication,ContextDetails{contexts});if error!=Error.none {return Preparation.inactive,error;}return reject(source,entry_path,diagnostic);}
 if issue.numeric_literal.present {var actual=publication;actual.has_actual_token=true;actual.actual_token=issue.numeric_literal.value.actual_token;let details=[issue.numeric_literal.value];let diagnostic,error=squid_reuse_dependency_consumer::publishedDiagnostic(issue.unit,"check-project",unit.source,actual,details[..]);if error!=Error.none {return Preparation.inactive,error;}return reject(source,entry_path,diagnostic);}
 if issue.purity.present {
  let witness=issue.purity.value;if !witness.operation_name.present && !witness.foreign {return Preparation.inactive,Error.operation_purity_origin_required;}
  var message:u8[>..]=[];let error=squid_reuse_purity_diagnostics::format(source.symbols,"",witness,message);if error!=Error.none {return Preparation.inactive,error;}var actual=publication;actual.message=message[..];let details=[witness];
  let diagnostic,error=squid_reuse_dependency_consumer::publishedDiagnostic(issue.unit,"check-project",unit.source,actual,details[..]);if error!=Error.none {return Preparation.inactive,error;}return reject(source,entry_path,diagnostic);
 }
 var message:u8[>..<]=[];message.append(issue.message());if !issue.detail.present && issue.symbol!=0 {let code=issue.codeName();if code=="unknown_intrinsic" || code=="unknown_record_field" {message.append(" ");}else {message.append(": ");}message.append(source.symbols.get(issue.symbol));}
 let diagnostic,error=squid_reuse_dependency_consumer::init(issue.unit,"check-project",issue.codeName(),issue.span,message[..]);if error!=Error.none {return Preparation.inactive,error;}return reject(source,entry_path,diagnostic);
}
// Dependency owner is borrowed throughout. All new frontend/solver owners are
// destroyed before code generation and all fresh Core is freed afterward.
fn compileMode(entry_path:const u8[:],output_identity:opt::Option<const u8[:]>,options:project::Options,dependency:OwnedFrozen&,consume_interfaces:bool)->Result,Error {
 let preparation,error=prepare(entry_path,output_identity,options,dependency);if error!=Error.none {return Result{},error;}var owned=preparation;
 match owned {
  inactive=>{abort("inactive dependency preparation observed");},
  rejected payload=>{let result=payload.value;owned=Preparation.inactive;return result,Error.none;},
  ready payload=>{
   // This one-shot caller holds the seed through emission. Drop the
   // revision's extra reference before detaching unused interfaces.
   var ready=payload.value;
   owned=Preparation.inactive;
   ready.seed_owner.release();
   if consume_interfaces {
    if !dependency.owner.unique() {ready.deinit();return Result{},Error.invalid_artifact;}
    for &module in dependency.value.modules {let owner,error=payload::init();if error!=Error.none {ready.deinit();return Result{},error;}var discarded=owner;dependency.owner.partitionInto(discarded,module.interface);discarded.deinit();module.interface=default<squid_reuse_principal_interface::Interface>();}
   }
   let result,failure=ready.emit();ready.deinit();return result,failure;
  },
 }
}
// Borrowing compilation preserves every admitted principal interface.
fn compile(entry_path:const u8[:],output_identity:opt::Option<const u8[:]>,options:project::Options,dependency:OwnedFrozen&)->Result,Error {return compileMode(entry_path,output_identity,options,dependency,false);}
// Successful fresh lowering ends the dependency principal-interface lifetime
// before code generation. The bundle can then only be destroyed, not reused
// or encoded. Frontend rejection leaves all seed interfaces intact.
fn compileOwned(entry_path:const u8[:],output_identity:opt::Option<const u8[:]>,options:project::Options,dependency:OwnedFrozen&)->Result,Error {return compileMode(entry_path,output_identity,options,dependency,true);}

fn squid_reuse_dependency_consumer::forwardedDetails(details:squid_reuse_partial_dependency::HoleDetails)->bool {return true;}

fn squid_reuse_dependency_consumer::forwardedDetails(details:squid_reuse_partial_dependency::ExplanationDetails)->bool {return true;}

fn squid_reuse_dependency_consumer::forwardedDetails(details:squid_reuse_partial_dependency::ContextDetails)->bool {return true;}

fn squid_reuse_dependency_consumer::forwardedDetails(details:squid_reuse_partial_dependency::OriginDetails)->bool {return true;}
