use super::helpers::{build, no_prelude};
use squid_cli::test_harness::{
    AbiValue::{U32, Unit},
    GuestInstance,
};
use squid_cli::wasm_abi::GuestError;
use wtime_runtime::{Config, Engine, ErrorKind, Linker, Store};

fn assert_start_trap(source: &str) {
    let result = build(source, &no_prelude());
    let engine = Engine::new(Config::default()).unwrap();
    let module = engine.compile(result.wasm()).unwrap();
    let error = Linker::new(&engine)
        .instantiate(&mut Store::new(&engine), &module)
        .err()
        .expect("expected start trap");
    assert_eq!(error.kind, ErrorKind::Trap, "{error}");
    assert!(
        matches!(GuestInstance::new(result.wasm()), Err(GuestError::Runtime(message)) if message.contains("instantiation failed"))
    );
}

#[test]
fn impossible_constant_array_lengths_trap_at_instantiation() {
    for source in [
        r#"io const answer = @array.length (@array.generate 4294967295 (func (index: U32) : U32 => return @panic "unvisited"))
"#,
        r#"io const answer = @array.length (@array.fill 4294967295 7)
"#,
    ] {
        assert_start_trap(source);
    }
}

#[test]
fn panicking_constant_operands_trap_at_instantiation() {
    for expression in [
        r#"@array.generate 4194304 (@panic "generator operand")"#,
        r#"@array.fill 4194304 (@panic "fill operand")"#,
        r#"@array.generate (@panic "count first") (@panic "generator second")"#,
        r#"@array.fill (@panic "count first") (@panic "fill second")"#,
    ] {
        assert_start_trap(&format!(
            r#"const invalid: Array U32 = {expression}
io const answer: U32 = @array.length invalid
"#
        ));
    }
}

#[test]
fn legal_arrays_preserve_empty_callbacks_and_values() {
    let result = build(
        r#"
io const empty = @array.length (@array.generate 0 (func (index: U32) : U32 => return @panic "unvisited"))
io const generated = @array.get (@array.generate 3 (func (index: U32) : U32 => return @u32.add index 40)) 2
io const filled = @array.get (@array.fill 3 42) 2
io const small = func () => return @array.get (@array.generate 3 (func (index: U32) : U32 => return @u32.add index 40)) 2
"#,
        &no_prelude(),
    );
    let mut guest = GuestInstance::new(result.wasm()).unwrap();
    assert_eq!(guest.read_constant("empty").unwrap(), U32(0));
    assert_eq!(guest.read_constant("generated").unwrap(), U32(42));
    assert_eq!(guest.read_constant("filled").unwrap(), U32(42));
    for _ in 0..100 {
        assert_eq!(guest.call("small", Unit).unwrap(), U32(42));
    }
}
