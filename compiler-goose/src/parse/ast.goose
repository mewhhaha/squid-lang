// Owned syntax tables. Edges are stable numeric IDs; zero is absent.
namespace squid_parse_ast;
namespace err = squid_error;
namespace token = squid_parse_token;
namespace buffers = squid_support_pooled_buffer;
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
// The `b` of a group: `own (value)`, and the operand of `return use`.
let own_group: u32 = 1;
let use_group: u32 = 2;
// The operand of a section, whose calls the section does not mark.
let plain_group: u32 = 3;
// `c` of a `return[do]` in a scoped builder that a `do` block encloses.
let exit_through_builder: u32 = 0xffffffff;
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
let tag_while_let_stmt: Tag = 113;
let tag_rebind_let: Tag = 114;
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
let code_handler_run: Code = 22;
let code_receiver_parameter: Code = 23;
let code_break_value: Code = 24;

struct Node { tag: Tag = 0, a: u32 = 0, b: u32 = 0, c: u32 = 0 }
// Integer literal and integer pattern payloads contain a split u64 magnitude.
fn integerMagnitude(node: Node) -> u64 {
    return (node.a as u64) | ((node.b as u64) << 32);
}

struct NumericFault { node: Id, code: NumericCode, span: Span, actual_token: token::Tag }
struct Diagnostic {
 code: Code, start: u32, end: u32,
 has_declaration_origin: bool = false, declaration_origin: Span = Span {..},
 has_detail_span: bool = false, detail_span: Span = Span {..},
 has_actual_token: bool = false, actual_token: token::Tag = token::eof,
 has_expected_token: bool = false, expected_token: token::Tag = token::eof
}
fn message(value: Diagnostic) -> const u8[:] {
 if value.code == code_GPU_FRONTEND_SYNTAX_ERROR { return "This syntax is not allowed in this position"; }
 if value.code == code_expected_token { return "Expected a syntax token"; }
 if value.code == code_string_pattern { return "Invalid template string. Use `{name}` captures separated by literal text in patterns, non-empty `{expr}` interpolations in expressions, and double literal braces"; }
 if value.code == code_string_pattern_arm { return "A capturing template pattern must be the sole pattern of a single-input case arm, if let, else let, or let ... else"; }
 if value.code == code_string_pattern_fallback { return "A template pattern case needs an ordinary fallback arm"; }
 if value.code == code_spark_generator { return "A spark requires one unguarded generator: @spark #[result | pattern <- source]"; }
 if value.code == code_handler_run { return "Start try with one direct call to the handler binder, such as `use value <- run ()`"; }
 if value.code == code_expected_expression { return "Expected an expression"; }
 if value.code == code_function_return_required { return "A function body requires return or a do block with explicit returns"; }
 if value.code == code_expected_type { return "Expected a type"; }
 if value.code == code_expected_pattern { return "Expected a pattern"; }
 if value.code == code_unexpected_token { return "Unexpected syntax token"; }
 if value.code == code_invalid_literal { return "Invalid literal"; }
 if value.code == code_nesting_limit { return "Syntax nesting exceeds the parser limit"; }
 if value.code == code_table_limit { return "Syntax exceeds the 32-bit table limit"; }
 if value.code == code_receiver_parameter { return "`@[receiver(name)]` must name a parameter whose type is written as an unqualified type name. The function needs an unqualified name, and its parameters need plain names that differ from it; `io` functions and `[a]` stream parameters are not supported"; }
 if value.code == code_break_value { return "`break` leaves a loop and takes no value. Supply the result of a block with `return value`"; }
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
type TreeError = err::Error;
struct NodeBuffer { storage: Node[:]=default<Node[:]>(), items: Node[:]=default<Node[:]>(), len: i64=0, failure: TreeError=err::Error.none }
reusable[] var tree_NodeBuffer_runs: Node[>..]=[];
var inactive_NodeBuffer: NodeBuffer=NodeBuffer {..};
fn ensure(self_: NodeBuffer&, minimum: i64) -> TreeError { return buffers::ensureChecked(self_, minimum, tree_NodeBuffer_runs); }
fn ensureExact(self_: NodeBuffer&, minimum: i64) -> TreeError { return buffers::ensureExactChecked(self_, minimum, tree_NodeBuffer_runs); }
fn push(self_: NodeBuffer&, value: Node) { buffers::pushChecked(self_, value, tree_NodeBuffer_runs); }
fn append(self_: NodeBuffer&, values: const Node[:]) { buffers::appendChecked(self_, values, tree_NodeBuffer_runs); }
fn resize(self_: NodeBuffer&, length: i64) { buffers::resize(self_,length); self_.len=length; }
fn resize(self_: NodeBuffer&, length: i64, value: Node) { buffers::resizeFill(self_, length, value); }
fn clear(self_: NodeBuffer&) { buffers::clear(self_); self_.len=0; self_.failure=err::Error.none; }
fn deinit(self_: NodeBuffer&) { buffers::deinit(self_,tree_NodeBuffer_runs); self_.len=0; self_.failure=err::Error.none; }
struct SpanBuffer { storage: Span[:]=default<Span[:]>(), items: Span[:]=default<Span[:]>(), len: i64=0, failure: TreeError=err::Error.none }
reusable[] var tree_SpanBuffer_runs: Span[>..]=[];
var inactive_SpanBuffer: SpanBuffer=SpanBuffer {..};
fn ensure(self_: SpanBuffer&, minimum: i64) -> TreeError { return buffers::ensureChecked(self_, minimum, tree_SpanBuffer_runs); }
fn ensureExact(self_: SpanBuffer&, minimum: i64) -> TreeError { return buffers::ensureExactChecked(self_, minimum, tree_SpanBuffer_runs); }
fn push(self_: SpanBuffer&, value: Span) { buffers::pushChecked(self_, value, tree_SpanBuffer_runs); }
fn append(self_: SpanBuffer&, values: const Span[:]) { buffers::appendChecked(self_, values, tree_SpanBuffer_runs); }
fn resize(self_: SpanBuffer&, length: i64) { buffers::resize(self_,length); self_.len=length; }
fn resize(self_: SpanBuffer&, length: i64, value: Span) { buffers::resizeFill(self_, length, value); }
fn clear(self_: SpanBuffer&) { buffers::clear(self_); self_.len=0; self_.failure=err::Error.none; }
fn deinit(self_: SpanBuffer&) { buffers::deinit(self_,tree_SpanBuffer_runs); self_.len=0; self_.failure=err::Error.none; }
struct WordBuffer { storage: u32[:]=default<u32[:]>(), items: u32[:]=default<u32[:]>(), len: i64=0, failure: TreeError=err::Error.none }
reusable[] var tree_WordBuffer_runs: u32[>..]=[];
var inactive_WordBuffer: WordBuffer=WordBuffer {..};
fn ensure(self_: WordBuffer&, minimum: i64) -> TreeError { return buffers::ensureChecked(self_, minimum, tree_WordBuffer_runs); }
fn ensureExact(self_: WordBuffer&, minimum: i64) -> TreeError { return buffers::ensureExactChecked(self_, minimum, tree_WordBuffer_runs); }
fn push(self_: WordBuffer&, value: u32) { buffers::pushChecked(self_, value, tree_WordBuffer_runs); }
fn append(self_: WordBuffer&, values: const u32[:]) { buffers::appendChecked(self_, values, tree_WordBuffer_runs); }
fn resize(self_: WordBuffer&, length: i64) { buffers::resize(self_,length); self_.len=length; }
fn resize(self_: WordBuffer&, length: i64, value: u32) { buffers::resizeFill(self_, length, value); }
fn clear(self_: WordBuffer&) { buffers::clear(self_); self_.len=0; self_.failure=err::Error.none; }
fn deinit(self_: WordBuffer&) { buffers::deinit(self_,tree_WordBuffer_runs); self_.len=0; self_.failure=err::Error.none; }
struct NameBuffer { storage: RuntimeName[:]=default<RuntimeName[:]>(), items: RuntimeName[:]=default<RuntimeName[:]>(), len: i64=0, failure: TreeError=err::Error.none }
reusable[] var tree_NameBuffer_runs: RuntimeName[>..]=[];
var inactive_NameBuffer: NameBuffer=NameBuffer {..};
fn ensure(self_: NameBuffer&, minimum: i64) -> TreeError { return buffers::ensureChecked(self_, minimum, tree_NameBuffer_runs); }
fn ensureExact(self_: NameBuffer&, minimum: i64) -> TreeError { return buffers::ensureExactChecked(self_, minimum, tree_NameBuffer_runs); }
fn push(self_: NameBuffer&, value: RuntimeName) { buffers::pushChecked(self_, value, tree_NameBuffer_runs); }
fn append(self_: NameBuffer&, values: const RuntimeName[:]) { buffers::appendChecked(self_, values, tree_NameBuffer_runs); }
fn resize(self_: NameBuffer&, length: i64) { buffers::resize(self_,length); self_.len=length; }
fn resize(self_: NameBuffer&, length: i64, value: RuntimeName) { buffers::resizeFill(self_, length, value); }
fn clear(self_: NameBuffer&) { buffers::clear(self_); self_.len=0; self_.failure=err::Error.none; }
fn deinit(self_: NameBuffer&) { buffers::deinit(self_,tree_NameBuffer_runs); self_.len=0; self_.failure=err::Error.none; }
struct TraitsBuffer { storage: DeclarationTraits[:]=default<DeclarationTraits[:]>(), items: DeclarationTraits[:]=default<DeclarationTraits[:]>(), len: i64=0, failure: TreeError=err::Error.none }
reusable[] var tree_TraitsBuffer_runs: DeclarationTraits[>..]=[];
var inactive_TraitsBuffer: TraitsBuffer=TraitsBuffer {..};
fn ensure(self_: TraitsBuffer&, minimum: i64) -> TreeError { return buffers::ensureChecked(self_, minimum, tree_TraitsBuffer_runs); }
fn ensureExact(self_: TraitsBuffer&, minimum: i64) -> TreeError { return buffers::ensureExactChecked(self_, minimum, tree_TraitsBuffer_runs); }
fn push(self_: TraitsBuffer&, value: DeclarationTraits) { buffers::pushChecked(self_, value, tree_TraitsBuffer_runs); }
fn append(self_: TraitsBuffer&, values: const DeclarationTraits[:]) { buffers::appendChecked(self_, values, tree_TraitsBuffer_runs); }
fn resize(self_: TraitsBuffer&, length: i64) { buffers::resize(self_,length); self_.len=length; }
fn resize(self_: TraitsBuffer&, length: i64, value: DeclarationTraits) { buffers::resizeFill(self_, length, value); }
fn clear(self_: TraitsBuffer&) { buffers::clear(self_); self_.len=0; self_.failure=err::Error.none; }
fn deinit(self_: TraitsBuffer&) { buffers::deinit(self_,tree_TraitsBuffer_runs); self_.len=0; self_.failure=err::Error.none; }
struct TestBuffer { storage: TestMeta[:]=default<TestMeta[:]>(), items: TestMeta[:]=default<TestMeta[:]>(), len: i64=0, failure: TreeError=err::Error.none }
reusable[] var tree_TestBuffer_runs: TestMeta[>..]=[];
var inactive_TestBuffer: TestBuffer=TestBuffer {..};
fn ensure(self_: TestBuffer&, minimum: i64) -> TreeError { return buffers::ensureChecked(self_, minimum, tree_TestBuffer_runs); }
fn ensureExact(self_: TestBuffer&, minimum: i64) -> TreeError { return buffers::ensureExactChecked(self_, minimum, tree_TestBuffer_runs); }
fn clear(self_: TestBuffer&) { buffers::clear(self_); self_.len=0; self_.failure=err::Error.none; }
fn push(self_: TestBuffer&, value: TestMeta) { buffers::pushChecked(self_, value, tree_TestBuffer_runs); }
fn append(self_: TestBuffer&, values: const TestMeta[:]) { buffers::appendChecked(self_, values, tree_TestBuffer_runs); }
fn deinit(self_: TestBuffer&) { buffers::deinit(self_,tree_TestBuffer_runs); self_.len=0; self_.failure=err::Error.none; }
struct DeclarationBuffer { storage: DeclarationNodes[:]=default<DeclarationNodes[:]>(), items: DeclarationNodes[:]=default<DeclarationNodes[:]>(), len: i64=0, failure: TreeError=err::Error.none }
reusable[] var tree_DeclarationBuffer_runs: DeclarationNodes[>..]=[];
var inactive_DeclarationBuffer: DeclarationBuffer=DeclarationBuffer {..};
fn ensure(self_: DeclarationBuffer&, minimum: i64) -> TreeError { return buffers::ensureChecked(self_, minimum, tree_DeclarationBuffer_runs); }
fn ensureExact(self_: DeclarationBuffer&, minimum: i64) -> TreeError { return buffers::ensureExactChecked(self_, minimum, tree_DeclarationBuffer_runs); }
fn push(self_: DeclarationBuffer&, value: DeclarationNodes) { buffers::pushChecked(self_, value, tree_DeclarationBuffer_runs); }
fn append(self_: DeclarationBuffer&, values: const DeclarationNodes[:]) { buffers::appendChecked(self_, values, tree_DeclarationBuffer_runs); }
fn resize(self_: DeclarationBuffer&, length: i64) { buffers::resize(self_,length); self_.len=length; }
fn resize(self_: DeclarationBuffer&, length: i64, value: DeclarationNodes) { buffers::resizeFill(self_, length, value); }
fn clear(self_: DeclarationBuffer&) { buffers::clear(self_); self_.len=0; self_.failure=err::Error.none; }
fn deinit(self_: DeclarationBuffer&) { buffers::deinit(self_,tree_DeclarationBuffer_runs); self_.len=0; self_.failure=err::Error.none; }
struct DiagnosticBuffer { storage: Diagnostic[:]=default<Diagnostic[:]>(), items: Diagnostic[:]=default<Diagnostic[:]>(), len: i64=0, failure: TreeError=err::Error.none }
reusable[] var tree_DiagnosticBuffer_runs: Diagnostic[>..]=[];
var inactive_DiagnosticBuffer: DiagnosticBuffer=DiagnosticBuffer {..};
fn ensure(self_: DiagnosticBuffer&, minimum: i64) -> TreeError { return buffers::ensureChecked(self_, minimum, tree_DiagnosticBuffer_runs); }
fn push(self_: DiagnosticBuffer&, value: Diagnostic) { buffers::pushChecked(self_, value, tree_DiagnosticBuffer_runs); }
fn append(self_: DiagnosticBuffer&, values: const Diagnostic[:]) { buffers::appendChecked(self_, values, tree_DiagnosticBuffer_runs); }
fn resize(self_: DiagnosticBuffer&, length: i64) { buffers::resize(self_,length); self_.len=length; }
fn resize(self_: DiagnosticBuffer&, length: i64, value: Diagnostic) { buffers::resizeFill(self_, length, value); }
fn clear(self_: DiagnosticBuffer&) { buffers::clear(self_); self_.len=0; self_.failure=err::Error.none; }
fn deinit(self_: DiagnosticBuffer&) { buffers::deinit(self_,tree_DiagnosticBuffer_runs); self_.len=0; self_.failure=err::Error.none; }
struct OperatorBuffer { storage: OperatorOrigin[:]=default<OperatorOrigin[:]>(), items: OperatorOrigin[:]=default<OperatorOrigin[:]>(), len: i64=0, failure: TreeError=err::Error.none }
reusable[] var tree_OperatorBuffer_runs: OperatorOrigin[>..]=[];
var inactive_OperatorBuffer: OperatorBuffer=OperatorBuffer {..};
fn ensure(self_: OperatorBuffer&, minimum: i64) -> TreeError { return buffers::ensureChecked(self_, minimum, tree_OperatorBuffer_runs); }
fn ensureExact(self_: OperatorBuffer&, minimum: i64) -> TreeError { return buffers::ensureExactChecked(self_, minimum, tree_OperatorBuffer_runs); }
fn push(self_: OperatorBuffer&, value: OperatorOrigin) { buffers::pushChecked(self_, value, tree_OperatorBuffer_runs); }
fn append(self_: OperatorBuffer&, values: const OperatorOrigin[:]) { buffers::appendChecked(self_, values, tree_OperatorBuffer_runs); }
fn resize(self_: OperatorBuffer&, length: i64) { buffers::resize(self_,length); self_.len=length; }
fn resize(self_: OperatorBuffer&, length: i64, value: OperatorOrigin) { buffers::resizeFill(self_, length, value); }
fn clear(self_: OperatorBuffer&) { buffers::clear(self_); self_.len=0; self_.failure=err::Error.none; }
fn deinit(self_: OperatorBuffer&) { buffers::deinit(self_,tree_OperatorBuffer_runs); self_.len=0; self_.failure=err::Error.none; }
struct ConversionBuffer { storage: TypeConversionOrigin[:]=default<TypeConversionOrigin[:]>(), items: TypeConversionOrigin[:]=default<TypeConversionOrigin[:]>(), len: i64=0, failure: TreeError=err::Error.none }
reusable[] var tree_ConversionBuffer_runs: TypeConversionOrigin[>..]=[];
var inactive_ConversionBuffer: ConversionBuffer=ConversionBuffer {..};
fn ensure(self_: ConversionBuffer&, minimum: i64) -> TreeError { return buffers::ensureChecked(self_, minimum, tree_ConversionBuffer_runs); }
fn ensureExact(self_: ConversionBuffer&, minimum: i64) -> TreeError { return buffers::ensureExactChecked(self_, minimum, tree_ConversionBuffer_runs); }
fn push(self_: ConversionBuffer&, value: TypeConversionOrigin) { buffers::pushChecked(self_, value, tree_ConversionBuffer_runs); }
fn append(self_: ConversionBuffer&, values: const TypeConversionOrigin[:]) { buffers::appendChecked(self_, values, tree_ConversionBuffer_runs); }
fn resize(self_: ConversionBuffer&, length: i64) { buffers::resize(self_,length); self_.len=length; }
fn resize(self_: ConversionBuffer&, length: i64, value: TypeConversionOrigin) { buffers::resizeFill(self_, length, value); }
fn clear(self_: ConversionBuffer&) { buffers::clear(self_); self_.len=0; self_.failure=err::Error.none; }
fn deinit(self_: ConversionBuffer&) { buffers::deinit(self_,tree_ConversionBuffer_runs); self_.len=0; self_.failure=err::Error.none; }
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
    if n < nodes.storage.len && n < spans.storage.len && nodes.failure == err::Error.none && spans.failure == err::Error.none {
        let next = n + 1;
        nodes.storage[n] = node;
        nodes.items = nodes.storage[..next];
        nodes.len = next;
        spans.storage[n] = span;
        spans.items = spans.storage[..next];
        spans.len = next;
        return n as Id, err::Error.none;
    }
    nodes.push(node);
    if nodes.failure != err::Error.none { return 0, nodes.failure; }
    spans.push(span);
    if spans.failure != err::Error.none { return 0, spans.failure; }
    return n as Id, err::Error.none;
}
fn addNodeAndSpan(tree: Tree&, node: Node, span: Span) -> Id, TreeError {
    return pushNodeAndSpan(tree.nodes, tree.spans, node, span);
}
fn initPooledEmpty() -> Tree,TreeError {
    if next_tree_generation==0xffffffffffffffff || tree_states.len>=0xffffffff { return Tree {..},err::Error.out_of_memory; }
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
     ..},err::Error.none;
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
    if err!=err::Error.none { return Tree {..},err; }
    tree.nodes.push(Node {..}); tree.spans.push(Span {..});
    let error=tree.failure(); if error!=err::Error.none { tree.deinit(); return Tree {..},error; }
    return tree,err::Error.none;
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
    if self_.nodes.failure!=err::Error.none { return self_.nodes.failure; }
    if self_.spans.failure!=err::Error.none { return self_.spans.failure; }
    if self_.extra.failure!=err::Error.none { return self_.extra.failure; }
    if self_.roots.failure!=err::Error.none { return self_.roots.failure; }
    if self_.runtime_names.failure!=err::Error.none { return self_.runtime_names.failure; }
    if self_.constant_names.failure!=err::Error.none { return self_.constant_names.failure; }
    if self_.test_meta.failure!=err::Error.none { return self_.test_meta.failure; }
    if self_.declaration_traits.failure!=err::Error.none { return self_.declaration_traits.failure; }
    if self_.declaration_nodes.failure!=err::Error.none { return self_.declaration_nodes.failure; }
    if self_.diagnostics.failure!=err::Error.none { return self_.diagnostics.failure; }
    if self_.operator_origins.failure!=err::Error.none { return self_.operator_origins.failure; }
    if self_.type_conversion_origins.failure!=err::Error.none { return self_.type_conversion_origins.failure; }
    return err::Error.none;
}
// Retained project syntax is immutable. The loader makes a private copy
// before relocating any node and holds each shared tree until its revision ends.
fn retainParsed(self_:const Tree&)->Tree,TreeError {
    assert(self_.valid() && self_.diagnostics.len==0);
    let state .= tree_states[self_.lease-1];
    if state.references==0xffffffff {return Tree{..},err::Error.out_of_memory;}
    state.references++;
    return canonical(self_),err::Error.none;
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
inline fn node(tree: const Tree&, id: Id) -> Node { return tree.nodes.items[id]; }
inline fn span(tree: const Tree&, id: Id) -> Span { return tree.spans.items[id]; }
fn declaration_nodes(tree: const Tree&, root: Id) -> List, bool {
 // The parser appends disjoint node runs in allocation order.
 var lo:i64=0;
 var hi=tree.declaration_nodes.len;
 while lo<hi {
  let mid=lo+(hi-lo)/2;
  let owner=tree.declaration_nodes.items[mid];
  if owner.root<root {lo=mid+1;continue;}
  if owner.root>root {hi=mid;continue;}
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
 let n = node(tree,id); var actual = token::float;
 if n.a == numericcode_integer_range { actual = token::integer; }
 return NumericFault {id, n.a, Span {n.b,n.c, ..}, actual, ..};
}
fn type_conversion_origin(tree: const Tree&, id: Id) -> u32 {
 var point = span(tree,id).start;
 for origin in tree.type_conversion_origins.items { if origin.node == id && origin.point < point { point = origin.point; } }
 return point;
}
inline fn list(tree: const Tree&, range: List) -> const u32[:] { return tree.extra.items[range.start..range.start+range.len]; }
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
// A non-range, non-update for has two alternative suites. The push
// alternative also carries pairs of (lexical exit, callback return) and
// the jumps that must be reissued in the enclosing scope after the call.
let for_cursor_body: u32=3;
let for_label: u32=4;
let for_push_body: u32=5;
let for_push_map: u32=6;
let for_push_after: u32=8;
let for_generic_body: u32=9;
fn for_is_in_place(tree: const Tree&, id: Id) -> bool {
 let n=node(tree,id);
 return n.tag==tag_for_stmt && ((n.c as i64)+2)<tree.extra.items.len && (tree.extra.items[n.c+2]&2)!=0;
}
fn implementation(tree: const Tree&, id: Id) -> ImplementationDecl {
 let n=node(tree,id); let x=tree.extra.items[n.c..n.c+6]; let members=node(tree,n.b);
 return ImplementationDecl {n.a,List {x[0],x[1], ..},x[2],List {members.a,members.b, ..},List {x[3],x[4], ..},x[5], ..};
}
// This step belongs to a generated producer. Source code cannot name
// its state or inspect what the consumer puts in it.
let producer_step: u32 = 16;
// The first local of this function is the generated [a] adapter.
let stream_parameter: u32 = 32;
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
 if code==code_handler_run { return "handler_run"; }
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
 if code==code_receiver_parameter { return "receiver_parameter"; }
 if code==code_break_value { return "break_value"; }
 if code==code_private_marker { return "private_marker"; }
 if code==code_GPU_FRONTEND_SYNTAX_ERROR { return "GPU_FRONTEND_SYNTAX_ERROR"; }
 if code==code_function_return_required { return "function_return_required"; }
 return "unknown";
}

let compiler_hint_none: u8 = 0;
let compiler_hint_inline: u8 = 1;
let compiler_hint_cold: u8 = 2;
let compiler_hint_noinline: u8 = 3;
// Not a hint. `@[receiver(x)]` is spent by the parser, which adds the method.
let compiler_hint_receiver: u8 = 4;

fn isNoInlineHint(h: u8) -> bool {
 return h == compiler_hint_cold || h == compiler_hint_noinline;
}

// The parameter name in `@[receiver(name)]`, or zero for another attribute. A
// malformed argument also gives zero, with `present` set.
fn receiverAttr(tree: const Tree&, pool: const squid_parse_symbols::Pool&, attr_id: Id) -> squid_parse_symbols::Symbol, bool {
 if attr_id == 0 || node(tree, attr_id).tag != tag_attribute { return 0, false; }
 let payload = node(tree, attr_id).a;
 if payload == 0 { return 0, false; }
 let applied = node(tree, payload);
 if applied.tag != tag_apply || applied.a == 0 { return 0, false; }
 let head = node(tree, applied.a);
 if head.tag != tag_name || pool.get(head.a) != "receiver" { return 0, false; }
 var arg = applied.b;
 while arg != 0 && node(tree, arg).tag == tag_group { arg = node(tree, arg).a; }
 if arg == 0 || node(tree, arg).tag != tag_name { return 0, true; }
 return node(tree, arg).a, true;
}

fn compilerHintAttr(tree: const Tree&, pool: const squid_parse_symbols::Pool&, attr_id: Id) -> u8 {
 if attr_id == 0 || node(tree, attr_id).tag != tag_attribute { return compiler_hint_none; }
 let _, receiver = receiverAttr(tree, pool, attr_id);
 if receiver { return compiler_hint_receiver; }
 let payload = node(tree, attr_id).a;
 if payload == 0 || node(tree, payload).tag != tag_name { return compiler_hint_none; }
 let text = pool.get(node(tree, payload).a);
 if text == "inline" { return compiler_hint_inline; }
 if text == "cold" { return compiler_hint_cold; }
 if text == "noinline" { return compiler_hint_noinline; }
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
  if h == compiler_hint_none || h == compiler_hint_receiver { continue; }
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
fn isInvariantAttr(tree: const Tree&, pool: const squid_parse_symbols::Pool&, attr_id: Id) -> bool {
 if attr_id == 0 || node(tree, attr_id).tag != tag_attribute { return false; }
 let payload = node(tree, attr_id).a;
 if payload == 0 { return false; }
 let pn = node(tree, payload);
 if pn.tag == tag_apply && pn.a != 0 {
  let head = node(tree, pn.a);
  if head.tag == tag_name { return pool.get(head.a) == "invariant"; }
 }
 return false;
}

struct InvariantTerm {
 field: u32 = 0, // symbol id, or 0 for pure constant
 is_len: bool = false,
 const_val: u32 = 0,
 node_id: Id = 0,
 valid: bool = false,
}
// Shared with Core. Float bounds occupy the existing constant words as F32 bits.
let inv_finite: u8 = 10;
let inv_abs: u8 = 11;
let inv_range: u8 = 12;
struct ParsedInvariant {
 cmp_op: u8 = 0, // 1==, 2!=, 3<, 4<=, 5>, 6>=, 7=pow2, 8=all_lt, 9=all_le
 rhs_op: u8 = 0, // 0=none, 1=add, 2=sub, 3=mul, 4=shr_add
 lhs: InvariantTerm = InvariantTerm {},
 rhs1: InvariantTerm = InvariantTerm {},
 rhs2: InvariantTerm = InvariantTerm {},
 rhs2_shift: u32 = 0,
}
fn invariantUnwrap(tree: const Tree&, raw: Id) -> Id {
 var cur = raw;
 for _ in 0..16 {
  if cur == 0 { break; }
  let n = node(tree, cur);
  if n.tag == tag_group {
   cur = n.a;
  } else if n.tag == tag_block && children(tree, cur).len == 1 {
   cur = children(tree, cur)[0];
  } else if n.tag == tag_return_stmt || n.tag == tag_function_return_stmt {
   cur = n.a;
  } else {
   break;
  }
 }
 return cur;
}
fn invariantTermsSame(a: InvariantTerm, b: InvariantTerm) -> bool {
 return a.valid && b.valid && a.field == b.field && a.is_len == b.is_len && a.const_val == b.const_val;
}
fn invariantParseSimple(tree: const Tree&, pool: const squid_parse_symbols::Pool&, raw: Id) -> InvariantTerm {
 let id = invariantUnwrap(tree, raw);
 if id == 0 { return InvariantTerm {}; }
 let n = node(tree, id);
 if n.tag == tag_integer {
  let mag = integerMagnitude(n);
  if mag <= 0xffffffff { return InvariantTerm { field: 0, is_len: false, const_val: mag as u32, node_id: id, valid: true }; }
  return InvariantTerm {};
 }
 if n.tag == tag_name {
  let sp = pool.get(n.a);
  if sp.len > 7 && sp[sp.len - 7..] == ".length" {
   let prefix = sp[..sp.len - 7];
   let base_sym, found = pool.lookup(prefix);
   if found { return InvariantTerm { field: base_sym, is_len: true, const_val: 0, node_id: id, valid: true }; }
   // Qualified const array `.length` (e.g. `mod.ITEMS.length`) where `mod.ITEMS` isn't a standalone symbol.
   return InvariantTerm { field: n.a, is_len: true, const_val: 0, node_id: id, valid: true };
  }
  return InvariantTerm { field: n.a, is_len: false, const_val: 0, node_id: id, valid: true };
 }
 if n.tag == tag_field_access && pool.get(n.b) == "length" {
  let base = invariantUnwrap(tree, n.a);
  if base != 0 && node(tree, base).tag == tag_name {
   return InvariantTerm { field: node(tree, base).a, is_len: true, const_val: 0, node_id: id, valid: true };
  }
 }
 return InvariantTerm {};
}
// Matches `(t & (t - 1))` (mode 0) or `(t & (t + 1))` (mode 1) in either operand order.
fn invariantParsePow2(tree: const Tree&, pool: const squid_parse_symbols::Pool&, raw: Id) -> bool, InvariantTerm, u32 {
 let id = invariantUnwrap(tree, raw);
 if id == 0 { return false, InvariantTerm {}, 0; }
 let n = node(tree, id);
 if n.tag != tag_binary || pool.get(n.a) != "&" { return false, InvariantTerm {}, 0; }
 let la = invariantParseSimple(tree, pool, n.b);
 let rb = invariantUnwrap(tree, n.c);
 if la.valid && la.field != 0 && rb != 0 && node(tree, rb).tag == tag_binary {
  let rbn = node(tree, rb);
  let rop = pool.get(rbn.a);
  if rop == "-" || rop == "+" {
   let rt = invariantParseSimple(tree, pool, rbn.b);
   let rc = invariantParseSimple(tree, pool, rbn.c);
   if invariantTermsSame(la, rt) && rc.valid && rc.field == 0 && rc.const_val == 1 {
    return true, la, if rop == "-" { 0 } else { 1 };
   }
   if rop == "+" {
    if invariantTermsSame(la, rc) && rt.valid && rt.field == 0 && rt.const_val == 1 {
     return true, la, 1;
    }
   }
  }
 }
 let ra = invariantParseSimple(tree, pool, n.c);
 let lb = invariantUnwrap(tree, n.b);
 if ra.valid && ra.field != 0 && lb != 0 && node(tree, lb).tag == tag_binary {
  let lbn = node(tree, lb);
  let lop = pool.get(lbn.a);
  if lop == "-" || lop == "+" {
   let lt = invariantParseSimple(tree, pool, lbn.b);
   let lc = invariantParseSimple(tree, pool, lbn.c);
   if invariantTermsSame(ra, lt) && lc.valid && lc.field == 0 && lc.const_val == 1 {
    return true, ra, if lop == "-" { 0 } else { 1 };
   }
   if lop == "+" {
    if invariantTermsSame(ra, lc) && lt.valid && lt.field == 0 && lt.const_val == 1 {
     return true, ra, 1;
    }
   }
  }
 }
 return false, InvariantTerm {}, 0;
}
fn invariantParseRhs(tree: const Tree&, pool: const squid_parse_symbols::Pool&, raw: Id) -> bool, u8, InvariantTerm, InvariantTerm, u32 {
 let simple = invariantParseSimple(tree, pool, raw);
 if simple.valid { return true, 0, simple, InvariantTerm {}, 0; }
 let id = invariantUnwrap(tree, raw);
 if id == 0 { return false, 0, InvariantTerm {}, InvariantTerm {}, 0; }
 let n = node(tree, id);
 if n.tag != tag_binary { return false, 0, InvariantTerm {}, InvariantTerm {}, 0; }
 let op_s = pool.get(n.a);
 if op_s == "+" || op_s == "-" || op_s == "*" {
  let t1 = invariantParseSimple(tree, pool, n.b);
  let t2 = invariantParseSimple(tree, pool, n.c);
  if t1.valid && t2.valid {
   let code: u8 = if op_s == "+" { 1 } else if op_s == "-" { 2 } else { 3 };
   return true, code, t1, t2, 0;
  }
  return false, 0, InvariantTerm {}, InvariantTerm {}, 0;
 }
 if op_s == ">>" {
  let sh = invariantParseSimple(tree, pool, n.c);
  if !sh.valid || sh.field != 0 || sh.const_val > 31 { return false, 0, InvariantTerm {}, InvariantTerm {}, 0; }
  let left_s = invariantParseSimple(tree, pool, n.b);
  if left_s.valid {
   return true, 4, left_s, InvariantTerm { field: 0, is_len: false, const_val: 0, valid: true }, sh.const_val;
  }
  let lid = invariantUnwrap(tree, n.b);
  if lid != 0 && node(tree, lid).tag == tag_binary && pool.get(node(tree, lid).a) == "+" {
   let ln = node(tree, lid);
   let a1 = invariantParseSimple(tree, pool, ln.b);
   let a2 = invariantParseSimple(tree, pool, ln.c);
   if a1.valid && a2.valid && a2.field == 0 {
    return true, 4, a1, a2, sh.const_val;
   }
   if a1.valid && a2.valid && a1.field == 0 {
    return true, 4, a2, a1, sh.const_val;
   }
  }
 }
 return false, 0, InvariantTerm {}, InvariantTerm {}, 0;
}
fn invariantCmpCode(op_s: const u8[:]) -> u8 {
 if op_s == "==" { return 1; }
 if op_s == "!=" { return 2; }
 if op_s == "<" { return 3; }
 if op_s == "<=" { return 4; }
 if op_s == ">" { return 5; }
 if op_s == ">=" { return 6; }
 return 0;
}
fn invariantFlipCmp(code: u8) -> u8 {
 if code == 3 { return 5; }
 if code == 4 { return 6; }
 if code == 5 { return 3; }
 if code == 6 { return 4; }
 return code;
}
// Matches `col.all (\x => x < rhs)`, `col.all (< rhs)`, `all (\x => x < rhs) col`, `all (< rhs) col`.
fn invariantParseAll(tree: const Tree&, pool: const squid_parse_symbols::Pool&, id: Id) -> bool, ParsedInvariant {
 let n = node(tree, id);
 if n.tag != tag_apply { return false, ParsedInvariant {}; }
 var col = InvariantTerm {};
 var lam_id: Id = 0;
 let head_id = invariantUnwrap(tree, n.a);
 if head_id != 0 {
  let hn = node(tree, head_id);
  if hn.tag == tag_field_access && pool.get(hn.b) == "all" {
   col = invariantParseSimple(tree, pool, hn.a);
   lam_id = invariantUnwrap(tree, n.b);
  } else if hn.tag == tag_name {
   let sp = pool.get(hn.a);
   if sp.len > 4 && sp[sp.len - 4..] == ".all" {
    let base_sym, found = pool.lookup(sp[..sp.len - 4]);
    if found {
     col = InvariantTerm { field: base_sym, is_len: false, const_val: 0, node_id: head_id, valid: true };
     lam_id = invariantUnwrap(tree, n.b);
    }
   }
  } else if hn.tag == tag_apply {
   let hfn = invariantUnwrap(tree, hn.a);
   if hfn != 0 && node(tree, hfn).tag == tag_name && pool.get(node(tree, hfn).a) == "all" {
    lam_id = invariantUnwrap(tree, hn.b);
    col = invariantParseSimple(tree, pool, n.b);
   }
  }
 }
 if !col.valid || col.field == 0 || col.is_len || lam_id == 0 { return false, ParsedInvariant {}; }
 let lam = node(tree, lam_id);
 if lam.tag != tag_lambda || lam.a == 0 || node(tree, lam.a).tag != tag_parameter { return false, ParsedInvariant {}; }
 let param_sym = parameter(tree, lam.a).name;
 let body_id = invariantUnwrap(tree, lam.b);
 if body_id == 0 { return false, ParsedInvariant {}; }
 let bn = node(tree, body_id);
 if bn.tag != tag_binary { return false, ParsedInvariant {}; }
 let op_s = pool.get(bn.a);
 let cmp = invariantCmpCode(op_s);
 if cmp < 3 || cmp > 6 { return false, ParsedInvariant {}; }
 let lb = invariantUnwrap(tree, bn.b);
 let rb = invariantUnwrap(tree, bn.c);
 var all_cmp: u8 = 0;
 var rhs_raw: Id = 0;
 if lb != 0 && node(tree, lb).tag == tag_name && node(tree, lb).a == param_sym {
  if cmp == 3 { all_cmp = 8; rhs_raw = bn.c; }
  else if cmp == 4 { all_cmp = 9; rhs_raw = bn.c; }
 } else if rb != 0 && node(tree, rb).tag == tag_name && node(tree, rb).a == param_sym {
  if cmp == 5 { all_cmp = 8; rhs_raw = bn.b; }
  else if cmp == 6 { all_cmp = 9; rhs_raw = bn.b; }
 }
 if all_cmp == 0 || rhs_raw == 0 { return false, ParsedInvariant {}; }
 let rok, rop, r1, r2, rsh = invariantParseRhs(tree, pool, rhs_raw);
 if !rok { return false, ParsedInvariant {}; }
 // Reject if RHS references the bound loop variable itself.
 if (r1.field == param_sym && r1.field != 0) || (r2.field == param_sym && r2.field != 0) { return false, ParsedInvariant {}; }
 return true, ParsedInvariant { cmp_op: all_cmp, rhs_op: rop, lhs: col, rhs1: r1, rhs2: r2, rhs2_shift: rsh };
}
// Both checking and lowering read bounds from syntax. Follow only transparent,
// parameterless aliases in this module, with a finite walk even for cycles.
fn invariantF32Annotation(tree: const Tree&, pool: const squid_parse_symbols::Pool&, annotation: Id) -> bool {
 if annotation == 0 { return true; }
 var id = invariantUnwrap(tree, annotation);
 for _ in 0..(tree.roots.items.len + 1) {
  if id == 0 || node(tree, id).tag != tag_type_name { return false; }
  let name = node(tree, id).a;
  if pool.get(name) == "F32" { return true; }
  id = 0;
  for root in tree.roots.items {
   let decl = node(tree, root);
   if decl.tag != tag_type_alias_decl || decl.a != name { continue; }
   if declaration_traits(tree, root).is_opaque || tree.extra.items[decl.c + 1] != 0 { return false; }
   id = invariantUnwrap(tree, decl.b);
   break;
  }
 }
 return false;
}
fn invariantFloatBound(tree: const Tree&, pool: const squid_parse_symbols::Pool&, raw: Id, fields: const u32[:]) -> InvariantTerm {
 var id = invariantUnwrap(tree, raw);
 var sign: u32 = 0;
 // A literal, or a local const initialized with one. Both the use and
 // the initializer can have a unary minus. Never coerce an F64 literal.
 for depth in 0..2 {
  if id != 0 && node(tree, id).tag == tag_unary && pool.get(node(tree, id).a) == "-" {
   sign ^= 0x80000000;
   id = invariantUnwrap(tree, node(tree, id).b);
  }
  if id == 0 { break; }
  let n = node(tree, id);
  if n.tag == tag_float {
   return InvariantTerm { const_val: sign | n.a, node_id: raw, valid: true, .. };
  }
  if depth != 0 || n.tag != tag_name { break; }
  // As with integer terms, a field shadows a module constant. Record
  // storage is a sequence of (name, type) pairs.
  for i in 0..(fields.len / 2) {
   if fields[2 * i] == n.a { return InvariantTerm {}; }
  }
  id = 0;
  for root in tree.roots.items {
   if node(tree, root).tag != tag_value_decl || node(tree, root).a != n.a { continue; }
   let decl = value_decl(tree, root);
   if decl.runtime || decl.function_declaration { break; }
   if !invariantF32Annotation(tree, pool, decl.annotation) { break; }
   id = invariantUnwrap(tree, decl.body);
   break;
  }
 }
 return InvariantTerm {};
}
fn validFloatBounds(cmp: u8, first: u32, second: u32) -> bool {
 if cmp == inv_finite { return first == 0 && second == 0; }
 if (first & 0x7fffffff) >= 0x7f800000 { return false; }
 if cmp == inv_abs { return second == 0 && squid_native::f32_from_bits(first) >= 0.0; }
 return cmp == inv_range && (second & 0x7fffffff) < 0x7f800000 &&
  squid_native::f32_from_bits(first) <= squid_native::f32_from_bits(second);
}
fn invariantFloatField(tree: const Tree&, pool: const squid_parse_symbols::Pool&, raw: Id, name: const u8[:]) -> InvariantTerm {
 let id = invariantUnwrap(tree, raw);
 if id == 0 || node(tree, id).tag != tag_apply { return InvariantTerm {}; }
 let head = invariantUnwrap(tree, node(tree, id).a);
 if head == 0 || node(tree, head).tag != tag_name || pool.get(node(tree, head).a) != name { return InvariantTerm {}; }
 let term = invariantParseSimple(tree, pool, node(tree, id).b);
 if term.field == 0 || term.is_len { return InvariantTerm {}; }
 return term;
}
recursive fn collectInvariantAtoms(tree: const Tree&, pool: const squid_parse_symbols::Pool&, raw: Id, out: ParsedInvariant[:], out_len: i64&, depth: i64 = 0, fields: const u32[:] = []) -> bool {
 // Even a fully left-associated chain can use two comparisons per range.
 // The output capacity below limits facts independently of grouping.
 if depth >= 2 * out.len { return false; }
 let id = invariantUnwrap(tree, raw);
 if id == 0 { return false; }
 let n = node(tree, id);
 if n.tag == tag_product {
  for child in children(tree, id) {
   if !collectInvariantAtoms(tree, pool, child, out, out_len, depth + 1, fields) { return false; }
  }
  return children(tree, id).len != 0;
 }
 if n.tag == tag_apply {
  if out_len >= out.len { return false; }
  let field = invariantFloatField(tree, pool, id, "is_finite");
  if field.valid {
   out[out_len] = ParsedInvariant { cmp_op: inv_finite, lhs: field, .. };
   out_len += 1;
   return true;
  }
  let ok_all, atom_all = invariantParseAll(tree, pool, id);
  if ok_all {
   out[out_len] = atom_all;
   out_len += 1;
   return true;
  }
  return false;
 }
 if n.tag != tag_binary { return false; }
 let op_s = pool.get(n.a);
 if op_s == "and" {
  return collectInvariantAtoms(tree, pool, n.b, out, out_len, depth + 1, fields) &&
   collectInvariantAtoms(tree, pool, n.c, out, out_len, depth + 1, fields);
 }
 let cmp = invariantCmpCode(op_s);
 // Join adjacent endpoints after flattening conjunctions, regardless of
 // how the parser grouped the surrounding integer and float atoms.
 if cmp == 4 {
  let arg = invariantFloatField(tree, pool, n.b, "abs");
  if arg.valid && out_len < out.len {
   let bound = invariantFloatBound(tree, pool, n.c, fields);
   out[out_len] = ParsedInvariant { cmp_op: inv_abs, lhs: arg, rhs1: bound, .. };
   out_len += 1;
   return true;
  }
  if out_len != 0 && out[out_len - 1].cmp_op == inv_range && !out[out_len - 1].rhs2.valid {
   let field = invariantParseSimple(tree, pool, n.b);
   if field.is_len || field.field != out[out_len - 1].lhs.field { return false; }
   let bound = invariantFloatBound(tree, pool, n.c, fields);
   if !bound.valid { return false; }
   out[out_len - 1].rhs2 = bound;
   return true;
  }
 }
 if cmp == 6 && out_len < out.len {
  let field = invariantParseSimple(tree, pool, n.b);
  if field.field != 0 && !field.is_len {
   let bound = invariantFloatBound(tree, pool, n.c, fields);
   if bound.valid {
    out[out_len] = ParsedInvariant { cmp_op: inv_range, lhs: field, rhs1: bound, .. };
    out_len += 1;
    return true;
   }
  }
 }
 if cmp == 0 || out_len >= out.len { return false; }
 if cmp == 1 {
  let lb_s = invariantParseSimple(tree, pool, n.b);
  let rb_s = invariantParseSimple(tree, pool, n.c);
  if rb_s.valid && rb_s.field == 0 && rb_s.const_val == 0 {
   let ok_p, pt, pmode = invariantParsePow2(tree, pool, n.b);
   if ok_p {
    out[out_len] = ParsedInvariant { cmp_op: 7, rhs_op: 0, lhs: pt, rhs1: InvariantTerm { const_val: pmode, valid: true }, .. };
    out_len += 1;
    return true;
   }
  }
  if lb_s.valid && lb_s.field == 0 && lb_s.const_val == 0 {
   let ok_p, pt, pmode = invariantParsePow2(tree, pool, n.c);
   if ok_p {
    out[out_len] = ParsedInvariant { cmp_op: 7, rhs_op: 0, lhs: pt, rhs1: InvariantTerm { const_val: pmode, valid: true }, .. };
    out_len += 1;
    return true;
   }
  }
 }
 let ls = invariantParseSimple(tree, pool, n.b);
 if ls.valid {
  let rok, rop, r1, r2, rsh = invariantParseRhs(tree, pool, n.c);
  if rok {
   out[out_len] = ParsedInvariant { cmp_op: cmp, rhs_op: rop, lhs: ls, rhs1: r1, rhs2: r2, rhs2_shift: rsh };
   out_len += 1;
   return true;
  }
 }
 let rs = invariantParseSimple(tree, pool, n.c);
 if rs.valid {
  let lok, lop, l1, l2, lsh = invariantParseRhs(tree, pool, n.b);
  if lok {
   out[out_len] = ParsedInvariant { cmp_op: invariantFlipCmp(cmp), rhs_op: lop, lhs: rs, rhs1: l1, rhs2: l2, rhs2_shift: lsh };
   out_len += 1;
   return true;
  }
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

fn lazyHasDot(pool: const squid_parse_symbols::Pool&, sym: u32) -> bool {
 if sym == 0 { return false; }
 let text = pool.get(sym);
 for ch in text {
  if ch == '.' { return true; }
 }
 return false;
}

fn lazyPushRootSym(pool: const squid_parse_symbols::Pool&, sym: u32, out: u32[64]&, out_len: i64&, overflow: bool&) {
 if sym == 0 { return; }
 lazySymPush(sym, out, out_len, overflow);
 let text = pool.get(sym);
 for i in 0..text.len {
  if text[i] == '.' {
   let root, known = pool.lookup(text[..i]);
   if known { lazySymPush(root, out, out_len, overflow); }
   else { overflow = true; }
   return;
  }
 }
}

recursive fn lazyCollectExprSyms(tree: const Tree&, pool: const squid_parse_symbols::Pool&, id: Id, out: u32[64]&, out_len: i64&, overflow: bool&, depth: i64) {
 if id == 0 || overflow { return; }
 if depth >= 64 { overflow = true; return; }
 let n = node(tree, id);
 match n.tag {
  20 => { lazyPushRootSym(pool, n.a, out, out_len, overflow); }, // tag_name
  110 => { lazyCollectExprSyms(tree, pool, n.a, out, out_len, overflow, depth + 1); }, // tag_adapted_use
  39 => { // tag_field
   if n.b == 0 { lazySymPush(n.a, out, out_len, overflow); }
   else { lazyCollectExprSyms(tree, pool, n.b, out, out_len, overflow, depth + 1); }
  },
  29, 44 => { // tag_apply, tag_index_access
   lazyCollectExprSyms(tree, pool, n.a, out, out_len, overflow, depth + 1);
   lazyCollectExprSyms(tree, pool, n.b, out, out_len, overflow, depth + 1);
  },
  30, 42, 43, 99 => { // tag_group, tag_type_witness, tag_field_access, tag_comptime_project
   lazyCollectExprSyms(tree, pool, n.a, out, out_len, overflow, depth + 1);
  },
  31, 34 => { // tag_unary, tag_operator_tail
   lazyCollectExprSyms(tree, pool, n.b, out, out_len, overflow, depth + 1);
  },
  32 => { // tag_binary
   lazySymPush(n.a, out, out_len, overflow);
   lazyCollectExprSyms(tree, pool, n.b, out, out_len, overflow, depth + 1);
   lazyCollectExprSyms(tree, pool, n.c, out, out_len, overflow, depth + 1);
  },
  33 => { // tag_infix_chain
   lazyCollectExprSyms(tree, pool, n.a, out, out_len, overflow, depth + 1);
   for tail in list(tree, List { n.b, n.c }) {
    lazyCollectExprSyms(tree, pool, tail, out, out_len, overflow, depth + 1);
   }
  },
  55 => { // tag_if_expr
   lazyCollectExprSyms(tree, pool, n.a, out, out_len, overflow, depth + 1);
   lazyCollectExprSyms(tree, pool, n.b, out, out_len, overflow, depth + 1);
   lazyCollectExprSyms(tree, pool, n.c, out, out_len, overflow, depth + 1);
  },
  35, 36, 38 => { // tag_product, tag_array, tag_record
   for child in children(tree, id) {
    lazyCollectExprSyms(tree, pool, child, out, out_len, overflow, depth + 1);
   }
  },
  21, 22, 23, 24, 25, 26, 40, 41 => {}, // literals, intrinsic, selector, ctor
  _ => { overflow = true; },
 }
}

recursive fn lazyExprBlocksBatch(tree: const Tree&, pool: const squid_parse_symbols::Pool&, id: Id, pending_names: const u32[:], depth: i64) -> bool {
 if id == 0 { return false; }
 if depth >= 64 { return true; }
 let n = node(tree, id);
 match n.tag {
  20 => { return lazyHasDot(pool, n.a) || lazySymIn(n.a, pending_names); }, // tag_name
  39 => { // tag_field
   if n.b == 0 { return lazySymIn(n.a, pending_names); }
   return lazyExprBlocksBatch(tree, pool, n.b, pending_names, depth + 1);
  },
  30, 42 => { // tag_group, tag_type_witness
   return lazyExprBlocksBatch(tree, pool, n.a, pending_names, depth + 1);
  },
  31 => { // tag_unary (operator safety verified after checking)
   return lazyExprBlocksBatch(tree, pool, n.b, pending_names, depth + 1);
  },
  32 => { // tag_binary (operator safety verified after checking)
   return lazyExprBlocksBatch(tree, pool, n.b, pending_names, depth + 1) ||
    lazyExprBlocksBatch(tree, pool, n.c, pending_names, depth + 1);
  },
  55 => { // tag_if_expr
   return lazyExprBlocksBatch(tree, pool, n.a, pending_names, depth + 1) ||
    lazyExprBlocksBatch(tree, pool, n.b, pending_names, depth + 1) ||
    lazyExprBlocksBatch(tree, pool, n.c, pending_names, depth + 1);
  },
  35 => { // tag_product
   for child in children(tree, id) {
    if lazyExprBlocksBatch(tree, pool, child, pending_names, depth + 1) { return true; }
   }
   return false;
  },
  38 => { // tag_record (anonymous only; nominal constructors may enforce invariants)
   if n.a != 0 { return true; }
   for child in children(tree, id) {
    if lazyExprBlocksBatch(tree, pool, child, pending_names, depth + 1) { return true; }
   }
   return false;
  },
  22, 23, 24, 25, 26, 41 => { return false; }, // literals and zero-arg ctor ref
  _ => { return true; },
 }
}

recursive fn lazyPatternBindsAny(tree: const Tree&, pat_id: Id, syms: const u32[:], depth: i64) -> bool {
 if pat_id == 0 { return false; }
 if depth >= 64 { return true; }
 let n = node(tree, pat_id);
 match n.tag {
  66 => { return lazySymIn(n.a, syms); }, // tag_pattern_name
  65 => { return lazySymIn(n.a, syms); }, // tag_pattern_rest
  63, 64, 69, 71 => { // row, array, product, record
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

recursive fn lazyPatternIsPlain(tree: const Tree&, pat_id: Id, depth: i64) -> bool {
 if pat_id == 0 || depth >= 64 { return false; }
 let n = node(tree, pat_id);
 match n.tag {
  66, 67, 68 => { return true; }, // name, wildcard, unit
  69, 71 => { // product, record
   for child in children(tree, pat_id) {
    if !lazyPatternIsPlain(tree, child, depth + 1) { return false; }
   }
   return true;
  },
  72 => { // pattern_field
   if n.b == 0 { return true; }
   return lazyPatternIsPlain(tree, n.b, depth + 1);
  },
  _ => { return false; },
 }
}

// The names a pattern binds. Each occurrence takes a place, so the names
// that fit are never fewer than the bindings a checker has to track.
recursive fn lazyPatternNames(tree: const Tree&, id: Id, out: u32[64]&, out_len: i64&, overflow: bool&) {
 if id == 0 || overflow { return; }
 let n = node(tree, id);
 match n.tag {
  tag_pattern_name, tag_pattern_rest, tag_pattern_field => {
   if n.tag == tag_pattern_field && n.b != 0 { lazyPatternNames(tree, n.b, out, out_len, overflow); return; }
   if n.a == 0 { return; }
   if out_len >= 64 { overflow = true; return; }
   out[out_len] = n.a;
   out_len += 1;
  },
  tag_pattern_constructor => { lazyPatternNames(tree, n.b, out, out_len, overflow); },
  tag_pattern_product, tag_pattern_record, tag_pattern_row, tag_pattern_array => {
   for child in children(tree, id) { lazyPatternNames(tree, child, out, out_len, overflow); }
  },
  _ => {},
 }
}
// `use pattern <~ value` parses as a deferred hidden name and the `let` that
// takes it apart. Only the parser gives both the same source start. That
// `let` belongs to its batch and runs after every item of it.
fn lazyUnpacks(tree: const Tree&, use_: Id, let_: Id) -> bool {
 let item = node(tree, use_);
 if item.tag != tag_lazy_use_stmt || node(tree, let_).tag != tag_let_stmt { return false; }
 let value = binding(tree, let_).value;
 let name = node(tree, value);
 return name.tag == tag_name && name.a == item.a && span(tree, value).start == span(tree, use_).start;
}
fn lazyLetBlocksBatch(tree: const Tree&, pool: const squid_parse_symbols::Pool&, let_id: Id, pending_names: const u32[:], pending_reads: const u32[:], reads_overflow: bool) -> bool {
 if reads_overflow { return true; }
 let b = binding(tree, let_id);
 if b.fallback != 0 { return true; }
 if !lazyPatternIsPlain(tree, b.pattern, 0) { return true; }
 if lazyPatternBindsAny(tree, b.pattern, pending_names, 0) || lazyPatternBindsAny(tree, b.pattern, pending_reads, 0) { return true; }
 return lazyExprBlocksBatch(tree, pool, b.value, pending_names, 0);
}
