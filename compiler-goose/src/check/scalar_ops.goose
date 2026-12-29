// Which scalar operations have a machine instruction, and scalar constant
// folding, for the checker's numeric and package proofs.
namespace squid_check_scalar_ops;
import .core;
import support.native;
type Op=squid_check_core::Op;

// Whether `op` is one scalar instruction on F32 operands (`floating`) or on
// U32 and Bool operands.
fn supported(op:Op,floating:bool)->bool {
 match op {
  add,sub,mul,div,equal,not_equal,less,less_equal,greater,greater_equal,convert_u32_f32,convert_f32_u32=>{return true;},
  rem,bit_and,bit_or,bit_xor,shift_left,shift_right,rotl,rotr,from_bits,not_=>{return !floating;},
  neg,abs,ceil,floor,trunc,sqrt,min,max,bits=>{return floating;},
  _=>{return false;},
 }
}

// Constant folding of a scalar operation on two U32 operands, as the guest
// computes it: `value` with the U32 result, `not_u32` when the result has
// another type (a comparison or a conversion to F32), or `none` when the
// guest has no such U32 instruction or would trap (division by zero).
enum Fold {value,not_u32,none}
fn foldU32(op:Op,a:u32,b:u32)->Fold,u32 {
 match op {
  equal,not_equal,less,less_equal,greater,greater_equal,convert_u32_f32,from_bits=>{return Fold.not_u32,0;},
  div,rem=>{if b==0 {return Fold.none,0;}},
  _=>{},
 }
 match op {
  add=>{return Fold.value,(a as u64+b as u64) as! u32;},
  sub=>{return Fold.value,(a as u64+4294967296-b as u64) as! u32;},
  mul=>{return Fold.value,(a as u64*b as u64) as! u32;},
  div=>{return Fold.value,a/b;},
  rem=>{return Fold.value,a%b;},
  bit_and=>{return Fold.value,a&b;},
  bit_or=>{return Fold.value,a|b;},
  bit_xor=>{return Fold.value,a^b;},
  shift_left=>{return Fold.value,a<<(b&31);},
  shift_right=>{return Fold.value,a>>(b&31);},
  rotl=>{let s=b&31; if s==0 {return Fold.value,a;} return Fold.value,(a<<s)|(a>>(32-s));},
  rotr=>{let s=b&31; if s==0 {return Fold.value,a;} return Fold.value,(a>>s)|(a<<(32-s));},
  convert_f32_u32=>{return Fold.value,truncate(squid_native::f32_from_bits(a));},
  _=>{return Fold.none,0;},
 }
}
// Round each operation to binary32 before its caller uses the result.
// Rule 6 canonicalizes arithmetic NaNs. Sign operations preserve the payload.
fn foldF32(op: Op, a: u32, b: u32) -> u32, bool {
 let x = squid_native::f32_from_bits(a);
 let y = squid_native::f32_from_bits(b);
 var result: f32 = 0.0;
 match op {
  add => { result = x + y; }, sub => { result = x - y; },
  mul => { result = x * y; }, div => { result = x / y; },
  neg => { return a ^ 0x80000000, true; },
  abs => { return a & 0x7fffffff, true; },
  ceil => { result = ceil(x); }, floor => { result = floor(x); },
  trunc => { result = trunc(x); }, sqrt => { result = sqrt(x); },
  min, max => {
   if x != x || y != y { return 0x7fc00000, true; }
   if x == 0.0 && y == 0.0 {
    if op == Op.min { return a | b, true; }
    return a & b, true;
   }
   if op == Op.min { result = min(x, y); }
   else { result = max(x, y); }
  },
  from_bits => { return a, true; },
  convert_u32_f32 => { result = a; },
  convert_i32_f32 => { result = a as! i32; },
  _ => { return 0, false; },
 }
 if result != result { return 0x7fc00000, true; }
 return squid_native::f32_bits(result), true;
}

fn truncate(x:f32)->u32 {
 if x!=x||x<=0.0 {return 0;}
 if x>=4294967296.0 {return 0xffffffff;}
 return x as! u32;
}
