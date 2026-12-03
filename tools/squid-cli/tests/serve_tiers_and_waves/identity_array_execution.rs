use super::helpers::{build, guest, open, scalar};
use squid_cli::project_client::BuildOptions;
use squid_cli::test_harness::TempProject;

#[test]
fn identity_sharing_rechecks_imported_wrappers_after_edits() {
    let project = TempProject::new().unwrap();
    project
        .write(
            "main.sq",
            r###"import {generate} from "./helper"
io const run = func (seed: U32) => return do:
  let saved = #[seed]
  let copied = generate saved.length (func index => return saved.at index)
  break copied.at 0
"###,
        )
        .unwrap();
    let original = "const generate = func count => return func callback => return @array.generate count callback\n";
    let edited = "const generate = func count => return func callback => return @array.generate count (func index => return callback index + 1)\n";
    project.write("helper.sq", original).unwrap();
    let mut retained = open(&project, BuildOptions::default());
    let mut baseline = None;
    for (source, expected) in [(original, 42), (edited, 43), (original, 42)] {
        retained.update("helper.sq", source);
        let result = build(&mut retained);
        assert_eq!(scalar(&mut guest(&result), "run", 42), expected);
        let mut fresh = open(&project, BuildOptions::default());
        fresh.update("helper.sq", source);
        assert_eq!(result.wasm(), build(&mut fresh).wasm());
        let baseline = baseline.get_or_insert_with(|| result.wasm().to_vec());
        if source == original {
            assert_eq!(result.wasm(), baseline);
        }
    }
}
