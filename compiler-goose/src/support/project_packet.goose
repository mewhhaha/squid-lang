// Process-local project/check/lower wire images. Only typed data crosses this
// boundary; owner leases, callbacks and references are rebuilt in the child.
namespace squid_project_packet;
namespace core = squid_check_core;
namespace types = squid_check_types;
namespace err = squid_error;
namespace ast = squid_parse_ast;
namespace iface = squid_reuse_principal_interface;
import support.error;
import support.native;
import support.option;
import support.bytes;
import parse.ast;
import check.types;
import check.core;
import check.parameter_patterns;
import backend.opaque_storage;
import reuse.principal_interface;
import .project_packet_owners;
import .project_packet_codecs;
import .project_packet_contexts;
type Error=err::Error;
let limit:i64=536870912;
let element_limit:i64=67108864;
let depth_limit:i64=128;
struct Writer {output:u8[>..<]&,failure:Error=Error.none,depth:i64=0}
struct Reader {bytes:const u8[:],owner:Owner,at:i64=0,failure:Error=Error.none,remaining:i64=element_limit,depth:i64=0}
inline fn room(receiver:Writer&,amount:i64)->bool {if receiver.failure!=Error.none {return false;}if amount<0||receiver.output.len>limit||amount>limit-receiver.output.len {receiver.failure=Error.artifact_limit;return false;}return true;}
inline fn available(receiver:Reader&,amount:i64)->bool {if receiver.failure!=Error.none {return false;}if amount<0||receiver.at>receiver.bytes.len||amount>receiver.bytes.len-receiver.at {receiver.failure=Error.invalid_artifact;return false;}return true;}
inline fn enter(receiver:Writer&)->bool {if receiver.failure!=Error.none {return false;}if receiver.depth>=depth_limit {receiver.failure=Error.artifact_limit;return false;}receiver.depth++;return true;}
inline fn enter(receiver:Reader&)->bool {if receiver.failure!=Error.none {return false;}if receiver.depth>=depth_limit {receiver.failure=Error.artifact_limit;return false;}receiver.depth++;return true;}
fn put(receiver:Writer&,value:bool) {var bit:u8=0;if value {bit=1;}put(receiver,bit);}
fn get(receiver:Reader&,value:bool&) {var bit:u8=0;get(receiver,bit);if bit>1 {receiver.failure=Error.invalid_artifact;return;}value=bit==1;}
fn count(receiver:Writer&,length:i64) {if length<0||length>element_limit {receiver.failure=Error.artifact_limit;return;}put(receiver,length as u64);}
fn count(receiver:Reader&)->i64 {var length:u64=0;get(receiver,length);if receiver.failure!=Error.none {return 0;}if length>receiver.remaining as u64||length>(receiver.bytes.len-receiver.at) as u64 {receiver.failure=Error.artifact_limit;return 0;}receiver.remaining-=length as i64;return length as i64;}
fn put<T>(receiver:Writer&,value:const T[:]) {if !receiver.enter() {return;}count(receiver,value.len);for item in value {put(receiver,item);}receiver.depth--;}
fn get<T>(receiver:Reader&,value:T[:]& ) {if !receiver.enter() {return;}let length=count(receiver);if receiver.failure!=Error.none {receiver.depth--;return;}let run,error=allocate(receiver.owner,length,default<T>());if error!=Error.none {receiver.failure=error;receiver.depth--;return;}value=run;for &item in run {get(receiver,item);if receiver.failure!=Error.none {break;}}receiver.depth--;}
fn get<T>(receiver:Reader&,value:(const T[:])&) {var run:T[:]=default<T[:]>();get(receiver,run);value=run;}
fn put<T>(receiver:Writer&,value:squid_support::Option<T>) {put(receiver,value.present);if value.present {put(receiver,value.value);}}
fn get<T>(receiver:Reader&,value:squid_support::Option<T>&) {get(receiver,value.present);if receiver.failure!=Error.none {return;}if value.present {get(receiver,value.value);}}
fn putOptional<T>(receiver:Writer&,value:T?) {put(receiver,value!=null);if value {let item:T=value;put(receiver,item);}}
fn readOptional<T>(receiver:Reader&,witness:T)->T? {var present=false;get(receiver,present);if receiver.failure!=Error.none||!present {return null;}let run,error=allocate(receiver.owner,1,default<T>());if error!=Error.none {receiver.failure=error;return null;}get(receiver,run[0]);if receiver.failure!=Error.none {return null;}return run[0];}
fn put<K,V>(receiver:Writer&,value:dictionary_slot<K,V>) {put(receiver,value.tag);if value.tag!=0 {put(receiver,value.key);put(receiver,value.val);}}
fn get<K,V>(receiver:Reader&,value:dictionary_slot<K,V>&) {get(receiver,value.tag);if value.tag!=0 {get(receiver,value.key);get(receiver,value.val);}}

// A list is exactly two little-endian words. At the packet boundary the
// scalar codec can still complete the first word before the second fails.
fn put(writer: Writer&, value: types::List) {
    if !writer.enter() { return; }
    if writer.output.len <= limit - 8 {
        let words = (value.len as u64 << 32) | value.start;
        var bytes: u8[8] = [0; 8];
        for index in 8 { bytes[index] = (words >> (index * 8)) as! u8; }
        writer.output.append(bytes);
    } else {
        put(writer, value.start);
        put(writer, value.len);
    }
    writer.depth--;
}
fn get(reader: Reader&, value: types::List&) {
    if !reader.enter() { return; }
    if reader.at <= reader.bytes.len - 8 {
        let words = squid_bytes::get_u64(reader.bytes, reader.at);
        value.start = words as! u32;
        value.len = (words >> 32) as u32;
        reader.at += 8;
    } else {
        get(reader, value.start);
        get(reader, value.len);
    }
    reader.depth--;
}

// These regular arrays use Goose's verified flat image. The parent and fork
// use the same executable and allocator layout.
fn putFlat<T>(receiver:Writer&,values:const T[:]) {
    count(receiver,values.len);
    if values.len==0 {return;}
    let payload=bytes_of(values).len;
    var width:i64=1;
    var rest=payload;
    while rest>=128 {width++;rest>>=7;}
    let size=payload+width;
    if !receiver.room(8+size) {return;}
    put(receiver,size as u64);
    to_bytes(values,receiver.output);
}
fn getFlat<T>(receiver:Reader&,value:T[:]& ) {
    let length=count(receiver);
    if receiver.failure!=Error.none {return;}
    if length==0 {value=default<T[:]>();return;}
    var size:u64=0;
    get(receiver,size);
    if size>limit as u64 {receiver.failure=Error.invalid_artifact;return;}
    let bytes=size as i64;
    if !receiver.available(bytes) {return;}
    let end=receiver.at+bytes;
    let values,valid=from_bytes<T[>..]>(receiver.bytes[receiver.at..end]);
    if !valid || values.len!=length {receiver.failure=Error.invalid_artifact;return;}
    let run,error=allocate(receiver.owner,length,default<T>());
    if error!=Error.none {receiver.failure=error;return;}
    run.move_from(values[..]);
    value=run;
    receiver.at=end;
}
fn putRawFlat<T>(receiver:Writer&,values:const T[:]) {
    count(receiver,values.len);
    if values.len==0 {return;}
    let raw=bytes_of(values);
    if !receiver.room(raw.len) {return;}
    receiver.output.append(raw);
}
fn getRawFlat<T>(receiver:Reader&,value:T[:]&) {
    let length=count(receiver);
    if receiver.failure!=Error.none {return;}
    if length==0 {value=default<T[:]>();return;}
    var sample:T[1]=[default<T>()];
    let elem_size=bytes_of(sample[..]).len;
    if elem_size<=0 || length>limit/elem_size {receiver.failure=Error.artifact_limit;return;}
    let byte_len=length*elem_size;
    if !receiver.available(byte_len) {return;}
    let run,error=allocate(receiver.owner,length,default<T>());
    if error!=Error.none {receiver.failure=error;return;}
    let dst=bytes_of(run);
    assert(dst.len==byte_len);
    squid_native::copy_flat(dst[0],receiver.bytes[receiver.at],byte_len as u64);
    receiver.at+=byte_len;
    value=run;
}

// Direct byte and u32 slice codecs avoid temporary from_bytes allocations.
fn put(receiver:Writer&,values:const u8[:]) {
    count(receiver,values.len);
    if values.len==0 || !receiver.room(values.len) {return;}
    receiver.output.append(values);
}
fn get(receiver:Reader&,value:u8[:]&) {
    let length=count(receiver);
    if receiver.failure!=Error.none {return;}
    if length==0 {value=default<u8[:]>();return;}
    if !receiver.available(length) {return;}
    let run,error=allocate(receiver.owner,length,0 as u8);
    if error!=Error.none {receiver.failure=error;return;}
    run.move_from(receiver.bytes[receiver.at..receiver.at+length]);
    receiver.at+=length;
    value=run;
}
fn put(receiver:Writer&,values:const u32[:]) {
    count(receiver,values.len);
    if values.len==0 {return;}
    let raw=bytes_of(values);
    if !receiver.room(raw.len) {return;}
    receiver.output.append(raw);
}
fn get(receiver:Reader&,value:u32[:]&) {
    let length=count(receiver);
    if receiver.failure!=Error.none {return;}
    if length==0 {value=default<u32[:]>();return;}
    if length>limit/4 {receiver.failure=Error.artifact_limit;return;}
    let byte_len=length*4;
    if !receiver.available(byte_len) {return;}
    let run,error=allocate(receiver.owner,length,0 as u32);
    if error!=Error.none {receiver.failure=error;return;}
    squid_native::copy_u32(run[0],receiver.bytes[receiver.at],length as u64);
    receiver.at+=byte_len;
    value=run;
}
fn put(receiver:Writer&,values:const ast::Span[:]) {
    count(receiver,values.len);
    if values.len==0 {return;}
    let raw=bytes_of(values);
    if !receiver.room(raw.len) {return;}
    receiver.output.append(raw);
}
fn get(receiver:Reader&,value:ast::Span[:]&) {
    let length=count(receiver);
    if receiver.failure!=Error.none {return;}
    if length==0 {value=default<ast::Span[:]>();return;}
    if length>limit/8 {receiver.failure=Error.artifact_limit;return;}
    let byte_len=length*8;
    if !receiver.available(byte_len) {return;}
    let run,error=allocate(receiver.owner,length,default<ast::Span>());
    if error!=Error.none {receiver.failure=error;return;}
    assert(bytes_of(run).len==byte_len);
    squid_native::copy_u32(run[0].start,receiver.bytes[receiver.at],(length*2) as u64);
    receiver.at+=byte_len;
    value=run;
}
fn put(receiver:Writer&,values:const core::List[:]) {
    count(receiver,values.len);
    if values.len==0 {return;}
    let raw=bytes_of(values);
    if !receiver.room(raw.len) {return;}
    receiver.output.append(raw);
}
fn get(receiver:Reader&,value:core::List[:]&) {
    let length=count(receiver);
    if receiver.failure!=Error.none {return;}
    if length==0 {value=default<core::List[:]>();return;}
    if length>limit/8 {receiver.failure=Error.artifact_limit;return;}
    let byte_len=length*8;
    if !receiver.available(byte_len) {return;}
    let run,error=allocate(receiver.owner,length,default<core::List>());
    if error!=Error.none {receiver.failure=error;return;}
    assert(bytes_of(run).len==byte_len);
    squid_native::copy_u32(run[0].start,receiver.bytes[receiver.at],(length*2) as u64);
    receiver.at+=byte_len;
    value=run;
}
fn put(receiver:Writer&,values:const types::List[:]) {
    count(receiver,values.len);
    if values.len==0 {return;}
    let raw=bytes_of(values);
    if !receiver.room(raw.len) {return;}
    receiver.output.append(raw);
}
fn get(receiver:Reader&,value:types::List[:]&) {
    let length=count(receiver);
    if receiver.failure!=Error.none {return;}
    if length==0 {value=default<types::List[:]>();return;}
    if length>limit/8 {receiver.failure=Error.artifact_limit;return;}
    let byte_len=length*8;
    if !receiver.available(byte_len) {return;}
    let run,error=allocate(receiver.owner,length,default<types::List>());
    if error!=Error.none {receiver.failure=error;return;}
    assert(bytes_of(run).len==byte_len);
    squid_native::copy_u32(run[0].start,receiver.bytes[receiver.at],(length*2) as u64);
    receiver.at+=byte_len;
    value=run;
}
fn put(receiver:Writer&,values:const core::BindingRef[:]) {
    count(receiver,values.len);
    if values.len==0 {return;}
    let raw=bytes_of(values);
    if !receiver.room(raw.len) {return;}
    receiver.output.append(raw);
}
fn get(receiver:Reader&,value:core::BindingRef[:]&) {
    let length=count(receiver);
    if receiver.failure!=Error.none {return;}
    if length==0 {value=default<core::BindingRef[:]>();return;}
    if length>limit/8 {receiver.failure=Error.artifact_limit;return;}
    let byte_len=length*8;
    if !receiver.available(byte_len) {return;}
    let run,error=allocate(receiver.owner,length,default<core::BindingRef>());
    if error!=Error.none {receiver.failure=error;return;}
    assert(bytes_of(run).len==byte_len);
    squid_native::copy_u32(run[0].unit,receiver.bytes[receiver.at],(length*2) as u64);
    receiver.at+=byte_len;
    value=run;
}
fn put(receiver:Writer&,values:const core::CallInfo[:]) {
    count(receiver,values.len);
    if values.len==0 {return;}
    let raw=bytes_of(values);
    if !receiver.room(raw.len) {return;}
    receiver.output.append(raw);
}
fn get(receiver:Reader&,value:core::CallInfo[:]&) {
    let length=count(receiver);
    if receiver.failure!=Error.none {return;}
    if length==0 {value=default<core::CallInfo[:]>();return;}
    if length>limit/16 {receiver.failure=Error.artifact_limit;return;}
    let byte_len=length*16;
    if !receiver.available(byte_len) {return;}
    let run,error=allocate(receiver.owner,length,default<core::CallInfo>());
    if error!=Error.none {receiver.failure=error;return;}
    assert(bytes_of(run).len==byte_len);
    squid_native::copy_u32(run[0].target.unit,receiver.bytes[receiver.at],(length*4) as u64);
    receiver.at+=byte_len;
    value=run;
}
fn put(receiver:Writer&,values:const core::FieldName[:]) {
    count(receiver,values.len);
    if values.len==0 {return;}
    let raw=bytes_of(values);
    if !receiver.room(raw.len) {return;}
    receiver.output.append(raw);
}
fn get(receiver:Reader&,value:core::FieldName[:]&) {
    let length=count(receiver);
    if receiver.failure!=Error.none {return;}
    if length==0 {value=default<core::FieldName[:]>();return;}
    if length>limit/12 {receiver.failure=Error.artifact_limit;return;}
    let byte_len=length*12;
    if !receiver.available(byte_len) {return;}
    let run,error=allocate(receiver.owner,length,default<core::FieldName>());
    if error!=Error.none {receiver.failure=error;return;}
    assert(bytes_of(run).len==byte_len);
    squid_native::copy_u32(run[0].symbol,receiver.bytes[receiver.at],(length*3) as u64);
    receiver.at+=byte_len;
    value=run;
}
fn put(receiver:Writer&,values:const core::RuntimeName[:]) {
    count(receiver,values.len);
    if values.len==0 {return;}
    let raw=bytes_of(values);
    if !receiver.room(raw.len) {return;}
    receiver.output.append(raw);
}
fn get(receiver:Reader&,value:core::RuntimeName[:]&) {
    let length=count(receiver);
    if receiver.failure!=Error.none {return;}
    if length==0 {value=default<core::RuntimeName[:]>();return;}
    if length>limit/8 {receiver.failure=Error.artifact_limit;return;}
    let byte_len=length*8;
    if !receiver.available(byte_len) {return;}
    let run,error=allocate(receiver.owner,length,default<core::RuntimeName>());
    if error!=Error.none {receiver.failure=error;return;}
    assert(bytes_of(run).len==byte_len);
    squid_native::copy_u32(run[0].binding,receiver.bytes[receiver.at],(length*2) as u64);
    receiver.at+=byte_len;
    value=run;
}
fn put(receiver:Writer&,values:const core::Merge[:]) {
    count(receiver,values.len);
    if values.len==0 {return;}
    let raw=bytes_of(values);
    if !receiver.room(raw.len) {return;}
    receiver.output.append(raw);
}
fn get(receiver:Reader&,value:core::Merge[:]&) {
    let length=count(receiver);
    if receiver.failure!=Error.none {return;}
    if length==0 {value=default<core::Merge[:]>();return;}
    if length>limit/16 {receiver.failure=Error.artifact_limit;return;}
    let byte_len=length*16;
    if !receiver.available(byte_len) {return;}
    let run,error=allocate(receiver.owner,length,default<core::Merge>());
    if error!=Error.none {receiver.failure=error;return;}
    assert(bytes_of(run).len==byte_len);
    squid_native::copy_u32(run[0].node,receiver.bytes[receiver.at],(length*4) as u64);
    receiver.at+=byte_len;
    value=run;
}
fn put(receiver:Writer&,values:const core::LoopCarry[:]) {
    count(receiver,values.len);
    if values.len==0 {return;}
    let raw=bytes_of(values);
    if !receiver.room(raw.len) {return;}
    receiver.output.append(raw);
}
fn get(receiver:Reader&,value:core::LoopCarry[:]&) {
    let length=count(receiver);
    if receiver.failure!=Error.none {return;}
    if length==0 {value=default<core::LoopCarry[:]>();return;}
    if length>limit/16 {receiver.failure=Error.artifact_limit;return;}
    let byte_len=length*16;
    if !receiver.available(byte_len) {return;}
    let run,error=allocate(receiver.owner,length,default<core::LoopCarry>());
    if error!=Error.none {receiver.failure=error;return;}
    assert(bytes_of(run).len==byte_len);
    squid_native::copy_u32(run[0].incoming,receiver.bytes[receiver.at],(length*4) as u64);
    receiver.at+=byte_len;
    value=run;
}
fn put(receiver:Writer&,values:const core::ProjectionVariant[:]) {
    count(receiver,values.len);
    if values.len==0 {return;}
    let raw=bytes_of(values);
    if !receiver.room(raw.len) {return;}
    receiver.output.append(raw);
}
fn get(receiver:Reader&,value:core::ProjectionVariant[:]&) {
    let length=count(receiver);
    if receiver.failure!=Error.none {return;}
    if length==0 {value=default<core::ProjectionVariant[:]>();return;}
    if length>limit/8 {receiver.failure=Error.artifact_limit;return;}
    let byte_len=length*8;
    if !receiver.available(byte_len) {return;}
    let run,error=allocate(receiver.owner,length,default<core::ProjectionVariant>());
    if error!=Error.none {receiver.failure=error;return;}
    assert(bytes_of(run).len==byte_len);
    squid_native::copy_u32(run[0].tag,receiver.bytes[receiver.at],(length*2) as u64);
    receiver.at+=byte_len;
    value=run;
}
fn put(receiver:Writer&,values:const core::PatternRow[:]) {
    count(receiver,values.len);
    if values.len==0 {return;}
    let raw=bytes_of(values);
    if !receiver.room(raw.len) {return;}
    receiver.output.append(raw);
}
fn get(receiver:Reader&,value:core::PatternRow[:]&) {
    let length=count(receiver);
    if receiver.failure!=Error.none {return;}
    if length==0 {value=default<core::PatternRow[:]>();return;}
    if length>limit/8 {receiver.failure=Error.artifact_limit;return;}
    let byte_len=length*8;
    if !receiver.available(byte_len) {return;}
    let run,error=allocate(receiver.owner,length,default<core::PatternRow>());
    if error!=Error.none {receiver.failure=error;return;}
    assert(bytes_of(run).len==byte_len);
    squid_native::copy_u32(run[0].patterns.start,receiver.bytes[receiver.at],(length*2) as u64);
    receiver.at+=byte_len;
    value=run;
}
fn put(receiver:Writer&,values:const core::HandleEffects[:]) {
    count(receiver,values.len);
    if values.len==0 {return;}
    let raw=bytes_of(values);
    if !receiver.room(raw.len) {return;}
    receiver.output.append(raw);
}
fn get(receiver:Reader&,value:core::HandleEffects[:]&) {
    let length=count(receiver);
    if receiver.failure!=Error.none {return;}
    if length==0 {value=default<core::HandleEffects[:]>();return;}
    if length>limit/20 {receiver.failure=Error.artifact_limit;return;}
    let byte_len=length*20;
    if !receiver.available(byte_len) {return;}
    let run,error=allocate(receiver.owner,length,default<core::HandleEffects>());
    if error!=Error.none {receiver.failure=error;return;}
    assert(bytes_of(run).len==byte_len);
    squid_native::copy_u32(run[0].node,receiver.bytes[receiver.at],(length*5) as u64);
    receiver.at+=byte_len;
    value=run;
}

// Split execution Core wire layout:
//   [0..64]            prefix_len: u32, followed by 15 bulk table byte lengths (u32 each)
//   [64..64+prefix]    compact header (Core without bulk/stripped slices, constructors, metadata)
//   [64+prefix..end]   15 bulk flat tables concatenated raw for zero-double-copy persist_read_at.
let execution_core_header_bytes:i64=64;

fn writeU32LeAt(buf:u8[>..<]&,at:i64,v:u32) {
    buf[at]=v as! u8;
    buf[at+1]=(v>>8) as! u8;
    buf[at+2]=(v>>16) as! u8;
    buf[at+3]=(v>>24) as! u8;
}

fn appendExecutionTable<T>(writer:Writer&,values:const T[:])->u32,bool {
    if values.len==0 {return 0,true;}
    let raw=bytes_of(values);
    if raw.len>0xffffffff || !writer.room(raw.len) {return 0,false;}
    writer.output.append(raw);
    return raw.len as u32,true;
}

fn putExecutionCoreHeader(writer:Writer&,module:core::Module) {
    var header=module;
    header.constructors=default<core::Constructor[:]>();
    header.runtime_names=default<core::RuntimeName[:]>();
    header.source_names=default<core::RuntimeName[:]>();
    header.declaration_dependencies=default<core::DeclarationDependencies[:]>();
    header.dependency_references=default<core::BindingRef[:]>();
    header.dependency_members=default<core::DependencyMember[:]>();
    header.erased_declaration_references=default<core::ErasedDeclarationReference[:]>();
    // The 15 bulk tables are appended raw after the prefix.
    header.nodes=default<core::Node[:]>();
    header.spans=default<core::Span[:]>();
    header.extra=default<core::Id[:]>();
    header.bindings=default<core::Binding[:]>();
    header.bodies=default<core::Body[:]>();
    header.parameters=default<core::Parameter[:]>();
    header.references=default<core::BindingRef[:]>();
    header.calls=default<core::CallInfo[:]>();
    header.names=default<u8[:]>();
    header.types.nodes=default<const types::Node[:]>();
    header.types.extra=default<const types::Id[:]>();
    header.patterns=default<core::Pattern[:]>();
    header.obligations=default<core::Obligation[:]>();
    header.merges=default<core::Merge[:]>();
    header.merge_ranges=default<core::List[:]>();
    put(writer,header);
    count(writer,module.constructors.len);
    for c in module.constructors {
        if !writer.room(24) {return;}
        let u=c.identity.unit;let d=c.identity.decl;let n=c.nominal;let t=c.tag;let p=c.payload;let nm=c.name;
        var buf:u8[24]=[
            u as! u8,(u>>8) as! u8,(u>>16) as! u8,(u>>24) as! u8,
            d as! u8,(d>>8) as! u8,(d>>16) as! u8,(d>>24) as! u8,
            n as! u8,(n>>8) as! u8,(n>>16) as! u8,(n>>24) as! u8,
            t as! u8,(t>>8) as! u8,(t>>16) as! u8,(t>>24) as! u8,
            p as! u8,(p>>8) as! u8,(p>>16) as! u8,(p>>24) as! u8,
            nm as! u8,(nm>>8) as! u8,(nm>>16) as! u8,(nm>>24) as! u8,
        ];
        writer.output.append(buf);
        if u==module.unit {put(writer,c.scheme);}
    }
}

fn putExecutionCoreTables(writer:Writer&,module:core::Module) {
    if writer.failure!=Error.none {return;}
    let prefix_len=writer.output.len-execution_core_header_bytes;
    if prefix_len<0 || prefix_len>0xffffffff {writer.failure=Error.artifact_limit;return;}
    writeU32LeAt(writer.output,0,prefix_len as u32);
    var lens:u32[15]=[0;15];
    var ok=true;
    if ok {let l,s=appendExecutionTable(writer,module.nodes);lens[0]=l;ok=s;}
    if ok {let l,s=appendExecutionTable(writer,module.spans);lens[1]=l;ok=s;}
    if ok {let l,s=appendExecutionTable(writer,module.extra);lens[2]=l;ok=s;}
    if ok {let l,s=appendExecutionTable(writer,module.bindings);lens[3]=l;ok=s;}
    if ok {let l,s=appendExecutionTable(writer,module.bodies);lens[4]=l;ok=s;}
    if ok {let l,s=appendExecutionTable(writer,module.parameters);lens[5]=l;ok=s;}
    if ok {let l,s=appendExecutionTable(writer,module.references);lens[6]=l;ok=s;}
    if ok {let l,s=appendExecutionTable(writer,module.calls);lens[7]=l;ok=s;}
    if ok {let l,s=appendExecutionTable(writer,module.names);lens[8]=l;ok=s;}
    if ok {let l,s=appendExecutionTable(writer,module.types.nodes);lens[9]=l;ok=s;}
    if ok {let l,s=appendExecutionTable(writer,module.types.extra);lens[10]=l;ok=s;}
    if ok {let l,s=appendExecutionTable(writer,module.patterns);lens[11]=l;ok=s;}
    if ok {let l,s=appendExecutionTable(writer,module.obligations);lens[12]=l;ok=s;}
    if ok {let l,s=appendExecutionTable(writer,module.merges);lens[13]=l;ok=s;}
    if ok {let l,s=appendExecutionTable(writer,module.merge_ranges);lens[14]=l;ok=s;}
    if !ok {if writer.failure==Error.none {writer.failure=Error.artifact_limit;}return;}
    for i in 0..15 {writeU32LeAt(writer.output,4+i*4,lens[i]);}
}

fn getExecutionCoreHeader(reader:Reader&,module:core::Module&) {
    get(reader,module);
    if reader.failure!=Error.none {return;}
    if module.unit==0 || module.constructors.len!=0 {reader.failure=Error.invalid_artifact;return;}
    let length=count(reader);
    if reader.failure!=Error.none || !reader.available(length*24) {return;}
    let constructors,error=allocate(reader.owner,length,default<core::Constructor>());
    if error!=Error.none {reader.failure=error;return;}
    for &c in constructors {
        c=default<core::Constructor>();
        if !reader.available(24) {return;}
        let at=reader.at;
        c.identity.unit=squid_bytes::get_u32(reader.bytes,at);
        c.identity.decl=squid_bytes::get_u32(reader.bytes,at+4);
        c.nominal=squid_bytes::get_u32(reader.bytes,at+8);
        c.tag=squid_bytes::get_u32(reader.bytes,at+12);
        c.payload=squid_bytes::get_u32(reader.bytes,at+16);
        c.name=squid_bytes::get_u32(reader.bytes,at+20);
        reader.at=at+24;
        if c.identity.unit==module.unit {
            get(reader,c.scheme);
            if reader.failure!=Error.none {return;}
        }
    }
    module.constructors=constructors;
}

// Compact deterministic wire codec for persistent worker Interfaces (kind=1).
// Forwarded stubs for foreign nominals, constructors, contracts, and
// implementations carry ~100 bytes of zeroed lists each in raw struct form;
// packing them cuts IPC bytes while preserving exact lossless round-trip.
fn putPersistentInterface(writer:Writer&,iface:iface::Interface) {
    var header=iface;
    header.nominals=default<const iface::Nominal[:]>();
    header.constructors=default<const iface::Constructor[:]>();
    header.contracts=default<const iface::Contract[:]>();
    header.implementations=default<const iface::Implementation[:]>();
    put(writer,header);
    count(writer,iface.nominals.len);
    for n in iface.nominals {
        if n.identity.unit!=0 && n.identity.unit!=iface.unit && !n.is_opaque && n.alias==0 && n.declaration==0 &&
           n.parameters.len==0 && n.variables.len==0 && n.patterns.len==0 && n.parameter_names.len==0 && n.alias_rows.len==0 &&
           n.parameters.start==0 && n.variables.start==0 && n.patterns.start==0 && n.parameter_names.start==0 && n.alias_rows.start==0 {
            let has_storage=n.storage.kind!=squid_backend_opaque_storage::Kind.unknown || n.storage.parameter!=0 || n.storage.selector!=0 || n.storage.parts!=0;
            var flags:u8=0;
            if n.affine {flags|=1;}
            if n.has_usage {flags|=2;}
            if n.closed_storage {flags|=4;}
            if n.private {flags|=8;}
            if has_storage {flags|=16;}
            if !writer.room(23) {return;}
            let u=n.identity.unit;let d=n.identity.decl;let nm=n.name;let cs=n.constructors.start;let cl=n.constructors.len;
            var buf:u8[23]=[
                1 as u8,flags,n.packed_width,
                u as! u8,(u>>8) as! u8,(u>>16) as! u8,(u>>24) as! u8,
                d as! u8,(d>>8) as! u8,(d>>16) as! u8,(d>>24) as! u8,
                nm as! u8,(nm>>8) as! u8,(nm>>16) as! u8,(nm>>24) as! u8,
                cs as! u8,(cs>>8) as! u8,(cs>>16) as! u8,(cs>>24) as! u8,
                cl as! u8,(cl>>8) as! u8,(cl>>16) as! u8,(cl>>24) as! u8,
            ];
            writer.output.append(buf);
            if has_storage {put(writer,n.storage);}
        } else {
            put(writer,0 as u8);
            put(writer,n);
        }
    }
    count(writer,iface.constructors.len);
    for c in iface.constructors {
        if c.scheme.root==iface::forwarded_constructor && c.payload==0 && !c.deferred_result &&
           c.scheme.variables.len==0 && c.scheme.row_variables.len==0 && c.scheme.closed_rows.len==0 &&
           c.scheme.obligations.len==0 && c.scheme.generative.len==0 &&
           c.scheme.variables.start==0 && c.scheme.row_variables.start==0 && c.scheme.closed_rows.start==0 &&
           c.scheme.obligations.start==0 && c.scheme.generative.start==0 {
            var flags:u8=0;
            if c.private {flags|=1;}
            if c.declared_record {flags|=2;}
            if !writer.room(22) {return;}
            let u=c.identity.unit;let d=c.identity.decl;let no=c.nominal;let tg=c.tag;let nm=c.name;
            var buf:u8[22]=[
                1 as u8,flags,
                u as! u8,(u>>8) as! u8,(u>>16) as! u8,(u>>24) as! u8,
                d as! u8,(d>>8) as! u8,(d>>16) as! u8,(d>>24) as! u8,
                no as! u8,(no>>8) as! u8,(no>>16) as! u8,(no>>24) as! u8,
                tg as! u8,(tg>>8) as! u8,(tg>>16) as! u8,(tg>>24) as! u8,
                nm as! u8,(nm>>8) as! u8,(nm>>16) as! u8,(nm>>24) as! u8,
            ];
            writer.output.append(buf);
        } else {
            put(writer,0 as u8);
            put(writer,c);
        }
    }
    count(writer,iface.contracts.len);
    for c in iface.contracts {
        if c.declaration==iface::forwarded_constructor &&
           c.parameters.len==0 && c.variables.len==0 && c.patterns.len==0 && c.parameter_names.len==0 &&
           c.row_variables.len==0 && c.row_parameter_names.len==0 && c.row_parameters.len==0 &&
           c.predicates.len==0 && c.members.len==0 &&
           c.parameters.start==0 && c.variables.start==0 && c.patterns.start==0 && c.parameter_names.start==0 &&
           c.row_variables.start==0 && c.row_parameter_names.start==0 && c.row_parameters.start==0 &&
           c.predicates.start==0 && c.members.start==0 {
            var flags:u8=0;
            if c.private {flags|=1;}
            if c.requires_implementation {flags|=2;}
            if !writer.room(14) {return;}
            let u=c.identity.unit;let d=c.identity.decl;let nm=c.name;
            var buf:u8[14]=[
                1 as u8,flags,
                u as! u8,(u>>8) as! u8,(u>>16) as! u8,(u>>24) as! u8,
                d as! u8,(d>>8) as! u8,(d>>16) as! u8,(d>>24) as! u8,
                nm as! u8,(nm>>8) as! u8,(nm>>16) as! u8,(nm>>24) as! u8,
            ];
            writer.output.append(buf);
        } else {
            put(writer,0 as u8);
            put(writer,c);
        }
    }
    count(writer,iface.implementations.len);
    for im in iface.implementations {
        if im.declaration==iface::forwarded_constructor &&
           im.head.len==0 && im.variables.len==0 && im.parameter_names.len==0 &&
           im.row_variables.len==0 && im.row_parameter_names.len==0 && im.row_parameters.len==0 &&
           im.predicates.len==0 && im.members.len==0 &&
           im.head.start==0 && im.variables.start==0 && im.parameter_names.start==0 &&
           im.row_variables.start==0 && im.row_parameter_names.start==0 && im.row_parameters.start==0 &&
           im.predicates.start==0 && im.members.start==0 {
            var flags:u8=0;
            if im.private {flags|=1;}
            if im.origin_span.present {flags|=2;}
            if !writer.room(22) {return;}
            let u=im.identity.unit;let d=im.identity.decl;let nm=im.name;let cu=im.contract.unit;let cd=im.contract.decl;
            var buf:u8[22]=[
                1 as u8,flags,
                u as! u8,(u>>8) as! u8,(u>>16) as! u8,(u>>24) as! u8,
                d as! u8,(d>>8) as! u8,(d>>16) as! u8,(d>>24) as! u8,
                nm as! u8,(nm>>8) as! u8,(nm>>16) as! u8,(nm>>24) as! u8,
                cu as! u8,(cu>>8) as! u8,(cu>>16) as! u8,(cu>>24) as! u8,
                cd as! u8,(cd>>8) as! u8,(cd>>16) as! u8,(cd>>24) as! u8,
            ];
            writer.output.append(buf);
            if im.origin_span.present {
                if !writer.room(8) {return;}
                let sp=im.origin_span.value;
                var sbuf:u8[8]=[
                    sp.start as! u8,(sp.start>>8) as! u8,(sp.start>>16) as! u8,(sp.start>>24) as! u8,
                    sp.end as! u8,(sp.end>>8) as! u8,(sp.end>>16) as! u8,(sp.end>>24) as! u8,
                ];
                writer.output.append(sbuf);
            }
        } else {
            put(writer,0 as u8);
            put(writer,im);
        }
    }
}

fn getPersistentInterface(reader:Reader&,iface:iface::Interface&) {
    get(reader,iface);
    if reader.failure!=Error.none {return;}
    if iface.nominals.len!=0 || iface.constructors.len!=0 || iface.contracts.len!=0 || iface.implementations.len!=0 {
        reader.failure=Error.invalid_artifact;return;
    }
    let nom_len=count(reader);
    if reader.failure!=Error.none {return;}
    let nominals,e0=allocate(reader.owner,nom_len,default<iface::Nominal>());
    if e0!=Error.none {reader.failure=e0;return;}
    for &n in nominals {
        var kind:u8=0;get(reader,kind);
        if reader.failure!=Error.none {return;}
        if kind==1 {
            if !reader.available(22) {return;}
            let at=reader.at;
            let flags=reader.bytes[at];
            let pw=reader.bytes[at+1];
            n=default<iface::Nominal>();
            n.affine=(flags&1)!=0;
            n.has_usage=(flags&2)!=0;
            n.closed_storage=(flags&4)!=0;
            n.private=(flags&8)!=0;
            n.packed_width=pw;
            n.identity.unit=squid_bytes::get_u32(reader.bytes,at+2);
            n.identity.decl=squid_bytes::get_u32(reader.bytes,at+6);
            n.name=squid_bytes::get_u32(reader.bytes,at+10);
            n.constructors.start=squid_bytes::get_u32(reader.bytes,at+14);
            n.constructors.len=squid_bytes::get_u32(reader.bytes,at+18);
            reader.at=at+22;
            if (flags&16)!=0 {
                get(reader,n.storage);
                if reader.failure!=Error.none {return;}
            }
        } else if kind==0 {
            get(reader,n);
            if reader.failure!=Error.none {return;}
        } else {
            reader.failure=Error.invalid_artifact;return;
        }
    }
    iface.nominals=nominals;

    let ctor_len=count(reader);
    if reader.failure!=Error.none {return;}
    let constructors,e1=allocate(reader.owner,ctor_len,default<iface::Constructor>());
    if e1!=Error.none {reader.failure=e1;return;}
    for &c in constructors {
        var kind:u8=0;get(reader,kind);
        if reader.failure!=Error.none {return;}
        if kind==1 {
            if !reader.available(21) {return;}
            let at=reader.at;
            let flags=reader.bytes[at];
            c=default<iface::Constructor>();
            c.private=(flags&1)!=0;
            c.declared_record=(flags&2)!=0;
            c.identity.unit=squid_bytes::get_u32(reader.bytes,at+1);
            c.identity.decl=squid_bytes::get_u32(reader.bytes,at+5);
            c.nominal=squid_bytes::get_u32(reader.bytes,at+9);
            c.tag=squid_bytes::get_u32(reader.bytes,at+13);
            c.name=squid_bytes::get_u32(reader.bytes,at+17);
            c.scheme=types::Scheme{root:iface::forwarded_constructor,..};
            reader.at=at+21;
        } else if kind==0 {
            get(reader,c);
            if reader.failure!=Error.none {return;}
        } else {
            reader.failure=Error.invalid_artifact;return;
        }
    }
    iface.constructors=constructors;

    let ct_len=count(reader);
    if reader.failure!=Error.none {return;}
    let contracts,e2=allocate(reader.owner,ct_len,default<iface::Contract>());
    if e2!=Error.none {reader.failure=e2;return;}
    for &c in contracts {
        var kind:u8=0;get(reader,kind);
        if reader.failure!=Error.none {return;}
        if kind==1 {
            if !reader.available(13) {return;}
            let at=reader.at;
            let flags=reader.bytes[at];
            c=default<iface::Contract>();
            c.declaration=iface::forwarded_constructor;
            c.private=(flags&1)!=0;
            c.requires_implementation=(flags&2)!=0;
            c.identity.unit=squid_bytes::get_u32(reader.bytes,at+1);
            c.identity.decl=squid_bytes::get_u32(reader.bytes,at+5);
            c.name=squid_bytes::get_u32(reader.bytes,at+9);
            reader.at=at+13;
        } else if kind==0 {
            get(reader,c);
            if reader.failure!=Error.none {return;}
        } else {
            reader.failure=Error.invalid_artifact;return;
        }
    }
    iface.contracts=contracts;

    let im_len=count(reader);
    if reader.failure!=Error.none {return;}
    let implementations,e3=allocate(reader.owner,im_len,default<iface::Implementation>());
    if e3!=Error.none {reader.failure=e3;return;}
    for &im in implementations {
        var kind:u8=0;get(reader,kind);
        if reader.failure!=Error.none {return;}
        if kind==1 {
            if !reader.available(21) {return;}
            let at=reader.at;
            let flags=reader.bytes[at];
            im=default<iface::Implementation>();
            im.declaration=iface::forwarded_constructor;
            im.private=(flags&1)!=0;
            im.identity.unit=squid_bytes::get_u32(reader.bytes,at+1);
            im.identity.decl=squid_bytes::get_u32(reader.bytes,at+5);
            im.name=squid_bytes::get_u32(reader.bytes,at+9);
            im.contract.unit=squid_bytes::get_u32(reader.bytes,at+13);
            im.contract.decl=squid_bytes::get_u32(reader.bytes,at+17);
            reader.at=at+21;
            if (flags&2)!=0 {
                if !reader.available(8) {return;}
                let sat=reader.at;
                im.origin_span=squid_support::some(ast::Span{squid_bytes::get_u32(reader.bytes,sat),squid_bytes::get_u32(reader.bytes,sat+4)});
                reader.at=sat+8;
            }
        } else if kind==0 {
            get(reader,im);
            if reader.failure!=Error.none {return;}
        } else {
            reader.failure=Error.invalid_artifact;return;
        }
    }
    iface.implementations=implementations;
}

fn readPersistTable<T>(shared:u64,id:u32,kind:u32,at:i64&,total:i64,byte_len:i64,owner:Owner,witness:T)->T[:],Error {
    if byte_len==0 {return default<T[:]>(),Error.none;}
    if byte_len<0 || byte_len>total-at || byte_len>limit {return default<T[:]>(),Error.invalid_artifact;}
    var sample:T[1]=[witness];
    let elem_size=bytes_of(sample[..]).len;
    if elem_size<=0 || byte_len%elem_size!=0 {return default<T[:]>(),Error.invalid_artifact;}
    let count=byte_len/elem_size;
    if count>element_limit {return default<T[:]>(),Error.artifact_limit;}
    let run,error=allocate(owner,count,witness);
    if error!=Error.none {return default<T[:]>(),error;}
    let dst=bytes_of(run);
    assert(dst.len==byte_len);
    if !squid_native::persist_read_at(shared,id,kind,at as u64,dst[0],byte_len as u64) {return default<T[:]>(),Error.invalid_artifact;}
    at+=byte_len;
    return run,Error.none;
}

fn getExecutionCoreTablesFromPersist(shared:u64,id:u32,kind:u32,at:i64&,total:i64,lens:const i64[:],owner:Owner,module:core::Module&)->Error {
    let nodes,e0=readPersistTable(shared,id,kind,at,total,lens[0],owner,default<core::Node>());if e0!=Error.none {return e0;}module.nodes=nodes;
    let spans,e1=readPersistTable(shared,id,kind,at,total,lens[1],owner,default<core::Span>());if e1!=Error.none {return e1;}module.spans=spans;
    let extra,e2=readPersistTable(shared,id,kind,at,total,lens[2],owner,0 as u32);if e2!=Error.none {return e2;}module.extra=extra;
    let bindings,e3=readPersistTable(shared,id,kind,at,total,lens[3],owner,default<core::Binding>());if e3!=Error.none {return e3;}module.bindings=bindings;
    let bodies,e4=readPersistTable(shared,id,kind,at,total,lens[4],owner,default<core::Body>());if e4!=Error.none {return e4;}module.bodies=bodies;
    let parameters,e5=readPersistTable(shared,id,kind,at,total,lens[5],owner,default<core::Parameter>());if e5!=Error.none {return e5;}module.parameters=parameters;
    let references,e6=readPersistTable(shared,id,kind,at,total,lens[6],owner,default<core::BindingRef>());if e6!=Error.none {return e6;}module.references=references;
    let calls,e7=readPersistTable(shared,id,kind,at,total,lens[7],owner,default<core::CallInfo>());if e7!=Error.none {return e7;}module.calls=calls;
    let names,e8=readPersistTable(shared,id,kind,at,total,lens[8],owner,0 as u8);if e8!=Error.none {return e8;}module.names=names;
    let tnodes,e9=readPersistTable(shared,id,kind,at,total,lens[9],owner,default<types::Node>());if e9!=Error.none {return e9;}module.types.nodes=tnodes;
    let textra,e10=readPersistTable(shared,id,kind,at,total,lens[10],owner,0 as u32);if e10!=Error.none {return e10;}module.types.extra=textra;
    let patterns,e11=readPersistTable(shared,id,kind,at,total,lens[11],owner,default<core::Pattern>());if e11!=Error.none {return e11;}module.patterns=patterns;
    let obligations,e12=readPersistTable(shared,id,kind,at,total,lens[12],owner,default<core::Obligation>());if e12!=Error.none {return e12;}module.obligations=obligations;
    let merges,e13=readPersistTable(shared,id,kind,at,total,lens[13],owner,default<core::Merge>());if e13!=Error.none {return e13;}module.merges=merges;
    let merge_ranges,e14=readPersistTable(shared,id,kind,at,total,lens[14],owner,default<core::List>());if e14!=Error.none {return e14;}module.merge_ranges=merge_ranges;
    if at!=total {return Error.invalid_artifact;}
    return Error.none;
}

fn readBytesTable<T>(bytes:const u8[:],at:i64&,total:i64,byte_len:i64,owner:Owner,witness:T)->T[:],Error {
    if byte_len<0 || byte_len>total-at {return default<T[:]>(),Error.invalid_artifact;}
    if byte_len==0 {return default<T[:]>(),Error.none;}
    var sample:T[1]=[witness];
    let elem_size=bytes_of(sample[..]).len;
    if elem_size<=0 || byte_len%elem_size!=0 {return default<T[:]>(),Error.invalid_artifact;}
    let count=byte_len/elem_size;
    if count>element_limit {return default<T[:]>(),Error.artifact_limit;}
    let run,error=allocate(owner,count,witness);
    if error!=Error.none {return default<T[:]>(),error;}
    let dst=bytes_of(run);
    assert(dst.len==byte_len);
    squid_native::copy_flat(dst[0],bytes[at],byte_len as u64);
    at+=byte_len;
    return run,Error.none;
}

fn getExecutionCoreTablesFromBytes(bytes:const u8[:],at:i64&,total:i64,lens:const i64[:],owner:Owner,module:core::Module&)->Error {
    let nodes,e0=readBytesTable(bytes,at,total,lens[0],owner,default<core::Node>());if e0!=Error.none {return e0;}module.nodes=nodes;
    let spans,e1=readBytesTable(bytes,at,total,lens[1],owner,default<core::Span>());if e1!=Error.none {return e1;}module.spans=spans;
    let extra,e2=readBytesTable(bytes,at,total,lens[2],owner,0 as u32);if e2!=Error.none {return e2;}module.extra=extra;
    let bindings,e3=readBytesTable(bytes,at,total,lens[3],owner,default<core::Binding>());if e3!=Error.none {return e3;}module.bindings=bindings;
    let bodies,e4=readBytesTable(bytes,at,total,lens[4],owner,default<core::Body>());if e4!=Error.none {return e4;}module.bodies=bodies;
    let parameters,e5=readBytesTable(bytes,at,total,lens[5],owner,default<core::Parameter>());if e5!=Error.none {return e5;}module.parameters=parameters;
    let references,e6=readBytesTable(bytes,at,total,lens[6],owner,default<core::BindingRef>());if e6!=Error.none {return e6;}module.references=references;
    let calls,e7=readBytesTable(bytes,at,total,lens[7],owner,default<core::CallInfo>());if e7!=Error.none {return e7;}module.calls=calls;
    let names,e8=readBytesTable(bytes,at,total,lens[8],owner,0 as u8);if e8!=Error.none {return e8;}module.names=names;
    let tnodes,e9=readBytesTable(bytes,at,total,lens[9],owner,default<types::Node>());if e9!=Error.none {return e9;}module.types.nodes=tnodes;
    let textra,e10=readBytesTable(bytes,at,total,lens[10],owner,0 as u32);if e10!=Error.none {return e10;}module.types.extra=textra;
    let patterns,e11=readBytesTable(bytes,at,total,lens[11],owner,default<core::Pattern>());if e11!=Error.none {return e11;}module.patterns=patterns;
    let obligations,e12=readBytesTable(bytes,at,total,lens[12],owner,default<core::Obligation>());if e12!=Error.none {return e12;}module.obligations=obligations;
    let merges,e13=readBytesTable(bytes,at,total,lens[13],owner,default<core::Merge>());if e13!=Error.none {return e13;}module.merges=merges;
    let merge_ranges,e14=readBytesTable(bytes,at,total,lens[14],owner,default<core::List>());if e14!=Error.none {return e14;}module.merge_ranges=merge_ranges;
    if at!=total {return Error.invalid_artifact;}
    return Error.none;
}
