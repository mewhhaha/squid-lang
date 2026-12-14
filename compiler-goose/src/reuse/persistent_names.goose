// Collect checker-generated names from the dependency-ordered source headers.
namespace squid_reuse_project_check;
namespace ast = squid_parse_ast;
namespace project = squid_reuse_project;
import .project_check;
import support.bytes;
import support.native;
import reuse.principal_interface;
import reuse.frozen_dependency;

fn standardPrelude(source:const Project&)->bool {
    if source.prelude_unit!=1 || source.unit(1).filename!=1 || source.unitImports(1).len!=0 {return false;}
    let bytes=source.unit(1).source;
    return bytes.len!=0 && squid_native::standard_prelude_source(bytes[0],bytes.len as u64);
}

fn seedPreludeNames(source:Project&)->Error {
    return squid_check_check::prepareGeneratedNames(source.symbols,source.unit(1).tree,
        default<const squid_check_check::ImportedCatalog[:]>());
}

// Unit 1 always has the canonical origin std/prelude. Its path may differ
// between installations. Compare every other ID by length and spelling.
fn preludeNames(source:const Project&,count:i64,out:u8[>..<]&) {
    for id in 2..count+1 {
        let name=source.symbols.get(id as u32);
        var length:u8[4]=[0;4];
        squid_bytes::put_u32(length[..],0,name.len as u32);
        out.append(length[..]);
        out.append(name);
    }
}

struct ContractName {
    exported: u32,
    unit: u32,
    declaration: u32,
}

fn seedContractName(source: Project&, contract: ContractName, namespace_: u32, alias: u32, sym_map: const u32[:] = default<const u32[:]>()) -> Error {
    let compiled .= source.compiledModule(contract.unit);
    if compiled {
        let members=compiled.interface.contracts[contract.declaration].members;
        for member in compiled.interface.contract_members[members.start..members.start+members.len] {
            if member.kind!=squid_reuse_principal_interface::ContractMemberKind.value {continue;}
            let error=squid_check_check::prepareQualifiedName(source.symbols,namespace_,alias,member.name);
            if error!=Error.none {return error;}
        }
        return Error.none;
    }
    let unit_rec .= source.unit(contract.unit);
    if unit_rec.tree.lease == 0 && unit_rec.deferred_parse_id != 0 {
        for dc in source.deferredContracts(unit_rec) {
            if dc.root != contract.declaration { continue; }
            for raw_member in source.deferredContractMembers(dc.member_start, dc.member_len) {
                let member = project::checkingSymbol(source, raw_member, sym_map);
                let error = squid_check_check::prepareQualifiedName(source.symbols, namespace_, alias, member);
                if error != Error.none { return error; }
            }
            return Error.none;
        }
        return Error.none;
    }
    let tree: const ast::Tree& = unit_rec.tree;
    let header = tree.node(contract.declaration);
    let body = tree.node(header.b);
    for member in tree.list(ast::List{start: body.a, len: body.b, ..}) {
        let node = tree.node(member);
        if node.tag != ast::tag_contract_value_member {continue;}
        let error = squid_check_check::prepareQualifiedName(source.symbols, namespace_, alias, node.a);
        if error != Error.none {return error;}
    }
    return Error.none;
}

fn preparePersistentNames(source: Project&, skip:u32=0) -> bool, Error {
    if source.input_mode != project::InputMode.project {
        return false, Error.none;
    }
    var ranges: project::Range[>..] = [];
    ranges.resize(source.units.len, project::Range{..});
    var contracts: ContractName[>..] = [];
    for module,index in source.compiled_modules {
        if source.compiledModule(index+1)==null {continue;}
        let start=contracts.len;
        for item in module.exports {
            if item.kind!=squid_reuse_frozen_dependency::ExportKind.contract {continue;}
            var owner=item.target.unit;
            if owner==0 {owner=(index+1) as u32;}
            contracts.push(ContractName{item.name,owner,item.catalog});
        }
        if contracts.len>0xffffffff {return false,Error.symbol_limit;}
        ranges[index]=project::Range{start as u32,(contracts.len-start) as u32,..};
    }
    for unit in source.order.items {
        if unit==skip {continue;}
        if source.unit(unit).visible_names!=0 {
            let error=collectUnitContractsOnly(source,unit,ranges[..],contracts);
            if error!=Error.none {return false,error;}
            continue;
        }
        let error=prepareUnitNames(source,unit,ranges[..],contracts);
        if error!=Error.none {return false,error;}
    }
    return true, Error.none;
}

fn prepareUnitNames(source:Project&,unit:u32,ranges:project::Range[:],contracts:ContractName[>..]&,sym_map:const u32[:]=default<const u32[:]>()) -> Error {
    let unit_rec .= source.unit(unit);
    let start = contracts.len;
    var forwards: ContractName[>..] = [];
    if unit_rec.tree.lease == 0 && unit_rec.deferred_parse_id != 0 {
        let rsym, rerr = source.symbols.intern("result");
        if rerr != Error.none { return rerr; }
        let esym, eerr = source.symbols.intern("effects");
        if eerr != Error.none { return eerr; }
        for pair in source.deferredGenPairs(unit_rec) {
            let err = squid_check_check::prepareQualifiedName(source.symbols, 0, project::checkingSymbol(source, pair.a, sym_map), project::checkingSymbol(source, pair.b, sym_map));
            if err != Error.none { return err; }
        }
        for dc in source.deferredContracts(unit_rec) {
            let cname = project::checkingSymbol(source, dc.name, sym_map);
            let contract = ContractName{exported: cname, unit: unit, declaration: dc.root};
            let error = seedContractName(source, contract, 0, cname, sym_map);
            if error != Error.none { return error; }
            if !dc.is_private { contracts.push(contract); }
        }
        let dimps = source.deferredImports(unit_rec);
        for edge, eidx in source.unitImports(unit) {
            let dimp = dimps[eidx];
            let range = ranges[edge.target - 1];
            let available = contracts[range.start..range.start + range.len];
            let ns = edge.namespace_;
            if ns != 0 {
                for contract in available {
                    let error = seedContractName(source, contract, ns, contract.exported, sym_map);
                    if error != Error.none { return error; }
                }
            } else {
                let forwarding = dimp.is_export;
                for bpair in source.deferredPairs(dimp.pair_start, dimp.pair_len) {
                    let bname = project::checkingSymbol(source, bpair.a, sym_map);
                    let balias = project::checkingSymbol(source, bpair.b, sym_map);
                    for contract in available {
                        if bname != contract.exported { continue; }
                        let error = seedContractName(source, contract, 0, balias, sym_map);
                        if error != Error.none { return error; }
                        if forwarding {
                            forwards.push(ContractName{exported: balias, unit: contract.unit, declaration: contract.declaration});
                        }
                    }
                }
            }
        }
    } else {
        let tree: const ast::Tree& = unit_rec.tree;
        let locals = squid_check_check::prepareGeneratedNames(source.symbols, tree, default<const squid_check_check::ImportedCatalog[:]>());
        if locals != Error.none {return locals;}
        for root in tree.roots.items {
            let node = tree.node(root);
            if node.tag != ast::tag_contract_decl {continue;}
            let contract = ContractName{exported: node.a, unit: unit, declaration: root};
            let error = seedContractName(source, contract, 0, node.a, sym_map);
            if error != Error.none {return error;}
            if !ast::declaration_traits(tree, root).private {
                contracts.push(contract);
            }
        }
        for edge in source.unitImports(unit) {
            let info = tree.import_decl(edge.declaration.node);
            let range = ranges[edge.target - 1];
            let available = contracts[range.start..range.start + range.len];
            if info.namespace_ != 0 {
                for contract in available {
                    let error = seedContractName(source, contract, info.namespace_, contract.exported, sym_map);
                    if error != Error.none {return error;}
                }
            } else {
                let forwarding = tree.node(edge.declaration.node).tag == ast::tag_export_decl;
                for binding in tree.list(info.bindings) {
                    let names = tree.import_binding(binding);
                    for contract in available {
                        if names.name != contract.exported {continue;}
                        let error = seedContractName(source, contract, 0, names.alias, sym_map);
                        if error != Error.none {return error;}
                        if forwarding {
                            forwards.push(ContractName{exported: names.alias, unit: contract.unit, declaration: contract.declaration});
                        }
                    }
                }
            }
        }
    }
    let prelude = source.prelude_unit;
    if source.unit(unit).implicit_prelude && prelude != 0 && prelude != unit {
        let range = ranges[prelude - 1];
        for contract in contracts[range.start..range.start + range.len] {
            let error = seedContractName(source, contract, 0, contract.exported, sym_map);
            if error != Error.none {return error;}
        }
    }
    contracts.append(forwards[..]);
    if contracts.len > 0xffffffff {return Error.symbol_limit;}
    ranges[unit - 1] = project::Range{start: start as u32, len: (contracts.len - start) as u32, ..};
    return Error.none;
}

fn collectUnitContractsOnly(source: const Project&, unit: u32, ranges: project::Range[:], contracts: ContractName[>..]&, sym_map: const u32[:] = default<const u32[:]>()) -> Error {
    let unit_rec .= source.unit(unit);
    let start = contracts.len;
    var forwards: ContractName[>..] = [];
    if unit_rec.tree.lease == 0 && unit_rec.deferred_parse_id != 0 {
        for dc in source.deferredContracts(unit_rec) {
            if !dc.is_private {
                contracts.push(ContractName{exported: project::checkingSymbol(source, dc.name, sym_map), unit: unit, declaration: dc.root});
            }
        }
        let dimps = source.deferredImports(unit_rec);
        for edge, eidx in source.unitImports(unit) {
            let dimp = dimps[eidx];
            if !dimp.is_export || edge.namespace_ != 0 { continue; }
            let range = ranges[edge.target - 1];
            let available = contracts[range.start..range.start + range.len];
            for bpair in source.deferredPairs(dimp.pair_start, dimp.pair_len) {
                let bname = project::checkingSymbol(source, bpair.a, sym_map);
                let balias = project::checkingSymbol(source, bpair.b, sym_map);
                for contract in available {
                    if bname != contract.exported { continue; }
                    forwards.push(ContractName{exported: balias, unit: contract.unit, declaration: contract.declaration});
                }
            }
        }
    } else {
        let tree: const ast::Tree& = unit_rec.tree;
        for root in tree.roots.items {
            let node = tree.node(root);
            if node.tag != ast::tag_contract_decl {continue;}
            if !ast::declaration_traits(tree, root).private {
                contracts.push(ContractName{exported: node.a, unit: unit, declaration: root});
            }
        }
        for edge in source.unitImports(unit) {
            if tree.node(edge.declaration.node).tag != ast::tag_export_decl {continue;}
            let info = tree.import_decl(edge.declaration.node);
            if info.namespace_ != 0 {continue;}
            let range = ranges[edge.target - 1];
            let available = contracts[range.start..range.start + range.len];
            for binding in tree.list(info.bindings) {
                let names = tree.import_binding(binding);
                for contract in available {
                    if names.name != contract.exported {continue;}
                    forwards.push(ContractName{exported: names.alias, unit: contract.unit, declaration: contract.declaration});
                }
            }
        }
    }
    contracts.append(forwards[..]);
    if contracts.len > 0xffffffff {return Error.symbol_limit;}
    ranges[unit - 1] = project::Range{start: start as u32, len: (contracts.len - start) as u32, ..};
    return Error.none;
}
