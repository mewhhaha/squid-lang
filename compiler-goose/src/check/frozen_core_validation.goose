// Immutable decoded-Core validation. It never resolves or repairs source types.
namespace squid_check_frozen_core_validation;

import check.check_packet_owner;
import check.core;
import check.types;
import support.error;
import support.option;
import support.structural_adapters;

import std;
import .check;
import .frozen_core_bounds;
import .frozen_core_graph;
import .frozen_core_scopes;
import support.structural;
type Error = squid_error::Error;
type Module = squid_check_core::Module;
var inactive_module:Module=default<Module>();
struct ModuleRef { value: const Module& =inactive_module }
struct Context {
    string_type: squid_check_types::NominalIdentity = squid_check_types::NominalIdentity {0,0},
    units: const ModuleRef[:] = default<const ModuleRef[:]>(), symbol_count: squid_support::Option<i64>,
    source_length: squid_support::Option<u32>, forbidden_owner: squid_support::Option<u32>,
}
struct Batch { context: Context }
fn withBatch<C,F>(context: Context, state: C) {
    let batch = Batch { context }; return F(state, batch);
}
fn units(self_: const Batch&) -> const ModuleRef[:] { return self_.context.units; }
fn validateWithBudget(self_: const Batch&, module: const Module&, source_length: squid_support::Option<u32>, remaining: i64&) -> Error {
    var context = self_.context; context.source_length = source_length; return validateBatchWithBudget(module, context, remaining, self_);
}
struct OwnerBounds { binding_count: i64 }
fn ownerBounds(module: const Module&) -> OwnerBounds { return OwnerBounds { module.bindings.len , ..}; }
fn require(condition: bool) -> Error { if !condition { return Error.invalid_artifact; } return Error.none; }
fn range(total: i64, start: u32, len: u32) -> Error { return require(start <= total && len <= total - start); }
fn index(total: i64, value: u32) -> Error { return require(value < total); }
fn requiredIndex(total: i64, value: u32) -> Error { return require(value != 0 && value < total); }
fn sum(a: i64, b: i64) -> i64, Error { if a < 0 || b < 0 || b > 0x7fffffffffffffff - a { return 0, Error.invalid_artifact; } return a + b, Error.none; }
