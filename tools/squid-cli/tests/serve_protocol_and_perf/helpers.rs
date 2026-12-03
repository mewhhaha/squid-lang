use squid_cli::project_client::{BuildOptions, BuildResult};
use squid_cli::test_harness::{AbiValue, CompilerMode, GuestInstance, compile_source_with};
use wtime_runtime::External;

pub fn build(source: &str, options: &BuildOptions) -> BuildResult {
    compile_source_with(source, options, CompilerMode::Session).unwrap()
}

pub fn guest(source: &str) -> GuestInstance {
    GuestInstance::new(build(source, &BuildOptions::default()).wasm()).unwrap()
}

pub fn words(values: impl IntoIterator<Item = u32>) -> AbiValue {
    AbiValue::Array(values.into_iter().map(AbiValue::U32).collect())
}

pub fn floats(values: impl IntoIterator<Item = f32>) -> AbiValue {
    AbiValue::Array(values.into_iter().map(AbiValue::F32).collect())
}

pub fn as_words(value: AbiValue) -> Vec<u32> {
    let AbiValue::Array(items) = value else {
        panic!("expected numeric array, got {value:?}");
    };
    items
        .into_iter()
        .map(|item| match item {
            AbiValue::U32(word) => word,
            AbiValue::F32(float) => float.to_bits(),
            _ => panic!("expected U32 or F32 lane, got {item:?}"),
        })
        .collect()
}

pub fn u64_at(words: &[u32], offset: usize) -> u64 {
    u64::from(words[offset]) | (u64::from(words[offset + 1]) << 32)
}

pub fn lcg(state: u32) -> u32 {
    state.wrapping_mul(1_664_525).wrapping_add(1_013_904_223)
}

pub fn memory_bytes(guest: &GuestInstance) -> u64 {
    let runtime = &guest.runtime;
    let External::Memory(memory) = runtime
        .instance
        .export(&runtime.store, "squid:memory")
        .unwrap()
    else {
        panic!("expected guest memory");
    };
    const PAGE: u64 = 65_536;
    let has_page = |page| runtime.store.read_memory(memory, page * PAGE, 1).is_ok();
    let mut end = 1;
    while has_page(end) {
        end *= 2;
    }
    let mut start = 0;
    while start < end {
        let mid = start + (end - start) / 2;
        if has_page(mid) {
            start = mid + 1;
        } else {
            end = mid;
        }
    }
    start * PAGE
}

fn read_byte(bytes: &mut &[u8]) -> u8 {
    let (&byte, rest) = bytes.split_first().expect("truncated Wasm");
    *bytes = rest;
    byte
}

fn read_leb(bytes: &mut &[u8]) -> u64 {
    let mut value = 0;
    for shift in (0..64).step_by(7) {
        let byte = read_byte(bytes);
        value |= u64::from(byte & 0x7f) << shift;
        if byte & 0x80 == 0 {
            return value;
        }
    }
    panic!("invalid Wasm LEB128");
}

fn skip_leb(bytes: &mut &[u8], count: u64) {
    for _ in 0..count {
        read_leb(bytes);
    }
}

fn read_vector<'a>(bytes: &mut &'a [u8]) -> &'a [u8] {
    let size = usize::try_from(read_leb(bytes)).unwrap();
    let (contents, rest) = bytes.split_at(size);
    *bytes = rest;
    contents
}

fn skip_memarg(bytes: &mut &[u8]) {
    let flags = read_leb(bytes);
    if flags & 0x40 != 0 {
        read_leb(bytes); // explicit memory index
    }
    read_leb(bytes); // offset
}

// Scan instruction boundaries for the direct backend's instruction set.
// A local, constant, branch target, or SIMD immediate can contain opcode bytes.
fn instruction_prefix<'a>(body: &mut &'a [u8]) -> &'a [u8] {
    let start = *body;
    let opcode = read_byte(body);
    let mut prefix_len = 1;
    match opcode {
        0x00 | 0x01 | 0x05 | 0x0b | 0x0f | 0x1a | 0x1b | 0x45..=0xc4 | 0xd1 => {}
        0x02..=0x04
        | 0x0c
        | 0x0d
        | 0x10
        | 0x12
        | 0x14
        | 0x15
        | 0x20..=0x26
        | 0x3f..=0x42
        | 0xd0
        | 0xd2 => skip_leb(body, 1),
        0x11 | 0x13 => skip_leb(body, 2),
        0x0e => {
            let targets = read_leb(body);
            skip_leb(body, targets + 1);
        }
        0x1c => {
            let types = read_leb(body);
            skip_leb(body, types);
        }
        0x28..=0x3e => skip_memarg(body),
        0x43 => *body = &body[4..],
        0x44 => *body = &body[8..],
        0xfc | 0xfd => {
            let sub = read_leb(body);
            prefix_len = start.len() - body.len();
            match (opcode, sub) {
                (0xfc, 0..=7) => {}
                (0xfc, 8 | 10 | 12 | 14) => skip_leb(body, 2),
                (0xfc, 9 | 11 | 13 | 15..=17) => skip_leb(body, 1),
                (0xfd, 0..=11 | 92 | 93) => skip_memarg(body),
                (0xfd, 12 | 13) => *body = &body[16..],
                (0xfd, 21..=34) => *body = &body[1..],
                (0xfd, 84..=91) => {
                    skip_memarg(body);
                    *body = &body[1..];
                }
                (0xfd, 14..=20 | 35..=83 | 94..=0x113) => {}
                _ => panic!("unsupported Wasm subopcode {opcode:#x}:{sub:#x}"),
            }
        }
        _ => panic!("unsupported Wasm opcode {opcode:#x}"),
    }
    &start[..prefix_len]
}

pub fn count_opcodes(wasm: &[u8], opcode: &[u8]) -> usize {
    assert_eq!(&wasm[..8], b"\0asm\x01\0\0\0");
    let mut sections = &wasm[8..];
    while !sections.is_empty() {
        let id = read_byte(&mut sections);
        let mut payload = read_vector(&mut sections);
        if id != 10 {
            continue;
        }
        let count = read_leb(&mut payload);
        let mut matches = 0;
        for _ in 0..count {
            let mut body = read_vector(&mut payload);
            let locals = read_leb(&mut body);
            for _ in 0..locals {
                read_leb(&mut body);
                read_byte(&mut body);
            }
            while !body.is_empty() {
                matches += usize::from(instruction_prefix(&mut body).starts_with(opcode));
            }
        }
        assert!(payload.is_empty());
        return matches;
    }
    0
}
