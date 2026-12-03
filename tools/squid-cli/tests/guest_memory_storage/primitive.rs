use super::helpers::run;
use squid_cli::test_harness::AbiValue::{Bool, F32, U32};

#[test]
fn scalar_wrappers_support_partial_and_higher_order_calls() {
    let mut guest = run(r#"
const add = func left => return func right => return @u32.add left right
const plus_one = add 1
const apply = func callable => return func value => return callable value
io const run = func (value: U32) : U32 => return add (apply plus_one value) 1
io const convert = func (value: U32) : F32 => return do:
  let conversion = func (input: U32) : F32 => return @u32.to_f32 input
  break conversion value
"#);
    assert_eq!(guest.call("run", U32(40)).unwrap(), U32(42));
    assert_eq!(guest.call("run", U32(u32::MAX)).unwrap(), U32(1));
    for value in [0, 1, 16777217, u32::MAX] {
        assert_eq!(
            guest.call("convert", U32(value)).unwrap(),
            F32(value as f32)
        );
    }
}

#[test]
fn runtime_panic_is_lazy() {
    let mut guest = run(r#"
const unused = @panic "unused trap"
io const run = func (flag: Bool) : U32 => return if flag then 42 else @panic "runtime trap"
"#);
    assert_eq!(guest.call("run", Bool(true)).unwrap(), U32(42));
    guest.call_expect_trap("run", Bool(false));
    assert_eq!(guest.call("run", Bool(true)).unwrap(), U32(42));
}
