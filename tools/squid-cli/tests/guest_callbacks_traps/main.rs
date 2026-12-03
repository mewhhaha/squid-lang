//! Native ports of the Batch 3C guest suites.
//!
//! The JSPI duplicates ran the same Squid programs through V8 promises.
//! The native tests exercise ABI-8 calls and Foreign callbacks synchronously.
mod binding_fallbacks;
mod canonical_constructors;
mod contextual_patterns;
mod entry_interfaces;
mod first_class_tests;
mod fixity;
mod general_optimization;
mod handler_cleanup;
mod helpers;
mod narrowing_derive;
mod qualified_rows;
mod region_memory64;
mod retained_records;
mod scoped_storage;
mod scratch_storage;
mod store_uniqueness;
mod structural_records;
mod tags;
mod trait_lift_mixed_ops;
mod wave1_codegen;
