// Collect checker-generated names from the dependency-ordered source headers.
namespace squid_reuse_project_check;
import .project_check;

struct ContractName {
    exported: u32,
    unit: u32,
    declaration: u32,
}

fn seedContractName(source: Project&, contract: ContractName, namespace_: u32, alias: u32) -> Error {
    let tree: const squid_parse_ast::Tree& = source.unit(contract.unit).tree;
    let header = tree.node(contract.declaration);
    let body = tree.node(header.b);
    for member in tree.list(squid_parse_ast::List{start: body.a, len: body.b, ..}) {
        let node = tree.node(member);
        if node.tag != squid_parse_ast::tag_contract_value_member {continue;}
        let error = squid_check_check::prepareQualifiedName(source.symbols, namespace_, alias, node.a);
        if error != squid_error::Error.none {return error;}
    }
    return squid_error::Error.none;
}

fn preparePersistentNames(source: Project&, skip:u32=0) -> bool, Error {
    // Mixed projects currently use their checked producer catalogs.
    if source.input_mode != squid_reuse_project::InputMode.project || source.compiledCount() != 0 {
        return false, squid_error::Error.none;
    }
    var ranges: squid_reuse_project::Range[>..] = [];
    ranges.resize(source.units.len, squid_reuse_project::Range{..});
    var contracts: ContractName[>..] = [];
    for unit in source.order.items {
        if unit==skip {continue;}
        if source.unit(unit).visible_names!=0 {
            let error=collectUnitContractsOnly(source,unit,ranges[..],contracts);
            if error!=squid_error::Error.none {return false,error;}
            continue;
        }
        let error=prepareUnitNames(source,unit,ranges[..],contracts);
        if error!=squid_error::Error.none {return false,error;}
    }
    return true, squid_error::Error.none;
}

fn prepareUnitNames(source:Project&,unit:u32,ranges:squid_reuse_project::Range[:],contracts:ContractName[>..]&) -> Error {
    let tree: const squid_parse_ast::Tree& = source.unit(unit).tree;
    let locals = squid_check_check::prepareGeneratedNames(source.symbols, tree, default<const squid_check_check::ImportedCatalog[:]>());
    if locals != squid_error::Error.none {return locals;}
    let start = contracts.len;
    for root in tree.roots.items {
        let node = tree.node(root);
        if node.tag != squid_parse_ast::tag_contract_decl {continue;}
        let contract = ContractName{exported: node.a, unit: unit, declaration: root};
        let error = seedContractName(source, contract, 0, node.a);
        if error != squid_error::Error.none {return error;}
        if !squid_parse_ast::declaration_traits(tree, root).private {
            contracts.push(contract);
        }
    }
    var forwards: ContractName[>..] = [];
    for edge in source.unitImports(unit) {
        let info = tree.import_decl(edge.declaration.node);
        let range = ranges[edge.target - 1];
        let available = contracts[range.start..range.start + range.len];
        if info.namespace_ != 0 {
            for contract in available {
                let error = seedContractName(source, contract, info.namespace_, contract.exported);
                if error != squid_error::Error.none {return error;}
            }
        } else {
            let forwarding = tree.node(edge.declaration.node).tag == squid_parse_ast::tag_export_decl;
            for binding in tree.list(info.bindings) {
                let names = tree.import_binding(binding);
                for contract in available {
                    if names.name != contract.exported {continue;}
                    let error = seedContractName(source, contract, 0, names.alias);
                    if error != squid_error::Error.none {return error;}
                    if forwarding {
                        forwards.push(ContractName{exported: names.alias, unit: contract.unit, declaration: contract.declaration});
                    }
                }
            }
        }
    }
    let prelude = source.prelude_unit;
    if source.unit(unit).implicit_prelude && prelude != 0 && prelude != unit {
        let range = ranges[prelude - 1];
        for contract in contracts[range.start..range.start + range.len] {
            let error = seedContractName(source, contract, 0, contract.exported);
            if error != squid_error::Error.none {return error;}
        }
    }
    contracts.append(forwards[..]);
    if contracts.len > 0xffffffff {return squid_error::Error.symbol_limit;}
    ranges[unit - 1] = squid_reuse_project::Range{start: start as u32, len: (contracts.len - start) as u32, ..};
    return squid_error::Error.none;
}

fn collectUnitContractsOnly(source: const Project&, unit: u32, ranges: squid_reuse_project::Range[:], contracts: ContractName[>..]&) -> Error {
    let tree: const squid_parse_ast::Tree& = source.unit(unit).tree;
    let start = contracts.len;
    for root in tree.roots.items {
        let node = tree.node(root);
        if node.tag != squid_parse_ast::tag_contract_decl {continue;}
        if !squid_parse_ast::declaration_traits(tree, root).private {
            contracts.push(ContractName{exported: node.a, unit: unit, declaration: root});
        }
    }
    var forwards: ContractName[>..] = [];
    for edge in source.unitImports(unit) {
        if tree.node(edge.declaration.node).tag != squid_parse_ast::tag_export_decl {continue;}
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
    contracts.append(forwards[..]);
    if contracts.len > 0xffffffff {return squid_error::Error.symbol_limit;}
    ranges[unit - 1] = squid_reuse_project::Range{start: start as u32, len: (contracts.len - start) as u32, ..};
    return squid_error::Error.none;
}
