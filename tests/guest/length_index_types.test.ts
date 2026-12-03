import { strict as assert } from "node:assert";
import { instantiateGuest, readTrapMetadata } from "../../host/guest.ts";
import {
  compileAndRun,
  compileExpectedFailure,
} from "./compile_helpers.ts";

const compiler = Deno.args[0] ??
  new URL("../../compiler-goose/build/squidc-goose", import.meta.url).pathname;
const stdRoot = new URL("../../std", import.meta.url).pathname;
const prelude = new URL("../../std/prelude.sq", import.meta.url).pathname;

async function compileStrictWasm(source: string): Promise<Uint8Array<ArrayBuffer>> {
  const parent = new URL("../../build", import.meta.url).pathname;
  await Deno.mkdir(parent, { recursive: true });
  const dir = await Deno.makeTempDir({ dir: parent, prefix: "squid-lenidx-" });
  try {
    const input = `${dir}/program.sq`;
    const output = `${dir}/program.wasm`;
    await Deno.writeTextFile(input, source);
    const result = await new Deno.Command(compiler, {
      args: [
        "build-project",
        input,
        output,
        "--std-root",
        stdRoot,
        "--prelude",
        prelude,
        "--require-index-proofs",
        "--test",
      ],
      stdout: "piped",
      stderr: "piped",
    }).output();
    const text = new TextDecoder().decode(result.stdout);
    if (!result.success) {
      throw new Error(`${text}\n${new TextDecoder().decode(result.stderr)}`);
    }
    return await Deno.readFile(output);
  } finally {
    await Deno.remove(dir, { recursive: true });
  }
}

Deno.test("symbolic #[n; T] on data types and lockstep n -> n + 1 / n + 1 -> n / m + n", async () => {
  const source = `
type Vec2 is data = $Vec2 { x: F32, y: F32 }
type Robots n is data = $Robots { pos: #[n; Vec2], vel: #[n; Vec2] }

func spawn (r: own Robots n) -> (p: Vec2) -> (v: Vec2): Robots (n + 1) =>
  let $Robots { pos, vel } = r
  return $Robots { pos: pos.append p, vel: vel.append v }

func despawn (r: own Robots (n + 1)): (Robots n, Vec2) =>
  let $Robots { pos, vel } = r
  let (pos2, last_p) = pos.pop_last
  let (vel2, _) = vel.pop_last
  return ($Robots { pos: pos2, vel: vel2 }, last_p)

func merge_robots (a: Robots m) -> (b: Robots n): Robots (m + n) =>
  $Robots { pos: a.pos.concat b.pos, vel: a.vel.concat b.vel }

func total_x (r: Robots n): F32 =>
  let acc = 0.0
  for i in 0..r.pos.length:
    acc := self + r.pos[i].x + r.vel[i].x
  return acc

io run_lockstep (_: Unit): F32 =>
  let r2: Robots 2 = $Robots {
    pos: #[$Vec2 { x: 1.0, y: 0.0 }, $Vec2 { x: 2.0, y: 0.0 }],
    vel: #[$Vec2 { x: 10.0, y: 0.0 }, $Vec2 { x: 20.0, y: 0.0 }],
  }
  let r3: Robots 3 = spawn r2 ($Vec2 { x: 3.0, y: 0.0 }) ($Vec2 { x: 30.0, y: 0.0 })
  let extra: Robots 1 = $Robots {
    pos: #[$Vec2 { x: 4.0, y: 0.0 }],
    vel: #[$Vec2 { x: 40.0, y: 0.0 }],
  }
  let r4: Robots 4 = merge_robots r3 extra
  let (r3_back, dropped) = despawn r4
  return total_x r3_back + dropped.x
`;

  await compileAndRun(source, (guest) => {
    // r3_back has pos.x = 1+2+3 = 6, vel.x = 10+20+30 = 60, dropped.x = 4 -> 70.0
    assert.equal(guest.call("run_lockstep", null), 70);
  });

  // Missing lockstep append on vel fails at compile time
  await compileExpectedFailure(
    `
type Robots n is data = $Robots { pos: #[n; U32], vel: #[n; U32] }
func bad_spawn (r: own Robots n) -> (p: U32): Robots (n + 1) =>
  let $Robots { pos, vel } = r
  return $Robots { pos: pos.append p, vel }
io main (_: Unit): U32 => 0
`,
    "type_mismatch",
  );

  // Popping an empty fixed array #[0; U32] fails at compile time
  await compileExpectedFailure(
    `
io main (_: Unit): U32 =>
  let empty: #[0; U32] = #[]
  let (_, x) = empty.pop_last
  return x
`,
    "type_mismatch",
  );

  // Reusing moved sized array after @storage.push_sized fails uniqueness
  await compileExpectedFailure(
    `
io main (_: Unit): U32 =>
  let xs: #[2; U32] = #[10, 20]
  let ys: #[3; U32] = @storage.push_sized xs 30
  return xs[0] + ys[2]
`,
    "aliased_update",
  );
});

Deno.test("cross-function and record-field 0..<n / Index n eliminate bounds traps", async () => {
  const source = `
import * as index from "std/index"

type Edge n is data = $Edge { from: 0..<n, to: 0..<n }
type Graph n is data = $Graph { weights: #[n; U32], edges: #[Edge n] }

func edge_weight (g: Graph n) -> (e: Edge n): U32 =>
  return g.weights[e.from] + g.weights[e.to]

func sum_graph (g: Graph n): U32 =>
  let total = 0
  for e in g.edges:
    total := self + edge_weight g e
  return total

func read_concrete (xs: #[3; U32]) -> (i: Index 3): U32 =>
  return xs[i]

io fixed_graph (_: Unit): U32 =>
  let weights: #[4; U32] = #[10, 20, 30, 40]
  let $Some i0 = index.checked weights 0 else:
    return 0
  let $Some i2 = index.checked weights 2 else:
    return 0
  let $Some i3 = index.checked weights 3 else:
    return 0
  let g: Graph 4 = $Graph {
    weights,
    edges: #[$Edge { from: i0, to: i2 }, $Edge { from: i2, to: i3 }],
  }
  return sum_graph g

io dynamic_graph (ws: #[U32]): U32 =>
  return @storage.with_indices ws (func sized => return do:
    let $Some i0 = index.checked sized 0 else:
      break 0
    let $Some last = index.checked sized (sized.length - 1) else:
      break 0
    let g = $Graph { weights: sized, edges: #[$Edge { from: i0, to: last }] }
    break sum_graph g
  )

io concrete_index (_: Unit): U32 =>
  let xs: #[3; U32] = #[11, 22, 33]
  let $Some idx = index.checked xs 1 else:
    return 0
  return read_concrete xs idx
`;

  const wasm = await compileStrictWasm(source);
  const traps = readTrapMetadata(new WebAssembly.Module(wasm)) ?? [];
  const indexedTraps = traps.filter((trap) =>
    trap.kind === "bounds" &&
    /g\.weights\[e\.(from|to)\]|xs\[i\]/.test(
      source.slice(trap.start, trap.end),
    )
  );
  assert.deepEqual(indexedTraps, []);

  const guest = await instantiateGuest(wasm);
  try {
    // (10 + 30) + (30 + 40) = 110
    assert.equal(guest.call("fixed_graph", null), 110);
    assert.equal(guest.call("dynamic_graph", new Uint32Array([5, 9, 17])), 22);
    assert.equal(guest.call("dynamic_graph", new Uint32Array([])), 0);
    assert.equal(guest.call("concrete_index", null), 22);
  } finally {
    guest.dispose();
  }

  // Indexing #[4; U32] with mismatched Index 3 or out-of-range 0..<5 fails at compile time
  await compileExpectedFailure(
    `
func bad (xs: #[4; U32]) -> (i: Index 3): U32 => xs[i]
io main (_: Unit): U32 => 0
`,
    "type_mismatch",
  );
  await compileExpectedFailure(
    `
func bad (xs: #[4; U32]) -> (i: 0..<5): U32 => xs[i]
io main (_: Unit): U32 => 0
`,
    "index_proof_required",
  );
});

Deno.test("non-empty arrays #[1..; T], total .first/.last, irrefutable destructuring, and flow narrowing", async () => {
  const source = `
func ends_sum (xs: #[1..; U32]): U32 =>
  return xs.first + xs.last

func at_least_three (xs: #[3..; U32]): U32 =>
  return xs.first + xs[1] + xs[2] + xs.last

func head_plus_tail_len (xs: #[1..; U32]): U32 =>
  let [head, ...tail] = xs
  return head + tail.length

func case_exhaustive (xs: #[1..; U32]): U32 =>
  case xs of
    [h, ...rest] => h * 10 + rest.length

func push_keeps_non_empty (xs: own #[1..; U32]) -> (v: U32): U32 =>
  let ys: #[1..; U32] = xs.push v
  return ys.first + ys.last

func sum_dynamic (xs: #[U32]): U32 =>
  let acc = 0
  for x in xs:
    acc := self + x
  return acc

io run_non_empty (_: Unit): U32 =>
  let a: #[1..; U32] = #[10, 20, 30]
  let b: #[3..; U32] = #[5, 6, 7, 8]
  let fixed: #[3; U32] = #[100, 200, 300]
  // Widen #[3; U32] -> #[1..; U32] and #[1..; U32] -> #[U32]
  let s1 = ends_sum a + ends_sum fixed + at_least_three b
  let s2 = head_plus_tail_len a + case_exhaustive a + sum_dynamic a
  let s3 = push_keeps_non_empty (#[7, 8]) 9
  return s1 + s2 + s3

io guarded_first (xs: #[U32]): U32 =>
  if xs.length == 0:
    return 0
  return xs.first + xs.last

io guarded_is_empty (xs: #[U32]): U32 =>
  if not xs.is_empty:
    return ends_sum xs
  return 0

io via_non_empty (xs: #[U32]): U32 =>
  case xs.non_empty of
    $Some ne => ne.first + ne.last
    $Nothing => 0
`;

  const wasm = await compileStrictWasm(source);
  const traps = readTrapMetadata(new WebAssembly.Module(wasm)) ?? [];
  const nonEmptyTraps = traps.filter((trap) =>
    trap.kind === "bounds" &&
    /xs\[(1|2)\]|values\[0\]|values\[values\.length - 1\]/.test(
      source.slice(trap.start, trap.end),
    )
  );
  assert.deepEqual(nonEmptyTraps, []);

  const guest = await instantiateGuest(wasm);
  try {
    // ends_sum a = 40, ends_sum fixed = 400, at_least_three b = 5+6+7+8 = 26 -> s1 = 466
    // head_plus_tail_len a = 12, case_exhaustive a = 102, sum_dynamic a = 60 -> s2 = 174
    // push_keeps_non_empty = 7 + 9 = 16 -> s3 = 16
    // total = 466 + 174 + 16 = 656
    assert.equal(guest.call("run_non_empty", null), 656);
    assert.equal(guest.call("guarded_first", new Uint32Array([4, 9, 15])), 19);
    assert.equal(guest.call("guarded_first", new Uint32Array([])), 0);
    assert.equal(guest.call("guarded_is_empty", new Uint32Array([7])), 14);
    assert.equal(guest.call("guarded_is_empty", new Uint32Array([])), 0);
    assert.equal(guest.call("via_non_empty", new Uint32Array([3, 5, 11])), 14);
    assert.equal(guest.call("via_non_empty", new Uint32Array([])), 0);
  } finally {
    guest.dispose();
  }

  // Empty literal rejected for #[1..; U32]
  await compileExpectedFailure(
    `
io main (_: Unit): U32 =>
  let xs: #[1..; U32] = #[]
  return xs.first
`,
    "type_mismatch",
  );

  // Too-short literal rejected for #[3..; U32]
  await compileExpectedFailure(
    `
io main (_: Unit): U32 =>
  let xs: #[3..; U32] = #[1, 2]
  return xs.first
`,
    "type_mismatch",
  );

  // Truncate rejected on #[1..; U32]
  await compileExpectedFailure(
    `
io main (_: Unit): U32 =>
  let xs: #[1..; U32] = #[1, 2]
  let _ = @storage.truncate xs 0
  return xs.first
`,
    "type_mismatch",
  );
});

Deno.test("open-ended non-zero numeric domains 1.., 1u8.., 1u16.., 1i32.., 1u64.. with niches and zero-trap division", async () => {
  const source = `
type NonZeroU32 = 1..
type NonZeroU64 = 1u64..
type PosI32 = 1i32..
type NonZeroU8 = 1u8..
type NonZeroU16 = 1u16..

func div_loop_u32 (xs: #[U32]) -> (d: NonZeroU32): U32 =>
  let acc = 0
  for x in xs:
    acc := self + (x / d) + (x % d)
  return acc

func div_loop_u64 (xs: #[U64]) -> (d: NonZeroU64): U64 =>
  let acc: U64 = 0
  for x in xs:
    acc := self + (x / d) + (x % d)
  return acc

func div_pos_i32 (a: I32) -> (d: PosI32): I32 =>
  return a / d

io test_nonzero_div (_: Unit): U32 =>
  let d: NonZeroU32 = 7
  let d64: NonZeroU64 = 13u64
  let di: PosI32 = 5i32
  let r1 = div_loop_u32 #[10, 20, 30, 40] d
  let r2 = div_loop_u64 #[100u64, 200u64, 300u64] d64
  let r3 = div_pos_i32 (-25i32) di
  // r1: (1+3)+(2+6)+(4+2)+(5+5) = 4+8+6+10 = 28
  // r2: (7+9)+(15+5)+(23+1) = 16+20+24 = 60
  // r3: -5
  return r1 + r2.to_u32 + (r3 + 10i32).to_u32

io test_niches (_: Unit): U32 =>
  // 16384 Maybe (1u8..) elements occupy 16 KiB (1 byte each with 0 sentinel),
  // 16384 Maybe (1u16..) elements occupy 32 KiB (2 bytes each with 0 sentinel),
  // 16384 Maybe (1..) elements occupy 64 KiB (4 bytes each with 0 sentinel).
  let a8: #[Maybe NonZeroU8] = @array.generate 16384 (func i =>
    if (i & 1) == 0 then $Nothing else $Some 255u8)
  let a16: #[Maybe NonZeroU16] = @array.generate 16384 (func i =>
    if (i & 1) == 0 then $Nothing else $Some 65535u16)
  let a32: #[Maybe NonZeroU32] = @array.generate 16384 (func i =>
    if (i & 1) == 0 then $Nothing else $Some 0xffffffff)
  let sum = 0
  sum := self + case a8[0] of
    $Nothing => 0
    $Some _ => 1000
  sum := self + case a8[1] of
    $Nothing => 1000
    $Some v => v.to_u32
  sum := self + case a16[1] of
    $Nothing => 1000
    $Some v => v.to_u32
  sum := self + case a32[0] of
    $Nothing => 0
    $Some _ => 1000
  sum := self + case a32[1] of
    $Nothing => 1000
    $Some v => if v == 0xffffffff then 1 else 0
  return sum
`;

  const wasm = await compileStrictWasm(source);
  const traps = readTrapMetadata(new WebAssembly.Module(wasm)) ?? [];
  const divTraps = traps.filter((trap) =>
    /x \/ d|x % d|a \/ d/.test(source.slice(trap.start, trap.end))
  );
  assert.deepEqual(divTraps, []);

  const guest = await instantiateGuest(wasm);
  try {
    assert.equal(guest.call("test_nonzero_div", null), 28 + 60 + 5);
    assert.equal(guest.call("test_niches", null), 255 + 65535 + 1);
  } finally {
    guest.dispose();
  }

  // Zero rejected for 1.., 1u64.., 1i32..
  await compileExpectedFailure(
    `
io main (_: Unit): U32 =>
  let d: 1.. = 0
  return d
`,
    "type_mismatch",
  );
  await compileExpectedFailure(
    `
io main (_: Unit): U64 =>
  let d: 1u64.. = 0u64
  return d
`,
    "type_mismatch",
  );
  await compileExpectedFailure(
    `
io main (_: Unit): I32 =>
  let d: 1i32.. = -1i32
  return d
`,
    "type_mismatch",
  );
});
