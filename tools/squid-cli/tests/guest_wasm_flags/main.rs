//! Native ports of the Batch 3B guest integration suites.
//!
//! The JSPI repeats share their ABI assertions with the native execution tests.
//! KernelPool worker scheduling, deadlines and accounting, and Processes
//! mailbox and ticket scheduling belong to the retired JavaScript wrappers.

mod arena_gc_execution;
mod batch4_literals_abi;
mod canonical_constructor_import_execution;
mod checked_range_execution;
mod execution;
mod helpers;
mod immutable_acyclic_execution;
mod length_index_types;
mod loop_execution;
mod process_replay_execution;
mod record_payload_execution;
mod scoped_loop_refinement_execution;
mod spark_copy_execution;
mod staging_execution;
mod storage_globals_execution;
mod storage_records_execution;
mod trivia_edit_reuse;
mod update_execution;
mod vnext_fork_callables_fbip;
mod wasi_size_lowering;
mod where_execution;
