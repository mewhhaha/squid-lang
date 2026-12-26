import { example } from './harness.mjs'

example('§9.1 An initializer cannot reuse the same local name', `
io run (n: U32): U32 =>
  let x = n
  let x = x + 1
  return x
`, 'reused_name')

example('§9.1 A constant initializer cannot reuse a local name', `
io run (n: U32): U32 =>
  let x = n
  let x = 9u32
  return x
`, 'reused_name')

example('§9.1 A parameter is already bound', `
io run (n: U32): U32 =>
  let n = n + 4
  return n
`, 'reused_name')

example('§9.1 A nested suite still sees its enclosing local', `
io run (n: U32): U32 =>
  let x = n
  if n > 0:
    let x = n + 1
    let _ = x
  return x
`, 'reused_name')

example('§9.1 Capturing a local does not free its name', `
io run (n: U32): U32 =>
  let x = n
  let old = func () => x
  let x = x + 1
  return old () * 100 + x
`, 'reused_name')

example('§9.1 A branch cannot introduce a second counter', `
io run (n: U32): U32 =>
  let counter = 0u32
  if n > 0:
    let counter = n
    let _ = counter
  return counter
`, 'reused_name')

example('§9.1 An if let pattern cannot reuse a visible name', `
io run (n: U32): U32 =>
  let x = n
  if let $Just x = $Just (n + 1):
    return x
  return x
`, 'reused_name')

example('§9.1 A while let pattern cannot reuse a visible name', `
io run (n: U32): U32 =>
  let x = n
  while let $Just x = $Just (n + 1):
    return x
  return x
`, 'reused_name')

example('§9.1 A new slot in a tuple rebinding cannot reuse a visible name', `
io run (n: U32): U32 =>
  let x = n
  let y = 0u32
  (y, let x) := (1, n + 2)
  return x + y
`, 'reused_name')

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

const initializer = (body, result = 'x') => `
io run (n: U32): U32 =>
  let x = 1u32
  let xs = #[1u32, 2]
  let answer = do:
    ${body}
    return ${result}
  return answer
`

// No following read, no special case for dead code, no dependence on lowering.
for (const source of ['0..2', 'xs', 'xs.iter', '(0..4).step 2', '[i | i <- xs]']) {
  example(`§9.1 A let cannot carry a captured counter through ${source}`,
    initializer(`for i in ${source}:
      x := self + 1`), 'let_capture')
  example(`§9.1 A let can carry a private counter through ${source}`,
    initializer(`let count = x
    for i in ${source}:
      count := self + 1`, 'count'), 3)
}

for (const [name, body] of [
  ['a parameter', 'n := 2'],
  ['a scalar', 'x := self + n'],
  ['an unreachable write', 'if false: x := n'],
  ['a tuple slot', '(x, let other) := (n, 2u32)'],
  ['an array element', 'xs[0] := 9'],
  ['an in-place traversal', 'for v := in xs: v := self + 1'],
  ['a nested statement', 'do:\n      xs[0] := n'],
  ['a nested use', 'use _ <- @storage.pop xs'],
  ['an early exit', 'if n > 0:\n      xs[0] := n\n      return[run] n'],
]) {
  example(`§9.1 An initializer cannot write through ${name}`, initializer(body), 'let_capture')
}

for (const op of ['pop xs', 'swap xs 0 1', 'push xs n', 'reserve xs n',
                  'extend xs #[n]', 'truncate xs 1']) {
  example(`§9.1 Discarding @storage.${op} still writes`, `
io run (n: U32): U32 =>
  let xs = #[1u32, 2]
  let _ = @storage.${op}
  return 7u32
`, 'let_capture')
}

example('§9.1 A dotted place belongs to its root', `
io run (n: U32): U32 =>
  let r = { rows: #[#[n]] }
  let x = @storage.pop r.rows[0]
  return x
`, 'let_capture')

example('§9.1 Each nested let protects its own captures', `
io run (n: U32): U32 =>
  let k = do:
    let x = n
    let d = do:
      x := self + 1
      return x
    return d
  return k
`, 'let_capture')

example('§9.1 A completed let restores the surrounding scope', `
io run (n: U32): U32 =>
  let result = do:
    let x = 10u32
    let step = x + 1
    x := self + step
    return x
  return result
`, 21)

example('§9.1 Strict use orders two pops', `
io run (n: U32): U32 =>
  let xs = #[1u32, 2]
  use a <- @storage.pop xs
  use b <- @storage.pop xs
  return a * 10 + b
`, 21)

example('§9.1 An owned parameter permits storage reuse', `
func append (xs: own #[U32]): #[U32] =>
  xs := self.push 3
  return xs
io run (n: U32): U32 =>
  let xs = #[n]
  let ys = append xs
  return ys.length
`, 2)

example('§9.1 A field in a tuple assignment is still an outer write', `
io run (n: U32): U32 =>
  let r = { x: n, y: 1u32 }
  let d = do:
    (r.x, r.y) := (r.y, r.x)
    return r.x
  return d
`, 'let_capture')

example('§9.1 A region cannot mutate its initializer’s input', `
io run (n: U32): U32 =>
  let xs = #[n]
  let d = region:
    xs[0] := 9
    return xs.at 0
  return d
`, 'let_capture')

example('§9.1 A field builder cannot carry an outer binding through let', `
io run (n: U32): U32 =>
  let index = 0u32
  let pair: { x: U32, y: U32 } = #for f in #fields { x: U32, y: U32 }:
    index := self + 1
    return index
  return pair.y
`, 'let_capture')

example('§9.1 Explicitly ordered field builders can carry state', `
io run (n: U32): U32 =>
  let index = 0u32
  use pair: { x: U32, y: U32 } <- #for f in #fields { x: U32, y: U32 }:
    index := self + 1
    return index
  return pair.x * 10 + pair.y
`, 12)

example('§9.1 The fallback is outside its own initializer', `
io run (n: U32): U32 =>
  let x = 1u32
  let empty: Maybe U32 = $Nothing
  let $Just v = empty else:
    x := self + 1
    return x
  return v
`, 2)

example('§9.1 An initializer in a handler cannot update the shared cell', `
type Ask is effect = { ask: U32 -> U32 }
const counted: Ask = handler:
  let calls = 0u32
  func ask start =>
    let d = do:
      calls := self + 1
      return calls
    return start + d
io run (n: U32): U32 => n
`, 'let_capture')

example('§9.1 SIMD stores write the original array', `
io run (n: U32): U32 =>
  let xs: #[U32] = #[1, 2, 3, 4]
  let _ = @simd.store xs 0 (n, 2, 3, 4)
  return 7u32
`, 'let_capture')

for (const read of ['@storage.read', '@array.get']) {
  example(`§9.1 A projection with ${read} still refers to the captured root`, `
io run (n: U32): U32 =>
  let rows = #[#[n]]
  let x = @storage.pop (${read} rows 0)
  return x
`, 'let_capture')
}

example('§9.1 A private copy leaves the input intact', `
io run (n: U32): U32 =>
  let xs = #[1u32]
  let d = do:
    let mine = @copy xs
    mine[0] := 9
    return mine.at 0
  return d * 10 + xs.at 0
`, 91)

example('§9.1 A local alias cannot mutate a live input', `
io run (n: U32): U32 =>
  let xs = #[n]
  let d = do:
    let alias = xs
    use _ <- @storage.pop alias
    return n
  return d + xs.length
`, 'aliased_update')

example('§9.1 Ordered handler operations share their updates', `
type Ask is effect = { ask: U32 -> U32 }
const counted: Ask = handler:
  let calls = #[1u32]
  func ask start =>
    use d <- do:
      calls[0] := self + 1
      return start
    return calls.at 0 + d
func asked (start: U32): U32 ! { Ask } =>
  use r <- Ask.ask start
  use s <- Ask.ask r
  return s
io run (n: U32): U32 => return (asked.handle counted).run n
`, [5, 6, 7, 8, 12])
