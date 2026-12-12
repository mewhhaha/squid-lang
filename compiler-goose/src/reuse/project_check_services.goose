// Producer services inspect the exact retained catalog selected by this check.
namespace squid_reuse_project_check;
namespace check = squid_check_check;
namespace opt = squid_support;
import .project_check;
import backend.opaque_storage;
fn producerCapability(self_:const Engine&,target:ExternalTarget)->opt::Option<check::ProducerCapability> {
 let module=self_.catalogModule(target.unit,target.binding);if !module.present {return opt::none<check::ProducerCapability>();}match module.value.owner {
 typed payload=>{let owner .= payload.value;if target.binding>=owner.bindings.len || owner.bindings[target.binding].external.present {return opt::none<check::ProducerCapability>();}let binding=owner.bindings[target.binding];return opt::some(check::ProducerCapability{parameters:binding.capability_parameters, ..});},
 frozen payload=>{let owner .= payload.value;if target.binding>=owner.bindings.len || owner.bindings[target.binding].external.present {return opt::none<check::ProducerCapability>();}let binding=owner.bindings[target.binding];return opt::some(check::ProducerCapability{parameters:binding.capability_parameters, ..});},
 source payload=>{let owner .= payload.value;if target.binding>=owner.declarations.len || owner.declarations[target.binding].external.present {return opt::none<check::ProducerCapability>();}let declaration=owner.declarations[target.binding];return opt::some(check::ProducerCapability{parameters:declaration.capability_parameters, ..});},inactive=>{return opt::none<check::ProducerCapability>();},
 }}
// The scheme `target`'s own module published, for a member that reaches an
// importing module through another module's catalog.
fn producerInterface(self_:const Engine&,target:ExternalTarget)->opt::Option<check::SchemeInterface> {
 if self_.source_validation {return opt::none<check::SchemeInterface>();}let module=self_.catalogModule(target.unit,target.binding);if !module.present {return opt::none<check::SchemeInterface>();}match module.value.owner {
 typed payload=>{let owner .= payload.value;if target.binding>=owner.bindings.len || owner.bindings[target.binding].external.present {return opt::none<check::SchemeInterface>();}return opt::some(checkedInterface(owner,target));},
 frozen payload=>{let owner .= payload.value;if target.binding>=owner.bindings.len || owner.bindings[target.binding].external.present {return opt::none<check::SchemeInterface>();}return opt::some(check::ImportedCatalog{frozen:opt::Option<check::FrozenProducer>{true,check::frozenProducer(owner,module.value.summaries)},kind:check::ImportedCatalog_kind.catalog,index:0,origin:0, ..}.interface(target.binding));},
 _=>{return opt::none<check::SchemeInterface>();},
 }}
fn producerStorage(self_:const Engine&,identity_:squid_check_types::NominalIdentity)->opt::Option<squid_backend_opaque_storage::Storage> {
 if identity_.unit==0 || identity_.unit>self_.source.units.len {return opt::none<squid_backend_opaque_storage::Storage>();}let module=self_.catalogModule(identity_.unit);if !module.present {return opt::none<squid_backend_opaque_storage::Storage>();}for nominal in module.value.catalog().nominals {if nominal.is_opaque && nominal.identity==identity_ {return opt::some(nominal.storage);}}return opt::none<squid_backend_opaque_storage::Storage>();
}
