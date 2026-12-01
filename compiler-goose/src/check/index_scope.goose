namespace squid_check_check;
import .check;
import check.storage_types;
import check.types;
import parse.ast;
import support.error;
import support.option;

fn indexScopeDiagnostic(self_: Engine&, source: u32, text: const u8[:]) -> u32, squid_error::Error {
    let err = self_.diagnostic(Code.type_mismatch, source);
    if err != squid_error::Error.none { return 0, err; }
    self_.diagnostics[self_.diagnostics.len-1].detail = squid_support::some<const u8[:]>(ownDiagnosticText(text));
    return self_.types.fresh();
}

// The synthetic length type is scoped to the callback. In particular it must
// not unify with the type of an outer parameter, which could be reused by a
// recursive invocation of the very same scope with a different extent.
recursive fn checkIndexScope(self_: Engine&, source: u32, collection_type: u32, callback: u32) -> u32, squid_error::Error {
    let array_ty = squid_check_storage_types::unwrapShared(self_.types, self_.types.head(collection_type, 0));
    let input = squid_check_storage_types::info(self_.types, array_ty);
    let is_view = input.present && squid_check_storage_types::isView(input.value.kind);
    let element = squid_check_storage_types::readableElement(self_.types, array_ty);
    if !element.present {
        return indexScopeDiagnostic(self_, source, "@storage.with_indices requires an array or view");
    }
    var lambda = callback;
    while self_.tree.node(lambda).tag == squid_parse_ast::tag_group { lambda = self_.tree.node(lambda).a; }
    let syntax = self_.tree.node(lambda);
    if syntax.tag != squid_parse_ast::tag_lambda {
        return indexScopeDiagnostic(self_, callback, "Write an inline function to use this index domain");
    }
    let takes = self_.tree.parameter(syntax.a).own;
    if takes && self_.types.node(self_.types.head(collection_type,0)).tag != squid_check_types::Tag.array {
        return indexScopeDiagnostic(self_, callback, "An owning index scope needs an owned dynamic array");
    }

    let outside = self_.bindings.len;
    let length, err = squid_check_storage_types::makeScopedLength(self_.types, self_.unit, source);
    if err != squid_error::Error.none { return 0, err; }
    let kind = if is_view {squid_check_storage_types::sized_view} else {squid_check_storage_types::sized_array};
    var sized, err = squid_check_storage_types::makeSized(self_.types, kind, length, element.value);
    if err != squid_error::Error.none { return 0, err; }
    if takes {
        let own, err = self_.types.usage(sized, squid_parse_ast::usagekind_own, 0);
        if err != squid_error::Error.none { return 0, err; }
        sized = own;
    }
    let result, err = self_.types.fresh();
    if err != squid_error::Error.none { return 0, err; }
    let expected, err = self_.types.function(sized, result);
    if err != squid_error::Error.none { return 0, err; }

    let actual, err = self_.contextualLambda(callback, expected);
    if err != squid_error::Error.none { return 0, err; }
    let err = self_.constrain(actual, expected, callback);
    if err != squid_error::Error.none { return 0, err; }
    let resolved, err = self_.types.resolve(result, 0);
    if err != squid_error::Error.none { return 0, err; }
    var output = resolved;
    if squid_check_storage_types::scopedLengthOccurs(self_.types, resolved, self_.unit, source) {
        let owned = squid_check_storage_types::info(self_.types, resolved);
        let output_length = squid_check_storage_types::lengthOf(self_.types, resolved);
        if !takes || !owned.present || owned.value.kind != squid_check_storage_types::sized_array ||
            !output_length.present || output_length.value != length ||
            squid_check_storage_types::scopedLengthOccurs(self_.types, owned.value.element, self_.unit, source) {
            return indexScopeDiagnostic(self_, callback, "An index or array tied to this domain cannot leave its callback");
        }
        let dynamic, err = self_.types.array(owned.value.element);
        if err != squid_error::Error.none { return 0, err; }
        output = dynamic;
    }
    for binding in self_.bindings[..outside] {
        let outer, err = self_.types.resolve(binding.ty, 0);
        if err != squid_error::Error.none { return 0, err; }
        if squid_check_storage_types::scopedLengthOccurs(self_.types, outer, self_.unit, source) {
            return indexScopeDiagnostic(self_, callback, "This index domain cannot constrain a binding outside its callback");
        }
    }
    return output, squid_error::Error.none;
}
