// Owned syntax tables. Edges are stable numeric IDs; zero is absent.
namespace squid_parse_ast;
import support.pooled_buffer;
import support.error;
import support.option;
import support.native;
import .token;
import .symbols;

type Id = u32;
struct Span { start: u32 = 0, end: u32 = 0 }
struct List { start: u32 = 0, len: u32 = 0 }
type Tag = u32;
let tag_invalid: Tag = 0;
let tag_value_decl: Tag = 1;
let tag_import_decl: Tag = 2;
let tag_export_decl: Tag = 3;
let tag_import_binding: Tag = 4;
let tag_data_decl: Tag = 5;
let tag_type_alias_decl: Tag = 6;
let tag_contract_decl: Tag = 7;
let tag_contract_type_member: Tag = 8;
let tag_contract_value_member: Tag = 9;
let tag_implementation_decl: Tag = 10;
let tag_effect_decl: Tag = 11;
let tag_effect_type_decl: Tag = 12;
let tag_attribute: Tag = 14;
let tag_constraint: Tag = 15;
let tag_where_clause: Tag = 16;
let tag_constructors: Tag = 17;
let tag_effect_operations: Tag = 18;
let tag_effect_operation: Tag = 19;
let tag_name: Tag = 20;
let tag_intrinsic: Tag = 21;
let tag_integer: Tag = 22;
let tag_float: Tag = 23;
let tag_string: Tag = 24;
let tag_boolean: Tag = 25;
let tag_unit: Tag = 26;
let tag_lambda: Tag = 27;
let tag_parameter: Tag = 28;
let tag_apply: Tag = 29;
let tag_group: Tag = 30;
let tag_unary: Tag = 31;
let tag_binary: Tag = 32;
let tag_infix_chain: Tag = 33;
let tag_operator_tail: Tag = 34;
let tag_product: Tag = 35;
let tag_array: Tag = 36;
let tag_block: Tag = 37;
let tag_record: Tag = 38;
let tag_field: Tag = 39;
let tag_selector: Tag = 40;
let tag_constructor_ref: Tag = 41;
let tag_type_witness: Tag = 42;
let tag_field_access: Tag = 43;
let tag_index_access: Tag = 44;
let tag_let_stmt: Tag = 45;
let tag_rebind_stmt: Tag = 46;
let tag_use_stmt: Tag = 48;
let tag_iterator_bind: Tag = 49;
let tag_function_return_stmt: Tag = 50;
let tag_return_stmt: Tag = 51;
let tag_break_stmt: Tag = 53;
let tag_continue_stmt: Tag = 54;
let tag_if_expr: Tag = 55;
let tag_if_stmt: Tag = 56;
let tag_if_let_stmt: Tag = 57;
let tag_for_stmt: Tag = 58;
let tag_range_stmt: Tag = 59;
let tag_forever_stmt: Tag = 60;
let tag_case_expr: Tag = 61;
let tag_case_arm: Tag = 62;
let tag_pattern_row: Tag = 63;
let tag_pattern_array: Tag = 64;
let tag_pattern_rest: Tag = 65;
let tag_pattern_name: Tag = 66;
let tag_pattern_integer: Tag = 67;
let tag_pattern_boolean: Tag = 68;
let tag_pattern_product: Tag = 69;
let tag_pattern_constructor: Tag = 70;
let tag_pattern_record: Tag = 71;
let tag_pattern_field: Tag = 72;
let tag_pattern_value: Tag = 73;
let tag_type_name: Tag = 74;
let tag_type_apply: Tag = 75;
let tag_type_function: Tag = 76;
let tag_type_effect: Tag = 77;
let tag_type_product: Tag = 78;
let tag_type_array: Tag = 79;
let tag_type_record: Tag = 80;
let tag_type_field: Tag = 81;
let tag_effect_row: Tag = 82;
let tag_numeric_error: Tag = 83;
let tag_type_binder: Tag = 84;
let tag_type_usage: Tag = 85;
let tag_fork_expr: Tag = 94;
let tag_handler_stmt: Tag = 95;
let tag_comptime_for: Tag = 97;
let tag_comptime_if: Tag = 98;
let tag_comptime_project: Tag = 99;
let tag_spark_expr: Tag = 100;
let tag_entry_kernel_decl: Tag = 101;
let tag_entry_process_decl: Tag = 102;
let tag_region_expr: Tag = 103;
let tag_type_int_lit: Tag = 104;
let tag_type_int_range: Tag = 105;
let tag_type_str_lit: Tag = 106;
let tag_type_union: Tag = 107;
let tag_pattern_string: Tag = 108;
let tag_pattern_range: Tag = 109;
let tag_adapted_use: Tag = 110;
let tag_while_stmt: Tag = 111;
let tag_lazy_use_stmt: Tag = 112;
type BinderSort = u32;
let bindersort_type_: BinderSort = 0;
let bindersort_row: BinderSort = 1;
let bindersort_region: BinderSort = 2;
type UsageKind = u32;
let usagekind_unique: UsageKind = 0;
let usagekind_shared: UsageKind = 1;
let usagekind_borrow: UsageKind = 2;
let usagekind_borrow_mut: UsageKind = 3;
let usagekind_once: UsageKind = 4;
let usagekind_many: UsageKind = 5;
let usagekind_cleanup: UsageKind = 6;
let usagekind_concurrent: UsageKind = 7;
// `own T` as a function type's parameter: the function takes the argument over.
let usagekind_own: UsageKind = 8;
type NumericCode = u32;
let numericcode_integer_range: NumericCode = 0;
let numericcode_float_range: NumericCode = 1;
let numericcode_float_literal: NumericCode = 2;
type Code = u32;
let code_expected_token: Code = 0;
let code_expected_expression: Code = 1;
let code_expected_type: Code = 2;
let code_expected_pattern: Code = 3;
let code_unexpected_token: Code = 4;
let code_invalid_literal: Code = 8;
let code_nesting_limit: Code = 13;
let code_table_limit: Code = 14;
let code_private_marker: Code = 15;
let code_GPU_FRONTEND_SYNTAX_ERROR: Code = 16;
let code_function_return_required: Code = 17;
let code_spark_generator: Code = 18;
let code_string_pattern: Code = 19;
let code_string_pattern_arm: Code = 20;
let code_string_pattern_fallback: Code = 21;

struct Node { tag: Tag = 0, a: u32 = 0, b: u32 = 0, c: u32 = 0 }
// Integer literal and integer pattern payloads contain a split u64 magnitude.
fn integerMagnitude(node: Node) -> u64 {
    return (node.a as u64) | ((node.b as u64) << 32);
}

struct NumericFault { node: Id, code: NumericCode, span: Span, actual_token: squid_parse_token::Tag }
struct Diagnostic {
 code: Code, start: u32, end: u32,
 has_declaration_origin: bool = false, declaration_origin: Span = Span {..},
 has_detail_span: bool = false, detail_span: Span = Span {..},
 has_actual_token: bool = false, actual_token: squid_parse_token::Tag = squid_parse_token::eof,
 has_expected_token: bool = false, expected_token: squid_parse_token::Tag = squid_parse_token::eof
}
fn message(value: Diagnostic) -> const u8[:] {
 if value.code == code_GPU_FRONTEND_SYNTAX_ERROR { return "This syntax is not allowed in this position"; }
 if value.code == code_expected_token { return "Expected a syntax token"; }
 if value.code == code_string_pattern { return "Invalid template string. Use `{name}` captures separated by literal text in patterns, non-empty `{expr}` interpolations in expressions, and double literal braces"; }
 if value.code == code_string_pattern_arm { return "A capturing template pattern must be the sole pattern of a single-input case arm, if let, else let, or let ... else"; }
 if value.code == code_string_pattern_fallback { return "A template pattern case needs an ordinary fallback arm"; }
 if value.code == code_spark_generator { return "A spark requires one unguarded generator: @spark #[result | pattern <- source]"; }
 if value.code == code_expected_expression { return "Expected an expression"; }
 if value.code == code_function_return_required { return "A function body requires return or a do block with explicit returns"; }
 if value.code == code_expected_type { return "Expected a type"; }
 if value.code == code_expected_pattern { return "Expected a pattern"; }
 if value.code == code_unexpected_token { return "Unexpected syntax token"; }
 if value.code == code_invalid_literal { return "Invalid literal"; }
 if value.code == code_nesting_limit { return "Syntax nesting exceeds the parser limit"; }
 if value.code == code_table_limit { return "Syntax exceeds the 32-bit table limit"; }
 if value.code == code_private_marker { return "Private frontend markers are not source syntax"; }
 return "Unknown syntax diagnostic";
}

struct ValueDecl { name: squid_parse_symbols::Symbol, body: Id, annotation: Id, modifier: squid_parse_symbols::Symbol, runtime: bool, exported: bool, function_declaration: bool=false, where: List, where_node: Id, attributes: List }
struct EntryKernelDecl { name: squid_parse_symbols::Symbol, annotation: Id, stateless: bool, first: Id, second: Id, attributes: List, name_point: u32, where: List }
struct EntryProcessDecl { name: squid_parse_symbols::Symbol, annotation: Id, init: Id, step: Id, attributes: List, name_point: u32 }
struct ImplementationDecl { name: squid_parse_symbols::Symbol, parameters: List, head: Id, members: List, where: List, where_node: Id }
// `own`: the function takes the argument over (spec section 10.3).
struct Parameter { name: squid_parse_symbols::Symbol, annotation: Id, is_unit: bool, requires_return: bool, pattern_bound: bool, where: List, where_node: Id, own: bool = false }
struct Binding { pattern: Id, value: Id, annotation: Id, where: List, where_node: Id, fallback: Id }
struct ImportDecl { path: squid_parse_symbols::Symbol, namespace_: squid_parse_symbols::Symbol, bindings: List, path_span: Span, namespace_span: Span }
struct ImportBinding { name: squid_parse_symbols::Symbol, alias: squid_parse_symbols::Symbol }
struct DeclarationTraits { declaration: Id, private: bool = false, is_opaque: bool = false, published: bool = false }
struct TestMeta { declaration: Id, display_name: squid_parse_symbols::Symbol, line: u32, is_trap: bool = false }
struct RuntimeName { declaration: Id, point: u32 }
struct DeclarationNodes { root: Id, first: Id, end: Id }
struct OperatorOrigin { node: Id, span: Span, member: squid_parse_symbols::Symbol = 0, member_point: u32 = 0 }
struct TypeConversionOrigin { node: Id, point: u32 }
type TreeError = squid_error::Error;
struct NodeBuffer { storage: Node[:]=default<Node[:]>(), items: Node[:]=default<Node[:]>(), len: i64=0, failure: TreeError=squid_error::Error.none }
reusable[] var tree_NodeBuffer_runs: Node[>..]=[];
var inactive_NodeBuffer: NodeBuffer=NodeBuffer {..};
fn ensure(self_: NodeBuffer&, minimum: i64) -> TreeError { if self_.failure!=squid_error::Error.none { return self_.failure; } self_.failure=squid_support_pooled_buffer::ensure(self_,minimum,tree_NodeBuffer_runs); return self_.failure; }
fn ensureExact(self_: NodeBuffer&, minimum: i64) -> TreeError { if self_.failure!=squid_error::Error.none { return self_.failure; } self_.failure=squid_support_pooled_buffer::ensureExact(self_,minimum,tree_NodeBuffer_runs); return self_.failure; }
fn push(self_: NodeBuffer&, value: Node) { if self_.failure!=squid_error::Error.none { return; } self_.failure=squid_support_pooled_buffer::push(self_,value,tree_NodeBuffer_runs); self_.len=self_.items.len; }
fn append(self_: NodeBuffer&, values: const Node[:]) { if self_.failure!=squid_error::Error.none { return; } self_.failure=squid_support_pooled_buffer::append(self_,values,tree_NodeBuffer_runs); self_.len=self_.items.len; }
fn resize(self_: NodeBuffer&, length: i64) { squid_support_pooled_buffer::resize(self_,length); self_.len=length; }
fn resize(self_: NodeBuffer&, length: i64, value: Node) { if length<=self_.len { self_.resize(length); return; } if self_.ensure(length)!=squid_error::Error.none { return; } for index in self_.len..length { self_.storage[index]=value; } self_.items=self_.storage[..length]; self_.len=length; }
fn clear(self_: NodeBuffer&) { squid_support_pooled_buffer::clear(self_); self_.len=0; self_.failure=squid_error::Error.none; }
fn deinit(self_: NodeBuffer&) { squid_support_pooled_buffer::deinit(self_,tree_NodeBuffer_runs); self_.len=0; self_.failure=squid_error::Error.none; }
struct SpanBuffer { storage: Span[:]=default<Span[:]>(), items: Span[:]=default<Span[:]>(), len: i64=0, failure: TreeError=squid_error::Error.none }
reusable[] var tree_SpanBuffer_runs: Span[>..]=[];
var inactive_SpanBuffer: SpanBuffer=SpanBuffer {..};
fn ensure(self_: SpanBuffer&, minimum: i64) -> TreeError { if self_.failure!=squid_error::Error.none { return self_.failure; } self_.failure=squid_support_pooled_buffer::ensure(self_,minimum,tree_SpanBuffer_runs); return self_.failure; }
fn ensureExact(self_: SpanBuffer&, minimum: i64) -> TreeError { if self_.failure!=squid_error::Error.none { return self_.failure; } self_.failure=squid_support_pooled_buffer::ensureExact(self_,minimum,tree_SpanBuffer_runs); return self_.failure; }
fn push(self_: SpanBuffer&, value: Span) { if self_.failure!=squid_error::Error.none { return; } self_.failure=squid_support_pooled_buffer::push(self_,value,tree_SpanBuffer_runs); self_.len=self_.items.len; }
fn append(self_: SpanBuffer&, values: const Span[:]) { if self_.failure!=squid_error::Error.none { return; } self_.failure=squid_support_pooled_buffer::append(self_,values,tree_SpanBuffer_runs); self_.len=self_.items.len; }
fn resize(self_: SpanBuffer&, length: i64) { squid_support_pooled_buffer::resize(self_,length); self_.len=length; }
fn resize(self_: SpanBuffer&, length: i64, value: Span) { if length<=self_.len { self_.resize(length); return; } if self_.ensure(length)!=squid_error::Error.none { return; } for index in self_.len..length { self_.storage[index]=value; } self_.items=self_.storage[..length]; self_.len=length; }
fn clear(self_: SpanBuffer&) { squid_support_pooled_buffer::clear(self_); self_.len=0; self_.failure=squid_error::Error.none; }
fn deinit(self_: SpanBuffer&) { squid_support_pooled_buffer::deinit(self_,tree_SpanBuffer_runs); self_.len=0; self_.failure=squid_error::Error.none; }
struct WordBuffer { storage: u32[:]=default<u32[:]>(), items: u32[:]=default<u32[:]>(), len: i64=0, failure: TreeError=squid_error::Error.none }
reusable[] var tree_WordBuffer_runs: u32[>..]=[];
var inactive_WordBuffer: WordBuffer=WordBuffer {..};
fn ensure(self_: WordBuffer&, minimum: i64) -> TreeError { if self_.failure!=squid_error::Error.none { return self_.failure; } self_.failure=squid_support_pooled_buffer::ensure(self_,minimum,tree_WordBuffer_runs); return self_.failure; }
fn ensureExact(self_: WordBuffer&, minimum: i64) -> TreeError { if self_.failure!=squid_error::Error.none { return self_.failure; } self_.failure=squid_support_pooled_buffer::ensureExact(self_,minimum,tree_WordBuffer_runs); return self_.failure; }
fn push(self_: WordBuffer&, value: u32) { if self_.failure!=squid_error::Error.none { return; } self_.failure=squid_support_pooled_buffer::push(self_,value,tree_WordBuffer_runs); self_.len=self_.items.len; }
fn append(self_: WordBuffer&, values: const u32[:]) { if self_.failure!=squid_error::Error.none { return; } self_.failure=squid_support_pooled_buffer::append(self_,values,tree_WordBuffer_runs); self_.len=self_.items.len; }
fn resize(self_: WordBuffer&, length: i64) { squid_support_pooled_buffer::resize(self_,length); self_.len=length; }
fn resize(self_: WordBuffer&, length: i64, value: u32) { if length<=self_.len { self_.resize(length); return; } if self_.ensure(length)!=squid_error::Error.none { return; } for index in self_.len..length { self_.storage[index]=value; } self_.items=self_.storage[..length]; self_.len=length; }
fn clear(self_: WordBuffer&) { squid_support_pooled_buffer::clear(self_); self_.len=0; self_.failure=squid_error::Error.none; }
fn deinit(self_: WordBuffer&) { squid_support_pooled_buffer::deinit(self_,tree_WordBuffer_runs); self_.len=0; self_.failure=squid_error::Error.none; }
struct NameBuffer { storage: RuntimeName[:]=default<RuntimeName[:]>(), items: RuntimeName[:]=default<RuntimeName[:]>(), len: i64=0, failure: TreeError=squid_error::Error.none }
reusable[] var tree_NameBuffer_runs: RuntimeName[>..]=[];
var inactive_NameBuffer: NameBuffer=NameBuffer {..};
fn ensure(self_: NameBuffer&, minimum: i64) -> TreeError { if self_.failure!=squid_error::Error.none { return self_.failure; } self_.failure=squid_support_pooled_buffer::ensure(self_,minimum,tree_NameBuffer_runs); return self_.failure; }
fn ensureExact(self_: NameBuffer&, minimum: i64) -> TreeError { if self_.failure!=squid_error::Error.none { return self_.failure; } self_.failure=squid_support_pooled_buffer::ensureExact(self_,minimum,tree_NameBuffer_runs); return self_.failure; }
fn push(self_: NameBuffer&, value: RuntimeName) { if self_.failure!=squid_error::Error.none { return; } self_.failure=squid_support_pooled_buffer::push(self_,value,tree_NameBuffer_runs); self_.len=self_.items.len; }
fn append(self_: NameBuffer&, values: const RuntimeName[:]) { if self_.failure!=squid_error::Error.none { return; } self_.failure=squid_support_pooled_buffer::append(self_,values,tree_NameBuffer_runs); self_.len=self_.items.len; }
fn resize(self_: NameBuffer&, length: i64) { squid_support_pooled_buffer::resize(self_,length); self_.len=length; }
fn resize(self_: NameBuffer&, length: i64, value: RuntimeName) { if length<=self_.len { self_.resize(length); return; } if self_.ensure(length)!=squid_error::Error.none { return; } for index in self_.len..length { self_.storage[index]=value; } self_.items=self_.storage[..length]; self_.len=length; }
fn clear(self_: NameBuffer&) { squid_support_pooled_buffer::clear(self_); self_.len=0; self_.failure=squid_error::Error.none; }
fn deinit(self_: NameBuffer&) { squid_support_pooled_buffer::deinit(self_,tree_NameBuffer_runs); self_.len=0; self_.failure=squid_error::Error.none; }
struct TraitsBuffer { storage: DeclarationTraits[:]=default<DeclarationTraits[:]>(), items: DeclarationTraits[:]=default<DeclarationTraits[:]>(), len: i64=0, failure: TreeError=squid_error::Error.none }
reusable[] var tree_TraitsBuffer_runs: DeclarationTraits[>..]=[];
var inactive_TraitsBuffer: TraitsBuffer=TraitsBuffer {..};
fn ensure(self_: TraitsBuffer&, minimum: i64) -> TreeError { if self_.failure!=squid_error::Error.none { return self_.failure; } self_.failure=squid_support_pooled_buffer::ensure(self_,minimum,tree_TraitsBuffer_runs); return self_.failure; }
fn ensureExact(self_: TraitsBuffer&, minimum: i64) -> TreeError { if self_.failure!=squid_error::Error.none { return self_.failure; } self_.failure=squid_support_pooled_buffer::ensureExact(self_,minimum,tree_TraitsBuffer_runs); return self_.failure; }
fn push(self_: TraitsBuffer&, value: DeclarationTraits) { if self_.failure!=squid_error::Error.none { return; } self_.failure=squid_support_pooled_buffer::push(self_,value,tree_TraitsBuffer_runs); self_.len=self_.items.len; }
fn append(self_: TraitsBuffer&, values: const DeclarationTraits[:]) { if self_.failure!=squid_error::Error.none { return; } self_.failure=squid_support_pooled_buffer::append(self_,values,tree_TraitsBuffer_runs); self_.len=self_.items.len; }
fn resize(self_: TraitsBuffer&, length: i64) { squid_support_pooled_buffer::resize(self_,length); self_.len=length; }
fn resize(self_: TraitsBuffer&, length: i64, value: DeclarationTraits) { if length<=self_.len { self_.resize(length); return; } if self_.ensure(length)!=squid_error::Error.none { return; } for index in self_.len..length { self_.storage[index]=value; } self_.items=self_.storage[..length]; self_.len=length; }
fn clear(self_: TraitsBuffer&) { squid_support_pooled_buffer::clear(self_); self_.len=0; self_.failure=squid_error::Error.none; }
fn deinit(self_: TraitsBuffer&) { squid_support_pooled_buffer::deinit(self_,tree_TraitsBuffer_runs); self_.len=0; self_.failure=squid_error::Error.none; }
struct TestBuffer { storage: TestMeta[:]=default<TestMeta[:]>(), items: TestMeta[:]=default<TestMeta[:]>(), len: i64=0, failure: TreeError=squid_error::Error.none }
reusable[] var tree_TestBuffer_runs: TestMeta[>..]=[];
var inactive_TestBuffer: TestBuffer=TestBuffer {..};
fn ensure(self_: TestBuffer&, minimum: i64) -> TreeError { if self_.failure!=squid_error::Error.none { return self_.failure; } self_.failure=squid_support_pooled_buffer::ensure(self_,minimum,tree_TestBuffer_runs); return self_.failure; }
fn ensureExact(self_: TestBuffer&, minimum: i64) -> TreeError { if self_.failure!=squid_error::Error.none { return self_.failure; } self_.failure=squid_support_pooled_buffer::ensureExact(self_,minimum,tree_TestBuffer_runs); return self_.failure; }
fn clear(self_: TestBuffer&) { squid_support_pooled_buffer::clear(self_); self_.len=0; self_.failure=squid_error::Error.none; }
fn push(self_: TestBuffer&, value: TestMeta) { if self_.failure!=squid_error::Error.none { return; } self_.failure=squid_support_pooled_buffer::push(self_,value,tree_TestBuffer_runs); self_.len=self_.items.len; }
fn append(self_: TestBuffer&, values: const TestMeta[:]) { if self_.failure!=squid_error::Error.none { return; } self_.failure=squid_support_pooled_buffer::append(self_,values,tree_TestBuffer_runs); self_.len=self_.items.len; }
fn deinit(self_: TestBuffer&) { squid_support_pooled_buffer::deinit(self_,tree_TestBuffer_runs); self_.len=0; self_.failure=squid_error::Error.none; }
struct DeclarationBuffer { storage: DeclarationNodes[:]=default<DeclarationNodes[:]>(), items: DeclarationNodes[:]=default<DeclarationNodes[:]>(), len: i64=0, failure: TreeError=squid_error::Error.none }
reusable[] var tree_DeclarationBuffer_runs: DeclarationNodes[>..]=[];
var inactive_DeclarationBuffer: DeclarationBuffer=DeclarationBuffer {..};
fn ensure(self_: DeclarationBuffer&, minimum: i64) -> TreeError { if self_.failure!=squid_error::Error.none { return self_.failure; } self_.failure=squid_support_pooled_buffer::ensure(self_,minimum,tree_DeclarationBuffer_runs); return self_.failure; }
fn ensureExact(self_: DeclarationBuffer&, minimum: i64) -> TreeError { if self_.failure!=squid_error::Error.none { return self_.failure; } self_.failure=squid_support_pooled_buffer::ensureExact(self_,minimum,tree_DeclarationBuffer_runs); return self_.failure; }
fn push(self_: DeclarationBuffer&, value: DeclarationNodes) { if self_.failure!=squid_error::Error.none { return; } self_.failure=squid_support_pooled_buffer::push(self_,value,tree_DeclarationBuffer_runs); self_.len=self_.items.len; }
fn append(self_: DeclarationBuffer&, values: const DeclarationNodes[:]) { if self_.failure!=squid_error::Error.none { return; } self_.failure=squid_support_pooled_buffer::append(self_,values,tree_DeclarationBuffer_runs); self_.len=self_.items.len; }
fn resize(self_: DeclarationBuffer&, length: i64) { squid_support_pooled_buffer::resize(self_,length); self_.len=length; }
fn resize(self_: DeclarationBuffer&, length: i64, value: DeclarationNodes) { if length<=self_.len { self_.resize(length); return; } if self_.ensure(length)!=squid_error::Error.none { return; } for index in self_.len..length { self_.storage[index]=value; } self_.items=self_.storage[..length]; self_.len=length; }
fn clear(self_: DeclarationBuffer&) { squid_support_pooled_buffer::clear(self_); self_.len=0; self_.failure=squid_error::Error.none; }
fn deinit(self_: DeclarationBuffer&) { squid_support_pooled_buffer::deinit(self_,tree_DeclarationBuffer_runs); self_.len=0; self_.failure=squid_error::Error.none; }
struct DiagnosticBuffer { storage: Diagnostic[:]=default<Diagnostic[:]>(), items: Diagnostic[:]=default<Diagnostic[:]>(), len: i64=0, failure: TreeError=squid_error::Error.none }
reusable[] var tree_DiagnosticBuffer_runs: Diagnostic[>..]=[];
var inactive_DiagnosticBuffer: DiagnosticBuffer=DiagnosticBuffer {..};
fn ensure(self_: DiagnosticBuffer&, minimum: i64) -> TreeError { if self_.failure!=squid_error::Error.none { return self_.failure; } self_.failure=squid_support_pooled_buffer::ensure(self_,minimum,tree_DiagnosticBuffer_runs); return self_.failure; }
fn push(self_: DiagnosticBuffer&, value: Diagnostic) { if self_.failure!=squid_error::Error.none { return; } self_.failure=squid_support_pooled_buffer::push(self_,value,tree_DiagnosticBuffer_runs); self_.len=self_.items.len; }
fn append(self_: DiagnosticBuffer&, values: const Diagnostic[:]) { if self_.failure!=squid_error::Error.none { return; } self_.failure=squid_support_pooled_buffer::append(self_,values,tree_DiagnosticBuffer_runs); self_.len=self_.items.len; }
fn resize(self_: DiagnosticBuffer&, length: i64) { squid_support_pooled_buffer::resize(self_,length); self_.len=length; }
fn resize(self_: DiagnosticBuffer&, length: i64, value: Diagnostic) { if length<=self_.len { self_.resize(length); return; } if self_.ensure(length)!=squid_error::Error.none { return; } for index in self_.len..length { self_.storage[index]=value; } self_.items=self_.storage[..length]; self_.len=length; }
fn clear(self_: DiagnosticBuffer&) { squid_support_pooled_buffer::clear(self_); self_.len=0; self_.failure=squid_error::Error.none; }
fn deinit(self_: DiagnosticBuffer&) { squid_support_pooled_buffer::deinit(self_,tree_DiagnosticBuffer_runs); self_.len=0; self_.failure=squid_error::Error.none; }
struct OperatorBuffer { storage: OperatorOrigin[:]=default<OperatorOrigin[:]>(), items: OperatorOrigin[:]=default<OperatorOrigin[:]>(), len: i64=0, failure: TreeError=squid_error::Error.none }
reusable[] var tree_OperatorBuffer_runs: OperatorOrigin[>..]=[];
var inactive_OperatorBuffer: OperatorBuffer=OperatorBuffer {..};
fn ensure(self_: OperatorBuffer&, minimum: i64) -> TreeError { if self_.failure!=squid_error::Error.none { return self_.failure; } self_.failure=squid_support_pooled_buffer::ensure(self_,minimum,tree_OperatorBuffer_runs); return self_.failure; }
fn ensureExact(self_: OperatorBuffer&, minimum: i64) -> TreeError { if self_.failure!=squid_error::Error.none { return self_.failure; } self_.failure=squid_support_pooled_buffer::ensureExact(self_,minimum,tree_OperatorBuffer_runs); return self_.failure; }
fn push(self_: OperatorBuffer&, value: OperatorOrigin) { if self_.failure!=squid_error::Error.none { return; } self_.failure=squid_support_pooled_buffer::push(self_,value,tree_OperatorBuffer_runs); self_.len=self_.items.len; }
fn append(self_: OperatorBuffer&, values: const OperatorOrigin[:]) { if self_.failure!=squid_error::Error.none { return; } self_.failure=squid_support_pooled_buffer::append(self_,values,tree_OperatorBuffer_runs); self_.len=self_.items.len; }
fn resize(self_: OperatorBuffer&, length: i64) { squid_support_pooled_buffer::resize(self_,length); self_.len=length; }
fn resize(self_: OperatorBuffer&, length: i64, value: OperatorOrigin) { if length<=self_.len { self_.resize(length); return; } if self_.ensure(length)!=squid_error::Error.none { return; } for index in self_.len..length { self_.storage[index]=value; } self_.items=self_.storage[..length]; self_.len=length; }
fn clear(self_: OperatorBuffer&) { squid_support_pooled_buffer::clear(self_); self_.len=0; self_.failure=squid_error::Error.none; }
fn deinit(self_: OperatorBuffer&) { squid_support_pooled_buffer::deinit(self_,tree_OperatorBuffer_runs); self_.len=0; self_.failure=squid_error::Error.none; }
struct ConversionBuffer { storage: TypeConversionOrigin[:]=default<TypeConversionOrigin[:]>(), items: TypeConversionOrigin[:]=default<TypeConversionOrigin[:]>(), len: i64=0, failure: TreeError=squid_error::Error.none }
reusable[] var tree_ConversionBuffer_runs: TypeConversionOrigin[>..]=[];
var inactive_ConversionBuffer: ConversionBuffer=ConversionBuffer {..};
fn ensure(self_: ConversionBuffer&, minimum: i64) -> TreeError { if self_.failure!=squid_error::Error.none { return self_.failure; } self_.failure=squid_support_pooled_buffer::ensure(self_,minimum,tree_ConversionBuffer_runs); return self_.failure; }
fn ensureExact(self_: ConversionBuffer&, minimum: i64) -> TreeError { if self_.failure!=squid_error::Error.none { return self_.failure; } self_.failure=squid_support_pooled_buffer::ensureExact(self_,minimum,tree_ConversionBuffer_runs); return self_.failure; }
fn push(self_: ConversionBuffer&, value: TypeConversionOrigin) { if self_.failure!=squid_error::Error.none { return; } self_.failure=squid_support_pooled_buffer::push(self_,value,tree_ConversionBuffer_runs); self_.len=self_.items.len; }
fn append(self_: ConversionBuffer&, values: const TypeConversionOrigin[:]) { if self_.failure!=squid_error::Error.none { return; } self_.failure=squid_support_pooled_buffer::append(self_,values,tree_ConversionBuffer_runs); self_.len=self_.items.len; }
fn resize(self_: ConversionBuffer&, length: i64) { squid_support_pooled_buffer::resize(self_,length); self_.len=length; }
fn resize(self_: ConversionBuffer&, length: i64, value: TypeConversionOrigin) { if length<=self_.len { self_.resize(length); return; } if self_.ensure(length)!=squid_error::Error.none { return; } for index in self_.len..length { self_.storage[index]=value; } self_.items=self_.storage[..length]; self_.len=length; }
fn clear(self_: ConversionBuffer&) { squid_support_pooled_buffer::clear(self_); self_.len=0; self_.failure=squid_error::Error.none; }
fn deinit(self_: ConversionBuffer&) { squid_support_pooled_buffer::deinit(self_,tree_ConversionBuffer_runs); self_.len=0; self_.failure=squid_error::Error.none; }
struct TreeState {
    references:u32=1, owner_id: u64=0, generation: u64=0,
    nodes: NodeBuffer=NodeBuffer {..},
    spans: SpanBuffer=SpanBuffer {..},
    extra: WordBuffer=WordBuffer {..},
    roots: WordBuffer=WordBuffer {..},
    runtime_names: NameBuffer=NameBuffer {..},
    constant_names: NameBuffer=NameBuffer {..},
    test_meta: TestBuffer=TestBuffer {..},
    declaration_traits: TraitsBuffer=TraitsBuffer {..},
    declaration_nodes: DeclarationBuffer=DeclarationBuffer {..},
    diagnostics: DiagnosticBuffer=DiagnosticBuffer {..},
    operator_origins: OperatorBuffer=OperatorBuffer {..},
    type_conversion_origins: ConversionBuffer=ConversionBuffer {..},
}
reusable var tree_states: TreeState[>..]=[];
var next_tree_generation: u64=1;
struct Tree {
    owner_id: u64=0, lease: u32=0, generation: u64=0, has_typed_staging: bool=false,
    nodes: NodeBuffer& =inactive_NodeBuffer,
    spans: SpanBuffer& =inactive_SpanBuffer,
    extra: WordBuffer& =inactive_WordBuffer,
    roots: WordBuffer& =inactive_WordBuffer,
    runtime_names: NameBuffer& =inactive_NameBuffer,
    constant_names: NameBuffer& =inactive_NameBuffer,
    test_meta: TestBuffer& =inactive_TestBuffer,
    declaration_traits: TraitsBuffer& =inactive_TraitsBuffer,
    declaration_nodes: DeclarationBuffer& =inactive_DeclarationBuffer,
    diagnostics: DiagnosticBuffer& =inactive_DiagnosticBuffer,
    operator_origins: OperatorBuffer& =inactive_OperatorBuffer,
    type_conversion_origins: ConversionBuffer& =inactive_ConversionBuffer,
}
fn valid(self_: const Tree&) -> bool { return self_.lease!=0 && self_.owner_id!=0 && self_.lease-1<tree_states.len && tree_states[self_.lease-1].owner_id==self_.owner_id && tree_states[self_.lease-1].generation==self_.generation; }
// Reattach a live pooled header without copying or retaining syntax storage.
fn canonical(self_:const Tree&)->Tree {
 if self_.lease==0 {assert(self_.owner_id==0 && self_.generation==0);assert(self_.nodes .== inactive_NodeBuffer && self_.spans .== inactive_SpanBuffer && self_.extra .== inactive_WordBuffer && self_.roots .== inactive_WordBuffer && self_.runtime_names .== inactive_NameBuffer && self_.constant_names .== inactive_NameBuffer && self_.test_meta .== inactive_TestBuffer && self_.declaration_traits .== inactive_TraitsBuffer && self_.declaration_nodes .== inactive_DeclarationBuffer && self_.diagnostics .== inactive_DiagnosticBuffer && self_.operator_origins .== inactive_OperatorBuffer && self_.type_conversion_origins .== inactive_ConversionBuffer);return Tree{has_typed_staging:self_.has_typed_staging,..};}
 assert(valid(self_));let state:TreeState& =tree_states[self_.lease-1];assert(self_.nodes .== state.nodes && self_.spans .== state.spans && self_.extra .== state.extra && self_.roots .== state.roots && self_.runtime_names .== state.runtime_names && self_.constant_names .== state.constant_names && self_.test_meta .== state.test_meta && self_.declaration_traits .== state.declaration_traits && self_.declaration_nodes .== state.declaration_nodes && self_.diagnostics .== state.diagnostics && self_.operator_origins .== state.operator_origins && self_.type_conversion_origins .== state.type_conversion_origins);
 return Tree{owner_id:self_.owner_id,lease:self_.lease,generation:self_.generation,has_typed_staging:self_.has_typed_staging,nodes:state.nodes,spans:state.spans,extra:state.extra,roots:state.roots,runtime_names:state.runtime_names,constant_names:state.constant_names,test_meta:state.test_meta,declaration_traits:state.declaration_traits,declaration_nodes:state.declaration_nodes,diagnostics:state.diagnostics,operator_origins:state.operator_origins,type_conversion_origins:state.type_conversion_origins};
}
fn pushNodeAndSpan(nodes: NodeBuffer&, spans: SpanBuffer&, node: Node, span: Span) -> Id, TreeError {
    let n = nodes.len;
    if n < nodes.storage.len && n < spans.storage.len && nodes.failure == squid_error::Error.none && spans.failure == squid_error::Error.none {
        let next = n + 1;
        nodes.storage[n] = node;
        nodes.items = nodes.storage[..next];
        nodes.len = next;
        spans.storage[n] = span;
        spans.items = spans.storage[..next];
        spans.len = next;
        return n as Id, squid_error::Error.none;
    }
    nodes.push(node);
    if nodes.failure != squid_error::Error.none { return 0, nodes.failure; }
    spans.push(span);
    if spans.failure != squid_error::Error.none { return 0, spans.failure; }
    return n as Id, squid_error::Error.none;
}
fn addNodeAndSpan(tree: Tree&, node: Node, span: Span) -> Id, TreeError {
    return pushNodeAndSpan(tree.nodes, tree.spans, node, span);
}
fn initPooledEmpty() -> Tree,TreeError {
    if next_tree_generation==0xffffffffffffffff || tree_states.len>=0xffffffff { return Tree {..},squid_error::Error.out_of_memory; }
    let generation=next_tree_generation; next_tree_generation++;
    let owner=squid_native::fresh_owner_id(); let index=tree_states.alloc_index(TreeState {owner_id:owner,generation:generation, ..});
    let state: TreeState& =tree_states[index];
    return Tree {owner_id:owner,lease:(index+1) as u32,generation:generation,
        nodes:state.nodes,
        spans:state.spans,
        extra:state.extra,
        roots:state.roots,
        runtime_names:state.runtime_names,
        constant_names:state.constant_names,
        test_meta:state.test_meta,
        declaration_traits:state.declaration_traits,
        declaration_nodes:state.declaration_nodes,
        diagnostics:state.diagnostics,
        operator_origins:state.operator_origins,
        type_conversion_origins:state.type_conversion_origins,
     ..},squid_error::Error.none;
}
fn resetPooled(self_: Tree&) -> TreeError {
    assert(self_.valid());
    self_.has_typed_staging=false;
    self_.nodes.clear();
    self_.spans.clear();
    self_.extra.clear();
    self_.roots.clear();
    self_.runtime_names.clear();
    self_.constant_names.clear();
    self_.test_meta.clear();
    self_.declaration_traits.clear();
    self_.declaration_nodes.clear();
    self_.diagnostics.clear();
    self_.operator_origins.clear();
    self_.type_conversion_origins.clear();
    self_.nodes.push(Node {..});
    self_.spans.push(Span {..});
    return self_.failure();
}
fn initPooled() -> Tree,TreeError {
    var tree,err=initPooledEmpty();
    if err!=squid_error::Error.none { return Tree {..},err; }
    tree.nodes.push(Node {..}); tree.spans.push(Span {..});
    let error=tree.failure(); if error!=squid_error::Error.none { tree.deinit(); return Tree {..},error; }
    return tree,squid_error::Error.none;
}
fn init() -> Tree,TreeError { return initPooled(); }
// Copy the tables of a successful parse into the candidate's own tree.
fn copyParsed(self_:Tree&,previous:const Tree&)->TreeError {
    assert(previous.diagnostics.len==0);
    self_.nodes.clear();
    self_.spans.clear();
    self_.nodes.append(previous.nodes.items);
    self_.spans.append(previous.spans.items);
    self_.extra.append(previous.extra.items);
    self_.roots.append(previous.roots.items);
    self_.runtime_names.append(previous.runtime_names.items);
    self_.constant_names.append(previous.constant_names.items);
    self_.test_meta.append(previous.test_meta.items);
    self_.declaration_traits.append(previous.declaration_traits.items);
    self_.declaration_nodes.append(previous.declaration_nodes.items);
    self_.operator_origins.append(previous.operator_origins.items);
    self_.type_conversion_origins.append(previous.type_conversion_origins.items);
    self_.has_typed_staging=previous.has_typed_staging;
    return self_.failure();
}
fn failure(self_: const Tree&) -> TreeError {
    assert(self_.valid());
    if self_.nodes.failure!=squid_error::Error.none { return self_.nodes.failure; }
    if self_.spans.failure!=squid_error::Error.none { return self_.spans.failure; }
    if self_.extra.failure!=squid_error::Error.none { return self_.extra.failure; }
    if self_.roots.failure!=squid_error::Error.none { return self_.roots.failure; }
    if self_.runtime_names.failure!=squid_error::Error.none { return self_.runtime_names.failure; }
    if self_.constant_names.failure!=squid_error::Error.none { return self_.constant_names.failure; }
    if self_.test_meta.failure!=squid_error::Error.none { return self_.test_meta.failure; }
    if self_.declaration_traits.failure!=squid_error::Error.none { return self_.declaration_traits.failure; }
    if self_.declaration_nodes.failure!=squid_error::Error.none { return self_.declaration_nodes.failure; }
    if self_.diagnostics.failure!=squid_error::Error.none { return self_.diagnostics.failure; }
    if self_.operator_origins.failure!=squid_error::Error.none { return self_.operator_origins.failure; }
    if self_.type_conversion_origins.failure!=squid_error::Error.none { return self_.type_conversion_origins.failure; }
    return squid_error::Error.none;
}
// Retained project syntax is immutable. The loader makes a private copy
// before relocating any node and holds each shared tree until its revision ends.
fn retainParsed(self_:const Tree&)->Tree,TreeError {
    assert(self_.valid() && self_.diagnostics.len==0);
    let state .= tree_states[self_.lease-1];
    if state.references==0xffffffff {return Tree{..},squid_error::Error.out_of_memory;}
    state.references++;
    return canonical(self_),squid_error::Error.none;
}
fn deinit(self_: Tree&) {
    if self_.lease==0 { return; } assert(self_.valid());
    let state .= tree_states[self_.lease-1];
    assert(state.references!=0);
    state.references--;
    if state.references!=0 {self_=Tree{..};return;}
    self_.nodes.deinit();
    self_.spans.deinit();
    self_.extra.deinit();
    self_.roots.deinit();
    self_.runtime_names.deinit();
    self_.constant_names.deinit();
    self_.test_meta.deinit();
    self_.declaration_traits.deinit();
    self_.declaration_nodes.deinit();
    self_.diagnostics.deinit();
    self_.operator_origins.deinit();
    self_.type_conversion_origins.deinit();
    let index=self_.lease-1; tree_states[index].owner_id=0; tree_states.free(index); self_=Tree {..};
}
fn node(tree: const Tree&, id: Id) -> Node { return tree.nodes.items[id]; }
fn span(tree: const Tree&, id: Id) -> Span { return tree.spans.items[id]; }
fn declaration_nodes(tree: const Tree&, root: Id) -> List, bool {
 for owner in tree.declaration_nodes.items {
  if owner.root != root { continue; }
  if owner.first == 0 || owner.first >= owner.end || owner.end > tree.nodes.len || root < owner.first || root >= owner.end { return List {..}, false; }
  return List {owner.first, owner.end-owner.first, ..}, true;
 }
 return List {..}, false;
}
fn testMeta(tree: const Tree&, id: Id) -> squid_support::Option<TestMeta> {
    var lo = 0;
    var hi = tree.test_meta.len;
    while lo < hi {
        let mid = lo + (hi - lo) / 2;
        let meta = tree.test_meta.items[mid];
        if meta.declaration < id { lo = mid + 1; }
        else if meta.declaration > id { hi = mid; }
        else { return squid_support::some(meta); }
    }
    return squid_support::none<TestMeta>();
}
fn declaration_traits(tree: const Tree&, id: Id) -> DeclarationTraits {
 var lo = 0; var hi = tree.declaration_traits.len;
 while lo < hi { let mid = lo + (hi-lo)/2; let v = tree.declaration_traits.items[mid]; if v.declaration < id { lo = mid+1; } else { hi = mid; } }
 if lo < tree.declaration_traits.len && tree.declaration_traits.items[lo].declaration == id { return tree.declaration_traits.items[lo]; }
 return DeclarationTraits { declaration: id , ..};
}
fn find_name(items: const RuntimeName[:], id: Id) -> u32, bool {
 var lo = 0; var hi = items.len;
 while lo < hi { let mid = lo+(hi-lo)/2; if items[mid].declaration < id { lo = mid+1; } else { hi = mid; } }
 if lo < items.len && items[lo].declaration == id { return items[lo].point, true; }
 return 0, false;
}
fn runtime_name_point(tree: const Tree&, id: Id) -> u32, bool { return find_name(tree.runtime_names.items, id); }
fn value_name_point(tree: const Tree&, id: Id) -> u32, bool {
 let p, found = runtime_name_point(tree,id); if found { return p,true; }
 return find_name(tree.constant_names.items,id);
}
fn numeric_fault(tree: const Tree&, id: Id) -> NumericFault {
 let n = node(tree,id); var actual = squid_parse_token::float;
 if n.a == numericcode_integer_range { actual = squid_parse_token::integer; }
 return NumericFault {id, n.a, Span {n.b,n.c, ..}, actual, ..};
}
fn type_conversion_origin(tree: const Tree&, id: Id) -> u32 {
 var point = span(tree,id).start;
 for origin in tree.type_conversion_origins.items { if origin.node == id && origin.point < point { point = origin.point; } }
 return point;
}
fn list(tree: const Tree&, range: List) -> const u32[:] { return tree.extra.items[range.start..range.start+range.len]; }
// A named do block stores its synthetic binding ahead of the source suite.
// Providers use the source suite as-is. Callable adapters bind the header once.
fn blockChildren(tree: const Tree&, id: Id, include_adapter: bool) -> const Id[:] {
 let n=node(tree,id);
 let statements=list(tree,List {n.a,n.b, ..});
 if n.c!=0 && !include_adapter { return statements[1..]; }
 return statements;
}
fn children(tree: const Tree&, id: Id) -> const Id[:] {
 let n=node(tree,id);
 if n.tag == tag_record { return list(tree,List {n.b,n.c, ..}); }
 if n.tag == tag_block { return blockChildren(tree,id,false); }
 if n.tag == tag_product || n.tag == tag_array || n.tag == tag_region_expr || n.tag == tag_constructors || n.tag == tag_effect_operations || n.tag == tag_pattern_product || n.tag == tag_pattern_record || n.tag == tag_pattern_row || n.tag == tag_pattern_array || n.tag == tag_type_product || n.tag == tag_type_array || n.tag == tag_type_record || n.tag == tag_type_union { return list(tree,List {n.a,n.b, ..}); }
 return tree.extra.items[..0];
}
fn quantifier_predicates(tree: const Tree&, id: Id) -> Id { return tree.extra.items[node(tree,id).c+1]; }
fn value_decl(tree: const Tree&, id: Id) -> ValueDecl {
 let n=node(tree,id); let x=tree.extra.items[n.c..n.c+9];
 return ValueDecl {n.a,n.b,x[0],x[1],x[2]==1,(x[7]&1)!=0,(x[7]&2)!=0,List {x[3],x[4], ..},x[8],List {x[5],x[6], ..}, ..};
}
fn entry_kernel_decl(tree: const Tree&, id: Id) -> EntryKernelDecl {
 let n=node(tree,id); let x=tree.extra.items[n.c..n.c+8];
 return EntryKernelDecl {n.a,n.b,x[0]==0,x[1],x[2],List {x[3],x[4], ..},x[5],List {x[6],x[7], ..}, ..};
}
fn entry_process_decl(tree: const Tree&, id: Id) -> EntryProcessDecl {
 let n=node(tree,id); let x=tree.extra.items[n.c..n.c+5];
 return EntryProcessDecl {n.a,n.b,x[0],x[1],List {x[2],x[3], ..},x[4], ..};
}
fn spark_source(tree: const Tree&, id: Id) -> Id { return tree.extra.items[node(tree,id).c]; }
fn spark_end(tree: const Tree&, id: Id) -> Id { return tree.extra.items[node(tree,id).c+1]; }
fn spark_is_parallel(tree: const Tree&, id: Id) -> bool { return (tree.extra.items[node(tree,id).c+2] & 3) != 0; }
fn spark_is_packed(tree: const Tree&, id: Id) -> bool { return (tree.extra.items[node(tree,id).c+2] & 4) != 0; }
fn spark_extra_dim_count(tree: const Tree&, id: Id) -> u32 { return (tree.extra.items[node(tree,id).c+2] >> 8) & 0xff; }
fn spark_extra_dim_pattern(tree: const Tree&, id: Id, dim: u32) -> Id { return tree.extra.items[node(tree,id).c+5+dim*3]; }
fn spark_extra_dim_start(tree: const Tree&, id: Id, dim: u32) -> Id { return tree.extra.items[node(tree,id).c+6+dim*3]; }
fn spark_extra_dim_end(tree: const Tree&, id: Id, dim: u32) -> Id { return tree.extra.items[node(tree,id).c+7+dim*3]; }
fn spark_init(tree: const Tree&, id: Id) -> Id { return tree.extra.items[node(tree,id).c+3]; }
fn spark_combine(tree: const Tree&, id: Id) -> Id { return tree.extra.items[node(tree,id).c+4]; }
fn for_is_in_place(tree: const Tree&, id: Id) -> bool {
 let n=node(tree,id);
 return n.tag==tag_for_stmt && ((n.c as i64)+2)<tree.extra.items.len && (tree.extra.items[n.c+2]&2)!=0;
}
fn implementation(tree: const Tree&, id: Id) -> ImplementationDecl {
 let n=node(tree,id); let x=tree.extra.items[n.c..n.c+6]; let members=node(tree,n.b);
 return ImplementationDecl {n.a,List {x[0],x[1], ..},x[2],List {members.a,members.b, ..},List {x[3],x[4], ..},x[5], ..};
}
fn parameter(tree: const Tree&, id: Id) -> Parameter {
 let n=node(tree,id); let x=tree.extra.items[n.c..n.c+4];
 return Parameter {n.a,n.b,(x[0]&1)!=0,(x[0]&2)!=0,(x[0]&4)!=0,List {x[1],x[2], ..},x[3],(x[0]&8)!=0};
}
fn binding(tree: const Tree&, id: Id) -> Binding {
 let n=node(tree,id); let x=tree.extra.items[n.c..n.c+5];
 return Binding {n.a,n.b,x[0],List {x[1],x[2], ..},x[4],x[3], ..};
}
fn import_decl(tree: const Tree&, id: Id) -> ImportDecl {
 let n=node(tree,id); let x=tree.extra.items[n.c..n.c+6];
 return ImportDecl {n.a,x[1],List {n.b,x[0], ..},Span {x[2],x[3], ..},Span {x[4],x[5], ..}, ..};
}
fn import_binding(tree: const Tree&, id: Id) -> ImportBinding { let n=node(tree,id); return ImportBinding {n.a,n.b, ..}; }

fn code_name(code: Code) -> const u8[:] {
 if code==code_expected_token { return "expected_token"; }
 if code==code_spark_generator { return "spark_generator"; }
 if code==code_string_pattern || code==code_string_pattern_arm || code==code_string_pattern_fallback { return "syntax_error"; }
 if code==code_expected_expression { return "expected_expression"; }
 if code==code_expected_type { return "expected_type"; }
 if code==code_expected_pattern { return "expected_pattern"; }
 if code==code_unexpected_token { return "unexpected_token"; }
 if code==code_invalid_literal { return "invalid_literal"; }
 if code==code_nesting_limit { return "nesting_limit"; }
 if code==code_table_limit { return "table_limit"; }
 if code==code_private_marker { return "private_marker"; }
 if code==code_GPU_FRONTEND_SYNTAX_ERROR { return "GPU_FRONTEND_SYNTAX_ERROR"; }
 if code==code_function_return_required { return "function_return_required"; }
 return "unknown";
}

let compiler_hint_none: u8 = 0;
let compiler_hint_inline: u8 = 1;
let compiler_hint_cold: u8 = 2;

fn compilerHintAttr(tree: const Tree&, pool: const squid_parse_symbols::Pool&, attr_id: Id) -> u8 {
 if attr_id == 0 || node(tree, attr_id).tag != tag_attribute { return compiler_hint_none; }
 let payload = node(tree, attr_id).a;
 if payload == 0 || node(tree, payload).tag != tag_name { return compiler_hint_none; }
 let text = pool.get(node(tree, payload).a);
 if text == "inline" { return compiler_hint_inline; }
 if text == "cold" || text == "noinline" { return compiler_hint_cold; }
 return compiler_hint_none;
}

fn hasNonHintAttributes(tree: const Tree&, pool: const squid_parse_symbols::Pool&, attrs: List) -> bool {
 for attr in list(tree, attrs) {
  if compilerHintAttr(tree, pool, attr) == compiler_hint_none { return true; }
 }
 return false;
}

fn declarationInlineHint(tree: const Tree&, pool: const squid_parse_symbols::Pool&, attrs: List) -> u8, bool {
 var hint: u8 = compiler_hint_none;
 var conflict = false;
 for attr in list(tree, attrs) {
  let h = compilerHintAttr(tree, pool, attr);
  if h == compiler_hint_none { continue; }
  if hint != compiler_hint_none && hint != h { conflict = true; }
  hint = h;
 }
 return hint, conflict;
}

let packed_width_none: u8 = 0;
let packed_width_auto: u8 = 1;
let packed_width_u8: u8 = 8;
let packed_width_u16: u8 = 16;
let packed_width_u32: u8 = 32;
let packed_width_u64: u8 = 64;

fn isPackedAttr(tree: const Tree&, pool: const squid_parse_symbols::Pool&, attr_id: Id) -> bool {
 if attr_id == 0 || node(tree, attr_id).tag != tag_attribute { return false; }
 let payload = node(tree, attr_id).a;
 if payload == 0 { return false; }
 let pn = node(tree, payload);
 if pn.tag == tag_name { return pool.get(pn.a) == "packed"; }
 if pn.tag == tag_apply && pn.a != 0 {
  let head = node(tree, pn.a);
  if head.tag == tag_name { return pool.get(head.a) == "packed"; }
 }
 return false;
}
fn isDeriveAttr(tree: const Tree&, pool: const squid_parse_symbols::Pool&, attr_id: Id) -> bool {
 if attr_id == 0 || node(tree, attr_id).tag != tag_attribute { return false; }
 let payload = node(tree, attr_id).a;
 if payload == 0 { return false; }
 let pn = node(tree, payload);
 if pn.tag == tag_apply && pn.a != 0 {
  let head = node(tree, pn.a);
  if head.tag == tag_name { return pool.get(head.a) == "derive"; }
 }
 return false;
}

fn packedAttrWidth(tree: const Tree&, pool: const squid_parse_symbols::Pool&, attr_id: Id) -> u8, bool {
 if !isPackedAttr(tree, pool, attr_id) { return packed_width_none, false; }
 let payload = node(tree, attr_id).a;
 let pn = node(tree, payload);
 if pn.tag == tag_name { return packed_width_auto, false; }
 var arg = pn.b;
 while arg != 0 && node(tree, arg).tag == tag_group { arg = node(tree, arg).a; }
 if arg == 0 || node(tree, arg).tag != tag_name { return packed_width_none, true; }
 let carrier = pool.get(node(tree, arg).a);
 if carrier == "U8" { return packed_width_u8, false; }
 if carrier == "U16" { return packed_width_u16, false; }
 if carrier == "U32" { return packed_width_u32, false; }
 if carrier == "U64" { return packed_width_u64, false; }
 return packed_width_none, true;
}

fn declarationPackedWidth(tree: const Tree&, pool: const squid_parse_symbols::Pool&, attrs: List) -> u8, bool {
 var width: u8 = packed_width_none;
 var invalid = false;
 for attr in list(tree, attrs) {
  if !isPackedAttr(tree, pool, attr) { continue; }
  let w, bad = packedAttrWidth(tree, pool, attr);
  if bad { invalid = true; continue; }
  if width != packed_width_none && width != w { invalid = true; }
  width = w;
 }
 return width, invalid;
}

// Helpers shared by `check` and `core_builder` for demand-driven `<~` batch barriers.
fn lazySymIn(sym: u32, list: const u32[:]) -> bool {
 if sym == 0 { return false; }
 for item in list { if item == sym { return true; } }
 return false;
}

fn lazySymPush(sym: u32, out: u32[64]&, out_len: i64&, overflow: bool&) {
 if sym == 0 { return; }
 for i in 0..out_len { if out[i] == sym { return; } }
 if out_len >= 64 { overflow = true; return; }
 out[out_len] = sym;
 out_len += 1;
}

recursive fn lazyCollectExprSyms(tree: const Tree&, id: Id, out: u32[64]&, out_len: i64&, overflow: bool&, depth: i64) {
 if id == 0 || overflow { return; }
 if depth >= 64 { overflow = true; return; }
 let n = node(tree, id);
 match n.tag {
  20 => { lazySymPush(n.a, out, out_len, overflow); }, // tag_name
  110 => { lazyCollectExprSyms(tree, n.a, out, out_len, overflow, depth + 1); }, // tag_adapted_use
  39 => { // tag_field
   if n.b == 0 { lazySymPush(n.a, out, out_len, overflow); }
   else { lazyCollectExprSyms(tree, n.b, out, out_len, overflow, depth + 1); }
  },
  29, 44 => { // tag_apply, tag_index_access
   lazyCollectExprSyms(tree, n.a, out, out_len, overflow, depth + 1);
   lazyCollectExprSyms(tree, n.b, out, out_len, overflow, depth + 1);
  },
  30, 42, 43, 99 => { // tag_group, tag_type_witness, tag_field_access, tag_comptime_project
   lazyCollectExprSyms(tree, n.a, out, out_len, overflow, depth + 1);
  },
  31, 34 => { // tag_unary, tag_operator_tail
   lazyCollectExprSyms(tree, n.b, out, out_len, overflow, depth + 1);
  },
  32 => { // tag_binary
   lazyCollectExprSyms(tree, n.b, out, out_len, overflow, depth + 1);
   lazyCollectExprSyms(tree, n.c, out, out_len, overflow, depth + 1);
  },
  33 => { // tag_infix_chain
   lazyCollectExprSyms(tree, n.a, out, out_len, overflow, depth + 1);
   for tail in list(tree, List { n.b, n.c }) {
    lazyCollectExprSyms(tree, tail, out, out_len, overflow, depth + 1);
   }
  },
  55 => { // tag_if_expr
   lazyCollectExprSyms(tree, n.a, out, out_len, overflow, depth + 1);
   lazyCollectExprSyms(tree, n.b, out, out_len, overflow, depth + 1);
   lazyCollectExprSyms(tree, n.c, out, out_len, overflow, depth + 1);
  },
  35, 36, 38 => { // tag_product, tag_array, tag_record
   for child in children(tree, id) {
    lazyCollectExprSyms(tree, child, out, out_len, overflow, depth + 1);
   }
  },
  21, 22, 23, 24, 25, 26, 40, 41 => {}, // literals, intrinsic, selector, ctor
  _ => { overflow = true; },
 }
}

recursive fn lazyExprBlocksBatch(tree: const Tree&, id: Id, pending_names: const u32[:], pending_reads: const u32[:], depth: i64) -> bool {
 if id == 0 { return false; }
 if depth >= 64 { return true; }
 let n = node(tree, id);
 match n.tag {
  20 => { return lazySymIn(n.a, pending_names) || lazySymIn(n.a, pending_reads); }, // tag_name
  110 => { return lazyExprBlocksBatch(tree, n.a, pending_names, pending_reads, depth + 1); }, // tag_adapted_use
  39 => { // tag_field
   if n.b == 0 { return lazySymIn(n.a, pending_names) || lazySymIn(n.a, pending_reads); }
   return lazyExprBlocksBatch(tree, n.b, pending_names, pending_reads, depth + 1);
  },
  29, 44 => { // tag_apply, tag_index_access
   return lazyExprBlocksBatch(tree, n.a, pending_names, pending_reads, depth + 1) ||
    lazyExprBlocksBatch(tree, n.b, pending_names, pending_reads, depth + 1);
  },
  30, 42, 43, 99 => { // tag_group, tag_type_witness, tag_field_access, tag_comptime_project
   return lazyExprBlocksBatch(tree, n.a, pending_names, pending_reads, depth + 1);
  },
  31, 34 => { // tag_unary, tag_operator_tail
   return lazyExprBlocksBatch(tree, n.b, pending_names, pending_reads, depth + 1);
  },
  32 => { // tag_binary
   return lazyExprBlocksBatch(tree, n.b, pending_names, pending_reads, depth + 1) ||
    lazyExprBlocksBatch(tree, n.c, pending_names, pending_reads, depth + 1);
  },
  33 => { // tag_infix_chain
   if lazyExprBlocksBatch(tree, n.a, pending_names, pending_reads, depth + 1) { return true; }
   for tail in list(tree, List { n.b, n.c }) {
    if lazyExprBlocksBatch(tree, tail, pending_names, pending_reads, depth + 1) { return true; }
   }
   return false;
  },
  55 => { // tag_if_expr
   return lazyExprBlocksBatch(tree, n.a, pending_names, pending_reads, depth + 1) ||
    lazyExprBlocksBatch(tree, n.b, pending_names, pending_reads, depth + 1) ||
    lazyExprBlocksBatch(tree, n.c, pending_names, pending_reads, depth + 1);
  },
  35, 36, 38 => { // tag_product, tag_array, tag_record
   for child in children(tree, id) {
    if lazyExprBlocksBatch(tree, child, pending_names, pending_reads, depth + 1) { return true; }
   }
   return false;
  },
  21, 22, 23, 24, 25, 26, 40, 41 => { return false; },
  _ => { return true; },
 }
}

recursive fn lazyPatternBindsAny(tree: const Tree&, pat_id: Id, syms: const u32[:], depth: i64) -> bool {
 if pat_id == 0 || depth >= 64 { return false; }
 let n = node(tree, pat_id);
 match n.tag {
  66 => { return lazySymIn(n.a, syms); }, // tag_pattern_name
  65 => { return lazySymIn(n.a, syms); }, // tag_pattern_rest
  64, 69, 71 => { // array, product, record
   for child in children(tree, pat_id) {
    if lazyPatternBindsAny(tree, child, syms, depth + 1) { return true; }
   }
   return false;
  },
  70 => { return lazyPatternBindsAny(tree, n.b, syms, depth + 1); }, // constructor
  72 => { // pattern_field
   if n.b == 0 { return lazySymIn(n.a, syms); }
   return lazyPatternBindsAny(tree, n.b, syms, depth + 1);
  },
  _ => { return false; },
 }
}

fn lazyLetBlocksBatch(tree: const Tree&, let_id: Id, pending_names: const u32[:], pending_reads: const u32[:], reads_overflow: bool) -> bool {
 if reads_overflow { return true; }
 let b = binding(tree, let_id);
 if b.fallback != 0 { return true; }
 if lazyPatternBindsAny(tree, b.pattern, pending_names, 0) || lazyPatternBindsAny(tree, b.pattern, pending_reads, 0) { return true; }
 return lazyExprBlocksBatch(tree, b.value, pending_names, pending_reads, 0);
}
