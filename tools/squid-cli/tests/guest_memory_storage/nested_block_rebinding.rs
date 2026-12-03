use super::helpers::{as_u32, memory_bytes, reject, run, words};
use squid_cli::test_harness::AbiValue::{U32, Unit};

#[test]
fn statement_case_rebindings_carry_out() {
    let mut guest = run(r#"
type Beat is data = $Up | $Down
io const main = func (n: U32) : U32 => return do:
  let beat = if n > 0 then $Up else $Down
  let count = 0
  case beat of
    $Up => do:
      count := 7
    $Down => do:
      count := 3
  break count
io const one = func (n: U32) : U32 => return do:
  let beat = if n > 0 then $Up else $Down
  let count = 1
  case beat of
    $Up => do:
      count := 7
    $Down => do:
      let unused = 2
  break count
io const lone = func (n: U32) : U32 => return do:
  let count = 3
  case (n, n + 1) of
    (low, high) => do:
      count := low + high
  break count
"#);
    for (name, input, expected) in [
        ("main", 1, 7),
        ("main", 0, 3),
        ("one", 1, 7),
        ("one", 0, 1),
        ("lone", 4, 9),
    ] {
        assert_eq!(
            guest.call(name, U32(input)).unwrap(),
            U32(expected),
            "{name}({input})"
        );
    }
}

#[test]
fn case_arms_carry_fields_self_and_nested_rebindings() {
    let mut guest = run(r#"
type Beat is data = $Up | $Down
type Tri is data = $Rise | $Fall | $Still
io const fielded = func (n: U32) : U32 => return do:
  let beat = if n > 0 then $Up else $Down
  let held = { node: 5, other: 9 }
  case beat of
    $Up => do:
      held.node := 0
    $Down => do:
      held.node := self + 1
  break held.node + held.other
io const selfish = func (n: U32) : U32 => return do:
  let beat = if n > 0 then $Up else $Down
  let count = 10
  case beat of
    $Up => do:
      count := self + 1
      count := self * 2
    $Down => do:
      count := self - 1
  break count
io const nested = func (n: U32) : U32 => return do:
  let beat = if n > 0 then $Up else $Down
  let count = 0
  case beat of
    $Up => do:
      if n > 5:
        count := 50
      else:
        count := 5
    $Down => do:
      count := 1
  break count
io const three = func (n: U32) : U32 => return do:
  let beat = if n == 0 then $Fall else if n == 1 then $Rise else $Still
  let count = 0
  let other = 100
  case beat of
    $Rise => do:
      count := 7
    $Fall => do:
      count := 3
      other := 200
    $Still => do:
      count := 11
  break count + other
io const scalar = func (n: U32) : U32 => return do:
  let beat = if n > 0 then $Up else $Down
  let count = 4
  case beat of
    $Up => ()
    $Down => do:
      count := 9
  break count
io const guarded = func (n: U32) : U32 => return do:
  let count = 0
  case n of
    0 => do:
      count := 100
    m if m > 5 => do:
      count := m * 2
    _ => do:
      count := 1
  break count
io const retyped = func (n: U32) : U32 => return do:
  let beat = if n > 0 then $Up else $Down
  let ready = 1
  case beat of
    $Up => do:
      ready := n == 3
    $Down => do:
      ready := false
  break if ready then 1 else 0
"#);
    for (name, input, expected) in [
        ("fielded", 1, 9),
        ("fielded", 0, 15),
        ("selfish", 1, 22),
        ("selfish", 0, 9),
        ("nested", 9, 50),
        ("nested", 2, 5),
        ("nested", 0, 1),
        ("three", 0, 203),
        ("three", 1, 107),
        ("three", 2, 111),
        ("scalar", 1, 4),
        ("scalar", 0, 9),
        ("guarded", 0, 100),
        ("guarded", 9, 18),
        ("guarded", 3, 1),
        ("retyped", 3, 1),
        ("retyped", 2, 0),
        ("retyped", 0, 0),
    ] {
        assert_eq!(
            guest.call(name, U32(input)).unwrap(),
            U32(expected),
            "{name}({input})"
        );
    }
}

#[test]
fn direct_returns_and_loops_carry_case_rebindings() {
    let mut guest = run(r#"
type Beat is data = $Up | $Down
io const direct = func (n: U32) : U32 => return do:
  let beat = if n > 0 then $Up else $Down
  let count = 2
  case beat of
    $Up => do:
      count := self + 5
      break ()
    $Down => do:
      count := self + 1
  break count
io const looped = func (n: U32) : U32 => return do:
  let total = 0
  for index in 0..n:
    let beat = if index % 2 == 0 then $Up else $Down
    case beat of
      $Up => do:
        total := self + 10
      $Down => do:
        total := self + 1
  break total
io const breaking = func (n: U32) : U32 => return do:
  let total = 0
  for index in 0..10:
    let beat = if index < n then $Up else $Down
    case beat of
      $Up => do:
        total := self + 2
      $Down => do:
        total := self + 100
        break
  break total
"#);
    for (name, input, expected) in [
        ("direct", 1, 7),
        ("direct", 0, 3),
        ("looped", 5, 32),
        ("looped", 0, 0),
        ("breaking", 3, 106),
        ("breaking", 20, 20),
    ] {
        assert_eq!(
            guest.call(name, U32(input)).unwrap(),
            U32(expected),
            "{name}({input})"
        );
    }
}

#[test]
fn owned_case_rebindings_keep_guest_memory_stable() {
    let mut guest = run(r#"
type Bag is data = $Many (Array U32) | $One U32 | $Empty
io const owned = func (n: U32) : U32 => return do:
  let bag = if n % 3 == 0 then $Many (@array.generate (n % 40 + 8) (func index => return index + 1)) else if n % 3 == 1 then $One n else $Empty
  let values = @array.generate 12 (func index => return index)
  let total = 0
  case bag of
    $Empty => do:
      total := 5
    $One m => do:
      values := @array.generate (m % 9 + 3) (func index => return index * m)
      total := m
    $Many items => do:
      values := items.copy
      if values.length > 20:
        total := values[1]
      else:
        if values.length > 0:
          values[0] := self + 77
  break values.length + values.at 0 + total
io const escaping = func (n: U32) : Array U32 => return do:
  let beat = if n % 2 == 0 then $Up else $Down
  let values = @array.generate 4 (func index => return index)
  case beat of
    $Up => do:
      values[1] := 99
    $Down => do:
      values := #[n, n]
  break values
type Beat is data = $Up | $Down
"#);
    for (input, expected) in [(0, 86), (1, 5), (2, 17), (15, 26), (4, 11)] {
        assert_eq!(guest.call("owned", U32(input)).unwrap(), U32(expected));
    }
    assert_eq!(
        guest.call("escaping", U32(2)).unwrap(),
        words([0, 99, 2, 3])
    );
    assert_eq!(guest.call("escaping", U32(3)).unwrap(), words([3, 3]));
    for index in 0..64 {
        guest.call("owned", U32(index)).unwrap();
        guest.call("escaping", U32(index)).unwrap();
    }
    let settled = memory_bytes(&guest, "squid:memory");
    assert!(settled > 0);
    for index in 0..4096 {
        guest.call("owned", U32(index)).unwrap();
        guest.call("escaping", U32(index)).unwrap();
    }
    assert_eq!(memory_bytes(&guest, "squid:memory"), settled);
}

#[test]
fn folded_case_rebindings_agree_with_runtime() {
    let mut guest = run(r#"
type Tri is data = $Rise | $Fall | $Still
const pick = func (n: U32) : U32 => return do:
  let beat = if n == 0 then $Fall else if n == 1 then $Rise else $Still
  let count = 0
  let values = #[1, 2]
  case beat of
    $Rise => do:
      count := 7
      values := #[9, 9, 9]
    $Fall => do:
      count := 3
    $Still => do:
      if n > 5:
        count := 50
      else:
        count := 5
  break count + values.length
const folded_fall = pick 0
const folded_rise = pick 1
const folded_still = pick 9
io const folded = func () : U32 => return folded_fall * 10000 + folded_rise * 100 + folded_still
io const runtime = func (n: U32) : U32 => return pick n
"#);
    assert_eq!(guest.call("folded", Unit).unwrap(), U32(51052));
    let [fall, rise, still] = [0, 1, 9].map(|n| as_u32(guest.call("runtime", U32(n)).unwrap()));
    assert_eq!(fall * 10000 + rise * 100 + still, 51052);
}

#[test]
fn nested_return_in_carrying_arm_is_rejected() {
    reject(
        r#"
type Beat is data = $Up | $Down
io const main = func (n: U32) : U32 => return do:
  let beat = if n > 0 then $Up else $Down
  let count = 0
  case beat of
    $Up => do:
      count := 7
      if n > 4:
        break ()
      count := 8
    $Down => do:
      count := 3
  break count
"#,
        "case_arm_return",
    );
}

#[test]
fn unread_statement_do_rebinding_is_rejected() {
    reject(
        r#"
io const main = func (n: U32) : U32 => return do:
  let count = n
  do:
    count := self + 1
  break count
"#,
        "dead_rebinding",
    );
}

#[test]
fn read_and_carried_rebindings_compile() {
    let mut guest = run(r#"
type Beat is data = $Up | $Down
const step = func n => return n + 1
const build = func start => return do:
  start := step self
  start := step self
  break start
io const arm = func (n: U32) : U32 => return do:
  let beat = if n > 0 then $Up else $Down
  let count = 2
  let result = case beat of
    $Up => do:
      count := count + 5
      break count
    $Down => do:
      count := self + 1
      break count
  break result
io const branch = func (n: U32) : U32 => return do:
  let count = 0
  if n > 0:
    count := 7
  else:
    count := 3
  break count
io const chosen = func (n: U32) : U32 => return do:
  let beat = if n > 0 then $Up else $Down
  let count = 0
  count := case beat of
    $Up => 7
    $Down => 3
  break count
io const guarded = func (n: U32) : U32 => return do:
  let held = n
  break case n of
    0 => do:
      let total = 1
      if held == 0:
        held := 9
        total := held + 1
      break total
    _ => 2
io const looped = func (n: U32) : U32 => return do:
  let total = 0
  for 0 .. n:
    total := self + 2
  break total + build 0
"#);
    for (name, input, expected) in [
        ("arm", 1, 7),
        ("arm", 0, 3),
        ("branch", 1, 7),
        ("branch", 0, 3),
        ("chosen", 1, 7),
        ("chosen", 0, 3),
        ("guarded", 0, 10),
        ("guarded", 1, 2),
        ("looped", 3, 8),
    ] {
        assert_eq!(
            guest.call(name, U32(input)).unwrap(),
            U32(expected),
            "{name}({input})"
        );
    }
}
