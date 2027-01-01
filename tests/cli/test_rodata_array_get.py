"""Checked Array.get on immutable .rodata constant arrays avoids heap materialization."""

from pathlib import Path
import subprocess
import tempfile
import unittest

from support import COMPILER, ROOT, cli
from test_wave28_streams_guards import emitted_body


SOURCE = """
const small_u8: #[U8] = #[10u8, 20u8, 30u8, 40u8]
const words: #[U32] = #[100u32, 200u32, 300u32]
const empty_u8: #[U8] = #[]
const full_u8: #[U8] = #[
  0u8, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15,
  16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31,
  32, 33, 34, 35, 36, 37, 38, 39, 40, 41, 42, 43, 44, 45, 46, 47,
  48, 49, 50, 51, 52, 53, 54, 55, 56, 57, 58, 59, 60, 61, 62, 63,
  64, 65, 66, 67, 68, 69, 70, 71, 72, 73, 74, 75, 76, 77, 78, 79,
  80, 81, 82, 83, 84, 85, 86, 87, 88, 89, 90, 91, 92, 93, 94, 95,
  96, 97, 98, 99, 100, 101, 102, 103, 104, 105, 106, 107, 108, 109, 110, 111,
  112, 113, 114, 115, 116, 117, 118, 119, 120, 121, 122, 123, 124, 125, 126, 127,
  128, 129, 130, 131, 132, 133, 134, 135, 136, 137, 138, 139, 140, 141, 142, 143,
  144, 145, 146, 147, 148, 149, 150, 151, 152, 153, 154, 155, 156, 157, 158, 159,
  160, 161, 162, 163, 164, 165, 166, 167, 168, 169, 170, 171, 172, 173, 174, 175,
  176, 177, 178, 179, 180, 181, 182, 183, 184, 185, 186, 187, 188, 189, 190, 191,
  192, 193, 194, 195, 196, 197, 198, 199, 200, 201, 202, 203, 204, 205, 206, 207,
  208, 209, 210, 211, 212, 213, 214, 215, 216, 217, 218, 219, 220, 221, 222, 223,
  224, 225, 226, 227, 228, 229, 230, 231, 232, 233, 234, 235, 236, 237, 238, 239,
  240, 241, 242, 243, 244, 245, 246, 247, 248, 249, 250, 251, 252, 253, 254, 255
]

func custom_get (xs: #[U32]) -> (i: U32): Maybe U32 =>
  if xs.length > i then $Just xs[i] else $Nothing

func poly_get (xs: #[a]) -> (i: U32): Maybe a =>
  if xs.length > i then $Just xs[i] else $Nothing

func stmt_get (xs: #[U32]) -> (i: U32): Maybe U32 =>
  if i < xs.length:
    return $Just xs[i]
  else:
    return $Nothing

type Tick is effect = { bump: Unit -> U32 }

@[noinline]
func read_u8 (i: U32): U32 =>
  (small_u8.get i |> Maybe.unwrap_or 99u8).to_u32

@[noinline]
func read_word (i: U32): U32 =>
  Array.get words i |> Maybe.unwrap_or 777u32

@[noinline]
func read_custom (i: U32): U32 =>
  custom_get words i |> Maybe.unwrap_or 888u32

@[noinline]
func read_poly (i: U32): U32 =>
  poly_get words i |> Maybe.unwrap_or 666u32

@[noinline]
func read_stmt (i: U32): U32 =>
  stmt_get words i |> Maybe.unwrap_or 555u32

@[noinline]
func read_consts (): U32 =>
  let a = (small_u8.get 2 |> Maybe.unwrap_or 0u8).to_u32
  let b = (small_u8.get 9 |> Maybe.unwrap_or 5u8).to_u32
  let c = (empty_u8.get 0 |> Maybe.unwrap_or 7u8).to_u32
  return a * 100 + b * 10 + c

@[noinline]
func read_full_u8 (b: U8): U32 =>
  (full_u8.get b.to_u32 |> Maybe.unwrap_or 0u8).to_u32

@[noinline]
func read_effect_index (start: U32): U32 =>
  let h: Tick = handler run:
    let count = 0u32
    func bump () =>
      count := self + 1
      return start + count
    try:
      use value <- run ()
      return value.to_u32 * 10 + count
  return @handle h (func () =>
    use idx <- Tick.bump ()
    return empty_u8.get idx |> Maybe.unwrap_or 42u8)

type Color is data = $Red | $Green | $Blue
const palette: #[Color] = #[$Red, $Green, $Blue]

@[noinline]
func read_color (i: U32): U32 =>
  case palette.get i of
    $Just $Red => 1
    $Just $Green => 2
    $Just $Blue => 3
    $Nothing => 0

@[noinline]
func read_diverge (ok: U32): U32 =>
  let v = small_u8.get (if ok != 0 then 1u32 else @panic "boom") |> Maybe.unwrap_or 99u8
  return v.to_u32

io run_u8 (i: U32): U32 => read_u8 i
io run_word (i: U32): U32 => read_word i
io run_custom (i: U32): U32 => read_custom i
io run_poly (i: U32): U32 => read_poly i
io run_stmt (i: U32): U32 => read_stmt i
io run_consts (_: U32): U32 => read_consts ()
io run_full (i: U32): U32 => read_full_u8 i.to_u8
io run_effect (i: U32): U32 => read_effect_index i
io run_color (i: U32): U32 => read_color i
io run_diverge (ok: U32): U32 => read_diverge ok
"""


class RodataArrayGetTest(unittest.TestCase):
    def build(self, source, extra_flags=()):
        work = Path(self.enterContext(tempfile.TemporaryDirectory()))
        entry = work / "entry.sq"
        entry.write_text(source)
        self.module = work / "out.wasm"
        outputs = []
        for workers in (1, 4):
            result = subprocess.run(
                [COMPILER, "build-project", entry, self.module, "--std-root", ROOT / "std",
                 "--prelude", ROOT / "std/prelude.sq",
                 "--frontend-workers", str(workers), "--semantic-workers", str(workers),
                 *extra_flags],
                capture_output=True, text=True, timeout=60,
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            outputs.append(self.module.read_bytes())
        self.assertEqual(*outputs)
        return subprocess.check_output(["wasm2wat", "--enable-all", self.module],
                                       text=True, timeout=30)

    def expect(self, entry, arg, expected):
        self.assertEqual(cli("run", self.module, entry, str(arg)), str(expected))

    def test_rodata_array_get_skips_heap_materialization(self):
        for flags in ((), ("--memory64",)):
            with self.subTest(flags=flags):
                wat = self.build(SOURCE, flags)
                for name in ("read_u8", "read_word", "read_custom", "read_poly", "read_stmt", "read_consts", "read_full_u8", "read_color"):
                    body = emitted_body(wat, name)
                    self.assertNotIn("pool.", body, f"{name} materialized a heap global:\n{body}")
                    self.assertNotIn("call $runtime.open_array", body, f"{name} opened an array:\n{body}")
                self.assertNotIn("pool.small_u8", wat)
                self.assertNotIn("pool.words", wat)
                self.assertNotIn("pool.full_u8", wat)
                self.assertNotIn("pool.palette", wat)
                self.expect("run_u8", 0, 10)
                self.expect("run_u8", 3, 40)
                self.expect("run_u8", 4, 99)
                self.expect("run_u8", 1000, 99)
                self.expect("run_word", 0, 100)
                self.expect("run_word", 2, 300)
                self.expect("run_word", 3, 777)
                self.expect("run_custom", 1, 200)
                self.expect("run_custom", 5, 888)
                self.expect("run_poly", 2, 300)
                self.expect("run_poly", 3, 666)
                self.expect("run_stmt", 0, 100)
                self.expect("run_stmt", 4, 555)
                self.expect("run_consts", 0, 3057)
                self.expect("run_full", 0, 0)
                self.expect("run_full", 255, 255)
                self.expect("run_effect", 10, 421)
                self.expect("run_color", 0, 1)
                self.expect("run_color", 2, 3)
                self.expect("run_color", 3, 0)
                self.expect("run_diverge", 1, 20)
                cli("run", self.module, "run_diverge", "0", status=3)


if __name__ == "__main__":
    unittest.main()
