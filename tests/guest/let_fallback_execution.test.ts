import { deepEqual, throws } from "node:assert/strict";
import {compileAndRun,equal} from "./compile_helpers.ts";
const source = await Deno.readTextFile(new URL("./let_fallbacks.sq",import.meta.url));

for(const asynchronous of [false,true]) Deno.test(`diverging pattern fallback preserves selected values effects and recovery (${asynchronous?"JSPI":"sync"})`,async()=>{
      await compileAndRun(source,async native=>{
        const guest=native;
        {
          equal(guest.read("folded"),42);
          const call=async(name:string,arg:unknown)=>asynchronous?await guest.callAsync(name,arg):guest.call(name,arg);
          let calls=0;
          const capability=(result:number)=>asynchronous?guest.capabilityAsync({parameter:"Unit",result:"U32",call:async()=>{calls++;return result;}}):guest.capability({parameter:"Unit",result:"U32",call:()=>{calls++;return result;}});
          const bad=capability(0),good=capability(1);
          for(let i=0;i<100;i++){
            equal(await call("matching",null),42);
            for(const name of ["choose","branches","nested"]){
              equal(await call(name,true),42);
              let trapped=false;try{await call(name,false);}catch(error){if(!(error instanceof WebAssembly.RuntimeError))throw error;trapped=true;}
              equal(trapped,true);
            }
            equal(await call("floating",true),42.5);
            let trapped=false;try{await call("floating",false);}catch(error){if(!(error instanceof WebAssembly.RuntimeError))throw error;trapped=true;}
            equal(trapped,true);
            equal(await call("merged",false),42);
            if(!asynchronous)throws(()=>guest.call("merged",true),WebAssembly.RuntimeError);
            trapped=false;try{await call("observed",bad);}catch(error){if(!(error instanceof WebAssembly.RuntimeError))throw error;trapped=true;}
            equal(trapped,true);equal(calls,3*i+2);
            equal(await call("observed",good),42);equal(calls,3*i+3);
          }
        }
      },{prelude:"none",asynchronous});
});

Deno.test("nested inlined Maybe returns preserve fused let-else slot across multiple return branches", async () => {
  const nestedSource = `
private func inner (x: F32): Maybe F32 =>
  if x == 0.0:
    return $Nothing
  return $Some (x * 2.0 + 1.0)

private func outer (flag: U32) -> (x: F32): Maybe F32 =>
  if flag == 1:
    return inner (x + 10.0)
  return inner x

io probe (mode: U32): #[F32] =>
  let a = 0.0
  let ok_a = 0.0
  let $Some v1 = outer 1 3.0 else:
    return #[99.0]
  a := v1
  ok_a := 1.0
  let b = 0.0
  let ok_b = 0.0
  if mode == 0:
    let $Some v2 = outer 0 4.0 else:
      return #[a, ok_a, 0.0, 0.0]
    b := v2
    ok_b := 1.0
  else:
    let $Some v2 = outer 0 0.0 else:
      return #[a, ok_a, -1.0, 0.0]
    b := v2
    ok_b := 1.0
  return #[a, ok_a, b, ok_b]
`;
  await compileAndRun(nestedSource, (guest) => {
    deepEqual(Array.from(guest.call("probe", 0) as Float32Array), [27, 1, 9, 1]);
    deepEqual(Array.from(guest.call("probe", 1) as Float32Array), [27, 1, -1, 0]);
  });
});
