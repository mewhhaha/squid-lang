// The compiler build creates this image with the same executable that reads
// it. Flat tables use the existing native worker packet representation.
namespace squid_prelude_image;
import reuse.project;
import reuse.project_check;
import reuse.dependency_snapshot;
import reuse.frozen_dependency;
import check.core;
import check.core_builder;
import check.frozen_types;
import support.project_packet;
import support.option;
import support.io;
import support.error;
import support.native;
type Error=squid_error::Error;
type Reader=squid_project_packet::Reader;
type Writer=squid_project_packet::Writer;
type Module=squid_reuse_frozen_dependency::Module;
type Symbol=squid_reuse_frozen_dependency::Symbol;
type Frozen=squid_reuse_frozen_dependency::FrozenDependency;
let ok=Error.none;

fn field<T>(w:Writer&,value:T) {squid_project_packet::put(w,value);}
fn field<T>(r:Reader&,value:T&) {squid_project_packet::get(r,value);}
fn fieldsOf<S,T>(stream:S&,value:T&) {
    const for <N,A> in fields<T> {field(stream,value.A);}
}
fn field(stream:Reader&,value:squid_check_core::Types&) {fieldsOf(stream,value);}
fn field(stream:Reader&,value:squid_check_core::EffectRows&) {fieldsOf(stream,value);}
fn field(stream:Reader&,value:squid_check_frozen_types::Graph&) {fieldsOf(stream,value);}
fn field(stream:Reader&,value:squid_check_frozen_types::PatternGraph&) {fieldsOf(stream,value);}
fn field(stream:Writer&,value:squid_check_core::Types&) {fieldsOf(stream,value);}
fn field(stream:Writer&,value:squid_check_core::EffectRows&) {fieldsOf(stream,value);}
fn field(stream:Writer&,value:squid_check_frozen_types::Graph&) {fieldsOf(stream,value);}
fn field(stream:Writer&,value:squid_check_frozen_types::PatternGraph&) {fieldsOf(stream,value);}


fn prepare(path:const u8[:],output:const u8[:])->bool,Error {
    let options=squid_reuse_project::Options{prelude_path:squid_support::some(path),..};
    var source,error=squid_reuse_project::load(path,options);
    if error!=ok {return false,error;}
    let accepted,failure=prepareLoaded(source,output);
    source.deinit();
    return accepted,failure;
}
fn prepareLoaded(source:squid_reuse_project::Project&,output:const u8[:])->bool,Error {
    if source.diagnostics.len!=0 || source.units.len!=1 || source.prelude_unit!=1 {return false,ok;}
    var debit:squid_reuse_project_check::ModuleDebit[1]=[squid_reuse_project_check::ModuleDebit{}];
    var checked,error=squid_reuse_project_check::checkProjectToFirstDiagnosticTracked(source,debit[..]);
    if error!=ok {return false,error;}
    if checked.diagnostics.len!=0 {checked.deinit();return false,ok;}
    let module=checked.module(1);
    let tree=source.unit(1).tree;
    var iface,error=squid_reuse_dependency_snapshot::freeze(tree,module.checked);
    if error!=ok {checked.deinit();return false,error;}
    var core,error=squid_check_core_builder::lowerWithOrigins(tree,source.symbols,module.checked,squid_reuse_project_check::moduleOrigins(source));
    if error!=ok {iface.deinit();checked.deinit();return false,error;}
    core.value.unit=1;
    var packet:u8[>..<]=[];
    var w=Writer{packet};
    squid_project_packet::put(w,debit[0].resolution);
    squid_project_packet::put(w,debit[0].associated);
    // A filename is interned before parsing. Relocate that symbol when the
    // installed prelude lives at a different path from the build-time copy.
    squid_project_packet::put(w,source.unit(1).filename);
    var lengths:u32[>..]=[];
    var text:u8[>..]=[];
    for id in source.symbols.entries.len {
        let spelling=source.symbols.get(id as u32);
        if id==source.unit(1).filename {lengths.push(0);continue;}
        lengths.push(spelling.len as u32);
        text.append(spelling);
    }
    squid_project_packet::put(w,lengths[..]);
    squid_project_packet::put(w,text[..]);
    var exports:squid_reuse_frozen_dependency::Export[>..]=[];
    for e in module.exports {exports.push(squid_reuse_frozen_dependency::Export{e.name,e.target,e.kind,e.catalog});}
    squid_project_packet::put(w,exports[..]);
    fieldsOf(w,iface.value);
    // Cache identities belong to a compiler process.
    core.value.owner_id=0;
    core.value.types.owner_id=0;
    fieldsOf(w,core.value);
    let failure=if w.failure==ok {squid_io::write_file(output,packet[..])}else {w.failure};
    core.deinit();iface.deinit();checked.deinit();
    return failure==ok,failure;
}
reusable[] var symbol_runs:Symbol[>..]=[];
struct Image {
    owner:squid_project_packet::Owner=default<squid_project_packet::Owner>(),
    value:Frozen=default<Frozen>(),
    resolution:i64=0,associated:i64=0,
}
fn deinit(image:Image&) {
    if image.value.symbols.len!=0 {symbol_runs.free_slice(image.value.symbols);}
    if image.owner.slot!=0 {image.owner.deinit();}
}
fn read(bytes:const u8[:],path:const u8[:],source_bytes:u32)->Image,Error {
    var image=Image{};
    let owner,error=squid_project_packet::initOwner();
    if error!=ok {return image,error;}
    image.owner=owner;
    var r=Reader{bytes,owner};
    squid_project_packet::get(r,image.resolution);
    squid_project_packet::get(r,image.associated);
    var path_id:u32=0;
    var lengths:u32[:]=default<u32[:]>();
    var text:u8[:]=default<u8[:]>();
    squid_project_packet::get(r,path_id);
    squid_project_packet::get(r,lengths);
    squid_project_packet::get(r,text);
    if r.failure!=ok || path_id>=lengths.len {image.deinit();return Image{},Error.invalid_artifact;}
    let symbols=symbol_runs.alloc_slice(lengths.len);
    image.value.symbols=symbols;
    var offset:i64=0;
    for length,id in lengths {
        if length>text.len-offset {image.deinit();return Image{},Error.invalid_artifact;}
        symbols[id].text=text[offset..offset+length];
        offset+=length;
    }
    if offset!=text.len {image.deinit();return Image{},Error.invalid_artifact;}
    let modules,merr=squid_project_packet::allocate(owner,1,default<Module>());
    if merr!=ok {image.deinit();return Image{},merr;}
    image.value.modules=modules;
    let module .= modules[0];
    module.identity.prelude=true;
    module.identity.source_bytes=source_bytes;
    let name,nerr=squid_project_packet::allocate(owner,path.len,0 as u8);
    if nerr!=ok {image.deinit();return Image{},nerr;}
    name.move_from(path);
    module.identity.normalized_path=name;
    symbols[path_id].text=name;
    squid_project_packet::get(r,module.exports);
    fieldsOf(r,module.interface);
    fieldsOf(r,module.core);
    if r.failure!=ok || r.at!=bytes.len {image.deinit();return Image{},Error.invalid_artifact;}
    module.core.owner_id=squid_native::fresh_owner_id();
    module.core.types.owner_id=squid_native::fresh_owner_id();
    return image,ok;
}

// Modifications to the shipped source, custom preludes and projects with
// imports take the ordinary loader. Only an exact source match admits a seed.
fn loadEntry(entry:const u8[:],options:squid_reuse_project::Options,
             image:Image&,loaded:squid_reuse_project::Project&,embedded:const u8[:])->bool,Error {
    var inputs=squid_reuse_project::FileInputs{};
    var source:u8[>..<]=[];
    var path:u8[>..<]=[];
    let size=squid_native::prelude_image_size();
    if size==0 || inputs.canonical(options.prelude_path.value,path)!=ok ||
       inputs.read(path[..],options.max_source_bytes,source)!=ok || source.len==0 ||
       !squid_native::standard_prelude(source[0],source.len as u64) {return false,ok;}
    var seed,error=readInstalled(embedded,path[..],source.len as u32,size);
    if error!=ok {return false,error;}
    let project,failure=squid_reuse_project::loadCompiledReadOnly(entry,options,seed.value,inputs,true);
    if failure!=ok {seed.deinit();return false,ok;}
    image=seed;
    loaded=project;
    return true,ok;
}

fn readInstalled(embedded:const u8[:],path:const u8[:],source_bytes:u32,size:i64)->Image,Error {
    if embedded.len==size {return read(embedded,path,source_bytes);}
    var bytes:u8[>..]=[];
    bytes.resize(size,0);
    squid_native::prelude_image_copy(bytes[0]);
    return read(bytes[..],path,source_bytes);
}
