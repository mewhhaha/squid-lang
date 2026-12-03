// Captured native inputs and generated modules share transactional ownership.
namespace squid_backend_native_assets;
import reuse.source_overlays;
import check.wire_schema;
import support.option;
import support.error;
import support.json;
enum Kind {json,catalog,text,tunables,wgsl,reference,input}
struct Definition {module: const u8[:],path: const u8[:],kind: Kind,ty: squid_support::Option<const u8[:]> = squid_support::none<const u8[:]>(),export_name: squid_support::Option<const u8[:]> = squid_support::none<const u8[:]>(),mediaType: squid_support::Option<const u8[:]> = squid_support::none<const u8[:]>()}
struct Options {imports: const Definition[:] = default<const Definition[:]>(),roots: const (const u8[:])[:] = default<const (const u8[:])[:]>()}
struct Stats {parsed: i64 = 0,reused: i64 = 0,inputBytes: i64 = 0,generatedBytes: i64 = 0}
struct Dependency {path: const u8[:],sha256: squid_support::Option<u8[64]>}
struct Resource {id: u32,path: const u8[:],mediaType: const u8[:],sha256: u8[64],bytes: const u8[:],key: const u8[:]}
struct Issue {filename: const u8[:],start: u32 = 0,end: u32 = 0,code: const u8[:],message: const u8[:]}
struct Module {module: const u8[:],definition: Definition,canonical: const u8[:],bytes: const u8[:],source: const u8[:],sha256: u8[64] = [0;64],overlaid:bool=false,hidden:bool=false,read:bool=false}
struct Modules {storage: Module[:] = default<Module[:]>(),items: Module[:] = default<Module[:]>()}
struct Sources {storage: squid_reuse_source_overlays::Source[:] = default<squid_reuse_source_overlays::Source[:]>(),items: squid_reuse_source_overlays::Source[:] = default<squid_reuse_source_overlays::Source[:]>()}
struct Dependencies {storage: Dependency[:] = default<Dependency[:]>(),items: Dependency[:] = default<Dependency[:]>()}
struct Resources {storage: Resource[:] = default<Resource[:]>(),items: Resource[:] = default<Resource[:]>()}
struct Texts {storage: const u8[:][:] = default<const u8[:][:]>(),items: const u8[:][:] = default<const u8[:][:]>()}
struct DefinitionRead {unit:u32,binding:u32}
reusable[] var definition_read_runs:DefinitionRead[>..]=[];
struct Candidate {tracks_inputs:bool=false,reused_wasm:bool=false,cached_wasm:const u8[:]=default<const u8[:]>(),cached_functions:i64=0,cached_receipt_valid:bool=false,cached_receipt:squid_check_wire_schema::NonStagedReceipt=squid_check_wire_schema::NonStagedReceipt{},read_definitions:squid_support_pooled_buffer::Buffer<DefinitionRead> = squid_support_pooled_buffer::Buffer<DefinitionRead>{..},owner_id: u64 = 0,allocation_index:i64=-1,modules: Modules = Modules {..},sources: Sources = Sources {..},dependencies: Dependencies = Dependencies {..},resources: Resources = Resources {..},texts: Texts = Texts {..},stats: Stats = Stats {..},issue: squid_support::Option<Issue> = squid_support::none<Issue>()}
struct Session {options: Options = Options {..},last: Candidate? = null,texts: Texts = Texts {..},owned_definitions: Definition[:] = default<Definition[:]>(),owned_roots: const u8[:][:] = default<const u8[:][:]>()}
fn jsonStringify(self_: Definition,writer: squid_json::Writer&) -> squid_error::Error {writer.beginObject();writer.field("module",self_.module);writer.field("path",self_.path);writer.field("kind",self_.kind);writer.field("type",self_.ty);writer.field("export",self_.export_name);writer.field("mediaType",self_.mediaType);writer.endObject();return writer.failure;}
import dictionary;
import .native_asset_readers;
import .native_asset_wgsl;
import reuse.project;
import support.pooled_buffer;
import support.native;
import support.path;
import support.sha256;
type Error = squid_error::Error;
type Source = squid_reuse_source_overlays::Source;
let maximum_file: i64 = 16777216;
let maximum_total: i64 = 67108864;
reusable var candidates: Candidate[>..] = [];
reusable[] var module_runs: Module[>..] = [];
reusable[] var source_runs: Source[>..] = [];
reusable[] var dependency_runs: Dependency[>..] = [];
reusable[] var resource_runs: Resource[>..] = [];
reusable[] var text_runs: const u8[:][>..] = [];
reusable[] var text_bytes: u8[>..] = [];
reusable[] var definition_runs: Definition[>..] = [];
// Aggregate metadata is represented only by scalar indices.
reusable[] var definition_order_runs: u32[>..] = [];
reusable[] var discovered_definition_runs: Definition[>..] = [];
reusable[] var root_runs: const u8[:][>..] = [];
fn own<C>(self_: C&,bytes: const u8[:]) -> const u8[:],Error {if bytes.len == 0 {return default<const u8[:]>(),squid_error::Error.none;}let copied = text_bytes.alloc_slice(bytes.len);copied.move_from(bytes);let text:const u8[:] =copied;let error = squid_support_pooled_buffer::push(self_.texts,text,text_runs);if error != squid_error::Error.none {text_bytes.free_slice(copied);return default<const u8[:]>(),error;}return copied,squid_error::Error.none;}
fn freeTexts(self_: Texts&) {for bytes in self_.items {if bytes.len == 0 {continue;}text_bytes.free_slice(bytes);}squid_support_pooled_buffer::deinit(self_,text_runs);}
// Publication reuses only exact text runs already registered to this owner.
fn registeredText(texts:Texts,text:const u8[:])->const u8[:] {
 if text.len==0 {return default<const u8[:]>();}
 let canonical=text_bytes.realloc_slice(text,text.len);
 assert(squid_support::same_slice_identity(canonical,text));
 return canonical;
}
fn registeredDefinition(texts:Texts,value:Definition)->Definition {
 var ty=squid_support::none<const u8[:]>();if value.ty.present {ty=squid_support::some<const u8[:]>(registeredText(texts,value.ty.value));}
 var export_name=squid_support::none<const u8[:]>();if value.export_name.present {export_name=squid_support::some<const u8[:]>(registeredText(texts,value.export_name.value));}
 var media=squid_support::none<const u8[:]>();if value.mediaType.present {media=squid_support::some<const u8[:]>(registeredText(texts,value.mediaType.value));}
 return Definition{module:registeredText(texts,value.module),path:registeredText(texts,value.path),kind:value.kind,ty:ty,export_name:export_name,mediaType:media};
}
fn push(self_:Modules&,value:Module,texts:Texts)->Error {let canonical=Module{module:registeredText(texts,value.module),definition:registeredDefinition(texts,value.definition),canonical:registeredText(texts,value.canonical),bytes:registeredText(texts,value.bytes),source:registeredText(texts,value.source),sha256:value.sha256,overlaid:value.overlaid,hidden:value.hidden,read:value.read};return squid_support_pooled_buffer::push(self_,canonical,module_runs);}
fn push(self_:Sources&,value:Source,texts:Texts)->Error {var contents=squid_support::none<const u8[:]>();if value.contents.present {contents=squid_support::some<const u8[:]>(registeredText(texts,value.contents.value));}let canonical=Source{path:registeredText(texts,value.path),contents:contents};return squid_support_pooled_buffer::push(self_,canonical,source_runs);}
fn push(self_:Dependencies&,value:Dependency,texts:Texts)->Error {let canonical=Dependency{path:registeredText(texts,value.path),sha256:value.sha256};return squid_support_pooled_buffer::push(self_,canonical,dependency_runs);}
fn push(self_:Resources&,value:Resource,texts:Texts)->Error {let canonical=Resource{id:value.id,path:registeredText(texts,value.path),mediaType:registeredText(texts,value.mediaType),sha256:value.sha256,bytes:registeredText(texts,value.bytes),key:registeredText(texts,value.key)};return squid_support_pooled_buffer::push(self_,canonical,resource_runs);}
fn deinit(self_: Candidate&) {if self_.owner_id == 0 {return;}let index=self_.allocation_index;assert(index>=0 && index<candidates.len);let canonical:Candidate& =candidates[index];assert(self_ .== canonical);squid_support_pooled_buffer::deinit(self_.read_definitions,definition_read_runs);squid_support_pooled_buffer::deinit(self_.modules,module_runs);squid_support_pooled_buffer::deinit(self_.sources,source_runs);squid_support_pooled_buffer::deinit(self_.dependencies,dependency_runs);squid_support_pooled_buffer::deinit(self_.resources,resource_runs);self_.texts.freeTexts();self_ = Candidate {..};candidates.free(index);}
fn fail(self_: Candidate&,filename: const u8[:],code: const u8[:],message: const u8[:]) {self_.issue = squid_support::some(Issue {filename: registeredText(self_.texts,filename),code: code,message: message,..});}
fn validPath(path: const u8[:]) -> bool {if path.len == 0 || !squid_reuse_source_overlays::utf8_valid(path) {return false;}let drive = path.len >= 3 && ((path[0] >= 'A' && path[0] <= 'Z') || (path[0] >= 'a' && path[0] <= 'z')) && path[1] == ':' && (path[2] == '/' || path[2] == '\\');if path[0] != '/' && !drive {return false;}for byte in path {if byte == 0 {return false;}}return true;}
fn validMediaType(value: const u8[:]) -> bool {if value.len == 0 || value.len > 1024 {return false;}for byte in value {if byte == '\r' || byte == '\n' || byte == 0 {return false;}}var at: i64 = 0;var units: i64 = 0;while at < value.len {let point,length,valid = squid_backend_native_asset_readers::decodePoint(value,at);if !valid {return false;}at += length;units++;if point > 65535 {units++;}if units > 256 {return false;}}return true;}
fn identifier(name: const u8[:],upper: bool) -> bool {if name.len == 0 || name == "_" {return false;}if upper {if name[0] < 'A' || name[0] > 'Z' {return false;}for builtin in ["Unit","Bool","U32","F32","Array","List"] {if name == builtin {return false;}}}else if (name[0] < 'a' || name[0] > 'z') && name[0] != '_' {return false;}for byte in name[1..] {if !((byte >= 'a' && byte <= 'z') || (byte >= 'A' && byte <= 'Z') || (byte >= '0' && byte <= '9') || byte == '_') {return false;}}for word in ["const","let","type","data","effect","is","func","do","use","return","yield","break","for","ever","in","case","of","if","then","else","as","import","infix","infixl","infixr","self","where"] {if word == name {return false;}}return true;}
fn copyDefinition<C>(self_: C&,definition: Definition) -> Definition,Error {
    var result = Definition {kind:definition.kind,..};let module,error = self_.own(definition.module);if error != squid_error::Error.none {return Definition {..},error;}result.module = module;let path,path_error = self_.own(definition.path);if path_error != squid_error::Error.none {return Definition {..},path_error;}result.path = path;
    if definition.ty.present {let value,error = self_.own(definition.ty.value);if error != squid_error::Error.none {return Definition {..},error;}result.ty = squid_support::some<const u8[:]>(value);}if definition.export_name.present {let value,error = self_.own(definition.export_name.value);if error != squid_error::Error.none {return Definition {..},error;}result.export_name = squid_support::some<const u8[:]>(value);}if definition.mediaType.present {let value,error = self_.own(definition.mediaType.value);if error != squid_error::Error.none {return Definition {..},error;}result.mediaType = squid_support::some<const u8[:]>(value);}return result,squid_error::Error.none;
}
fn init(options: Options) -> Session,Error {
    if options.imports.len > 4096 || options.roots.len > 4096 - options.imports.len {return Session {..},squid_error::Error.asset_limit;}var self_ = Session {..};
    fn copy() -> Error {
        if options.imports.len != 0 {self_.owned_definitions = definition_runs.alloc_slice(options.imports.len);}for definition,index in options.imports {if !validPath(definition.module) || !validPath(definition.path) || !squid_backend_native_asset_readers::ends(definition.module,".sq") {return squid_error::Error.invalid_native_assets;}if definition.kind == Kind.reference {if !definition.ty.present || !definition.export_name.present || !definition.mediaType.present || !identifier(definition.ty.value,true) || !identifier(definition.export_name.value,false) || !validMediaType(definition.mediaType.value) {return squid_error::Error.invalid_native_assets;}}else if definition.ty.present || definition.export_name.present || definition.mediaType.present {return squid_error::Error.invalid_native_assets;}let owned,error = self_.copyDefinition(definition);if error != squid_error::Error.none {return error;}self_.owned_definitions[index] = owned;}
        if options.roots.len != 0 {self_.owned_roots = root_runs.alloc_slice(options.roots.len);}for root,index in options.roots {if !validPath(root) {return squid_error::Error.invalid_native_assets;}let owned,error = self_.own(root);if error != squid_error::Error.none {return error;}self_.owned_roots[index] = owned;}self_.options = Options {imports: self_.owned_definitions,roots: self_.owned_roots};return squid_error::Error.none;
    }
    let error = copy();if error != squid_error::Error.none {self_.deinit();}return self_,error;
}
fn deinit(self_: Session&) {let last .=self_.last;if last {last.deinit();self_.last .= null;}self_.options = Options {..};if self_.owned_definitions.len != 0 {definition_runs.free_slice(self_.owned_definitions);}if self_.owned_roots.len != 0 {root_runs.free_slice(self_.owned_roots);}self_.owned_definitions = default<Definition[:]>();self_.owned_roots = default<const u8[:][:]>();self_.texts.freeTexts();}
fn commit(self_: Session&,candidate: Candidate&) {assert(candidate.owner_id != 0 && !candidate.issue.present);let last .=self_.last;if last {last.deinit();}self_.last .= candidate;}
fn reusable_(self_: const Session&,module: const u8[:],input: const u8[:],kind: Kind,bytes: const u8[:]) -> squid_support::Option<Module> {let last .=self_.last;if !last {return squid_support::none<Module>();}for old in last.modules.items {if old.definition.kind == kind && old.module == module && old.canonical == input && old.bytes == bytes {return squid_support::some<Module>(old);}}return squid_support::none<Module>();}
fn utf16Less(left: const u8[:],right: const u8[:]) -> bool {
    var l: i64 = 0;var r: i64 = 0;
    while l < left.len && r < right.len {
        let lb = left[l];let rb = right[r];
        if lb < 128 && rb < 128 {
            if lb != rb {return lb < rb;}
            l++;r++;continue;
        }
        let lp,ll,lv = squid_backend_native_asset_readers::decodePoint(left,l);let rp,rl,rv = squid_backend_native_asset_readers::decodePoint(right,r);assert(lv && rv);l += ll;r += rl;
        var lu = lp;var ru = rp;if lp > 65535 {lu = 55296 + ((lp - 65536) >> 10);}if rp > 65535 {ru = 55296 + ((rp - 65536) >> 10);}
        if lu != ru {return lu < ru;}if lp != rp {return lp < rp;}
    }
    return l == left.len && r != right.len;
}
fn definitionLess(left: Definition,right: Definition) -> bool {return utf16Less(left.module,right.module);}
fn dependencyLess(left: Dependency,right: Dependency) -> bool {return utf16Less(left.path,right.path);}
fn resourceLess(left: Resource,right: Resource) -> bool {return utf16Less(left.key,right.key);}
fn join<C>(self_: C&,left: const u8[:],right: const u8[:]) -> const u8[:],Error {var joined: u8[>..] = [];joined.append(left);if left.len != 0 && right.len != 0 {if left[left.len - 1] != '/' && right[0] != '/' {joined.push('/');}if left[left.len - 1] == '/' && right[0] == '/' {joined.append(right[1..]);}else {joined.append(right);}}else {joined.append(right);}return self_.own(joined);}
fn canonical(self_: Candidate&,path_cache: squid_reuse_source_overlays::PathCache&,path: const u8[:]) -> const u8[:],Error {var name: u8[>..<] = [];let error = squid_reuse_source_overlays::canonicalPathCached(path_cache,path,name);if error != squid_error::Error.none {return default<const u8[:]>(),error;}return self_.own(name);}
fn basename(path: const u8[:]) -> const u8[:] {var first = path.len;while first != 0 && path[first - 1] != '/' {first--;}return path[first..];}
struct DiscoveredDefinitions {storage: Definition[:] = default<Definition[:]>(),items: Definition[:] = default<Definition[:]>()}
struct DefinitionOrder {storage:u32[:]=default<u32[:]>(),items:u32[:]=default<u32[:]>()}
struct DefinitionSources {imports:const Definition[:],discovered:const Definition[:]}
fn definitionAt(source:DefinitionSources,index:u32)->Definition {if index<source.imports.len {return source.imports[index];}return source.discovered[index-source.imports.len];}
fn appendIndices(order:DefinitionOrder&,start:u32,count:i64)->Error {let length=order.items.len;if count>0x7fffffffffffffff-length {return squid_error::Error.out_of_memory;}let error=squid_support_pooled_buffer::ensure(order,length+count,definition_order_runs);if error!=squid_error::Error.none {return error;}for index in count {order.storage[length+index]=start+index as u32;}order.items=order.storage[..length+count];return squid_error::Error.none;}
fn deinit(self_:DefinitionOrder&) {squid_support_pooled_buffer::deinit(self_,definition_order_runs);}
fn push(self_:DiscoveredDefinitions&,definition:Definition,texts:Texts)->Error {return squid_support_pooled_buffer::push(self_,registeredDefinition(texts,definition),discovered_definition_runs);}
fn deinit(self_: DiscoveredDefinitions&) {squid_support_pooled_buffer::deinit(self_,discovered_definition_runs);}
fn appendDiscovered(candidate: Candidate&,definitions: DiscoveredDefinitions&,path: const u8[:],kind: Kind) -> Error {var spelling: u8[>..] = [];format(spelling,path,".sq");for definition in definitions.items {if definition.module == spelling {return squid_error::Error.none;}}if definitions.items.len >= 4096 {return squid_error::Error.asset_limit;}let module,error = candidate.own(spelling);if error != squid_error::Error.none {return error;}return definitions.push(Definition { module: module, path: path, kind: kind, .. },candidate.texts);}
fn discover(candidate: Candidate&,path_cache: squid_reuse_source_overlays::PathCache&,root: const u8[:],overrides: const squid_reuse_source_overlays::Set&,definitions: DiscoveredDefinitions&) -> Error {
    let paths: const u8[:][3] = ["assets/catalog.json","text.json","tunables.json"];let kinds: Kind[3] = [Kind.catalog,Kind.text,Kind.tunables];
    for known,index in paths {
        let path,error = candidate.join(root,known);if error != squid_error::Error.none {return error;}let name,name_error = candidate.canonical(path_cache,path);if name_error != squid_error::Error.none {return name_error;}let overridden .= overrides.files().get(name);if overridden {if overridden.present {let appended = appendDiscovered(candidate,definitions,path,kinds[index]);if appended != squid_error::Error.none {return appended;}}continue;}
        var terminated: u8[>..] = [];terminated.append(path);terminated.push(0);let kind = squid_native::path_kind(terminated[0]);if kind < 0 {return squid_error::Error.io;}if kind == 1 {let appended = appendDiscovered(candidate,definitions,path,kinds[index]);if appended != squid_error::Error.none {return appended;}}
    }
    let asset_path,error = candidate.join(root,"assets");if error != squid_error::Error.none {return error;}var terminated: u8[>..] = [];terminated.append(asset_path);terminated.push(0);let directory = squid_native::directory_open(terminated[0]);if directory < 0 {return squid_error::Error.io;}
    if directory > 0 {
        fn enumerate() -> Error {var name: u8[>..<] = [];name.resize(256,0);loop {let count = squid_native::directory_next(directory,name[0],name.len as u64);if count < 0 {return squid_error::Error.io;}if count == 0 {return squid_error::Error.none;}if count > name.len {name.resize(count,0);continue;}let entry = name[..count];if !squid_backend_native_asset_readers::ends(entry,".wgsl") {continue;}let path,error = candidate.join(asset_path,entry);if error != squid_error::Error.none {return error;}let canonical,canonical_error = candidate.canonical(path_cache,path);if canonical_error != squid_error::Error.none {return canonical_error;}let overridden .= overrides.files().get(canonical);if overridden && !overridden.present {continue;}let appended = appendDiscovered(candidate,definitions,path,Kind.wgsl);if appended != squid_error::Error.none {return appended;}}}
        let discovered = enumerate();squid_native::directory_close(directory);if discovered != squid_error::Error.none {return discovered;}
    }
    let canonical_assets,canonical_error = candidate.canonical(path_cache,asset_path);if canonical_error != squid_error::Error.none {return canonical_error;}
    for entry in overrides.files().slots {if entry.tag == 0 || !entry.val.present || !squid_backend_native_asset_readers::ends(entry.key,".wgsl") {continue;}let parent = squid_support_path::dirnameEnd(entry.key);if !parent.present || entry.key[..parent.value] != canonical_assets {continue;}let path,error = candidate.join(asset_path,basename(entry.key));if error != squid_error::Error.none {return error;}let appended = appendDiscovered(candidate,definitions,path,Kind.wgsl);if appended != squid_error::Error.none {return appended;}}
    return squid_error::Error.none;
}
// Canonical OS open/read error names are part of the asset diagnostic.
fn ioName(errno: i32,reading: bool) -> const u8[:] {
    match errno {1=>"PermissionDenied",2,3=>"FileNotFound",5=>{if reading {return "InputOutput";}return "Unexpected";},6,19=>"NoDevice",9=>{if reading {return "NotOpenForReading";}return "Unexpected";},11=>"WouldBlock",12,105=>"SystemResources",13=>"AccessDenied",16=>"DeviceBusy",17=>"PathAlreadyExists",20=>"NotDir",21=>"IsDir",22=>{if reading {return "Unexpected";}return "BadPathName";},23=>"SystemFdQuotaExceeded",24=>"ProcessFdQuotaExceeded",26=>"FileBusy",27,75=>"FileTooBig",28=>"NoSpaceLeft",30=>"ReadOnlyFileSystem",36=>"NameTooLong",40=>"SymLinkLoop",84=>"BadPathName",95=>"FileLocksUnsupported",104=>"ConnectionResetByPeer",107=>"SocketUnconnected",_=>"Unexpected",}
}
fn inputFailure(candidate: Candidate&,filename: const u8[:],errno: i32,reading: bool) -> Error {var text: u8[>..] = [];format(text,"Unable to read asset: ",ioName(errno,reading));let message,error = candidate.own(text);if error != squid_error::Error.none {return error;}candidate.fail(filename,"asset_input",message);return squid_error::Error.none;}
fn readInput(candidate: Candidate&,filename: const u8[:],path: const u8[:]) -> const u8[:],bool,Error {
    var terminated: u8[>..] = [];terminated.append(path);terminated.push(0);var fd: i32 = -1;
    loop {fd = squid_native::open_read(terminated[0]);if fd >= 0 {break;}let errno = squid_native::last_errno();if errno == 4 {continue;}let error = inputFailure(candidate,filename,errno,false);return default<const u8[:]>(),false,error;}
    fn capture() -> const u8[:],bool,Error {
        let size = squid_native::file_size(fd);
        if size > maximum_file {candidate.fail(filename,"asset_limit","Asset input exceeds 16 MiB");return default<const u8[:]>(),false,squid_error::Error.none;}
        if size > 0 {
            let buf = text_bytes.alloc_slice(size);
            var got: i64 = 0;
            var ok = true;
            while got < size {
                let count = squid_native::read(fd,buf[got],(size - got) as u64);
                if count < 0 {
                    let errno = squid_native::last_errno();
                    if errno == 4 || errno == 110 {continue;}
                    text_bytes.free_slice(buf);
                    let error = inputFailure(candidate,filename,errno,true);
                    return default<const u8[:]>(),false,error;
                }
                if count == 0 {ok = false; break;}
                got += count;
            }
            if ok {
                let text: const u8[:] = buf;
                let push_err = squid_support_pooled_buffer::push(candidate.texts,text,text_runs);
                if push_err != squid_error::Error.none {text_bytes.free_slice(buf);return default<const u8[:]>(),false,push_err;}
                return buf,true,squid_error::Error.none;
            }
            if got == 0 {
                text_bytes.free_slice(buf);
                return default<const u8[:]>(),true,squid_error::Error.none;
            }
            let owned,error = candidate.own(buf[..got]);
            text_bytes.free_slice(buf);
            return owned,error == squid_error::Error.none,error;
        }
        var bytes: u8[>..<] = [];
        var chunk: u8[65536];
        loop {
            let amount = min(65536,maximum_file + 1 - bytes.len);
            let count = squid_native::read(fd,chunk[0],amount as u64);
            if count < 0 {let errno = squid_native::last_errno();if errno == 4 || errno == 110 {continue;}let error = inputFailure(candidate,filename,errno,true);return default<const u8[:]>(),false,error;}
            if count == 0 {break;}
            bytes.append(chunk[..count]);
            if bytes.len > maximum_file {candidate.fail(filename,"asset_limit","Asset input exceeds 16 MiB");return default<const u8[:]>(),false,squid_error::Error.none;}
        }
        let owned,error = candidate.own(bytes);return owned,error == squid_error::Error.none,error;
    }
    let bytes_out,present,error = capture();squid_native::close(fd);return bytes_out,present,error;
}
// Only the project which owns this candidate can supply files. The read set is
// discarded with a rejected build. Repeated reads see the same bytes.
fn readBuildInput(candidate_id:i64,key:u32)->const u8[:],bool {
    let empty=default<const u8[:]>();
    if candidate_id<0 {return empty,false;}
    let candidate .= candidates[candidate_id];
    if key==0 || key>candidate.modules.items.len {return empty,false;}
    let module=candidate.modules.items[key-1];
    if module.definition.kind!=Kind.input || module.hidden {return empty,false;}
    if module.read {return candidate.modules.items[key-1].bytes,true;}
    var bytes=module.bytes;
    if !module.overlaid {
        let captured,present,error=readInput(candidate,module.definition.path,module.canonical);
        if !present || error!=squid_error::Error.none {return empty,false;}bytes=captured;
    }
    if bytes.len>maximum_file || bytes.len>maximum_total-candidate.stats.inputBytes {return empty,false;}
    let hash=digest(bytes);
    var recorded=false;
    for dep in candidate.dependencies.items {if dep.path==module.definition.path {recorded=true;break;}}
    if !recorded {
        let added=candidate.dependencies.push(Dependency{path:module.definition.path,sha256:squid_support::some(hash)},candidate.texts);
        if added!=squid_error::Error.none {return empty,false;}
    }
    candidate.stats.inputBytes+=bytes.len;candidate.stats.parsed++;
    candidate.modules.items[key-1].bytes=registeredText(candidate.texts,bytes);
    candidate.modules.items[key-1].read=true;
    return candidate.modules.items[key-1].bytes,true;
}
fn stageDefinition(candidate_id:i64,unit:u32,binding:u32) {
    if candidate_id<0 {return;}
    let c .= candidates[candidate_id];
    if !c.tracks_inputs {return;}
    for use in c.read_definitions.items {if use.unit==unit && use.binding==binding {return;}}
    squid_support_pooled_buffer::push(c.read_definitions,DefinitionRead{unit,binding},definition_read_runs);
}

fn probeStagedInputs(c:Candidate&,last:const Candidate&,borrowed:const bool[:])->bool {
    if !c.tracks_inputs || c.modules.items.len!=last.modules.items.len {return false;}
    for use in last.read_definitions.items {
        if use.unit==0 || (use.unit as i64)>borrowed.len || !borrowed[use.unit-1] {return false;}
    }
    for previous,index in last.modules.items {
        if !previous.read {continue;}
        let m=c.modules.items[index];
        if m.definition.kind!=Kind.input || m.canonical!=previous.canonical || m.module!=previous.module || m.hidden {return false;}
        if !m.overlaid {
            let bytes,present,error=readInput(c,m.definition.path,m.canonical);
            if error!=squid_error::Error.none || !present {
                c.issue=squid_support::none<Issue>();c.modules.items[index].hidden=true;return false;
            }
            c.modules.items[index].bytes=registeredText(c.texts,bytes);
            c.modules.items[index].overlaid=true;
        }
        if c.modules.items[index].bytes!=previous.bytes {return false;}
    }
    return true;
}

fn commitStagedInputs(c:Candidate&,last:const Candidate&)->bool {
    for previous,index in last.modules.items {
        if previous.read {
            let ignored,found=readBuildInput(c.allocation_index,(index+1) as u32);
            if !found {return false;}
            c.stats.parsed--;c.stats.reused++;
        }
    }
    for use in last.read_definitions.items {squid_support_pooled_buffer::push(c.read_definitions,use,definition_read_runs);}
    return true;
}

// All Core in this build came from precisely the preceding source graph. Probe
// its old file reads before reusing code. On a miss, emission starts a new read
// set, but uses the same file snapshots as the probe.
fn reuseStagedWasm(c:Candidate&,last:const Candidate&,has_external_wasm:bool=false)->bool {
    if (last.cached_wasm.len==0 && !has_external_wasm) || c.modules.items.len!=last.modules.items.len {return false;}
    for previous,index in last.modules.items {
        if !previous.read {continue;}
        let m=c.modules.items[index];
        if m.definition.kind!=Kind.input || m.canonical!=previous.canonical || m.module!=previous.module || m.hidden {return false;}
        if !m.overlaid {
            let bytes,present,error=readInput(c,m.definition.path,m.canonical);
            if error!=squid_error::Error.none || !present {
                // The new branch might bypass this file.
                c.issue=squid_support::none<Issue>();c.modules.items[index].hidden=true;return false;
            }
            c.modules.items[index].bytes=registeredText(c.texts,bytes);
            c.modules.items[index].overlaid=true;
        }
        if c.modules.items[index].bytes!=previous.bytes {return false;}
    }
    if !commitStagedInputs(c,last) {return false;}
    c.reused_wasm=true;
    return true;
}

fn keepStagedWasm(c:Candidate&,wasm:const u8[:],functions:i64,receipt:squid_check_wire_schema::NonStagedReceipt,store_bytes:bool=true)->Error {
    if !c.tracks_inputs {return squid_error::Error.none;}
    for m in c.modules.items {
        if !m.read {continue;}
        if store_bytes {
            let owned,error=c.own(wasm);
            if error!=squid_error::Error.none {return error;}
            c.cached_wasm=registeredText(c.texts,owned);
        }
        c.cached_functions=functions;c.cached_receipt_valid=true;c.cached_receipt=receipt;break;
    }
    return squid_error::Error.none;
}

fn digest(bytes: const u8[:]) -> u8[64] {var state = squid_support_sha256::init();squid_support_sha256::update(state,bytes);let hash = squid_support_sha256::final(state);let alphabet = "0123456789abcdef";var result: u8[64] = [0;64];for byte,index in hash {result[index * 2] = alphabet[byte >> 4];result[index * 2 + 1] = alphabet[byte & 15];}return result;}
fn resourceKey(candidate: Candidate&,path: const u8[:],media: const u8[:],digest: const u8[:]) -> const u8[:],Error {var bytes: u8[>..] = [];var writer = squid_json::Writer {out: bytes,options: squid_json::Options {..},..};writer.beginArray();writer.element(path);writer.element(media);writer.element(digest);writer.endArray();if writer.failure != squid_error::Error.none {return default<const u8[:]>(),writer.failure;}return candidate.own(bytes);}
struct AssetItem {
    module_path: const u8[:],
    input_path: const u8[:],
    definition: Definition,
    input: const u8[:],
    source: const u8[:] = default<const u8[:]>(),
    sha256: u8[64] = [0;64],
    overlaid: bool = false,
    hidden: bool = false,
    reused: bool = false,
    job_id: u32 = 0,
}
fn putU32Le(out: u8[>..<]&, value: u32) {
    var b: u8[4] = [value as! u8, (value >> 8) as! u8, (value >> 16) as! u8, (value >> 24) as! u8];
    out.append(b);
}
fn getU32Le(bytes: const u8[:], at: i64) -> u32 {
    return (bytes[at] as u32) | ((bytes[at + 1] as u32) << 8) | ((bytes[at + 2] as u32) << 16) | ((bytes[at + 3] as u32) << 24);
}
fn runAssetLane(shared: u64, items: const AssetItem[:], jobs: const u32[:]) -> bool {
    var meta: u8[>..<] = [];
    var generated: u8[>..<] = [];
    loop {
        let job = squid_native::persist_claim(shared);
        if job == 0 { return true; }
        if job < 0 { return false; }
        let item = items[jobs[job - 1]];
        let hash = digest(item.input);
        meta.clear();
        generated.clear();
        meta.push(0);
        meta.append(hash[..]);
        generated.push(0);
        if item.definition.kind == Kind.wgsl {
            let produced, error = squid_backend_native_asset_wgsl::generate(item.input);
            if error != squid_error::Error.none { return false; }
            var g = produced;
            match g {
                source value => { generated.append(value.bytes); },
                issue value => {
                    let iss = value.value;
                    meta[0] = 1;
                    putU32Le(meta, iss.start);
                    putU32Le(meta, iss.end);
                    putU32Le(meta, iss.code.len as u32);
                    putU32Le(meta, iss.message.len as u32);
                    meta.append(iss.code);
                    meta.append(iss.message);
                },
            }
            g.deinit();
        } else if item.definition.kind != Kind.reference {
            var kind = squid_backend_native_asset_readers::Kind.json;
            match item.definition.kind {
                json => { kind = squid_backend_native_asset_readers::Kind.json; },
                catalog => { kind = squid_backend_native_asset_readers::Kind.catalog; },
                text => { kind = squid_backend_native_asset_readers::Kind.text; },
                tunables => { kind = squid_backend_native_asset_readers::Kind.tunables; },
                _ => { abort("invalid native reader kind"); },
            }
            let produced, error = squid_backend_native_asset_readers::generate(kind, item.input);
            if error != squid_error::Error.none { return false; }
            var g = produced;
            match g {
                source value => { generated.append(value.bytes); },
                issue value => {
                    let iss = value.value;
                    meta[0] = 1;
                    putU32Le(meta, iss.start);
                    putU32Le(meta, iss.end);
                    putU32Le(meta, iss.code.len as u32);
                    putU32Le(meta, iss.message.len as u32);
                    meta.append(iss.code);
                    meta.append(iss.message);
                },
            }
            g.deinit();
        }
        let id = job as u32;
        if !squid_native::persist_publish(shared, id, 1, meta[0], meta.len as u64) ||
           !squid_native::persist_publish(shared, id, 2, generated[0], generated.len as u64) { return false; }
    }
}
fn prepare(self_: Session&,entry: const u8[:],sources: const Source[:],asset_sources: const Source[:]) -> Candidate?,Error {
    if candidates.len >= 4294967295 {return null,squid_error::Error.out_of_memory;}let candidate_index=candidates.alloc_index(Candidate {owner_id: squid_native::fresh_owner_id(),..});let candidate:Candidate& =candidates[candidate_index];candidate.allocation_index=candidate_index;let overlay,overlay_error = squid_reuse_source_overlays::init(asset_sources,squid_reuse_project::Options {..});if overlay_error != squid_error::Error.none {candidate.deinit();return null,overlay_error;}var overrides = overlay;var order = DefinitionOrder {..};var discovered = DiscoveredDefinitions {..};var path_cache = squid_reuse_source_overlays::PathCache {..};
    fn capture() -> Error {
        let imported = order.appendIndices(0,self_.options.imports.len);if imported != squid_error::Error.none {return imported;}for root in self_.options.roots {let error = discover(candidate,path_cache,root,overrides,discovered);if error != squid_error::Error.none {return error;}}let appended = order.appendIndices(self_.options.imports.len as u32,discovered.items.len);if appended != squid_error::Error.none {return appended;}if order.items.len > 4096 {return squid_error::Error.asset_limit;}
        let definitions=DefinitionSources{self_.options.imports,discovered.items};
        for position in 0..order.items.len {let definition=definitions.definitionAt(order.items[position]);if !validPath(definition.module) || !validPath(definition.path) {return squid_error::Error.invalid_native_assets;}}
        for index in 1..order.items.len {let item=order.items[index];var at=index;while at>0 && definitionLess(definitions.definitionAt(item),definitions.definitionAt(order.items[at-1])) {order.items[at]=order.items[at-1];at--;}order.items[at]=item;}
        let canonical_entry,entry_error = candidate.canonical(path_cache,entry);if entry_error != squid_error::Error.none {return entry_error;}var source_names: dictionary<const u8[:],bool> = dictionary<const u8[:],bool> {};for source in sources {let name,error = candidate.canonical(path_cache,source.path);if error != squid_error::Error.none {return error;}if source_names.get(name) {return squid_error::Error.duplicate_source_path;}source_names.insert(name,true);}var module_names: dictionary<const u8[:],bool> = dictionary<const u8[:],bool> {};var loads: dictionary<const u8[:],const u8[:]> = dictionary<const u8[:],const u8[:]> {};
        var prev_by_module: dictionary<const u8[:],i64> = dictionary<const u8[:],i64> {};
        let prev_last .= self_.last;
        if prev_last {
            for old_m,oi in prev_last.modules.items {
                prev_by_module.insert(old_m.module,oi);
            }
        }
        var items: AssetItem[>..<] = [];
        var jobs: u32[>..<] = [];
        var pending_read_issue: squid_support::Option<Issue> = squid_support::none<Issue>();
        for position in 0..order.items.len {
            let borrowed_definition=definitions.definitionAt(order.items[position]);
            let owned,definition_error = candidate.copyDefinition(borrowed_definition);if definition_error != squid_error::Error.none {return definition_error;}let definition = owned;let module_path,module_error = candidate.canonical(path_cache,definition.module);if module_error != squid_error::Error.none {return module_error;}if !validPath(module_path) {return squid_error::Error.invalid_native_assets;}if module_names.get(module_path) || source_names.get(module_path) || module_path == canonical_entry {return squid_error::Error.duplicate_asset_module;}module_names.insert(module_path,true);
            let input_path,input_error = candidate.canonical(path_cache,definition.path);if input_error != squid_error::Error.none {return input_error;}if !validPath(input_path) {return squid_error::Error.invalid_native_assets;}if definition.kind == Kind.input {
                candidate.tracks_inputs=true;
                var text:u8[>..]=[];format(text,"pub const file: U32 = ",items.len+1,"\n");
                let source,error=candidate.own(text);if error!=squid_error::Error.none {return error;}
                let override .= overrides.files().get(input_path);
                var bytes:const u8[:]=default<const u8[:]>();var hidden=false;var overlaid=false;
                if override {
                    overlaid=true;hidden=!override.present;
                    if !hidden {let copied,error=candidate.own(override.value);if error!=squid_error::Error.none {return error;}bytes=copied;}
                }
                items.push(AssetItem{module_path:module_path,input_path:input_path,definition:definition,input:bytes,source:source,overlaid:overlaid,hidden:hidden,..});
                continue;
            }
            var read_failed = false;
            let loaded_bytes: const u8[:] = {
                let old .= loads.get(input_path);
                if old { let cached: const u8[:] = old; registeredText(candidate.texts, cached) }
                else {
                    let bytes: const u8[:] = {
                        let overridden .= overrides.files().get(input_path);
                        if overridden {
                            if !overridden.present { candidate.fail(definition.path,"asset_missing","Asset hidden by overlay"); read_failed = true; default<const u8[:]>() }
                            else { let copied,error = candidate.own(overridden.value); if error != squid_error::Error.none { return error; } copied }
                        } else {
                            let copied,present,error = readInput(candidate,definition.path,input_path);
                            if error != squid_error::Error.none { return error; }
                            if !present { read_failed = true; default<const u8[:]>()} else { copied }
                        }
                    };
                    if !read_failed {
                        if bytes.len > maximum_file { candidate.fail(definition.path,"asset_limit","Asset input exceeds 16 MiB"); read_failed = true; }
                        else if bytes.len > max(maximum_total - candidate.stats.inputBytes, 0) { candidate.fail(definition.path,"asset_limit","Asset inputs exceed 64 MiB"); read_failed = true; }
                        else { candidate.stats.inputBytes += bytes.len; loads.insert(input_path, bytes); }
                    }
                    bytes
                }
            };
            if read_failed {
                pending_read_issue = candidate.issue;
                candidate.issue = squid_support::none<Issue>();
                break;
            }
            var old = squid_support::none<Module>();
            if prev_last {
                let pi .= prev_by_module.get(module_path);
                if pi {
                    let prev_m = prev_last.modules.items[pi];
                    if prev_m.definition.kind == definition.kind && prev_m.canonical == input_path && prev_m.bytes == loaded_bytes {
                        old = squid_support::some<Module>(prev_m);
                    }
                }
            }
            if old.present {
                var reused_source: const u8[:] = default<const u8[:]>();
                if definition.kind != Kind.reference {
                    let copied, error = candidate.own(old.value.source);
                    if error != squid_error::Error.none { return error; }
                    reused_source = copied;
                }
                items.push(AssetItem{module_path:module_path,input_path:input_path,definition:definition,input:loaded_bytes,source:reused_source,sha256:old.value.sha256,reused:true,..});
            } else {
                let job_id = (jobs.len + 1) as u32;
                jobs.push(items.len as u32);
                items.push(AssetItem{module_path:module_path,input_path:input_path,definition:definition,input:loaded_bytes,job_id:job_id,..});
            }
        }
        var shared: u64 = 0;
        let width: i64 = min(8, min(jobs.len, squid_native::available_workers() as i64));
        if jobs.len >= 8 && width > 1 && squid_native::platform_is_linux() != 0 {
            let opened = squid_native::persist_open(jobs.len as u32);
            if opened != 0 {
                var registered = true;
                for job_idx, pos in jobs {
                    if !squid_native::persist_node(opened, (pos + 1) as u32, items[job_idx].input.len as u32) { registered = false; break; }
                }
                if registered {
                    var pids: i64[8] = [0; 8];
                    for lane in 1..width {
                        let pid = squid_native::fork_process();
                        if pid == 0 {
                            if !runAssetLane(opened, items[..], jobs[..]) { squid_native::persist_fail(opened); squid_native::job_exit(1); }
                            squid_native::job_exit(0);
                        }
                        if pid > 0 { pids[lane] = pid; }
                    }
                    var all_ok = runAssetLane(opened, items[..], jobs[..]);
                    for lane in 1..width {
                        if pids[lane] > 0 && !squid_native::wait_success(pids[lane] as u32) { all_ok = false; }
                    }
                    if all_ok { shared = opened; } else { squid_native::persist_close(opened); }
                } else {
                    squid_native::persist_close(opened);
                }
            }
        }
        var meta_buf: u8[>..<] = [];
        var gen_buf: u8[>..<] = [];
        for item in items {
            if item.definition.kind == Kind.input {
                let added = candidate.modules.push(Module{module:item.module_path,canonical:item.input_path,definition:item.definition,source:item.source,bytes:item.input,overlaid:item.overlaid,hidden:item.hidden,..},candidate.texts);
                if added != squid_error::Error.none { if shared != 0 { squid_native::persist_close(shared); } return added; }
                continue;
            }
            var hash: u8[64] = item.sha256;
            var source: const u8[:] = registeredText(candidate.texts, item.source);
            var got_parallel = false;
            if !item.reused && shared != 0 && item.job_id != 0 {
                let meta_size = squid_native::persist_size(shared, item.job_id, 1);
                if meta_size >= 65 {
                    meta_buf.resize(meta_size, 0);
                    if squid_native::persist_read(shared, item.job_id, 1, meta_buf[0], meta_size as u64) {
                        for k in 0..64 { hash[k] = meta_buf[1 + k]; }
                        got_parallel = true;
                        var dependency_exists = false;
                        for dependency in candidate.dependencies.items { if dependency.path == item.definition.path { dependency_exists = true; break; } }
                        if !dependency_exists {
                            let appended = candidate.dependencies.push(Dependency{path:item.definition.path,sha256:squid_support::some(hash)},candidate.texts);
                            if appended != squid_error::Error.none { squid_native::persist_close(shared); return appended; }
                        }
                        if meta_buf[0] == 1 {
                            let start = getU32Le(meta_buf[..], 65);
                            let end = getU32Le(meta_buf[..], 69);
                            let code_len = getU32Le(meta_buf[..], 73) as i64;
                            let msg_len = getU32Le(meta_buf[..], 77) as i64;
                            let code_bytes = meta_buf[81..81 + code_len];
                            let msg_bytes = meta_buf[81 + code_len..81 + code_len + msg_len];
                            let message, merr = candidate.own(msg_bytes);
                            if merr != squid_error::Error.none { squid_native::persist_close(shared); return merr; }
                            let code, cerr = candidate.own(code_bytes);
                            if cerr != squid_error::Error.none { squid_native::persist_close(shared); return cerr; }
                            candidate.issue = squid_support::some(Issue{filename:registeredText(candidate.texts,item.definition.path),start:start,end:end,code:registeredText(candidate.texts,code),message:registeredText(candidate.texts,message)});
                            squid_native::persist_close(shared);
                            return squid_error::Error.none;
                        }
                        if item.definition.kind == Kind.reference {
                            var found = false; assert(item.definition.mediaType.present);
                            for resource in candidate.resources.items { if resource.path == item.input_path && resource.mediaType == item.definition.mediaType.value && resource.sha256 == hash { found = true; break; } }
                            if !found {
                                let key, key_error = resourceKey(candidate, item.input_path, item.definition.mediaType.value, hash);
                                if key_error != squid_error::Error.none { squid_native::persist_close(shared); return key_error; }
                                let appended = candidate.resources.push(Resource{id:0,path:item.input_path,mediaType:item.definition.mediaType.value,sha256:hash,bytes:item.input,key:key},candidate.texts);
                                if appended != squid_error::Error.none { squid_native::persist_close(shared); return appended; }
                            }
                            candidate.stats.parsed++;
                        } else {
                            let gen_size = squid_native::persist_size(shared, item.job_id, 2);
                            if gen_size >= 1 {
                                gen_buf.resize(gen_size, 0);
                                if !squid_native::persist_read(shared, item.job_id, 2, gen_buf[0], gen_size as u64) { squid_native::persist_close(shared); return squid_error::Error.io; }
                                let copied, cerr = candidate.own(gen_buf[1..gen_size]);
                                if cerr != squid_error::Error.none { squid_native::persist_close(shared); return cerr; }
                                source = copied;
                                candidate.stats.parsed++;
                            } else {
                                got_parallel = false;
                            }
                        }
                    }
                }
            }
            if !got_parallel {
                if !item.reused { hash = digest(item.input); }
                var dependency_exists = false;
                for dependency in candidate.dependencies.items { if dependency.path == item.definition.path { dependency_exists = true; break; } }
                if !dependency_exists {
                    let appended = candidate.dependencies.push(Dependency{path:item.definition.path,sha256:squid_support::some(hash)},candidate.texts);
                    if appended != squid_error::Error.none { if shared != 0 { squid_native::persist_close(shared); } return appended; }
                }
                if item.definition.kind == Kind.reference {
                    var found = false; assert(item.definition.mediaType.present);
                    for resource in candidate.resources.items { if resource.path == item.input_path && resource.mediaType == item.definition.mediaType.value && resource.sha256 == hash { found = true; break; } }
                    if !found {
                        let key, key_error = resourceKey(candidate, item.input_path, item.definition.mediaType.value, hash);
                        if key_error != squid_error::Error.none { if shared != 0 { squid_native::persist_close(shared); } return key_error; }
                        let appended = candidate.resources.push(Resource{id:0,path:item.input_path,mediaType:item.definition.mediaType.value,sha256:hash,bytes:item.input,key:key},candidate.texts);
                        if appended != squid_error::Error.none { if shared != 0 { squid_native::persist_close(shared); } return appended; }
                    }
                    if item.reused { candidate.stats.reused++; } else { candidate.stats.parsed++; }
                } else if item.reused {
                    candidate.stats.reused++;
                } else {
                    if item.definition.kind == Kind.wgsl {
                        let produced, error = squid_backend_native_asset_wgsl::generate(item.input); if error != squid_error::Error.none { if shared != 0 { squid_native::persist_close(shared); } return error; }
                        var generated = produced; var generated_error = squid_error::Error.none;
                        match generated { source value => { let copied, error = candidate.own(value.bytes); source = copied; generated_error = error; }, issue value => { let issue = value.value; let message, error = candidate.own(issue.message); generated_error = error; if error == squid_error::Error.none { let code, code_error = candidate.own(issue.code); generated_error = code_error; if code_error == squid_error::Error.none { candidate.issue = squid_support::some(Issue{filename:registeredText(candidate.texts,item.definition.path),start:issue.start,end:issue.end,code:registeredText(candidate.texts,code),message:registeredText(candidate.texts,message)}); } } }, }
                        generated.deinit(); if generated_error != squid_error::Error.none { if shared != 0 { squid_native::persist_close(shared); } return generated_error; } if candidate.issue.present { if shared != 0 { squid_native::persist_close(shared); } return squid_error::Error.none; }
                    } else {
                        var kind = squid_backend_native_asset_readers::Kind.json; match item.definition.kind { json => { kind = squid_backend_native_asset_readers::Kind.json; }, catalog => { kind = squid_backend_native_asset_readers::Kind.catalog; }, text => { kind = squid_backend_native_asset_readers::Kind.text; }, tunables => { kind = squid_backend_native_asset_readers::Kind.tunables; }, _ => { abort("invalid native reader kind"); }, }
                        let produced, error = squid_backend_native_asset_readers::generate(kind, item.input); if error != squid_error::Error.none { if shared != 0 { squid_native::persist_close(shared); } return error; }
                        var generated = produced; var generated_error = squid_error::Error.none;
                        match generated { source value => { let copied, error = candidate.own(value.bytes); source = copied; generated_error = error; }, issue value => { let issue = value.value; let message, error = candidate.own(issue.message); generated_error = error; if error == squid_error::Error.none { let code, code_error = candidate.own(issue.code); generated_error = code_error; if code_error == squid_error::Error.none { candidate.issue = squid_support::some(Issue{filename:registeredText(candidate.texts,item.definition.path),start:issue.start,end:issue.end,code:registeredText(candidate.texts,code),message:registeredText(candidate.texts,message)}); } } }, }
                        generated.deinit(); if generated_error != squid_error::Error.none { if shared != 0 { squid_native::persist_close(shared); } return generated_error; } if candidate.issue.present { if shared != 0 { squid_native::persist_close(shared); } return squid_error::Error.none; }
                    }
                    candidate.stats.parsed++;
                }
            }
            let appended = candidate.modules.push(Module{module:item.module_path,definition:item.definition,canonical:item.input_path,bytes:item.input,source:source,sha256:hash,..},candidate.texts);
            if appended != squid_error::Error.none { if shared != 0 { squid_native::persist_close(shared); } return appended; }
        }
        if shared != 0 { squid_native::persist_close(shared); }
        if pending_read_issue.present { candidate.issue = pending_read_issue; return squid_error::Error.none; }
        for index in 1..candidate.resources.items.len {let item = candidate.resources.items[index];var at = index;while at > 0 && resourceLess(item,candidate.resources.items[at - 1]) {candidate.resources.items[at] = candidate.resources.items[at - 1];at--;}candidate.resources.items[at] = item;}for index in 0..candidate.resources.items.len {candidate.resources.items[index].id = (index + 1) as u32;}
        for index in 0..candidate.modules.items.len {
            let module = candidate.modules.items[index];
            if module.definition.kind == Kind.reference {assert(module.definition.ty.present && module.definition.export_name.present && module.definition.mediaType.present);for resource in candidate.resources.items {if resource.path != module.canonical || resource.mediaType != module.definition.mediaType.value {continue;}var text: u8[>..] = [];let ty = module.definition.ty.value;format(text,"pub type ",ty," is data = $",ty," U32\npub const ",module.definition.export_name.value,": ",ty," = ($",ty," ",resource.id,")\n");let source,error = candidate.own(text);if error != squid_error::Error.none {return error;}candidate.modules.items[index].source = registeredText(candidate.texts,source);break;}}
            let source = candidate.modules.items[index].source;if source.len > maximum_file || source.len > max(maximum_total - candidate.stats.generatedBytes,0) {return squid_error::Error.asset_limit;}candidate.stats.generatedBytes += source.len;let appended = candidate.sources.push(Source {path: module.module,contents: squid_support::some<const u8[:]>(source)},candidate.texts);if appended != squid_error::Error.none {return appended;}
        }
        for index in 1..candidate.dependencies.items.len {let item = candidate.dependencies.items[index];var at = index;while at > 0 && dependencyLess(item,candidate.dependencies.items[at - 1]) {candidate.dependencies.items[at] = candidate.dependencies.items[at - 1];at--;}candidate.dependencies.items[at] = item;}return squid_error::Error.none;
    }
    let error = capture();path_cache.deinit();discovered.deinit();order.deinit();overrides.deinit();if error != squid_error::Error.none {candidate.deinit();return null,error;}return candidate,squid_error::Error.none;
}
