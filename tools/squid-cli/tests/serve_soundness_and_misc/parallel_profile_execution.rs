use super::helpers::*;
use squid_cli::test_harness::TempProject;

const SOURCE: &str = "io const answer = func (value: U32): U32 => return @u32.add value 1\n";

fn check_profile(profile_backend: bool) {
    let project = TempProject::new().unwrap();
    let entry = project.write("main.sq", SOURCE).unwrap();
    let mut options = no_prelude();
    options.frontend_workers = Some(4);
    let mut ordinary = session(&entry, options.clone(), 5);
    let reference = update(&mut ordinary, SOURCE);
    options.profile_backend = profile_backend;
    options.profile_trace = true;
    let mut profiled = session(&entry, options, 5);
    for (source, expected) in [
        (SOURCE, 42),
        (&SOURCE.replace("value 1", "value 2"), 43),
        (SOURCE, 42),
    ] {
        let built = update(&mut profiled, source);
        if source == SOURCE {
            assert_eq!(built.wasm(), reference.wasm());
        }
        assert_eq!(word(&mut guest(&built), "answer", 41), expected);
        let rejected = update(&mut profiled, "io const answer: U32 = 1.5\n");
        assert!(!rejected.ok);
    }
}

#[test]
fn trace_only_preserves_output_and_failed_edit_recovery() {
    check_profile(false);
}

#[test]
fn backend_profile_preserves_output_and_failed_edit_recovery() {
    check_profile(true);
}
