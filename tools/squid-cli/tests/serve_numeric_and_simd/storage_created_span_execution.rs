use super::helpers::*;

fn source(created_first: bool) -> String {
    let calls = |other: &str| {
        let mut pair = [
            format!("  let (local, {other}) = wrapped local {other} 4"),
            format!("  let ({other}, local) = wrapped {other} local 4"),
        ];
        if !created_first {
            pair.reverse();
        }
        pair.join("\n")
    };
    r#"const walk: own Array U32 -> own Array U32 -> U32 -> (Array U32, Array U32) = func (left: own Array U32) -> (right: own Array U32) -> (remaining: U32): (Array U32, Array U32) => return do:
  if @u32.eq remaining 0:
    return (left, right)
  let index = @u32.sub remaining 1
  if index < left.length and index < right.length:
    left[index] := @u32.add left[index] right[index]
  let (left, right) = walk own left own right index
  if index < right.length:
    right[index] := @u32.add self 1
  return (left, right)
const wrapped = func (left: own Array U32) -> (right: own Array U32) -> (count: U32): (Array U32, Array U32) => return walk left right count
const bump = func (rows: own Array U32) -> (index: U32): Array U32 => return do:
  rows := rows.replace index (@u32.add (rows.at index) 1)
  return rows
const forwarded = func (rows: own Array U32) -> (index: U32): Array U32 => return bump rows index
const read_if = func (rows: Array U32) -> (index: U32) -> (flag: U32): U32 => return do:
  if @u32.eq flag 0:
    return 0
  return rows.at index
const global: Array U32 = #[10, 20, 30, 40]
io const mixed = func (input: own Array U32): Array U32 => return do:
  let local: Array U32 = #[1, 2, 3, 4]
@INPUT@
  return #[local.at 0, local.at 1, local.at 2, local.at 3, input.at 0, input.at 1, input.at 2, input.at 3]
io const globals = func (): Array U32 => return do:
  let local: Array U32 = #[1, 2, 3, 4]
  let g: Array U32 = @storage.copy global
@GLOBAL@
  return #[local.at 0, local.at 1, local.at 2, local.at 3, g.at 0, g.at 1, g.at 2, g.at 3]
io const skipped = func (input: own Array U32): U32 => return do:
  let empty: Array U32 = #[]
  let (empty, input) = wrapped empty input 0
  return @u32.add (read_if empty 4294967295 0) (read_if input 4294967295 0)
io const varying = func (iterations: U32): U32 => return do:
  let total = 0
  for iteration in 0 .. iterations:
    let capacity = @u32.rem iteration 5
    let rows: Array U32 = @array.fill capacity 7
    if @u32.lt 0 capacity:
      let last = @u32.sub capacity 1
      rows := forwarded rows last
      total := @u32.add self (rows.at last)
  return total
io const varying_oob = func (): Unit => return do:
  for iteration in 0 .. 3:
    let rows: Array U32 = @array.fill (@u32.sub 4 iteration) 7
    let _ = forwarded rows 3
  return ()
io const created_oob = func (index: U32): Unit => return do:
  let rows: Array U32 = @array.fill 4 7
  let _ = forwarded rows index
  return ()
io const public_oob = func (input: own Array U32): Unit => return do:
  let len = input.length
  let _ = forwarded input len
  return ()
io const prefix_trap = func (end: U32): Array U32 => return do:
  let base: Array U32 = #[10, 20, 30, 40]
  let out: Array U32 = #[]
  for index in 0 .. end:
    out := @storage.push self (@u32.add (base.at index) 1)
  return out
io const read_global = func (): Array U32 => return @storage.copy global
const copy_float = func (dst: own Array F32) -> (src: Array F32) -> (index: U32): Array F32 => return do:
  if index < dst.length and index < src.length:
    dst[index] := src[index]
  return dst
io const floats = func (input: own Array F32): Array F32 => return do:
  let rows: Array F32 = @array.fill 2 0.0
  rows := copy_float rows input 0
  rows := copy_float rows input 1
  input := copy_float input rows 0
  return rows
"#
        .replace("@INPUT@", &calls("input"))
        .replace("@GLOBAL@", &calls("g"))
}

fn mixed_expected(created_first: bool) -> AbiValue {
    let mut local = [1, 2, 3, 4];
    let mut input = [10, 20, 30, 40];
    let update = |left: &mut [u32; 4], right: &mut [u32; 4]| {
        for index in (0..4).rev() {
            left[index] += right[index];
            right[index] += 1;
        }
    };
    if created_first {
        update(&mut local, &mut input);
        update(&mut input, &mut local);
    } else {
        update(&mut input, &mut local);
        update(&mut local, &mut input);
    }
    words(local.into_iter().chain(input))
}

fn check(created_first: bool) {
    let mut guest = guest(&session(&source(created_first), &BuildOptions::default()));
    assert_eq!(
        call(&mut guest, "mixed", words([10, 20, 30, 40])),
        mixed_expected(created_first)
    );
    assert_eq!(
        call(&mut guest, "globals", Unit),
        mixed_expected(created_first)
    );
    assert_eq!(call(&mut guest, "skipped", words([])), U32(0));
    for count in [0u32, 1, 4, 6, 12, 21] {
        assert_eq!(
            call(&mut guest, "varying", U32(count)),
            U32((count - count.div_ceil(5)) * 8)
        );
    }
    for (name, input) in [
        ("varying_oob", Unit),
        ("created_oob", U32(4)),
        ("public_oob", words([1, 2, 3])),
        ("prefix_trap", U32(6)),
    ] {
        runtime_trap(&mut guest, name, input);
    }
    assert_eq!(
        call(&mut guest, "prefix_trap", U32(4)),
        words([11, 21, 31, 41])
    );
    assert_eq!(
        call(&mut guest, "read_global", Unit),
        words([10, 20, 30, 40])
    );
    let bits = [0x80000000, 0x7fc01234];
    assert_eq!(
        float_bits(call(&mut guest, "floats", floats(bits.map(f32::from_bits)))),
        bits
    );
}

#[test]
fn created_span_first() {
    check(true);
}

#[test]
fn created_span_second() {
    check(false);
}
