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
// Writing and verifying must traverse the same tables in exactly the same order.
// A nonempty input image selects verification. Only the writer touches packet.
struct Tables {
    image:const u8[:],
    index:i64=0,
    valid:bool=true,
}
fn table<T>(self_:Tables&,packet:u8[>..<]&,values:const T[:]) {
    var sample:T[1]=[default<T>()];
    self_.visit(packet,bytes_of(values),values.len,bytes_of(sample[..]).len);
}
fn visit(self_:Tables&,packet:u8[>..<]&,raw:const u8[:],count:i64,stride:i64) {
    assert(self_.index>=0 && self_.index<table_count);
    let entry=dir_offset+self_.index*24;
    self_.index++;
    if self_.image.len!=0 {
        if squid_bytes::get_u64(self_.image,entry+8)!=(count as u64) ||
           squid_bytes::get_u64(self_.image,entry+16)!=(stride as u64) {self_.valid=false;}
        return;
    }
    assert(raw.len==count*stride);
    var off:u64=0;
    if count!=0 {
        while (packet.len&7)!=0 {packet.push(0);}
        off=packet.len as u64;
        packet.append(raw);
    }
    var slice=packet[..];
    squid_bytes::put_u64(slice,entry,off);
    squid_bytes::put_u64(slice,entry+8,count as u64);
    squid_bytes::put_u64(slice,entry+16,stride as u64);
}
fn rows(self_:Tables&,packet:u8[>..<]&,values:const effects::Row[:]) {
    if self_.image.len!=0 {self_.table(packet,values);return;}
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
    self_.table(packet,clean[..]);
}
fn tables(packet:u8[>..<]&,image:const u8[:],lengths:const u32[:],text:const u8[:],
          exports:const squid_reuse_frozen_dependency::Export[:],
          iv:const squid_reuse_principal_interface::Interface&,cv:const squid_check_core::Module&)->bool {
    var cursor=Tables{image:image,..};
    cursor.table(packet,lengths);
    cursor.table(packet,text);
    cursor.table(packet,exports);
    cursor.table(packet,iv.graph.nodes);
    cursor.table(packet,iv.graph.extra);
    cursor.rows(packet,iv.graph.rows);
    cursor.table(packet,iv.graph.labels);
    cursor.table(packet,iv.graph.operations);
    cursor.table(packet,iv.patterns.nodes);
    cursor.table(packet,iv.patterns.extra);
    cursor.table(packet,iv.bindings);
    cursor.table(packet,iv.obligations);
    cursor.table(packet,iv.nominals);
    cursor.table(packet,iv.constructors);
    cursor.table(packet,iv.effect_families);
    cursor.table(packet,iv.effect_templates);
    cursor.table(packet,iv.associated);
    cursor.table(packet,iv.contracts);
    cursor.table(packet,iv.contract_predicates);
    cursor.table(packet,iv.contract_members);
    cursor.table(packet,iv.implementations);
    cursor.table(packet,iv.implementation_predicates);
    cursor.table(packet,iv.implementation_members);
    cursor.table(packet,iv.member_templates);
    cursor.table(packet,cv.types.nodes);
    cursor.table(packet,cv.types.extra);
    cursor.rows(packet,cv.types.effects.rows);
    cursor.table(packet,cv.types.effects.labels);
    cursor.table(packet,cv.types.operations);
    cursor.table(packet,cv.field_names);
    cursor.table(packet,cv.runtime_names);
    cursor.table(packet,cv.source_names);
    cursor.table(packet,cv.declaration_dependencies);
    cursor.table(packet,cv.dependency_references);
    cursor.table(packet,cv.dependency_members);
    cursor.table(packet,cv.erased_declaration_references);
    cursor.table(packet,cv.tag_calls);
    cursor.table(packet,cv.nodes);
    cursor.table(packet,cv.spans);
    cursor.table(packet,cv.extra);
    cursor.table(packet,cv.bindings);
    cursor.table(packet,cv.bodies);
    cursor.table(packet,cv.parameters);
    cursor.table(packet,cv.references);
    cursor.table(packet,cv.calls);
    cursor.table(packet,cv.merges);
    cursor.table(packet,cv.merge_ranges);
    cursor.table(packet,cv.names);
    cursor.table(packet,cv.obligations);
    cursor.table(packet,cv.nominals);
    cursor.table(packet,cv.operation_names);
    cursor.table(packet,cv.constructors);
    cursor.table(packet,cv.projections);
    cursor.table(packet,cv.projection_variants);
    cursor.table(packet,cv.patterns);
    cursor.table(packet,cv.pattern_rows);
    cursor.table(packet,cv.match_arms);
    cursor.table(packet,cv.matches);
    cursor.table(packet,cv.updates);
    cursor.table(packet,cv.update_steps);
    cursor.table(packet,cv.closures);
    cursor.table(packet,cv.associated);
    cursor.table(packet,cv.contracts);
    cursor.table(packet,cv.contract_members);
    cursor.table(packet,cv.implementations);
    cursor.table(packet,cv.implementation_members);
    cursor.table(packet,cv.member_templates);
    cursor.table(packet,cv.primitives);
    cursor.table(packet,cv.loops);
    cursor.table(packet,cv.loop_carries);
    cursor.table(packet,cv.operation_values);
    cursor.table(packet,cv.handle_effects);
    cursor.table(packet,cv.dispatch_signatures);
    cursor.table(packet,cv.type_tags);
    cursor.table(packet,cv.sparks);
    cursor.table(packet,cv.kernels);
    cursor.table(packet,cv.processes);
    cursor.table(packet,cv.diagnostics);
    return cursor.valid && cursor.index==table_count;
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
    squid_bytes::put_u64(hdr,40,table_count as u64);
    squid_bytes::put_u64(hdr,48,debit[0].resolution as! u64);
    squid_bytes::put_u64(hdr,56,debit[0].associated as! u64);
    squid_bytes::put_u32(hdr,64,source.unit(1).filename);
    squid_bytes::put_u32(hdr,68,iface.value.unit);
    squid_bytes::put_u32(hdr,72,iface.value.graph.row_variable_count);
    squid_bytes::put_u32(hdr,76,core.value.unit);
    squid_bytes::put_u32(hdr,80,core.value.types.effects.variable_count);
    squid_bytes::put_u32(hdr,84,0);
    squid_bytes::put_u64(hdr,88,core.value.body_lowerings as! u64);
    squid_bytes::put_u64(hdr,96,0);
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
    let complete=tables(packet,default<const u8[:]>(),lengths[..],text[..],exports[..],iface.value,core.value);
    assert(complete);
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
    squid_bytes::put_u64(header,0,count as u64);
    squid_bytes::put_u64(header,8,names_end as u64);
    squid_bytes::put_u64(header,16,interface_end as u64);
    return squid_io::write_file(path,packet[..]);
}

fn verifySeed(raw:const u8[:],lengths:const u32[:],text:const u8[:],m:const Module&)->bool {
    if raw.len<header_end {return false;}
    if raw[..8]!=magic || raw[8..40]!=squid_source_identity::digest[..] {return false;}
    if squid_bytes::get_u64(raw,40)!=(table_count as u64) {return false;}
    var unused:u8[>..<]=[];
    return tables(unused,raw,lengths,text,m.exports,m.interface,m.core);
}

// Only an exact match for the shipped prelude can reuse its checked image.
fn loadEntry(entry:const u8[:],options:project::Options,probe_serial:bool,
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
    var project,failure=project::loadCompiledReadOnly(entry,options,seed_value,inputs,probe_serial);
    if failure!=ok {return false,ok;}
    // A speculative load can hit the serial file limit. Retry with the real
    // limits so it cannot change the user-visible diagnostics.
    if project.diagnostics.len!=0 {project.deinit();return false,ok;}
    resolution=res;
    associated=assoc;
    loaded=project;
    return true,ok;
}
