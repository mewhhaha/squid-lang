use super::helpers::{Trace, as_f32, as_u32, assert_f32, build, no_prelude, run};
use squid_cli::test_harness::{
    AbiValue::{F32, U32},
    GuestInstance,
};
use wtime_runtime::ExternalKind;

#[test]
fn opaque_scalar_storage_erases_constructors_and_preserves_bits() {
    // The synchronous ABI covers the same values as the JSPI duplicate.
    let mut guest = run(r#"
type Count is opaque = U32
type Floating is opaque = F32
type Box a is opaque = a
const make_count: U32 -> Count = func value => return $Count value
const read_count: Count -> U32 = func ($Count value) => return value
const make_floating: F32 -> Floating = func value => return $Floating value
const read_floating: Floating -> F32 = func ($Floating value) => return value
const box = $Box
const unbox = func ($Box value) => return value
const captured = func () => return do:
  let constructor = $Floating
  break func value => return read_floating (constructor value)
io const unsigned = func (value: U32) => return read_count (make_count value)
io const floating = func (value: F32) => return read_floating (make_floating value)
io const generic_unsigned = func (value: U32) => return unbox (box value)
io const generic_floating = func (value: F32) => return unbox (box value)
io const captured_floating = func (value: F32) => return (captured ()) value
io const folded = read_floating ($Floating 42.5)
"#);
    assert_eq!(guest.read_constant("folded").unwrap(), F32(42.5));
    for _ in 0..50 {
        for value in [0, 7, 42, 0x80000000, u32::MAX] {
            for name in ["unsigned", "generic_unsigned"] {
                assert_eq!(guest.call(name, U32(value)).unwrap(), U32(value));
            }
        }
        for value in [0.0, -0.0, 2.5, 42.5, f32::INFINITY, f32::NAN] {
            for name in ["floating", "generic_floating", "captured_floating"] {
                assert_f32(as_f32(guest.call(name, F32(value)).unwrap()), value);
            }
        }
    }
}

#[test]
fn opaque_reference_storage_preserves_aliases_and_projections() {
    let mut guest = run(r#"
type Box a is opaque = { value: a }
type Wrapped a is opaque = Array a
const make = func value => return $Box { value: value }
const read = func ($Box value) => return value.value
const field = func value => return value.value
const wrap = func (own value) => return $Wrapped value
const unwrap = func ($Wrapped value) => return @storage.copy value
io const answer = func (value: U32) => return @u32.add (read (make value)) (field (make 2))
io const shared = func (value: U32) => return do:
  let original = #[value, 2]
  let copied = unwrap (wrap (@storage.copy original))
  break @u32.add (@array.get original 0) (copied.at 1)
"#);
    for _ in 0..1000 {
        assert_eq!(guest.call("answer", U32(40)).unwrap(), U32(42));
        assert_eq!(guest.call("shared", U32(40)).unwrap(), U32(42));
    }
}

#[test]
fn opaque_callback_captures_preserve_effects_and_scalar_wrapping_adds_no_memory() {
    let result = build(
        r#"
type Token is opaque = U32
const make: U32 -> Token = func value => return $Token value
const read: Token -> U32 = func ($Token value) => return value
private io const run = func (value: U32) => return read (make value)
"#,
        &no_prelude(),
    );
    let mut guest = GuestInstance::new(result.wasm()).unwrap();
    assert_eq!(guest.call("run", U32(42)).unwrap(), U32(42));
    assert!(
        guest
            .guest
            .module()
            .exports()
            .iter()
            .all(|(_, kind, _)| *kind != ExternalKind::Memory)
    );

    let mut guest = run(r#"
type Callback a is opaque = a
const wrap = $Callback
const unwrap = func ($Callback value) => return value
io const run = func (host: U32 -> U32 ! {Foreign}) => return do:
  let saved = wrap (func value => return host value)
  use result <- (unwrap saved) 41
  break @u32.add result 1
"#);
    let seen = Trace::default();
    let trace = seen.clone();
    let result = guest.call_with_callback("run", move |value| {
        let value = as_u32(value);
        trace.push(value);
        Ok(U32(value))
    });
    assert_eq!(result.unwrap(), U32(42));
    assert_eq!(seen.take(), [41]);
}

#[test]
fn opaque_structured_parameters_and_staged_words_preserve_f32() {
    let mut guest = run(r#"
type First [left, right] is opaque = left
type Second {left, right} is opaque = right
const first: F32 -> First [F32,U32] = $First
const read_first = func ($First value) => return value
const second: F32 -> Second {left:U32,right:F32} = $Second
const read_second = func ($Second value) => return value
type Float is opaque = F32
const floats = #[$Float 40.0, $Float 2.5]
const read = func ($Float value) => return value
io const tuple = func (value: F32) => return read_first (first value)
io const record = func (value: F32) => return read_second (second value)
io const folded = @f32.add (read (@array.get floats 0)) (read (@array.get floats 1))
"#);
    assert_eq!(guest.call("tuple", F32(42.5)).unwrap(), F32(42.5));
    assert_f32(as_f32(guest.call("record", F32(-0.0)).unwrap()), -0.0);
    assert_eq!(guest.read_constant("folded").unwrap(), F32(42.5));
}
