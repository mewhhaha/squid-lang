// Command dispatch; CLI entry point.
namespace squid_cli;
namespace err = squid_error;
namespace ast = squid_parse_ast;
namespace project = squid_reuse_project;
namespace opt = squid_support;
import .cli_diagnostics;
import .cli_project;
import .prelude_image;
import .index_proofs;
import config_state;
import inference_limits;
import execution_policy;
import parse.lexer;
import parse.token;
import parse.parser;
import parse.ast;
import parse.symbols;
import parse.syntax_diagnostics;
import check.check;
import check.core;
import check.core_builder;
import compile;
import reuse.project;
import reuse.frozen_dependency;
import reuse.dependency_cli;
import reuse.project_server;
import runtime.memory;
import support.error;
import support.option;
import support.native;
import support.io;
import support.json;
type Error=err::Error;
type Text=opt::Option<const u8[:]>;
type Policy=squid_execution_policy::Policy;
type Options=project::Options;
var require_index_proofs = true;
enum Command {lex,parse,check_exports,check,build,dependencies,parse_project,check_project,build_project,doc_project}
let usage:const u8[:]="Usage: squidc lex|parse|check SOURCE [SOURCE...]\n       squidc check-exports [--all] SOURCE [SOURCE...]\n       squidc build ENTRY OUTPUT.wasm [--dependencies FILE] [--profile] [project options]\n       squidc dependencies ENTRY OUTPUT.sqdep [project options]\n       squidc parse-project ENTRY [--std-root DIR] [--alias PREFIX=DIR] [--prelude PATH|none]\n       squidc check-project ENTRY [--check-only] [--std-root DIR] [--alias PREFIX=DIR] [--prelude PATH|none]\n       squidc doc-project ENTRY [--std-root DIR] [--alias PREFIX=DIR] [--prelude PATH|none]\n       squidc build-project ENTRY OUTPUT.wasm [--std-root DIR] [--alias PREFIX=DIR] [--prelude PATH|none] [--profile]\n       squidc serve-project (owned project-build byte protocol)\n       --squid-three-only / --squid-three-bits select strict whole-body or literal bit lowering.\n       --explain-proofs (check, build) explains the first missing strict bounds proof.\n       --runtime-index-checks selects runtime index checks for serve-project or dependency bundles.\n       --trust-owners (build, serve-project) does not check at run time that an array still exists.\n       squidc check|build also accepts explicit --prelude PATH|none (default: none).\n       Project options accept --input-mode project|source (default: project).\n       --check-only (check, check-project) stops after semantic checking and skips ownership/uniqueness lowering.\n       check-exports parses each SOURCE and reports pub values without a complete written type; a build infers those types.\n       --all (check-exports) also reports module-level values without pub, which other modules can import too.\n       --profile (build, build-project) adds phase clocks to the stats record.\n       --test (build, build-project, serve-project) exports test declarations and their metadata.\n       --relaxed-simd (build, build-project, serve-project) enables Wasm 3.0 relaxed SIMD (FMA, min/max, trunc).\n       --tail-calls (build, build-project, serve-project) enables Wasm 3.0 return_call for non-self tail calls.\n       --wasm3 (build, build-project, serve-project) enables both --relaxed-simd and --tail-calls.\n       --stack-mb 1..1024 (build, build-project, serve-project) sets stack memory budget in MiB (default: 128).\n       --heap-mb 1..1024 (build, build-project, serve-project) sets heap memory budget in MiB (default: 128).\n       --no-parallel-dispatch (serve-project) emits local batches and sparks for hosts without squid:par.dispatch.\n       --transport-mb 1..1024 (build, build-project, serve-project) sets host transport budget in MiB (default: 2).\n       --inference-budget STEPS sets a process-local inference limit (default: 1000000).\n       --frontend-workers 1..16 (build, build-project, serve-project) opts into independent module checks.\n       --semantic-workers 1..16 (build, build-project, serve-project) lowers modules on workers.\n\nSquid compiler written in Goose. JSON-lines diagnostics and stage metrics\nare written to stdout. Parse coverage and executable coverage are distinct.\n\n";
type Argument=const u8[:];
struct Arguments {items:Argument[:]=default<Argument[:]>(),bytes:u8[:]=default<u8[:]>()}
reusable[] var argument_bytes:u8[>..]=[];
reusable[] var argument_headers:Argument[>..]=[];
fn readArguments()->Arguments,Error {
 let count=squid_native::argument_count();if count<0||count>16777216 {return Arguments{..},Error.invalid_request;}var total:i64=0;for index in count {let size=squid_native::argument_size(index);if size<0||size>536870912-total {return Arguments{..},Error.invalid_request;}total+=size;}
 var result=Arguments{items:argument_headers.alloc_slice(count),bytes:argument_bytes.alloc_slice(total)};var at:i64=0;for index in count {let size=squid_native::argument_size(index);if size<0||size>result.bytes.len-at {result.deinit();return Arguments{..},Error.invalid_request;}if size!=0&&squid_native::argument_copy(index,result.bytes[at],size as u64)!=size {result.deinit();return Arguments{..},Error.io;}result.items[index]=result.bytes[at..at+size];at+=size;}return result,Error.none;
}
fn deinit(self_:Arguments&) {if self_.items.len!=0 {argument_headers.free_slice(self_.items);}if self_.bytes.len!=0 {argument_bytes.free_slice(self_.bytes);}self_=Arguments{..};}
// Decimal std.fmt.parseInt contract: one sign, internal underscores, exact
// unsigned width overflow, and distinct invalid-character/zero-budget errors.
fn unsigned(text:const u8[:],maximum:u64)->u64,Error {
 if text.len==0 {return 0,Error.invalid_character;}var start:i64=0;var negative=false;if text[0]=='+'||text[0]=='-' {negative=text[0]=='-';start=1;}if start==text.len||text[start]=='_'||text[text.len-1]=='_' {return 0,Error.invalid_character;}
 var result:u64=0;for byte in text[start..] {if byte=='_' {continue;}if byte<'0'||byte>'9' {return 0,Error.invalid_character;}let value=(byte-'0') as u64;if negative&&value!=0 {return 0,Error.overflow;}if result>maximum/10||(result==maximum/10&&value>maximum%10) {return 0,Error.overflow;}result=result*10+value;}return result,Error.none;
}
fn workerCount(value:const u8[:])->u8,bool {let workers,error=unsigned(value,255);if error!=Error.none||workers==0||workers>16 {return 0,false;}return workers as u8,true;}
fn budgetMb(value:const u8[:])->u32,bool {let mb,error=unsigned(value,1024);if error!=Error.none||mb==0||mb>1024 {return 0,false;}return mb as u32,true;}
fn configure(value:const u8[:])->Error {let limit,error=unsigned(value,0xffffffffffffffff);if error!=Error.none {return error;}return squid_config_state::configureInferenceBudget(limit);}
fn starts(text:const u8[:],prefix:const u8[:])->bool {return text.len>=prefix.len&&text[..prefix.len]==prefix;}
fn commandName(command:Command)->const u8[:] {match command {parse_project=>"parse-project",check_project=>"check-project",build_project=>"build-project",doc_project=>"doc-project",lex=>"lex",parse=>"parse",check_exports=>"check-exports",check=>"check",build=>"build",dependencies=>"dependencies"}}
fn parseCommand(text:const u8[:])->Command,bool {for command in [Command.lex,Command.parse,Command.check,Command.build,Command.dependencies,Command.parse_project,Command.check_project,Command.build_project,Command.doc_project] {if text==commandName(command) {return command,true;}}return Command.lex,false;}
fn isBuild(command:Command)->bool {return command==Command.build||command==Command.build_project;}
struct Stats {
 source_bytes:i64=0,
 tokens:i64=0,
 syntax_nodes:i64=0,
 syntax_extra_words:i64=0,
 symbols:i64=0,
 symbol_bytes:i64=0,
 type_nodes:i64=0,
 type_versions:i64=0,
 bindings:i64=0,
 body_elaborations:i64=0,
 wasm_bytes:i64=0,
 emitted_functions:i64=0,
 core_nodes:i64=0,
 body_lowerings:i64=0,
 lex_us:i64=0,
 parse_us:i64=0,
 check_us:i64=0,
 lower_us:i64=0,
 emit_us:i64=0,
 checker:squid_check_check::Counters=squid_check_check::Counters{..},
}
fn hasTypeHole(tree: const ast::Tree&, names: const squid_parse_symbols::Pool&, root: u32) -> bool {
 if root == 0 { return false; }
 var stack: u32[>..] = [];
 stack.push(root);
 while stack.len > 0 {
  let id = stack[stack.len - 1];
  stack.resize(stack.len - 1);
  if id == 0 { continue; }
  let n = tree.node(id);
  if n.tag == ast::tag_type_name {
   if names.get(n.a) == "_" { return true; }
  } else if n.tag == ast::tag_group {
   stack.push(n.a);
  } else if n.tag == ast::tag_type_usage || n.tag == ast::tag_type_binder {
   stack.push(n.b);
  } else if n.tag == ast::tag_type_apply || n.tag == ast::tag_type_effect {
   stack.push(n.a); stack.push(n.b);
  } else if n.tag == ast::tag_type_function {
   stack.push(n.a); stack.push(n.b); stack.push(n.c);
  } else if n.tag == ast::tag_effect_row {
   for label in tree.list(ast::List { n.a, n.b, .. }) { stack.push(label); }
   stack.push(n.c);
  } else if n.tag == ast::tag_type_product || n.tag == ast::tag_type_array || n.tag == ast::tag_type_union {
   for child in tree.children(id) { stack.push(child); }
  } else if n.tag == ast::tag_type_record {
   for child in tree.children(id) {
    let f = tree.node(child);
    if f.b == 0 { return true; }
    stack.push(f.b);
   }
  }
 }
 return false;
}
fn unwrapPatternBlock(tree: const ast::Tree&, node: u32) -> u32 {
 if node == 0 || tree.node(node).tag != ast::tag_block { return node; }
 let children = tree.children(node);
 if children.len == 2 && tree.node(children[0]).tag == ast::tag_let_stmt &&
     tree.node(children[1]).tag == ast::tag_return_stmt {
  return tree.node(children[1]).a;
 }
 return node;
}
fn streamParameterType(tree: const ast::Tree&, lambda_expr: u32, param_id: u32) -> u32 {
 var body = lambda_expr;
 while body != 0 && tree.node(body).tag == ast::tag_lambda {
  let lambda = tree.node(body);
  let parameter = tree.parameter(lambda.a);
  body = lambda.b;
  if parameter.pattern_bound { body = unwrapPatternBlock(tree, body); }
 }
 if body == 0 || tree.node(body).tag != ast::tag_block { return 0; }
 let point = tree.span(param_id).start;
 for child in tree.children(body) {
  let stmt = tree.node(child);
  if stmt.tag != ast::tag_let_stmt { break; }
  let ann = tree.binding(child).annotation;
  if ann != 0 && tree.span(child).start == point { return ann; }
 }
 return 0;
}
// Compare public-only and whole-module signature policies without executing
// initializers, resolving imports or inferring types from function bodies.
fn checkExportSignatures(writer:squid_io::Writer,filename:const u8[:],tree:const ast::Tree&,names:const squid_parse_symbols::Pool&,all:bool)->bool,Error {
 var checked:u32=0;
 var missing:u32=0;
 for id in tree.roots.items {
  if tree.node(id).tag!=ast::tag_value_decl {continue;}
  if tree.testMeta(id).present || (!all && !ast::declaration_traits(tree,id).published) {continue;}
  checked++;
  let declaration=tree.value_decl(id);
  if declaration.annotation!=0 && !hasTypeHole(tree,names,declaration.annotation) {continue;}
  var expr=declaration.body;
  var complete=false;
  var problem=id;
  if declaration.annotation==0 {
   while tree.node(expr).tag==ast::tag_group {expr=tree.node(expr).a;}
   while tree.node(expr).tag==ast::tag_lambda {
    let lambda=tree.node(expr);
    let parameter=tree.parameter(lambda.a);
    let is_stream=(tree.extra.items[tree.node(lambda.a).c] & ast::stream_parameter)!=0;
    if is_stream {
     let stream_ty=streamParameterType(tree,expr,lambda.a);
     if stream_ty==0 || hasTypeHole(tree,names,stream_ty) {problem=lambda.a;break;}
    } else if !parameter.is_unit && (parameter.annotation==0 || hasTypeHole(tree,names,parameter.annotation)) {
     problem=lambda.a;break;
    }
    if lambda.c!=0 {
     if hasTypeHole(tree,names,lambda.c) {problem=lambda.c;break;}
     complete=true;break;
    }
    expr=lambda.b;
    if parameter.pattern_bound {expr=unwrapPatternBlock(tree,expr);}
   }
  }
  if complete {continue;}
  missing++;
  let span=tree.span(problem);
  var start=span.start;
  var end=span.end;
  if problem==id {
   let point,found=tree.value_name_point(id);
   if found {start=point;end=start+(names.get(declaration.name).len as u32);}
  }
  let error=diagnostic(writer,filename,"check-exports","missing_signature",start,end,"Write the parameter and result types or give the declaration a type");
  if error!=Error.none {return false,error;}
 }
 let error=emit(writer,SignatureSummary{filename:filename,checked:checked,missing:missing,..});
 return missing==0,error;
}
struct SignatureSummary {kind:const u8[:]="signatures",filename:const u8[:],checked:u32,missing:u32}
fn now()->u64 {return squid_native::clock_ns();}
fn elapsed(start:u64)->i64 {let ended=now();if ended<start {return 0;}return ((ended-start)/1000) as i64;}
struct SimpleRecord {kind:const u8[:]="compilation",filename:const u8[:],stage:const u8[:],success:bool,total_us:i64,stats:Stats,memory:squid_runtime_memory::Counts=squid_runtime_memory::Counts{..},memory_scope:const u8[:]="Requested bytes of the compiler's pooled owners; excludes arrays owned by a scope, pool capacity and process RSS. All owners released before this record."}
fn formatIoError(out:u8[>..]&,action:const u8[:],path:const u8[:],error:Error) {
 out.append("Failed to ");
 out.append(action);
 out.append(" '");
 out.append(path);
 out.append("': ");
 out.append(err::error_name(error));
}
fn process(writer:squid_io::Writer,command:Command,filename:const u8[:],output:Text,error_detail:u8[>..]&,check_only:bool=false)->bool,Error {let meter=squid_runtime_memory::start();var stats=Stats{..};let started=now();let accepted,error=processSingle(writer,command,filename,output,stats,error_detail,false,check_only);if error!=Error.none {return false,error;}let written=emit(writer,SimpleRecord{filename:filename,stage:commandName(command),success:accepted,total_us:elapsed(started),stats:stats,memory:meter.counts(),..});return accepted,written;}
fn processSingle(writer:squid_io::Writer,command:Command,filename:const u8[:],output:Text,stats:Stats&,error_detail:u8[>..]&,all:bool=false,check_only:bool=false)->bool,Error {
 var input=project::FileInputs{..};var source:u8[>..<]=[];let read=input.read(filename,33554432,source);if read!=Error.none {formatIoError(error_detail,"read",filename,read);return false,read;}stats.source_bytes=source.len;
 var names,error=squid_parse_symbols::initPooled();if error!=Error.none {return false,error;}
 var tokens:squid_parse_token::Token[>..<]=[];var comments:squid_parse_token::Token[>..<]=[];var diagnostics:squid_parse_lexer::Diagnostic[>..<]=[];var lexed=squid_parse_lexer::init(tokens,comments,diagnostics);let lex_start=now();let error=squid_parse_lexer::lex(source[..],lexed);if error!=Error.none {names.deinit();return false,error;}stats.lex_us=elapsed(lex_start);stats.tokens=tokens.len;
 if diagnostics.len!=0 {let error=frontendDiagnostic(writer,filename,"lex",source[..],squid_parse_syntax_diagnostics::lexical(tokens[..],diagnostics[0]),diagnostics[..]);names.deinit();return false,error;}
 if command==Command.lex {names.deinit();return true,Error.none;}
 var tree,error=ast::initPooled();if error!=Error.none {names.deinit();return false,error;}
 let parse_start=now();let error=squid_parse_parser::parse(source[..],tokens[..],names,tree);if error!=Error.none {tree.deinit();names.deinit();return false,error;}
 if tree.diagnostics.len!=0 {let publication,error=squid_parse_syntax_diagnostics::parse(tokens[..],tree.diagnostics.items[0]);if error!=Error.none {tree.deinit();names.deinit();return false,error;}let error=frontendDiagnostic(writer,filename,"parse",source[..],publication,tree.diagnostics.items);if error!=Error.none {tree.deinit();names.deinit();return false,error;}}
 stats.parse_us=elapsed(parse_start);stats.syntax_nodes=tree.nodes.len-1;stats.syntax_extra_words=tree.extra.len;stats.symbols=names.entries.len;stats.symbol_bytes=names.bytes.len;
 if tree.diagnostics.len!=0 {tree.deinit();names.deinit();return false,Error.none;}
 if command==Command.check_exports {
  let accepted,error=checkExportSignatures(writer,filename,tree,names,all);
  tree.deinit();names.deinit();return accepted,error;
 }
 if command==Command.parse {tree.deinit();names.deinit();return true,Error.none;}
 let check_start=now();var checked,error=squid_check_check::check(tree,names);if error!=Error.none {tree.deinit();names.deinit();return false,error;}
 stats.check_us=elapsed(check_start);stats.type_nodes=checked.types.nodes.len;stats.type_versions=checked.types.versions.len;stats.bindings=checked.bindings.len-1;stats.body_elaborations=checked.body_elaborations;stats.checker=checked.counters;
 if checked.diagnostics.len!=0 {let error=checkDiagnostics(writer,filename,source[..],names,checked.diagnostics);checked.deinit();tree.deinit();names.deinit();return false,error;}
 if command==Command.check&&check_only {checked.deinit();tree.deinit();names.deinit();return true,Error.none;}
 let lower_start=now();var lowered,error=squid_check_core_builder::lower(tree,names,checked);if error!=Error.none {checked.deinit();tree.deinit();names.deinit();return false,error;}
 lowered.value.unit=1;stats.lower_us=elapsed(lower_start);stats.core_nodes=lowered.value.nodes.len-1;stats.body_lowerings=lowered.value.body_lowerings;
 if lowered.value.diagnostics.len!=0 {let error=lowerDiagnostics(writer,filename,lowered.value);lowered.deinit();checked.deinit();tree.deinit();names.deinit();return false,error;}
 if require_index_proofs {
  let single_units:squid_check_core::Module[1]=[lowered.value];
  let failure,perr=squid_index_proofs::check(single_units[..],[]);
  if perr!=Error.none {lowered.deinit();checked.deinit();tree.deinit();names.deinit();return false,perr;}
  if failure.node!=0 {
   let source=lowered.value.span(failure.node);
   let code=if failure.impossible {"array_bounds"} else {"index_proof_required"};
   var message: u8[>..] = [];
   squid_index_proofs::describeFailure(single_units[..], failure, filename, message);
   let derr=diagnostic(writer,filename,commandName(command),code,source.start,source.end,message[..]);
   lowered.deinit();checked.deinit();tree.deinit();names.deinit();return false,derr;
  }
 }
 if command==Command.check {lowered.deinit();checked.deinit();tree.deinit();names.deinit();return true,Error.none;}
 checked.deinit();tree.deinit();names.deinit();source.clear();tokens.clear();comments.clear();diagnostics.clear();
 let emit_start=now();var wasm:u8[>..<]=[];var detail:u8[>..<]=[];let units:squid_check_core::Module[1]=[lowered.value];
 let compiled=squid_compile::compile(units[..],1,wasm,detail);stats.emit_us=elapsed(emit_start);stats.emitted_functions=compiled.emitted_functions;
 if compiled.has_diagnostic {var message:u8[>..]=[];message.append(squid_compile::message(compiled.diagnostic,detail[..]));let error=diagnostic(writer,filename,"emit",enumName(compiled.diagnostic.code),compiled.diagnostic.span.start,compiled.diagnostic.span.end,message[..]);lowered.deinit();return false,error;}
 stats.wasm_bytes=wasm.len;let written=squid_io::write_file(output.value,wasm[..]);lowered.deinit();if written!=Error.none {formatIoError(error_detail,"write",output.value,written);return false,written;}return true,Error.none;
}
fn stageName(command:Command)->const u8[:] {if command==Command.parse_project {return "parse-project";}if command==Command.check_project {return "check-project";}if command==Command.doc_project {return "doc-project";}return "build-project";}
fn checkExportFile(writer:squid_io::Writer,filename:const u8[:],error_detail:u8[>..]&,all:bool)->bool,Error {
 var input=project::FileInputs{..};var source:u8[>..<]=[];let read=input.read(filename,33554432,source);if read!=Error.none {formatIoError(error_detail,"read",filename,read);return false,read;}
 var names,error=squid_parse_symbols::initPooled();if error!=Error.none {return false,error;}
 var tokens:squid_parse_token::Token[>..<]=[];var comments:squid_parse_token::Token[>..<]=[];var diagnostics:squid_parse_lexer::Diagnostic[>..<]=[];var lexed=squid_parse_lexer::init(tokens,comments,diagnostics);let error=squid_parse_lexer::lex(source[..],lexed);if error!=Error.none {names.deinit();return false,error;}
 if diagnostics.len!=0 {let error=frontendDiagnostic(writer,filename,"lex",source[..],squid_parse_syntax_diagnostics::lexical(tokens[..],diagnostics[0]),diagnostics[..]);names.deinit();return false,error;}
 var tree,error=ast::initPooled();if error!=Error.none {names.deinit();return false,error;}
 let error=squid_parse_parser::parse(source[..],tokens[..],names,tree);if error!=Error.none {tree.deinit();names.deinit();return false,error;}
 if tree.diagnostics.len!=0 {let publication,error=squid_parse_syntax_diagnostics::parse(tokens[..],tree.diagnostics.items[0]);if error!=Error.none {tree.deinit();names.deinit();return false,error;}let error=frontendDiagnostic(writer,filename,"parse",source[..],publication,tree.diagnostics.items);tree.deinit();names.deinit();return false,error;}
 let accepted,error=checkExportSignatures(writer,filename,tree,names,all);
 tree.deinit();names.deinit();return accepted,error;
}
fn run(args:const Argument[:],exiting:bool=false,prelude:const u8[:]=default<const u8[:]>(),prelude_lengths:const u32[:]=default<const u32[:]>(),prelude_text:u8[:]=default<u8[:]>(),prelude_module:const squid_reuse_frozen_dependency::Module?=null)->bool,Error {
 let stdout=squid_io::Writer{1};let stderr=squid_io::Writer{2};if args.len<=1||args[1]=="--help" {return true,squid_io::write_all(stdout,usage);}
 if args[1]=="prepare-standard" && args.len==6 {return squid_prelude_image::prepareStandard(args[2],args[3],args[4],args[5]);}
 if args[1]=="prepare-prelude" && args.len==5 {return squid_prelude_image::prepare(args[2],args[3],args[4]);}
 if args[1]=="check-exports" {
  var start:i64=2;
  let all=args.len>2 && args[2]=="--all";
  if all {start++;}
  if args.len<=start {return false,squid_io::write_all(stderr,usage);}
  var accepted=true;
  for filename in args[start..] {
   if starts(filename,"--") {return false,squid_io::write_all(stderr,usage);}
   var error_detail:u8[>..]=[];
   let ok,error=checkExportFile(stdout,filename,error_detail,all);
   if error!=Error.none {var written=Error.none;if error_detail.len!=0 {written=diagnostic(stdout,filename,"check-exports",err::error_name(error),0,0,error_detail[..]);}else {written=diagnostic(stdout,filename,"check-exports",err::error_name(error),0,0,"Compiler operation failed");}return false,written;}
   if !ok {accepted=false;}
  }
  return accepted,Error.none;
 }
 if args[1]=="serve-project" {
  var policy=Policy{..};var relaxed_simd=false;var tail_calls=false;var memory64=false;var single_shot=false;var trust_owners=false;var report_alloc=false;var test_mode=false;var runtime_index_checks=false;var parallel_dispatch=true;var stack_mb:u32=128;var heap_mb:u32=128;var transport_mb:u32=2;var at:i64=2;
  while at<args.len {
   if args[at]=="--test" {test_mode=true;at+=1;continue;}
   if args[at]=="--no-parallel-dispatch" {parallel_dispatch=false;at+=1;continue;}
   if args[at]=="--explain-proofs" {squid_index_proofs::explain_proofs=true;at+=1;continue;}
   if args[at]=="--runtime-index-checks" {runtime_index_checks=true;at+=1;continue;}
   if args[at]=="--single-shot" {single_shot=true;at+=1;continue;}
   if args[at]=="--trust-owners" {trust_owners=true;at+=1;continue;}
   if args[at]=="--squid-three-only" || args[at]=="--squid-three-bits" {
    squid_config_state::configureThree(args[at]=="--squid-three-only",args[at]=="--squid-three-bits");at+=1;continue;
   }
   if args[at]=="--report-alloc" {report_alloc=true;at+=1;continue;}
   if args[at]=="--relaxed-simd" {relaxed_simd=true;at+=1;continue;}
   if args[at]=="--tail-calls" {tail_calls=true;at+=1;continue;}
   if args[at]=="--memory64" {memory64=true;at+=1;continue;}
   if args[at]=="--wasm3" {relaxed_simd=true;tail_calls=true;at+=1;continue;}
   if at+1>=args.len {return false,Error.invalid_serve_arguments;}let value=args[at+1];
   if args[at]=="--semantic-workers" {let workers,valid=workerCount(value);if !valid {return false,Error.invalid_serve_arguments;}policy.semantic_workers=workers;}
   else if args[at]=="--frontend-workers" {let workers,valid=workerCount(value);if !valid {return false,Error.invalid_serve_arguments;}policy.frontend_workers=workers;}
   else if args[at]=="--stack-mb" {let mb,valid=budgetMb(value);if !valid {return false,Error.invalid_serve_arguments;}stack_mb=mb;}
   else if args[at]=="--heap-mb" {let mb,valid=budgetMb(value);if !valid {return false,Error.invalid_serve_arguments;}heap_mb=mb;}
   else if args[at]=="--transport-mb" {let mb,valid=budgetMb(value);if !valid {return false,Error.invalid_serve_arguments;}transport_mb=mb;}
   else if args[at]=="--inference-budget" {let error=configure(value);if error!=Error.none {return false,error;}}
   else {return false,Error.invalid_serve_arguments;}
   at+=2;
  }
  if stack_mb+heap_mb+transport_mb>3584 {return false,Error.invalid_serve_arguments;}
  squid_config_state::configureWasmFeatures(relaxed_simd,tail_calls);
  squid_config_state::configureMemory64(memory64);
  squid_config_state::configureSingleShot(single_shot);
  squid_config_state::configureTrustOwners(trust_owners);
  squid_config_state::configureReportAlloc(report_alloc);
  squid_config_state::configureTestMode(test_mode);
  squid_config_state::configureMemoryBudgets(stack_mb,heap_mb,transport_mb);
  if runtime_index_checks && squid_index_proofs::explain_proofs {return false,Error.invalid_serve_arguments;}
  squid_config_state::configureRuntimeIndexChecks(runtime_index_checks);
  squid_config_state::configureParallelDispatch(parallel_dispatch);
  let error=squid_reuse_project_server::run(squid_io::Reader{0},stdout,squid_config_state::configured_identity,policy);return error==Error.none,error;
 }
 let command,valid=parseCommand(args[1]);if !valid {let error=squid_io::write_all(stderr,usage);return false,error;}
 if args.len<3||((isBuild(command)||command==Command.dependencies)&&args.len<4) {let error=squid_io::write_all(stderr,usage);return false,error;}
 let project_command=command==Command.parse_project||command==Command.check_project||command==Command.build_project||command==Command.doc_project||command==Command.dependencies;
 var first_option:i64=3;if isBuild(command)||command==Command.dependencies {first_option=4;}
 if !project_command&&command!=Command.build {first_option=args.len;for arg,index in args[3..] {if starts(arg,"--") {first_option=index+3;break;}}}
 if project_command||first_option<args.len {
  if command==Command.lex {return false,Error.none;}
  var run_cache:const u8[:]=default<const u8[:]>();
  var shared:const u8[:]=default<const u8[:]>();
  var aliases:project::Alias[>..]=[];var options=Options{..};var dependency_path=opt::none<const u8[:]>();var profile=false;var semantic_workers=false;var relaxed_simd=false;var tail_calls=false;var memory64=false;var single_shot=false;var trust_owners=false;var three_flags=false;var report_alloc=false;var test_mode=false;var check_only=false;var stack_mb:u32=128;var heap_mb:u32=128;var transport_mb:u32=2;var runtime_indices=false;var explicit_proofs=false;var custom_budgets=false;var policy=Policy{..};var at=first_option;
  while at<args.len {
   let arg=args[at];
   // Boolean flags taking no value.
   if arg=="--runtime-index-checks" {runtime_indices=true;at+=1;continue;}
   if arg=="--require-index-proofs" || arg=="--explain-proofs" {
    if !isBuild(command)&&command!=Command.check&&command!=Command.check_project {return false,Error.none;}
    if arg=="--explain-proofs" {squid_index_proofs::explain_proofs=true;}
    explicit_proofs=true;at+=1;continue;
   }
   if arg=="--check-only" {if command!=Command.check&&command!=Command.check_project {return false,Error.none;}check_only=true;at+=1;continue;}
   if arg=="--profile" {if !isBuild(command) {return false,Error.none;}profile=true;at+=1;continue;}
   if arg=="--test" {if !isBuild(command) && command!=Command.dependencies {return false,Error.none;}test_mode=true;at+=1;continue;}
   if arg=="--single-shot" {if !isBuild(command) {return false,Error.none;}single_shot=true;at+=1;continue;}
   if arg=="--trust-owners" {if !isBuild(command) {return false,Error.none;}trust_owners=true;at+=1;continue;}
   if arg=="--squid-three-only" || arg=="--squid-three-bits" {
    if !isBuild(command) {return false,Error.none;}
    three_flags=true;
    squid_config_state::configureThree(arg=="--squid-three-only",arg=="--squid-three-bits");at+=1;continue;
   }
   if arg=="--report-alloc" {if !isBuild(command) {return false,Error.none;}report_alloc=true;at+=1;continue;}
   if arg=="--relaxed-simd" {if !isBuild(command) {return false,Error.none;}relaxed_simd=true;at+=1;continue;}
   if arg=="--tail-calls" {if !isBuild(command) {return false,Error.none;}tail_calls=true;at+=1;continue;}
   if arg=="--memory64" {if !isBuild(command) {return false,Error.none;}memory64=true;at+=1;continue;}
   if arg=="--wasm3" {if !isBuild(command) {return false,Error.none;}relaxed_simd=true;tail_calls=true;at+=1;continue;}
   if at+1>=args.len {return false,Error.none;}let value=args[at+1];at+=2;
   if arg=="--semantic-workers" {if !isBuild(command) {return false,Error.none;}let workers,valid=workerCount(value);if !valid {return false,Error.none;}policy.semantic_workers=workers;semantic_workers=true;}
   else if arg=="--frontend-workers" {if !isBuild(command)&&command!=Command.check_project&&command!=Command.parse_project&&command!=Command.doc_project {return false,Error.none;}let workers,valid=workerCount(value);if !valid {return false,Error.none;}policy.frontend_workers=workers;}
   else if arg=="--stack-mb" {if !isBuild(command) {return false,Error.none;}let mb,valid=budgetMb(value);if !valid {return false,Error.none;}stack_mb=mb;custom_budgets=true;}
   else if arg=="--heap-mb" {if !isBuild(command) {return false,Error.none;}let mb,valid=budgetMb(value);if !valid {return false,Error.none;}heap_mb=mb;custom_budgets=true;}
   else if arg=="--transport-mb" {if !isBuild(command) {return false,Error.none;}let mb,valid=budgetMb(value);if !valid {return false,Error.none;}transport_mb=mb;custom_budgets=true;}
   else if arg=="--inference-budget" {let error=configure(value);if error!=Error.none {return false,error;}}
   else if arg=="--std-root" {options.std_root=opt::some<const u8[:]>(value);}
   else if arg=="--alias" {var split:i64=-1;for byte,index in value {if byte=='=' {split=index;break;}}if split<0 {return false,Error.none;}aliases.push(project::Alias{value[..split],value[split+1..]});}
   else if arg=="--input-mode" {if value=="project" {options.input_mode=project::InputMode.project;}else if value=="source" {options.input_mode=project::InputMode.source;}else {return false,Error.none;}}
   else if arg=="--prelude" {if value=="none" {options.prelude_path=opt::none<const u8[:]>();}else {options.prelude_path=opt::some<const u8[:]>(value);}}
   else if arg=="--run-cache" {if command!=Command.build_project || run_cache.len!=0 || value==args[3] {return false,Error.none;}run_cache=value;}
   else if arg=="--shared-dependencies" {
    if command!=Command.build_project || dependency_path.present || shared.len!=0 || value.len==0 || value==args[3] {return false,Error.none;}
    shared=value;
   }
   else if arg=="--dependencies" {if !isBuild(command)||shared.len!=0||dependency_path.present {return false,Error.none;}dependency_path=opt::some<const u8[:]>(value);}
   else {return false,Error.none;}
  }
  if stack_mb+heap_mb+transport_mb>3584 {return false,Error.none;}
  squid_config_state::configureWasmFeatures(relaxed_simd,tail_calls);
  squid_config_state::configureMemory64(memory64);
  squid_config_state::configureSingleShot(single_shot);
  squid_config_state::configureTrustOwners(trust_owners);
  squid_config_state::configureReportAlloc(report_alloc);
  squid_config_state::configureTestMode(test_mode);
  squid_config_state::configureMemoryBudgets(stack_mb,heap_mb,transport_mb);
  if squid_index_proofs::explain_proofs && (runtime_indices || check_only || dependency_path.present) {
   let error=squid_io::write_all(stderr,"--explain-proofs requires a strict check or build without --runtime-index-checks, --check-only or --dependencies.\n");
   return false,error;
  }
  if runtime_indices {
   if explicit_proofs {return false,Error.none;}
   if command!=Command.dependencies && command!=Command.build_project && command!=Command.check_project && !dependency_path.present {return false,Error.none;}
   squid_config_state::configureRuntimeIndexChecks(true);
  }
  options.aliases=aliases[..];
  if profile || report_alloc {run_cache=default<const u8[:]>();}
  if command==Command.dependencies||dependency_path.present {if profile||semantic_workers||relaxed_simd||tail_calls||memory64||single_shot||trust_owners||custom_budgets||three_flags {return false,Error.none;}var out=stdout;return squid_reuse_dependency_cli::process(out,command==Command.dependencies,args[2],args[3],dependency_path,options,squid_config_state::configured_identity);}
  var selected=Command.build_project;if command==Command.parse||command==Command.parse_project {selected=Command.parse_project;}else if command==Command.check||command==Command.check_project {selected=Command.check_project;}else if command==Command.doc_project {selected=Command.doc_project;}
  var end=first_option;if selected==Command.build_project||project_command {end=3;}var success=true;
  for filename in args[2..end] {var output=opt::none<const u8[:]>();if selected==Command.build_project {output=opt::some<const u8[:]>(args[3]);}
   var error_detail:u8[>..]=[];
   let accepted,error=processProject(stdout,selected,filename,options,profile,output,policy,error_detail,check_only,exiting,prelude,prelude_lengths,prelude_text,prelude_module,run_cache,shared);
   if error!=Error.none {var written=Error.none;if error_detail.len!=0 {written=diagnostic(stdout,filename,stageName(selected),err::error_name(error),0,0,error_detail[..]);}else {written=diagnostic(stdout,filename,stageName(selected),err::error_name(error),0,0,"Compiler operation failed");}return false,written;}
   success=success&&accepted;}
  return success,Error.none;
 }
 var success=true;var end=args.len;if command==Command.build {end=3;}
 for filename in args[2..end] {var output=opt::none<const u8[:]>();if command==Command.build {output=opt::some<const u8[:]>(args[3]);}var error_detail:u8[>..]=[];let accepted,error=process(stdout,command,filename,output,error_detail);if error!=Error.none {var written=Error.none;if error_detail.len!=0 {written=diagnostic(stdout,filename,commandName(command),err::error_name(error),0,0,error_detail[..]);}else {written=diagnostic(stdout,filename,commandName(command),err::error_name(error),0,0,"Compiler operation failed");}if written!=Error.none {return false,written;}success=false;}else if !accepted {success=false;}}
 return success,Error.none;
}
