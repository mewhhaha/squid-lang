use super::*;

// ===========================================================================
// 1. Signature Help (`textDocument/signatureHelp`)
// ===========================================================================

fn extract_curried_param_labels(sig: &str) -> Vec<String> {
    // Strip leading `private`/`io`/`func`/`const` + function name if this is a decl header.
    let mut s = sig.trim();
    if let Some(idx) = s.find("=>") {
        s = s[..idx].trim();
    }
    // Strip trailing `where { ... }` at depth 0.
    s = strip_where_and_effects(s);

    // Intrinsic signatures from `spec_docs.rs`, e.g. `@array.fill (count: U32) (val: a): #[a]`
    if s.starts_with('@') {
        let mut rest = match s.find(|c: char| c.is_ascii_whitespace()) {
            Some(pos) => s[pos..].trim_start(),
            None => return Vec::new(),
        };
        // Strip top-level `: RetType`
        let mut depth = 0i32;
        for (i, ch) in rest.char_indices() {
            match ch {
                '(' | '[' | '{' => depth += 1,
                ')' | ']' | '}' => depth -= 1,
                ':' if depth == 0 => {
                    rest = rest[..i].trim();
                    break;
                }
                _ => {}
            }
        }
        // Extract space-separated top-level atoms (`(param: Type)` or bare words)
        let mut out = Vec::new();
        let bytes = rest.as_bytes();
        let mut i = 0usize;
        while i < bytes.len() {
            while i < bytes.len() && bytes[i].is_ascii_whitespace() {
                i += 1;
            }
            if i >= bytes.len() {
                break;
            }
            let start = i;
            let mut d = 0i32;
            while i < bytes.len() {
                match bytes[i] {
                    b'(' | b'[' | b'{' => d += 1,
                    b')' | b']' | b'}' => d -= 1,
                    b if b.is_ascii_whitespace() && d == 0 => break,
                    _ => {}
                }
                i += 1;
            }
            let seg = rest[start..i].trim();
            if !seg.is_empty() && seg != "->" {
                out.push(seg.to_string());
            }
        }
        return out;
    }

    // Check if `s` starts with a declaration keyword (`func`, `pub func`, `io`, `io func`).
    let is_decl_sig = s.starts_with("func ")
        || s.starts_with("pub func ")
        || s.starts_with("io ")
        || s.starts_with("pub io ");
    if is_decl_sig {
        let mut rest = s;
        for kw in ["private ", "public ", "pub ", "io ", "func "] {
            while let Some(r) = rest.strip_prefix(kw) {
                rest = r.trim_start();
            }
        }
        // Skip function name token (including qualified `Type.method` or operator `(|>)`).
        if let Some(after_name) = rest.find(|c: char| c.is_ascii_whitespace()) {
            rest = rest[after_name..].trim_start();
        } else {
            return Vec::new();
        }
        // Strip top-level return annotation `: RetType` after the last parameter.
        let mut depth = 0i32;
        let mut ret_colon = None;
        for (i, ch) in rest.char_indices() {
            match ch {
                '(' | '[' | '{' => depth += 1,
                ')' | ']' | '}' => depth -= 1,
                ':' if depth == 0 => {
                    ret_colon = Some(i);
                    break;
                }
                _ => {}
            }
        }
        let params_part = match ret_colon {
            Some(c) => rest[..c].trim(),
            None => rest.trim(),
        };
        if params_part.is_empty() {
            return Vec::new();
        }
        // Split on top-level `->`.
        let mut out = Vec::new();
        let bytes = params_part.as_bytes();
        let mut d = 0i32;
        let mut start = 0usize;
        let mut i = 0usize;
        while i < bytes.len() {
            match bytes[i] {
                b'(' | b'[' | b'{' => d += 1,
                b')' | b']' | b'}' => d -= 1,
                b'-' if d == 0 && i + 1 < bytes.len() && bytes[i + 1] == b'>' => {
                    let seg = params_part[start..i].trim();
                    if !seg.is_empty() {
                        out.push(seg.to_string());
                    }
                    i += 2;
                    start = i;
                    continue;
                }
                _ => {}
            }
            i += 1;
        }
        let tail = params_part[start..].trim();
        if !tail.is_empty() {
            out.push(tail.to_string());
        }
        return out;
    }

    // Otherwise treat `sig` as a type signature `A -> B -> C` (all but last are parameters).
    let parts = split_curried_arrows(s);
    if parts.len() >= 2 {
        parts[..parts.len() - 1].to_vec()
    } else {
        Vec::new()
    }
}

/// Find the active curried call `(callee_name, qualifier, callee_end_offset, active_param_index)`
/// at byte offset `off` on the current line.
fn find_active_call_at(source: &str, off: usize) -> Option<(String, Option<String>, usize, usize)> {
    let (ls, _) = line_bounds_at(source, off);
    let prefix = &source[ls..off.min(source.len())];
    if prefix.trim().is_empty() {
        return None;
    }
    let toks = lex_source(prefix);
    if toks.is_empty() {
        return None;
    }

    // Find the start of the innermost open `(` / `[` / `{` or expression boundary before cursor.
    let mut paren_stack: Vec<usize> = Vec::new();
    for (idx, t) in toks.iter().enumerate() {
        if t.kind == TokKind::Symbol {
            match t.text.as_str() {
                "(" | "[" | "{" => paren_stack.push(idx),
                ")" | "]" | "}" => {
                    paren_stack.pop();
                }
                _ => {}
            }
        }
    }
    let scope_start = paren_stack.last().map_or(0, |&i| i + 1);

    // Within `toks[scope_start..]`, find the last top-level expression separator
    // (such as `=`, `:=`, `=>`, `|>`, `,`, `;`, `return`, `if`, `then`, `else`, binary op).
    let mut depth = 0i32;
    let mut call_start = scope_start;
    let mut piped_in = false;
    for (idx, t) in toks.iter().enumerate().skip(scope_start) {
        if t.kind == TokKind::Symbol {
            match t.text.as_str() {
                "(" | "[" | "{" => {
                    depth += 1;
                    continue;
                }
                ")" | "]" | "}" => {
                    depth -= 1;
                    continue;
                }
                _ => {}
            }
        }
        if depth != 0 {
            continue;
        }
        let is_pipe = t.kind == TokKind::Symbol && t.text == "|>";
        let is_sep = is_pipe
            || (t.kind == TokKind::Symbol
                && matches!(
                    t.text.as_str(),
                    "=" | ":="
                        | "=>"
                        | "->"
                        | "<-"
                        | "<~"
                        | ","
                        | ";"
                        | ":"
                        | "+"
                        | "-"
                        | "*"
                        | "/"
                        | "%"
                        | "=="
                        | "!="
                        | "<"
                        | "<="
                        | ">"
                        | ">="
                        | "&"
                        | "|"
                        | "^"
                        | "<<"
                        | ">>"
                        | ".."
                        | "..="
                        | "..<"
                ))
            || (t.kind == TokKind::Ident
                && matches!(
                    t.text.as_str(),
                    "let" | "const" | "return" | "if" | "then" | "else" | "case" | "of" | "in"
                        | "use" | "and" | "or" | "for" | "while" | "break" | "continue" | "func" | "io" | "type"
                ));
        if is_sep {
            call_start = idx + 1;
            piped_in = is_pipe;
        }
    }

    if call_start >= toks.len() {
        return None;
    }

    // Parse the callee head at `call_start`:
    // Supports `name`, `qual.name`, `@intrinsic` / `@ns.op`, `$Ctor`.
    let mut cur = call_start;
    let (callee_name, qualifier, callee_end_rel) = if toks[cur].kind == TokKind::Symbol
        && toks[cur].text == "@"
        && cur + 1 < toks.len()
    {
        let mut full = format!("@{}", toks[cur + 1].text);
        let mut end = toks[cur + 1].end;
        cur += 2;
        while cur + 1 < toks.len() && toks[cur].text == "." && toks[cur + 1].kind == TokKind::Ident
        {
            full.push('.');
            full.push_str(&toks[cur + 1].text);
            end = toks[cur + 1].end;
            cur += 2;
        }
        (full, None, end)
    } else if toks[cur].kind == TokKind::Ident {
        let first = toks[cur].text.clone();
        let first_end = toks[cur].end;
        cur += 1;
        if cur + 1 < toks.len() && toks[cur].text == "." && toks[cur + 1].kind == TokKind::Ident {
            let member = toks[cur + 1].text.clone();
            let end = toks[cur + 1].end;
            cur += 2;
            (member, Some(first), end)
        } else {
            (first, None, first_end)
        }
    } else {
        return None;
    };

    // Require cursor to be past the callee (whitespace after callee, or already typing args).
    let trailing_space = prefix
        .as_bytes()
        .last()
        .is_some_and(|b| *b == b' ' || *b == b'\t');
    if cur == toks.len() && !trailing_space && !piped_in {
        return None;
    }

    // Count top-level argument atoms already present after `cur`.
    let mut arg_count = if piped_in { 1usize } else { 0usize };
    let mut i = cur;
    while i < toks.len() {
        if toks[i].kind == TokKind::Symbol && matches!(toks[i].text.as_str(), "(" | "[" | "{") {
            let mut d = 1i32;
            i += 1;
            while i < toks.len() && d > 0 {
                if toks[i].kind == TokKind::Symbol {
                    match toks[i].text.as_str() {
                        "(" | "[" | "{" => d += 1,
                        ")" | "]" | "}" => d -= 1,
                        _ => {}
                    }
                }
                i += 1;
            }
            arg_count += 1;
        } else if toks[i].kind == TokKind::Symbol && matches!(toks[i].text.as_str(), "#" | "%" | "~" | "&" | "$" | "^" | "-")
            && i + 1 < toks.len()
            && toks[i].end == toks[i + 1].start
        {
            // Prefix sigil attached to next atom (`#[...]`, `$Just`, `-1`, `&xs`) — skip prefix.
            i += 1;
        } else {
            let mut end = toks[i].end;
            i += 1;
            // Absorb postfix `.field` and `[idx]` on the same argument atom.
            while i < toks.len() && toks[i].start == end {
                if toks[i].text == "." && i + 1 < toks.len() {
                    end = toks[i + 1].end;
                    i += 2;
                } else if toks[i].text == "[" {
                    let mut d = 1i32;
                    i += 1;
                    while i < toks.len() && d > 0 {
                        if toks[i].text == "[" {
                            d += 1;
                        } else if toks[i].text == "]" {
                            d -= 1;
                        }
                        if i < toks.len() {
                            end = toks[i].end;
                        }
                        i += 1;
                    }
                } else {
                    break;
                }
            }
            arg_count += 1;
        }
    }

    // If cursor is still typing an argument (no trailing space), active param is `arg_count - 1`.
    let active_param = if !trailing_space && arg_count > if piped_in { 1 } else { 0 } {
        arg_count - 1
    } else {
        arg_count
    };

    Some((callee_name, qualifier, ls + callee_end_rel, active_param))
}

fn load_prelude_module(
    tc: &Toolchain,
    current_file: &Path,
    extra_opts: &[String],
    index: &mut WorkspaceIndex,
) -> Option<IndexedModule> {
    let resolved = resolve_project_opts(tc, current_file, extra_opts);
    let prelude_path = PathBuf::from(&resolved.std_root).join("prelude.sq");
    index.load_module(&prelude_path, "std/prelude")
}

pub(super) fn build_signature_help_json(
    tc: &Toolchain,
    doc: &OpenDoc,
    open_docs: &BTreeMap<String, OpenDoc>,
    line: usize,
    col: usize,
    extra_opts: &[String],
    serve: &mut Option<ServeSession>,
    index: &mut WorkspaceIndex,
) -> String {
    let off = utf16_pos_to_byte_offset(&doc.text, line, col);
    let Some((callee, qual, callee_end, active_param)) = find_active_call_at(&doc.text, off) else {
        return "null".to_string();
    };

    let mut sig_label: Option<String> = None;
    let mut doc_text = String::new();

    // 1. Intrinsic (`@array.fill`, `@storage.push`, ...)
    if callee.starts_with('@') {
        if let Some((sig, desc, _)) = lookup_intrinsic_doc(&callee) {
            sig_label = Some(sig.to_string());
            doc_text = desc.to_string();
        }
    } else {
        let tokens = lex_source(&doc.text);
        let local_decls = parse_declarations(&doc.text, &tokens);
        let imports = parse_imports(&doc.text, &tokens);

        // 2. Qualified `alias.func` or `Type.method`
        if let Some(q) = &qual {
            let full_name = format!("{q}.{callee}");
            if let Some(d) = local_decls.iter().find(|d| d.name == full_name) {
                sig_label = Some(d.signature.clone());
                doc_text = d.doc.clone();
            }
            if sig_label.is_none() {
                for imp in &imports {
                    if let ImportKind::Namespace { alias, .. } = &imp.kind
                        && alias == q
                        && let Some(m) =
                            index.resolve_import_path(tc, &doc.path, &imp.path, extra_opts)
                        && let Some(d) = m.decls.iter().find(|d| d.name == callee)
                    {
                        sig_label = Some(d.signature.clone());
                        doc_text = d.doc.clone();
                        break;
                    }
                }
            }
            if sig_label.is_none()
                && let Some(pre) = load_prelude_module(tc, &doc.path, extra_opts, index)
                && let Some(d) = pre.decls.iter().find(|d| d.name == full_name)
            {
                sig_label = Some(d.signature.clone());
                doc_text = d.doc.clone();
            }
        } else {
            // 3. Unqualified local declaration
            if let Some(d) = local_decls
                .iter()
                .find(|d| d.name == callee && matches!(d.kind.as_str(), "func" | "io" | "const"))
            {
                sig_label = Some(d.signature.clone());
                doc_text = d.doc.clone();
            }
            // 4. Named import
            if sig_label.is_none() {
                for imp in &imports {
                    if let ImportKind::Named { bindings: items, .. } = &imp.kind {
                        for item in items {
                            if item.local_name == callee
                                && let Some(m) =
                                    index.resolve_import_path(tc, &doc.path, &imp.path, extra_opts)
                                && let Some(d) = m.decls.iter().find(|d| d.name == item.original_name)
                            {
                                sig_label = Some(d.signature.clone());
                                doc_text = d.doc.clone();
                                break;
                            }
                        }
                    }
                    if sig_label.is_some() {
                        break;
                    }
                }
            }
            // 5. Prelude declaration
            if sig_label.is_none()
                && let Some(pre) = load_prelude_module(tc, &doc.path, extra_opts, index)
                && let Some(d) = pre.decls.iter().find(|d| d.name == callee)
            {
                sig_label = Some(d.signature.clone());
                doc_text = d.doc.clone();
            }
        }

        // 6. Compiler-inferred signature via `serve-project` (for locals, trait methods, unannotated funcs)
        if sig_label.is_none()
            && let Some((_, ty)) = infer_type_via_serve(
                tc,
                doc,
                open_docs,
                &callee,
                callee_end,
                None,
                None,
                extra_opts,
                serve,
            )
            && ty.contains("->")
        {
            let full = match &qual {
                Some(q) => format!("{q}.{callee}: {ty}"),
                None => format!("{callee}: {ty}"),
            };
            sig_label = Some(full);
        }
    }

    let Some(label) = sig_label else {
        return "null".to_string();
    };
    let params = extract_curried_param_labels(&label);
    if params.is_empty() {
        return "null".to_string();
    }
    let clamped_active = active_param.min(params.len().saturating_sub(1));
    let param_json: Vec<String> = params
        .iter()
        .map(|p| format!("{{\"label\":{}}}", json_escape(p)))
        .collect();
    let doc_field = if doc_text.is_empty() {
        String::new()
    } else {
        format!(
            ",\"documentation\":{{\"kind\":\"markdown\",\"value\":{}}}",
            json_escape(&doc_text)
        )
    };
    format!(
        "{{\"signatures\":[{{\"label\":{}{doc_field},\"parameters\":[{}]}}],\"activeSignature\":0,\"activeParameter\":{clamped_active}}}",
        json_escape(&label),
        param_json.join(",")
    )
}

// ===========================================================================
// 2. Workspace Symbols (`workspace/symbol`)
// ===========================================================================

fn workspace_symbol_kind(kind: &str, sig: &str) -> u32 {
    match kind {
        "func" | "io" | "test" => 12, // Function
        "type" => {
            if sig.contains("is trait") || sig.contains("is contract") {
                11 // Interface
            } else if sig.contains("is data") {
                10 // Enum
            } else {
                23 // Struct
            }
        }
        "effect" => 24,   // Event
        "const" => 14,    // Constant
        "let" => 13,      // Variable
        "ctor" => 22,     // EnumMember
        _ => 13,
    }
}

fn symbol_query_score(name: &str, query_lower: &str) -> Option<u8> {
    if query_lower.is_empty() {
        return Some(2);
    }
    let name_lower = name.to_ascii_lowercase();
    if name_lower == query_lower {
        return Some(0);
    }
    if name_lower.starts_with(query_lower) {
        return Some(1);
    }
    if name_lower.contains(query_lower) {
        return Some(2);
    }
    // Fuzzy subsequence match.
    let mut qi = query_lower.bytes().peekable();
    for b in name_lower.bytes() {
        if qi.peek() == Some(&b) {
            qi.next();
        }
    }
    if qi.peek().is_none() { Some(3) } else { None }
}

pub(super) fn build_workspace_symbols_json(
    tc: &Toolchain,
    open_docs: &BTreeMap<String, OpenDoc>,
    query: &str,
    extra_opts: &[String],
    index: &mut WorkspaceIndex,
) -> String {
    let query_lower = query.trim().to_ascii_lowercase();
    let mut entries: Vec<(u8, String, u32, String, String, String)> = Vec::new();
    let mut seen_paths: BTreeSet<PathBuf> = BTreeSet::new();

    let mut push_decls = |source: &str, uri: &str, container: &str, decls: &[ParsedDecl]| {
        for d in decls {
            if !d.is_pub || d.name.is_empty() {
                continue;
            }
            if let Some(score) = symbol_query_score(&d.name, &query_lower) {
                let range = format_utf16_range(source, d.name_start, d.name_end);
                entries.push((
                    score,
                    d.name.clone(),
                    workspace_symbol_kind(&d.kind, &d.signature),
                    uri.to_string(),
                    range,
                    container.to_string(),
                ));
            }
            for c in &d.constructors {
                let cname = format!("${}", c.name);
                if let Some(score) = symbol_query_score(&c.name, &query_lower)
                    .or_else(|| symbol_query_score(&cname, &query_lower))
                {
                    let range = format_utf16_range(source, c.start, c.end);
                    entries.push((
                        score,
                        cname,
                        22, // EnumMember
                        uri.to_string(),
                        range,
                        d.name.clone(),
                    ));
                }
            }
        }
    };

    let mut anchor_path = PathBuf::from(".");
    for doc in open_docs.values() {
        anchor_path = doc.path.clone();
        let canon = fs::canonicalize(&doc.path).unwrap_or_else(|_| doc.path.clone());
        seen_paths.insert(canon);
        let tokens = lex_source(&doc.text);
        let decls = parse_declarations(&doc.text, &tokens);
        let container = doc
            .path
            .file_stem()
            .and_then(|s| s.to_str())
            .unwrap_or("")
            .to_string();
        push_decls(&doc.text, &doc.uri, &container, &decls);
    }

    // Index workspace & std modules relative to an open doc (or cwd).
    let modules = index.collect_importable_modules(tc, &anchor_path, extra_opts);
    for m in modules {
        let canon = fs::canonicalize(&m.path).unwrap_or_else(|_| m.path.clone());
        if !seen_paths.insert(canon) {
            continue;
        }
        let uri = path_to_uri(&m.path);
        push_decls(&m.source, &uri, &m.import_path, &m.decls);
    }
    if let Some(pre) = load_prelude_module(tc, &anchor_path, extra_opts, index) {
        let canon = fs::canonicalize(&pre.path).unwrap_or_else(|_| pre.path.clone());
        if seen_paths.insert(canon) {
            let uri = path_to_uri(&pre.path);
            push_decls(&pre.source, &uri, "std/prelude", &pre.decls);
        }
    }

    entries.sort_by(|a, b| a.0.cmp(&b.0).then_with(|| a.1.cmp(&b.1)));
    let items: Vec<String> = entries
        .into_iter()
        .take(200)
        .map(|(_, name, kind, uri, range, container)| {
            format!(
                "{{\"name\":{},\"kind\":{kind},\"location\":{{\"uri\":{},\"range\":{range}}},\"containerName\":{}}}",
                json_escape(&name),
                json_escape(&uri),
                json_escape(&container)
            )
        })
        .collect();
    format!("[{}]", items.join(","))
}

// ===========================================================================
// 3. Document Highlights (`textDocument/documentHighlight`)
// ===========================================================================

fn rebind_target_on_line(line: &str) -> Option<String> {
    let toks = lex_source(line);
    if let Some(tr) = crate::lint::parse_tuple_rebind_lhs(&toks) {
        return if tr.rebind_targets.len() == 1 {
            Some(toks[tr.rebind_targets[0]].text.clone())
        } else {
            None
        };
    }
    let idx = toks.iter().position(|t| t.kind == TokKind::Symbol && t.text == ":=")?;
    if idx >= 1 && toks[0].kind == TokKind::Ident {
        Some(toks[0].text.clone())
    } else {
        None
    }
}

fn is_tuple_rebind_target_at(line: &str, line_start: usize, tok_start: usize) -> bool {
    let toks = lex_source(line);
    let Some(tr) = crate::lint::parse_tuple_rebind_lhs(&toks) else {
        return false;
    };
    tr.rebind_targets
        .iter()
        .any(|&ti| line_start + toks[ti].start == tok_start)
}

pub(super) fn build_document_highlights_json(doc: &OpenDoc, line: usize, col: usize) -> String {
    let off = utf16_pos_to_byte_offset(&doc.text, line, col);
    let (raw_word, word_start, _word_end, qual) = word_span_at_byte(&doc.text, off);
    if raw_word.is_empty() || qual.is_some() {
        return "[]".to_string();
    }

    let tokens = lex_source(&doc.text);
    let decls = parse_declarations(&doc.text, &tokens);
    let enclosing = decls
        .iter()
        .find(|d| off >= d.decl_start && off <= d.decl_end);

    // If cursor is on an attached loop label (`for[lbl]`, `while[lbl]`, `break[lbl]`, `continue[lbl]`),
    // highlight only matching loop-label occurrences inside the enclosing declaration.
    if let Some((lbl_name, _, _, _)) = loop_label_at_offset(&tokens, off) {
        let (scope_start, scope_end) = match enclosing {
            Some(d) => (d.decl_start, d.decl_end),
            None => (0, doc.text.len()),
        };
        let mut lbl_highlights: Vec<(usize, usize, u8)> = Vec::new();
        for (kw_idx, kw) in tokens.iter().enumerate() {
            if kw.start < scope_start || kw.end > scope_end {
                continue;
            }
            if let Some((lbl_idx, _)) = crate::lint::attached_loop_label_at(&tokens, kw_idx) {
                let lbl = &tokens[lbl_idx];
                if lbl.text == lbl_name {
                    let kind = if matches!(kw.text.as_str(), "for" | "while") {
                        3
                    } else {
                        2
                    };
                    lbl_highlights.push((lbl.start, lbl.end, kind));
                }
            }
        }
        let items: Vec<String> = lbl_highlights
            .into_iter()
            .map(|(s, e, kind)| {
                let range = format_utf16_range(&doc.text, s, e);
                format!("{{\"range\":{range},\"kind\":{kind}}}")
            })
            .collect();
        return format!("[{}]", items.join(","));
    }

    // If cursor is on `self` inside `target := ... self ...`, resolve `target`!
    let target_name = if raw_word == "self" {
        let (ls, le) = line_bounds_at(&doc.text, word_start);
        match rebind_target_on_line(&doc.text[ls..le]) {
            Some(t) => t,
            None => return "[]".to_string(),
        }
    } else {
        raw_word.clone()
    };

    let is_local = enclosing.is_some()
        && find_local_binding_info(&doc.text, &decls, &target_name, off).is_some();

    let (scope_start, scope_end) = if is_local {
        let d = enclosing.unwrap();
        (d.decl_start, d.decl_end)
    } else {
        (0, doc.text.len())
    };

    let mut highlights: Vec<(usize, usize, u8)> = Vec::new();
    for (idx, tok) in tokens.iter().enumerate() {
        if tok.start < scope_start || tok.end > scope_end {
            continue;
        }
        if tok.kind != TokKind::Ident {
            continue;
        }
        // Skip field accesses `.name` unless it's a qualified top-level decl.
        let preceded_by_dot = idx > 0
            && tokens[idx - 1].kind == TokKind::Symbol
            && tokens[idx - 1].text == "."
            && tokens[idx - 1].end == tok.start;
        if preceded_by_dot || is_loop_label_token(&tokens, idx) {
            continue;
        }

        if tok.text == target_name {
            let is_for_binder = idx > 0
                && tokens[idx - 1].kind == TokKind::Ident
                && matches!(
                    tokens[idx - 1].text.as_str(),
                    "let" | "const" | "func" | "io" | "type" | "for"
                )
                || (idx >= 4
                    && tokens[idx - 4].kind == TokKind::Ident
                    && tokens[idx - 4].text == "for"
                    && crate::lint::attached_loop_label_at(&tokens, idx - 4)
                        .is_some_and(|(_, after)| after == idx));
            let (ls, le) = line_bounds_at(&doc.text, tok.start);
            let is_write = is_for_binder
                || (idx + 1 < tokens.len()
                    && tokens[idx + 1].kind == TokKind::Symbol
                    && tokens[idx + 1].text == ":=")
                || is_tuple_rebind_target_at(&doc.text[ls..le], ls, tok.start);
            highlights.push((tok.start, tok.end, if is_write { 3 } else { 2 }));
        } else if tok.text == "self" {
            let (ls, le) = line_bounds_at(&doc.text, tok.start);
            if rebind_target_on_line(&doc.text[ls..le]).as_deref() == Some(target_name.as_str()) {
                highlights.push((tok.start, tok.end, 2)); // Read of `target_name` via `self`
            }
        }
    }

    let items: Vec<String> = highlights
        .into_iter()
        .map(|(s, e, kind)| {
            let range = format_utf16_range(&doc.text, s, e);
            format!("{{\"range\":{range},\"kind\":{kind}}}")
        })
        .collect();
    format!("[{}]", items.join(","))
}

// ===========================================================================
// 4. Go-to Type Definition (`textDocument/typeDefinition`)
//    & Go-to Implementation (`textDocument/implementation`)
// ===========================================================================

fn extract_nominal_head(ty: &str) -> Option<String> {
    let mut clean = strip_where_and_effects(ty).trim();
    for prefix in ["own ", "*"] {
        while let Some(rest) = clean.strip_prefix(prefix) {
            clean = strip_outer_parens(rest.trim());
        }
    }
    // Unwrap container wrappers `#[T]`, `%[T]`, `~[T]`, `&[T]` to inspect inner nominal type.
    for prefix in ["#[", "%[", "~[", "&["] {
        if let Some(inner) = clean.strip_prefix(prefix).and_then(|s| s.strip_suffix(']')) {
            return extract_nominal_head(inner);
        }
    }
    // If function type, inspect its return type.
    let arrows = split_curried_arrows(clean);
    if arrows.len() >= 2 {
        return extract_nominal_head(arrows.last().unwrap());
    }
    let head = clean
        .split(|c: char| !c.is_ascii_alphanumeric() && c != '_' && c != '.')
        .next()
        .unwrap_or("");
    let simple = head.rsplit('.').next().unwrap_or(head);
    if !simple.is_empty() && simple.as_bytes()[0].is_ascii_uppercase() {
        Some(simple.to_string())
    } else {
        None
    }
}

pub(super) fn build_type_definition_json(
    tc: &Toolchain,
    doc: &OpenDoc,
    open_docs: &BTreeMap<String, OpenDoc>,
    line: usize,
    col: usize,
    extra_opts: &[String],
    serve: &mut Option<ServeSession>,
    index: &mut WorkspaceIndex,
) -> String {
    let off = utf16_pos_to_byte_offset(&doc.text, line, col);
    let (word, _ws, we, _qual) = word_span_at_byte(&doc.text, off);
    if word.is_empty() {
        return "null".to_string();
    }

    let tokens = lex_source(&doc.text);
    let local_decls = parse_declarations(&doc.text, &tokens);
    let imports = parse_imports(&doc.text, &tokens);
    let enclosing = local_decls
        .iter()
        .find(|d| off >= d.decl_start && off <= d.decl_end);
    let (_, cur_line_end) = line_bounds_at(&doc.text, off);
    let binding = find_local_binding_info(&doc.text, &local_decls, &word, cur_line_end);

    // If cursor is already on a nominal type name, look up that type directly;
    // otherwise check explicit type annotation first (preserves transparent type aliases),
    // then compiler-inferred type via `serve-project`, then local decl signature.
    let type_name = if word.as_bytes()[0].is_ascii_uppercase() {
        Some(word.clone())
    } else {
        binding
            .as_ref()
            .and_then(|b| b.explicit_type.as_deref())
            .and_then(extract_nominal_head)
            .or_else(|| {
                infer_type_via_serve(
                    tc,
                    doc,
                    open_docs,
                    &word,
                    we,
                    binding.as_ref(),
                    enclosing,
                    extra_opts,
                    serve,
                )
                .and_then(|(_, t)| extract_nominal_head(&t))
            })
            .or_else(|| {
                local_decls
                    .iter()
                    .find(|d| d.name == word)
                    .and_then(|d| extract_nominal_head(&d.signature))
            })
    };

    let Some(tname) = type_name else {
        return "null".to_string();
    };

    // 1. Local `type <Name>`
    if let Some(d) = local_decls
        .iter()
        .find(|d| d.name == tname && matches!(d.kind.as_str(), "type" | "effect" | "contract"))
    {
        let range = format_utf16_range(&doc.text, d.name_start, d.name_end);
        return format!("{{\"uri\":{},\"range\":{range}}}", json_escape(&doc.uri));
    }

    // 2. Imported modules
    for imp in &imports {
        if let Some(m) = index.resolve_import_path(tc, &doc.path, &imp.path, extra_opts)
            && let Some(d) = m
                .decls
                .iter()
                .find(|d| d.name == tname && matches!(d.kind.as_str(), "type" | "effect"))
        {
            let range = format_utf16_range(&m.source, d.name_start, d.name_end);
            return format!(
                "{{\"uri\":{},\"range\":{range}}}",
                json_escape(&path_to_uri(&m.path))
            );
        }
    }

    // 3. Prelude & workspace/std modules
    if let Some(pre) = load_prelude_module(tc, &doc.path, extra_opts, index)
        && let Some(d) = pre
            .decls
            .iter()
            .find(|d| d.name == tname && matches!(d.kind.as_str(), "type" | "effect"))
    {
        let range = format_utf16_range(&pre.source, d.name_start, d.name_end);
        return format!(
            "{{\"uri\":{},\"range\":{range}}}",
            json_escape(&path_to_uri(&pre.path))
        );
    }

    for m in index.collect_importable_modules(tc, &doc.path, extra_opts) {
        if let Some(d) = m
            .decls
            .iter()
            .find(|d| d.name == tname && matches!(d.kind.as_str(), "type" | "effect"))
        {
            let range = format_utf16_range(&m.source, d.name_start, d.name_end);
            return format!(
                "{{\"uri\":{},\"range\":{range}}}",
                json_escape(&path_to_uri(&m.path))
            );
        }
    }

    "null".to_string()
}

fn decl_implements_target(d: &ParsedDecl, target: &str) -> bool {
    if d.kind != "const" && !d.is_implement {
        return false;
    }
    // `const U32.Format: Format U32 = ...` or `const Array.FromIterator: ...`
    if let Some((lhs_ty, rhs_trait)) = d.name.rsplit_once('.')
        && (rhs_trait == target || lhs_ty == target)
    {
        return true;
    }
    // Or explicit annotation `: TraitName ...`
    if let Some(colon) = d.signature.find(':') {
        let after = d.signature[colon + 1..].trim();
        let head = after
            .split(|c: char| !c.is_ascii_alphanumeric() && c != '_')
            .next()
            .unwrap_or("");
        if head == target {
            return true;
        }
    }
    false
}

fn collect_implementations_for_name(
    tc: &Toolchain,
    doc: &OpenDoc,
    open_docs: &BTreeMap<String, OpenDoc>,
    target: &str,
    extra_opts: &[String],
    index: &mut WorkspaceIndex,
) -> Vec<(String, String)> {
    let mut locs: Vec<(String, String)> = Vec::new();
    let mut seen_paths: BTreeSet<PathBuf> = BTreeSet::new();

    for od in open_docs.values() {
        let canon = fs::canonicalize(&od.path).unwrap_or_else(|_| od.path.clone());
        seen_paths.insert(canon);
        let toks = lex_source(&od.text);
        let decls = parse_declarations(&od.text, &toks);
        for d in &decls {
            if decl_implements_target(d, target) {
                locs.push((
                    od.uri.clone(),
                    format_utf16_range(&od.text, d.name_start, d.name_end),
                ));
            }
        }
    }

    let cur_canon = fs::canonicalize(&doc.path).unwrap_or_else(|_| doc.path.clone());
    if seen_paths.insert(cur_canon) {
        let toks = lex_source(&doc.text);
        let decls = parse_declarations(&doc.text, &toks);
        for d in &decls {
            if decl_implements_target(d, target) {
                locs.push((
                    doc.uri.clone(),
                    format_utf16_range(&doc.text, d.name_start, d.name_end),
                ));
            }
        }
    }

    for m in index.collect_importable_modules(tc, &doc.path, extra_opts) {
        let canon = fs::canonicalize(&m.path).unwrap_or_else(|_| m.path.clone());
        if !seen_paths.insert(canon) {
            continue;
        }
        let uri = path_to_uri(&m.path);
        for d in &m.decls {
            if decl_implements_target(d, target) {
                locs.push((
                    uri.clone(),
                    format_utf16_range(&m.source, d.name_start, d.name_end),
                ));
            }
        }
    }

    if let Some(pre) = load_prelude_module(tc, &doc.path, extra_opts, index) {
        let canon = fs::canonicalize(&pre.path).unwrap_or_else(|_| pre.path.clone());
        if seen_paths.insert(canon) {
            let uri = path_to_uri(&pre.path);
            for d in &pre.decls {
                if decl_implements_target(d, target) {
                    locs.push((
                        uri.clone(),
                        format_utf16_range(&pre.source, d.name_start, d.name_end),
                    ));
                }
            }
        }
    }

    locs
}

pub(super) fn build_implementation_json(
    tc: &Toolchain,
    doc: &OpenDoc,
    open_docs: &BTreeMap<String, OpenDoc>,
    line: usize,
    col: usize,
    extra_opts: &[String],
    index: &mut WorkspaceIndex,
) -> String {
    let off = utf16_pos_to_byte_offset(&doc.text, line, col);
    let (word, _) = word_at_byte(&doc.text, off);
    if word.is_empty() || !word.as_bytes()[0].is_ascii_uppercase() {
        return "[]".to_string();
    }
    let locs = collect_implementations_for_name(tc, doc, open_docs, &word, extra_opts, index);
    let items: Vec<String> = locs
        .into_iter()
        .map(|(uri, range)| format!("{{\"uri\":{},\"range\":{range}}}", json_escape(&uri)))
        .collect();
    format!("[{}]", items.join(","))
}

// ===========================================================================
// 5. Folding Ranges (`textDocument/foldingRange`)
// ===========================================================================

pub(super) fn build_folding_ranges_json(doc: &OpenDoc) -> String {
    let raw_lines: Vec<&str> = doc.text.lines().collect();
    let n = raw_lines.len();
    let mut ranges: Vec<(usize, usize, &'static str)> = Vec::new();

    // 1. Consecutive `import` block.
    let mut i = 0usize;
    while i < n {
        if raw_lines[i].trim_start().starts_with("import ") {
            let start = i;
            let mut end = i;
            while i + 1 < n && raw_lines[i + 1].trim_start().starts_with("import ") {
                i += 1;
                end = i;
            }
            if end > start {
                ranges.push((start, end, "imports"));
            }
        }
        i += 1;
    }

    // 2. Consecutive comment blocks (`//` or `//!`).
    i = 0;
    while i < n {
        let tr = raw_lines[i].trim_start();
        if tr.starts_with("//") {
            let start = i;
            let mut end = i;
            while i + 1 < n && raw_lines[i + 1].trim_start().starts_with("//") {
                i += 1;
                end = i;
            }
            if end > start {
                ranges.push((start, end, "comment"));
            }
        }
        i += 1;
    }

    // 3. Indentation-based blocks (`func`, `io`, `test`, `case`, `for`, `if`, `else`, `do:`, `type ... =`, `{`, `#[`).
    for start in 0..n {
        let line = raw_lines[start];
        let trimmed = line.trim();
        if trimmed.is_empty() || trimmed.starts_with("//") || trimmed.starts_with("import ") {
            continue;
        }
        let base_indent = indent_of_line(line);
        let opens_block = trimmed.ends_with(':')
            || trimmed.ends_with("=>")
            || trimmed.ends_with(" of")
            || trimmed.ends_with('=')
            || trimmed.ends_with('{')
            || trimmed.ends_with('[');
        if !opens_block {
            continue;
        }
        let mut end = start;
        let mut j = start + 1;
        while j < n {
            let jl = raw_lines[j];
            if jl.trim().is_empty() {
                j += 1;
                continue;
            }
            let ji = indent_of_line(jl);
            if ji > base_indent {
                end = j;
                j += 1;
            } else {
                break;
            }
        }
        if end > start {
            ranges.push((start, end, "region"));
        }
    }

    let items: Vec<String> = ranges
        .into_iter()
        .map(|(s, e, kind)| {
            format!(
                "{{\"startLine\":{s},\"endLine\":{e},\"kind\":{}}}",
                json_escape(kind)
            )
        })
        .collect();
    format!("[{}]", items.join(","))
}

// ===========================================================================
// 6. Code Lens (`textDocument/codeLens`)
// ===========================================================================

pub(super) fn build_code_lens_json(
    tc: &Toolchain,
    doc: &OpenDoc,
    open_docs: &BTreeMap<String, OpenDoc>,
    extra_opts: &[String],
    index: &mut WorkspaceIndex,
) -> String {
    let tokens = lex_source(&doc.text);
    let decls = parse_declarations(&doc.text, &tokens);
    let mut lenses: Vec<String> = Vec::new();
    let file_str = doc.path.to_string_lossy().into_owned();

    for d in &decls {
        if d.kind == "test" {
            let range = format_utf16_range(&doc.text, d.decl_start, d.name_end.max(d.decl_start));
            let test_name = d.name.trim_matches('"');
            lenses.push(format!(
                "{{\"range\":{range},\"command\":{{\"title\":\"▶ Run test\",\"command\":\"squid.runTest\",\"arguments\":[{},{}]}}}}",
                json_escape(&file_str),
                json_escape(test_name)
            ));
        } else if d.kind == "type" && d.signature.contains("is trait") && !d.name.is_empty() {
            let impls =
                collect_implementations_for_name(tc, doc, open_docs, &d.name, extra_opts, index);
            let count = impls.len();
            let title = if count == 1 {
                "1 implementation".to_string()
            } else {
                format!("{count} implementations")
            };
            let range = format_utf16_range(&doc.text, d.name_start, d.name_end);
            let (sl, sc) = byte_offset_to_utf16_pos(&doc.text, d.name_start);
            lenses.push(format!(
                "{{\"range\":{range},\"command\":{{\"title\":{},\"command\":\"squid.showImplementations\",\"arguments\":[{},{sl},{sc}]}}}}",
                json_escape(&title),
                json_escape(&doc.uri)
            ));
        }
    }

    format!("[{}]", lenses.join(","))
}

// ===========================================================================
// 7. Semantic Tokens (`textDocument/semanticTokens/full`)
// ===========================================================================

// Legend indices (must match `initialize` capability `semanticTokensProvider.legend`):
// tokenTypes:
//  0: namespace, 1: type, 2: typeParameter, 3: parameter, 4: variable,
//  5: property, 6: enumMember, 7: function, 8: method, 9: keyword,
// 10: modifier, 11: comment, 12: string, 13: number, 14: operator, 15: macro, 16: label
// tokenModifiers:
//  bit 0 (1): declaration, bit 1 (2): readonly, bit 2 (4): modification, bit 3 (8): defaultLibrary

pub(super) const SEMANTIC_TOKENS_LEGEND_JSON: &str = "{\"tokenTypes\":[\"namespace\",\"type\",\"typeParameter\",\"parameter\",\"variable\",\"property\",\"enumMember\",\"function\",\"method\",\"keyword\",\"modifier\",\"comment\",\"string\",\"number\",\"operator\",\"macro\",\"label\"],\"tokenModifiers\":[\"declaration\",\"readonly\",\"modification\",\"defaultLibrary\"]}";

fn is_builtin_type_name(s: &str) -> bool {
    matches!(
        s,
        "Unit"
            | "Bool"
            | "U8"
            | "I8"
            | "U16"
            | "I16"
            | "U32"
            | "I32"
            | "U64"
            | "I64"
            | "F32"
            | "F64"
            | "Never"
            | "Text"
            | "Char"
            | "Rune"
            | "Maybe"
            | "Result"
            | "Array"
            | "List"
            | "Seq"
            | "View"
            | "Packed"
            | "Kernel"
            | "Process"
    )
}

fn is_squid_keyword(s: &str) -> bool {
    matches!(
        s,
        "func"
            | "let"
            | "const"
            | "type"
            | "is"
            | "data"
            | "trait"
            | "effect"
            | "opaque"
            | "contract"
            | "where"
            | "import"
            | "export"
            | "from"
            | "as"
            | "if"
            | "then"
            | "else"
            | "case"
            | "of"
            | "for"
            | "while"
            | "in"
            | "ever"
            | "do"
            | "produce"
            | "region"
            | "return"
            | "break"
            | "continue"
            | "use"
            | "and"
            | "or"
            | "not"
            | "true"
            | "false"
            | "test"
            | "expect_trap"
            | "spark"
            | "fork"
            | "with"
            | "handle"
    )
}

fn is_squid_modifier_kw(s: &str) -> bool {
    matches!(s, "own" | "private" | "pub" | "public" | "io" | "comptime")
}

pub(super) fn build_semantic_tokens_full_json(doc: &OpenDoc) -> String {
    let src = &doc.text;
    let tokens = lex_source(src);
    let decls = parse_declarations(src, &tokens);
    let imports = parse_imports(src, &tokens);

    // Collect known function names, namespace aliases, rebound locals, and `own` params.
    let mut fn_names: BTreeSet<String> = BTreeSet::new();
    for d in &decls {
        if matches!(d.kind.as_str(), "func" | "io") {
            fn_names.insert(d.name.clone());
        }
    }
    let mut ns_aliases: BTreeSet<String> = BTreeSet::new();
    for imp in &imports {
        if let ImportKind::Namespace { alias, .. } = &imp.kind {
            ns_aliases.insert(alias.clone());
        }
    }

    // Track per-function parameter sets (`own` vs readonly) and rebound (`:=`) locals.
    let mut own_params: BTreeSet<(usize, String)> = BTreeSet::new();
    let mut all_params: BTreeSet<(usize, String)> = BTreeSet::new();
    let mut rebound_vars: BTreeSet<(usize, String)> = BTreeSet::new();

    for d in &decls {
        if !matches!(d.kind.as_str(), "func" | "io") {
            continue;
        }
        // Extract param names & `own` markers from header line.
        let (ls, le) = line_bounds_at(src, d.decl_start);
        let hdr = &src[ls..le];
        let hdr_end = hdr.find("=>").unwrap_or(hdr.len());
        let htoks = lex_source(&hdr[..hdr_end]);
        for i in 0..htoks.len() {
            if htoks[i].kind == TokKind::Ident
                && i + 1 < htoks.len()
                && htoks[i + 1].text == ":"
                && i > 0
                && htoks[i - 1].text == "("
            {
                let pname = htoks[i].text.clone();
                all_params.insert((d.decl_start, pname.clone()));
                if i + 2 < htoks.len() && htoks[i + 2].text == "own" {
                    own_params.insert((d.decl_start, pname));
                }
            }
        }
    }
    for i in 0..tokens.len() {
        if tokens[i].kind == TokKind::Symbol
            && tokens[i].text == ":="
            && i > 0
            && let Some(enc) = decls
                .iter()
                .find(|d| tokens[i].start >= d.decl_start && tokens[i].end <= d.decl_end)
        {
            if tokens[i - 1].kind == TokKind::Ident {
                rebound_vars.insert((enc.decl_start, tokens[i - 1].text.clone()));
            } else if tokens[i - 1].kind == TokKind::Symbol && tokens[i - 1].text == ")" {
                let mut depth = 1i32;
                let mut k = i - 1;
                while k > 0 {
                    k -= 1;
                    if tokens[k].kind == TokKind::Symbol {
                        match tokens[k].text.as_str() {
                            ")" | "]" | "}" => depth += 1,
                            "(" | "[" | "#[" | "%[" | "~[" | "&[" | "@[" | "{" => {
                                depth -= 1;
                                if depth == 0 {
                                    if tokens[k].text == "("
                                        && let Some(tr) =
                                            crate::lint::parse_tuple_rebind_lhs(&tokens[k..=i])
                                    {
                                        for ti in tr.rebind_targets {
                                            rebound_vars.insert((
                                                enc.decl_start,
                                                tokens[k + ti].text.clone(),
                                            ));
                                        }
                                    }
                                    break;
                                }
                            }
                            _ => {}
                        }
                    }
                }
            }
        }
    }

    // Collect `(byte_start, byte_end, token_type, modifiers)` for both comments and tokens.
    let mut raw: Vec<(usize, usize, u32, u32)> = Vec::with_capacity(tokens.len() + 32);

    // Scan `//` comments line-by-line (respecting string/char literals).
    let mut line_off = 0usize;
    for raw_line in src.split('\n') {
        let bytes = raw_line.as_bytes();
        let mut in_str = false;
        let mut in_chr = false;
        let mut j = 0usize;
        while j < bytes.len() {
            let b = bytes[j];
            if in_str {
                if b == b'\\' && j + 1 < bytes.len() {
                    j += 2;
                    continue;
                }
                if b == b'"' {
                    in_str = false;
                }
                j += 1;
                continue;
            }
            if in_chr {
                if b == b'\\' && j + 1 < bytes.len() {
                    j += 2;
                    continue;
                }
                if b == b'\'' {
                    in_chr = false;
                }
                j += 1;
                continue;
            }
            if b == b'"' {
                in_str = true;
                j += 1;
            } else if b == b'\'' {
                in_chr = true;
                j += 1;
            } else if b == b'/' && j + 1 < bytes.len() && bytes[j + 1] == b'/' {
                let end = raw_line.trim_end_matches('\r').len();
                raw.push((line_off + j, line_off + end, 11, 0));
                break;
            } else {
                j += 1;
            }
        }
        line_off += raw_line.len() + 1;
    }

    let mut i = 0usize;
    while i < tokens.len() {
        let tok = &tokens[i];
        let prev = if i > 0 { Some(&tokens[i - 1]) } else { None };
        let next = tokens.get(i + 1);

        match tok.kind {
            TokKind::StringLit if tok.text.starts_with("$\"") => {
                let bytes = tok.text.as_bytes();
                let mut pos = 2;
                let mut literal_start = tok.start;
                while pos < bytes.len() {
                    if bytes[pos] == b'\\'
                        || (matches!(bytes[pos], b'{' | b'}')
                            && bytes.get(pos + 1) == Some(&bytes[pos]))
                    {
                        pos += 2;
                        continue;
                    }
                    if bytes[pos] == b'{'
                        && bytes.get(pos + 1).is_some_and(|b| b.is_ascii_lowercase() || *b == b'_')
                    {
                        let name_start = pos + 1;
                        let mut end = name_start + 1;
                        while bytes.get(end).is_some_and(|b| b.is_ascii_alphanumeric() || *b == b'_') {
                            end += 1;
                        }
                        if bytes.get(end) == Some(&b'}') {
                            raw.push((literal_start, tok.start + name_start, 12, 0));
                            raw.push((tok.start + name_start, tok.start + end, 4, 1 | 2));
                            literal_start = tok.start + end;
                            pos = end + 1;
                            continue;
                        }
                    }
                    pos += 1;
                }
                raw.push((literal_start, tok.end, 12, 0));
            }
            TokKind::StringLit | TokKind::CharLit => {
                raw.push((tok.start, tok.end, 12, 0));
            }
            TokKind::Number => {
                let s = tok.text.as_str();
                let is_hex = s.starts_with("0x") || s.starts_with("0X");
                let suffix_len = ["u8", "i8", "u16", "i16", "u32", "i32", "u64", "i64", "f32", "f64"]
                    .iter()
                    .find(|&&suf| {
                        if is_hex && matches!(suf, "f32" | "f64") {
                            return false;
                        }
                        s.len() > suf.len() && s.ends_with(suf)
                    })
                    .map(|suf| {
                        let base_len = s.len() - suf.len();
                        if base_len > 1 && s.as_bytes()[base_len - 1] == b'_' {
                            suf.len() + 1
                        } else {
                            suf.len()
                        }
                    });
                if let Some(slen) = suffix_len {
                    let split = tok.end - slen;
                    raw.push((tok.start, split, 13, 0));
                    raw.push((split, tok.end, 1, 8));
                } else {
                    raw.push((tok.start, tok.end, 13, 0));
                }
            }
            TokKind::Symbol => {
                // `@intrinsic` / `@ns.op` -> macro (15)
                if tok.text == "@" && next.is_some_and(|n| n.start == tok.end && n.kind == TokKind::Ident) {
                    let mut end = next.unwrap().end;
                    let mut k = i + 2;
                    while k + 1 < tokens.len()
                        && tokens[k].text == "."
                        && tokens[k].start == end
                        && tokens[k + 1].kind == TokKind::Ident
                    {
                        end = tokens[k + 1].end;
                        k += 2;
                    }
                    raw.push((tok.start, end, 15, 8));
                    i = k;
                    continue;
                }
                // `#for`, `#if`, `#kernel`, `#process`, `#fields` -> macro (15)
                if tok.text == "#" && next.is_some_and(|n| n.start == tok.end && n.kind == TokKind::Ident) {
                    raw.push((tok.start, next.unwrap().end, 15, 0));
                    i += 2;
                    continue;
                }
                // `$Constructor` -> enumMember (6)
                if tok.text == "$" && next.is_some_and(|n| n.start == tok.end && n.kind == TokKind::Ident) {
                    raw.push((tok.start, next.unwrap().end, 6, 0));
                    i += 2;
                    continue;
                }
                if matches!(
                    tok.text.as_str(),
                    "|>" | "<|" | "<$>" | ":=" | "=>" | "->" | "<-" | "<~" | ".." | "..=" | "..<"
                        | "==" | "!=" | "<=" | ">=" | "<<" | ">>" | "+" | "-" | "*" | "/" | "%" | "&"
                        | "|" | "^"
                ) {
                    raw.push((tok.start, tok.end, 14, 0));
                }
            }
            TokKind::Ident => {
                let text = tok.text.as_str();
                if i >= 2
                    && let Some((lbl_idx, _)) = crate::lint::attached_label_at(&tokens, i - 2)
                    && lbl_idx == i
                {
                    let is_decl =
                        matches!(tokens[i - 2].text.as_str(), "for" | "while" | "produce");
                    raw.push((tok.start, tok.end, 16, if is_decl { 1 } else { 0 })); // label
                } else if i >= 2
                    && let Some((first, after_close)) =
                        crate::lint::attached_return_target_at(&tokens, i - 2)
                    && first == i
                {
                    if text == "do" && after_close == i + 2 {
                        raw.push((tok.start, tok.end, 9, 0)); // keyword `do`
                    } else if next.is_some_and(|n| n.text == ".") {
                        raw.push((tok.start, tok.end, 0, 0)); // qualified module/type owner
                    } else {
                        raw.push((tok.start, tok.end, 7, 0)); // target function
                    }
                } else if is_squid_modifier_kw(text) {
                    raw.push((tok.start, tok.end, 10, 0));
                } else if is_squid_keyword(text) {
                    raw.push((tok.start, tok.end, 9, 0));
                } else if text == "self" {
                    raw.push((tok.start, tok.end, 4, 4)); // variable + modification
                } else if prev.is_some_and(|p| p.text == "." && p.end == tok.start) {
                    let is_call = next.is_some_and(|n| {
                        n.start > tok.end
                            && matches!(n.kind, TokKind::Ident | TokKind::Number | TokKind::StringLit | TokKind::CharLit)
                            && n.start < line_bounds_at(src, tok.start).1
                    });
                    raw.push((tok.start, tok.end, if is_call { 8 } else { 5 }, 0));
                } else if ns_aliases.contains(text)
                    && next.is_some_and(|n| n.text == "." && n.start == tok.end)
                {
                    raw.push((tok.start, tok.end, 0, 0)); // namespace
                } else if text.as_bytes()[0].is_ascii_uppercase() {
                    let mods = if is_builtin_type_name(text) { 8 } else { 0 };
                    raw.push((tok.start, tok.end, 1, mods)); // type
                } else if prev.is_some_and(|p| matches!(p.text.as_str(), "func" | "io")) {
                    raw.push((tok.start, tok.end, 7, 1)); // function + declaration
                } else if is_type_position(src, tok.start) && text.len() <= 8 {
                    raw.push((tok.start, tok.end, 2, 0)); // typeParameter
                } else if fn_names.contains(text) {
                    raw.push((tok.start, tok.end, 7, 0)); // function
                } else if let Some(enc) = decls
                    .iter()
                    .find(|d| tok.start >= d.decl_start && tok.end <= d.decl_end)
                {
                    let key = (enc.decl_start, text.to_string());
                    if own_params.contains(&key) {
                        raw.push((tok.start, tok.end, 3, 4)); // parameter + modification (`own`)
                    } else if all_params.contains(&key) {
                        raw.push((tok.start, tok.end, 3, 2)); // parameter + readonly
                    } else if rebound_vars.contains(&key) {
                        raw.push((tok.start, tok.end, 4, 4)); // variable + modification
                    } else {
                        let is_decl = prev
                            .is_some_and(|p| matches!(p.text.as_str(), "let" | "const" | "for"))
                            || (i >= 4
                                && tokens[i - 4].kind == TokKind::Ident
                                && tokens[i - 4].text == "for"
                                && crate::lint::attached_loop_label_at(&tokens, i - 4)
                                    .is_some_and(|(_, after)| after == i));
                        raw.push((tok.start, tok.end, 4, if is_decl { 1 | 2 } else { 2 }));
                    }
                } else {
                    raw.push((tok.start, tok.end, 4, 2));
                }
            }
            TokKind::Newline => {}
        }
        i += 1;
    }

    raw.sort_by_key(|(s, e, _, _)| (*s, *e));

    // Delta-encode in UTF-16 coordinates (single-line tokens only).
    let mut data: Vec<u32> = Vec::with_capacity(raw.len() * 5);
    let mut prev_line = 0usize;
    let mut prev_col = 0usize;
    let mut last_end = 0usize;
    let mut prev_len = 0usize;

    for (start, end, ttype, tmods) in raw {
        if start < last_end || end <= start {
            continue;
        }
        let slice = &src[start..end];
        if slice.contains('\n') {
            continue;
        }
        // Starts are ordered. Resume at the preceding end, already measured
        // in UTF-16, so even long lines are scanned only once.
        let (mut sl, mut sc) = (prev_line, prev_col + prev_len);
        for ch in src[last_end..start].chars() {
            if ch == '\n' {
                sl += 1;
                sc = 0;
            } else {
                sc += ch.len_utf16();
            }
        }
        let len_utf16 = slice.encode_utf16().count() as u32;
        if len_utf16 == 0 {
            continue;
        }
        let delta_line = (sl - prev_line) as u32;
        let delta_start = if sl == prev_line {
            (sc - prev_col) as u32
        } else {
            sc as u32
        };
        data.push(delta_line);
        data.push(delta_start);
        data.push(len_utf16);
        data.push(ttype);
        data.push(tmods);
        prev_line = sl;
        prev_col = sc;
        prev_len = len_utf16 as usize;
        last_end = end;
    }

    let nums: Vec<String> = data.iter().map(|n| n.to_string()).collect();
    format!("{{\"data\":[{}]}}", nums.join(","))
}

// ===========================================================================
// 8. Richer Inlay Hints (Pipe-stage types + `own` call-site hints)
// ===========================================================================

fn resolve_function_return_type(
    tc: &Toolchain,
    doc: &OpenDoc,
    local_decls: &[ParsedDecl],
    imports: &[ParsedImport],
    callee: &str,
    qual: Option<&str>,
    extra_opts: &[String],
    index: &mut WorkspaceIndex,
) -> Option<String> {
    let sig = if let Some(q) = qual {
        let full = format!("{q}.{callee}");
        local_decls
            .iter()
            .find(|d| d.name == full)
            .map(|d| d.signature.clone())
            .or_else(|| {
                for imp in imports {
                    if let ImportKind::Namespace { alias, .. } = &imp.kind
                        && alias == q
                        && let Some(m) =
                            index.resolve_import_path(tc, &doc.path, &imp.path, extra_opts)
                        && let Some(d) = m.decls.iter().find(|d| d.name == callee)
                    {
                        return Some(d.signature.clone());
                    }
                }
                None
            })
            .or_else(|| {
                load_prelude_module(tc, &doc.path, extra_opts, index)
                    .and_then(|pre| pre.decls.into_iter().find(|d| d.name == full).map(|d| d.signature))
            })
    } else {
        local_decls
            .iter()
            .find(|d| d.name == callee && matches!(d.kind.as_str(), "func" | "io" | "const"))
            .map(|d| d.signature.clone())
            .or_else(|| {
                for imp in imports {
                    if let ImportKind::Named { bindings: items, .. } = &imp.kind {
                        for item in items {
                            if item.local_name == callee
                                && let Some(m) =
                                    index.resolve_import_path(tc, &doc.path, &imp.path, extra_opts)
                                && let Some(d) = m.decls.iter().find(|d| d.name == item.original_name)
                            {
                                return Some(d.signature.clone());
                            }
                        }
                    }
                }
                None
            })
            .or_else(|| {
                load_prelude_module(tc, &doc.path, extra_opts, index)
                    .and_then(|pre| pre.decls.into_iter().find(|d| d.name == callee).map(|d| d.signature))
            })
    }?;

    // Extract explicit `: RetType` before `=>` from decl signature if present.
    let head = sig.split("=>").next().unwrap_or(&sig).trim();
    let head = strip_where_and_effects(head);
    let mut depth = 0i32;
    for (i, ch) in head.char_indices() {
        match ch {
            '(' | '[' | '{' => depth += 1,
            ')' | ']' | '}' => depth -= 1,
            ':' if depth == 0 => {
                let ret = head[i + 1..].trim();
                if !ret.is_empty() {
                    return Some(ret.to_string());
                }
            }
            _ => {}
        }
    }
    None
}

fn collect_own_param_positions(sig: &str) -> Vec<usize> {
    extract_curried_param_labels(sig)
        .iter()
        .enumerate()
        .filter_map(|(idx, p)| {
            if p.contains(": own ") || p.starts_with("own ") {
                Some(idx)
            } else {
                None
            }
        })
        .collect()
}

pub(super) fn append_extra_inlay_hints(
    tc: &Toolchain,
    doc: &OpenDoc,
    open_docs: &BTreeMap<String, OpenDoc>,
    local_decls: &[ParsedDecl],
    tokens: &[crate::lint::Tok],
    range_start: usize,
    range_end: usize,
    extra_opts: &[String],
    serve: &mut Option<ServeSession>,
    index: &mut WorkspaceIndex,
    hints: &mut Vec<String>,
) {
    let imports = parse_imports(&doc.text, tokens);
    let token_lines = crate::lint::split_token_lines(tokens);

    // Build lookup of known `own` parameter indices per function name (local + imported + prelude).
    let mut own_map: BTreeMap<String, Vec<usize>> = BTreeMap::new();
    for d in local_decls {
        if matches!(d.kind.as_str(), "func" | "io") {
            let pos = collect_own_param_positions(&d.signature);
            if !pos.is_empty() {
                own_map.insert(d.name.clone(), pos);
            }
        }
    }
    for imp in &imports {
        if let Some(m) = index.resolve_import_path(tc, &doc.path, &imp.path, extra_opts) {
            match &imp.kind {
                ImportKind::Named { bindings: items, .. } => {
                    for item in items {
                        if let Some(d) = m.decls.iter().find(|d| d.name == item.original_name) {
                            let pos = collect_own_param_positions(&d.signature);
                            if !pos.is_empty() {
                                own_map.insert(item.local_name.clone(), pos);
                            }
                        }
                    }
                }
                ImportKind::Namespace { alias, .. } => {
                    for d in &m.decls {
                        let pos = collect_own_param_positions(&d.signature);
                        if !pos.is_empty() {
                            own_map.insert(format!("{alias}.{}", d.name), pos);
                        }
                    }
                }
            }
        }
    }

    for line_toks in &token_lines {
        let Some(first) = line_toks.first() else {
            continue;
        };
        let Some(last) = line_toks.last() else {
            continue;
        };
        if last.end < range_start || first.start > range_end {
            continue;
        }

        // A. Pipe-stage intermediate type hints on stacked `|> stage` lines.
        if first.kind == TokKind::Symbol && first.text == "|>" && line_toks.len() >= 2 {
            let (callee, qual, probe_end) = if line_toks[1].kind == TokKind::Ident {
                if line_toks.len() >= 4
                    && line_toks[2].text == "."
                    && line_toks[3].kind == TokKind::Ident
                {
                    (
                        line_toks[3].text.as_str(),
                        Some(line_toks[1].text.as_str()),
                        line_toks[3].end,
                    )
                } else {
                    (line_toks[1].text.as_str(), None, line_toks[1].end)
                }
            } else {
                ("", None, 0)
            };
            if !callee.is_empty() {
                let stage_ret = resolve_function_return_type(
                    tc,
                    doc,
                    local_decls,
                    &imports,
                    callee,
                    qual,
                    extra_opts,
                    index,
                )
                .or_else(|| {
                    infer_type_via_serve(
                        tc,
                        doc,
                        open_docs,
                        callee,
                        probe_end,
                        None,
                        None,
                        extra_opts,
                        serve,
                    )
                    .and_then(|(_, ty)| {
                        let parts = split_curried_arrows(&ty);
                        if parts.len() >= 2 {
                            parts.last().cloned()
                        } else {
                            None
                        }
                    })
                });
                if let Some(ret) = stage_ret
                    && !ret.is_empty()
                    && ret != "_"
                    && !ret.contains("...")
                {
                    let (hl, hc) = byte_offset_to_utf16_pos(&doc.text, last.end);
                    hints.push(format!(
                        "{{\"position\":{{\"line\":{hl},\"character\":{hc}}},\"label\":{},\"kind\":1,\"paddingLeft\":true,\"paddingRight\":false}}",
                        json_escape(&format!("-> {ret}"))
                    ));
                }
            }
        }

        // B. Call-site `own ` consumption hints when passing arguments to `own` parameters.
        if !own_map.is_empty()
            && !matches!(
                first.text.as_str(),
                "func" | "private" | "io" | "type" | "import" | "export"
            )
        {
            let mut idx = 0usize;
            while idx < line_toks.len() {
                if line_toks[idx].kind == TokKind::Ident {
                    let (key, arg_start_idx) = if idx + 2 < line_toks.len()
                        && line_toks[idx + 1].text == "."
                        && line_toks[idx + 2].kind == TokKind::Ident
                    {
                        (
                            format!("{}.{}", line_toks[idx].text, line_toks[idx + 2].text),
                            idx + 3,
                        )
                    } else {
                        (line_toks[idx].text.clone(), idx + 1)
                    };
                    if let Some(own_positions) = own_map.get(&key) {
                        // Walk top-level arguments following the callee on this line.
                        let mut arg_idx = 0usize;
                        let mut k = arg_start_idx;
                        while k < line_toks.len() {
                            if line_toks[k].kind == TokKind::Symbol
                                && matches!(
                                    line_toks[k].text.as_str(),
                                    ")" | "]" | "}" | "," | ";" | "|>" | "=>" | ":" | "=" | ":="
                                )
                            {
                                break;
                            }
                            let arg_tok_start = line_toks[k].start;
                            if own_positions.contains(&arg_idx)
                                && arg_tok_start >= range_start
                                && arg_tok_start <= range_end
                            {
                                let (hl, hc) = byte_offset_to_utf16_pos(&doc.text, arg_tok_start);
                                hints.push(format!(
                                    "{{\"position\":{{\"line\":{hl},\"character\":{hc}}},\"label\":\"own\",\"kind\":2,\"paddingLeft\":false,\"paddingRight\":true}}"
                                ));
                            }
                            // Advance past one argument atom.
                            if line_toks[k].kind == TokKind::Symbol
                                && matches!(line_toks[k].text.as_str(), "(" | "[" | "{")
                            {
                                let mut d = 1i32;
                                k += 1;
                                while k < line_toks.len() && d > 0 {
                                    if line_toks[k].kind == TokKind::Symbol {
                                        match line_toks[k].text.as_str() {
                                            "(" | "[" | "{" => d += 1,
                                            ")" | "]" | "}" => d -= 1,
                                            _ => {}
                                        }
                                    }
                                    k += 1;
                                }
                            } else {
                                k += 1;
                            }
                            arg_idx += 1;
                        }
                        idx = arg_start_idx;
                        continue;
                    }
                }
                idx += 1;
            }
        }
    }
}

// ===========================================================================
// 9. Smart Quickfixes (`index_proof_required`, literal domain `case` arms,
//    pipe <-> nested-call refactors)
// ===========================================================================

/// Expand literal domain types (`"GET" | "POST"`, `0 | 1 | 2`, `0..4`, `0..=3`, `'a'..='d'`)
/// into concrete `case` arm patterns for `Fill missing case arms`.
pub(super) fn domain_case_arms_for_type(ty: &str) -> Vec<String> {
    let clean = strip_where_and_effects(ty).trim();
    if clean.is_empty() {
        return Vec::new();
    }

    // Split top-level `|` union segments.
    let mut segments: Vec<&str> = Vec::new();
    let mut depth = 0i32;
    let mut start = 0usize;
    let mut in_str = false;
    let bytes = clean.as_bytes();
    let mut i = 0usize;
    while i < bytes.len() {
        let b = bytes[i];
        if in_str {
            if b == b'\\' && i + 1 < bytes.len() {
                i += 2;
                continue;
            }
            if b == b'"' {
                in_str = false;
            }
            i += 1;
            continue;
        }
        match b {
            b'"' => in_str = true,
            b'(' | b'[' | b'{' => depth += 1,
            b')' | b']' | b'}' => depth -= 1,
            b'|' if depth == 0 => {
                segments.push(clean[start..i].trim());
                start = i + 1;
            }
            _ => {}
        }
        i += 1;
    }
    segments.push(clean[start..].trim());

    let mut arms = Vec::new();
    for seg in segments {
        if seg.is_empty() {
            return Vec::new();
        }
        // String literal `"GET"`
        if seg.starts_with('"') && seg.ends_with('"') && seg.len() >= 2 {
            arms.push(seg.to_string());
            continue;
        }
        // Range `lo..=hi`, `lo..<hi`, or `lo..hi`
        if let Some((lo_s, hi_s, inclusive)) = seg
            .split_once("..=")
            .map(|(a, b)| (a.trim(), b.trim(), true))
            .or_else(|| seg.split_once("..<").map(|(a, b)| (a.trim(), b.trim(), false)))
            .or_else(|| seg.split_once("..").map(|(a, b)| (a.trim(), b.trim(), false)))
        {
            if let (Ok(lo), Ok(hi_raw)) = (lo_s.parse::<i64>(), hi_s.parse::<i64>()) {
                let hi = if inclusive { hi_raw } else { hi_raw - 1 };
                if hi >= lo && (hi - lo) < 16 {
                    for v in lo..=hi {
                        arms.push(v.to_string());
                    }
                } else if hi >= lo {
                    arms.push(seg.to_string());
                }
                continue;
            }
            // Char range `'a'..='z'`
            if lo_s.starts_with('\'') && hi_s.starts_with('\'') {
                arms.push(seg.to_string());
                continue;
            }
            return Vec::new();
        }
        // Char literal `'a'`
        if seg.starts_with('\'') && seg.ends_with('\'') && seg.len() >= 3 {
            arms.push(seg.to_string());
            continue;
        }
        // Integer literal `0`, `-1`
        if seg.parse::<i64>().is_ok() {
            arms.push(seg.to_string());
            continue;
        }
        return Vec::new();
    }
    arms
}

fn split_index_expr(span_text: &str) -> Option<(String, String)> {
    let trimmed = span_text.trim();
    if !trimmed.ends_with(']') {
        return None;
    }
    // Find matching `[` for the trailing `]`.
    let bytes = trimmed.as_bytes();
    let mut depth = 0i32;
    let mut open_idx = None;
    for i in (0..bytes.len()).rev() {
        match bytes[i] {
            b']' => depth += 1,
            b'[' => {
                depth -= 1;
                if depth == 0 {
                    open_idx = Some(i);
                    break;
                }
            }
            _ => {}
        }
    }
    let open = open_idx?;
    let arr = trimmed[..open].trim();
    let idx = trimmed[open + 1..trimmed.len() - 1].trim();
    if arr.is_empty() || idx.is_empty() {
        return None;
    }
    Some((arr.to_string(), idx.to_string()))
}

fn wrap_arg_if_compound(arg: &str) -> String {
    let a = arg.trim();
    if a.contains(' ') && !(a.starts_with('(') && a.ends_with(')')) {
        format!("({a})")
    } else {
        a.to_string()
    }
}

pub(super) fn append_extra_code_actions(
    doc: &OpenDoc,
    req_start: usize,
    req_end: usize,
    seen_titles: &mut BTreeSet<String>,
    actions: &mut Vec<String>,
) {
    // 1. `index_proof_required` quickfixes: bounds guard, `.get`, `.at`
    for d in &doc.last_compiler_diags {
        if d.code != "index_proof_required" {
            continue;
        }
        let diag_start = d.start.min(doc.text.len());
        let diag_end = d.end.max(diag_start).min(doc.text.len());
        let (ls, le) = line_bounds_at(&doc.text, diag_start);
        if req_end < ls || req_start > le {
            continue;
        }
        let expr_text = &doc.text[diag_start..diag_end];
        let Some((arr, idx)) = split_index_expr(expr_text) else {
            continue;
        };
        let arg = wrap_arg_if_compound(&idx);
        let expr_range = format_utf16_range(&doc.text, diag_start, diag_end);

        // Quickfix A: Wrap statement line in `if idx < arr.length:`
        let line_text = &doc.text[ls..le];
        let ind = " ".repeat(indent_of_line(line_text));
        let wrapped = format!(
            "{ind}if {idx} < {arr}.length:\n{ind}  {}",
            line_text.trim_start()
        );
        let guard_title = format!("Wrap in bounds guard (`if {idx} < {arr}.length:`)");
        if seen_titles.insert(guard_title.clone()) {
            let line_range = format_utf16_range(&doc.text, ls, le);
            let edit = format!("{{\"range\":{line_range},\"newText\":{}}}", json_escape(&wrapped));
            actions.push(format_code_action(&guard_title, "quickfix", true, &doc.uri, &[edit]));
        }

        // Quickfix B: Switch to fallible `arr.get idx`
        let get_title = format!("Use fallible accessor (`{arr}.get {arg}`)");
        if seen_titles.insert(get_title.clone()) {
            let edit = format!(
                "{{\"range\":{expr_range},\"newText\":{}}}",
                json_escape(&format!("{arr}.get {arg}"))
            );
            actions.push(format_code_action(&get_title, "quickfix", false, &doc.uri, &[edit]));
        }

        // Quickfix C: Switch to trapping `arr.at idx`
        let at_title = format!("Use trapping accessor (`{arr}.at {arg}`)");
        if seen_titles.insert(at_title.clone()) {
            let edit = format!(
                "{{\"range\":{expr_range},\"newText\":{}}}",
                json_escape(&format!("{arr}.at {arg}"))
            );
            actions.push(format_code_action(&at_title, "quickfix", false, &doc.uri, &[edit]));
        }
    }

    // 2. Pipe <-> Nested-call rewrite (`refactor.rewrite`) on the current line.
    let (ls, le) = line_bounds_at(&doc.text, req_start);
    let line = &doc.text[ls..le];
    let trimmed = line.trim();
    let indent_str = &line[..indent_of_line(line)];

    // Find prefix (`let x = `, `return `, `x := `, or bare expression) and RHS expression.
    let (stmt_prefix, rhs) = if let Some(eq) = trimmed.find(" = ")
        && (trimmed.starts_with("let ") || trimmed.starts_with("const "))
    {
        (&trimmed[..eq + 3], trimmed[eq + 3..].trim())
    } else if let Some(rest) = trimmed.strip_prefix("return ") {
        ("return ", rest.trim())
    } else if let Some(re) = trimmed.find(" := ") {
        (&trimmed[..re + 4], trimmed[re + 4..].trim())
    } else {
        ("", trimmed)
    };

    if rhs.contains(" |> ") {
        // Rewrite `a |> f |> g` -> `g (f a)`
        let stages: Vec<&str> = rhs.split(" |> ").map(str::trim).collect();
        if stages.len() >= 2 && stages.iter().all(|s| !s.is_empty()) {
            let mut nested = stages[0].to_string();
            for (si, stage) in stages[1..].iter().enumerate() {
                if si == 0 && !nested.contains(' ') {
                    nested = format!("{stage} {nested}");
                } else {
                    nested = format!("{stage} ({nested})");
                }
            }
            let title = "Rewrite pipe as nested calls".to_string();
            if seen_titles.insert(title.clone()) {
                let line_range = format_utf16_range(&doc.text, ls, le);
                let new_line = format!("{indent_str}{stmt_prefix}{nested}");
                let edit = format!("{{\"range\":{line_range},\"newText\":{}}}", json_escape(&new_line));
                actions.push(format_code_action(&title, "refactor.rewrite", false, &doc.uri, &[edit]));
            }
        }
    } else if let Some(open) = rhs.find(" (")
        && rhs.ends_with(')')
    {
        // Rewrite `f (g x)` -> `x |> g |> f` (or `f (expr)` -> `expr |> f`)
        let outer_fn = rhs[..open].trim();
        let inner = rhs[open + 2..rhs.len() - 1].trim();
        if !outer_fn.is_empty()
            && !inner.is_empty()
            && !outer_fn.contains('(')
            && !outer_fn.contains("if ")
            && !inner.contains(',')
        {
            // Check if inner is also `g x` (2 simple tokens) to produce `x |> g |> f`.
            let inner_parts: Vec<&str> = inner.split_whitespace().collect();
            let piped = if inner_parts.len() == 2
                && !matches!(inner_parts[0], "not" | "if" | "func" | "case")
                && !inner_parts[0].starts_with('$')
            {
                format!("{} |> {} |> {}", inner_parts[1], inner_parts[0], outer_fn)
            } else {
                format!("{inner} |> {outer_fn}")
            };
            let title = "Rewrite as pipe chain (`|>`)".to_string();
            if seen_titles.insert(title.clone()) {
                let line_range = format_utf16_range(&doc.text, ls, le);
                let new_line = format!("{indent_str}{stmt_prefix}{piped}");
                let edit = format!("{{\"range\":{line_range},\"newText\":{}}}", json_escape(&new_line));
                actions.push(format_code_action(&title, "refactor.rewrite", false, &doc.uri, &[edit]));
            }
        }
    }
}
