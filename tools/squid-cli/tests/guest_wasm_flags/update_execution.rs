use super::helpers::*;

#[test]
fn scalar_array_snapshots() {
    let mut guest = compile(
        r###"
const update = func index => return do:
  let values = #[10, 20, 30]
  let before = values
  values := @storage.copy values
  if index < values.length:
    values[index] := @u32.add self 1
  break @u32.add (before.at index) (values.at index)
io const folded = update 1
io const run = func (index: U32) : U32 => return update index
"###,
    );
    check_constant(&guest, "folded", U32(41));
    check(&mut guest, "run", U32(1), U32(41));
}

#[test]
fn scalar_array_aliases() {
    let mut guest = compile(
        r###"
const update = func index => return do:
  let values = #[10, 20, 30]
  if index < values.length:
    values[index] := @u32.add self 1
  break @u32.add (values.at index) (values.at index)
io const folded = update 1
io const run = func (index: U32) : U32 => return update index
"###,
    );
    check_constant(&guest, "folded", U32(42));
    check(&mut guest, "run", U32(1), U32(42));
}

#[test]
fn mixed_nominal_array_fields() {
    let mut guest = compile(
        r###"
type Point is data = $Point { x: U32, y: U32 }
type Bucket is data = $Bucket { points: Array Point }
io const run = func () : U32 => return do:
  let bucket = $Bucket { points: #[$Point { y: 1, x: 10 }, $Point { y: 2, x: 20 }] }
  bucket.points := do:
    let pts = self
    if 1 < pts.length:
      pts[1].x := @u32.add self 2
    break pts
  break @u32.add (bucket.points.at 1).x (bucket.points.at 1).x
"###,
    );
    check(&mut guest, "run", Unit, U32(44));
}

#[test]
fn nested_array_indexes() {
    let mut guest = compile(
        r###"
io const run = func () : U32 => return do:
  let values = #[#[1, 2], #[3, 4]]
  values[1] := do:
    let row = self
    if 0 < row.length:
      row[0] := @u32.add self 39
    break row
  break @u32.add (values[1].at 0) (values[1].at 0)
"###,
    );
    check(&mut guest, "run", Unit, U32(84));
}

#[test]
fn selector_self_root_rhs_self_leaf() {
    let mut guest = compile(
        r###"
io const run = func () : U32 => return do:
  let values = #[1, 41]
  values[@u32.sub (@array.length self) 1] := @u32.add self 1
  break values[1]
"###,
    );
    check(&mut guest, "run", Unit, U32(42));
}

#[test]
fn generic_update_u32_f32() {
    let mut guest = compile(
        r###"
const replace = func (own values) => return func index => return func value => return do:
  if index < values.length:
    values[index] := value
  break values
io const integer = func () : U32 => return (replace #[1, 2] 1 42).at 1
io const floating = func () : F32 => return (replace #[1.0, 2.0] 0 4.5).at 0
"###,
    );
    check(&mut guest, "integer", Unit, U32(42));

    check(&mut guest, "floating", Unit, F32(4.5));
}

#[test]
fn nested_update_rhs_catalog_identity() {
    let mut guest = compile(
        r###"
const changed = func () : U32 => return do:
  let values = #[1]
  values[0] := do:
    let other = #[40]
    other[0] := @u32.add self 2
    break other[0]
  break values[0]
io const folded = changed ()
io const run = func () : U32 => return changed ()
"###,
    );
    check_constant(&guest, "folded", U32(42));
    check(&mut guest, "run", Unit, U32(42));
}

#[test]
fn invalid_indexed_updates_trap_at_instantiation() {
    // old leaf before rhs panic.
    assert_start_trap(&build(
        r###"
io const answer: U32 = do:
  let values = #[1]
  values := self.replace 2 (@panic "rhs must not execute")
  break 0
"###,
    ));
    // outer index before inner index.
    assert_start_trap(&build(
        r###"
io const answer: U32 = do:
  let values = #[#[1]]
  let _ = (values.at 2).at (@panic "inner index must not execute")
  break 0
"###,
    ));
    // valid index rhs panic.
    assert_start_trap(&build(
        r###"
io const answer: U32 = do:
  let values = #[1]
  values[0] := @panic "rhs executes after selecting leaf"
  break 0
"###,
    ));
}
