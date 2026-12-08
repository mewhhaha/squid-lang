// Incremental diagnostic check for editor LSP sessions, reusing the session's
// cached non-entry dependencies (`opened.editor_cache`). Never commits a revision.
namespace squid_reuse_project_server;
import .project_server;
import config_state;
import direct.proven;
import driver.index_proofs;
import check.check;
import check.core;
import check.core_builder;
import check.uniqueness;
import parse.ast;
import parse.lexer;
import parse.parser;
import parse.symbols;
import parse.syntax_diagnostics;
import parse.token;
import reuse.dependency_consumer;
import reuse.dependency_owned_headers;
import reuse.dependency_payload;
import reuse.dispatch_explanation;
import reuse.editor_cache;
import reuse.hole_diagnostics;
import reuse.partial_dependency;
import reuse.project;
import reuse.project_check;
import reuse.project_check_engine;
import reuse.project_check_factory;
import reuse.purity_diagnostics;
import reuse.revision_inputs;
import support.error;
import support.io;
import support.json;
import support.option;
import support.path;

struct CheckBasicDiagnostic {
    kind: const u8[:] = "diagnostic",
    filename: const u8[:],
    stage: const u8[:],
    code: const u8[:],
    start: u32,
    end: u32,
    message: const u8[:],
}

fn jsonStringify(self_: CheckBasicDiagnostic, writer: Writer&) -> Error {
    writer.beginObject();
    writer.field("kind", self_.kind);
    writer.field("filename", self_.filename);
    writer.field("stage", self_.stage);
    writer.field("code", self_.code);
    writer.field("start", self_.start);
    writer.field("end", self_.end);
    writer.field("message", self_.message);
    writer.endObject();
    return writer.failure;
}

struct CheckLowerDiagnostic {
    kind: const u8[:] = "diagnostic",
    filename: const u8[:],
    stage: const u8[:] = "lower",
    code: const u8[:],
    start: u32,
    end: u32,
    message: const u8[:],
    origin_kind: const u8[:] = "",
    origin_start: u32 = 0,
    origin_end: u32 = 0,
    subject_start: u32 = 0,
    subject_end: u32 = 0,
    holder_start: u32 = 0,
    holder_end: u32 = 0,
}

fn jsonStringify(self_: CheckLowerDiagnostic, writer: Writer&) -> Error {
    writer.beginObject();
    writer.field("kind", self_.kind);
    writer.field("filename", self_.filename);
    writer.field("stage", self_.stage);
    writer.field("code", self_.code);
    writer.field("start", self_.start);
    writer.field("end", self_.end);
    writer.field("message", self_.message);
    writer.field("origin_kind", self_.origin_kind);
    writer.field("origin_start", self_.origin_start);
    writer.field("origin_end", self_.origin_end);
    writer.field("subject_start", self_.subject_start);
    writer.field("subject_end", self_.subject_end);
    writer.field("holder_start", self_.holder_start);
    writer.field("holder_end", self_.holder_end);
    writer.endObject();
    return writer.failure;
}

struct CheckReply {
    kind: const u8[:] = "check",
    id: u32,
    epoch: const u8[:] = epoch,
    revision: u64,
    success: bool,
    diagnostics: squid_reuse_dependency_consumer::Details,
}

fn jsonStringify(self_: CheckReply, writer: Writer&) -> Error {
    writer.beginObject();
    writer.field("kind", self_.kind);
    writer.field("id", self_.id);
    writer.field("epoch", self_.epoch);
    writer.field("revision", self_.revision);
    writer.field("success", self_.success);
    writer.field("diagnostics", self_.diagnostics);
    writer.endObject();
    return writer.failure;
}

fn squidJsonWrite<JsonWriter>(value: CheckBasicDiagnostic, writer: JsonWriter&) -> Error {
    if writer.failure != squid_error::Error.none { return writer.failure; }
    let error = value.jsonStringify(writer);
    if error != squid_error::Error.none { return squid_json::fail(writer, error); }
    return writer.failure;
}

fn squidJsonWrite<JsonWriter>(value: CheckLowerDiagnostic, writer: JsonWriter&) -> Error {
    if writer.failure != squid_error::Error.none { return writer.failure; }
    let error = value.jsonStringify(writer);
    if error != squid_error::Error.none { return squid_json::fail(writer, error); }
    return writer.failure;
}

fn squidJsonWrite<JsonWriter>(value: CheckReply, writer: JsonWriter&) -> Error {
    if writer.failure != squid_error::Error.none { return writer.failure; }
    let error = value.jsonStringify(writer);
    if error != squid_error::Error.none { return squid_json::fail(writer, error); }
    return writer.failure;
}

struct CheckDiagBuffer {
    count: i64 = 0,
    bytes: u8[>..] = [],
}

let max_check_diagnostics: i64 = 256;

fn initBuffer(buf: CheckDiagBuffer&) {
    buf.bytes.clear();
    buf.bytes.push('[');
    buf.count = 0;
}

fn finishBuffer(buf: CheckDiagBuffer&) {
    buf.bytes.push(']');
}

fn appendJsonObject(buf: CheckDiagBuffer&, obj: const u8[:]) {
    if buf.count >= max_check_diagnostics {
        return;
    }
    var trimmed = obj;
    while trimmed.len > 0 && (trimmed[trimmed.len - 1] == '\n' || trimmed[trimmed.len - 1] == '\r') {
        trimmed = trimmed[..trimmed.len - 1];
    }
    if trimmed.len == 0 {
        return;
    }
    if buf.count != 0 {
        buf.bytes.push(',');
    }
    buf.bytes.append(trimmed);
    buf.count++;
}

fn pushBasic(buf: CheckDiagBuffer&, filename: const u8[:], stage: const u8[:], code: const u8[:], start: u32, end: u32, message: const u8[:]) -> Error {
    if buf.count >= max_check_diagnostics {
        return squid_error::Error.none;
    }
    var tmp: u8[>..] = [];
    let err = squid_json::toBytes(CheckBasicDiagnostic{filename: filename, stage: stage, code: code, start: start, end: end, message: message, ..}, tmp);
    if err != squid_error::Error.none {
        return err;
    }
    appendJsonObject(buf, tmp[..]);
    return squid_error::Error.none;
}

fn pushPublished<T>(buf: CheckDiagBuffer&, filename: const u8[:], stage: const u8[:], source: const u8[:], publication: squid_parse_syntax_diagnostics::Publication, details: T) -> Error {
    if buf.count >= max_check_diagnostics {
        return squid_error::Error.none;
    }
    var issue, err = squid_reuse_dependency_consumer::publishedDiagnostic(0, stage, source, publication, details);
    if err != squid_error::Error.none {
        return err;
    }
    var tmp: u8[>..] = [];
    let werr = issue.write(tmp, filename);
    issue.deinit();
    if werr != squid_error::Error.none {
        return werr;
    }
    appendJsonObject(buf, tmp[..]);
    return squid_error::Error.none;
}

fn pushPublishedOne<T>(buf: CheckDiagBuffer&, filename: const u8[:], stage: const u8[:], source: const u8[:], publication: squid_parse_syntax_diagnostics::Publication, detail: T) -> Error {
    let details: T[1] = [detail];
    return pushPublished(buf, filename, stage, source, publication, details[..]);
}

fn checkPurityModuleName(source: const squid_reuse_project::Project&, witness: squid_check_check::PurityWitness, output: u8[>..<]&) -> Error {
    if witness.operation_name.present {
        return squid_error::Error.none;
    }
    if witness.foreign {
        output.append("squid:compiler");
        return squid_error::Error.none;
    }
    if witness.identity.unit == source.prelude_unit {
        output.append("std/prelude");
        return squid_error::Error.none;
    }
    if source.input_mode == squid_reuse_project::InputMode.source && witness.identity.unit == source.entry {
        output.append("main");
        return squid_error::Error.none;
    }
    if witness.identity.unit == 0 || witness.identity.unit > source.units.len {
        return squid_error::Error.operation_purity_origin_required;
    }
    let directory = squid_support_path::dirnameEnd(source.filename(source.entry));
    if !directory.present {
        return squid_error::Error.operation_purity_origin_required;
    }
    var err = squid_support_path::relative(source.filename(source.entry)[..directory.value], source.filename(witness.identity.unit), output);
    if err == squid_error::Error.invalid_path {
        output.clear();
        err = squid_support_path::normalize(source.filename(witness.identity.unit), output);
    }
    return err;
}

fn appendProjectCheckDiagnostics(buf: CheckDiagBuffer&, entry_path: const u8[:], loaded: squid_reuse_project::Project&, checked: const squid_reuse_project_check::CheckedProject&) -> Error {
    for item in checked.diagnostics {
        let path = if item.unit != 0 { loaded.filename(item.unit) } else { entry_path };
        let contexts = item.contexts[..item.context_len];
        let publication = squid_parse_syntax_diagnostics::Publication{
            cause: squid_parse_syntax_diagnostics::native_detail,
            code: item.codeName(),
            span: item.span,
            message: item.message(),
            ..
        };
        var err = squid_error::Error.none;
        if item.semantic.present && item.semantic.value == squid_check_check::Code.module_loader_required {
            let unit .= loaded.unit(item.unit);
            let detail = squid_check_check::sourceImportDiagnostic(unit.tree);
            assert(detail.present);
            err = pushPublishedOne(buf, path, "check-project", unit.source, publication, detail.value);
        } else if item.hole.present {
            err = pushPublished(buf, path, "check-project", loaded.unit(item.unit).source, publication, squid_reuse_partial_dependency::HoleDetails{item.hole.value});
        } else if item.explanation.present {
            err = pushPublished(buf, path, "check-project", loaded.unit(item.unit).source, publication, squid_reuse_partial_dependency::ExplanationDetails{item.explanation.value, contexts});
        } else if item.case_completion.present {
            err = pushPublished(buf, path, "check-project", loaded.unit(item.unit).source, publication, item.case_completion.value);
        } else if contexts.len != 0 {
            err = pushPublished(buf, path, "check-project", loaded.unit(item.unit).source, publication, squid_reuse_partial_dependency::ContextDetails{contexts});
        } else if item.numeric_literal.present {
            var detail = publication;
            detail.has_actual_token = true;
            detail.actual_token = item.numeric_literal.value.actual_token;
            err = pushPublishedOne(buf, path, "check-project", loaded.unit(item.unit).source, detail, item.numeric_literal.value);
        } else if item.purity.present {
            var module_name: u8[>..<] = [];
            err = checkPurityModuleName(loaded, item.purity.value, module_name);
            if err == squid_error::Error.none {
                var formatted: u8[>..] = [];
                err = squid_reuse_purity_diagnostics::format(loaded.symbols, module_name[..], item.purity.value, formatted);
                if err == squid_error::Error.none {
                    var actual = publication;
                    actual.message = formatted[..];
                    err = pushPublishedOne(buf, path, "check-project", loaded.unit(item.unit).source, actual, item.purity.value);
                }
            }
        } else {
            var sym = item.symbol;
            if item.detail.present {
                sym = 0;
            }
            if sym == 0 {
                err = pushBasic(buf, path, "check-project", item.codeName(), item.span.start, item.span.end, item.message());
            } else {
                var full: u8[>..] = [];
                full.append(item.message());
                let code = item.codeName();
                if code == "unknown_intrinsic" || code == "unknown_record_field" {
                    full.push(' ');
                } else {
                    full.append(": ");
                }
                full.append(loaded.symbols.get(sym));
                err = pushBasic(buf, path, "check-project", code, item.span.start, item.span.end, full[..]);
            }
        }
        if err != squid_error::Error.none {
            return err;
        }
    }
    return squid_error::Error.none;
}

fn appendLowerDiagnostics(buf: CheckDiagBuffer&, filename: const u8[:], module: const squid_check_core::Module&) -> Error {
    if module.diagnostics.len == 0 {
        return squid_error::Error.none;
    }
    var origins: squid_check_uniqueness::OriginInfo[>..<] = [];
    squid_check_uniqueness::explain(module, origins);
    for item in module.diagnostics {
        var matched = false;
        var origin = squid_check_uniqueness::OriginInfo{..};
        for candidate in origins {
            if candidate.code == item.code && candidate.span.start == item.span.start && candidate.span.end == item.span.end &&
               (candidate.has_origin || candidate.subject_end > candidate.subject_start) {
                origin = candidate;
                matched = true;
                break;
            }
        }
        let code = squid_reuse_partial_dependency::coreCodeName(item.code);
        var err = squid_error::Error.none;
        if matched {
            var tmp: u8[>..] = [];
            err = squid_json::toBytes(CheckLowerDiagnostic{
                filename: filename,
                code: code,
                start: item.span.start,
                end: item.span.end,
                message: item.message(),
                origin_kind: origin.origin_kind,
                origin_start: origin.origin_start,
                origin_end: origin.origin_end,
                subject_start: origin.subject_start,
                subject_end: origin.subject_end,
                holder_start: origin.holder_start,
                holder_end: origin.holder_end,
                ..
            }, tmp);
            if err == squid_error::Error.none {
                appendJsonObject(buf, tmp[..]);
            }
        } else {
            err = pushBasic(buf, filename, "lower", code, item.span.start, item.span.end, item.message());
        }
        if err != squid_error::Error.none {
            return err;
        }
    }
    return squid_error::Error.none;
}

fn appendLoadDiagnostics(buf: CheckDiagBuffer&, entry_path: const u8[:], loaded: const squid_reuse_project::Project&) -> Error {
    for item in loaded.diagnostics.items {
        let path = if item.unit != 0 { loaded.filename(item.unit) } else { entry_path };
        var err = squid_error::Error.none;
        if item.publication.present {
            let unit .= loaded.unit(item.unit);
            if item.parse_code.present {
                err = pushPublished(buf, path, "parse-project", unit.source, item.publication.value, unit.tree.diagnostics.items);
            } else {
                err = pushPublished(buf, path, "parse-project", unit.source, item.publication.value, item.lexical_details);
            }
        } else {
            err = pushBasic(buf, path, "parse-project", item.codeName(), item.span.start, item.span.end, item.message());
        }
        if err != squid_error::Error.none {
            return err;
        }
    }
    return squid_error::Error.none;
}

fn appendIndexFailure(buf: CheckDiagBuffer&, filename: const u8[:], unit: const squid_check_core::Module&, failure: squid_index_proofs::Failure) -> Error {
    let source = unit.span(failure.node);
    let code = if failure.impossible { "array_bounds" } else { "index_proof_required" };
    let message = if failure.impossible {
        "Index is outside the collection's bounds"
    } else {
        "Indexed access needs a bounds proof. Use a bounds guard, a range ending at the collection length, or a fallible accessor."
    };
    return pushBasic(buf, filename, "check-project", code, source.start, source.end, message);
}

// Fast incremental check when `cache` holds all unchanged dependencies and
// `prepared` holds the parsed entry module.
fn checkFromCache(
    cache: squid_reuse_editor_cache::Cache&,
    prepared: squid_reuse_editor_cache::PreparedEntry&,
    entry_path: const u8[:],
    entry_source: const u8[:],
    buf: CheckDiagBuffer&
) -> bool, Error {
    let entry_id = cache.source.entry;
    let range = cache.source.units.items[entry_id - 1].imports;
    let saved_symbols = cache.source.symbols;
    let saved_tree = cache.source.units.items[entry_id - 1].tree;
    let saved_src = cache.source.units.items[entry_id - 1].source;
    var saved_imports: squid_reuse_project::Import[>..<] = [];
    for edge in cache.source.imports.items[range.start..range.start + range.len] {
        saved_imports.push(edge);
    }

    cache.source.symbols = squid_parse_symbols::canonical(prepared.symbols);
    cache.source.units.items[entry_id - 1].tree = squid_parse_ast::canonical(prepared.tree);
    cache.source.units.items[entry_id - 1].source = entry_source;
    for i in 0..range.len {
        cache.source.imports.items[range.start + i] = prepared.imports[i];
    }

    var handled = false;
    var failure = squid_error::Error.none;
    var entry_core_owned = default<squid_reuse_dependency_payload::Owned<squid_check_core::Module>>();
    var has_entry_core = false;

    var engine, eerr = squid_reuse_project_check::initEngine(cache.source, squid_reuse_project_check::Editor.none);
    if eerr != squid_error::Error.none {
        failure = eerr;
    } else {
        let checked_ok, cerr = cache.checkEntryOnly(engine);
        if cerr != squid_error::Error.none {
            engine.deinit();
            failure = cerr;
        } else if !checked_ok {
            engine.deinit();
        } else {
            var checked = squid_reuse_project_check::finishProject(engine);
            engine.deinit();
            if checked.diagnostics.len != 0 {
                failure = appendProjectCheckDiagnostics(buf, entry_path, cache.source, checked);
                if failure == squid_error::Error.none {
                    handled = true;
                }
            } else if entry_id <= checked.modules.len && checked.modules[entry_id - 1].present {
                let lowered, lerr = squid_check_core_builder::lowerWithOrigins(
                    cache.source.unit(entry_id).tree,
                    cache.source.symbols,
                    checked.module(entry_id).checked,
                    squid_reuse_project_check::moduleOrigins(cache.source),
                    true
                );
                if lerr != squid_error::Error.none {
                    failure = lerr;
                } else {
                    entry_core_owned = lowered;
                    entry_core_owned.value.unit = entry_id;
                    has_entry_core = true;
                    if entry_core_owned.value.diagnostics.len != 0 {
                        failure = appendLowerDiagnostics(buf, entry_path, entry_core_owned.value);
                        if failure == squid_error::Error.none {
                            handled = true;
                        }
                    } else {
                        handled = true;
                    }
                }
            } else {
                handled = true;
            }
            checked.deinit();
        }
    }

    // Restore `cache.source` before potentially calling `cache.ensureDepCores()`.
    cache.source.symbols = saved_symbols;
    cache.source.units.items[entry_id - 1].tree = saved_tree;
    cache.source.units.items[entry_id - 1].source = saved_src;
    for i in 0..range.len {
        cache.source.imports.items[range.start + i] = saved_imports[i];
    }

    if handled && failure == squid_error::Error.none && has_entry_core && buf.count == 0 && !squid_config_state::runtime_index_checks {
        let cores_ok, cerr = cache.ensureDepCores();
        if cerr != squid_error::Error.none {
            failure = cerr;
            handled = false;
        } else if !cores_ok {
            // A dependency had a lowering error; fall back to full check to surface it.
            handled = false;
        } else {
            var units: squid_check_core::Module[>..] = [];
            for c in cache.dep_cores {
                units.push(c);
            }
            units[entry_id - 1] = squid_reuse_dependency_owned_headers::canonical(entry_core_owned.owner, entry_core_owned.value);
            squid_direct_proven::reset();
            let proof_fail, perr = squid_index_proofs::check(units[..], units[entry_id - 1]);
            if perr != squid_error::Error.none {
                failure = perr;
                handled = false;
            } else if proof_fail.node != 0 {
                failure = appendIndexFailure(buf, entry_path, units[entry_id - 1], proof_fail);
                if failure != squid_error::Error.none {
                    handled = false;
                }
            }
        }
    }

    if has_entry_core {
        entry_core_owned.owner.release();
    }
    return handled, failure;
}

// Fast syntax-error reporting for the entry file without reloading dependencies.
fn appendEntrySyntaxError(buf: CheckDiagBuffer&, entry_path: const u8[:], entry_source: const u8[:]) -> bool, Error {
    var tokens: squid_parse_token::Token[>..<] = [];
    var comments: squid_parse_token::Token[>..<] = [];
    var lexical: squid_parse_lexer::Diagnostic[>..<] = [];
    var lexed = squid_parse_lexer::init(tokens, comments, lexical);
    let lerr = squid_parse_lexer::lex(entry_source, lexed);
    if lerr != squid_error::Error.none {
        return false, lerr;
    }
    if lexical.len != 0 {
        let first = lexical[0];
        let pub_ = squid_parse_syntax_diagnostics::lexical(tokens[..], first);
        let err = pushPublished(buf, entry_path, "parse-project", entry_source, pub_, lexical[..]);
        return err == squid_error::Error.none, err;
    }
    var pool, perr = squid_parse_symbols::initPooled();
    if perr != squid_error::Error.none {
        return false, perr;
    }
    var tree, terr = squid_parse_ast::initPooled();
    if terr != squid_error::Error.none {
        pool.deinit();
        return false, terr;
    }
    let parse_err = squid_parse_parser::parse(entry_source, tokens[..], pool, tree);
    if parse_err != squid_error::Error.none {
        tree.deinit();
        pool.deinit();
        return false, parse_err;
    }
    var emitted = false;
    var err = squid_error::Error.none;
    if tree.diagnostics.len != 0 {
        let first = tree.diagnostics.items[0];
        let pub_, perr2 = squid_parse_syntax_diagnostics::parse(tokens[..], first);
        if perr2 != squid_error::Error.none {
            err = perr2;
        } else {
            err = pushPublished(buf, entry_path, "parse-project", entry_source, pub_, tree.diagnostics.items);
            emitted = err == squid_error::Error.none;
        }
    }
    tree.deinit();
    pool.deinit();
    return emitted, err;
}

fn checkUncached(opened: OpenProject&, loaded: squid_reuse_project::Project&, buf: CheckDiagBuffer&) -> Error {
    var executor = squid_reuse_project_check::Workers{..};
    var checked, cerr = squid_reuse_project_check::checkProject(executor, loaded);
    if cerr != squid_error::Error.none {
        return cerr;
    }
    if checked.diagnostics.len != 0 {
        let err = appendProjectCheckDiagnostics(buf, opened.entry, loaded, checked);
        checked.deinit();
        return err;
    }
    let count = loaded.units.len;
    var units: squid_check_core::Module[>..] = [];
    var owners: Owner[>..<] = [];
    var err = squid_error::Error.none;
    var lowered_ok = true;
    for index in 0..count {
        let id = (index + 1) as u32;
        let unit .= loaded.unit(id);
        let lowered, lerr = squid_check_core_builder::lowerWithOrigins(
            unit.tree,
            loaded.symbols,
            checked.module(id).checked,
            squid_reuse_project_check::moduleOrigins(loaded),
            true
        );
        if lerr != squid_error::Error.none {
            err = lerr;
            lowered_ok = false;
            break;
        }
        var ir = lowered;
        ir.value.unit = id;
        units.push(squid_reuse_dependency_owned_headers::canonical(ir.owner, ir.value));
        owners.push(ir.owner);
        if ir.value.diagnostics.len != 0 {
            err = appendLowerDiagnostics(buf, loaded.filename(id), ir.value);
            lowered_ok = false;
            break;
        }
    }
    checked.deinit();
    if err == squid_error::Error.none && lowered_ok && !squid_config_state::runtime_index_checks {
        squid_direct_proven::reset();
        for index in 0..count {
            let id = (index + 1) as u32;
            let unit .= loaded.unit(id);
            if unit.is_std || id == loaded.prelude_unit {
                continue;
            }
            let proof_fail, perr = squid_index_proofs::check(units[..], units[index]);
            if perr != squid_error::Error.none {
                err = perr;
                break;
            }
            if proof_fail.node != 0 {
                err = appendIndexFailure(buf, loaded.filename(id), units[index], proof_fail);
                break;
            }
        }
    }
    for &o in owners {
        o.release();
    }
    return err;
}

fn checkProjectRequest(writer: squid_io::Writer, opened: OpenProject&, request: Request, sources: const Source[:]) -> Error {
    var assets: squid_backend_native_assets::Candidate? = null;
    if opened.assets.present {
        let candidate, err = opened.assets.value.prepare(opened.entry, sources, []);
        if err != squid_error::Error.none {
            if assets { assets.deinit(); }
            if err == squid_error::Error.out_of_memory { return err; }
            var buf = CheckDiagBuffer{};
            initBuffer(buf);
            let _ = pushBasic(buf, opened.entry, "check-project", squid_error::error_name(err), 0, 0, "Unable to prepare native asset inputs");
            finishBuffer(buf);
            return reply(writer, CheckReply{id: request.id, revision: opened.revisions, success: false, diagnostics: squid_reuse_dependency_consumer::Details{buf.bytes[..]}, ..}, []);
        }
        assert(candidate);
        assets .= candidate;
        if assets.issue.present {
            let found = assets.issue.value;
            var buf = CheckDiagBuffer{};
            initBuffer(buf);
            let _ = pushBasic(buf, found.filename, "asset", found.code, found.start, found.end, found.message);
            finishBuffer(buf);
            assets.deinit();
            return reply(writer, CheckReply{id: request.id, revision: opened.revisions, success: false, diagnostics: squid_reuse_dependency_consumer::Details{buf.bytes[..]}, ..}, []);
        }
    }
    var merged: Source[>..] = [];
    let complete_sources = composeSources(sources, assets, merged);
    var snapshot, serr = squid_reuse_revision_inputs::initWithSources(opened.options_owner.options(), complete_sources);
    if serr != squid_error::Error.none {
        if assets { assets.deinit(); }
        if serr == squid_error::Error.out_of_memory { return serr; }
        var buf = CheckDiagBuffer{};
        initBuffer(buf);
        let _ = pushBasic(buf, opened.entry, "check-project", squid_error::error_name(serr), 0, 0, "Compiler operation failed");
        finishBuffer(buf);
        return reply(writer, CheckReply{id: request.id, revision: opened.revisions, success: false, diagnostics: squid_reuse_dependency_consumer::Details{buf.bytes[..]}, ..}, []);
    }

    var buf = CheckDiagBuffer{};
    initBuffer(buf);
    var done = false;
    var err = squid_error::Error.none;

    // 1. Fast cache-hit path: verify deps unchanged, parse ONLY entry, check ONLY entry.
    if opened.editor_cache.active() {
        let entry_canon, ec_err = snapshot.canonical(opened.entry);
        if ec_err == squid_error::Error.out_of_memory {
            err = ec_err;
        } else if ec_err == squid_error::Error.none && entry_canon == opened.editor_cache.source.filename(opened.editor_cache.source.entry) {
            let unchanged, uerr = opened.editor_cache.dependenciesUnchanged(snapshot);
            if uerr != squid_error::Error.none {
                err = uerr;
            } else if unchanged {
                let entry_bytes, rerr = snapshot.read(entry_canon);
                if rerr == squid_error::Error.out_of_memory {
                    err = rerr;
                } else if rerr == squid_error::Error.none {
                    var prepared = squid_reuse_editor_cache::PreparedEntry{};
                    let ready, perr = opened.editor_cache.prepareEntry(snapshot, entry_canon, entry_bytes, prepared);
                    if perr != squid_error::Error.none {
                        prepared.deinit();
                        err = perr;
                    } else if ready {
                        let handled, cerr = checkFromCache(opened.editor_cache, prepared, entry_canon, entry_bytes, buf);
                        prepared.deinit();
                        err = cerr;
                        done = handled;
                    } else if prepared.has_lex_or_parse_error {
                        prepared.deinit();
                        let emitted, lerr = appendEntrySyntaxError(buf, entry_canon, entry_bytes);
                        err = lerr;
                        done = emitted;
                    } else {
                        prepared.deinit();
                    }
                }
            }
        }
    }

    // 2. Cold miss / import graph change / dependency edit: load once, populate cache, check entry.
    if !done && err == squid_error::Error.none {
        var provider = snapshot.provider();
        var previous: const squid_reuse_project::Project? = null;
        if opened.editor_cache.active() {
            previous .= opened.editor_cache.source;
        }
        let loaded_res, lerr = squid_reuse_project::loadWithInputsAndPrevious(opened.entry, snapshot.options(), provider, previous);
        if lerr != squid_error::Error.none {
            err = lerr;
        } else {
            var loaded = loaded_res;
            if loaded.diagnostics.len != 0 {
                err = appendLoadDiagnostics(buf, opened.entry, loaded);
                loaded.deinit();
                done = err == squid_error::Error.none;
            } else {
                let entry_path = opened.entry;
                let populated, pop_err = opened.editor_cache.populate(loaded);
                if pop_err != squid_error::Error.none {
                    loaded.deinit();
                    err = pop_err;
                } else if populated {
                    let cached_entry = opened.editor_cache.source.filename(opened.editor_cache.source.entry);
                    let entry_bytes, rerr = snapshot.read(cached_entry);
                    if rerr == squid_error::Error.none {
                        var prepared = squid_reuse_editor_cache::PreparedEntry{};
                        let ready, perr = opened.editor_cache.prepareEntry(snapshot, cached_entry, entry_bytes, prepared);
                        if perr != squid_error::Error.none {
                            prepared.deinit();
                            err = perr;
                        } else if ready {
                            let handled, cerr = checkFromCache(opened.editor_cache, prepared, cached_entry, entry_bytes, buf);
                            prepared.deinit();
                            err = cerr;
                            done = handled;
                        } else {
                            prepared.deinit();
                        }
                    } else if rerr == squid_error::Error.out_of_memory {
                        err = rerr;
                    }
                    if !done && err == squid_error::Error.none {
                        var provider2 = snapshot.provider();
                        let reloaded, rerr2 = squid_reuse_project::loadWithInputsAndPrevious(entry_path, snapshot.options(), provider2, opened.editor_cache.source);
                        if rerr2 != squid_error::Error.none {
                            err = rerr2;
                        } else {
                            var loaded2 = reloaded;
                            err = checkUncached(opened, loaded2, buf);
                            loaded2.deinit();
                            done = err == squid_error::Error.none;
                        }
                    }
                } else {
                    err = checkUncached(opened, loaded, buf);
                    loaded.deinit();
                    done = err == squid_error::Error.none;
                }
            }
        }
    }

    snapshot.deinit();
    if assets {
        assets.deinit();
    }

    if err != squid_error::Error.none {
        if err == squid_error::Error.out_of_memory {
            return err;
        }
        initBuffer(buf);
        let _ = pushBasic(buf, opened.entry, "check-project", squid_error::error_name(err), 0, 0, "Compiler operation failed");
    }
    finishBuffer(buf);
    return reply(writer, CheckReply{
        id: request.id,
        revision: opened.revisions,
        success: buf.count == 0,
        diagnostics: squid_reuse_dependency_consumer::Details{buf.bytes[..]},
        ..
    }, []);
}
