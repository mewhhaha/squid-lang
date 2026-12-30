// Import catalogs, aliases and source diagnostics preserve dependency order.
namespace squid_reuse_project_check;
namespace check = squid_check_check;
namespace ast = squid_parse_ast;
namespace opt = squid_support;
import .project_check;
fn require(condition:bool)->Error {if !condition {return Error.invalid_artifact;}return Error.none;}
fn appendCatalog(self_:Engine&,catalogs:check::ImportedCatalog[>..]&,source_catalogs:check::SourceCatalog[>..]&,producer:CatalogModule,name:u32,namespace_:u32,kind:check::ImportedCatalog_kind,index:u32,origin:u32)->Error {
 match producer.owner {
 typed payload=>{catalogs.push(check::ImportedCatalog{ producer:opt::Option<check::LiveProducer>{true,check::liveProducer(payload.value)}, namespace_:namespace_, name:name, kind:kind, index:index, origin:origin, .. });},
 source payload=>{              let __field_order_568_producer: check::DeclarationCatalog = check::declarationCatalog(payload.value); let __field_order_569_declarations: const check::SourceDeclaration[:] = payload.value.declarations; let __field_order_570_name: squid_parse_symbols::Symbol = name; let __field_order_571_namespace_: squid_parse_symbols::Symbol = namespace_; let __field_order_572_kind: check::ImportedCatalog_kind = kind; let __field_order_573_index: u32 = index; let __field_order_574_origin: ast::Id = origin; source_catalogs.push(check::SourceCatalog{ producer: __field_order_568_producer, declarations: __field_order_569_declarations, namespace_: __field_order_571_namespace_, name: __field_order_570_name, kind: __field_order_572_kind, index: __field_order_573_index, origin: __field_order_574_origin, .. });},
 frozen payload=>{       if self_.source_validation {       let __field_order_575_producer: check::DeclarationCatalog = producer.catalog(); let __field_order_576_declarations: const check::SourceDeclaration[:] = self_.compiled_catalogs[payload.value.unit-1].declarations; let __field_order_577_name: squid_parse_symbols::Symbol = name; let __field_order_578_namespace_: squid_parse_symbols::Symbol = namespace_; let __field_order_579_kind: check::ImportedCatalog_kind = kind; let __field_order_580_index: u32 = index; let __field_order_581_origin: ast::Id = origin; source_catalogs.push(check::SourceCatalog{ producer: __field_order_575_producer, declarations: __field_order_576_declarations, namespace_: __field_order_578_namespace_, name: __field_order_577_name, kind: __field_order_579_kind, index: __field_order_580_index, origin: __field_order_581_origin, .. });}else {catalogs.push(check::ImportedCatalog{ frozen:opt::Option<check::FrozenProducer>{true,check::frozenProducer(payload.value,producer.summaries)}, namespace_:namespace_, name:name, kind:kind, index:index, origin:origin, .. });}},
 inactive=>{return Error.invalid_artifact;},
 }return Error.none;
}
fn importExport(self_:Engine&,imports:check::ImportedBinding[>..]&,headers:check::SourceHeader[>..]&,catalogs:check::ImportedCatalog[>..]&,source_catalogs:check::SourceCatalog[>..]&,producer:CatalogModule,exported:Export,name:u32,namespace_:u32,origin:u32)->Error {
 if exported.kind==squid_reuse_frozen_dependency::ExportKind.value {var local_name=name;var member:u32=0;if namespace_!=0 {local_name=0;member=name;}if self_.source_validation {var imported=self_.headerImport(exported.target,origin);imported.name=local_name;imported.namespace_=namespace_;imported.member=member;headers.push(imported);}else {imports.push(check::ImportedBinding{target:exported.target,origin:origin,name:local_name,namespace_:namespace_,member:member,..});}return Error.none;}
 var kind=check::ImportedCatalog_kind.nominal;match exported.kind {nominal=>{},constructor=>{kind=check::ImportedCatalog_kind.constructor;},effect_family=>{kind=check::ImportedCatalog_kind.effect_family;},contract=>{kind=check::ImportedCatalog_kind.contract;},implementation=>{kind=check::ImportedCatalog_kind.implementation;},value=>{abort("value import uses the binding path");}}
 return self_.appendCatalog(catalogs,source_catalogs,producer,name,namespace_,kind,exported.catalog,origin);
}
fn appendDiagnostics(self_:Engine&,unit:u32,diagnostics:const check::Diagnostic[:])->Error {
 let already_starved=self_.budget_issue>=0;
 for source in diagnostics {
 // Without shared work left, every later module that needs some fails here.
 // The first report counts them.
 if self_.budget_issue>=0 && source.shared_associated_budget {if already_starved {self_.budget_blocked=true;}continue;}
 var origin=unit;if source.origin_unit!=0 {origin=source.origin_unit;}var item=Diagnostic{unit:origin,span:source.span,code:Code.semantic,semantic:opt::some(source.code),type_application:source.type_application,symbol:source.symbol,implicit_type_witness:source.implicit_type_witness,source_terminator:source.source_terminator,numeric_literal:source.numeric_literal,contexts:source.contexts,context_len:source.context_len, ..};
 if source.purity.present {var witness=source.purity.value;if witness.operation_name.present {witness.operation_name=opt::some<const u8[:]>(copyOwned(witness.operation_name.value));}item.purity=opt::Option<check::PurityWitness>{true,witness};}
 if source.detail.present {item.detail=opt::some<const u8[:]>(copyOwned(source.detail.value));}
 if source.case_completion.present {
  let completion=source.case_completion.value;
  item.case_completion=opt::some(check::caseCompletionWithPatterns(completion,copyOwned(completion.patterns)));
 }
 if source.hole.present {let hole,error=source.hole.value.clone();if error!=Error.none {item.deinit();return error;}item.hole=opt::Option<squid_reuse_hole_diagnostics::Snapshot>{true,hole};}
 if source.explanation.present {let explanation,error=source.explanation.value.clone();if error!=Error.none {item.deinit();return error;}item.explanation=opt::Option<squid_reuse_dispatch_explanation::Explanation>{true,explanation};}
 let error=self_.diagnostics.push(item);if error!=Error.none {item.deinit();return error;}
 if self_.budget_issue<0 && source.shared_associated_budget && source.detail.present {
  self_.budget_issue=self_.diagnostics.items.len-1;
 }
 }return Error.none;
}
fn noteBudgetUnit(self_:Engine&,unit:u32,before:i64,had_budget_issue:bool) {
 if self_.budget_blocked && self_.diagnostics.items.len==before {self_.markBudgetUnit(unit);}
 else if !had_budget_issue && self_.budget_issue>=0 && self_.diagnostics.items.len==before+1 {self_.markBudgetUnit(unit);}
}
fn reportBlockedModules(self_:Engine&) {
 if self_.budget_modules==0 || self_.budget_issue<0 {return;}
 var item=self_.diagnostics.items[self_.budget_issue];
 if !item.detail.present {self_.budget_modules=0;return;}
 let old=item.detail.value;
 let plural=if self_.budget_modules==1 {" later module was"} else {" later modules were"};
 item.detail=opt::some<const u8[:]>(copyOwned(str(old,". ",self_.budget_modules,plural," left unchecked")));
 releaseOwned(old);
 self_.diagnostics.items[self_.budget_issue]=canonicalOwnedDiagnostic(item);
 self_.budget_modules=0;
}
fn moduleExports<D>(self_:Engine&,unit:u32,catalog:check::DeclarationCatalog,declarations:const D[:],diagnostics:const check::Diagnostic[:],forwarded:const Export[:])->Export[:],Error {
 let error=self_.appendDiagnostics(unit,diagnostics);
 if error!=Error.none {return default<Export[:]>(),error;}
 return exportedDeclarations(unit,catalog,declarations,forwarded),Error.none;
}
fn exportedDeclarations<D>(unit:u32,catalog:check::DeclarationCatalog,declarations:const D[:],forwarded:const Export[:])->Export[:] {
 var exports:Export[>..<]=[];for binding,index in declarations {if binding.kind!=squid_reuse_principal_interface::Kind.global || binding.private {continue;}exports.push(Export{name:binding.name,target:ExternalTarget{unit,index as u32, ..}, ..});}
 for nominal,index in catalog.nominals {if index!=0 && nominal.identity.unit==unit && !nominal.private {exports.push(Export{nominal.name,ExternalTarget{unit,0, ..},squid_reuse_frozen_dependency::ExportKind.nominal,index as u32, ..});}}
 for constructor,index in catalog.constructors {if index!=0 && constructor.identity.unit==unit && !constructor.private {exports.push(Export{constructor.name,ExternalTarget{unit,0, ..},squid_reuse_frozen_dependency::ExportKind.constructor,index as u32, ..});}}
 for family,index in catalog.effect_families {if index!=0 && family.identity.unit==unit && !family.private {exports.push(Export{family.name,ExternalTarget{unit,0, ..},squid_reuse_frozen_dependency::ExportKind.effect_family,index as u32, ..});}}
 for contract,index in catalog.contracts {if contract.identity.unit==unit && !contract.private {exports.push(Export{contract.name,ExternalTarget{unit,0, ..},squid_reuse_frozen_dependency::ExportKind.contract,index as u32, ..});}}
 for implementation,index in catalog.implementations {if implementation.identity.unit==unit && !implementation.private {exports.push(Export{implementation.name,ExternalTarget{unit,0, ..},squid_reuse_frozen_dependency::ExportKind.implementation,index as u32, ..});}}
 exports.append(forwarded);return copyOwned(exports[..]);
}
fn checkModule(self_:Engine&,unit:u32)->Error {let source=self_.source.unit(unit);squid_phase_profile::traceModule(unit,self_.source.symbols.get(source.filename),source.source.len);let region=squid_phase_profile::region("check.module",unit,0,source.source.len as u32);let error=checkModuleBody(self_,unit);region.exit();return error;}
fn checkModuleBody(self_:Engine&,unit:u32,options_core:const squid_check_core::Module?=null,skip_root:const bool[:]=default<const bool[:]>(),selective:check::Checked?=null)->Error {
 self_.budget_blocked=false;
 let error=checkModuleSource(self_,unit,options_core,skip_root,selective);
 if self_.budget_blocked {self_.budget_modules+=1;}
 return error;
}
fn checkModuleSource(self_:Engine&,unit:u32,options_core:const squid_check_core::Module?,skip_root:const bool[:],selective:check::Checked?)->Error {
 let before=self_.diagnostics.items.len;let had_budget_issue=self_.budget_issue>=0;let source=self_.source.unit(unit);let tree:const ast::Tree& =source.tree;
 var namespaces:NamespaceImport[>..]=[];
 var occupied=dictionary<u32,bool>{};var occupied_ctors=dictionary<u32,bool>{};var forwarded:Export[>..]=[];var imports:check::ImportedBinding[>..]=[];var headers:check::SourceHeader[>..]=[];var catalogs:check::ImportedCatalog[>..]=[];var source_catalogs:check::SourceCatalog[>..]=[];
 for root in tree.roots.items {let node=tree.node(root);if node.tag==ast::tag_value_decl || node.tag==ast::tag_entry_kernel_decl || node.tag==ast::tag_entry_process_decl || node.tag==ast::tag_data_decl || node.tag==ast::tag_type_alias_decl || node.tag==ast::tag_contract_decl || node.tag==ast::tag_implementation_decl || node.tag==ast::tag_effect_type_decl || node.tag==ast::tag_effect_decl {occupied.insert(node.a,true);}if node.tag==ast::tag_data_decl {let constructor_count=tree.children(node.b).len;for index in 0..constructor_count {let constructor=tree.children(node.b)[index];let name=tree.node(constructor).a;occupied_ctors.insert(name,true);}}
 if ((node.tag==ast::tag_value_decl && tree.value_decl(root).exported) || node.tag==ast::tag_entry_kernel_decl || node.tag==ast::tag_entry_process_decl) && unit!=self_.source.entry {{ let propagated_error = self_.diagnostic(unit,tree.span(root),Code.entry_module); if propagated_error != Error.none { return propagated_error; } }}}
 for imported in self_.source.unitImports(unit) {
 let info=tree.import_decl(imported.declaration.node);let forwarding=tree.node(imported.declaration.node).tag==ast::tag_export_decl;
 if info.namespace_!=0 {let present=occupied.contains(info.namespace_) || occupied_ctors.contains(info.namespace_);if !present {occupied.insert(info.namespace_,true);}if present {{ let propagated_error = self_.diagnostic(unit,info.namespace_span,Code.duplicate_name); if propagated_error != Error.none { return propagated_error; } }continue;}}
 let found=self_.catalogModule(imported.target);if !found.present || !found.value.valid {if self_.isBudgetBlocked(imported.target) {self_.budget_blocked=true;continue;}{ let propagated_error = self_.diagnostic(unit,imported.span,Code.dependency_failed); if propagated_error != Error.none { return propagated_error; } }continue;}let producer=found.value;
 { let propagated_error = self_.appendCatalog(catalogs,source_catalogs,producer,0,0,check::ImportedCatalog_kind.catalog,0,imported.declaration.node); if propagated_error != Error.none { return propagated_error; } }
 if info.namespace_!=0 {
  let values .= producer.values;
  let indexed=values!=null && values.slots.len!=0;
  if values && indexed {namespaces.push(NamespaceImport{info.namespace_,imported.declaration.node,imports.len,values});}
  for exported in producer.exports {
   if indexed && exported.kind==squid_reuse_frozen_dependency::ExportKind.value {continue;}
   var original=producer;if exported.kind!=squid_reuse_frozen_dependency::ExportKind.value && exported.target.unit!=0 && exported.target.unit!=imported.target {let current=self_.catalogModule(exported.target.unit);if !current.present {return Error.invalid_artifact;}original=current.value;}{ let propagated_error = self_.importExport(imports,headers,catalogs,source_catalogs,original,exported,exported.name,info.namespace_,imported.declaration.node); if propagated_error != Error.none { return propagated_error; } }}}
 else {let binding_count=tree.list(info.bindings).len;
 var export_heads=dictionary<u32,i64>{};var export_next:i64[>..]=[];
 let indexed_exports=!forwarding && binding_count>=4 && producer.exports.len>=16;
 if indexed_exports {
  export_next.resize(producer.exports.len,-1);
  var ei=producer.exports.len;
  while ei>0 {
   ei-=1;
   let ename=producer.exports[ei].name;
   let prev .= export_heads.get(ename);
   if prev {export_next[ei]=prev;}
   export_heads.insert(ename,ei);
  }
 }
 for binding_ordinal in 0..binding_count {let binding=tree.list(info.bindings)[binding_ordinal];let alias=tree.import_binding(binding);let present=occupied.contains(alias.alias) || occupied_ctors.contains(alias.alias);if !present {occupied.insert(alias.alias,true);}if present {{ let propagated_error = self_.diagnostic(unit,tree.span(binding),Code.duplicate_name); if propagated_error != Error.none { return propagated_error; } }continue;}var found=false;
 if indexed_exports {
  let head .= export_heads.get(alias.name);
  if head {
   var ei:i64=head;
   while ei>=0 {
    let exported=producer.exports[ei];
    found=true;var original=producer;if exported.kind!=squid_reuse_frozen_dependency::ExportKind.value && exported.target.unit!=0 && exported.target.unit!=imported.target {let current=self_.catalogModule(exported.target.unit);if !current.present {return Error.invalid_artifact;}original=current.value;}
    { let propagated_error = self_.importExport(imports,headers,catalogs,source_catalogs,original,exported,alias.alias,0,binding); if propagated_error != Error.none { return propagated_error; } }
    ei=export_next[ei];
   }
  }
 } else {
  for exported in producer.exports {if forwarding {if self_.resolution_remaining==0 {{ let propagated_error = self_.diagnostic(unit,tree.span(binding),Code.resolution_budget); if propagated_error != Error.none { return propagated_error; } }break;}self_.resolution_remaining-=1;}if exported.name!=alias.name {continue;}found=true;var original=producer;if exported.kind!=squid_reuse_frozen_dependency::ExportKind.value && exported.target.unit!=0 && exported.target.unit!=imported.target {let current=self_.catalogModule(exported.target.unit);if !current.present {return Error.invalid_artifact;}original=current.value;}
  { let propagated_error = self_.importExport(imports,headers,catalogs,source_catalogs,original,exported,alias.alias,0,binding); if propagated_error != Error.none { return propagated_error; } }if forwarding {var public=exported;public.name=alias.alias;forwarded.push(public);}}
 }
 if !found {{ let propagated_error = self_.diagnostic(unit,tree.span(binding),Code.unknown_export); if propagated_error != Error.none { return propagated_error; } }continue;}
 }}
 }
 if source.implicit_prelude {
 let prelude=self_.source.prelude_unit;let found=self_.catalogModule(prelude);if !found.present || !found.value.valid {if self_.isBudgetBlocked(prelude) {self_.budget_blocked=true;}else { let propagated_error = self_.diagnostic(unit,Span{0,0, ..},Code.dependency_failed); if propagated_error != Error.none { return propagated_error; } }}
 else {let producer=found.value;{ let propagated_error = self_.appendCatalog(catalogs,source_catalogs,producer,0,0,check::ImportedCatalog_kind.catalog,0,0); if propagated_error != Error.none { return propagated_error; } }
 // Generated producer references must keep the defining identity even
 // when a module binds its own Step type, constructor or control helpers.
 let step,_=self_.source.symbols.lookup("Step");
 let more,_=self_.source.symbols.lookup("continue_with");
 let stop,_=self_.source.symbols.lookup("stop_with");
 for exported in producer.exports {
  if exported.name==step || exported.name==more || exported.name==stop {
   let internal=if exported.name==step {"Step$prelude"} else if exported.name==more {"continue_with$prelude"} else {"stop_with$prelude"};
   let alias,present=self_.source.symbols.lookup(internal);
   if present {
    let err=self_.importExport(imports,headers,catalogs,source_catalogs,producer,exported,alias,0,0);
    if err!=Error.none {return err;}
   }
  }
 }
 let values .= producer.values;
 if values && values.direct {
  namespaces.push(NamespaceImport{0,0,imports.len,values});
 }
 for exported in producer.exports {if exported.kind==squid_reuse_frozen_dependency::ExportKind.constructor {if occupied_ctors.contains(exported.name) || occupied.contains(exported.name) {continue;}} else {if occupied.contains(exported.name) {continue;}}{ let propagated_error = self_.importExport(imports,headers,catalogs,source_catalogs,producer,exported,exported.name,0,0); if propagated_error != Error.none { return propagated_error; } }}
 }}
 if self_.budget_blocked {
  if self_.diagnostics.items.len==before {self_.markBudgetUnit(unit);}
  return Error.none;
 }
 if self_.prepare_names {return check::prepareGeneratedNames(self_.source.symbols,tree,catalogs[..]);}
 var ready:u8[>..]=[];
 var saved_ready:u8[>..]=[];
 var batch=DeclarationBatch{0,0xffffffff,forwarded[..],ready,saved_ready,..};
 var context=BodyNameContext{engine:self_,namespaces:namespaces[..],..};
 if self_.persistent_cache!=0 && options_core==null && selective==null && !self_.source_validation {
  let shared=self_.persistentCache().shared;
  // Publish headers immediately for heavy producers or when the fully-ready
  // queue is running low; publish value batches on demand (plus 40% checkpoint).
  if shared!=0 && tree.nodes.len>=250 && squid_native::persist_consumers(shared,unit)>=1 {
   batch.shared=shared;
   if tree.nodes.len>=3500 {
    batch.after=(source.source.len*2/5) as u32;
   }
   context.batch .= batch;
  }
 }
 let prelude_unit=self_.source.prelude_unit;
 var options=check::ModuleOptions{
  purity_origins:moduleOrigins(self_.source),builtin_catalog:unit==prelude_unit,
  is_std:unit==prelude_unit || source.is_std,prelude_unit:prelude_unit,
  associated_remaining:self_.associated_remaining,
  producer_capabilities:opt::some(check::ProducerCapabilities{context:context,interface:true,..}),
  producer_storage:opt::some(check::ProducerStorage{context:context,..}),..
 };
 match self_.editor {none=>{},query payload=>{options.max_inference_transitions=opt::some(payload.value.budget.remaining);if payload.value.unit==unit {options.editor=opt::some(payload.value.marker);}}}
 if self_.source_validation {
 let value,error=check::validateModuleSource(tree,self_.source.symbols,headers[..],source_catalogs[..],unit,options);{ let propagated_error = error; if propagated_error != Error.none { return propagated_error; } }var validation=value;
 if check::hasNumericFailure(tree) && validation.diagnostics.len==0 {validation.deinit();return Error.numeric_validation_incomplete;}
 let exports,error=self_.moduleExports(unit,check::declarationCatalog(validation),validation.declarations,validation.diagnostics,forwarded[..]);if error!=Error.none {validation.deinit();return error;}self_.noteBudgetUnit(unit,before,had_budget_issue);self_.source_modules[unit-1]=opt::Option<SourceModule>{true,SourceModule{validation,exports,self_.diagnostics.items.len==before && !self_.budget_blocked, ..}};return Error.none;
 }
 options.retained_core .= options_core;
 options.skip_root=skip_root;
 let value,error=check::checkModuleWithOptions(tree,self_.source.symbols,imports[..],catalogs[..],unit,options);{ let propagated_error = error; if propagated_error != Error.none { return propagated_error; } }var checked=value;
 let output .= selective;
 if output {
  if checked.diagnostics.len!=0 || checked.initializer_rejected {checked.deinit();return Error.invalid_artifact;}
  output=check::canonicalOwnedChecked(checked);
  return Error.none;
 }
 accountEditorBudget(self_.editor,checked.counters.inference_steps as i64,checked.initializer_rejected,checked.diagnostics);
 if checked.initializer_rejected {let error=self_.appendDiagnostics(unit,checked.diagnostics);self_.noteBudgetUnit(unit,before,had_budget_issue);checked.deinit();return error;}
 let exports,error=self_.moduleExports(unit,check::declarationCatalog(checked),checked.bindings,checked.diagnostics,forwarded[..]);if error!=Error.none {checked.deinit();return error;}
 self_.noteBudgetUnit(unit,before,had_budget_issue);
 if batch.sent && !batch.confirm(self_.source.prelude_unit,tree,checked,exports) {
  checked.deinit();
  releaseOwned(exports);
  return Error.invalid_artifact;
 }
 publishModule(self_.result,unit,Module{checked,exports,self_.diagnostics.items.len==before && !self_.budget_blocked, ..});
 if unit<=self_.typed_values.len && self_.diagnostics.items.len==before && !self_.budget_blocked {
  releaseOwned(self_.typed_values[unit-1].slots);
  self_.typed_values[unit-1]=indexValues(unit,canonicalExports(self_.result.modules[unit-1].value.exports));
 }
 if unit==self_.source.prelude_unit && self_.prelude_methods_slot==0 {self_.populateSerialPreludeMethods();}
 self_.result.body_elaborations+=checked.body_elaborations;self_.result.imported_schemes+=checked.imported_schemes;self_.result.normalization.merge(checked.types.normalization);return Error.none;
}

// The invocation borrows the caller's shared budget; no writeback or owned prefix is needed.
fn accountEditorBudget(editor:Editor,steps:i64,initializer_rejected:bool,diagnostics:const check::Diagnostic[:]) {
 match editor {query payload=>{let budget .= payload.value.budget;let ignored=budget.spend(steps);if initializer_rejected {budget.exhausted=true;}for issue in diagnostics {if issue.code==check::Code.inference_budget {budget.remaining=0;budget.exhausted=true;}}},none=>{}}
}
