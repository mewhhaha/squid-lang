// Source contract: source operator checks. Validation follows
// lowering order, with lexical-prefix restoration and explicit context authority.
namespace squid_parse_source_operators;
namespace err = squid_error;
namespace ast = squid_parse_ast;
namespace buffers = squid_support_pooled_buffer;
import .ast;
import .symbols;
import support.error;
import support.pooled_buffer;
type Id=u32;
type Symbol=squid_parse_symbols::Symbol;
type Error=err::Error;
type Tree=ast::Tree;
type Pool=squid_parse_symbols::Pool;
type Code=u32;
type Terminator=u32;
let terminator_none: Terminator=0; let terminator_return: Terminator=1;
let terminator_break: Terminator=2; let terminator_continue: Terminator=3;
let record_target_record: u32=0; let record_target_other: u32=1; let record_target_missing: u32=2;
struct Issue {
 code: Code=0, node: Id=0, point: u32=0, symbol: Symbol=0,
 implicit_type_witness: bool=false, terminator: Terminator=0,
 has_numeric_literal: bool=false, numeric_literal: ast::NumericFault=ast::NumericFault {0,0,ast::Span {},0}
}
fn origin(tree: const Tree&,id: Id) -> u32 { let ast_visit_1_count=tree.operator_origins.items.len;for ast_visit_1_index in 0..ast_visit_1_count {let item=tree.operator_origins.items[ast_visit_1_index]; if item.node==id { return item.span.start; } } return tree.span(id).start; }
fn numeric_issue(tree: const Tree&,id: Id,point: u32) -> Issue {
 let fault=tree.numeric_fault(id); var code=c_float_literal;
 if fault.code==ast::numericcode_integer_range { code=c_integer_range; } else if fault.code==ast::numericcode_float_range { code=c_float_range; }
 return Issue {code:code,node:id,point:point,has_numeric_literal:true,numeric_literal:fault};
}
fn named(pool: const Pool&,symbol: Symbol) -> bool {
 if pool.get(symbol).len==0 { return false; } let c=pool.get(symbol)[0]; return (c>='a'&&c<='z')||(c>='A'&&c<='Z')||c=='_';
}
struct Validator {
 issue: Issue=Issue {}, has_issue: bool=false,
 pattern_scope: i64=-1, record_constructor: Symbol=0, loops: i64=0,
 // The next lambda is one of the entry point's own parameters.
 entry_header: bool=false,
 // Inside an entry point's own body, where no caller can have a `do` block.
 entry_body: bool=false,
 // The next scope opens with the pattern of an `if let` or `while let`.
 new_pattern: bool=false,
 // Where the locals of the innermost function start.
 function_start: i64=0,
 // Locals below this position were visible on entry to the innermost let RHS.
 let_start: i64=0,
 // The body of the last lambda entered. A second parameter of the same
 // function is a lambda there that starts at its parameter.
 lambda_body: Id=0,
 failure: Error=Error.none
}
fn annotations_stopped<C>(self_: Validator&,tree: const Tree&,pool: const Pool&,context: C&,locals: ScratchIdBuffer&) -> bool { return self_.failure!=Error.none||context.source_annotations_stopped(); }
fn validate_controls<C>(self_: Validator&,tree: const Tree&,pool: const Pool&,context: C&,locals: ScratchIdBuffer&) -> bool { return context.source_control_validation(); }
fn stopped<C>(self_: Validator&,tree: const Tree&,pool: const Pool&,context: C&,locals: ScratchIdBuffer&) -> bool { return self_.has_issue||annotations_stopped(self_,tree,pool,context,locals); }
fn fail<C>(self_: Validator&,tree: const Tree&,pool: const Pool&,context: C&,locals: ScratchIdBuffer&,code: Code,id: Id,point: u32,symbol: Symbol) {
 if !stopped(self_,tree,pool,context,locals) { self_.issue=Issue {code:code,node:id,point:point,symbol:symbol}; self_.has_issue=true; }
}
fn numeric_failure<C>(self_: Validator&,tree: const Tree&,pool: const Pool&,context: C&,locals: ScratchIdBuffer&,id: Id) { if stopped(self_,tree,pool,context,locals) { return; } self_.issue=numeric_issue(tree,id,context.source_literal_point(id)); self_.has_issue=true; }
// A dotted access may still be one symbol at source validation.
fn local_index(pool: const Pool&,locals: ScratchIdBuffer&,symbol: Symbol,end: i64) -> i64 {
 if end==0 { return -1; }
 var i=end;
 while i!=0 { i--; if locals.items[i]==symbol { return i; } }
 let text=pool.get(symbol);
 for index in 0..text.len {
  if text[index]!='.' { continue; }
  let root,found=pool.lookup(text[..index]);
  if found {
   var j=end;
   while j!=0 { j--; if locals.items[j]==root { return j; } }
  }
  break;
 }
 return -1;
}
fn local<C>(self_: Validator&,tree: const Tree&,pool: const Pool&,context: C&,locals: ScratchIdBuffer&,symbol: Symbol) -> bool {
 let end=if self_.pattern_scope>=0 {self_.pattern_scope} else {locals.len};
 return local_index(pool,locals,symbol,end)>=0;
}
fn name<C>(self_: Validator&,tree: const Tree&,pool: const Pool&,context: C&,locals: ScratchIdBuffer&,symbol: Symbol,id: Id,point: u32) {
 if stopped(self_,tree,pool,context,locals)||context.source_editor_probe(id) { return; }
 if !local(self_,tree,pool,context,locals,symbol) { let exists,err=context.source_value_exists(symbol); self_.failure=err; if err==Error.none&&!exists { fail(self_,tree,pool,context,locals,c_unknown_value,id,point,symbol); } }
}
fn bind<C>(self_: Validator&,tree: const Tree&,pool: const Pool&,context: C&,locals: ScratchIdBuffer&,symbol: Symbol) { if !stopped(self_,tree,pool,context,locals)&&symbol!=0&&pool.get(symbol)!="_" { locals.push(symbol); } }
fn record_target<C>(self_: Validator&,tree: const Tree&,pool: const Pool&,context: C&,locals: ScratchIdBuffer&,id: Id,symbol: Symbol) -> bool {
 if stopped(self_,tree,pool,context,locals) { return false; } let point=tree.span(id).start+1;
 if context.source_private_constructor(symbol) { fail(self_,tree,pool,context,locals,c_private_access,id,point,symbol); return false; }
 var end=locals.len; if self_.pattern_scope>=0 { end=self_.pattern_scope; }
 for item in locals.items[..end] { if item==symbol { fail(self_,tree,pool,context,locals,c_record_constructor,id,point,0); return false; } }
 let target,err=context.source_record_target(symbol); self_.failure=err; if err!=Error.none { return false; }
 if target==record_target_record { return true; } if target==record_target_other { fail(self_,tree,pool,context,locals,c_record_constructor,id,point,0); } else { fail(self_,tree,pool,context,locals,c_unknown_constructor,id,point,symbol); } return false;
}
fn type_application<C>(self_: Validator&,tree: const Tree&,pool: const Pool&,context: C&,locals: ScratchIdBuffer&,id: Id) -> bool {
 var head=id;
 loop { let n=tree.node(head); if n.tag==a_apply||n.tag==a_group { head=n.a; } else if n.tag==a_name { return !local(self_,tree,pool,context,locals,n.a)&&context.source_type_application(n.a); } else { return false; } }
}
fn pattern<C>(self_: Validator&,tree: const Tree&,pool: const Pool&,context: C&,locals: ScratchIdBuffer&,id: Id,depth: i64) {
 let previous=self_.pattern_scope; if previous<0 { self_.pattern_scope=locals.len; }
 pattern_result(self_,tree,pool,context,locals,id,depth); self_.pattern_scope=previous;
}
fn pattern_names<C>(self_: Validator&,tree: const Tree&,pool: const Pool&,context: C&,locals: ScratchIdBuffer&,id: Id,depth: i64) { let saved=locals.len; pattern(self_,tree,pool,context,locals,id,depth); locals.resize(saved); }
fn unique_pattern<C>(self_: Validator&,tree: const Tree&,pool: const Pool&,context: C&,locals: ScratchIdBuffer&,first_start:i64,first_end:i64,second_start:i64,second_end:i64,id: Id) {
 assert(first_start>=0 && first_start<=first_end && first_end<=locals.len);
 assert(second_start>=0 && second_start<=second_end && second_end<=locals.len);
 for first in first_start..first_end {let a=locals.items[first];for second in second_start..second_end {let b=locals.items[second];if a==b {fail(self_,tree,pool,context,locals,c_duplicate_pattern_binding,id,tree.span(id).start,0);return;}}}
}
// A new local cannot reuse the name of a parameter or local that the same
// function can still see. `:=` replaces those. The new names start at `start`.
fn new_names<C>(self_: Validator&,tree: const Tree&,pool: const Pool&,context: C&,locals: ScratchIdBuffer&,start: i64,id: Id) {
 if stopped(self_,tree,pool,context,locals) { return; }
 for symbol in locals.items[start..locals.len] {
  for earlier in locals.items[self_.function_start..start] { if earlier==symbol { fail(self_,tree,pool,context,locals,c_reused_name,id,tree.span(id).start,0); return; } }
 }
}
recursive fn pattern_result<C>(self_: Validator&,tree: const Tree&,pool: const Pool&,context: C&,locals: ScratchIdBuffer&,id: Id,depth: i64) {
 if id==0||stopped(self_,tree,pool,context,locals) { return; } if depth>=1024 { fail(self_,tree,pool,context,locals,c_nesting_limit,id,tree.span(id).start,0); return; }
 let n=tree.node(id);
 if n.tag==a_numeric_error { numeric_failure(self_,tree,pool,context,locals,id); }
 else if n.tag==a_pattern_name { if pool.get(n.a)=="own" { fail(self_,tree,pool,context,locals,c_own_name,id,tree.span(id).start,0); return; } bind(self_,tree,pool,context,locals,n.a); }
 else if n.tag==a_pattern_field { if n.b==0 { bind(self_,tree,pool,context,locals,n.a); } else { pattern_result(self_,tree,pool,context,locals,n.b,depth+1); } }
 else if n.tag==a_pattern_constructor {
  if n.b!=0&&tree.node(n.b).tag==a_pattern_record { if !record_target(self_,tree,pool,context,locals,id,n.a) { return; } } else { name(self_,tree,pool,context,locals,n.a,id,tree.span(id).start+1); }
  let previous=self_.record_constructor; self_.record_constructor=n.a; pattern_result(self_,tree,pool,context,locals,n.b,depth+1); self_.record_constructor=previous;
 } else if n.tag==a_pattern_rest { if n.a!=0 { pattern_result(self_,tree,pool,context,locals,n.a,depth+1); } }
 else if n.tag==a_rebind_let { if n.a!=0 { pattern_result(self_,tree,pool,context,locals,n.a,depth+1); } }
 else if n.tag==a_pattern_product||n.tag==a_pattern_record||n.tag==a_pattern_array {
  let base=locals.len; let ast_children_source=id;let ast_children_count=tree.children(ast_children_source).len;
  let ast_visit_2_source=ast_children_source;let ast_visit_2_count=tree.children(ast_visit_2_source).len;for index in 0..ast_visit_2_count {let child=tree.children(ast_visit_2_source)[index];
   if n.tag==a_pattern_record {
    let field=tree.node(child).a; let known,has_known=context.source_record_field_exists(self_.record_constructor,field);
    if has_known&&!known { fail(self_,tree,pool,context,locals,c_unknown_record_field,child,tree.span(child).start,field); return; }
    let ast_visit_3_source=ast_children_source;let ast_visit_3_start=0;let ast_visit_3_count=tree.children(ast_visit_3_source)[ast_visit_3_start..index].len;for ast_visit_3_index in 0..ast_visit_3_count {let earlier=tree.children(ast_visit_3_source)[ast_visit_3_start+ast_visit_3_index]; if tree.node(earlier).a==field { fail(self_,tree,pool,context,locals,c_duplicate_record_field,child,tree.span(child).start,field); return; } }
   }
   let start=locals.len; pattern_result(self_,tree,pool,context,locals,child,depth+1); if stopped(self_,tree,pool,context,locals) { return; }
   unique_pattern(self_,tree,pool,context,locals,base,start,start,locals.len,child); if stopped(self_,tree,pool,context,locals) { return; }
  }
 } else if n.tag==a_pattern_row {
  var starts=Scratchi64Buffer {};  let ast_children_source=id;let ast_children_count=tree.children(ast_children_source).len;
  let ast_visit_4_source=ast_children_source;let ast_visit_4_count=tree.children(ast_visit_4_source).len;for ast_visit_4_index in 0..ast_visit_4_count {let child=tree.children(ast_visit_4_source)[ast_visit_4_index]; starts.push(locals.len); pattern_result(self_,tree,pool,context,locals,child,depth+1); if stopped(self_,tree,pool,context,locals) { starts.deinit(); return; } }
  starts.push(locals.len); var index=ast_children_count;
  while index!=0 { index--; unique_pattern(self_,tree,pool,context,locals,starts.items[index],starts.items[index+1],starts.items[index+1],locals.len,tree.children(ast_children_source)[index]); if stopped(self_,tree,pool,context,locals) { starts.deinit(); return; } }
  starts.deinit(); } else if n.tag==a_pattern_value { name(self_,tree,pool,context,locals,n.a,id,tree.span(id).start+1); }
}
// Check the source target before iteration or tuple lowering can give it
// another name. A fork or a local parameter introduces a new binding.
fn write_target<C>(self_: Validator&,tree: const Tree&,pool: const Pool&,context: C&,locals: ScratchIdBuffer&,target: Id) {
 if self_.let_start==0 { return; }
 var root=target;
 loop {
  let n=tree.node(root);
  if n.tag==a_field_access||n.tag==a_index_access||n.tag==a_group||n.tag==ast::tag_comptime_project { root=n.a; continue; }
  if n.tag==a_apply {
   let first=tree.node(n.a);
   if first.tag!=a_apply { return; }
   let op=tree.node(first.a);
   if op.tag!=a_intrinsic { return; }
   let name=pool.get(op.a);
   if name!="@storage.read"&&name!="@array.get" { return; }
   root=first.b;
   continue;
  }
  if n.tag!=a_name&&n.tag!=a_pattern_name { return; }
  let i=local_index(pool,locals,n.a,locals.len);
  if i>=0&&i<self_.let_start { fail(self_,tree,pool,context,locals,c_let_capture,root,tree.span(root).start,n.a); }
  return;
 }
}
struct Deferred { node: Id, locals: i64 }
recursive fn suite<C>(self_: Validator&,tree: const Tree&,pool: const Pool&,context: C&,locals: ScratchIdBuffer&,source:Id,depth: i64) {
 var deferred=ScratchDeferredBuffer {};
 let count=tree.children(source).len;
 for index in 0..count {let child=tree.children(source)[index];
  if stopped(self_,tree,pool,context,locals) { deferred.deinit(); return; } let n=tree.node(child); var terminator=terminator_none;
  if n.tag==a_return_stmt||n.tag==a_function_return_stmt { terminator=terminator_return; }
  else if n.tag==a_break_stmt { terminator=terminator_break; }
  else if n.tag==a_continue_stmt { terminator=terminator_continue; }
  if terminator!=terminator_none&&index+1<count { let following=tree.children(source)[index+1]; fail(self_,tree,pool,context,locals,c_unreachable_statement,following,tree.span(following).start,0); if self_.has_issue { self_.issue.terminator=terminator; } deferred.deinit(); return; }
  if n.tag==a_for_stmt {
   if ast::for_is_in_place(tree,child) { write_target(self_,tree,pool,context,locals,n.b); }
   let body=tree.extra.items[n.c+1]; loop_scope(self_,tree,pool,context,locals,n.a,body,depth+1); deferred.push(Deferred {child,locals.len});
  } else if n.tag==a_range_stmt { loop_scope(self_,tree,pool,context,locals,0,n.c,depth+1); deferred.push(Deferred {child,locals.len}); }
  else { walk(self_,tree,pool,context,locals,child,depth+1); }
  if stopped(self_,tree,pool,context,locals) { deferred.deinit(); return; }
 }
 var index=deferred.len;
 while index!=0 {
  index--; let item=deferred.items[index]; locals.resize(item.locals); let n=tree.node(item.node);
  if n.tag==a_for_stmt { walk(self_,tree,pool,context,locals,n.b,depth+1); walk(self_,tree,pool,context,locals,tree.extra.items[n.c],depth+1); }
  else { walk(self_,tree,pool,context,locals,n.a,depth+1); walk(self_,tree,pool,context,locals,n.b,depth+1); } if stopped(self_,tree,pool,context,locals) { deferred.deinit(); return; }
 }
 deferred.deinit(); }
recursive fn scope<C>(self_: Validator&,tree: const Tree&,pool: const Pool&,context: C&,locals: ScratchIdBuffer&,pattern_id: Id,body: Id,depth: i64) { let saved=locals.len; pattern(self_,tree,pool,context,locals,pattern_id,depth); if self_.new_pattern { self_.new_pattern=false; new_names(self_,tree,pool,context,locals,saved,pattern_id); } walk(self_,tree,pool,context,locals,body,depth); locals.resize(saved); }
recursive fn loop_scope<C>(self_: Validator&,tree: const Tree&,pool: const Pool&,context: C&,locals: ScratchIdBuffer&,pattern_id: Id,body: Id,depth: i64) { self_.loops++; scope(self_,tree,pool,context,locals,pattern_id,body,depth); self_.loops--; }
fn operator<C>(self_: Validator&,tree: const Tree&,pool: const Pool&,context: C&,locals: ScratchIdBuffer&,symbol: Symbol,is_named: bool,id: Id) {
 if pool.get(symbol)=="and"||pool.get(symbol)=="or" { return; }
 if stopped(self_,tree,pool,context,locals)||context.source_editor_probe(id) { return; }
 if !local(self_,tree,pool,context,locals,symbol) { let exists,err=context.source_value_exists(symbol); self_.failure=err; if err==Error.none&&!exists { fail(self_,tree,pool,context,locals,if is_named { c_unknown_value } else { c_unknown_operator },id,origin(tree,id),symbol); } }
}
recursive fn primitive<C>(self_: Validator&,tree: const Tree&,pool: const Pool&,context: C&,locals: ScratchIdBuffer&,id: Id,head: Id,argument_count: i64,depth: i64) {
 if stopped(self_,tree,pool,context,locals) { return; } let symbol=tree.node(head).a;
 if !context.source_intrinsic_known(symbol) { fail(self_,tree,pool,context,locals,c_unknown_intrinsic,head,tree.span(head).start,symbol); return; }
 let arity,has_arity=context.source_intrinsic_arity(symbol);
 if !has_arity { let application=tree.node(id); if application.tag==a_apply { walk(self_,tree,pool,context,locals,application.a,depth); walk(self_,tree,pool,context,locals,application.b,depth); } return; }
 if argument_count!=arity||argument_count>4 { fail(self_,tree,pool,context,locals,c_call_arity,head,tree.span(head).start,0); return; }
 var arguments: Id[4]=[0,0,0,0]; var current=id; var index=argument_count;
 while tree.node(current).tag==a_apply { index--; arguments[index]=tree.node(current).b; current=tree.node(current).a; }
 if self_.let_start!=0 && context.source_in_place_write(symbol) {
  write_target(self_,tree,pool,context,locals,arguments[0]);
 }
 var maybe_special=false;
 var descriptor=false;
 var selectors=0;
 var is_product_get=false;
 var is_eff_desc=false;
 var is_eff_has=false;
 {
  let text=pool.get(symbol);
  if text.len>=2 && (text[1]=='t' || text[1]=='p' || text[1]=='e') {
   maybe_special=true;
   descriptor=text=="@type.call"||text=="@type.result"||text=="@panic";
   if text=="@effect.state"||text=="@effect.run" { selectors=2; } else if text=="@effect.provider"||text=="@effect.reader"||text=="@effect.writer" { selectors=1; }
   is_product_get=text=="@product.get";
   is_eff_desc=text=="@effect.descriptor";
   is_eff_has=text=="@effect.has";
  }
 }
 if !maybe_special {
  for i in 0..arity {
   walk(self_,tree,pool,context,locals,arguments[i],depth); if stopped(self_,tree,pool,context,locals) { return; }
  }
  return;
 }
 if descriptor&&tree.node(arguments[0]).tag!=a_string { fail(self_,tree,pool,context,locals,c_literal_required,arguments[0],tree.span(arguments[0]).start,0); return; }
 for i in 0..selectors { let arg=arguments[i]; if tree.node(arg).tag==a_name&&pool.get(tree.node(arg).a)=="Foreign" { fail(self_,tree,pool,context,locals,c_sealed_effect,arg,tree.span(arg).start,0); return; } }
 for i in 0..arity {
  let arg=arguments[i]; if i==0&&descriptor { continue; }
  if is_product_get&&i==1 {
   if tree.node(arg).tag==a_numeric_error&&tree.numeric_fault(arg).code==ast::numericcode_integer_range { numeric_failure(self_,tree,pool,context,locals,arg); }
   else if tree.node(arg).tag!=a_integer { fail(self_,tree,pool,context,locals,c_product_index_literal,arg,tree.span(arg).start,0); } return;
  }
  let foreign_descriptor=(is_eff_desc&&i==0)||(is_eff_has&&i==1);
  if foreign_descriptor&&tree.node(arg).tag==a_name&&pool.get(tree.node(arg).a)=="Foreign" { continue; }
  walk(self_,tree,pool,context,locals,arg,depth); if stopped(self_,tree,pool,context,locals) { return; }
 }
}
let c_private_access: Code=0;
let c_effect_member: Code=1;
let c_constructor_marker: Code=2;
let c_integer_range: Code=3;
let c_float_range: Code=4;
let c_float_literal: Code=5;
let c_duplicate_name: Code=6;
let c_unknown_operator: Code=7;
let c_unknown_value: Code=8;
let c_unknown_rebinding: Code=9;
let c_unreachable_statement: Code=10;
let c_operator_associativity: Code=11;
let c_operator_header_order: Code=12;
let c_operator_precedence: Code=13;
let c_duplicate_operator: Code=14;
let c_unsupported_prefix: Code=15;
let c_unknown_intrinsic: Code=16;
let c_unsupported_expression: Code=17;
let c_unknown_constructor: Code=18;
let c_sealed_effect: Code=19;
let c_call_arity: Code=20;
let c_requests_scope: Code=21;
let c_yield_scope: Code=22;
let c_break_scope: Code=23;
let c_continue_scope: Code=24;
let c_literal_required: Code=25;
let c_product_index_literal: Code=26;
let c_alternative_bindings: Code=27;
let c_duplicate_pattern_binding: Code=28;
let c_duplicate_record_field: Code=29;
let c_unknown_record_field: Code=30;
let c_record_constructor: Code=31;
let c_missing_record_field: Code=32;
let c_unknown_modifier: Code=33;
let c_nesting_limit: Code=34;
// `own` marks ownership wherever it stands before a name, so it names nothing.
let c_own_name: Code=35;
let c_return_do_scope: Code=36;
let c_reused_name: Code=37;
let c_let_capture: Code=38;
let a_invalid=ast::tag_invalid;
let a_value_decl=ast::tag_value_decl;
let a_import_decl=ast::tag_import_decl;
let a_export_decl=ast::tag_export_decl;
let a_import_binding=ast::tag_import_binding;
let a_data_decl=ast::tag_data_decl;
let a_type_alias_decl=ast::tag_type_alias_decl;
let a_contract_decl=ast::tag_contract_decl;
let a_contract_type_member=ast::tag_contract_type_member;
let a_contract_value_member=ast::tag_contract_value_member;
let a_implementation_decl=ast::tag_implementation_decl;
let a_effect_decl=ast::tag_effect_decl;
let a_effect_type_decl=ast::tag_effect_type_decl;
let a_attribute=ast::tag_attribute;
let a_constraint=ast::tag_constraint;
let a_where_clause=ast::tag_where_clause;
let a_constructors=ast::tag_constructors;
let a_effect_operations=ast::tag_effect_operations;
let a_effect_operation=ast::tag_effect_operation;
let a_name=ast::tag_name;
let a_intrinsic=ast::tag_intrinsic;
let a_integer=ast::tag_integer;
let a_float=ast::tag_float;
let a_string=ast::tag_string;
let a_boolean=ast::tag_boolean;
let a_unit=ast::tag_unit;
let a_lambda=ast::tag_lambda;
let a_parameter=ast::tag_parameter;
let a_apply=ast::tag_apply;
let a_group=ast::tag_group;
let a_unary=ast::tag_unary;
let a_binary=ast::tag_binary;
let a_infix_chain=ast::tag_infix_chain;
let a_operator_tail=ast::tag_operator_tail;
let a_product=ast::tag_product;
let a_array=ast::tag_array;
let a_block=ast::tag_block;
let a_record=ast::tag_record;
let a_field=ast::tag_field;
let a_selector=ast::tag_selector;
let a_constructor_ref=ast::tag_constructor_ref;
let a_type_witness=ast::tag_type_witness;
let a_field_access=ast::tag_field_access;
let a_index_access=ast::tag_index_access;
let a_let_stmt=ast::tag_let_stmt;
let a_rebind_stmt=ast::tag_rebind_stmt;
let a_rebind_let=ast::tag_rebind_let;
let a_use_stmt=ast::tag_use_stmt;
let a_iterator_bind=ast::tag_iterator_bind;
let a_function_return_stmt=ast::tag_function_return_stmt;
let a_return_stmt=ast::tag_return_stmt;
let a_break_stmt=ast::tag_break_stmt;
let a_continue_stmt=ast::tag_continue_stmt;
let a_if_expr=ast::tag_if_expr;
let a_if_stmt=ast::tag_if_stmt;
let a_if_let_stmt=ast::tag_if_let_stmt;
let a_for_stmt=ast::tag_for_stmt;
let a_range_stmt=ast::tag_range_stmt;
let a_forever_stmt=ast::tag_forever_stmt;
let a_case_expr=ast::tag_case_expr;
let a_case_arm=ast::tag_case_arm;
let a_pattern_row=ast::tag_pattern_row;
let a_pattern_array=ast::tag_pattern_array;
let a_pattern_rest=ast::tag_pattern_rest;
let a_pattern_name=ast::tag_pattern_name;
let a_pattern_integer=ast::tag_pattern_integer;
let a_pattern_boolean=ast::tag_pattern_boolean;
let a_pattern_product=ast::tag_pattern_product;
let a_pattern_constructor=ast::tag_pattern_constructor;
let a_pattern_record=ast::tag_pattern_record;
let a_pattern_field=ast::tag_pattern_field;
let a_pattern_value=ast::tag_pattern_value;
let a_type_name=ast::tag_type_name;
let a_type_apply=ast::tag_type_apply;
let a_type_function=ast::tag_type_function;
let a_type_effect=ast::tag_type_effect;
let a_type_product=ast::tag_type_product;
let a_type_array=ast::tag_type_array;
let a_type_record=ast::tag_type_record;
let a_type_field=ast::tag_type_field;
let a_effect_row=ast::tag_effect_row;
let a_numeric_error=ast::tag_numeric_error;
let a_type_binder=ast::tag_type_binder;
let a_type_usage=ast::tag_type_usage;
let a_fork_expr=ast::tag_fork_expr;
let a_handler_stmt=ast::tag_handler_stmt;
let a_comptime_for=ast::tag_comptime_for;
let a_comptime_if=ast::tag_comptime_if;
let a_comptime_project=ast::tag_comptime_project;
let a_spark_expr=ast::tag_spark_expr;
let a_entry_kernel_decl=ast::tag_entry_kernel_decl;
let a_entry_process_decl=ast::tag_entry_process_decl;
recursive fn walk<C>(self_: Validator&,tree: const Tree&,pool: const Pool&,context: C&,locals: ScratchIdBuffer&,id: Id,depth: i64) {
 if id==0 { return; }
 let n=tree.node(id);
 if (n.tag==a_name||n.tag==a_constructor_ref||n.tag==a_intrinsic)&&context.source_editor_probe(id) { return; }
 if stopped(self_,tree,pool,context,locals) { return; } if depth>=1024 { fail(self_,tree,pool,context,locals,c_nesting_limit,id,tree.span(id).start,0); return; }
 match n.tag {
  ast::tag_integer, ast::tag_float, ast::tag_boolean, ast::tag_unit, ast::tag_string => {},
  ast::tag_numeric_error => { numeric_failure(self_,tree,pool,context,locals,id); },
  ast::tag_name => {
   if validate_controls(self_,tree,pool,context,locals)&&!local(self_,tree,pool,context,locals,n.a)&&context.source_non_callable_effect(n.a) { fail(self_,tree,pool,context,locals,c_effect_member,id,tree.span(id).start,0); }
   else { name(self_,tree,pool,context,locals,n.a,id,tree.span(id).start); }
  },
  ast::tag_intrinsic => {
   if !context.source_intrinsic_known(n.a) { fail(self_,tree,pool,context,locals,c_unknown_intrinsic,id,tree.span(id).start,n.a); }
   else { let arity,found=context.source_intrinsic_arity(n.a); if found&&arity!=0 { fail(self_,tree,pool,context,locals,c_call_arity,id,tree.span(id).start,0); } }
  },
  ast::tag_constructor_ref => {
   let exists,err=context.source_operator_target_exists(n.a); self_.failure=err; if err==Error.none&&!exists { fail(self_,tree,pool,context,locals,c_unknown_value,id,tree.span(id).start+1,n.a); }
  },
  ast::tag_type_witness => {
   walk(self_,tree,pool,context,locals,n.a,depth+1); if stopped(self_,tree,pool,context,locals) { return; } let constructor,found=pool.lookup("Type"); var exists=false;
   if found { let value,err=context.source_operator_target_exists(constructor); self_.failure=err; exists=value; }
   if self_.failure==Error.none&&(!found||!exists) { self_.issue=Issue {code:c_unknown_value,node:id,point:tree.span(id).start,symbol:constructor,implicit_type_witness:!found}; self_.has_issue=true; }
  },
  ast::tag_function_return_stmt => {
   // The parser resolves an exit from a `do` block, or marks it when it leaves
   // through a scoped builder.
   if self_.entry_body&&n.c!=ast::exit_through_builder&&n.b!=0&&pool.get(n.b)=="do" { fail(self_,tree,pool,context,locals,c_return_do_scope,id,tree.span(id).start,0); return; }
   walk(self_,tree,pool,context,locals,n.a,depth+1);
  },
  ast::tag_group, ast::tag_return_stmt => { walk(self_,tree,pool,context,locals,n.a,depth+1); },
  ast::tag_break_stmt => { if validate_controls(self_,tree,pool,context,locals)&&self_.loops==0 { fail(self_,tree,pool,context,locals,c_break_scope,id,tree.span(id).start,0); } },
  ast::tag_continue_stmt => { if validate_controls(self_,tree,pool,context,locals)&&self_.loops==0 { fail(self_,tree,pool,context,locals,c_continue_scope,id,tree.span(id).start,0); } },
  ast::tag_forever_stmt => { loop_scope(self_,tree,pool,context,locals,0,n.a,depth+1); },
  ast::tag_while_stmt => { walk(self_,tree,pool,context,locals,n.a,depth+1); if stopped(self_,tree,pool,context,locals) { return; } loop_scope(self_,tree,pool,context,locals,0,n.b,depth+1); },
  ast::tag_while_let_stmt => { pattern_names(self_,tree,pool,context,locals,n.a,depth+1); if stopped(self_,tree,pool,context,locals) { return; } walk(self_,tree,pool,context,locals,n.b,depth+1); if stopped(self_,tree,pool,context,locals) { return; } let body=tree.extra.items[n.c]; self_.new_pattern=true; loop_scope(self_,tree,pool,context,locals,n.a,body,depth+1); },
  ast::tag_field_access => {
   var base=n.a; while tree.node(base).tag==a_group { base=tree.node(base).a; } let source=tree.node(base);
   if source.tag==a_name&&!local(self_,tree,pool,context,locals,source.a)&&context.source_qualified_exists(source.a,n.b) { return; } walk(self_,tree,pool,context,locals,n.a,depth+1);
  },
  ast::tag_field => { if n.b!=0 { walk(self_,tree,pool,context,locals,n.b,depth+1); } else { name(self_,tree,pool,context,locals,n.a,id,tree.span(id).start); } },
  ast::tag_unary => { walk(self_,tree,pool,context,locals,n.b,depth+1); if pool.get(n.a)!="-" && pool.get(n.a)!="not" && pool.get(n.a)!="~" { fail(self_,tree,pool,context,locals,c_unsupported_prefix,id,tree.span(id).start,0); } },
  ast::tag_binary => {
   walk(self_,tree,pool,context,locals,n.b,depth+1); if stopped(self_,tree,pool,context,locals) { return; } operator(self_,tree,pool,context,locals,n.a,named(pool,n.a),id); walk(self_,tree,pool,context,locals,n.c,depth+1);
  },
  ast::tag_infix_chain => {
   walk(self_,tree,pool,context,locals,n.a,depth+1); let tails=ast::List {n.b,n.c};let ast_tails_count=tree.list(tails).len;
   let ast_visit_7_source=tails;let ast_visit_7_count=tree.list(ast_visit_7_source).len;for ast_visit_7_index in 0..ast_visit_7_count {let tail=tree.list(ast_visit_7_source)[ast_visit_7_index]; if stopped(self_,tree,pool,context,locals) { return; } let op=tree.node(tail); operator(self_,tree,pool,context,locals,op.a,(op.c&1)!=0,tail); walk(self_,tree,pool,context,locals,op.b,depth+1); }
   if stopped(self_,tree,pool,context,locals) { return; } var stack=ScratchIdBuffer {};
   let ast_visit_8_source=tails;let ast_visit_8_count=tree.list(ast_visit_8_source).len;for ast_visit_8_index in 0..ast_visit_8_count {let tail=tree.list(ast_visit_8_source)[ast_visit_8_index];
    let flags=tree.node(tail).c; let power=flags>>4; let association=(flags>>2)&3;
    while stack.len!=0 {
     let previous=tree.node(stack.items[stack.len-1]).c; if previous>>4<power { break; }
     if previous>>4==power { if ((previous>>2)&3)!=association||association==2 { fail(self_,tree,pool,context,locals,c_operator_associativity,tail,origin(tree,tail),0); stack.deinit(); return; } if association==1 { break; } }
     stack.resize(stack.len-1);
    }
    stack.push(tail);
   }
   stack.deinit();
  },
  ast::tag_apply => {
   var head=id; var argument_count=0;
   loop { let current=tree.node(head); if current.tag==a_apply { argument_count++; head=current.a; } else { break; } }
   let callee=tree.node(head);
   if callee.tag==a_intrinsic { primitive(self_,tree,pool,context,locals,id,head,argument_count,depth+1); return; }
   if validate_controls(self_,tree,pool,context,locals)&&callee.tag==a_name&&tree.node(n.b).tag==a_record&&context.source_constructor_exists(callee.a)&&!local(self_,tree,pool,context,locals,callee.a) { fail(self_,tree,pool,context,locals,c_constructor_marker,id,tree.span(id).start,0); return; }
   if callee.tag==a_name&&!local(self_,tree,pool,context,locals,callee.a) { if context.source_storage_fallback(callee.a) { let exists,err=context.source_value_exists(callee.a); self_.failure=err; if err==Error.none&&!exists { var current=id; while tree.node(current).tag==a_apply { walk(self_,tree,pool,context,locals,tree.node(current).b,depth+1); if stopped(self_,tree,pool,context,locals) { return; } current=tree.node(current).a; } return; } } }
   walk(self_,tree,pool,context,locals,n.a,depth+1); if stopped(self_,tree,pool,context,locals) { return; }
   var type_argument=type_application(self_,tree,pool,context,locals,n.a);
   if type_argument&&validate_controls(self_,tree,pool,context,locals) { let is_type,err=context.source_argument_is_type(n.a,n.b); self_.failure=err; type_argument=is_type; }
   if !type_argument { walk(self_,tree,pool,context,locals,n.b,depth+1); }
  },
  ast::tag_index_access => { walk(self_,tree,pool,context,locals,n.a,depth+1); walk(self_,tree,pool,context,locals,n.b,depth+1); },
  ast::tag_record => {
   if n.a!=0&&!record_target(self_,tree,pool,context,locals,id,n.a) { return; } let ast_fields_source=id;let ast_fields_count=tree.children(ast_fields_source).len;
   let ast_visit_9_source=ast_fields_source;let ast_visit_9_count=tree.children(ast_visit_9_source).len;for index in 0..ast_visit_9_count {let child=tree.children(ast_visit_9_source)[index];
    let field=tree.node(child).a;
    if n.a!=0 { let known,has_known=context.source_record_field_exists(n.a,field); if has_known&&!known { fail(self_,tree,pool,context,locals,c_unknown_record_field,child,tree.span(child).start,field); return; } }
    let ast_visit_10_source=ast_fields_source;let ast_visit_10_start=0;let ast_visit_10_count=tree.children(ast_visit_10_source)[ast_visit_10_start..index].len;for ast_visit_10_index in 0..ast_visit_10_count {let earlier=tree.children(ast_visit_10_source)[ast_visit_10_start+ast_visit_10_index]; if tree.node(earlier).a==field { fail(self_,tree,pool,context,locals,c_duplicate_record_field,child,tree.span(child).start,field); return; } }
    walk(self_,tree,pool,context,locals,child,depth+1); if stopped(self_,tree,pool,context,locals) { return; }
   }
   if n.a!=0 { let field,missing=context.source_missing_record_field(n.a,tree.children(ast_fields_source)); if missing { fail(self_,tree,pool,context,locals,c_missing_record_field,id,tree.span(id).start+1,field); } }
  },
  ast::tag_product, ast::tag_array => { let ast_visit_11_source=id;let ast_visit_11_count=tree.children(ast_visit_11_source).len;for ast_visit_11_index in 0..ast_visit_11_count {let child=tree.children(ast_visit_11_source)[ast_visit_11_index]; walk(self_,tree,pool,context,locals,child,depth+1); } },
  ast::tag_lambda => {
   self_.failure=context.source_expression_annotations(id); if annotations_stopped(self_,tree,pool,context,locals) { return; }
   // Making a closure does not run its body. Its own lets establish
   // their own boundaries, and capture ownership is checked separately.
   let saved_let=self_.let_start;
   self_.let_start=0;
   let saved_loops=self_.loops; self_.loops=0;
   if pool.get(tree.parameter(n.a).name)=="own" { fail(self_,tree,pool,context,locals,c_own_name,id,tree.span(id).start,0); return; }
   let saved_entry=self_.entry_body; self_.entry_body=self_.entry_header; self_.entry_header=self_.entry_header&&tree.node(n.b).tag==ast::tag_lambda;
   let saved=locals.len; let saved_start=self_.function_start; if id!=self_.lambda_body||tree.span(id).start!=tree.span(n.a).start { self_.function_start=saved; }
   self_.lambda_body=n.b; bind(self_,tree,pool,context,locals,tree.parameter(n.a).name); walk(self_,tree,pool,context,locals,n.b,depth+1);
   self_.let_start=saved_let;
   locals.resize(saved); self_.loops=saved_loops; self_.entry_body=saved_entry; self_.function_start=saved_start;
  },
  ast::tag_block => {
   let saved=locals.len; suite(self_,tree,pool,context,locals,id,depth+1); locals.resize(saved); walk(self_,tree,pool,context,locals,n.c,depth+1);
  },
  ast::tag_region_expr => {
   let saved=locals.len; let saved_loops=self_.loops; self_.loops=0; let saved_entry=self_.entry_body; self_.entry_body=false; suite(self_,tree,pool,context,locals,id,depth+1); locals.resize(saved); self_.loops=saved_loops; self_.entry_body=saved_entry;
  },
  ast::tag_fork_expr => {
   let entries=ast::List {n.a,n.b}; let count=tree.list(entries).len;
   for i in 0..count { let entry=tree.node(tree.list(entries)[i]); walk(self_,tree,pool,context,locals,entry.b,depth+1); if stopped(self_,tree,pool,context,locals) { return; } }
   let saved=locals.len; let saved_loops=self_.loops; self_.loops=0;
   let saved_entry=self_.entry_body; self_.entry_body=false;
   for i in 0..count { let entry=tree.node(tree.list(entries)[i]); bind(self_,tree,pool,context,locals,entry.a); }
   walk(self_,tree,pool,context,locals,n.c,depth+1);
   locals.resize(saved); self_.loops=saved_loops; self_.entry_body=saved_entry;
  },
  ast::tag_handler_stmt => {
   walk(self_,tree,pool,context,locals,n.c,depth+1);
   bind(self_,tree,pool,context,locals,n.a);
  },
  ast::tag_comptime_for => {
   let body=tree.extra.items[n.c];
   let saved=locals.len;
   bind(self_,tree,pool,context,locals,n.a);
   walk(self_,tree,pool,context,locals,body,depth+1);
   locals.resize(saved);
  },
  ast::tag_comptime_if => {
   walk(self_,tree,pool,context,locals,n.a,depth+1);
   scope(self_,tree,pool,context,locals,0,n.b,depth+1);
   scope(self_,tree,pool,context,locals,0,n.c,depth+1);
  },
  ast::tag_comptime_project => {
   walk(self_,tree,pool,context,locals,n.a,depth+1);
   if !local(self_,tree,pool,context,locals,n.b) { fail(self_,tree,pool,context,locals,c_unknown_value,id,tree.span(id).start,n.b); }
  },
  ast::tag_spark_expr => {
   walk(self_,tree,pool,context,locals,tree.spark_init(id),depth+1);
   walk(self_,tree,pool,context,locals,tree.spark_combine(id),depth+1);
   walk(self_,tree,pool,context,locals,tree.spark_source(id),depth+1);
   walk(self_,tree,pool,context,locals,tree.spark_end(id),depth+1);
   let extra_dims=tree.spark_extra_dim_count(id);
   for dim in 0..extra_dims {
    walk(self_,tree,pool,context,locals,tree.spark_extra_dim_start(id,dim),depth+1);
    walk(self_,tree,pool,context,locals,tree.spark_extra_dim_end(id,dim),depth+1);
   }
   let saved_loops=self_.loops; self_.loops=0;
   let saved_locals=locals.len;
   pattern(self_,tree,pool,context,locals,n.b,depth+1);
   for dim in 0..extra_dims {
    pattern(self_,tree,pool,context,locals,tree.spark_extra_dim_pattern(id,dim),depth+1);
   }
   walk(self_,tree,pool,context,locals,n.a,depth+1);
   locals.resize(saved_locals);
   self_.loops=saved_loops;
  },
  ast::tag_let_stmt => {
   let binding=tree.binding(id); let scope,err=context.source_binding_start(id); self_.failure=err; if err!=Error.none { return; }

   pattern_names(self_,tree,pool,context,locals,binding.pattern,depth+1); if stopped(self_,tree,pool,context,locals) { { context.source_binding_end(scope); } return; }
   self_.failure=context.source_binding_annotation(id); if annotations_stopped(self_,tree,pool,context,locals) { { context.source_binding_end(scope); } return; }
   let saved_start=self_.let_start;
   self_.let_start=locals.len;
   walk(self_,tree,pool,context,locals,binding.value,depth+1);
   self_.let_start=saved_start;
   if stopped(self_,tree,pool,context,locals) { { context.source_binding_end(scope); } return; }
   self_.failure=context.source_binding_finish(id); if annotations_stopped(self_,tree,pool,context,locals) { { context.source_binding_end(scope); } return; }
   walk(self_,tree,pool,context,locals,binding.fallback,depth+1);
   let start=locals.len; pattern(self_,tree,pool,context,locals,binding.pattern,depth+1);
   // `use (a, b) <- value` and the items of a loop unpack a generated name.
   let value=tree.node(binding.value); let generated=value.tag==a_name&&pool.get(value.a).len!=0&&pool.get(value.a)[0]=='$';
   if !generated { new_names(self_,tree,pool,context,locals,start,binding.pattern); }
   { context.source_binding_end(scope); }
  },
  ast::tag_adapted_use => { walk(self_,tree,pool,context,locals,n.a,depth+1); },
  ast::tag_use_stmt, ast::tag_lazy_use_stmt, ast::tag_iterator_bind => {
   self_.failure=context.source_expression_annotations(id); walk(self_,tree,pool,context,locals,n.b,depth+1); bind(self_,tree,pool,context,locals,n.a);
  },
  ast::tag_rebind_stmt => {
   if tree.node(n.a).tag==ast::tag_pattern_product {
    let pcount=tree.children(n.a).len;
    var rebind_count:i64=n.c as i64; // Field slots are hidden pattern bindings.
    for pi in 0..pcount {
     let child=tree.children(n.a)[pi];
     let cn=tree.node(child);
     if cn.tag==a_rebind_let {
      pattern_names(self_,tree,pool,context,locals,cn.a,depth+1);
      if stopped(self_,tree,pool,context,locals) { return; }
     } else if cn.tag==ast::tag_pattern_name&&pool.get(cn.a)!="_" {
      write_target(self_,tree,pool,context,locals,child);
      if !local(self_,tree,pool,context,locals,cn.a) {
       fail(self_,tree,pool,context,locals,c_unknown_rebinding,id,tree.span(child).start,cn.a);
       return;
      }
      rebind_count+=1;
     }
    }
    let rhs_saved=locals.len;
    if rebind_count==1 {
     let symbol,found=pool.lookup("self");
     if found { bind(self_,tree,pool,context,locals,symbol); }
    }
    walk(self_,tree,pool,context,locals,n.b,depth+1);
    locals.resize(rhs_saved);
    if stopped(self_,tree,pool,context,locals) { return; }
    let base=locals.len;
    for pi in 0..pcount {
     let child=tree.children(n.a)[pi];
     let cn=tree.node(child);
     if cn.tag==a_rebind_let {
      let start=locals.len;
      pattern(self_,tree,pool,context,locals,cn.a,depth+1);
      if stopped(self_,tree,pool,context,locals) { return; }
      unique_pattern(self_,tree,pool,context,locals,base,start,start,locals.len,child);
      if stopped(self_,tree,pool,context,locals) { return; }
      for ri in 0..pcount {
       let rchild=tree.children(n.a)[ri];
       let rn=tree.node(rchild);
       if rn.tag==ast::tag_pattern_name&&pool.get(rn.a)!="_" {
        for li in start..locals.len {
         if locals.items[li]==rn.a {
          fail(self_,tree,pool,context,locals,c_duplicate_pattern_binding,child,tree.span(child).start,0);
          return;
         }
        }
       }
      }
      new_names(self_,tree,pool,context,locals,base,cn.a);
     }
    }
   } else {
    write_target(self_,tree,pool,context,locals,n.a);
    var root=n.a; while tree.node(root).tag==a_field_access||tree.node(root).tag==a_index_access { root=tree.node(root).a; } let target=tree.node(root);
    if target.tag==a_name&&!local(self_,tree,pool,context,locals,target.a) { fail(self_,tree,pool,context,locals,c_unknown_rebinding,id,tree.span(root).start,target.a); return; }
    let saved=locals.len; let symbol,found=pool.lookup("self"); bind(self_,tree,pool,context,locals,symbol); walk(self_,tree,pool,context,locals,n.a,depth+1); walk(self_,tree,pool,context,locals,n.b,depth+1); locals.resize(saved);
   }
  },
  ast::tag_if_expr, ast::tag_if_stmt, ast::tag_range_stmt => { walk(self_,tree,pool,context,locals,n.a,depth+1); scope(self_,tree,pool,context,locals,0,n.b,depth+1); scope(self_,tree,pool,context,locals,0,n.c,depth+1); },
  ast::tag_if_let_stmt => {
   pattern_names(self_,tree,pool,context,locals,n.a,depth+1); walk(self_,tree,pool,context,locals,n.b,depth+1); let body=tree.extra.items[n.c]; let fallback=tree.extra.items[n.c+1]; self_.new_pattern=true; scope(self_,tree,pool,context,locals,n.a,body,depth+1); scope(self_,tree,pool,context,locals,0,fallback,depth+1);
  },
  ast::tag_for_stmt => {
   walk(self_,tree,pool,context,locals,n.b,depth+1); let end=tree.extra.items[n.c]; let body=tree.extra.items[n.c+1]; walk(self_,tree,pool,context,locals,end,depth+1); scope(self_,tree,pool,context,locals,n.a,body,depth+1);
  },
  ast::tag_case_expr => {
   let input=ast::List {tree.extra.items[n.a],tree.extra.items[n.a+1]}; let ast_visit_12_source=input;let ast_visit_12_count=tree.list(ast_visit_12_source).len;for ast_visit_12_index in 0..ast_visit_12_count {let child=tree.list(ast_visit_12_source)[ast_visit_12_index]; walk(self_,tree,pool,context,locals,child,depth+1); }
   let ast_visit_13_source=ast::List {n.b,n.c};let ast_visit_13_count=tree.list(ast_visit_13_source).len;for ast_visit_13_index in 0..ast_visit_13_count {let child=tree.list(ast_visit_13_source)[ast_visit_13_index]; walk(self_,tree,pool,context,locals,child,depth+1); }
  },
  ast::tag_case_arm => {
   let saved=locals.len;
   let rows=ast::List {n.a,n.b};let ast_rows_count=tree.list(rows).len; if ast_rows_count!=0 { pattern(self_,tree,pool,context,locals,tree.list(rows)[0],depth+1); }
   let canonical_end=locals.len; var index=0; if ast_rows_count!=0 { index=1; }
   while index<ast_rows_count {
    let row=tree.list(rows)[index]; let previous=self_.pattern_scope; self_.pattern_scope=saved; pattern(self_,tree,pool,context,locals,row,depth+1); self_.pattern_scope=previous; if stopped(self_,tree,pool,context,locals) { { locals.resize(saved); } return; }
    var same=canonical_end-saved==locals.len-canonical_end;
    for name in locals.items[saved..canonical_end] { var found=false; for other in locals.items[canonical_end..] { if name==other { found=true; break; } } same=same&&found; }
    if !same { fail(self_,tree,pool,context,locals,c_alternative_bindings,row,tree.span(row).start,0); }
    locals.resize(canonical_end); if stopped(self_,tree,pool,context,locals) { { locals.resize(saved); } return; } index++;
   }
   let guard_=tree.extra.items[n.c]; let body=tree.extra.items[n.c+1]; walk(self_,tree,pool,context,locals,body,depth+1); walk(self_,tree,pool,context,locals,guard_,depth+1);
   { locals.resize(saved); }
  },
  _ => {},
 }
}
fn validate<C>(tree: const Tree&,pool: const Pool&,context: C&,skip_root:const bool[:]=default<const bool[:]>()) -> Issue,bool,Error {
 let duplicate,has_duplicate=context.source_duplicate_name(); var collected=tree.roots.len;
 while collected!=0 {
  collected--; let id=tree.roots.items[collected];
  if has_duplicate&&duplicate==id { return Issue {code:c_duplicate_name,node:id,point:tree.span(id).start},true,Error.none; }
  if tree.node(id).tag!=a_data_decl { continue; }
  let ast_visit_14_source=tree.node(id).b;let ast_visit_14_count=tree.children(ast_visit_14_source).len;for ast_visit_14_index in 0..ast_visit_14_count {let constructor=tree.children(ast_visit_14_source)[ast_visit_14_index];
   let payload=tree.node(constructor).b; if payload==0||tree.node(payload).tag!=a_type_record||tree.type_conversion_origin(payload)!=tree.span(payload).start { continue; }
   let ast_fields_source=payload;let ast_fields_count=tree.children(ast_fields_source).len;
   let ast_visit_15_source=ast_fields_source;let ast_visit_15_count=tree.children(ast_visit_15_source).len;for index in 0..ast_visit_15_count {let field=tree.children(ast_visit_15_source)[index]; let ast_visit_16_source=ast_fields_source;let ast_visit_16_start=0;let ast_visit_16_count=tree.children(ast_visit_16_source)[ast_visit_16_start..index].len;for ast_visit_16_index in 0..ast_visit_16_count {let earlier=tree.children(ast_visit_16_source)[ast_visit_16_start+ast_visit_16_index]; if tree.node(field).a==tree.node(earlier).a { return Issue {code:c_duplicate_record_field,node:field,point:tree.span(field).start,symbol:tree.node(field).a},true,Error.none; } } }
  }
 }
 if has_duplicate { return Issue {code:c_duplicate_name,node:duplicate,point:tree.span(duplicate).start},true,Error.none; }
 let locals_index=validator_locals.alloc_index(ValidatorLocals {}); let locals: ScratchIdBuffer& =validator_locals[locals_index].values;  var validator=Validator {}; var index=tree.roots.len;
 while index!=0 {
  index--; let id=tree.roots.items[index]; validator.failure=context.source_declaration_header(id);
  if annotations_stopped(validator,tree,pool,context,locals) { let __cleanup_result_87_0: Issue = Issue {}; let __cleanup_result_87_1: bool = false; let __cleanup_result_87_2: Error = validator.failure; { locals.deinit(); validator_locals.free(locals_index); } return __cleanup_result_87_0, __cleanup_result_87_1, __cleanup_result_87_2; }
  if tree.node(id).tag==a_implementation_decl {
   if skip_root.len!=0 {continue;}
   let saved=locals.len; let implementation=tree.implementation(id);
   let ast_visit_19_source=implementation.members;let ast_visit_19_count=tree.list(ast_visit_19_source).len;for ast_visit_19_index in 0..ast_visit_19_count {let member=tree.list(ast_visit_19_source)[ast_visit_19_index]; if tree.node(member).tag==a_value_decl { locals.push(tree.node(member).a); } }
   let scope,err=context.source_implementation_start(id); if err!=Error.none { locals.resize(saved); let __cleanup_result_88_0: Issue = Issue {}; let __cleanup_result_88_1: bool = false; let __cleanup_result_88_2: Error = err; { locals.deinit(); validator_locals.free(locals_index); } return __cleanup_result_88_0, __cleanup_result_88_1, __cleanup_result_88_2; }
   let ast_visit_20_source=implementation.members;let ast_visit_20_count=tree.list(ast_visit_20_source).len;for ast_visit_20_index in 0..ast_visit_20_count {let member=tree.list(ast_visit_20_source)[ast_visit_20_index];
    if tree.node(member).tag!=a_value_decl { continue; }
    validator.failure=context.source_binding_annotation(member);
    if annotations_stopped(validator,tree,pool,context,locals) { break; } walk(validator,tree,pool,context,locals,tree.value_decl(member).body,0); if stopped(validator,tree,pool,context,locals) { break; }
   }
   context.source_implementation_end(scope); locals.resize(saved);
   if validator.has_issue { let __cleanup_result_89_0: Issue = validator.issue; let __cleanup_result_89_1: bool = true; let __cleanup_result_89_2: Error = validator.failure; { locals.deinit(); validator_locals.free(locals_index); } return __cleanup_result_89_0, __cleanup_result_89_1, __cleanup_result_89_2; }
   if annotations_stopped(validator,tree,pool,context,locals) { let __cleanup_result_90_0: Issue = Issue {}; let __cleanup_result_90_1: bool = false; let __cleanup_result_90_2: Error = validator.failure; { locals.deinit(); validator_locals.free(locals_index); } return __cleanup_result_90_0, __cleanup_result_90_1, __cleanup_result_90_2; } continue;
  }
  if tree.node(id).tag==a_entry_kernel_decl {
   let decl=tree.entry_kernel_decl(id);
   if pool.get(decl.name)=="own" { let __own_k_0: Issue = Issue {code:c_own_name,node:id,point:tree.span(id).start}; let __own_k_1: bool = true; let __own_k_2: Error = Error.none; { locals.deinit(); validator_locals.free(locals_index); } return __own_k_0, __own_k_1, __own_k_2; }
   let scope,err=context.source_binding_start(id); if err!=Error.none { let __k_err_0: Issue = Issue {}; let __k_err_1: bool = false; let __k_err_2: Error = err; { locals.deinit(); validator_locals.free(locals_index); } return __k_err_0, __k_err_1, __k_err_2; }
   validator.failure=context.source_binding_annotation(id);
   if !annotations_stopped(validator,tree,pool,context,locals) {
    walk(validator,tree,pool,context,locals,decl.first,0);
    if !decl.stateless { walk(validator,tree,pool,context,locals,decl.second,0); }
    var attribute_index=decl.attributes.len;
    while attribute_index!=0 { attribute_index--; let attr_id=tree.list(decl.attributes)[attribute_index]; if ast::compilerHintAttr(tree,pool,attr_id)==ast::compiler_hint_none { walk(validator,tree,pool,context,locals,tree.node(attr_id).a,0); } }
    if !validator.has_issue&&!annotations_stopped(validator,tree,pool,context,locals) { validator.failure=context.source_binding_finish(id); }
   }
   context.source_binding_end(scope);
   if validator.has_issue { let __k_iss_0: Issue = validator.issue; let __k_iss_1: bool = true; let __k_iss_2: Error = validator.failure; { locals.deinit(); validator_locals.free(locals_index); } return __k_iss_0, __k_iss_1, __k_iss_2; }
   if annotations_stopped(validator,tree,pool,context,locals) { let __k_ann_0: Issue = Issue {}; let __k_ann_1: bool = false; let __k_ann_2: Error = validator.failure; { locals.deinit(); validator_locals.free(locals_index); } return __k_ann_0, __k_ann_1, __k_ann_2; }
   continue;
  }
  if tree.node(id).tag==a_entry_process_decl {
   let decl=tree.entry_process_decl(id);
   if pool.get(decl.name)=="own" { let __own_p_0: Issue = Issue {code:c_own_name,node:id,point:tree.span(id).start}; let __own_p_1: bool = true; let __own_p_2: Error = Error.none; { locals.deinit(); validator_locals.free(locals_index); } return __own_p_0, __own_p_1, __own_p_2; }
   let scope,err=context.source_binding_start(id); if err!=Error.none { let __p_err_0: Issue = Issue {}; let __p_err_1: bool = false; let __p_err_2: Error = err; { locals.deinit(); validator_locals.free(locals_index); } return __p_err_0, __p_err_1, __p_err_2; }
   validator.failure=context.source_binding_annotation(id);
   if !annotations_stopped(validator,tree,pool,context,locals) {
    walk(validator,tree,pool,context,locals,decl.init,0);
    walk(validator,tree,pool,context,locals,decl.step,0);
    var attribute_index=decl.attributes.len;
    while attribute_index!=0 { attribute_index--; let attr_id=tree.list(decl.attributes)[attribute_index]; if ast::compilerHintAttr(tree,pool,attr_id)==ast::compiler_hint_none { walk(validator,tree,pool,context,locals,tree.node(attr_id).a,0); } }
    if !validator.has_issue&&!annotations_stopped(validator,tree,pool,context,locals) { validator.failure=context.source_binding_finish(id); }
   }
   context.source_binding_end(scope);
   if validator.has_issue { let __p_iss_0: Issue = validator.issue; let __p_iss_1: bool = true; let __p_iss_2: Error = validator.failure; { locals.deinit(); validator_locals.free(locals_index); } return __p_iss_0, __p_iss_1, __p_iss_2; }
   if annotations_stopped(validator,tree,pool,context,locals) { let __p_ann_0: Issue = Issue {}; let __p_ann_1: bool = false; let __p_ann_2: Error = validator.failure; { locals.deinit(); validator_locals.free(locals_index); } return __p_ann_0, __p_ann_1, __p_ann_2; }
   continue;
  }
  if tree.node(id).tag!=a_value_decl || (skip_root.len!=0 && skip_root[index]) { continue; } let value=tree.value_decl(id);
  if pool.get(value.name)=="own" { let __own_name_0: Issue = Issue {code:c_own_name,node:id,point:tree.span(id).start}; let __own_name_1: bool = true; let __own_name_2: Error = Error.none; { locals.deinit(); validator_locals.free(locals_index); } return __own_name_0, __own_name_1, __own_name_2; }
  if value.modifier!=0&&(!value.exported||pool.get(value.modifier)!="io") { let __cleanup_result_91_0: Issue = Issue {code:c_unknown_modifier,node:id,point:tree.span(id).start}; let __cleanup_result_91_1: bool = true; let __cleanup_result_91_2: Error = Error.none; { locals.deinit(); validator_locals.free(locals_index); } return __cleanup_result_91_0, __cleanup_result_91_1, __cleanup_result_91_2; }
  let scope,err=context.source_binding_start(id); if err!=Error.none { let __cleanup_result_92_0: Issue = Issue {}; let __cleanup_result_92_1: bool = false; let __cleanup_result_92_2: Error = err; { locals.deinit(); validator_locals.free(locals_index); } return __cleanup_result_92_0, __cleanup_result_92_1, __cleanup_result_92_2; }
  validator.failure=context.source_binding_annotation(id);
  if !annotations_stopped(validator,tree,pool,context,locals) {
   validator.entry_header=value.modifier!=0&&tree.node(value.body).tag==ast::tag_lambda;
   walk(validator,tree,pool,context,locals,value.body,0); let attributes=value.attributes;let ast_attributes_count=tree.list(attributes).len; var attribute_index=value.attributes.len;
   while attribute_index!=0 { attribute_index--; let attr_id=tree.list(attributes)[attribute_index]; if ast::compilerHintAttr(tree,pool,attr_id)==ast::compiler_hint_none { walk(validator,tree,pool,context,locals,tree.node(attr_id).a,0); } }
   if !validator.has_issue&&!annotations_stopped(validator,tree,pool,context,locals) { validator.failure=context.source_binding_finish(id); }
  }
  context.source_binding_end(scope);
  if validator.has_issue { let __cleanup_result_93_0: Issue = validator.issue; let __cleanup_result_93_1: bool = true; let __cleanup_result_93_2: Error = validator.failure; { locals.deinit(); validator_locals.free(locals_index); } return __cleanup_result_93_0, __cleanup_result_93_1, __cleanup_result_93_2; }
  if annotations_stopped(validator,tree,pool,context,locals) { let __cleanup_result_94_0: Issue = Issue {}; let __cleanup_result_94_1: bool = false; let __cleanup_result_94_2: Error = validator.failure; { locals.deinit(); validator_locals.free(locals_index); } return __cleanup_result_94_0, __cleanup_result_94_1, __cleanup_result_94_2; }
 }
 let __cleanup_result_95_0: Issue = Issue {}; let __cleanup_result_95_1: bool = false; let __cleanup_result_95_2: Error = Error.none; { locals.deinit(); validator_locals.free(locals_index); } return __cleanup_result_95_0, __cleanup_result_95_1, __cleanup_result_95_2;
 { locals.deinit(); validator_locals.free(locals_index); } }

struct ScratchIdBuffer { storage: Id[:]=default<Id[:]>(),items: Id[:]=default<Id[:]>(),len: i64=0,failure: Error=Error.none }
reusable[] var pool_ScratchIdBuffer: Id[>..]=[];
fn ensure(self_: ScratchIdBuffer&,minimum: i64) -> Error { return buffers::ensureChecked(self_, minimum, pool_ScratchIdBuffer); }
fn push(self_: ScratchIdBuffer&,value: Id) { buffers::pushChecked(self_, value, pool_ScratchIdBuffer); }
fn append(self_: ScratchIdBuffer&,values: const Id[:]) { buffers::appendChecked(self_, values, pool_ScratchIdBuffer); }
fn resize(self_: ScratchIdBuffer&,length: i64) { buffers::resize(self_,length); self_.len=length; }
fn resize(self_: ScratchIdBuffer&,length: i64,value: Id) { buffers::resizeFill(self_, length, value); }
fn clear(self_: ScratchIdBuffer&) { buffers::clear(self_); self_.len=0; self_.failure=Error.none; }
fn deinit(self_: ScratchIdBuffer&) { buffers::deinit(self_,pool_ScratchIdBuffer); self_.len=0; self_.failure=Error.none; }
struct ScratchDeferredBuffer { storage: Deferred[:]=default<Deferred[:]>(),items: Deferred[:]=default<Deferred[:]>(),len: i64=0,failure: Error=Error.none }
reusable[] var pool_ScratchDeferredBuffer: Deferred[>..]=[];
fn ensure(self_: ScratchDeferredBuffer&,minimum: i64) -> Error { return buffers::ensureChecked(self_, minimum, pool_ScratchDeferredBuffer); }
fn push(self_: ScratchDeferredBuffer&,value: Deferred) { buffers::pushChecked(self_, value, pool_ScratchDeferredBuffer); }
fn append(self_: ScratchDeferredBuffer&,values: const Deferred[:]) { buffers::appendChecked(self_, values, pool_ScratchDeferredBuffer); }
fn resize(self_: ScratchDeferredBuffer&,length: i64) { buffers::resize(self_,length); self_.len=length; }
fn resize(self_: ScratchDeferredBuffer&,length: i64,value: Deferred) { buffers::resizeFill(self_, length, value); }
fn clear(self_: ScratchDeferredBuffer&) { buffers::clear(self_); self_.len=0; self_.failure=Error.none; }
fn deinit(self_: ScratchDeferredBuffer&) { buffers::deinit(self_,pool_ScratchDeferredBuffer); self_.len=0; self_.failure=Error.none; }
struct Scratchi64Buffer { storage: i64[:]=default<i64[:]>(),items: i64[:]=default<i64[:]>(),len: i64=0,failure: Error=Error.none }
reusable[] var pool_Scratchi64Buffer: i64[>..]=[];
fn ensure(self_: Scratchi64Buffer&,minimum: i64) -> Error { return buffers::ensureChecked(self_, minimum, pool_Scratchi64Buffer); }
fn push(self_: Scratchi64Buffer&,value: i64) { buffers::pushChecked(self_, value, pool_Scratchi64Buffer); }
fn append(self_: Scratchi64Buffer&,values: const i64[:]) { buffers::appendChecked(self_, values, pool_Scratchi64Buffer); }
fn resize(self_: Scratchi64Buffer&,length: i64) { buffers::resize(self_,length); self_.len=length; }
fn resize(self_: Scratchi64Buffer&,length: i64,value: i64) { buffers::resizeFill(self_, length, value); }
fn clear(self_: Scratchi64Buffer&) { buffers::clear(self_); self_.len=0; self_.failure=Error.none; }
fn deinit(self_: Scratchi64Buffer&) { buffers::deinit(self_,pool_Scratchi64Buffer); self_.len=0; self_.failure=Error.none; }

struct ValidatorLocals { values: ScratchIdBuffer=ScratchIdBuffer {} }
reusable var validator_locals: ValidatorLocals[>..]=[];
