// Per-unit proven-in-bounds Core node table populated by `squid_index_proofs::check`
// and queried by the direct Wasm backend to elide redundant runtime bounds checks.
namespace squid_direct_proven;

var unit_offsets: i64[>..<] = [];
var unit_lengths: u32[>..<] = [];
var bits: u8[>..<] = [];

fn reset() {
    unit_offsets.resize(0, 0);
    unit_lengths.resize(0, 0);
    bits.resize(0, 0);
}

fn beginUnit(unit: u32, node_count: u32) {
    if unit == 0 { return; }
    let idx = (unit - 1) as i64;
    if idx >= unit_offsets.len {
        let old = unit_offsets.len;
        unit_offsets.resize(idx + 1, -1);
        unit_lengths.resize(idx + 1, 0);
        for i in old..idx + 1 {
            unit_offsets[i] = -1;
            unit_lengths[i] = 0;
        }
    }
    let count = node_count as i64;
    // A unit that begins again keeps its place.
    if unit_offsets[idx] >= 0 && unit_lengths[idx] == node_count {
        for i in unit_offsets[idx]..unit_offsets[idx] + count { bits[i] = 0; }
        return;
    }
    let off = bits.len;
    bits.resize(off + count, 0);
    for i in off..off + count { bits[i] = 0; }
    unit_offsets[idx] = off;
    unit_lengths[idx] = node_count;
}

// A retained site keeps the bits of one node in one word.
fn packSite(node: i64, value: u8) -> u32 {
    assert(node < 0x40000000 && value < 4);
    return (node as u32) << 2 | value;
}

fn unpackSite(site: u32) -> i64, u8 { return site >> 2, (site & 3) as u8; }

fn markProven(unit: u32, node: u32) {
    if unit == 0 { return; }
    let idx = (unit - 1) as i64;
    if idx >= unit_offsets.len { return; }
    let off = unit_offsets[idx];
    if off < 0 || node >= unit_lengths[idx] { return; }
    bits[off + (node as i64)] |= 1;
}

fn isProven(unit: u32, node: u32) -> bool {
    if unit == 0 { return false; }
    let idx = (unit - 1) as i64;
    if idx >= unit_offsets.len { return false; }
    let off = unit_offsets[idx];
    if off < 0 || node >= unit_lengths[idx] { return false; }
    return (bits[off + (node as i64)] & 1) != 0;
}

fn markInvariantProven(unit: u32, node: u32) {
    if unit == 0 { return; }
    let idx = (unit - 1) as i64;
    if idx >= unit_offsets.len { return; }
    let off = unit_offsets[idx];
    if off < 0 || node >= unit_lengths[idx] { return; }
    bits[off + (node as i64)] |= 2;
}

fn isInvariantProven(unit: u32, node: u32) -> bool {
    if unit == 0 { return false; }
    let idx = (unit - 1) as i64;
    if idx >= unit_offsets.len { return false; }
    let off = unit_offsets[idx];
    if off < 0 || node >= unit_lengths[idx] { return false; }
    return (bits[off + (node as i64)] & 2) != 0;
}
