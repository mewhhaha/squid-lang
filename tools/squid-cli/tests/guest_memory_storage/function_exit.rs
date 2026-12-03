use super::helpers::{reject, run};
use squid_cli::test_harness::AbiValue::{Bool, U32, Unit};

#[test]
fn return_exits_function_and_break_finishes_nearest_do() {
    let mut guest = run(r#"io const answer = func (flag: Bool) : U32 => return do:
  let inner = do:
    if flag:
      return 7
    break 3
  break inner + 1
"#);
    assert_eq!(guest.call("answer", Bool(true)).unwrap(), U32(7));
    assert_eq!(guest.call("answer", Bool(false)).unwrap(), U32(4));
}

#[test]
fn return_works_in_inferred_closures() {
    let mut guest = run(r#"const identity = func value => return do:
  return value
io const generic = func () => return identity 9
"#);
    assert_eq!(guest.call("generic", Unit).unwrap(), U32(9));
}

#[test]
fn return_outside_function_has_exact_span() {
    let source = r#"const value = do:
  return 7
io const answer = value
"#;
    let start = source.find("return 7").unwrap();
    let result = reject(source, "return_outside_function");
    let diag = &result.diagnostics[0];
    assert_eq!((diag.start, diag.end), (start, start + "return 7".len()));
}

#[test]
fn statement_arm_return_stays_in_innermost_function() {
    let mut guest = run(r#"io const choose = func (flag: Bool) : U32 => return do:
  let count = 9
  case flag of
    true => do:
      return 7
    false => do:
      count := self + 1
  break count
io const nested = func (value: U32) : U32 => return do:
  let inner = func (input: U32) : U32 => return do:
    return input + 1
  break inner value + 10
io const expression_case = func (flag: Bool) : U32 => return do:
  let choice = case flag of
    true => do:
      return 42
    false => do:
      break 7
  break choice + 1
"#);
    assert_eq!(guest.call("choose", Bool(true)).unwrap(), U32(7));
    assert_eq!(guest.call("choose", Bool(false)).unwrap(), U32(10));
    assert_eq!(guest.call("nested", U32(20)).unwrap(), U32(31));
    assert_eq!(guest.call("expression_case", Bool(true)).unwrap(), U32(42));
    assert_eq!(guest.call("expression_case", Bool(false)).unwrap(), U32(8));
}

#[test]
fn break_value_exits_do_and_bare_break_exits_loop() {
    let mut guest = run(r#"io const choose = func (stop: Bool) : U32 => return do:
  let inner = do:
    for index in 0..4:
      if stop:
        break 20
      break
    break 5
  break inner + 1
"#);
    assert_eq!(guest.call("choose", Bool(true)).unwrap(), U32(21));
    assert_eq!(guest.call("choose", Bool(false)).unwrap(), U32(6));
}

#[test]
fn return_exits_if_let_let_else_and_loop() {
    let mut guest = run(r#"io const matched = func (flag: Bool) : U32 => return do:
  let candidate = if flag then $Some 42 else $Nothing
  if let $Some value = candidate:
    return value
  break 7
io const fallback = func (flag: Bool) : U32 => return do:
  let $Some value = if flag then $Some 42 else $Nothing else:
    return 9
  break value
io const looped = func (flag: Bool) : U32 => return do:
  for index in 0..3:
    if flag:
      return index + 40
  break 7
"#);
    for (name, yes, no) in [("matched", 42, 7), ("fallback", 42, 9), ("looped", 40, 7)] {
        assert_eq!(guest.call(name, Bool(true)).unwrap(), U32(yes));
        assert_eq!(guest.call(name, Bool(false)).unwrap(), U32(no));
    }
}
