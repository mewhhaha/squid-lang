use super::helpers::*;
use std::sync::{
    Arc,
    atomic::{AtomicU32, Ordering},
};

fn repeated(mut input: u32, polynomial: u32, count: u32, left: bool) -> u32 {
    for _ in 0..count {
        let (shifted, carry) = if left {
            (input << 1, input >> 31)
        } else {
            (input >> 1, input & 1)
        };
        input = shifted ^ (carry * polynomial);
    }
    input
}

fn recurrence(name: &str, count: u32, polynomial: u32, first: u32) -> String {
    r####"const ${name}_shift = func (value: U32): U32 => return value >> 1
const ${name}_mix = func (value: U32): U32 => return ${name}_shift value ^ ${polynomial}
const ${name} = func (input: U32): U32 => return do:
  let state = input
  for bit in ${first} .. ${first + count}:
    if state & 1 == 0:
      state := ${name}_shift self
    else:
      state := ${name}_mix self
  return state
io const ${name}_answer = func (input: U32): U32 => return do:
  let marker: Array U32 = #[input]
  return ${name} marker[0]
"####
        .replace("${name}", name)
        .replace("${first}", &first.to_string())
        .replace("${first + count}", &(first + count).to_string())
        .replace("${polynomial}", &polynomial.to_string())
}

#[test]
fn fixed_loops_preserve_bit_boundaries_effects_and_trap_recovery() {
    let mut source = String::new();
    let mut cases = Vec::new();
    for polynomial in [0u32, 0xedb88320, 0x12345678] {
        for count in [0u32, 1, 2, 7, 8, 9] {
            let name = format!("bits_{polynomial}_{count}");
            source.push_str(&recurrence(&name, count, polynomial, 3));
            cases.push((format!("{name}_answer"), count, polynomial));
        }
    }
    source.push_str(
        r####"io const left = func (input: U32): U32 => return do:
  let rows: Array U32 = #[input]
  let state = rows[0]
  for bit in 0 .. 2:
    if state & 0x80000000 != 0:
      state := (self << 1) ^ 0xA24BAED4
    else:
      state := self << 1
  return state
io const iterator = func (input: U32): U32 => return do:
  let rows: Array U32 = #[input]
  let state = rows[0]
  for bit in 3 .. 11:
    state := (self >> 1) ^ bit
  return state
io const multiple = func (input: U32): U32 => return do:
  let rows: Array U32 = #[input]
  let state = rows[0]
  let other = 1
  for bit in 0 .. 8:
    state := self >> 1
    other := self ^ state
  return other
io const memory = func (input: U32): U32 => return do:
  let rows: Array U32 = #[input]
  let state = rows[0]
  for bit in 0 .. 8:
    rows[0] := self + 1
    state := self >> 1
  return state ^ rows[0]
io const exits = func (input: U32): U32 => return do:
  let rows: Array U32 = #[input]
  let state = rows[0]
  for bit in 0 .. 8:
    if state & 1 != 0:
      return state
    state := self >> 1
  return state
io const breaking = func (input: U32): U32 => return do:
  let rows: Array U32 = #[input]
  let state = rows[0]
  for bit in 0 .. 8:
    if state & 1 != 0:
      break
    state := self >> 1
  return state
io const division = func (input: U32): U32 => return do:
  let rows: Array U32 = #[input]
  let state = 0xFFFFFFFF
  for bit in 0 .. 8:
    state := self / rows[0]
  return state
io const effects = func (host: U32 -> U32 ! {Foreign}): U32 ! {Foreign} => return do:
  let rows: Array U32 = #[0]
  let state = rows[0]
  for bit in 0 .. 8:
    use next <- host state
    state := next
  return state
"####,
    );
    let mut guest = session(&source, &BuildOptions::default());
    let mut inputs = vec![0u32, 1, 2, 3, 0x80000000, u32::MAX];
    inputs.extend((0..32).map(|bit| 1u32 << bit));
    let mut seed = 771923u32;
    for _ in 0..32 {
        seed = seed.wrapping_mul(1664525).wrapping_add(1013904223);
        inputs.push(seed);
    }
    for input in inputs {
        for (name, count, polynomial) in &cases {
            check(
                &mut guest,
                name,
                input,
                repeated(input, *polynomial, *count, false),
            );
        }
        check(
            &mut guest,
            "left",
            input,
            repeated(input, 0xa24baed4, 2, true),
        );
        check(
            &mut guest,
            "iterator",
            input,
            (3..11).fold(input, |x, bit| (x >> 1) ^ bit),
        );
        check(
            &mut guest,
            "multiple",
            input,
            (1..=8).fold(1u32, |x, bit| x ^ (input >> bit)),
        );
        check(
            &mut guest,
            "memory",
            input,
            (input >> 8) ^ input.wrapping_add(8),
        );
        let expected = input >> input.trailing_zeros().min(8);
        check(&mut guest, "exits", input, expected);
        check(&mut guest, "breaking", input, expected);
    }
    trap(&mut guest, "division", 0u32);
    check(&mut guest, "division", 1u32, u32::MAX);
    let calls = Arc::new(AtomicU32::new(0));
    let seen = Arc::clone(&calls);
    let answer = guest
        .call_with_callback("effects", move |arg| {
            let AbiValue::U32(value) = arg else {
                panic!("expected U32")
            };
            seen.fetch_add(1, Ordering::Relaxed);
            Ok(AbiValue::U32(value + 1))
        })
        .unwrap();
    assert_eq!(answer, AbiValue::U32(8));
    assert_eq!(calls.load(Ordering::Relaxed), 8);
}

#[test]
fn retained_bit_proofs_observe_edits_rejections_and_reverts() {
    let (_temp, mut compiler) = project(BuildOptions::default(), &[]);
    let original = recurrence("bits", 8, 0xedb88320, 0);
    compiler.update("main.sq", &original);
    let first = compiler.build().unwrap();
    for polynomial in [0x12345678, 0x80000001] {
        compiler.update("main.sq", recurrence("bits", 8, polynomial, 0));
        check(
            &mut instantiate(&compiler.build().unwrap()),
            "bits_answer",
            u32::MAX,
            repeated(u32::MAX, polynomial, 8, false),
        );
    }
    compiler.update(
        "main.sq",
        original.replace("state := bits_mix self", "state := @hole"),
    );
    let rejected = compiler.build().unwrap();
    assert!(!rejected.ok && rejected.wasm.is_none());
    compiler.update("main.sq", original);
    let restored = compiler.build().unwrap();
    assert_eq!(restored.wasm(), first.wasm());
    check(
        &mut instantiate(&restored),
        "bits_answer",
        u32::MAX,
        repeated(u32::MAX, 0xedb88320, 8, false),
    );
    compiler.close().unwrap();
}
