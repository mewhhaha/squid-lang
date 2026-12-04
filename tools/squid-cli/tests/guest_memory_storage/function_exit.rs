use super::helpers::run;
use squid_cli::test_harness::AbiValue::{Bool, U32, Unit};

#[test]
fn return_finishes_nearest_do() {
    let mut guest = run(r#"io const answer = func (flag: Bool) : U32 => do:
  let inner = do:
    if flag:
      return 7
    return 3
  return inner + 1
"#);
    assert_eq!(guest.call("answer", Bool(true)).unwrap(), U32(8));
    assert_eq!(guest.call("answer", Bool(false)).unwrap(), U32(4));
}

#[test]
fn return_works_in_inferred_closures() {
    let mut guest = run(r#"const identity = func value => do:
  return value
io const generic = func () => identity 9
"#);
    assert_eq!(guest.call("generic", Unit).unwrap(), U32(9));
}

#[test]
fn constant_block_has_its_own_return_scope() {
    let mut guest = run(r#"const value: U32 = do:
  return 7
io answer (): U32 => value
"#);
    assert_eq!(guest.call("answer", Unit).unwrap(), U32(7));
}

#[test]
fn case_arm_return_stays_in_the_arm() {
    let mut guest = run(r#"io const choose = func (flag: Bool) : U32 => do:
  let count = 9
  case flag of
    true => do:
      return ()
    false => do:
      count := self + 1
  return count
io const nested = func (value: U32) : U32 => do:
  let inner = func (input: U32) : U32 => do:
    return input + 1
  return inner value + 10
io const expression_case = func (flag: Bool) : U32 => do:
  let choice = case flag of
    true => do:
      return 42
    false => do:
      return 7
  return choice + 1
"#);
    assert_eq!(guest.call("choose", Bool(true)).unwrap(), U32(9));
    assert_eq!(guest.call("choose", Bool(false)).unwrap(), U32(10));
    assert_eq!(guest.call("nested", U32(20)).unwrap(), U32(31));
    assert_eq!(guest.call("expression_case", Bool(true)).unwrap(), U32(43));
    assert_eq!(guest.call("expression_case", Bool(false)).unwrap(), U32(8));
}

#[test]
fn return_exits_do_and_break_exits_loop() {
    let mut guest = run(r#"io const choose = func (stop: Bool) : U32 => do:
  let inner = do:
    for index in 0..4:
      if stop:
        return 20
      break
    return 5
  return inner + 1
"#);
    assert_eq!(guest.call("choose", Bool(true)).unwrap(), U32(21));
    assert_eq!(guest.call("choose", Bool(false)).unwrap(), U32(6));
}

#[test]
fn return_exits_if_let_let_else_and_loop() {
    let mut guest = run(r#"io const matched = func (flag: Bool) : U32 => do:
  let candidate = if flag then $Some 42 else $Nothing
  if let $Some value = candidate:
    return value
  return 7
io const fallback = func (flag: Bool) : U32 => do:
  let $Some value = if flag then $Some 42 else $Nothing else:
    return 9
  return value
io const looped = func (flag: Bool) : U32 => do:
  for index in 0..3:
    if flag:
      return index + 40
  return 7
"#);
    for (name, yes, no) in [("matched", 42, 7), ("fallback", 42, 9), ("looped", 40, 7)] {
        assert_eq!(guest.call(name, Bool(true)).unwrap(), U32(yes));
        assert_eq!(guest.call(name, Bool(false)).unwrap(), U32(no));
    }
}
