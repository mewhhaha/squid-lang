use super::helpers::{guest, lanes, session};
use squid_cli::project_client::{BuildOptions, BuildResult};
use squid_cli::test_harness::{AbiValue, compile_expected_failure, compile_source};
use std::fmt::Write as _;
use wtime_runtime::{ErrorKind, External, Value};

const SIMD: &str = "import * as simd from \"std/simd\"\n";
const NAN: u32 = 0x7fc00000;

fn bits(value: f32) -> u32 {
    if value.is_nan() { NAN } else { value.to_bits() }
}

#[derive(Clone, Copy)]
struct Inputs {
    a: [u32; 4],
    b: [u32; 4],
    c: [u32; 4],
}

impl Inputs {
    fn each(self, op: impl Fn(u32, u32, u32) -> u32) -> [u32; 4] {
        std::array::from_fn(|i| op(self.a[i], self.b[i], self.c[i]))
    }

    fn each_float(self, op: impl Fn(f32, f32, f32) -> f32) -> [u32; 4] {
        self.each(|a, b, c| bits(op(f32::from_bits(a), f32::from_bits(b), f32::from_bits(c))))
    }

    fn packet(self) -> [u32; 12] {
        let [a0, a1, a2, a3] = self.a;
        let [b0, b1, b2, b3] = self.b;
        let [c0, c1, c2, c3] = self.c;
        [a0, a1, a2, a3, b0, b1, b2, b3, c0, c1, c2, c3]
    }
}

type Oracle = Box<dyn Fn(Inputs) -> [u32; 4]>;
type Law = (String, String, Oracle);

fn arithmetic() -> Vec<Law> {
    let mut laws: Vec<Law> = Vec::new();
    macro_rules! law {
        ($name:expr, $expr:expr, $oracle:expr) => {
            laws.push(($name.into(), $expr.into(), Box::new($oracle)));
        };
    }
    macro_rules! float {
        ($name:ident, $args:literal, $op:expr) => {
            law!(
                stringify!($name),
                concat!("simd.f32_bits (simd.", stringify!($name), " ", $args, ")"),
                |i| i.each_float($op)
            );
        };
    }
    macro_rules! int {
        ($name:ident, $args:literal, $op:expr) => {
            law!(
                stringify!($name),
                concat!("simd.", stringify!($name), " ", $args),
                |i| i.each($op)
            );
        };
    }
    // Keep the scalar arithmetic independent of the Wasm lanes.
    float!(f32_add, "af bf", |a, b, _| a + b);
    float!(f32_sub, "af bf", |a, b, _| a - b);
    float!(f32_mul, "af bf", |a, b, _| a * b);
    float!(f32_div, "af bf", |a, b, _| a / b);
    law!("f32_abs", "simd.f32_bits (simd.f32_abs af)", |i| i
        .each(|a, _, _| a & 0x7fffffff));
    law!("f32_neg", "simd.f32_bits (simd.f32_neg af)", |i| i
        .each(|a, _, _| a ^ 0x80000000));
    float!(f32_sqrt, "af", |a, _, _| a.sqrt());
    float!(f32_ceil, "af", |a, _, _| a.ceil());
    float!(f32_floor, "af", |a, _, _| a.floor());
    float!(f32_trunc, "af", |a, _, _| a.trunc());
    law!("f32_min", "simd.f32_bits (simd.f32_min af bf)", |i| i.each(
        |a, b, _| if f32::from_bits(a) < f32::from_bits(b) {
            a
        } else {
            b
        }
    ));
    law!("f32_max", "simd.f32_bits (simd.f32_max af bf)", |i| i.each(
        |a, b, _| if f32::from_bits(a) > f32::from_bits(b) {
            a
        } else {
            b
        }
    ));
    float!(f32_relaxed_madd, "af bf cf", |a, b, c| (a * b) + c);
    float!(f32_relaxed_nmadd, "af bf cf", |a, b, c| c - (a * b));
    int!(to_u32, "af", |a, _, _| f32::from_bits(a) as u32);
    int!(to_u32_signed, "af", |a, _, _| (f32::from_bits(a) as i32)
        as u32);
    law!("to_f32", "simd.f32_bits (simd.to_f32 a)", |i| i
        .a
        .map(|a| bits(a as f32)));
    law!(
        "to_f32_signed",
        "simd.f32_bits (simd.to_f32_signed a)",
        |i| i.a.map(|a| bits(a as i32 as f32))
    );
    law!("f32_bits", "simd.f32_bits af", |i| i.a);
    law!(
        "f32_from_bits",
        "@simd.f32x4.bits (simd.f32_from_bits a)",
        |i| i.a
    );
    law!(
        "f32_splat",
        "simd.f32_bits (simd.f32_splat lane_f)",
        |i| [i.a[0]; 4]
    );
    law!("u32_splat", "simd.u32_splat lane_u", |i| [i.a[0]; 4]);
    int!(u32_add, "a b", |a, b, _| a.wrapping_add(b));
    int!(u32_sub, "a b", |a, b, _| a.wrapping_sub(b));
    int!(u32_mul, "a b", |a, b, _| a.wrapping_mul(b));
    int!(u32_and, "a b", |a, b, _| a & b);
    int!(u32_or, "a b", |a, b, _| a | b);
    int!(u32_xor, "a b", |a, b, _| a ^ b);
    int!(u32_not, "a", |a, _, _| !a);
    int!(u32_andnot, "a b", |a, b, _| a & !b);
    int!(u32_min, "a b", |a, b, _| a.min(b));
    int!(u32_max, "a b", |a, b, _| a.max(b));
    int!(u32_min_signed, "a b", |a, b, _| (a as i32).min(b as i32)
        as u32);
    int!(u32_max_signed, "a b", |a, b, _| (a as i32).max(b as i32)
        as u32);
    int!(
        u32_div,
        "a (simd.u32_or b (simd.u32_splat 1))",
        |a, b, _| a / (b | 1)
    );
    law!("u32_shl", "simd.u32_shl lane_u b", |i| i
        .b
        .map(|b| b.wrapping_shl(i.a[0])));
    law!("u32_shr", "simd.u32_shr lane_u b", |i| i
        .b
        .map(|b| b.wrapping_shr(i.a[0])));
    law!("u32_sar", "simd.u32_sar lane_u b", |i| i
        .b
        .map(|b| (b as i32).wrapping_shr(i.a[0]) as u32));
    law!(
        "f32_select",
        "simd.f32_bits (simd.f32_select c af bf)",
        |i| i.each(|a, b, c| (a & c) | (b & !c))
    );
    int!(u32_select, "c a b", |a, b, c| (a & c) | (b & !c));
    let shuffle = |i: Inputs| [i.b[3], i.a[0], i.b[1], i.a[2]];
    law!(
        "f32_shuffle",
        "simd.f32_bits (simd.f32_shuffle (7, 0, 5, 2) af bf)",
        shuffle
    );
    law!("u32_shuffle", "simd.u32_shuffle (7, 0, 5, 2) a b", shuffle);
    let swizzle = |i: Inputs| [i.a[3], i.a[0], i.a[0], i.a[1]];
    law!(
        "f32_swizzle",
        "simd.f32_bits (simd.f32_swizzle (3, 0, 0, 1) af)",
        swizzle
    );
    law!("u32_swizzle", "simd.u32_swizzle (3, 0, 0, 1) a", swizzle);
    law!(
        "f32_broadcast",
        "simd.f32_bits (simd.f32_broadcast 2 af)",
        |i| [i.a[2]; 4]
    );
    law!("u32_broadcast", "simd.u32_broadcast 2 a", |i| [i.a[2]; 4]);
    law!(
        "dynamic_broadcast",
        "@simd.u32x4.broadcast b lane_u",
        |i| [i.b.get(i.a[0] as usize).copied().unwrap_or(i.b[0]); 4]
    );
    law!(
        "chain_nan",
        "simd.f32_bits (simd.f32_add (simd.f32_mul af bf) cf)",
        |i| i.each_float(|a, b, c| (a * b) + c)
    );
    macro_rules! compares {
        ($name:literal, $op:tt $(, $signed:ident)?) => {{
            let name = concat!("f32_", $name);
            laws.push((name.into(), format!("simd.{name} af bf"), Box::new(|i| i.each(|a,b,_| {
                mask(f32::from_bits(a) $op f32::from_bits(b))
            }))));
            let name = concat!("u32_", $name);
            laws.push((name.into(), format!("simd.{name} a b"), Box::new(|i| i.each(|a,b,_| mask(a $op b)))));
            $(let name = stringify!($signed);
            laws.push((name.into(), format!("simd.{name} a b"), Box::new(|i| i.each(|a,b,_| mask((a as i32) $op (b as i32))))));)?
        }};
    }
    compares!("eq", ==);
    compares!("ne", !=);
    compares!("lt", <, u32_lt_signed);
    compares!("le", <=, u32_le_signed);
    compares!("gt", >, u32_gt_signed);
    compares!("ge", >=, u32_ge_signed);
    laws
}

fn mask(truth: bool) -> u32 {
    if truth { u32::MAX } else { 0 }
}

fn compile(source: &str) -> BuildResult {
    let result = compile_source(source, &BuildOptions::default()).unwrap();
    result.assert_ok().assert_no_memory_leak();
    result
}

#[test]
fn arithmetic_masks_conversions_and_permutations_preserve_lane_bits() {
    let prologue = r###"
  let a = simd.load 0 input
  let b = simd.load 4 input
  let c = simd.load 8 input
  let af = simd.f32_from_bits a
  let bf = simd.f32_from_bits b
  let cf = simd.f32_from_bits c
  let (lane_u, _, _, _) = a
  let (lane_f, _, _, _) = af"###;
    let reductions = r###"
io reductions (input: #[U32]): #[U32] =>${prologue}
  let any = if simd.any_true a then 1 else 0
  let all = if simd.all_true a then 1 else 0
  let (sum, pair, dot, dot3) = simd.f32_bits (simd.f32_sum af, simd.f32_sum_pairwise af, simd.f32_dot af bf, simd.f32_dot3 af bf)
  return #[any, all, sum, pair, dot, dot3, simd.u32_sum a]
"###.replace("${prologue}", prologue);
    let laws = arithmetic();
    let mut source = SIMD.to_string();
    for (name, expression, _) in &laws {
        writeln!(source, "io check_{name} (input: #[U32]): #[U32] =>{prologue}\n  return simd.store 0 ({expression}) (@array.fill 4 0)").unwrap();
    }
    source.push_str(&reductions);
    let mut guest = guest(&compile(&source));
    let datasets = [
        Inputs {
            a: [0, 0x80000000, 0x7fc12345, 0x40f00000],
            b: [0x80000000, 0, 0x40000000, 0xffc54321],
            c: [0xaaaaaaaa, 0x55555555, u32::MAX, 0],
        },
        Inputs {
            a: [0xff800000, 0x7f800000, 0xc0600000, 0xff812345],
            b: [0x7f800000, 0x7f800000, 0, 0x80000000],
            c: [0, 0x7fc0beef, 0x40800000, 0x80000000],
        },
        Inputs {
            a: [0x4f800000, 0xcf000001, 0x4f7fffff, 0xbf000000],
            b: [0x3f800000, 0x40000000, 0xc0000000, 0x3e800000],
            c: [7, 0x80330011, u32::MAX, 0x10000000],
        },
        Inputs {
            a: [35, 1, 0x80000000, u32::MAX],
            b: [0x80000001, 1, u32::MAX, 0x7fffffff],
            c: [1, 2, 3, 4],
        },
        Inputs {
            a: [2, 0, 0, 0],
            b: [1, 2, 3, 4],
            c: [0; 4],
        },
        Inputs {
            a: [0; 4],
            b: [1, 2, 3, 4],
            c: [0; 4],
        },
    ];
    for (dataset, input) in datasets.into_iter().enumerate() {
        let packet = input.packet();
        for (name, _, expected) in &laws {
            assert_eq!(
                lanes(&mut guest, &format!("check_{name}"), packet),
                expected(input),
                "{name}, dataset {dataset}"
            );
        }
        let [x, y, z, w] = input.a.map(f32::from_bits);
        let [p, q, r, s] =
            std::array::from_fn(|i| f32::from_bits(input.a[i]) * f32::from_bits(input.b[i]));
        assert_eq!(
            lanes(&mut guest, "reductions", packet),
            [
                u32::from(input.a.iter().any(|&v| v != 0)),
                u32::from(input.a.iter().all(|&v| v != 0)),
                bits(((x + y) + z) + w),
                bits((x + y) + (z + w)),
                bits(((p + q) + r) + s),
                bits((p + q) + r),
                input.a.into_iter().fold(0, u32::wrapping_add),
            ]
        );
    }
}

#[test]
fn bounds_immutable_pools_bool_fallback_and_fork_rollback() {
    let mut guest = guest(&compile(
        &r###"${importSimd}
const table: #[U32] = #[10, 20, 30, 40, 50]
io load (index: U32): #[U32] =>
  let lanes = @simd.load table index
  return simd.store 0 lanes (@array.fill 4 0)
io store (index: U32): #[U32] =>
  let owned = @copy table
  return @simd.store owned index (91, 92, 93, 94)
io short (length: U32): #[F32] =>
  let input = @array.fill length 1.5
  let lanes = simd.load 0 input
  return simd.store 0 lanes input
io store_short (length: U32): #[F32] =>
  let input = @array.fill length 1.5
  return simd.store 0 (simd.f32_splat 2.5) input
io speculate (x: U32): #[U32] =>
  let dst = @copy table
  let seen = fork dst:
    dst := @simd.store dst 1 (simd.u32_splat x)
    return dst[4]
  return #[seen, dst[0], dst[1], dst[2], dst[3], dst[4]]
io bool_fallback (_: Unit): #[U32] =>
  let src = #[false, true, false, true, true, false]
  let a = @simd.load src 1
  src := @simd.store src 2 a
  return #[if src[0] then 1 else 0, if src[1] then 1 else 0,
    if src[2] then 1 else 0, if src[3] then 1 else 0,
    if src[4] then 1 else 0, if src[5] then 1 else 0]
"###
        .replace("${importSimd}", SIMD),
    ));
    for index in [2, 0xfffffffc, 0xfffffffd, 0xfffffffe, u32::MAX] {
        for name in ["load", "store"] {
            guest.call_expect_trap(name, AbiValue::U32(index));
        }
    }
    for length in 0..4 {
        for name in ["short", "store_short"] {
            guest.call_expect_trap(name, AbiValue::U32(length));
        }
    }
    assert_eq!(lanes(&mut guest, "load", 1), [20, 30, 40, 50]);
    assert_eq!(lanes(&mut guest, "store", 1), [10, 91, 92, 93, 94]);
    assert_eq!(lanes(&mut guest, "short", 4), [bits(1.5); 4]);
    assert_eq!(lanes(&mut guest, "store_short", 4), [bits(2.5); 4]);
    assert_eq!(lanes(&mut guest, "speculate", 99), [99, 10, 20, 30, 40, 50]);
    assert_eq!(lanes(&mut guest, "bool_fallback", ()), [0, 1, 1, 0, 1, 1]);
    compile_expected_failure(
        r#"
const table: #[U32] = #[10, 20, 30, 40]
io write (_: Unit): #[U32] => @simd.store table 0 (9, 8, 7, 6)
"#,
        "aliased_update",
    );
}

#[test]
fn vector_store_traps_on_static_owner_descriptor() {
    let result = compile(
        &r###"${importSimd}
func init (seed: U32): #[U32] => #[seed, 123, 456, 789]
func step (state: own #[U32]) -> (x: U32): (#[U32], U32) =>
  state := simd.store 0 (simd.u32_splat x) state
  let result = if state.length > 3 then state[3] else 0
  return (state, result)
#process const vector_pool: Process [U32, U32, U32] = { init: init, step: step }
io expose_memory (_: Unit): #[U32] => #[0]
"###
        .replace("${importSimd}", SIMD),
    );
    let mut normal = guest(&result);
    normal
        .call("squid:proc_init:vector_pool", AbiValue::U32(77))
        .unwrap();
    assert_eq!(
        normal
            .call("squid:proc_step:vector_pool", AbiValue::U32(99))
            .unwrap(),
        AbiValue::U32(99)
    );

    let mut guest = guest(&result);
    let runtime = &mut guest.runtime;
    runtime
        .invoke_raw("squid:proc_init:vector_pool", &[Value::I32(77)])
        .unwrap();
    let External::Memory(memory) = runtime
        .instance
        .export(&runtime.store, "squid:memory")
        .unwrap()
    else {
        panic!("missing guest memory")
    };
    let read = |runtime: &squid_cli::wasm_abi::WtimeInstance, at: u64| {
        u32::from_le_bytes(
            runtime
                .store
                .read_memory(memory, at, 4)
                .unwrap()
                .try_into()
                .unwrap(),
        )
    };
    let initial = [77, 123, 456, 789];
    let flag_mask = 0xc0000000;
    let owner = (192..256)
        .filter_map(|block| {
            let base = u64::from(read(runtime, 1024 + block * 4));
            (base != 0).then_some(base)
        })
        .flat_map(|base| (0..256).map(move |i| base + i * 16))
        .find(|&entry| {
            read(runtime, entry + 4) == 4
                && read(runtime, entry + 8) & flag_mask != 0
                && initial.iter().enumerate().all(|(lane, &value)| {
                    read(runtime, u64::from(read(runtime, entry)) + lane as u64 * 4) == value
                })
        })
        .expect("persistent state owner");
    let capacity = (read(runtime, owner + 8) & 0x3fffffff) | 0x40000000;
    runtime
        .store
        .write_memory(memory, owner + 8, &capacity.to_le_bytes())
        .unwrap();
    let External::Func(step) = runtime
        .instance
        .export(&runtime.store, "squid:proc_step:vector_pool")
        .unwrap()
    else {
        panic!("missing vector pool step");
    };
    let trap = runtime.store.invoke(step, &[Value::I32(99)]).unwrap_err();
    assert_eq!(trap.kind, ErrorKind::Trap, "{trap}");
    assert!(trap.message.contains("unreachable"), "{trap}");
    assert_eq!(
        std::array::from_fn(|i| read(runtime, u64::from(read(runtime, owner)) + i as u64 * 4)),
        initial
    );
}

#[test]
fn vector_shadows_across_control_flow_and_closures() {
    let mut guest = guest(&compile(&r###"${importSimd}
io flow (count: U32): #[U32] =>
  let base = simd.load 0 #[2, 3, 5, 7]
  let before: U32 = 0
  if count == 0:
    let (first, _, _, _) = base
    before := first
  else:
    let (_, second, _, _) = base
    before := second
  let (_, _, third, _) = base
  let carry = if count == 0 then simd.u32_mul base (simd.u32_splat 2) else simd.u32_add base (simd.u32_splat 11)
  for i in 0 .. count:
    let next = simd.u32_add carry (simd.u32_splat i)
    let (a, b, c, d) = next
    carry := if i % 2 == 0 then (d, c, b, a) else simd.u32_xor next (simd.u32_splat 3)
  let selected = case count of
    0 => simd.u32_sub carry base
    _ => simd.u32_mul carry base
  let closure = func (n: U32) => simd.u32_add selected (simd.u32_splat n)
  let (a, b, c, d) = closure third
  return #[before, third, a, b, c, d]
"###.replace("${importSimd}", SIMD)));
    for count in [0, 1, 2, 7] {
        let base = [2, 3, 5, 7];
        let mut carry = base.map(|v| if count == 0 { v * 2 } else { v + 11 });
        for i in 0..count {
            carry = carry.map(|v| v + i);
            if i % 2 == 0 {
                carry.reverse();
            } else {
                carry = carry.map(|v| v ^ 3);
            }
        }
        let mut expected = vec![if count == 0 { 2 } else { 3 }, 5];
        expected.extend(
            carry
                .into_iter()
                .zip(base)
                .map(|(v, b)| 5 + if count == 0 { v - b } else { v * b }),
        );
        assert_eq!(lanes(&mut guest, "flow", count), expected);
    }
}

#[test]
fn load_mul_add_store_loop_stays_in_vector_locals() {
    let built = compile(
        &r###"${importSimd}
io chain (input: #[F32]): #[F32] =>
  let dst = @array.fill input.length 0.0
  let scale = simd.f32_splat 0.5
  let offset = simd.f32_splat 2.25
  for block in 0 .. input.length / 4:
    let i = block * 4
    let product = simd.load i input
    dst := simd.store i (simd.f32_add (simd.f32_mul product scale) offset) dst
  return dst
"###
        .replace("${importSimd}", SIMD),
    );
    let mut guest = guest(&built);
    let input = [
        1.0,
        2.0,
        -3.0,
        4.0,
        -0.0,
        6.0,
        f32::INFINITY,
        f32::NEG_INFINITY,
    ];
    assert_eq!(
        lanes(
            &mut guest,
            "chain",
            AbiValue::Array(input.map(AbiValue::F32).to_vec())
        ),
        input.map(|v| bits(v * 0.5 + 2.25))
    );
    let wat = super::helpers::disassemble(built.wasm());
    let kernel = wat
        .split("\n  (func ")
        .find(|body| body.contains("f32x4.mul"))
        .unwrap();
    let after_loop = kernel
        .split_once("\n      loop")
        .map(|(_, body)| body)
        .or_else(|| kernel.split_once(" loop").map(|(_, body)| body))
        .unwrap();
    let (hot, _) = after_loop.split_once("v128.store").unwrap();
    let (_, after_load) = hot.split_once("v128.load").unwrap();
    let (_, after_mul) = after_load.split_once("f32x4.mul").unwrap();
    assert!(after_mul.contains("f32x4.add"));
    assert!(
        !kernel.contains("extract_lane")
            && !kernel.contains("replace_lane")
            && !kernel.contains("call_indirect")
    );
    assert!(!hot.split_whitespace().any(|token| token == "call"));
    assert_eq!(
        kernel.matches("v128.bitselect").count(),
        1,
        "canonicalize add, elide multiply"
    );
}

#[test]
fn repeated_lane_pair_reuses_one_pack_and_extracts_only_the_result() {
    let built = compile(
        &r###"${importSimd}
io combine (input: #[U32]): #[U32] =>
  let pair = ((input.at 0).to_u64, (input.at 1).to_u64)
  let swap = simd.u8x16 #[8u8, 9u8, 10u8, 11u8, 12u8, 13u8, 14u8, 15u8, 0u8, 1u8, 2u8, 3u8, 4u8, 5u8, 6u8, 7u8]
  let flipped = simd.u8_shuffle swap pair pair
  let (sum, _) = simd.u64_add pair flipped
  return #[sum.to_u32]
"###
        .replace("${importSimd}", SIMD),
    );
    assert_eq!(lanes(&mut guest(&built), "combine", [11, 22, 33, 44]), [33]);
    let wat = super::helpers::disassemble(built.wasm());
    let kernel = wat
        .split("\n  (func ")
        .find(|body| body.contains("i8x16.shuffle"))
        .unwrap();
    assert_eq!(kernel.matches("i64x2.replace_lane").count(), 1);
    assert_eq!(kernel.matches("i64x2.extract_lane").count(), 1);
    assert!(
        !kernel.contains("v128.const"),
        "mask is already an immediate"
    );
}

#[test]
fn byte_shuffles_after_scalar_fact_table_fills() {
    let padding = (0..40)
        .map(|i| i.to_string())
        .collect::<Vec<_>>()
        .join(", ");
    let built = compile(
        &r###"${importSimd}
io permute (input: #[U32]): #[U32] =>
  let pad = #[${padding}]
  let value = simd.load 0 input
  let reversed = simd.u32_swizzle (3, 2, 1, 0) value
  let mixed = @simd.u32x4.shuffle (7, 0, 6, 1) (value, reversed)
  return simd.store pad[0] mixed (@array.fill 4 0)
"###
        .replace("${importSimd}", SIMD)
        .replace("${padding}", &padding),
    );
    assert_eq!(
        lanes(&mut guest(&built), "permute", [11, 22, 33, 44]),
        [11, 11, 22, 22]
    );
    assert_eq!(
        super::helpers::disassemble(built.wasm())
            .matches("i8x16.shuffle")
            .count(),
        2
    );
}

#[test]
fn opt_in_relaxed_opcodes_canonicalize_nans() {
    let source = r###"${importSimd}
io relaxed (input: #[U32]): #[U32] =>
  let a = simd.f32_from_bits (simd.load 0 input)
  let b = simd.f32_from_bits (simd.load 4 input)
  let c = simd.f32_from_bits (simd.load 8 input)
  let out = @array.fill 8 0
  out := simd.store 0 (simd.f32_bits (simd.f32_relaxed_madd a b c)) out
  return simd.store 4 (simd.f32_bits (simd.f32_relaxed_nmadd a b c)) out
"###
    .replace("${importSimd}", SIMD);
    let built = session(
        &source,
        &BuildOptions {
            relaxed_simd: true,
            ..BuildOptions::default()
        },
    );
    let wat = super::helpers::disassemble(built.wasm());
    assert!(wat.contains("f32x4.relaxed_madd") && wat.contains("f32x4.relaxed_nmadd"));
    assert_eq!(
        lanes(
            &mut guest(&built),
            "relaxed",
            [
                NAN | 7,
                bits(f32::INFINITY),
                bits(2.0),
                bits(-4.0),
                bits(2.0),
                bits(0.0),
                bits(-3.0),
                bits(0.5),
                bits(1.0),
                bits(8.0),
                bits(10.0),
                bits(0.5),
            ]
        ),
        [
            NAN,
            NAN,
            bits(4.0),
            bits(-1.5),
            NAN,
            NAN,
            bits(16.0),
            bits(2.5)
        ]
    );
}

#[test]
fn every_shuffle_selector_matches_scalar_bytes_and_wrapping_arithmetic() {
    // A coprime stride mixes in-range and zero-fill selectors across both words.
    let mut source = SIMD.to_string();
    for block in 0..16u8 {
        let mask: [u8; 16] = std::array::from_fn(|i| (block * 16 + i as u8).wrapping_mul(17));
        let lo = u64::from_le_bytes(mask[..8].try_into().unwrap());
        let hi = u64::from_le_bytes(mask[8..].try_into().unwrap());
        writeln!(
            source,
            r#"io shuffle{block} (input: #[U32]): #[U32] =>
  let x = input.at 0
  let a = (0x0807060504030201u64, 0x100f0e0d0c0b0a09u64)
  let b = (0x1817161514131211u64, 0x201f1e1d1c1b1a19u64)
  let (l, h) = simd.u8_shuffle (0x{lo:016x}u64, 0x{hi:016x}u64) a b
  return #[l.to_u32, (l >> 32).to_u32, h.to_u32, (h >> 32).to_u32, (x * 8 + 7) & 255]"#
        )
        .unwrap();
    }
    let built = compile(&source);
    let mut vm = guest(&built);
    for block in 0..16u32 {
        let x = u32::MAX - block;
        let mut expected = Vec::new();
        for word in 0..4 {
            expected.push(u32::from_le_bytes(std::array::from_fn(|lane| {
                let selector = ((block * 16 + word * 4 + lane as u32) * 17) % 256;
                if selector < 32 { selector as u8 + 1 } else { 0 }
            })));
        }
        expected.push(x.wrapping_mul(8).wrapping_add(7) & 255);
        assert_eq!(
            lanes(&mut vm, &format!("shuffle{block}"), [x, 0, 0, 0]),
            expected
        );
    }
}
