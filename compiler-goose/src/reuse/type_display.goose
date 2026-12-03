// Diagnostic rendering shares the source solver's bounded presentation policy.
namespace squid_reuse_type_display;
import check.types;
import check.effects;
import check.storage_types;
import support.error;
type Error = squid_error::Error;
type Tag = squid_check_types::Tag;
fn append<C>(context: C&, bytes: u8[>..<]&, ty: u32) -> Error { var budget: i64 = 256; return appendBounded(context, bytes, ty, budget); }
fn appendBounded<C>(context: C&, bytes: u8[>..<]&, ty: u32, budget: i64&) -> Error { return render(context, bytes, ty, 0, budget, false); }
fn appendStable<C>(context: C&, bytes: u8[>..<]&, ty: u32) -> Error { var budget: i64 = 256; return render(context, bytes, ty, 0, budget, true); }
fn text<C>(context: C&, bytes: u8[>..<]&, value: const u8[:]) -> Error {
    let limit: i64 = 8192;
    if bytes.len >= limit { return squid_error::Error.none; }
    let remaining = limit - bytes.len;
    if value.len <= remaining { bytes.append(value); return squid_error::Error.none; }
    var count = max(remaining - 3, 0);
    while count != 0 && value[count] & 0xc0 == 0x80 { count--; }
    bytes.append(value[..count]); let ellipsis: const u8[:] = "...";
    bytes.append(ellipsis[..min(remaining - count, 3)]); return squid_error::Error.none;
}
fn number<C>(context: C&, bytes: u8[>..<]&, value: u32) -> Error {
    var buffer: u8[16]; var at: i64 = 16; var rest = value;
    loop { at--; buffer[at] = ('0' + rest % 10) as u8; rest /= 10; if rest == 0 { break; } }
    return text(context, bytes, buffer[at..]);
}
fn usageName(code: u32) -> const u8[:] {
    match code { 0 => "unique", 1 => "shared", 2 => "borrow", 3 => "borrow_mut", 4 => "once", 5 => "many", 6 => "cleanup", 7 => "concurrent", 8 => "own", _ => { abort("invalid diagnostic usage kind"); } }
}
recursive fn render<C>(context: C&, bytes: u8[>..<]&, ty: u32, depth: i64, budget: i64&, stable: bool) -> Error {
    if depth >= 32 || budget == 0 { return text(context, bytes, "..."); }
    budget--; var root = context.types.head(ty, 0);
    if !stable { let resolved, error = context.types.resolve(ty, 0); if error != squid_error::Error.none { return error; } root = resolved; }
    let node = context.types.node(root);
    match node.tag {
        forall, existential => {
            var keyword: const u8[:] = "forall ["; if node.tag == squid_check_types::Tag.existential { keyword = "exists ["; }
            { let propagated_error = text(context, bytes, keyword); if propagated_error != squid_error::Error.none { return propagated_error; } }
            for index in 0..node.c {
                if budget == 0 { { let propagated_error = text(context, bytes, "..."); if propagated_error != squid_error::Error.none { return propagated_error; } } break; }
                if index != 0 { { let propagated_error = text(context, bytes, ", "); if propagated_error != squid_error::Error.none { return propagated_error; } } }
                let binder = context.types.list(squid_check_types::List { node.b, node.c , ..})[index];
                { let propagated_error = render(context, bytes, binder, depth + 1, budget, stable); if propagated_error != squid_error::Error.none { return propagated_error; } }
            }
            { let propagated_error = text(context, bytes, "] => "); if propagated_error != squid_error::Error.none { return propagated_error; } } { let propagated_error = render(context, bytes, node.a, depth + 1, budget, stable); if propagated_error != squid_error::Error.none { return propagated_error; } }
        },
        bound => { { let propagated_error = text(context, bytes, "a"); if propagated_error != squid_error::Error.none { return propagated_error; } } { let propagated_error = number(context, bytes, node.a); if propagated_error != squid_error::Error.none { return propagated_error; } } },
        rigid => { { let propagated_error = text(context, bytes, "^a"); if propagated_error != squid_error::Error.none { return propagated_error; } } { let propagated_error = number(context, bytes, node.b); if propagated_error != squid_error::Error.none { return propagated_error; } } { let propagated_error = text(context, bytes, "@scope"); if propagated_error != squid_error::Error.none { return propagated_error; } } { let propagated_error = number(context, bytes, node.a); if propagated_error != squid_error::Error.none { return propagated_error; } } },
        usage => {
            { let propagated_error = text(context, bytes, usageName(node.b)); if propagated_error != squid_error::Error.none { return propagated_error; } }
            if node.c != 0 { { let propagated_error = text(context, bytes, " "); if propagated_error != squid_error::Error.none { return propagated_error; } } { let propagated_error = render(context, bytes, node.c, depth + 1, budget, stable); if propagated_error != squid_error::Error.none { return propagated_error; } } }
            { let propagated_error = text(context, bytes, " "); if propagated_error != squid_error::Error.none { return propagated_error; } } { let propagated_error = render(context, bytes, node.a, depth + 1, budget, stable); if propagated_error != squid_error::Error.none { return propagated_error; } }
        },
        instance_version => { { let propagated_error = text(context, bytes, "@invocation"); if propagated_error != squid_error::Error.none { return propagated_error; } } }, instance_selection => { { let propagated_error = text(context, bytes, "@selection"); if propagated_error != squid_error::Error.none { return propagated_error; } } },
        erased_proof => { { let propagated_error = text(context, bytes, "@proof"); if propagated_error != squid_error::Error.none { return propagated_error; } } },
        scoped => {
            { let propagated_error = render(context, bytes, node.a, depth + 1, budget, stable); if propagated_error != squid_error::Error.none { return propagated_error; } } { let propagated_error = text(context, bytes, " @scope"); if propagated_error != squid_error::Error.none { return propagated_error; } }
            { let propagated_error = number(context, bytes, node.b); if propagated_error != squid_error::Error.none { return propagated_error; } } { let propagated_error = text(context, bytes, ":"); if propagated_error != squid_error::Error.none { return propagated_error; } } { let propagated_error = number(context, bytes, node.c); if propagated_error != squid_error::Error.none { return propagated_error; } }
        },
        absent => { { let propagated_error = text(context, bytes, "?"); if propagated_error != squid_error::Error.none { return propagated_error; } } }, unit => { { let propagated_error = text(context, bytes, "Unit"); if propagated_error != squid_error::Error.none { return propagated_error; } } }, boolean => { { let propagated_error = text(context, bytes, "Bool"); if propagated_error != squid_error::Error.none { return propagated_error; } } },
        unsigned32 => { { let propagated_error = text(context, bytes, "U32"); if propagated_error != squid_error::Error.none { return propagated_error; } } }, floating32 => { { let propagated_error = text(context, bytes, "F32"); if propagated_error != squid_error::Error.none { return propagated_error; } } },
        unsigned8 => { let err = text(context, bytes, "U8"); if err != squid_error::Error.none { return err; } },
        signed32 => { let err = text(context, bytes, "I32"); if err != squid_error::Error.none { return err; } },
        unsigned64 => { let err = text(context, bytes, "U64"); if err != squid_error::Error.none { return err; } },
        signed64 => { let err = text(context, bytes, "I64"); if err != squid_error::Error.none { return err; } },
        floating64 => { let err = text(context, bytes, "F64"); if err != squid_error::Error.none { return err; } },
        signed8 => { let err = text(context, bytes, "I8"); if err != squid_error::Error.none { return err; } },
        unsigned16 => { let err = text(context, bytes, "U16"); if err != squid_error::Error.none { return err; } },
        signed16 => { let err = text(context, bytes, "I16"); if err != squid_error::Error.none { return err; } },
        never => { { let propagated_error = text(context, bytes, "Never"); if propagated_error != squid_error::Error.none { return propagated_error; } } },
        variable => { { let propagated_error = text(context, bytes, "?t"); if propagated_error != squid_error::Error.none { return propagated_error; } } { let propagated_error = number(context, bytes, node.a); if propagated_error != squid_error::Error.none { return propagated_error; } } },
        array => {
            { let propagated_error = text(context, bytes, "#["); if propagated_error != squid_error::Error.none { return propagated_error; } }
            { let propagated_error = render(context, bytes, node.a, depth + 1, budget, stable); if propagated_error != squid_error::Error.none { return propagated_error; } }
            return text(context, bytes, "]");
        },
        list, cursor => {
            var keyword: const u8[:] = "List "; if node.tag == squid_check_types::Tag.cursor { keyword = "Cursor "; }
            { let propagated_error = text(context, bytes, keyword); if propagated_error != squid_error::Error.none { return propagated_error; } } { let propagated_error = render(context, bytes, node.a, depth + 1, budget, stable); if propagated_error != squid_error::Error.none { return propagated_error; } }
        },
        function => {
            { let propagated_error = text(context, bytes, "("); if propagated_error != squid_error::Error.none { return propagated_error; } } { let propagated_error = render(context, bytes, node.a, depth + 1, budget, stable); if propagated_error != squid_error::Error.none { return propagated_error; } }
            { let propagated_error = text(context, bytes, " -> "); if propagated_error != squid_error::Error.none { return propagated_error; } } { let propagated_error = render(context, bytes, node.b, depth + 1, budget, stable); if propagated_error != squid_error::Error.none { return propagated_error; } }
            var row_id = node.c;
            if !stable { let resolved, error = context.types.resolveEffects(node.c, 0); if error != squid_error::Error.none { return error; } row_id = resolved; }
            let row = context.types.effects.node(row_id);
            if row.labels.len != 0 {
                { let propagated_error = text(context, bytes, " ! {"); if propagated_error != squid_error::Error.none { return propagated_error; } }
                for index in 0..row.labels.len {
                    if budget == 0 { { let propagated_error = text(context, bytes, "..."); if propagated_error != squid_error::Error.none { return propagated_error; } } break; } budget--;
                    let label = context.types.effects.list(row.labels)[index];
                    if index != 0 { { let propagated_error = text(context, bytes, ", "); if propagated_error != squid_error::Error.none { return propagated_error; } } }
                    if label == squid_check_types::foreign_operation { { let propagated_error = text(context, bytes, "Foreign"); if propagated_error != squid_error::Error.none { return propagated_error; } } continue; }
                    let operation = context.types.operation(label); var name: u32 = 0;
                    for template in context.effect_templates { if template.identity == operation.identity { name = template.name; break; } }
                    if name == 0 { { let propagated_error = text(context, bytes, "operation"); if propagated_error != squid_error::Error.none { return propagated_error; } } } else { { let propagated_error = text(context, bytes, context.pool.get(name)); if propagated_error != squid_error::Error.none { return propagated_error; } } }
                    if operation.instance.decl != 0 { { let propagated_error = text(context, bytes, " @scope"); if propagated_error != squid_error::Error.none { return propagated_error; } } { let propagated_error = number(context, bytes, operation.instance.unit); if propagated_error != squid_error::Error.none { return propagated_error; } } { let propagated_error = text(context, bytes, ":"); if propagated_error != squid_error::Error.none { return propagated_error; } } { let propagated_error = number(context, bytes, operation.instance.decl); if propagated_error != squid_error::Error.none { return propagated_error; } } }
                    for argument_index in 0..operation.arguments.len {
                        if budget == 0 { { let propagated_error = text(context, bytes, " ..."); if propagated_error != squid_error::Error.none { return propagated_error; } } break; }
                        let argument = context.types.list(operation.arguments)[argument_index];
                        { let propagated_error = text(context, bytes, " "); if propagated_error != squid_error::Error.none { return propagated_error; } } { let propagated_error = render(context, bytes, argument, depth + 1, budget, stable); if propagated_error != squid_error::Error.none { return propagated_error; } }
                    }
                }
                if row.tail != squid_check_effects::Tail.closed { { let propagated_error = text(context, bytes, " | ?e"); if propagated_error != squid_error::Error.none { return propagated_error; } } }
                { let propagated_error = text(context, bytes, "}"); if propagated_error != squid_error::Error.none { return propagated_error; } }
            }
            { let propagated_error = text(context, bytes, ")"); if propagated_error != squid_error::Error.none { return propagated_error; } }
        },
        product => {
            { let propagated_error = text(context, bytes, "("); if propagated_error != squid_error::Error.none { return propagated_error; } }
            for index in 0..node.b {
                if budget == 0 { { let propagated_error = text(context, bytes, ", ..."); if propagated_error != squid_error::Error.none { return propagated_error; } } break; }
                let child = context.types.list(squid_check_types::List { node.a, node.b , ..})[index];
                if index != 0 { { let propagated_error = text(context, bytes, ", "); if propagated_error != squid_error::Error.none { return propagated_error; } } }
                { let propagated_error = render(context, bytes, child, depth + 1, budget, stable); if propagated_error != squid_error::Error.none { return propagated_error; } }
            }
            if node.b == 1 { { let propagated_error = text(context, bytes, ","); if propagated_error != squid_error::Error.none { return propagated_error; } } }
            { let propagated_error = text(context, bytes, ")"); if propagated_error != squid_error::Error.none { return propagated_error; } }
        },
        record => {
            { let propagated_error = text(context, bytes, "{ "); if propagated_error != squid_error::Error.none { return propagated_error; } }
            for index in 0..node.b {
                if budget == 0 { { let propagated_error = text(context, bytes, ", ..."); if propagated_error != squid_error::Error.none { return propagated_error; } } break; }
                if index != 0 { { let propagated_error = text(context, bytes, ", "); if propagated_error != squid_error::Error.none { return propagated_error; } } }
                let field = context.types.recordField(node, index);
                { let propagated_error = text(context, bytes, context.pool.get(field.name)); if propagated_error != squid_error::Error.none { return propagated_error; } } { let propagated_error = text(context, bytes, ": "); if propagated_error != squid_error::Error.none { return propagated_error; } }
                { let propagated_error = render(context, bytes, field.ty, depth + 1, budget, stable); if propagated_error != squid_error::Error.none { return propagated_error; } }
            }
            { let propagated_error = text(context, bytes, " }"); if propagated_error != squid_error::Error.none { return propagated_error; } }
        },
        nominal, type_constructor => {
            if squid_check_storage_types::isLengthLiteral(node.a, node.b) {
                return number(context, bytes, squid_check_storage_types::lengthLiteralValue(node.b));
            }
            if squid_check_storage_types::isLenOp(node.a, node.b) && node.tag == squid_check_types::Tag.nominal {
                let args = context.types.nominalArguments(node);
                if args.len == 2 {
                    let sym = if node.b == squid_check_storage_types::len_add { " + " }
                        else if node.b == squid_check_storage_types::len_sub { " - " }
                        else if node.b == squid_check_storage_types::len_mul { " * " }
                        else { " / " };
                    { let propagated_error = render(context, bytes, args[0], depth + 1, budget, stable); if propagated_error != squid_error::Error.none { return propagated_error; } }
                    { let propagated_error = text(context, bytes, sym); if propagated_error != squid_error::Error.none { return propagated_error; } }
                    return render(context, bytes, args[1], depth + 1, budget, stable);
                }
            }
            if node.a == 0xffffffff && node.b == squid_check_storage_types::int_domain && node.tag == squid_check_types::Tag.nominal {
                var segs: squid_check_storage_types::IntSeg[16] = [squid_check_storage_types::IntSeg { 0, 0 }; 16];
                let ok, _, count, signed = squid_check_storage_types::readIntDomain(context.types, root, segs[..]);
                if ok && count > 0 {
                    for si in 0..count {
                        if si != 0 {
                            let e = text(context, bytes, " | ");
                            if e != squid_error::Error.none { return e; }
                        }
                        let lo = segs[si].lo;
                        let hi = segs[si].hi;
                        if signed {
                            let e1 = text(context, bytes, str(lo as! i64));
                            if e1 != squid_error::Error.none { return e1; }
                            if lo != hi {
                                let e2 = text(context, bytes, "..=");
                                if e2 != squid_error::Error.none { return e2; }
                                let e3 = text(context, bytes, str(hi as! i64));
                                if e3 != squid_error::Error.none { return e3; }
                            }
                        } else {
                            let e1 = text(context, bytes, str(lo));
                            if e1 != squid_error::Error.none { return e1; }
                            if lo != hi {
                                let e2 = text(context, bytes, "..=");
                                if e2 != squid_error::Error.none { return e2; }
                                let e3 = text(context, bytes, str(hi));
                                if e3 != squid_error::Error.none { return e3; }
                            }
                        }
                    }
                    return squid_error::Error.none;
                }
            }
            if node.a == 0xffffffff && node.b == squid_check_storage_types::str_domain && node.tag == squid_check_types::Tag.nominal {
                let rec_id = squid_check_storage_types::strDomainRecord(context.types, root);
                if rec_id != 0 {
                    let rec = context.types.node(rec_id);
                    if rec.tag == squid_check_types::Tag.record {
                        for fi in 0..rec.b {
                            if fi != 0 {
                                let e = text(context, bytes, " | ");
                                if e != squid_error::Error.none { return e; }
                            }
                            let e1 = text(context, bytes, "\"");
                            if e1 != squid_error::Error.none { return e1; }
                            let e2 = text(context, bytes, context.pool.get(context.types.recordField(rec, fi).name));
                            if e2 != squid_error::Error.none { return e2; }
                            let e3 = text(context, bytes, "\"");
                            if e3 != squid_error::Error.none { return e3; }
                        }
                        return squid_error::Error.none;
                    }
                }
            }
            let storage = squid_check_storage_types::identity(node.a, node.b);
            if storage.present && node.tag == squid_check_types::Tag.nominal {
                let args = context.types.nominalArguments(node);
                if storage.value == squid_check_storage_types::shared && args.len == 1 {
                    { let propagated_error = text(context, bytes, "*"); if propagated_error != squid_error::Error.none { return propagated_error; } }
                    return render(context, bytes, args[0], depth + 1, budget, stable);
                }
                if storage.value == squid_check_storage_types::view && args.len == 1 {
                    { let propagated_error = text(context, bytes, "&["); if propagated_error != squid_error::Error.none { return propagated_error; } }
                    { let propagated_error = render(context, bytes, args[0], depth + 1, budget, stable); if propagated_error != squid_error::Error.none { return propagated_error; } }
                    return text(context, bytes, "]");
                }
                if storage.value == squid_check_storage_types::sized_view && args.len == 2 {
                    { let propagated_error = text(context, bytes, "&["); if propagated_error != squid_error::Error.none { return propagated_error; } }
                    { let propagated_error = render(context, bytes, args[0], depth + 1, budget, stable); if propagated_error != squid_error::Error.none { return propagated_error; } }
                    { let propagated_error = text(context, bytes, "; "); if propagated_error != squid_error::Error.none { return propagated_error; } }
                    { let propagated_error = render(context, bytes, args[1], depth + 1, budget, stable); if propagated_error != squid_error::Error.none { return propagated_error; } }
                    return text(context, bytes, "]");
                }
                if storage.value == squid_check_storage_types::bounded_index && args.len == 1 {
                    { let propagated_error = text(context, bytes, "0..<"); if propagated_error != squid_error::Error.none { return propagated_error; } }
                    return render(context, bytes, args[0], depth + 1, budget, stable);
                }
                if storage.value == squid_check_storage_types::packed && args.len == 1 {
                    { let propagated_error = text(context, bytes, "%["); if propagated_error != squid_error::Error.none { return propagated_error; } }
                    { let propagated_error = render(context, bytes, args[0], depth + 1, budget, stable); if propagated_error != squid_error::Error.none { return propagated_error; } }
                    return text(context, bytes, "]");
                }
                if storage.value == squid_check_storage_types::seq && args.len == 1 {
                    { let propagated_error = text(context, bytes, "~["); if propagated_error != squid_error::Error.none { return propagated_error; } }
                    { let propagated_error = render(context, bytes, args[0], depth + 1, budget, stable); if propagated_error != squid_error::Error.none { return propagated_error; } }
                    return text(context, bytes, "]");
                }
                if squid_check_storage_types::isMinArray(storage.value) && args.len == 2 {
                    { let propagated_error = text(context, bytes, "#["); if propagated_error != squid_error::Error.none { return propagated_error; } }
                    { let propagated_error = render(context, bytes, args[0], depth + 1, budget, stable); if propagated_error != squid_error::Error.none { return propagated_error; } }
                    { let propagated_error = text(context, bytes, "..; "); if propagated_error != squid_error::Error.none { return propagated_error; } }
                    { let propagated_error = render(context, bytes, args[1], depth + 1, budget, stable); if propagated_error != squid_error::Error.none { return propagated_error; } }
                    return text(context, bytes, "]");
                }
                if squid_check_storage_types::isFixedOrShaped(storage.value) && args.len == 2 {
                    // A rendered inference variable already starts with '?'.
                    let length = context.types.node(context.types.head(args[0], 0));
                    let prefix = if storage.value == squid_check_storage_types::shaped_array &&
                        length.tag != squid_check_types::Tag.variable {"#[?"} else {"#["};
                    { let propagated_error = text(context, bytes, prefix); if propagated_error != squid_error::Error.none { return propagated_error; } }
                    { let propagated_error = render(context, bytes, args[0], depth + 1, budget, stable); if propagated_error != squid_error::Error.none { return propagated_error; } }
                    { let propagated_error = text(context, bytes, "; "); if propagated_error != squid_error::Error.none { return propagated_error; } }
                    { let propagated_error = render(context, bytes, args[1], depth + 1, budget, stable); if propagated_error != squid_error::Error.none { return propagated_error; } }
                    return text(context, bytes, "]");
                }
            }
            var name: u32 = 0;
            for nominal in context.nominals { if nominal.identity.unit == node.a && nominal.identity.decl == node.b { name = nominal.name; break; } }
            if storage.present { { let propagated_error = text(context, bytes, squid_check_storage_types::name(storage.value)); if propagated_error != squid_error::Error.none { return propagated_error; } } }
            else if name == 0 { { let propagated_error = text(context, bytes, "Type"); if propagated_error != squid_error::Error.none { return propagated_error; } } }
            else { { let propagated_error = text(context, bytes, context.pool.get(name)); if propagated_error != squid_error::Error.none { return propagated_error; } } }
            if node.tag == squid_check_types::Tag.nominal {
                for index in 0..context.types.nominalArguments(node).len {
                    if budget == 0 { { let propagated_error = text(context, bytes, " ..."); if propagated_error != squid_error::Error.none { return propagated_error; } } break; }
                    let argument = context.types.nominalArguments(node)[index];
                    { let propagated_error = text(context, bytes, " "); if propagated_error != squid_error::Error.none { return propagated_error; } } { let propagated_error = render(context, bytes, argument, depth + 1, budget, stable); if propagated_error != squid_error::Error.none { return propagated_error; } }
                }
            }
        },
        projection => {
            if squid_check_types::isTupleFields(node.a, node.b) {
                let arguments = context.types.nominalArguments(node);
                if arguments.len != 3 { return squid_error::Error.invalid_artifact; }
                let err = text(context, bytes, "TupleFields ");
                if err != squid_error::Error.none { return err; }
                let err = render(context, bytes, arguments[0], depth + 1, budget, stable);
                if err != squid_error::Error.none { return err; }
                let err = text(context, bytes, " (");
                if err != squid_error::Error.none { return err; }
                let err = render(context, bytes, arguments[1], depth + 1, budget, stable);
                if err != squid_error::Error.none { return err; }
                return text(context, bytes, ")");
            }
            var name: u32 = 0;
            for contract in context.contracts { if contract.identity.unit == node.a && contract.identity.decl == node.b { name = contract.name; break; } }
            { let propagated_error = text(context, bytes, context.pool.get(name)); if propagated_error != squid_error::Error.none { return propagated_error; } } { let propagated_error = text(context, bytes, "."); if propagated_error != squid_error::Error.none { return propagated_error; } }
            { let propagated_error = text(context, bytes, context.pool.get(context.types.projectionMember(node))); if propagated_error != squid_error::Error.none { return propagated_error; } }
            let source_visit_1_count=(context.types.nominalArguments(node)).len;for source_visit_1_index in 0..source_visit_1_count {let argument=(context.types.nominalArguments(node))[source_visit_1_index]; { let propagated_error = text(context, bytes, " "); if propagated_error != squid_error::Error.none { return propagated_error; } } { let propagated_error = render(context, bytes, argument, depth + 1, budget, stable); if propagated_error != squid_error::Error.none { return propagated_error; } } }
        },
        resolver => { { let propagated_error = text(context, bytes, "resolver"); if propagated_error != squid_error::Error.none { return propagated_error; } } }, provider => { { let propagated_error = text(context, bytes, "provider"); if propagated_error != squid_error::Error.none { return propagated_error; } } }, state_provider => { { let propagated_error = text(context, bytes, "state_provider"); if propagated_error != squid_error::Error.none { return propagated_error; } } },
    }
    return squid_error::Error.none;
}
