namespace squid_backend_opaque_storage;
namespace types = squid_check_types;
namespace opt = squid_support;
import parse.ast;
import check.types;
import check.frozen_types;
import check.storage_types;
import support.option;

enum Kind { unknown, unit, boolean, unsigned32, floating32, reference, parameter }
struct Storage { kind: Kind = Kind.unknown, parameter: u32 = 0, selector: u32 = 0, parts: u32 = 0, given: u32 = 0, carried: u32 = 0 }
// What a value of the type can hold, for the modules that cannot see its
// representation: `parts` from the declaration itself, and as bit masks over
// the declaration's variables, `given` for those held outright and `carried`
// for those held anywhere, such as in an array. No bit at all means that the
// question was not answered.
const part_known: u32 = 1;
const part_owner: u32 = 2;
const part_borrower: u32 = 4;
const part_writable: u32 = 8;
const part_unknown: u32 = 16;
struct Parts { bits: u32 = 0, given: u32 = 0, carried: u32 = 0 }
fn kindCode(kind: Kind) -> u8 {
    for value, index in [Kind.unknown, Kind.unit, Kind.boolean, Kind.unsigned32, Kind.floating32, Kind.reference, Kind.parameter] { if value == kind { return index as u8; } } abort("invalid opaque storage kind");
}
struct Authority { graph: squid_check_frozen_types::Graph, parameters: types::List, storage: Storage, is_opaque: bool }
struct AuthorityEntry { identity: types::NominalIdentity, authority: Authority }
struct Resolver { entries: const AuthorityEntry[:] }
fn lookup(resolver: Resolver,identity: types::NominalIdentity) -> const Authority? {
    for &entry in resolver.entries { if entry.identity == identity { return entry.authority; } } return null;
}
// Frames retain source ranges while the source stays a recursion argument.
struct Frame { parameters: types::List=types::List{..},arguments: types::List=types::List{..},parent:u32=0 }
fn infer<N, C>(source: squid_check_frozen_types::Source, nominals: const N[:], constructors: const C[:], nominal_index: u32, remaining: i64&) -> Storage {
    let nominal = nominals[nominal_index]; let constructor_ids = source.list(nominal.constructors);
    if !nominal.is_opaque || constructor_ids.len != 1 { return Storage {..}; }
    return inferPayload(source, nominals, constructors, constructors[constructor_ids[0]].payload, nominal.parameters, remaining);
}
fn parts<N, C>(source: squid_check_frozen_types::Source, nominals: const N[:], constructors: const C[:], nominal_index: u32, remaining: i64&) -> Parts {
    var active: u32[>..<] = [];
    var result = nominalParts(source, nominals, constructors, nominal_index, active, 0, remaining);
    result.bits |= part_known;
    return result;
}
fn unreadable() -> Parts { return Parts { bits: part_unknown, ..}; }
fn join(left: Parts&, right: Parts) { left.bits |= right.bits; left.given |= right.given; left.carried |= right.carried; }
fn recurs<N>(nominal: N, index: u32, active: const u32[:]) -> bool {
    if nominal.storage.parts != 0 { return false; }
    for outer in active { if outer == index { return true; } }
    return false;
}
// An occurrence of a type in its own declaration holds nothing more at the
// same arguments. At others, take it to hold every argument outright.
fn recursion<N>(source: squid_check_frozen_types::Source, nominal: N, arguments: const types::Id[:]) -> Parts {
    let parameters = source.list(nominal.parameters);
    var same = parameters.len == arguments.len;
    for parameter, index in parameters { same = same && source.head(parameter, 0) == source.head(arguments[index], 0); }
    if same { return Parts {..}; }
    var every: u32 = 0;
    for _, index in source.list(nominal.variables) { if index < 32 { every |= (1 as u32) << (index as! u32); } }
    return Parts { given: every, carried: every, ..};
}
recursive fn nominalParts<N, C>(source: squid_check_frozen_types::Source, nominals: const N[:], constructors: const C[:], index: u32, active: u32[>..<]&, depth: i64, remaining: i64&) -> Parts {
    let nominal = nominals[index];
    if nominal.storage.parts != 0 { return Parts { bits: nominal.storage.parts & ~part_known, given: nominal.storage.given, carried: nominal.storage.carried }; }
    if nominal.alias != 0 || (nominal.is_opaque && nominal.constructors.len == 0) { return unreadable(); }
    active.push(index);
    var result = Parts {..};
    for constructor in source.list(nominal.constructors) {
        let payload = constructors[constructor].payload;
        if payload != 0 { join(result, typeParts(source, nominals, constructors, payload, nominal.variables, active, depth + 1, remaining)); }
    }
    active.resize(active.len - 1);
    return result;
}
recursive fn typeParts<N, C>(source: squid_check_frozen_types::Source, nominals: const N[:], constructors: const C[:], original: types::Id, variables: types::List, active: u32[>..<]&, depth: i64, remaining: i64&) -> Parts {
    if depth >= 64 || remaining <= 0 { return unreadable(); } remaining--;
    let ty = source.head(original, 0); let node = source.node(ty);
    if node.tag == types::Tag.unit || node.tag == types::Tag.boolean || types::isNumeric(node.tag) || node.tag == types::Tag.never || node.tag == types::Tag.rigid || node.tag == types::Tag.bound { return Parts {..}; }
    if node.tag == types::Tag.variable {
        for variable, index in source.list(variables) {
            if source.head(variable, 0) != ty { continue; }
            if index >= 32 { return unreadable(); }
            let bit = (1 as u32) << (index as! u32);
            return Parts { given: bit, carried: bit, ..};
        }
        return Parts {..};
    }
    if node.tag == types::Tag.function { return Parts { bits: part_borrower, ..}; }
    if node.tag == types::Tag.usage { return typeParts(source, nominals, constructors, node.a, variables, active, depth + 1, remaining); }
    if node.tag == types::Tag.array { return stored(typeParts(source, nominals, constructors, node.a, variables, active, depth + 1, remaining)); }
    if node.tag == types::Tag.product {
        var result = Parts {..};
        for item in source.list(types::List { start: node.a, len: node.b , ..}) { join(result, typeParts(source, nominals, constructors, item, variables, active, depth + 1, remaining)); }
        return result;
    }
    if node.tag == types::Tag.record {
        var result = Parts {..};
        for index in 0..node.b { join(result, typeParts(source, nominals, constructors, source.recordField(node, index).ty, variables, active, depth + 1, remaining)); }
        return result;
    }
    if node.tag != types::Tag.nominal { return unreadable(); }
    if squid_check_storage_types::isLengthLiteral(node.a, node.b) || squid_check_storage_types::isLenOp(node.a, node.b) || squid_check_storage_types::isDomainWord(node.a, node.b) ||
       (node.a == 0xffffffff && (node.b == squid_check_storage_types::int_domain || node.b == squid_check_storage_types::str_domain || node.b == squid_check_storage_types::domain_seg)) { return Parts {..}; }
    let arguments = source.nominalArguments(node);
    let storage = squid_check_storage_types::identity(node.a, node.b);
    if storage.present {
        let kind = storage.value;
        if kind == squid_check_storage_types::shared || kind == squid_check_storage_types::bounded_index { return Parts {..}; }
        var held = Parts {..};
        for argument in arguments { join(held, typeParts(source, nominals, constructors, argument, variables, active, depth + 1, remaining)); }
        if squid_check_storage_types::isFixedOrShaped(kind) || kind == squid_check_storage_types::min_length_array || kind == squid_check_storage_types::packed || kind == squid_check_storage_types::seq { return stored(held); }
        return Parts { bits: part_borrower | (held.bits & part_unknown), carried: held.carried, ..};
    }
    if node.a == 0xffffffff { return unreadable(); }
    for nominal, index in nominals {
        if nominal.identity.unit != node.a || nominal.identity.decl != node.b { continue; }
        let inner = if recurs(nominal, index as u32, active) { recursion(source, nominal, arguments) } else { nominalParts(source, nominals, constructors, index as u32, active, depth, remaining) };
        var result = Parts { bits: inner.bits, ..};
        for variable, at in source.list(nominal.variables) {
            if at >= 32 { result.bits |= part_unknown; break; }
            let bit = (1 as u32) << (at as! u32);
            if inner.carried & bit == 0 { continue; }
            var actual: types::Id = 0;
            for parameter, position in source.list(nominal.parameters) {
                if position >= arguments.len { break; }
                var ordinal: u32 = 0;
                let found = select(source, parameter, arguments[position], Target { value: source.head(variable, 0), ..}, ordinal, depth + 1, remaining);
                if found.present { actual = found.value.actual; break; }
            }
            if actual == 0 { result.bits |= part_unknown; continue; }
            var held = typeParts(source, nominals, constructors, actual, variables, active, depth + 1, remaining);
            if inner.given & bit == 0 { held = Parts { bits: held.bits & ~(part_owner | part_writable), carried: held.carried, ..}; }
            join(result, held);
        }
        return result;
    }
    return unreadable();
}
// The parts of an array of what has the parts `held`.
fn stored(held: Parts) -> Parts { return Parts { bits: held.bits | part_owner | part_writable, carried: held.carried, ..}; }
// Whether two records agree on the lowering. `authoritative` does not infer
// the parts, so a caller that compares with it leaves them out.
fn sameKind(left: Storage, right: Storage) -> bool { return left.kind == right.kind && left.parameter == right.parameter && left.selector == right.selector; }
fn inferPayload<N, C>(source: squid_check_frozen_types::Source, nominals: const N[:], constructors: const C[:], payload: types::Id, parameters: types::List, remaining: i64&) -> Storage {
    var frames: Frame[256] = [Frame {..};256]; frames[0] = Frame { parameters: parameters, ..};
    return expression(source, nominals, constructors, payload, frames,0, 0, remaining, false, 0, Resolver { entries:default<const AuthorityEntry[:]>() , ..});
}
fn inferPayloadAuthoritative<N, C>(source: squid_check_frozen_types::Source, nominals: const N[:], constructors: const C[:], payload: types::Id, parameters: types::List, local_unit: u32, resolver: Resolver, remaining: i64&) -> Storage {
    var frames: Frame[256] = [Frame {..};256]; frames[0] = Frame { parameters: parameters, ..};
    return authoritativeExpression(source, nominals, constructors, payload, frames,0, local_unit, resolver, 0, remaining);
}
recursive fn authoritativeExpression<N, C>(source: squid_check_frozen_types::Source, nominals: const N[:], constructors: const C[:], original: types::Id, frames:Frame[256]&,current:u32, local_unit: u32, resolver: Resolver, depth: i64, remaining: i64&) -> Storage {
    expression(source, nominals, constructors, original, frames,current, depth, remaining, true, local_unit, resolver)
}
recursive fn expression<N, C>(source: squid_check_frozen_types::Source, nominals: const N[:], constructors: const C[:], original: types::Id, frames:Frame[256]&,current:u32, depth: i64, remaining: i64&, authoritative: bool, local_unit: u32, resolver: Resolver) -> Storage {
    if depth >= 256 || remaining == 0 { return Storage {..}; } remaining--;
    let ty = source.head(original, 0); let node = source.node(ty);
    if node.tag == types::Tag.unit { return Storage { kind: Kind.unit , ..}; }
    if node.tag == types::Tag.boolean { return Storage { kind: Kind.boolean , ..}; }
    if node.tag == types::Tag.unsigned32 || node.tag == types::Tag.never || node.tag == types::Tag.type_constructor { return Storage { kind: Kind.unsigned32 , ..}; }
    if node.tag == types::Tag.floating32 { return Storage { kind: Kind.floating32 , ..}; }
    if node.tag == types::Tag.variable {
        for parameter, index in source.list(frames[current].parameters) {
            if remaining == 0 { return Storage {..}; } remaining--;
            var selector: u32 = 0; var actual: types::Id = 0;
            if frames[current].parent != 0 { if index >= frames[current].arguments.len { return Storage {..}; } actual = source.list(frames[current].arguments)[index]; }
            let selected = select(source, parameter, actual, Target { by_ordinal: false, value: ty , ..}, selector, depth + 1, remaining);
            if !selected.present { continue; }
            if frames[current].parent != 0 { return expression(source, nominals, constructors, selected.value.actual, frames,frames[current].parent - 1, depth + 1, remaining, authoritative, local_unit, resolver); }
            return Storage { kind: Kind.parameter, parameter: index as u32, selector: selected.value.selector , ..};
        }
        return Storage {..};
    }
    if node.tag == types::Tag.nominal {
        let arguments = source.nominalArguments(node);
        if authoritative && node.a != local_unit {
            let authority .= lookup(resolver, types::NominalIdentity { unit: node.a, decl: node.b , ..}); if authority == null { return Storage {..}; }
            if !authority.is_opaque { return Storage { kind: Kind.reference , ..}; }
            let storage = authority.storage; if storage.kind == Kind.unknown { return Storage {..}; } if storage.kind != Kind.parameter { return storage; }
            let declared = authority.graph.extra[authority.parameters.start..authority.parameters.start+authority.parameters.len];
            if storage.parameter >= declared.len || storage.parameter >= arguments.len { return Storage {..}; }
            var ordinal: u32 = 0;
            let argument = selectAcross(authority.graph, declared[storage.parameter], source, arguments[storage.parameter], storage.selector, ordinal, depth + 1, remaining);
            if !argument.present { return Storage {..}; }
            return expression(source, nominals, constructors, argument.value, frames,current, depth + 1, remaining, true, local_unit, resolver);
        }
        for nominal in nominals {
            if remaining == 0 { return Storage {..}; } remaining--;
            if nominal.identity.unit != node.a || nominal.identity.decl != node.b { continue; }
            if !nominal.is_opaque { return Storage { kind: Kind.reference , ..}; }
            if !authoritative && nominal.storage.kind != Kind.unknown {
                if nominal.storage.kind != Kind.parameter { return nominal.storage; }
                if nominal.storage.parameter >= arguments.len { return Storage {..}; }
                var ordinal: u32 = 0;
                let argument = selectOrdinal(source, source.list(nominal.parameters)[nominal.storage.parameter], arguments[nominal.storage.parameter], nominal.storage.selector, ordinal, depth + 1, remaining);
                if !argument.present { return Storage {..}; }
                return expression(source, nominals, constructors, argument.value, frames,current, depth + 1, remaining, false, local_unit, resolver);
            }
            let ids = source.list(types::List { start: nominal.constructors.start, len: nominal.constructors.len , ..});
            if ids.len != 1 { return Storage {..}; }
            if current + 1 >= 256 { return Storage {..}; } let frame = current + 1; frames[frame] = Frame { parameters: types::List { start: nominal.parameters.start,len: nominal.parameters.len , ..},arguments: types::List{start:node.c+1,len:arguments.len as u32},parent: current + 1 , ..};
            return expression(source, nominals, constructors, constructors[ids[0]].payload, frames,frame, depth + 1, remaining, authoritative, local_unit, resolver);
        }
        return Storage {..};
    }
    if node.tag == types::Tag.array || node.tag == types::Tag.record || node.tag == types::Tag.product || node.tag == types::Tag.function || node.tag == types::Tag.provider || node.tag == types::Tag.state_provider { return Storage { kind: Kind.reference , ..}; }
    if node.tag == types::Tag.usage {
        if node.b == squid_parse_ast::usagekind_unique || node.b == squid_parse_ast::usagekind_shared { return Storage { kind: Kind.reference , ..}; }
        return expression(source, nominals, constructors, node.a, frames,current, depth + 1, remaining, authoritative, local_unit, resolver);
    }
    return Storage {..};
}
struct Selected { selector: u32, actual: types::Id }
struct Target { by_ordinal: bool = false, value: u32 }
recursive fn select(source: squid_check_frozen_types::Source, parameter: types::Id, actual: types::Id, target: Target, ordinal: u32&, depth: i64, remaining: i64&) -> opt::Option<Selected> {
    if depth >= 256 || remaining == 0 { return opt::none<Selected>(); } remaining--;
    let node = source.node(source.head(parameter, 0));
    if node.tag == types::Tag.variable {
        let selected = ordinal; ordinal++; var matches = selected == target.value; if !target.by_ordinal { matches = source.head(parameter, 0) == target.value; }
        if matches { return opt::some(Selected { selector: selected, actual: actual , ..}); } return opt::none<Selected>();
    }
    let argument = source.node(source.head(actual, 0));
    if node.tag == types::Tag.product {
        let children = source.list(types::List { start: node.a, len: node.b , ..});
        for child, index in children {
            var supplied: u32 = 0;
            if actual != 0 { if argument.tag != types::Tag.product || argument.b != node.b { return opt::none<Selected>(); } supplied = source.list(types::List { start: argument.a, len: argument.b , ..})[index]; }
            let found = select(source, child, supplied, target, ordinal, depth + 1, remaining); if found.present { return found; }
        }
    } else if node.tag == types::Tag.record {
        for index in 0..node.b {
            let field = source.recordField(node, index); var supplied: u32 = 0;
            if actual != 0 {
                if argument.tag != types::Tag.record { return opt::none<Selected>(); }
                for slot in 0..argument.b { if remaining == 0 { return opt::none<Selected>(); } remaining--; let candidate = source.recordField(argument, slot); if candidate.name == field.name { supplied = candidate.ty; break; } }
                if supplied == 0 { return opt::none<Selected>(); }
            }
            let found = select(source, field.ty, supplied, target, ordinal, depth + 1, remaining); if found.present { return found; }
        }
    }
    return opt::none<Selected>();
}
recursive fn selectAcross(parameter_source: const squid_check_frozen_types::Graph&, parameter: types::Id, actual_source: squid_check_frozen_types::Source, actual: types::Id, target: u32, ordinal: u32&, depth: i64, remaining: i64&) -> opt::Option<types::Id> {
    if depth >= 256 || remaining == 0 { return opt::none<types::Id>(); } remaining--;
    let node = parameter_source.nodes[parameter];
    if node.tag == types::Tag.variable { let selected = ordinal; ordinal++; if selected == target { return opt::some(actual); } return opt::none<types::Id>(); }
    let argument = actual_source.node(actual_source.head(actual, 0));
    if node.tag == types::Tag.product {
        let children = parameter_source.extra[node.a..node.a+node.b];
        if actual != 0 && (argument.tag != types::Tag.product || argument.b != node.b) { return opt::none<types::Id>(); }
        for child, index in children {
            var supplied: u32 = 0; if actual != 0 { supplied = actual_source.list(types::List { start: argument.a, len: argument.b , ..})[index]; }
            let found = selectAcross(parameter_source, child, actual_source, supplied, target, ordinal, depth + 1, remaining); if found.present { return found; }
        }
    } else if node.tag == types::Tag.record {
        if actual != 0 && argument.tag != types::Tag.record { return opt::none<types::Id>(); }
        for index in 0..node.b {
            let field = types::Field{parameter_source.extra[node.a+index*2],parameter_source.extra[node.a+index*2+1],..}; var supplied: u32 = 0;
            if actual != 0 {
                for slot in 0..argument.b { if remaining == 0 { return opt::none<types::Id>(); } remaining--; let candidate = actual_source.recordField(argument, slot); if candidate.name == field.name { supplied = candidate.ty; break; } }
                if supplied == 0 { return opt::none<types::Id>(); }
            }
            let found = selectAcross(parameter_source, field.ty, actual_source, supplied, target, ordinal, depth + 1, remaining); if found.present { return found; }
        }
    }
    return opt::none<types::Id>();
}
fn selectOrdinal(source: squid_check_frozen_types::Source, parameter: types::Id, actual: types::Id, target: u32, ordinal: u32&, depth: i64, remaining: i64&) -> opt::Option<types::Id> {
    let selected = select(source, parameter, actual, Target { by_ordinal: true, value: target , ..}, ordinal, depth, remaining);
    if !selected.present { return opt::none<types::Id>(); } return opt::some(selected.value.actual);
}
