use super::helpers::*;

fn expected(
    rows: &[u32],
    [mut cursor, limit, mut last, mut count]: [u32; 4],
    stride: u32,
) -> Option<AbiValue> {
    let mut iterations = 0;
    while cursor <= limit {
        if *rows.get(cursor as usize)? == 1 {
            last = cursor;
            count = count.wrapping_add(1);
        }
        cursor = cursor.wrapping_add(stride);
        iterations += 1;
        assert!(iterations <= 100, "test fixture must terminate");
    }
    Some(words([cursor, last, count]))
}

fn check_scan(guest: &mut GuestInstance, name: &str, packet: AbiValue, expected: Option<AbiValue>) {
    if let Some(expected) = expected {
        check(guest, name, packet, expected);
    } else {
        trap(guest, name, packet);
    }
}

#[test]
fn strided_reductions_preserve_wrap_exits_and_checked_fallbacks() {
    let scan = r####"const scan = func (rows: Array U32) -> (bounds: Array U32): Array U32 => return do:
  let cursor = bounds.at 0
  let limit = bounds.at 1
  let last = bounds.at 2
  let count = bounds.at 3
  for ever:
    if @u32.lt limit cursor:
      break
    if cursor >= rows.length:
      @panic "out of bounds"
    if @u32.eq rows[cursor] 1:
      last := cursor
      count := @u32.add self 1
    cursor := @u32.add self 2
  return #[cursor, last, count]
"####;
    let wrap = scan
        .replace("const scan =", "const scan_wrap =")
        .replace("@u32.add self 2", "@u32.add self 4294967295");
    let zero = scan
        .replace("const scan =", "const scan_zero =")
        .replace("@u32.add self 2", "@u32.add self 0");
    let source = [
        scan,
        &wrap,
        &zero,
        r####"
const persisted: Array U32 = @array.generate 96 (func index => return @u32.rem index 2)
io const local = func (bounds: Array U32): Array U32 => return do:
  let rows: Array U32 = @array.generate 96 (func index => return do:
    if @u32.eq (bounds.at 4) 0:
      return 0
    if @u32.eq (bounds.at 4) 1:
      return 1
    if @u32.eq (@u32.rem index 5) 0:
      return 1
    return 0)
  let alias = rows
  return scan alias bounds
io const globals = func (bounds: Array U32): Array U32 => return scan persisted bounds
io const public = func (input: Array U32): Array U32 => return scan input input
io const wrapped = func (bounds: Array U32): Array U32 => return do:
  let rows: Array U32 = @array.fill 96 1
  return scan_wrap rows bounds
io const zeroed = func (bounds: Array U32): Array U32 => return do:
  let rows: Array U32 = @array.fill 96 1
  return scan_zero rows bounds
io const read = func (): Array U32 => return @storage.copy persisted
"####,
    ]
    .concat();
    let mut guest = session(&source, &BuildOptions::default());
    for kind in [0u32, 1, 2] {
        let rows: Vec<_> = (0..96)
            .map(|i| u32::from(kind == 1 || (kind == 2 && i % 5 == 0)))
            .collect();
        for bounds in [
            [0, 95, 7, 0],
            [3, 95, u32::MAX, u32::MAX - 1],
            [3, 17, 7, 4],
            [3, 15, 7, 4],
            [95, 95, 7, 4],
            [96, 95, 7, 4],
            [u32::MAX, 1, 7, 4],
            [0, 100, 7, 4],
            [94, u32::MAX, 7, 4],
            [u32::MAX, u32::MAX, 7, 4],
        ] {
            check_scan(
                &mut guest,
                "local",
                words(bounds.into_iter().chain([kind])),
                expected(&rows, bounds, 2),
            );
        }
    }
    let persisted: Vec<_> = (0..96).map(|i| i % 2).collect();
    for bounds in [[1, 95, 2, 1], [0, 100, 2, 1], [96, 95, 2, 1]] {
        check_scan(
            &mut guest,
            "globals",
            words(bounds),
            expected(&persisted, bounds, 2),
        );
        check(
            &mut guest,
            "read",
            AbiValue::Unit,
            words(persisted.iter().copied()),
        );
    }
    let bounds = [4, 31, 7, u32::MAX];
    let input: Vec<_> = bounds.into_iter().chain([1; 28]).collect();
    check_scan(
        &mut guest,
        "public",
        words(input.iter().copied()),
        expected(&input, bounds, 2),
    );
    for bounds in [[2, 20, 7, u32::MAX - 1], [96, 95, 7, 1]] {
        check_scan(
            &mut guest,
            "wrapped",
            words(bounds),
            expected(&[1; 96], bounds, u32::MAX),
        );
    }
    check(
        &mut guest,
        "zeroed",
        words([96, 95, 7, 1]),
        words([96, 7, 1]),
    );
    trap(&mut guest, "zeroed", words([96, 100, 7, 1]));
}
