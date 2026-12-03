use super::helpers::*;

fn check_array_aliases(record: bool) {
    for opaque in [false, true] {
        let parameter = if record { " a" } else { "" };
        let qualifier = if opaque { " is opaque" } else { "" };
        let payload = if record { "{value: a}" } else { "Array U32" };
        let constructor = if opaque { "$Token " } else { "" };
        let value = if record { "{value}" } else { "value" };
        let (make, read) = if record {
            ("own a -> Token a", "own (Token a) -> a")
        } else {
            ("own (Array U32) -> Token", "own Token -> Array U32")
        };
        let unwrapped = match (opaque, record) {
            (true, true) => "do:\n  let $Token value = wrapped\n  break value.value",
            (true, false) => "do:\n  let $Token value = wrapped\n  break value",
            (false, true) => "wrapped.value",
            (false, false) => "wrapped",
        };
        let captured = match (opaque, record) {
            (true, true) => "case saved of\n      $Token inner => inner.value",
            (true, false) => "case saved of\n      $Token inner => inner",
            (false, true) => "saved.value",
            (false, false) => "saved",
        };
        let header = format!(
            "type Token{parameter}{qualifier} = {payload}\nconst make: {make} = func (own value) => return {constructor}{value}\nconst read: {read} = func (own wrapped) => return {unwrapped}"
        );
        let functions = r####"
const capture = func value => return do:
  let saved = TOKEN_CONSTRUCTORTOKEN_VALUE
  break func () => return do:
    let arr = CAPTURE_VALUE
    if @u32.lt 0 (@array.length arr):
      break arr[0]
    break 0
io const run = func (value: U32) => return do:
  let original = #[value, 7]
  let alias = read (make original)
  if @u32.lt 0 (@array.length alias):
    alias[0] := 0
    break @u32.add alias[0] 2
  break 0
io const captured = func (value: U32) => return do:
  let original = #[value, 7]
  let saved = capture (@storage.copy original)
  original[0] := 0
  break @u32.add (saved ()) 2
"####
            .replace("TOKEN_CONSTRUCTOR", constructor)
            .replace("TOKEN_VALUE", value)
            .replace("CAPTURE_VALUE", captured);
        let mut guest = session_guest(&(header + &functions), &no_prelude());
        assert_eq!(word(&mut guest, "run", 40), 2);
        assert_eq!(word(&mut guest, "captured", 40), 42);
    }
}

#[test]
fn opaque_reference_wrappers_preserve_array_aliases() {
    check_array_aliases(false);
}

#[test]
fn opaque_generic_record_wrappers_preserve_array_aliases() {
    check_array_aliases(true);
}

#[test]
fn opaque_bindings_keep_refutable_pattern_control() {
    let mut guest = session_guest(
        r####"type Token is opaque = U32
type Pair is opaque = (U32, U32)
io const guarded = func (value: U32) => return do:
  let $Token 7 = $Token value else:
    break 99
  break 42
io const pair = func (value: U32) => return do:
  let $Pair (left, right) = $Pair (value, 2)
  break @u32.add left right
"####,
        &no_prelude(),
    );
    assert_eq!(word(&mut guest, "guarded", 7), 42);
    assert_eq!(word(&mut guest, "guarded", 8), 99);
    assert_eq!(word(&mut guest, "guarded", u32::MAX), 99);
    assert_eq!(word(&mut guest, "pair", 40), 42);
}

fn check_round_trip(ty: &str, values: &[AbiValue]) {
    let mut reference = None;
    for opaque in [false, true] {
        let (qualifier, constructor, pattern) = if opaque {
            (" is opaque", "$Token ", "($Token value)")
        } else {
            ("", "", "value")
        };
        let source = format!(
            r#"
type Token{qualifier} = {ty}
const make: {ty} -> Token = func value => return {constructor}value
const read: Token -> {ty} = func {pattern} => return value
io const run = func (value: {ty}) => return read (make value)
"#
        );
        let built = project_build([("main.sq", source.as_str())], &no_prelude());
        let mut guest = guest(&built);
        for value in values {
            let actual = call(&mut guest, "run", value.clone());
            match (actual, value) {
                (F32(actual), F32(expected)) => assert_eq!(actual.to_bits(), expected.to_bits()),
                (actual, expected) => assert_eq!(&actual, expected),
            }
        }
        let machine = machine_ops(&guest, built.wasm());
        if let Some(reference) = &reference {
            assert_eq!(&machine, reference);
        }
        reference = Some(machine);
    }
}

#[test]
fn opaque_u32_round_trips_preserve_exported_operations() {
    check_round_trip("U32", &[U32(0), U32(42), U32(u32::MAX)]);
}

#[test]
fn opaque_f32_round_trips_preserve_machine_operations_and_nan_payloads() {
    let values = [
        0,
        0x80000000,
        0x7f800000,
        0xff800000,
        0x7fc00000,
        0x7fc00001,
        0xffc12345,
        42.5_f32.to_bits(),
    ]
    .map(|bits| {
        let value = f32::from_bits(bits);
        assert_eq!(value.to_bits(), bits, "host bit control");
        F32(value)
    });
    check_round_trip("F32", &values);
}
