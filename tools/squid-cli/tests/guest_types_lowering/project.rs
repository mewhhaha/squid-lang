use super::helpers::{assert_call, assert_read, instantiate, no_prelude};
use squid_cli::test_harness::{AbiValue::*, BuildOptions, BuildResult, compile_project};

fn project<const N: usize>(files: [(&str, &str); N], options: &BuildOptions) -> BuildResult {
    let result = compile_project(files, "main.sq", options).unwrap();
    result.assert_ok().assert_no_memory_leak();
    result
}

#[test]
fn namespace_qualified_values_retain_field_projections() {
    let build = project(
        [
            (
                "main.sq",
                r##"import * as s from "./defaults"
io const main = func () : F32 => return s.defaults.x
"##,
            ),
            (
                "defaults.sq",
                r##"type Defaults is data = $Defaults { x: F32 }
const defaults = $Defaults { x: 3.0 }
"##,
            ),
        ],
        &no_prelude(),
    );
    assert_call(&mut instantiate(&build), "main", Unit, F32(3.0));
}

#[test]
fn imported_quantified_rows_keep_independent_effects_and_results() {
    let build = project(
        [
            (
                "main.sq",
                r##"import { invoke } from "./library"
effect Read: Unit -> U32
effect Measure: Unit -> F32
const reader = @effect.provider Read (func () => return 42)
const measure = @effect.provider Measure (func () => return 42.5)
io const integer = func () => return do reader:
  break invoke (func () => return Read ())
io const floating = func () => return do measure:
  break invoke (func () => return Measure ())
"##,
            ),
            (
                "library.sq",
                r##"const invoke: (Unit -> a ! {| e}) -> a ! {| e} = func callback => return callback ()
"##,
            ),
        ],
        &no_prelude(),
    );
    let mut guest = instantiate(&build);
    assert_call(&mut guest, "integer", Unit, U32(42));
    assert_call(&mut guest, "floating", Unit, F32(42.5));
}

#[test]
fn builtin_state_shares_exact_imported_identities_and_separates_instances() {
    let build = project(
        [
            (
                "main.sq",
                r##"import { read, write, Cell } from "./library"
io const answer = func () => return do:
  let ($Cell final, ($Cell floating, value)) = @state.run ($Cell 40) (func () => return
    @state.run ($Cell 1.0) (func () => return do:
      use integer <- read (func () => return $Cell 0)
      let $Cell count = integer
      use amount <- read (func () => return $Cell 0.0)
      let $Cell fraction = amount
      use write ($Cell (@u32.add count 1))
      use write ($Cell (@f32.add fraction 0.5))
      break count))
  break @f32.add (@u32.to_f32 final) (@f32.add floating (@u32.to_f32 value))
"##,
            ),
            (
                "library.sq",
                r##"type Cell value is data = $Cell value
const read = func witness => return @state.get witness
const write = func value => return @state.set value
"##,
            ),
        ],
        &no_prelude(),
    );
    let mut guest = instantiate(&build);
    for _ in 0..100 {
        assert_call(&mut guest, "answer", Unit, F32(82.5));
    }
}

#[test]
fn diamond_imports_share_generic_producers() {
    let build = project(
        [
            (
                "main.sq",
                r##"import * as left from "./left"
import * as right from "./right"
import { identity as id } from "./shared"
io const integer = func (value: U32) : U32 => return left.twice (id value)
io const floating = func (value: F32) : F32 => return right.twice (id value)
io const answer = left.answer
"##,
            ),
            (
                "left.sq",
                r##"import * as shared from "./shared"
const twice = func (value: U32) : U32 => return shared.twice (shared.identity value)
const answer = shared.answer
"##,
            ),
            (
                "right.sq",
                r##"import * as shared from "./shared"
const twice = func (value: F32) : F32 => return shared.twice (shared.identity value)
"##,
            ),
            (
                "shared.sq",
                r##"const identity = func value => return value
const twice = func value => return value + value
const answer = 42
"##,
            ),
        ],
        &BuildOptions::default(),
    );
    let mut guest = instantiate(&build);
    assert_call(&mut guest, "integer", U32(21), U32(42));
    assert_call(&mut guest, "integer", U32(u32::MAX), U32(u32::MAX - 1));
    assert_call(&mut guest, "floating", F32(1.25), F32(2.5));
    assert_read(&guest, "answer", U32(42));
    assert_eq!(
        build
            .raw_response
            .get("files")
            .and_then(|value| value.as_u64()),
        Some(5)
    );
}

#[test]
fn aliases_preserve_producer_identities() {
    let build = project(
        [
            (
                "main.sq",
                r##"import * as arithmetic from "./arithmetic"
import { identity } from "./arithmetic"
const alias = arithmetic.identity
io const identity_entry = alias
io const subtract_entry = func (value: U32) : U32 => return arithmetic.subtract 20 value
io const grouped = func (value: U32) : U32 => return (arithmetic).identity value
"##,
            ),
            (
                "arithmetic.sq",
                r##"const identity = func (value: U32) : U32 => return value
const subtract = func left => return func right => return @u32.sub left right
"##,
            ),
        ],
        &no_prelude(),
    );
    let mut guest = instantiate(&build);
    assert_call(&mut guest, "identity_entry", U32(42), U32(42));
    assert_call(&mut guest, "subtract_entry", U32(22), U32(u32::MAX - 1));
    assert_call(&mut guest, "grouped", U32(37), U32(37));
}

#[test]
fn projected_views_and_self_methods_resolve_at_importing_callers() {
    let build = project(
        [
            (
                "main.sq",
                r#"import * as op from "./operations"
type Data = { items: #[U32] }
type Nested = { inner: Data }
io run (n: U32): U32 =>
  let v: Data = { items: #[1, 2] }
  v := op.reset v
  let w: Nested = { inner: v }
  w := op.add n w
  return op.sum w.inner
"#,
            ),
            (
                "operations.sq",
                r#"pub func reset (own v) =>
  v.items := self.truncate 0
  return v
pub func add (x: U32) -> (own v) =>
  v.inner.items := self.push x
  return v
pub func sum v => total &v.items[..]
func total (xs: &[U32]) =>
  let sum = 0
  for x in xs:
    sum := self + x
  return sum
"#,
            ),
        ],
        &BuildOptions::default(),
    );
    assert_call(&mut instantiate(&build), "run", U32(42), U32(42));
}
