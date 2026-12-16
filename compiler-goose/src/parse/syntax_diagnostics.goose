// Source contract: syntax diagnostics.
namespace squid_parse_syntax_diagnostics;
namespace ast = squid_parse_ast;
namespace token = squid_parse_token;
import .ast;
import .lexer;
import .token;
import support.error;
type Cause=u32;
let grammar: Cause=0; let delimiter: Cause=1; let lexical_cause: Cause=2; let native_detail: Cause=3;
struct Publication {
 cause: Cause, code: const u8[:], span: ast::Span, message: const u8[:],
 has_expected_token: bool=false, expected_token: token::Tag=0,
 has_actual_token: bool=false, actual_token: token::Tag=0
}
fn grammar_failure(code: ast::Code) -> bool {
 return code==ast::code_expected_token||code==ast::code_expected_expression||code==ast::code_expected_type||code==ast::code_expected_pattern||code==ast::code_unexpected_token||code==ast::code_GPU_FRONTEND_SYNTAX_ERROR;
}
fn closer(tag: token::Tag) -> token::Tag,bool {
 if tag==token::l_paren { return token::r_paren,true; }
 if tag==token::l_bracket { return token::r_bracket,true; }
 if tag==token::l_brace { return token::r_brace,true; } return 0,false;
}
fn closing(tag: token::Tag) -> bool { return tag==token::r_paren||tag==token::r_bracket||tag==token::r_brace; }
fn surface_token_name(tag: token::Tag) -> const u8[:] {
 if tag==token::eof { return "end of file"; }
 if tag==token::identifier { return "an identifier"; }
 if tag==token::type_identifier { return "a type name"; }
 if tag==token::integer { return "an integer literal"; }
 if tag==token::float { return "a float literal"; }
 if tag==token::string { return "a string literal"; }
 if tag==token::intrinsic { return "an intrinsic"; }
 if tag==token::symbol { return "an operator"; }
 if tag==token::comment { return "a comment"; }
 if tag==token::l_paren { return "'('"; }
 if tag==token::r_paren { return "')'"; }
 if tag==token::l_bracket { return "'['"; }
 if tag==token::r_bracket { return "']'"; }
 if tag==token::l_brace { return "'{'"; }
 if tag==token::r_brace { return "'}'"; }
 if tag==token::comma { return "','"; }
 if tag==token::dot { return "'.'"; }
 if tag==token::selector { return "a field selector"; }
 if tag==token::dot_dot { return "'..'"; }
 if tag==token::colon { return "':'"; }
 if tag==token::colon_equal { return "':='"; }
 if tag==token::arrow { return "'->'"; }
 if tag==token::fat_arrow { return "'=>'"; }
 if tag==token::left_arrow { return "'<-'"; }
 if tag==token::left_tilde { return "'<~'"; }
 if tag==token::hash { return "'#'"; }
 if tag==token::at { return "'@'"; }
 if tag==token::ellipsis { return "'...'"; }
 if tag==token::backtick { return "'`'"; }
 if tag==token::dollar { return "'$'"; }
 if tag==token::star { return "'*'"; }
 if tag==token::caret { return "'^'"; }
 if tag==token::pipe { return "'|'"; }
 if tag==token::bang { return "'!'"; }
 if tag==token::equal { return "'='"; }
 if tag==token::kw_import { return "'import'"; }
 if tag==token::kw_as { return "'as'"; }
 if tag==token::kw_const { return "'const'"; }
 if tag==token::kw_let { return "'let'"; }
 if tag==token::kw_type { return "'type'"; }
 if tag==token::kw_is { return "'is'"; }
 if tag==token::kw_data { return "'data'"; }
 if tag==token::kw_effect { return "'effect'"; }
 if tag==token::kw_func { return "'func'"; }
 if tag==token::kw_if { return "'if'"; }
 if tag==token::kw_then { return "'then'"; }
 if tag==token::kw_else { return "'else'"; }
 if tag==token::kw_produce { return "'produce'"; }
 if tag==token::kw_do { return "'do'"; }
 if tag==token::kw_case { return "'case'"; }
 if tag==token::kw_of { return "'of'"; }
 if tag==token::kw_for { return "'for'"; }
 if tag==token::kw_in { return "'in'"; }
 if tag==token::kw_ever { return "'ever'"; }
 if tag==token::kw_while { return "'while'"; }
 if tag==token::kw_use { return "'use'"; }
 if tag==token::kw_return { return "'return'"; }
 if tag==token::kw_break { return "'break'"; }
 if tag==token::kw_continue { return "'continue'"; }
 if tag==token::kw_true { return "'true'"; }
 if tag==token::kw_false { return "'false'"; }
 if tag==token::kw_and { return "'and'"; }
 if tag==token::kw_or { return "'or'"; }
 if tag==token::kw_from { return "'from'"; }
 if tag==token::kw_where { return "'where'"; }
 if tag==token::private_from { return "'from'"; }
 if tag==token::private_where { return "'where'"; }
 if tag==token::newline { return "end of line"; }
 if tag==token::indent { return "an indented block"; }
 if tag==token::dedent { return "end of block"; }
 if tag==token::kw_not { return "'not'"; }
 if tag==token::semicolon { return "';'"; }
 if tag==token::kw_spark { return "'@spark'"; }
 if tag==token::kw_par_spark { return "'@par_spark'"; }
 if tag==token::kw_par_reduce { return "'@par_reduce'"; }
 if tag==token::char_literal { return "a character literal"; }
 if tag==token::byte_string { return "a byte string"; }
 if tag==token::template_string { return "a template string"; }
 return "a token";
}
fn format_publication_message(value: Publication,out: u8[>..<]&) -> bool {
 if value.cause==delimiter {
  if value.has_expected_token && value.has_actual_token {
   out.append("Unmatched delimiter: expected ");
   out.append(surface_token_name(value.expected_token));
   out.append(", found ");
   out.append(surface_token_name(value.actual_token));
   return true;
  }
  if value.has_actual_token {
   out.append("Unexpected closing delimiter ");
   out.append(surface_token_name(value.actual_token));
   return true;
  }
  return false;
 }
 if value.cause==grammar {
  if value.has_expected_token && value.has_actual_token {
   out.append("Expected ");
   out.append(surface_token_name(value.expected_token));
   out.append(", found ");
   out.append(surface_token_name(value.actual_token));
   return true;
  }
  if value.has_expected_token {
   out.append("Expected ");
   out.append(surface_token_name(value.expected_token));
   return true;
  }
  if value.has_actual_token {
   if value.message=="Expected an expression" || value.message=="Expected a type" || value.message=="Expected a pattern" {
    out.append(value.message);
    out.append(", found ");
    out.append(surface_token_name(value.actual_token));
    return true;
   }
   out.append("Unexpected ");
   out.append(surface_token_name(value.actual_token));
   return true;
  }
 }
 return false;
}
fn malformed(span: ast::Span,expected: token::Tag,has_expected: bool,actual: token::Tag) -> Publication {
 return Publication {cause:delimiter,code:"GPU_FRONTEND_MALFORMED_DELIMITER",span:span,message:"A source delimiter does not match its enclosing pair",has_expected_token:has_expected,expected_token:expected,has_actual_token:true,actual_token:actual};
}
fn delimiters(tokens: const token::Token[:]) -> Publication,bool {
 var stack: token::Token[>..<]=[]; var failure=Publication {grammar,"",ast::Span {},""}; var found=false;
 for current in tokens {
  let close,opens=closer(current.tag);
  if opens { stack.push(current); }
  else if closing(current.tag) {
   var expected: token::Tag=0; var has_expected=false;
   if stack.len!=0 { let open=stack[stack.len-1]; stack.resize(stack.len-1); let t,ok=closer(open.tag); expected=t; has_expected=ok; }
   if (!has_expected||expected!=current.tag)&&(!found||failure.span.start>current.start) { failure=malformed(ast::Span {current.start,current.end},expected,has_expected,current.tag); found=true; }
  }
 }
 for open in stack { if !found||failure.span.start>open.start { let expected,has_expected=closer(open.tag); failure=malformed(ast::Span {open.start,open.end},expected,has_expected,token::eof); found=true; } }
 return failure,found;
}
fn parse(tokens: const token::Token[:],detail: ast::Diagnostic) -> Publication,squid_error::Error {
 if grammar_failure(detail.code) {
  let failure,found=delimiters(tokens); if found { return failure,squid_error::Error.none; }
  var span=ast::Span {detail.start,detail.end};
  if detail.has_detail_span && detail.detail_span.end>=detail.detail_span.start {
   span=detail.detail_span;
  } else if detail.start==0 && detail.end==0 && detail.has_declaration_origin {
   span=detail.declaration_origin;
  }
  var base_message: const u8[:] = "This declaration does not match the source grammar";
  if detail.code==ast::code_expected_expression { base_message="Expected an expression"; }
  else if detail.code==ast::code_expected_type { base_message="Expected a type"; }
  else if detail.code==ast::code_expected_pattern { base_message="Expected a pattern"; }
  return Publication {grammar,"GPU_FRONTEND_SYNTAX_ERROR",span,base_message,detail.has_expected_token,detail.expected_token,detail.has_actual_token,detail.actual_token},squid_error::Error.none;
 }
 return Publication {native_detail,ast::code_name(detail.code),ast::Span {detail.start,detail.end},ast::message(detail),detail.has_expected_token,detail.expected_token,detail.has_actual_token,detail.actual_token},squid_error::Error.none;
}
fn lexical(tokens: const token::Token[:],detail: squid_parse_lexer::Diagnostic) -> Publication {
 if detail.code==squid_parse_lexer::lexical_error { return Publication {lexical_cause,"LEX_UNEXPECTED_CHARACTER",ast::Span {detail.start,detail.end},"No token matches this source character"}; }
 if detail.code==squid_parse_lexer::string_literal||detail.code==squid_parse_lexer::string_escape {
  for current in tokens { if current.tag==token::string&&current.start<=detail.start&&detail.start<=current.end { return Publication {lexical_cause,"LEX_UNEXPECTED_CHARACTER",ast::Span {current.start,current.start+1},"The source string token cannot be recognized"}; } }
 }
 return Publication {native_detail,squid_parse_lexer::code_name(detail.code),ast::Span {detail.start,detail.end},squid_parse_lexer::message(detail)};
}
fn utf16_offset(source: const u8[:],byte_offset: u32) -> u32,bool {
 if byte_offset>source.len { return 0,false; } var byte=0; var units: u32=0;
 while byte<byte_offset { let width=squid_parse_lexer::utf8_width(source[byte]); if width==0||width>byte_offset-byte { return 0,false; } let point,err=squid_parse_lexer::decode_point(source[byte..byte+width]); if err!=squid_error::Error.none { return 0,false; } units++; if point>0xffff { units++; } byte+=width; }
 return units,true;
}
fn utf16(value: Publication,source: const u8[:]) -> ast::Span,bool {
 let start,ok_start=utf16_offset(source,value.span.start); if !ok_start { return ast::Span {},false; }
 let end,ok_end=utf16_offset(source,value.span.end); return ast::Span {start,end},ok_end;
}
