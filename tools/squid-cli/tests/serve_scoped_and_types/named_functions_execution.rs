use super::helpers::*;

#[test]
fn curried_calls_and_partial_applications() {
    let mut guest = cli(
        r####"func add (left: U32) -> (right: U32) : U32 => return @u32.add left right
const plus_two = add 2
const identity = func value => return value
io apply (value: U32) : U32 => return identity (plus_two value)
io answer () : U32 => return add 20 22
"####,
        &without_prelude(),
    );
    check(&mut guest, "answer", AbiValue::Unit, 42u32);
    for value in [0u32, 1, 40, 100] {
        check(&mut guest, "apply", value, value + 2);
    }
}

#[test]
fn forward_references_and_recursion() {
    let mut guest = cli(
        r####"io forward (value: U32) : U32 => return later value
func sum (value: U32) : U32 => return if @u32.eq value 0 then 0 else @u32.add value (sum (@u32.sub value 1))
func even (value: U32) : Bool => return if @u32.eq value 0 then true else odd (@u32.sub value 1)
func odd (value: U32) : Bool => return if @u32.eq value 0 then false else even (@u32.sub value 1)
func later (value: U32) : U32 => return sum value
io parity (value: U32) : Bool => return even value
"####,
        &without_prelude(),
    );
    for value in [0u32, 1, 2, 6, 12] {
        check(&mut guest, "forward", value, value * (value + 1) / 2);
        check(&mut guest, "parity", value, value % 2 == 0);
    }
}

#[test]
fn tag_decorates_the_whole_function() {
    let mut guest = cli(
        r####"const decorate = func function => return func (value: U32) => return @u32.add (function value) 1
@[decorate]
io increment (value: U32) : U32 => return value
"####,
        &without_prelude(),
    );
    for value in [0u32, 1, 41, 100] {
        check(&mut guest, "increment", value, value + 1);
    }
}

#[test]
fn named_function_tags_reject_type_changes() {
    for wrapper in [
        "func f => return 42",
        "func f => return func () => return 42",
        "func f => return func (x: U32) => return true",
    ] {
        reject(
            &format!(
                "const replace = {wrapper}\n@[replace]\nio identity (x: U32): U32 => return x\n"
            ),
            "type_mismatch",
            &without_prelude(),
        );
    }
}

#[test]
fn private_functions_stay_private_through_failed_edits() {
    let accepted = r####"import { increment as renamed } from "./library"
import * as library from "./library"
io answer (value: U32) : U32 => return @u32.add (renamed value) (library.increment value)
"####;
    let (_temp, mut compiler) = project(
        without_prelude(),
        &[
            ("main.sq", accepted),
            (
                "library.sq",
                r####"private func hidden (value: U32) : U32 => return @u32.add value 2
func increment (value: U32) : U32 => return hidden value
"####,
            ),
        ],
    );
    let mut guest = instantiate(&compiler.build().unwrap());
    for value in [0u32, 1, 40] {
        check(&mut guest, "answer", value, (value + 2) * 2);
    }
    for (source, code) in [
        (
            "import { hidden } from \"./library\"\nio answer () : U32 => return hidden 40\n",
            "unknown_export",
        ),
        (
            "import * as library from \"./library\"\nio answer () : U32 => return library.hidden 40\n",
            "unknown_value",
        ),
        (
            "export { hidden } from \"./library\"\nio answer () : U32 => return 42\n",
            "unknown_export",
        ),
    ] {
        compiler.update("main.sq", source);
        let rejected = compiler.build().unwrap();
        rejected.assert_fails_with_code(code);
        assert!(rejected.wasm.is_none());
    }
    compiler.revert("main.sq");
    check(
        &mut instantiate(&compiler.build().unwrap()),
        "answer",
        40u32,
        84u32,
    );
    compiler.close().unwrap();
}

#[test]
#[ignore = "Pending the traits redesign in tasks/LANGUAGE_COHERENCE.md"]
fn qualified_functions_and_explicit_predicates() {
    for declaration in [
        "const eq: a -> a -> Bool where { Eq a } = func left -> right => return Eq.eq left right",
        "func eq (left: a) -> (right: a): Bool where { Eq a } => return Eq.eq left right",
    ] {
        let source = r####"type Eq a is contract = { const eq: a -> a -> Bool }
impl Unsigned: Eq U32 = { const eq = func left -> right => return @u32.eq left right }
type Box is data = $Box U32
func Box.from (value: U32): Box => return $Box value
const Box.zero = $Box 0
func from (value: U32): Box => return @type.result "from" value
func unbox (box: Box): U32 => return case box of
  $Box value => value
${declaration}
type Trace is effect = { trace: U32 -> Unit }
func traced (value: U32): U32 ! {Trace} => return do:
  Trace.trace value
  break value
io equal (value: U32): Bool => return eq value 42
io answer (): U32 => return @u32.add (unbox (from 42)) (unbox Box.zero)
const provider = @effect.provider Trace.trace (func value => return ())
io effectful (value: U32): U32 => return do provider:
  break traced value
"####
            .replace("${declaration}", declaration);
        let mut guest = cli(&source, &without_prelude());
        check(&mut guest, "answer", AbiValue::Unit, 42u32);
        check(&mut guest, "equal", 42u32, true);
        check(&mut guest, "equal", 41u32, false);
        check(&mut guest, "effectful", 42u32, 42u32);
    }
    reject(
        "func invalid (value: a): a where {} => return value.field\n",
        "missing_predicate",
        &without_prelude(),
    );
}
