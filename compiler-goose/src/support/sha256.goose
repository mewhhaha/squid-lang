// Streaming SHA-256 for the memory-profile/live-instance fingerprint.
namespace squid_support_sha256;
let initial:u32[8]=[0x6a09e667,0xbb67ae85,0x3c6ef372,0xa54ff53a,0x510e527f,0x9b05688c,0x1f83d9ab,0x5be0cd19];
let constants:u32[64]=[
0x428a2f98,0x71374491,0xb5c0fbcf,0xe9b5dba5,0x3956c25b,0x59f111f1,0x923f82a4,0xab1c5ed5,
0xd807aa98,0x12835b01,0x243185be,0x550c7dc3,0x72be5d74,0x80deb1fe,0x9bdc06a7,0xc19bf174,
0xe49b69c1,0xefbe4786,0x0fc19dc6,0x240ca1cc,0x2de92c6f,0x4a7484aa,0x5cb0a9dc,0x76f988da,
0x983e5152,0xa831c66d,0xb00327c8,0xbf597fc7,0xc6e00bf3,0xd5a79147,0x06ca6351,0x14292967,
0x27b70a85,0x2e1b2138,0x4d2c6dfc,0x53380d13,0x650a7354,0x766a0abb,0x81c2c92e,0x92722c85,
0xa2bfe8a1,0xa81a664b,0xc24b8b70,0xc76c51a3,0xd192e819,0xd6990624,0xf40e3585,0x106aa070,
0x19a4c116,0x1e376c08,0x2748774c,0x34b0bcb5,0x391c0cb3,0x4ed8aa4a,0x5b9cca4f,0x682e6ff3,
0x748f82ee,0x78a5636f,0x84c87814,0x8cc70208,0x90befffa,0xa4506ceb,0xbef9a3f7,0xc67178f2];
struct State {words:u32[8]=initial,block_:u8[64]=[0;64],used:i64=0,bytes:u64=0}
fn init()->State {return State{..};}
inline fn rotate(value:u32,bits:u32)->u32 {return rotr(value,bits);}

inline fn bigWord(data: const u8[:], at: i64) -> u32 {
    return (data[at] as u32 << 24) | (data[at+1] as u32 << 16) |
        (data[at+2] as u32 << 8) | data[at+3];
}
inline fn extendWord(old: u32, x: u32, middle: u32, y: u32) -> u32 {
    return old + (rotr(x,7) ^ rotr(x,18) ^ (x >> 3)) +
        middle + (rotr(y,17) ^ rotr(y,19) ^ (y >> 10));
}
// Only d and h change. At the next call their new roles are e and a.
inline fn roundStep(a:u32, b:u32, c:u32, d:u32&, e:u32, f:u32, g:u32, h:u32&, kw:u32) {
    let first = h + kw + (rotr(e,6) ^ rotr(e,11) ^ rotr(e,25)) + (g ^ (e & (f ^ g)));
    d += first;
    h = first + (rotr(a,2) ^ rotr(a,13) ^ rotr(a,22)) + ((a & b) | (c & (a ^ b)));
}
fn compressAt(receiver:State&,data:const u8[:],offset:i64) {
    let blockBytes = data[offset..offset+64];
    var a = receiver.words[0];
    var b = receiver.words[1];
    var c = receiver.words[2];
    var d = receiver.words[3];
    var e = receiver.words[4];
    var f = receiver.words[5];
    var g = receiver.words[6];
    var h = receiver.words[7];
    var w0 = bigWord(blockBytes, 0);
    roundStep(a, b, c, d, e, f, g, h, constants[0] + w0);
    var w1 = bigWord(blockBytes, 4);
    roundStep(h, a, b, c, d, e, f, g, constants[1] + w1);
    var w2 = bigWord(blockBytes, 8);
    roundStep(g, h, a, b, c, d, e, f, constants[2] + w2);
    var w3 = bigWord(blockBytes, 12);
    roundStep(f, g, h, a, b, c, d, e, constants[3] + w3);
    var w4 = bigWord(blockBytes, 16);
    roundStep(e, f, g, h, a, b, c, d, constants[4] + w4);
    var w5 = bigWord(blockBytes, 20);
    roundStep(d, e, f, g, h, a, b, c, constants[5] + w5);
    var w6 = bigWord(blockBytes, 24);
    roundStep(c, d, e, f, g, h, a, b, constants[6] + w6);
    var w7 = bigWord(blockBytes, 28);
    roundStep(b, c, d, e, f, g, h, a, constants[7] + w7);
    var w8 = bigWord(blockBytes, 32);
    roundStep(a, b, c, d, e, f, g, h, constants[8] + w8);
    var w9 = bigWord(blockBytes, 36);
    roundStep(h, a, b, c, d, e, f, g, constants[9] + w9);
    var w10 = bigWord(blockBytes, 40);
    roundStep(g, h, a, b, c, d, e, f, constants[10] + w10);
    var w11 = bigWord(blockBytes, 44);
    roundStep(f, g, h, a, b, c, d, e, constants[11] + w11);
    var w12 = bigWord(blockBytes, 48);
    roundStep(e, f, g, h, a, b, c, d, constants[12] + w12);
    var w13 = bigWord(blockBytes, 52);
    roundStep(d, e, f, g, h, a, b, c, constants[13] + w13);
    var w14 = bigWord(blockBytes, 56);
    roundStep(c, d, e, f, g, h, a, b, constants[14] + w14);
    var w15 = bigWord(blockBytes, 60);
    roundStep(b, c, d, e, f, g, h, a, constants[15] + w15);
    var base: i64 = 16;
    while base < 64 {
        w0 = extendWord(w0, w1, w9, w14);
        roundStep(a, b, c, d, e, f, g, h, constants[base+0] + w0);
        w1 = extendWord(w1, w2, w10, w15);
        roundStep(h, a, b, c, d, e, f, g, constants[base+1] + w1);
        w2 = extendWord(w2, w3, w11, w0);
        roundStep(g, h, a, b, c, d, e, f, constants[base+2] + w2);
        w3 = extendWord(w3, w4, w12, w1);
        roundStep(f, g, h, a, b, c, d, e, constants[base+3] + w3);
        w4 = extendWord(w4, w5, w13, w2);
        roundStep(e, f, g, h, a, b, c, d, constants[base+4] + w4);
        w5 = extendWord(w5, w6, w14, w3);
        roundStep(d, e, f, g, h, a, b, c, constants[base+5] + w5);
        w6 = extendWord(w6, w7, w15, w4);
        roundStep(c, d, e, f, g, h, a, b, constants[base+6] + w6);
        w7 = extendWord(w7, w8, w0, w5);
        roundStep(b, c, d, e, f, g, h, a, constants[base+7] + w7);
        w8 = extendWord(w8, w9, w1, w6);
        roundStep(a, b, c, d, e, f, g, h, constants[base+8] + w8);
        w9 = extendWord(w9, w10, w2, w7);
        roundStep(h, a, b, c, d, e, f, g, constants[base+9] + w9);
        w10 = extendWord(w10, w11, w3, w8);
        roundStep(g, h, a, b, c, d, e, f, constants[base+10] + w10);
        w11 = extendWord(w11, w12, w4, w9);
        roundStep(f, g, h, a, b, c, d, e, constants[base+11] + w11);
        w12 = extendWord(w12, w13, w5, w10);
        roundStep(e, f, g, h, a, b, c, d, constants[base+12] + w12);
        w13 = extendWord(w13, w14, w6, w11);
        roundStep(d, e, f, g, h, a, b, c, constants[base+13] + w13);
        w14 = extendWord(w14, w15, w7, w12);
        roundStep(c, d, e, f, g, h, a, b, constants[base+14] + w14);
        w15 = extendWord(w15, w0, w8, w13);
        roundStep(b, c, d, e, f, g, h, a, constants[base+15] + w15);
        base += 16;
    }
    receiver.words[0] += a;
    receiver.words[1] += b;
    receiver.words[2] += c;
    receiver.words[3] += d;
    receiver.words[4] += e;
    receiver.words[5] += f;
    receiver.words[6] += g;
    receiver.words[7] += h;
}
fn compress(receiver:State&) { compressAt(receiver, receiver.block_[..], 0); }
fn update(receiver:State&,bytes:const u8[:]) {
    receiver.bytes+=bytes.len as u64;
    var at:i64=0;
    if receiver.used!=0 {
        let take=min(64-receiver.used,bytes.len);
        receiver.block_[receiver.used..receiver.used+take].move_from(bytes[..take]);
        receiver.used+=take;
        at+=take;
        if receiver.used==64 {receiver.compress();receiver.used=0;}
    }
    while at+64<=bytes.len {
        compressAt(receiver,bytes,at);
        at+=64;
    }
    if at<bytes.len {
        let rem=bytes.len-at;
        receiver.block_[..rem].move_from(bytes[at..]);
        receiver.used=rem;
    }
}
fn final(source:State)->u8[32] {
    var receiver = source;
    let bits = receiver.bytes * 8;
    var at = receiver.used;
    receiver.block_[at] = 0x80;
    at++;
    if at > 56 {
        receiver.block_[at..].fill(0);
        receiver.compress();
        at = 0;
    }
    receiver.block_[at..56].fill(0);
    for i in 8 { receiver.block_[63-i] = (bits >> (i*8)) as! u8; }
    receiver.compress();
    var result: u8[32] = [0;32];
    for word, i in receiver.words {
        result[i*4] = (word >> 24) as! u8;
        result[i*4+1] = (word >> 16) as! u8;
        result[i*4+2] = (word >> 8) as! u8;
        result[i*4+3] = word as! u8;
    }
    return result;
}
