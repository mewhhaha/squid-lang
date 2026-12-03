use squid_cli::test_harness::AbiValue::U32;
use wtime_runtime::Value::I32;

use super::helpers::{call, memory, memory_bytes, raw_call, run};

#[test]
fn private_effect_frames_release_between_raw_calls() {
    let mut guest = run(r#"
type State a is effect = { get: Unit -> a, set: a -> Unit }
io const exercise = func (input: Array U32) => return do:
  let seed = if input.length > 0 then input[0] else 0
  let provider = @effect.state (State.get U32) (State.set U32) seed
  let (state, value) = do provider:
    use State.set U32 (seed + 1)
    use current <- State.get U32 ()
    break current
  break state + value
io const memory = func () : Array U32 => return #[]
"#);

    // Bypass ABI invocation cleanup. The guest has no source loop and the
    // array parameter skips the generated scalar-entry reset.
    let [I32(input)] = raw_call(&mut guest, "squid:allocate", &[I32(8)])[..] else {
        panic!("expected memory32 input address");
    };
    let memory = memory(&guest);
    let offset = input as u32 as u64;
    guest
        .runtime
        .store
        .write_memory(memory, offset, &1_u32.to_le_bytes())
        .unwrap();
    guest
        .runtime
        .store
        .write_memory(memory, offset + 4, &0_u32.to_le_bytes())
        .unwrap();
    assert_eq!(raw_call(&mut guest, "exercise", &[I32(input)]), [I32(2)]);
    let warmed = memory_bytes(&guest);
    for seed in 1_u32..=10_000 {
        guest
            .runtime
            .store
            .write_memory(memory, offset + 4, &seed.to_le_bytes())
            .unwrap();
        assert_eq!(
            raw_call(&mut guest, "exercise", &[I32(input)]),
            [I32(((seed + 1) * 2) as i32)]
        );
    }
    let final_size = memory_bytes(&guest);
    assert!(
        final_size <= warmed + 65_536,
        "private provider storage grew from {warmed} to {final_size} bytes"
    );
}

#[test]
fn escaping_state_payload_survives_private_frame_cleanup() {
    let mut guest = run(r#"
type State a is effect = { get: Unit -> a, set: a -> Unit }
type Thunk is data = $Thunk (Unit -> U32)
const make = func (seed: U32) => return do:
  let provider = @effect.state (State.get Thunk) (State.set Thunk) ($Thunk (func () => return seed))
  let (state, result) = do provider:
    use State.set Thunk ($Thunk (func () => return seed + 1))
    break seed
  break state
io const exercise = func (seed: U32) => return do:
  let $Thunk first = make seed
  let $Thunk second = make (seed + 40)
  break first () + second ()
io const memory = func () : Array U32 => return #[]
"#);
    call(&mut guest, "exercise", U32(1), U32(44));
    call(&mut guest, "exercise", U32(20), U32(82));
}
