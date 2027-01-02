"""Parallel post-emit Wasm cleanup matches single-worker output byte-for-byte."""

from pathlib import Path
import subprocess
import tempfile
import unittest

from support import cli

# Must exceed cleanup_parallel.goose thresholds (64 functions, 262144 code bytes)
# even after pruning and --trust-owners so both Stage 1 (given + unused) and
# Stage 2 (remembered + sure + unread) run in parallel.
MIN_PARALLEL_FUNCS = 64
MIN_PARALLEL_CODE_BYTES = 262144
NUM_WORKERS = 80
STEPS_PER_WORKER = 48


def read_wasm_code_section(data: bytes) -> tuple[int, int]:
    """Return (function_count, total_body_bytes) from a Wasm binary's Code section."""
    pos = 8  # magic + version

    def uleb() -> int:
        nonlocal pos
        value = 0
        shift = 0
        while True:
            b = data[pos]
            pos += 1
            value |= (b & 0x7F) << shift
            if not (b & 0x80):
                return value
            shift += 7

    while pos < len(data):
        section_id = data[pos]
        pos += 1
        section_size = uleb()
        section_end = pos + section_size
        if section_id == 10:  # Code section
            count = uleb()
            total = 0
            for _ in range(count):
                body_len = uleb()
                total += body_len
                pos += body_len
            return count, total
        pos = section_end
    return 0, 0


def generate_source() -> str:
    """Build a multi-pass Squid program exercising given, unused, remembered, sure, and unread."""
    lines = [
        # Rewritten callers on different shards must see the same inlined bodies.
        "type Scale is effect = { apply: U32 -> U32 }",
        "",
        "@[noinline]",
        "func scaled (n: U32): U32 ! { Scale } =>",
        "  use a <- Scale.apply n",
        "  use b <- Scale.apply (n + 1u32)",
        "  return a + b",
        "",
        "io exercise_effect (n: U32): U32 =>",
        "  let h: Scale = handler run:",
        "    func apply x => return x * n",
        "    try:",
        "      return use run ()",
        "  return @handle h (func () => return use scaled n)",
        "",
        "type Carry is data = $Carry { a: U32, b: U32, dead: U32 }",
        "",
        "@[noinline]",
        "func pair_drop (x: U32) -> (unused_tag: U32) -> (y: U32): (U32, U32, U32) =>",
        "  let kept = x * 3u32 + y",
        "  let dropped = x ^ (y + 17u32)",
        "  return (kept, dropped, y + 5u32)",
        "",
        "@[noinline]",
        "func unread_chain (n: U32) -> (lost: U32) -> (k: U32): U32 =>",
        "  if k == 0u32: return n + 1u32",
        "  return unread_chain (n + k) (lost + 3u32) (k - 1u32)",
        "",
        "@[noinline]",
        "func read_view (v: &[U32]) -> (i: U32): U32 =>",
        "  let a = View.get v i |> Maybe.unwrap_or 1u32",
        "  let b = View.get v ((i + 1u32) % 4u32) |> Maybe.unwrap_or 2u32",
        "  return a + b",
        "",
        "@[noinline]",
        "func release_churn (x: U32): U32 =>",
        "  let tmp = #[x, x + 1u32, x + 2u32]",
        "  tmp := self.push (x + 3u32)",
        "  return tmp[0] + tmp[3]",
        "",
    ]

    for k in range(NUM_WORKERS):
        lines.extend([
            "@[noinline]",
            f"func work_{k} (v: &[U32]) -> (c: Carry) -> (dead_param: U32) -> (n: U32): U32 =>",
            f"  let acc = c.a + c.b + {k + 1}u32",
            "  let idx = n % 4u32",
            "  let (p0, _, p2) = pair_drop acc dead_param idx",
            "  acc := self + p0 + p2",
        ])
        for s in range(STEPS_PER_WORKER):
            mask = 1 << (s % 4)
            shift = (k + s) % 4
            lines.extend([
                f"  if ((n + {s}u32) & {mask}u32) != 0u32:",
                f"    acc := self + read_view v ((idx + {shift}u32) % 4u32) + {s + 1}u32",
                "  else:",
                f"    let (q0, _, _) = pair_drop acc (dead_param + {s}u32) {shift}u32",
                "    acc := self + q0",
            ])
        if k % 8 == 0:
            lines.append("  acc := self + release_churn (acc & 15u32)")
            lines.append("  acc := self + read_view v idx")
        else:
            lines.append("  acc := self + unread_chain (acc & 255u32) (dead_param + 1u32) 2u32")
        lines.append("  return acc")
        lines.append("")

    lines.extend([
        "io run (n: U32): U32 =>",
        "  let xs = #[n + 1u32, n + 3u32, n + 7u32, n + 11u32]",
        "  let v = &xs[..]",
        "  let acc = 0u32",
    ])
    for k in range(NUM_WORKERS):
        lines.append(
            f"  acc := self + work_{k} v ($Carry {{ a: n + {k}u32, b: acc & 31u32, dead: n * 9u32 }}) (n + {k}u32) (n + {k % 7}u32)"
        )
    lines.append("  return acc")
    return "\n".join(lines) + "\n"


def expected_run(n: int) -> int:
    """Reference Python oracle matching `run` in 32-bit unsigned arithmetic."""
    m = 0xFFFFFFFF
    xs = [(n + 1) & m, (n + 3) & m, (n + 7) & m, (n + 11) & m]

    def read_view(i: int) -> int:
        a = xs[i] if i < 4 else 1
        j = (i + 1) % 4
        b = xs[j] if j < 4 else 2
        return (a + b) & m

    def pair_drop(x: int, y: int) -> tuple[int, int]:
        return ((x * 3 + y) & m, (y + 5) & m)

    def unread_chain(val: int, k: int) -> int:
        while k != 0:
            val = (val + k) & m
            k -= 1
        return (val + 1) & m

    def release_churn(x: int) -> int:
        return (x + ((x + 3) & m)) & m

    acc = 0
    for k in range(NUM_WORKERS):
        ca = (n + k) & m
        cb = acc & 31
        wn = (n + (k % 7)) & m
        wacc = (ca + cb + k + 1) & m
        idx = wn % 4
        p0, p2 = pair_drop(wacc, idx)
        wacc = (wacc + p0 + p2) & m
        for s in range(STEPS_PER_WORKER):
            mask = 1 << (s % 4)
            shift = (k + s) % 4
            if ((wn + s) & mask) != 0:
                wacc = (wacc + read_view((idx + shift) % 4) + (s + 1)) & m
            else:
                q0, _ = pair_drop(wacc, shift)
                wacc = (wacc + q0) & m
        if k % 8 == 0:
            wacc = (wacc + release_churn(wacc & 15)) & m
            wacc = (wacc + read_view(idx)) & m
        else:
            wacc = (wacc + unread_chain(wacc & 255, 2)) & m
        acc = (acc + wacc) & m
    return acc


class ParallelCleanup(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.work = Path(directory.name)

    def test_parallel_cleanup_byte_identical_and_valid(self):
        source = self.work / "parallel_cleanup.sq"
        source.write_text(generate_source())

        for mode_name, extra in (("default", ()), ("trust_owners", ("--trust-owners",))):
            with self.subTest(mode=mode_name):
                w1 = self.work / f"cleanup_{mode_name}_w1.wasm"
                w4 = self.work / f"cleanup_{mode_name}_w4.wasm"
                cli("build", source, w1, "--no-cache", "--frontend-workers", "1", *extra)
                cli("build", source, w4, "--no-cache", "--frontend-workers", "4", *extra)

                b1 = w1.read_bytes()
                b4 = w4.read_bytes()
                self.assertEqual(b1, b4, f"{mode_name}: 4-worker cleanup diverged from 1-worker")

                func_count, code_bytes = read_wasm_code_section(b4)
                self.assertGreaterEqual(func_count, MIN_PARALLEL_FUNCS)
                self.assertGreaterEqual(code_bytes, MIN_PARALLEL_CODE_BYTES)

                subprocess.run(["wasm-validate", "--enable-all", w4], check=True, timeout=30)
                for n in (0, 5):
                    self.assertEqual(cli("run", w4, "run", str(n)), str(expected_run(n)))
                    self.assertEqual(cli("run", w4, "exercise_effect", str(n)), str((2 * n + 1) * n))


if __name__ == "__main__":
    unittest.main()
