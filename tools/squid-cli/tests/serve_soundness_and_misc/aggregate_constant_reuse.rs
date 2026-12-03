use super::helpers::*;
use squid_cli::test_harness::TempProject;

// A trapping constant compiles and traps when first read.
#[test]
fn retained_aggregates_match_fresh_builds_through_edits_and_recovery() {
    let project = TempProject::new().unwrap();
    let entry = project.write("main.sq", "").unwrap();
    project
        .write("dep.sq", "const shared: Array U32 = #[1, 2, 3]\n")
        .unwrap();
    let mut retained = session(&entry, no_prelude(), 30);
    let moved = "const moved: Array U32 = #[7, 8]\nio const early = func (i: U32) => return if @u32.lt i (@array.length moved) then moved[i] else 0\n";
    for (prefix, tail, other) in [
        ("", 30, "0"),
        ("", 30, "1"),
        (moved, 30, "1"),
        ("", 31, "2"),
        ("", 31, "@u32.div 1 0"),
        ("", 31, "3"),
    ] {
        let source = r####"import * as dep from "./dep"
${prefix}const table: Array U32 = #[10, 20, ${tail}]
type Pair is data = $Pair { left: U32, right: U32 }
const pair = $Pair { left: 20, right: 22 }
const aliased = (table, table)
const other = ${other}
io const pick = func (i: U32) => return if @u32.lt i (@array.length table) then table[i] else 0
io const first = func () => return do:
  let $Pair { left, right } = pair
  break @u32.add left right
io const sum_alias = func (i: U32) => return do:
  let (left, right) = aliased
  break if @u32.lt i (@array.length left) then if @u32.lt i (@array.length right) then @u32.add left[i] right[i] else 0 else 0
io const from_dep = func (i: U32) => return if @u32.lt i (@array.length dep.shared) then dep.shared[i] else 0
io const unrelated = func () => return other
"####
            .replace("${prefix}", prefix).replace("${tail}", &tail.to_string()).replace("${other}", other);
        let result = update(&mut retained, &source);
        let expected = update(&mut session(&entry, no_prelude(), 30), &source);
        assert_eq!(result.wasm(), expected.wasm());
        let mut guest = guest(&result);
        assert_eq!(word(&mut guest, "pick", 2), tail);
        assert_eq!(call(&mut guest, "first", Unit), U32(42));
        assert_eq!(word(&mut guest, "sum_alias", 1), 40);
        assert_eq!(word(&mut guest, "from_dep", 2), 3);
        if other.contains("div") {
            guest.call_expect_trap("unrelated", Unit);
        } else {
            assert_eq!(
                call(&mut guest, "unrelated", Unit),
                U32(other.parse().unwrap())
            );
        }
    }
}
