use super::helpers::*;

const SHAPES: [&str; 4] = [
    "structural_nested",
    "structural_flat",
    "nominal_nested",
    "nominal_flat",
];
// Four representations of the same sixteen F32 lanes.
const LIBRARY: &str = r####"const make_structural_nested = func (seed: F32) => return {a: {x: seed + 0.0, y: seed + 1.0, z: seed + 2.0, w: seed + 3.0}, b: {x: seed + 4.0, y: seed + 5.0, z: seed + 6.0, w: seed + 7.0}, c: {x: seed + 8.0, y: seed + 9.0, z: seed + 10.0, w: seed + 11.0}, d: {x: seed + 12.0, y: seed + 13.0, z: seed + 14.0, w: seed + 15.0}}
const read_structural_nested = func (value: {a: {x: F32, y: F32, z: F32, w: F32}, b: {x: F32, y: F32, z: F32, w: F32}, c: {x: F32, y: F32, z: F32, w: F32}, d: {x: F32, y: F32, z: F32, w: F32}}) => return value.a.x + value.a.y + value.a.z + value.a.w + value.b.x + value.b.y + value.b.z + value.b.w + value.c.x + value.c.y + value.c.z + value.c.w + value.d.x + value.d.y + value.d.z + value.d.w
const alternate_structural_nested = func (value: {a: {x: F32, y: F32, z: F32, w: F32}, b: {x: F32, y: F32, z: F32, w: F32}, c: {x: F32, y: F32, z: F32, w: F32}, d: {x: F32, y: F32, z: F32, w: F32}}) => return read_structural_nested value
const wire_structural_nested = func (value: {a: {x: F32, y: F32, z: F32, w: F32}, b: {x: F32, y: F32, z: F32, w: F32}, c: {x: F32, y: F32, z: F32, w: F32}, d: {x: F32, y: F32, z: F32, w: F32}}) => return #[value.a.x, value.a.y, value.a.z, value.a.w, value.b.x, value.b.y, value.b.z, value.b.w, value.c.x, value.c.y, value.c.z, value.c.w, value.d.x, value.d.y, value.d.z, value.d.w]
const make_structural_flat = func (seed: F32) => return {ax: seed + 0.0, ay: seed + 1.0, az: seed + 2.0, aw: seed + 3.0, bx: seed + 4.0, by: seed + 5.0, bz: seed + 6.0, bw: seed + 7.0, cx: seed + 8.0, cy: seed + 9.0, cz: seed + 10.0, cw: seed + 11.0, dx: seed + 12.0, dy: seed + 13.0, dz: seed + 14.0, dw: seed + 15.0}
const read_structural_flat = func (value: {ax: F32, ay: F32, az: F32, aw: F32, bx: F32, by: F32, bz: F32, bw: F32, cx: F32, cy: F32, cz: F32, cw: F32, dx: F32, dy: F32, dz: F32, dw: F32}) => return value.ax + value.ay + value.az + value.aw + value.bx + value.by + value.bz + value.bw + value.cx + value.cy + value.cz + value.cw + value.dx + value.dy + value.dz + value.dw
const alternate_structural_flat = func (value: {ax: F32, ay: F32, az: F32, aw: F32, bx: F32, by: F32, bz: F32, bw: F32, cx: F32, cy: F32, cz: F32, cw: F32, dx: F32, dy: F32, dz: F32, dw: F32}) => return read_structural_flat value
const wire_structural_flat = func (value: {ax: F32, ay: F32, az: F32, aw: F32, bx: F32, by: F32, bz: F32, bw: F32, cx: F32, cy: F32, cz: F32, cw: F32, dx: F32, dy: F32, dz: F32, dw: F32}) => return #[value.ax, value.ay, value.az, value.aw, value.bx, value.by, value.bz, value.bw, value.cx, value.cy, value.cz, value.cw, value.dx, value.dy, value.dz, value.dw]
type Vector is data = $Vector {x: F32, y: F32, z: F32, w: F32}
type Nested is data = $Nested {a: Vector, b: Vector, c: Vector, d: Vector}
const make_nominal_nested = func (seed: F32) => return #Nested {a: $Vector {x: seed + 0.0, y: seed + 1.0, z: seed + 2.0, w: seed + 3.0}, b: $Vector {x: seed + 4.0, y: seed + 5.0, z: seed + 6.0, w: seed + 7.0}, c: $Vector {x: seed + 8.0, y: seed + 9.0, z: seed + 10.0, w: seed + 11.0}, d: $Vector {x: seed + 12.0, y: seed + 13.0, z: seed + 14.0, w: seed + 15.0}}
const read_nominal_nested = func (value: Nested) => return value.a.x + value.a.y + value.a.z + value.a.w + value.b.x + value.b.y + value.b.z + value.b.w + value.c.x + value.c.y + value.c.z + value.c.w + value.d.x + value.d.y + value.d.z + value.d.w
const alternate_nominal_nested = func (value: Nested) => return read_nominal_nested value
const wire_nominal_nested = func (value: Nested) => return #[value.a.x, value.a.y, value.a.z, value.a.w, value.b.x, value.b.y, value.b.z, value.b.w, value.c.x, value.c.y, value.c.z, value.c.w, value.d.x, value.d.y, value.d.z, value.d.w]
type Flat is data = $Flat {ax: F32, ay: F32, az: F32, aw: F32, bx: F32, by: F32, bz: F32, bw: F32, cx: F32, cy: F32, cz: F32, cw: F32, dx: F32, dy: F32, dz: F32, dw: F32}
const make_nominal_flat = func (seed: F32) => return #Flat {ax: seed + 0.0, ay: seed + 1.0, az: seed + 2.0, aw: seed + 3.0, bx: seed + 4.0, by: seed + 5.0, bz: seed + 6.0, bw: seed + 7.0, cx: seed + 8.0, cy: seed + 9.0, cz: seed + 10.0, cw: seed + 11.0, dx: seed + 12.0, dy: seed + 13.0, dz: seed + 14.0, dw: seed + 15.0}
const read_nominal_flat = func (value: Flat) => return value.ax + value.ay + value.az + value.aw + value.bx + value.by + value.bz + value.bw + value.cx + value.cy + value.cz + value.cw + value.dx + value.dy + value.dz + value.dw
const alternate_nominal_flat = func (value: Flat) => return read_nominal_flat value
const wire_nominal_flat = func (value: Flat) => return #[value.ax, value.ay, value.az, value.aw, value.bx, value.by, value.bz, value.bw, value.cx, value.cy, value.cz, value.cw, value.dx, value.dy, value.dz, value.dw]
"####;

#[test]
fn aggregate_layouts_preserve_imports_lanes_and_array_aliases() {
    let mut source = r####"import * as shape from "./shapes"
const apply = func callback -> value => return callback value
"####
        .to_owned();
    for shape in SHAPES {
        let lane = if shape.ends_with("nested") {
            "a.x"
        } else {
            "ax"
        };
        source.push_str(&r####"io const direct_SHAPE = func (seed: F32) => return shape.read_SHAPE (shape.make_SHAPE seed)
io const callback_SHAPE = func (seed: F32) => return apply shape.read_SHAPE (shape.make_SHAPE seed)
io const dynamic_SHAPE = func (choice: Bool) => return do:
  let read = if choice then shape.read_SHAPE else shape.alternate_SHAPE
  return read (shape.make_SHAPE 5.0)
io const array_SHAPE = func (count: U32) => return do:
  let values = @array.generate count (func index => return shape.make_SHAPE (@u32.to_f32 index))
  let total = 0.0
  for value in values:
    total := self + shape.read_SHAPE value
  return total
io const snapshot_SHAPE = func (count: U32) => return do:
  let values = @array.generate count (func index => return shape.make_SHAPE (@u32.to_f32 index))
  let old = @storage.copy values
  if 0 < values.length and 0 < old.length:
    values[0] := shape.make_SHAPE 1000.0
    return shape.read_SHAPE values[0] + shape.read_SHAPE old[0]
  return 0.0
io const wire_SHAPE = func (seed: F32) => return shape.wire_SHAPE (shape.make_SHAPE seed)
io const stored_wire_SHAPE = func (seed: F32) => return do:
  let values = @array.fill 2 (shape.make_SHAPE seed)
  return shape.wire_SHAPE values[1]
io const constant_SHAPE = func () => return do:
  let values = #[shape.make_SHAPE 0.0, shape.make_SHAPE 1.0]
  return shape.read_SHAPE values[1]
io const nested_edit_SHAPE = func (seed: F32) => return do:
  let values = @array.fill 2 (shape.make_SHAPE 1.0)
  values[0].LANE := seed
  return shape.read_SHAPE values[0] + shape.read_SHAPE values[0]
io const list_SHAPE = func (count: U32) => return do:
  let values = @array.generate count (func index => return shape.make_SHAPE (@u32.to_f32 index))
  let old = values
  values := @array.concat #[shape.make_SHAPE 1000.0] (@array.slice self 1 (count - 1))
  let total = 0.0
  for value in values:
    total := self + shape.read_SHAPE value
  if 0 < old.length:
    return total + shape.read_SHAPE old[0]
  return total
"####.replace("SHAPE",shape).replace("LANE",lane));
        source.push_str(&r####"
io const array_dynamic_${shape} = func (choice: Bool) => return do:
  let read = if choice then shape.read_${shape} else shape.alternate_${shape}
  let values = @array.generate 32 (func index => return shape.make_${shape} (@u32.to_f32 index))
  let total = 0.0
  for value in values:
    total := self + read value
  return total
io const escaped_${shape} = func (count: U32) => return do:
  let values = @array.generate count (func index => return shape.make_${shape} (@u32.to_f32 index))
  let selected = shape.make_${shape} 0.0
  for value in values:
    selected := value
  return shape.read_${shape} selected
io const captured_${shape} = func (count: U32) => return do:
  let matrix = shape.make_${shape} 5.0
  let rows = @array.generate count (func index => return matrix)
  let last = count - 1
  if last < rows.length:
    return shape.read_${shape} matrix + shape.read_${shape} rows[last]
  return 0.0
io const interrupted_${shape} = func (count: U32) => return do:
  let rows = @array.generate count (func index => return if index == 1 then @panic "interrupted row" else shape.make_${shape} 0.0)
  return @array.length rows
io const stored_bits_${shape} = func (seed: F32) => return do:
  let rows = @array.fill 1 (shape.make_${shape} 0.0)
  rows[0].${shape.endsWith("nested") ? "a.x" : "ax"} := seed
  return shape.wire_${shape} rows[0]
"####.replace("${shape}",shape).replace(r#"${shape.endsWith("nested") ? "a.x" : "ax"}"#,lane));
    }
    let opts = BuildOptions::default();
    let (temp, mut compiler) = project(
        opts.clone(),
        &[("main.sq", &source), ("shapes.sq", LIBRARY)],
    );
    let first = compiler.build().unwrap();
    let mut guest = instantiate(&first);
    for shape in SHAPES {
        let name = |prefix| format!("{prefix}_{shape}");
        check(&mut guest, &name("array"), 0u32, 0f32);
        check(&mut guest, &name("escaped"), 0u32, 120f32);
        for seed in [-0f32, 1.5, -1000.0, 16777216.0] {
            let lanes = std::array::from_fn::<_, 16, _>(|i| seed + i as f32);
            let sum = lanes.into_iter().reduce(|a, b| a + b).unwrap();
            check(&mut guest, &name("direct"), seed, sum);
            check(&mut guest, &name("callback"), seed, sum);
            check_floats(&mut guest, &name("wire"), seed, lanes);
            check_floats(&mut guest, &name("stored_wire"), seed, lanes);
            check_floats(
                &mut guest,
                &name("stored_bits"),
                seed,
                [seed].into_iter().chain((1..=15).map(|i| i as f32)),
            );
            let edited = (2..=16).fold(seed, |sum, i| sum + i as f32);
            check(&mut guest, &name("nested_edit"), seed, edited + edited);
        }
        for choice in [false, true] {
            check(&mut guest, &name("dynamic"), choice, 200f32);
            check(&mut guest, &name("array_dynamic"), choice, 11776f32);
        }
        for count in [1u32, 32, 33, 128, 129, 512] {
            check(
                &mut guest,
                &name("array"),
                count,
                (8 * count * count + 112 * count) as f32,
            );
            check(&mut guest, &name("snapshot"), count, 16240f32);
            check(
                &mut guest,
                &name("escaped"),
                count,
                (16 * count + 104) as f32,
            );
            check(&mut guest, &name("captured"), count, 400f32);
        }
        check(&mut guest, &name("constant"), AbiValue::Unit, 136f32);
        trap(&mut guest, &name("interrupted"), 2u32);
    }
    compiler.update("main.sq",format!("{source}\nio const wrong = func () => return shape.read_nominal_nested (shape.make_nominal_flat 0.0)\n"));
    let rejected = compiler.build().unwrap();
    assert!(
        !rejected.ok && rejected.wasm.is_none(),
        "distinct nominal matrices must not unify"
    );
    compiler.revert("main.sq");
    let edited = LIBRARY.replace("seed + 15.0", "seed + 16.0");
    compiler.update("shapes.sq", &edited);
    let changed = compiler.build().unwrap();
    let mut fresh = temp.open("main.sq", opts).unwrap();
    fresh.update("shapes.sq", edited);
    assert_eq!(changed.wasm(), fresh.build().unwrap().wasm());
    fresh.close().unwrap();
    compiler.revert("shapes.sq");
    assert_eq!(compiler.build().unwrap().wasm(), first.wasm());
    compiler.close().unwrap();
}
