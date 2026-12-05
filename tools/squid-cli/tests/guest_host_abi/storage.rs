use crate::foreign::assert_host_error;
use crate::helpers::{WASM_HEADER, build, f32s, guest, name, section, u32s};
use squid_cli::test_harness::{AbiValue::*, CompilerMode};
use std::sync::{
    Arc,
    atomic::{AtomicU32, Ordering},
};
use wtime_runtime::{Config, Engine, External, Linker, RunOutcome, Store, Value};

struct Transport {
    memory: wtime_runtime::Memory,
    instance: wtime_runtime::Instance,
    helper: wtime_runtime::Instance,
    store: Store,
}

impl Transport {
    fn new(wasm: &[u8]) -> Self {
        Self::with_linker(wasm, |_, _, _| {})
    }

    fn with_linker(
        wasm: &[u8],
        configure: impl FnOnce(&mut Store, &mut Linker, &wtime_runtime::Module),
    ) -> Self {
        let engine = Engine::new(Config::default()).unwrap();
        let module = engine.compile(wasm).unwrap();
        let mut store = Store::new(&engine);
        let mut linker = Linker::new(&engine);
        configure(&mut store, &mut linker, &module);
        let instance = linker.instantiate(&mut store, &module).unwrap();
        let External::Memory(memory) = instance.export(&store, "squid:memory").unwrap() else {
            panic!("expected memory")
        };

        // Observe and grow the same memory using standard Wasm instructions.
        let import = [vec![1], name("test"), name("memory"), vec![2, 0, 0]].concat();
        let exports = [vec![2], name("size"), vec![0, 0], name("grow"), vec![0, 1]].concat();
        let module = engine
            .compile(
                &[
                    WASM_HEADER.to_vec(),
                    section(1, &[2, 0x60, 0, 1, 0x7f, 0x60, 1, 0x7f, 1, 0x7f]),
                    section(2, &import),
                    section(3, &[2, 0, 1]),
                    section(7, &exports),
                    section(10, &[2, 4, 0, 0x3f, 0, 0x0b, 6, 0, 0x20, 0, 0x40, 0, 0x0b]),
                ]
                .concat(),
            )
            .unwrap();
        let mut linker = Linker::new(&engine);
        linker
            .define("test", "memory", External::Memory(memory))
            .unwrap();
        let helper = linker.instantiate(&mut store, &module).unwrap();
        Self {
            memory,
            instance,
            helper,
            store,
        }
    }

    fn invoke(
        &mut self,
        instance: wtime_runtime::Instance,
        name: &str,
        args: &[Value],
    ) -> wtime_runtime::Result<RunOutcome> {
        let External::Func(func) = instance.export(&self.store, name).unwrap() else {
            panic!("expected function")
        };
        self.store.invoke(func, args)
    }

    fn call_i32(&mut self, instance: wtime_runtime::Instance, name: &str, args: &[Value]) -> u32 {
        let RunOutcome::Returned(values) = self.invoke(instance, name, args).unwrap() else {
            panic!("expected return")
        };
        let [Value::I32(value)] = values.as_slice() else {
            panic!("expected I32")
        };
        *value as u32
    }

    fn call(&mut self, name: &str, args: &[Value]) -> u32 {
        self.call_i32(self.instance, name, args)
    }

    fn size(&mut self) -> u32 {
        self.call_i32(self.helper, "size", &[]) * 65_536
    }

    fn grow(&mut self, pages: i32) -> i32 {
        self.call_i32(self.helper, "grow", &[Value::I32(pages)]) as i32
    }

    fn read(&self, ptr: u32, len: u32) -> Vec<u8> {
        self.store
            .read_memory(self.memory, ptr.into(), len as usize)
            .unwrap()
    }

    fn write(&mut self, ptr: u32, bytes: &[u8]) {
        self.store
            .write_memory(self.memory, ptr.into(), bytes)
            .unwrap();
    }

    fn packet(&self, ptr: u32) -> Vec<u8> {
        let len = u32::from_le_bytes(self.read(ptr, 4).try_into().unwrap());
        self.read(ptr + 4, len)
    }

    fn allocate(&mut self, size: u32) -> u32 {
        self.call("squid:allocate", &[Value::I32(size as i32)])
    }

    fn reset(&mut self) {
        self.call("squid:reset", &[Value::I32(0)]);
    }

    fn finish(&mut self) -> u32 {
        self.call("squid:finish_invocation", &[])
    }

    fn trap(&mut self, export: &str, arg: u32) {
        let error = self
            .invoke(self.instance, export, &[Value::I32(arg as i32)])
            .unwrap_err();
        assert_eq!(error.kind, wtime_runtime::ErrorKind::Trap, "{error:?}");
    }
}

fn compile(source: &str) -> squid_cli::test_harness::BuildResult {
    build(source, &Default::default(), CompilerMode::Cli)
}

#[test]
fn transport_packets_are_copied_and_application_owners_survive_traps() {
    let source = r#"
const world: Array U32 = #[40]
io const exchange = func (input: Array U32): Array U32 => return do:
  let next = input.at 0
  let out = @copy world
  out := @storage.push self next
  return out
io const read = func () => return world[0]
io const floats = func (input: Array F32): Array F32 => return do:
  let scratch: Array F32 = #[input.at 1, input.at 0]
  return scratch
"#;
    let mut guest = guest(source);
    let mut input = u32s([42]);
    let output = guest.call("exchange", &input).unwrap();
    assert_eq!(output, u32s([40, 42]));
    input = u32s([99]);
    assert_eq!(guest.call("read", Unit).unwrap(), U32(40));
    guest.call_expect_trap("exchange", u32s([]));
    assert_eq!(guest.call("read", Unit).unwrap(), U32(40));
    assert_eq!(guest.call("exchange", u32s([7])).unwrap(), u32s([40, 7]));
    assert_eq!(output, u32s([40, 42]));
    assert_eq!(input, u32s([99]));
    assert_eq!(
        guest.call("floats", f32s([1.5, -2.25])).unwrap(),
        f32s([-2.25, 1.5])
    );
    assert_eq!(guest.call("read", Unit).unwrap(), U32(40));
    assert_eq!(guest.abi().unwrap().version, 8);
    assert!(guest.custom_sections("squid:ownership").unwrap().is_empty());
    assert!(guest.guest.module().function_imports().is_empty());
    assert!(guest.guest.module().exports().iter().all(|(name, ..)| {
        ["retain", "release", "cycle", "ownership"]
            .iter()
            .all(|part| !name.contains(part))
    }));
    let mut transport = Transport::new(compile(source).wasm());
    assert_eq!(transport.size(), 65536);
    assert_eq!(transport.grow(8192), -1);
    transport.trap("exchange", 0);
    transport.reset();
    let ptr = transport.allocate(4);
    transport.write(ptr, &u32::MAX.to_le_bytes());
    transport.trap("exchange", ptr);
}
#[test]
fn staged_responses_publish_only_live_backing_and_reclaim_it_after_traps() {
    let mut transport = Transport::new(
        compile(
            r#"
io build (input: #[U8]): #[U8] =>
  let count = (input.at 1).to_u32 * 32
  let out: #[U8] = @storage.with_capacity count
  out := Array.extend_view self (input.view 2 (2 + count))
  if input.at 0 == 1:
    return @panic "abort staged response"
  if input.at 0 == 2:
    return input
  if input.at 0 == 3:
    out := Array.extend_view self (input.view 2 (2 + count))
  return out

io words (count: U32): #[U64] =>
  let out: #[U64] = @array.fill count 0xfedcba9876543210u64
  let last = count - 1
  if last < out.length:
    out[last] := 12u64
  return out

io read (): U32 => 9
"#,
        )
        .wasm(),
    );
    let payload: Vec<u8> = (0..512).map(|i| (i % 251) as u8).collect();
    let input = |transport: &mut Transport, size: u32, mode: u8| {
        let ptr = transport.allocate(size + 4);
        transport.write(ptr, &size.to_le_bytes());
        transport.write(ptr + 4, &[mode, 16]);
        transport.write(ptr + 6, &payload);
        ptr
    };
    let reply = |transport: &mut Transport, ptr| transport.call("build", &[Value::I32(ptr as i32)]);

    let short = input(&mut transport, 1024, 0);
    let tail = reply(&mut transport, short);
    assert_eq!(tail, short + 1028);
    assert_eq!(transport.finish(), 0);
    assert_eq!(transport.packet(tail), payload);
    assert_eq!(transport.packet(short)[2..514], payload);
    transport.reset();

    let warm_bank = transport.allocate(8192);
    transport.reset();
    let warm_input = input(&mut transport, 3840, 0);
    assert_eq!(warm_input, warm_bank);
    let warm_output = reply(&mut transport, warm_input);
    assert_eq!(warm_output, warm_input + 3844);
    assert_eq!(transport.finish(), 0);
    assert_eq!(transport.packet(warm_output), payload);
    assert_eq!(transport.packet(warm_input)[2..514], payload);
    transport.reset();

    let alternate = input(&mut transport, 3840, 2);
    assert_eq!(reply(&mut transport, alternate), alternate);
    let body = transport.packet(alternate);
    assert_eq!(body.len(), 3840);
    assert_eq!(body[2..514], payload);
    transport.reset();

    let grown = input(&mut transport, 3840, 3);
    assert_eq!(reply(&mut transport, grown), grown);
    assert_eq!(transport.packet(grown), payload.repeat(2));
    transport.reset();

    for explicit_finish in [true, false] {
        let ptr = input(&mut transport, 3840, 1);
        transport.trap("build", ptr);
        if explicit_finish {
            assert!(transport.finish() > 0);
        } else {
            assert_eq!(transport.call("read", &[Value::I32(0)]), 9);
        }
        assert_eq!(transport.finish(), 0);
        transport.reset();
        assert_eq!(transport.allocate(8192), warm_bank);
        transport.reset();
    }

    let wide = transport.call("words", &[Value::I32(64)]);
    assert_eq!(wide, warm_bank);
    assert_eq!(transport.finish(), 0);
    let header = transport.read(wide, 4);
    assert_eq!(header, 64u32.to_le_bytes());
    assert_eq!(
        transport.read(wide + 4, 8),
        0xfedcba9876543210u64.to_le_bytes()
    );
    assert_eq!(transport.read(wide + 4 + 8 * 63, 8), 12u64.to_le_bytes());
}
#[test]
fn cold_response_uses_one_large_backing_allocation() {
    let mut transport = Transport::new(
        compile(
            r#"
io reply (count: U32): #[U8] =>
  let out: #[U8] = @array.fill count 19u8
  if count == 700002:
    return @panic "abort cold response"
  return out
"#,
        )
        .wasm(),
    );
    let count = 700001;
    let read = |transport: &mut Transport| {
        let ptr = transport.call("reply", &[Value::I32(count as i32)]);
        assert_eq!(transport.packet(ptr), vec![19; count as usize]);
        assert_eq!(transport.finish(), 0);
    };
    read(&mut transport);
    let warmed = transport.size();
    assert!(warmed < 2 * count, "cold response reserved {warmed} bytes");
    transport.trap("reply", count + 1);
    assert!(transport.finish() > 0);
    read(&mut transport);
    assert_eq!(transport.size(), warmed);
}

#[test]
fn transport_clears_preexisting_pages_and_preserves_used_prefix() {
    let mut transport =
        Transport::new(compile(r#"io length (bytes: #[U8]): U32 => bytes.length"#).wasm());
    let first = transport.allocate(32);
    assert_eq!(transport.read(first, 32), [0; 32]);
    transport.write(first, &[0xa5; 32]);
    let previous = transport.size();
    assert_eq!(transport.grow(2), (previous / 65_536) as i32);
    let end = transport.size();
    transport.write(previous, &vec![0x9a; (end - previous) as usize]);
    let size = 262144;
    let next = transport.allocate(size);
    assert_eq!(next, first + 32);
    assert!(next < end && end < next + size);
    assert_eq!(transport.read(next - 32, 32), [0xa5; 32]);
    assert_eq!(transport.read(next, size), vec![0; size as usize]);
    transport.write(next, &vec![0x5a; size as usize]);
    transport.reset();
    let reused = transport.allocate(size + 32);
    assert_eq!(reused, next - 32);
    assert_eq!(
        transport.read(reused, size + 32),
        vec![0; (size + 32) as usize]
    );
}

#[test]
fn transport_relocates_around_owners_and_retires_packets_on_reset() {
    let mut transport =
        Transport::new(compile(r#"io length (bytes: #[U8]): U32 => bytes.length"#).wasm());
    let packet = [8, 0, 0, 0, 1, 2, 3, 4, 5, 6, 7, 8];
    let first = transport.allocate(packet.len() as u32);
    transport.write(first, &packet);
    // Reading the packet allocates an owner block after the transport bank.
    assert_eq!(transport.call("length", &[Value::I32(first as i32)]), 8);
    assert_eq!(transport.finish(), 0);

    let extra = 8192;
    let appended = transport.allocate(extra);
    let relocated = appended - packet.len() as u32;
    assert_ne!(relocated, first);
    assert_eq!(transport.read(relocated, packet.len() as u32), packet);
    assert_eq!(transport.read(appended, extra), vec![0; extra as usize]);
    transport.reset();
    transport.trap("length", relocated);
    transport.finish();
    transport.reset();

    assert_eq!(transport.allocate(packet.len() as u32), relocated);
    assert_eq!(transport.read(relocated, packet.len() as u32), [0; 12]);
    transport.write(relocated, &packet);
    assert_eq!(transport.call("length", &[Value::I32(relocated as i32)]), 8);
}

#[test]
fn record_element_updates_keep_move_and_replace_words() {
    let mut guest = guest(
        r#"
type Row = { a: U64, b: U64, c: U32, d: U32 }

io update (index: U32): #[U64] =>
  let rows: #[Row] = #[{a: 0xfedcba9876543210u64, b: 42u64, c: 100, d: 200}]
  if index >= rows.length:
    return @panic "index out of bounds"
  rows[index] := {a: self.a, b: self.b + 1u64, c: self.d, d: self.c}
  let {a, b, c, d} = rows[index]
  return #[a, b, c.to_u64, d.to_u64]
"#,
    );
    guest.call_expect_trap("update", U32(1));
    assert_eq!(
        guest.call("update", U32(0)).unwrap(),
        Array([0xfedcba9876543210, 43, 200, 100].map(U64).to_vec())
    );
}

#[test]
fn callbacks_exchange_independent_packets() {
    let mut guest = guest(
        r#"
const invoke = func host -> packet => return host packet
io const exchange = func (host: Array F32 -> Array F32 ! {Foreign}): Array F32 => return do:
  let request: Array F32 = #[1.5, 2.5]
  use first <- invoke host request
  use second <- host first
  return #[first.at 0, second.at 0, request[0]]
"#,
    );
    let calls = Arc::new(AtomicU32::new(0));
    let good = || {
        let calls = calls.clone();
        move |mut input| {
            let first = calls.fetch_add(1, Ordering::Relaxed) % 2 == 0;
            assert_eq!(
                input,
                if first {
                    f32s([1.5, 2.5])
                } else {
                    f32s([40.0])
                }
            );
            let Array(values) = &mut input else {
                panic!("expected array")
            };
            values[0] = F32(99.0);
            Ok(f32s([if first { 40.0 } else { 42.0 }]))
        }
    };
    for _ in 0..32 {
        assert_eq!(
            guest.call_with_callback("exchange", good()).unwrap(),
            f32s([40.0, 42.0, 1.5])
        );
    }
    assert_eq!(calls.load(Ordering::Relaxed), 64);
    assert_host_error(&mut guest, "exchange", "host stopped");
    assert_eq!(
        guest.call_with_callback("exchange", good()).unwrap(),
        f32s([40.0, 42.0, 1.5])
    );
}

#[test]
fn foreign_calls_preserve_local_data_stack_and_application_state() {
    let mut guest = guest(
        r#"
const world: Array U32 = #[7]
io const main = func (host: U32 -> U32 ! {Foreign}) => return do:
  let scratch: Array U32 = #[40]
  use next <- host (@storage.load (&scratch[0]))
  scratch[0] := next
  return @storage.load (&scratch[0])
io const read = func () => return world[0]
"#,
    );
    assert_eq!(
        guest
            .call_with_callback("main", |value| {
                assert_eq!(value, U32(40));
                Ok(U32(42))
            })
            .unwrap(),
        U32(42)
    );
    assert_eq!(guest.call("read", Unit).unwrap(), U32(7));
    assert_host_error(&mut guest, "main", "host stopped");
    assert_eq!(guest.call("read", Unit).unwrap(), U32(7));
}

#[test]
fn foreign_transport_budgets_both_sides_of_large_packets() {
    let mut guest = guest(
        r#"
io const exchange = func (host: Array U32 -> Array U32 ! {Foreign}) => return do:
  let request: Array U32 = #[]
  for 0 .. 153600:
    request := @storage.push self 42
  use response <- host request
  return response.at 153599 + request.at 0
"#,
    );
    let calls = Arc::new(AtomicU32::new(0));
    let good = || {
        let calls = calls.clone();
        move |mut input| {
            calls.fetch_add(1, Ordering::Relaxed);
            let Array(values) = &mut input else {
                panic!("expected array")
            };
            assert_eq!(values.len(), 153600);
            assert_eq!(values[0], U32(42));
            values[0] = U32(100);
            Ok(u32s(vec![7; 153600]))
        }
    };
    assert_eq!(
        guest.call_with_callback("exchange", good()).unwrap(),
        U32(49)
    );
    assert_eq!(calls.load(Ordering::Relaxed), 1);
    assert!(
        guest
            .call_with_callback("exchange", |_| Ok(u32s(vec![0; 600000])))
            .is_err()
    );
    assert_eq!(calls.load(Ordering::Relaxed), 1);
    assert_eq!(
        guest.call_with_callback("exchange", good()).unwrap(),
        U32(49)
    );
}

#[test]
fn loop_cleanup_reclaims_imported_replies_alongside_nominal_owners() {
    let source = r#"
type Running is data = $Running { values: #[U32], steps: U32 }

func advance (state: own Running) -> (byte: U8): Running =>
  let $Running { values, steps } = state
  if steps == 63:
    let next: #[U32] = #[values.at 0 + byte.to_u32]
    return $Running { values: next, steps: steps + 1 }
  if 0 < values.length:
    values[0] := self + byte.to_u32
  return $Running { values, steps: steps + 1 }

io sum (read: U32 -> #[U8] ! {Foreign}): U32 ! {Foreign} =>
  let state = $Running { values: #[0], steps: 0 }
  for i in 0 .. 128:
    use packet <- read i
    state := advance self (packet.at (packet.length - 1))
  let $Running { values, steps } = state
  return values.at 0 + steps
"#;
    let build = compile(source);
    let pointer = Arc::new(AtomicU32::new(0));
    let calls = Arc::new(AtomicU32::new(0));
    let host_pointer = pointer.clone();
    let host_calls = calls.clone();
    let mut transport = Transport::with_linker(build.wasm(), |store, linker, module| {
        let imports = module.function_imports();
        let [(namespace, name, _, signature)] = imports.as_slice() else {
            panic!("expected one import")
        };
        assert_eq!((*namespace, *name), ("squid:host/1", "call_u32_array_u8"));
        let func = store.create_host_func_with_caller((*signature).clone(), move |_, args| {
            assert!(matches!(args, [Value::Ref(_), Value::I32(index)] if *index as u32 == host_calls.fetch_add(1, Ordering::Relaxed)));
            Ok(vec![Value::I32(host_pointer.load(Ordering::Relaxed) as i32)])
        }).unwrap();
        linker
            .define(namespace, name, External::Func(func))
            .unwrap();
    });
    let length = 16384u32;
    let ptr = transport.allocate(length + 4);
    transport.write(ptr, &length.to_le_bytes());
    transport.write(ptr + 4 + length - 1, &[7]);
    pointer.store(ptr, Ordering::Relaxed);
    let before = transport.size();
    let callback = transport.store.create_extern_ref(1).unwrap();
    assert_eq!(transport.call("sum", &[callback]), 1024);
    assert_eq!(calls.load(Ordering::Relaxed), 128);
    assert!(transport.size() <= before + 3 * 65536);
}

#[test]
fn scalar_only_abi_has_an_invocation_boundary_without_transport() {
    let mut guest = guest(
        r#"
const state: Array U32 = #[41]
io const next = func (delta: U32) => return @u32.add state[0] delta
"#,
    );
    assert_eq!(guest.abi().unwrap().version, 8);
    for section in ["squid:ownership", "squid:tasks"] {
        assert!(guest.custom_sections(section).unwrap().is_empty());
    }
    assert_eq!(
        guest
            .guest
            .module()
            .exports()
            .iter()
            .map(|(name, ..)| *name)
            .collect::<Vec<_>>(),
        ["next", "squid:finish_invocation"]
    );
    assert_eq!(guest.call("next", U32(1)).unwrap(), U32(42));
    assert_eq!(guest.call("next", U32(2)).unwrap(), U32(43));
}

#[test]
fn abi_8_rejects_forged_ownership_and_tasks_sections() {
    use crate::helpers::custom;
    use squid_cli::wasm_abi::{WtimeGuest, parse_abi_manifest};

    let built = compile("io next (delta: U32): U32 => return delta + 41");
    for (name, payload) in [
        ("squid:ownership", &[1, 0, 1][..]),
        ("squid:tasks", &[2, 0]),
    ] {
        let mut bytes = built.wasm().to_vec();
        bytes.extend(custom(name, payload));
        assert!(parse_abi_manifest(&bytes).unwrap_err().contains(name));
        let error = WtimeGuest::compile(&bytes, Config::default())
            .err()
            .unwrap();
        assert!(error.contains(name), "{error}");
    }
}
