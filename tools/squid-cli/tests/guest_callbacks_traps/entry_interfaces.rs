use squid_cli::test_harness::{
    AbiValue::{U32, Unit},
    BuildOptions, compile_project, repo_root,
};

use super::helpers::{assert_rejection, build, call, reject, reject_with, run, startup_trap};

fn fixture_options() -> BuildOptions {
    BuildOptions {
        prelude: Some(
            repo_root().join(
                "tools/squid-cli/tests/guest_callbacks_traps/fixtures/entry-interface-order/prelude.sq",
            ),
        ),
        ..BuildOptions::default()
    }
}

#[test]
fn generic_interfaces_reject_before_constant_evaluation() {
    for source in [
        "io const answer = #[].at 0\n",
        "io const answer = @panic \"boom\"\n",
        "io const earlier: U32 = @panic \"earlier\"\nio const answer = #[].at 0\n",
    ] {
        reject(source, "entry_type");
    }
    for ty in ["U32", "F32"] {
        let built = build(
            &format!("io const answer: {ty} = #[].at 0\n"),
            &BuildOptions::default(),
        );
        startup_trap(built.wasm());
    }
    let options = fixture_options();
    reject_with(
        "io const answer = #[].first\n",
        "entry_type",
        None,
        &options,
    );
    startup_trap(build("io const answer: U32 = #[].first\n", &options).wasm());
}

#[test]
fn explicit_scalar_panic_traps_at_instantiation() {
    startup_trap(
        build(
            "io const answer: U32 = @panic \"boom\"\n",
            &BuildOptions::default(),
        )
        .wasm(),
    );
}

#[test]
#[ignore = "Written associated requirements pending the traits redesign"]
fn written_associated_requirements_precede_generic_value_interface() {
    reject(
        r#"io const answer = do:
  let selected: U32 where {associated "missing" Bool Bool Bool} = 42
  break @array.get #[] 0
"#,
        "missing_associated",
    );
}

#[test]
fn interface_preflight_preserves_closures_and_runtime_traps() {
    let mut guest = run(
        r#"const maker = func captured => return func (value: U32) => return @u32.add captured value
io const selected = maker 21
io const answer = if true then 42 else @panic "unreachable"
io const typed: Unit -> U32 = func () => return #[].at 0
"#,
    );
    for _ in 0..100 {
        call(&mut guest, "selected", U32(21), U32(42));
        assert_eq!(guest.read_constant("answer").unwrap(), U32(42));
    }
    guest.call_expect_trap("typed", Unit);
}

fn check_fixture(name: &str, source: &str, code: &str, start: Option<usize>) {
    let result = compile_project(
        [
            (name, source),
            (
                "library.sq",
                include_str!("fixtures/entry-interface-order/library.sq"),
            ),
        ],
        name,
        &fixture_options(),
    )
    .unwrap();
    assert_rejection(&result, code, None);
    if let Some(start) = start {
        assert_eq!(result.diagnostics[0].start, start);
    }
}

#[test]
fn imported_index_reports_generic_entry_type() {
    check_fixture(
        "imported-index.sq",
        include_str!("fixtures/entry-interface-order/imported-index.sq"),
        "entry_type",
        None,
    );
}

#[test]
#[ignore = "Direct backend reports entry_type at the array value"]
fn runtime_array_prefix_reports_entry_let_type_at_name() {
    check_fixture(
        "runtime-array-prefix.sq",
        include_str!("fixtures/entry-interface-order/runtime-array-prefix.sq"),
        "entry_let_type",
        Some(11),
    );
}

#[test]
#[ignore = "Direct backend reports entry_type at the function body"]
fn generic_function_prefix_reports_entry_type_at_name() {
    check_fixture(
        "generic-function-prefix.sq",
        include_str!("fixtures/entry-interface-order/generic-function-prefix.sq"),
        "entry_type",
        Some(13),
    );
}
