"""Differential regressions for `sure`, `remembered`, `unused` flat-table checks, and `compactCarries`."""

import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import unittest

from support import HERE, ROOT, cli, generation_checks

DIRECT_TOOLS = ROOT / "compiler-goose/tools"
if str(DIRECT_TOOLS) not in sys.path:
    sys.path.insert(0, str(DIRECT_TOOLS))
import test_direct


IR_HARNESS = r"""
import direct.writer;
import direct.runtime;
import direct.given;
import direct.unused;
import direct.remembered;
import direct.sure;
import std;
namespace wasm = squid_direct_writer;
namespace rt = squid_direct_runtime;
namespace given = squid_direct_given;
namespace unused = squid_direct_unused;
namespace remembered = squid_direct_remembered;
namespace sure = squid_direct_sure;

fn u32c(out: u8[>..<]&, v: i64) { wasm::byte(out, wasm::OP_i32_const); wasm::sleb(out, (v as! u32) as! i32); }
fn lget(out: u8[>..<]&, i: u32) { wasm::localOp(out, wasm::OP_local_get, i); }
fn lset(out: u8[>..<]&, i: u32) { wasm::localOp(out, wasm::OP_local_set, i); }
fn ltee(out: u8[>..<]&, i: u32) { wasm::localOp(out, wasm::OP_local_tee, i); }
fn gget(out: u8[>..<]&, g: u32) { wasm::byte(out, wasm::OP_global_get); wasm::uleb(out, g); }
fn gset(out: u8[>..<]&, g: u32) { wasm::byte(out, wasm::OP_global_set); wasm::uleb(out, g); }
fn callf(out: u8[>..<]&, f: u32) { wasm::byte(out, wasm::OP_call); wasm::uleb(out, f); }
fn load32(out: u8[>..<]&, off: u32) { wasm::byte(out, wasm::OP_i32_load); wasm::byte(out, 2); wasm::uleb(out, off); }

fn emitCheckFlat(out: u8[>..<]&, slot_l: u32, gen_l: u32) {
    lget(out, slot_l);
    load32(out, rt::flat_owner_base + rt::entry_generation);
    lget(out, gen_l);
    wasm::byte(out, wasm::OP_i32_ne);
    wasm::byte(out, wasm::OP_if_);
    wasm::byte(out, 0x40);
    wasm::byte(out, wasm::OP_unreachable_);
    wasm::byte(out, wasm::OP_end);
}

fn finishBody(m: wasm::Module&, f: u32, locals: const u8[:], code: const u8[:]) {
    var body: u8[>..<] = [];
    wasm::uleb(body, locals.len as! u64);
    for k in locals { wasm::byte(body, 1); wasm::byte(body, k); }
    body.append(code);
    wasm::byte(body, wasm::OP_end);
    m.setBody(f, body[..]);
}

// A cycle reaches a release only through its second member. Both kinds
// of tail calls use the fallback reader. Replace one call with another
// of the same size and check that invalidation can disappear and return.
fn checkReleaseGraph() {
    var m = wasm::Module {};
    let sig = m.signature([], []);
    let other = m.signature([wasm::VT_i32], []);
    let a = m.addFunction(sig);
    let b = m.addFunction(sig);
    let release = m.addFunction(sig);
    let safe = m.addFunction(sig);
    let direct = m.addFunction(sig);
    let indirect = m.addFunction(sig);
    let unrelated = m.addFunction(other);
    wasm::setName(m, release, "runtime.free_persistent");
    let slot = wasm::tableSlot(m, a);
    let _ = wasm::tableSlot(m, unrelated);
    finishBody(m, release, [], []);
    finishBody(m, safe, [], []);
    finishBody(m, unrelated, [], []);
    var c: u8[>..<] = [];
    callf(c, b);
    finishBody(m, a, [], c[..]);
    c.clear();
    wasm::byte(c, wasm::OP_return_call); wasm::uleb(c, b);
    finishBody(m, direct, [], c[..]);
    c.clear();
    u32c(c, slot);
    wasm::byte(c, wasm::OP_return_call_indirect); wasm::uleb(c, sig); wasm::uleb(c, 0);
    finishBody(m, indirect, [], c[..]);

    var reader = unused::Pass {};
    for target in [release, safe, release] {
        c.clear();
        callf(c, a);
        callf(c, target);
        finishBody(m, b, [], c[..]);
        var facts = sure::Checker {};
        facts.arrays.resize(m.functions.len, 1);
        let ok = sure::findReleases(m, reader, facts);
        assert(ok);
        for id in [a, b, direct, indirect] { assert(facts.invalidates_all[id] == (target == release)); }
        assert(facts.table_invalidates_sig[sig] == (target == release));
        assert(!facts.table_invalidates_sig[other]);
        assert(facts.arrays[b] == 0 && facts.arrays[direct] == 0 && facts.arrays[indirect] == 0);
    }
}

// Verify global operand decoding in `unused::read`, `readCalls` direct writes
// to `owner_top`, `MarkFrame` early `if` exits, and seeded runtime invalidators.
fn checkInvalidationSoundness() {
    for owner_top_is_zero in [true, false] {
        var m = wasm::Module {};
        let g0 = m.addGlobal(wasm::VT_i32, true, 0);
        let g1 = m.addGlobal(wasm::VT_i32, true, 0);
        let owner_top = if owner_top_is_zero { g0 } else { g1 };
        let other_g = if owner_top_is_zero { g1 } else { g0 };
        let sig_v = m.signature([], []);
        let sig_i = m.signature([wasm::VT_i32], []);

        let release = m.addFunction(sig_i);
        let undo = m.addFunction(sig_v);
        let par_close = m.addFunction(sig_v);
        let reset = m.addFunction(sig_v);
        let noop = m.addFunction(sig_v);
        wasm::setName(m, release, "runtime.release");
        wasm::setName(m, undo, "runtime.undo_rewind");
        wasm::setName(m, par_close, "runtime.par_close");
        wasm::setName(m, reset, "runtime.reset");
        for f in [release, undo, par_close, reset, noop] { finishBody(m, f, [], []); }

        let bad_direct = m.addFunction(sig_v);
        let bad_local = m.addFunction(sig_v);
        let good_local = m.addFunction(sig_v);
        let safe_gset = m.addFunction(sig_v);
        let bad_gset = m.addFunction(sig_v);
        let unreadable_gset = m.addFunction(sig_v);
        let calls_unreadable = m.addFunction(sig_v);
        let if_early_exit = m.addFunction(sig_i);
        let calls_undo = m.addFunction(sig_v);
        let calls_par_close = m.addFunction(sig_v);
        let calls_reset = m.addFunction(sig_v);

        var c: u8[>..<] = [];
        gget(c, other_g); callf(c, release);
        finishBody(m, bad_direct, [], c[..]);

        c.clear();
        gget(c, other_g); lset(c, 0); lget(c, 0); callf(c, release);
        finishBody(m, bad_local, [wasm::VT_i32], c[..]);

        c.clear();
        gget(c, owner_top); lset(c, 0); lget(c, 0); callf(c, release);
        finishBody(m, good_local, [wasm::VT_i32], c[..]);

        c.clear();
        u32c(c, 1); gset(c, other_g);
        finishBody(m, safe_gset, [], c[..]);

        c.clear();
        u32c(c, 0); gset(c, owner_top);
        finishBody(m, bad_gset, [], c[..]);

        c.clear();
        u32c(c, 0); gset(c, owner_top);
        wasm::byte(c, wasm::OP_return_call); wasm::uleb(c, noop);
        finishBody(m, unreadable_gset, [], c[..]);

        c.clear();
        callf(c, unreadable_gset);
        finishBody(m, calls_unreadable, [], c[..]);

        // Early `br_if 0` out of `if` leaves local 1 uninitialized (0).
        c.clear();
        lget(c, 0);
        wasm::byte(c, wasm::OP_if_); wasm::byte(c, 0x40);
        lget(c, 0); wasm::byte(c, wasm::OP_br_if); wasm::uleb(c, 0);
        gget(c, owner_top); lset(c, 1);
        wasm::byte(c, wasm::OP_else_);
        gget(c, owner_top); lset(c, 1);
        wasm::byte(c, wasm::OP_end);
        lget(c, 1); callf(c, release);
        finishBody(m, if_early_exit, [wasm::VT_i32], c[..]);

        c.clear(); callf(c, undo); finishBody(m, calls_undo, [], c[..]);
        c.clear(); callf(c, par_close); finishBody(m, calls_par_close, [], c[..]);
        c.clear(); callf(c, reset); finishBody(m, calls_reset, [], c[..]);

        var reader = unused::Pass { next_array: owner_top, .. };
        var facts = sure::Checker {};
        let ok = sure::findReleases(m, reader, facts);
        assert(ok);
        assert(facts.invalidates_all[bad_direct]);
        assert(facts.invalidates_all[bad_local]);
        assert(!facts.invalidates_all[good_local]);
        assert(!facts.invalidates_all[safe_gset]);
        assert(facts.invalidates_all[bad_gset]);
        assert(facts.invalidates_all[unreadable_gset]);
        assert(facts.invalidates_all[calls_unreadable]);
        assert(facts.invalidates_all[if_early_exit]);
        assert(facts.invalidates_all[undo] && facts.invalidates_all[calls_undo]);
        assert(facts.invalidates_all[par_close] && facts.invalidates_all[calls_par_close]);
        assert(facts.invalidates_all[reset] && facts.invalidates_all[calls_reset]);
    }
}

fn buildModule(run_passes: bool) -> u8[>..<] {
    wasm::setMemoryBudgets(134217728, rt::flat_owner_heap, 2097152);
    var m = wasm::Module {};
    let r = rt::emitWithOptions(m, rt::Budgets {}, false, true);

    let sig_arr_u32 = m.signature([wasm::VT_i32, wasm::VT_i32], [wasm::VT_i32]);
    let sig_arr_i32_u32 = m.signature([wasm::VT_i32, wasm::VT_i32, wasm::VT_i32], [wasm::VT_i32]);
    let sig_void = m.signature([], []);
    let sig_u32 = m.signature([], [wasm::VT_i32]);
    let sig_i32_u32 = m.signature([wasm::VT_i32], [wasm::VT_i32]);

    let read_arr2 = m.addFunction(sig_arr_i32_u32);
    m.functions[read_arr2 - m.imports.len].arrays = 1;
    wasm::setName(m, read_arr2, "callee.read_arr2");
    {
        var c: u8[>..<] = [];
        emitCheckFlat(c, 0, 1);
        lget(c, 0);
        load32(c, rt::flat_owner_base + rt::entry_length);
        lget(c, 2);
        wasm::byte(c, wasm::OP_i32_add);
        finishBody(m, read_arr2, [], c[..]);
    }

    let release_all = m.addFunction(sig_void);
    wasm::setName(m, release_all, "helper.release_all");
    {
        var c: u8[>..<] = [];
        u32c(c, rt::first_slot);
        callf(c, r.release);
        finishBody(m, release_all, [], c[..]);
    }
    let tbl_idx = wasm::tableSlot(m, release_all);

    let free_given_persist = m.addFunction(sig_arr_u32);
    m.functions[free_given_persist - m.imports.len].arrays = 1;
    wasm::setName(m, free_given_persist, "callee.free_given_persist");
    {
        var c: u8[>..<] = [];
        lget(c, 0);
        lget(c, 1);
        callf(c, r.free_persistent);
        emitCheckFlat(c, 0, 1);
        lget(c, 0);
        load32(c, rt::flat_owner_base + rt::entry_length);
        finishBody(m, free_given_persist, [], c[..]);
    }

    // t1: local clobbered between slot.at and generation.at, then restored before call.
    let t1 = m.addFunction(sig_u32);
    wasm::setName(m, t1, "test_local_clobber_restore");
    {
        var c: u8[>..<] = [];
        u32c(c, rt::first_slot); callf(c, r.release);
        u32c(c, 16); u32c(c, 11); u32c(c, rt::state_stack); callf(c, r.open);
        lset(c, 1); lset(c, 0);
        u32c(c, 16); u32c(c, 22); u32c(c, rt::state_stack); callf(c, r.open);
        lset(c, 3); ltee(c, 4); lset(c, 2);
        lget(c, 2); callf(c, r.release);
        lget(c, 2);
        lget(c, 0); lset(c, 2);
        lget(c, 2); lset(c, 5);
        lget(c, 3);
        lget(c, 4); lset(c, 2);
        u32c(c, 100);
        callf(c, read_arr2);
        lget(c, 2); wasm::byte(c, wasm::OP_i32_add);
        lget(c, 5); wasm::byte(c, wasm::OP_i32_add);
        finishBody(m, t1, [wasm::VT_i32, wasm::VT_i32, wasm::VT_i32, wasm::VT_i32, wasm::VT_i32, wasm::VT_i32], c[..]);
    }
    m.exportItem("t1_local_clobber_restore", wasm::EXPORT_function, t1);

    // t2: runtime.release runs between generation.at and call.
    let t2 = m.addFunction(sig_u32);
    wasm::setName(m, t2, "test_release_between_args");
    {
        var c: u8[>..<] = [];
        u32c(c, rt::first_slot); callf(c, r.release);
        u32c(c, 16); u32c(c, 33); u32c(c, rt::state_stack); callf(c, r.open);
        lset(c, 1); lset(c, 0);
        lget(c, 0);
        lget(c, 1);
        u32c(c, rt::first_slot); callf(c, r.release);
        u32c(c, 100);
        callf(c, read_arr2);
        finishBody(m, t2, [wasm::VT_i32, wasm::VT_i32], c[..]);
    }
    m.exportItem("t2_release_between_args", wasm::EXPORT_function, t2);

    // t3: early return between generation.at and call must not trap before returning.
    let t3 = m.addFunction(sig_i32_u32);
    wasm::setName(m, t3, "test_early_return_between_args");
    {
        var c: u8[>..<] = [];
        u32c(c, rt::first_slot); callf(c, r.release);
        u32c(c, 16); u32c(c, 33); u32c(c, rt::state_stack); callf(c, r.open);
        lset(c, 2); lset(c, 1);
        u32c(c, rt::first_slot); callf(c, r.release);
        lget(c, 1);
        lget(c, 2);
        lget(c, 0);
        wasm::byte(c, wasm::OP_if_); wasm::byte(c, 0x40);
        u32c(c, 77); wasm::byte(c, wasm::OP_return_);
        wasm::byte(c, wasm::OP_end);
        u32c(c, 100);
        callf(c, read_arr2);
        finishBody(m, t3, [wasm::VT_i32, wasm::VT_i32], c[..]);
    }
    m.exportItem("t3_early_return_between_args", wasm::EXPORT_function, t3);

    // t4: call_indirect invalidating an array must drop facts.
    let t4 = m.addFunction(sig_u32);
    wasm::setName(m, t4, "test_call_indirect");
    {
        var c: u8[>..<] = [];
        u32c(c, rt::first_slot); callf(c, r.release);
        u32c(c, 16); u32c(c, 44); u32c(c, rt::state_stack); callf(c, r.open);
        lset(c, 1); lset(c, 0);
        emitCheckFlat(c, 0, 1);
        u32c(c, tbl_idx);
        wasm::byte(c, wasm::OP_call_indirect); wasm::uleb(c, sig_void); wasm::uleb(c, 0);
        emitCheckFlat(c, 0, 1);
        lget(c, 0); load32(c, rt::flat_owner_base + rt::entry_length);
        finishBody(m, t4, [wasm::VT_i32, wasm::VT_i32], c[..]);
    }
    m.exportItem("t4_call_indirect", wasm::EXPORT_function, t4);

    // t5: transitive cross-frame release must invalidate caller facts.
    let t5 = m.addFunction(sig_u32);
    wasm::setName(m, t5, "test_transitive_release");
    {
        var c: u8[>..<] = [];
        u32c(c, rt::first_slot); callf(c, r.release);
        u32c(c, 16); u32c(c, 55); u32c(c, rt::state_stack); callf(c, r.open);
        lset(c, 1); lset(c, 0);
        emitCheckFlat(c, 0, 1);
        callf(c, release_all);
        emitCheckFlat(c, 0, 1);
        lget(c, 0); load32(c, rt::flat_owner_base + rt::entry_length);
        finishBody(m, t5, [wasm::VT_i32, wasm::VT_i32], c[..]);
    }
    m.exportItem("t5_transitive_release", wasm::EXPORT_function, t5);

    // t6: free_persistent on a given persistent array must not retain is_given fact.
    let t6 = m.addFunction(sig_u32);
    wasm::setName(m, t6, "test_given_free_persistent");
    {
        var c: u8[>..<] = [];
        u32c(c, 16); u32c(c, 66); u32c(c, (rt::state_stack | rt::mutable_flag) as i64);
        callf(c, r.open_persistent);
        lset(c, 1); lset(c, 0);
        lget(c, 0); lget(c, 1);
        callf(c, free_given_persist);
        finishBody(m, t6, [wasm::VT_i32, wasm::VT_i32], c[..]);
    }
    m.exportItem("t6_given_free_persistent", wasm::EXPORT_function, t6);

    // t7: frame-local release (from global.get owner_top) must still strip param & elide inner check.
    let local_rel_callee = m.addFunction(sig_arr_u32);
    m.functions[local_rel_callee - m.imports.len].arrays = 1;
    wasm::setName(m, local_rel_callee, "callee.local_rel");
    {
        var c: u8[>..<] = [];
        wasm::byte(c, wasm::OP_global_get); wasm::uleb(c, r.owner_top); lset(c, 2);
        u32c(c, 16); u32c(c, 99); u32c(c, rt::state_stack); callf(c, r.open);
        lset(c, 4); lset(c, 3);
        lget(c, 2); callf(c, r.release);
        emitCheckFlat(c, 0, 1);
        lget(c, 0); load32(c, rt::flat_owner_base + rt::entry_length);
        finishBody(m, local_rel_callee, [wasm::VT_i32, wasm::VT_i32, wasm::VT_i32], c[..]);
    }
    let t7 = m.addFunction(sig_u32);
    wasm::setName(m, t7, "test_local_rel_fast");
    {
        var c: u8[>..<] = [];
        u32c(c, rt::first_slot); callf(c, r.release);
        u32c(c, 16); u32c(c, 77); u32c(c, rt::state_stack); callf(c, r.open);
        lset(c, 1); lset(c, 0);
        lget(c, 0); lget(c, 1);
        callf(c, local_rel_callee);
        finishBody(m, t7, [wasm::VT_i32, wasm::VT_i32], c[..]);
    }
    m.exportItem("t7_local_rel_fast", wasm::EXPORT_function, t7);

    // t8: loop with local release first and call_indirect second must forgetAll, not break on forgetOwn.
    let t8 = m.addFunction(sig_u32);
    wasm::setName(m, t8, "test_loop_local_then_indirect");
    {
        var c: u8[>..<] = [];
        u32c(c, rt::first_slot); callf(c, r.release);
        u32c(c, 16); u32c(c, 88); u32c(c, rt::state_stack); callf(c, r.open);
        lset(c, 1); lset(c, 0);
        emitCheckFlat(c, 0, 1);
        u32c(c, 0); lset(c, 2);
        wasm::byte(c, wasm::OP_block); wasm::byte(c, 0x40);
        wasm::byte(c, wasm::OP_loop); wasm::byte(c, 0x40);
        emitCheckFlat(c, 0, 1);
        lget(c, 0); load32(c, rt::flat_owner_base + rt::entry_length); lset(c, 4);
        wasm::byte(c, wasm::OP_global_get); wasm::uleb(c, r.owner_top); lset(c, 3);
        lget(c, 3); callf(c, r.release);
        u32c(c, tbl_idx);
        wasm::byte(c, wasm::OP_call_indirect); wasm::uleb(c, sig_void); wasm::uleb(c, 0);
        lget(c, 2); u32c(c, 1); wasm::byte(c, wasm::OP_i32_add); ltee(c, 2);
        u32c(c, 2); wasm::byte(c, wasm::OP_i32_lt_u);
        wasm::byte(c, wasm::OP_br_if); wasm::uleb(c, 0);
        wasm::byte(c, wasm::OP_end);
        wasm::byte(c, wasm::OP_end);
        lget(c, 4);
        finishBody(m, t8, [wasm::VT_i32, wasm::VT_i32, wasm::VT_i32, wasm::VT_i32, wasm::VT_i32], c[..]);
    }
    m.exportItem("t8_loop_local_then_indirect", wasm::EXPORT_function, t8);

    // t9: unused::run keeps standalone flat-table check while slot is live.
    let t9 = m.addFunction(sig_u32);
    wasm::setName(m, t9, "test_unused_flat_check_live");
    {
        var c: u8[>..<] = [];
        u32c(c, rt::first_slot); callf(c, r.release);
        u32c(c, 16); u32c(c, 55); u32c(c, rt::state_stack); callf(c, r.open);
        lset(c, 1); lset(c, 0);
        u32c(c, rt::first_slot); callf(c, r.release);
        emitCheckFlat(c, 0, 1);
        lget(c, 0); load32(c, rt::flat_owner_base + rt::entry_length);
        finishBody(m, t9, [wasm::VT_i32, wasm::VT_i32], c[..]);
    }
    m.exportItem("t9_unused_flat_check_live", wasm::EXPORT_function, t9);

    // t10: unused::run still removes flat-table check when slot is unread.
    let t10 = m.addFunction(sig_u32);
    wasm::setName(m, t10, "test_unused_flat_check_dead");
    {
        var c: u8[>..<] = [];
        u32c(c, rt::first_slot); callf(c, r.release);
        u32c(c, 16); u32c(c, 66); u32c(c, rt::state_stack); callf(c, r.open);
        lset(c, 1); lset(c, 0);
        emitCheckFlat(c, 0, 1);
        lget(c, 0); load32(c, rt::flat_owner_base + rt::entry_length); lset(c, 2);
        u32c(c, 99);
        finishBody(m, t10, [wasm::VT_i32, wasm::VT_i32, wasm::VT_i32], c[..]);
    }
    m.exportItem("t10_unused_flat_check_dead", wasm::EXPORT_function, t10);

    // t11: unused::run keeps flat-table check nested inside a block while slot is live after the block.
    let t11 = m.addFunction(sig_u32);
    wasm::setName(m, t11, "test_unused_nested_flat_check_live");
    {
        var c: u8[>..<] = [];
        u32c(c, rt::first_slot); callf(c, r.release);
        u32c(c, 16); u32c(c, 55); u32c(c, rt::state_stack); callf(c, r.open);
        lset(c, 1); lset(c, 0);
        u32c(c, rt::first_slot); callf(c, r.release);
        wasm::byte(c, wasm::OP_block); wasm::byte(c, 0x40);
        emitCheckFlat(c, 0, 1);
        wasm::byte(c, wasm::OP_end);
        lget(c, 0); load32(c, rt::flat_owner_base + rt::entry_length);
        finishBody(m, t11, [wasm::VT_i32, wasm::VT_i32], c[..]);
    }
    m.exportItem("t11_unused_nested_flat_check_live", wasm::EXPORT_function, t11);

    // A table entry with another signature can release everything. This
    // call cannot, and the handle from open is live even after spilling.
    let identity = m.addFunction(sig_i32_u32);
    {
        var c: u8[>..<] = [];
        lget(c, 0);
        finishBody(m, identity, [], c[..]);
    }
    let t12 = m.addFunction(sig_u32);
    wasm::setName(m, t12, "test_live_spill");
    {
        var c: u8[>..<] = [];
        u32c(c, 16); u32c(c, 12); u32c(c, rt::state_stack); callf(c, r.open);
        wasm::byte(c, wasm::OP_nop);
        u32c(c, 30); u32c(c, wasm::tableSlot(m, identity));
        wasm::byte(c, wasm::OP_call_indirect); wasm::uleb(c, sig_i32_u32); wasm::uleb(c, 0);
        callf(c, read_arr2);
        finishBody(m, t12, [], c[..]);
    }
    m.exportItem("t12_live_spill", wasm::EXPORT_function, t12);

    // t13: a read-only helper with a loop preserves live array checks and loads.
    let readonly_loop = m.addFunction(sig_i32_u32);
    wasm::setName(m, readonly_loop, "helper.readonly_loop");
    {
        var c: u8[>..<] = [];
        u32c(c, 0); lset(c, 1);
        wasm::byte(c, wasm::OP_loop); wasm::byte(c, 0x40);
        lget(c, 1); u32c(c, 1); wasm::byte(c, wasm::OP_i32_add); ltee(c, 1);
        lget(c, 0); wasm::byte(c, wasm::OP_i32_lt_u);
        wasm::byte(c, wasm::OP_br_if); wasm::uleb(c, 0);
        wasm::byte(c, wasm::OP_end);
        lget(c, 1);
        finishBody(m, readonly_loop, [wasm::VT_i32], c[..]);
    }
    let sig_arr = m.signature([wasm::VT_i32, wasm::VT_i32], [wasm::VT_i32]);
    let t13_work = m.addFunction(sig_arr);
    wasm::setName(m, t13_work, "test_readonly_preserves_check");
    {
        var c: u8[>..<] = [];
        emitCheckFlat(c, 0, 1);
        u32c(c, 4); callf(c, readonly_loop); lset(c, 2);
        emitCheckFlat(c, 0, 1);
        lget(c, 0); load32(c, rt::flat_owner_base + rt::entry_length);
        lget(c, 2); wasm::byte(c, wasm::OP_i32_add);
        finishBody(m, t13_work, [wasm::VT_i32], c[..]);
    }
    let t13 = m.addFunction(sig_u32);
    {
        var c: u8[>..<] = [];
        u32c(c, rt::first_slot); callf(c, r.release);
        u32c(c, 16); u32c(c, 10); u32c(c, rt::state_stack); callf(c, r.open);
        callf(c, t13_work);
        finishBody(m, t13, [], c[..]);
    }
    m.exportItem("t13_readonly_preserves_check", wasm::EXPORT_function, t13);

    // t14: fresh open_array storage write does not invalidate an already-live array,
    // and open_array itself does not need a redundant check right after allocation.
    let t14 = m.addFunction(sig_u32);
    wasm::setName(m, t14, "test_fresh_open_array");
    {
        var c: u8[>..<] = [];
        u32c(c, rt::first_slot); callf(c, r.release);
        u32c(c, 16); u32c(c, 4); callf(c, r.open_array);
        lset(c, 2); lset(c, 1); lset(c, 0);
        lget(c, 2); u32c(c, 31); wasm::byte(c, wasm::OP_i32_store); wasm::byte(c, 2); wasm::uleb(c, 0);
        u32c(c, 16); u32c(c, 4); callf(c, r.open_array);
        lset(c, 5); lset(c, 4); lset(c, 3);
        lget(c, 5); u32c(c, 9); wasm::byte(c, wasm::OP_i32_store); wasm::byte(c, 2); wasm::uleb(c, 0);
        emitCheckFlat(c, 0, 1);
        emitCheckFlat(c, 3, 4);
        lget(c, 2); load32(c, 0);
        lget(c, 5); load32(c, 0);
        wasm::byte(c, wasm::OP_i32_add);
        finishBody(m, t14, [wasm::VT_i32, wasm::VT_i32, wasm::VT_i32, wasm::VT_i32, wasm::VT_i32, wasm::VT_i32], c[..]);
    }
    m.exportItem("t14_fresh_open_array", wasm::EXPORT_function, t14);

    // t15: reading a non-live (freed) owner slot's table entry before open_array must NOT
    // forward the stale value after open_array reuses that slot.
    let t15 = m.addFunction(sig_u32);
    wasm::setName(m, t15, "test_stale_slot_open_array");
    {
        var c: u8[>..<] = [];
        u32c(c, rt::first_slot); callf(c, r.release);
        u32c(c, rt::first_slot); u32c(c, 99); wasm::byte(c, wasm::OP_i32_store); wasm::byte(c, 2); wasm::uleb(c, rt::flat_owner_base + rt::entry_length);
        u32c(c, rt::first_slot); load32(c, rt::flat_owner_base + rt::entry_length); lset(c, 0);
        u32c(c, 16); u32c(c, 4); callf(c, r.open_array);
        lset(c, 3); lset(c, 2); lset(c, 1);
        u32c(c, rt::first_slot); load32(c, rt::flat_owner_base + rt::entry_length);
        lget(c, 0); wasm::byte(c, wasm::OP_i32_add);
        finishBody(m, t15, [wasm::VT_i32, wasm::VT_i32, wasm::VT_i32, wasm::VT_i32], c[..]);
    }
    m.exportItem("t15_stale_slot_open_array", wasm::EXPORT_function, t15);

    // t16: runtime.open adopting an existing base invalidates fresh-distinctness so
    // an aliasing store through the adopted slot is observed.
    let t16 = m.addFunction(sig_u32);
    wasm::setName(m, t16, "test_open_aliases_fresh_base");
    {
        var c: u8[>..<] = [];
        u32c(c, rt::first_slot); callf(c, r.release);
        u32c(c, 16); u32c(c, 4); callf(c, r.open_array);
        lset(c, 2); lset(c, 1); lset(c, 0);
        lget(c, 2); u32c(c, 10); wasm::byte(c, wasm::OP_i32_store); wasm::byte(c, 2); wasm::uleb(c, 0);
        lget(c, 2); u32c(c, 4); u32c(c, rt::state_stack); callf(c, r.open);
        lset(c, 4); lset(c, 3);
        lget(c, 3); load32(c, rt::flat_owner_base + rt::entry_base);
        u32c(c, 99); wasm::byte(c, wasm::OP_i32_store); wasm::byte(c, 2); wasm::uleb(c, 0);
        lget(c, 2); load32(c, 0);
        finishBody(m, t16, [wasm::VT_i32, wasm::VT_i32, wasm::VT_i32, wasm::VT_i32, wasm::VT_i32], c[..]);
    }
    m.exportItem("t16_open_aliases_fresh_base", wasm::EXPORT_function, t16);

    // t17 & t18: mutable global tracking preserves unchanged globals across calls that
    // mutate memory or other globals, and invalidates globals written by a callee.
    let g_kept = m.addGlobal(wasm::VT_i32, true, 0);
    let g_changed = m.addGlobal(wasm::VT_i32, true, 0);
    let mutate_other = m.addFunction(sig_void);
    {
        var c: u8[>..<] = [];
        u32c(c, 77); gset(c, g_changed);
        finishBody(m, mutate_other, [], c[..]);
    }
    let t17 = m.addFunction(sig_u32);
    wasm::setName(m, t17, "test_global_preserved");
    {
        var c: u8[>..<] = [];
        u32c(c, rt::first_slot); callf(c, r.release);
        u32c(c, 16); u32c(c, 4); callf(c, r.open_array);
        lset(c, 2); lset(c, 1); lset(c, 0);
        lget(c, 0); gset(c, g_kept);
        gget(c, g_kept); lset(c, 3);
        emitCheckFlat(c, 3, 1);
        callf(c, mutate_other);
        gget(c, g_kept); lset(c, 4);
        emitCheckFlat(c, 4, 1);
        lget(c, 4); load32(c, rt::flat_owner_base + rt::entry_length);
        finishBody(m, t17, [wasm::VT_i32, wasm::VT_i32, wasm::VT_i32, wasm::VT_i32, wasm::VT_i32], c[..]);
    }
    m.exportItem("t17_global_preserved", wasm::EXPORT_function, t17);

    let t18 = m.addFunction(sig_u32);
    wasm::setName(m, t18, "test_global_invalidated");
    {
        var c: u8[>..<] = [];
        u32c(c, 11); gset(c, g_changed);
        gget(c, g_changed); lset(c, 0);
        callf(c, mutate_other);
        gget(c, g_changed);
        lget(c, 0); wasm::byte(c, wasm::OP_i32_add);
        finishBody(m, t18, [wasm::VT_i32], c[..]);
    }
    m.exportItem("t18_global_invalidated", wasm::EXPORT_function, t18);

    // t19: post-sure remembered pass deduplicates a caller check hoisted by sure::run.
    let t19_work = m.addFunction(sig_arr);
    wasm::setName(m, t19_work, "test_post_sure_dedup");
    {
        var c: u8[>..<] = [];
        emitCheckFlat(c, 0, 1);
        lget(c, 0); lget(c, 1); u32c(c, 37);
        callf(c, read_arr2);
        finishBody(m, t19_work, [], c[..]);
    }
    let t19 = m.addFunction(sig_u32);
    {
        var c: u8[>..<] = [];
        u32c(c, rt::first_slot); callf(c, r.release);
        u32c(c, 16); u32c(c, 5); u32c(c, rt::state_stack); callf(c, r.open);
        callf(c, t19_work);
        finishBody(m, t19, [], c[..]);
    }
    m.exportItem("t19_post_sure_dedup", wasm::EXPORT_function, t19);

    // t20: no-else dead `if` releasing storage must not invalidate pre-`if` facts on the fallthrough path.
    let t20 = m.addFunction(sig_i32_u32);
    wasm::setName(m, t20, "test_early_return_release_preserves");
    {
        var c: u8[>..<] = [];
        u32c(c, rt::first_slot); callf(c, r.release);
        u32c(c, 16); u32c(c, 42); u32c(c, rt::state_stack); callf(c, r.open);
        lset(c, 2); lset(c, 1);
        lget(c, 0);
        wasm::byte(c, wasm::OP_if_); wasm::byte(c, 0x40);
        u32c(c, rt::first_slot); callf(c, r.release);
        u32c(c, 99); wasm::byte(c, wasm::OP_return_);
        wasm::byte(c, wasm::OP_end);
        emitCheckFlat(c, 1, 2);
        lget(c, 1); load32(c, rt::flat_owner_base + rt::entry_length);
        finishBody(m, t20, [wasm::VT_i32, wasm::VT_i32], c[..]);
    }
    m.exportItem("t20_early_return_release_preserves", wasm::EXPORT_function, t20);

    // t21: `then` releasing storage restores pre-`if` facts for `else`, but still invalidates after `if/else`.
    let t21 = m.addFunction(sig_i32_u32);
    wasm::setName(m, t21, "test_else_restores_post_if_invalidates");
    {
        var c: u8[>..<] = [];
        u32c(c, rt::first_slot); callf(c, r.release);
        u32c(c, 16); u32c(c, 42); u32c(c, rt::state_stack); callf(c, r.open);
        lset(c, 2); lset(c, 1);
        lget(c, 0);
        wasm::byte(c, wasm::OP_if_); wasm::byte(c, 0x40);
        u32c(c, rt::first_slot); callf(c, r.release);
        wasm::byte(c, wasm::OP_else_);
        emitCheckFlat(c, 1, 2);
        wasm::byte(c, wasm::OP_end);
        emitCheckFlat(c, 1, 2);
        lget(c, 1); load32(c, rt::flat_owner_base + rt::entry_length);
        finishBody(m, t21, [wasm::VT_i32, wasm::VT_i32], c[..]);
    }
    m.exportItem("t21_else_restores_post_if_invalidates", wasm::EXPORT_function, t21);

    // t22: check proven in both `then` and `else` survives after `if/else`.
    let t22 = m.addFunction(sig_arr_i32_u32);
    wasm::setName(m, t22, "test_both_arms_intersect");
    {
        var c: u8[>..<] = [];
        lget(c, 2);
        wasm::byte(c, wasm::OP_if_); wasm::byte(c, 0x40);
        emitCheckFlat(c, 0, 1);
        wasm::byte(c, wasm::OP_else_);
        emitCheckFlat(c, 0, 1);
        wasm::byte(c, wasm::OP_end);
        emitCheckFlat(c, 0, 1);
        lget(c, 0); load32(c, rt::flat_owner_base + rt::entry_length);
        finishBody(m, t22, [], c[..]);
    }
    m.exportItem("t22_both_arms_intersect", wasm::EXPORT_function, t22);
    let t22_run = m.addFunction(sig_i32_u32);
    {
        var c: u8[>..<] = [];
        u32c(c, rt::first_slot); callf(c, r.release);
        u32c(c, 16); u32c(c, 42); u32c(c, rt::state_stack); callf(c, r.open);
        lset(c, 2); lset(c, 1);
        lget(c, 0); u32c(c, 2); wasm::byte(c, wasm::OP_i32_ge_u);
        wasm::byte(c, wasm::OP_if_); wasm::byte(c, 0x40);
        u32c(c, rt::first_slot); callf(c, r.release);
        wasm::byte(c, wasm::OP_end);
        lget(c, 1); lget(c, 2); lget(c, 0); u32c(c, 1); wasm::byte(c, wasm::OP_i32_and);
        callf(c, t22);
        finishBody(m, t22_run, [wasm::VT_i32, wasm::VT_i32], c[..]);
    }
    m.exportItem("t22_run", wasm::EXPORT_function, t22_run);

    // t23: `then` dead, `else` proves check -> survives after `if/else`.
    let t23 = m.addFunction(sig_arr_i32_u32);
    wasm::setName(m, t23, "test_then_dead_else_keeps");
    {
        var c: u8[>..<] = [];
        lget(c, 2);
        wasm::byte(c, wasm::OP_if_); wasm::byte(c, 0x40);
        u32c(c, 55); wasm::byte(c, wasm::OP_return_);
        wasm::byte(c, wasm::OP_else_);
        emitCheckFlat(c, 0, 1);
        wasm::byte(c, wasm::OP_end);
        emitCheckFlat(c, 0, 1);
        lget(c, 0); load32(c, rt::flat_owner_base + rt::entry_length);
        finishBody(m, t23, [], c[..]);
    }
    m.exportItem("t23_then_dead_else_keeps", wasm::EXPORT_function, t23);
    let t23_run = m.addFunction(sig_i32_u32);
    {
        var c: u8[>..<] = [];
        u32c(c, rt::first_slot); callf(c, r.release);
        u32c(c, 16); u32c(c, 42); u32c(c, rt::state_stack); callf(c, r.open);
        lset(c, 2); lset(c, 1);
        lget(c, 1); lget(c, 2); lget(c, 0);
        callf(c, t23);
        finishBody(m, t23_run, [wasm::VT_i32, wasm::VT_i32], c[..]);
    }
    m.exportItem("t23_run", wasm::EXPORT_function, t23_run);

    // t24: `then` proves check, `else` dead -> survives after `if/else`.
    let t24 = m.addFunction(sig_arr_i32_u32);
    wasm::setName(m, t24, "test_then_keeps_else_dead");
    {
        var c: u8[>..<] = [];
        lget(c, 2);
        wasm::byte(c, wasm::OP_if_); wasm::byte(c, 0x40);
        emitCheckFlat(c, 0, 1);
        wasm::byte(c, wasm::OP_else_);
        u32c(c, 66); wasm::byte(c, wasm::OP_return_);
        wasm::byte(c, wasm::OP_end);
        emitCheckFlat(c, 0, 1);
        lget(c, 0); load32(c, rt::flat_owner_base + rt::entry_length);
        finishBody(m, t24, [], c[..]);
    }
    m.exportItem("t24_then_keeps_else_dead", wasm::EXPORT_function, t24);
    let t24_run = m.addFunction(sig_i32_u32);
    {
        var c: u8[>..<] = [];
        u32c(c, rt::first_slot); callf(c, r.release);
        u32c(c, 16); u32c(c, 42); u32c(c, rt::state_stack); callf(c, r.open);
        lset(c, 2); lset(c, 1);
        lget(c, 1); lget(c, 2); lget(c, 0);
        callf(c, t24);
        finishBody(m, t24_run, [wasm::VT_i32, wasm::VT_i32], c[..]);
    }
    m.exportItem("t24_run", wasm::EXPORT_function, t24_run);

    // t25: dead `if` releasing and branching to an enclosing `block` keeps fact inside `block`
    // after the `if`, but MUST invalidate the fact at the enclosing `block`'s `end`.
    let t25 = m.addFunction(sig_i32_u32);
    wasm::setName(m, t25, "test_dead_if_br_release_enclosing_block");
    {
        var c: u8[>..<] = [];
        u32c(c, rt::first_slot); callf(c, r.release);
        u32c(c, 16); u32c(c, 42); u32c(c, rt::state_stack); callf(c, r.open);
        lset(c, 2); lset(c, 1);
        wasm::byte(c, wasm::OP_block); wasm::byte(c, 0x40);
        lget(c, 0);
        wasm::byte(c, wasm::OP_if_); wasm::byte(c, 0x40);
        u32c(c, rt::first_slot); callf(c, r.release);
        wasm::byte(c, wasm::OP_br); wasm::uleb(c, 1);
        wasm::byte(c, wasm::OP_end);
        emitCheckFlat(c, 1, 2);
        wasm::byte(c, wasm::OP_end);
        emitCheckFlat(c, 1, 2);
        lget(c, 1); load32(c, rt::flat_owner_base + rt::entry_length);
        finishBody(m, t25, [wasm::VT_i32, wasm::VT_i32], c[..]);
    }
    m.exportItem("t25_dead_if_br_release_enclosing_block", wasm::EXPORT_function, t25);

    if run_passes {
        var reader = unused::Pass { next_array: r.owner_top, .. };
        given::run(m, reader);
        unused::run(m, reader);
        remembered::run(m, reader, true, remembered::Stacks {});
        sure::run(m, reader);
        remembered::run(m, reader, false, remembered::Stacks {});
    }
    var out: u8[>..<] = []; wasm::assemble(m, out); return out;
}

fn writeHex(bytes: const u8[:]) {
    let hex = "0123456789abcdef";
    var out: u8[>..<] = [];
    for b in bytes {
        out.push(hex[(b >> 4) as i64]);
        out.push(hex[(b & 15) as i64]);
    }
    print(out[..]);
}

fn main() {
    checkReleaseGraph();
    checkInvalidationSoundness();
    let before = buildModule(false);
    let after = buildModule(true);
    writeHex(before[..]);
    writeHex(after[..]);
}
"""


class SureAndFlatOwnerRegressions(unittest.TestCase):
    def setUp(self):
        self.work = Path(self.enterContext(tempfile.TemporaryDirectory()))

    def build_sq(self, name, source, *flags):
        src = self.work / f"{name}.sq"
        wasm = self.work / f"{name}{''.join(flags)}.wasm"
        src.write_text(source)
        cli("build", src, wasm, "--no-cache", *flags)
        subprocess.run(["wasm-validate", "--enable-all", wasm], check=True, timeout=30)
        wat = subprocess.check_output(["wasm2wat", "--enable-all", wasm], text=True, timeout=30)
        return wasm, wat

    def test_direct_wasm_ir_differential_laws(self):
        goose = test_direct.default_goose()
        self.assertIsNotNone(goose, "goosew not found for direct IR pass test")
        stdlib = test_direct.default_stdlib(goose)
        self.assertIsNotNone(stdlib, "Goose stdlib not found for direct IR pass test")
        for part in ("direct", "support"):
            src = ROOT / "compiler-goose/src" / part
            dst = self.work / part
            try:
                dst.symlink_to(src, target_is_directory=True)
            except OSError:
                shutil.copytree(src, dst)
        (self.work / "main.goose").write_text(IR_HARNESS)
        if test_direct.is_goosew(goose):
            cmd = [str(goose), "main.goose", "--stdlib", str(stdlib),
                   "--target", "native", "-O2", "-o", str(self.work / "out.c"), "--run"]
        else:
            cmd = [str(goose), "main.goose", "--stdlib", str(stdlib)]
        proc = subprocess.run(cmd, cwd=self.work, capture_output=True, text=True, timeout=120)
        self.assertEqual(proc.returncode, 0, proc.stderr)
        lines = [line.strip() for line in proc.stdout.splitlines() if line.strip()]
        self.assertEqual(len(lines), 2, lines)
        before = self.work / "before.wasm"
        after = self.work / "after.wasm"
        before.write_bytes(bytes.fromhex(lines[0]))
        after.write_bytes(bytes.fromhex(lines[1]))
        for wasm in (before, after):
            subprocess.run(["wasm-validate", "--enable-all", wasm], check=True, timeout=30)
        wat = subprocess.check_output(["wasm2wat", "--enable-all", after], text=True, timeout=30)

        # Frame-local release still strips callee to 1 param with 0 inner checks,
        # dead flat check is still removed, live standalone & nested flat checks remain.
        local_rel, = re.findall(r"^  \(func \$callee\.local_rel .*?(?=^  \()", wat, re.M | re.S)
        self.assertIn("(param i32) (result i32)", local_rel.splitlines()[0])
        self.assertEqual(local_rel.count("unreachable"), 0)
        dead_fn, = re.findall(r"^  \(func \$test_unused_flat_check_dead .*?(?=^  \()", wat, re.M | re.S)
        self.assertEqual(dead_fn.count("unreachable"), 0)
        live_fn, = re.findall(r"^  \(func \$test_unused_flat_check_live .*?(?=^  \()", wat, re.M | re.S)
        self.assertEqual(live_fn.count("unreachable"), 1)
        nested_fn, = re.findall(r"^  \(func \$test_unused_nested_flat_check_live .*?(?=^  \()", wat, re.M | re.S)
        self.assertEqual(nested_fn.count("unreachable"), 1)
        spill, = re.findall(r"^  \(func \$test_live_spill .*?(?=^  \()", wat, re.M | re.S)
        self.assertNotIn("unreachable", spill)
        self.assertNotIn("nop", spill)
        ro_fn, = re.findall(r"^  \(func \$test_readonly_preserves_check .*?(?=^  \()", wat, re.M | re.S)
        self.assertEqual(ro_fn.count("unreachable"), 1)
        fresh_fn, = re.findall(r"^  \(func \$test_fresh_open_array .*?(?=^  \()", wat, re.M | re.S)
        self.assertEqual(fresh_fn.count("unreachable"), 0)
        glob_fn, = re.findall(r"^  \(func \$test_global_preserved .*?(?=^  \()", wat, re.M | re.S)
        self.assertEqual(glob_fn.count("unreachable"), 0)
        post_sure_fn, = re.findall(r"^  \(func \$test_post_sure_dedup .*?(?=^  \()", wat, re.M | re.S)
        self.assertEqual(post_sure_fn.count("unreachable"), 1)
        early_rel_fn, = re.findall(r"^  \(func \$test_early_return_release_preserves .*?(?=^  \()", wat, re.M | re.S)
        self.assertEqual(early_rel_fn.count("unreachable"), 0)
        else_res_fn, = re.findall(r"^  \(func \$test_else_restores_post_if_invalidates .*?(?=^  \()", wat, re.M | re.S)
        self.assertEqual(else_res_fn.count("unreachable"), 1)
        both_arms_fn, = re.findall(r"^  \(func \$test_both_arms_intersect .*?(?=^  \()", wat, re.M | re.S)
        self.assertEqual(both_arms_fn.count("unreachable"), 2)
        then_dead_fn, = re.findall(r"^  \(func \$test_then_dead_else_keeps .*?(?=^  \()", wat, re.M | re.S)
        self.assertEqual(then_dead_fn.count("unreachable"), 1)
        else_dead_fn, = re.findall(r"^  \(func \$test_then_keeps_else_dead .*?(?=^  \()", wat, re.M | re.S)
        self.assertEqual(else_dead_fn.count("unreachable"), 1)
        br_block_fn, = re.findall(r"^  \(func \$test_dead_if_br_release_enclosing_block .*?(?=^  \()", wat, re.M | re.S)
        self.assertEqual(br_block_fn.count("unreachable"), 1)

        subprocess.run(["node", "--input-type=module", "-e", """
import assert from "node:assert/strict";
import fs from "node:fs";
const load = (p) => new WebAssembly.Instance(new WebAssembly.Module(fs.readFileSync(p))).exports;
const B = load(process.argv[1]);
const A = load(process.argv[2]);
const cases = [
  ["t1_local_clobber_restore", [], "TRAP"],
  ["t2_release_between_args", [], "TRAP"],
  ["t3_early_return_between_args", [1], "RET(77)"],
  ["t4_call_indirect", [], "TRAP"],
  ["t5_transitive_release", [], "TRAP"],
  ["t6_given_free_persistent", [], "TRAP"],
  ["t7_local_rel_fast", [], "RET(77)"],
  ["t8_loop_local_then_indirect", [], "TRAP"],
  ["t9_unused_flat_check_live", [], "TRAP"],
  ["t10_unused_flat_check_dead", [], "RET(99)"],
  ["t11_unused_nested_flat_check_live", [], "TRAP"],
  ["t12_live_spill", [], "RET(42)"],
  ["t13_readonly_preserves_check", [], "RET(14)"],
  ["t14_fresh_open_array", [], "RET(40)"],
  ["t15_stale_slot_open_array", [], "RET(103)"],
  ["t16_open_aliases_fresh_base", [], "RET(99)"],
  ["t17_global_preserved", [], "RET(4)"],
  ["t18_global_invalidated", [], "RET(88)"],
  ["t19_post_sure_dedup", [], "RET(42)"],
  ["t20_early_return_release_preserves", [0], "RET(42)"],
  ["t20_early_return_release_preserves", [1], "RET(99)"],
  ["t21_else_restores_post_if_invalidates", [0], "RET(42)"],
  ["t21_else_restores_post_if_invalidates", [1], "TRAP"],
  ["t22_run", [0], "RET(42)"],
  ["t22_run", [1], "RET(42)"],
  ["t22_run", [2], "TRAP"],
  ["t22_run", [3], "TRAP"],
  ["t23_run", [0], "RET(42)"],
  ["t23_run", [1], "RET(55)"],
  ["t24_run", [0], "RET(66)"],
  ["t24_run", [1], "RET(42)"],
  ["t25_dead_if_br_release_enclosing_block", [0], "RET(42)"],
  ["t25_dead_if_br_release_enclosing_block", [1], "TRAP"],
];
const run = (exp, name, args) => {
  try { return "RET(" + exp[name](...args) + ")"; }
  catch (e) { return "TRAP"; }
};
for (const [name, args, expected] of cases) {
  const b = run(B, name, args);
  const a = run(A, name, args);
  assert.equal(b, expected, `${name} BEFORE expected ${expected}, got ${b}`);
  assert.equal(a, b, `${name} AFTER ${a} diverged from BEFORE ${b}`);
}
""", before, after], check=True, timeout=30)

    def test_array_and_view_get_use_their_own_guard(self):
        source = """
@[noinline]
func reads (a: #[U32]) -> (i: U32): U32 =>
  let x = a.get i |> Maybe.unwrap_or 3
  let y = View.get (&a[..]) i |> Maybe.unwrap_or 4
  return x + y

io run (i: U32): U32 =>
  return reads #[10u32, 20] i
"""
        wasm, wat = self.build_sq("guarded_get", source, "--heap-mb", "512")
        reads, = re.findall(r"^  \(func \$worker\.reads .*?(?=^  \()", wat, re.M | re.S)
        self.assertNotRegex(reads, r"i32\.ge_u\s+if[^\n]*\n\s+unreachable")
        for index, value in ((0, 20), (1, 40), (2, 7), (0xffffffff, 7)):
            self.assertEqual(cli("run", wasm, "run", str(index)), str(value))

    def test_nested_array_keeps_generation_check_with_flat_table(self):
        source = """
@[noinline]
func read_nested (outer: #[#[U32]]) -> (i: U32): U32 =>
  if i < outer.length:
    let inner = outer[i]
    if 0u32 < inner.length:
      return inner[0]
  return 0

io run (n: U32): U32 =>
  let a = #[10u32, 20u32]
  let b = #[30u32, 40u32]
  let outer = #[a, b]
  return read_nested outer n
"""
        for heap in ("128", "512"):
            wasm, wat = self.build_sq("nested", source, "--heap-mb", heap)
            body, = re.findall(r"^  \(func \$[^\s]*read_nested[^\n]* .*?(?=^  \()", wat, re.M | re.S)
            self.assertGreaterEqual(generation_checks(body), 1, (heap, body))
            self.assertEqual(cli("run", wasm, "run", "0"), "10")
            self.assertEqual(cli("run", wasm, "run", "1"), "30")
            wasm, wat = self.build_sq("nested_trusted", source, "--heap-mb", heap, "--trust-owners")
            body, = re.findall(r"^  \(func \$[^\s]*read_nested[^\n]* .*?(?=^  \()", wat, re.M | re.S)
            self.assertEqual(generation_checks(body), 0, (heap, body))
            self.assertNotRegex(body, r"i32\.load offset=20492")
            self.assertEqual(cli("run", wasm, "run", "0"), "10")
            self.assertEqual(cli("run", wasm, "run", "1"), "30")

    def test_host_reentry_does_not_forge_generation_or_skip_checks(self):
        source = """
type Box is data = $Box { xs: #[U32], ys: #[U32] }

@[noinline]
func forge_box_after_cb (b: own Box) -> (cb: U32 -> U32 ! {Foreign}): Box ! {Foreign} =>
  use _ <- cb 2
  return b

@[noinline]
func store_after_cb (a: #[U32]) -> (cb: U32 -> U32 ! {Foreign}): U32 ! {Foreign} =>
  use _ <- cb 2
  let arrs = #[a]
  if 0u32 < arrs.length:
    let inner = arrs[0]
    return if 0u32 < inner.length then inner[0] else 0
  return 0

io run_box_forge (cb: U32 -> U32 ! {Foreign}): U32 ! {Foreign} =>
  use x <- cb 0
  let a = #[x, x + 1]
  a := self.push (x + 2)
  let c = #[x + 10, x + 11]
  c := self.push (x + 12)
  use out <- forge_box_after_cb ($Box { xs: a, ys: c }) cb
  return out.xs[0] + out.ys[0]

io run_store_forge (cb: U32 -> U32 ! {Foreign}): U32 ! {Foreign} =>
  use x <- cb 0
  let a = #[x, x + 1]
  a := self.push (x + 2)
  return use store_after_cb a cb

io clobber (x: U32): U32 =>
  let a = #[x, x + 1, x + 2]
  a := self.push (x + 3)
  return a[0]
"""
        for flags in (("128",), ("512",), ("128", "--trust-owners"), ("512", "--trust-owners")):
            wasm, _ = self.build_sq("reentry", source, "--heap-mb", *flags)
            subprocess.run(["node", "--input-type=module", "-e", """
import assert from "node:assert/strict";
import { loadGuest } from "./instance.mjs";
for (const fn of ["run_box_forge", "run_store_forge"]) {
  for (const mode of ["finish", "clobber"]) {
    const { guest, invoke } = loadGuest(process.argv[1]);
    assert.throws(() => invoke(fn, (arg) => {
      if (arg === 0) return 11;
      if (mode === "finish") guest["squid:finish_invocation"]();
      else guest["clobber"](7777);
      return 1;
    }), WebAssembly.RuntimeError, `${fn} [${mode}] must trap`);
  }
}
""", wasm], cwd=HERE, check=True, timeout=30)

    def test_indirect_call_dispatch_with_given_arrays(self):
        branches = "\n".join(
            f"@[noinline]\nfunc c{i} (x: U32): U32 =>\n  let t = #[x, {i}u32]\n  return at0 t + {i + 1}\n"
            for i in range(9)
        )
        source = f"""
func at0 (xs: #[U32]): U32 => if xs.length > 0 then xs[0] else 0
{branches}
@[noinline]
func run_dyn (a: #[U32]) -> (fns: #[U32 -> U32]) -> (n: U32): U32 =>
  let sum = 0u32
  for i in 0u32 .. n:
    let local_arr = #[i + 1, i + 2]
    let idx = i % fns.length
    if idx < fns.length:
      let f = fns[idx]
      sum := self + at0 local_arr + f (at0 a + i) + at0 local_arr + at0 a
  return sum

io main (n: U32): U32 =>
  let a = #[10u32, 20u32]
  let fns: #[U32 -> U32] = #[c0, c1, c2, c3, c4, c5, c6, c7, c8]
  return run_dyn a fns n
"""
        w128, _ = self.build_sq("ci9", source, "--heap-mb", "128")
        w512, wat512 = self.build_sq("ci9", source, "--heap-mb", "512")
        self.assertIn("call_indirect", wat512)
        self.assertEqual(cli("run", w512, "main", "25"), cli("run", w128, "main", "25"))

    def test_compact_carries_uses_byte_scaled_thresholds(self):
        source = """
@[noinline]
func step (n: U32): U32 =>
  let acc = #[1u32, 2u32]
  for i in 0u32 .. n:
    let tmp = #[i, i + 1]
    let a0 = if 0u32 < acc.length then acc[0] else 0u32
    let t0 = if 0u32 < tmp.length then tmp[0] else 0u32
    let t1 = if 1u32 < tmp.length then tmp[1] else 0u32
    acc := #[a0 + t0, t1]
  let r0 = if 0u32 < acc.length then acc[0] else 0u32
  let r1 = if 1u32 < acc.length then acc[1] else 0u32
  return r0 + r1

io run (n: U32): U32 => return step n
"""
        for heap in ("128", "512"):
            wasm, wat = self.build_sq("compact", source, "--heap-mb", heap)
            body, = re.findall(r"^  \(func \$named\.step#.*?(?=^  \()", wat, re.M | re.S)
            self.assertIn("i32.const 1024", body)
            self.assertIn("i64.const 1048576", body)
            self.assertNotIn("i64.const 65536", body)
            self.assertEqual(cli("run", wasm, "run", "100"), "5051")

    def test_unused_view_precheck_unlocks_known_cases_and_inlining(self):
        cases = "\n".join(
            f"    {i} => $S{i} {{ at: words.get {i % 4} |> Maybe.unwrap_or 0 }}"
            if i % 3 != 0 else f"    {i} => $S{i}"
            for i in range(1, 22)
        )
        ctors = "\n".join(
            f"  | $S{i} {{ at: U32 }}" if i % 3 != 0 else f"  | $S{i}"
            for i in range(1, 22)
        )
        source = f"""
type Shape is data =
  | $S0
{ctors}

@[noinline]
func read_view (words: &[U32]) -> (tag: U32): Shape => return
  case tag of
{cases}
    _ => $S0

@[noinline]
func tag_only (xs: #[U32]) -> (tag: U32): U32 =>
  return case read_view xs[..] tag of
    $S0 => 100
    $S1 _ => 101
    $S2 _ => 102
    $S3 => 103
    $S4 _ => 104
    $S5 _ => 105
    $S6 => 106
    $S7 _ => 107
    $S8 _ => 108
    $S9 => 109
    $S10 _ => 110
    $S11 _ => 111
    $S12 => 112
    $S13 _ => 113
    $S14 _ => 114
    $S15 => 115
    $S16 _ => 116
    $S17 _ => 117
    $S18 => 118
    $S19 _ => 119
    $S20 _ => 120
    $S21 => 121

@[noinline]
func read_field (xs: #[U32]) -> (tag: U32): U32 =>
  return case read_view xs[..] tag of
    $S1 {{ at }} => at + 1
    $S4 {{ at }} => at + 4
    _ => 0

@[noinline]
func slice_must_trap (xs: #[U32]) -> (start: U32) -> (count: U32): U32 =>
  if count != 0:
    let _ = xs.slice start count
  return 77

io run_tag (tag: U32): U32 => return tag_only #[10, 20, 30, 40] tag
io run_field (tag: U32): U32 => return read_field #[10, 20, 30, 40] tag
io run_slice (count: U32): U32 => return slice_must_trap #[10, 20] 1 count
"""
        for heap in ("128", "512"):
            wasm, wat = self.build_sq("view_kc", source, "--heap-mb", heap)
            tag_body, = re.findall(r"^  \(func \$worker\.tag_only\b.*?(?=^  \()", wat, re.M | re.S)
            field_body, = re.findall(r"^  \(func \$worker\.read_field\b.*?(?=^  \()", wat, re.M | re.S)
            # Tag-only copy of read_view should be folded by known_cases, inlined into tag_only,
            # and stripped of dead view setup loads.
            self.assertNotIn("call $part.worker.read_view", tag_body)
            self.assertNotIn("i32.gt_u", tag_body)
            self.assertNotIn("i32.load", tag_body)
            self.assertIn("call $part.worker.read_view", field_body)
            self.assertEqual(cli("run", wasm, "run_tag", "0"), "100")
            self.assertEqual(cli("run", wasm, "run_tag", "7"), "107")
            self.assertEqual(cli("run", wasm, "run_tag", "21"), "121")
            self.assertEqual(cli("run", wasm, "run_tag", "99"), "100")
            self.assertEqual(cli("run", wasm, "run_field", "1"), "21")
            self.assertEqual(cli("run", wasm, "run_field", "4"), "14")
            self.assertEqual(cli("run", wasm, "run_field", "3"), "0")
            self.assertEqual(cli("run", wasm, "run_slice", "1"), "77")
            cli("run", wasm, "run_slice", "5", status=3)
