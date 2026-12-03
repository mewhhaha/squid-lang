use squid_cli::test_harness::{
    AbiValue::{Bool, U32},
    BuildOptions, compile_project,
};

use super::helpers::{build, call, instantiate, no_prelude, reject, run, startup_trap};

#[test]
fn tags_stack_nearest_first_and_wrap_complete_initializers() {
    let mut guest = run(include_str!("../../../../examples/tags.sq"));
    for (name, expected) in [
        ("answer", U32(41)),
        ("truth", Bool(true)),
        ("initialized", U32(42)),
        ("reduced", U32(42)),
    ] {
        assert_eq!(guest.read_constant(name).unwrap(), expected);
    }
    call(&mut guest, "next", U32(41), U32(42));
}

#[test]
fn tags_resolve_aliases_and_both_imported_name_forms() {
    let built = compile_project(
        [
            ("lib.sq", "const inc=func value=> return value+1\nconst add=func amount=> return func value=> return value+amount\n"),
            ("main.sq", r#"import { inc as imported } from "./lib"
import * as lib from "./lib"
const alias=imported
@[alias] io const local:U32=41
@[imported] io const named:U32=41
@[lib.add 1] io const qualified:U32=41
"#),
        ],
        "main.sq",
        &BuildOptions::default(),
    ).unwrap();
    built.assert_ok().assert_no_memory_leak();
    let guest = instantiate(&built);
    for name in ["local", "named", "qualified"] {
        assert_eq!(guest.read_constant(name).unwrap(), U32(42));
    }
}

#[test]
fn undemanded_tags_and_uncalled_bodies_stay_unevaluated() {
    let guest = run(
        r#"@[func value=> return @panic "unused const"] const unused:U32=1
@[func value=> return @panic "unused let"] let unused_let:U32=1
@[func function=> return function] const uncalled=func ()=> return @panic "uncalled"
io const answer=42
"#,
    );
    assert_eq!(guest.read_constant("answer").unwrap(), U32(42));
    reject(
        "@[func value=> return value ()] io const answer:U32=42\n",
        "type_mismatch",
    );
}

#[test]
fn startup_closures_wrap_initializer_without_flattening_parameters() {
    let mut guest = run(
        "const decorate=func function=> return func value=> return @u32.add (function value) 1\n@[decorate] let next:U32->U32=func(value:U32)=> return value\nio const answer=func(value:U32)=> return next value\n",
    );
    for value in [0, 1, 41, 100] {
        call(&mut guest, "answer", U32(value), U32(value + 1));
    }
}

#[test]
fn named_and_inline_tag_panics_trap_at_instantiation() {
    for source in [
        "@[func value=> return @panic \"tag\"] io const answer:U32=42\n",
        "const decorator=func value=> return @panic \"tag\"\n@[decorator] io const answer:U32=42\n",
        "const decorator=func value=> return @panic \"tag\"\n@[func value=> return value]\n@[decorator] io const answer:U32=42\n",
    ] {
        startup_trap(build(source, &no_prelude()).wasm());
    }
}
