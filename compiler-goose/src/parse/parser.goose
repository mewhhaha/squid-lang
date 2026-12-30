// Source contract: parser. Recursive descent and flat
// operator stack; unsupported checker constructs remain grammar-valid syntax.
namespace squid_parse_parser;
namespace err = squid_error;
namespace ast = squid_parse_ast;
namespace token = squid_parse_token;
namespace buffers = squid_support_pooled_buffer;
import .ast;
import .token;
import .lexer;
import .symbols;
import support.error;
import support.pooled_buffer;
import check.typed_staging_names;
import backend.loop_targets;
type Id= u32;
type Tag=token::Tag;
type Error=err::Error;
type Tree=ast::Tree;
type Span=ast::Span;
type List=ast::List;
type Token=token::Token;
type Symbol=squid_parse_symbols::Symbol;
struct Operator { symbol: Symbol, precedence: u32, association: u32, span: Span, known: bool, application: bool=false, named: bool=false, callee: Id=0 }
struct Where { predicates: List=List {}, node: Id=0 }
struct LambdaParameter { node: Id, pattern: Id, name: Symbol, start: u32, stream: Id }
struct Qualifier { kind: u32, pattern: Id=0, value: Id, end: Id=0, start: u32 }
// An eager builder exits to a private loop label. A deferred producer
// returns its Step and has no access to the caller's lexical destinations.
struct ProducerScope {
 label: Symbol=0, step: Symbol=0, state: Symbol=0,
 exit_label: Symbol=0, parent: u32=0
}
struct ReturnScope {
 local_result: bool=false, explicit_do: bool=false, pending: Id=0,
 // A scoped builder whose exits can still reach an outer `do` block.
 builder_in_do: bool=false
}
struct Parser {
 source_len: u32,
 pool: squid_parse_symbols::Pool&, tree: Tree&, recorded:ScratchIdBuffer?=null, fn_params:ScratchIdBuffer?=null,
 index: i64=0, expression_end: i64=0x7fffffffffffffff,
 depth: i64=0, declaration_origin: Span=Span {}, collection_names: u32=0,
 short_keys: u64[256]=[0;256], short_symbols: u32[256]=[0;256],
 returns: ReturnScope=ReturnScope {}, use_adapter: Symbol=0, producer: ProducerScope=ProducerScope {}, scoped_join: bool=false,
 template_helpers: u32=0, template_helper_point: u32=0,
 test_count: u32=0, test_line: u32=1, test_line_offset: u32=0,
 failure: Error=Error.none
}
fn is_written_function_type(p: const Parser&, id: Id) -> bool {
 var cur = id;
 while cur != 0 {
  let n = p.tree.node(cur);
  if n.tag == a_group || n.tag == a_type_effect { cur = n.a; continue; }
  if n.tag == a_type_usage { cur = n.b; continue; }
  return n.tag == a_type_function;
 }
 return false;
}
fn save_scope_bindings(p: const Parser&) -> i64 {
 let buf .= p.fn_params;
 return if buf { buf.len } else { 0 };
}
fn push_scope_binding(p: Parser&, sym: Symbol, is_fn: bool) {
 if sym == 0 || p.pool.get(sym) == "_" { return; }
 let buf .= p.fn_params;
 if !buf { return; }
 buf.push(sym);
 buf.push(if is_fn { 1 } else { 0 });
 if buf.failure != Error.none { p.failure = buf.failure; }
}
fn restore_scope_bindings(p: Parser&, saved: i64) {
 let buf .= p.fn_params;
 if buf && buf.len > saved { buf.resize(saved); }
}
fn record_pattern_shadows(p: Parser&, root: Id) {
 if root == 0 { return; }
 var stack = ScratchIdBuffer {};
 stack.push(root);
 while stack.len > 0 && stack.failure == Error.none {
  let pat = stack.items[stack.len - 1];
  stack.resize(stack.len - 1);
  if pat == 0 { continue; }
  let n = p.tree.node(pat);
  if n.tag == a_pattern_name { push_scope_binding(p, n.a, false); }
  else if n.tag == a_pattern_field {
   if n.b != 0 { stack.push(n.b); }
   else { push_scope_binding(p, n.a, false); }
  }
  else if n.tag == a_pattern_constructor { stack.push(n.b); }
  else if n.tag == a_pattern_rest { stack.push(n.a); }
  else if n.tag == a_pattern_product || n.tag == a_pattern_record || n.tag == a_pattern_row || n.tag == a_pattern_array {
   let children = p.tree.children(pat);
   for i in 0..children.len { stack.push(children[i]); }
  }
 }
 if stack.failure != Error.none { p.failure = stack.failure; }
 stack.deinit();
}
fn record_stmt_shadows(p: Parser&, root: Id) {
 if root == 0 { return; }
 var stack = ScratchIdBuffer {};
 stack.push(root);
 while stack.len > 0 && stack.failure == Error.none {
  let stmt_id = stack.items[stack.len - 1];
  stack.resize(stack.len - 1);
  if stmt_id == 0 { continue; }
  let n = p.tree.node(stmt_id);
  if n.tag == a_let_stmt { record_pattern_shadows(p, n.a); }
  else if n.tag == a_use_stmt || n.tag == a_lazy_use_stmt || n.tag == a_handler_stmt || n.tag == a_value_decl {
   push_scope_binding(p, n.a, false);
  }
  else if n.tag == a_rebind_stmt {
   let target = p.tree.node(n.a);
   if target.tag == a_name { push_scope_binding(p, target.a, false); }
   else if target.tag == a_pattern_product {
    let slots = p.tree.children(n.a);
    for i in 0..slots.len {
     let slot = p.tree.node(slots[i]);
     if slot.tag == a_pattern_name { push_scope_binding(p, slot.a, false); }
     else if slot.tag == a_rebind_let { record_pattern_shadows(p, slot.a); }
    }
   }
  }
  else if n.tag == a_block {
   let children = p.tree.children(stmt_id);
   var i = children.len;
   while i > 0 { i--; stack.push(children[i]); }
  }
 }
 if stack.failure != Error.none { p.failure = stack.failure; }
 stack.deinit();
}
fn is_function_parameter(p: const Parser&, sym: Symbol) -> bool {
 let buf .= p.fn_params;
 if sym == 0 || !buf { return false; }
 var i = buf.len;
 while i >= 2 {
  i -= 2;
  if buf.items[i] == sym { return buf.items[i + 1] != 0; }
 }
 return false;
}
fn current(p: Parser&,tokens: const Token[:]) -> Token {
 if p.index>=p.expression_end { return Token {t_eof,tokens[p.index].start,tokens[p.index].start}; }
 if p.index<tokens.len { return tokens[p.index]; }
 return Token {t_eof,p.source_len,p.source_len};
}
inline fn currentTag(p: Parser&,tokens: const Token[:]) -> Tag {
 if p.index>=p.expression_end||p.index>=tokens.len { return t_eof; }
 return tokens[p.index].tag;
}
inline fn at(p: Parser&,tokens: const Token[:],tag: Tag) -> bool { return currentTag(p,tokens)==tag; }
fn peek(p: Parser&,tokens: const Token[:],offset: i64) -> Tag { if p.index+offset<tokens.len { return tokens[p.index+offset].tag; } return t_eof; }
fn text(source: const u8[:],t: Token) -> const u8[:] { return source[t.start..t.end]; }
fn word(p: Parser&,source: const u8[:],tokens: const Token[:],bytes: const u8[:]) -> bool { return text(source,current(p,tokens))==bytes; }
fn advance(p: Parser&,tokens: const Token[:]) -> Token { let t=current(p,tokens); if p.failure==Error.none&&p.index<tokens.len { p.index++; } return t; }
fn eat(p: Parser&,tokens: const Token[:],tag: Tag) -> bool { if p.failure!=Error.none||!at(p,tokens,tag) { return false; } if p.index<tokens.len { p.index++; } return true; }
fn report(p: Parser&,tokens: const Token[:],code: ast::Code) {
 let t=current(p,tokens);
 p.tree.diagnostics.push(ast::Diagnostic {code:code,start:t.start,end:t.end,has_declaration_origin:true,declaration_origin:p.declaration_origin,has_actual_token:true,actual_token:t.tag});
}
fn fail(p: Parser&,tokens: const Token[:],code: ast::Code) -> Id { if p.failure==Error.none { report(p,tokens,code); p.failure=Error.syntax; } return 0; }
fn expect(p: Parser&,tokens: const Token[:],tag: Tag) -> Token {
 if p.failure!=Error.none { return current(p,tokens); }
 if !at(p,tokens,tag) { fail(p,tokens,c_expected_token); let i=p.tree.diagnostics.len-1; p.tree.diagnostics.items[i].has_expected_token=true; p.tree.diagnostics.items[i].expected_token=tag; return current(p,tokens); }
 return advance(p,tokens);
}
fn newlines(p: Parser&,tokens: const Token[:]) { while eat(p,tokens,t_newline) {} }
fn recover(p: Parser&,tokens: const Token[:],before: i64) {
 p.failure=Error.none;
 if p.index==before&&!at(p,tokens,t_eof) { advance(p,tokens); }
 while !at(p,tokens,t_newline)&&!at(p,tokens,t_eof) { advance(p,tokens); }
 newlines(p,tokens); while eat(p,tokens,t_dedent) { newlines(p,tokens); }
}
fn enter(p: Parser&,tokens: const Token[:]) -> bool { if p.failure!=Error.none { return false; } if p.depth>=256 { fail(p,tokens,c_nesting_limit); return false; } p.depth++; return true; }
fn add(p: Parser&,tokens: const Token[:],tag: u32,a: u32,b: u32,c: u32,start: u32) -> Id {
 if p.failure!=Error.none { return 0; }
 if p.tree.nodes.len>=0xffffffff { return fail(p,tokens,c_table_limit); }
 var end=start; if p.index>0 { end=tokens[p.index-1].end; }
 let id,err=ast::addNodeAndSpan(p.tree,ast::Node {tag,a,b,c},Span {start,end});
 if err!=Error.none { p.failure=err; return 0; }
 return id;
}
fn numeric_failure(p: Parser&,tokens: const Token[:],t: Token,code: u32) -> Id { return add(p,tokens,a_numeric_error,code,t.start,t.end,t.start); }
fn hex_digit_val(c: u8) -> u32, bool {
 if c>='0' && c<='9' { return (c-'0') as u32, true; }
 if c>='a' && c<='f' { return (c-'a'+10) as u32, true; }
 if c>='A' && c<='F' { return (c-'A'+10) as u32, true; }
 return 0, false;
}
fn integer_literal(p: Parser&,source: const u8[:],tokens: const Token[:],t: Token,tag: u32,negative: bool=false) -> Id {
 if p.failure!=Error.none { return 0; }
 let raw=text(source,t);
 let _,suffix=squid_parse_lexer::number_suffix(raw);
 let value,err=squid_parse_lexer::integer_value(raw);
 if err==Error.integer_range { return numeric_failure(p,tokens,t,ast::numericcode_integer_range); }
 if err!=Error.none { return fail(p,tokens,c_invalid_literal); } let high=(value>>32) as u32;
 var flags:u32=0; if high!=0 {flags=1;} if negative {flags|=2;} if suffix!=0 && suffix!=6 && suffix!=7 {flags|=(suffix<<4);}
 var start=t.start; if negative {start=tokens[p.index-2].start;}
 return add(p,tokens,tag,value as! u32,high,flags,start);
}
fn char_literal_node(p: Parser&,source: const u8[:],tokens: const Token[:],t: Token,tag: u32) -> Id {
 if p.failure!=Error.none { return 0; }
 let raw=text(source,t);
 if raw.len<3 || raw[0]!='\'' || raw[raw.len-1]!='\'' { return fail(p,tokens,c_invalid_literal); }
 let inner=raw[1..raw.len-1];
 var cp: u32=0;
 if inner[0]=='\\' {
  if inner.len==2 {
   let e=inner[1];
   if e=='n' { cp=10; }
   else if e=='r' { cp=13; }
   else if e=='t' { cp=9; }
   else if e=='0' { cp=0; }
   else if e=='\\' || e=='\'' || e=='"' { cp=e as u32; }
   else { return fail(p,tokens,c_invalid_literal); }
  } else if inner.len==4 && inner[1]=='x' {
   let hi,ok1=hex_digit_val(inner[2]);
   let lo,ok2=hex_digit_val(inner[3]);
   if !ok1 || !ok2 { return fail(p,tokens,c_invalid_literal); }
   cp=(hi<<4)|lo;
  } else {
   return fail(p,tokens,c_invalid_literal);
  }
 } else {
  let decoded,err=squid_parse_lexer::decode_point(inner);
  if err!=Error.none { return fail(p,tokens,c_invalid_literal); }
  cp=decoded;
 }
 return add(p,tokens,tag,cp,0,8,t.start);
}
fn extra(p: Parser&,tokens: const Token[:],values: const u32[:]) -> u32 {
 if p.failure!=Error.none { return 0; }
 if values.len>0xffffffff-p.tree.extra.len { return fail(p,tokens,c_table_limit); }
 let start=p.tree.extra.len as u32; p.tree.extra.append(values);
 if p.tree.extra.failure!=Error.none { p.failure=p.tree.extra.failure; }
 return start;
}
fn list(p: Parser&,tokens: const Token[:],values: const u32[:]) -> List { let start=extra(p,tokens,values); return List {start,values.len as u32}; }
fn list_node(p: Parser&,tokens: const Token[:],tag: u32,values: const Id[:],start: u32) -> Id { let range=list(p,tokens,values); return add(p,tokens,tag,range.start,range.len,0,start); }
// The delimiter above the final byte distinguishes lengths and embedded zeros.
inline fn shortNameKey(bytes: const u8[:]) -> u64 {
 let n=bytes.len;
 if n>=4 {
  let shift=((n-4)*8) as u32;
  return ((1 as u64)<<((n*8) as u32))|squid_parse_symbols::word4(bytes,0)|(squid_parse_symbols::word4(bytes,n-4)<<shift);
 }
 var bits=bytes[0] as u64;
 if n>=2 {bits|=(bytes[1] as u64)<<8;}
 if n==3 {bits|=(bytes[2] as u64)<<16;}
 return ((1 as u64)<<((n*8) as u32))|bits;
}
fn intern(p: Parser&,tokens: const Token[:],bytes: const u8[:]) -> Symbol {
 if p.failure!=Error.none { return 0; }
 var symbol:Symbol=0; var err=Error.none;
 if bytes.len!=0&&bytes.len<=7 {
  let key=shortNameKey(bytes);
  let slot=(key*0x9e3779b97f4a7c15)>>56;
  if p.short_keys[slot]==key && p.short_symbols[slot]<=p.pool.visible {symbol=p.short_symbols[slot];}
  else {
   symbol,err=squid_parse_symbols::intern(p.pool,bytes);
   if err==Error.none {p.short_keys[slot]=key;p.short_symbols[slot]=symbol;}
  }
 } else {symbol,err=squid_parse_symbols::intern(p.pool,bytes);}
 if err==Error.symbol_limit { return fail(p,tokens,c_table_limit); }
 if err!=Error.none { p.failure=err; return 0; }
 let recorded .= p.recorded;
 if recorded {recorded.push(symbol);if recorded.failure!=Error.none {p.failure=recorded.failure;}}
 return symbol;
}
fn identifier_syntax_at(p: Parser&,t: Token) -> Id {
 if p.failure!=Error.none { return 0; }
 p.tree.diagnostics.push(ast::Diagnostic {code:c_GPU_FRONTEND_SYNTAX_ERROR,start:p.declaration_origin.start,end:p.declaration_origin.end,has_declaration_origin:true,declaration_origin:p.declaration_origin,has_detail_span:true,detail_span:Span {t.start,t.end},has_actual_token:true,actual_token:t.tag});
 p.failure=Error.syntax; return 0;
}
fn identifier_syntax(p: Parser&,tokens: const Token[:]) -> Id { return identifier_syntax_at(p,current(p,tokens)); }
fn identifier(p: Parser&,source: const u8[:],tokens: const Token[:]) -> Symbol {
 if p.failure!=Error.none { return 0; } let t=current(p,tokens);
 if t.tag!=t_identifier&&t.tag!=t_type_identifier { return fail(p,tokens,c_expected_token); }
 advance(p,tokens); return intern(p,tokens,text(source,t));
}
fn lower_identifier(p: Parser&,source: const u8[:],tokens: const Token[:]) -> Symbol { if at(p,tokens,t_type_identifier)||at(p,tokens,t_kw_true)||at(p,tokens,t_kw_false) { return identifier_syntax(p,tokens); } return identifier(p,source,tokens); }
fn type_identifier(p: Parser&,source: const u8[:],tokens: const Token[:]) -> Symbol {
 if at(p,tokens,t_identifier)||at(p,tokens,t_kw_true)||at(p,tokens,t_kw_false) { return identifier_syntax(p,tokens); }
 let t=expect(p,tokens,t_type_identifier); let name=intern(p,tokens,text(source,t)); if at(p,tokens,t_dot) { return identifier_syntax(p,tokens); } return name;
}
fn member_tag(tag: Tag) -> bool { return tag==t_identifier||tag==t_type_identifier||tag==t_kw_not; }
fn member_identifier(p: Parser&,source: const u8[:],tokens: const Token[:]) -> Symbol {
 if p.failure!=Error.none { return 0; } let t=current(p,tokens);
 if !member_tag(t.tag) { return fail(p,tokens,c_expected_token); }
 advance(p,tokens); return intern(p,tokens,text(source,t));
}
fn operator_name_tag(tag: Tag) -> bool { return tag==t_symbol||tag==t_star||tag==t_caret||tag==t_pipe; }
fn operator_name_ahead(p: Parser&,tokens: const Token[:]) -> bool { return at(p,tokens,t_l_paren)&&operator_name_tag(peek(p,tokens,1))&&peek(p,tokens,2)==t_r_paren; }
fn operator_name(p: Parser&,source: const u8[:],tokens: const Token[:]) -> Symbol {
 expect(p,tokens,t_l_paren);
 let op=advance(p,tokens);
 let sym=intern(p,tokens,text(source,op));
 expect(p,tokens,t_r_paren);
 return sym;
}
fn member_qualified(p: Parser&,source: const u8[:],tokens: const Token[:]) -> Symbol {
 let first=current(p,tokens); let name=member_identifier(p,source,tokens);
 if p.failure!=Error.none||!at(p,tokens,t_dot)||current(p,tokens).start!=first.end||!member_tag(peek(p,tokens,1)) { return name; }
 var bytes=Scratchu8Buffer {}; for c in text(source,first) { bytes.push(c); }
 var last_end=first.end;
 while p.failure==Error.none&&at(p,tokens,t_dot)&&current(p,tokens).start==last_end&&member_tag(peek(p,tokens,1)) {
  advance(p,tokens); let t=advance(p,tokens); last_end=t.end; intern(p,tokens,text(source,t)); bytes.push('.'); for c in text(source,t) { bytes.push(c); }
 }
 let __cleanup_result_mq_0: Symbol = intern(p,tokens,bytes.items); bytes.deinit(); return __cleanup_result_mq_0;
 bytes.deinit(); }
fn qualified(p: Parser&,source: const u8[:],tokens: const Token[:]) -> Symbol {
 let first=current(p,tokens); let name=identifier(p,source,tokens);
 if p.failure!=Error.none||!at(p,tokens,t_dot)||current(p,tokens).start!=first.end||!member_tag(peek(p,tokens,1)) { return name; }
 var bytes=Scratchu8Buffer {};  for c in text(source,first) { bytes.push(c); }
 var last_end=first.end;
 while p.failure==Error.none&&at(p,tokens,t_dot)&&current(p,tokens).start==last_end&&member_tag(peek(p,tokens,1)) {
  advance(p,tokens); let t=advance(p,tokens); last_end=t.end; intern(p,tokens,text(source,t)); bytes.push('.'); for c in text(source,t) { bytes.push(c); }
 }
 let __cleanup_result_1_0: Symbol = intern(p,tokens,bytes.items); bytes.deinit(); return __cleanup_result_1_0;
 bytes.deinit(); }
fn constructor_pattern_name(p: Parser&,source: const u8[:],tokens: const Token[:]) -> Symbol {
 let name=qualified(p,source,tokens); if p.failure!=Error.none { return 0; }
 if tokens[p.index-1].tag!=t_type_identifier { return identifier_syntax_at(p,tokens[p.index-1]); } return name;
}
fn string_symbol(p: Parser&,source: const u8[:],tokens: const Token[:]) -> Symbol {
 let t=expect(p,tokens,t_string); if p.failure!=Error.none { return 0; }
 let raw=text(source,t); var bytes=Scratchu8Buffer {};  var i=1;
 while i+1<raw.len {
  var ch=raw[i]; if ch=='\\' {
   i++; let e=raw[i]; if e=='n' { ch='\n'; } else if e=='r' { ch='\r'; } else if e=='t' { ch='\t'; } else if e=='"'||e=='\\' { ch=e; } else { let __cleanup_result_2_0: Symbol = fail(p,tokens,c_invalid_literal); bytes.deinit(); return __cleanup_result_2_0; }
  }
  bytes.push(ch); i++;
 }
 let __cleanup_result_3_0: Symbol = intern(p,tokens,bytes.items); bytes.deinit(); return __cleanup_result_3_0;
 bytes.deinit(); }
fn byte_string_symbol(p: Parser&,source: const u8[:],tokens: const Token[:]) -> Symbol {
 let t=expect(p,tokens,t_byte_string); if p.failure!=Error.none { return 0; }
 let raw=text(source,t); var bytes=Scratchu8Buffer {};  var i=2;
 while i+1<raw.len {
  var ch=raw[i];
  if ch=='\\' {
   i++; let e=raw[i];
   if e=='n' { ch='\n'; }
   else if e=='r' { ch='\r'; }
   else if e=='t' { ch='\t'; }
   else if e=='0' { ch=0; }
   else if e=='"'||e=='\\' { ch=e; }
   else if e=='x' && i+2<raw.len-1 {
    let hi,ok1=hex_digit_val(raw[i+1]);
    let lo,ok2=hex_digit_val(raw[i+2]);
    if !ok1 || !ok2 { let res: Symbol = fail(p,tokens,c_invalid_literal); bytes.deinit(); return res; }
    ch=((hi<<4)|lo) as u8;
    i+=2;
   } else { let res: Symbol = fail(p,tokens,c_invalid_literal); bytes.deinit(); return res; }
  }
  bytes.push(ch); i++;
 }
 let res: Symbol = intern(p,tokens,bytes.items); bytes.deinit(); return res;
}
recursive fn declaration(p: Parser&,source: const u8[:],tokens: const Token[:],declarations_seen: bool,body_declarations_seen: bool,top_level: bool=true) -> Id {
 var published=false; var is_opaque=false;
 if word(p,source,tokens,"pub") { published=true; advance(p,tokens); }
 if !published&&word(p,source,tokens,"export")&&peek(p,tokens,1)==t_l_brace {return import_decl(p,source,tokens,true);}
 let id=declaration_body(p,source,tokens,declarations_seen,body_declarations_seen,is_opaque,published);
 if p.failure!=Error.none {return 0;}
 if published&&(!top_level||p.tree.node(id).tag==a_import_decl||p.tree.testMeta(id).present) {return fail(p,tokens,c_unexpected_token);}
 if published||is_opaque {p.tree.declaration_traits.push(ast::DeclarationTraits{declaration:id,is_opaque:is_opaque,published:published,..});}
 return id;
}
recursive fn declaration_body(p: Parser&,source: const u8[:],tokens: const Token[:],declarations_seen: bool,body_declarations_seen: bool,is_opaque: bool&,published: bool&) -> Id {
 let first=current(p,tokens); p.declaration_origin=Span {first.start,first.end}; if p.depth==0 {p.collection_names=0;} let start=first.start;
 if at(p,tokens,t_kw_import) { if declarations_seen||published { return fail(p,tokens,c_unexpected_token); } return import_decl(p,source,tokens,false); }
 var attributes=ScratchIdBuffer {};
 while p.failure==Error.none&&at(p,tokens,t_at) { let point=current(p,tokens).start; eat(p,tokens,t_at); expect(p,tokens,t_l_bracket); let body=expression(p,source,tokens); expect(p,tokens,t_r_bracket); attributes.push(add(p,tokens,a_attribute,body,0,0,point)); newlines(p,tokens); }
 let attrs=list(p,tokens,attributes.items); if p.failure!=Error.none { attributes.deinit(); return 0; }
 if word(p,source,tokens,"pub") {
  if published {attributes.deinit();return fail(p,tokens,c_unexpected_token);}
  published=true;advance(p,tokens);
 }
 if test_ahead(p,source,tokens) {
  attributes.deinit();
  if published {return fail(p,tokens,c_unexpected_token);}
  return test_declaration(p,source,tokens,attrs);
 }
 if at(p,tokens,t_kw_type)||at(p,tokens,t_kw_data) { let __cleanup_result_8_0: Id = type_declaration(p,source,tokens,attrs,start,is_opaque); attributes.deinit(); return __cleanup_result_8_0; }
 if eat(p,tokens,t_kw_effect) { let name=qualified(p,source,tokens); expect(p,tokens,t_colon); let signature=type_expression(p,source,tokens); let __cleanup_result_9_0: Id = add(p,tokens,a_effect_decl,name,signature,extra(p,tokens,[attrs.start,attrs.len]),start); attributes.deinit(); return __cleanup_result_9_0; }
 var modifier: Symbol=0; var flags: u32=0;
 if at(p,tokens,t_hash)&&text(source,current(p,tokens))=="#" {
  if peek(p,tokens,1)!=t_identifier { attributes.deinit(); return fail(p,tokens,c_unexpected_token); }
  let directive=text(source,tokens[p.index+1]);
  if directive=="kernel" { let decl_id=entry_kernel_declaration(p,source,tokens,attrs,start); attributes.deinit(); return decl_id; }
  if directive=="process" { let decl_id=entry_process_declaration(p,source,tokens,attrs,start); attributes.deinit(); return decl_id; }
  if peek(p,tokens,2)==t_kw_const||peek(p,tokens,2)==t_kw_let||peek(p,tokens,2)==t_kw_func {
   advance(p,tokens); modifier=lower_identifier(p,source,tokens);
  } else {
   attributes.deinit(); return fail(p,tokens,c_unexpected_token);
  }
 } else if at(p,tokens,t_identifier)&&word(p,source,tokens,"io") {
  let next_tag=peek(p,tokens,1);
  if next_tag==t_kw_const||next_tag==t_kw_let {
   advance(p,tokens); flags=1; modifier=intern(p,tokens,"io");
  } else if next_tag==t_kw_func {
   modifier=lower_identifier(p,source,tokens);
  } else if next_tag==t_identifier||next_tag==t_type_identifier||next_tag==t_kw_true||next_tag==t_kw_false {
   let io_start=advance(p,tokens).start; flags=1; modifier=intern(p,tokens,"io");
   let declaration_id=function_declaration_body(p,source,tokens,attrs,start,io_start,modifier,flags); attributes.deinit(); return declaration_id;
  } else {
   attributes.deinit(); return fail(p,tokens,c_expected_token);
  }
 } else {
  if (at(p,tokens,t_type_identifier)||at(p,tokens,t_kw_true)||at(p,tokens,t_kw_false))&&(peek(p,tokens,1)==t_kw_const||peek(p,tokens,1)==t_kw_let||peek(p,tokens,1)==t_kw_func) { let __cleanup_result_10_0: Id = identifier_syntax(p,tokens); attributes.deinit(); return __cleanup_result_10_0; }
  if at(p,tokens,t_identifier)&&(peek(p,tokens,1)==t_kw_const||peek(p,tokens,1)==t_kw_let||peek(p,tokens,1)==t_kw_func) { modifier=lower_identifier(p,source,tokens); }
 }
 if at(p,tokens,t_kw_func) {let declaration_id=function_declaration(p,source,tokens,attrs,start,modifier,flags);attributes.deinit();return declaration_id;}
 var runtime: u32=0; if eat(p,tokens,t_kw_const) {} else if eat(p,tokens,t_kw_let) { runtime=1; } else { let __cleanup_result_11_0: Id = fail(p,tokens,c_expected_token); attributes.deinit(); return __cleanup_result_11_0; }
 let name_point=current(p,tokens).start; var name: Symbol=0; if operator_name_ahead(p,tokens) { name=operator_name(p,source,tokens); } else { name=qualified(p,source,tokens); } var annotation: Id=0; if eat(p,tokens,t_colon) { annotation=type_expression(p,source,tokens); }
 let constraints=where_clause(p,source,tokens); expect(p,tokens,t_equal); let body=binding_value(p,source,tokens,annotation);
 let value=add(p,tokens,a_value_decl,name,body,extra(p,tokens,[annotation,modifier,runtime,constraints.predicates.start,constraints.predicates.len,attrs.start,attrs.len,flags,constraints.node]),start);
 if p.failure!=Error.none { let __cleanup_result_12_0: Id = 0; attributes.deinit(); return __cleanup_result_12_0; }
 if runtime!=0 { p.tree.runtime_names.push(ast::RuntimeName {value,name_point}); } else { p.tree.constant_names.push(ast::RuntimeName {value,name_point}); } let __cleanup_result_13_0: Id = value; attributes.deinit(); return __cleanup_result_13_0;
 attributes.deinit(); }
fn import_decl(p: Parser&,source: const u8[:],tokens: const Token[:],forwarding: bool) -> Id {
 let start=current(p,tokens).start; if forwarding { advance(p,tokens); } else { expect(p,tokens,t_kw_import); }
 var bindings=ScratchIdBuffer {};  var name_space: Symbol=0; var namespace_span=Span {start,start};
 if !forwarding&&eat(p,tokens,t_star) { expect(p,tokens,t_kw_as); let t=current(p,tokens); name_space=lower_identifier(p,source,tokens); namespace_span=Span {t.start,t.end}; }
 else {
  expect(p,tokens,t_l_brace);
  while p.failure==Error.none&&!at(p,tokens,t_r_brace) { let point=current(p,tokens).start; var name: Symbol=0; if operator_name_ahead(p,tokens) { name=operator_name(p,source,tokens); } else { name=identifier(p,source,tokens); } var alias=name; if eat(p,tokens,t_kw_as) { if operator_name_ahead(p,tokens) { alias=operator_name(p,source,tokens); } else { alias=identifier(p,source,tokens); } } bindings.push(add(p,tokens,a_import_binding,name,alias,0,point)); if !eat(p,tokens,t_comma) { break; } }
  expect(p,tokens,t_r_brace);
 }
 if !eat(p,tokens,t_kw_from) { if !word(p,source,tokens,"from") { let __cleanup_result_14_0: Id = fail(p,tokens,c_expected_token); bindings.deinit(); return __cleanup_result_14_0; } advance(p,tokens); }
 let path_token=current(p,tokens); let path=string_symbol(p,source,tokens); let range=list(p,tokens,bindings.items); var tag=a_import_decl; if forwarding { tag=a_export_decl; }
 let __cleanup_result_15_0: Id = add(p,tokens,tag,path,range.start,extra(p,tokens,[range.len,name_space,path_token.start,path_token.end,namespace_span.start,namespace_span.end]),start); bindings.deinit(); return __cleanup_result_15_0;
 bindings.deinit(); }

let t_eof=token::eof;
let t_identifier=token::identifier;
let t_type_identifier=token::type_identifier;
let t_integer=token::integer;
let t_float=token::float;
let t_string=token::string;
let t_intrinsic=token::intrinsic;
let t_symbol=token::symbol;
let t_comment=token::comment;
let t_l_paren=token::l_paren;
let t_r_paren=token::r_paren;
let t_l_bracket=token::l_bracket;
let t_r_bracket=token::r_bracket;
let t_l_brace=token::l_brace;
let t_r_brace=token::r_brace;
let t_comma=token::comma;
let t_dot=token::dot;
let t_selector=token::selector;
let t_dot_dot=token::dot_dot;
let t_colon=token::colon;
let t_colon_equal=token::colon_equal;
let t_arrow=token::arrow;
let t_fat_arrow=token::fat_arrow;
let t_left_arrow=token::left_arrow;
let t_left_tilde=token::left_tilde;
let t_hash=token::hash;
let t_at=token::at;
let t_ellipsis=token::ellipsis;
let t_backtick=token::backtick;
let t_dollar=token::dollar;
let t_star=token::star;
let t_caret=token::caret;
let t_pipe=token::pipe;
let t_bang=token::bang;
let t_equal=token::equal;
let t_kw_import=token::kw_import;
let t_kw_as=token::kw_as;
let t_kw_const=token::kw_const;
let t_kw_let=token::kw_let;
let t_kw_type=token::kw_type;
let t_kw_is=token::kw_is;
let t_kw_data=token::kw_data;
let t_kw_effect=token::kw_effect;
let t_kw_func=token::kw_func;
let t_kw_if=token::kw_if;
let t_kw_then=token::kw_then;
let t_kw_else=token::kw_else;
let t_kw_do=token::kw_do;
let t_kw_produce=token::kw_produce;
let t_kw_case=token::kw_case;
let t_kw_of=token::kw_of;
let t_kw_for=token::kw_for;
let t_kw_in=token::kw_in;
let t_kw_ever=token::kw_ever;
let t_kw_while=token::kw_while;
let t_kw_use=token::kw_use;
let t_kw_return=token::kw_return;
let t_kw_break=token::kw_break;
let t_kw_continue=token::kw_continue;
let t_kw_true=token::kw_true;
let t_kw_false=token::kw_false;
let t_kw_and=token::kw_and;
let t_kw_or=token::kw_or;
let t_kw_from=token::kw_from;
let t_kw_where=token::kw_where;
let t_private_from=token::private_from;
let t_private_where=token::private_where;
let t_newline=token::newline;
let t_indent=token::indent;
let t_dedent=token::dedent;
let t_kw_not=token::kw_not;
let t_semicolon=token::semicolon;
let t_kw_spark=token::kw_spark;
let t_kw_par_spark=token::kw_par_spark;
let t_kw_par_reduce=token::kw_par_reduce;
let t_char_literal=token::char_literal;
let t_byte_string=token::byte_string;
let t_template_string=token::template_string;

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
let a_lazy_use_stmt=ast::tag_lazy_use_stmt;
let a_adapted_use=ast::tag_adapted_use;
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
let a_while_stmt=ast::tag_while_stmt;
let a_while_let_stmt=ast::tag_while_let_stmt;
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
let a_type_int_lit=ast::tag_type_int_lit;
let a_type_int_range=ast::tag_type_int_range;
let a_type_str_lit=ast::tag_type_str_lit;
let a_type_union=ast::tag_type_union;
let a_pattern_string=ast::tag_pattern_string;
let a_pattern_range=ast::tag_pattern_range;
let a_fork_expr=ast::tag_fork_expr;
let a_region_expr=ast::tag_region_expr;
let a_handler_stmt=ast::tag_handler_stmt;
let a_comptime_for=ast::tag_comptime_for;
let a_comptime_if=ast::tag_comptime_if;
let a_comptime_project=ast::tag_comptime_project;
let a_spark_expr=ast::tag_spark_expr;
let a_entry_kernel_decl=ast::tag_entry_kernel_decl;
let a_entry_process_decl=ast::tag_entry_process_decl;
let c_expected_token=ast::code_expected_token;
let c_expected_expression=ast::code_expected_expression;
let c_expected_type=ast::code_expected_type;
let c_expected_pattern=ast::code_expected_pattern;
let c_unexpected_token=ast::code_unexpected_token;
let c_invalid_literal=ast::code_invalid_literal;
let c_string_pattern=ast::code_string_pattern;
let c_string_pattern_arm=ast::code_string_pattern_arm;
let c_string_pattern_fallback=ast::code_string_pattern_fallback;
let c_nesting_limit=ast::code_nesting_limit;
let c_table_limit=ast::code_table_limit;
let c_private_marker=ast::code_private_marker;
let c_break_value=ast::code_break_value;
let c_receiver_parameter=ast::code_receiver_parameter;
let c_GPU_FRONTEND_SYNTAX_ERROR=ast::code_GPU_FRONTEND_SYNTAX_ERROR;
let c_function_return_required=ast::code_function_return_required;
fn type_declaration(p: Parser&,source: const u8[:],tokens: const Token[:],attrs: List,start: u32,is_opaque: bool&) -> Id {
 let old_data=eat(p,tokens,t_kw_data); if !old_data { expect(p,tokens,t_kw_type); }
 let name=type_identifier(p,source,tokens); var params=ScratchIdBuffer {};
 if type_atom_tag(currentTag(p,tokens)) { params.push(type_atom(p,source,tokens)); }
 while p.failure==Error.none&&eat(p,tokens,t_fat_arrow) { expect(p,tokens,t_kw_type); params.push(type_atom(p,source,tokens)); }
 var trait_outputs=ScratchIdBuffer {};
 if !old_data&&eat(p,tokens,t_l_brace) {
  newlines(p,tokens);
  while p.failure==Error.none&&!at(p,tokens,t_r_brace) {
   let out_start=current(p,tokens).start;
   let out_name=lower_identifier(p,source,tokens);
   trait_outputs.push(add(p,tokens,a_contract_type_member,out_name,0,0,out_start));
   if eat(p,tokens,t_comma) { newlines(p,tokens); continue; }
   if at(p,tokens,t_newline) { newlines(p,tokens); continue; }
   break;
  }
  newlines(p,tokens); expect(p,tokens,t_r_brace);
 }
 if !old_data&&trait_outputs.len==0&&eat(p,tokens,t_equal) {
  let body=type_expression(p,source,tokens); let range=list(p,tokens,params.items);
  let __cleanup_result_17_0: Id = add(p,tokens,a_type_alias_decl,name,body,extra(p,tokens,[range.start,range.len,attrs.start,attrs.len]),start); trait_outputs.deinit(); params.deinit(); return __cleanup_result_17_0;
 }
 var effect=false;
 if !old_data {
  expect(p,tokens,t_kw_is);
  if word(p,source,tokens,"trait") {
   advance(p,tokens); expect(p,tokens,t_equal);
   let body_start=expect(p,tokens,t_l_brace).start; newlines(p,tokens);
   var members=ScratchIdBuffer {};
   for out_id in trait_outputs.items { members.push(out_id); }
   while p.failure==Error.none&&!at(p,tokens,t_r_brace) {
    let point=current(p,tokens).start;
    let field=lower_identifier(p,source,tokens);
    expect(p,tokens,t_colon);
    let ty=type_expression(p,source,tokens);
    members.push(add(p,tokens,a_contract_value_member,field,ty,0,point));
    if eat(p,tokens,t_comma) { newlines(p,tokens); continue; }
    if at(p,tokens,t_newline) { newlines(p,tokens); continue; }
    break;
   }
   newlines(p,tokens); expect(p,tokens,t_r_brace);
   let body=list_node(p,tokens,a_where_clause,members.items,body_start);
   let range=list(p,tokens,params.items);
   let trait_result: Id = add(p,tokens,a_contract_decl,name,body,extra(p,tokens,[range.start,range.len,attrs.start,attrs.len]),start);
   members.deinit(); trait_outputs.deinit(); params.deinit(); return trait_result;
  }
  if trait_outputs.len!=0 { let err_res=fail(p,tokens,c_expected_token); trait_outputs.deinit(); params.deinit(); return err_res; }
  // An opaque representation is data with one private constructor spelled like its type.
  if word(p,source,tokens,"opaque") { advance(p,tokens); expect(p,tokens,t_equal); let body=type_expression(p,source,tokens); let range=list(p,tokens,params.items); let constructor=add(p,tokens,a_constructor_ref,name,body,0,start); let constructors=list_node(p,tokens,a_constructors,[constructor],start); is_opaque=true; let opaque_result: Id = add(p,tokens,a_data_decl,name,constructors,extra(p,tokens,[range.start,range.len,attrs.start,attrs.len]),start); trait_outputs.deinit(); params.deinit(); return opaque_result; }
  if eat(p,tokens,t_kw_effect) { effect=true; } else { expect(p,tokens,t_kw_data); }
 }
 trait_outputs.deinit();
 expect(p,tokens,t_equal); var body: Id=0;
 if effect {
  if eat(p,tokens,t_l_brace) {
   var operations=ScratchIdBuffer {};  newlines(p,tokens);
   while p.failure==Error.none&&!at(p,tokens,t_r_brace) {
    let point=current(p,tokens).start; let field=lower_identifier(p,source,tokens); expect(p,tokens,t_colon); let ty=type_expression(p,source,tokens); operations.push(add(p,tokens,a_effect_operation,field,ty,0,point));
    if eat(p,tokens,t_comma) { newlines(p,tokens); continue; } if at(p,tokens,t_newline) { newlines(p,tokens); continue; } break;
   }
   expect(p,tokens,t_r_brace); body=list_node(p,tokens,a_effect_operations,operations.items,start);
   operations.deinit(); } else { body=type_expression(p,source,tokens); }
 } else {
  var constructors=ScratchIdBuffer {};  eat(p,tokens,t_pipe);
  while p.failure==Error.none {
   newlines(p,tokens);
   var c_attrs=ScratchIdBuffer {};
   while p.failure==Error.none&&at(p,tokens,t_at) {
    let ap=current(p,tokens).start; eat(p,tokens,t_at); expect(p,tokens,t_l_bracket);
    let ab=expression(p,source,tokens); expect(p,tokens,t_r_bracket);
    c_attrs.push(add(p,tokens,a_attribute,ab,0,0,ap)); newlines(p,tokens);
   }
   let point=expect(p,tokens,t_hash).start; let constructor=type_identifier(p,source,tokens); var payload: Id=0; if type_atom_at(p,source,tokens,0) { payload=type_expression(p,source,tokens); }
   var c_meta: u32=0;
   if c_attrs.len!=0 { let cr=list(p,tokens,c_attrs.items); c_meta=extra(p,tokens,[cr.start,cr.len])+1; }
   c_attrs.deinit();
   constructors.push(add(p,tokens,a_constructor_ref,constructor,payload,c_meta,point)); if !eat(p,tokens,t_pipe) { break; }
  }
  body=list_node(p,tokens,a_constructors,constructors.items,start);
  constructors.deinit(); }
 let range=list(p,tokens,params.items); var tag=a_data_decl; if effect { tag=a_effect_type_decl; }
 let __cleanup_result_20_0: Id = add(p,tokens,tag,name,body,extra(p,tokens,[range.start,range.len,attrs.start,attrs.len]),start); params.deinit(); return __cleanup_result_20_0;
 params.deinit(); }
fn where_clause(p: Parser&,source: const u8[:],tokens: const Token[:]) -> Where { let start=current(p,tokens).start; if !eat(p,tokens,t_kw_where) { return Where {}; } return predicate_body(p,source,tokens,start); }
recursive fn predicate_body(p: Parser&,source: const u8[:],tokens: const Token[:],start: u32) -> Where {
 expect(p,tokens,t_l_brace); newlines(p,tokens); var predicates=ScratchIdBuffer {};
 while p.failure==Error.none&&!at(p,tokens,t_r_brace) { predicates.push(contract_item(p,source,tokens)); if !eat(p,tokens,t_comma) { break; } newlines(p,tokens); }
 newlines(p,tokens); expect(p,tokens,t_r_brace); let range=list(p,tokens,predicates.items); let id=add(p,tokens,a_where_clause,range.start,range.len,0,start); let __cleanup_result_24_0: Where = Where {range,id}; predicates.deinit(); return __cleanup_result_24_0;
 predicates.deinit(); }
recursive fn contract_item(p: Parser&,source: const u8[:],tokens: const Token[:]) -> Id {
 let start=current(p,tokens).start;
 let kind=qualified(p,source,tokens); var member: Symbol=0; if at(p,tokens,t_string) { member=string_symbol(p,source,tokens); }
 var args=ScratchIdBuffer {};
 while p.failure==Error.none&&type_atom_at(p,source,tokens,0) {
  let point=current(p,tokens).start; let grouped=at(p,tokens,t_l_paren); var arg=type_atom(p,source,tokens);
  if p.failure!=Error.none { let __cleanup_result_25_0: Id = 0; args.deinit(); return __cleanup_result_25_0; }
  if grouped&&p.tree.span(arg).start!=point { arg=add(p,tokens,a_group,arg,0,0,point); } args.push(arg);
 }
 var row: Id=0; if at(p,tokens,t_bang) { row=effect_row(p,source,tokens); } let range=list(p,tokens,args.items);
 let __cleanup_result_26_0: Id = add(p,tokens,a_constraint,kind,member,extra(p,tokens,[range.start,range.len,row]),start); args.deinit(); return __cleanup_result_26_0;
 args.deinit(); }
recursive fn type_expression(p: Parser&,source: const u8[:],tokens: const Token[:]) -> Id {
 if !enter(p,tokens) { return 0; }
 let start=current(p,tokens).start; var parts=ScratchIdBuffer {};  parts.push(type_application(p,source,tokens));
 while p.failure==Error.none&&eat(p,tokens,t_arrow) { parts.push(type_application(p,source,tokens)); }
 var row: Id=0; if at(p,tokens,t_bang) { row=effect_row(p,source,tokens); } if p.failure!=Error.none { let __cleanup_result_1_0: Id = 0; { p.depth--; } let __cleanup_result_27_0: Id = __cleanup_result_1_0; parts.deinit(); return __cleanup_result_27_0; }
 var value=parts.items[parts.len-1]; var i=parts.len-1;
 while i!=0 {
  i--; let result=value; var effects: Id=0; if i==0 { effects=row; }
  value=add(p,tokens,a_type_function,parts.items[i],result,effects,p.tree.span(parts.items[i]).start); if p.failure!=Error.none { let __cleanup_result_2_0: Id = 0; { p.depth--; } let __cleanup_result_28_0: Id = __cleanup_result_2_0; parts.deinit(); return __cleanup_result_28_0; }
  var end=p.tree.span(result).end; if i==0&&row!=0 { end=p.tree.span(row).end; } p.tree.spans.items[value].end=end;
 }
 if parts.len==1&&row!=0 { let __cleanup_result_3_0: Id = add(p,tokens,a_type_effect,value,row,0,start); { p.depth--; } let __cleanup_result_29_0: Id = __cleanup_result_3_0; parts.deinit(); return __cleanup_result_29_0; } let __cleanup_result_4_0: Id = value; { p.depth--; } let __cleanup_result_30_0: Id = __cleanup_result_4_0; parts.deinit(); return __cleanup_result_30_0;
 { p.depth--; }  parts.deinit(); }
recursive fn type_application(p: Parser&,source: const u8[:],tokens: const Token[:]) -> Id {
 let start=current(p,tokens).start;
 // `own T`: the parameter of this type is taken over. `own` is a word only
 // before a type; alone, or before `->`, it is still a type variable.
 let taken=at(p,tokens,t_identifier)&&text(source,current(p,tokens))=="own"&&type_atom_at(p,source,tokens,1);
 if taken { advance(p,tokens); }
 var value=type_atom(p,source,tokens);
 // Only a standalone [a] denotes a producer. Brackets following a
 // type constructor still delimit its arguments, including a single one.
 if p.failure==Error.none&&p.tree.node(value).tag==a_type_array&&p.tree.node(value).b==1 {
  let item=p.tree.children(value)[0];
  value=stream_type(p,tokens,item,start);
 }
 while p.failure==Error.none&&type_atom_at(p,source,tokens,0) { let arg=type_atom(p,source,tokens); value=add(p,tokens,a_type_apply,value,arg,0,start); }
 if taken&&p.failure==Error.none { let end=p.tree.span(value).end; value=add(p,tokens,a_type_usage,ast::usagekind_own as u32,value,0,start); p.tree.spans.items[value].end=end; }
 return value;
}
fn type_literal_int_at(p: Parser&,source: const u8[:],tokens: const Token[:],offset: i64) -> bool {
 let idx=p.index+offset; if idx>=tokens.len { return false; }
 let tag=tokens[idx].tag;
 if tag==t_integer||tag==t_char_literal { return true; }
 return tag==t_symbol&&text(source,tokens[idx])=="-"&&idx+1<tokens.len&&tokens[idx+1].tag==t_integer;
}
fn type_literal_atom_at(p: Parser&,source: const u8[:],tokens: const Token[:],offset: i64) -> bool {
 let idx=p.index+offset; if idx>=tokens.len { return false; }
 if tokens[idx].tag==t_string { return true; }
 return type_literal_int_at(p,source,tokens,offset);
}
fn parse_type_int_lit(p: Parser&,source: const u8[:],tokens: const Token[:]) -> Id {
 let t=current(p,tokens);
 if t.tag==t_symbol&&text(source,t)=="-"&&peek(p,tokens,1)==t_integer {
  advance(p,tokens);
  let mag=current(p,tokens);
  advance(p,tokens);
  return integer_literal(p,source,tokens,mag,a_type_int_lit,true);
 }
 if eat(p,tokens,t_integer) { return integer_literal(p,source,tokens,t,a_type_int_lit); }
 if eat(p,tokens,t_char_literal) { return char_literal_node(p,source,tokens,t,a_type_int_lit); }
 return fail(p,tokens,c_expected_type);
}
fn is_length_ident_keyword(s: const u8[:]) -> bool {
 return s=="where"||s=="is"||s=="data"||s=="trait"||s=="opaque"||s=="effect"||s=="then"||s=="else"||s=="of"||s=="in"||s=="and"||s=="or"||s=="own";
}
fn parenthesized_length_expr_ahead(p: const Parser&,source: const u8[:],tokens: const Token[:]) -> bool {
 var scan=p.index;
 var nest: i64=0;
 var has_op=false;
 var prev_tag=t_l_paren;
 while scan<tokens.len {
  let tok=tokens[scan];
  let st=tok.tag;
  if st==t_r_paren && nest==0 { return has_op; }
  if st==t_l_paren { nest++; prev_tag=st; scan++; continue; }
  if st==t_r_paren { if nest==0 { return false; } nest--; prev_tag=st; scan++; continue; }
  if st==t_integer || st==t_identifier || st==t_type_identifier {
   if st==t_identifier && is_length_ident_keyword(text(source,tok)) { return false; }
   if prev_tag==t_integer || prev_tag==t_identifier || prev_tag==t_type_identifier || prev_tag==t_r_paren { return false; }
   prev_tag=st; scan++; continue;
  }
  if st==t_symbol {
   let sym=text(source,tok);
   if (sym=="+"||sym=="-"||sym=="/") && (prev_tag==t_integer||prev_tag==t_identifier||prev_tag==t_type_identifier||prev_tag==t_r_paren) {
    if nest==0 { has_op=true; }
    prev_tag=st; scan++; continue;
   }
   return false;
  }
  if st==t_star {
   if prev_tag==t_integer {
    if nest==0 { has_op=true; }
    prev_tag=st; scan++; continue;
   }
   return false;
  }
  return false;
 }
 return false;
}
recursive fn parse_type_literal_item(p: Parser&,source: const u8[:],tokens: const Token[:]) -> Id {
 let start=current(p,tokens).start;
 if at(p,tokens,t_string) {
  let sym=string_symbol(p,source,tokens);
  return add(p,tokens,a_type_str_lit,sym,0,0,start);
 }
 let lo=parse_type_int_lit(p,source,tokens);
 if p.failure==Error.none&&at(p,tokens,t_dot_dot) {
  let dd_end=current(p,tokens).end;
  advance(p,tokens);
  let lo_node=p.tree.node(lo);
  let lo_is_zero=lo_node.tag==a_type_int_lit&&lo_node.a==0&&lo_node.b==0&&lo_node.c==0;
  if at(p,tokens,t_equal)&&current(p,tokens).start==dd_end {
   advance(p,tokens);
   let hi=parse_type_int_lit(p,source,tokens);
   return add(p,tokens,a_type_int_range,lo,hi,1,start);
  }
  if at(p,tokens,t_symbol)&&current(p,tokens).start==dd_end&&text(source,current(p,tokens))=="<" {
   advance(p,tokens);
   if type_literal_int_at(p,source,tokens,0) {
    let hi=parse_type_int_lit(p,source,tokens);
    return add(p,tokens,a_type_int_range,lo,hi,0,start);
   }
   if lo_is_zero {
    let len_node=parse_type_length_atom(p,source,tokens);
    if p.failure!=Error.none { return len_node; }
    let head=add(p,tokens,a_type_name,intern(p,tokens,"@storage.Index"),0,0,start);
    return add(p,tokens,a_type_apply,head,len_node,0,start);
   }
   return fail(p,tokens,c_expected_type);
  }
  if type_literal_int_at(p,source,tokens,0) {
   let hi=parse_type_int_lit(p,source,tokens);
   return add(p,tokens,a_type_int_range,lo,hi,0,start);
  }
  if lo_is_zero&&at(p,tokens,t_identifier)&&!is_length_ident_keyword(text(source,current(p,tokens))) {
   let len_node=parse_type_length_atom(p,source,tokens);
   if p.failure!=Error.none { return len_node; }
   let head=add(p,tokens,a_type_name,intern(p,tokens,"@storage.Index"),0,0,start);
   return add(p,tokens,a_type_apply,head,len_node,0,start);
  }
  return add(p,tokens,a_type_int_range,lo,0,2,start);
 }
 return lo;
}
recursive fn parse_type_length_atom(p: Parser&,source: const u8[:],tokens: const Token[:]) -> Id {
 if !enter(p,tokens) { return 0; }
 let lt=current(p,tokens);
 if eat(p,tokens,t_l_paren) {
  let inner=parse_type_length_expr(p,source,tokens);
  expect(p,tokens,t_r_paren);
  p.depth--;
  return inner;
 }
 if lt.tag==t_integer {
  advance(p,tokens);
  let len_name=str("@storage.Len.",text(source,lt));
  let res: Id = add(p,tokens,a_type_name,intern(p,tokens,len_name),0,0,lt.start);
  p.depth--;
  return res;
 }
 if lt.tag==t_identifier || lt.tag==t_type_identifier {
  let res: Id = add(p,tokens,a_type_name,qualified(p,source,tokens),0,0,lt.start);
  p.depth--;
  return res;
 }
 let res: Id = fail(p,tokens,c_expected_type);
 p.depth--;
 return res;
}
recursive fn parse_type_length_mul(p: Parser&,source: const u8[:],tokens: const Token[:]) -> Id {
 var lhs=parse_type_length_atom(p,source,tokens);
 while p.failure==Error.none {
  let start=current(p,tokens).start;
  var op_name: const u8[:] = "";
  if at(p,tokens,t_star) { op_name="@storage.LenMul"; }
  else if at(p,tokens,t_symbol) && text(source,current(p,tokens))=="/" { op_name="@storage.LenDiv"; }
  else { break; }
  advance(p,tokens);
  let rhs=parse_type_length_atom(p,source,tokens);
  let head=add(p,tokens,a_type_name,intern(p,tokens,op_name),0,0,start);
  let partial=add(p,tokens,a_type_apply,head,lhs,0,start);
  lhs=add(p,tokens,a_type_apply,partial,rhs,0,start);
 }
 return lhs;
}
recursive fn parse_type_length_expr(p: Parser&,source: const u8[:],tokens: const Token[:]) -> Id {
 var lhs=parse_type_length_mul(p,source,tokens);
 while p.failure==Error.none && at(p,tokens,t_symbol) {
  let start=current(p,tokens).start;
  let sym=text(source,current(p,tokens));
  var op_name: const u8[:] = "";
  if sym=="+" { op_name="@storage.LenAdd"; }
  else if sym=="-" { op_name="@storage.LenSub"; }
  else { break; }
  advance(p,tokens);
  let rhs=parse_type_length_mul(p,source,tokens);
  let head=add(p,tokens,a_type_name,intern(p,tokens,op_name),0,0,start);
  let partial=add(p,tokens,a_type_apply,head,lhs,0,start);
  lhs=add(p,tokens,a_type_apply,partial,rhs,0,start);
 }
 return lhs;
}
recursive fn type_atom(p: Parser&,source: const u8[:],tokens: const Token[:]) -> Id {
 if !enter(p,tokens) { return 0; }  let start=current(p,tokens).start;
 if type_literal_atom_at(p,source,tokens,0) {
  let first=parse_type_literal_item(p,source,tokens);
  if p.failure==Error.none&&p.tree.node(first).tag!=a_type_apply&&at(p,tokens,t_pipe)&&type_literal_atom_at(p,source,tokens,1) {
   var items=ScratchIdBuffer {};
   items.push(first);
   while p.failure==Error.none&&at(p,tokens,t_pipe)&&type_literal_atom_at(p,source,tokens,1) {
    advance(p,tokens);
    items.push(parse_type_literal_item(p,source,tokens));
   }
   let u: Id = list_node(p,tokens,a_type_union,items.items,start);
   items.deinit();
   p.depth--;
   return u;
  }
  p.depth--;
  return first;
 }
 if at(p,tokens,t_star) {
  advance(p,tokens); let inner=type_atom(p,source,tokens);
  let head=add(p,tokens,a_type_name,intern(p,tokens,"@storage.Shared"),0,0,start);
  let __cleanup_result_star_0: Id = add(p,tokens,a_type_apply,head,inner,0,start); { p.depth--; } return __cleanup_result_star_0;
 }
 if at(p,tokens,t_hash)&&text(source,current(p,tokens))=="#"&&peek(p,tokens,1)==t_l_bracket {
  advance(p,tokens); advance(p,tokens);
  var has_semi=false; var nest=0; var scan=p.index;
  while scan<tokens.len {
   let st=tokens[scan].tag;
   if st==t_l_paren||st==t_l_bracket||st==t_l_brace { nest++; }
   else if st==t_r_paren||st==t_r_bracket||st==t_r_brace { if nest==0 { break; } nest--; }
   else if st==t_semicolon&&nest==0 { has_semi=true; break; }
   else if (st==t_newline||st==t_eof)&&nest==0 { break; }
   scan++;
  }
  var len_node: Id=0;
  var length_polymorphic=false;
  var is_min_length=false;
  if has_semi {
   if at(p,tokens,t_symbol) && text(source,current(p,tokens))=="?" {
    advance(p,tokens); length_polymorphic=true;
   }
   if length_polymorphic {
    let lt=current(p,tokens);
    if lt.tag==t_identifier {
     advance(p,tokens);
     let len_name=str("@storage.Shape.",text(source,lt));
     len_node=add(p,tokens,a_type_name,intern(p,tokens,len_name),0,0,lt.start);
    } else {
     let __cleanup_result_len_0: Id = fail(p,tokens,c_expected_type); { p.depth--; } return __cleanup_result_len_0;
    }
   } else {
    len_node=parse_type_length_expr(p,source,tokens);
    if p.failure!=Error.none { { p.depth--; } return len_node; }
    if eat(p,tokens,t_dot_dot) { is_min_length=true; }
   }
   expect(p,tokens,t_semicolon);
  }
  let elem=type_expression(p,source,tokens);
  expect(p,tokens,t_r_bracket);
  if has_semi {
   let name=if length_polymorphic {"@storage.ShapedArray"} else if is_min_length {"@storage.MinArray"} else {"@storage.SizedArray"};
   let head=add(p,tokens,a_type_name,intern(p,tokens,name),0,0,start);
   let partial=add(p,tokens,a_type_apply,head,len_node,0,start);
   let __cleanup_result_sized_0: Id = add(p,tokens,a_type_apply,partial,elem,0,start); { p.depth--; } return __cleanup_result_sized_0;
  }
  let head=add(p,tokens,a_type_name,intern(p,tokens,"Array"),0,0,start);
  let __cleanup_result_arr_0: Id = add(p,tokens,a_type_apply,head,elem,0,start); { p.depth--; } return __cleanup_result_arr_0;
 }
 if packed_bracket_at(p,source,tokens,0) {
  advance(p,tokens); advance(p,tokens);
  let elem=type_expression(p,source,tokens);
  expect(p,tokens,t_r_bracket);
  let head=add(p,tokens,a_type_name,intern(p,tokens,"@storage.Packed"),0,0,start);
  let __cleanup_result_packed_0: Id = add(p,tokens,a_type_apply,head,elem,0,start); { p.depth--; } return __cleanup_result_packed_0;
 }
 if seq_bracket_at(p,source,tokens,0) {
  advance(p,tokens); advance(p,tokens);
  let elem=type_expression(p,source,tokens);
  expect(p,tokens,t_r_bracket);
  let head=add(p,tokens,a_type_name,intern(p,tokens,"@storage.Seq"),0,0,start);
  let __cleanup_result_seq_0: Id = add(p,tokens,a_type_apply,head,elem,0,start); { p.depth--; } return __cleanup_result_seq_0;
 }
 if at(p,tokens,t_caret)||(at(p,tokens,t_symbol)&&text(source,current(p,tokens))=="&") {
  let link=advance(p,tokens).tag==t_caret; let view=!link&&eat(p,tokens,t_l_bracket); var storage_name: const u8[:]="@storage.Ref";
  if link { storage_name="@storage.Link"; } else if view {
   var has_semi=false; var nest=0; var scan=p.index;
   while scan<tokens.len {
    let st=tokens[scan].tag;
    if st==t_l_paren||st==t_l_bracket||st==t_l_brace { nest++; }
    else if st==t_r_paren||st==t_r_bracket||st==t_r_brace { if nest==0 { break; } nest--; }
    else if st==t_semicolon&&nest==0 { has_semi=true; break; }
    else if (st==t_newline||st==t_eof)&&nest==0 { break; }
    scan++;
   }
   if has_semi {
    let len_node=parse_type_length_expr(p,source,tokens);
    if p.failure!=Error.none { { p.depth--; } return len_node; }
    expect(p,tokens,t_semicolon);
    let elem=type_expression(p,source,tokens);
    expect(p,tokens,t_r_bracket);
    let head=add(p,tokens,a_type_name,intern(p,tokens,"@storage.SizedView"),0,0,start);
    let partial=add(p,tokens,a_type_apply,head,len_node,0,start);
    let __cleanup_result_sview_0: Id = add(p,tokens,a_type_apply,partial,elem,0,start); { p.depth--; } return __cleanup_result_sview_0;
   }
   storage_name="@storage.View";
  }
  let name=add(p,tokens,a_type_name,intern(p,tokens,storage_name),0,0,start); var element: Id=0;
  if view { element=type_expression(p,source,tokens); expect(p,tokens,t_r_bracket); } else { element=type_atom(p,source,tokens); }
  let __cleanup_result_5_0: Id = add(p,tokens,a_type_apply,name,element,0,start); { p.depth--; } return __cleanup_result_5_0;
 }
 if at(p,tokens,t_identifier)||at(p,tokens,t_type_identifier) { let __cleanup_result_13_0: Id = add(p,tokens,a_type_name,qualified(p,source,tokens),0,0,start); { p.depth--; } return __cleanup_result_13_0; }
 if eat(p,tokens,t_l_brace) {
  var fields=ScratchIdBuffer {}; newlines(p,tokens);
  while p.failure==Error.none&&!at(p,tokens,t_r_brace) {
   let point=current(p,tokens).start;
   var f_attrs=ScratchIdBuffer {};
   while p.failure==Error.none&&at(p,tokens,t_at) {
    let ap=current(p,tokens).start; eat(p,tokens,t_at); expect(p,tokens,t_l_bracket);
    let ab=expression(p,source,tokens); expect(p,tokens,t_r_bracket);
    f_attrs.push(add(p,tokens,a_attribute,ab,0,0,ap)); newlines(p,tokens);
   }
   let name=lower_identifier(p,source,tokens); var value: Id=0; if eat(p,tokens,t_colon) { value=type_expression(p,source,tokens); }
   var def_expr: Id=0; if eat(p,tokens,t_equal) { def_expr=expression(p,source,tokens); }
   var f_meta: u32=0;
   if f_attrs.len!=0||def_expr!=0 {
    let fr=list(p,tokens,f_attrs.items);
    f_meta=extra(p,tokens,[fr.start,fr.len,def_expr])+1;
   }
   f_attrs.deinit();
   fields.push(add(p,tokens,a_type_field,name,value,f_meta,point));
   if eat(p,tokens,t_comma) { newlines(p,tokens); continue; }
   if at(p,tokens,t_newline) { newlines(p,tokens); continue; }
   break;
  }
  newlines(p,tokens); expect(p,tokens,t_r_brace); let __cleanup_result_14_0: Id = list_node(p,tokens,a_type_record,fields.items,start); { p.depth--; } let __cleanup_result_31_0: Id = __cleanup_result_14_0; fields.deinit(); return __cleanup_result_31_0;
  fields.deinit(); }
 let array=eat(p,tokens,t_l_bracket); if !array&&!eat(p,tokens,t_l_paren) { let __cleanup_result_15_0: Id = fail(p,tokens,c_expected_type); { p.depth--; } return __cleanup_result_15_0; }
 if !array&&at(p,tokens,t_identifier)&&peek(p,tokens,1)==t_colon { let name=lower_identifier(p,source,tokens); expect(p,tokens,t_colon); let annotation=type_expression(p,source,tokens); expect(p,tokens,t_r_paren); let __cleanup_result_16_0: Id = add(p,tokens,a_type_binder,name,annotation,0,start); { p.depth--; } return __cleanup_result_16_0; }
 if !array&&parenthesized_length_expr_ahead(p,source,tokens) { let lres=parse_type_length_expr(p,source,tokens); expect(p,tokens,t_r_paren); { p.depth--; } return lres; }
 var end=t_r_paren; if array { end=t_r_bracket; } var values=ScratchIdBuffer {};  var tuple=false;
 while p.failure==Error.none&&!at(p,tokens,end) { values.push(type_expression(p,source,tokens)); if !eat(p,tokens,t_comma) { break; } tuple=true; }
 expect(p,tokens,end); if p.failure!=Error.none { let __cleanup_result_17_0: Id = 0; { p.depth--; } let __cleanup_result_32_0: Id = __cleanup_result_17_0; values.deinit(); return __cleanup_result_32_0; }
 if !array&&!tuple&&values.len==1 { p.tree.type_conversion_origins.push(ast::TypeConversionOrigin {values.items[0],start}); let __cleanup_result_18_0: Id = values.items[0]; { p.depth--; } let __cleanup_result_33_0: Id = __cleanup_result_18_0; values.deinit(); return __cleanup_result_33_0; }
 var tag=a_type_product; if array { tag=a_type_array; } let __cleanup_result_19_0: Id = list_node(p,tokens,tag,values.items,start); { p.depth--; } let __cleanup_result_34_0: Id = __cleanup_result_19_0; values.deinit(); return __cleanup_result_34_0;
 { p.depth--; }  values.deinit(); }
recursive fn effect_row(p: Parser&,source: const u8[:],tokens: const Token[:]) -> Id { let start=expect(p,tokens,t_bang).start; return effect_row_body(p,source,tokens,start); }
recursive fn effect_row_body(p: Parser&,source: const u8[:],tokens: const Token[:],start: u32) -> Id {
 expect(p,tokens,t_l_brace); var labels=ScratchIdBuffer {};
 while p.failure==Error.none&&!at(p,tokens,t_pipe)&&!at(p,tokens,t_r_brace) { labels.push(type_application(p,source,tokens)); if !eat(p,tokens,t_comma) { break; } }
 var tail: Id=0; if eat(p,tokens,t_pipe) { let t=current(p,tokens); let name=lower_identifier(p,source,tokens); tail=add(p,tokens,a_type_name,name,0,0,t.start); }
 expect(p,tokens,t_r_brace); let range=list(p,tokens,labels.items); let __cleanup_result_37_0: Id = add(p,tokens,a_effect_row,range.start,range.len,tail,start); labels.deinit(); return __cleanup_result_37_0;
 labels.deinit(); }
fn fork_ahead(p: Parser&,source: const u8[:],tokens: const Token[:]) -> bool {
 if !at(p,tokens,t_identifier)||!word(p,source,tokens,"fork") { return false; }
 var scan=p.index+1;
 if scan>=tokens.len||tokens[scan].tag!=t_identifier { return false; }
 scan++;
 while scan<tokens.len&&tokens[scan].tag==t_comma {
  scan++;
  if scan>=tokens.len||tokens[scan].tag!=t_identifier { return false; }
  scan++;
 }
 return scan<tokens.len&&tokens[scan].tag==t_colon;
}
recursive fn fork_expression(p: Parser&,source: const u8[:],tokens: const Token[:]) -> Id {
 let start=advance(p,tokens).start;
 var entries=ScratchIdBuffer {};
 while p.failure==Error.none {
  let pt=current(p,tokens).start;
  let sym=lower_identifier(p,source,tokens);
  let outer=add(p,tokens,a_name,sym,0,0,pt);
  entries.push(add(p,tokens,a_field,sym,outer,0,pt));
  if !eat(p,tokens,t_comma) { break; }
 }
 expect(p,tokens,t_colon);
 let saved=p.returns;
 p.returns=ReturnScope {};
 let body=suite(p,source,tokens);
 p.returns=saved;
 let range=list(p,tokens,entries.items);
 let result: Id = add(p,tokens,a_fork_expr,range.start,range.len,body,start);
 entries.deinit();
 return result;
}
fn region_ahead(p: Parser&,source: const u8[:],tokens: const Token[:]) -> bool {
 if !at(p,tokens,t_identifier)||!word(p,source,tokens,"region") { return false; }
 if peek(p,tokens,1)!=t_colon { return false; }
 return tokens[p.index].end==tokens[p.index+1].start || peek(p,tokens,2)==t_newline;
}
recursive fn region_expression(p: Parser&,source: const u8[:],tokens: const Token[:]) -> Id {
 let start=advance(p,tokens).start;
 expect(p,tokens,t_colon);
 let saved=p.returns;
 p.returns=ReturnScope {};
 let block_=suite(p,source,tokens);
 p.returns=saved;
 if p.failure!=Error.none { return 0; }
 p.tree.nodes.items[block_].tag=a_region_expr;
 p.tree.nodes.items[block_].c=0;
 p.tree.spans.items[block_].start=start;
 return block_;
}
recursive fn expression(p: Parser&,source: const u8[:],tokens: const Token[:]) -> Id {
 // Expression-local suites (do, case arms, etc.) don't publish rebindings
 // into their enclosing statement. A nested producer establishes its own scope.
 if p.producer.step!=0 {
  let saved=p.producer;
  p.producer=ProducerScope {};
  let value=expression(p,source,tokens);
  p.producer=saved;
  return value;
 }
 if !enter(p,tokens) { return 0; }
 if at(p,tokens,t_kw_produce) {
  let value=producer_block(p,source,tokens);
  p.depth--; return value;
 }
 if fork_ahead(p,source,tokens) { let __cleanup_result_fork_0: Id = fork_expression(p,source,tokens); { p.depth--; } return __cleanup_result_fork_0; }
 if region_ahead(p,source,tokens) { let __cleanup_result_region_0: Id = region_expression(p,source,tokens); { p.depth--; } return __cleanup_result_region_0; }
 if at(p,tokens,t_kw_func) { let __cleanup_result_28_0: Id = lambda(p,source,tokens); { p.depth--; } return __cleanup_result_28_0; } if at(p,tokens,t_kw_do) { let __cleanup_result_29_0: Id = do_block(p,source,tokens); { p.depth--; } return __cleanup_result_29_0; } if at(p,tokens,t_kw_if) { let __cleanup_result_30_0: Id = if_expression(p,source,tokens); { p.depth--; } return __cleanup_result_30_0; } if at(p,tokens,t_kw_case) { let __cleanup_result_31_0: Id = case_expression(p,source,tokens); { p.depth--; } return __cleanup_result_31_0; } let __cleanup_result_32_0: Id = infix(p,source,tokens); { p.depth--; } return __cleanup_result_32_0;
 { p.depth--; } }
fn test_ahead(p: Parser&,source: const u8[:],tokens: const Token[:]) -> bool {
 if !at(p,tokens,t_identifier) || !word(p,source,tokens,"test") { return false; }
 return peek(p,tokens,1)==t_string ||
  (peek(p,tokens,1)==t_identifier && peek(p,tokens,2)==t_string && text(source,tokens[p.index+1])=="expect_trap");
}
fn test_symbol(p: Parser&,source: const u8[:],tokens: const Token[:]) -> Symbol {
 // User identifiers can use the same prefix, including declarations later in the file.
 while true {
  let spelling=str("__squid_test_",p.test_count);
  p.test_count++;
  var collision=false;
  for token in tokens {
   if token.tag==t_identifier && text(source,token)==spelling { collision=true; break; }
  }
  if !collision { return intern(p,tokens,spelling); }
 }
 abort("test symbol search ended unexpectedly");
}
recursive fn test_declaration(p: Parser&,source: const u8[:],tokens: const Token[:],attributes: List) -> Id {
 let start=advance(p,tokens).start;
 let is_trap=eat(p,tokens,t_identifier);
 let display_name=string_symbol(p,source,tokens);
 for byte in source[p.test_line_offset..start] {
  if byte=='\n' { p.test_line++; }
 }
 p.test_line_offset=start;
 let parameter=add(p,tokens,a_parameter,0,0,extra(p,tokens,[1 as u32,0,0,0]),start);
 var body:Id=0;
 if eat(p,tokens,t_colon) {
  body=suite(p,source,tokens);
 } else {
  expect(p,tokens,t_fat_arrow);
  let parsed,is_suite=lambda_body(p,source,tokens);
  body=parsed;
  if is_suite && p.failure==Error.none { p.tree.extra.items[p.tree.node(parameter).c]|=2; }
 }
 if p.failure!=Error.none { return 0; }
 let lambda_id=add(p,tokens,a_lambda,parameter,body,0,start);
 let name=test_symbol(p,source,tokens);
 let declaration_id=add(p,tokens,a_value_decl,name,lambda_id,
  extra(p,tokens,[0 as u32,0,0,0,0,attributes.start,attributes.len,0,0]),start);
 if p.failure!=Error.none { return 0; }
 p.tree.constant_names.push(ast::RuntimeName{declaration_id,start});
 p.tree.declaration_traits.push(ast::DeclarationTraits{declaration:declaration_id,private:true,..});
 p.tree.test_meta.push(ast::TestMeta{declaration_id,display_name,p.test_line,is_trap});
 return declaration_id;
}
recursive fn function_declaration_body(p:Parser&,source:const u8[:],tokens:const Token[:],attributes:List,start:u32,function_start:u32,modifier:Symbol,flags:u32)->Id {
 let name_token=current(p,tokens);if name_token.tag==t_kw_true||name_token.tag==t_kw_false {return identifier_syntax_at(p,name_token);}
 let name_point=name_token.start;var name: Symbol=0;if operator_name_ahead(p,tokens) {name=operator_name(p,source,tokens);} else {name=qualified(p,source,tokens);}if p.failure!=Error.none {return 0;}
 if name_token.tag==t_type_identifier&&tokens[p.index-1].start==name_token.start {return identifier_syntax_at(p,name_token);}
 var constraints=Where {};if !enter(p,tokens) {return 0;}let body=lambda_tail(p,source,tokens,function_start,true,constraints);p.depth--;if p.failure!=Error.none {return 0;}
 let declaration_id=add(p,tokens,a_value_decl,name,body,extra(p,tokens,[0 as u32,modifier,0,constraints.predicates.start,constraints.predicates.len,attributes.start,attributes.len,flags|2,constraints.node]),start);if p.failure!=Error.none {return 0;}
 p.tree.constant_names.push(ast::RuntimeName{declaration_id,name_point});return declaration_id;
}
recursive fn function_declaration(p:Parser&,source:const u8[:],tokens:const Token[:],attributes:List,start:u32,modifier:Symbol,flags:u32)->Id {
 let function_start=expect(p,tokens,t_kw_func).start;if p.failure!=Error.none {return 0;}
 return function_declaration_body(p,source,tokens,attributes,start,function_start,modifier,flags);
}
recursive fn lambda(p: Parser&,source: const u8[:],tokens: const Token[:]) -> Id {
 let start=expect(p,tokens,t_kw_func).start;if p.failure!=Error.none {return 0;}var constraints=Where {};return lambda_tail(p,source,tokens,start,false,constraints);
}
recursive fn lambda_tail(p:Parser&,source:const u8[:],tokens:const Token[:],start:u32,declaration:bool,declaration_where:Where&)->Id {
 var parameters=ScratchLambdaParameterBuffer {};
 while p.failure==Error.none {
  let point=current(p,tokens).start; var unit=false; var own=false; var name: Symbol=0; var annotation: Id=0; var constraints=Where {}; var pattern_parameter: Id=0; var stream: Id=0;
  if eat(p,tokens,t_l_paren) {
   if eat(p,tokens,t_r_paren) { unit=true; }
   else {
    if word(p,source,tokens,"own")&&pattern_tag(peek(p,tokens,1)) { advance(p,tokens); own=true; }
    let tag=currentTag(p,tokens);
    let named=tag==t_identifier||tag==t_type_identifier||tag==t_kw_true||tag==t_kw_false;
    if named&&(peek(p,tokens,1)==t_colon||peek(p,tokens,1)==t_r_paren) {
     name=lower_identifier(p,source,tokens);
    } else {
     let first=pattern(p,source,tokens);
     pattern_parameter=lambda_pattern_tail(p,source,tokens,first,point);
    }
    if eat(p,tokens,t_colon) {
     // `own` on the whole type takes ownership of this parameter.
     let bracket=at(p,tokens,t_l_bracket);
     annotation=type_expression(p,source,tokens);
     // A standalone stream input admits any iterable. A function taking
     // a stream ([a] -> b) is still a function parameter.
     if bracket && !own && name!=0 && p.failure==Error.none && p.tree.node(annotation).tag==a_type_function {
      let head=p.tree.node(p.tree.node(annotation).a);
      if head.tag==a_type_function && p.tree.node(head.a).tag==a_type_usage {
       stream=annotation;
       annotation=0;
      }
     }
     // The checker reports a second `own` that is left on the type.
     if !own&&p.failure==Error.none&&p.tree.node(annotation).tag==a_type_usage&&p.tree.node(annotation).a==(ast::usagekind_own as u32) { own=true; annotation=p.tree.node(annotation).b; }
     constraints=where_clause(p,source,tokens);
    }
    expect(p,tokens,t_r_paren);
   }
  } else if at(p,tokens,t_hash)||at(p,tokens,t_l_bracket)||at(p,tokens,t_l_brace) {
   pattern_parameter=pattern(p,source,tokens);
  } else { name=lower_identifier(p,source,tokens); }
  if pattern_parameter!=0 { name=collection_name(p,tokens,point); }
  var flags: u32=0; if unit { flags=1; } if own { flags|=8; }
  if stream!=0 { flags|=ast::stream_parameter; }
  let input=if stream==0 {name} else {collection_name(p,tokens,point)};
  let parameter=add(p,tokens,a_parameter,input,annotation,extra(p,tokens,[flags,constraints.predicates.start,constraints.predicates.len,constraints.node]),point);
  if p.failure!=Error.none { let __cleanup_result_38_0: Id = 0; parameters.deinit(); return __cleanup_result_38_0; } if pattern_parameter!=0 { p.tree.extra.items[p.tree.node(parameter).c]|=4; }
  parameters.push(LambdaParameter {parameter,pattern_parameter,name,point,stream}); if !eat(p,tokens,t_arrow) { break; } if parameters.len>=256 { let __cleanup_result_39_0: Id = fail(p,tokens,c_nesting_limit); parameters.deinit(); return __cleanup_result_39_0; }
 }
 var result: Id=0; if eat(p,tokens,t_colon) { result=type_expression(p,source,tokens); } if declaration { declaration_where=where_clause(p,source,tokens); } expect(p,tokens,t_fat_arrow);
 let saved_fn_params=save_scope_bindings(p);
 for parameter in parameters.items {
  if parameter.pattern!=0 { record_pattern_shadows(p,parameter.pattern); }
  else if parameter.name!=0 {
   let ann=p.tree.node(parameter.node).b;
   push_scope_binding(p,parameter.name,parameter.stream==0&&is_written_function_type(p,ann));
  }
 }
 var body,is_suite_body=lambda_body(p,source,tokens);
 restore_scope_bindings(p,saved_fn_params);
 if p.failure!=Error.none { let __cleanup_result_41_0: Id = 0; parameters.deinit(); return __cleanup_result_41_0; }
 // Bind the input once. Its driver is opened only on traversal.
 var prefix=ScratchIdBuffer {};
 for parameter in parameters.items {
  if parameter.stream==0 {continue;}
  let point=parameter.start;
  // Pair the generated receiver with the signature declared by [a].
  // A plain iterable loop has no corresponding parameter annotation.
  let input=add(p,tokens,a_name,p.tree.node(parameter.node).a,parameter.stream,0,point);
  let source_=stream_input(p,tokens,input,parameter.stream,point);
  let target=add(p,tokens,a_pattern_name,parameter.name,0,0,point);
  prefix.push(add(p,tokens,a_let_stmt,target,source_,extra(p,tokens,[parameter.stream,0,0,0,0]),point));
 }
 if prefix.len!=0 {
  if is_suite_body {for child in p.tree.children(body) {prefix.push(child);}}
  else {prefix.push(add(p,tokens,a_function_return_stmt,body,0,0,start));}
  body=list_node(p,tokens,a_block,prefix.items,start);
  is_suite_body=true;
 }
 prefix.deinit();
 if is_suite_body { p.tree.extra.items[p.tree.node(parameters.items[parameters.len-1].node).c]|=2; }
 var index=parameters.len;
 while index!=0 {
  index--; let parameter=parameters.items[index];
  if parameter.pattern!=0 {
   let argument=add(p,tokens,a_name,parameter.name,0,0,parameter.start);
   let binding=add(p,tokens,a_let_stmt,parameter.pattern,argument,extra(p,tokens,[0 as u32,0,0,0,0]),parameter.start);
   let result=add(p,tokens,a_return_stmt,body,0,0,parameter.start);
   body=list_node(p,tokens,a_block,[binding,result],parameter.start);
  }
  var annotation: Id=0; if index==parameters.len-1 { annotation=result; } var point=parameter.start; if index==0 { point=start; } body=add(p,tokens,a_lambda,parameter.node,body,annotation,point);
 }
 let __cleanup_result_42_0: Id = body; parameters.deinit(); return __cleanup_result_42_0;
 parameters.deinit(); }
recursive fn lambda_body(p: Parser&,source: const u8[:],tokens: const Token[:]) -> Id,bool {
 let saved=p.returns;
 let saved_adapter=p.use_adapter;
 let saved_producer=p.producer;
 p.producer=ProducerScope {};
 p.returns=ReturnScope {};
 p.use_adapter=0;
 let body,is_suite=parse_lambda_body(p,source,tokens);
 p.producer=saved_producer;
 p.returns=saved;
 p.use_adapter=saved_adapter;
 return body,is_suite;
}
recursive fn parse_lambda_body(p: Parser&,source: const u8[:],tokens: const Token[:]) -> Id,bool {
 var body: Id=0; var is_suite_body=false;
 if at(p,tokens,t_newline)&&peek(p,tokens,1)==t_indent {
  return suite_body(p,source,tokens,true,true);
 } else {
  let token=current(p,tokens);
  let returned=eat(p,tokens,t_kw_return);
  let target=if returned {return_target(p,source,tokens,token.end,true)} else {0 as Symbol};
  if returned && (target!=0 || at(p,tokens,t_kw_use)) {
   let start=if target==0 && p.index+1<tokens.len {tokens[p.index+1].start} else {token.start};
   let binding,ret=return_parts(p,source,tokens,start,target,true);
   let operand=p.tree.node(ret).a;
   if binding!=0 {body=list_node(p,tokens,a_block,[binding,ret],start);is_suite_body=true;}
   else if target==0&&p.failure==Error.none&&p.tree.node(operand).tag==a_group&&p.tree.node(operand).b==ast::use_group {body=operand;}
   else {body=list_node(p,tokens,a_block,[ret],start);is_suite_body=true;}
  } else if !returned&&word(p,source,tokens,"abort") {
   body=single_statement(p,source,tokens,current(p,tokens).start);
  } else if !returned&&at(p,tokens,t_kw_use) {
   let stmt_start=current(p,tokens).start;
   let first,second=use_parts(p,source,tokens);
   if second!=0 { body=list_node(p,tokens,a_block,[first,second],stmt_start); }
   else { body=list_node(p,tokens,a_block,[first],stmt_start); }
   is_suite_body=false;
  } else if !returned&&(assignment_operator(p,tokens)==t_colon_equal||assignment_operator(p,tokens)==t_equal) {
   let stmt_start=current(p,tokens).start;
   body=single_statement(p,source,tokens,stmt_start);
   is_suite_body=false;
  } else {
   // A plain tail do shares the function's destination. Nested do
   // expressions still need their own result destination.
   if at(p,tokens,t_kw_do)&&peek(p,tokens,1)==t_colon {
    body=do_block(p,source,tokens,false);
   } else if at(p,tokens,t_kw_produce) {
    // A bare producer returns a source. Keep its generated step and seed
    // out of the enclosing function's curried parameter list.
    let start=current(p,tokens).start;
    body=expression(p,source,tokens);
    if p.failure==Error.none && p.tree.node(body).tag==a_lambda {
     let ret=add(p,tokens,a_function_return_stmt,body,0,0,start);
     body=list_node(p,tokens,a_block,[ret],start);
     is_suite_body=true;
    }
   } else {body=expression(p,source,tokens);}
  }
 }
 return body,is_suite_body;
}
recursive fn do_block(p: Parser&,source: const u8[:],tokens: const Token[:],block_returns:bool=true) -> Id {
 let start=expect(p,tokens,t_kw_do).start;
 var resolver: Id=0;
 if !at(p,tokens,t_colon) { resolver=application(p,source,tokens,false); }
 expect(p,tokens,t_colon);
 let saved=p.returns;
 let saved_adapter=p.use_adapter;
 p.returns=ReturnScope {local_result:block_returns,explicit_do:true};
 p.use_adapter=0;
 var binding: Id=0;
 if resolver!=0 {
  p.use_adapter=collection_name(p,tokens,start);
  binding=collection_binding(p,tokens,p.use_adapter,resolver,start);
 }
 let block_,ignored=suite_body(p,source,tokens,false,false,binding);
 var pending=p.returns.pending;
 p.returns=saved;
 p.use_adapter=saved_adapter;
 if p.failure!=Error.none { return 0; }
 // Patch local return[do] targets once the block has its syntax id.
 // A case arm can introduce another result scope between the two.
 while pending!=0 {
  let previous=p.tree.node(pending).c;
  p.tree.nodes.items[pending].c=block_;
  pending=previous;
 }
 p.tree.nodes.items[block_].c=resolver;
 p.tree.spans.items[block_].start=start;
 return block_;
}
recursive fn if_expression(p: Parser&,source: const u8[:],tokens: const Token[:]) -> Id { let start=expect(p,tokens,t_kw_if).start; let condition=infix(p,source,tokens); expect(p,tokens,t_kw_then); let consequence=expression(p,source,tokens); expect(p,tokens,t_kw_else); let fallback=expression(p,source,tokens); return add(p,tokens,a_if_expr,condition,consequence,fallback,start); }
fn lexical_fixity(spelling: const u8[:]) -> u32, u32, bool {
 if spelling.len==0 { return 0,0,false; }
 if spelling=="or" { return 20,1,true; }
 if spelling=="and" { return 25,1,true; }
 if spelling.len>=2&&spelling[0]=='|'&&spelling[1]=='>' { return 5,0,true; }
 if spelling.len>=2&&spelling[0]=='<'&&spelling[1]=='|' { return 5,1,true; }
 if spelling[0]=='$' { return 10,1,true; }
 if spelling=="<<"||spelling==">>"||spelling==">>>" { return 55,0,true; }
 if spelling=="<<<" { return 55,1,true; }
 if spelling=="=="||spelling=="!="||spelling=="<"||spelling=="<="||spelling==">"||spelling==">=" { return 30,2,true; }
 if spelling.len>=2&&spelling[0]=='*'&&spelling[1]=='*' { return 75,1,true; }
 match spelling[0] {
  '=', '!', '<', '>' => { return 30,0,true; },
  '|' => { return 40,0,true; },
  '^' => { return 45,0,true; },
  '&' => { return 50,0,true; },
  '+', '-', '~', '?' => { return 60,0,true; },
  '*', '/', '%' => { return 70,0,true; },
  _ => { return 0,0,false; },
 }
}
fn read_operator(p: Parser&,source: const u8[:],tokens: const Token[:]) -> Operator {
 if at(p,tokens,t_backtick) {
  let open=advance(p,tokens);
  let name_start=current(p,tokens).start;
  let token_start=p.index;
  let sym=qualified(p,source,tokens);
  let callee=add(p,tokens,a_name,sym,0,0,name_start);
  if p.failure==Error.none {
   for index in token_start..p.index {
    let item=tokens[index];
    if item.tag==t_dot {
     let member,found=p.pool.lookup(text(source,tokens[index+1]));
     p.tree.operator_origins.push(ast::OperatorOrigin {node:callee,span:Span {item.start,item.end},member:member,member_point:tokens[index+1].start});
    }
   }
  }
  let close=expect(p,tokens,t_backtick);
  return Operator {sym,80,0,Span {open.start,close.end},true,false,true,callee};
 }
 let t=advance(p,tokens); let span=Span {t.start,t.end}; let spelling=text(source,t);
 let symbol=intern(p,tokens,spelling);
 if spelling=="$" { return Operator {symbol,0,1,span,true,true,false,0}; }
 let precedence,association,known=lexical_fixity(spelling);
 return Operator {symbol,precedence,association,span,known,false,false,0};
}
fn stop_infix_for_not(p: Parser&,source: const u8[:],tokens: const Token[:]) -> bool {
 let tag=currentTag(p,tokens);
 if tag==t_kw_and||tag==t_kw_or||tag==t_dollar { return true; }
 if tag==t_symbol||tag==t_star||tag==t_caret||tag==t_pipe {
  let spelling=text(source,current(p,tokens));
  let prec,_,known=lexical_fixity(spelling);
  if known&&prec<27 { return true; }
 }
 return false;
}
recursive fn not_operand(p: Parser&,source: const u8[:],tokens: const Token[:]) -> Id {
 let t=advance(p,tokens); let op=intern(p,tokens,"not");
 let arg=infix_work(p,source,tokens,true);
 return add(p,tokens,a_unary,op,arg,0,t.start);
}
recursive fn infix(p: Parser&,source: const u8[:],tokens: const Token[:]) -> Id { return infix_work(p,source,tokens,false); }
fn more_infix(p: Parser&,source: const u8[:],tokens: const Token[:],stop_below_not: bool) -> bool {
 return operator_tag(currentTag(p,tokens))&&!collection_bracket_at(p,source,tokens,0)&&!(stop_below_not&&stop_infix_for_not(p,source,tokens));
}
recursive fn infix_operand(p: Parser&,source: const u8[:],tokens: const Token[:]) -> Id {
 let tag=currentTag(p,tokens);
 if tag==t_kw_func||tag==t_kw_do||tag==t_kw_produce||tag==t_kw_if||tag==t_kw_case||region_ahead(p,source,tokens) { return expression(p,source,tokens); }
 if tag==t_kw_not { return not_operand(p,source,tokens); }
 return prefix(p,source,tokens);
}
recursive fn infix_work(p: Parser&,source: const u8[:],tokens: const Token[:],stop_below_not: bool) -> Id {
 let start=current(p,tokens).start; var head: Id=0;
 if at(p,tokens,t_kw_not) { head=not_operand(p,source,tokens); } else { head=prefix(p,source,tokens); }
 if p.failure!=Error.none { return 0; }
 if !more_infix(p,source,tokens,stop_below_not) { return head; }
 let first=read_operator(p,source,tokens);
 let right=infix_operand(p,source,tokens);
 if p.failure!=Error.none { return 0; }
 if !more_infix(p,source,tokens,stop_below_not) {
  if first.known { return reduce_pair(p,tokens,head,right,first); }
  return infix_chain(p,tokens,head,[first],[right],start);
 }
 var operands=ScratchIdBuffer {}; var operators=ScratchOperatorBuffer {};
 operators.push(first); operands.push(right); var unknown=!first.known;
 loop {
  let op=read_operator(p,source,tokens); unknown=unknown||!op.known; operators.push(op);
  operands.push(infix_operand(p,source,tokens));
  if p.failure!=Error.none { operators.deinit(); operands.deinit(); return 0; }
  if !more_infix(p,source,tokens,stop_below_not) { break; }
 }
 if unknown { let __cleanup_result_45_0: Id = infix_chain(p,tokens,head,operators.items,operands.items,start); operators.deinit(); operands.deinit(); return __cleanup_result_45_0; }
 var values=ScratchIdBuffer {};  values.append([head]); var stack=ScratchOperatorBuffer {};
 for op,index in operators.items {
  while stack.len!=0 {
   let top=stack.items[stack.len-1]; if top.precedence<op.precedence { break; }
   if top.precedence==op.precedence { if top.association!=op.association||op.association==2 { let __cleanup_result_46_0: Id = infix_chain(p,tokens,head,operators.items,operands.items,start); stack.deinit(); values.deinit(); operators.deinit(); operands.deinit(); return __cleanup_result_46_0; } if op.association==1 { break; } }
   stack.resize(stack.len-1); reduce(p,tokens,values,top); if p.failure!=Error.none { let __cleanup_result_47_0: Id = 0; stack.deinit(); values.deinit(); operators.deinit(); operands.deinit(); return __cleanup_result_47_0; }
  }
  stack.push(op); values.push(operands.items[index]);
 }
 while stack.len!=0 { let op=stack.items[stack.len-1]; stack.resize(stack.len-1); reduce(p,tokens,values,op); if p.failure!=Error.none { let __cleanup_result_48_0: Id = 0; stack.deinit(); values.deinit(); operators.deinit(); operands.deinit(); return __cleanup_result_48_0; } }
 let __cleanup_result_49_0: Id = values.items[0]; stack.deinit(); values.deinit(); operators.deinit(); operands.deinit(); return __cleanup_result_49_0;
 stack.deinit(); values.deinit(); operators.deinit(); operands.deinit(); }
fn infix_chain(p: Parser&,tokens: const Token[:],head: Id,operators: const Operator[:],operands: const Id[:],start: u32) -> Id {
 var tails=ScratchIdBuffer {};
 for op,index in operators {
  var flags=(op.association<<2)|(op.precedence<<4); if op.known { flags|=2; }
  let rhs=operands[index]; let tail=add(p,tokens,a_operator_tail,op.symbol,rhs,flags,op.span.start); if p.failure!=Error.none { let __cleanup_result_50_0: Id = 0; tails.deinit(); return __cleanup_result_50_0; }
  p.tree.spans.items[tail].end=p.tree.span(rhs).end; p.tree.operator_origins.push(ast::OperatorOrigin {node:tail,span:op.span}); tails.push(tail);
 }
 let range=list(p,tokens,tails.items); let __cleanup_result_51_0: Id = add(p,tokens,a_infix_chain,head,range.start,range.len,start); tails.deinit(); return __cleanup_result_51_0;
 tails.deinit(); }
fn reduce(p: Parser&,tokens: const Token[:],values: ScratchIdBuffer&,op: Operator) {
 if p.failure!=Error.none { return; }
 let rhs=values.items[values.len-1]; let lhs=values.items[values.len-2]; values.resize(values.len-2);
 let id=reduce_pair(p,tokens,lhs,rhs,op);
 if p.failure==Error.none { values.push(id); }
}
fn reduce_pair(p: Parser&,tokens: const Token[:],lhs: Id,rhs: Id,op: Operator) -> Id {
 var id: Id=0;
 if op.application { let argument=add(p,tokens,a_group,rhs,0,0,p.tree.span(rhs).start); if p.failure!=Error.none { return 0; } p.tree.spans.items[argument].end=p.tree.span(rhs).end; id=add(p,tokens,a_apply,lhs,argument,0,p.tree.span(lhs).start); }
 else if op.named { let partial=add(p,tokens,a_apply,op.callee,lhs,0,p.tree.span(lhs).start); if p.failure!=Error.none { return 0; } p.tree.spans.items[partial].end=op.span.end; id=add(p,tokens,a_apply,partial,rhs,0,p.tree.span(lhs).start); }
 else { id=add(p,tokens,a_binary,op.symbol,lhs,rhs,p.tree.span(lhs).start); }
 if p.failure!=Error.none { return 0; } p.tree.spans.items[id].end=p.tree.span(rhs).end;
 if !op.application&&!op.named { p.tree.operator_origins.push(ast::OperatorOrigin {node:id,span:op.span}); } return id;
}
recursive fn prefix(p: Parser&,source: const u8[:],tokens: const Token[:]) -> Id {
 if p.failure!=Error.none { return 0; } let t=current(p,tokens);
 if t.tag==t_caret||(t.tag==t_symbol&&text(source,t)=="&") {
  advance(p,tokens); let operand=postfix(p,source,tokens); if p.failure!=Error.none { return 0; } let node=p.tree.node(operand);
  if node.tag==a_index_access { var intrinsic: const u8[:]="@storage.at"; if t.tag==t_caret { intrinsic="@storage.link"; } return collection_intrinsic(p,tokens,intrinsic,[node.a,node.b],t.start); }
  if t.tag==t_caret { return fail(p,tokens,c_expected_expression); }
  var head=operand; while p.tree.node(head).tag==a_apply { head=p.tree.node(head).a; }
  if p.tree.node(head).tag==a_intrinsic {
   let name=p.pool.get(p.tree.node(head).a);
   if name=="@storage.view"||name=="@storage.full_view"||name=="@storage.suffix_view" { return operand; }
  }
  if node.tag!=a_name&&node.tag!=a_field_access { return fail(p,tokens,c_expected_expression); }
  return collection_intrinsic(p,tokens,"@storage.ref",[operand],t.start);
 }
 if (t.tag==t_symbol||t.tag==t_star||t.tag==t_caret)&&!collection_bracket_at(p,source,tokens,0) { advance(p,tokens); let op=intern(p,tokens,text(source,t)); let arg=application(p,source,tokens,true); return add(p,tokens,a_unary,op,arg,0,t.start); }
 return application(p,source,tokens,true);
}
recursive fn application(p: Parser&,source: const u8[:],tokens: const Token[:],allow_witness: bool) -> Id {
 let start=current(p,tokens).start; var value: Id=0;
 if at(p,tokens,t_identifier)&&text(source,current(p,tokens))=="own"&&(atom_tag(peek(p,tokens,1))||collection_bracket_at(p,source,tokens,1)) {
  // `(own x)` on its own, as an argument in parentheses.
  advance(p,tokens); let given=postfix(p,source,tokens); if p.failure!=Error.none { return 0; }
  value=add(p,tokens,a_group,given,1,0,start); p.tree.spans.items[value].end=p.tree.span(given).end;
 } else { value=postfix(p,source,tokens); }
 return application_tail(p,source,tokens,allow_witness,start,value);
}
recursive fn application_tail(p: Parser&,source: const u8[:],tokens: const Token[:],allow_witness: bool,start: u32,head: Id) -> Id {
 var value=head;
 while p.failure==Error.none {
  if at(p,tokens,t_dot) {
   let dot=advance(p,tokens);
   if operator_name_ahead(p,tokens) {
    let point=current(p,tokens).start; let member=operator_name(p,source,tokens);
    value=add(p,tokens,a_field_access,value,member,0,start); if p.failure!=Error.none { break; }
    p.tree.operator_origins.push(ast::OperatorOrigin {node:value,span:Span {dot.start,dot.end},member:member,member_point:point});
   } else if eat(p,tokens,t_l_paren) {
    let field_var=lower_identifier(p,source,tokens); expect(p,tokens,t_r_paren);
    value=add(p,tokens,a_comptime_project,value,field_var,0,start); if p.failure!=Error.none { break; }
   } else {
    let point=current(p,tokens).start; let member=member_identifier(p,source,tokens);
    value=add(p,tokens,a_field_access,value,member,0,start); if p.failure!=Error.none { break; }
    p.tree.operator_origins.push(ast::OperatorOrigin {node:value,span:Span {dot.start,dot.end},member:member,member_point:point});
   }
   while p.failure==Error.none {
    if at(p,tokens,t_dot)&&current(p,tokens).start==p.tree.span(value).end {
     let d2=advance(p,tokens);
     if operator_name_ahead(p,tokens) {
      let pt2=current(p,tokens).start; let m2=operator_name(p,source,tokens);
      value=add(p,tokens,a_field_access,value,m2,0,start); if p.failure!=Error.none { break; }
      p.tree.operator_origins.push(ast::OperatorOrigin {node:value,span:Span {d2.start,d2.end},member:m2,member_point:pt2});
     } else if eat(p,tokens,t_l_paren) {
      let fv2=lower_identifier(p,source,tokens); expect(p,tokens,t_r_paren);
      value=add(p,tokens,a_comptime_project,value,fv2,0,start); if p.failure!=Error.none { break; }
     } else {
      let pt2=current(p,tokens).start; let m2=member_identifier(p,source,tokens);
      value=add(p,tokens,a_field_access,value,m2,0,start); if p.failure!=Error.none { break; }
      p.tree.operator_origins.push(ast::OperatorOrigin {node:value,span:Span {d2.start,d2.end},member:m2,member_point:pt2});
     }
    } else if at(p,tokens,t_l_bracket)&&current(p,tokens).start==p.tree.span(value).end {
     value=subscript(p,source,tokens,value,start);
    } else { break; }
   }
   continue;
  }
  if at(p,tokens,t_symbol) {
   let amp=current(p,tokens);
   let next=peek(p,tokens,1);
   if text(source,amp)=="&" && amp.start>p.tree.span(value).end &&
      (next==t_identifier||next==t_type_identifier) && amp.end==tokens[p.index+1].start {
    let argument=prefix(p,source,tokens);
    value=add(p,tokens,a_apply,value,argument,0,start);
    continue;
   }
  }
  if (!atom_tag(currentTag(p,tokens))&&!collection_bracket_at(p,source,tokens,0))||(!allow_witness&&at(p,tokens,t_colon)) { break; }
  if at(p,tokens,t_colon) {
   let colon=current(p,tokens);
   if p.index+1>=tokens.len || colon.end!=tokens[p.index+1].start || !atom_tag(peek(p,tokens,1)) { break; }
  }
  // `f (own x)` or `f own x`: the argument is given away. A group node
  // with b = 1 carries it; every other group has b = 0.
  if at(p,tokens,t_identifier)&&text(source,current(p,tokens))=="own"&&(atom_tag(peek(p,tokens,1))||collection_bracket_at(p,source,tokens,1)) {
   let point=current(p,tokens).start; advance(p,tokens); let given=postfix(p,source,tokens); if p.failure!=Error.none { break; }
   let marked=add(p,tokens,a_group,given,1,0,point); p.tree.spans.items[marked].end=p.tree.span(given).end;
   value=add(p,tokens,a_apply,value,marked,0,start); continue;
  }
  let argument=postfix(p,source,tokens); value=add(p,tokens,a_apply,value,argument,0,start);
 }
 return value;
}
recursive fn subscript(p: Parser&,source: const u8[:],tokens: const Token[:],receiver: Id,start: u32) -> Id {
 advance(p,tokens);
 if eat(p,tokens,t_dot_dot) {
  if eat(p,tokens,t_r_bracket) { return collection_intrinsic(p,tokens,"@storage.full_view",[receiver],start); }
  let zero=add(p,tokens,a_integer,0,0,0,start);
  let limit=expression(p,source,tokens);
  expect(p,tokens,t_r_bracket);
  return collection_intrinsic(p,tokens,"@storage.view",[receiver,zero,limit],start);
 }
 let index=expression(p,source,tokens);
 if eat(p,tokens,t_dot_dot) {
  if eat(p,tokens,t_r_bracket) { return collection_intrinsic(p,tokens,"@storage.suffix_view",[receiver,index],start); }
  let limit=expression(p,source,tokens);
  expect(p,tokens,t_r_bracket);
  return collection_intrinsic(p,tokens,"@storage.view",[receiver,index,limit],start);
 }
 expect(p,tokens,t_r_bracket);
 return add(p,tokens,a_index_access,receiver,index,0,start);
}
recursive fn postfix(p: Parser&,source: const u8[:],tokens: const Token[:]) -> Id {
 let start=current(p,tokens).start; var value=atom(p,source,tokens);
 while p.failure==Error.none {
  if at(p,tokens,t_dot)&&current(p,tokens).start==p.tree.span(value).end {
   let dot=advance(p,tokens);
   if operator_name_ahead(p,tokens) {
    let point=current(p,tokens).start; let member=operator_name(p,source,tokens); value=add(p,tokens,a_field_access,value,member,0,start); if p.failure!=Error.none { return 0; } p.tree.operator_origins.push(ast::OperatorOrigin {node:value,span:Span {dot.start,dot.end},member:member,member_point:point});
   } else if eat(p,tokens,t_l_paren) {
    let field_var=lower_identifier(p,source,tokens); expect(p,tokens,t_r_paren);
    value=add(p,tokens,a_comptime_project,value,field_var,0,start); if p.failure!=Error.none { return 0; }
   } else {
    let point=current(p,tokens).start; let member=member_identifier(p,source,tokens); value=add(p,tokens,a_field_access,value,member,0,start); if p.failure!=Error.none { return 0; } p.tree.operator_origins.push(ast::OperatorOrigin {node:value,span:Span {dot.start,dot.end},member:member,member_point:point});
   }
  }
  else if at(p,tokens,t_l_paren)&&current(p,tokens).start==p.tree.span(value).end { let argument=atom(p,source,tokens); value=add(p,tokens,a_apply,value,argument,0,start); }
  else if at(p,tokens,t_l_bracket)&&current(p,tokens).start==p.tree.span(value).end {
   value=subscript(p,source,tokens,value,start);
  } else { break; }
 }
 return value;
}
recursive fn atom(p: Parser&,source: const u8[:],tokens: const Token[:]) -> Id {
 if !enter(p,tokens) { return 0; }  let t=current(p,tokens); let start=t.start;
 if t.tag==t_kw_true||t.tag==t_kw_false { advance(p,tokens); var value: u32=0; if t.tag==t_kw_true { value=1; } let __cleanup_result_39_0: Id = add(p,tokens,a_boolean,value,0,0,start); { p.depth--; } return __cleanup_result_39_0; }
 if t.tag==t_integer { advance(p,tokens); let __cleanup_result_40_0: Id = integer_literal(p,source,tokens,t,a_integer); { p.depth--; } return __cleanup_result_40_0; }
 if t.tag==t_char_literal { advance(p,tokens); let res: Id = char_literal_node(p,source,tokens,t,a_integer); p.depth--; return res; }
 if t.tag==t_float {
  advance(p,tokens);
  let token_text=text(source,t);
  let _,suffix=squid_parse_lexer::number_suffix(token_text);
  var bits,err=squid_parse_lexer::float_bits(token_text);
  var result:Id=0;
  if err==Error.invalid_float {
   result=numeric_failure(p,tokens,t,ast::numericcode_float_literal);
  } else {
   if err==Error.float_range {bits=0x7f800000;}
   var wide,wide_error=squid_parse_lexer::decimal_bits(token_text,true);
   if wide_error==Error.float_range {wide=0x7ff0000000000000;}
   var a_word=bits;
   var b_word=wide as! u32;
   var c_word=(wide>>32) as u32;
   if suffix==6 { b_word=1; c_word=0x7ff80001; }
   else if suffix==7 { a_word=0x7fc00001; }
   result=add(p,tokens,a_float,a_word,b_word,c_word,start);
  }
  p.depth--; return result;
 }
 if t.tag==t_string { let __cleanup_result_45_0: Id = add(p,tokens,a_string,string_symbol(p,source,tokens),0,0,start); { p.depth--; } return __cleanup_result_45_0; }
 if t.tag==t_byte_string { let res: Id = add(p,tokens,a_string,byte_string_symbol(p,source,tokens),1,0,start); p.depth--; return res; }
 if t.tag==t_template_string { let res: Id = template_expression(p,source,tokens); p.depth--; return res; }
 if t.tag==t_intrinsic {
  advance(p,tokens);
  if text(source,t)=="@todo" {
   let panic_=add(p,tokens,a_intrinsic,intern(p,tokens,"@panic"),0,0,start);
   let message=add(p,tokens,a_string,intern(p,tokens,"Reached @todo"),0,0,start);
   let result=add(p,tokens,a_apply,panic_,message,0,start);
   p.depth--;
   return result;
  }
  let staging,has_staging=squid_check_typed_staging::lookup(text(source,t)); if has_staging { p.tree.has_typed_staging=true; }
  let __cleanup_result_46_0: Id = add(p,tokens,a_intrinsic,intern(p,tokens,text(source,t)),0,0,start); { p.depth--; } return __cleanup_result_46_0;
 }
 if t.tag==t_kw_spark {
  advance(p,tokens);
  let result=spark_expression(p,source,tokens,start,0,0,0);
  p.depth--; return result;
 }
 if t.tag==t_kw_par_spark {
  advance(p,tokens);
  let result=spark_expression(p,source,tokens,start,1,0,0);
  p.depth--; return result;
 }
 if t.tag==t_kw_par_reduce {
  advance(p,tokens);
  let init_expr=postfix(p,source,tokens);
  if p.failure!=Error.none { p.depth--; return 0; }
  let combine_expr=postfix(p,source,tokens);
  if p.failure!=Error.none { p.depth--; return 0; }
  let result=spark_expression(p,source,tokens,start,2,init_expr,combine_expr);
  p.depth--; return result;
 }
 if t.tag==t_identifier&&peek(p,tokens,1)!=t_dot {
  let spelling=text(source,t);
  if spelling=="_" { advance(p,tokens); let __cleanup_result_hole_0: Id = add(p,tokens,a_intrinsic,intern(p,tokens,"@hole"),0,0,start); { p.depth--; } return __cleanup_result_hole_0; }
 }
 if t.tag==t_identifier||t.tag==t_type_identifier {
  let token_start=p.index; let name=qualified(p,source,tokens);
  if p.failure==Error.none&&t.tag==t_identifier&&p.index==token_start+3&&
     text(source,tokens[token_start+2])=="stream"&&at(p,tokens,t_l_bracket) {
   let pipe=collection_separator(p,tokens,t_pipe,p.index+1);
   if pipe>=0&&collection_separator(p,tokens,t_left_arrow,pipe+1)>=0 {
    let result=stream_comprehension(p,source,tokens,text(source,t),name,start);
    p.depth--; return result;
   }
  }
  let id=add(p,tokens,a_name,name,0,0,start); if p.failure!=Error.none { let __cleanup_result_47_0: Id = 0; { p.depth--; } return __cleanup_result_47_0; }
  for index in token_start..p.index { let item=tokens[index]; if item.tag==t_dot { let member,found=p.pool.lookup(text(source,tokens[index+1])); p.tree.operator_origins.push(ast::OperatorOrigin {node:id,span:Span {item.start,item.end},member:member,member_point:tokens[index+1].start}); } } let __cleanup_result_48_0: Id = id; { p.depth--; } return __cleanup_result_48_0;
 }
 if t.tag==t_selector { advance(p,tokens); let __cleanup_result_49_0: Id = add(p,tokens,a_selector,member_qualified(p,source,tokens),0,0,start); { p.depth--; } return __cleanup_result_49_0; }
 if t.tag==t_colon { advance(p,tokens); let value=atom(p,source,tokens); let __cleanup_result_50_0: Id = add(p,tokens,a_type_witness,value,0,0,start); { p.depth--; } return __cleanup_result_50_0; }
 if t.tag==t_hash {
  if text(source,t)=="#" && peek(p,tokens,1)==t_kw_for {
   let value=comptime_for(p,source,tokens,true);
   p.depth--;
   return value;
  }
  advance(p,tokens);
  if text(source,t)=="#"&&word(p,source,tokens,"run")&&peek(p,tokens,1)!=t_dot { advance(p,tokens); p.tree.has_typed_staging=true; let value=expression(p,source,tokens); let __cleanup_result_51_0: Id = collection_intrinsic(p,tokens,"@code.evaluate",[value],start); { p.depth--; } return __cleanup_result_51_0; }
  if text(source,t)=="#"&&at(p,tokens,t_kw_do) { p.tree.has_typed_staging=true; let value=do_block(p,source,tokens); let __cleanup_result_52_0: Id = collection_intrinsic(p,tokens,"@code.evaluate",[value],start); { p.depth--; } return __cleanup_result_52_0; }
  if at(p,tokens,t_l_bracket) { let __cleanup_result_53_0: Id = collection(p,source,tokens,start); { p.depth--; } return __cleanup_result_53_0; } if at(p,tokens,t_l_brace) { let __cleanup_result_54_0: Id = record(p,source,tokens,0,start); { p.depth--; } return __cleanup_result_54_0; }
  let name=qualified(p,source,tokens); if at(p,tokens,t_l_brace) { let __cleanup_result_55_0: Id = record(p,source,tokens,name,start); { p.depth--; } return __cleanup_result_55_0; } let __cleanup_result_56_0: Id = add(p,tokens,a_constructor_ref,name,0,0,start); { p.depth--; } return __cleanup_result_56_0;
 }
 if packed_bracket_at(p,source,tokens,0) {
  advance(p,tokens);
  let __cleanup_result_packed_expr_0: Id = collection(p,source,tokens,start,2);
  { p.depth--; } return __cleanup_result_packed_expr_0;
 }
 if seq_bracket_at(p,source,tokens,0) {
  advance(p,tokens);
  let __cleanup_result_seq_expr_0: Id = collection(p,source,tokens,start,3);
  { p.depth--; } return __cleanup_result_seq_expr_0;
 }
 if t.tag==t_l_brace { let __cleanup_result_57_0: Id = record(p,source,tokens,0,start); { p.depth--; } return __cleanup_result_57_0; }
 if t.tag==t_l_bracket {
  let pipe=collection_separator(p,tokens,t_pipe,p.index+1);
  if pipe>=0&&collection_separator(p,tokens,t_left_arrow,pipe+1)>=0 {
   let result=bare_stream_comprehension(p,source,tokens,start);
   p.depth--; return result;
  }
  advance(p,tokens); var values=ScratchIdBuffer {};
  while p.failure==Error.none&&!at(p,tokens,t_r_bracket) { values.push(expression(p,source,tokens)); if !eat(p,tokens,t_comma) { break; } }
  expect(p,tokens,t_r_bracket);
  let range=list(p,tokens,values.items);
  let id=add(p,tokens,a_array,range.start,range.len,1,start);
  values.deinit(); { p.depth--; } return id;
 }
 if t.tag==t_l_paren {
  if operator_name_ahead(p,tokens) {
   let op_sym=operator_name(p,source,tokens);
   let op_id: Id = add(p,tokens,a_name,op_sym,0,0,start);
   p.depth--; return op_id;
  }
  advance(p,tokens);
  if right_section_ahead(p,source,tokens) {
   let op=read_operator(p,source,tokens);
   let rhs=expression(p,source,tokens);
   let close=expect(p,tokens,t_r_paren);
   if p.failure!=Error.none { p.depth--; return 0; }
   let sec=make_section_lambda(p,tokens,op,rhs,true,start,close.end);
   p.depth--; return sec;
  }
  let left_op_idx=find_left_section_op(p,tokens);
  if left_op_idx>=0 {
   let saved_end=p.expression_end;
   p.expression_end=left_op_idx;
   let lhs=expression(p,source,tokens);
   p.expression_end=saved_end;
   if p.failure!=Error.none { p.depth--; return 0; }
   if p.index!=left_op_idx { let err_id=fail(p,tokens,c_expected_token); p.depth--; return err_id; }
   let op=read_operator(p,source,tokens);
   let close=expect(p,tokens,t_r_paren);
   if p.failure!=Error.none { p.depth--; return 0; }
   let sec=make_section_lambda(p,tokens,op,lhs,false,start,close.end);
   p.depth--; return sec;
  }
  var values=ScratchIdBuffer {};  var tuple=false;
  while p.failure==Error.none&&!at(p,tokens,t_r_paren) {
   let item=expression(p,source,tokens);
   if !tuple&&values.len==0&&eat(p,tokens,t_dot_dot) {
    let end_expr=expression(p,source,tokens);
    expect(p,tokens,t_r_paren);
    let rfn=add(p,tokens,a_name,intern(p,tokens,"Range.new"),0,0,start);
    let r1=add(p,tokens,a_apply,rfn,item,0,start);
    let r2=add(p,tokens,a_apply,r1,end_expr,0,start);
    let __cleanup_result_rng_0: Id = add(p,tokens,a_group,r2,0,0,start);
    { p.depth--; } values.deinit(); return __cleanup_result_rng_0;
   }
   values.push(item);
   if !eat(p,tokens,t_comma) { break; }
   tuple=true;
  }
  expect(p,tokens,t_r_paren); if values.len==0 { let __cleanup_result_59_0: Id = add(p,tokens,a_unit,0,0,0,start); { p.depth--; } let __cleanup_result_53_0: Id = __cleanup_result_59_0; values.deinit(); return __cleanup_result_53_0; } if !tuple&&values.len==1 { let __cleanup_result_60_0: Id = add(p,tokens,a_group,values.items[0],0,0,start); { p.depth--; } let __cleanup_result_54_0: Id = __cleanup_result_60_0; values.deinit(); return __cleanup_result_54_0; } let __cleanup_result_61_0: Id = list_node(p,tokens,a_product,values.items,start); { p.depth--; } let __cleanup_result_55_0: Id = __cleanup_result_61_0; values.deinit(); return __cleanup_result_55_0;
  values.deinit(); }
 if t.tag==t_private_from||t.tag==t_private_where { let __cleanup_result_62_0: Id = fail(p,tokens,c_private_marker); { p.depth--; } return __cleanup_result_62_0; } let __cleanup_result_63_0: Id = fail(p,tokens,c_expected_expression); { p.depth--; } return __cleanup_result_63_0;
 { p.depth--; } }
fn right_section_ahead(p: Parser&,source: const u8[:],tokens: const Token[:]) -> bool {
 let t=current(p,tokens);
 if !operator_tag(t.tag) || collection_bracket_at(p,source,tokens,0) { return false; }
 if t.tag==t_backtick { return true; }
 let s=text(source,t);
 if s=="-" || s=="~" { return false; }
 if s=="&" && p.index+1<tokens.len && t.end==tokens[p.index+1].start { return false; }
 if t.tag==t_caret && p.index+1<tokens.len && t.end==tokens[p.index+1].start &&
    (peek(p,tokens,1)==t_identifier || peek(p,tokens,1)==t_type_identifier) { return false; }
 return true;
}
fn find_left_section_op(p: Parser&,tokens: const Token[:]) -> i64 {
 var depth: i64=0;
 let limit=if p.expression_end<tokens.len { p.expression_end } else { tokens.len };
 var idx=p.index;
 var close_idx: i64=-1;
 while idx<limit {
  let tag=tokens[idx].tag;
  if tag==t_l_paren||tag==t_l_bracket||tag==t_l_brace { depth++; }
  else if tag==t_r_paren||tag==t_r_bracket||tag==t_r_brace {
   if depth==0 {
    if tag==t_r_paren { close_idx=idx; }
    break;
   }
   depth--;
  } else if depth==0 {
   if tag==t_comma||tag==t_dot_dot||tag==t_newline||tag==t_dedent||tag==t_eof { return -1; }
  }
  idx++;
 }
 if close_idx<=p.index+1 { return -1; }
 let last=close_idx-1;
 let last_tag=tokens[last].tag;
 if last_tag==t_backtick {
  var bt=last-1;
  while bt>p.index {
   let btag=tokens[bt].tag;
   if btag==t_backtick { return bt; }
   if btag!=t_identifier&&btag!=t_type_identifier&&btag!=t_dot { return -1; }
   bt--;
  }
  return -1;
 }
 if operator_tag(last_tag) { return last; }
 return -1;
}
fn section_operand_calls(p: const Parser&,operand: Id) -> bool {
 let node=p.tree.node(operand);
 if node.tag==a_name { for c in p.pool.get(node.a) { if c=='.' { return true; } } return false; }
 return node.tag!=a_integer&&node.tag!=a_float&&node.tag!=a_string&&node.tag!=a_boolean;
}
fn make_section_lambda(p: Parser&,tokens: const Token[:],op: Operator,operand: Id,is_right: bool,start: u32,end_pos: u32) -> Id {
 let param_sym=collection_name(p,tokens,start);
 let param_node=add(p,tokens,a_parameter,param_sym,0,extra(p,tokens,[0 as u32,0,0,0]),start);
 let param_ref=add(p,tokens,a_name,param_sym,0,0,start);
 var given=operand;
 if section_operand_calls(p,operand) { given=add(p,tokens,a_group,operand,ast::plain_group,0,start); }
 let lhs=if is_right { param_ref } else { given };
 let rhs=if is_right { given } else { param_ref };
 var body: Id=0;
 if op.known { body=reduce_pair(p,tokens,lhs,rhs,op); }
 else { body=infix_chain(p,tokens,lhs,[op],[rhs],start); }
 if p.failure!=Error.none { return 0; }
 // A section has no place for `use`, so it marks its own call.
 body=add(p,tokens,a_group,body,ast::use_group,0,start);
 let lam=add(p,tokens,a_lambda,param_node,body,0,start);
 p.tree.spans.items[lam].end=end_pos;
 return lam;
}
fn collection_separator(p: Parser&,tokens: const Token[:],separator: Tag,start: i64=-1) -> i64 {
 var nesting=0;
 let limit=if p.expression_end<tokens.len { p.expression_end } else { tokens.len };
 let from=if start<0 { p.index } else { start };
 for index in from..limit {
  let tag=tokens[index].tag;
  if tag==t_l_paren||tag==t_l_bracket||tag==t_l_brace||tag==t_indent { nesting++; }
  else if tag==t_r_paren||tag==t_r_bracket||tag==t_r_brace||tag==t_dedent { if nesting==0 { break; } nesting--; }
  else if nesting==0 {
   if tag==separator { return index; }
   if tag==t_comma||tag==t_eof { break; }
  }
 }
 return -1;
}
recursive fn collection_element(p: Parser&,source: const u8[:],tokens: const Token[:]) -> Id {
 let previous=p.expression_end;
 let separator=collection_separator(p,tokens,t_pipe);
 if separator>=0 { p.expression_end=separator; }
 let value=expression(p,source,tokens); p.expression_end=previous; return value;
}
fn collection_literal(p: Parser&,tokens: const Token[:],values: const Id[:],start: u32,collection_kind: u32=0) -> Id { let range=list(p,tokens,values); return add(p,tokens,a_array,range.start,range.len,collection_kind,start); }
fn collection_intrinsic(p: Parser&,tokens: const Token[:],name: const u8[:],args: const Id[:],start: u32) -> Id { var result=add(p,tokens,a_intrinsic,intern(p,tokens,name),0,0,start); for arg in args { result=add(p,tokens,a_apply,result,arg,0,start); } return result; }
fn collection_name(p: Parser&,tokens: const Token[:],start: u32) -> Symbol { let spelling=str("$collection.",p.collection_names); p.collection_names++; return intern(p,tokens,spelling); }
// The `use` with this name comes from the parser, so it marks no calls.
fn install_name(p: Parser&,tokens: const Token[:],start: u32) -> Symbol { let spelling=str("$install.",p.collection_names); p.collection_names++; return intern(p,tokens,spelling); }
fn collection_binding(p: Parser&,tokens: const Token[:],name: Symbol,value: Id,start: u32) -> Id { let pat=add(p,tokens,a_pattern_name,name,0,0,start); return add(p,tokens,a_let_stmt,pat,value,extra(p,tokens,[0 as u32,0,0,0,0]),start); }
recursive fn loop_pattern_can_fail(tree: const ast::Tree&, pat: Id) -> bool {
 if pat==0 { return false; }
 let node=tree.node(pat);
 if node.tag==a_pattern_name { return false; }
 if node.tag==a_pattern_field { return loop_pattern_can_fail(tree,node.b); }
 if node.tag==a_pattern_product||node.tag==a_pattern_record {
  for child in tree.children(pat) {
   if loop_pattern_can_fail(tree,child) { return true; }
  }
  return false;
 }
 return true;
}
fn loop_pattern_guard(p: Parser&, tokens: const Token[:], pat: Id, item: Id, start: u32) -> Id {
 let skip=add(p,tokens,a_continue_stmt,0,0,0,start);
 let fallback=list_node(p,tokens,a_block,[skip],start);
 return add(p,tokens,a_let_stmt,pat,item,extra(p,tokens,[0 as u32,0,0,fallback,0]),start);
}
// A for over a push source passes a consumer and its initial state directly.
// The parser prepares this alternative alongside the cursor expansion. Only
// the selected alternative is checked. Share the user's body and pattern so
// names, diagnostics and the source expression retain their original spans.
fn push_value(p: Parser&,tokens: const Token[:],names: const Symbol[:],start: u32,pattern_: bool=false) -> Id {
 if names.len==0 {return add(p,tokens,a_unit,0,0,0,start);}
 let tag=if pattern_ {a_pattern_name} else {a_name};
 if names.len==1 {return add(p,tokens,tag,names[0],0,0,start);}
 var items=ScratchIdBuffer {};
 for name in names {items.push(add(p,tokens,tag,name,0,0,start));}
 let result=list_node(p,tokens,if pattern_ {a_pattern_product} else {a_product},items.items,start);
 items.deinit();
 return result;
}

fn push_let(p: Parser&,tokens: const Token[:],pat: Id,rhs: Id,start: u32) -> Id {
 return add(p,tokens,a_let_stmt,pat,rhs,extra(p,tokens,[0 as u32,0,0,0,0]),start);
}

// A jump that crosses the callback boundary stops the current source.
// The continuation is dispatched only after the producer returns.
fn push_state(p: Parser&,tokens: const Token[:],names: const Symbol[:],actions: const Id[:],selected: Id,start: u32) -> Id {
 let value=push_value(p,tokens,names,start);
 if actions.len==0 {return value;}
 var fields=ScratchIdBuffer {};
 fields.push(value);
 for action in actions {
  let slot=p.tree.node(action);
  let active=same_destination(p.tree,names,action,selected);
  if (slot.tag==a_function_return_stmt || slot.tag==a_return_stmt) && returned_carry(p.tree,names,action)==0 {
   let name=if active {intern(p,tokens,"Just")} else {intern(p,tokens,"Nothing")};
   let ctor=add(p,tokens,a_constructor_ref,name,0,0,start);
   if active {fields.push(add(p,tokens,a_apply,ctor,p.tree.node(selected).a,0,start));}
   else {fields.push(ctor);}
  } else {
   fields.push(add(p,tokens,a_boolean,if active {1 as u32} else {0 as u32},0,0,start));
  }
 }
 let state=list_node(p,tokens,a_product,fields.items,start);
 fields.deinit();
 return state;
}
fn push_exit(p: Parser&,tokens: const Token[:],names: const Symbol[:],actions: const Id[:],selected: Id,stop: bool,start: u32) -> Id {
 let op=if stop {intern(p,tokens,"stop_with$prelude")} else {intern(p,tokens,"continue_with$prelude")};
 let head=add(p,tokens,a_name,op,0,0,start);
 let state=push_state(p,tokens,names,actions,selected,start);
 let result=add(p,tokens,a_apply,head,state,0,start);
 return add(p,tokens,a_function_return_stmt,result,0,0,start);
}

// A returned loop carry is already in the state. Store only a flag in
// that case, since a second reference could duplicate an owned payload.
fn returned_carry(tree: const Tree&,names: const Symbol[:],exit: Id) -> Symbol {
 let n=tree.node(exit);
 if n.tag!=a_return_stmt && n.tag!=a_function_return_stmt {return 0;}
 let value=tree.node(n.a);
 if value.tag==a_name {
  for name in names {if name==value.a {return name;}}
 }
 return 0;
}

// A producer can encounter many exits with one destination. Propagate
// one slot per destination, independent of the number of paths to it.
fn same_destination(tree: const Tree&,names: const Symbol[:],left: Id,right: Id) -> bool {
 if right==0 {return false;}
 let a=tree.node(left);
 let b=tree.node(right);
 if a.tag!=b.tag || a.c!=b.c {return false;}
 if a.tag==a_return_stmt || a.tag==a_function_return_stmt {
  return returned_carry(tree,names,left)==returned_carry(tree,names,right);
 }
 return a.a==b.a;
}
fn push_destination(tree: const Tree&,names: const Symbol[:],actions: ScratchIdBuffer&,exit: Id) {
 for action in actions.items {if same_destination(tree,names,action,exit) {return;}}
 actions.push(exit);
}

// Search only statement scopes. An expression or nested function owns its
// own returns. For a nested for, also account for the jumps its push path
// reissues after consuming its source.
recursive fn push_jumps(tree: const Tree&,pool: const squid_parse_symbols::Pool&,body: Id,labels: ScratchIdBuffer&,jumps: ScratchIdBuffer&) {
 if body==0 {return;}
 for child in tree.children(body) {
  let n=tree.node(child);
  match n.tag {
   a_break_stmt,a_continue_stmt=>{
    var depth=labels.len-1;
    if n.a!=0 {while depth>=0 && labels.items[depth]!=n.a {depth--;}}
    if depth==0 {jumps.append([child,0 as u32]);}
    if depth<0 {jumps.append([child,child]);}
   },
   a_function_return_stmt,a_return_stmt=>{
    // A trap has no payload to return through the consumer. Leave it
    // inside the callback rather than manufacturing a second owner.
    let result=tree.node(n.a);
    if result.tag==a_apply && tree.node(result.a).tag==a_intrinsic && pool.get(tree.node(result.a).a)=="@panic" {continue;}
    if n.b==0 {jumps.append([child,child]);}
   },
   a_case_expr=>{
    for arm in tree.list(List {n.b,n.c}) {
     let value=tree.extra.items[tree.node(arm).c+1];
     if tree.node(value).tag==a_block {push_jumps(tree,pool,value,labels,jumps);}
    }
   },
   a_if_stmt,a_comptime_if=>{
    push_jumps(tree,pool,n.b,labels,jumps);
    push_jumps(tree,pool,n.c,labels,jumps);
   },
   a_if_let_stmt=>{
    push_jumps(tree,pool,tree.extra.items[n.c],labels,jumps);
    push_jumps(tree,pool,tree.extra.items[n.c+1],labels,jumps);
   },
   a_let_stmt=>{push_jumps(tree,pool,tree.binding(child).fallback,labels,jumps);},
   a_for_stmt=>{
    labels.push(tree.extra.items[n.c+ast::for_label]);
    push_jumps(tree,pool,tree.extra.items[n.c+1],labels,jumps);
    labels.resize(labels.len-1);
    if tree.extra.items[n.c]==0 && !ast::for_is_in_place(tree,child) {
     push_jumps(tree,pool,tree.extra.items[n.c+ast::for_push_after],labels,jumps);
    }
   },
   a_while_stmt,a_forever_stmt,a_range_stmt,a_while_let_stmt=>{
    var loop_body=n.c; var label: Symbol=0;
    if n.tag==a_while_stmt {loop_body=n.b;label=n.c;}
    if n.tag==a_forever_stmt {loop_body=n.a;label=n.b;}
    if n.tag==a_while_let_stmt {loop_body=tree.extra.items[n.c];label=tree.extra.items[n.c+1];}
    labels.push(label);
    push_jumps(tree,pool,loop_body,labels,jumps);
    labels.resize(labels.len-1);
   },
   _=>{},
  }
 }
}

fn push_loop(p: Parser&,tokens: const Token[:],pat: Id,value: Id,body: Id,label: Symbol,expansion: Id,flags: u32,start: u32) -> Id {
 let names,err=squid_backend_loop_targets::collect(p.tree,p.pool,pat,body);
 if err!=Error.none {return fail(p,tokens,c_table_limit);}
 var labels=ScratchIdBuffer {};
 var jumps=ScratchIdBuffer {};
 var actions=ScratchIdBuffer {};
 labels.push(label);
 push_jumps(p.tree,p.pool,body,labels,jumps);
 labels.deinit();
 // A generated yield cancellation already has its payload in the carried
 // Step. Returning it in a second slot would duplicate an owned accumulator.
 var cancellation: Id=0;
 for index in 0..jumps.len/2 {
  let action=jumps.items[index*2+1];
  if action==0 {continue;}
  let node=p.tree.node(action);
  if node.c!=0 && node.c!=ast::exit_through_builder && node.tag==a_function_return_stmt {cancellation=action;}
  else {push_destination(p.tree,names,actions,action);}
 }
 let seed=collection_name(p,tokens,start);
 let item=collection_name(p,tokens,start);
 let result=collection_name(p,tokens,start);
 let arg=add(p,tokens,a_parameter,seed,0,extra(p,tokens,[8 as u32,0,0,0]),start);
 let elem=add(p,tokens,a_parameter,item,0,extra(p,tokens,[2 as u32,0,0,0]),start);
 var statements=ScratchIdBuffer {};
 if names.len!=0 {
  let inputs=push_value(p,tokens,names,start,true);
  var pattern_=inputs;
  if actions.len!=0 {
   var fields=ScratchIdBuffer {};
   fields.push(inputs);
   for action in actions.items {fields.push(add(p,tokens,a_pattern_name,intern(p,tokens,"_"),0,0,start));}
   pattern_=list_node(p,tokens,a_pattern_product,fields.items,start);
   fields.deinit();
  }
  statements.push(push_let(p,tokens,pattern_,add(p,tokens,a_name,seed,0,0,start),start));
 }
 statements.push(push_let(p,tokens,pat,add(p,tokens,a_name,item,0,0,start),start));
 for child in p.tree.children(body) {statements.push(child);}
 let last=p.tree.node(statements.items[statements.len-1]).tag;
 if last!=a_break_stmt && last!=a_continue_stmt && last!=a_function_return_stmt && last!=a_return_stmt {
  statements.push(push_exit(p,tokens,names,actions.items,0,false,start));
 }
 let block_=list_node(p,tokens,a_block,statements.items,start);
 let callback=add(p,tokens,a_lambda,arg,add(p,tokens,a_lambda,elem,block_,0,start),0,start);
 let init=push_state(p,tokens,names,actions.items,0,start);
 let apply=add(p,tokens,a_apply,value,callback,0,start);
 let call=add(p,tokens,a_apply,apply,init,0,start);
 statements.clear();
 statements.push(add(p,tokens,a_use_stmt,result,call,0,start));
 var outputs=ScratchIdBuffer {};
 var fields=ScratchIdBuffer {};
 var dispatch=ScratchIdBuffer {};
 for name in names {outputs.push(collection_name(p,tokens,start));}
 if names.len==0 {fields.push(add(p,tokens,a_pattern_name,intern(p,tokens,"_"),0,0,start));}
 else {fields.push(push_value(p,tokens,outputs.items,start,true));}
 for action in actions.items {
  let original=p.tree.node(action);
  let point=p.tree.span(action).start;
  let slot=collection_name(p,tokens,start);
  fields.push(add(p,tokens,a_pattern_name,slot,0,0,point));
  let test=add(p,tokens,a_name,slot,0,0,point);
  let carry=returned_carry(p.tree,names,action);
  if (original.tag==a_function_return_stmt || original.tag==a_return_stmt) && carry==0 {
   let payload=collection_name(p,tokens,point);
   let bind=add(p,tokens,a_pattern_name,payload,0,0,point);
   let just=add(p,tokens,a_pattern_constructor,intern(p,tokens,"Just"),bind,0,point);
   let ret=add(p,tokens,original.tag,add(p,tokens,a_name,payload,0,0,point),0,0,point);
   let suite_=list_node(p,tokens,a_block,[ret],point);
   dispatch.push(add(p,tokens,a_if_let_stmt,just,test,extra(p,tokens,[suite_,0 as u32]),point));
  } else {
   let operand=if carry==0 {original.a} else {add(p,tokens,a_name,carry,0,0,point)};
   let jump=add(p,tokens,original.tag,operand,0,0,point);
   let suite_=list_node(p,tokens,a_block,[jump],point);
   dispatch.push(add(p,tokens,a_if_stmt,test,suite_,0,point));
  }
 }
 let output=if fields.len==1 {fields.items[0]} else {list_node(p,tokens,a_pattern_product,fields.items,start)};
 fields.deinit();
 let field=add(p,tokens,a_pattern_field,intern(p,tokens,"value"),output,0,start);
 let payload=list_node(p,tokens,a_pattern_record,[field],start);
 let step=add(p,tokens,a_pattern_constructor,intern(p,tokens,"Step$prelude"),payload,0,start);
 statements.push(push_let(p,tokens,step,add(p,tokens,a_name,result,0,0,start),start));
 for name,i in names {
  let target=add(p,tokens,a_name,name,0,0,start);
  let next=add(p,tokens,a_name,outputs.items[i],0,0,start);
  statements.push(add(p,tokens,a_rebind_stmt,target,next,0,start));
 }
 if cancellation!=0 {
  let state=p.tree.node(cancellation).c;
  let point=p.tree.span(cancellation).start;
  dispatch.push(producer_stop(p,tokens,state,point));
 }
 let after=list_node(p,tokens,a_block,dispatch.items,start);
 statements.append(dispatch.items);
 let suite_=list_node(p,tokens,a_block,statements.items,start);
 for index in 0..jumps.len/2 {
  let exit=jumps.items[index*2];
  let selected=jumps.items[index*2+1];
  let stop=selected!=0 || p.tree.node(exit).tag==a_break_stmt;
  jumps.items[index*2+1]=push_exit(p,tokens,names,actions.items,selected,stop,p.tree.span(exit).start);
 }
 // The body, exit table and rebinding are shared between the two
 // callback variants. An unknown receiver dispatches at specialization.
 let item_ty=add(p,tokens,a_type_name,intern(p,tokens,str("stream_item$",p.collection_names)),0,0,start);
 let signature=stream_type(p,tokens,item_ty,start);
 let drive=add(p,tokens,a_field_access,value,intern(p,tokens,"drive_steps"),signature,start);
 let send=add(p,tokens,a_apply,drive,callback,0,start);
 let owned=add(p,tokens,a_group,init,1,0,start);
 let visit=add(p,tokens,a_apply,send,owned,0,start);
 statements.items[0]=add(p,tokens,a_use_stmt,result,visit,0,start);
 let generic=list_node(p,tokens,a_block,statements.items,start);
 let mapping=list(p,tokens,jumps.items);
 squid_backend_loop_targets::release(names);
 outputs.deinit();dispatch.deinit();statements.deinit();actions.deinit();jumps.deinit();
 return add(p,tokens,a_for_stmt,pat,value,extra(p,tokens,[0 as u32,body,flags,expansion,label,suite_,mapping.start,mapping.len,after,generic]),start);
}

fn collection_loop(p: Parser&,tokens: const Token[:],pat: Id,value: Id,end: Id,body: Id,explicit: bool,start: u32,label: Symbol=0,in_place: bool=false,collect: Symbol=0) -> Id {
 if p.failure!=Error.none { return 0; }
 var expansion: Id=0;
 let filters=!in_place && loop_pattern_can_fail(p.tree,pat);
 var native_pattern=pat;
 var native_body=body;
 if filters {
  let item=collection_name(p,tokens,start);
  native_pattern=add(p,tokens,a_pattern_name,item,0,0,start);
  let item_ref=add(p,tokens,a_name,item,0,0,start);
  let match_item=loop_pattern_guard(p,tokens,pat,item_ref,p.tree.span(pat).start);
  var statements=ScratchIdBuffer {};
  statements.push(match_item);
  for child in p.tree.children(body) { statements.push(child); }
  native_body=list_node(p,tokens,a_block,statements.items,start);
  statements.deinit();
 }
 if !in_place && end==0 {
  let cursor=collection_name(p,tokens,start); let cursor_ref=add(p,tokens,a_name,cursor,0,0,start);
  let iter=add(p,tokens,a_field_access,value,intern(p,tokens,"iter"),0,start); let initialize=add(p,tokens,a_iterator_bind,cursor,iter,0,start);
  let step=collection_name(p,tokens,start); let next=add(p,tokens,a_field_access,cursor_ref,intern(p,tokens,"next"),0,start); let next_step=add(p,tokens,a_iterator_bind,step,next,0,start);
  let item=collection_name(p,tokens,start); let item_pattern=add(p,tokens,a_pattern_name,item,0,0,start); let rest=collection_name(p,tokens,start); let rest_pattern=add(p,tokens,a_pattern_name,rest,0,0,start);
  let pair=list_node(p,tokens,a_pattern_product,[item_pattern,rest_pattern],start); let some=add(p,tokens,a_pattern_constructor,intern(p,tokens,"Just"),pair,0,start);
  let broken=add(p,tokens,a_break_stmt,0,0,0,start); let stop=list_node(p,tokens,a_block,[broken],start);
  let step_ref=add(p,tokens,a_name,step,0,0,start); let unpack=add(p,tokens,a_let_stmt,some,step_ref,extra(p,tokens,[0 as u32,0,0,stop,0]),start);
  let rest_ref=add(p,tokens,a_name,rest,0,0,start); let update=add(p,tokens,a_rebind_stmt,cursor_ref,rest_ref,0,start);
  let item_ref=add(p,tokens,a_name,item,0,0,start);
  var bind: Id=0;
  if filters { bind=loop_pattern_guard(p,tokens,pat,item_ref,p.tree.span(pat).start); }
  else { bind=add(p,tokens,a_let_stmt,pat,item_ref,extra(p,tokens,[0 as u32,0,0,0,0]),start); }
  if p.failure!=Error.none { return 0; } var statements=ScratchIdBuffer {};  statements.append([next_step,unpack,update,bind]); for child in p.tree.children(body) { statements.push(child); }
  let iteration_body=list_node(p,tokens,a_block,statements.items,start); let iteration=add(p,tokens,a_forever_stmt,iteration_body,label,0,start); expansion=list_node(p,tokens,a_block,[initialize,iteration],start);
  statements.deinit(); }
 var explicit_flag: u32=0; if explicit { explicit_flag=1; } if in_place { explicit_flag=explicit_flag|2; }
 if expansion!=0 && collect!=0 {
  let name=add(p,tokens,a_string,intern(p,tokens,"collect"),0,0,start);
  let rows=collection_intrinsic(p,tokens,"@type.result",[name,value],start);
  let assign=add(p,tokens,a_use_stmt,collect,rows,0,start);
  return add(p,tokens,a_for_stmt,pat,value,extra(p,tokens,[0 as u32,body,explicit_flag,expansion,label,assign,0,0,0,assign]),start);
 }
 if expansion!=0 {return push_loop(p,tokens,native_pattern,value,native_body,label,expansion,explicit_flag,start);}
 return add(p,tokens,a_for_stmt,native_pattern,value,extra(p,tokens,[end,native_body,explicit_flag,expansion,label]),start);
}
recursive fn collection(p: Parser&,source: const u8[:],tokens: const Token[:],start: u32,collection_kind: u32=0) -> Id {
 expect(p,tokens,t_l_bracket); var values=ScratchIdBuffer {};  var spread: i64=-1;
 while p.failure==Error.none&&!at(p,tokens,t_r_bracket) {
  if eat(p,tokens,t_ellipsis) { if spread>=0 { let __cleanup_result_56_0: Id = fail(p,tokens,c_unexpected_token); values.deinit(); return __cleanup_result_56_0; } spread=values.len; }
  values.push(collection_element(p,source,tokens));
  if eat(p,tokens,t_pipe) { if spread>=0 { let __cleanup_result_57_0: Id = fail(p,tokens,c_unexpected_token); values.deinit(); return __cleanup_result_57_0; } if values.len==1&&collection_separator(p,tokens,t_left_arrow)>=0 { let __cleanup_result_58_0: Id = comprehension(p,source,tokens,values.items[0],start,collection_kind); values.deinit(); return __cleanup_result_58_0; } spread=values.len; values.push(expression(p,source,tokens)); break; }
  if !eat(p,tokens,t_comma) { break; }
 }
 expect(p,tokens,t_r_bracket); if p.failure!=Error.none { let __cleanup_result_59_0: Id = 0; values.deinit(); return __cleanup_result_59_0; }
 if spread<0 { let __cleanup_result_60_0: Id = collection_literal(p,tokens,values.items,start,collection_kind); values.deinit(); return __cleanup_result_60_0; }
 var statements=ScratchIdBuffer {};  var refs=ScratchIdBuffer {};
 for value in values.items { let name=collection_name(p,tokens,start); statements.push(add(p,tokens,a_iterator_bind,name,value,0,start)); refs.push(add(p,tokens,a_name,name,0,0,start)); }
 if collection_kind==2 || collection_kind==3 {
  let acc=collection_name(p,tokens,start);
  let empty=collection_literal(p,tokens,[],start,collection_kind);
  statements.push(collection_binding(p,tokens,acc,empty,start));
  for ref_val, idx in refs.items {
   let target=add(p,tokens,a_name,acc,0,0,start);
   let receiver=add(p,tokens,a_name,acc,0,0,start);
   var step: Id=0;
   if idx==spread { step=collection_intrinsic(p,tokens,"@storage.extend",[receiver,ref_val],start); }
   else { step=collection_intrinsic(p,tokens,"@storage.push",[receiver,ref_val],start); }
   statements.push(add(p,tokens,a_rebind_stmt,target,step,0,start));
  }
  let final=add(p,tokens,a_name,acc,0,0,start);
  statements.push(add(p,tokens,a_return_stmt,final,0,0,start));
  let __cleanup_result_packed_spread_0: Id = list_node(p,tokens,a_block,statements.items,start); refs.deinit(); statements.deinit(); values.deinit(); return __cleanup_result_packed_spread_0;
 }
 var result=refs.items[spread]; var index=spread;
 while index!=0 { index--; result=collection_intrinsic(p,tokens,"@array.prepend",[result,refs.items[index]],start); }
 for value in refs.items[spread+1..] { result=collection_intrinsic(p,tokens,"@array.append",[result,value],start); }
 if values.len==1 { result=collection_intrinsic(p,tokens,"@array.identity",[result],start); } statements.push(add(p,tokens,a_return_stmt,result,0,0,start)); let __cleanup_result_61_0: Id = list_node(p,tokens,a_block,statements.items,start); refs.deinit(); statements.deinit(); values.deinit(); return __cleanup_result_61_0;
 refs.deinit(); statements.deinit(); values.deinit(); }
// CallablePath = (LowerName ".")? (UpperName ".")* LowerName
fn callable_path(p: Parser&,source: const u8[:],tokens: const Token[:]) -> Id {
 if p.failure!=Error.none { return 0; }
 let token_start=p.index; let first=current(p,tokens); let start=first.start;
 if first.tag!=t_identifier&&first.tag!=t_type_identifier { return fail(p,tokens,c_expected_token); }
 advance(p,tokens);
 var bytes=Scratchu8Buffer {};
 for c in text(source,first) { bytes.push(c); }
 var last_end=first.end;
 var finished_lower=(first.tag==t_identifier);
 var saw_dot=false;
 while p.failure==Error.none&&at(p,tokens,t_dot)&&current(p,tokens).start==last_end {
  if saw_dot&&finished_lower { bytes.deinit(); return fail(p,tokens,c_unexpected_token); }
  saw_dot=true;
  advance(p,tokens);
  let next=current(p,tokens);
  if next.tag!=t_identifier&&next.tag!=t_type_identifier { bytes.deinit(); return fail(p,tokens,c_expected_token); }
  advance(p,tokens);
  last_end=next.end;
  intern(p,tokens,text(source,next));
  bytes.push('.');
  for c in text(source,next) { bytes.push(c); }
  finished_lower=(next.tag==t_identifier);
 }
 if !finished_lower { bytes.deinit(); return fail(p,tokens,c_expected_token); }
 let sym=intern(p,tokens,bytes.items);
 bytes.deinit();
 let id=add(p,tokens,a_name,sym,0,0,start);
 if p.failure!=Error.none { return 0; }
 for index in token_start..p.index {
  let item=tokens[index];
  if item.tag==t_dot {
   let member,found=p.pool.lookup(text(source,tokens[index+1]));
   p.tree.operator_origins.push(ast::OperatorOrigin {node:id,span:Span {item.start,item.end},member:member,member_point:tokens[index+1].start});
  }
 }
 return id;
}
recursive fn entry_kernel_declaration(p: Parser&,source: const u8[:],tokens: const Token[:],attributes: List,start: u32) -> Id {
 advance(p,tokens); // #
 advance(p,tokens); // kernel
 if at(p,tokens,t_kw_func) {
  let func_start=advance(p,tokens).start;
  let name_point=current(p,tokens).start;
  let name=lower_identifier(p,source,tokens);
  if p.failure!=Error.none { return 0; }
  var constraints=Where {};
  if !enter(p,tokens) { return 0; }
  let body=lambda_tail(p,source,tokens,func_start,true,constraints);
  p.depth--;
  if p.failure!=Error.none { return 0; }
  let decl_id=add(p,tokens,a_entry_kernel_decl,name,0,extra(p,tokens,[0 as u32,body,constraints.node,attributes.start,attributes.len,name_point,constraints.predicates.start,constraints.predicates.len]),start);
  if p.failure!=Error.none { return 0; }
  p.tree.constant_names.push(ast::RuntimeName {decl_id,name_point});
  return decl_id;
 }
 expect(p,tokens,t_kw_const);
 if p.failure!=Error.none { return 0; }
 let name_point=current(p,tokens).start;
 let name=lower_identifier(p,source,tokens);
 expect(p,tokens,t_colon);
 let annotation=type_expression(p,source,tokens);
 expect(p,tokens,t_equal);
 expect(p,tokens,t_l_brace);
 newlines(p,tokens);
 var prepare_node: Id=0;
 var run_node: Id=0;
 while p.failure==Error.none&&!at(p,tokens,t_r_brace) {
  let key=current(p,tokens);
  if key.tag!=t_identifier { return fail(p,tokens,c_expected_token); }
  let key_text=text(source,key);
  advance(p,tokens);
  expect(p,tokens,t_colon);
  let target=callable_path(p,source,tokens);
  if p.failure!=Error.none { return 0; }
  if key_text=="prepare" {
   if prepare_node!=0 { return fail(p,tokens,c_unexpected_token); }
   prepare_node=target;
  } else if key_text=="run" {
   if run_node!=0 { return fail(p,tokens,c_unexpected_token); }
   run_node=target;
  } else {
   return fail(p,tokens,c_unexpected_token);
  }
  if eat(p,tokens,t_comma) { newlines(p,tokens); continue; }
  if at(p,tokens,t_newline) { newlines(p,tokens); continue; }
  break;
 }
 newlines(p,tokens);
 expect(p,tokens,t_r_brace);
 if p.failure!=Error.none { return 0; }
 if prepare_node==0||run_node==0 { return fail(p,tokens,c_expected_token); }
 let decl_id=add(p,tokens,a_entry_kernel_decl,name,annotation,extra(p,tokens,[1 as u32,prepare_node,run_node,attributes.start,attributes.len,name_point,0 as u32,0 as u32]),start);
 if p.failure!=Error.none { return 0; }
 p.tree.constant_names.push(ast::RuntimeName {decl_id,name_point});
 return decl_id;
}
recursive fn entry_process_declaration(p: Parser&,source: const u8[:],tokens: const Token[:],attributes: List,start: u32) -> Id {
 advance(p,tokens); // #
 advance(p,tokens); // process
 expect(p,tokens,t_kw_const);
 if p.failure!=Error.none { return 0; }
 let name_point=current(p,tokens).start;
 let name=lower_identifier(p,source,tokens);
 expect(p,tokens,t_colon);
 let annotation=type_expression(p,source,tokens);
 expect(p,tokens,t_equal);
 expect(p,tokens,t_l_brace);
 newlines(p,tokens);
 var init_node: Id=0;
 var step_node: Id=0;
 while p.failure==Error.none&&!at(p,tokens,t_r_brace) {
  let key=current(p,tokens);
  if key.tag!=t_identifier { return fail(p,tokens,c_expected_token); }
  let key_text=text(source,key);
  advance(p,tokens);
  expect(p,tokens,t_colon);
  let target=callable_path(p,source,tokens);
  if p.failure!=Error.none { return 0; }
  if key_text=="init" {
   if init_node!=0 { return fail(p,tokens,c_unexpected_token); }
   init_node=target;
  } else if key_text=="step" {
   if step_node!=0 { return fail(p,tokens,c_unexpected_token); }
   step_node=target;
  } else {
   return fail(p,tokens,c_unexpected_token);
  }
  if eat(p,tokens,t_comma) { newlines(p,tokens); continue; }
  if at(p,tokens,t_newline) { newlines(p,tokens); continue; }
  break;
 }
 newlines(p,tokens);
 expect(p,tokens,t_r_brace);
 if p.failure!=Error.none { return 0; }
 if init_node==0||step_node==0 { return fail(p,tokens,c_expected_token); }
 let decl_id=add(p,tokens,a_entry_process_decl,name,annotation,extra(p,tokens,[init_node,step_node,attributes.start,attributes.len,name_point]),start);
 if p.failure!=Error.none { return 0; }
 p.tree.constant_names.push(ast::RuntimeName {decl_id,name_point});
 return decl_id;
}
recursive fn spark_expression(p: Parser&,source: const u8[:],tokens: const Token[:],start: u32,flags: u32=0,init_expr: Id=0,combine_expr: Id=0) -> Id {
 var out_flags=flags;
 if packed_bracket_at(p,source,tokens,0) {
  out_flags|=4;
  advance(p,tokens);
 } else {
  if !at(p,tokens,t_hash)||text(source,current(p,tokens))!="#" { return fail(p,tokens,ast::code_spark_generator); }
  advance(p,tokens);
 }
 if !eat(p,tokens,t_l_bracket) { return fail(p,tokens,ast::code_spark_generator); }
 let body=collection_element(p,source,tokens);
 if p.failure!=Error.none { return 0; }
 if !eat(p,tokens,t_pipe) { return fail(p,tokens,ast::code_spark_generator); }
 let pat=pattern(p,source,tokens);
 if p.failure!=Error.none { return 0; }
 if !eat(p,tokens,t_left_arrow) { return fail(p,tokens,ast::code_spark_generator); }
 let src_first=expression(p,source,tokens);
 if p.failure!=Error.none { return 0; }
 var src_end: Id=0;
 if eat(p,tokens,t_dot_dot) {
  src_end=expression(p,source,tokens);
  if p.failure!=Error.none { return 0; }
 }
 var extra_dims: u32[6]=[0; 6];
 var dim_count: u32=0;
 if src_end!=0 {
  while dim_count<2 && eat(p,tokens,t_comma) {
   let dpat=pattern(p,source,tokens);
   if p.failure!=Error.none { return 0; }
   if !eat(p,tokens,t_left_arrow) { return fail(p,tokens,ast::code_spark_generator); }
   let dstart=expression(p,source,tokens);
   if p.failure!=Error.none { return 0; }
   if !eat(p,tokens,t_dot_dot) { return fail(p,tokens,ast::code_spark_generator); }
   let dend=expression(p,source,tokens);
   if p.failure!=Error.none { return 0; }
   extra_dims[(dim_count*3) as i64]=dpat;
   extra_dims[(dim_count*3+1) as i64]=dstart;
   extra_dims[(dim_count*3+2) as i64]=dend;
   dim_count+=1;
  }
 }
 if !at(p,tokens,t_r_bracket) { return fail(p,tokens,ast::code_spark_generator); }
 advance(p,tokens);
 out_flags|=(dim_count<<8);
 if dim_count==0 {
  return add(p,tokens,a_spark_expr,body,pat,extra(p,tokens,[src_first,src_end,out_flags,init_expr,combine_expr]),start);
 }
 if dim_count==1 {
  return add(p,tokens,a_spark_expr,body,pat,extra(p,tokens,[src_first,src_end,out_flags,init_expr,combine_expr,extra_dims[0],extra_dims[1],extra_dims[2]]),start);
 }
 return add(p,tokens,a_spark_expr,body,pat,extra(p,tokens,[src_first,src_end,out_flags,init_expr,combine_expr,extra_dims[0],extra_dims[1],extra_dims[2],extra_dims[3],extra_dims[4],extra_dims[5]]),start);
}
recursive fn comprehension_qualifiers(p: Parser&,source: const u8[:],tokens: const Token[:],qualifiers: ScratchQualifierBuffer&) {
 while p.failure==Error.none {
  let point=current(p,tokens).start;
  var kind: u32=1; var pat: Id=0; var end: Id=0;
  if eat(p,tokens,t_kw_let) {
   kind=2; pat=pattern(p,source,tokens); expect(p,tokens,t_equal);
  } else if eat(p,tokens,t_kw_if) {
   if eat(p,tokens,t_kw_let) {
    kind=3; pat=pattern(p,source,tokens); expect(p,tokens,t_equal);
   } else {
    let cond=infix(p,source,tokens);
    var guard_val=cond;
    if eat(p,tokens,t_kw_then) {
     let consequence=expression(p,source,tokens);
     expect(p,tokens,t_kw_else);
     let fallback=expression(p,source,tokens);
     guard_val=add(p,tokens,a_if_expr,cond,consequence,fallback,point);
    }
    qualifiers.push(Qualifier {kind:1,pattern:0,value:guard_val,end:0,start:point});
    if !eat(p,tokens,t_comma) { break; }
    if at(p,tokens,t_r_bracket) { fail(p,tokens,c_expected_expression); return; }
    continue;
   }
  } else if collection_separator(p,tokens,t_left_arrow)>=0 {
   kind=0; pat=pattern(p,source,tokens); expect(p,tokens,t_left_arrow);
  }
  let value=expression(p,source,tokens);
  if kind==0&&eat(p,tokens,t_dot_dot) { end=expression(p,source,tokens); }
  qualifiers.push(Qualifier {kind:kind,pattern:pat,value:value,end:end,start:point});
  if !eat(p,tokens,t_comma) { break; }
  if at(p,tokens,t_r_bracket) { fail(p,tokens,c_expected_expression); return; }
 }
 expect(p,tokens,t_r_bracket);
}
fn wrap_comprehension(p: Parser&,tokens: const Token[:],qualifiers: const Qualifier[:],leaf: Id,collect: Symbol=0) -> Id {
 var body=leaf;
 var index=qualifiers.len;
 while index!=0&&p.failure==Error.none {
  index--; let q=qualifiers[index]; var statement: Id=0;
  if q.kind==0 { statement=collection_loop(p,tokens,q.pattern,q.value,q.end,body,false,q.start,0,false,collect); }
  else if q.kind==1 { statement=add(p,tokens,a_if_stmt,q.value,body,0,q.start); }
  else if q.kind==3 { statement=add(p,tokens,a_if_let_stmt,q.pattern,q.value,extra(p,tokens,[body,0 as u32]),q.start); }
  else { let binding=add(p,tokens,a_let_stmt,q.pattern,q.value,extra(p,tokens,[0 as u32,0,0,0,0]),q.start); var joined=ScratchIdBuffer {};  joined.append([binding]); for child in p.tree.children(body) { joined.push(child); } body=list_node(p,tokens,a_block,joined.items,q.start); joined.deinit(); continue; }
  body=list_node(p,tokens,a_block,[statement],q.start);
 }
 return body;
}
fn mentions_self(source: const u8[:],span: Span) -> bool {
 let text=source[span.start..span.end]; let word="self";
 var i=0 as i64;
 while i+word.len<=text.len {
  if text[i..i+word.len]==word && (i==0||!name_byte(text[i-1])) && (i+word.len==text.len||!name_byte(text[i+word.len])) { return true; }
  i++;
 }
 return false;
}
fn name_byte(byte: u8) -> bool { return byte=='_'||(byte>='a'&&byte<='z')||(byte>='A'&&byte<='Z')||(byte>='0'&&byte<='9'); }
recursive fn comprehension(p: Parser&,source: const u8[:],tokens: const Token[:],result: Id,start: u32,collection_kind: u32=0) -> Id {
 var qualifiers=ScratchQualifierBuffer {};
 comprehension_qualifiers(p,source,tokens,qualifiers);
 let accumulator=collection_name(p,tokens,start);
 let empty=collection_literal(p,tokens,[],start,collection_kind);
 let initial=collection_binding(p,tokens,accumulator,empty,start);
 let target=add(p,tokens,a_name,accumulator,0,0,start); let receiver=add(p,tokens,a_name,accumulator,0,0,start);
 var element=result; var steps=ScratchIdBuffer {};
 // In `xs := #[self.get i | i <- places]`, `self` is `xs`. The append below
 // binds `self` to the accumulator, so such an element is computed before it.
 if p.failure==Error.none && mentions_self(source,p.tree.span(result)) {
  let name=collection_name(p,tokens,start);
  steps.push(collection_binding(p,tokens,name,result,start));
  element=add(p,tokens,a_name,name,0,0,start);
 }
 // The accumulator is fresh and private, even when elements are borrowed.
 let appended=collection_intrinsic(p,tokens,"@storage.push",[receiver,element],start);
 steps.push(add(p,tokens,a_rebind_stmt,target,appended,0,start));
 let leaf=list_node(p,tokens,a_block,steps.items,start); steps.deinit();
 // An identity array comprehension over a push source can pass the
 // source to the ordinary builder. Its generic step keeps row loans.
 var collect: Symbol=0;
 if p.failure==Error.none && collection_kind==0 && qualifiers.len==1 && p.tree.node(result).tag==a_name {
  let q=qualifiers.items[0];
  if q.kind==0 && q.end==0 && p.tree.node(q.pattern).tag==a_pattern_name &&
      p.tree.node(q.pattern).a==p.tree.node(result).a {collect=accumulator;}
 }
 let body=wrap_comprehension(p,tokens,qualifiers.items,leaf,collect);
 let final=add(p,tokens,a_name,accumulator,0,0,start);
 let returned=add(p,tokens,a_return_stmt,final,0,0,start); if p.failure!=Error.none { let __cleanup_result_64_0: Id = 0; qualifiers.deinit(); return __cleanup_result_64_0; }
 var statements=ScratchIdBuffer {};  statements.append([initial]); for child in p.tree.children(body) { statements.push(child); } statements.push(returned); let __cleanup_result_65_0: Id = list_node(p,tokens,a_block,statements.items,start); statements.deinit(); qualifiers.deinit(); return __cleanup_result_65_0;
 statements.deinit(); qualifiers.deinit(); }

// Use the iterator module's Step protocol. Like an explicit push source, the
// generated lambda owns its initial accumulator and honors a downstream stop.
recursive fn bare_stream_comprehension(p: Parser&,source: const u8[:],tokens: const Token[:],start: u32) -> Id {
 expect(p,tokens,t_l_bracket);
 let item=collection_element(p,source,tokens);
 expect(p,tokens,t_pipe);
 var qualifiers=ScratchQualifierBuffer {};
 comprehension_qualifiers(p,source,tokens,qualifiers);
 let producer=lower_stream_comprehension(p,tokens,"",item,qualifiers.items,start);
 qualifiers.deinit();
 return producer;
}
recursive fn stream_comprehension(p: Parser&,source: const u8[:],tokens: const Token[:],module_name: const u8[:],stream_name: Symbol,start: u32) -> Id {
 expect(p,tokens,t_l_bracket);
 let item=collection_element(p,source,tokens);
 expect(p,tokens,t_pipe);
 var qualifiers=ScratchQualifierBuffer {};
 comprehension_qualifiers(p,source,tokens,qualifiers);
 let producer=lower_stream_comprehension(p,tokens,module_name,item,qualifiers.items,start);
 qualifiers.deinit();
 let stream=add(p,tokens,a_name,stream_name,0,0,start);
 return add(p,tokens,a_apply,stream,producer,0,start);
}
fn lower_stream_comprehension(p: Parser&,tokens: const Token[:],module_name: const u8[:],item: Id,qualifiers: const Qualifier[:],start: u32) -> Id {
 if p.failure!=Error.none { return 0; }
 let serial=p.collection_names;
 let state=collection_name(p,tokens,start);
 let initial=collection_name(p,tokens,start);
 let step=collection_name(p,tokens,start);
 let outcome=collection_name(p,tokens,start);
 let binding=producer_seed(p,tokens,module_name,initial,state,start);
 let emit,update,stop=emit_step(p,tokens,step,state,outcome,item,start);
 let leaf=list_node(p,tokens,a_block,[emit,update,stop],start);
 let loops=wrap_comprehension(p,tokens,qualifiers,leaf);
 return finish_producer(p,tokens,module_name,serial,state,initial,step,binding,loops,start);
}

// A producer always has a step. Only a named destination has a label.
fn producer_label(p: Parser&,source: const u8[:],tokens: const Token[:],end: u32) -> Symbol {
 if !at(p,tokens,t_l_bracket) || current(p,tokens).start!=end {return 0;}
 advance(p,tokens);
 let label=lower_identifier(p,source,tokens);
 expect(p,tokens,t_r_bracket);
 return label;
}

// The builder can defer execution, so its body starts a new destination chain.
recursive fn producer_block(p: Parser&,source: const u8[:],tokens: const Token[:]) -> Id {
 let token=advance(p,tokens);
 let start=token.start;
 let label=producer_label(p,source,tokens,token.end);
 let builder: Id=if at(p,tokens,t_colon) {0} else {application(p,source,tokens,false)};
 expect(p,tokens,t_colon);
 if p.failure!=Error.none {return 0;}
 let serial=p.collection_names;
 let state=collection_name(p,tokens,start);
 let initial=collection_name(p,tokens,start);
 let step=collection_name(p,tokens,start);
 let binding=producer_seed(p,tokens,"",initial,state,start);
 let saved=p.producer;
 let returns=p.returns;
 let adapter=p.use_adapter;
 p.producer=ProducerScope { label,step,state,0,0 };
 p.returns=ReturnScope {};
 p.use_adapter=0;
 let block_=suite(p,source,tokens);
 p.producer=saved;
 p.returns=returns;
 p.use_adapter=adapter;
 if p.failure!=Error.none { return 0; }
 let producer=finish_producer(p,tokens,"",serial,state,initial,step,binding,block_,start);
 if builder==0 {return producer;}
 return add(p,tokens,a_apply,builder,producer,0,start);
}

fn producer_seed(p: Parser&,tokens: const Token[:],module_name: const u8[:],initial: Symbol,state: Symbol,start: u32) -> Id {
 let seed_sym=if module_name.len==0 { intern(p,tokens,"continue_with$prelude") } else { intern(p,tokens,str(module_name,".continue_with")) };
 let seed=add(p,tokens,a_name,seed_sym,0,0,start);
 let initial_value=add(p,tokens,a_name,initial,0,0,start);
 let initial_step=add(p,tokens,a_apply,seed,initial_value,0,start);
 return collection_binding(p,tokens,state,initial_step,start);
}

// Commit the consumer's new accumulator before checking for cancellation.
// Cancellation exits the producer function even inside a nested loop.
fn emit_step(p: Parser&,tokens: const Token[:],step: Symbol,state: Symbol,outcome: Symbol,item: Id,start: u32,exit_label: Symbol=0,helper: Id=0) -> Id,Id,Id {
 let previous=add(p,tokens,a_name,state,0,0,start);
 let acc=add(p,tokens,a_field_access,previous,intern(p,tokens,"value"),0,start);
 let consumer=add(p,tokens,a_name,step,0,0,start);
 var next: Id=0;
 if helper!=0 {
  let advance=add(p,tokens,a_apply,helper,consumer,0,start);
  next=add(p,tokens,a_apply,advance,acc,0,start);
 } else {
  let advance=add(p,tokens,a_apply,consumer,acc,0,start);
  next=add(p,tokens,a_apply,advance,item,0,start);
 }
 let emit=add(p,tokens,a_use_stmt,outcome,next,0,start);
 let outcome_ref=add(p,tokens,a_name,outcome,0,0,start);
 let state_target=add(p,tokens,a_name,state,0,0,start);
 let update=add(p,tokens,a_rebind_stmt,state_target,outcome_ref,0,start);
 let stop=producer_stop(p,tokens,state,start,exit_label);
 return emit,update,stop;
}
fn producer_stop(p: Parser&,tokens: const Token[:],state: Symbol,start: u32,exit_label: Symbol=0) -> Id {
 let current_state=add(p,tokens,a_name,state,0,0,start);
 let more=add(p,tokens,a_field_access,current_state,intern(p,tokens,"more"),0,start);
 let stopped=add(p,tokens,a_unary,intern(p,tokens,"not"),more,0,start);
 var returned: Id=0;
 if exit_label!=0 {returned=add(p,tokens,a_break_stmt,exit_label,0,0,start);}
 else {
  let stop_value=add(p,tokens,a_name,state,0,0,start);
  returned=add(p,tokens,a_function_return_stmt,stop_value,0,state,start);
 }
 let stop_body=list_node(p,tokens,a_block,[returned],start);
 return add(p,tokens,a_if_stmt,stopped,stop_body,0,start);
}
fn stream_type(p: Parser&,tokens: const Token[:],item: Id,start: u32) -> Id {
 let serial=p.collection_names;
 p.collection_names++;
 let step,_,own_acc,result,effects=producer_signature(p,tokens,"",serial,item,start);
 let consume=add(p,tokens,a_type_function,own_acc,result,effects,start);
 return add(p,tokens,a_type_function,step,consume,0,start);
}
fn producer_signature(p: Parser&,tokens: const Token[:],module_name: const u8[:],serial: u32,item_type: Id,start: u32) -> Id,Id,Id,Id,Id {
 // The names are fresh and the '$' cannot occur inside a source identifier.
 let acc_name=intern(p,tokens,str("stream_acc$",serial));
 let effect_name=intern(p,tokens,str("stream_effect$",serial));
 let acc_type=add(p,tokens,a_type_name,acc_name,0,0,start);
 let effect_tail=add(p,tokens,a_type_name,effect_name,0,0,start);
 let effects=add(p,tokens,a_effect_row,0,0,effect_tail,start);
 let step_sym=if module_name.len==0 { intern(p,tokens,"Step$prelude") } else { intern(p,tokens,str(module_name,".Step")) };
 let step_head=add(p,tokens,a_type_name,step_sym,0,0,start);
 let step_type=add(p,tokens,a_type_apply,step_head,acc_type,0,start);
 let own_acc=add(p,tokens,a_type_usage,ast::usagekind_own as u32,acc_type,0,start);
 let item_fn=add(p,tokens,a_type_function,item_type,step_type,effects,start);
 let step_fn=add(p,tokens,a_type_function,own_acc,item_fn,0,start);
 return step_fn,acc_type,own_acc,step_type,effects;
}
fn finish_producer(p: Parser&,tokens: const Token[:],module_name: const u8[:],serial: u32,state: Symbol,initial: Symbol,step: Symbol,binding: Id,loops: Id,start: u32) -> Id {
 let final_state=add(p,tokens,a_name,state,0,0,start);
 let end=add(p,tokens,a_function_return_stmt,final_state,0,0,start);
 var statements=ScratchIdBuffer {};
 statements.push(binding);
 for child in p.tree.children(loops) { statements.push(child); }
 if p.tree.node(statements.items[statements.len-1]).tag!=a_function_return_stmt { statements.push(end); }
 let body=list_node(p,tokens,a_block,statements.items,start);
 statements.deinit();

 let item_name=intern(p,tokens,str("stream_item$",serial));
 let item_type=add(p,tokens,a_type_name,item_name,0,0,start);
 let step_fn,acc_type,_,_,_=producer_signature(p,tokens,module_name,serial,item_type,start);
 return stream_lambda(p,tokens,step,initial,step_fn,acc_type,body,start);
}

// Forward the consumer and its owned seed directly. Looping over the
// input to yield each item would wrap its Step in a second Step.
fn stream_input(p: Parser&,tokens: const Token[:],input: Id,signature: Id,start: u32) -> Id {
 let step=collection_name(p,tokens,start);
 let initial=collection_name(p,tokens,start);
 let result=collection_name(p,tokens,start);
 let driver=add(p,tokens,a_field_access,input,intern(p,tokens,"drive_steps"),signature,start);
 let send=add(p,tokens,a_apply,driver,add(p,tokens,a_name,step,0,0,start),0,start);
 let visit=add(p,tokens,a_apply,send,add(p,tokens,a_name,initial,0,0,start),0,start);
 let run=add(p,tokens,a_use_stmt,result,visit,0,start);
 let end=add(p,tokens,a_function_return_stmt,add(p,tokens,a_name,result,0,0,start),0,0,start);
 let body=list_node(p,tokens,a_block,[run,end],start);
 let stream=p.tree.node(signature);
 let seed=p.tree.node(p.tree.node(stream.b).a).b;
 return stream_lambda(p,tokens,step,initial,stream.a,seed,body,start);
}

fn stream_lambda(p: Parser&,tokens: const Token[:],step: Symbol,initial: Symbol,step_fn: Id,acc_type: Id,body: Id,start: u32) -> Id {
 let step_param=add(p,tokens,a_parameter,step,step_fn,extra(p,tokens,[ast::producer_step,0,0,0]),start);
 let seed_param=add(p,tokens,a_parameter,initial,acc_type,extra(p,tokens,[10 as u32,0,0,0]),start);
 let consume=add(p,tokens,a_lambda,seed_param,body,0,start);
 return add(p,tokens,a_lambda,step_param,consume,0,start);
}
recursive fn record(p: Parser&,source: const u8[:],tokens: const Token[:],name: Symbol,start: u32) -> Id {
 expect(p,tokens,t_l_brace); var fields=ScratchIdBuffer {};
 while p.failure==Error.none&&!at(p,tokens,t_r_brace) { let point=current(p,tokens).start; let key=lower_identifier(p,source,tokens); var value: Id=0; if eat(p,tokens,t_colon) { value=expression(p,source,tokens); } fields.push(add(p,tokens,a_field,key,value,0,point)); if !eat(p,tokens,t_comma) { break; } }
 expect(p,tokens,t_r_brace); let range=list(p,tokens,fields.items); let __cleanup_result_66_0: Id = add(p,tokens,a_record,name,range.start,range.len,start); fields.deinit(); return __cleanup_result_66_0;
 fields.deinit(); }
fn return_target(p: Parser&, source: const u8[:], tokens: const Token[:], after_return: u32, allow_do: bool = false) -> Symbol {
 if !at(p,tokens,t_l_bracket) || current(p,tokens).start!=after_return {return 0;}
 advance(p,tokens);
 let name=if allow_do && eat(p,tokens,t_kw_do) {intern(p,tokens,"do")} else {qualified(p,source,tokens)};
 expect(p,tokens,t_r_bracket);
 return name;
}
fn adapted_use(p: Parser&, tokens: const Token[:], rhs: Id, start: u32) -> Id {
 if p.use_adapter==0 { return rhs; }
 let callee=add(p,tokens,a_name,p.use_adapter,0,0,start);
 let call=add(p,tokens,a_apply,callee,rhs,0,start);
 return add(p,tokens,a_adapted_use,rhs,call,0,start);
}
fn return_node(p:Parser&,tokens:const Token[:],start:u32,tag:ast::Tag,value:Id,target:Symbol)->Id {
 if tag==a_function_return_stmt && p.returns.explicit_do && target!=0 && p.pool.get(target)=="do" {
  // A tail do shares the function's result scope.
  if !p.returns.local_result {return add(p,tokens,tag,value,0,0,start);}
  p.returns.pending=add(p,tokens,a_return_stmt,value,0,p.returns.pending,start);
  return p.returns.pending;
 }
 let through_builder=tag==a_function_return_stmt && p.returns.builder_in_do && target!=0 && p.pool.get(target)=="do";
 return add(p,tokens,tag,value,target,if through_builder {ast::exit_through_builder} else {0},start);
}
fn installs_handler(p:Parser&,value:Id)->bool {
 var head=value;
 while p.tree.node(head).tag==a_apply {head=p.tree.node(head).a;}
 let node=p.tree.node(head);
 return node.tag==a_intrinsic&&p.pool.get(node.a)=="@handle";
}
recursive fn return_parts(p: Parser&, source: const u8[:], tokens: const Token[:], start: u32, target: Symbol, whole_body: bool=false) -> Id,Id {
 if p.producer.step!=0 && !p.returns.local_result && target==0 {
  expect(p,tokens,t_l_paren);
  expect(p,tokens,t_r_paren);
  if p.producer.exit_label!=0 {return 0,add(p,tokens,a_break_stmt,p.producer.exit_label,0,0,start);}
  let state=add(p,tokens,a_name,p.producer.state,0,0,start);
  return 0,add(p,tokens,a_function_return_stmt,state,0,0,start);
 }
 let scoped=p.returns.local_result&&target==0;
 let tag=if scoped {a_return_stmt} else {a_function_return_stmt};
 if eat(p,tokens,t_kw_use) {
  let value=expression(p,source,tokens);
  // `func … => return use value` is the value itself, as without the marker.
  // A caller then sees the same ownership and types in either form. A handler
  // installation stays a statement of its own.
  if whole_body&&target==0&&!installs_handler(p,value) {
   let marked=add(p,tokens,a_group,value,ast::use_group,0,start);
   if p.failure!=Error.none {return 0,0;}
   p.tree.spans.items[marked]=p.tree.span(value);
   return 0,return_node(p,tokens,start,tag,marked,target);
  }
  let tmp=collection_name(p,tokens,start);
  let binding=add(p,tokens,a_use_stmt,tmp,adapted_use(p,tokens,value,start),0,start);
  let reference=add(p,tokens,a_name,tmp,0,0,start);
  return binding,return_node(p,tokens,start,tag,reference,target);
 }
 // Only `use` applies a block adapter. A forwarded result is already
 // in the caller's result type, including in a tail `do`.
 if target==0 && (scoped || p.returns.explicit_do) { eat(p,tokens,t_dollar); }
 let value=expression(p,source,tokens);
 return 0,return_node(p,tokens,start,tag,value,target);
}
// How often `name` is written from byte `start` up to the current token.
// Interpolated strings count when they contain it, so this can only
// overestimate the uses of a local.
fn written_names(p:Parser&,source:const u8[:],tokens:const Token[:],start:u32,name:const u8[:])->i64 {
 var count:i64=0;
 var index=min(p.index,tokens.len);
 while index>0&&tokens[index-1].start>=start {
  index--;
  let token=tokens[index];
  let spelling=text(source,token);
  if token.tag==t_template_string {
   for at in 0..spelling.len-name.len+1 {if spelling[at..at+name.len]==name {count++;}}
  } else if spelling==name||(spelling.len>name.len&&spelling[..name.len]==name&&spelling[name.len]=='.') {
   count++;
  }
 }
 return count;
}
// A local handler installed by the next statement, and never named again,
// has one use and cannot escape. Install it in place, so it can move an
// owned seed without capturing it in a reusable closure. The result can be
// returned, named or unpacked. Leave aliases, layers and nontrivial
// arguments alone.
fn immediate_handlers(p:Parser&,source:const u8[:],tokens:const Token[:],items:const Id[:]) {
 let saved_fn_params=save_scope_bindings(p);
 for i in 0..items.len-1 {
  let use_=p.tree.node(items[i+1]);
  var tail=false;
  if i+3==items.len&&use_.tag==a_use_stmt {
   // `return use @handle h body`: leaving the installation and leaving
   // the function are the same here.
   let ret=p.tree.node(items[i+2]);
   tail=ret.tag==a_function_return_stmt&&ret.b==0&&use_.a!=0&&p.tree.node(ret.a).tag==a_name&&p.tree.node(ret.a).a==use_.a;
  }
  immediate_handler(p,source,tokens,items[i],items[i+1],tail);
  record_stmt_shadows(p,items[i]);
 }
 restore_scope_bindings(p,saved_fn_params);
}
// Whether the handler written between `start` and `end` can leave its
// installation early. A `return` in its setup ends the installation, not
// the function around it, so such a handler keeps its own function.
fn leaves_early(p:Parser&,source:const u8[:],tokens:const Token[:],start:u32,end:u32)->bool {
 var setup=true;
 var line=false;
 // Only lines of this handler's own suite start its parts. A handler
 // nested in its setup or in `try` is indented further.
 var depth:i64=0;
 var index=min(p.index,tokens.len);
 while index>0&&tokens[index-1].start>=start {index--;}
 // Layout tokens have no width, so those before the handler also start here.
 while index<tokens.len&&(tokens[index].tag==t_newline||tokens[index].tag==t_indent||tokens[index].tag==t_dedent) {index++;}
 while index<tokens.len&&tokens[index].start<end {
  let token=tokens[index];
  index++;
  if token.tag==t_indent {depth++;}
  if token.tag==t_dedent {depth--;}
  if token.tag==t_newline||token.tag==t_indent||token.tag==t_dedent {line=depth==1;continue;}
  if line {
   let spelling=text(source,token);
   if token.tag==t_kw_func||spelling=="try"||spelling=="catch"||spelling=="finally" {setup=false;}
   line=false;
  }
  if token.tag==t_kw_return {
   if setup||(index<tokens.len&&tokens[index].tag==t_l_bracket&&tokens[index].start==token.end) {return true;}
  }
 }
 return false;
}
fn loop_label(tree:const Tree&,id:Id)->bool,Symbol {
 let n=tree.node(id);
 if n.tag==a_for_stmt {return true,tree.extra.items[n.c+ast::for_label];}
 if n.tag==a_while_stmt {return true,n.c;}
 if n.tag==a_forever_stmt {return true,n.b;}
 if n.tag==a_while_let_stmt {return true,tree.extra.items[n.c+1];}
 return n.tag==a_range_stmt,0;
}
// Whether a `break` or `continue` among the nodes from `first` to `last`
// has its loop outside of them. A loop comes after its body in the tree.
fn leaves_loop(tree:const Tree&,first:Id,last:Id)->bool {
 for id in first..last {
  let jump=tree.node(id);
  if jump.tag!=a_break_stmt&&jump.tag!=a_continue_stmt {continue;}
  let at=tree.spans.items[id].start;
  var inside=false;
  for outer in id+1..last {
   let is_loop,label=loop_label(tree,outer);
   let span=tree.spans.items[outer];
   if is_loop&&(jump.a==0||jump.a==label)&&span.start<=at&&at<span.end {inside=true;break;}
  }
  if !inside {return true;}
 }
 return false;
}
// Put the thunk's own binding first in an installation's block.
fn bind_thunk(p:Parser&,tokens:const Token[:],install:Id,thunk:Id,start:u32) {
 let owner=p.tree.node(install);
 let first=collection_binding(p,tokens,p.tree.node(owner.a).a,add(p,tokens,a_name,thunk,0,0,start),start);
 var statements=ScratchIdBuffer {};
 statements.push(first);
 let count=p.tree.children(owner.b).len;
 for index in 0..count {statements.push(p.tree.children(owner.b)[index]);}
 let range=list(p,tokens,statements.items);
 statements.deinit();
 p.tree.nodes.items[owner.b].a=range.start;
 p.tree.nodes.items[owner.b].b=range.len;
}
fn ungrouped(p:Parser&,id:Id)->Id {
 var inside=id;
 while p.tree.node(inside).tag==a_group&&p.tree.node(inside).b==0 {inside=p.tree.node(inside).a;}
 return inside;
}
// The name of the handler that `value` installs, and the function it handles:
// `@handle h body`, or `(body.handle h).run ()` where `body` is a function.
fn installed_parts(p:Parser&,source:const u8[:],tokens:const Token[:],value:Id,start:u32)->Symbol,Id {
 let outer=p.tree.node(ungrouped(p,value));
 if outer.tag!=a_apply {return 0,0;}
 let callee=p.tree.node(outer.a);
 if callee.tag==a_apply {
  let op=p.tree.node(callee.a);
  let handler=p.tree.node(callee.b);
  if op.tag!=a_intrinsic||p.pool.get(op.a)!="@handle"||handler.tag!=a_name {return 0,0;}
  return handler.a,outer.b;
 }
 if callee.tag!=a_field_access||p.pool.get(callee.b)!="run"||p.tree.node(outer.b).tag!=a_unit {return 0,0;}
 let handled=p.tree.node(ungrouped(p,callee.a));
 if handled.tag!=a_apply||p.tree.node(handled.a).tag!=a_name||p.tree.node(handled.b).tag!=a_name {return 0,0;}
 let path=p.pool.get(p.tree.node(handled.a).a);
 if !path.ends_with(".handle") {return 0,0;}
 let name=path[..path.len-".handle".len];
 let sym=intern(p,tokens,name);
 if !is_function_parameter(p,sym) {return 0,0;}
 return p.tree.node(handled.b).a,add(p,tokens,a_name,sym,0,0,start);
}
fn immediate_handler(p:Parser&,source:const u8[:],tokens:const Token[:],let_:Id,use_:Id,tail:bool) {
 let decl=p.tree.node(let_);
 if decl.tag!=a_let_stmt {return;}
 let pattern=p.tree.node(decl.a);
 let record_=p.tree.node(decl.b);
 if pattern.tag!=a_pattern_name||record_.tag!=a_record||record_.c!=1 {return;}
 let field=p.tree.node(p.tree.extra.items[record_.b]);
 if field.tag!=a_field||p.pool.get(field.a)!="$handler.install" {return;}
 let extra_=p.tree.extra.items;
 if extra_[decl.c+2]!=0||extra_[decl.c+3]!=0 {return;}
 let call=p.tree.node(use_);
 if call.tag!=a_use_stmt||p.pool.get(pattern.a)=="_" {return;}
 let start=p.tree.spans.items[use_].start;
 let handler,body_=installed_parts(p,source,tokens,call.b,start);
 if handler==0||body_==0||handler!=pattern.a {return;}
 let body=p.tree.node(body_);
 if body.tag!=a_name||body.a==pattern.a {return;}
 for ch in p.pool.get(body.a) {if ch=='.' {return;}}
 if written_names(p,source,tokens,start,p.pool.get(pattern.a))!=1 {return;}
 if !tail&&leaves_early(p,source,tokens,p.tree.spans.items[let_].start,start) {return;}
 // The suites of the handler are not in the loop that is around it.
 if leaves_loop(p.tree,decl.a,let_) {return;}

 // Only the synthetic return belongs to the installation. Nested
 // operation functions and try/catch suites retain their return targets.
 // The thunk's name is local to the installation, so it goes inside the
 // block. The declaration keeps the thunk until then.
 let install=p.tree.node(field.b);
 let block_=p.tree.children(install.b);
 let exit=block_[block_.len-1];
 let thunk=collection_name(p,tokens,start);
 bind_thunk(p,tokens,field.b,thunk,start);
 if p.failure!=Error.none {return;}
 p.tree.nodes.items[decl.a].a=thunk;
 p.tree.nodes.items[let_].b=body_;
 p.tree.nodes.items[use_].b=install.b;
 p.tree.nodes.items[exit].tag=a_return_stmt;
}
recursive fn suite_body(p: Parser&,source: const u8[:],tokens: const Token[:],unwrap_expr: bool,keep_block: bool,adapter_binding: Id=0) -> Id,bool {
 if !enter(p,tokens) { return 0,false; }
 let start=expect(p,tokens,t_newline).start; expect(p,tokens,t_indent); var statements=ScratchIdBuffer {};  newlines(p,tokens);
 let saved_fn_params=save_scope_bindings(p);
 if adapter_binding!=0 { statements.push(adapter_binding); record_stmt_shadows(p,adapter_binding); }
 while p.failure==Error.none&&!at(p,tokens,t_dedent)&&!at(p,tokens,t_eof) {
  if at(p,tokens,t_kw_return) {
   let token=advance(p,tokens);
   let target=return_target(p,source,tokens,token.end,true);
   let binding,ret=return_parts(p,source,tokens,token.start,target);
   if binding!=0 {statements.push(binding); record_stmt_shadows(p,binding);}
   statements.push(ret);
  } else if at(p,tokens,t_kw_use) {
   let first,second=use_parts(p,source,tokens);
   statements.push(first);
   record_stmt_shadows(p,first);
   if second!=0 {statements.push(second); record_stmt_shadows(p,second);}
  } else {
   let before=statements.len;
   let last=statement(p,source,tokens,statements);
   statements.push(last);
   for i in before..statements.len { record_stmt_shadows(p,statements.items[i]); }
  }
  if p.failure!=Error.none { restore_scope_bindings(p,saved_fn_params); { p.depth--; } statements.deinit(); return 0,false; } if !at(p,tokens,t_newline)&&!at(p,tokens,t_dedent) { let err_id=fail(p,tokens,c_expected_token); restore_scope_bindings(p,saved_fn_params); { p.depth--; } statements.deinit(); return err_id,false; } newlines(p,tokens); }
 expect(p,tokens,t_dedent);
 restore_scope_bindings(p,saved_fn_params);
 if unwrap_expr&&p.failure==Error.none&&statements.len==1 {
  let only=statements.items[0]; let only_tag=p.tree.node(only).tag;
  if !is_statement_tag(only_tag)&&(!keep_block||only_tag!=a_block) { { p.depth--; } statements.deinit(); return only,false; }
 }
 if p.failure==Error.none {immediate_handlers(p,source,tokens,statements.items);}
 let block_id: Id = list_node(p,tokens,a_block,statements.items,start); { p.depth--; } statements.deinit(); return block_id,true;
}
recursive fn suite(p: Parser&,source: const u8[:],tokens: const Token[:]) -> Id { let node,ignored=suite_body(p,source,tokens,false,false); return node; }
fn has_trailing_colon_on_line(p: const Parser&,tokens: const Token[:]) -> bool {
 var i=p.index+1; var nesting=0;
 while i<tokens.len {
  let t=tokens[i].tag;
  if nesting==0&&(t==t_newline||t==t_dedent||t==t_eof) { return false; }
  if nesting==0&&t==t_colon { return true; }
  if t==t_l_paren||t==t_l_bracket||t==t_l_brace { nesting++; }
  if (t==t_r_paren||t==t_r_bracket||t==t_r_brace)&&nesting!=0 { nesting--; }
  i++;
 }
 return false;
}
recursive fn inline_or_suite(p: Parser&,source: const u8[:],tokens: const Token[:]) -> Id {
 if at(p,tokens,t_newline) { return suite(p,source,tokens); }
 let start=current(p,tokens).start;
 if at(p,tokens,t_kw_use) {
  let first,second=use_parts(p,source,tokens);
  if second!=0 { return list_node(p,tokens,a_block,[first,second],start); }
  return list_node(p,tokens,a_block,[first],start);
 }
 return single_statement(p,source,tokens,start);
}
recursive fn single_statement(p:Parser&,source:const u8[:],tokens:const Token[:],start:u32)->Id {
 var statements=ScratchIdBuffer {};
 let last=statement(p,source,tokens,statements);
 statements.push(last);
 let body=list_node(p,tokens,a_block,statements.items,start);
 statements.deinit();
 return body;
}
recursive fn use_parts(p: Parser&,source: const u8[:],tokens: const Token[:]) -> Id,Id {
 let start=expect(p,tokens,t_kw_use).start;
 let use_kind=use_binding_kind(p,tokens);
 if at(p,tokens,t_type_identifier)&&use_kind!=0 { return identifier_syntax(p,tokens),0; }
 if (at(p,tokens,t_kw_true)||at(p,tokens,t_kw_false))&&use_kind==2 { return identifier_syntax(p,tokens),0; }
 if at(p,tokens,t_identifier)&&use_kind!=0 {
  let name=lower_identifier(p,source,tokens);
  var annotation: Id=0;
  if eat(p,tokens,t_colon) { annotation=type_expression(p,source,tokens); }
  let is_lazy=use_kind==2;
  expect(p,tokens,if is_lazy {t_left_tilde} else {t_left_arrow});
  let value=expression(p,source,tokens);
  let tag=if is_lazy {a_lazy_use_stmt} else {a_use_stmt};
  return add(p,tokens,tag,name,adapted_use(p,tokens,value,start),annotation,start),0;
 }
 if use_pattern_arrow_ahead(p,tokens) {
  let pat_start=current(p,tokens).start;
  let pat=pattern(p,source,tokens);
  var annotation: Id=0;
  if eat(p,tokens,t_colon) { annotation=type_expression(p,source,tokens); }
  expect(p,tokens,t_left_arrow);
  let value=expression(p,source,tokens);
  if p.failure!=Error.none { return 0,0; }
  let tmp=collection_name(p,tokens,start);
  let use_node=add(p,tokens,a_use_stmt,tmp,adapted_use(p,tokens,value,start),annotation,start);
  let tmp_ref=add(p,tokens,a_name,tmp,0,0,start);
  let let_node=add(p,tokens,a_let_stmt,pat,tmp_ref,extra(p,tokens,[0 as Id,0 as u32,0 as u32,0 as Id,0 as Id]),pat_start);
  return use_node,let_node;
 }
 if eat(p,tokens,t_left_tilde) {
  let value=expression(p,source,tokens);
  return add(p,tokens,a_lazy_use_stmt,0,adapted_use(p,tokens,value,start),0,start),0;
 }
 let value=expression(p,source,tokens);
 return add(p,tokens,a_use_stmt,0,adapted_use(p,tokens,value,start),0,start),0;
}
// Tuple field slots lower to hidden pattern bindings followed by ordinary
// updates. No target is written until the entire right side is evaluated.
fn tuple_path(p:const Parser&,slot:Id,path:u32[:])->i64 {
 var cursor=slot;
 var count:i64=0;
 while p.tree.node(cursor).tag==a_field_access {
  if count+1>=path.len {return 0;}
  path[count]=p.tree.node(cursor).b;
  count++;
  cursor=p.tree.node(cursor).a;
 }
 let root=p.tree.node(cursor);
 if root.tag!=a_name && root.tag!=a_pattern_name {return 0;}
 path[count]=root.a;
 return count+1;
}
fn disjoint_slots(p:const Parser&,left:Id,right:Id)->bool {
 var a:u32[9]=[0;9]; var b:u32[9]=[0;9];
 var i=tuple_path(p,left,a[..]); var j=tuple_path(p,right,b[..]);
 while i>0 && j>0 {
  i--; j--;
  if a[i]!=b[j] {return true;}
 }
 return false;
}
fn field_rebind(p:Parser&,tokens:const Token[:],start:u32,slots:Id[:],value:Id,prior:ScratchIdBuffer&)->Id {
 var fields:i64=0;
 var overlap:Id=0;
 for slot,i in slots {
  let n=p.tree.node(slot);
  if n.tag==a_rebind_let || (n.tag==a_pattern_name && p.pool.get(n.a)=="_") {continue;}
  for previous in slots[..i] {
   let other=p.tree.node(previous);
   if other.tag==a_rebind_let {continue;}
   if (n.tag==a_field_access || other.tag==a_field_access) && !disjoint_slots(p,previous,slot) {overlap=slot;}
  }
  if n.tag==a_field_access {fields++;}
 }
 var writes=ScratchIdBuffer {};
 for &slot in slots {
  if p.tree.node(slot).tag!=a_field_access {continue;}
  let pos=p.tree.span(slot).start;
  let name=collection_name(p,tokens,pos);
  let pat=add(p,tokens,a_pattern_name,name,0,0,pos);
  let ref_id=add(p,tokens,a_name,name,0,0,pos);
  writes.push(add(p,tokens,a_rebind_stmt,slot,ref_id,0,pos));
  // Keep the original place for checking the root and binding self. The
  // read and write resolve independently, even when their types differ.
  var path:u32[9]=[0;9];
  var i=tuple_path(p,slot,path[..])-1;
  var read=add(p,tokens,a_name,path[i],0,0,pos);
  while i>0 {
   i--;
   read=add(p,tokens,a_field_access,read,path[i],0,pos);
  }
  slot=add(p,tokens,a_rebind_let,pat,read,0,pos);
 }
 let pat=list_node(p,tokens,a_pattern_product,slots,start);
 if overlap!=0 {p.tree.nodes.items[pat].c=overlap;}
 var last=add(p,tokens,a_rebind_stmt,pat,value,fields as u32,start);
 for write in writes.items {prior.push(last);last=write;}
 writes.deinit();
 return last;
}
// A statement may yield directly or pass its emitter to a named callee.
// An expression never inherits the surrounding producer's destination.
fn yield_ahead(p: Parser&,source: const u8[:],tokens: const Token[:]) -> bool {
 if p.producer.step==0 || !at(p,tokens,t_identifier) {return false;}
 if word(p,source,tokens,"yield") {return true;}
 var i=p.index+1;
 while i+1<tokens.len && tokens[i].tag==t_dot && tokens[i].start==tokens[i-1].end && tokens[i+1].tag==t_identifier {i+=2;}
 return i<tokens.len && tokens[i].tag==t_identifier && text(source,tokens[i])=="yield";
}
fn yield_destination(p: Parser&,source: const u8[:],tokens: const Token[:]) -> ProducerScope {
 let token=expect(p,tokens,t_identifier);
 if text(source,token)!="yield" {fail(p,tokens,c_unexpected_token);return ProducerScope {};}
 var dest=p.producer;
 let label=producer_label(p,source,tokens,token.end);
 while label!=0 && dest.label!=label {
  if dest.parent==0 {fail(p,tokens,c_unexpected_token);return ProducerScope {};}
  let base=dest.parent-1;
  let data=p.tree.extra.items;
  dest=ProducerScope {data[base],data[base+1],data[base+2],data[base+3],data[base+4]};
 }
 return dest;
}

fn scoped_builder_ahead(p: Parser&,source: const u8[:],tokens: const Token[:]) -> bool {
 if !at(p,tokens,t_kw_produce) {return false;}
 var i: i64=1;
 if peek(p,tokens,1)==t_l_bracket && tokens[p.index+1].start==current(p,tokens).end {
  if peek(p,tokens,2)!=t_identifier || peek(p,tokens,3)!=t_r_bracket {return false;}
  i=4;
 }
 return peek(p,tokens,i)==t_identifier && text(source,tokens[p.index+i])=="scoped" && peek(p,tokens,i+1)!=t_colon;
}

// let result = produce[name] scoped descriptor:
//   ...
// Bind the seed, consumer and finalizer once. The single-entry loop gives
// this builder a local join for exhaustion, return () and its own stop.
// An outer stop bypasses this join, including the finalizer. A push loop
// inside the body already knows how to forward a labeled break or return.
recursive fn scoped_builder(p: Parser&,source: const u8[:],tokens: const Token[:],prior: ScratchIdBuffer&) -> Id {
 let token=advance(p,tokens);
 let start=token.start;
 let label=producer_label(p,source,tokens,token.end);
 advance(p,tokens); // scoped
 let builder=application(p,source,tokens,false);
 expect(p,tokens,t_colon);
 if p.failure!=Error.none {return 0;}
 let seed=collection_name(p,tokens,start);
 let step=collection_name(p,tokens,start);
 let finish=collection_name(p,tokens,start);
 let state=collection_name(p,tokens,start);
 let exit_label=collection_name(p,tokens,start);
 let pat=push_value(p,tokens,[seed,step,finish],start,true);
 prior.push(push_let(p,tokens,pat,builder,start));
 prior.push(producer_seed(p,tokens,"",seed,state,start));
 let saved=p.producer;
 var parent: u32=0;
 if saved.step!=0 {parent=extra(p,tokens,[saved.label,saved.step,saved.state,saved.exit_label,saved.parent])+1;}
 let returns=p.returns;
 let join=p.scoped_join;
 p.scoped_join=true;
 p.returns=ReturnScope {builder_in_do:returns.explicit_do||returns.builder_in_do};
 p.producer=ProducerScope {label,step,state,exit_label,parent};
 let block_=suite(p,source,tokens);
 p.producer=saved;
 p.scoped_join=join;
 p.returns=returns;
 if p.failure!=Error.none {return 0;}
 var stmts=ScratchIdBuffer {};
 for child in p.tree.children(block_) {stmts.push(child);}
 if stmts.len==0 || p.tree.node(stmts.items[stmts.len-1]).tag!=a_break_stmt {
  stmts.push(add(p,tokens,a_break_stmt,exit_label,0,0,start));
 }
 let loop_body=list_node(p,tokens,a_block,stmts.items,start);
 stmts.deinit();
 prior.push(add(p,tokens,a_forever_stmt,loop_body,exit_label,0,start));
 let callee=add(p,tokens,a_name,finish,0,0,start);
 let result=add(p,tokens,a_name,state,0,0,start);
 let acc=add(p,tokens,a_field_access,result,intern(p,tokens,"value"),0,start);
 return add(p,tokens,a_apply,callee,acc,0,start);
}

recursive fn statement(p: Parser&,source: const u8[:],tokens: const Token[:],prior:ScratchIdBuffer&) -> Id {
 if p.failure!=Error.none { return 0; } let start=current(p,tokens).start;
 if word(p,source,tokens,"abort")&&peek(p,tokens,1)!=t_colon_equal {
  advance(p,tokens);
  let payload=expression(p,source,tokens);
  let op=add(p,tokens,a_name,intern(p,tokens,"Abort.signal"),0,0,start);
  let call=add(p,tokens,a_apply,op,payload,0,start);
  prior.push(add(p,tokens,a_use_stmt,0,call,0,start));
  let stop=collection_intrinsic(p,tokens,"$abort",[add(p,tokens,a_unit,0,0,0,start)],start);
  let ret=if p.returns.local_result {a_return_stmt} else {a_function_return_stmt};
  return add(p,tokens,ret,stop,0,0,start);
 }
 if named_function_ahead(p,tokens) {return local_function_declaration(p,source,tokens);}
 if yield_ahead(p,source,tokens) {
  let direct=word(p,source,tokens,"yield");
  var helper: Id=0;
  if !direct {
   helper=postfix(p,source,tokens);
   if p.failure!=Error.none {return 0;}
  }
  let dest=yield_destination(p,source,tokens);
  if p.failure!=Error.none {return 0;}
  var item: Id=0;
  if direct {item=expression(p,source,tokens);}
  else {helper=application_tail(p,source,tokens,false,start,helper);}
  if p.failure!=Error.none {return 0;}
  let outcome=collection_name(p,tokens,start);
  let emit,update,stop=emit_step(p,tokens,dest.step,dest.state,outcome,item,start,dest.exit_label,helper);
  prior.push(emit);
  prior.push(update);
  return stop;
 }
 if eat(p,tokens,t_kw_let) {
  if string_pattern_ahead(p,tokens) {
   let pat,seg_list=string_pattern(p,source,tokens);
   expect(p,tokens,t_equal);
   let marked=at(p,tokens,t_kw_use);
   let value=matched_subject(p,source,tokens,seg_list,start);
   var fallback: Id=0;
   if marked || at(p,tokens,t_kw_else) { expect(p,tokens,t_kw_else); expect(p,tokens,t_colon); fallback=inline_or_suite(p,source,tokens); }
   return add(p,tokens,a_let_stmt,pat,value,extra(p,tokens,[0 as Id,0 as u32,0 as u32,fallback,0 as Id]),start);
  }
  let pat=pattern(p,source,tokens); var annotation: Id=0; if eat(p,tokens,t_colon) { annotation=type_expression(p,source,tokens); } let constraints=where_clause(p,source,tokens); expect(p,tokens,t_equal);
  var value: Id=0;
  // Without an `else`, `use pattern <- value` is the way to write this.
  let marked=at(p,tokens,t_kw_use);
  if marked {
   value=subject(p,source,tokens);
  } else if scoped_builder_ahead(p,source,tokens) {
   value=scoped_builder(p,source,tokens,prior);
  } else {value=binding_value(p,source,tokens,annotation);}
  var fallback: Id=0;
  if marked || at(p,tokens,t_kw_else) { expect(p,tokens,t_kw_else); expect(p,tokens,t_colon); fallback=inline_or_suite(p,source,tokens); } return add(p,tokens,a_let_stmt,pat,value,extra(p,tokens,[annotation,constraints.predicates.start,constraints.predicates.len,fallback,constraints.node]),start);
 }
 if at(p,tokens,t_kw_return) {
  let token=advance(p,tokens);
  let target=return_target(p,source,tokens,token.end,true);
  let binding,ret=return_parts(p,source,tokens,start,target);
  // A block around both would be a result scope of its own.
  if binding!=0 {prior.push(binding);}
  return ret;
 }
 if at(p,tokens,t_kw_break) {
  let token=advance(p,tokens);
  let target=return_target(p,source,tokens,token.end);
  if target!=0 || at(p,tokens,t_newline)||at(p,tokens,t_dedent)||at(p,tokens,t_eof) {
   // A private join is not a user loop.
   if p.scoped_join && target==0 {return fail(p,tokens,c_unexpected_token);}
   return add(p,tokens,a_break_stmt,target,0,0,start);
  }
  return fail(p,tokens,c_break_value);
 }
 if at(p,tokens,t_kw_continue) {
  let token=advance(p,tokens);
  let target=return_target(p,source,tokens,token.end);
  // A bare continue must never re-enter the synthetic builder loop.
  if p.scoped_join && target==0 {return fail(p,tokens,c_unexpected_token);}
  return add(p,tokens,a_continue_stmt,target,0,0,start);
 }
 if at(p,tokens,t_kw_if) { return if_statement(p,source,tokens); }
 // Only statement arms carry the producer's accumulator back out. The
 // scrutinee, guards and expression-valued arms still go through expression.
 if at(p,tokens,t_kw_case) {
  if !enter(p,tokens) {return 0;}
  let value=case_expression(p,source,tokens,true);
  p.depth--;
  return value;
 }
 if at(p,tokens,t_kw_for)||at(p,tokens,t_kw_while) {
  let join=p.scoped_join;
  p.scoped_join=false;
  let loop_=if at(p,tokens,t_kw_for) {for_statement(p,source,tokens)} else {while_statement(p,source,tokens)};
  p.scoped_join=join;
  return loop_;
 }
 if handler_statement_ahead(p,source,tokens) { return handler_statement(p,source,tokens); }
 if at(p,tokens,t_hash)&&text(source,current(p,tokens))=="#" {
  if peek(p,tokens,1)==t_kw_for { return comptime_for(p,source,tokens,false); }
  if peek(p,tokens,1)==t_kw_if { return comptime_if_statement(p,source,tokens); }
 }
 if at(p,tokens,t_kw_use) {
  let first,second=use_parts(p,source,tokens);
  if second!=0 { return list_node(p,tokens,a_block,[first,second],start); }
  return first;
 }
 let assignment=assignment_operator(p,tokens);
 if assignment==t_colon_equal {
  if at(p,tokens,t_type_identifier)||at(p,tokens,t_kw_true)||at(p,tokens,t_kw_false) { return identifier_syntax(p,tokens); }
  if at(p,tokens,t_identifier) { let target=place(p,source,tokens,start); if p.failure!=Error.none { return 0; } expect(p,tokens,t_colon_equal); let value=expression(p,source,tokens); return add(p,tokens,a_rebind_stmt,target,value,0,start); }
  if eat(p,tokens,t_l_paren) {
   var targets=ScratchIdBuffer {};
   var tuple=false;
   while p.failure==Error.none&&!at(p,tokens,t_r_paren) {
    let item_start=current(p,tokens).start;
    if eat(p,tokens,t_kw_let) {
     let pat=pattern(p,source,tokens);
     if p.failure!=Error.none { targets.deinit(); return 0; }
     targets.push(add(p,tokens,a_rebind_let,pat,0,0,item_start));
    } else {
     if at(p,tokens,t_type_identifier)||at(p,tokens,t_kw_true)||at(p,tokens,t_kw_false) { targets.deinit(); return identifier_syntax(p,tokens); }
     if peek(p,tokens,1)==t_dot {
      let target=place(p,source,tokens,item_start);
      var path:u32[9]=[0;9];
      if p.failure!=Error.none || tuple_path(p,target,path[..])<2 {targets.deinit();return fail(p,tokens,c_expected_token);}
      targets.push(target);
     } else {
      let name=lower_identifier(p,source,tokens);
      if p.failure!=Error.none { targets.deinit(); return 0; }
      targets.push(add(p,tokens,a_pattern_name,name,0,0,item_start));
     }
    }
    if !eat(p,tokens,t_comma) { break; }
    tuple=true;
   }
   expect(p,tokens,t_r_paren);
   if p.failure!=Error.none { targets.deinit(); return 0; }
   if !tuple||targets.len<2 { targets.deinit(); return fail(p,tokens,c_expected_token); }
   var fields=false;
   for slot in targets.items {if p.tree.node(slot).tag==a_field_access {fields=true;}}
   if !fields {
    let target=list_node(p,tokens,a_pattern_product,targets.items,start);
    targets.deinit();
    if p.failure!=Error.none { return 0; }
    expect(p,tokens,t_colon_equal);
    let value=expression(p,source,tokens);
    return add(p,tokens,a_rebind_stmt,target,value,0,start);
   }
   expect(p,tokens,t_colon_equal);
   let value=expression(p,source,tokens);
   if p.failure!=Error.none {targets.deinit();return 0;}
   let last=field_rebind(p,tokens,start,targets.items,value,prior);
   targets.deinit();
   return last;
  }
 }
 return expression(p,source,tokens);
}
recursive fn local_function_declaration(p:Parser&,source:const u8[:],tokens:const Token[:])->Id {
 let declaration_id=declaration(p,source,tokens,false,false,false);if p.failure!=Error.none {return 0;}
 if p.tree.node(declaration_id).tag!=a_value_decl||!p.tree.value_decl(declaration_id).function_declaration {return fail(p,tokens,c_expected_token);}return declaration_id;
}
fn named_function_ahead(p:Parser&,tokens:const Token[:])->bool {
 if !at(p,tokens,t_kw_func) {return false;}
 if peek(p,tokens,1)==t_l_paren&&operator_name_tag(peek(p,tokens,2))&&peek(p,tokens,3)==t_r_paren {return true;}
 if peek(p,tokens,1)!=t_identifier {return false;}
 return peek(p,tokens,2)==t_identifier||peek(p,tokens,2)==t_l_paren;
}
fn use_binding_kind(p: Parser&,tokens: const Token[:]) -> u8 {
 let next=peek(p,tokens,1);
 if next==t_left_arrow { return 1; }
 if next==t_left_tilde { return 2; }
 if next!=t_colon { return 0; }
 var nesting=0; var i=p.index+2;
 while i<tokens.len {
  let tag=tokens[i].tag;
  if nesting==0 {
   if tag==t_left_arrow { return 1; }
   if tag==t_left_tilde { return 2; }
   if tag==t_newline||tag==t_dedent||tag==t_eof { return 0; }
  }
  if tag==t_l_paren||tag==t_l_bracket||tag==t_l_brace { nesting++; } else if (tag==t_r_paren||tag==t_r_bracket||tag==t_r_brace)&&nesting!=0 { nesting--; } i++;
 }
 return 0;
}
fn use_pattern_arrow_ahead(p: Parser&,tokens: const Token[:]) -> bool {
 if p.index>=tokens.len { return false; }
 let first=tokens[p.index].tag;
 if first==t_left_arrow||first==t_left_tilde { return false; }
 var nesting=0; var i=p.index;
 while i<tokens.len {
  let tag=tokens[i].tag;
  if nesting==0 {
   if tag==t_left_arrow { return true; }
   if tag==t_newline||tag==t_dedent||tag==t_eof||tag==t_fat_arrow||tag==t_equal||tag==t_colon_equal||tag==t_kw_use||tag==t_kw_let||tag==t_kw_func||tag==t_kw_do||tag==t_kw_produce||tag==t_kw_case||tag==t_kw_if||tag==t_kw_for||tag==t_kw_while { return false; }
  }
  if tag==t_l_paren||tag==t_l_bracket||tag==t_l_brace { nesting++; } else if (tag==t_r_paren||tag==t_r_bracket||tag==t_r_brace)&&nesting!=0 { nesting--; } i++;
 }
 return false;
}
// The target of `:=`: a name followed by field and index steps.
recursive fn place(p: Parser&,source: const u8[:],tokens: const Token[:],start: u32) -> Id {
 var target: Id=0; if at(p,tokens,t_identifier) { let name=lower_identifier(p,source,tokens); target=add(p,tokens,a_name,name,0,0,start); } else { target=atom(p,source,tokens); }
 while p.failure==Error.none&&(at(p,tokens,t_dot)||at(p,tokens,t_l_bracket)) {
  if at(p,tokens,t_dot) { let dot=advance(p,tokens);
   if eat(p,tokens,t_l_paren) {
    let binder=lower_identifier(p,source,tokens);
    expect(p,tokens,t_r_paren);
    target=add(p,tokens,a_comptime_project,target,binder,0,start);
    continue;
   }
   let member=member_identifier(p,source,tokens); target=add(p,tokens,a_field_access,target,member,0,start); if p.failure!=Error.none { return 0; } p.tree.operator_origins.push(ast::OperatorOrigin {node:target,span:Span {dot.start,dot.end},member:member}); }
  else { advance(p,tokens); let index=expression(p,source,tokens); expect(p,tokens,t_r_bracket); target=add(p,tokens,a_index_access,target,index,0,start); }
 }
 return target;
}
// Classify before allocating a target. An ordinary call such as f [a, b]
// must not speculatively parse the argument as an index. A top-level `:=`
// on the statement's line rebinds; the end-of-file tag stands for none.
fn assignment_operator(p: Parser&,tokens: const Token[:]) -> token::Tag {
 var nesting=0; var i=p.index;
 while i<tokens.len {
  let tag=tokens[i].tag; if nesting==0 { if tag==t_colon_equal { return tag; } if tag==t_newline||tag==t_dedent||tag==t_eof||tag==t_comma||tag==t_r_brace||tag==t_r_paren||tag==t_r_bracket { return t_eof; } }
  if tag==t_l_paren||tag==t_l_bracket||tag==t_l_brace { nesting++; } else if (tag==t_r_paren||tag==t_r_bracket||tag==t_r_brace)&&nesting!=0 { nesting--; } i++;
 }
 return t_eof;
}
// A handler value owns an installation function. Its argument is the handled
// thunk. Keep the operation record local so each call gets fresh state and
// the ordinary scoped-handler checks protect the captured bindings.
fn handler_value_ahead(p: Parser&,source: const u8[:],tokens: const Token[:]) -> bool {
 return at(p,tokens,t_identifier)&&word(p,source,tokens,"handler")&&
  (peek(p,tokens,1)==t_colon||(peek(p,tokens,1)==t_identifier&&peek(p,tokens,2)==t_colon));
}
recursive fn binding_value(p: Parser&,source: const u8[:],tokens: const Token[:],annotation: Id&) -> Id {
 if !handler_value_ahead(p,source,tokens) {return expression(p,source,tokens);}
 if annotation==0 {return fail(p,tokens,c_expected_type);}
 let effect_type=annotation;
 annotation=0;
 let start=advance(p,tokens).start;
 var run: Symbol=0;
 if at(p,tokens,t_identifier) {run=lower_identifier(p,source,tokens);}
 expect(p,tokens,t_colon);
 expect(p,tokens,t_newline);
 expect(p,tokens,t_indent);
 newlines(p,tokens);
 let saved=p.returns;
 let producer=p.producer;
 let adapter=p.use_adapter;
 p.returns=ReturnScope {};
 p.producer=ProducerScope {};
 p.use_adapter=0;
 var statements=ScratchIdBuffer {};
 var fields=ScratchIdBuffer {};
 let result=installation(p,source,tokens,start,effect_type,run,statements,fields);
 fields.deinit();
 statements.deinit();
 p.returns=saved;
 p.producer=producer;
 p.use_adapter=adapter;
 return result;
}
fn handler_run_error(p:Parser&,id:Id)->Id {
 let span=p.tree.span(id);
 p.tree.diagnostics.push(ast::Diagnostic{code:ast::code_handler_run,start:span.start,end:span.end,has_declaration_origin:true,declaration_origin:p.declaration_origin});
 p.failure=Error.syntax;
 return 0;
}
fn invokes_run(p:Parser&,id:Id,run:Symbol)->bool {
 let stmt=p.tree.node(id);
 if stmt.tag!=a_use_stmt {return false;}
 let call=p.tree.node(stmt.b);
 return call.tag==a_apply&&p.tree.node(call.a).tag==a_name&&p.tree.node(call.a).a==run&&p.tree.node(call.b).tag==a_unit;
}
recursive fn installation(p: Parser&,source: const u8[:],tokens: const Token[:],start: u32,effect_type: Id,run: Symbol,statements: ScratchIdBuffer&,fields: ScratchIdBuffer&) -> Id {
 let thunk=collection_name(p,tokens,start);
 let local=collection_name(p,tokens,start);
 let param=add(p,tokens,a_parameter,thunk,0,extra(p,tokens,[0 as u32,0,0,0]),start);
 let saved_fn_params=save_scope_bindings(p);
 while p.failure==Error.none&&at(p,tokens,t_kw_let) {
  let before=statements.len;
  let binding=statement(p,source,tokens,statements);
  statements.push(binding);
  for i in before..statements.len { record_stmt_shadows(p,statements.items[i]); }
  newlines(p,tokens);
 }
 while p.failure==Error.none&&at(p,tokens,t_kw_func) {
  let point=advance(p,tokens).start;
  let name=lower_identifier(p,source,tokens);
  var constraints=Where {};
  let arm=lambda_tail(p,source,tokens,point,false,constraints);
  fields.push(add(p,tokens,a_field,name,arm,0,point));
  newlines(p,tokens);
 }
 let ops=list(p,tokens,fields.items);
 let record_=add(p,tokens,a_record,0,ops.start,ops.len,start);
 let handler=add(p,tokens,a_handler_stmt,local,effect_type,record_,start);
 var body:Id=0;
 var recovery:Id=0;
 var problem:Symbol=0;
 var cleanup:Id=0;
 p.returns=ReturnScope {local_result:true};
 if run!=0 {
  if !word(p,source,tokens,"try") {restore_scope_bindings(p,saved_fn_params); return fail(p,tokens,c_expected_token);}
  advance(p,tokens);
  expect(p,tokens,t_colon);
  let before_try=save_scope_bindings(p);
  push_scope_binding(p,run,false);
  body=suite(p,source,tokens);
  restore_scope_bindings(p,before_try);
  newlines(p,tokens);
 }
 if word(p,source,tokens,"catch") {
  advance(p,tokens);
  problem=lower_identifier(p,source,tokens);
  expect(p,tokens,t_colon);
  let before_catch=save_scope_bindings(p);
  push_scope_binding(p,problem,false);
  recovery=suite(p,source,tokens);
  restore_scope_bindings(p,before_catch);
  newlines(p,tokens);
 }
 if word(p,source,tokens,"finally") {
  advance(p,tokens);
  expect(p,tokens,t_colon);
  cleanup=suite(p,source,tokens);
  newlines(p,tokens);
 }
 restore_scope_bindings(p,saved_fn_params);
 expect(p,tokens,t_dedent);
 if p.failure!=Error.none {return 0;}
 let original=add(p,tokens,a_name,local,0,0,start);
 let handle=collection_intrinsic(p,tokens,"@handle",[original,add(p,tokens,a_name,thunk,0,0,start)],start);
 // Install once, before the result is in scope. The run binder is
 // syntactic so it cannot be stored, returned or invoked a second time.
 let begin=statements.len;
 statements.push(handler);
 if body==0 {
  let result=collection_name(p,tokens,start);
  statements.push(add(p,tokens,a_use_stmt,result,handle,0,start));
  statements.push(add(p,tokens,a_return_stmt,add(p,tokens,a_name,result,0,0,start),0,0,start));
 } else {
  let children=p.tree.children(body);
  if children.len==0 {return handler_run_error(p,body);}
  if !invokes_run(p,children[0],run) {return handler_run_error(p,children[0]);}
  for child in children[1..] {
   if invokes_run(p,child,run) {return handler_run_error(p,child);}
  }
  p.tree.nodes.items[children[0]].b=handle;
  statements.append(children);
 }
 var outcome=list_node(p,tokens,a_block,statements.items[begin..],start);
 statements.resize(begin);
 if recovery!=0 {
  let failure=collection_name(p,tokens,start);
  let none=add(p,tokens,a_constructor_ref,intern(p,tokens,"Nothing"),0,0,start);
  statements.push(collection_binding(p,tokens,failure,none,start));
  let catcher=intern(p,tokens,str("$abort.receiver.",p.collection_names));
  statements.push(abort_receiver(p,tokens,catcher,failure,start));
  let receiver=add(p,tokens,a_name,catcher,0,0,start);
  let protected=collection_intrinsic(p,tokens,"$handleBlock",[receiver,outcome],start);
  let attempt=collection_intrinsic(p,tokens,"$capture",[protected],start);
  let answer=install_name(p,tokens,start);
  let invoke=add(p,tokens,a_use_stmt,answer,attempt,0,start);
  let bind=add(p,tokens,a_pattern_name,problem,0,0,start);
  let just=add(p,tokens,a_pattern_constructor,intern(p,tokens,"Just"),bind,0,start);
  let slot=add(p,tokens,a_name,failure,0,0,start);
  let recovered=install_name(p,tokens,start);
  let recover=add(p,tokens,a_use_stmt,recovered,recovery,0,start);
  let exit=add(p,tokens,a_return_stmt,add(p,tokens,a_name,recovered,0,0,start),0,0,start);
  let on_error=list_node(p,tokens,a_block,[recover,exit],start);
  let check=add(p,tokens,a_if_let_stmt,just,slot,extra(p,tokens,[on_error,0 as u32]),start);
  let success=add(p,tokens,a_return_stmt,add(p,tokens,a_name,answer,0,0,start),0,0,start);
  outcome=list_node(p,tokens,a_block,[invoke,check,success],start);
 }
 let result=install_name(p,tokens,start);
 var completed=outcome;
 if cleanup!=0 {
  let pair=list_node(p,tokens,a_product,[outcome,cleanup],start);
  completed=collection_intrinsic(p,tokens,"$ensure",[pair],start);
 }
 statements.push(add(p,tokens,a_use_stmt,result,completed,0,start));
 statements.push(add(p,tokens,a_function_return_stmt,add(p,tokens,a_name,result,0,0,start),0,0,start));
 let block_=list_node(p,tokens,a_block,statements.items,start);
 let install=add(p,tokens,a_lambda,param,block_,0,start);
 let field=add(p,tokens,a_field,intern(p,tokens,"$handler.install"),install,0,start);
 let range=list(p,tokens,[field]);
 return add(p,tokens,a_record,0,range.start,range.len,start);
}
// The ordinary effect checker relates the abort payload, the recovery
// binding and any enclosing effect row. Only control transfer is special.
fn abort_receiver(p:Parser&,tokens:const Token[:],name:Symbol,slot:Symbol,start:u32)->Id {
 let payload=collection_name(p,tokens,start);
 let variable=intern(p,tokens,str("error$",p.collection_names));
 let family=add(p,tokens,a_type_name,intern(p,tokens,"Abort"),0,0,start);
 let ty=add(p,tokens,a_type_apply,family,add(p,tokens,a_type_name,variable,0,0,start),0,start);
 let param=add(p,tokens,a_parameter,payload,0,extra(p,tokens,[0 as u32,0,0,0]),start);
 let just=add(p,tokens,a_constructor_ref,intern(p,tokens,"Just"),0,0,start);
 let value=add(p,tokens,a_apply,just,add(p,tokens,a_name,payload,0,0,start),0,start);
 let save=add(p,tokens,a_rebind_stmt,add(p,tokens,a_name,slot,0,0,start),value,0,start);
 let arm=add(p,tokens,a_lambda,param,list_node(p,tokens,a_block,[save],start),0,start);
 let field=add(p,tokens,a_field,intern(p,tokens,"raise"),arm,0,start);
 let range=list(p,tokens,[field]);
 let record_=add(p,tokens,a_record,0,range.start,range.len,start);
 return add(p,tokens,a_handler_stmt,name,ty,record_,start);
}
fn handler_statement_ahead(p: Parser&,source: const u8[:],tokens: const Token[:]) -> bool {
 if !at(p,tokens,t_identifier)||text(source,current(p,tokens))!="handler" { return false; }
 if peek(p,tokens,1)!=t_identifier||peek(p,tokens,2)!=t_colon { return false; }
 var nesting=0; var i=p.index+3;
 while i<tokens.len {
  let tag=tokens[i].tag;
  if nesting==0 {
   if tag==t_fat_arrow { return true; }
   if tag==t_newline||tag==t_dedent||tag==t_eof { return false; }
  }
  if tag==t_l_paren||tag==t_l_bracket||tag==t_l_brace { nesting++; }
  else if (tag==t_r_paren||tag==t_r_bracket||tag==t_r_brace)&&nesting!=0 { nesting--; }
  i++;
 }
 return false;
}
fn handler_single_arm_ahead(p: Parser&,tokens: const Token[:]) -> bool {
 if at(p,tokens,t_l_paren) { return true; }
 if at(p,tokens,t_identifier) {
  let next=peek(p,tokens,1);
  if next==t_fat_arrow||next==t_arrow||next==t_colon { return true; }
 }
 return false;
}
recursive fn handler_statement(p: Parser&,source: const u8[:],tokens: const Token[:]) -> Id {
 let start=advance(p,tokens).start;
 let name=lower_identifier(p,source,tokens);
 expect(p,tokens,t_colon);
 let effect_type=type_application(p,source,tokens);
 expect(p,tokens,t_fat_arrow);
 if p.failure!=Error.none { return 0; }
 var body: Id=0;
 if at(p,tokens,t_newline)&&peek(p,tokens,1)==t_indent {
  let body_start=advance(p,tokens).start;
  expect(p,tokens,t_indent);
  newlines(p,tokens);
  if p.failure==Error.none&&at(p,tokens,t_kw_func) {
   body=lambda(p,source,tokens);
   newlines(p,tokens);
   expect(p,tokens,t_dedent);
  } else if p.failure==Error.none&&handler_single_arm_ahead(p,tokens) {
   let arm_start=current(p,tokens).start;
   var empty_where=Where {};
   body=lambda_tail(p,source,tokens,arm_start,false,empty_where);
   newlines(p,tokens);
   expect(p,tokens,t_dedent);
  } else {
   var fields=ScratchIdBuffer {};
   while p.failure==Error.none&&!at(p,tokens,t_dedent)&&!at(p,tokens,t_eof) {
    let arm_start=current(p,tokens).start;
    let op_name=lower_identifier(p,source,tokens);
    var empty_where=Where {};
    let lam=lambda_tail(p,source,tokens,arm_start,false,empty_where);
    fields.push(add(p,tokens,a_field,op_name,lam,0,arm_start));
    eat(p,tokens,t_comma);
    newlines(p,tokens);
   }
   expect(p,tokens,t_dedent);
   let range=list(p,tokens,fields.items);
   body=add(p,tokens,a_record,0,range.start,range.len,body_start);
   fields.deinit();
  }
 } else if at(p,tokens,t_l_brace) {
  body=record(p,source,tokens,0,current(p,tokens).start);
 } else if at(p,tokens,t_kw_func) {
  body=lambda(p,source,tokens);
 } else if handler_single_arm_ahead(p,tokens) {
  let arm_start=current(p,tokens).start;
  var empty_where=Where {};
  body=lambda_tail(p,source,tokens,arm_start,false,empty_where);
 } else {
  let arm_start=current(p,tokens).start;
  let op_name=lower_identifier(p,source,tokens);
  var empty_where=Where {};
  let lam=lambda_tail(p,source,tokens,arm_start,false,empty_where);
  let field_id=add(p,tokens,a_field,op_name,lam,0,arm_start);
  let range=list(p,tokens,[field_id]);
  body=add(p,tokens,a_record,0,range.start,range.len,arm_start);
 }
 return add(p,tokens,a_handler_stmt,name,effect_type,body,start);
}
recursive fn trailing_comptime_else(p: Parser&,source: const u8[:],tokens: const Token[:]) -> Id {
 let saved=p.index; newlines(p,tokens);
 if !(at(p,tokens,t_hash)&&text(source,current(p,tokens))=="#"&&peek(p,tokens,1)==t_kw_else) { p.index=saved; return 0; }
 let else_start=advance(p,tokens).start; advance(p,tokens);
 if at(p,tokens,t_colon)&&(peek(p,tokens,1)==t_newline||peek(p,tokens,1)==t_eof||peek(p,tokens,1)==t_dedent) { advance(p,tokens); return suite(p,source,tokens); }
 let _=eat(p,tokens,t_kw_if);
 let condition=expression(p,source,tokens);
 expect(p,tokens,t_colon);
 let body=suite(p,source,tokens);
 let fallback=trailing_comptime_else(p,source,tokens);
 let nested=add(p,tokens,a_comptime_if,condition,body,fallback,else_start);
 return list_node(p,tokens,a_block,[nested],else_start);
}
recursive fn comptime_for(p: Parser&,source: const u8[:],tokens: const Token[:],builder: bool) -> Id {
 let start=advance(p,tokens).start; expect(p,tokens,t_kw_for);
 let name=lower_identifier(p,source,tokens); expect(p,tokens,t_kw_in);
 if !builder && !(at(p,tokens,t_hash)&&text(source,current(p,tokens))=="#") {
  let range_start=expression(p,source,tokens);
  expect(p,tokens,t_dot_dot);
  let range_end=expression(p,source,tokens);
  expect(p,tokens,t_colon);
  let body=suite(p,source,tokens);
  return add(p,tokens,a_comptime_for,name,range_start,extra(p,tokens,[body,4,range_end]),start);
 }
 if !(at(p,tokens,t_hash)&&text(source,current(p,tokens))=="#") { return fail(p,tokens,c_expected_token); }
 advance(p,tokens);
 var mode: u32=0;
 if word(p,source,tokens,"fields") { advance(p,tokens); if builder { mode=2; } }
 else if !builder && word(p,source,tokens,"variants") { advance(p,tokens); mode=1; }
 else { return fail(p,tokens,c_expected_token); }
 let target_type=type_atom(p,source,tokens);
 if mode==2 && word(p,source,tokens,"into") {
  advance(p,tokens);
  if !word(p,source,tokens,"tuple") { return fail(p,tokens,c_expected_token); }
  advance(p,tokens);mode=3;
 }
 expect(p,tokens,t_colon);
 // Each field of a builder is a result scope of its own.
 let returns=p.returns;
 if builder {p.returns=ReturnScope {local_result:true,builder_in_do:returns.explicit_do||returns.builder_in_do};}
 let body=suite(p,source,tokens);
 p.returns=returns;
 return add(p,tokens,a_comptime_for,name,target_type,extra(p,tokens,[body,mode]),start);
}
recursive fn comptime_if_statement(p: Parser&,source: const u8[:],tokens: const Token[:]) -> Id {
 let start=advance(p,tokens).start; expect(p,tokens,t_kw_if);
 let condition=expression(p,source,tokens);
 expect(p,tokens,t_colon);
 let body=suite(p,source,tokens);
 let fallback=trailing_comptime_else(p,source,tokens);
 return add(p,tokens,a_comptime_if,condition,body,fallback,start);
}
// A condition or subject that `use` marks as a whole. Its calls then run where
// it is evaluated: on each round of a loop, and only up to the operand that
// decides an `and` or `or`.
recursive fn subject(p: Parser&,source: const u8[:],tokens: const Token[:]) -> Id {
 let start=current(p,tokens).start;
 let marked=eat(p,tokens,t_kw_use);
 let value=expression(p,source,tokens);
 return if marked {marked_use(p,tokens,value,start)} else {value};
}
fn marked_use(p: Parser&,tokens: const Token[:],value: Id,start: u32) -> Id {
 if p.failure!=Error.none {return 0;}
 let marked=add(p,tokens,a_group,value,ast::use_group,p.use_adapter,start);
 if p.failure!=Error.none {return 0;}
 p.tree.spans.items[marked]=p.tree.span(value);
 return marked;
}
// What a pattern of an `if let` or `while let` is matched against.
recursive fn matched_subject(p: Parser&,source: const u8[:],tokens: const Token[:],segments: List,start: u32) -> Id {
 let marked=eat(p,tokens,t_kw_use);
 var value=expression(p,source,tokens);
 if segments.len!=0 && p.failure==Error.none { value=build_template_match_expr(p,tokens,value,segments,start); }
 return if marked {marked_use(p,tokens,value,start)} else {value};
}
recursive fn trailing_else(p: Parser&,source: const u8[:],tokens: const Token[:]) -> Id {
 let saved=p.index; newlines(p,tokens);
 if !eat(p,tokens,t_kw_else) { p.index=saved; return 0; }
 let else_start=tokens[p.index-1].start;
 if at(p,tokens,t_colon) {
  let colon=current(p,tokens);
  if colon.start==tokens[p.index-1].end || p.index+1>=tokens.len || colon.end!=tokens[p.index+1].start || !has_trailing_colon_on_line(p,tokens) {
   advance(p,tokens); return inline_or_suite(p,source,tokens);
  }
 }
 if at(p,tokens,t_kw_if) {
  let nested=if_statement(p,source,tokens);
  return list_node(p,tokens,a_block,[nested],else_start);
 }
 if eat(p,tokens,t_kw_let) {
  var pat: Id=0; var seg_list=List {};
  if string_pattern_ahead(p,tokens) { pat,seg_list=string_pattern(p,source,tokens); }
  else { pat=pattern(p,source,tokens); }
  expect(p,tokens,t_equal); let value=matched_subject(p,source,tokens,seg_list,else_start);
  expect(p,tokens,t_colon); let saved_fn_params=save_scope_bindings(p); record_pattern_shadows(p,pat); let body=inline_or_suite(p,source,tokens); restore_scope_bindings(p,saved_fn_params); let fallback=trailing_else(p,source,tokens);
  let nested=add(p,tokens,a_if_let_stmt,pat,value,extra(p,tokens,[body,fallback]),else_start);
  return list_node(p,tokens,a_block,[nested],else_start);
 }
 expect(p,tokens,t_kw_if);
 return 0;
}
recursive fn if_statement(p: Parser&,source: const u8[:],tokens: const Token[:]) -> Id {
 let start=expect(p,tokens,t_kw_if).start;
 if eat(p,tokens,t_kw_let) {
  var pat: Id=0; var seg_list=List {};
  if string_pattern_ahead(p,tokens) { pat,seg_list=string_pattern(p,source,tokens); }
  else { pat=pattern(p,source,tokens); }
  expect(p,tokens,t_equal); let value=matched_subject(p,source,tokens,seg_list,start);
  expect(p,tokens,t_colon); let saved_fn_params=save_scope_bindings(p); record_pattern_shadows(p,pat); let body=inline_or_suite(p,source,tokens); restore_scope_bindings(p,saved_fn_params); let fallback=trailing_else(p,source,tokens);
  return add(p,tokens,a_if_let_stmt,pat,value,extra(p,tokens,[body,fallback]),start);
 }
 let marked=at(p,tokens,t_kw_use);
 let condition=subject(p,source,tokens);
 if !marked && eat(p,tokens,t_kw_then) { let consequence=expression(p,source,tokens); expect(p,tokens,t_kw_else); let fallback=expression(p,source,tokens); return add(p,tokens,a_if_expr,condition,consequence,fallback,start); }
 expect(p,tokens,t_colon); let body=inline_or_suite(p,source,tokens); let fallback=trailing_else(p,source,tokens); return add(p,tokens,a_if_stmt,condition,body,fallback,start);
}
fn is_place_before_colon(p: Parser&,tokens: const Token[:]) -> bool {
 var i=p.index;
 if i>=tokens.len||tokens[i].tag!=t_identifier { return false; }
 i++;
 while i<tokens.len {
  let tag=tokens[i].tag;
  if tag==t_colon { return true; }
  if tag==t_dot {
   i++;
   if i<tokens.len&&tokens[i].tag==t_l_paren {
    i++;
    if i<tokens.len&&tokens[i].tag==t_identifier { i++; } else { return false; }
    if i<tokens.len&&tokens[i].tag==t_r_paren { i++; continue; }
    return false;
   }
   if i<tokens.len&&member_tag(tokens[i].tag) { i++; continue; }
   return false;
  }
  if tag==t_l_bracket {
   var depth=1;
   i++;
   while i<tokens.len&&depth>0 {
    let t=tokens[i].tag;
    if t==t_l_bracket||t==t_l_paren||t==t_l_brace { depth++; }
    else if t==t_r_bracket||t==t_r_paren||t==t_r_brace { depth--; }
    i++;
   }
   if depth!=0 { return false; }
   continue;
  }
  return false;
 }
 return false;
}
recursive fn for_statement(p: Parser&,source: const u8[:],tokens: const Token[:]) -> Id {
 let for_tok=expect(p,tokens,t_kw_for);
 let start=for_tok.start;
 let label=return_target(p,source,tokens,for_tok.end);
 if eat(p,tokens,t_kw_ever) { expect(p,tokens,t_colon); let body=suite(p,source,tokens); return add(p,tokens,a_forever_stmt,body,label,0,start); }
 let explicit=eat(p,tokens,t_kw_let); var has_in=explicit; var i=p.index; var nesting=0;
 while i<tokens.len { let t=tokens[i].tag; if nesting==0&&(t==t_colon||t==t_newline||t==t_eof) { break; } if nesting==0&&t==t_kw_in { has_in=true; break; } if t==t_l_paren||t==t_l_bracket||t==t_l_brace { nesting++; } if (t==t_r_paren||t==t_r_bracket||t==t_r_brace)&&nesting!=0 { nesting--; } i++; }
 if has_in { let pat=pattern(p,source,tokens); let in_place=eat(p,tokens,t_colon_equal); if in_place&&explicit { return fail(p,tokens,c_unexpected_token); } expect(p,tokens,t_kw_in); let value=if in_place&&is_place_before_colon(p,tokens) { place(p,source,tokens,current(p,tokens).start) } else { expression(p,source,tokens) }; var end: Id=0; if eat(p,tokens,t_dot_dot) { end=expression(p,source,tokens); } expect(p,tokens,t_colon); let saved_fn_params=save_scope_bindings(p); record_pattern_shadows(p,pat); let body=if in_place { inline_or_suite(p,source,tokens) } else { suite(p,source,tokens) }; restore_scope_bindings(p,saved_fn_params); return collection_loop(p,tokens,pat,value,end,body,explicit,start,label,in_place); }
 let first=expression(p,source,tokens); expect(p,tokens,t_dot_dot); let end=expression(p,source,tokens); expect(p,tokens,t_colon); let body=suite(p,source,tokens);
 if label!=0 {
  let wild=add(p,tokens,a_pattern_name,intern(p,tokens,"_"),0,0,start);
  return collection_loop(p,tokens,wild,first,end,body,false,start,label);
 }
 return add(p,tokens,a_range_stmt,first,end,body,start);
}
recursive fn while_statement(p: Parser&,source: const u8[:],tokens: const Token[:]) -> Id {
 let while_tok=expect(p,tokens,t_kw_while);
 let start=while_tok.start;
 let label=return_target(p,source,tokens,while_tok.end);
 if eat(p,tokens,t_kw_let) {
  var pat: Id=0; var seg_list=List {};
  if string_pattern_ahead(p,tokens) { pat,seg_list=string_pattern(p,source,tokens); }
  else { pat=pattern(p,source,tokens); }
  expect(p,tokens,t_equal); let value=matched_subject(p,source,tokens,seg_list,start);
  expect(p,tokens,t_colon);
  let saved_fn_params=save_scope_bindings(p); record_pattern_shadows(p,pat);
  let body=inline_or_suite(p,source,tokens);
  restore_scope_bindings(p,saved_fn_params);
  return add(p,tokens,a_while_let_stmt,pat,value,extra(p,tokens,[body,label]),start);
 }
 let cond=subject(p,source,tokens);
 expect(p,tokens,t_colon);
 let body=inline_or_suite(p,source,tokens);
 return add(p,tokens,a_while_stmt,cond,body,label,start);
}
recursive fn constructor_fields(p: Parser&,source: const u8[:],tokens: const Token[:]) -> Id {
 if !enter(p,tokens) { return 0; }
 let start=expect(p,tokens,t_l_brace).start; var fields=ScratchIdBuffer {};
 while p.failure==Error.none&&!at(p,tokens,t_r_brace) { let point=current(p,tokens).start; let name=lower_identifier(p,source,tokens); var value: Id=0; if eat(p,tokens,t_colon) { value=pattern(p,source,tokens); } fields.push(add(p,tokens,a_pattern_field,name,value,0,point)); if !eat(p,tokens,t_comma) { break; } }
 expect(p,tokens,t_r_brace); let __cleanup_result_67_0: Id = list_node(p,tokens,a_pattern_record,fields.items,start); { p.depth--; } let __cleanup_result_70_0: Id = __cleanup_result_67_0; fields.deinit(); return __cleanup_result_70_0;
 { p.depth--; }  fields.deinit(); }
fn pattern_int_endpoint(p: Parser&,source: const u8[:],tokens: const Token[:]) -> Id {
 let t=current(p,tokens);
 if t.tag==t_symbol&&text(source,t)=="-"&&peek(p,tokens,1)==t_integer {
  advance(p,tokens);
  let mag=current(p,tokens);
  advance(p,tokens);
  return integer_literal(p,source,tokens,mag,a_pattern_integer,true);
 }
 if eat(p,tokens,t_integer) { return integer_literal(p,source,tokens,t,a_pattern_integer); }
 if eat(p,tokens,t_char_literal) { return char_literal_node(p,source,tokens,t,a_pattern_integer); }
 return fail(p,tokens,c_expected_pattern);
}
recursive fn lambda_pattern_tail(p: Parser&,source: const u8[:],tokens: const Token[:],first: Id,start: u32) -> Id {
 if first==0||!eat(p,tokens,t_comma) { return first; }
 var values=ScratchIdBuffer {};
 values.push(first);
 while p.failure==Error.none&&!at(p,tokens,t_r_paren) {
  values.push(pattern(p,source,tokens));
  if !eat(p,tokens,t_comma) { break; }
 }
 let result=list_node(p,tokens,a_pattern_product,values.items,start);
 values.deinit();
 return result;
}
recursive fn pattern(p: Parser&,source: const u8[:],tokens: const Token[:]) -> Id {
 if !enter(p,tokens) { return 0; }  let t=current(p,tokens); let start=t.start;
 if eat(p,tokens,t_caret) { let __cleanup_result_68_0: Id = add(p,tokens,a_pattern_value,qualified(p,source,tokens),0,0,start); { p.depth--; } return __cleanup_result_68_0; }
 if at(p,tokens,t_kw_true)||at(p,tokens,t_kw_false) { advance(p,tokens); var value: u32=0; if t.tag==t_kw_true { value=1; } let __cleanup_result_69_0: Id = add(p,tokens,a_pattern_boolean,value,0,0,start); { p.depth--; } return __cleanup_result_69_0; }
 if at(p,tokens,t_type_identifier) { let __cleanup_result_70_0: Id = identifier_syntax(p,tokens); { p.depth--; } return __cleanup_result_70_0; } if at(p,tokens,t_identifier) { let __cleanup_result_71_0: Id = add(p,tokens,a_pattern_name,lower_identifier(p,source,tokens),0,0,start); { p.depth--; } return __cleanup_result_71_0; }
 if t.tag==t_symbol && text(source,t)=="-" && peek(p,tokens,1)==t_integer {
  advance(p,tokens);
  let magnitude=current(p,tokens);
  advance(p,tokens);
  let lo=integer_literal(p,source,tokens,magnitude,a_pattern_integer,true);
  if p.failure==Error.none&&eat(p,tokens,t_dot_dot) {
   var inclusive: u32=0; if eat(p,tokens,t_equal) { inclusive=1; }
   let hi=pattern_int_endpoint(p,source,tokens);
   let r=add(p,tokens,a_pattern_range,lo,hi,inclusive,start);
   p.depth--; return r;
  }
  p.depth--; return lo;
 }
 if eat(p,tokens,t_integer) {
  let lo=integer_literal(p,source,tokens,t,a_pattern_integer);
  if p.failure==Error.none&&eat(p,tokens,t_dot_dot) {
   var inclusive: u32=0; if eat(p,tokens,t_equal) { inclusive=1; }
   let hi=pattern_int_endpoint(p,source,tokens);
   let r=add(p,tokens,a_pattern_range,lo,hi,inclusive,start);
   p.depth--; return r;
  }
  p.depth--; return lo;
 }
 if eat(p,tokens,t_char_literal) {
  let lo=char_literal_node(p,source,tokens,t,a_pattern_integer);
  if p.failure==Error.none&&eat(p,tokens,t_dot_dot) {
   var inclusive: u32=0; if eat(p,tokens,t_equal) { inclusive=1; }
   let hi=pattern_int_endpoint(p,source,tokens);
   let r=add(p,tokens,a_pattern_range,lo,hi,inclusive,start);
   p.depth--; return r;
  }
  p.depth--; return lo;
 }
 if at(p,tokens,t_string) {
  let sym=string_symbol(p,source,tokens);
  let r=add(p,tokens,a_pattern_string,sym,0,0,start);
  p.depth--; return r;
 }
 if at(p,tokens,t_template_string) {
  let pat,seg_list=string_pattern(p,source,tokens);
  if seg_list.len!=0 { let err_id=fail(p,tokens,c_string_pattern_arm); p.depth--; return err_id; }
  p.depth--; return pat;
 }
 if eat(p,tokens,t_hash) { let name=constructor_pattern_name(p,source,tokens); var payload: Id=0; if at(p,tokens,t_l_brace) { payload=constructor_fields(p,source,tokens); } else if pattern_tag(currentTag(p,tokens)) { payload=pattern(p,source,tokens); } let __cleanup_result_73_0: Id = add(p,tokens,a_pattern_constructor,name,payload,0,start); { p.depth--; } return __cleanup_result_73_0; }
 if at(p,tokens,t_l_brace) { let __cleanup_result_74_0: Id = constructor_fields(p,source,tokens); { p.depth--; } return __cleanup_result_74_0; }
 if operator_name_ahead(p,tokens) { let op_pat: Id = add(p,tokens,a_pattern_name,operator_name(p,source,tokens),0,0,start); p.depth--; return op_pat; }
 if eat(p,tokens,t_l_bracket) {
  var values=ScratchIdBuffer {};
  var rest_index: u32=0;
  while p.failure==Error.none&&!at(p,tokens,t_r_bracket) {
   if at(p,tokens,t_ellipsis) {
    let rstart=current(p,tokens).start;
    if rest_index!=0 { let __cleanup_result_arr_dup: Id = fail(p,tokens,c_unexpected_token); p.depth--; values.deinit(); return __cleanup_result_arr_dup; }
    advance(p,tokens);
    var rest_name: Id=0;
    if !at(p,tokens,t_comma)&&!at(p,tokens,t_r_bracket) {
     if at(p,tokens,t_type_identifier) { rest_name=identifier_syntax(p,tokens); }
     else if at(p,tokens,t_identifier) { let nstart=current(p,tokens).start; rest_name=add(p,tokens,a_pattern_name,lower_identifier(p,source,tokens),0,0,nstart); }
     else { let __cleanup_result_arr_bad: Id = fail(p,tokens,c_expected_pattern); p.depth--; values.deinit(); return __cleanup_result_arr_bad; }
    }
    rest_index=(values.len as u32)+1;
    values.push(add(p,tokens,a_pattern_rest,rest_name,0,0,rstart));
   } else {
    values.push(pattern(p,source,tokens));
   }
   if !eat(p,tokens,t_comma) { break; }
  }
  expect(p,tokens,t_r_bracket);
  let range=list(p,tokens,values.items);
  let __cleanup_result_arr_pat: Id = add(p,tokens,a_pattern_array,range.start,range.len,rest_index,start);
  p.depth--;
  values.deinit();
  return __cleanup_result_arr_pat;
 }
 if eat(p,tokens,t_l_paren) { var values=ScratchIdBuffer {};  var tuple=false; while p.failure==Error.none&&!at(p,tokens,t_r_paren) { values.push(pattern(p,source,tokens)); if !eat(p,tokens,t_comma) { break; } tuple=true; } expect(p,tokens,t_r_paren); if !tuple&&values.len==1 { let __cleanup_result_75_0: Id = values.items[0]; { p.depth--; } let __cleanup_result_71_0: Id = __cleanup_result_75_0; values.deinit(); return __cleanup_result_71_0; } let __cleanup_result_76_0: Id = list_node(p,tokens,a_pattern_product,values.items,start); { p.depth--; } let __cleanup_result_72_0: Id = __cleanup_result_76_0; values.deinit(); return __cleanup_result_72_0;  values.deinit(); }
 let __cleanup_result_77_0: Id = fail(p,tokens,c_expected_pattern); { p.depth--; } return __cleanup_result_77_0;
 { p.depth--; } }
fn pattern_row(p: Parser&,source: const u8[:],tokens: const Token[:]) -> Id { let start=current(p,tokens).start; var values=ScratchIdBuffer {};  values.push(pattern(p,source,tokens)); while p.failure==Error.none&&eat(p,tokens,t_comma) { values.push(pattern(p,source,tokens)); } let __cleanup_result_73_0: Id = list_node(p,tokens,a_pattern_row,values.items,start); values.deinit(); return __cleanup_result_73_0;  values.deinit(); }
fn use_template_helper(p: Parser&, bit: u32, point: u32) {
 p.template_helpers |= bit;
 if p.template_helper_point==0 { p.template_helper_point=point; }
}
fn string_pattern_ahead(p: Parser&,tokens: const Token[:]) -> bool {
 return currentTag(p,tokens)==t_template_string;
}

fn capture_initial(ch: u8) -> bool { return (ch>='a' && ch<='z') || ch=='_'; }
fn capture_continue(ch: u8) -> bool {
 return capture_initial(ch) || (ch>='A' && ch<='Z') || (ch>='0' && ch<='9');
}
fn string_pattern_error(p: Parser&,token: Token,code: ast::Code) {
 if p.failure!=Error.none { return; }
 p.tree.diagnostics.push(ast::Diagnostic {code:code,start:token.start,end:token.end, ..});
 p.failure=Error.syntax;
}

recursive fn skip_nested_template(raw: const u8[:], start: i64, end: i64, depth: u32) -> i64 {
 var at=start+2;
 var brace_depth: u32=0;
 while at<end {
  let ch=raw[at];
  if brace_depth==0 {
   if ch=='"' { return at+1; }
   if ch=='\\' && at+1<end { at+=2; }
   else if (ch=='{'||ch=='}') && at+1<end && raw[at+1]==ch { at+=2; }
   else if ch=='{' { brace_depth=1; at++; }
   else { at++; }
  } else {
   if ch=='{' { brace_depth++; at++; }
   else if ch=='}' { brace_depth--; at++; }
   else if ch=='$' && at+1<end && raw[at+1]=='"' && depth<32 { at=skip_nested_template(raw,at,end,depth+1); }
   else if ch=='"' {
    at++;
    while at<end {
     if raw[at]=='"' { at++; break; }
     if raw[at]=='\\' && at+1<end { at+=2; } else { at++; }
    }
   } else if ch=='\'' {
    at++;
    if at<end && raw[at]=='\\' && at+1<end {
     if raw[at+1]=='x' && at+3<end { at+=4; } else { at+=2; }
    } else if at<end && raw[at]!='\'' { at++; }
    if at<end && raw[at]=='\'' { at++; }
   } else { at++; }
  }
 }
 return at;
}

fn find_interp_close(raw: const u8[:], start: i64, end: i64) -> i64 {
 var at=start;
 var brace_depth: u32=1;
 while at<end {
  let ch=raw[at];
  if ch=='{' { brace_depth++; at++; }
  else if ch=='}' {
   brace_depth--;
   if brace_depth==0 { return at; }
   at++;
  } else if ch=='$' && at+1<end && raw[at+1]=='"' {
   at=skip_nested_template(raw,at,end,0);
  } else if ch=='"' {
   at++;
   while at<end {
    if raw[at]=='"' { at++; break; }
    if raw[at]=='\\' && at+1<end { at+=2; } else { at++; }
   }
  } else if ch=='\'' {
   at++;
   if at<end && raw[at]=='\\' && at+1<end {
    if raw[at+1]=='x' && at+3<end { at+=4; } else { at+=2; }
   } else if at<end && raw[at]!='\'' { at++; }
   if at<end && raw[at]=='\'' { at++; }
  } else {
   at++;
  }
 }
 return -1;
}

fn lex_template_expr_into(slice: const u8[:], base: u32, out_tokens: ScratchTokenBuffer&, err_start: u32&, err_end: u32&) -> bool {
 var sub_tokens: Token[>..<] = [];
 var sub_comments: Token[>..<] = [];
 var sub_diags: squid_parse_lexer::Diagnostic[>..<] = [];
 var lex_res = squid_parse_lexer::init(sub_tokens, sub_comments, sub_diags);
 let lerr = squid_parse_lexer::lex(slice, lex_res);
 if lerr!=Error.none || sub_diags.len!=0 {
  if sub_diags.len!=0 { err_start=base+sub_diags[0].start; err_end=base+sub_diags[0].end; }
  else { err_start=base; err_end=base+(slice.len as u32); }
  return false;
 }
 out_tokens.clear();
 for tok in sub_tokens {
  out_tokens.push(Token {tok.tag, tok.start+base, tok.end+base});
 }
 return out_tokens.failure==Error.none;
}

recursive fn template_expression(p: Parser&,source: const u8[:],tokens: const Token[:]) -> Id {
 let quoted=expect(p,tokens,t_template_string);
 if p.failure!=Error.none { return 0; }
 let raw=text(source,quoted);
 if raw.len<3 || raw[0]!='$' || raw[1]!='"' || raw[raw.len-1]!='"' {
  string_pattern_error(p,quoted,c_string_pattern);
  return 0;
 }
 var lits=ScratchIdBuffer {};
 var exprs=ScratchIdBuffer {};
 var literal=Scratchu8Buffer {};
 var total_lit_bytes: u32=0;
 var i:i64=2;
 let end=raw.len-1;
 while i<end && p.failure==Error.none {
  let ch=raw[i];
  i++;
  if ch=='\\' {
   if i>=end { string_pattern_error(p,quoted,c_string_pattern); break; }
   let escaped=raw[i];
   i++;
   match escaped {
    'n'=>{literal.push('\n');},
    'r'=>{literal.push('\r');},
    't'=>{literal.push('\t');},
    '"','\\'=>{literal.push(escaped);},
    _=>{string_pattern_error(p,quoted,c_string_pattern);},
   }
  } else if ch!='{' && ch!='}' {
   literal.push(ch);
  } else if i<end && raw[i]==ch {
   literal.push(ch);
   i++;
  } else if ch=='}' {
   string_pattern_error(p,quoted,c_string_pattern);
   break;
  } else {
   let close_pos=find_interp_close(raw,i,end);
   if close_pos<0 { string_pattern_error(p,quoted,c_string_pattern); break; }
   var expr_start=i;
   var expr_end=close_pos;
   while expr_start<expr_end && (raw[expr_start]==' ' || raw[expr_start]=='\t') { expr_start++; }
   while expr_end>expr_start && (raw[expr_end-1]==' ' || raw[expr_end-1]=='\t') { expr_end--; }
   if expr_start>=expr_end {
    string_pattern_error(p,Token {t_template_string,quoted.start+((i-1) as u32),quoted.start+((close_pos+1) as u32)},c_string_pattern);
    break;
   }
   if literal.len!=0 {
    total_lit_bytes+=literal.len as u32;
    let sym=intern(p,tokens,literal.items);
    lits.push(add(p,tokens,a_string,sym,1,0,quoted.start));
    literal.clear();
   } else {
    lits.push(0);
   }
   let base=quoted.start+(expr_start as u32);
   var sub_tokens=ScratchTokenBuffer {};
   var lex_err_start: u32=base;
   var lex_err_end: u32=quoted.start+(expr_end as u32);
   if !lex_template_expr_into(raw[expr_start..expr_end],base,sub_tokens,lex_err_start,lex_err_end) {
    sub_tokens.deinit();
    string_pattern_error(p,Token {t_template_string,lex_err_start,lex_err_end},c_string_pattern);
    break;
   }
   var sub_p=parser_context(p.pool,p.tree,p.source_len);
   sub_p.recorded .= p.recorded;
   sub_p.fn_params .= p.fn_params;
   sub_p.depth=p.depth;
   sub_p.collection_names=p.collection_names;
   sub_p.returns=p.returns;
   sub_p.use_adapter=p.use_adapter;
   sub_p.template_helpers=p.template_helpers;
   sub_p.template_helper_point=p.template_helper_point;
   let expr_id=expression(sub_p,source,sub_tokens.items);
   newlines(sub_p,sub_tokens.items);
   p.collection_names=sub_p.collection_names;
   p.returns=sub_p.returns;
   p.template_helpers|=sub_p.template_helpers;
   if p.template_helper_point==0 { p.template_helper_point=sub_p.template_helper_point; }
   let sub_eof=at(sub_p,sub_tokens.items,t_eof);
   let bad_tok=if !sub_eof { current(sub_p,sub_tokens.items) } else { quoted };
   sub_tokens.deinit();
   if sub_p.failure!=Error.none {
    p.failure=sub_p.failure;
    break;
   }
   if !sub_eof {
    string_pattern_error(p,bad_tok,c_string_pattern);
    break;
   }
   exprs.push(expr_id);
   i=close_pos+1;
  }
 }
 var result: Id=0;
 if p.failure==Error.none {
  if exprs.len==0 {
   let sym=intern(p,tokens,literal.items);
   result=add(p,tokens,a_string,sym,0,0,quoted.start);
  } else {
   var tail_lit: Id=0;
   if literal.len!=0 {
    total_lit_bytes+=literal.len as u32;
    let sym=intern(p,tokens,literal.items);
    tail_lit=add(p,tokens,a_string,sym,1,0,quoted.start);
   }
   use_template_helper(p,2,quoted.start);
   let est_cap=total_lit_bytes+((exprs.len as u32)*16);
   let cap_node=add(p,tokens,a_integer,est_cap,0,0,quoted.start);
   let buf_fn=add(p,tokens,a_name,intern(p,tokens,"$sp_buf"),0,0,quoted.start);
   var acc=add(p,tokens,a_apply,buf_fn,cap_node,0,quoted.start);
   let lit_sym=intern(p,tokens,"$sp_lit");
   let val_sym=intern(p,tokens,"$sp_val");
   for k in 0..exprs.len {
    if lits.items[k]!=0 {
     let lit_fn=add(p,tokens,a_name,lit_sym,0,0,quoted.start);
     let partial=add(p,tokens,a_apply,lit_fn,acc,0,quoted.start);
     acc=add(p,tokens,a_apply,partial,lits.items[k],0,quoted.start);
    }
    let val_fn=add(p,tokens,a_name,val_sym,0,0,quoted.start);
    let partial=add(p,tokens,a_apply,val_fn,acc,0,quoted.start);
    acc=add(p,tokens,a_apply,partial,exprs.items[k],0,quoted.start);
   }
   if tail_lit!=0 {
    let lit_fn=add(p,tokens,a_name,lit_sym,0,0,quoted.start);
    let partial=add(p,tokens,a_apply,lit_fn,acc,0,quoted.start);
    acc=add(p,tokens,a_apply,partial,tail_lit,0,quoted.start);
   }
   let fin_fn=add(p,tokens,a_name,intern(p,tokens,"$sp_finish"),0,0,quoted.start);
   let seed=add(p,tokens,a_string,intern(p,tokens,""),0,0,quoted.start);
   let partial_fin=add(p,tokens,a_apply,fin_fn,seed,0,quoted.start);
   result=add(p,tokens,a_apply,partial_fin,acc,0,quoted.start);
  }
 }
 lits.deinit();
 exprs.deinit();
 literal.deinit();
 return result;
}

fn string_pattern(p: Parser&,source: const u8[:],tokens: const Token[:]) -> Id,List {
 let quoted=expect(p,tokens,t_template_string);
 if p.failure!=Error.none { return 0,List {}; }
 let raw=text(source,quoted);
 if raw.len<3 || raw[0]!='$' || raw[1]!='"' || raw[raw.len-1]!='"' {
  string_pattern_error(p,quoted,c_string_pattern);
  return 0,List {};
 }
 var captures=ScratchIdBuffer {};
 var pieces=ScratchIdBuffer {};
 var literal=Scratchu8Buffer {};
 var i:i64=2;
 let end=raw.len-1;
 while i<end && p.failure==Error.none {
  let ch=raw[i];
  i++;
  if ch=='\\' {
   if i>=end { string_pattern_error(p,quoted,c_string_pattern); break; }
   let escaped=raw[i];
   i++;
   match escaped {
    'n'=>{literal.push('\n');},
    'r'=>{literal.push('\r');},
    't'=>{literal.push('\t');},
    '"','\\'=>{literal.push(escaped);},
    _=>{string_pattern_error(p,quoted,c_string_pattern);},
   }
  } else if ch!='{' && ch!='}' {
   literal.push(ch);
  } else if i<end && raw[i]==ch {
   literal.push(ch);
   i++;
  } else {
   if ch=='}' || i>=end || !capture_initial(raw[i]) || (captures.len!=0 && literal.len==0) {
    string_pattern_error(p,quoted,c_string_pattern); break;
   }
   let start=i;
   while i<end && capture_continue(raw[i]) { i++; }
   let name=raw[start..i];
   if i>=end || raw[i]!='}' || token::keyword(name)!=t_identifier {
    string_pattern_error(p,quoted,c_string_pattern); break;
   }
   let symbol=intern(p,tokens,name);
   let capture=add(p,tokens,a_pattern_name,symbol,0,0,quoted.start+(start as u32));
   p.tree.spans.items[capture].end=quoted.start+(i as u32);
   captures.push(capture);
   let part=intern(p,tokens,literal.items);
   pieces.push(add(p,tokens,a_string,part,0,0,quoted.start));
   literal.clear();
   i++;
  }
 }
 var pattern_:Id=0;
 var seg_list=List {};
 if p.failure==Error.none {
  let tail=intern(p,tokens,literal.items);
  if captures.len==0 {
   pattern_=add(p,tokens,a_pattern_string,tail,0,0,quoted.start);
  } else {
   pieces.push(add(p,tokens,a_string,tail,0,0,quoted.start));
   var payload_pat: Id=0;
   if captures.len==1 {
    payload_pat=captures.items[0];
   } else if captures.len<=3 {
    payload_pat=list_node(p,tokens,a_pattern_product,captures.items,quoted.start);
   } else {
    var nested=captures.items[captures.len-1];
    var ci=captures.len-2;
    while ci>=0 {
     nested=list_node(p,tokens,a_pattern_product,[captures.items[ci],nested],quoted.start);
     ci--;
    }
    payload_pat=nested;
   }
   pattern_=add(p,tokens,a_pattern_constructor,intern(p,tokens,"Just"),payload_pat,0,quoted.start);
   seg_list=list(p,tokens,pieces.items);
  }
 }
 captures.deinit();
 pieces.deinit();
 literal.deinit();
 return pattern_,seg_list;
}

fn build_template_match_expr(p: Parser&,tokens: const Token[:],subject: Id,seg_list: List,point: u32) -> Id {
 // Chain match_start and match_next through nested cases. The innermost body
 // makes the captures, after every delimiter is found.
 let seg_count=seg_list.len as i64;
 use_template_helper(p,1,point);
 let k=seg_count-1;
 let src_sym=collection_name(p,tokens,point);
 let end_sym=collection_name(p,tokens,point);
 let just_sym=intern(p,tokens,"Just");
 let nothing_sym=intern(p,tokens,"Nothing");
 let wild_sym=intern(p,tokens,"_");
 let start_sym=intern(p,tokens,"$sp_match_start");
 let next_sym=intern(p,tokens,"$sp_match_next");
 let capture_sym=intern(p,tokens,"$sp_match_capture");
 var s_syms=ScratchIdBuffer {};
 var e_syms=ScratchIdBuffer {};
 for idx in 0..k { s_syms.push(collection_name(p,tokens,point)); }
 for idx in 0..(k-1) { e_syms.push(collection_name(p,tokens,point)); }
 e_syms.push(end_sym);
 var parts=ScratchIdBuffer {};
 for idx in 0..k {
  let capture_fn=add(p,tokens,a_name,capture_sym,0,0,point);
  let source=add(p,tokens,a_name,src_sym,0,0,point);
  let from=add(p,tokens,a_name,s_syms.items[idx],0,0,point);
  let to=add(p,tokens,a_name,e_syms.items[idx],0,0,point);
  let e1=add(p,tokens,a_apply,capture_fn,source,0,point);
  let e2=add(p,tokens,a_apply,e1,from,0,point);
  parts.push(add(p,tokens,a_apply,e2,to,0,point));
 }
 // The same shape as the pattern built in string_pattern.
 var tuple_expr=parts.items[k-1];
 if k==2 || k==3 {
  tuple_expr=list_node(p,tokens,a_product,parts.items,point);
 } else {
  var ci=k-2;
  while ci>=0 {
   tuple_expr=list_node(p,tokens,a_product,[parts.items[ci],tuple_expr],point);
   ci--;
  }
 }
 parts.deinit();
 let just_ctor=add(p,tokens,a_constructor_ref,just_sym,0,0,point);
 var body=add(p,tokens,a_apply,just_ctor,tuple_expr,0,point);
 var step=k-2;
 while step>=0 {
  let src_ref=add(p,tokens,a_name,src_sym,0,0,point);
  let s_cur=add(p,tokens,a_name,s_syms.items[step],0,0,point);
  let e_ref=add(p,tokens,a_name,end_sym,0,0,point);
  let nf=add(p,tokens,a_name,next_sym,0,0,point);
  let n1=add(p,tokens,a_apply,nf,src_ref,0,point);
  let n2=add(p,tokens,a_apply,n1,s_cur,0,point);
  let n3=add(p,tokens,a_apply,n2,e_ref,0,point);
  let next_call=add(p,tokens,a_apply,n3,p.tree.extra.items[seg_list.start+(step as u32)+1],0,point);
  let c_pat=add(p,tokens,a_pattern_name,e_syms.items[step],0,0,point);
  let s_next_pat=add(p,tokens,a_pattern_name,s_syms.items[step+1],0,0,point);
  let pair_pat=list_node(p,tokens,a_pattern_product,[c_pat,s_next_pat],point);
  let just_pat=add(p,tokens,a_pattern_constructor,just_sym,pair_pat,0,point);
  let ok_arm=make_case_arm(p,tokens,just_pat,body,point);
  let wild_pat=add(p,tokens,a_pattern_name,wild_sym,0,0,point);
  let none_expr=add(p,tokens,a_constructor_ref,nothing_sym,0,0,point);
  let miss_arm=make_case_arm(p,tokens,wild_pat,none_expr,point);
  body=make_case(p,tokens,[next_call],[ok_arm,miss_arm],point);
  step--;
 }
 let src_start=add(p,tokens,a_name,src_sym,0,0,point);
 let sf=add(p,tokens,a_name,start_sym,0,0,point);
 let st1=add(p,tokens,a_apply,sf,src_start,0,point);
 let st2=add(p,tokens,a_apply,st1,p.tree.extra.items[seg_list.start],0,point);
 let start_call=add(p,tokens,a_apply,st2,p.tree.extra.items[seg_list.start+(k as u32)],0,point);
 let s0_pat=add(p,tokens,a_pattern_name,s_syms.items[0],0,0,point);
 let end_pat=add(p,tokens,a_pattern_name,end_sym,0,0,point);
 let bounds_pat=list_node(p,tokens,a_pattern_product,[s0_pat,end_pat],point);
 let bounds_just=add(p,tokens,a_pattern_constructor,just_sym,bounds_pat,0,point);
 let bounds_ok=make_case_arm(p,tokens,bounds_just,body,point);
 let bounds_wild=add(p,tokens,a_pattern_name,wild_sym,0,0,point);
 let bounds_none=add(p,tokens,a_constructor_ref,nothing_sym,0,0,point);
 let bounds_miss=make_case_arm(p,tokens,bounds_wild,bounds_none,point);
 let matched=make_case(p,tokens,[start_call],[bounds_ok,bounds_miss],point);
 let src_pat=add(p,tokens,a_pattern_name,src_sym,0,0,point);
 let outer_arm=make_case_arm(p,tokens,src_pat,matched,point);
 s_syms.deinit();
 e_syms.deinit();
 return make_case(p,tokens,[subject],[outer_arm],point);
}

fn make_case(p: Parser&,tokens: const Token[:],values: const Id[:],arms: const Id[:],start: u32) -> Id {
 let inputs=list(p,tokens,values);
 let cases=list(p,tokens,arms);
 return add(p,tokens,a_case_expr,extra(p,tokens,[inputs.start,inputs.len]),cases.start,cases.len,start);
}

fn make_case_arm(p: Parser&,tokens: const Token[:],pattern_: Id,body: Id,start: u32) -> Id {
 let row=list_node(p,tokens,a_pattern_row,[pattern_],start);
 let range=list(p,tokens,[row]);
 return add(p,tokens,a_case_arm,range.start,range.len,extra(p,tokens,[0 as Id,body]),start);
}

// Lower templates into ordinary matches of the library matcher's Maybe result.
// The outer name arm evaluates the original scrutinee exactly once.
fn lower_string_case(p: Parser&,tokens: const Token[:],value: Id,arms: const Id[:],template_starts: const Id[:],template_lens: const Id[:],start: u32) -> Id {
 let temp=collection_name(p,tokens,start);
 let input=add(p,tokens,a_name,temp,0,0,start);
 let wildcard=add(p,tokens,a_pattern_name,intern(p,tokens,"_"),0,0,start);
 var fallback:Id=0;
 var end=arms.len;
 while end!=0 && p.failure==Error.none {
  let last=end-1;
  let point=p.tree.span(arms[last]).start;
  if template_lens[last]!=0 {
   if fallback==0 {
    let span=p.tree.span(arms[last]);
    string_pattern_error(p,Token {t_template_string,span.start,span.end},c_string_pattern_fallback);
    return 0;
   }
   let seg_list=List {start:template_starts[last],len:template_lens[last]};
   let result=build_template_match_expr(p,tokens,input,seg_list,point);
   let otherwise=make_case_arm(p,tokens,wildcard,fallback,point);
   fallback=make_case(p,tokens,[result],[arms[last],otherwise],point);
   end=last;
  } else {
   var first=last;
   while first>0 && template_lens[first-1]==0 { first--; }
   if fallback==0 {
    fallback=make_case(p,tokens,[input],arms[first..end],point);
   } else {
    var group=ScratchIdBuffer {};
    group.append(arms[first..end]);
    group.push(make_case_arm(p,tokens,wildcard,fallback,point));
    fallback=make_case(p,tokens,[input],group.items,point);
    group.deinit();
   }
   end=first;
  }
 }
 let local=add(p,tokens,a_pattern_name,temp,0,0,start);
 let arm=make_case_arm(p,tokens,local,fallback,start);
 return make_case(p,tokens,[value],[arm],start);
}

recursive fn case_expression(p: Parser&,source: const u8[:],tokens: const Token[:],statement_arm: bool=false) -> Id {
 let start=expect(p,tokens,t_kw_case).start;
 var values=ScratchIdBuffer {};
 values.push(subject(p,source,tokens));
 while p.failure==Error.none && eat(p,tokens,t_comma) { values.push(subject(p,source,tokens)); }
 expect(p,tokens,t_kw_of); expect(p,tokens,t_newline); expect(p,tokens,t_indent);
 newlines(p,tokens);
 var arms=ScratchIdBuffer {};
 var template_starts=ScratchIdBuffer {};
 var template_lens=ScratchIdBuffer {};
 while p.failure==Error.none && !at(p,tokens,t_dedent) && !at(p,tokens,t_eof) {
  let point=current(p,tokens).start;
  var rows=ScratchIdBuffer {};
  var seg_list=List {};
  if string_pattern_ahead(p,tokens) {
   let pattern_,segments=string_pattern(p,source,tokens);
   seg_list=segments;
   if seg_list.len!=0 && (values.len!=1 || at(p,tokens,t_comma) || at(p,tokens,t_pipe)) {
    let _=fail(p,tokens,c_string_pattern_arm);
   }
   if seg_list.len==0 && at(p,tokens,t_comma) {
    var row_vals=ScratchIdBuffer {};
    row_vals.push(pattern_);
    while p.failure==Error.none && eat(p,tokens,t_comma) { row_vals.push(pattern(p,source,tokens)); }
    rows.push(list_node(p,tokens,a_pattern_row,row_vals.items,point));
    row_vals.deinit();
    while p.failure==Error.none && eat(p,tokens,t_pipe) {
     if string_pattern_ahead(p,tokens) { let p2,s2=string_pattern(p,source,tokens); if s2.len!=0 { let _=fail(p,tokens,c_string_pattern_arm); break; } rows.push(list_node(p,tokens,a_pattern_row,[p2],point)); }
     else { rows.push(pattern_row(p,source,tokens)); }
    }
   } else if seg_list.len==0 && at(p,tokens,t_pipe) {
    rows.push(list_node(p,tokens,a_pattern_row,[pattern_],point));
    while p.failure==Error.none && eat(p,tokens,t_pipe) {
     rows.push(pattern_row(p,source,tokens));
    }
   } else {
    rows.push(list_node(p,tokens,a_pattern_row,[pattern_],point));
   }
  } else {
   rows.push(pattern_row(p,source,tokens));
   while p.failure==Error.none && eat(p,tokens,t_pipe) {
    rows.push(pattern_row(p,source,tokens));
   }
  }
  let saved_fn_params=save_scope_bindings(p);
  for r in rows.items { record_pattern_shadows(p,r); }
  var guard_:Id=0;
  if eat(p,tokens,t_kw_if) { guard_=expression(p,source,tokens); }
  expect(p,tokens,t_fat_arrow);
  var body:Id=0;
  if at(p,tokens,t_newline) && peek(p,tokens,1)==t_indent {
   let parsed_arm,ignored=suite_body(p,source,tokens,true,false);
   body=parsed_arm;
  } else if yield_ahead(p,source,tokens) || (statement_arm && assignment_operator(p,tokens)==t_colon_equal) {
   body=single_statement(p,source,tokens,current(p,tokens).start);
  } else { body=expression(p,source,tokens); }
  restore_scope_bindings(p,saved_fn_params);
  let range=list(p,tokens,rows.items);
  arms.push(add(p,tokens,a_case_arm,range.start,range.len,extra(p,tokens,[guard_,body]),point));
  rows.deinit();
  if p.failure!=Error.none { break; }
  if seg_list.len!=0 && template_lens.len==0 { template_starts.resize(arms.len-1,0); template_lens.resize(arms.len-1,0); }
  if seg_list.len!=0 || template_lens.len!=0 { template_starts.push(seg_list.start); template_lens.push(seg_list.len); }
  if !at(p,tokens,t_newline) && !at(p,tokens,t_dedent) {
   let _=fail(p,tokens,c_expected_token);
   break;
  }
  newlines(p,tokens);
 }
 expect(p,tokens,t_dedent);
 var result:Id=0;
 if p.failure==Error.none {
  if template_lens.len!=0 { result=lower_string_case(p,tokens,values.items[0],arms.items,template_starts.items,template_lens.items,start); }
  else { result=make_case(p,tokens,values.items,arms.items,start); }
 }
 template_starts.deinit();
 template_lens.deinit();
 arms.deinit();
 values.deinit();
 return result;
}

fn operator_tag(tag: Tag) -> bool { return tag==t_symbol||tag==t_dollar||tag==t_star||tag==t_caret||tag==t_pipe||tag==t_kw_and||tag==t_kw_or||tag==t_backtick; }
fn atom_tag(tag: Tag) -> bool { return tag==t_integer||tag==t_char_literal||tag==t_float||tag==t_string||tag==t_byte_string||tag==t_template_string||tag==t_intrinsic||tag==t_identifier||tag==t_type_identifier||tag==t_selector||tag==t_hash||tag==t_l_paren||tag==t_l_bracket||tag==t_l_brace||tag==t_colon||tag==t_kw_true||tag==t_kw_false||tag==t_kw_spark||tag==t_kw_par_spark||tag==t_kw_par_reduce; }
fn type_atom_tag(tag: Tag) -> bool { return tag==t_identifier||tag==t_type_identifier||tag==t_intrinsic||tag==t_l_paren||tag==t_l_bracket||tag==t_l_brace||tag==t_caret||tag==t_symbol; }
fn packed_bracket_at(p: Parser&,source: const u8[:],tokens: const Token[:],offset: i64) -> bool {
 let idx=p.index+offset; if idx+1>=tokens.len { return false; }
 let t=tokens[idx]; let next=tokens[idx+1];
 return t.tag==t_symbol&&next.tag==t_l_bracket&&t.end==next.start&&text(source,t)=="%";
}
fn seq_bracket_at(p: Parser&,source: const u8[:],tokens: const Token[:],offset: i64) -> bool {
 let idx=p.index+offset; if idx+1>=tokens.len { return false; }
 let t=tokens[idx]; let next=tokens[idx+1];
 return t.tag==t_symbol&&next.tag==t_l_bracket&&t.end==next.start&&text(source,t)=="~";
}
fn collection_bracket_at(p: Parser&,source: const u8[:],tokens: const Token[:],offset: i64) -> bool {
 return packed_bracket_at(p,source,tokens,offset)||seq_bracket_at(p,source,tokens,offset);
}
fn type_atom_at(p: Parser&,source: const u8[:],tokens: const Token[:],offset: i64) -> bool {
 let idx=p.index+offset; if idx>=tokens.len { return false; }
 let tag=tokens[idx].tag;
 if type_atom_tag(tag)||tag==t_star||tag==t_integer||tag==t_char_literal||tag==t_string { return true; }
 if tag==t_hash&&text(source,tokens[idx])=="#"&&peek(p,tokens,offset+1)==t_l_bracket { return true; }
 return false;
}
fn is_statement_tag(tag: ast::Tag) -> bool {
 return tag==a_let_stmt||tag==a_rebind_stmt||tag==a_use_stmt||tag==a_lazy_use_stmt||tag==a_iterator_bind||tag==a_function_return_stmt||tag==a_return_stmt||tag==a_break_stmt||tag==a_continue_stmt||tag==a_if_stmt||tag==a_if_let_stmt||tag==a_for_stmt||tag==a_range_stmt||tag==a_forever_stmt||tag==a_while_stmt||tag==a_while_let_stmt||tag==a_handler_stmt||tag==a_comptime_for||tag==a_comptime_if||tag==a_value_decl;
}
fn pattern_tag(tag: Tag) -> bool { return tag==t_identifier||tag==t_integer||tag==t_char_literal||tag==t_string||tag==t_template_string||tag==t_hash||tag==t_caret||tag==t_l_paren||tag==t_l_bracket||tag==t_l_brace||tag==t_kw_true||tag==t_kw_false; }
fn parser_context(pool: squid_parse_symbols::Pool&,tree: Tree&,source_len: u32) -> Parser {
 return Parser {pool:pool,tree:tree,source_len:source_len};
}
fn append_u32_decimal(buf: Scratchu8Buffer&, value: u32) {
 if value == 0 { buf.push('0'); return; }
 var digits: u8[12] = [0; 12];
 var n: i64 = 0;
 var v = value;
 while v > 0 { digits[n] = ('0' as u8) + ((v % 10) as u8); v /= 10; n += 1; }
 while n > 0 { n -= 1; buf.push(digits[n]); }
}
recursive fn derive_param_is_data_in(tree: const Tree&, pool: const squid_parse_symbols::Pool&, ty_id: Id, name_sym: Symbol, depth: i64) -> bool {
 if ty_id == 0 || depth > 32 { return false; }
 let n = tree.node(ty_id);
 if n.tag == a_type_name { return n.a == name_sym; }
 if n.tag == a_group || n.tag == a_type_usage { return derive_param_is_data_in(tree, pool, n.a, name_sym, depth + 1); }
 if n.tag == a_type_apply {
  // Skip length arg of @storage.SizedArray / @storage.MinArray / @storage.Index
  let h = tree.node(n.a);
  if h.tag == a_type_name {
   let hs = pool.get(h.a);
   if hs == "@storage.SizedArray" || hs == "@storage.SizedView" || hs == "@storage.MinArray" || hs == "@storage.Index" {
    return false;
   }
  }
  return derive_param_is_data_in(tree, pool, n.a, name_sym, depth + 1) || derive_param_is_data_in(tree, pool, n.b, name_sym, depth + 1);
 }
 if n.tag == a_type_function {
  return derive_param_is_data_in(tree, pool, n.a, name_sym, depth + 1) || derive_param_is_data_in(tree, pool, n.b, name_sym, depth + 1);
 }
 if n.tag == a_type_product || n.tag == a_type_array {
  for ch in tree.children(ty_id) {
   if derive_param_is_data_in(tree, pool, ch, name_sym, depth + 1) { return true; }
  }
  return false;
 }
 if n.tag == a_type_record {
  for ch in tree.children(ty_id) {
   if derive_param_is_data_in(tree, pool, tree.node(ch).b, name_sym, depth + 1) { return true; }
  }
  return false;
 }
 if n.tag == a_type_field { return derive_param_is_data_in(tree, pool, n.b, name_sym, depth + 1); }
 return false;
}
fn append_derive_type_sig(buf: Scratchu8Buffer&, tree: const Tree&, pool: const squid_parse_symbols::Pool&, type_name: const u8[:], params: List, paren_if_applied: bool) {
 let pnodes = tree.list(params);
 if pnodes.len == 0 { buf.append(type_name); return; }
 if paren_if_applied { buf.push('('); }
 buf.append(type_name);
 for pid in pnodes {
  buf.push(' ');
  let pn = tree.node(pid);
  if pn.tag == a_type_name { buf.append(pool.get(pn.a)); }
  else if pn.tag == a_type_array {
   buf.push('[');
   for ch, ci in tree.children(pid) {
    if ci > 0 { buf.append(", "); }
    if tree.node(ch).tag == a_type_name { buf.append(pool.get(tree.node(ch).a)); }
   }
   buf.push(']');
  }
 }
 if paren_if_applied { buf.push(')'); }
}
fn collect_derive_data_params(tree: const Tree&, pool: const squid_parse_symbols::Pool&, params: List, ctors: const Id[:], out: ScratchIdBuffer&) {
 for pid in tree.list(params) {
  let pn = tree.node(pid);
  if pn.tag == a_type_name {
   let sp = pool.get(pn.a);
   if sp.len > 0 && sp[0] >= 'a' && sp[0] <= 'z' {
    var used = false;
    for cid in ctors {
     if derive_param_is_data_in(tree, pool, tree.node(cid).b, pn.a, 0) { used = true; break; }
    }
    if used { out.push(pn.a); }
   }
  } else if pn.tag == a_type_array {
   for ch in tree.children(pid) {
    let cn = tree.node(ch);
    if cn.tag == a_type_name {
     let sp = pool.get(cn.a);
     if sp.len > 0 && sp[0] >= 'a' && sp[0] <= 'z' {
      var used = false;
      for cid in ctors {
       if derive_param_is_data_in(tree, pool, tree.node(cid).b, cn.a, 0) { used = true; break; }
      }
      if used { out.push(cn.a); }
     }
    }
   }
  }
 }
}
fn append_derive_where(buf: Scratchu8Buffer&, pool: const squid_parse_symbols::Pool&, prefix: const u8[:], trait_name: const u8[:], data_params: const Id[:]) {
 if data_params.len == 0 { return; }
 buf.append(" where { ");
 for sym, idx in data_params {
  if idx > 0 { buf.append(", "); }
  buf.append(prefix);
  buf.append(trait_name);
  buf.push(' ');
  buf.append(pool.get(sym));
 }
 buf.append(" }");
}
fn derive_ctor_arity(tree: const Tree&, ctor_id: Id) -> i64, u8 {
 // Returns (field_count, kind): 0=nullary, 1=record, 2=tuple, 3=single, 4=unit_tuple
 let payload = tree.node(ctor_id).b;
 if payload == 0 { return 0, 0; }
 let pn = tree.node(payload);
 if pn.tag == a_type_record { return tree.children(payload).len, 1; }
 if pn.tag == a_type_product {
  let k = tree.children(payload).len;
  if k == 0 { return 0, 4; }
  return k, 2;
 }
 return 1, 3;
}
fn append_derive_ctor_pattern(buf: Scratchu8Buffer&, tree: const Tree&, pool: const squid_parse_symbols::Pool&, ctor_id: Id, var_prefix: const u8[:], wild: bool) {
 let cn = tree.node(ctor_id);
 let cname = pool.get(cn.a);
 buf.push('$');
 buf.append(cname);
 let arity, kind = derive_ctor_arity(tree, ctor_id);
 if kind == 0 { return; }
 if kind == 4 { buf.append(" ()"); return; }
 if wild { buf.append(" _"); return; }
 if kind == 1 {
  buf.append(" { ");
  for fld, fi in tree.children(cn.b) {
   if fi > 0 { buf.append(", "); }
   buf.append(pool.get(tree.node(fld).a));
   buf.append(": ");
   buf.append(var_prefix);
   append_u32_decimal(buf, fi as u32);
  }
  buf.append(" }");
  return;
 }
 if kind == 2 {
  buf.append(" (");
  for fi in 0..arity {
   if fi > 0 { buf.append(", "); }
   buf.append(var_prefix);
   append_u32_decimal(buf, fi as u32);
  }
  buf.push(')');
  return;
 }
 buf.push(' ');
 buf.append(var_prefix);
 buf.push('0');
}
fn append_derive_ctor_construct(buf: Scratchu8Buffer&, tree: const Tree&, pool: const squid_parse_symbols::Pool&, ctor_id: Id, var_prefix: const u8[:]) {
 let cn = tree.node(ctor_id);
 let cname = pool.get(cn.a);
 buf.push('$');
 buf.append(cname);
 let arity, kind = derive_ctor_arity(tree, ctor_id);
 if kind == 0 { return; }
 if kind == 4 { buf.append(" ()"); return; }
 if kind == 1 {
  buf.append(" { ");
  for fld, fi in tree.children(cn.b) {
   if fi > 0 { buf.append(", "); }
   buf.append(pool.get(tree.node(fld).a));
   buf.append(": ");
   buf.append(var_prefix);
   append_u32_decimal(buf, fi as u32);
  }
  buf.append(" }");
  return;
 }
 if kind == 2 {
  buf.append(" (");
  for fi in 0..arity {
   if fi > 0 { buf.append(", "); }
   buf.append(var_prefix);
   append_u32_decimal(buf, fi as u32);
  }
  buf.push(')');
  return;
 }
 buf.push(' ');
 buf.append(var_prefix);
 buf.push('0');
}
fn split_trait_spelling(full: const u8[:]) -> const u8[:], const u8[:] {
 var dot: i64 = -1;
 for i in 0..full.len { if full[i] == '.' { dot = i; } }
 if dot < 0 { return "", full; }
 return full[..dot + 1], full[dot + 1..];
}
// `let __tl = case __l of` with the number of each constructor of `value`, which is `__l` or `__r`.
fn append_derive_numbers(buf: Scratchu8Buffer&, tree: const Tree&, pool: const squid_parse_symbols::Pool&, ctors: const Id[:], value: const u8[:]) {
 buf.append("  let __t");
 buf.push(value[2]);
 buf.append(" = case ");
 buf.append(value);
 buf.append(" of\n");
 for cid, ci in ctors {
  buf.append("    ");
  append_derive_ctor_pattern(buf, tree, pool, cid, "__x", true);
  buf.append(" => ");
  append_u32_decimal(buf, ci as u32);
  buf.append("u32\n");
 }
}
fn emit_derive_eq(buf: Scratchu8Buffer&, tree: const Tree&, pool: const squid_parse_symbols::Pool&, root: Id, type_name: const u8[:], params: List, ctors: const Id[:], data_params: const Id[:], prefix: const u8[:]) {
 buf.append("func __derive_eq_");
 append_u32_decimal(buf, root);
 buf.append(" (__l: ");
 append_derive_type_sig(buf, tree, pool, type_name, params, false);
 buf.append(") -> (__r: ");
 append_derive_type_sig(buf, tree, pool, type_name, params, false);
 buf.append("): Bool");
 append_derive_where(buf, pool, prefix, "Eq", data_params);
 buf.append(" =>\n");
 if ctors.len == 1 {
  let arity, _ = derive_ctor_arity(tree, ctors[0]);
  if arity == 0 {
   buf.append("  return true\n");
  } else {
   buf.append("  let ");
   append_derive_ctor_pattern(buf, tree, pool, ctors[0], "__l", false);
   buf.append(" = __l\n  let ");
   append_derive_ctor_pattern(buf, tree, pool, ctors[0], "__r", false);
   buf.append(" = __r\n  return ");
   for fi in 0..arity {
    if fi > 0 { buf.append(" and "); }
    buf.push('(');
    buf.append(prefix);
    buf.append("Eq.eq __l");
    append_u32_decimal(buf, fi as u32);
    buf.append(" __r");
    append_u32_decimal(buf, fi as u32);
    buf.push(')');
   }
   buf.push('\n');
  }
 } else {
  // The numbers of the constructors differ or decide. What they hold only counts if they are the same.
  append_derive_numbers(buf, tree, pool, ctors, "__l");
  append_derive_numbers(buf, tree, pool, ctors, "__r");
  var holding: i64 = 0;
  for cid in ctors {
   let arity, _ = derive_ctor_arity(tree, cid);
   if arity != 0 { holding += 1; }
  }
  if holding == 0 {
   buf.append("  return __tl == __tr\n");
  } else {
   buf.append("  if __tl != __tr: return false\n  return case __l, __r of\n");
   for cid in ctors {
    let arity, _ = derive_ctor_arity(tree, cid);
    if arity == 0 { continue; }
    buf.append("    ");
    append_derive_ctor_pattern(buf, tree, pool, cid, "__l", false);
    buf.append(", ");
    append_derive_ctor_pattern(buf, tree, pool, cid, "__r", false);
    buf.append(" => ");
    for fi in 0..arity {
     if fi > 0 { buf.append(" and "); }
     buf.push('(');
     buf.append(prefix);
     buf.append("Eq.eq __l");
     append_u32_decimal(buf, fi as u32);
     buf.append(" __r");
     append_u32_decimal(buf, fi as u32);
     buf.push(')');
    }
    buf.push('\n');
   }
   buf.append("    _, _ => true\n");
  }
 }
 buf.append("const ");
 buf.append(type_name);
 buf.append(".Eq: ");
 buf.append(prefix);
 buf.append("Eq ");
 append_derive_type_sig(buf, tree, pool, type_name, params, true);
 append_derive_where(buf, pool, prefix, "Eq", data_params);
 buf.append(" = { eq: __derive_eq_");
 append_u32_decimal(buf, root);
 buf.append(" }\n");
}
fn emit_derive_hash(buf: Scratchu8Buffer&, tree: const Tree&, pool: const squid_parse_symbols::Pool&, root: Id, type_name: const u8[:], params: List, ctors: const Id[:], data_params: const Id[:], prefix: const u8[:], is_opaque: bool) {
 buf.append("func __derive_hash_");
 append_u32_decimal(buf, root);
 buf.append(" (__v: ");
 append_derive_type_sig(buf, tree, pool, type_name, params, false);
 buf.append("): U64");
 append_derive_where(buf, pool, prefix, "Hash", data_params);
 buf.append(" =>\n");
 if ctors.len == 1 {
  let arity, kind = derive_ctor_arity(tree, ctors[0]);
  if is_opaque && kind == 3 {
   buf.append("  let ");
   append_derive_ctor_pattern(buf, tree, pool, ctors[0], "__f", false);
   buf.append(" = __v\n  return ");
   buf.append(prefix);
   buf.append("Hash.hash __f0\n");
  } else if arity == 0 {
   buf.append("  return 0x9e3779b97f4a7c15u64\n");
  } else {
   buf.append("  let ");
   append_derive_ctor_pattern(buf, tree, pool, ctors[0], "__f", false);
   buf.append(" = __v\n  let __h: U64 = 0x9e3779b97f4a7c15u64\n");
   for fi in 0..arity {
    buf.append("  __h := (self * 0x517cc1b727220a95u64) ^ (");
    buf.append(prefix);
    buf.append("Hash.hash __f");
    append_u32_decimal(buf, fi as u32);
    buf.append(" + 0x9e3779b97f4a7c15u64 + (self << 6u64) + (self >> 2u64))\n");
   }
   buf.append("  return __h\n");
  }
 } else {
  buf.append("  return case __v of\n");
  for cid, ci in ctors {
   let arity, _ = derive_ctor_arity(tree, cid);
   buf.append("    ");
   append_derive_ctor_pattern(buf, tree, pool, cid, "__f", false);
   buf.append(" => do:\n      let __h: U64 = ");
   append_u32_decimal(buf, (ci + 1) as u32);
   buf.append("u64 * 0x9e3779b97f4a7c15u64\n");
   for fi in 0..arity {
    buf.append("      __h := (self * 0x517cc1b727220a95u64) ^ (");
    buf.append(prefix);
    buf.append("Hash.hash __f");
    append_u32_decimal(buf, fi as u32);
    buf.append(" + 0x9e3779b97f4a7c15u64 + (self << 6u64) + (self >> 2u64))\n");
   }
   buf.append("      return __h\n");
  }
 }
 buf.append("const ");
 buf.append(type_name);
 buf.append(".Hash: ");
 buf.append(prefix);
 buf.append("Hash ");
 append_derive_type_sig(buf, tree, pool, type_name, params, true);
 append_derive_where(buf, pool, prefix, "Hash", data_params);
 buf.append(" = { hash: __derive_hash_");
 append_u32_decimal(buf, root);
 buf.append(" }\n");
}
fn emit_derive_ord(buf: Scratchu8Buffer&, tree: const Tree&, pool: const squid_parse_symbols::Pool&, root: Id, type_name: const u8[:], params: List, ctors: const Id[:], data_params: const Id[:], prefix: const u8[:]) {
 buf.append("func __derive_cmp_");
 append_u32_decimal(buf, root);
 buf.append(" (__l: ");
 append_derive_type_sig(buf, tree, pool, type_name, params, false);
 buf.append(") -> (__r: ");
 append_derive_type_sig(buf, tree, pool, type_name, params, false);
 buf.append("): _");
 append_derive_where(buf, pool, prefix, "Ord", data_params);
 buf.append(" =>\n");
 if ctors.len == 1 {
  let arity, _ = derive_ctor_arity(tree, ctors[0]);
  if arity == 0 {
   buf.append("  return ");
   buf.append(prefix);
   buf.append("Ord.cmp 0u32 0u32\n");
  } else {
   buf.append("  let ");
   append_derive_ctor_pattern(buf, tree, pool, ctors[0], "__l", false);
   buf.append(" = __l\n  let ");
   append_derive_ctor_pattern(buf, tree, pool, ctors[0], "__r", false);
   buf.append(" = __r\n");
   for fi in 0..(arity - 1) {
    buf.append("  let __c");
    append_u32_decimal(buf, fi as u32);
    buf.append(" = ");
    buf.append(prefix);
    buf.append("Ord.cmp __l");
    append_u32_decimal(buf, fi as u32);
    buf.append(" __r");
    append_u32_decimal(buf, fi as u32);
    buf.append("\n  if not __c");
    append_u32_decimal(buf, fi as u32);
    buf.append(".is_equal:\n    return __c");
    append_u32_decimal(buf, fi as u32);
    buf.push('\n');
   }
   buf.append("  return ");
   buf.append(prefix);
   buf.append("Ord.cmp __l");
   append_u32_decimal(buf, (arity - 1) as u32);
   buf.append(" __r");
   append_u32_decimal(buf, (arity - 1) as u32);
   buf.push('\n');
  }
 } else {
  append_derive_numbers(buf, tree, pool, ctors, "__l");
  append_derive_numbers(buf, tree, pool, ctors, "__r");
  buf.append("  let __tc = ");
  buf.append(prefix);
  buf.append("Ord.cmp __tl __tr\n  if not __tc.is_equal:\n    return __tc\n  return case __l, __r of\n");
  for cid in ctors {
   let arity, _ = derive_ctor_arity(tree, cid);
   buf.append("    ");
   append_derive_ctor_pattern(buf, tree, pool, cid, "__l", false);
   buf.append(", ");
   append_derive_ctor_pattern(buf, tree, pool, cid, "__r", false);
   buf.append(" => ");
   if arity == 0 {
    buf.append("__tc\n");
   } else if arity == 1 {
    buf.append(prefix);
    buf.append("Ord.cmp __l0 __r0\n");
   } else {
    buf.append("do:\n");
    for fi in 0..(arity - 1) {
     buf.append("      let __c");
     append_u32_decimal(buf, fi as u32);
     buf.append(" = ");
     buf.append(prefix);
     buf.append("Ord.cmp __l");
     append_u32_decimal(buf, fi as u32);
     buf.append(" __r");
     append_u32_decimal(buf, fi as u32);
     buf.append("\n      if not __c");
     append_u32_decimal(buf, fi as u32);
     buf.append(".is_equal:\n        return __c");
     append_u32_decimal(buf, fi as u32);
     buf.push('\n');
    }
    buf.append("      return ");
    buf.append(prefix);
    buf.append("Ord.cmp __l");
    append_u32_decimal(buf, (arity - 1) as u32);
    buf.append(" __r");
    append_u32_decimal(buf, (arity - 1) as u32);
    buf.push('\n');
   }
  }
  buf.append("    _, _ => __tc\n");
 }
 buf.append("const ");
 buf.append(type_name);
 buf.append(".Ord: ");
 buf.append(prefix);
 buf.append("Ord ");
 append_derive_type_sig(buf, tree, pool, type_name, params, true);
 append_derive_where(buf, pool, prefix, "Ord", data_params);
 buf.append(" = { cmp: __derive_cmp_");
 append_u32_decimal(buf, root);
 buf.append(" }\n");
}
fn emit_derive_codec(buf: Scratchu8Buffer&, tree: const Tree&, pool: const squid_parse_symbols::Pool&, root: Id, type_name: const u8[:], params: List, ctors: const Id[:], data_params: const Id[:], prefix: const u8[:], is_opaque: bool) {
 buf.append("func __derive_encode_");
 append_u32_decimal(buf, root);
 buf.append(" (__v: ");
 append_derive_type_sig(buf, tree, pool, type_name, params, false);
 buf.append("): #[U32]");
 append_derive_where(buf, pool, prefix, "Codec", data_params);
 buf.append(" =>\n");
 if ctors.len == 1 && is_opaque {
  let _, kind = derive_ctor_arity(tree, ctors[0]);
  if kind == 3 {
   buf.append("  let ");
   append_derive_ctor_pattern(buf, tree, pool, ctors[0], "__f", false);
   buf.append(" = __v\n  return ");
   buf.append(prefix);
   buf.append("Codec.encode __f0\n");
   buf.append("func __derive_decode_");
   append_u32_decimal(buf, root);
   buf.append(" (__w: #[U32]): Maybe ");
   append_derive_type_sig(buf, tree, pool, type_name, params, true);
   append_derive_where(buf, pool, prefix, "Codec", data_params);
   buf.append(" =>\n  case ");
   buf.append(prefix);
   buf.append("Codec.decode __w of\n    $Just __f0 => $Just (");
   append_derive_ctor_construct(buf, tree, pool, ctors[0], "__f");
   buf.append(")\n    $Nothing => $Nothing\n");
     buf.append("const ");
   buf.append(type_name);
   buf.append(".Codec: ");
   buf.append(prefix);
   buf.append("Codec ");
   append_derive_type_sig(buf, tree, pool, type_name, params, true);
   append_derive_where(buf, pool, prefix, "Codec", data_params);
   buf.append(" = { encode: __derive_encode_");
   append_u32_decimal(buf, root);
   buf.append(", decode: __derive_decode_");
   append_u32_decimal(buf, root);
   buf.append(" }\n");
   return;
  }
 }
 buf.append("  return case __v of\n");
 for cid, ci in ctors {
  let arity, _ = derive_ctor_arity(tree, cid);
  buf.append("    ");
  append_derive_ctor_pattern(buf, tree, pool, cid, "__f", false);
  buf.append(" => do:\n      let __out: #[U32] = #[");
  append_u32_decimal(buf, ci as u32);
  buf.append("u32]\n");
  for fi in 0..arity {
   buf.append("      let __fw");
   append_u32_decimal(buf, fi as u32);
   buf.append(" = ");
   buf.append(prefix);
   buf.append("Codec.encode __f");
   append_u32_decimal(buf, fi as u32);
   buf.append("\n      __out := @storage.push self __fw");
   append_u32_decimal(buf, fi as u32);
   buf.append(".length\n      __out := @storage.extend self __fw");
   append_u32_decimal(buf, fi as u32);
   buf.push('\n');
  }
  buf.append("      return __out\n");
 }
 buf.append("func __derive_decode_");
 append_u32_decimal(buf, root);
 buf.append(" (__w: #[U32]): Maybe ");
 append_derive_type_sig(buf, tree, pool, type_name, params, true);
 append_derive_where(buf, pool, prefix, "Codec", data_params);
 buf.append(" =>\n  let $Just __tag = __w.get 0 else:\n    return $Nothing\n");
 for cid, ci in ctors {
  let arity, _ = derive_ctor_arity(tree, cid);
  buf.append("  if __tag == ");
  append_u32_decimal(buf, ci as u32);
  buf.append("u32:\n");
  if arity == 0 {
   buf.append("    if __w.length != 1:\n      return $Nothing\n    return $Just (");
   append_derive_ctor_construct(buf, tree, pool, cid, "__f");
   buf.append(")\n");
  } else {
   buf.append("    let __cur = 1\n");
   for fi in 0..arity {
    buf.append("    let $Just __len");
    append_u32_decimal(buf, fi as u32);
    buf.append(" = __w.get __cur else:\n      return $Nothing\n    __cur := self + 1\n    if __len");
    append_u32_decimal(buf, fi as u32);
    buf.append(" > __w.length - __cur:\n      return $Nothing\n    let $Just __f");
    append_u32_decimal(buf, fi as u32);
    buf.append(" = ");
    buf.append(prefix);
    buf.append("Codec.decode (@array.slice __w __cur __len");
    append_u32_decimal(buf, fi as u32);
    buf.append(") else:\n      return $Nothing\n    __cur := self + __len");
    append_u32_decimal(buf, fi as u32);
    buf.push('\n');
   }
   buf.append("    if __cur != __w.length:\n      return $Nothing\n    return $Just (");
   append_derive_ctor_construct(buf, tree, pool, cid, "__f");
   buf.append(")\n");
  }
 }
 buf.append("  return $Nothing\n");
 buf.append("const ");
 buf.append(type_name);
 buf.append(".Codec: ");
 buf.append(prefix);
 buf.append("Codec ");
 append_derive_type_sig(buf, tree, pool, type_name, params, true);
 append_derive_where(buf, pool, prefix, "Codec", data_params);
 buf.append(" = { encode: __derive_encode_");
 append_u32_decimal(buf, root);
 buf.append(", decode: __derive_decode_");
 append_u32_decimal(buf, root);
 buf.append(" }\n");
}
fn emit_derive_format(buf: Scratchu8Buffer&, tree: const Tree&, pool: const squid_parse_symbols::Pool&, root: Id, type_name: const u8[:], params: List, ctors: const Id[:], data_params: const Id[:], prefix: const u8[:]) {
 buf.append("func __derive_format_");
 append_u32_decimal(buf, root);
 buf.append(" (__v: ");
 append_derive_type_sig(buf, tree, pool, type_name, params, false);
 buf.append("): #[U32]");
 append_derive_where(buf, pool, prefix, "Format", data_params);
 buf.append(" =>\n  return case __v of\n");
 for cid in ctors {
  let cn = tree.node(cid);
  let cname = pool.get(cn.a);
  let arity, kind = derive_ctor_arity(tree, cid);
  buf.append("    ");
  append_derive_ctor_pattern(buf, tree, pool, cid, "__f", false);
  buf.append(" => ");
  if kind == 0 {
   buf.append("\"$");
   buf.append(cname);
   buf.append("\"\n");
  } else if kind == 4 {
   buf.append("\"$");
   buf.append(cname);
   buf.append(" ()\"\n");
  } else if kind == 1 && arity == 0 {
   buf.append("\"$");
   buf.append(cname);
   buf.append(" {}\"\n");
  } else if kind == 1 {
   let flds = tree.children(cn.b);
   buf.append("do:\n      let __out: #[U32] = \"$");
   buf.append(cname);
   buf.append(" { ");
   buf.append(pool.get(tree.node(flds[0]).a));
   buf.append(": \"\n");
   for fld, fi in flds {
    if fi > 0 {
     buf.append("      let __s");
     append_u32_decimal(buf, fi as u32);
     buf.append(": #[U32] = \", ");
     buf.append(pool.get(tree.node(fld).a));
     buf.append(": \"\n      __out := @storage.extend self __s");
     append_u32_decimal(buf, fi as u32);
     buf.push('\n');
    }
    buf.append("      __out := @storage.extend self (");
    buf.append(prefix);
    buf.append("Format.format __f");
    append_u32_decimal(buf, fi as u32);
    buf.append(")\n");
   }
   buf.append("      let __end: #[U32] = \" }\"\n      __out := @storage.extend self __end\n      return __out\n");
  } else if kind == 2 {
   buf.append("do:\n      let __out: #[U32] = \"$");
   buf.append(cname);
   buf.append(" (\"\n");
   for fi in 0..arity {
    if fi > 0 {
     buf.append("      let __s");
     append_u32_decimal(buf, fi as u32);
     buf.append(": #[U32] = \", \"\n      __out := @storage.extend self __s");
     append_u32_decimal(buf, fi as u32);
     buf.push('\n');
    }
    buf.append("      __out := @storage.extend self (");
    buf.append(prefix);
    buf.append("Format.format __f");
    append_u32_decimal(buf, fi as u32);
    buf.append(")\n");
   }
   buf.append("      let __end: #[U32] = \")\"\n      __out := @storage.extend self __end\n      return __out\n");
  } else {
   buf.append("do:\n      let __out: #[U32] = \"$");
   buf.append(cname);
   buf.append(" \"\n      __out := @storage.extend self (");
   buf.append(prefix);
   buf.append("Format.format __f0)\n      return __out\n");
  }
 }
 buf.append("const ");
 buf.append(type_name);
 buf.append(".Format: ");
 buf.append(prefix);
 buf.append("Format ");
 append_derive_type_sig(buf, tree, pool, type_name, params, true);
 append_derive_where(buf, pool, prefix, "Format", data_params);
 buf.append(" = { format: __derive_format_");
 append_u32_decimal(buf, root);
 buf.append(" }\n");
}
// Parse declarations written for one attribute. Every node takes the span of
// the attribute, so a diagnostic points at the source that asked for it.
fn add_generated_declarations(p: Parser&, pool: squid_parse_symbols::Pool&, tree: Tree&, text: const u8[:], publish: bool, attr_span: Span) -> Error {
 var sub_tokens: Token[>..<] = [];
 var sub_comments: Token[>..<] = [];
 var sub_diags: squid_parse_lexer::Diagnostic[>..<] = [];
 var lex_res = squid_parse_lexer::init(sub_tokens, sub_comments, sub_diags);
 let lerr = squid_parse_lexer::lex(text, lex_res);
 if lerr != Error.none || sub_diags.len != 0 { return lerr; }
 var sub_fn_params = ScratchIdBuffer {};
 var sub_p = parser_context(pool, tree, text.len as u32);
 sub_p.recorded .= p.recorded;
 sub_p.fn_params .= sub_fn_params;
 let synth_node_start = tree.nodes.len;
 while !at(sub_p, sub_tokens, t_eof) {
  newlines(sub_p, sub_tokens);
  if at(sub_p, sub_tokens, t_eof) { break; }
  let first_node = tree.nodes.len as Id;
  let decl_id = declaration(sub_p, text, sub_tokens, true, true);
  if sub_p.failure != Error.none { let err = sub_p.failure; sub_fn_params.deinit(); return err; }
  let generated_name=pool.get(tree.node(decl_id).a);
  let internal=generated_name.len>=9&&generated_name[..9]=="__derive_";
  let published=publish&&!internal;
  if internal||published {
   tree.declaration_traits.push(ast::DeclarationTraits{declaration:decl_id,private:internal,published:published,..});
  }
  tree.roots.push(decl_id);
  tree.declaration_nodes.push(ast::DeclarationNodes { decl_id, first_node, tree.nodes.len as Id });
  newlines(sub_p, sub_tokens);
 }
 for idx in synth_node_start..tree.spans.len {
  tree.spans.items[idx] = attr_span;
 }
 sub_fn_params.deinit();
 return tree.failure();
}
fn invalid_receiver(tree: Tree&, span: Span) -> Error {
 tree.diagnostics.push(ast::Diagnostic {code:c_receiver_parameter,start:span.start,end:span.end,has_declaration_origin:true,declaration_origin:span});
 return Error.none;
}
// Whether a type is spelled by an unqualified name. Forms such as `#[a]` and
// `*T` also have a named head, but no name in the source to declare under.
fn writtenTypeName(source: const u8[:], pool: const squid_parse_symbols::Pool&, tree: const Tree&, head: Id) -> bool {
 if tree.node(head).tag != a_type_name { return false; }
 let name = pool.get(tree.node(head).a);
 let start = tree.span(head).start as i64;
 if name.len == 0 || name[0] < 'A' || name[0] > 'Z' || start + name.len > source.len { return false; }
 for letter in name { if letter == '.' { return false; } }
 return source[start..start + name.len] == name;
}
// `@[receiver(dq)] func push (value: a) -> (dq: own Deque a): Deque a` also
// declares the method `Deque.push`. It takes `dq` first and the remaining
// parameters in their written order, then calls the function. The method is
// inline, so a dot call costs the same as calling the function.
fn synthesize_receiver_method(p: Parser&, source: const u8[:], tokens: const Token[:], pool: squid_parse_symbols::Pool&, tree: Tree&, root: Id) -> Error {
 if tree.node(root).tag != a_value_decl { return Error.none; }
 let decl = tree.value_decl(root);
 var receiver: Symbol = 0;
 var attr_span = tree.span(root);
 var present = false;
 for attr in tree.list(decl.attributes) {
  let name, found = ast::receiverAttr(tree, pool, attr);
  if !found { continue; }
  if present { return invalid_receiver(tree, tree.span(attr)); }
  present = true; receiver = name; attr_span = tree.span(attr);
 }
 if !present { return Error.none; }
 let name = pool.get(decl.name);
 if receiver == 0 || !decl.function_declaration || decl.exported { return invalid_receiver(tree, attr_span); }
 for letter in name { if letter == '.' { return invalid_receiver(tree, attr_span); } }
 // A method needs the receiver's type name and a plain name for each
 // parameter it passes on.
 var parameters = ScratchIdBuffer {};
 var chosen: Id = 0;
 var valid = true;
 var body = decl.body;
 while body != 0 && tree.node(body).tag == a_lambda {
  let id = tree.node(body).a;
  let parameter = tree.parameter(id);
  let flags = tree.extra.items[tree.node(id).c];
  if parameter.is_unit || parameter.pattern_bound || (flags & ast::stream_parameter) != 0 { valid = false; }
  // The method calls the function by name, so no parameter may hide it.
  if parameter.name == decl.name || pool.get(parameter.name) == "_" { valid = false; }
  if parameter.name == receiver { chosen = id; }
  parameters.push(id);
  body = tree.node(body).b;
  if parameter.requires_return { break; }
 }
 var head: Id = 0;
 if chosen != 0 { head = tree.parameter(chosen).annotation; }
 while head != 0 && (tree.node(head).tag == a_group || tree.node(head).tag == a_type_apply) { head = tree.node(head).a; }
 if !valid || head == 0 || !writtenTypeName(source, pool, tree, head) { parameters.deinit(); return invalid_receiver(tree, attr_span); }
 let last = tree.span(parameters.items[parameters.len - 1]).end;
 // Tokens are ordered, so search for the end of the parameters by halves.
 var low: i64 = 0;
 var high = tokens.len;
 while low < high { let middle = (low + high) / 2; if tokens[middle].start < last { low = middle + 1; } else { high = middle; } }
 var buf = Scratchu8Buffer {};
 buf.append("@[inline]\nfunc "); buf.append(pool.get(tree.node(head).a)); buf.push('.'); buf.append(name); buf.push(' ');
 let first = tree.span(chosen);
 buf.append(source[first.start as i64..first.end as i64]);
 for id in parameters.items {
  if id == chosen { continue; }
  let span = tree.span(id);
  buf.append(" -> "); buf.append(source[span.start as i64..span.end as i64]);
 }
 // Copy the result and constraints token by token, which leaves out comments
 // and line breaks.
 var previous = last;
 // Only a written result without `!` says that the function is pure.
 var pure = low < tokens.len && tokens[low].tag == t_colon;
 while low < tokens.len && tokens[low].tag != t_fat_arrow {
  let token = tokens[low];
  if token.tag == t_bang { pure = false; }
  low++;
  if token.end == token.start || token.tag == t_newline || token.tag == t_indent || token.tag == t_dedent { continue; }
  if token.start != previous { buf.push(' '); }
  buf.append(text(source, token));
  previous = token.end;
 }
 buf.push(' ');
 buf.append(if pure {"=> "} else {"=> return use "}); buf.append(name);
 for id in parameters.items { buf.push(' '); buf.append(pool.get(tree.parameter(id).name)); }
 buf.push('\n');
 parameters.deinit();
 let reported = tree.diagnostics.len;
 let err = add_generated_declarations(p, pool, tree, buf.items, ast::declaration_traits(tree, root).published, attr_span);
 buf.deinit();
 if err != Error.syntax { return err; }
 // Keep a signature that cannot be copied an error at the attribute.
 for index in reported..tree.diagnostics.len {
  tree.diagnostics.items[index].start = attr_span.start;
  tree.diagnostics.items[index].end = attr_span.end;
  tree.diagnostics.items[index].declaration_origin = attr_span;
 }
 return if tree.diagnostics.len == reported { invalid_receiver(tree, attr_span) } else { Error.none };
}
fn synthesize_derives_for_decl(p: Parser&, pool: squid_parse_symbols::Pool&, tree: Tree&, root: Id) -> Error {
 let dn = tree.node(root);
 if dn.tag != a_data_decl { return Error.none; }
 let attrs = List { tree.extra.items[dn.c + 2], tree.extra.items[dn.c + 3] };
 if attrs.len == 0 { return Error.none; }
 var trait_syms = ScratchIdBuffer {};
 var attr_span = tree.span(root);
 var found_derive = false;
 for attr_id in tree.list(attrs) {
  if tree.node(attr_id).tag != a_attribute { continue; }
  let payload = tree.node(attr_id).a;
  if payload == 0 { continue; }
  let pn = tree.node(payload);
  if pn.tag != a_apply || pn.a == 0 { continue; }
  let head = tree.node(pn.a);
  if head.tag != a_name || pool.get(head.a) != "derive" { continue; }
  found_derive = true;
  attr_span = tree.span(attr_id);
  var arg = pn.b;
  while arg != 0 && tree.node(arg).tag == a_group { arg = tree.node(arg).a; }
  if arg == 0 { continue; }
  if tree.node(arg).tag == a_product {
   for ch in tree.children(arg) {
    var item = ch;
    while item != 0 && tree.node(item).tag == a_group { item = tree.node(item).a; }
    if item != 0 && tree.node(item).tag == a_name { trait_syms.push(tree.node(item).a); }
   }
  } else if tree.node(arg).tag == a_name {
   trait_syms.push(tree.node(arg).a);
  }
 }
 if !found_derive || trait_syms.len == 0 { trait_syms.deinit(); return Error.none; }
 var is_opaque = false;
 if tree.declaration_traits.len > 0 {
  let tr = tree.declaration_traits.items[tree.declaration_traits.len - 1];
  if tr.declaration == root { is_opaque = tr.is_opaque; }
 }
 let params = List { tree.extra.items[dn.c], tree.extra.items[dn.c + 1] };
 let ctors = tree.children(dn.b);
 let type_name = pool.get(dn.a);
 var data_params = ScratchIdBuffer {};
 collect_derive_data_params(tree, pool, params, ctors, data_params);
 var buf = Scratchu8Buffer {};
 for tsym in trait_syms.items {
  let prefix, base = split_trait_spelling(pool.get(tsym));
  if base == "Eq" { emit_derive_eq(buf, tree, pool, root, type_name, params, ctors, data_params.items, prefix); }
  else if base == "Hash" { emit_derive_hash(buf, tree, pool, root, type_name, params, ctors, data_params.items, prefix, is_opaque); }
  else if base == "Ord" { emit_derive_ord(buf, tree, pool, root, type_name, params, ctors, data_params.items, prefix); }
  else if base == "Codec" { emit_derive_codec(buf, tree, pool, root, type_name, params, ctors, data_params.items, prefix, is_opaque); }
  else if base == "Format" { emit_derive_format(buf, tree, pool, root, type_name, params, ctors, data_params.items, prefix); }
 }
 data_params.deinit();
 trait_syms.deinit();
 if buf.len == 0 { buf.deinit(); return Error.none; }
 let published = ast::declaration_traits(tree, root).published;
 let err = add_generated_declarations(p, pool, tree, buf.items, published, attr_span);
 buf.deinit();
 return err;
}
fn parse_work(source: const u8[:],tokens: const Token[:],pool: squid_parse_symbols::Pool&,tree: Tree&,recorded:ScratchIdBuffer?) -> Error {
 if tokens.len > 64 {
  let est = tokens.len / 2 + 16;
  if tree.nodes.storage.len < est { let _ = tree.nodes.ensure(est); }
  if tree.spans.storage.len < est { let _ = tree.spans.ensure(est); }
  let extra_est = tokens.len / 4 + 16;
  if tree.extra.storage.len < extra_est { let _ = tree.extra.ensure(extra_est); }
 }
 var fn_params=ScratchIdBuffer {};
 var p=parser_context(pool,tree,source.len as u32);p.recorded .= recorded;p.fn_params .= fn_params;
 var declarations_seen=false; var body_declarations_seen=false;
 while !at(p,tokens,t_eof) {
  newlines(p,tokens); if at(p,tokens,t_eof) { break; } let before=p.index; let first_node=tree.nodes.len as Id;
  let root=declaration(p,source,tokens,declarations_seen,body_declarations_seen);
  if p.failure==Error.syntax { recover(p,tokens,before); continue; } if p.failure!=Error.none { let err=p.failure; fn_params.deinit(); return err; }
  tree.roots.push(root); tree.declaration_nodes.push(ast::DeclarationNodes {root,first_node,tree.nodes.len as Id});
  let derr=synthesize_derives_for_decl(p,pool,tree,root);
  if derr!=Error.none { fn_params.deinit(); return derr; }
  let rerr=synthesize_receiver_method(p,source,tokens,pool,tree,root);
  if rerr!=Error.none { fn_params.deinit(); return rerr; }
  let tag=tree.node(root).tag; if tag!=a_import_decl&&tag!=a_export_decl { declarations_seen=true; body_declarations_seen=true; }
  if !at(p,tokens,t_newline)&&!at(p,tokens,t_eof) { report(p,tokens,c_unexpected_token); recover(p,tokens,before); } newlines(p,tokens);
 }
 if p.template_helpers!=0 {
  let point=p.template_helper_point;
  let first=tree.nodes.len as Id;
  var binding_ids=ScratchIdBuffer {};
  if (p.template_helpers&1)!=0 {
   binding_ids.push(add(p,tokens,a_import_binding,intern(p,tokens,"match_start"),intern(p,tokens,"$sp_match_start"),0,point));
   binding_ids.push(add(p,tokens,a_import_binding,intern(p,tokens,"match_next"),intern(p,tokens,"$sp_match_next"),0,point));
   binding_ids.push(add(p,tokens,a_import_binding,intern(p,tokens,"match_capture"),intern(p,tokens,"$sp_match_capture"),0,point));
  }
  if (p.template_helpers&2)!=0 {
   binding_ids.push(add(p,tokens,a_import_binding,intern(p,tokens,"interp_start"),intern(p,tokens,"$sp_buf"),0,point));
   binding_ids.push(add(p,tokens,a_import_binding,intern(p,tokens,"interp_lit"),intern(p,tokens,"$sp_lit"),0,point));
   binding_ids.push(add(p,tokens,a_import_binding,intern(p,tokens,"interp_val"),intern(p,tokens,"$sp_val"),0,point));
   binding_ids.push(add(p,tokens,a_import_binding,intern(p,tokens,"interp_finish"),intern(p,tokens,"$sp_finish"),0,point));
  }
  let name=intern(p,tokens,"std/string_pattern");
  let bindings=list(p,tokens,binding_ids.items);
  binding_ids.deinit();
  let metadata=extra(p,tokens,[bindings.len,0 as u32,point,point,point,point]);
  let imported=add(p,tokens,a_import_decl,name,bindings.start,metadata,point);
  if p.failure!=Error.none { let err=p.failure; fn_params.deinit(); return err; }
  p.tree.spans.items[imported].end=point;
  tree.roots.push(imported);
  tree.declaration_nodes.push(ast::DeclarationNodes {imported,first,tree.nodes.len as Id});
 }
 fn_params.deinit();
 return tree.failure();
}
fn parse_with_recorded(source: const u8[:],tokens: const Token[:],pool: squid_parse_symbols::Pool&,tree: Tree&,recorded:ScratchIdBuffer?=null) -> Error {
 return parse_work(source,tokens,pool,tree,recorded);
}
fn parse(source: const u8[:],tokens: const Token[:],pool: squid_parse_symbols::Pool&,tree: Tree&) -> Error { return parse_work(source,tokens,pool,tree,null); }

struct ScratchIdBuffer { storage: Id[:]=default<Id[:]>(),items: Id[:]=default<Id[:]>(),len: i64=0,failure: Error=Error.none }
reusable[] var pool_ScratchIdBuffer: Id[>..]=[];
fn ensure(self_: ScratchIdBuffer&,minimum: i64) -> Error { return buffers::ensureChecked(self_, minimum, pool_ScratchIdBuffer); }
fn push(self_: ScratchIdBuffer&,value: Id) { buffers::pushChecked(self_, value, pool_ScratchIdBuffer); }
fn append(self_: ScratchIdBuffer&,values: const Id[:]) { buffers::appendChecked(self_, values, pool_ScratchIdBuffer); }
fn resize(self_: ScratchIdBuffer&,length: i64) { buffers::resize(self_,length); self_.len=length; }
fn resize(self_: ScratchIdBuffer&,length: i64,value: Id) { buffers::resizeFill(self_, length, value); }
fn clear(self_: ScratchIdBuffer&) { buffers::clear(self_); self_.len=0; self_.failure=Error.none; }
fn deinit(self_: ScratchIdBuffer&) { buffers::deinit(self_,pool_ScratchIdBuffer); self_.len=0; self_.failure=Error.none; }
struct ScratchQualifierBuffer { storage: Qualifier[:]=default<Qualifier[:]>(),items: Qualifier[:]=default<Qualifier[:]>(),len: i64=0,failure: Error=Error.none }
reusable[] var pool_ScratchQualifierBuffer: Qualifier[>..]=[];
fn ensure(self_: ScratchQualifierBuffer&,minimum: i64) -> Error { return buffers::ensureChecked(self_, minimum, pool_ScratchQualifierBuffer); }
fn push(self_: ScratchQualifierBuffer&,value: Qualifier) { buffers::pushChecked(self_, value, pool_ScratchQualifierBuffer); }
fn append(self_: ScratchQualifierBuffer&,values: const Qualifier[:]) { buffers::appendChecked(self_, values, pool_ScratchQualifierBuffer); }
fn resize(self_: ScratchQualifierBuffer&,length: i64) { buffers::resize(self_,length); self_.len=length; }
fn resize(self_: ScratchQualifierBuffer&,length: i64,value: Qualifier) { buffers::resizeFill(self_, length, value); }
fn clear(self_: ScratchQualifierBuffer&) { buffers::clear(self_); self_.len=0; self_.failure=Error.none; }
fn deinit(self_: ScratchQualifierBuffer&) { buffers::deinit(self_,pool_ScratchQualifierBuffer); self_.len=0; self_.failure=Error.none; }
struct ScratchOperatorBuffer { storage: Operator[:]=default<Operator[:]>(),items: Operator[:]=default<Operator[:]>(),len: i64=0,failure: Error=Error.none }
reusable[] var pool_ScratchOperatorBuffer: Operator[>..]=[];
fn ensure(self_: ScratchOperatorBuffer&,minimum: i64) -> Error { return buffers::ensureChecked(self_, minimum, pool_ScratchOperatorBuffer); }
fn push(self_: ScratchOperatorBuffer&,value: Operator) { buffers::pushChecked(self_, value, pool_ScratchOperatorBuffer); }
fn append(self_: ScratchOperatorBuffer&,values: const Operator[:]) { buffers::appendChecked(self_, values, pool_ScratchOperatorBuffer); }
fn resize(self_: ScratchOperatorBuffer&,length: i64) { buffers::resize(self_,length); self_.len=length; }
fn resize(self_: ScratchOperatorBuffer&,length: i64,value: Operator) { buffers::resizeFill(self_, length, value); }
fn clear(self_: ScratchOperatorBuffer&) { buffers::clear(self_); self_.len=0; self_.failure=Error.none; }
fn deinit(self_: ScratchOperatorBuffer&) { buffers::deinit(self_,pool_ScratchOperatorBuffer); self_.len=0; self_.failure=Error.none; }
struct ScratchLambdaParameterBuffer { storage: LambdaParameter[:]=default<LambdaParameter[:]>(),items: LambdaParameter[:]=default<LambdaParameter[:]>(),len: i64=0,failure: Error=Error.none }
reusable[] var pool_ScratchLambdaParameterBuffer: LambdaParameter[>..]=[];
fn ensure(self_: ScratchLambdaParameterBuffer&,minimum: i64) -> Error { return buffers::ensureChecked(self_, minimum, pool_ScratchLambdaParameterBuffer); }
fn push(self_: ScratchLambdaParameterBuffer&,value: LambdaParameter) { buffers::pushChecked(self_, value, pool_ScratchLambdaParameterBuffer); }
fn append(self_: ScratchLambdaParameterBuffer&,values: const LambdaParameter[:]) { buffers::appendChecked(self_, values, pool_ScratchLambdaParameterBuffer); }
fn resize(self_: ScratchLambdaParameterBuffer&,length: i64) { buffers::resize(self_,length); self_.len=length; }
fn resize(self_: ScratchLambdaParameterBuffer&,length: i64,value: LambdaParameter) { buffers::resizeFill(self_, length, value); }
fn clear(self_: ScratchLambdaParameterBuffer&) { buffers::clear(self_); self_.len=0; self_.failure=Error.none; }
fn deinit(self_: ScratchLambdaParameterBuffer&) { buffers::deinit(self_,pool_ScratchLambdaParameterBuffer); self_.len=0; self_.failure=Error.none; }
struct Scratchu8Buffer { storage: u8[:]=default<u8[:]>(),items: u8[:]=default<u8[:]>(),len: i64=0,failure: Error=Error.none }
reusable[] var pool_Scratchu8Buffer: u8[>..]=[];
fn ensure(self_: Scratchu8Buffer&,minimum: i64) -> Error { return buffers::ensureChecked(self_, minimum, pool_Scratchu8Buffer); }
fn push(self_: Scratchu8Buffer&,value: u8) { buffers::pushChecked(self_, value, pool_Scratchu8Buffer); }
fn append(self_: Scratchu8Buffer&,values: const u8[:]) { buffers::appendChecked(self_, values, pool_Scratchu8Buffer); }
fn resize(self_: Scratchu8Buffer&,length: i64) { buffers::resize(self_,length); self_.len=length; }
fn resize(self_: Scratchu8Buffer&,length: i64,value: u8) { buffers::resizeFill(self_, length, value); }
fn clear(self_: Scratchu8Buffer&) { buffers::clear(self_); self_.len=0; self_.failure=Error.none; }
fn deinit(self_: Scratchu8Buffer&) { buffers::deinit(self_,pool_Scratchu8Buffer); self_.len=0; self_.failure=Error.none; }
struct ScratchTokenBuffer { storage: Token[:]=default<Token[:]>(),items: Token[:]=default<Token[:]>(),len: i64=0,failure: Error=Error.none }
reusable[] var pool_ScratchTokenBuffer: Token[>..]=[];
fn ensure(self_: ScratchTokenBuffer&,minimum: i64) -> Error { return buffers::ensureChecked(self_, minimum, pool_ScratchTokenBuffer); }
fn push(self_: ScratchTokenBuffer&,value: Token) { buffers::pushChecked(self_, value, pool_ScratchTokenBuffer); }
fn clear(self_: ScratchTokenBuffer&) { buffers::clear(self_); self_.len=0; self_.failure=Error.none; }
fn deinit(self_: ScratchTokenBuffer&) { buffers::deinit(self_,pool_ScratchTokenBuffer); self_.len=0; self_.failure=Error.none; }
