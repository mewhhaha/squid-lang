// Checked type store snapshot schema for copied worker packets.
namespace squid_check_type_store_snapshot;
namespace effects = squid_check_effects;
namespace types = squid_check_types;
import check.effects;
import check.types;
import support.error;
import work_counters;

type Error = squid_error::Error;
struct State {
    store_owner_id: u64,
    store_use_closed_rows: bool = true,
    store_closed_rows: types::ClosedRow[4] = [types::ClosedRow {..}; 4],
    store_use_operation_rows: bool = true,
    store_operation_rows: types::OperationRow[64] = [types::OperationRow {..}; 64],
    store_has_usage_types: bool = false,
    store_has_rank_types: bool = false,
    store_next_rigid_scope: u32 = 1,
    store_use_closed_graphs: bool = false,
    store_has_proof_kinds: bool = false,
    store_has_projections: bool = false,
    store_projection_limit: i64 = 1000000,
    store_projection_steps: i64 = 0,
    store_resolution_depth_limit: i64 = 1024,
    store_projection_exhausted: bool = false,
    store_projection_resolution_types: u64 = 0,
    store_projection_resolution_rows: u64 = 0,
    store_projection_resolution_limit: i64 = 0,
    store_closed_generation: u16 = 1,
    store_closed_effect_physical_epoch: u64 = 0,
    store_mutation_epoch: u64 = 0,
    store_occurs_steps: u64 = 0,
    store_normalization: squid_work_counters::Normalization = squid_work_counters::Normalization {..},
    store_resolution_steps: u64 = 0,
    store_use_resolution_cache: bool = true,
    store_use_composite_cache: bool = true,
    store_composite_min_growth: i64 = 4,
    store_use_operation_shapes: bool = true,
    store_operation_shape_generation: u16 = 0,
    store_operation_shape_enabled: bool = false,
    effects_physical_epoch: u64 = 0,
    effects_mutation_epoch: u64 = 0,
    effects_use_resolution_cache: bool = true,
    effects_next_position: u32 = 0,
    store_variable_views_count: i64,
    store_associated_equations_count: i64,
    store_projection_resolutions_count: i64,
    store_operation_chains_count: i64,
}
struct Snapshot { state: State,
    store_nodes: const types::Node[:] = default<const types::Node[:]>(),
    store_extra: const u32[:] = default<const u32[:]>(),
    store_variables: const types::Variable[:] = default<const types::Variable[:]>(),
    store_versions: const types::Version[:] = default<const types::Version[:]>(),
    store_operations: const types::Operation[:] = default<const types::Operation[:]>(),
    store_operation_links: const types::OperationLink[:] = default<const types::OperationLink[:]>(),
    store_closed_row_index: const types::RowCertificate[:] = default<const types::RowCertificate[:]>(),
    store_closed_operation_index: const types::RowCertificate[:] = default<const types::RowCertificate[:]>(),
    store_variable_views: const dictionary_slot<u64, u32>[:] = default<const dictionary_slot<u64, u32>[:]>(),
    store_associated_equations: const dictionary_slot<u32, u32>[:] = default<const dictionary_slot<u32, u32>[:]>(),
    store_projection_resolutions: const dictionary_slot<types::ProjectionResolution, u32>[:] = default<const dictionary_slot<types::ProjectionResolution, u32>[:]>(),
    store_operation_chains: const dictionary_slot<types::OperationKey, types::OperationChain>[:] = default<const dictionary_slot<types::OperationKey, types::OperationChain>[:]>(),
    effects_rows: const effects::Row[:] = default<const effects::Row[:]>(),
    effects_labels: const u32[:] = default<const u32[:]>(),
    effects_variables: const effects::Variable[:] = default<const effects::Variable[:]>(),
    effects_versions: const effects::Version[:] = default<const effects::Version[:]>(),
}
