// SQUIDEP1 portable owners: no padding, pointers, capacities or solver caches.
namespace squid_reuse_dependency_format;
namespace err = squid_error;
import support.error;
import support.option;
import support.goosehash;
import support.native;
import support.bytes;
import .dependency_format_codecs;
import .dependency_format_owners;
import reuse.dependency_payload;
import reuse.frozen_dependency;
type Error=err::Error;
type Digest=u8[32];
let magic:const u8[:]="SQUIDEP1";
let version:u32=5;
let header_size:i64=212;
struct Key {compiler:Digest,settings:Digest,source:Digest,dependencies:Digest}
struct Limits {payload_bytes:i64=67108864,elements:i64=4194304,depth:i64=64}
struct Owned<T> {value:T,owner:Owner=Owner{}}
reusable[] var encoded_bytes:u8[>..]=[];
fn release(bytes:u8[:]) {if bytes.len!=0 {encoded_bytes.free_slice(bytes);}}
fn deinit<T>(self_:Owned<T>&) {self_.owner.deinit();self_=default<Owned<T>>();}
fn digest(bytes:const u8[:])->Digest {return squid_support_goosehash::hash256(bytes);}
fn inspectKey(bytes:const u8[:])->Key,Error {
 if bytes.len<header_size || bytes[..8]!=magic {return default<Key>(),Error.invalid_artifact;}var stored:u32=0;for index in 0..4 {stored|=(bytes[8+index] as u32)<<((index*8) as u32);}if stored!=version {return default<Key>(),Error.unsupported_version;}
 var result=default<Key>();var at:i64=44;const for <N,A> in fields<Key> {for index in 0..32 {result.A[index]=bytes[at+index];}at+=32;}return result,Error.none;
}
struct Encoder {image:bool=false,flat:i64=0,out:u8[:]=default<u8[:]>(),writing:bool=false,len:i64=0,limits:Limits=Limits{},remaining:i64=0}
fn append(self_:Encoder&,bytes:const u8[:])->Error {if self_.len>self_.limits.payload_bytes || bytes.len>self_.limits.payload_bytes-self_.len {return Error.artifact_limit;}if self_.writing {assert(self_.len<=self_.out.len && bytes.len<=self_.out.len-self_.len);if bytes.len>0 {squid_native::copy_u8(self_.out[self_.len],bytes[0],bytes.len as u64);}}self_.len+=bytes.len;return Error.none;}
fn integer(self_:Encoder&,number:u64,width:i64)->Error {var bytes:u8[8];assert(width>0 && width<=8);for index in width {bytes[index]=(number>>((index*8) as u32)) as! u8;}return self_.append(bytes[..width]);}
fn varint_(self_:Encoder&,number:u64)->Error {var data:u8[10];var length:i64=0;var rest=number;while rest>=0x80 {data[length]=(rest as! u8)|0x80;length++;rest>>=7;}data[length]=rest as! u8;return self_.append(data[..length+1]);}
fn depth(self_:Encoder&,depth:i64)->Error {if depth>self_.limits.depth {return Error.artifact_limit;}return Error.none;}
struct Decoder<O> {owner:O&,bytes:const u8[:],limits:Limits,remaining:i64,at:i64=0,mapping:u64=0,flat:i64=0,end:i64=0,trusted:bool=false}
fn take<O>(self_:Decoder<O>&,length:i64)->const u8[:],Error {if length<0 || self_.at>self_.bytes.len || length>self_.bytes.len-self_.at {return default<const u8[:]>(),Error.invalid_artifact;}let result=self_.bytes[self_.at..self_.at+length];self_.at+=length;return result,Error.none;}
fn integer<O>(self_:Decoder<O>&,width:i64)->u64,Error {let data,error=self_.take(width);if error!=Error.none {return 0,error;}var result:u64=0;for byte,index in data {result|=(byte as u64)<<((index*8) as u32);}return result,Error.none;}
fn varint_<O>(self_:Decoder<O>&)->u64,Error {
 var result:u64=0;var shift:u32=0;loop {if self_.at==self_.bytes.len || shift>63 {return 0,Error.invalid_artifact;}let byte=self_.bytes[self_.at];self_.at++;let bits=(byte&0x7f) as u64;if shift==63 && bits>1 {return 0,Error.invalid_artifact;}result|=bits<<shift;if (byte&0x80)==0 {if byte==0 && shift!=0 {return 0,Error.invalid_artifact;}return result,Error.none;}shift+=7;}
}
fn depth<O>(self_:Decoder<O>&,depth:i64)->Error {if depth>self_.limits.depth {return Error.artifact_limit;}return Error.none;}
fn zigzag(number:i64)->u64 {var sign:u64=0;if number<0 {sign=0xffffffffffffffff;}return ((number as! u64)<<1)^sign;}
fn unzigzag(raw:u64)->i64 {let half=(raw>>1) as i64;if (raw&1)!=0 {return -half-1;}return half;}
fn encode<T>(key:Key,value:T)->u8[:],Error {return encodeWithLimits(key,value,Limits{});}
fn encodeWithLimits<T>(key:Key,value:T,limits:Limits)->u8[:],Error {
 var counter=Encoder{limits:limits,remaining:limits.elements};let error=writeValue(counter,value,0);if error!=Error.none {return default<u8[:]>(),error;}if counter.len>0x7fffffffffffffff-header_size {return default<u8[:]>(),Error.artifact_limit;}
 let output=encoded_bytes.alloc_slice(header_size+counter.len);var published=false;
 var body=Encoder{out:output[header_size..],writing:true,limits:limits,remaining:limits.elements};let error=writeValue(body,value,0);if error!=Error.none {let __cleanup_result_1_0: u8[:] = default<u8[:]>(); let __cleanup_result_1_1: Error = error; {if !published {release(output);}} return __cleanup_result_1_0, __cleanup_result_1_1;}assert(body.len==counter.len);
 var header=Encoder{out:output[..header_size],writing:true,limits:Limits{payload_bytes:header_size},remaining:1024};let error=header.append(magic);if error!=Error.none {let __cleanup_result_2_0: u8[:] = default<u8[:]>(); let __cleanup_result_2_1: Error = error; {if !published {release(output);}} return __cleanup_result_2_0, __cleanup_result_2_1;}let error=header.integer(version as u64,4);if error!=Error.none {let __cleanup_result_3_0: u8[:] = default<u8[:]>(); let __cleanup_result_3_1: Error = error; {if !published {release(output);}} return __cleanup_result_3_0, __cleanup_result_3_1;}
 let schema_digest=schema(value);let error=writeValue(header,schema_digest,0);if error!=Error.none {let __cleanup_result_4_0: u8[:] = default<u8[:]>(); let __cleanup_result_4_1: Error = error; {if !published {release(output);}} return __cleanup_result_4_0, __cleanup_result_4_1;}let error=writeValue(header,key,0);if error!=Error.none {let __cleanup_result_5_0: u8[:] = default<u8[:]>(); let __cleanup_result_5_1: Error = error; {if !published {release(output);}} return __cleanup_result_5_0, __cleanup_result_5_1;}let error=header.integer(counter.len as u64,8);if error!=Error.none {let __cleanup_result_6_0: u8[:] = default<u8[:]>(); let __cleanup_result_6_1: Error = error; {if !published {release(output);}} return __cleanup_result_6_0, __cleanup_result_6_1;}let error=writeValue(header,digest(output[header_size..]),0);if error!=Error.none {let __cleanup_result_7_0: u8[:] = default<u8[:]>(); let __cleanup_result_7_1: Error = error; {if !published {release(output);}} return __cleanup_result_7_0, __cleanup_result_7_1;}assert(header.len==header_size);published=true;let __cleanup_result_8_0: u8[:] = output; let __cleanup_result_8_1: Error = Error.none; {if !published {release(output);}} return __cleanup_result_8_0, __cleanup_result_8_1;
 {if !published {release(output);}} }
fn decode<T>(bytes:const u8[:],expected:Key)->Owned<T>,Error {return decodeWithLimits<T>(bytes,expected,Limits{});}
fn decodeWithLimits<T>(bytes:const u8[:],expected:Key,limits:Limits)->Owned<T>,Error {
 let opened,error=initOwner();if error!=Error.none {return default<Owned<T>>(),error;}var owner=opened;let value,error=decodeInto<T,Owner>(owner,bytes,expected,limits);if error!=Error.none {owner.deinit();return default<Owned<T>>(),error;}return Owned<T>{value,owner},Error.none;
}
fn decodeInto<T,O>(owner:O&,bytes:const u8[:],expected:Key,limits:Limits=Limits{})->T,Error {
 if bytes.len<header_size || bytes[..8]!=magic {return default<T>(),Error.invalid_artifact;}let mark=owner.mark();var committed=false; var snapshot:u8[>..]=[];snapshot.append(bytes);
 var reader=Decoder<O>{owner:owner,bytes:snapshot,limits:limits,remaining:limits.elements,at:8,..};let stored_version,error=reader.integer(4);if error!=Error.none {let __cleanup_result_9_0: T = default<T>(); let __cleanup_result_9_1: Error = error; {if !committed {owner.rollback(mark);}} return __cleanup_result_9_0, __cleanup_result_9_1;}if stored_version!=version {let __cleanup_result_10_0: T = default<T>(); let __cleanup_result_10_1: Error = Error.unsupported_version; {if !committed {owner.rollback(mark);}} return __cleanup_result_10_0, __cleanup_result_10_1;}
 let stored_schema,error=readValue(reader,default<Digest>(),0);if error!=Error.none {let __cleanup_result_11_0: T = default<T>(); let __cleanup_result_11_1: Error = error; {if !committed {owner.rollback(mark);}} return __cleanup_result_11_0, __cleanup_result_11_1;}if stored_schema!=schema(default<T>()) {let __cleanup_result_12_0: T = default<T>(); let __cleanup_result_12_1: Error = Error.schema_mismatch; {if !committed {owner.rollback(mark);}} return __cleanup_result_12_0, __cleanup_result_12_1;}
 let stored,error=readValue(reader,default<Key>(),0);if error!=Error.none {let __cleanup_result_13_0: T = default<T>(); let __cleanup_result_13_1: Error = error; {if !committed {owner.rollback(mark);}} return __cleanup_result_13_0, __cleanup_result_13_1;}const for <N,A> in fields<Key> {if stored.A!=expected.A {let __cleanup_result_14_0: T = default<T>(); let __cleanup_result_14_1: Error = Error.stale_artifact; {if !committed {owner.rollback(mark);}} return __cleanup_result_14_0, __cleanup_result_14_1;}}
 let size,error=reader.integer(8);if error!=Error.none {let __cleanup_result_15_0: T = default<T>(); let __cleanup_result_15_1: Error = error; {if !committed {owner.rollback(mark);}} return __cleanup_result_15_0, __cleanup_result_15_1;}let checksum,error=readValue(reader,default<Digest>(),0);if error!=Error.none {let __cleanup_result_16_0: T = default<T>(); let __cleanup_result_16_1: Error = error; {if !committed {owner.rollback(mark);}} return __cleanup_result_16_0, __cleanup_result_16_1;}
 if limits.payload_bytes<0 || size>limits.payload_bytes as u64 {let __cleanup_result_17_0: T = default<T>(); let __cleanup_result_17_1: Error = Error.artifact_limit; {if !committed {owner.rollback(mark);}} return __cleanup_result_17_0, __cleanup_result_17_1;}if size!=(snapshot.len-header_size) as u64 {let __cleanup_result_18_0: T = default<T>(); let __cleanup_result_18_1: Error = Error.invalid_artifact; {if !committed {owner.rollback(mark);}} return __cleanup_result_18_0, __cleanup_result_18_1;}if checksum!=digest(snapshot[header_size..]) {let __cleanup_result_19_0: T = default<T>(); let __cleanup_result_19_1: Error = Error.invalid_artifact; {if !committed {owner.rollback(mark);}} return __cleanup_result_19_0, __cleanup_result_19_1;}
 reader.remaining=limits.elements;let value,error=readValue(reader,default<T>(),0);if error!=Error.none {let __cleanup_result_20_0: T = default<T>(); let __cleanup_result_20_1: Error = error; {if !committed {owner.rollback(mark);}} return __cleanup_result_20_0, __cleanup_result_20_1;}if reader.at!=snapshot.len {let __cleanup_result_21_0: T = default<T>(); let __cleanup_result_21_1: Error = Error.invalid_artifact; {if !committed {owner.rollback(mark);}} return __cleanup_result_21_0, __cleanup_result_21_1;}committed=true;let __cleanup_result_22_0: T = value; let __cleanup_result_22_1: Error = Error.none; {if !committed {owner.rollback(mark);}} return __cleanup_result_22_0, __cleanup_result_22_1;
 {if !committed {owner.rollback(mark);}} }
// Source-authored concrete metadata preserves the native type spellings, enum
// values and wire fields. Runtime reflection never hashes Goose owner metadata.
fn schema<T>(value:T)->Digest {var hasher=squid_support_goosehash::init256();describe(hasher,value);return squid_support_goosehash::final(hasher);}

fn decodeWithOwner<T>(owner:Owner&,bytes:const u8[:],expected:Key,limits:Limits=Limits{})->T,Error {return decodeInto<T,Owner>(owner,bytes,expected,limits);}
fn decodeWithOwner<T>(owner:squid_reuse_dependency_payload::Owner&,bytes:const u8[:],expected:Key,limits:Limits=Limits{})->T,Error {return decodeInto<T,squid_reuse_dependency_payload::Owner>(owner,bytes,expected,limits);}
fn decodeWithOwner<T,O>(owner:O&,bytes:const u8[:],expected:Key,limits:Limits=Limits{})->T,Error {return decodeInto<T,O>(owner,bytes,expected,limits);}

// Private, compiler-local image. Only the producer's validated Frozen value
// can populate this cache. Never select this decoder from a wire format bit.
type Library=squid_reuse_frozen_dependency::FrozenDependency;
let image_limit:i64=134217728;
// Metadata length and checksum, bundle length and checksum, metadata,
// flat tables in traversal order, then the exact portable file. Table
// checksums live in the metadata and are verified before using typed values.
let image_header:i64=32;
fn appendFlat(writer:Encoder&,raw:const u8[:])->Error {
    if raw.len==0 {return Error.none;}
    if raw.len>writer.limits.payload_bytes-writer.flat {return Error.artifact_limit;}
    var checksum:u64=0;
    if writer.writing {
        checksum=squid_support_goosehash::hash64(0,raw);
        assert(raw.len<=writer.out.len-writer.flat);
        squid_native::copy_u8(writer.out[writer.flat],raw[0],raw.len as u64);
    }
    writer.flat+=raw.len;
    return writer.integer(checksum,8);
}
fn readFlat<T,O>(reader:Decoder<O>&,count:i64)->T[:],Error {
    if count==0 {return default<T[:]>(),Error.none;}
    var sample:T[1]=[default<T>()];
    let width=bytes_of(sample[..]).len;
    if width<=0 || count>(reader.end-reader.flat)/width {return default<T[:]>(),Error.invalid_artifact;}
    let checksum,error=reader.integer(8);
    if error!=Error.none {return default<T[:]>(),error;}
    let run,error=allocateDecoded<T>(reader.owner,count);
    if error!=Error.none {return default<T[:]>(),error;}
    let dst=bytes_of(run);
    squid_native::copy_library(reader.mapping,reader.flat as u64,dst[0],dst.len as u64);
    reader.flat+=dst.len;
    if !reader.trusted && checksum!=squid_support_goosehash::hash64(0,dst) {return default<T[:]>(),Error.invalid_artifact;}
    return run,Error.none;
}
// Choose a slot with two bits from the portable payload checksum.
// A hit requires byte equality with the entire portable file.
fn imagePath(bundle:const u8[:],create:bool,path:u8[>..<]&,shared:bool)->bool {
    let cache="SQUID_CACHE_DIR\0";
    if squid_native::environment_size(cache[0])<=0 {return false;}
    path.resize(4096,0);
    let len=squid_native::project_cache_dir(path[0],4096,create);
    if len<=0 {return false;}
    path.resize(len);
    if shared {path.append("/shared-");} else {path.append("/library-");}
    let digits="0123456789abcdef";
    path.push(digits[bundle[header_size-1]&3]);
    return true;
}
fn encodeImage(bundle:const u8[:],value:Library,path:u8[>..<]&,shared:bool=false)->u8[:] {
    if !imagePath(bundle,true,path,shared) {return default<u8[:]>();}
    let limits=Limits{payload_bytes:image_limit-image_header-bundle.len,..};
    var counter=Encoder{image:true,limits:limits,remaining:limits.elements,..};
    if writeValue(counter,value,0)!=Error.none {return default<u8[:]>();}
    if counter.flat>limits.payload_bytes-counter.len {return default<u8[:]>();}
    let start=image_header+counter.len;
    let end=start+counter.flat;
    let output=encoded_bytes.alloc_slice(end+bundle.len);
    var writer=Encoder{image:true,flat:counter.len,out:output[image_header..end],writing:true,limits:limits,remaining:limits.elements,..};
    if writeValue(writer,value,0)!=Error.none || writer.len!=counter.len || writer.flat!=writer.out.len {
        release(output);
        return default<u8[:]>();
    }
    squid_bytes::put_u64(output,0,start as u64);
    squid_bytes::put_u64(output,16,bundle.len as u64);
    squid_bytes::put_u64(output,24,squid_support_goosehash::hash64(0,bundle));
    squid_native::copy_u8(output[end],bundle[0],bundle.len as u64);
    squid_bytes::put_u64(output,8,squid_support_goosehash::hash64(0,output[16..start]));
    return output;
}
fn decodeImage(owner:squid_reuse_dependency_payload::Owner&,bundle:const u8[:],mapping:u64,size:i64)->Library,Error {
    var header:u8[32]=[0;32];
    squid_native::copy_library(mapping,0,header[0],image_header as u64);
    let start=squid_bytes::get_u64(header,0);
    let end=size-bundle.len;
    if end<image_header || start<image_header as u64 || start>end as u64 ||
       squid_bytes::get_u64(header,16)!=bundle.len as u64 ||
       !squid_native::equal_library(mapping,end as u64,bundle[0],bundle.len as u64) ||
       squid_bytes::get_u64(header,24)!=squid_support_goosehash::hash64(0,bundle) {
        return default<Library>(),Error.invalid_artifact;
    }
    let metadata=encoded_bytes.alloc_slice(start as i64-16);
    squid_native::copy_library(mapping,16,metadata[0],metadata.len as u64);
    if squid_bytes::get_u64(header,8)!=squid_support_goosehash::hash64(0,metadata) {
        release(metadata);
        return default<Library>(),Error.invalid_artifact;
    }
    let limits=Limits{payload_bytes:image_limit-image_header,..};
    let mark=owner.mark();
    var reader=Decoder<squid_reuse_dependency_payload::Owner>{owner:owner,bytes:metadata,limits:limits,remaining:limits.elements,at:16,mapping:mapping,flat:start as i64,end:end,..};
    let value,error=readValue(reader,default<Library>(),0);
    let complete=reader.at==metadata.len && reader.flat==end;
    release(metadata);
    if error!=Error.none || !complete {
        owner.rollback(mark);
        return default<Library>(),Error.invalid_artifact;
    }
    return value,Error.none;
}
fn loadImage(owner:squid_reuse_dependency_payload::Owner&,bundle:const u8[:],shared:bool=false)->Library,bool {
    var path:u8[>..<]=[];
    if !imagePath(bundle,false,path,shared) {return default<Library>(),false;}
    path.push(0);
    var size:i64=0;
    let fd=squid_native::open_regular_nofollow_sized(path[0],image_limit as u64,size);
    if fd<0 {return default<Library>(),false;}
    var mapping:u64=0;
    if size>=image_header {mapping=squid_native::map_library(fd,size as u64);}
    squid_native::close(fd);
    if mapping==0 {return default<Library>(),false;}
    let value,error=decodeImage(owner,bundle,mapping,size);
    squid_native::unmap_library(mapping,size as u64);
    return value,error==Error.none;
}

// Per-module indexed private shared image. Avoids decoding, hashing, or
// interning symbols for modules not imported by the consumer build.
let shared_magic:const u8[:]="SQSHD1\0\0";
let shared_header:i64=48;

fn encodeSharedImage(bundle:const u8[:],value:Library,path:u8[>..<]&)->u8[:] {
    if !imagePath(bundle,true,path,true) {return default<u8[:]>();}
    if value.modules.len>0xffffffff || value.symbols.len>0xffffffff {return default<u8[:]>();}
    let payload_budget=image_limit-shared_header-bundle.len;
    if payload_budget<=0 {return default<u8[:]>();}
    var dir:u8[>..<]=[];
    let w=squid_bytes::Writer{dir};
    var prelude_mod:u32=0;
    for module,i in value.modules {
        if module.identity.prelude {prelude_mod=(i+1) as u32;break;}
    }
    w.write_u32(prelude_mod);
    w.write_u32(0); // sym_off_pos (relative to header offset 24)
    w.write_u32(0); // sym_text_pos (relative to header offset 24)
    var patch_at:i64[>..]=[];
    var meta_lens:i64[>..]=[];
    var flat_lens:i64[>..]=[];
    var total_payload:i64=0;
    let limits=Limits{payload_bytes:payload_budget,..};
    for module in value.modules {
        let has_payload=module.core.unit!=0;
        var flags:u8=0;
        if module.identity.prelude {flags|=1;}
        if module.implicit_prelude {flags|=2;}
        if has_payload {flags|=4;}
        w.write_u8(flags);
        w.write_u32(module.identity.source_bytes);
        w.write(module.identity.source_digest[..]);
        w.write_u64(module.resolution_used);
        w.write_u64(module.associated_used);
        patch_at.push(dir.len);
        w.write_u32(0); // payload_start
        w.write_u32(0); // payload_flat
        w.write_u32(0); // payload_end
        w.write_u64(0); // meta_hash64
        w.write_u32(module.identity.normalized_path.len as u32);
        w.write(module.identity.normalized_path);
        w.write_u32(module.source_imports.len as u32);
        for imp in module.source_imports {
            w.write_u32(imp.target);
            w.write_u32(imp.path.len as u32);
            w.write(imp.path);
        }
        if has_payload {
            var counter=Encoder{image:true,limits:limits,remaining:limits.elements,..};
            if writeValue(counter,module,0)!=Error.none {return default<u8[:]>();}
            if counter.len>payload_budget-total_payload || counter.flat>payload_budget-total_payload-counter.len {
                return default<u8[:]>();
            }
            meta_lens.push(counter.len);
            flat_lens.push(counter.flat);
            total_payload+=counter.len+counter.flat;
        } else {
            meta_lens.push(0);
            flat_lens.push(0);
        }
    }
    let sym_off_pos=24+dir.len;
    var sym_cursor:u64=0;
    w.write_u32(0);
    for sym in value.symbols {
        if sym.text.len as u64>0xffffffff-sym_cursor {return default<u8[:]>();}
        sym_cursor+=sym.text.len as u64;
        w.write_u32(sym_cursor as u32);
    }
    let sym_text_pos=24+dir.len;
    for sym in value.symbols {
        if sym.text.len!=0 {w.write(sym.text);}
    }
    if sym_off_pos>0xffffffff || sym_text_pos>0xffffffff {return default<u8[:]>();}
    squid_bytes::put_u32(dir[..],4,sym_off_pos as u32);
    squid_bytes::put_u32(dir[..],8,sym_text_pos as u32);
    let dir_end=shared_header+dir.len;
    if dir.len>payload_budget || total_payload>payload_budget-dir.len {return default<u8[:]>();}
    let bundle_off=dir_end+total_payload;
    if bundle_off>0xffffffff {return default<u8[:]>();}
    let output=encoded_bytes.alloc_slice(bundle_off+bundle.len);
    var cursor=dir_end;
    for module,i in value.modules {
        if module.core.unit==0 {continue;}
        let mlen=meta_lens[i];
        let flen=flat_lens[i];
        let start=cursor;
        let flat=start+mlen;
        let end=flat+flen;
        var writer=Encoder{image:true,flat:mlen,out:output[start..end],writing:true,limits:limits,remaining:limits.elements,..};
        if writeValue(writer,module,0)!=Error.none || writer.len!=mlen || writer.flat!=mlen+flen {
            release(output);
            return default<u8[:]>();
        }
        let mhash=squid_support_goosehash::hash64(0,output[start..flat]);
        let pat=patch_at[i];
        squid_bytes::put_u32(dir[..],pat,start as u32);
        squid_bytes::put_u32(dir[..],pat+4,flat as u32);
        squid_bytes::put_u32(dir[..],pat+8,end as u32);
        squid_bytes::put_u64(dir[..],pat+12,mhash);
        cursor=end;
    }
    assert(cursor==bundle_off);
    output[..8].move_from(shared_magic);
    squid_bytes::put_u64(output,8,dir_end as u64);
    squid_bytes::put_u64(output,24,bundle.len as u64);
    squid_bytes::put_u64(output,32,squid_support_goosehash::hash64(0,bundle));
    squid_bytes::put_u32(output,40,value.modules.len as u32);
    squid_bytes::put_u32(output,44,value.symbols.len as u32);
    if dir.len!=0 {squid_native::copy_u8(output[shared_header],dir[0],dir.len as u64);}
    squid_bytes::put_u64(output,16,squid_support_goosehash::hash64(0,output[24..dir_end]));
    if bundle.len!=0 {squid_native::copy_u8(output[bundle_off],bundle[0],bundle.len as u64);}
    return output;
}

fn openSharedImage(bundle:const u8[:],mapping_out:u64&,size_out:i64&,bundle_off_out:i64&,dir_out:u8[>..]&)->bool {
    var path:u8[>..<]=[];
    if !imagePath(bundle,false,path,true) {return false;}
    path.push(0);
    var size:i64=0;
    let fd=squid_native::open_regular_nofollow_sized(path[0],image_limit as u64,size);
    if fd<0 {return false;}
    var mapping:u64=0;
    if size>=shared_header+12+bundle.len {mapping=squid_native::map_library(fd,size as u64);}
    squid_native::close(fd);
    if mapping==0 {return false;}
    var header:u8[48]=[0;48];
    squid_native::copy_library(mapping,0,header[0],shared_header as u64);
    let dir_end=squid_bytes::get_u64(header,8) as i64;
    let dir_hash=squid_bytes::get_u64(header,16);
    let blen=squid_bytes::get_u64(header,24);
    let bhash=squid_bytes::get_u64(header,32);
    let bundle_off=size-bundle.len;
    if header[..8]!=shared_magic ||
       dir_end<shared_header+12 || dir_end>bundle_off ||
       blen!=bundle.len as u64 ||
       bhash!=squid_support_goosehash::hash64(0,bundle) ||
       !squid_native::equal_library(mapping,bundle_off as u64,bundle[0],bundle.len as u64) {
        squid_native::unmap_library(mapping,size as u64);
        return false;
    }
    let dir_len=dir_end-24;
    dir_out.resize(dir_len,0);
    squid_native::copy_library(mapping,24,dir_out[0],dir_len as u64);
    if dir_hash!=squid_support_goosehash::hash64(0,dir_out[..]) {
        squid_native::unmap_library(mapping,size as u64);
        return false;
    }
    mapping_out=mapping;
    size_out=size;
    bundle_off_out=bundle_off;
    return true;
}

fn openSharedImageMapped(bundle_header:const u8[:],bundle_map:u64,bundle_len:i64,
                         mapping_out:u64&,size_out:i64&,bundle_off_out:i64&,dir_out:u8[>..]&)->bool {
    if bundle_header.len<header_size || bundle_len<header_size {return false;}
    var path:u8[>..<]=[];
    if !imagePath(bundle_header,false,path,true) {return false;}
    path.push(0);
    var size:i64=0;
    let fd=squid_native::open_regular_nofollow_sized(path[0],image_limit as u64,size);
    if fd<0 {return false;}
    var mapping:u64=0;
    if size>=shared_header+12+bundle_len {mapping=squid_native::map_library(fd,size as u64);}
    squid_native::close(fd);
    if mapping==0 {return false;}
    var header:u8[48]=[0;48];
    squid_native::copy_library(mapping,0,header[0],shared_header as u64);
    let dir_end=squid_bytes::get_u64(header,8) as i64;
    let dir_hash=squid_bytes::get_u64(header,16);
    let blen=squid_bytes::get_u64(header,24);
    let bundle_off=size-bundle_len;
    if header[..8]!=shared_magic ||
       dir_end<shared_header+12 || dir_end>bundle_off ||
       blen!=bundle_len as u64 ||
       !squid_native::equal_mapped(mapping,bundle_off as u64,bundle_map,0,bundle_len as u64) {
        squid_native::unmap_library(mapping,size as u64);
        return false;
    }
    let dir_len=dir_end-24;
    dir_out.resize(dir_len,0);
    squid_native::copy_library(mapping,24,dir_out[0],dir_len as u64);
    if dir_hash!=squid_support_goosehash::hash64(0,dir_out[..]) {
        squid_native::unmap_library(mapping,size as u64);
        return false;
    }
    mapping_out=mapping;
    size_out=size;
    bundle_off_out=bundle_off;
    return true;
}

fn decodeSharedModule(owner:squid_reuse_dependency_payload::Owner&,mapping:u64,bundle_off:i64,
                      start:i64,flat:i64,end:i64,meta_hash:u64)->squid_reuse_frozen_dependency::Module,Error {
    if start<shared_header || flat<start || end<flat || end>bundle_off || flat-start>image_limit {
        return default<squid_reuse_frozen_dependency::Module>(),Error.invalid_artifact;
    }
    let data=encoded_bytes.alloc_slice(flat-start);
    squid_native::copy_library(mapping,start as u64,data[0],data.len as u64);
    if meta_hash!=squid_support_goosehash::hash64(0,data) {
        release(data);
        return default<squid_reuse_frozen_dependency::Module>(),Error.invalid_artifact;
    }
    let limits=Limits{payload_bytes:image_limit-shared_header,..};
    let mark=owner.mark();
    var reader=Decoder<squid_reuse_dependency_payload::Owner>{owner:owner,bytes:data,limits:limits,remaining:limits.elements,mapping:mapping,flat:flat,end:end,..};
    let value,error=readValue(reader,default<squid_reuse_frozen_dependency::Module>(),0);
    let complete=reader.at==flat-start && reader.flat==end;
    release(data);
    if error!=Error.none || !complete {
        owner.rollback(mark);
        return default<squid_reuse_frozen_dependency::Module>(),Error.invalid_artifact;
    }
    return value,Error.none;
}
