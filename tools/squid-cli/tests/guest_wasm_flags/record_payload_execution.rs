use super::helpers::*;

#[test]
fn constructor_payloads_preserve_typed_slots_and_captures() {
    let mut guest = compile(
        r###"
type Pair is data = $Pair { x: U32, y: F32 }
type Box a is data = $Box { value: a }
type Wrapped is data = $Wrapped { value: (U32,F32) }
type Action is data = $Action { action: Unit -> F32, offset: U32 }
type Empty is data = $Empty {}
const unbox = func box => return case box of
  $Box value => value
io const pair_value = func (value:U32) => return case $Pair {y:2.5,x:value} of
  $Pair payload => @f32.add (@u32.to_f32 (@product.get payload 0)) (@product.get payload 1)
io const tuple_value = func (value:U32) => return case $Pair {y:2.5,x:value} of
  $Pair (x,y) => @f32.add (@u32.to_f32 x) y
io const named_value = func (value:U32) => return case $Pair {y:2.5,x:value} of
  $Pair {y,x} => @f32.add (@u32.to_f32 x) y
io const local_value = func (value:U32) => return do:
  let $Pair payload = $Pair {y:2.5,x:value}
  break @f32.add (@u32.to_f32 (@product.get payload 0)) (@product.get payload 1)
io const one_u32 = func (value:U32) => return unbox ($Box {value})
io const one_f32 = func (value:F32) => return unbox ($Box {value})
io const wrapped_value = func (value:F32) => return case $Wrapped {value:(40,value)} of
  $Wrapped payload => @f32.add (@u32.to_f32 (@product.get payload 0)) (@product.get payload 1)
io const higher_value = func (value:F32) => return case $Action {offset:40,action:func()=> return value} of
  $Action (action,offset) => @f32.add (action ()) (@u32.to_f32 offset)
io const folded = case $Pair {y:2.5,x:40} of
  $Pair payload => @f32.add (@u32.to_f32 (@product.get payload 0)) (@product.get payload 1)
io const empty = case $Empty {} of
  $Empty {} => 42
"###,
    );
    check_constant(&guest, "folded", F32(42.5));
    check_constant(&guest, "empty", U32(42));
    for _ in 0..100 {
        for value in [0, 7, 40, 0x8000_0000, u32::MAX] {
            for name in ["pair_value", "tuple_value", "named_value", "local_value"] {
                check(&mut guest, name, U32(value), F32(value as f32 + 2.5));
            }
            check(&mut guest, "one_u32", U32(value), U32(value));
        }
        for value in [0.0, -0.0, 2.5, 42.5, f32::INFINITY, f32::NAN] {
            check(&mut guest, "one_f32", F32(value), F32(value));
            for name in ["wrapped_value", "higher_value"] {
                check(&mut guest, name, F32(value), F32(value + 40.0));
            }
        }
    }
}

#[test]
fn constructor_payload_rejects_bad_arity_types_and_coverage() {
    reject(
        "type One is data= $One {value:U32}\nio const answer=case $One {value:42} of\n  $One payload=>@product.get payload 0\n",
        "type_mismatch",
    );
    reject(
        "type Pair is data= $Pair {x:U32,y:U32}\nio const answer=case $Pair {x:40,y:2} of\n  $Pair payload=>@u32.add payload 0\n",
        "type_mismatch",
    );
    reject(
        "type Empty is data= $Empty {}\nio const answer=case $Empty {} of\n  $Empty payload=>42\n",
        "constructor_arity",
    );
    reject(
        "type Pair is data= $Pair {x:U32,y:U32}\nio const answer=case $Pair {x:40,y:2} of\n  $Pair=>42\n",
        "constructor_arity",
    );
    reject(
        "type Pair is data= $Pair {left:Bool,right:Bool}\nio const answer=case $Pair {right:true,left:false} of\n  $Pair (true,_)=>0\n  $Pair {left:false,right:false}=>42\n",
        "non_exhaustive_match",
    );
}
