namespace squid_reuse_epoch_resolution_cache;
import std;
import support.error;
import support.option;
import support.native;

type Error = squid_error::Error;
struct Entry { generation: u32 = 0, root: u32 = 0, result: u32 = 0 }
// Fixed descriptors point only into generation-checked global owner metadata.
// Raw EntryBuffer.restore can be called without restoring the high-water metadata.
// Such a table uses its normal physical lookup until the next generation or growth.
struct EntryBuffer { items:Entry[:]=default<Entry[:]>(),len:i64=0,restored:bool=false }
reusable[] var entry_runs:Entry[>..]=[];
fn clear(self_:EntryBuffer&) {if self_.items.len!=0 {entry_runs.free_slice(self_.items);}self_.items=default<Entry[:]>();self_.len=0;self_.restored=false;}
fn restore(self_:EntryBuffer&,values:const Entry[:]) {
 let replacement=entry_runs.alloc_slice(values.len);replacement.move_from(values);
 clear(self_);self_.items=replacement;self_.len=values.len;self_.restored=values.len!=0;
}
fn resize(self_:EntryBuffer&,length:i64) {assert(length>=0&&length<=self_.len);if length==self_.len {return;}restore(self_,self_.items[..length]);}
fn resize(self_:EntryBuffer&,length:i64,value:Entry) {
 assert(length>=0);if length<=self_.len {resize(self_,length);return;}
 let restored=self_.restored;let replacement=entry_runs.alloc_slice(length);replacement[..self_.len].move_from(self_.items);
 for index in self_.len..length {replacement[index]=value;}clear(self_);self_.items=replacement;self_.len=length;self_.restored=restored;
}
struct State {entries:EntryBuffer=EntryBuffer {..},generation: u32=0, mutation: u32=0, other: u32=0, count: i64=0, high_water: i64=0,live:bool=false,owner:u64=0}
reusable var states:State[>..]=[];
var inactive:State=State {..};
struct Cache {entries:EntryBuffer& =inactive.entries,generation: u32& =inactive.generation, mutation: u32& =inactive.mutation, other: u32& =inactive.other, count: i64& =inactive.count, high_water: i64& =inactive.high_water,lease:u32=0,lease_generation:u64=0}
fn initPooled()->Cache,Error {
 if states.len>=0xffffffff {return Cache {..},squid_error::Error.out_of_memory;}
 let generation=squid_native::fresh_owner_id();let at=states.alloc_index(State {live:true,owner:generation, ..});let state:State& =states[at];
 return Cache {entries:state.entries,generation:state.generation, mutation:state.mutation, other:state.other, count:state.count, high_water:state.high_water,lease:(at+1) as u32,lease_generation:generation, ..},squid_error::Error.none;
}
fn valid(cache:const Cache&)->bool {return cache.lease!=0&&cache.lease-1<states.len&&states[cache.lease-1].live&&states[cache.lease-1].owner==cache.lease_generation;}
fn deinit(cache:Cache&) {if cache.lease==0 {return;}assert(valid(cache));cache.entries.clear();let at=cache.lease-1;states[at].live=false;states.free(at);cache=Cache {..};}
inline fn activate(cache: Cache&, mutation: u32, other: u32) -> bool {
    assert(cache.lease != 0 && cache.lease - 1 < states.len);
    let st: State& = states[cache.lease - 1];
    assert(st.live && st.owner == cache.lease_generation);
    if st.generation == 4294967295 { return false; }
    if st.generation != 0 && st.mutation == mutation && st.other == other { return true; }
    st.entries.restored = false;
    st.generation++; st.mutation = mutation; st.other = other; st.count = 0;
    return st.generation != 4294967295;
}
// The physical home is part of the type-store snapshot layout.
inline fn index(root:u32,mask:i64)->i64 {
    var mixed=root;
    mixed^=mixed>>16; mixed*=2146121005;
    mixed^=mixed>>15; mixed*=2221713035;
    mixed^=mixed>>16;
    return (mixed as i64)&mask;
}
inline fn search(entries:const Entry[:],gen:u32,root:u32,var at:i64)->squid_support::Option<u32> {
    let mask=entries.len-1;
    loop {
        let e .= entries[at];
        if e.generation!=gen {return squid_support::none<u32>();}
        if e.root==root {return squid_support::some(e.result);}
        at=(at+1)&mask;
    }
}
inline fn get(cache:const Cache&,root:u32)->squid_support::Option<u32> {
    assert(cache.lease!=0);
    let st .= states[cache.lease-1];
    assert(st.live && st.owner==cache.lease_generation);
    let entries=st.entries.items;
    if st.generation==0 || entries.len==0 || (root as i64>=st.high_water && !st.entries.restored) {return squid_support::none<u32>();}
    return search(entries,st.generation,root,index(root,entries.len-1));
}
fn place(entries: Entry[:], entry: Entry) {
    var slot = index(entry.root, entries.len - 1);
    while entries[slot].generation == entry.generation { slot = (slot + 1) & (entries.len - 1); }
    entries[slot] = entry;
}
fn reindex(cache:Cache&,capacity:i64) {
 let replacement=entry_runs.alloc_slice(capacity);
 let raw=cache.entries.restored;
 var upper:i64=cache.high_water;
 for entry in cache.entries.items {
  if entry.generation==cache.generation {
   place(replacement,entry);
   if raw {upper=max(upper,(entry.root as i64)+1);}
  }
 }
 if raw {cache.high_water=upper;}
 cache.entries.clear();cache.entries.items=replacement;cache.entries.len=capacity;
}
fn grow(cache:Cache&)->Error {
 let old=cache.entries.len;
 if old>0x3fffffffffffffff {return squid_error::Error.out_of_memory;}
 reindex(cache,max(8,old*2));return squid_error::Error.none;
}
fn put(cache: Cache&, root: u32, result: u32) -> Error {
    assert(cache.lease!=0);
    let st:State& =states[cache.lease-1];
    assert(st.live && st.owner==cache.lease_generation);
    let gen = st.generation;
    if gen == 0 || gen == 4294967295 { abort("inactive resolution cache"); }
    if st.entries.len == 0 {
        let error = grow(cache); if error != squid_error::Error.none { return error; }
    }
    var entries = st.entries.items;
    var mask = entries.len - 1;
    var slot = index(root, mask);
    loop {
        let e .= entries[slot];
        if e.generation != gen { break; }
        if e.root == root { e.result = result; return squid_error::Error.none; }
        slot = (slot + 1) & mask;
    }
    if st.count >= entries.len - entries.len / 4 {
        let error = grow(cache); if error != squid_error::Error.none { return error; }
        entries = st.entries.items;
        mask = entries.len - 1;
        slot = index(root, mask);
        while entries[slot].generation == gen { slot = (slot + 1) & mask; }
    }
    entries[slot] = Entry { gen, root, result , ..};
    st.count++; let high_water:i64=st.high_water; st.high_water = max(high_water, root as i64 + 1);
    return squid_error::Error.none;
}
