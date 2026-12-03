use super::helpers::{lanes, logged_callback, run, scalar, words};
use squid_cli::test_harness::{AbiValue, GuestInstance};
use squid_cli::wasm_abi::GuestError;

const SOURCE: &str = r###"const merge = func (dst: own Array U32) -> (src: Array U32) -> (left: U32) -> (mid: U32) -> (right: U32): Array U32 => return do:
  let i = left
  let j = @u32.add mid 1
  let k = left
  for ever:
    if @u32.lt mid i:
      break
    if @u32.lt right j:
      break
    if i >= src.length:
      break
    if j >= src.length:
      break
    if k >= dst.length:
      break
    if @u32.lt src[j] src[i]:
      dst[k] := src[j]
      j := @u32.add self 1
    else:
      dst[k] := src[i]
      i := @u32.add self 1
    k := @u32.add self 1
  return dst
const merge_logged = func (dst: own Array U32) -> (log: Array U32 -> U32 ! {Foreign}) -> (one: Array U32) -> (two: Array U32) -> (left: U32) -> (mid: U32) -> (right: U32) -> (offset: U32): Array U32 ! {Foreign} => return do:
  let i = left
  let j = @u32.add mid 1
  let k = offset
  for ever:
    if @u32.lt mid i:
      break
    if @u32.lt right j:
      break
    if @u32.lt (one.at j) (two.at i):
      let v = one.at j
      dst := dst.replace k v
      use _ <- log #[k, v]
      j := @u32.add self 1
    else:
      let v = two.at i
      dst := dst.replace k v
      use _ <- log #[k, v]
      i := @u32.add self 1
    k := @u32.add self 1
  return dst
const src: Array U32 = #[1, 3, 5, 7, 9, 13, 2, 4, 6, 8, 10, 12]
io const run = func (bounds: Array U32): Array U32 => return do:
  let target: Array U32 = @array.fill 12 99
  return merge target src (bounds.at 0) (bounds.at 1) (bounds.at 2)
io const run_trap = func (log: Array U32 -> U32 ! {Foreign}): Unit ! {Foreign} => return do:
  let target: Array U32 = @array.fill 12 99
  use _ <- merge_logged target log src src 0 5 12 0
  return ()
io const short_target = func (log: Array U32 -> U32 ! {Foreign}): Unit ! {Foreign} => return do:
  let small: Array U32 = @array.fill 3 99
  use _ <- merge_logged small log src src 0 5 11 0
  return ()
io const alias = func (): Array U32 => return do:
  let rows: Array U32 = #[1, 3, 5, 2, 4, 6]
  return merge rows rows.copy 0 2 5
io const ties = func (): Array U32 => return do:
  let rows: Array U32 = #[2, 2, 2, 2, 2, 2]
  let result: Array U32 = @array.fill 6 99
  return merge result rows 0 2 5
"###;
const RANGES: &str = r###"
const wide_src: Array U32 = @array.generate 48 (func index => return do:
  if @u32.lt index 24:
    return @u32.mul index 2
  return @u32.add (@u32.mul (@u32.sub index 24) 2) 1)
const late_src: Array U32 = @array.generate 48 (func index => return do:
  if @u32.lt index 24:
    return @u32.add index 100
  return @u32.sub index 24)
const left_rows: Array U32 = @array.generate 32 (func index => return @u32.mul index 2)
const right_rows: Array U32 = @array.generate 64 (func index => return do:
  if @u32.lt index 32:
    return 0
  return @u32.add (@u32.mul (@u32.sub index 32) 2) 1)
io const wide = func (bounds: Array U32): Array U32 => return do:
  let target: Array U32 = @array.fill (bounds.at 3) 99
  return merge_offset target wide_src (bounds.at 0) (bounds.at 1) (bounds.at 2) (bounds.at 4)
io const wide_store_trap = func (log: Array U32 -> U32 ! {Foreign}): Unit ! {Foreign} => return do:
  let target: Array U32 = @array.fill 48 99
  use offset <- log #[]
  use _ <- merge_logged target log wide_src wide_src 0 23 47 offset
  return ()
io const wide_source_trap = func (log: Array U32 -> U32 ! {Foreign}): Unit ! {Foreign} => return do:
  let target: Array U32 = @array.fill 48 99
  use _ <- merge_logged target log late_src late_src 0 23 63 0
  return ()
io const wide_alias = func (): Array U32 => return do:
  let rows = @storage.copy wide_src
  return merge rows rows.copy 0 23 47
io const wide_ties = func (right: U32): Array U32 => return do:
  let rows: Array U32 = @array.fill 48 7
  let target: Array U32 = @array.fill 24 99
  return merge target rows 0 23 right
io const separate = func (): Array U32 => return do:
  let target: Array U32 = @array.fill 63 99
  return merge_separate target right_rows left_rows 0 31 63
io const separate_trap = func (log: Array U32 -> U32 ! {Foreign}): Unit ! {Foreign} => return do:
  let target: Array U32 = @array.fill 64 99
  use _ <- merge_logged target log right_rows left_rows 0 39 63 0
  return ()
io const positions = func (bounds: Array U32): U32 => return do:
  let target: Array U32 = @array.fill 64 99
  if @u32.eq (bounds.at 5) 1:
    return merge_positions target late_src (bounds.at 0) (bounds.at 1) (bounds.at 2) (bounds.at 4)
  if @u32.eq (bounds.at 5) 2:
    let equal: Array U32 = @array.fill 48 7
    return merge_positions target equal (bounds.at 0) (bounds.at 1) (bounds.at 2) (bounds.at 4)
  if @u32.eq (bounds.at 5) 3:
    let rows = @storage.copy wide_src
    return merge_positions rows rows.copy (bounds.at 0) (bounds.at 1) (bounds.at 2) (bounds.at 4)
  return merge_positions target wide_src (bounds.at 0) (bounds.at 1) (bounds.at 2) (bounds.at 4)
"###;

fn source() -> String {
    let (body, _) = SOURCE.split_once("\nconst merge_logged =").unwrap();
    let offset = body
        .replace("const merge =", "const merge_offset =")
        .replace(
            "(right: U32): Array U32",
            "(right: U32) -> (offset: U32): Array U32",
        )
        .replace("let k = left", "let k = offset");
    let separate = body
        .replace("const merge =", "const merge_separate =")
        .replace("(src: Array U32)", "(one: Array U32) -> (two: Array U32)")
        .replace("i >= src.length", "i >= two.length")
        .replace("j >= src.length", "j >= one.length")
        .replace("src[j]", "one[j]")
        .replace("src[i]", "two[i]");
    let positions = offset
        .replace("const merge_offset =", "const merge_positions =")
        .replace("): Array U32", "): U32")
        .replace(
            "return dst",
            "return @u32.add (@u32.mul i 65536) (@u32.add (@u32.mul j 256) k)",
        );
    format!("{SOURCE}{offset}\n{separate}\n{positions}{RANGES}")
}

fn merge(
    one: &[u32],
    two: &[u32],
    mut dst: Vec<u32>,
    [left, mid, right]: [u32; 3],
    offset: u32,
) -> (Vec<u32>, [u32; 3]) {
    let (mut i, mut j, mut k) = (left, mid.wrapping_add(1), offset);
    while i <= mid && j <= right {
        let (Some(first), Some(second), Some(out)) = (
            one.get(j as usize),
            two.get(i as usize),
            dst.get_mut(k as usize),
        ) else {
            break;
        };
        if first < second {
            *out = *first;
            j += 1;
        } else {
            *out = *second;
            i += 1;
        }
        k += 1;
    }
    (dst, [i, j, k])
}

fn trap_prefix(guest: &mut GuestInstance, name: &str, capacity: usize, offset: u32) -> Vec<u32> {
    let (result, calls) = logged_callback(guest, name, move |arg| {
        AbiValue::U32(if words(arg).is_empty() { offset } else { 0 })
    });
    assert!(
        matches!(result, Err(GuestError::Trap { .. })),
        "{name}: {result:?}"
    );
    let mut dst = vec![99; capacity];
    for arg in calls {
        let pair = words(arg);
        if pair.is_empty() {
            continue;
        }
        let [k, v] = pair.as_slice() else {
            panic!("expected index/value pair");
        };
        dst[*k as usize] = *v;
    }
    dst
}

#[test]
fn checked_merge_loops_preserve_aliases_ties_skipped_accesses_and_trap_prefixes() {
    let mut guest = run(&source());
    let values = [1, 3, 5, 7, 9, 13, 2, 4, 6, 8, 10, 12];
    for bounds @ [left, _, _] in [
        [0, 5, 11],
        [2, 5, 11],
        [12, 5, u32::MAX],
        [0, 5, 5],
        [u32::MAX, 5, 11],
    ] {
        assert_eq!(
            lanes(&mut guest, "run", bounds),
            merge(&values, &values, vec![99; 12], bounds, left).0
        );
    }
    let alias = [1, 3, 5, 2, 4, 6];
    assert_eq!(
        lanes(&mut guest, "alias", ()),
        merge(&alias, &alias, alias.to_vec(), [0, 2, 5], 0).0
    );
    assert_eq!(lanes(&mut guest, "ties", ()), [2, 2, 2, 99, 99, 99]);
    assert_eq!(trap_prefix(&mut guest, "short_target", 3, 0), [1, 2, 3]);
    assert_eq!(
        trap_prefix(&mut guest, "run_trap", 12, 0),
        merge(&values, &values, vec![99; 12], [0, 5, 12], 0).0
    );
    let bounds = [0, u32::MAX, 0];
    assert_eq!(
        lanes(&mut guest, "run", bounds),
        merge(&values, &values, vec![99; 12], bounds, 0).0
    );

    let wide: Vec<_> = (0..24)
        .map(|i| i * 2)
        .chain((0..24).map(|i| i * 2 + 1))
        .collect();
    for input @ [left, mid, right, cap, offset] in [
        [0, 23, 47, 47, 0],
        [0, 23, 47, 48, 0],
        [0, 23, 47, 48, 1],
        [2, 23, 47, 48, 2],
        [0, 7, 15, 15, 0],
        [0, 6, 14, 15, 0],
        [48, 23, u32::MAX, 1, 0],
        [0, 23, 23, 1, 0],
    ] {
        assert_eq!(
            lanes(&mut guest, "wide", input),
            merge(
                &wide,
                &wide,
                vec![99; cap as usize],
                [left, mid, right],
                offset
            )
            .0
        );
    }
    assert_eq!(
        lanes(&mut guest, "wide_alias", ()),
        merge(&wide, &wide, wide.clone(), [0, 23, 47], 0).0
    );
    for right in [47, u32::MAX] {
        assert_eq!(lanes(&mut guest, "wide_ties", right), vec![7; 24]);
    }
    for offset in [2, u32::MAX - 1, u32::MAX] {
        assert_eq!(
            trap_prefix(&mut guest, "wide_store_trap", 48, offset),
            merge(&wide, &wide, vec![99; 48], [0, 23, 47], offset).0
        );
    }
    let late: Vec<_> = (100..124).chain(0..24).collect();
    assert_eq!(
        trap_prefix(&mut guest, "wide_source_trap", 48, u32::MAX),
        merge(&late, &late, vec![99; 48], [0, 23, 63], 0).0
    );

    let left: Vec<_> = (0..32).map(|i| i * 2).collect();
    let right: Vec<_> = (0..32)
        .map(|_| 0)
        .chain((0..32).map(|i| i * 2 + 1))
        .collect();
    assert_eq!(
        lanes(&mut guest, "separate", ()),
        merge(&right, &left, vec![99; 63], [0, 31, 63], 0).0
    );
    assert_eq!(
        trap_prefix(&mut guest, "separate_trap", 64, 0),
        merge(&right, &left, vec![99; 64], [0, 39, 63], 0).0
    );
    let ties = vec![7; 48];
    for [start, mid, end, offset, kind] in [
        [0, 23, 47, 0, 0],
        [0, 23, 47, 0, 1],
        [0, 23, 47, 0, 2],
        [2, 23, 47, 5, 0],
        [0, 23, 47, 0, 3],
        [0, 23, 47, 1, 3],
    ] {
        let input = match kind {
            1 => &late,
            2 => &ties,
            _ => &wide,
        };
        let target = if kind == 3 {
            input.clone()
        } else {
            vec![99; 64]
        };
        let (_, [i, j, k]) = merge(input, input, target, [start, mid, end], offset);
        assert_eq!(
            scalar(&mut guest, "positions", [start, mid, end, 64, offset, kind]),
            i * 65536 + j * 256 + k
        );
    }
}
