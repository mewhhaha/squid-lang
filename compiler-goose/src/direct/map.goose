// Fixed-width keys in a grow-only table. An insertion preserves all borrowed
// arena views. Zero has its own entry so every ordinary key slot has a sentinel.
namespace squid_direct_map;
import support.goosehash;
import std;
// Every displaced key sets its signature in its home cell until clear or rebuild.
struct Cell {key:u64=0,value:u32=0,displaced:u32=0}
struct U64Map {
    count:u32=0, zero_present:bool=false, zero_value:u32=0,
    slots:Cell[>..]=[],
}
inline fn mixed(key:u64)->u64 {
    // Multiplication permutes the full key. Its upper word and a shifted
    // copy spread aligned keys into the low bucket bits. Keeping the upper
    // word makes the addition into the low word reversible.
    let product=key*squid_support_goosehash::mult_b;
    let upper=(product>>32) as u32;
    let low=(product as! u32)+upper+(upper>>19);
    return ((upper as u64)<<32)|low;
}
inline fn signature(h:u64)->u32 {return (1 as u32)<<((h>>32)&31);}
inline fn vacant(slots:const Cell[:],home:i64,key:u64)->i64 {
    let mask=slots.len-1;var at=home;
    loop {
        let resident=slots[at].key;
        if resident==key || resident==0 {return at;}
        at=(at+1)&mask;
    }
}
inline fn lookup(slots:const Cell[:],key:u64)->u32,bool {
    let h=mixed(key);
    let mask=slots.len-1;
    var at=(h & (mask as u64)) as i64;
    let first .= slots[at];
    if first.key==key {return first.value,true;}
    if (first.displaced & signature(h))==0 {return 0,false;}
    loop {
        at=(at+1)&mask;
        let cell .= slots[at];
        if cell.key==key {return cell.value,true;}
        if cell.key==0 {return 0,false;}
    }
}
inline fn get(map:const U64Map&,key:u64)->u32,bool {
    if key==0 {return map.zero_value,map.zero_present;}
    if map.slots.len==0 {return 0,false;}
    return lookup(map.slots[..],key);
}
inline fn contains(map:const U64Map&,key:u64)->bool {
    let _,present=get(map,key);
    return present;
}
fn clear(map:U64Map&) {
    if map.count==0 {return;}
    for &cell in map.slots[..] {cell=Cell{..};}
    map.zero_present=false;map.zero_value=0;map.count=0;
}
let empty_cells:Cell[1024]=[Cell{..};1024];
fn reserve(map:U64Map&,expected:i64) {
    if map.slots.len!=0 || expected<=0 {return;}
    var cap:i64=16;
    let target=expected+expected/2;
    while cap<target {cap=cap*2;}
    var remaining=cap;
    while remaining>0 {
        let n=min(remaining,empty_cells.len);
        map.slots.append(empty_cells[..n]);
        remaining-=n;
    }
}
fn grow(map:U64Map&) {
    let old=map.slots.len;
    if old==0 {map.slots.append(empty_cells[..16]);return;}
    // Traverse old clusters from an empty predecessor. Under doubling,
    // a key keeps its home or moves into the appended upper half.
    var remaining=old;
    while remaining>0 {
        let n=min(remaining,empty_cells.len);
        map.slots.append(empty_cells[..n]);
        remaining-=n;
    }
    // Old signatures are conservative after doubling. They can direct a
    // negative lookup to an extra key comparison, never hide an entry.
    let slots=map.slots[..];
    let omask=old-1;
    let nmask=(slots.len-1) as u64;
    var empty:i64=0;while slots[empty].key!=0 {empty++;}
    for step in 1..old {
        let at=(empty+step)&omask;
        let cell=slots[at];
        if cell.key!=0 {
            let h=mixed(cell.key);let home=(h&nmask) as i64;
            if home==at {continue;}
            slots[at].key=0;
            let to=vacant(slots,home,cell.key);
            slots[to].key=cell.key;slots[to].value=cell.value;
            if to!=home {slots[home].displaced|=signature(h);}
        }
    }
}
fn put(map:U64Map&,key:u64,value:u32)->bool {
    if key==0 {
        let fresh=!map.zero_present;map.zero_present=true;map.zero_value=value;
        if fresh {map.count++;}
        return fresh;
    }
    if map.slots.len==0 {grow(map);}
    var slots=map.slots[..];
    let h=mixed(key);var home=(h&((slots.len-1) as u64)) as i64;
    var at=vacant(slots,home,key);
    let existing .= slots[at];
    if existing.key!=0 {existing.value=value;return false;}
    if map.count as i64>=slots.len-slots.len/4 {
        grow(map);slots=map.slots[..];home=(h&((slots.len-1) as u64)) as i64;at=vacant(slots,home,key);
    }
    if at!=home {slots[home].displaced|=signature(h);}
    let dst .= slots[at];
    dst.key=key;dst.value=value;map.count++;return true;
}
