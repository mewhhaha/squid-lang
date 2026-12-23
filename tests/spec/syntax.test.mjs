import { example } from './harness.mjs'

example('§3.6 Subtraction after an operand is independent of spaces', `
io attached (): I32 => 7 -1
io adjacent (): I32 => 7-1
io separated (): I32 => 7 - 1
func twice (x: I32): I32 => x * 2
io explicit (): Bool => twice (-1) == -2
`, { attached: 6, adjacent: 6, separated: 6, explicit: 1 })

example('§3.6 A grouped negative floating literal supplies one argument', `
func twice (x: F32): F32 => x * 2.0
io explicit (): Bool => twice (-1.0) == -2.0
`, { explicit: 1 })

example('§3.6 A space before minus does not start a negative argument', `
func twice (x: F32): F32 => x * 2.0
io attached (): F32 => twice -1.0
`, 'missing_associated')

example('§3.6 An attached borrow and bitwise AND can coexist', `
func size (x: &[U32]): U32 => x.length
io view (): U32 =>
  let xs = #[1, 2, 3]
  return size &xs[..]
io bits (): U32 =>
  let xs = 3
  return 6&xs
`, { view: 3, bits: 2 })

example('§5.1 Inferred parameters curry', `
func add x -> y => x + y
io run (n: U32): U32 => add 3 n
`, [3, 4, 5, 6, 10])

example('§5.1 Annotating a curried function preserves application', `
func add (x: U32) -> (y: U32): U32 => x + y
io run (n: U32): U32 => add 3 n
`, [3, 4, 5, 6, 10])

example('§5.1 A one-line expression supplies the result', `
func twice (x: U32): U32 => x * 2
io run (n: U32): U32 => twice n
`, [0, 2, 4, 6, 14])

example('§5.1 A one-line explicit return supplies the same result', `
func twice (x: U32): U32 => return x * 2
io run (n: U32): U32 => twice n
`, [0, 2, 4, 6, 14])

example('§5.1 A tuple takes one slot and a curried call takes two', `
func pair ((x, y): (U32, U32)): U32 => 10 * x + y
func step (x: U32) -> (y: U32): U32 => 10 * x + y
io tuple (n: U32): U32 => pair(n, 2)
io curried (n: U32): U32 => step n 2
`, { tuple: [2, 12, 22, 32, 72], curried: [2, 12, 22, 32, 72] })

example('§5.1 Adjacent parentheses cannot spread a tuple across curried inputs', `
func pair ((x, y): (U32, U32)): U32 => 10 * x + y
func step (x: U32) -> (y: U32): U32 => 10 * x + y
io tuple (n: U32): U32 => pair(n, 2)
io curried (n: U32): U32 => step(n, 2)
`, 'type_mismatch')

example('§5.1 A typed map can infer the result of a member call', `
import * as map from "std/map"

io run (n: U32): U32 =>
  let scores: map.Map [U32, U32] = map.empty ()
  scores := self.insert 0 n
  let $Just score = scores.get 0 else: return 99
  return score
`, [0, 1, 2, 3, 7])

example('§5.1 Inference cannot supply an undeclared name', `
io run (n: U32): U32 => missing n
`, 'unknown_value')

example('§8.1 Application, pipes and backticks follow lexical precedence', `
func twice (x: U32): U32 => x * 2
func inc (x: U32): U32 => x + 1
func plus (x: U32) -> (y: U32): U32 => x + y
io dollar (): U32 => twice $ 3 |> inc
io pipe (): U32 => (twice $ 3) |> inc
io named (): U32 => 2 * 3 \`plus\` 4
`, { dollar: 8, pipe: 7, named: 14 })

example('§8.1 Conflicting associativity requires parentheses', `
func twice (x: U32): U32 => x * 2
func inc (x: U32): U32 => x + 1
io ambiguous (): U32 => twice <| 3 |> inc
`, 'operator_associativity')

example('§8.1 Ordinary application binds tighter than a pipe', `
func inc (x: U32): U32 => x + 1
io run (n: U32): U32 =>
  let square = func x => x * x
  return inc n |> square
`, [1, 4, 9, 16, 64])

example('§8.4 Layout selects which expression receives the member', `
func inc (x: U32): U32 => x + 1
func apply (f: U32 -> U32) -> (x: U32): U32 => f x
io attached (): U32 => inc 7u32.count_ones
io broken (): U32 =>
  return inc 7u32
    .count_ones
io explicit (): U32 => (inc 7u32).count_ones
io selector (): U32 => apply .count_ones 7
`, { attached: 4, broken: 1, explicit: 1, selector: 3 })

example('§8.4 Parentheses preserve the receiver across a formatting change', `
func inc (x: U32): U32 => x + 1
io first (): U32 => inc (7u32.count_ones)
io second (): U32 => (inc 7u32).count_ones
`, { first: 4, second: 1 })

example('§8.4 A continued member binds before addition', `
io run (n: U32): U32 =>
  let t = n + 3u32
    .count_ones
  return t
`, [2, 3, 4, 5, 9])

example('§8.4 Grouping a sum changes the receiver', `
func inc (x: U32): U32 => x + 1
io addition (): U32 =>
  return 1u32 + 7u32
    .count_ones
io grouped (): U32 =>
  return (1u32 + 7u32)
    .count_ones
io isolate (): U32 =>
  return inc (7u32
    .count_ones)
`, { addition: 4, grouped: 1, isolate: 4 })

example('§8.4 A line-leading selector continues the callee', `
func apply (f: U32 -> U32) -> (x: U32): U32 => f x
io applydot (): U32 =>
  return apply
    .count_ones 7
`, 'missing_member')

example('§8.4 Group a selector to pass it on a separate line', `
func apply (f: U32 -> U32) -> (x: U32): U32 => f x
io applydot (): U32 =>
  return apply
    (.count_ones) 7
`, { applydot: 3 })
