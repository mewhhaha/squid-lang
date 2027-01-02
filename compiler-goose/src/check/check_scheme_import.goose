// Immutable principal relocation never imports caller inference authority.
namespace squid_check_check_scheme_import;
namespace effects = squid_check_effects;
namespace types = squid_check_types;
namespace err = squid_error;
namespace ast = squid_parse_ast;
namespace buffers = squid_support_pooled_buffer;
import check.effects;
import check.frozen_types;
import check.types;
import parse.ast;
import support.error;
import support.option;
import support.pooled_buffer;

type Error = err::Error;
type Id = types::Id;
type Identity = types::NominalIdentity;
type List = types::List;
type Tag = types::Tag;
// Fixed-size descriptors grow only after each child succeeds; the pools hold scalars.
type IdBuffer=buffers::Buffer<Id>;
type FieldBuffer=buffers::Buffer<types::Field>;
reusable[] var import_ids:Id[>..];
reusable[] var import_fields:types::Field[>..];
fn push(values:IdBuffer&,value:Id)->Error {return buffers::push(values,value,import_ids);}
fn deinit(values:IdBuffer&) {buffers::deinit(values,import_ids);}
fn push(values:FieldBuffer&,value:types::Field)->Error {return buffers::push(values,value,import_fields);}
fn deinit(values:FieldBuffer&) {buffers::deinit(values,import_fields);}
recursive fn copyIds(self_:Copier&,source:const Id[:],depth:i64,values:IdBuffer&)->Error {
 if depth==0 {
  for child in source {let value,error=copy(self_,child,0);if error!=Error.none {return error;}let error=push(values,value);if error!=Error.none {return error;}}
 } else {
  for child in source {let value,error=copyDepth(self_,child,depth);if error!=Error.none {return error;}let error=push(values,value);if error!=Error.none {return error;}}
 }
 return Error.none;
}
struct Tables { private_scopes: WordMap&, mapping: WordMap&, row_variables: WordMap&, rows: WordMap&, labels: WordMap& }
struct Copier {
    private_namespace: u32 = 0, private_qualifications: const ast::Span[:] = default<const ast::Span[:]>(), private_unit: u32 = 0,
    private_nodes: const ast::Id[:] = default<const ast::Id[:]>(), private_bindings: const u32[:] = default<const u32[:]>(), private_tree: const ast::Tree? = null,
    private_scopes: WordMap&, operation_mapping: const IdentityMap? = null,
    field_mapping: const u32[:] = default<const u32[:]>(), has_field_mapping: bool = false, nominal_mapping: const IdentityMap? = null,
    fresh_variables: bool = false, fresh_rows: bool = false, source: squid_check_frozen_types::Source, destination: types::Store,
    associated: bool = false, mapping: WordMap&, row_variables: WordMap&, rows: WordMap&, labels: WordMap&,
}
fn init(source: squid_check_frozen_types::Source, destination: types::Store&, tables: Tables) -> Copier { return Copier { private_scopes: tables.private_scopes, source: source, destination: destination, mapping: tables.mapping, row_variables: tables.row_variables, rows: tables.rows, labels: tables.labels , ..}; }
fn reset(self_: Copier&) { self_.private_scopes.clear(); self_.mapping.clear(); self_.row_variables.clear(); self_.rows.clear(); self_.labels.clear(); }
fn deinit(self_: Copier&) { self_.private_scopes.deinit(); self_.mapping.deinit(); self_.row_variables.deinit(); self_.rows.deinit(); self_.labels.deinit(); }
fn copyPhysical(self_: Copier&, identity: Identity) -> Identity, Error {
    if self_.private_namespace == 0 || identity.unit != self_.private_namespace || identity.decl == 0 || identity.decl > self_.private_nodes.len { return Identity {..}, Error.type_limit; }
    return Identity { self_.private_unit, self_.private_nodes[identity.decl - 1] , ..}, Error.none;
}
fn copyVersion(self_: Copier&, node: types::Node) -> Id, Error {
    if self_.private_namespace == 0 { return self_.destination.instanceVersion(Identity { node.a, node.b , ..}, node.c); }
    if (node.a & 0x7fffffff) != self_.private_namespace || node.b == 0 { return 0, Error.type_limit; } var declaration: u32 = 0;
    if node.a & 0x80000000 != 0 { if node.b > self_.private_bindings.len { return 0, Error.type_limit; } declaration = self_.private_bindings[node.b - 1]; }
    else { if node.b > self_.private_nodes.len { return 0, Error.type_limit; } { let optional_binding_60 .= self_.private_tree; if optional_binding_60 { let tree .= optional_binding_60; let end = tree.span(self_.private_nodes[node.b - 1]).end; if end == 0xffffffff { return 0, Error.type_limit; } declaration = end + 1;  } else { return 0, Error.type_limit; } } }
    return self_.destination.instanceVersion(Identity { self_.private_unit, declaration , ..}, node.c);
}
fn copyScope(self_: Copier&, source: u32) -> u32, Error {
    if self_.private_namespace == 0 || source == 0 { return 0, Error.type_limit; } { let scalar_lookup_1 .= self_.private_scopes.get(source); if scalar_lookup_1 {let optional_binding_59:u32=scalar_lookup_1; let known .= optional_binding_59; return known, Error.none;  } }
    let fresh, error = self_.destination.rigidScope(); if error != Error.none { return 0, error; } self_.private_scopes.insert(source, fresh); return fresh, Error.none;
}
fn rowVariable(self_: Copier&, source: u32) -> effects::Id, Error {
    { let scalar_lookup_2 .= self_.row_variables.get(source); if scalar_lookup_2 {let optional_binding_58:u32=scalar_lookup_2; let known .= optional_binding_58; return known, Error.none;  } } let fresh, error = self_.destination.freshEffects(); if error != Error.none { return 0, error; } self_.row_variables.insert(source, fresh); return fresh, Error.none;
}
fn variableOf(self_: Copier&, row: effects::Id) -> u32, Error { match self_.destination.effects.node(row).tail { variable match_payload_26 => { let value = match_payload_26.value;  return value, Error.none; }, _ => { return 0, Error.type_limit; }, } }
recursive fn relocatedRows(self_:Copier&,source:const u32[:])->List,Error {
 if source.len==0 { return List{self_.destination.extra.len as u32, 0}, Error.none; }
 if source.len<=8 {
  var buf: Id[8] = [0; 8];
  for old, i in source {
   let formal = types::rowKeyFormal(old);
   if formal.present {
    let copied, error = copy(self_, formal.value, 0); if error != Error.none { return List{..}, error; }
    let key, error = types::formalRowKey(copied); if error != Error.none { return List{..}, error; }
    buf[i] = key; continue;
   }
   let fresh, error = rowVariable(self_, old); if error != Error.none { return List{..}, error; }
   let variable, error = variableOf(self_, fresh); if error != Error.none { return List{..}, error; }
   buf[i] = variable;
  }
  return self_.destination.saveList(buf[..source.len]);
 }
 var rows=IdBuffer{..};let result,error=relocatedRowsBody(self_,source,rows);deinit(rows);return result,error;
}
recursive fn relocatedRowsBody(self_:Copier&,source:const u32[:],rows:IdBuffer&)->List,Error {
    for old in source { let formal = types::rowKeyFormal(old);
        if formal.present { let copied, error = copy(self_, formal.value, 0); if error != Error.none { return List {..}, error; } let key, error = types::formalRowKey(copied); if error != Error.none { return List {..}, error; } let error=push(rows,key);if error!=Error.none {return List{..},error;} continue; }
        let fresh, error = rowVariable(self_, old); if error != Error.none { return List {..}, error; } let variable, error = variableOf(self_, fresh); if error != Error.none { return List {..}, error; } let error=push(rows,variable);if error!=Error.none {return List{..},error;}
    } return self_.destination.saveList(rows.items);
}
fn quantifiedRows(self_:Copier&,values:List)->List,Error {
 let src = self_.source.list(values);
 if src.len==0 { return List{self_.destination.extra.len as u32, 0}, Error.none; }
 if src.len<=8 {
  var buf: Id[8] = [0; 8];
  for index, i in src {
   let fresh, error = self_.destination.freshEffects(); if error != Error.none { return List{..}, error; }
   self_.row_variables.insert(index, fresh);
   let variable, error = variableOf(self_, fresh); if error != Error.none { return List{..}, error; }
   buf[i] = variable;
  }
  return self_.destination.saveList(buf[..src.len]);
 }
 var variables=IdBuffer{..};let result,error=quantifiedRowsBody(self_,values,variables);deinit(variables);return result,error;
}
fn quantifiedRowsBody(self_:Copier&,values:List,variables:IdBuffer&)->List,Error {
    for index in self_.source.list(values) { let fresh, error = self_.destination.freshEffects(); if error != Error.none { return List {..}, error; } self_.row_variables.insert(index, fresh); let variable, error = variableOf(self_, fresh); if error != Error.none { return List {..}, error; } let error=push(variables,variable);if error!=Error.none {return List{..},error;} } return self_.destination.saveList(variables.items);
}
recursive fn copyGenerative(self_:Copier&,source:List)->List,Error {
 if source.len>32 || source.len%2!=0 {return List{..},Error.type_limit;}
 if source.len==0 { return List{self_.destination.extra.len as u32, 0}, Error.none; }
 if source.len<=8 {
  var buf: Id[8] = [0; 8];
  for child, i in self_.source.list(source) {
   let value, error = copy(self_, child, 0); if error != Error.none { return List{..}, error; }
   buf[i] = value;
  }
  return self_.destination.saveList(buf[..source.len]);
 }
 var roots=IdBuffer{..};let result,error=copyGenerativeBody(self_,source,roots);deinit(roots);return result,error;
}
recursive fn copyGenerativeBody(self_:Copier&,source:List,roots:IdBuffer&)->List,Error {
 let error=copyIds(self_,self_.source.list(source),0,roots);if error!=Error.none {return List{..},error;}return self_.destination.saveList(roots.items);
}
recursive fn copyLabel(self_:Copier&,label:effects::Label,depth:i64)->effects::Label,Error {
    if depth >= 1024 || label == 0 || label >= self_.source.operationCount() { return 0, Error.type_limit; }
    if label == types::foreign_operation {
        if self_.associated { let error = self_.destination.chargeProjection(); if error != Error.none { return 0, error; } }
        return types::foreign_operation, Error.none;
    }
    { let scalar_lookup_3 .= self_.labels.get(label); if scalar_lookup_3 {let optional_binding_57:u32=scalar_lookup_3; let known .= optional_binding_57; return known, Error.none;  } }
    if self_.associated { let error = self_.destination.chargeProjection(); if error != Error.none { return 0, error; } }
    let operation=self_.source.operation(label);
    let src_args = self_.source.list(operation.arguments);
    if src_args.len <= 8 {
        var abuf: Id[8] = [0; 8];
        for child, i in src_args {
            if !self_.associated && child <= types::never { abuf[i] = child; continue; }
            let value, error = copyDepth(self_, child, depth + 1);
            if error != Error.none { return 0, error; }
            abuf[i] = value;
        }
        return copyLabelFinish(self_, label, operation, depth, abuf[..src_args.len]);
    }
    var args=IdBuffer{..};
    let result,error=copyLabelBody(self_,label,operation,depth,args);deinit(args);return result,error;
}
recursive fn copyLabelFinish(self_:Copier&,label:effects::Label,operation:types::Operation,depth:i64,args:const Id[:])->effects::Label,Error {
    var instance = operation.instance; if instance.unit != 0 && self_.private_namespace != 0 { let copied, error = copyPhysical(self_, instance); if error != Error.none { return 0, error; } instance = copied; }
    else if instance.unit == 0 && instance.decl != 0 { let copied, error = copyDepth(self_, instance.decl, depth + 1); if error != Error.none { return 0, error; } instance.decl = copied; }
    var identity = operation.identity; { let optional_binding_56 .= self_.operation_mapping; if optional_binding_56 { let mapping .= optional_binding_56; if label != types::foreign_operation { { let optional_binding_55 .= mapping.get(identity); if optional_binding_55 { let copied .= optional_binding_55; identity = copied;  } else { return 0, Error.type_limit; } } }  } }
    let result, error = self_.destination.internScopedOperation(identity, instance, args); if error != Error.none { return 0, error; } self_.labels.insert(label, result); return result, Error.none;
}
recursive fn copyLabelBody(self_:Copier&,label:effects::Label,operation:types::Operation,depth:i64,args:IdBuffer&)->effects::Label,Error {
    let error=copyIds(self_,self_.source.list(operation.arguments),depth+1,args);if error!=Error.none {return 0,error;}
    return copyLabelFinish(self_, label, operation, depth, args.items);
}
recursive fn copyRow(self_:Copier&,source_row:effects::Id,depth:i64)->effects::Id,Error {
    if depth >= 1024 { return 0, Error.type_limit; } if source_row == 0 { return 0, Error.none; } { let scalar_lookup_4 .= self_.rows.get(source_row); if scalar_lookup_4 {let optional_binding_54:u32=scalar_lookup_4; let known .= optional_binding_54; return known, Error.none;  } }
    if self_.associated { let error = self_.destination.chargeProjection(); if error != Error.none { return 0, error; } }
    let row=self_.source.row(source_row);
    if row.labels.len == 0 {
        match row.tail {
            closed => { self_.rows.insert(source_row, 0); return 0, Error.none; },
            variable v => {
                var mapped = squid_support::none<u32>();
                { let sl .= self_.row_variables.get(v.value); if sl { let known: u32 = sl; mapped = squid_support::some<u32>(known); } }
                if !mapped.present && self_.fresh_rows {
                    let fresh, error = self_.destination.freshEffects(); if error != Error.none { return 0, error; }
                    self_.row_variables.insert(v.value, fresh); mapped = squid_support::some(fresh);
                }
                if !mapped.present { return 0, Error.type_limit; }
                let replacement = self_.destination.effects.node(mapped.value);
                if replacement.labels.len == 0 && replacement.cursor == 0 {
                    self_.rows.insert(source_row, mapped.value);
                    return mapped.value, Error.none;
                }
            },
            _ => {},
        }
    }
    var labels=IdBuffer{..};
    let result,error=copyRowBody(self_,source_row,row,depth,labels);deinit(labels);return result,error;
}
recursive fn copyRowBody(self_:Copier&,source_row:effects::Id,row:effects::Row,depth:i64,labels:IdBuffer&)->effects::Id,Error {
    for label in self_.source.rowLabels(row.labels) { let copied, error = copyLabel(self_, label, depth + 1); if error != Error.none { return 0, error; } let error=push(labels,copied);if error!=Error.none {return 0,error;} }
    var tail = effects::Tail.closed;
    match row.tail {
        closed => {},
        parameter match_payload_23 => { let value = match_payload_23.value;  tail = effects::Tail.parameter { value , ..}; },
        formal match_payload_24 => { let value = match_payload_24.value;  let copied, error = copyDepth(self_, value, depth + 1); if error != Error.none { return 0, error; } tail = effects::Tail.formal { copied , ..}; },
        variable match_payload_25 => { let value = match_payload_25.value;
            var mapped = squid_support::none<u32>(); { let scalar_lookup_5 .= self_.row_variables.get(value); if scalar_lookup_5 {let optional_binding_53:u32=scalar_lookup_5; let known .= optional_binding_53; mapped = squid_support::some<u32>(known);  } }
            if !mapped.present && self_.fresh_rows { let fresh, error = self_.destination.freshEffects(); if error != Error.none { return 0, error; } self_.row_variables.insert(value, fresh); mapped = squid_support::some(fresh); }
            if !mapped.present { return 0, Error.type_limit; } let replacement = self_.destination.effects.node(mapped.value);
            for label in self_.destination.effects.list(replacement.labels) {
                if self_.associated { let error = self_.destination.chargeProjection(); if error != Error.none { return 0, error; } }
                var present = false; for existing in labels.items { if self_.associated { let error = self_.destination.chargeProjection(); if error != Error.none { return 0, error; } } if existing == label { present = true; break; } } if !present { let error=push(labels,label);if error!=Error.none {return 0,error;} }
            } tail = replacement.tail;
        },
    }
    let result, error = self_.destination.effects.row(labels.items, tail); if error != Error.none { return 0, types::effectError(error); } self_.rows.insert(source_row, result); return result, Error.none;
}
recursive fn nominal(self_:Copier&,node:types::Node,depth:i64)->Id,Error {
 let src_args = self_.source.nominalArguments(node);
 if src_args.len == 0 {
  return nominalFinish(self_, node, []);
 }
 if src_args.len <= 8 {
  var buf: Id[8] = [0; 8];
  for child, i in src_args {
   if !self_.associated && child <= types::never { buf[i] = child; continue; }
   let value, error = copyDepth(self_, child, depth + 1);
   if err::failed(error) { return 0, error; }
   buf[i] = value;
  }
  return nominalFinish(self_, node, buf[..src_args.len]);
 }
 var args=IdBuffer{..};let result,error=nominalBody(self_,node,depth,args);deinit(args);return result,error;
}
fn nominalFinish(self_:Copier&,node:types::Node,args:const Id[:])->Id,Error {
    var identity = Identity { node.a, node.b , ..}; let arity = types::compilerNominalArity(identity);
    if !arity.present { { let optional_binding_47 .= self_.nominal_mapping; if optional_binding_47 { let mapping .= optional_binding_47; { let optional_binding_46 .= mapping.get(identity); if optional_binding_46 { let relocated .= optional_binding_46; identity = relocated;  }
        else { { let optional_binding_45 .= self_.operation_mapping; if optional_binding_45 { let operations .= optional_binding_45; { let optional_binding_44 .= operations.get(identity); if optional_binding_44 { let relocated .= optional_binding_44; identity = relocated;  } else { return 0, Error.type_limit; } }  } else { return 0, Error.type_limit; } } } }
     } } }
    if node.tag == types::Tag.projection { var name = self_.source.projectionMember(node); if self_.has_field_mapping { name = self_.field_mapping[name]; } return self_.destination.projection(identity, name, args); }
    return self_.destination.nominal(identity, args);
}
recursive fn nominalBody(self_:Copier&,node:types::Node,depth:i64,args:IdBuffer&)->Id,Error {
    let error=copyIds(self_,self_.source.nominalArguments(node),depth+1,args);if error!=Error.none {return 0,error;}
    return nominalFinish(self_, node, args.items);
}
recursive fn copy(self_: Copier&, source_id: Id, depth: i64) -> Id, Error {
    if !self_.associated && source_id <= types::never { saturatingAdd(self_.destination.normalization.import_depth_entries,1); return source_id, Error.none; }
    var before: i64 = 0;
    if depth == 0 { before = self_.destination.nodes.len; }
    let result, error = copyDepth(self_, source_id, depth);
    if depth == 0 { saturatingAdd(self_.destination.normalization.import_nodes_added,(self_.destination.nodes.len - before) as u64); }
    return result, error;
}
recursive fn copyDepth(self_: Copier&, source_id: Id, depth: i64) -> Id, Error {
    saturatingAdd(self_.destination.normalization.import_depth_entries,1);
    if !self_.associated && source_id <= types::never { return source_id, Error.none; }
    if depth >= 1024 { return 0, Error.type_limit; }
    let id = self_.source.head(source_id, 0);
    if !self_.associated && id <= types::never { return id, Error.none; }
    { let scalar_lookup_7 .= self_.mapping.get(id); if scalar_lookup_7 {let optional_binding_43:u32=scalar_lookup_7; let known .= optional_binding_43; return known, Error.none;  } }
    if self_.associated { let error = self_.destination.chargeProjection(); if error != Error.none { return 0, error; } }
    let node = self_.source.node(id); var result: Id = 0; var failure = Error.none;
    match node.tag {
        bound => { if self_.private_namespace == 0 { return 0, Error.type_limit; } let value, error = self_.destination.boundType(node.a, node.b); result = value; failure = error; },
        rigid => { let scope, error = copyScope(self_, node.a); if error != Error.none { return 0, error; } let value, error = self_.destination.rigid(scope, node.b, node.c); result = value; failure = error; },
        forall, existential => { return 0, Error.type_limit; },
        instance_version => { let value, error = copyVersion(self_, node); result = value; failure = error; },
        instance_selection => {let original=self_.source.nominalArguments(node);if original.len!=2 && original.len!=3 {return 0,Error.type_limit;}
            var choices=IdBuffer{..};let value,error=copySelectionBody(self_,node,depth,original,choices);deinit(choices);result=value;failure=error;
        },
        usage => { var payload = node.a; if self_.associated || payload > types::never { let v, error = copyDepth(self_, payload, depth + 1); if err::failed(error) { return 0, error; } payload = v; } var region: Id = 0; if node.c != 0 { let value, error = copyDepth(self_, node.c, depth + 1); if err::failed(error) { return 0, error; } region = value; } let kind, error = types::usageFromCode(node.b); if err::failed(error) { return 0, error; } let value, error = self_.destination.usage(payload, kind, region); result = value; failure = error; },
        erased_proof => { let value, error = self_.destination.proofKind(); result = value; failure = error; },
        scoped => { let payload, error = copyDepth(self_, node.a, depth + 1); if err::failed(error) { return 0, error; } var identity = Identity { node.b, node.c , ..};
            if node.b == 0 { let value, error = copyDepth(self_, node.c, depth + 1); if err::failed(error) { return 0, error; } identity = Identity { 0, value , ..}; }
            else { let value, error = copyPhysical(self_, identity); if err::failed(error) { return 0, error; } identity = value; } let value, error = self_.destination.scoped(payload, identity); result = value; failure = error;
        },
        absent, unit, boolean, unsigned32, floating32, unsigned8, signed32, unsigned64, signed64, floating64, signed8, unsigned16, signed16, never => { result = id; },
        array, list, cursor => { var payload = node.a; if self_.associated || payload > types::never { let v, error = copyDepth(self_, payload, depth + 1); if err::failed(error) { return 0, error; } payload = v; } let value, error = self_.destination.sequence(node.tag, payload); result = value; failure = error; },
        provider => { let payload, error = copyDepth(self_, node.a, depth + 1); if err::failed(error) { return 0, error; } var row: effects::Id = 0; if node.c != 0 { let r, error = copyRow(self_, node.c, depth + 1); if err::failed(error) { return 0, error; } row = r; } let value, error = self_.destination.provider(payload, row); result = value; failure = error; },
        state_provider => { let a, error = copyDepth(self_, node.a, depth + 1); if err::failed(error) { return 0, error; } let b, error = copyDepth(self_, node.b, depth + 1); if err::failed(error) { return 0, error; } let c, error = copyDepth(self_, node.c, depth + 1); if err::failed(error) { return 0, error; } let value, error = self_.destination.stateProvider(a, b, c); result = value; failure = error; },
        resolver => { let a, error = copyDepth(self_, node.a, depth + 1); if err::failed(error) { return 0, error; } let value, error = self_.destination.resolver(a); result = value; failure = error; },
        type_constructor => { var identity = Identity { node.a, node.b , ..}; { let optional_binding_42 .= self_.nominal_mapping; if optional_binding_42 { let mapping .= optional_binding_42; { let optional_binding_41 .= mapping.get(identity); if optional_binding_41 { let value .= optional_binding_41; identity = value;  } else { return 0, Error.type_limit; } }  } } let value, error = self_.destination.typeConstructor(identity); result = value; failure = error; },
        record => {
            if node.b <= 8 {
                var fbuf: types::Field[8] = [types::Field{..}; 8];
                for i in 0..node.b {
                    let field = self_.source.recordField(node, i);
                    var name = field.name;
                    if self_.has_field_mapping { name = self_.field_mapping[field.name]; }
                    var ty = field.ty;
                    if self_.associated || ty > types::never {
                        let copied, error = copyDepth(self_, ty, depth + 1);
                        if err::failed(error) { return 0, error; }
                        ty = copied;
                    }
                    fbuf[i] = types::Field { name, ty, .. };
                }
                let value, error = self_.destination.record(fbuf[..node.b]);
                result = value; failure = error;
            } else {
                var fields=FieldBuffer{..};let value,error=copyRecordBody(self_,node,depth,fields);deinit(fields);result=value;failure=error;
            }
        },
        nominal, projection => { let value, error = nominal(self_, node, depth); result = value; failure = error; },
        variable => { if !self_.fresh_variables { return 0, Error.type_limit; } let value, error = self_.destination.fresh(); result = value; failure = error; },
        function => {
            var a = node.a;
            if self_.associated || a > types::never { let v, error = copyDepth(self_, a, depth + 1); if err::failed(error) { return 0, error; } a = v; }
            var b = node.b;
            if self_.associated || b > types::never { let v, error = copyDepth(self_, b, depth + 1); if err::failed(error) { return 0, error; } b = v; }
            var c: effects::Id = 0;
            if node.c != 0 { let v, error = copyRow(self_, node.c, depth + 1); if err::failed(error) { return 0, error; } c = v; }
            let value, error = self_.destination.functionWithEffects(a, b, c); result = value; failure = error;
        },
        product => {
            if node.b <= 8 {
                var pbuf: Id[8] = [0; 8];
                for child, i in self_.source.list(List { node.a, node.b, .. }) {
                    if !self_.associated && child <= types::never { pbuf[i] = child; continue; }
                    let value, error = copyDepth(self_, child, depth + 1);
                    if err::failed(error) { return 0, error; }
                    pbuf[i] = value;
                }
                let value, error = self_.destination.product(pbuf[..node.b]);
                result = value; failure = error;
            } else {
                var fields=IdBuffer{..};let value,error=copyProductBody(self_,node,depth,fields);deinit(fields);result=value;failure=error;
            }
        },
    }
    if err::failed(failure) { return 0, failure; }
    self_.mapping.insert(id, result);
    return result, Error.none;
}
recursive fn copySelectionBody(self_:Copier&,node:types::Node,depth:i64,original:const Id[:],choices:IdBuffer&)->Id,Error {
 let error=copyIds(self_,original,depth+1,choices);if error!=Error.none {return 0,error;}var identity=Identity{node.a,node.b,..};
 if self_.private_namespace!=0 {let value,error=copyPhysical(self_,identity);if error!=Error.none {return 0,error;}identity=value;}return self_.destination.instanceSelection(identity,choices.items);
}
recursive fn copyRecordBody(self_:Copier&,node:types::Node,depth:i64,fields:FieldBuffer&)->Id,Error {
 for i in 0..node.b {let field=self_.source.recordField(node,i);var name=field.name;if self_.has_field_mapping {name=self_.field_mapping[field.name];}let ty,error=copyDepth(self_,field.ty,depth+1);if error!=Error.none {return 0,error;}let error=push(fields,types::Field{name,ty,..});if error!=Error.none {return 0,error;}}return self_.destination.record(fields.items);
}
recursive fn copyProductBody(self_:Copier&,node:types::Node,depth:i64,fields:IdBuffer&)->Id,Error {
 let error=copyIds(self_,self_.source.list(List{node.a,node.b,..}),depth+1,fields);if error!=Error.none {return 0,error;}return self_.destination.product(fields.items);
}

inline fn wordHash(key: u32) -> u64 {
    let p = (key as u64) * 0x9e3779b97f4a7c15;
    return p ^ (p >> 32);
}
struct WordMap { count: i64 = 0, failure:Error=Error.none, slots: dictionary_slot<u32,u32>[:] = default<dictionary_slot<u32,u32>[:]>(), touched: i64[128] = [0; 128] }
inline fn probe(map: const WordMap&,key: u32) -> i64 {
    if map.count == 0 { return -1; } let hash = wordHash(key); let tag = (hash as! u32) | 2147483648; let mask = map.slots.len - 1; var index = (hash & (mask as u64)) as i64;
    loop { let present = map.slots[index].tag; if present == tag && map.slots[index].key == key { return index; } if present == 0 { return -1; } index = (index + 1) & mask; }
}
inline fn get(map: const WordMap&,key: u32) -> u32? { let index = probe(map,key); if index < 0 { return null; } return map.slots[index].val; }
inline fn contains(map: const WordMap&,key: u32) -> bool { return probe(map,key) >= 0; }
fn release(slots: dictionary_slot<u32,u32>[:]) { if slots.len != 0 { pool_WordMap.free_slice(slots); } }
fn grow(map: WordMap&,capacity: i64) {
    let replacement = pool_WordMap.alloc_slice(capacity);
    var moved: i64 = 0;
    for slot in map.slots { if slot.tag != 0 { var index = (wordHash(slot.key) & ((capacity - 1) as u64)) as i64; while replacement[index].tag != 0 { index = (index + 1) & (capacity - 1); } replacement[index] = slot; if map.count <= map.touched.len { map.touched[moved] = index; moved += 1; } } }
    release(map.slots); map.slots = replacement;
}
fn insert(map: WordMap&,key: u32,value: u32) -> bool {
    if map.slots.len == 0 { grow(map,8); } else if (map.count + 1) * 3 > map.slots.len * 2 { grow(map,map.slots.len * 2); }
    let hash = wordHash(key); let tag = (hash as! u32) | 2147483648; let mask = map.slots.len - 1; var index = (hash & (mask as u64)) as i64;
    loop { let present = map.slots[index].tag; if present == 0 { map.slots[index] = dictionary_slot<u32,u32> { key,value,tag }; if map.count < map.touched.len { map.touched[map.count] = index; } map.count++; return true; } if present == tag && map.slots[index].key == key { map.slots[index] = dictionary_slot<u32,u32> { map.slots[index].key,value,tag }; return false; } index = (index + 1) & mask; }
}
fn remove(map: WordMap&,key: u32) -> bool {
    var hole = probe(map,key); if hole < 0 { return false; } let mask = map.slots.len - 1; var index = hole;
    loop { index = (index + 1) & mask; let tag = map.slots[index].tag; if tag == 0 { break; } let home = (wordHash(map.slots[index].key) & (mask as u64)) as i64; if ((index - home) & mask) >= ((index - hole) & mask) { map.slots[hole] = map.slots[index]; hole = index; } }
    map.slots[hole] = dictionary_slot<u32,u32> { default<u32>(),default<u32>(),0 }; map.count--;
    var live: i64 = 0;
    if map.count <= map.touched.len { for slot,at in map.slots { if slot.tag != 0 && live < map.touched.len { map.touched[live] = at; live += 1; } } }
    return true;
}
fn clear(map: WordMap&) {
    if map.count == 0 { return; }
    if map.count <= map.touched.len { for index in map.touched[..map.count] { map.slots[index].tag = 0; } }
    else { for &slot in map.slots { slot.tag = 0; } }
    map.count = 0;
}
fn deinit(map: WordMap&) { release(map.slots); map.slots=default<dictionary_slot<u32,u32>[:]>(); map.count = 0;map.failure=Error.none; }
fn clone(map: const WordMap&) -> WordMap { var copy = WordMap {..}; if map.slots.len != 0 { let slots = pool_WordMap.alloc_slice(map.slots.len); for slot,index in map.slots { slots[index] = slot; } copy.slots = slots; copy.count = map.count; copy.touched = map.touched; } return copy; }
fn each<F>(map: WordMap&) { for &slot in map.slots { if slot.tag != 0 { F(slot.key,&slot.val); } } }

reusable[] var pool_WordMap:dictionary_slot<u32,u32>[>..];
fn restore(map:WordMap&,slots:const dictionary_slot<u32,u32>[:],count:i64)->Error {map.deinit();if slots.len==0 {if count!=0 {return Error.invalid_artifact;}return Error.none;}let run=pool_WordMap.alloc_slice(slots.len);var live:i64=0;for slot,index in slots {run[index]=slot;if slot.tag!=0 && live<map.touched.len {map.touched[live]=index;live+=1;}}map.slots=run;map.count=count;return Error.none;}
struct IdentityMap { count: i64 = 0, failure:Error=Error.none, slots: dictionary_slot<Identity,Identity>[:] = default<dictionary_slot<Identity,Identity>[:]>() }
fn probe(map: const IdentityMap&,key: Identity) -> i64 {
    if map.count == 0 { return -1; } let hash = key.hash(); let tag = (hash as! u32) | 2147483648; let mask = map.slots.len - 1; var index = (hash & (mask as u64)) as i64;
    loop { let present = map.slots[index].tag; if present == tag && map.slots[index].key == key { return index; } if present == 0 { return -1; } index = (index + 1) & mask; }
}
fn get(map: const IdentityMap&,key: Identity) -> Identity? { let index = probe(map,key); if index < 0 { return null; } return map.slots[index].val; }
fn contains(map: const IdentityMap&,key: Identity) -> bool { return probe(map,key) >= 0; }
fn release(slots: dictionary_slot<Identity,Identity>[:]) { if slots.len != 0 { pool_IdentityMap.free_slice(slots); } }
fn grow(map: IdentityMap&,capacity: i64) {
    let replacement = pool_IdentityMap.alloc_slice(capacity); for &slot in replacement { slot = dictionary_slot<Identity,Identity> { default<Identity>(),default<Identity>(),0 }; }
    for slot in map.slots { if slot.tag != 0 { var index = (slot.key.hash() & ((capacity - 1) as u64)) as i64; while replacement[index].tag != 0 { index = (index + 1) & (capacity - 1); } replacement[index] = slot; } }
    release(map.slots); map.slots = replacement;
}
fn insert(map: IdentityMap&,key: Identity,value: Identity) -> bool {
    if map.slots.len == 0 { grow(map,8); } else if (map.count + 1) * 3 > map.slots.len * 2 { grow(map,map.slots.len * 2); }
    let hash = key.hash(); let tag = (hash as! u32) | 2147483648; let mask = map.slots.len - 1; var index = (hash & (mask as u64)) as i64;
    loop { let present = map.slots[index].tag; if present == 0 { map.slots[index] = dictionary_slot<Identity,Identity> { key,value,tag }; map.count++; return true; } if present == tag && map.slots[index].key == key { map.slots[index] = dictionary_slot<Identity,Identity> { map.slots[index].key,value,tag }; return false; } index = (index + 1) & mask; }
}
fn remove(map: IdentityMap&,key: Identity) -> bool {
    var hole = probe(map,key); if hole < 0 { return false; } let mask = map.slots.len - 1; var index = hole;
    loop { index = (index + 1) & mask; let tag = map.slots[index].tag; if tag == 0 { break; } let home = (map.slots[index].key.hash() & (mask as u64)) as i64; if ((index - home) & mask) >= ((index - hole) & mask) { map.slots[hole] = map.slots[index]; hole = index; } }
    map.slots[hole] = dictionary_slot<Identity,Identity> { default<Identity>(),default<Identity>(),0 }; map.count--; return true;
}
fn clear(map: IdentityMap&) { for &slot in map.slots { slot.tag = 0; } map.count = 0; }
fn deinit(map: IdentityMap&) { release(map.slots); map.slots=default<dictionary_slot<Identity,Identity>[:]>(); map.count = 0;map.failure=Error.none; }
fn clone(map: const IdentityMap&) -> IdentityMap { var copy = IdentityMap {..}; if map.slots.len != 0 { let slots = pool_IdentityMap.alloc_slice(map.slots.len); for slot,index in map.slots { slots[index] = slot; } copy.slots = slots; copy.count = map.count; } return copy; }
fn each<F>(map: IdentityMap&) { for &slot in map.slots { if slot.tag != 0 { F(slot.key,&slot.val); } } }

reusable[] var pool_IdentityMap:dictionary_slot<Identity,Identity>[>..];
fn restore(map:IdentityMap&,slots:const dictionary_slot<Identity,Identity>[:],count:i64)->Error {map.deinit();if slots.len==0 {if count!=0 {return Error.invalid_artifact;}return Error.none;}let run=pool_IdentityMap.alloc_slice(slots.len);for slot,index in slots {run[index]=slot;}map.slots=run;map.count=count;return Error.none;}

fn saturatingAdd(value:u64&,amount:u64) { if amount>0xffffffffffffffff-value { value=0xffffffffffffffff; } else { value+=amount; } }

fn copyTypeList(self_:Copier&,source:List)->List,Error {
 var words=IdBuffer{..};
 let copied=copyIds(self_,self_.source.list(source),0,words);
 var result=List{..};
 var error=copied;
 if error==Error.none {result,error=self_.destination.saveList(words.items);}
 deinit(words);
 return result,error;
}
