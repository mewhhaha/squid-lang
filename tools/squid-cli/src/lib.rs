#![forbid(unsafe_code)]

//! Native Squid compiler and guest test utilities.

pub mod diag;
pub mod project_client;
#[cfg(feature = "rust-reference")]
pub mod sys_host;
pub mod test_harness;
pub mod wasi;
pub mod wasm_abi;
