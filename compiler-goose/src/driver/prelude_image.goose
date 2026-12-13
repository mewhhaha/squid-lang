// The compiler build creates this image with the same executable that reads
// it. Flat tables are embedded 8-byte aligned in .rodata and viewed directly
// via the C host entry without copying or per-table pool allocation.
namespace squid_prelude_image;
namespace effects = squid_check_effects;
namespace project = squid_reuse_project;
import source_identity;
import reuse.project;
import reuse.project_check;
import reuse.persistent_names;
import reuse.persistent_unit;
import work_counters;
import reuse.dependency_snapshot;
import reuse.frozen_dependency;
import reuse.principal_interface;
import check.core;
import check.core_builder;
import check.effects;
import check.frozen_types;
import check.parameter_patterns;
import check.types;
import parse.ast;
import support.bytes;
import support.option;
import support.io;
import support.error;
import support.native;
type Error=squid_error::Error;
type Module=squid_reuse_frozen_dependency::Module;
type Symbol=squid_reuse_frozen_dependency::Symbol;
type Frozen=squid_reuse_frozen_dependency::FrozenDependency;
let ok=Error.none;
let magic:const u8[:]="SQPRL2\0\0";
let table_count:i64=78;
let dir_offset:i64=104;
let header_end:i64=dir_offset+table_count*24;

fn fieldCount<T>()->i64 {
    var count:i64=0;
    const for <N,A> in fields<T> {count+=1;}
    return count;
}
fn elemSize<T>(witness:T)->u64 {
    var sample:T[1]=[witness];
    return bytes_of(sample[..]).len as u64;
}
fn putU32At(out:u8[:]&,at:i64,v:u32) {
    out[at]=v as! u8;
    out[at+1]=(v>>8) as! u8;
    out[at+2]=(v>>16) as! u8;
    out[at+3]=(v>>24) as! u8;
}
fn putU64At(out:u8[:]&,at:i64,v:u64) {
    out[at]=v as! u8;
    out[at+1]=(v>>8) as! u8;
    out[at+2]=(v>>16) as! u8;
    out[at+3]=(v>>24) as! u8;
    out[at+4]=(v>>32) as! u8;
    out[at+5]=(v>>40) as! u8;
    out[at+6]=(v>>48) as! u8;
    out[at+7]=(v>>56) as! u8;
}
fn appendTable<T>(packet:u8[>..<]&,index:i64&,values:const T[:]) {
    assert(index>=0 && index<table_count);
    let elem_size=elemSize(default<T>());
    var off:u64=0;
    if values.len!=0 {
        while (packet.len&7)!=0 {packet.push(0);}
        off=packet.len as u64;
        let raw=bytes_of(values);
        assert(raw.len==values.len*(elem_size as i64));
        packet.append(raw);
    }
    let entry=dir_offset+index*24;
    var slice=packet[..];
    putU64At(slice,entry,off);
    putU64At(slice,entry+8,values.len as u64);
    putU64At(slice,entry+16,elem_size);
    index+=1;
}
fn appendRows(packet:u8[>..<]&,index:i64&,values:const effects::Row[:]) {
    var clean:effects::Row[>..]=[];
    clean.resize(values.len,effects::Row{..});
    for row,idx in values {
        clean[idx].labels=row.labels;
        clean[idx].cursor=row.cursor;
        match row.tail {
            closed=>{clean[idx].tail=effects::Tail.closed;},
            variable v=>{clean[idx].tail=effects::Tail.variable{value:v.value};},
            parameter p=>{clean[idx].tail=effects::Tail.parameter{value:p.value};},
            formal f=>{clean[idx].tail=effects::Tail.formal{value:f.value};},
        }
    }
    appendTable(packet,index,clean[..]);
}
fn checkTable<T>(raw:const u8[:],index:i64&,values:const T[:])->bool {
    let entry=dir_offset+index*24;
    index+=1;
    let count=squid_bytes::get_u64(raw,entry+8);
    let wire_size=squid_bytes::get_u64(raw,entry+16);
    return count==(values.len as u64) && wire_size==elemSize(default<T>());
}

fn prepare(path:const u8[:],output:const u8[:],worker:const u8[:])->bool,Error {
    let options=project::Options{prelude_path:squid_support::some(path),..};
    var source,error=project::load(path,options);
    if error!=ok {return false,error;}
    let accepted,failure=prepareLoaded(source,output,worker);
    source.deinit();
    return accepted,failure;
}
fn prepareLoaded(source:project::Project&,output:const u8[:],worker:const u8[:])->bool,Error {
    assert(fieldCount<squid_reuse_principal_interface::Interface>()==17);
    assert(fieldCount<squid_check_frozen_types::Graph>()==6);
    assert(fieldCount<squid_check_frozen_types::PatternGraph>()==2);
    assert(fieldCount<squid_check_core::Module>()==53);
    assert(fieldCount<squid_check_core::Types>()==5);
    assert(fieldCount<squid_check_core::EffectRows>()==3);
    if source.diagnostics.len!=0 || source.units.len!=1 || source.prelude_unit!=1 {return false,ok;}
    // Check as a library, including the prohibition on entry-only exports.
    source.entry=0;
    let seed=squid_reuse_project_check::seedPreludeNames(source);
    if seed!=ok {return false,seed;}
    var debit:squid_reuse_project_check::ModuleDebit[1]=[squid_reuse_project_check::ModuleDebit{}];
    var checked,error=squid_reuse_project_check::checkProjectToFirstDiagnosticTracked(source,debit[..]);
    if error!=ok {return false,error;}
    if checked.diagnostics.len!=0 {checked.deinit();return false,ok;}
    let module=checked.module(1);
    let tree=source.unit(1).tree;
    let prepared=writeWorkerPrelude(source,module,debit[0],worker);
    if prepared!=ok {checked.deinit();return false,prepared;}
    var iface,error=squid_reuse_dependency_snapshot::freeze(tree,module.checked);
    if error!=ok {checked.deinit();return false,error;}
    var core,error=squid_check_core_builder::lowerWithOrigins(tree,source.symbols,module.checked,squid_reuse_project_check::moduleOrigins(source));
    if error!=ok {iface.deinit();checked.deinit();return false,error;}
    core.value.unit=1;
    core.value.owner_id=0;
    core.value.types.owner_id=0;
    var packet:u8[>..<]=[];
    packet.resize(header_end,0);
    var hdr=packet[..];
    hdr[..8].move_from(magic);
    hdr[8..40].move_from(squid_source_identity::digest[..]);
    putU64At(hdr,40,table_count as u64);
    putU64At(hdr,48,debit[0].resolution as! u64);
    putU64At(hdr,56,debit[0].associated as! u64);
    putU32At(hdr,64,source.unit(1).filename);
    putU32At(hdr,68,iface.value.unit);
    putU32At(hdr,72,iface.value.graph.row_variable_count);
    putU32At(hdr,76,core.value.unit);
    putU32At(hdr,80,core.value.types.effects.variable_count);
    putU32At(hdr,84,0);
    putU64At(hdr,88,core.value.body_lowerings as! u64);
    putU64At(hdr,96,0);
    var lengths:u32[>..]=[];
    var text:u8[>..]=[];
    for id in source.symbols.entries.len {
        let spelling=source.symbols.get(id as u32);
        if id==source.unit(1).filename {lengths.push(0);continue;}
        lengths.push(spelling.len as u32);
        text.append(spelling);
    }
    var exports:squid_reuse_frozen_dependency::Export[>..]=[];
    for e in module.exports {exports.push(squid_reuse_frozen_dependency::Export{e.name,e.target,e.kind,e.catalog});}
    var ti:i64=0;
    appendTable(packet,ti,lengths[..]);
    appendTable(packet,ti,text[..]);
    appendTable(packet,ti,exports[..]);
    let iv=iface.value;
    appendTable(packet,ti,iv.graph.nodes);
    appendTable(packet,ti,iv.graph.extra);
    appendRows(packet,ti,iv.graph.rows);
    appendTable(packet,ti,iv.graph.labels);
    appendTable(packet,ti,iv.graph.operations);
    appendTable(packet,ti,iv.patterns.nodes);
    appendTable(packet,ti,iv.patterns.extra);
    appendTable(packet,ti,iv.bindings);
    appendTable(packet,ti,iv.obligations);
    appendTable(packet,ti,iv.nominals);
    appendTable(packet,ti,iv.constructors);
    appendTable(packet,ti,iv.effect_families);
    appendTable(packet,ti,iv.effect_templates);
    appendTable(packet,ti,iv.associated);
    appendTable(packet,ti,iv.contracts);
    appendTable(packet,ti,iv.contract_predicates);
    appendTable(packet,ti,iv.contract_members);
    appendTable(packet,ti,iv.implementations);
    appendTable(packet,ti,iv.implementation_predicates);
    appendTable(packet,ti,iv.implementation_members);
    appendTable(packet,ti,iv.member_templates);
    let cv=core.value;
    appendTable(packet,ti,cv.types.nodes);
    appendTable(packet,ti,cv.types.extra);
    appendRows(packet,ti,cv.types.effects.rows);
    appendTable(packet,ti,cv.types.effects.labels);
    appendTable(packet,ti,cv.types.operations);
    appendTable(packet,ti,cv.field_names);
    appendTable(packet,ti,cv.runtime_names);
    appendTable(packet,ti,cv.source_names);
    appendTable(packet,ti,cv.declaration_dependencies);
    appendTable(packet,ti,cv.dependency_references);
    appendTable(packet,ti,cv.dependency_members);
    appendTable(packet,ti,cv.erased_declaration_references);
    appendTable(packet,ti,cv.tag_calls);
    appendTable(packet,ti,cv.nodes);
    appendTable(packet,ti,cv.spans);
    appendTable(packet,ti,cv.extra);
    appendTable(packet,ti,cv.bindings);
    appendTable(packet,ti,cv.bodies);
    appendTable(packet,ti,cv.parameters);
    appendTable(packet,ti,cv.references);
    appendTable(packet,ti,cv.calls);
    appendTable(packet,ti,cv.merges);
    appendTable(packet,ti,cv.merge_ranges);
    appendTable(packet,ti,cv.names);
    appendTable(packet,ti,cv.obligations);
    appendTable(packet,ti,cv.nominals);
    appendTable(packet,ti,cv.operation_names);
    appendTable(packet,ti,cv.constructors);
    appendTable(packet,ti,cv.projections);
    appendTable(packet,ti,cv.projection_variants);
    appendTable(packet,ti,cv.patterns);
    appendTable(packet,ti,cv.pattern_rows);
    appendTable(packet,ti,cv.match_arms);
    appendTable(packet,ti,cv.matches);
    appendTable(packet,ti,cv.updates);
    appendTable(packet,ti,cv.update_steps);
    appendTable(packet,ti,cv.closures);
    appendTable(packet,ti,cv.associated);
    appendTable(packet,ti,cv.contracts);
    appendTable(packet,ti,cv.contract_members);
    appendTable(packet,ti,cv.implementations);
    appendTable(packet,ti,cv.implementation_members);
    appendTable(packet,ti,cv.member_templates);
    appendTable(packet,ti,cv.primitives);
    appendTable(packet,ti,cv.loops);
    appendTable(packet,ti,cv.loop_carries);
    appendTable(packet,ti,cv.operation_values);
    appendTable(packet,ti,cv.handle_effects);
    appendTable(packet,ti,cv.dispatch_signatures);
    appendTable(packet,ti,cv.type_tags);
    appendTable(packet,ti,cv.sparks);
    appendTable(packet,ti,cv.kernels);
    appendTable(packet,ti,cv.processes);
    appendTable(packet,ti,cv.diagnostics);
    assert(ti==table_count);
    let failure=squid_io::write_file(output,packet[..]);
    core.deinit();iface.deinit();checked.deinit();
    return failure==ok,failure;
}

fn writeWorkerPrelude(source:project::Project&,module:const squid_reuse_project_check::Module&,
                      debit:squid_reuse_project_check::ModuleDebit,path:const u8[:])->Error {
    var packet:u8[>..<]=[];
    packet.resize(24,0);
    let count=source.symbols.entries.len;
    squid_reuse_project_check::preludeNames(source,count,packet);
    let names_end=packet.len;
    var payload:u8[>..<]=[];
    let error=squid_reuse_project_check::encodePersistentInterface(source.unit(1).tree,module.checked,module.exports,payload);
    if error!=ok {return error;}
    packet.append(payload[..]);
    let interface_end=packet.len;
    let work=squid_work_counters::Frontend{verified_preludes:1,parallel_jobs:1,..};
    let failure=squid_reuse_project_check::publishPersistentUnit(source,module,1,0,work,debit.resolution,debit.associated,0,payload);
    if failure!=ok {return failure;}
    packet.append(payload[..]);
    var header=packet[..24];
    putU64At(header,0,count as u64);
    putU64At(header,8,names_end as u64);
    putU64At(header,16,interface_end as u64);
    return squid_io::write_file(path,packet[..]);
}

fn verifySeed(raw:const u8[:],lengths:const u32[:],text:const u8[:],m:const Module&)->bool {
    if raw.len<header_end {return false;}
    if raw[..8]!=magic || raw[8..40]!=squid_source_identity::digest[..] {return false;}
    if squid_bytes::get_u64(raw,40)!=(table_count as u64) {return false;}
    var ti:i64=0;
    if !checkTable(raw,ti,lengths) {return false;}
    if !checkTable(raw,ti,text) {return false;}
    if !checkTable(raw,ti,m.exports) {return false;}
    let iv=m.interface;
    if !checkTable(raw,ti,iv.graph.nodes) {return false;}
    if !checkTable(raw,ti,iv.graph.extra) {return false;}
    if !checkTable(raw,ti,iv.graph.rows) {return false;}
    if !checkTable(raw,ti,iv.graph.labels) {return false;}
    if !checkTable(raw,ti,iv.graph.operations) {return false;}
    if !checkTable(raw,ti,iv.patterns.nodes) {return false;}
    if !checkTable(raw,ti,iv.patterns.extra) {return false;}
    if !checkTable(raw,ti,iv.bindings) {return false;}
    if !checkTable(raw,ti,iv.obligations) {return false;}
    if !checkTable(raw,ti,iv.nominals) {return false;}
    if !checkTable(raw,ti,iv.constructors) {return false;}
    if !checkTable(raw,ti,iv.effect_families) {return false;}
    if !checkTable(raw,ti,iv.effect_templates) {return false;}
    if !checkTable(raw,ti,iv.associated) {return false;}
    if !checkTable(raw,ti,iv.contracts) {return false;}
    if !checkTable(raw,ti,iv.contract_predicates) {return false;}
    if !checkTable(raw,ti,iv.contract_members) {return false;}
    if !checkTable(raw,ti,iv.implementations) {return false;}
    if !checkTable(raw,ti,iv.implementation_predicates) {return false;}
    if !checkTable(raw,ti,iv.implementation_members) {return false;}
    if !checkTable(raw,ti,iv.member_templates) {return false;}
    let cv=m.core;
    if !checkTable(raw,ti,cv.types.nodes) {return false;}
    if !checkTable(raw,ti,cv.types.extra) {return false;}
    if !checkTable(raw,ti,cv.types.effects.rows) {return false;}
    if !checkTable(raw,ti,cv.types.effects.labels) {return false;}
    if !checkTable(raw,ti,cv.types.operations) {return false;}
    if !checkTable(raw,ti,cv.field_names) {return false;}
    if !checkTable(raw,ti,cv.runtime_names) {return false;}
    if !checkTable(raw,ti,cv.source_names) {return false;}
    if !checkTable(raw,ti,cv.declaration_dependencies) {return false;}
    if !checkTable(raw,ti,cv.dependency_references) {return false;}
    if !checkTable(raw,ti,cv.dependency_members) {return false;}
    if !checkTable(raw,ti,cv.erased_declaration_references) {return false;}
    if !checkTable(raw,ti,cv.tag_calls) {return false;}
    if !checkTable(raw,ti,cv.nodes) {return false;}
    if !checkTable(raw,ti,cv.spans) {return false;}
    if !checkTable(raw,ti,cv.extra) {return false;}
    if !checkTable(raw,ti,cv.bindings) {return false;}
    if !checkTable(raw,ti,cv.bodies) {return false;}
    if !checkTable(raw,ti,cv.parameters) {return false;}
    if !checkTable(raw,ti,cv.references) {return false;}
    if !checkTable(raw,ti,cv.calls) {return false;}
    if !checkTable(raw,ti,cv.merges) {return false;}
    if !checkTable(raw,ti,cv.merge_ranges) {return false;}
    if !checkTable(raw,ti,cv.names) {return false;}
    if !checkTable(raw,ti,cv.obligations) {return false;}
    if !checkTable(raw,ti,cv.nominals) {return false;}
    if !checkTable(raw,ti,cv.operation_names) {return false;}
    if !checkTable(raw,ti,cv.constructors) {return false;}
    if !checkTable(raw,ti,cv.projections) {return false;}
    if !checkTable(raw,ti,cv.projection_variants) {return false;}
    if !checkTable(raw,ti,cv.patterns) {return false;}
    if !checkTable(raw,ti,cv.pattern_rows) {return false;}
    if !checkTable(raw,ti,cv.match_arms) {return false;}
    if !checkTable(raw,ti,cv.matches) {return false;}
    if !checkTable(raw,ti,cv.updates) {return false;}
    if !checkTable(raw,ti,cv.update_steps) {return false;}
    if !checkTable(raw,ti,cv.closures) {return false;}
    if !checkTable(raw,ti,cv.associated) {return false;}
    if !checkTable(raw,ti,cv.contracts) {return false;}
    if !checkTable(raw,ti,cv.contract_members) {return false;}
    if !checkTable(raw,ti,cv.implementations) {return false;}
    if !checkTable(raw,ti,cv.implementation_members) {return false;}
    if !checkTable(raw,ti,cv.member_templates) {return false;}
    if !checkTable(raw,ti,cv.primitives) {return false;}
    if !checkTable(raw,ti,cv.loops) {return false;}
    if !checkTable(raw,ti,cv.loop_carries) {return false;}
    if !checkTable(raw,ti,cv.operation_values) {return false;}
    if !checkTable(raw,ti,cv.handle_effects) {return false;}
    if !checkTable(raw,ti,cv.dispatch_signatures) {return false;}
    if !checkTable(raw,ti,cv.type_tags) {return false;}
    if !checkTable(raw,ti,cv.sparks) {return false;}
    if !checkTable(raw,ti,cv.kernels) {return false;}
    if !checkTable(raw,ti,cv.processes) {return false;}
    if !checkTable(raw,ti,cv.diagnostics) {return false;}
    return ti==table_count;
}

// Modifications to the shipped source, custom preludes and projects with
// imports take the ordinary loader. Only an exact source match admits a seed.
fn loadEntry(entry:const u8[:],options:project::Options,
             raw:const u8[:],lengths:const u32[:],text:u8[:],template_module:const Module?,
             seed_path:u8[>..]&,seed_symbols:Symbol[>..]&,seed_modules:Module[:],
             resolution:i64&,associated:i64&,loaded:project::Project&)->bool,Error {
    let size=squid_native::prelude_image_size();
    let template .= template_module;
    if size==0 || raw.len!=size || !template || seed_modules.len!=1 {return false,ok;}
    var inputs=project::FileInputs{};
    var canonical_buf:u8[>..<]=[];
    if inputs.canonical(options.prelude_path.value,canonical_buf)!=ok || canonical_buf.len==0 {return false,ok;}
    var source_bytes:u32=0;
    if !squid_native::standard_prelude_file(canonical_buf[0],canonical_buf.len as u64,options.max_source_bytes as u64,source_bytes) {
        return false,ok;
    }
    if !verifySeed(raw,lengths,text,template) {return false,Error.invalid_artifact;}
    let res=squid_bytes::get_u64(raw,48) as! i64;
    let assoc=squid_bytes::get_u64(raw,56) as! i64;
    let path_id=squid_bytes::get_u32(raw,64);
    if path_id>=lengths.len {return false,Error.invalid_artifact;}
    seed_path.append(canonical_buf[..]);
    var offset:i64=0;
    for length,id in lengths {
        if length>text.len-offset {return false,Error.invalid_artifact;}
        let piece=if id==path_id {seed_path[..]}else {text[offset..offset+length]};
        seed_symbols.push(Symbol{text:piece});
        offset+=length;
    }
    if offset!=text.len {return false,Error.invalid_artifact;}
    seed_modules[0]=template;
    let module .= seed_modules[0];
    module.identity.prelude=true;
    module.identity.source_bytes=source_bytes;
    module.identity.normalized_path=seed_path[..];
    module.interface.unit=squid_bytes::get_u32(raw,68);
    module.interface.graph.row_variable_count=squid_bytes::get_u32(raw,72);
    module.core.unit=squid_bytes::get_u32(raw,76);
    module.core.types.effects.variable_count=squid_bytes::get_u32(raw,80);
    module.core.body_lowerings=squid_bytes::get_u64(raw,88) as! i64;
    module.core.owner_id=squid_native::fresh_owner_id();
    module.core.types.owner_id=squid_native::fresh_owner_id();
    let seed_value=Frozen{symbols:seed_symbols[..],modules:seed_modules};
    let project,failure=project::loadCompiledReadOnly(entry,options,seed_value,inputs,true);
    if failure!=ok {return false,ok;}
    resolution=res;
    associated=assoc;
    loaded=project;
    return true,ok;
}
