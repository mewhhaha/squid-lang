// A private repaired source image for one editor query; build inputs stay intact.
namespace squid_reuse_completion_probe;
namespace err = squid_error;
namespace token = squid_parse_token;
namespace opt = squid_support;
import parse.lexer;
import parse.token;
import parse.ast;
import support.option;
import support.error;
type Error=err::Error;
type Span=squid_parse_ast::Span;
enum Kind {expression,member,selector,constructor,type_,intrinsic}
let member_marker:const u8[:]="__squid_editor_probe";
struct Probe {source:u8[:]=default<u8[:]>(),replace:Span=Span{},prefix:const u8[:]=default<const u8[:]>(),kind:Kind=Kind.expression,marker:Span=Span{},original_start:u32=0,original_end:u32=0,original_length:u32=0}
reusable[] var repaired_sources:u8[>..]=[];
fn deinit(self_:Probe&) {if self_.source.len!=0 {repaired_sources.free_slice(self_.source);}self_=Probe{};}
fn originalOffset(self_:Probe,offset:u32)->u32 {if offset<=self_.marker.start {return min(offset,self_.original_start);}if offset<self_.marker.end {return self_.original_start;}let tail=offset-self_.marker.end;var end:u32=0xffffffff;if tail<=0xffffffff-self_.original_end {end=self_.original_end+tail;}return min(self_.original_length,end);}
fn originalSpan(self_:Probe,span:Span)->Span {let start=self_.originalOffset(span.start);var end=self_.originalOffset(span.end);if span.end>self_.marker.start && span.end<=self_.marker.end {end=self_.original_end;}return Span{start,max(start,end)};}
fn alphanumeric(byte:u8)->bool {return (byte>='a' && byte<='z') || (byte>='A' && byte<='Z') || (byte>='0' && byte<='9');}
fn capture(source:const u8[:],position:u32)->opt::Option<Probe>,Error {
 if source.len>0xffffffff {return opt::none<Probe>(),Error.source_limit;}if position>source.len || (position<source.len && (source[position]&0xc0)==0x80) {return opt::none<Probe>(),Error.invalid_position;}
 var at:i64=0;while at<source.len {let width=squid_parse_lexer::utf8_width(source[at]);if width==0 || width>source.len-at {return opt::none<Probe>(),Error.invalid_source;}let point,error=squid_parse_lexer::decode_point(source[at..at+width]);if error!=Error.none {return opt::none<Probe>(),Error.invalid_source;}at+=width;}
 var tokens:token::Token[>..<]=[];var comments:token::Token[>..<]=[];var diagnostics:squid_parse_lexer::Diagnostic[>..<]=[];var lexical=squid_parse_lexer::init(tokens,comments,diagnostics);let error=squid_parse_lexer::lex(source,lexical);if error!=Error.none {return opt::none<Probe>(),error;}
 for comment in comments {if comment.start<=position && position<=comment.end {return opt::none<Probe>(),Error.none;}}
 for token in tokens {if token.tag!=token::string || position<=token.start {continue;}if position<token.end {return opt::none<Probe>(),Error.none;}if position==token.end {for issue in diagnostics {if issue.code==squid_parse_lexer::string_literal && issue.start==token.start {return opt::none<Probe>(),Error.none;}}}}
 var replace=Span{position,position};var prefix_start:u32=0;var prefix_end:u32=0;var has_prefix=false;var previous=opt::none<token::Token>();var hole=false;var intrinsic=false;
 for token in tokens {
  if token.start>position {break;}
  if token.tag==token::identifier || token.tag==token::type_identifier || token.tag==token::intrinsic || token.tag==token::kw_true || token.tag==token::kw_false {
   if position<=token.end {replace=Span{token.start,token.end};prefix_start=token.start;prefix_end=position;has_prefix=true;hole=token.tag==token::intrinsic && token::text(token,source)=="@hole";
    if hole {has_prefix=false;}else if token.tag==token::intrinsic {intrinsic=true;var start=token.start+1;for index in token.start..position {if source[index]=='.' {start=(index+1) as u32;}}replace.start=start;prefix_start=start;prefix_end=position;}break;
   }
  }
  if token.end<=position && token.start!=token.end && token.tag!=token::newline {previous=opt::some(token);}
 }
 let prefix=selectedCompletionPrefix(source,prefix_start,prefix_end,has_prefix);var kind=Kind.expression;if intrinsic {kind=Kind.intrinsic;}var original_start=replace.start;
 if !hole && previous.present {let token=previous.value;if token.end==replace.start {if token.tag==token::dot {kind=Kind.member;}else if token.tag==token::selector {kind=Kind.selector;}else if (token.tag==token::hash && source[token.start]=='$' as u8) || token.tag==token::dollar {kind=Kind.constructor;original_start=replace.start;}}}
 if kind==Kind.member {var start=replace.start;while start!=0 {let byte=source[start-1];if !alphanumeric(byte) && byte!='_' && byte!='.' {break;}start--;}if start!=0 && source[start-1]=='$' {kind=Kind.constructor;}}
 var closing:u8[8]=[0;8];var depth:i64=0;var recover=true;
 for token in tokens {
  if token.tag==token::l_paren || token.tag==token::l_bracket {if depth==closing.len {recover=false;break;}var close:u8=')';if token.tag==token::l_bracket {close=']';}closing[depth]=close;depth++;}
  else if token.tag==token::r_paren || token.tag==token::r_bracket {var close:u8=')';if token.tag==token::r_bracket {close=']';}if depth==0 || closing[depth-1]!=close {recover=false;break;}depth--;}
 }
 if !recover {depth=0;}var bytes:u8[>..]=[];bytes.append(source[..original_start]);let marker_start=bytes.len as u32;bytes.append(member_marker);let marker_end=bytes.len as u32;bytes.append(source[replace.end..]);while depth!=0 {depth--;bytes.push(closing[depth]);}
 let owned=repaired_sources.alloc_slice(bytes.len);for byte,index in bytes {owned[index]=byte;}return opt::some(Probe{source:owned,replace:replace,prefix:prefix,kind:kind,marker:Span{marker_start,marker_end},original_start:original_start,original_end:replace.end,original_length:source.len as u32}),Error.none;
}

fn selectedCompletionPrefix(source:const u8[:],start:u32,end:u32,present:bool)->const u8[:] {if present {return source[start..end];}return default<const u8[:]>();}
