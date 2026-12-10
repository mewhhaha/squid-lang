// C-host entry. Compiler logic remains ordinary Goose code.
namespace squid_main;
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
 t3:const squid_check_types::Node[:], t4:const u32[:], t5:const squid_check_effects::Row[:], t6:const u32[:], t7:const squid_check_types::Operation[:],
 t8:const squid_check_parameter_patterns::Node[:], t9:const u32[:],
 t10:const squid_reuse_principal_interface::Binding[:], t11:const squid_check_types::Obligation[:], t12:const squid_reuse_principal_interface::Nominal[:],
 t13:const squid_reuse_principal_interface::Constructor[:], t14:const squid_reuse_principal_interface::EffectFamily[:], t15:const squid_reuse_principal_interface::EffectTemplate[:],
 t16:const squid_reuse_principal_interface::Associated[:], t17:const squid_reuse_principal_interface::Contract[:], t18:const squid_check_types::Obligation[:],
 t19:const squid_reuse_principal_interface::ContractMember[:], t20:const squid_reuse_principal_interface::Implementation[:], t21:const squid_check_types::Obligation[:],
 t22:const squid_reuse_principal_interface::ImplementationMember[:], t23:const squid_reuse_principal_interface::MemberTemplate[:],
 t24:const squid_check_types::Node[:], t25:const u32[:], t26:const squid_check_effects::Row[:], t27:const u32[:], t28:const squid_check_types::Operation[:],
 t29:squid_check_core::FieldName[:], t30:squid_check_core::RuntimeName[:], t31:squid_check_core::RuntimeName[:],
 t32:squid_check_core::DeclarationDependencies[:], t33:squid_check_core::BindingRef[:], t34:squid_check_core::DependencyMember[:],
 t35:squid_check_core::ErasedDeclarationReference[:], t36:u32[:], t37:squid_check_core::Node[:], t38:squid_parse_ast::Span[:], t39:u32[:],
 t40:squid_check_core::Binding[:], t41:squid_check_core::Body[:], t42:squid_check_core::Parameter[:], t43:squid_check_core::BindingRef[:],
 t44:squid_check_core::CallInfo[:], t45:squid_check_core::Merge[:], t46:squid_check_core::List[:], t47:u8[:],
 t48:squid_check_core::Obligation[:], t49:squid_check_core::Nominal[:], t50:squid_check_core::OperationName[:], t51:squid_check_core::Constructor[:],
 t52:squid_check_core::Projection[:], t53:squid_check_core::ProjectionVariant[:], t54:squid_check_core::Pattern[:], t55:squid_check_core::PatternRow[:],
 t56:squid_check_core::MatchArm[:], t57:squid_check_core::MatchInfo[:], t58:squid_check_core::UpdateInfo[:], t59:squid_check_core::UpdateStep[:],
 t60:squid_check_core::ClosureInfo[:], t61:squid_check_core::Associated[:], t62:squid_check_core::Contract[:], t63:squid_reuse_principal_interface::ContractMember[:],
 t64:squid_reuse_principal_interface::Implementation[:], t65:squid_reuse_principal_interface::ImplementationMember[:], t66:squid_reuse_principal_interface::MemberTemplate[:],
 t67:squid_check_core::Primitive[:], t68:squid_check_core::LoopInfo[:], t69:squid_check_core::LoopCarry[:], t70:squid_check_core::OperationValue[:],
 t71:squid_check_core::HandleEffects[:], t72:u32[:], t73:squid_check_core::TypeTag[:], t74:squid_check_core::SparkInfo[:],
 t75:squid_check_core::KernelDecl[:], t76:squid_check_core::ProcessDecl[:], t77:squid_check_core::Diagnostic[:]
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
 seed.core.operation_values=t70; seed.core.handle_effects=t71; seed.core.dispatch_signatures=t72; seed.core.type_tags=t73;
 seed.core.sparks=t74; seed.core.kernels=t75; seed.core.processes=t76; seed.core.diagnostics=t77;
 return run(true,raw,t0,t1,seed);
}
fn run(exiting:bool,prelude:const u8[:],prelude_lengths:const u32[:],prelude_text:u8[:],prelude_module:const squid_reuse_frozen_dependency::Module?)->i32 {
 let configured=squid_config_state::configureInferenceBudget(squid_source_identity::inference_budget);if configured!=squid_error::Error.none {return failure(configured);}
 var arguments,error=squid_cli::readArguments();if error!=squid_error::Error.none {return failure(error);}let success,error=squid_cli::run(arguments.items,exiting,prelude,prelude_lengths,prelude_text,prelude_module);arguments.deinit();if error!=squid_error::Error.none {return failure(error);}if success {return 0;}return 1;
}
fn failure(error:Error)->i32 {var text:u8[>..<]=[];text.append("squidc: ");text.append(squid_error::error_name(error));text.push('\n');squid_io::write_all(squid_io::Writer{2},text[..]);return 1;}
