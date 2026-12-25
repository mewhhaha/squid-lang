// Shared public diagnostic vocabulary and exact message text.
namespace squid_check_diagnostic_code;
import support.error;
import support.structural_adapters;

import support.structural;
enum Code { missing_associated, type_mismatch, unsupported, no_entry, entry_type, complexity, storage_unsupported, kernel_type, own_argument, aliased_update, result_not_owned, lent_result_value, own_function_value, kept_value }
fn message(self_: Code, detail: const u8[:]) -> const u8[:] {
    match self_ {
        storage_unsupported => { if detail.len != 0 { return detail; } return "This program exceeds the current scoped-storage profile"; },
        missing_associated => { return "Neither operand has a compatible associated implementation"; },
        type_mismatch => { if detail.len != 0 { return detail; } return "The expression has a different type from the required type"; },
        unsupported => { return "This typed core form is not supported by constant evaluation or native Wasm lowering"; },
        no_entry => { return "A build requires at least one io, #kernel, or #process declaration"; },
        entry_type => { if detail.len != 0 { return detail; } return "An io entry declaration requires one supported guest parameter and result, or a scalar constant"; },
        complexity => { return "Typed-core lowering exceeds the native compiler limit"; },
        kernel_type => { if detail.len != 0 { return detail; } return "A #kernel or #process wire type does not satisfy FlatNumeric, PersistentSafe, or stride requirements"; },
        own_argument => { return "This operation needs an owner. Mark the input `own` or pass a copy of the borrowed value"; },
        result_not_owned => { if detail.len != 0 { return detail; } return "This callback returns a borrowed array. Copy the shared part or take the input with `own`"; },
        lent_result_value => { return "This function may return a borrowed array. Call it directly or pass a callback that copies its result"; },
        own_function_value => { return "A function that takes over a parameter must be given all its arguments in one call; given only some, it would hold that value for any number of calls"; },
        kept_value => { return "A handler can keep this value, or give it as the answer of an operation again, while something else still holds it. Give the operation a copy with `@copy`"; },
        aliased_update => { if detail.len != 0 { return detail; } return "This update writes through a borrowed value. Copy it before writing"; },
    }
}

fn codeCode(value: Code) -> u32 {
    match value {
        missing_associated => { return 0; },
        type_mismatch => { return 1; },
        unsupported => { return 2; },
        no_entry => { return 3; },
        entry_type => { return 4; },
        complexity => { return 5; },
        storage_unsupported => { return 6; },
        kernel_type => { return 7; },
        own_argument => { return 8; },
        aliased_update => { return 9; },
        result_not_owned => { return 10; },
        lent_result_value => { return 11; },
        own_function_value => { return 12; },
        kept_value => { return 13; },
    }
}

fn squid_structural::equal(left: squid_check_diagnostic_code::Code, right: squid_check_diagnostic_code::Code) -> bool { return left == right; }
fn squid_check_diagnostic_code::squidStructuralHash<S>(value: squid_check_diagnostic_code::Code,sink: S&) { squid_structural::hash(sink, squid_check_diagnostic_code::codeCode(value) as! u8); }
