use crate::helpers::{build, guest, no_prelude, overlay_guest, u32s};
use squid_cli::test_harness::{
    AbiValue::{self, *},
    BuildOptions, CompilerMode, GuestInstance, compile_expected_failure_with,
};
use squid_cli::wasm_abi::GuestError;
use std::sync::{Arc, Mutex};
const BOTTOM: &str = r#"
type Maybe a is data= $Just a| $None
const stop=func value=> return @panic "first-body"
const ignore=func value=> return 42
io const direct:Unit->U32=func()=> return do:
  let value=(@panic "callee") 1
  break 42
io const strict:Unit->U32=func()=> return stop 1 (@panic "later-arg")
io const product=func(flag:Bool)=> return do:
  let $Just value=if flag then $Just 42 else $None else:
    let stop=(@panic "product",0)
  break value
io const array=func(flag:Bool)=> return do:
  let $Just value=if flag then $Just 42 else $None else:
    let stop=#[0,@panic "array"]
  break value
io const merge=func(flag:Bool)=> return do:
  let value=42
  if flag:
    value:=@panic "merge"
  break value
io const changing=func(flag:Bool)=> return do:
  let value=42
  if flag:
    value:=@panic "merge"
  else:
    value:=1.5
  break value
io const deferred=func()=> return ignore (func()=> return @panic "suspended")
io const empty=func()=> return @array.length (@array.generate 0 (func(index:U32):U32=> return @panic "callback"))
io const ordered: (U32->U32 ! {Foreign}) -> U32 ! {Foreign}=func io=> return do:
  use (do:
    use first<-io 1
    @panic "callee"
  ) (do:
    use second<-io 2
    break 0
  )
  break 42
"#;
#[test]
fn eager_order_and_deferred_bottom_values() {
    let mut guest =
        GuestInstance::new(build(BOTTOM, &no_prelude(), CompilerMode::Cli).wasm()).unwrap();
    for _ in 0..20 {
        for (name, input, expected) in [
            ("product", Bool(true), U32(42)),
            ("array", Bool(true), U32(42)),
            ("merge", Bool(false), U32(42)),
            ("changing", Bool(false), F32(1.5)),
            ("deferred", Unit, U32(42)),
            ("empty", Unit, U32(0)),
        ] {
            assert_eq!(guest.call(name, input).unwrap(), expected, "{name}");
        }
        for (name, input, message) in [
            ("direct", Unit, "callee"),
            ("strict", Unit, "later-arg"),
            ("product", Bool(false), "product"),
            ("array", Bool(false), "array"),
            ("merge", Bool(true), "merge"),
            ("changing", Bool(true), "merge"),
        ] {
            assert_eq!(
                guest.call_expect_trap(name, input).site.unwrap().message,
                message
            );
        }
        let trace = Arc::new(Mutex::new(Vec::new()));
        let log = trace.clone();
        let result = guest.call_with_callback("ordered", move |value| {
            log.lock().unwrap().push(value.clone());
            Ok(value)
        });
        assert!(
            matches!(result, Err(GuestError::Trap { trap: Some(site), .. }) if site.message == "callee")
        );
        assert_eq!(*trace.lock().unwrap(), [U32(1)]);
    }
}
#[test]
fn bottom_prefixes_preserve_static_suffix_errors_and_guard_boundaries() {
    for (source, code) in [
        (
            "io const answer:Unit->U32=func()=> return do:\n  let stop=(@panic \"stop\",0)\n  let bad:U32=true\n  break 42\n",
            "type_mismatch",
        ),
        (
            "io const answer:Unit->U32=func()=> return @u32.add (@panic \"stop\") true\n",
            "type_mismatch",
        ),
        (
            "io const answer=func()=> return do:\n  let value=42 else:\n    let stop=@array.generate 0 (func(index:U32):U32=> return @panic \"callback\")\n  break value\n",
            "guard_fallthrough",
        ),
        (
            "const ignore=func value=> return 42\nio const answer=func()=> return do:\n  let value=42 else:\n    let stop=ignore (func()=> return @panic \"suspended\")\n  break value\n",
            "guard_fallthrough",
        ),
        (
            "io const answer=func(flag:Bool)=> return do:\n  let value=42\n  if flag:\n    value:=@panic \"stop\"\n  else:\n    value:=@panic \"stop\"\n  break 42\n",
            "entry_type",
        ),
    ] {
        let result = compile_expected_failure_with(source, code, &no_prelude());
        assert_eq!(result.diagnostics[0].code, code);
    }
}
#[test]
fn conditional_roots_survive_pressure_and_callback_failures() {
    let mut guest = guest(
        r#"
const choose = func (values: own Array U32) -> (branch: U32) => return do:
  if branch == 0:
    break values
  if branch == 1:
    if values.length > 0:
      if values[0] == 41:
        break values
      break @array.set values 0 77
    break values
  break @array.fill 64 branch
io const run = func (branch: U32) => return do:
  let values = @array.fill 64 41
  let selected = choose values branch
  for index in 0..200:
    let discarded = @array.fill 8192 index
    if discarded.at 8191 != index:
      @panic "pressure"
  break selected
io const suspend = func (host: Array U32 -> Array U32 ! {Foreign}) => return do:
  let selected = choose (@array.fill 64 41) 1
  use reply <- host selected
  break #[selected.at 0, reply.at 0]
io const trap = func (branch: U32) => return do:
  let selected = choose (@array.fill 64 41) branch
  if selected.at 0 == 41:
    @panic "selected trap"
  break selected.at 0
"#,
    );
    for branch in [0, 1, 2, 0, 1, 2] {
        assert_eq!(
            guest.call("run", U32(branch)).unwrap(),
            u32s([if branch < 2 { 41 } else { branch }; 64])
        );
    }
    assert_eq!(
        guest.call_expect_trap("trap", U32(0)).site.unwrap().message,
        "selected trap"
    );
    assert_eq!(guest.call("trap", U32(2)).unwrap(), U32(2));
    let good = |values| Ok(values);
    let expected = u32s([41, 41]);
    assert_eq!(guest.call_with_callback("suspend", good).unwrap(), expected);
    assert_callback_error(&mut guest, "suspend", "selected rejection");
    assert_eq!(guest.call_with_callback("suspend", good).unwrap(), expected);
}
#[test]
fn owned_cursor_snapshots_survive_pressure_and_callback_failures() {
    let mut guest = cursor_guest(
        r#"
io const lexical = func (seed: U32) => return do:
  let cursor = do:
    break { values: @array.fill 16 seed, index: 8192 }
  let saved = cursor
  cursor := { values: @array.fill 16 (seed + 1), index: 65536 }
  for index in 0..128:
    let pressure = @array.fill 8192 index
    if pressure[8191] != index:
      @panic "lexical pressure"
  let sv = saved.values
  let cv = cursor.values
  let si = saved.index % 16
  let ci = cursor.index % 16
  if si < sv.length and ci < cv.length:
    break #[sv[si], cv[ci]]
  break #[]
io const suspend = func (host: Array U32 -> Array U32 ! {Foreign}) => return do:
  let cursor = do:
    break { values: #[41, 42], index: 1 }
  let saved = cursor
  use next <- host cursor.values
  cursor := { values: next, index: 0 }
  let sv = saved.values
  let cv = cursor.values
  let si = saved.index
  let ci = cursor.index
  if si < sv.length and ci < cv.length:
    break #[sv[si], cv[ci]]
  break #[]
"#,
    );
    for _ in 0..3 {
        assert_eq!(
            guest
                .call_with_callback("suspend", |values| {
                    let Array(values) = values else {
                        panic!("expected array")
                    };
                    assert_eq!(Array(values.clone()), u32s([41, 42]));
                    Ok(u32s(values.into_iter().map(|value| {
                        let U32(value) = value else {
                            panic!("expected U32")
                        };
                        value + 100
                    })))
                })
                .unwrap(),
            u32s([42, 141])
        );
        assert_callback_error(&mut guest, "suspend", "reference cursor");
        assert_eq!(
            guest.call("lexical", U32(65536)).unwrap(),
            u32s([65536, 65537])
        );
    }
}
fn cursor_guest(source: &str) -> GuestInstance {
    overlay_guest(source, BuildOptions::default())
}
fn assert_callback_error(guest: &mut GuestInstance, name: &str, message: &'static str) {
    let result = guest.call_with_callback(name, move |_| Err(GuestError::Runtime(message.into())));
    assert!(
        matches!(result, Err(GuestError::Runtime(ref error)) if error.contains(message)),
        "{result:?}"
    );
}
const SCALAR_CURSOR: &str = r#"
io const snapshots = func (count: U32) => return do:
  let cursor = { index: 0, limit: count }
  let original = cursor
  let total = 0
  for index in 0..count:
    let saved = cursor
    if index == 7:
      break
    cursor := { index: self.index + 1, limit: self.limit }
    total := self + saved.index + cursor.index
  break #[total, original.index, cursor.index, cursor.limit]
io const nested = func (count: U32) => return do:
  let total = 0
  for outer in 0..count:
    let cursor = { index: outer, limit: count }
    for inner in 0..3:
      let old = cursor
      cursor := { index: self.index + inner, limit: self.limit }
      total := self + old.index + cursor.index
  break total
io const captured = func (count: U32) => return do:
  let cursor = { index: count, limit: count + 1 }
  let read = func () => return cursor.index
  cursor := { index: 999, limit: self.limit }
  break read () + cursor.index
io const references = func (seed: U32) => return do:
  let cursor = { value: #[seed, seed + 1], index: 0 }
  let saved = cursor
  cursor := { value: #[99, 100], index: 1 }
  for index in 0..64:
    let pressure = @array.fill 8192 index
    if pressure[8191] != index:
      @panic "pressure"
  let sv = saved.value
  let cv = cursor.value
  let si = saved.index
  let ci = cursor.index
  if si < sv.length and ci < cv.length:
    break #[sv[si], cv[ci]]
  break #[]
io const suspend = func (host: U32 -> U32 ! {Foreign}) => return do:
  let cursor = { index: 41, limit: 99 }
  let saved = cursor
  use next <- host cursor.index
  cursor := { index: next, limit: self.limit }
  break #[saved.index, cursor.index, saved.limit, cursor.limit]
"#;
#[test]
fn scalar_cursor_forks_branch_exits_nested_calls_and_heap_fallback() {
    let mut guest = cursor_guest(SCALAR_CURSOR);
    for count in [0, 1, 3, 7, 8, 64] {
        let iterations = count.min(7);
        assert_eq!(
            guest.call("snapshots", U32(count)).unwrap(),
            u32s([iterations * iterations, 0, iterations, count])
        );
        let mut total = 0;
        for outer in 0..count {
            let mut current = outer;
            for inner in 0..3 {
                let old = current;
                current += inner;
                total += old + current;
            }
        }
        assert_eq!(guest.call("nested", U32(count)).unwrap(), U32(total));
        assert_eq!(
            guest.call("captured", U32(count)).unwrap(),
            U32(count + 999)
        );
    }
    for seed in [0, 8192, 65536] {
        assert_eq!(
            guest.call("references", U32(seed)).unwrap(),
            u32s([seed, 100])
        );
    }
}
#[test]
fn scalar_cursor_snapshots_survive_host_errors_and_cleanup() {
    let mut guest = cursor_guest(SCALAR_CURSOR);
    fn advance(value: AbiValue) -> Result<AbiValue, GuestError> {
        assert_eq!(value, U32(41));
        Ok(U32(42))
    }
    let expected = u32s([41, 42, 99, 99]);
    assert_eq!(
        guest.call_with_callback("suspend", advance).unwrap(),
        expected
    );
    assert_callback_error(&mut guest, "suspend", "cursor host");
    assert_eq!(guest.call("captured", U32(41)).unwrap(), U32(1040));
    assert_eq!(
        guest.call_with_callback("suspend", advance).unwrap(),
        expected
    );
}
