// Executed syntax laws use the production parser and pooled AST tables.
import std;
import parse.parser;
import parse.lexer;
import parse.ast;
import parse.symbols;
import support.error;
type Tree=squid_parse_ast::Tree;
type Pool=squid_parse_symbols::Pool;
fn parse_source(source:const u8[:],names:Pool&,tree:Tree&) {
 var tokens:squid_parse_token::Token[>..<]=[];
 var comments:squid_parse_token::Token[>..<]=[];
 var diagnostics:squid_parse_lexer::Diagnostic[>..<]=[];
 var lexed=squid_parse_lexer::init(tokens,comments,diagnostics);
 assert(squid_parse_lexer::lex(source,lexed)==squid_error::Error.none && diagnostics.len==0);
 assert(squid_parse_parser::parse(source,tokens[..],names,tree)==squid_error::Error.none);
}
fn values() {
 var names,error=squid_parse_symbols::initPooled();assert(error==squid_error::Error.none);
 var tree,error=squid_parse_ast::initPooled();assert(error==squid_error::Error.none);
 parse_source("const value = #[1, 2, 3]\nconst predicate = true and false or true\n",names,tree);
 assert(tree.diagnostics.len==0 && tree.roots.len==2);
 let value=tree.node(tree.node(tree.roots.items[0]).b);
 assert(value.tag==squid_parse_ast::tag_array && value.b==3);
 for id,index in tree.list(squid_parse_ast::List {value.a,value.b}) {
  let item=tree.node(id);assert(item.tag==squid_parse_ast::tag_integer && item.a==index+1);
 }
 let predicate=tree.node(tree.node(tree.roots.items[1]).b);
 assert(predicate.tag==squid_parse_ast::tag_binary && names.get(predicate.a)=="or");
 let conjunction=tree.node(predicate.b);
 assert(conjunction.tag==squid_parse_ast::tag_binary && names.get(conjunction.a)=="and");
 assert(tree.node(conjunction.b).a==1 && tree.node(conjunction.c).a==0 && tree.node(predicate.c).a==1);
 tree.deinit();names.deinit();
}
fn fixities() {
 var names,error=squid_parse_symbols::initPooled();assert(error==squid_error::Error.none);
 var tree,error=squid_parse_ast::initPooled();assert(error==squid_error::Error.none);
 parse_source("const value = 1 + 2 * 3 + 4\nconst piped = 1 + 2 |> f\n",names,tree);
 assert(tree.diagnostics.len==0 && tree.roots.len==2);
 let body=tree.node(tree.node(tree.roots.items[0]).b);
 assert(body.tag==squid_parse_ast::tag_binary && names.get(body.a)=="+" && tree.node(body.c).a==4);
 let left=tree.node(body.b);
 assert(left.tag==squid_parse_ast::tag_binary && names.get(left.a)=="+" && tree.node(left.b).a==1);
 let product=tree.node(left.c);
 assert(product.tag==squid_parse_ast::tag_binary && names.get(product.a)=="*" && tree.node(product.b).a==2 && tree.node(product.c).a==3);
 let piped=tree.node(tree.node(tree.roots.items[1]).b);
 assert(piped.tag==squid_parse_ast::tag_binary && names.get(piped.a)=="|>");
 assert(tree.node(piped.b).tag==squid_parse_ast::tag_binary && names.get(tree.node(piped.b).a)=="+");
 tree.deinit();names.deinit();
}
fn recovery() {
 var names,error=squid_parse_symbols::initPooled();assert(error==squid_error::Error.none);
 var tree,error=squid_parse_ast::initPooled();assert(error==squid_error::Error.none);
 parse_source("const x = )\nconst y = 2\n",names,tree);
 assert(tree.roots.len==1 && tree.diagnostics.len==1);
 let diagnostic=tree.diagnostics.items[0];
 assert(diagnostic.code==squid_parse_ast::code_expected_expression && diagnostic.start==10 && diagnostic.end==11);
 assert(diagnostic.has_actual_token && diagnostic.actual_token==squid_parse_token::r_paren);
 assert(diagnostic.has_declaration_origin && diagnostic.declaration_origin.start==0 && diagnostic.declaration_origin.end==5);
 assert(names.get(tree.node(tree.roots.items[0]).a)=="y");
 assert(tree.node(tree.node(tree.roots.items[0]).b).a==2);
 tree.deinit();names.deinit();
}
fn staging() {
 var names,error=squid_parse_symbols::initPooled();assert(error==squid_error::Error.none);
 var tree,error=squid_parse_ast::initPooled();assert(error==squid_error::Error.none);
 parse_source("const value = @code.quote 1\n",names,tree);
 assert(tree.diagnostics.len==0 && tree.roots.len==1 && tree.has_typed_staging);
 tree.deinit();names.deinit();
}
fn depth_limit() {
 var names,error=squid_parse_symbols::initPooled();assert(error==squid_error::Error.none);
 var tree,error=squid_parse_ast::initPooled();assert(error==squid_error::Error.none);
 var source:u8[>..<]=[];source.append("const x = ");
 for index in 0..300 {source.push('(');}source.push('1');for index in 0..300 {source.push(')');}source.push('\n');
 parse_source(source[..],names,tree);
 assert(tree.roots.len==0 && tree.diagnostics.len==1 && tree.diagnostics.items[0].code==squid_parse_ast::code_nesting_limit);
 tree.deinit();names.deinit();
}
// Local named declarations below qualify syntax only, not local hoisting/checking.
fn named_functions() {
 var names,error=squid_parse_symbols::initPooled();assert(error==squid_error::Error.none);
 var tree,error=squid_parse_ast::initPooled();assert(error==squid_error::Error.none);
 parse_source("pub func helper (first: U32) -> (second: U32) : U32 => return @u32.add first second\n@[decorate]\nio main () => do:\n  func local a -> b -> c -> d -> e -> f -> g -> h -> i => return i\n  return local 1 2 3 4 5 6 7 8 9\nconst function_value = func value => return value\n",names,tree);
 assert(tree.diagnostics.len==0&&tree.roots.len==3);
 let helper_id=tree.roots.items[0];let helper=tree.value_decl(helper_id);
 assert(helper.function_declaration&&!helper.runtime&&!helper.exported&&squid_parse_ast::declaration_traits(tree,helper_id).published);
 assert(names.get(helper.name)=="helper"&&helper.annotation==0);
 let first=tree.node(helper.body);let second=tree.node(first.b);
 assert(first.tag==squid_parse_ast::tag_lambda&&second.tag==squid_parse_ast::tag_lambda&&first.c==0&&second.c!=0);
 let main_id=tree.roots.items[1];let main_decl=tree.value_decl(main_id);
 assert(main_decl.function_declaration&&main_decl.exported&&main_decl.attributes.len==1&&names.get(main_decl.modifier)=="io"&&tree.extra.items[tree.node(main_id).c+7]==3);
 let main_lambda=tree.node(main_decl.body);let parameter=tree.parameter(main_lambda.a);assert(parameter.is_unit&&parameter.requires_return);
 let statements=tree.children(main_lambda.b);assert(statements.len==2&&tree.node(statements[0]).tag==squid_parse_ast::tag_value_decl);
 let local=tree.value_decl(statements[0]);assert(local.function_declaration&&names.get(local.name)=="local");
 var body=local.body;for index in 0..9 {assert(tree.node(body).tag==squid_parse_ast::tag_lambda);body=tree.node(body).b;}
 let ordinary=tree.value_decl(tree.roots.items[2]);assert(!ordinary.function_declaration&&tree.node(ordinary.body).tag==squid_parse_ast::tag_lambda);
 assert(tree.nodes.len==tree.spans.len);
 tree.deinit();names.deinit();
}
fn named_local_ambiguity() {
 var names,error=squid_parse_symbols::initPooled();assert(error==squid_error::Error.none);
 var tree,error=squid_parse_ast::initPooled();assert(error==squid_error::Error.none);
 parse_source("func outer () => do:\n  func value => return value\n  func local value => return value\n  return local 1\n",names,tree);
 assert(tree.diagnostics.len==0&&tree.roots.len==1);
 let outer=tree.node(tree.value_decl(tree.roots.items[0]).body);let statements=tree.children(outer.b);
 assert(statements.len==3&&tree.node(statements[0]).tag==squid_parse_ast::tag_lambda&&tree.node(statements[1]).tag==squid_parse_ast::tag_value_decl);
 assert(tree.value_decl(statements[1]).function_declaration);
 tree.deinit();names.deinit();
}
fn named_recovery() {
 for invalid in ["func missing value => value\n", "func missing => return 1\n", "func Name value => return value\n", "func Scope. => return 1\n", "const identity where { type_rep a } = func (value: a): a => return value\n"] {
  var names,error=squid_parse_symbols::initPooled();assert(error==squid_error::Error.none);
  var tree,error=squid_parse_ast::initPooled();assert(error==squid_error::Error.none);
  let source=str(invalid,"func later value => return value\n");parse_source(source,names,tree);
  assert(tree.diagnostics.len!=0&&tree.roots.len==1);
  let later=tree.value_decl(tree.roots.items[0]);assert(later.function_declaration&&names.get(later.name)=="later");
  tree.deinit();names.deinit();
 }
}
fn qualified_named_headers() {
 var names,error=squid_parse_symbols::initPooled();assert(error==squid_error::Error.none);
 var tree,error=squid_parse_ast::initPooled();assert(error==squid_error::Error.none);
 parse_source("pub func Vec3.add (left: a) -> (right: a): a ! {| e} where { Add a } => return left\nconst Vec3.zero = 0\nfunc namespace.member value => return value\nconst callback = func value => return value\n",names,tree);
 assert(tree.diagnostics.len==0&&tree.roots.len==4);
 let id=tree.roots.items[0];let declaration=tree.value_decl(id);
 assert(declaration.function_declaration&&squid_parse_ast::declaration_traits(tree,id).published&&names.get(declaration.name)=="Vec3.add"&&declaration.annotation==0);
 assert(declaration.where_node!=0&&declaration.where.len==1);
 let clause=tree.node(declaration.where_node);assert(declaration.where.start==clause.a&&declaration.where.len==clause.b);
 let outer=tree.node(declaration.body);let inner=tree.node(outer.b);
 assert(outer.tag==squid_parse_ast::tag_lambda&&outer.c==0&&inner.tag==squid_parse_ast::tag_lambda&&tree.node(inner.c).tag==squid_parse_ast::tag_type_effect);
 let zero=tree.value_decl(tree.roots.items[1]);assert(names.get(zero.name)=="Vec3.zero"&&!zero.function_declaration);
 assert(names.get(tree.value_decl(tree.roots.items[2]).name)=="namespace.member"&&!tree.value_decl(tree.roots.items[3]).function_declaration);
 tree.deinit();names.deinit();
}
fn opaque_declarations() {
 var names,error=squid_parse_symbols::initPooled();assert(error==squid_error::Error.none);
 var tree,error=squid_parse_ast::initPooled();assert(error==squid_error::Error.none);
 parse_source("type Token is opaque = U32\npub type Box a is opaque = { value: a }\ntype Plain = U32\n",names,tree);
 assert(tree.diagnostics.len==0 && tree.roots.len==3);
 let token=tree.roots.items[0];let boxed=tree.roots.items[1];let plain=tree.roots.items[2];
 assert(tree.node(token).tag==squid_parse_ast::tag_data_decl && names.get(tree.node(token).a)=="Token");
 let token_traits=squid_parse_ast::declaration_traits(tree,token);assert(token_traits.is_opaque && !token_traits.published);
 let box_traits=squid_parse_ast::declaration_traits(tree,boxed);assert(tree.node(boxed).tag==squid_parse_ast::tag_data_decl && box_traits.is_opaque && box_traits.published);
 assert(tree.node(plain).tag!=squid_parse_ast::tag_data_decl && !squid_parse_ast::declaration_traits(tree,plain).is_opaque);
 tree.deinit();
 var retired,error=squid_parse_ast::initPooled();assert(error==squid_error::Error.none);
 parse_source("opaque type Token = U32\nconst opaque = 1\n",names,retired);
 assert(retired.diagnostics.len==1 && retired.diagnostics.items[0].start==0 && retired.roots.len==1);
 retired.deinit();names.deinit();
}
fn main() {
 for cycle in 0..3 {values();fixities();recovery();staging();depth_limit();named_functions();named_local_ambiguity();named_recovery();qualified_named_headers();opaque_declarations();}
}
