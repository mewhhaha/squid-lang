// C-host entry. Compiler logic remains ordinary Goose code.
namespace squid_main;
namespace core = squid_check_core;
namespace types = squid_check_types;
namespace iface = squid_reuse_principal_interface;
import config_state;
import driver.cli;
import source_identity;
import reuse.frozen_dependency;
import reuse.principal_interface;
import check.core;
import check.effects;
import check.parameter_patterns;
import check.types;
import parse.ast;
import support.error;
import support.io;
type Error=squid_error::Error;
export "squid_goose_main" fn mainEntry()->i32 {return run(false,default<const u8[:]>(),default<const u32[:]>(),default<u8[:]>(),null);}
export "squid_goose_main_with_prelude" fn preludeEntry(
 raw:const u8[:],
 t0:const u32[:], t1:u8[:], t2:squid_reuse_frozen_dependency::Export[:],
 t3:const types::Node[:], t4:const u32[:], t5:const squid_check_effects::Row[:], t6:const u32[:], t7:const types::Operation[:],
 t8:const squid_check_parameter_patterns::Node[:], t9:const u32[:],
 t10:const iface::Binding[:], t11:const types::Obligation[:], t12:const iface::Nominal[:],
 t13:const iface::Constructor[:], t14:const iface::EffectFamily[:], t15:const iface::EffectTemplate[:],
 t16:const iface::Associated[:], t17:const iface::Contract[:], t18:const types::Obligation[:],
 t19:const iface::ContractMember[:], t20:const iface::Implementation[:], t21:const types::Obligation[:],
 t22:const iface::ImplementationMember[:], t23:const iface::MemberTemplate[:],
 t24:const types::Node[:], t25:const u32[:], t26:const squid_check_effects::Row[:], t27:const u32[:], t28:const types::Operation[:],
 t29:core::FieldName[:], t30:core::RuntimeName[:], t31:core::RuntimeName[:],
 t32:core::DeclarationDependencies[:], t33:core::BindingRef[:], t34:core::DependencyMember[:],
 t35:core::ErasedDeclarationReference[:], t36:u32[:], t37:core::Node[:], t38:squid_parse_ast::Span[:], t39:u32[:],
 t40:core::Binding[:], t41:core::Body[:], t42:core::Parameter[:], t43:core::BindingRef[:],
 t44:core::CallInfo[:], t45:core::Merge[:], t46:core::List[:], t47:u8[:],
 t48:core::Obligation[:], t49:core::Nominal[:], t50:core::OperationName[:], t51:core::Constructor[:],
 t52:core::Projection[:], t53:core::ProjectionVariant[:], t54:core::Pattern[:], t55:core::PatternRow[:],
 t56:core::MatchArm[:], t57:core::MatchInfo[:], t58:core::UpdateInfo[:], t59:core::UpdateStep[:],
 t60:core::ClosureInfo[:], t61:core::Associated[:], t62:core::Contract[:], t63:iface::ContractMember[:],
 t64:iface::Implementation[:], t65:iface::ImplementationMember[:], t66:iface::MemberTemplate[:],
 t67:core::Primitive[:], t68:core::LoopInfo[:], t69:core::LoopCarry[:], t70:core::OperationValue[:],
 t71:core::HandleEffects[:], t72:u32[:], t73:core::TypeTag[:], t74:core::Invariant[:], t75:core::SparkInfo[:],
 t76:core::KernelDecl[:], t77:core::ProcessDecl[:], t78:core::Diagnostic[:]
)->i32 {
 var seed=default<squid_reuse_frozen_dependency::Module>();
 seed.exports=t2;
 seed.interface.graph.nodes=t3; seed.interface.graph.extra=t4; seed.interface.graph.rows=t5; seed.interface.graph.labels=t6; seed.interface.graph.operations=t7;
 seed.interface.patterns.nodes=t8; seed.interface.patterns.extra=t9;
 seed.interface.bindings=t10; seed.interface.obligations=t11; seed.interface.nominals=t12; seed.interface.constructors=t13;
 seed.interface.effect_families=t14; seed.interface.effect_templates=t15; seed.interface.associated=t16; seed.interface.contracts=t17;
 seed.interface.contract_predicates=t18; seed.interface.contract_members=t19; seed.interface.implementations=t20; seed.interface.implementation_predicates=t21;
 seed.interface.implementation_members=t22; seed.interface.member_templates=t23;
 seed.core.types.nodes=t24; seed.core.types.extra=t25; seed.core.types.effects.rows=t26; seed.core.types.effects.labels=t27; seed.core.types.operations=t28;
 seed.core.field_names=t29; seed.core.runtime_names=t30; seed.core.source_names=t31; seed.core.declaration_dependencies=t32;
 seed.core.dependency_references=t33; seed.core.dependency_members=t34; seed.core.erased_declaration_references=t35; seed.core.tag_calls=t36;
 seed.core.nodes=t37; seed.core.spans=t38; seed.core.extra=t39; seed.core.bindings=t40; seed.core.bodies=t41; seed.core.parameters=t42;
 seed.core.references=t43; seed.core.calls=t44; seed.core.merges=t45; seed.core.merge_ranges=t46; seed.core.names=t47;
 seed.core.obligations=t48; seed.core.nominals=t49; seed.core.operation_names=t50; seed.core.constructors=t51;
 seed.core.projections=t52; seed.core.projection_variants=t53; seed.core.patterns=t54; seed.core.pattern_rows=t55;
 seed.core.match_arms=t56; seed.core.matches=t57; seed.core.updates=t58; seed.core.update_steps=t59; seed.core.closures=t60;
 seed.core.associated=t61; seed.core.contracts=t62; seed.core.contract_members=t63; seed.core.implementations=t64;
 seed.core.implementation_members=t65; seed.core.member_templates=t66; seed.core.primitives=t67; seed.core.loops=t68; seed.core.loop_carries=t69;
 seed.core.operation_values=t70; seed.core.handle_effects=t71; seed.core.dispatch_signatures=t72; seed.core.type_tags=t73; seed.core.invariants=t74;
 seed.core.sparks=t75; seed.core.kernels=t76; seed.core.processes=t77; seed.core.diagnostics=t78;
 return run(true,raw,t0,t1,seed);
}
fn run(exiting:bool,prelude:const u8[:],prelude_lengths:const u32[:],prelude_text:u8[:],prelude_module:const squid_reuse_frozen_dependency::Module?)->i32 {
 let configured=squid_config_state::configureInferenceBudget(squid_source_identity::inference_budget);if configured!=Error.none {return failure(configured);}
 var arguments,error=squid_cli::readArguments();if error!=Error.none {return failure(error);}let success,error=squid_cli::run(arguments.items,exiting,prelude,prelude_lengths,prelude_text,prelude_module);arguments.deinit();if error!=Error.none {return failure(error);}if success {return 0;}return 1;
}
fn failure(error:Error)->i32 {var text:u8[>..<]=[];text.append("squidc: ");text.append(squid_error::error_name(error));text.push('\n');squid_io::write_all(squid_io::Writer{2},text[..]);return 1;}
