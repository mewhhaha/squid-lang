import { strict as assert } from "node:assert";
import { instantiateGuest, readTrapMetadata } from "../../host/guest.ts";
import { createProjectCompiler } from "../../host/project_client.ts";

const compiler = Deno.args[0] ??
  new URL("../../compiler-goose/build/squidc-goose", import.meta.url).pathname;
const stdRoot = new URL("../../std", import.meta.url).pathname;

async function strictCompile(
  source: string,
  checkOnly = true,
  extraArgs: string[] = [],
): Promise<
  { success: boolean; diagnostics: string[]; wasm?: Uint8Array<ArrayBuffer> }
> {
  const dir = await Deno.makeTempDir({ prefix: "squid-index-proof-" });
  const entry = `${dir}/proof.sq`;
  const wasm = `${dir}/proof.wasm`;
  try {
    await Deno.writeTextFile(entry, source);
    const command = checkOnly
      ? ["check-project", entry, "--check-only"]
      : ["build-project", entry, wasm, "--test"];
    const result = await new Deno.Command(compiler, {
      args: [
        ...command,
        "--std-root",
        stdRoot,
        "--prelude",
        `${stdRoot}/prelude.sq`,
        ...extraArgs,
      ],
      stdout: "piped",
      stderr: "piped",
    }).output();
    assert.equal(new TextDecoder().decode(result.stderr), "");
    const diagnostics = new TextDecoder().decode(result.stdout).trim()
      .split("\n").map((line) => JSON.parse(line))
      .filter((record) => record.kind === "diagnostic")
      .map((record) => record.code);
    return {
      success: result.success,
      diagnostics,
      wasm: result.success && !checkOnly
        ? await Deno.readFile(wasm)
        : undefined,
    };
  } finally {
    await Deno.remove(dir, { recursive: true });
  }
}

Deno.test("strict indexing rejects missing, empty, and stale proofs", async () => {
  const cases = [
    {
      code: "array_bounds",
      source: `io read (i: U32): U32 =>
  let xs: #[U32] = #[]
  return xs[i]
`,
    },
    {
      code: "index_proof_required",
      source: `io read (i: U32): U32 =>
  let xs = #[3, 4]
  xs[i] := 2
  return 42
`,
    },
    {
      code: "index_proof_required",
      source: `io read (xs: #[U32]): U32 =>
  let total = 0
  for i in 0..xs.length:
    total := self + xs[400]
  return total
`,
    },
    {
      code: "index_proof_required",
      source: `io read (i: U32): U32 =>
  let xs = #[3, 4]
  let ys = #[5]
  if i < xs.length:
    return ys[i]
  return 0
`,
    },
    {
      code: "index_proof_required",
      source: `io read (i: U32): U32 =>
  let xs = #[3, 4]
  if i < xs.length:
    xs := self.truncate 1
    return xs[i]
  return 0
`,
    },
    {
      code: "index_proof_required",
      source: `io read (xs: #[U32]): U32 =>
  let ys = xs.copy
  for i in 0..ys.length:
    if i == 0:
      ys := #[9]
      continue
    ys[i] := 2
  return ys.length
`,
    },
  ];
  for (const { code, source } of cases) {
    const result = await strictCompile(source);
    assert.equal(result.success, false, source);
    assert.deepEqual(result.diagnostics, [code], source);
  }
});

Deno.test("retained builds can opt into runtime bounds checks", async () => {
  const dir = await Deno.makeTempDir({ prefix: "squid-runtime-index-" });
  const entry = `${dir}/dynamic.sq`;
  await Deno.writeTextFile(
    entry,
    `io read (i: U32): U32 =>
  let xs = #[7, 9]
  return xs[i]
`,
  );
  try {
    const strict = await createProjectCompiler({
      executable: compiler,
      entry,
      stdRoot,
    });
    try {
      const result = await strict.build();
      assert.equal(result.success, false);
      if (!result.success) {
        assert.equal(result.diagnostics[0].code, "index_proof_required");
      }
    } finally {
      await strict.dispose();
    }
    const runtime = await createProjectCompiler({
      executable: compiler,
      entry,
      stdRoot,
      runtimeIndexChecks: true,
    });
    try {
      assert.notEqual(runtime.compilerIdentity, strict.compilerIdentity);
      const result = await runtime.build();
      assert.equal(result.success, true);
      if (!result.success) return;
      const guest = await instantiateGuest(result.bytes);
      try {
        assert.equal(guest.call("read", 1), 9);
        assert.throws(() => guest.call("read", 2));
      } finally {
        guest.dispose();
      }
    } finally {
      await runtime.dispose();
    }
  } finally {
    await Deno.remove(dir, { recursive: true });
  }
});

Deno.test("strict indexing accepts whole arrays and guarded batches", async () => {
  const source = `io sum_all (xs: #[U32]): U32 =>
  let total = 0
  for i in 0..xs.length:
    total := self + xs[i]
  return total

io sum_first (end: U32): U32 =>
  let xs = #[2, 4, 6, 8]
  let total = 0
  if end <= xs.length:
    for i in 0..end:
      total := self + xs[i]
  return total

io increment_all (xs: #[U32]): U32 =>
  let ys = xs.copy
  let sum = 0
  for i in 0..ys.length:
    ys[i] := ys[i] + 1
    sum := self + ys[i]
  return sum

io increment (index: U32): U32 =>
  let xs = #[2, 4, 6, 8]
  if index < xs.length:
    xs[index] := xs[index] + 1
    return xs[index]
  return 0
`;
  const result = await strictCompile(source, false);
  assert.equal(result.success, true, result.diagnostics.join(", "));
  assert(result.wasm);
  const indexTraps =
    (readTrapMetadata(new WebAssembly.Module(result.wasm)) ?? [])
      .filter((trap) =>
        trap.kind === "bounds" &&
        source.slice(trap.start, trap.end).includes("[")
      );
  assert.deepEqual(indexTraps, []);
  const guest = await instantiateGuest(result.wasm);
  try {
    assert.equal(guest.call("sum_all", new Uint32Array([2, 4, 6, 8])), 20);
    assert.equal(guest.call("sum_all", new Uint32Array()), 0);
    assert.equal(guest.call("sum_first", 0), 0);
    assert.equal(guest.call("sum_first", 4), 20);
    assert.equal(guest.call("sum_first", 5), 0);
    assert.equal(
      guest.call("increment_all", new Uint32Array([2, 4, 6, 8])),
      24,
    );
    assert.equal(guest.call("increment", 2), 7);
    assert.equal(guest.call("increment", 4), 0);
  } finally {
    guest.dispose();
  }
});

Deno.test("strict indexing proves unsigned arithmetic against allocation lengths", async () => {
  const source = `const width: U32 = 8

func mod_index (value: U64) -> (limit: U32): U32 =>
  (value % limit.to_u64).to_u32

io count_edges (capacity: U32): U32 =>
  if capacity < width:
    return 0
  if capacity == 0xffffffff:
    return 0
  let table = @array.fill (capacity + 1) 0
  for i in 0..width:
    let vertex = mod_index i.to_u64 width
    table[vertex + 1] := self + 1
  let total = 0
  for i in 0..width:
    total := self + table[i + 1]
  return total

io read_mask (value: U32): U32 =>
  let table = @array.fill width 42
  return table[value & (width - 1)]

func masked (values: #[U32]) -> (i: U32) -> (limit: U32): U32 =>
  if limit == 0:
    return 0
  if values.length < limit:
    return 0
  return values[i & (limit - 1)]

func adjacent (row: &[U32]): U32 =>
  let total = 0
  for i in 1..row.length:
    total := self + row[i - 1] + row[i]
  return total

io read_masked (values: #[U32]): U32 =>
  return masked values 7 values.length

io sum_row (values: #[U32]): U32 =>
  return adjacent (&values[0..values.length])
`;
  const result = await strictCompile(source, false);
  assert.equal(result.success, true, result.diagnostics.join(", "));
  assert(result.wasm);
  const guest = await instantiateGuest(result.wasm);
  try {
    assert.equal(guest.call("count_edges", 8), 8);
    assert.equal(guest.call("count_edges", 9), 8);
    assert.equal(guest.call("count_edges", 7), 0);
    assert.equal(guest.call("count_edges", 0xffffffff), 0);
    assert.equal(guest.call("read_mask", 0xffffffff), 42);
    assert.equal(guest.call("read_masked", new Uint32Array([1, 2, 3, 4])), 4);
    assert.equal(guest.call("read_masked", new Uint32Array()), 0);
    assert.equal(guest.call("sum_row", new Uint32Array([2, 4, 6, 8])), 30);
    assert.equal(guest.call("sum_row", new Uint32Array()), 0);
  } finally {
    guest.dispose();
  }

  const wrapping = await strictCompile(`io lookup (i: U32): U32 =>
  let xs = @array.fill 8 7
  return xs[(i % 8) - 1]
`);
  assert.equal(wrapping.success, false);
  assert.deepEqual(wrapping.diagnostics, ["index_proof_required"]);
});

Deno.test("fixed-length index proofs retain their type through queues and batch generation", async () => {
  const source = `import * as index from "std/index"

func take_first (queue: #[Index n]): Maybe (Index n) => queue.get 0

io queued (i: U32): U32 =>
  let values: #[3; U32] = #[15, 23, 42]
  let $Some proof = index.checked values i else:
    return 0
  let queue = #[proof]
  let $Some front = take_first queue else:
    return 0
  values[front] := values[front] + 1
  return values[front]

io batch (): U32 =>
  let values: #[3; U32] = #[15, 23, 42]
  let total = 0
  for proof in index.all values:
    total := self + values[proof]
  return total
`;
  const result = await strictCompile(source, false);
  assert.equal(result.success, true, result.diagnostics.join(", "));
  assert(result.wasm);
  const traps = readTrapMetadata(new WebAssembly.Module(result.wasm)) ?? [];
  assert.equal(
    traps.some((trap) =>
      trap.kind === "bounds" &&
      /values\[(front|proof)\]/.test(source.slice(trap.start, trap.end))
    ),
    false,
  );
  const guest = await instantiateGuest(result.wasm);
  try {
    assert.equal(guest.call("queued", 2), 43);
    assert.equal(guest.call("queued", 3), 0);
    assert.equal(guest.call("batch", null), 80);
  } finally {
    guest.dispose();
  }

  const uncheckedStorage = await strictCompile(`io read (i: U32): U32 =>
  let a = #[15, 23, 42]
  return @storage.read a i
`);
  assert.equal(uncheckedStorage.success, false);
  assert.deepEqual(uncheckedStorage.diagnostics, ["index_proof_required"]);

  const wrong = await strictCompile(`io read (i: U32): U32 =>
  let a: #[3; U32] = #[15, 23, 42]
  let b: #[1; U32] = #[7]
  let proof = @storage.index a i
  return b[proof]
`);
  assert.equal(wrong.success, false);
  assert.deepEqual(wrong.diagnostics, ["type_mismatch"]);

  const host = await strictCompile("io read (_proof: Index n): U32 => 0\n");
  assert.equal(host.success, false);
  assert.deepEqual(host.diagnostics, ["entry_type"]);
});

Deno.test("runtime index domains support queues, windows and owned updates", async () => {
  const source = `import * as index from "std/index"

func take_first (queue: #[Index n]): Maybe (Index n) => queue.get 0

io queued_dynamic (values: #[U32]): U32 =>
  return @storage.with_indices values (func domain => return do:
    let $Some raw = domain.get 0 else:
      break 0
    let $Some proof = index.checked domain raw else:
      break 0
    let $Some queued = take_first #[proof] else:
      break 0
    break domain[queued]
  )

io window_total (values: #[U32]): U32 =>
  if values.length == 0:
    return 0
  let window = &values[1..values.length]
  return @storage.with_indices window (func domain => return do:
    let total = 0
    for i in index.all_view domain:
      total := self + domain[i]
    break total
  )

io increment_dynamic (values: own #[U32]): #[U32] =>
  return @storage.with_indices values (func (own domain) => return do:
    for i in index.all domain:
      domain[i] := domain[i] + 1
    break domain
  )
`;
  const result = await strictCompile(source, false);
  assert.equal(result.success, true, result.diagnostics.join(", "));
  assert(result.wasm);
  const traps = readTrapMetadata(new WebAssembly.Module(result.wasm)) ?? [];
  const repeated = traps.filter((trap) =>
    trap.kind === "bounds" &&
    /^domain\[(queued|i)\]/.test(source.slice(trap.start, trap.end))
  );
  assert.deepEqual(repeated, []);

  const guest = await instantiateGuest(result.wasm);
  try {
    assert.equal(
      guest.call("queued_dynamic", new Uint32Array([2, 10, 42])),
      42,
    );
    assert.equal(guest.call("queued_dynamic", new Uint32Array([2, 10])), 0);
    assert.equal(guest.call("queued_dynamic", new Uint32Array([0])), 0);
    assert.equal(guest.call("window_total", new Uint32Array([99, 10, 42])), 52);
    assert.equal(guest.call("window_total", new Uint32Array([99])), 0);
    assert.equal(guest.call("window_total", new Uint32Array()), 0);
    assert.deepEqual(
      guest.call("increment_dynamic", new Uint32Array([2, 10, 42])),
      new Uint32Array([3, 11, 43]),
    );
    assert.deepEqual(
      guest.call("increment_dynamic", new Uint32Array()),
      new Uint32Array(),
    );
  } finally {
    guest.dispose();
  }
});

Deno.test("runtime index domains reject wrong owners and escaping proofs", async () => {
  const cases = [
    `io read (values: #[U32]): U32 =>
  let other = freeze #[7]
  return @storage.with_indices values (func left => return do:
    let proof = @storage.index left 0
    break @storage.with_indices other (func right => right[proof])
  )
`,
    `func leaked (values: #[U32]) =>
  @storage.with_indices values (func domain => @storage.indices domain)
io read (): U32 => 0
`,
    `func choose (domain: #[n; U32]) -> (proof: Index n): U32 =>
  let one: #[n; U32] = #[0]
  return one[proof]
io read (values: #[U32]): U32 =>
  @storage.with_indices values (func domain => choose domain (@storage.index domain 0))
`,
    `func bad (values: #[U32]) -> (prior: Index n): U32 =>
  @storage.with_indices values (func domain => domain[prior])
io read (): U32 => 0
`,
    `io resize (values: own #[U32]): #[U32] =>
  @storage.with_indices values (func (own domain) => @storage.truncate domain 0)
`,
  ];
  for (const source of cases) {
    const result = await strictCompile(source);
    assert.equal(result.success, false, source);
    assert(
      result.diagnostics.includes("type_mismatch"),
      result.diagnostics.join(", "),
    );
  }

  const mutableCapture = await strictCompile(
    `io read (values: own #[U32]): U32 =>
  @storage.with_indices values (func domain => return do:
    use @storage.truncate values 0
    break @storage.length domain
  )
`,
  );
  assert.equal(mutableCapture.success, false);
  assert(
    mutableCapture.diagnostics.includes("kept_value"),
    mutableCapture.diagnostics.join(", "),
  );
});

Deno.test("span proofs validate base + offset and multi-view loops before the loop", async () => {
  const source = `func copy_span (a: own #[U8]) -> (scratch: #[U8]) -> (to: U32) -> (from: U32) -> (full: U32) -> (count: U32): #[U8] =>
  if full < count:
    if to > a.length or count > a.length - to:
      return a
    if from > scratch.length or count > scratch.length - from:
      return a
    for tail in full..count:
      a[to + tail] := scratch[from + tail]
  return a

io run_copy (a: own #[U8]): #[U8] =>
  let scratch = @array.fill 5 42u8
  return copy_span a scratch 1 2 1 3

io run_copy_wrap (a: own #[U8]): #[U8] =>
  let scratch = @array.fill 5 42u8
  return copy_span a scratch 0xfffffff0 0 0 20

io run_empty (a: own #[U8]): #[U8] =>
  let scratch = @array.fill 3 9u8
  return copy_span a scratch 0 0 3 2

func blur_views (above: &[U8]) -> (middle: &[U8]) -> (below: &[U8]) -> (dst: own #[U8]) -> (row_start: U32): #[U8] =>
  let w = above.length
  if w < 3 or middle.length < w or below.length < w:
    return dst
  let wm1 = w - 1
  if row_start > dst.length or wm1 > dst.length - row_start:
    return dst
  for col in 1..wm1:
    let top = above[col - 1].to_u32 + (above[col].to_u32 << 1) + above[col + 1].to_u32
    let mid = middle[col - 1].to_u32 + (middle[col].to_u32 << 1) + middle[col + 1].to_u32
    let bot = below[col - 1].to_u32 + (below[col].to_u32 << 1) + below[col + 1].to_u32
    dst[row_start + col] := ((top + (mid << 1) + bot) >> 4).to_u8
  return dst

io blur_row_views (w: U32): #[U8] =>
  let src = @array.fill (w * 3) 16u8
  let dst = @array.fill w 0u8
  if w < 3 or w > src.length / 3 or w > dst.length:
    return dst
  let above = &src[0..w]
  let middle = &src[w..w + w]
  let below = &src[w + w..w + w + w]
  return blur_views above middle below dst 0
`;
  const result = await strictCompile(source, false);
  assert.equal(result.success, true, result.diagnostics.join(", "));
  assert(result.wasm);
  const loopTraps =
    (readTrapMetadata(new WebAssembly.Module(result.wasm)) ?? [])
      .filter((trap) =>
        trap.kind === "bounds" &&
        /^(a\[to \+ tail\]|scratch\[from \+ tail\]|(above|middle|below)\[col|dst\[row_start \+ col\])/.test(
          source.slice(trap.start, trap.end),
        )
      );
  assert.deepEqual(loopTraps, []);

  const guest = await instantiateGuest(result.wasm);
  try {
    assert.deepEqual(
      guest.call("run_copy", new Uint8Array([1, 2, 3, 4, 5])),
      new Uint8Array([1, 2, 42, 42, 5]),
    );
    // Out-of-bounds wraparound `to` leaves destination unchanged.
    assert.deepEqual(
      guest.call("run_copy_wrap", new Uint8Array([1, 2, 3, 4, 5])),
      new Uint8Array([1, 2, 3, 4, 5]),
    );
    // Empty range (full >= count) leaves destination unchanged.
    assert.deepEqual(
      guest.call("run_empty", new Uint8Array([1, 2, 3])),
      new Uint8Array([1, 2, 3]),
    );
    // 3x4 uniform 16s blur to 16 at inner columns 1 and 2.
    assert.deepEqual(
      guest.call("blur_row_views", 4),
      new Uint8Array([0, 16, 16, 0]),
    );
  } finally {
    guest.dispose();
  }
});

Deno.test("span proofs reject wraparound, missing guards, resized owners, and aliased destination views", async () => {
  const indexCases = [
    // Missing `to <= a.length`: `a.length - to` can wrap around in U32.
    `io bad_sub_wrap (a: own #[U8]) -> (to: U32) -> (count: U32): #[U8] =>
  if count <= a.length - to:
    for tail in 0..count:
      a[to + tail] := 1u8
  return a
`,
    // Missing non-wrap check on `to + count`: `to + count` can wrap past 2^32.
    `io bad_add_wrap (a: own #[U8]) -> (to: U32) -> (count: U32): #[U8] =>
  if to + count <= a.length:
    for tail in 0..count:
      a[to + tail] := 1u8
  return a
`,
    // Owner truncated after span guard invalidates the span proof.
    `io bad_truncate (a: own #[U8]) -> (to: U32) -> (count: U32): #[U8] =>
  if to <= a.length and count <= a.length - to:
    a := self.truncate 0
    for tail in 0..count:
      a[to + tail] := 1u8
  return a
`,
    // Owner replaced inside loop invalidates the span proof.
    `io bad_replace (a: own #[U8]) -> (to: U32) -> (count: U32): #[U8] =>
  if to <= a.length and count <= a.length - to:
    for tail in 0..count:
      if tail == 0:
        a := #[1u8]
      a[to + tail] := 2u8
  return a
`,
  ];
  for (const source of indexCases) {
    const result = await strictCompile(source);
    assert.equal(result.success, false, source);
    assert.deepEqual(result.diagnostics, ["index_proof_required"], source);
  }

  // Destination aliasing a source view must still be rejected by ownership checks.
  const aliased = await strictCompile(
    `func blur_views (above: &[U8]) -> (middle: &[U8]) -> (dst: own #[U8]): #[U8] =>
  if above.length < 3 or middle.length < above.length or dst.length < above.length:
    return dst
  for col in 1..above.length - 1:
    dst[col] := above[col] + middle[col]
  return dst

io aliased_blur (buf: own #[U8]): #[U8] =>
  let above = &buf[0..buf.length]
  let middle = &buf[0..buf.length]
  return blur_views above middle buf
`,
  );
  assert.equal(aliased.success, false);
  assert(
    aliased.diagnostics.some((code) => code !== "index_proof_required"),
    aliased.diagnostics.join(", "),
  );
});

Deno.test("inductive for-ever carries prove binary search and reverse while rejecting wrapping carries", async () => {
  const source = `func bsearch (needle: U32) -> (values: #[U32]): U32 =>
  let low: U32 = 0
  let high = values.length
  for ever:
    if Bool.not (low < high):
      break
    let mid = low + (high - low) / 2
    if values[mid] < needle:
      low := mid + 1
    else:
      high := mid
  if low < values.length and values[low] == needle:
    return low + 1
  return 0

io find (needle: U32): U32 => bsearch needle #[2, 4, 6, 8, 10]
io find_empty (needle: U32): U32 => bsearch needle #[]

io reverse_copy (xs: own #[U32]): #[U32] =>
  let n = xs.length
  if n > 1:
    let lo: U32 = 0
    let hi = n - 1
    for ever:
      if lo >= hi:
        break
      let tmp = xs[lo]
      xs[lo] := xs[hi]
      xs[hi] := tmp
      lo := self + 1
      hi := self - 1
  return xs
`;
  const result = await strictCompile(source, false);
  assert.equal(result.success, true, result.diagnostics.join(", "));
  assert(result.wasm);
  const guest = await instantiateGuest(result.wasm);
  try {
    assert.equal(guest.call("find", 6), 3);
    assert.equal(guest.call("find", 5), 0);
    assert.equal(guest.call("find_empty", 5), 0);
    assert.deepEqual(
      guest.call("reverse_copy", new Uint32Array([1, 2, 3, 4])),
      new Uint32Array([4, 3, 2, 1]),
    );
    assert.deepEqual(
      guest.call("reverse_copy", new Uint32Array()),
      new Uint32Array(),
    );
  } finally {
    guest.dispose();
  }

  const badCarries = [
    // Decreasing without guarding `hi > 0` can wrap around to 0xffffffff.
    `io bad_dec (xs: #[U32]): U32 =>
  if xs.length == 0:
    return 0
  let hi = xs.length - 1
  let total: U32 = 0
  for ever:
    total := self + xs[hi]
    hi := self - 1
    if total > 100:
      break
  return total
`,
    // Non-preserving update `high := mid + 2` can exceed `values.length`.
    `io bad_grow (values: #[U32]): U32 =>
  let low: U32 = 0
  let high = values.length
  for ever:
    if Bool.not (low < high):
      break
    let mid = low + (high - low) / 2
    if values[mid] == 0:
      high := mid + 2
    else:
      break
  return high
`,
  ];
  for (const bad of badCarries) {
    const res = await strictCompile(bad);
    assert.equal(res.success, false, bad);
    assert.deepEqual(res.diagnostics, ["index_proof_required"], bad);
  }
});

Deno.test("explicit trapping helpers (.at, .replace) and fallible View.get work under strict indexing", async () => {
  const source = `io read_at (i: U32): U32 =>
  let xs: #[U32] = #[10, 20, 30]
  return xs.at i

io read_view_at (i: U32): U32 =>
  let xs: #[U32] = #[10, 20, 30]
  let v = &xs[0..xs.length]
  return v.at i

io read_view_get (i: U32): U32 =>
  let xs: #[U32] = #[10, 20, 30]
  let v = &xs[0..xs.length]
  return Maybe.unwrap_or 999 (v.get i)

io write_replace (i: U32): #[U32] =>
  let xs: #[U32] = #[10, 20, 30]
  return xs.replace i 77
`;
  const result = await strictCompile(source, false);
  assert.equal(result.success, true, result.diagnostics.join(", "));
  assert(result.wasm);
  const guest = await instantiateGuest(result.wasm);
  try {
    assert.equal(guest.call("read_at", 1), 20);
    assert.equal(guest.call("read_view_at", 2), 30);
    assert.equal(guest.call("read_view_get", 2), 30);
    assert.equal(guest.call("read_view_get", 5), 999);
    assert.deepEqual(
      guest.call("write_replace", 1),
      new Uint32Array([10, 77, 30]),
    );
  } finally {
    guest.dispose();
  }
});

Deno.test("in-place storage mutation and handler cell rebinding invalidate prior length proofs", async () => {
  const badCases = [
    // In-place @storage.truncate invalidates literal length of `xs`.
    `io trunc_literal (): U32 =>
  let xs: #[U32] = #[10, 20, 30]
  let _ = @storage.truncate xs 0
  return xs[0]
`,
    // In-place @storage.truncate inside branch invalidates dominating guard.
    `io trunc_branch (cond: Bool) -> (xs: own #[U32]): U32 =>
  if xs.length == 0:
    return 0
  if cond:
    let _ = @storage.truncate xs 0
  return xs[0]
`,
    // Handler cell mutation invalidates prior literal length of `xs`.
    `type Clear is effect = { clear: Unit -> Unit }
io handler_clear (): U32 =>
  let xs: #[U32] = #[10, 20, 30]
  handler h: Clear =>
    clear () => xs := #[]
  (func () => use Clear.clear ()).handle h
    .run ()
  return xs[0]
`,
  ];
  for (const bad of badCases) {
    const res = await strictCompile(bad);
    assert.equal(res.success, false, bad);
    assert.deepEqual(res.diagnostics, ["index_proof_required"], bad);
  }
});

Deno.test("path owners and equal-length #[n; T] loops prove direct indexing and reject stale paths", async () => {
  const source = `type World = { rows: #[U32], count: U32 }

func bump_one (state: own World) -> (i: U32): World =>
  if i < state.rows.length:
    state.rows[i] := self + 10
  return state

func bump_all (state: own World): World =>
  for i in 0 .. state.rows.length:
    state.rows[i] := self + 1
  return state

func bump_grid (grid: own #[#[U32]]): #[#[U32]] =>
  for r in 0 .. grid.length:
    for c in 0 .. grid[r].length:
      grid[r][c] := self + r * 10 + c
  return grid

func dot_sized (a: #[n; U32]) -> (b: #[n; U32]): U32 =>
  let acc: U32 = 0
  for i in 0 .. a.length:
    acc := self + a[i] * b[i]
  return acc

io run_paths (): U32 =>
  let w: World = { rows: #[1, 2, 3], count: 0 }
  w := bump_one self 1
  w := bump_all self
  let g: #[#[U32]] = #[#[1, 2], #[3, 4, 5]]
  g := bump_grid self
  let a: #[3; U32] = #[2, 3, 4]
  let b: #[3; U32] = #[5, 6, 7]
  let d = dot_sized a b
  let sum_w = if 2 < w.rows.length then w.rows[0] + w.rows[1] + w.rows[2] else 0
  let sum_g = if 1 < g.length and 2 < g[1].length then g[1][2] else 0
  return sum_w + sum_g + d
`;
  const result = await strictCompile(source, false);
  assert.equal(result.success, true, result.diagnostics.join(", "));
  assert(result.wasm);
  const traps = readTrapMetadata(new WebAssembly.Module(result.wasm)) ?? [];
  const boundsTraps = traps.filter((t) => t.kind === "bounds");
  assert.deepEqual(boundsTraps, [], `expected 0 bounds traps, got ${JSON.stringify(boundsTraps)}`);

  const guest = await instantiateGuest(result.wasm);
  try {
    // w.rows: [1,2,3] -> [1,12,3] -> [2,13,4], sum_w = 19
    // g[1][2]: 5 + 1*10 + 2 = 17
    // d: 2*5 + 3*6 + 4*7 = 10 + 18 + 28 = 56
    assert.equal(guest.call("run_paths", null), 19 + 17 + 56);
  } finally {
    guest.dispose();
  }

  // Replacing state.rows invalidates prior state.rows.length guard.
  const badStalePath = `type World = { rows: #[U32] }
io stale_field (state: own World): U32 =>
  if 0 < state.rows.length:
    state.rows := #[]
    return state.rows[0]
  return 0
`;
  const badRes = await strictCompile(badStalePath);
  assert.equal(badRes.success, false);
  assert.deepEqual(badRes.diagnostics, ["index_proof_required"]);
});

Deno.test("2D product bounds prove r * cols + c and reject unguarded U32 multiplication overflow", async () => {
  const source = `func mat_sum_bounded (a: #[U32]) -> (rows: U32) -> (cols: U32): U32 =>
  if rows > 4096 or cols > 4096:
    return 0
  if a.length < rows * cols:
    return 0
  let out: #[U32] = @array.fill (rows * cols) 0
  let total: U32 = 0
  for r in 0 .. rows:
    for c in 0 .. cols:
      let v = a[r * cols + c]
      out[r * cols + c] := v + 1
      total := self + out[r * cols + c]
  return total

func mat_sum_div_guard (a: #[U32]) -> (rows: U32) -> (cols: U32): U32 =>
  if cols == 0 or rows > a.length / cols:
    return 0
  let total: U32 = 0
  for r in 0 .. rows:
    for c in 0 .. cols:
      total := self + a[r * cols + c]
  return total

io run_2d (): U32 =>
  let a: #[U32] = #[1, 2, 3, 4, 5, 6]
  return mat_sum_bounded a 2 3 + mat_sum_div_guard a 2 3
`;
  const result = await strictCompile(source, false);
  assert.equal(result.success, true, result.diagnostics.join(", "));
  assert(result.wasm);
  const traps = readTrapMetadata(new WebAssembly.Module(result.wasm)) ?? [];
  const boundsTraps = traps.filter((t) => t.kind === "bounds");
  assert.deepEqual(boundsTraps, [], `expected 0 bounds traps, got ${JSON.stringify(boundsTraps)}`);

  const guest = await instantiateGuest(result.wasm);
  try {
    // bounded: (2+3+4+5+6+7)=27, div_guard: (1+2+3+4+5+6)=21 => 48
    assert.equal(guest.call("run_2d", null), 48);
  } finally {
    guest.dispose();
  }

  // Without bounding rows/cols against U32 multiplication wraparound, `rows * cols <= a.length` is unsound.
  const badOverflow = `io bad_mul (a: #[U32]) -> (rows: U32) -> (cols: U32): U32 =>
  if a.length < rows * cols:
    return 0
  let total: U32 = 0
  for r in 0 .. rows:
    for c in 0 .. cols:
      total := self + a[r * cols + c]
  return total
`;
  const badRes = await strictCompile(badOverflow);
  assert.equal(badRes.success, false);
  assert.deepEqual(badRes.diagnostics, ["index_proof_required"]);
});

Deno.test("return-length summaries prove Seq.ramp/reverse_range and length-preserving helpers while rejecting shrinking helpers", async () => {
  const source = `import * as array from "std/array"

func scale_and_append (xs: own #[U32]) -> (extra: U32): #[U32] =>
  for i in 0 .. xs.length:
    xs[i] := self * 2
  xs := self.push extra
  return xs

func mirror_middle (n: U32): U32 =>
  if n < 3:
    return 0
  let seq = Seq.ramp 0 1 n
  let reversed = seq.reverse_range 1 (n - 1)
  return reversed[1] + reversed[n - 2]

io run_summaries (): U32 =>
  let base: #[U32] = #[10, 20, 30]
  let mapped = array.map (func x => x + 1) base
  let sums = array.prefix_sums base
  let grown = scale_and_append base.copy 99
  let acc: U32 = 0
  for i in 0 .. base.length:
    acc := self + mapped[i] + sums[i]
  return acc + grown[0] + grown[3] + mirror_middle 8
`;
  const result = await strictCompile(source, false);
  assert.equal(result.success, true, result.diagnostics.join(", "));
  assert(result.wasm);
  const guest = await instantiateGuest(result.wasm);
  try {
    // mapped: [11, 21, 31] (sum 63), sums: [10, 30, 60] (sum 100)
    // grown: [20, 40, 60, 99] -> grown[0]+grown[3] = 119
    // mirror_middle 8: [0, 6, 5, 4, 3, 2, 1, 7] -> 6 + 1 = 7
    assert.equal(guest.call("run_summaries", null), 63 + 100 + 119 + 7);
  } finally {
    guest.dispose();
  }

  // Helper with an early return returning empty array must NOT be summarized as length-preserving.
  const badHelper = `func maybe_empty (xs: #[U32]) -> (flag: Bool): #[U32] =>
  if flag:
    return #[]
  return xs.copy

io run_bad (flag: Bool): U32 =>
  let xs: #[U32] = #[1, 2, 3]
  let ys = maybe_empty xs flag
  return ys[0]
`;
  const badRes = await strictCompile(badHelper);
  assert.equal(badRes.success, false);
  assert.deepEqual(badRes.diagnostics, ["index_proof_required"]);
});

Deno.test("backend proof erasure omits bounds traps on proven accesses while preserving .at runtime traps", async () => {
  const source = `func span_and_search (xs: #[U32]) -> (off: U32) -> (cnt: U32): U32 =>
  let acc: U32 = 0
  if off <= xs.length and cnt <= xs.length - off:
    for i in 0 .. cnt:
      acc := self + xs[off + i]
  let lo: U32 = 0
  let hi = xs.length
  for ever:
    if Bool.not (lo < hi):
      break
    let mid = lo + (hi - lo) / 2
    acc := self + xs[mid]
    hi := mid
  return acc

io run_proven (xs: #[U32]): U32 =>
  return span_and_search xs 1 2

io trapping_at (i: U32): U32 =>
  let xs: #[U32] = #[10, 20]
  return xs.at i
`;
  const result = await strictCompile(source, false);
  assert.equal(result.success, true, result.diagnostics.join(", "));
  assert(result.wasm);
  const traps = readTrapMetadata(new WebAssembly.Module(result.wasm)) ?? [];
  const provenFnBounds = traps.filter((t) =>
    t.kind === "bounds" && t.start < source.indexOf("io trapping_at")
  );
  assert.deepEqual(
    provenFnBounds,
    [],
    `expected 0 bounds traps in proven_span_and_search, got ${JSON.stringify(provenFnBounds)}`,
  );
  const guest = await instantiateGuest(result.wasm);
  try {
    assert.equal(guest.call("trapping_at", 1), 20);
    assert.throws(() => guest.call("trapping_at", 5));
  } finally {
    guest.dispose();
  }
});

Deno.test("checked constant table reads through forwarding functions use static data", async () => {
  const source = `const BYTES: #[U8] = #[6u8, 255u8]
const WORDS: #[U64] = #[0x1234567887654321u64, 99u64]

io read_byte (i: U32): U32 =>
  return (BYTES.at i).to_u32

io read_word (i: U32): U64 =>
  return Array.at WORDS i

io read_argument (xs: #[U8]): U32 =>
  return (Array.at xs 1).to_u32
`;
  const result = await strictCompile(source, false);
  assert.equal(result.success, true, result.diagnostics.join(", "));
  assert(result.wasm);
  const module = new WebAssembly.Module(result.wasm);
  const [names] = WebAssembly.Module.customSections(module, "name");
  assert(names);
  assert.doesNotMatch(new TextDecoder().decode(names), /pool\.(BYTES|WORDS)/);
  const guest = await instantiateGuest(result.wasm);
  try {
    assert.equal(guest.call("read_byte", 1), 255);
    assert.equal(guest.call("read_word", 0), 0x1234567887654321n);
    assert.equal(guest.call("read_argument", new Uint8Array([33, 44])), 44);
    assert.throws(() => guest.call("read_byte", 2));
    assert.throws(() => guest.call("read_word", 0xffffffff));
  } finally {
    guest.dispose();
  }
});
