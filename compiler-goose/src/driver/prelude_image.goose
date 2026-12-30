// The compiler build creates this image with the same executable that reads
// it. Flat tables are embedded 8-byte aligned in .rodata and viewed directly
// via the C host entry without copying or per-table pool allocation.
namespace squid_prelude_image;
namespace effects = squid_check_effects;
namespace project = squid_reuse_project;
import source_identity;
import inference_limits;
import support.goosehash;
import support.path;
import parse.symbols;
import reuse.dependency_closure;
import reuse.dependency_cli;
import reuse.dependency_owned_headers;
import reuse.dependency_project_loader;
import reuse.dependency_format;
import reuse.dependency_payload;
import reuse.dependency_relink;
import reuse.dependency_symbol_slots;
namespace wire = squid_reuse_dependency_format;
namespace link = squid_reuse_dependency_relink;
namespace payload = squid_reuse_dependency_payload;
namespace closure = squid_reuse_dependency_closure;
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
let table_count:i64=79;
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
    cursor.table(packet,cv.invariants);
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
    assert(fieldCount<squid_check_core::Module>()==54);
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
fn loadEntry(entry:const u8[:],options:project::Options,workers:u8,
             raw:const u8[:],lengths:const u32[:],text:u8[:],template_module:const Module?,
             seed_path:u8[>..]&,seed_symbols:Symbol[>..]&,seed_modules:Module[:],
             loaded:project::Project&)->bool,Error {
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
    module.resolution_used=squid_bytes::get_u64(raw,48);
    module.associated_used=squid_bytes::get_u64(raw,56);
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
    var project,failure=project::loadCompiledReadOnly(entry,options,seed_value,inputs,workers);
    if failure!=ok {return false,ok;}
    if project.diagnostics.len!=0 {project.deinit();return false,ok;}
    loaded=project;
    return true,ok;
}

// The bootstrap checks one project importing the entire standard library.
// The directory indexes each module separately so a fresh process only
// unpacks the dependencies it actually loaded.
let directory_entry:i64=44; // Packed offset, metadata size, full size and a 32-byte source digest.
fn prepareStandard(entry:const u8[:],root:const u8[:],prelude:const u8[:],output:const u8[:])->bool,Error {
    let options=project::Options{prelude_path:squid_support::some(prelude),std_root:squid_support::some(root),..};
    let limit=squid_inference_limits::configure(100000000);
    if limit!=ok {return false,limit;}
    var source,error=project::load(entry,options);
    if error!=ok {return false,error;}
    if source.diagnostics.len!=0 || source.prelude_unit!=1 {return false,Error.invalid_artifact;}
    var debits:squid_reuse_project_check::ModuleDebit[>..]=[];
    debits.resize(source.units.len,squid_reuse_project_check::ModuleDebit{});
    var checked,failure=squid_reuse_project_check::checkProjectToFirstDiagnosticTracked(source,debits[..]);
    if failure!=ok {return false,failure;}
    if checked.diagnostics.len!=0 {return false,Error.invalid_artifact;}
    var packet:u8[>..<]=[];
    let writer=squid_bytes::Writer{packet};
    let count=source.units.len;
    writer.write_u32(count as u32);
    writer.write_u32(source.symbols.entries.len as u32);
    packet.resize(8+directory_entry*count,0);
    var ids:u32[>..]=[];
    var paths:bool[>..]=[];
    paths.resize(source.symbols.entries.len+1,false);
    for unit,index in source.units.items {
        ids.push((index+1) as u32);
        paths[unit.filename]=true;
    }
    var sym_cursor:u64=0;
    writer.write_u32(0); // symbol 0
    writer.write_u32(0); // start of symbol 1
    for i in source.symbols.entries.len {
        let id=(i+1) as u32;
        if !paths[id] {sym_cursor+=source.symbols.get(id).len as u64;}
        writer.write_u32(sym_cursor as u32);
    }
    for i in source.symbols.entries.len {
        let id=(i+1) as u32;
        if paths[id] {continue;}
        writer.write(source.symbols.get(id));
    }
    for id,index in ids {
        if id==source.entry || id==source.prelude_unit {continue;}
        var issue=default<closure::Rejection>();
        var frozen,err=closure::freezeOne(source,checked,id,ids[..],issue);
        if err!=ok {return false,err;}
        if issue.present {return false,Error.invalid_artifact;}
        let module .= frozen.value;
        let dir=squid_support_path::dirnameEnd(module.identity.normalized_path);
        if !dir.present {return false,Error.invalid_path;}
        module.identity.normalized_path=module.identity.normalized_path[dir.value+1..];
        module.resolution_used=debits[index].resolution as u64;
        module.associated_used=debits[index].associated as u64;
        let limits=wire::Limits{};
        var counter=wire::Encoder{image:true,remaining:limits.elements,..};
        let measured=wire::writeValue(counter,module,0);
        if measured!=ok {return false,measured;}
        let start=packet.len;
        let size=counter.len+counter.flat;
        let at=8+directory_entry*index;
        squid_bytes::put_u32(packet[..],at,start as u32);
        squid_bytes::put_u32(packet[..],at+4,counter.len as u32);
        squid_bytes::put_u32(packet[..],at+8,size as u32);
        packet[at+12..at+44].move_from(module.identity.source_digest[..]);
        let data=wire::encoded_bytes.alloc_slice(size);
        var encoder=wire::Encoder{image:true,flat:counter.len,out:data,writing:true,remaining:limits.elements,..};
        let encoded=wire::writeValue(encoder,module,0);
        if encoded!=ok {return false,encoded;}
        // LZ4 grows bytes it cannot shorten by at most 1 in 255.
        packet.resize(start+size+size/255+16,0);
        let packed=squid_native::standard_pack(data[0],size as u64,packet[start]) as! i64;
        wire::release(data);
        if packed==0 {return false,Error.out_of_memory;}
        packet.resize(start+packed);
        frozen.deinit();
    }
    // The reader copies sixteen bytes at a time.
    packet.resize(packet.len+16,0);
    let written=squid_io::write_file(output,packet[..]);
    checked.deinit();
    source.deinit();
    return written==ok,written;
}

fn readStandard(mapping:u64,offset:i64,length:i64,buf:u8[>..<]&) {
    buf.resize(length,0);
    squid_native::copy_library(mapping,offset as u64,buf[0],length as u64);
}

// Use every checked standard module whose source is unchanged and whose imports
// are all used as well. A module with an edit, and each one that depends on it,
// is checked like an application module. Retain the project's source IDs and
// symbol IDs so the backend sees the same program as before.
fn useStandard(source:project::Project&,
               owners:payload::Owner[>..]&,modules:Module[>..]&,reuse:bool[>..]&) {
    let count=source.units.len;
    let has_compiled_prelude=source.compiled_modules.len!=0;
    if !has_compiled_prelude {
        if source.prelude_unit!=1 || source.entry==1 || !squid_reuse_project_check::standardPrelude(source) {return;}
    }
    // Keep application modules live. Only a closed set of standard
    // imports can be removed from the dependency-first checking order.
    var any=false;
    for unit,i in source.units.items {
        let cached=if i==0 {has_compiled_prelude} else {i+1!=source.entry && unit.is_std};
        reuse.push(cached);
        if cached && i!=0 {any=true;}
    }
    if !any {return;}
    var size:u64=0;
    let mapping=squid_native::standard_image(size);
    if size==0 {return;}
    var header:u8[>..<]=[];
    readStandard(mapping,0,8,header);
    let total=squid_bytes::get_u32(header[..],0) as i64;
    let symbols=squid_bytes::get_u32(header[..],4) as i64;
    readStandard(mapping,0,8+directory_entry*total,header);
    var ids:u32[>..]=[];
    ids.resize(total,0);
    ids[0]=1;
    for i in count {modules.push(default<Module>());owners.push(payload::Owner{});}
    var resolution:u64=0;
    var associated:u64=0;
    if has_compiled_prelude {
        modules[0]=source.compiled_modules[0];
        resolution=modules[0].resolution_used;
        associated=modules[0].associated_used;
    } else {
        let ok_p,p_res,p_assoc=squid_reuse_project_check::embeddedPreludeDebit();
        if !ok_p {return;}
        resolution=p_res;
        associated=p_assoc;
    }
    var metadata:u8[>..]=[];
    var first=size as i64;
    let budget=squid_inference_limits::configured();
    var unpacked:u8[>..]=[];
    var digests:u8[32][>..]=[];
    // The entry of the image that each module came from.
    var slots:i64[>..]=[];
    slots.resize(count,0);
    for unit,index in source.units.items {
        if index==0 || !reuse[index] {digests.push([0;32]);continue;}
        digests.push(squid_support_goosehash::hash256(unit.source));
    }
    for i in total {
        let offset=8+directory_entry*i;
        let start=squid_bytes::get_u32(header[..],offset) as i64;
        if start==0 {continue;}
        first=min(first,start);
        let digest=header[offset+12..offset+directory_entry];
        var known=false;
        for current,k in digests {
            if k!=0 && reuse[k] && current[..]==digest {known=true;break;}
        }
        if !known {continue;}
        let flat=squid_bytes::get_u32(header[..],offset+4) as i64;
        let end=squid_bytes::get_u32(header[..],offset+8) as i64;
        if unpacked.len<end {unpacked.resize(end,0);}
        let tables=squid_native::standard_unpack(start as u64,unpacked[0],end as u64);
        var owner,err=payload::init();
        if err!=ok {return;}
        let limits=wire::Limits{};
        var reader=wire::Decoder<payload::Owner>{owner:owner,bytes:unpacked[..flat],limits:limits,remaining:limits.elements,mapping:tables,flat:flat,end:end,trusted:true,..};
        let module,error=wire::readValue(reader,default<Module>(),0);
        if error!=ok || reader.at!=flat || reader.flat!=end {owner.deinit();return;}
        // Two files can hold the same source. The path tells them apart.
        let name=module.identity.normalized_path;
        var j:i64=0;
        for current,k in digests {
            if k==0 || !reuse[k] || modules[k].core.unit!=0 || current[..]!=digest {continue;}
            let path=source.filename((k+1) as u32);
            let at=path.len-name.len;
            if at<1 || (path[at-1]!='/' && path[at-1]!='\\') || path[at..]!=name {continue;}
            if source.units.items[k].implicit_prelude==module.implicit_prelude {j=k;break;}
        }
        if j==0 {owner.deinit();continue;}
        owners[j]=owner;
        ids[i]=(j+1) as u32;
        modules[j]=module;
        slots[j]=i;
    }
    // Dependencies come first in the order, so one pass finds the closed set.
    var matched:i64=0;
    for id in source.order.items {
        let j=(id-1) as i64;
        if j==0 || !reuse[j] {continue;}
        let module=modules[j];
        var closed=module.core.unit!=0;
        if closed {
            let edges=source.unitImports(id);
            closed=module.source_imports.len==edges.len;
            if closed {
                for edge,k in edges {
                    if ids[module.source_imports[k].target-1]!=edge.target {closed=false;break;}
                }
            }
            if !closed {
                ids[slots[j]]=0;
                owners[j].deinit();
                owners[j]=payload::Owner{};
                modules[j]=default<Module>();
            }
        }
        reuse[j]=closed;
        if !closed {continue;}
        matched++;
        resolution+=module.resolution_used;
        associated+=module.associated_used;
        if resolution>1000000 || associated>budget {return;}
    }
    if matched==0 {return;}
    for module,j in modules {if j!=0 && module.core.unit==0 {reuse[j]=false;}}
    // Parsed names retain their IDs. Lazily intern only the spellings
    // actually referenced by the matched standard modules.
    metadata.resize(first-header.len,0);
    if metadata.len!=0 {squid_native::copy_library(mapping,header.len as u64,metadata[0],metadata.len as u64);}
    if !relinkStandardModules(source,owners,modules,ids[..],symbols,metadata[..]) {return;}
    installModules(source,modules,reuse);
}

fn relinkStandardModules(source:project::Project&,owners:payload::Owner[>..]&,modules:Module[>..]&,
                         ids:const u32[:],symbols:i64,metadata:const u8[:])->bool {
    let offset_count=symbols+2;
    let offset_bytes=offset_count*4;
    if metadata.len<offset_bytes {return false;}
    var sym_offsets:u32[>..]=[];
    sym_offsets.resize(offset_count,0);
    for i in offset_count {sym_offsets[i]=squid_bytes::get_u32(metadata,i*4);}
    let sym_bytes=metadata[offset_bytes..];
    var names:u32[>..]=[];
    names.resize(symbols+1,0);
    var dict=link::LazyDictionary{pool:source.symbols,names:names[..],sym_offsets:sym_offsets[..],sym_bytes:sym_bytes,units:ids,..};
    for id in ids {
        if id==0 || id==1 {continue;}
        let module .= modules[id-1];
        var slots,error=squid_reuse_dependency_symbol_slots::collect(module);
        if error!=ok {return false;}
        let rerr=link::relinkModuleLazy(owners[id-1],module,dict,slots);
        slots.deinit();
        if rerr!=ok {return false;}
    }
    return true;
}

fn installModules(source:project::Project&,modules:Module[>..]&,reuse:bool[>..]&) {
    source.compiled_modules=modules[..];
    source.compiled_reuse=reuse[..];
    var live:i64=0;
    for unit in source.order.items {
        if reuse[unit-1] {continue;}
        source.order.items[live]=unit;
        live++;
    }
    source.order.resize(live);
}

struct SharedDirImport {
    target:u32=0,
    path_start:u32=0,
    path_len:u32=0,
}
struct SharedDirEntry {
    flags:u8=0,
    source_bytes:u32=0,
    source_digest:u8[32]=[0;32],
    resolution_used:u64=0,
    associated_used:u64=0,
    payload_start:u32=0,
    payload_flat:u32=0,
    payload_end:u32=0,
    meta_hash:u64=0,
    path_start:u32=0,
    path_len:u32=0,
    imp_start:u32=0,
    imp_len:u32=0,
}

fn useSharedIndexed(source:project::Project&,bytes:const u8[:],
                    owners:payload::Owner[>..]&,modules:Module[>..]&,reuse:bool[>..]&,seed:payload::Owner&)->i64,bool {
    var mapping:u64=0;
    var img_size:i64=0;
    var bundle_off:i64=0;
    var dir_buf:u8[>..]=[];
    if !wire::openSharedImage(bytes,mapping,img_size,bundle_off,dir_buf) {return 0,false;}
    let matched,handled=useSharedIndexedMapped(source,mapping,bundle_off,dir_buf[..],owners,modules,reuse);
    squid_native::unmap_library(mapping,img_size as u64);
    return matched,handled;
}

fn useSharedIndexedFile(source:project::Project&,bundle_header:const u8[:],bundle_map:u64,bundle_len:i64,
                        owners:payload::Owner[>..]&,modules:Module[>..]&,reuse:bool[>..]&,seed:payload::Owner&)->i64,bool {
    var mapping:u64=0;
    var img_size:i64=0;
    var bundle_off:i64=0;
    var dir_buf:u8[>..]=[];
    if !wire::openSharedImageMapped(bundle_header,bundle_map,bundle_len,mapping,img_size,bundle_off,dir_buf) {return 0,false;}
    let matched,handled=useSharedIndexedMapped(source,mapping,bundle_off,dir_buf[..],owners,modules,reuse);
    squid_native::unmap_library(mapping,img_size as u64);
    return matched,handled;
}

fn useSharedIndexedMapped(source:project::Project&,mapping:u64,bundle_off:i64,dir:const u8[:],
                          owners:payload::Owner[>..]&,modules:Module[>..]&,reuse:bool[>..]&)->i64,bool {
    if dir.len<36 {return 0,false;}
    let mod_count=squid_bytes::get_u32(dir,16) as i64;
    let sym_count=squid_bytes::get_u32(dir,20) as i64;
    let prelude_mod=squid_bytes::get_u32(dir,24);
    let sym_off_pos=squid_bytes::get_u32(dir,28) as i64;
    let sym_text_pos=squid_bytes::get_u32(dir,32) as i64;
    if mod_count<0 || sym_count<=0 || sym_off_pos<36 || sym_off_pos>dir.len ||
       sym_text_pos<sym_off_pos || sym_text_pos>dir.len ||
       (sym_text_pos-sym_off_pos)!=(sym_count+1)*4 {
        return 0,false;
    }
    var entries:SharedDirEntry[>..]=[];
    var imps:SharedDirImport[>..]=[];
    var at:i64=36;
    for _ in 0..mod_count {
        if at+77>sym_off_pos {return 0,false;}
        var entry=SharedDirEntry{};
        entry.flags=dir[at];
        entry.source_bytes=squid_bytes::get_u32(dir,at+1);
        for bi in 0..32 {entry.source_digest[bi]=dir[at+5+bi];}
        entry.resolution_used=squid_bytes::get_u64(dir,at+37);
        entry.associated_used=squid_bytes::get_u64(dir,at+45);
        entry.payload_start=squid_bytes::get_u32(dir,at+53);
        entry.payload_flat=squid_bytes::get_u32(dir,at+57);
        entry.payload_end=squid_bytes::get_u32(dir,at+61);
        entry.meta_hash=squid_bytes::get_u64(dir,at+65);
        let plen=squid_bytes::get_u32(dir,at+73) as i64;
        at+=77;
        if plen<0 || at+plen+4>sym_off_pos {return 0,false;}
        entry.path_start=at as u32;
        entry.path_len=plen as u32;
        at+=plen;
        let icnt=squid_bytes::get_u32(dir,at) as i64;
        at+=4;
        entry.imp_start=imps.len as u32;
        entry.imp_len=icnt as u32;
        for _ in 0..icnt {
            if at+8>sym_off_pos {return 0,false;}
            let itarget=squid_bytes::get_u32(dir,at);
            let iplen=squid_bytes::get_u32(dir,at+4) as i64;
            at+=8;
            if itarget==0 || itarget>(mod_count as u32) || iplen<0 || at+iplen>sym_off_pos {return 0,false;}
            imps.push(SharedDirImport{target:itarget,path_start:at as u32,path_len:iplen as u32});
            at+=iplen;
        }
        entries.push(entry);
    }
    if at!=sym_off_pos {return 0,false;}

    // Mirror matchShared: if standard image match failed, initialize arrays for prelude only.
    if source.compiled_modules.len==1 {
        if modules.len==0 {
            for _ in 0..source.units.len {owners.push(payload::Owner{});modules.push(default<Module>());}
        }
        while reuse.len<source.units.len {reuse.push(false);}
        for &owner,i in owners {
            owner.deinit();
            modules[i]=default<Module>();
            reuse[i]=i==0;
        }
        modules[0]=source.compiled_modules[0];
    }

    // Match bundle entries against already-loaded source units in RAM.
    // Never touch disk, realpath, or hash modules not present in source.
    var ids:u32[>..]=[];
    ids.resize(mod_count,0);
    var candidates:u32[>..]=[];
    candidates.resize(source.units.len,0);
    for entry,i in entries {
        let epath=dir[(entry.path_start as i64)..(entry.path_start as i64)+(entry.path_len as i64)];
        let is_prelude=(entry.flags&1)!=0;
        let imp_prelude=(entry.flags&2)!=0;
        for unit,j in source.units.items {
            if j+1==source.entry {continue;}
            let fname=source.filename((j+1) as u32);
            if fname.len!=epath.len || fname!=epath {continue;}
            if unit.implicit_prelude!=imp_prelude {continue;}
            if j==0 {
                if !is_prelude || entry.source_bytes!=modules[0].identity.source_bytes {continue;}
            } else if reuse[j] {
                if is_prelude || entry.source_bytes!=modules[j].identity.source_bytes ||
                   entry.source_digest!=modules[j].identity.source_digest {continue;}
            } else {
                if is_prelude || unit.source.len!=(entry.source_bytes as i64) {continue;}
                if squid_support_goosehash::hash256(unit.source)!=entry.source_digest {continue;}
            }
            ids[i]=(j+1) as u32;
            candidates[j]=(i+1) as u32;
            break;
        }
    }
    if prelude_mod!=0 && prelude_mod<=(mod_count as u32) && ids[prelude_mod-1]!=source.prelude_unit {
        // Only reject modules with implicit_prelude below; check directly there.
    }

    var resolution:u64=0;
    var associated:u64=0;
    for module,i in modules {
        if !reuse[i] {continue;}
        resolution+=module.resolution_used;
        associated+=module.associated_used;
    }
    let budget=squid_inference_limits::configured();
    var planned_reuse:bool[>..]=[];
    planned_reuse.resize(reuse.len,false);
    for r,i in reuse {planned_reuse[i]=r;}
    var sel_units:u32[>..]=[];
    var sel_dirs:u32[>..]=[];
    for id in source.order.items {
        let index=candidates[id-1];
        if index==0 {continue;}
        let entry .= entries[index-1];
        if (entry.flags&4)==0 {continue;}
        if (entry.flags&2)!=0 {
            if prelude_mod==0 || prelude_mod>(mod_count as u32) || ids[prelude_mod-1]!=source.prelude_unit || !planned_reuse[source.prelude_unit-1] {
                continue;
            }
        }
        let edges=source.unitImports(id);
        if edges.len!=(entry.imp_len as i64) {continue;}
        var closed=true;
        for edge,k in edges {
            let imp=imps[(entry.imp_start as i64)+k];
            let ipath=dir[(imp.path_start as i64)..(imp.path_start as i64)+(imp.path_len as i64)];
            let epath=source.symbols.get(edge.path);
            if ids[imp.target-1]!=edge.target || !planned_reuse[edge.target-1] ||
               ipath.len!=epath.len || ipath!=epath {
                closed=false;break;
            }
        }
        if !closed {continue;}
        if resolution>1000000-entry.resolution_used || associated>budget-entry.associated_used {break;}
        resolution+=entry.resolution_used;
        associated+=entry.associated_used;
        planned_reuse[id-1]=true;
        sel_units.push(id);
        sel_dirs.push(index-1);
    }
    if sel_units.len==0 {return 0,true;}

    // Decode each selected module into its own owner so relinking and
    // retainStandard canonicalization scan only one module's runs (O(1) per module).
    var decoded_owners:payload::Owner[>..]=[];
    var decoded_mods:Module[>..]=[];
    var decoded_slots:squid_reuse_dependency_symbol_slots::Slots[>..]=[];
    var ok_all=true;
    for k in 0..sel_units.len {
        let entry .= entries[sel_dirs[k]];
        var mod_owner,oerr=payload::init();
        if oerr!=ok {ok_all=false;break;}
        let mod_val,derr=wire::decodeSharedModule(
            mod_owner,mapping,bundle_off,
            entry.payload_start as i64,entry.payload_flat as i64,entry.payload_end as i64,entry.meta_hash
        );
        if derr!=ok || mod_val.core.unit==0 {mod_owner.deinit();ok_all=false;break;}
        let slots,serr=squid_reuse_dependency_symbol_slots::collect(mod_val);
        if serr!=ok {mod_owner.deinit();ok_all=false;break;}
        decoded_owners.push(mod_owner);
        decoded_mods.push(mod_val);
        decoded_slots.push(slots);
    }
    if !ok_all {
        for &s in decoded_slots {s.deinit();}
        for &o in decoded_owners {o.deinit();}
        return 0,false;
    }

    var sym_offsets:u32[>..]=[];
    sym_offsets.resize(sym_count+1,0);
    for i in 0..(sym_count+1) {
        sym_offsets[i]=squid_bytes::get_u32(dir,sym_off_pos+i*4);
    }
    let sym_bytes=dir[sym_text_pos..];
    var names:u32[>..]=[];
    names.resize(sym_count,0);
    var dict=link::LazyDictionary{pool:source.symbols,names:names[..],sym_offsets:sym_offsets[..],sym_bytes:sym_bytes,units:ids[..],..};
    for k in 0..sel_units.len {
        let rerr=link::relinkModuleLazy(decoded_owners[k],decoded_mods[k],dict,decoded_slots[k]);
        decoded_slots[k].deinit();
        if rerr!=ok {
            for rest in (k+1)..sel_units.len {decoded_slots[rest].deinit();}
            for &o in decoded_owners {o.deinit();}
            return 0,false;
        }
    }
    for k in 0..sel_units.len {
        let id=sel_units[k];
        owners[id-1].deinit();
        owners[id-1]=decoded_owners[k];
        modules[id-1]=decoded_mods[k];
        reuse[id-1]=true;
    }
    installModules(source,modules,reuse);
    return sel_units.len,true;
}

// A shared bundle is a hint. Keep the current graph and all of its IDs.
// The strict --dependencies path separately enforces a complete match.
fn useShared(source:project::Project&,options:project::Options,path:const u8[:],compiler:u8[32],
             owners:payload::Owner[>..]&,modules:Module[>..]&,reuse:bool[>..]&,seed:payload::Owner&)->i64 {
    for b in path {if b==0 {return 0;}}
    var terminated:u8[>..<]=[];
    terminated.append(path);
    terminated.push(0);
    var lib_size:i64=0;
    let fd=squid_native::open_regular_sized(terminated[0],(67108864+212) as u64,lib_size);
    var lib_map:u64=0;
    if fd>=0 {
        if lib_size>=wire::header_size {lib_map=squid_native::map_readonly(fd,lib_size as u64);}
        squid_native::close(fd);
        if lib_size<wire::header_size {return 0;}
    }
    if lib_map!=0 {
        var hdr:u8[212]=[0;212];
        squid_native::copy_library(lib_map,0,hdr[0],wire::header_size as u64);
        let expected,herr=wire::inspectKey(hdr[..]);
        if herr!=ok || expected.compiler!=compiler {
            squid_native::unmap_library(lib_map,lib_size as u64);
            return 0;
        }
        var canonical,error=squid_reuse_dependency_cli::initCanonical(options);
        if error!=ok {
            squid_native::unmap_library(lib_map,lib_size as u64);
            return 0;
        }
        let current=canonical.view(options);
        let settings=squid_reuse_dependency_cli::settings(current);
        if expected.settings!=settings {
            canonical.deinit();
            squid_native::unmap_library(lib_map,lib_size as u64);
            return 0;
        }
        let fast_count,handled=useSharedIndexedFile(source,hdr[..],lib_map,lib_size,owners,modules,reuse,seed);
        if handled {
            canonical.deinit();
            squid_native::unmap_library(lib_map,lib_size as u64);
            return fast_count;
        }
        var bytes:u8[>..<]=[];
        bytes.resize(lib_size,0);
        squid_native::copy_library(lib_map,0,bytes[0],lib_size as u64);
        squid_native::unmap_library(lib_map,lib_size as u64);
        var inputs=project::FileInputs{};
        var stats=squid_reuse_dependency_project_loader::Stats{};
        var bundle,failure=squid_reuse_dependency_project_loader::load(inputs,bytes,compiler,
            settings,current,stats,true);
        canonical.deinit();
        if failure!=ok {return 0;}
        seed=bundle.owner;
        return matchShared(source,bundle.value,owners,modules,reuse,seed);
    }
    var inputs=project::FileInputs{};
    var bytes:u8[>..<]=[];
    if inputs.read(path,67108864+212,bytes)!=ok {return 0;}
    let expected,herr=wire::inspectKey(bytes[..]);
    if herr!=ok || expected.compiler!=compiler {return 0;}
    var canonical,error=squid_reuse_dependency_cli::initCanonical(options);
    if error!=ok {return 0;}
    let current=canonical.view(options);
    let settings=squid_reuse_dependency_cli::settings(current);
    if expected.settings!=settings {canonical.deinit();return 0;}
    let fast_count,handled=useSharedIndexed(source,bytes[..],owners,modules,reuse,seed);
    if handled {canonical.deinit();return fast_count;}
    var stats=squid_reuse_dependency_project_loader::Stats{};
    var bundle,failure=squid_reuse_dependency_project_loader::load(inputs,bytes,compiler,
        settings,current,stats,true);
    canonical.deinit();
    if failure!=ok {return 0;}
    // Transfer the entire decoded owner once. Relink only used modules in
    // place and let the existing prepared seed keep their tables alive.
    seed=bundle.owner;
    return matchShared(source,bundle.value,owners,modules,reuse,seed);
}

fn matchShared(source:project::Project&,bundle:Frozen&,
               owners:payload::Owner[>..]&,modules:Module[>..]&,reuse:bool[>..]&,seed:payload::Owner&)->i64 {
    // A failed standard image match leaves only the embedded prelude.
    if source.compiled_modules.len==1 {
        if modules.len==0 {
            for i in source.units.len {owners.push(payload::Owner{});modules.push(default<Module>());}
        }
        for &owner,i in owners {
            owner.deinit();
            modules[i]=default<Module>();
            reuse[i]=i==0;
        }
        modules[0]=source.compiled_modules[0];
    }
    var ids:u32[>..]=[];
    var candidates:u32[>..]=[];
    candidates.resize(source.units.len,0);
    for module,i in bundle.modules {
        var id:u32=0;
        for unit,j in source.units.items {
            if j+1==source.entry || source.filename((j+1) as u32)!=module.identity.normalized_path {continue;}
            if j!=0 && closure::validateProducer(module,module.identity.normalized_path,unit.source)!=ok {continue;}
            if unit.implicit_prelude!=module.implicit_prelude {continue;}
            id=(j+1) as u32;
            candidates[j]=(i+1) as u32;
            break;
        }
        ids.push(id);
    }
    var names:u32[>..]=[];
    for symbol,i in bundle.symbols {
        if i==0 {names.push(0);continue;}
        let id,error=source.symbols.intern(symbol.text);
        if error!=ok {return 0;}
        names.push(id);
    }
    var resolution:u64=0;
    var associated:u64=0;
    for module,i in modules {
        if !reuse[i] {continue;}
        resolution+=module.resolution_used;
        associated+=module.associated_used;
    }
    var count:i64=0;
    for id in source.order.items {
        let index=candidates[id-1];
        if index==0 {continue;}
        let module .= bundle.modules[index-1];
        if module.core.unit==0 {continue;}
        let edges=source.unitImports(id);
        if edges.len!=module.source_imports.len {continue;}
        var closed=true;
        for edge,k in edges {
            if ids[module.source_imports[k].target-1]!=edge.target || !reuse[edge.target-1] {closed=false;break;}
        }
        if !closed {continue;}
        resolution+=module.resolution_used;
        associated+=module.associated_used;
        if resolution>1000000 || associated>squid_inference_limits::configured() {break;}
        var slots,failure=squid_reuse_dependency_symbol_slots::collect(module);
        if failure!=ok {break;}
        link::relinkModule(seed,module,link::Dictionary{names[..],ids[..]},slots);
        slots.deinit();
        modules[id-1]=squid_reuse_dependency_owned_headers::canonical(seed,module);
        reuse[id-1]=true;
        count++;
    }
    if count!=0 {installModules(source,modules,reuse);}
    return count;
}

// Prepared Core can outlive a worker. Transfer the decoded modules into
// one retained directory and copy only the borrowed prelude.
fn retainStandard(source:project::Project&,owners:payload::Owner[>..]&,seed:payload::Owner&)->Error {
    if !seed.valid() {
        let owner,error=payload::init();
        if error!=ok {return error;}
        seed=owner;
    }
    let headers,failure=payload::alloc<Module>(seed,source.compiled_modules.len);
    if failure!=ok {return failure;}
    for &h in headers {h=default<Module>();}
    if source.compiled_reuse.len==0 || source.compiled_reuse[0] {
        var prelude,err=closure::copyModule(source.compiled_modules[0]);
        if err!=ok {return err;}
        let first=closure::publishOwnedModule(seed,headers,0,prelude);
        if first!=ok {prelude.deinit();return first;}
    }
    for module,i in source.compiled_modules {
        if i==0 || source.compiledModule(i+1)==null {continue;}
        if !owners[i].valid() {
            headers[i]=squid_reuse_dependency_owned_headers::canonical(seed,module);
            continue;
        }
        var owned=closure::OwnedModule{value:module,owner:owners[i]};
        let result=closure::publishOwnedModule(seed,headers,i,owned);
        if result!=ok {return result;}
        owners[i]=payload::Owner{};
    }
    if source.compiled_reuse.len!=0 {
        let reuse_copy,rerr=payload::copy<bool>(seed,source.compiled_reuse);
        if rerr!=ok {return rerr;}
        source.compiled_reuse=reuse_copy;
    }
    source.compiled_modules=headers;
    return ok;
}
