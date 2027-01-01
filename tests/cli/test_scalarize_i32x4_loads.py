"""Verify straight-line v128.load + i32x4.extract_lane scalarizes to i32.load while preserving real SIMD."""

import unittest

import test_pr5_direct_arrays as arrays
from test_wave28_streams_guards import emitted_body


class ScalarizeVectorLoads(unittest.TestCase):
    build = arrays.DirectArrays.build
    expect = arrays.DirectArrays.expect

    def test_scalarizes_four_word_record_read(self):
        wat = self.build("""
type Header is data = $Header { a: U32, b: U32, c: U32, d: U32 }

@[noinline]
func read_sum (xs: #[Header]) -> (i: U32): U32 =>
  if i < xs.length:
    let h = xs[i]
    return h.a + h.b * 3 + h.c * 5 + h.d * 7
  return 0

@[noinline]
func read_one (xs: #[Header]) -> (i: U32): U32 =>
  if i < xs.length:
    return xs[i].c
  return 0

#kernel func run (n: U32): U32 =>
  let xs: #[Header] = #[
    $Header { a: i + 1, b: i + 2, c: i + 3, d: i + 4 }
    | i <- 0..8u32
  ]
  return read_sum xs n + read_one xs n * 100
""")
        sum_body = emitted_body(wat, "read_sum")
        self.assertNotIn("i32x4.extract_lane", sum_body, sum_body)
        self.assertNotIn("v128", sum_body, sum_body)
        self.assertIn("i32.load", sum_body, sum_body)
        self.assertNotIn("i32x4.extract_lane", wat, wat)
        self.assertNotIn("v128.load", wat, wat)
        # i=2: a=3, b=4, c=5, d=6 -> 3 + 12 + 25 + 42 + 500 = 582
        self.expect("run", [2], [582])
        # i=0: a=1, b=2, c=3, d=4 -> 1 + 6 + 15 + 28 + 300 = 350
        self.expect("run", [0], [350])
        # out of bounds -> 0
        self.expect("run", [9], [0])

    def test_preserves_vector_copy(self):
        wat = self.build("""
type Quad is data = $Quad { a: U32, b: U32, c: U32, d: U32 }

@[noinline]
func copy_quad (xs: #[Quad]) -> (out: own #[Quad]) -> (i: U32): #[Quad] =>
  if i < xs.length and i < out.length:
    out[i] := xs[i]
  return out

#kernel func run (n: U32): U32 =>
  let xs: #[Quad] = #[$Quad { a: 10, b: 20, c: 30, d: 40 }, $Quad { a: 5, b: 6, c: 7, d: 8 }]
  let out: #[Quad] = #[$Quad { a: 0, b: 0, c: 0, d: 0 }, $Quad { a: 0, b: 0, c: 0, d: 0 }]
  out := copy_quad xs self n
  let q = if n < out.length then out[n] else $Quad { a: 0, b: 0, c: 0, d: 0 }
  return q.a + q.b + q.c + q.d
""")
        copy_body = emitted_body(wat, "copy_quad")
        self.assertIn("v128.load", copy_body, copy_body)
        self.assertIn("v128.store", copy_body, copy_body)
        self.expect("run", [0], [100])
        self.expect("run", [1], [26])


if __name__ == "__main__":
    unittest.main()
