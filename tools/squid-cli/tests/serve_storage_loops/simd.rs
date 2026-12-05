use super::helpers::*;
use squid_cli::{
    project_client::BuildOptions,
    test_harness::AbiValue::{F32, U32, Unit},
};
use std::collections::BTreeMap;

#[test]
fn explicit_simd_matches_staging_writes_and_partial_application() {
    with_cli_guest(EXPLICIT, |guest| {
        assert_eq!(number(guest, "runtime", U32(9)), 304);
        assert_eq!(guest.read_constant("staged").unwrap(), U32(304));
        assert_eq!(number(guest, "runtime", U32(u32::MAX)), 44);
        assert_eq!(number(guest, "flags", U32(5)), 10);
        assert_eq!(
            call(guest, "snapshot", U32(5)),
            words([6, 5, 15, 26, 37, 48])
        );
        for index in [1, 4, u32::MAX] {
            trap(guest.call("invalid_load", U32(index)));
            trap(guest.call("invalid_store", U32(index)));
        }
        assert_eq!(call(guest, "ordered", F32(1.0)), F32(0.0));
        assert_eq!(call(guest, "regrouped", F32(1.0)), F32(1.0));
        assert_eq!(
            call(guest, "converted", F32(2.9)),
            words([2, 0, u32::MAX, 0])
        );
        float_bits(call(guest, "floating", F32(-5.0)), &[5., 2., 3., 4.]);
    });
}

#[test]
fn automatic_simd_preserves_tails_wrapping_rounding_and_traps() {
    with_cli_guest(AUTOMATIC, |guest| {
        for count in [0, 1, 2, 3, 4, 5, 7, 8, 9, 31, 65, 4099] {
            assert_eq!(
                call(guest, "integers", U32(count)),
                words((0..count).map(|i| 17_u32.wrapping_sub(i)))
            );
            let expected: Vec<_> = (0..count)
                .map(|i| {
                    let x = i as f32 * 16777216.0;
                    (x + 1.0) - x
                })
                .collect();
            float_bits(call(guest, "floats", U32(count)), &expected);
            assert_eq!(
                call(guest, "branching", U32(count)),
                words((0..count).map(|i| if i < 3 { i } else { 0 }))
            );
        }
        assert_eq!(call(guest, "division", U32(4)), words([3, 4, 6, 12]));
        trap(guest.call("division", U32(5)));
        assert_eq!(call(guest, "captured", U32(4)), words([10, 20, 30, 40]));
        trap(guest.call("captured", U32(5)));
    });
}

#[test]
fn four_lane_loads_and_stores_check_range_and_preserve_aliases() {
    with_cli_guest(RANGES, |guest| {
        float_bits(call(guest, "edited", U32(0)), &[1., 2., 4., 6., 8., 5., 6.]);
        float_bits(
            call(guest, "edited", U32(2)),
            &[3., 1., 2., 6., 8., 10., 12.],
        );
        for index in [3, 4, 0xffff_fffd, u32::MAX] {
            trap(guest.call("edited", U32(index)));
        }
        assert_eq!(number(guest, "flags", U32(0)), 7);
        assert_eq!(number(guest, "flags", U32(1)), 0);
        trap(guest.call("flags", U32(2)));
    });
}

#[test]
fn private_simd_values_keep_lanes_through_loops_holders_and_returns() {
    with_cli_guest(PRIVATE, |guest| {
        for (name, input, result) in [
            ("accumulate", 1000, 20.),
            ("kernel", 2, 2.125),
            ("returned", 2, 22.5),
            ("held", 0, 4.),
            ("held", 3, 324.),
        ] {
            assert_eq!(call(guest, name, U32(input)), F32(result));
        }
        assert_eq!(call(guest, "mixed", U32(10)), call(guest, "mixed", U32(10)));
    });
}

#[test]
fn three_operand_simd_wrappers_select_and_fuse_lanes() {
    with_cli_guest(TERNARY, |guest| {
        assert_eq!(call(guest, "run", U32(2)), F32(84.0));
    });
}

#[test]
fn four_lanes_cross_non_inlined_calls_closures_and_recursion() {
    with_cli_guest(CROSS_CALLS, |guest| {
        for (name, input, expected) in [
            ("repro", 100, 900.),
            ("looped", 100, 997.8868),
            ("piped", 100, 997.8868),
            ("recursive", 100, 0.78125),
            ("mutual", 5, 53.352127),
            ("direct", 100, 68.74154),
            ("partial", 100, 68.74154),
            ("passed", 100, 68.74154),
        ] {
            assert_eq!(call(guest, name, U32(input)), F32(expected), "{name}");
        }
        assert_eq!(call(guest, "once", F32(2.0)), F32(70.62613));
        assert_eq!(number(guest, "hashed", U32(100)), 1213464523);
        let lanes = lane_bits(call(guest, "lanes", F32(2.0)));
        assert_eq!(
            lanes
                .into_iter()
                .map(f32::from_bits)
                .reduce(|a, b| a + b)
                .unwrap(),
            70.62613
        );
    });
}

#[test]
fn four_lane_workers_match_fresh_builds_across_retained_edits() {
    let options = BuildOptions::default();
    let (_dir, mut retained) = project(options.clone());
    retained.update("main.sq", WORKER_MAIN);
    let mut results = BTreeMap::new();
    for bias in [3, 5, 3, 3] {
        retained.update(
            "helper.sq",
            WORKER_HELPER.replace("${bias}", &bias.to_string()).replace(
                r#"${bias === 5 ? "twice" : "step"}"#,
                if bias == 5 { "twice" } else { "step" },
            ),
        );
        let built = retained.build().unwrap();
        assert_eq!(
            built.assert_ok().wasm(),
            fresh(&retained, options.clone()).assert_ok().wasm()
        );
        let result = call(&mut guest(&built), "run", U32(2));
        assert!(matches!(result, F32(_)));
        if let Some(previous) = results.insert(bias, result.clone()) {
            assert_eq!(previous, result);
        }
    }
}

#[test]
fn explicit_simd_lanes_are_bit_identical_to_scalar_kernels_and_staging() {
    with_cli_guest(KERNELS, |guest| {
        for (vector, scalar, last) in [
            ("vector_floats", "scalar_floats", 5),
            ("vector_float_masks", "scalar_float_masks", 5),
            ("vector_integers", "scalar_integers", 10),
            ("vector_shifts", "scalar_shifts", 1),
        ] {
            for op in 0..=last {
                assert_eq!(
                    lane_bits(call(guest, vector, U32(op))),
                    lane_bits(call(guest, scalar, U32(op))),
                    "{vector} operation {op}"
                );
            }
        }
        let minimum = lane_bits(call(guest, "vector_floats", U32(0)));
        assert_eq!(
            [minimum[52], minimum[4], minimum[48]],
            [0x80000000, 0x80000000, 0]
        );
        let integers = [
            0,
            1,
            2,
            31,
            32,
            33,
            0x80000000,
            u32::MAX,
            0x7fffffff,
            12345,
            64,
            5,
        ];
        let mut shifted = Vec::new();
        for i in 0..12 {
            for shift in integers {
                for k in 0..4 {
                    shifted.push(((integers[(i + k) % 12] as i32) >> (shift & 31)) as u32);
                }
            }
        }
        assert_eq!(lane_bits(call(guest, "vector_shifts", U32(2))), shifted);
        let table = lane_bits(call(guest, "float_table", U32(0)));
        assert_eq!(
            table,
            [
                0.0_f32,
                -0.0,
                1.0,
                -1.0,
                f32::from_bits(0x7fc00000),
                f32::INFINITY,
                f32::NEG_INFINITY,
                0.5,
                -0.5,
                1e-45,
                3.,
                -3.
            ]
            .map(f32::to_bits)
        );
        for (name, source) in [
            ("lane_bits", table.as_slice()),
            ("lane_floats", integers.as_slice()),
        ] {
            let expected: Vec<_> = (0..48).map(|n| source[(n / 4 + n % 4) % 12]).collect();
            assert_eq!(lane_bits(call(guest, name, U32(0))), expected);
        }
        let reductions = (0..12).flat_map(|i| {
            let lanes = [0, 1, 2, 3].map(|k| integers[(i + k) % 12]);
            [
                u32::from(lanes.iter().any(|&x| x != 0)),
                u32::from(lanes.iter().all(|&x| x != 0)),
            ]
        });
        assert_eq!(call(guest, "reductions", U32(0)), words(reductions));
        for (staged, vector, op) in [
            ("staged_floats", "vector_floats", 0),
            ("staged_masks", "vector_float_masks", 1),
            ("staged_integers", "vector_integers", 9),
            ("staged_shifts", "vector_shifts", 2),
        ] {
            assert_eq!(
                lane_bits(call(guest, staged, U32(0))),
                lane_bits(call(guest, vector, U32(op)))
            );
        }
    });
}

#[test]
fn lane_movement_dot_products_and_relaxed_multiply_add() {
    with_cli_guest(MOVEMENT, |guest| {
        float_bits(
            call(guest, "moved", F32(9.)),
            &[
                1., 4., 3., 6., 3., 2., 1., 9., 2., 2., 2., 2., 7., 7., 9., 9.,
            ],
        );
        assert_eq!(
            call(guest, "moved_words", U32(9)),
            words([9, 5, 2, 7, 1, 1, 3, 9, 9, 9, 9, 9])
        );
        assert_eq!(
            call(guest, "signed_words", Unit),
            words([
                u32::MAX,
                u32::MAX,
                0,
                0,
                u32::MAX,
                0x80000000,
                0x80000000,
                0,
                0,
                u32::MAX,
                0,
                0x7fffffff,
                4,
                3,
                2,
                2
            ])
        );
        assert_eq!(number(guest, "divide", U32(3)), 3);
        trap(guest.call("divide", U32(0)));
        float_bits(
            call(guest, "signed_floats", Unit),
            &[-1., -2147483648., 0., 2147483648.],
        );
        for name in ["signed_convert_words", "staged_signed_words"] {
            assert_eq!(
                call(guest, name, Unit),
                words([u32::MAX, 0x80000000, 0, 0x7fffffff])
            );
        }
        for seed in [0.7, -0.0, 1e-30] {
            let [dot3, vector, dot4, scalar] = lane_bits(call(guest, "dots", F32(seed)))
                .try_into()
                .unwrap();
            assert_eq!(dot3, vector);
            assert_eq!(dot4, scalar);
        }
        for (name, arg, sign) in [
            ("madd", F32(1.5), 1.),
            ("nmadd", F32(1.5), -1.),
            ("staged_negative", Unit, -1.),
        ] {
            let lanes = lane_bits(call(guest, name, arg));
            for (index, (a, b, c)) in [
                (1.5, 3., 1.),
                (1., 0.1, 0.2),
                (2., 0.5, -1.),
                (3., 0.25, 0.),
            ]
            .into_iter()
            .enumerate()
            {
                let a: f32 = a * sign;
                let fused = a.mul_add(b, c);
                let separate = a * b + c;
                let actual = f32::from_bits(lanes[index]);
                assert!(
                    actual == fused || actual == separate,
                    "{name} lane {index}: {actual}"
                );
            }
        }
    });
}

#[test]
#[ignore = "Pending the literal SIMD lane selector decision"]
fn lane_selectors_must_be_literals_at_direct_calls() {
    for body in [
        "simd.f32_sum (simd.f32_swizzle (lane, 0, 0, 0) (1.0, 2.0, 3.0, 4.0))",
        "simd.f32_sum (simd.f32_broadcast lane (1.0, 2.0, 3.0, 4.0))",
        "simd.f32_sum (simd.f32_shuffle (8, 0, 1, 2) (1.0, 2.0, 3.0, 4.0) (5.0, 6.0, 7.0, 8.0))",
        "simd.u32_sum (simd.u32_swizzle (0, 4, 1, 2) (1, 2, 3, 4)) + lane",
        "simd.f32_sum (@simd.f32x4.swizzle (lane, 1, 2, 3) (1.0, 2.0, 3.0, 4.0))",
    ] {
        reject_cli(&SELECTORS.replace("${body}", body), "simd_lane_literal");
    }
}

#[test]
fn simd_loads_obey_offset_and_end_of_borrowed_slice() {
    with_cli_guest(BORROWED, |guest| {
        assert_eq!(number(guest, "answer", U32(0)), 15);
        for index in [1, 4, 0xffff_fffe, u32::MAX] {
            trap(guest.call("answer", U32(index)));
        }
    });
}

#[test]
fn scoped_wrappers_preserve_exact_lane_bits() {
    let mut guest = run(SCOPED, BuildOptions::default());
    for b in [
        [
            0x80000000, 0x7fc01234, 0x3f800000, 0xff800000, 0, 0xffc05678, 0x7f800000, 0x40800000,
        ],
        [0, 0x80000000, 1, u32::MAX, 7, 8, 9, 10],
    ] {
        let expected = [
            b[0], b[5], b[2], b[7], b[4], b[1], b[6], b[3], b[3], b[2], b[1], b[0],
        ]
        .into_iter()
        .chain([b[0]; 4])
        .chain([b[3]; 4]);
        assert_eq!(
            call(&mut guest, "floating", floats(b.map(f32::from_bits))),
            words(expected)
        );
        let expected = [b[7], b[0], b[5], b[2], b[3], b[2], b[1], b[0]]
            .into_iter()
            .chain([b[3]; 4]);
        assert_eq!(call(&mut guest, "integers", words(b)), words(expected));
    }
}

#[test]
#[ignore = "Pending the literal SIMD lane selector decision"]
fn scoped_wrappers_require_literal_in_range_selectors() {
    let (dir, mut retained) = project(BuildOptions::default());
    dir.write("main.sq", SCOPED).unwrap();
    let initial = retained.build().unwrap();
    initial.assert_ok();
    for selection in [
        "simd.u32_shuffle (0, 8, 2, 7) lanes lanes",
        "simd.u32_swizzle (0, 4, 2, 3) lanes",
        "simd.u32_broadcast 4 lanes",
        "simd.u32_broadcast input lanes",
    ] {
        let rejected = edit(
            &mut retained,
            SCOPED_SELECTOR.replace("${selection}", selection),
        );
        assert!(!rejected.ok && rejected.wasm.is_none());
        assert_eq!(rejected.diagnostics[0].code, "simd_lane_literal");
    }
    retained.revert("main.sq");
    assert_eq!(retained.build().unwrap().assert_ok().wasm(), initial.wasm());
}

const EXPLICIT: &str = r###"
import * as simd from "std/simd"
const plus = simd.u32_add (1, 2, 3, 4)
const operation = simd.u32_mul
const calculate = func seed => return simd.u32_sum (operation (plus (seed, seed, seed, seed)) (5, 6, 7, 8))
io const runtime = func seed => return calculate seed
io const staged = calculate 9
io const flags = func seed => return simd.u32_sum (simd.u32_xor (simd.u32_and (seed, seed, seed, seed) (1, 2, 4, 8)) (1, 2, 4, 8))
io const snapshot = func seed => return do:
  let before = #[seed, seed + 1, seed + 2, seed + 3, 99]
  let after = simd.store 1 (simd.u32_add (simd.load 0 before) (10, 20, 30, 40)) before.copy
  if after.length < 5:
    break #[]
  break #[before[1], after[0], after[1], after[2], after[3], after[4]]
io const invalid_load = func index => return simd.u32_sum (simd.load index #[1, 2, 3, 4])
io const invalid_store = func index => return simd.store index (1, 2, 3, 4) #[1, 2, 3, 4]
io const ordered = func (value: F32) => return simd.f32_sum (16777216.0, value, value, -16777216.0)
io const regrouped = func (value: F32) => return simd.f32_sum_pairwise (16777216.0, value, value, -16777216.0)
io const converted = func (value: F32) => return do:
  let (a, b, c, d) = simd.to_u32 (value, -1.0, 4294967296.0, 0.0 / 0.0)
  break #[a, b, c, d]
io const floating = func (value: F32) => return do:
  let (a, b, c, d) = simd.f32_sqrt (simd.f32_mul (value, 2.0, 3.0, 4.0) (value, 2.0, 3.0, 4.0))
  break #[a, b, c, d]
"###;

const AUTOMATIC: &str = r###"
io const integers = func count => return @array.generate count (func index => return index * 4294967295 + 17)
io const floats = func count => return @array.generate count (func index => return (@u32.to_f32 index * 16777216.0 + 1.0) - @u32.to_f32 index * 16777216.0)
io const division = func count => return @array.generate count (func index => return 12 / (4 - index))
io const branching = func count => return @array.generate count (func index => return if index < 3 then index else 0)
io const captured = func count => return do:
  let values = #[10, 20, 30, 40]
  break @array.generate count (func index => return values.at index)
"###;

const RANGES: &str = r###"
import * as simd from "std/simd"
io const edited = func (index: U32) : Array F32 => return do:
  let values = #[1.0, 2.0, 3.0, 4.0, 5.0, 6.0]
  let before = values.copy
  values := simd.store index (simd.f32_mul (simd.load index values) (2.0, 2.0, 2.0, 2.0)) values
  if index < before.length and values.length >= 6:
    break #[before[index], values[0], values[1], values[2], values[3], values[4], values[5]]
  break #[]
io const flags = func (index: U32) : U32 => return do:
  let values = #[true, false, true, true, false]
  let (a, b, c, d) = simd.load index values
  let flipped = simd.store index (d, c, b, a) values.copy
  let idx3 = index + 3
  if index < flipped.length and index < values.length and idx3 < flipped.length:
    break (if flipped[index] then 1 else 0) + (if flipped[idx3] then 2 else 0) + (if values[index] then 4 else 0)
  break 0
"###;

const PRIVATE: &str = r###"
import * as simd from "std/simd"
type Holder is data = $Holder { lanes: simd.F32x4, count: U32 }
// An Array result exports guest memory, whose size the test watches.
io const exported = func (n: U32) : Array U32 => return #[n]
io const accumulate = func (n: U32) : F32 => return do:
  let acc = simd.f32_splat 0.0
  let k = simd.f32_splat 0.5
  let step = (1.0, 2.0, 3.0, 4.0)
  for i in 0..n:
    acc := simd.f32_add (simd.f32_mul acc k) step
  let (a, b, c, d) = acc
  break ((a + b) + c) + d
io const kernel = func (reps: U32) : F32 => return do:
  let values = @array.generate 64 (func i => return @u32.to_f32 i)
  for r in 0..reps:
    for block in 0..16:
      let i = block * 4
      values := simd.store i (simd.f32_add (simd.f32_mul (simd.load i values) (0.5, 0.5, 0.5, 0.5)) (0.25, 0.25, 0.25, 0.25)) values
  if values.length > 7:
    break values[7]
  break 0.0
io const mixed = func (n: U32) : F32 => return do:
  let state = (1, 2, 3, 4)
  let acc = simd.f32_splat 0.0
  for i in 0..n:
    state := simd.u32_xor state (simd.u32_shl 13 state)
    state := simd.u32_xor state (simd.u32_shr 17 state)
    let floats = simd.f32_mul (simd.to_f32 (simd.u32_shr 8 state)) (simd.f32_splat 0.0000000596)
    let chosen = simd.f32_select (simd.f32_lt floats (simd.f32_splat 0.5)) floats (simd.f32_neg floats)
    let mixed = simd.f32_shuffle (0, 5, 2, 7) chosen (simd.f32_swizzle (3, 2, 1, 0) chosen)
    acc := simd.f32_add (simd.f32_min acc (simd.f32_splat 100.0)) (simd.f32_max mixed (simd.f32_broadcast 1 mixed))
  break simd.f32_sum acc
const scaled = func (lanes: simd.F32x4) => return func (n: U32) : simd.F32x4 => return do:
  let acc = lanes
  for i in 0..n:
    acc := simd.f32_mul acc (1.5, 1.5, 1.5, 1.5)
  break acc
io const returned = func (n: U32) : F32 => return simd.f32_sum (scaled (1.0, 2.0, 3.0, 4.0) n)
io const held = func (n: U32) : F32 => return do:
  let acc = simd.f32_splat 1.0
  for i in 0..n:
    acc := simd.f32_add acc acc
  let holder = $Holder { lanes: acc, count: n }
  let $Holder { lanes, count } = holder
  let maybe = if count > 0 then $Just lanes else $Nothing
  let sum = func (offset: F32) => return simd.f32_sum (simd.f32_add lanes (offset, offset, offset, offset))
  let rows = #[lanes, acc]
  let $Just kept = maybe else:
    break sum 0.0
  break simd.f32_sum kept + sum 1.0 + simd.f32_dot rows[0] rows[1]
"###;

const TERNARY: &str = r###"
import * as simd from "std/simd"
const pick = func (h: U32) => return func (x: F32) : F32 => return do:
  let r = simd.f32_select (simd.u32_lt (simd.u32_splat h) (simd.u32_splat 8)) (simd.f32_splat x) (1.0, 2.0, 3.0, 4.0)
  let (a, b, c, d) = r
  break ((a + b) + c) + d
const bits = func (h: U32) : U32 => return do:
  let r = simd.u32_select (simd.u32_splat h) (5, 6, 7, 8) (9, 10, 11, 12)
  let (a, b, c, d) = r
  break a + b + c + d
const fused = func (x: F32) : F32 => return do:
  let r = simd.f32_relaxed_madd (simd.f32_splat x) (2.0, 2.0, 2.0, 2.0) (1.0, 1.0, 1.0, 1.0)
  let (a, b, c, d) = r
  break ((a + b) + c) + d
io const run = func (n: U32) : F32 => return do:
  let total = 0.0
  for i in 0..n:
    total := total + pick (i % 16) 0.5 + @u32.to_f32 (bits (if i % 2 == 0 then 0 else 0xFFFFFFFF)) + fused 0.25
  break total
"###;

const CROSS_CALLS: &str = r###"
import * as simd from "std/simd"
const k = func (x: F32) : F32 => return simd.f32_sum (simd.f32_add (simd.f32_splat x) (2.0, 2.0, 2.0, 2.0))
io const repro = func (n: U32) : F32 => return do:
  let total = 0.0
  for i in 0..n:
    total := total + k 0.25
  break total
// Large enough to stay out of line inside loops as well.
const step = func (v: simd.F32x4) : simd.F32x4 => return do:
  let a = simd.f32_add (simd.f32_mul v (0.5, 0.5, 0.5, 0.5)) (1.0, 2.0, 3.0, 4.0)
  let b = simd.f32_min (simd.f32_max a (simd.f32_splat 0.0)) (simd.f32_splat 100.0)
  let c = simd.f32_add (simd.f32_mul b (0.75, 0.75, 0.75, 0.75)) b
  let d = simd.f32_sub c (simd.f32_mul b (0.125, 0.125, 0.125, 0.125))
  let e = simd.f32_mul (simd.f32_add d (simd.f32_splat 0.5)) (simd.f32_splat 0.5)
  let f = simd.f32_add e (simd.f32_swizzle (3, 2, 1, 0) d)
  let g = simd.f32_max (simd.f32_min f (simd.f32_splat 1000.0)) (simd.f32_splat (0.0 - 1000.0))
  let h = simd.f32_add g (simd.f32_mul g (0.01, 0.02, 0.03, 0.04))
  break simd.f32_sub h (simd.f32_mul h (0.001, 0.002, 0.003, 0.004))
io const looped = func (n: U32) : F32 => return do:
  let acc = simd.f32_splat 1.0
  for i in 0..n:
    acc := step acc
  break simd.f32_sum acc
io const once = func (x: F32) : F32 => return simd.f32_sum (step (step (simd.f32_splat x)))
io const piped = func (n: U32) : F32 => return do:
  let acc = simd.f32_splat 1.0
  for i in 0..n:
    acc := acc |> step
  break simd.f32_sum acc
const halve = func (v: simd.F32x4) : simd.F32x4 => return if simd.f32_sum v < 1.0 then v else halve (simd.f32_mul v (0.5, 0.5, 0.5, 0.5))
io const recursive = func (n: U32) : F32 => return simd.f32_sum (halve (simd.f32_splat (@u32.to_f32 n)))
const ping = func (a: simd.F32x4) => return func (b: simd.F32x4) => return func (n: U32) : simd.F32x4 => return if n == 0 then simd.f32_add a b else pong (step b) a (n - 1)
const pong = func (a: simd.F32x4) => return func (b: simd.F32x4) => return func (n: U32) : simd.F32x4 => return if n == 0 then simd.f32_sub a b else ping a (step b) (n - 1)
io const mutual = func (n: U32) : F32 => return simd.f32_sum (ping (simd.f32_splat 1.0) (1.0, 2.0, 3.0, 4.0) n)
const hash = func (s: simd.U32x4) : simd.U32x4 => return do:
  let a = simd.u32_xor s (simd.u32_shl 13 s)
  let b = simd.u32_xor a (simd.u32_shr 17 a)
  let c = simd.u32_add (simd.u32_xor b (simd.u32_shl 5 b)) (0x9E3779B9, 0x9E3779B9, 0x9E3779B9, 0x9E3779B9)
  let d = simd.u32_mul (simd.u32_xor c (simd.u32_shr 16 c)) (0x85EBCA6B, 0x85EBCA6B, 0x85EBCA6B, 0x85EBCA6B)
  break simd.u32_select (simd.u32_lt d (simd.u32_splat 0x80000000)) d (simd.u32_not d)
io const hashed = func (n: U32) : U32 => return do:
  let s = (1, 2, 3, 4)
  for i in 0..n:
    s := hash s
  let (a, b, c, d) = s
  break a ^ b ^ c ^ d
// Closures keep the boxed ABI and box once per call.
const blend = func (w: F32) => return func (v: simd.F32x4) : simd.F32x4 => return step (simd.f32_mul v (simd.f32_splat w))
const apply = func (f: simd.F32x4 -> simd.F32x4) => return func (n: U32) : F32 => return do:
  let acc = simd.f32_splat 1.0
  for i in 0..n:
    acc := f acc
  break simd.f32_sum acc
io const direct = func (n: U32) : F32 => return do:
  let acc = simd.f32_splat 1.0
  for i in 0..n:
    acc := blend 0.5 acc
  break simd.f32_sum acc
io const partial = func (n: U32) : F32 => return do:
  let half = blend 0.5
  let acc = simd.f32_splat 1.0
  for i in 0..n:
    acc := half acc
  break simd.f32_sum acc
io const passed = func (n: U32) : F32 => return apply (blend 0.5) n
io const lanes = func (x: F32) : Array F32 => return do:
  let (a, b, c, d) = step (step (simd.f32_splat x))
  break #[a, b, c, d]
"###;

const WORKER_MAIN: &str = r###"import * as simd from "std/simd"
import * as helper from "./helper"
io const run = func (n: U32) : F32 => return do:
  let acc = simd.f32_splat 1.0
  for i in 0..n:
    acc := helper.step acc
  break simd.f32_sum acc + helper.extra n
"###;

const WORKER_HELPER: &str = r###"import * as simd from "std/simd"
const step = func (v: simd.F32x4) : simd.F32x4 => return do:
  let a = simd.f32_add (simd.f32_mul v (0.5, 0.5, 0.5, 0.5)) (${bias}.0, 2.0, 3.0, 4.0)
  let b = simd.f32_min (simd.f32_max a (simd.f32_splat 0.0)) (simd.f32_splat 100.0)
  let c = simd.f32_add (simd.f32_mul b (0.75, 0.75, 0.75, 0.75)) b
  let d = simd.f32_sub c (simd.f32_mul b (0.125, 0.125, 0.125, 0.125))
  let e = simd.f32_mul (simd.f32_add d (simd.f32_splat 0.5)) (simd.f32_splat 0.5)
  let f = simd.f32_add e (simd.f32_swizzle (3, 2, 1, 0) d)
  let g = simd.f32_max (simd.f32_min f (simd.f32_splat 1000.0)) (simd.f32_splat (0.0 - 1000.0))
  break simd.f32_sub g (simd.f32_mul g (0.001, 0.002, 0.003, 0.004))
const twice = func (v: simd.F32x4) : simd.F32x4 => return step (step v)
const extra = func (n: U32) : F32 => return simd.f32_sum (${bias === 5 ? "twice" : "step"} (simd.f32_splat (@u32.to_f32 n)))
"###;

const KERNELS: &str = r###"
import * as simd from "std/simd"

const floats = #[0.0, -0.0, 1.0, -1.0, 0.0 / 0.0, 1.0 / 0.0, -1.0 / 0.0, 0.5, -0.5, 1e-45, 3.0, -3.0]
const integers = #[0, 1, 2, 31, 32, 33, 0x80000000, 0xFFFFFFFF, 0x7FFFFFFF, 12345, 64, 5]
const float_at = func (index: U32) : F32 => return floats[index % floats.length]
const integer_at = func (index: U32) : U32 => return integers[index % integers.length]
const float_quad = func (start: U32) : simd.F32x4 => return (float_at start, float_at (start + 1), float_at (start + 2), float_at (start + 3))
const integer_quad = func (start: U32) : simd.U32x4 => return (integer_at start, integer_at (start + 1), integer_at (start + 2), integer_at (start + 3))
const mask = func (holds: Bool) : U32 => return if holds then 0xFFFFFFFF else 0

const float_vector = func (op: U32) => return func (a: simd.F32x4) => return func (b: simd.F32x4) : simd.F32x4 => return
  if op == 0 then simd.f32_min a b
  else if op == 1 then simd.f32_max a b
  else if op == 2 then simd.f32_add a b
  else if op == 3 then simd.f32_mul a b
  else if op == 4 then simd.f32_select (simd.f32_lt a b) a b
  else simd.f32_div a b
const float_scalar = func (op: U32) => return func (x: F32) => return func (y: F32) : F32 => return
  if op == 0 then F32.min x y
  else if op == 1 then F32.max x y
  else if op == 2 then x + y
  else if op == 3 then x * y
  else if op == 4 then (if x < y then x else y)
  else x / y
const float_compare = func (op: U32) => return func (a: simd.F32x4) => return func (b: simd.F32x4) : simd.U32x4 => return
  if op == 0 then simd.f32_eq a b
  else if op == 1 then simd.f32_ne a b
  else if op == 2 then simd.f32_lt a b
  else if op == 3 then simd.f32_le a b
  else if op == 4 then simd.f32_gt a b
  else simd.f32_ge a b
const float_holds = func (op: U32) => return func (x: F32) => return func (y: F32) : Bool => return
  if op == 0 then x == y
  else if op == 1 then x != y
  else if op == 2 then x < y
  else if op == 3 then x <= y
  else if op == 4 then x > y
  else x >= y
const integer_vector = func (op: U32) => return func (a: simd.U32x4) => return func (b: simd.U32x4) : simd.U32x4 => return
  if op == 0 then simd.u32_min a b
  else if op == 1 then simd.u32_max a b
  else if op == 2 then simd.u32_eq a b
  else if op == 3 then simd.u32_ne a b
  else if op == 4 then simd.u32_lt a b
  else if op == 5 then simd.u32_le a b
  else if op == 6 then simd.u32_gt a b
  else if op == 7 then simd.u32_ge a b
  else if op == 8 then simd.u32_andnot a b
  else if op == 9 then simd.u32_select a b (simd.u32_not b)
  else simd.u32_not a
const integer_scalar = func (op: U32) => return func (x: U32) => return func (y: U32) : U32 => return
  if op == 0 then min x y
  else if op == 1 then max x y
  else if op == 2 then mask (x == y)
  else if op == 3 then mask (x != y)
  else if op == 4 then mask (x < y)
  else if op == 5 then mask (x <= y)
  else if op == 6 then mask (x > y)
  else if op == 7 then mask (x >= y)
  else if op == 8 then x & (y ^ 0xFFFFFFFF)
  else if op == 9 then (y & x) | ((y ^ 0xFFFFFFFF) & (x ^ 0xFFFFFFFF))
  else x ^ 0xFFFFFFFF
const shifted = func (op: U32) => return func (count: U32) => return func (a: simd.U32x4) : simd.U32x4 => return
  if op == 0 then simd.u32_shl count a
  else if op == 1 then simd.u32_shr count a
  else simd.u32_sar count a

io const vector_floats = func (op: U32) : Array F32 => return do:
  let out: Array F32 = #[]
  for i in 0..floats.length:
    for j in 0..floats.length:
      let (a, b, c, d) = float_vector op (float_quad i) (float_quad j)
      out := #[...out, a, b, c, d]
  break out
io const scalar_floats = func (op: U32) : Array F32 => return do:
  let out: Array F32 = #[]
  for i in 0..floats.length:
    for j in 0..floats.length:
      for k in 0..4:
        out := #[...out, float_scalar op (float_at (i + k)) (float_at (j + k))]
  break out
io const vector_float_masks = func (op: U32) : Array U32 => return do:
  let out: Array U32 = #[]
  for i in 0..floats.length:
    for j in 0..floats.length:
      let (a, b, c, d) = float_compare op (float_quad i) (float_quad j)
      out := #[...out, a, b, c, d]
  break out
io const scalar_float_masks = func (op: U32) : Array U32 => return do:
  let out: Array U32 = #[]
  for i in 0..floats.length:
    for j in 0..floats.length:
      for k in 0..4:
        out := #[...out, mask (float_holds op (float_at (i + k)) (float_at (j + k)))]
  break out
io const vector_integers = func (op: U32) : Array U32 => return do:
  let out: Array U32 = #[]
  for i in 0..integers.length:
    for j in 0..integers.length:
      let (a, b, c, d) = integer_vector op (integer_quad i) (integer_quad j)
      out := #[...out, a, b, c, d]
  break out
io const scalar_integers = func (op: U32) : Array U32 => return do:
  let out: Array U32 = #[]
  for i in 0..integers.length:
    for j in 0..integers.length:
      for k in 0..4:
        out := #[...out, integer_scalar op (integer_at (i + k)) (integer_at (j + k))]
  break out
io const vector_shifts = func (op: U32) : Array U32 => return do:
  let out: Array U32 = #[]
  for i in 0..integers.length:
    for j in 0..integers.length:
      let (a, b, c, d) = shifted op (integer_at j) (integer_quad i)
      out := #[...out, a, b, c, d]
  break out
io const scalar_shifts = func (op: U32) : Array U32 => return do:
  let out: Array U32 = #[]
  for i in 0..integers.length:
    for j in 0..integers.length:
      for k in 0..4:
        let x = integer_at (i + k)
        let count = integer_at j
        out := #[...out, if op == 0 then x << count else x >> count]
  break out
io const float_table = func (unused: U32) : Array F32 => return floats
io const lane_bits = func (unused: U32) : Array U32 => return do:
  let out: Array U32 = #[]
  for i in 0..floats.length:
    let (a, b, c, d) = simd.f32_bits (float_quad i)
    out := #[...out, a, b, c, d]
  break out
io const lane_floats = func (unused: U32) : Array F32 => return do:
  let out: Array F32 = #[]
  for i in 0..integers.length:
    let (a, b, c, d) = simd.f32_from_bits (integer_quad i)
    out := #[...out, a, b, c, d]
  break out
io const reductions = func (unused: U32) : Array U32 => return do:
  let out: Array U32 = #[]
  for i in 0..integers.length:
    let lanes = integer_quad i
    out := #[...out, if simd.any_true lanes then 1 else 0, if simd.all_true lanes then 1 else 0]
  break out
const staged_float_table = vector_floats 0
const staged_mask_table = vector_float_masks 1
const staged_integer_table = vector_integers 9
const staged_shift_table = vector_shifts 2
io const staged_floats = func (unused: U32) : Array F32 => return staged_float_table
io const staged_masks = func (unused: U32) : Array U32 => return staged_mask_table
io const staged_integers = func (unused: U32) : Array U32 => return staged_integer_table
io const staged_shifts = func (unused: U32) : Array U32 => return staged_shift_table
"###;

const MOVEMENT: &str = r###"
import * as simd from "std/simd"
import { Vec3 } from "std/vector"
const staged_nmadd = simd.f32_relaxed_nmadd (1.5, 1.0, 2.0, 3.0) (3.0, 0.1, 0.5, 0.25) (1.0, 0.2, -1.0, 0.0)
const staged_signed = simd.to_u32_signed (simd.f32_from_bits (0xBFF33333, 0xCF000000, 0x7FC00000, 0x4F000000))
io const staged_signed_words = func () : Array U32 => return do:
  let (a, b, c, d) = staged_signed
  break #[a, b, c, d]
io const staged_negative = func () : Array F32 => return do:
  let (a, b, c, d) = staged_nmadd
  break #[a, b, c, d]
io const signed_words = func () : Array U32 => return do:
  let left = (0xFFFFFFFF, 0x80000000, 0, 0x7FFFFFFF)
  let right = (0, 0xFFFFFFFF, 0x80000000, 0)
  let (a, b, c, d) = simd.u32_lt_signed left right
  let (e, f, g, h) = simd.u32_min_signed left right
  let (i, j, k, l) = simd.u32_max_signed left right
  let (m, n, o, p) = simd.u32_div (9, 10, 11, 12) (2, 3, 4, 5)
  break #[a, b, c, d, e, f, g, h, i, j, k, l, m, n, o, p]
io const divide = func (denominator: U32) : U32 => return do:
  let (_, quotient, _, _) = simd.u32_div (8, 9, 10, 11) (1, denominator, 2, 3)
  break quotient
io const signed_floats = func () : Array F32 => return do:
  let (a, b, c, d) = simd.to_f32_signed (0xFFFFFFFF, 0x80000000, 0, 0x7FFFFFFF)
  break #[a, b, c, d]
io const signed_convert_words = func () : Array U32 => return do:
  let (a, b, c, d) = simd.to_u32_signed (simd.f32_from_bits (0xBFF33333, 0xCF000000, 0x7FC00000, 0x4F000000))
  break #[a, b, c, d]
io const moved = func (seed: F32) : Array F32 => return do:
  let left = (seed, 1.0, 2.0, 3.0)
  let right = (4.0, 5.0, 6.0, 7.0)
  let (a, b, c, d) = simd.f32_shuffle (1, 4, 3, 6) left right
  let (e, f, g, h) = simd.f32_swizzle (3, 2, 1, 0) left
  let (i, j, k, l) = simd.f32_broadcast 2 left
  let (m, n, o, p) = simd.f32_shuffle (7, 7, 0, 0) left right
  break #[a, b, c, d, e, f, g, h, i, j, k, l, m, n, o, p]
io const moved_words = func (seed: U32) : Array U32 => return do:
  let (a, b, c, d) = simd.u32_shuffle (0, 5, 2, 7) (seed, 1, 2, 3) (4, 5, 6, 7)
  let (e, f, g, h) = simd.u32_swizzle (1, 1, 3, 0) (seed, 1, 2, 3)
  let (i, j, k, l) = simd.u32_broadcast 0 (seed, 1, 2, 3)
  break #[a, b, c, d, e, f, g, h, i, j, k, l]
io const dots = func (seed: F32) : Array F32 => return do:
  let left = (seed, 0.1, 1e30, -3.5)
  let right = (0.3, seed, -1e30, 2.25)
  let (ax, ay, az, aw) = left
  let (bx, by, bz, bw) = right
  let vector = $Vec3 { x: ax, y: ay, z: az }.dot($Vec3 { x: bx, y: by, z: bz })
  break #[simd.f32_dot3 left right, vector, simd.f32_dot left right, ((ax * bx + ay * by) + az * bz) + aw * bw]
io const madd = func (seed: F32) : Array F32 => return do:
  let (a, b, c, d) = simd.f32_relaxed_madd (seed, 1.0, 2.0, 3.0) (3.0, 0.1, 0.5, 0.25) (1.0, 0.2, -1.0, 0.0)
  break #[a, b, c, d]
io const nmadd = func (seed: F32) : Array F32 => return do:
  let (a, b, c, d) = simd.f32_relaxed_nmadd (seed, 1.0, 2.0, 3.0) (3.0, 0.1, 0.5, 0.25) (1.0, 0.2, -1.0, 0.0)
  break #[a, b, c, d]
"###;

const SELECTORS: &str = r###"
import * as simd from "std/simd"
io const run = func (lane: U32) => return ${body}
"###;

const BORROWED: &str = r###"
import * as simd from "std/simd"
func lanes (rows: &[U32]) -> (i: U32): U32 => return simd.u32_sum (simd.load i rows)
io answer (i: U32): U32 => return do:
  let rows = #[100, 1, 2, 4, 8, 200]
  return lanes (&rows[1..5]) i
"###;

const SCOPED: &str = r###"
import * as simd from "std/simd"
const shuffled = simd.f32_shuffle
io const floating = func (values: Array F32): Array U32 => return do:
  if values.length < 8:
    return #[]
  let input = &values[0..8]
  let left = (input[0], input[1], input[2], input[3])
  let right = (input[4], input[5], input[6], input[7])
  let (a, b, c, d) = simd.f32_bits (shuffled (0, 5, 2, 7) left right)
  let (e, f, g, h) = simd.f32_bits (shuffled (4, 1, 6, 3) left right)
  let (i, j, k, l) = simd.f32_bits (simd.f32_swizzle (3, 2, 1, 0) left)
  let (m, n, o, p) = simd.f32_bits (simd.f32_broadcast 0 left)
  let (q, r, s, t) = simd.f32_bits (simd.f32_broadcast 3 left)
  return #[a, b, c, d, e, f, g, h, i, j, k, l, m, n, o, p, q, r, s, t]
io const integers = func (values: Array U32): Array U32 => return do:
  if values.length < 8:
    return #[]
  let input = &values[0..8]
  let left = (input[0], input[1], input[2], input[3])
  let right = (input[4], input[5], input[6], input[7])
  let (a, b, c, d) = simd.u32_shuffle (7, 0, 5, 2) left right
  let (e, f, g, h) = simd.u32_swizzle (3, 2, 1, 0) left
  let (i, j, k, l) = simd.u32_broadcast 3 left
  return #[a, b, c, d, e, f, g, h, i, j, k, l]
"###;

const SCOPED_SELECTOR: &str = r###"${source}
io const invalid = func (input: U32): Array U32 => return do:
  let lanes = (input, 2, 3, 4)
  let (a, b, c, d) = ${selection}
  return #[a, b, c, d]
"###;
