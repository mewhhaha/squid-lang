// One project backend runs serially in each request process. A recording lives
// only around that emission. The writer reports scalar offsets and body IDs,
// so no borrow of a generator, Core module or scratch buffer can escape.
namespace squid_direct_relocations;
struct Site { unit:u32, node:u32, offset:i64 }
// `copy` marks an operand of a function that was put into another one. A replay
// makes the copies again.
struct BodySite { site:Site, function:u32, generation:i64, copy:bool=false }
// `moves` is where the changes of this body begin.
struct BodyStart { generation:i64, position:i64, moves:i64 }
// Operands from `from` on are `shift` further on than they were.
struct Move { from:i64, shift:i64 }
// An operand of a function that is also in a copy of it inside of another one.
struct Copy { function:u32, offset:i64, position:i64 }
struct Snapshot { sites:Site[:]=default<Site[:]>(), body_sites:BodySite[:]=default<BodySite[:]>(), has_staged:bool=false }
reusable[] var site_pool:Site[>..]=[];
reusable[] var body_site_pool:BodySite[>..]=[];
var recording:bool=false;
var staged_flag:bool=false;
var suppressed_unit:u32=0;
var used:i64=0;
var pending:Site[>..<]=[];
var bodies:BodySite[>..<]=[];
var sites:Site[>..<]=[];
var committed_bodies:BodySite[>..<]=[];
var starts:BodyStart[>..<]=[];
var moves:Move[>..<]=[];
var moves_done:i64=0;
var copies:Copy[>..<]=[];
// The first of `bodies` for each function plus one, and the next one for each of `bodies`.
var body_first:i64[>..<]=[];
var body_next:i64[>..<]=[];
var staged_seen:u64[>..<]=[];
var staged_seen_count:i64=0;

fn clearStagedSeen() {
    staged_seen.clear();
    staged_seen_count=0;
}
fn markStagedSeen(key:u64)->bool {
    let k=if key==0 { 0xffffffffffffffff as u64 } else { key };
    if staged_seen.len==0 || (staged_seen_count+1)*3>staged_seen.len*2 {
        let cap=if staged_seen.len==0 { 64 } else { staged_seen.len*2 };
        var old_keys:u64[>..<]=[];
        for old in staged_seen {
            if old!=0 { old_keys.push(old); }
        }
        staged_seen.resize(cap,0);
        for i in 0..cap { staged_seen[i]=0; }
        let mask=(cap-1) as u64;
        for old in old_keys {
            let h=old*0x9e3779b97f4a7c15;
            var s=((h^(h>>32)) & mask) as i64;
            while staged_seen[s]!=0 { s=(s+1) & (mask as i64); }
            staged_seen[s]=old;
        }
    }
    let mask=(staged_seen.len-1) as u64;
    let h=k*0x9e3779b97f4a7c15;
    var s=((h^(h>>32)) & mask) as i64;
    loop {
        let cur=staged_seen[s];
        if cur==k { return false; }
        if cur==0 {
            staged_seen[s]=k;
            staged_seen_count+=1;
            return true;
        }
        s=(s+1) & (mask as i64);
    }
}

fn deinit(s:Snapshot&) {
    if s.sites.len!=0 { site_pool.free_slice(s.sites); }
    if s.body_sites.len!=0 { body_site_pool.free_slice(s.body_sites); }
    s=Snapshot{};
}
fn isRecording()->bool { return recording; }
fn hasStagedFlag()->bool { return staged_flag; }
fn bodyCount()->i64 { return bodies.len; }
fn bodyAt(index:i64)->BodySite { return bodies[index]; }
fn rewindBodies(count:i64) { if recording { bodies.resize(count); } }
fn pushBodySite(site:Site,function:u32,generation:i64) { if recording { bodies.push(BodySite{site,function,generation, ..}); } }
fn begin() { assert(!recording); recording=true; staged_flag=false; suppressed_unit=0; clearStagedSeen(); }
fn beginReplay(previous:const BodySite[:],skip_fn:const u8[:],drop_unit:u32) {
    assert(!recording);
    recording=true;
    staged_flag=false;
    suppressed_unit=drop_unit;
    used=0; pending=[]; bodies=[]; starts=[]; moves=[]; moves_done=0; copies=[]; body_first=[]; body_next=[]; sites=[]; committed_bodies=[]; clearStagedSeen();
    for record in previous {
        if record.copy { continue; }
        if record.site.offset==-1 {
            if drop_unit!=0 && record.site.unit==drop_unit { continue; }
            staged_flag=true;
            let key=((record.site.unit as u64)<<32)|record.site.node;
            if !markStagedSeen(key) { continue; }
            sites.push(record.site);
            committed_bodies.push(record);
            continue;
        }
        if record.function<skip_fn.len && skip_fn[record.function]!=0 { continue; }
        if drop_unit!=0 && record.site.unit==drop_unit { continue; }
        bodies.push(record);
    }
}
fn abortReplay() {
    recording=false; staged_flag=false; suppressed_unit=0;
    used=0; pending=[]; bodies=[]; starts=[]; moves=[]; moves_done=0; copies=[]; body_first=[]; body_next=[]; sites=[]; committed_bodies=[]; clearStagedSeen();
}
fn mark()->i64 { return used; }
fn rewind(first:i64) { if recording { used=first; } }
fn operand(unit:u32,node:u32,offset:i64) {
    if !recording || (suppressed_unit!=0 && unit==suppressed_unit) { return; }
    let site=Site{unit,node,offset};
    if used==pending.len { pending.push(site); }
    else { pending[used]=site; }
    used++;
}
// A body can use the rounded bounds of an F32 literal in addition to
// emitting its exact bits. This negative offset survives body moves and
// replay, like other non-byte dependencies.
let f32_range_offset: i64 = -3;
// Records a body-scoped unpatchable constant operand (e.g. inside a SIMD
// v128.const or shape constant) using sentinel offset -2 so `relocate` rejects
// in-place patching and falls through to `replayEdits` without poisoning the
// whole unit as a `#run` stagedRead (-1).
fn unpatchableOperand(unit:u32,node:u32) {
    if !recording || (suppressed_unit!=0 && unit==suppressed_unit) { return; }
    let site=Site{unit,node,-2};
    if used==pending.len { pending.push(site); }
    else { pending[used]=site; }
    used++;
}
fn stagedRead(unit:u32,node:u32) {
    if recording {
        staged_flag=true;
        let key=((unit as u64)<<32)|node;
        if !markStagedSeen(key) { return; }
        sites.push(Site{unit,node,-1});
        committed_bodies.push(BodySite{Site{unit,node,-1},0,0, ..});
    }
}
fn insert(first:i64,at:i64,length:i64) {
    if !recording { return; }
    for i in first..used {
        if pending[i].offset>=at { pending[i].offset+=length; }
    }
}
fn compactedOffset(offset: i64, ends: const i64[:], removed: const i64[:]) -> i64 {
    var low: i64 = 0;
    var high = ends.len;
    while low < high {
        let mid = low + (high - low) / 2;
        if ends[mid] <= offset { low = mid + 1; }
        else { high = mid; }
    }
    if low == 0 { return offset; }
    return offset - removed[low - 1];
}
fn compactPending(first: i64, ends: const i64[:], removed: const i64[:]) {
    if !recording { return; }
    for i in first..used {
        pending[i].offset = compactedOffset(pending[i].offset, ends, removed);
    }
}
fn finishBody(first:i64,adjust:i64,index:u32,generation:i64) {
    if !recording { return; }
    for site in pending[first..used] {
        var off=site.offset;
        if off>=0 { off+=adjust; }
        bodies.push(BodySite{Site{site.unit,site.node,off},index,generation, ..});
    }
    rewind(first);
}
fn beginCode() {
    if !recording { return; }
    for record in bodies {
        while body_first.len<=record.function { body_first.push(0); }
        body_next.push(body_first[record.function]);
        body_first[record.function]=body_next.len;
    }
}
fn copyCount()->i64 { return copies.len; }
fn dropCopies(count:i64) { copies.resize(count); }
fn copyOperand(function:u32,offset:i64,position:i64) {
    if !recording || function>=body_first.len { return; }
    var at=body_first[function];
    while at!=0 {
        if bodies[at-1].site.offset==offset {
            copies.push(Copy{function,offset,position});
            return;
        }
        at=body_next[at-1];
    }
}
fn placeCopies(first:i64,position:i64) {
    for i in first..copies.len { copies[i].position+=position; }
}
fn moveOperands(move:Move) { if recording { moves.push(move); } }
fn linkBody(generation:i64,position:i64) {
    if !recording { return; }
    starts.push(BodyStart{generation,position,moves_done});
    moves_done=moves.len;
}
fn movedOffset(function:u32,offset:i64)->i64 {
    var low=starts[function].moves;
    let first=low;
    var high=if function+1<starts.len { starts[function+1].moves } else { moves.len };
    while low<high {
        let mid=low+(high-low)/2;
        if moves[mid].from<=offset { low=mid+1; }
        else { high=mid; }
    }
    return if low==first { offset } else { offset+moves[low-1].shift };
}
fn finishCode(base:i64) {
    if !recording { return; }
    for record in bodies {
        let body=starts[record.function];
        // Inference can emit a provisional body before the final one.
        if body.generation!=record.generation { continue; }
        let site=record.site;
        var off=site.offset;
        if off>=0 { off=base+body.position+movedOffset(record.function,off); }
        sites.push(Site{site.unit,site.node,off});
        committed_bodies.push(record);
    }
    for copy in copies {
        var at=body_first[copy.function];
        while at!=0 {
            let record=bodies[at-1];
            at=body_next[at-1];
            if record.site.offset!=copy.offset || starts[copy.function].generation!=record.generation { continue; }
            sites.push(Site{record.site.unit,record.site.node,base+copy.position});
            committed_bodies.push(BodySite{record.site,record.function,record.generation,true});
        }
    }
}
fn finish()->Snapshot {
    assert(recording);
    recording=false;
    var snapshot=Snapshot{has_staged:staged_flag,..};
    if sites.len!=0 {
        let owned=site_pool.alloc_slice(sites.len);
        owned.move_from(sites[..]);
        snapshot.sites=owned;
    }
    if committed_bodies.len!=0 {
        let owned_b=body_site_pool.alloc_slice(committed_bodies.len);
        owned_b.move_from(committed_bodies[..]);
        snapshot.body_sites=owned_b;
    }
    staged_flag=false; suppressed_unit=0; used=0; pending=[]; bodies=[]; starts=[]; moves=[]; moves_done=0; copies=[]; body_first=[]; body_next=[]; sites=[]; committed_bodies=[]; clearStagedSeen();
    return snapshot;
}
