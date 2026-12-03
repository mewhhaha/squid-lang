use super::helpers::*;
use std::fmt::Write as _;

fn check_flags(source: &str, name: &str, checks: &[impl AsRef<str>]) {
    let flags = checks
        .iter()
        .map(|check| format!("if {} then 1 else 0", check.as_ref()))
        .collect::<Vec<_>>()
        .join(", ");
    let source = source.replace("@CHECKS@", &format!("#[{flags}]"));
    compile_and_run(&source, &BuildOptions::default(), |guest, _| {
        assert_flags(call(guest, name, Unit), checks);
    });
}

fn assert_flags(actual: AbiValue, checks: &[impl AsRef<str>]) {
    let Array(values) = actual else {
        panic!("expected check flags, got {actual:?}")
    };
    assert_eq!(values.len(), checks.len());
    for (flag, check) in values.iter().zip(checks) {
        assert_eq!(*flag, U32(1), "{}", check.as_ref());
    }
}

fn expect_array(source: &str, name: &str, input: AbiValue, expected: &[u32]) {
    compile_and_run(source, &BuildOptions::default(), |guest, _| {
        assert_eq!(call(guest, name, input), words(expected.iter().copied()));
    });
}

#[test]
fn expected_call_result_types_unsuffixed_arguments() {
    compile_and_run(
        &fixture("call-result-literals.sq"),
        &BuildOptions::default(),
        |guest, _| {
            let wide = U64(4294967296);
            assert_eq!(call(guest, "initialized_array", Unit), wide);
            assert_eq!(
                call(guest, "earlier_argument", Unit),
                Array(vec![wide.clone()])
            );
            assert_eq!(call(guest, "final_argument", Unit), Array(vec![wide; 2]));
            assert_eq!(call(guest, "default_width", Unit), words([7, 7]));
        },
    );
    compile_expected_failure(
        r#"io answer (): #[U64] => return Array.create 2 0u32"#,
        "type_mismatch",
    );
}

#[test]
fn trailing_zero_counts_preserve_unsigned_widths_at_runtime_and_in_staging() {
    compile_and_run(
        r#"
const count64 = @u64.trailing_zeros
const staged = #run #[@u32.trailing_zeros 0, count64 0u64, count64 0x8000000000000000u64]

io narrow (word: U32): U32 => @u32.trailing_zeros word
io wide (word: U64): U32 => count64 word
io constants (): #[U32] => staged
"#,
        &BuildOptions::default(),
        |guest, _| {
            assert_eq!(call(guest, "narrow", U32(0)), U32(32));
            assert_eq!(call(guest, "wide", U64(0)), U32(64));
            for bit in 0..64 {
                let value = 3u64 << bit;
                assert_eq!(call(guest, "wide", U64(value)), U32(bit));
                if bit < 32 {
                    assert_eq!(call(guest, "narrow", U32(value as u32)), U32(bit));
                }
            }
            assert_eq!(call(guest, "constants", Unit), words([32, 64, 63]));
        },
    );
}

fn arithmetic(ty: &str, signed: bool, width: u32) {
    let a = if signed { -14 } else { 14 };
    let b = 3;
    let complement = if signed { 13 } else { (1i128 << width) - 15 };
    let mut checks = vec![
        format!("(a + 3) == {}", a + b),
        format!("(3 + a) == {}", b + a),
        format!("(a - b) == {}", a - b),
        format!("(a * b) == {}", a * b),
        format!("(a / b) == {}", a / b),
        format!("(a % b) == {}", a % b),
        "(a & b) == 2".into(),
        format!("(a | b) == {}", a | b),
        format!("(a ^ b) == {}", a ^ b),
        format!("(~a) == {complement}"),
        format!("(a << {}) == {}", width + 1, a << 1),
        format!("(a >> {}) == {}", width + 1, a >> 1),
        format!("a == {a}"),
        "a != b".into(),
        if signed { "a < b" } else { "b < a" }.into(),
        if signed { "a <= b" } else { "b <= a" }.into(),
        if signed { "b > a" } else { "a > b" }.into(),
        if signed { "b >= a" } else { "a >= b" }.into(),
        format!("{ty}.abs a == 14"),
    ];
    let mut extra = String::new();
    if signed {
        let min = -(1i128 << (width - 1));
        let max = -min - 1;
        extra = format!("\nio overflow (): U32 => ({ty}.div ({min}) (-1)).to_u32\n");
        checks.extend([
            "(-a) == 14".into(),
            format!("({ty}.neg ({min})) == {min}"),
            format!("({ty}.abs ({min})) == {min}"),
            format!("(({ty}.add {max} 1) == {min})"),
            format!("(({ty}.rem ({min}) (-1)) == 0)"),
        ]);
    } else {
        let max = (1u128 << width) - 1;
        checks.extend([
            format!("({ty}.add {max} 1) == 0"),
            format!("({ty}.sub 0 1) == {max}"),
            format!("({ty}.mul {max} 2) == {}", max - 1),
            format!("({ty}.div {max} 2) == {}", max / 2),
            format!("a < {max}"),
        ]);
    }
    let lower = ty.to_lowercase();
    let flags = checks
        .iter()
        .map(|check| format!("if {check} then 1 else 0"))
        .collect::<Vec<_>>()
        .join(", ");
    let source = format!(
        r#"
io arithmetic (): #[U32] =>
  let a: {ty} = {a}
  let b: {ty} = 3
  return #[{flags}]
io divide (divisor: U32): U32 => ({ty}.div 14 divisor.to_{lower}).to_u32
io remainder (divisor: U32): U32 => ({ty}.rem 14 divisor.to_{lower}).to_u32
{extra}
"#
    );
    compile_and_run(&source, &BuildOptions::default(), |guest, _| {
        assert_flags(call(guest, "arithmetic", Unit), &checks);
        assert_eq!(call(guest, "divide", U32(3)), U32(4));
        assert_eq!(call(guest, "remainder", U32(3)), U32(2));
        runtime_trap(guest, "divide", U32(0));
        runtime_trap(guest, "remainder", U32(0));
        if signed {
            runtime_trap(guest, "overflow", Unit);
        }
    });
}

#[test]
fn u8_arithmetic_comparison_shifts_and_traps() {
    arithmetic("U8", false, 8);
}

#[test]
fn i32_arithmetic_comparison_shifts_and_traps() {
    arithmetic("I32", true, 32);
}

#[test]
fn u64_arithmetic_comparison_shifts_and_traps() {
    arithmetic("U64", false, 64);
}

#[test]
fn i64_arithmetic_comparison_shifts_and_traps() {
    arithmetic("I64", true, 64);
}

#[test]
fn f64_binary64_arithmetic_and_canonical_nans() {
    let checks = [
        "(x + y) == -0.5",
        "(x - y) == -2.5",
        "(x * y) == -1.5",
        "(x / y) == -1.5",
        "(-x) == 1.5",
        "F64.abs x == 1.5",
        "F64.sqrt 2.25 == 1.5",
        "F64.floor x == -2.0",
        "F64.ceil x == -1.0",
        "F64.trunc x == -1.0",
        "x == -1.5",
        "x != y",
        "x < y",
        "x <= x",
        "y > x",
        "y >= y",
        "F64.min x y == x",
        "F64.max x y == y",
        "(y + 1e-15) != y",
        "F64.to_bits 1.00000000000000011102230246251565404236316680908203125 == 0x3ff0000000000000",
        "F64.to_bits (-0.0) == 0x8000000000000000",
        "F64.to_bits 5e-324 == 1",
        "F64.to_bits 1.7976931348623157e308 == 0x7fefffffffffffff",
        "F64.to_bits nan == 0xfff8000000000099",
        "F64.to_bits (0.0 / zero) == canonical",
        "F64.to_bits (F64.sqrt (-1.0)) == canonical",
        "F64.to_bits (inf - inf) == canonical",
        "F64.to_bits (nan + y) == canonical",
        "F64.to_bits (nan * y) == canonical",
        "F64.to_bits (F64.floor nan) == canonical",
        "F64.to_bits (F64.ceil nan) == canonical",
        "F64.to_bits (F64.trunc nan) == canonical",
        "F64.to_bits f32_nan.to_f64 == canonical",
        "F32.to_bits nan.to_f32 == 0x7fc00000",
        "F32.to_bits f32_nan == 0xffc00099",
        "F32.to_bits 1.00000005960464477539062500000001 == 0x3f800001",
    ];
    check_flags(
        r#"
io floats (): #[U32] =>
  let x: F64 = -1.5
  let y: F64 = 1.0
  let zero: F64 = 0.0
  let inf = F64.from_bits 0x7ff0000000000000
  let nan = F64.from_bits 0xfff8000000000099
  let f32_nan = F32.from_bits 0xffc00099
  let canonical: U64 = 0x7ff8000000000000
  return @CHECKS@
"#,
        "floats",
        &checks,
    );
}

#[test]
fn literals_take_type_from_use() {
    expect_array(
        r#"
type Row = { a: U8, b: U64, c: F64, d: I32 }
const key: U64 = 0x9e3779b97f4a7c15
func one (): I64 => return -9223372036854775808
func byte (b: U8): U32 => return b.to_u32
func classify (x: U64): U8 => case x of
  0xffffffffffffffff => 255
  4294967296 => 123
  _ => 0
func signed (x: I64): U32 => case x of
  -9223372036854775808 => 1
  _ => 0
io contexts (input: U32): #[U32] =>
  let row: Row = { a: 255, b: 0xffffffffffffffff, c: 3.141592653589793, d: -2147483648 }
  let pair: (I64, F64) = (-42, -1.0)
  let nested: U8 = (254 + 1) + 2
  let a: U8 = if input == 0 then 255 else 127
  a := 0
  let buf: #[U8] = #[1, 2, 3]
  buf[1] := 255
  let chosen: U8 = case buf[1] of
    0 => 42
    255 => 23
    _ => 100
  let (n, f) = pair
  return #[row.a.to_u32, (row.b >> 60).to_u32, (F64.to_bits row.c).to_u32,
    row.d.to_u32, byte 42, byte a, byte chosen, byte (classify row.b),
    byte (classify 4294967296), signed (one ()), n.to_u32, (F64.to_bits f >> 32).to_u32,
    key.to_u32, nested.to_u32]
"#,
        "contexts",
        U32(0),
        &[
            255, 15, 0x54442d18, 0x80000000, 42, 0, 23, 255, 123, 1, 0xffffffd6, 0xbff00000,
            0x7f4a7c15, 1,
        ],
    );
}

#[test]
fn out_of_range_literals_are_rejected() {
    for (binding, code) in [
        ("const bad: U8 = 256", "integer_range"),
        ("const bad: I32 = 2147483648", "integer_range"),
        ("const bad: I32 = -2147483649", "integer_range"),
        ("const bad: I64 = 9223372036854775808", "integer_range"),
        ("const bad: I64 = -9223372036854775809", "integer_range"),
        ("const bad: U64 = 0x10000000000000000", "integer_range"),
        ("const bad = 4294967296", "integer_range"),
        ("const bad = 1e39", "float_range"),
        ("const bad: F64 = 1e309", "float_range"),
        ("const bad: F64 = -1e309", "float_range"),
    ] {
        compile_expected_failure(&format!("{binding}\n"), code);
    }
}

#[test]
fn packed_u8_storage_spans_fewer_than_eleven_pages() {
    compile_and_run(
        r#"
io packed (count: U32): #[U32] =>
  let initial: U8 = 77
  let bytes = Array.create count initial
  if count < 1 or bytes.length < count:
    return #[]
  let last = count - 1
  let mid = count / 2
  if last >= bytes.length or mid >= bytes.length:
    return #[]
  bytes[0] := 255
  bytes[last] := 123
  return #[bytes[0].to_u32, bytes[mid].to_u32, bytes[last].to_u32]
"#,
        &BuildOptions::default(),
        |guest, _| {
            assert_eq!(call(guest, "packed", U32(400_000)), words([255, 77, 123]));
            let bytes = memory_bytes(guest, "squid:memory");
            assert!(bytes <= 10 * 65536, "{bytes} bytes");
        },
    );
}

#[test]
fn byte_strides_survive_copies_and_fork() {
    expect_array(
        r#"
io storage (): #[U32] =>
  let buffer: #[U8] = #[1, 2, 3]
  let clone = buffer.clone
  let spec = fork buffer:
    buffer[0] := 200
    buffer := buffer.push 254
    return if buffer.length > 3 then buffer[0].to_u32 + buffer[3].to_u32 else 0
  buffer := buffer.push 255
  let (remaining, last) = buffer.pop
  let slice = remaining.slice 1 2
  let joined = slice.concat clone
  joined := joined.truncate 4
  let sum = 0
  for value in joined:
    sum := sum + value.to_u32
  let r0 = if remaining.length > 0 then remaining[0].to_u32 else 0
  let c0 = if clone.length > 0 then clone[0].to_u32 else 0
  return #[spec, last.to_u32, r0, c0, joined.length, sum]
"#,
        "storage",
        Unit,
        &[454, 255, 1, 1, 4, 8],
    );
}

#[test]
fn wide_arrays_and_mixed_records_survive_fork_rollback() {
    expect_array(
        r#"
type Row = { a: U8, b: U64, c: F64, d: I32 }
type Mixed is data = $Empty | $Row Row | $Box {
  a: U8, b: U64, c: F64, d: I32, e: U8, f: U64, g: F64, h: I64, i: U32,
  j: U8, k: U64, l: F64, m: I32, n: U8, o: U64, p: F64, q: I64
}
io storage (): #[U32] =>
  let us: #[U64] = #[0x100000001, 0x200000002]
  let ss: #[I64] = #[-4294967297, -4294967298]
  let fs: #[F64] = #[1.25, 2.5]
  let rows: #[Row] = #[{a: 7, b: 0x100000999, c: 3.25, d: -8}]
  let boxes: #[Mixed] = #[$Box {a: 1, b: 0x200000003, c: 0.5, d: -4, e: 5, f: 0x300000004, g: 5.5, h: -9, i: 17, j: 0, k: 0, l: 0.0, m: 0, n: 0, o: 0, p: 0.0, q: 0}]
  let spec = fork us, ss, fs, rows, boxes:
    us[0] := 0x500000006
    ss[0] := -11
    fs[1] := 7.0
    rows[0].c := 9.0
    boxes[0] := $Empty
    return (us[0] >> 32).to_u32 + ss[0].to_u32 + fs[1].to_u32 + rows[0].c.to_u32
  let row = rows[0]
  let boxed = case boxes[0] of
    $Box {b, g, i} => (b >> 32).to_u32 + g.to_u32 + i
    _ => 0
  let plus = func () => return us[1] + row.b
  return #[spec, (us[0] >> 32).to_u32, ss[1].to_u32, fs[1].to_u32, row.a.to_u32,
    (row.b >> 32).to_u32, row.c.to_u32, row.d.to_u32, boxed, (plus () >> 32).to_u32]
"#,
        "storage",
        Unit,
        &[10, 1, 0xfffffffe, 2, 7, 1, 3, 0xfffffff8, 24, 3],
    );
}

#[test]
fn conversions_cover_every_source_and_destination_type() {
    let types = ["U8", "U32", "I32", "U64", "I64", "F32", "F64"];
    let literal = |ty: &str| if ty.starts_with('F') { "237.0" } else { "237" };
    let mut bindings = String::new();
    let mut checks = Vec::new();
    for src in types {
        let lower = src.to_lowercase();
        writeln!(bindings, "  let {lower}: {src} = {}", literal(src)).unwrap();
        for dst in types {
            checks.push(format!(
                "{dst}.eq {lower}.to_{} {}",
                dst.to_lowercase(),
                literal(dst)
            ));
        }
    }
    checks.extend(
        [
            "U8.from u64 == 237",
            "I32.from u8 == 237",
            "U64.from i32 == 237",
            "I64.from u32 == 237",
            "F64.from f32 == 237.0",
            "narrowed == 255",
            "negative.to_u64 == 0xffffffffffffffff",
            "negative.to_i64 == -1",
            "negative.to_u32 == 0xffffffff",
            "maximum.to_i32 == -1",
            "maximum.to_i64 == 4294967295",
            "wide.to_i64 == -1",
            "wide.to_u32 == 0xffffffff",
            "wide.to_i32 == -1",
            "wide.to_u8 == 255",
            "wide.to_f64 == 18446744073709551616.0",
            "negative64.to_f64 == -4294967297.0",
            "negative64.to_f32 == -4294967296.0",
            "big.to_u8 == 255",
            "f32big.to_u8 == 255",
            "f32low.to_u8 == 0",
            "neg.to_u8 == 0",
            "nan.to_u8 == 0",
            "f32nan.to_u8 == 0",
            "neg.to_i32 == -2147483648",
            "big.to_i32 == 2147483647",
            "neg.to_i64 == -9223372036854775808",
            "big.to_i64 == 9223372036854775807",
            "big.to_u64 == 0xffffffffffffffff",
            "neg.to_u64 == 0",
            "big.to_u32 == 0xffffffff",
            "nan.to_i64 == 0",
            "f32nan.to_i32 == 0",
        ]
        .map(str::to_owned),
    );
    let source = "\nio conversions (): #[U32] =>\n".to_owned()
        + &bindings
        + r#"
  let negative: I32 = -1
  let negative64: I64 = -4294967297
  let maximum: U32 = 0xffffffff
  let wide: U64 = 0xffffffffffffffff
  let narrowed = maximum.to_u8
  let big: F64 = 1e40
  let neg: F64 = -1e40
  let f32big: F32 = 300.0
  let f32low: F32 = -5.0
  let nan = F64.from_bits 0x7ff8000000000001
  let f32nan = F32.from_bits 0x7fc00001
  return @CHECKS@
"#;
    check_flags(&source, "conversions", &checks);
}

#[test]
fn splitmix_and_base_2_30_multiply_add_divide_match_wide_reference() {
    let step = |mut z: u64| {
        z = (z ^ (z >> 30)).wrapping_mul(0xbf58476d1ce4e5b9);
        z = (z ^ (z >> 27)).wrapping_mul(0x94d049bb133111eb);
        z ^ (z >> 31)
    };
    let limbs = [0x3fffffff, 0x31002345, 0x2edcba98, 321];
    // Keep the 150-bit reference as five base-2^30 limbs. Each local product
    // and each long-division numerator fits in u64.
    let mut product = [0; 5];
    let mut carry = 17u64;
    for (slot, &limb) in product.iter_mut().zip(&limbs) {
        carry += limb as u64 * 0x3fffffef;
        *slot = carry & ((1 << 30) - 1);
        carry >>= 30;
    }
    product[4] = carry;
    let divisor = 0x3ffffffd;
    let mut remainder = 0;
    for limb in product.iter_mut().rev() {
        let numerator = (remainder << 30) | *limb;
        *limb = numerator / divisor;
        remainder = numerator % divisor;
    }
    let expected_limbs = words(std::iter::once(remainder as u32).chain(product.map(|x| x as u32)));
    compile_and_run(
        r#"
func mix (input: U64): U64 =>
  let a = (input ^ (input >> 30)) * 0xbf58476d1ce4e5b9
  let b = (a ^ (a >> 27)) * 0x94d049bb133111eb
  return b ^ (b >> 31)
io splitmix (seed: U32): #[U32] =>
  let state = seed.to_u64
  let output = @array.fill 16 0
  for i in 0..8:
    state := state + 0x9e3779b97f4a7c15
    let value = mix state
    output[2 * i] := value.to_u32
    output[2 * i + 1] := (value >> 32).to_u32
  return output
io limbs (): #[U32] =>
  let base: U64 = 1073741824
  let multiplier: U64 = 0x3fffffef
  let divisor: U64 = 0x3ffffffd
  let a: #[U64] = #[0x3fffffff, 0x31002345, 0x2edcba98, 321, 0]
  let carry: U64 = 17
  for i in 0..4:
    let v = a[i] * multiplier + carry
    a[i] := v % base
    carry := v / base
  a[4] := carry
  let rem: U64 = 0
  for i in 0..5:
    let index = 4 - i
    let v = rem * base + a[index]
    a[index] := v / divisor
    rem := v % divisor
  return #[rem.to_u32, a[0].to_u32, a[1].to_u32, a[2].to_u32, a[3].to_u32, a[4].to_u32]
"#,
        &BuildOptions::default(),
        |guest, _| {
            let seed = 0xfedcba98u32;
            let expected = (1..=8u64).flat_map(|i| {
                let value = step(u64::from(seed).wrapping_add(i.wrapping_mul(0x9e3779b97f4a7c15)));
                [value as u32, (value >> 32) as u32]
            });
            assert_eq!(call(guest, "splitmix", U32(seed)), words(expected));
            assert_eq!(call(guest, "limbs", Unit), expected_limbs);
        },
    );
}

#[test]
fn staging_preserves_wide_bits_signedness_and_nans() {
    expect_array(
        r#"
func calculate (): (U64, I64, F64) =>
  let nan = F64.from_bits 0xfff8000000000001
  let result: U64 = (U64.mul 0xffffffff 0xffffffff) >> 32
  let negative: I64 = -4294967297
  return (result, negative >> 32, F64.ceil nan)
const staged = #run (calculate ())
io values (): #[U32] =>
  let (a, b, c) = staged
  let d = (F64.to_bits c) >> 32
  return #[a.to_u32, b.to_u32, d.to_u32]
"#,
        "values",
        Unit,
        &[0xfffffffe, 0xfffffffe, 0x7ff80000],
    );
}

#[test]
fn wide_literals_survive_dependency_bundles_and_retained_edits() {
    let source = r#"func mix (x: U64): U64 => x ^ 0x100000001
func offset (x: F64): F64 => x + 1e-15
"#;
    let (project, mut cold) = open_project(
        [
            (
                "main.sq",
                r#"import {mix, offset} from "./wide"
io evaluate (x: U32): #[U32] =>
  let bits = F64.to_bits (offset 1.0)
  let out = mix x.to_u64
  return #[out.to_u32, (out >> 32).to_u32, bits.to_u32, (bits >> 32).to_u32]
"#,
            ),
            ("wide.sq", source),
        ],
        BuildOptions {
            std_root: None,
            ..BuildOptions::default()
        },
    );
    let bundle = project.path().join("wide.sqdep");
    dependency_bundle(
        cold.entry(),
        &bundle,
        &["--prelude", std_root().join("prelude.sq").to_str().unwrap()],
    );
    let mut retained = project
        .open(
            "main.sq",
            BuildOptions {
                dependencies: Some(bundle),
                ..BuildOptions {
                    std_root: None,
                    ..BuildOptions::default()
                }
            },
        )
        .unwrap();
    let initial = retained.build().unwrap();
    assert!(stat(&initial, "cachedModules") > 0);
    assert_eq!(initial.wasm(), cold.build().unwrap().wasm());
    let edit = source.replace("0x100000001", "0x200000001");
    let files = [("wide.sq", edit.as_str())];
    let edited = overlay(&mut retained, &files);
    assert_eq!(edited.wasm(), overlay(&mut cold, &files).wasm());
    for (build, high) in [(initial, 1), (edited, 2)] {
        assert_eq!(
            call(&mut guest(&build), "evaluate", U32(7)),
            words([6, high, 5, 0x3ff00000])
        );
    }
}

#[test]
fn deferred_numeric_widths_follow_downstream_uses() {
    expect_array(
        r#"
type I32Point = { x: I32, y: I32 }

func sum_u64 (xs: #[U64]): U64 => do:
  let acc = 0
  for v in xs:
    acc := acc + v
  return acc

func chained_i64 (): I64 => do:
  let a = 0
  let b = a + 1
  let c = b + 2
  return c

func add_from_return z: U64 => 1 + z

func takes_point (p: I32Point): I32 => p.x + p.y

func neg_default (): I32 => do:
  let x = -1
  let y = if true then 0 else -1
  return x + y

func neg_i64 (x: I64): I64 => do:
  let base = -1
  return base + x

func float_downstream (x: F64): F64 => do:
  let a = -1.5
  let b = 2.0
  return a + b + x

func array_push_u64 (x: U64): U64 => do:
  let a = #[0, 1]
  a := a.push x
  return a.at 2

func array_tail_u8 (x: U8): U8 => do:
  let a = #[0, 1, x]
  return a.at 0 + a.at 1 + a.at 2

func char_u32 (): U32 => do:
  let c = 'a'
  return c + 1u32

func match_then_u8 x => do:
  let tag = case x of
    0 => 10u32
    1 => 20u32
    _ => 30u32
  let _ = x + 1u8
  return tag

io check (): #[U32] => do:
  let p = { x: -3, y: 10 }
  let r0 = (sum_u64 #[10, 20, 0x100000000]).to_u32
  let r1 = (chained_i64 ()).to_u32
  let r2 = (add_from_return 41).to_u32
  let r3 = (takes_point p).to_u32
  let r4 = (neg_default () + 10).to_u32
  let r5 = (neg_i64 50).to_u32
  let r6 = (float_downstream 3.5).to_u32
  let r7 = (array_push_u64 99).to_u32
  let r8 = (array_tail_u8 5).to_u32
  let r9 = char_u32 ()
  let r10 = match_then_u8 1
  return #[r0, r1, r2, r3, r4, r5, r6, r7, r8, r9, r10]
"#,
        "check",
        Unit,
        &[30, 3, 42, 7, 9, 49, 4, 99, 6, 98, 20],
    );
    for (source, code) in [
        (
            "io bad (): Bool => do:\n  let x = 0\n  return x",
            "type_mismatch",
        ),
        (
            "io bad (c: Bool): U32 => do:\n  let x = 0\n  let y = 1.5\n  return if c then x else y",
            "type_mismatch",
        ),
        (
            "io bad (): U8 => do:\n  let x = 256\n  return x + 1u8",
            "integer_range",
        ),
        (
            "io bad (): U32 => do:\n  let x = -1\n  return x + 1u32",
            "invalid_operator",
        ),
    ] {
        compile_expected_failure(source, code);
    }
}
