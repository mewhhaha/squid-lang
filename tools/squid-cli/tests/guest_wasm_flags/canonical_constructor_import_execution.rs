use super::helpers::*;
use squid_cli::test_harness::BuildOptions;
#[test]
fn imported_callable_constructors_preserve_arrows_captures_and_order() {
    let result = build_project(
        &[
            (
                "model.sq",
                r###"
type Box a is data = $Box { value:a }
type Pair is data = $Pair { x:U32,y:F32 }
const box = $Box
const pair = $Pair
const retain = func constructor => return func value => return constructor value
const ready = retain $Box
const witness = func () : Box U32 => return @panic "type witness executed"
const advance = func witness => return do:
  use previous <- @state.get witness
  let $Box old = previous
  use @state.set ($Box (@u32.add old 1))
  break old
"###,
            ),
            (
                "main.sq",
                r###"
import * as model from "./model"
const unwrap = func box => return case box of
  $model.Box value => value
const retain = func () => return do:
  let constructor = $model.Box
  break func value => return unwrap (constructor value)
io const unsigned = func (value:U32) => return unwrap (model.box value)
io const floating = func (value:F32) => return unwrap (model.ready value)
io const captured = func (value:F32) => return (retain ()) value
io const tuple = func (value:U32) => return case model.pair (value,2.5) of
  $model.Pair (x,y) => @f32.add (@u32.to_f32 x) y
io const ordered = func () => return do:
  let ($model.Box count,selected) = @state.run ($model.Box 0) (func () => return do:
    use pair <- model.pair (model.advance model.witness,@u32.to_f32 (model.advance model.witness))
    break pair
  )
  let $model.Pair (x,y) = selected
  break @f32.add (@u32.to_f32 (@u32.add (@u32.mul count 10) x)) y
io const folded = ordered ()
"###,
            ),
        ],
        &BuildOptions {
            prelude: None,
            ..BuildOptions::default()
        },
    );
    let mut guest = guest(&result);
    check_constant(&guest, "folded", F32(21.0));
    for _ in 0..100 {
        for value in [0, 40, 0x8000_0000, u32::MAX] {
            check(&mut guest, "unsigned", U32(value), U32(value));
            check(&mut guest, "tuple", U32(value), F32(value as f32 + 2.5));
        }
        for value in [0.0, -0.0, 2.5, 42.5, f32::INFINITY, f32::NAN] {
            for name in ["floating", "captured"] {
                check(&mut guest, name, F32(value), F32(value));
            }
        }
        check(&mut guest, "ordered", Unit, F32(21.0));
    }
}
