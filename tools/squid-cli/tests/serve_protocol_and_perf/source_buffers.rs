use std::io::ErrorKind;
#[cfg(unix)]
use std::os::unix::fs::symlink as symlink_dir;
#[cfg(windows)]
use std::os::windows::fs::symlink_dir;

use squid_cli::project_client::{BuildOptions, BuildResult, MAX_METADATA_BYTES};
use squid_cli::test_harness::{AbiValue::U32, GuestInstance, TempProject};

const MAIN: &str = "import {value} from \"./dep\"\nio const answer: U32 = value\n";

fn value(n: u32) -> String {
    format!("const value: U32 = {n}\n")
}

fn answer(result: &BuildResult, expected: u32) {
    let guest = GuestInstance::new(result.wasm()).unwrap();
    assert_eq!(guest.read_constant("answer").unwrap(), U32(expected));
}

#[test]
fn virtual_sources_include_dependencies_prelude_and_aliases() {
    let project = TempProject::new().unwrap();
    let root = project.path().join("never-created");
    let options = BuildOptions {
        prelude: Some(root.join("prelude.sq")),
        aliases: [("pkg/".into(), root.join("packages"))].into(),
        ..BuildOptions::default()
    };
    let mut client = project.open("never-created/main.sq", options).unwrap();
    for (path, source) in [
        (
            "main.sq",
            "import {value} from \"./dep\"\nimport {extra} from \"pkg/extra\"\nio const answer: U32 = @u32.add value extra\n",
        ),
        (
            "dep.sq",
            "const values = #[1, 2]\nconst value: U32 = values[1]\n",
        ),
        (
            "prelude.sq",
            "const increment = func (x: U32) : U32 => return @u32.add x 1\n",
        ),
        ("packages/extra.sq", "const extra: U32 = increment 39\n"),
    ] {
        client.update(path, source);
    }
    answer(&client.build().unwrap(), 42);
    assert_eq!(
        std::fs::metadata(root).unwrap_err().kind(),
        ErrorKind::NotFound
    );
}

#[test]
fn in_flight_sources_are_snapshotted_and_reverting_reads_disk() {
    let project = TempProject::new().unwrap();
    project.write("main.sq", MAIN).unwrap();
    let dependency = project.write("dep.sq", value(41)).unwrap();
    let mut client = project.open("main.sq", BuildOptions::default()).unwrap();

    client.update("dep.sq", value(42));
    client.begin_build().unwrap();
    client.update("dep.sq", value(43));
    answer(&client.finish_build().unwrap(), 42);
    assert_eq!(client.revision(), 1);

    client.begin_build().unwrap();
    client.update("dep.sq", "invalid");
    client.revert("dep.sq");
    answer(&client.finish_build().unwrap(), 43);
    assert_eq!(client.revision(), 2);

    answer(&client.build().unwrap(), 41);
    assert_eq!(client.revision(), 3);
    assert_eq!(std::fs::read_to_string(dependency).unwrap(), value(41));
}

#[test]
fn invalid_edits_and_deletion_preserve_last_good_revision() {
    let project = TempProject::new().unwrap();
    let mut client = project.open("main.sq", BuildOptions::default()).unwrap();
    client.update("main.sq", MAIN);
    client.update("dep.sq", value(42));
    answer(&client.build().unwrap(), 42);
    for text in ["const value: U32 = false\n", "const value =\n"] {
        client.update("dep.sq", text);
        assert!(!client.build().unwrap().ok);
        assert_eq!(client.revision(), 1);
    }
    client.delete("dep.sq");
    assert!(!client.build().unwrap().ok);
    assert_eq!(client.revision(), 1);

    client.update("dep.sq", value(42));
    answer(&client.build().unwrap(), 42);
    assert_eq!(client.revision(), 2);

    client.revert("dep.sq");
    assert!(!client.build().unwrap().ok);
    assert_eq!(client.revision(), 2);
    client.update("dep.sq", value(43));
    answer(&client.build().unwrap(), 43);
}

#[test]
fn large_source_buffers_travel_as_binary_payload() {
    let project = TempProject::new().unwrap();
    let mut client = project.open("main.sq", BuildOptions::default()).unwrap();
    client.update(
        "main.sq",
        format!(
            "// {}\nio const answer: U32 = 42\n",
            "x".repeat(1024 * 1024 + 17)
        ),
    );
    let result = client.build().unwrap();
    answer(&result, 42);
    assert!(
        result
            .metrics
            .raw_stats
            .unwrap()
            .get("sourceBytes")
            .unwrap()
            .as_u64()
            .unwrap()
            > 1024 * 1024
    );
}

#[test]
fn buffer_validation_recovers_after_limits_and_canonical_aliases() {
    let project = TempProject::new().unwrap();
    symlink_dir(project.path(), project.path().join("alias")).unwrap();
    let mut client = project.open("main.sq", BuildOptions::default()).unwrap();
    let pid = client.pid();

    // A lone UTF-16 surrogate cannot enter a native String source overlay.
    assert!(String::from_utf16(&[0xd800]).is_err());
    client.update("main.sq", "x".repeat(MAX_METADATA_BYTES + 1));
    let error = client.build().unwrap_err();
    assert!(error.contains("limit"), "{error}");
    assert_eq!(client.pid(), pid);
    assert_eq!(client.revision(), 0);

    client.update("main.sq", "io const answer = 1\n");
    client.update("alias/main.sq", "io const answer = 2\n");
    let conflict = client.build().unwrap();
    assert!(!conflict.ok);
    assert_eq!(client.revision(), 0);
    assert_eq!(conflict.diagnostics[0].code, "DuplicateSourcePath");
    client.revert("alias/main.sq");
    client.update("main.sq", "io const answer: U32 = 42\n");
    answer(&client.build().unwrap(), 42);
    assert_eq!(client.pid(), pid);
}
