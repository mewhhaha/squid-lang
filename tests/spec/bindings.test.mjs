import { example, staticError } from './harness.mjs'

example('§9.1 An initializer cannot reuse the same local name', `
io run (n: U32): U32 =>
  let x = n
  let x = x + 1
  return x
`, staticError, [1, 2, 3, 4, 8])

example('§9.1 A constant initializer cannot reuse a local name', `
io run (n: U32): U32 =>
  let x = n
  let x = 9u32
  return x
`, staticError, 9)

example('§9.1 A parameter is already bound', `
io run (n: U32): U32 =>
  let n = n + 4
  return n
`, staticError, [4, 5, 6, 7, 11])

example('§9.1 A nested suite still sees its enclosing local', `
io run (n: U32): U32 =>
  let x = n
  if n > 0:
    let x = n + 1
    let _ = x
  return x
`, staticError, [0, 1, 2, 3, 7])

example('§9.1 Capturing a local does not free its name', `
io run (n: U32): U32 =>
  let x = n
  let old = func () => x
  let x = x + 1
  return old () * 100 + x
`, staticError, [1, 102, 203, 304, 708])

example('§9.1 A branch cannot introduce a second counter', `
io run (n: U32): U32 =>
  let counter = 0u32
  if n > 0:
    let counter = n
    let _ = counter
  return counter
`, staticError, 0)

example('§9.1 An if let pattern cannot reuse a visible name', `
io run (n: U32): U32 =>
  let x = n
  if let $Just x = $Just (n + 1):
    return x
  return x
`, staticError, [1, 2, 3, 4, 8])

example('§9.1 A while let pattern cannot reuse a visible name', `
io run (n: U32): U32 =>
  let x = n
  while let $Just x = $Just (n + 1):
    return x
  return x
`, staticError, [1, 2, 3, 4, 8])

example('§9.1 A new slot in a tuple rebinding cannot reuse a visible name', `
io run (n: U32): U32 =>
  let x = n
  let y = 0u32
  (y, let x) := (1, n + 2)
  return x + y
`, staticError, [3, 4, 5, 6, 10])

example('§9.1 A branch can advance its existing counter', `
io run (n: U32): U32 =>
  let counter = 0u32
  if n > 0:
    counter := n
    let _ = counter
  return counter
`, [0, 1, 2, 3, 7])

example('§9.1 A closure keeps its value through a rebind', `
io run (n: U32): U32 =>
  let x = n
  let old = func () => x
  x := self + 1
  return old () * 100 + x
`, [1, 102, 203, 304, 708])

example('§9.1 A pattern cannot bind one name twice', `
io run (n: U32): U32 =>
  let (x, x) = (n, 1)
  return x
`, 'duplicate_pattern_binding')

example('§9.2 Simultaneous updates see the old values', `
io run (n: U32): U32 =>
  let x = 7u32
  let y = 10u32
  (x, y) := (y, x)
  return 100 * x + y
`, 1007)

example('§9.2 Disjoint fields can trade places', `
io run (n: U32): U32 =>
  let pair = { a: 10u32, b: n }
  (pair.a, pair.b) := (pair.b, pair.a)
  return 100 * pair.a + pair.b
`, [10, 110, 210, 310, 710])

example('§9.2 Multiple targets cannot supply self', `
io run (n: U32): U32 =>
  let x = n
  let y = 10u32
  (x, y) := (y, self)
  return 100 * x + y
`, 'unknown_value')

example('§9.2 Indexed targets are excluded from tuple updates', `
io run (n: U32): U32 =>
  let xs = #[10u32, 20]
  (xs[0], xs[1]) := (xs[1], xs[0])
  return xs.at 1
`, 'GPU_FRONTEND_SYNTAX_ERROR')

example('§9.2 Two slots cannot update the same target', `
io run (n: U32): U32 =>
  let a = n
  (a, a) := (a, 1)
  return a
`, 'duplicate_pattern_binding')

example('§9.2 The only existing slot supplies self', `
import * as deque from "std/deque"
io run (n: U32): U32 =>
  let q: deque.Deque U32 = deque.empty ()
  q := self.push_back n
  let sum = 0u32
  for ever:
    (q, let popped) := self.pop_front
    let $Just value = popped else: break
    sum := self + value
  return sum + q.length
`, [0, 1, 2, 3, 7])

example('§9.2 The explicit queue expansion preserves the result', `
import * as deque from "std/deque"
io run (n: U32): U32 =>
  let q: deque.Deque U32 = deque.empty ()
  q := self.push_back n
  let sum = 0u32
  for ever:
    let (next, popped) = q.pop_front
    q := next
    let $Just value = popped else: break
    sum := self + value
  return sum + q.length
`, [0, 1, 2, 3, 7])

example('§9.2 A failed subsequent match retains the installed successor', `
func advance (n: U32): (U32, Maybe U32) =>
  if n == 0: return (99, $Nothing)
  return (n - 1, $Just n)
io run (n: U32): U32 =>
  let k = n
  let sum = 0u32
  for ever:
    (k, let item) := advance self
    let $Just x = item else: break
    sum := self + x
  return 100 * sum + k
`, [99, 199, 399, 699, 2899])
