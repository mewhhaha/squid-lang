import { instantiateGuest } from "../../host/guest.ts";
import { strictEqual } from "node:assert/strict";
export const producerSource = `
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
`;
export const consumerSource = `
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
`;
const compiler=Deno.args[0]??new URL("../../compiler-goose/build/squidc-goose",import.meta.url).pathname;
for(const asynchronous of [false,true])Deno.test(`imported callable record constructors retain source arrows, captures and State argument order (${asynchronous?"JSPI":"sync"})`,async()=>{
 const dir=await Deno.makeTempDir({dir:new URL("../../build",import.meta.url).pathname,prefix:"squid-constructor-import-"});
 try{
  await Deno.writeTextFile(dir+"/model.sq",producerSource);await Deno.writeTextFile(dir+"/main.sq",consumerSource);
  const result=await new Deno.Command(compiler,{args:["build-project",dir+"/main.sq",dir+"/program.wasm","--prelude","none"],stdout:"piped",stderr:"piped"}).output();
  const text=new TextDecoder().decode(result.stdout);if(!result.success)throw new Error(text+new TextDecoder().decode(result.stderr));
  const metrics=text.trim().split("\n").map(line=>JSON.parse(line)).find(row=>row.kind==="compilation");strictEqual(metrics.memory.live_bytes,metrics.memory.coverage==="unavailable"?null:0);
  const bytes=await Deno.readFile(dir+"/program.wasm");strictEqual(WebAssembly.validate(bytes),true);
  const guest=await instantiateGuest(bytes,{asynchronous});
  try{
   strictEqual(guest.read("folded"),21);
   for(let iteration=0;iteration<100;iteration++){
    for(const value of [0,40,0x80000000,0xffffffff]){
     strictEqual(asynchronous?await guest.callAsync("unsigned",value):guest.call("unsigned",value),value);
     strictEqual(asynchronous?await guest.callAsync("tuple",value):guest.call("tuple",value),Math.fround(Math.fround(value)+2.5));
    }
    for(const value of [0,-0,2.5,42.5,Infinity,NaN])for(const name of ["floating","captured"])strictEqual(asynchronous?await guest.callAsync(name,value):guest.call(name,value),value);
    strictEqual(asynchronous?await guest.callAsync("ordered",null):guest.call("ordered",null),21);
   }
  }finally{guest.dispose();}
 }finally{await Deno.remove(dir,{recursive:true});}
});
