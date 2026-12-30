// Lexical resizable scratch owners live outside every inference cycle.
namespace squid_check_check;
namespace check = squid_check_check;
namespace core = squid_check_core;
namespace types = squid_check_types;
namespace ast = squid_parse_ast;
namespace iface = squid_reuse_principal_interface;
namespace opt = squid_support;
import check.check_scheme_import;
import check.parameter_patterns;
import check.scheme_dependencies;
import check.solver_worklist;
import check.source_sort;
import check.types;
import parse.ast;
import parse.symbols;
import phase_profile;
import reuse.completion_names;
import reuse.hole_diagnostics;
import reuse.principal_interface;
import support.error;
import support.option;

import .check;
import .check_owners;
import .checked_views;
import dictionary;
root struct EngineScratch {
 import_callees:u32[>..<]=[],
 import_variables:u32[>..<]=[],
 name_bytes:u8[>..<]=[],
 diagnostic_bytes:u8[>..<]=[],
 expected_bytes:u8[>..<]=[],
 actual_bytes:u8[>..<]=[],
 active_aliases:dictionary<u32,bool> = dictionary<u32,bool>{},
 holes:Engine_holes[>..<]=[],
 computations:Computation[>..<]=[],
 reflections:Reflection[>..<]=[],
 storage_frames:Engine_storage_frames[>..<]=[],
 effect_runners:EffectRunner[>..<]=[],
 provider_blocks:ProviderBlock[>..<]=[],
 body_closed_rows:ClosedRow[>..<]=[],
 covered_requirements:CoveredRequirement[>..<]=[],
 closed_row_keys:dictionary<ClosedRow,bool> = dictionary<ClosedRow,bool>{},
 row_sources:dictionary<u32,ast::Id> = dictionary<u32,ast::Id>{},
 operation_uses:OperationUse[>..<]=[],
 imported_values:dictionary<ExternalTarget,u32> = dictionary<ExternalTarget,u32>{},
 imported_globals:dictionary<squid_parse_symbols::Symbol,ExternalTarget> = dictionary<squid_parse_symbols::Symbol,ExternalTarget>{},
 imported_qualified:dictionary<Qualified,ExternalTarget> = dictionary<Qualified,ExternalTarget>{},
 merges:Merge[>..<]=[],
 obligations:types::Obligation[>..<]=[],
 pending:PendingObligation[>..<]=[],
 pending_literals:PendingLiteral[>..<]=[],
 pending_ranges:PendingRange[>..<]=[],
 qualifications:Qualification[>..<]=[],
 qualification_uses:QualificationUse[>..<]=[],
 forwarded_requirements:dictionary<ForwardedRequirement,bool> = dictionary<ForwardedRequirement,bool>{},
 selected_globals:SelectedGlobal[>..<]=[],
 declared_obligations:types::Obligation[>..<]=[],
 predicate_origins:ast::Span[>..<]=[],
 computed_variables:types::Id[>..<]=[],
 computed_rows:u32[>..<]=[],
 global_states:dictionary<BindingId,Global> = dictionary<BindingId,Global>{},
 active:BindingId[>..<]=[],
 env:Entry[>..<]=[],
 function_exit_lambdas:ast::Id[>..<]=[],
 member_templates:iface::MemberTemplate[>..<]=[],
 implementation_bindings:dictionary<BindingId,u32> = dictionary<BindingId,u32>{},
 implementation_member_sources:dictionary<u32,ast::Id> = dictionary<u32,ast::Id>{},
 implementation_member_states:dictionary<u32,Engine_implementation_member_states_state> = dictionary<u32,Engine_implementation_member_states_state>{},
 active_evidence:Engine_active_evidence[>..<]=[],
 implementation_order:u32[>..<]=[],
 impl_contract_offsets:u32[>..<]=[],
 impl_contract_items:u32[>..<]=[],
 impl_contract_keys:u64[>..<]=[],
 member_sources:dictionary<u32,ast::Id> = dictionary<u32,ast::Id>{},
 member_states:dictionary<u32,Engine_member_states_state> = dictionary<u32,Engine_member_states_state>{},
 contract_states:dictionary<u32,Engine_contract_states_state> = dictionary<u32,Engine_contract_states_state>{},
 computation_annotations:types::Id[>..<]=[],
 projection_catalog:Projection[>..<]=[],
 loop_carries:LoopCarry[>..<]=[],
 loop_exits:LoopExit[>..<]=[],
 statement_arms:StatementArm[>..<]=[],
 cases:ast::Id[>..<]=[],
 associated:Associated[>..<]=[],
 catalog_effect_family_names:dictionary<Qualified,u32> = dictionary<Qualified,u32>{},
 catalog_effect_family_identities:dictionary<Identity,u32> = dictionary<Identity,u32>{},
 catalog_effect_members:dictionary<EffectMember,u32> = dictionary<EffectMember,u32>{},
 catalog_effect_operation_names:dictionary<Qualified,u32> = dictionary<Qualified,u32>{},
 catalog_effect_template_identities:dictionary<Identity,u32> = dictionary<Identity,u32>{},
 catalog_qualified_symbols:dictionary<squid_parse_symbols::Symbol,QualifiedResolution> = dictionary<squid_parse_symbols::Symbol,QualifiedResolution>{},
 catalog_contract_names:dictionary<Qualified,u32> = dictionary<Qualified,u32>{},
 catalog_implementation_names:dictionary<Qualified,u32> = dictionary<Qualified,u32>{},
 catalog_contract_identities:dictionary<Identity,u32> = dictionary<Identity,u32>{},
 catalog_implementation_identities:dictionary<Identity,u32> = dictionary<Identity,u32>{},
 producer_nominal_indices:dictionary<Identity,u32> = dictionary<Identity,u32>{},
 producer_contract_indices:dictionary<Identity,u32> = dictionary<Identity,u32>{},
 producer_implementation_indices:dictionary<Identity,u32> = dictionary<Identity,u32>{},
 catalog_nominal_identities:dictionary<Identity,u32> = dictionary<Identity,u32>{},
 catalog_constructor_identities:dictionary<Identity,u32> = dictionary<Identity,u32>{},
 catalog_nominal_names:dictionary<Qualified,u32> = dictionary<Qualified,u32>{},
 catalog_constructor_names:dictionary<Qualified,u32> = dictionary<Qualified,u32>{},
 catalog_associated_ops:dictionary<AssociatedKey,u32> = dictionary<AssociatedKey,u32>{},
 catalog_associated_members:dictionary<AssociatedMember,u32> = dictionary<AssociatedMember,u32>{},
 catalog_qualified:dictionary<Qualified,BindingId> = dictionary<Qualified,BindingId>{},
 catalog_external_targets:dictionary<ExternalTarget,BindingId> = dictionary<ExternalTarget,BindingId>{},
 catalog_globals:dictionary<squid_parse_symbols::Symbol,BindingId> = dictionary<squid_parse_symbols::Symbol,BindingId>{},
 imports_private_scopes:squid_check_check_scheme_import::WordMap=squid_check_check_scheme_import::WordMap{..},
 imports_mapping:squid_check_check_scheme_import::WordMap=squid_check_check_scheme_import::WordMap{..},
 imports_row_variables:squid_check_check_scheme_import::WordMap=squid_check_check_scheme_import::WordMap{..},
 imports_rows:squid_check_check_scheme_import::WordMap=squid_check_check_scheme_import::WordMap{..},
 imports_labels:squid_check_check_scheme_import::WordMap=squid_check_check_scheme_import::WordMap{..},
 dependency_entries:squid_check_scheme_dependencies::Entry[>..<]=[],
}
var reusable_engine_scratch:EngineScratch=EngineScratch{..};
var engine_scratch_in_use:bool=false;
fn resetEngineDict<K,V>(d:dictionary<K,V>&) {
 if d.slots.len>2048 {d=dictionary<K,V>{};return;}
 if d.count!=0 {d.clear();}
}
fn resetEngineWordMap(m:squid_check_check_scheme_import::WordMap&) {
 if m.slots.len>2048 {m.deinit();}else {m.clear();}
}
fn resetEngineScratch(s:EngineScratch&) {
 s.import_callees.clear();
 s.import_variables.clear();
 s.name_bytes.clear();
 s.diagnostic_bytes.clear();
 s.expected_bytes.clear();
 s.actual_bytes.clear();
 resetEngineDict(s.active_aliases);
 s.holes.clear();
 s.computations.clear();
 s.reflections.clear();
 s.storage_frames.clear();
 s.effect_runners.clear();
 s.provider_blocks.clear();
 s.body_closed_rows.clear();
 s.covered_requirements.clear();
 resetEngineDict(s.closed_row_keys);
 resetEngineDict(s.row_sources);
 s.operation_uses.clear();
 resetEngineDict(s.imported_values);
 resetEngineDict(s.imported_globals);
 resetEngineDict(s.imported_qualified);
 s.merges.clear();
 s.obligations.clear();
 s.pending.clear();
 s.pending_literals.clear();
 s.pending_ranges.clear();
 s.qualifications.clear();
 s.qualification_uses.clear();
 resetEngineDict(s.forwarded_requirements);
 s.selected_globals.clear();
 s.declared_obligations.clear();
 s.predicate_origins.clear();
 s.computed_variables.clear();
 s.computed_rows.clear();
 resetEngineDict(s.global_states);
 s.active.clear();
 s.env.clear();
 s.function_exit_lambdas.clear();
 s.member_templates.clear();
 resetEngineDict(s.implementation_bindings);
 resetEngineDict(s.implementation_member_sources);
 resetEngineDict(s.implementation_member_states);
 s.active_evidence.clear();
 s.implementation_order.clear();
 s.impl_contract_offsets.clear();
 s.impl_contract_items.clear();
 s.impl_contract_keys.clear();
 resetEngineDict(s.member_sources);
 resetEngineDict(s.member_states);
 resetEngineDict(s.contract_states);
 s.computation_annotations.clear();
 s.projection_catalog.clear();
 s.loop_carries.clear();
 s.loop_exits.clear();
 s.statement_arms.clear();
 s.cases.clear();
 s.associated.clear();
 resetEngineDict(s.catalog_effect_family_names);
 resetEngineDict(s.catalog_effect_family_identities);
 resetEngineDict(s.catalog_effect_members);
 resetEngineDict(s.catalog_effect_operation_names);
 resetEngineDict(s.catalog_effect_template_identities);
 resetEngineDict(s.catalog_qualified_symbols);
 resetEngineDict(s.catalog_contract_names);
 resetEngineDict(s.catalog_implementation_names);
 resetEngineDict(s.catalog_contract_identities);
 resetEngineDict(s.catalog_implementation_identities);
 resetEngineDict(s.producer_nominal_indices);
 resetEngineDict(s.producer_contract_indices);
 resetEngineDict(s.producer_implementation_indices);
 resetEngineDict(s.catalog_nominal_identities);
 resetEngineDict(s.catalog_constructor_identities);
 resetEngineDict(s.catalog_nominal_names);
 resetEngineDict(s.catalog_constructor_names);
 resetEngineDict(s.catalog_associated_ops);
 resetEngineDict(s.catalog_associated_members);
 resetEngineDict(s.catalog_qualified);
 resetEngineDict(s.catalog_external_targets);
 resetEngineDict(s.catalog_globals);
 resetEngineWordMap(s.imports_private_scopes);
 resetEngineWordMap(s.imports_mapping);
 resetEngineWordMap(s.imports_row_variables);
 resetEngineWordMap(s.imports_rows);
 resetEngineWordMap(s.imports_labels);
 s.dependency_entries.clear();
}
fn checkEngine(tree:const ast::Tree&,pool:squid_parse_symbols::Pool&,imports:const ImportedBinding[:],headers:const SourceHeader[:],catalogs:const ImportedCatalog[:],source_catalogs:const SourceCatalog[:],unit:u32,allow_imports:bool,options:ModuleOptions,source_validation:bool,exhaustion:BudgetExhaustion&)->Checked,Error {
 if !engine_scratch_in_use {
  engine_scratch_in_use=true;
  let checked,error=checkEngineWithScratch(reusable_engine_scratch,true,tree,pool,imports,headers,catalogs,source_catalogs,unit,allow_imports,options,source_validation,exhaustion);
  resetEngineScratch(reusable_engine_scratch);
  engine_scratch_in_use=false;
  return checked,error;
 }
 var local_scratch=EngineScratch{..};
 return checkEngineWithScratch(local_scratch,false,tree,pool,imports,headers,catalogs,source_catalogs,unit,allow_imports,options,source_validation,exhaustion);
}
fn checkEngineWithScratch(s:EngineScratch&,reusing:bool,tree:const ast::Tree&,pool:squid_parse_symbols::Pool&,imports:const ImportedBinding[:],headers:const SourceHeader[:],catalogs:const ImportedCatalog[:],source_catalogs:const SourceCatalog[:],unit:u32,allow_imports:bool,options:ModuleOptions,source_validation:bool,exhaustion:BudgetExhaustion&)->Checked,Error {
resetWithState();
var owner_import_arena=ImportArena{methods:[],records:[]};
var owner_order_entries:OrderEntry[>..<]=[];
var owner_header_diagnostics:Diagnostic[>..]=[];
var owner_effect_families:EffectFamily[>..]=[];
var owner_effect_templates:EffectTemplate[>..]=[];
var owner_bindings:Binding[>..]=[];
var owner_callee_memo:dictionary<const u8[:],CalleeOutcome> = dictionary<const u8[:],CalleeOutcome>{};
var owner_staged_global_diagnostics:dictionary<BindingId,Diagnostic[:]> = dictionary<BindingId,Diagnostic[:]>{};
var owner_diagnostics:Diagnostic[>..<]=[];
var owner_nominals:Nominal[>..]=[];
var owner_contracts:Contract[>..]=[];
var owner_contract_predicates:types::Obligation[>..]=[];
var owner_contract_members:ContractMember[>..]=[];
var owner_implementations:Implementation[>..]=[];
var owner_implementation_predicates:types::Obligation[>..]=[];
var owner_implementation_members:ImplementationMember[>..]=[];
var owner_provisional_equations:Engine_provisional_equations[>..<]=[];
var owner_constructors:Constructor[>..]=[];
var owner_imported_constructor_heights:u8[>..]=[];
var owner_loop_stack:LoopFrame[>..<]=[];
var owner_source_orders:u32[>..]=[];
let initialized_types,error=types::initWithOptions(types::Options{closed_graphs:true, composite_cache:false, ..});if error!=Error.none {return default<Checked>(),error;}var types=initialized_types;
let patterns,error=squid_check_parameter_patterns::initPooled();if error!=Error.none {types.deinit();return default<Checked>(),error;}
let queue,error=squid_check_solver_worklist::initPooled();if error!=Error.none {types.deinit();var patterns=patterns;patterns.deinit();return default<Checked>(),error;}
let watches,error=squid_check_solver_worklist::initPooled();if error!=Error.none {types.deinit();var patterns=patterns;patterns.deinit();var queue=queue;queue.deinit();return default<Checked>(),error;}
let checked_owner_init,error=newCheckedOwner();if error!=Error.none {types.deinit();var patterns=patterns;patterns.deinit();var queue=queue;queue.deinit();var watches=watches;watches.deinit();return default<Checked>(),error;}
var checked_owner=checked_owner_init;
let slice_provider_block_ids=allocChecked_provider_block_ids(checked_owner,tree.nodes.len);
let slice_effect_runner_ids=allocChecked_effect_runner_ids(checked_owner,tree.nodes.len);
let slice_operation_refs=allocChecked_operation_refs(checked_owner,tree.nodes.len);
let slice_lambda_closed_rows=allocChecked_lambda_closed_rows(checked_owner,tree.nodes.len);
let slice_dispatch_signatures=allocChecked_dispatch_signatures(checked_owner,tree.nodes.len);
let slice_expr_types=allocChecked_expr_types(checked_owner,tree.nodes.len);
let slice_expr_coercions=allocChecked_expr_coercions(checked_owner,tree.nodes.len);
let slice_resolved=allocChecked_resolved(checked_owner,tree.nodes.len);
let slice_constructor_resolved=allocChecked_constructor_resolved(checked_owner,tree.nodes.len);
let slice_projections=allocChecked_projections(checked_owner,tree.nodes.len);
let slice_projection_resolved=allocChecked_projection_resolved(checked_owner,tree.nodes.len);
let slice_access_paths=allocChecked_access_paths(checked_owner,tree.nodes.len);
let slice_access_nodes=allocChecked_access_nodes(checked_owner,tree.nodes.len);
let slice_access_types=allocChecked_access_types(checked_owner,tree.nodes.len);
let slice_rebindings=allocChecked_rebindings(checked_owner,tree.nodes.len);
let slice_loop_ranges=allocChecked_loop_ranges(checked_owner,tree.nodes.len);
let slice_iterator_bodies=allocChecked_iterator_bodies(checked_owner,tree.nodes.len);
var tag_origins:TagOrigin[>..]=[]; let ast_walk_1_count=tree.nodes.items.len;for id in 0..ast_walk_1_count {let node=tree.nodes.items[id];if node.tag==ast::tag_attribute {tag_origins.push(TagOrigin{tree.span(node.a),id as u32, ..});}}
let __field_order_72_import_callees: u32[>..<]& .= s.import_callees; let __field_order_73_import_variables: u32[>..<]& .= s.import_variables; let __field_order_74_order_entries: check::OrderEntry[>..<]& .= owner_order_entries; let __field_order_75_name_bytes: u8[>..<]& .= s.name_bytes; let __field_order_76_diagnostic_bytes: u8[>..<]& .= s.diagnostic_bytes; let __field_order_77_expected_bytes: u8[>..<]& .= s.expected_bytes; let __field_order_78_actual_bytes: u8[>..<]& .= s.actual_bytes; let __field_order_79_header_diagnostics: check::Diagnostic[>..]& .= owner_header_diagnostics; let __field_order_83_active_aliases: dictionary<u32,bool>& .= s.active_aliases; let __field_order_84_holes: check::Engine_holes[>..<]& .= s.holes; let __field_order_86_computations: check::Computation[>..<]& .= s.computations; let __field_order_90_reflections: check::Reflection[>..<]& .= s.reflections; let __field_order_95_storage_frames: check::Engine_storage_frames[>..<]& .= s.storage_frames; let __field_order_96_effect_runners: check::EffectRunner[>..<]& .= s.effect_runners; let __field_order_97_provider_blocks: check::ProviderBlock[>..<]& .= s.provider_blocks; let __field_order_98_body_closed_rows: check::ClosedRow[>..<]& .= s.body_closed_rows; let __field_order_99_covered_requirements: check::CoveredRequirement[>..<]& .= s.covered_requirements; let __field_order_105_closed_row_keys: dictionary<check::ClosedRow,bool>& .= s.closed_row_keys; let __field_order_106_row_sources: dictionary<u32,ast::Id>& .= s.row_sources; let __field_order_107_effect_families: check::EffectFamily[>..]& .= owner_effect_families; let __field_order_108_effect_templates: check::EffectTemplate[>..]& .= owner_effect_templates; let __field_order_109_operation_uses: check::OperationUse[>..<]& .= s.operation_uses; let __field_order_110_bindings: check::Binding[>..]& .= owner_bindings; let __field_order_111_imported_values: dictionary<check::ExternalTarget,u32>& .= s.imported_values; let __field_order_112_imported_globals: dictionary<squid_parse_symbols::Symbol,check::ExternalTarget>& .= s.imported_globals; let __field_order_113_imported_qualified: dictionary<check::Qualified,check::ExternalTarget>& .= s.imported_qualified; let __field_order_114_merges: check::Merge[>..<]& .= s.merges; let __field_order_115_obligations: types::Obligation[>..<]& .= s.obligations; let __field_order_116_pending: check::PendingObligation[>..<]& .= s.pending; let __field_order_117_callee_memo: dictionary<const u8[:],check::CalleeOutcome>& .= owner_callee_memo; let __field_order_118_qualifications: check::Qualification[>..<]& .= s.qualifications; let __field_order_119_qualification_uses: check::QualificationUse[>..<]& .= s.qualification_uses; let __field_order_120_forwarded_requirements: dictionary<check::ForwardedRequirement,bool>& .= s.forwarded_requirements; let __field_order_121_staged_global_diagnostics: dictionary<check::BindingId,check::Diagnostic[:]>& .= owner_staged_global_diagnostics; let __field_order_122_selected_globals: check::SelectedGlobal[>..<]& .= s.selected_globals; let __field_order_123_declared_obligations: types::Obligation[>..<]& .= s.declared_obligations; let __field_order_124_predicate_origins: ast::Span[>..<]& .= s.predicate_origins; let __field_order_125_computed_variables: types::Id[>..<]& .= s.computed_variables; let __field_order_126_computed_rows: u32[>..<]& .= s.computed_rows; let __field_order_127_diagnostics: check::Diagnostic[>..<]& .= owner_diagnostics; let __field_order_128_global_states: dictionary<check::BindingId,check::Global>& .= s.global_states; let __field_order_129_active: check::BindingId[>..<]& .= s.active; let __field_order_130_env: check::Entry[>..<]& .= s.env; let __field_order_131_function_exit_lambdas: ast::Id[>..<]& .= s.function_exit_lambdas; let __field_order_132_nominals: check::Nominal[>..]& .= owner_nominals; let __field_order_133_contracts: check::Contract[>..]& .= owner_contracts; let __field_order_134_contract_predicates: types::Obligation[>..]& .= owner_contract_predicates; let __field_order_135_contract_members: check::ContractMember[>..]& .= owner_contract_members; let __field_order_136_implementations: check::Implementation[>..]& .= owner_implementations; let __field_order_137_implementation_predicates: types::Obligation[>..]& .= owner_implementation_predicates; let __field_order_138_implementation_members: check::ImplementationMember[>..]& .= owner_implementation_members; let __field_order_139_member_templates: iface::MemberTemplate[>..<]& .= s.member_templates; let __field_order_144_implementation_bindings: dictionary<check::BindingId,u32>& .= s.implementation_bindings; let __field_order_145_implementation_member_sources: dictionary<u32,ast::Id>& .= s.implementation_member_sources; let __field_order_146_implementation_member_states: dictionary<u32,check::Engine_implementation_member_states_state>& .= s.implementation_member_states; let __field_order_147_active_evidence: check::Engine_active_evidence[>..<]& .= s.active_evidence; let __field_order_148_implementation_order: u32[>..<]& .= s.implementation_order; let __field_order_148b_impl_contract_offsets: u32[>..<]& .= s.impl_contract_offsets; let __field_order_148c_impl_contract_items: u32[>..<]& .= s.impl_contract_items; let __field_order_148d_impl_contract_keys: u64[>..<]& .= s.impl_contract_keys; let __field_order_149_provisional_equations: check::Engine_provisional_equations[>..<]& .= owner_provisional_equations; let __field_order_150_member_sources: dictionary<u32,ast::Id>& .= s.member_sources; let __field_order_151_member_states: dictionary<u32,check::Engine_member_states_state>& .= s.member_states; let __field_order_152_contract_states: dictionary<u32,check::Engine_contract_states_state>& .= s.contract_states; let __field_order_153_constructors: check::Constructor[>..]& .= owner_constructors; let __field_order_154_computation_annotations: types::Id[>..<]& .= s.computation_annotations; let __field_order_155_projection_catalog: check::Projection[>..<]& .= s.projection_catalog; let __field_order_161_loop_carries: check::LoopCarry[>..<]& .= s.loop_carries; let __field_order_162_loop_exits: check::LoopExit[>..<]& .= s.loop_exits; let __field_order_163_statement_arms: check::StatementArm[>..<]& .= s.statement_arms; let __field_order_164_loop_stack: check::LoopFrame[>..<]& .= owner_loop_stack; let __field_order_165_cases: ast::Id[>..<]& .= s.cases; let __field_order_166_associated: check::Associated[>..<]& .= s.associated; let __field_order_166c_source_orders: u32[>..]& .= owner_source_orders; let __field_order_167_catalogs: check::CatalogIndex = CatalogIndex{effect_family_names:s.catalog_effect_family_names,effect_family_identities:s.catalog_effect_family_identities,effect_members:s.catalog_effect_members,effect_operation_names:s.catalog_effect_operation_names,effect_template_identities:s.catalog_effect_template_identities,qualified_symbols:s.catalog_qualified_symbols,contract_names:s.catalog_contract_names,implementation_names:s.catalog_implementation_names,contract_identities:s.catalog_contract_identities,implementation_identities:s.catalog_implementation_identities,nominal_identities:s.catalog_nominal_identities,producer_nominal_indices:s.producer_nominal_indices,producer_contract_indices:s.producer_contract_indices,producer_implementation_indices:s.producer_implementation_indices,constructor_identities:s.catalog_constructor_identities,nominal_names:s.catalog_nominal_names,constructor_names:s.catalog_constructor_names,associated_ops:s.catalog_associated_ops,associated_members:s.catalog_associated_members,qualified:s.catalog_qualified,external_targets:s.catalog_external_targets,globals:s.catalog_globals, ..}; let __field_order_168_import_tables: squid_check_check_scheme_import::Tables = squid_check_check_scheme_import::Tables{private_scopes:s.imports_private_scopes,mapping:s.imports_mapping,row_variables:s.imports_row_variables,rows:s.imports_rows,labels:s.imports_labels, ..}; let __field_order_171_tree: const ast::Tree& .= tree; let __field_order_172_pool: squid_parse_symbols::Pool& .= pool; let __field_order_173_types: types::Store = types; let __field_order_174_parameter_patterns: squid_check_parameter_patterns::Store = patterns; let __field_order_176_pending_queue: squid_check_solver_worklist::Queue = queue; var dependency_cache=squid_check_scheme_dependencies::init(s.dependency_entries,watches); let __field_order_177_scheme_dependencies: squid_check_scheme_dependencies::Cache& .= dependency_cache; let __field_order_183_editor_marker: opt::Option<check::EditorMarker> = options.editor; let __field_order_184_budget_exhaustion: check::BudgetExhaustion? .= exhaustion; let __field_order_186_inference_limit: i64 = inferenceBudget(options); let __field_order_188_self_name: squid_parse_symbols::Symbol = 0; let __field_order_189_unit: u32 = unit; let __field_order_190_builtin_catalog: bool = options.builtin_catalog; let __field_order_190b_is_std: bool = options.is_std; let __field_order_191_purity_origins: check::ModuleOrigins = options.purity_origins; let __field_order_192_source_validation: bool = source_validation; let __field_order_193_prelude_unit: u32 = options.prelude_unit; let __field_order_194_producer_capabilities: opt::Option<check::ProducerCapabilities> = options.producer_capabilities; let __field_order_195_producer_storage: opt::Option<check::ProducerStorage> = options.producer_storage; let __field_order_197_provider_block_ids: u32[:] = slice_provider_block_ids; let __field_order_198_effect_runner_ids: u32[:] = slice_effect_runner_ids; let __field_order_199_operation_refs: u32[:] = slice_operation_refs; let __field_order_200_lambda_closed_rows: types::List[:] = slice_lambda_closed_rows; let __field_order_201_dispatch_signatures: types::Id[:] = slice_dispatch_signatures; let __field_order_202_expr_types: types::Id[:] = slice_expr_types; let __field_order_203_resolved: check::BindingId[:] = slice_resolved; let __field_order_204_constructor_resolved: u32[:] = slice_constructor_resolved; let __field_order_205_projections: u32[:] = slice_projections; let __field_order_206_projection_resolved: u32[:] = slice_projection_resolved; let __field_order_207_access_paths: types::List[:] = slice_access_paths; let __field_order_208_access_nodes: types::List[:] = slice_access_nodes; let __field_order_209_access_types: types::List[:] = slice_access_types; let __field_order_210_rebindings: check::Rebinding[:] = slice_rebindings; let __field_order_211_loop_ranges: types::List[:] = slice_loop_ranges; let __field_order_212_iterator_bodies: ast::Id[:] = slice_iterator_bodies; let __field_order_217_tag_origins: check::TagOrigin[:] = tag_origins; var engine=Engine{ import_callees: __field_order_72_import_callees, import_variables: __field_order_73_import_variables, import_tables: __field_order_168_import_tables, order_entries: __field_order_74_order_entries, name_bytes: __field_order_75_name_bytes, diagnostic_bytes: __field_order_76_diagnostic_bytes, expected_bytes: __field_order_77_expected_bytes, actual_bytes: __field_order_78_actual_bytes, header_diagnostics: __field_order_79_header_diagnostics, catalogs: __field_order_167_catalogs, editor_marker: __field_order_183_editor_marker, active_aliases: __field_order_83_active_aliases, holes: __field_order_84_holes, inference_limit: __field_order_186_inference_limit, budget_exhaustion: __field_order_184_budget_exhaustion, computations: __field_order_86_computations, reflections: __field_order_90_reflections, tag_origins: __field_order_217_tag_origins, storage_frames: __field_order_95_storage_frames, effect_runners: __field_order_96_effect_runners, effect_runner_ids: __field_order_198_effect_runner_ids, provider_blocks: __field_order_97_provider_blocks, provider_block_ids: __field_order_197_provider_block_ids, body_closed_rows: __field_order_98_body_closed_rows, covered_requirements: __field_order_99_covered_requirements, closed_row_keys: __field_order_105_closed_row_keys, row_sources: __field_order_106_row_sources, purity_origins: __field_order_191_purity_origins, lambda_closed_rows: __field_order_200_lambda_closed_rows, dispatch_signatures: __field_order_201_dispatch_signatures, effect_families: __field_order_107_effect_families, effect_templates: __field_order_108_effect_templates, operation_uses: __field_order_109_operation_uses, operation_refs: __field_order_199_operation_refs, tree: __field_order_171_tree, pool: __field_order_172_pool, types: __field_order_173_types, parameter_patterns: __field_order_174_parameter_patterns, expr_types: __field_order_202_expr_types, expr_coercions: slice_expr_coercions, resolved: __field_order_203_resolved, bindings: __field_order_110_bindings, imported_values: __field_order_111_imported_values, import_arena: owner_import_arena, imported_globals: __field_order_112_imported_globals, imported_qualified: __field_order_113_imported_qualified, merges: __field_order_114_merges, obligations: __field_order_115_obligations, pending: __field_order_116_pending, pending_literals: s.pending_literals, pending_ranges:s.pending_ranges, pending_queue: __field_order_176_pending_queue, scheme_dependencies: __field_order_177_scheme_dependencies, callee_memo: __field_order_117_callee_memo, qualifications: __field_order_118_qualifications, qualification_uses: __field_order_119_qualification_uses, forwarded_requirements: __field_order_120_forwarded_requirements, staged_global_diagnostics: __field_order_121_staged_global_diagnostics, selected_globals: __field_order_122_selected_globals, declared_obligations: __field_order_123_declared_obligations, predicate_origins: __field_order_124_predicate_origins, computed_variables: __field_order_125_computed_variables, computed_rows: __field_order_126_computed_rows, diagnostics: __field_order_127_diagnostics, global_states: __field_order_128_global_states, active: __field_order_129_active, env: __field_order_130_env, function_exit_lambdas: __field_order_131_function_exit_lambdas, self_name: __field_order_188_self_name, unit: __field_order_189_unit, builtin_catalog: __field_order_190_builtin_catalog, is_std: __field_order_190b_is_std, source_validation: __field_order_192_source_validation, producer_capabilities: __field_order_194_producer_capabilities, producer_storage: __field_order_195_producer_storage, prelude_unit: __field_order_193_prelude_unit, nominals: __field_order_132_nominals, contracts: __field_order_133_contracts, contract_predicates: __field_order_134_contract_predicates, contract_members: __field_order_135_contract_members, implementations: __field_order_136_implementations, implementation_predicates: __field_order_137_implementation_predicates, implementation_members: __field_order_138_implementation_members, member_templates: __field_order_139_member_templates, implementation_bindings: __field_order_144_implementation_bindings, implementation_member_sources: __field_order_145_implementation_member_sources, implementation_member_states: __field_order_146_implementation_member_states, active_evidence: __field_order_147_active_evidence, implementation_order: __field_order_148_implementation_order, impl_contract_offsets: __field_order_148b_impl_contract_offsets, impl_contract_items: __field_order_148c_impl_contract_items, impl_contract_keys: __field_order_148d_impl_contract_keys, provisional_equations: __field_order_149_provisional_equations, member_sources: __field_order_150_member_sources, member_states: __field_order_151_member_states, contract_states: __field_order_152_contract_states, constructors: __field_order_153_constructors, imported_constructor_heights: owner_imported_constructor_heights, computation_annotations: __field_order_154_computation_annotations, constructor_resolved: __field_order_204_constructor_resolved, projections: __field_order_205_projections, access_paths: __field_order_207_access_paths, access_nodes: __field_order_208_access_nodes, access_types: __field_order_209_access_types, projection_resolved: __field_order_206_projection_resolved, projection_catalog: __field_order_155_projection_catalog, rebindings: __field_order_210_rebindings, loop_carries: __field_order_161_loop_carries, iterator_bodies: __field_order_212_iterator_bodies, loop_ranges: __field_order_211_loop_ranges, loop_exits: __field_order_162_loop_exits, statement_arms: __field_order_163_statement_arms, loop_stack: __field_order_164_loop_stack, cases: __field_order_165_cases, associated: __field_order_166_associated, source_orders: __field_order_166c_source_orders, .. };
initializeEngineAccounting(engine,options);let checked,error=checkEngineBody(engine,checked_owner,imports,headers,catalogs,source_catalogs,allow_imports,options,source_validation,exhaustion);deinitEngine(engine,reusing);if checked_owner.lease!=0 {checked_owner.deinit();}if error!=Error.none {return default<Checked>(),error;}if checked.owner.lease!=0 {return canonicalOwnedChecked(checked),Error.none;}return default<Checked>(),Error.none;
}
fn publishChecked(engine:Engine&,owner_slot:CheckedOwner&)->Checked,Error {let pending=engine.publishPendingAssociated();if pending!=Error.none {return default<Checked>(),pending;}let owner=owner_slot;owner_slot=CheckedOwner{..};engine.completed_projection_steps=engine.types.projection_steps;engine.completed_projection_limit=engine.types.projection_limit;engine.completed_projection_exhausted=engine.types.projection_exhausted;var result=Checked{ owner:owner, types:types::checkedView(engine.types), parameter_patterns:squid_check_parameter_patterns::checkedView(engine.parameter_patterns), body_elaborations:engine.body_elaborations, counters:engine.counters, unit:engine.unit, .. };engine.types=types::Store{..};engine.parameter_patterns=squid_check_parameter_patterns::Store{..};if !engine.source_validation {result.imported_schemes=engine.catalogs.external_targets.count;}result.counters.inference_steps=(engine.inference_transitions+result.types.projection_steps) as u64;result.counters.associated_steps=result.types.projection_steps as u64;
result.function_exit_lambdas=ownChecked_function_exit_lambdas(owner,engine.function_exit_lambdas);
result.iterator_bodies=engine.iterator_bodies;
result.computations=ownChecked_computations(owner,engine.computations);
result.reflections=ownChecked_reflections(owner,engine.reflections);
result.tag_origins=ownChecked_tag_origins(owner,engine.tag_origins);
result.effect_runners=ownChecked_effect_runners(owner,engine.effect_runners);
result.effect_runner_ids=engine.effect_runner_ids;
result.provider_blocks=ownChecked_provider_blocks(owner,engine.provider_blocks);
result.provider_block_ids=engine.provider_block_ids;
result.body_closed_rows=ownChecked_body_closed_rows(owner,engine.body_closed_rows);
result.lambda_closed_rows=engine.lambda_closed_rows;
result.dispatch_signatures=engine.dispatch_signatures;
result.covered_requirements=ownChecked_covered_requirements(owner,engine.covered_requirements);
result.effect_families=ownChecked_effect_families(owner,engine.effect_families);
result.effect_templates=ownChecked_effect_templates(owner,engine.effect_templates);
result.operation_uses=ownChecked_operation_uses(owner,engine.operation_uses);
result.operation_refs=engine.operation_refs;
result.expr_types=engine.expr_types;
result.expr_coercions=engine.expr_coercions;
result.resolved=engine.resolved;
result.bindings=ownChecked_bindings(owner,engine.bindings);
result.merges=ownChecked_merges(owner,engine.merges);
result.obligations=ownChecked_obligations(owner,engine.obligations);
let diagnostics,diagnostic_error=cloneDiagnostics(owner,engine.diagnostics);if diagnostic_error!=Error.none {result.deinit();return default<Checked>(),diagnostic_error;}result.diagnostics=diagnostics;
result.associated=ownChecked_associated(owner,engine.associated);
result.nominals=ownChecked_nominals(owner,engine.nominals);
result.contracts=ownChecked_contracts(owner,engine.contracts);
result.contract_predicates=ownChecked_contract_predicates(owner,engine.contract_predicates);
result.contract_members=ownChecked_contract_members(owner,engine.contract_members);
result.implementations=ownChecked_implementations(owner,engine.implementations);
result.implementation_predicates=ownChecked_implementation_predicates(owner,engine.implementation_predicates);
result.implementation_members=ownChecked_implementation_members(owner,engine.implementation_members);
result.member_templates=ownChecked_member_templates(owner,engine.member_templates);
result.constructors=ownChecked_constructors(owner,engine.constructors);
result.constructor_resolved=engine.constructor_resolved;
result.projections=engine.projections;
result.access_paths=engine.access_paths;
result.access_nodes=engine.access_nodes;
result.access_types=engine.access_types;
result.projection_resolved=engine.projection_resolved;
result.projection_catalog=ownChecked_projection_catalog(owner,engine.projection_catalog);
result.rebindings=engine.rebindings;
result.loop_carries=ownChecked_loop_carries(owner,engine.loop_carries);
result.loop_ranges=engine.loop_ranges;
result.loop_exits=ownChecked_loop_exits(owner,engine.loop_exits);
result.statement_arms=ownChecked_statement_arms(owner,engine.statement_arms);
if engine.editor_capture.present {let capture=engine.editor_capture.value;let owned=ownEditorCapture(owner,capture);result.editor=opt::Option<EditorCapture>{true,owned};squid_reuse_completion_names::release(capture.names);}engine.editor_capture=opt::none<EditorCapture>();return result,Error.none;}
fn ownEditorCapture(owner:CheckedOwner,value:EditorCapture)->EditorCapture {
 var result=EditorCapture{names:ownChecked_editor_names(owner,value.names),kind:value.kind,node:value.node,scope:value.scope,visible:value.visible,visible_names:value.visible_names,scope_names:value.scope_names,type_scope:value.type_scope,truncated:value.truncated,owner:value.owner,receiver:value.receiver,namespace_:value.namespace_,..};
 if value.context.present {result.context=opt::Option<squid_reuse_hole_diagnostics::Snapshot>{true,squid_reuse_hole_diagnostics::canonicalOwned(value.context.value)};}return result;
}
fn initializeEngineAccounting(engine:Engine&,options:ModuleOptions) {engine.types.projection_limit=inferenceBudget(options);engine.shared_associated_budget=false;let remaining .= options.associated_remaining;if remaining {engine.shared_associated_budget=remaining<=engine.types.projection_limit;engine.types.projection_limit=min(engine.types.projection_limit,remaining);}}
fn checkEngineBody(engine:Engine&,checked_owner:CheckedOwner&,imports:const ImportedBinding[:],headers:const SourceHeader[:],catalogs:const ImportedCatalog[:],source_catalogs:const SourceCatalog[:],allow_imports:bool,options:ModuleOptions,source_validation:bool,exhaustion:BudgetExhaustion&)->Checked,Error {
 engine.effect_families.push(EffectFamily{identity:Identity{0,0, ..},name:0, ..});engine.effect_templates.push(EffectTemplate{identity:Identity{0,0, ..},family:0,name:0,parameter:0,result:0, ..});engine.nominals.push(Nominal{identity:Identity{0,0, ..},name:0,parameters:types::List{..},variables:types::List{..}, ..});engine.constructors.push(Constructor{identity:Identity{0,0, ..},nominal:0,tag:0,name:0, ..});engine.projection_catalog.push(Projection{nominal:Identity{0,0, ..},field:0,variants:types::List{..}, ..});let self_name,present=engine.pool.lookup("self");if present {engine.self_name=self_name;}
 let ignored,error=engine.addBinding(Binding{name:0,declaration:0,owner:0,kind:iface::Kind.local,ty:0, ..});if error!=Error.none {return default<Checked>(),error;}let ast_walk_3_count=engine.tree.diagnostics.items.len;for ast_walk_3_index in 0..ast_walk_3_count {let diagnostic=engine.tree.diagnostics.items[ast_walk_3_index];engine.diagnostics.push(Diagnostic{code:Code.syntax,span:ast::Span{diagnostic.start,diagnostic.end, ..},node:0, ..});}
 let checked,error=checkEngineSemantic(engine,checked_owner,imports,headers,catalogs,source_catalogs,allow_imports,options,source_validation);var steps=engine.completed_projection_steps;var limit=engine.completed_projection_limit;var exhausted=engine.completed_projection_exhausted;if engine.types.lease!=0 {steps=engine.types.projection_steps;limit=engine.types.projection_limit;exhausted=engine.types.projection_exhausted;}let remaining .= options.associated_remaining;if remaining {remaining-=min(remaining,steps);}if exhausted {engine.exhaustBudget();exhaustion.associated=true;exhaustion.associated_limit=limit;}return checked,error;
}
fn checkEngineSemantic(engine:Engine&,checked_owner:CheckedOwner&,imports:const ImportedBinding[:],headers:const SourceHeader[:],catalogs:const ImportedCatalog[:],source_catalogs:const SourceCatalog[:],allow_imports:bool,options:ModuleOptions,source_validation:bool)->Checked,Error {let error=engine.collectModuleHeaders(imports,headers,catalogs,source_catalogs,allow_imports);if error!=Error.none {return default<Checked>(),error;}if engine.shared_associated_budget && engine.types.projection_exhausted {return publishChecked(engine,checked_owner);}let retained .= options.retained_core;
if retained {
 let start=engine.types.nodes.len;
 let error=engine.seedRetainedGlobals(retained,options.skip_root);
 if error!=Error.none {return default<Checked>(),error;}
 let error=engine.completeNominals(start);
 if error!=Error.none {return default<Checked>(),error;}
}
let error=engine.validateModuleBodies(options.skip_root);
if error!=Error.none {return default<Checked>(),error;}
if engine.shared_associated_budget && engine.types.projection_exhausted {return publishChecked(engine,checked_owner);}
let lit_changed,lit_err=engine.resolvePendingLiterals([],true);
if lit_err!=Error.none {return default<Checked>(),lit_err;}
if lit_changed {
 let serr=engine.solveFields();
 if serr!=Error.none {return default<Checked>(),serr;}
}
if retained && !engine.acceptRetainedGlobals(retained,options.skip_root) {return default<Checked>(),Error.invalid_artifact;}
let value,error=publishChecked(engine,checked_owner);if error!=Error.none {return default<Checked>(),error;}var checked=value;if !source_validation && engine.initializer_rejected {let result,error=rejectedSource(checked.diagnostics);checked.deinit();if error!=Error.none {return default<Checked>(),error;}var rejected=result;rejected.initializer_rejected=true;rejected.unit=engine.unit;return rejected,Error.none;}
engine.frontend_work.modules=1;engine.frontend_work.type_nodes=checked.types.nodes.len as u64;engine.frontend_work.dependency_hits=engine.scheme_dependencies.hits;engine.frontend_work.dependency_recomputations=engine.scheme_dependencies.recomputations;engine.frontend_work.normalization=checked.types.normalization;for binding in checked.bindings {if binding.kind==iface::Kind.external && binding.read {engine.frontend_work.imported_read+=1;}}squid_phase_profile::recordChecking(engine.frontend_work);return checked,Error.none;
}
fn deinitEngine(engine:Engine&,reusing:bool) {
 if !reusing {engine.import_tables.private_scopes.deinit();engine.import_tables.mapping.deinit();engine.import_tables.row_variables.deinit();engine.import_tables.rows.deinit();engine.import_tables.labels.deinit();}
 if !reusing {engine.imported_values.clear();}
 deinitDiagnosticPayloads(engine.diagnostics);for slot in engine.staged_global_diagnostics.slots {if slot.tag!=0 {deinitDiagnosticPayloads(slot.val);if slot.val.len!=0 {component_diagnostics.free_slice(slot.val);}}}for slot in engine.callee_memo.slots {if slot.tag!=0 {freeDiagnosticText(slot.key);if slot.val.types.len!=0 {equation_type_ids.free_slice(slot.val.types);}if slot.val.rows.len!=0 {equation_type_ids.free_slice(slot.val.rows);}}}engine.type_env.deinit();engine.row_env.deinit();if engine.editor_capture.present {squid_reuse_completion_names::release(engine.editor_capture.value.names);if engine.editor_capture.value.context.present {engine.editor_capture.value.context.value.deinit();}}engine.parameter_patterns.deinit();engine.types.deinit();engine.pending_queue.deinit();engine.scheme_dependencies.deinit();deinitDiagnosticPayloads(engine.header_diagnostics);
}

// Rehydrate principals into this inference store. Core IDs are never used as
// mutable checker IDs, including the local targets of shared obligations.
fn retainedTypeSource(core:const core::Module&)->squid_check_frozen_types::Source {
 let effects=core.types.effects;
 return squid_check_frozen_types::Source.frozen{
  value:squid_check_frozen_types::Graph{nodes:core.types.nodes,extra:core.types.extra,
   rows:effects.rows,labels:effects.labels,operations:core.types.operations,row_variable_count:effects.variable_count},..};
}

fn seedRetainedGlobals(self_:Engine&,core:const core::Module&,skip_root:const bool[:])->Error {
 if self_.diagnostics.len!=0 {return Error.invalid_artifact;}
 var edited:bool[>..<]=[];
 edited.resize(self_.bindings.len,false);
 for root,index in self_.tree.roots.items {if !skip_root[index] {edited[self_.resolved[root]]=true;}}
 for binding,index in self_.bindings {
  if binding.kind!=iface::Kind.global {continue;}
  if index>=core.bindings.len {return Error.invalid_artifact;}
  let old=core.bindings[index];
  if old.kind!=binding.kind || old.private!=binding.private || old.body_id==0 || old.body_id>=core.bodies.len ||
     core.bodies[old.body_id].binding!=index ||
     !self_.sameRetainedGlobalName(core,index as u32,binding) {return Error.invalid_artifact;}
 }
 for before,index in core.bindings {
  if before.kind==iface::Kind.global &&
     (index>=self_.bindings.len || self_.bindings[index].kind!=before.kind) {return Error.invalid_artifact;}
 }
 var copier=squid_check_check_scheme_import::init(retainedTypeSource(core),self_.types,self_.import_tables);
 copier.fresh_variables=true;
 copier.fresh_rows=true;
 let error=seedRetainedSchemes(self_,core,edited[..],copier);
 copier.reset();
 return error;
}

fn sameRetainedGlobalName(self_:const Engine&,core:const core::Module&,index:u32,binding:Binding)->bool {
 let name=core.name(core.bodies[core.bindings[index].body_id].declaration_name);
 if name==self_.pool.get(binding.name) {return true;}
 // Template bodies have no source-name entry. Their header was freshly
 // collected, and its contract and member key identify the same binding.
 if name.len!=0 {return false;}
 for template,ordinal in self_.member_templates {
  if template.binding!=index {continue;}
  if ordinal>=core.member_templates.len {return false;}
  let old=core.member_templates[ordinal];
  return old.binding==index && old.contract==template.contract && old.name==template.name;
 }
 return false;
}

recursive fn bindingDependsOnEdited(core:const core::Module&,index:u32,edited:const bool[:],state:u8[:],depth:i64)->bool {
 if index==0 || index>=state.len || depth>=256 {return true;}
 if state[index]==2 {return false;}
 if state[index]==3 || state[index]==1 {return true;}
 let old=core.bindings[index];
 if old.kind==iface::Kind.global && edited[index] {
  state[index]=3;
  return true;
 }
 state[index]=1;
 let range=old.scheme.obligations;
 for goal in core.obligations[range.start..range.start+range.len] {
  if goal.kind!=types::ObligationKind.callee_use {continue;}
  if bindingDependsOnEdited(core,goal.identity.decl,edited,state,depth+1) {
   state[index]=3;
   return true;
  }
 }
 state[index]=2;
 return false;
}

fn seedRetainedSchemes(self_:Engine&,core:const core::Module&,edited:const bool[:],copier:squid_check_check_scheme_import::Copier&)->Error {
 var mapped:u32[>..]=[];
 var visiting:bool[>..]=[];
 var dep_state:u8[>..]=[];
 mapped.resize(core.bindings.len,0);
 visiting.resize(core.bindings.len,false);
 dep_state.resize(core.bindings.len,0);
 for before,index in core.bindings {
  if before.kind!=iface::Kind.global || edited[index] {continue;}
  // Unchanged callers of an edited global do not need to be seeded before
  // elaborating the edited body; acceptRetainedGlobals proves the edited
  // global's principal scheme is unchanged (and any mutual-recursion lookup
  // increments body_elaborations and falls back cleanly).
  if bindingDependsOnEdited(core,index as u32,edited,dep_state[..],0) {continue;}
  let error=self_.seedRetainedScheme(core,index as u32,self_.bindings[index].declaration,edited,mapped[..],visiting[..],copier,0);
  if error!=Error.none {return error;}
 }
 return Error.none;
}

recursive fn seedRetainedScheme(self_:Engine&,core:const core::Module&,index:u32,origin:u32,edited:const bool[:],mapped:u32[:],visiting:bool[:],copier:squid_check_check_scheme_import::Copier&,depth:i64)->Error {
 if index==0 || index>=mapped.len || depth>=256 || visiting[index] {return Error.invalid_artifact;}
 if mapped[index]!=0 {return Error.none;}
 let old=core.bindings[index];
 let global=old.kind==iface::Kind.global;
 if global {
  if edited[index] {return Error.invalid_artifact;}
  if self_.bindings[index].scheme.root!=0 {
   mapped[index]=index;
   return Error.none;
  }
 } else if old.kind!=iface::Kind.external || old.target.unit==0 {
  return Error.invalid_artifact;
 }
 visiting[index]=true;
 let range=old.scheme.obligations;
 for goal in core.obligations[range.start..range.start+range.len] {
  if goal.kind!=types::ObligationKind.callee_use {continue;}
  let error=self_.seedRetainedScheme(core,goal.identity.decl,origin,edited,mapped,visiting,copier,depth+1);
  if error!=Error.none {return error;}
 }
 let ty,error=copier.copy(old.ty,0);
 if error!=Error.none {return error;}
 let root,error=copier.copy(old.scheme.root,0);
 if error!=Error.none {return error;}
 if root==0 {return Error.invalid_artifact;}
 let variables,error=copier.copyTypeList(old.scheme.variables);
 if error!=Error.none {return error;}
 let rows,error=copier.relocatedRows(core.types.list(old.scheme.row_variables));
 if error!=Error.none {return error;}
 let closed,error=copier.relocatedRows(core.types.list(old.scheme.closed_rows));
 if error!=Error.none {return error;}
 let generative,error=copier.copyGenerative(old.scheme.generative);
 if error!=Error.none {return error;}
 let start=self_.obligations.len as u32;
 for goal in core.obligations[range.start..range.start+range.len] {
  let ty,error=copier.copy(goal.ty,0);
  if error!=Error.none {return error;}
  let result,error=copier.copy(goal.result,0);
  if error!=Error.none {return error;}
  let other,error=copier.copy(goal.other,0);
  if error!=Error.none {return error;}
  let signature,error=copier.copy(goal.signature,0);
  if error!=Error.none {return error;}
  var identity=goal.identity;
  if goal.kind==types::ObligationKind.callee_use {identity.decl=mapped[identity.decl];}
  self_.obligations.push(types::Obligation{ty:ty,kind:goal.kind,source:origin,
   name:goal.name,result:result,other:other,signature:signature,operator:goal.operator,identity:identity,
   explicit:goal.explicit,qualification_span:goal.qualification_span,qualification_unit:goal.qualification_unit,..});
 }
 let principal=types::Scheme{root:root,variables:variables,row_variables:rows,closed_rows:closed,
  generative:generative,obligations:types::List{start,range.len,..},..};
 var summary,error=self_.summarizeFrom(principal,self_.obligations[..]);
 if error!=Error.none {return error;}
 summary.has_explicit=old.has_explicit;
 if global {
  self_.bindings[index].scheme=principal;
  self_.bindings[index].ty=ty;
  self_.bindings[index].summary=summary;
  self_.bindings[index].capability_parameters=old.capability_parameters;
  self_.global_states.insert(index,Global{state:State.complete,..});
  mapped[index]=index;
 } else {
  // A private transitive callee may be present only as frozen evidence in
  // the old Core. Keep it reachable through the obligation, without adding
  // it to name lookup or replacing an ordinary import in the edited body.
  let target=ExternalTarget{old.target.unit,old.target.binding,..};
  let binding,error=self_.addBinding(Binding{name:0,declaration:origin,owner:origin,kind:old.kind,
   ty:ty,scheme:principal,summary:summary,capability_parameters:old.capability_parameters,
   external:opt::some(target),..});
  if error!=Error.none {return error;}
  mapped[index]=binding;
 }
 visiting[index]=false;
 return Error.none;
}

fn acceptRetainedGlobals(self_:Engine&,core:const core::Module&,skip_root:const bool[:])->bool {
 if self_.diagnostics.len!=0 || self_.initializer_rejected || self_.reflections.len!=0 ||
    self_.holes.len!=0 {return false;}
 // Lowering erases effect-family nominals to plain function or record
 // types. Those shapes cannot certify a source principal once that
 // principal is observed by the edited body.
 let has_effect_families=self_.effect_families.len>1;
 var exact_visited:u8[>..]=[];
 if has_effect_families {
  exact_visited.resize(core.bindings.len,0);
  for binding,i in self_.bindings {
   if binding.kind!=iface::Kind.global || !binding.read {continue;}
   if !retainedPrincipalExact(self_,core,i as u32,exact_visited[..],0) {return false;}
  }
 }
 var copier=squid_check_check_scheme_import::init(retainedTypeSource(core),self_.types,self_.import_tables);
 var count:i64=0;
 var equal=true;
 for root,index in self_.tree.roots.items {
  if skip_root[index] {continue;}
  count++;
  let binding=self_.resolved[root];
  if (has_effect_families && !retainedPrincipalExact(self_,core,binding,exact_visited[..],0)) ||
     !self_.sameRetainedPrincipal(core,binding,copier) {equal=false;break;}
  copier.reset();
 }
 copier.reset();
 return equal && self_.body_elaborations==count;
}

fn sameRetainedPrincipal(self_:Engine&,core:const core::Module&,index:u32,copier:squid_check_check_scheme_import::Copier&)->bool {
 let before=core.bindings[index];
 let after=self_.bindings[index];
 let old=before.scheme;
 let next=after.scheme;
 if before.capability_parameters!=after.capability_parameters || before.has_explicit!=after.summary.has_explicit ||
    old.variables.len!=next.variables.len || old.row_variables.len!=next.row_variables.len ||
    old.closed_rows.len!=next.closed_rows.len || old.obligations.len!=next.obligations.len ||
    old.generative.len!=next.generative.len {return false;}
 // Compare both roots and evidence under the same renaming of quantifiers.
 let variables=self_.types.list(next.variables);
 for variable,i in core.types.list(old.variables) {
  let fresh=self_.types.head(variables[i],0);
  if core.types.node(variable).tag!=types::Tag.variable ||
     self_.types.node(fresh).tag!=types::Tag.variable {return false;}
  for prior in variables[..i] {if self_.types.head(prior,0)==fresh {return false;}}
  copier.mapping.insert(variable,fresh);
 }
 if !self_.matchRetainedRows(copier,core.types.list(old.row_variables),self_.types.list(next.row_variables)) ||
    !self_.matchRetainedRows(copier,core.types.list(old.closed_rows),self_.types.list(next.closed_rows)) {return false;}
 let certificates=core.types.list(core.bodies[before.body_id].closed_rows);
 var rows:u32[>..]=[];
 for decision in self_.body_closed_rows {if decision.owner==index {rows.push(decision.variable);}}
 if !self_.matchRetainedRows(copier,certificates,rows[..]) ||
    !self_.sameRetainedType(copier,old.root,next.root) {return false;}
 let generative=self_.types.list(next.generative);
 for ty,i in core.types.list(old.generative) {if !self_.sameRetainedType(copier,ty,generative[i]) {return false;}}
 for goal,i in core.obligations[old.obligations.start..old.obligations.start+old.obligations.len] {
  let other=self_.obligations[next.obligations.start+i];
  if goal.kind!=other.kind || goal.name!=other.name || goal.operator!=other.operator ||
     goal.explicit!=other.explicit || goal.qualification_unit!=other.qualification_unit ||
     goal.qualification_span!=other.qualification_span {return false;}
  if goal.kind==types::ObligationKind.callee_use {
   let original=core.bindings[goal.identity.decl];
   let current=self_.bindings[other.identity.decl];
   if original.kind!=current.kind {return false;}
   if current.external.present {
    if original.target.unit!=current.external.value.unit || original.target.binding!=current.external.value.binding {return false;}
   } else if goal.identity!=other.identity {return false;}
  } else if goal.identity!=other.identity {return false;}
  if !self_.sameRetainedType(copier,goal.ty,other.ty) ||
     !self_.sameRetainedType(copier,goal.other,other.other) ||
     !self_.sameRetainedType(copier,goal.result,other.result) ||
     !self_.sameRetainedType(copier,goal.signature,other.signature) {return false;}
 }
 return true;
}

fn matchRetainedRows(self_:Engine&,copier:squid_check_check_scheme_import::Copier&,before:const u32[:],after:const u32[:])->bool {
 if before.len!=after.len {return false;}
 for old,i in before {
  let next=after[i];
  let a=types::rowKeyFormal(old);
  let b=types::rowKeyFormal(next);
  if a.present || b.present {
   if !a.present || !b.present || !self_.sameRetainedType(copier,a.value,b.value) {return false;}
   continue;
  }
  let row,error=self_.types.effects.row([],squid_check_effects::Tail.variable{value:next,..});
  if error!=Error.none {return false;}
  let known .= copier.row_variables.get(old);
  if known {
   if self_.types.effects.node(known).tail!=self_.types.effects.node(row).tail {return false;}
   continue;
  }
  for prior,j in after[..i] {if prior==next && before[j]!=old {return false;}}
  copier.row_variables.insert(old,row);
 }
 return true;
}

fn sameRetainedType(self_:Engine&,copier:squid_check_check_scheme_import::Copier&,old:u32,next:u32)->bool {
 if old==0 || next==0 {return old==next;}
 let copied,error=copier.copy(old,0);
 if error!=Error.none {return false;}
 let a,error=self_.types.resolve(copied,0);
 if error!=Error.none {return false;}
 let b,error=self_.types.resolve(next,0);
 if error!=Error.none {return false;}
 let equal,error=self_.types.equalSymbolic(a,b);
 return error==Error.none && equal;
}

// Lowering only erases effect-family nominals (to a 0-row single function if
// callable, or a record of 0-row functions whose field names match the family).
// Reject only shapes that could collide with an in-scope effect family.
recursive fn retainedPrincipalExact(self_:const Engine&,core:const core::Module&,binding:u32,visited:u8[:],depth:i64)->bool {
 if depth>=64 || binding>=core.bindings.len {return false;}
 if visited[binding]!=0 {return visited[binding]==2;}
 visited[binding]=2;
 let value=core.bindings[binding];
 var arity:u32=0;
 if value.body_id!=0 {arity=core.bodies[value.body_id].parameters.len;}
 if !retainedTypeExact(self_,core,value.scheme.root,arity,0) ||
    !retainedTypeExact(self_,core,value.ty,arity,0) {visited[binding]=1;return false;}
 let range=value.scheme.obligations;
 for goal in core.obligations[range.start..range.start+range.len] {
  if goal.kind==types::ObligationKind.callee_use {
   if !retainedPrincipalExact(self_,core,goal.identity.decl,visited,depth+1) {visited[binding]=1;return false;}
   continue;
  }
  if !retainedTypeExact(self_,core,goal.ty,0,0) || !retainedTypeExact(self_,core,goal.result,0,0) ||
     !retainedTypeExact(self_,core,goal.other,0,0) || !retainedTypeExact(self_,core,goal.signature,0,0) {visited[binding]=1;return false;}
 }
 return true;
}

recursive fn retainedTypeExact(self_:const Engine&,core:const core::Module&,ty:u32,arrows:u32,depth:i64)->bool {
 if depth>=64 {return false;}
 let node=core.types.node(ty);
 match node.tag {
  function=>{
   if arrows==0 && node.c==0 {
    for fi in 1..self_.effect_families.len {
     let fam=self_.effect_families[fi];
     if fam.callable && self_.types.list(fam.operations).len==1 {return false;}
    }
   }
   for label in core.types.rowLabels(node.c) {
    let op=core.types.operation(label);
    for arg in core.types.list(op.arguments) {
     if !retainedTypeExact(self_,core,arg,0,depth+1) {return false;}
    }
   }
   var next_arrows:u32=0;
   if arrows>0 {next_arrows=arrows-1;}
   return retainedTypeExact(self_,core,node.a,0,depth+1) && retainedTypeExact(self_,core,node.b,next_arrows,depth+1);
  },
  record=>{
   for fi in 1..self_.effect_families.len {
    let fam=self_.effect_families[fi];
    let ops=self_.types.list(fam.operations);
    if (fam.callable && ops.len==1) || ops.len!=node.b {continue;}
    var matches_fam=true;
    for oi in 0..ops.len {
     let fname=core.types.extra[node.a+(oi as u32)*2];
     let fty=core.types.extra[node.a+(oi as u32)*2+1];
     let fnode=core.types.node(fty);
     if fname!=self_.effect_templates[ops[oi]].name || fnode.tag!=types::Tag.function || fnode.c!=0 {
      matches_fam=false;break;
     }
    }
    if matches_fam {return false;}
   }
   for oi in 0..node.b {
    let fty=core.types.extra[node.a+oi*2+1];
    if !retainedTypeExact(self_,core,fty,0,depth+1) {return false;}
   }
  },
  nominal,projection,instance_selection=>{
   for arg in core.types.nominalArguments(node) {if !retainedTypeExact(self_,core,arg,0,depth+1) {return false;}}
  },
  product=>{
   for item in core.types.list(types::List{node.a,node.b,..}) {
    if !retainedTypeExact(self_,core,item,0,depth+1) {return false;}
   }
  },
  usage=>{return retainedTypeExact(self_,core,node.a,arrows,depth+1) && retainedTypeExact(self_,core,node.c,0,depth+1);},
  array,list,cursor,resolver=>{return retainedTypeExact(self_,core,node.a,0,depth+1);},
  provider,state_provider,scoped,forall,existential,rigid,instance_version=>{return false;},
  _=>{},
 }
 return arrows==0;
}
