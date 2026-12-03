use squid_cli::test_harness::{AbiValue::U32, BuildOptions, ProjectClient, repo_root};
use wtime_runtime::Value::I32;

use super::helpers::{call, instantiate, memory_bytes, raw_call, run};

const TERMINAL_READS: &str =
    include_str!("../../../../compiler-goose/tests/fixtures/direct/terminal_scratch_reads.sq");

#[test]
fn retained_alias_observes_writes_without_repeated_memory_growth() {
    let entry = repo_root().join("benchmarks/runtime-boundaries/acyclic-updates.sq");
    let mut session = ProjectClient::open(entry, BuildOptions::default()).unwrap();
    let mut guest = instantiate(&session.build().unwrap());
    session.close().unwrap();

    let expected = (0..4096).map(|step| 2 * step).sum();
    for repeat in 0..4 {
        let before = memory_bytes(&guest);
        assert_eq!(
            raw_call(&mut guest, "update_snapshots", &[I32(4096)]),
            [I32(expected)]
        );
        if repeat > 0 {
            assert_eq!(memory_bytes(&guest), before);
        }
    }
}

#[test]
fn terminal_scalar_read_releases_scratch_before_fresh_loop_result() {
    let stored_record = TERMINAL_READS
        .replace("g: Array U32 }", "g: Array U32, h: Array U32 }")
        .replace("g: #[7] }", "g: #[7], h: #[8] }");
    assert_ne!(stored_record, TERMINAL_READS);
    for source in [TERMINAL_READS, &stored_record] {
        let mut guest = run(source);
        for (name, expected) in [
            ("fresh", 16837),
            ("in_place", 16837),
            ("nested", 16837),
            ("alias_result", 33081),
        ] {
            call(&mut guest, name, U32(16384), U32(expected));
        }
    }
}

#[test]
fn terminal_release_preserves_reads_publication_and_traps() {
    let mut guest = run(TERMINAL_READS);
    call(&mut guest, "future_read", U32(4), U32(31));
    call(&mut guest, "later_capture", U32(4), U32(31));
    call(&mut guest, "mapper_publication", U32(4), U32(63));
    call(&mut guest, "nested_fill", U32(16384), U32(11250));
    let trap = guest.call_expect_trap("mapper_trap", U32(1));
    assert!(trap.message.contains("divide by zero"), "{trap:?}");
}
