use super::helpers::{assert_call, memory_bytes, reject, run};
use squid_cli::test_harness::AbiValue::*;
use squid_cli::wasm_abi::{ArrayType, ParamType, ValueType};

#[test]
fn small_integer_wrapping_arithmetic_bitwise_and_shifts() {
    run(
        r##"
io i8_wrap (x: I8): I8 => x + 1i8
io i8_sub (x: I8): I8 => x - 1i8
io i8_mul (x: I8): I8 => x * 3i8
io i8_neg (x: I8): I8 => -x
io i8_abs (x: I8): I8 => x.abs
io i8_not (x: I8): I8 => x.bit_not
io i8_shl (x: I8): I8 => x << 1i8
io i8_shr (x: I8): I8 => x >> 1i8
io i8_div (x: I8): I8 => x / (-1i8)
io i8_rem (x: I8): I8 => x % (-1i8)
io i8_cmp (x: I8): Bool => x < 0i8

io u16_wrap (x: U16): U16 => x + 1u16
io u16_sub (x: U16): U16 => x - 1u16
io u16_not (x: U16): U16 => x.bit_not
io u16_shl (x: U16): U16 => x << 17u16
io u16_shr (x: U16): U16 => x >> 1u16
io u16_div (x: U16): U16 => x / 10u16

io i16_wrap (x: I16): I16 => x + 1i16
io i16_neg (x: I16): I16 => -x
io i16_abs (x: I16): I16 => x.abs
io i16_not (x: I16): I16 => x.bit_not
io i16_shr (x: I16): I16 => x >> 1i16
io i16_div (x: I16): I16 => x / (-1i16)
io i16_rem (x: I16): I16 => x % (-1i16)

io contextual (_: Unit): I32 =>
  let a: I8 = -128
  let b: U16 = 65535
  let c: I16 = -32768
  return a.to_i32 + b.to_i32 + c.to_i32
"##,
        |guest| {
            assert_call(guest, "i8_wrap", I8(127), I8(-128));
            assert_call(guest, "i8_sub", I8(-128), I8(127));
            assert_call(guest, "i8_mul", I8(50), I8(-106));
            assert_call(guest, "i8_neg", I8(-128), I8(-128));
            assert_call(guest, "i8_neg", I8(42), I8(-42));
            assert_call(guest, "i8_abs", I8(-128), I8(-128));
            assert_call(guest, "i8_abs", I8(-42), I8(42));
            assert_call(guest, "i8_not", I8(0), I8(-1));
            assert_call(guest, "i8_not", I8(-1), I8(0));
            assert_call(guest, "i8_not", I8(127), I8(-128));
            assert_call(guest, "i8_shl", I8(64), I8(-128));
            assert_call(guest, "i8_shr", I8(-128), I8(-64));
            assert_call(guest, "i8_div", I8(100), I8(-100));
            assert_call(guest, "i8_rem", I8(-128), I8(0));
            guest.call_expect_trap("i8_div", I8(-128));
            assert_call(guest, "i8_cmp", I8(-1), Bool(true));
            assert_call(guest, "i8_cmp", I8(1), Bool(false));
            assert_call(guest, "u16_wrap", U16(65535), U16(0));
            assert_call(guest, "u16_sub", U16(0), U16(65535));
            assert_call(guest, "u16_not", U16(0), U16(65535));
            assert_call(guest, "u16_not", U16(0x00ff), U16(0xff00));
            assert_call(guest, "u16_shl", U16(1), U16(2));
            assert_call(guest, "u16_shr", U16(65535), U16(32767));
            assert_call(guest, "u16_div", U16(65535), U16(6553));
            assert_call(guest, "i16_wrap", I16(32767), I16(-32768));
            assert_call(guest, "i16_neg", I16(-32768), I16(-32768));
            assert_call(guest, "i16_abs", I16(-32768), I16(-32768));
            assert_call(guest, "i16_abs", I16(-1234), I16(1234));
            assert_call(guest, "i16_not", I16(0), I16(-1));
            assert_call(guest, "i16_shr", I16(-32768), I16(-16384));
            assert_call(guest, "i16_div", I16(12345), I16(-12345));
            assert_call(guest, "i16_rem", I16(-32768), I16(0));
            guest.call_expect_trap("i16_div", I16(-32768));
            assert_call(guest, "contextual", Unit, I32(-128 + 65535 - 32768));
        },
    );
}

#[test]
fn small_integer_conversions_staging_and_match() {
    run(
        r##"
io f32_to_i8 (x: F32): I8 => x.to_i8
io f32_to_u16 (x: F32): U16 => x.to_u16
io f32_to_i16 (x: F32): I16 => x.to_i16
io sign_ext_i8_u32 (x: I8): U32 => x.to_u32
io sign_ext_i8_i64 (x: I8): I64 => x.to_i64
io sign_ext_i16_i32 (x: I16): I32 => x.to_i32
io zero_ext_u16_u32 (x: U16): U32 => x.to_u32

io match_i8 (x: I8): U32 => case x of
  -128i8 => 1
  -10i8..= -1i8 => 2
  0i8 => 3
  1i8..=10i8 => 4
  127i8 => 5
  _ => 99

io match_u16 (x: U16): U32 => case x of
  0u16 => 10
  1u16 => 20
  2u16 => 30
  3u16 => 40
  65535u16 => 50
  _ => 0

io staged_i8 (_: Unit): I8 => #run (-128i8 + 1i8)
io staged_u16 (_: Unit): U16 => #run (65535u16 + 2u16)
io staged_i16 (_: Unit): I16 => #run (32767i16 + 1i16)
io staged_conv (_: Unit): I8 => #run (200.5f32.to_i8)
"##,
        |guest| {
            assert_call(guest, "f32_to_i8", F32(200.0), I8(127));
            assert_call(guest, "f32_to_i8", F32(-200.0), I8(-128));
            assert_call(guest, "f32_to_i8", F32(f32::NAN), I8(0));
            assert_call(guest, "f32_to_u16", F32(100000.0), U16(65535));
            assert_call(guest, "f32_to_u16", F32(-5.0), U16(0));
            assert_call(guest, "f32_to_i16", F32(50000.0), I16(32767));
            assert_call(guest, "f32_to_i16", F32(-50000.0), I16(-32768));
            assert_call(guest, "sign_ext_i8_u32", I8(-1), U32(0xffffffff));
            assert_call(guest, "sign_ext_i8_i64", I8(-1), I64(-1));
            assert_call(guest, "sign_ext_i16_i32", I16(-32768), I32(-32768));
            assert_call(guest, "zero_ext_u16_u32", U16(65535), U32(65535));
            assert_call(guest, "match_i8", I8(-128), U32(1));
            assert_call(guest, "match_i8", I8(-5), U32(2));
            assert_call(guest, "match_i8", I8(0), U32(3));
            assert_call(guest, "match_i8", I8(7), U32(4));
            assert_call(guest, "match_i8", I8(127), U32(5));
            assert_call(guest, "match_i8", I8(42), U32(99));
            assert_call(guest, "match_u16", U16(0), U32(10));
            assert_call(guest, "match_u16", U16(2), U32(30));
            assert_call(guest, "match_u16", U16(65535), U32(50));
            assert_call(guest, "match_u16", U16(99), U32(0));
            assert_call(guest, "staged_i8", Unit, I8(-127));
            assert_call(guest, "staged_u16", Unit, U16(1));
            assert_call(guest, "staged_i16", Unit, I16(-32768));
            assert_call(guest, "staged_conv", Unit, I8(127));
        },
    );
}

#[test]
fn compact_arrays_and_host_views_marshal_small_integers() {
    run(
        r##"
const lut_i8: #[I8] = #[-128i8, -1i8, 0i8, 127i8]
const lut_u16: #[U16] = #[0u16, 256u16, 65535u16]
const lut_i16: #[I16] = #[-32768i16, -1i16, 32767i16]

io roundtrip_i8 (xs: #[I8]): #[I8] =>
  let out: #[I8] = #[]
  for x in xs:
    out := self.push (x + 1i8)
  return out

io roundtrip_u16 (xs: #[U16]): #[U16] =>
  let out: #[U16] = #[]
  for x in xs:
    out := self.push (x + 10u16)
  return out

io roundtrip_i16 (xs: #[I16]): #[I16] =>
  let out: #[I16] = #[]
  for x in xs:
    out := self.push (-x)
  return out

io sum_view_i16 (xs: &[I16]): I32 =>
  let acc: I32 = 0
  for i in 0..xs.length:
    acc := acc + xs[i].to_i32
  return acc

io read_luts (_: Unit): I32 =>
  return lut_i8[0].to_i32 + lut_i8[3].to_i32 + lut_u16[2].to_i32 + lut_i16[0].to_i32
"##,
        |guest| {
            assert!(guest.has_host_ro());
            assert_eq!(
                guest.guest.function("sum_view_i16").unwrap().parameter,
                ParamType::Value(ValueType::View(ArrayType::I16))
            );
            assert_call(
                guest,
                "roundtrip_i8",
                Array([-128, -1, 0, 127].into_iter().map(I8).collect()),
                Array([-127, 0, 1, -128].into_iter().map(I8).collect()),
            );
            assert_call(
                guest,
                "roundtrip_u16",
                Array([0, 65530, 65535].into_iter().map(U16).collect()),
                Array([10, 4, 9].into_iter().map(U16).collect()),
            );
            assert_call(
                guest,
                "roundtrip_i16",
                Array([-32768, -100, 0, 32767].into_iter().map(I16).collect()),
                Array([-32768, 100, 0, -32767].into_iter().map(I16).collect()),
            );
            assert_call(
                guest,
                "sum_view_i16",
                View([-1000, 2500, -500].into_iter().map(I16).collect()),
                I32(1000),
            );
            assert_call(guest, "read_luts", Unit, I32(-128 + 127 + 65535 - 32768));
        },
    );
}

#[test]
fn small_integer_literal_range_errors() {
    reject(r##"io bad (_: Unit): I8 => 128i8"##, "integer_range");
    reject(r##"io bad (_: Unit): I8 => -129i8"##, "integer_range");
    reject(r##"io bad (_: Unit): U16 => 65536u16"##, "integer_range");
    reject(r##"io bad (_: Unit): I16 => 32768i16"##, "integer_range");
    reject(r##"io bad (_: Unit): I16 => -32769i16"##, "integer_range");
}

#[test]
fn typed_bitfield_fields_domains_enums_and_niches() {
    run(
        r##"
type Kind is data = $Air | $Water | $Earth | $Fire
type Method = "GET" | "POST" | "PUT" | "DELETE"

@[packed(U8)]
type TinyFlags is data = $TinyFlags {
  alive: Bool,
  visible: Bool,
  team: 0..=3,
  kind: Kind,
}

@[packed]
type UnitStats is data = $UnitStats {
  hp: 0..=100,
  dx: -8..=7,
  month: 1..=12,
  method: Method,
  ver: 42..=42,
}

@[packed(U32)]
type Rgba is data = $Rgba { r: U8, g: U8, b: U8, a: U8 }

@[packed(U64)]
type Entity is data = $Entity {
  id: U32,
  offset: I16,
  flags: TinyFlags,
  bias: -4..=3,
}

@[packed(U32)]
type Flags20 is data = $Flags20 {
  b0: Bool, b1: Bool, b2: Bool, b3: Bool, b4: Bool,
  b5: Bool, b6: Bool, b7: Bool, b8: Bool, b9: Bool,
  b10: Bool, b11: Bool, b12: Bool, b13: Bool, b14: Bool,
  b15: Bool, b16: Bool, b17: Bool, b18: Bool, b19: Bool,
}

func kind_num (k: Kind): U32 => case k of
  $Air => 0
  $Water => 1
  $Earth => 2
  $Fire => 3

func method_num (m: Method): U32 => case m of
  "GET" => 10
  "POST" => 20
  "PUT" => 30
  "DELETE" => 40

io test_tiny (_: Unit): U32 =>
  let f = $TinyFlags { alive: true, visible: false, team: 3, kind: $Fire }
  let a: U32 = if f.alive then 1 else 0
  let v: U32 = if f.visible then 1 else 0
  let k = kind_num f.kind
  let t: U32 = f.team
  f.visible := true
  f.team := 1
  f.kind := $Water
  let v2: U32 = if f.visible then 1 else 0
  let t2: U32 = f.team
  let k2 = kind_num f.kind
  return a * 100000 + v * 10000 + t * 1000 + k * 100 + v2 * 10 + t2 + k2 * 1000000

io test_stats (_: Unit): I32 =>
  let s = $UnitStats { hp: 87, dx: -7, month: 12, method: "POST", ver: 42 }
  let $UnitStats { hp, dx, month, method, ver } = s
  let hp_i: I32 = hp.to_i32
  let dx_i: I32 = dx
  let mo_i: I32 = month.to_i32
  let me_i: I32 = (method_num method).to_i32
  let ver_i: I32 = ver.to_i32
  s.dx := 6
  s.month := 1
  let dx2: I32 = s.dx
  let mo2: I32 = s.month.to_i32
  return hp_i + dx_i + mo_i + me_i + ver_i + dx2 * 1000 + mo2 * 10000

io test_rgba_array (n: U32): U32 =>
  let arr: #[Rgba] = Array.create n ($Rgba { r: 10u8, g: 20u8, b: 30u8, a: 255u8 })
  for i in 0..n:
    arr[i].g := (i & 255).to_u8
    arr[i].a := 128u8
  let sum: U32 = 0
  for i in 0..n:
    sum := sum + arr[i].r.to_u32 + arr[i].g.to_u32 + arr[i].b.to_u32 + arr[i].a.to_u32
  return sum

io test_nested_u64 (_: Unit): I32 =>
  let e = $Entity {
    id: 0x12345678,
    offset: -1234i16,
    flags: $TinyFlags { alive: true, visible: true, team: 2, kind: $Earth },
    bias: -4,
  }
  e.flags.alive := false
  e.flags.kind := $Fire
  e.bias := 3
  let a: I32 = if e.flags.alive then 1 else 0
  let v: I32 = if e.flags.visible then 1 else 0
  let k: I32 = (kind_num e.flags.kind).to_i32
  let b: I32 = e.bias
  let o: I32 = e.offset.to_i32
  let ok_id: I32 = if e.id == 0x12345678 then 1 else 0
  return ok_id * 100000 + a * 10000 + v * 1000 + k * 100 + b * 10 + (o + 1234)

io test_flags20 (_: Unit): U32 =>
  let f = $Flags20 {
    b0: true, b1: false, b2: true, b3: false, b4: false,
    b5: false, b6: false, b7: false, b8: false, b9: false,
    b10: false, b11: false, b12: false, b13: false, b14: false,
    b15: false, b16: false, b17: true, b18: false, b19: true,
  }
  f.b18 := true
  f.b0 := false
  let $Flags20 { b0, b2, b17, b18, b19 } = f
  let acc: U32 = 0
  if b0:
    acc := acc + 1
  if b2:
    acc := acc + 2
  if b17:
    acc := acc + 4
  if b18:
    acc := acc + 8
  if b19:
    acc := acc + 16
  return acc

io test_maybe_niche (_: Unit): U32 =>
  let xs: #[Maybe TinyFlags] = #[
    $Nothing,
    $Just ($TinyFlags { alive: true, visible: true, team: 2, kind: $Earth }),
    $Nothing,
  ]
  let total: U32 = 0
  for item in xs:
    case item of
      $Nothing =>
        total := total + 100
      $Just f =>
        let t: U32 = f.team
        total := total + t + (kind_num f.kind) * 10
  return total
"##,
        |guest| {
            assert_call(guest, "test_tiny", Unit, U32(1_103_311));
            assert_call(guest, "test_stats", Unit, I32(16154));
            assert_call(guest, "test_rgba_array", U32(4), U32(678));
            assert_call(guest, "test_nested_u64", Unit, I32(101330));
            assert_call(guest, "test_flags20", Unit, U32(30));
            assert_call(guest, "test_maybe_niche", Unit, U32(222));
        },
    );
}

#[test]
fn invalid_packed_declarations() {
    reject(
        r##"
@[packed(U8)]
type TooWide is data = $TooWide { a: U8, b: Bool }
io main (_: Unit): U32 => 0
"##,
        "unsupported_attribute",
    );
    reject(
        r##"
@[packed]
type MultiCtor is data = $A Bool | $B Bool
io main (_: Unit): U32 => 0
"##,
        "unsupported_attribute",
    );
    reject(
        r##"
@[packed]
type BadField is data = $BadField { xs: #[U32] }
io main (_: Unit): U32 => 0
"##,
        "unsupported_attribute",
    );
    reject(
        r##"
@[packed(F32)]
type BadCarrier is data = $BadCarrier { a: Bool }
io main (_: Unit): U32 => 0
"##,
        "unsupported_attribute",
    );
}

#[test]
fn packed_float_stream_and_compact_memory() {
    run(
        r##"
@[packed(U8)]
type TinyFlags is data = $TinyFlags {
  alive: Bool,
  visible: Bool,
  team: 0..=3,
}

@[packed(U64)]
type TaggedFloat is data = $TaggedFloat {
  val: F32,
  tag: 0..=15,
  valid: Bool,
}

io test_tagged_f32 (x: F32): F32 =>
  let tf = $TaggedFloat { val: x, tag: 9, valid: true }
  tf.tag := 12
  let t: U32 = tf.tag
  return if tf.valid and t == 12 then tf.val else 0.0f32

io test_packed_stream (n: U32): U32 =>
  let p: %[TinyFlags] = %[]
  for i in 0..n:
    let team: 0..=3 = case (i & 3) of
      0 => 0
      1 => 1
      2 => 2
      _ => 3
    p := self.push ($TinyFlags {
      alive: (i & 1) == 0,
      visible: (i & 2) == 0,
      team: team,
    })
  let total: U32 = 0
  for f in p:
    let a: U32 = if f.alive then 1 else 0
    let t: U32 = f.team
    total := total + a + t
  return total

io test_dense_memory (n: U32): U32 =>
  let xs: #[TinyFlags] = Array.create n ($TinyFlags { alive: true, visible: false, team: 2 })
  let ys: #[Maybe TinyFlags] = Array.create n ($Just ($TinyFlags { alive: true, visible: true, team: 1 }))
  let zs: #[I16] = Array.create n (-5i16)
  return xs.length + ys.length + zs.length

// A packet entry makes the module's linear memory visible to the host.
io memory_probe (): #[U32] => return #[]
"##,
        |guest| {
            assert_call(guest, "test_tagged_f32", F32(3.25), F32(3.25));
            assert_call(guest, "test_packed_stream", U32(8), U32(16));
            assert_call(guest, "test_dense_memory", U32(16384), U32(49152));
            let bytes = memory_bytes(guest);
            assert!(
                bytes <= 512 * 1024,
                "expected compact linear memory <= 512 KiB, got {bytes}"
            );
        },
    );
}
