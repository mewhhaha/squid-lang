// Every Squid sample here passes `squid check`: run `pnpm check:samples` after editing one.

export const ownership = `func scale (items: own #[F32]) -> (k: F32): #[F32] =>
  for i in 0 .. items.length:
    items[i] := self * k
  items := self.push k
  return items
`;

export const tree = `type Tree is data = $Leaf U32 | $Branch (Tree, Tree)

func map_tree (t: own Tree) -> (k: U32): Tree => case t of
  $Leaf n => $Leaf (n * k)
  $Branch (l, r) => $Branch (map_tree l k, map_tree r k)

func scale (items: own #[F32]) -> (k: F32): #[F32] =>
  for i in 0 .. items.length:
    items[i] := self * k
  items := self.push k
  return items
`;

export const clock = `type Clock is effect = { delta: Unit -> F32 }

func step (pos: F32) -> (vel: F32): F32 =>
  use dt <- Clock.delta ()
  return pos + vel * dt

io run (): F32 =>
  handler clock: Clock =>
    delta () => 0.01666667
  return (step 10.0).handle clock
    .run 6.0
`;

export const packed = `type Event is data = $Hit U32 | $Miss

func damage (raw: #[U32]): U32 =>
  let events: %[Event] = %[if x > 0 then $Hit x else $Miss | x <- raw]
  let total: U32 = 0
  for ev in events:
    case ev of
      $Hit d =>
        total := self + d
      $Miss => ()
  return total
`;

export const effects = `type Rng is effect = { next: Unit -> U32 }
type Log is effect = { write: U32 -> Unit }

func roll_loot (n: U32): Unit !{ Rng, Log } =>
  for _ in 0 .. n:
    use r <- Rng.next ()
    use Log.write (r % 100)
  return ()

io main (): U32 =>
  let seed: U32 = 42
  let total: U32 = 0
  handler rng: Rng =>
    next () =>
      seed := self * 1664525 + 1013904223
      return seed >> 16
  handler log: Log =>
    write loot => total := self + loot
  let env = layer rng log
  roll_loot.handle env
    .run 5
  return total
`;

export const comptime = `type Skip is data = $Skip
type FieldId is data = $FieldId U32

type Player is data = $Player {
  @[$FieldId 10] id: U32,
  @[$FieldId 20] hp: U32 = 100,
  @[$Skip] cached_score: U32 = 0,
}

func encode_fields (val: t): #[U32] =>
  let out: #[U32] = #[]
  #for field in #fields t:
    #if not (field.has_tag $Skip):
      out := self.push (field.tag $FieldId)
      out := self.push val.(field)
  return out

io main (): #[U32] => encode_fields ($Player { id: 7 }) // #[10, 7, 20, 100]
`;

export const spark = `func saxpy (a: F32) -> (xs: #[F32]) -> (ys: #[F32]): #[F32] =>
  if ys.length < xs.length:
    return #[]
  return spark #[a * xs[i] + ys[i] | i <- 0 .. xs.length]
`;

export const install = `squid run examples/scalar.sq answer
squid check app.sq
squid build app.sq app.wasm --aot -o app
`;

/** The Squid samples by name, for the checker. */
export const squidSamples = { ownership, tree, clock, packed, effects, comptime, spark };
