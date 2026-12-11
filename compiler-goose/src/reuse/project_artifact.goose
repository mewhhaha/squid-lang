// A successful fresh build can answer another process with the same inputs.
// Store only Wasm and the loader's observations. A miss always goes back
// through the normal project loader with an untouched revision snapshot.
namespace squid_reuse_project_server;
namespace inputs = squid_reuse_revision_inputs;
namespace hashes = squid_support_goosehash;
namespace deps = squid_reuse_dependency_cli;
namespace bytes = squid_bytes;
import .project_server;
import config_state;
import direct.writer;
import support.bytes;
import support.goosehash;

let artifact_limit:i64 = 33554432;
let manifest_limit:i64 = 2097152;
// Length + manifest checksum, compiler/settings key, Wasm checksum,
// four output counters, two table lengths, then the path records.
let key_at:i64 = 4+32;
let wasm_checksum_at:i64 = key_at+32;
let counters_at:i64 = wasm_checksum_at+8;
let counts_at:i64 = counters_at+4*4;
let records_at:i64 = counts_at+2*4;

fn artifactEligible(opened:const OpenProject&, assets:const squid_backend_native_assets::Candidate?) -> bool {
    if opened.core.units.len!=0 || opened.seed.present || opened.profile_trace ||
       squid_direct_writer::testModeEnabled() || squid_direct_writer::reportAllocEnabled() ||
       (assets && assets.tracks_inputs) {return false;}
    let cache="SQUID_CACHE_DIR\0";
    if squid_native::environment_size(cache[0])<=0 {return false;}
    for name in ["SQUID_NO_LSS\0","SQUID_LSS_TRACE\0","SQUID_EMIT_TRACE\0","SQUID_EXPLAIN_SHARING\0"] {
        if squid_native::environment_size(name[0])>=0 {return false;}
    }
    return true;
}

fn artifactKey(opened:const OpenProject&) -> Digest {
    var hash=hashes::init256();
    hash.update("squid-project-wasm-v1");
    hash.update(squid_config_state::configured_identity);
    hash.update(deps::settings(opened.options_owner.options()));
    deps::text(hash,opened.entry);
    hash.update([opened.policy.frontend_workers,opened.policy.semantic_workers]);
    return hash.final();
}

// Direct mapped slots bound disk use across projects and compiler updates.
// Collisions only replace entries. The entire key is checked on every read.
fn artifactPath(key:Digest, create:bool, path:u8[>..<]&) -> bool {
    path.resize(4096,0);
    let len=squid_native::project_cache_dir(path[0],4096,create);
    if len<=0 {return false;}
    path.resize(len);
    path.append("/build-");
    let digits="0123456789abcdef";
    path.push(digits[key[0]&15]);
    return true;
}

// The manifest starts with the key, output digest, output counters and two
// counts. Raw paths record symlink decisions. Canonical files record content
// digests, including generated modules supplied by the current asset session.
// Import selection itself is a pure function of settings and source text.
fn saveArtifact(key:Digest, snapshot:const inputs::Snapshot&, stats:BuildStats, wasm:const u8[:]) {
    if stats.sourceBytes<262144 || wasm.len<8 || wasm.len>artifact_limit {return;}
    let view=snapshot.view();
    if view.files.len!=stats.freshModules || view.paths.len==0 {return;}
    var path:u8[>..<]=[];
    if !artifactPath(key,true,path) {return;}
    var data:u8[>..<]=[];
    let writer=bytes::Writer{data};
    // Length and checksum of the manifest let a miss skip reading the Wasm.
    data.resize(key_at,0);
    data.append(key);
    writer.write_u64(hashes::hash64(0,wasm));
    for count in [stats.sourceBytes,stats.emittedFunctions,stats.sparksVectorized,stats.sparksScalarFallback,view.paths.len,view.files.len] {
        writer.write_u32(count as u32);
    }
    for table in [view.paths,view.files] {
        for item in table {
            let value=inputs::success(item.result);
            if !value.present || item.key.len>manifest_limit {return;}
            writer.write_u32(item.key.len as u32);
            data.append(item.key);
            data.append(hashes::hash256(value.value));
            if data.len>manifest_limit {return;}
        }
    }
    bytes::put_u32(data[..],0,data.len as u32);
    let checksum=hashes::hash256(data[key_at..]);
    data[4..key_at].move_from(checksum);
    data.append(wasm);
    let ignored=deps::publish(path[..],data[..]);
}

fn matchesArtifact(data:const u8[:], snapshot:inputs::Snapshot&) -> bool {
    var at=records_at;
    for table in 2 {
        let count=bytes::get_u32(data,counts_at+table*4);
        for index in count {
            if data.len-at<36 {return false;}
            let n=bytes::get_u32(data,at) as i64;
            at+=4;
            if n>data.len-at-32 {return false;}
            let path=data[at..at+n];
            at+=n;
            if !validPath(path) {return false;}
            var observed=default<const u8[:]>();
            var error=Error.none;
            if table==0 {observed,error=snapshot.canonical(path);}
            else {observed,error=snapshot.read(path);}
            if error!=Error.none {return false;}
            let digest=hashes::hash256(observed);
            if data[at..at+32]!=digest[..] {return false;}
            at+=32;
        }
    }
    return at==data.len;
}

fn readArtifact(reader:squid_io::Reader, size:i64, key:Digest, snapshot:inputs::Snapshot&, stats:BuildStats&, wasm:u8[>..]&) -> bool {
    var header:u8[36]=[0;36];
    if squid_io::read_all(reader,header[..])!=Error.none {return false;}
    let length=bytes::get_u32(header,0) as i64;
    if length<records_at || length>manifest_limit || size-length<8 || size-length>artifact_limit {return false;}
    var data:u8[>..<]=[];
    data.resize(length,0);
    if squid_io::read_all(reader,data[key_at..])!=Error.none || data[key_at..wasm_checksum_at]!=key[..] {return false;}
    let checksum=hashes::hash256(data[key_at..]);
    if header[4..]!=checksum[..] || !matchesArtifact(data[..],snapshot) {return false;}
    stats=BuildStats{
        artifactHit:true,sourceLoad:SourceLoad{sourceReads:snapshot.counts().source_reads,..},
        sourceBytes:bytes::get_u32(data,counters_at),cachedModules:bytes::get_u32(data,counts_at+4),
        emittedFunctions:bytes::get_u32(data,counters_at+4),
        sparksVectorized:bytes::get_u32(data,counters_at+8),sparksScalarFallback:bytes::get_u32(data,counters_at+12),
        ..
    };
    wasm.resize(size-length,0);
    if squid_io::read_all(reader,wasm[..])!=Error.none {return false;}
    return hashes::hash64(0,wasm[..])==bytes::get_u64(data,wasm_checksum_at);
}

fn loadArtifact(key:Digest, options:Options, sources:const Source[:], stats:BuildStats&, wasm:u8[>..]&) -> bool {
    var path:u8[>..<]=[];
    if !artifactPath(key,false,path) {return false;}
    path.push(0);
    var size:i64=0;
    let fd=squid_native::open_regular_nofollow_sized(path[0],(artifact_limit+manifest_limit) as u64,size);
    if fd<0 {return false;}
    var probe,error=inputs::initWithSources(options,sources);
    var hit=false;
    if error==Error.none {
        hit=readArtifact(squid_io::Reader{fd},size,key,probe,stats,wasm);
        probe.deinit();
    }
    let closed=squid_native::close(fd);
    return hit;
}
