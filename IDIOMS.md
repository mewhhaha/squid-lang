# Squid idioms

Pick a pattern with `squid idioms --list` or read the language tour with
`squid guide`. Each example stands alone. Save one as `main.sq` and run
`squid run main.sq`. The comment on `main` shows the result.

## Collections — keep only the data you need

Use `#[T]` for indexing and `&[T]` to read a window. Reach for `%[T]`
when you only scan packed data or `~[T]` for a reversible sequence.
An ordinary `#[...]` comprehension collects now. Drop the `#` for a lazy
stream. See `squid idioms parallel` for a reduction over a range.

```squid
func hits (xs: &[U32]): #[U32] => #[x | x <- xs, x > 0]

io main (): #[U32] =>  // #[3, 5]
  let rolls = #[9u32, 3, 0, 5, 8]
  return hits &rolls[1..4]
```

## Streams — take two measurements in one pass

A named stream has one traversal. Pair consumers with `consume.all` to
get the first hit and the total together. For another pass, recreate
the producer or collect its output once.

```squid
import * as consume from "std/consume"
import * as iter from "std/iter"

func hits (xs: [U32]): [U32] => produce:
  for x in xs:
    if x > 0: yield x

io main (): #[U32] =>  // #[7, 16]
  let stats = consume.all (consume.first (), consume.sum ())
  let (first, total) = iter.reduce stats (hits #[0u32, 7, 9])
  let $Just hit = first else: return #[]
  return #[hit, total]
```

## Ownership — choose who keeps the array

Borrow for inspection. Use `own` for an update that hands the successor
back. A call to an `own` parameter spends the input. Rebind the result
with `:=`. A read alias or view can prevent updates until its last read.

```squid
func bump_by (xs: own #[U32]) -> (amount: U32): #[U32] =>
  if xs.length > 0: xs[0] := self + amount
  return xs

io main (): #[U32] =>  // #[4, 7]
  let xs = #[4u32]
  let view = &xs[..]
  let before = view[0]
  xs := bump_by self 3
  return #[before, xs[0]]
```

The full view keeps the literal's known length, so `view[0]` is safe.
After the last read you can also grow a dynamic array with
`xs := self.push value`. See `squid guide` for a helper that appends.

With exclusive access to a slot, you can replace a shared row there.
Editing `rows[i][j]` also requires exclusive access to that cell. Here
both slots start with the same row. `@copy` copies mutable storage
recursively, so changing one copy leaves the other and the original intact.
The fixed row length proves that index 0 exists in each copied row.
Here `self` is the old cell value, 7.

```squid
io main (): #[U32] =>  // #[7, 9, 7]
  let row: #[1; U32] = #[7]
  let rows = #[row, row]
  let draft = @copy rows
  draft[0][0] := self + 2
  return #[row[0], draft[0][0], draft[1][0]]
```

Copy just one row if only that row needs editing. Copying an array of
views preserves their borrows. Collecting borrowed rows or calling
`view.to_array` gives fresh outer storage and can still share elements.

## Blocks — return a local edit

Inside `let raised = do:`, bindings that already exist are read-only.
Writing `original[0] := 9` there gives `let_capture`, even on its last
use or inside a producer loop. Create the working array inside the
block and return it. The same rule applies to `region:`.

Outside a `let` initializer, a direct write in `use x <- do:` gives
`outer_update` if you read the outer array later. A producer loop over
`(0u32..1u32).step 1` in that `use` block can still change the array.
So can a single write in a standalone `do:` statement. In v0.25.0 even
a direct write in `let x = do:` can change the input.

To preserve the original in all these cases, work on a local `@copy`.

If you index the result, put the length on the **original** array.
Here `@copy` preserves `#[3; U32]` through the block. The final read
can use index 2 on both versions.

```squid
io main (): #[U32] =>  // #[8, 9]
  let original: #[3; U32] = #[6, 4, 8]
  let raised = do:
    let work = @copy original
    for i in 0..work.length:
      work[i] := self + 1
    return work
  return #[original[2], raised[2]]
```

With a dynamic `#[U32]`, the loop proves `work[i]` is in bounds only
inside the loop. If you see `index_proof_required` after the block,
guard the result before indexing. For example, put
`if raised.length < 3: return #[]` before reading `raised[2]`.

## SIMD — express a pure map

Use `@spark` for a synchronous ordered map. Keep the source and captures
read-only. Eligible maps can vectorize. Code should give the same answer
when the compiler uses a scalar loop.

```squid
io main (): #[U32] =>  // #[2, 4, 6, 8]
  let xs = #[1u32, 2, 3, 4]
  return @spark #[x * 2 | x <- xs]
```

## Parallel — choose a map or a reduction

Use `@par_spark` when you need every output in order. Use `@par_reduce`
for one result. Supply an identity and an associative combiner. Keep both
the body and combiner pure. Capture scalars, frozen handles or borrowed
views. Capturing a mutable array can cause `parallel_mutable_capture`.

```squid
io main (): #[U32] =>  // #[2, 4, 6]
  let xs = #[1u32, 2, 3]
  let view = &xs[..]
  return @par_spark #[x * 2 | x <- view]
```

```squid
func square_sum (limit: U32): U32 =>
  return @par_reduce 0u32 (+) #[i * i | i <- 0u32..limit]

io main (): U32 => square_sum 4  // 14
```

Here `@par_reduce` folds the squares as it computes them, without building
an array of squares. Parallel workers keep partial sums for their chunks.

The execution host decides how to schedule the chunks. On Linux x64,
`squid run --aot main.sq` also runs these examples with the native runner.

When you need the index, use
`@par_spark #[view[i] * 2 | i <- 0u32..view.length]`. In v0.25.0,
indexing a captured view of a small local array can trap. On that
release, iterate over the view directly as above.

## Batches — group independent calls

Use `<~` when neither call needs the other's result. Reading a pending
result, a strict `use`, rebinding or leaving the block resolves the batch.
A sibling that reads a pending result fails with `dependent_lazy_use`.
Two calls cannot both take the same owner.

```squid
func square (x: U32): U32 => x * x

io main (): U32 =>  // 25
  use a <~ square 3
  use b <~ square 4
  return a + b
```

A pattern such as `use (x, y) <~ call` keeps the whole batch together.
Execution may be sequential. Use `use x <- call` for a strict dependency.
In `do try:` the raw calls resolve before adaptation in binding order.
An early failure cannot undo work already performed.

## Operators — read transformations left to right

Declare a custom infix operator as a function with its name in
parentheses. Here `><` combines two decimal digits. The pipe `|>`
passes each result to the next function. The section `(+ 1)` adds one.

```squid
func (><) (tens: U32) -> (ones: U32): U32 => tens * 10 + ones
func double (x: U32): U32 => x * 2

io main (): U32 => (2 >< 0) |> (+ 1) |> double  // 42
```

## Effects — test with a repeatable clock

Give the clock state to the handler. Each installation starts at zero.
`handler run:` can return a result alongside the final state. A `finally:`
clause can clean up on success or a typed abort.

```squid
type Clock is effect = { now: Unit -> U32 }

const clock: Clock = handler run:
  let tick = 0u32
  func now () =>
    tick := self + 16
    return tick
  try:
    use result <- run ()
    return (result, tick)

func elapsed (): U32 ! { Clock } =>
  use start <- Clock.now ()
  use stop <- Clock.now ()
  return stop - start

io main (): #[U32] =>  // #[16, 32]
  let (delta, last) = (elapsed.handle clock).run ()
  return #[delta, last]
```

## Comptime — visit each record field

Use `#for` when each field needs the same operation. The compiler expands
the loop for the concrete record type. `value.(field)` reads that field.

```squid
type Scores is data = $Scores { red: U32, blue: U32 }

func total (value: t): U32 =>
  let sum = 0u32
  #for field in #fields t:
    sum := self + value.(field)
  return sum

io main (): U32 => total ($Scores { red: 19, blue: 23 })  // 42
```

## Errors — handle a missing answer once

Use `Maybe` for ordinary absence. Use `Result` to preserve a reason.
Inside `do try:`, `use` unwraps a success or exits on failure. Choose
a fallback at the boundary where you know what absence means.

```squid
func divide (n: U32) -> (d: U32): Maybe U32 =>
  if d == 0: return $Nothing
  return $Just (n / d)

func half_share (n: U32) -> (count: U32): Maybe U32 => do try:
  use share <- divide n count
  return $Just (share / 2)

io main (): U32 => Maybe.unwrap_or 0 (half_share 84 1)  // 42
```
