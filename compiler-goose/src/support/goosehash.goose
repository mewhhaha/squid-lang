// GooseHash64 v2 and experimental GooseHash256 v1. All multibyte streams use little-endian byte order.
// The 256-bit permutation has no independent cryptanalysis. See DESIGN.md.
// Rotation distances, IVs and multipliers are reproduced by derive_constants.py.
namespace squid_support_goosehash;
import support.bytes;
import std;
let mult_a: u64 = 0xca8c8a24b1650dc9;
let mult_b: u64 = 0x3ca663b437bd9141;
let mult_c: u64 = 0x379f2b0d12c81aeb;
let mult_d: u64 = 0x4e2733d0405962b3;
let length_salt: u64 = 0x13855b42d9ab645d;
let lane_a: u64 = 0xcf838ab264988ed9;
let lane_b: u64 = 0x7cf5a7987271fdd5;
let lane_c: u64 = 0xc61475cc176f1801;
let lane_d: u64 = 0x156d71c5eb5a5691;
let iv: u64[12] = [
    0xc66f72c7f8056cb2, 0xce3bae2ce4a679ae, 0xbb24ee53cd066a28, 0xdc65908ea623c12b,
    0x844ea5b68f426dc1, 0x9b217c4df33b7b51, 0x840168ccc0e72aa7, 0x414982e66d9d8bf1,
    0xc8e76369b854cc2a, 0x965eb16d78622d14, 0x6e0134ce030ea7a0, 0xbd6238b11cce5201
];
let injection: u64[16] = [
    0x5fd23e1304c071f1, 0x87e5b4ed76b4ef4d, 0x2333d4f2d3f31a48, 0x7cd9e5f5825d00e6,
    0x8d2f9a4821d0537a, 0x270e89af1069a722, 0x2ed641df7ec062b9, 0xc3439af2a634462a,
    0x56d394249aedaf63, 0xf95538e486cf27a9, 0x3c00ba6b57e2951d, 0x6dade480dbb830ab,
    0xf6c134d477ff5a8a, 0x1dc359231dff6a6d, 0x785937b983044cc7, 0x2c83768efa6efecc
];
let fold1: u64 = 30;
let fold_mid: u64 = 28;
let fold2: u64 = 30;
let fold3: u64 = 28;
let spin_a: u64 = 36;
let spin_b: u64 = 15;
let spin_c: u64 = 21;
let spin_d: u64 = 27;
let cross: u64 = 41;
let r0: u64 = 37;
let r1: u64 = 23;
let r2: u64 = 13;
let r3: u64 = 27;

inline fn rot(x: u64, n: u64) -> u64 { rotl(x,n) }
inline fn loadWord(data: const u8[:], at: i64) -> u64 {
    let b = data[at..at+8];
    return b[0] as u64 |
        (b[1] as u64 << 8) |
        (b[2] as u64 << 16) |
        (b[3] as u64 << 24) |
        (b[4] as u64 << 32) |
        (b[5] as u64 << 40) |
        (b[6] as u64 << 48) |
        (b[7] as u64 << 56);
}
fn scramble(var x: u64) -> u64 {
    x = (x ^ (x >> fold1)) * mult_a;
    x = (x ^ (x >> fold2)) * mult_b;
    x = (x ^ (x >> fold_mid)) * mult_c;
    return x ^ (x >> fold3);
}

struct State64 {
    lanes: u64[4],
    seed: u64,
    length: u64,
    pending: u8[32],
}
fn initial(seed: u64) -> u64[4] {
    return [seed + lane_a, seed + lane_b, seed + lane_c, seed + lane_d];
}
fn init64(seed: u64) -> State64 { State64 {initial(seed), seed, 0, [0;32]} }
// Each word feeds two different lanes, once through multiplication and
// once after its neighbor's rotate. A second word in the same lane cannot
// simply XOR away both contributions made by the first word.
inline fn stripe64(lanes: u64[4]&, a: u64, b: u64, c: u64, d: u64) {
    lanes[0] = rot((lanes[0] ^ a) * mult_a, spin_a) + b;
    lanes[1] = rot((lanes[1] ^ b) * mult_b, spin_b) + c;
    lanes[2] = rot((lanes[2] ^ c) * mult_c, spin_c) + d;
    lanes[3] = rot((lanes[3] ^ d) * mult_d, spin_d) + a;
}
fn blocks64(lanes: u64[4]&, bytes: const u8[:]) {
    var accum = lanes;
    var rest = bytes;
    while rest.len >= 32 {
        let stripe = rest[..32];
        stripe64(accum,loadWord(stripe,0),loadWord(stripe,8),
            loadWord(stripe,16),loadWord(stripe,24));
        rest = rest[32..];
    }
    lanes = accum;
}
fn combine(s: u64[4]) -> u64 {
    return (s[0] + rot(s[1] * mult_c, spin_d)) ^ rot(s[2] + s[3] * mult_d, cross);
}
inline fn tailPair(frame: u64, a: u64, z: u64) -> u64 {
    let x = a + frame;
    let y = z ^ rot(frame, cross);
    return (x ^ (x >> fold1)) * mult_d + rot(scramble(y), spin_b);
}
inline fn tailFour(frame: u64, a: u64, b: u64, c: u64, d: u64) -> u64 {
    let other = (frame + lane_c) * mult_d;
    return tailPair(frame,a,b) ^ rot(tailPair(other,c,d),spin_a);
}
inline fn tail(frame: u64, bytes: const u8[:]) -> u64 {
    let n = bytes.len;
    if n == 0 { return 0; }
    if n < 4 {
        var x = bytes[0] as u64;
        if n >= 2 { x |= bytes[1] as u64 << 8; }
        if n == 3 { x |= bytes[2] as u64 << 16; }
        return x;
    }
    if n < 8 {
        let first = squid_bytes::get_u32(bytes,0) as u64;
        if n == 4 { return first; }
        return first | (squid_bytes::get_u32(bytes,n-4) as u64 << 32);
    }
    let a = loadWord(bytes,0);
    if n == 8 { return a; }
    if n <= 16 { return tailPair(frame,a,loadWord(bytes,n-8)); }
    return tailFour(frame,a,loadWord(bytes,8),loadWord(bytes,n-16),
        loadWord(bytes,n-8));
}
inline fn finish64(seed: u64, prefix: u64, suffix: u64) -> u64 {
    return scramble(prefix + suffix) ^ rot((seed ^ lane_a) * mult_c,spin_d);
}
fn hashU32(key: u32) -> u64 { finish64(0, 4 * length_salt, key as u64) }
fn hashU64(key: u64) -> u64 { finish64(0, 8 * length_salt, key) }
fn hash64(seed: u64, bytes: const u8[:]) -> u64 {
    let n = bytes.len;
    let frame = seed ^ (n as u64 * length_salt);
    if n < 32 { return finish64(seed,frame,tail(frame,bytes)); }
    var lanes = initial(seed);
    blocks64(lanes,bytes);
    let at = n - n % 32;
    return finish64(seed,frame ^ combine(lanes),tail(frame,bytes[at..]));
}
fn hashWords(values: const u64[:]) -> u64 {
    var rest = values;
    let frame = values.len as u64 * 8 * length_salt;
    var prefix = frame;
    if rest.len >= 4 {
        var lanes = initial(0);
        while rest.len >= 4 {
            stripe64(lanes,rest[0],rest[1],rest[2],rest[3]);
            rest = rest[4..];
        }
        prefix ^= combine(lanes);
    }
    var suffix: u64 = 0;
    if rest.len == 1 { suffix = rest[0]; }
    if rest.len == 2 { suffix = tailPair(frame,rest[0],rest[1]); }
    if rest.len == 3 { suffix = tailFour(frame,rest[0],rest[1],rest[1],rest[2]); }
    return finish64(0,prefix,suffix);
}
fn update(state: State64&, bytes: const u8[:]) {
    let used = (state.length & 31) as i64;
    assert(bytes.len as u64 <= ~state.length);
    state.length += bytes.len as u64;
    var at: i64 = 0;
    if used != 0 {
        let take = min(32-used,bytes.len);
        if take != 0 { state.pending[used..used+take].move_from(bytes[..take]); }
        if used+take < 32 { return; }
        blocks64(state.lanes,state.pending);
        // Keep equality and generated structural/JSON hooks independent of chunking.
        state.pending = [0;32];
        at = take;
    }
    if bytes.len-at >= 32 {
        blocks64(state.lanes,bytes[at..]); at += (bytes.len-at) / 32 * 32;
    }
    let left = bytes.len-at;
    if left != 0 { state.pending[..left].move_from(bytes[at..]); }
}
fn final(state: State64) -> u64 {
    let frame = state.seed ^ (state.length * length_salt);
    var prefix = frame;
    if state.length >= 32 { prefix ^= combine(state.lanes); }
    return finish64(state.seed,prefix,tail(frame,state.pending[..(state.length & 31) as i64]));
}
fn value(s: State64&, x: u8) { let b = [x]; update(s,b); }
fn value(s: State64&, x: bool) { if x { value(s,1 as u8); } else { value(s,0 as u8); } }
fn value(s: State64&, x: u16) { let b = [x as! u8,(x >> 8) as! u8]; update(s,b); }
fn value(s: State64&, x: u32) { var b: u8[4] = [0;4]; squid_bytes::put_u32(b,0,x); update(s,b); }
fn value(s: State64&, x: u64) { var b: u8[8] = [0;8]; squid_bytes::put_u64(b,0,x); update(s,b); }

// The first four words are the rate. Pending bytes are XORed into their final lane as
// they arrive. No separate partial-block buffer or digest tree is required.
let half: i64 = 6;
let rate: i64 = 32;
struct State256 { words: u64[12], length: u64 }

fn permute(words: u64[12]&) {
    var x = words;
    for round in 8 {
        x[0] += injection[2*round];
        x[2*half-1] ^= injection[2*round+1];
        for i in half {
            x[i] += x[half+i]; x[half+i] = rot(x[half+i] ^ x[i],r0);
        }
        for i in half {
            let j = (i+1) % half;
            x[half+i] += x[j]; x[j] = rot(x[j] ^ x[half+i],r1);
        }
        for i in half {
            let j = half + (i+3) % half;
            x[i] += x[j]; x[j] = rot(x[j] ^ x[i],r2);
        }
        for i in half {
            let j = (i+half-1) % half;
            x[half+i] += x[j]; x[j] = rot(x[j] ^ x[half+i],r3);
        }
    }
    words = x;
}
fn start(domain: u64) -> State256 {
    var s = default<State256>();
    for i in 2*half { s.words[i] = iv[i]; }
    s.words[2*half-1] ^= domain;
    return s;
}
fn init256() -> State256 { start(0) }
fn startKey(domain: u64, key: u8[32]) -> State256 {
    var s = start(domain);
    for i in 4 { s.words[i] ^= loadWord(key,i*8); }
    permute(s.words);
    return s;
}
fn initKeyed256(key: u8[32]) -> State256 { startKey(1,key) }

// XOR an incomplete run at its rate offset. No byte outside the slice is read.
fn fragment(s: State256&, var at: i64, data: const u8[:]) {
    var i: i64 = 0;
    while i < data.len && (at & 7) != 0 {
        s.words[at >> 3] ^= data[i] as u64 << ((at & 7)*8);
        at++; i++;
    }
    while data.len-i >= 8 {
        s.words[at >> 3] ^= loadWord(data,i);
        at += 8; i += 8;
    }
    while i < data.len {
        s.words[at >> 3] ^= data[i] as u64 << ((at & 7)*8);
        at++; i++;
    }
}
fn absorb(s: State256&, used: i64, data: const u8[:]) {
    var at: i64 = 0;
    if used != 0 {
        let n = min(rate-used,data.len);
        fragment(s,used,data[..n]);
        if used+n < rate { return; }
        permute(s.words); at = n;
    }
    var rest = data[at..];
    while rest.len >= rate {
        let stripe = rest[..rate];
        for i in rate/8 { s.words[i] ^= loadWord(stripe,i*8); }
        permute(s.words);
        rest = rest[rate..];
    }
    if rest.len != 0 { fragment(s,0,rest); }
}
fn update(s: State256&, data: const u8[:]) {
    let used = (s.length % (rate as u64)) as i64;
    assert(data.len as u64 <= ~s.length);
    absorb(s,used,data);
    s.length += data.len as u64;
}
fn finalBytes(var s: State256, out: u8[:]) {
    if out.len == 0 { return; }
    var length_bytes: u8[8] = [0;8];
    squid_bytes::put_u64(length_bytes,0,s.length);
    let used = (s.length % (rate as u64)) as i64;
    absorb(s,used,length_bytes);
    let at = (used+8) % rate;
    s.words[at >> 3] ^= (1 as u64) << ((at & 7)*8);
    s.words[rate/8-1] ^= (1 as u64) << 63;
    var written: i64 = 0;
    while written < out.len {
        permute(s.words);
        let take = min(rate,out.len-written);
        var i: i64 = 0;
        while take-i >= 8 {
            squid_bytes::put_u64(out,written+i,s.words[i >> 3]); i += 8;
        }
        while i < take {
            out[written+i] = (s.words[i >> 3] >> ((i & 7)*8)) as! u8; i++;
        }
        written += take;
    }
}
fn final(s: State256) -> u8[32] {
    var result: u8[32] = [0;32]; finalBytes(s,result); return result;
}
fn hash256(bytes: const u8[:]) -> u8[32] {
    var s = init256(); update(s,bytes); return final(s);
}
fn initDerived256(context: const u8[:]) -> State256 {
    var s = start(2); update(s,context); return startKey(3,final(s));
}
