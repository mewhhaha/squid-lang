import { example } from './harness.mjs'

example('X-1 A refutable slot can terminate a queue drain', `
import * as deque from "std/deque"
io run (n: U32): U32 =>
  let q: deque.Deque U32 = deque.empty ()
  q := self.push_back n
  let sum = 0u32
  for ever:
    (q, let $Just value) := self.pop_front else: break
    sum := self + value
  return sum + q.length
`, [0, 1, 2, 3, 7])

example('X-1 A failing slot still installs the successor', `
func advance (n: U32): (U32, Maybe U32) =>
  if n == 0: return (99, $Nothing)
  return (n - 1, $Just n)
io run (n: U32): U32 =>
  let k = n
  let sum = 0u32
  for ever:
    (k, let $Just x) := advance self else: break
    sum := self + x
  return 100 * sum + k
`, [99, 199, 399, 699, 2899])

example('X-2 Deferred tuple unpacking preserves adaptation', `
func pair (n: U32): Maybe (U32, U32) => if n == 0 then $Nothing else $Just (n, n + 1)

func both (n: U32): Maybe U32 => do try:
  use (x, y) <~ pair n
  use (u, v) <~ pair (n + 10)
  return $Just (x + y + u + v)

io run (n: U32): U32 => Maybe.unwrap_or 0 (both n)
`, [0, 26, 30, 34, 50])
