// Session-local dependency cache for editor completion and diagnostic checks.
// Retains parsed syntax and checked non-entry modules so entry-only edits
// re-check and re-lower only the entry file.
namespace squid_reuse_editor_cache;
import inference_limits;
import parse.ast;
import parse.lexer;
import parse.parser;
import parse.symbols;
import parse.token;
import check.check;
import check.core;
import check.core_builder;
import reuse.dependency_owned_headers;
import reuse.dependency_payload;
import reuse.frozen_dependency;
import reuse.project;
import reuse.project_check;
import reuse.project_check_engine;
import reuse.project_check_factory;
import reuse.project_check_owners;
import reuse.revision_inputs;
import support.error;
import support.option;

type Error = squid_error::Error;
type Project = squid_reuse_project::Project;
type CheckedProject = squid_reuse_project_check::CheckedProject;
type ModuleDebit = squid_reuse_project_check::ModuleDebit;
type Core = squid_check_core::Module;
type Owner = squid_reuse_dependency_payload::Owner;
type Import = squid_reuse_project::Import;

reusable[] var cached_cores: Core[>..] = [];
reusable[] var cached_core_owners: Owner[>..] = [];

struct Cache {
    source: Project = Project{..},
    dep_symbols: squid_parse_symbols::Pool = squid_parse_symbols::Pool{..},
    dep_parsed_end: i64 = 0,
    checked: CheckedProject = CheckedProject{..},
    debits: ModuleDebit[:] = default<ModuleDebit[:]>(),
    dep_steps: i64 = 0,
    inference_limit: u64 = 0,
    has_dep_cores: bool = false,
    dep_cores: Core[:] = default<Core[:]>(),
    dep_core_owners: Owner[:] = default<Owner[:]>(),
}

fn clearDepCores(self_: Cache&) {
    for &o in self_.dep_core_owners {
        o.release();
    }
    if self_.dep_core_owners.len != 0 {
        cached_core_owners.free_slice(self_.dep_core_owners);
    }
    if self_.dep_cores.len != 0 {
        cached_cores.free_slice(self_.dep_cores);
    }
    self_.dep_core_owners = default<Owner[:]>();
    self_.dep_cores = default<Core[:]>();
    self_.has_dep_cores = false;
}

fn deinit(self_: Cache&) {
    self_.clearDepCores();
    self_.checked.deinit();
    self_.dep_symbols.deinit();
    self_.source.deinit();
    squid_reuse_project_check::releaseModuleDebits(self_.debits);
    self_ = Cache{};
}

fn active(self_: const Cache&) -> bool {
    return self_.source.lease != 0 && self_.checked.owner.valid();
}

// Verify that every cached non-entry dependency has the exact same canonical
// path, resolved import targets, and source bytes in `snapshot`.
fn dependenciesUnchanged(self_: const Cache&, snapshot: squid_reuse_revision_inputs::Snapshot&) -> bool, Error {
    if !self_.active() {
        return false, squid_error::Error.none;
    }
    if self_.inference_limit != squid_inference_limits::configured() {
        return false, squid_error::Error.none;
    }
    let opts = snapshot.options();
    if opts.input_mode != squid_reuse_project::InputMode.project {
        return false, squid_error::Error.none;
    }
    let entry = self_.source.entry;
    let prelude = self_.source.prelude_unit;
    if opts.prelude_path.present {
        if prelude == 0 {
            return false, squid_error::Error.none;
        }
        let canon, err = snapshot.canonical(opts.prelude_path.value);
        if err == squid_error::Error.out_of_memory {
            return false, err;
        }
        if err != squid_error::Error.none || canon != self_.source.filename(prelude) {
            return false, squid_error::Error.none;
        }
    } else if prelude != 0 {
        return false, squid_error::Error.none;
    }
    for index in 0..self_.source.units.len {
        let id = (index + 1) as u32;
        if id == entry {
            continue;
        }
        let path = self_.source.filename(id);
        let canon, cerr = snapshot.canonical(path);
        if cerr == squid_error::Error.out_of_memory {
            return false, cerr;
        }
        if cerr != squid_error::Error.none || canon != path {
            return false, squid_error::Error.none;
        }
        let bytes, rerr = snapshot.read(path);
        if rerr == squid_error::Error.out_of_memory {
            return false, rerr;
        }
        if rerr != squid_error::Error.none || bytes != self_.source.unit(id).source {
            return false, squid_error::Error.none;
        }
        for edge in self_.source.unitImports(id) {
            let resolved, ierr = snapshot.resolve(path, self_.source.symbols.get(edge.path));
            if ierr == squid_error::Error.out_of_memory {
                return false, ierr;
            }
            if ierr != squid_error::Error.none {
                return false, squid_error::Error.none;
            }
            let target_canon, terr = snapshot.canonical(resolved);
            if terr == squid_error::Error.out_of_memory {
                return false, terr;
            }
            if terr != squid_error::Error.none || target_canon != self_.source.filename(edge.target) {
                return false, squid_error::Error.none;
            }
        }
    }
    return true, squid_error::Error.none;
}

struct PreparedEntry {
    symbols: squid_parse_symbols::Pool = squid_parse_symbols::Pool{..},
    tree: squid_parse_ast::Tree = squid_parse_ast::Tree{..},
    has_lex_or_parse_error: bool = false,
    imports: Import[>..] = [],
}

fn deinit(self_: PreparedEntry&) {
    self_.tree.deinit();
    self_.symbols.deinit();
    self_.imports.clear();
}

// Parse `entry_source` against `self_.dep_symbols` and verify its import edges
// resolve to the exact same dependency units as `self_.source`.
fn prepareEntry(
    self_: const Cache&,
    snapshot: squid_reuse_revision_inputs::Snapshot&,
    entry_path: const u8[:],
    entry_source: const u8[:],
    out: PreparedEntry&
) -> bool, Error {
    let opts = snapshot.options();
    let entry_id = self_.source.entry;
    if entry_path != self_.source.filename(entry_id) {
        return false, squid_error::Error.none;
    }
    if entry_source.len > opts.max_source_bytes {
        return false, squid_error::Error.none;
    }
    let non_entry_bytes = self_.source.source_bytes - self_.source.unit(entry_id).source.len;
    if entry_source.len > opts.max_total_source_bytes - non_entry_bytes {
        return false, squid_error::Error.none;
    }

    var pool, perr = squid_parse_symbols::initPooled();
    if perr != squid_error::Error.none {
        return false, perr;
    }
    let cerr = pool.appendUniqueSlice(self_.dep_symbols, 0, self_.dep_symbols.entries.len);
    if cerr != squid_error::Error.none {
        pool.deinit();
        return false, cerr;
    }
    var tree, terr = squid_parse_ast::initPooled();
    if terr != squid_error::Error.none {
        pool.deinit();
        return false, terr;
    }

    var tokens: squid_parse_token::Token[>..<] = [];
    var comments: squid_parse_token::Token[>..<] = [];
    var lexical: squid_parse_lexer::Diagnostic[>..<] = [];
    var lexed = squid_parse_lexer::init(tokens, comments, lexical);
    let lerr = squid_parse_lexer::lex(entry_source, lexed);
    if lerr != squid_error::Error.none {
        tree.deinit();
        pool.deinit();
        if lerr == squid_error::Error.out_of_memory {
            return false, lerr;
        }
        return false, squid_error::Error.none;
    }
    if lexical.len != 0 {
        tree.deinit();
        pool.deinit();
        out.has_lex_or_parse_error = true;
        return false, squid_error::Error.none;
    }
    let parse_err = squid_parse_parser::parse(entry_source, tokens, pool, tree);
    if parse_err != squid_error::Error.none {
        tree.deinit();
        pool.deinit();
        if parse_err == squid_error::Error.out_of_memory {
            return false, parse_err;
        }
        return false, squid_error::Error.none;
    }
    if tree.diagnostics.len != 0 {
        tree.deinit();
        pool.deinit();
        out.has_lex_or_parse_error = true;
        return false, squid_error::Error.none;
    }
    if squid_check_check::hasNumericFailure(tree) {
        tree.deinit();
        pool.deinit();
        return false, squid_error::Error.none;
    }

    let old_imports = self_.source.unitImports(entry_id);
    out.imports.clear();
    var matched_count: i64 = 0;
    for root in tree.roots.items {
        let tag = tree.node(root).tag;
        if tag != squid_parse_ast::tag_import_decl && tag != squid_parse_ast::tag_export_decl {
            continue;
        }
        if matched_count >= old_imports.len {
            out.imports.clear();
            tree.deinit();
            pool.deinit();
            return false, squid_error::Error.none;
        }
        let info = tree.import_decl(root);
        let raw_path = pool.get(info.path);
        let resolved, rerr = snapshot.resolve(entry_path, raw_path);
        if rerr == squid_error::Error.out_of_memory {
            out.imports.clear();
            tree.deinit();
            pool.deinit();
            return false, rerr;
        }
        if rerr != squid_error::Error.none {
            out.imports.clear();
            tree.deinit();
            pool.deinit();
            return false, squid_error::Error.none;
        }
        let canon, can_err = snapshot.canonical(resolved);
        if can_err == squid_error::Error.out_of_memory {
            out.imports.clear();
            tree.deinit();
            pool.deinit();
            return false, can_err;
        }
        let old_edge = old_imports[matched_count];
        if can_err != squid_error::Error.none || canon != self_.source.filename(old_edge.target) {
            out.imports.clear();
            tree.deinit();
            pool.deinit();
            return false, squid_error::Error.none;
        }
        out.imports.push(Import{
            declaration: squid_reuse_project::DeclarationId{unit: entry_id, node: root, ..},
            target: old_edge.target,
            path: info.path,
            namespace_: info.namespace_,
            bindings: info.bindings,
            span: info.path_span,
        });
        matched_count++;
    }
    if matched_count != old_imports.len {
        out.imports.clear();
        tree.deinit();
        pool.deinit();
        return false, squid_error::Error.none;
    }

    out.symbols = squid_parse_symbols::canonical(pool);
    out.tree = squid_parse_ast::canonical(tree);
    out.has_lex_or_parse_error = false;
    return true, squid_error::Error.none;
}

// Populate `self_` by checking all non-entry units of `loaded`.
// Takes ownership of `loaded` (zeroing caller's `loaded`) ONLY when it returns `true`.
fn populate(self_: Cache&, loaded: Project&) -> bool, Error {
    if loaded.lease == 0 || loaded.diagnostics.len != 0 || loaded.compiled_modules.len != 0 {
        return false, squid_error::Error.none;
    }
    if loaded.input_mode != squid_reuse_project::InputMode.project {
        return false, squid_error::Error.none;
    }
    let entry = loaded.entry;
    if entry == 0 || loaded.units.len < 2 || entry == loaded.prelude_unit {
        return false, squid_error::Error.none;
    }
    if squid_reuse_project::entryPacket(loaded).len == 0 {
        return false, squid_error::Error.none;
    }
    let dep_parsed_end = loaded.unit(entry).parse_start;
    if dep_parsed_end <= 0 || dep_parsed_end > loaded.symbols.entries.len {
        return false, squid_error::Error.none;
    }
    for index in 0..loaded.units.len {
        let id = (index + 1) as u32;
        if id == entry {
            continue;
        }
        if squid_check_check::hasNumericFailure(loaded.unit(id).tree) {
            return false, squid_error::Error.none;
        }
    }

    var dep_pool, perr = squid_parse_symbols::initPooled();
    if perr != squid_error::Error.none {
        return false, perr;
    }
    let rerr = squid_reuse_project_check::replaySymbols(dep_pool, loaded.symbols, dep_parsed_end);
    if rerr != squid_error::Error.none {
        dep_pool.deinit();
        return false, rerr;
    }

    var dep_view = squid_reuse_project::canonicalLoaded(loaded, loaded.compiled_modules, loaded.compiled_reuse);
    dep_view.symbols = squid_parse_symbols::canonical(dep_pool);

    var engine, eerr = squid_reuse_project_check::initEngine(dep_view, squid_reuse_project_check::Editor.none);
    if eerr != squid_error::Error.none {
        dep_pool.deinit();
        return false, eerr;
    }
    let aerr = engine.result.allocateModules(loaded.units.len);
    if aerr != squid_error::Error.none {
        engine.deinit();
        dep_pool.deinit();
        return false, aerr;
    }

    let debits = squid_reuse_project_check::allocateModuleDebits(loaded.units.len);
    var dep_steps: i64 = 0;
    var ok = true;
    for unit in loaded.order.items {
        if unit == entry {
            continue;
        }
        let res_before = engine.resolution_remaining;
        let assoc_before = engine.associated_remaining;
        let continued, cerr = engine.checkOrdered(unit);
        if cerr != squid_error::Error.none {
            squid_reuse_project_check::releaseModuleDebits(debits);
            engine.deinit();
            dep_pool.deinit();
            return false, cerr;
        }
        if !continued || engine.diagnostics.items.len != 0 ||
           !engine.result.modules[unit - 1].present || !engine.result.modules[unit - 1].value.valid {
            ok = false;
            break;
        }
        debits[unit - 1] = ModuleDebit{
            resolution: res_before - engine.resolution_remaining,
            associated: assoc_before - engine.associated_remaining,
            symbols_after: dep_pool.entries.len,
        };
        dep_steps += engine.result.modules[unit - 1].value.checked.counters.inference_steps as i64;
    }

    if !ok {
        squid_reuse_project_check::releaseModuleDebits(debits);
        engine.deinit();
        dep_pool.deinit();
        return false, squid_error::Error.none;
    }

    let checked_deps = squid_reuse_project_check::finishProject(engine);
    engine.deinit();

    self_.deinit();
    self_.source = squid_reuse_project::canonicalLoaded(loaded, default<const squid_reuse_frozen_dependency::Module[:]>(), default<const bool[:]>());
    loaded = Project{..};
    self_.dep_symbols = squid_parse_symbols::canonical(dep_pool);
    self_.dep_parsed_end = dep_parsed_end;
    self_.checked = squid_reuse_project_check::canonicalOwnedResult(checked_deps);
    self_.debits = squid_reuse_project_check::canonicalModuleDebits(debits);
    self_.dep_steps = dep_steps;
    self_.inference_limit = squid_inference_limits::configured();
    return true, squid_error::Error.none;
}

// Lazily lower and cache Core for every non-entry dependency unit so
// index-proof checking on the entry module avoids re-lowering stdlib.
fn ensureDepCores(self_: Cache&) -> bool, Error {
    if self_.has_dep_cores {
        return true, squid_error::Error.none;
    }
    if !self_.active() {
        return false, squid_error::Error.none;
    }
    let count = self_.source.units.len;
    let entry = self_.source.entry;
    let cores = cached_cores.alloc_slice(count);
    for &c in cores {
        c = default<Core>();
    }
    let owners = cached_core_owners.alloc_slice(count);
    for &o in owners {
        o = Owner{};
    }

    let saved_symbols = self_.source.symbols;
    self_.source.symbols = squid_parse_symbols::canonical(self_.dep_symbols);

    var ok = true;
    var failure = squid_error::Error.none;
    for index in 0..count {
        let id = (index + 1) as u32;
        if id == entry {
            continue;
        }
        let unit .= self_.source.unit(id);
        let lowered, lerr = squid_check_core_builder::lowerWithOrigins(
            unit.tree,
            self_.source.symbols,
            self_.checked.module(id).checked,
            squid_reuse_project_check::moduleOrigins(self_.source),
            true
        );
        if lerr != squid_error::Error.none {
            failure = lerr;
            ok = false;
            break;
        }
        var ir = lowered;
        ir.value.unit = id;
        if ir.value.diagnostics.len != 0 {
            ir.owner.release();
            ok = false;
            break;
        }
        cores[index] = squid_reuse_dependency_owned_headers::canonical(ir.owner, ir.value);
        owners[index] = ir.owner;
    }

    self_.source.symbols = saved_symbols;

    if !ok {
        for &o in owners {
            o.release();
        }
        cached_core_owners.free_slice(owners);
        cached_cores.free_slice(cores);
        return false, failure;
    }

    self_.dep_cores = cores;
    self_.dep_core_owners = owners;
    self_.has_dep_cores = true;
    return true, squid_error::Error.none;
}

// Debit the cached dependency resolution/associated counts onto `engine` and
// check ONLY `self_.source.entry`.
fn checkEntryOnly(
    self_: const Cache&,
    engine: squid_reuse_project_check::Engine&
) -> bool, Error {
    let entry = self_.source.entry;
    let aerr = engine.result.allocateModules(self_.source.units.len);
    if aerr != squid_error::Error.none {
        return false, aerr;
    }
    engine.retained .= self_.checked;
    for unit in self_.source.order.items {
        if unit == entry {
            continue;
        }
        let debit = self_.debits[unit - 1];
        if debit.resolution > engine.resolution_remaining || debit.associated > engine.associated_remaining {
            return false, squid_error::Error.none;
        }
        engine.resolution_remaining -= debit.resolution;
        engine.associated_remaining -= debit.associated;
    }
    let _, cerr = engine.checkOrdered(entry);
    if cerr != squid_error::Error.none {
        return false, cerr;
    }
    return true, squid_error::Error.none;
}
