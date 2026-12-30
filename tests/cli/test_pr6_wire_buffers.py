"""Wire layout, observable float bits, trapping order and fork semantics."""

import re
import unittest

import test_pr5_direct_arrays as arrays
from test_wave27_simd_float import f32_bits as bits
from test_wave28_streams_guards import emitted_body


NEG_ZERO = 0x80000000
PAYLOAD = 0xFFC12345
NAN = 0x7FC00000

# Keep the enclosing packet above the 32-word boxing threshold. Its
# individual vector and matrix fields still have ordinary flat layouts.
PACKET = """
type Vec4 is data = $Vec4 { w: F32, x: F32, y: F32, z: F32 }
type Color is data = $Color { a: F32, b: F32, g: F32, r: F32 }
type Mat4 is data = $Mat4 { w: Vec4, x: Vec4, y: Vec4, z: Vec4 }
type Packet is data = $Packet { color: Color, pad: Mat4, v: Vec4, view: Mat4, z: F32 }

func packet (n: U32) =>
  let v = $Vec4 { w: 4.0, x: -0.0, y: 2.0, z: F32.from_bits n }
  let color = $Color { a: 8.0, b: 7.0, g: 6.0, r: 5.0 }
  let y = $Vec4 { w: 8.0, x: 5.0, y: 6.0, z: 7.0 }
  let z = $Vec4 { w: 12.0, x: 9.0, y: 10.0, z: 11.0 }
  let w = $Vec4 { w: 16.0, x: 13.0, y: 14.0, z: 15.0 }
  let view = $Mat4 { w, x: v, y, z }
  return $Packet { color, pad: view, v, view, z: 17.0 }
"""

READ_BITS = """
func read_bits (xs: #[F32]): #[U32] =>
  let out: #[U32] = #[]
  for x in xs:
    out := @storage.push self (F32.to_bits x)
  return out
"""


class WireBuffers(unittest.TestCase):
    # This harness compiles every case with runtime index checks, compares
    # the complete --frontend-workers 1 and 8 Wasm files, then runs the guest.
    build = arrays.DirectArrays.build
    expect = arrays.DirectArrays.expect
    traps = arrays.DirectArrays.traps

    def vectors(self, wat, name, count):
        body = emitted_body(wat, name)
        for opcode in ("v128.load", "i8x16.shuffle", "v128.store"):
            self.assertEqual(body.count(opcode), count, body)
        for opcode in ("f32.load", "f32x4.splat", "f32x4.replace_lane"):
            self.assertNotIn(opcode, body)
        return body

    def test_boxed_permutations_and_repeated_lanes(self):
        wat = self.build(PACKET + READ_BITS + """
@[noinline]
func permute (p: Packet) -> (out: own #[F32]): #[F32] =>
  out := @simd.store self 0 (p.v.x, p.v.y, p.v.z, p.v.w)
  out := @simd.store self 4 (p.color.r, p.color.g, p.color.b, p.color.a)
  return @simd.store out 8 (p.view.x.w, p.view.x.w, p.view.x.x, p.view.x.y)

io run (n: U32): #[U32] =>
  return read_bits (permute (packet n) (@array.fill 12 0.0))
""")
        self.vectors(wat, "permute", 3)
        self.expect("run", PAYLOAD, [NEG_ZERO, bits(2), PAYLOAD, bits(4),
                                     *map(bits, range(5, 9)), bits(4), bits(4), NEG_ZERO, bits(2)])

    def test_distinct_boxes_wide_span_and_short_tail(self):
        wat = self.build(PACKET + READ_BITS + """
@[noinline]
func scattered (p: Packet) -> (q: Packet) -> (out: own #[F32]): #[F32] =>
  out := @simd.store self 0 (p.v.w, p.v.x, p.v.y, q.v.z)
  out := @simd.store self 4 (p.color.r, p.view.w.x, p.v.z, p.z)
  return @simd.store out 8 (p.z, p.z, p.z, p.z)

io run (n: U32): #[U32] =>
  return read_bits (scattered (packet n) (packet 0) (@array.fill 12 0.0))
""")
        self.assertNotIn("v128.load", emitted_body(wat, "scattered"))
        self.expect("run", PAYLOAD, [bits(4), NEG_ZERO, bits(2), 0, bits(5), bits(13),
                                     PAYLOAD, *([bits(17)] * 5)])

    def test_matrix_destructuring_and_return_store(self):
        wat = self.build(PACKET + READ_BITS + """
@[noinline]
func write_matrix (p: Packet) -> (at: U32) -> (rows: own #[F32]): #[F32] =>
  let $Mat4 { x, y, z, w } = p.view
  rows := @simd.store self at (x.x, x.y, x.z, x.w)
  rows := @simd.store self (at + 4) (y.x, y.y, y.z, y.w)
  rows := @simd.store self (at + 8) (z.x, z.y, z.z, z.w)
  return @simd.store rows (at + 12) (w.x, w.y, w.z, w.w)

io run (n: U32): #[U32] =>
  return read_bits (write_matrix (packet n) (n & 1) (@array.fill 17 0.0))
""")
        body = self.vectors(wat, "write_matrix", 4)
        self.assertIn("v128.store offset=48", body)
        self.expect("run", PAYLOAD, [0, NEG_ZERO, bits(2), PAYLOAD, *map(bits, range(4, 17))])

    def test_mixed_run_and_bounds(self):
        wat = self.build(READ_BITS + """
@[noinline]
func header (start: U32) -> (out: own #[F32]): #[F32] =>
  out := @simd.store self (start + 0) (1.0, 2.0, 3.0, 4.0)
  out := @simd.store self (start + 4) (5.0, 6.0, 7.0, 8.0)
  out := @simd.store self (start + 8) (9.0, 10.0, 11.0, 12.0)
  out := @simd.store self (start + 12) (13.0, 14.0, 15.0, 16.0)
  out := @simd.store self (start + 16) (17.0, 18.0, 19.0, 20.0)
  out[start + 20] := 21.0
  return out

io run (start: U32): #[U32] =>
  return read_bits (header start (@array.fill 23 0.0))

io short (n: U32): U32 =>
  let xs = header 0 (@array.fill n 0.0)
  return xs.length

io wrapped (start: U32): #[U32] =>
  let xs = @array.fill 8 0u32
  xs[start + 2] := 9
  xs[start + 3] := 10
  return xs
""")
        body = emitted_body(wat, "header")
        self.assertEqual(body.count("i32.shl"), 1, body)
        for offset in (16, 32, 48, 64):
            self.assertIn(f"v128.store offset={offset} align=4", body)
        self.assertIn("f32.store offset=80", body)
        self.assertEqual(len(re.findall(r"i32\.gt_u\s+i32\.or\s+if\b", body)), 1, body)
        self.assertEqual(body.count("i32.const 21\n"), 2, body)
        self.expect("run", 2, [0, 0, *map(bits, range(1, 22))])
        self.traps("run", 3, 0xFFFFFFFE, 0xFFFFFFFF)
        self.traps("short", 0, 20)
        self.expect("short", 21, 21)
        self.expect("wrapped", 0xFFFFFFFE, [9, 10] + [0] * 6)

    def test_full_header_with_flag_helpers(self):
        stores = "\n".join(
            f"  xs := @simd.store self (start + {4*i}) (bit flag, {i}.0, U32.to_f32 start, 0.0)"
            for i in range(66)
        )
        wat = self.build(READ_BITS + f"""
func bit (flag: Bool): F32 =>
  if flag:
    return 1.0
  return 0.0

@[noinline]
func encode (start: U32) -> (flag: Bool) -> (xs: own #[F32]): #[F32] =>
{stores}
  xs[start + 264] := 66.0
  xs[start + 265] := 67.0
  return xs

io run (n: U32): #[U32] =>
  return read_bits (encode n (n == 1) (@array.fill 267 0.0))
""")
        body = emitted_body(wat, "encode")
        self.assertEqual(body.count("v128.store"), 66, body)
        self.assertIn("v128.store offset=1040 align=4", body)
        self.assertIn("f32.store offset=1060", body)
        self.assertEqual(body.count("i32.shl"), 1, body)
        self.assertEqual(len(re.findall(r"i32\.gt_u\s+i32\.or\s+if\b", body)), 1, body)
        expected = [0]
        for i in range(66):
            expected.extend([bits(1), bits(i), bits(1), 0])
        self.expect("run", 1, expected + [bits(66), bits(67)])
        self.traps("run", 2)

    def test_integer_vectors_and_constant_indices(self):
        wat = self.build("""
type Words is data = $Words { a: U32, b: U32, c: U32, d: U32 }

@[noinline]
func reverse (xs: #[Words]) -> (out: own #[U32]): #[U32] =>
  let x = xs[0]
  out := @simd.store self 0 (x.d, x.c, x.b, x.a)
  out[4] := x.c
  return out

@[noinline]
func signed (start: U32) -> (out: own #[I32]): #[I32] =>
  out[start] := -1
  out[start + 1] := -2
  out[start + 2] := -3
  return out

io run (n: U32): #[U32] =>
  let u = reverse #[$Words { a: 1, b: 2, c: n, d: 4 }] (@array.fill 5 0u32)
  let s = signed (n & 1) (@array.fill 4 0i32)
  return #[u[0], u[1], u[2], u[3], u[4], I32.to_u32 s[1], I32.to_u32 s[2], I32.to_u32 s[3]]
""")
        body = self.vectors(wat, "reverse", 1)
        self.assertNotIn("i32x4.replace_lane", body)
        self.assertIn("i32.store offset=16", body)
        self.assertIn("i32.store offset=8", emitted_body(wat, "signed"))
        self.expect("run", PAYLOAD, [4, PAYLOAD, 2, 1, PAYLOAD, 0xFFFFFFFF, 0xFFFFFFFE, 0xFFFFFFFD])

    def test_read_after_write_and_trapping_rhs(self):
        wat = self.build("""
@[noinline]
func ordered (start: U32) -> (k: U32) -> (xs: own #[U32]): #[U32] =>
  xs[start] := 11
  xs[start + 1] := 12
  xs[start + 4] := xs[start]
  xs[start + 5] := 42 / k
  xs[start + 6] := 13
  xs[start + 7] := 14
  return xs

io run (k: U32): #[U32] =>
  return ordered (k & 1) k (@array.fill 9 0u32)
""")
        body = emitted_body(wat, "ordered")
        before, after = body.split("i32.div_u")
        self.assertIn("i32.store", before)
        self.assertIn("i32.store", after)
        self.expect("run", 3, [0, 11, 12, 0, 0, 11, 14, 13, 14])
        self.traps("run", 0)

    def test_fork_rollback(self):
        self.build("""
io run (n: U32): #[U32] =>
  let xs = @array.fill n 7u32
  let during = fork xs:
    xs := @simd.store self 0 (1, 2, 3, 4)
    xs := @simd.store self 4 (5, 6, 7, 8)
    xs[8] := 9
    return xs[0] + xs[7] + xs[8]
  return #[during, xs[0], xs[1], xs[2], xs[3], xs[4], xs[5], xs[6], xs[7], xs[8]]
""")
        self.expect("run", 9, [18] + [7] * 9)
        self.traps("run", 8)

    def test_contiguous_box_copy(self):
        wat = self.build(PACKET + READ_BITS + """
@[noinline]
func copy_rows (p: Packet) -> (at: U32) -> (out: own #[F32]): #[F32] =>
  out[at] := 19.0
  out := @simd.store self (at + 1) (p.view.x.w, p.view.x.x, p.view.x.y, p.view.x.z)
  return @simd.store out (at + 5) (p.view.y.w, p.view.y.x, p.view.y.y, p.view.y.z)

io run (n: U32): #[U32] =>
  return read_bits (copy_rows (packet n) (n & 1) (@array.fill 10 0.0))
""")
        body = emitted_body(wat, "copy_rows")
        self.assertRegex(body, r"i32\.const 32\s+memory\.copy")
        self.assertNotIn("v128.store", body)
        self.expect("run", PAYLOAD, [0, bits(19), bits(4), NEG_ZERO, bits(2), PAYLOAD,
                                     bits(8), bits(5), bits(6), bits(7)])

    def test_scalar_select_and_canonical_nan(self):
        wat = self.build("""
@[noinline]
func bit (b: Bool): F32 =>
  if b:
    return 1.0
  return 0.0

@[noinline]
func pick (b: Bool) -> (x: F32) -> (y: F32): F32 => if b then x else y

@[noinline]
func wide (b: Bool) -> (x: F64): F64 => if b then x else 0.0f64

io run (n: U32): #[U32] =>
  let b = n != 0
  let z = U32.to_f32 (n & 0)
  let d = 0.0f64
  let w = F64.to_bits (wide b (d / d))
  return #[F32.to_bits (bit b), F32.to_bits (pick b (-0.0) (z / z)),
           F32.to_bits (pick b (F32.from_bits n) 1.0), U64.to_u32 (w >> 32), U64.to_u32 w]
""")
        for name in ("bit", "pick", "wide"):
            body = emitted_body(wat, name)
            self.assertIn("select", body)
            self.assertNotRegex(body, r"(?m)^\s*(if|br|br_if|br_table)\b")
        self.expect("run", PAYLOAD, [bits(1), NEG_ZERO, PAYLOAD, 0x7FF80000, 0])
        self.expect("run", 0, [0, NAN, bits(1), 0, 0])

    def test_select_does_not_speculate_trapping_constants(self):
        wat = self.build("""
const boom: U32 = 1 / 0
const panics: U32 = @panic "unused"
const safe_const: U32 = 42

@[noinline]
func early_return (n: U32): U32 =>
  if n == 0:
    return 17
  return boom

@[noinline]
func explicit_else (n: U32): U32 =>
  if n == 0:
    return 19
  else:
    return panics

@[noinline]
func expr_select (n: U32): U32 => if n == 0 then 23 else boom

@[noinline]
func literal_const_select (n: U32): U32 =>
  if n == 0:
    return 1
  return safe_const

io run_early (n: U32): U32 => early_return n
io run_else (n: U32): U32 => explicit_else n
io run_expr (n: U32): U32 => expr_select n
io run_safe (n: U32): U32 => literal_const_select n
""")
        for name in ("early_return", "explicit_else", "expr_select"):
            body = emitted_body(wat, name)
            self.assertIn("if", body)
        safe_body = emitted_body(wat, "literal_const_select")
        self.assertIn("select", safe_body)
        self.assertNotRegex(safe_body, r"(?m)^\s*(if|br|br_if|br_table)\b")
        self.expect("run_early", 0, 17)
        self.traps("run_early", 1)
        self.expect("run_else", 0, 19)
        self.traps("run_else", 1)
        self.expect("run_expr", 0, 23)
        self.traps("run_expr", 1)
        self.expect("run_safe", 0, 1)
        self.expect("run_safe", 1, 42)

    def test_permuted_push_and_snapshot_lifetime(self):
        wat = self.build(PACKET + READ_BITS + """
@[noinline]
func push_vec (rows: #[Vec4]) -> (out: own #[F32]): #[F32] =>
  let v = rows[0]
  out := @storage.push self v.x
  out := @storage.push self v.y
  out := @storage.push self v.z
  out := @storage.push self v.w
  return out

io run (n: U32): #[U32] =>
  let p = packet n
  return read_bits (push_vec #[p.v] #[])

io carried (n: U32): #[U32] =>
  let p = packet n
  let rows = #[p.v, p.view.y]
  let v = rows[0]
  let out = @array.fill 12 0.0
  for i in 0..3:
    if i == 1:
      v := rows[1]
      rows[1] := rows[0]
    out := @simd.store self (i * 4) (v.x, v.y, v.z, v.w)
  return read_bits out
""")
        self.vectors(wat, "push_vec", 1)
        first = [NEG_ZERO, bits(2), PAYLOAD, bits(4)]
        self.expect("run", PAYLOAD, first)
        self.expect("carried", PAYLOAD, first + list(map(bits, range(5, 9))) * 2)
