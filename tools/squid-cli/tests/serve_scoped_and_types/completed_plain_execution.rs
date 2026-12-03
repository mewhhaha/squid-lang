use super::helpers::*;
use std::sync::{Arc, Mutex};

#[test]
fn nominal_updates_and_typed_bits_across_modules() {
    let temp = TempProject::new().unwrap();
    for (path, source) in [
        (
            "main.sq",
            r####"import * as left from "trial/left"
import * as right from "trial/right"
io const integer = func (input: U32): Array U32 => return do:
  let marker: Array U32 = #[input]
  let a = left.integer marker[0]
  let b = right.integer input
  if @u32.lt 6 (@array.length a):
    if @u32.lt 6 (@array.length b):
      return #[a[0],a[1],a[2],a[3],a[4],a[5],a[6],b[0],b[1],b[2],b[3],b[4],b[5],b[6]]
  return #[]
io const floating = func (bits: U32): Array U32 => return do:
  let marker: Array U32 = #[bits]
  let a = left.floating marker[0]
  let b = right.floating bits
  if @u32.lt 6 (@array.length a):
    if @u32.lt 6 (@array.length b):
      return #[a[0],a[1],a[2],a[3],a[4],a[5],a[6],b[0],b[1],b[2],b[3],b[4],b[5],b[6]]
  return #[]
"####,
        ),
        (
            "common.sq",
            r####"type IVec is data = $IVec {x: U32, y: U32}
type FVec is data = $FVec {x: F32, y: F32}
type Pose a is data = $Pose {position: a, stamp: U32}
const IVec.add = func (left: IVec) -> (right: IVec): IVec => return $IVec {x: @u32.add left.x right.x, y: @u32.add left.y right.y}
const FVec.add = func (left: FVec) -> (right: FVec): FVec => return $FVec {x: @f32.add left.x right.x, y: @f32.add left.y right.y}
const IVec.turn = func (value: IVec): IVec => return $IVec {x: value.y, y: value.x}
const FVec.turn = func (value: FVec): FVec => return $FVec {x: value.y, y: @f32.neg value.x}
const translate = func (pose: Pose IVec) -> (shift: IVec): Pose IVec => return do:
  pose.position := @type.call "add" self shift
  return pose
const rotate = func (pose: Pose IVec): Pose IVec => return do:
  pose.position := self.turn
  return pose
const translate_f = func (pose: Pose FVec) -> (shift: FVec): Pose FVec => return do:
  pose.position := @type.call "add" self shift
  return pose
const rotate_f = func (pose: Pose FVec): Pose FVec => return do:
  pose.position := self.turn
  return pose
const keep: a -> a = func value => return value
const scratch = func (value: {x: U32, y: U32}): {x: U32, y: U32} => return do:
  let words: Array U32 = #[value.x, value.y]
  value.x := @u32.add words[0] words[1]
  return value
"####,
        ),
        (
            "left.sq",
            r####"import * as common from "trial/common"
const integer = func (input: U32): Array U32 => return do:
  let before = common.keep ($common.Pose {position: $common.IVec {x: input, y: @u32.add input 1}, stamp: 17})
  let after = common.rotate (common.translate before ($common.IVec {x: 3, y: 5}))
  let scratch = common.scratch {x: input, y: 9}
  return #[before.position.x, before.position.y, after.position.x, after.position.y, after.stamp, scratch.x, scratch.y]
const floating = func (bits: U32): Array U32 => return do:
  let (input, ignored_a, ignored_b, ignored_c) = @simd.u32x4.from_bits (bits,bits,bits,bits)
  let before = common.keep ($common.Pose {position: $common.FVec {x: input, y: @f32.neg input}, stamp: 23})
  let after = common.rotate_f before
  let shifted = common.translate_f before ($common.FVec {x: 1.0, y: 2.0})
  let (a,b,c,d) = @simd.f32x4.bits (before.position.x,before.position.y,after.position.x,after.position.y)
  let (e,f,g,h) = @simd.f32x4.bits (shifted.position.x,shifted.position.y,0.0,0.0)
  return #[a,b,c,d,e,f,shifted.stamp]
"####,
        ),
        (
            "right.sq",
            r####"import * as common from "trial/common"
const integer = func (input: U32): Array U32 => return do:
  let before = common.keep ($common.Pose {position: $common.IVec {x: input, y: @u32.add input 1}, stamp: 17})
  let after = common.rotate (common.translate before ($common.IVec {x: 3, y: 5}))
  let scratch = common.scratch {x: input, y: 9}
  return #[before.position.x, before.position.y, after.position.x, after.position.y, after.stamp, scratch.x, scratch.y]
const floating = func (bits: U32): Array U32 => return do:
  let (input, ignored_a, ignored_b, ignored_c) = @simd.u32x4.from_bits (bits,bits,bits,bits)
  let before = common.keep ($common.Pose {position: $common.FVec {x: input, y: @f32.neg input}, stamp: 23})
  let after = common.rotate_f before
  let shifted = common.translate_f before ($common.FVec {x: 1.0, y: 2.0})
  let (a,b,c,d) = @simd.f32x4.bits (before.position.x,before.position.y,after.position.x,after.position.y)
  let (e,f,g,h) = @simd.f32x4.bits (shifted.position.x,shifted.position.y,0.0,0.0)
  return #[a,b,c,d,e,f,shifted.stamp]
"####,
        ),
    ] {
        temp.write(path, source).unwrap();
    }
    let mut compiler = temp
        .open(
            "main.sq",
            BuildOptions {
                aliases: [("trial/".into(), temp.path().into())].into(),
                ..without_prelude()
            },
        )
        .unwrap();
    let mut guest = instantiate(&compiler.build().unwrap());
    assert_eq!(guest.abi().unwrap().version, 8);
    for input in [0u32, 1, 17, 0xffff_fffd, 0] {
        let values = [
            input,
            input.wrapping_add(1),
            input.wrapping_add(6),
            input.wrapping_add(3),
            17,
            input.wrapping_add(9),
            9,
        ];
        check(
            &mut guest,
            "integer",
            input,
            words(values.into_iter().chain(values)),
        );
    }
    for bits in [
        0u32, 0x80000000, 0x3fc00000, 0xc0e80000, 0x7f800000, 0xff800000, 1, 0,
    ] {
        let input = f32::from_bits(bits);
        let negated = bits ^ 0x80000000;
        let values = [
            bits,
            negated,
            negated,
            negated,
            (input + 1.0).to_bits(),
            (-input + 2.0).to_bits(),
            23,
        ];
        check(
            &mut guest,
            "floating",
            bits,
            words(values.into_iter().chain(values)),
        );
    }
    compiler.close().unwrap();
}

#[test]
fn hidden_pools_and_host_effects() {
    let (_temp, mut compiler) = project(without_prelude(), &[]);
    compiler.update(
        "main.sq",
        r####"const pool: Array U32 = #[4, 14]
const peek = func (value: {x: U32}) -> (index: U32): {x: U32} => return do:
  if @u32.lt index (@array.length pool):
    value.x := @u32.add self pool[index]
  return value
io const answer = func (input: U32): Array U32 => return do:
  let a = peek {x: input} 0
  let b = peek {x: input} 1
  return #[a.x,b.x,pool[1]]
"####,
    );
    let mut guest = instantiate(&compiler.build().unwrap());
    for input in [0u32, 7, 0xffff_fffd, 0] {
        check(
            &mut guest,
            "answer",
            input,
            words([input.wrapping_add(4), input.wrapping_add(14), 14]),
        );
    }
    compiler.update("main.sq",r####"const invoke = func (host: U32 -> U32 ! {Foreign}) -> (value: {x: U32}): U32 ! {Foreign} => return do:
  value.x := @u32.add self 1
  use reply <- host value.x
  return @u32.add reply value.x
io const answer = func (host: U32 -> U32 ! {Foreign}): U32 ! {Foreign} => return do:
  let marker: Array U32 = #[7]
  use reply <- invoke host {x: marker[0]}
  return reply
"####);
    let mut guest = instantiate(&compiler.build().unwrap());
    let calls = Arc::new(Mutex::new(Vec::new()));
    for _ in 0..2 {
        let calls = Arc::clone(&calls);
        let actual = guest
            .call_with_callback("answer", move |value| {
                let AbiValue::U32(value) = value else {
                    panic!("expected U32")
                };
                calls.lock().unwrap().push(value);
                Ok(AbiValue::U32(value * 3))
            })
            .unwrap();
        assert_eq!(actual, AbiValue::U32(32));
    }
    assert_eq!(*calls.lock().unwrap(), [8, 8]);
    compiler.close().unwrap();
}

#[test]
fn plain_abi_floats_nullary_results_variants_and_scratch() {
    let mut guest = session(
        r####"type Choice is data = $Count U32 | $Pair {x: U32, y: U32}
const floating = func (input: F32): F32 => return do:
  let row = {value: input}
  row.value := @f32.neg self
  return row.value
const unit = func (): Unit => return do:
  let values: Array U32 = #[1]
  values[0] := 2
  return ()
const aggregate = func (): {x: U32, y: U32} => return do:
  let row = {x: 2, y: 3}
  row.x := @u32.add self 5
  return row
const choose = func (flag: Bool) -> (input: U32): Choice => return do:
  let row = {value: input}
  row.value := @u32.add self 1
  if flag:
    return $Count row.value
  return $Pair {x: row.value, y: 17}
const total = func (input: U32): U32 => return do:
  let values: Array U32 = #[input, @u32.add input 1]
  return @u32.add values[0] values[1]
io const answer = func (bits: U32): Array U32 => return do:
  let marker: Array U32 = #[bits]
  let (input,a,b,c) = @simd.u32x4.from_bits (bits,bits,bits,bits)
  let result = floating input
  let (output,d,e,f) = @simd.f32x4.bits (result,result,result,result)
  unit ()
  unit ()
  let record = aggregate ()
  let again = aggregate ()
  let first = total marker[0]
  let second = total (@u32.add marker[0] 1)
  let choice = choose (@u32.eq (@u32.rem bits 2) 0) bits
  let selected = case choice of
    $Count value => value
    $Pair {x,y} => @u32.add x y
  return #[output,record.x,record.y,again.x,again.y,first,second,marker[0],selected]
"####,
        &without_prelude(),
    );
    for bits in [0u32, 1, 0x80000000, 0x3fc00000, 0x7fc01234, u32::MAX, 0] {
        let twice = bits.wrapping_mul(2);
        let selected = bits.wrapping_add(if bits % 2 != 0 { 18 } else { 1 });
        check(
            &mut guest,
            "answer",
            bits,
            words([
                bits ^ 0x80000000,
                7,
                3,
                7,
                3,
                twice.wrapping_add(1),
                twice.wrapping_add(3),
                bits,
                selected,
            ]),
        );
    }
}
