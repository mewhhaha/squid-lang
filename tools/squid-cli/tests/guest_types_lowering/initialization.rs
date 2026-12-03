use super::helpers::{assert_call, assert_read, assert_start_trap, reject, run};
use squid_cli::test_harness::AbiValue::*;
use wtime_runtime::TrapCode;

#[test]
fn runtime_scalar_exports_initialize_once_in_dependency_order() {
    run(
        r##"
io let integer: U32 = @u32.add base 2
let base: U32 = 40
io let floating: F32 = @f32.add 1.25 2.5
io let enabled: Bool = true
io let empty: Unit = ()
io const use_values = func () => return @u32.add integer base
const unused = @panic "unused const"
let unused_runtime = @panic "unused initializer"
"##,
        |guest| {
            for _ in 0..50 {
                assert_read(guest, "integer", U32(42));
                assert_read(guest, "floating", F32(3.75));
                assert_read(guest, "enabled", Bool(true));
                assert_read(guest, "empty", Unit);
                assert_call(guest, "use_values", Unit, U32(82));
            }
        },
    );
    reject(
        r##"io let values: Array U32 = #[42]
"##,
        "entry_type",
    );
}

#[test]
fn reachable_runtime_globals_survive_arena_resets() {
    run(
        r##"
let unused = @panic "unreachable initialization"
let first = @u32.add second 1
let second = 20
let values = @array.fill 3 first
type Point is data = $Point { x: U32, y: U32 }
let point = $Point { y: second, x: first }
io const run = func (amount: U32) : U32 => return do:
  if values.length > 0:
    let changed = @array.set values 0 amount
    break @u32.add point.x (@u32.add (@array.get values 0) (changed.at 0))
  break 0
"##,
        |guest| {
            for i in 0..2000 {
                assert_call(guest, "run", U32(i), U32(42 + i));
            }
        },
    );
}

const CYCLE: &str = r##"let first: U32 = second
let second = first
"##;

#[test]
fn startup_cycles_retain_original_branches() {
    run(
        r##"let base = 1
const saved = 41
const delay = func value => return func () => return value
io const answer = func () => return @u32.add base ((delay saved) ())
"##,
        |guest| assert_call(guest, "answer", Unit, U32(42)),
    );
    run(
        &[
            CYCLE,
            r##"io const answer = 42
"##,
        ]
        .concat(),
        |guest| assert_read(guest, "answer", U32(42)),
    );
    run(
        r##"let first: U32 = @u32.add second 1
let second = 41
io const answer = if true then 42 else first
"##,
        |guest| assert_read(guest, "answer", U32(42)),
    );
}

#[test]
#[ignore = "Legacy initialization_cycle and const_runtime_dependency diagnostics"]
fn rejects_reachable_startup_cycles_and_runtime_dependencies_of_constants() {
    reject(
        &[
            CYCLE,
            r##"io const answer = if true then 42 else first
"##,
        ]
        .concat(),
        "initialization_cycle",
    );
    reject(
        &[
            CYCLE,
            r##"let saved = 42
io const answer: Unit -> U32 = func () => return first
io const bad = saved
"##,
        ]
        .concat(),
        "const_runtime_dependency",
    );
}

#[test]
fn panicking_entry_constant_traps_at_instantiation() {
    assert_start_trap(
        r##"io const answer: Unit -> U32 = func () => return 42
io const bad: U32 = @panic "later"
"##,
        TrapCode::Unreachable,
    );
}
