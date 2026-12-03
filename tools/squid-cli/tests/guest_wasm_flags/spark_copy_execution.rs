use super::helpers::*;
use squid_cli::test_harness::{GuestInstance, HostImports};
use squid_cli::wasm_abi::GuestError;
use wtime_runtime::Config;

const SOURCE: &str = r###"
func prepare_mask (mask: U32): U32 => return mask
func run_with_mask (mask: U32) -> (x: U32): U32 => return @u32.bit_xor mask x
#kernel const with_world: Kernel [U32, U32, U32] = { prepare: prepare_mask, run: run_with_mask }

#kernel func fault (x: U32): U32 => return if x == 1 then @panic "worker trap" else x

#kernel func stalled (x: U32): U32 => return do:
  if x == 1:
    for ever:
      continue
  return x
"###;

fn kernel_header(guest: &GuestInstance) -> Reader<'_> {
    assert_eq!(guest.abi().unwrap().version, 8);
    let sections = guest.custom_sections("squid:kernels").unwrap();
    assert_eq!(sections.len(), 1);
    let mut reader = Reader(sections[0]);
    assert_eq!(reader.leb(), 1);
    let transport = reader.leb();
    assert!(transport >= 8 && transport % 4 == 0);
    assert_eq!(reader.leb(), 3);
    reader
}

fn prepared_exports(guest: &GuestInstance) -> (String, String) {
    let mut reader = kernel_header(guest);
    assert_eq!(reader.name(), "with_world");
    assert_eq!(reader.byte(), 1, "fixed-output prepared kernel");
    assert_word_schema(&mut reader, 5);
    assert_word_schema(&mut reader, 5);
    reader.take(3 * 8); // I/O schema, implementation and binding hashes
    assert_word_schema(&mut reader, 5);
    let prepare = reader.name();
    let clear = reader.name();
    for (name, flags) in [("fault", 0), ("stalled", 0)] {
        assert_eq!(reader.name(), name);
        assert_eq!(reader.byte(), flags);
        assert_word_schema(&mut reader, 5);
        assert_word_schema(&mut reader, 5);
        reader.take(3 * 8);
    }
    assert!(reader.0.is_empty());
    (prepare.into(), clear.into())
}

#[test]
fn prepared_kernel_copies_context_and_emits_fixed_words() {
    let mut guest = compile(SOURCE);
    let (prepare, clear) = prepared_exports(&guest);
    guest.call_expect_trap("with_world", words([]));
    let mut context = words([0x0100_0001]);
    assert_eq!(guest.call(&prepare, &context).unwrap(), Unit);
    let Array(values) = &mut context else {
        unreachable!()
    };
    values[0] = U32(0);
    check(
        &mut guest,
        "with_world",
        words([0, 1, 2]),
        words([16777217, 16777216, 16777219]),
    );
    check(&mut guest, "with_world", words([]), words([]));
    check(&mut guest, &clear, Unit, Unit);
    guest.call_expect_trap("with_world", words([]));
}

#[test]
fn copied_kernel_chunks_keep_input_order() {
    let result = build(SOURCE);
    let mut direct = guest(&result);
    let (prepare, _) = prepared_exports(&direct);
    let rows = [5, 4, 3, 2, 1, 0, u32::MAX];
    let mask = 0x0100_0000;
    check(&mut direct, &prepare, words([mask]), Unit);
    let expected = direct.call("with_world", words(rows)).unwrap();
    assert_eq!(expected, words(rows.map(|x| x ^ mask)));
    for workers in [1, 2, 4] {
        let mut instances: Vec<_> = (0..workers)
            .map(|_| {
                let mut worker = guest(&result);
                check(&mut worker, &prepare, words([mask]), Unit);
                check(&mut worker, "with_world", words([]), words([]));
                worker
            })
            .collect();
        let mut replies = Vec::new();
        for (index, chunk) in rows.chunks(2).enumerate() {
            let Array(packet) = instances[index % workers]
                .call("with_world", words(chunk.iter().copied()))
                .unwrap()
            else {
                panic!("expected word packet")
            };
            replies.extend(packet);
        }
        assert_eq!(Array(replies), expected);
    }
}

#[test]
fn kernel_traps_recover_and_spinning_code_exhausts_fuel() {
    let result = build(SOURCE);
    let mut guest = guest(&result);
    let trap = guest.call_expect_trap("fault", words([7, 1, 9]));
    assert!(trap.message.contains("worker trap"), "{trap:?}");
    check(&mut guest, "fault", words([7, 8, 9]), words([7, 8, 9]));

    let mut config = Config::default();
    config.limits.fuel = Some(100_000);
    let mut guest =
        GuestInstance::with_imports(result.wasm(), config, &HostImports::default()).unwrap();
    check(
        &mut guest,
        "stalled",
        words([0xff00_0000]),
        words([0xff00_0000]),
    );
    let error = guest.call("stalled", words([0xff00_0000, 1])).unwrap_err();
    assert!(matches!(
        error,
        GuestError::Trap { .. } | GuestError::Runtime(_)
    ));
    assert!(error.to_string().contains("fuel"), "{error}");
}
