import { example, staticError } from './harness.mjs'

example('§8.2 Traversal spends a named stream', `
func items (n: U32): [U32] => produce:
  yield n
io run (n: U32): U32 =>
  let s = items n
  let total = 0u32
  for item in s:
    total := self + item
  for item in s:
    total := self + item
  return total
`, 'spent_value')

example('§8.2 A producer emits each item once', `
func items (n: U32): [U32] => produce:
  yield n
  yield (n + 1)
io run (n: U32): U32 =>
  let total = 0u32
  for item in items n:
    total := self + item
  return total
`, [1, 3, 5, 7, 15])

example('§9.5 Element updates write back into the owner', `
io run (n: U32): U32 =>
  let xs = #[1u32, 2, 3]
  for x := in xs:
    x := self + n
  return xs.at 1
`, [2, 3, 4, 5, 9])

example('§9.5 A Unit suite returns explicitly', `
func noop (n: U32): Unit =>
  let _ = n
  return ()
io run (n: U32): U32 =>
  noop n
  return n
`, [0, 1, 2, 3, 7])

example('§9.5 A Unit function cannot fall through its suite', `
func check (v: U32): Unit =>
  let _ = v
io run (n: U32): U32 =>
  check n
  return n
`, 'function_return_required')

example('§9.5 A statement arm can exit the function', `
io run (n: U32): U32 =>
  case n of
    0 =>
      return 7u32
    _ => ()
  return 1
`, [7, 1, 1, 1, 1])

example('§9.5 A value arm can also exit the function', `
io run (n: U32): U32 =>
  let x = case n of
    0 =>
      return 7u32
    _ => 1u32
  return 10 + x
`, [7, 11, 11, 11, 11])

example('§9.5 A targeted jump leaves the chosen loop', `
io run (n: U32): U32 =>
  let k = 0u32
  for[outer] i in 0..n:
    for ever:
      k := self + 1
      if i == 2: break[outer]
      break
  return k
`, [0, 1, 2, 3, 3])

function jump(statement) {
  return `
io run (n: U32): U32 =>
  let x = do:
    for ever:
      ${statement}
    return 3u32
  return 10 + x
`
}

example('§9.5 Break leaves the loop and resumes the block',
  jump('break'), 13)

example('§9.5 Return supplies the surrounding block result',
  jump('return 7u32'), 17)

example('§9.5 A targeted block return crosses a loop',
  jump('return[do] 7u32'), 17)

example('§9.5 A targeted function return crosses a block',
  jump('return[run] 7u32'), 7)

example('§9.5 A dollar return forwards an already wrapped result', `
io run (n: U32): U32 =>
  let x = do:
    return $ (n + 1)
  return x
`, [1, 2, 3, 4, 8])

example('§9.5 A forwarded result cannot name a target',
  jump('return[do] $ 7u32'), 'GPU_FRONTEND_SYNTAX_ERROR')

example('§9.5 A forwarded result cannot request an adapter',
  jump('return $ use identity 7u32'), 'GPU_FRONTEND_SYNTAX_ERROR')

example('§9.5 A forwarded result still agrees with the block',
  jump('return $ true'), 'type_mismatch')

example('§9.5 Break does not take a block result',
  jump('break 7u32'), 'break_value')

example('§9.5 Break needs an active loop', `
io run (n: U32): U32 =>
  break
`, 'break_scope')

example('§9.5 A missing do target must be diagnosed before emission', `
io run (n: U32): U32 =>
  return[do] 7u32
`, 'return_outside_block')

example('§10.2 A field result cannot be supplied by break', `
func labelled (values: shape) -> label =>
  return #for field in #fields shape into tuple:
    break (values.(field), label)
io run (n: U32): U32 =>
  let ((a, x), (b, y)) = labelled (n, 3u32) 4u32
  return a + b + x + y
`, 'break_value')

example('§10.2 Each tuple field has its own result scope', `
func labelled (values: shape) -> label =>
  return #for field in #fields shape into tuple:
    return (values.(field), label)
io run (n: U32): U32 =>
  let ((a, x), (b, y)) = labelled (n, 3u32) 4u32
  return a + b + x + y
`, [11, 12, 13, 14, 18])

example('§10.2 Each record field has its own result scope', `
type Pair is data = $Pair { a: U32, b: U32 }
func bump (r: t): t =>
  return #for field in #fields t:
    if r.(field) == 3: return 10u32
    return r.(field) + 1
io run (n: U32): U32 =>
  let r = bump ($Pair { a: n, b: n * 2 })
  return r.a * 100 + r.b
`, [101, 203, 305, 1007, 815])
