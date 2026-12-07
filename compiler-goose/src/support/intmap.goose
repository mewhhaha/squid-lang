// A u32 -> u32 dictionary in a caller-owned append-only word arena.
// Assignment shares the backing words. Use clone for independent mutations.
namespace squid_support_intmap;
import support.goosehash;
import std;

struct Map {
    base: i64 = 0,
    capacity: u32 = 0,
    size: u32 = 0,
}

// The first capacity words hold keys. Slot zero is reserved for key zero.
// Its key word is a presence flag. The second capacity words hold values.
inline fn used<P>(pool: const P&, map: Map, slot: u32) -> bool {
    assert(slot < map.capacity);
    return pool[map.base + slot] != 0;
}
inline fn keyAt<P>(pool: const P&, map: Map, slot: u32) -> u32 {
    assert(slot < map.capacity);
    if slot == 0 { return 0; }
    return pool[map.base + slot];
}
inline fn valueAt<P>(pool: const P&, map: Map, slot: u32) -> u32 {
    assert(slot < map.capacity);
    return pool[map.base + map.capacity + slot];
}

// Return the existing slot or the first available slot on the same probe path.
inline fn locate(keys: const u32[:], key: u32) -> u32, bool {
    if key == 0 { return 0, keys[0] != 0; }
    let mask = (keys.len - 1) as u32;
    var slot = (squid_support_goosehash::hashU32(key) as! u32) & mask;
    var step: u32 = 1;
    loop {
        if slot != 0 {
            let resident = keys[slot];
            if resident == key { return slot, true; }
            if resident == 0 { return slot, false; }
        }
        slot = (slot + step) & mask;
        step++;
    }
}

inline fn get<P>(pool: const P&, map: Map, key: u32) -> u32, bool {
    if map.size == 0 { return 0, false; }
    let slot, found = locate(pool[map.base..map.base + map.capacity], key);
    if found { return valueAt(pool, map, slot), true; }
    return 0, false;
}

let emptyWords: u32[256] = [0; 256];

fn grow<P>(pool: P&, old: Map) -> Map {
    assert(old.capacity < (1 as u32 << 31));
    let capacity: u32 = if old.capacity == 0 { 8 } else { old.capacity * 2 };
    let base = pool.len;
    let words = 2 * (capacity as i64);
    assert(base <= 0x7fffffffffffffff - words);
    // Append is borrow-preserving. The initial run and final length are
    // powers of two, so each self-append can double the initialized run.
    pool.append(emptyWords[..min(words, emptyWords.len)]);
    while pool.len - base < words {
        pool.append(pool[base..pool.len]);
    }

    let keys = pool[base..base + capacity];
    for i in old.capacity as i64 {
        let marker = pool[old.base + i];
        if marker != 0 {
            let key: u32 = if i == 0 { 0 } else { marker };
            let slot, _ = locate(keys, key);
            keys[slot] = marker;
            pool[base + capacity + slot] = pool[old.base + old.capacity + i];
        }
    }
    return Map {base, capacity, old.size};
}

fn put<P>(pool: P&, map: Map&, key: u32, value: u32) {
    if map.capacity == 0 { map = grow(pool, map); }
    var slot, found = locate(pool[map.base..map.base + map.capacity], key);
    if !found {
        if map.size as u64 == (map.capacity as u64 * 13) / 16 {
            map = grow(pool, map);
            let fresh, _ = locate(pool[map.base..map.base + map.capacity], key);
            slot = fresh;
        }
        pool[map.base + slot] = if key == 0 { 1 } else { key };
        map.size++;
    }
    pool[map.base + map.capacity + slot] = value;
}

fn clone<P>(pool: P&, map: Map) -> Map {
    if map.size == 0 { return Map {}; }
    let base = pool.len;
    let words = 2 * (map.capacity as i64);
    assert(base <= 0x7fffffffffffffff - words);
    pool.append(pool[map.base..map.base + words]);
    return Map {base, map.capacity, map.size};
}
