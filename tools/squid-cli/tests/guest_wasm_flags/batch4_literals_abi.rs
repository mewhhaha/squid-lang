use super::helpers::*;
use squid_cli::test_harness::{BuildOptions, TempProject, run_squid};
#[test]
fn char_literals_byte_strings_and_numeric_suffixes() {
    let mut guest = compile(
        r###"
func classify (ch: U8): U32 => case ch of
  'a' => 1
  '\n' => 2
  '\0' => 3
  '\x7f' => 4
  '\'' => 5
  _ => 0

io check_literals (_: Unit): Array U32 =>
  let a = 'a'
  let nl = '\n'
  let nul = '\0'
  let hex_ch = '\x7f'
  let sq = '\''
  let dq = '\"'
  let uni: U32 = 'é'
  let txt = "ab"
  let txt_eq: U32 = if txt[0] == 'a' and 'b' == txt[1] then 1 else 0
  let bs = b"Hi\r\n\0\xff"
  let empty = b""
  let u8v = 0xff_u8
  let u32v = 0x1f32
  let i32v = -42i32
  let u64v = 100_000_000_000u64
  let i64min = -9223372036854775808i64
  let f32v = 1f32 + 2.5_f32
  let f64v = 1f64 + 2.25_f64
  let ok_i32: U32 = if i32v == -42 then 1 else 0
  let ok_u64: U32 = if u64v == 100000000000u64 then 1 else 0
  let ok_i64: U32 = if i64min < 0i64 then 1 else 0
  let ok_f32: U32 = if f32v == 3.5f32 then 1 else 0
  let ok_f64: U32 = if f64v == 3.25f64 then 1 else 0
  let ok_dq: U32 = if dq == 34u8 then 1 else 0
  return #[
    classify a,
    classify nl,
    classify nul,
    classify hex_ch,
    classify sq,
    ok_dq,
    uni,
    txt_eq,
    bs.length,
    U8.to_u32 bs[0],
    U8.to_u32 bs[4],
    U8.to_u32 bs[5],
    empty.length,
    U8.to_u32 u8v,
    u32v,
    ok_i32,
    ok_u64,
    ok_i64,
    ok_f32,
    ok_f64,
  ]
"###,
    );
    check(
        &mut guest,
        "check_literals",
        Unit,
        words([
            1, 2, 3, 4, 5, 1, 0xe9, 1, 6, 72, 0, 255, 0, 255, 0x1f32, 1, 1, 1, 1, 1,
        ]),
    );
}

#[test]
fn literal_suffix_overflow_and_byte_panic_rejections() {
    reject(
        r###"
io bad (_: Unit): U8 => return 256u8
"###,
        "integer_range",
    );
    reject(
        r###"
io bad (_: Unit): U32 =>
  @panic b"not text"
  return 0
"###,
        "unsupported",
    );
}

#[test]
fn extended_abi8_scalars_arrays_constants_and_foreign_callbacks() {
    let mut guest = compile(
        r###"
io const C_U8: U8 = 200u8
io const C_I32: I32 = -12345i32
io const C_U64: U64 = 0xfedc_ba98_7654_3210u64
io const C_I64: I64 = -9000000000000i64
io const C_F64: F64 = 3.141592653589793f64

io echo_u8 (x: U8): U8 => return x + 1u8
io echo_i32 (x: I32): I32 => return x - 10i32
io echo_u64 (x: U64): U64 => return x + 1u64
io echo_i64 (x: I64): I64 => return x * 2i64
io echo_f64 (x: F64): F64 => return x * 0.5f64

io xor_bytes (xs: #[U8]): #[U8] =>
  let out = xs.copy
  for i in 0..out.length:
    out[i] := out[i] ^ 0x55u8
  return out

io sum_i32 (xs: #[I32]): #[I32] =>
  let out = xs.copy
  for i in 0..out.length:
    out[i] := out[i] + 1i32
  return out

io inc_u64 (xs: #[U64]): #[U64] =>
  let out = xs.copy
  for i in 0..out.length:
    out[i] := out[i] + 10u64
  return out

io neg_i64 (xs: #[I64]): #[I64] =>
  let out = xs.copy
  for i in 0..out.length:
    out[i] := 0i64 - out[i]
  return out

io scale_f64 (xs: #[F64]): #[F64] =>
  let out = xs.copy
  for i in 0..out.length:
    out[i] := out[i] * 2.0f64
  return out

io stream_bytes (cb: #[U8] -> #[U8] ! {Foreign}): #[U8] =>
  use res <- cb b"abc"
  return res

io call_u64_f64 (cb: U64 -> F64 ! {Foreign}): F64 =>
  use v <- cb 1000000000000u64
  return v + 0.5f64
"###,
    );
    assert_eq!(guest.abi().unwrap().version, 8);
    for (name, value) in [
        ("C_U8", U8(200)),
        ("C_I32", I32(-12345)),
        ("C_U64", U64(0xfedc_ba98_7654_3210)),
        ("C_I64", I64(-9_000_000_000_000)),
        ("C_F64", F64(std::f64::consts::PI)),
    ] {
        check_constant(&guest, name, value);
    }
    for (name, input, expected) in [
        ("echo_u8", U8(41), U8(42)),
        ("echo_i32", I32(-5), I32(-15)),
        ("echo_u64", U64(u64::MAX - 1), U64(u64::MAX)),
        ("echo_i64", I64(-1_234_567_890_123), I64(-2_469_135_780_246)),
        ("echo_f64", F64(7.5), F64(3.75)),
    ] {
        check(&mut guest, name, input, expected);
    }

    // Odd length exercises four-byte padding. The larger packets exercise bulk copies.
    let output = guest
        .call_bytes("xor_bytes", bytes([0, 1, 2, 0x55, 0xff]))
        .unwrap();
    assert_eq!(output, [0x55, 0x54, 0x57, 0, 0xaa]);
    let output = guest
        .call_bytes("xor_bytes", Bytes((0..100).collect()))
        .unwrap();
    assert_eq!(output.len(), 100);
    assert_eq!(output[99], 99 ^ 0x55);

    check(
        &mut guest,
        "sum_i32",
        Array(vec![I32(-2), I32(0), I32(i32::MAX - 1)]),
        Array(vec![I32(-1), I32(1), I32(i32::MAX)]),
    );
    check(
        &mut guest,
        "inc_u64",
        Array(vec![U64(0), U64(0xffff_ffff_ffff_fff0)]),
        Array(vec![U64(10), U64(0xffff_ffff_ffff_fffa)]),
    );
    check(
        &mut guest,
        "neg_i64",
        Array(vec![I64(5), I64(-9_000_000_000_000)]),
        Array(vec![I64(-5), I64(9_000_000_000_000)]),
    );
    let input = Array((0..24).map(|i| F64(f64::from(i) + 0.125)).collect());
    let Array(output) = guest.call("scale_f64", input).unwrap() else {
        panic!("expected F64 array")
    };
    assert_eq!(output.len(), 24);
    assert_eq!(output[0], F64(0.25));
    assert_eq!(output[23], F64(46.25));

    let output = guest
        .call_with_callback("stream_bytes", |packet| {
            let mut packet = packet.into_bytes()?;
            packet.push(b'!');
            Ok(Bytes(packet))
        })
        .unwrap();
    assert_eq!(output.into_bytes().unwrap(), b"abc!");
    let output = guest
        .call_with_callback("call_u64_f64", |arg| {
            let U64(n) = arg else { panic!("expected U64") };
            Ok(F64(n as f64 / 1e12))
        })
        .unwrap();
    assert_eq!(output, F64(1.5));
}

#[test]
fn configurable_stack_heap_and_transport_budgets() {
    let source = r###"
io byte_len (xs: #[U8]): U32 => return xs.length
"###;
    let default = build(source);
    let custom = build_with(
        source,
        &BuildOptions {
            stack_mb: Some(16),
            heap_mb: Some(16),
            transport_mb: Some(4),
            ..BuildOptions::default()
        },
    );
    assert!(memory_maximum(custom.wasm()) < memory_maximum(default.wasm()));
    let payload = Bytes(vec![0; 3 * 1024 * 1024]);
    check(
        &mut guest(&custom),
        "byte_len",
        payload.clone(),
        U32(3 * 1024 * 1024),
    );
    let error = guest(&default).call("byte_len", payload).unwrap_err();
    assert!(error.to_string().starts_with("squid:allocate"), "{error}");
}

#[test]
fn formatter_round_trips_new_literal_forms() {
    let source = r###"io main (_: Unit): U32 =>
  let a = 'a'
  let b = b"hello\n\x00"
  let x = 0xff_u8
  let y = 1.5f64
  return case a of
    'a' => b.length + U8.to_u32 x
    _ => F64.to_u32 y
"###;
    let project = TempProject::new().unwrap();
    let file = project.write("main.sq", source).unwrap();
    let output = run_squid(["fmt", "--stdout", file.to_str().unwrap()]).unwrap();
    assert_eq!(output.assert_ok().stdout, source);
}
