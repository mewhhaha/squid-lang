// Evaluate closed Core values before writing the caller's Wasm body.
namespace squid_direct_function;
import .function;
import check.scalar_ops;
import backend.native_assets;
import backend.collection_ops;
import support.pooled_buffer;
reusable[] var part_runs:StagePart[>..]=[];
reusable[] var aggregate_runs:StageAggregate[>..]=[];
reusable[] var binding_runs:StageBinding[>..]=[];
var stage_global_keys: u64[256] = [0; 256];
var stage_global_bits: u32[256] = [0; 256];
var stage_global_ty: u32[256] = [0; 256];
var stage_global_high: u32[256] = [0; 256];
var stage_global_len: i64 = 0;
import check.typed_staging;
import support.native;

struct StageValue { bits: u32 = 0, ty: u32 = squid_check_types::unit, returning_to: u32 = 0, high: u32 = 0 }
struct StageFunction { unit: u32, target: u32, captures: u32, count: u32, named: bool }
reusable[] var stage_function_runs:StageFunction[>..]=[];
let stage_function: u32 = 0xfffffffe;
struct StageBinding { binding: u32, value: StageValue }
// Scalar values keep their original bits. Aggregates refer to immutable member
// ranges so that bindings and calls can share values during evaluation.

struct StagePart { name: u32 = 0, value: StageValue = StageValue {} }
struct StageAggregate { kind: squid_check_core::Tag, start: u32, len: u32, tag: u32, nom_unit: u32 = 0, nom_decl: u32 = 0 }
let stage_aggregate: u32 = 0xffffffff;
struct Stage {
    parts: squid_support_pooled_buffer::Buffer<StagePart> = squid_support_pooled_buffer::Buffer<StagePart>{..},
    aggregates: squid_support_pooled_buffer::Buffer<StageAggregate> = squid_support_pooled_buffer::Buffer<StageAggregate>{..},
    bindings: squid_support_pooled_buffer::Buffer<StageBinding> = squid_support_pooled_buffer::Buffer<StageBinding>{..},
    functions: squid_support_pooled_buffer::Buffer<StageFunction> = squid_support_pooled_buffer::Buffer<StageFunction>{..},
    remaining: i64 = 262144,
    break_target: u32 = 0,
    break_continue: bool = false,
    break_values_start: u32 = 0,
    break_values_len: u32 = 0,
    failure: Chars = "",
    failure_buf: u8[256] = [0; 256],
    failure_len: i64 = 0,
}

fn stageFailureText(s: const Stage&) -> Chars {
    if s.failure_len != 0 { return s.failure_buf[..s.failure_len]; }
    return s.failure;
}

fn stopStage(s: Stage&, message: Chars) -> StageValue {
    if s.failure.len == 0 { s.failure = message; }
    return StageValue {};
}

fn stopStagePanic(s: Stage&, message: Chars) -> StageValue {
    if s.failure.len == 0 {
        let prefix: Chars = "#run trapped: ";
        var at: i64 = 0;
        for b in prefix {
            if at >= 256 { break; }
            s.failure_buf[at] = b;
            at += 1;
        }
        for b in message {
            if at >= 256 { break; }
            s.failure_buf[at] = b;
            at += 1;
        }
        s.failure_len = at;
        s.failure = "#run trapped";
    }
    return StageValue {};
}

recursive fn hashStageValue(g: Generator&, s: const Stage&, v: StageValue, depth: i64) {
    g.mixStagedDigest(v.ty as u64);
    if depth >= 64 { return; }
    if v.ty == stage_function {
        let fun = s.functions.items[v.bits];
        g.mixStagedDigest(fun.unit as u64);
        g.mixStagedDigest(fun.target as u64);
        g.mixStagedDigest(fun.count as u64);
        return;
    }
    if v.ty != stage_aggregate {
        g.mixStagedDigest(stageBits(v));
        return;
    }
    let agg = s.aggregates.items[v.bits];
    g.mixStagedDigest(squid_check_core::tagCode(agg.kind) as u64);
    g.mixStagedDigest(agg.len as u64);
    g.mixStagedDigest(agg.tag as u64);
    if agg.kind == squid_check_core::Tag.array && agg.tag != 0 {
        let bytes, found = squid_backend_native_assets::readBuildInput(g.build_inputs, agg.tag);
        if found {
            g.mixStagedDigest(bytes.len as u64);
            for b in bytes { g.mixStagedDigest(b as u64); }
        }
        return;
    }
    for at in 0..(agg.len as i64) {
        let part = s.parts.items[agg.start + at];
        g.mixStagedDigest(part.name as u64);
        hashStageValue(g, s, part.value, depth + 1);
    }
}

fn releaseStage(s: Stage&) {
    stage_global_len = 0;
    squid_support_pooled_buffer::deinit(s.functions, stage_function_runs);
    squid_support_pooled_buffer::deinit(s.parts, part_runs);
    squid_support_pooled_buffer::deinit(s.aggregates, aggregate_runs);
    squid_support_pooled_buffer::deinit(s.bindings, binding_runs);
}

fn recordStageValue(g: Generator&, s: const Stage&, unit: u32, id: u32, value: StageValue) {
    g.mixStagedDigest(((unit as u64) << 32) | (id as u64));
    hashStageValue(g, s, value, 0);
}

fn stagedConstant(g: Generator&, f: Fn&, id: u32) -> Val, Error {
    let m .= g.units[f.unit - 1];
    if m.node(id).c == squid_check_typed_staging::opCode(squid_check_typed_staging::Op.read_input) { return neverVal(), g.fail(m, id, "@build.read needs a surrounding #run"); }
    g.recordStagedDepUnit(m.unit);
    var s = Stage {..};
    let value = evaluateStage(g, f, s, m, id, 0, 0);
    var result = neverVal();
    var error = squid_direct_types::Error.none;
    let failed = stageFailureText(s);
    if failed.len != 0 { error = g.fail(m, id, failed); }
    else {
        recordStageValue(g, s, m.unit, id, value);
        if value.ty != stage_aggregate && value.ty != stage_function { result, error = constant(g, f, id, value.bits, false, value.high); }
        else {
            let ty, lowered = typeOf(g, f, id);
            error = lowered;
            if error == squid_direct_types::Error.none {
                var remaining: i64 = 65536;
                result, error = emitStageValue(g, f, s, value, ty, id, remaining, 0);
            }
        }
    }
    releaseStage(s);
    return result, error;
}

// Only read-only operands use module data. An escaping array or a captured
// build-input snapshot follows normal staged materialization.
fn stagedRodata(g: Generator&, m: const Module&, id: u32, elem_ty: Ty, step: u32) -> squid_direct_emit::RodataEntry, bool {
    let definition = Fn { unit: m.unit, .. };
    var s = Stage {..};
    let value = evaluateStage(g, definition, s, m, id, 0, 0);
    var entry = squid_direct_emit::RodataEntry {};
    var ready = stageFailureText(s).len == 0 && value.ty == stage_aggregate && value.returning_to == 0;
    if ready {
        let array = s.aggregates.items[value.bits];
        ready = array.kind == squid_check_core::Tag.array && array.tag == 0 && array.len < 65536 && rodataFits(g, array.len, step);
        if ready {
            let parts = s.parts.items[array.start..(array.start as i64) + array.len];
            for part in parts {
                if part.value.ty == stage_aggregate || part.value.ty == stage_function || part.value.returning_to != 0 {
                    ready = false;
                    break;
                }
            }
            if ready {
                g.recordStagedDepUnit(m.unit);
                squid_direct_relocations::stagedRead(m.unit, id);
                recordStageValue(g, s, m.unit, id, value);
                entry = beginRodata(g, elem_ty, step, array.len);
                for part in parts { appendRodataScalar(g, step, part.value.bits, part.value.high); }
            }
        }
    }
    releaseStage(s);
    return entry, ready;
}

// Extract a scalar array field from a #run const struct/record directly into .rodata
// without materializing the enclosing struct on the guest heap.
fn stagedRodataField(g: Generator&, m: const Module&, id: u32, field_name: u32, elem_ty: Ty, step: u32) -> squid_direct_emit::RodataEntry, bool {
    let definition = Fn { unit: m.unit, .. };
    var s = Stage {..};
    let value = evaluateStage(g, definition, s, m, id, 0, 0);
    var entry = squid_direct_emit::RodataEntry {};
    var ready = stageFailureText(s).len == 0 && value.ty == stage_aggregate && value.returning_to == 0;
    if ready {
        var cur = value;
        var agg = s.aggregates.items[cur.bits];
        if agg.kind == squid_check_core::Tag.construct && agg.len == 1 {
            let payload = s.parts.items[agg.start].value;
            if payload.ty == stage_aggregate && payload.returning_to == 0 {
                cur = payload;
                agg = s.aggregates.items[cur.bits];
            } else {
                ready = false;
            }
        }
        var found_field = false;
        var field_val = StageValue {};
        if ready && agg.kind == squid_check_core::Tag.record {
            for at in 0..(agg.len as i64) {
                if s.parts.items[agg.start + at].name == field_name {
                    field_val = s.parts.items[agg.start + at].value;
                    found_field = true;
                    break;
                }
            }
        }
        ready = ready && found_field && field_val.ty == stage_aggregate && field_val.returning_to == 0;
        if ready {
            let array = s.aggregates.items[field_val.bits];
            ready = array.kind == squid_check_core::Tag.array && array.tag == 0 && array.len < 65536 && rodataFits(g, array.len, step);
            if ready {
                let parts = s.parts.items[array.start..(array.start as i64) + array.len];
                for part in parts {
                    if part.value.ty == stage_aggregate || part.value.ty == stage_function || part.value.returning_to != 0 {
                        ready = false;
                        break;
                    }
                }
                if ready {
                    g.recordStagedDepUnit(m.unit);
                    squid_direct_relocations::stagedRead(m.unit, id);
                    recordStageValue(g, s, m.unit, id, value);
                    entry = beginRodata(g, elem_ty, step, array.len);
                    for part in parts { appendRodataScalar(g, step, part.value.bits, part.value.high); }
                }
            }
        }
    }
    releaseStage(s);
    return entry, ready;
}

// Project a chain of fields from a #run const struct/record to a scalar constant
// without allocating the enclosing struct.
fn stagedProjectScalar(g: Generator&, m: const Module&, id: u32, field_names: const u32[8]&, field_count: i64) -> u32, u32, bool {
    let definition = Fn { unit: m.unit, .. };
    var s = Stage {..};
    let value = evaluateStage(g, definition, s, m, id, 0, 0);
    var ok = stageFailureText(s).len == 0 && value.ty == stage_aggregate && value.returning_to == 0 && field_count > 0;
    var cur = value;
    for fi in 0..field_count {
        if !ok || cur.ty != stage_aggregate || cur.returning_to != 0 { ok = false; break; }
        var agg = s.aggregates.items[cur.bits];
        if agg.kind == squid_check_core::Tag.construct && agg.len == 1 {
            let payload = s.parts.items[agg.start].value;
            if payload.ty == stage_aggregate && payload.returning_to == 0 {
                cur = payload;
                agg = s.aggregates.items[cur.bits];
            } else {
                ok = false;
                break;
            }
        }
        if agg.kind != squid_check_core::Tag.record { ok = false; break; }
        var found = false;
        for at in 0..(agg.len as i64) {
            if s.parts.items[agg.start + at].name == field_names[fi] {
                cur = s.parts.items[agg.start + at].value;
                found = true;
                break;
            }
        }
        if !found { ok = false; break; }
    }
    var low: u32 = 0;
    var high: u32 = 0;
    if ok && cur.ty != stage_aggregate && cur.ty != stage_function && cur.returning_to == 0 {
        g.recordStagedDepUnit(m.unit);
        squid_direct_relocations::stagedRead(m.unit, id);
        recordStageValue(g, s, m.unit, id, value);
        low = cur.bits;
        high = cur.high;
    } else {
        ok = false;
    }
    releaseStage(s);
    return low, high, ok;
}

fn utf8Next(bytes: Chars, pos: i64) -> u32, i64 {
    let b0 = bytes[pos] as u32;
    if b0 < 0x80 { return b0, pos + 1; }
    if (b0 & 0xe0) == 0xc0 && pos + 1 < bytes.len {
        let cp = ((b0 & 0x1f) << 6) | ((bytes[pos + 1] as u32) & 0x3f);
        return cp, pos + 2;
    }
    if (b0 & 0xf0) == 0xe0 && pos + 2 < bytes.len {
        let cp = ((b0 & 0x0f) << 12) | (((bytes[pos + 1] as u32) & 0x3f) << 6) | ((bytes[pos + 2] as u32) & 0x3f);
        return cp, pos + 3;
    }
    if (b0 & 0xf8) == 0xf0 && pos + 3 < bytes.len {
        let cp = ((b0 & 0x07) << 18) | (((bytes[pos + 1] as u32) & 0x3f) << 12) | (((bytes[pos + 2] as u32) & 0x3f) << 6) | ((bytes[pos + 3] as u32) & 0x3f);
        return cp, pos + 4;
    }
    return b0, pos + 1;
}

fn stageStringValue(s: Stage&, text: Chars) -> StageValue {
    var count: i64 = 0;
    var p: i64 = 0;
    while p < text.len { let _, next = utf8Next(text, p); count += 1; p = next; }
    let start = s.parts.items.len as u32;
    p = 0;
    while p < text.len {
        let cp, next = utf8Next(text, p);
        squid_support_pooled_buffer::push(s.parts, StagePart { 0, StageValue { cp, squid_check_types::u32_type, 0 } }, part_runs);
        p = next;
    }
    let index = s.aggregates.items.len as u32;
    squid_support_pooled_buffer::push(s.aggregates, StageAggregate { squid_check_core::Tag.array, start, count as u32, 0, 0, 0 }, aggregate_runs);
    return StageValue { index, stage_aggregate, 0 };
}

recursive fn stageValueEqual(s: const Stage&, a: StageValue, b: StageValue, depth: i64) -> bool {
    if depth >= 64 { return false; }
    if a.ty != b.ty { return false; }
    if a.ty != stage_aggregate {
        if a.ty == squid_check_types::f32_type {
            return squid_native::f32_from_bits(a.bits) == squid_native::f32_from_bits(b.bits);
        }
        if a.ty == squid_check_types::f64_type {
            return squid_native::f64_from_bits(stageBits(a)) == squid_native::f64_from_bits(stageBits(b));
        }
        return stageBits(a) == stageBits(b);
    }
    let aa = s.aggregates.items[a.bits];
    let ba = s.aggregates.items[b.bits];
    if aa.kind != ba.kind || aa.tag != ba.tag || aa.len != ba.len { return false; }
    for at in 0..(aa.len as i64) {
        if aa.kind == squid_check_core::Tag.record {
            let ap = s.parts.items[aa.start + at];
            var found = false;
            for bt in 0..(ba.len as i64) {
                let bp = s.parts.items[ba.start + bt];
                if bp.name == ap.name {
                    if !stageValueEqual(s, ap.value, bp.value, depth + 1) { return false; }
                    found = true;
                    break;
                }
            }
            if !found { return false; }
        } else {
            if !stageValueEqual(s, s.parts.items[aa.start + at].value, s.parts.items[ba.start + at].value, depth + 1) { return false; }
        }
    }
    return true;
}

fn comptimeFieldDefault(g: Generator&, cf: ComptimeFrame, owner: const Module&) -> u32 {
    for tt in owner.type_tags {
        if tt.has_default && tt.nominal.unit == cf.nominal_unit && tt.nominal.decl == cf.nominal_decl &&
            tt.constructor_tag == cf.ctor_tag && tt.field_name != 0 {
            let spelling = owner.fieldSpelling(tt.field_name);
            if spelling.present && g.types.fieldName(spelling.value) == cf.name_id { return tt.value; }
        }
    }
    return 0;
}

recursive fn evalComptimeMetaStage(g: Generator&, f: const Fn&, s: Stage&, m: const Module&, id: u32, frame: i64, depth: i64) -> StageValue {
    if depth == 0 { stage_global_len = 0; }
    let n = m.node(id);
    if n.c == 0 { return stopStage(s, "comptime field projection cannot be evaluated at compile time"); }
    let fidx = findComptimeFrame(f, n.a);
    if fidx < 0 { return stopStage(s, "comptime metadata outside active #for"); }
    let cf = f.comptime_frames[fidx];
    if n.c == 1 {
        let spell = g.types.spelling(cf.name_id);
        return stageStringValue(s, spell);
    }
    if n.c == 5 { return StageValue { cf.index, squid_check_types::u32_type, 0 }; }
    if n.c == 2 {
        if cf.nominal_unit == 0 { return stageBool(false); }
        let owner .= g.units[cf.nominal_unit - 1];
        g.recordStagedDepUnit(owner.unit);
        return stageBool(comptimeFieldDefault(g, cf, owner) != 0);
    }
    let is_has = n.c == 3 || n.c == 6 || n.c == 8;
    if cf.nominal_unit == 0 {
        if is_has { return stageBool(false); }
        return stopStage(s, "comptime .tag found no matching tag");
    }
    let owner .= g.units[cf.nominal_unit - 1];
    g.recordStagedDepUnit(owner.unit);
    var want_ty: Ty = 0;
    var want_nom = squid_check_types::NominalIdentity { 0, 0 };
    var want_ctor_tag: u32 = 0;
    var want_val = StageValue {};
    if n.c == 3 || n.c == 4 {
        let lt, lerr = g.types.lower(m, n.b, f.env);
        if lerr != squid_direct_types::Error.none { return stopStage(s, "comptime tag type is not concrete"); }
        want_ty = lt;
    } else if n.c == 6 || n.c == 7 {
        let ctor = m.constructor(n.b);
        if ctor.identity.unit != 0 && ctor.identity.unit != m.unit && g.hasUnit(ctor.identity.unit) {
            let om .= g.units[ctor.identity.unit - 1];
            for oc in om.constructors {
                if oc.identity == ctor.identity { want_nom = om.nominal(oc.nominal).identity; break; }
            }
        } else {
            want_nom = m.nominal(ctor.nominal).identity;
        }
        want_ctor_tag = ctor.tag;
    } else if n.c == 8 || n.c == 9 {
        let lt, lerr = g.types.lower(m, m.typeOf(n.b), f.env);
        if lerr != squid_direct_types::Error.none { return stopStage(s, "comptime tag value type is not concrete"); }
        want_ty = lt;
        want_val = evaluateStage(g, f, s, m, n.b, frame, depth + 1);
        if s.failure.len != 0 { return want_val; }
    } else {
        return stopStage(s, "unknown comptime metadata op");
    }
    for tt in owner.type_tags {
        if tt.has_default || tt.nominal.unit != cf.nominal_unit || tt.nominal.decl != cf.nominal_decl { continue; }
        if cf.is_variants {
            if tt.constructor_tag != cf.ctor_tag || tt.field_name != 0 { continue; }
        } else {
            if tt.constructor_tag != cf.ctor_tag || tt.field_name == 0 { continue; }
            let sp = owner.fieldSpelling(tt.field_name);
            if !sp.present || g.types.fieldName(sp.value) != cf.name_id { continue; }
        }
        let raw_tag_node = owner.types.node(tt.ty);
        if n.c == 3 && raw_tag_node.tag == squid_check_types::Tag.type_constructor {
            if tagOf(g, want_ty) == squid_direct_types::Tag.nominal {
                let wnom = g.types.nominalIdentity(want_ty);
                if raw_tag_node.a == wnom.unit && raw_tag_node.b == wnom.decl { return stageBool(true); }
            }
            continue;
        }
        if n.c == 3 && raw_tag_node.tag == squid_check_types::Tag.nominal {
            let tag_value = owner.node(tt.value);
            if tag_value.tag == squid_check_core::Tag.construct {
                let constructor = owner.constructor(tag_value.a);
                let constructor_name = owner.fieldSpelling(constructor.name);
                let nominal_name = owner.name(owner.nominal(constructor.nominal).diagnostic_name);
                if constructor_name.present && constructor_name.value == "NamedType" &&
                   nominal_name == "Type" {
                    let arguments = owner.types.nominalArguments(raw_tag_node);
                    if arguments.len == 1 {
                        let tagged_ty, error = g.types.lower(owner, arguments[0], Env {});
                        if error == squid_direct_types::Error.none && tagged_ty == want_ty { return stageBool(true); }
                    }
                    continue;
                }
            }
        }
        let tag_ty, terr = g.types.lower(owner, tt.ty, Env {});
        if terr != squid_direct_types::Error.none { continue; }
        if n.c == 3 || n.c == 4 {
            if tag_ty != want_ty { continue; }
            if n.c == 3 { return stageBool(true); }
            return evaluateStage(g, f, s, owner, tt.value, 0, depth + 1);
        } else if n.c == 6 || n.c == 7 {
            if tagOf(g, tag_ty) != squid_direct_types::Tag.nominal { continue; }
            let tnom = g.types.nominalIdentity(tag_ty);
            if tnom.unit != want_nom.unit || tnom.decl != want_nom.decl { continue; }
            let tv = evaluateStage(g, f, s, owner, tt.value, 0, depth + 1);
            if s.failure.len != 0 { return tv; }
            if tv.ty != stage_aggregate { continue; }
            let agg = s.aggregates.items[tv.bits];
            if agg.kind != squid_check_core::Tag.construct || agg.tag != want_ctor_tag { continue; }
            if n.c == 6 { return stageBool(true); }
            if agg.len == 1 { return s.parts.items[agg.start].value; }
            return tv;
        } else {
            if tag_ty != want_ty { continue; }
            let tv = evaluateStage(g, f, s, owner, tt.value, 0, depth + 1);
            if s.failure.len != 0 { return tv; }
            if !stageValueEqual(s, want_val, tv, 0) { continue; }
            if n.c == 8 { return stageBool(true); }
            return tv;
        }
    }
    if is_has { return stageBool(false); }
    return stopStage(s, "comptime .tag found no matching tag");
}

fn stageBinding(s: const Stage&, frame: i64, binding: u32) -> StageValue, bool {
    var at = s.bindings.items.len;
    while at > frame {
        at--;
        if s.bindings.items[at].binding == binding { return s.bindings.items[at].value, true; }
    }
    return StageValue {}, false;
}

fn stageBool(value: bool) -> StageValue {
    if value { return StageValue {1, squid_check_types::boolean, 0}; }
    return StageValue {0, squid_check_types::boolean, 0};
}

recursive fn bindStagePattern(g: Generator&, s: Stage&, m: const Module&, pat_id: u32, value: StageValue, depth: i64) -> bool {
    if pat_id == 0 { return true; }
    if depth >= 64 { return false; }
    let pat = m.pattern(pat_id);
    match pat.tag {
        wildcard => { return true; },
        bind => {
            squid_support_pooled_buffer::push(s.bindings, StageBinding {pat.a, value}, binding_runs);
            return true;
        },
        constant => {
            var scalar = value;
            if scalar.ty == stage_aggregate {
                let nominal = m.types.node(pat.ty);
                let aggregate = s.aggregates.items[scalar.bits];
                if nominal.tag != squid_check_types::Tag.nominal || aggregate.kind != squid_check_core::Tag.construct ||
                    aggregate.nom_unit != nominal.a || aggregate.nom_decl != nominal.b || aggregate.len != 1 { return false; }
                scalar = s.parts.items[aggregate.start].value;
            }
            return scalar.ty != stage_aggregate && scalar.ty != stage_function && scalar.bits == pat.a && scalar.high == pat.b;
        },
        product => {
            let children = m.patternChildren(pat_id);
            if value.ty != stage_aggregate { return children.len == 0; }
            let agg = s.aggregates.items[value.bits];
            if agg.kind == squid_check_core::Tag.product {
                if agg.len != children.len { return false; }
                for child, at in children {
                    if !bindStagePattern(g, s, m, child, s.parts.items[agg.start + at].value, depth + 1) { return false; }
                }
                return true;
            }
            if agg.kind == squid_check_core::Tag.record && m.types.node(pat.ty).tag == squid_check_types::Tag.record {
                let rnode = m.types.node(pat.ty);
                if rnode.b != children.len { return false; }
                for child, at in children {
                    let field = m.types.recordField(rnode, at);
                    let sp = m.fieldSpelling(field.name);
                    if !sp.present { return false; }
                    let fname = g.types.fieldName(sp.value);
                    var found = false;
                    var fval = StageValue {};
                    for pi in 0..(agg.len as i64) {
                        if s.parts.items[agg.start + pi].name == fname { fval = s.parts.items[agg.start + pi].value; found = true; break; }
                    }
                    if !found || !bindStagePattern(g, s, m, child, fval, depth + 1) { return false; }
                }
                return true;
            }
            return false;
        },
        constructor => {
            if value.ty != stage_aggregate { return false; }
            let agg = s.aggregates.items[value.bits];
            let ctor = m.constructor(pat.a);
            if agg.kind != squid_check_core::Tag.construct || agg.tag != ctor.tag { return false; }
            if pat.b == 0 { return true; }
            if agg.len != 1 { return false; }
            return bindStagePattern(g, s, m, pat.b, s.parts.items[agg.start].value, depth + 1);
        },
        collection => {
            if value.ty != stage_aggregate { return false; }
            let agg = s.aggregates.items[value.bits];
            if agg.kind != squid_check_core::Tag.array { return false; }
            let children = m.patternChildren(pat_id);
            let has_rest = pat.c != 0;
            let rest_idx: i64 = if has_rest { (pat.c - 1) as i64 } else { -1 };
            let prefix_len: i64 = if has_rest { rest_idx } else { children.len };
            let suffix_len: i64 = if has_rest { children.len - rest_idx - 1 } else { 0 };
            let min_len = (prefix_len + suffix_len) as u32;
            if (!has_rest && agg.len != min_len) || (has_rest && agg.len < min_len) { return false; }
            var bytes_slice: const u8[:] = default<const u8[:]>();
            if agg.tag != 0 {
                let b, found = squid_backend_native_assets::readBuildInput(g.build_inputs, agg.tag);
                if !found { return false; }
                bytes_slice = b;
            }
            for i in 0..prefix_len {
                let item = if agg.tag != 0 { StageValue { bytes_slice[i] as u32, squid_check_types::u32_type, 0 } } else { s.parts.items[agg.start + i].value };
                if !bindStagePattern(g, s, m, children[i], item, depth + 1) { return false; }
            }
            for j in 0..suffix_len {
                let at = (agg.len as i64) - suffix_len + j;
                let item = if agg.tag != 0 { StageValue { bytes_slice[at] as u32, squid_check_types::u32_type, 0 } } else { s.parts.items[agg.start + at].value };
                if !bindStagePattern(g, s, m, children[rest_idx + 1 + j], item, depth + 1) { return false; }
            }
            if has_rest {
                let rest_pat = m.pattern(children[rest_idx]);
                if rest_pat.tag != squid_check_core::PatternTag.wildcard {
                    let slice_len = agg.len - min_len;
                    if slice_len > s.remaining { return false; }
                    s.remaining -= slice_len;
                    let start = s.parts.items.len as u32;
                    for at in 0..(slice_len as i64) {
                        let src_at = prefix_len + at;
                        let item = if agg.tag != 0 { StageValue { bytes_slice[src_at] as u32, squid_check_types::u32_type, 0 } } else { s.parts.items[agg.start + src_at].value };
                        squid_support_pooled_buffer::push(s.parts, StagePart { 0, item }, part_runs);
                    }
                    let idx = s.aggregates.items.len as u32;
                    squid_support_pooled_buffer::push(s.aggregates, StageAggregate { squid_check_core::Tag.array, start, slice_len, 0, 0, 0 }, aggregate_runs);
                    if !bindStagePattern(g, s, m, children[rest_idx], StageValue { idx, stage_aggregate, 0 }, depth + 1) { return false; }
                }
            }
            return true;
        },
        _ => { return false; },
    }
}

fn compareStage<T>(op: squid_check_core::Op, a: T, b: T) -> StageValue, bool {
    match op {
        equal => { return stageBool(a == b), true; }, not_equal => { return stageBool(a != b), true; },
        less => { return stageBool(a < b), true; }, less_equal => { return stageBool(a <= b), true; },
        greater => { return stageBool(a > b), true; }, greater_equal => { return stageBool(a >= b), true; },
        _ => { return StageValue {}, false; },
    }
}

fn stageBits(value: StageValue) -> u64 {
    return (value.bits as u64) | ((value.high as u64) << 32);
}
fn stageWide(bits: u64, ty: u32) -> StageValue {
    return StageValue {bits as! u32, ty, 0, (bits >> 32) as u32};
}
fn stageF64(value: f64) -> StageValue {
    let bits = if value != value { 0x7ff8000000000000 as u64 } else { squid_native::f64_bits(value) };
    return stageWide(bits, squid_check_types::f64_type);
}
fn stageFloat(value: StageValue) -> f64 {
    if value.ty == squid_check_types::f64_type { return squid_native::f64_from_bits(stageBits(value)); }
    return squid_native::f32_from_bits(value.bits) as f64;
}
fn stageSigned(value: StageValue) -> i64 {
    if value.ty == squid_check_types::i8_type { return (value.bits as! i8) as i64; }
    if value.ty == squid_check_types::i16_type { return (value.bits as! i16) as i64; }
    if value.ty == squid_check_types::i32_type { return (value.bits as! i32) as i64; }
    return stageBits(value) as! i64;
}
fn stageIntegerMask(ty: u32) -> u64 {
    if ty == squid_check_types::u8_type || ty == squid_check_types::i8_type { return 255; }
    if ty == squid_check_types::u16_type || ty == squid_check_types::i16_type { return 65535; }
    if ty == squid_check_types::u64_type || ty == squid_check_types::i64_type { return 0xffffffffffffffff; }
    return 0xffffffff;
}
fn stageNormalize(bits: u64, ty: u32) -> u64 {
    if ty == squid_check_types::i8_type { return (((bits as! i8) as i32) as! u32) as u64; }
    if ty == squid_check_types::i16_type { return (((bits as! i16) as i32) as! u32) as u64; }
    return bits & stageIntegerMask(ty);
}
fn stageSaturate(value: f64, ty: u32) -> u64 {
    if value != value { return 0; }
    if ty == squid_check_types::i8_type {
        if value >= 127.0 { return 127; }
        if value <= -128.0 { return 0xffffff80; }
        return (((value as! i32) as! i8) as i32) as! u32;
    }
    if ty == squid_check_types::i16_type {
        if value >= 32767.0 { return 32767; }
        if value <= -32768.0 { return 0xffff8000; }
        return (((value as! i32) as! i16) as i32) as! u32;
    }
    if ty == squid_check_types::i32_type {
        if value >= 2147483648.0 { return 0x7fffffff; }
        if value <= -2147483648.0 { return 0x80000000; }
        return (value as! i32) as! u32;
    }
    if ty == squid_check_types::i64_type {
        if value >= 9223372036854775808.0 { return 0x7fffffffffffffff; }
        if value <= -9223372036854775808.0 { return 0x8000000000000000; }
        return (value as! i64) as! u64;
    }
    if value <= 0.0 { return 0; }
    if ty == squid_check_types::u8_type && value >= 255.0 { return 255; }
    if ty == squid_check_types::u16_type && value >= 65535.0 { return 65535; }
    if ty == squid_check_types::u32_type && value >= 4294967296.0 { return 0xffffffff; }
    if ty == squid_check_types::u64_type && value >= 18446744073709551616.0 { return 0xffffffffffffffff; }
    return value as! u64;
}
fn stageConvert(s: Stage&, value: StageValue, ty: u32) -> StageValue {
    if value.ty == ty { return value; }
    if !squid_check_types::isNumericId(ty) { return stopStage(s, "#run conversion needs a concrete numeric result"); }
    let src_float = value.ty == squid_check_types::f32_type || value.ty == squid_check_types::f64_type;
    let src_signed = value.ty == squid_check_types::i8_type || value.ty == squid_check_types::i16_type || value.ty == squid_check_types::i32_type || value.ty == squid_check_types::i64_type;
    if ty == squid_check_types::f64_type {
        if src_float { return stageF64(stageFloat(value)); }
        if src_signed { return stageF64(stageSigned(value) as! f64); }
        return stageF64(stageBits(value) as! f64);
    }
    if ty == squid_check_types::f32_type {
        var n: f32 = 0.0;
        if src_float { n = stageFloat(value) as! f32; }
        else if src_signed { n = stageSigned(value) as! f32; }
        else { n = stageBits(value) as! f32; }
        return StageValue {if n != n { 0x7fc00000 } else { squid_native::f32_bits(n) }, ty, 0};
    }
    if src_float { return stageWide(stageSaturate(stageFloat(value), ty), ty); }
    var bits = stageBits(value);
    if src_signed { bits = stageSigned(value) as! u64; }
    return stageWide(stageNormalize(bits, ty), ty);
}
fn stageFloating64(s: Stage&, op: squid_check_core::Op, a: StageValue, b: StageValue) -> StageValue {
    let raw = stageBits(a);
    let x = stageFloat(a);
    let y = squid_native::f64_from_bits(stageBits(b));
    let cmp, compared = compareStage(op, x, y);
    if compared { return cmp; }
    match op {
        add => { return stageF64(x + y); }, sub => { return stageF64(x - y); },
        mul => { return stageF64(x * y); }, div => { return stageF64(x / y); },
        neg => { return stageWide(raw ^ 0x8000000000000000, a.ty); },
        abs => { return stageWide(raw & 0x7fffffffffffffff, a.ty); },
        ceil => { return stageF64(ceil(x)); }, floor => { return stageF64(floor(x)); },
        trunc => { return stageF64(trunc(x)); }, sqrt => { return stageF64(sqrt(x)); },
        min, max => {
            if x != x { return stageF64(x); }
            if y != y { return stageF64(y); }
            if x == 0.0 && y == 0.0 {
                let other = stageBits(b);
                return stageWide(if op == squid_check_core::Op.min { raw | other } else { raw & other }, a.ty);
            }
            if op == squid_check_core::Op.min { return stageF64(min(x, y)); }
            return stageF64(max(x, y));
        },
        bits => { return stageWide(raw, squid_check_types::u64_type); },
        _ => { return stopStage(s, "#run does not support this F64 operation"); },
    }
}
fn stageInteger(s: Stage&, op: squid_check_core::Op, left: StageValue, right: StageValue) -> StageValue {
    let ty = left.ty;
    let mask = stageIntegerMask(ty);
    let a = stageBits(left) & mask;
    let b = stageBits(right) & mask;
    let x = stageSigned(left);
    let y = stageSigned(right);
    let signed = ty == squid_check_types::i8_type || ty == squid_check_types::i16_type || ty == squid_check_types::i32_type || ty == squid_check_types::i64_type;
    if signed {
        let cmp, compared = compareStage(op, x, y);
        if compared { return cmp; }
    } else {
        let cmp, compared = compareStage(op, a, b);
        if compared { return cmp; }
    }
    var shift_mask: u64 = 31;
    if ty == squid_check_types::u8_type || ty == squid_check_types::i8_type { shift_mask = 7; }
    if ty == squid_check_types::u16_type || ty == squid_check_types::i16_type { shift_mask = 15; }
    if ty == squid_check_types::u64_type || ty == squid_check_types::i64_type { shift_mask = 63; }
    let shift = b & shift_mask;
    var bits: u64 = 0;
    match op {
        add => { bits = a + b; }, sub => { bits = a - b; }, mul => { bits = a * b; },
        neg => { bits = 0 - a; },
        abs => { bits = if signed && x < 0 { 0 - a } else { a }; },
        div, rem => {
            if b == 0 { return stopStage(s, "#run trapped on integer division by zero"); }
            if signed {
                let min_bits = (mask >> 1) + 1;
                if a == min_bits && b == mask {
                    if op == squid_check_core::Op.div { return stopStage(s, "#run trapped on integer division overflow"); }
                    return stageWide(0, ty);
                }
                bits = if op == squid_check_core::Op.div { (x / y) as! u64 } else { (x % y) as! u64 };
            } else { bits = if op == squid_check_core::Op.div { a / b } else { a % b }; }
        },
        bit_and => { bits = a & b; }, bit_or => { bits = a | b; }, bit_xor => { bits = a ^ b; },
        bit_not => { bits = a ^ mask; },
        shift_left => { bits = a << shift; },
        shift_right => { bits = if signed { (x >> shift) as! u64 } else { a >> shift }; },
        rotl => {
            if shift == 0 { bits = a; }
            else { bits = (a << shift) | (a >> ((shift_mask + 1) - shift)); }
        },
        rotr => {
            if shift == 0 { bits = a; }
            else { bits = (a >> shift) | (a << ((shift_mask + 1) - shift)); }
        },
        from_bits => { return stageWide(a, squid_check_types::f64_type); },
        mul_wide => {
            let al = a & 0xffffffff;
            let ah = a >> 32;
            let bl = b & 0xffffffff;
            let bh = b >> 32;
            let p0 = al * bl;
            let p1 = al * bh;
            let p2 = ah * bl;
            let p3 = ah * bh;
            let mid = (p0 >> 32) + (p1 & 0xffffffff) + (p2 & 0xffffffff);
            let hi = p3 + (p1 >> 32) + (p2 >> 32) + (mid >> 32);
            let lo = a * b;
            let start = s.parts.items.len as u32;
            squid_support_pooled_buffer::push(s.parts, StagePart { 0, stageWide(lo, squid_check_types::u64_type) }, part_runs);
            squid_support_pooled_buffer::push(s.parts, StagePart { 0, stageWide(hi, squid_check_types::u64_type) }, part_runs);
            let idx = s.aggregates.items.len as u32;
            squid_support_pooled_buffer::push(s.aggregates, StageAggregate { squid_check_core::Tag.product, start, 2, 0, 0, 0 }, aggregate_runs);
            return StageValue { idx, stage_aggregate, 0 };
        },
        _ => { return stopStage(s, "#run does not support this integer operation"); },
    }
    return stageWide(stageNormalize(bits, ty), ty);
}
fn stagePrimitiveResult(m: const Module&, alias: u32, arity: i64) -> u32 {
    var ty = m.typeOf(alias);
    for _ in 0..arity {
        let node = m.types.node(ty);
        if node.tag != squid_check_types::Tag.function { return 0; }
        ty = node.b;
    }
    return ty;
}

fn stageScalar(s: Stage&, op: squid_check_core::Op, left: StageValue, right: StageValue, result_ty: u32 = 0) -> StageValue {
    if left.ty == stage_aggregate || right.ty == stage_aggregate { return stopStage(s, "#run requires scalar operands"); }
    if op == squid_check_core::Op.numeric_convert { return stageConvert(s, left, result_ty); }
    if op == squid_check_core::Op.trailing_zeros {
        if left.ty == squid_check_types::u32_type {
            let count = if left.bits == 0 { 32 } else { ctz(left.bits) };
            return StageValue {count as u32, squid_check_types::u32_type, 0};
        }
        if left.ty == squid_check_types::u64_type {
            let value = ((left.high as u64) << 32) | (left.bits as u64);
            let count = if value == 0 { 64 } else { ctz(value) };
            return StageValue {count as u32, squid_check_types::u32_type, 0};
        }
        return stopStage(s, "trailing_zeros requires U32 or U64");
    }
    if op == squid_check_core::Op.leading_zeros {
        if left.ty == squid_check_types::u32_type {
            var count: u32 = 32;
            var v = left.bits;
            while v != 0 { count -= 1; v >>= 1; }
            return StageValue {count, squid_check_types::u32_type, 0};
        }
        if left.ty == squid_check_types::u64_type {
            var count: u32 = 64;
            var v = ((left.high as u64) << 32) | (left.bits as u64);
            while v != 0 { count -= 1; v >>= 1; }
            return StageValue {count, squid_check_types::u32_type, 0};
        }
        return stopStage(s, "leading_zeros requires U32 or U64");
    }
    if op == squid_check_core::Op.popcnt {
        if left.ty == squid_check_types::u32_type {
            var count: u32 = 0;
            var v = left.bits;
            while v != 0 { v &= v - 1; count += 1; }
            return StageValue {count, squid_check_types::u32_type, 0};
        }
        if left.ty == squid_check_types::u64_type {
            var count: u32 = 0;
            var v = ((left.high as u64) << 32) | (left.bits as u64);
            while v != 0 { v &= v - 1; count += 1; }
            return StageValue {count, squid_check_types::u32_type, 0};
        }
        return stopStage(s, "popcnt requires U32 or U64");
    }
    if op == squid_check_core::Op.crypto_barrier {
        return left;
    }
    if left.ty == squid_check_types::f64_type { return stageFloating64(s, op, left, right); }
    if left.ty >= squid_check_types::u8_type && left.ty < squid_check_types::never && left.ty != squid_check_types::f64_type {
        return stageInteger(s, op, left, right);
    }
    let a = left.bits;
    let b = right.bits;
    if left.ty == squid_check_types::f32_type {
        let x = squid_native::f32_from_bits(a);
        let y = squid_native::f32_from_bits(b);
        let cmp, compared = compareStage(op, x, y);
        if compared { return cmp; }
        var result: f32 = 0.0;
        match op {
            add => { result = x + y; }, sub => { result = x - y; },
            mul => { result = x * y; }, div => { result = x / y; },
            neg => { return StageValue {a ^ 0x80000000, left.ty, 0}; },
            abs => { return StageValue {a & 0x7fffffff, left.ty, 0}; },
            ceil => { result = ceil(x); }, floor => { result = floor(x); },
            trunc => { result = trunc(x); }, sqrt => { result = sqrt(x); },
            bits => { return StageValue {a, squid_check_types::u32_type, 0}; },
            convert_f32_u32 => { return StageValue {squid_check_scalar_ops::truncate(x), squid_check_types::u32_type, 0}; },
            _ => { return stopStage(s, "#run does not support this floating-point operation"); },
        }
        return StageValue {if result != result { 0x7fc00000 } else { squid_native::f32_bits(result) }, left.ty, 0};
    }
    let cmp, compared = compareStage(op, a, b);
    if compared { return cmp; }
    if op == squid_check_core::Op.from_bits { return StageValue {a, squid_check_types::f32_type, 0}; }
    if op == squid_check_core::Op.convert_u32_f32 { return StageValue {squid_native::f32_bits(a as f32), squid_check_types::f32_type, 0}; }
    if op == squid_check_core::Op.neg { let _, bits = squid_check_scalar_ops::foldU32(squid_check_core::Op.sub, 0, a); return StageValue {bits, left.ty, 0}; }
    if op == squid_check_core::Op.not_ { var bits: u32 = 0; if a == 0 { bits = 1; } return StageValue {bits, left.ty, 0}; }
    if op == squid_check_core::Op.abs { return left; }
    if (op == squid_check_core::Op.div || op == squid_check_core::Op.rem) && b == 0 { return stopStage(s, "#run trapped on integer division by zero"); }
    let folded, bits = squid_check_scalar_ops::foldU32(op, a, b);
    if folded == squid_check_scalar_ops::Fold.value { return StageValue {bits, squid_check_types::u32_type, 0}; }
    return stopStage(s, "#run does not support this scalar operation");
}

fn stageFunction(s: Stage&, value: StageFunction) -> StageValue {
    let index = s.functions.items.len as u32;
    squid_support_pooled_buffer::push(s.functions, value, stage_function_runs);
    return StageValue {index, stage_function, 0};
}

// A staged function keeps its lexical captures even after its creator returns.
recursive fn applyStage(g: Generator&, f: const Fn&, s: Stage&, fn_value: StageValue, argument: StageValue, depth: i64) -> StageValue {
    if fn_value.ty != stage_function { return stopStage(s, "#run expected a function"); }
    let fun = s.functions.items[fn_value.bits];
    let owner .= g.units[fun.unit - 1];
    g.recordStagedDepUnit(owner.unit);
    var root: u32 = 0;
    var parameter: u32 = 0;
    if fun.named {
        let body .= owner.body(fun.target);
        if !body || !body.is_function || body.runtime || body.parameters.len != 1 { return stopStage(s, "#run needs a unary compile-time callback"); }
        root = body.root;
        parameter = owner.bodyParameters(body)[0].binding;
    } else {
        let closure = owner.closure(fun.target);
        root = closure.body;
        parameter = closure.parameter.binding;
    }
    if fun.count > s.remaining { return stopStage(s, "#run exceeded its evaluation budget"); }
    s.remaining -= fun.count;
    let base = s.bindings.items.len;
    for at in 0..(fun.count as i64) {
        let part = s.parts.items[fun.captures + at];
        squid_support_pooled_buffer::push(s.bindings, StageBinding {part.name, part.value}, binding_runs);
    }
    squid_support_pooled_buffer::push(s.bindings, StageBinding {parameter, argument}, binding_runs);
    let result = evaluateStage(g, f, s, owner, root, base, depth + 1);
    squid_support_pooled_buffer::resize(s.bindings, base);
    return result;
}

recursive fn evaluateStageCall(g: Generator&, f: const Fn&, s: Stage&, m: const Module&, id: u32, frame: i64, depth: i64) -> StageValue {
    let call = m.call(id);
    var target = g.resolve(m, call.target);
    if !g.hasUnit(target.unit) { return stopStage(s, "#run has no body for this call"); }
    // Follow constant aliases like `const sqrt = F32.sqrt` while recording each definition read.
    for step in 0..8 {
        let cur_owner .= g.units[target.unit - 1];
        let cur_binding = cur_owner.binding(target.binding);
        if target.unit == m.unit && (cur_binding.kind == squid_reuse_principal_interface::Kind.local || cur_binding.kind == squid_reuse_principal_interface::Kind.parameter) { break; }
        let cur_body .= cur_owner.body(target.binding);
        if !cur_body || cur_body.is_function || cur_owner.node(cur_body.root).tag != squid_check_core::Tag.reference { break; }
        squid_backend_native_assets::stageDefinition(g.build_inputs, target.unit, target.binding);
        squid_direct_relocations::stagedRead(target.unit, 0);
        g.recordStagedDepUnit(target.unit);
        let next = g.resolve(cur_owner, cur_owner.reference(cur_body.root));
        if next == target || !g.hasUnit(next.unit) { break; }
        target = next;
    }
    let owner .= g.units[target.unit - 1];
    let binding = owner.binding(target.binding);
    if target.unit == m.unit && (binding.kind == squid_reuse_principal_interface::Kind.local || binding.kind == squid_reuse_principal_interface::Kind.parameter) {
        var callback, found = stageBinding(s, frame, target.binding);
        if !found { return stopStage(s, "#run depends on a runtime callback"); }
        for child in call.arguments {
            let arg = evaluateStage(g, f, s, m, child, frame, depth + 1);
            if s.failure.len != 0 || arg.returning_to != 0 { return arg; }
            callback = applyStage(g, f, s, callback, arg, depth + 1);
            if s.failure.len != 0 || callback.returning_to != 0 { return callback; }
        }
        return callback;
    }
    squid_backend_native_assets::stageDefinition(g.build_inputs, target.unit, target.binding);
    g.recordStagedDepUnit(target.unit);
    let alias, primitive = primitiveAlias(owner, target.binding);
    if primitive {
        let info = owner.primitive(alias);
        if info.kind != squid_check_core::PrimitiveKind.scalar || info.arity != call.arguments.len || call.arguments.len < 1 || call.arguments.len > 2 { return stopStage(s, "#run requires a saturated scalar primitive"); }
        let a = evaluateStage(g, f, s, m, call.arguments[0], frame, depth + 1);
        if s.failure.len != 0 || a.returning_to != 0 { return a; }
        var b = StageValue {};
        if call.arguments.len == 2 { b = evaluateStage(g, f, s, m, call.arguments[1], frame, depth + 1); }
        if s.failure.len != 0 || b.returning_to != 0 { return b; }
        return stageScalar(s, info.op, a, b, stagePrimitiveResult(owner, alias, info.arity));
    }
    let body .= owner.body(target.binding);
    if !body { return stopStage(s, "#run has no body for this call"); }
    if !body.is_function || body.runtime || body.parameters.len != call.arguments.len { return stopStage(s, "#run requires a fully applied compile-time function"); }
    // Evaluate arguments in the caller before exposing *any* callee bindings.
    let base = s.bindings.items.len;
    for argument in call.arguments { squid_support_pooled_buffer::push(s.bindings, StageBinding {0, StageValue {}}, binding_runs); }
    for argument, at in call.arguments {
        let value = evaluateStage(g, f, s, m, argument, frame, depth + 1);
        if s.failure.len != 0 || value.returning_to != 0 { squid_support_pooled_buffer::resize(s.bindings, base); return value; }
        s.bindings.items[base + at].value = value;
    }
    squid_support_pooled_buffer::resize(s.bindings, base + call.arguments.len);
    for parameter, at in owner.bodyParameters(body) { s.bindings.items[base + at].binding = parameter.binding; }
    let value = evaluateStage(g, f, s, owner, body.root, base, depth + 1);
    squid_support_pooled_buffer::resize(s.bindings, base);
    return value;
}

fn stageReceiverIdentity(s: const Stage&, v: StageValue) -> squid_check_types::NominalIdentity, bool {
    if v.ty == stage_aggregate {
        let agg = s.aggregates.items[v.bits];
        if agg.kind == squid_check_core::Tag.construct && agg.nom_decl != 0 {
            return squid_check_types::NominalIdentity { agg.nom_unit, agg.nom_decl }, true;
        }
        if agg.kind == squid_check_core::Tag.array {
            return squid_check_types::NominalIdentity { 0, 0xffffffff }, true;
        }
        return squid_check_types::NominalIdentity { 0, 0 }, false;
    }
    if squid_check_types::isNumericId(v.ty) { return squid_check_types::NominalIdentity { 0, v.ty }, true; }
    if v.ty == squid_check_types::boolean { return squid_check_types::NominalIdentity { 0, squid_check_types::boolean }, true; }
    if v.ty == squid_check_types::unit { return squid_check_types::NominalIdentity { 0, squid_check_types::unit }, true; }
    return squid_check_types::NominalIdentity { 0, 0 }, false;
}

recursive fn callStageTarget(
    g: Generator&,
    f: const Fn&,
    s: Stage&,
    m: const Module&,
    initial: BindingRef,
    a: StageValue,
    has_b: bool,
    b: StageValue,
    depth: i64,
) -> StageValue {
    var target = g.resolve(m, initial);
    if !g.hasUnit(target.unit) { return stopStage(s, "#run has no body for this associated call"); }
    for step in 0..8 {
        let cur_owner .= g.units[target.unit - 1];
        let cur_binding = cur_owner.binding(target.binding);
        if target.unit == m.unit && (cur_binding.kind == squid_reuse_principal_interface::Kind.local || cur_binding.kind == squid_reuse_principal_interface::Kind.parameter) { break; }
        let cur_body .= cur_owner.body(target.binding);
        if !cur_body || cur_body.is_function || cur_owner.node(cur_body.root).tag != squid_check_core::Tag.reference { break; }
        squid_backend_native_assets::stageDefinition(g.build_inputs, target.unit, target.binding);
        squid_direct_relocations::stagedRead(target.unit, 0);
        g.recordStagedDepUnit(target.unit);
        let next = g.resolve(cur_owner, cur_owner.reference(cur_body.root));
        if next == target || !g.hasUnit(next.unit) { break; }
        target = next;
    }
    let owner .= g.units[target.unit - 1];
    squid_backend_native_assets::stageDefinition(g.build_inputs, target.unit, target.binding);
    g.recordStagedDepUnit(target.unit);
    let arity: i64 = if has_b { 2 } else { 1 };
    let alias, primitive = primitiveAlias(owner, target.binding);
    if primitive {
        let info = owner.primitive(alias);
        if info.kind != squid_check_core::PrimitiveKind.scalar || info.arity != arity {
            return stopStage(s, "#run requires a saturated scalar primitive");
        }
        return stageScalar(s, info.op, a, b, stagePrimitiveResult(owner, alias, info.arity));
    }
    let body .= owner.body(target.binding);
    if !body || !body.is_function || body.runtime {
        return stopStage(s, "#run requires a compile-time associated function");
    }
    let params = owner.bodyParameters(body);
    if params.len == arity {
        let base = s.bindings.items.len;
        squid_support_pooled_buffer::push(s.bindings, StageBinding { params[0].binding, a }, binding_runs);
        if has_b {
            squid_support_pooled_buffer::push(s.bindings, StageBinding { params[1].binding, b }, binding_runs);
        }
        let value = evaluateStage(g, f, s, owner, body.root, base, depth + 1);
        squid_support_pooled_buffer::resize(s.bindings, base);
        return value;
    }
    if has_b && params.len == 1 {
        let base = s.bindings.items.len;
        squid_support_pooled_buffer::push(s.bindings, StageBinding { params[0].binding, a }, binding_runs);
        let partial = evaluateStage(g, f, s, owner, body.root, base, depth + 1);
        squid_support_pooled_buffer::resize(s.bindings, base);
        if s.failure.len != 0 || partial.returning_to != 0 { return partial; }
        return applyStage(g, f, s, partial, b, depth + 1);
    }
    return stopStage(s, "#run associated function arity mismatch");
}

recursive fn evalStageAssociated(
    g: Generator&,
    f: const Fn&,
    s: Stage&,
    m: const Module&,
    op: squid_check_core::Op,
    member: u32,
    a: StageValue,
    has_b: bool,
    b: StageValue,
    depth: i64,
) -> StageValue {
    let identity, has_id = stageReceiverIdentity(s, a);
    let type_op, has_op = operatorOf(op);
    if has_id && (a.ty == stage_aggregate || member != 0) && (member != 0 || has_op) {
        var lookup_op = squid_check_types::Operator.none;
        if member == 0 { lookup_op = type_op; }
        let target, found = g.dispatchTarget(m, identity, member, lookup_op);
        if found {
            return callStageTarget(g, f, s, m, target, a, has_b, b, depth);
        }
        if member == 0 && op == squid_check_core::Op.not_equal {
            let eq_target, eq_found = g.dispatchTarget(m, identity, 0, squid_check_types::Operator.equal);
            if eq_found {
                let eq_res = callStageTarget(g, f, s, m, eq_target, a, has_b, b, depth);
                if s.failure.len != 0 || eq_res.returning_to != 0 { return eq_res; }
                return stageBool(eq_res.bits == 0);
            }
        }
    }
    if op == squid_check_core::Op.equal { return stageBool(stageValueEqual(s, a, b, 0)); }
    if op == squid_check_core::Op.not_equal { return stageBool(!stageValueEqual(s, a, b, 0)); }
    if op != squid_check_core::Op.none { return stageScalar(s, op, a, b); }
    return stopStage(s, "#run does not support this associated operator");
}

fn compareTypes(g: Generator&, f: const Fn&, m: const Module&, id: u32) -> bool, squid_direct_types::Error {
    let node = m.node(id);
    let left_type = m.typeOf(node.a);
    let right_type = m.typeOf(node.b);
    let left, left_error = g.types.lower(m, left_type, f.env);
    if left_error != squid_direct_types::Error.none { return false, left_error; }
    let right, right_error = g.types.lower(m, right_type, f.env);
    if right_error != squid_direct_types::Error.none { return false, right_error; }
    let closed = (left_type <= squid_check_types::never || g.types.isClosed(m.unit, left_type)) &&
        (right_type <= squid_check_types::never || g.types.isClosed(m.unit, right_type));
    let equal = if closed { squid_check_core::sameCoreType(m, left_type, m, right_type, 0) } else { left == right };
    return equal != (node.op == squid_check_core::Op.not_equal), squid_direct_types::Error.none;
}

recursive fn evaluateStage(g: Generator&, f: const Fn&, s: Stage&, m: const Module&, id: u32, frame: i64, depth: i64) -> StageValue {
    if depth == 0 { stage_global_len = 0; }
    if s.failure.len != 0 || id == 0 { return StageValue {}; }
    if s.remaining == 0 || depth >= 256 { return stopStage(s, "#run exceeded its evaluation budget"); }
    s.remaining--;
    let n = m.node(id);
    match n.tag {
        type_same => {
            let equal, error = compareTypes(g, f, m, id);
            if error != squid_direct_types::Error.none { return stopStage(s, "type comparison requires concrete types"); }
            return stageBool(equal);
        },
        staging => {
            if n.c == squid_check_typed_staging::opCode(squid_check_typed_staging::Op.read_input) {
                let key = evaluateStage(g, f, s, m, n.a, frame, depth + 1);
                if s.failure.len != 0 || key.returning_to != 0 { return key; }
                let bytes, found = squid_backend_native_assets::readBuildInput(g.build_inputs, key.bits);
                if !found { return stopStage(s, "#run cannot read the declared build input"); }
                // A captured input already owns immutable bytes. Keep a handle
                // so reading one header does not expand an entire file.
                let index = s.aggregates.items.len as u32;
                squid_support_pooled_buffer::push(s.aggregates, StageAggregate {squid_check_core::Tag.array, 0, bytes.len as u32, key.bits, 0, 0}, aggregate_runs);
                return StageValue {index, stage_aggregate, 0};
            }
            if n.c != squid_check_typed_staging::opCode(squid_check_typed_staging::Op.evaluate) { return stopStage(s, "typed code staging is not supported by the direct backend"); }
            return evaluateStage(g, f, s, m, n.a, s.bindings.items.len, depth + 1);
        },
        constant => {
            squid_direct_relocations::stagedRead(m.unit,id);
            g.recordStagedDepUnit(m.unit);
            let ty = m.types.node(n.ty).tag;
            if ty == squid_check_types::Tag.unit { return StageValue {}; }
            if squid_check_types::isNumeric(ty) || ty == squid_check_types::Tag.boolean {
                if n.ty == squid_check_types::i8_type { return StageValue {(((n.a as! i8) as i32) as! u32), n.ty, 0, 0}; }
                if n.ty == squid_check_types::i16_type { return StageValue {(((n.a as! i16) as i32) as! u32), n.ty, 0, 0}; }
                return StageValue {n.a, n.ty, 0, n.b};
            }
            if ty == squid_check_types::Tag.nominal {
                let nominal = m.types.node(n.ty);
                let lowered, lerr = g.types.lower(m, n.ty, f.env);
                if lerr == squid_direct_types::Error.none && tagOf(g, lowered) == squid_direct_types::Tag.nominal {
                    let cases, cerr = g.types.variants(lowered);
                    if cerr == squid_direct_types::Error.none && cases.len == 1 {
                        let payload = g.types.carrier(g.types.variantPayloads(cases)[0]);
                        let scalar_ty = if payload == squid_direct_types::u8_ {squid_check_types::u8_type}
                            else if payload == squid_direct_types::u32_ {squid_check_types::u32_type} else {0 as u32};
                        if scalar_ty != 0 {
                            let start = s.parts.items.len as u32;
                            squid_support_pooled_buffer::push(s.parts, StagePart {0, StageValue {n.a, scalar_ty, 0}}, part_runs);
                            let index = s.aggregates.items.len as u32;
                            let ctor_tag = g.types.variantTags(cases)[0];
                            squid_support_pooled_buffer::push(s.aggregates, StageAggregate {squid_check_core::Tag.construct, start, 1, ctor_tag, nominal.a, nominal.b}, aggregate_runs);
                            return StageValue {index, stage_aggregate, 0};
                        }
                    }
                }
            }
            return stopStage(s, "#run requires a scalar constant");
        },
        reference => {
            let target = g.resolve(m, m.reference(id));
            if !g.hasUnit(target.unit) { return stopStage(s, "#run has no definition for this value"); }
            let owner .= g.units[target.unit - 1];
            let binding = owner.binding(target.binding);
            if binding.kind == squid_reuse_principal_interface::Kind.local || binding.kind == squid_reuse_principal_interface::Kind.parameter {
                if target.unit == m.unit {
                    let value, found = stageBinding(s, frame, target.binding);
                    if found { return value; }
                    let fidx = findComptimeFrame(f, target.binding);
                    if fidx >= 0 && f.comptime_frames[fidx].is_range {
                        return StageValue { f.comptime_frames[fidx].index, squid_check_types::u32_type, 0 };
                    }
                }
                return stopStage(s, "#run depends on a runtime binding");
            }
            squid_backend_native_assets::stageDefinition(g.build_inputs, target.unit, target.binding);
    g.recordStagedDepUnit(target.unit);
            squid_direct_relocations::stagedRead(target.unit, 0);
            let body .= owner.body(target.binding);
            var root = binding.initializer;
            if body {
                if body.runtime { return stopStage(s, "#run requires a compile-time value"); }
                if body.is_function { return stageFunction(s, StageFunction {target.unit, target.binding, 0, 0, true}); }
                root = body.root;
            }
            if root == 0 { return stopStage(s, "#run has no compile-time initializer"); }
            let gkey: u64 = ((target.unit as u64) << 32) | (target.binding as u64);
            for gi in 0..stage_global_len {
                if stage_global_keys[gi] == gkey {
                    return StageValue { stage_global_bits[gi], stage_global_ty[gi], 0, stage_global_high[gi] };
                }
            }
            let base = s.bindings.items.len;
            let value = evaluateStage(g, f, s, owner, root, base, depth + 1);
            squid_support_pooled_buffer::resize(s.bindings, base);
            if s.failure.len == 0 && value.returning_to == 0 && stage_global_len < 256 {
                stage_global_keys[stage_global_len] = gkey;
                stage_global_bits[stage_global_len] = value.bits;
                stage_global_ty[stage_global_len] = value.ty;
                stage_global_high[stage_global_len] = value.high;
                stage_global_len += 1;
            }
            return value;
        },
        closure => {
            let start = s.parts.items.len as u32;
            let captures = m.closureCaptures(id);
            if captures.len > s.remaining { return stopStage(s, "#run exceeded its evaluation budget"); }
            s.remaining -= captures.len;
            for binding in captures {
                let value, found = stageBinding(s, frame, binding);
                if !found { return stopStage(s, "#run closure captures a runtime binding"); }
                squid_support_pooled_buffer::push(s.parts, StagePart {binding, value}, part_runs);
            }
            return stageFunction(s, StageFunction {m.unit, id, start, captures.len as u32, false});
        },
        apply => {
            let fn_node = m.node(n.a);
            if fn_node.tag == squid_check_core::Tag.project {
                let recv = evaluateStage(g, f, s, m, fn_node.a, frame, depth + 1);
                if s.failure.len != 0 || recv.returning_to != 0 { return recv; }
                let ident, has_id = stageReceiverIdentity(s, recv);
                if has_id {
                    let target, has_t = g.dispatchTarget(m, ident, m.projection(fn_node.b).field, squid_check_types::Operator.none);
                    if has_t {
                        let arg = evaluateStage(g, f, s, m, n.b, frame, depth + 1);
                        if s.failure.len != 0 || arg.returning_to != 0 { return arg; }
                        return callStageTarget(g, f, s, m, target, recv, true, arg, depth + 1);
                    }
                }
            }
            let callee = evaluateStage(g, f, s, m, n.a, frame, depth + 1);
            if s.failure.len != 0 || callee.returning_to != 0 { return callee; }
            let arg = evaluateStage(g, f, s, m, n.b, frame, depth + 1);
            if s.failure.len != 0 || arg.returning_to != 0 { return arg; }
            return applyStage(g, f, s, callee, arg, depth + 1);
        },
        product, record, array, construct => {
            let children = m.children(id);
            var count = children.len;
            if n.tag == squid_check_core::Tag.construct && n.b != 0 { count = 1; }
            if count > s.remaining { return stopStage(s, "#run exceeded its evaluation budget"); }
            let start = s.parts.items.len as u32;
            for at in 0..count { squid_support_pooled_buffer::push(s.parts, StagePart {}, part_runs); }
            var tag: u32 = 0;
            var nom_unit: u32 = 0;
            var nom_decl: u32 = 0;
            if n.tag == squid_check_core::Tag.construct {
                let ctor = m.constructor(n.a);
                tag = ctor.tag;
                if ctor.identity.unit != 0 && ctor.identity.unit != m.unit && g.hasUnit(ctor.identity.unit) {
                    let om .= g.units[ctor.identity.unit - 1];
                    for oc in om.constructors {
                        if oc.identity == ctor.identity {
                            let nom = om.nominal(oc.nominal);
                            nom_unit = nom.identity.unit;
                            nom_decl = nom.identity.decl;
                            if nom_unit == 0 { nom_unit = om.unit; }
                            break;
                        }
                    }
                } else {
                    let nom = m.nominal(ctor.nominal);
                    nom_unit = nom.identity.unit;
                    nom_decl = nom.identity.decl;
                    if nom_unit == 0 { nom_unit = m.unit; }
                }
            }
            for at in 0..count {
                var child = n.b;
                if n.tag != squid_check_core::Tag.construct { child = children[at]; }
                let value = evaluateStage(g, f, s, m, child, frame, depth + 1);
                if s.failure.len != 0 || value.returning_to != 0 { return value; }
                var name: u32 = 0;
                if n.tag == squid_check_core::Tag.record {
                    let field = m.types.recordField(m.types.node(n.ty), m.recordDestinations(id)[at]);
                    let spelling = m.fieldSpelling(field.name);
                    if !spelling.present { return stopStage(s, "#run record field has no name"); }
                    name = g.types.fieldName(spelling.value);
                }
                s.parts.items[start + at] = StagePart {name, value};
            }
            let index = s.aggregates.items.len as u32;
            squid_support_pooled_buffer::push(s.aggregates, StageAggregate {n.tag, start, count as u32, tag, nom_unit, nom_decl}, aggregate_runs);
            return StageValue {index, stage_aggregate, 0};
        },
        project => {
            let value = evaluateStage(g, f, s, m, n.a, frame, depth + 1);
            if s.failure.len != 0 || value.returning_to != 0 { return value; }
            if value.ty != stage_aggregate {
                let spelling = m.fieldSpelling(m.projection(n.b).field);
                let ident, has_id = stageReceiverIdentity(s, value);
                if has_id && spelling.present {
                    let target, has_t = g.dispatchTarget(m, ident, m.projection(n.b).field, squid_check_types::Operator.none);
                    if has_t {
                        return callStageTarget(g, f, s, m, target, value, false, StageValue {}, depth + 1);
                    }
                }
                return stopStage(s, "#run requires an aggregate for projection");
            }
            var a = s.aggregates.items[value.bits];
            let spelling = m.fieldSpelling(m.projection(n.b).field);
            if a.kind == squid_check_core::Tag.array && spelling.present && spelling.value == "length" {
                return StageValue { a.len, squid_check_types::u32_type, 0 };
            }
            if a.kind == squid_check_core::Tag.construct && a.len == 1 {
                let payload = s.parts.items[a.start].value;
                if payload.ty != stage_aggregate { return stopStage(s, "#run projected a scalar payload"); }
                a = s.aggregates.items[payload.bits];
            }
            let variants = m.projectionVariants(n.b);
            if a.kind == squid_check_core::Tag.product && variants.len == 1 && variants[0].field < a.len {
                return s.parts.items[a.start + variants[0].field].value;
            }
            if spelling.present && a.kind == squid_check_core::Tag.record {
                let name = g.types.fieldName(spelling.value);
                for at in 0..(a.len as i64) { if s.parts.items[a.start + at].name == name { return s.parts.items[a.start + at].value; } }
            }
            let ident, has_id = stageReceiverIdentity(s, value);
            if has_id {
                let target, has_t = g.dispatchTarget(m, ident, m.projection(n.b).field, squid_check_types::Operator.none);
                if has_t {
                    return callStageTarget(g, f, s, m, target, value, false, StageValue {}, depth + 1);
                }
            }
            return stopStage(s, "#run field missing from the selected value");
        },
        array_op, storage => {
            var operation = squid_backend_collection_ops::Op.get;
            var storage_op = squid_check_storage_ops::Op.read;
            var is_storage = false;
            if n.tag == squid_check_core::Tag.array_op { operation = m.arrayOperation(id); }
            else {
                let st, error = squid_check_storage_ops::opFromCode(n.c);
                if error != squid_error::Error.none { return stopStage(s, "#run requires a supported collection operation"); }
                storage_op = st;
                is_storage = true;
                if st == squid_check_storage_ops::Op.with_capacity {
                    let cap = evaluateStage(g, f, s, m, m.children(id)[0], frame, depth + 1);
                    if s.failure.len != 0 || cap.returning_to != 0 { return cap; }
                    let idx = s.aggregates.items.len as u32;
                    squid_support_pooled_buffer::push(s.aggregates, StageAggregate {squid_check_core::Tag.array, s.parts.items.len as u32, 0, 0, 0, 0}, aggregate_runs);
                    return StageValue {idx, stage_aggregate, 0};
                }
                if st == squid_check_storage_ops::Op.copy {
                    return evaluateStage(g, f, s, m, m.children(id)[0], frame, depth + 1);
                }
                if st == squid_check_storage_ops::Op.zeroize {
                    let v = evaluateStage(g, f, s, m, m.children(id)[0], frame, depth + 1);
                    if s.failure.len != 0 || v.returning_to != 0 { return v; }
                    return StageValue { 0, squid_check_types::unit, 0 };
                }
                if st == squid_check_storage_ops::Op.length { operation = squid_backend_collection_ops::Op.length; }
                else if st == squid_check_storage_ops::Op.push { operation = squid_backend_collection_ops::Op.append; }
                else if st != squid_check_storage_ops::Op.read { return stopStage(s, "#run requires a supported collection operation"); }
            }
            let children = m.children(id);
            let value = evaluateStage(g, f, s, m, children[0], frame, depth + 1);
            if s.failure.len != 0 || value.returning_to != 0 { return value; }
            if operation == squid_backend_collection_ops::Op.generate || operation == squid_backend_collection_ops::Op.fill {
                let source = evaluateStage(g, f, s, m, children[1], frame, depth + 1);
                if s.failure.len != 0 || source.returning_to != 0 { return source; }
                if value.ty != squid_check_types::u32_type || value.bits > s.remaining { return stopStage(s, "#run exceeded its evaluation budget"); }
                s.remaining -= value.bits;
                let start = s.parts.items.len as u32;
                for at in 0..(value.bits as i64) { squid_support_pooled_buffer::push(s.parts, StagePart {}, part_runs); }
                for at in 0..(value.bits as i64) {
                    var item = source;
                    if operation == squid_backend_collection_ops::Op.generate {
                        item = applyStage(g, f, s, source, StageValue {at as u32, squid_check_types::u32_type, 0}, depth + 1);
                        if s.failure.len != 0 || item.returning_to != 0 { return item; }
                    }
                    s.parts.items[start + at].value = item;
                }
                let index = s.aggregates.items.len as u32;
                squid_support_pooled_buffer::push(s.aggregates, StageAggregate {squid_check_core::Tag.array, start, value.bits, 0, 0, 0}, aggregate_runs);
                return StageValue {index, stage_aggregate, 0};
            }
            if value.ty != stage_aggregate || s.aggregates.items[value.bits].kind != squid_check_core::Tag.array { return stopStage(s, "#run requires an array"); }
            let a = s.aggregates.items[value.bits];
            if operation == squid_backend_collection_ops::Op.length { return StageValue {a.len, squid_check_types::u32_type, 0}; }
            if operation == squid_backend_collection_ops::Op.append {
                let item = evaluateStage(g, f, s, m, children[1], frame, depth + 1);
                if s.failure.len != 0 || item.returning_to != 0 { return item; }
                if a.tag != 0 { return stopStage(s, "#run cannot push to build input snapshot"); }
                if (a.len as i64) + 1 > s.remaining { return stopStage(s, "#run exceeded its evaluation budget"); }
                s.remaining -= (a.len as i64) + 1;
                let start = s.parts.items.len as u32;
                for at in 0..(a.len as i64) { squid_support_pooled_buffer::push(s.parts, s.parts.items[a.start + at], part_runs); }
                squid_support_pooled_buffer::push(s.parts, StagePart { 0, item }, part_runs);
                let index = s.aggregates.items.len as u32;
                squid_support_pooled_buffer::push(s.aggregates, StageAggregate {squid_check_core::Tag.array, start, a.len + 1, 0, 0, 0}, aggregate_runs);
                return StageValue {index, stage_aggregate, 0};
            }
            if operation == squid_backend_collection_ops::Op.set {
                let index = evaluateStage(g, f, s, m, children[1], frame, depth + 1);
                if s.failure.len != 0 || index.returning_to != 0 { return index; }
                let item = evaluateStage(g, f, s, m, children[2], frame, depth + 1);
                if s.failure.len != 0 || item.returning_to != 0 { return item; }
                if index.bits >= a.len { return stopStage(s, "#run array index out of bounds"); }
                if a.tag != 0 { return stopStage(s, "#run cannot mutate build input snapshot"); }
                if (a.len as i64) > s.remaining { return stopStage(s, "#run exceeded its evaluation budget"); }
                s.remaining -= a.len as i64;
                let start = s.parts.items.len as u32;
                for at in 0..(a.len as i64) { squid_support_pooled_buffer::push(s.parts, s.parts.items[a.start + at], part_runs); }
                s.parts.items[start + index.bits].value = item;
                let agg_idx = s.aggregates.items.len as u32;
                squid_support_pooled_buffer::push(s.aggregates, StageAggregate {squid_check_core::Tag.array, start, a.len, 0, 0, 0}, aggregate_runs);
                return StageValue {agg_idx, stage_aggregate, 0};
            }
            if operation == squid_backend_collection_ops::Op.load_u32_le || operation == squid_backend_collection_ops::Op.load_u64_le {
                let width: u32 = if operation == squid_backend_collection_ops::Op.load_u64_le { 8 } else { 4 };
                let index = evaluateStage(g, f, s, m, children[1], frame, depth + 1);
                if s.failure.len != 0 || index.returning_to != 0 { return index; }
                if index.bits > a.len || a.len - index.bits < width { return stopStage(s, "#run array index out of bounds"); }
                var acc: u64 = 0;
                if a.tag != 0 {
                    let bytes, found = squid_backend_native_assets::readBuildInput(g.build_inputs, a.tag);
                    if !found { return stopStage(s, "#run input snapshot missing"); }
                    for bi in 0..(width as i64) {
                        acc |= ((bytes[index.bits + (bi as u32)] as u64) << ((bi * 8) as u64));
                    }
                } else {
                    for bi in 0..(width as i64) {
                        let bv: u64 = (s.parts.items[a.start + index.bits + (bi as u32)].value.bits & 0xff) as u64;
                        acc |= (bv << ((bi * 8) as u64));
                    }
                }
                let out_ty = if width == 8 { squid_check_types::u64_type } else { squid_check_types::u32_type };
                return StageValue {(acc & 0xffffffff) as u32, out_ty, 0, (acc >> 32) as u32};
            }
            if operation != squid_backend_collection_ops::Op.get { return stopStage(s, "#run does not support this collection operation"); }
            let index = evaluateStage(g, f, s, m, children[1], frame, depth + 1);
            if s.failure.len != 0 || index.returning_to != 0 { return index; }
            if index.bits >= a.len { return stopStage(s, "#run array index out of bounds"); }
            if a.tag != 0 {
                let bytes, found = squid_backend_native_assets::readBuildInput(g.build_inputs, a.tag);
                if !found { return stopStage(s, "#run input snapshot missing"); }
                return StageValue {bytes[index.bits] as u32, squid_check_types::u32_type, 0};
            }
            return s.parts.items[a.start + index.bits].value;
        },
        scalar, logical => {
            let a = evaluateStage(g, f, s, m, n.a, frame, depth + 1);
            if s.failure.len != 0 || a.returning_to != 0 { return a; }
            if n.tag == squid_check_core::Tag.logical {
                if (n.op == squid_check_core::Op.and_ && a.bits == 0) || (n.op == squid_check_core::Op.or_ && a.bits != 0) { return a; }
                return evaluateStage(g, f, s, m, n.b, frame, depth + 1);
            }
            let b = evaluateStage(g, f, s, m, n.b, frame, depth + 1);
            if s.failure.len != 0 || b.returning_to != 0 { return b; }
            if n.c == 1 && (a.ty == stage_aggregate || b.ty == stage_aggregate) {
                return evalStageAssociated(g, f, s, m, n.op, 0, a, n.b != 0, b, depth);
            }
            return stageScalar(s, n.op, a, b, n.ty);
        },
        associated => {
            let a = evaluateStage(g, f, s, m, n.a, frame, depth + 1);
            if s.failure.len != 0 || a.returning_to != 0 { return a; }
            var b = StageValue {};
            if n.b != 0 {
                b = evaluateStage(g, f, s, m, n.b, frame, depth + 1);
                if s.failure.len != 0 || b.returning_to != 0 { return b; }
            }
            var member: u32 = 0;
            if n.op == squid_check_core::Op.none { member = n.c; }
            return evalStageAssociated(g, f, s, m, n.op, member, a, n.b != 0, b, depth);
        },
        call => { return evaluateStageCall(g, f, s, m, id, frame, depth); },
        bind => {
            let value = evaluateStage(g, f, s, m, n.b, frame, depth + 1);
            if s.failure.len != 0 || value.returning_to != 0 { return value; }
            squid_support_pooled_buffer::push(s.bindings, StageBinding {n.a, value}, binding_runs);
            return StageValue {};
        },
        block_, suite, use_batch => {
            for child in m.children(id) {
                var value = evaluateStage(g, f, s, m, child, frame, depth + 1);
                if s.failure.len != 0 || value.returning_to != 0 {
                    if n.tag == squid_check_core::Tag.block_ && value.returning_to == id { value.returning_to = 0; }
                    return value;
                }
            }
            return StageValue {};
        },
        return_ => {
            var value = evaluateStage(g, f, s, m, n.a, frame, depth + 1);
            if value.returning_to == 0 { value.returning_to = n.b; }
            return value;
        },
        if_value, if_stmt, comptime_if => {
            let condition = evaluateStage(g, f, s, m, n.a, frame, depth + 1);
            if s.failure.len != 0 || condition.returning_to != 0 { return condition; }
            var branch = n.c;
            if condition.bits != 0 { branch = n.b; }
            let result = evaluateStage(g, f, s, m, branch, frame, depth + 1);
            if s.failure.len != 0 || result.returning_to != 0 { return result; }
            for merge in m.branchMerges(id) {
                var from = merge.else_binding;
                if condition.bits != 0 { from = merge.then_binding; }
                let value, found = stageBinding(s, frame, from);
                if found { squid_support_pooled_buffer::push(s.bindings, StageBinding {merge.result, value}, binding_runs); }
            }
            return result;
        },
        comptime_meta => { return evalComptimeMetaStage(g, f, s, m, id, frame, depth); },
        update => {
            let uinfo = m.updateInfo(id);
            let sels = m.updateSelectors(id);
            if sels.len != 1 { return stopStage(s, "#run supports single-step array or field updates"); }
            let root_val = evaluateStage(g, f, s, m, uinfo.root, frame, depth + 1);
            if s.failure.len != 0 || root_val.returning_to != 0 { return root_val; }
            if root_val.ty != stage_aggregate { return stopStage(s, "#run update requires an aggregate"); }
            let agg = s.aggregates.items[root_val.bits];
            let step = sels[0];
            if step.kind == squid_check_core::UpdateKind.index {
                if agg.kind != squid_check_core::Tag.array || agg.tag != 0 { return stopStage(s, "#run index update requires a mutable array"); }
                let idx_val = evaluateStage(g, f, s, m, step.index, frame, depth + 1);
                if s.failure.len != 0 || idx_val.returning_to != 0 { return idx_val; }
                if idx_val.bits >= agg.len { return stopStage(s, "#run array index out of bounds"); }
                let old_elem = s.parts.items[agg.start + idx_val.bits].value;
                let bmark = s.bindings.items.len;
                if uinfo.self_binding != 0 {
                    squid_support_pooled_buffer::push(s.bindings, StageBinding { uinfo.self_binding, old_elem }, binding_runs);
                }
                let new_val = evaluateStage(g, f, s, m, uinfo.value, frame, depth + 1);
                squid_support_pooled_buffer::resize(s.bindings, bmark);
                if s.failure.len != 0 || new_val.returning_to != 0 { return new_val; }
                if (agg.len as i64) > s.remaining { return stopStage(s, "#run exceeded its evaluation budget"); }
                s.remaining -= agg.len as i64;
                let start = s.parts.items.len as u32;
                for at in 0..(agg.len as i64) { squid_support_pooled_buffer::push(s.parts, s.parts.items[agg.start + at], part_runs); }
                s.parts.items[start + idx_val.bits].value = new_val;
                let agg_idx = s.aggregates.items.len as u32;
                squid_support_pooled_buffer::push(s.aggregates, StageAggregate {squid_check_core::Tag.array, start, agg.len, 0, 0, 0}, aggregate_runs);
                return StageValue {agg_idx, stage_aggregate, 0};
            }
            if step.kind == squid_check_core::UpdateKind.field {
                let sp = m.fieldSpelling(m.projection(step.projection).field);
                if !sp.present || agg.kind != squid_check_core::Tag.record { return stopStage(s, "#run field update requires a record"); }
                let fname = g.types.fieldName(sp.value);
                var pos: i64 = -1;
                for at in 0..(agg.len as i64) {
                    if s.parts.items[agg.start + at].name == fname { pos = at; break; }
                }
                if pos < 0 { return stopStage(s, "#run update field missing"); }
                let bmark = s.bindings.items.len;
                if uinfo.self_binding != 0 {
                    squid_support_pooled_buffer::push(s.bindings, StageBinding { uinfo.self_binding, s.parts.items[agg.start + pos].value }, binding_runs);
                }
                let new_val = evaluateStage(g, f, s, m, uinfo.value, frame, depth + 1);
                squid_support_pooled_buffer::resize(s.bindings, bmark);
                if s.failure.len != 0 || new_val.returning_to != 0 { return new_val; }
                let start = s.parts.items.len as u32;
                for at in 0..(agg.len as i64) { squid_support_pooled_buffer::push(s.parts, s.parts.items[agg.start + at], part_runs); }
                s.parts.items[start + pos].value = new_val;
                let agg_idx = s.aggregates.items.len as u32;
                squid_support_pooled_buffer::push(s.aggregates, StageAggregate {squid_check_core::Tag.record, start, agg.len, agg.tag, agg.nom_unit, agg.nom_decl}, aggregate_runs);
                return StageValue {agg_idx, stage_aggregate, 0};
            }
            return stopStage(s, "#run does not support this update kind");
        },
        break_ => {
            let bvals = m.breakValues(id);
            if bvals.len > 64 { return stopStage(s, "#run break carries too many values"); }
            var evaled: StageValue[64] = [StageValue {}; 64];
            for bv, bi in bvals {
                let val = evaluateStage(g, f, s, m, bv, frame, depth + 1);
                if s.failure.len != 0 || val.returning_to != 0 { return val; }
                evaled[bi] = val;
            }
            let start = s.parts.items.len as u32;
            for bv, bi in bvals {
                squid_support_pooled_buffer::push(s.parts, StagePart { bv, evaled[bi] }, part_runs);
            }
            s.break_target = n.a;
            s.break_continue = n.op == squid_check_core::Op.continue_;
            s.break_values_start = start;
            s.break_values_len = bvals.len as u32;
            return StageValue { 0, squid_check_types::unit, 0xfffffffe, 0 };
        },
        loop_ => {
            let info = m.loopInfo(id);
            let carries = m.loopCarries(id);
            let c_start = s.parts.items.len as u32;
            for carry in carries {
                let init_v, ok = stageBinding(s, frame, carry.incoming);
                if !ok { return stopStage(s, "#run loop carry incoming binding missing"); }
                squid_support_pooled_buffer::push(s.parts, StagePart { carry.incoming, init_v }, part_runs);
            }
            var range_cur: u32 = 0;
            var range_end: u32 = 0;
            var arr_agg = StageAggregate { squid_check_core::Tag.invalid, 0, 0, 0, 0, 0 };
            if info.kind == squid_check_core::LoopKind.range {
                let fv = evaluateStage(g, f, s, m, info.first, frame, depth + 1);
                if s.failure.len != 0 || fv.returning_to != 0 { return fv; }
                let ev = evaluateStage(g, f, s, m, info.end, frame, depth + 1);
                if s.failure.len != 0 || ev.returning_to != 0 { return ev; }
                range_cur = fv.bits;
                range_end = ev.bits;
            } else if info.kind == squid_check_core::LoopKind.array {
                let av = evaluateStage(g, f, s, m, info.first, frame, depth + 1);
                if s.failure.len != 0 || av.returning_to != 0 { return av; }
                if av.ty != stage_aggregate || s.aggregates.items[av.bits].kind != squid_check_core::Tag.array {
                    return stopStage(s, "#run loop source must be an array");
                }
                arr_agg = s.aggregates.items[av.bits];
                range_cur = 0;
                range_end = arr_agg.len;
            }
            var broke = false;
            while true {
                if info.kind != squid_check_core::LoopKind.forever && range_cur >= range_end { break; }
                if s.remaining <= 0 { return stopStage(s, "#run exceeded its evaluation budget"); }
                s.remaining -= 1;
                let bmark = s.bindings.items.len;
                for carry, ci in carries {
                    squid_support_pooled_buffer::push(s.bindings, StageBinding { carry.iteration, s.parts.items[c_start + ci].value }, binding_runs);
                }
                if info.pattern != 0 {
                    var item = StageValue { range_cur, squid_check_types::u32_type, 0 };
                    if info.kind == squid_check_core::LoopKind.array {
                        if arr_agg.tag != 0 {
                            let bytes, found = squid_backend_native_assets::readBuildInput(g.build_inputs, arr_agg.tag);
                            if !found { squid_support_pooled_buffer::resize(s.bindings, bmark); return stopStage(s, "#run input snapshot missing"); }
                            item = StageValue { bytes[range_cur] as u32, squid_check_types::u32_type, 0 };
                        } else {
                            item = s.parts.items[arr_agg.start + range_cur].value;
                        }
                    }
                    if !bindStagePattern(g, s, m, info.pattern, item, 0) {
                        squid_support_pooled_buffer::resize(s.bindings, bmark);
                        return stopStage(s, "#run loop pattern did not match");
                    }
                }
                let step_v = evaluateStage(g, f, s, m, info.body, frame, depth + 1);
                if s.failure.len != 0 {
                    squid_support_pooled_buffer::resize(s.bindings, bmark);
                    return step_v;
                }
                if step_v.returning_to == 0xfffffffe {
                    if s.break_target != id {
                        squid_support_pooled_buffer::resize(s.bindings, bmark);
                        return step_v;
                    }
                    let is_cont = s.break_continue;
                    let bv_start = s.break_values_start;
                    let bv_len = s.break_values_len;
                    s.break_target = 0;
                    s.break_continue = false;
                    for carry, ci in carries {
                        if (ci as u32) < bv_len {
                            s.parts.items[c_start + ci].value = s.parts.items[bv_start + ci].value;
                        }
                    }
                    squid_support_pooled_buffer::resize(s.bindings, bmark);
                    if !is_cont { broke = true; break; }
                    if info.kind != squid_check_core::LoopKind.forever { range_cur += 1; }
                    continue;
                }
                if step_v.returning_to != 0 {
                    squid_support_pooled_buffer::resize(s.bindings, bmark);
                    return step_v;
                }
                for carry, ci in carries {
                    let next_v, ok = stageBinding(s, frame, carry.backedge);
                    if ok { s.parts.items[c_start + ci].value = next_v; }
                }
                squid_support_pooled_buffer::resize(s.bindings, bmark);
                if info.kind != squid_check_core::LoopKind.forever { range_cur += 1; }
            }
            for carry, ci in carries {
                if carry.outgoing != 0 {
                    squid_support_pooled_buffer::push(s.bindings, StageBinding { carry.outgoing, s.parts.items[c_start + ci].value }, binding_runs);
                }
            }
            return StageValue {};
        },
        match_ => {
            let info = m.matchInfo(id);
            let inputs = m.matchInputs(id);
            if inputs.len > 16 { return stopStage(s, "#run match has too many inputs"); }
            var in_vals: StageValue[16] = [StageValue {}; 16];
            for inp, ii in inputs {
                let iv = evaluateStage(g, f, s, m, inp, frame, depth + 1);
                if s.failure.len != 0 || iv.returning_to != 0 { return iv; }
                in_vals[ii] = iv;
            }
            let arms = m.matchArms(id);
            for arm, arm_index in arms {
                let rows = m.armRows(arm);
                for row in rows {
                    let pats = m.rowPatterns(row);
                    if pats.len != inputs.len { continue; }
                    let bmark = s.bindings.items.len;
                    var matched = true;
                    for pat, pi in pats {
                        if !bindStagePattern(g, s, m, pat, in_vals[pi], 0) { matched = false; break; }
                    }
                    if matched && arm.guard_ != 0 {
                        let gv = evaluateStage(g, f, s, m, arm.guard_, frame, depth + 1);
                        if s.failure.len != 0 || gv.returning_to != 0 {
                            squid_support_pooled_buffer::resize(s.bindings, bmark);
                            return gv;
                        }
                        if gv.bits == 0 { matched = false; }
                    }
                    if matched {
                        let res = evaluateStage(g, f, s, m, arm.body, frame, depth + 1);
                        if s.failure.len != 0 || res.returning_to != 0 {
                            squid_support_pooled_buffer::resize(s.bindings, bmark);
                            return res;
                        }
                        let merges = m.branchMerges(id);
                        var mvals: StageValue[16] = [StageValue {}; 16];
                        var mhas: bool[16] = [false; 16];
                        if merges.len != 0 && arm_index < 2 {
                            for merge, mi in merges {
                                if mi < 16 {
                                    let from_b = if arm_index == 0 { merge.then_binding } else { merge.else_binding };
                                    let mv, ok = stageBinding(s, frame, from_b);
                                    if ok { mvals[mi] = mv; mhas[mi] = true; }
                                }
                            }
                        }
                        squid_support_pooled_buffer::resize(s.bindings, bmark);
                        if merges.len != 0 && arm_index < 2 {
                            for merge, mi in merges {
                                if mi < 16 && mhas[mi] {
                                    squid_support_pooled_buffer::push(s.bindings, StageBinding { merge.result, mvals[mi] }, binding_runs);
                                }
                            }
                        }
                        return if info.statement { StageValue {} } else { res };
                    }
                    squid_support_pooled_buffer::resize(s.bindings, bmark);
                }
            }
            return stopStage(s, "#run match arm did not match");
        },
        panic => {
            let msg = m.panicMessage(id);
            if msg.len != 0 { return stopStagePanic(s, msg); }
            return stopStage(s, "#run trapped");
        },
        spark => {
            let info = m.sparkInfo(id);
            if info.init != 0 { return stopStage(s, "#run does not support par_reduce"); }
            if m.sparkExtraDimCount(id) != 0 { return stopStage(s, "#run does not support multi-dimensional spark"); }
            if info.is_range {
                let start_v = evaluateStage(g, f, s, m, info.source, frame, depth + 1);
                if s.failure.len != 0 || start_v.returning_to != 0 { return start_v; }
                let end_v = evaluateStage(g, f, s, m, info.end, frame, depth + 1);
                if s.failure.len != 0 || end_v.returning_to != 0 { return end_v; }
                if start_v.ty != squid_check_types::u32_type || end_v.ty != squid_check_types::u32_type {
                    return stopStage(s, "#run spark range requires U32 bounds");
                }
                var count: u32 = 0;
                if end_v.bits > start_v.bits { count = end_v.bits - start_v.bits; }
                if count > s.remaining { return stopStage(s, "#run exceeded its evaluation budget"); }
                s.remaining -= count;
                let parts_start = s.parts.items.len as u32;
                for at in 0..(count as i64) { squid_support_pooled_buffer::push(s.parts, StagePart {}, part_runs); }
                for at in 0..(count as i64) {
                    let bmark = s.bindings.items.len;
                    let item = StageValue { start_v.bits + (at as u32), squid_check_types::u32_type, 0 };
                    if !bindStagePattern(g, s, m, info.pattern, item, 0) {
                        squid_support_pooled_buffer::resize(s.bindings, bmark);
                        return stopStage(s, "#run spark pattern did not match");
                    }
                    let out = evaluateStage(g, f, s, m, info.body, frame, depth + 1);
                    squid_support_pooled_buffer::resize(s.bindings, bmark);
                    if s.failure.len != 0 || out.returning_to != 0 { return out; }
                    s.parts.items[parts_start + at].value = out;
                }
                let index = s.aggregates.items.len as u32;
                squid_support_pooled_buffer::push(s.aggregates, StageAggregate {squid_check_core::Tag.array, parts_start, count, 0, 0, 0}, aggregate_runs);
                return StageValue {index, stage_aggregate, 0};
            }
            let src_v = evaluateStage(g, f, s, m, info.source, frame, depth + 1);
            if s.failure.len != 0 || src_v.returning_to != 0 { return src_v; }
            if src_v.ty != stage_aggregate || s.aggregates.items[src_v.bits].kind != squid_check_core::Tag.array {
                return stopStage(s, "#run spark requires an array or range source");
            }
            let src_agg = s.aggregates.items[src_v.bits];
            if src_agg.len > s.remaining { return stopStage(s, "#run exceeded its evaluation budget"); }
            s.remaining -= src_agg.len;
            let parts_start = s.parts.items.len as u32;
            for at in 0..(src_agg.len as i64) { squid_support_pooled_buffer::push(s.parts, StagePart {}, part_runs); }
            for at in 0..(src_agg.len as i64) {
                var item = StageValue {};
                if src_agg.tag != 0 {
                    let bytes, found = squid_backend_native_assets::readBuildInput(g.build_inputs, src_agg.tag);
                    if !found { return stopStage(s, "#run input snapshot missing"); }
                    item = StageValue { bytes[at], squid_check_types::u32_type, 0 };
                } else {
                    item = s.parts.items[src_agg.start + at].value;
                }
                let bmark = s.bindings.items.len;
                if !bindStagePattern(g, s, m, info.pattern, item, 0) {
                    squid_support_pooled_buffer::resize(s.bindings, bmark);
                    return stopStage(s, "#run spark pattern did not match");
                }
                let out = evaluateStage(g, f, s, m, info.body, frame, depth + 1);
                squid_support_pooled_buffer::resize(s.bindings, bmark);
                if s.failure.len != 0 || out.returning_to != 0 { return out; }
                s.parts.items[parts_start + at].value = out;
            }
            let index = s.aggregates.items.len as u32;
            squid_support_pooled_buffer::push(s.aggregates, StageAggregate {squid_check_core::Tag.array, parts_start, src_agg.len, 0, 0, 0}, aggregate_runs);
            return StageValue {index, stage_aggregate, 0};
        },
        comptime_for => {
            let mode = m.extra[n.c + 2];
            if mode != 4 { return stopStage(s, "#run only supports integer-range #for"); }
            let cstart = m.extra[n.c];
            let clen = m.extra[n.c + 1];
            let carries = m.loop_carries[cstart..cstart + clen];
            let sv = evaluateStage(g, f, s, m, m.extra[n.c + 3], frame, depth + 1);
            if s.failure.len != 0 || sv.returning_to != 0 { return sv; }
            let ev = evaluateStage(g, f, s, m, m.extra[n.c + 4], frame, depth + 1);
            if s.failure.len != 0 || ev.returning_to != 0 { return ev; }
            if sv.ty != squid_check_types::u32_type || ev.ty != squid_check_types::u32_type {
                return stopStage(s, "#for range bounds must evaluate to U32");
            }
            var count: u32 = 0;
            if ev.bits > sv.bits { count = ev.bits - sv.bits; }
            if count > 256 || (count as i64) > s.remaining {
                return stopStage(s, "#for range exceeds evaluation limit");
            }
            s.remaining -= count as i64;
            if carries.len > 16 { return stopStage(s, "#run #for carry limit exceeded"); }
            var cur: StageValue[16] = [StageValue {}; 16];
            for carry, ci in carries {
                let cv, found = stageBinding(s, frame, carry.incoming);
                if !found { return stopStage(s, "#run #for carry missing incoming value"); }
                cur[ci] = cv;
            }
            for step in 0..(count as i64) {
                let bmark = s.bindings.items.len;
                squid_support_pooled_buffer::push(s.bindings, StageBinding { n.a, StageValue { sv.bits + (step as u32), squid_check_types::u32_type, 0 } }, binding_runs);
                for carry, ci in carries {
                    squid_support_pooled_buffer::push(s.bindings, StageBinding { carry.iteration, cur[ci] }, binding_runs);
                }
                let res = evaluateStage(g, f, s, m, n.b, frame, depth + 1);
                if s.failure.len != 0 || res.returning_to != 0 {
                    squid_support_pooled_buffer::resize(s.bindings, bmark);
                    return res;
                }
                for carry, ci in carries {
                    let bv, found = stageBinding(s, frame, carry.backedge);
                    if found { cur[ci] = bv; }
                }
                squid_support_pooled_buffer::resize(s.bindings, bmark);
            }
            for carry, ci in carries {
                squid_support_pooled_buffer::push(s.bindings, StageBinding { carry.outgoing, cur[ci] }, binding_runs);
            }
            return StageValue { 0, squid_check_types::unit, 0 };
        },
        fork_, with_handle, flat_op => { return stopStage(s, "#run does not support this construct"); },
        _ => { return stopStage(s, "#run requires a supported closed expression"); },
    }
}

// Reconstruct an ordinary Squid value using the layout selected by the caller.
// Evaluation can share subtrees. Bound expansion independently when embedding.
recursive fn emitStageValue(g: Generator&, f: Fn&, s: const Stage&, v: StageValue, ty: Ty, id: u32, remaining: i64&, depth: i64) -> Val, Error {
    let m .= g.units[f.unit - 1];
    if remaining == 0 || depth >= 256 { return neverVal(), g.fail(m, id, "#run result exceeded its materialization budget"); }
    remaining--;
    if v.ty == stage_function {
        let fun = s.functions.items[v.bits];
        if tagOf(g, ty) != squid_direct_types::Tag.function { return neverVal(), g.fail(m, id, "#run function result shape mismatch"); }
        if fun.named { return bindingValue(g, f, BindingRef {fun.unit, fun.target}, ty, false, id); }
        let owner .= g.units[fun.unit - 1];
        var env = Env {};
        g.types.match_(owner, owner.typeOf(fun.target), ty, env);
        let values = g.reserveVals(fun.count);
        for at in 0..(fun.count as i64) {
            let part = s.parts.items[fun.captures + at];
            let capture_ty, error = g.types.lower(owner, owner.binding(part.name).ty, env);
            if error != squid_direct_types::Error.none { return neverVal(), g.fail(m, id, "#run needs a concrete captured type"); }
            let capture, error = emitStageValue(g, f, s, part.value, capture_ty, id, remaining, depth + 1);
            if error != squid_direct_types::Error.none { return capture, error; }
            g.s.vals[values.start + at] = capture;
        }
        let key = InstanceKey {squid_direct_emit::InstanceKind.lambda, fun.unit, fun.target, ty, f.instance_id, f.evidence_context};
        var instance, present = g.find(key);
        if !present {
            let capture_types = Tys {g.s.tys.len as u32, fun.count};
            for at in 0..(fun.count as i64) { g.s.tys.push(g.s.vals[values.start + at].ty); }
            let arrow = g.types.node(ty);
            let parameters = g.saveTys([arrow.a]);
            let created, error = g.addInstanceWith(key, env, parameters, arrow.b, true, capture_types, owner, fun.target);
            if error != squid_direct_types::Error.none { return neverVal(), error; }
            instance = created;
        } else {
            let layout = g.s.instances[instance].captures;
            if layout.len != fun.count { return neverVal(), g.fail(m, id, "#run closure capture count mismatch"); }
            for at in 0..(fun.count as i64) {
                if g.s.tys[layout.start + at] != g.s.vals[values.start + at].ty { return neverVal(), g.fail(m, id, "#run closure capture layout mismatch"); }
            }
        }
        return makeClosure(g, f, instance, ty, values, id);
    }
    if v.ty != stage_aggregate {
        if ty == squid_direct_types::unit { return unitVal(), squid_direct_types::Error.none; }
        if !isScalarTag(tagOf(g, ty)) { return neverVal(), g.fail(m, id, "#run scalar result shape mismatch"); }
        pushConstant(g, ty, v.bits, v.high);
        return pop(g, f, ty, id);
    }
    let a = s.aggregates.items[v.bits];
    let shape = g.types.node(ty);
    if a.kind == squid_check_core::Tag.construct {
        let cases, error = g.types.variants(ty);
        if error != squid_direct_types::Error.none { return neverVal(), g.typeFailure(m, id); }
        for at in 0..(cases.len as i64) {
            if g.types.variant_tags[cases.tags + at] != a.tag { continue; }
            var payload = unitVal();
            if a.len != 0 {
                let part_ty = g.types.variant_payloads[cases.payloads + at];
                let part, error = emitStageValue(g, f, s, s.parts.items[a.start].value, part_ty, id, remaining, depth + 1);
                if error != squid_direct_types::Error.none { return part, error; }
                payload = part;
            }
            return wrapVariant(g, f, ty, a.tag, payload, id);
        }
        return neverVal(), g.fail(m, id, "#run constructor result shape mismatch");
    }
    if a.len > remaining { return neverVal(), g.fail(m, id, "#run result exceeded its materialization budget"); }
    if a.kind == squid_check_core::Tag.array && a.tag != 0 {
        let bytes, found = squid_backend_native_assets::readBuildInput(g.build_inputs, a.tag);
        if !found { return neverVal(), g.fail(m, id, "#run input snapshot missing"); }
        let values = g.reserveVals(bytes.len);
        remaining -= bytes.len;
        for byte, at in bytes {
            let local = constLocal(g, f, byte as u32);
            let item = valOf1(g, squid_direct_types::u32_, local);
            g.s.vals[values.start + at] = item;
        }
        return arrayFromValues(g, f, ty, values, id);
    }
    let values = g.reserveVals(a.len);
    for at in 0..(a.len as i64) {
        let part = s.parts.items[a.start + at];
        var position = at;
        var child_ty = shape.a;
        if shape.tag == squid_direct_types::Tag.tuple {
            child_ty = g.types.tupleItems(ty)[at];
        } else if shape.tag == squid_direct_types::Tag.record {
            if a.kind != squid_check_core::Tag.record { return neverVal(), g.fail(m, id, "#run requires named record fields"); }
            position = g.types.findField(ty, part.name);
            if position < 0 { return neverVal(), g.fail(m, id, "#run record result shape mismatch"); }
            child_ty = g.types.recordField(ty, position).ty;
        } else if a.kind != squid_check_core::Tag.array {
            return neverVal(), g.fail(m, id, "#run result shape mismatch");
        }
        let item, error = emitStageValue(g, f, s, part.value, child_ty, id, remaining, depth + 1);
        if error != squid_direct_types::Error.none { return item, error; }
        g.s.vals[values.start + position] = item;
    }
    if a.kind == squid_check_core::Tag.array { return arrayFromValues(g, f, ty, values, id); }
    let boxed, error = isBoxed(g, f, ty, id);
    if error != squid_direct_types::Error.none { return neverVal(), error; }
    if boxed {
        let base, error = newBlock(g, f, ty, id);
        if error != squid_direct_types::Error.none { return neverVal(), error; }
        for at in 0..(values.len as i64) {
            let item = g.s.vals[values.start + at];
            var offset: u32 = 0;
            if shape.tag == squid_direct_types::Tag.record {
                let foff, ferr = fieldOffset(g, f, ty, at, id);
                if ferr != squid_direct_types::Error.none { return neverVal(), ferr; }
                offset = foff;
            } else {
                let ioff, ierr = itemOffset(g, f, ty, at, id);
                if ierr != squid_direct_types::Error.none { return neverVal(), ierr; }
                offset = ioff;
            }
            let written = writeFlat(g, f, base, offset, item, id);
            if written != squid_direct_types::Error.none { return neverVal(), written; }
        }
        return valOf1(g, ty, base), squid_direct_types::Error.none;
    }
    let start = g.s.words.len as u32;
    for at in 0..(values.len as i64) {
        let item = g.s.vals[values.start + at];
        for word in 0..(item.len as i64) { let local = g.s.words[item.start + word]; g.s.words.push(local); }
    }
    return Val {ty, start, (g.s.words.len as u32) - start}, squid_direct_types::Error.none;
}
