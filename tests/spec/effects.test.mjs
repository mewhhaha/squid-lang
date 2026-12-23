import { example, staticError } from './harness.mjs'

example('§9.7 A shared row tail can specialize to a pure callback', `
func invoke (f: U32 -> U32 ! { | e }) -> (n: U32): U32 ! { | e } =>
  return use f n
io run (n: U32): U32 => invoke (func x => x + 1) n
`, [1, 2, 3, 4, 8])

example('§9.7 A previously bound effect result is pure in a condition', `
type Tick is effect = { read: U32 -> U32 }
const observe: Tick = handler:
  func read x => x
func pick (n: U32): U32 ! {Tick} =>
  use seen <- Tick.read n
  if seen == 0: return 1
  return seen
io run (n: U32): U32 => (pick.handle observe).run n
`, [1, 1, 2, 3, 7])

example('§9.7 An effect annotation does not mark a tail call', `
type Tick is effect = { next: U32 -> U32 }
func walk (n: U32): U32 ! {Tick} => Tick.next n
io run (n: U32): U32 =>
  let h: Tick = handler:
    func next x => x + 7
  return (walk.handle h).run n
`, staticError, [7, 8, 9, 10, 14])

example('§9.7 A marked tail call delegates to its installed handler', `
type Tick is effect = { next: U32 -> U32 }
func walk (n: U32): U32 ! {Tick} => return use Tick.next n
io run (n: U32): U32 =>
  let h: Tick = handler:
    func next x => x + 7
  return (walk.handle h).run n
`, [7, 8, 9, 10, 14])

// Hundreds record the call order. The last two digits record the result.
function observe(body) {
  return `
type Tick is effect = { read: U32 -> U32 }

const observer: Tick = handler run:
  let hits = 0u32
  func read x =>
    hits := self * 10 + x
    return x
  try:
    use value <- run ()
    return 100 * hits + value

func walk (n: U32): U32 ! {Tick} =>
  ${body}

io run (n: U32): U32 => (walk.handle observer).run n
`
}

example('§9.7 Strict calls run in written order',
  observe(`use a <- Tick.read 1
  use b <- Tick.read 2
  return a * 10 + b`), 1212)

example('§9.7 Return use covers both operands in order',
  observe('return use (Tick.read 1) * 10 + (Tick.read 2)'), 1212)

example('§9.7 An ordinary return cannot perform unmarked operations',
  observe('return (Tick.read 1) * 10 + (Tick.read 2)'), staticError, 1212)

example('§9.7 A let initializer cannot perform unmarked operations',
  observe(`let result = (Tick.read 1) * 10 + (Tick.read 2)
  return result`), 'let_effect')

example('§9.7 A case subject must be pure',
  observe(`return case Tick.read 1 of
    1 => 7
    _ => 3`), staticError, 107)

example('§9.7 A condition must be pure',
  observe(`if Tick.read 1 == 1: return 7
  return 3`), staticError, 107)

example('§9.7 A range bound must be pure',
  observe(`for _ in 0..(Tick.read 1):
    return 7
  return 3`), staticError, 107)

function adapt(body) {
  return `
func double (x: U32): U32 => x * 2
io run (n: U32): U32 =>
  let v = do double:
    ${body}
  return v
`
}

example('§9.7 Ordinary return bypasses the adapter',
  adapt('return 4'), 4)

example('§9.7 An ordinary binding bypasses the adapter',
  adapt(`let t = 4
    return t`), 4)

example('§9.7 Return use adapts the result once',
  adapt('return use 4'), 8)

example('§9.7 A strict use adapts before binding',
  adapt(`use t <- 4
    return t`), 8)

example('§9.7 A discarded operand does not adapt the following return',
  adapt(`use 4
    return 3`), 3)

example('§9.7 A nested do establishes its own adapter scope',
  adapt(`return do:
      use t <- 4
      return t`), 4)

example('§9.7 A case adapter can move an owned payload or exit the caller', `
type Outcome a is data = $Yes a | $No

@[inline]
func Outcome.try (input: own (Outcome #[U32])): #[U32] =>
  case input of
    $Yes xs => xs
    $No =>
      return[do] $No

func append (v: own (Outcome #[U32])): Outcome #[U32] => do try:
  use xs <- v
  return $Yes (xs.push 9)

io run (n: U32): U32 => case append (if n == 0 then $No else $Yes #[n]) of
  $Yes xs => xs.length
  $No => 0
`, [0, 2, 2, 2, 2])

example('§9.7 An equivalent let-else adapter preserves the same transfer', `
type Outcome a is data = $Yes a | $No

@[inline]
func Outcome.try (input: own (Outcome #[U32])): #[U32] =>
  let $Yes xs = input else: return[do] $No
  return xs

func append (v: own (Outcome #[U32])): Outcome #[U32] => do try:
  use xs <- v
  return $Yes (xs.push 9)

io run (n: U32): U32 => case append (if n == 0 then $No else $Yes #[n]) of
  $Yes xs => xs.length
  $No => 0
`, [0, 2, 2, 2, 2], { stage: 'check-project', code: 'type_mismatch' })

function batch(bindings) {
  return `
func pair (n: U32): Maybe (U32, U32) => if n == 0 then $Nothing else $Just (n, n + 1)

func both (n: U32): Maybe U32 => do try:
  ${bindings}
  return $Just (x + y + u + v)

io run (n: U32): U32 => Maybe.unwrap_or 0 (both n)
`
}

example('§9.7 Strict adaptation precedes tuple unpacking',
  batch(`use (x, y) <- pair n
  use (u, v) <- pair (n + 10)`), [0, 26, 30, 34, 50])

example('§9.7 Named independent results can be unpacked after the batch',
  batch(`use first <~ pair n
  use second <~ pair (n + 10)
  let (x, y) = first
  let (u, v) = second`), [0, 26, 30, 34, 50])

example('§9.7 Demanding the first result early preserves the values',
  batch(`use first <~ pair n
  let (x, y) = first
  use second <~ pair (n + 10)
  let (u, v) = second`), [0, 26, 30, 34, 50])
