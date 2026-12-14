//! Native compiler, storage, and effect integration tests for ABI 8.

mod adjacent_call;
mod array_limit;
mod batch1_spill_inline_stream;
mod batch2_host_views;
mod callback_row;
mod checker_steps;
mod concurrency_purity;
mod effect;
mod exact_builders;
mod export_signatures;
mod function_exit;
mod generalized_local_instance;
mod helpers;
mod invocation_cleanup;
mod module_abstraction;
mod nested_block_rebinding;
mod prelude;
mod reader_ownership;
mod primitive;
mod qualified_evidence;
mod rolling;
mod runtime_pathology;
mod storage_simd;
mod summary;
