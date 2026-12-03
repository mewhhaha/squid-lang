use super::helpers::*;

fn build(name: &str) -> BuildResult {
    session(
        &fixture(name),
        &BuildOptions {
            storage: storage(16384, 16384, 16384, 16384, 128),
            ..no_prelude()
        },
    )
}

fn instantiate(name: &str) -> GuestInstance {
    let guest = guest(&build(name));
    assert_eq!(guest.abi().unwrap().version, 8);
    guest
}

#[test]
fn globals_retain_read_aliases_and_recover_after_trap() {
    let mut guest = instantiate("global_call_read.sq");
    for index in [0, 1, 2, 1, 0] {
        let expected = [5, 11, 17][index as usize] + index;
        assert_eq!(call(&mut guest, "twice", U32(index)), U32(expected * 2));
        assert_eq!(call(&mut guest, "eight", U32(index)), words([expected; 8]));
    }
    runtime_trap(&mut guest, "twice", U32(3));
    assert_eq!(call(&mut guest, "twice", U32(0)), U32(10));
}

#[test]
fn first_executed_global_reference_can_follow_a_branch() {
    let mut guest = instantiate("global_call_conditional.sq");
    for flag in [false, true, false, true] {
        assert_eq!(
            call(&mut guest, "answer", Bool(flag)),
            U32(if flag { 32 } else { 10 })
        );
    }
}

#[test]
fn globals_retain_initialization_across_calls() {
    let mut guest = instantiate("global_call_initialization.sq");
    assert_eq!(
        call(&mut guest, "answer", U32(5)),
        words([10, 101, 203, 319, 319])
    );
    assert_eq!(call(&mut guest, "advance", U32(7)), U32(107));
}

#[test]
fn global_call_mutation_and_observation() {
    let mut guest = instantiate("global_call_mutation.sq");
    assert_eq!(call(&mut guest, "mutate", U32(3)), words([1, 2, 4, 9, 3]));
    assert_eq!(call(&mut guest, "observe", U32(0)), U32(4));
    assert_eq!(call(&mut guest, "count", Unit), U32(1));
    for (name, flag, expected) in [
        ("mixed", false, 8),
        ("mixed", true, 103),
        ("inactive", false, 11),
        ("inactive", true, 8),
    ] {
        assert_eq!(call(&mut guest, name, Bool(flag)), U32(expected));
    }
}

#[test]
fn module_const_global_cannot_be_mutated() {
    build("global_call_freeze.sq").assert_fails_with_code("aliased_update");
}
