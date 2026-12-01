import { strict as assert } from "node:assert";
import { instantiateGuest } from "../../host/guest.ts";
import { createZigProjectCompiler } from "../../host/zig_project_client.ts";

const executable = Deno.args[0] ??
  new URL("../../compiler-goose/build/squidc-goose", import.meta.url).pathname;
const prelude = new URL("../../std/prelude.sq", import.meta.url);
const stdRoot = new URL("../../std", import.meta.url);

async function compileAndRun(
  source: string,
  run: (
    guest: Awaited<ReturnType<typeof instantiateGuest>>,
  ) => void | Promise<void>,
): Promise<void> {
  const dir = await Deno.makeTempDir({ prefix: "squid-colpat-" });
  const entry = `${dir}/main.sq`;
  const compiler = await createZigProjectCompiler({
    executable,
    entry,
    prelude,
    stdRoot,
  });
  try {
    const built = await compiler.build({ sources: { [entry]: source } });
    assert(built.success, JSON.stringify(built));
    assert(WebAssembly.validate(built.bytes), "Invalid Wasm bytes");
    const guest = await instantiateGuest(built.bytes);
    try {
      await run(guest);
    } finally {
      guest.dispose();
    }
  } finally {
    await compiler.close();
    await Deno.remove(dir, { recursive: true });
  }
}

async function compileExpectFailure(
  source: string,
): Promise<{ code?: string; message?: string }[]> {
  const dir = await Deno.makeTempDir({ prefix: "squid-colpat-err-" });
  const entry = `${dir}/main.sq`;
  const compiler = await createZigProjectCompiler({
    executable,
    entry,
    prelude,
    stdRoot,
  });
  try {
    const built = await compiler.build({ sources: { [entry]: source } });
    assert.equal(built.success, false, `Expected compile failure:\n${source}`);
    return built.diagnostics.map((d) => ({
      code: d.code,
      message: d.message,
    }));
  } finally {
    await compiler.close();
    await Deno.remove(dir, { recursive: true });
  }
}

Deno.test("Array (#[T], &[T], *#[T]) destructuring in case, let else, and if let", async () => {
  await compileAndRun(
    `
io const pinned = 77

func classify (xs: #[U32]): U32 => case xs of
  [] => 1
  [^pinned] => 2
  [only] => 10 + only
  [a, b] => 100 + a * 3 + b
  [first, ...mid, last] if first == last => 1000 + first + mid.length
  [first, ...rest] => 2000 + first + (if rest.length > 0 then rest[0] else 0) + rest.length

func sum_view (v: &[U32]): U32 => case v of
  [] => 0
  [head, ...tail] => head + sum_view tail

func nested_and_suffix (xs: #[Maybe U32]): U32 => case xs of
  [$Some a, $Nothing, ..., $Some z] => a * 10 + z
  [..., $Some last] => last
  _ => 0

func frozen_match (xs: *#[U32]): U32 => case xs of
  [a, ...rest, z] => a + z + sum_view rest
  _ => 0

func let_else_and_if_let (xs: #[U32]): U32 =>
  let [first, ...rest] = xs else:
    return 0
  let bonus = do:
    if let [second, ..._] = rest:
      break second * 10
    break 0
  return first + bonus

func mutate_after_scalar_case (xs: own #[U32]): U32 =>
  let head = case xs of
    [a, b] => a + b
    _ => 0
  xs := self.push head
  return xs.length * 100 + xs.at (xs.length - 1)

const STAGED_RESULT: U32 = #run do:
  let p0: #[2; U32] = #[10, 3]
  let p1: #[2; U32] = #[20, 7]
  let sums = spark #[a + b | [a, b] <- #[p0, p1]]
  if sums.length < 2:
    break 0
  break sums[0] * 100 + sums[1]

io run_classify (xs: #[U32]): U32 => classify xs
io run_sum_view (xs: #[U32]): U32 => sum_view (&xs[0..xs.length])
io run_nested (mode: U32): U32 =>
  if mode == 0:
    return nested_and_suffix #[$Some 4, $Nothing, $Some 99, $Some 8]
  if mode == 1:
    return nested_and_suffix #[$Nothing, $Some 5]
  return nested_and_suffix #[$Nothing]
io run_frozen (xs: #[U32]): U32 =>
  let f: *#[U32] = freeze xs.copy
  return frozen_match f
io run_let_else (xs: #[U32]): U32 => let_else_and_if_let xs
io run_mutate (xs: #[U32]): U32 => mutate_after_scalar_case xs.copy
io run_staged (): U32 => STAGED_RESULT
`,
    (guest) => {
      assert.equal(guest.call("run_classify", new Uint32Array([])), 1);
      assert.equal(guest.call("run_classify", new Uint32Array([77])), 2);
      assert.equal(guest.call("run_classify", new Uint32Array([5])), 15);
      assert.equal(guest.call("run_classify", new Uint32Array([4, 9])), 121);
      // Guard matches: first == last == 6, mid.length == 2
      assert.equal(
        guest.call("run_classify", new Uint32Array([6, 1, 2, 6])),
        1008,
      );
      // Rest view: first=6, rest=#[1, 2, 7] => 2000 + 6 + 1 + 3 = 2010
      assert.equal(
        guest.call("run_classify", new Uint32Array([6, 1, 2, 7])),
        2010,
      );

      assert.equal(guest.call("run_sum_view", new Uint32Array([])), 0);
      assert.equal(
        guest.call("run_sum_view", new Uint32Array([10, 20, 30, 40])),
        100,
      );

      assert.equal(guest.call("run_nested", 0), 48);
      assert.equal(guest.call("run_nested", 1), 5);
      assert.equal(guest.call("run_nested", 2), 0);

      assert.equal(
        guest.call("run_frozen", new Uint32Array([1, 2, 3, 4, 5])),
        15,
      );
      assert.equal(guest.call("run_let_else", new Uint32Array([])), 0);
      assert.equal(guest.call("run_let_else", new Uint32Array([7])), 7);
      assert.equal(guest.call("run_let_else", new Uint32Array([7, 3, 9])), 37);

      // Scalar destructuring preserves uniqueness of xs
      assert.equal(guest.call("run_mutate", new Uint32Array([10, 25])), 335);
      // #run compile-time staging with [a, b] spark pattern: (10+3)*100 + (20+7) = 1327
      assert.equal(guest.call("run_staged", null), 1327);
    },
  );
});

Deno.test("Fixed-length #[N; T] irrefutable let, for-loop, and wildcard-free exhaustiveness", async () => {
  await compileAndRun(
    `
func dot3 (a: #[3; U32]) -> (b: #[3; U32]): U32 =>
  let [ax, ay, az] = a
  let [bx, by, bz] = b
  return ax * bx + ay * by + az * bz

func head_and_tail_len (v: #[4; U32]): U32 =>
  let [first, ...rest] = v
  if rest.length < 3:
    return 0
  return first * 10 + rest.length + rest[0] + rest[2]

func bool_pair (p: #[2; Bool]): U32 => case p of
  [true, true] => 3
  [true, false] => 2
  [false, true] => 1
  [false, false] => 0

func sum_pairs (rows: #[#[2; U32]]): U32 =>
  let acc: U32 = 0
  for [x, y] in rows:
    acc := self + x * y
  return acc

func nested_and_multi (rows: #[#[2; U32]]) -> (opt: Maybe #[U32]): U32 => case rows, opt of
  [[a, b], ..., [c, d]], $Some [head, ...rest] => a + b * 10 + c * 100 + d * 1000 + head + rest.length
  [[a, b]], $Some [] => a + b
  _, _ => 0

io run_dot3 (): U32 => dot3 #[1, 2, 3] #[4, 5, 6]
io run_head_tail (): U32 => head_and_tail_len #[7, 10, 20, 30]
io run_bool_pair (bits: U32): U32 => bool_pair #[(bits & 2) != 0, (bits & 1) != 0]
io run_sum_pairs (): U32 =>
  let p0: #[2; U32] = #[2, 3]
  let p1: #[2; U32] = #[4, 5]
  let p2: #[2; U32] = #[6, 7]
  return sum_pairs #[p0, p1, p2]
io run_nested_multi (mode: U32): U32 =>
  let p0: #[2; U32] = #[1, 2]
  let p1: #[2; U32] = #[3, 4]
  let p2: #[2; U32] = #[5, 6]
  if mode == 0:
    return nested_and_multi #[p0, p1, p2] ($Some #[7, 8, 9])
  if mode == 1:
    return nested_and_multi #[p0] ($Some #[])
  return nested_and_multi #[] $Nothing
`,
    (guest) => {
      assert.equal(guest.call("run_dot3", null), 32);
      assert.equal(guest.call("run_head_tail", null), 113);
      assert.equal(guest.call("run_bool_pair", 3), 3);
      assert.equal(guest.call("run_bool_pair", 2), 2);
      assert.equal(guest.call("run_bool_pair", 1), 1);
      assert.equal(guest.call("run_bool_pair", 0), 0);
      assert.equal(guest.call("run_sum_pairs", null), 68);
      // mode 0: 1 + 20 + 500 + 6000 + 7 + 2 = 6530
      assert.equal(guest.call("run_nested_multi", 0), 6530);
      assert.equal(guest.call("run_nested_multi", 1), 3);
      assert.equal(guest.call("run_nested_multi", 2), 0);
    },
  );
});

Deno.test("Packed (%[T], *%[T]) destructuring across Flat, SoA, and Split-Sum layouts (including fork)", async () => {
  await compileAndRun(
    `
type Pt is data = $Pt { x: U32, y: U32 }
type Event is data = $Idle | $Hit U32 | $Move { dx: U32, dy: U32 }

func packed_flat (p: %[U32]): U32 => case p of
  [] => 0
  [only] => only
  [a, b] => a * 10 + b
  [a, _, ..., y, z] => a + y * 10 + z * 100
  [a, ..._, z] => a + z

func packed_soa (p: %[Pt]): U32 => case p of
  [] => 0
  [$Pt { x, y }] => x + y
  [$Pt { x: x0 }, ..., $Pt { y: y1 }] => x0 * 100 + y1

func packed_split_sum (p: %[Event]): U32 => case p of
  [] => 0
  [$Idle] => 1
  [$Hit a, ..., $Hit b, $Move { dx, dy }] => a + b * 10 + dx * 100 + dy * 1000
  [_, $Hit second, ..._, $Idle] => 50000 + second
  [$Move { dx, dy }, ...] => 90000 + dx + dy
  _ => 999

io run_flat (mode: U32): U32 =>
  if mode == 0:
    return packed_flat %[]
  if mode == 1:
    return packed_flat %[9]
  if mode == 2:
    return packed_flat %[3, 4]
  if mode == 3:
    return packed_flat %[1, 2, 5]
  return packed_flat %[2, 99, 88, 3, 4]

io run_soa (mode: U32): U32 =>
  if mode == 0:
    return packed_soa %[$Pt { x: 4, y: 7 }]
  let pts: %[Pt] = %[$Pt { x: 3, y: 1 }, $Pt { x: 9, y: 9 }, $Pt { x: 2, y: 8 }]
  let frozen_pts: *%[Pt] = freeze pts
  return case frozen_pts of
    [$Pt { x: x0 }, ..., $Pt { y: y1 }] => x0 * 100 + y1
    _ => 0

io run_split (mode: U32): U32 =>
  if mode == 0:
    return packed_split_sum %[]
  if mode == 1:
    return packed_split_sum %[$Idle]
  if mode == 2:
    return packed_split_sum %[$Hit 7, $Idle, $Move { dx: 1, dy: 2 }, $Hit 5, $Move { dx: 3, dy: 4 }]
  if mode == 3:
    return packed_split_sum %[$Idle, $Hit 42, $Move { dx: 1, dy: 1 }, $Idle]
  return packed_split_sum %[$Move { dx: 11, dy: 22 }, $Idle]

io run_split_fork (): U32 =>
  let evs: %[Event] = %[$Hit 3, $Idle, $Hit 6]
  let inside = fork evs:
    evs := self.push ($Move { dx: 2, dy: 4 })
    return packed_split_sum evs
  // After fork rollback, evs must be back to length 3 ending in $Hit 6
  let after = case evs of
    [$Hit a, $Idle, $Hit b] => a * 10 + b
    _ => 0
  return inside * 100 + after
`,
    (guest) => {
      assert.equal(guest.call("run_flat", 0), 0);
      assert.equal(guest.call("run_flat", 1), 9);
      assert.equal(guest.call("run_flat", 2), 34);
      assert.equal(guest.call("run_flat", 3), 6);
      assert.equal(guest.call("run_flat", 4), 432);

      assert.equal(guest.call("run_soa", 0), 11);
      assert.equal(guest.call("run_soa", 1), 308);

      assert.equal(guest.call("run_split", 0), 0);
      assert.equal(guest.call("run_split", 1), 1);
      assert.equal(guest.call("run_split", 2), 4357);
      assert.equal(guest.call("run_split", 3), 50042);
      assert.equal(guest.call("run_split", 4), 90033);

      // inside = 3 + 6*10 + 2*100 + 4*1000 = 4263; after = 36 => 426336
      assert.equal(guest.call("run_split_fork", null), 426336);
    },
  );
});

Deno.test("Seq (~[T], *~[T]) destructuring with CoW ...rest slices, mutations, specialized leaves, and fork", async () => {
  await compileAndRun(
    `
type Event is data = $Idle | $Hit U32

func sum_seq (sq: ~[U32]): U32 => case sq of
  [] => 0
  [head, ...tail] => head + sum_seq tail

func rotate_left (sq: ~[U32]): ~[U32] => case sq of
  [] => ~[]
  [head, ...tail] => tail.push head

func ends_and_mid (sq: ~[U32]): U32 => case sq of
  [] => 0
  [only] => only
  [first, ...mid, last] => first + last + mid.length + (if mid.length > 0 then mid[0] else 0)

func frozen_seq_rest (sq: *~[U32]): U32 => case sq of
  [a, ...rest] =>
    let owned: ~[U32] = rest.push (a * 10)
    let last = owned.length - 1
    if last >= owned.length:
      return 0
    return owned[last] + owned.length
  [] => 0

io run_sum (): U32 => sum_seq ~[10, 20, 30, 40]
io run_rotate (): U32 =>
  let r = rotate_left ~[1, 2, 3, 4]
  return case r of
    [a, b, c, d] => a * 1000 + b * 100 + c * 10 + d
    _ => 0
io run_leaves (mode: U32): U32 =>
  if mode == 0:
    // LEAF_RAMP
    let r = Seq.ramp 10 2 50
    return ends_and_mid r
  if mode == 1:
    // LEAF_REPEAT
    let rep = Seq.repeat 100 7
    return ends_and_mid rep
  if mode == 2:
    // Reversed sequence
    let rev = (~[1, 2, 3, 4, 5]).reverse
    return ends_and_mid rev
  if mode == 3:
    // LEAF_SPAN from frozen array
    let f: *#[U32] = freeze #[5, 15, 25, 35]
    let sp = Seq.from_frozen_array f
    return ends_and_mid sp
  // Multi-leaf large sequence (> 256 elements)
  let big: ~[U32] = ~[]
  for i in 0 .. 300:
    big := self.push (i + 1)
  return ends_and_mid big

io run_frozen_seq (): U32 =>
  let f: *~[U32] = freeze ~[5, 6, 7]
  return frozen_seq_rest f

io run_seq_sum_leaf (): U32 =>
  let s: ~[Event] = ~[$Hit 4, $Idle, $Hit 9]
  return case s of
    [$Hit a, ...rest] => case rest of
      [$Idle, $Hit b] => a * 10 + b
      _ => 0
    _ => 0

io run_seq_fork (): U32 =>
  let s: ~[U32] = ~[10, 20, 30]
  let extracted: ~[U32] = fork s:
    s := self.push 40
    let [_, ...tail] = s else:
      return ~[]
    return tail
  // Outer s must be untouched (len 3), extracted is CoW ~[20, 30, 40]
  if extracted.length < 3:
    return 0
  return s.length * 1000 + extracted.length * 100 + extracted[2]
`,
    (guest) => {
      assert.equal(guest.call("run_sum", null), 100);
      assert.equal(guest.call("run_rotate", null), 2341);
      // ramp(10, 2, 50): first=10, last=108, mid.length=48, mid[0]=12 => 178
      assert.equal(guest.call("run_leaves", 0), 178);
      // repeat(100, 7): first=7, last=7, mid.length=98, mid[0]=7 => 119
      assert.equal(guest.call("run_leaves", 1), 119);
      // rev([1..5]): first=5, last=1, mid.length=3, mid[0]=4 => 13
      assert.equal(guest.call("run_leaves", 2), 13);
      // span([5,15,25,35]): first=5, last=35, mid.length=2, mid[0]=15 => 57
      assert.equal(guest.call("run_leaves", 3), 57);
      // big(1..300): first=1, last=300, mid.length=298, mid[0]=2 => 601
      assert.equal(guest.call("run_leaves", 4), 601);

      // frozen_seq: a=5, rest=~[6,7], owned=~[6,7,50] => 50 + 3 = 53
      assert.equal(guest.call("run_frozen_seq", null), 53);
      assert.equal(guest.call("run_seq_sum_leaf", null), 49);
      assert.equal(guest.call("run_seq_fork", null), 3340);
    },
  );
});

Deno.test("Exhaustiveness edge cases: exact + prefix/suffix partitioning", async () => {
  await compileAndRun(
    `
func classify_bools (xs: #[Bool]): U32 => case xs of
  [] => 0
  [true] => 1
  [false, ...] => 2
  [true, ..., false] => 3
  [true, ..., true] => 4

io run (xs: #[U32]): U32 =>
  let bs: #[Bool] = #[x != 0 | x <- xs]
  return classify_bools bs
`,
    (guest) => {
      assert.equal(guest.call("run", new Uint32Array([])), 0);
      assert.equal(guest.call("run", new Uint32Array([1])), 1);
      assert.equal(guest.call("run", new Uint32Array([0])), 2);
      assert.equal(guest.call("run", new Uint32Array([0, 1])), 2);
      assert.equal(guest.call("run", new Uint32Array([1, 0])), 3);
      assert.equal(guest.call("run", new Uint32Array([1, 0, 1])), 4);
    },
  );
});

Deno.test("Static diagnostics: packed ...rest, exhaustiveness, fixed length, refutable let, ownership, duplicates", async () => {
  // 1. Named ...rest on %[T] is rejected
  const packedRest = await compileExpectFailure(`
func bad (p: %[U32]): U32 => case p of
  [a, ...rest] => a
  [] => 0
io main (): U32 => bad %[1, 2]
`);
  assert(
    packedRest.some((d) =>
      d.code === "unsupported" && (d.message ?? "").includes("%[T]")
    ),
    JSON.stringify(packedRest),
  );

  // 2. Non-exhaustive dynamic array match
  const nonExh = await compileExpectFailure(`
func bad (xs: #[U32]): U32 => case xs of
  [] => 0
  [a] => a
io main (): U32 => bad #[1]
`);
  assert(
    nonExh.some((d) => d.code === "non_exhaustive_match"),
    JSON.stringify(nonExh),
  );

  // 3. Non-exhaustive prefix/suffix overlap missing length 1 `[true]`
  const nonExhLen1 = await compileExpectFailure(`
func bad (xs: #[Bool]): U32 => case xs of
  [] => 0
  [false, ...] => 2
  [true, ..., false] => 3
  [true, ..., true] => 4
io main (): U32 => bad #[true]
`);
  assert(
    nonExhLen1.some((d) => d.code === "non_exhaustive_match"),
    JSON.stringify(nonExhLen1),
  );

  // 4. Fixed-length #[3; U32] exact mismatch
  const fixedExact = await compileExpectFailure(`
func bad (xs: #[3; U32]): U32 =>
  let [a, b] = xs
  return a + b
io main (): U32 => bad #[1, 2, 3]
`);
  assert(
    fixedExact.some((d) => d.code === "pattern_arity"),
    JSON.stringify(fixedExact),
  );

  // 5. Fixed-length #[3; U32] overlong rest pattern
  const fixedRest = await compileExpectFailure(`
func bad (xs: #[3; U32]): U32 => case xs of
  [a, b, c, d, ...] => a
  _ => 0
io main (): U32 => bad #[1, 2, 3]
`);
  assert(
    fixedRest.some((d) => d.code === "pattern_arity"),
    JSON.stringify(fixedRest),
  );

  // 6. Refutable dynamic `let [a, b] = xs` without `else:`
  const refutableLet = await compileExpectFailure(`
func bad (xs: #[U32]): U32 =>
  let [a, b] = xs
  return a + b
io main (): U32 => bad #[1, 2]
`);
  assert(
    refutableLet.some((d) =>
      d.code === "non_exhaustive_match" || d.code === "refutable_pattern"
    ),
    JSON.stringify(refutableLet),
  );

  // 7. Mutating array while &[T] rest view aliases it is rejected
  const aliasedPush = await compileExpectFailure(`
func bad (xs: own #[U32]): U32 =>
  case xs of
    [a, ...rest] =>
      xs := self.push a
      return rest.length + xs.length
    [] =>
      return 0
io main (): U32 => bad #[1, 2, 3]
`);
  assert(
    aliasedPush.some((d) => d.code === "own_argument"),
    JSON.stringify(aliasedPush),
  );

  // 7a. Element update while &[T] rest view aliases array is rejected
  const aliasedIndex = await compileExpectFailure(`
func bad (xs: own #[U32]): U32 =>
  case xs of
    [a, ...rest] =>
      xs[0] := a + 1
      return rest.length + xs[0]
    [] =>
      return 0
io main (): U32 => bad #[1, 2, 3]
`);
  assert(
    aliasedIndex.some((d) => d.code === "aliased_update"),
    JSON.stringify(aliasedIndex),
  );

  // 7b. Returning borrowed &[T] rest view of forked storage out of `fork` is rejected
  const escapingForkRest = await compileExpectFailure(`
func bad (xs: own #[U32]): U32 =>
  let v: &[U32] = fork xs:
    xs := self.push 99
    return case xs of
      [_, ...rest] => rest
      [] => &xs[0..0]
  return v.length
io main (): U32 => bad #[1, 2, 3]
`);
  assert(
    escapingForkRest.some((d) => d.code === "result_not_owned"),
    JSON.stringify(escapingForkRest),
  );

  // 8. Duplicate binding in array pattern `[a, ...a]`
  const dupBind = await compileExpectFailure(`
func bad (xs: #[U32]): U32 => case xs of
  [a, ...a] => 1
  _ => 0
io main (): U32 => bad #[1, 2]
`);
  assert(
    dupBind.some((d) =>
      d.code === "duplicate_pattern_binding" || d.code === "duplicate_name"
    ),
    JSON.stringify(dupBind),
  );

  // 9. Multiple `...` in one array pattern
  const multiRest = await compileExpectFailure(`
func bad (xs: #[U32]): U32 => case xs of
  [...a, ...b] => 1
  _ => 0
io main (): U32 => bad #[1, 2]
`);
  assert(
    multiRest.some((d) =>
      d.code === "GPU_FRONTEND_SYNTAX_ERROR" || d.code === "syntax"
    ),
    JSON.stringify(multiRest),
  );

  // 10. Non-collection scrutinee
  const nonCol = await compileExpectFailure(`
func bad (x: U32): U32 => case x of
  [a] => a
  _ => 0
io main (): U32 => bad 5
`);
  assert(
    nonCol.some((d) => d.code === "type_mismatch"),
    JSON.stringify(nonCol),
  );

  // 11. Unconstrained polymorphic scrutinee requires a known collection type
  const polyScrutinee = await compileExpectFailure(`
func bad x => case x of
  [a] => a
  _ => 0
io main (): U32 => bad #[1]
`);
  assert(
    polyScrutinee.some((d) => d.code === "type_mismatch"),
    JSON.stringify(polyScrutinee),
  );
});

Deno.test("Array length binders preserve the guarantee across calls", async () => {
  await compileAndRun(
    `
import { sort } from "std/sort"

func ordered (xs: own #[n; U32]): #[n; U32] => sort xs
func lengths (xs: #[?n; U32]) -> (ys: #[?n; U32]): U32 => xs.length + ys.length

io answer (): U32 =>
  let xs: #[3; U32] = #[6, 2, 4]
  let [low, high, ...] = ordered xs
  let ys: #[U32] = sort #[3, 5]
  ys := @storage.push self 7
  return low * high + lengths ys #[1]
`,
    (guest) => assert.equal(guest.call("answer", null), 12),
  );
});

Deno.test("Array length binders reject resizing and incompatible shapes", async () => {
  const cases = [
    `func grow (xs: own #[?n; U32]): #[?n; U32] => @storage.push xs 1
io answer (): U32 => (grow #[1]).length
`,
    `func grow (xs: own #[U32]): #[U32] => @storage.push xs 1
func bad (xs: own #[?n; U32]): #[?n; U32] => grow xs
io answer (): U32 => (bad #[1]).length
`,
    `func lengths (xs: #[?n; U32]) -> (ys: #[?n; U32]): U32 => xs.length + ys.length
io answer (): U32 =>
  let xs: #[2; U32] = #[1, 2]
  let ys: #[1; U32] = #[3]
  return lengths xs ys
`,
  ];
  for (const source of cases) {
    const diagnostics = await compileExpectFailure(source);
    assert(diagnostics.some((diagnostic) => diagnostic.code === "type_mismatch"));
  }
});

Deno.test("Generated fixed arrays preserve their length through sorting", async () => {
  await compileAndRun(
    `
import * as array from "std/array"
import { sort } from "std/sort"

io answer (count: U32): U32 =>
  let values: #[3; U32] = array.generate 3 (func i => 3 - i)
  let [a, b, c] = sort values
  let dynamic: #[U32] = array.generate count (func i => i)
  return 100 * a + 10 * b + c + dynamic.length
`,
    (guest) => assert.equal(guest.call("answer", 4), 127),
  );
});

Deno.test("Fixed array generation checks the literal count", async () => {
  const cases = [
    `io answer (): U32 =>
  let xs: #[3; U32] = array.generate 2 (func i => i)
  return xs.length`,
    `io answer (count: U32): U32 =>
  let xs: #[3; U32] = array.generate count (func i => i)
  return xs.length`,
  ];
  for (const body of cases) {
    const diagnostics = await compileExpectFailure(
      'import * as array from "std/array"\n' + body + "\n",
    );
    assert(diagnostics.some((diagnostic) => diagnostic.code === "type_mismatch"));
  }
});
