// One owned project and serial build stream per child process. Each build
// resolves current inputs and emits a complete module.
// A revision is committed only after its complete reply has been encoded and
// bounded. Failure delivering a committed reply terminates this process.
namespace squid_reuse_project_server;
namespace err = squid_error;
namespace project = squid_reuse_project;
namespace opt = squid_support;
import std;
import json;
import reuse.project_frames;
import reuse.project;
import reuse.body_image;
import reuse.project_check;
import reuse.revision_inputs;
import reuse.source_overlays;
import reuse.partial_dependency;
import reuse.dependency_cli;
import reuse.dependency_consumer;
import reuse.dependency_project_loader;
import reuse.dependency_payload;
import reuse.frozen_dependency;
import reuse.editor_completion;
import reuse.editor_cache;
import driver.prelude_image;
import inference_limits;
import backend.native_assets;
import check.wire_schema;
import check.diagnostic_code;
import execution_policy;
import parse.ast;
import parse.lexer;
import phase_profile;
import support.error;
import support.option;
import support.native;
import support.io;
import support.json;
import support.json_adapters;
import .project_server_inputs;
import .project_server_build;
import .project_artifact;
import .project_server_check;
import .project_server_completion;
import .project_server_loop;
type Error=err::Error;
type Digest=u8[32];
type Text=opt::Option<const u8[:]>;
type Options=project::Options;
type Source=squid_reuse_source_overlays::Source;
type Emission=squid_reuse_partial_dependency::Result;
type Preparation=squid_reuse_partial_dependency::Preparation;
type Retained=squid_reuse_partial_dependency::Retained;
type Prepared=squid_reuse_partial_dependency::Prepared;
type Frozen=squid_reuse_frozen_dependency::FrozenDependency;
type OwnedFrozen=squid_reuse_dependency_payload::Owned<Frozen>;
type Owner=squid_reuse_dependency_payload::Owner;
type Writer=squid_json::Writer;
type Policy=squid_execution_policy::Policy;
let protocol_version:u32=1;
// Channel-local: a process permits one open and no reopening.
let epoch:const u8[:]="1";
enum RequestKind {open,build,close,complete,check}
struct SourceRange {path:const u8[:],start:u32,length:u32,deleted:bool=false}
// Pen forwards these from a program's settings. Byte budgets are positive
// multiples of 16 and the owner capacity is positive.
struct StorageBudgets {temporaryBytes:u32=1048576,growerBytes:u32=1048576,persistentBytes:u32=1048576,transportBytes:u32=2097152,ownerCapacity:u32=4096}
fn valid(self_:StorageBudgets)->bool {for value in [self_.temporaryBytes,self_.growerBytes,self_.persistentBytes,self_.transportBytes] {if value==0 || value%16!=0 {return false;}}return self_.ownerCapacity!=0;}
struct Request {
    kind:RequestKind,id:u32,snapshot:opt::Option<u32> =opt::none<u32>(),filename:Text=opt::none<const u8[:]>(),position:opt::Option<u32> =opt::none<u32>(),version:opt::Option<u32> =opt::none<u32>(),epoch:Text=opt::none<const u8[:]>(),revision:opt::Option<u64> =opt::none<u64>(),entry:Text=opt::none<const u8[:]>(),prelude:Text=opt::none<const u8[:]>(),stdRoot:Text=opt::none<const u8[:]>(),imports:const project::Alias[:]=default<const project::Alias[:]>(),dependencies:Text=opt::none<const u8[:]>(),
    profileBackend:bool=false,profileTrace:bool=false,lintCache:Text=opt::none<const u8[:]>(),
    // Accepted and validated; the direct backend lays out its own regions.
    storage:opt::Option<StorageBudgets> =opt::none<StorageBudgets>(),sources:const SourceRange[:]=default<const SourceRange[:]>(),nativeAssets:opt::Option<squid_backend_native_assets::Options> =opt::none<squid_backend_native_assets::Options>(),assetSources:const SourceRange[:]=default<const SourceRange[:]>(),
}
fn validPath(path:const u8[:])->bool {if path.len==0 {return false;}let drive=path.len>=3 && ((path[0]>='A' && path[0]<='Z') || (path[0]>='a' && path[0]<='z')) && path[1]==':' && (path[2]=='/' || path[2]=='\\');if path[0]!='/' && !drive {return false;}for byte in path {if byte==0 {return false;}}return true;}
fn utf8(bytes:const u8[:])->bool {var at:i64=0;while at<bytes.len {let width=squid_parse_lexer::utf8_width(bytes[at]);if width==0 || width>bytes.len-at {return false;}let point,error=squid_parse_lexer::decode_point(bytes[at..at+width]);if error!=Error.none {return false;}at+=width;}return true;}
fn sourceViews(ranges:const SourceRange[:],payload:const u8[:],result:Source[>..]&)->Error {return rangeViews(ranges,payload,0,true,result);}
// Only invocation-local headers borrow the live request; snapshots own their bytes.
fn rangeViews(ranges:const SourceRange[:],payload:const u8[:],start:i64,require_utf8:bool,result:Source[>..]&)->Error {
    assert(result.len==0);
    if ranges.len>4096 {return Error.source_limit;}if start<0 || start>payload.len {return Error.invalid_sources;}var end=start;for range in ranges {if !validPath(range.path) || range.start!=end || range.length>payload.len-end || (range.deleted && range.length!=0) {return Error.invalid_sources;}end+=range.length;if require_utf8 && !utf8(payload[range.start..end]) {return Error.invalid_sources;}}if end!=payload.len {return Error.invalid_sources;}
    for range in ranges {
        if range.deleted {result.push(Source{path:range.path,contents:opt::none<const u8[:]>()});}
        else {result.push(Source{path:range.path,contents:opt::Option<const u8[:]> {true,payload[range.start..range.start+range.length]}});}
    }
    return Error.none;
}
// Composition borrows byte payloads; the revision snapshot performs the owned copy.
fn composeSources(sources:const Source[:],assets:const squid_backend_native_assets::Candidate?,merged:Source[>..]&)->const Source[:] {
    if assets {
        merged.append(assets.sources.items);
        merged.append(sources);
        return merged[..];
    }
    return sources;
}
fn validateOpen(request:Request)->Options,Error {
    if request.lintCache.present && request.lintCache.value!="reuse" && request.lintCache.value!="refresh" {return Options{..},Error.invalid_open;}
    if !request.version.present || request.version.value!=protocol_version {return Options{..},Error.version_mismatch;}if request.storage.present && !request.storage.value.valid() {return Options{..},Error.invalid_open;}if !request.entry.present || !validPath(request.entry.value) || request.epoch.present || request.revision.present {return Options{..},Error.invalid_open;}
    for path in [request.prelude,request.stdRoot,request.dependencies] {if path.present && !validPath(path.value) {return Options{..},Error.invalid_open;}}
    for alias,index in request.imports {if alias.prefix.len==0 || alias.prefix[alias.prefix.len-1]!='/' || !validPath(alias.root) {return Options{..},Error.invalid_open;}for byte in alias.prefix {if byte==0 {return Options{..},Error.invalid_open;}}for old in request.imports[..index] {if old.prefix==alias.prefix {return Options{..},Error.invalid_open;}}}return Options{prelude_path:request.prelude,std_root:request.stdRoot,aliases:request.imports,..},Error.none;
}
// `seed` holds the checked modules of the open's dependency bundle, and
// `seed_settings` the settings key they were checked with. A build takes the
// modules whose sources are unchanged and checks the rest. `revisions` counts
// the successful builds so far; each one is a revision.
struct OpenProject {
    lint_cache:bool=false,lint_refresh:bool=false,lint_prefix:Digest=[0;32],
    profile_trace:bool=false,profile_backend:bool=false,entry:const u8[:]=default<const u8[:]>(),
    options_owner:squid_reuse_revision_inputs::Snapshot=squid_reuse_revision_inputs::Snapshot{..},
    seed:opt::Option<OwnedFrozen> =opt::none<OwnedFrozen>(),seed_settings:Digest=[0;32],
    assets:opt::Option<squid_backend_native_assets::Session> =opt::none<squid_backend_native_assets::Session>(),
    policy:Policy=Policy{..},revisions:u64=0,owner:Owner=Owner{..},
    checked:Retained=Retained{..},core:Prepared=Prepared{..},image:squid_reuse_body_image::Image=squid_reuse_body_image::Image{},
    editor_cache:squid_reuse_editor_cache::Cache=squid_reuse_editor_cache::Cache{},
}
fn deinit(self_:OpenProject&) {self_.editor_cache.deinit();self_.image.deinit();self_.core.deinit();self_.checked.deinit();if self_.seed.present {self_.seed.value.deinit();}if self_.assets.present {self_.assets.value.deinit();}self_.options_owner.deinit();self_.owner.deinit();self_=OpenProject{..};}
fn initOpen(request:Request,compiler:Digest,policy:Policy)->OpenProject,Error {
    let raw,error=validateOpen(request);if error!=Error.none {return OpenProject{..},error;}var result=OpenProject{lint_cache:request.lintCache.present,
        lint_refresh:request.lintCache.present && request.lintCache.value=="refresh",profile_trace:request.profileTrace,profile_backend:request.profileBackend,policy:policy,..};
    if request.nativeAssets.present {let assets,error=squid_backend_native_assets::init(request.nativeAssets.value);if error!=Error.none {result.deinit();return OpenProject{..},error;}result.assets=opt::some(assets);}
    let owner,error=squid_reuse_dependency_payload::init();if error!=Error.none {result.deinit();return OpenProject{..},error;}result.owner=owner;let entry,error=result.owner.copy(request.entry.value);if error!=Error.none {result.deinit();return OpenProject{..},error;}result.entry=entry;
    let options,error=squid_reuse_revision_inputs::init(raw);if error!=Error.none {result.deinit();return OpenProject{..},error;}result.options_owner=options;
    if request.dependencies.present {
        // Wire admission uses the artifact's canonical settings. Builds keep
        // the original absolute options and re-resolve them, so a retargeted
        // symlink stops the bundle's modules being taken.
        var canonical,error=squid_reuse_dependency_cli::initCanonical(raw);if error!=Error.none {result.deinit();return OpenProject{..},error;}let actual=canonical.view(raw);
        var files=project::FileInputs{..};var bytes:u8[>..<]=[];let error=files.read(request.dependencies.value,536870912,bytes);if error!=Error.none {canonical.deinit();result.deinit();return OpenProject{..},error;}
        var stats=squid_reuse_dependency_project_loader::Stats{..};result.seed_settings=squid_reuse_dependency_cli::settings(actual);let seed,error=squid_reuse_dependency_project_loader::load(files,bytes[..],compiler,result.seed_settings,actual,stats);canonical.deinit();if error!=Error.none {result.deinit();return OpenProject{..},error;}result.seed=opt::some(seed);
    }
    return result,Error.none;
}
fn emitWorkerCount(self_:const OpenProject&,units:i64,source_bytes:i64)->u8 {
    var width=self_.policy.frontend_workers;
    if width==0 {
        width=1;
        if units>=16 && source_bytes>=65536 {
            var cap:u8=4;
            if source_bytes>=524288 {cap=8;}
            if source_bytes>=2097152 {cap=16;}
            width=min(cap,squid_native::available_workers());
        }
    }
    return width;
}
// Lowering is serial here whatever the policy asks.
fn configure(self_:const OpenProject&,source:project::Project&) {
    let width=emitWorkerCount(self_,source.units.len,source.source_bytes);
    source.lowering=project::Lowering{io:true,workers:1};
    source.checking=project::Lowering{io:true,workers:width};
}
// Loads, checks and lowers this revision's sources. With a dependency bundle,
// the bundle's unchanged modules are taken as checked; a rejection there is
// reported by the fresh check of every module.
fn prepare(self_:OpenProject&,snapshot:squid_reuse_revision_inputs::Snapshot&,candidate:Retained&,allow_reuse:bool,reused:bool&,reused_syntax:i64&)->Preparation,Error {
    if self_.seed.present {
        let seeded,error=prepareSeeded(self_,snapshot,candidate,allow_reuse,reused);
        if error!=Error.none {return squid_reuse_partial_dependency::Preparation.inactive,error;}
        match seeded {ready payload=>{return seeded,Error.none;},_=>{var unused=seeded;unused.deinit();candidate.deinit();reused=false;}}
    }
    var library:Owner[>..]=[];
    var modules:squid_reuse_frozen_dependency::Module[>..]=[];
    var reuse:bool[>..]=[];
    var previous:const project::Project?=null;
    var previous_seed_symbols:i64=0;
    if allow_reuse && !self_.seed.present && self_.checked.source.lease!=0 {
        previous .= self_.checked.source;
        if self_.checked.compiled_modules.len!=0 {previous_seed_symbols=self_.checked.seed_symbols;}
    }
    var provider=snapshot.provider();provider.record_imports=false;let loaded,error=project::loadWithParseWorkers(self_.entry,snapshot.options(),provider,self_.policy.frontend_workers,previous,previous_seed_symbols);if error!=Error.none {return squid_reuse_partial_dependency::Preparation.inactive,error;}var source=loaded;self_.configure(source);
    reused_syntax=source.reused_syntax;
    if self_.seed.present {
        let value,failure=squid_reuse_partial_dependency::prepareProject(source,self_.entry,opt::none<const u8[:]>());source.deinit();return value,failure;
    }
    if allow_reuse && self_.core.units.len!=0 {
        let retained,failure=squid_reuse_partial_dependency::prepareRetainedProject(source,self_.checked,self_.core,candidate);
        if failure!=Error.none {source.deinit();return squid_reuse_partial_dependency::Preparation.inactive,failure;}
        match retained {ready=>{reused=true;source.deinit();return retained,Error.none;},_=>{var unused=retained;unused.deinit();candidate.deinit();}}
    }
    if source.diagnostics.len==0 && source.input_mode==project::InputMode.project &&
       source.prelude_unit==1 && source.entry!=1 && source.units.len>2 &&
       snapshot.options().std_root.present && squid_inference_limits::configured()>=1000000 &&
       squid_reuse_project_check::standardPrelude(source) {
        let raw_parsed=source.symbols.entries.len;
        var full_order:u32[>..]=[];
        for u in source.order.items {full_order.push(u);}
        squid_prelude_image::useStandard(source,library,modules,reuse);
        if source.compiled_modules.len!=0 {
            var seed=Owner{};
            let rerr=squid_prelude_image::retainStandard(source,library,seed);
            for &owner in library {owner.deinit();}
            if rerr==Error.none {
                let value,failure=squid_reuse_partial_dependency::prepareRetainableSeededProject(
                    source,self_.entry,seed,candidate,raw_parsed,full_order[..],true);
                seed.deinit();
                source.deinit();
                return value,failure;
            }
            seed.deinit();
            source.compiled_modules=default<const squid_reuse_frozen_dependency::Module[:]>();
            source.compiled_reuse=default<const bool[:]>();
            project::restoreOrder(source,full_order[..]);
            if rerr==Error.out_of_memory {source.deinit();return squid_reuse_partial_dependency::Preparation.inactive,rerr;}
        } else {
            for &owner in library {owner.deinit();}
        }
    }
    let value,failure=squid_reuse_partial_dependency::prepareRetainableProject(source,self_.entry,candidate);source.deinit();return value,failure;
}
// Fast unchanged check for explicit dependency bundles: `reusableModules` has
// already validated every cached bundle module, so verify only the entry path,
// optional non-cached prelude path, and non-cached units' bytes and imports.
fn unchangedSeeded(self_:const OpenProject&,snapshot:squid_reuse_revision_inputs::Snapshot&,reuse:const bool[:])->bool,Error {
    if self_.core.units.len==0 || self_.checked.source.lease==0 {return false,Error.none;}
    let prev .= self_.checked;
    let src .= prev.source;
    if prev.inference_limit!=squid_inference_limits::configured() ||
       src.input_mode!=snapshot.options().input_mode ||
       src.checking.workers!=emitWorkerCount(self_,src.units.len,src.source_bytes) ||
       !squid_reuse_partial_dependency::sameSeedMask(prev,self_.seed.value.value.modules,reuse) {
        return false,Error.none;
    }
    let entry_canon,eerr=snapshot.canonical(self_.entry);
    if eerr==Error.out_of_memory {return false,eerr;}
    if eerr!=Error.none || entry_canon!=src.filename(src.entry) {return false,Error.none;}
    if src.prelude_unit!=0 && prev.compiledModule(src.prelude_unit)==null {
        if !snapshot.options().prelude_path.present {return false,Error.none;}
        let p_canon,perr=snapshot.canonical(snapshot.options().prelude_path.value);
        if perr==Error.out_of_memory {return false,perr;}
        if perr!=Error.none || p_canon!=src.filename(src.prelude_unit) {return false,Error.none;}
    }
    for index in 0..src.units.len {
        let id=(index+1) as u32;
        if prev.compiledModule(id)!=null {continue;}
        let path=src.filename(id);
        let canon,cerr=snapshot.canonical(path);
        if cerr==Error.out_of_memory {return false,cerr;}
        if cerr!=Error.none || canon!=path {return false,Error.none;}
        let bytes,rerr=snapshot.read(path);
        if rerr==Error.out_of_memory {return false,rerr;}
        if rerr!=Error.none || !squid_native::sameBytes(bytes,src.unit(id).source) {return false,Error.none;}
        for edge in src.unitImports(id) {
            let resolved,res_err=snapshot.resolve(path,src.symbols.get(edge.path));
            if res_err==Error.out_of_memory {return false,res_err;}
            if res_err!=Error.none {return false,Error.none;}
            let target_canon,tc_err=snapshot.canonical(resolved);
            if tc_err==Error.out_of_memory {return false,tc_err;}
            if tc_err!=Error.none || target_canon!=src.filename(edge.target) {return false,Error.none;}
        }
    }
    return true,Error.none;
}
// Inactive when the bundle cannot be used for this revision; only running out
// of memory is an error.
fn prepareSeeded(self_:OpenProject&,snapshot:squid_reuse_revision_inputs::Snapshot&,candidate:Retained&,allow_reuse:bool,reused:bool&)->Preparation,Error {
    var canonical,error=squid_reuse_dependency_cli::initCanonical(snapshot.options());if error!=Error.none {if error==Error.out_of_memory {return squid_reuse_partial_dependency::Preparation.inactive,error;}return squid_reuse_partial_dependency::Preparation.inactive,Error.none;}
    let same=self_.seed_settings==squid_reuse_dependency_cli::settings(canonical.view(snapshot.options()));canonical.deinit();if !same {return squid_reuse_partial_dependency::Preparation.inactive,Error.none;}
    let reuse,error=snapshot.reusableModules(self_.seed.value.value);if error!=Error.none {return squid_reuse_partial_dependency::Preparation.inactive,error;}if !reuse.present {return squid_reuse_partial_dependency::Preparation.inactive,Error.none;}
    if allow_reuse {
        let identical,uerr=unchangedSeeded(self_,snapshot,reuse.value);
        if uerr==Error.out_of_memory {squid_reuse_revision_inputs::releaseMask(reuse.value);return Preparation.inactive,uerr;}
        if identical {
            let unchanged,rerr=squid_reuse_partial_dependency::prepareUnchangedRetained(self_.checked,self_.core);
            if rerr==Error.out_of_memory {squid_reuse_revision_inputs::releaseMask(reuse.value);return Preparation.inactive,rerr;}
            if rerr==Error.none {
                match unchanged {
                    ready=>{
                        squid_reuse_revision_inputs::releaseMask(reuse.value);
                        reused=true;
                        return unchanged,Error.none;
                    },
                    _=>{var unused=unchanged;unused.deinit();},
                }
            }
        }
    }
    var provider=snapshot.provider();
    let loaded,error=project::loadCompiledMixedReadOnly(self_.entry,snapshot.options(),self_.seed.value.value,
        provider,reuse.value,self_.policy.frontend_workers);
    if error!=Error.none {
        squid_reuse_revision_inputs::releaseMask(reuse.value);
        if error==Error.out_of_memory {return Preparation.inactive,error;}
        return Preparation.inactive,Error.none;
    }
    // The loaded project borrows the reuse mask through checking and lowering.
    var source=loaded;
    self_.configure(source);
    var result=Preparation.inactive;
    var failure=Error.none;
    if source.diagnostics.len==0 {
        if allow_reuse && self_.core.units.len!=0 {
            let retained,rerr=squid_reuse_partial_dependency::prepareRetainedProject(source,self_.checked,self_.core,candidate);
            if rerr==Error.out_of_memory {
                source.deinit();
                squid_reuse_revision_inputs::releaseMask(reuse.value);
                return Preparation.inactive,rerr;
            }
            if rerr==Error.none {
                match retained {
                    ready=>{
                        reused=true;
                        source.deinit();
                        squid_reuse_revision_inputs::releaseMask(reuse.value);
                        return retained,Error.none;
                    },
                    _=>{var unused=retained;unused.deinit();candidate.deinit();},
                }
            }
        }
        result,failure=squid_reuse_partial_dependency::prepareProject(source,self_.entry,opt::none<const u8[:]>(),self_.seed.value,candidate);
    }
    source.deinit();
    squid_reuse_revision_inputs::releaseMask(reuse.value);
    if failure==Error.out_of_memory {return Preparation.inactive,failure;}
    if failure!=Error.none {return Preparation.inactive,Error.none;}
    return result,Error.none;
}
// `details` is a frontend publication's forwarded JSON.
struct Diagnostic {filename:const u8[:],stage:const u8[:],code:const u8[:],start:u32=0,end:u32=0,message:const u8[:],offset_encoding:const u8[:]="utf8_bytes",utf16:opt::Option<squid_parse_ast::Span> =opt::none<squid_parse_ast::Span>(),details:opt::Option<squid_reuse_dependency_consumer::Details> =opt::none<squid_reuse_dependency_consumer::Details>()}
fn issue(result:const Emission&,entry:const u8[:])->Diagnostic,Error {
    let filename=squid_reuse_partial_dependency::diagnosticFilename(result,entry);if result.result.diagnostic.present {let item=result.result.diagnostic.value;var diagnostic=Diagnostic{filename:filename,stage:item.stage,code:item.code,start:item.start,end:item.end,message:item.message,..};if item.publication.present {diagnostic.utf16=item.publication.value.utf16;if item.publication.value.forwarded {diagnostic.details=opt::some(squid_reuse_dependency_consumer::Details{item.publication.value.details_json});}}return diagnostic,Error.none;}
    if result.result.compiled.failed {let item=result.result.compiled.diagnostic;var code:const u8[:]=default<const u8[:]>();match item.code {const for <N,V> in variants<squid_compile::Code> {V=>{code=N;},}}return Diagnostic{filename:filename,stage:"emit",code:code,start:item.span.start,end:item.span.end,message:result.result.compiled.text(),..},Error.none;}
    return default<Diagnostic>(),Error.missing_rejection_diagnostic;
}
fn encodeMetadata<T>(metadata:T,bytes:u8[>..]&)->Error {return squid_json::toBytes(metadata,bytes);}
fn reply<T>(writer:squid_io::Writer,metadata:T,payload:const u8[:])->Error {var bytes:u8[>..]=[];let error=encodeMetadata(metadata,bytes);if error!=Error.none {return error;}return squid_reuse_project_frames::write(writer,bytes[..],payload);}
struct RejectionReply {kind:const u8[:]="build",id:u32,epoch:const u8[:]=epoch,revision:u64,success:bool=false,diagnostics:Diagnostic[1]}
fn reject(writer:squid_io::Writer,id:u32,revision:u64,diagnostic:Diagnostic)->Error {return reply(writer,RejectionReply{id:id,revision:revision,diagnostics:[diagnostic],..},[]);}
fn operationFailure(writer:squid_io::Writer,opened:OpenProject&,id:u32,code:const u8[:],message:const u8[:])->Error {return reject(writer,id,opened.revisions,Diagnostic{filename:opened.entry,stage:"build-project",code:code,message:message,..});}
