use super::helpers::*;

#[test]
fn capacity_reserve_and_extend() {
    let mut guest = session(
        r####"
io test_with_cap (n: U32): #[U32] =>
  let out: #[U32] = Array.with_capacity n
  for i in 0..n:
    out := self.push (i * 3 + 1)
  return out

io test_zero_cap (): #[U32] =>
  let out: #[U32] = Array.with_capacity 0
  out := self.push 10
  out := self.push 20
  return out

io test_reserve (n: U32): #[U32] =>
  let out: #[U32] = #[]
  out := self.reserve n
  for i in 0..n:
    out := self.push (i + 5)
  out := self.reserve 0
  return out

io test_extend (n: U32): #[U32] =>
  let chunk = @array.generate n (func i => i + 1)
  let out: #[U32] = Array.with_capacity (n * 3)
  out := self.extend chunk
  if n >= 1:
    out := self.extend_view (&chunk[1..n])
  out := self.extend #[]
  return out

io test_extend_bytes (reps: U32): U32 =>
  let pat: #[U8] = #[65, 66, 67, 68]
  let out: #[U8] = Array.with_capacity (reps * 4)
  for _ in 0..reps:
    out := self.extend pat
  let sum = 0
  for b in out:
    sum := self + b.to_u32
  return sum

io test_extend_nested (): #[U32] =>
  let inner1: #[U32] = #[1, 2]
  let inner2: #[U32] = #[3, 4]
  let src: #[#[U32]] = #[inner1, inner2]
  let dst: #[#[U32]] = #[]
  dst := self.extend src
  if dst.length < 2 or src.length < 1:
    return #[]
  // Mutate dst[0] to prove src[0] was deep-copied and stays independent!
  dst[0] := do:
    let row = self
    if 0 < row.length:
      row[0] := 99
    break row
  return #[src[0].at 0, dst[0].at 0, dst[1].at 1]

io test_fork_rollback (): #[U32] =>
  let out: #[U32] = Array.with_capacity 4
  out := self.push 1
  out := self.push 2
  let spec = fork out:
    let more: #[U32] = #[3, 4, 5, 6, 7, 8]
    out := out.reserve 16
    out := out.extend more
    return out.length
  out := self.push spec
  return out
"####,
        &BuildOptions::default(),
    );
    check(
        &mut guest,
        "test_with_cap",
        6u32,
        words([1, 4, 7, 10, 13, 16]),
    );
    check(&mut guest, "test_zero_cap", AbiValue::Unit, words([10, 20]));
    check(&mut guest, "test_reserve", 5u32, words([5, 6, 7, 8, 9]));
    check(
        &mut guest,
        "test_extend",
        4u32,
        words([1, 2, 3, 4, 2, 3, 4]),
    );
    check(
        &mut guest,
        "test_extend_bytes",
        10u32,
        10u32 * (65 + 66 + 67 + 68),
    );
    check(
        &mut guest,
        "test_extend_nested",
        AbiValue::Unit,
        words([1, 99, 4]),
    );
    check(
        &mut guest,
        "test_fork_rollback",
        AbiValue::Unit,
        words([1, 2, 8]),
    );
}

#[test]
fn local_fixed_arrays_and_bounds() {
    let mut guest = session(
        r####"
io test_lut (x: U32): U32 =>
  let lut = #[10, 20, 30, 40, 50, 60, 70, 80]
  return lut[x & 7] + lut[0] + @array.length lut

io test_hist (n: U32): U32 =>
  let hist = @array.fill 16 0
  for i in 0..n:
    hist[i & 15] := self + 1
  let total = 0
  for i in 0..16:
    total := self + hist[i] * (i + 1)
  return total

io test_oob (idx: U32): U32 =>
  let small = #[1, 2, 3, 4]
  if idx < small.length:
    return small[idx]
  return @panic "oob"
"####,
        &BuildOptions::default(),
    );
    for (name, input, output) in [
        ("test_lut", 3u32, 58u32),
        ("test_lut", 10, 48),
        ("test_hist", 32, 272),
        ("test_oob", 2, 3),
    ] {
        check(&mut guest, name, input, output);
    }
    trap(&mut guest, "test_oob", 4u32);
}

#[test]
fn aliased_reserve_and_extend_are_rejected() {
    let (_temp, mut compiler) = project(BuildOptions::default(), &[]);
    for source in [
        r####"
io bad (a: #[U32]): #[U32] =>
  let b = @storage.reserve a 10
  return #[a[0], b[0]]
"####,
        r####"
io bad (a: #[U32]): #[U32] =>
  let b = @storage.extend a #[1, 2]
  return #[a[0], b[0]]
"####,
    ] {
        compiler.update("main.sq", source);
        let result = compiler.build().unwrap();
        assert!(!result.ok && result.wasm.is_none() && !result.diagnostics.is_empty());
    }
    compiler.close().unwrap();
}
