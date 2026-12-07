namespace squid_check_trait_patterns;
import check.effects;
import check.types;
import reuse.principal_interface;
import support.error;

import dictionary;
type Store=squid_check_types::Store;
type Declaration=squid_reuse_principal_interface::Implementation;
type Error=squid_error::Error;
struct Instance { head: squid_check_types::List }
struct Work { id: u32,row: bool=false,depth: i64=0 }
fn chargeGraph(store: Store&,root: u32) -> Error {
 // Fast path for single-node leaves (primitives, vars, 0-arg nominals).
 {
  let e = store.chargeProjection();
  if e != squid_error::Error.none { return e; }
  let first = store.node(store.head(root, 0));
  let ftag = first.tag;
  if ftag != squid_check_types::Tag.function && ftag != squid_check_types::Tag.provider &&
     ftag != squid_check_types::Tag.array && ftag != squid_check_types::Tag.state_provider &&
     ftag != squid_check_types::Tag.product && ftag != squid_check_types::Tag.record &&
     ftag != squid_check_types::Tag.projection &&
     (ftag != squid_check_types::Tag.nominal || store.nominalArguments(first).len == 0) {
   return squid_error::Error.none;
  }
 }
 var stack: Work[16] = [Work {id:0}; 16];
 var stack_len: i64 = 0;
 var overflow: Work[>..<] = [];
 var seen_few: u64[16] = [0; 16];
 var seen_few_len: i64 = 1;
 seen_few[0] = root as u64;
 var seen: dictionary<u64,bool> = dictionary<u64,bool>{};
 {
  let first = store.node(store.head(root, 0));
  let ftag = first.tag;
  if ftag==squid_check_types::Tag.function||ftag==squid_check_types::Tag.provider { stack[stack_len]=Work {first.c,true,1}; stack_len+=1; }
  if ftag==squid_check_types::Tag.function { stack[stack_len]=Work {id:first.a,depth:1}; stack_len+=1; stack[stack_len]=Work {id:first.b,depth:1}; stack_len+=1; }
  else if ftag==squid_check_types::Tag.array||ftag==squid_check_types::Tag.provider { stack[stack_len]=Work {id:first.a,depth:1}; stack_len+=1; }
  else if ftag==squid_check_types::Tag.state_provider { stack[stack_len]=Work {id:first.a,depth:1}; stack_len+=1; stack[stack_len]=Work {id:first.b,depth:1}; stack_len+=1; stack[stack_len]=Work {id:first.c,depth:1}; stack_len+=1; }
  else if ftag==squid_check_types::Tag.product { for child in store.list(squid_check_types::List {first.a,first.b}) { if stack_len<16 { stack[stack_len]=Work {id:child,depth:1}; stack_len+=1; } else { overflow.push(Work {id:child,depth:1}); } } }
  else if ftag==squid_check_types::Tag.record { for index in 0..first.b { let w=Work {id:store.recordField(first,index).ty,depth:1}; if stack_len<16 { stack[stack_len]=w; stack_len+=1; } else { overflow.push(w); } } }
  else if ftag==squid_check_types::Tag.nominal||ftag==squid_check_types::Tag.projection { for child in store.nominalArguments(first) { let w=Work {id:child,depth:1}; if stack_len<16 { stack[stack_len]=w; stack_len+=1; } else { overflow.push(w); } } }
 }
 while stack_len!=0 || overflow.len!=0 {
  var work = Work {id:0};
  if overflow.len!=0 { work=overflow[overflow.len-1]; overflow.resize(overflow.len-1); }
  else { stack_len-=1; work=stack[stack_len]; }
  let e=store.chargeProjection(); if e!=squid_error::Error.none { return e; } if work.depth>=256 { return squid_error::Error.type_limit; }
  var key=work.id as u64; if work.row { key|=0x100000000; }
  if seen_few_len<16 {
   var dup=false; for si in 0..seen_few_len { if seen_few[si]==key { dup=true; break; } }
   if dup { continue; } seen_few[seen_few_len]=key; seen_few_len+=1;
  } else {
   if seen.count==0 { for prior in seen_few { seen.insert(prior,true); } }
   if seen.contains(key) { continue; } seen.insert(key,true);
  }
  if work.row { for label in store.rowLabels(work.id) { let err=store.chargeProjection(); if err!=squid_error::Error.none { return err; } for argument in store.operationArguments(label) { let w=Work {id:argument,depth:work.depth+1}; if stack_len<16 { stack[stack_len]=w; stack_len+=1; } else { overflow.push(w); } } } continue; }
  let value=store.node(store.head(work.id,0)); let tag=value.tag;
  if tag==squid_check_types::Tag.function||tag==squid_check_types::Tag.provider { let w=Work {value.c,true,work.depth+1}; if stack_len<16 { stack[stack_len]=w; stack_len+=1; } else { overflow.push(w); } }
  if tag==squid_check_types::Tag.function {
   let wa=Work {id:value.a,depth:work.depth+1}; if stack_len<16 { stack[stack_len]=wa; stack_len+=1; } else { overflow.push(wa); }
   let wb=Work {id:value.b,depth:work.depth+1}; if stack_len<16 { stack[stack_len]=wb; stack_len+=1; } else { overflow.push(wb); }
  }
  else if tag==squid_check_types::Tag.array||tag==squid_check_types::Tag.provider { let w=Work {id:value.a,depth:work.depth+1}; if stack_len<16 { stack[stack_len]=w; stack_len+=1; } else { overflow.push(w); } }
  else if tag==squid_check_types::Tag.state_provider { let children: u32[3]=[value.a,value.b,value.c]; for child in children { let w=Work {id:child,depth:work.depth+1}; if stack_len<16 { stack[stack_len]=w; stack_len+=1; } else { overflow.push(w); } } }
  else if tag==squid_check_types::Tag.product { for child in store.list(squid_check_types::List {value.a,value.b}) { let w=Work {id:child,depth:work.depth+1}; if stack_len<16 { stack[stack_len]=w; stack_len+=1; } else { overflow.push(w); } } }
  else if tag==squid_check_types::Tag.record { for index in 0..value.b { let w=Work {id:store.recordField(value,index).ty,depth:work.depth+1}; if stack_len<16 { stack[stack_len]=w; stack_len+=1; } else { overflow.push(w); } } }
  else if tag==squid_check_types::Tag.nominal||tag==squid_check_types::Tag.projection { for child in store.nominalArguments(value) { let w=Work {id:child,depth:work.depth+1}; if stack_len<16 { stack[stack_len]=w; stack_len+=1; } else { overflow.push(w); } } }
 }
 return squid_error::Error.none;
}
fn typeBinders(store: Store&,declaration: Declaration) -> u32[>..],Error { var result: u32[>..]=[]; for value in store.list(declaration.variables) { result.push(store.head(value,0)); } return result,squid_error::Error.none; }
fn instantiate(store: Store&,declaration: Declaration,variables: u32[>..<]&) -> Instance,Error {
 let err=store.chargeProjection(); if err!=squid_error::Error.none { return default<Instance>(),err; }
 let var_len = declaration.variables.len as i64;
 let head_len = declaration.head.len as i64;
 let variable_start=variables.len;
 if var_len <= 16 && head_len <= 16 {
  var old: u32[16] = [0; 16];
  var before: u32[16] = [0; 16];
  var head: u32[16] = [0; 16];
  for value, index in store.list(declaration.variables) { old[index] = store.head(value, 0); }
  for i in 0..var_len { let id, error = store.fresh(); if error != squid_error::Error.none { return default<Instance>(), error; } variables.push(id); }
  for root, index in store.list(declaration.head) { before[index] = root; }
  for i in 0..head_len {
   let root = before[i];
   let failure = chargeGraph(store, root); if failure != squid_error::Error.none { return default<Instance>(), failure; }
   let resolved, e1 = store.resolve(root, 0); if e1 != squid_error::Error.none { return default<Instance>(), e1; }
   if var_len == 0 { head[i] = resolved; }
   else {
    let substituted, e2 = store.substituteWithRows(resolved, old[..var_len], variables[variable_start..], [], []);
    if e2 != squid_error::Error.none { return default<Instance>(), e2; }
    head[i] = substituted;
   }
  }
  let list, e3 = store.saveList(head[..head_len]); if e3 != squid_error::Error.none { return default<Instance>(), e3; }
  return Instance {list}, squid_error::Error.none;
 }
 let old,e=typeBinders(store,declaration); if e!=squid_error::Error.none { return default<Instance>(),e; }
 for i in 0..old.len { let id,error=store.fresh(); if error!=squid_error::Error.none { return default<Instance>(),error; } variables.push(id); }
 var before: u32[>..]=[]; before.append(store.list(declaration.head)); var head: u32[>..]=[];
 for root in before { let failure=chargeGraph(store,root); if failure!=squid_error::Error.none { return default<Instance>(),failure; } let resolved,e1=store.resolve(root,0); if e1!=squid_error::Error.none { return default<Instance>(),e1; } if old.len==0 { head.push(resolved); } else { let substituted,e2=store.substituteWithRows(resolved,old,variables[variable_start..],[],[]); if e2!=squid_error::Error.none { return default<Instance>(),e2; } head.push(substituted); } }
 let list,e3=store.saveList(head); if e3!=squid_error::Error.none { return default<Instance>(),e3; } return Instance {list},squid_error::Error.none;
}
fn instantiateFast(store: Store&,declaration: Declaration) -> Instance,Error {
 let err=store.chargeProjection(); if err!=squid_error::Error.none { return default<Instance>(),err; }
 let var_len = declaration.variables.len as i64;
 let head_len = declaration.head.len as i64;
 if var_len <= 16 && head_len <= 16 {
  var old: u32[16] = [0; 16];
  var fresh_vars: u32[16] = [0; 16];
  var before: u32[16] = [0; 16];
  var head: u32[16] = [0; 16];
  for value, index in store.list(declaration.variables) { old[index] = store.head(value, 0); }
  for i in 0..var_len { let id, error = store.fresh(); if error != squid_error::Error.none { return default<Instance>(), error; } fresh_vars[i] = id; }
  for root, index in store.list(declaration.head) { before[index] = root; }
  for i in 0..head_len {
   let root = before[i];
   let failure = chargeGraph(store, root); if failure != squid_error::Error.none { return default<Instance>(), failure; }
   let resolved, e1 = store.resolve(root, 0); if e1 != squid_error::Error.none { return default<Instance>(), e1; }
   if var_len == 0 { head[i] = resolved; }
   else {
    let substituted, e2 = store.substituteWithRows(resolved, old[..var_len], fresh_vars[..var_len], [], []);
    if e2 != squid_error::Error.none { return default<Instance>(), e2; }
    head[i] = substituted;
   }
  }
  let list, e3 = store.saveList(head[..head_len]); if e3 != squid_error::Error.none { return default<Instance>(), e3; }
  return Instance {list}, squid_error::Error.none;
 }
 var old_heap: u32[>..] = []; for value in store.list(declaration.variables) { old_heap.push(store.head(value, 0)); }
 var fresh_heap: u32[>..] = []; for i in 0..var_len { let id, error = store.fresh(); if error != squid_error::Error.none { return default<Instance>(), error; } fresh_heap.push(id); }
 var before_heap: u32[>..] = []; before_heap.append(store.list(declaration.head));
 var head_heap: u32[>..] = [];
 for root in before_heap {
  let failure = chargeGraph(store, root); if failure != squid_error::Error.none { return default<Instance>(), failure; }
  let resolved, e1 = store.resolve(root, 0); if e1 != squid_error::Error.none { return default<Instance>(), e1; }
  if var_len == 0 { head_heap.push(resolved); }
  else {
   let substituted, e2 = store.substituteWithRows(resolved, old_heap, fresh_heap, [], []);
   if e2 != squid_error::Error.none { return default<Instance>(), e2; }
   head_heap.push(substituted);
  }
 }
 let list, e3 = store.saveList(head_heap); if e3 != squid_error::Error.none { return default<Instance>(), e3; }
 return Instance {list}, squid_error::Error.none;
}
fn isConcreteRigidHead(n: squid_check_types::Node) -> bool {
 match n.tag {
  nominal => { return n.a != 0xffffffff; },
  absent, never, variable, array, projection, scoped, instance_selection => { return false; },
  erased_proof, forall, existential, bound, rigid, usage, instance_version => { return false; },
  _ => { return true; },
 }
}
fn matches(store: Store&,declaration: Declaration,actual: const u32[:]) -> bool,Error {
 if actual.len!=declaration.head.len { return false,squid_error::Error.none; }
 for root, index in actual {
  let ah = store.head(store.list(declaration.head)[index], 0);
  let bh = store.head(root, 0);
  if ah != bh {
   let an = store.node(ah);
   let bn = store.node(bh);
   if isConcreteRigidHead(an) && isConcreteRigidHead(bn) {
    if an.tag != bn.tag { return false, squid_error::Error.none; }
    if an.tag == squid_check_types::Tag.nominal && (an.a != bn.a || an.b != bn.b) { return false, squid_error::Error.none; }
    if (an.tag == squid_check_types::Tag.product || an.tag == squid_check_types::Tag.record) && an.b != bn.b { return false, squid_error::Error.none; }
    if an.tag == squid_check_types::Tag.type_constructor && (an.a != bn.a || an.b != bn.b) { return false, squid_error::Error.none; }
   }
  }
 }
 let point=store.mark();
 var roots_buf: u32[16] = [0; 16];
 var roots_heap: u32[>..] = [];
 if actual.len <= 16 { for r, idx in actual { roots_buf[idx] = r; } } else { roots_heap.append(actual); }
 let instance,e=instantiateFast(store,declaration); if e!=squid_error::Error.none { store.rollback(point); return false, e; }
 for index in 0..actual.len {
  let root = if actual.len <= 16 { roots_buf[index] } else { roots_heap[index] };
  let err=store.chargeProjection(); if err!=squid_error::Error.none { store.rollback(point); return false, err; }
  let error=store.unifyPattern(store.list(instance.head)[index],root);
  if error==squid_error::Error.out_of_memory||error==squid_error::Error.type_limit { store.rollback(point); return false, error; }
  if error!=squid_error::Error.none { store.rollback(point); return false, squid_error::Error.none; }
 }
 store.rollback(point); return true, squid_error::Error.none;
}
fn matchesRigid(store: Store&,declaration: Declaration,actual: const u32[:]) -> bool,Error {
 if actual.len!=declaration.head.len { return false,squid_error::Error.none; }
 for root, index in actual {
  let ah = store.head(store.list(declaration.head)[index], 0);
  let bh = store.head(root, 0);
  if ah != bh {
   let an = store.node(ah);
   let bn = store.node(bh);
   if isConcreteRigidHead(an) && isConcreteRigidHead(bn) {
    if an.tag != bn.tag { return false, squid_error::Error.none; }
    if an.tag == squid_check_types::Tag.nominal && (an.a != bn.a || an.b != bn.b) { return false, squid_error::Error.none; }
    if (an.tag == squid_check_types::Tag.product || an.tag == squid_check_types::Tag.record) && an.b != bn.b { return false, squid_error::Error.none; }
    if an.tag == squid_check_types::Tag.type_constructor && (an.a != bn.a || an.b != bn.b) { return false, squid_error::Error.none; }
   }
  }
 }
 let point=store.mark();
 var roots_buf: u32[16] = [0; 16];
 var roots_heap: u32[>..] = [];
 if actual.len <= 16 { for r, idx in actual { roots_buf[idx] = r; } } else { roots_heap.append(actual); }
 let product,e=if actual.len <= 16 { store.product(roots_buf[..actual.len]) } else { store.product(roots_heap) };
 if e!=squid_error::Error.none { store.rollback(point); return false, e; }
 let pack,error=store.resolve(product,0); if error!=squid_error::Error.none { store.rollback(point); return false, error; }
 let rigid,e1=store.freeVariables(pack); if e1!=squid_error::Error.none { store.rollback(point); return false, e1; }
 let instance,e3=instantiateFast(store,declaration); if e3!=squid_error::Error.none { store.rollback(point); return false, e3; }
 for index in 0..actual.len {
  let root = if actual.len <= 16 { roots_buf[index] } else { roots_heap[index] };
  let err=store.unifyPattern(store.list(instance.head)[index],root);
  if err==squid_error::Error.out_of_memory||err==squid_error::Error.type_limit { store.rollback(point); return false, err; }
  if err!=squid_error::Error.none { store.rollback(point); return false, squid_error::Error.none; }
 }
 for variable in rigid { if store.head(variable,0)!=variable { store.rollback(point); return false, squid_error::Error.none; } }
 store.rollback(point); return true, squid_error::Error.none;
}
fn overlap(store: Store&,a: Declaration,b: Declaration) -> bool,Error {
 let err=store.chargeProjection(); if err!=squid_error::Error.none { return false,err; } if a.contract!=b.contract||a.head.len!=b.head.len { return false,squid_error::Error.none; }
 for index in 0..a.head.len {
  let ah = store.head(store.list(a.head)[index], 0);
  let bh = store.head(store.list(b.head)[index], 0);
  if ah != bh {
   let an = store.node(ah);
   let bn = store.node(bh);
   if isConcreteRigidHead(an) && isConcreteRigidHead(bn) {
    if an.tag != bn.tag { return false, squid_error::Error.none; }
    if an.tag == squid_check_types::Tag.nominal && (an.a != bn.a || an.b != bn.b) { return false, squid_error::Error.none; }
    if (an.tag == squid_check_types::Tag.product || an.tag == squid_check_types::Tag.record) && an.b != bn.b { return false, squid_error::Error.none; }
    if an.tag == squid_check_types::Tag.type_constructor && (an.a != bn.a || an.b != bn.b) { return false, squid_error::Error.none; }
   }
  }
 }
 let point=store.mark();
 let left,e=instantiateFast(store,a); if e!=squid_error::Error.none { store.rollback(point); return false, e; }
 let right,error=instantiateFast(store,b); if error!=squid_error::Error.none { store.rollback(point); return false, error; }
 for index in 0..left.head.len { let charge=store.chargeProjection(); if charge!=squid_error::Error.none { store.rollback(point); return false, charge; } let failure=store.unifyPattern(store.list(left.head)[index],store.list(right.head)[index]); if failure==squid_error::Error.out_of_memory||failure==squid_error::Error.type_limit { store.rollback(point); return false, failure; } if failure!=squid_error::Error.none { store.rollback(point); return false, squid_error::Error.none; } } store.rollback(point); return true, squid_error::Error.none;
}
reusable[] var instance_words: u32[>..]=[];
fn instantiateInto(store: Store&,declaration: Declaration,variables: u32[:]) -> Instance,Error {
 if variables.len!=declaration.variables.len { return default<Instance>(),squid_error::Error.type_mismatch; }
 let charged=store.chargeProjection(); if charged!=squid_error::Error.none { return default<Instance>(),charged; }
 let old=instance_words.alloc_slice(variables.len); let before=instance_words.alloc_slice(declaration.head.len); let head=instance_words.alloc_slice(declaration.head.len);
 let result,error=instantiateRuns(store,declaration,variables,old,before,head);
 instance_words.free_slice(head); instance_words.free_slice(before); instance_words.free_slice(old); return result,error;
}
fn instantiateRuns(store: Store&,declaration: Declaration,variables: u32[:],old: u32[:],before: u32[:],head: u32[:]) -> Instance,Error {
 for value,index in store.list(declaration.variables) { old[index]=store.head(value,0); }
 for &variable in variables { let fresh,error=store.fresh(); if error!=squid_error::Error.none { return default<Instance>(),error; } variable=fresh; }
 for root,index in store.list(declaration.head) { before[index]=root; }
 for root,index in before {
  let charged=chargeGraph(store,root); if charged!=squid_error::Error.none { return default<Instance>(),charged; }
  let resolved,error=store.resolve(root,0); if error!=squid_error::Error.none { return default<Instance>(),error; }
  if old.len == 0 { head[index] = resolved; }
  else { let substituted,failure=store.substituteWithRows(resolved,old,variables,[],[]); if failure!=squid_error::Error.none { return default<Instance>(),failure; } head[index]=substituted; }
 }
 let list,error=store.saveList(head); if error!=squid_error::Error.none { return default<Instance>(),error; } return Instance {list},squid_error::Error.none;
}
