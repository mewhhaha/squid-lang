use squid_cli::test_harness::{
    AbiValue::{Bool, F32, U32, Unit},
    BuildOptions, compile_project,
};

use super::helpers::{call, instantiate, no_prelude, reject, reject_with, run, run_with};

#[test]
fn standard_operators_need_a_prelude_or_lexical_declaration() {
    for (source, code) in [
        ("io const answer = 20 >< 22\n", "unknown_operator"),
        (
            "infixl 60 (+) = add\nio const answer = 20 + 22\n",
            "GPU_FRONTEND_SYNTAX_ERROR",
        ),
        (
            "io const answer = func () => return 20 + 22\n",
            "unknown_operator",
        ),
        (
            "func inc x => x\nio const answer = func () => return 40 |> inc\n",
            "unknown_operator",
        ),
    ] {
        reject_with(source, code, None, &no_prelude());
    }
    let mut guest = run_with(
        r#"func (+) (a: U32) -> (b: U32): U32 => @u32.add a b
func (|>) value -> f => @pipe value f
func inc (x: U32): U32 => x + 2
io const answer = func (): U32 => 40 |> inc
io const logic = func (): Bool => true and (not false)
"#,
        &no_prelude(),
    );
    call(&mut guest, "answer", Unit, U32(42));
    call(&mut guest, "logic", Unit, Bool(true));
}

#[test]
fn lexical_precedence_and_associativity() {
    reject(
        "io const bad = func () => 1 == 1 == true\n",
        "operator_associativity",
    );
    reject(
        "func id x => x\nio const bad = func () => 1 |> id <| 2\n",
        "operator_associativity",
    );
    let mut guest = run(r#"func (++) (a: U32) -> (b: U32): U32 => a * 10 + b
func (*+) (a: U32) -> (b: U32): U32 => a * b + 1
func (**) (base: U32) -> (exp: U32): U32 =>
  let acc = 1
  for _ in 0..exp:
    acc := self * base
  return acc
func inc (x: U32): U32 => x + 1
func dbl (x: U32): U32 => x * 2
func as_u32 (b: Bool): U32 => if b then 1 else 0
io const prec_test = func (): U32 => 1 ++ 2 *+ 3
io const pow_right = func (): U32 => 2 ** 3 ** 2
io const mul_pow = func (): U32 => 3 * 2 ** 3
io const pipe_left = func (): U32 => 5 |> inc |> dbl
io const pipe_right = func (): U32 => dbl <| inc <| 5
io const not_pipe = func (): U32 => not false |> as_u32
io const not_cmp = func (): Bool => not 1 == 2
"#);
    for (name, expected) in [
        ("prec_test", 17),
        ("pow_right", 512),
        ("mul_pow", 24),
        ("pipe_left", 12),
        ("pipe_right", 12),
        ("not_pipe", 1),
    ] {
        call(&mut guest, name, Unit, U32(expected));
    }
    call(&mut guest, "not_cmp", Unit, Bool(true));
}

#[test]
fn first_class_and_shadowed_operators() {
    let mut guest = run(
        r#"func fold (f: U32 -> U32 -> U32) -> (init: U32) -> (xs: #[U32]): U32 =>
  let acc = init
  for x in xs:
    acc := f self x
  return acc
func make_op (k: U32): U32 -> U32 -> U32 => func a -> b => a * k + b
const (><) = make_op 10
io const hof_sum = func (): U32 => fold (+) 0 #[10, 20, 12]
io const partial_op = func (): U32 =>
  let add10 = (+) 10
  return add10 32
io const ignore_named_add = func (): U32 =>
  let add = func left -> right => @u32.sub left right
  return 20 + 22
io const local_shadow = func (): U32 =>
  let (+) = func (a: U32) -> (b: U32): U32 => @u32.mul a b
  return 6 + 7
io const closure_op = func (): U32 => 4 >< 2
"#,
    );
    for name in [
        "hof_sum",
        "partial_op",
        "ignore_named_add",
        "local_shadow",
        "closure_op",
    ] {
        call(&mut guest, name, Unit, U32(42));
    }
}

#[test]
fn custom_operator_dispatch_and_owned_operands() {
    let mut guest = run(r#"func (++) left -> right => @type.call "concat" left right
type Combine a is trait = { combine: a -> a -> a }
type Box is data = $Box U32
const Box.Combine: Combine Box = { combine: func ($Box a) -> ($Box b) => $Box (a + b) }
func (<+>) left -> right => @type.call "combine" left right
func combine3 (x: a): a where { Combine a } => x <+> x <+> x
func (<<+) (xs: own #[U32]) -> (x: U32): #[U32] => xs.push x
type Tick is effect = U32 -> Unit
func check_eq (x: a) -> (y: a): Unit ! { Tick } where { Combine a } =>
  use Tick 1
  return ()

io const arr_cat = func (): U32 =>
  let out = #[10, 20] ++ #[12]
  return out.at 0 + out.at 1 + out.at 2
io const trait_op = func (): U32 =>
  let $Box v = combine3 ($Box 14)
  return v
io const own_op = func (): U32 =>
  let buf: #[U32] = #[]
  buf := self <<+ 10 <<+ 32
  return buf.at 0 + buf.at 1
io const effectful_arg_op = func (): U32 =>
  let count = 0
  handler on_tick: Tick => func (n: U32) =>
    count := self + n
    return ()
  let _ = (func (): Unit ! { Tick } =>
    use check_eq ($Box (40 + 2)) (($Box 20) <+> ($Box 22))
    return ()
  ).handle on_tick
    .run ()
  return count
"#);
    for name in ["arr_cat", "trait_op", "own_op"] {
        call(&mut guest, name, Unit, U32(42));
    }
    call(&mut guest, "effectful_arg_op", Unit, U32(1));
}

#[test]
fn custom_operators_import_alias_reexport_and_qualified_lookup() {
    let built = compile_project(
        [
            (
                "ops.sq",
                r#"func (++) (a: U32) -> (b: U32): U32 => a * 10 + b
func (+~) (a: U32) -> (b: U32): U32 => a + b + 1
func (<+>) left -> right => @type.call "concat" left right
"#,
            ),
            (
                "reexport.sq",
                r#"export { (++), (<+>) } from "./ops"
"#,
            ),
            (
                "main.sq",
                r#"import { (++), (<+>) } from "./reexport"
import { (+~) as (+|) } from "./ops"
import * as ops from "./ops"
io const a = func (): U32 => 4 ++ 2
io const b = func (): U32 => 20 +| 21
io const c = func (): U32 => ops.(++) 4 2
io const d = func (): U32 =>
  let out = #[10, 20] <+> #[12]
  return out.at 0 + out.at 1 + out.at 2
"#,
            ),
        ],
        "main.sq",
        &BuildOptions::default(),
    )
    .unwrap();
    let mut guest = instantiate(&built);
    for name in ["a", "b", "c", "d"] {
        call(&mut guest, name, Unit, U32(42));
    }
}

#[test]
fn backtick_infix_functions() {
    reject(
        "func f (a: U32) -> (b: U32): U32 => a + b\nio const bad = func (): U32 => 1 `f 2\n",
        "GPU_FRONTEND_SYNTAX_ERROR",
    );
    reject(
        "io const bad = func (): U32 => 1 `` 2\n",
        "GPU_FRONTEND_SYNTAX_ERROR",
    );
    let mut guest = run(r#"func blend (a: U32) -> (b: U32): U32 => a * 10 + b
func sub_u (a: U32) -> (b: U32): U32 => a - b
func inc (x: U32): U32 => x + 1
func (**) (base: U32) -> (exp: U32): U32 =>
  let acc = 1
  for _ in 0..exp:
    acc := self * base
  return acc
func push_in (xs: own #[U32]) -> (x: U32): #[U32] => xs.push x
func eq_u (a: U32) -> (b: U32): Bool => a == b
func apply_fn (x: U32) -> (f: U32 -> U32): U32 => f x

io const basic = func (): U32 => 4 `blend` 2
io const left_assoc = func (): U32 => 10 `sub_u` 3 `sub_u` 2
io const prec_over_mul = func (): U32 => 2 * 1 `blend` 5 + 1
io const prec_over_pow = func (): U32 => 2 ** 1 `U32.add` 2
io const looser_than_app = func (): U32 => inc 3 `blend` inc 1
io const type_qual = func (): U32 => 40 `U32.add` 2 `U32.bit_or` 0
io const type_qual_f32 = func (): F32 => 50.0 `F32.min` 42.0 `F32.max` 10.0
io const local_closure = func (): U32 =>
  let k = 10
  let comb = func (a: U32) -> (b: U32): U32 => a * k + b
  return 4 `comb` 2
io const own_backtick = func (): U32 =>
  let xs: #[U32] = #[10]
  xs := self `push_in` 32
  return xs.at 0 + xs.at 1
io const not_backtick = func (): Bool => not 1 `eq_u` 2 and true
io const rhs_lambda = func (): U32 => 21 `apply_fn` func x => x * 2
io const in_array = func (): U32 =>
  let xs = #[1 `blend` 2, 3 `blend` 0]
  return xs[0] + xs[1]
"#);
    for (name, expected) in [
        ("basic", 42),
        ("left_assoc", 5),
        ("prec_over_mul", 31),
        ("prec_over_pow", 8),
        ("looser_than_app", 42),
        ("type_qual", 42),
        ("local_closure", 42),
        ("own_backtick", 42),
        ("rhs_lambda", 42),
        ("in_array", 42),
    ] {
        call(&mut guest, name, Unit, U32(expected));
    }
    call(&mut guest, "type_qual_f32", Unit, F32(42.0));
    call(&mut guest, "not_backtick", Unit, Bool(true));

    let built = compile_project(
        [
            (
                "ops.sq",
                r#"func combine (a: U32) -> (b: U32): U32 => a * 10 + b
"#,
            ),
            (
                "main.sq",
                r#"import * as ops from "./ops"
io const answer = func (): U32 => 4 `ops.combine` 2
"#,
            ),
        ],
        "main.sq",
        &BuildOptions::default(),
    )
    .unwrap();
    call(&mut instantiate(&built), "answer", Unit, U32(42));
}

#[test]
fn polymorphic_associated_binary_operators_borrow_without_escape() {
    let mut guest = run(r#"type Box is data = $Box { xs: #[U32] }
func push_box (b: own Box): Box =>
  b.xs := @storage.push self 1
  return b
func step policy -> (own access) =>
  let acc: F32 = 0.0
  for i in 0..3:
    let h: F32 = policy.rise access () 1.0 2.0 + 0.5
    let nested: F32 = policy.stack_top (policy.rise access ()) 1.0 + 0.5
    acc := self + h + nested
    access.b := push_box self
  return (access, acc)
io const answer = func (): U32 =>
  let a = { b: $Box { xs: #[] } }
  let p = {
    rise: func _ -> _ -> (x: F32) -> (z: F32) => x + z,
    stack_top: func g -> (x: F32) => g x 2.0,
  }
  let (r, acc) = step p a
  return r.b.xs.length + F32.to_u32 acc
"#);
    call(&mut guest, "answer", Unit, U32(24));
    reject(
        r#"type Holder a is data = $Holder { items: #[a] }
func Holder.add (h: Holder a) -> (i: U32): a => h.items[i]
func bad (own h) -> (v: #[U32]) =>
  let elem = h + 0
  h.items := @storage.push self v
  return elem
io const answer = func (): U32 =>
  let h = $Holder { items: #[#[1]] }
  let e = bad h #[2]
  return e[0]
"#,
        "aliased_update",
    );
}
