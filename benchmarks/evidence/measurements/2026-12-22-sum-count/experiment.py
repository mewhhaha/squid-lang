"""Apply a measurement-only edit in a fresh source snapshot at 4edfcdd4."""
from pathlib import Path
import sys

guard = {
    "both": "!by_item && !by_one",
    "sum": "!by_item",
    "count": "!by_one",
}[sys.argv[1]]
path = Path("compiler-goose/src/direct/function_spark.goose")
source = path.read_text()
assert "fn emitLiveAdd(" not in source
start = source.index("recursive fn emitPairedStep(")
call = source.index("        let before = f.abort_sources;", start)
helper = '''// Experiment with always-live, uncaptured, primitive U32 additions only.
// Match the actual forwarding adapter, operands and resolved operation.
fn emitLiveAdd(g: Generator&, f: Fn&, callback: Val, payload: Val, item: Val, id: u32) -> bool {
    if payload.ty != wasmty::u32_ || payload.len != 1 { return false; }
    let idx = findKnownClosure(f, w(g, callback, 0), w(g, callback, 1));
    if idx < 0 { return false; }
    let kc = f.known_closures[idx];
    if kc.kind != 1 || kc.cap_count != 0 { return false; }
    let m .= g.units[kc.unit - 1];
    let body .= m.body(kc.id);
    if !body || m.bodyParameters(body).len != 2 { return false; }
    let arg, _ = streamAdapter(g, m, peelStreamExpr(m, body.root), StreamAdapter.forward);
    if arg == 0 { return false; }
    let n = m.node(arg);
    if (n.tag != core::Tag.scalar && n.tag != core::Tag.associated) ||
        forwardedParameter(m, body, n.a) != 0 || n.b == 0 { return false; }
    let op_, alias, ok = resolveSparkScalarOp(g, m, n.op, n.c, n.tag == core::Tag.associated, payload.ty);
    if !ok || op_ != core::Op.add { return false; }
    let by_item = item.ty == wasmty::u32_ && forwardedParameter(m, body, n.b) == 1;
    let by_one = isConstIntVal(m, n.b, 1);
    if GUARD { return false; }
    if alias.binding != 0 { g.recordInlined(alias.unit, alias.binding); }
    lget(g, w(g, payload, 0));
    if by_item {
        reportDecision(g, f, id, "loop", "proven", "live_add_item");
        lget(g, w(g, item, 0));
    } else {
        reportDecision(g, f, id, "loop", "proven", "live_add_one");
        reloc::unpatchableOperand(m.unit, n.b);
        i32Const(g, 1);
    }
    op(g, OP_i32_add);
    lset(g, w(g, payload, 0));
    return true;
}

'''
insert = "        if entry.always_live && emitLiveAdd(g, f, entry.callback, payload, item, id) { continue; }\n"
path.write_text(source[:start] + helper.replace("GUARD", guard) + source[start:call] + insert + source[call:])
