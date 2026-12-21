// Complete source-free dependency closures.
namespace squid_reuse_dependency_closure;
namespace err = squid_error;
namespace payload = squid_reuse_dependency_payload;
namespace iface = squid_reuse_principal_interface;
import std;
import dictionary;
import reuse.project;
import reuse.partial_dependency;
import reuse.dependency_consumer;
import reuse.project_check;
import reuse.principal_interface;
import reuse.frozen_dependency;
import reuse.dependency_snapshot;
import reuse.dependency_format;
import reuse.dependency_relink;
import reuse.dependency_payload;
import reuse.dependency_owned_headers;
import reuse.dependency_interface_validation;
import reuse.module_abstraction_validation;
import check.core;
import check.core_builder;
import check.check;
import check.types;
import check.frozen_core_validation;
import support.option;
import support.error;
import support.native;
import support.goosehash;
import support.path;
import parse.lexer;
import parse.ast;
import phase_profile;
type Error=err::Error;
type Project=squid_reuse_project::Project;
type CheckedProject=squid_reuse_project_check::CheckedProject;
type Core=squid_check_core::Module;
type Interface=iface::Interface;
type Module=squid_reuse_frozen_dependency::Module;
type Frozen=squid_reuse_frozen_dependency::FrozenDependency;
type Owner=payload::Owner;
type OwnedModule=payload::Owned<Module>;
type OwnedFrozen=payload::Owned<Frozen>;
type ModuleRef=squid_check_frozen_core_validation::ModuleRef;
fn require(value: bool) -> Error { if !value { return Error.invalid_artifact; } return Error.none; }
fn ordinal(source: const Project&,unit: u32) -> u32,Error { if unit==0||unit>source.units.len||unit==source.entry { return 0,Error.invalid_artifact; } if unit<source.entry { return unit,Error.none; } return unit-1,Error.none; }
fn mapped(units: const u32[:],id: u32) -> u32,Error { if id==0||id==0xffffffff { return id,Error.none; } if id>units.len||units[id-1]==0 { return 0,Error.invalid_artifact; } return units[id-1],Error.none; }
fn checkInterfaceUnits(owner: const Interface&,units: const u32[:]) -> Error {
 let ignored,first=mapped(units,owner.unit); if first!=Error.none { return first; }
 for node in owner.graph.nodes { if node.tag==squid_check_types::Tag.nominal||node.tag==squid_check_types::Tag.projection||node.tag==squid_check_types::Tag.type_constructor { let ignored,error=mapped(units,node.a); if error!=Error.none { return error; } } }
 for operation in owner.graph.operations { let ignored,error=mapped(units,operation.identity.unit); if error!=Error.none { return error; } }
 for binding in owner.bindings { if binding.external.present { let ignored,error=mapped(units,binding.external.value.unit); if error!=Error.none { return error; } } }
 for obligation in owner.obligations { let ignored,error=mapped(units,obligation.identity.unit); if error!=Error.none { return error; } let unused,e=mapped(units,obligation.qualification_unit); if e!=Error.none { return e; } }
 for nominal in owner.nominals { let ignored,error=mapped(units,nominal.identity.unit); if error!=Error.none { return error; } }
 for contract in owner.contracts { let ignored,error=mapped(units,contract.identity.unit); if error!=Error.none { return error; } }
 for member in owner.contract_members { let ignored,error=mapped(units,member.contract.unit); if error!=Error.none { return error; } }
 for predicate in owner.contract_predicates { let ignored,error=mapped(units,predicate.identity.unit); if error!=Error.none { return error; } let unused,e=mapped(units,predicate.qualification_unit); if e!=Error.none { return e; } }
 for implementation in owner.implementations { let ignored,error=mapped(units,implementation.identity.unit); if error!=Error.none { return error; } let unused,e=mapped(units,implementation.contract.unit); if e!=Error.none { return e; } }
 for predicate in owner.implementation_predicates { let ignored,error=mapped(units,predicate.identity.unit); if error!=Error.none { return error; } let unused,e=mapped(units,predicate.qualification_unit); if e!=Error.none { return e; } }
 for member in owner.implementation_members { let ignored,error=mapped(units,member.target.unit); if error!=Error.none { return error; } }
 for member in owner.member_templates { let ignored,error=mapped(units,member.contract.unit); if error!=Error.none { return error; } }
 for constructor in owner.constructors { let ignored,error=mapped(units,constructor.identity.unit); if error!=Error.none { return error; } }
 for family in owner.effect_families { let ignored,error=mapped(units,family.identity.unit); if error!=Error.none { return error; } }
 for operation in owner.effect_templates { let ignored,error=mapped(units,operation.identity.unit); if error!=Error.none { return error; } }
 for member in owner.associated { let ignored,error=mapped(units,member.identity.unit); if error!=Error.none { return error; } } return Error.none;
}
fn copyModule(value: const Module&) -> OwnedModule,Error { return payload::clone(value); }
fn external(value: const Frozen&,current: i64,target: iface::ExternalTarget) -> Error { var unit=target.unit; if unit==0 { unit=(current+1) as u32; } if unit==0||unit>value.modules.len { return Error.invalid_artifact; } if target.binding==0||target.binding>=value.modules[unit-1].interface.bindings.len { return Error.invalid_artifact; } return Error.none; }
// Complete owner validation of a decoded closure before numeric relocation.
// Provenance/key verification is performed by dependency_format.decode first.
struct ValidationRun { value: const Frozen&,views: const ModuleRef[:] }
// Lookup precedes the full bounds pass. Do not follow unchecked table
// indices. Only the prelude can supply the opaque UTF-8 literal type.
fn stringType(value:const Frozen&)->squid_check_types::NominalIdentity {
    let absent=squid_check_types::NominalIdentity{0,0};
    for &owner in value.modules {
        if !owner.identity.prelude {continue;}
        let m .= owner.core;
        for nominal,index in m.nominals {
            let id=nominal.identity;
            if !nominal.is_opaque || id.unit!=m.unit || nominal.private || nominal.parameters.len!=0 {continue;}
            let name=id.decl & ~squid_check_types::opaque_name_bit;
            if name>=value.symbols.len || value.symbols[name].text!="String" {continue;}
            if nominal.constructors.len!=1 || nominal.constructors.start>=m.extra.len {return absent;}
            let slot=m.extra[nominal.constructors.start];
            if slot>=m.constructors.len {return absent;}
            let ctor=m.constructors[slot];
            if ctor.nominal!=index || ctor.payload>=m.types.nodes.len {return absent;}
            let payload=m.types.node(ctor.payload);
            if payload.tag!=squid_check_types::Tag.array || payload.a!=squid_check_types::u8_type {return absent;}
            return id;
        }
    }
    return absent;
}
fn validate(value: const Frozen&) -> Error {
 let space=squid_phase_profile::enterSpace(squid_phase_profile::Space.core);
 if squid_phase_profile::currentTrace()!=null { for module in value.modules { squid_phase_profile::traceModule(module.core.unit,module.identity.normalized_path,module.identity.source_bytes); } }
 let timing=squid_phase_profile::enter(squid_phase_profile::Phase.validation);
 if value.symbols.len==0||value.symbols[0].text.len!=0 { timing.exit(); space.restore(); return Error.invalid_artifact; }
 var views: ModuleRef[>..]=[]; for &module,index in value.modules { if module.core.unit!=index+1||module.interface.unit!=index+1 { timing.exit(); space.restore(); return Error.invalid_artifact; } views.push(ModuleRef {module.core}); }
 var run=ValidationRun {value,views}; let error=squid_check_frozen_core_validation::withBatch<ValidationRun&>(squid_check_frozen_core_validation::Context {string_type:stringType(value),units:views,symbol_count:squid_support::some(value.symbols.len),source_length:squid_support::none<u32>(),forbidden_owner:squid_support::none<u32>()},run,runValidation); timing.exit(); space.restore(); return error;
}
fn runValidation(run: ValidationRun&,batch: const squid_check_frozen_core_validation::Batch&) -> Error { return validateModules(run.value,run.views,batch); }
fn utf8Path(value: const u8[:]) -> bool { var at=0; while at<value.len { if value[at]==0 { return false; } let width=squid_parse_lexer::utf8_width(value[at]); if width==0||width>value.len-at { return false; } let ignored,error=squid_parse_lexer::decode_point(value[at..at+width]); if error!=Error.none { return false; } at+=width; } return true; }
struct ExportName { name: u32,kind: squid_reuse_frozen_dependency::ExportKind }
fn hash(key:ExportName)->u64 {return ::hash_combine(::hash(key.name),::hash(squid_reuse_frozen_dependency::exportKindCode(key.kind)));}
fn validateModules(value: const Frozen&,views: const ModuleRef[:],batch: const squid_check_frozen_core_validation::Batch&) -> Error {
 var paths: dictionary<const u8[:],bool> = dictionary<const u8[:],bool>{}; var prelude_count=0; var prelude_unit: u32=0; for module,index in value.modules { if module.identity.prelude { prelude_unit=(index+1) as u32; break; } }
 var resolution_remaining: i64=1000000; var associated_remaining: i64=1000000;
 for &module,id in value.modules {
  if !absolutePath(module.identity.normalized_path)||paths.contains(module.identity.normalized_path) { let __cleanup_result_6_1: Error = Error.invalid_artifact; return __cleanup_result_6_1; } paths.insert(module.identity.normalized_path,true); if module.identity.prelude { prelude_count++; } if prelude_count>1 { let __cleanup_result_7_1: Error = Error.invalid_artifact; return __cleanup_result_7_1; }
  { let error=squid_reuse_dependency_interface_validation::validate(module.interface,value.symbols.len,value.modules.len); if error!=Error.none { let __cleanup_result_8_1: Error = error; return __cleanup_result_8_1; } let graph=squid_reuse_dependency_interface_validation::validateGraphWithBudget(module.interface,associated_remaining); if graph!=Error.none { let __cleanup_result_9_1: Error = graph; return __cleanup_result_9_1; } }
  { let error=batch.validateWithBudget(module.core,squid_support::some(module.identity.source_bytes),associated_remaining); if error!=Error.none { let __cleanup_result_11_1: Error = error; return __cleanup_result_11_1; } for field in module.core.field_names { if module.core.name(field.spelling)!=value.symbols[field.symbol].text { let __cleanup_result_12_1: Error = Error.invalid_artifact; return __cleanup_result_12_1; } } }
  let abstract=squid_reuse_module_abstraction_validation::publicView(module.interface); if abstract!=Error.none { let __cleanup_result_13_1: Error = abstract; return __cleanup_result_13_1; }
  for body in module.core.bodies { if body.exported { let __cleanup_result_16_1: Error = Error.invalid_artifact; return __cleanup_result_16_1; } } for unit in module.imports { if unit==0||unit>value.modules.len||unit==id+1 { let __cleanup_result_17_1: Error = Error.invalid_artifact; return __cleanup_result_17_1; } } var implicit: i64=0; if module.implicit_prelude { implicit=1; } if module.imports.len!=module.source_imports.len+implicit { let __cleanup_result_18_1: Error = Error.invalid_artifact; return __cleanup_result_18_1; } if module.implicit_prelude&&(module.identity.prelude||prelude_unit==0||module.imports[0]!=prelude_unit) { let __cleanup_result_19_1: Error = Error.invalid_artifact; return __cleanup_result_19_1; }
  for request,index in module.source_imports { if request.target!=module.imports[implicit+index]||request.path.len==0||request.path.len>module.identity.source_bytes||!utf8Path(request.path) { let __cleanup_result_20_1: Error = Error.invalid_artifact; return __cleanup_result_20_1; } } for binding in module.interface.bindings { if binding.external.present { let error=external(value,id,binding.external.value); if error!=Error.none { let __cleanup_result_21_1: Error = error; return __cleanup_result_21_1; } } }
  var names: dictionary<ExportName,bool> = dictionary<ExportName,bool>{}; let reachable,error=forwardedOwners(value,id,resolution_remaining); if error!=Error.none { let __cleanup_result_22_1: Error = error; return __cleanup_result_22_1; }
  for exported in module.exports { let name=ExportName {exported.name,exported.kind}; if exported.name==0||exported.name>=value.symbols.len||names.contains(name) { let __cleanup_result_23_1: Error = Error.invalid_artifact; { closure_bools.free_slice(reachable); } return __cleanup_result_23_1; } names.insert(name,true); var producer=(id+1) as u32; if exported.target.unit!=0 { producer=exported.target.unit; } if producer==0||producer>value.modules.len { let __cleanup_result_24_1: Error = Error.invalid_artifact; { closure_bools.free_slice(reachable); } return __cleanup_result_24_1; } if producer!=id+1&&(reachable.len==0||!reachable[producer-1]) { let __cleanup_result_25_1: Error = Error.invalid_artifact; { closure_bools.free_slice(reachable); } return __cleanup_result_25_1; } let owner=value.modules[producer-1].interface; var valid=false;
   match exported.kind {
    value=>{ let error=external(value,id,exported.target); if error!=Error.none { let __cleanup_result_26_1: Error = error; { closure_bools.free_slice(reachable); } return __cleanup_result_26_1; } let binding=owner.bindings[exported.target.binding]; valid=binding.kind==iface::Kind.global&&!binding.private&&(producer!=id+1||binding.name==exported.name); },
    nominal=>{ valid=exported.catalog!=0&&exported.catalog<owner.nominals.len; if valid { valid=!owner.nominals[exported.catalog].private&&(producer!=id+1||owner.nominals[exported.catalog].name==exported.name); } },
    constructor=>{ valid=exported.catalog!=0&&exported.catalog<owner.constructors.len; if valid { valid=!owner.constructors[exported.catalog].private&&(producer!=id+1||owner.constructors[exported.catalog].name==exported.name); } },
    effect_family=>{ valid=exported.catalog!=0&&exported.catalog<owner.effect_families.len; if valid { valid=!owner.effect_families[exported.catalog].private&&(producer!=id+1||owner.effect_families[exported.catalog].name==exported.name); } },
    implementation=>{ valid=exported.catalog<owner.implementations.len; if valid { valid=!owner.implementations[exported.catalog].private&&(producer!=id+1||owner.implementations[exported.catalog].name==exported.name); } },
    contract=>{ valid=exported.catalog<owner.contracts.len; if valid { valid=!owner.contracts[exported.catalog].private&&(producer!=id+1||owner.contracts[exported.catalog].name==exported.name); } },
   } if !valid { let __cleanup_result_27_1: Error = Error.invalid_artifact; { closure_bools.free_slice(reachable); } return __cleanup_result_27_1; }
  }
  { closure_bools.free_slice(reachable); } }
 let imports=validateImportGraph(value); if imports!=Error.none { let __cleanup_result_30_1: Error = imports; return __cleanup_result_30_1; } return squid_reuse_module_abstraction_validation::storageClosure(value.modules,views);
 }
reusable[] var closure_bools: bool[>..]=[];
fn forwardedOwners(value: const Frozen&,current: i64,remaining: i64&) -> bool[:],Error { var forwarding=false; for entry in value.modules[current].exports { forwarding=forwarding||(entry.target.unit!=0&&entry.target.unit!=current+1); } if !forwarding { return default<bool[:]>(),Error.none; } let seen=closure_bools.alloc_slice(value.modules.len); for &entry in seen { entry=false; } var work: u32[>..<]=[]; if value.modules[current].imports.len>remaining { closure_bools.free_slice(seen); return default<bool[:]>(),Error.invalid_artifact; } remaining-=value.modules[current].imports.len; work.append(value.modules[current].imports); while work.len!=0 { let unit=work[work.len-1]; work.resize(work.len-1); if unit==0||unit>seen.len { closure_bools.free_slice(seen); return default<bool[:]>(),Error.invalid_artifact; } if seen[unit-1] { continue; } seen[unit-1]=true; if value.modules[unit-1].imports.len>remaining { closure_bools.free_slice(seen); return default<bool[:]>(),Error.invalid_artifact; } remaining-=value.modules[unit-1].imports.len; work.append(value.modules[unit-1].imports); } return seen,Error.none; }
struct ImportFrame { unit: i64,next: i64=0 }
fn validateImportGraph(value: const Frozen&) -> Error { var colors: u8[>..]=[]; var stack: ImportFrame[>..<]=[]; for index in value.modules.len { colors.push(0); } for root in value.modules.len { if colors[root]!=0 { continue; } stack.clear(); stack.push(ImportFrame {root}); colors[root]=1; while stack.len!=0 { let current=stack[stack.len-1]; let imports=value.modules[current.unit].imports; if current.next==imports.len { colors[current.unit]=2; stack.resize(stack.len-1); continue; } let child=imports[current.next]-1; stack[stack.len-1].next++; if colors[child]==1 { return Error.invalid_artifact; } if colors[child]==2 { continue; } colors[child]=1; stack.push(ImportFrame {child}); } } return Error.none; }
struct Ordinals { source: const Project&,ids: const u32[:]=default<const u32[:]>(),explicit_: bool=false }
fn of(self_: Ordinals,unit: u32) -> u32,Error { if !self_.explicit_ { return ordinal(self_.source,unit); } if unit==0||unit>self_.ids.len||self_.ids[unit-1]==0 { return 0,Error.invalid_artifact; } return self_.ids[unit-1],Error.none; }
fn validateSources(value: const Frozen&,source: const Project&) -> Error { let timing=squid_phase_profile::enter(squid_phase_profile::Phase.validation);  if source.entry==0||source.entry>source.units.len||value.modules.len!=source.units.len-1 { let __cleanup_result_34_0: Error = Error.invalid_artifact; { timing.exit(); } return __cleanup_result_34_0; } for index in source.units.len { let unit=(index+1) as u32; if unit==source.entry { continue; } let id,error=ordinal(source,unit); if error!=Error.none { let __cleanup_result_35_0: Error = error; { timing.exit(); } return __cleanup_result_35_0; } let checked=validateSource(value,source,unit,id,Ordinals {source}); if checked!=Error.none { let __cleanup_result_36_0: Error = checked; { timing.exit(); } return __cleanup_result_36_0; } } let __cleanup_result_37_0: Error = Error.none; { timing.exit(); } return __cleanup_result_37_0;  { timing.exit(); } }
fn validateSource(value: const Frozen&,source: const Project&,source_id: u32,id: u32,ordinals: Ordinals) -> Error {
 let src=source.unit(source_id); let module=value.modules[id-1]; if module.identity.normalized_path!=source.filename(source_id) { return Error.invalid_artifact; } let previous .= source.compiledModule(source_id); if previous { if module.identity.source_bytes!=previous.identity.source_bytes||module.identity.source_digest!=previous.identity.source_digest { return Error.invalid_artifact; } } else { if module.identity.source_bytes!=src.source.len||module.identity.source_digest!=squid_support_goosehash::hash256(src.source) { return Error.invalid_artifact; } }
 if module.identity.prelude!=(source_id==source.prelude_unit) { return Error.invalid_artifact; } let prelude=src.implicit_prelude; let edges=source.unitImports(source_id); if module.implicit_prelude!=prelude||module.source_imports.len!=edges.len { return Error.invalid_artifact; } for edge,index in edges { let target,error=ordinals.of(edge.target); if error!=Error.none { return error; } if module.source_imports[index].target!=target||module.source_imports[index].path!=source.symbols.get(edge.path) { return Error.invalid_artifact; } } var next: i64=0; if prelude { next=1; } if module.imports.len!=edges.len+next { return Error.invalid_artifact; } if prelude { let target,error=ordinals.of(source.prelude_unit); if error!=Error.none { return error; } if module.imports[0]!=target { return Error.invalid_artifact; } } for edge in edges { let target,error=ordinals.of(edge.target); if error!=Error.none { return error; } if module.imports[next]!=target { return Error.invalid_artifact; } next++; } return Error.none;
}
fn word(hash: squid_support_goosehash::State256&,value: u64) { var bytes: u8[8]=default<u8[8]>(); for index in 8 { bytes[index]=(value>>((index*8) as u32)) as! u8; } hash.update(bytes); }
fn text(hash: squid_support_goosehash::State256&,value: const u8[:]) { word(hash,value.len as u64); hash.update(value); }
fn sourceKey(compiler: u8[32],settings: u8[32],source: const Project&) -> squid_reuse_dependency_format::Key,Error {
 if source.diagnostics.len!=0||source.entry==0||source.entry>source.units.len { return default<squid_reuse_dependency_format::Key>(),Error.invalid_artifact; } var content=squid_support_goosehash::init256(); var edges=squid_support_goosehash::init256(); text(content,"dependency-closure-v1"); text(edges,"dependency-closure-edges-v2"); word(content,(source.units.len-1) as u64); word(edges,(source.units.len-1) as u64);
 for src,index in source.units.items { let source_id=(index+1) as u32; if source_id==source.entry { continue; } let id,error=ordinal(source,source_id); if error!=Error.none { return default<squid_reuse_dependency_format::Key>(),error; } word(content,id); text(content,source.filename(source_id)); word(content,src.source.len as u64); content.update(squid_support_goosehash::hash256(src.source)); var prelude: u64=0; if source_id==source.prelude_unit { prelude=1; } word(content,prelude); word(edges,id); var implicit: u64=0; if src.implicit_prelude { implicit=1; } let imports=source.unitImports(source_id); word(edges,implicit); word(edges,imports.len as u64+implicit); if src.implicit_prelude { let target,error=ordinal(source,source.prelude_unit); if error!=Error.none { return default<squid_reuse_dependency_format::Key>(),error; } word(edges,target); } for edge in imports { text(edges,source.symbols.get(edge.path)); let target,error=ordinal(source,edge.target); if error!=Error.none { return default<squid_reuse_dependency_format::Key>(),error; } word(edges,target); } }
 return squid_reuse_dependency_format::Key {compiler,settings,squid_support_goosehash::final(content),squid_support_goosehash::final(edges)},Error.none;
}
fn validateProducer(owner: const Module&,canonical_path: const u8[:],source: const u8[:]) -> Error { return validateProducerDigest(owner,canonical_path,source.len,squid_support_goosehash::hash256(source)); }
fn validateProducerDigest(owner: const Module&,canonical_path: const u8[:],source_bytes: i64,digest: u8[32]) -> Error { if owner.identity.normalized_path!=canonical_path||owner.identity.source_bytes!=source_bytes||owner.identity.source_digest!=digest { return Error.invalid_artifact; } return Error.none; }
fn payloadKey(compiler: u8[32],settings: u8[32],value: const Frozen&) -> squid_reuse_dependency_format::Key { var content=squid_support_goosehash::init256(); var edges=squid_support_goosehash::init256(); text(content,"dependency-closure-v1"); text(edges,"dependency-closure-edges-v2"); word(content,value.modules.len as u64); word(edges,value.modules.len as u64); for owner,index in value.modules { let id=(index+1) as u32; word(content,id); text(content,owner.identity.normalized_path); word(content,owner.identity.source_bytes); content.update(owner.identity.source_digest); var prelude: u64=0; if owner.identity.prelude { prelude=1; } word(content,prelude); word(edges,id); var implicit: u64=0; if owner.implicit_prelude { implicit=1; } word(edges,implicit); word(edges,owner.imports.len as u64); if owner.implicit_prelude { word(edges,owner.imports[0]); } for request in owner.source_imports { text(edges,request.path); word(edges,request.target); } } return squid_reuse_dependency_format::Key {compiler,settings,squid_support_goosehash::final(content),squid_support_goosehash::final(edges)}; }
// Lowering is serial in this port: every fresh module is lowered here.
fn freezeOne(source: const Project&,checked: const CheckedProject&,unit: u32,units: const u32[:],rejection:Rejection&) -> OwnedModule,Error {
 let src=source.unit(unit); let typed=checked.module(unit); if !typed.valid||typed.checked.diagnostics.len!=0||typed.checked.unit!=unit { return default<OwnedModule>(),Error.invalid_artifact; }
 let timing=squid_phase_profile::enter(squid_phase_profile::Phase.lower); var executable,lower_error=squid_check_core_builder::lowerWithOrigins(src.tree,source.symbols,typed.checked,squid_reuse_project_check::moduleOrigins(source)); timing.exit(); if lower_error!=Error.none { return default<OwnedModule>(),lower_error; }
 executable.value.unit=unit;
 if executable.value.diagnostics.len!=0 {
  let issue,error=squid_reuse_partial_dependency::loweringDiagnostic(executable.value,unit,src.source);
  executable.deinit();
  rejection=issue;
  return default<OwnedModule>(),error;
 }
 let nodes=executable.owner.mutable(executable.value.types.nodes); for &node in nodes { node=squid_check_types::Node {tag:node.tag,a:node.a,b:node.b,c:node.c}; }
 var principal,error=squid_reuse_dependency_snapshot::freezePrincipal(src.tree,typed.checked); if error!=Error.none { let __cleanup_result_45_0: OwnedModule = default<OwnedModule>(); let __cleanup_result_45_1: Error = error; { executable.deinit(); } return __cleanup_result_45_0, __cleanup_result_45_1; }  let valid=checkInterfaceUnits(principal.value,units); if valid!=Error.none { let __cleanup_result_46_0: OwnedModule = default<OwnedModule>(); let __cleanup_result_46_1: Error = valid; { principal.deinit(); } { executable.deinit(); } return __cleanup_result_46_0, __cleanup_result_46_1; }
 var owner,owner_error=payload::init(); if owner_error!=Error.none { let __cleanup_result_47_0: OwnedModule = default<OwnedModule>(); let __cleanup_result_47_1: Error = owner_error; { principal.deinit(); } { executable.deinit(); } return __cleanup_result_47_0, __cleanup_result_47_1; } var alive=true;
 let exports,export_error=payload::alloc<squid_reuse_frozen_dependency::Export>(owner,typed.exports.len); if export_error!=Error.none { let __cleanup_result_48_0: OwnedModule = default<OwnedModule>(); let __cleanup_result_48_1: Error = export_error; { if alive { owner.deinit(); } } { principal.deinit(); } { executable.deinit(); } return __cleanup_result_48_0, __cleanup_result_48_1; } for old,index in typed.exports { let kind,present=squid_reuse_frozen_dependency::exportKindFromCode(squid_reuse_frozen_dependency::exportKindCode(old.kind)); if !present { let __cleanup_result_49_0: OwnedModule = default<OwnedModule>(); let __cleanup_result_49_1: Error = Error.invalid_artifact; { if alive { owner.deinit(); } } { principal.deinit(); } { executable.deinit(); } return __cleanup_result_49_0, __cleanup_result_49_1; } exports[index]=squid_reuse_frozen_dependency::Export {old.name,iface::ExternalTarget {old.target.unit,old.target.binding},kind,old.catalog}; let ignored,e=mapped(units,exports[index].target.unit); if e!=Error.none { let __cleanup_result_50_0: OwnedModule = default<OwnedModule>(); let __cleanup_result_50_1: Error = e; { if alive { owner.deinit(); } } { principal.deinit(); } { executable.deinit(); } return __cleanup_result_50_0, __cleanup_result_50_1; } }
 var imports: u32[>..]=[]; if src.implicit_prelude { let target,e=mapped(units,source.prelude_unit); if e!=Error.none { let __cleanup_result_53_0: OwnedModule = default<OwnedModule>(); let __cleanup_result_53_1: Error = e; { if alive { owner.deinit(); } } { principal.deinit(); } { executable.deinit(); } return __cleanup_result_53_0, __cleanup_result_53_1; } imports.push(target); } let edges=source.unitImports(unit); for imported in edges { let target,e=mapped(units,imported.target); if e!=Error.none { let __cleanup_result_54_0: OwnedModule = default<OwnedModule>(); let __cleanup_result_54_1: Error = e; { if alive { owner.deinit(); } } { principal.deinit(); } { executable.deinit(); } return __cleanup_result_54_0, __cleanup_result_54_1; } imports.push(target); }
 let source_imports,imports_error=payload::alloc<squid_reuse_frozen_dependency::ImportResolution>(owner,edges.len); if imports_error!=Error.none { let __cleanup_result_55_0: OwnedModule = default<OwnedModule>(); let __cleanup_result_55_1: Error = imports_error; { if alive { owner.deinit(); } } { principal.deinit(); } { executable.deinit(); } return __cleanup_result_55_0, __cleanup_result_55_1; } for imported,index in edges { let target,e=mapped(units,imported.target); if e!=Error.none { let __cleanup_result_56_0: OwnedModule = default<OwnedModule>(); let __cleanup_result_56_1: Error = e; { if alive { owner.deinit(); } } { principal.deinit(); } { executable.deinit(); } return __cleanup_result_56_0, __cleanup_result_56_1; } let path,path_error=owner.copy(source.symbols.get(imported.path)); if path_error!=Error.none { let __cleanup_result_57_0: OwnedModule = default<OwnedModule>(); let __cleanup_result_57_1: Error = path_error; { if alive { owner.deinit(); } } { principal.deinit(); } { executable.deinit(); } return __cleanup_result_57_0, __cleanup_result_57_1; } source_imports[index]=squid_reuse_frozen_dependency::ImportResolution {path,target}; }
 let path,path_error=owner.copy(source.filename(unit)); if path_error!=Error.none { let __cleanup_result_58_0: OwnedModule = default<OwnedModule>(); let __cleanup_result_58_1: Error = path_error; { if alive { owner.deinit(); } } { principal.deinit(); } { executable.deinit(); } return __cleanup_result_58_0, __cleanup_result_58_1; } if src.source.len>0xffffffff { let __cleanup_result_59_0: OwnedModule = default<OwnedModule>(); let __cleanup_result_59_1: Error = Error.invalid_artifact; { if alive { owner.deinit(); } } { principal.deinit(); } { executable.deinit(); } return __cleanup_result_59_0, __cleanup_result_59_1; } let own_imports,e=owner.copy(imports); if e!=Error.none { let __cleanup_result_60_0: OwnedModule = default<OwnedModule>(); let __cleanup_result_60_1: Error = e; { if alive { owner.deinit(); } } { principal.deinit(); } { executable.deinit(); } return __cleanup_result_60_0, __cleanup_result_60_1; }
 let adopted=owner.adopt(executable.owner); if adopted!=Error.none { let __cleanup_result_62_0: OwnedModule = default<OwnedModule>(); let __cleanup_result_62_1: Error = adopted; { if alive { owner.deinit(); } } { principal.deinit(); } { executable.deinit(); } return __cleanup_result_62_0, __cleanup_result_62_1; } let adopted_principal=owner.adopt(principal.owner); if adopted_principal!=Error.none { let __cleanup_result_63_0: OwnedModule = default<OwnedModule>(); let __cleanup_result_63_1: Error = adopted_principal; { if alive { owner.deinit(); } } { principal.deinit(); } { executable.deinit(); } return __cleanup_result_63_0, __cleanup_result_63_1; }
 let module=Module {identity:squid_reuse_frozen_dependency::Identity {path,squid_support_goosehash::hash256(src.source),src.source.len as u32,unit==source.prelude_unit},imports:own_imports,implicit_prelude:src.implicit_prelude,source_imports:source_imports,core:executable.value,interface:principal.value,exports:exports,..}; alive=false; let __cleanup_result_64_0: OwnedModule = OwnedModule {module,owner}; let __cleanup_result_64_1: Error = Error.none; { if alive { owner.deinit(); } } { principal.deinit(); } { executable.deinit(); } return __cleanup_result_64_0, __cleanup_result_64_1;
 { if alive { owner.deinit(); } } { principal.deinit(); } { executable.deinit(); } }
fn checkChecked(source: const Project&,checked: const CheckedProject&) -> Error { if source.diagnostics.len!=0||checked.diagnostics.len!=0||source.entry==0||source.entry>source.units.len||checked.modules.len!=source.units.len||source.units.len>0xffffffff { return Error.invalid_artifact; } for module,index in checked.modules { let unit=(index+1) as u32; if source.compiledModule(unit)!=null { continue; } if !module.present||!module.value.valid { return Error.invalid_artifact; } } return Error.none; }
// Freshly lower/freeze every successfully checked nonentry source module.
// The result exclusively owns its storage and uses artifact unit IDs.
type Rejection=squid_support::Option<squid_reuse_dependency_consumer::Diagnostic>;
fn publishOwnedModule(owner:Owner&,modules:Module[:],index:i64,module:OwnedModule&)->Error {
 let canonical_module=squid_reuse_dependency_owned_headers::canonical(module.owner,module.value);
 let error=owner.adopt(module.owner);if error!=Error.none {return error;}
 modules[index]=canonical_module;
 return Error.none;
}
fn freeze(source: const Project&,checked: const CheckedProject&,debits:const squid_reuse_project_check::ModuleDebit[:],rejection:Rejection&) -> OwnedFrozen,Error {
 let checked_error=checkChecked(source,checked); if checked_error!=Error.none { return default<OwnedFrozen>(),checked_error; } var units: u32[>..]=[]; var count: u32=0; for index in source.units.len { if index+1==source.entry { units.push(0); } else { count++; units.push(count); } }
 var owner,error=payload::init(); if error!=Error.none { return default<OwnedFrozen>(),error; } var alive=true;  let symbols,e=copySymbols(owner,source); if e!=Error.none { let __cleanup_result_74_0: OwnedFrozen = default<OwnedFrozen>(); let __cleanup_result_74_1: Error = e; { if alive { owner.deinit(); } } return __cleanup_result_74_0,__cleanup_result_74_1; } let modules,e2=payload::alloc<Module>(owner,count); if e2!=Error.none { let __cleanup_result_75_0: OwnedFrozen = default<OwnedFrozen>(); let __cleanup_result_75_1: Error = e2; { if alive { owner.deinit(); } } return __cleanup_result_75_0,__cleanup_result_75_1; } var initialized=0;
 for id,index in units {
  if id==0 {continue;}
  let source_id=(index+1) as u32;
  let previous .= source.compiledModule(source_id);
  var module: OwnedModule;
  if previous {
   let value,e=copyModule(previous);
   if e!=Error.none {owner.deinit();return default<OwnedFrozen>(),e;}
   module=value;
  } else {
   let value,e=freezeOne(source,checked,source_id,units,rejection);
   if e!=Error.none || rejection.present {owner.deinit();return default<OwnedFrozen>(),e;}
   module=value;
   module.value.resolution_used=debits[index].resolution as u64;
   module.value.associated_used=debits[index].associated as u64;
  }
  let adopted=publishOwnedModule(owner,modules,initialized,module);
  if adopted!=Error.none {module.deinit();owner.deinit();return default<OwnedFrozen>(),adopted;}
  initialized++;
 }
 if source.entry!=source.units.len { for &module in modules { let error=relocateModule(owner,module,units,false); if error!=Error.none { let __cleanup_result_80_0: OwnedFrozen = default<OwnedFrozen>(); let __cleanup_result_80_1: Error = error; { if alive { owner.deinit(); } } return __cleanup_result_80_0,__cleanup_result_80_1; } } }
 let value=Frozen {symbols,modules}; let e=validate(value); if e!=Error.none { owner.deinit(); return default<OwnedFrozen>(),e; } let source_error=validateSources(value,source); if source_error!=Error.none { owner.deinit(); return default<OwnedFrozen>(),source_error; }
 return OwnedFrozen {value,owner},Error.none;
}
fn copySymbols(owner: Owner&,source: const Project&) -> squid_reuse_frozen_dependency::Symbol[:],Error { let symbols,error=payload::alloc<squid_reuse_frozen_dependency::Symbol>(owner,source.symbols.entries.len+1); if error!=Error.none { return default<squid_reuse_frozen_dependency::Symbol[:]>(),error; } for &symbol in symbols { symbol=squid_reuse_frozen_dependency::Symbol {default<u8[:]>()}; } for index in source.symbols.entries.len { let text,e=owner.copy(source.symbols.get((index+1) as u32)); if e!=Error.none { return default<squid_reuse_frozen_dependency::Symbol[:]>(),e; } symbols[index+1]=squid_reuse_frozen_dependency::Symbol {text}; } return symbols,Error.none; }
fn relocateModule(owner: Owner&,module: Module&,units: const u32[:],edges: bool) -> Error { let core=squid_reuse_dependency_relink::moduleUnits(owner,module.core,units); if core!=Error.none { return core; } let interface=squid_reuse_dependency_relink::interfaceUnits(owner,module.interface,units); if interface!=Error.none { return interface; } for &exported in owner.mutable(module.exports) { let target,error=mapped(units,exported.target.unit); if error!=Error.none { return error; } exported.target.unit=target; } if edges { for &target in owner.mutable(module.imports) { let value,error=mapped(units,target); if error!=Error.none { return error; } target=value; } for &request in owner.mutable(module.source_imports) { let target,error=mapped(units,request.target); if error!=Error.none { return error; } request.target=target; } } return Error.none; }
fn absolutePath(path: const u8[:]) -> bool { if path.len == 0 { return false; } if path[0] == '/' { return true; } return path.len >= 3 && ((path[0] >= 'A' && path[0] <= 'Z') || (path[0] >= 'a' && path[0] <= 'z')) && path[1] == ':' && (path[2] == '/' || path[2] == '\\'); }
