use super::helpers::*;
use squid_cli::{
    project_client::{BuildOptions, ProjectClient},
    test_harness::AbiValue::{F32, U32, Unit},
    wasm_abi::GuestError,
};

#[test]
fn aliases_use_underlying_layout_dispatch_and_independent_instantiations() {
    with_cli_guest(ALIASES, |guest| {
        assert_eq!(number(guest, "answer", Unit), 42);
        assert_eq!(call(guest, "fraction", Unit), F32(1.5));
    });
}

#[test]
fn imported_aliases_survive_retained_revisions_type_changes_and_fresh_builds() {
    let (_dir, mut client) = project(bare());
    let original = "type Number = U32\ntype Pair a = (a, a)\nconst read = func (pair: Pair Number) => return @product.get pair 0\n";
    client.update("types.sq", original);
    let first = edit(
        &mut client,
        r#"import { Number, Pair, read } from "./types"
const pair: Pair Number = (42, 0)
io const answer = func () => return read pair
"#,
    );
    let noop = client.build().unwrap();
    assert_eq!(noop.assert_ok().wasm(), first.assert_ok().wasm());
    let revision = client.revision();
    client.update("types.sq", original.replace("= U32", "= F32"));
    let rejected = client.build().unwrap();
    assert_eq!(rejected.diagnostics[0].code, "type_mismatch");
    assert!(!rejected.ok);
    assert_eq!(client.revision(), revision);
    client.update("types.sq", original);
    let fixed = client.build().unwrap();
    assert_eq!(fixed.assert_ok().wasm(), first.wasm());
    assert_eq!(fresh(&client, bare()).assert_ok().wasm(), fixed.wasm());
    assert_eq!(number(&mut guest(&fixed), "answer", Unit), 42);
}

#[test]
fn aliases_freshen_shaped_parameters_and_latent_effect_rows() {
    with_cli_guest(SHAPED, |guest| {
        assert_eq!(number(guest, "answer", Unit), 42);
        for export in ["effectful", "carried"] {
            let value = guest
                .call_with_callback(export, |value| {
                    assert_eq!(value, U32(41));
                    Ok(U32(42))
                })
                .unwrap();
            assert_eq!(value, U32(42));
        }
    });
    reject_cli(
        "type Action a = Unit -> a ! {| e}\ntype Box is data = $Box (Action U32)\nio const answer = 42\n",
        "unbound_alias_row",
    );
}

#[test]
fn aliases_preserve_interfaces_in_serialized_dependency_bundles() {
    let dir = squid_cli::test_harness::TempProject::new().unwrap();
    dir.write("library.sq", "type Number = U32\ntype Pair a = (a, a)\nconst first = func (pair: Pair Number) => return @product.get pair 0\n").unwrap();
    let entry = dir
        .write(
            "main.sq",
            r#"import { first, Pair, Number } from "./library"
const input: Pair Number = (42, 0)
io const answer = func () => return first input
"#,
        )
        .unwrap();
    let archive = dir.path().join("dependencies.sqdep");
    bundle(&entry, &archive, &["--prelude", "none"]);
    let mut client = ProjectClient::open(
        entry,
        BuildOptions {
            dependencies: Some(archive),
            std_root: None,
            ..bare()
        },
    )
    .unwrap();
    let built = client.build().unwrap();
    assert!(stat(&built, "cachedModules") > 0);
    assert_eq!(number(&mut guest(&built), "answer", Unit), 42);
}

#[test]
fn aliases_retain_effect_identities_in_rows_and_arguments() {
    with_cli_guest(EFFECTS, |guest| {
        assert_eq!(number(guest, "answer", Unit), 42);
        assert_eq!(call(guest, "fraction", Unit), F32(1.5));
    });
}

#[test]
fn generic_receiver_calls_select_caller_type_members_without_importing_type() {
    let (_dir, mut client) = project(BuildOptions::default());
    client.update(
        "mix.sq",
        "const halfway = func a => return func b => return a.lerp b 0.5\n",
    );
    let result = edit(&mut client, RECEIVER);
    assert_eq!(call(&mut guest(&result), "main", F32(4.0)), F32(2.0));
}

#[test]
fn named_indirect_operator_captured_and_constant_calls_follow_edits() {
    let options = BuildOptions::default();
    let (_dir, mut client) = project(options.clone());
    for offset in [0, 10, 0] {
        let result = edit(
            &mut client,
            CALLS
                .replace("${offset}", &offset.to_string())
                .replace("${offset + 3}", &(offset + 3).to_string()),
        );
        assert_eq!(
            result.assert_ok().wasm(),
            fresh(&client, options.clone()).assert_ok().wasm()
        );
        let mut guest = guest(&result);
        for (name, input, expected) in [
            ("named_over", 40, 42 + offset),
            ("indirect", 10, 16),
            ("operator", 37, 42 + offset),
            ("captured", 20, 42 + offset),
            ("closure_constant", 30, 36 + 2 * offset),
        ] {
            assert_eq!(number(&mut guest, name, U32(input)), expected);
        }
    }
}

#[test]
fn scalar_captures_preserve_early_exits_loop_reentry_callbacks_and_failed_edits() {
    let options = BuildOptions::default();
    let (_dir, mut client) = project(options.clone());
    let edited = CAPTURES.replace("break seed + reply[1]", "break seed + 1 + reply[1]");
    for (revision, source) in [CAPTURES, &edited, CAPTURES].into_iter().enumerate() {
        let built = edit(&mut client, source);
        if revision == 0 {
            assert!(!edit(&mut client, source.replace("break sum", "break missing")).ok);
        }
        let mut fresh_client = ProjectClient::open(client.entry(), options.clone()).unwrap();
        assert_eq!(
            built.assert_ok().wasm(),
            edit(&mut fresh_client, source).assert_ok().wasm()
        );
        let mut guest = guest(&built);
        let host = |count, fail_at| {
            move |value| {
                let U32(value) = value else {
                    panic!("expected U32")
                };
                if Some(value) == fail_at {
                    return Err(GuestError::Runtime("private scalar callback failed".into()));
                }
                Ok(if value == 0 {
                    words([41, count])
                } else {
                    words([value - 1, value])
                })
            }
        };
        let mut warmed = None;
        for count in [8, 200, 8] {
            let expected = count * 41
                + count * (count - 1)
                + 2 * (count / 2)
                + if revision == 1 { count / 2 } else { 0 };
            assert_eq!(
                guest.call_with_callback("run", host(count, None)).unwrap(),
                U32(expected)
            );
            let bytes = memory_bytes(&guest);
            assert!(bytes <= *warmed.get_or_insert(bytes) + 65536);
        }
        let error = guest
            .call_with_callback("run", host(8, Some(2)))
            .unwrap_err();
        assert!(
            error.to_string().contains("private scalar callback failed"),
            "{error}"
        );
        assert_eq!(
            guest.call_with_callback("run", host(0, None)).unwrap(),
            U32(0)
        );
        let F32(value) = guest
            .call_with_callback("floating", |_| Ok(floats([-0.0])))
            .unwrap()
        else {
            panic!("expected F32")
        };
        assert_eq!(value.to_bits(), (-0.0_f32).to_bits());
        assert!(memory_bytes(&guest) <= warmed.unwrap() + 65536);
    }
}

#[test]
fn retained_callers_validate_scalar_constants_through_edits_traps_and_reverts() {
    let (_dir, mut retained) = project(bare());
    for (offset, other) in [
        ("21", 0),
        ("21", 1),
        ("20", 1),
        ("@u32.div 1 0", 1),
        ("21", 0),
    ] {
        let result = edit(
            &mut retained,
            SCALAR
                .replace("${offset}", offset)
                .replace("${other}", &other.to_string()),
        );
        assert_eq!(
            result.assert_ok().wasm(),
            fresh(&retained, bare()).assert_ok().wasm()
        );
        let mut guest = guest(&result);
        if offset.contains("div") {
            trap(guest.call("answer", U32(1)));
        } else {
            assert_eq!(
                number(&mut guest, "answer", U32(1)),
                offset.parse::<u32>().unwrap() * 2 + 2
            );
        }
        assert_eq!(number(&mut guest, "unrelated", Unit), other);
    }
}

#[test]
fn runtime_body_cutoff_rebuilds_executable_and_staged_results() {
    let (_dir, mut retained) = project(bare());
    retained.update("main.sq", CUTOFF);
    for (op, amount) in [("add", 1), ("add", 2), ("sub", 2), ("div", 0), ("add", 1)] {
        retained.update(
            "values.sq",
            format!("const adjust = func (value: U32) => return @u32.{op} value {amount}\n"),
        );
        let result = retained.build().unwrap();
        assert_eq!(
            result.assert_ok().wasm(),
            fresh(&retained, bare()).assert_ok().wasm()
        );
        if op == "div" {
            instantiate_traps(&result);
            continue;
        }
        let mut guest = guest(&result);
        let expected = if op == "add" {
            20 + amount
        } else {
            20 - amount
        };
        assert_eq!(number(&mut guest, "warm", U32(20)), expected);
        assert_eq!(number(&mut guest, "answer", U32(20)), expected + 40);
        assert_eq!(guest.read_constant("folded").unwrap(), U32(expected));
    }
}

#[test]
fn semantic_worker_counts_preserve_wasm_execution_and_failed_diagnostics() {
    let (dir, _) = project(bare());
    let options = |workers| BuildOptions {
        semantic_workers: Some(workers),
        ..bare()
    };
    let mut retained = [1, 2, 4]
        .map(|workers| ProjectClient::open(dir.path().join("main.sq"), options(workers)).unwrap());
    let source = |seed: u32| WORKERS.replace("${seed}", &seed.to_string());
    let mut original = Vec::new();
    for seed in [1, 3, 1, 1] {
        let outputs = retained.each_mut().map(|client| {
            let result = edit(client, source(seed));
            let mut guest = guest(&result);
            for value in [0, 7, u32::MAX] {
                assert_eq!(
                    number(&mut guest, "run", U32(value)),
                    value.wrapping_mul(4).wrapping_add(seed + 9)
                );
            }
            for value in [0, 1, 8] {
                assert_eq!(number(&mut guest, "recursive", U32(value)), 42);
            }
            result.wasm.unwrap()
        });
        assert_eq!(outputs[0], outputs[1]);
        assert_eq!(outputs[0], outputs[2]);
        assert_eq!(
            fresh(&retained[0], options(4)).assert_ok().wasm(),
            outputs[0]
        );
        if seed == 1 {
            original.clone_from(&outputs[0]);
        }
    }
    let diagnostics = retained.each_mut().map(|client| {
        let rejected = edit(client, source(1) + "const unused: U32 = true\n");
        assert!(!rejected.ok);
        assert_eq!(edit(client, source(1)).assert_ok().wasm(), original);
        rejected
            .diagnostics
            .into_iter()
            .map(|diag| diag.raw)
            .collect::<Vec<_>>()
    });
    assert_eq!(diagnostics[0], diagnostics[1]);
    assert_eq!(diagnostics[0], diagnostics[2]);
}

#[test]
fn semantic_worker_counts_reject_invalid_values() {
    for value in [0, 17] {
        let err = ProjectClient::open(
            "/main.sq",
            BuildOptions {
                semantic_workers: Some(value),
                ..bare()
            },
        )
        .err()
        .unwrap();
        assert!(err.contains("InvalidServeArguments"), "{err}");
    }
    for value in ["1.5", "NaN"] {
        assert!(
            BuildOptions::from_project_flags(&["--semantic-workers".into(), value.into()]).is_err()
        );
    }
}

#[test]
fn semantic_worker_profiling_does_not_change_wasm() {
    let (dir, _) = project(bare());
    let source = WORKERS.replace("${seed}", "1");
    let outputs = [false, true].map(|profile_backend| {
        let mut client = ProjectClient::open(
            dir.path().join("main.sq"),
            BuildOptions {
                profile_backend,
                semantic_workers: Some(4),
                ..bare()
            },
        )
        .unwrap();
        edit(&mut client, &source).assert_ok().wasm().to_vec()
    });
    assert_eq!(outputs[0], outputs[1]);
}

const ALIASES: &str = r###"
type Number = U32
type Pair a = (a, a)
type Value = Box Number
type Box a is data = $Box { value: a }
const Box.read = func box => return func () => return box.value
const first = func (pair: Pair a) => return @product.get pair 0
const number: Value = $Box { value: 40 }
io const answer = func () => return @u32.add (number.read ()) (first (2, 3))
io const fraction = func () => return first (1.5, 2.5)
"###;

const SHAPED: &str = r###"
type Pair [a, b] = (a, b)
type Action a = Unit -> a ! {| e}
type Carry f is data = $Carry f
const first = func (pair: Pair [a, b]) => return @product.get pair 0
const invoke = func (action: Action a) => return action ()
const packed = func (carry: Carry (Action a)) => return case carry of
  $Carry action => action ()
io const answer = func () => return invoke (func () => return first (42, true))
io const effectful = func (send: U32 -> U32 ! {Foreign}) => return invoke (func () => return send 41)
io const carried = func (send: U32 -> U32 ! {Foreign}) => return packed ($Carry (func () => return send 41))
"###;

const EFFECTS: &str = r###"
type Number = U32
type Identity a = a
type Signal a is effect = { get: Unit -> a }
const read: Unit -> a ! {Signal.get a} = func () => return Signal.get a ()
const number: Unit -> Number ! {Signal.get Number} = func () => return Signal.get Number ()
io const answer = func () : U32 => return do (@effect.provider (Signal.get (Identity Number)) (func () => return 21)):
  break @u32.add (read ()) (number ())
io const fraction = func () : F32 => return do (@effect.provider (Signal.get (Identity F32)) (func () => return 1.5)):
  break read ()
"###;

const RECEIVER: &str = r###"import * as mix from "./mix"
type Gauge is data = $Gauge F32
const Gauge.lerp = func (a: Gauge) => return func (b: Gauge) => return func (t: F32) => return do:
  let $Gauge x = a
  let $Gauge y = b
  break $Gauge (x + (y - x) * t)
io const main = func (x: F32) : F32 => return do:
  let $Gauge v = mix.halfway ($Gauge 0.0) ($Gauge x)
  break v
"###;

const CALLS: &str = r###"
type Vec is data = $Vec U32
const Vec.add = func (left: Vec) => return do:
  let $Vec x = left
  break func (right: Vec) : Vec => return do:
    let $Vec y = right
    break $Vec (x + y + ${offset})
const adder = func (x: U32) => return do:
  break func (y: U32) : U32 => return x + y + ${offset}
const twice = func (f: U32 -> U32) => return func (x: U32) : U32 => return f (f x)
const shift = (func (k: U32) => return func (y: U32) : U32 => return y + k) ${offset + 3}
io const named_over = func (v: U32) : U32 => return adder v 2
io const indirect = func (v: U32) : U32 => return twice (func (y: U32) => return y + 3) v
io const closure_constant = func (v: U32) : U32 => return twice shift v
io const operator = func (v: U32) : U32 => return do:
  let $Vec total = $Vec v + $Vec 5
  break total
io const captured = func (v: U32) : U32 => return do:
  let step = func (y: U32) => return y * 2
  let apply = func (g: U32 -> U32) => return g v
  break apply step + adder 1 1
"###;

const CAPTURES: &str = r###"
io const run = func (host: U32 -> Array U32 ! {Foreign}) => return do:
  use initial <- host 0
  let seed = if 0 < initial.length then initial[0] else 0
  let count = if 1 < initial.length then initial[1] else 0
  let worker = func (value: U32) => return do:
    use reply <- host (value + 1)
    let local = #[value, value + 1]
    let pressure = @array.fill 8192 value
    if value % 2 == 0:
      if 0 < reply.length:
        break seed + reply[0] + local[0] + pressure[0] - value
      break 0
    if 1 < reply.length:
      break seed + reply[1] + local[1] + pressure[0] - value
    break 0
  let sum = 0
  for index in 0..count:
    use produced <- worker index
    sum := self + produced
  break sum
io const floating = func (host: F32 -> Array F32 ! {Foreign}) => return do:
  use initial <- host 0.0
  let seed = if 0 < initial.length then initial[0] else 0.0
  let worker = func (value: F32) => return do:
    use reply <- host value
    let local = #[value]
    if value == 0.0:
      break seed
    if 0 < reply.length:
      break local[0] + reply[0]
    break 0.0
  use answer <- worker (-0.0)
  break answer
"###;

const SCALAR: &str = r###"const offset = ${offset}
const other = ${other}
io const answer = func (x: U32) => return @u32.add (@u32.add x offset) (@u32.add offset x)
io const unrelated = func () => return other
"###;

const CUTOFF: &str = r###"import * as values from "./values"
const unused = func (value: U32) => return @u32.sub (@u32.div value 1) 1
io const warm = func (value: U32) => return values.adjust value
io const answer = func (value: U32) => return @u32.add (values.adjust value) 40
io const folded: U32 = values.adjust 20
"###;

const WORKERS: &str = r###"
const a = func value => return @u32.add value ${seed}
const b = func value => return @u32.add value 2
const c = func value => return @u32.add value 3
const d = func value => return @u32.add value 4
const even: U32 -> U32 = func value => return if @u32.eq value 0 then 42 else odd (@u32.sub value 1)
const odd: U32 -> U32 = func value => return if @u32.eq value 0 then 42 else even (@u32.sub value 1)
io const run: U32 -> U32 = func value => return @u32.add (@u32.add (a value) (b value)) (@u32.add (c value) (d value))
io const recursive: U32 -> U32 = func value => return even value
"###;
