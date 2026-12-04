use super::helpers::{
    array, assert_call, build, float_bits, floats, instantiate, reject, run, words,
};
use squid_cli::test_harness::{
    AbiValue::{F32, U32, Unit},
    BuildOptions, repo_root,
};
use std::sync::{
    Arc,
    atomic::{AtomicU32, Ordering::Relaxed},
};

fn program() -> String {
    std::fs::read_to_string(repo_root().join("benchmarks/language/spark_spawn.sq")).unwrap()
}

#[test]
fn spark_and_fixed_kernels_preserve_bits_cardinality_and_order() {
    let kernels = r##"
io snapshot (read: U32 -> Array U32 ! { Foreign }): Array U32 => return @spark #[@u32.add x x | x <- read 7]
io keep_float (xs: Array F32): Array F32 => return @spark #[x | x <- xs]
#kernel func negative (x: U32): F32 => return @f32.neg (@u32.to_f32 x)
#kernel func reciprocal (x: U32): F32 => return @f32.div 1.0 (@u32.to_f32 x)
"##;
    run(&[&program(), kernels].concat(), |guest| {
        assert_eq!(guest.custom_sections("squid:kernels").unwrap().len(), 1);
        let floating = [-0.0, f32::INFINITY, f32::NEG_INFINITY, 1.25];
        let unchanged = array(guest.call("keep_float", floats(floating)).unwrap());
        assert_eq!(
            unchanged.into_iter().map(float_bits).collect::<Vec<_>>(),
            floating.map(f32::to_bits)
        );

        let calls = Arc::new(AtomicU32::new(0));
        let counter = calls.clone();
        let snapshot = guest
            .call_with_callback("snapshot", move |key| {
                assert_eq!(key, U32(7));
                counter.fetch_add(1, Relaxed);
                Ok(words([u32::MAX, 8, 1]))
            })
            .unwrap();
        assert_eq!(snapshot, words([u32::MAX - 1, 16, 2]));
        assert_eq!(calls.load(Relaxed), 1);

        for xs in [&[][..], &[0], &[8, 0, 5, 2, 5, 3, u32::MAX]] {
            let input = words(xs.iter().copied());
            let negatives = array(guest.call("negative", &input).unwrap());
            let expected: Vec<_> = xs.iter().map(|&x| (-(x as f32)).to_bits()).collect();
            assert_eq!(
                negatives.into_iter().map(float_bits).collect::<Vec<_>>(),
                expected
            );
            let mixed = guest.call("spark_mix", &input).unwrap();
            assert_eq!(mixed, guest.call("ordinary_mix", &input).unwrap());
            assert_eq!(mixed, guest.call("indexed_mix", &input).unwrap());
        }
        let mut input = [7, 0, 12];
        let packet = words(input);
        input.fill(255);
        let result = array(guest.call("negative", packet).unwrap());
        assert_eq!(
            result.into_iter().map(float_bits).collect::<Vec<_>>(),
            [-7.0f32, -0.0, -12.0].map(f32::to_bits)
        );
        let after = array(guest.call("negative", words(input)).unwrap());
        assert_eq!(after[0], F32(-255.0));
        assert_call(
            guest,
            "reciprocal",
            words([1, 0, 4]),
            floats([1.0, f32::INFINITY, 0.25]),
        );
    });
}

#[test]
fn process_exports_preserve_state_and_trap_in_the_declared_phase() {
    let source = [
        &program(),
        r##"
func faulty_init (seed: U32): U32 => return @panic "initialization"
func faulty_step (st: own U32) -> (cmd: U32): (U32, U32) => return (st, 0)
#process const faulty: Process [U32, U32, U32] = { init: faulty_init, step: faulty_step }

func fragile_init (seed: U32): U32 => return seed
func fragile_step (st: own U32) -> (cmd: U32): (U32, U32) => return @panic "step"
#process const fragile: Process [U32, U32, U32] = { init: fragile_init, step: fragile_step }
"##,
    ]
    .concat();
    let build = build(&source, &BuildOptions::default());
    let mut guest = instantiate(&build);
    assert_eq!(guest.custom_sections("squid:processes").unwrap().len(), 1);
    assert_call(&mut guest, "local", U32(7), U32(7));
    let calls = Arc::new(AtomicU32::new(0));
    for expected in [1, 2, 0] {
        let counter = calls.clone();
        let endpoint = guest
            .call_with_callback("live", move |packet| {
                assert_eq!(packet, words([11, 112, 108, 97, 110, 110, 101, 114]));
                let id = counter.fetch_add(1, Relaxed) + 1;
                Ok(U32(if id <= 2 { id } else { 0 }))
            })
            .unwrap();
        assert_eq!(endpoint, U32(expected));
    }

    let mut left = instantiate(&build);
    let mut right = instantiate(&build);
    for instance in [&mut left, &mut right] {
        assert_call(instance, "squid:proc_init:planner", U32(11), Unit);
    }
    assert_call(&mut left, "squid:proc_step:planner", U32(2), U32(13));
    assert_call(&mut right, "squid:proc_step:planner", U32(5), U32(16));
    let trap = left.call_expect_trap("squid:proc_init:faulty", U32(11));
    assert!(trap.message.contains("initialization"), "{trap:?}");
    assert_call(&mut right, "squid:proc_init:fragile", U32(11), Unit);
    let trap = right.call_expect_trap("squid:proc_step:fragile", U32(1));
    assert!(trap.message.contains("step"), "{trap:?}");
    let mut fresh = instantiate(&build);
    assert_call(&mut fresh, "squid:proc_init:planner", U32(11), Unit);
    assert_call(&mut fresh, "squid:proc_step:planner", U32(2), U32(13));
}

#[test]
fn slower_process_and_planner_instances_keep_independent_state() {
    let slower = r##"
func slower_init (seed: U32): U32 => return seed
func slower_step (st: own U32) -> (delta: U32): (U32, U32) =>
  let next = @u32.add st delta
  return (next, next)
#process const slower: Process [U32, U32, U32] = { init: slower_init, step: slower_step }
"##;
    let build = build(&[&program(), slower].concat(), &BuildOptions::default());
    let mut left = instantiate(&build);
    let mut right = instantiate(&build);
    for planner in [&mut left, &mut right] {
        assert_call(planner, "squid:proc_init:planner", U32(10), Unit);
    }
    assert_call(&mut left, "squid:proc_init:slower", U32(10), Unit);
    assert_call(&mut left, "squid:proc_step:planner", U32(1), U32(11));
    assert_call(&mut right, "squid:proc_step:planner", U32(3), U32(13));
    assert_call(&mut left, "squid:proc_step:slower", U32(20), U32(30));
    assert_call(&mut left, "squid:proc_step:planner", U32(4), U32(15));
    assert_call(&mut right, "squid:proc_step:planner", U32(5), U32(18));
}

#[test]
fn spark_accepts_pure_helpers_and_rejects_invalid_generators_effects_and_intrinsics() {
    run(
        r##"func hidden (x: U32): U32 => return @u32.add x 1
const captured: U32 = 5
io pure_spark (xs: Array U32): Array U32 => return @spark #[@u32.add (hidden x) captured | x <- xs]
io range_spark (n: U32): Array U32 => return @spark #[@u32.add x 10 | x <- 0..n]
"##,
        |guest| {
            assert_call(guest, "pure_spark", words([1, 2, 3]), words([7, 8, 9]));
            assert_call(guest, "range_spark", U32(4), words([10, 11, 12, 13]));
        },
    );
    for (source, code) in [
        (
            "io nope (xs: Array U32) => return @spark #[x | x <- xs, x <- xs]\n",
            "spark_generator",
        ),
        (
            "io nope (xs: Array U32) => return @spark #[x | x <- xs, x < 8]\n",
            "spark_generator",
        ),
        (
            "io nope (xs: U32) => return @spark #[x | x <- xs]\n",
            "type_mismatch",
        ),
        (
            "io nope (xs: Array U32) => return spark #[x | x <- xs]\n",
            "unknown_value",
        ),
        (
            "io nope (xs: Array U32) => return @spark.within 100 #[x | x <- xs]\n",
            "unknown_intrinsic",
        ),
        (
            r##"effect Ping: Unit -> U32
io nope (xs: Array U32): Array U32 ! { Ping } => return @spark #[Ping () | x <- xs]
"##,
            "spark_effectful",
        ),
        (
            r##"func bad_step (st: U32) -> (cmd: U32): (U32, U32) => return (st, cmd)
func init_p (seed: U32): U32 => return seed
#process const p: Process [U32, U32, U32] = { init: init_p, step: bad_step }
"##,
            "kernel_callable",
        ),
    ] {
        reject(source, code);
    }
}
