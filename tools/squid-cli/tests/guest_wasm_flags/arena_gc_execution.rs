use super::helpers::*;
use std::sync::{Arc, Mutex, OnceLock};
#[test]
fn forever_collection_preserves_carries_captures_and_bits() {
    let mut guest = compile(
        r###"
io const run = func (limit: U32) : U32 => return do:
  let older = @array.fill 4096 65552
  let read = func index => return if @u32.lt index (@array.length older) then @array.get older index else 0
  let values = #[0]
  let index = 0
  for ever:
    if @u32.eq index limit:
      break @u32.add (@array.get values 0) (read 4095)
    let discarded = @array.fill 8192 index
    values[0] := @u32.add self 1
    index := @u32.add self 1
io const floating = func (limit: U32) : F32 => return do:
  let total = 0.0
  let index = 0
  for ever:
    if @u32.eq index limit:
      break total
    let discarded = @array.fill 8192 index
    total := @f32.add self 0.5
    index := @u32.add self 1
io const memory = func () : Array U32 => return #[]
"###,
    );
    check(&mut guest, "run", U32(256), U32(65_808));
    let warmed = guest_memory_bytes(&guest);
    assert!(warmed > 0);
    check(&mut guest, "run", U32(2048), U32(67_600));
    check(&mut guest, "floating", U32(2048), F32(1024.0));
    assert!(guest_memory_bytes(&guest) <= warmed + PAGE);
}

#[test]
#[ignore = "direct backend retains loop allocations when setting a state cell"]
fn forever_collection_traces_updated_state_cells() {
    let mut guest = compile(
        r###"
type State a is effect = { get: Unit -> a, set: a -> Unit }
io const run = func (limit: U32) : U32 => return do:
  let provider = @effect.state (State.get (Array U32)) (State.set (Array U32)) #[0]
  let (state,result) = do provider:
    let index = 0
    for ever:
      if @u32.eq index limit:
        use values <- State.get (Array U32) ()
        break @array.get values 0
      index := @u32.add self 1
      use State.set (Array U32) #[index]
      let discarded = @array.fill 8192 index
  break @u32.add (@array.get state 0) result
io const memory = func () : Array U32 => return #[]
"###,
    );
    check(&mut guest, "run", U32(256), U32(512));
    let warmed = guest_memory_bytes(&guest);
    assert!(warmed > 0);
    check(&mut guest, "run", U32(2048), U32(4096));
    assert!(guest_memory_bytes(&guest) <= warmed + PAGE);
}

#[test]
#[ignore = "direct backend retains per-iteration allocations for fresh loop owners"]
fn foreign_array_exchange_reclaims_temporaries_between_invocations() {
    let result = build(
        r###"
io const main = func (host: Array F32 -> Array F32 ! {Foreign}) : Unit => return do:
  let pending = #[0.0, 1.0]
  for ever:
    if @f32.eq (@array.get pending 1) 0.0:
      break ()
    let discarded = @array.fill 1280 0
    use next <- host pending
    pending := next
"###,
    );
    let calls = Arc::new(Mutex::new((0, Vec::new(), 0)));
    let mut guest = packet_guest(result.wasm(), Arc::clone(&calls));
    for _ in 0..2 {
        *calls.lock().unwrap() = (0, Vec::new(), 0);
        assert_eq!(
            guest
                .call_with_callback("main", |_| unreachable!())
                .unwrap(),
            Unit
        );
        let state = calls.lock().unwrap();
        assert_eq!(state.0, 2048);
        assert!(state.2 > 0);
        assert!(guest_memory_bytes(&guest) <= state.2 + PAGE);
        for (index, packet) in state.1.iter().enumerate() {
            assert_eq!(*packet, [index as f32, 1.0]);
        }
    }
}

type PacketTrace = Arc<Mutex<(u32, Vec<[f32; 2]>, u64)>>;

fn packet_guest(original: &[u8], trace: PacketTrace) -> squid_cli::test_harness::GuestInstance {
    use squid_cli::test_harness::{GuestInstance, HostImports};
    use wtime_runtime::{External, Value};
    let mut imports = HostImports::default();
    let instance = Arc::new(OnceLock::<wtime_runtime::Instance>::new());
    let handle = Arc::clone(&instance);
    imports.define(
        "squid:host/1",
        "call_array_f32_array_f32",
        move |caller, args| {
            let [Value::Ref(_), Value::I32(ptr)] = args else {
                panic!("{args:?}")
            };
            let instance = *handle.get().unwrap();
            let store = caller.store();
            let memory = memory(store, instance);
            let packet = store.read_memory(memory, u64::from(*ptr as u32), 12)?;
            assert_eq!(u32::from_le_bytes(packet[..4].try_into().unwrap()), 2);
            let first = f32::from_le_bytes(packet[4..8].try_into().unwrap());
            let second = f32::from_le_bytes(packet[8..].try_into().unwrap());
            let mut state = trace.lock().unwrap();
            assert_eq!([first, second], [state.0 as f32, 1.0]);
            if state.0 < 4 {
                state.1.push([first, second]);
            }
            state.0 += 1;
            if state.0 == 256 {
                state.2 = memory_bytes(store, instance);
            }
            let External::Func(allocate) = instance.export(store, "squid:allocate")? else {
                panic!("missing allocator")
            };
            let wtime_runtime::RunOutcome::Returned(values) =
                store.invoke(allocate, &[Value::I32(12)])?
            else {
                panic!("allocator did not return")
            };
            let [Value::I32(out)] = values.as_slice() else {
                panic!("{values:?}")
            };
            let mut bytes = 2u32.to_le_bytes().to_vec();
            bytes.extend((state.0 as f32).to_le_bytes());
            bytes.extend(if state.0 < 2048 { 1.0f32 } else { 0.0 }.to_le_bytes());
            store.write_memory(memory, u64::from(*out as u32), &bytes)?;
            Ok(vec![Value::I32(*out)])
        },
    );
    let guest =
        GuestInstance::with_imports(original, wtime_runtime::Config::default(), &imports).unwrap();
    instance.set(guest.runtime.instance).unwrap();
    guest
}
