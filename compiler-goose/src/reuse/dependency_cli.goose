// Strict dependency artifact operations never fall back to source compilation.
namespace squid_reuse_dependency_cli;
namespace err = squid_error;
namespace payload = squid_reuse_dependency_payload;
namespace project = squid_reuse_project;
namespace opt = squid_support;
import std;
import reuse.project;
import reuse.project_check;
import reuse.frozen_dependency;
import reuse.dependency_format;
import reuse.dependency_closure;
import reuse.dependency_project_loader;
import reuse.dependency_payload;
import reuse.dependency_consumer;
import reuse.partial_dependency;
import compile;
import reuse.payload_bytes;
import reuse.purity_diagnostics;
import check.check;
import check.core;
import reuse.principal_interface;
import parse.syntax_diagnostics;
import support.error;
import support.option;
import support.goosehash;
import support.native;
import support.io;
import support.json;
import runtime.memory;
type Error=err::Error;
type Digest=u8[32];
type Text=opt::Option<const u8[:]>;
type Options=project::Options;
type Alias=project::Alias;
type Project=project::Project;
type Frozen=squid_reuse_frozen_dependency::FrozenDependency;
type OwnedFrozen=payload::Owned<Frozen>;
struct Metrics {image_hit:bool=false,frontend_us:i64=0,freeze_us:i64=0,frontend_teardown_us:i64=0,encode_us:i64=0,decode_us:i64=0,validation_us:i64=0,source_us:i64=0,relink_us:i64=0,compile_us:i64=0,source_bytes:i64=0,artifact_bytes:i64=0,wasm_bytes:i64=0,modules:i64=0,cached_modules:i64=0,fresh_modules:i64=0,dictionary:i64=0,syntax_nodes:i64=0,body_elaborations:i64=0,body_lowerings:i64=0,interface_bytes:i64=0,core_bytes:i64=0,interface_bindings:i64=0,interface_global_bindings:i64=0}
fn jsonStringify(self_:Metrics,writer:squid_json::Writer&)->Error {return squid_json::jsonStringify(self_,writer);}
fn elapsed(start:u64)->i64 {let now=squid_native::clock_ns();if now<start {return 0;}return ((now-start)/1000) as i64;}
fn payloadMetrics(value:const Frozen&,metrics:Metrics&) {metrics.modules=value.modules.len;metrics.dictionary=value.symbols.len;for module in value.modules {metrics.interface_bytes+=squid_reuse_payload_bytes::bytes(module.interface);metrics.core_bytes+=squid_reuse_payload_bytes::bytes(module.core);metrics.interface_bindings+=module.interface.bindings.len;for binding in module.interface.bindings {if binding.kind==squid_reuse_principal_interface::Kind.global || binding.kind==squid_reuse_principal_interface::Kind.external {metrics.interface_global_bindings++;}}}}
fn word(hash:squid_support_goosehash::State256&,value:u64) {var bytes:u8[8]=[0;8];for index in 8 {bytes[index]=(value>>(index*8)) as! u8;}hash.update(bytes);}
fn text(hash:squid_support_goosehash::State256&,value:const u8[:]) {word(hash,value.len as u64);hash.update(value);}
fn settings(options:Options)->Digest {
    var hash=squid_support_goosehash::init256();text(hash,"squidc-dependencies-v5:goosehash256:selected-implementations:module-visibility:opaque-nominals:project:default-check-and-backend:generic-core:no-evaluated-values:ordered-dictionary");let prelude=selectedSetting(options.prelude_path);text(hash,prelude);let root=selectedSetting(options.std_root);text(hash,root);word(hash,options.aliases.len as u64);for alias in options.aliases {text(hash,alias.prefix);text(hash,alias.root);}word(hash,options.max_source_bytes as u64);word(hash,options.max_total_source_bytes as u64);word(hash,options.max_files as u64);return hash.final();
}
reusable[] var aliases:Alias[>..]=[];
struct CanonicalOptions {prelude_path:Text=opt::none<const u8[:]>(),std_root:Text=opt::none<const u8[:]>(),aliases:Alias[:]=default<Alias[:]>(),owner:payload::Owner=payload::Owner{..}}
fn initCanonical(options:Options)->CanonicalOptions,Error {var result=CanonicalOptions{..};let owner,error=payload::init();if error!=Error.none {return result,error;}result.owner=owner;let error=result.populate(options);if error!=Error.none {result.deinit();return CanonicalOptions{..},error;}return result,Error.none;}
fn canonicalOwned(self_:CanonicalOptions&,raw:const u8[:])->const u8[:],Error {var input=project::FileInputs{..};var bytes:u8[>..<]=[];let error=input.canonical(raw,bytes);if error!=Error.none {return default<const u8[:]>(),error;}return self_.owner.copy(bytes[..]);}
fn populate(self_:CanonicalOptions&,options:Options)->Error {if options.input_mode!=project::InputMode.project {return Error.input_mode_unsupported;}if options.prelude_path.present {let value,error=self_.canonicalOwned(options.prelude_path.value);if error!=Error.none {return error;}self_.prelude_path=opt::some<const u8[:]>(value);}if options.std_root.present {let value,error=self_.canonicalOwned(options.std_root.value);if error!=Error.none {return error;}self_.std_root=opt::some<const u8[:]>(value);}let destination=aliases.alloc_slice(options.aliases.len);self_.aliases=destination;for &alias in destination {alias=Alias{prefix:default<const u8[:]>(),root:default<const u8[:]>()};}for alias,index in options.aliases {let root,error=self_.canonicalOwned(alias.root);if error!=Error.none {return error;}let prefix,error=self_.owner.copy(alias.prefix);if error!=Error.none {return error;}destination[index]=Alias{prefix,root};}return Error.none;}
fn view(self_:const CanonicalOptions&,raw:Options)->Options {var result=raw;result.prelude_path=self_.prelude_path;result.std_root=self_.std_root;result.aliases=self_.aliases;return result;}
fn deinit(self_:CanonicalOptions&) {if self_.aliases.len!=0 {aliases.free_slice(self_.aliases);}self_.owner.deinit();self_=CanonicalOptions{..};}
// A failed write removes only its own exclusive temporary file. Replacement
// happens after the complete bytes and sync, preserving the old destination.
fn publish(output:const u8[:],bytes:const u8[:])->Error {
    for byte in output {if byte==0 {return Error.invalid_path;}}var target:u8[>..]=[];target.append(output);target.push(0);var temporary:u8[>..<]=[];var fd:i32=-1;
    for attempt in 16 {temporary.clear();temporary.append(output);temporary.append(".tmp.");format(temporary,squid_native::process_id());temporary.push('.');format(temporary,squid_native::random_u64());temporary.push(0);fd=squid_native::open_write(temporary[0],true);if fd>=0 {break;}if fd != -17 {return Error.io;}}
    if fd<0 {return Error.io;}var error=squid_io::write_all(squid_io::Writer{fd},bytes);if error==Error.none && squid_native::sync(fd)<0 {error=Error.io;}let closed=squid_native::close(fd);if error==Error.none && closed<0 {error=Error.io;}if error==Error.none && squid_native::rename_file(temporary[0],target[0])<0 {error=Error.io;}if error!=Error.none {squid_native::remove_file(temporary[0]);}return error;
}
fn existingOutput(output:const u8[:],owned:u8[>..<]&)->bool,Error {var input=project::FileInputs{..};let error=input.canonical(output,owned);if error==Error.file_not_found {return false,Error.none;}if error!=Error.none {return false,error;}return true,Error.none;}
fn emit<T,S>(stream:S&,value:T)->Error {var bytes:u8[>..]=[];var writer=squid_json::Writer{out:bytes,options:squid_json::Options{..},..};writer.beginObject();const for <N,A> in fields<T> {writer.field(N,value.A);}writer.endObject();if writer.failure!=Error.none {return writer.failure;}bytes.push('\n');return stream.writeAll(bytes[..]);}
struct DiagnosticWire {kind:const u8[:]="diagnostic",filename:const u8[:],stage:const u8[:],unit:u32,code:const u8[:],start:u32,end:u32,message:const u8[:]}
fn frontend<T,S>(writer:S&,filename:const u8[:],unit:u32,stage:const u8[:],source:const u8[:],publication:squid_parse_syntax_diagnostics::Publication,details:T)->Error {var issue,error=squid_reuse_dependency_consumer::publishedDiagnostic(unit,stage,source,publication,details);if error!=Error.none {return error;}let result=issue.write(writer,filename);issue.deinit();return result;}
fn sourceDiagnostic<S>(writer:S&,source:Project&,entry:const u8[:])->Error {let issue=source.diagnostics.items[0];let filename=squid_reuse_partial_dependency::diagnosticFilename(source,entry,issue.unit);if issue.publication.present {let unit .= source.unit(issue.unit);if issue.parse_code.present {return frontend(writer,filename,issue.unit,"parse-project",unit.source,issue.publication.value,unit.tree.diagnostics.items);}return frontend(writer,filename,issue.unit,"parse-project",unit.source,issue.publication.value,issue.lexical_details);}return emit(writer,DiagnosticWire{filename:filename,stage:"parse-project",unit:issue.unit,code:issue.codeName(),start:issue.span.start,end:issue.span.end,message:issue.message(),..});}
fn checkDiagnostic<S>(writer:S&,source:Project&,entry:const u8[:],issue:squid_reuse_project_check::Diagnostic)->Error {var preparation,error=squid_reuse_partial_dependency::rejectChecked(source,entry,issue);if error!=Error.none {return error;}var failure=Error.none;match preparation {rejected payload=>{assert(payload.value.result.diagnostic.present);let filename=squid_reuse_partial_dependency::diagnosticFilename(payload.value,entry);failure=payload.value.result.diagnostic.value.write(writer,filename);},_=>{abort("checker diagnostic did not reject");}}preparation.deinit();return failure;}
enum Creation {inactive,rejected,ready{frozen:OwnedFrozen,key:squid_reuse_dependency_format::Key}}
fn createFrontend<S>(writer:S&,entry:const u8[:],output:const u8[:],options:Options,compiler:Digest,metrics:Metrics&)->Creation,Error {
    let at=squid_native::clock_ns();var source,error=project::load(entry,options);if error!=Error.none {return Creation.inactive,error;}if source.diagnostics.len!=0 {let error=sourceDiagnostic(writer,source,entry);source.deinit();return Creation.rejected,error;}
    var debits:squid_reuse_project_check::ModuleDebit[>..]=[];
    debits.resize(source.units.len,squid_reuse_project_check::ModuleDebit{});
    var checked,error=squid_reuse_project_check::checkProjectToFirstDiagnosticTracked(source,debits[..]);if error!=Error.none {source.deinit();return Creation.inactive,error;}if checked.diagnostics.len!=0 {let error=checkDiagnostic(writer,source,entry,checked.diagnostics[0]);checked.deinit();source.deinit();return Creation.rejected,error;}
    metrics.frontend_us=elapsed(at);metrics.source_bytes=source.source_bytes;for unit in source.units.items {metrics.syntax_nodes+=unit.tree.nodes.len-1;}for module in checked.modules {assert(module.present);metrics.body_elaborations+=module.value.checked.body_elaborations;}
    let freeze_start=squid_native::clock_ns();
    var issue=opt::none<squid_reuse_dependency_consumer::Diagnostic>();
    var frozen,error=squid_reuse_dependency_closure::freeze(source,checked,debits[..],issue);
    if error!=Error.none {checked.deinit();source.deinit();return Creation.inactive,error;}
    if issue.present {
        let filename=squid_reuse_partial_dependency::diagnosticFilename(source,entry,issue.value.unit);
        let failure=issue.value.write(writer,filename);
        issue.value.deinit();
        checked.deinit();source.deinit();
        return Creation.rejected,failure;
    }
    metrics.freeze_us=elapsed(freeze_start);payloadMetrics(frozen.value,metrics);for module in frozen.value.modules {metrics.body_lowerings+=module.core.body_lowerings;}
    let key,error=squid_reuse_dependency_closure::sourceKey(compiler,settings(options),source);if error!=Error.none {frozen.deinit();checked.deinit();source.deinit();return Creation.inactive,error;}var destination:u8[>..<]=[];let exists,error=existingOutput(output,destination);if error!=Error.none {frozen.deinit();checked.deinit();source.deinit();return Creation.inactive,error;}if exists {for unit in source.units.items {if destination==source.symbols.get(unit.filename) {frozen.deinit();checked.deinit();source.deinit();return Creation.inactive,Error.output_is_source;}}}
    let teardown=squid_native::clock_ns();checked.deinit();source.deinit();metrics.frontend_teardown_us=elapsed(teardown);return Creation.ready{frozen,key},Error.none;
}
fn work<S>(writer:S&,create:bool,entry:const u8[:],output:const u8[:],artifact:Text,raw_options:Options,compiler:Digest,metrics:Metrics&)->bool,Error {
    var canonical,error=initCanonical(raw_options);if error!=Error.none {return false,error;}let result,failure=workCanonical(writer,create,entry,output,artifact,canonical.view(raw_options),compiler,metrics);canonical.deinit();return result,failure;
}
fn workCanonical<S>(writer:S&,create:bool,entry:const u8[:],output:const u8[:],artifact:Text,options:Options,compiler:Digest,metrics:Metrics&)->bool,Error {
    if create {
        var prepared,error=createFrontend(writer,entry,output,options,compiler,metrics);
        if error!=Error.none {return false,error;}
        match prepared {
            rejected=>{return false,Error.none;},
            inactive=>{abort("inactive dependency creation");},
            ready bound=>{
                var payload=bound;
                let at=squid_native::clock_ns();
                let bytes,error=squid_reuse_dependency_format::encode(payload.key,payload.frozen.value);
                if error!=Error.none {payload.frozen.deinit();return false,error;}
                metrics.artifact_bytes=bytes.len;
                var path:u8[>..<]=[];
                let image=squid_reuse_dependency_format::encodeImage(bytes,payload.frozen.value,path);
                if image.len!=0 {saveSharedImage(bytes,payload.frozen.value,options);}
                payload.frozen.deinit();
                metrics.encode_us=elapsed(at);
                // Publishing the optional image can fail independently of
                // the requested output. Always leave the portable file last.
                if image.len!=0 {
                    publish(path,image);
                    squid_reuse_dependency_format::release(image);
                }
                let error=publish(output,bytes);
                squid_reuse_dependency_format::release(bytes);
                return error==Error.none,error;
            },
        }
    }
    if !artifact.present {return false,Error.invalid_path;}var inputs=project::FileInputs{..};var bytes:u8[>..<]=[];let error=inputs.read(artifact.value,67108864+212,bytes);if error!=Error.none {return false,error;}metrics.artifact_bytes=bytes.len;var stats=squid_reuse_dependency_project_loader::Stats{..};var frozen,error=squid_reuse_dependency_project_loader::load(inputs,bytes[..],compiler,settings(options),options,stats);bytes.clear();if error!=Error.none {return false,error;}let result,failure=buildLoaded(writer,entry,output,artifact.value,options,frozen,stats,metrics);frozen.deinit();return result,failure;
}
// Keep source identities and edges for every dependency. A mixed build
// already has standard Core, so its private image needs application tables
// only. The portable artifact and the strict image remain complete.
fn saveSharedImage(bytes:const u8[:],library:Frozen&,options:Options) {
    if !options.std_root.present || !options.prelude_path.present {return;}
    var application=false;
    for &module in library.modules {
        if module.identity.prelude || project::isStdPath(module.identity.normalized_path,options) {
            module.core=default<squid_check_core::Module>();
            module.interface=default<squid_reuse_principal_interface::Interface>();
            module.exports=default<squid_reuse_frozen_dependency::Export[:]>();
        } else {application=true;}
    }
    if !application {return;}
    var path:u8[>..<]=[];
    let image=squid_reuse_dependency_format::encodeSharedImage(bytes,library,path);
    if image.len!=0 {
        publish(path,image);
        squid_reuse_dependency_format::release(image);
    }
}
fn buildLoaded<S>(writer:S&,entry:const u8[:],output:const u8[:],artifact:const u8[:],options:Options,frozen:OwnedFrozen&,stats:squid_reuse_dependency_project_loader::Stats,metrics:Metrics&)->bool,Error {
    metrics.image_hit=stats.image_hit;metrics.decode_us=stats.decode_us;metrics.validation_us=stats.validation_us;metrics.source_us=stats.source_us;metrics.source_bytes=stats.source_bytes;payloadMetrics(frozen.value,metrics);var inputs=project::FileInputs{..};var entry_identity:u8[>..<]=[];let error=inputs.canonical(entry,entry_identity);if error!=Error.none {return false,error;}var destination:u8[>..<]=[];let exists,error=existingOutput(output,destination);if error!=Error.none {return false,error;}if exists {if destination==entry_identity {return false,Error.output_is_source;}for module in frozen.value.modules {if destination==module.identity.normalized_path {return false,Error.output_is_source;}}var artifact_identity:u8[>..<]=[];let error=inputs.canonical(artifact,artifact_identity);if error!=Error.none {return false,error;}if destination==artifact_identity {return false,Error.output_is_artifact;}}
    var protected_output=opt::none<const u8[:]>();var protected_path:u8[>..]=[];if exists {protected_path.append(destination);protected_output=opt::some<const u8[:]>(protected_path[..]);}let at=squid_native::clock_ns();var entry_path:u8[>..]=[];entry_path.append(entry_identity);var composed,error=squid_reuse_partial_dependency::compileOwned(entry_path[..],protected_output,options,frozen);if error!=Error.none {return false,error;}metrics.source_bytes=composed.source_bytes;metrics.cached_modules=composed.cached_modules;metrics.fresh_modules=composed.fresh_modules;metrics.compile_us=elapsed(at);metrics.syntax_nodes=composed.result.stats.syntax_nodes;metrics.body_elaborations=composed.result.stats.body_elaborations;metrics.body_lowerings=composed.result.stats.body_lowerings;
    let rejected,error=writeResultDiagnostics(writer,composed,entry_identity);if error!=Error.none || rejected {composed.deinit();return false,error;}metrics.wasm_bytes=composed.result.compiled.bytes.len;let error=publish(output,composed.result.compiled.bytes);composed.deinit();return error==Error.none,error;
}
fn writeResultDiagnostics<S>(writer:S&,result:squid_reuse_partial_dependency::Result&,entry:const u8[:])->bool,Error {
    var rejected=false;let filename=squid_reuse_partial_dependency::diagnosticFilename(result,entry);if result.result.diagnostic.present {let error=result.result.diagnostic.value.write(writer,filename);if error!=Error.none {return false,error;}rejected=true;}
    if result.result.compiled.failed {let issue=result.result.compiled.diagnostic;var code:const u8[:]="";match issue.code {const for <N,V> in variants<squid_compile::Code> {V=>{code=N;},}}var bytes:u8[>..]=[];var json=squid_json::Writer{out:bytes,options:squid_json::Options{..},..};json.beginObject();json.field("kind","diagnostic");json.field("filename",filename);json.field("stage","emit");json.field("unit",issue.unit);json.field("code",code);json.field("start",issue.span.start);json.field("end",issue.span.end);json.field("message",result.result.compiled.text());json.endObject();if json.failure!=Error.none {return false,json.failure;}bytes.push('\n');let error=writer.writeAll(bytes[..]);if error!=Error.none {return false,error;}rejected=true;}return rejected,Error.none;
}
struct FailureWire {kind:const u8[:]="diagnostic",filename:const u8[:],stage:const u8[:]="dependencies",code:const u8[:],start:u32=0,end:u32=0,message:const u8[:]="Dependency artifact operation declined; no source fallback performed"}
struct MetricsWire {kind:const u8[:]="cache_metrics",compiler_identity:const u8[:],operation:const u8[:],filename:const u8[:],success:bool,error_name:Text,total_us:i64,work:Metrics,memory:squid_runtime_memory::Counts}
// All owners from work are gone on success, diagnostic rejection and I/O/OOM
// failure before the final metrics record. No implicit source fallback occurs.
fn process<S>(writer:S&,create:bool,entry:const u8[:],output:const u8[:],artifact:Text,options:Options,compiler:Digest)->bool,Error {
    let meter=squid_runtime_memory::start();var metrics=Metrics{..};let started=squid_native::clock_ns();let success,failure=work(writer,create,entry,output,artifact,options,compiler,metrics);var error_name=opt::none<const u8[:]>();if failure!=Error.none {error_name=opt::some<const u8[:]>(err::error_name(failure));let error=emit(writer,FailureWire{filename:entry,code:error_name.value,..});if error!=Error.none {return false,error;}}
    var identity:u8[64]=[0;64];let digits="0123456789abcdef";for byte,index in compiler {identity[index*2]=digits[byte>>4];identity[index*2+1]=digits[byte&15];}var operation:const u8[:]="build";if create {operation="create";}let error=emit(writer,MetricsWire{compiler_identity:identity[..],operation:operation,filename:entry,success:success,error_name:error_name,total_us:elapsed(started),work:metrics,memory:meter.counts(),..});return success,error;
}

fn selectedSetting(value:opt::Option<const u8[:]>)->const u8[:] {if value.present {return value.value;}return default<const u8[:]>();}
