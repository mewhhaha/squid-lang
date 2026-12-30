// Source loading retains separate syntax owners and numeric import edges.
namespace squid_reuse_project;
namespace err = squid_error;
namespace ast = squid_parse_ast;
namespace project_check = squid_reuse_project_check;
namespace opt = squid_support;
namespace buffers = squid_support_pooled_buffer;
import std;
import phase_profile;
import dictionary;
import parse.ast;
import parse.lexer;
import parse.parser;
import parse.token;
import parse.symbols;
import parse.syntax_diagnostics;
import reuse.frozen_dependency;
import reuse.dependency_relink;
import reuse.dependency_payload;
import support.error;
import support.bytes;
import support.option;
import support.native;
import support.io;
import support.path;
import support.pooled_buffer;
import support.pooled_map;
import reuse.project_check;
import reuse.parse_batch;
import reuse.parse_packet;
import reuse.persistent_names;
type Error = err::Error;
type UnitId = u32;
type Symbol = squid_parse_symbols::Symbol;
type Span = ast::Span;
struct DeclarationId { unit: UnitId, node: ast::Id }
struct Range { start: u32=0, len: u32=0 }
struct Alias { prefix: const u8[:], root: const u8[:] }
enum InputMode { project, source }
struct Options {
    input_mode: InputMode=InputMode.project, prelude_path: opt::Option<const u8[:]>, std_root: opt::Option<const u8[:]>,
    aliases: const Alias[:]=default<const Alias[:]>(), max_source_bytes: i64=16777216, max_total_source_bytes: i64=67108864, max_files: i64=4096,
}
enum Code { import_path, missing_file, import_cycle, duplicate_alias, invalid_alias, source_limit, file_limit, io_error, lexical_error, syntax_error, invalid_prelude }
struct Diagnostic {
    unit: UnitId, span: Span, code: Code, target: Symbol=0, cause: opt::Option<const u8[:]>,
    lex_code: opt::Option<squid_parse_lexer::Code>, parse_code: opt::Option<ast::Code>,
    publication: opt::Option<squid_parse_syntax_diagnostics::Publication>, parse_detail: opt::Option<ast::Diagnostic>, lexical_details: const squid_parse_lexer::Diagnostic[:]=default<const squid_parse_lexer::Diagnostic[:]>(),
}
fn codeName(self_: Diagnostic) -> const u8[:] {
    if self_.lex_code.present { return squid_parse_lexer::code_name(self_.lex_code.value); }
    if self_.parse_code.present { return ast::code_name(self_.parse_code.value); }
    match self_.code {
        import_path => "import_path", missing_file => "missing_file", import_cycle => "import_cycle", duplicate_alias => "duplicate_alias",
        invalid_alias => "invalid_alias", source_limit => "source_limit", file_limit => "file_limit", io_error => "io_error",
        lexical_error => "lexical_error", syntax_error => "syntax_error", invalid_prelude => "invalid_prelude",
    }
}
fn message(self_: Diagnostic) -> const u8[:] {
    if self_.lex_code.present { return squid_parse_lexer::message(squid_parse_lexer::Diagnostic {self_.lex_code.value,self_.span.start,self_.span.end, ..}); }
    if self_.parse_code.present { return ast::message(ast::Diagnostic {code:self_.parse_code.value,start:self_.span.start,end:self_.span.end, ..}); }
    match self_.code {
        import_path => "Import requires a relative path or an explicitly configured directory alias", missing_file => "Imported source file does not exist",
        import_cycle => "Source import cycle", duplicate_alias => "Import aliases must have distinct names",
        invalid_alias => "Directory aliases need a nonempty prefix ending in '/' and a local root", source_limit => "Project source byte budget exceeded",
        file_limit => "Project source file budget exceeded", io_error => "Unable to read source file", lexical_error => "Invalid source token",
        syntax_error => "Invalid source syntax", invalid_prelude => "Prelude requires a nonempty local source path",
    }
}
struct Import { declaration: DeclarationId, target: UnitId=0, path: Symbol, namespace_: Symbol, bindings: ast::List, span: Span }
struct Unit {
    filename: Symbol, source: const u8[:], source_slot:u32=0, tree: ast::Tree, imports: Range=Range {..}, implicit_prelude: bool=false, is_std: bool=false,
    parse_start:i64=0, parse_end:i64=0, parse_names:const u32[:]=default<const u32[:]>(), visible_names:i64=0,
    deferred_parse_id:u32=0, deferred_node_count:i64=0, deferred_live_values:bool=false,
    deferred_imports:Range=Range{..}, deferred_contracts:Range=Range{..}, deferred_gen_pairs:Range=Range{..},
}
// A retained project and its speculative successor may share immutable
// source runs. Either can be destroyed first, including on a failed build.
reusable var source_refs:u32[>..]=[];
fn shareSource(old:const Unit&,bytes:const u8[:])->const u8[:],u32 {
    if old.source_slot==0 || !squid_native::sameBytes(old.source,bytes) {
        return default<const u8[:]>(),0;
    }
    let at=old.source_slot-1;
    assert(source_refs[at]>0 && source_refs[at]<0xffffffff);
    source_refs[at]++;
    return owned_source.realloc_slice(old.source,old.source.len),old.source_slot;
}
fn sameSource(left:const Unit&,right:const Unit&)->bool {
    return (left.source_slot!=0 && left.source_slot==right.source_slot) ||
        squid_native::sameBytes(left.source,right.source);
}
reusable[] var owned_source: u8[>..]=[];
reusable[] var owned_lexical: squid_parse_lexer::Diagnostic[>..]=[];
fn copySource(bytes: const u8[:]) -> const u8[:] { if bytes.len==0 {return default<const u8[:]>();} let result=owned_source.alloc_slice(bytes.len); result.move_from(bytes); return result; }
fn releaseSource(bytes: const u8[:]) { if bytes.len==0 {return;} owned_source.free_slice(bytes); }
fn copyLexical(values: const squid_parse_lexer::Diagnostic[:]) -> const squid_parse_lexer::Diagnostic[:] {if values.len==0 {return default<const squid_parse_lexer::Diagnostic[:]>();}let result=owned_lexical.alloc_slice(values.len);result.move_from(values);return result;}
fn releaseLexical(values: const squid_parse_lexer::Diagnostic[:]) {if values.len==0 {return;}owned_lexical.free_slice(values);}
fn ownCause(value:opt::Option<const u8[:]>)->opt::Option<const u8[:]> {if !value.present {return opt::none<const u8[:]>();}return opt::some<const u8[:]>(copySource(value.value));}
fn ownPublication(value:opt::Option<squid_parse_syntax_diagnostics::Publication>)->opt::Option<squid_parse_syntax_diagnostics::Publication> {
    if !value.present {return opt::none<squid_parse_syntax_diagnostics::Publication>();}
    let old=value.value;
    return opt::some(squid_parse_syntax_diagnostics::Publication{cause:old.cause,code:copySource(old.code),span:old.span,message:copySource(old.message),has_expected_token:old.has_expected_token,expected_token:old.expected_token,has_actual_token:old.has_actual_token,actual_token:old.actual_token});
}
fn ownDiagnostic(value:Diagnostic)->Diagnostic {return Diagnostic{unit:value.unit,span:value.span,code:value.code,target:value.target,cause:ownCause(value.cause),lex_code:value.lex_code,parse_code:value.parse_code,publication:ownPublication(value.publication),parse_detail:value.parse_detail,lexical_details:copyLexical(value.lexical_details)};}
// Only the Project-owned diagnostic contract admits these registered payload runs.
fn canonicalOwnedDiagnostic(value:Diagnostic)->Diagnostic {
 var cause=opt::none<const u8[:]>();if value.cause.present {let text=owned_source.realloc_slice(value.cause.value,value.cause.value.len);assert(opt::same_slice_identity(text,value.cause.value));cause=opt::some<const u8[:]>(text);}
 var publication=opt::none<squid_parse_syntax_diagnostics::Publication>();if value.publication.present {let old=value.publication.value;let code=owned_source.realloc_slice(old.code,old.code.len);let message=owned_source.realloc_slice(old.message,old.message.len);assert(opt::same_slice_identity(code,old.code) && opt::same_slice_identity(message,old.message));publication=opt::some(squid_parse_syntax_diagnostics::Publication{cause:old.cause,code:code,span:old.span,message:message,has_expected_token:old.has_expected_token,expected_token:old.expected_token,has_actual_token:old.has_actual_token,actual_token:old.actual_token});}
 let lexical=owned_lexical.realloc_slice(value.lexical_details,value.lexical_details.len);assert(opt::same_slice_identity(lexical,value.lexical_details));
 return Diagnostic{unit:value.unit,span:value.span,code:value.code,target:value.target,cause:cause,lex_code:value.lex_code,parse_code:value.parse_code,publication:publication,parse_detail:value.parse_detail,lexical_details:lexical};
}
fn deinit(self_:Diagnostic&) {if self_.cause.present {releaseSource(self_.cause.value);}if self_.publication.present {releaseSource(self_.publication.value.code);releaseSource(self_.publication.value.message);}releaseLexical(self_.lexical_details);self_=default<Diagnostic>();}
fn canonicalUnit(value:Unit)->Unit {return Unit{filename:value.filename,source:owned_source.realloc_slice(value.source,value.source.len),source_slot:value.source_slot,tree:ast::canonical(value.tree),imports:value.imports,implicit_prelude:value.implicit_prelude,is_std:value.is_std,parse_start:value.parse_start,parse_end:value.parse_end,parse_names:value.parse_names,visible_names:value.visible_names,deferred_parse_id:value.deferred_parse_id,deferred_node_count:value.deferred_node_count,deferred_live_values:value.deferred_live_values,deferred_imports:value.deferred_imports,deferred_contracts:value.deferred_contracts,deferred_gen_pairs:value.deferred_gen_pairs};}
fn isPathSep(byte:u8)->bool {return byte=='/' as u8 || byte=='\\' as u8;}
fn pathUnderRoot(canonical:const u8[:],root:const u8[:])->bool {
    if root.len==0 || canonical.len<=root.len {return false;}
    if isPathSep(root[root.len-1]) {return starts(canonical,root);}
    return starts(canonical,root) && isPathSep(canonical[root.len]);
}
fn isStdPath(canonical:const u8[:],options:Options,canonical_std_root:const u8[:]=default<const u8[:]>())->bool {
    if canonical_std_root.len!=0 && pathUnderRoot(canonical,canonical_std_root) {return true;}
    if !options.std_root.present {return false;}
    return pathUnderRoot(canonical,options.std_root.value);
}
fn deinit(self_: Unit&) {self_.tree.deinit();project_check::releaseOwned(self_.parse_names);
    if self_.source_slot==0 {releaseSource(self_.source);}
    else {
        let at=self_.source_slot-1;
        assert(source_refs[at]>0);
        source_refs[at]--;
        if source_refs[at]==0 {releaseSource(self_.source);source_refs.free(at);}
        self_.source_slot=0;
    }
    self_.source=default<const u8[:]>();
}
struct UnitBuffer {storage:Unit[:]=default<Unit[:]>(),items:Unit[:]=default<Unit[:]>(),len:i64=0,failure:Error=Error.none}
reusable[] var project_UnitBuffer_runs:Unit[>..]=[];
var inactive_UnitBuffer:UnitBuffer=UnitBuffer {..};
fn ensure(self_:UnitBuffer&,minimum:i64)->Error { return buffers::ensureChecked(self_, minimum, project_UnitBuffer_runs); }
fn push(self_:UnitBuffer&,value:Unit)->Error {if self_.failure!=Error.none {return self_.failure;}let length=self_.items.len;self_.failure=buffers::ensure(self_,length+1,project_UnitBuffer_runs);if self_.failure!=Error.none {return self_.failure;}let storage=project_UnitBuffer_runs.realloc_slice(self_.storage,self_.storage.len);assert(opt::same_slice_identity(storage,self_.storage));storage[length]=canonicalUnit(value);self_.items=storage[..length+1];self_.len=self_.items.len;return self_.failure;}
fn append(self_:UnitBuffer&,values:const Unit[:])->Error {if self_.failure!=Error.none {return self_.failure;}let length=self_.items.len;if values.len>0x7fffffffffffffff-length {self_.failure=Error.out_of_memory;return self_.failure;}self_.failure=buffers::ensure(self_,length+values.len,project_UnitBuffer_runs);if self_.failure!=Error.none {return self_.failure;}let storage=project_UnitBuffer_runs.realloc_slice(self_.storage,self_.storage.len);assert(opt::same_slice_identity(storage,self_.storage));for value,index in values {storage[length+index]=canonicalUnit(value);}self_.items=storage[..length+values.len];self_.len=self_.items.len;return self_.failure;}
fn resize(self_:UnitBuffer&,length:i64) {buffers::resize(self_,length);self_.len=length;}
fn clear(self_:UnitBuffer&) {buffers::clear(self_);self_.len=0;self_.failure=Error.none;}
fn deinit(self_:UnitBuffer&) {buffers::deinit(self_,project_UnitBuffer_runs);self_.len=0;self_.failure=Error.none;}
struct WordBuffer {storage:u32[:]=default<u32[:]>(),items:u32[:]=default<u32[:]>(),len:i64=0,failure:Error=Error.none}
reusable[] var project_WordBuffer_runs:u32[>..]=[];
var inactive_WordBuffer:WordBuffer=WordBuffer {..};
fn ensure(self_:WordBuffer&,minimum:i64)->Error { return buffers::ensureChecked(self_, minimum, project_WordBuffer_runs); }
fn push(self_:WordBuffer&,value:u32)->Error {if self_.failure!=Error.none {return self_.failure;}self_.failure=buffers::push(self_,value,project_WordBuffer_runs);self_.len=self_.items.len;return self_.failure;}
fn append(self_:WordBuffer&,values:const u32[:])->Error {if self_.failure!=Error.none {return self_.failure;}self_.failure=buffers::append(self_,values,project_WordBuffer_runs);self_.len=self_.items.len;return self_.failure;}
fn resize(self_:WordBuffer&,length:i64) {buffers::resize(self_,length);self_.len=length;}
fn clear(self_:WordBuffer&) {buffers::clear(self_);self_.len=0;self_.failure=Error.none;}
fn deinit(self_:WordBuffer&) {buffers::deinit(self_,project_WordBuffer_runs);self_.len=0;self_.failure=Error.none;}
struct ImportBuffer {storage:Import[:]=default<Import[:]>(),items:Import[:]=default<Import[:]>(),len:i64=0,failure:Error=Error.none}
reusable[] var project_ImportBuffer_runs:Import[>..]=[];
var inactive_ImportBuffer:ImportBuffer=ImportBuffer {..};
fn ensure(self_:ImportBuffer&,minimum:i64)->Error { return buffers::ensureChecked(self_, minimum, project_ImportBuffer_runs); }
fn push(self_:ImportBuffer&,value:Import)->Error {if self_.failure!=Error.none {return self_.failure;}self_.failure=buffers::push(self_,value,project_ImportBuffer_runs);self_.len=self_.items.len;return self_.failure;}
fn append(self_:ImportBuffer&,values:const Import[:])->Error {if self_.failure!=Error.none {return self_.failure;}self_.failure=buffers::append(self_,values,project_ImportBuffer_runs);self_.len=self_.items.len;return self_.failure;}
fn resize(self_:ImportBuffer&,length:i64) {buffers::resize(self_,length);self_.len=length;}
fn clear(self_:ImportBuffer&) {buffers::clear(self_);self_.len=0;self_.failure=Error.none;}
fn deinit(self_:ImportBuffer&) {buffers::deinit(self_,project_ImportBuffer_runs);self_.len=0;self_.failure=Error.none;}
struct DiagnosticBuffer {storage:Diagnostic[:]=default<Diagnostic[:]>(),items:Diagnostic[:]=default<Diagnostic[:]>(),len:i64=0,failure:Error=Error.none}
reusable[] var project_DiagnosticBuffer_runs:Diagnostic[>..]=[];
var inactive_DiagnosticBuffer:DiagnosticBuffer=DiagnosticBuffer {..};
fn ensure(self_:DiagnosticBuffer&,minimum:i64)->Error { return buffers::ensureChecked(self_, minimum, project_DiagnosticBuffer_runs); }
fn push(self_:DiagnosticBuffer&,value:Diagnostic)->Error {let length=self_.items.len;let error=self_.ensure(length+1);if error!=Error.none {return error;}self_.storage[length]=ownDiagnostic(value);self_.items=self_.storage[..length+1];self_.len=self_.items.len;return Error.none;}
// Admit storage before snapshotting a lexer scratch slice into an owned record.
fn pushLexical(self_:DiagnosticBuffer&,unit:UnitId,span:Span,lex_code:squid_parse_lexer::Code,publication:squid_parse_syntax_diagnostics::Publication,lexical:const squid_parse_lexer::Diagnostic[:])->Error {
 let length=self_.items.len;let error=self_.ensure(length+1);if error!=Error.none {return error;}
 self_.storage[length]=Diagnostic{unit:unit,span:span,code:Code.lexical_error,lex_code:opt::some(lex_code),publication:ownPublication(opt::some(publication)),lexical_details:copyLexical(lexical),..};
 self_.items=self_.storage[..length+1];self_.len=self_.items.len;return Error.none;
}
fn append(self_:DiagnosticBuffer&,values:const Diagnostic[:])->Error {let length=self_.items.len;if values.len>0x7fffffffffffffff-length {self_.failure=Error.out_of_memory;return self_.failure;}let error=self_.ensure(length+values.len);if error!=Error.none {return error;}for value,index in values {self_.storage[length+index]=ownDiagnostic(value);}self_.items=self_.storage[..length+values.len];self_.len=self_.items.len;return Error.none;}
fn resize(self_:DiagnosticBuffer&,length:i64) {assert(length>=0 && length<=self_.items.len);for &item in self_.items[length..] {item.deinit();}buffers::resize(self_,length);self_.len=length;}
fn clear(self_:DiagnosticBuffer&) {for &item in self_.items {item.deinit();}buffers::clear(self_);self_.len=0;self_.failure=Error.none;}
fn deinit(self_:DiagnosticBuffer&) {self_.clear();buffers::deinit(self_,project_DiagnosticBuffer_runs);}
type DeferredImport = squid_reuse_parse_packet::DeferredImport;
type DeferredContract = squid_reuse_parse_packet::DeferredContract;
type DeferredPair = squid_reuse_parse_packet::DeferredPair;
reusable[] var project_DeferredImport_runs:DeferredImport[>..]=[];
reusable[] var project_DeferredContract_runs:DeferredContract[>..]=[];
reusable[] var project_DeferredPair_runs:DeferredPair[>..]=[];
struct ProjectState {
    checking_ids:const u32[:]=default<const u32[:]>(),
    parser_symbols:squid_parse_symbols::Pool=squid_parse_symbols::Pool{..},
    parser_seed:i64=0,
    entry_packet:const u8[:]=default<const u8[:]>(),
    owner:u64=0,
    origin_lease:u32=0,
    parse_shared:u64=0,
    units:UnitBuffer=UnitBuffer {..},
    order:WordBuffer=WordBuffer {..},
    imports:ImportBuffer=ImportBuffer {..},
    diagnostics:DiagnosticBuffer=DiagnosticBuffer {..},
    deferred_imports:buffers::Buffer<DeferredImport> =buffers::Buffer<DeferredImport>{},
    deferred_contracts:buffers::Buffer<DeferredContract> =buffers::Buffer<DeferredContract>{},
    deferred_pairs:buffers::Buffer<DeferredPair> =buffers::Buffer<DeferredPair>{},
    deferred_contract_members:WordBuffer=WordBuffer{..},
}
reusable var projects:ProjectState[>..]=[];
struct Lowering { io: bool=false, workers:u8=1 }
struct Project {
    owner_id:u64=0,lease:u32=0,input_mode:InputMode=InputMode.project,compiled_modules:const squid_reuse_frozen_dependency::Module[:]=default<const squid_reuse_frozen_dependency::Module[:]>(),compiled_reuse:const bool[:]=default<const bool[:]>(),
    symbols:squid_parse_symbols::Pool=squid_parse_symbols::Pool {..},units:UnitBuffer& =inactive_UnitBuffer,order:WordBuffer& =inactive_WordBuffer,imports:ImportBuffer& =inactive_ImportBuffer,diagnostics:DiagnosticBuffer& =inactive_DiagnosticBuffer,
    entry:UnitId=0,prelude_unit:UnitId=0,source_bytes:i64=0,reused_syntax:i64=0,lowering:Lowering=Lowering {..},checking:Lowering=Lowering {..},
}
fn init()->Project,Error {
    if projects.len>=0xffffffff {return Project {..},Error.out_of_memory;}
    let pool,error=squid_parse_symbols::initPooled();if error!=Error.none {return Project {..},error;}
    let owner=squid_native::fresh_owner_id();let index=projects.alloc_index(ProjectState {owner:owner, ..});let state:ProjectState& =projects[index];
    return Project {owner_id:owner,lease:(index+1) as u32,symbols:pool,units:state.units,order:state.order,imports:state.imports,diagnostics:state.diagnostics, ..},Error.none;
}
// The loader's scratch never owns a published header. Resolve the same pooled
// cells and take compiled catalogs directly from the caller's load context.
fn canonicalLoaded(self_:const Project&,modules:const squid_reuse_frozen_dependency::Module[:],reuse:const bool[:])->Project {
 assert(self_.lease!=0 && self_.lease-1<projects.len);let state:ProjectState& =projects[self_.lease-1];assert(state.owner==self_.owner_id);
 assert(self_.units .== state.units && self_.order .== state.order && self_.imports .== state.imports && self_.diagnostics .== state.diagnostics);
 assert(opt::same_slice_identity(self_.compiled_modules,modules) && opt::same_slice_identity(self_.compiled_reuse,reuse));
 return Project{owner_id:self_.owner_id,lease:self_.lease,input_mode:self_.input_mode,compiled_modules:modules,compiled_reuse:reuse,symbols:squid_parse_symbols::canonical(self_.symbols),units:state.units,order:state.order,imports:state.imports,diagnostics:state.diagnostics,entry:self_.entry,prelude_unit:self_.prelude_unit,source_bytes:self_.source_bytes,reused_syntax:self_.reused_syntax,lowering:self_.lowering,checking:self_.checking};
}
fn withCompiled(self_:const Project&,modules:const squid_reuse_frozen_dependency::Module[:],reuse:const bool[:])->Project {
 assert(self_.lease!=0 && self_.lease-1<projects.len);let state:ProjectState& =projects[self_.lease-1];assert(state.owner==self_.owner_id);
 assert(self_.units .== state.units && self_.order .== state.order && self_.imports .== state.imports && self_.diagnostics .== state.diagnostics);
 return Project{owner_id:self_.owner_id,lease:self_.lease,input_mode:self_.input_mode,compiled_modules:modules,compiled_reuse:reuse,symbols:squid_parse_symbols::canonical(self_.symbols),units:state.units,order:state.order,imports:state.imports,diagnostics:state.diagnostics,entry:self_.entry,prelude_unit:self_.prelude_unit,source_bytes:self_.source_bytes,reused_syntax:self_.reused_syntax,lowering:self_.lowering,checking:self_.checking};
}
fn restoreOrder(self_:Project&,saved:const u32[:]) {
 if saved.len==0 {return;}
 assert(self_.lease!=0 && self_.lease-1<projects.len);
 self_.order.clear();
 for id in saved {let err=self_.order.push(id);assert(err==Error.none);}
}
// These diagnostics own their payloads; recover the registered run behind the Project view.
fn diagnosticAt(self_:Project,index:i64)->Diagnostic {
 assert(self_.lease!=0 && self_.lease-1<projects.len);let state:ProjectState& =projects[self_.lease-1];assert(state.owner==self_.owner_id);
 assert(self_.units .== state.units && self_.order .== state.order && self_.imports .== state.imports && self_.diagnostics .== state.diagnostics);
 assert(index>=0 && index<state.diagnostics.items.len);
 let storage=project_DiagnosticBuffer_runs.realloc_slice(state.diagnostics.storage,state.diagnostics.storage.len);assert(opt::same_slice_identity(storage,state.diagnostics.storage));
 return canonicalOwnedDiagnostic(storage[index]);
}
fn deinit(self_:Project&) {
    if self_.lease==0 {return;}assert(projects[self_.lease-1].owner==self_.owner_id);
    for &unit in self_.units.items {unit.deinit();}self_.units.deinit();self_.order.deinit();self_.imports.deinit();
    self_.diagnostics.deinit();self_.symbols.deinit();
    let index=self_.lease-1;
    project_check::releaseOwned(projects[index].checking_ids);
    projects[index].parser_symbols.deinit();
    releaseSource(projects[index].entry_packet);
    project_check::releaseModuleOrigins(projects[index].origin_lease);
    buffers::deinit(projects[index].deferred_imports,project_DeferredImport_runs);
    buffers::deinit(projects[index].deferred_contracts,project_DeferredContract_runs);
    buffers::deinit(projects[index].deferred_pairs,project_DeferredPair_runs);
    projects[index].deferred_contract_members.deinit();
    if projects[index].parse_shared!=0 {
        squid_native::persist_close(projects[index].parse_shared);
        projects[index].parse_shared=0;
    }
    projects[index].owner=0;projects.free(index);self_=Project {..};
}
fn isDeferred(self_:const Project&,id:UnitId)->bool {
    let u .= self_.unit(id);
    return u.tree.lease==0 && u.deferred_parse_id!=0;
}
fn unitNodeCount(self_:const Project&,id:UnitId)->i64 {
    let u .= self_.unit(id);
    if u.tree.lease!=0 {return u.tree.nodes.len;}
    return u.deferred_node_count;
}
inline fn checkingSymbol(self_:const Project&,sym:u32,override_map:const u32[:]=default<const u32[:]>())->u32 {
    if sym==0 {return 0;}
    if override_map.len!=0 {return override_map[sym];}
    let ids=projects[self_.lease-1].checking_ids;
    if ids.len!=0 {return ids[sym];}
    return sym;
}
fn deferredImports(self_:const Project&,unit:const Unit&)->const DeferredImport[:] {
    let range=unit.deferred_imports;
    return projects[self_.lease-1].deferred_imports.items[range.start..range.start+range.len];
}
fn deferredContracts(self_:const Project&,unit:const Unit&)->const DeferredContract[:] {
    let range=unit.deferred_contracts;
    return projects[self_.lease-1].deferred_contracts.items[range.start..range.start+range.len];
}
fn deferredGenPairs(self_:const Project&,unit:const Unit&)->const DeferredPair[:] {
    let range=unit.deferred_gen_pairs;
    return projects[self_.lease-1].deferred_pairs.items[range.start..range.start+range.len];
}
fn deferredPairs(self_:const Project&,start:u32,len:u32)->const DeferredPair[:] {
    return projects[self_.lease-1].deferred_pairs.items[start..start+len];
}
fn deferredContractMembers(self_:const Project&,start:u32,len:u32)->const u32[:] {
    return projects[self_.lease-1].deferred_contract_members.items[start..start+len];
}
fn appendDeferredHeader(
    self_:Project&,
    imports:const DeferredImport[:],
    contracts:const DeferredContract[:],
    pairs:const DeferredPair[:],
    contract_members:const u32[:],
    gen_start:u32,
    gen_len:u32,
)->Range,Range,Range,Error {
    let state:ProjectState& =projects[self_.lease-1];
    let pair_base=state.deferred_pairs.items.len as u32;
    let perr=buffers::append(state.deferred_pairs,pairs,project_DeferredPair_runs);
    if perr!=Error.none {return Range{},Range{},Range{},perr;}
    let member_base=state.deferred_contract_members.items.len as u32;
    let merr=state.deferred_contract_members.append(contract_members);
    if merr!=Error.none {return Range{},Range{},Range{},merr;}
    let imp_base=state.deferred_imports.items.len as u32;
    for item in imports {
        var adjusted=item;
        adjusted.pair_start+=pair_base;
        let ierr=buffers::push(state.deferred_imports,adjusted,project_DeferredImport_runs);
        if ierr!=Error.none {return Range{},Range{},Range{},ierr;}
    }
    let con_base=state.deferred_contracts.items.len as u32;
    for item in contracts {
        var adjusted=item;
        adjusted.member_start+=member_base;
        let cerr=buffers::push(state.deferred_contracts,adjusted,project_DeferredContract_runs);
        if cerr!=Error.none {return Range{},Range{},Range{},cerr;}
    }
    return Range{start:imp_base,len:imports.len as u32,..},
           Range{start:con_base,len:contracts.len as u32,..},
           Range{start:pair_base+gen_start,len:gen_len,..},
           Error.none;
}
fn copyDeferredHeader(dst:Project&,src:const Project&,old:const Unit&)->Range,Range,Range,Error {
    let state:ProjectState& =projects[dst.lease-1];
    let src_state .= projects[src.lease-1];
    let imp_base=state.deferred_imports.items.len as u32;
    for item in src_state.deferred_imports.items[old.deferred_imports.start..old.deferred_imports.start+old.deferred_imports.len] {
        let pstart=state.deferred_pairs.items.len as u32;
        let perr=buffers::append(state.deferred_pairs,src_state.deferred_pairs.items[item.pair_start..item.pair_start+item.pair_len],project_DeferredPair_runs);
        if perr!=Error.none {return Range{},Range{},Range{},perr;}
        var adjusted=item;
        adjusted.pair_start=pstart;
        let ierr=buffers::push(state.deferred_imports,adjusted,project_DeferredImport_runs);
        if ierr!=Error.none {return Range{},Range{},Range{},ierr;}
    }
    let con_base=state.deferred_contracts.items.len as u32;
    for item in src_state.deferred_contracts.items[old.deferred_contracts.start..old.deferred_contracts.start+old.deferred_contracts.len] {
        let mstart=state.deferred_contract_members.items.len as u32;
        let merr=state.deferred_contract_members.append(src_state.deferred_contract_members.items[item.member_start..item.member_start+item.member_len]);
        if merr!=Error.none {return Range{},Range{},Range{},merr;}
        var adjusted=item;
        adjusted.member_start=mstart;
        let cerr=buffers::push(state.deferred_contracts,adjusted,project_DeferredContract_runs);
        if cerr!=Error.none {return Range{},Range{},Range{},cerr;}
    }
    let gen_base=state.deferred_pairs.items.len as u32;
    let gerr=buffers::append(state.deferred_pairs,src_state.deferred_pairs.items[old.deferred_gen_pairs.start..old.deferred_gen_pairs.start+old.deferred_gen_pairs.len],project_DeferredPair_runs);
    if gerr!=Error.none {return Range{},Range{},Range{},gerr;}
    return Range{start:imp_base,len:old.deferred_imports.len,..},
           Range{start:con_base,len:old.deferred_contracts.len,..},
           Range{start:gen_base,len:old.deferred_gen_pairs.len,..},
           Error.none;
}
fn materializeUnit(self_:const Project&,id:UnitId)->Error {
    if self_.lease==0 || id==0 || (id as i64)>self_.units.len {return Error.invalid_artifact;}
    let state:ProjectState& =projects[self_.lease-1];
    let unit .= state.units.items[id-1];
    if unit.tree.lease!=0 || unit.deferred_parse_id==0 {return Error.none;}
    let shared=state.parse_shared;
    if shared==0 {return Error.invalid_artifact;}
    let size=squid_native::persist_size(shared,unit.deferred_parse_id,2);
    if size<=1 {return Error.invalid_artifact;}
    if !squid_reuse_parse_packet::decodeTreeFromPersistMapped(shared,unit.deferred_parse_id,2,size,unit.parse_names,state.checking_ids,unit.tree) {
        return Error.invalid_artifact;
    }
    return Error.none;
}
fn releaseMaterializedUnit(self_:const Project&,id:UnitId) {
    if self_.lease==0 || id==0 || (id as i64)>self_.units.len {return;}
    let state:ProjectState& =projects[self_.lease-1];
    let unit .= state.units.items[id-1];
    if unit.deferred_parse_id!=0 && unit.tree.lease!=0 {
        unit.tree.deinit();
        unit.tree=ast::Tree{..};
    }
}
fn materializeAllDeferred(self_:const Project&)->Error {
    if self_.lease==0 {return Error.none;}
    for id in 1..self_.units.len+1 {
        let err=self_.materializeUnit(id as UnitId);
        if err!=Error.none {return err;}
    }
    return Error.none;
}
fn releaseParseShared(self_:const Project&) {
    if self_.lease==0 {return;}
    let state:ProjectState& =projects[self_.lease-1];
    if state.parse_shared!=0 {
        squid_native::persist_close(state.parse_shared);
        state.parse_shared=0;
    }
}
fn compiledModule(self_:const Project&,id:i64)->const squid_reuse_frozen_dependency::Module? {if id==0||id>self_.compiled_modules.len {return null;}if self_.compiled_reuse.len!=0&&!self_.compiled_reuse[id-1] {return null;}return self_.compiled_modules[id-1];}
fn compiledCount(self_:const Project&)->i64 {if self_.compiled_reuse.len==0 {return self_.compiled_modules.len;}var count:i64=0;for reused in self_.compiled_reuse {if reused {count++;}}return count;}
fn unit(self_:const Project&,id:UnitId)->const Unit& {assert(id!=0);return self_.units.items[id-1];}
fn filename(self_:const Project&,id:UnitId)->const u8[:] {return self_.symbols.get(self_.unit(id).filename);}
fn unitImports(self_:const Project&,id:UnitId)->const Import[:] {let range=self_.unit(id).imports;return self_.imports.items[range.start..range.start+range.len];}
fn declaration(self_:const Project&,id:DeclarationId)->ast::Node {return self_.unit(id.unit).tree.node(id.node);}
struct Origin {unit:UnitId=0,span:Span=Span {..}}
enum Visit {unloaded,pending,active,finished}
struct Frame {unit:UnitId,next:u32=0}
// Provider operations are compile-time methods on one caller-owned context;
// no untyped function address is retained in a loaded Project.
type LoaderFiles=squid_support_pooled_map::Map<Symbol,UnitId>;
type LoaderVisits=buffers::Buffer<Visit>;
type LoaderStack=buffers::Buffer<Frame>;
reusable[] var loader_file_slots:dictionary_slot<Symbol,UnitId>[>..]=[];
reusable[] var loader_visit_runs:Visit[>..]=[];
reusable[] var loader_frame_runs:Frame[>..]=[];
struct Loader<P> {
    may_link:bool=false,
    previous:const Project?=null, previous_seed_symbols:i64=0, verified_symbols:i64=0, stable_prefix:bool=true, parser_seed:i64=0, remap:WordBuffer=WordBuffer{}, reading_entry:bool=false,
    parse_batch:ParseBatch=ParseBatch{},options:Options,canonical_std_root:const u8[:]=default<const u8[:]>(),project:Project,inputs:P&,files:LoaderFiles,visits:LoaderVisits,stack:LoaderStack,prelude_ready:bool=false,
}
fn starts(text: const u8[:], prefix: const u8[:]) -> bool {return prefix.len<=text.len&&text[..prefix.len]==prefix;}
fn ends(text: const u8[:], suffix: const u8[:]) -> bool {return suffix.len<=text.len&&text[text.len-suffix.len..]==suffix;}
fn contains(text: const u8[:], byte: u8) -> bool {for item in text {if item==byte {return true;}}return false;}
fn hexDigit(byte:u8)->u8,bool {
    if byte>='0'&&byte<='9' {return byte-'0',true;}
    if byte>='a'&&byte<='f' {return byte-'a'+10,true;}
    if byte>='A'&&byte<='F' {return byte-'A'+10,true;}
    return 0,false;
}
fn decodePath(path:const u8[:],decoded:u8[>..<]&)->Error {
    let before=decoded.len;var at:i64=0;
    while at<path.len {
        var byte=path[at];
        if byte=='%' {
            if path.len-at<3 {decoded.resize(before);return Error.invalid_path;}
            let high,valid_high=hexDigit(path[at+1]);let low,valid_low=hexDigit(path[at+2]);
            if !valid_high||!valid_low {decoded.resize(before);return Error.invalid_path;}
            byte=high*16+low;if byte=='/' {decoded.resize(before);return Error.invalid_path;}at+=3;
        } else {at++;}
        if byte==0 {decoded.resize(before);return Error.invalid_path;}decoded.push(byte);
    }
    if !squid_support_path::validUtf8(decoded[before..]) {decoded.resize(before);return Error.invalid_path;}
    return Error.none;
}
fn isCleanAbsoluteRoot(root:const u8[:])->bool {
    if root.len==0 || root[0]!='/' {return false;}
    if root.len==1 {return true;}
    if root[root.len-1]=='/' {return false;}
    for i in 0..root.len {
        let c=root[i];
        if c==0 {return false;}
        if c=='/' && i+1<root.len && (root[i+1]=='/' || root[i+1]=='.') {return false;}
    }
    return true;
}
fn resolveImportPath(source_filename:const u8[:],raw:const u8[:],options:Options,output:u8[>..<]&)->Error {
    if raw.len==0||contains(raw,'?')||contains(raw,'#') {return Error.invalid_path;}
    let root,tail,selection_error=selectedImportParts(source_filename,raw,options);if selection_error!=Error.none {return selection_error;}
    // Fast path for clean sibling/alias imports without percent-encoding.
    if !contains(tail,'%') && !contains(tail,0) && tail.len!=0 && tail[0]!='/' {
        if tail.len>=3 && tail[0]=='.' && tail[1]=='/' && !contains(tail[2..],'/') && tail[2..] != "." && tail[2..] != ".." && isCleanAbsoluteRoot(root) && squid_support_path::validUtf8(tail[2..]) {
            output.append(root);
            if root.len>1 {output.push('/');}
            output.append(tail[2..]);
            if !ends(tail,".sq") {output.append(".sq");}
            return Error.none;
        }
        if isCleanAbsoluteRoot(root) && tail[tail.len-1]!='/' && squid_support_path::validUtf8(tail) {
            var clean_rel=true;
            var seg_start:i64=0;
            for i in 0..tail.len+1 {
                if i==tail.len || tail[i]=='/' {
                    let slen=i-seg_start;
                    if slen==0 || (slen==1 && tail[seg_start]=='.') || (slen==2 && tail[seg_start]=='.' && tail[seg_start+1]=='.') {
                        clean_rel=false;break;
                    }
                    seg_start=i+1;
                }
            }
            if clean_rel {
                output.append(root);
                if root.len>1 {output.push('/');}
                output.append(tail);
                if !ends(tail,".sq") {output.append(".sq");}
                return Error.none;
            }
        }
        if squid_support_path::validUtf8(tail) {
            var joined:u8[>..<]=[];joined.append(root);joined.push('/');joined.append(tail);
            if !ends(tail,".sq") {joined.append(".sq");}
            return squid_support_path::normalize(joined,output);
        }
    }
    var decoded:u8[>..<]=[];let decoded_error=decodePath(tail,decoded);if decoded_error!=Error.none {return decoded_error;}
    if decoded.len!=0&&decoded[0]=='/' {return Error.invalid_path;}
    if !ends(decoded,".sq") {decoded.append(".sq");}
    var joined:u8[>..<]=[];joined.append(root);joined.push('/');joined.append(decoded);
    return squid_support_path::normalize(joined,output);
}
struct FileInputs {last_cause:const u8[:]=default<const u8[:]>()}
fn osCause(code:i64)->const u8[:] {
    match code {
        1=>"PermissionDenied",2=>"FileNotFound",5=>"InputOutput",6=>"NoDevice",11=>"WouldBlock",12=>"SystemResources",13=>"AccessDenied",16=>"DeviceBusy",17=>"PathAlreadyExists",19=>"NoDevice",20=>"NotDir",21=>"IsDir",23=>"SystemFdQuotaExceeded",24=>"ProcessFdQuotaExceeded",26=>"FileBusy",27=>"FileTooBig",28=>"NoSpaceLeft",30=>"ReadOnlyFileSystem",36=>"NameTooLong",40=>"SymLinkLoop",75=>"FileTooBig",122=>"DiskQuota",_=>"Unexpected",
    }
}
fn ioFailure(self_:FileInputs&,negative:i64)->Error {self_.last_cause=osCause(-negative);if negative == -2 {return Error.file_not_found;}return Error.io;}
fn cause(self_:const FileInputs&,error:Error)->const u8[:] {if self_.last_cause.len!=0 {return self_.last_cause;}return err::error_name(error);}
fn canonical(self_:FileInputs&,path:const u8[:],output:u8[>..<]&)->Error {
    self_.last_cause=default<const u8[:]>();if contains(path,0) {self_.last_cause="BadPathName";return Error.io;}
    var terminated:u8[>..<]=[];terminated.append(path);terminated.push(0);
    var buffer:u8[4096];let length=squid_native::real_path(terminated[0],buffer[0],4096);
    if length<0 {return self_.ioFailure(length);}if length>=4096 {self_.last_cause="NameTooLong";return Error.io;}
    output.append(buffer[..length]);return Error.none;
}
fn read(self_:FileInputs&,path:const u8[:],maximum:i64,output:u8[>..<]&)->Error {
    self_.last_cause=default<const u8[:]>();if contains(path,0) {self_.last_cause="BadPathName";return Error.io;}
    var terminated:u8[>..<]=[];terminated.append(path);terminated.push(0);
    let fd=squid_native::open_read(terminated[0]);if fd<0 {return self_.ioFailure(fd);}
    return self_.readOpen(fd,maximum,output);
}
fn readView(self_:FileInputs&,path:const u8[:],maximum:i64,scratch:u8[>..<]&)->const u8[:],Error {
    let err=self_.read(path,maximum,scratch);
    if err!=Error.none {return default<const u8[:]>(),err;}
    return scratch[..],Error.none;
}
fn readOpen(self_:FileInputs&,fd:i32,maximum:i64,output:u8[>..<]&)->Error {
    let before=output.len;var failure=Error.none;
    let size=squid_native::file_size(fd);
    if size>0 && size<=maximum {
        output.resize(before+size,0);
        var got:i64=0;
        while got<size {
            let count=squid_native::read(fd,output[before+got],(size-got) as u64);
            if count<0 {failure=self_.ioFailure(count);break;}
            if count==0 {output.resize(before+got);break;}
            got+=count;
        }
        if failure==Error.none && got==size {
            var tail:u8[4096];
            loop {
                let count=squid_native::read(fd,tail[0],4096);
                if count<0 {failure=self_.ioFailure(count);break;}
                if count==0 {break;}
                if output.len-before>maximum||count>maximum-(output.len-before) {self_.last_cause="StreamTooLong";failure=Error.stream_too_long;break;}
                output.append(tail[..count]);
            }
        }
    } else {
        var chunk:u8[65536];
        loop {
            let count=squid_native::read(fd,chunk[0],65536);
            if count<0 {failure=self_.ioFailure(count);break;}
            if count==0 {break;}
            if output.len-before>maximum||count>maximum-(output.len-before) {self_.last_cause="StreamTooLong";failure=Error.stream_too_long;break;}
            output.append(chunk[..count]);
        }
    }
    let closed=squid_native::close(fd);
    if failure!=Error.none {output.resize(before);}return failure;
}
fn readOwnedFd(self_:FileInputs&,fd:i32,size:i64)->const u8[:],bool {
    if size==0 {let closed=squid_native::close(fd);return default<const u8[:]>(),true;}
    let buf=owned_source.alloc_slice(size);
    var got:i64=0;
    while got<size {
        let count=squid_native::read(fd,buf[got],(size-got) as u64);
        if count<=0 {let closed=squid_native::close(fd);owned_source.free_slice(buf);return default<const u8[:]>(),false;}
        got+=count;
    }
    let closed=squid_native::close(fd);
    return buf,true;
}
fn probeSourceOwned(self_:FileInputs&,path:const u8[:],maximum:i64,dir_map:dictionary<const u8[:],const u8[:]>&,dir_owned:const u8[:][>..<]&,name:u8[>..<]&)->const u8[:],bool {
    let empty=default<const u8[:]>();
    var slash:i64=-1;
    var i=path.len;
    while i>0 {i--;if path[i]=='/' {slash=i;break;}}
    if slash>0 && slash+1<path.len {
        let dir=path[..slash];
        let leaf=path[slash+1..];
        if leaf!="." && leaf!=".." && !contains(leaf,0) && !contains(dir,0) {
            var have_dir=false;
            name.clear();
            let cached .= dir_map.get(dir);
            if cached {
                name.append(cached);
                have_dir=true;
            } else {
                var tmp_dir:u8[>..<]=[];
                if self_.canonical(dir,tmp_dir)==Error.none && tmp_dir.len!=0 {
                    let k=copySource(dir);
                    let v=copySource(tmp_dir[..]);
                    dir_owned.push(k);
                    dir_owned.push(v);
                    dir_map.insert(k,v);
                    name.append(tmp_dir[..]);
                    have_dir=true;
                }
            }
            if have_dir {
                if name.len>1 || name[0]!='/' {name.push('/');}
                name.append(leaf);
                name.push(0);
                var size:i64=0;
                let fd=squid_native::open_regular_nofollow_sized(name[0],maximum as u64,size);
                name.resize(name.len-1);
                if fd>=0 {
                    return self_.readOwnedFd(fd,size);
                }
                if fd!=-40 {return empty,false;}
                name.clear();
            }
        }
    }
    if self_.canonical(path,name)!=Error.none {return empty,false;}
    name.push(0);
    var size:i64=0;
    let fd=squid_native::open_regular_sized(name[0],maximum as u64,size);
    name.resize(name.len-1);
    if fd<0 {return empty,false;}
    return self_.readOwnedFd(fd,size);
}
fn recordProbedCanonical(self_:FileInputs&,path:const u8[:],canonical:const u8[:])->Error {self_.last_cause=default<const u8[:]>();return Error.none;}
fn recordProbedRead(self_:FileInputs&,canonical:const u8[:],bytes:const u8[:],limit:i64)->Error {self_.last_cause=default<const u8[:]>();if bytes.len>limit {self_.last_cause="StreamTooLong";return Error.stream_too_long;}return Error.none;}
fn resolve(self_:FileInputs&,source_filename:const u8[:],raw:const u8[:],options:Options,output:u8[>..<]&)->Error {self_.last_cause=default<const u8[:]>();return resolveImportPath(source_filename,raw,options,output);}
fn deinitScratch<P>(self_:Loader<P>&) {if self_.canonical_std_root.len!=0 {releaseSource(self_.canonical_std_root);self_.canonical_std_root=default<const u8[:]>();}self_.remap.deinit();self_.parse_batch.deinit();self_.files.deinit(loader_file_slots);buffers::deinit(self_.visits,loader_visit_runs);buffers::deinit(self_.stack,loader_frame_runs);}
fn report<P>(self_:Loader<P>&,origin:Origin,code:Code,target:const u8[:],cause:opt::Option<const u8[:]>)->Error {
    var name:Symbol=0;let interned,error=self_.project.symbols.intern(target);
    if error==Error.out_of_memory {return error;}if error==Error.none {name=interned;}
    else if error!=Error.symbol_limit {return error;}
    return self_.project.diagnostics.push(Diagnostic {unit:origin.unit,span:origin.span,code:code,target:name,cause:cause, ..});
}
fn validateAliases<P>(self_:Loader<P>&)->bool,Error {
    if self_.options.prelude_path.present {let path=self_.options.prelude_path.value;if path.len==0||contains(path,0) {let error=self_.report(Origin {..},Code.invalid_prelude,path,opt::none<const u8[:]>());return false,error;}}
    for alias,index in self_.options.aliases {
        if alias.prefix.len==0||!ends(alias.prefix,"/")||alias.root.len==0||contains(alias.prefix,0)||contains(alias.root,0)||starts(alias.prefix,"./")||starts(alias.prefix,"../") {let error=self_.report(Origin {..},Code.invalid_alias,alias.prefix,opt::none<const u8[:]>());return false,error;}
        if self_.options.std_root.present&&alias.prefix=="std/" {let error=self_.report(Origin {..},Code.duplicate_alias,alias.prefix,opt::none<const u8[:]>());return false,error;}
        for prior in self_.options.aliases[..index] {if alias.prefix==prior.prefix {let error=self_.report(Origin {..},Code.duplicate_alias,alias.prefix,opt::none<const u8[:]>());return false,error;}}
    }
    if self_.options.std_root.present {let root=self_.options.std_root.value;if root.len==0||contains(root,0) {let error=self_.report(Origin {..},Code.invalid_alias,"std/",opt::none<const u8[:]>());return false,error;}}
    return true,Error.none;
}
fn parserSymbols(project:const Project&)->const squid_parse_symbols::Pool& {
    let saved .= projects[project.lease-1].parser_symbols;
    if saved.lease!=0 {return saved;}
    return project.symbols;
}
// Only trees borrowed from the previous linked project use checking IDs
// during discovery. Fresh parses and remapped copies use parser IDs.
fn linkedSyntax(previous:const Project&,id:UnitId,tree:const ast::Tree&)->bool {
    return projects[previous.lease-1].checking_ids.len!=0 && id<=previous.units.len &&
        tree.lease!=0 && previous.unit(id).tree.lease==tree.lease;
}

// A changed graph, parse error or switch to serial loading can invalidate
// the previous checking order. Restore parser IDs on private copies only.
fn restoreParserNames(project:Project&,previous:const Project&)->Error {
    let ids=projects[previous.lease-1].checking_ids;
    if ids.len==0 {return Error.none;}
    var inverse:u32[>..]=[];
    for &unit,index in project.units.items {
        if !linkedSyntax(previous,(index+1) as u32,unit.tree) {continue;}
        if inverse.len==0 {
            inverse.resize(previous.symbols.entries.len,0);
            for checked,parsed in ids {
                if checked!=0 {inverse[checked-1]=parsed as u32;}
            }
        }
        var copy,error=ast::initPooled();
        if error!=Error.none {return error;}
        error=copy.copyParsed(unit.tree);
        if error==Error.none && !squid_reuse_parse_packet::relocate_tree(copy,0,inverse[..]) {error=Error.invalid_artifact;}
        if error!=Error.none {copy.deinit();return error;}
        unit.tree.deinit();
        unit.tree=ast::canonical(copy);
    }
    return Error.none;
}
fn sameParserPrefix<P>(loader:const Loader<P>&,previous:const Project&,end:i64)->bool {
    if end>parserSymbols(previous).entries.len {return false;}
    for i in loader.verified_symbols..end {
        let id=(i+1) as Symbol;
        if parserSymbols(previous).get(id)!=loader.project.symbols.get(id) {return false;}
    }
    return true;
}

// Parsed trees store project-wide symbol IDs. Verify any names produced by
// intervening fresh parses before adopting a tree, then replay its new IDs.
fn reuseSyntax<P>(
    loader:Loader<P>&,filename:Symbol,source:const u8[:],tree:ast::Tree&,recorded:squid_parse_parser::ScratchIdBuffer&,
    out_def_id:u32&,out_def_nodes:i64&,out_def_live:bool&,out_def_imps:Range&,out_def_cons:Range&,out_def_gens:Range&,
)->bool,Error {
    let previous .= loader.previous;
    let index=loader.project.units.len;
    if !previous || index>=previous.units.len {return false,Error.none;}
    if index+1==previous.entry && entryPacket(previous).len!=0 {return false,Error.none;}
    let old=previous.units.items[index];
    let symbols .= loader.project.symbols;
    if old.implicit_prelude!=loader.prelude_ready || !squid_native::sameBytes(old.source,source) ||
       previous.filename((index+1) as u32)!=symbols.get(filename) {return false,Error.none;}
    let ids=projects[previous.lease-1].checking_ids;
    // Without a deferred entry there is no later linking pass. Translate
    // dependency names now, even when the parser prefix still matches.
    let needs_parser_ids=ids.len!=0 && entryPacket(loader.project).len==0 &&
        old.parse_end>projects[previous.lease-1].parser_seed;
    if needs_parser_ids || !loader.stable_prefix || old.parse_start!=symbols.entries.len ||
       !sameParserPrefix(loader,previous,old.parse_start) {
        loader.stable_prefix=false;
        // The seed owns the inherited operators. Later spellings can move, even
        // when this file saw them only because another module used them first.
        let seed=loader.parser_seed;
        if loader.options.prelude_path.present && !loader.prelude_ready {return false,Error.none;}
        if old.tree.lease==0 && old.deferred_parse_id!=0 {
            let prev_shared=projects[previous.lease-1].parse_shared;
            if prev_shared==0 {return false,Error.invalid_artifact;}
            let size=squid_native::persist_size(prev_shared,old.deferred_parse_id,2);
            if size<=1 {return false,Error.invalid_artifact;}
            for old_id in old.parse_names {
                let actual,error=symbols.intern_hashed(parserSymbols(previous).get(old_id),parserSymbols(previous).entries.items[old_id-1].hash);
                if error!=Error.none {return false,error;}
                recorded.push(actual);
            }
            if recorded.failure!=Error.none {return false,recorded.failure;}
            if !squid_reuse_parse_packet::decodeTreeFromPersistMapped(prev_shared,old.deferred_parse_id,2,size,recorded.items,default<const u32[:]>(),tree,seed) {
                return false,Error.invalid_artifact;
            }
            loader.project.reused_syntax++;
            return true,Error.none;
        }
        // Index the relocation by the IDs actually stored in the old tree.
        let map .= loader.remap;
        if map.len==0 {
            let failure=map.ensure(previous.symbols.entries.len);
            if failure!=Error.none {return false,failure;}
            map.items=map.storage[..previous.symbols.entries.len];
            map.len=map.items.len;
            for &word in map.items {word=0;}
        }
        for old_id in old.parse_names {
            let actual,error=symbols.intern_hashed(parserSymbols(previous).get(old_id),parserSymbols(previous).entries.items[old_id-1].hash);
            if error!=Error.none {return false,error;}
            let from_id=if ids.len!=0 {ids[old_id]} else {old_id};
            if from_id==0 {return false,Error.invalid_artifact;}
            map.items[from_id-1]=actual;
            recorded.push(actual);
        }
        if tree.lease==0 {
            let initialized,tree_error=ast::initPooled();
            if tree_error!=Error.none {return false,tree_error;}
            tree=initialized;
        }
        let copied=tree.copyParsed(old.tree);
        if copied!=Error.none {return false,copied;}
        if !squid_reuse_parse_packet::relocate_tree(tree,seed as u32,map.items[seed..]) {return false,Error.invalid_artifact;}
        loader.project.reused_syntax++;
        return true,recorded.failure;
    }
    let replay_err=symbols.appendUniqueSlice(parserSymbols(previous),old.parse_start,old.parse_end);
    if replay_err!=Error.none {return false,replay_err;}
    recorded.append(old.parse_names);
    loader.verified_symbols=old.parse_end;
    if old.tree.lease==0 && old.deferred_parse_id!=0 {
        let prev_shared=projects[previous.lease-1].parse_shared;
        let cur_shared=projects[loader.project.lease-1].parse_shared;
        if prev_shared!=0 && (cur_shared==0 || cur_shared==prev_shared) {
            if cur_shared==0 {
                squid_native::persist_retain(prev_shared);
                projects[loader.project.lease-1].parse_shared=prev_shared;
            }
            let dimps,dcons,dgens,cerr=copyDeferredHeader(loader.project,previous,old);
            if cerr!=Error.none {return false,cerr;}
            out_def_id=old.deferred_parse_id;
            out_def_nodes=old.deferred_node_count;
            out_def_live=old.deferred_live_values;
            out_def_imps=dimps;
            out_def_cons=dcons;
            out_def_gens=dgens;
            loader.project.reused_syntax++;
            return true,Error.none;
        }
        if prev_shared==0 {return false,Error.invalid_artifact;}
        let size=squid_native::persist_size(prev_shared,old.deferred_parse_id,2);
        if size<=1 {return false,Error.invalid_artifact;}
        let use_ids=if ids.len!=0 && entryPacket(loader.project).len!=0 {ids} else {default<const u32[:]>()} ;
        if !squid_reuse_parse_packet::decodeTreeFromPersistMapped(prev_shared,old.deferred_parse_id,2,size,old.parse_names,use_ids,tree) {
            return false,Error.invalid_artifact;
        }
        loader.project.reused_syntax++;
        return true,Error.none;
    }
    // Without a linking pass parser IDs stay valid, even with an entry
    // packet. Already-linked trees can also be shared until the new order
    // is known. Switching from parser to checking IDs needs a private copy.
    let shared_parser_ids=ids.len==0 && !loader.may_link;
    let shared_checked_ids=ids.len!=0 && entryPacket(loader.project).len!=0;
    if shared_parser_ids || shared_checked_ids {
        let shared,error=old.tree.retainParsed();
        if error!=Error.none {return false,error;}
        if tree.lease!=0 {tree.deinit();}
        tree=ast::canonical(shared);
    } else {
        if tree.lease==0 {
            let initialized,tree_error=ast::initPooled();
            if tree_error!=Error.none {return false,tree_error;}
            tree=initialized;
        }
        let error=tree.copyParsed(old.tree);
        if error!=Error.none {return false,error;}
    }
    loader.project.reused_syntax++;
    return true,Error.none;
}

fn entryPacket(project:const Project&)->const u8[:] {return projects[project.lease-1].entry_packet;}

// The entry packet names only its prelude prefix and its own spellings. Its
// imports can be read immediately and its body linked after the dependencies.
fn readEntryPacket<P>(loader:Loader<P>&,filename:Symbol,source:const u8[:],tree:ast::Tree&)->bool {
    let symbols .= loader.project.symbols;
    let previous .= loader.previous;
    if previous && previous.entry!=0 && previous.filename(previous.entry)==symbols.get(filename) &&
       squid_native::sameBytes(previous.unit(previous.entry).source,source) {
        let packet=entryPacket(previous);
        if packet.len>=9 && squid_bytes::get_u32(packet,0)==symbols.entries.len &&
           sameParserPrefix(loader,previous,symbols.entries.len) && squid_reuse_parse_packet::decode(packet,symbols,tree) {
            projects[loader.project.lease-1].entry_packet=copySource(packet);
            loader.project.reused_syntax++;
            return true;
        }
    }
    var packet:u8[>..<]=[];
    if !squid_reuse_parse_packet::encode(source,symbols,packet) ||
       !squid_reuse_parse_packet::decode(packet,symbols,tree) {return false;}
    projects[loader.project.lease-1].entry_packet=copySource(packet);
    return true;
}
fn read<P>(self_:Loader<P>&,path:const u8[:],origin:Origin)->opt::Option<UnitId>,Error {
    let no=opt::none<UnitId>();
    let probed=self_.parse_batch.probed(path);
    if probed.present {
        let canonical_error=self_.inputs.recordProbedCanonical(path,probed.value.path);
        if canonical_error!=Error.none {return no,canonical_error;}
        return readCanonical(self_,probed.value.path,origin,!probed.value.taken,probed.value.source);
    }
    var canonical_buf:u8[>..<]=[];
    let canonical_error=self_.inputs.canonical(path,canonical_buf);
    if canonical_error!=Error.none {
        if canonical_error==Error.out_of_memory {return no,canonical_error;}
        var code=Code.io_error;if canonical_error==Error.file_not_found {code=Code.missing_file;}
        let reported=self_.report(origin,code,path,opt::some(self_.inputs.cause(canonical_error)));return no,reported;
    }
    return readCanonical(self_,canonical_buf[..],origin,false,default<const u8[:]>());
}
fn readCanonical<P>(self_:Loader<P>&,canonical:const u8[:],origin:Origin,has_probed_source:bool,probed_source:const u8[:])->opt::Option<UnitId>,Error {
    let no=opt::none<UnitId>();
    let filename,filename_error=self_.project.symbols.intern(canonical);
    if filename_error!=Error.none {
        if filename_error==Error.out_of_memory {return no,filename_error;}
        if filename_error!=Error.symbol_limit {return no,filename_error;}
        let reported=self_.report(origin,Code.file_limit,canonical,opt::some(err::error_name(filename_error)));return no,reported;
    }
    var reserved=opt::none<UnitId>();let existing=self_.files.get(filename);
    if existing {if self_.visits.items[existing-1]!=Visit.unloaded {return opt::some(existing as UnitId),Error.none;}reserved=opt::some(existing as UnitId);}
    if !reserved.present&&(self_.project.units.len>=self_.options.max_files||self_.project.units.len>=0xffffffff) {let reported=self_.report(origin,Code.file_limit,canonical,opt::none<const u8[:]>());return no,reported;}
    let remaining=max(0,self_.options.max_total_source_bytes-self_.project.source_bytes);
    let allowed=min(min(self_.options.max_source_bytes,remaining),0xffffffff as i64);
    if has_probed_source {
        let source_error=self_.inputs.recordProbedRead(canonical,probed_source,allowed+1);
        if source_error!=Error.none {
            if source_error==Error.out_of_memory {return no,source_error;}
            var code=Code.io_error;if source_error==Error.stream_too_long {code=Code.source_limit;}else if source_error==Error.file_not_found {code=Code.missing_file;}
            let reported=self_.report(origin,code,canonical,opt::some(self_.inputs.cause(source_error)));return no,reported;
        }
        return readSource(self_,filename,reserved,canonical,probed_source,allowed,origin);
    }
    var source_buf:u8[>..<]=[];
    let source_view,source_error=self_.inputs.readView(canonical,allowed+1,source_buf);
    if source_error!=Error.none {
        if source_error==Error.out_of_memory {return no,source_error;}
        var code=Code.io_error;if source_error==Error.stream_too_long {code=Code.source_limit;}else if source_error==Error.file_not_found {code=Code.missing_file;}
        let reported=self_.report(origin,code,canonical,opt::some(self_.inputs.cause(source_error)));return no,reported;
    }
    return readSource(self_,filename,reserved,canonical,source_view,allowed,origin);
}
fn readSource<P>(self_:Loader<P>&,filename:Symbol,reserved:opt::Option<UnitId>,canonical:const u8[:],source:const u8[:],allowed:i64,origin:Origin)->opt::Option<UnitId>,Error {
    let no=opt::none<UnitId>();
    if source.len>allowed {let reported=self_.report(origin,Code.source_limit,canonical,opt::none<const u8[:]>());return no,reported;}
    var tree=ast::Tree{..};
    var tokens:squid_parse_token::Token[>..<]=[];var comments:squid_parse_token::Token[>..<]=[];var diagnostics:squid_parse_lexer::Diagnostic[>..<]=[];
    let parse_start=self_.project.symbols.entries.len;
    var recorded=squid_parse_parser::ScratchIdBuffer{};
    var def_id:u32=0;
    var def_nodes:i64=0;
    var def_live:bool=false;
    var def_imps=Range{..};
    var def_cons=Range{..};
    var def_gens=Range{..};
    var cached=false;var reuse_error=Error.none;
    if self_.reading_entry {cached=readEntryPacket(self_,filename,source,tree);}
    else if self_.previous!=null {
        cached,reuse_error=self_.reuseSyntax(filename,source,tree,recorded,def_id,def_nodes,def_live,def_imps,def_cons,def_gens);
    }
    if reuse_error!=Error.none {recorded.deinit();tree.deinit();return no,reuse_error;}
    if !cached && self_.parse_batch.shared!=0 && projects[self_.project.lease-1].parse_shared==0 {
        var tmp_imps:DeferredImport[>..<]=[];
        var tmp_cons:DeferredContract[>..<]=[];
        var tmp_pairs:DeferredPair[>..<]=[];
        var tmp_members:u32[>..<]=[];
        var gstart:u32=0;
        var glen:u32=0;
        if self_.parse_batch.adoptDeferred(canonical,source,self_.project.symbols,recorded,def_id,def_nodes,def_live,gstart,glen,tmp_imps,tmp_cons,tmp_pairs,tmp_members) {
            let r_imps,r_cons,r_gens,aerr=self_.project.appendDeferredHeader(tmp_imps[..],tmp_cons[..],tmp_pairs[..],tmp_members[..],gstart,glen);
            if aerr!=Error.none {recorded.deinit();tree.deinit();return no,aerr;}
            def_imps=r_imps;
            def_cons=r_cons;
            def_gens=r_gens;
            cached=true;
        }
    }
    if !cached && !self_.parse_batch.adopt(canonical,source,self_.project.symbols,tree,recorded) {
        if tree.lease==0 {
            let initialized,tree_error=ast::initPooled();if tree_error!=Error.none {recorded.deinit();return no,tree_error;}
            tree=initialized;
        }
        var lexed=squid_parse_lexer::init(tokens,comments,diagnostics);
        let lex_scope=squid_phase_profile::enter(squid_phase_profile::Phase.lex);let lex_error=squid_parse_lexer::lex(source,lexed);lex_scope.exit();
        if lex_error!=Error.none {
            if lex_error==Error.out_of_memory {recorded.deinit();tree.deinit();return no,lex_error;}
            if lex_error!=Error.source_limit {recorded.deinit();tree.deinit();return no,lex_error;}
            let reported=self_.report(origin,Code.source_limit,canonical,opt::some(err::error_name(lex_error)));recorded.deinit();tree.deinit();return no,reported;
        }
        if diagnostics.len==0 {
            let parse_scope=squid_phase_profile::enter(squid_phase_profile::Phase.parse);
            let parse_error=squid_parse_parser::parse_with_recorded(source,tokens,self_.project.symbols,tree,recorded);
            parse_scope.exit();if parse_error!=Error.none {recorded.deinit();tree.deinit();return no,parse_error;}
        }
    }
    var id=(self_.project.units.len+1) as UnitId;if reserved.present {id=reserved.value;}
    if recorded.failure!=Error.none {let error=recorded.failure;recorded.deinit();tree.deinit();return no,error;}
    var owned_src=default<const u8[:]>();
    let taken_src,was_taken=self_.parse_batch.takeSource(canonical,source);
    var source_slot:u32=0;
    let prior .= self_.previous;
    if was_taken {owned_src=taken_src;}
    else if prior && id<=prior.units.len {
        owned_src,source_slot=shareSource(prior.unit(id),source);
    }
    if source_slot==0 && source.len!=0 {
        if !was_taken {owned_src=copySource(source);}
        source_slot=(source_refs.alloc_index(1)+1) as u32;
    }
    var loaded=Unit {
        filename:filename,source:owned_src,source_slot:source_slot,tree:tree,implicit_prelude:self_.prelude_ready,
        is_std:(self_.options.prelude_path.present && !self_.prelude_ready) || isStdPath(canonical,self_.options,self_.canonical_std_root),
        parse_start:parse_start,parse_end:self_.project.symbols.entries.len,parse_names:project_check::copyOwned(recorded.items),
        deferred_parse_id:def_id,deferred_node_count:def_nodes,deferred_live_values:def_live,
        deferred_imports:def_imps,deferred_contracts:def_cons,deferred_gen_pairs:def_gens, ..
    };
    recorded.deinit();
    if reserved.present {self_.project.units.items[id-1]=canonicalUnit(loaded);}
    else {let appended=self_.project.units.push(loaded);if appended!=Error.none {loaded.deinit();return no,appended;}}
    let finished,failure=self_.finishRead(id,diagnostics,tokens);
    if failure!=Error.none {return no,failure;}return opt::some(finished),Error.none;
}
fn finishRead<P>(self_:Loader<P>&,id:UnitId,lexical:const squid_parse_lexer::Diagnostic[:],tokens:const squid_parse_token::Token[:])->UnitId,Error {
    let source_length:i64=self_.project.units.items[id-1].source.len;let filename:Symbol=self_.project.units.items[id-1].filename;
    self_.project.source_bytes+=source_length;self_.files.insert(filename,id,loader_file_slots);
    if id<=self_.visits.items.len {self_.visits.items[id-1]=Visit.pending;}else {let error=buffers::push(self_.visits,Visit.pending,loader_visit_runs);if error!=Error.none {return 0,error;}}
    if lexical.len!=0 {
        let first=lexical[0];
        let appended=self_.project.diagnostics.pushLexical(id,Span{first.start,first.end,..},first.code,squid_parse_syntax_diagnostics::lexical(tokens,first),lexical);
        if appended!=Error.none {return 0,appended;}
    }
    let start=self_.project.imports.len as u32;
    if self_.project.units.items[id-1].tree.lease==0 && self_.project.units.items[id-1].deferred_parse_id!=0 {
        if lexical.len==0 {
            let u_ref .= self_.project.units.items[id-1];
            let dimps=self_.project.deferredImports(u_ref);
            for dimp in dimps {
                let appended=self_.project.imports.push(Import {declaration:DeclarationId {id,dimp.root, ..},path:dimp.path,namespace_:dimp.namespace_,bindings:dimp.bindings,span:dimp.span, ..});
                if appended!=Error.none {return 0,appended;}
            }
        }
        self_.project.units.items[id-1].imports=Range {start,(self_.project.imports.len-start) as u32, ..};return id,Error.none;
    }
    let tree=ast::canonical(self_.project.units.items[id-1].tree);
    if tree.diagnostics.len!=0 {
        let first=tree.diagnostics.items[0];let publication,error=squid_parse_syntax_diagnostics::parse(tokens,first);if error!=Error.none {return 0,error;}
        let appended=self_.project.diagnostics.push(Diagnostic { unit:id, span:Span {first.start,first.end, ..}, code:Code.syntax_error, parse_code:opt::some(first.code), publication:opt::some(publication), parse_detail:opt::some(first), .. });
        if appended!=Error.none {return 0,appended;}
    }
    if lexical.len==0&&tree.diagnostics.len==0 {
        let root_count=tree.roots.items.len;for root_index in 0..root_count {let root=tree.roots.items[root_index];
            let tag=tree.node(root).tag;if tag!=ast::tag_import_decl&&tag!=ast::tag_export_decl {continue;}
            let info=tree.import_decl(root);
            var path=info.path;
            var ns=info.namespace_;
            let previous .= self_.previous;
            if previous && linkedSyntax(previous,id,tree) {
                // DFS only needs the header. Keep the shared body untouched.
                let mapped,ok=self_.project.symbols.lookup(previous.symbols.get(path));
                if !ok {return 0,Error.invalid_artifact;}
                path=mapped;
                if ns!=0 {
                    let mapped_ns,found=self_.project.symbols.lookup(previous.symbols.get(ns));
                    if !found {return 0,Error.invalid_artifact;}
                    ns=mapped_ns;
                }
            }
            let appended=self_.project.imports.push(Import {declaration:DeclarationId {id,root, ..},path:path,namespace_:ns,bindings:info.bindings,span:info.path_span, ..});
            if appended!=Error.none {return 0,appended;}
        }
    }
    self_.project.units.items[id-1].imports=Range {start,(self_.project.imports.len-start) as u32, ..};return id,Error.none;
}
fn resolve<P>(self_:Loader<P>&,imported:Import,output:u8[>..<]&)->Error {return self_.inputs.resolve(self_.project.filename(imported.declaration.unit),self_.project.symbols.get(imported.path),self_.options,output);}
fn walk<P>(self_:Loader<P>&,root:UnitId)->Error {
    if self_.visits.items[root-1]==Visit.finished {return Error.none;}
    self_.visits.items[root-1]=Visit.active;let error=buffers::push(self_.stack,Frame {root, ..},loader_frame_runs);if error!=Error.none {return error;}
    while self_.stack.items.len!=0 {
        let top=self_.stack.items.len-1;let frame=self_.stack.items[top];let imports:Range=self_.project.units.items[frame.unit-1].imports;
        if frame.next==imports.len {let appended=self_.project.order.push(frame.unit);if appended!=Error.none {return appended;}self_.visits.items[frame.unit-1]=Visit.finished;buffers::resize(self_.stack,top);continue;}
        let edge=imports.start+frame.next;self_.stack.items[top].next++;let imported=self_.project.imports.items[edge];let origin=Origin {frame.unit,imported.span, ..};
        var resolved:u8[>..<]=[];let resolution_error=self_.resolve(imported,resolved);
        if resolution_error!=Error.none {
            if resolution_error==Error.out_of_memory {return resolution_error;}
            if resolution_error!=Error.invalid_path {return resolution_error;}
            let reported=self_.report(origin,Code.import_path,self_.project.symbols.get(imported.path),opt::some(err::error_name(resolution_error)));if reported!=Error.none {return reported;}continue;
        }
        let target,error=self_.read(resolved,origin);if error!=Error.none {return error;}if !target.present {continue;}
        self_.project.imports.items[edge].target=target.value;
        if self_.visits.items[target.value-1]==Visit.pending {self_.visits.items[target.value-1]=Visit.active;let error=buffers::push(self_.stack,Frame {target.value, ..},loader_frame_runs);if error!=Error.none {return error;}}
        else if self_.visits.items[target.value-1]==Visit.active {let reported=self_.report(origin,Code.import_cycle,self_.project.filename(target.value),opt::none<const u8[:]>());if reported!=Error.none {return reported;}}
    }
    return Error.none;
}
struct LoadContext {
    previous:const Project?=null,previous_seed_symbols:i64=0,parse_workers:u8=1,link_names:bool=true,entrypath:const u8[:],result:opt::Option<Project>,dependency:const squid_reuse_frozen_dependency::FrozenDependency?=null,mutable:squid_reuse_frozen_dependency::FrozenDependency?=null,mutable_owner:squid_reuse_dependency_payload::Owner?=null,reuse:opt::Option<const bool[:]>,library:bool=false,provided:bool=false,
}
fn publishLoaded(context:LoadContext&,project:const Project&,modules:const squid_reuse_frozen_dependency::Module[:]) {
 if context.reuse.present {context.result=opt::some<Project>(canonicalLoaded(project,modules,context.reuse.value));}
 else {context.result=opt::some<Project>(canonicalLoaded(project,modules,default<const bool[:]>()));}
}
fn withLoader<P,F>(options:Options,inputs:P&,context:LoadContext&)->Error {
    let scope=squid_phase_profile::enter(squid_phase_profile::Phase.load);
    let initialized,error=init();if error!=Error.none {scope.exit();return error;}
    var canonical_std_root=default<const u8[:]>();
    if options.std_root.present && options.std_root.value.len!=0 && !contains(options.std_root.value,0) {
        var canonical_std_buf:u8[>..<]=[];
        var std_inputs=FileInputs {..};
        if std_inputs.canonical(options.std_root.value,canonical_std_buf)==Error.none && canonical_std_buf.len!=0 {
            canonical_std_root=copySource(canonical_std_buf[..]);
        }
    }
    var loader=Loader<P> {may_link:context.parse_workers!=1 && context.link_names && options.input_mode==InputMode.project,previous:context.previous,previous_seed_symbols:context.previous_seed_symbols,options:options,canonical_std_root:canonical_std_root,project:initialized,inputs:inputs,files:LoaderFiles{},visits:LoaderVisits{},stack:LoaderStack{}, ..};loader.project.input_mode=options.input_mode;
    var failure=Error.none;
    let prior .= context.previous;
    if prior {
        failure=loader.project.units.ensure(prior.units.len);
        if failure==Error.none {failure=loader.project.imports.ensure(prior.imports.len);}
        if failure==Error.none {failure=loader.project.order.ensure(prior.order.len);}
        let pool .= parserSymbols(prior);
        if failure==Error.none {failure=loader.project.symbols.reserve(pool.entries.len,pool.bytes.len);}
    }
    if failure==Error.none {failure=F(context,loader);}
    scope.exit();
    if failure==Error.none && loader.project.diagnostics.len==0 && loader.parse_batch.shared!=0 &&
       projects[loader.project.lease-1].parse_shared==0 {
        var any_deferred=false;
        for u in loader.project.units.items {
            if u.deferred_parse_id!=0 && u.tree.lease==0 {any_deferred=true;break;}
        }
        if any_deferred {
            let shared,ok=loader.parse_batch.detachShared();
            if !ok {failure=Error.invalid_artifact;}
            else {projects[loader.project.lease-1].parse_shared=shared;}
        }
    }
    loader.deinitScratch();
    if failure!=Error.none {loader.project.deinit();return failure;}
    let dependency .=context.dependency;
    if dependency {publishLoaded(context,loader.project,dependency.modules);}else {publishLoaded(context,loader.project,default<const squid_reuse_frozen_dependency::Module[:]>());}
    return Error.none;
}
fn load(entrypath:const u8[:],options:Options)->Project,Error {
    var inputs=FileInputs {..};var context=LoadContext {entrypath:entrypath, ..};let error=withLoader(options,inputs,context,loadSource);
    if error!=Error.none {return Project {..},error;}return canonicalLoaded(context.result.value,default<const squid_reuse_frozen_dependency::Module[:]>(),default<const bool[:]>()),Error.none;
}
fn loadParallel(entrypath:const u8[:],options:Options,workers:u8)->Project,Error {
    var inputs=FileInputs {..};var context=LoadContext {parse_workers:workers,link_names:false,entrypath:entrypath, ..};let error=withLoader(options,inputs,context,loadSourceParallel);
    if error!=Error.none {return Project {..},error;}return canonicalLoaded(context.result.value,default<const squid_reuse_frozen_dependency::Module[:]>(),default<const bool[:]>()),Error.none;
}
fn loadWithInputs<P>(entrypath:const u8[:],options:Options,inputs:P&)->Project,Error {
    var context=LoadContext {entrypath:entrypath,provided:true, ..};
    let error=withLoader(options,inputs,context,loadSource);
    if error!=Error.none {return Project {..},error;}return canonicalLoaded(context.result.value,default<const squid_reuse_frozen_dependency::Module[:]>(),default<const bool[:]>()),Error.none;
}
fn loadWithInputsAndPrevious<P>(entrypath:const u8[:],options:Options,inputs:P&,previous:const Project?)->Project,Error {
    var context=LoadContext {previous:previous,entrypath:entrypath,provided:true, ..};
    let error=withLoader(options,inputs,context,loadSource);
    if error!=Error.none {return Project {..},error;}return canonicalLoaded(context.result.value,default<const squid_reuse_frozen_dependency::Module[:]>(),default<const bool[:]>()),Error.none;
}
fn loadWithParseWorkers<P>(entrypath:const u8[:],options:Options,inputs:P&,workers:u8,previous:const Project?,previous_seed_symbols:i64=0)->Project,Error {
    var context=LoadContext {previous:previous,previous_seed_symbols:previous_seed_symbols,parse_workers:workers,entrypath:entrypath,provided:true, ..};
    let error=withLoader(options,inputs,context,loadSourceParallel);
    if error!=Error.none {return Project {..},error;}return canonicalLoaded(context.result.value,default<const squid_reuse_frozen_dependency::Module[:]>(),default<const bool[:]>()),Error.none;
}
fn loadSource<P>(context:LoadContext&,loader:Loader<P>&)->Error {return loadSourceUsing(context,loader,serialParser);}
fn loadSourceParallel<P>(context:LoadContext&,loader:Loader<P>&)->Error {return loadSourceUsing(context,loader,prepareParseBatch);}
fn serialParser<P>(loader:Loader<P>&,entry:const u8[:],workers:u8) {}
fn loadSourceUsing<P,F>(context:LoadContext&,loader:Loader<P>&)->Error {
    let valid,error=loader.validateAliases();if error!=Error.none {return error;}if !valid {return Error.none;}
    if loader.options.prelude_path.present {
        let prelude,failure=loader.read(loader.options.prelude_path.value,Origin {..});if failure!=Error.none {return failure;}if !prelude.present {return Error.none;}
        loader.project.prelude_unit=prelude.value;let walked=loader.walk(prelude.value);if walked!=Error.none {return walked;}
        if loader.options.input_mode==InputMode.source&&loader.project.diagnostics.len!=0 {return Error.none;}
        let previous .= loader.previous;
        if previous && (!loader.stable_prefix || previous.prelude_unit!=prelude.value ||
            !squid_native::sameBytes(previous.unit(prelude.value).source,loader.project.unit(prelude.value).source) ||
            previous.filename(prelude.value)!=loader.project.filename(prelude.value)) {loader.previous .= null;}
        // Keep generated prelude names in the same prefix as parsed names.
        // Otherwise their IDs depend on every subsequent project import.
        if loader.project.input_mode==InputMode.project &&
           loader.project.diagnostics.len==0 && project_check::standardPrelude(loader.project) {
            let error=project_check::seedPreludeNames(loader.project);
            if error!=Error.none {return error;}
        }
        loader.prelude_ready=true;
    }
    loader.parser_seed=loader.project.symbols.entries.len;
    projects[loader.project.lease-1].parser_seed=loader.parser_seed;
    let seed_source .= loader.previous;
    if seed_source && (projects[seed_source.lease-1].parser_seed!=loader.parser_seed ||
       !sameParserPrefix(loader,seed_source,loader.parser_seed)) {loader.previous .= null;}
    let parallel=context.parse_workers!=1 && loader.options.input_mode==InputMode.project;
    let previous .= loader.previous;
    if parallel && !previous {F(loader,context.entrypath,context.parse_workers);}
    loader.reading_entry=loader.options.input_mode==InputMode.project;
    let entry,failure=loader.read(context.entrypath,Origin {..});loader.reading_entry=false;if failure!=Error.none {return failure;}if !entry.present {return Error.none;}
    loader.project.entry=entry.value;
    if entryPacket(loader.project).len!=0 {return loadEntryDependencies(loader,entry.value);}
    // A new symbol at the root invalidates the IDs of the remaining syntax.
    // Start the ordinary worker batch at its imports before walking them.
    if parallel && previous && loader.visits.items[entry.value-1]!=Visit.finished && loader.project.diagnostics.len==0 {
        let end=loader.project.unit(entry.value).parse_end;
        if !loader.previous || previous.entry!=entry.value || previous.unit(entry.value).parse_end!=end ||
           !sameParserPrefix(loader,previous,end) {
            loader.previous .= null;
            F(loader,context.entrypath,context.parse_workers);
        }
    }
    if loader.options.input_mode==InputMode.source {
        if loader.visits.items[entry.value-1]!=Visit.finished {let appended=loader.project.order.push(entry.value);if appended!=Error.none {return appended;}loader.visits.items[entry.value-1]=Visit.finished;}
    } else {return loader.walk(entry.value);}
    return Error.none;
}

fn linkSymbol(original:const squid_parse_symbols::Pool&,next:squid_parse_symbols::Pool&,map:u32[:],id:u32)->Error {
    if id==0 || map[id]!=0 {return Error.none;}
    let assigned,error=next.intern_hashed(original.get(id),original.entries.items[id-1].hash);
    if error==Error.none {map[id]=assigned;}
    return error;
}

// Bucket the existing topological order by maximum import depth. Ties keep
// their source order, and a long import chain takes one pass over its edges.
fn checkingOrder(project:const Project&,order:u32[>..]&) {
    var depth:u32[>..]=[];depth.resize(project.units.len,0);
    var maximum:u32=0;
    for id in project.order.items {
        var level:u32=0;
        for edge in project.unitImports(id) {level=max(level,depth[edge.target-1]+1);}
        if project.unit(id).implicit_prelude {level=max(level,depth[project.prelude_unit-1]+1);}
        depth[id-1]=level;maximum=max(maximum,level);
    }
    var next:u32[>..]=[];next.resize(maximum+1,0);
    for level in depth {next[level]++;}
    var offset:u32=0;
    for &at in next {let count=at;at=offset;offset+=count;}
    order.resize(project.units.len,0);
    for id in project.order.items {
        let level=depth[id-1];
        order[next[level]]=id;
        next[level]++;
    }
}

fn sameSymbolPool(a:const squid_parse_symbols::Pool&,b:const squid_parse_symbols::Pool&)->bool {
    if a.entries.len!=b.entries.len || a.bytes.len!=b.bytes.len {return false;}
    return squid_parse_symbols::samePrefix(a,b,a.entries.len);
}

// A producer sees its entire dependency chain, including generated names.
// Keep parser coordinates separately so unchanged syntax can serve both views.
fn linkCheckingNames(project:Project&,entry:u32,seed:i64,previous:const Project?,min_prefix:i64=0)->Error {
    let pool,error=squid_parse_symbols::initPooled();
    if error!=Error.none {return error;}
    let original .= projects[project.lease-1].parser_symbols;
    original=squid_parse_symbols::canonical(project.symbols);
    project.symbols=squid_parse_symbols::canonical(pool);
    if previous && previous.units.len==project.units.len && previous.entry==entry &&
       previous.imports.len==project.imports.len && previous.order.items==project.order.items &&
       projects[previous.lease-1].parser_symbols.lease!=0 {
        let prev_ps .= parserSymbols(previous);
        let old_map=projects[previous.lease-1].checking_ids;
        var prev_end=previous.unit(entry).parse_start;
        if min_prefix>prev_end {prev_end=min_prefix;}
        if old_map.len==original.entries.len+1 && prev_end>0 && prev_end<=previous.symbols.entries.len &&
           sameSymbolPool(original,prev_ps) {
            var all_same=true;
            for id in 1..project.units.len+1 {
                if id as u32==entry {continue;}
                let u .= project.units.items[id-1];
                let pu .= previous.units.items[id-1];
                let same_seed=pu.parse_end<=projects[previous.lease-1].parser_seed && sameSource(pu,u);
                let same_deferred=pu.tree.lease==0 && u.tree.lease==0 &&
                    pu.deferred_parse_id!=0 && pu.deferred_parse_id==u.deferred_parse_id &&
                    projects[previous.lease-1].parse_shared!=0 &&
                    projects[previous.lease-1].parse_shared==projects[project.lease-1].parse_shared;
                if (pu.tree.lease!=u.tree.lease && !same_seed) ||
                   (pu.tree.lease==0 && !same_deferred) ||
                   u.imports.start!=pu.imports.start || u.imports.len!=pu.imports.len ||
                   old_map[u.filename]!=pu.filename {
                    all_same=false;break;
                }
            }
            if all_same {
                let cerr=project.symbols.appendUniqueSlice(previous.symbols,0,prev_end);
                if cerr!=Error.none {return cerr;}
                for &unit in project.units.items {unit.filename=old_map[unit.filename];}
                for &edge in project.imports.items {edge.path=old_map[edge.path];}
                for id in 1..project.units.len+1 {
                    if id as u32==entry {continue;}
                    let unit .= project.units.items[id-1];
                    let prev_u .= previous.units.items[id-1];
                    let range=unit.imports;
                    if unit.tree.lease!=0 {
                        for &edge in project.imports.items[range.start..range.start+range.len] {
                            edge.namespace_=unit.tree.import_decl(edge.declaration.node).namespace_;
                        }
                    } else {
                        for &edge in project.imports.items[range.start..range.start+range.len] {
                            if edge.namespace_!=0 {edge.namespace_=old_map[edge.namespace_];}
                        }
                    }
                    unit.visible_names=prev_u.visible_names;
                }
                projects[project.lease-1].checking_ids=project_check::copyOwned(old_map);
                return Error.none;
            }
        }
    }
    // Preserve the entire previous checking symbol table when the project graph
    // is unchanged so adding new identifiers in one non-entry file appends at
    // the end without shifting symbol IDs or invalidating unrelated modules.
    if previous && previous.units.len==project.units.len && previous.entry==entry &&
       previous.imports.len==project.imports.len && previous.order.items==project.order.items &&
       projects[previous.lease-1].parser_symbols.lease!=0 && previous.symbols.entries.len>0 {
        let cerr=project.symbols.appendUniqueSlice(previous.symbols,0,previous.symbols.entries.len);
        if cerr!=Error.none {return cerr;}
        var names:u32[>..]=[];names.resize(original.entries.len+1,0);
        let prev_ps .= parserSymbols(previous);
        let old_map=projects[previous.lease-1].checking_ids;
        var common_ps:i64=0;
        let max_common=min(min(original.entries.len,prev_ps.entries.len),old_map.len-1);
        while common_ps<max_common {
            let ea=original.entries.items[common_ps];
            let eb=prev_ps.entries.items[common_ps];
            if ea.offset!=eb.offset || ea.len!=eb.len || ea.hash!=eb.hash {break;}
            common_ps+=1;
        }
        if common_ps>0 {
            let last_e=original.entries.items[common_ps-1];
            let byte_end=(last_e.offset as i64)+(last_e.len as i64);
            if byte_end>original.bytes.len || byte_end>prev_ps.bytes.len ||
               !squid_native::sameBytes(original.bytes.items[..byte_end],prev_ps.bytes.items[..byte_end]) {
                common_ps=0;
            }
        }
        if common_ps>0 {names[1..common_ps+1].move_from(old_map[1..common_ps+1]);}
        for i in common_ps+1..original.entries.len+1 {
            let error=linkSymbol(original,project.symbols,names[..],i as u32);
            if error!=Error.none {return error;}
        }
        for &unit in project.units.items {
            unit.filename=names[unit.filename];
        }
        for &edge in project.imports.items {
            edge.path=names[edge.path];
        }
        var ranges:Range[>..]=[];ranges.resize(project.units.len,Range{..});
        var contracts:project_check::ContractName[>..]=[];
        var unit_changed:bool[>..]=[];unit_changed.resize(project.units.len,false);
        var order:u32[>..]=[];checkingOrder(project,order);
        for id in order {
            if id==entry {continue;}
            let unit .= project.units.items[id-1];
            let prev_u .= previous.units.items[id-1];
            let unchanged_tree=sameSource(prev_u,unit) && prev_u.implicit_prelude==unit.implicit_prelude &&
                prev_u.filename==unit.filename && prev_u.visible_names!=0 &&
                (prev_u.tree.lease!=0 || (prev_u.deferred_parse_id!=0 && unit.deferred_parse_id==prev_u.deferred_parse_id &&
                 projects[project.lease-1].parse_shared!=0 &&
                 projects[project.lease-1].parse_shared==projects[previous.lease-1].parse_shared));
            var dep_changed=false;
            if unchanged_tree {
                if unit.implicit_prelude && project.prelude_unit!=0 && project.prelude_unit!=id && unit_changed[project.prelude_unit-1] {
                    dep_changed=true;
                }
                if !dep_changed {
                    for edge in project.unitImports(id) {
                        if unit_changed[edge.target-1] {dep_changed=true;break;}
                    }
                }
            } else {
                unit_changed[id-1]=true;
            }
            var max_vis:i64=prev_u.visible_names;
            if unchanged_tree {
                if prev_u.tree.lease!=0 && prev_u.tree.lease!=unit.tree.lease {
                    let linked,error=prev_u.tree.retainParsed();
                    if error!=Error.none {return error;}
                    unit.tree.deinit();
                    unit.tree=ast::canonical(linked);
                }
            } else {
                for old in unit.parse_names {
                    if (names[old] as i64)>max_vis {max_vis=names[old] as i64;}
                }
                if unit.tree.lease!=0 {
                    assert(!linkedSyntax(previous,id,unit.tree));
                    if !squid_reuse_parse_packet::relocate_tree(unit.tree,0,names[1..]) {return Error.invalid_artifact;}
                }
            }
            let range=unit.imports;
            if unit.tree.lease!=0 {
                for &edge in project.imports.items[range.start..range.start+range.len] {
                    edge.namespace_=unit.tree.import_decl(edge.declaration.node).namespace_;
                }
            } else {
                for &edge in project.imports.items[range.start..range.start+range.len] {
                    if edge.namespace_!=0 {edge.namespace_=names[edge.namespace_];}
                }
            }
            let before_prep=project.symbols.entries.len;
            var prepared=Error.none;
            if unchanged_tree && !dep_changed {
                prepared=project_check::collectUnitContractsOnly(project,id,ranges[..],contracts,names[..]);
            } else {
                prepared=project_check::prepareUnitNames(project,id,ranges[..],contracts,names[..]);
            }
            if prepared!=Error.none {return prepared;}
            if !unchanged_tree && project.symbols.entries.len>before_prep {max_vis=project.symbols.entries.len;}
            if unchanged_tree {unit.visible_names=prev_u.visible_names;}
            else {unit.visible_names=max_vis;}
        }
        projects[project.lease-1].checking_ids=project_check::copyOwned(names[..]);
        return Error.none;
    }
    if previous {
        let restored=restoreParserNames(project,previous);
        if restored!=Error.none {return restored;}
    }
    var cap_entries=original.entries.len;
    var cap_bytes=original.bytes.len;
    if previous {
        cap_entries=max(cap_entries,previous.symbols.entries.len);
        cap_bytes=max(cap_bytes,previous.symbols.bytes.len);
    }
    let rerr=project.symbols.reserve(cap_entries,cap_bytes);
    if rerr!=Error.none {return rerr;}
    var names:u32[>..]=[];names.resize(original.entries.len+1,0);
    for i in 1..seed+1 {
        let error=linkSymbol(original,project.symbols,names[..],i as u32);
        if error!=Error.none {return error;}
    }
    for &unit in project.units.items {
        let error=linkSymbol(original,project.symbols,names[..],unit.filename);
        if error!=Error.none {return error;}
        unit.filename=names[unit.filename];
    }
    for &edge in project.imports.items {
        let error=linkSymbol(original,project.symbols,names[..],edge.path);
        if error!=Error.none {return error;}
        edge.path=names[edge.path];
    }
    var ranges:Range[>..]=[];ranges.resize(project.units.len,Range{..});
    var contracts:project_check::ContractName[>..]=[];
    var order:u32[>..]=[];checkingOrder(project,order);
    for id in order {
        if id==entry {continue;}
        let unit .= project.units.items[id-1];
        for old in unit.parse_names {
            let error=linkSymbol(original,project.symbols,names[..],old);
            if error!=Error.none {return error;}
        }
        if unit.tree.lease!=0 {
            if !squid_reuse_parse_packet::relocate_tree(unit.tree,0,names[1..]) {return Error.invalid_artifact;}
            let range=unit.imports;
            for &edge in project.imports.items[range.start..range.start+range.len] {
                edge.namespace_=unit.tree.import_decl(edge.declaration.node).namespace_;
            }
        } else {
            let range=unit.imports;
            for &edge in project.imports.items[range.start..range.start+range.len] {
                if edge.namespace_!=0 {edge.namespace_=names[edge.namespace_];}
            }
        }
        let prepared=project_check::prepareUnitNames(project,id,ranges[..],contracts,names[..]);
        if prepared!=Error.none {return prepared;}
        unit.visible_names=project.symbols.entries.len;
    }
    projects[project.lease-1].checking_ids=project_check::copyOwned(names[..]);
    return Error.none;
}

fn loadEntryDependencies<P>(loader:Loader<P>&,entry:UnitId)->Error {
    let project .= loader.project;
    // Keep only the prelude and entry filename. DFS needs the paths spelled
    // by the entry's edges, but never inspects its body.
    var dependencies,error=squid_parse_symbols::initPooled();
    if error!=Error.none {return error;}
    let prefix=project.unit(entry).parse_start;
    let replay=project_check::replaySymbols(dependencies,project.symbols,prefix);
    if replay!=Error.none {dependencies.deinit();return replay;}
    let range=project.unit(entry).imports;
    for &edge in project.imports.items[range.start..range.start+range.len] {
        let path,failure=dependencies.intern(project.symbols.get(edge.path));
        if failure!=Error.none {dependencies.deinit();return failure;}
        edge.path=path;
    }
    project.symbols.deinit();
    project.symbols=squid_parse_symbols::canonical(dependencies);
    let walked=loader.walk(entry);
    if walked!=Error.none {return walked;}
    if project.diagnostics.len==0 && loader.may_link && project.units.len>=16 {
        let failure=linkCheckingNames(project,entry,prefix,loader.previous,loader.previous_seed_symbols);
        if failure!=Error.none {return failure;}
    } else {
        let previous .= loader.previous;
        if previous {
            let restored=restoreParserNames(project,previous);
            if restored!=Error.none {return restored;}
        }
        if project.diagnostics.len==0 {
            let prepared,failure=project_check::preparePersistentNames(project,entry);
            if failure!=Error.none {return failure;}
            assert(prepared);
        }
    }
    let root .= project.units.items[entry-1];
    root.parse_start=project.symbols.entries.len;
    if !squid_reuse_parse_packet::decode(entryPacket(project),project.symbols,root.tree) {return Error.out_of_memory;}
    root.parse_end=project.symbols.entries.len;
    for &edge in project.imports.items[range.start..range.start+range.len] {
        let info=root.tree.import_decl(edge.declaration.node);
        assert(edge.path==info.path);
        edge.namespace_=info.namespace_;
    }
    return Error.none;
}
fn validateReuseMask(dependency:const squid_reuse_frozen_dependency::FrozenDependency&,reuse:const bool[:])->Error {
    if reuse.len!=dependency.modules.len {return Error.invalid_artifact;}
    var prelude=opt::none<i64>();
    for module,index in dependency.modules {if module.identity.prelude {if prelude.present {return Error.invalid_artifact;}prelude=opt::some(index);}}
    for module,index in dependency.modules {
        if !reuse[index] {continue;}
        if module.implicit_prelude {if !prelude.present||!reuse[prelude.value] {return Error.invalid_artifact;}}
        for target in module.imports {if target==0||target>reuse.len||!reuse[target-1] {return Error.invalid_artifact;}}
        for request in module.source_imports {if request.target==0||request.target>reuse.len||!reuse[request.target-1] {return Error.invalid_artifact;}}
    }
    return Error.none;
}
reusable[] var owned_order:u32[>..]=[];
fn loadCompiled(entrypath:const u8[:],options:Options,dependency:squid_reuse_dependency_payload::Owned<squid_reuse_frozen_dependency::FrozenDependency>&)->Project,Error {
    var inputs=FileInputs {..};var context=LoadContext {entrypath:entrypath,dependency:dependency.value,mutable:dependency.value,mutable_owner:dependency.owner, ..};
    let error=withLoader(options,inputs,context,loadCompiledMode);if error!=Error.none {return Project {..},error;}return canonicalLoaded(context.result.value,dependency.value.modules,default<const bool[:]>()),Error.none;
}
fn loadCompiledReadOnly<P>(entrypath:const u8[:],options:Options,dependency:const squid_reuse_frozen_dependency::FrozenDependency&,inputs:P&,workers:u8=1)->Project,Error {
    var context=LoadContext {entrypath:entrypath,dependency:dependency,provided:true,parse_workers:workers,link_names:false, ..};let error=withLoader(options,inputs,context,loadCompiledMode);
    if error!=Error.none {return Project {..},error;}return canonicalLoaded(context.result.value,dependency.modules,default<const bool[:]>()),Error.none;
}
fn loadCompiledReadOnly(entrypath:const u8[:],options:Options,dependency:const squid_reuse_frozen_dependency::FrozenDependency&)->Project,Error {
    var inputs=FileInputs {..};var context=LoadContext {entrypath:entrypath,dependency:dependency, ..};let error=withLoader(options,inputs,context,loadCompiledMode);
    if error!=Error.none {return Project {..},error;}return canonicalLoaded(context.result.value,dependency.modules,default<const bool[:]>()),Error.none;
}
fn loadCompiledMixedReadOnly<P>(entrypath:const u8[:],options:Options,dependency:const squid_reuse_frozen_dependency::FrozenDependency&,inputs:P&,reuse:const bool[:],workers:u8)->Project,Error {
    let valid=validateReuseMask(dependency,reuse);if valid!=Error.none {return Project {..},valid;}
    var context=LoadContext {entrypath:entrypath,dependency:dependency,reuse:opt::some<const bool[:]>(reuse),parse_workers:workers,provided:true, ..};let error=withLoader(options,inputs,context,loadCompiledMode);
    if error!=Error.none {return Project {..},error;}return canonicalLoaded(context.result.value,dependency.modules,reuse),Error.none;
}

fn loadCompiledMode<P>(context:LoadContext&,loader:Loader<P>&)->Error {
    let dependency .= context.dependency;assert(dependency);let options=loader.options;
    if options.input_mode!=InputMode.project {return Error.input_mode_unsupported;}
    if dependency.modules.len>=options.max_files||dependency.modules.len>=0xffffffff {return Error.file_limit;}
    loader.project.compiled_modules=dependency.modules;
    if context.reuse.present {loader.project.compiled_reuse=context.reuse.value;}
    let valid,error=loader.validateAliases();if error!=Error.none {return error;}if !valid {return Error.none;}
    let mutable=context.mutable;
    if mutable {
        let owner=context.mutable_owner;assert(owner!=null);
        var units:u32[>..]=[];for index in 0..dependency.modules.len {units.push((index+1) as u32);}
        { let propagated_error = squid_reuse_dependency_relink::relink(owner,mutable,loader.project.symbols,units); if propagated_error != Error.none { return propagated_error; } }
    } else {
        if dependency.symbols.len==0||dependency.symbols[0].text.len!=0 {return Error.invalid_artifact;}
        for name,ordinal in dependency.symbols[1..] {
            let symbol,failure=loader.project.symbols.intern(name.text);if failure!=Error.none {return failure;}
            if symbol!=ordinal+1 {return Error.invalid_artifact;}
        }
        for module,ordinal in dependency.modules {if module.core.unit!=ordinal+1||module.interface.unit!=ordinal+1 {return Error.invalid_artifact;}}
    }
    for module,index in dependency.modules {
        let id=(index+1) as u32;let cached=loader.project.compiledModule(id)!=null;
        if cached&&(module.identity.source_bytes>options.max_source_bytes||module.identity.source_bytes>max(0,options.max_total_source_bytes-loader.project.source_bytes)) {return Error.source_limit;}
        let filename,failure=loader.project.symbols.intern(module.identity.normalized_path);if failure!=Error.none {return failure;}
        { let propagated_error = loader.project.units.push(Unit {filename:filename,source:default<const u8[:]>(),tree:ast::Tree {..},implicit_prelude:module.implicit_prelude,is_std:module.identity.prelude || isStdPath(module.identity.normalized_path,options,loader.canonical_std_root), ..}); if propagated_error != Error.none { return propagated_error; } }
        if cached {loader.project.source_bytes+=module.identity.source_bytes;}
        loader.files.insert(filename,id,loader_file_slots);var visit=Visit.unloaded;if cached {visit=Visit.finished;}let error=buffers::push(loader.visits,visit,loader_visit_runs);if error!=Error.none {return error;}
        let start=loader.project.imports.len as u32;
        for request in module.source_imports {
            let path,path_error=loader.project.symbols.intern(request.path);if path_error!=Error.none {return path_error;}
            { let propagated_error = loader.project.imports.push(Import {declaration:DeclarationId {id,0, ..},target:request.target,path:path,namespace_:0,bindings:ast::List {..},span:Span {..}, ..}); if propagated_error != Error.none { return propagated_error; } }
        }
        loader.project.units.items[id-1].imports=Range {start,(loader.project.imports.len-start) as u32, ..};
        if module.identity.prelude {
            if !cached {return Error.dependency_set_changed;}if loader.project.prelude_unit!=0 {return Error.invalid_artifact;}
            if !options.prelude_path.present {return Error.stale_artifact;}let expected=options.prelude_path.value;
            if context.provided {
                var canonical:u8[>..<]=[];{ let propagated_error = loader.inputs.canonical(expected,canonical); if propagated_error != Error.none { return propagated_error; } }
                if canonical!=module.identity.normalized_path {return Error.stale_artifact;}
            } else if expected!=module.identity.normalized_path {return Error.stale_artifact;}
            loader.project.prelude_unit=id;
        }
    }
    if (loader.project.prelude_unit!=0)!=options.prelude_path.present {return Error.stale_artifact;}
    loader.prelude_ready=loader.project.prelude_unit!=0;
    if context.parse_workers!=1 {prepareParseBatch(loader,context.entrypath,context.parse_workers);}
    let entry,failure=loader.read(context.entrypath,Origin {..});if failure!=Error.none {return failure;}if !entry.present {return Error.none;}
    if entry.value<=dependency.modules.len {return Error.dependency_set_changed;}
    loader.project.entry=entry.value;{ let propagated_error = loader.walk(entry.value); if propagated_error != Error.none { return propagated_error; } }
    if context.library {return Error.none;}
    if loader.project.diagnostics.len==0 {
        var seen:bool[>..<]=[];seen.resize(loader.project.units.len,false);var stack:UnitId[>..<]=[];stack.push(entry.value);
        while stack.len!=0 {
            let unit=stack[stack.len-1];stack.resize(stack.len-1);
            if unit==0||unit>seen.len {return Error.invalid_artifact;}if seen[unit-1] {continue;}seen[unit-1]=true;
            if loader.project.unit(unit).implicit_prelude {stack.push(loader.project.prelude_unit);}
            for edge in loader.project.unitImports(unit) {stack.push(edge.target);}
        }
        for reached in seen {if !reached {return Error.dependency_set_changed;}}
    }
    return Error.none;
}

fn selectedImportParts(source_filename:const u8[:],raw:const u8[:],options:Options)->const u8[:],const u8[:],Error {
 if starts(raw,"./")||starts(raw,"../") {let directory=squid_support_path::dirnameEnd(source_filename);if !directory.present {return default<const u8[:]>(),default<const u8[:]>(),Error.invalid_path;}return source_filename[..directory.value],raw,Error.none;}
 var matched:i64=0;var selected:i64=-1;if options.std_root.present&&starts(raw,"std/") {matched=4;}
 for alias,index in options.aliases {if alias.prefix.len>matched&&starts(raw,alias.prefix) {matched=alias.prefix.len;selected=index;}}
 if matched==0 {return default<const u8[:]>(),default<const u8[:]>(),Error.invalid_path;}
 if selected>=0 {return options.aliases[selected].root,raw[matched..],Error.none;}return options.std_root.value,raw[matched..],Error.none;
}
