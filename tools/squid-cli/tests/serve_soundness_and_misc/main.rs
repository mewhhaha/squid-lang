//! Native counterparts of the Batch 4F guest suites.
//! Synchronous ABI 8 covers the Foreign calls previously repeated with JSPI.
mod aggregate_constant_reuse;
mod audit_soundness_regressions;
mod compile_budget;
mod generic_word_ownership;
mod helpers;
mod index_proofs;
mod numeric_proof_execution;
mod numeric_variants_execution;
mod opaque_wrapper_operations;
mod parallel_profile_execution;
mod safe_local_sinking_execution;
mod scoped_empty_rows_execution;
mod storage_bulk_loops_execution;
mod storage_call_graph_execution;
mod storage_comprehensions_execution;
mod storage_emission_work_execution;
mod storage_generic_readers_execution;
mod storage_reader_witnesses_execution;
mod storage_result_alias_execution;
mod storage_scalar_replacements_execution;
mod symbolic_effect_rows;
mod tier3_opt_execution;
mod wave_b_perf_opts;
mod wave_c_perf_opts;
