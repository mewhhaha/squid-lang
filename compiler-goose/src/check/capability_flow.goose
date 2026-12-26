// Declaration ownership marks, direct operator-forwarder tags, and inline hints.
// direct_op: 0 = ordinary, 1 = @type.call forwarder, 2 = @pipe forwarder, 3 = @pipe flipped forwarder, 4 = @array.generate forwarder, 5 = @array.fill forwarder.
// inline_hint: 0 = default, 1 = @[inline], 2 = @[cold].
namespace squid_check_capability_flow;
import check.types;
let direct_generate: u8 = 4;
let direct_fill: u8 = 5;
// if a.op(b) then a else b, with the primitive resolved at use.
let select_lt: u8 = 6;
let select_gt: u8 = 7;
// Array collection keeps ownership only through one append per item and a forwarding driver.
let collect_once: u8 = 8;
let collect_result: u8 = 9;
let forwards_step: u8 = 10;
let direct_copy: u8 = 11;
let direct_read: u8 = 12;
let direct_append: u8 = 13;
let copied_result: u8 = 14;
let direct_empty: u8 = 15;
let copied_read: u8 = 16;
struct Parameters {
    own: u32 = 0,
    copied_inputs: u32 = 0,
    own_count: u8 = 0,
    owned_results: bool = false,
    direct_op: u8 = 0,
    scalar_op: squid_check_types::Operator = squid_check_types::Operator.none,
    inline_hint: u8 = 0,
    stores_once: u32 = 0,
    unstored_inputs: u32 = 0,
    non_escaping_inputs: u32 = 0,
    non_escaping_arity: u8 = 0,
    tag_guard_ctor: u32 = 0xffffffff,
    tag_guard_truth: bool = false,
    const_u64_valid: bool = false,
    const_u64_value: u64 = 0,
    const_arr_len: u32 = 0xffffffff
}
fn withOwnership(self_: Parameters, previous: Parameters) -> Parameters { return previous; }
