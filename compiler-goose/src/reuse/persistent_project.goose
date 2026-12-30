// Fresh project workers publish their imported interfaces and completed Core.
namespace squid_reuse_partial_dependency;
namespace project_check = squid_reuse_project_check;
import .partial_dependency;
import reuse.persistent_names;
import reuse.persistent_unit;
import support.bytes;
import support.native;
import support.project_packet;
import inference_limits;
import work_counters;
import phase_profile;
import direct.lambda_sets;

fn preparePersistent(source:Project&,retained:Retained?,seed:Owner=Owner{},
                     raw_parsed_symbols:i64=0,full_order:const u32[:]=default<const u32[:]>(),
                     seed_from_standard:bool=false)->Preparation,Error {
 // Plain #run reads checked Core at emission. Quoted code still uses the live
 // source checker; numeric validation is checked per-unit in parallel workers.
 for unit in source.units.items {
  if unitNeedsLiveValues(unit,source.symbols) {return Preparation.inactive,Error.none;}
 }
 let handle=squid_native::persist_open(source.units.len as u32);
 if handle==0 {return Preparation.inactive,Error.none;}
 if !retained {
  let prepared,failure=runPersistent(source,handle,default<const u8[:][:]>(),default<ModuleDebit[:]>(),seed);
  squid_native::persist_close(handle);
  return prepared,failure;
 }
 let seed_symbols=source.symbols.entries.len;
 let parsed=if raw_parsed_symbols!=0 {raw_parsed_symbols} else {seed_symbols};
 var symbols,error=squid_parse_symbols::initPooled();
 if error!=Error.none {squid_native::persist_close(handle);return Preparation.inactive,error;}
 let allocation=project_check::replaySymbols(symbols,source.symbols,seed_symbols);
 if allocation!=Error.none {symbols.deinit();squid_native::persist_close(handle);return Preparation.inactive,allocation;}
 var input=squid_reuse_project::canonicalLoaded(source,source.compiled_modules,source.compiled_reuse);
 input.symbols=squid_parse_symbols::canonical(symbols);
 var packets=allocateRetainedPackets(source.units.len);
 var debits=project_check::allocateModuleDebits(source.units.len);
 let prepared,failure=runPersistent(input,handle,packets,debits,seed);
 squid_native::persist_close(handle);
 match prepared {
  ready=>{
   let modules=source.compiled_modules;
   let reuse=source.compiled_reuse;
   if modules.len!=0 {
    let serr=retained.adoptSeed(seed,modules,reuse,seed_symbols,seed_from_standard);
    if serr!=Error.none {
     retained.deinit();
     releaseRetainedPackets(packets);
     project_check::releaseModuleDebits(debits);
     var drop=prepared;
     drop.deinit();
     symbols.deinit();
     return Preparation.inactive,serr;
    }
   }
   retained.adoptPersistent(source,symbols,parsed,debits,packets,full_order);
  },
  _=>{releaseRetainedPackets(packets);project_check::releaseModuleDebits(debits);},
 }
 symbols.deinit();
 return prepared,failure;
}

fn registerGraph(source:const Project&,handle:u64)->bool {
 // Verified producers are available in every worker before the first claim.
 for module,index in source.compiled_modules {
  if source.compiledModule(index+1)!=null && !squid_native::persist_cached(handle,(index+1) as u32) {return false;}
 }
 // Longest remaining downstream path, estimated by syntax node count.
 var weight:u32[>..]=[];
 weight.resize(source.units.len,0);
 var at=source.order.items.len;
 while at>0 {
  at--;
  let unit=source.order.items[at];
  let item .= source.unit(unit);
  let self_w=source.unitNodeCount(unit);
  let path_w=min(4294967295 as i64,self_w+(weight[unit-1] as i64)) as u32;
  // A ready leaf competes on its own cost. An import also gets credit
  // for the longest chain it can unblock.
  if !squid_native::persist_node(handle,unit,path_w) {return false;}
  for imported in source.unitImports(unit) {
   weight[imported.target-1]=max(path_w,weight[imported.target-1]);
  }
  let prelude=source.prelude_unit;
  if item.implicit_prelude && prelude!=0 && prelude!=unit {
   weight[prelude-1]=max(path_w,weight[prelude-1]);
  }
 }
 for unit in source.order.items {
  for imported in source.unitImports(unit) {
   if !squid_native::persist_edge(handle,unit,imported.target) {return false;}
  }
  let prelude=source.prelude_unit;
  if source.unit(unit).implicit_prelude && prelude!=0 && prelude!=unit {
   if !squid_native::persist_edge(handle,unit,prelude) {return false;}
  }
 }
 return true;
}

fn runPersistent(source:Project&,handle:u64,packets:const u8[:][:],debits:ModuleDebit[:],seed:Owner)->Preparation,Error {
 if !registerGraph(source,handle) {return Preparation.inactive,Error.none;}
 let seed_symbols=source.symbols.entries.len;
 let names,error=project_check::preparePersistentNames(source);
 if error!=Error.none || !names {return Preparation.inactive,error;}
 let width=min(16,min(source.order.len,source.checking.workers as i64));
 let need_interface=packets.len!=0;
 let owner,error=squid_reuse_dependency_payload::init();
 if error!=Error.none {return Preparation.inactive,error;}
 var ready=Prepared{entry:source.entry,source_bytes:source.source_bytes,catalog_owner:owner,..};
 // Resolve display paths and index the verified exports once. The forked
 // lanes share those pages and write their own checker state on first use.
 let origins=project_check::moduleOrigins(source);
 if origins.failure!=Error.none {ready.deinit();return Preparation.inactive,origins.failure;}
 var engine,error=project_check::initPersistentWorker(source);
 if error!=Error.none {ready.deinit();return Preparation.inactive,error;}
 if source.compiled_modules.len!=0 {engine.seed_symbols=seed_symbols;}
 var pids:i64[16]=[0;16];
 squid_native::persist_set_workers(handle,width as u32);
 let timing=squid_phase_profile::enter(squid_phase_profile::Phase.check);
 var children:u64=0;
 let leaders=if width>=10 { 3 } else if width>=4 { 2 } else { width };
 for g in 0..leaders {
  let start_lane=(g*width)/leaders;
  let end_lane=((g+1)*width)/leaders;
  let pid=squid_native::fork_process();
  if pid==0 {
   squid_phase_profile::installTrace(null);
   var sub_pids:i64[8]=[0;8];
   var sub_n:i64=0;
   for lane in (start_lane+1)..end_lane {
    let spid=squid_native::fork_process();
    if spid==0 {
     let error=runPersistentLane(engine,handle,need_interface);
     if error!=Error.none {squid_native::persist_fail(handle);squid_native::job_exit(1);}
     squid_native::job_exit(0);
    }
    if spid>0 {sub_pids[sub_n]=spid;sub_n++;}
   }
   let error=runPersistentLane(engine,handle,need_interface);
   var ok=error==Error.none;
   if !ok {squid_native::persist_fail(handle);}
   for si in 0..sub_n {
    if !squid_native::wait_success(sub_pids[si] as u32) {ok=false;}
   }
   if !ok {squid_native::persist_fail(handle);squid_native::job_exit(1);}
   squid_native::job_exit(0);
  }
  if pid>0 {pids[g]=pid;children+=(end_lane-start_lane) as u64;}
 }
 engine.deinit();
 if children==0 {timing.exit();ready.deinit();return Preparation.inactive,Error.none;}
 // Decode in source order as workers publish Core. Budget checks and
 // publication still follow the same order and require a successful join.
 let failure=gatherPersistent(source,handle,ready,children,packets,debits,seed);
 if failure!=Error.none {
  squid_native::persist_fail(handle);
  for pid in pids {if pid>0 {squid_native::persist_kill_child(pid as u32);}}
 }
 var valid=failure==Error.none;
 for pid in pids {
  if pid>0 {if !squid_native::wait_success(pid as u32) {valid=false;}}
 }
 if !valid {squid_phase_profile::recordChecking(squid_work_counters::Frontend{parallel_worker_processes:children,parallel_retries:1,..});}
 timing.exit();
 if !valid {ready.deinit();return Preparation.inactive,failure;}
 return Preparation.ready{publishPrepared(ready)},Error.none;
}

fn runPersistentLane(engine:project_check::Engine&,handle:u64,need_interface:bool)->Error {
 var packet:u8[>..<]=[];
 var result=Error.none;
 loop {
  let claimed=squid_native::persist_claim(handle);
  if claimed==0 {break;}
  if claimed<0 {result=Error.invalid_artifact;break;}
  result=project_check::persistentUnit(engine,claimed as u32,handle,packet,need_interface);
  if result!=Error.none {squid_native::persist_fail(handle);break;}
 }
 // The child exits immediately. Only the parent releases the original state.
 return result;
}

fn gatherPersistent(source:const Project&,handle:u64,ready:Prepared&,children:u64,packets:const u8[:][:],debits:ModuleDebit[:],seed:Owner)->Error {
 let allocated=allocateProjectCatalog(ready,source,seed);
 if allocated!=Error.none {return allocated;}
 let wire,error=squid_project_packet::initOwner();
 if error!=Error.none {return error;}
 ready.wire_owner=wire;
 var resolution:i64=1000000;
 var associated=min(squid_inference_limits::configured(),9223372036854775807 as u64) as i64;
 var bytes:u8[>..]=[];
 var stored=default<(const u8[:])[:]>();
 if packets.len!=0 {stored=retained_packet_tables.realloc_slice(packets,packets.len);}
 var counts=squid_work_counters::Frontend{parallel_batches:1,parallel_worker_slots:children,parallel_worker_processes:children,..};
 let unit_count=source.units.len;
 var unit_debit:i64[>..]=[];
 unit_debit.resize(unit_count,0);
 var unit_candidates:i64[>..]=[];
 unit_candidates.resize(unit_count,0);
 var unit_seen:u8[>..]=[];
 unit_seen.resize(unit_count,0);
 // Overlap lambda-set pre-scanning with parallel worker checking. As each
 // module's Core arrives on MAIN, scan its local body events and projections,
 // and run type holds() memoization in dependency order via Kahn readiness.
 let pre_lss=squid_direct_lambda_sets::beginPreLss(unit_count);
 ready.pre_lss_token=pre_lss;
 var pending_deps:u32[>..]=[];
 var dep_head:u32[>..]=[];
 var dep_consumer:u32[>..]=[];
 var dep_next:u32[>..]=[];
 var kahn_q:u32[>..<]=[];
 var kahn_head:i64=0;
 if pre_lss!=0 {
  pending_deps.resize(unit_count,0);
  dep_head.resize(unit_count,0);
  dep_consumer.push(0);
  dep_next.push(0);
  var dep_mark:u32[>..]=[];
  dep_mark.resize(unit_count,0);
  let prelude=source.prelude_unit;
  for u in 1..(unit_count+1) {
   let uid=u as u32;
   let u_idx=u-1;
   for imported in source.unitImports(uid) {
    let dep=imported.target;
    if dep==0 || dep==uid || (dep as i64)>unit_count || dep_mark[dep-1]==uid {continue;}
    dep_mark[dep-1]=uid;
    pending_deps[u_idx]+=1;
    let eidx=dep_consumer.len as u32;
    dep_consumer.push(uid);
    dep_next.push(dep_head[dep-1]);
    dep_head[dep-1]=eidx;
   }
   if source.unit(uid).implicit_prelude && prelude!=0 && prelude!=uid && dep_mark[prelude-1]!=uid {
    dep_mark[prelude-1]=uid;
    pending_deps[u_idx]+=1;
    let eidx=dep_consumer.len as u32;
    dep_consumer.push(uid);
    dep_next.push(dep_head[prelude-1]);
    dep_head[prelude-1]=eidx;
   }
  }
 }
 // Decode completed Core packets in completion order so the coordinator overlaps
 // deserialization with worker execution, then apply deterministic source-order
 // budget checks and retained-packet publication.
 for module,index in source.compiled_modules {
  let id=(index+1) as u32;
  if source.compiledModule(id)==null {continue;}
  if module.resolution_used>(resolution as u64) || module.associated_used>(associated as u64) {return Error.invalid_artifact;}
  resolution-=module.resolution_used as i64;
  associated-=module.associated_used as i64;
  if stored.len!=0 {
   debits[index]=ModuleDebit{module.resolution_used as i64,module.associated_used as i64,source.symbols.entries.len};
  }
  if module.identity.prelude {counts.verified_preludes++;}
  let path,error=ready.catalog_owner.copy(source.filename(id));
  if error!=Error.none {return error;}
  ready.paths[index]=path;
  unit_seen[index]=1;
  if pre_lss!=0 {
   squid_direct_lambda_sets::preScanUnit(pre_lss,ready.units,id);
   if pending_deps[index]==0 {kahn_q.push(id);}
  }
 }
 if pre_lss!=0 {
  while kahn_head<kahn_q.len {
   let v=kahn_q[kahn_head];
   kahn_head+=1;
   squid_direct_lambda_sets::preScanUnitTypes(pre_lss,ready.units,v);
   var e=dep_head[v-1];
   while e!=0 {
    let c=dep_consumer[e];
    if pending_deps[c-1]>0 {pending_deps[c-1]-=1;}
    if pending_deps[c-1]==0 && unit_seen[c-1]!=0 {kahn_q.push(c);}
    e=dep_next[e];
   }
  }
 }
 for _ in 0..source.order.items.len {
  var unit:u32=0;
  let size=squid_native::persist_wait_any_core(handle,unit);
  if size<squid_project_packet::execution_core_header_bytes || unit==0 || (unit as i64)>unit_count || unit_seen[unit-1]!=0 {return Error.invalid_artifact;}
  unit_seen[unit-1]=1;
  counts.parallel_worker_reply_bytes+=size as u64;
  let bcount=squid_native::persist_batch_seq(handle,unit);
  for bseq in 1..(bcount+1) {
   let bsz=squid_native::persist_batch_size(handle,unit,bseq);
   if bsz>0 {
    counts.parallel_declaration_batches++;
    counts.parallel_worker_reply_bytes+=bsz as u64;
   }
  }
  let interface_size=squid_native::persist_size(handle,unit,1);
  if interface_size>0 {counts.parallel_worker_reply_bytes+=interface_size as u64;}
  var debit:i64=0;
  var candidates:i64=0;
  let failure=readPersistentCoreFromPersist(handle,unit,size,bytes,ready,debit,candidates,counts);
  if failure!=Error.none {return failure;}
  unit_debit[unit-1]=debit;
  unit_candidates[unit-1]=candidates;
  if pre_lss!=0 {
   squid_direct_lambda_sets::preScanUnit(pre_lss,ready.units,unit);
   if pending_deps[unit-1]==0 {kahn_q.push(unit);}
   while kahn_head<kahn_q.len {
    let v=kahn_q[kahn_head];
    kahn_head+=1;
    squid_direct_lambda_sets::preScanUnitTypes(pre_lss,ready.units,v);
    var e=dep_head[v-1];
    while e!=0 {
     let c=dep_consumer[e];
     if pending_deps[c-1]>0 {pending_deps[c-1]-=1;}
     if pending_deps[c-1]==0 && unit_seen[c-1]!=0 {kahn_q.push(c);}
     e=dep_next[e];
    }
   }
  }
  if stored.len!=0 {
   if interface_size<=0 {return Error.invalid_artifact;}
   let packet=project_check::owned_u8.alloc_slice(interface_size);
   if !squid_native::persist_read(handle,unit,1,packet[0],interface_size as u64) {
    project_check::releaseOwned(packet);
    return Error.invalid_artifact;
   }
   stored[unit-1]=packet;
  }
 }
 for unit in source.order.items {
  let path,error=ready.catalog_owner.copy(source.filename(unit));
  if error!=Error.none {return error;}
  ready.paths[unit-1]=path;
  let debit=unit_debit[unit-1];
  let candidates=unit_candidates[unit-1];
  if unit_seen[unit-1]==0 || debit>resolution || candidates>associated {return Error.invalid_artifact;}
  resolution-=debit;
  associated-=candidates;
  if stored.len!=0 {
   debits[unit-1]=ModuleDebit{debit,candidates,source.symbols.entries.len};
  }
  ready.stats.syntax_nodes+=source.unitNodeCount(unit)-1;
 }
 squid_phase_profile::recordChecking(counts);
 return Error.none;
}

fn readPersistentCoreFromPersist(handle:u64,unit:u32,total_size:i64,prefix_scratch:u8[>..]&,ready:Prepared&,out_debit:i64&,out_candidates:i64&,counts:squid_work_counters::Frontend&)->Error {
 let hdr_len=squid_project_packet::execution_core_header_bytes;
 if total_size<hdr_len {return Error.invalid_artifact;}
 var hdr:u8[64]=[0;64];
 if !squid_native::persist_read_at(handle,unit,2,0,hdr[0],hdr_len as u64) {return Error.invalid_artifact;}
 let prefix_len=squid_bytes::get_u32(hdr[..],0) as i64;
 var lens:i64[15]=[0;15];
 var table_total:i64=0;
 for i in 0..15 {
  let l=squid_bytes::get_u32(hdr[..],4+i*4) as i64;
  lens[i]=l;
  table_total+=l;
 }
 if prefix_len<=0 || prefix_len>squid_project_packet::limit || hdr_len+prefix_len+table_total!=total_size {return Error.invalid_artifact;}
 if prefix_len>prefix_scratch.len {prefix_scratch.resize(prefix_len,0);}
 if !squid_native::persist_read_at(handle,unit,2,hdr_len as u64,prefix_scratch[0],prefix_len as u64) {return Error.invalid_artifact;}
 var reader=squid_project_packet::Reader{prefix_scratch[..prefix_len],ready.wire_owner};
 var id:u32=0;
 var core=default<Core>();
 var bodies:i64=0;var schemes:i64=0;
 var norm=squid_work_counters::Normalization{};
 var work=squid_work_counters::Frontend{};
 var debit:i64=0;var candidates:i64=0;
 var check_cpu:u64=0;var freeze_cpu:u64=0;var lower_cpu:u64=0;var has_fork_byte:u8=0;
 squid_project_packet::get(reader,id);
 squid_project_packet::getExecutionCoreHeader(reader,core);
 squid_project_packet::get(reader,bodies);
 squid_project_packet::get(reader,schemes);
 squid_project_packet::get(reader,norm);
 squid_project_packet::get(reader,work);
 squid_project_packet::get(reader,debit);
 squid_project_packet::get(reader,candidates);
 squid_project_packet::get(reader,check_cpu);
 squid_project_packet::get(reader,freeze_cpu);
 squid_project_packet::get(reader,lower_cpu);
 squid_project_packet::get(reader,has_fork_byte);
 if reader.failure!=Error.none || reader.at!=reader.bytes.len || unit!=id || core.unit!=unit || core.diagnostics.len!=0 || bodies<0 || schemes<0 || debit<0 || candidates<0 {return Error.invalid_artifact;}
 var at:i64=hdr_len+prefix_len;
 let terr=squid_project_packet::getExecutionCoreTablesFromPersist(handle,unit,2,at,total_size,lens[..],ready.wire_owner,core);
 if terr!=Error.none {return terr;}
 ready.units[unit-1]=core;
 ready.unit_has_fork[unit-1]=has_fork_byte;
 ready.stats.body_elaborations+=bodies;
 ready.stats.imported_schemes+=schemes;
 ready.stats.body_lowerings+=core.body_lowerings;
 ready.stats.normalization.merge(norm);
 counts.merge(work);
 counts.parallel_worker_jobs++;
 if work.verified_preludes==0 {counts.parallel_worker_cpu_samples++;}
 counts.parallel_worker_cpu_us+=check_cpu+freeze_cpu+lower_cpu;
 out_debit=debit;
 out_candidates=candidates;
 return Error.none;
}
