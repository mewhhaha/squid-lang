// Each worker owns decoded producer headers and the Checked and Core it makes.
namespace squid_reuse_project_check;
import .project_check;
import check.core_builder;
import reuse.dependency_snapshot;
import support.project_packet;
import support.bytes;
import work_counters;
import phase_profile;
import reuse.persistent_names;
import inference_limits;
import support.pooled_buffer;

type PersistentSummary=squid_check_check::SchemeSummary;
reusable[] var persistent_summaries:PersistentSummary[>..]=[];
struct PersistentProducer {
    values:ValueCatalog=ValueCatalog{..},
    owner:squid_project_packet::Owner=default<squid_project_packet::Owner>(),
    interface:squid_reuse_principal_interface::Interface=default<squid_reuse_principal_interface::Interface>(),
    exports:const Export[:]=default<const Export[:]>(),
    summaries:const PersistentSummary[:]=default<const PersistentSummary[:]>(),
    batch_seq:u32=0,
}
reusable[] var persistent_producers:PersistentProducer[>..]=[];
reusable[] var persistent_retired:PersistentProducer[>..]=[];
struct PersistentCache {
    prelude_methods:squid_support::Option<squid_check_check::PreludeMethods> =squid_support::none<squid_check_check::PreludeMethods>(),
    // A consumer can borrow both views during one check. Keep both
    // immutable and alive until this lane releases all producer references.
    batches:PersistentProducer[:]=default<PersistentProducer[:]>(),
    producers:PersistentProducer[:]=default<PersistentProducer[:]>(),
    retired:squid_support_pooled_buffer::Buffer<PersistentProducer> =squid_support_pooled_buffer::Buffer<PersistentProducer>{},
    scratch:u8[:]=default<u8[:]>(),
    shared:u64=0,
    current:u32=0,
    last_unit:u32=0,
    declaration_reads:u64=0,
    declaration_waits:u64=0,
    error:Error=Error.none,
}
reusable var persistent_caches:PersistentCache[>..]=[];

fn initPersistentWorker(source:Project)->Engine,Error {
    if source.input_mode!=squid_reuse_project::InputMode.project || source.diagnostics.len!=0 {
        return Engine{..},Error.invalid_artifact;
    }
    var engine,error=initEngine(source,Editor.none);
    if error!=Error.none {return Engine{..},error;}
    let error=engine.result.allocateModules(source.units.len);
    if error!=Error.none {engine.deinit();return Engine{..},error;}
    if source.compiled_modules.len!=0 {
        let error=engine.initCompiledCatalogs();
        if error!=Error.none {engine.deinit();return Engine{..},error;}
        for &catalog,index in engine.compiled_catalogs {
            if catalog.values.slots.len==0 {catalog.values=indexValues((index+1) as u32,catalog.exports);}
        }
    }
    if persistent_caches.len>=0xffffffff {engine.deinit();return Engine{..},Error.out_of_memory;}
    let producers=persistent_producers.alloc_slice(source.units.len);
    for &producer in producers {producer=PersistentProducer{..};}
    let batches=persistent_producers.alloc_slice(source.units.len);
    for &batch in batches {batch=PersistentProducer{..};}
    let index=persistent_caches.alloc_index(PersistentCache{producers:producers,batches:batches,..});
    engine.persistent_cache=(index+1) as u32;
    engine.source.symbols.read_only=true;
    engine.source.symbols.missing_name=false;
    predecodeEmbeddedPrelude(engine);
    if engine.source.prelude_unit!=0 {
        let cache:PersistentCache& =engine.persistentCache();
        if !cache.prelude_methods.present {
            let verified .= engine.source.compiledModule(engine.source.prelude_unit);
            if verified {
                cache.prelude_methods=squid_support::some(squid_check_check::buildPreludeMethodsFrozen(verified.interface));
            }
        }
    }
    return engine,Error.none;
}

// Decode the embedded standard prelude once on the coordinator before forking
// so every check worker inherits the decoded producer and PreludeMethods via COW.
fn predecodeEmbeddedPrelude(self_:Engine&) {
    if self_.persistent_cache==0 || self_.source.prelude_unit!=1 || self_.source.entry==1 ||
       self_.source.compiledModule(1)!=null || !standardPrelude(self_.source) ||
       squid_inference_limits::configured()<1000000 {
        return;
    }
    let count=squid_native::worker_prelude_names() as i64;
    if count<=1 || count>self_.source.symbols.entries.len {return;}
    var names_buf:u8[>..<]=[];
    preludeNames(self_.source,count,names_buf);
    if !squid_native::worker_prelude_matches(names_buf[0],names_buf.len as u64) {return;}
    let iface_size=squid_native::worker_prelude_interface_size();
    if iface_size<=0 || iface_size>squid_project_packet::limit {return;}
    var iface_bytes:u8[>..]=[];
    iface_bytes.resize(iface_size,0);
    if !squid_native::worker_prelude_interface_copy(iface_bytes[0],iface_size as u64) {return;}
    let cache:PersistentCache& =self_.persistentCache();
    if cache.producers.len==0 || cache.producers[0].owner.slot!=0 {return;}
    let derr=decodePersistentProducer(cache.producers[0],1,iface_bytes[..]);
    if derr!=Error.none {return;}
    if !cache.prelude_methods.present {
        cache.prelude_methods=squid_support::some(squid_check_check::buildPreludeMethodsFrozen(cache.producers[0].interface));
    }
}

fn persistentCache(self_:const Engine&)->PersistentCache& {
    assert(self_.persistent_cache!=0);
    return persistent_caches[self_.persistent_cache-1];
}

fn deinitPersistentProducer(self_:PersistentProducer&) {
    if self_.summaries.len!=0 {persistent_summaries.free_slice(self_.summaries);}
    releaseOwned(self_.values.slots);
    self_.owner.deinit();
    self_=PersistentProducer{..};
}
fn releaseRetiredBatches(cache:PersistentCache&) {
    for &item in cache.retired.items {
        if item.owner.slot!=0 {deinitPersistentProducer(item);}
    }
    squid_support_pooled_buffer::clear(cache.retired);
}
fn deinitPersistentProducers(self_:Engine&) {
    if self_.persistent_cache==0 {return;}
    let cache:PersistentCache& =self_.persistentCache();
    if cache.prelude_methods.present {squid_check_check::releasePreludeMethods(cache.prelude_methods.value);}
    for &producer in cache.producers {
        if producer.owner.slot!=0 {deinitPersistentProducer(producer);}
    }
    if cache.scratch.len!=0 {owned_u8.free_slice(cache.scratch);cache.scratch=default<u8[:]>();}
    for &batch in cache.batches {
        if batch.owner.slot!=0 {deinitPersistentProducer(batch);}
    }
    releaseRetiredBatches(cache);
    squid_support_pooled_buffer::deinit(cache.retired,persistent_retired);
    persistent_producers.free_slice(cache.batches);
    persistent_producers.free_slice(cache.producers);
    persistent_caches.free(self_.persistent_cache-1);
    self_.persistent_cache=0;
}

// Frozen catalogs are an immutable view for inference. The lane owns its
// decoded packet cache and remembers the first failure even when a service
// reports an optional result.
fn persistentProducer(self_:const Engine&,unit:u32,binding:u32=0)->const PersistentProducer? {
    if self_.persistent_cache==0 || unit==0 {return null;}
    let cache:PersistentCache& =self_.persistentCache();
    if unit==cache.current || cache.error!=Error.none {return null;}
    if unit>cache.producers.len {cache.error=Error.invalid_artifact;return null;}
    let selected:PersistentProducer& =cache.producers[unit-1];
    if selected.owner.slot==0 {
        let retained=self_.retainedPersistentPacket(unit);
        var error=Error.none;
        if retained.len!=0 {error=decodePersistentProducer(selected,unit,retained);}
        else {
            if squid_native::persist_size(cache.shared,unit,1)==0 {
                let batch:PersistentProducer& =cache.batches[unit-1];
                loop {
                    let cur_seq=squid_native::persist_batch_seq(cache.shared,unit);
                    if cur_seq>batch.batch_seq {
                        var next_batch=PersistentProducer{..};
                        error=readPersistentProducerBatch(cache,next_batch,unit,cache.shared,cur_seq);
                        if error!=Error.none {cache.error=error;return null;}
                        next_batch.batch_seq=cur_seq;
                        if batch.owner.slot!=0 {
                            let old_batch:PersistentProducer=batch;
                            let rerr=squid_support_pooled_buffer::push(cache.retired,old_batch,persistent_retired);
                            if rerr!=Error.none {deinitPersistentProducer(next_batch);cache.error=rerr;return null;}
                        }
                        batch=next_batch;
                    }
                    if batch.owner.slot==0 {
                        let next_seq=squid_native::persist_wait_batch(cache.shared,unit,0,binding);
                        if next_seq<0 {cache.error=Error.invalid_artifact;return null;}
                        if next_seq==0 {break;}
                        continue;
                    }
                    // Catalogs and export names are available immediately. A
                    // concrete lookup must never return a placeholder scheme.
                    if binding==0 {return batch;}
                    if binding<batch.interface.bindings.len && batch.interface.bindings[binding].scheme.root!=0 {
                        cache.declaration_reads++;
                        return batch;
                    }
                    cache.declaration_waits++;
                    let next_seq=squid_native::persist_wait_batch(cache.shared,unit,batch.batch_seq,binding);
                    if next_seq<0 {cache.error=Error.invalid_artifact;return null;}
                    if next_seq==0 {break;}
                }
            }
            error=readPersistentProducer(cache,selected,unit,cache.shared,1);
        }
        if error!=Error.none {cache.error=error;return null;}
    }
    return selected;
}

fn readPersistentProducerBatch(cache:PersistentCache&,destination:PersistentProducer&,unit:u32,shared:u64,seq:u32)->Error {
    let size=squid_native::persist_batch_size(shared,unit,seq);
    if size<=0 || size>squid_project_packet::limit {return Error.invalid_artifact;}
    if size>cache.scratch.len {
        var next_cap=size;
        if cache.scratch.len*2>next_cap {next_cap=cache.scratch.len*2;}
        if cache.scratch.len!=0 {owned_u8.free_slice(cache.scratch);}
        cache.scratch=owned_u8.alloc_slice(next_cap);
    }
    if !squid_native::persist_read_batch(shared,unit,seq,cache.scratch[0],size as u64) {
        return Error.invalid_artifact;
    }
    return decodePersistentProducer(destination,unit,cache.scratch[..size]);
}

fn readPersistentProducer(cache:PersistentCache&,destination:PersistentProducer&,unit:u32,shared:u64,kind:u32)->Error {
    let size=squid_native::persist_size(shared,unit,kind);
    if size<=0 || size>squid_project_packet::limit {return Error.invalid_artifact;}
    if size>cache.scratch.len {
        var next_cap=size;
        if cache.scratch.len*2>next_cap {next_cap=cache.scratch.len*2;}
        if cache.scratch.len!=0 {owned_u8.free_slice(cache.scratch);}
        cache.scratch=owned_u8.alloc_slice(next_cap);
    }
    if !squid_native::persist_read(shared,unit,kind,cache.scratch[0],size as u64) {
        return Error.invalid_artifact;
    }
    return decodePersistentProducer(destination,unit,cache.scratch[..size]);
}

fn readPersistentSummaries(reader:squid_project_packet::Reader&,bindings:i64)->const PersistentSummary[:] {
    let count=squid_project_packet::count(reader);
    if reader.failure!=Error.none || count==0 {return default<const PersistentSummary[:]>();}
    if count>=bindings {reader.failure=Error.invalid_artifact;return default<const PersistentSummary[:]>();}
    let summaries=persistent_summaries.alloc_slice(bindings);
    for &value in summaries {value=PersistentSummary{..};}
    var previous:u32=0;
    for index in count {
        var binding:u32=0;
        squid_project_packet::get(reader,binding);
        if reader.failure!=Error.none || binding<=previous || binding>=bindings {
            reader.failure=Error.invalid_artifact;
            break;
        }
        squid_project_packet::get(reader,summaries[binding]);
        if reader.failure!=Error.none || !summaries[binding].shareable {
            reader.failure=Error.invalid_artifact;
            break;
        }
        previous=binding;
    }
    if reader.failure==Error.none {return summaries;}
    persistent_summaries.free_slice(summaries);
    return default<const PersistentSummary[:]>();
}
// Both halves store one-based export positions. The reverse table preserves
// the first spelling of a target even across re-exports and associated calls.
fn indexValues(unit:u32,exports:const Export[:])->ValueCatalog {
    var count:i64=0;
    var direct=true;
    for item in exports {
        if item.kind!=squid_reuse_frozen_dependency::ExportKind.value {continue;}
        if item.target.unit!=unit || item.target.binding==0 {direct=false;}
        count+=1;
    }
    if count==0 {return ValueCatalog{..};}
    var size:i64=2;
    while size<count*2 {size*=2;}
    let slots=owned_u32.alloc_slice(size*2);
    for &slot in slots {slot=0;}
    let mask=size-1;
    for item,i in exports {
        if item.kind!=squid_reuse_frozen_dependency::ExportKind.value {continue;}
        var pos=(item.name as i64)&mask;
        while slots[pos]!=0 {
            // Let the normal import walk report duplicate names in order.
            if exports[slots[pos]-1].name==item.name {releaseOwned(slots);return ValueCatalog{..};}
            pos=(pos+1)&mask;
        }
        slots[pos]=(i+1) as u32;
        pos=(squid_reuse_principal_interface::hash(item.target)&(mask as u64)) as i64;
        while slots[size+pos]!=0 && exports[slots[size+pos]-1].target!=item.target {pos=(pos+1)&mask;}
        if slots[size+pos]==0 {slots[size+pos]=(i+1) as u32;}
    }
    return ValueCatalog{exports,slots,direct};
}
fn member(self_:ValueCatalog,name:u32)->ExternalTarget {
    let mask=self_.slots.len/2-1;
    var pos=(name as i64)&mask;
    while self_.slots[pos]!=0 {
        let item=self_.exports[self_.slots[pos]-1];
        if item.name==name {return item.target;}
        pos=(pos+1)&mask;
    }
    return ExternalTarget{0,0};
}
fn firstImport(namespaces:const NamespaceImport[:],target:ExternalTarget,before:i64)->squid_check_check::ImportedBinding,bool {
    if namespaces.len==0 {return default<squid_check_check::ImportedBinding>(),false;}
    let hash=squid_reuse_principal_interface::hash(target);
    for ns in namespaces {
        if ns.position>before {break;}
        let size=ns.values.slots.len/2;
        let mask=size-1;
        var pos=(hash&(mask as u64)) as i64;
        while ns.values.slots[size+pos]!=0 {
            let item=ns.values.exports[ns.values.slots[size+pos]-1];
            if item.target==target {
                if ns.name==0 {return squid_check_check::ImportedBinding{name:item.name,target:target,origin:0,..},true;}
                return squid_check_check::ImportedBinding{namespace_:ns.name,member:item.name,target:target,origin:ns.origin,..},true;
            }
            pos=(pos+1)&mask;
        }
    }
    return default<squid_check_check::ImportedBinding>(),false;
}

fn decodePersistentProducer(destination:PersistentProducer&,unit:u32,packet:const u8[:])->Error {
    var owner,error=squid_project_packet::initOwner();
    if error!=Error.none {return error;}
    var reader=squid_project_packet::Reader{packet,owner};
    var selected=PersistentProducer{owner:owner, ..};
    squid_project_packet::getPersistentInterface(reader,selected.interface);
    var exports:Export[:]=default<Export[:]>();
    squid_project_packet::get(reader,exports);
    selected.exports=exports;
    selected.summaries=readPersistentSummaries(reader,selected.interface.bindings.len);
    if reader.failure!=Error.none {
        let error=reader.failure;
        deinitPersistentProducer(selected);
        return error;
    }
    if reader.at!=packet.len || selected.interface.unit!=unit {
        deinitPersistentProducer(selected);
        return Error.invalid_artifact;
    }
    selected.values=indexValues(unit,exports);
    destination=selected;
    return Error.none;
}

fn populateSerialPreludeMethods(self_:Engine&) {
    if self_.prelude_methods_slot!=0 || !self_.compact_associated || self_.source.prelude_unit==0 || self_.source_validation {return;}
    let pu=self_.source.prelude_unit;
    if pu==1 && self_.prelude_producer_slot!=0 {
        let idx=serial_prelude_methods.alloc_index(squid_check_check::buildPreludeMethodsFrozen(serial_prelude_producers[self_.prelude_producer_slot-1].interface));
        self_.prelude_methods_slot=(idx+1) as u32;
        return;
    }
    let compiled .= self_.source.compiledModule(pu);
    if compiled {
        let idx=serial_prelude_methods.alloc_index(squid_check_check::buildPreludeMethodsFrozen(compiled.interface));
        self_.prelude_methods_slot=(idx+1) as u32;
        return;
    }
    let live .= self_.checkedModule(pu);
    if live && live.valid {
        let idx=serial_prelude_methods.alloc_index(squid_check_check::buildPreludeMethodsLive(live.checked));
        self_.prelude_methods_slot=(idx+1) as u32;
    }
}

fn readEmbeddedCorePrefix(out_debit:i64&,out_candidates:i64&)->bool,Error {
    let total_size=squid_native::worker_prelude_core_size();
    let hdr_len=squid_project_packet::execution_core_header_bytes;
    if total_size<hdr_len {return false,Error.none;}
    var raw:u8[>..]=[];
    raw.resize(total_size,0);
    if !squid_native::worker_prelude_core_copy(raw[0],total_size as u64) {return false,Error.none;}
    let prefix_len=squid_bytes::get_u32(raw[..],0) as i64;
    if prefix_len<=0 || hdr_len+prefix_len>total_size {return false,Error.invalid_artifact;}
    var owner,err=squid_project_packet::initOwner();
    if err!=Error.none {return false,err;}
    var reader=squid_project_packet::Reader{raw[hdr_len..hdr_len+prefix_len],owner};
    var id:u32=0;
    var core=default<squid_check_core::Module>();
    var bodies:i64=0;var schemes:i64=0;
    var norm=squid_work_counters::Normalization{};
    var work=squid_work_counters::Frontend{};
    var debit:i64=0;var candidates:i64=0;
    var check_cpu:u64=0;var freeze_cpu:u64=0;var lower_cpu:u64=0;var has_fork:u8=0;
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
    squid_project_packet::get(reader,has_fork);
    let ok=reader.failure==Error.none && reader.at==reader.bytes.len && id==1 && core.unit==1 && core.diagnostics.len==0 && debit>=0 && candidates>=0;
    owner.deinit();
    if !ok {return false,Error.invalid_artifact;}
    out_debit=debit;
    out_candidates=candidates;
    return true,Error.none;
}

fn embeddedPreludeDebit()->bool,u64,u64 {
    var debit:i64=0;
    var candidates:i64=0;
    let ok,err=readEmbeddedCorePrefix(debit,candidates);
    if err!=Error.none || !ok {return false,0,0;}
    return true,debit as u64,candidates as u64;
}

fn tryLoadEmbeddedPrelude(self_:Engine&)->bool,i64,i64,Error {
    if self_.source_validation || self_.source.input_mode!=squid_reuse_project::InputMode.project ||
       self_.source.compiledModule(1)!=null || self_.source.prelude_unit!=1 || self_.source.entry==1 ||
       !standardPrelude(self_.source) || squid_inference_limits::configured()<1000000 {
        return false,0,0,Error.none;
    }
    match self_.editor {none=>{},_=>{return false,0,0,Error.none;}}
    let count=squid_native::worker_prelude_names() as i64;
    if count<=1 || count>self_.source.symbols.entries.len {return false,0,0,Error.none;}
    var names_buf:u8[>..<]=[];
    preludeNames(self_.source,count,names_buf);
    if !squid_native::worker_prelude_matches(names_buf[0],names_buf.len as u64) {return false,0,0,Error.none;}
    let iface_size=squid_native::worker_prelude_interface_size();
    if iface_size<=0 || iface_size>squid_project_packet::limit {return false,0,0,Error.none;}
    var debit:i64=0;var candidates:i64=0;
    let ok_core,cerr=readEmbeddedCorePrefix(debit,candidates);
    if cerr!=Error.none || !ok_core {return false,0,0,cerr;}
    if debit>self_.resolution_remaining || candidates>self_.associated_remaining {return false,0,0,Error.none;}
    var iface_bytes:u8[>..]=[];
    iface_bytes.resize(iface_size,0);
    if !squid_native::worker_prelude_interface_copy(iface_bytes[0],iface_size as u64) {return false,0,0,Error.none;}
    let pslot=serial_prelude_producers.alloc_index(PersistentProducer{..});
    let derr=decodePersistentProducer(serial_prelude_producers[pslot],1,iface_bytes[..]);
    if derr!=Error.none {serial_prelude_producers.free(pslot);return false,0,0,derr;}
    self_.prelude_producer_slot=(pslot+1) as u32;
    self_.populateSerialPreludeMethods();
    return true,debit,candidates,Error.none;
}

fn decodeEmbeddedPreludeCore(owner:squid_project_packet::Owner,out_core:squid_check_core::Module&,out_has_fork:u8&)->Error {
    let total_size=squid_native::worker_prelude_core_size();
    let hdr_len=squid_project_packet::execution_core_header_bytes;
    if total_size<hdr_len {return Error.invalid_artifact;}
    var raw:u8[>..]=[];
    raw.resize(total_size,0);
    if !squid_native::worker_prelude_core_copy(raw[0],total_size as u64) {return Error.invalid_artifact;}
    let prefix_len=squid_bytes::get_u32(raw[..],0) as i64;
    var lens:i64[15]=[0;15];
    var table_total:i64=0;
    for i in 0..15 {
        let l=squid_bytes::get_u32(raw[..],4+i*4) as i64;
        lens[i]=l;
        table_total+=l;
    }
    if prefix_len<=0 || prefix_len>squid_project_packet::limit || hdr_len+prefix_len+table_total!=total_size {return Error.invalid_artifact;}
    var reader=squid_project_packet::Reader{raw[hdr_len..hdr_len+prefix_len],owner};
    var id:u32=0;
    var core=default<squid_check_core::Module>();
    var bodies:i64=0;var schemes:i64=0;
    var norm=squid_work_counters::Normalization{};
    var work=squid_work_counters::Frontend{};
    var debit:i64=0;var candidates:i64=0;
    var check_cpu:u64=0;var freeze_cpu:u64=0;var lower_cpu:u64=0;var has_fork:u8=0;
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
    squid_project_packet::get(reader,has_fork);
    if reader.failure!=Error.none || reader.at!=reader.bytes.len || id!=1 || core.unit!=1 || core.diagnostics.len!=0 {return Error.invalid_artifact;}
    var at:i64=hdr_len+prefix_len;
    let terr=squid_project_packet::getExecutionCoreTablesFromBytes(raw[..],at,total_size,lens[..],owner,core);
    if terr!=Error.none {return terr;}
    out_core=core;
    out_has_fork=has_fork;
    return Error.none;
}

fn cpuMicros(start:u64)->u64 {
    let end=squid_native::thread_cpu_ns();
    if end<start {return 0;}
    return (end-start)/1000;
}

fn selectUnitNames(self_:Engine&,unit:u32) {
    let source .= self_.source;
    var end:i64=0x7fffffffffffffff;
    if unit!=source.entry && squid_reuse_project::entryPacket(source).len!=0 {
        end=source.unit(unit).visible_names;
        if end==0 {end=source.unit(source.entry).parse_start;}
        if source.compiled_modules.len!=0 && self_.seed_symbols>end {end=self_.seed_symbols;}
    }
    source.symbols.restrictView(end);
}
fn persistentUnit(self_:Engine&,unit:u32,shared:u64,packet:u8[>..<]&,need_interface:bool=true)->Error {
    self_.selectUnitNames(unit);
    let cache:PersistentCache& =self_.persistentCache();
    if unit==0 || unit>cache.producers.len || self_.diagnostics.items.len!=0 {
        return Error.invalid_artifact;
    }
    var materialized_here=false;
    if self_.source.isDeferred(unit) {
        let merr=self_.source.materializeUnit(unit);
        if merr!=Error.none {return merr;}
        materialized_here=true;
    }
    let result=runPersistentUnitBody(self_,unit,shared,packet,need_interface);
    if materialized_here {self_.source.releaseMaterializedUnit(unit);}
    return result;
}
fn runPersistentUnitBody(self_:Engine&,unit:u32,shared:u64,packet:u8[>..<]&,need_interface:bool)->Error {
    let cache:PersistentCache& =self_.persistentCache();
    if cache.last_unit!=0 {
        let prev_slots=moduleSlots(self_.result);
        let prev=(cache.last_unit-1) as i64;
        if prev<prev_slots.len && prev_slots[prev].present {
            prev_slots[prev].value.deinit();
            prev_slots[prev]=squid_support::none<Module>();
        }
        releaseRetiredBatches(cache);
        cache.last_unit=0;
    }
    if squid_check_check::hasNumericFailure(self_.source.unit(unit).tree) {
        return Error.invalid_artifact;
    }
    if cache.error!=Error.none {return cache.error;}
    if cache.shared!=0 && cache.shared!=shared {return Error.invalid_artifact;}
    cache.shared=shared;
    cache.current=unit;
    // A prepared producer uses exactly the same queue and retained packets
    // as a checked one. Smaller inference limits require the live checker.
    if unit==1 && unit!=self_.source.entry && standardPrelude(self_.source) &&
       squid_inference_limits::configured()>=1000000 {
        let count=squid_native::worker_prelude_names() as i64;
        if count>1 && count<=min(self_.source.symbols.entries.len,self_.source.symbols.visible) {
            packet.clear();
            preludeNames(self_.source,count,packet);
            if squid_native::worker_prelude_matches(packet[0],packet.len as u64) {
                if !squid_native::publish_worker_prelude(shared) {return Error.invalid_artifact;}
                return Error.none;
            }
        }
    }
    // Each ready unit gets the normal project bounds. The parent charges the
    // actual debits in source order before it can use any results.
    let resolution=self_.resolution_remaining;
    let associated=self_.associated_remaining;
    self_.source.symbols.missing_name=false;
    var work=squid_work_counters::Frontend{..};
    let capture=squid_phase_profile::captureChecking(work);
    let check_cpu=squid_native::thread_cpu_ns();
    let error=self_.checkModule(unit);
    let check_elapsed=cpuMicros(check_cpu);
    capture.restore(work);
    work.parallel_jobs+=1;
    work.parallel_declaration_reads=cache.declaration_reads;
    work.parallel_declaration_waits=cache.declaration_waits;
    cache.declaration_reads=0;
    cache.declaration_waits=0;
    if cache.error!=Error.none {return cache.error;}
    if error!=Error.none {return error;}
    if self_.source.symbols.missing_name || self_.diagnostics.items.len!=0 {return Error.invalid_artifact;}
    let resolution_used=resolution-self_.resolution_remaining;
    let associated_used=associated-self_.associated_remaining;
    self_.resolution_remaining=resolution;
    self_.associated_remaining=associated;
    let slots=moduleSlots(self_.result);
    if !slots[unit-1].present || !slots[unit-1].value.valid {return Error.invalid_artifact;}
    let error=publishPersistentUnit(self_.source,slots[unit-1].value,unit,shared,work,resolution_used,associated_used,check_elapsed,packet,need_interface);
    cache.last_unit=unit;
    if self_.source.symbols.outsideView() {return Error.invalid_artifact;}
    return error;
}

// A zero queue handle returns the Core packet to the compiler bootstrap.
// It stores the separately encoded interface alongside this packet.
fn publishPersistentUnit(source:Project&,module:const Module&,unit:u32,shared:u64,work:squid_work_counters::Frontend,resolution_used:i64,associated_used:i64,check_cpu_us:u64,packet:u8[>..<]&,need_interface:bool=true)->Error {
    let current=source.unit(unit);
    var freeze_elapsed:u64=0;
    if shared!=0 && (need_interface || squid_native::persist_consumers(shared,unit)!=0) {
        let freeze_cpu=squid_native::thread_cpu_ns();
        let error=publishPersistentInterface(current.tree,module,unit,shared,packet);
        freeze_elapsed=cpuMicros(freeze_cpu);
        if error!=Error.none {return error;}
    }
    let lower_cpu=squid_native::thread_cpu_ns();
    var core,error=squid_check_core_builder::lowerWithOrigins(current.tree,source.symbols,module.checked,moduleOrigins(source),true);
    var lower_elapsed=cpuMicros(lower_cpu);
    if error!=Error.none {return error;}
    if source.symbols.missing_name || core.value.diagnostics.len!=0 {
        core.deinit();
        return Error.invalid_artifact;
    }
    core.value.unit=unit;
    var bodies=module.checked.body_elaborations;
    var schemes=module.checked.imported_schemes;
    var normalization=module.checked.types.normalization;
    if work.verified_preludes!=0 {
        // Preserve the actual budget debits. Build-time work and process
        // identities do not belong to the consumer's profile.
        bodies=0;
        schemes=0;
        normalization=squid_work_counters::Normalization{};
        lower_elapsed=0;
        core.value.body_lowerings=0;
        core.value.owner_id=0;
        core.value.types.owner_id=0;
    }
    var has_fork_byte:u8=1;
    for node in core.value.nodes {
        if node.tag==squid_check_core::Tag.fork_ {has_fork_byte=2;break;}
    }
    packet.clear();
    var hdr:u8[64]=[0;64];
    packet.append(hdr);
    var writer=squid_project_packet::Writer{packet};
    squid_project_packet::put(writer,unit);
    squid_project_packet::putExecutionCoreHeader(writer,core.value);
    squid_project_packet::put(writer,bodies);
    squid_project_packet::put(writer,schemes);
    squid_project_packet::put(writer,normalization);
    squid_project_packet::put(writer,work);
    squid_project_packet::put(writer,resolution_used);
    squid_project_packet::put(writer,associated_used);
    squid_project_packet::put(writer,check_cpu_us);
    squid_project_packet::put(writer,freeze_elapsed);
    squid_project_packet::put(writer,lower_elapsed);
    squid_project_packet::put(writer,has_fork_byte);
    squid_project_packet::putExecutionCoreTables(writer,core.value);
    if writer.failure!=Error.none {core.deinit();return writer.failure;}
    if source.symbols.outsideView() {core.deinit();return Error.invalid_artifact;}
    if shared!=0 && !squid_native::persist_publish(shared,unit,2,packet[0],packet.len as u64) {core.deinit();return Error.invalid_artifact;}
    core.deinit();
    return Error.none;
}

fn publishPersistentInterface(tree:const squid_parse_ast::Tree&,module:const Module&,unit:u32,shared:u64,packet:u8[>..<]&)->Error {
    packet.clear();
    let error=encodePersistentInterface(tree,module.checked,module.exports,packet);
    if error!=Error.none {return error;}
    if !squid_native::persist_publish(shared,unit,1,packet[0],packet.len as u64) {return Error.invalid_artifact;}
    return Error.none;
}

fn wanted(self_:DeclarationBatch&,unit:u32)->u32 {
    return squid_native::persist_wanted_binding(self_.shared,unit);
}
fn shouldEarly(self_:DeclarationBatch&,unit:u32)->bool {
    return squid_native::persist_should_early(self_.shared,unit);
}
fn publish(self_:DeclarationBatch&,tree:const squid_parse_ast::Tree&,checked:Checked)->Error {
    if self_.sent_count>=8 {return Error.none;}
    let exports=exportedDeclarations(checked.unit,squid_check_check::declarationCatalog(checked),checked.bindings,self_.forwarded);
    var packet:u8[>..<]=[];
    let error=encodePersistentInterface(tree,checked,exports,packet,self_.ready[..]);
    releaseOwned(exports);
    if error!=Error.none {return Error.none;}
    if !squid_native::persist_publish(self_.shared,checked.unit,3,packet[0],packet.len as u64) {return Error.invalid_artifact;}
    let idx=self_.sent_count as i64;
    let off=self_.saved_ready.len;
    self_.saved_ready.append(self_.ready[..]);
    self_.batch_nominals[idx]=checked.nominals.len;
    self_.batch_constructors[idx]=checked.constructors.len;
    self_.batch_ready_offs[idx]=off;
    self_.batch_ready_lens[idx]=self_.ready.len;
    self_.sent=true;
    self_.sent_count+=1;
    self_.nominals=checked.nominals.len;
    self_.constructors=checked.constructors.len;
    return Error.none;
}
// Re-project every offered group after defaulting, ownership and effect solving.
// Any difference invalidates the parallel attempt before the parent accepts
// Core. The ordered checker then owns diagnostics and all budget decisions.
fn confirm(self_:DeclarationBatch&,prelude:u32,tree:const squid_parse_ast::Tree&,checked:const Checked&,exports:const Export[:])->bool {
    var packet:u8[>..<]=[];
    var original:u8[>..]=[];
    for s in 0..(self_.sent_count as i64) {
        let nom_len=self_.batch_nominals[s];
        let ctor_len=self_.batch_constructors[s];
        if nom_len>checked.nominals.len || ctor_len>checked.constructors.len {return false;}
        // Importing a body can append payload types. Only discard entries
        // that sparse consumers also skip and fetch from their defining unit.
        for item in checked.nominals[nom_len..] {
            if item.identity.unit==0 || item.identity.unit==prelude || item.identity.unit==checked.unit || item.is_opaque || !item.closed_storage || item.alias!=0 {
                return false;
            }
        }
        for item in checked.constructors[ctor_len..] {
            if item.nominal<nom_len || item.nominal>=checked.nominals.len {return false;}
        }
        var view=checked;
        view.nominals=checked.nominals[..nom_len];
        view.constructors=checked.constructors[..ctor_len];
        let off=self_.batch_ready_offs[s];
        let rlen=self_.batch_ready_lens[s];
        packet.clear();
        let error=encodePersistentInterface(tree,view,exports,packet,self_.saved_ready[off..off+rlen]);
        if error!=Error.none {return false;}
        if original.len<packet.len {original.resize(packet.len,0);}
        let seq=(s+1) as u32;
        if !squid_native::persist_read_batch(self_.shared,checked.unit,seq,original[0],packet.len as u64) ||
           original[..packet.len]!=packet[..] {
            return false;
        }
    }
    return true;
}
fn encodePersistentInterface(tree:const squid_parse_ast::Tree&,checked:const Checked&,exports:const Export[:],packet:u8[>..<]&,ready:const u8[:]=default<const u8[:]>(),omitted:const u32[:]=default<const u32[:]>())->Error {
    var summaries:squid_reuse_dependency_snapshot::ProjectedSchemeSummary[>..]=[];
    var frozen,error=squid_reuse_dependency_snapshot::freezePersistent(tree,checked,summaries,ready,omitted);
    if error!=Error.none {return error;}
    var writer=squid_project_packet::Writer{packet};
    squid_project_packet::putPersistentInterface(writer,frozen.value);
    squid_project_packet::put(writer,exports);
    squid_project_packet::count(writer,summaries.len);
    for entry in summaries {
        squid_project_packet::put(writer,entry.binding);
        squid_project_packet::put(writer,entry.summary);
    }
    squid_reuse_dependency_snapshot::deinit(frozen);
    return writer.failure;
}
