// Project commands; processProject command handlers.
namespace squid_cli;
namespace check = squid_check_check;
namespace types = squid_check_types;
namespace ast = squid_parse_ast;
namespace iface = squid_reuse_principal_interface;
namespace project = squid_reuse_project;
import .cli;
import .cli_diagnostics;
import .index_proofs;
import execution_policy;
import phase_profile;
import work_counters;
import check.check;
import check.types;
import check.core;
import check.core_builder;
import check.wire_schema;
import compile;
import direct.writer;
import direct.function;
import direct.lambda_sets;
import config_state;
import parse.ast;
import parse.symbols;
import reuse.project;
import reuse.dependency_cli;
import support.goosehash;
import support.bytes;
namespace dep = squid_reuse_dependency_cli;
import reuse.frozen_dependency;
import .prelude_image;
import inference_limits;
import reuse.partial_dependency;
import reuse.principal_interface;
import reuse.type_display;
import reuse.dependency_consumer;
import reuse.project_check;
import reuse.dependency_payload;
import runtime.memory;
import support.error;
import support.option;
import support.native;
import support.io;
import support.json;
type Core=squid_check_core::Module;
type InputOwner=squid_reuse_dependency_payload::Owner;
type Project=project::Project;
type ModuleDebit=squid_reuse_project_check::ModuleDebit;
type CheckedProject=squid_reuse_project_check::CheckedProject;
struct ProjectStats {
 kind:const u8[:]="compilation",
 filename:const u8[:]=default<const u8[:]>(),
 stage:const u8[:]=default<const u8[:]>(),
 success:bool=false,
 total_us:i64=0,
 source_bytes:i64=0,
 files:i64=0,
 shared_modules:i64=0,
 syntax_nodes:i64=0,
 symbol_bytes:i64=0,
 type_nodes:i64=0,
 type_versions:i64=0,
 check_occurs_steps:u64=0,
 row_versions:i64=0,
 effect_rows:i64=0,
 body_elaborations:i64=0,
 imported_schemes:i64=0,
 checker:check::Counters=check::Counters{..},
 core_nodes:i64=0,
 body_lowerings:i64=0,
 emitted_functions:i64=0,
 wasm_bytes:i64=0,
 load_us:i64=0,
 check_us:i64=0,
 lower_us:i64=0,
 emit_us:i64=0,
 write_us:i64=0,
 teardown_us:i64=0,
 phase_profile:squid_phase_profile::Record=squid_phase_profile::Record{..},
 memory:squid_runtime_memory::Counts=squid_runtime_memory::Counts{..},
 memory_scope:const u8[:]="Requested bytes of the compiler's pooled owners; excludes arrays owned by a scope, pool capacity and process RSS. All owners released before this record.",
}
fn processProject(writer:squid_io::Writer,command:Command,filename:const u8[:],options:Options,profile_requested:bool,output:Text,policy:Policy,error_detail:u8[>..]&,check_only:bool=false,exiting:bool=false,prelude:const u8[:]=default<const u8[:]>(),prelude_lengths:const u32[:]=default<const u32[:]>(),prelude_text:u8[:]=default<u8[:]>(),prelude_module:const squid_reuse_frozen_dependency::Module?=null,run_cache:const u8[:]=default<const u8[:]>(),shared:const u8[:]=default<const u8[:]>())->bool,Error {
 // --profile clocks every phase of this compilation until its record.
 var profile=squid_support::none<squid_phase_profile::Profile>();var installation=squid_support::none<squid_phase_profile::Installation>();if profile_requested {profile=squid_support::some(squid_phase_profile::initProfile());installation=squid_support::some(squid_phase_profile::install(profile.value));}
 let meter=squid_runtime_memory::start();let started=now();var stats=ProjectStats{filename:filename,stage:stageName(command),..};let accepted,error=projectLoad(writer,command,filename,options,output,policy,started,stats,error_detail,check_only,exiting && !profile_requested && !meter.observed,prelude,prelude_lengths,prelude_text,prelude_module,run_cache,shared);
 var written=error;if error==Error.none {stats.success=accepted;stats.total_us=elapsed(started);if profile.present {stats.phase_profile=profile.value.record();}stats.memory=meter.counts();written=emit(writer,stats);}
 if installation.present {installation.value.restore();}if profile.present {profile.value.deinit();}return accepted&&written==Error.none,written;
}
let parallel_units:i64=16;
fn effectiveWorkers(policy:Policy,units:i64,source_bytes:i64)->u8 {
 if policy.frontend_workers!=0 {return policy.frontend_workers;}
 if units>=parallel_units && source_bytes>=65536 {
  var cap:u8=4;
  if source_bytes>=524288 {cap=8;}
  if source_bytes>=2097152 {cap=16;}
  return min(cap,squid_native::available_workers());
 }
 return 1;
}
fn effectiveEmitWorkers(policy:Policy,source_bytes:i64)->u8 {
 if policy.frontend_workers!=0 {return policy.frontend_workers;}
 if source_bytes>=65536 {
  var cap:u8=4;
  if source_bytes>=524288 {cap=8;}
  if source_bytes>=2097152 {cap=16;}
  return min(cap,squid_native::available_workers());
 }
 return 1;
}
// True when live modules in `loaded.order` contain enough off-critical-path
// syntax work to amortize persistent worker fork and IPC overhead.
fn hasParallelCheckWork(loaded:const Project&)->bool {
 if loaded.order.len<=1 {return false;}
 var dp:i64[>..]=[];
 dp.resize(loaded.units.len,0);
 var total_nodes:i64=0;
 var crit_nodes:i64=0;
 for unit in loaded.order.items {
  var pred:i64=0;
  for imported in loaded.unitImports(unit) {
   pred=max(pred,dp[imported.target-1]);
  }
  let self_n=loaded.unitNodeCount(unit);
  let cur=pred+self_n;
  dp[unit-1]=cur;
  total_nodes+=self_n;
  crit_nodes=max(crit_nodes,cur);
 }
 return total_nodes-crit_nodes>=1200;
}
// The cache is a checksum followed by a source manifest and the Wasm.
// Replay canonicalization for every import, including repeated imports via
// different symlinks. A changed input or damaged record takes the normal path.
let run_limit:i64=67108864;
let manifest_limit:i64=2097152;
fn runTracing()->bool {
 for name in ["SQUID_NO_LSS\0","SQUID_LSS_TRACE\0","SQUID_EMIT_TRACE\0","SQUID_EXPLAIN_SHARING\0"] {
  if squid_native::environment_size(name[0])>=0 {return true;}
 }
 return false;
}
fn runChecksum(options:Options,bytes:const u8[:])->u8[32] {
 var hash=squid_support_goosehash::init256();
 hash.update("squid-run-v2");
 hash.update(squid_config_state::configured_identity);
 hash.update(dep::settings(options));
 dep::word(hash,require_index_proofs as u64);
 hash.update(bytes);
 return hash.final();
}

fn writePath(writer:squid_bytes::Writer,path:const u8[:]) {
 writer.write_u32(path.len as u32);
 writer.write(path);
}
fn readPath(bytes:const u8[:],at:i64&)->const u8[:] {
 if bytes.len-at>=4 {
  let n=squid_bytes::get_u32(bytes,at);
  at+=4;
  if n>0 && n<=bytes.len-at {at+=n;return bytes[at-n..at];}
 }
 return default<const u8[:]>();
}

// Capture before lowering releases loaded source storage.
fn runManifest(loaded:const Project&,record:u8[>..<]&) {
 record.resize(32,0);
 let writer=squid_bytes::Writer{record};
 writer.write_u32(loaded.units.len as u32);
 writer.write_u32(loaded.entry);
 writer.write_u32(loaded.prelude_unit);
 writer.write_u32(loaded.compiled_modules.len as u32);
 for unit,i in loaded.units.items {
  let id=(i+1) as u32;
  writePath(writer,loaded.filename(id));
  writer.write_u8(unit.is_std as u8);
  let digest=squid_support_goosehash::hash256(unit.source);
  writer.write(digest[..]);
  let imports=loaded.unitImports(id);
  writer.write_u32(imports.len as u32);
  for edge in imports {
   if edge.target==0 || edge.target>loaded.units.len {record.clear();return;}
   writePath(writer,loaded.symbols.get(edge.path));
   writePath(writer,loaded.filename(edge.target));
   if record.len>manifest_limit {record.clear();return;}
  }
 }
}

fn restoreRun(path:const u8[:],entry:const u8[:],options:Options,output:const u8[:],stats:ProjectStats&)->bool {
 var input=project::FileInputs{..};
 var record:u8[>..<]=[];
 if input.read(path,run_limit+manifest_limit,record)!=Error.none || record.len<56 {return false;}
 let bytes=record[..];
 let checksum=runChecksum(options,bytes[32..]);
 if bytes[..32]!=checksum[..] {return false;}
 let count=squid_bytes::get_u32(bytes,32);
 let root=squid_bytes::get_u32(bytes,36);
 let prelude=squid_bytes::get_u32(bytes,40);
 let embedded=squid_bytes::get_u32(bytes,44);
 if count>options.max_files || root==0 || root>count || prelude>count ||
    (prelude!=0)!=options.prelude_path.present || embedded>1 || (embedded!=0 && prelude!=1) {return false;}
 var std_root:u8[>..<]=[];
 if options.std_root.present && input.canonical(options.std_root.value,std_root)!=Error.none {return false;}
 var scratch:u8[>..<]=[];
 var resolved:u8[>..<]=[];
 var total:i64=0;
 var at:i64=48;
 for index in count {
  let id=index+1;
  let name=readPath(bytes,at);
  if name.len==0 || bytes.len-at<37 {return false;}
  scratch.clear();
  if id==root && (input.canonical(entry,scratch)!=Error.none || scratch[..]!=name) {return false;}
  if id==prelude && (input.canonical(options.prelude_path.value,scratch)!=Error.none || scratch[..]!=name) {return false;}
  scratch.clear();
  if input.canonical(name,scratch)!=Error.none || scratch[..]!=name {return false;}
  let is_std=id==prelude || project::isStdPath(name,options,std_root[..]);
  if bytes[at]!=is_std as u8 {return false;}
  if id==embedded {
   var size:u32=0;
   if !squid_native::standard_prelude_file(name[0],name.len as u64,options.max_source_bytes as u64,size) {return false;}
   total+=size;
  } else {
   scratch.clear();
   if input.read(name,options.max_source_bytes,scratch)!=Error.none {return false;}
   let digest=squid_support_goosehash::hash256(scratch[..]);
   if digest[..]!=bytes[at+1..at+33] {return false;}
   total+=scratch.len;
  }
  if total>options.max_total_source_bytes {return false;}
  let imports=squid_bytes::get_u32(bytes,at+33);
  at+=37;
  for i in imports {
   let raw=readPath(bytes,at);
   let target=readPath(bytes,at);
   scratch.clear();
   resolved.clear();
   if raw.len==0 || target.len==0 || input.resolve(name,raw,options,resolved)!=Error.none ||
      input.canonical(resolved[..],scratch)!=Error.none || scratch[..]!=target {return false;}
  }
 }
 let wasm=bytes[at..];
 if at>manifest_limit || wasm.len<8 || wasm.len>run_limit || squid_io::write_file(output,wasm)!=Error.none {return false;}
 stats.files=count;
 stats.source_bytes=total;
 stats.wasm_bytes=wasm.len;
 return true;
}

fn saveRun(path:const u8[:],options:Options,output:const u8[:],record:u8[>..<]&) {
 var input=project::FileInputs{..};
 if record.len>manifest_limit || input.read(output,run_limit,record)!=Error.none {return;}
 let checksum=runChecksum(options,record[32..]);
 for byte,i in checksum {record[i]=byte;}
 let _=dep::publish(path,record[..]);
}

fn projectLoad(writer:squid_io::Writer,command:Command,filename:const u8[:],options:Options,output:Text,policy:Policy,started:u64,stats:ProjectStats&,error_detail:u8[>..]&,check_only:bool,exiting:bool,prelude:const u8[:],prelude_lengths:const u32[:],prelude_text:u8[:],prelude_module:const squid_reuse_frozen_dependency::Module?,run_cache:const u8[:],shared:const u8[:])->bool,Error {
 let cacheable=run_cache.len!=0 && options.input_mode==project::InputMode.project && !runTracing();
 if cacheable && restoreRun(run_cache,filename,options,output.value,stats) {
  stats.load_us=elapsed(started);
  return true,Error.none;
 }
 var seed_path:u8[>..]=[];
 var seed_symbols:squid_reuse_frozen_dependency::Symbol[>..]=[];
 var seed_modules:squid_reuse_frozen_dependency::Module[1]=[default<squid_reuse_frozen_dependency::Module>()];
 var loaded=Project{};
 var reused=false;
 if (command==Command.build_project || command==Command.check_project) && options.input_mode==project::InputMode.project &&
    options.prelude_path.present && squid_inference_limits::configured()>=1000000 {
  let ready,failure=squid_prelude_image::loadEntry(filename,options,policy.frontend_workers,prelude,prelude_lengths,prelude_text,prelude_module,seed_path,seed_symbols,seed_modules[..],loaded);
  if failure!=Error.none {return false,failure;}
  reused=ready;
 }
 if !reused {
  let ordinary,error=project::loadParallel(filename,options,policy.frontend_workers);
  if error!=Error.none {formatIoError(error_detail,"load",filename,error);return false,error;}
  loaded=ordinary;
 }
 loaded.checking=project::Lowering{io:true,workers:effectiveWorkers(policy,loaded.units.len,loaded.source_bytes)};
 squid_direct_writer::setEmitWorkers(effectiveEmitWorkers(policy,loaded.source_bytes));
 // In a small one-shot build, returning these owners to their typed pools
 // creates freelists which the process will never allocate from again.
 let reclaim_at_exit=exiting && reused && loaded.units.len==2 && loaded.source_bytes<=524288;
 if reclaim_at_exit {stats.memory_scope="Process exit reclaims the final project owners. Allocation accounting is inactive.";}
 var record:u8[>..<]=[];
 if cacheable && loaded.diagnostics.len==0 {runManifest(loaded,record);}
 var seed=InputOwner{};
 var library:InputOwner[>..]=[];
 var modules:squid_reuse_frozen_dependency::Module[>..]=[];
 var reuse:bool[>..]=[];
 if reused && loaded.units.len>2 && options.std_root.present && command==Command.build_project {
  squid_prelude_image::useStandard(loaded,library,modules,reuse);
  if shared.len!=0 {
   stats.shared_modules=squid_prelude_image::useShared(loaded,options,shared,squid_config_state::configured_identity,library,modules,reuse,seed);
  }
  // Skip check workers when live modules have too little parallel work, while
  // keeping backend emit workers active.
  if loaded.order.len<=1 || (policy.frontend_workers==0 && !hasParallelCheckWork(loaded)) {loaded.checking.workers=1;}
 }
 if loaded.checking.workers>1 && loaded.units.len>=parallel_units && loaded.compiled_modules.len!=0 {
  let err=squid_prelude_image::retainStandard(loaded,library,seed);
  if err!=Error.none {
   seed.deinit();
   for &owner in library {owner.deinit();}
   loaded.deinit();
   return false,err;
  }
 }
 let accepted,error=projectLoaded(writer,command,filename,output,policy,started,stats,loaded,error_detail,check_only,reclaim_at_exit,seed);
 seed.deinit();
 for &owner in library {owner.deinit();}
 if record.len!=0 && accepted && error==Error.none {saveRun(run_cache,options,output.value,record);}
 squid_direct_writer::setEmitWorkers(1);
 let release_start=now();if !reclaim_at_exit {loaded.deinit();}stats.teardown_us+=elapsed(release_start);
 return accepted,error;
}
fn emitPrepared(writer:squid_io::Writer,output:Text,stats:ProjectStats&,loaded:Project&,prepared:const squid_reuse_partial_dependency::Prepared&,error_detail:u8[>..]&)->bool,Error {
 let emit_start=now();
 let backend=squid_phase_profile::enter(squid_phase_profile::Phase.backend);
 var pinfo=squid_check_wire_schema::ProgramInfo{};
 squid_check_wire_schema::analyzeWithForkFlags(prepared.units,prepared.entry,prepared.unit_has_fork,pinfo);
 var compiled=squid_reuse_dependency_consumer::Compiled{};
 var cerr=Error.none;
 squid_direct_lambda_sets::setActivePreLss(prepared.pre_lss_token);
 if !pinfo.issue.failed {
  compiled,cerr=squid_reuse_dependency_consumer::compileUnitsWithAnalysis(prepared.units,prepared.entry,pinfo);
 } else {
  compiled,cerr=squid_reuse_dependency_consumer::compileUnits(prepared.units,prepared.entry);
 }
 squid_direct_lambda_sets::setActivePreLss(0);
 backend.exit();
 if cerr!=Error.none {return false,cerr;}
 stats.emitted_functions=compiled.emitted_functions;
 if compiled.failed {
  let diag_err=diagnostic(writer,loaded.filename(compiled.diagnostic.unit),"emit",enumName(compiled.diagnostic.code),compiled.diagnostic.span.start,compiled.diagnostic.span.end,compiled.text());
  stats.emit_us=elapsed(emit_start);
  squid_reuse_dependency_consumer::freeBytes(compiled.message);
  squid_reuse_dependency_consumer::freeU32s(compiled.staged_dep_units);
  return false,diag_err;
 }
 stats.wasm_bytes=compiled.bytes.len;
 stats.emit_us=elapsed(emit_start);
 let write_start=now();
 assert(output.present);
 let werr=squid_io::write_file(output.value,compiled.bytes);
 squid_reuse_dependency_consumer::freeBytes(compiled.bytes);
 squid_reuse_dependency_consumer::freeU32s(compiled.staged_dep_units);
 if werr!=Error.none {formatIoError(error_detail,"write",output.value,werr);return false,werr;}
 stats.write_us=elapsed(write_start);
 return true,Error.none;
}
fn reportSourcePaths(loaded: const Project&) {
    if !squid_direct_writer::reportAllocEnabled() { return; }
    for unit, i in loaded.units.items {
        var line: u8[>..] = [];
        line.append("source-unit: ");
        squid_direct_function::appendU32Dec(line, (i+1) as u32);
        line.push(' ');
        for ch in loaded.filename((i+1) as u32) {
            line.push(if ch == '\n' || ch == '\r' { 63 } else { ch });
        }
        line.push('\n');
        squid_direct_writer::emitAllocReport(line[..]);
    }
}

fn projectPersistent(writer:squid_io::Writer,command:Command,filename:const u8[:],output:Text,stats:ProjectStats&,loaded:Project&,error_detail:u8[>..]&,seed:InputOwner)->bool,bool,Error {
 let prep_start=now();
 var prep,error=squid_reuse_partial_dependency::preparePersistent(loaded,null,seed);
 if error==Error.out_of_memory {prep.deinit();return false,true,error;}
 if error!=Error.none {prep.deinit();return false,false,Error.none;}
 match prep {
  ready payload=>{
   var prepared=payload.value;
   prep=squid_reuse_partial_dependency::Preparation.inactive;
   stats.body_elaborations=prepared.stats.body_elaborations;
   stats.imported_schemes=prepared.stats.imported_schemes;
   stats.body_lowerings=prepared.stats.body_lowerings;
   for unit in prepared.units {if unit.nodes.len!=0 {stats.core_nodes+=unit.nodes.len-1;}}
   stats.check_us=elapsed(prep_start);
   reportSourcePaths(loaded);
   if squid_config_state::runtime_index_checks {
    var optional_skip: bool[>..<] = [];
    for lib, j in loaded.units.items {
        optional_skip.push(lib.is_std || (j + 1) as u32 == loaded.prelude_unit);
    }
    squid_index_proofs::opportunistic(prepared.units, optional_skip[..], squid_direct_writer::emitWorkers() as i64);
 } else if require_index_proofs {
    var skip: bool[>..<] = [];
    for unit, index in loaded.units.items {
     skip.push(unit.is_std || (index + 1) as u32 == loaded.prelude_unit);
    }
    let failure, ierr = squid_index_proofs::check(prepared.units, skip[..]);
    if ierr != Error.none {
     let release_start=now();prepared.deinit();stats.teardown_us+=elapsed(release_start);
     return false,true,ierr;
    }
    if failure.node != 0 {
     let source = prepared.units[failure.unit-1].span(failure.node);
     let code = if failure.impossible { "array_bounds" } else { "index_proof_required" };
     var message: u8[>..] = [];
     squid_index_proofs::describeFailure(prepared.units, failure, if failure.source_unit != 0 { loaded.filename(failure.source_unit) } else { "" }, message, loaded.unit(failure.unit).source);
     let derr = diagnostic(writer, loaded.filename(failure.unit), "check-project", code, source.start, source.end, message[..]);
     let release_start=now();prepared.deinit();stats.teardown_us+=elapsed(release_start);
     return false,true,derr;
    }
   }
   if command==Command.check_project {
    let release_start=now();prepared.deinit();stats.teardown_us+=elapsed(release_start);
    return true,true,Error.none;
   }
   let release_start=now();
   for &unit in loaded.units.items {unit.tree.deinit();project::releaseSource(unit.source);unit.source=default<const u8[:]>();}
   loaded.releaseParseShared();
   stats.teardown_us+=elapsed(release_start);
   let accepted,err=emitPrepared(writer,output,stats,loaded,prepared,error_detail);
   let rel=now();prepared.deinit();stats.teardown_us+=elapsed(rel);
   return accepted,true,err;
  },
  _=>{
   prep.deinit();
   return false,false,Error.none;
  },
 }
}
fn projectLoaded(writer:squid_io::Writer,command:Command,filename:const u8[:],output:Text,policy:Policy,started:u64,stats:ProjectStats&,loaded:Project&,error_detail:u8[>..]&,check_only:bool,reclaim_at_exit:bool,seed:InputOwner)->bool,Error {
 stats.source_bytes=loaded.source_bytes;stats.files=loaded.units.len;stats.symbol_bytes=loaded.symbols.bytes.len;for u_idx in 0..loaded.units.len {let n=loaded.unitNodeCount((u_idx+1) as u32);if n!=0 {stats.syntax_nodes+=n-1;}}
 for item in loaded.diagnostics.items {let path=if item.unit!=0 {loaded.filename(item.unit)}else {filename};var error=Error.none;if item.publication.present {let unit .= loaded.unit(item.unit);if item.parse_code.present {error=frontendDiagnostic(writer,path,"parse-project",unit.source,item.publication.value,unit.tree.diagnostics.items);}else {error=frontendDiagnostic(writer,path,"parse-project",unit.source,item.publication.value,item.lexical_details);}}else {error=diagnostic(writer,path,"parse-project",item.codeName(),item.span.start,item.span.end,item.message());}if error!=Error.none {return false,error;}}
 stats.load_us=elapsed(started);if loaded.diagnostics.len!=0 {return false,Error.none;}if command==Command.parse_project {return true,Error.none;}
 if (command==Command.build_project || (command==Command.check_project && !check_only)) && loaded.checking.workers>1 && loaded.checking.io && loaded.units.len>=16 && loaded.input_mode==project::InputMode.project {
  let accepted,handled,perr=projectPersistent(writer,command,filename,output,stats,loaded,error_detail,seed);
  if handled {return accepted,perr;}
 }
 let mat_err=loaded.materializeAllDeferred();
 if mat_err!=Error.none {return false,mat_err;}
 // The direct build consumes all modules together. Associated methods can
 // refer back to the defining module for their signatures.
 let compact=command==Command.build_project && loaded.checking.workers<=1;
 let check_start=now();var executor=squid_reuse_project_check::Workers{..};var checked,error=squid_reuse_project_check::checkProject(executor,loaded,ModuleDebit{},compact);if error!=Error.none {return false,error;}var checked_live=true;
 let accepted,error=projectChecked(writer,command,filename,output,policy,check_start,stats,loaded,checked,checked_live,error_detail,check_only,reclaim_at_exit);if checked_live && !reclaim_at_exit {let release_start=now();checked.deinit();stats.teardown_us+=elapsed(release_start);}return accepted,error;
}
struct DocDisplay {
 pool:squid_parse_symbols::Pool&,
 types:types::Store,
 nominals:const check::Nominal[:],
 contracts:const check::Contract[:],
 effect_templates:const check::EffectTemplate[:],
}
fn docRenderType(adapter:DocDisplay&,out:u8[>..<]&,ty:u32)->Error {
 out.clear();
 if ty==0 {return Error.none;}
 var visits:i64=4096;
 let error=squid_reuse_type_display::appendBounded(adapter,out,ty,visits);
 if error==Error.out_of_memory {return error;}
 return Error.none;
}
fn docFormatObligation(adapter:DocDisplay&,checked:const check::Checked&,out:u8[>..<]&,req:types::Obligation)->bool,Error {
 out.clear();
 var visits:i64=1024;
 match req.kind {
  contract=>{
   var cname_sym:u32=0;
   for c in checked.contracts {if c.identity==req.identity {cname_sym=c.name;break;}}
   if cname_sym!=0 {out.append(adapter.pool.get(cname_sym));}else {out.append("Trait");}
   let head=adapter.types.head(req.ty,0);
   let node=adapter.types.node(head);
   if node.tag==types::Tag.product {
    let args=adapter.types.list(types::List{node.a,node.b,..});
    for arg in args {
     out.push(' ');
     let err=squid_reuse_type_display::appendBounded(adapter,out,arg,visits);
     if err==Error.out_of_memory {return false,err;}
    }
   } else if req.ty!=0 {
    out.push(' ');
    let err=squid_reuse_type_display::appendBounded(adapter,out,req.ty,visits);
    if err==Error.out_of_memory {return false,err;}
   }
   return true,Error.none;
  },
  type_eq=>{
   let e1=squid_reuse_type_display::appendBounded(adapter,out,req.ty,visits);
   if e1==Error.out_of_memory {return false,e1;}
   out.append(" == ");
   let e2=squid_reuse_type_display::appendBounded(adapter,out,req.result,visits);
   if e2==Error.out_of_memory {return false,e2;}
   return true,Error.none;
  },
  arithmetic,ordered,equality,integer=>{
   out.append(types::obligationKindName(req.kind));
   out.push(' ');
   let err=squid_reuse_type_display::appendBounded(adapter,out,req.ty,visits);
   if err==Error.out_of_memory {return false,err;}
   return true,Error.none;
  },
  field,writable_field=>{
   if !req.explicit {return false,Error.none;}
   let err=squid_reuse_type_display::appendBounded(adapter,out,req.ty,visits);
   if err==Error.out_of_memory {return false,err;}
   if req.name!=0 {out.push('.');out.append(adapter.pool.get(req.name));}
   if req.result!=0 {
    out.append(": ");
    let e2=squid_reuse_type_display::appendBounded(adapter,out,req.result,visits);
    if e2==Error.out_of_memory {return false,e2;}
   }
   return true,Error.none;
  },
  _=>{return false,Error.none;},
 }
}
fn docWriteObligations(jw:squid_json::Writer&,adapter:DocDisplay&,checked:const check::Checked&,items:const types::Obligation[:],scratch:u8[>..<]&)->Error {
 let err=jw.beginArray();if err!=Error.none {return err;}
 for req in items {
  let show,ferr=docFormatObligation(adapter,checked,scratch,req);
  if ferr!=Error.none {return ferr;}
  if !show {continue;}
  let e2=jw.element(scratch[..]);if e2!=Error.none {return e2;}
 }
 return jw.endArray();
}
fn emitDocModule(stream:squid_io::Writer,loaded:Project&,checked:const check::Checked&,unit_id:u32)->Error {
 let unit .= loaded.unit(unit_id);
 let tree .= unit.tree;
 var adapter=DocDisplay{loaded.symbols,checked.types,checked.nominals,checked.contracts,checked.effect_templates};
 var bytes:u8[>..]=[];
 var jw=squid_json::Writer{bytes,squid_json::Options{..},..};
 var scratch:u8[>..<]=[];
 jw.beginObject();
 jw.field("kind","doc_module");
 jw.field("filename",loaded.filename(unit_id));
 jw.field("is_std",unit.is_std);
 jw.field("is_prelude",unit_id==loaded.prelude_unit);
 // Types (nominals: data, opaque, alias)
 jw.key("types");
 jw.beginArray();
 for nominal in checked.nominals {
  if nominal.identity.unit!=unit_id {continue;}
  if !ast::declaration_traits(tree,nominal.declaration).published {continue;}
  let hide_rep=nominal.is_opaque;
  squid_json::separator(jw,squid_json::FrameKind.array);
  jw.beginObject();
  jw.field("name",loaded.symbols.get(nominal.name));
  var tkind:const u8[:]="data";
  if nominal.is_opaque {tkind="opaque";}
  else if nominal.alias!=0 {tkind="alias";}
  jw.field("kind",tkind);
  jw.field("opaque",nominal.is_opaque);
  jw.key("params");
  jw.beginArray();
  for psym in checked.types.list(nominal.parameter_names) {jw.element(loaded.symbols.get(psym));}
  jw.endArray();
  jw.key("alias");
  if !hide_rep&&nominal.alias!=0 {
   let rerr=docRenderType(adapter,scratch,nominal.alias);if rerr!=Error.none {return rerr;}
   squid_json::quoted(jw,scratch[..]);
  } else {jw.nullValue();}
  jw.key("constructors");
  jw.beginArray();
  if !hide_rep&&nominal.alias==0 {
   let has_decl=nominal.declaration!=0&&(nominal.declaration as i64)<tree.nodes.len&&tree.node(nominal.declaration).tag==ast::tag_data_decl;
   for cidx in checked.types.list(nominal.constructors) {
    let ctor=checked.constructors[cidx];
    if ctor.private {continue;}
    var cspan=ast::Span{..};
    var ctor_ast:u32=0;
    if has_decl {
     let cnodes=tree.children(tree.node(nominal.declaration).b);
     if (ctor.tag as i64)<cnodes.len {ctor_ast=cnodes[ctor.tag];cspan=tree.span(ctor_ast);}
    }
    squid_json::separator(jw,squid_json::FrameKind.array);
    jw.beginObject();
    jw.field("name",loaded.symbols.get(ctor.name));
    jw.field("declared_record",ctor.declared_record);
    jw.key("payload");
    if ctor.payload!=0 {
     let rerr=docRenderType(adapter,scratch,ctor.payload);if rerr!=Error.none {return rerr;}
     squid_json::quoted(jw,scratch[..]);
    } else {jw.nullValue();}
    jw.key("fields");
    jw.beginArray();
    if ctor.payload!=0 {
     let resolved,perr=adapter.types.resolve(ctor.payload,0);
     if perr==Error.none {
      let pnode=adapter.types.node(resolved);
      if pnode.tag==types::Tag.record {
       var emitted_from_ast=false;
       if ctor_ast!=0 {
        let pay_ast=tree.node(ctor_ast).b;
        if pay_ast!=0&&tree.node(pay_ast).tag==ast::tag_type_record {
         emitted_from_ast=true;
         for fid in tree.children(pay_ast) {
          let fnode=tree.node(fid);
          let fspan=tree.span(fid);
          var has_default=false;
          if fnode.c!=0&&((fnode.c-1+2) as i64)<tree.extra.items.len {
           has_default=tree.extra.items[fnode.c-1+2]!=0;
          }
          var fty:u32=0;
          for fi in 0..pnode.b {
           let rf=checked.types.recordField(pnode,fi);
           if rf.name==fnode.a {fty=rf.ty;break;}
          }
          let rerr=docRenderType(adapter,scratch,fty);if rerr!=Error.none {return rerr;}
          squid_json::separator(jw,squid_json::FrameKind.array);
          jw.beginObject();
          jw.field("name",loaded.symbols.get(fnode.a));
          jw.field("type",scratch[..]);
          jw.field("has_default",has_default);
          jw.field("start",fspan.start);
          jw.field("end",fspan.end);
          jw.endObject();
         }
        }
       }
       if !emitted_from_ast {
        for fi in 0..pnode.b {
         let rf=checked.types.recordField(pnode,fi);
         let rerr=docRenderType(adapter,scratch,rf.ty);if rerr!=Error.none {return rerr;}
         squid_json::separator(jw,squid_json::FrameKind.array);
         jw.beginObject();
         jw.field("name",loaded.symbols.get(rf.name));
         jw.field("type",scratch[..]);
         jw.field("has_default",false);
         jw.field("start",0 as u32);
         jw.field("end",0 as u32);
         jw.endObject();
        }
       }
      }
     }
    }
    jw.endArray();
    jw.field("start",cspan.start);
    jw.field("end",cspan.end);
    jw.endObject();
   }
  }
  jw.endArray();
  var nspan=ast::Span{..};
  if nominal.declaration!=0&&(nominal.declaration as i64)<tree.nodes.len {nspan=tree.span(nominal.declaration);}
  jw.field("start",nspan.start);
  jw.field("end",nspan.end);
  jw.endObject();
 }
 jw.endArray();
 // Traits (contracts)
 jw.key("traits");
 jw.beginArray();
 for contract in checked.contracts {
  if contract.identity.unit!=unit_id {continue;}
  if !ast::declaration_traits(tree,contract.declaration).published {continue;}
  squid_json::separator(jw,squid_json::FrameKind.array);
  jw.beginObject();
  jw.field("name",loaded.symbols.get(contract.name));
  jw.key("params");
  jw.beginArray();
  for psym in checked.types.list(contract.parameter_names) {jw.element(loaded.symbols.get(psym));}
  jw.endArray();
  jw.key("where");
  let werr=docWriteObligations(jw,adapter,checked,checked.contract_predicates[contract.predicates.start..contract.predicates.start+contract.predicates.len],scratch);
  if werr!=Error.none {return werr;}
  jw.key("members");
  jw.beginArray();
  for member in checked.contract_members[contract.members.start..contract.members.start+contract.members.len] {
   squid_json::separator(jw,squid_json::FrameKind.array);
   jw.beginObject();
   jw.field("name",loaded.symbols.get(member.name));
   var mkind:const u8[:]="value";
   if member.kind==iface::ContractMemberKind.defined_type {mkind="defined_type";}
   else if member.kind==iface::ContractMemberKind.abstract_type {mkind="abstract_type";}
   jw.field("kind",mkind);
   jw.key("type");
   if member.root!=0 {
    let rerr=docRenderType(adapter,scratch,member.root);if rerr!=Error.none {return rerr;}
    squid_json::quoted(jw,scratch[..]);
   } else {jw.nullValue();}
   jw.endObject();
  }
  jw.endArray();
  var tspan=ast::Span{..};
  if contract.declaration!=0&&(contract.declaration as i64)<tree.nodes.len {tspan=tree.span(contract.declaration);}
  jw.field("start",tspan.start);
  jw.field("end",tspan.end);
  jw.endObject();
 }
 jw.endArray();
 // Effects (effect families)
 jw.key("effects");
 jw.beginArray();
 for family in checked.effect_families {
  if family.identity.unit!=unit_id {continue;}
  var declaration:u32=0;
  for rid in tree.roots.items {
   let root=tree.node(rid);
   if (root.tag==ast::tag_effect_decl||root.tag==ast::tag_effect_type_decl)&&root.a==family.name {declaration=rid;break;}
  }
  if !ast::declaration_traits(tree,declaration).published {continue;}
  squid_json::separator(jw,squid_json::FrameKind.array);
  jw.beginObject();
  jw.field("name",loaded.symbols.get(family.name));
  jw.field("callable",family.callable);
  jw.key("params");
  jw.beginArray();
  for psym in checked.types.list(family.parameter_names) {jw.element(loaded.symbols.get(psym));}
  jw.endArray();
  jw.key("operations");
  jw.beginArray();
  for op_idx in checked.types.list(family.operations) {
   let op=checked.effect_templates[op_idx];
   squid_json::separator(jw,squid_json::FrameKind.array);
   jw.beginObject();
   jw.field("name",loaded.symbols.get(op.name));
   let pe=docRenderType(adapter,scratch,op.parameter);if pe!=Error.none {return pe;}
   jw.field("parameter",scratch[..]);
   let re=docRenderType(adapter,scratch,op.result);if re!=Error.none {return re;}
   jw.field("result",scratch[..]);
   jw.endObject();
  }
  jw.endArray();
  let espan=tree.span(declaration);
  jw.field("start",espan.start);
  jw.field("end",espan.end);
  jw.endObject();
 }
 jw.endArray();
 // Values & functions
 jw.key("values");
 jw.beginArray();
 for binding,bidx in checked.bindings {
  if binding.kind!=iface::Kind.global {continue;}
  if binding.external.present||binding.declaration==0 {continue;}
  if (binding.declaration as i64)>=tree.nodes.len {continue;}
  if binding.private||!ast::declaration_traits(tree,binding.declaration).published {continue;}
  if tree.testMeta(binding.declaration).present {continue;}
  let dtag=tree.node(binding.declaration).tag;
  if dtag!=ast::tag_value_decl&&dtag!=ast::tag_entry_kernel_decl&&dtag!=ast::tag_entry_process_decl {continue;}
  squid_json::separator(jw,squid_json::FrameKind.array);
  jw.beginObject();
  jw.field("name",loaded.symbols.get(binding.name));
  var vkind:const u8[:]="const";
  if dtag==ast::tag_entry_kernel_decl {vkind="kernel";}
  else if dtag==ast::tag_entry_process_decl {vkind="process";}
  else if binding.named_function {vkind="func";}
  jw.field("kind",vkind);
  jw.key("modifier");
  if dtag==ast::tag_entry_kernel_decl {squid_json::quoted(jw,"entry");}
  else if dtag==ast::tag_entry_process_decl {squid_json::quoted(jw,"entry");}
  else {
   let vdecl=tree.value_decl(binding.declaration);
   if vdecl.modifier!=0 {squid_json::quoted(jw,loaded.symbols.get(vdecl.modifier));}
   else if vdecl.exported {squid_json::quoted(jw,"entry");}
   else {jw.nullValue();}
  }
  let root_ty=if binding.scheme.root!=0 {binding.scheme.root}else {binding.ty};
  let rerr=docRenderType(adapter,scratch,root_ty);if rerr!=Error.none {return rerr;}
  jw.field("type",scratch[..]);
  jw.field("own_mask",binding.capability_parameters.own);
  jw.field("own_count",binding.capability_parameters.own_count);
  jw.key("where");
  let werr=docWriteObligations(jw,adapter,checked,checked.obligations[binding.scheme.obligations.start..binding.scheme.obligations.start+binding.scheme.obligations.len],scratch);
  if werr!=Error.none {return werr;}
  var assoc_type:u32=0;
  var assoc_member:u32=0;
  for assoc in checked.associated {
   if assoc.binding==(bidx as u32) {
    assoc_member=assoc.member;
    for nom in checked.nominals {if nom.identity==assoc.identity {assoc_type=nom.name;break;}}
    break;
   }
  }
  jw.key("associated_type");
  if assoc_type!=0 {squid_json::quoted(jw,loaded.symbols.get(assoc_type));}else {jw.nullValue();}
  jw.key("associated_member");
  if assoc_member!=0 {squid_json::quoted(jw,loaded.symbols.get(assoc_member));}else {jw.nullValue();}
  let vspan=tree.span(binding.declaration);
  jw.field("start",vspan.start);
  jw.field("end",vspan.end);
  jw.endObject();
 }
 jw.endArray();
 // Trait implementations
 jw.key("implementations");
 jw.beginArray();
 for impl_ in checked.implementations {
  if impl_.identity.unit!=unit_id {continue;}
  if !ast::declaration_traits(tree,impl_.declaration).published {continue;}
  squid_json::separator(jw,squid_json::FrameKind.array);
  jw.beginObject();
  jw.field("name",if impl_.name!=0 {loaded.symbols.get(impl_.name)}else {""});
  var cname_sym:u32=0;
  for c in checked.contracts {if c.identity==impl_.contract {cname_sym=c.name;break;}}
  if cname_sym!=0 {jw.field("contract",loaded.symbols.get(cname_sym));}else {jw.field("contract","");}
  jw.key("head");
  jw.beginArray();
  for hty in checked.types.list(impl_.head) {
   let rerr=docRenderType(adapter,scratch,hty);if rerr!=Error.none {return rerr;}
   jw.element(scratch[..]);
  }
  jw.endArray();
  jw.key("where");
  let werr=docWriteObligations(jw,adapter,checked,checked.implementation_predicates[impl_.predicates.start..impl_.predicates.start+impl_.predicates.len],scratch);
  if werr!=Error.none {return werr;}
  var ispan=ast::Span{..};
  if impl_.origin_span.present {ispan=impl_.origin_span.value;}
  else if impl_.declaration!=0&&(impl_.declaration as i64)<tree.nodes.len {ispan=tree.span(impl_.declaration);}
  jw.field("start",ispan.start);
  jw.field("end",ispan.end);
  jw.endObject();
 }
 jw.endArray();
 jw.endObject();
 if jw.failure!=Error.none {return jw.failure;}
 bytes.push('\n');
 return squid_io::write_all(stream,bytes[..]);
}
fn emitDocProject(writer:squid_io::Writer,loaded:Project&,checked:const CheckedProject&)->Error {
 for item,index in checked.modules {
  if !item.present||!item.value.valid {continue;}
  let unit_id=(index+1) as u32;
  let error=emitDocModule(writer,loaded,item.value.checked,unit_id);
  if error!=Error.none {return error;}
 }
 return Error.none;
}
fn projectChecked(writer:squid_io::Writer,command:Command,filename:const u8[:],output:Text,policy:Policy,check_start:u64,stats:ProjectStats&,loaded:Project&,checked:CheckedProject&,checked_live:bool&,error_detail:u8[>..]&,check_only:bool,reclaim_at_exit:bool)->bool,Error {
 stats.body_elaborations=checked.body_elaborations;stats.imported_schemes=checked.imported_schemes;for item in checked.modules {if !item.present {continue;}let types=item.value.checked.types;stats.type_nodes+=types.nodes.len;stats.type_versions+=types.versions.len;stats.check_occurs_steps+=types.occurs_steps;stats.row_versions+=types.effects.versions.len;stats.effect_rows+=types.effects.rows.len;stats.checker.add(item.value.checked.counters);}
 let error=projectDiagnostics(writer,filename,loaded,checked);if error!=Error.none {return false,error;}stats.check_us=elapsed(check_start);
 if command==Command.doc_project {
  let doc_err=emitDocProject(writer,loaded,checked);
  if doc_err!=Error.none {return false,doc_err;}
  return checked.diagnostics.len==0,Error.none;
 }
 if checked.diagnostics.len!=0 {return false,Error.none;}if command==Command.check_project&&check_only&&!require_index_proofs {return true,Error.none;}
 let lower_start=now();
 var units:Core[>..]=[];units.resize(loaded.units.len,default<Core>());
 var unit_owners:InputOwner[>..<]=[];let accepted,error=projectLowered(writer,command,filename,output,lower_start,stats,loaded,checked,checked_live,units[..],unit_owners,error_detail,reclaim_at_exit);
 let release_start=now();if !reclaim_at_exit {for &owner in unit_owners {owner.release();}}stats.teardown_us+=elapsed(release_start);return accepted,error;
}
fn projectLowered(writer:squid_io::Writer,command:Command,filename:const u8[:],output:Text,lower_start:u64,stats:ProjectStats&,loaded:Project&,checked:CheckedProject&,checked_live:bool&,units:Core[:],unit_owners:InputOwner[>..<]&,error_detail:u8[>..]&,reclaim_at_exit:bool)->bool,Error {
 for unit,index in loaded.units.items {let id=(index+1) as u32;
  let cached .= loaded.compiledModule(id);
  if cached {units[index]=cached.core;stats.core_nodes+=cached.core.nodes.len-1;continue;}
  let lowering=squid_phase_profile::enter(squid_phase_profile::Phase.lower);let owned,error=squid_check_core_builder::lowerWithOrigins(unit.tree,loaded.symbols,checked.module(id).checked,squid_reuse_project_check::moduleOrigins(loaded));lowering.exit();if error!=Error.none {return false,error;}
  var lowered=owned;lowered.value.unit=id;units[index]=lowered.value;unit_owners.push(lowered.owner);stats.core_nodes+=units[index].nodes.len-1;stats.body_lowerings+=units[index].body_lowerings;
  if units[index].diagnostics.len!=0 {let error=lowerDiagnostics(writer,loaded.filename(id),units[index],unit.source);stats.lower_us=elapsed(lower_start);return false,error;}
  stats.lower_us=elapsed(lower_start);}
 reportSourcePaths(loaded);
 if squid_config_state::runtime_index_checks {
    var optional_skip: bool[>..<] = [];
    for lib, j in loaded.units.items {
        optional_skip.push(lib.is_std || (j + 1) as u32 == loaded.prelude_unit);
    }
    squid_index_proofs::opportunistic(units, optional_skip[..], squid_direct_writer::emitWorkers() as i64);
 } else if require_index_proofs {
  var skip: bool[>..<] = [];
  for unit, index in loaded.units.items {
   skip.push(unit.is_std || (index + 1) as u32 == loaded.prelude_unit);
  }
  let failure, error = squid_index_proofs::check(units, skip[..]);
  if error != Error.none { return false, error; }
  if failure.node != 0 {
   let source = units[failure.unit-1].span(failure.node);
   let code = if failure.impossible { "array_bounds" } else { "index_proof_required" };
   var message: u8[>..] = [];
   squid_index_proofs::describeFailure(units, failure, if failure.source_unit != 0 { loaded.filename(failure.source_unit) } else { "" }, message, loaded.unit(failure.unit).source);
   let error = diagnostic(writer, loaded.filename(failure.unit), "check-project", code, source.start, source.end, message[..]);
   return false, error;
  }
 }
 if command==Command.check_project {return true,Error.none;}
 // Paths and the tiny import catalog remain for diagnostics; source, syntax
 // and mutable inference state cannot be consulted by emission.
 let release_start=now();if !reclaim_at_exit {checked.deinit();checked_live=false;for &unit in loaded.units.items {unit.tree.deinit();project::releaseSource(unit.source);unit.source=default<const u8[:]>();}}stats.teardown_us+=elapsed(release_start);
 // The backend's result is an owner of its own, requested in its phase.
 let emit_start=now();let backend=squid_phase_profile::enter(squid_phase_profile::Phase.backend);let compiled,error=squid_reuse_dependency_consumer::compileUnits(units,loaded.entry);backend.exit();if error!=Error.none {return false,error;}stats.emitted_functions=compiled.emitted_functions;
 if compiled.failed {let error=diagnostic(writer,loaded.filename(compiled.diagnostic.unit),"emit",enumName(compiled.diagnostic.code),compiled.diagnostic.span.start,compiled.diagnostic.span.end,compiled.text());stats.emit_us=elapsed(emit_start);squid_reuse_dependency_consumer::freeBytes(compiled.message);squid_reuse_dependency_consumer::freeU32s(compiled.staged_dep_units);return false,error;}
 stats.wasm_bytes=compiled.bytes.len;stats.emit_us=elapsed(emit_start);let write_start=now();assert(output.present);let error=squid_io::write_file(output.value,compiled.bytes);squid_reuse_dependency_consumer::freeBytes(compiled.bytes);squid_reuse_dependency_consumer::freeU32s(compiled.staged_dep_units);if error!=Error.none {formatIoError(error_detail,"write",output.value,error);return false,error;}stats.write_us=elapsed(write_start);return true,Error.none;
}
