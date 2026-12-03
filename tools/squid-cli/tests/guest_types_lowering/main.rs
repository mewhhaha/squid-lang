//! Native guest integration tests for types, ownership, and lowering.

mod array;
mod batch3_ring_pool;
mod derive;
mod direct_backend;
mod eager_callbacks;
mod entry;
mod fbip_reuse;
mod helpers;
mod initialization;
mod member_dictionary_alias;
mod own_parameter;
mod partial_array;
mod product_projection;
mod project;
mod result;
mod spark_spawn;
mod stdlib;
mod storage_calls;
mod storage_capacity;
mod unused_aggregate;
mod vnext_owner_and_lowering;
mod widths_and_bitfields;
