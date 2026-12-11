// Frozen sources contain no substitutions, cursors, caches or caller evidence.
namespace squid_check_frozen_types;
namespace effects = squid_check_effects;
namespace types = squid_check_types;
namespace opt = squid_support;
import support.option;

import check.effects;
import check.parameter_patterns;
import check.types;

struct Graph {
    nodes: const types::Node[:], extra: const types::Id[:],
    rows: const effects::Row[:], labels: const effects::Label[:],
    operations: const types::Operation[:], row_variable_count: u32,
}
enum Source { inactive, store { lease:u32,generation:u64 }, frozen { value: Graph } }
// Reader keys keep observation authority without retaining mutation-capable headers.
inline fn fromStore(store:const types::Store&)->Source {assert(types::valid(store));return Source.store{lease:store.lease,generation:store.owner_generation};}
inline fn fromPatterns(store:squid_check_parameter_patterns::Store)->Patterns {assert(squid_check_parameter_patterns::valid(store));return Patterns.store{lease:store.lease,generation:store.generation};}
inline fn head(self_: Source, id: types::Id, at: types::Cursor) -> types::Id {
    match self_ { inactive => { abort("inactive frozen source descriptor"); }, store s => { let view:const types::Store& =types::canonical(s.lease,s.generation);return view.head(id, at); }, frozen => { return id; }, }
}
inline fn node(self_: Source, id: types::Id) -> types::Node {
    match self_ { inactive => { abort("inactive frozen source descriptor"); }, store s => { let view:const types::Store& =types::canonical(s.lease,s.generation);return view.node(id); }, frozen s => { return s.value.nodes[id]; }, }
}
inline fn list(self_: Source, span: types::List) -> const types::Id[:] {
    match self_ { inactive => { abort("inactive frozen source descriptor"); }, store s => { let view:const types::Store& =types::canonical(s.lease,s.generation);return view.extra.items[span.start..span.start + span.len]; }, frozen s => { return s.value.extra[span.start..span.start + span.len]; }, }
}
inline fn nominalArguments(self_: Source, value: types::Node) -> const types::Id[:] {
    match self_ { inactive => { abort("inactive frozen source descriptor"); },
        store s => { let view:const types::Store& =types::canonical(s.lease,s.generation);return view.nominalArguments(value); },
        frozen s => { return s.value.extra[value.c + 1..value.c + 1 + s.value.extra[value.c]]; },
    }
}
inline fn projectionMember(self_: Source, value: types::Node) -> u32 {
    return list(self_, types::List { value.c + 1 + nominalArguments(self_, value).len as u32, 1 , ..})[0];
}
inline fn recordField(self_: Source, value: types::Node, index: i64) -> types::Field {
    match self_ { inactive => { abort("inactive frozen source descriptor"); },
        store s => { let view:const types::Store& =types::canonical(s.lease,s.generation);return view.recordField(value, index); },
        frozen s => { return types::Field { s.value.extra[value.a + index * 2], s.value.extra[value.a + index * 2 + 1] , ..}; },
    }
}
inline fn operationCount(self_: Source) -> i64 {
    match self_ { inactive => { abort("inactive frozen source descriptor"); }, store s => { let view:const types::Store& =types::canonical(s.lease,s.generation);return view.operations.len; }, frozen s => { return s.value.operations.len; }, }
}
inline fn operation(self_: Source, id: effects::Label) -> types::Operation {
    match self_ { inactive => { abort("inactive frozen source descriptor"); }, store s => { let view:const types::Store& =types::canonical(s.lease,s.generation);return view.operations.items[id]; }, frozen s => { return s.value.operations[id]; }, }
}
inline fn row(self_: Source, id: effects::Id) -> effects::Row {
    match self_ { inactive => { abort("inactive frozen source descriptor"); }, store s => { let view:const types::Store& =types::canonical(s.lease,s.generation);return view.effects.node(id); }, frozen s => { return s.value.rows[id]; }, }
}
inline fn rowLabels(self_: Source, span: effects::List) -> const effects::Label[:] {
    match self_ { inactive => { abort("inactive frozen source descriptor"); }, store s => { let view:const types::Store& =types::canonical(s.lease,s.generation);return view.effects.list(span); }, frozen s => { return s.value.labels[span.start..span.start + span.len]; }, }
}
struct PatternGraph { nodes: const squid_check_parameter_patterns::Node[:], extra: const u32[:] }
enum Patterns { inactive, store { lease:u32,generation:u64 }, frozen { value: PatternGraph } }
fn node(self_: Patterns, id: squid_check_parameter_patterns::Id) -> squid_check_parameter_patterns::Node {
    match self_ { inactive => { abort("inactive frozen source descriptor"); }, store s => { let view=squid_check_parameter_patterns::canonical(s.lease,s.generation);return view.node(id); }, frozen s => { return s.value.nodes[id]; }, }
}
fn list(self_: Patterns, span: squid_check_parameter_patterns::List) -> const squid_check_parameter_patterns::Id[:] {
    match self_ { inactive => { abort("inactive frozen source descriptor"); }, store s => { let view=squid_check_parameter_patterns::canonical(s.lease,s.generation);return view.extra().items[span.start..span.start + span.len]; }, frozen s => { return s.value.extra[span.start..span.start + span.len]; }, }
}
fn field(self_: Patterns, value: squid_check_parameter_patterns::Node, index: i64) -> squid_check_parameter_patterns::Field {
    match self_ { inactive => { abort("inactive frozen source descriptor"); },
        store s => { let view=squid_check_parameter_patterns::canonical(s.lease,s.generation);return view.field(value, index); },
        frozen s => { return squid_check_parameter_patterns::Field { s.value.extra[value.a + index * 2], s.value.extra[value.a + index * 2 + 1] , ..}; },
    }
}

fn rowLabels(self_: Source, id: effects::Id) -> const effects::Label[:] { return self_.rowLabels(self_.row(id).labels); }

fn sameStorage(left:Graph,right:Graph)->bool {if left.nodes.len==0 || right.nodes.len==0 {return false;}return opt::same_slice_identity(left.nodes,right.nodes) && opt::same_slice_identity(left.extra,right.extra) && opt::same_slice_identity(left.rows,right.rows) && opt::same_slice_identity(left.labels,right.labels) && opt::same_slice_identity(left.operations,right.operations) && left.row_variable_count==right.row_variable_count;}
fn sameStorage(left:PatternGraph,right:PatternGraph)->bool {if left.nodes.len==0 || right.nodes.len==0 {return false;}return opt::same_slice_identity(left.nodes,right.nodes) && opt::same_slice_identity(left.extra,right.extra);}
