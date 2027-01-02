// Persistent multi-wave parallel post-emit Wasm cleanup driver.
// Forks at most two persistent worker pools (Half 1: given + unused;
// Half 2: remembered1 + sure + cleanSelected + remembered2 + unread) using
// static LPT function sharding so each worker keeps its own decoded-body cache
// warm across passes with zero inter-pass forks. All results are committed on
// the coordinator in exact function-index order so output Wasm is byte-for-byte
// identical regardless of worker count.
namespace squid_direct_cleanup_parallel;
namespace rt = squid_direct_runtime;
namespace wasm = squid_direct_writer;
namespace unused = squid_direct_unused;
namespace given = squid_direct_given;
namespace known_cases = squid_direct_known_cases;
namespace prune = squid_direct_prune;
namespace remembered = squid_direct_remembered;
namespace sure = squid_direct_sure;
namespace unread = squid_direct_unread;
import direct.runtime;
import direct.writer;
import direct.unused;
import direct.given;
import direct.joined;
import direct.known_cases;
import direct.prune;
import direct.remembered;
import direct.sure;
import direct.unread;
import phase_profile;
import support.native;
import std;

let max_cleanup_workers: i64 = 8;
let min_parallel_bytes: i64 = 262144;

// Stage 1 wave kinds (inlineAll + given + unused + known_cases + inlineSelected + cleanSelected).
let W1_INLINE_ALL: u32 = 1;
let W1_GIVEN_SUMMARIZE: u32 = 2;
let W1_GIVEN_FIXPOINT: u32 = 3;
let W1_GIVEN_REWRITE: u32 = 4;
let W1_FIND_PURE: u32 = 5;
let W1_FIND_ANSWERS: u32 = 6;
let W1_UNUSED_ANALYZE_MAIN: u32 = 7;
let W1_UNUSED_REEMIT_MAIN: u32 = 8;
let W1_UNUSED_ANALYZE_WAVE: u32 = 9;
let W1_UNUSED_REEMIT_WAVE: u32 = 10;
let W1_KNOWN_CASES: u32 = 11;
let W1_INLINE_SELECTED: u32 = 12;
let W1_CLEAN_SELECTED: u32 = 13;
let W1_PRUNE_SCAN: u32 = 14;

// Stage 2 wave kinds (remembered1 + sure + cleanSelected + remembered2 + unread).
let W2_FIND_RELEASES: u32 = 20;
let W2_REMEMBERED: u32 = 21;
let W2_SURE: u32 = 22;
let W2_FIND_PURE: u32 = 23;
let W2_CLEAN_SELECTED: u32 = 24;
let W2_UNREAD_ANALYZE: u32 = 25;
let W2_UNREAD_REWRITE: u32 = 26;
let W2_EFFECT_BODIES: u32 = 27;

fn stageWorkers(module: const wasm::Module&) -> i64 {
    if module.functions.len < 64 || squid_native::platform_is_linux() == 0 { return 1; }
    let w = wasm::emitWorkers() as i64;
    if w <= 1 { return 1; }
    var total_bytes: i64 = 0;
    for f in module.functions { total_bytes += f.body.len; }
    if total_bytes < min_parallel_bytes { return 1; }
    return min(w, max_cleanup_workers);
}

// Greedy LPT static sharding: bucket functions by size (large/med/small) and
// assign each function to the lane with the smallest cumulative byte weight.
struct Shards {
    width: i64 = 1,
    owner: u8[>..<] = [],
    starts: i64[>..<] = [],
    funcs: u32[>..<] = []
}

fn buildShards(module: const wasm::Module&, width: i64) -> Shards {
    let count = module.functions.len;
    var s = Shards { width: width, .. };
    s.owner.resize(count, 0);
    var big: u32[>..<] = [];
    var med: u32[>..<] = [];
    var small: u32[>..<] = [];
    for f, idx in module.functions {
        if f.body.len == 0 { continue; }
        if f.body.len >= 4096 { big.push(idx as! u32); }
        else if f.body.len >= 1024 { med.push(idx as! u32); }
        else { small.push(idx as! u32); }
    }
    var weights: i64[16] = [0; 16];
    var counts: i64[16] = [0; 16];
    // Assign large functions first, then medium, then small, always to lightest lane.
    for pass in 0..3 {
        let len = if pass == 0 { big.len } else if pass == 1 { med.len } else { small.len };
        for i in 0..len {
            let idx = if pass == 0 { big[i] } else if pass == 1 { med[i] } else { small[i] };
            var best: i64 = 0;
            for l in 1..width {
                if weights[l] < weights[best] { best = l; }
            }
            s.owner[idx] = best as! u8;
            weights[best] += module.functions[idx].body.len;
            counts[best] += 1;
        }
    }
    s.starts.resize(width + 1, 0);
    for l in 0..width { s.starts[l + 1] = s.starts[l] + counts[l]; }
    s.funcs.resize(s.starts[width], 0);
    var cursors: i64[16] = [0; 16];
    for l in 0..width { cursors[l] = s.starts[l]; }
    for f, idx in module.functions {
        if f.body.len == 0 { continue; }
        let l = s.owner[idx] as i64;
        s.funcs[cursors[l]] = idx as! u32;
        cursors[l] += 1;
    }
    return s;
}

inline fn putSlice(handle: u64, lane: u32, item: u32, flags: u32, data: const u8[:]) -> bool {
    if data.len == 0 {
        let empty: u8[1] = [0];
        return squid_native::cstage_put(handle, lane, item, flags, empty[0], 0);
    }
    return squid_native::cstage_put(handle, lane, item, flags, data[0], data.len as u64);
}

inline fn beginWaveSlice(handle: u64, kind: u32, arg: u32, items: u32, meta: const u8[:]) -> bool {
    if meta.len == 0 {
        let empty: u8[1] = [0];
        return squid_native::cstage_begin_wave(handle, kind, arg, items, empty[0], 0);
    }
    return squid_native::cstage_begin_wave(handle, kind, arg, items, meta[0], meta.len as u64);
}

inline fn readMetaBuf(handle: u64, meta_len: u64, buf: u8[>..<]&) -> bool {
    buf.resize(meta_len as i64, 0);
    if meta_len == 0 { return true; }
    return squid_native::cstage_read_meta(handle, buf[0], meta_len);
}

inline fn readSlot(handle: u64, item: u32, len: u32, buf: u8[>..<]&) -> bool {
    buf.resize(len as i64, 0);
    if len == 0 { return true; }
    return squid_native::cstage_read(handle, item, buf[0], len as u64);
}

inline fn packU32(out: u8[>..<]&, v: u32) {
    out.push((v & 0xff) as u8);
    out.push(((v >> 8) & 0xff) as u8);
    out.push(((v >> 16) & 0xff) as u8);
    out.push(((v >> 24) & 0xff) as u8);
}

inline fn packU64(out: u8[>..<]&, v: u64) {
    packU32(out, (v & 0xffffffff) as u32);
    packU32(out, ((v >> 32) & 0xffffffff) as u32);
}

inline fn unpackU32(buf: const u8[:], at: i64&) -> u32 {
    let v = (buf[at] as u32) | ((buf[at + 1] as u32) << 8) | ((buf[at + 2] as u32) << 16) | ((buf[at + 3] as u32) << 24);
    at += 4;
    return v;
}

inline fn unpackU64(buf: const u8[:], at: i64&) -> u64 {
    let lo = unpackU32(buf, at) as u64;
    let hi = unpackU32(buf, at) as u64;
    return lo | (hi << 32);
}

fn packBoolVec(out: u8[>..<]&, v: const bool[:]) {
    packU32(out, v.len as! u32);
    for b in v { out.push(if b { 1 } else { 0 }); }
}

fn unpackBoolVec(buf: const u8[:], at: i64&, out: bool[>..<]&) {
    let n = unpackU32(buf, at) as i64;
    out.clear();
    out.resize(n, false);
    for i in 0..n { out[i] = buf[at + i] != 0; }
    at += n;
}

fn packKnown(out: u8[>..<]&, known: const unused::Known[:]) {
    packU32(out, known.len as! u32);
    for k in known {
        var bits: u8 = 0;
        if k.is_pure { bits |= 1; }
        if k.acts { bits |= 2; }
        if k.answers == unused::Answers.yes { bits |= 4; }
        else if k.answers == unused::Answers.no { bits |= 8; }
        out.push(bits);
    }
}

fn unpackKnown(buf: const u8[:], at: i64&, known: unused::Known[>..<]&) {
    let n = unpackU32(buf, at) as i64;
    known.clear();
    known.resize(n, unused::Known {});
    for i in 0..n {
        let bits = buf[at + i];
        known[i].is_pure = (bits & 1) != 0;
        known[i].acts = (bits & 2) != 0;
        if (bits & 4) != 0 { known[i].answers = unused::Answers.yes; }
        else if (bits & 8) != 0 { known[i].answers = unused::Answers.no; }
    }
    at += n;
}

fn packCopyReqs(reqs: const unused::CopyReq[:], out: u8[>..<]&) {
    out.clear();
    packU32(out, reqs.len as! u32);
    for r in reqs {
        packU32(out, r.called);
        packU64(out, r.needed);
        out.push(r.asked.count as! u8);
        for k in 0..4 { packU32(out, r.asked.values[k]); }
    }
}

fn resolveCopyReqs(module: wasm::Module&, p: unused::Pass&, buf: const u8[:], resolved: unused::ResolvedCallee[>..<]&) -> i64, i64 {
    var at: i64 = 0;
    let n = unpackU32(buf, at) as i64;
    let start = resolved.len;
    for _ in 0..n {
        let called = unpackU32(buf, at);
        let needed = unpackU64(buf, at);
        var asked = unused::Asked { count: buf[at] as i64, .. };
        at += 1;
        for k in 0..4 { asked.values[k] = unpackU32(buf, at); }
        let idx, given = unused::copyFor(module, p, called, needed, asked);
        resolved.push(unused::ResolvedCallee { index: idx, given: given });
    }
    return start, n;
}

struct ReemitItem { target: i64, function: i64, needed: u64, asked: unused::Asked, start: i64, len: i64 }

fn packReemitMeta(items: const ReemitItem[:], resolved: const unused::ResolvedCallee[:], out: u8[>..<]&) {
    out.clear();
    packU32(out, items.len as! u32);
    for item in items {
        packU32(out, item.target as! u32);
        packU32(out, item.function as! u32);
        packU64(out, item.needed);
        out.push(item.asked.count as! u8);
        for k in 0..4 { packU32(out, item.asked.values[k]); }
        packU32(out, item.start as! u32);
        packU32(out, item.len as! u32);
    }
    packU32(out, resolved.len as! u32);
    for r in resolved {
        packU32(out, r.index);
        packU64(out, r.given);
    }
}

fn unpackReemitMeta(buf: const u8[:], at: i64&, items: ReemitItem[>..<]&, resolved: unused::ResolvedCallee[>..<]&) {
    let ni = unpackU32(buf, at) as i64;
    items.clear();
    for _ in 0..ni {
        let target = unpackU32(buf, at) as i64;
        let function = unpackU32(buf, at) as i64;
        let needed = unpackU64(buf, at);
        var asked = unused::Asked { count: buf[at] as i64, .. };
        at += 1;
        for k in 0..4 { asked.values[k] = unpackU32(buf, at); }
        let start = unpackU32(buf, at) as i64;
        let len = unpackU32(buf, at) as i64;
        items.push(ReemitItem { target, function, needed, asked, start, len });
    }
    let nr = unpackU32(buf, at) as i64;
    resolved.clear();
    for _ in 0..nr {
        let idx = unpackU32(buf, at);
        let given = unpackU64(buf, at);
        resolved.push(unused::ResolvedCallee { index: idx, given: given });
    }
}

fn packSigDelta(module: const wasm::Module&, synced_types: i64&, synced_sigs: i64&, dirty: bool&, out: u8[>..<]&) {
    if !dirty {
        out.push(0);
        return;
    }
    out.push(1);
    let new_t = module.types.len - synced_types;
    packU32(out, new_t as! u32);
    if new_t > 0 { out.append(module.types[synced_types..module.types.len]); }
    let new_s = module.signatures.len - synced_sigs;
    packU32(out, new_s as! u32);
    for i in synced_sigs..module.signatures.len {
        let sig = module.signatures[i];
        packU32(out, sig.params.start as! u32);
        packU32(out, sig.params.len as! u32);
        packU32(out, sig.results.start as! u32);
        packU32(out, sig.results.len as! u32);
    }
    packU32(out, module.functions.len as! u32);
    for f in module.functions {
        packU32(out, f.signature);
        packU64(out, f.arrays);
        packU64(out, f.fixed_arrays);
    }
    synced_types = module.types.len;
    synced_sigs = module.signatures.len;
    dirty = false;
}

fn applySigDelta(module: wasm::Module&, lane: u32, buf: const u8[:], at: i64&) {
    let flag = buf[at];
    at += 1;
    if flag == 0 { return; }
    let new_t = unpackU32(buf, at) as i64;
    if lane != 0 && new_t > 0 { module.types.append(buf[at..at + new_t]); }
    at += new_t;
    let new_s = unpackU32(buf, at) as i64;
    for _ in 0..new_s {
        let ps = unpackU32(buf, at) as i64;
        let pl = unpackU32(buf, at) as i64;
        let rs = unpackU32(buf, at) as i64;
        let rl = unpackU32(buf, at) as i64;
        if lane != 0 {
            module.signatures.push(wasm::Signature {
                params: wasm::Range { start: ps, len: pl },
                results: wasm::Range { start: rs, len: rl },
                ..
            });
        }
    }
    let nf = unpackU32(buf, at) as i64;
    for i in 0..nf {
        let sig = unpackU32(buf, at);
        let arrays = unpackU64(buf, at);
        let fixed_arrays = unpackU64(buf, at);
        if lane != 0 {
            module.functions[i].signature = sig;
            module.functions[i].arrays = arrays;
            module.functions[i].fixed_arrays = fixed_arrays;
        }
    }
}

fn joinChildren(pids: const u32[:], count: i64, ok: bool) -> bool {
    var all_ok = ok;
    for i in 0..count {
        let pid = pids[i];
        if pid == 0 { continue; }
        if !all_ok { squid_native::persist_kill_child(pid); }
        if !squid_native::wait_success(pid) { all_ok = false; }
    }
    return all_ok;
}

// =========================================================================
// STAGE 1: Persistent pool for `inlineAll -> given -> unused -> known_cases
//          -> inlineSelected -> cleanSelected` (warm 1/W sharded `p.kept`!)
// =========================================================================

struct PendingBody { idx: i64, body: wasm::Range }

fn packGivenState(f: const given::Finder&, include_waiting: bool, out: u8[>..<]&) {
    out.clear();
    packU32(out, f.same.len as! u32);
    var filled_count: u32 = 0;
    for v in f.same {
        packU32(out, v);
        if v == given::filled { filled_count += 1; }
    }
    packU32(out, filled_count);
    for v, i in f.same {
        if v != given::filled { continue; }
        packU32(out, i as! u32);
        let base = i * given::block_words;
        for k in 0..given::block_words { packU32(out, f.contents[base + k]); }
    }
    if include_waiting { packBoolVec(out, f.is_waiting[..]); }
}

fn unpackGivenState(buf: const u8[:], at: i64&, f: given::Finder&, lane: u32, include_waiting: bool, waiting: bool[>..<]&) {
    let n = unpackU32(buf, at) as i64;
    if lane != 0 {
        for i in 0..n { f.same[i] = unpackU32(buf, at); }
    } else {
        at += n * 4;
    }
    let fc = unpackU32(buf, at) as i64;
    if lane != 0 {
        for _ in 0..fc {
            let idx = unpackU32(buf, at) as i64;
            let base = idx * given::block_words;
            for k in 0..given::block_words { f.contents[base + k] = unpackU32(buf, at); }
        }
    } else {
        at += fc * (4 + given::block_words * 4);
    }
    if include_waiting { unpackBoolVec(buf, at, waiting); }
}

fn s1ExecWave(
    module: wasm::Module&, p: unused::Pass&, f: given::Finder&, exported: const bool[:], shards: const Shards&,
    pending_unused: PendingBody[>..<]&, my_order: i64[>..<]&,
    saved_flags: u8[>..<]&, saved_needed: unused::SavedNeeded[>..<]&, saved_req_steps: u32[>..<]&, saved_map: unused::SavedNarrow[>..<]&,
    handle: u64, lane: u32, kind: u32, arg: u32, meta_buf: const u8[:]
) -> bool {
    let my_start = shards.starts[lane as i64];
    let my_end = shards.starts[lane as i64 + 1];
    if kind == W1_INLINE_ALL {
        let orig_count = module.functions.len;
        var inliner = wasm::Inliner {};
        inliner.small.resize(orig_count, wasm::SmallFunction {});
        var body: u8[>..<] = [];
        var staged: PendingBody[>..<] = [];
        for pos in my_start..my_end {
            let idx = shards.funcs[pos] as i64;
            let changed, first = wasm::inlineOne(module, inliner, exported, idx, body);
            if !changed { continue; }
            if lane != 0 { staged.push(PendingBody { idx: idx, body: wasm::own(module, body[first..]) }); }
            if !putSlice(handle, lane, idx as! u32, 1, body[first..]) { return false; }
        }
        if lane != 0 {
            for item in staged { module.functions[item.idx].body = item.body; }
        }
        return true;
    }
    if kind == W1_GIVEN_SUMMARIZE {
        var called_out: u32[>..<] = [];
        var globals_out: u32[>..<] = [];
        var pkt: u8[>..<] = [];
        for pos in my_start..my_end {
            let idx = shards.funcs[pos] as i64;
            let readable = module.functions[idx].body.len != 0 && unused::read(module, p, idx);
            let made = unused::summarizeOnly(module, p, readable, called_out, globals_out);
            var flags: u32 = 1;
            if readable { flags |= 2; }
            if made.acts { flags |= 4; }
            if made.writes_memory { flags |= 8; }
            if made.touches_table { flags |= 16; }
            pkt.clear();
            packU32(pkt, called_out.len as! u32);
            packU32(pkt, globals_out.len as! u32);
            for v in called_out { packU32(pkt, v); }
            for v in globals_out { packU32(pkt, v); }
            if !putSlice(handle, lane, idx as! u32, flags, pkt[..]) { return false; }
        }
        return true;
    }
    if kind == W1_GIVEN_FIXPOINT {
        var at: i64 = 0;
        var waiting: bool[>..<] = [];
        unpackGivenState(meta_buf, at, f, lane, true, waiting);
        if arg == 0 {
            let ord_len = unpackU32(meta_buf, at) as i64;
            my_order.clear();
            for _ in 0..ord_len {
                let idx = unpackU32(meta_buf, at) as i64;
                if (shards.owner[idx] as u32) == lane { my_order.push(idx); }
            }
        }
        var pkt: u8[>..<] = [];
        var empty: u8[0] = [];
        for idx in my_order {
            if !waiting[idx] { continue; }
            if !given::followSameOne(module, p, f, idx) { continue; }
            if lane == 0 {
                if !putSlice(handle, lane, idx as! u32, 2, empty[..]) { return false; }
            } else {
                pkt.clear();
                let first = f.results[idx];
                let n = f.results[idx + 1] - first;
                packU32(pkt, n as! u32);
                for i in 0..n { packU32(pkt, f.same[first + i]); }
                for i in 0..n {
                    if f.same[first + i] != given::filled { continue; }
                    let base = (first + i) * given::block_words;
                    for k in 0..given::block_words { packU32(pkt, f.contents[base + k]); }
                }
                if !putSlice(handle, lane, idx as! u32, 1, pkt[..]) { return false; }
            }
        }
        return true;
    }
    if kind == W1_GIVEN_REWRITE {
        if lane != 0 {
            var at: i64 = 0;
            var dummy: bool[>..<] = [];
            unpackGivenState(meta_buf, at, f, lane, false, dummy);
            given::recordPrepared(module, p, f);
        }
        for pos in my_start..my_end {
            let idx = shards.funcs[pos] as i64;
            if given::rewriteFunction(module, p, f, idx) {
                if lane != 0 { module.functions[idx].body = wasm::own(module, f.out[..]); }
                if !putSlice(handle, lane, idx as! u32, 1, f.out[..]) { return false; }
            }
        }
        return true;
    }
    if kind == W1_FIND_PURE {
        var at: i64 = 0;
        var missing: bool[>..<] = [];
        unpackBoolVec(meta_buf, at, missing);
        var called_out: u32[>..<] = [];
        var globals_out: u32[>..<] = [];
        var pkt: u8[>..<] = [];
        for pos in my_start..my_end {
            let idx = shards.funcs[pos] as i64;
            if idx >= missing.len || !missing[idx] { continue; }
            let readable = unused::read(module, p, idx);
            let made = unused::summarizeOnly(module, p, readable, called_out, globals_out);
            var flags: u32 = 1;
            if readable { flags |= 2; }
            if made.acts { flags |= 4; }
            if made.writes_memory { flags |= 8; }
            if made.touches_table { flags |= 16; }
            pkt.clear();
            packU32(pkt, called_out.len as! u32);
            packU32(pkt, globals_out.len as! u32);
            for v in called_out { packU32(pkt, v); }
            for v in globals_out { packU32(pkt, v); }
            if !putSlice(handle, lane, idx as! u32, flags, pkt[..]) { return false; }
        }
        return true;
    }
    if kind == W1_FIND_ANSWERS {
        var at: i64 = 0;
        if lane != 0 { unpackKnown(meta_buf, at, p.known); }
        else { let n = unpackU32(meta_buf, at) as i64; at += n; }
        var cand: bool[>..<] = [];
        unpackBoolVec(meta_buf, at, cand);
        var empty: u8[0] = [];
        for pos in my_start..my_end {
            let idx = shards.funcs[pos] as i64;
            if !cand[idx] { continue; }
            let ans_kind = unused::checkAnswersOne(module, p, idx);
            if ans_kind != 0 {
                if !putSlice(handle, lane, idx as! u32, ans_kind, empty[..]) { return false; }
            }
        }
        return true;
    }
    if kind == W1_UNUSED_ANALYZE_MAIN {
        var at: i64 = 0;
        if lane != 0 { unpackKnown(meta_buf, at, p.known); }
        pending_unused.clear();
        saved_flags.clear();
        saved_needed.clear();
        saved_req_steps.clear();
        saved_map.clear();
        saved_map.resize(shards.owner.len, unused::SavedNarrow {});
        var reqs: unused::CopyReq[>..<] = [];
        var pkt: u8[>..<] = [];
        p.asked = unused::Asked {};
        for pos in my_start..my_end {
            let idx = shards.funcs[pos] as i64;
            let all = unused::allOf(module.signatures[module.functions[idx].signature].results.len);
            var sn = unused::SavedNarrow {};
            let status = unused::narrowAnalyzeSave(module, p, idx, all, reqs, saved_flags, saved_needed, saved_req_steps, sn);
            if status == 1 {
                if lane != 0 { pending_unused.push(PendingBody { idx: idx, body: wasm::own(module, p.out[..]) }); }
                if !putSlice(handle, lane, idx as! u32, 1, p.out[..]) { return false; }
            } else if status == 2 {
                saved_map[idx] = sn;
                packCopyReqs(reqs[..], pkt);
                if !putSlice(handle, lane, idx as! u32, 2, pkt[..]) { return false; }
            }
        }
        return true;
    }
    if kind == W1_UNUSED_REEMIT_MAIN || kind == W1_UNUSED_REEMIT_WAVE {
        let is_copy = kind == W1_UNUSED_REEMIT_WAVE;
        var at: i64 = 0;
        var items: ReemitItem[>..<] = [];
        var resolved: unused::ResolvedCallee[>..<] = [];
        unpackReemitMeta(meta_buf, at, items, resolved);
        for item, item_idx in items {
            if (shards.owner[item.function] as u32) != lane { continue; }
            p.asked = item.asked;
            let changed = if !is_copy {
                unused::narrowEmitSaved(module, p, item.function, item.needed, saved_map[item.function], saved_flags[..], saved_needed[..], saved_req_steps[..], resolved[item.start..item.start + item.len])
            } else {
                unused::narrowWithResolved(module, p, item.function, item.needed, resolved[item.start..item.start + item.len])
            };
            if changed {
                if !is_copy && lane != 0 { pending_unused.push(PendingBody { idx: item.target, body: wasm::own(module, p.out[..]) }); }
                if !putSlice(handle, lane, item_idx as! u32, 1, p.out[..]) { return false; }
            } else if is_copy {
                unused::callWhole(module, p, item.function, item.needed);
                if !putSlice(handle, lane, item_idx as! u32, 1, p.out[..]) { return false; }
            }
        }
        if !is_copy {
            saved_flags.clear();
            saved_needed.clear();
            saved_req_steps.clear();
            saved_map.clear();
        }
        return true;
    }
    if kind == W1_UNUSED_ANALYZE_WAVE {
        var at: i64 = 0;
        let wlen = unpackU32(meta_buf, at) as i64;
        var reqs: unused::CopyReq[>..<] = [];
        var pkt: u8[>..<] = [];
        var empty: u8[0] = [];
        for slot in 0..wlen {
            let func = unpackU32(meta_buf, at) as i64;
            let needed = unpackU64(meta_buf, at);
            var asked = unused::Asked { count: meta_buf[at] as i64, .. };
            at += 1;
            for k in 0..4 { asked.values[k] = unpackU32(meta_buf, at); }
            if (shards.owner[func] as u32) != lane { continue; }
            p.asked = asked;
            let status = unused::narrowAnalyze(module, p, func, needed, reqs);
            if status == 1 {
                if !putSlice(handle, lane, slot as! u32, 1, p.out[..]) { return false; }
            } else if status == 2 {
                packCopyReqs(reqs[..], pkt);
                if !putSlice(handle, lane, slot as! u32, 2, pkt[..]) { return false; }
            } else {
                if !putSlice(handle, lane, slot as! u32, 3, empty[..]) { return false; }
            }
        }
        return true;
    }
    if kind == W1_KNOWN_CASES {
        if lane != 0 {
            for item in pending_unused { module.functions[item.idx].body = item.body; }
            pending_unused.clear();
            var at: i64 = 0;
            let gb_count = unpackU32(meta_buf, at) as i64;
            for _ in 0..gb_count {
                let idx = unpackU32(meta_buf, at) as i64;
                let blen = unpackU32(meta_buf, at) as i64;
                if (shards.owner[idx] as u32) == lane {
                    module.functions[idx].body = wasm::own(module, meta_buf[at..at + blen]);
                }
                at += blen;
            }
        }
        var kc = known_cases::Runner {};
        var out: u8[>..<] = [];
        for pos in my_start..my_end {
            let idx = shards.funcs[pos] as i64;
            if known_cases::tryFunction(module, p, kc, idx, out) {
                if !putSlice(handle, lane, idx as! u32, 1, out[..]) { return false; }
            }
        }
        return true;
    }
    if kind == W1_INLINE_SELECTED {
        var at: i64 = 0;
        let new_t = unpackU32(meta_buf, at) as i64;
        if lane != 0 && new_t > 0 { module.types.append(meta_buf[at..at + new_t]); }
        at += new_t;
        let new_s = unpackU32(meta_buf, at) as i64;
        for _ in 0..new_s {
            let ps = unpackU32(meta_buf, at) as i64;
            let pl = unpackU32(meta_buf, at) as i64;
            let rs = unpackU32(meta_buf, at) as i64;
            let rl = unpackU32(meta_buf, at) as i64;
            if lane != 0 {
                module.signatures.push(wasm::Signature {
                    params: wasm::Range { start: ps, len: pl },
                    results: wasm::Range { start: rs, len: rl },
                    ..
                });
            }
        }
        let new_f = unpackU32(meta_buf, at) as i64;
        for _ in 0..new_f {
            let sig = unpackU32(meta_buf, at);
            let sep = meta_buf[at] != 0;
            at += 1;
            if lane != 0 {
                module.functions.push(wasm::Function { signature: sig, body: wasm::Range {}, separate: sep, .. });
            }
        }
        var shortened: bool[>..<] = [];
        unpackBoolVec(meta_buf, at, shortened);
        let sc = unpackU32(meta_buf, at) as i64;
        for _ in 0..sc {
            let idx = unpackU32(meta_buf, at) as i64;
            let blen = unpackU32(meta_buf, at) as i64;
            if lane != 0 {
                module.functions[idx].body = wasm::own(module, meta_buf[at..at + blen]);
                module.functions[idx].separate = false;
            }
            at += blen;
        }
        var inliner = wasm::Inliner {};
        inliner.small.resize(module.functions.len, wasm::SmallFunction {});
        inliner.only.append(shortened[..]);
        var body: u8[>..<] = [];
        var staged: PendingBody[>..<] = [];
        for pos in my_start..my_end {
            let idx = shards.funcs[pos] as i64;
            let changed, first = wasm::inlineOne(module, inliner, exported, idx, body);
            if !changed { continue; }
            if lane != 0 { staged.push(PendingBody { idx: idx, body: wasm::own(module, body[first..]) }); }
            if !putSlice(handle, lane, idx as! u32, 1, body[first..]) { return false; }
        }
        if lane != 0 {
            for item in staged { module.functions[item.idx].body = item.body; }
        }
        return true;
    }
    if kind == W1_CLEAN_SELECTED {
        var at: i64 = 0;
        if lane != 0 { unpackKnown(meta_buf, at, p.known); }
        else { let n = unpackU32(meta_buf, at) as i64; at += n; }
        var selected: bool[>..<] = [];
        unpackBoolVec(meta_buf, at, selected);
        p.asked = unused::Asked {};
        for pos in my_start..my_end {
            let idx = shards.funcs[pos] as i64;
            if idx >= selected.len || !selected[idx] || module.functions[idx].body.len == 0 { continue; }
            let all = unused::allOf(module.signatures[module.functions[idx].signature].results.len);
            if unused::narrowNoCopies(module, p, idx, all) {
                if lane != 0 { module.functions[idx].body = wasm::own(module, p.out[..]); }
                if !putSlice(handle, lane, idx as! u32, 1, p.out[..]) { return false; }
            }
        }
        return true;
    }
    if kind == W1_PRUNE_SCAN {
        var refs: prune::Reference[>..<] = [];
        var pkt: u8[>..<] = [];
        for pos in my_start..my_end {
            let idx = shards.funcs[pos] as i64;
            refs.clear();
            let code = wasm::text(module, module.functions[idx].body);
            if !prune::scanOnly(code, refs) { continue; }
            pkt.clear();
            packU32(pkt, refs.len as! u32);
            for r in refs {
                packU32(pkt, r.start as! u32);
                packU32(pkt, r.end as! u32);
                packU32(pkt, r.target);
            }
            if !putSlice(handle, lane, idx as! u32, 1, pkt[..]) { return false; }
        }
        return true;
    }
    return false;
}

fn s1WorkerLoop(module: wasm::Module&, p: unused::Pass&, f: given::Finder&, exported: const bool[:], shards: const Shards&, handle: u64, lane: u32) -> bool {
    squid_native::cstage_register(handle, lane);
    p.keeps_bodies = true;
    var pending_unused: PendingBody[>..<] = [];
    var my_order: i64[>..<] = [];
    var saved_flags: u8[>..<] = [];
    var saved_needed: unused::SavedNeeded[>..<] = [];
    var saved_req_steps: u32[>..<] = [];
    var saved_map: unused::SavedNarrow[>..<] = [];
    var meta_buf: u8[>..<] = [];
    var last_seq: u32 = 0;
    loop {
        var kind: u32 = 0;
        var arg: u32 = 0;
        var items: u32 = 0;
        var meta_len: u64 = 0;
        let seq = squid_native::cstage_worker_wait(handle, last_seq, kind, arg, items, meta_len);
        if seq == 0 { return true; }
        last_seq = seq;
        if !readMetaBuf(handle, meta_len, meta_buf) ||
            !s1ExecWave(module, p, f, exported, shards, pending_unused, my_order, saved_flags, saved_needed, saved_req_steps, saved_map, handle, lane, kind, arg, meta_buf[..]) {
            squid_native::cstage_fail(handle);
            return false;
        }
        squid_native::cstage_worker_done(handle);
    }
}

fn applyWithoutGiven(module: wasm::Module&, p: unused::Pass&, bodies: wasm::Range[>..<]&, copy: unused::Copy, givebacks: i64[>..<]&) {
    let results = module.signatures[module.functions[copy.function].signature].results.len;
    if !unused::isWithoutGiven(p, copy.function, copy.needed, copy.asked, unused::allOf(results)) { return; }
    unused::giveBack(module, p, copy);
    bodies[copy.function] = wasm::own(module, p.out[..]);
    givebacks.push(copy.function);
    let whole = module.imports.len + copy.function;
    if whole < module.names.len && module.names[whole].present {
        var name: u8[>..<] = [];
        name.append("whole.");
        name.append(wasm::text(module, module.names[whole].text));
        module.names[copy.index as i64].text = module.names[whole].text;
        wasm::setName(module, whole as! u32, name[..]);
    }
}

fn runStage1Seq(module: wasm::Module&, p: unused::Pass&) {
    wasm::inlineAll(module);
    given::run(module, p);
    unused::run(module, p);
    var shortened: bool[>..<] = [];
    if known_cases::run(module, p, shortened) {
        var inlined_into: bool[>..<] = [];
        wasm::inlineSelected(module, shortened[..], inlined_into);
        unused::cleanSelected(module, p, inlined_into[..]);
    }
    prune::run(module);
}

// Runs `inlineAll -> given -> unused -> known_cases -> inlineSelected -> cleanSelected`
// on ONE persistent Stage 1 worker pool with warm 1/W sharded `p.kept` caches.
fn runStage1(module: wasm::Module&, p: unused::Pass&) {
    let orig_count = module.functions.len;
    let width = stageWorkers(module);
    if width <= 1 {
        runStage1Seq(module, p);
        return;
    }

    let shards = buildShards(module, width);
    let max_items = max(orig_count, 65536) as! u32;
    let handle = squid_native::cstage_open(width as u32, max_items);
    if handle == 0 {
        runStage1Seq(module, p);
        return;
    }

    let orig_types_len = module.types.len;
    let orig_sigs_len = module.signatures.len;
    var f = given::Finder {};
    given::initFindSame(module, f);
    var exported: bool[>..<] = [];
    wasm::exportedFunctions(module, exported);

    let saved_keeps = p.keeps_bodies;
    p.keeps_bodies = true;
    let leaders = if width >= 4 { 2 } else { width - 1 };
    var leader_pids: u32[16] = [0; 16];
    var spawn_ok = true;
    for li in 0..leaders {
        let start_lane = 1 + (li * (width - 1)) / leaders;
        let end_lane = 1 + ((li + 1) * (width - 1)) / leaders;
        let pid = squid_native::fork_process();
        if pid == 0 {
            squid_phase_profile::installTrace(null);
            var sub_pids: u32[16] = [0; 16];
            var sub_n: i64 = 0;
            var fork_ok = true;
            for sub in (start_lane + 1)..end_lane {
                let spid = squid_native::fork_process();
                if spid == 0 {
                    let ok = s1WorkerLoop(module, p, f, exported[..], shards, handle, sub as u32);
                    squid_native::job_exit(if ok { 0 } else { 1 });
                }
                if spid > 0 { sub_pids[sub_n] = spid as u32; sub_n += 1; }
                else { fork_ok = false; break; }
            }
            let own_ok = fork_ok && s1WorkerLoop(module, p, f, exported[..], shards, handle, start_lane as u32);
            let all_ok = joinChildren(sub_pids[..], sub_n, own_ok);
            squid_native::job_exit(if all_ok { 0 } else { 1 });
        }
        if pid > 0 { leader_pids[li] = pid as u32; }
        else { spawn_ok = false; break; }
    }

    var pending_unused: PendingBody[>..<] = [];
    var my_order: i64[>..<] = [];
    var saved_flags: u8[>..<] = [];
    var saved_needed: unused::SavedNeeded[>..<] = [];
    var saved_req_steps: u32[>..<] = [];
    var saved_map: unused::SavedNarrow[>..<] = [];
    var meta: u8[>..<] = [];
    var buf: u8[>..<] = [];
    var ok = spawn_ok;
    var done_inline_all = false;
    var done_given = false;
    var done_unused = false;
    var done_kc = false;
    var done_prune = false;

    // --- Wave 1a: inlineAll ---
    if ok {
        meta.clear();
        ok = beginWaveSlice(handle, W1_INLINE_ALL, 0, orig_count as u32, meta[..]) &&
            s1ExecWave(module, p, f, exported[..], shards, pending_unused, my_order, saved_flags, saved_needed, saved_req_steps, saved_map, handle, 0, W1_INLINE_ALL, 0, meta[..]) &&
            squid_native::cstage_wait_wave(handle, leader_pids[0], leaders as u32);
        if ok {
            for index in 0..orig_count {
                var flags: u32 = 0;
                let len = squid_native::cstage_get_meta(handle, index as u32, flags);
                if flags == 0 { continue; }
                if !readSlot(handle, index as u32, len, buf) { ok = false; break; }
                module.functions[index].body = wasm::own(module, buf[..]);
            }
            if ok { done_inline_all = true; }
        }
    }

    // --- Wave 1b: given::findSame initial decode + summarize ---
    if ok {
        unused::resetSummaries(module, p);
        meta.clear();
        ok = beginWaveSlice(handle, W1_GIVEN_SUMMARIZE, 0, orig_count as u32, meta[..]) &&
            s1ExecWave(module, p, f, exported[..], shards, pending_unused, my_order, saved_flags, saved_needed, saved_req_steps, saved_map, handle, 0, W1_GIVEN_SUMMARIZE, 0, meta[..]) &&
            squid_native::cstage_wait_wave(handle, leader_pids[0], leaders as u32);
        if ok {
            for index in 0..orig_count {
                f.first_call.push(f.calls.len);
                var flags: u32 = 0;
                let len = squid_native::cstage_get_meta(handle, index as u32, flags);
                var readable = false;
                if (flags & 1) != 0 {
                    if !readSlot(handle, index as u32, len, buf) { ok = false; break; }
                    var at: i64 = 0;
                    let nc = unpackU32(buf[..], at) as i64;
                    let ng = unpackU32(buf[..], at) as i64;
                    let fc = p.called.len;
                    for _ in 0..nc { p.called.push(unpackU32(buf[..], at)); }
                    let fg = p.written_globals.len;
                    for _ in 0..ng { p.written_globals.push(unpackU32(buf[..], at)); }
                    readable = (flags & 2) != 0;
                    p.summaries[index] = unused::Summary {
                        body: module.functions[index].body,
                        first: fc, end: p.called.len,
                        readable: readable, acts: (flags & 4) != 0, writes_memory: (flags & 8) != 0, touches_table: (flags & 16) != 0,
                        first_global: fg, end_global: p.written_globals.len, ..
                    };
                } else {
                    unused::summarize(module, p, index, false);
                }
                if f.results[index] == f.results[index + 1] { continue; }
                if !readable {
                    given::forget(f, index);
                    if f.is_closure[index] { given::leaveClosure(module, f, index); }
                    continue;
                }
                f.is_waiting[index] = true;
                let summary = p.summaries[index];
                for target in p.called[summary.first..summary.end] {
                    if target < module.imports.len { continue; }
                    let called = unused::nodeOf(module, target) - module.imports.len;
                    if f.results[called] != f.results[called + 1] { f.calls.push(given::Call { called: called, caller: index }); }
                }
            }
            if ok {
                f.first_call.push(f.calls.len);
                given::findCallers(f, orig_count + module.signatures.len);
                given::findOrder(f, orig_count);
            }
        }
    }

    // --- Wave 1c: given::findSame parallel Jacobi fixpoint + tiny sequential tail ---
    if ok {
        var vals: u32[>..<] = [];
        var words: u32[>..<] = [];
        var tested: bool[>..<] = [];
        tested.resize(orig_count, false);
        var round: i64 = 0;
        while ok && round < 32 {
            var waiting_n: i64 = 0;
            for w in f.is_waiting { if w { waiting_n += 1; } }
            if waiting_n < 64 { break; }
            for i in 0..orig_count { tested[i] = f.is_waiting[i]; }
            packGivenState(f, true, meta);
            if round == 0 {
                packU32(meta, f.order.len as! u32);
                for idx in f.order { packU32(meta, idx as! u32); }
            }
            let r_arg = round as! u32;
            ok = beginWaveSlice(handle, W1_GIVEN_FIXPOINT, r_arg, orig_count as u32, meta[..]) &&
                s1ExecWave(module, p, f, exported[..], shards, pending_unused, my_order, saved_flags, saved_needed, saved_req_steps, saved_map, handle, 0, W1_GIVEN_FIXPOINT, r_arg, meta[..]) &&
                squid_native::cstage_wait_wave(handle, leader_pids[0], leaders as u32);
            if !ok { break; }
            for i in 0..orig_count { if tested[i] { f.is_waiting[i] = false; } }
            var any_new = false;
            for index in 0..orig_count {
                if !tested[index] { continue; }
                var flags: u32 = 0;
                let len = squid_native::cstage_get_meta(handle, index as u32, flags);
                if flags == 0 { continue; }
                var is_new = false;
                if flags == 2 {
                    is_new = true;
                } else {
                    if !readSlot(handle, index as u32, len, buf) { ok = false; break; }
                    var at: i64 = 0;
                    let n = unpackU32(buf[..], at) as i64;
                    vals.clear();
                    words.clear();
                    for _ in 0..n { vals.push(unpackU32(buf[..], at)); }
                    while at < buf.len { words.push(unpackU32(buf[..], at)); }
                    is_new = given::mergeSameResult(module, f, index, vals[..], words[..]);
                }
                if is_new {
                    any_new = true;
                    for i in f.first_caller[index]..f.first_caller[index + 1] { f.is_waiting[f.callers[i]] = true; }
                    if f.is_closure[index] {
                        given::leaveClosure(module, f, index);
                        let shared = orig_count + module.functions[index].signature;
                        for i in f.first_caller[shared]..f.first_caller[shared + 1] { f.is_waiting[f.callers[i]] = true; }
                    }
                }
            }
            if !any_new { break; }
            round += 1;
        }
        if ok {
            given::finishFindSameSeq(module, p, f);
            given::recordPrepared(module, p, f);
        }
    }

    // --- Wave 1d: given Phase 2 rewrite ---
    if ok {
        packGivenState(f, false, meta);
        ok = beginWaveSlice(handle, W1_GIVEN_REWRITE, 0, orig_count as u32, meta[..]) &&
            s1ExecWave(module, p, f, exported[..], shards, pending_unused, my_order, saved_flags, saved_needed, saved_req_steps, saved_map, handle, 0, W1_GIVEN_REWRITE, 0, meta[..]) &&
            squid_native::cstage_wait_wave(handle, leader_pids[0], leaders as u32);
        if ok {
            for index in 0..orig_count {
                var flags: u32 = 0;
                let len = squid_native::cstage_get_meta(handle, index as u32, flags);
                if flags == 0 { continue; }
                if !readSlot(handle, index as u32, len, buf) { ok = false; break; }
                module.functions[index].body = wasm::own(module, buf[..]);
            }
            if ok { done_given = true; }
        }
    }

    // --- Wave 1e: unused::findPure ---
    var bodies: wasm::Range[>..<] = [];
    var givebacks: i64[>..<] = [];
    if ok {
        for function in module.functions { bodies.push(function.body); }
        unused::addSummaries(module, p);
        var missing: bool[>..<] = [];
        missing.resize(orig_count, false);
        var miss_n: i64 = 0;
        for function, index in module.functions {
            if !unused::current(p, index, function.body) {
                if function.body.len == 0 { unused::summarize(module, p, index, false); }
                else { missing[index] = true; miss_n += 1; }
            }
        }
        if miss_n > 0 {
            meta.clear();
            packBoolVec(meta, missing[..]);
            ok = beginWaveSlice(handle, W1_FIND_PURE, 0, orig_count as u32, meta[..]) &&
                s1ExecWave(module, p, f, exported[..], shards, pending_unused, my_order, saved_flags, saved_needed, saved_req_steps, saved_map, handle, 0, W1_FIND_PURE, 0, meta[..]) &&
                squid_native::cstage_wait_wave(handle, leader_pids[0], leaders as u32);
            if ok {
                for index in 0..orig_count {
                    if !missing[index] { continue; }
                    var flags: u32 = 0;
                    let len = squid_native::cstage_get_meta(handle, index as u32, flags);
                    if (flags & 1) == 0 || !readSlot(handle, index as u32, len, buf) { ok = false; break; }
                    var at: i64 = 0;
                    let nc = unpackU32(buf[..], at) as i64;
                    let ng = unpackU32(buf[..], at) as i64;
                    let fc = p.called.len;
                    for _ in 0..nc { p.called.push(unpackU32(buf[..], at)); }
                    let fg = p.written_globals.len;
                    for _ in 0..ng { p.written_globals.push(unpackU32(buf[..], at)); }
                    p.summaries[index] = unused::Summary {
                        body: module.functions[index].body,
                        first: fc, end: p.called.len,
                        readable: (flags & 2) != 0, acts: (flags & 4) != 0, writes_memory: (flags & 8) != 0, touches_table: (flags & 16) != 0,
                        first_global: fg, end_global: p.written_globals.len, ..
                    };
                }
            }
        }
        if ok { unused::finishPure(module, p); }
    }

    // --- Wave 1f: unused::findAnswers ---
    if ok {
        var cand: bool[>..<] = [];
        cand.resize(orig_count, false);
        for index in 0..orig_count {
            let results = module.signatures[module.functions[index].signature].results;
            if results.len >= 2 && results.len <= 64 && module.types[results.start] == wasm::VT_i32 && module.functions[index].body.len != 0 {
                cand[index] = true;
            }
        }
        meta.clear();
        packKnown(meta, p.known[..]);
        packBoolVec(meta, cand[..]);
        ok = beginWaveSlice(handle, W1_FIND_ANSWERS, 0, orig_count as u32, meta[..]) &&
            s1ExecWave(module, p, f, exported[..], shards, pending_unused, my_order, saved_flags, saved_needed, saved_req_steps, saved_map, handle, 0, W1_FIND_ANSWERS, 0, meta[..]) &&
            squid_native::cstage_wait_wave(handle, leader_pids[0], leaders as u32);
        if ok {
            var waiting: i64[>..<] = [];
            for index in 0..orig_count {
                if !cand[index] { continue; }
                var ans_kind: u32 = 0;
                let _ = squid_native::cstage_get_meta(handle, index as u32, ans_kind);
                if ans_kind == 2 { p.known[index].answers = unused::Answers.yes; }
                else if ans_kind == 1 { waiting.push(index); }
            }
            unused::finishAnswers(module, p, waiting[..]);
        }
    }

    // --- Wave 1g: unused::run main 0..orig_count ---
    if ok {
        for function in module.functions { p.may_copy += function.body.len; }
        p.may_copy = p.may_copy / unused::copied_part + unused::copied_bytes;
        meta.clear();
        packKnown(meta, p.known[..]);
        ok = beginWaveSlice(handle, W1_UNUSED_ANALYZE_MAIN, 0, orig_count as u32, meta[..]) &&
            s1ExecWave(module, p, f, exported[..], shards, pending_unused, my_order, saved_flags, saved_needed, saved_req_steps, saved_map, handle, 0, W1_UNUSED_ANALYZE_MAIN, 0, meta[..]) &&
            squid_native::cstage_wait_wave(handle, leader_pids[0], leaders as u32);
        if ok {
            var resolved: unused::ResolvedCallee[>..<] = [];
            var reemit: ReemitItem[>..<] = [];
            for index in 0..orig_count {
                var flags: u32 = 0;
                let len = squid_native::cstage_get_meta(handle, index as u32, flags);
                if flags == 0 { continue; }
                if !readSlot(handle, index as u32, len, buf) { ok = false; break; }
                if flags == 1 {
                    bodies[index] = wasm::own(module, buf[..]);
                } else if flags == 2 {
                    let rs, rl = resolveCopyReqs(module, p, buf[..], resolved);
                    let all = unused::allOf(module.signatures[module.functions[index].signature].results.len);
                    reemit.push(ReemitItem { target: index, function: index, needed: all, asked: unused::Asked {}, start: rs, len: rl });
                }
            }
            if ok && reemit.len != 0 {
                packReemitMeta(reemit[..], resolved[..], meta);
                ok = beginWaveSlice(handle, W1_UNUSED_REEMIT_MAIN, 0, reemit.len as u32, meta[..]) &&
                    s1ExecWave(module, p, f, exported[..], shards, pending_unused, my_order, saved_flags, saved_needed, saved_req_steps, saved_map, handle, 0, W1_UNUSED_REEMIT_MAIN, 0, meta[..]) &&
                    squid_native::cstage_wait_wave(handle, leader_pids[0], leaders as u32);
                if ok {
                    for item, item_idx in reemit {
                        var flags: u32 = 0;
                        let len = squid_native::cstage_get_meta(handle, item_idx as u32, flags);
                        if flags == 0 { continue; }
                        if !readSlot(handle, item_idx as u32, len, buf) { ok = false; break; }
                        bodies[item.target] = wasm::own(module, buf[..]);
                    }
                }
            }
        }
    }

    // --- Wave 1h: unused::run copy waves ---
    var next: i64 = 0;
    while ok && next < p.copies.len {
        let wave_start = next;
        let wave_end = p.copies.len;
        let wave_len = wave_end - wave_start;
        if wave_len < 16 || (wave_len as u32) > max_items {
            while next < wave_end {
                let copy = p.copies[next];
                next += 1;
                p.asked = copy.asked;
                let is_narrow = unused::narrow(module, p, copy.function, copy.needed);
                if !is_narrow { unused::callWhole(module, p, copy.function, copy.needed); }
                wasm::setBody(module, copy.index, p.out[..]);
                if is_narrow { applyWithoutGiven(module, p, bodies, copy, givebacks); }
            }
            continue;
        }
        meta.clear();
        packU32(meta, wave_len as! u32);
        for slot in 0..wave_len {
            let copy = p.copies[wave_start + slot];
            packU32(meta, copy.function as! u32);
            packU64(meta, copy.needed);
            meta.push(copy.asked.count as! u8);
            for k in 0..4 { packU32(meta, copy.asked.values[k]); }
        }
        ok = beginWaveSlice(handle, W1_UNUSED_ANALYZE_WAVE, 0, wave_len as u32, meta[..]) &&
            s1ExecWave(module, p, f, exported[..], shards, pending_unused, my_order, saved_flags, saved_needed, saved_req_steps, saved_map, handle, 0, W1_UNUSED_ANALYZE_WAVE, 0, meta[..]) &&
            squid_native::cstage_wait_wave(handle, leader_pids[0], leaders as u32);
        if !ok { break; }
        var resolved: unused::ResolvedCallee[>..<] = [];
        var reemit: ReemitItem[>..<] = [];
        for slot in 0..wave_len {
            let copy = p.copies[wave_start + slot];
            var flags: u32 = 0;
            let len = squid_native::cstage_get_meta(handle, slot as u32, flags);
            if !readSlot(handle, slot as u32, len, buf) { ok = false; break; }
            if flags == 1 {
                wasm::setBody(module, copy.index, buf[..]);
                applyWithoutGiven(module, p, bodies, copy, givebacks);
            } else if flags == 2 {
                let rs, rl = resolveCopyReqs(module, p, buf[..], resolved);
                applyWithoutGiven(module, p, bodies, copy, givebacks);
                reemit.push(ReemitItem { target: copy.index as i64, function: copy.function, needed: copy.needed, asked: copy.asked, start: rs, len: rl });
            } else {
                unused::callWhole(module, p, copy.function, copy.needed);
                wasm::setBody(module, copy.index, p.out[..]);
            }
        }
        if ok && reemit.len != 0 {
            packReemitMeta(reemit[..], resolved[..], meta);
            ok = beginWaveSlice(handle, W1_UNUSED_REEMIT_WAVE, 0, reemit.len as u32, meta[..]) &&
                s1ExecWave(module, p, f, exported[..], shards, pending_unused, my_order, saved_flags, saved_needed, saved_req_steps, saved_map, handle, 0, W1_UNUSED_REEMIT_WAVE, 0, meta[..]) &&
                squid_native::cstage_wait_wave(handle, leader_pids[0], leaders as u32);
            if ok {
                for item, item_idx in reemit {
                    var flags: u32 = 0;
                    let len = squid_native::cstage_get_meta(handle, item_idx as u32, flags);
                    if flags == 0 { continue; }
                    if !readSlot(handle, item_idx as u32, len, buf) { ok = false; break; }
                    wasm::setBody(module, item.target as! u32, buf[..]);
                }
            }
        }
        next = wave_end;
    }

    if ok {
        for body, index in bodies { module.functions[index].body = body; }
        done_unused = true;
    }

    // --- Wave 1i: known_cases ---
    let new_count = module.functions.len;
    var shortened: bool[>..<] = [];
    var any_shortened = false;
    if ok {
        shortened.resize(new_count, false);
        meta.clear();
        packU32(meta, givebacks.len as! u32);
        for idx in givebacks {
            let b = wasm::text(module, module.functions[idx].body);
            packU32(meta, idx as! u32);
            packU32(meta, b.len as! u32);
            meta.append(b);
        }
        ok = beginWaveSlice(handle, W1_KNOWN_CASES, 0, orig_count as u32, meta[..]) &&
            s1ExecWave(module, p, f, exported[..], shards, pending_unused, my_order, saved_flags, saved_needed, saved_req_steps, saved_map, handle, 0, W1_KNOWN_CASES, 0, meta[..]) &&
            squid_native::cstage_wait_wave(handle, leader_pids[0], leaders as u32);
        if ok {
            for index in 0..orig_count {
                var flags: u32 = 0;
                let len = squid_native::cstage_get_meta(handle, index as u32, flags);
                if flags == 0 { continue; }
                if !readSlot(handle, index as u32, len, buf) { ok = false; break; }
                wasm::setBody(module, (module.imports.len + index) as! u32, buf[..]);
                module.functions[index].separate = false;
                shortened[index] = true;
                any_shortened = true;
            }
            if ok {
                var kc = known_cases::Runner {};
                var out: u8[>..<] = [];
                for index in orig_count..new_count {
                    if !known_cases::tryFunction(module, p, kc, index, out) { continue; }
                    wasm::setBody(module, (module.imports.len + index) as! u32, out[..]);
                    module.functions[index].separate = false;
                    shortened[index] = true;
                    any_shortened = true;
                }
            }
        }
    }

    // --- Wave 1j + 1k: inlineSelected + cleanSelected (only if any_shortened) ---
    if ok && any_shortened {
        var inlined_into: bool[>..<] = [];
        inlined_into.resize(new_count, false);
        meta.clear();
        let new_t = module.types.len - orig_types_len;
        packU32(meta, new_t as! u32);
        if new_t > 0 { meta.append(module.types[orig_types_len..module.types.len]); }
        let new_s = module.signatures.len - orig_sigs_len;
        packU32(meta, new_s as! u32);
        for i in orig_sigs_len..module.signatures.len {
            let sig = module.signatures[i];
            packU32(meta, sig.params.start as! u32);
            packU32(meta, sig.params.len as! u32);
            packU32(meta, sig.results.start as! u32);
            packU32(meta, sig.results.len as! u32);
        }
        packU32(meta, (new_count - orig_count) as! u32);
        for i in orig_count..new_count {
            packU32(meta, module.functions[i].signature);
            meta.push(if module.functions[i].separate { 1 } else { 0 });
        }
        packBoolVec(meta, shortened[..]);
        var sc: u32 = 0;
        for flag in shortened { if flag { sc += 1; } }
        packU32(meta, sc);
        for flag, idx in shortened {
            if !flag { continue; }
            let b = wasm::text(module, module.functions[idx].body);
            packU32(meta, idx as! u32);
            packU32(meta, b.len as! u32);
            meta.append(b);
        }
        ok = beginWaveSlice(handle, W1_INLINE_SELECTED, 0, orig_count as u32, meta[..]) &&
            s1ExecWave(module, p, f, exported[..], shards, pending_unused, my_order, saved_flags, saved_needed, saved_req_steps, saved_map, handle, 0, W1_INLINE_SELECTED, 0, meta[..]) &&
            squid_native::cstage_wait_wave(handle, leader_pids[0], leaders as u32);
        if ok {
            for index in 0..orig_count {
                var flags: u32 = 0;
                let len = squid_native::cstage_get_meta(handle, index as u32, flags);
                if flags == 0 { continue; }
                if !readSlot(handle, index as u32, len, buf) { ok = false; break; }
                module.functions[index].body = wasm::own(module, buf[..]);
                inlined_into[index] = true;
            }
            if ok && new_count > orig_count {
                var inliner = wasm::Inliner {};
                inliner.small.resize(new_count, wasm::SmallFunction {});
                inliner.only.append(shortened[..]);
                var exp_ext: bool[>..<] = [];
                exp_ext.append(exported[..]);
                exp_ext.resize(new_count, false);
                var body: u8[>..<] = [];
                var staged: PendingBody[>..<] = [];
                for index in orig_count..new_count {
                    let changed, first = wasm::inlineOne(module, inliner, exp_ext[..], index, body);
                    if !changed { continue; }
                    staged.push(PendingBody { idx: index, body: wasm::own(module, body[first..]) });
                    inlined_into[index] = true;
                }
                for item in staged { module.functions[item.idx].body = item.body; }
            }
        }
        if ok {
            var any_inlined = false;
            for flag in inlined_into { if flag { any_inlined = true; break; } }
            if any_inlined {
                unused::addSummaries(module, p);
                var missing: bool[>..<] = [];
                missing.resize(orig_count, false);
                var miss_n: i64 = 0;
                for index in 0..orig_count {
                    let func = module.functions[index];
                    if !unused::current(p, index, func.body) {
                        if func.body.len == 0 { unused::summarize(module, p, index, false); }
                        else { missing[index] = true; miss_n += 1; }
                    }
                }
                if miss_n > 0 {
                    meta.clear();
                    packBoolVec(meta, missing[..]);
                    ok = beginWaveSlice(handle, W1_FIND_PURE, 0, orig_count as u32, meta[..]) &&
                        s1ExecWave(module, p, f, exported[..], shards, pending_unused, my_order, saved_flags, saved_needed, saved_req_steps, saved_map, handle, 0, W1_FIND_PURE, 0, meta[..]) &&
                        squid_native::cstage_wait_wave(handle, leader_pids[0], leaders as u32);
                    if ok {
                        for index in 0..orig_count {
                            if !missing[index] { continue; }
                            var flags: u32 = 0;
                            let len = squid_native::cstage_get_meta(handle, index as u32, flags);
                            if (flags & 1) == 0 || !readSlot(handle, index as u32, len, buf) { ok = false; break; }
                            var at: i64 = 0;
                            let nc = unpackU32(buf[..], at) as i64;
                            let ng = unpackU32(buf[..], at) as i64;
                            let fc = p.called.len;
                            for _ in 0..nc { p.called.push(unpackU32(buf[..], at)); }
                            let fg = p.written_globals.len;
                            for _ in 0..ng { p.written_globals.push(unpackU32(buf[..], at)); }
                            p.summaries[index] = unused::Summary {
                                body: module.functions[index].body,
                                first: fc, end: p.called.len,
                                readable: (flags & 2) != 0, acts: (flags & 4) != 0, writes_memory: (flags & 8) != 0, touches_table: (flags & 16) != 0,
                                first_global: fg, end_global: p.written_globals.len, ..
                            };
                        }
                    }
                }
                if ok {
                    for index in orig_count..new_count {
                        let func = module.functions[index];
                        if !unused::current(p, index, func.body) {
                            let readable = func.body.len != 0 && unused::read(module, p, index);
                            unused::summarize(module, p, index, readable);
                        }
                    }
                    unused::finishPure(module, p);
                    meta.clear();
                    packKnown(meta, p.known[..]);
                    packBoolVec(meta, inlined_into[..orig_count]);
                    ok = beginWaveSlice(handle, W1_CLEAN_SELECTED, 0, orig_count as u32, meta[..]) &&
                        s1ExecWave(module, p, f, exported[..], shards, pending_unused, my_order, saved_flags, saved_needed, saved_req_steps, saved_map, handle, 0, W1_CLEAN_SELECTED, 0, meta[..]) &&
                        squid_native::cstage_wait_wave(handle, leader_pids[0], leaders as u32);
                    if ok {
                        for index in 0..orig_count {
                            if !inlined_into[index] { continue; }
                            var flags: u32 = 0;
                            let len = squid_native::cstage_get_meta(handle, index as u32, flags);
                            if flags == 0 { continue; }
                            if !readSlot(handle, index as u32, len, buf) { ok = false; break; }
                            module.functions[index].body = wasm::own(module, buf[..]);
                        }
                        if ok {
                            p.asked = unused::Asked {};
                            for index in orig_count..new_count {
                                if !inlined_into[index] || module.functions[index].body.len == 0 { continue; }
                                let all = unused::allOf(module.signatures[module.functions[index].signature].results.len);
                                if unused::narrowNoCopies(module, p, index, all) {
                                    module.functions[index].body = wasm::own(module, p.out[..]);
                                }
                            }
                        }
                    }
                }
            }
        }
        if ok { done_kc = true; }
    } else if ok {
        done_kc = true;
    }

    // --- Wave 1l: parallel prune1 scan (uses workers' exact post-Stage-1 bodies!) ---
    var all_refs: prune::Reference[>..<] = [];
    var all_ranges: wasm::Range[>..<] = [];
    var scanned_ok: bool[>..<] = [];
    if ok {
        meta.clear();
        ok = beginWaveSlice(handle, W1_PRUNE_SCAN, 0, orig_count as u32, meta[..]) &&
            s1ExecWave(module, p, f, exported[..], shards, pending_unused, my_order, saved_flags, saved_needed, saved_req_steps, saved_map, handle, 0, W1_PRUNE_SCAN, 0, meta[..]) &&
            squid_native::cstage_wait_wave(handle, leader_pids[0], leaders as u32);
        if ok {
            all_ranges.resize(new_count, wasm::Range {});
            scanned_ok.resize(new_count, false);
            for index in 0..orig_count {
                var flags: u32 = 0;
                let len = squid_native::cstage_get_meta(handle, index as u32, flags);
                if flags == 0 { continue; }
                if !readSlot(handle, index as u32, len, buf) { ok = false; break; }
                var at: i64 = 0;
                let n = unpackU32(buf[..], at) as i64;
                let first = all_refs.len;
                for _ in 0..n {
                    let s = unpackU32(buf[..], at) as i64;
                    let e = unpackU32(buf[..], at) as i64;
                    let tgt = unpackU32(buf[..], at);
                    all_refs.push(prune::Reference { start: s, end: e, target: tgt });
                }
                all_ranges[index] = wasm::Range { first, n };
                scanned_ok[index] = true;
            }
            if ok {
                for index in orig_count..new_count {
                    let first = all_refs.len;
                    let code = wasm::text(module, module.functions[index].body);
                    if prune::scanOnly(code, all_refs) {
                        all_ranges[index] = wasm::Range { first, all_refs.len - first };
                        scanned_ok[index] = true;
                    }
                }
            }
        }
    }

    if ok { squid_native::cstage_stop(handle); }
    else { squid_native::cstage_fail(handle); }
    let _ = joinChildren(leader_pids[..], leaders, ok);
    squid_native::cstage_close(handle);
    p.keeps_bodies = saved_keeps;

    if ok {
        prune::finishFromRefs(module, all_refs[..], all_ranges[..], scanned_ok[..]);
        done_prune = true;
    }

    if !ok {
        if !done_inline_all { wasm::inlineAll(module); }
        if !done_given {
            p.given.clear();
            p.sources.clear();
            p.first_source.clear();
            given::run(module, p);
        }
        if !done_unused {
            p.copies.clear();
            p.copied = 0;
            p.may_copy = 0;
            unused::run(module, p);
        }
        if !done_kc {
            var sh: bool[>..<] = [];
            if known_cases::run(module, p, sh) {
                var inl: bool[>..<] = [];
                wasm::inlineSelected(module, sh[..], inl);
                unused::cleanSelected(module, p, inl[..]);
            }
        }
        if !done_prune { prune::run(module); }
    }
}

// =========================================================================
// STAGE 2: Persistent pool for `remembered1 -> sure -> cleanSel_trust ->
//          remembered2 -> unread` (all passes share warm sharded `p.kept`!)
// =========================================================================

fn packSureMeta(c: const sure::Checker&, out: u8[>..<]&) {
    packU32(out, c.arrays.len as! u32);
    for a in c.arrays { packU64(out, a); }
    packBoolVec(out, c.release[..]);
    packBoolVec(out, c.invalidates_all[..]);
    packBoolVec(out, c.table_invalidates_sig[..]);
    packBoolVec(out, c.table_releases_sig[..]);
    packBoolVec(out, c.opens[..]);
    packU32(out, c.rt_release);
    packU32(out, c.rt_compact);
    out.push(if c.has_free_persistent { 1 } else { 0 });
    packU32(out, c.check);
    packU32(out, c.par_enter);
}

fn unpackSureMeta(buf: const u8[:], at: i64&, c: sure::Checker&) {
    let na = unpackU32(buf, at) as i64;
    c.arrays.clear();
    for _ in 0..na { c.arrays.push(unpackU64(buf, at)); }
    unpackBoolVec(buf, at, c.release);
    unpackBoolVec(buf, at, c.invalidates_all);
    unpackBoolVec(buf, at, c.table_invalidates_sig);
    unpackBoolVec(buf, at, c.table_releases_sig);
    unpackBoolVec(buf, at, c.opens);
    c.rt_release = unpackU32(buf, at);
    c.rt_compact = unpackU32(buf, at);
    c.has_free_persistent = buf[at] != 0;
    at += 1;
    c.check = unpackU32(buf, at);
    c.par_enter = unpackU32(buf, at);
}

fn packRememberedMeta(m: const remembered::Memory&, out: u8[>..<]&) {
    packBoolVec(out, m.reads_only[..]);
    packBoolVec(out, m.table_reads_only[..]);
    packBoolVec(out, m.release[..]);
    packBoolVec(out, m.table_releases[..]);
    packBoolVec(out, m.writes_table[..]);
    packBoolVec(out, m.table_writes_table[..]);
    packBoolVec(out, m.writes_alloc[..]);
    packBoolVec(out, m.table_writes_alloc[..]);
    packBoolVec(out, m.invalidates_fixed[..]);
    packBoolVec(out, m.table_invalidates_fixed[..]);
    packU32(out, m.rt_release);
    packU32(out, m.rt_compact);
    packU32(out, m.stacks.owner_top);
    packU32(out, m.stacks.stack_pointer);
    packU32(out, m.stacks.escape_min_slot);
    packU32(out, m.total as! u32);
    packU32(out, m.gcount as! u32);
    packU32(out, m.gwords as! u32);
    packBoolVec(out, m.mutable_global[..]);
    packBoolVec(out, m.is_env_global[..]);
    packU32(out, m.writes_global.len as! u32);
    for w in m.writes_global { packU64(out, w); }
    packU32(out, m.check);
    packU32(out, m.push);
    packU32(out, m.push_grow);
    packU32(out, m.open);
    packU32(out, m.open_heap);
    packU32(out, m.open_array);
    packU32(out, m.open_filled);
    packU32(out, m.create_empty);
    packU32(out, m.stack_alloc);
}

fn unpackRememberedMeta(buf: const u8[:], at: i64&, m: remembered::Memory&) {
    unpackBoolVec(buf, at, m.reads_only);
    unpackBoolVec(buf, at, m.table_reads_only);
    unpackBoolVec(buf, at, m.release);
    unpackBoolVec(buf, at, m.table_releases);
    unpackBoolVec(buf, at, m.writes_table);
    unpackBoolVec(buf, at, m.table_writes_table);
    unpackBoolVec(buf, at, m.writes_alloc);
    unpackBoolVec(buf, at, m.table_writes_alloc);
    unpackBoolVec(buf, at, m.invalidates_fixed);
    unpackBoolVec(buf, at, m.table_invalidates_fixed);
    m.rt_release = unpackU32(buf, at);
    m.rt_compact = unpackU32(buf, at);
    m.stacks.owner_top = unpackU32(buf, at);
    m.stacks.stack_pointer = unpackU32(buf, at);
    m.stacks.escape_min_slot = unpackU32(buf, at);
    m.total = unpackU32(buf, at) as i64;
    m.gcount = unpackU32(buf, at) as i64;
    m.gwords = unpackU32(buf, at) as i64;
    unpackBoolVec(buf, at, m.mutable_global);
    unpackBoolVec(buf, at, m.is_env_global);
    let nw = unpackU32(buf, at) as i64;
    m.writes_global.clear();
    for _ in 0..nw { m.writes_global.push(unpackU64(buf, at)); }
    m.used_globals.clear(); m.used_globals.resize(m.gwords, 0);
    m.dirty_globals.clear(); m.dirty_globals.resize(m.gwords, 0);
    m.check = unpackU32(buf, at);
    m.push = unpackU32(buf, at);
    m.push_grow = unpackU32(buf, at);
    m.open = unpackU32(buf, at);
    m.open_heap = unpackU32(buf, at);
    m.open_array = unpackU32(buf, at);
    m.open_filled = unpackU32(buf, at);
    m.create_empty = unpackU32(buf, at);
    m.stack_alloc = unpackU32(buf, at);
}

fn s2ExecWave(module: wasm::Module&, p: unused::Pass&, shards: const Shards&, handle: u64, lane: u32, kind: u32, arg: u32, meta_buf: const u8[:], mem: remembered::Memory&, chk: sure::Checker&, ur: unread::Finder&) -> bool {
    let my_start = shards.starts[lane as i64];
    let my_end = shards.starts[lane as i64 + 1];
    var at: i64 = 0;
    applySigDelta(module, lane, meta_buf, at);
    if kind == W2_EFFECT_BODIES {
        while at < meta_buf.len {
            let idx = unpackU32(meta_buf, at);
            let len = unpackU32(meta_buf, at) as i64;
            module.functions[idx].body = wasm::own(module, meta_buf[at..at + len]);
            at += len;
        }
        return true;
    }
    if kind == W2_FIND_RELEASES {
        var missing: bool[>..<] = [];
        unpackBoolVec(meta_buf, at, missing);
        if lane != 0 { unpackSureMeta(meta_buf, at, chk); }
        var called_out: u32[>..<] = [];
        var globals_out: u32[>..<] = [];
        var pkt: u8[>..<] = [];
        for pos in my_start..my_end {
            let idx = shards.funcs[pos] as i64;
            if !missing[idx] { continue; }
            let ok, readable, made, inv = sure::analyzeReleaseOne(module, p, chk, idx, called_out, globals_out);
            var flags: u32 = 1;
            if ok { flags |= 2; }
            if readable { flags |= 4; }
            if made.acts { flags |= 8; }
            if made.writes_memory { flags |= 16; }
            if inv { flags |= 32; }
            if made.touches_table { flags |= 64; }
            pkt.clear();
            packU32(pkt, called_out.len as! u32);
            packU32(pkt, globals_out.len as! u32);
            for v in called_out { packU32(pkt, v); }
            for v in globals_out { packU32(pkt, v); }
            if !putSlice(handle, lane, idx as! u32, flags, pkt[..]) { return false; }
        }
        return true;
    }
    if kind == W2_REMEMBERED {
        if lane != 0 { unpackRememberedMeta(meta_buf, at, mem); }
        let use_addresses = arg != 0;
        for pos in my_start..my_end {
            let idx = shards.funcs[pos] as i64;
            if remembered::rewriteFunction(module, p, mem, idx, use_addresses) {
                if lane != 0 { module.functions[idx].body = wasm::own(module, mem.out[..]); }
                if !putSlice(handle, lane, idx as! u32, 1, mem.out[..]) { return false; }
            }
        }
        return true;
    }
    if kind == W2_SURE {
        if lane != 0 { unpackSureMeta(meta_buf, at, chk); }
        for pos in my_start..my_end {
            let idx = shards.funcs[pos] as i64;
            if sure::rewriteFunction(module, p, chk, idx) {
                if lane != 0 { module.functions[idx].body = wasm::own(module, chk.out[..]); }
                if !putSlice(handle, lane, idx as! u32, 1, chk.out[..]) { return false; }
            }
        }
        return true;
    }
    if kind == W2_FIND_PURE {
        var missing: bool[>..<] = [];
        unpackBoolVec(meta_buf, at, missing);
        var called_out: u32[>..<] = [];
        var globals_out: u32[>..<] = [];
        var pkt: u8[>..<] = [];
        for pos in my_start..my_end {
            let idx = shards.funcs[pos] as i64;
            if !missing[idx] { continue; }
            let readable = unused::read(module, p, idx);
            let made = unused::summarizeOnly(module, p, readable, called_out, globals_out);
            var flags: u32 = 1;
            if readable { flags |= 2; }
            if made.acts { flags |= 4; }
            if made.writes_memory { flags |= 8; }
            if made.touches_table { flags |= 16; }
            pkt.clear();
            packU32(pkt, called_out.len as! u32);
            packU32(pkt, globals_out.len as! u32);
            for v in called_out { packU32(pkt, v); }
            for v in globals_out { packU32(pkt, v); }
            if !putSlice(handle, lane, idx as! u32, flags, pkt[..]) { return false; }
        }
        return true;
    }
    if kind == W2_CLEAN_SELECTED {
        if lane != 0 { unpackKnown(meta_buf, at, p.known); }
        else { let n = unpackU32(meta_buf, at) as i64; at += n; }
        var selected: bool[>..<] = [];
        unpackBoolVec(meta_buf, at, selected);
        p.asked = unused::Asked {};
        for pos in my_start..my_end {
            let idx = shards.funcs[pos] as i64;
            if idx >= selected.len || !selected[idx] { continue; }
            let all = unused::allOf(module.signatures[module.functions[idx].signature].results.len);
            if unused::narrowNoCopies(module, p, idx, all) {
                if lane != 0 { module.functions[idx].body = wasm::own(module, p.out[..]); }
                if !putSlice(handle, lane, idx as! u32, 1, p.out[..]) { return false; }
            }
        }
        return true;
    }
    if kind == W2_UNREAD_ANALYZE {
        if lane != 0 {
            ur = unread::Finder {};
            unread::initRound(module, ur);
        }
        var read_out: u32[>..<] = [];
        var passed_out: u32[>..<] = [];
        var called_out: u32[>..<] = [];
        var pkt: u8[>..<] = [];
        for pos in my_start..my_end {
            let idx = shards.funcs[pos] as i64;
            let ok, readable = unread::analyzeFunction(module, p, ur, idx, read_out, passed_out, called_out);
            var flags: u32 = 1;
            if ok { flags |= 2; }
            if readable { flags |= 4; }
            pkt.clear();
            packU32(pkt, read_out.len as! u32);
            packU32(pkt, passed_out.len as! u32);
            packU32(pkt, called_out.len as! u32);
            for v in read_out { packU32(pkt, v); }
            for v in passed_out { packU32(pkt, v); }
            for v in called_out { packU32(pkt, v); }
            if !putSlice(handle, lane, idx as! u32, flags, pkt[..]) { return false; }
        }
        return true;
    }
    if kind == W2_UNREAD_REWRITE {
        var rewrite_sel: bool[>..<] = [];
        unpackBoolVec(meta_buf, at, rewrite_sel);
        if lane != 0 {
            unpackBoolVec(meta_buf, at, ur.is_read);
            unpackBoolVec(meta_buf, at, ur.is_shorter);
        }
        for pos in my_start..my_end {
            let idx = shards.funcs[pos] as i64;
            if !rewrite_sel[idx] { continue; }
            if unread::rewriteFunction(module, p, ur, idx) {
                if lane != 0 { module.functions[idx].body = wasm::own(module, ur.out[..]); }
                if !putSlice(handle, lane, idx as! u32, 1, ur.out[..]) { return false; }
            }
        }
        return true;
    }
    return false;
}

fn s2WorkerLoop(module: wasm::Module&, p: unused::Pass&, shards: const Shards&, handle: u64, lane: u32) -> bool {
    squid_native::cstage_register(handle, lane);
    p.keeps_bodies = true;
    var mem = remembered::Memory {};
    var chk = sure::Checker {};
    var ur = unread::Finder {};
    var meta_buf: u8[>..<] = [];
    var last_seq: u32 = 0;
    loop {
        var kind: u32 = 0;
        var arg: u32 = 0;
        var items: u32 = 0;
        var meta_len: u64 = 0;
        let seq = squid_native::cstage_worker_wait(handle, last_seq, kind, arg, items, meta_len);
        if seq == 0 { return true; }
        last_seq = seq;
        if !readMetaBuf(handle, meta_len, meta_buf) ||
            !s2ExecWave(module, p, shards, handle, lane, kind, arg, meta_buf[..], mem, chk, ur) {
            squid_native::cstage_fail(handle);
            return false;
        }
        squid_native::cstage_worker_done(handle);
    }
}

struct Stage2 {
    handle: u64 = 0,
    width: i64 = 1,
    leaders: i64 = 0,
    leader_pids: u32[16] = [0; 16],
    shards: Shards = Shards {},
    synced_types: i64 = 0,
    synced_sigs: i64 = 0,
    sigs_dirty: bool = false,
    failed: bool = false
}

fn s2FindReleases(s: Stage2&, module: wasm::Module&, p: unused::Pass&, c: sure::Checker&, mem: remembered::Memory&, ur: unread::Finder&) -> bool {
    sure::findReleasesInit(module, p, c);
    let count = module.functions.len;
    var missing: bool[>..<] = [];
    missing.resize(count, false);
    var miss_n: i64 = 0;
    for function, index in module.functions {
        if function.body.len == 0 { continue; }
        if !p.summaries[index].checked_releases || !unused::current(p, index, function.body) {
            missing[index] = true;
            miss_n += 1;
        }
    }
    if miss_n == 0 {
        sure::findReleasesPropagate(module, p, c);
        return true;
    }
    var meta: u8[>..<] = [];
    packSigDelta(module, s.synced_types, s.synced_sigs, s.sigs_dirty, meta);
    packBoolVec(meta, missing[..]);
    packSureMeta(c, meta);
    let ok = beginWaveSlice(s.handle, W2_FIND_RELEASES, 0, count as u32, meta[..]) &&
        s2ExecWave(module, p, s.shards, s.handle, 0, W2_FIND_RELEASES, 0, meta[..], mem, c, ur) &&
        squid_native::cstage_wait_wave(s.handle, s.leader_pids[0], s.leaders as u32);
    if !ok { s.failed = true; return false; }
    var buf: u8[>..<] = [];
    for index in 0..count {
        if !missing[index] { continue; }
        var flags: u32 = 0;
        let len = squid_native::cstage_get_meta(s.handle, index as u32, flags);
        if (flags & 1) == 0 || !readSlot(s.handle, index as u32, len, buf) { s.failed = true; return false; }
        if (flags & 2) == 0 { return false; }
        var at: i64 = 0;
        let nc = unpackU32(buf[..], at) as i64;
        let ng = unpackU32(buf[..], at) as i64;
        let fc = p.called.len;
        for _ in 0..nc { p.called.push(unpackU32(buf[..], at)); }
        let fg = p.written_globals.len;
        for _ in 0..ng { p.written_globals.push(unpackU32(buf[..], at)); }
        p.summaries[index] = unused::Summary {
            body: module.functions[index].body,
            first: fc, end: p.called.len,
            readable: (flags & 4) != 0, acts: (flags & 8) != 0,
            checked_releases: true, invalidates: (flags & 32) != 0,
            writes_memory: (flags & 16) != 0, touches_table: (flags & 64) != 0,
            first_global: fg, end_global: p.written_globals.len
        };
    }
    sure::findReleasesPropagate(module, p, c);
    return true;
}

fn s2Remembered(s: Stage2&, module: wasm::Module&, p: unused::Pass&, use_addresses: bool, stacks: remembered::Stacks) {
    if rt::flatOwners() == 0 { return; }
    var mem = remembered::Memory { stacks: stacks, .. };
    var chk = sure::Checker {};
    var ur = unread::Finder {};
    if !s2FindReleases(s, module, p, chk, mem, ur) { return; }
    remembered::prepareAfterReleases(module, p, chk, mem);
    let count = module.functions.len;
    var meta: u8[>..<] = [];
    packSigDelta(module, s.synced_types, s.synced_sigs, s.sigs_dirty, meta);
    packRememberedMeta(mem, meta);
    let arg: u32 = if use_addresses { 1 } else { 0 };
    let ok = beginWaveSlice(s.handle, W2_REMEMBERED, arg, count as u32, meta[..]) &&
        s2ExecWave(module, p, s.shards, s.handle, 0, W2_REMEMBERED, arg, meta[..], mem, chk, ur) &&
        squid_native::cstage_wait_wave(s.handle, s.leader_pids[0], s.leaders as u32);
    if !ok { s.failed = true; return; }
    var buf: u8[>..<] = [];
    for index in 0..count {
        var flags: u32 = 0;
        let len = squid_native::cstage_get_meta(s.handle, index as u32, flags);
        if flags == 0 { continue; }
        if !readSlot(s.handle, index as u32, len, buf) { s.failed = true; return; }
        module.functions[index].body = wasm::own(module, buf[..]);
    }
}

fn s2Sure(s: Stage2&, module: wasm::Module&, p: unused::Pass&) {
    if rt::flatOwners() == 0 { return; }
    var mem = remembered::Memory {};
    var chk = sure::Checker {};
    var ur = unread::Finder {};
    sure::chooseInit(module, chk);
    if !s2FindReleases(s, module, p, chk, mem, ur) { return; }
    if !sure::chooseFinish(module, chk) { return; }
    let count = module.functions.len;
    var meta: u8[>..<] = [];
    packSigDelta(module, s.synced_types, s.synced_sigs, s.sigs_dirty, meta);
    packSureMeta(chk, meta);
    let ok = beginWaveSlice(s.handle, W2_SURE, 0, count as u32, meta[..]) &&
        s2ExecWave(module, p, s.shards, s.handle, 0, W2_SURE, 0, meta[..], mem, chk, ur) &&
        squid_native::cstage_wait_wave(s.handle, s.leader_pids[0], s.leaders as u32);
    if !ok { s.failed = true; return; }
    var buf: u8[>..<] = [];
    for index in 0..count {
        var flags: u32 = 0;
        let len = squid_native::cstage_get_meta(s.handle, index as u32, flags);
        if flags == 0 { continue; }
        if !readSlot(s.handle, index as u32, len, buf) { s.failed = true; return; }
        module.functions[index].body = wasm::own(module, buf[..]);
    }
    sure::applySignatures(module, chk);
    s.sigs_dirty = true;
}

fn s2CleanSelected(s: Stage2&, module: wasm::Module&, p: unused::Pass&, selected: const bool[:]) {
    var any = false;
    for flag in selected { if flag { any = true; break; } }
    if !any { return; }
    let count = module.functions.len;
    unused::addSummaries(module, p);
    var missing: bool[>..<] = [];
    missing.resize(count, false);
    var miss_n: i64 = 0;
    for function, index in module.functions {
        if !unused::current(p, index, function.body) {
            if function.body.len == 0 { unused::summarize(module, p, index, false); }
            else { missing[index] = true; miss_n += 1; }
        }
    }
    var mem = remembered::Memory {};
    var chk = sure::Checker {};
    var ur = unread::Finder {};
    var meta: u8[>..<] = [];
    var buf: u8[>..<] = [];
    if miss_n > 0 {
        packSigDelta(module, s.synced_types, s.synced_sigs, s.sigs_dirty, meta);
        packBoolVec(meta, missing[..]);
        let ok = beginWaveSlice(s.handle, W2_FIND_PURE, 0, count as u32, meta[..]) &&
            s2ExecWave(module, p, s.shards, s.handle, 0, W2_FIND_PURE, 0, meta[..], mem, chk, ur) &&
            squid_native::cstage_wait_wave(s.handle, s.leader_pids[0], s.leaders as u32);
        if !ok { s.failed = true; return; }
        for index in 0..count {
            if !missing[index] { continue; }
            var flags: u32 = 0;
            let len = squid_native::cstage_get_meta(s.handle, index as u32, flags);
            if (flags & 1) == 0 || !readSlot(s.handle, index as u32, len, buf) { s.failed = true; return; }
            var at: i64 = 0;
            let nc = unpackU32(buf[..], at) as i64;
            let ng = unpackU32(buf[..], at) as i64;
            let fc = p.called.len;
            for _ in 0..nc { p.called.push(unpackU32(buf[..], at)); }
            let fg = p.written_globals.len;
            for _ in 0..ng { p.written_globals.push(unpackU32(buf[..], at)); }
            p.summaries[index] = unused::Summary {
                body: module.functions[index].body,
                first: fc, end: p.called.len,
                readable: (flags & 2) != 0, acts: (flags & 4) != 0, writes_memory: (flags & 8) != 0, touches_table: (flags & 16) != 0,
                first_global: fg, end_global: p.written_globals.len, ..
            };
        }
    }
    unused::finishPure(module, p);
    meta.clear();
    packSigDelta(module, s.synced_types, s.synced_sigs, s.sigs_dirty, meta);
    packKnown(meta, p.known[..]);
    packBoolVec(meta, selected);
    let ok2 = beginWaveSlice(s.handle, W2_CLEAN_SELECTED, 0, count as u32, meta[..]) &&
        s2ExecWave(module, p, s.shards, s.handle, 0, W2_CLEAN_SELECTED, 0, meta[..], mem, chk, ur) &&
        squid_native::cstage_wait_wave(s.handle, s.leader_pids[0], s.leaders as u32);
    if !ok2 { s.failed = true; return; }
    for index in 0..count {
        if index >= selected.len || !selected[index] { continue; }
        var flags: u32 = 0;
        let len = squid_native::cstage_get_meta(s.handle, index as u32, flags);
        if flags == 0 { continue; }
        if !readSlot(s.handle, index as u32, len, buf) { s.failed = true; return; }
        module.functions[index].body = wasm::own(module, buf[..]);
    }
}

fn s2UnreadRound(s: Stage2&, module: wasm::Module&, p: unused::Pass&) -> bool {
    let count = module.functions.len;
    var ur = unread::Finder {};
    unread::initRound(module, ur);
    var init_waiting: u32[>..<] = [];
    init_waiting.append(ur.waiting[..]);
    var mem = remembered::Memory {};
    var chk = sure::Checker {};
    var meta: u8[>..<] = [];
    packSigDelta(module, s.synced_types, s.synced_sigs, s.sigs_dirty, meta);
    let ok = beginWaveSlice(s.handle, W2_UNREAD_ANALYZE, 0, count as u32, meta[..]) &&
        s2ExecWave(module, p, s.shards, s.handle, 0, W2_UNREAD_ANALYZE, 0, meta[..], mem, chk, ur) &&
        squid_native::cstage_wait_wave(s.handle, s.leader_pids[0], s.leaders as u32);
    if !ok { s.failed = true; return false; }
    ur.waiting.clear();
    ur.waiting.append(init_waiting[..]);
    ur.called.clear();
    ur.passed.clear();
    var buf: u8[>..<] = [];
    for index in 0..count {
        if module.functions[index].body.len == 0 {
            ur.is_readable[index] = false;
            unread::readAll(module, ur, index);
            ur.called_ends.push(ur.called.len);
            continue;
        }
        var flags: u32 = 0;
        let len = squid_native::cstage_get_meta(s.handle, index as u32, flags);
        if (flags & 1) == 0 || !readSlot(s.handle, index as u32, len, buf) { s.failed = true; return false; }
        if (flags & 2) == 0 { return false; }
        ur.is_readable[index] = (flags & 4) != 0;
        var at: i64 = 0;
        let n_read = unpackU32(buf[..], at) as i64;
        let n_passed = unpackU32(buf[..], at) as i64;
        let n_called = unpackU32(buf[..], at) as i64;
        for _ in 0..n_read { unread::readParam(ur, unpackU32(buf[..], at) as i64); }
        var pi: i64 = 0;
        while pi < n_passed {
            let to = unpackU32(buf[..], at) as i64;
            let from = unpackU32(buf[..], at);
            ur.passed.push(unread::Passed { from: from, next: ur.heads[to] });
            ur.heads[to] = ur.passed.len as! u32;
            pi += 2;
        }
        for _ in 0..n_called { ur.called.push(unpackU32(buf[..], at)); }
        ur.called_ends.push(ur.called.len);
    }
    if !unread::finishAnalysis(module, ur) { return false; }
    var rewrite_sel: bool[>..<] = [];
    rewrite_sel.resize(count, false);
    for index in 0..count { if unread::needsRewrite(ur, index) { rewrite_sel[index] = true; } }
    meta.clear();
    packSigDelta(module, s.synced_types, s.synced_sigs, s.sigs_dirty, meta);
    packBoolVec(meta, rewrite_sel[..]);
    packBoolVec(meta, ur.is_read[..]);
    packBoolVec(meta, ur.is_shorter[..]);
    let ok2 = beginWaveSlice(s.handle, W2_UNREAD_REWRITE, 0, count as u32, meta[..]) &&
        s2ExecWave(module, p, s.shards, s.handle, 0, W2_UNREAD_REWRITE, 0, meta[..], mem, chk, ur) &&
        squid_native::cstage_wait_wave(s.handle, s.leader_pids[0], s.leaders as u32);
    if !ok2 { s.failed = true; return false; }
    var is_changed: bool[>..<] = [];
    is_changed.resize(count, false);
    for index in 0..count {
        if !rewrite_sel[index] { continue; }
        var flags: u32 = 0;
        let len = squid_native::cstage_get_meta(s.handle, index as u32, flags);
        if flags == 0 { continue; }
        if !readSlot(s.handle, index as u32, len, buf) { s.failed = true; return false; }
        module.functions[index].body = wasm::own(module, buf[..]);
        is_changed[index] = true;
    }
    unread::applySignatures(module, ur);
    s.sigs_dirty = true;
    s2CleanSelected(s, module, p, is_changed[..]);
    return !s.failed;
}

// The coordinator inlines across shards after sure has removed the checks.
// Refresh only rewritten bodies before workers summarize them again.
fn syncEffects(s: Stage2&, module: const wasm::Module&, changed: const bool[:]) {
    var meta: u8[>..<] = [];
    packSigDelta(module, s.synced_types, s.synced_sigs, s.sigs_dirty, meta);
    for flag, i in changed {
        if !flag { continue; }
        let body = module.functions[i].body;
        packU32(meta, i as! u32);
        packU32(meta, body.len as! u32);
        meta.append(wasm::text(module, body));
    }
    s.failed = !beginWaveSlice(s.handle, W2_EFFECT_BODIES, 0, module.functions.len as u32, meta[..]) ||
        !squid_native::cstage_wait_wave(s.handle, s.leader_pids[0], s.leaders as u32);
}

fn startStage2(module: wasm::Module&, p: unused::Pass&, s: Stage2&) {
    let width = stageWorkers(module);
    if width <= 1 { return; }
    let count = module.functions.len;
    let handle = squid_native::cstage_open(width as u32, count as u32);
    if handle == 0 { return; }
    let shards = buildShards(module, width);
    s = Stage2 {
        handle: handle,
        width: width,
        leaders: if width >= 4 { 2 } else { width - 1 },
        shards: shards,
        synced_types: module.types.len,
        synced_sigs: module.signatures.len,
        ..
    };
    var spawn_ok = true;
    for li in 0..s.leaders {
        let start_lane = 1 + (li * (width - 1)) / s.leaders;
        let end_lane = 1 + ((li + 1) * (width - 1)) / s.leaders;
        let pid = squid_native::fork_process();
        if pid == 0 {
            squid_phase_profile::installTrace(null);
            var sub_pids: u32[16] = [0; 16];
            var sub_n: i64 = 0;
            var fork_ok = true;
            for sub in (start_lane + 1)..end_lane {
                let spid = squid_native::fork_process();
                if spid == 0 {
                    let ok = s2WorkerLoop(module, p, shards, handle, sub as u32);
                    squid_native::job_exit(if ok { 0 } else { 1 });
                }
                if spid > 0 { sub_pids[sub_n] = spid as u32; sub_n += 1; }
                else { fork_ok = false; break; }
            }
            let own_ok = fork_ok && s2WorkerLoop(module, p, shards, handle, start_lane as u32);
            let all_ok = joinChildren(sub_pids[..], sub_n, own_ok);
            squid_native::job_exit(if all_ok { 0 } else { 1 });
        }
        if pid > 0 { s.leader_pids[li] = pid as u32; }
        else { spawn_ok = false; break; }
    }
    if !spawn_ok { s.failed = true; }
}

// Run the same pass order with or without a pool. If a wave fails,
// finish from the last committed pass on the coordinator.
fn runPostPrunePasses(module: wasm::Module&, p: unused::Pass&, stacks: remembered::Stacks) {
    var s = Stage2 { failed: true, .. };
    startStage2(module, p, s);
    if !s.failed { s2Remembered(s, module, p, true, stacks); }
    if s.failed { remembered::run(module, p, true, stacks); }
    if !s.failed { s2Sure(s, module, p); }
    if s.failed { sure::run(module, p); }
    if wasm::trustOwners() {
        var all: bool[>..<] = [];
        all.resize(module.functions.len, true);
        if !s.failed { s2CleanSelected(s, module, p, all[..]); }
        if s.failed { unused::cleanSelected(module, p, all[..]); }
    }
    var changed: bool[>..<] = [];
    squid_direct_joined::inlineEffects(module, p, changed);
    if !s.failed && changed.len != 0 { syncEffects(s, module, changed[..]); }
    if !s.failed { s2Remembered(s, module, p, false, stacks); }
    if s.failed { remembered::run(module, p, false, stacks); }
    if changed.len != 0 {
        if !s.failed { s2CleanSelected(s, module, p, changed[..]); }
        if s.failed { unused::cleanSelected(module, p, changed[..]); }
    }
    if !s.failed {
        for _ in 0..unread::most_rounds { if !s2UnreadRound(s, module, p) { break; } }
    }
    if s.handle != 0 {
        if s.failed { squid_native::cstage_fail(s.handle); }
        else { squid_native::cstage_stop(s.handle); }
        let _ = joinChildren(s.leader_pids[..], s.leaders, !s.failed);
        squid_native::cstage_close(s.handle);
    }
    if s.failed { unread::run(module, p); }
}
