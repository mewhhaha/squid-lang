import { example, staticError } from './harness.mjs'

// Keep the caller's old name live across the edit. At n = 7 a copy
// gives 742, while an observable write through the old name gives 4242.
function observeEdit(definition, argument) {
  return `
func edit ${definition}
io run (n: U32): U32 =>
  let x = #[n]
  let y = edit ${argument}
  return 100 * (x.at 0) + (y.at 0)
`
}

example('§9.3 An inferred receiver cannot consume a borrowed parameter',
  observeEdit('x => x.replace 0 42u32', 'x'), 'own_argument')

example('§9.3 Qualifying the same method enforces its receiver mode',
  observeEdit('x => Array.replace x 0 42u32', 'x'), 'own_argument')

example('§9.3 Annotating the same borrower preserves its mode',
  observeEdit('(x: #[U32]) => x.replace 0 42u32', 'x'), 'own_argument')

example('§9.3 Copying at one call site cannot repair the helper body',
  observeEdit('x => x.replace 0 42u32', 'x.copy'), 'own_argument')

example('§9.3 Reading after transfer to an inferred owner is forbidden',
  observeEdit('(x: own _) => x.replace 0 42u32', 'x'), 'spent_value')

example('§9.3 A binder mode also spends the source',
  observeEdit('(own x) => x.replace 0 42u32', 'x'), 'spent_value')

example('§9.3 Copying for a typed owner leaves the original intact', `
func edit (xs: own #[U32]): #[U32] => xs.replace 0 42u32
io run (n: U32): U32 =>
  let xs = #[n]
  let ys = edit xs.copy
  return 100 * (xs.at 0) + (ys.at 0)
`, [42, 142, 242, 342, 742])

example('§9.3 Copying for an inferred owner leaves the original intact', `
func edit (xs: own _) => xs.replace 0 42u32
io run (n: U32): U32 =>
  let xs = #[n]
  let ys = edit xs.copy
  return 100 * (xs.at 0) + (ys.at 0)
`, [42, 142, 242, 342, 742])

example('§9.3 A typed owner can return a successor through self', `
func edit (xs: own #[U32]): #[U32] => xs.replace 0 42u32
io run (n: U32): U32 =>
  let xs = #[n]
  xs := edit self
  return xs.at 0
`, 42)

example('§9.3 An inferred owner can return a successor through self', `
func edit (xs: own _) => xs.replace 0 42u32
io run (n: U32): U32 =>
  let xs = #[n]
  xs := edit self
  return xs.at 0
`, 42)

function pushLength(header, argument) {
  return `
func edit ${header} => x.push 9u32
io run (n: U32): U32 =>
  let x = #[n]
  let y = edit ${argument}
  return 10 * y.length + x.length
`
}

example('§9.3 An inferred push cannot change the length through a borrower',
  pushLength('x', 'x'), 'own_argument')

example('§9.3 An inferred push cannot change an element of a borrowed array', `
func edit x => (x.at 0).push 9u32
io run (n: U32): U32 =>
  let x = #[n]
  let y = edit #[x]
  return 10 * x.length + y.length
`, 'own_argument')

function pushField(input, argument = '{items: x}') {
  return `
func grow (own row) => row.push 9u32
func edit r => grow ${input}
io run (n: U32): U32 =>
  let x = #[n]
  let y = edit ${argument}
  return 10 * x.length + y.length
`
}

example('§9.3 An inferred owner cannot take a field from a borrower',
  pushField('r.items'), 'own_argument')

example('§9.3 A field named copy still belongs to the borrower',
  pushField('r.copy', '{copy: x}'), 'own_argument')

example('§9.3 An inferred owner may take a copy of the field',
  pushField('r.items.copy'), 12)

example('§9.3 A typed push cannot consume a borrowed array',
  pushLength('(x: #[U32]): #[U32]', 'x'), 'own_argument')

example('§9.3 A type variable does not grant ownership even on a copied input',
  pushLength('(x: a): #[U32]', 'x.copy'), 'own_argument')

example('§9.3 An owner may push to a copy',
  pushLength('(x: own #[U32]): #[U32]', 'x.copy'), 21)

example('§9.3 The binder can mark the transfer', `
func edit (own x: #[U32]): #[U32] => x.push 9u32
io run (n: U32): U32 =>
  let x = #[n]
  let y = edit x
  return y.length
`, 2)

example('§9.3 The annotation can mark the transfer', `
func edit (x: own #[U32]): #[U32] => x.push 9u32
io run (n: U32): U32 =>
  let x = #[n]
  let y = edit x
  return y.length
`, 2)

example('§9.3 Marking the same transfer twice is an error', `
func edit (own x: own #[U32]): #[U32] => x.push 9u32
io run (n: U32): U32 =>
  let x = #[n]
  let y = edit x
  return y.length
`, 'own_parameter')

function callback(parameter, call) {
  return `
func edit (x: own #[U32]): #[U32] => x.push 9u32
func run_edit ${parameter} -> (x: own #[U32]): #[U32] => return use ${call}
io run (n: U32): U32 =>
  let x = #[n]
  let y = run_edit edit x
  return y.length
`
}

example('§9.3 A call-site mode constrains an unknown callback',
  callback('f', 'f own x'), 2)

example('§9.3 An unmarked callback input cannot consume the owner',
  callback('f', 'f x'), 'type_mismatch')

example('§9.3 An explicit transfer must agree with the known signature', `
func read (x: #[U32]): U32 => x.length
io run (n: U32): U32 =>
  let x = #[n]
  let y = read own x
  return y + x.length
`, 'type_mismatch')

example('§9.3 An arrow mode attaches to its input',
  callback('(f: own #[U32] -> #[U32])', 'f x'), 2)

example('§9.3 Grouping the arrow preserves the input mode',
  callback('(f: (own #[U32] -> #[U32]))', 'f x'), 2)

example('§9.3 A callable and its argument can both be consumed',
  callback('(f: own (own #[U32] -> #[U32]))', 'f x'), 2)

example('§9.3 Consuming the callable does not consume its argument',
  callback('(f: own (#[U32] -> #[U32]))', 'f x'), 'type_mismatch')

example('§9.3 Partial application can leave a consuming input open', `
import * as deque from "std/deque"
io run (n: U32): U32 =>
  let q: deque.Deque U32 = deque.empty ()
  let add = deque.push_back n
  q := add self
  return q.length
`, 1)

example('§9.3 Partial application cannot capture a supplied owner', `
import * as deque from "std/deque"
io run (n: U32): U32 =>
  let q: deque.Deque U32 = deque.empty ()
  let add = q.push_back
  let r = add n
  return r.length
`, 'own_function_value')

function replaceRow(source) {
  return `
@[noinline]
func sample (row: #[U32]): U32 => row.at 0
io run (n: U32): U32 =>
  let a: #[#[U32]] = #[#[n, 20], #[30, 40]]
  let b: #[#[U32]] = ${source}
  if b.length < 1: return 0
  if b[0].length < 1: return 0
  b[0] := #[100]
  let readb = sample (b.at 0)
  return readb + sample (a.at 0)
`
}

example('§9.3 A view conversion owns its slots even when the elements are shared',
  replaceRow('(&a[..]).to_array'), [100, 101, 102, 103, 107])

example('§9.3 The equivalent comprehension owns the same slots',
  replaceRow('#[value | value <- &a[..]]'), [100, 101, 102, 103, 107])

example('§9.3 Copying an array of rows makes every row independent', `
io run (n: U32): U32 =>
  let row = #[n]
  let rows: #[#[U32]] = #[row, row]
  let copy = rows.copy
  if copy.length < 2 or copy[0].length < 1: return 0
  copy[0][0] := 9
  return 100 * (rows.at 0).at 0 + 10 * (copy.at 1).at 0 + (copy.at 0).at 0
`, [9, 119, 229, 339, 779])

example('§9.3 Write outside a live view and reuse its range after the last read', `
io run (n: U32): U32 =>
  let xs = #[10u32, 20, 30, 40]
  if n >= 4 or n < 2: return 0
  let view = &xs[..2]
  xs[n] := 9
  let old = view.at 0
  xs[0] := 7
  return old + xs[0] + xs[n]
`, [0, 0, 26, 26, 0])

example('§9.3 Reject a possible write inside a live view', `
io run (n: U32): U32 =>
  let xs = #[10u32, 20, 30, 40]
  if n >= 4 or n < 1: return 0
  let view = &xs[..2]
  xs[n] := 9
  let old = view.at 0
  xs[0] := 7
  return old + xs[0] + xs[n]
`, 'aliased_update')

example('§9.4 Leaving a fork restores both length and contents', `
io run (n: U32): U32 =>
  let xs: #[U32] = #[n, 88]
  let trial = fork xs:
    xs[0] := 9
    for i in 0..n:
      xs := self.push i
    return xs.at 0 + xs.length
  return trial * 100 + xs.at 0 + xs.length
`, [1102, 1203, 1304, 1405, 1809])

// Only std/bitset sees that a BitSet holds an array.
function observeBitSet(definition, argument) {
  return `
import * as bitset from "std/bitset"
func edit ${definition}
io run (n: U32): U32 =>
  let set = (bitset.empty 32).insert n
  let changed = edit ${argument}
  return 10 * set.count + changed.count
`
}

example('§9.3 An imported opaque type keeps its owner',
  observeBitSet('(set: bitset.BitSet) => set.insert 20', 'set'), 'own_argument')

example('§9.3 Copying an opaque value leaves the original intact',
  observeBitSet('(set: own bitset.BitSet) => set.insert 20', '(@copy set)'), 12)

example('§9.3 Moving an opaque value spends the source',
  observeBitSet('(set: own bitset.BitSet) => set.insert 20', 'set'), 'spent_value')

example('§9.3 An opaque value inside a record keeps its owner', `
import * as bitset from "std/bitset"
type Box is data = $Box { set: bitset.BitSet }
func edit (box: Box): bitset.BitSet => box.set.insert 20
io run (n: U32): U32 =>
  let box = $Box { set: (bitset.empty 32).insert n }
  let changed = edit box
  return 10 * box.set.count + changed.count
`, 'own_argument')

example('§9.3 A loop returns the set that its cursor borrowed', `
import * as bitset from "std/bitset"
io run (n: U32): U32 =>
  let set = (bitset.empty 32).insert n
  let sum = 0u32
  for bit in set:
    sum := self + bit
  set := self.insert 20
  for bit in set:
    sum := self + bit
  return sum
`, [20, 22, 24, 26, 34])

example('§9.3 A loop cannot edit the set under its cursor', `
import * as bitset from "std/bitset"
io run (n: U32): U32 =>
  let set = (bitset.empty 32).insert n
  for bit in set:
    set := self.insert (bit + 1)
  return set.count
`, 'own_argument')

example('§9.3 An array taken out of a map keeps the map lent', `
import * as map from "std/map"
io run (n: U32): U32 =>
  let rows: map.Map [U32, #[U32]] = map.empty ()
  rows := map.insert 1 #[n] self
  let last: &[U32] = &#[][..]
  for (_, row) in rows:
    last := &row[..]
  rows := map.insert 1 #[9] self
  return last.at 0
`, 'own_argument')

example('§9.3 An effect of the cursor can keep the array that it borrowed', `
type Stash is effect = { put: &[U32] -> Unit }
const keep: Stash = handler run:
  let kept = &#[0u32][..]
  func put view =>
    kept := view
    return ()
  try:
    use r <- run ()
    return r + kept.at 0
  catch cost:
    return 0
type Cur is data = $Cur { view: &[U32], pos: U32 }
type Bag is data = $Bag { items: #[U32] }
func Bag.iter (b: Bag): Cur => $Cur { view: &b.items[..], pos: 0 }
func Cur.iter (c: Cur): Cur => c
func Cur.next (c: Cur): Maybe (U32, Cur) ! {Stash} =>
  use Stash.put c.view
  if c.pos >= c.view.length: return $Nothing
  return $Just (c.view.at c.pos, $Cur { view: c.view, pos: c.pos + 1 })
func reset (b: own Bag): Bag => $Bag { items: b.items.replace 0 100 }
func go (n: U32): U32 ! {Stash} =>
  let b = $Bag { items: #[n, 2] }
  let sum = 0u32
  for x in b:
    sum := self + x
  b := reset self
  return sum
io run (n: U32): U32 => (go.handle keep).run n
`, 'own_argument')

// The payload is named by a pattern, and another parameter follows.
function editBox(use) {
  return `
type Box a is data = $Box a
func Box.take ($Box xs: own Box a) -> (at: U32): a => xs
func edit (box: ${use} Box #[U32]) => (box.take 0).replace 0 9
io run (n: U32): U32 =>
  let box = $Box #[n]
  let xs = edit ${use ? '(@copy box)' : 'box'}
  let $Box old = box
  return 100 * (xs.at 0) + old.at 0
`
}

example('§9.3 A method with a pattern receiver enforces its mode',
  editBox(''), 'own_argument')

example('§9.3 A pattern receiver can take a copy',
  editBox('own'), [900, 901, 902, 903, 907])

example('§9.3 A method enforces the mode of a parameter after a pattern', `
type Box is data = $Box U32
func Box.put ($Box value: Box) -> (xs: own #[U32]): #[U32] => xs.replace 0 value
func edit (xs: #[U32]) => ($Box 9).put xs
io run (n: U32): U32 =>
  let xs = #[n]
  let ys = edit xs
  return 100 * (xs.at 0) + (ys.at 0)
`, 'own_argument')

for (const [name, receiver, open] of [
  ['a named', 'b: own Box #[U32]', 'let $Box xs = b\n  '],
  ['a pattern', '$Box xs: own Box #[U32]', ''],
]) {
  example(`§9.3 A method with ${name} receiver can return a function that takes over its argument`, `
type Box a is data = $Box a
func Box.adder (${receiver}) -> (k: U32): (own #[U32] -> #[U32]) =>
  ${open}let n = xs.length + k
  return func (ys: own #[U32]) => ys.push n
io run (n: U32): U32 =>
  let add = ($Box #[n]).adder 3
  let ys = add #[n]
  return ys.at 1 + ys.length * 100 + ys.at 0
`, [204, 205, 206, 207, 211])
}
