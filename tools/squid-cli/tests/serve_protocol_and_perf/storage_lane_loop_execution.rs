use std::sync::{Arc, Mutex};

use super::helpers::{as_words, build, guest, words};
use squid_cli::project_client::BuildOptions;
use squid_cli::test_harness::{AbiValue::U32, GuestInstance, TempProject, std_root};
use squid_cli::wasm_abi::GuestError;

const KERNEL: &str = r###"const recur = func (state: own Array U32) -> (input: Array U32) -> (first: U32) -> (end: U32): Array U32 => return do:
  if first < end and end <= input.length and 8 <= state.length:
    for index in first .. end:
      let slot = index % 8
      let word = state[slot]
      word := (self << 5) + self + input[index]
      word := (self + (self << 10)) ^ (self >> 6)
      state[slot] := word
  return state
"###;
const EXPORTS: &str = r###"
const saved: Array U32 = #[0x6A09E667, 0xBB67AE85, 0x3C6EF372, 0xA54FF53A, 0x510E527F, 0x9B05688C, 0x1F83D9AB, 0x5BE0CD19]
const short_state: Array U32 = #[0x6A09E667, 0xBB67AE85, 0x3C6EF372, 0xA54FF53A]
const input: Array U32 = @array.generate 96 (func index => return @u32.add (@u32.mul index 123456789) 0xF0000000)
const short_input: Array U32 = @array.generate 19 (func index => return @u32.add (@u32.mul index 123456789) 0xF0000000)
const recur_logged = func (state: own Array U32) -> (src: Array U32) -> (log: U32 -> U32 ! {Foreign}) -> (end: U32): Array U32 ! {Foreign} => return do:
  for index in 0 .. end:
    let slot = index % 8
    let word = state.at slot
    word := (self << 5) + self + (src.at index)
    word := (self + (self << 10)) ^ (self >> 6)
    state := state.replace slot word
    use _ <- log word
  return state
io const run = func (bounds: Array U32): Array U32 => return do:
  let state = @storage.copy saved
  let local_input: Array U32 = @array.generate 96 (func index => return @u32.add (@u32.mul index 123456789) 0xF0000000)
  return recur state local_input (bounds.at 0) (bounds.at 1)
io const alias = func (bounds: Array U32): Array U32 => return do:
  let state = @storage.copy input
  return recur state state.copy (bounds.at 0) (bounds.at 1)
io const trap_input = func (log: U32 -> U32 ! {Foreign}): Unit ! {Foreign} => return do:
  use _ <- recur_logged (@storage.copy saved) short_input log 40
  return ()
io const trap_state = func (log: U32 -> U32 ! {Foreign}): Unit ! {Foreign} => return do:
  use _ <- recur_logged (@storage.copy short_state) input log 40
  return ()
io const empty = func (bounds: Array U32): Array U32 => return do:
  let state: Array U32 = #[]
  let rows: Array U32 = #[]
  return recur state rows (bounds.at 0) (bounds.at 1)
"###;
const DYNAMIC_EXPORT: &str = r###"
io const dynamic = func (end: U32): Array U32 => return do:
  let state = @storage.copy saved
  let local_input: Array U32 = @array.generate 96 (func index => return @u32.add (@u32.mul index 123456789) 0xF0000000)
  return dynamic_recur state local_input 0 end
"###;
const INITIAL: [u32; 8] = [
    0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19,
];

fn rows() -> Vec<u32> {
    (0..96u32)
        .map(|i| i.wrapping_mul(123456789).wrapping_add(0xf0000000))
        .collect()
}

fn step(state: u32, input: u32) -> u32 {
    let word = (state << 5).wrapping_add(state).wrapping_add(input);
    word.wrapping_add(word << 10) ^ (word >> 6)
}

fn expected(mut state: Vec<u32>, input: &[u32], first: usize, end: usize) -> Vec<u32> {
    for index in first..end {
        let slot = index % 8;
        if slot >= state.len() || index >= input.len() {
            break;
        }
        state[slot] = step(state[slot], input[index]);
    }
    state
}

#[test]
fn cyclic_lanes_preserve_aliases_tails_and_trap_prefixes() {
    let dynamic = KERNEL
        .replace("const recur =", "const dynamic_recur =")
        .replace(
            "word := (self << 5) + self + input[index]",
            "word := (self << input[index]) ^ self",
        )
        .replace("      word := (self + (self << 10)) ^ (self >> 6)\n", "");
    let mut guest = guest(&format!("{KERNEL}{EXPORTS}{dynamic}{DYNAMIC_EXPORT}"));
    let rows = rows();
    for first in [0, 1, 7, 8, 16, 88] {
        for count in [0, 1, 7, 8, 15, 16, 17, 23, 24, 31, 32] {
            let end = (first + count).min(rows.len());
            assert_eq!(
                as_words(
                    guest
                        .call("run", words([first as u32, end as u32]))
                        .unwrap()
                ),
                expected(INITIAL.to_vec(), &rows, first, end),
                "{first}..{end}"
            );
        }
    }
    for end in [0, 1, 15, 16, 17, 31, 32, 47] {
        let mut state = INITIAL;
        for (index, &input) in rows[..end].iter().enumerate() {
            let slot = index % 8;
            state[slot] = state[slot].wrapping_shl(input) ^ state[slot];
        }
        assert_eq!(
            as_words(guest.call("dynamic", U32(end as u32)).unwrap()),
            state
        );
    }
    // Exercise aliased input and state over overlapping and disjoint ranges.
    for (first, end) in [(0, 96), (8, 96), (0, 16), (1, 32)] {
        let mut state = rows.clone();
        for index in first..end {
            let slot = index % 8;
            state[slot] = step(state[slot], state[index]);
        }
        assert_eq!(
            as_words(
                guest
                    .call("alias", words([first as u32, end as u32]))
                    .unwrap()
            ),
            state
        );
    }
    for input in [[0, 0], [8, 0], [u32::MAX, 1]] {
        assert!(as_words(guest.call("empty", words(input)).unwrap()).is_empty());
    }
    for (name, initial, input) in [
        ("trap_input", &INITIAL[..], &rows[..19]),
        ("trap_state", &INITIAL[..4], rows.as_slice()),
    ] {
        let logged = Arc::new(Mutex::new(Vec::new()));
        let received = Arc::clone(&logged);
        let result = guest.call_with_callback(name, move |arg| {
            let U32(word) = arg else {
                panic!("expected U32, got {arg:?}")
            };
            received.lock().unwrap().push(word);
            Ok(U32(0))
        });
        assert!(
            matches!(result, Err(GuestError::Trap { .. })),
            "{name}: {result:?}"
        );
        let mut replay = initial.to_vec();
        let log = logged.lock().unwrap();
        assert_eq!(log.len(), if name == "trap_input" { 19 } else { 4 });
        for (index, &word) in log.iter().enumerate() {
            replay[index % 8] = word;
        }
        assert_eq!(replay, expected(initial.to_vec(), input, 0, 40));
    }
}

#[test]
#[ignore = "Primitive U32 addition bypasses a custom prelude operator"]
fn cyclic_lanes_call_custom_prelude_u32_add() {
    let project = TempProject::new().unwrap();
    let prelude = std::fs::read_to_string(std_root().join("prelude.sq")).unwrap();
    let prelude = project.write("prelude.sq", prelude.replace(
        "const U32.add = @u32.add",
        "const U32.add = func (left: U32) -> (right: U32): U32 => return @u32.bit_xor left right",
    )).unwrap();
    let built = build(
        &format!("{KERNEL}{EXPORTS}"),
        &BuildOptions {
            prelude: Some(prelude),
            ..BuildOptions::default()
        },
    );
    let mut state = INITIAL;
    for (index, input) in rows().into_iter().take(40).enumerate() {
        let slot = index % 8;
        let word = (state[slot] << 5) ^ state[slot] ^ input;
        state[slot] = word ^ (word << 10) ^ (word >> 6);
    }
    let mut guest = GuestInstance::new(built.wasm()).unwrap();
    assert_eq!(as_words(guest.call("run", words([0, 40])).unwrap()), state);
}
