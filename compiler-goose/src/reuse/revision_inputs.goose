// One revision owns exact settings, acquisition outcomes and import decisions.
// These are source observations, never semantic/evaluated-value certificates.
namespace squid_reuse_revision_inputs;
import dictionary;
import reuse.project;
import reuse.frozen_dependency;
import reuse.dependency_closure;
import reuse.source_overlays;
import parse.lexer;
import parse.token;
import support.option;
import support.error;
import support.native;
import support.goosehash;
import support.pooled_buffer;
import support.pooled_map;
type Error=squid_error::Error;
type Options=squid_reuse_project::Options;
type Alias=squid_reuse_project::Alias;
type Digest=u8[32];
type Text=squid_support::Option<const u8[:]>;
enum Outcome {inactive,bytes{value:const u8[:]},failure{error:Error,cause:const u8[:]}}
struct Entry {key:const u8[:]=default<const u8[:]>(),result:Outcome=Outcome.inactive}
struct Resolution {source:const u8[:]=default<const u8[:]>(),request:const u8[:]=default<const u8[:]>(),result:Outcome=Outcome.inactive}
struct Counts {canonical_reads:i64=0,source_reads:i64=0,resolutions:i64=0}

struct View {options:Options,paths:const Entry[:]=default<const Entry[:]>(),files:const Entry[:]=default<const Entry[:]>(),imports:const Resolution[:]=default<const Resolution[:]>(),counts:Counts=Counts{}}
reusable[] var bytes_pool:u8[>..]=[];
reusable[] var aliases_pool:Alias[>..]=[];
reusable[] var entry_pool:Entry[>..]=[];
reusable[] var resolution_pool:Resolution[>..]=[];
reusable[] var index_pool:dictionary_slot<const u8[:],u32>[>..]=[];
reusable[] var text_map_pool:dictionary_slot<const u8[:],const u8[:]>[>..]=[];
reusable[] var digest_pool:dictionary_slot<u32,Digest>[>..]=[];
reusable[] var mask_pool:bool[>..]=[];
fn own(bytes:const u8[:])->const u8[:] {if bytes.len==0 {return default<const u8[:]>();}let result=bytes_pool.alloc_slice(bytes.len);result.move_from(bytes);return result;}
fn ownedText(bytes:const u8[:])->const u8[:] {if bytes.len==0 {return default<const u8[:]>();}let canonical=bytes_pool.realloc_slice(bytes,bytes.len);assert(squid_support::same_slice_identity(canonical,bytes));let start=bytes_pool.index_of(canonical[0]);return bytes_pool[start..start+bytes.len];}
fn canonicalOutcome(value:Outcome)->Outcome {match value {bytes payload=>{return Outcome.bytes{ownedText(payload.value)};},failure payload=>{return Outcome.failure{payload.error,ownedText(payload.cause)};},inactive=>{return Outcome.inactive;}}}
fn pushEntry(buffer:squid_support_pooled_buffer::Buffer<Entry>&,value:Entry)->Error {
 let length=buffer.items.len;let error=buffer.ensure(length+1,entry_pool);if error!=squid_error::Error.none {return error;}
 let owned=entry_pool.realloc_slice(buffer.storage,buffer.storage.len);assert(squid_support::same_slice_identity(owned,buffer.storage));let start=entry_pool.index_of(owned[0]);let destination=entry_pool[start..start+owned.len];
 destination[length]=Entry{ownedText(value.key),canonicalOutcome(value.result)};buffer.items=destination[..length+1];return squid_error::Error.none;
}
fn pushResolution(buffer:squid_support_pooled_buffer::Buffer<Resolution>&,value:Resolution)->Error {
 let length=buffer.items.len;let error=buffer.ensure(length+1,resolution_pool);if error!=squid_error::Error.none {return error;}
 let owned=resolution_pool.realloc_slice(buffer.storage,buffer.storage.len);assert(squid_support::same_slice_identity(owned,buffer.storage));let start=resolution_pool.index_of(owned[0]);let destination=resolution_pool[start..start+owned.len];
 destination[length]=Resolution{ownedText(value.source),ownedText(value.request),canonicalOutcome(value.result)};buffer.items=destination[..length+1];return squid_error::Error.none;
}
fn free(bytes:const u8[:]) {if bytes.len!=0 {bytes_pool.free_slice(bytes);}}
fn deinit(result:Outcome) {match result {bytes payload=>{free(payload.value);},failure payload=>{free(payload.cause);},inactive=>{}}}
fn deinit(entry:Entry) {free(entry.key);entry.result.deinit();}
fn deinit(entry:Resolution) {free(entry.source);free(entry.request);entry.result.deinit();}
fn value(result:Outcome)->const u8[:],Error {match result {bytes payload=>{return ownedText(payload.value),squid_error::Error.none;},failure payload=>{return default<const u8[:]>(),payload.error;},inactive=>{abort("inactive source observation");}}}
fn success(result:Outcome)->Text {match result {bytes payload=>{return squid_support::some<const u8[:]>(ownedText(payload.value));},failure=>{return squid_support::none<const u8[:]>();},inactive=>{abort("inactive source observation");}}}
fn get(entries:const Entry[:],key:const u8[:])->squid_support::Option<Outcome> {for entry in entries {if entry.key==key {return squid_support::some(entry.result);}}return squid_support::none<Outcome>();}
fn capturedSource(self_:View,canonical_path:const u8[:])->Text {let result=get(self_.files,canonical_path);if !result.present {return squid_support::none<const u8[:]>();}return success(result.value);}
fn copyText(text:Text)->Text {if text.present {return squid_support::some<const u8[:]>(own(text.value));}return squid_support::none<const u8[:]>();}
fn copyOptions(options:Options)->Options {
 let prelude=copyText(options.prelude_path);let std_root=copyText(options.std_root);
 let aliases=aliases_pool.alloc_slice(options.aliases.len);for alias,index in options.aliases {aliases[index]=Alias{own(alias.prefix),own(alias.root)};}
 return Options{options.input_mode,prelude,std_root,aliases,options.max_source_bytes,options.max_total_source_bytes,options.max_files};
}
fn freeOptions(options:Options) {if options.prelude_path.present {free(options.prelude_path.value);}if options.std_root.present {free(options.std_root.value);}for alias in options.aliases {free(alias.prefix);free(alias.root);}if options.aliases.len!=0 {aliases_pool.free_slice(options.aliases);}}
struct State {
 live:bool=false,frozen:bool=false,generation:u64=0,options:Options=default<Options>(),paths:squid_support_pooled_buffer::Buffer<Entry> =squid_support_pooled_buffer::Buffer<Entry>{},files:squid_support_pooled_buffer::Buffer<Entry> =squid_support_pooled_buffer::Buffer<Entry>{},imports:squid_support_pooled_buffer::Buffer<Resolution> =squid_support_pooled_buffer::Buffer<Resolution>{},
 path_index:squid_support_pooled_map::Map<const u8[:],u32> =squid_support_pooled_map::Map<const u8[:],u32>{},file_index:squid_support_pooled_map::Map<const u8[:],u32> =squid_support_pooled_map::Map<const u8[:],u32>{},import_index:squid_support_pooled_map::Map<const u8[:],u32> =squid_support_pooled_map::Map<const u8[:],u32>{},dir_canon:squid_support_pooled_map::Map<const u8[:],const u8[:]> =squid_support_pooled_map::Map<const u8[:],const u8[:]> {},prefetched:squid_support_pooled_map::Map<const u8[:],const u8[:]> =squid_support_pooled_map::Map<const u8[:],const u8[:]> {},digests:squid_support_pooled_map::Map<u32,Digest> =squid_support_pooled_map::Map<u32,Digest>{},counts:Counts=Counts{},sources:squid_support::Option<squid_reuse_source_overlays::Set> =squid_support::none<squid_reuse_source_overlays::Set>(),last_cause:const u8[:]=default<const u8[:]>(),
}
reusable var states:State[>..]=[];
struct Snapshot {slot:u32=0,generation:u64=0}
fn valid(self_:const Snapshot&)->bool {return self_.slot!=0 && self_.slot-1<states.len && states[self_.slot-1].live && !states[self_.slot-1].frozen && states[self_.slot-1].generation==self_.generation;}
fn state(self_:Snapshot)->State& {assert(self_.valid());return states[self_.slot-1];}
fn options(self_:Snapshot)->const Options& {return self_.state().options;}
fn counts(self_:Snapshot)->Counts {return self_.state().counts;}
fn init(options:Options)->Snapshot,Error {
 if states.len>=0xffffffff {return Snapshot{},squid_error::Error.out_of_memory;}let generation=squid_native::fresh_owner_id();let at=states.alloc_index(State{live:true,generation:generation,options:copyOptions(options)});return Snapshot{(at+1) as u32,generation},squid_error::Error.none;
}
fn initWithSources(options:Options,sources:const squid_reuse_source_overlays::Source[:])->Snapshot,Error {let value,error=init(options);if error!=squid_error::Error.none {return Snapshot{},error;}var result=value;if sources.len!=0 {let value,error=squid_reuse_source_overlays::init(sources,options);if error!=squid_error::Error.none {result.deinit();return Snapshot{},error;}result.state().sources=squid_support::Option<squid_reuse_source_overlays::Set>{true,value};}return result,squid_error::Error.none;}
fn freeTextMap(map:squid_support_pooled_map::Map<const u8[:],const u8[:]>&) {
 for slot in map.slots {if slot.tag!=0 {free(slot.key);free(slot.val);}}
 map.deinit(text_map_pool);
}
fn deinitIndexes(self_:Snapshot&) {self_.state().path_index.deinit(index_pool);self_.state().file_index.deinit(index_pool);for slot in self_.state().import_index.slots {if slot.tag!=0 {free(slot.key);}}self_.state().import_index.deinit(index_pool);freeTextMap(self_.state().dir_canon);freeTextMap(self_.state().prefetched);self_.state().digests.deinit(digest_pool);}
fn destroy(slot:u32,generation:u64) {assert(slot!=0 && slot-1<states.len && states[slot-1].live && states[slot-1].generation==generation);let at=slot-1;let state:State& =states[at];if state.sources.present {state.sources.value.deinit();}freeOptions(state.options);for entry in state.paths.items {entry.deinit();}for entry in state.files.items {entry.deinit();}for entry in state.imports.items {entry.deinit();}state.paths.deinit(entry_pool);state.files.deinit(entry_pool);state.imports.deinit(resolution_pool);state.path_index.deinit(index_pool);state.file_index.deinit(index_pool);for slot in state.import_index.slots {if slot.tag!=0 {free(slot.key);}}state.import_index.deinit(index_pool);freeTextMap(state.dir_canon);freeTextMap(state.prefetched);state.digests.deinit(digest_pool);free(state.last_cause);state=State{};states.free(at);}
fn deinit(self_:Snapshot&) {if self_.slot==0 {return;}assert(self_.valid());destroy(self_.slot,self_.generation);self_=Snapshot{};}
fn view(self_:const Snapshot&)->View {assert(self_.valid());return View{self_.state().options,self_.state().paths.items,self_.state().files.items,self_.state().imports.items,self_.state().counts};}
struct Frozen {slot:u32=0,generation:u64=0}
fn valid(self_:Frozen)->bool {return self_.slot!=0 && self_.slot-1<states.len && states[self_.slot-1].live && states[self_.slot-1].frozen && states[self_.slot-1].generation==self_.generation;}
fn frozenOwner(slot:u32,generation:u64)->Frozen {assert(slot!=0 && slot-1<states.len && states[slot-1].live && states[slot-1].frozen && states[slot-1].generation==generation);return Frozen{slot,generation};}
fn freeze(self_:Snapshot&)->Frozen {assert(self_.valid());self_.deinitIndexes();let state:State& =states[self_.slot-1];state.frozen=true;let result=frozenOwner(self_.slot,self_.generation);self_=Snapshot{};return result;}
fn deinit(self_:Frozen&) {if self_.slot!=0 {destroy(self_.slot,self_.generation);}self_=Frozen{};}
fn frozenView(slot:u32,generation:u64)->View {assert(slot!=0 && slot-1<states.len && states[slot-1].live && states[slot-1].frozen && states[slot-1].generation==generation);let state:const State& =states[slot-1];return View{state.options,state.paths.items,state.files.items,state.imports.items,state.counts};}
fn view(self_:const Frozen&)->View {return frozenView(self_.slot,self_.generation);}
fn capturedSource(self_:const Frozen&,path:const u8[:])->Text {return self_.view().capturedSource(path);}
fn capturedSource(self_:const Snapshot&,path:const u8[:])->Text {assert(self_.valid());let position .= self_.state().file_index.get(path);if !position {return squid_support::none<const u8[:]>();}return success(self_.state().files.items[position].result);}
fn lookup(entries:const Entry[:],index:const squid_support_pooled_map::Map<const u8[:],u32>&,key:const u8[:])->squid_support::Option<Outcome> {let position .= index.get(key);if !position {return squid_support::none<Outcome>();}return squid_support::some(entries[position].result);}
fn publish(self_:Snapshot&,entries:squid_support_pooled_buffer::Buffer<Entry>&,index:squid_support_pooled_map::Map<const u8[:],u32>&,key:const u8[:],result:Outcome)->Outcome,Error {
 if entries.items.len>=0xffffffff {result.deinit();return Outcome.inactive,squid_error::Error.out_of_memory;}let error=entries.ensure(entries.items.len+1,entry_pool);if error!=squid_error::Error.none {result.deinit();return Outcome.inactive,error;}
 if index.slots.len==0 {index.grow(8,index_pool);}else if (index.count+1)*3>index.slots.len*2 {index.grow(index.slots.len*2,index_pool);}
 let owned=own(key);let position=entries.items.len as u32;let error=pushEntry(entries,Entry{owned,result});if error!=squid_error::Error.none {free(owned);result.deinit();return Outcome.inactive,error;}index.insert(owned,position,index_pool);return result,squid_error::Error.none;
}
fn clearCause(self_:Snapshot&) {free(self_.state().last_cause);self_.state().last_cause=default<const u8[:]>();}
fn setCause(self_:Snapshot&,cause:const u8[:]) {let owned=own(cause);self_.clearCause();self_.state().last_cause=owned;}
fn observedValue(self_:Snapshot&,result:Outcome)->const u8[:],Error {match result {failure payload=>{self_.setCause(payload.cause);},_=>{self_.clearCause();}}return value(result);}
fn tryFastCanonicalAndPrefetch(self_:Snapshot&,path:const u8[:],out_name:u8[>..<]&)->bool {
 var slash:i64=-1;
 var i=path.len;
 while i>0 {i--;if path[i]=='/' {slash=i;break;}}
 if slash<=0 || slash+1>=path.len {return false;}
 let dir=path[..slash];
 let leaf=path[slash+1..];
 if leaf=="." || leaf==".." {return false;}
 for b in path {if b==0 {return false;}}
 let st .= self_.state();
 var canon_dir=default<const u8[:]>();
 let cached .= st.dir_canon.get(dir);
 if cached {
  canon_dir=cached;
 } else {
  var inputs=squid_reuse_project::FileInputs{};
  var tmp:u8[>..<]=[];
  if inputs.canonical(dir,tmp)!=squid_error::Error.none || tmp.len==0 {return false;}
  let k=own(dir);
  let v=own(tmp[..]);
  if st.dir_canon.slots.len==0 {st.dir_canon.grow(16,text_map_pool);}
  else if (st.dir_canon.count+1)*3>st.dir_canon.slots.len*2 {st.dir_canon.grow(st.dir_canon.slots.len*2,text_map_pool);}
  st.dir_canon.insert(k,v,text_map_pool);
  canon_dir=v;
 }
 out_name.clear();
 out_name.append(canon_dir);
 if out_name.len>1 || out_name[0]!='/' {out_name.push('/');}
 out_name.append(leaf);
 // If overlaid, canonicalPath already handled it if present; still verify nofollow for disk.
 if st.sources.present && st.sources.value.files().contains(out_name[..]) {return true;}
 out_name.push(0);
 let cap=min(st.options.max_source_bytes,4294967295)+1;
 var size:i64=0;
 let fd=squid_native::open_regular_nofollow_sized(out_name[0],cap as u64,size);
 out_name.resize(out_name.len-1);
 if fd<0 {out_name.clear();return false;}
 if size>=0 && size<=cap && !st.prefetched.contains(out_name[..]) {
  var ok=true;
  var owned_bytes=default<const u8[:]>();
  if size>0 {
   let buf=bytes_pool.alloc_slice(size);
   var got:i64=0;
   while got<size {
    let count=squid_native::read(fd,buf[got],(size-got) as u64);
    if count<=0 {ok=false;break;}
    got+=count;
   }
   if ok {owned_bytes=buf;} else {bytes_pool.free_slice(buf);}
  }
  let closed=squid_native::close(fd);
  if ok {
   let pk=own(out_name[..]);
   if st.prefetched.slots.len==0 {st.prefetched.grow(64,text_map_pool);}
   else if (st.prefetched.count+1)*3>st.prefetched.slots.len*2 {st.prefetched.grow(st.prefetched.slots.len*2,text_map_pool);}
   st.prefetched.insert(pk,owned_bytes,text_map_pool);
  }
  return true;
 }
 let closed=squid_native::close(fd);
 return true;
}

fn canonical(self_:Snapshot&,path:const u8[:])->const u8[:],Error {
 if !self_.valid() {return default<const u8[:]>(),squid_error::Error.invalid_artifact;}let old=lookup(self_.state().paths.items,self_.state().path_index,path);if old.present {return self_.observedValue(old.value);}self_.state().counts.canonical_reads++;
 var result=Outcome.inactive;var name:u8[>..<]=[];
 if self_.tryFastCanonicalAndPrefetch(path,name) {
  result=Outcome.bytes{own(name[..])};
 } else {
  if self_.state().sources.present {let error=squid_reuse_source_overlays::canonicalPath(path,name);if error==squid_error::Error.out_of_memory {return default<const u8[:]>(),error;}if error!=squid_error::Error.none {result=Outcome.failure{error,own(squid_error::error_name(error))};}else if self_.state().sources.value.files().contains(name[..]) {result=Outcome.bytes{own(name[..])};}}
  if result==Outcome.inactive {var inputs=squid_reuse_project::FileInputs{};name.clear();let error=inputs.canonical(path,name);if error==squid_error::Error.out_of_memory {return default<const u8[:]>(),error;}if error!=squid_error::Error.none {result=Outcome.failure{error,own(inputs.cause(error))};}else {result=Outcome.bytes{own(name[..])};}}
 }
 let published,error=self_.publish(self_.state().paths,self_.state().path_index,path,result);if error!=squid_error::Error.none {return default<const u8[:]>(),error;}return self_.observedValue(published);
}
fn read(self_:Snapshot&,path:const u8[:])->const u8[:],Error {
 if !self_.valid() {return default<const u8[:]>(),squid_error::Error.invalid_artifact;}let old=lookup(self_.state().files.items,self_.state().file_index,path);if old.present {return self_.observedValue(old.value);}self_.state().counts.source_reads++;let cap=min(self_.state().options.max_source_bytes,4294967295)+1;var result=Outcome.inactive;
 if self_.state().sources.present {let found .= self_.state().sources.value.files().get(path);if found {if found.present {result=Outcome.bytes{own(found.value)};}else {result=Outcome.failure{squid_error::Error.file_not_found,own("FileNotFound")};}}}
 if result==Outcome.inactive {
  let p_idx = squid_support_pooled_map::probe(self_.state().prefetched, path);
  if p_idx >= 0 {
   let bytes:const u8[:]=self_.state().prefetched.slots[p_idx].val;
   self_.state().prefetched.slots[p_idx].val=default<const u8[:]>();
   result=Outcome.bytes{bytes};
  }
 }
 if result==Outcome.inactive {var inputs=squid_reuse_project::FileInputs{};var bytes:u8[>..<]=[];let error=inputs.read(path,cap,bytes);if error==squid_error::Error.out_of_memory {return default<const u8[:]>(),error;}if error!=squid_error::Error.none {result=Outcome.failure{error,own(inputs.cause(error))};}else {result=Outcome.bytes{own(bytes[..])};}}
 let published,error=self_.publish(self_.state().files,self_.state().file_index,path,result);if error!=squid_error::Error.none {return default<const u8[:]>(),error;}return self_.observedValue(published);
}
fn resolve(self_:Snapshot&,source:const u8[:],request:const u8[:])->const u8[:],Error {
 if !self_.valid() {return default<const u8[:]>(),squid_error::Error.invalid_artifact;}var key:u8[>..<]=[];let length=source.len as u64;for shift in 0..8 {key.push((length>>(shift*8)) as! u8);}key.append(source);key.append(request);
 let prior .= self_.state().import_index.get(key[..]);if prior {let result=self_.state().imports.items[prior].result;match result {bytes payload=>{return payload.value,squid_error::Error.none;},failure=>{return default<const u8[:]>(),squid_error::Error.invalid_path;},inactive=>{abort("inactive import observation");}}}
 self_.state().counts.resolutions++;var bytes:u8[>..<]=[];let error=squid_reuse_project::resolveImportPath(source,request,self_.state().options,bytes);if error==squid_error::Error.out_of_memory {return default<const u8[:]>(),error;}if error!=squid_error::Error.none && error!=squid_error::Error.invalid_path {return default<const u8[:]>(),error;}var result: Outcome = Outcome.inactive;if error==squid_error::Error.none {result=Outcome.bytes{own(bytes[..])};}else {result=Outcome.failure{squid_error::Error.invalid_path,own("InvalidPath")};}
 var published=false;
 if self_.state().imports.items.len>=0xffffffff {let __cleanup_result_1_0: const u8[:] = default<const u8[:]>(); let __cleanup_result_1_1: Error = squid_error::Error.out_of_memory; {if !published {result.deinit();}} return __cleanup_result_1_0, __cleanup_result_1_1;}let error=self_.state().imports.ensure(self_.state().imports.items.len+1,resolution_pool);if error!=squid_error::Error.none {let __cleanup_result_2_0: const u8[:] = default<const u8[:]>(); let __cleanup_result_2_1: Error = error; {if !published {result.deinit();}} return __cleanup_result_2_0, __cleanup_result_2_1;}
 if self_.state().import_index.slots.len==0 {self_.state().import_index.grow(8,index_pool);}else if (self_.state().import_index.count+1)*3>self_.state().import_index.slots.len*2 {self_.state().import_index.grow(self_.state().import_index.slots.len*2,index_pool);}
 let position=self_.state().imports.items.len as u32;let owned_source=own(source);let owned_request=own(request);let error=pushResolution(self_.state().imports,Resolution{owned_source,owned_request,result});if error!=squid_error::Error.none {free(owned_source);free(owned_request);let __cleanup_result_3_0: const u8[:] = default<const u8[:]>(); let __cleanup_result_3_1: Error = error; {if !published {result.deinit();}} return __cleanup_result_3_0, __cleanup_result_3_1;}self_.state().import_index.insert(own(key[..]),position,index_pool);published=true;let __cleanup_result_4_0, __cleanup_result_4_1 = value(result); {if !published {result.deinit();}} return __cleanup_result_4_0, __cleanup_result_4_1;
 {if !published {result.deinit();}} }
fn sourceDigest(self_:Snapshot&,path:const u8[:],bytes:const u8[:])->Digest,Error {assert(self_.valid());let position .= self_.state().file_index.get(path);if !position {return squid_support_goosehash::hash256(bytes),squid_error::Error.none;}match self_.state().files.items[position].result {bytes payload=>{assert(squid_support::same_slice_identity(payload.value,bytes));},_=>{abort("digest requires successful captured source");}}let position_value:u32=position;let found .= self_.state().digests.get(position_value);if found {return found,squid_error::Error.none;}let digest=squid_support_goosehash::hash256(bytes);self_.state().digests.insert(position_value,digest,digest_pool);return digest,squid_error::Error.none;}
struct Provider {snapshot:Snapshot=Snapshot{}}
fn provider(self_:Snapshot&)->Provider {assert(self_.valid());return Provider{self_};}
fn canonical(self_:Provider&,path:const u8[:],output:u8[>..<]&)->Error {let bytes,error=self_.snapshot.canonical(path);if error!=squid_error::Error.none {return error;}output.append(bytes);return squid_error::Error.none;}
fn read(self_:Provider&,path:const u8[:],limit:i64,output:u8[>..<]&)->Error {let bytes,error=self_.snapshot.read(path);if error!=squid_error::Error.none {return error;}if bytes.len>limit {self_.snapshot.setCause("StreamTooLong");return squid_error::Error.stream_too_long;}output.append(bytes);return squid_error::Error.none;}
fn readView(self_:Provider&,path:const u8[:],limit:i64,scratch:u8[>..<]&)->const u8[:],Error {let bytes,error=self_.snapshot.read(path);if error!=squid_error::Error.none {return default<const u8[:]>(),error;}if bytes.len>limit {self_.snapshot.setCause("StreamTooLong");return default<const u8[:]>(),squid_error::Error.stream_too_long;}return bytes,squid_error::Error.none;}
fn resolve(self_:Provider&,source:const u8[:],request:const u8[:],options:Options,output:u8[>..<]&)->Error {let bytes,error=self_.snapshot.resolve(source,request);if error!=squid_error::Error.none {return error;}output.append(bytes);return squid_error::Error.none;}
// Discovery borrows overlay bytes and samples ordinary files. The loader
// alone records canonical names, reads, import decisions and error causes.
fn probeSource(self_:Provider&,path:const u8[:],maximum:i64,name:u8[>..<]&,bytes:u8[>..<]&)->bool {
    let overlays=self_.snapshot.state().sources;
    if overlays.present {
        if squid_reuse_source_overlays::canonicalPath(path,name)!=squid_error::Error.none {return false;}
        let file .= overlays.value.files().get(name[..]);
        if file {
            if !file.present || file.value.len>maximum {return false;}
            bytes.append(file.value);
            return true;
        }
        name.clear();
    }
    var disk=squid_reuse_project::FileInputs{};
    return disk.probeSource(path,maximum,name,bytes);
}
fn probeSourceOwned(self_:Provider&,path:const u8[:],maximum:i64,dir_map:dictionary<const u8[:],const u8[:]>&,dir_owned:const u8[:][>..<]&,name:u8[>..<]&)->const u8[:],bool {
    let empty=default<const u8[:]>();
    let overlays=self_.snapshot.state().sources;
    if overlays.present {
        if squid_reuse_source_overlays::canonicalPath(path,name)!=squid_error::Error.none {return empty,false;}
        let file .= overlays.value.files().get(name[..]);
        if file {
            if !file.present || file.value.len>maximum {return empty,false;}
            return squid_reuse_project::copySource(file.value),true;
        }
        name.clear();
    }
    var disk=squid_reuse_project::FileInputs{};
    return disk.probeSourceOwned(path,maximum,dir_map,dir_owned,name);
}
fn recordProbedCanonical(self_:Provider&,path:const u8[:],canonical:const u8[:])->Error {
    if !self_.snapshot.valid() {return squid_error::Error.invalid_artifact;}
    let old=lookup(self_.snapshot.state().paths.items,self_.snapshot.state().path_index,path);
    if old.present {return squid_error::Error.none;}
    self_.snapshot.state().counts.canonical_reads++;
    let result=Outcome.bytes{own(canonical)};
    let ignored,error=self_.snapshot.publish(self_.snapshot.state().paths,self_.snapshot.state().path_index,path,result);
    if error!=squid_error::Error.none {return error;}
    self_.snapshot.clearCause();
    return squid_error::Error.none;
}
fn recordProbedRead(self_:Provider&,canonical:const u8[:],bytes:const u8[:],limit:i64)->Error {
    if !self_.snapshot.valid() {return squid_error::Error.invalid_artifact;}
    let old=lookup(self_.snapshot.state().files.items,self_.snapshot.state().file_index,canonical);
    if !old.present {
        self_.snapshot.state().counts.source_reads++;
        let result=Outcome.bytes{own(bytes)};
        let ignored,error=self_.snapshot.publish(self_.snapshot.state().files,self_.snapshot.state().file_index,canonical,result);
        if error!=squid_error::Error.none {return error;}
        self_.snapshot.clearCause();
    }
    if bytes.len>limit {self_.snapshot.setCause("StreamTooLong");return squid_error::Error.stream_too_long;}
    return squid_error::Error.none;
}
fn cause(self_:const Provider&,error:Error)->const u8[:] {if self_.snapshot.state().last_cause.len!=0 {return self_.snapshot.state().last_cause;}return squid_error::error_name(error);}
fn optionalTextEqual(left:Text,right:Text)->bool {if left.present!=right.present {return false;}if !left.present {return true;}return left.value==right.value;}
fn entryPathEqualsPrevious(self_:Snapshot&,requested:const u8[:],old_canonical:const u8[:])->bool,Error {let path,error=self_.canonical(requested);if error==squid_error::Error.out_of_memory {return false,error;}if error!=squid_error::Error.none {return false,squid_error::Error.none;}return path==old_canonical,squid_error::Error.none;}
fn entryEqualsPrevious(self_:Snapshot&,requested:const u8[:],old_canonical:const u8[:],previous:View)->bool,Error {
 let same,error=self_.entryPathEqualsPrevious(requested,old_canonical);if error!=squid_error::Error.none || !same {return false,error;}let captured=get(previous.files,old_canonical);if !captured.present {return false,squid_error::Error.none;}let expected=success(captured.value);if !expected.present {return false,squid_error::Error.none;}let actual,error=self_.read(old_canonical);if error==squid_error::Error.out_of_memory {return false,error;}if error!=squid_error::Error.none {return false,squid_error::Error.none;}return expected.value==actual,squid_error::Error.none;
}
fn equalsPrevious(self_:Snapshot&,previous:View)->bool,Error {return self_.matchesPrevious(previous,false);}
fn triviaEqualsPrevious(self_:Snapshot&,previous:View)->bool,Error {return self_.matchesPrevious(previous,true);}
fn matchesPrevious(self_:Snapshot&,previous:View,trivia:bool)->bool,Error {
 let left=self_.state().options;let right=previous.options;
 // Keep the source's exact option schema guard next to its explicit comparison.
 var option_fields:i64=0;const for <N,A> in fields<Options> {option_fields++;}var alias_fields:i64=0;const for <N,A> in fields<Alias> {alias_fields++;}assert(option_fields==7 && alias_fields==2);
 if left.input_mode!=right.input_mode || left.max_source_bytes!=right.max_source_bytes || left.max_total_source_bytes!=right.max_total_source_bytes || left.max_files!=right.max_files || !optionalTextEqual(left.prelude_path,right.prelude_path) || !optionalTextEqual(left.std_root,right.std_root) || left.aliases.len!=right.aliases.len {return false,squid_error::Error.none;}
 for actual,index in left.aliases {let old=right.aliases[index];if actual.prefix!=old.prefix || actual.root!=old.root {return false,squid_error::Error.none;}}
 if previous.files.len==0 {return false,squid_error::Error.none;}var total:i64=0;
 for entry in previous.paths {let expected=success(entry.result);if !expected.present {return false,squid_error::Error.none;}let actual,error=self_.canonical(entry.key);if error==squid_error::Error.out_of_memory {return false,error;}if error!=squid_error::Error.none || expected.value!=actual {return false,squid_error::Error.none;}}
 for entry in previous.files {
  let expected=success(entry.result);if !expected.present {return false,squid_error::Error.none;}let actual,error=self_.read(entry.key);if error==squid_error::Error.out_of_memory {return false,error;}if error!=squid_error::Error.none {return false,squid_error::Error.none;}
  if expected.value!=actual {if !trivia || actual.len>self_.state().options.max_source_bytes {return false,squid_error::Error.none;}let same,error=sameTokens(expected.value,actual);if error!=squid_error::Error.none || !same {return false,error;}}
  if actual.len>0x7fffffffffffffff-total {total=0x7fffffffffffffff;}else {total+=actual.len;}
 }
 if total>self_.state().options.max_total_source_bytes {return false,squid_error::Error.none;}
 for entry in previous.imports {let expected=success(entry.result);if !expected.present {return false,squid_error::Error.none;}let actual,error=self_.resolve(entry.source,entry.request);if error==squid_error::Error.out_of_memory {return false,error;}if error!=squid_error::Error.none || expected.value!=actual {return false,squid_error::Error.none;}}return true,squid_error::Error.none;
}
fn sameTokens(left:const u8[:],right:const u8[:])->bool,Error {
 var old_tokens:squid_parse_token::Token[>..<]=[];var old_comments:squid_parse_token::Token[>..<]=[];var old_issues:squid_parse_lexer::Diagnostic[>..<]=[];var before=squid_parse_lexer::init(old_tokens,old_comments,old_issues);let error=squid_parse_lexer::lex(left,before);if error==squid_error::Error.out_of_memory {return false,error;}if error!=squid_error::Error.none {return false,squid_error::Error.none;}
 if right.len>0xffffffff {return false,squid_error::Error.none;}var right_snapshot:u8[>..]=[];right_snapshot.append(right);
 var new_tokens:squid_parse_token::Token[>..<]=[];var new_comments:squid_parse_token::Token[>..<]=[];var new_issues:squid_parse_lexer::Diagnostic[>..<]=[];var after=squid_parse_lexer::init(new_tokens,new_comments,new_issues);let error=squid_parse_lexer::lex(right_snapshot,after);if error==squid_error::Error.out_of_memory {return false,error;}if error!=squid_error::Error.none {return false,squid_error::Error.none;}
 if old_issues.len!=0 || new_issues.len!=0 || old_tokens.len!=new_tokens.len {return false,squid_error::Error.none;}
 for old,index in old_tokens {let new=new_tokens[index];if old.tag!=new.tag || squid_parse_token::text(old,left)!=squid_parse_token::text(new,right_snapshot) {return false,squid_error::Error.none;}if index!=0 && (old_tokens[index-1].end==old.start)!=(new_tokens[index-1].end==new.start) {return false,squid_error::Error.none;}}return true,squid_error::Error.none;
}
fn releaseMask(mask:bool[:]) {if mask.len!=0 {mask_pool.free_slice(mask);}}
// The modules of `seed` whose sources and imports are unchanged in this
// snapshot, or none when the bundle cannot be used at all.
fn reusableModules(self_:Snapshot&,seed:const squid_reuse_frozen_dependency::FrozenDependency&)->squid_support::Option<bool[:]>,Error {
 if self_.state().options.input_mode!=squid_reuse_project::InputMode.project || seed.modules.len==0 || seed.modules.len>=self_.state().options.max_files {return squid_support::none<bool[:]>(),squid_error::Error.none;}
 let reuse=mask_pool.alloc_slice(seed.modules.len);for &same in reuse {same=false;}var transferred=false;var total:i64=0;var prelude=squid_support::none<i64>();
 for module,index in seed.modules {
  let canonical_path,error=self_.canonical(module.identity.normalized_path);if error==squid_error::Error.out_of_memory {let __cleanup_result_5_0: squid_support::Option<bool[:]> = squid_support::none<bool[:]>(); let __cleanup_result_5_1: Error = error; {if !transferred {releaseMask(reuse);}} return __cleanup_result_5_0, __cleanup_result_5_1;}if error!=squid_error::Error.none || canonical_path!=module.identity.normalized_path {let __cleanup_result_6_0: squid_support::Option<bool[:]> = squid_support::none<bool[:]>(); let __cleanup_result_6_1: Error = squid_error::Error.none; {if !transferred {releaseMask(reuse);}} return __cleanup_result_6_0, __cleanup_result_6_1;}
  let bytes,error=self_.read(canonical_path);if error==squid_error::Error.out_of_memory {let __cleanup_result_7_0: squid_support::Option<bool[:]> = squid_support::none<bool[:]>(); let __cleanup_result_7_1: Error = error; {if !transferred {releaseMask(reuse);}} return __cleanup_result_7_0, __cleanup_result_7_1;}if error!=squid_error::Error.none {let __cleanup_result_8_0: squid_support::Option<bool[:]> = squid_support::none<bool[:]>(); let __cleanup_result_8_1: Error = squid_error::Error.none; {if !transferred {releaseMask(reuse);}} return __cleanup_result_8_0, __cleanup_result_8_1;}
  if bytes.len>self_.state().options.max_source_bytes || bytes.len>max(self_.state().options.max_total_source_bytes-total,0) {let __cleanup_result_9_0: squid_support::Option<bool[:]> = squid_support::none<bool[:]>(); let __cleanup_result_9_1: Error = squid_error::Error.none; {if !transferred {releaseMask(reuse);}} return __cleanup_result_9_0, __cleanup_result_9_1;}total+=bytes.len;
  let digest,error=self_.sourceDigest(canonical_path,bytes);if error!=squid_error::Error.none {let __cleanup_result_10_0: squid_support::Option<bool[:]> = squid_support::none<bool[:]>(); let __cleanup_result_10_1: Error = error; {if !transferred {releaseMask(reuse);}} return __cleanup_result_10_0, __cleanup_result_10_1;}reuse[index]=bytes.len==module.identity.source_bytes && digest==module.identity.source_digest;
  if module.identity.prelude {if prelude.present || !self_.state().options.prelude_path.present {let __cleanup_result_11_0: squid_support::Option<bool[:]> = squid_support::none<bool[:]>(); let __cleanup_result_11_1: Error = squid_error::Error.none; {if !transferred {releaseMask(reuse);}} return __cleanup_result_11_0, __cleanup_result_11_1;}let actual,error=self_.canonical(self_.state().options.prelude_path.value);if error==squid_error::Error.out_of_memory {let __cleanup_result_12_0: squid_support::Option<bool[:]> = squid_support::none<bool[:]>(); let __cleanup_result_12_1: Error = error; {if !transferred {releaseMask(reuse);}} return __cleanup_result_12_0, __cleanup_result_12_1;}if error!=squid_error::Error.none || actual!=canonical_path {let __cleanup_result_13_0: squid_support::Option<bool[:]> = squid_support::none<bool[:]>(); let __cleanup_result_13_1: Error = squid_error::Error.none; {if !transferred {releaseMask(reuse);}} return __cleanup_result_13_0, __cleanup_result_13_1;}prelude=squid_support::some(index);}
  if reuse[index] {for request in module.source_imports {if request.target==0 || request.target>seed.modules.len {let __cleanup_result_14_0: squid_support::Option<bool[:]> = squid_support::none<bool[:]>(); let __cleanup_result_14_1: Error = squid_error::Error.none; {if !transferred {releaseMask(reuse);}} return __cleanup_result_14_0, __cleanup_result_14_1;}let resolved,error=self_.resolve(canonical_path,request.path);if error==squid_error::Error.out_of_memory {let __cleanup_result_15_0: squid_support::Option<bool[:]> = squid_support::none<bool[:]>(); let __cleanup_result_15_1: Error = error; {if !transferred {releaseMask(reuse);}} return __cleanup_result_15_0, __cleanup_result_15_1;}if error!=squid_error::Error.none {let __cleanup_result_16_0: squid_support::Option<bool[:]> = squid_support::none<bool[:]>(); let __cleanup_result_16_1: Error = squid_error::Error.none; {if !transferred {releaseMask(reuse);}} return __cleanup_result_16_0, __cleanup_result_16_1;}let target,error=self_.canonical(resolved);if error==squid_error::Error.out_of_memory {let __cleanup_result_17_0: squid_support::Option<bool[:]> = squid_support::none<bool[:]>(); let __cleanup_result_17_1: Error = error; {if !transferred {releaseMask(reuse);}} return __cleanup_result_17_0, __cleanup_result_17_1;}if error!=squid_error::Error.none || target!=seed.modules[request.target-1].identity.normalized_path {let __cleanup_result_18_0: squid_support::Option<bool[:]> = squid_support::none<bool[:]>(); let __cleanup_result_18_1: Error = squid_error::Error.none; {if !transferred {releaseMask(reuse);}} return __cleanup_result_18_0, __cleanup_result_18_1;}}}
 }
 var dictionary_budget:i64=0x7fffffffffffffff;if total<=0x3fffffffffffffff {dictionary_budget=max(65536,total*2);}for symbol in seed.symbols {if symbol.text.len>dictionary_budget {let __cleanup_result_19_0: squid_support::Option<bool[:]> = squid_support::none<bool[:]>(); let __cleanup_result_19_1: Error = squid_error::Error.none; {if !transferred {releaseMask(reuse);}} return __cleanup_result_19_0, __cleanup_result_19_1;}dictionary_budget-=symbol.text.len;}
 if prelude.present!=self_.state().options.prelude_path.present {let __cleanup_result_20_0: squid_support::Option<bool[:]> = squid_support::none<bool[:]>(); let __cleanup_result_20_1: Error = squid_error::Error.none; {if !transferred {releaseMask(reuse);}} return __cleanup_result_20_0, __cleanup_result_20_1;}var changed=true;
 while changed {changed=false;for module,index in seed.modules {if !reuse[index] {continue;}for target in module.imports {if target==0 || target>reuse.len {let __cleanup_result_21_0: squid_support::Option<bool[:]> = squid_support::none<bool[:]>(); let __cleanup_result_21_1: Error = squid_error::Error.none; {if !transferred {releaseMask(reuse);}} return __cleanup_result_21_0, __cleanup_result_21_1;}if !reuse[target-1] {reuse[index]=false;changed=true;break;}}}}
 if prelude.present && !reuse[prelude.value] {let __cleanup_result_22_0: squid_support::Option<bool[:]> = squid_support::none<bool[:]>(); let __cleanup_result_22_1: Error = squid_error::Error.none; {if !transferred {releaseMask(reuse);}} return __cleanup_result_22_0, __cleanup_result_22_1;}transferred=true;let __cleanup_result_24_0: squid_support::Option<bool[:]> = squid_support::some(reuse); let __cleanup_result_24_1: Error = squid_error::Error.none; {if !transferred {releaseMask(reuse);}} return __cleanup_result_24_0, __cleanup_result_24_1;
 {if !transferred {releaseMask(reuse);}} }
fn admits(self_:Snapshot&,seed:const squid_reuse_frozen_dependency::FrozenDependency&)->bool,Error {
 if self_.state().options.input_mode!=squid_reuse_project::InputMode.project || seed.modules.len>=self_.state().options.max_files {return false,squid_error::Error.none;}var total:i64=0;var found_prelude=false;
 for module in seed.modules {
  let canonical_path,error=self_.canonical(module.identity.normalized_path);if error==squid_error::Error.out_of_memory {return false,error;}if error!=squid_error::Error.none {return false,squid_error::Error.none;}let bytes,error=self_.read(canonical_path);if error==squid_error::Error.out_of_memory {return false,error;}if error!=squid_error::Error.none {return false,squid_error::Error.none;}let digest,error=self_.sourceDigest(canonical_path,bytes);if error!=squid_error::Error.none {return false,error;}if squid_reuse_dependency_closure::validateProducerDigest(module,canonical_path,bytes.len,digest)!=squid_error::Error.none {return false,squid_error::Error.none;}
  if bytes.len>self_.state().options.max_source_bytes || bytes.len>max(self_.state().options.max_total_source_bytes-total,0) {return false,squid_error::Error.none;}total+=bytes.len;
  if module.identity.prelude {if !self_.state().options.prelude_path.present {return false,squid_error::Error.none;}let prelude,error=self_.canonical(self_.state().options.prelude_path.value);if error==squid_error::Error.out_of_memory {return false,error;}if error!=squid_error::Error.none || prelude!=canonical_path {return false,squid_error::Error.none;}found_prelude=true;}
  for request in module.source_imports {if request.target==0 || request.target>seed.modules.len {return false,squid_error::Error.none;}let resolved,error=self_.resolve(canonical_path,request.path);if error==squid_error::Error.out_of_memory {return false,error;}if error!=squid_error::Error.none {return false,squid_error::Error.none;}let target,error=self_.canonical(resolved);if error==squid_error::Error.out_of_memory {return false,error;}if error!=squid_error::Error.none || target!=seed.modules[request.target-1].identity.normalized_path {return false,squid_error::Error.none;}}
 }return found_prelude==self_.state().options.prelude_path.present,squid_error::Error.none;
}
// Portable views borrow byte runs; only their three header arrays are owned.
struct Pair {key:const u8[:]=default<const u8[:]>(),value:const u8[:]=default<const u8[:]>()}
struct PersistedImport {source:const u8[:]=default<const u8[:]>(),request:const u8[:]=default<const u8[:]>(),value:const u8[:]=default<const u8[:]>()}
struct Wire {options:Options,paths:const Pair[:],files:const Pair[:],imports:const PersistedImport[:]}
reusable[] var pairs_pool:Pair[>..]=[];
reusable[] var persisted_imports_pool:PersistedImport[>..]=[];
// The frozen owner is the sole authority; portable header arrays are made only for encoding.
struct Persisted {owner:Frozen=Frozen{}}
fn capturePersisted(owner:const Frozen&)->squid_support::Option<Wire>,Error {
 let record=owner.view();
 let paths=pairs_pool.alloc_slice(record.paths.len);let files=pairs_pool.alloc_slice(record.files.len);let imports=persisted_imports_pool.alloc_slice(record.imports.len);var published=false;
 for entry,index in record.paths {let bytes=success(entry.result);if !bytes.present {let __cleanup_result_25_0: squid_support::Option<Wire> = squid_support::none<Wire>(); let __cleanup_result_25_1: Error = squid_error::Error.none; {if !published {releaseWire(Wire{record.options,paths,files,imports});}} return __cleanup_result_25_0, __cleanup_result_25_1;}paths[index]=Pair{ownedText(entry.key),ownedText(bytes.value)};}for entry,index in record.files {let bytes=success(entry.result);if !bytes.present {let __cleanup_result_26_0: squid_support::Option<Wire> = squid_support::none<Wire>(); let __cleanup_result_26_1: Error = squid_error::Error.none; {if !published {releaseWire(Wire{record.options,paths,files,imports});}} return __cleanup_result_26_0, __cleanup_result_26_1;}files[index]=Pair{ownedText(entry.key),ownedText(bytes.value)};}for entry,index in record.imports {let bytes=success(entry.result);if !bytes.present {let __cleanup_result_27_0: squid_support::Option<Wire> = squid_support::none<Wire>(); let __cleanup_result_27_1: Error = squid_error::Error.none; {if !published {releaseWire(Wire{record.options,paths,files,imports});}} return __cleanup_result_27_0, __cleanup_result_27_1;}imports[index]=PersistedImport{ownedText(entry.source),ownedText(entry.request),ownedText(bytes.value)};}published=true;let __cleanup_result_28_0: squid_support::Option<Wire> = squid_support::some(Wire{record.options,paths,files,imports}); let __cleanup_result_28_1: Error = squid_error::Error.none; {if !published {releaseWire(Wire{record.options,paths,files,imports});}} return __cleanup_result_28_0, __cleanup_result_28_1;
 {if !published {releaseWire(Wire{record.options,paths,files,imports});}} }
fn releaseWire(wire:Wire) {if wire.paths.len!=0 {pairs_pool.free_slice(wire.paths);}if wire.files.len!=0 {pairs_pool.free_slice(wire.files);}if wire.imports.len!=0 {persisted_imports_pool.free_slice(wire.imports);}}
fn cloneWire(wire:Wire)->Persisted,Error {
 let value,error=init(wire.options);if error!=squid_error::Error.none {return Persisted{},error;}var snapshot=value;var transferred=false;
 for pair in wire.paths {let outcome,error=snapshot.publish(snapshot.state().paths,snapshot.state().path_index,pair.key,Outcome.bytes{own(pair.value)});if error!=squid_error::Error.none {let __cleanup_result_29_0: Persisted = Persisted{}; let __cleanup_result_29_1: Error = error; {if !transferred {snapshot.deinit();}} return __cleanup_result_29_0, __cleanup_result_29_1;}}for pair in wire.files {let outcome,error=snapshot.publish(snapshot.state().files,snapshot.state().file_index,pair.key,Outcome.bytes{own(pair.value)});if error!=squid_error::Error.none {let __cleanup_result_30_0: Persisted = Persisted{}; let __cleanup_result_30_1: Error = error; {if !transferred {snapshot.deinit();}} return __cleanup_result_30_0, __cleanup_result_30_1;}}
 for entry in wire.imports {let result=Resolution{own(entry.source),own(entry.request),Outcome.bytes{own(entry.value)}};let error=pushResolution(snapshot.state().imports,result);if error!=squid_error::Error.none {result.deinit();let __cleanup_result_31_0: Persisted = Persisted{}; let __cleanup_result_31_1: Error = error; {if !transferred {snapshot.deinit();}} return __cleanup_result_31_0, __cleanup_result_31_1;}}
 let owner=snapshot.freeze();transferred=true;return Persisted{owner},squid_error::Error.none;
 {if !transferred {snapshot.deinit();}} }
// Decoded wire always arrives with its typed decoder owner. Success consumes
// that owner; failure leaves it intact. No const-cast or foreign-pool free occurs.
fn adoptPersisted<W>(decoded:W&)->Persisted,Error {let result,error=cloneWire(decoded.value);if error!=squid_error::Error.none {return Persisted{},error;}decoded.deinit();return result,squid_error::Error.none;}
fn deinit(self_:Persisted&) {self_.owner.deinit();self_=Persisted{};}
fn view(self_:const Persisted&)->View {let record=self_.owner.view();return View{record.options,record.paths,record.files,record.imports,Counts{}};}
