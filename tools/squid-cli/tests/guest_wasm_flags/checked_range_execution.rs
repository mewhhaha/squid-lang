use super::helpers::*;
use squid_cli::test_harness::{BuildOptions, TempProject, std_root};
#[test]
fn scalar_ranges_preserve_bounds_early_exits_and_visible_writes() {
    let mut guest = compile(
        r###"
func half (values: Array U32): U32 => return values.length / 2
io scan (values: Array U32): U32 => do:
  let sum = 0
  for i in 0..values.length:
    sum := self + values[i]
  return sum
io suffix (values: Array U32): U32 => do:
  let sum = 0
  for i in 3..@array.length values:
    sum := self + values[i]
  return sum
io prefix (values: Array U32): U32 => do:
  let sum = 0
  let limit = half values
  if limit <= values.length:
    for i in 0..limit:
      sum := self + values[i]
  return sum
io stop (values: Array U32): U32 => do:
  let sum = 0
  for i in 0..values.length:
    if values[i] == 7:
      break
    sum := self + values[i]
  return sum
io replace (values: own Array U32): U32 => do:
  let sum = 0
  for i in 0..values.length:
    values[i] := values[i] + 1
    sum := self + values[i]
  return sum
io next (values: Array U32): U32 => do:
  let sum = 0
  for i in 0..values.length:
    sum := self + values.at (i + 1)
  return sum
"###,
    );
    let sum = |items: &[u32]| items.iter().copied().fold(0u32, u32::wrapping_add);
    for input in [&[][..], &[2], &[1, 2, 7, 9], &[u32::MAX, 4]] {
        check(
            &mut guest,
            "scan",
            words(input.iter().copied()),
            U32(sum(input)),
        );
        check(
            &mut guest,
            "suffix",
            words(input.iter().copied()),
            U32(sum(input.get(3..).unwrap_or_default())),
        );
        check(
            &mut guest,
            "prefix",
            words(input.iter().copied()),
            U32(sum(&input[..input.len() / 2])),
        );
        let stop = input.iter().position(|&x| x == 7).unwrap_or(input.len());
        check(
            &mut guest,
            "stop",
            words(input.iter().copied()),
            U32(sum(&input[..stop])),
        );
        check(
            &mut guest,
            "replace",
            words(input.iter().copied()),
            U32(sum(input).wrapping_add(input.len() as u32)),
        );
        if input.is_empty() {
            check(&mut guest, "next", words([]), U32(0));
        } else {
            guest.call_expect_trap("next", words(input.iter().copied()));
        }
        check(
            &mut guest,
            "scan",
            words(input.iter().copied()),
            U32(sum(input)),
        );
    }
}

#[test]
fn custom_prelude_length_retains_its_semantics() {
    let prelude = std::fs::read_to_string(std_root().join("prelude.sq")).unwrap();
    let standard = "func Array.length (values: #[a]): U32 => @array.length values";
    assert!(prelude.contains(standard));
    let tmp = TempProject::new().unwrap();
    let path = tmp
        .write(
            "prelude.sq",
            prelude.replacen(
                standard,
                "func Array.length (values: #[a]): U32 => (@array.length values) / 2",
                1,
            ),
        )
        .unwrap();
    let mut guest = guest(&build_with(
        r###"
io scan (values: Array U32): U32 => do:
  let sum = 0
  for i in 0..values.length:
    sum := self + values.at i
  return sum
"###,
        &BuildOptions {
            prelude: Some(path),
            ..BuildOptions::default()
        },
    ));
    check(&mut guest, "scan", words([1, 2, 4, 8]), U32(3));
}
