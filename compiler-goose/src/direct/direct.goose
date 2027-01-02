// Direct backend entry: one Wasm function per `(binding, concrete type)`
// instance reached from the entry module's exports, with fixed layouts and
// no cross-call analysis.
//
// Direct Wasm backend driver. The generator's three stores
// (types, the Wasm module and the emitter state) are roots owned by
// `compile`; the Wasm bytes and a failure's message go to the caller's
// buffers.
namespace squid_direct;
namespace core = squid_check_core;
namespace types = squid_check_types;
namespace emit = squid_direct_emit;
namespace wasmty = squid_direct_types;
namespace wasm = squid_direct_writer;
import std;
import phase_profile;
import check.core;
import check.storage_types;
import check.types;
import check.diagnostic_code;
import check.wire_schema;
import direct.writer;
import direct.unused;
import direct.given;
import direct.joined;
import direct.known_cases;
import direct.equal;
import direct.prune;
import direct.remembered;
import direct.sure;
import direct.unread;
import direct.operations;
import direct.relocations;
import direct.types;
import direct.emit;
import direct.function;
import direct.fork_reach;
import direct.leaving_closures;
import direct.lambda_sets;

type Module = core::Module;
type Body = core::Body;
type Ty = u32;
type Error = wasmty::Error;
type Generator = emit::Generator;
type Code = squid_check_diagnostic_code::Code;

// `failed`: `unit`, `span` and `code` describe the diagnostic and `message`
// holds its detail. Otherwise `bytes` holds the Wasm module.
struct Result { failed: bool = false, unit: u32 = 0, span: core::Span = core::Span { 0, 0 }, code: Code = squid_check_diagnostic_code::Code.storage_unsupported, emitted_functions: i64 = 0, sparks_vectorized: i64 = 0, sparks_scalar_fallback: i64 = 0, staged_dep_units_valid: bool = false, staged_value_digest: u64 = 0 }

fn compile(units: const Module[:], entry: u32, bytes: u8[>..<]&, message: u8[>..<]&, build_inputs:i64 = -1) -> Result {
    var staged_units: u32[>..<] = [];
    return compileWithStaged(units, entry, bytes, message, staged_units, build_inputs);
}

fn compileWithStaged(units: const Module[:], entry: u32, bytes: u8[>..<]&, message: u8[>..<]&, staged_units: u32[>..<]&, build_inputs:i64 = -1) -> Result {
    var types = wasmty::Types { units: units, .. };
    wasmty::init(types);
    var module = wasm::Module { .. };
    var state = emit::State { .. };
    let res = compileWith(units, entry, types, module, state, bytes, message, build_inputs);
    if !res.failed && state.staged_dep_units_valid {
        staged_units.append(state.staged_dep_units[..]);
    }
    return res;
}

fn compileWithStagedAndAnalysis(units: const Module[:], entry: u32, pinfo: const squid_check_wire_schema::ProgramInfo&, bytes: u8[>..<]&, message: u8[>..<]&, staged_units: u32[>..<]&, build_inputs:i64 = -1) -> Result {
    var types = wasmty::Types { units: units, .. };
    wasmty::init(types);
    var module = wasm::Module { .. };
    var state = emit::State { .. };
    let res = compileWithAnalysis(units, entry, types, module, state, pinfo, bytes, message, build_inputs);
    if !res.failed && state.staged_dep_units_valid {
        staged_units.append(state.staged_dep_units[..]);
    }
    return res;
}


fn compileTrackedWithAnalysis(units: const Module[:], entry: u32, types: wasmty::Types&, module: wasm::Module&, state: emit::State&, pinfo: const squid_check_wire_schema::ProgramInfo&, bytes: u8[>..<]&, message: u8[>..<]&, build_inputs:i64 = -1) -> Result {
    let r_ti = squid_phase_profile::region("direct.types_init", entry, 0, 0);
    wasmty::init(types);
    r_ti.exit();
    state.track_deps = true;
    return compileWithAnalysis(units, entry, types, module, state, pinfo, bytes, message, build_inputs);
}

fn finishCompile(entry: u32, module: const wasm::Module&, state: const emit::State&, error: Error, message: u8[>..<]&) -> Result {
    emit::reapDeferredEmitPool();
    if error != Error.none {
        if !state.has_failure {
            message.append("Direct backend: unsupported program");
            return Result { failed: true, unit: entry };
        }
        let failure = state.failure;
        message.append(state.text[failure.message.start..failure.message.start + failure.message.len]);
        return Result { failed: true, unit: failure.unit, span: failure.span, code: failure.code };
    }
    return Result { emitted_functions: module.functions.len, sparks_vectorized: state.sparks_vectorized, sparks_scalar_fallback: state.sparks_scalar_fallback, staged_dep_units_valid: state.staged_dep_units_valid, staged_value_digest: state.staged_value_digest };
}

fn compileWith(units: const Module[:], entry: u32, types: wasmty::Types&, module: wasm::Module&, state: emit::State&, bytes: u8[>..<]&, message: u8[>..<]&, build_inputs:i64 = -1) -> Result {
    var g = Generator { types: types, module: module, s: state, units: units, build_inputs:build_inputs };
    let error = build(g, entry, bytes);
    return finishCompile(entry, module, state, error, message);
}

fn compileWithAnalysis(units: const Module[:], entry: u32, types: wasmty::Types&, module: wasm::Module&, state: emit::State&, pinfo: const squid_check_wire_schema::ProgramInfo&, bytes: u8[>..<]&, message: u8[>..<]&, build_inputs:i64 = -1) -> Result {
    var g = Generator { types: types, module: module, s: state, units: units, build_inputs:build_inputs };
    let error = buildWithAnalysis(g, entry, pinfo, bytes);
    return finishCompile(entry, module, state, error, message);
}

// Whether pool instance `left` initializes before `right`.
fn poolBefore(g: const Generator&, left: u32, right: u32) -> bool {
    let a = g.s.instances[left].key;
    let b = g.s.instances[right].key;
    if a.unit != b.unit { return a.unit < b.unit; }
    if a.id != b.id { return a.id < b.id; }
    return left < right;
}

fn build(g: Generator&, entry: u32, bytes: u8[>..<]&) -> Error {
    if !g.hasUnit(entry) { return Error.unsupported; }
    var pinfo = squid_check_wire_schema::ProgramInfo {};
    squid_check_wire_schema::analyze(g.units, entry, pinfo);
    if pinfo.issue.failed {
        var err_unit = pinfo.issue.unit;
        if !g.hasUnit(err_unit) { err_unit = entry; }
        return g.failSpanCode(err_unit, pinfo.issue.span, pinfo.issue.code, pinfo.issue.message);
    }
    return buildWithAnalysis(g, entry, pinfo, bytes);
}

fn isEmittedBody(body: const Body&) -> bool {
    return body.exported || (wasm::testModeEnabled() && body.test_kind != 0);
}
fn emitTestMetadata(module: wasm::Module&, m: const Module&) {
    var count: u32 = 0;
    for body in m.bodies {
        if body.test_kind != 0 { count++; }
    }
    if count == 0 { return; }
    var section: u8[>..<] = [];
    section.push(1);
    wasm::uleb(section, count);
    for body in m.bodies {
        if body.test_kind == 0 { continue; }
        section.push(body.test_kind - 1);
        wasm::name(section, m.name(body.declaration_name));
        wasm::name(section, m.name(body.test_name));
        wasm::name(section, "");
        wasm::uleb(section, body.test_line);
    }
    module.custom("squid:tests", section[..]);
}
fn emitTrapMetadata(module: wasm::Module&, state: const emit::State&) {
    if state.traps.len == 0 { return; }
    var section: u8[>..<] = [];
    section.push(1);
    wasm::word(section, state.traps.len as u32);
    for entry in state.traps {
        section.push(entry.kind);
        wasm::word(section, entry.unit);
        wasm::word(section, entry.start);
        wasm::word(section, entry.end);
        wasm::word(section, entry.message_len);
        let msg_start = entry.message_start as i64;
        let msg_end = msg_start + (entry.message_len as i64);
        wasm::raw(section, state.trap_text[msg_start..msg_end]);
    }
    module.setCustom("squid:traps", section[..]);
}
fn emitColdMetadata(g: Generator&) {
    var funcs: u32[>..<] = [];
    for inst in g.s.instances {
        if inst.key.kind != emit::InstanceKind.named { continue; }
        if !g.hasUnit(inst.key.unit) { continue; }
        let unit .= g.units[inst.key.unit - 1];
        if inst.key.id >= unit.bindings.len { continue; }
        if unit.binding(inst.key.id).capability_parameters.inline_hint == squid_parse_ast::compiler_hint_cold {
            funcs.push(inst.function);
        }
    }
    for sp in g.s.worker_specs {
        if !g.hasUnit(sp.unit) { continue; }
        let unit .= g.units[sp.unit - 1];
        for si in 0..(sp.scc_len as i64) {
            let bid = sp.scc_bindings[si];
            if bid >= unit.bindings.len { continue; }
            if unit.binding(bid).capability_parameters.inline_hint == squid_parse_ast::compiler_hint_cold {
                funcs.push(sp.scc_fns[si]);
            }
        }
    }
    if funcs.len == 0 { return; }
    var section: u8[>..<] = [];
    section.push(1);
    wasm::uleb(section, funcs.len as! u64);
    for fn_idx in funcs {
        wasm::uleb(section, fn_idx as! u64);
    }
    g.module.setCustom("squid:cold", section[..]);
}
fn hasTrace(unit: const Module&) -> bool {
    for node in unit.nodes {
        if node.tag == core::Tag.trace { return true; }
    }
    return false;
}
fn hasSingleShotRodataView(g: const Generator&) -> bool {
    if !wasm::singleShotEnabled() { return false; }
    for unit in g.units {
        for nid in 1..unit.nodes.len {
            let n = unit.nodes[nid];
            if n.tag != core::Tag.storage { continue; }
            let sop, sok = squid_check_storage_ops::opFromCode(n.c);
            if sok != squid_error::Error.none { continue; }
            if !squid_check_storage_ops::formsView(sop) { continue; }
            let ch = unit.children(nid as u32);
            if ch.len == 0 { continue; }
            let base_n = unit.node(ch[0]);
            var ref_node: u32 = 0;
            if base_n.tag == core::Tag.reference {
                ref_node = ch[0];
            } else if base_n.tag == core::Tag.project && unit.node(base_n.a).tag == core::Tag.reference {
                ref_node = base_n.a;
            }
            if ref_node != 0 {
                let target = g.resolve(unit, unit.reference(ref_node));
                if g.hasUnit(target.unit) {
                    let tm .= g.units[target.unit - 1];
                    let body .= tm.body(target.binding);
                    if body && !body.is_function && body.scheme.variables.len == 0 { return true; }
                }
            }
        }
    }
    return false;
}
fn buildWithAnalysis(g: Generator&, entry: u32, pinfo: const squid_check_wire_schema::ProgramInfo&, bytes: u8[>..<]&) -> Error {
    if !g.hasUnit(entry) { return Error.unsupported; }
    g.s.rt_flags_known = true;
    g.s.rt_has_fork = pinfo.has_fork;
    if pinfo.has_fork { g.s.fork_free_digest = squid_direct_fork_reach::analyze(g.units, g.s.fork_free); }
    squid_direct_leaving_closures::analyze(g.units, g.s.leaving_closures);
    g.s.rt_has_persistent = pinfo.has_persistent_state;
    g.s.kernels.append(pinfo.kernels[..]);
    g.s.processes.append(pinfo.processes[..]);
    g.s.wire_word_tags.append(pinfo.word_tags[..]);
    let fb_obs, fb_at_bits = squid_direct_function::analyzeFloatBitsObservable(g, entry, pinfo);
    g.s.float_bits_observable = fb_obs;
    g.s.float_bits_canon_at_bits = fb_at_bits;
    g.ensureAssociatedIndex();
    squid_direct_lambda_sets::analyze(g, entry);
    let m .= g.units[entry - 1];
    var entries: u8[>..<] = [];
    var constants: u8[>..<] = [];
    var inits: u32[>..<] = [];
    var count: u32 = 0;
    // Host callback imports precede every defined function. Also detect
    // read-only host view exports, parallel dispatch imports, and std/sys_wire
    // batching hooks before emission begins.
    squid_direct_function::discoverSysWire(g);
    var has_parallel_spark = false;
    for unit in g.units {
        for sp in unit.sparks {
            if sp.is_parallel { has_parallel_spark = true; break; }
        }
        if !has_parallel_spark && squid_direct_function::unitMayParallelBatch(g, unit) {
            has_parallel_spark = true;
        }
        if has_parallel_spark { break; }
    }
    // With no dispatch import, batches and sparks use their existing local lowering.
    if has_parallel_spark && wasm::parallelDispatchEnabled() {
        let par_sig = g.module.signature([wasm::VT_i32], [wasm::VT_i32]);
        g.s.par_dispatch_import = g.module.importFunction("squid:par", "dispatch", par_sig);
    }
    // A worker cannot call the host, so that a program with traces has none that create arrays.
    var has_trace = false;
    for unit in g.units { if hasTrace(unit) { has_trace = true; break; } }
    g.s.par_storage = g.s.par_dispatch_import != 0xffffffff && !has_trace && squid_direct_function::needsParallelStorage(g);
    wasm::setParallelStorage(g.s.par_storage);
    for unit in g.units {
        if !hasTrace(unit) { continue; }
        let trace_sig = g.module.signature([wasm::VT_i32, wasm::VT_i32], []);
        g.s.trace_import = g.module.importFunction("squid:debug", "trace", trace_sig);
        break;
    }
    for at in 0..m.bodies.len {
        if !isEmittedBody(m.bodies[at]) { continue; }
        let parameter, has_parameter, error = exportedParameter(g, m, m.bodies[at]);
        if error != Error.none { return error; }
        if !has_parameter { continue; }
        let first, second, is_callback = squid_direct_function::callbackAbi(g, parameter);
        if is_callback {
            let import_id = squid_direct_function::hostImport(g, first, second);
            if squid_direct_function::isView(second) {
                squid_direct_function::ensureHostRoExport(g);
            }
        } else {
            let _, _, is_pair = squid_direct_function::hostPairAbi(g, parameter);
            let pkind, pok = squid_direct_function::abiKind(g, parameter);
            if is_pair || (pok && squid_direct_function::isView(pkind)) {
                squid_direct_function::ensureHostRoExport(g);
            }
        }
    }
    if hasSingleShotRodataView(g) {
        squid_direct_function::ensureHostRoExport(g);
    }
    // A staged packet must be private until export return. Callback imports
    // could expose or relocate the input bank, and state/fork can outlive it.
    if !wasm::singleShotEnabled() && g.module.imports.len == 0 && !pinfo.has_fork && !pinfo.has_persistent_state {
        for body in m.bodies {
            if isEmittedBody(body) && squid_direct_function::responseAllocationSite(m, body) != 0 {
                squid_direct_function::enableResponseStaging(g, entry);
                break;
            }
        }
    }
    let r_exp = squid_phase_profile::region("direct.exports", entry, 0, 0);
    for at in 0..m.bodies.len {
        if !isEmittedBody(m.bodies[at]) { continue; }
        let parameter, has_parameter, error = exportedParameter(g, m, m.bodies[at]);
        if error != Error.none { r_exp.exit(); return error; }
        if !has_parameter { continue; }
        let emitted = squid_direct_function::emitExport(g, m, m.bodies[at], entries);
        if emitted != Error.none { r_exp.exit(); return emitted; }
        count += 1;
    }
    for at in 0..m.bodies.len {
        if !isEmittedBody(m.bodies[at]) { continue; }
        let parameter, has_parameter, error = exportedParameter(g, m, m.bodies[at]);
        if error != Error.none { r_exp.exit(); return error; }
        if has_parameter { continue; }
        let init_function, error = squid_direct_function::emitConstantExport(g, m, m.bodies[at], constants);
        if error != Error.none { r_exp.exit(); return error; }
        inits.push(init_function);
    }
    let kernel_exports, kerr = squid_direct_function::emitKernelExports(g, m, entries);
    if kerr != Error.none { r_exp.exit(); return kerr; }
    count += kernel_exports;
    let process_exports, perr = squid_direct_function::emitProcessExports(g, m, entries);
    if perr != Error.none { r_exp.exit(); return perr; }
    count += process_exports;
    r_exp.exit();
    if count == 0 && inits.len == 0 { return g.failCode(m, 0, squid_check_diagnostic_code::Code.no_entry, "the entry module exports nothing"); }
    let r_emit = squid_phase_profile::region("direct.emit_all", entry, 0, 0);
    let emitted = g.emitAll();
    r_emit.exitWithItems(0, g.module.functions.len);
    if emitted != Error.none { return emitted; }
    if g.s.seq_rt_ready { squid_direct_function::patchSeqReleaseEntries(g, inits[..]); }
    var starts: u32[>..<] = [];
    if g.s.static_strings.len != 0 {
        // Static string owners MUST run first so slot k == persistent_split + k * entry_bytes, gen == 1.
        starts.push(squid_direct_function::staticStringInits(g, m));
    }
    var pools: u32[>..<] = [];
    for pool_id in g.s.pool_order { pools.push(pool_id); }
    // Insertion sort: a program reads few array constants.
    for at in 1..pools.len {
        let moved = pools[at];
        var hole = at;
        while hole > 0 && poolBefore(g, moved, pools[hole - 1]) {
            pools[hole] = pools[hole - 1];
            hole -= 1;
        }
        pools[hole] = moved;
    }
    if pools.len != 0 {
        let pool_function, error = squid_direct_function::poolInits(g, m, pools[..]);
        if error != Error.none { return error; }
        starts.push(pool_function);
    }
    for init_function in inits { starts.push(init_function); }
    if starts.len != 0 {
        let start_function = squid_direct_function::startFunction(g, m, starts[..]);
        g.module.start = start_function;
        g.module.has_start = true;
    }
    let failure, has_summary = g.summary();
    if has_summary {
        g.s.failure = failure;
        g.s.has_failure = true;
        return Error.unsupported;
    }
    var abi: u8[>..<] = [];
    abi.push(8);
    wasm::uleb(abi, count);
    wasm::raw(abi, entries[..]);
    wasm::uleb(abi, inits.len as! u64);
    wasm::raw(abi, constants[..]);
    g.module.custom("squid:abi", abi[..]);
    if wasm::testModeEnabled() { emitTestMetadata(g.module, m); }
    emitTrapMetadata(g.module, g.s);
    emitColdMetadata(g);
    squid_direct_function::reportDecisionTotals(g);
    if g.s.par_dispatch_import != 0xffffffff && !g.s.exported_par_table {
        g.s.exported_par_table = true;
        let par_run = squid_direct_function::emitParRunHelper(g);
        g.module.exportItem("squid:par_run", wasm::EXPORT_function, par_run);
    }
    let trace_memory = g.s.trace_import != 0xffffffff && g.module.has_memory;
    if trace_memory { g.module.setCustom("squid:debug", [1 as u8]); }
    if (g.s.traps.len != 0 || trace_memory) && !g.s.exported_storage && g.module.has_memory {
        g.module.exportItem("squid:memory", wasm::EXPORT_memory, 0);
    }
    if count != 0 && !wasm::singleShotEnabled() { squid_direct_function::emitInvocationFinish(g, m); }
    for si in 1..g.s.staged_dep_units.len {
        let key = g.s.staged_dep_units[si];
        var sj = si;
        while sj > 0 && g.s.staged_dep_units[sj - 1] > key {
            g.s.staged_dep_units[sj] = g.s.staged_dep_units[sj - 1];
            sj -= 1;
        }
        g.s.staged_dep_units[sj] = key;
    }
    g.s.staged_dep_units_valid = true;
    var ss_rodata_end: u32 = squid_direct_runtime::arenaStart();
    if g.s.ss_static_cursor > ss_rodata_end {
        ss_rodata_end = (g.s.ss_static_cursor + 15) & 0xfffffff0;
    } else if g.s.ss_bss_bytes != 0 {
        ss_rodata_end = (squid_direct_runtime::arenaStart() + g.s.ss_bss_bytes + 15) & 0xfffffff0;
    }
    if g.module.data.len != 0 && g.module.data_segments.len == 0 {
        let rbase = if g.s.rodata_started { g.s.rodata_base } else { ss_rodata_end };
        g.module.data_offset = rbase;
        let rodata_end = (rbase + (g.module.data.len as u32) + 15) & 0xfffffff0;
        if rodata_end > ss_rodata_end { ss_rodata_end = rodata_end; }
    }
    if g.module.data.len != 0 || g.s.ss_bss_bytes != 0 || g.s.ss_static_cursor > squid_direct_runtime::arenaStart() {
        if !g.module.has_memory {
            g.module.has_memory = true;
            g.module.memory_pages = 1;
            g.module.memory_max_pages = if wasm::singleShotEnabled() { 4096 } else { 1 };
        }
        let min_pages = (ss_rodata_end + 0xffff) / 0x10000;
        if g.module.memory_pages < min_pages { g.module.memory_pages = min_pages; }
        if g.module.memory_max_pages < min_pages { g.module.memory_max_pages = min_pages; }
        if g.s.has_rt {
            g.module.globals[g.s.rt.arena_top].init = ss_rodata_end;
            if min_pages > 1 {
                g.module.globals[g.s.rt.page_top].init = min_pages * 65536;
            }
        }
    }
    if wasm::singleShotEnabled() {
        var ss_meta: u8[5] = [1, 0, 0, 0, 0];
        ss_meta[1] = (ss_rodata_end & 0xff) as u8;
        ss_meta[2] = ((ss_rodata_end >> 8) & 0xff) as u8;
        ss_meta[3] = ((ss_rodata_end >> 16) & 0xff) as u8;
        ss_meta[4] = ((ss_rodata_end >> 24) & 0xff) as u8;
        g.module.custom("squid:single_shot", ss_meta[..]);
        if g.s.has_rt {
            g.module.exportItem("squid:alloc_raw", wasm::EXPORT_function, g.s.rt.alloc_raw);
        }
    }
    g.module.memory64 = wasm::memory64Enabled();
    // A later build changes constants of a recorded module in place, so that its bodies stay as they are.
    var effect_sync = squid_direct_operations::SyncPlan {};
    squid_direct_function::finishOperations(g, effect_sync);
    if !g.module.memory64 && !squid_direct_relocations::isRecording() {
        let r_unused = squid_phase_profile::region("direct.unused", entry, 0, 0);
        var reader = squid_direct_unused::Pass { keeps_bodies: true, .. };
        if g.s.has_rt && g.s.rt.layout.flat_owners != 0 { squid_direct_function::findArrayParameters(g); }
        squid_direct_equal::run(g.module);
        wasm::inlineAll(g.module);
        if g.s.has_rt { reader.next_array = g.s.rt.owner_top; }
        squid_direct_given::run(g.module, reader);
        squid_direct_unused::run(g.module, reader);
        var shortened: bool[>..<] = [];
        if squid_direct_known_cases::run(g.module, reader, shortened) {
            var inlined_into: bool[>..<] = [];
            wasm::inlineSelected(g.module, shortened[..], inlined_into);
            squid_direct_unused::cleanSelected(g.module, reader, inlined_into[..]);
        }
        squid_direct_prune::run(g.module);
        squid_direct_unused::resetSummaries(g.module, reader);
        squid_direct_joined::run(g.module, reader);
        let joined = g.module.functions.len;
        squid_direct_prune::run(g.module);
        if g.module.functions.len != joined { squid_direct_unused::resetSummaries(g.module, reader); }
        var env_globals: u32[>..<] = [];
        for item in effect_sync.promoted { env_globals.push(item.global); }
        squid_direct_remembered::runWithEffects(g.module, reader, true, env_globals[..]);
        squid_direct_sure::run(g.module, reader);
        if wasm::trustOwners() {
            // Nobody reads most generations now, nor what only led to them.
            var all: bool[>..<] = [];
            all.resize(g.module.functions.len, true);
            squid_direct_unused::cleanSelected(g.module, reader, all[..]);
        }
        // Inline monomorphic effect handlers once generation checks and unused
        // results are gone, so `remembered` can CSE env and owner-table loads
        // across adjacent effect calls in the same caller.
        var effect_changed: bool[>..<] = [];
        squid_direct_joined::runEffects(g.module, reader, effect_changed);
        var effect_candidates: bool[>..<] = [];
        effect_candidates.resize(g.module.functions.len, false);
        var has_effect_candidates = false;
        for fn_item, idx in g.module.functions {
            if !fn_item.effect_handler || fn_item.separate || fn_item.is_constant || fn_item.prepares || fn_item.traces ||
                fn_item.body.len == 0 || fn_item.body.len > 900 ||
                squid_direct_unused::isRuntime(g.module, (g.module.imports.len + idx) as! u32) { continue; }
            if !squid_direct_unused::read(g.module, reader, idx) { continue; }
            var calls: i64 = 0;
            var writes = false;
            var has_loop = false;
            for step in reader.steps {
                if step.opcode == wasm::OP_loop { has_loop = true; break; }
                if step.opcode == wasm::OP_call || step.opcode == wasm::OP_call_indirect ||
                    step.opcode == wasm::OP_return_call || step.opcode == wasm::OP_return_call_indirect { calls += 1; }
                else if squid_direct_unused::isStore(step.opcode) ||
                    (step.opcode == wasm::OP_prefix_fc && step.pushes == 0) ||
                    (step.opcode == wasm::OP_prefix_fd && step.pushes == 0) { writes = true; }
            }
            if has_loop { continue; }
            // Admit read-only effect getters (up to 560 code bytes, <= 1 call) so `remembered`
            // can CSE their env/owner-table loads across adjacent calls, plus tiny leaf handlers.
            let ok_ro = !writes && calls <= 1;
            let ok_tiny = calls == 0 && fn_item.body.len <= 200;
            if ok_ro || ok_tiny {
                effect_candidates[idx] = true;
                has_effect_candidates = true;
            }
        }
        if has_effect_candidates {
            var inlined_into: bool[>..<] = [];
            wasm::inlineEffects(g.module, effect_candidates[..], 560, inlined_into);
            for was_inlined, idx in inlined_into {
                if was_inlined { effect_changed[idx] = true; }
            }
        }
        squid_direct_remembered::runWithEffects(g.module, reader, false, env_globals[..]);
        var any_effect_changed = false;
        for c in effect_changed { if c { any_effect_changed = true; break; } }
        if any_effect_changed {
            squid_direct_unused::cleanSelected(g.module, reader, effect_changed[..]);
        }
        squid_direct_unread::run(g.module, reader);
        if squid_direct_operations::trimUnused(g.module, effect_sync) {
            squid_direct_prune::run(g.module);
        }
        r_unused.exitWithItems(g.module.functions.len, g.module.text.len);
    }
    let r_asm = squid_phase_profile::region("direct.assemble", entry, 0, 0);
    wasm::assemble(g.module, bytes);
    r_asm.exitWithItems(g.module.functions.len, bytes.len);
    return Error.none;
}

// The parameter type of an exported function, or of an exported constant
// whose value is a function; absent for an exported scalar constant.
fn exportedParameter(g: Generator&, m: const Module&, body: const Body&) -> Ty, bool, Error {
    if squid_check_storage_types::hasIndexProof(m.types, m.binding(body.binding).ty) {
        return 0, false, g.failCode(m, body.root, squid_check_diagnostic_code::Code.entry_type, "Index proofs cannot cross the host ABI");
    }
    let has_unhandled, eff_name = unhandledEffect(g, m, m.binding(body.binding).ty);
    if has_unhandled {
        g.failOpenCode(m, body.root, squid_check_diagnostic_code::Code.entry_type);
        g.put("an exported function cannot leave source effects unhandled");
        if eff_name.len != 0 {
            g.put(" (unhandled: ");
            g.put(eff_name);
            g.put(")");
        }
        g.put("; handle with `with ...:` or `do <provider>:`");
        return 0, false, g.failClose();
    }
    if body.is_function {
        let parameters = m.bodyParameters(body);
        if parameters.len != 1 { return 0, false, g.fail(m, body.root, "io entry functions take exactly one parameter"); }
        let lowered, error = g.types.lower(m, parameters[0].ty, wasmty::Env {});
        if error != Error.none { return 0, false, g.failCode(m, body.root, squid_check_diagnostic_code::Code.entry_type, "an exported binding needs a concrete type"); }
        return lowered, true, Error.none;
    }
    let ty, error = g.types.lower(m, m.binding(body.binding).ty, wasmty::Env {});
    if error != Error.none { return 0, false, g.failCode(m, body.root, squid_check_diagnostic_code::Code.entry_type, "an exported binding needs a concrete type"); }
    let n = g.types.node(ty);
    if n.tag == wasmty::Tag.function { return n.a, true, Error.none; }
    return 0, false, Error.none;
}

// Whether the outer arrow of `ty` has an effect other than Foreign, plus its diagnostic name if known.
fn lookupOperationName(m: const Module&, id: types::NominalIdentity) -> const u8[:] {
    for entry in m.operation_names {
        if entry.identity.unit == id.unit && entry.identity.decl == id.decl {
            if entry.diagnostic_name.len != 0 { return m.name(entry.diagnostic_name); }
        }
    }
    return "";
}
fn unhandledEffect(g: const Generator&, m: const Module&, ty: types::Id) -> bool, const u8[:] {
    var arrow = ty;
    var n = m.types.node(arrow);
    while n.tag == types::Tag.forall || n.tag == types::Tag.usage {
        arrow = n.a;
        n = m.types.node(arrow);
    }
    if n.tag != types::Tag.function || n.c == 0 { return false, ""; }
    for label in m.types.rowLabels(n.c) {
        let operation = m.types.operation(label);
        let foreign = operation.identity.unit == 0 && operation.identity.decl == 1 && operation.instance.unit == 0 && operation.instance.decl == 0 && operation.arguments.len == 0;
        if !foreign {
            let local_name = lookupOperationName(m, operation.identity);
            if local_name.len != 0 { return true, local_name; }
            if operation.identity.unit != 0 && g.hasUnit(operation.identity.unit) {
                let home_name = lookupOperationName(g.units[operation.identity.unit - 1], operation.identity);
                if home_name.len != 0 { return true, home_name; }
            }
            return true, "";
        }
    }
    return false, "";
}
